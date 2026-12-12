/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef TEST_GUEST_NATIVE_SPACE_RAW_GATE_H
#define TEST_GUEST_NATIVE_SPACE_RAW_GATE_H

/*
 * The native space suite's raw Fiasco IPC, the requests no liberx call makes: the
 * "Raw calls at the gate" case (docs/design-file-requests.md, "Tests";
 * docs/design-fiasco.md, "Message gates") sends a gate a call with a typed item, a
 * call with a wrong count of words and a send, and checks the server's window slot
 * stays empty; the typed items case grants a task's own page to a window of its own; the
 * root's gate close case asks whether one of the root's own slots
 * holds a capability. Every slot here is a capability index the backend's layout
 * gives (root_layout.h). This is the suite's one file that speaks Fiasco's IPC, and
 * the chokepoint rules allow it exactly the headers and symbols below.
 */

#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/ipc.h>
#include <l4/sys/task.h>
#include <l4/sys/utcb.h>

/*
 * Fiasco's overflow, L4_error::Overflow, as the sender sees it, and as the receiver does with
 * L4_error::Rcv set (abi/l4_error.cpp): what a refused item ends each side's IPC with.
 */
#define RAW_SEND_OVERFLOW	UINT64_C(8)
#define RAW_RECEIVE_OVERFLOW	UINT64_C(9)

/* Whether the root's own slot cap holds a capability. */
static inline bool
raw_root_slot_full(uint64_t cap)
{
	return (l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, (l4_cap_idx_t)cap)) != 0);
}

/* Whether slot is empty: a send to it, which waits for nothing, finds no object. */
static inline bool
raw_slot_empty(uint64_t slot)
{
	l4_utcb_t *const utcb = l4_utcb();

	return (l4_ipc_error(l4_ipc_send((l4_cap_idx_t)slot, utcb, l4_msgtag(0, 0, 0, 0), L4_IPC_SEND_TIMEOUT_0), utcb) ==
	    L4_IPC_ENOT_EXISTENT);
}

/*
 * Opens a receive window at slot, which names one capability: an item a caller sends would
 * map there unless the wait closes the window first, as erx_fiasco_wait does.
 */
static inline void
raw_window_open(uint64_t slot)
{
	l4_buf_regs_t *const buffers = l4_utcb_br_u(l4_utcb());

	buffers->bdr = 0;
	buffers->br[0] = L4_RCV_ITEM_SINGLE_CAP | (l4_cap_idx_t)slot;
}

/*
 * A call to slot of the word word and a typed item mapping slot's own capability, read-only:
 * the map item a server's open window would take. Returns the call's IPC error.
 */
static inline uint64_t
raw_call_item(uint64_t slot, uint64_t word)
{
	l4_utcb_t *const utcb = l4_utcb();
	l4_msg_regs_t *const registers = l4_utcb_mr_u(utcb);

	registers->mr[0] = word;
	registers->mr[1] = l4_map_obj_control(0, L4_MAP_ITEM_MAP);
	registers->mr[2] = l4_obj_fpage((l4_cap_idx_t)slot, 0, L4_CAP_FPAGE_RO).raw;
	return (l4_ipc_error(l4_ipc_call((l4_cap_idx_t)slot, utcb, l4_msgtag(0, 1, 1, 0), L4_IPC_NEVER), utcb));
}

/* Whether a call to slot of no words is answered without error, with no words. */
static inline bool
raw_call_empty_answered(uint64_t slot)
{
	l4_utcb_t *const utcb = l4_utcb();
	const l4_msgtag_t answer = l4_ipc_call((l4_cap_idx_t)slot, utcb, l4_msgtag(0, 0, 0, 0), L4_IPC_NEVER);

	return (l4_ipc_error(answer, utcb) == 0 && l4_msgtag_words(answer) == 0);
}

/* A send to slot of the word word, which waits for no reply. Returns its IPC error. */
static inline uint64_t
raw_send(uint64_t slot, uint64_t word)
{
	l4_utcb_t *const utcb = l4_utcb();

	l4_utcb_mr_u(utcb)->mr[0] = word;
	return (l4_ipc_error(l4_ipc_send((l4_cap_idx_t)slot, utcb, l4_msgtag(0, 1, 0, 0), L4_IPC_NEVER), utcb));
}

/*
 * Opens a receive window for one page of memory at addr: the window a domain must not be
 * able to fill from its own pages, since the root records each private page at the one
 * address it mapped it (docs/design-fiasco.md, "Typed items come only from sigma0").
 */
static inline void
raw_memory_window_open(uint64_t addr)
{
	l4_buf_regs_t *const buffers = l4_utcb_br_u(l4_utcb());

	buffers->bdr = 0;
	buffers->br[0] = L4_ITEM_MAP;
	buffers->br[1] = l4_fpage((l4_addr_t)addr, L4_PAGESHIFT, 0).raw;
}

/* Closes every receive window opened above. */
static inline void
raw_window_close(void)
{
	l4_buf_regs_t *const buffers = l4_utcb_br_u(l4_utcb());

	buffers->bdr = 0;
	buffers->br[0] = 0;
}

/*
 * A wait of at most us microseconds at this thread, for a message through a gate bound to
 * it. Returns its IPC error, and in *items the count of typed items its tag names, which a
 * failed transfer reports as the sender sent them.
 */
static inline uint64_t
raw_wait(uint64_t us, unsigned *items)
{
	l4_utcb_t *const utcb = l4_utcb();
	l4_umword_t label;
	const l4_msgtag_t tag = l4_ipc_wait(utcb, &label, l4_timeout(L4_IPC_TIMEOUT_NEVER, l4_timeout_from_us((l4_uint32_t)us)));

	*items = l4_msgtag_items(tag);
	return (l4_ipc_error(tag, utcb));
}

/*
 * A send to slot of no words and one typed item granting the page at addr read and write:
 * moving the mapping, whichever task receives it. Returns its IPC error.
 */
static inline uint64_t
raw_send_grant(uint64_t slot, uint64_t addr)
{
	l4_utcb_t *const utcb = l4_utcb();
	l4_msg_regs_t *const registers = l4_utcb_mr_u(utcb);

	registers->mr[0] = l4_map_control(0, 0, L4_MAP_ITEM_GRANT);
	registers->mr[1] = l4_fpage((l4_addr_t)addr, L4_PAGESHIFT, L4_FPAGE_RW).raw;
	return (l4_ipc_error(l4_ipc_send((l4_cap_idx_t)slot, utcb, l4_msgtag(0, 0, 1, 0), L4_IPC_NEVER), utcb));
}

#endif /* TEST_GUEST_NATIVE_SPACE_RAW_GATE_H */
