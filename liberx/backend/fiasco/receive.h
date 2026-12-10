/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_RECEIVE_H
#define ERX_FIASCO_RECEIVE_H

#include <stdatomic.h>

#include <l4/sys/ipc.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

/*
 * The backend's one wait for a message (docs/design-fiasco.md, "The root service"). The
 * service's own kernel calls arm the receive window and Fiasco keeps it armed, so an open
 * window would let a request's map item replace what the root holds in a slot. The
 * chokepoint fiasco-service-receive makes erx_fiasco_wait liberx's only wait, so every wait
 * closes the window first: the service's (service_receive.c) and the IRQ dispatcher's
 * (park.c), which every task's image runs, the root's among them.
 */

/*
 * The receive window: no buffer register names a slot or a range, so the kernel maps no item.
 * The fence keeps the compiler from moving the two stores past the IPC that follows, whatever
 * the IPC's own assembly declares it clobbers. A task's program that calls the service with
 * no buffers of its own closes it the same way.
 */
static inline void
erx_fiasco_window_close(l4_utcb_t *utcb)
{
	l4_buf_regs_t *const buffers = l4_utcb_br_u(utcb);

	buffers->bdr = 0;
	buffers->br[0] = 0;
	atomic_signal_fence(memory_order_seq_cst);
}

/* The forms of erx_fiasco_wait. */
typedef enum {
	ERX_FIASCO_WAIT_ANY,		/* the next message to this thread */
	ERX_FIASCO_WAIT_SLOT,		/* the next message, its sender's reply kept in slot */
	ERX_FIASCO_REPLY_AND_WAIT_SLOT,	/* answer tag from slot, then as ERX_FIASCO_WAIT_SLOT */
	ERX_FIASCO_REPLY_AND_WAIT,	/* answer tag to the thread's one caller, then as ERX_FIASCO_WAIT_ANY */
} erx_fiasco_wait_form_t;

/*
 * Closes the window, then waits in form `form` until `timeout`. slot names the explicit
 * reply slot of the two slot forms, and tag the answer of the two reply forms; the forms that do
 * not use them ignore them. Returns the tag and sets *label to the sender's label.
 */
static inline l4_msgtag_t
erx_fiasco_wait(l4_utcb_t *utcb, erx_fiasco_wait_form_t form, l4_cap_idx_t slot, l4_msgtag_t tag, l4_umword_t *label,
    l4_timeout_t timeout)
{
	erx_fiasco_window_close(utcb);
	switch (form) {
	case ERX_FIASCO_WAIT_SLOT:
		return (l4_ipc_wait_ext(slot, utcb, label, timeout));
	case ERX_FIASCO_REPLY_AND_WAIT_SLOT:
		return (l4_ipc_reply_and_wait_ext(slot, utcb, tag, label, timeout));
	case ERX_FIASCO_REPLY_AND_WAIT:
		return (l4_ipc_reply_and_wait(utcb, tag, label, timeout));
	case ERX_FIASCO_WAIT_ANY:
		break;
	}
	return (l4_ipc_wait(utcb, label, timeout));
}

#endif
