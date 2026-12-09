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
 * the senders and is never held across a wait.  A frame that fits the
 * ring is written whole under the lock, and a sender that finds too little
 * room for the whole frame lets go of the lock and waits, in an open wait,
 * until the event executor announces room; so such a sender keeps no
 * other from the lane while it waits.  A larger frame streams: its sender
 * takes the lane's open record, a mark under the lock that every other
 * sender reads as no room, puts what fits, and waits for room between
 * puts in a closed wait, the half-written record being its obligation;
 * at the record's last byte it lets go of the mark and wakes those the
 * mark kept waiting.  So frames of two senders never interleave.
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
 * takes: the longest frame the session takes, ERX_PROG_FRAME_MAX, less the
 * largest envelope, plus the value's own version byte, whose place the
 * envelope's takes.
 */
#define ERX_PROG_REQUEST_VALUE_MAX	(ERX_PROG_FRAME_MAX - ERX_PROG_ENVELOPE_MAX + 1)
/* The longest frame the outbound lane takes whole (erx/lane.h). */
#define ERX_PROG_WHOLE_MAX	(erx_lane_whole_max(ERX_PROGRAM_LANE))

/*
 * The send's decision (docs/design-programs.md, "The channel"), a pure
 * function of what the sender sees under the lock, so that its every case
 * is tested on the host.  Each step is one effect of channel.c's send.
 */
typedef enum erx_prog_send_step {
	ERX_PROG_SEND_PUT = 1,	/* put the frame whole */
	ERX_PROG_SEND_ARM,	/* the put was short: publish the need, and an open wait for room */
	ERX_PROG_SEND_DEFER,	/* another sender's record is open: an open wait for its close */
	ERX_PROG_SEND_OPEN,	/* the frame passes the ring: take the lane's open record */
	ERX_PROG_SEND_PART,	/* put what fits of the open record, and a closed wait for room */
	ERX_PROG_SEND_CLOSE,	/* let go of the open record, wake those it kept, and return */
	ERX_PROG_SEND_RETURN	/* return the last put's status */
} erx_prog_send_step_t;

typedef struct erx_prog_send_seen {
	bool			fits;	/* the frame fits the ring whole (ERX_PROG_WHOLE_MAX) */
	bool			owner;	/* this sender holds the lane's open record */
	bool			open;	/* a sender holds it, this one or another */
	erx_lane_put_status_t	put;	/* the sender's last put, 0 before its first */
} erx_prog_send_seen_t;

erx_prog_send_step_t	erx_prog_send_next(erx_prog_send_seen_t seen);

/*
 * Readies the send over the program's two sides of its channel, own_side
 * read-write and peer_side read-only, and the session's doorbell, before
 * any thread sends.  False, and the send unusable, when the sides do not
 * make a lane of the ABI's size.
 */
bool	erx_prog_channel_open(void *own_side, const void *peer_side,
	    uint64_t doorbell);
/*
 * Writes the frame made of iov[0, iovcnt) into the outbound lane as one
 * frame record, whole when it fits the ring and streamed when it does not,
 * waiting for room as it needs, and rings the session's doorbell when the
 * session waits for it.  ERX_OK when the frame is written; ERX_ERANGE,
 * writing nothing, for a frame longer than ERX_PROG_FRAME_MAX or pieces the
 * lane refuses (erx_lane_put); ERX_EDEAD once the session has broken the
 * lane, which no later send writes again.  Nothing interrupts a stream:
 * its waits are closed, so the lane is never left inside a record.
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
 * room's ring brings the executor a label to try again on, or while another sender's record is
 * open, whose close wakes the executor (erx_executor_wake); or the send's ERX_ERANGE or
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
 * which keeps the buffer, and wakes its requester, a spawn's {ok, Pid}
 * with its child already in the child table (wait.h); a report goes into
 * *got for the executor to apply before it copies the next frame.  False
 * when the profile refuses the frame, a reply on a slot that awaits none
 * among them, or for a child the full child table refuses, which a session
 * that keeps the protocol never starts; the executor then stops the program.
 */
bool	erx_prog_channel_frame(size_t len, void *scratch, size_t scratch_len,
	    erx_prog_to_program_t *got);

#endif /* !LIBERX_PROGRAM_CHANNEL_H */
