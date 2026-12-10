/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host driver of test/host/prog_fd_test.rb: a program's descriptor table
 * and pipe ends (liberx/program/fd.h, liberx/program/pipe.h) over a fake
 * backend.  A memory object is an unlinked temporary file, made the first
 * time a capability value naming it is mapped and grown to fit every
 * mapping; two capability values name one object after "alias", as two
 * installs of one object do.  erx_vm_reserve is an anonymous PROT_NONE
 * mapping, erx_vm_map a MAP_FIXED|MAP_SHARED mapping of the file over it,
 * erx_vm_release its munmap.  erx_cap_close and erx_irq_trigger count per
 * value, and a second close, a ring of a closed doorbell or a release of
 * memory never reserved fails the run.  The channel's send checks each
 * frame with the generated erx_prog_check_notice and keeps it.  A doorbell
 * "bind" gives a label is the group's: its ring queues the label, and the
 * driver's executor thread takes each and calls erx_pipe_doorbell, as the
 * event executor does.  erx_umtx_wait and erx_umtx_wake are a futex over
 * one mutex and condition variable.  Worker threads, up to WORKERS, make
 * the liberx calls that wait.
 *
 * It reads requests, one a line, from the file its argument names, and
 * prints one answer a line:
 *
 *   alias CAP OTHER        CAP names OTHER's object
 *   failmap N              the Nth erx_vm_map from now fails
 *   start HEX              plan the startup message and set the table up
 *   report HEX             read a report and apply it, as the executor does
 *   reply HEX              arm the reply frame the next request takes
 *   pipe2 FLAGS            erx_prog_pipe2 with FLAGS: "ok READ WRITE" or the error
 *   locked FD HEX          apply a report while a worker holds FD's end lock
 *   dup FD | close FD      the table's operations
 *   hold FD | drop         take and drop one counted reference
 *   state FD               the end FD holds, as the reports left it
 *   write FD TEXT          a write of TEXT through the end's core
 *   read FD N              a read of at most N bytes; WAIT when it would wait
 *   bind CAP LABEL         a ring of doorbell CAP comes up as LABEL
 *   fdread FD N            erx_prog_fd_read of at most N bytes: COUNT TEXT
 *   fdwrite FD TEXT        erx_prog_fd_write of TEXT ("-" for no bytes): COUNT
 *   fdmmap FD LEN PROT FLAGS OFF
 *                          erx_prog_fd_mmap: STATUS ADDRESS (do_fdmmap)
 *   fdstat FD              erx_prog_fd_fstat: STATUS MODE SIZE, the mode in octal
 *   fdseek FD OFF WHENCE   erx_prog_fd_lseek, WHENCE set, cur, end or a number (do_fdseek)
 *   fdioctl FD REQ V       erx_prog_fd_ioctl of REQ with the int V (do_fdioctl)
 *   dup3 FROM TO FLAGS     erx_prog_fd_dup3, FLAGS as flags_of reads them: SLOT
 *   fcntl FD CMD ARG       erx_prog_fd_fcntl (do_fcntl): ANSWER
 *   fdwritev FD TEXT...    erx_prog_fd_writev, an entry a word: COUNT
 *   wpos FD                the write end FD holds: its write position
 *   snapshot               erx_prog_fd_snapshot: FD:CLOEXEC for each held slot, each
 *                          reference dropped after
 *   posix_spawn            erx_prog_spawn of /bin/x: FD:CLOEXEC for each held slot of
 *                          the table it hands the planner (erx_spawn_plan), then its
 *                          status
 *   reserve PAGES          read-write memory wherever the host puts it, which a
 *                          release may free: "reserved". Later lines name it:
 *                          @P is its first page, in eight hex digits, and
 *                          @A+X or @A-X its address plus or minus hex X
 *   munmap ADDR LEN        erx_prog_fd_munmap, both in hex: STATUS
 *   mapcheck ADDR LEN PROT FLAGS
 *                          erx_prog_fd_map_check, ADDR and LEN in hex, PROT
 *                          and FLAGS as fdmmap reads them: STATUS
 *   poke ADDR V | peek ADDR  store or load one byte, in hex
 *   spawn T fdread FD N    worker T makes the call; "spawned"
 *   spawn T fdwrite FD TEXT
 *   spawn T fdwriten FD N  one erx_prog_fd_write of N bytes, each its offset's
 *   spawn T fdreadn FD N   reads until N bytes came, each its offset's: COUNT,
 *                          or where the first wrong result or byte came
 *   spawn T watch FD FD    worker T watches both ends, as a poll does, sleeps
 *                          until a wake bumps its word, and unwatches both
 *   join T                 worker T's answer, or "stuck" after ten seconds
 *   waiters FD K           waits up to ten seconds for FD's end to list K
 *                          waiters; prints how many it lists
 *   bitswait KIND CAP V    waits up to ten seconds for that word to be V; prints it
 *   setbits KIND CAP V     store V in a lock page's waiters or reader page's sleepers
 *   bits KIND CAP          print that word
 *   fdpoll FD EVENTS MS    erx_prog_poll of FD for EVENTS (hex), up to MS (-1: no
 *                          deadline): COUNT REVENTS, in hex; spawn T poll FD EVENTS MS
 *                          makes it on worker T
 *   pollmany N             a poll of N negative descriptors: its count or error
 *   deadline SEC NSEC      erx_prog_poll_deadline at clock 1000: STATUS DEADLINE
 *   sigaction SIG ACTION   erx_prog_sigaction to dfl, ign or fn: STATUS OLD
 *   notices | caps | maps  what was sent, closed and rung, and the live mappings
 */

#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <fcntl.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

#include "erx/abi.h"
#include "erx/lane.h"
#include "erx/pipe.h"
#include "erx/pipe_run.h"
#include "erx/prog_profile.h"
#include "liberx/backend/api.h"
#include "liberx/program/channel.h"
#include "liberx/program/fd.h"
#include "liberx/program/inbound.h"
#include "liberx/program/pipe.h"
#include "liberx/program/poll.h"
#include "liberx/program/program.h"
#include "liberx/program/signal.h"
#include "liberx/program/spawn.h"
#include "liberx/program/startup.h"
#include "liberx/program/wake.h"

#define CAPS	512	/* capability values 1 to CAPS - 1 */
#define MAPS	256
#define WORKERS	8
#define LABELS	64

static pthread_mutex_t fake = PTHREAD_MUTEX_INITIALIZER;
static struct cap {
	uint32_t	 alias;		/* the value whose object this one names, or 0 */
	int		 fd;		/* the object's file, or -1 before its first map */
	uint64_t	 size;
	unsigned	 closes;
	unsigned	 rings;
	uint64_t	 label;		/* the label a ring comes up as, or 0 */
} caps[CAPS];
static unsigned failmap;	/* maps until one fails, or 0 */
static struct map {
	uint64_t	 addr;
	uint64_t	 size;
} maps[MAPS];

static _Noreturn void
fail(const char *why)
{
	printf("FAIL %s\n", why);
	fflush(stdout);
	exit(1);
}

static struct cap *
cap_of(uint64_t value)
{
	if (value == 0 || value >= CAPS)
		fail("a capability value outside the fake's table");
	return (&caps[value]);
}

/* The capability whose object value names. */
static struct cap *
object_of(uint64_t value)
{
	struct cap *c = cap_of(value);

	return (c->alias != 0 ? cap_of(c->alias) : c);
}

int
erx_vm_reserve(uint64_t space, uint64_t addr, uint64_t size, uint32_t flags, uint64_t *reserved)
{
	void *p;

	(void)space;
	(void)addr;
	(void)flags;
	p = mmap(NULL, size, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
	if (p == MAP_FAILED)
		return (ERX_ENOMEM);
	pthread_mutex_lock(&fake);
	for (int at = 0; at < MAPS; at++) {
		if (maps[at].size == 0) {
			maps[at] = (struct map){ (uint64_t)(uintptr_t)p, size };
			pthread_mutex_unlock(&fake);
			*reserved = (uint64_t)(uintptr_t)p;
			return (ERX_OK);
		}
	}
	fail("too many mappings");
	return (ERX_ENOMEM);
}

int
erx_vm_commit(uint64_t space, uint64_t addr, uint64_t size)
{
	(void)space;
	return (mprotect((void *)(uintptr_t)addr, size, PROT_READ | PROT_WRITE) == 0 ? ERX_OK : ERX_ENOMEM);
}

int
erx_vm_map(uint64_t space, uint64_t addr, uint64_t size, uint64_t mem, uint64_t offset, uint32_t prot)
{
	struct cap *c, *o;
	int status = ERX_OK;

	(void)space;
	pthread_mutex_lock(&fake);
	c = cap_of(mem);
	o = object_of(mem);
	if (c->closes != 0)
		fail("a map of a closed capability");
	if (failmap != 0 && --failmap == 0) {
		pthread_mutex_unlock(&fake);
		return (ERX_ENOMEM);
	}
	if (o->fd < 0) {
		char path[] = "/tmp/erx-prog-fd-XXXXXX";

		if ((o->fd = mkstemp(path)) < 0 || unlink(path) != 0)
			fail("mkstemp");
	}
	if (o->size < offset + size) {
		if (ftruncate(o->fd, (off_t)(offset + size)) != 0)
			fail("ftruncate");
		o->size = offset + size;
	}
	if (mmap((void *)(uintptr_t)addr, size, prot == ERX_PROT_R ? PROT_READ : PROT_READ | PROT_WRITE,
	    MAP_FIXED | MAP_SHARED, o->fd, (off_t)offset) == MAP_FAILED)
		status = ERX_ENOMEM;
	pthread_mutex_unlock(&fake);
	return (status);
}

int
erx_space_protect(uint64_t space, uint64_t addr, uint64_t size, uint32_t prot)
{
	(void)space;
	return (mprotect((void *)(uintptr_t)addr, (size_t)size,
	    prot == ERX_PROT_RW ? PROT_READ | PROT_WRITE : prot == ERX_PROT_R ? PROT_READ : PROT_NONE) == 0 ?
	    ERX_OK : ERX_EINVAL);
}

int
erx_vm_release(uint64_t space, uint64_t addr, uint64_t size)
{
	(void)space;
	pthread_mutex_lock(&fake);
	for (int at = 0; at < MAPS; at++) {
		if (maps[at].addr == addr && maps[at].size == size) {
			maps[at] = (struct map){ 0, 0 };
			pthread_mutex_unlock(&fake);
			return (munmap((void *)(uintptr_t)addr, size) == 0 ? ERX_OK : ERX_EINVAL);
		}
	}
	fail("a release of memory never reserved, or of another size");
	return (ERX_EINVAL);
}

/* The first page of the last reserve, which @P and @A in a request line name. */
static uint64_t reserved_page;

/*
 * Read-write memory for pages wherever the host puts it, kept as a reservation so
 * that a release of exactly it frees it: the session's mapping of a mem range, as
 * the fake sees it. The host chooses the address, from hints at each 4 GiB, because
 * a fixed one may be in use (by a sanitizer's own mappings, say); its page stays
 * below 2^31 so that the start message carries it as a four-byte integer.
 */
static void
do_reserve(uint64_t pages)
{
	const uint64_t size = pages * ERX_PAGE_SIZE;
	uint64_t addr = 0;

	for (uint64_t hint = UINT64_C(1) << 32; hint < (UINT64_C(1) << 42) && addr == 0; hint += UINT64_C(1) << 32) {
		void *const p = mmap((void *)(uintptr_t)hint, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);

		if (p == MAP_FAILED)
			fail("reserve");
		if ((uintptr_t)p / ERX_PAGE_SIZE < (UINT64_C(1) << 31))
			addr = (uintptr_t)p;
		else
			(void)munmap(p, size);
	}
	if (addr == 0)
		fail("reserve: the host gave no address low enough for the start message");
	reserved_page = addr / ERX_PAGE_SIZE;
	pthread_mutex_lock(&fake);
	for (int at = 0; at < MAPS; at++) {
		if (maps[at].size == 0) {
			maps[at] = (struct map){ addr, size };
			pthread_mutex_unlock(&fake);
			printf("reserved\n");
			return;
		}
	}
	fail("too many mappings");
}

/*
 * The line with @P replaced by the reserved page and @A+X or @A-X by the
 * reserved address plus or minus hex X, both in hex, in place.
 */
static void
expand(char *line, size_t size)
{
	static char out[1 << 17];
	const uint64_t base = reserved_page * ERX_PAGE_SIZE;
	size_t at = 0;

	for (const char *p = line; *p != '\0';) {
		if (at + 32 >= sizeof(out))
			fail("expand: the line is too long");
		if (p[0] == '@' && p[1] == 'P') {
			at += (size_t)snprintf(out + at, sizeof(out) - at, "%08" PRIx64, reserved_page);
			p += 2;
		} else if (p[0] == '@' && p[1] == 'A' && (p[2] == '+' || p[2] == '-')) {
			char *end;
			const uint64_t off = strtoull(p + 3, &end, 16);

			at += (size_t)snprintf(out + at, sizeof(out) - at, "%" PRIx64, p[2] == '+' ? base + off : base - off);
			p = end;
		} else {
			out[at++] = *p++;
		}
	}
	out[at] = '\0';
	if (at >= size)
		fail("expand: the line is too long");
	memcpy(line, out, at + 1);
}

/* ---------------------------------------------------------------------
 * The group's ready list, its executor, and the futex */

static pthread_mutex_t ready_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t ready_cond = PTHREAD_COND_INITIALIZER;
static uint64_t ready[LABELS];
static unsigned nready;

static void
label_queue(uint64_t label)
{
	pthread_mutex_lock(&ready_lock);
	for (unsigned at = 0; at < nready; at++) {
		if (ready[at] == label) {
			pthread_mutex_unlock(&ready_lock);
			return;
		}
	}
	if (nready == LABELS)
		fail("too many labels ready");
	ready[nready++] = label;
	pthread_cond_signal(&ready_cond);
	pthread_mutex_unlock(&ready_lock);
}

static void *
executor_main(void *arg)
{
	(void)arg;
	for (;;) {
		uint64_t label;

		pthread_mutex_lock(&ready_lock);
		while (nready == 0)
			pthread_cond_wait(&ready_cond, &ready_lock);
		label = ready[0];
		memmove(ready, ready + 1, --nready * sizeof(ready[0]));
		pthread_mutex_unlock(&ready_lock);
		if (!erx_pipe_doorbell(label))
			fail("a bound label that is no pipe end's");
	}
	return (NULL);
}

static pthread_mutex_t futex_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t futex_cond = PTHREAD_COND_INITIALIZER;

int
erx_umtx_wait(uint64_t addr, uint32_t expected, uint64_t deadline)
{
	_Atomic uint32_t *const word = (_Atomic uint32_t *)(uintptr_t)addr;

	int status = ERX_OK;

	pthread_mutex_lock(&futex_lock);
	while (atomic_load(word) == expected && status == ERX_OK) {
		if (deadline == ERX_WAIT_FOREVER) {
			pthread_cond_wait(&futex_cond, &futex_lock);
		} else if (erx_clock_ns() >= deadline) {
			status = ERX_ETIMEDOUT;
		} else {
			/* A short slice: the condition variable waits on the wall clock, the deadline on the monotonic one. */
			struct timespec until;

			clock_gettime(CLOCK_REALTIME, &until);
			until.tv_nsec += 1000000;
			if (until.tv_nsec >= 1000000000) {
				until.tv_sec++;
				until.tv_nsec -= 1000000000;
			}
			pthread_cond_timedwait(&futex_cond, &futex_lock, &until);
		}
	}
	pthread_mutex_unlock(&futex_lock);
	return (status);
}

int
erx_umtx_wake(uint64_t addr, uint32_t count)
{
	(void)addr;
	(void)count;
	pthread_mutex_lock(&futex_lock);
	pthread_cond_broadcast(&futex_cond);
	pthread_mutex_unlock(&futex_lock);
	return (ERX_OK);
}

int
erx_cap_close(erx_cap_t cap)
{
	pthread_mutex_lock(&fake);
	if (cap_of(cap.raw)->closes++ != 0)
		fail("a capability closed twice");
	pthread_mutex_unlock(&fake);
	return (ERX_OK);
}

int
erx_irq_trigger(uint64_t irq)
{
	pthread_mutex_lock(&fake);
	if (cap_of(irq)->closes != 0)
		fail("a ring of a closed doorbell");
	cap_of(irq)->rings++;
	pthread_mutex_unlock(&fake);
	if (cap_of(irq)->label != 0)
		label_queue(cap_of(irq)->label);
	return (ERX_OK);
}

uint64_t
erx_clock_ns(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ((uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec);
}

/* A signal's end of the program (signal.c) ends the driver: the case reads the status as its last line. */
int
erx_space_stop(uint64_t space, int64_t status)
{
	printf("stopped %" PRId64 " space %" PRIu64 "\n", status, space);
	fflush(stdout);
	_exit(0);
}

/*
 * The file gate (liberx/program/data.c) is prog_file_test's: no case here
 * makes a call through it, so reaching it fails the run.
 */
erx_utcb_t *
erx_utcb_self(void)
{
	fail("the file gate's UTCB reached");
}

int
erx_ipc_call(uint64_t gate, uint64_t tag, uint64_t send_by, uint64_t reply_by, erx_msgtag_t *reply)
{
	(void)gate, (void)tag, (void)send_by, (void)reply_by, (void)reply;
	fail("a call through the file gate");
}

/* The reply frame the next request takes, which a "reply" request arms. */
static uint8_t *armed_reply;
static size_t armed_len;

/*
 * The channel's request: the armed reply, checked by the generated reply
 * check with slot 0 busy on this request, given to the requester's callback
 * as the channel does.  A request with no reply armed fails the run.
 */
int
erx_prog_channel_request(uint16_t request, const uint8_t *value, size_t len,
    erx_prog_reply_fn_t *fn, void *arg)
{
	static uint8_t scratch[4096];
	uint16_t busy[ERX_PROFILE_SLOTS];
	erx_profile_refusal_t refusal;
	erx_prog_reply_t reply;
	uint8_t slot;

	(void)value;
	(void)len;
	if (armed_reply == NULL)
		fail("a request with no reply armed");
	for (size_t at = 0; at < ERX_PROFILE_SLOTS; at++)
		busy[at] = ERX_PROFILE_NONE;
	busy[0] = request;
	if (erx_prog_scratch_bytes(armed_len) > sizeof(scratch) ||
	    !erx_prog_check_reply(armed_reply, armed_len, scratch, sizeof(scratch), busy, &slot, &reply,
	    &refusal))
		fail("the armed reply is refused");
	fn(&reply, arg);
	free(armed_reply);
	armed_reply = NULL;
	return (ERX_OK);
}

/* The channel's send: each frame checked by the generated notice check, then kept as a line. */
static char notices[4096];

int
erx_prog_channel_send(const erx_lane_iov_t *iov, size_t iovcnt)
{
	static uint8_t scratch[4096];
	uint8_t frame[256];
	erx_profile_refusal_t refusal;
	erx_prog_notice_t notice;
	size_t len = 0;
	char line[64];

	for (size_t at = 0; at < iovcnt; at++) {
		if (len + iov[at].len > sizeof(frame))
			fail("a notice too large");
		memcpy(frame + len, iov[at].base, iov[at].len);
		len += iov[at].len;
	}
	pthread_mutex_lock(&fake);
	if (erx_prog_scratch_bytes(len) > sizeof(scratch) ||
	    !erx_prog_check_notice(frame, len, scratch, sizeof(scratch), &notice, &refusal))
		fail("a notice the profile refuses");
	switch (notice.which) {
	case ERX_PROG_NOTICE_CLOSED:
		snprintf(line, sizeof(line), " closed:%" PRIu32 ":%" PRIu32, notice.u.closed.pipe_id,
		    notice.u.closed.end_id);
		break;
	default:
		snprintf(line, sizeof(line), " drained:%" PRIu32 ":%" PRIu32 ":%" PRIu32,
		    notice.u.drained.pipe_id, notice.u.drained.end_id, notice.u.drained.wend);
		break;
	}
	if (strlen(notices) + strlen(line) >= sizeof(notices))
		fail("too many notices");
	strcat(notices, line);
	pthread_mutex_unlock(&fake);
	return (ERX_OK);
}

/* ---------------------------------------------------------------------
 * Requests */

static size_t
unhex(const char *hex, uint8_t **out)
{
	size_t len = strlen(hex) / 2;
	uint8_t *bytes = malloc(len + 1);

	for (size_t at = 0; at < len; at++) {
		unsigned byte;

		if (sscanf(hex + 2 * at, "%2x", &byte) != 1)
			fail("bad hex");
		bytes[at] = (uint8_t)byte;
	}
	*out = bytes;
	return (len);
}

/* The end slot fd refers to, with a counted reference the caller drops. */
static erx_pipe_end_t *
end_get(int fd)
{
	erx_prog_obj_t *obj = erx_prog_fd_get(fd);

	if (obj == NULL || obj->kind != ERX_PROG_OBJ_PIPE)
		fail("no pipe end at that descriptor");
	return (erx_pipe_end_of(obj));
}

static void
do_start(const char *hex)
{
	erx_prog_startup_t plan;
	uint8_t *frame, *scratch;
	size_t len = unhex(hex, &frame);

	scratch = malloc(erx_prog_scratch_bytes(len));
	if (erx_prog_startup_plan(frame, len, scratch, erx_prog_scratch_bytes(len), &plan) != 0)
		printf("refused %d %u\n", (int)plan.cause, plan.fd);
	else
		printf("setup %d\n", erx_prog_fd_setup(plan.fds));
	free(scratch);
	free(frame);
}

static bool
report_parse(const char *hex, erx_prog_report_t *report)
{
	static uint8_t scratch[8192];
	uint8_t *frame;
	size_t len = unhex(hex, &frame);
	erx_prog_slots_t slots;
	erx_prog_to_program_t got;
	bool ok;

	erx_prog_slots_init(&slots);
	ok = erx_prog_scratch_bytes(len) <= sizeof(scratch) &&
	    erx_prog_inbound_read(&slots, frame, len, scratch, sizeof(scratch), &got) &&
	    got.frame == ERX_PROG_FRAME_REPORT;
	if (ok)
		*report = got.u.report;
	free(frame);
	return (ok);
}

static void
do_report(const char *hex)
{
	erx_prog_report_t report;

	if (!report_parse(hex, &report))
		fail("a report the profile refuses");
	erx_pipe_report(&report);
	printf("applied\n");
}

static _Atomic bool locked_done;

static void *
locked_apply(void *arg)
{
	erx_pipe_report(arg);
	atomic_store(&locked_done, true);
	return (NULL);
}

/*
 * A worker holds the end's lock while the executor applies a report: the
 * report must wait for the lock, so it is applied only once the worker lets
 * go.  "waited" when it did, "early" when it finished under the worker.
 */
static void
do_locked(int fd, const char *hex)
{
	erx_prog_report_t report;
	erx_pipe_end_t *e = end_get(fd);
	struct timespec pause = { 0, 100 * 1000 * 1000 };
	pthread_t thread;
	bool early;

	if (!report_parse(hex, &report))
		fail("a report the profile refuses");
	atomic_store(&locked_done, false);
	pthread_mutex_lock(&e->lock);
	pthread_create(&thread, NULL, locked_apply, &report);
	nanosleep(&pause, NULL);
	early = atomic_load(&locked_done);
	pthread_mutex_unlock(&e->lock);
	pthread_join(thread, NULL);
	erx_prog_obj_put(&e->obj);
	printf("%s\n", early ? "early" : "waited");
}

static erx_prog_obj_t *held;

static void
do_state(int fd)
{
	erx_pipe_end_t *e = end_get(fd);
	uint64_t peers = 0;

	pthread_mutex_lock(&e->lock);
	for (uint32_t rix = 0; rix < ERX_PIPE_READERS_MAX; rix++)
		if (e->peers[rix].raw != ERX_CAP_NULL)
			peers |= UINT64_C(1) << rix;
	switch (e->kind) {
	case ERX_PIPE_WRITE:
		printf("write %u %u refs=%u readers=%u lost=%d size=%" PRIu64 " peers=%" PRIx64 "\n",
		    e->pipe, e->end, e->obj.refs - 1, e->u.w.st.readers, e->u.w.st.lost, e->u.w.st.size, peers);
		break;
	case ERX_PIPE_READ:
		printf("read %u %u refs=%u rix=%u known=%u lost=%d peers=%" PRIx64 " lanes=", e->pipe, e->end,
		    e->obj.refs - 1, e->u.r.st.rix, e->u.r.st.known, e->u.r.st.lost, peers);
		for (uint32_t at = 0; at < e->u.r.st.nlanes; at++)
			printf("%s%u:%s:%" PRIu64, at == 0 ? "" : ",", e->u.r.st.lanes[at].wend,
			    e->u.r.st.lanes[at].writer == ERX_PIPE_WRITER_OPEN ? "open" : "gone",
			    e->u.r.lanes[at].bell.raw);
		printf("\n");
		break;
	}
	pthread_mutex_unlock(&e->lock);
	erx_prog_obj_put(&e->obj);
}

static uint64_t
fx_clock(void *ctx)
{
	(void)ctx;
	return (erx_clock_ns());
}

static void
fx_ring_reader(void *ctx, uint32_t rix)
{
	erx_pipe_end_t *e = ctx;

	if (rix < ERX_PIPE_READERS_MAX && e->peers[rix].raw != ERX_CAP_NULL)
		(void)erx_irq_trigger(e->peers[rix].raw);
}

static void
fx_ring_writer(void *ctx, uint32_t lane)
{
	(void)ctx;
	(void)lane;
}

static void
fx_lane(void *ctx, uint32_t lane)
{
	(void)ctx;
	(void)lane;
}

static void
fx_broken(void *ctx, uint32_t lane, uint64_t fault)
{
	(void)ctx;
	(void)lane;
	(void)fault;
}

static void
print_act(erx_pipe_act_t act)
{
	if (act.op == ERX_PIPE_OP_WAIT)
		printf("WAIT");
	else
		printf("%" PRId64, act.result);
}

static void
do_write(int fd, const char *text)
{
	erx_pipe_end_t *e = end_get(fd);
	erx_pipe_fx_t fx = { e, fx_clock, fx_ring_reader, fx_ring_writer, fx_lane, fx_broken };

	if (e->kind != ERX_PIPE_WRITE)
		fail("a write of a read end");
	pthread_mutex_lock(&e->lock);
	erx_pipe_wstart(&e->u.w.st, strlen(text));
	print_act(erx_pipe_wrun(&e->u.w.st, &e->u.w.map, text, &fx));
	printf("\n");
	pthread_mutex_unlock(&e->lock);
	erx_prog_obj_put(&e->obj);
}

static void
do_read(int fd, size_t n)
{
	erx_pipe_end_t *e = end_get(fd);
	erx_pipe_fx_t fx = { e, fx_clock, fx_ring_reader, fx_ring_writer, fx_lane, fx_broken };
	char buf[256];
	erx_pipe_act_t act;

	if (e->kind != ERX_PIPE_READ || n > sizeof(buf))
		fail("a read of a write end, or past the buffer");
	pthread_mutex_lock(&e->lock);
	erx_pipe_rstart(&e->u.r.st, n);
	act = erx_pipe_rrun(&e->u.r.st, e->u.r.maps, e->u.r.lockpage, buf, &fx);
	print_act(act);
	if (act.op == ERX_PIPE_OP_DONE && act.result > 0)
		printf(" %.*s", (int)act.result, buf);
	printf("\n");
	pthread_mutex_unlock(&e->lock);
	erx_prog_obj_put(&e->obj);
}

/* ---------------------------------------------------------------------
 * Calls through liberx, and its workers */

static void
fd_read(int fd, size_t n, char *answer, size_t size)
{
	char buf[256];
	ssize_t got;

	if (n > sizeof(buf))
		fail("a read past the buffer");
	got = erx_prog_fd_read(fd, buf, n);
	snprintf(answer, size, "%zd%s%.*s", got, got > 0 ? " " : "", got > 0 ? (int)got : 0, buf);
}

static void
fd_write(int fd, const char *text, char *answer, size_t size)
{
	const char *bytes = strcmp(text, "-") == 0 ? "" : text;

	snprintf(answer, size, "%zd", erx_prog_fd_write(fd, bytes, strlen(bytes)));
}

/* The byte at offset at of a long write: a replayed or skipped stretch reads wrong. */
static char
pattern_byte(size_t at)
{
	return ((char)('a' + at % 251 % 26));
}

static void
fd_writen(int fd, size_t n, char *answer, size_t size)
{
	char *bytes = malloc(n);

	if (bytes == NULL)
		fail("malloc");
	for (size_t at = 0; at < n; at++)
		bytes[at] = pattern_byte(at);
	snprintf(answer, size, "%zd", erx_prog_fd_write(fd, bytes, n));
	free(bytes);
}

static void
fd_readn(int fd, size_t n, char *answer, size_t size)
{
	char buf[4096];
	size_t total = 0;

	while (total < n) {
		const ssize_t got = erx_prog_fd_read(fd, buf, sizeof(buf) < n - total ? sizeof(buf) : n - total);

		if (got <= 0) {
			snprintf(answer, size, "%zd after %zu", got, total);
			return;
		}
		for (ssize_t at = 0; at < got; at++) {
			if (buf[at] != pattern_byte(total + (size_t)at)) {
				snprintf(answer, size, "a stray byte after %zu", total + (size_t)at);
				return;
			}
		}
		total += (size_t)got;
	}
	snprintf(answer, size, "%zu", total);
}

/* A poll's registrations, without its readiness: watch both, sleep once, unwatch both. */
static void
watch_two(int fd1, int fd2, char *answer, size_t size)
{
	erx_pipe_end_t *a = end_get(fd1), *b = end_get(fd2);
	const uint32_t seen = atomic_load(erx_prog_wake_word());
	erx_prog_waiter_t wa, wb;

	erx_pipe_watch(a, &wa);
	erx_pipe_watch(b, &wb);
	erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
	erx_pipe_unwatch(a, &wa);
	erx_pipe_unwatch(b, &wb);
	erx_prog_obj_put(&a->obj);
	erx_prog_obj_put(&b->obj);
	snprintf(answer, size, "woke");
}

/* One poll of fd for events (hex), waiting up to ms (-1 for no deadline): COUNT REVENTS, the revents in hex. */
static void
fd_poll(int fd, unsigned events, long long ms, char *answer, size_t size)
{
	struct pollfd one = { .fd = fd, .events = (short)events };
	const int count = erx_prog_poll(&one, 1, ms < 0 ? ERX_WAIT_FOREVER : erx_clock_ns() + (uint64_t)ms * 1000000u);

	snprintf(answer, size, "%d %x", count, (unsigned)(unsigned short)one.revents);
}

/* A poll of n descriptors, every one negative, with a zero timeout: its count or error. */
static void
do_pollmany(size_t n)
{
	static struct pollfd many[ERX_PROG_FDS_MAX + 1];

	if (n > ERX_PROG_FDS_MAX + 1)
		fail("pollmany past its array");
	for (size_t i = 0; i < n; i++)
		many[i] = (struct pollfd){ .fd = -1, .events = POLLIN };
	printf("%d\n", erx_prog_poll(many, n, erx_clock_ns()));
}

/* The deadline a timeout of sec and nsec gives at the clock reading 1000: STATUS and the deadline, or forever. */
static void
do_deadline(long long sec, long long nsec)
{
	const struct timespec timeout = { .tv_sec = (time_t)sec, .tv_nsec = (long)nsec };
	uint64_t deadline = 0;
	const int status = erx_prog_poll_deadline(1000, &timeout, &deadline);

	if (deadline == ERX_WAIT_FOREVER)
		printf("%d forever\n", status);
	else
		printf("%d %" PRIu64 "\n", status, deadline);
}

/* The handler a sigaction case asks for, which no case ever runs. */
static void
caught(int signo)
{
	(void)signo;
}

/* sigaction of signo to dfl, ign or fn (a handler): STATUS and the action it replaced, dfl or ign. */
static void
do_sigaction(int signo, const char *what)
{
	struct sigaction act = { 0 }, old = { 0 };

	act.sa_handler = strcmp(what, "ign") == 0 ? SIG_IGN : strcmp(what, "fn") == 0 ? caught : SIG_DFL;
	printf("%d %s\n", erx_prog_sigaction(signo, &act, &old), old.sa_handler == SIG_IGN ? "ign" : "dfl");
}

static struct worker {
	pthread_t	 thread;
	char		 call[16];
	int		 fd;
	int		 fd2;
	size_t		 n;
	char		 text[256];
	char		 answer[300];
	_Atomic bool	 done;
} workers[WORKERS];

static void *
worker_main(void *arg)
{
	struct worker *w = arg;

	if (strcmp(w->call, "fdread") == 0)
		fd_read(w->fd, w->n, w->answer, sizeof(w->answer));
	else if (strcmp(w->call, "fdwrite") == 0)
		fd_write(w->fd, w->text, w->answer, sizeof(w->answer));
	else if (strcmp(w->call, "fdwriten") == 0)
		fd_writen(w->fd, w->n, w->answer, sizeof(w->answer));
	else if (strcmp(w->call, "fdreadn") == 0)
		fd_readn(w->fd, w->n, w->answer, sizeof(w->answer));
	else if (strcmp(w->call, "poll") == 0)
		fd_poll(w->fd, (unsigned)w->fd2, (long long)w->n, w->answer, sizeof(w->answer));
	else
		watch_two(w->fd, w->fd2, w->answer, sizeof(w->answer));
	atomic_store(&w->done, true);
	return (NULL);
}

static struct worker *
worker_of(unsigned long long t)
{
	if (t >= WORKERS)
		fail("no such worker");
	return (&workers[t]);
}

static void
do_spawn(const char *line)
{
	unsigned long long t, n;
	char call[16], text[256];
	struct worker *w;
	int fd, fd2;

	if (sscanf(line, "%*s %llu %15s", &t, call) != 2)
		fail("spawn T CALL ...");
	w = worker_of(t);
	memset(w, 0, sizeof(*w));
	snprintf(w->call, sizeof(w->call), "%s", call);
	if ((strcmp(call, "fdread") == 0 || strcmp(call, "fdwriten") == 0 || strcmp(call, "fdreadn") == 0) &&
	    sscanf(line, "%*s %*s %*s %d %llu", &fd, &n) == 2) {
		w->fd = fd;
		w->n = (size_t)n;
	} else if (strcmp(call, "fdwrite") == 0 && sscanf(line, "%*s %*s %*s %d %255s", &fd, text) == 2) {
		w->fd = fd;
		snprintf(w->text, sizeof(w->text), "%s", text);
	} else if (strcmp(call, "poll") == 0 && sscanf(line, "%*s %*s %*s %d %x %llu", &fd, (unsigned *)&fd2, &n) == 3) {
		w->fd = fd;
		w->fd2 = fd2;
		w->n = (size_t)n;
	} else if (strcmp(call, "watch") == 0 && sscanf(line, "%*s %*s %*s %d %d", &fd, &fd2) == 2) {
		w->fd = fd;
		w->fd2 = fd2;
	} else {
		fail("a call no worker makes");
	}
	if (pthread_create(&w->thread, NULL, worker_main, w) != 0)
		fail("pthread_create");
	printf("spawned\n");
}

/* Waits up to ten seconds for cond(arg) to hold, a margin for a loaded host. */
static bool
within_ten_seconds(bool (*cond)(void *), void *arg)
{
	const struct timespec pause = { 0, 5 * 1000 * 1000 };

	for (int tries = 0; tries < 2000; tries++) {
		if (cond(arg))
			return (true);
		nanosleep(&pause, NULL);
	}
	return (cond(arg));
}

static bool
worker_done(void *arg)
{
	return (atomic_load(&((struct worker *)arg)->done));
}

static void
do_join(unsigned long long t)
{
	struct worker *w = worker_of(t);

	if (!within_ten_seconds(worker_done, w)) {
		printf("stuck\n");
		return;
	}
	pthread_join(w->thread, NULL);
	printf("%s\n", w->answer);
}

struct listed {
	erx_pipe_end_t	*e;
	unsigned	 want;
	unsigned	 count;
};

static bool
waiters_listed(void *arg)
{
	struct listed *l = arg;

	pthread_mutex_lock(&l->e->lock);
	l->count = 0;
	for (const erx_prog_waiter_t *w = l->e->waiters.head; w != NULL; w = w->next)
		l->count++;
	pthread_mutex_unlock(&l->e->lock);
	return (l->count == l->want);
}

static void
do_waiters(int fd, unsigned want)
{
	struct listed l = { end_get(fd), want, 0 };

	(void)within_ten_seconds(waiters_listed, &l);
	erx_prog_obj_put(&l.e->obj);
	printf("%u\n", l.count);
}

/* The offset of a bits word: a lock page's waiters or a reader page's sleepers. */
static off_t
bits_offset(const char *kind)
{
	if (strcmp(kind, "waiters") == 0)
		return (ERX_PIPE_LOCK_OFF_WAITERS);
	if (strcmp(kind, "sleepers") == 0)
		return (ERX_PIPE_RPAGE_OFF_SLEEPERS);
	fail("no such bits word");
	return (0);
}

static void
do_setbits(const char *kind, uint64_t cap, uint64_t value)
{
	struct cap *o = object_of(cap);

	if (o->fd < 0) {
		char path[] = "/tmp/erx-prog-fd-XXXXXX";

		if ((o->fd = mkstemp(path)) < 0 || unlink(path) != 0 ||
		    ftruncate(o->fd, ERX_PAGE_SIZE) != 0)
			fail("mkstemp");
		o->size = ERX_PAGE_SIZE;
	}
	if (pwrite(o->fd, &value, sizeof(value), bits_offset(kind)) != sizeof(value))
		fail("pwrite");
	printf("set\n");
}

static void
do_bits(const char *kind, uint64_t cap)
{
	uint64_t value;

	if (pread(object_of(cap)->fd, &value, sizeof(value), bits_offset(kind)) != sizeof(value))
		fail("pread");
	printf("%" PRIx64 "\n", value);
}

struct bits_want {
	off_t		 off;
	int		 fd;
	uint64_t	 want;
	uint64_t	 value;
};

static bool
bits_are(void *arg)
{
	struct bits_want *b = arg;

	if (pread(b->fd, &b->value, sizeof(b->value), b->off) != sizeof(b->value))
		fail("pread");
	return (b->value == b->want);
}

static void
do_bitswait(const char *kind, uint64_t cap, uint64_t want)
{
	struct bits_want b = { bits_offset(kind), object_of(cap)->fd, want, 0 };

	(void)within_ten_seconds(bits_are, &b);
	printf("%" PRIx64 "\n", b.value);
}

static void
do_caps(void)
{
	bool any = false;

	for (uint32_t value = 1; value < CAPS; value++) {
		if (caps[value].closes != 0 || caps[value].rings != 0) {
			printf("%s%u:%u:%u", any ? " " : "", value, caps[value].closes, caps[value].rings);
			any = true;
		}
	}
	printf("%s\n", any ? "" : "none");
}

static void
do_maps(void)
{
	unsigned live = 0;

	for (int at = 0; at < MAPS; at++)
		live += maps[at].size != 0;
	printf("%u\n", live);
}

/* The protection a word names: r, w and x in any mix, or none. */
static int
prot_of(const char *word)
{
	return (strcmp(word, "none") == 0 ? PROT_NONE :
	    (strchr(word, 'r') != NULL ? PROT_READ : 0) |
	    (strchr(word, 'w') != NULL ? PROT_WRITE : 0) |
	    (strchr(word, 'x') != NULL ? PROT_EXEC : 0));
}

/* The mapping flags a word names: shared or private, either with "+fixed". */
static int
map_flags_of(const char *word)
{
	return ((strncmp(word, "private", 7) == 0 ? MAP_PRIVATE : MAP_SHARED) |
	    (strstr(word, "+fixed") != NULL ? MAP_FIXED : 0));
}

/*
 * One erx_prog_fd_mmap: its status and the address it gave, in hex (0 when
 * it failed).  prot and flags are words prot_of and map_flags_of read.
 */
static void
do_fdmmap(int fd, size_t len, const char *prot_word, const char *flags_word, off_t offset)
{
	void *addr = NULL;
	const int status = erx_prog_fd_mmap(fd, len, prot_of(prot_word), map_flags_of(flags_word), offset, &addr);

	printf("%d %" PRIxPTR "\n", status, (uintptr_t)addr);
}

/* The value of a word naming flags joined by '+' (nonblock, append, async, cloexec, oc for O_CLOEXEC, rdonly), or a number. */
static long
flags_of(const char *word)
{
	static const struct { const char *name; long value; } names[] = {
		{ "nonblock", O_NONBLOCK }, { "append", O_APPEND }, { "async", O_ASYNC },
		{ "cloexec", FD_CLOEXEC }, { "oc", O_CLOEXEC }, { "rdonly", O_RDONLY },
	};
	char copy[64], *rest = copy, *name;
	long value = 0;

	if ((word[0] >= '0' && word[0] <= '9') || word[0] == '-')
		return (strtol(word, NULL, 10));
	(void)snprintf(copy, sizeof(copy), "%s", word);
	while ((name = strsep(&rest, "+")) != NULL) {
		size_t at = 0;

		while (at < sizeof(names) / sizeof(names[0]) && strcmp(names[at].name, name) != 0)
			at++;
		if (at == sizeof(names) / sizeof(names[0]))
			fail(name);
		value |= names[at].value;
	}
	return (value);
}

/* fcntl FD CMD ARG: CMD is dupfd, dupfd_cloexec, getfd, setfd, getfl, setfl or getlk; prints the answer. */
static void
do_fcntl(int fd, const char *cmd_word, const char *arg_word)
{
	static const struct { const char *name; int cmd; } cmds[] = {
		{ "dupfd", F_DUPFD }, { "dupfd_cloexec", F_DUPFD_CLOEXEC }, { "getfd", F_GETFD }, { "setfd", F_SETFD },
		{ "getfl", F_GETFL }, { "setfl", F_SETFL }, { "getlk", F_GETLK },
	};
	size_t at = 0;

	while (at < sizeof(cmds) / sizeof(cmds[0]) && strcmp(cmds[at].name, cmd_word) != 0)
		at++;
	if (at == sizeof(cmds) / sizeof(cmds[0]))
		fail(cmd_word);
	printf("%ld\n", erx_prog_fd_fcntl(fd, cmds[at].cmd, flags_of(arg_word)));
}

/* fdseek FD OFF WHENCE: WHENCE is set, cur, end or a number; prints the answer. */
static void
do_fdseek(int fd, long long offset, const char *whence_word)
{
	const int whence = strcmp(whence_word, "set") == 0 ? SEEK_SET : strcmp(whence_word, "cur") == 0 ? SEEK_CUR :
	    strcmp(whence_word, "end") == 0 ? SEEK_END : (int)strtol(whence_word, NULL, 10);

	printf("%lld\n", (long long)erx_prog_fd_lseek(fd, (off_t)offset, whence));
}

/* fdioctl FD REQ V: REQ is fionbio, fioasync, fioclex, fionclex or winsize, with the int V; prints the answer. */
static void
do_fdioctl(int fd, const char *req_word, int value)
{
	const unsigned long request = strcmp(req_word, "fionbio") == 0 ? FIONBIO :
	    strcmp(req_word, "fioasync") == 0 ? FIOASYNC : strcmp(req_word, "fioclex") == 0 ? FIOCLEX :
	    strcmp(req_word, "fionclex") == 0 ? FIONCLEX : TIOCGWINSZ;
	struct winsize size;

	printf("%d\n", erx_prog_fd_ioctl(fd, request, request == TIOCGWINSZ ? (void *)&size : (void *)&value));
}

/* fdwritev FD TEXT...: one erx_prog_fd_writev, an entry a word; prints its count. */
static void
do_fdwritev(int fd, char *texts)
{
	struct iovec iov[8];
	char *rest = texts, *text;
	int count = 0;

	while (count < 8 && (text = strsep(&rest, " \n")) != NULL) {
		if (*text != '\0')
			iov[count++] = (struct iovec){ .iov_base = text, .iov_len = strlen(text) };
	}
	printf("%zd\n", erx_prog_fd_writev(fd, iov, count));
}

/* Each held slot of table as FD:CLOEXEC, a space between two, with no newline. */
static void
print_slots(const erx_prog_slot_t table[ERX_PROG_FDS_MAX])
{
	const char *sep = "";

	for (uint32_t fd = 0; fd < ERX_PROG_FDS_MAX; fd++) {
		if (table[fd].obj == NULL)
			continue;
		printf("%s%" PRIu32 ":%d", sep, fd, table[fd].cloexec ? 1 : 0);
		sep = " ";
	}
}

/* snapshot: the snapshot's slots (print_slots), each reference dropped once printed. */
static void
do_snapshot(void)
{
	static erx_prog_slot_t table[ERX_PROG_FDS_MAX];

	erx_prog_fd_snapshot(table);
	print_slots(table);
	printf("\n");
	for (uint32_t fd = 0; fd < ERX_PROG_FDS_MAX; fd++)
		if (table[fd].obj != NULL)
			erx_prog_obj_put(table[fd].obj);
}

/* The program's start as spawn.c reads it. */
const erx_prog_self_t *
erx_prog_self(void)
{
	static const erx_prog_self_t self = { .umask = 022 };

	return (&self);
}

/*
 * The planner spawn.c calls (liberx/program/spawn_plan.h), whose own tests are
 * test/host/spawn_plan_test.rb: prints the starter's table (print_slots) and
 * accepts the spawn with an all-zero plan, which names no descriptor
 * (ERX_SPAWN_FD_NONE), with the request's argv and env, so spawn.c goes on to
 * its send; a spawn here has no addopen.
 */
int
erx_spawn_plan(const erx_spawn_request_t *req, const erx_spawn_starter_t *starter, erx_spawn_plan_t *plan)
{
	print_slots(starter->table);
	memset(plan, 0, sizeof(*plan));
	plan->argv = req->argv;
	plan->envp = req->envp;
	return (0);
}

int
erx_spawn_plan_opens(const erx_spawn_request_t *req, const erx_spawn_starter_t *starter,
    erx_spawn_open_fn_t *fn, void *arg)
{
	(void)req;
	(void)starter;
	(void)fn;
	(void)arg;
	return (0);
}

/* posix_spawn: the planner's table (erx_spawn_plan above), then erx_prog_spawn's status, on one line. */
static void
do_posix_spawn(void)
{
	char *const none[] = { NULL };
	const erx_spawn_request_t req = { .path = "/bin/x", .argv = none, .envp = none };
	pid_t pid;
	int status;

	status = erx_prog_spawn(&pid, &req);
	printf(" %d\n", status);
}

int
main(int argc, char **argv)
{
	static char line[1 << 17], arg[1 << 17];
	char word[16];
	unsigned long long a, b;
	long long ms, ms2;
	FILE *requests;
	pthread_t executor;
	int fd, a_at;

	for (uint32_t value = 0; value < CAPS; value++)
		caps[value].fd = -1;
	if (argc != 2 || (requests = fopen(argv[1], "r")) == NULL)
		fail("usage: prog_fd_driver REQUESTS");
	setvbuf(stdout, NULL, _IOLBF, 0);
	if (pthread_create(&executor, NULL, executor_main, NULL) != 0)
		fail("pthread_create");
	while (fgets(line, sizeof(line), requests) != NULL) {
		expand(line, sizeof(line));
		if (sscanf(line, "%15s", word) != 1)
			continue;
		if (strcmp(word, "alias") == 0 && sscanf(line, "%*s %llu %llu", &a, &b) == 2) {
			cap_of(a)->alias = (uint32_t)b;
			printf("alias\n");
		} else if (strcmp(word, "failmap") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			failmap = (unsigned)a;
			printf("armed\n");
		} else if (strcmp(word, "start") == 0 && sscanf(line, "%*s %s", arg) == 1) {
			do_start(arg);
		} else if (strcmp(word, "report") == 0 && sscanf(line, "%*s %s", arg) == 1) {
			do_report(arg);
		} else if (strcmp(word, "reply") == 0 && sscanf(line, "%*s %s", arg) == 1) {
			free(armed_reply);
			armed_len = unhex(arg, &armed_reply);
			printf("armed\n");
		} else if (strcmp(word, "pipe2") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			int fds[2];
			int status = erx_prog_pipe2(fds, (int)a);

			if (status == 0)
				printf("ok %d %d\n", fds[0], fds[1]);
			else
				printf("%d\n", status);
		} else if (strcmp(word, "locked") == 0 && sscanf(line, "%*s %d %s", &fd, arg) == 2) {
			do_locked(fd, arg);
		} else if (strcmp(word, "dup") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			printf("%d\n", erx_prog_fd_dup(fd));
		} else if (strcmp(word, "close") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			printf("%d\n", erx_prog_fd_close(fd));
		} else if (strcmp(word, "hold") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			erx_prog_obj_t *got = erx_prog_fd_get(fd);

			if (got != NULL)
				held = got;
			printf("%s\n", got != NULL ? "held" : "none");
		} else if (strcmp(word, "drop") == 0) {
			erx_prog_obj_put(held);
			held = NULL;
			printf("dropped\n");
		} else if (strcmp(word, "state") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			do_state(fd);
		} else if (strcmp(word, "write") == 0 && sscanf(line, "%*s %d %s", &fd, arg) == 2) {
			do_write(fd, arg);
		} else if (strcmp(word, "read") == 0 && sscanf(line, "%*s %d %llu", &fd, &a) == 2) {
			do_read(fd, (size_t)a);
		} else if (strcmp(word, "fdmmap") == 0 && sscanf(line, "%*s %d %llu %15s %15s %llu", &fd, &a, arg,
		    arg + 16, &b) == 5) {
			do_fdmmap(fd, (size_t)a, arg, arg + 16, (off_t)b);
		} else if (strcmp(word, "fdstat") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			struct stat st;
			const int status = erx_prog_fd_fstat(fd, &st);

			printf("%d %o %lld\n", status, status == 0 ? (unsigned)st.st_mode : 0U,
			    status == 0 ? (long long)st.st_size : 0LL);
		} else if (strcmp(word, "fdseek") == 0 && sscanf(line, "%*s %d %lld %15s", &fd, &ms, arg) == 3) {
			do_fdseek(fd, ms, arg);
		} else if (strcmp(word, "fdioctl") == 0 && sscanf(line, "%*s %d %15s %lld", &fd, arg, &ms) == 3) {
			do_fdioctl(fd, arg, (int)ms);
		} else if (strcmp(word, "dup3") == 0 && sscanf(line, "%*s %d %lld %15s", &fd, &ms, arg) == 3) {
			printf("%d\n", erx_prog_fd_dup3(fd, (int)ms, (int)flags_of(arg)));
		} else if (strcmp(word, "fcntl") == 0 && sscanf(line, "%*s %d %15s %31s", &fd, arg, arg + 16) == 3) {
			do_fcntl(fd, arg, arg + 16);
		} else if (strcmp(word, "fdwritev") == 0 && sscanf(line, "%*s %d %n", &fd, &a_at) == 1) {
			do_fdwritev(fd, line + a_at);
		} else if (strcmp(word, "snapshot") == 0) {
			do_snapshot();
		} else if (strcmp(word, "posix_spawn") == 0) {
			do_posix_spawn();
		} else if (strcmp(word, "wpos") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			erx_prog_obj_t *const obj = erx_prog_fd_get(fd);

			printf("%" PRIu64 "\n", erx_pipe_end_of(obj)->u.w.st.wpos);
			erx_prog_obj_put(obj);
		} else if (strcmp(word, "reserve") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			do_reserve(a);
		} else if (strcmp(word, "munmap") == 0 && sscanf(line, "%*s %llx %llx", &a, &b) == 2) {
			printf("%d\n", erx_prog_fd_munmap(a, b));
		} else if (strcmp(word, "mapcheck") == 0 && sscanf(line, "%*s %llx %llx %15s %15s", &a, &b, arg, arg + 16) == 4) {
			printf("%d\n", erx_prog_fd_map_check(a, b, prot_of(arg), map_flags_of(arg + 16)));
		} else if (strcmp(word, "poke") == 0 && sscanf(line, "%*s %llx %llx", &a, &b) == 2) {
			*(volatile uint8_t *)(uintptr_t)a = (uint8_t)b;
			printf("poked\n");
		} else if (strcmp(word, "peek") == 0 && sscanf(line, "%*s %llx", &a) == 1) {
			printf("%x\n", *(volatile uint8_t *)(uintptr_t)a);
		} else if (strcmp(word, "setbits") == 0 && sscanf(line, "%*s %15s %llu %llx", arg, &a, &b) == 3) {
			do_setbits(arg, a, b);
		} else if (strcmp(word, "bits") == 0 && sscanf(line, "%*s %15s %llu", arg, &a) == 2) {
			do_bits(arg, a);
		} else if (strcmp(word, "poll") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			/* One poll of the end: its POLL* bits, 0 when nothing is ready. */
			erx_pipe_end_t *e = end_get(fd);

			printf("%d\n", erx_pipe_poll(e));
			erx_prog_obj_put(&e->obj);
		} else if (strcmp(word, "unwatch") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			/* A poll that watches the end and stops at once, as at a timeout. */
			erx_pipe_end_t *e = end_get(fd);
			erx_prog_waiter_t w;

			erx_pipe_watch(e, &w);
			erx_pipe_unwatch(e, &w);
			printf("unwatched\n");
			erx_prog_obj_put(&e->obj);
		} else if (strcmp(word, "bind") == 0 && sscanf(line, "%*s %llu %llu", &a, &b) == 2) {
			cap_of(a)->label = b;
			printf("bound\n");
		} else if (strcmp(word, "fdread") == 0 && sscanf(line, "%*s %d %llu", &fd, &a) == 2) {
			char answer[300];

			fd_read(fd, (size_t)a, answer, sizeof(answer));
			printf("%s\n", answer);
		} else if (strcmp(word, "fdwrite") == 0 && sscanf(line, "%*s %d %s", &fd, arg) == 2) {
			char answer[32];

			fd_write(fd, arg, answer, sizeof(answer));
			printf("%s\n", answer);
		} else if (strcmp(word, "fdpoll") == 0 && sscanf(line, "%*s %d %llx %lld", &fd, &a, &ms) == 3) {
			char answer[32];

			fd_poll(fd, (unsigned)a, ms, answer, sizeof(answer));
			printf("%s\n", answer);
		} else if (strcmp(word, "pollmany") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			do_pollmany((size_t)a);
		} else if (strcmp(word, "deadline") == 0 && sscanf(line, "%*s %lld %lld", &ms, &ms2) == 2) {
			do_deadline(ms, ms2);
		} else if (strcmp(word, "sigaction") == 0 && sscanf(line, "%*s %d %15s", &fd, word) == 2) {
			do_sigaction(fd, word);
		} else if (strcmp(word, "spawn") == 0) {
			do_spawn(line);
		} else if (strcmp(word, "join") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			do_join(a);
		} else if (strcmp(word, "waiters") == 0 && sscanf(line, "%*s %d %llu", &fd, &a) == 2) {
			do_waiters(fd, (unsigned)a);
		} else if (strcmp(word, "bitswait") == 0 && sscanf(line, "%*s %15s %llu %llx", arg, &a, &b) == 3) {
			do_bitswait(arg, a, b);
		} else if (strcmp(word, "notices") == 0) {
			printf("%s\n", notices[0] != '\0' ? notices + 1 : "none");
		} else if (strcmp(word, "caps") == 0) {
			do_caps();
		} else if (strcmp(word, "maps") == 0) {
			do_maps();
		} else {
			fail(line);
		}
	}
	/* Workers still stuck in a call end with the process. */
	fflush(stdout);
	_exit(0);
}
