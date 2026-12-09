/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The channel's send (channel.h).  The lane's writer state is guarded by
 * one mutex, which a sender holds while it looks at the room and puts,
 * and lets go of before every wait.  Each step is erx_prog_send_next's.
 *
 * A frame that fits the ring is put whole: a put writes all of it or none,
 * so its sender is never inside a record while it waits.  A larger frame
 * streams: its sender sets the stream's mark, the lane's open record,
 * under the lock, and puts it in parts, which the lane takes as room
 * frees, ringing the session before each wait so that it reads them.
 * Every other sender reads the mark as no room and waits for the close,
 * and the executor, which never waits, returns and is woken by the close;
 * so no other record starts inside the open one.  The streamer's waits
 * are closed: the open record is its obligation, and nothing may leave
 * it half-written, which would stall every later send.
 *
 * The wait for room is a wait on an object (wake.h): a sender reads its
 * wake word, puts itself on the channel's waiters and puts armed, which
 * publishes the room it needs, fences and looks once more, all under the
 * lock.  Once the session's read crosses that need it rings the doorbell,
 * and the executor takes the label and wakes the waiters under the same
 * lock, so it finds the sender on the list and bumps the word the sender
 * read, and the sender's sleep returns.  A woken sender takes the lock
 * and puts again, so a wake that brought too little room only sends it
 * back to wait.
 *
 * The lane has one need word, and each armed put overwrites it, so it
 * holds the need of the sender that published last.  While that sender
 * waits, its need's crossing wakes every waiter.  A sender that leaves
 * the lane, its frame written or the lane broken, may be the one whose
 * need is published, and the need of a sender still waiting then stands
 * nowhere; so a sender that leaves while others wait wakes them itself,
 * and each of them publishes its need again.
 */

#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/etf.h"
#include "erx/lane.h"
#include "liberx/backend/api.h"
#include "liberx/program/channel.h"
#include "liberx/program/inbound.h"
#include "liberx/program/wait.h"
#include "liberx/program/wake.h"

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
/* Under lock, once erx_prog_channel_open has readied it. */
static erx_lane_writer_t outbound;
/* Set by erx_prog_channel_open before any thread sends. */
static uint64_t doorbell;
/* The senders waiting for room, under lock. */
static erx_prog_waitq_t room_waiters;
/* Under lock: the stream's mark, set while a sender holds the lane's open record. */
static bool streaming;
/* The senders waiting for the open record's close, under lock. */
static erx_prog_waitq_t close_waiters;
/* Under lock: the executor's slot while its send waits for the close, else ERX_NO_EXECUTOR_SLOT. */
static uint32_t deferred_executor = ERX_NO_EXECUTOR_SLOT;
/* The reply slots and the workers waiting on them, under lock. */
static erx_prog_slots_t slots;
static erx_prog_waitq_t reply_waiters[ERX_PROFILE_SLOTS];	/* a slot's requester */
static erx_prog_waitq_t slot_waiters;				/* workers without a slot */
/*
 * The frames after the startup message: each slot's, holding the frame of
 * its reply while it is answered, and the executor's spare, which the next
 * frame is copied into; a reply's read swaps the spare with its slot's, so
 * the buffers stay a permutation and the spare is never a held reply's.
 * The pointers are under lock; the spare's bytes are the executor's alone.
 */
static uint8_t frames[ERX_PROFILE_SLOTS + 1][ERX_PROG_REPORT_MAX];
static uint8_t *slot_frame[ERX_PROFILE_SLOTS];
static uint8_t *spare;

bool
erx_prog_channel_open(void *own_side, const void *peer_side, uint64_t bell)
{
	doorbell = bell;
	streaming = false;
	deferred_executor = ERX_NO_EXECUTOR_SLOT;
	erx_prog_slots_init(&slots);
	for (unsigned at = 0; at < ERX_PROFILE_SLOTS; at++)
		slot_frame[at] = frames[at];
	spare = frames[ERX_PROFILE_SLOTS];
	return (erx_lane_writer_init(&outbound, own_side, peer_side, ERX_PROGRAM_LANE));
}

erx_prog_send_step_t
erx_prog_send_next(erx_prog_send_seen_t seen)
{
	const bool more = seen.put == 0 || seen.put == ERX_LANE_PUT_SHORT;

	if (seen.owner)
		return (more ? ERX_PROG_SEND_PART : ERX_PROG_SEND_CLOSE);
	if (!more)
		return (ERX_PROG_SEND_RETURN);
	if (seen.open)
		return (ERX_PROG_SEND_DEFER);
	if (!seen.fits)
		return (ERX_PROG_SEND_OPEN);
	return (seen.put == 0 ? ERX_PROG_SEND_PUT : ERX_PROG_SEND_ARM);
}

/* Outside the lock: rings the session when a put owes it. A failed ring is the session's to miss. */
static void
ring_owed(bool *ring)
{
	if (*ring)
		(void)erx_irq_trigger(doorbell);
	*ring = false;
}

/*
 * Under the lock: publishes the room the rest of the item needs with an
 * armed put and, still short, lets go of the lock, rings what the puts owe,
 * since the session may wait for those bytes before it frees room, and
 * waits until the executor announces room.  The wait is open for a whole
 * frame, which has written nothing, and closed for a stream's part.
 */
static erx_lane_put_status_t
room_wait(const erx_lane_item_t *item, bool *ring)
{
	const uint32_t seen = erx_prog_wake_seen();
	erx_prog_waiter_t me;
	erx_lane_put_status_t status;
	erx_lane_put_t put;

	erx_prog_waitq_join(&room_waiters, &me);
	status = erx_lane_put_armed(&outbound, item, &put);
	*ring = *ring || put.ring;
	if (status == ERX_LANE_PUT_SHORT) {
		(void)pthread_mutex_unlock(&lock);
		ring_owed(ring);
		erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
		(void)pthread_mutex_lock(&lock);
	}
	erx_prog_waitq_leave(&room_waiters, &me);
	return (status);
}

/* Under the lock: an open wait for the open record's close, the sender having written nothing. */
static void
close_wait(void)
{
	const uint32_t seen = erx_prog_wake_seen();
	erx_prog_waiter_t me;

	erx_prog_waitq_join(&close_waiters, &me);
	(void)pthread_mutex_unlock(&lock);
	erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
	(void)pthread_mutex_lock(&lock);
	erx_prog_waitq_leave(&close_waiters, &me);
}

/*
 * Puts the item, whole or streamed as fits says, until the lane takes its
 * last byte or refuses it, taking the steps erx_prog_send_next decides,
 * and returns DONE, REFUSED or MALFORMED, never SHORT.
 */
static erx_lane_put_status_t
frame_put(const erx_lane_item_t *item, bool fits)
{
	erx_prog_send_seen_t seen = { .fits = fits };
	uint32_t executor = ERX_NO_EXECUTOR_SLOT;
	bool ring = false;
	erx_lane_put_t put;

	(void)pthread_mutex_lock(&lock);
	for (;;) {
		seen.open = streaming;
		switch (erx_prog_send_next(seen)) {
		case ERX_PROG_SEND_PUT:
			/* A lane with room takes the frame without publishing a need, which would cost a ring. */
			seen.put = erx_lane_put(&outbound, item, &put);
			ring = put.ring;
			continue;
		case ERX_PROG_SEND_ARM:
		case ERX_PROG_SEND_PART:
			seen.put = room_wait(item, &ring);
			continue;
		case ERX_PROG_SEND_DEFER:
			close_wait();
			continue;
		case ERX_PROG_SEND_OPEN:
			streaming = seen.owner = true;
			continue;
		case ERX_PROG_SEND_CLOSE:
			streaming = false;
			erx_prog_waitq_wake(&close_waiters);
			executor = deferred_executor;
			deferred_executor = ERX_NO_EXECUTOR_SLOT;
			break;
		case ERX_PROG_SEND_RETURN:
			break;
		}
		break;
	}
	/* This sender leaves: a need it published stands for none of those still waiting. */
	erx_prog_waitq_wake(&room_waiters);
	(void)pthread_mutex_unlock(&lock);
	/* The session may wait for the record's last bytes, and the executor for the close. */
	ring_owed(&ring);
	if (executor != ERX_NO_EXECUTOR_SLOT)
		(void)erx_executor_wake(executor);
	return (seen.put);
}

int
erx_prog_channel_send(const erx_lane_iov_t *iov, size_t iovcnt)
{
	const erx_lane_item_t whole = { .iov = iov, .iovcnt = iovcnt, .kind = ERX_REC_FRAME, .whole = true };
	erx_lane_item_t item = whole;
	size_t len = 0;

	for (size_t at = 0; at < iovcnt; at++) {
		if (__builtin_add_overflow(len, iov[at].len, &len) || len > ERX_PROG_FRAME_MAX)
			return (ERX_ERANGE);
	}
	/* A frame past the ring goes in parts, the lane taking the same item at every put. */
	item.whole = len <= ERX_PROG_WHOLE_MAX;
	switch (frame_put(&item, item.whole)) {
	case ERX_LANE_PUT_DONE:
		return (ERX_OK);
	case ERX_LANE_PUT_REFUSED:
		return (ERX_ERANGE);
	case ERX_LANE_PUT_SHORT:	/* frame_put never returns it */
	case ERX_LANE_PUT_MALFORMED:
		break;
	}
	return (ERX_EDEAD);
}

void
erx_prog_channel_room(void)
{
	(void)pthread_mutex_lock(&lock);
	erx_prog_waitq_wake(&room_waiters);
	(void)pthread_mutex_unlock(&lock);
}

/*
 * Under the lock, until the calling worker holds a slot for request: takes
 * a free one, or joins those waiting for one and waits, as room_wait waits
 * for room.
 */
static unsigned
slot_take(uint16_t request)
{
	unsigned slot;

	while ((slot = erx_prog_slot_take(&slots, request)) == ERX_PROFILE_SLOTS) {
		const uint32_t seen = erx_prog_wake_seen();
		erx_prog_waiter_t me;

		erx_prog_waitq_join(&slot_waiters, &me);
		(void)pthread_mutex_unlock(&lock);
		erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
		(void)pthread_mutex_lock(&lock);
		erx_prog_waitq_leave(&slot_waiters, &me);
	}
	return (slot);
}

/*
 * Under the lock, until the reply to the request on slot is there: a closed
 * wait, since the request in flight is the thread's obligation, and with no
 * deadline (docs/design-programs.md, "Open and closed waits").
 */
static void
reply_wait(unsigned slot)
{
	while (!erx_prog_slot_answered(&slots, slot)) {
		const uint32_t seen = erx_prog_wake_seen();
		erx_prog_waiter_t me;

		erx_prog_waitq_join(&reply_waiters[slot], &me);
		(void)pthread_mutex_unlock(&lock);
		erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
		(void)pthread_mutex_lock(&lock);
		erx_prog_waitq_leave(&reply_waiters[slot], &me);
	}
}

/*
 * The request's frame as two pieces, its envelope in envelope and its value:
 * {Tag, Version, Slot, Value}, the value's own version byte giving way to the envelope's.
 */
static void
request_iov(unsigned slot, const uint8_t *value, size_t len, uint8_t envelope[ERX_PROG_ENVELOPE_MAX],
    erx_lane_iov_t iov[2])
{
	const erx_profile_frame_t *const frame = &erx_prog_profile.frames[ERX_PROG_FRAME_REQUEST];
	erx_etf_writer_t writer;
	size_t envelope_len;

	erx_etf_writer_init(&writer, envelope, ERX_PROG_ENVELOPE_MAX);
	erx_etf_put_tuple(&writer, 4);
	erx_etf_put_atom(&writer, frame->tag, strlen(frame->tag));
	erx_etf_put_integer(&writer, (int64_t)erx_prog_profile.version);
	erx_etf_put_integer(&writer, slot);
	if (!erx_etf_writer_done(&writer, &envelope_len))
		envelope_len = 0;	/* not reached: ERX_PROG_ENVELOPE_MAX holds it */
	iov[0] = (erx_lane_iov_t){ .base = envelope, .len = envelope_len };
	iov[1] = (erx_lane_iov_t){ .base = value + 1, .len = len - 1 };
}

int
erx_prog_channel_request(
uint16_t request, const uint8_t *value, size_t len,
    erx_prog_reply_fn_t *fn, void *arg)
{
	uint8_t envelope[ERX_PROG_ENVELOPE_MAX];
	erx_lane_iov_t iov[2];
	unsigned slot;
	int status;

	(void)pthread_mutex_lock(&lock);
	slot = slot_take(request);
	(void)pthread_mutex_unlock(&lock);
	request_iov(slot, value, len, envelope, iov);
	status = erx_prog_channel_send(iov, 2);

	(void)pthread_mutex_lock(&lock);
	if (status == ERX_OK) {
		reply_wait(slot);
		/* The answered slot is the requester's: no reply lands on it, and the spare is never its buffer. */
		(void)pthread_mutex_unlock(&lock);
		fn(&slots.replies[slot], arg);
		(void)pthread_mutex_lock(&lock);
	}
	erx_prog_slot_release(&slots, slot);
	erx_prog_waitq_wake(&slot_waiters);
	(void)pthread_mutex_unlock(&lock);
	return (status);
}

int
erx_prog_channel_executor_request(uint16_t request, const uint8_t *value, size_t len)
{
	const unsigned slot = ERX_PROG_EXECUTOR_SLOT;
	uint8_t envelope[ERX_PROG_ENVELOPE_MAX];
	erx_lane_iov_t iov[2];
	const erx_lane_item_t item = { .iov = iov, .iovcnt = 2, .kind = ERX_REC_FRAME, .whole = true };
	erx_lane_put_status_t status;
	erx_lane_put_t put;

	request_iov(slot, value, len, envelope, iov);
	(void)pthread_mutex_lock(&lock);
	if (!erx_prog_executor_slot_take(&slots, request)) {
		(void)pthread_mutex_unlock(&lock);
		return (ERX_EWOULDBLOCK);
	}
	if (erx_prog_send_next((erx_prog_send_seen_t){ .fits = true, .open = streaming }) == ERX_PROG_SEND_DEFER) {
		/* Another sender's record is open: its close wakes the executor to try again. */
		deferred_executor = erx_executor_slot();
		status = ERX_LANE_PUT_SHORT;
	} else {
		status = erx_lane_put(&outbound, &item, &put);
		if (status == ERX_LANE_PUT_SHORT)
			status = erx_lane_put_armed(&outbound, &item, &put);
	}
	/* The slot awaits a reply only to a frame that went. */
	if (status != ERX_LANE_PUT_DONE)
		erx_prog_slot_release(&slots, slot);
	/* As frame_put leaves: a need this put stored stands for none of the senders waiting. */
	erx_prog_waitq_wake(&room_waiters);
	(void)pthread_mutex_unlock(&lock);
	switch (status) {
	case ERX_LANE_PUT_DONE:
		if (put.ring)
			(void)erx_irq_trigger(doorbell);
		return (ERX_OK);
	case ERX_LANE_PUT_SHORT:
		return (ERX_EWOULDBLOCK);
	case ERX_LANE_PUT_REFUSED:
		return (ERX_ERANGE);
	case ERX_LANE_PUT_MALFORMED:
		break;
	}
	return (ERX_EDEAD);
}

bool
erx_prog_channel_executor_answered(void)
{
	bool answered;

	(void)pthread_mutex_lock(&lock);
	answered = erx_prog_slot_answered(&slots, ERX_PROG_EXECUTOR_SLOT);
	if (answered)
		erx_prog_slot_release(&slots, ERX_PROG_EXECUTOR_SLOT);
	(void)pthread_mutex_unlock(&lock);
	return (answered);
}

uint8_t *
erx_prog_channel_buffer(void)
{
	uint8_t *buffer;

	(void)pthread_mutex_lock(&lock);
	buffer = spare;
	(void)pthread_mutex_unlock(&lock);
	return (buffer);
}

bool
erx_prog_channel_frame(size_t len, void *scratch, size_t scratch_len,
    erx_prog_to_program_t *got)
{
	bool read;

	(void)pthread_mutex_lock(&lock);
	read = erx_prog_inbound_read(&slots, spare, len, scratch, scratch_len, got);
	/*
	 * A spawn's child enters the child table under the lock its requester reads the
	 * reply under, so a spawner that waits for it at once never finds it missing; and
	 * in channel order, before any report about it (wait.h).
	 */
	if (read && got->frame == ERX_PROG_FRAME_REPLY && got->u.reply.request == ERX_PROG_REQUEST_SPAWN &&
	    got->u.reply.u.spawn.which == ERX_PROG_SPAWN_REPLY_OK)
		read = erx_prog_child_started(got->u.reply.u.spawn.u.ok.process_id);
	if (read && got->frame == ERX_PROG_FRAME_REPLY) {
		uint8_t *const kept = spare;

		spare = slot_frame[got->slot];
		slot_frame[got->slot] = kept;
		erx_prog_waitq_wake(&reply_waiters[got->slot]);
	}
	(void)pthread_mutex_unlock(&lock);
	return (read);
}
