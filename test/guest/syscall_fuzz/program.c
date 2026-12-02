/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The system-call fuzz campaign's program (docs/design-fiasco.md, "The system-call fuzz
 * campaign"), loaded from the boot image by test/guest/syscall_fuzz/guest.c in two
 * roles. A fuzz task, started with the address of the run's page, makes its doorbell,
 * then invokes the calls gen.c draws from the page's seed, thread and first index, one
 * after another until the root stops it or a call ends it: this file only maps each
 * drawn call onto Fiasco's invocation and judges from the answer whether it reached its
 * operation. A neighbour task, started with 0, makes service calls of its own through
 * the round and ends with 0 if every one was answered as it should be, or the number of
 * the step that was not.
 */

#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/consts.h>
#include <l4/sys/ipc.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/task_start.h"
#include "liberx/backend/fiasco/thread.h"
#include "test/guest/syscall_fuzz/gen.h"
#include "test/guest/syscall_fuzz/ops.h"
#include "test/guest/syscall_fuzz/share.h"

/* Slots past the object space's last, which every lookup refuses, that ANY and EMPTY draw too. */
#define PAST_SLOTS	4096u
/* erXos's call numbers, the labels the root service knows, lie below this (abi/erx_abi.txt). */
#define SERVICE_LABELS	64u
_Static_assert(ERX_FIASCO_CALL_DOMAIN_SPACE_CREATE < SERVICE_LABELS, "the service's calls lie below SERVICE_LABELS");
/* The tag's flags field, which l4_msgtag takes in place (Fiasco's L4_msg_tag, bits 12 to 15). */
#define TAG_FLAGS_SHIFT	12u
/* The message registers a call fills: gen.c's, or the UTCB's fewer. */
#define MRS	(ERX_SYSFUZZ_MRS < L4_UTCB_GENERIC_DATA_SIZE ? ERX_SYSFUZZ_MRS : L4_UTCB_GENERIC_DATA_SIZE)
/* An opcode sits in the first register's low 16 bits (Fiasco's Opcode_mask, thread.cpp:51). */
#define OPCODE_MASK	UINT64_C(0xffff)
/* The neighbour's pause between its service calls. */
#define NEIGHBOUR_PAUSE_US	1000u

/*
 * The UTCB this task's thread had at its start. A call on itself may move the register
 * l4_utcb reads (Set_tpidruro_arm), so every call goes through this one.
 */
static l4_utcb_t *utcb;

/* The bounded timeouts a call draws from: none waits longer than a millisecond each way. */
static l4_timeout_t timeouts[4];

static void
timeouts_init(void)
{
	const l4_timeout_s ms = l4_timeout_from_us(1000);

	timeouts[0] = L4_IPC_BOTH_TIMEOUT_0;
	timeouts[1] = l4_timeout(L4_IPC_TIMEOUT_0, ms);
	timeouts[2] = l4_timeout(ms, L4_IPC_TIMEOUT_0);
	timeouts[3] = l4_timeout(ms, ms);
}

/*
 * The slots of each surface in this task's object space: every slot index and some past
 * the last; the doorbell's IRQ slot; the first thread's semaphore; the request gate;
 * the thread slots and those past the last, which nothing places in a task (docs/
 * design-fiasco.md, "Who holds what"); and, for the forms that keep a reply
 * capability, any slot of the space.
 */
static erx_sysfuzz_range_t range_any[] = { { 0, ERX_FIASCO_OBJ_SPACE_SLOTS + PAST_SLOTS } };
static erx_sysfuzz_range_t range_irq[1];
static const erx_sysfuzz_range_t range_semaphore[] = { { ERX_FIASCO_SLOT_FIRST, 1 } };
static const erx_sysfuzz_range_t range_gate[] = { { L4_BASE_PAGER_CAP >> L4_CAP_SHIFT, 1 } };
static const erx_sysfuzz_range_t range_empty[] = {
	{ ERX_FIASCO_SLOT_FIRST + ERX_FIASCO_THREADS_MAX, ERX_FIASCO_THREADS_MAX },
	{ ERX_FIASCO_OBJ_SPACE_SLOTS, PAST_SLOTS },
};
static const erx_sysfuzz_range_t range_wait[] = { { 0, ERX_FIASCO_OBJ_SPACE_SLOTS } };

#define RANGES(array)	.ranges = (array), .range_count = COUNT(array)

static erx_sysfuzz_limits_t limits = {
	.surface = {
		[ERX_SYSFUZZ_ANY] = { RANGES(range_any), .ops = COUNT(ops_any) },
		[ERX_SYSFUZZ_IRQ] = { RANGES(range_irq), .ops = COUNT(ops_irq) },
		[ERX_SYSFUZZ_SEMAPHORE] = { RANGES(range_semaphore), .ops = COUNT(ops_semaphore) },
		[ERX_SYSFUZZ_GATE] = { RANGES(range_gate), .ops = COUNT(ops_gate) },
		[ERX_SYSFUZZ_EMPTY] = { RANGES(range_empty), .ops = COUNT(ops_empty) },
		[ERX_SYSFUZZ_WAIT] = { RANGES(range_wait), .ops = COUNT(ops_wait) },
		[ERX_SYSFUZZ_SELF] = { .ops = COUNT(ops_self) },
	},
	.words_max = 63,	/* the tag's 6-bit counts */
	.items_max = 63,
	.timeouts = COUNT(timeouts),
	.labels = SERVICE_LABELS,
};

/*
 * The send-phase errors that leave the partner untouched, Fiasco's L4_error codes
 * (l4_error.cpp:9-24, whose low bit is the phase, 0 for the send): a send timeout, no
 * object in the slot, and a send cancelled or aborted. Any other send-phase error, an
 * overflow or a failed map, met the partner during the transfer.
 */
#define SEND_TIMEOUT	2u
#define NOT_EXISTENT	4u
#define SEND_CANCELED	6u
#define SEND_ABORTED	14u

/*
 * Whether the answer shows the call reached its operation. An empty slot is reached
 * when Fiasco refuses it as one. The open wait and the reply forms are reached by any
 * answer: the kernel has handled the form, a reply with no caller to take it included.
 * Any other surface is reached unless the send never met its partner, and ANY also by
 * an empty slot's refusal; an operation of a fixed opcode also needs a word to carry it,
 * since Fiasco refuses a tag without one before it reads the opcode (irq.cpp:312-317).
 */
static bool
reached(const erx_sysfuzz_call_t *call, const operation_t *op, l4_msgtag_t answer)
{
	l4_umword_t error;

	if (op->opcode != DRAWN && call->words == 0)
		return (false);
	if (!l4_msgtag_has_error(answer))
		return (call->surface != ERX_SYSFUZZ_EMPTY);
	error = l4_ipc_error(answer, utcb);
	switch (call->surface) {
	case ERX_SYSFUZZ_EMPTY:
		return (error == NOT_EXISTENT);
	case ERX_SYSFUZZ_WAIT:
		return (true);
	case ERX_SYSFUZZ_ANY:
		return (error != SEND_TIMEOUT && error != SEND_CANCELED && error != SEND_ABORTED);
	default:
		return (error != SEND_TIMEOUT && error != NOT_EXISTENT && error != SEND_CANCELED && error != SEND_ABORTED);
	}
}

/* Makes the call and judges its answer. */
static bool
invoke(const erx_sysfuzz_call_t *call)
{
	l4_msg_regs_t *const mr = l4_utcb_mr_u(utcb);
	const operation_t *const op = &surface_ops[call->surface].ops[call->op];
	const l4_cap_idx_t slot = call->surface == ERX_SYSFUZZ_SELF ? L4_INVALID_CAP : (l4_cap_idx_t)call->slot << L4_CAP_SHIFT;
	const long label = op->label != DRAWN ? op->label : (long)call->label;
	const l4_msgtag_t tag = l4_msgtag(label, call->words, call->items, call->flags << TAG_FLAGS_SHIFT);
	const l4_timeout_t timeout = timeouts[call->timeout];
	l4_umword_t received;
	l4_msgtag_t answer;

	for (uint32_t i = 0; i < MRS; i++)
		mr->mr[i] = call->mr[i];
	if (op->opcode != DRAWN)
		mr->mr[0] = (call->mr[0] & ~OPCODE_MASK) | (uint64_t)op->opcode;
	/* No receive buffers: nothing an answer carries is mapped into this task. */
	l4_utcb_br_u(utcb)->bdr = 0;
	l4_utcb_br_u(utcb)->br[0] = 0;
	switch (op->form) {
	case FORM_SEND:
		answer = l4_ipc_send(slot, utcb, tag, timeout);
		break;
	case FORM_CALL:
		answer = l4_ipc_call(slot, utcb, tag, timeout);
		break;
	case FORM_WAIT:
		answer = l4_ipc_wait(utcb, &received, timeout);
		break;
	case FORM_REPLY_WAIT:
		answer = l4_ipc_reply_and_wait(utcb, tag, &received, timeout);
		break;
	case FORM_WAIT_EXT:
		answer = l4_ipc_wait_ext(slot, utcb, &received, timeout);
		break;
	default:
		answer = l4_ipc_reply_and_wait_ext(slot, utcb, tag, &received, timeout);
		break;
	}
	return (reached(call, op, answer));
}

/* A fuzz task: calls from the page's first index on, until the root stops it or a call ends it. */
static int64_t
fuzz(volatile sysfuzz_page_t *page)
{
	const uint64_t seed = page->seed, first = page->first;
	const uint32_t thread = page->thread;
	erx_sysfuzz_call_t call;
	uint64_t doorbell;

	utcb = l4_utcb();
	if (erx_irq_create(0, 0, ERX_IRQ_SOFT, 0, &doorbell, NULL) != ERX_OK)
		return (1);
	range_irq[0] = (erx_sysfuzz_range_t){ ERX_FIASCO_IRQ_SLOT_BASE + ERX_BACKEND_HANDLE_NUMBER(doorbell) - 1, 1 };
	timeouts_init();
	if (!erx_sysfuzz_limits_valid(&limits))
		return (2);
	for (uint64_t index = first;; index++) {
		erx_sysfuzz_draw(&limits, seed, thread, index, &call);
		page->pending.index = index;
		page->pending.surface = call.surface;
		page->pending.op = call.op;
		if (invoke(&call))
			page->reach.count[call.surface][call.op]++;
	}
}

/*
 * The neighbour: through the round, a doorbell made, rung and destroyed, each answered
 * by the root's service. Its status is 0, or the step that went wrong.
 */
static int64_t
neighbour(void)
{
	const uint64_t end = erx_fiasco_clock_ns() + (uint64_t)SYSFUZZ_ROUND_MS * 1000000u;
	uint64_t doorbell;

	do {
		if (erx_irq_create(0, 0, ERX_IRQ_SOFT, 0, &doorbell, NULL) != ERX_OK)
			return (10);
		if (erx_irq_trigger(doorbell) != ERX_OK)
			return (11);
		if (erx_object_destroy(doorbell) != ERX_OK)
			return (12);
		erx_fiasco_test_ipc_sleep_us(NEIGHBOUR_PAUSE_US);
	} while (erx_fiasco_clock_ns() < end);
	return (0);
}

int64_t
erx_task_main(const uint64_t args[ERX_FIASCO_START_ARGS])
{
	if (args[0] == SYSFUZZ_NEIGHBOUR)
		return (neighbour());
	return (fuzz((volatile sysfuzz_page_t *)(uintptr_t)args[0]));
}
