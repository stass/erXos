/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host driver of test/host/prog_file_test.rb: liberx's file client
 * (liberx/program/file.c), the descriptor table (fd.c) and the data area
 * (data.c) over a stand-in channel.  The stand-in plays the program's
 * handler: it frames each request as the channel does, checks it with the
 * profile's generated request check, so a value the file client writes
 * wrong fails the case, and serves it from a small file system in memory,
 * copying read and write bytes through the data area as the session's
 * handler does.  Every request served is logged, so a case sees what was
 * sent.  The backend is faked over host memory; pipes and signals are not
 * linked, and reaching them fails the case.
 *
 * It reads one command a line from the file its argument names and prints
 * one answer a line.
 */

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>

#include "erx/abi.h"
#include "erx/etf.h"
#include "erx/file_core.h"
#include "erx/prog_profile.h"
#include "liberx/backend/api.h"
#include "liberx/program/channel.h"
#include "liberx/program/data.h"
#include "liberx/program/fd.h"
#include "liberx/program/file.h"
#include "liberx/program/pipe.h"
#include "liberx/program/program.h"

static _Noreturn void
fail(const char *why)
{
	printf("FAIL %s\n", why);
	fflush(stdout);
	_exit(1);
}

/* ---------------------------------------------------------------------
 * The backend, over host memory */

int
erx_vm_reserve(uint64_t space, uint64_t addr, uint64_t size, uint32_t flags, uint64_t *reserved)
{
	void *run;

	(void)space;
	(void)addr;
	(void)flags;
	run = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	if (run == MAP_FAILED)
		return (ERX_ENOMEM);
	*reserved = (uint64_t)(uintptr_t)run;
	return (ERX_OK);
}

int
erx_vm_commit(uint64_t space, uint64_t addr, uint64_t size)
{
	(void)space;
	(void)addr;
	(void)size;
	return (ERX_OK);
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
	return (munmap((void *)(uintptr_t)addr, (size_t)size) == 0 ? ERX_OK : ERX_EINVAL);
}

int
erx_vm_map(uint64_t space, uint64_t addr, uint64_t size, uint64_t mem, uint64_t offset, uint32_t prot)
{
	(void)space;
	(void)addr;
	(void)size;
	(void)mem;
	(void)offset;
	(void)prot;
	fail("no memory object is mapped");
}

static pthread_mutex_t futex_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t futex_cond = PTHREAD_COND_INITIALIZER;

int
erx_umtx_wait(uint64_t addr, uint32_t expected, uint64_t deadline)
{
	_Atomic uint32_t *const word = (_Atomic uint32_t *)(uintptr_t)addr;

	if (deadline != ERX_WAIT_FOREVER)
		fail("a data slot's wait has no deadline");
	pthread_mutex_lock(&futex_lock);
	while (atomic_load(word) == expected)
		pthread_cond_wait(&futex_cond, &futex_lock);
	pthread_mutex_unlock(&futex_lock);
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
	return (ERX_OK);
}

/* No case makes a pipe or raises a signal. */
bool
erx_pipe_end_held(void)
{
	return (false);
}

void
erx_pipe_end_lock(erx_pipe_end_t *end)
{
	(void)end;
	fail("a pipe end");
}

void
erx_pipe_end_unlock(erx_pipe_end_t *end)
{
	(void)end;
	fail("a pipe end");
}

int
erx_pipe_open(const erx_prog_descriptor_t *d, erx_pipe_end_t **out)
{
	(void)d;
	(void)out;
	fail("a pipe end");
}

ssize_t
erx_pipe_read(erx_pipe_end_t *end, void *buf, size_t len)
{
	(void)end;
	(void)buf;
	(void)len;
	fail("a pipe end");
}

ssize_t
erx_pipe_write(erx_pipe_end_t *end, const void *buf, size_t len)
{
	(void)end;
	(void)buf;
	(void)len;
	fail("a pipe end");
}

void
erx_pipe_release(erx_pipe_end_t *end)
{
	(void)end;
	fail("a pipe end");
}

void
erx_prog_sig_raise(int signo)
{
	(void)signo;
	fail("a signal");
}

/* The program's start: its umask and its data area of slots slots, which "slots" sets. */
/* The image's file gate, which only the stand-in gate answers. */
#define FILE_GATE	0x5a

static erx_prog_self_t self = { .umask = 022, .file_gate = { FILE_GATE } };

const erx_prog_self_t *
erx_prog_self(void)
{
	return (&self);
}

static void
area_make(uint32_t slots)
{
	if (self.data_area != NULL)
		fail("the data area is made once");
	self.data_bytes = erx_file_area_bytes(slots);
	self.data_slots = slots;
	/* Zeroed, as a new image's area is: each cell holds 0, the number before its slot's first record. */
	self.data_area = calloc(1, self.data_bytes);
	if (self.data_area == NULL)
		fail("no memory for the data area");
}

/* ---------------------------------------------------------------------
 * The stand-in handler */

#define FILES		4
#define FILE_BYTES	(4 * 65536)
#define OPENS		ERX_PROG_FDS_MAX

static pthread_mutex_t handler_lock = PTHREAD_MUTEX_INITIALIZER;
static struct file {
	char		 name[64];	/* "" for none */
	uint16_t	 mode;
	size_t		 size;
	uint8_t		 bytes[FILE_BYTES];
} files[FILES];
static struct open {
	struct file	*file;		/* NULL for a free open number */
	uint32_t	 flags;
	size_t		 offset;
} opens[OPENS];
static char log_text[8192];
static int fail_next;		/* the errno the next request answers, or 0 */
static uint32_t lie_next;	/* bytes the next read answers past its count */
static uint32_t slow;		/* microseconds a read waits after it fills its slot */
static int probe = -1;		/* the descriptor the next open's request tries, or -1 */
static int closing = -1;	/* the descriptor closed once the next request is sent, or -1 */

static void
log_line(const char *line)
{
	if (strlen(log_text) + strlen(line) + 2 > sizeof(log_text))
		fail("the log is full");
	strcat(log_text, " ");
	strcat(log_text, line);
}

static struct file *
file_find(const erx_profile_text_t *path)
{
	for (int at = 0; at < FILES; at++)
		if (files[at].name[0] != '\0' && strlen(files[at].name) == path->len &&
		    memcmp(files[at].name, path->bytes, path->len) == 0)
			return (&files[at]);
	return (NULL);
}

static struct file *
file_make(const erx_profile_text_t *path, uint16_t mode)
{
	for (int at = 0; at < FILES; at++) {
		if (files[at].name[0] == '\0') {
			if (path->len >= sizeof(files[at].name))
				fail("a name too long for the stand-in");
			memcpy(files[at].name, path->bytes, path->len);
			files[at].name[path->len] = '\0';
			files[at].mode = mode;
			files[at].size = 0;
			return (&files[at]);
		}
	}
	fail("no room for a file");
}

/* An open's answer: the lowest open number free, as the handler gives it. */
static void
opened(erx_prog_open_reply_t *r, struct file *f, uint32_t flags)
{
	for (uint16_t at = 0; at < OPENS; at++) {
		if (opens[at].file == NULL) {
			opens[at] = (struct open){ .file = f, .flags = flags };
			if ((flags & ERX_P9_O_TRUNC) != 0)
				f->size = 0;
			r->which = ERX_PROG_OPEN_REPLY_OK;
			r->u.ok.open = at;
			return;
		}
	}
	r->which = ERX_PROG_OPEN_REPLY_ERROR;
	r->u.error.errnum = EMFILE;
}

static void
open_error(erx_prog_open_reply_t *r, int errnum)
{
	r->which = ERX_PROG_OPEN_REPLY_ERROR;
	r->u.error.errnum = errnum;
}

static struct open *
open_find(uint16_t open)
{
	if (open >= OPENS || opens[open].file == NULL)
		fail("a request names an open the program does not own");
	return (&opens[open]);
}

static uint8_t *
slot_bytes(uint8_t slot)
{
	if (slot >= self.data_slots)
		fail("a data slot past the program's slots");
	return ((uint8_t *)self.data_area + erx_file_area_slot_offset(slot));
}

static void
serve_read(const erx_prog_request_t *q, erx_prog_io_reply_t *r)
{
	struct open *const o = open_find(q->u.file_read.open);
	const size_t left = o->file->size > o->offset ? o->file->size - o->offset : 0;
	const size_t n = left < q->u.file_read.io_count ? left : q->u.file_read.io_count;
	char line[64];

	memcpy(slot_bytes(q->u.file_read.data_slot), o->file->bytes + o->offset, n);
	o->offset += n;
	snprintf(line, sizeof(line), "read:%u:%u:%u", q->u.file_read.open, q->u.file_read.io_count,
	    q->u.file_read.data_slot);
	log_line(line);
	r->which = ERX_PROG_IO_REPLY_OK;
	r->u.ok.io_done = (uint32_t)n + lie_next;
	lie_next = 0;
}

static void
serve_write(const erx_prog_request_t *q, erx_prog_io_reply_t *r)
{
	struct open *const o = open_find(q->u.file_write.open);
	const uint32_t n = q->u.file_write.io_count;
	char line[64];

	if ((o->flags & ERX_P9_O_APPEND) != 0)
		o->offset = o->file->size;
	if (o->offset + n > FILE_BYTES)
		fail("a write past the stand-in's file");
	memcpy(o->file->bytes + o->offset, slot_bytes(q->u.file_write.data_slot), n);
	o->offset += n;
	if (o->offset > o->file->size)
		o->file->size = o->offset;
	snprintf(line, sizeof(line), "write:%u:%u:%u", q->u.file_write.open, n, q->u.file_write.data_slot);
	log_line(line);
	r->which = ERX_PROG_IO_REPLY_OK;
	r->u.ok.io_done = n;
}

/* A pread at its own offset, which moves no open's. */
static void
serve_pread(const erx_prog_request_t *q, erx_prog_io_reply_t *r)
{
	const struct open *const o = open_find(q->u.file_pread.open);
	const uint64_t at = (uint64_t)q->u.file_pread.file_offset;
	const size_t left = o->file->size > at ? o->file->size - (size_t)at : 0;
	const size_t n = left < q->u.file_pread.io_count ? left : q->u.file_pread.io_count;
	char line[96];

	if (n > 0)
		memcpy(slot_bytes(q->u.file_pread.data_slot), o->file->bytes + at, n);
	snprintf(line, sizeof(line), "pread:%u:%lld:%u:%u", q->u.file_pread.open,
	    (long long)q->u.file_pread.file_offset, q->u.file_pread.io_count, q->u.file_pread.data_slot);
	log_line(line);
	r->which = ERX_PROG_IO_REPLY_OK;
	r->u.ok.io_done = (uint32_t)n;
}

/* A pwrite at its own offset, which moves no open's. */
static void
serve_pwrite(const erx_prog_request_t *q, erx_prog_io_reply_t *r)
{
	const struct open *const o = open_find(q->u.file_pwrite.open);
	const uint64_t at = (uint64_t)q->u.file_pwrite.file_offset;
	const uint32_t n = q->u.file_pwrite.io_count;
	char line[96];

	if (at > FILE_BYTES || n > FILE_BYTES - at)
		fail("a pwrite past the stand-in's file");
	memcpy(o->file->bytes + at, slot_bytes(q->u.file_pwrite.data_slot), n);
	if (at + n > o->file->size)
		o->file->size = (size_t)(at + n);
	snprintf(line, sizeof(line), "pwrite:%u:%lld:%u:%u", q->u.file_pwrite.open,
	    (long long)q->u.file_pwrite.file_offset, n, q->u.file_pwrite.data_slot);
	log_line(line);
	r->which = ERX_PROG_IO_REPLY_OK;
	r->u.ok.io_done = n;
}

/* A seek, as the description moves its offset (erx_file_remote:seek_to/2). */
static void
serve_seek(const erx_prog_request_t *q, erx_prog_seek_reply_t *r)
{
	static const char *const names[] = { "bof", "cur", "eof" };
	struct open *const o = open_find(q->u.local_seek.open);
	const int64_t offset = q->u.local_seek.seek_offset;
	int64_t base;
	char line[96];

	switch (q->u.local_seek.whence) {
	case ERX_PROG_WHENCE_BOF:
		base = 0;
		break;
	case ERX_PROG_WHENCE_CUR:
		base = (int64_t)o->offset;
		break;
	default:
		base = (int64_t)o->file->size;
		break;
	}
	snprintf(line, sizeof(line), "seek:%u:%lld:%s", q->u.local_seek.open, (long long)offset,
	    names[q->u.local_seek.whence]);
	log_line(line);
	if (offset > 0 && base > INT64_MAX - offset) {
		*r = (erx_prog_seek_reply_t){ .which = ERX_PROG_SEEK_REPLY_ERROR, .u.error.errnum = EOVERFLOW };
	} else if (base + offset < 0) {
		*r = (erx_prog_seek_reply_t){ .which = ERX_PROG_SEEK_REPLY_ERROR, .u.error.errnum = EINVAL };
	} else {
		o->offset = (size_t)(base + offset);
		*r = (erx_prog_seek_reply_t){ .which = ERX_PROG_SEEK_REPLY_OK, .u.ok.file_offset = base + offset };
	}
}

/* ---------------------------------------------------------------------
 * The stand-in file gate: the session's file thread and its handler in one */

static _Thread_local erx_utcb_t utcb;
static uint32_t late;		/* microseconds the next gate record's reply waits after its wait, or 0 */
static bool refuse;		/* the next gate record is refused, as the core refuses one outside the layout */
static uint32_t last[ERX_PROG_DATA_SLOTS_MAX];	/* each slot's last number the core took */
static int gate_next = -1;	/* the status the next path record answers at the gate, or -1: elsewhere */

erx_utcb_t *
erx_utcb_self(void)
{
	return (&utcb);
}

/* A late reply: its cell, its number and its head, published after its delay, then the doorbell. */
struct late_reply {
	uint32_t			 delay;
	uint8_t				 slot;
	uint32_t			 number;
	erx_file_getattr_reply_t	 head;
};

static void
publish(uint8_t slot, uint32_t number, const void *head, size_t len)
{
	erx_file_cell_t *const cell = (erx_file_cell_t *)self.data_area + slot;

	memcpy(cell->head, head, len);
	atomic_store_explicit(&cell->sequence, number, memory_order_release);
}

static void *
late_main(void *arg)
{
	struct late_reply *const r = arg;

	usleep(r->delay);
	publish(r->slot, r->number, &r->head, sizeof(r->head));
	erx_prog_data_cells();
	free(r);
	return (NULL);
}

/*
 * A getattr record, as a description answers from a server that gives the mode, the links,
 * the size and the modification time to the nanosecond, and neither owner nor the other
 * times; atime holds a value it did not give, which the client must not read.  After a fail,
 * its errno, the attributes left holding values the client must not read either.
 */
static void
serve_getattr(const erx_file_record_t *r, erx_file_getattr_reply_t *reply)
{
	erx_file_getattr_head_t h;
	struct open *o;
	char line[32];

	memcpy(&h, r->head, sizeof(h));
	/* A stat by path, gate first: the stand-in places no path, so the client resends it on the channel. */
	if (h.place.number == ERX_FILE_PLACE_CWD) {
		*reply = (erx_file_getattr_reply_t){ .status = ERX_FILE_STATUS_ELSEWHERE };
		return;
	}
	if (h.place.number != ERX_FILE_PLACE_AT || h.place.u.at.f1 != 0 || h.place.u.at.f2 != ERX_FILE_LINK_FOLLOW)
		fail("an fstat that is no getattr of an open with an empty path");
	o = open_find((uint16_t)h.place.u.at.f0);
	snprintf(line, sizeof(line), "getattr:%" PRIu64, (uint64_t)h.place.u.at.f0);
	log_line(line);
	*reply = (erx_file_getattr_reply_t){ .attr = { .valid = ERX_P9_GETATTR_MASK_MODE | ERX_P9_GETATTR_MASK_NLINK |
	    ERX_P9_GETATTR_MASK_SIZE | ERX_P9_GETATTR_MASK_MTIME, .mode = S_IFREG | 0640, .nlink = 2,
	    .size = o->file->size, .mtime = { .e0 = (uint64_t)-86400, .e1 = 999999999 }, .atime = { .e0 = 77, .e1 = 5 } } };
	if (fail_next != 0) {
		reply->status = fail_next;
		fail_next = 0;
	}
}

/*
 * A path record other than an open or a stat: elsewhere, as a session whose namespace entry for
 * the path is no tree answers it, so the client resends it on the channel; or, after gate, logged
 * as its operation and its texts and answered at the gate with the status gate gave.
 */
static void
serve_path(const erx_file_record_t *r, uint8_t slot, erx_file_getattr_reply_t *reply)
{
	char line[2 * ERX_PROG_PATH_MAX + 32];

	*reply = (erx_file_getattr_reply_t){ .status = ERX_FILE_STATUS_ELSEWHERE };
	if (gate_next < 0)
		return;
	snprintf(line, sizeof(line), "gate:%s:%.*s", r->op->name, (int)r->tail.len,
	    (const char *)erx_prog_data_bytes(slot));
	log_line(line);
	reply->status = gate_next;
	gate_next = -1;
}

/*
 * The program's gate call: the record its words hold, decoded in the caller's form as the file
 * core decodes it, answered wait with its reply already in its slot's cell, as a session that
 * answers before the gate's wait reaches the caller does; or, after late, with its reply
 * published later by another thread, which then rings the doorbell.  Its numbers are the part of
 * the core's (docs/design-file-requests.md, "A request slot's states") that a program which never
 * sends a record twice reaches: a record runs only with the number after its slot's last, and a
 * refused one, after refuse, is answered EINVAL with nothing changed.
 */
int
erx_ipc_call(uint64_t gate, uint64_t tag, uint64_t send_by, uint64_t reply_by, erx_msgtag_t *reply)
{
	static uint8_t copy[ERX_FILE_COPY_MAX];
	const size_t words = erx_msgtag_raw_words_get(tag);
	uint64_t msg[ERX_MSG_WORDS];
	erx_file_call_word_t w;
	erx_file_getattr_reply_t answer;
	erx_file_record_t r;
	int32_t status = ERX_FILE_STATUS_WAIT;

	if (gate != FILE_GATE || send_by != ERX_WAIT_FOREVER || reply_by != ERX_WAIT_FOREVER || words > ERX_MSG_WORDS ||
	    words * sizeof(uint64_t) < sizeof(w))
		fail("a gate call not as a file record makes it");
	for (size_t word = 0; word < words; word++)
		(void)erx_utcb_mr_load(&utcb, word, &msg[word]);
	memcpy(&w, msg, sizeof(w));
	pthread_mutex_lock(&handler_lock);
	/* The head is the message past its call word, as the core takes it (liberx/erx_file_core.c, decode). */
	if (w.slot >= self.data_slots || !erx_file_record_decode(ERX_FILE_CALLER, (uint8_t *)msg + sizeof(w),
	    words * sizeof(uint64_t) - sizeof(w), erx_prog_data_bytes(w.slot), ERX_PROG_DATA_SLOT_BYTES, copy, &r))
		fail("a gate record the core refuses");
	if (refuse || w.sequence != last[w.slot] + 1) {
		refuse = false;
		status = ERX_FILE_EINVAL;
		goto answered;
	}
	last[w.slot] = w.sequence;
	/* An open by path, gate first: the stand-in places no path, so the client resends it on the channel. */
	if (r.op->number == ERX_FILE_OP_OPEN)
		answer = (erx_file_getattr_reply_t){ .status = ERX_FILE_STATUS_ELSEWHERE };
	else if (r.op->number == ERX_FILE_OP_GETATTR)
		serve_getattr(&r, &answer);
	else
		serve_path(&r, w.slot, &answer);
	if (late != 0) {
		struct late_reply *const later = malloc(sizeof(*later));
		pthread_t thread;

		if (later == NULL)
			fail("no memory for a late reply");
		*later = (struct late_reply){ .delay = late, .slot = w.slot, .number = w.sequence, .head = answer };
		late = 0;
		if (pthread_create(&thread, NULL, late_main, later) != 0 || pthread_detach(thread) != 0)
			fail("no thread for a late reply");
	} else {
		publish(w.slot, w.sequence, &answer, sizeof(answer));
	}
answered:
	pthread_mutex_unlock(&handler_lock);
	(void)erx_utcb_mr_store(&utcb, 0, (uint32_t)status);
	reply->raw = 0;
	(void)erx_msgtag_raw_words_set(&reply->raw, 1);
	return (ERX_OK);
}

/* A path call's answer: ok, or after a fail its errno. */
static erx_prog_done_reply_t
done_of(int errnum)
{
	if (errnum != 0)
		return ((erx_prog_done_reply_t){ .which = ERX_PROG_DONE_REPLY_ERROR, .u.error.errnum = errnum });
	return ((erx_prog_done_reply_t){ .which = ERX_PROG_DONE_REPLY_OK });
}

/* A stat of a path, answered as a getattr of an open of its file is, or ENOENT for none. */
static void
serve_stat(const erx_prog_request_t *q, erx_prog_getattr_reply_t *r)
{
	const struct file *const f = file_find(&q->u.file_stat.file_path);
	char line[ERX_PROG_PATH_MAX + 32];

	snprintf(line, sizeof(line), "stat:%.*s:%s", (int)q->u.file_stat.file_path.len,
	    (const char *)q->u.file_stat.file_path.bytes, q->u.file_stat.link == ERX_PROG_LINK_FOLLOW ? "follow" : "nofollow");
	log_line(line);
	*r = (erx_prog_getattr_reply_t){ .which = ERX_PROG_GETATTR_REPLY_OK,
	    .u.ok.stat = { .has_mode = true, .mode = S_IFREG | 0640, .has_nlink = true, .nlink = 2,
		.has_size = true, .size = f != NULL ? (int64_t)f->size : 0 } };
	if (fail_next != 0 || f == NULL) {
		r->which = ERX_PROG_GETATTR_REPLY_ERROR;
		r->u.error.errnum = fail_next != 0 ? fail_next : ENOENT;
	}
}

/* The handler's answer to request q, into *reply. */
/*
 * A chdir: logged, then answered with fail_next, or with the place the
 * stand-in reached, "/r" before an absolute path and "/r/" before a
 * relative one, so a getcwd shows the handler's answer and not the path.
 */
static void
serve_chdir(const erx_prog_request_t *q, erx_prog_cwd_reply_t *r)
{
	static char reached[ERX_PROG_PATH_MAX + 8];
	const erx_profile_text_t *path = &q->u.local_chdir.file_path;
	char line[ERX_PROG_PATH_MAX + 64];
	int n;

	snprintf(line, sizeof(line), "chdir:%.*s", (int)path->len, (const char *)path->bytes);
	log_line(line);
	if (fail_next != 0) {
		*r = (erx_prog_cwd_reply_t){ .which = ERX_PROG_CWD_REPLY_ERROR, .u.error.errnum = fail_next };
		return;
	}
	n = snprintf(reached, sizeof(reached), "/r%s%.*s", path->bytes[0] == (uint8_t)0x2f ? "" : "/",
	    (int)path->len, (const char *)path->bytes);
	*r = (erx_prog_cwd_reply_t){ .which = ERX_PROG_CWD_REPLY_OK,
	    .u.ok.cwd = { .bytes = (const uint8_t *)reached, .len = (size_t)n } };
}

/*
 * Where a path request's path starts: a directory's open is logged as at:N,
 * and one the stand-in does not hold, or did not open with O_DIRECTORY, makes
 * the request answer EBADF or ENOTDIR, as the handler answers them.
 */
static void
serve_base(const erx_prog_path_base_t *b)
{
	char line[32];
	const uint16_t open = b->u.dir.open;

	if (b->which != ERX_PROG_PATH_BASE_DIR)
		return;
	snprintf(line, sizeof(line), "at:%u", open);
	log_line(line);
	if (fail_next == 0 && (open >= OPENS || opens[open].file == NULL))
		fail_next = EBADF;
	if (fail_next == 0 && (opens[open].flags & ERX_P9_O_DIRECTORY) == 0)
		fail_next = ENOTDIR;
}

/* A time_set as the log writes it: omit, now, or SECONDS.NSEC. */
static void
time_text(char *out, size_t n, const erx_prog_time_set_t *t)
{
	if (t->which == ERX_PROG_TIME_SET_OMIT)
		snprintf(out, n, "omit");
	else if (t->which == ERX_PROG_TIME_SET_NOW)
		snprintf(out, n, "now");
	else
		snprintf(out, n, "%lld.%u", (long long)t->u.set.file_time.seconds, t->u.set.time_nsec);
}

/* A readlink: logged, then answered with fail_next, or with "/t/" and the path, the link's text. */
static void
serve_readlink(const erx_prog_request_t *q, erx_prog_readlink_reply_t *r)
{
	static char text[ERX_PROG_PATH_MAX + 8];
	const erx_profile_text_t *path = &q->u.file_readlink.file_path;
	char line[ERX_PROG_PATH_MAX + 64];
	int n;

	snprintf(line, sizeof(line), "readlink:%.*s", (int)path->len, (const char *)path->bytes);
	log_line(line);
	if (fail_next != 0) {
		*r = (erx_prog_readlink_reply_t){ .which = ERX_PROG_READLINK_REPLY_ERROR, .u.error.errnum = fail_next };
		return;
	}
	n = snprintf(text, sizeof(text), "/t/%.*s", (int)path->len, (const char *)path->bytes);
	*r = (erx_prog_readlink_reply_t){ .which = ERX_PROG_READLINK_REPLY_OK,
	    .u.ok.file_path = { .bytes = (const uint8_t *)text, .len = (size_t)n } };
}

static void
serve(const erx_prog_request_t *q, erx_prog_reply_t *reply)
{
	char line[ERX_PROG_PATH_MAX + 64], t0[32], t1[32];

	switch (q->which) {
	case ERX_PROG_REQUEST_FILE_LOPEN: serve_base(&q->u.file_lopen.path_base); break;
	case ERX_PROG_REQUEST_FILE_LCREATE: serve_base(&q->u.file_lcreate.path_base); break;
	case ERX_PROG_REQUEST_FILE_MKDIR: serve_base(&q->u.file_mkdir.path_base); break;
	case ERX_PROG_REQUEST_FILE_UNLINKAT: serve_base(&q->u.file_unlinkat.path_base); break;
	case ERX_PROG_REQUEST_FILE_RENAMEAT:
		serve_base(&q->u.file_renameat.path_base_1);
		serve_base(&q->u.file_renameat.path_base_2);
		break;
	case ERX_PROG_REQUEST_FILE_STAT: serve_base(&q->u.file_stat.path_base); break;
	case ERX_PROG_REQUEST_FILE_ACCESS: serve_base(&q->u.file_access.path_base); break;
	case ERX_PROG_REQUEST_FILE_CHMOD: serve_base(&q->u.file_chmod.path_base); break;
	case ERX_PROG_REQUEST_FILE_UTIMENS: serve_base(&q->u.file_utimens.path_base); break;
	case ERX_PROG_REQUEST_FILE_TRUNCATE: serve_base(&q->u.file_truncate.path_base); break;
	case ERX_PROG_REQUEST_FILE_READLINK: serve_base(&q->u.file_readlink.path_base); break;
	case ERX_PROG_REQUEST_LOCAL_CHDIR: serve_base(&q->u.local_chdir.path_base); break;
	default: break;
	}
	switch (q->which) {
	case ERX_PROG_REQUEST_FILE_LOPEN: {
		struct file *const f = file_find(&q->u.file_lopen.file_path);

		snprintf(line, sizeof(line), "lopen:%.*s:%#x", (int)q->u.file_lopen.file_path.len,
		    (const char *)q->u.file_lopen.file_path.bytes, q->u.file_lopen.open_flags);
		log_line(line);
		if (fail_next != 0)
			open_error(&reply->u.file_lopen, fail_next);
		else if (f == NULL)
			open_error(&reply->u.file_lopen, ENOENT);
		else
			opened(&reply->u.file_lopen, f, q->u.file_lopen.open_flags);
		break;
	}
	case ERX_PROG_REQUEST_FILE_LCREATE: {
		struct file *f = file_find(&q->u.file_lcreate.file_path);

		snprintf(line, sizeof(line), "lcreate:%.*s:%#x:%#o", (int)q->u.file_lcreate.file_path.len,
		    (const char *)q->u.file_lcreate.file_path.bytes, q->u.file_lcreate.open_flags,
		    q->u.file_lcreate.file_mode);
		log_line(line);
		if (fail_next != 0) {
			open_error(&reply->u.file_lcreate, fail_next);
		} else if (f != NULL && (q->u.file_lcreate.open_flags & ERX_P9_O_EXCL) != 0) {
			open_error(&reply->u.file_lcreate, EEXIST);
		} else {
			if (f == NULL)
				f = file_make(&q->u.file_lcreate.file_path, q->u.file_lcreate.file_mode);
			opened(&reply->u.file_lcreate, f, q->u.file_lcreate.open_flags);
		}
		break;
	}
	case ERX_PROG_REQUEST_FILE_READ:
		if (fail_next != 0) {
			reply->u.file_read = (erx_prog_io_reply_t){ .which = ERX_PROG_IO_REPLY_ERROR,
			    .u.error.errnum = fail_next };
			break;
		}
		serve_read(q, &reply->u.file_read);
		break;
	case ERX_PROG_REQUEST_FILE_WRITE:
		if (fail_next != 0) {
			reply->u.file_write = (erx_prog_io_reply_t){ .which = ERX_PROG_IO_REPLY_ERROR,
			    .u.error.errnum = fail_next };
			break;
		}
		serve_write(q, &reply->u.file_write);
		break;
	case ERX_PROG_REQUEST_FILE_PREAD:
		serve_pread(q, &reply->u.file_pread);
		break;
	case ERX_PROG_REQUEST_FILE_PWRITE:
		serve_pwrite(q, &reply->u.file_pwrite);
		break;
	case ERX_PROG_REQUEST_LOCAL_SEEK:
		serve_seek(q, &reply->u.local_seek);
		break;
	case ERX_PROG_REQUEST_FILE_MKDIR:
		snprintf(line, sizeof(line), "mkdir:%.*s:%#o", (int)q->u.file_mkdir.file_path.len,
		    (const char *)q->u.file_mkdir.file_path.bytes, q->u.file_mkdir.file_mode);
		log_line(line);
		reply->u.file_mkdir = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_UNLINKAT:
		snprintf(line, sizeof(line), "unlinkat:%.*s:%#x", (int)q->u.file_unlinkat.file_path.len,
		    (const char *)q->u.file_unlinkat.file_path.bytes, q->u.file_unlinkat.unlink_flags);
		log_line(line);
		reply->u.file_unlinkat = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_RENAMEAT: {
		static char both[2 * ERX_PROG_PATH_MAX + 16];

		snprintf(both, sizeof(both), "renameat:%.*s:%.*s", (int)q->u.file_renameat.file_path_1.len,
		    (const char *)q->u.file_renameat.file_path_1.bytes, (int)q->u.file_renameat.file_path_2.len,
		    (const char *)q->u.file_renameat.file_path_2.bytes);
		log_line(both);
		reply->u.file_renameat = done_of(fail_next);
		break;
	}
	case ERX_PROG_REQUEST_FILE_STAT:
		serve_stat(q, &reply->u.file_stat);
		break;
	case ERX_PROG_REQUEST_FILE_ACCESS:
		snprintf(line, sizeof(line), "access:%.*s:%u:%s", (int)q->u.file_access.file_path.len,
		    (const char *)q->u.file_access.file_path.bytes, q->u.file_access.access_mode,
		    q->u.file_access.link == ERX_PROG_LINK_FOLLOW ? "follow" : "nofollow");
		log_line(line);
		reply->u.file_access = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_CHMOD:
		snprintf(line, sizeof(line), "chmod:%.*s:%#o:%s", (int)q->u.file_chmod.file_path.len,
		    (const char *)q->u.file_chmod.file_path.bytes, q->u.file_chmod.file_mode,
		    q->u.file_chmod.link == ERX_PROG_LINK_FOLLOW ? "follow" : "nofollow");
		log_line(line);
		reply->u.file_chmod = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_UTIMENS:
		time_text(t0, sizeof(t0), &q->u.file_utimens.time_set_1);
		time_text(t1, sizeof(t1), &q->u.file_utimens.time_set_2);
		snprintf(line, sizeof(line), "utimens:%.*s:%s:%s:%s", (int)q->u.file_utimens.file_path.len,
		    (const char *)q->u.file_utimens.file_path.bytes, t0, t1,
		    q->u.file_utimens.link == ERX_PROG_LINK_FOLLOW ? "follow" : "nofollow");
		log_line(line);
		reply->u.file_utimens = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_FUTIMENS:
		time_text(t0, sizeof(t0), &q->u.file_futimens.time_set_1);
		time_text(t1, sizeof(t1), &q->u.file_futimens.time_set_2);
		snprintf(line, sizeof(line), "futimens:%u:%s:%s", q->u.file_futimens.open, t0, t1);
		log_line(line);
		reply->u.file_futimens = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_TRUNCATE:
		snprintf(line, sizeof(line), "truncate:%.*s:%lld", (int)q->u.file_truncate.file_path.len,
		    (const char *)q->u.file_truncate.file_path.bytes, (long long)q->u.file_truncate.file_offset);
		log_line(line);
		reply->u.file_truncate = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_FSYNC:
		snprintf(line, sizeof(line), "fsync:%u", q->u.file_fsync.open);
		log_line(line);
		reply->u.file_fsync = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_FTRUNCATE:
		snprintf(line, sizeof(line), "ftruncate:%u:%lld", q->u.file_ftruncate.open,
		    (long long)q->u.file_ftruncate.file_offset);
		log_line(line);
		reply->u.file_ftruncate = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_FILE_FCHMOD:
		snprintf(line, sizeof(line), "fchmod:%u:%#o", q->u.file_fchmod.open, q->u.file_fchmod.file_mode);
		log_line(line);
		reply->u.file_fchmod = done_of(fail_next);
		break;
	case ERX_PROG_REQUEST_LOCAL_CHDIR:
		serve_chdir(q, &reply->u.local_chdir);
		break;
	case ERX_PROG_REQUEST_FILE_READLINK:
		serve_readlink(q, &reply->u.file_readlink);
		break;
	case ERX_PROG_REQUEST_FILE_CLUNK:
		open_find(q->u.file_clunk.open)->file = NULL;
		snprintf(line, sizeof(line), "clunk:%u", q->u.file_clunk.open);
		log_line(line);
		reply->u.file_clunk.which = ERX_PROG_CLUNK_REPLY_OK;
		break;
	default:
		fail("a request that is no file request");
	}
	fail_next = 0;
}

/*
 * The stand-in channel: frames the request as channel.c does, with the
 * value's version byte giving way to the envelope's, checks it with the
 * generated request check, and runs fn on its answer.
 */
int
erx_prog_channel_request(uint16_t request, const uint8_t *value, size_t len, erx_prog_reply_fn_t *fn, void *arg)
{
	erx_prog_reply_t reply;
	static uint8_t scratch[262144];
	uint8_t frame[2 * ERX_PROG_PATH_MAX + 128];
	erx_profile_refusal_t refusal;
	erx_prog_request_t q;
	erx_etf_writer_t w;
	size_t head;
	uint8_t slot;

	erx_etf_writer_init(&w, frame, sizeof(frame));
	erx_etf_put_tuple(&w, 4);
	erx_etf_put_atom(&w, "erx_prog", strlen("erx_prog"));
	erx_etf_put_integer(&w, (int64_t)erx_prog_profile.version);
	erx_etf_put_integer(&w, 0);
	if (!erx_etf_writer_done(&w, &head) || len < 1 || head + len - 1 > sizeof(frame))
		fail("a request too large for the stand-in");
	memcpy(frame + head, value + 1, len - 1);
	/*
	 * Another thread's close of a descriptor the request names, after the
	 * request is sent and before it is answered: a close that drops the
	 * last reference clunks the open through this channel here.
	 */
	if (closing >= 0) {
		const int fd = closing;
		char line[32];

		closing = -1;
		snprintf(line, sizeof(line), "close:%d", erx_prog_fd_close(fd));
		log_line(line);
	}
	pthread_mutex_lock(&handler_lock);
	if (erx_prog_scratch_bytes(head + len - 1) > sizeof(scratch) ||
	    !erx_prog_check_request(frame, head + len - 1, scratch, sizeof(scratch), &slot, &q, &refusal)) {
		printf("refused: reason %d at %zu\n", (int)refusal.reason, refusal.offset);
		fail("a request the profile refuses");
	}
	if (q.which != request)
		fail("a request of another case than the one named");
	/* While an open waits for its reply, its slot is reserved: every call on it finds nothing. */
	if (probe >= 0 && (q.which == ERX_PROG_REQUEST_FILE_LOPEN || q.which == ERX_PROG_REQUEST_FILE_LCREATE)) {
		erx_prog_obj_t *const got = erx_prog_fd_get(probe);
		char line[64];

		/* A dup of 0 meanwhile takes the lowest slot the open has not reserved; a dup3 onto it is EBUSY. */
		snprintf(line, sizeof(line), "probe:%d:%d:%s:%d:%d", erx_prog_fd_close(probe), erx_prog_fd_dup(probe),
		    got == NULL ? "none" : "object", erx_prog_fd_dup(0), erx_prog_fd_dup3(0, probe, 0));
		log_line(line);
		if (got != NULL)
			erx_prog_obj_put(got);
		probe = -1;
	}
	serve(&q, &reply);
	pthread_mutex_unlock(&handler_lock);
	/* A slow read keeps its slot a while, so a slot two threads shared would be overwritten. */
	if (q.which == ERX_PROG_REQUEST_FILE_READ && slow != 0)
		usleep(slow);
	fn(&reply, arg);
	return (ERX_OK);
}

/* ---------------------------------------------------------------------
 * Commands */

/* Open flags by name, the host's own values, so a case reads the same on every host. */
static int
flags_of(const char *names)
{
	static const struct { const char *name; int flag; } table[] = {
		{ "rdonly", O_RDONLY }, { "wronly", O_WRONLY }, { "rdwr", O_RDWR }, { "creat", O_CREAT },
		{ "excl", O_EXCL }, { "trunc", O_TRUNC }, { "append", O_APPEND }, { "sync", O_SYNC },
		{ "dsync", O_DSYNC }, { "cloexec", O_CLOEXEC }, { "noctty", O_NOCTTY },
		{ "directory", O_DIRECTORY }, { "nofollow", O_NOFOLLOW }, { "nonblock", O_NONBLOCK },
		{ "accmode", O_WRONLY | O_RDWR }, { "async", O_ASYNC },
	};
	char copy[256], *word, *rest;
	int flags = 0;

	snprintf(copy, sizeof(copy), "%s", names);
	for (rest = copy; (word = strsep(&rest, "|")) != NULL;) {
		size_t at;

		for (at = 0; at < sizeof(table) / sizeof(table[0]) && strcmp(table[at].name, word) != 0; at++)
			continue;
		if (at == sizeof(table) / sizeof(table[0]))
			fail(word);
		flags |= table[at].flag;
	}
	return (flags);
}

/* The byte at offset of the pattern seed writes: distinct for each seed and offset. */
static uint8_t
pattern(unsigned seed, size_t offset)
{
	return ((uint8_t)(seed * 131 + offset * 7 + offset / 251));
}

/* Writes n bytes of seed's pattern from offset 0: the write's answer. */
static ssize_t
write_pattern(int fd, unsigned seed, size_t n)
{
	uint8_t *const buf = malloc(n);
	ssize_t wrote;

	for (size_t at = 0; at < n; at++)
		buf[at] = pattern(seed, at);
	wrote = erx_prog_fd_write(fd, buf, n);
	free(buf);
	return (wrote);
}

/* Reads n bytes and answers the count and whether they are seed's pattern from offset 0. */
static bool
read_check(int fd, unsigned seed, size_t n, ssize_t *got)
{
	uint8_t *const buf = malloc(n);
	bool same = true;

	*got = erx_prog_fd_read(fd, buf, n);
	for (ssize_t at = 0; at < *got; at++)
		same = same && buf[at] == pattern(seed, (size_t)at);
	free(buf);
	return (same);
}

static void
do_readn(int fd, unsigned seed, size_t n)
{
	ssize_t got;
	const bool same = read_check(fd, seed, n, &got);

	printf("%zd %s\n", got, same ? "same" : "differs");
}

/* The last mapping mmap made, and its length; the commands after it read and write it. */
static uint8_t *mapped;
static size_t mapped_len;

/*
 * The last mapping as text: its bytes up to the first NUL, or "-" for none,
 * then "z" and how many bytes after them to the mapping's last page's end
 * are zero, so a copy that stops at the file's end shows its zeros.
 */
static void
print_mapped(void)
{
	const size_t pages = (mapped_len + ERX_PAGE_SIZE - 1) & ~(size_t)(ERX_PAGE_SIZE - 1);
	size_t text = 0, zeros = 0;

	while (text < pages && mapped[text] != 0)
		text++;
	while (text + zeros < pages && mapped[text + zeros] == 0)
		zeros++;
	printf("%.*s z%zu\n", text == 0 ? 1 : (int)text, text == 0 ? "-" : (const char *)mapped, zeros);
}

/*
 * mmap FD LEN PROT FLAGS OFF: erx_prog_fd_mmap, PROT r, w, rw or none and
 * FLAGS shared, private or either with "+fixed".  The status, and for a
 * mapping the mapping as print_mapped shows it, or with seed the n bytes
 * checked against its pattern instead: "same" or "differs".
 */
static void
do_mmap(int fd, size_t len, const char *prot_word, const char *flags_word, off_t offset, long seed)
{
	const int prot = strcmp(prot_word, "none") == 0 ? PROT_NONE :
	    (strchr(prot_word, 'r') != NULL ? PROT_READ : 0) | (strchr(prot_word, 'w') != NULL ? PROT_WRITE : 0);
	const int flags = (strncmp(flags_word, "private", 7) == 0 ? MAP_PRIVATE : MAP_SHARED) |
	    (strstr(flags_word, "+fixed") != NULL ? MAP_FIXED : 0);
	void *addr = NULL;
	const int status = erx_prog_fd_mmap(fd, len, prot, flags, offset, &addr);
	bool same = true;

	if (status != 0 || (prot & PROT_READ) == 0) {
		printf("%d\n", status);
		return;
	}
	mapped = addr;
	mapped_len = len;
	if (seed < 0) {
		printf("0 ");
		print_mapped();
		return;
	}
	for (size_t at = 0; at < len; at++)
		same = same && mapped[at] == pattern((unsigned)seed, at);
	printf("0 %s\n", same ? "same" : "differs");
}

/* The lengths of a vector written as "L1,L2,...": the count of entries, at most max. */
static int
lengths_of(char *list, size_t *lens, int max)
{
	char *word;
	int count = 0;

	while ((word = strsep(&list, ",")) != NULL) {
		if (count == max)
			fail("a vector too long for the driver");
		lens[count++] = strtoul(word, NULL, 10);
	}
	return (count);
}

/* The entries of a vector of the lengths in list, each in a buffer of its own. */
static int
vector_make(char *list, struct iovec *iov, int max)
{
	size_t lens[16];
	const int count = lengths_of(list, lens, max < 16 ? max : 16);

	for (int at = 0; at < count; at++) {
		iov[at] = (struct iovec){ .iov_base = malloc(lens[at] + 1), .iov_len = lens[at] };
		if (iov[at].iov_base == NULL)
			fail("no memory for a vector");
	}
	return (count);
}

static void
vector_free(struct iovec *iov, int count)
{
	for (int at = 0; at < count; at++)
		free(iov[at].iov_base);
}

/* readv FD SEED START L1,L2,...: the count and whether the bytes are seed's pattern from START. */
static void
do_readv(int fd, unsigned seed, size_t start, char *list)
{
	struct iovec iov[16];
	const int count = vector_make(list, iov, 16);
	const ssize_t got = erx_prog_fd_readv(fd, iov, count);
	size_t at = 0;
	bool same = true;

	for (int entry = 0; entry < count && got > 0 && at < (size_t)got; entry++) {
		const uint8_t *const bytes = iov[entry].iov_base;

		for (size_t in = 0; in < iov[entry].iov_len && at < (size_t)got; in++, at++)
			same = same && bytes[in] == pattern(seed, start + at);
	}
	vector_free(iov, count);
	printf("%zd %s\n", got, same ? "same" : "differs");
}

/* writev FD SEED L1,L2,...: writes seed's pattern from 0 across the entries; the answer. */
static void
do_writev(int fd, unsigned seed, char *list)
{
	struct iovec iov[16];
	const int count = vector_make(list, iov, 16);
	size_t at = 0;

	for (int entry = 0; entry < count; entry++) {
		uint8_t *const bytes = iov[entry].iov_base;

		for (size_t in = 0; in < iov[entry].iov_len; in++, at++)
			bytes[in] = pattern(seed, at);
	}
	printf("%zd\n", erx_prog_fd_writev(fd, iov, count));
	vector_free(iov, count);
}

/* Two threads, each reading its own file whole rounds times through one data area. */
typedef struct racer {
	const char	*path;
	unsigned	 seed;
	size_t		 size;
	unsigned	 rounds;
	bool		 ok;
} racer_t;

static void *
racer_main(void *arg)
{
	racer_t *const r = arg;

	r->ok = true;
	for (unsigned round = 0; round < r->rounds && r->ok; round++) {
		const int fd = erx_prog_file_openat(AT_FDCWD, r->path, O_RDONLY, 0);
		ssize_t got;

		r->ok = fd >= 0 && read_check(fd, r->seed, r->size, &got) && got == (ssize_t)r->size &&
		    erx_prog_fd_close(fd) == 0;
	}
	return (NULL);
}

static void
do_race(unsigned rounds, size_t size)
{
	racer_t racers[2] = {
		{ .path = "/race/a", .seed = 1, .size = size, .rounds = rounds },
		{ .path = "/race/b", .seed = 2, .size = size, .rounds = rounds },
	};
	pthread_t threads[2];

	for (int at = 0; at < 2; at++) {
		const int fd = erx_prog_file_openat(AT_FDCWD, racers[at].path, O_WRONLY | O_CREAT, 0644);

		if (fd < 0 || write_pattern(fd, racers[at].seed, size) != (ssize_t)size)
			fail("the race's file");
		(void)erx_prog_fd_close(fd);
	}
	for (int at = 0; at < 2; at++)
		pthread_create(&threads[at], NULL, racer_main, &racers[at]);
	for (int at = 0; at < 2; at++)
		pthread_join(threads[at], NULL);
	printf("%s %s\n", racers[0].ok ? "ok" : "bad", racers[1].ok ? "ok" : "bad");
}

/* A script's DIRFD: "cwd" for AT_FDCWD, else its number. */
static int
dirfd_of(const char *word)
{
	return (strcmp(word, "cwd") == 0 ? AT_FDCWD : atoi(word));
}

/* A script's PATH: "@" for none, "%" for an empty one, "#N" for N bytes of 'a', else itself. */
static const char *
path_of(char *arg, size_t cap)
{
	if (arg[0] == '#') {
		const size_t n = strtoul(arg + 1, NULL, 10);

		if (n >= cap)
			fail("a path too long for the driver");
		memset(arg, 'a', n);
		arg[n] = '\0';
	}
	if (strcmp(arg, "@") == 0)
		return (NULL);
	if (strcmp(arg, "%") == 0)
		arg[0] = '\0';
	return (arg);
}

/* A time of a utimens or futimens command: now, omit, or SECONDS.NSEC. */
static struct timespec
time_of(const char *word)
{
	long long s = 0, ns = 0;

	if (strcmp(word, "now") == 0)
		return ((struct timespec){ .tv_nsec = UTIME_NOW });
	if (strcmp(word, "omit") == 0)
		return ((struct timespec){ .tv_nsec = UTIME_OMIT });
	(void)sscanf(word, "%lld.%lld", &s, &ns);
	return ((struct timespec){ .tv_sec = (time_t)s, .tv_nsec = (long)ns });
}

/* A script's *at flags: 0, removedir, nofollow, empty, or bad, a flag no path call takes. */
static int
at_flags(const char *word)
{
	if (strcmp(word, "removedir") == 0)
		return (AT_REMOVEDIR);
	if (strcmp(word, "nofollow") == 0)
		return (AT_SYMLINK_NOFOLLOW);
	if (strcmp(word, "empty") == 0)
		return (AT_EMPTY_PATH);
	if (strcmp(word, "bad") == 0)
		return (AT_SYMLINK_FOLLOW);
	return (0);
}

/* A stat's status, then mode nlink uid gid size, each time's seconds.nanoseconds and blksize. */
static void
print_stat(int status, const struct stat *st)
{
	if (status != 0)
		printf("%d\n", status);
	else
		printf("0 %o %lu %u %u %lld %lld.%ld %lld.%ld %lld.%ld %ld\n", (unsigned)st->st_mode,
		    (unsigned long)st->st_nlink, (unsigned)st->st_uid, (unsigned)st->st_gid,
		    (long long)st->st_size, (long long)st->st_atim.tv_sec, st->st_atim.tv_nsec,
		    (long long)st->st_mtim.tv_sec, st->st_mtim.tv_nsec,
		    (long long)st->st_ctim.tv_sec, st->st_ctim.tv_nsec, (long)st->st_blksize);
}

int
main(int argc, char **argv)
{
	static char line[2 * ERX_PROG_PATH_MAX + 256];
	static char arg[ERX_PROG_PATH_MAX + 64], path2[ERX_PROG_PATH_MAX + 64];
	char word[32], word2[32], arg2[256], t0[64], t1[64];
	unsigned long long a, b;
	long long off, id0, id1;
	FILE *script;
	int fd;

	if (argc != 2 || (script = fopen(argv[1], "r")) == NULL)
		fail("usage: prog_file_driver SCRIPT");
	while (fgets(line, sizeof(line), script) != NULL) {
		line[strcspn(line, "\n")] = '\0';
		if (sscanf(line, "%31s", word) != 1)
			continue;
		if (strcmp(word, "slots") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			area_make((uint32_t)a);
			printf("ok\n");
		} else if (strcmp(word, "umask") == 0 && sscanf(line, "%*s %llo", &a) == 1) {
			self.umask = (uint16_t)a;
			printf("ok\n");
		} else if (strcmp(word, "open") == 0 && sscanf(line, "%*s %31s %s %255s %llo", word, arg, arg2, &a) == 4) {
			/* open DIRFD PATH FLAGS MODE: "cwd" for AT_FDCWD; "@" for no path, "%" for an empty one, "#N" for N bytes of 'a'. */
			printf("%d\n", erx_prog_file_openat(dirfd_of(word), path_of(arg, sizeof(arg)), flags_of(arg2), (mode_t)a));
		} else if (strcmp(word, "write") == 0 && sscanf(line, "%*s %d %s", &fd, arg) == 2) {
			printf("%zd\n", erx_prog_fd_write(fd, arg, strlen(arg)));
		} else if (strcmp(word, "read") == 0 && sscanf(line, "%*s %d %llu", &fd, &a) == 2) {
			char buf[256] = { 0 };
			const ssize_t got = erx_prog_fd_read(fd, buf, a < sizeof(buf) - 1 ? (size_t)a : sizeof(buf) - 1);

			printf("%zd %s\n", got, got > 0 ? buf : "-");
		} else if (strcmp(word, "writen") == 0 && sscanf(line, "%*s %d %llu %llu", &fd, &a, &b) == 3) {
			printf("%zd\n", write_pattern(fd, (unsigned)a, (size_t)b));
		} else if (strcmp(word, "readn") == 0 && sscanf(line, "%*s %d %llu %llu", &fd, &a, &b) == 3) {
			do_readn(fd, (unsigned)a, (size_t)b);
		} else if (strcmp(word, "readv") == 0 && sscanf(line, "%*s %d %llu %llu %255s", &fd, &a, &b, arg2) == 4) {
			do_readv(fd, (unsigned)a, (size_t)b, arg2);
		} else if (strcmp(word, "writev") == 0 && sscanf(line, "%*s %d %llu %255s", &fd, &a, arg2) == 3) {
			do_writev(fd, (unsigned)a, arg2);
		} else if (strcmp(word, "close") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			printf("%d\n", erx_prog_fd_close(fd));
		} else if (strcmp(word, "dup") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			printf("%d\n", erx_prog_fd_dup(fd));
		} else if (strcmp(word, "dupall") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			int n = 0;

			while (erx_prog_fd_dup(fd) >= 0)
				n++;
			printf("%d\n", n);
		} else if (strcmp(word, "lseek") == 0 && sscanf(line, "%*s %d %lld %31s", &fd, &off, arg) == 3) {
			const int whence = strcmp(arg, "set") == 0 ? SEEK_SET : strcmp(arg, "cur") == 0 ? SEEK_CUR :
			    strcmp(arg, "end") == 0 ? SEEK_END : 3;

			printf("%lld\n", (long long)erx_prog_fd_lseek(fd, (off_t)off, whence));
		} else if (strcmp(word, "pread") == 0 && sscanf(line, "%*s %d %llu %lld", &fd, &a, &off) == 3) {
			char buf[256] = { 0 };
			const ssize_t got = erx_prog_fd_pread(fd, buf, a < sizeof(buf) - 1 ? (size_t)a : sizeof(buf) - 1, (off_t)off);

			printf("%zd %s\n", got, got > 0 ? buf : "-");
		} else if (strcmp(word, "mmap") == 0 && sscanf(line, "%*s %d %llu %31s %255s %lld", &fd, &a, word, arg2, &off) == 5) {
			do_mmap(fd, (size_t)a, word, arg2, (off_t)off, -1);
		} else if (strcmp(word, "mmapn") == 0 && sscanf(line, "%*s %d %llu %llu", &fd, &a, &b) == 3) {
			/* mmapn FD N SEED: a private read-only map of N bytes from 0, checked against SEED's pattern. */
			do_mmap(fd, (size_t)a, "r", "private", 0, (long)b);
		} else if (strcmp(word, "mapped") == 0) {
			print_mapped();
		} else if (strcmp(word, "mapwrite") == 0 && sscanf(line, "%*s %255s", arg) == 1) {
			memcpy(mapped, arg, strlen(arg));
			printf("ok\n");
		} else if (strcmp(word, "pwrite") == 0 && sscanf(line, "%*s %d %lld %255s", &fd, &off, arg) == 3) {
			printf("%zd\n", erx_prog_fd_pwrite(fd, arg, strlen(arg), (off_t)off));
		} else if (strcmp(word, "fstat") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			/* fstat FD: its status, then mode nlink uid gid size, each time's seconds.nanoseconds and blksize. */
			struct stat st;

			print_stat(erx_prog_fd_fstat(fd, &st), &st);
		} else if (strcmp(word, "mkdir") == 0 && sscanf(line, "%*s %31s %s %llo", word, arg, &a) == 3) {
			/* mkdir DIRFD PATH MODE, DIRFD and PATH as an open's. */
			printf("%d\n", erx_prog_file_mkdirat(dirfd_of(word), path_of(arg, sizeof(arg)), (mode_t)a));
		} else if (strcmp(word, "unlink") == 0 && sscanf(line, "%*s %31s %s %255s", word, arg, arg2) == 3) {
			/* unlink DIRFD PATH FLAGS: FLAGS 0, removedir or bad. */
			printf("%d\n", erx_prog_file_unlinkat(dirfd_of(word), path_of(arg, sizeof(arg)), at_flags(arg2)));
		} else if (strcmp(word, "rename") == 0 &&
		    sscanf(line, "%*s %31s %s %31s %s %llu", word, arg, word2, path2, &a) == 5) {
			/* rename DIRFD PATH DIRFD PATH FLAGS: FLAGS renameat2's, as a number. */
			printf("%d\n", erx_prog_file_renameat(dirfd_of(word), path_of(arg, sizeof(arg)), dirfd_of(word2),
			    path_of(path2, sizeof(path2)), (unsigned int)a));
		} else if (strcmp(word, "stat") == 0 && sscanf(line, "%*s %31s %s %255s", word, arg, arg2) == 3) {
			/* stat DIRFD PATH FLAGS: FLAGS 0, nofollow, empty or bad; its answer as fstat's. */
			struct stat st;

			print_stat(erx_prog_file_fstatat(dirfd_of(word), path_of(arg, sizeof(arg)), &st, at_flags(arg2)), &st);
		} else if (strcmp(word, "access") == 0 && sscanf(line, "%*s %31s %s %llu %255s", word, arg, &a, arg2) == 4) {
			/* access DIRFD PATH AMODE FLAGS: FLAGS 0, nofollow, eaccess or bad. */
			printf("%d\n", erx_prog_file_faccessat(dirfd_of(word), path_of(arg, sizeof(arg)), (int)a,
			    strcmp(arg2, "eaccess") == 0 ? AT_EACCESS : at_flags(arg2)));
		} else if (strcmp(word, "chmod") == 0 && sscanf(line, "%*s %31s %s %llo %255s", word, arg, &a, arg2) == 4) {
			/* chmod DIRFD PATH MODE FLAGS: FLAGS 0, nofollow or bad. */
			printf("%d\n", erx_prog_file_fchmodat(dirfd_of(word), path_of(arg, sizeof(arg)), (mode_t)a, at_flags(arg2)));
} else if (strcmp(word, "utimens") == 0 &&
    sscanf(line, "%*s %31s %s %63s %63s %255s", word, arg, t0, t1, arg2) == 5) {
	/* utimens DIRFD PATH T0 T1 FLAGS: each time now, omit or S.N; T0 null for no times. */
	const struct timespec times[2] = { time_of(t0), time_of(t1) };

	printf("%d\n", erx_prog_file_utimensat(dirfd_of(word), path_of(arg, sizeof(arg)),
	    strcmp(t0, "null") == 0 ? NULL : times, at_flags(arg2)));
} else if (strcmp(word, "futimens") == 0 && sscanf(line, "%*s %d %63s %63s", &fd, t0, t1) == 3) {
	const struct timespec times[2] = { time_of(t0), time_of(t1) };

	printf("%d\n", erx_prog_fd_futimens(fd, times));
} else if (strcmp(word, "chown") == 0 &&
    sscanf(line, "%*s %31s %s %lld %lld %255s", word, arg, &id0, &id1, arg2) == 5) {
	/* chown DIRFD PATH UID GID FLAGS: -1 for an id left as it is. */
	printf("%d\n", erx_prog_file_fchownat(dirfd_of(word), path_of(arg, sizeof(arg)), (uid_t)id0,
	    (gid_t)id1, at_flags(arg2)));
} else if (strcmp(word, "fchown") == 0 && sscanf(line, "%*s %d %lld %lld", &fd, &id0, &id1) == 3) {
	printf("%d\n", erx_prog_fd_fchown(fd, (uid_t)id0, (gid_t)id1));
} else if (strcmp(word, "truncate") == 0 && sscanf(line, "%*s %s %lld", arg, &off) == 2) {
			printf("%d\n", erx_prog_file_truncate(path_of(arg, sizeof(arg)), (off_t)off));
		} else if (strcmp(word, "chdir") == 0 && sscanf(line, "%*s %s", arg) == 1) {
			printf("%d\n", erx_prog_file_chdir(path_of(arg, sizeof(arg))));
		} else if (strcmp(word, "fchdir") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			printf("%d\n", erx_prog_file_fchdir(fd));
		} else if (strcmp(word, "readlink") == 0 && sscanf(line, "%*s %31s %s %llu", word, arg, &a) == 3) {
			/* readlink DIRFD PATH SIZE: its answer, then the bytes copied when it copied any. */
			char text[ERX_PROG_PATH_MAX];
			const ssize_t got = erx_prog_file_readlinkat(dirfd_of(word), path_of(arg, sizeof(arg)), text,
			    (size_t)a < sizeof(text) ? (size_t)a : sizeof(text));

			if (got > 0)
				printf("%zd %.*s\n", got, (int)got, text);
			else
				printf("%zd\n", got);
		} else if (strcmp(word, "getcwd") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			/* getcwd SIZE: its answer, the length with the NUL, then the text when it is one. */
			char cwd[ERX_PROG_PATH_MAX + 1];
			const long got = erx_prog_file_getcwd(cwd, (size_t)a);

			if (got > 0)
				printf("%ld %s\n", got, cwd);
			else
				printf("%ld\n", got);
		} else if (strcmp(word, "fsync") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			printf("%d\n", erx_prog_fd_fsync(fd));
		} else if (strcmp(word, "ftruncate") == 0 && sscanf(line, "%*s %d %lld", &fd, &off) == 2) {
			printf("%d\n", erx_prog_fd_ftruncate(fd, (off_t)off));
		} else if (strcmp(word, "fchmod") == 0 && sscanf(line, "%*s %d %llo", &fd, &a) == 2) {
			printf("%d\n", erx_prog_fd_fchmod(fd, (mode_t)a));
		} else if (strcmp(word, "fcntl") == 0 && sscanf(line, "%*s %d %31s %255s", &fd, arg, arg2) == 3) {
			/* fcntl FD getfd|getfl|setfl FLAGS: FLAGS as an open's, rdonly for none. */
			const int cmd = strcmp(arg, "getfd") == 0 ? F_GETFD : strcmp(arg, "getfl") == 0 ? F_GETFL : F_SETFL;

			printf("%ld\n", erx_prog_fd_fcntl(fd, cmd, flags_of(arg2)));
		} else if (strcmp(word, "fail") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			fail_next = (int)a;
			printf("ok\n");
		} else if (strcmp(word, "lie") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			lie_next = (uint32_t)a;
			printf("ok\n");
		} else if (strcmp(word, "probe") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			probe = fd;
			printf("ok\n");
		} else if (strcmp(word, "closing") == 0 && sscanf(line, "%*s %d", &fd) == 1) {
			closing = fd;
			printf("ok\n");
		} else if (strcmp(word, "gate") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			gate_next = (int)a;
			printf("ok\n");
		} else if (strcmp(word, "refuse") == 0) {
			refuse = true;
			printf("ok\n");
		} else if (strcmp(word, "late") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			late = (uint32_t)a;
			printf("ok\n");
		} else if (strcmp(word, "slow") == 0 && sscanf(line, "%*s %llu", &a) == 1) {
			slow = (uint32_t)a;
			printf("ok\n");
		} else if (strcmp(word, "race") == 0 && sscanf(line, "%*s %llu %llu", &a, &b) == 2) {
			do_race((unsigned)a, (size_t)b);
		} else if (strcmp(word, "log") == 0) {
			pthread_mutex_lock(&handler_lock);
			printf("%s\n", log_text[0] != '\0' ? log_text + 1 : "none");
			log_text[0] = '\0';
			pthread_mutex_unlock(&handler_lock);
		} else {
			fail(line);
		}
		fflush(stdout);
	}
	return (0);
}
