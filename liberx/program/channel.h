/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef LIBERX_PROGRAM_CHANNEL_H
#define LIBERX_PROGRAM_CHANNEL_H

/*
 * The channel's send: the only writer of a program's outbound lane
 * (docs/design-programs.md, "The channel" and "Pending operations"), which
 * a build check holds to channel.c.  Any worker may send; one lock orders
 * the senders and is never held across a wait.  A frame is written whole
 * under the lock, and a sender that finds too little room for the whole
 * frame lets go of the lock and waits, in an open wait, until the event
 * executor announces room; so frames of two senders never interleave, and
 * no sender keeps another from the lane while it waits.
 *
 * The executor announces room with erx_prog_channel_room whenever it takes
 * the channel's label, which the session rings when its read crosses the
 * room a sender published that it needs.  The executor never sends: a send
 * may wait for room, which only the executor can announce.
 *
 * The channel also keeps the reply slots (inbound.h), under the same lock.
 * A worker's request takes a free slot, waiting for one in an open wait
 * when all are held, sends {erx_prog, Version, Slot, Request} and waits for
 * the reply in a closed wait, the request in flight being its obligation; the executor reads every frame after the
 * startup message through erx_prog_channel_frame, which puts a reply in
 * its slot and wakes its requester, so a reply reaches only the request on
 * its slot.  A reply's lists are views into its frame, so each slot keeps
 * the buffer its reply was copied into until its requester lets go of it,
 * and the executor copies the next frame into a spare buffer.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>
#include <erx/prog_profile.h>

#include "erx/lane.h"

/* A request's envelope before its value, the version byte and {erx_prog, Version, Slot,: 17 bytes. */
#define ERX_PROG_ENVELOPE_MAX	32

/*
 * The longest request value the channel's send carries, whatever slot it
 * takes: the outbound lane's largest whole record, its area less one
 * record header (erx/lane.h), less the largest envelope, plus the value's
 * own version byte, whose place the envelope's takes.  A send writes each
 * frame whole, so a spawn whose request passes it fails with E2BIG, and
 * it is the ARG_MAX sysconf reports (docs/design-programs.md, "The
 * startup message").
 */
#define ERX_PROG_REQUEST_VALUE_MAX	(ERX_PROGRAM_LANE - ERX_LANE_REC_SIZE - ERX_PROG_ENVELOPE_MAX + 1)

/*
 * Readies the send over the program's two sides of its channel, own_side
 * read-write and peer_side read-only, and the session's doorbell, before
 * any thread sends.  False, and the send unusable, when the sides do not
 * make a lane of the ABI's size.
 */
bool	erx_prog_channel_open(void *own_side, const void *peer_side,
	    uint64_t doorbell);
/*
 * Writes the frame made of iov[0, iovcnt) whole into the outbound lane,
 * as one frame record, waiting for room for all of it when there is too
 * little, and rings the session's doorbell when the session waits for it.
 * ERX_OK when the frame is written; ERX_ERANGE, writing nothing, for a
 * frame whose record is larger than the ring or pieces the lane refuses
 * (erx_lane_put); ERX_EDEAD, writing nothing, once the session has broken
 * the lane, which no later send writes again.
 */
int	erx_prog_channel_send(const erx_lane_iov_t *iov, size_t iovcnt);
/*
 * The executor took the channel's label: room may have returned, so every
 * sender waiting for it looks again.
 */
void	erx_prog_channel_room(void);
/*
 * What a requester does with its reply, run while it still holds the slot,
 * so the reply's lists, views into its frame (erx_profile_list_t), stay
 * valid until it returns.  arg is the requester's.  fn may send, but never
 * makes a request: with every worker slot held by such a callback, none
 * would get a slot.
 */
typedef void erx_prog_reply_fn_t(const erx_prog_reply_t *reply, void *arg);

/*
 * Makes a request of case request (ERX_PROG_REQUEST_...), whose value
 * value[0, len) is one term as erx_etf_writer writes it, its version byte
 * first: takes a free worker slot, waiting for one while all are held,
 * sends the request on it through erx_prog_channel_send, waits for the
 * reply and runs fn(reply, arg) on it, holding the slot and not the
 * channel's lock, so fn may send.  ERX_OK once fn ran; the send's
 * ERX_ERANGE or ERX_EDEAD, with fn not run.  The slot is free again
 * either way.  The executor never makes a request.
 */
int	erx_prog_channel_request(uint16_t request, const uint8_t *value,
	    size_t len, erx_prog_reply_fn_t *fn, void *arg);
/*
 * The executor's own request, on its own slot, which never waits (docs/design-programs.md,
 * "Automatic reaping"): sends the request as erx_prog_channel_request does and returns
 * ERX_OK with the slot awaiting its reply; ERX_EWOULDBLOCK, sending nothing, while the slot awaits
 * an earlier reply or the lane has no room for the frame, whose need it publishes so that the
 * room's ring brings the executor a label to try again on; or the send's ERX_ERANGE or
 * ERX_EDEAD.
 */
int	erx_prog_channel_executor_request(uint16_t request, const uint8_t *value, size_t len);
/* The executor's: whether its slot holds its reply, and if so lets go of the slot. */
bool	erx_prog_channel_executor_answered(void);
/*
 * The executor's: the buffer of ERX_PROG_REPORT_MAX bytes to copy the next
 * frame after the startup message into, before erx_prog_channel_frame reads
 * it.  It changes after each reply, whose frame stays with its slot.
 */
uint8_t *erx_prog_channel_buffer(void);
/*
 * The executor's read of a whole frame after the startup message, the
 * first len bytes of erx_prog_channel_buffer's buffer, with scratch_len
 * bytes of scratch (erx_prog_inbound_read): a reply goes into its slot,
 * which keeps the buffer, and wakes its requester; a report goes into *got
 * for the executor to apply before it copies the next frame.  False when
 * the profile refuses the frame, a reply on a slot that awaits none among
 * them.
 */
bool	erx_prog_channel_frame(size_t len, void *scratch, size_t scratch_len,
	    erx_prog_to_program_t *got);

#endif /* !LIBERX_PROGRAM_CHANNEL_H */
