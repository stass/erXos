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
 * The backend's waits in the root's task (docs/design-fiasco.md, "The root service"). The
 * chokepoint fiasco-service-receive allows liberx a wait only in service_receive.c, the root
 * service's, irq_receive.c, the IRQ dispatcher's, and console_warn.c, which runs in a
 * domain's own task and receives from no capability. The first two close the receive window
 * with this function before they wait. The service's own kernel calls arm the window and
 * Fiasco keeps it armed, so an open window would let a request's map item replace what the
 * root holds in a slot.
 */

/*
 * The receive window: no buffer register names a slot or a range, so the kernel maps no item.
 * The fence keeps the compiler from moving the two stores past the IPC that follows, whatever
 * the IPC's own assembly declares it clobbers.
 */
static inline void
erx_fiasco_window_close(l4_utcb_t *utcb)
{
	l4_buf_regs_t *const buffers = l4_utcb_br_u(utcb);

	buffers->bdr = 0;
	buffers->br[0] = 0;
	atomic_signal_fence(memory_order_seq_cst);
}

/*
 * The IRQ dispatcher's wait (park.c): the label of the IRQ object that fired, with the
 * window closed. Every task's image runs a dispatcher, the root's among them.
 */
l4_msgtag_t	erx_fiasco_irq_receive(l4_utcb_t *utcb, l4_umword_t *label);

#endif
