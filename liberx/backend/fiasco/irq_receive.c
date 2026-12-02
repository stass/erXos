/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "liberx/backend/fiasco/receive.h"

/*
 * The IRQ dispatcher's receive: the next delivery of an IRQ object bound to it. Only the
 * kernel sends to it, but in the root's task its thread shares the window rule of the
 * service's, so it closes the window like every wait (receive.h). A task's program links
 * this file and not the service's receive.
 */
l4_msgtag_t
erx_fiasco_irq_receive(l4_utcb_t *utcb, l4_umword_t *label)
{
	erx_fiasco_window_close(utcb);
	return (l4_ipc_wait(utcb, label, L4_IPC_NEVER));
}
