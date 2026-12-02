/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "liberx/backend/fiasco/receive.h"
#include "liberx/backend/fiasco/service_receive.h"

/*
 * The service's one receive: the answer, if there is one, from the slot the message
 * came in, then the next message into that slot. erx_fiasco_wait closes the receive window
 * first, and no kernel call comes between: no buffer register names a
 * slot or a range, and the kernel refuses any request that carries a map item (an
 * overflow, which the sender sees) instead of mapping it into the root. The service's
 * own kernel calls arm the window and Fiasco keeps it armed: a factory create names its
 * new object's slot in the first buffer register, and sigma0's library arms one of its
 * own, so an open window would let a request's map item replace what the
 * root holds there, another task's object among it.
 */
l4_msgtag_t
erx_fiasco_service_receive(l4_utcb_t *utcb, l4_cap_idx_t slot, const erx_fiasco_reply_t *reply, bool teardown_pending,
    l4_umword_t *label)
{
	l4_msg_regs_t *const mr = l4_utcb_mr_u(utcb);

	if (reply == NULL)
		return (erx_fiasco_wait(utcb, ERX_FIASCO_WAIT_SLOT, slot, l4_msgtag(0, 0, 0, 0), label,
		    teardown_pending ? L4_IPC_RECV_TIMEOUT_0 : L4_IPC_NEVER));
	mr->mr[0] = (l4_umword_t)reply->status;
	mr->mr[1] = reply->first;
	mr->mr[2] = reply->second;
	mr->mr[3] = reply->third;
	mr->mr[4] = reply->fourth;
	return (erx_fiasco_wait(utcb, ERX_FIASCO_REPLY_AND_WAIT_SLOT, slot, l4_msgtag(0, 5, 0, 0), label,
	    teardown_pending ? L4_IPC_BOTH_TIMEOUT_0 : L4_IPC_SEND_TIMEOUT_0));
}
