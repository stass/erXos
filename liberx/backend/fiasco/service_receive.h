/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SERVICE_RECEIVE_H
#define ERX_FIASCO_SERVICE_RECEIVE_H

#include <stdbool.h>

#include <l4/sys/ipc.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

#include "liberx/backend/fiasco/service_wire.h"

/*
 * The root service's one receive from tasks (docs/design-fiasco.md, "The root service"):
 * closes the receive window, then waits, or answers reply and waits, in explicit reply
 * slot `slot`. Answers when reply is not NULL. With teardown_pending the wait times out
 * at once, so the service can run a piece of a stopped task's teardown. Returns the tag
 * and sets *label to the gate's label. The chokepoint fiasco-service-receive makes this
 * file the only place of liberx that waits for a message from any sender; the two
 * functions below are the whole of it, and both close the window.
 */
l4_msgtag_t	erx_fiasco_service_receive(l4_utcb_t *utcb, l4_cap_idx_t slot, const erx_fiasco_reply_t *reply,
		    bool teardown_pending, l4_umword_t *label);

/* The IRQ dispatcher's wait: the label of the IRQ object that fired, with the window closed. */
l4_msgtag_t	erx_fiasco_irq_receive(l4_utcb_t *utcb, l4_umword_t *label);

#endif
