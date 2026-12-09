/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host driver of the channel's send (liberx/program/channel.h,
 * test/host/prog_channel_test.rb).  It plays the session, the outbound
 * lane's reader, over two sides in its own memory, and the backend calls
 * the send makes: erx_irq_trigger counts rings, and erx_umtx_wait and
 * erx_umtx_wake are a futex over one mutex and condition variable, which
 * count the sleeps they start.  argv[1] names one case, which prints
 * "ok CASE" and exits 0, or prints "FAIL CASE: why" and exits 1:
 *   whole	one frame is written whole, as one frame record
 *   first	the first frame rings the session, which has not read the
 *		lane yet: a fresh lane's reader waits for its first record
 *   wait	a send without room for its whole frame writes nothing and
 *		sleeps; a room announcement that brought too little sends it back to
 *		sleep; the reader's freeing of the room wakes it and the frame
 *		arrives whole
 *   two	two senders' frames, of sizes up to most of the ring, arrive
 *		whole and in each sender's order, never interleaved
 *   cut	a sender sleeping for room has written nothing of its frame, so
 *		another sender's smaller frame that fits meanwhile arrives
 *		whole and before it, and its own after it, whole
 *   waiters	two senders wait, the smaller frame's need published last;
 *		its crossing wakes both, the larger sender publishes its need
 *		again and sleeps, then the smaller one publishes its own, takes
 *		the room and leaves: the larger is still woken once the reader
 *		frees its room
 *   large	a frame that fills the ring exactly is written whole; one byte
 *		more, and one of ERX_PROG_FRAME_MAX, stream through the ring
 *		and arrive whole, each byte put once; one past
 *		ERX_PROG_FRAME_MAX is refused with ERX_ERANGE and writes nothing
 *   defer	while a stream's record is open, another sender writes
 *		nothing and sleeps; the stream's close wakes it, and its frame
 *		arrives whole after the stream's
 *   executor	the executor's send during a stream sends nothing and
 *		answers ERX_EWOULDBLOCK; the stream's close wakes the
 *		executor once, and its send then goes
 *   step	the send's decision (erx_prog_send_next) over every input:
 *		a sender other than the record's owner never puts while it
 *		is open, the owner only puts parts and closes, a frame that
 *		fits never streams and one that does not never goes whole,
 *		and only a final put ends a send
 *   kill	erx_prog_kill sends {kill, Pid, Signal} on a slot and waits:
 *		a reply on another slot is refused, the reply on its slot
 *		is returned, an error negated, and a second one is refused
 *   probe	erx_prog_kill with signal 0 sends {probe, Pid} on a slot
 *		and returns its reply: 0 for ok, an error negated
 *   local	a kill or probe of a process group, a kill of an
 *		unlisted signal, and either of the session, are answered
 *		without a request
 *   slots	with every worker slot held, one more kill waits for a slot
 *		and takes the one a reply frees; no request uses the
 *		executor's slot or a held one
 *   keep	while a requester's callback runs on its reply, the frame's
 *		buffer stays with its slot: the executor copies the next
 *		frames, another slot's reply among them, into other buffers
 *   childwait	wait4 fails with ECHILD without children and returns 0
 *		under WNOHANG while one runs; a blocked wait4 returns the
 *		child and its status once its exit is recorded, after
 *		{waited, Pid, N} on a worker slot is answered
 *   reap	with SIGCHLD ignored, ended children are no wait's, and the
 *		executor sends their {waited} on its own slot, one at a
 *		time, each after the last one's reply
 *   spawned	a spawn's {ok, Pid} reaches its requester with the child
 *		already in the table: a wait made as soon as the request
 *		returns sees the child run, never ECHILD
 * The driver plays the executor too, handing replies to
 * erx_prog_channel_frame.  Every case ends within its deadline: alarm stops
 * a driver whose send never returns.
 */

#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <signal.h>
#include <sys/wait.h>

#include <erx/prog_profile.h>

#include "erx/abi.h"
#include "erx/etf.h"
#include "erx/lane.h"
#include "liberx/backend/api.h"
#include "liberx/program/channel.h"
#include "liberx/program/inbound.h"
#include "liberx/program/program.h"
#include "liberx/program/signal.h"
#include "liberx/program/wait.h"

#define DEADLINE_S	60
#define HEADER		16	/* a frame record's header, as lane.h lays it out */
#define WAIT_FRAME	5000
#define TWO_FRAMES	300
#define EXECUTOR_SLOT	5

static pthread_mutex_t futex_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t futex_cond = PTHREAD_COND_INITIALIZER;
static _Atomic uint32_t sleeps;
static _Atomic uint32_t rings;
/* A sender's pause after each wake, so a case can order two woken senders. */
static _Thread_local unsigned wake_delay_us;

static unsigned char *own_side, *peer_side;
static erx_lane_reader_t session;
/* The executor's wakes (erx_executor_wake), and the slot the last one named. */
static _Atomic uint32_t executor_wakes;
static _Atomic uint32_t executor_woken;
static const char *running;

int
erx_umtx_wait(uint64_t addr, uint32_t expected, uint64_t deadline)
{
	_Atomic uint32_t *const word = (_Atomic uint32_t *)(uintptr_t)addr;

	(void)deadline;
	pthread_mutex_lock(&futex_lock);
	if (atomic_load(word) == expected) {
		atomic_fetch_add(&sleeps, 1);
		while (atomic_load(word) == expected)
			pthread_cond_wait(&futex_cond, &futex_lock);
	}
	pthread_mutex_unlock(&futex_lock);
	if (wake_delay_us != 0)
		usleep(wake_delay_us);
	return (ERX_OK);
}

int
erx_umtx_wake(uint64_t addr, uint32_t count)
{
	(void)addr;
	(void)count;
	pthread_mutex_lock(&futex_lock);
	pthread_cond_broadcast(&futex_cond);
	pthread_mutex_unlock(&futex_lock);
	return (0);
}

int
erx_irq_trigger(uint64_t irq)
{
	(void)irq;
	atomic_fetch_add(&rings, 1);
	return (ERX_OK);
}

uint32_t
erx_executor_slot(void)
{
	return (EXECUTOR_SLOT);
}

int
erx_executor_wake(uint32_t slot)
{
	atomic_store(&executor_woken, slot);
	atomic_fetch_add(&executor_wakes, 1);
	return (ERX_OK);
}

static _Noreturn void
fail(const char *why)
{
	printf("FAIL %s: %s\n", running, why);
	exit(1);
}

static void
pause_briefly(void)
{
	const struct timespec ts = { .tv_sec = 0, .tv_nsec = 200000 };

	nanosleep(&ts, NULL);
}

/* The byte at offset of the frame seq of sender: each frame's bytes say whose it is and where. */
static unsigned char
pattern(unsigned sender, unsigned seq, size_t offset)
{
	return ((unsigned char)(sender * 131 + seq * 7 + offset * 13 + (offset >> 8)));
}

static size_t
frame_fill(unsigned char *frame, unsigned sender, unsigned seq, size_t len)
{
	for (size_t at = 0; at < len; at++)
		frame[at] = pattern(sender, seq, at);
	return (len);
}

/*
 * Reads the next whole record into buf, in takes of at most chunk bytes, and
 * announces room, as the executor does on the channel's label, whenever a
 * take crosses the need a sender published. False when nothing is published.
 */
static bool
record_read(unsigned char *buf, size_t room, size_t chunk, uint32_t *len)
{
	erx_lane_part_t part;
	size_t have = 0;
	erx_lane_status_t got;

	got = erx_lane_take(&session, NULL, 0, &part);
	if (got == ERX_LANE_EMPTY)
		return (false);
	if (got != ERX_LANE_TOOK || !part.opened || part.kind != ERX_REC_FRAME || part.zero != 0 || part.len > room)
		fail("a record header that is not a frame's");
	if (part.ring)
		erx_prog_channel_room();
	*len = part.len;
	while (!part.closed) {
		const size_t want = part.len - have < chunk ? part.len - have : chunk;

		got = erx_lane_take(&session, buf + have, want, &part);
		if (got == ERX_LANE_EMPTY) {
			pause_briefly();
			continue;
		}
		if (got != ERX_LANE_TOOK || part.opened)
			fail("a record cut by another");
		have += part.copied;
		if (part.ring)
			erx_prog_channel_room();
	}
	return (true);
}

static void
check_frame(const unsigned char *buf, uint32_t len, unsigned sender, unsigned seq, size_t want)
{
	if (len != want)
		fail("a frame of the wrong length");
	for (size_t at = 0; at < len; at++) {
		if (buf[at] != pattern(sender, seq, at))
			fail("a frame's bytes are not its own");
	}
}

static int
send_one(unsigned sender, unsigned seq, size_t len)
{
	static _Thread_local unsigned char frame[ERX_PROGRAM_LANE + 1];
	const erx_lane_iov_t iov[] = {
		{ .base = frame, .len = len / 3 },
		{ .base = frame + len / 3, .len = len - len / 3 },
	};

	frame_fill(frame, sender, seq, len);
	return (erx_prog_channel_send(iov, 2));
}

static void
case_whole(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	uint32_t len;

	if (send_one(1, 1, 100) != ERX_OK)
		fail("the send failed");
	if (!record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("nothing was written");
	check_frame(buf, len, 1, 1, 100);
	if (record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("more than one record was written");
}

static void
case_first(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	uint32_t len;

	if (send_one(1, 1, 100) != ERX_OK)
		fail("the send failed");
	if (atomic_load(&rings) != 1)
		fail("the first frame did not ring the session");
	if (!record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("nothing was written");
	check_frame(buf, len, 1, 1, 100);
}

static _Atomic int wait_status = 1;
static _Atomic bool wait_done;

static void *
wait_sender(void *unused)
{
	(void)unused;
	atomic_store(&wait_status, send_one(1, 4, WAIT_FRAME));
	atomic_store(&wait_done, true);
	return (NULL);
}

static void
sleeps_reach(uint32_t count)
{
	for (unsigned tries = 0; atomic_load(&sleeps) < count; tries++) {
		if (atomic_load(&wait_done))
			fail("the send returned without room for its frame");
		if (tries == 50000)
			fail("the send never slept");
		pause_briefly();
	}
}

static void
case_wait(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	pthread_t sender;
	uint32_t len;

	/* Three frames leave less room than a fourth's record. */
	for (unsigned seq = 1; seq <= 3; seq++) {
		if (send_one(1, seq, WAIT_FRAME) != ERX_OK)
			fail("a send into room failed");
	}
	pthread_create(&sender, NULL, wait_sender, NULL);
	sleeps_reach(1);
	/* A bump that brought no room: the sender looks again and sleeps again. */
	erx_prog_channel_room();
	sleeps_reach(2);
	if (atomic_load(&wait_done))
		fail("the send returned after a bump that brought no room");
	/* The reader frees room in small takes and announces it only when a take crosses the need. */
	for (unsigned seq = 1; seq <= 3; seq++) {
		if (!record_read(buf, sizeof(buf), 512, &len))
			fail("a written frame is missing");
		check_frame(buf, len, 1, seq, WAIT_FRAME);
	}
	pthread_join(sender, NULL);
	if (atomic_load(&wait_status) != ERX_OK)
		fail("the woken send failed");
	if (!record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("the woken send wrote nothing");
	check_frame(buf, len, 1, 4, WAIT_FRAME);
}

#define BIG_FRAME	8000
#define SMALL_FRAME	2000

static _Atomic bool small_done;
static unsigned announced;

static void *
big_sender(void *unused)
{
	(void)unused;
	if (send_one(2, 1, BIG_FRAME) != ERX_OK)
		fail("the larger send failed");
	return (NULL);
}

/*
 * The smaller sender; its argument is the delay in microseconds after each of its wakes. A
 * delay lets it reach the lock after the larger sender, woken with it, has slept again; none
 * lets it send at once.
 */
static void *
small_sender(void *delay_us)
{
	wake_delay_us = (unsigned)(uintptr_t)delay_us;
	if (send_one(3, 1, SMALL_FRAME) != ERX_OK)
		fail("the smaller send failed");
	atomic_store(&small_done, true);
	return (NULL);
}

/*
 * Takes the next part of the lane, at most 512 body bytes, into the record
 * being assembled in buf, and announces room, counting it, when the take
 * crossed a need.  The closed record's length, or 0 when none closed;
 * *empty when nothing was published.
 */
static uint32_t
part_take(unsigned char *buf, bool *empty)
{
	static size_t have;
	static uint32_t len;
	erx_lane_part_t part;
	erx_lane_status_t got;

	if (session.phase != ERX_LANE_IN_BODY)
		got = erx_lane_take(&session, NULL, 0, &part);
	else
		got = erx_lane_take(&session, buf + have, len - have < 512 ? len - have : 512, &part);
	*empty = got == ERX_LANE_EMPTY;
	if (*empty)
		return (0);
	if (got != ERX_LANE_TOOK)
		fail("the lane failed");
	if (part.ring) {
		announced++;
		erx_prog_channel_room();
	}
	if (part.opened) {
		if (part.kind != ERX_REC_FRAME || part.len > ERX_PROGRAM_LANE)
			fail("a record header that is not a frame's");
		len = part.len;
		have = 0;
	}
	have += part.copied;
	return (part.closed ? len : 0);
}

static void
case_waiters(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	pthread_t big, small;
	unsigned seq = 1, idle = 0;
	bool empty, big_read = false, small_read = false;

	for (unsigned at = 1; at <= 3; at++) {
		if (send_one(1, at, WAIT_FRAME) != ERX_OK)
			fail("a send into room failed");
	}
	pthread_create(&big, NULL, big_sender, NULL);
	sleeps_reach(1);
	pthread_create(&small, NULL, small_sender, (void *)(uintptr_t)100000);
	sleeps_reach(2);
	/* Frees room only up to the first announcement, the smaller need's crossing, and lets the smaller send leave. */
	while (announced == 0) {
		(void)part_take(buf, &empty);
		if (empty)
			fail("the lane ran dry before the smaller need was crossed");
	}
	for (unsigned tries = 0; !atomic_load(&small_done); tries++) {
		if (tries == 50000)
			fail("the smaller send never finished");
		pause_briefly();
	}
	while (!big_read || !small_read) {
		const uint32_t len = part_take(buf, &empty);

		if (empty) {
			if (++idle == 10000)
				fail("a waiting sender was never woken");
			pause_briefly();
			continue;
		}
		idle = 0;
		if (len == WAIT_FRAME) {
			check_frame(buf, len, 1, seq++, WAIT_FRAME);
		} else if (len == BIG_FRAME) {
			check_frame(buf, len, 2, 1, BIG_FRAME);
			big_read = true;
		} else if (len == SMALL_FRAME) {
			check_frame(buf, len, 3, 1, SMALL_FRAME);
			small_read = true;
		} else if (len != 0) {
			fail("a frame no sender sent");
		}
	}
	pthread_join(big, NULL);
	pthread_join(small, NULL);
}

static void
case_cut(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	static const struct {
		unsigned	sender, seq;
		size_t		len;
	} order[] = {
		{ 1, 2, WAIT_FRAME }, { 1, 3, WAIT_FRAME }, { 3, 1, SMALL_FRAME }, { 2, 1, BIG_FRAME },
	};
	pthread_t big, small;
	uint32_t len;

	for (unsigned seq = 1; seq <= 3; seq++) {
		if (send_one(1, seq, WAIT_FRAME) != ERX_OK)
			fail("a send into room failed");
	}
	/* The larger frame finds too little room and its sender sleeps. */
	pthread_create(&big, NULL, big_sender, NULL);
	sleeps_reach(1);
	/* The first frame's read frees room for the smaller frame but not the larger, so no ring wakes the sleeper. */
	if (!record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("a written frame is missing");
	check_frame(buf, len, 1, 1, WAIT_FRAME);
	/* The smaller frame fits beside a sleeping sender, which must have left nothing of its own frame behind. */
	pthread_create(&small, NULL, small_sender, (void *)(uintptr_t)0);
	for (unsigned tries = 0; !atomic_load(&small_done); tries++) {
		if (tries == 50000)
			fail("the smaller send never finished");
		pause_briefly();
	}
	for (size_t at = 0; at < sizeof(order) / sizeof(order[0]); at++) {
		for (unsigned idle = 0; !record_read(buf, sizeof(buf), 512, &len); idle++) {
			if (idle == 50000)
				fail("a waiting sender was never woken");
			pause_briefly();
		}
		check_frame(buf, len, order[at].sender, order[at].seq, order[at].len);
	}
	pthread_join(big, NULL);
	pthread_join(small, NULL);
}

/* The size of frame seq of sender: up to three quarters of the ring, so senders often wait. */
static size_t
two_size(unsigned sender, unsigned seq)
{
	return (1 + (sender * 7919u + seq * 104729u) % (ERX_PROGRAM_LANE * 3 / 4));
}

static void *
two_sender(void *arg)
{
	const unsigned sender = (unsigned)(uintptr_t)arg;

	for (unsigned seq = 0; seq < TWO_FRAMES; seq++) {
		if (send_one(sender, seq, two_size(sender, seq)) != ERX_OK) {
			printf("FAIL two: sender %u's send %u failed\n", sender, seq);
			exit(1);
		}
	}
	return (NULL);
}

/* Whether buf holds, whole, the frame seq of sender, which the sender has not finished yet. */
static bool
frame_is(const unsigned char *buf, uint32_t len, unsigned sender, unsigned seq)
{
	if (seq >= TWO_FRAMES || len != two_size(sender, seq))
		return (false);
	for (size_t at = 0; at < len; at++) {
		if (buf[at] != pattern(sender, seq, at))
			return (false);
	}
	return (true);
}

static void
case_two(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	unsigned next[3] = { 0, 0, 0 };
	pthread_t senders[2];
	uint32_t len;

	for (unsigned at = 0; at < 2; at++)
		pthread_create(&senders[at], NULL, two_sender, (void *)(uintptr_t)(at + 1));
	while (next[1] < TWO_FRAMES || next[2] < TWO_FRAMES) {
		unsigned sender;

		if (!record_read(buf, sizeof(buf), 1000, &len)) {
			pause_briefly();
			continue;
		}
		if (frame_is(buf, len, 1, next[1]))
			sender = 1;
		else if (frame_is(buf, len, 2, next[2]))
			sender = 2;
		else
			fail("a frame that is neither sender's next, whole");
		next[sender]++;
	}
	for (unsigned at = 0; at < 2; at++)
		pthread_join(senders[at], NULL);
	if (record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("a frame past the senders' last");
}

static bool	record_ready(void);

/* A streamed frame's bytes, at most ERX_PROG_FRAME_MAX + 1, built once by the sender before it sends. */
typedef struct streamer {
	unsigned	sender, seq;
	size_t		len;
	_Atomic int	status;
	_Atomic bool	done;
} streamer_t;

static void *
streamer_main(void *arg)
{
	streamer_t *const st = arg;
	unsigned char *const frame = malloc(st->len);
	const erx_lane_iov_t iov[] = {
		{ .base = frame, .len = st->len / 2 },
		{ .base = frame + st->len / 2, .len = st->len - st->len / 2 },
	};

	if (frame == NULL)
		fail("malloc");
	frame_fill(frame, st->sender, st->seq, st->len);
	atomic_store(&st->status, erx_prog_channel_send(iov, 2));
	atomic_store(&st->done, true);
	free(frame);
	return (NULL);
}

/* Reads the next whole record, waiting for it, in parts of 4 KiB at most; a send that never ends fails. */
static uint32_t
record_wait(unsigned char *buf, size_t room)
{
	uint32_t len;

	for (unsigned idle = 0; !record_read(buf, room, 4096, &len); idle++) {
		if (idle == 50000)
			fail("a waiting sender was never woken");
		pause_briefly();
	}
	return (len);
}

/*
 * Streams frame seq of sender, len bytes, through a sender thread while
 * this thread reads it, and checks it arrives whole as one record.
 */
static void
stream_one(unsigned char *buf, unsigned seq, size_t len)
{
	streamer_t st = { .sender = 1, .seq = seq, .len = len };
	pthread_t thread;

	pthread_create(&thread, NULL, streamer_main, &st);
	check_frame(buf, record_wait(buf, ERX_PROG_FRAME_MAX), 1, seq, len);
	pthread_join(thread, NULL);
	if (atomic_load(&st.status) != ERX_OK)
		fail("a streamed send failed");
}

static void
case_large(void)
{
	unsigned char *const buf = malloc(ERX_PROG_FRAME_MAX);
	const uint64_t start = session.pos;
	uint32_t len;

	if (buf == NULL)
		fail("malloc");
	if (send_one(1, 1, ERX_PROG_WHOLE_MAX) != ERX_OK || !record_read(buf, ERX_PROG_FRAME_MAX, 512, &len))
		fail("a frame that fills the ring was not written");
	check_frame(buf, len, 1, 1, ERX_PROG_WHOLE_MAX);
	stream_one(buf, 2, ERX_PROG_WHOLE_MAX + 1);
	stream_one(buf, 3, ERX_PROG_FRAME_MAX);
	/* Each byte crossed the lane once: the session read three records of exactly these lengths. */
	if (session.pos - start != 3 * HEADER + ((ERX_PROG_WHOLE_MAX + 15) & ~(size_t)15) +
	    ((ERX_PROG_WHOLE_MAX + 1 + 15) & ~(size_t)15) + ERX_PROG_FRAME_MAX)
		fail("the lane carried more than the frames");
	{
		streamer_t st = { .sender = 1, .seq = 4, .len = ERX_PROG_FRAME_MAX + 1 };

		streamer_main(&st);
		if (atomic_load(&st.status) != ERX_ERANGE)
			fail("a frame past ERX_PROG_FRAME_MAX was not refused with ERX_ERANGE");
	}
	if (record_ready())
		fail("a refused frame wrote a record");
	free(buf);
}

static void
case_defer(void)
{
	unsigned char *const buf = malloc(ERX_PROG_FRAME_MAX);
	streamer_t big = { .sender = 1, .seq = 1, .len = 4 * ERX_PROGRAM_LANE };
	streamer_t small = { .sender = 2, .seq = 1, .len = 100 };
	pthread_t threads[2];

	if (buf == NULL)
		fail("malloc");
	/* The stream fills the ring and sleeps inside its record. */
	pthread_create(&threads[0], NULL, streamer_main, &big);
	sleeps_reach(1);
	/* The other sender finds the record open, writes nothing, and sleeps for its close. */
	pthread_create(&threads[1], NULL, streamer_main, &small);
	sleeps_reach(2);
	if (atomic_load(&small.done))
		fail("a sender went while another's record was open");
	check_frame(buf, record_wait(buf, ERX_PROG_FRAME_MAX), 1, 1, big.len);
	check_frame(buf, record_wait(buf, ERX_PROG_FRAME_MAX), 2, 1, small.len);
	for (unsigned at = 0; at < 2; at++)
		pthread_join(threads[at], NULL);
	if (atomic_load(&big.status) != ERX_OK || atomic_load(&small.status) != ERX_OK)
		fail("a send failed");
	free(buf);
}

static void
case_executor(void)
{
	static const uint8_t value[] = { ERX_ETF_VERSION, 97, 7 };	/* 7 */
	unsigned char *const buf = malloc(ERX_PROG_FRAME_MAX);
	streamer_t big = { .sender = 1, .seq = 1, .len = 2 * ERX_PROGRAM_LANE };
	pthread_t thread;
	uint32_t len;

	if (buf == NULL)
		fail("malloc");
	pthread_create(&thread, NULL, streamer_main, &big);
	sleeps_reach(1);
	if (erx_prog_channel_executor_request(ERX_PROG_REQUEST_WAITED, value, sizeof(value)) != ERX_EWOULDBLOCK)
		fail("the executor's send went while another's record was open");
	if (atomic_load(&executor_wakes) != 0)
		fail("the executor was woken before the close");
	check_frame(buf, record_wait(buf, ERX_PROG_FRAME_MAX), 1, 1, big.len);
	pthread_join(thread, NULL);
	if (atomic_load(&executor_wakes) != 1 || atomic_load(&executor_woken) != EXECUTOR_SLOT)
		fail("the stream's close did not wake the executor once");
	if (erx_prog_channel_executor_request(ERX_PROG_REQUEST_WAITED, value, sizeof(value)) != ERX_OK ||
	    !record_read(buf, ERX_PROG_FRAME_MAX, 512, &len))
		fail("the executor's send did not go after the close");
	free(buf);
}

/* The send's decision over every input; each property names what it keeps from happening. */
static void
case_step(void)
{
	static const erx_lane_put_status_t puts[] = { 0, ERX_LANE_PUT_DONE, ERX_LANE_PUT_SHORT,
	    ERX_LANE_PUT_REFUSED, ERX_LANE_PUT_MALFORMED };

	for (unsigned bits = 0; bits < 8; bits++) {
		for (size_t at = 0; at < sizeof(puts) / sizeof(puts[0]); at++) {
			const erx_prog_send_seen_t seen = { .fits = bits & 1, .owner = bits & 2, .open = bits & 4,
			    .put = puts[at] };
			const erx_prog_send_step_t step = erx_prog_send_next(seen);
			const bool more = seen.put == 0 || seen.put == ERX_LANE_PUT_SHORT;
			const bool ends = step == ERX_PROG_SEND_RETURN || step == ERX_PROG_SEND_CLOSE;

			if (seen.owner && !seen.open)
				continue;	/* the owner's mark is set: not a state the send reaches */
			if (ends == more)
				fail("a send ends before its last put, or goes on after it");
			if (seen.owner != (step == ERX_PROG_SEND_PART || step == ERX_PROG_SEND_CLOSE))
				fail("only the open record's owner puts parts and closes it");
			if (seen.open && !seen.owner && more && step != ERX_PROG_SEND_DEFER)
				fail("a sender puts while another's record is open");
			if (!seen.open && step == ERX_PROG_SEND_DEFER)
				fail("a sender waits for a close with no record open");
			if (seen.fits ? step == ERX_PROG_SEND_OPEN : step == ERX_PROG_SEND_PUT || step == ERX_PROG_SEND_ARM)
				fail("a frame that fits streams, or one that does not goes whole");
			if ((step == ERX_PROG_SEND_ARM) != (seen.fits && !seen.open && seen.put == ERX_LANE_PUT_SHORT))
				fail("a whole frame waits for room without a short put, or puts again without one");
		}
	}
}

int
erx_space_stop(uint64_t space, int64_t status)
{
	(void)space;
	(void)status;
	fail("the program stopped");
}

/* A kill request made on a thread of its own: its target, signal and what erx_prog_kill returned. */
typedef struct killer {
	pthread_t	thread;
	int		pid;
	int		signo;
	_Atomic int	result;
	_Atomic bool	done;
} killer_t;

static void *
killer_main(void *arg)
{
	killer_t *const k = arg;

	atomic_store(&k->result, erx_prog_kill(k->pid, k->signo));
	atomic_store(&k->done, true);
	return (NULL);
}

static void
killer_start(killer_t *k, int pid, int signo)
{
	k->pid = pid;
	k->signo = signo;
	atomic_store(&k->done, false);
	if (pthread_create(&k->thread, NULL, killer_main, k) != 0)
		fail("pthread_create");
}

/* Reads the next request as the handler's session does, the slot it came on into *slot. */
static erx_prog_request_t
request_read(uint8_t *slot)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	static unsigned char scratch[4096];
	erx_profile_refusal_t refusal;
	erx_prog_request_t request;
	uint32_t len;

	while (!record_read(buf, sizeof(buf), sizeof(buf), &len))
		pause_briefly();
	if (erx_prog_scratch_bytes(len) > sizeof(scratch) ||
	    !erx_prog_check_request(buf, len, scratch, sizeof(scratch), slot, &request, &refusal))
		fail("a request the handler's grammar refuses");
	return (request);
}

/*
 * Hands the executor {erx_prog, 1, Slot, Reply}, Reply ok when error is
 * NULL and {error, Error} otherwise, and returns whether it took the frame.
 */
static bool
reply_give(uint8_t slot, const char *error)
{
	static unsigned char scratch[4096];
	unsigned char frame[64];
	erx_prog_to_program_t got;
	erx_etf_writer_t writer;
	size_t len;

	erx_etf_writer_init(&writer, frame, sizeof(frame));
	erx_etf_put_tuple(&writer, 4);
	erx_etf_put_atom(&writer, "erx_prog", strlen("erx_prog"));
	erx_etf_put_integer(&writer, 1);
	erx_etf_put_integer(&writer, slot);
	if (error == NULL) {
		erx_etf_put_atom(&writer, "ok", 2);
	} else {
		erx_etf_put_tuple(&writer, 2);
		erx_etf_put_atom(&writer, "error", strlen("error"));
		erx_etf_put_atom(&writer, error, strlen(error));
	}
	if (!erx_etf_writer_done(&writer, &len) || erx_prog_scratch_bytes(len) > sizeof(scratch))
		fail("a reply the driver cannot build");
	memcpy(erx_prog_channel_buffer(), frame, len);
	if (!erx_prog_channel_frame(len, scratch, sizeof(scratch), &got))
		return (false);
	if (got.frame != ERX_PROG_FRAME_REPLY || got.slot != slot)
		fail("a reply read as another frame");
	return (true);
}

static int
killer_join(killer_t *k)
{
	pthread_join(k->thread, NULL);
	return (atomic_load(&k->result));
}

static void
case_kill(void)
{
	killer_t k;
	erx_prog_request_t request;
	uint8_t slot;

	killer_start(&k, 42, ERX_SIGTERM);
	request = request_read(&slot);
	if (request.which != ERX_PROG_REQUEST_KILL || request.u.kill.process_id != 42 ||
	    request.u.kill.signal != ERX_SIGTERM)
		fail("the request is not the kill made");
	if (reply_give((uint8_t)(slot + 1), NULL))
		fail("a reply on a slot that awaits none was taken");
	if (atomic_load(&k.done))
		fail("kill returned before its reply");
	if (!reply_give(slot, "esrch"))
		fail("the reply on the request's slot was refused");
	if (reply_give(slot, NULL))
		fail("a second reply on the slot was taken");
	if (killer_join(&k) != -ESRCH)
		fail("kill did not return the reply's error");
	killer_start(&k, 42, ERX_SIGKILL);
	request = request_read(&slot);
	if (!reply_give(slot, NULL) || killer_join(&k) != 0)
		fail("kill did not return 0 for ok");
}

static void
case_probe(void)
{
	killer_t k;
	erx_prog_request_t request;
	uint8_t slot;

	killer_start(&k, 42, 0);
	request = request_read(&slot);
	if (request.which != ERX_PROG_REQUEST_PROBE || request.u.probe.process_id != 42)
		fail("the request is not the probe made");
	if (!reply_give(slot, "esrch") || killer_join(&k) != -ESRCH)
		fail("a probe did not return the reply's error");
	killer_start(&k, 42, 0);
	request = request_read(&slot);
	if (request.which != ERX_PROG_REQUEST_PROBE || !reply_give(slot, NULL) || killer_join(&k) != 0)
		fail("a probe did not return 0 for ok");
}

static void
case_local(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	uint32_t len;

	if (erx_prog_kill(0, ERX_SIGTERM) != -ENOSYS || erx_prog_kill(-5, ERX_SIGTERM) != -ENOSYS ||
	    erx_prog_kill(0, 0) != -ENOSYS || erx_prog_kill(-5, 0) != -ENOSYS)
		fail("a process group is not ENOSYS");
	if (erx_prog_kill(42, ERX_SIGRTMAX + 1) != -EINVAL || erx_prog_kill(42, -1) != -EINVAL)
		fail("a signal the table does not list is not EINVAL");
	if (erx_prog_kill(1, ERX_SIGTERM) != -ESRCH || erx_prog_kill(1, 0) != -ESRCH)
		fail("the session is not ESRCH");
	if (record_read(buf, sizeof(buf), sizeof(buf), &len))
		fail("a kill answered locally sent a request");
}

/*
 * Every worker slot held by a waiting kill: one more waits for a free slot,
 * and takes the one a reply frees, so no slot carries two requests.
 */
static void
case_slots(void)
{
	killer_t k[ERX_PROG_EXECUTOR_SLOT + 1];
	uint8_t slot, last;
	unsigned seen = 0;

	for (unsigned at = 0; at < ERX_PROG_EXECUTOR_SLOT; at++) {
		killer_start(&k[at], 100 + (int)at, ERX_SIGTERM);
		(void)request_read(&slot);
		if (slot >= ERX_PROG_EXECUTOR_SLOT || (seen & (1u << slot)) != 0)
			fail("a request on the executor's slot or on a held one");
		seen |= 1u << slot;
	}
	killer_start(&k[ERX_PROG_EXECUTOR_SLOT], 200, ERX_SIGTERM);
	for (unsigned tries = 0; tries < 50; tries++) {
		static unsigned char buf[ERX_PROGRAM_LANE];
		uint32_t len;

		pause_briefly();
		if (record_read(buf, sizeof(buf), sizeof(buf), &len))
			fail("a request sent with every worker slot held");
	}
	if (!reply_give(4, NULL))
		fail("the reply on a held slot was refused");
	(void)request_read(&last);
	if (last != 4)
		fail("the waiting kill did not take the slot freed");
	for (unsigned at = 0; at < ERX_PROG_EXECUTOR_SLOT; at++) {
		if (!reply_give((uint8_t)at, "eperm"))
			fail("a reply on a held slot was refused");
	}
	for (unsigned at = 0; at <= ERX_PROG_EXECUTOR_SLOT; at++)
		(void)killer_join(&k[at]);
}

/* A requester whose callback holds its reply until the case lets it go. */
static _Atomic bool holding, let_go;

static void
reply_hold(const erx_prog_reply_t *reply, void *arg)
{
	(void)reply;
	(void)arg;
	atomic_store(&holding, true);
	while (!atomic_load(&let_go))
		pause_briefly();
}

static void *
holder_main(void *unused)
{
	static const uint8_t value[] = { 131, 104, 2, 119, 5, 'p', 'r', 'o', 'b', 'e', 97, 42 };

	(void)unused;
	if (erx_prog_channel_request(ERX_PROG_REQUEST_PROBE, value, sizeof(value), reply_hold, NULL) != ERX_OK)
		fail("the held request was not answered");
	return (NULL);
}

static void
case_keep(void)
{
	pthread_t holder;
	killer_t k;
	uint8_t slot;
	const uint8_t *held;

	if (pthread_create(&holder, NULL, holder_main, NULL) != 0)
		fail("pthread_create");
	(void)request_read(&slot);
	held = erx_prog_channel_buffer();
	if (!reply_give(slot, NULL))
		fail("the held request's reply was refused");
	while (!atomic_load(&holding))
		pause_briefly();
	if (erx_prog_channel_buffer() == held)
		fail("the next frame goes into the buffer of a held reply");
	killer_start(&k, 42, 0);
	(void)request_read(&slot);
	if (!reply_give(slot, NULL) || killer_join(&k) != 0)
		fail("a second request was not answered while the first held its reply");
	if (erx_prog_channel_buffer() == held)
		fail("a later frame goes into the buffer of a held reply");
	atomic_store(&let_go, true);
	pthread_join(holder, NULL);
}

/* The program the child table's waits read: its own process group is 9. */
const erx_prog_self_t *
erx_prog_self(void)
{
	static const erx_prog_self_t self = { .pid = 9, .pgid = 9 };

	return (&self);
}

/* Whether the session's lane holds a record; one that does is the case's failure. */
static bool
record_ready(void)
{
	erx_lane_part_t part;

	return (erx_lane_take(&session, NULL, 0, &part) != ERX_LANE_EMPTY);
}

/* The executor's apply of {exit, N, Pid, {exited, Code}}. */
static void
exit_give(uint32_t pid, uint32_t count, uint8_t code)
{
	erx_prog_report_t report = { .which = ERX_PROG_REPORT_EXIT };

	report.u.exit.process_id = pid;
	report.u.exit.state_count = count;
	report.u.exit.child_status.which = ERX_PROG_CHILD_STATUS_EXITED;
	report.u.exit.child_status.u.exited.exit_code = code;
	if (!erx_prog_child_report(&report))
		fail("the child table refused an exit");
}

/* A wait4 made on a thread of its own: what it asked for and what it returned. */
typedef struct waiter {
	pthread_t	thread;
	pid_t		pid;
	int		status;
	_Atomic long	result;
	_Atomic bool	done;
} waiter_t;

static void *
waiter_main(void *arg)
{
	waiter_t *const w = arg;

	atomic_store(&w->result, erx_prog_wait4(w->pid, &w->status, 0, NULL));
	atomic_store(&w->done, true);
	return (NULL);
}

static void
case_childwait(void)
{
	erx_prog_request_t request;
	waiter_t w = { .pid = -1 };
	int status = -1;
	uint32_t slept;
	uint8_t slot;

	if (erx_prog_wait4(-1, &status, WNOHANG, NULL) != -ECHILD)
		fail("a wait without children did not fail with ECHILD");
	if (!erx_prog_child_started(5) || erx_prog_wait4(-1, &status, WNOHANG, NULL) != 0)
		fail("a WNOHANG wait on a running child did not return 0");
	if (erx_prog_wait4(-12, &status, WNOHANG, NULL) != -ECHILD || erx_prog_wait4(6, &status, WNOHANG, NULL) != -ECHILD)
		fail("a wait for another group or an unknown pid did not fail with ECHILD");
	slept = atomic_load(&sleeps);
	if (pthread_create(&w.thread, NULL, waiter_main, &w) != 0)
		fail("pthread_create");
	for (unsigned tries = 0; atomic_load(&sleeps) == slept; tries++) {
		if (tries == 50000)
			fail("the wait never slept");
		pause_briefly();
	}
	if (atomic_load(&w.done))
		fail("wait returned while its child ran");
	exit_give(5, 1, 7);
	request = request_read(&slot);
	if (request.which != ERX_PROG_REQUEST_WAITED || request.u.waited.process_id != 5 ||
	    request.u.waited.state_count != 1 || slot == ERX_PROG_EXECUTOR_SLOT)
		fail("the wait did not send {waited, 5, 1} on a worker slot");
	if (!reply_give(slot, NULL))
		fail("the waited reply was refused");
	pthread_join(w.thread, NULL);
	if (atomic_load(&w.result) != 5 || !WIFEXITED(w.status) || WEXITSTATUS(w.status) != 7)
		fail("wait did not return the child and its exit status");
	if (erx_prog_wait4(-1, &status, WNOHANG, NULL) != -ECHILD)
		fail("a waited child was still in the table");
}

static void
case_reap(void)
{
	const struct sigaction ignore = { .sa_handler = SIG_IGN };
	erx_prog_request_t request;
	int status;
	uint8_t slot;

	if (erx_prog_sigaction(ERX_SIGCHLD, &ignore, NULL) != 0)
		fail("sigaction");
	if (!erx_prog_child_started(5) || !erx_prog_child_started(6))
		fail("the child table refused a start");
	exit_give(5, 1, 0);
	exit_give(6, 2, 0);
	if (erx_prog_wait4(5, &status, WNOHANG, NULL) != -ECHILD)
		fail("a wait saw a child that liberx reaps");
	erx_prog_child_reap_flush();
	request = request_read(&slot);
	if (request.which != ERX_PROG_REQUEST_WAITED || request.u.waited.process_id != 5 ||
	    request.u.waited.state_count != 1 || slot != ERX_PROG_EXECUTOR_SLOT)
		fail("the reap did not send {waited, 5, 1} on the executor's slot");
	/* One reap at a time: the next waits for the slot's reply. */
	erx_prog_child_reap_flush();
	if (record_ready())
		fail("a second reap went before the first was answered");
	if (!reply_give(ERX_PROG_EXECUTOR_SLOT, NULL))
		fail("the reap's reply was refused");
	erx_prog_child_reap_flush();
	request = request_read(&slot);
	if (request.u.waited.process_id != 6 || request.u.waited.state_count != 2 || slot != ERX_PROG_EXECUTOR_SLOT)
		fail("the second reap did not follow the first's reply");
	if (!reply_give(ERX_PROG_EXECUTOR_SLOT, NULL))
		fail("the second reap's reply was refused");
	erx_prog_child_reap_flush();
	if (record_ready() || erx_prog_wait4(-1, &status, WNOHANG, NULL) != -ECHILD)
		fail("a reaped child stayed, or a reap went twice");
}

/* A spawn made on a thread of its own, which waits for its child, WNOHANG, as soon as it returns. */
typedef struct spawner {
	pthread_t	thread;
	erx_prog_reply_t reply;
	_Atomic int	result;
	_Atomic long	waited;
} spawner_t;

static void
spawn_reply_copy(const erx_prog_reply_t *reply, void *arg)
{
	((spawner_t *)arg)->reply = *reply;
}

static void *
spawner_main(void *arg)
{
	spawner_t *const s = arg;
	static const uint8_t value[] = { 131, 119, 1, 'x' };	/* any value: the driver reads no request */
	int status;

	atomic_store(&s->result, erx_prog_channel_request(ERX_PROG_REQUEST_SPAWN, value, sizeof(value),
	    spawn_reply_copy, s));
	if (atomic_load(&s->result) == ERX_OK && s->reply.u.spawn.which == ERX_PROG_SPAWN_REPLY_OK)
		atomic_store(&s->waited, erx_prog_wait4((pid_t)s->reply.u.spawn.u.ok.process_id, &status, WNOHANG, NULL));
	return (NULL);
}

/* Hands the executor {erx_prog, 1, Slot, {ok, Pid}}, a spawn's reply; whether it took the frame. */
static bool
spawn_reply_give(uint8_t slot, uint32_t pid)
{
	static unsigned char scratch[4096];
	unsigned char frame[64];
	erx_prog_to_program_t got;
	erx_etf_writer_t writer;
	size_t len;

	erx_etf_writer_init(&writer, frame, sizeof(frame));
	erx_etf_put_tuple(&writer, 4);
	erx_etf_put_atom(&writer, "erx_prog", strlen("erx_prog"));
	erx_etf_put_integer(&writer, 1);
	erx_etf_put_integer(&writer, slot);
	erx_etf_put_tuple(&writer, 2);
	erx_etf_put_atom(&writer, "ok", 2);
	erx_etf_put_integer(&writer, pid);
	if (!erx_etf_writer_done(&writer, &len) || erx_prog_scratch_bytes(len) > sizeof(scratch))
		fail("a reply the driver cannot build");
	memcpy(erx_prog_channel_buffer(), frame, len);
	return (erx_prog_channel_frame(len, scratch, sizeof(scratch), &got));
}

static void
case_spawned(void)
{
	static unsigned char buf[ERX_PROGRAM_LANE];
	spawner_t s = { .waited = 1 };
	uint32_t len;
	uint8_t slot = 0;

	if (pthread_create(&s.thread, NULL, spawner_main, &s) != 0)
		fail("pthread_create");
	while (!record_read(buf, sizeof(buf), sizeof(buf), &len))
		pause_briefly();
	while (slot < ERX_PROFILE_SLOTS && !spawn_reply_give(slot, 9))
		slot++;
	if (slot == ERX_PROFILE_SLOTS)
		fail("no slot took the spawn's reply");
	pthread_join(s.thread, NULL);
	if (atomic_load(&s.result) != ERX_OK)
		fail("the spawn's request failed");
	if (atomic_load(&s.waited) != 0)
		fail("a wait made as soon as the spawn returned did not see its child run");
	exit_give(9, 1, 0);
}

int
main(int argc, char **argv)
{
	static const struct {
		const char	*name;
		void		(*run)(void);
	} cases[] = {
		{ "whole", case_whole }, { "first", case_first }, { "wait", case_wait }, { "waiters", case_waiters },
		{ "cut", case_cut }, { "two", case_two }, { "large", case_large }, { "defer", case_defer },
		{ "executor", case_executor }, { "step", case_step }, { "kill", case_kill },
		{ "probe", case_probe }, { "local", case_local }, { "slots", case_slots },
		{ "keep", case_keep }, { "childwait", case_childwait }, { "reap", case_reap },
		{ "spawned", case_spawned },
	};
	const uint64_t bytes = erx_lane_side_bytes(ERX_PROGRAM_LANE);

	if (argc != 2)
		return (2);
	alarm(DEADLINE_S);
	own_side = aligned_alloc(ERX_PAGE_SIZE, bytes);
	peer_side = aligned_alloc(ERX_PAGE_SIZE, bytes);
	if (own_side == NULL || peer_side == NULL)
		return (2);
	memset(own_side, 0, bytes);
	memset(peer_side, 0, bytes);
	/* The program's side holds the ring the session reads; the session's, the reader page. */
	if (!erx_prog_channel_open(own_side, peer_side, 7) ||
	    !erx_lane_reader_init(&session, own_side, peer_side, ERX_PROGRAM_LANE))
		return (2);
	for (size_t at = 0; at < sizeof(cases) / sizeof(cases[0]); at++) {
		if (strcmp(argv[1], cases[at].name) != 0)
			continue;
		running = cases[at].name;
		cases[at].run();
		printf("ok %s\n", running);
		return (0);
	}
	return (2);
}
