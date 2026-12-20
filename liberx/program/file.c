/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * liberx's file client (file.h).  Each call writes its request's value,
 * a term of the request union's file cases (abi/protocols/prog.txt), and
 * makes the request through the channel; the generated profile types the
 * reply by the request's case.  The open's flags are decided whole by
 * open_plan, a pure function of the call's arguments, before anything is
 * sent.
 */

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include "erx/abi.h"
#include "erx/etf.h"
#include "erx/file_record.h"
#include "erx/prog_profile.h"
#include "liberx/backend/api.h"
#include "liberx/program/channel.h"
#include "liberx/program/data.h"
#include "liberx/program/dirent.h"
#include "liberx/program/fd.h"
#include "liberx/program/file.h"
#include "liberx/program/pages.h"
#include "liberx/program/program.h"

/*
 * Every open on a 64-bit target is a large-file open; musl's open passes
 * O_LARGEFILE all the same.  The host's headers, for the host tests, have
 * none.
 */
#ifdef O_LARGEFILE
#define LARGEFILE	O_LARGEFILE
#else
#define LARGEFILE	0
#endif

/*
 * The open flags open_plan maps onto the request, and those it sends
 * nothing for: O_CLOEXEC is the slot's FD_CLOEXEC, and O_NONBLOCK, which
 * changes nothing for a regular file, is kept as the file's status alone.
 */
#define OPEN_MAPPED	(O_WRONLY | O_RDWR | O_CREAT | O_EXCL | O_TRUNC | O_APPEND | O_SYNC | O_DSYNC | \
			 O_DIRECTORY | O_NOFOLLOW)
#define OPEN_IGNORED	(O_CLOEXEC | O_NOCTTY | O_NONBLOCK | LARGEFILE)

/*
 * The working directory's text as the last chdir's answer gave it,
 * NUL-terminated: the startup message's, then each chdir's, "/" until the
 * start sets it.  The session's file core keeps the place every path
 * resolves from (docs/design-file-requests.md, "The working directory has
 * one keeper, the core"); this copy is what getcwd answers and what a
 * spawn plans a child's from, guarded by cwd_lock.  chdir_lock holds one
 * chdir at a time, through the gate and on the channel alike, from its
 * request to its answer, so the core takes chdirs in the order their
 * answers set the copy and the copy always names the core's place; getcwd
 * never waits on it.
 */
static pthread_mutex_t chdir_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t cwd_lock = PTHREAD_MUTEX_INITIALIZER;
static char cwd[ERX_PROG_PATH_MAX + 1] = "/";

/* A request's value: its paths, a renameat's two at most, and the rest of the term. */
#define VALUE_MAX	(2 * ERX_PROG_PATH_MAX + 64)

/* What an open sends: its request's case, lopen or lcreate, its 9P2000.L flags and lcreate's mode. */
typedef struct open_plan {
	uint16_t	request;
	uint32_t	p9_flags;
	uint16_t	mode;
} open_plan_t;

/*
 * The request openat's flags and mode ask for, the mode less umask: 0 and
 * *plan, or -EINVAL for the access mode 3 and for a flag outside
 * OPEN_MAPPED and OPEN_IGNORED.  Flags travel as 9P2000.L's values
 * (abi/protocols/9p.txt), mapped one by one, never as the architecture's.
 * O_CREAT chooses lcreate, which alone carries O_EXCL, as Linux ignores
 * O_EXCL without O_CREAT; O_DSYNC asks for 9P2000.L's sync, which the ABI
 * offers alone and which promises more than O_DSYNC does.  O_DIRECTORY and
 * O_NOFOLLOW travel as they are, whatever O_CREAT: the handler decides what
 * they mean with it, as FreeBSD's vn_open_cred does.
 */
static int
open_plan(int flags, mode_t mode, uint16_t umask, open_plan_t *plan)
{
	const int access = flags & (O_WRONLY | O_RDWR);
	const bool create = (flags & O_CREAT) != 0;
	uint32_t p9 = 0;

	if ((flags & ~(OPEN_MAPPED | OPEN_IGNORED)) != 0 || access == (O_WRONLY | O_RDWR))
		return (-EINVAL);
	if (access == O_WRONLY)
		p9 |= ERX_P9_O_WRONLY;
	if (access == O_RDWR)
		p9 |= ERX_P9_O_RDWR;
	if (create && (flags & O_EXCL) != 0)
		p9 |= ERX_P9_O_EXCL;
	if ((flags & O_TRUNC) != 0)
		p9 |= ERX_P9_O_TRUNC;
	if ((flags & O_APPEND) != 0)
		p9 |= ERX_P9_O_APPEND;
	if ((flags & (O_SYNC | O_DSYNC)) != 0)
		p9 |= ERX_P9_O_SYNC;
	if ((flags & O_DIRECTORY) != 0)
		p9 |= ERX_P9_O_DIRECTORY;
	if ((flags & O_NOFOLLOW) != 0)
		p9 |= ERX_P9_O_NOFOLLOW;
	*plan = (open_plan_t){
		.request = create ? ERX_PROG_REQUEST_FILE_LCREATE : ERX_PROG_REQUEST_FILE_LOPEN,
		.p9_flags = p9,
		.mode = create ? (uint16_t)(mode & ~(mode_t)umask & 07777) : 0,
	};
	return (0);
}

/*
 * A path a request names and where it starts (path_base of
 * abi/protocols/prog.txt): the working directory, for AT_FDCWD and for every
 * absolute path, or dir, the file object of dirfd's slot, whose open the
 * request names: an open of the core, whose description holds the
 * directory's place, or a handler's.  The core or the handler answers EBADF
 * and ENOTDIR for an open that is no directory; liberx answers ENOTDIR
 * itself for an object that is no file.
 * dir's reference is held until the reply, as a read holds its file's, so a
 * close meanwhile cannot clunk the open and let a new open take its number
 * before the handler resolves from it.
 */
typedef struct path_arg {
	const char	*path;
	size_t		 len;
	erx_prog_obj_t	*dir;		/* NULL for the working directory */
} path_arg_t;

static void
path_put(path_arg_t *p)
{
	if (p->dir != NULL)
		erx_prog_obj_put(p->dir);
	p->dir = NULL;
}

/*
 * Takes path and where it starts: 0, or -EFAULT for no path, -ENOENT for an
 * empty one, -ENAMETOOLONG past prog_path_max, and for a relative one -EBADF
 * for a dirfd the table does not hold and -ENOTDIR for an object no file
 * opened.  path_put lets go of what a 0 took.
 */
static int
path_take(int dirfd, const char *path, path_arg_t *p)
{
	*p = (path_arg_t){ .path = path };
	if (path == NULL)
		return (-EFAULT);
	p->len = strnlen(path, (size_t)ERX_PROG_PATH_MAX + 1);
	if (p->len == 0)
		return (-ENOENT);
	if (p->len > ERX_PROG_PATH_MAX)
		return (-ENAMETOOLONG);
	if (path[0] == '/' || dirfd == AT_FDCWD)
		return (0);
	if ((p->dir = erx_prog_fd_get(dirfd)) == NULL)
		return (-EBADF);
	switch (p->dir->kind) {
	case ERX_PROG_OBJ_FILE:
		return (0);
	case ERX_PROG_OBJ_NULL:
	case ERX_PROG_OBJ_PIPE:
	case ERX_PROG_OBJ_MEM:
		break;
	}
	path_put(p);
	return (-ENOTDIR);
}

/* Whether p's path goes through the gate first: one from "/" or the working directory, or from an open of the core. */
static bool
gated(const path_arg_t *p)
{
	return (p->dir == NULL || erx_prog_file_of(p->dir)->way == ERX_PROG_FILE_CORE);
}

/* Puts where p starts, cwd, {core, Index, Generation} or {dir, Open}, then its path. */
static void
put_path(erx_etf_writer_t *w, const path_arg_t *p)
{
	const uint64_t open = p->dir != NULL ? erx_prog_file_of(p->dir)->open : 0;

	if (p->dir == NULL) {
		erx_etf_put_atom(w, "cwd", 3);
	} else if (erx_prog_file_of(p->dir)->way == ERX_PROG_FILE_CORE) {
		/* A core open's number is its generation in the high 32 bits and its index in the low. */
		erx_etf_put_tuple(w, 3);
		erx_etf_put_atom(w, "core", 4);
		erx_etf_put_integer(w, open & UINT32_MAX);
		erx_etf_put_integer(w, open >> 32);
	} else {
		erx_etf_put_tuple(w, 2);
		erx_etf_put_atom(w, "dir", 3);
		erx_etf_put_integer(w, open);
	}
	erx_etf_put_binary(w, p->path, p->len);
}

/* Starts a request's value: its tuple of arity items, the atom group, file or local, and the operation op. */
static void
value_start(erx_etf_writer_t *w, uint8_t *value, uint32_t arity, const char *group, const char *op)
{
	erx_etf_writer_init(w, value, VALUE_MAX);
	erx_etf_put_tuple(w, arity);
	erx_etf_put_atom(w, group, strlen(group));
	erx_etf_put_atom(w, op, strlen(op));
}

/* A file request's reply_fn: a file reply holds no list, so a copy outlives its frame. */
static void
reply_copy(const erx_prog_reply_t *reply, void *arg)
{
	*(erx_prog_reply_t *)arg = *reply;
}

/* Makes the request whose value w holds: 0 and *reply, or -EIO when it is not made. */
static int
request(uint16_t which, erx_etf_writer_t *w, const uint8_t *value, erx_prog_reply_t *reply)
{
	size_t len;

	if (!erx_etf_writer_done(w, &len))
		return (-EIO);
	if (erx_prog_channel_request(which, value, len, reply_copy, reply) != ERX_OK)
		return (-EIO);
	return (0);
}

/*
 * An open's request: 0 with the open's way and number in *way and *open, a
 * handler's open or, for one the handler resolved onto /tmp, the core open it
 * installed in this image's table (docs/design-file-requests.md, "The
 * handler's places"); or a negative errno.
 */
static int
open_request(const path_arg_t *p, const open_plan_t *plan, erx_prog_file_way_t *way, uint64_t *open)
{
	uint8_t value[VALUE_MAX];
	const erx_prog_open_reply_t *answer;
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	if (plan->request == ERX_PROG_REQUEST_FILE_LCREATE) {
		value_start(&w, value, 6, "file", "lcreate");
		put_path(&w, p);
		erx_etf_put_integer(&w, plan->p9_flags);
		erx_etf_put_integer(&w, plan->mode);
		answer = &reply.u.file_lcreate;
	} else {
		value_start(&w, value, 5, "file", "lopen");
		put_path(&w, p);
		erx_etf_put_integer(&w, plan->p9_flags);
		answer = &reply.u.file_lopen;
	}
	if ((status = request(plan->request, &w, value, &reply)) != 0)
		return (status);
	switch (answer->which) {
	case ERX_PROG_OPEN_REPLY_ERROR:
		return (-answer->u.error.errnum);
	case ERX_PROG_OPEN_REPLY_CORE:
		*way = ERX_PROG_FILE_CORE;
		*open = (uint64_t)answer->u.core.core_generation << 32 | answer->u.core.core_index;
		return (0);
	case ERX_PROG_OPEN_REPLY_OK:
		break;
	}
	*way = ERX_PROG_FILE_HANDLER;
	*open = answer->u.ok.open;
	return (0);
}

/* {file, clunk, Open}: 0, or a negative errno. */
static int
clunk(uint16_t open)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	value_start(&w, value, 3, "file", "clunk");
	erx_etf_put_integer(&w, open);
	if ((status = request(ERX_PROG_REQUEST_FILE_CLUNK, &w, value, &reply)) != 0)
		return (status);
	return (reply.u.file_clunk.which == ERX_PROG_CLUNK_REPLY_ERROR ? -reply.u.file_clunk.u.error.errnum : 0);
}

/* A gate reply's status that is not 0 as a negative errno: an errno, or -EIO for a status no errno is. */
static int
gate_errno(int32_t status)
{
	return (status > 0 ? -status : -EIO);
}

static void	setattr_path(erx_file_setattr_head_t *, const path_arg_t *, bool, uint32_t);
static int	times_set(erx_file_setattr_head_t *, const struct timespec [2]);
static int	gate_readlink(const path_arg_t *, char *, size_t, ssize_t *);

/* Starts a record's head of op: every byte zero first, since the core refuses a head whose padding is not. */
#define	HEAD_START(head, which)	do {					\
	memset(&(head), 0, sizeof(head));					\
	(head).op = (which);							\
	(head).version = ERX_FILE_RECORD_VERSION;				\
} while (0)

/*
 * Sets a head's place to p's path, from "/" or the working directory, or
 * from p's open of the core, gated's, its last link followed when follow.
 */
#define	PLACE(place, p, follow)	do {					\
	const uint8_t link_ = (follow) ? ERX_FILE_LINK_FOLLOW : ERX_FILE_LINK_NOFOLLOW;	\
									\
	if ((p)->dir == NULL) {						\
		(place).number = ERX_FILE_PLACE_CWD;			\
		(place).u.cwd.f0 = (uint32_t)(p)->len;			\
		(place).u.cwd.f1 = link_;				\
	} else {							\
		(place).number = ERX_FILE_PLACE_AT;			\
		(place).u.at.f0 = erx_prog_file_of((p)->dir)->open;	\
		(place).u.at.f1 = (uint32_t)(p)->len;			\
		(place).u.at.f2 = link_;				\
	}								\
} while (0)

/*
 * A call by name through the image's file gate first
 * (docs/design-file-requests.md, "The handler's places"): head, len bytes,
 * whose varying fields are the n texts, in their order, each text[i] of
 * size[i] bytes and copied one after the other into the record's slot.
 * 0 or a negative errno the core answered, or 1 when it answered
 * resend, and the caller sends the same call to the handler on the
 * channel.  An answer's fields past its status, a made node's qid, are
 * not read.
 */
static int
gate_named(const void *head, size_t len, const char *const text[], const size_t size[], int n)
{
	union {
		int32_t			status;
		erx_file_mkdir_reply_t	mkdir;
		erx_file_symlink_reply_t symlink;
	} reply;
	size_t at = 0;
	uint32_t slot;
	int status;

	memset(&reply, 0, sizeof(reply));
	slot = erx_prog_data_take();
	for (int i = 0; i < n; i++) {
		memcpy((uint8_t *)erx_prog_data_bytes(slot) + at, text[i], size[i]);
		at += size[i];
	}
	status = erx_prog_data_call(slot, head, len, &reply, sizeof(reply));
	erx_prog_data_give(slot);
	if (status != 0)
		return (status);
	if (reply.status == ERX_FILE_STATUS_RESEND)
		return (1);
	return (reply.status != 0 ? gate_errno(reply.status) : 0);
}

/* Two paths of at most ERX_PROG_PATH_MAX bytes, or a path and a link's text, fill no more than a slot. */
_Static_assert(2 * (size_t)ERX_PROG_PATH_MAX <= ERX_PROG_DATA_SLOT_BYTES, "two texts fit a slot");

/* gate_named of a call with one path, p's, from "/" or the working directory. */
static int
gate_path(const void *head, size_t len, const path_arg_t *p)
{
	return (gate_named(head, len, (const char *const[]){ p->path }, (const size_t[]){ p->len }, 1));
}

/*
 * An open of a path from "/" or the working directory through the image's
 * file gate first (docs/design-file-requests.md, "The handler's places"): 0 and the core's
 * open in *open, a negative errno the core answered, or 1 when it answered
 * resend, and the caller sends the same open to the handler on the
 * channel.  flags were checked whole by open_plan, and mode is the plan's,
 * less umask; the path, len bytes, at most ERX_PROG_PATH_MAX, which a slot
 * holds, goes in the record's slot.
 */
static int
gate_open(const path_arg_t *p, int flags, uint16_t mode, uint64_t *open)
{
	const int access = flags & (O_WRONLY | O_RDWR);
	const bool create = (flags & O_CREAT) != 0;
	erx_file_open_reply_t reply = { 0 };
	erx_file_open_head_t head;
	uint32_t slot;
	int status;

	/* The core refuses a head whose padding is not zero, so every byte is set first. */
	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_OPEN;
	head.version = ERX_FILE_RECORD_VERSION;
	PLACE(head.place, p, (flags & O_NOFOLLOW) == 0);
	head.access = access == O_RDWR ? ERX_FILE_ACCESS_RDWR :
	    access == O_WRONLY ? ERX_FILE_ACCESS_WRITE : ERX_FILE_ACCESS_READ;
	/* As open_plan's: O_EXCL only with O_CREAT, and O_DSYNC asks for the stronger sync. */
	head.flags = (create ? ERX_FILE_OPEN_CREATE : 0) |
	    (create && (flags & O_EXCL) != 0 ? ERX_FILE_OPEN_EXCL : 0) |
	    ((flags & O_TRUNC) != 0 ? ERX_FILE_OPEN_TRUNC : 0) |
	    ((flags & O_APPEND) != 0 ? ERX_FILE_OPEN_APPEND : 0) |
	    ((flags & O_DIRECTORY) != 0 ? ERX_FILE_OPEN_DIRECTORY : 0) |
	    ((flags & (O_SYNC | O_DSYNC)) != 0 ? ERX_FILE_OPEN_SYNC : 0);
	head.mode = mode;
	slot = erx_prog_data_take();
	memcpy(erx_prog_data_bytes(slot), p->path, p->len);
	status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	erx_prog_data_give(slot);
	if (status != 0)
		return (status);
	if (reply.status == ERX_FILE_STATUS_RESEND)
		return (1);
	if (reply.status != 0)
		return (gate_errno(reply.status));
	*open = reply.open;
	return (0);
}

/*
 * A path from "/", the working directory or a core directory open goes
 * through the gate first, and the core's answer makes an open of the core;
 * one the core answers resend, and one from a handler's directory open, go
 * to the handler, whose answer
 * is a core open for one that lands on /tmp and is no directory, and a
 * handler's open for every other.
 */
int
erx_prog_file_openat(int dirfd, const char *path, int flags, mode_t mode)
{
	erx_prog_file_way_t way = ERX_PROG_FILE_HANDLER;
	erx_prog_file_t *file;
	open_plan_t plan;
	path_arg_t p;
	uint64_t number = 0;
	int fd, status;

	if ((status = open_plan(flags, mode, erx_prog_self()->umask, &plan)) != 0)
		return (status);
	/* The object and the slot come before the request, so an open that cannot be kept is never made. */
	if ((file = erx_prog_pages_take(sizeof(*file))) == NULL)
		return (-ENOMEM);
	if ((fd = erx_prog_fd_reserve()) < 0) {
		erx_prog_pages_give(file, sizeof(*file));
		return (fd);
	}
	if ((status = path_take(dirfd, path, &p)) == 0) {
		status = gated(&p) ? gate_open(&p, flags, plan.mode, &number) : 1;
		if (status == 0)
			way = ERX_PROG_FILE_CORE;
		else if (status == 1)
			status = open_request(&p, &plan, &way, &number);
	}
	path_put(&p);
	if (status != 0) {
		erx_prog_fd_unreserve(fd);
		erx_prog_pages_give(file, sizeof(*file));
		return (status);
	}
	*file = (erx_prog_file_t){
		.obj = { .kind = ERX_PROG_OBJ_FILE, .status = (uint32_t)(flags & (O_APPEND | O_NONBLOCK)) },
		.way = way,
		.open = number,
		.access = flags & (O_WRONLY | O_RDWR),
	};
	erx_prog_fd_fill(fd, &file->obj, (flags & O_CLOEXEC) != 0);
	return (fd);
}

int
erx_prog_file_open_bare(const char *path, int flags, mode_t mode, uint16_t umask, erx_prog_file_way_t *way,
    uint64_t *open)
{
	open_plan_t plan;
	int status;

	if ((status = open_plan(flags, mode, umask, &plan)) != 0)
		return (status);
	return (open_request(&(path_arg_t){ .path = path, .len = strlen(path) }, &plan, way, open));
}

/*
 * The four requests that move bytes through a data slot: each one's id, its
 * operation's atom after file, whether its bytes come back into the slot,
 * and whether it names an offset of its own (pread and pwrite) rather than
 * the description's.
 */
typedef struct io_request {
	uint16_t	 which;
	const char	*op;
	bool		 reading;
	bool		 placed;
} io_request_t;

static const io_request_t io_read = { ERX_PROG_REQUEST_FILE_READ, "read", true, false };
static const io_request_t io_pread = { ERX_PROG_REQUEST_FILE_PREAD, "pread", true, true };
static const io_request_t io_write = { ERX_PROG_REQUEST_FILE_WRITE, "write", false, false };
static const io_request_t io_pwrite = { ERX_PROG_REQUEST_FILE_PWRITE, "pwrite", false, true };

/* The reply of request rq within *reply, whose union names one member for each request case. */
static const erx_prog_io_reply_t *
io_answer(const io_request_t *rq, const erx_prog_reply_t *reply)
{
	if (rq == &io_read)
		return (&reply->u.file_read);
	if (rq == &io_pread)
		return (&reply->u.file_pread);
	if (rq == &io_write)
		return (&reply->u.file_write);
	return (&reply->u.file_pwrite);
}

/*
 * One part of request rq on open, count bytes through data slot slot, at
 * offset when rq is placed: 0 and *done, at most count, or a negative errno.
 */
static int
io(const io_request_t *rq, uint16_t open, int64_t offset, uint32_t count, uint32_t slot, uint32_t *done)
{
	uint8_t value[VALUE_MAX];
	const erx_prog_io_reply_t *answer;
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	value_start(&w, value, rq->placed ? 6 : 5, "file", rq->op);
	erx_etf_put_integer(&w, open);
	if (rq->placed)
		erx_etf_put_integer(&w, offset);
	erx_etf_put_integer(&w, count);
	erx_etf_put_integer(&w, slot);
	if ((status = request(rq->which, &w, value, &reply)) != 0)
		return (status);
	answer = io_answer(rq, &reply);
	if (answer->which == ERX_PROG_IO_REPLY_ERROR)
		return (-answer->u.error.errnum);
	/*
	 * The profile bounds the count by a slot; only the request knows its own
	 * count.  A write that took nothing would make a caller that writes the
	 * rest, as stdio does, ask again for ever.
	 */
	if (answer->u.ok.io_done > count)
		return (-EIO);
	if (!rq->reading && answer->u.ok.io_done == 0)
		return (-EIO);
	*done = answer->u.ok.io_done;
	return (0);
}

/*
 * One part of request rq on an open of the core, as io makes one on the
 * channel: a read or a write record through the gate on slot, at offset
 * when rq is placed and at the description's otherwise, its bytes at the
 * slot's start.  0 and *done, at most count, or a negative errno.
 */
static int
gate_io(const io_request_t *rq, uint64_t open, int64_t offset, uint32_t count, uint32_t slot, uint32_t *done)
{
	const uint64_t at = rq->placed ? (uint64_t)offset : ERX_FILE_IO_OFFSET_HERE;
	int status;

	if (rq->reading) {
		erx_file_read_reply_t reply = { 0 };
		erx_file_read_head_t head;

		/* The core refuses a head whose padding is not zero, so every byte is set first. */
		memset(&head, 0, sizeof(head));
		head.op = ERX_FILE_OP_READ;
		head.version = ERX_FILE_RECORD_VERSION;
		head.open = open;
		head.offset = at;
		head.count = count;
		if ((status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply))) != 0)
			return (status);
		status = reply.status;
		*done = reply.data;
	} else {
		erx_file_write_reply_t reply = { 0 };
		erx_file_write_head_t head;

		memset(&head, 0, sizeof(head));
		head.op = ERX_FILE_OP_WRITE;
		head.version = ERX_FILE_RECORD_VERSION;
		head.open = open;
		head.offset = at;
		head.data = count;
		if ((status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply))) != 0)
			return (status);
		status = reply.status;
		*done = reply.count;
	}
	if (status != 0)
		return (gate_errno(status));
	/* As io: a count past the one asked for, or a write that took nothing, breaks the protocol. */
	return (*done > count || (!rq->reading && *done == 0) ? -EIO : 0);
}

/*
 * Whether the part of a placed request after total bytes would start past
 * OFF_MAX, where no byte lies; offset, the call's, is 0 to OFF_MAX, which
 * is INT64_MAX for a 64-bit off_t (musl names no OFF_MAX).
 */
static bool
past_off_max(int64_t offset, size_t total)
{
	return (total > (uint64_t)(INT64_MAX - offset));
}

/*
 * Where a transfer stands in the caller's vector: the entry it is at and the
 * bytes of that entry already moved.
 */
typedef struct io_cursor {
	const struct iovec	*iov;
	int			 count;
	int			 at;
	size_t			 used;
} io_cursor_t;

/*
 * Moves up to n bytes between the slot's bytes and the vector from the
 * cursor on, out of the slot for a read and into it for a write, and moves
 * the cursor past them.  Every copy is bounded by n, at most a slot, and by
 * the room the step computed in the entry, so a length another thread
 * changes after vector_check never moves a byte past the slot; a caller that
 * changes its own vector during the call races only with itself.  The bytes
 * moved.
 */
static size_t
cursor_move(io_cursor_t *c, uint8_t *bytes, size_t n, bool reading)
{
	size_t moved = 0;

	while (moved < n && c->at < c->count) {
		const struct iovec entry = c->iov[c->at];
		const size_t room = entry.iov_len > c->used ? entry.iov_len - c->used : 0;
		const size_t step = room < n - moved ? room : n - moved;

		if (step != 0 && reading)
			memcpy((uint8_t *)entry.iov_base + c->used, bytes + moved, step);
		else if (step != 0)
			memcpy(bytes + moved, (const uint8_t *)entry.iov_base + c->used, step);
		moved += step;
		c->used += step;
		if (c->used >= entry.iov_len) {
			c->at++;
			c->used = 0;
		}
	}
	return (moved);
}

/*
 * Request rq for len bytes, 1 to SSIZE_MAX, of the vector iov, in parts
 * through one data slot, each part of a placed request at offset plus the
 * bytes the parts before it moved.  A write gathers each part into the slot
 * before its request, across as many entries as it spans; a read scatters
 * each part's bytes out of the slot after its reply.  A part that would
 * start past OFF_MAX is not made: the parts before it moved at least one
 * byte, since offset itself is at most OFF_MAX.
 */
static ssize_t
transfer(erx_prog_file_t *file, const io_request_t *rq, const struct iovec *iov, int count, size_t len,
    int64_t offset)
{
	const uint32_t slot = erx_prog_data_take();
	uint8_t *const bytes = erx_prog_data_bytes(slot);
	io_cursor_t cursor = { .iov = iov, .count = count };
	ssize_t result = 0;
	size_t total = 0;

	while (total < len && !(rq->placed && past_off_max(offset, total))) {
		uint32_t part = len - total < ERX_PROG_DATA_SLOT_BYTES ? (uint32_t)(len - total) :
		    ERX_PROG_DATA_SLOT_BYTES;
		const int64_t part_offset = rq->placed ? offset + (int64_t)total : 0;
		uint32_t done;
		int status;

		if (!rq->reading) {
			/* A vector shortened since vector_check gathers less; nothing left ends the call. */
			part = (uint32_t)cursor_move(&cursor, bytes, part, false);
			if (part == 0)
				break;
		}
		status = file->way == ERX_PROG_FILE_CORE ? gate_io(rq, file->open, part_offset, part, slot, &done) :
		    io(rq, (uint16_t)file->open, part_offset, part, slot, &done);
		if (status != 0) {
			result = status;
			break;
		}
		if (rq->reading)
			(void)cursor_move(&cursor, bytes, done, true);
		total += done;
		if (done < part)
			break;
	}
	erx_prog_data_give(slot);
	return (total > 0 ? (ssize_t)total : result);
}

/* The one entry of a read or write of len bytes at buf. */
static struct iovec
one_entry(const void *buf, size_t len)
{
	/* transfer only reads the entry's bytes for a write. */
	return ((struct iovec){ .iov_base = (void *)(uintptr_t)buf, .iov_len = len });
}

ssize_t
erx_prog_file_readv(erx_prog_file_t *file, const struct iovec *iov, int count, size_t len)
{
	return (transfer(file, &io_read, iov, count, len, 0));
}

ssize_t
erx_prog_file_writev(erx_prog_file_t *file, const struct iovec *iov, int count, size_t len)
{
	return (transfer(file, &io_write, iov, count, len, 0));
}

ssize_t
erx_prog_file_pread(erx_prog_file_t *file, void *buf, size_t len, off_t offset)
{
	const struct iovec entry = one_entry(buf, len);

	return (transfer(file, &io_pread, &entry, 1, len, offset));
}

ssize_t
erx_prog_file_pwrite(erx_prog_file_t *file, const void *buf, size_t len, off_t offset)
{
	const struct iovec entry = one_entry(buf, len);

	return (transfer(file, &io_pwrite, &entry, 1, len, offset));
}

/*
 * Linux's mapping type mask, its validating shared type and its no-reserve
 * flag, which musl defines (musl/include/sys/mman.h) and a host build's own
 * headers may lack (FreeBSD has no MAP_NORESERVE): there, the same values.
 */
#ifndef MAP_TYPE
#define MAP_TYPE		0x0f
#endif
#ifndef MAP_SHARED_VALIDATE
#define MAP_SHARED_VALIDATE	0x03
#endif
#ifndef MAP_NORESERVE
#define MAP_NORESERVE		0x4000
#endif

/* Whether a private copy of len bytes at offset may be made of file with flags, as file.h says. */
static int
map_copy_check(const erx_prog_file_t *file, size_t len, int flags, off_t offset)
{
	int64_t end;

	switch (flags & MAP_TYPE) {
	case MAP_PRIVATE:
		break;
	case MAP_SHARED:
	case MAP_SHARED_VALIDATE:
		return (-ENODEV);
	default:
		return (-EINVAL);
	}
	if (file->access == O_WRONLY)
		return (-EACCES);
	if ((flags & ~(MAP_TYPE | MAP_NORESERVE)) != 0)
		return (-ENOTSUP);
	if (len == 0 || offset < 0 || (offset & (ERX_PAGE_SIZE - 1)) != 0)
		return (-EINVAL);
	if (len > INT64_MAX || __builtin_add_overflow((int64_t)offset, (int64_t)len, &end))
		return (-EOVERFLOW);
	return (0);
}

/*
 * Reads len bytes of file from offset into the fresh pages at to, until the
 * file ends; the bytes past its end stay the zeros the pages were made with.
 */
static int
map_copy_fill(erx_prog_file_t *file, uint8_t *to, size_t len, off_t offset)
{
	size_t done = 0;
	ssize_t got;

	while (done < len) {
		got = erx_prog_file_pread(file, to + done, len - done, offset + (off_t)done);
		if (got < 0)
			return (got == -EISDIR ? -ENODEV : (int)got);
		if (got == 0)
			break;
		done += (size_t)got;
	}
	return (0);
}

int
erx_prog_file_map_copy(erx_prog_file_t *file, size_t len, int prot, int flags, off_t offset, void **addr)
{
	/* The pages are read-write once committed; a copy asked without write keeps less. */
	const uint32_t kept = (prot & PROT_WRITE) != 0 ? ERX_PROT_RW : (prot & PROT_READ) != 0 ? ERX_PROT_R : ERX_PROT_NONE;
	uint64_t base, size;
	int result;

	if ((result = map_copy_check(file, len, flags, offset)) != 0)
		return (result);
	/* len is 1 to INT64_MAX, so its pages do not overflow. */
	size = erx_prog_page_round(len);
	if (erx_vm_reserve(ERX_CAP_SELF, 0, size, 0, &base) != ERX_OK)
		return (-ENOMEM);
	if (erx_vm_commit(ERX_CAP_SELF, base, size) != ERX_OK)
		result = -ENOMEM;
	else
		result = map_copy_fill(file, (uint8_t *)(uintptr_t)base, len, offset);
	if (result == 0 && kept != ERX_PROT_RW && erx_space_protect(ERX_CAP_SELF, base, size, kept) != ERX_OK)
		result = -ENOMEM;
	if (result != 0) {
		(void)erx_vm_release(ERX_CAP_SELF, base, size);
		return (result);
	}
	*addr = (void *)(uintptr_t)base;
	return (0);
}

/*
 * A readdir of a directory's core open through the image's file gate, from
 * and advancing the description's own offset, as lseek shares it
 * (docs/design-file-requests.md, "Descriptions"): the entries the core
 * packed in the record's slot, at most count bytes, converted into buf, len
 * bytes; or a negative errno.
 */
static ssize_t
gate_getdents(const erx_prog_file_t *file, uint32_t count, void *buf, size_t len)
{
	erx_file_readdir_reply_t reply = { 0 };
	erx_file_readdir_head_t head;
	uint32_t slot;
	ssize_t result;

	HEAD_START(head, ERX_FILE_OP_READDIR);
	head.open = file->open;
	head.offset = ERX_FILE_IO_OFFSET_HERE;
	head.count = count;
	slot = erx_prog_data_take();
	result = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	if (result == 0 && reply.status != 0)
		result = gate_errno(reply.status);
	else if (result == 0 && reply.entries > count)
		result = -EIO;
	else if (result == 0)
		result = erx_prog_dirents(erx_prog_data_bytes(slot), reply.entries, buf, len);
	erx_prog_data_give(slot);
	return (result);
}

ssize_t
erx_prog_file_getdents(erx_prog_file_t *file, void *buf, size_t len)
{
	const uint32_t count = erx_prog_dirent_count(len);
	uint8_t value[VALUE_MAX];
	const erx_prog_io_reply_t *answer;
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	uint32_t slot;
	ssize_t result;

	if (count == 0)
		return (-EINVAL);
	if (file->way == ERX_PROG_FILE_CORE)
		return (gate_getdents(file, count, buf, len));
	slot = erx_prog_data_take();
	value_start(&w, value, 5, "file", "readdir");
	erx_etf_put_integer(&w, file->open);
	erx_etf_put_integer(&w, count);
	erx_etf_put_integer(&w, slot);
	if ((result = request(ERX_PROG_REQUEST_FILE_READDIR, &w, value, &reply)) == 0) {
		answer = &reply.u.file_readdir;
		if (answer->which == ERX_PROG_IO_REPLY_ERROR)
			result = -answer->u.error.errnum;
		else if (answer->u.ok.io_done > count)
			result = -EIO;
		else
			result = erx_prog_dirents(erx_prog_data_bytes(slot), answer->u.ok.io_done, buf, len);
	}
	erx_prog_data_give(slot);
	return (result);
}

/* The protocol's name of an lseek whence: bof, cur or eof, or NULL for any other. */
static const char *
whence_name(int whence)
{
	switch (whence) {
	case SEEK_SET:
		return ("bof");
	case SEEK_CUR:
		return ("cur");
	case SEEK_END:
		return ("eof");
	}
	return (NULL);
}

/* lseek of an open of the core: a seek record through the gate, on a data slot of its own. */
static off_t
gate_seek(uint64_t open, off_t offset, int whence)
{
	erx_file_seek_reply_t reply = { 0 };
	erx_file_seek_head_t head;
	uint32_t slot;
	int status;

	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_SEEK;
	head.version = ERX_FILE_RECORD_VERSION;
	head.open = open;
	head.offset = offset;
	head.whence = whence == SEEK_SET ? ERX_FILE_WHENCE_BOF : whence == SEEK_CUR ? ERX_FILE_WHENCE_CUR :
	    ERX_FILE_WHENCE_EOF;
	slot = erx_prog_data_take();
	status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	erx_prog_data_give(slot);
	if (status != 0)
		return (status);
	return (reply.status != 0 ? gate_errno(reply.status) : (off_t)reply.offset);
}

off_t
erx_prog_file_seek(erx_prog_file_t *file, off_t offset, int whence)
{
	const char *const name = whence_name(whence);
	uint8_t value[VALUE_MAX];
	const erx_prog_seek_reply_t *answer;
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	if (name == NULL)
		return (-EINVAL);
	if (file->way == ERX_PROG_FILE_CORE)
		return (gate_seek(file->open, offset, whence));
	value_start(&w, value, 5, "local", "seek");
	erx_etf_put_integer(&w, file->open);
	erx_etf_put_integer(&w, offset);
	erx_etf_put_atom(&w, name, strlen(name));
	if ((status = request(ERX_PROG_REQUEST_LOCAL_SEEK, &w, value, &reply)) != 0)
		return (status);
	answer = &reply.u.local_seek;
	if (answer->which == ERX_PROG_SEEK_REPLY_ERROR)
		return (-answer->u.error.errnum);
	return (answer->u.ok.file_offset);
}

/* A time the server gave, or 0 and 0 for one it did not. */
static struct timespec
stat_time(bool has, erx_profile_time_t time, bool has_nsec, uint32_t nsec)
{

	return ((struct timespec){ .tv_sec = has ? time.seconds : 0, .tv_nsec = has && has_nsec ? nsec : 0 });
}

/*
 * A getattr's answer as a struct stat: 0, or its negative errno.  A regular
 * file's st_blksize is the bytes one request moves, a data slot's, so a
 * program that sizes its buffer from it, as stdio does, makes each request
 * a whole slot; any other file's is 0, which leaves such a program its
 * default.
 */
static int
stat_of(const erx_prog_getattr_reply_t *answer, struct stat *st)
{
	const erx_prog_stat_t *a;

	if (answer->which == ERX_PROG_GETATTR_REPLY_ERROR)
		return (-answer->u.error.errnum);
	a = &answer->u.ok.stat;
	*st = (struct stat){
		.st_mode = a->has_mode ? a->mode : 0,
		.st_nlink = a->has_nlink ? a->nlink : 0,
		.st_uid = a->has_uid ? a->uid : 0,
		.st_gid = a->has_gid ? a->gid : 0,
		.st_size = a->has_size ? a->size : 0,
		.st_atim = stat_time(a->has_atime, a->atime, a->has_atime_nsec, a->atime_nsec),
		.st_mtim = stat_time(a->has_mtime, a->mtime, a->has_mtime_nsec, a->mtime_nsec),
		.st_ctim = stat_time(a->has_ctime, a->ctime, a->has_ctime_nsec, a->ctime_nsec),
		.st_ino = a->has_ino ? a->ino.value : 0,
		.st_dev = a->has_dev ? a->dev.value : 0,
		.st_rdev = a->has_rdev ? a->rdev.value : 0,
		.st_blksize = a->has_mode && S_ISREG(a->mode) ? ERX_PROG_DATA_SLOT_BYTES : 0,
	};
	return (0);
}

/* A time of a getattr record's attributes, or 0 and 0 when valid does not hold it. */
static struct timespec
attr_time(uint64_t valid, uint64_t bit, uint64_t seconds, uint32_t nsec)
{

	return ((struct timespec){ .tv_sec = (valid & bit) != 0 ? (time_t)seconds : 0,
	    .tv_nsec = (valid & bit) != 0 ? nsec : 0 });
}

/*
 * A getattr record's reply as a struct stat, as stat_of reads a request's: 0, its negative
 * errno, or -EOVERFLOW for a link count or size struct stat cannot hold.  Each field
 * valid does not hold is 0.
 */
static int
stat_of_record(const erx_file_getattr_reply_t *r, struct stat *st)
{
	const uint64_t valid = r->attr.valid;
	const bool mode = (valid & ERX_P9_GETATTR_MASK_MODE) != 0;

	if (r->status != 0)
		return (-r->status);
	if ((valid & ERX_P9_GETATTR_MASK_NLINK) != 0 && r->attr.nlink != (nlink_t)r->attr.nlink)
		return (-EOVERFLOW);
	if ((valid & ERX_P9_GETATTR_MASK_SIZE) != 0 && r->attr.size > (uint64_t)INT64_MAX)
		return (-EOVERFLOW);
	*st = (struct stat){
		.st_mode = mode ? r->attr.mode : 0,
		.st_nlink = (valid & ERX_P9_GETATTR_MASK_NLINK) != 0 ? (nlink_t)r->attr.nlink : 0,
		.st_uid = (valid & ERX_P9_GETATTR_MASK_UID) != 0 ? r->attr.uid : 0,
		.st_gid = (valid & ERX_P9_GETATTR_MASK_GID) != 0 ? r->attr.gid : 0,
		.st_size = (valid & ERX_P9_GETATTR_MASK_SIZE) != 0 ? (off_t)r->attr.size : 0,
		.st_atim = attr_time(valid, ERX_P9_GETATTR_MASK_ATIME, r->attr.atime.e0, r->attr.atime.e1),
		.st_mtim = attr_time(valid, ERX_P9_GETATTR_MASK_MTIME, r->attr.mtime.e0, r->attr.mtime.e1),
		.st_ctim = attr_time(valid, ERX_P9_GETATTR_MASK_CTIME, r->attr.ctime.e0, r->attr.ctime.e1),
		.st_ino = (valid & ERX_P9_GETATTR_MASK_INO) != 0 ? r->attr.qid.e2 : 0,
		.st_dev = r->dev,
		.st_rdev = (valid & ERX_P9_GETATTR_MASK_RDEV) != 0 ? r->attr.rdev : 0,
		.st_blksize = mode && S_ISREG(r->attr.mode) ? ERX_PROG_DATA_SLOT_BYTES : 0,
	};
	return (0);
}

/*
 * A getattr record of the open with an empty path, through the image's file gate on a data
 * slot of its own (docs/design-file-requests.md, "The file gate and the file thread").
 */
int
erx_prog_file_getattr(erx_prog_file_t *file, struct stat *st)
{
	erx_file_getattr_reply_t reply = { 0 };
	erx_file_getattr_head_t head;
	uint32_t slot;
	int status;

	/* The core refuses a head whose padding is not zero, so every byte is set first. */
	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_GETATTR;
	head.version = ERX_FILE_RECORD_VERSION;
	head.place.number = ERX_FILE_PLACE_AT;
	head.place.u.at.f0 = file->open;	/* the open; f1, the path's bytes, stays 0 */
	head.place.u.at.f2 = ERX_FILE_LINK_FOLLOW;
	slot = erx_prog_data_take();
	status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	erx_prog_data_give(slot);
	return (status != 0 ? status : stat_of_record(&reply, st));
}

/*
 * A stat of a path from "/" or the working directory through the image's file gate first
 * (docs/design-file-requests.md, "The handler's places"): 0 or a negative
 * errno the core answered, or 1 when it answered resend, and the caller
 * sends the same call to the handler on the channel.  Its path goes in the
 * record's slot, len bytes, at most ERX_PROG_PATH_MAX, which a slot holds.
 */
static int
gate_stat(const path_arg_t *p, int flags, struct stat *st)
{
	erx_file_getattr_reply_t reply = { 0 };
	erx_file_getattr_head_t head;
	uint32_t slot;
	int status;

	/* The core refuses a head whose padding is not zero, so every byte is set first. */
	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_GETATTR;
	head.version = ERX_FILE_RECORD_VERSION;
	PLACE(head.place, p, (flags & AT_SYMLINK_NOFOLLOW) == 0);
	slot = erx_prog_data_take();
	memcpy(erx_prog_data_bytes(slot), p->path, p->len);
	status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	erx_prog_data_give(slot);
	if (status != 0)
		return (status);
	return (reply.status == ERX_FILE_STATUS_RESEND ? 1 : stat_of_record(&reply, st));
}

/* Puts a path call's link: follow, or with AT_SYMLINK_NOFOLLOW nofollow. */
static void
put_link(erx_etf_writer_t *w, int flags)
{
	const bool nofollow = (flags & AT_SYMLINK_NOFOLLOW) != 0;

	erx_etf_put_atom(w, nofollow ? "nofollow" : "follow", nofollow ? 8 : 6);
}

/*
 * Whether an *at call with AT_EMPTY_PATH and an empty path names its open
 * dirfd itself, as FreeBSD's namei takes it; for AT_FDCWD it names ".", which
 * *path becomes.
 */
static bool
names_dirfd(int dirfd, const char **path, int flags)
{
	if ((flags & AT_EMPTY_PATH) == 0 || *path == NULL || (*path)[0] != '\0')
		return (false);
	if (dirfd != AT_FDCWD)
		return (true);
	*path = ".";
	return (false);
}

/* A path call's answer: 0, or its negative errno. */
static int
done(const erx_prog_done_reply_t *answer)
{
	return (answer->which == ERX_PROG_DONE_REPLY_ERROR ? -answer->u.error.errnum : 0);
}

/*
 * A path call's request: its value, which w holds, made once p is taken, and
 * p let go of after the reply.  0, or a negative errno.
 */
static int
path_request(uint16_t which, erx_etf_writer_t *w, const uint8_t *value, erx_prog_reply_t *reply,
    path_arg_t *p)
{
	const int status = request(which, w, value, reply);

	path_put(p);
	return (status);
}

int
erx_prog_file_mkdirat(int dirfd, const char *path, mode_t mode)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t p;
	int status;

	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	mode &= ~(mode_t)erx_prog_self()->umask & 07777;
	if (gated(&p)) {
		erx_file_mkdir_head_t head;

		HEAD_START(head, ERX_FILE_OP_MKDIR);
		PLACE(head.place, &p, false);
		head.mode = (uint32_t)mode;
		if ((status = gate_path(&head, sizeof(head), &p)) != 1) {
			path_put(&p);
			return (status);
		}
	}
	value_start(&w, value, 5, "file", "mkdir");
	put_path(&w, &p);
	erx_etf_put_integer(&w, mode);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_MKDIR, &w, value, &reply, &p)) != 0)
		return (status);
	return (done(&reply.u.file_mkdir));
}

int
erx_prog_file_unlinkat(int dirfd, const char *path, int flags)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t p;
	int status;

	if ((flags & ~AT_REMOVEDIR) != 0)
		return (-EINVAL);
	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	if (gated(&p)) {
		erx_file_unlink_head_t head;

		HEAD_START(head, ERX_FILE_OP_UNLINK);
		PLACE(head.place, &p, false);
		head.directory = (flags & AT_REMOVEDIR) != 0;
		if ((status = gate_path(&head, sizeof(head), &p)) != 1) {
			path_put(&p);
			return (status);
		}
	}
	value_start(&w, value, 5, "file", "unlinkat");
	put_path(&w, &p);
	erx_etf_put_integer(&w, (flags & AT_REMOVEDIR) != 0 ? ERX_P9_AT_REMOVEDIR : 0);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_UNLINKAT, &w, value, &reply, &p)) != 0)
		return (status);
	return (done(&reply.u.file_unlinkat));
}

int
erx_prog_file_renameat(int fromfd, const char *from, int tofd, const char *to, unsigned int flags)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t f, t;
	int status;

	if (flags != 0)
		return (-EINVAL);
	if ((status = path_take(fromfd, from, &f)) != 0)
		return (status);
	if ((status = path_take(tofd, to, &t)) != 0) {
		path_put(&f);
		return (status);
	}
	if (gated(&f) && gated(&t)) {
		erx_file_rename_head_t head;

		HEAD_START(head, ERX_FILE_OP_RENAME);
		PLACE(head.place, &f, false);
		PLACE(head.to, &t, false);
		status = gate_named(&head, sizeof(head), (const char *const[]){ f.path, t.path },
		    (const size_t[]){ f.len, t.len }, 2);
		if (status != 1) {
			path_put(&t);
			path_put(&f);
			return (status);
		}
	}
	value_start(&w, value, 6, "file", "renameat");
	put_path(&w, &f);
	put_path(&w, &t);
	status = path_request(ERX_PROG_REQUEST_FILE_RENAMEAT, &w, value, &reply, &t);
	path_put(&f);
	return (status != 0 ? status : done(&reply.u.file_renameat));
}

int
erx_prog_file_fstatat(int dirfd, const char *path, struct stat *st, int flags)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t p;
	int status;

	if ((flags & ~(AT_SYMLINK_NOFOLLOW | AT_EMPTY_PATH | AT_NO_AUTOMOUNT)) != 0)
		return (-EINVAL);
	if (names_dirfd(dirfd, &path, flags))
		return (erx_prog_fd_fstat(dirfd, st));
	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	/* A path from "/" or the working directory goes through the gate first; one from a directory open, on the channel. */
	if (gated(&p) && (status = gate_stat(&p, flags, st)) != 1) {
		path_put(&p);
		return (status);
	}
	value_start(&w, value, 5, "file", "stat");
	put_path(&w, &p);
	put_link(&w, flags);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_STAT, &w, value, &reply, &p)) != 0)
		return (status);
	return (stat_of(&reply.u.file_stat, st));
}

/* chown's rule: 0 when uid and gid are each -1 or what st shows, else -EPERM. */
static int
owner_unchanged(const struct stat *st, uid_t uid, gid_t gid)
{
	if ((uid == (uid_t)-1 || uid == st->st_uid) && (gid == (gid_t)-1 || gid == st->st_gid))
		return (0);
	return (-EPERM);
}

int
erx_prog_file_fchownat(int dirfd, const char *path, uid_t uid, gid_t gid, int flags)
{
	struct stat st;
	int status;

	if ((flags & ~(AT_SYMLINK_NOFOLLOW | AT_EMPTY_PATH)) != 0)
		return (-EINVAL);
	if ((status = erx_prog_file_fstatat(dirfd, path, &st, flags)) != 0)
		return (status);
	return (owner_unchanged(&st, uid, gid));
}

int
erx_prog_file_fchown(erx_prog_file_t *file, uid_t uid, gid_t gid)
{
	struct stat st;
	int status;

	if ((status = erx_prog_file_getattr(file, &st)) != 0)
		return (status);
	return (owner_unchanged(&st, uid, gid));
}

int
erx_prog_file_faccessat(int dirfd, const char *path, int amode, int flags)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t p;
	int status;

	if ((flags & ~(AT_EACCESS | AT_SYMLINK_NOFOLLOW)) != 0 || (amode & ~(R_OK | W_OK | X_OK)) != 0)
		return (-EINVAL);
	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	if (gated(&p)) {
		erx_file_access_head_t head;

		/* The domain's one user owns every file, so AT_EACCESS asks as the real user does. */
		HEAD_START(head, ERX_FILE_OP_ACCESS);
		PLACE(head.place, &p, (flags & AT_SYMLINK_NOFOLLOW) == 0);
		head.mode = ((amode & R_OK) != 0 ? ERX_FILE_ACCESS_MODE_READ : 0) |
		    ((amode & W_OK) != 0 ? ERX_FILE_ACCESS_MODE_WRITE : 0) | ((amode & X_OK) != 0 ? ERX_FILE_ACCESS_MODE_EXEC : 0);
		if ((status = gate_path(&head, sizeof(head), &p)) != 1) {
			path_put(&p);
			return (status);
		}
	}
	value_start(&w, value, 6, "file", "access");
	put_path(&w, &p);
	erx_etf_put_integer(&w, amode);
	put_link(&w, flags);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_ACCESS, &w, value, &reply, &p)) != 0)
		return (status);
	return (done(&reply.u.file_access));
}

int
erx_prog_file_fchmodat(int dirfd, const char *path, mode_t mode, int flags)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t p;
	int status;

	if ((flags & ~AT_SYMLINK_NOFOLLOW) != 0)
		return (-EINVAL);
	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	if (gated(&p)) {
		erx_file_setattr_head_t head;

		setattr_path(&head, &p, (flags & AT_SYMLINK_NOFOLLOW) == 0, ERX_FILE_SETATTR_SET_MODE);
		head.set.mode = mode & 07777;
		if ((status = gate_path(&head, sizeof(head), &p)) != 1) {
			path_put(&p);
			return (status);
		}
	}
	value_start(&w, value, 6, "file", "chmod");
	put_path(&w, &p);
	erx_etf_put_integer(&w, mode & 07777);
	put_link(&w, flags);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_CHMOD, &w, value, &reply, &p)) != 0)
		return (status);
	return (done(&reply.u.file_chmod));
}

int
erx_prog_file_times_asked(const struct timespec times[2])
{
	int asked = 0;

	if (times == NULL)
		return (2);
	for (int i = 0; i < 2; i++) {
		if (times[i].tv_nsec == UTIME_OMIT)
			continue;
		if (times[i].tv_nsec != UTIME_NOW && (times[i].tv_nsec < 0 || times[i].tv_nsec > 999999999))
			return (-EINVAL);
		asked++;
	}
	return (asked);
}

/* Puts times[i] as a time_set: omit, now, or {set, Seconds, Nsec}; NULL times are both now. */
static void
put_time(erx_etf_writer_t *w, const struct timespec *times, int i)
{
	if (times == NULL || times[i].tv_nsec == UTIME_NOW) {
		erx_etf_put_atom(w, "now", 3);
	} else if (times[i].tv_nsec == UTIME_OMIT) {
		erx_etf_put_atom(w, "omit", 4);
	} else {
		erx_etf_put_tuple(w, 3);
		erx_etf_put_atom(w, "set", 3);
		erx_etf_put_integer(w, (int64_t)times[i].tv_sec);
		erx_etf_put_integer(w, times[i].tv_nsec);
	}
}

int
erx_prog_file_utimensat(int dirfd, const char *path, const struct timespec times[2], int flags)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	struct stat st;
	path_arg_t p;
	int asked, status;

	if ((flags & ~(AT_SYMLINK_NOFOLLOW | AT_EMPTY_PATH)) != 0)
		return (-EINVAL);
	if ((asked = erx_prog_file_times_asked(times)) < 0)
		return (asked);
	if (asked == 0)
		return (erx_prog_file_fstatat(dirfd, path, &st, flags));
	if (names_dirfd(dirfd, &path, flags))
		return (erx_prog_fd_futimens(dirfd, times));
	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	if (gated(&p)) {
		erx_file_setattr_head_t head;

		setattr_path(&head, &p, (flags & AT_SYMLINK_NOFOLLOW) == 0, 0);
		if ((status = times_set(&head, times)) == 0)
			status = gate_path(&head, sizeof(head), &p);
		if (status != 1) {
			path_put(&p);
			return (status);
		}
	}
	value_start(&w, value, 7, "file", "utimens");
	put_path(&w, &p);
	put_time(&w, times, 0);
	put_time(&w, times, 1);
	put_link(&w, flags);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_UTIMENS, &w, value, &reply, &p)) != 0)
		return (status);
	return (done(&reply.u.file_utimens));
}

int
erx_prog_file_truncate(const char *path, off_t length)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	path_arg_t p;
	int status;

	if (length < 0)
		return (-EINVAL);
	if ((status = path_take(AT_FDCWD, path, &p)) != 0)
		return (status);
	{
		erx_file_setattr_head_t head;

		setattr_path(&head, &p, true, ERX_FILE_SETATTR_SET_SIZE);
		head.set.size = (uint64_t)length;
		if ((status = gate_path(&head, sizeof(head), &p)) != 1) {
			path_put(&p);
			return (status);
		}
	}
	value_start(&w, value, 5, "file", "truncate");
	put_path(&w, &p);
	erx_etf_put_integer(&w, (int64_t)length);
	if ((status = path_request(ERX_PROG_REQUEST_FILE_TRUNCATE, &w, value, &reply, &p)) != 0)
		return (status);
	return (done(&reply.u.file_truncate));
}

/* A readlink's destination: the caller's buffer and its size, and the bytes copied or the negative errno. */
typedef struct link_copy {
	char		*buf;
	size_t		 size;
	ssize_t		 result;
} link_copy_t;

/* A readlink's answer, taken while its frame is alive: at most size bytes of the link's text, no NUL. */
static void
link_reply(const erx_prog_reply_t *reply, void *arg)
{
	const erx_prog_readlink_reply_t *answer = &reply->u.file_readlink;
	link_copy_t *c = arg;
	size_t n;

	if (answer->which == ERX_PROG_READLINK_REPLY_ERROR) {
		c->result = -answer->u.error.errnum;
		return;
	}
	n = answer->u.ok.file_path.len < c->size ? answer->u.ok.file_path.len : c->size;
	memcpy(c->buf, answer->u.ok.file_path.bytes, n);
	c->result = (ssize_t)n;
}

/*
 * A readlink of p, from "/" or the working directory, through the gate
 * first: 0 with at most size bytes of the link's text, which the answer
 * leaves in the record's slot, copied into buf and their count in *got; a
 * negative errno the core answered; or 1 when it answered resend.  The
 * count has its own place, since a text of 1 byte is no resend.
 */
static int
gate_readlink(const path_arg_t *p, char *buf, size_t size, ssize_t *got)
{
	erx_file_readlink_reply_t reply = { 0 };
	erx_file_readlink_head_t head;
	uint32_t slot;
	size_t n = 0;
	int status;

	HEAD_START(head, ERX_FILE_OP_READLINK);
	PLACE(head.place, p, false);
	slot = erx_prog_data_take();
	memcpy(erx_prog_data_bytes(slot), p->path, p->len);
	status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	if (status == 0 && reply.status == 0) {
		/* The core's text is ERX_PATH_MAX bytes at most, within the slot. */
		if (reply.target <= ERX_PROG_DATA_SLOT_BYTES) {
			n = reply.target < size ? reply.target : size;
			memcpy(buf, erx_prog_data_bytes(slot), n);
			*got = (ssize_t)n;
		} else {
			status = -EIO;
		}
	}
	erx_prog_data_give(slot);
	if (status != 0)
		return (status);
	if (reply.status == ERX_FILE_STATUS_RESEND)
		return (1);
	return (reply.status != 0 ? gate_errno(reply.status) : 0);
}

/*
 * symlink of a new name path from dirfd holding target: through the gate
 * first.  The handler has no request for it, so a name the core answers
 * resend, and one from a handler's directory open, are ENOSYS, as an *at call the
 * table does not offer answers.
 */
int
erx_prog_file_symlinkat(const char *target, int dirfd, const char *path)
{
	erx_file_symlink_head_t head;
	path_arg_t p;
	size_t len;
	int status;

	if (target == NULL)
		return (-EFAULT);
	if ((len = strnlen(target, (size_t)ERX_P9_SYMLINK_MAX + 1)) > ERX_P9_SYMLINK_MAX)
		return (-ENAMETOOLONG);
	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	status = 1;
	if (gated(&p)) {
		HEAD_START(head, ERX_FILE_OP_SYMLINK);
		PLACE(head.place, &p, false);
		head.target = (uint32_t)len;
		status = gate_named(&head, sizeof(head), (const char *const[]){ p.path, target },
		    (const size_t[]){ p.len, len }, 2);
	}
	path_put(&p);
	return (status == 1 ? -ENOSYS : status);
}

/*
 * link of from, from fromfd, at the new name to, from tofd: through the
 * gate first, from's last link followed only with AT_SYMLINK_FOLLOW.  As
 * symlink, a call the core answers resend, and one from a handler's
 * directory open, are ENOSYS.
 */
int
erx_prog_file_linkat(int fromfd, const char *from, int tofd, const char *to, int flags)
{
	erx_file_link_head_t head;
	path_arg_t f, t;
	int status;

	if ((flags & ~AT_SYMLINK_FOLLOW) != 0)
		return (-EINVAL);
	if ((status = path_take(fromfd, from, &f)) != 0)
		return (status);
	if ((status = path_take(tofd, to, &t)) != 0) {
		path_put(&f);
		return (status);
	}
	status = 1;
	if (gated(&f) && gated(&t)) {
		HEAD_START(head, ERX_FILE_OP_LINK);
		PLACE(head.place, &f, (flags & AT_SYMLINK_FOLLOW) != 0);
		PLACE(head.to, &t, false);
		status = gate_named(&head, sizeof(head), (const char *const[]){ f.path, t.path },
		    (const size_t[]){ f.len, t.len }, 2);
	}
	path_put(&t);
	path_put(&f);
	return (status == 1 ? -ENOSYS : status);
}

ssize_t
erx_prog_file_readlinkat(int dirfd, const char *path, char *buf, size_t size)
{
	uint8_t value[VALUE_MAX];
	link_copy_t copy = { .buf = buf, .size = size };
	erx_etf_writer_t w;
	path_arg_t p;
	size_t len;
	int status;

	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	if (gated(&p) && (status = gate_readlink(&p, buf, size, &copy.result)) != 1) {
		path_put(&p);
		return (status != 0 ? status : copy.result);
	}
	value_start(&w, value, 4, "file", "readlink");
	put_path(&w, &p);
	if (!erx_etf_writer_done(&w, &len))
		copy.result = -EIO;
	else if (erx_prog_channel_request(ERX_PROG_REQUEST_FILE_READLINK, value, len, link_reply, &copy) != ERX_OK)
		copy.result = -EIO;
	path_put(&p);
	return (copy.result);
}

/*
 * A chdir of a path from "/" or the working directory through the image's
 * file gate first (docs/design-file-requests.md, "The working directory has
 * one keeper, the core"): 0 once the core keeps the directory the path
 * reached and the copy is its text, which the answer leaves in the record's
 * slot; a negative errno the core answered; or 1 when it answered
 * resend, and the caller sends the chdir to the handler on the channel.
 * The caller holds chdir_lock.  The core keeps the directory in the step
 * that answers, so a gate call that fails after it, which only a broken
 * session makes, leaves the copy behind the core's place until the next
 * chdir.
 */
static int
gate_chdir(const path_arg_t *p)
{
	erx_file_chdir_reply_t reply = { 0 };
	erx_file_chdir_head_t head;
	uint32_t slot;
	int status;

	/* The core refuses a head whose padding is not zero, so every byte is set first. */
	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_CHDIR;
	head.version = ERX_FILE_RECORD_VERSION;
	PLACE(head.place, p, true);
	slot = erx_prog_data_take();
	memcpy(erx_prog_data_bytes(slot), p->path, p->len);
	status = erx_prog_data_call(slot, &head, sizeof(head), &reply, sizeof(reply));
	if (status == 0 && reply.status == 0) {
		/* The copy holds ERX_PROG_PATH_MAX bytes and its NUL. */
		if (reply.path <= ERX_PROG_PATH_MAX)
			erx_prog_file_cwd_set(erx_prog_data_bytes(slot), reply.path);
		else
			status = -EIO;
	}
	erx_prog_data_give(slot);
	if (status != 0)
		return (status);
	if (reply.status == ERX_FILE_STATUS_RESEND)
		return (1);
	return (reply.status != 0 ? gate_errno(reply.status) : 0);
}

/* A chdir's answer on the channel, taken while its frame is alive: 0 once the place is the copy, or the negative errno. */
static void
cwd_reply(const erx_prog_reply_t *reply, void *arg)
{
	const erx_prog_cwd_reply_t *answer = &reply->u.local_chdir;

	if (answer->which == ERX_PROG_CWD_REPLY_ERROR) {
		*(int *)arg = -answer->u.error.errnum;
		return;
	}
	erx_prog_file_cwd_set((const char *)answer->u.ok.cwd.bytes, answer->u.ok.cwd.len);
	*(int *)arg = 0;
}

/*
 * {local, chdir, Base, Path} on the channel, which the handler resolves and
 * sets in the core before it answers: 0 once the place is the copy, or a
 * negative errno.  The caller holds chdir_lock.
 */
static int
channel_chdir(const path_arg_t *p)
{
	uint8_t value[VALUE_MAX];
	erx_etf_writer_t w;
	size_t len;
	int status;

	value_start(&w, value, 4, "local", "chdir");
	put_path(&w, p);
	if (!erx_etf_writer_done(&w, &len))
		return (-EIO);
	if (erx_prog_channel_request(ERX_PROG_REQUEST_LOCAL_CHDIR, value, len, cwd_reply, &status) != ERX_OK)
		return (-EIO);
	return (status);
}

/*
 * A chdir from dirfd: a path from "/" or the working directory through the
 * gate first, as is one from a core directory open, and on the channel when
 * the core answers resend; one from a handler's directory open on the
 * channel alone.  0, or a negative
 * errno.
 */
static int
chdir_at(int dirfd, const char *path)
{
	path_arg_t p;
	int status;

	if ((status = path_take(dirfd, path, &p)) != 0)
		return (status);
	pthread_mutex_lock(&chdir_lock);
	status = gated(&p) ? gate_chdir(&p) : 1;
	if (status == 1)
		status = channel_chdir(&p);
	pthread_mutex_unlock(&chdir_lock);
	path_put(&p);
	return (status);
}

int
erx_prog_file_chdir(const char *path)
{
	return (chdir_at(AT_FDCWD, path));
}

int
erx_prog_file_fchdir(int fd)
{
	return (fd == AT_FDCWD ? -EBADF : chdir_at(fd, "."));
}

long
erx_prog_file_getcwd(char *buf, size_t size)
{
	size_t len;

	pthread_mutex_lock(&cwd_lock);
	len = strlen(cwd);
	if (len < size)
		memcpy(buf, cwd, len + 1);
	pthread_mutex_unlock(&cwd_lock);
	return (len < size ? (long)len + 1 : -ERANGE);
}

void
erx_prog_file_cwd_set(const char *text, size_t len)
{
	pthread_mutex_lock(&cwd_lock);
	memcpy(cwd, text, len);
	cwd[len] = '\0';
	pthread_mutex_unlock(&cwd_lock);
}

/*
 * A record on an open of the core with no bytes of its own, a close's, an
 * fsync's or a setattr's, through the gate on a data slot of its own: 0, or a negative
 * errno.
 */
static int
gate_call(const void *head, size_t len)
{
	struct { _Alignas(8) int32_t status; uint32_t zero; } reply = { 0 };
	uint32_t slot;
	int status;

	_Static_assert(sizeof(reply) == sizeof(erx_file_fsync_reply_t) && sizeof(reply) == sizeof(erx_file_close_reply_t) &&
	    sizeof(reply) == sizeof(erx_file_setattr_reply_t), "an answer of status alone");
	slot = erx_prog_data_take();
	status = erx_prog_data_call(slot, head, len, &reply, sizeof(reply));
	erx_prog_data_give(slot);
	return (status != 0 ? status : reply.status != 0 ? gate_errno(reply.status) : 0);
}

/* fsync of an open of the core: an fsync record, which /tmp's tree answers at once. */
static int
gate_fsync(uint64_t open)
{
	erx_file_fsync_head_t head;

	/* The core refuses a head whose padding is not zero, so every byte is set first. */
	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_FSYNC;
	head.version = ERX_FILE_RECORD_VERSION;
	head.open = open;
	return (gate_call(&head, sizeof(head)));
}

/* Starts a setattr record of open, its place the open with no path, changing the fields present names. */
static void
setattr_start(erx_file_setattr_head_t *head, uint64_t open, uint32_t present)
{
	/* The core refuses a head whose padding is not zero, so every byte is set first. */
	memset(head, 0, sizeof(*head));
	head->op = ERX_FILE_OP_SETATTR;
	head->version = ERX_FILE_RECORD_VERSION;
	head->place.number = ERX_FILE_PLACE_AT;
	head->place.u.at.f0 = open;	/* the open; f1, the path's bytes, stays 0 */
	head->place.u.at.f2 = ERX_FILE_LINK_FOLLOW;
	head->set.present = present;
}

/* Starts a setattr record of p, a path from "/" or the working directory, its last link followed when follow. */
static void
setattr_path(erx_file_setattr_head_t *head, const path_arg_t *p, bool follow, uint32_t present)
{
	HEAD_START(*head, ERX_FILE_OP_SETATTR);
	PLACE(head->place, p, follow);
	head->set.present = present;
}

static int
gate_setattr(const erx_file_setattr_head_t *head)
{
	return (gate_call(head, sizeof(*head)));
}

/*
 * Sets a setattr record's times: each not UTIME_OMIT as the record sets
 * one, {0, now} for UTIME_NOW and for NULL times, which
 * erx_prog_file_times_asked checked.  0, or -EINVAL for a time before the
 * epoch, as on a handler's open: a file's server keeps unsigned seconds,
 * and so does the record (docs/design-programs.md, "Users and files").
 */
static int
times_set(erx_file_setattr_head_t *head, const struct timespec times[2])
{
	uint64_t sec[2] = { 0, 0 };
	uint32_t nsec[2] = { 0, 0 };

	for (int i = 0; i < 2; i++) {
		if (times != NULL && times[i].tv_nsec == UTIME_OMIT)
			continue;
		head->set.present |= i == 0 ? ERX_FILE_SETATTR_SET_ATIME : ERX_FILE_SETATTR_SET_MTIME;
		if (times == NULL || times[i].tv_nsec == UTIME_NOW) {
			nsec[i] = ERX_FILE_SET_NSEC_NOW;
			continue;
		}
		if (times[i].tv_sec < 0)
			return (-EINVAL);
		sec[i] = (uint64_t)times[i].tv_sec;
		nsec[i] = (uint32_t)times[i].tv_nsec;
	}
	head->set.atime.e0 = sec[0];
	head->set.atime.e1 = nsec[0];
	head->set.mtime.e0 = sec[1];
	head->set.mtime.e1 = nsec[1];
	return (0);
}

/* futimens of an open of the core: its times as times_set sets them. */
static int
gate_futimens(uint64_t open, const struct timespec times[2])
{
	erx_file_setattr_head_t head;
	int status;

	setattr_start(&head, open, 0);
	if ((status = times_set(&head, times)) != 0)
		return (status);
	return (gate_setattr(&head));
}

int
erx_prog_file_fsync(erx_prog_file_t *file)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	if (file->way == ERX_PROG_FILE_CORE)
		return (gate_fsync(file->open));
	value_start(&w, value, 3, "file", "fsync");
	erx_etf_put_integer(&w, file->open);
	if ((status = request(ERX_PROG_REQUEST_FILE_FSYNC, &w, value, &reply)) != 0)
		return (status);
	return (done(&reply.u.file_fsync));
}

int
erx_prog_file_ftruncate(erx_prog_file_t *file, off_t length)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	if (file->access == O_RDONLY)
		return (-EINVAL);
	if (file->way == ERX_PROG_FILE_CORE) {
		erx_file_setattr_head_t head;

		setattr_start(&head, file->open, ERX_FILE_SETATTR_SET_SIZE);
		head.set.size = (uint64_t)length;	/* a negative length is past off_max, which the core refuses with EINVAL */
		return (gate_setattr(&head));
	}
	value_start(&w, value, 4, "file", "ftruncate");
	erx_etf_put_integer(&w, file->open);
	erx_etf_put_integer(&w, (int64_t)length);
	if ((status = request(ERX_PROG_REQUEST_FILE_FTRUNCATE, &w, value, &reply)) != 0)
		return (status);
	return (done(&reply.u.file_ftruncate));
}

int
erx_prog_file_fchmod(erx_prog_file_t *file, mode_t mode)
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	if (file->way == ERX_PROG_FILE_CORE) {
		erx_file_setattr_head_t head;

		setattr_start(&head, file->open, ERX_FILE_SETATTR_SET_MODE);
		head.set.mode = mode & 07777;
		return (gate_setattr(&head));
	}
	value_start(&w, value, 4, "file", "fchmod");
	erx_etf_put_integer(&w, file->open);
	erx_etf_put_integer(&w, mode & 07777);
	if ((status = request(ERX_PROG_REQUEST_FILE_FCHMOD, &w, value, &reply)) != 0)
		return (status);
	return (done(&reply.u.file_fchmod));
}

int
erx_prog_file_futimens(erx_prog_file_t *file, const struct timespec times[2])
{
	uint8_t value[VALUE_MAX];
	erx_prog_reply_t reply;
	erx_etf_writer_t w;
	int status;

	if (file->way == ERX_PROG_FILE_CORE)
		return (gate_futimens(file->open, times));
	value_start(&w, value, 5, "file", "futimens");
	erx_etf_put_integer(&w, file->open);
	put_time(&w, times, 0);
	put_time(&w, times, 1);
	if ((status = request(ERX_PROG_REQUEST_FILE_FUTIMENS, &w, value, &reply)) != 0)
		return (status);
	return (done(&reply.u.file_futimens));
}

/* The close of an open of the core: a close record through the gate, on a data slot of its own. */
static int
gate_close(uint64_t open)
{
	erx_file_close_head_t head;

	memset(&head, 0, sizeof(head));
	head.op = ERX_FILE_OP_CLOSE;
	head.version = ERX_FILE_RECORD_VERSION;
	head.open = open;
	return (gate_call(&head, sizeof(head)));
}

int
erx_prog_file_let_go(erx_prog_file_way_t way, uint64_t open)
{
	return (way == ERX_PROG_FILE_CORE ? gate_close(open) : clunk((uint16_t)open));
}

void
erx_prog_file_release(erx_prog_file_t *file)
{
	if (file->way == ERX_PROG_FILE_CORE)
		(void)gate_close(file->open);
	else
		(void)clunk((uint16_t)file->open);
	erx_prog_pages_give(file, sizeof(*file));
}
