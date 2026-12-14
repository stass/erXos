/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_SYSFUZZ_CALL_H
#define ERX_SYSFUZZ_CALL_H

#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/consts.h>
#include <l4/sys/ipc.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

#include "liberx/backend/fiasco/receive.h"
#include "test/guest/syscall_fuzz/gen.h"
#include "test/guest/syscall_fuzz/limits.h"
#include "test/guest/syscall_fuzz/ops.h"

/*
 * How a fuzz task makes a drawn call (gen.h) and judges its answer: the slot, tag,
 * registers, timeout and IPC form each operation of ops.h turns a draw into. One of the
 * draw's sources (limits.h), since a change here makes other calls of the same draw.
 * Included by program.c alone.
 */

/* The tag's flags field, which l4_msgtag takes in place (Fiasco's L4_msg_tag, bits 12 to 15). */
#define TAG_FLAGS_SHIFT	12u
/* The message registers a call fills: gen.c's, or the UTCB's fewer. */
#define MRS	(ERX_SYSFUZZ_MRS < L4_UTCB_GENERIC_DATA_SIZE ? ERX_SYSFUZZ_MRS : L4_UTCB_GENERIC_DATA_SIZE)
/* An opcode sits in the first register's low 16 bits (Fiasco's Opcode_mask, thread.cpp:52). */
#define OPCODE_MASK	UINT64_C(0xffff)

/* The bounded timeouts a call draws from: none waits longer than a millisecond each way. */
static l4_timeout_t timeouts[SYSFUZZ_TIMEOUTS];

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
reached(const erx_sysfuzz_call_t *call, const operation_t *op, l4_msgtag_t answer, l4_utcb_t *utcb)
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

/*
 * Makes the call through utcb and judges its answer. utcb is the one the calling thread
 * had at its start: a call on itself may move the register l4_utcb reads
 * (Set_tpidruro_arm), so every call goes through the one taken then.
 */
static bool
invoke(const erx_sysfuzz_call_t *call, l4_utcb_t *utcb)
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
	erx_fiasco_window_close(utcb);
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
	return (reached(call, op, answer, utcb));
}

#endif /* ERX_SYSFUZZ_CALL_H */
