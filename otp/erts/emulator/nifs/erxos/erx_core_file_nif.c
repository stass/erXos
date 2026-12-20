/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The NIFs of erx_core_file, prim_file's `core` provider kind (docs/design-tmp.md, "Erlang on
 * /tmp"): the runtime's own Erlang steps the session's file core's /tmp as one image of it,
 * erx_file_thread_erlang's, so programs and Erlang see one tree.  Each NIF decodes its
 * arguments once, here, runs one step of include/erx/file_core.h through
 * erx_file_thread_core_step, and answers {error, Posix} with stock's atom for the step's errno
 * (erl_errno_id), the one failure path of every call.
 *
 * Any process can call a NIF with any term.  A path arrives as its names from /tmp's root,
 * a list of binaries, and each passes erx_release_fs_add_name, the plain-names check the
 * release's NIFs use: at most ERX_NS_NAMES_MAX names of 1 to ERX_NAME_MAX bytes of UTF-8,
 * none "." or "..", no '/' or NUL, joined within ERX_PATH_MAX.  erx_path has resolved every
 * "." and ".." before the names reach here, so a list holding one is refused, einval.
 *
 * An open is the core's number in a resource.  The resource's lock is held across every step
 * on the number and across its close, so no step uses a number after its close, when the
 * core may have given it to another open; the close happens once, at close_nif, at the
 * opener's exit (a monitor, as stock's raw files close) or when the resource is collected.
 * Lock order: a resource's lock, then the core's.  A call on an open after its close
 * answers einval, as stock's NIFs answer for a closed file.
 */

#define STATIC_ERLANG_NIF 1

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include "erl_nif.h"
#include "sys.h"
#include "erl_driver.h"

#include <errno.h>
#include <stdbool.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/file_core.h"
#include "erx/release_fs.h"
#include "erx/resolve.h"
#include "erx/tmp_tree.h"

#include "erx_file_thread.h"

/* An open of the Erlang's image: its number, until closed, under lock. */
typedef struct core_open {
	ErlNifMutex	*lock;
	uint64_t	 number;
	bool		 closed;
	ErlNifMonitor	 opener;
} core_open_t;

/* The step to run under the core's lock, and its arguments and answer. */
typedef enum core_op {
	OP_GETATTR, OP_OPEN, OP_CLOSE, OP_FSTAT, OP_SETATTR, OP_READ, OP_WRITE, OP_READDIR,
	OP_MKDIR, OP_UNLINK, OP_RENAME, OP_READLINK, OP_SET_NAMES, OP_SYMLINK, OP_LINK, OP_STATFS
} core_op_t;

typedef struct core_call {
	core_op_t		 op;
	erx_ns_names_t		 names, to;
	uint64_t		 open;
	int64_t			 offset;
	enum erx_tmp_access	 access;
	unsigned int		 options;
	uint32_t		 mode;
	enum erx_tmp_unlink	 unlink;
	erx_tmp_changes_t	 changes;
	void			*out;
	const void		*data;
	uint64_t		 count;
	erx_file_rights_t	 rights;
	erx_tmp_statfs_t	 statfs;
	erx_file_tmp_answer_t	 answer;
} core_call_t;

/* The rows one readdir_nif lists. */
#define READDIR_ROWS	32u

static ErlNifResourceType *open_type;

/* The one step function: the call's step of the core, as the Erlang's image, held to the entry's rights. */
static erx_file_effects_t
core_step(erx_file_core_t *c, void *arg)
{
	core_call_t *k = arg;
	const uint64_t label = erx_file_thread_erlang();
	const int64_t now = erts_os_system_time();
	const erx_file_entry_t entry = { .rights = k->rights, .dev = 0 };
	erx_file_tmp_answer_t *a = &k->answer;

	switch (k->op) {
	case OP_GETATTR:
		return (erx_file_tmp_getattr(c, label, k->names, now, a));
	case OP_OPEN:
		return (erx_file_tmp_open(c, label, k->names, k->access, k->options, k->mode, entry, now, a));
	case OP_CLOSE:
		return (erx_file_open_close(c, label, k->open, now, a));
	case OP_FSTAT:
		return (erx_file_open_getattr(c, label, k->open, now, a));
	case OP_SETATTR:
		return (erx_file_open_setattr(c, label, k->open, &k->changes, now, a));
	case OP_READ:
		return (erx_file_open_read(c, label, k->open, k->offset, k->out, k->count, now, a));
	case OP_WRITE:
		return (erx_file_open_write(c, label, k->open, k->offset, k->data, k->count, now, a));
	case OP_READDIR:
		return (erx_file_open_readdir(c, label, k->open, k->offset, k->out, k->count, now, a));
	case OP_MKDIR:
		return (erx_file_tmp_mkdir(c, label, k->names, k->mode, k->rights, now, a));
	case OP_UNLINK:
		return (erx_file_tmp_unlink(c, label, k->names, k->unlink, k->rights, now, a));
	case OP_RENAME:
		return (erx_file_tmp_rename(c, label, k->names, k->to, k->rights, now, a));
	case OP_READLINK:
		return (erx_file_tmp_readlink(c, label, k->names, k->out, now, a));
	case OP_SET_NAMES:
		return (erx_file_tmp_setattr(c, label, k->names, &k->changes, k->rights, now, a));
	case OP_SYMLINK:
		return (erx_file_tmp_symlink(c, label, k->names, (erx_tmp_bytes_t){ k->data, k->count }, k->rights, now,
		    a));
	case OP_LINK:
		return (erx_file_tmp_link(c, label, k->names, k->to, k->rights, now, a));
	case OP_STATFS:
		return (erx_file_tmp_statfs(c, label, &k->statfs, now, a));
	}
	__builtin_unreachable();
}

/* Runs the call's step: 0, or the step's errno, ENOMEM when the domain refused the core pages. */
static int
run(core_call_t *k)
{
	/* The session's Erlang opens no release file through the core, so no step of its waits on a check. */
	if (erx_file_thread_core_step(core_step, k) != ERX_OK)
		return (ENOMEM);
	return (k->answer.error);
}

static ERL_NIF_TERM
posix_error(ErlNifEnv *env, int error)
{
	return (enif_make_tuple2(env, enif_make_atom(env, "error"), enif_make_atom(env, erl_errno_id(error))));
}

static ERL_NIF_TERM
ok(ErlNifEnv *env, ERL_NIF_TERM term)
{
	return (enif_make_tuple2(env, enif_make_atom(env, "ok"), term));
}

/*
 * A path's names from /tmp's root, into names' room, which out then points into: false for
 * anything but a proper list of names erx_release_fs_add_name takes.
 */
static bool
get_names(ErlNifEnv *env, ERL_NIF_TERM list, erx_release_fs_names_t *room, erx_ns_names_t *out)
{
	ERL_NIF_TERM name;
	ErlNifBinary bytes;

	room->count = 0;
	room->length = 0;
	while (enif_get_list_cell(env, list, &name, &list))
		if (!enif_inspect_binary(env, name, &bytes) || !erx_release_fs_add_name(room, bytes.data, bytes.size))
			return (false);
	out->text = (const char *)room->bytes;
	out->len = room->length;
	return (enif_is_empty_list(env, list));
}

static ERL_NIF_TERM
kind_atom(ErlNifEnv *env, enum erx_tmp_kind kind)
{
	switch (kind) {
	case ERX_TMP_DIRECTORY:
		return (enif_make_atom(env, "directory"));
	case ERX_TMP_SYMLINK:
		return (enif_make_atom(env, "symlink"));
	case ERX_TMP_FILE:
		break;
	}
	return (enif_make_atom(env, "regular"));
}

/* {Kind, Mode, Links, Size, Atime, Mtime, Ctime, Inode}, the times in nanoseconds. */
static ERL_NIF_TERM
attr_term(ErlNifEnv *env, const erx_tmp_attr_t *attr)
{
	ERL_NIF_TERM fields[] = {
		kind_atom(env, attr->kind), enif_make_uint(env, attr->mode), enif_make_uint(env, attr->nlink),
		enif_make_int64(env, attr->size), enif_make_int64(env, attr->atime),
		enif_make_int64(env, attr->mtime), enif_make_int64(env, attr->ctime),
		enif_make_uint64(env, attr->ino)
	};

	return (enif_make_tuple_from_array(env, fields, sizeof(fields) / sizeof(fields[0])));
}

/*
 * walk_nif(Names): erx_path's walk (erx_path's kind()): the kind of each name passed, up to
 * and including the first that is not a directory, and how the walk ended: each
 * leading run of the names is looked up, one step each, no link followed.
 */
static ERL_NIF_TERM
walk_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	ERL_NIF_TERM kinds[ERX_NS_NAMES_MAX];
	core_call_t k = { .op = OP_GETATTR };
	erx_ns_names_t whole;
	unsigned int passed = 0;
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &whole))
		return (enif_make_tuple2(env, enif_make_list(env, 0), posix_error(env, EINVAL)));
	for (size_t end = 0; end <= whole.len && passed < room.count; end++) {
		if (end < whole.len && whole.text[end] != '/')
			continue;
		k.names = (erx_ns_names_t){ whole.text, end };
		if ((error = run(&k)) != 0)
			return (enif_make_tuple2(env, enif_make_list_from_array(env, kinds, passed), posix_error(env, error)));
		switch (k.answer.attr.kind) {
		case ERX_TMP_DIRECTORY:
			kinds[passed++] = enif_make_atom(env, "directory");
			continue;
		case ERX_TMP_SYMLINK:
			kinds[passed++] = enif_make_atom(env, "link");
			break;
		case ERX_TMP_FILE:
			kinds[passed++] = enif_make_atom(env, "other");
			break;
		}
		break;
	}
	return (enif_make_tuple2(env, enif_make_list_from_array(env, kinds, passed), enif_make_atom(env, "ok")));
}

/* info_nif(Names): the attributes of the node Names lead to, no link followed. */
static ERL_NIF_TERM
info_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_GETATTR };
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names))
		return (posix_error(env, EINVAL));
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (ok(env, attr_term(env, &k.answer.attr)));
}

/* The open's options from Options, a list of create, exclusive, truncate, append and directory. */
static bool
get_options(ErlNifEnv *env, ERL_NIF_TERM list, unsigned int *options)
{
	static const struct { const char *name; unsigned int bit; } known[] = {
		{ "create", ERX_FILE_O_CREAT }, { "exclusive", ERX_TMP_O_EXCL }, { "truncate", ERX_TMP_O_TRUNC },
		{ "append", ERX_TMP_O_APPEND }, { "directory", ERX_TMP_O_DIRECTORY }
	};
	ERL_NIF_TERM option;
	char name[16];
	size_t i;

	*options = 0;
	while (enif_get_list_cell(env, list, &option, &list)) {
		if (enif_get_atom(env, option, name, sizeof(name), ERL_NIF_LATIN1) <= 0)
			return (false);
		for (i = 0; i < sizeof(known) / sizeof(known[0]) && strcmp(name, known[i].name) != 0; i++)
			;
		if (i == sizeof(known) / sizeof(known[0]))
			return (false);
		*options |= known[i].bit;
	}
	return (enif_is_empty_list(env, list));
}

static bool
get_access(ErlNifEnv *env, ERL_NIF_TERM term, enum erx_tmp_access *access)
{
	if (enif_is_identical(term, enif_make_atom(env, "read")))
		*access = ERX_TMP_READ;
	else if (enif_is_identical(term, enif_make_atom(env, "write")))
		*access = ERX_TMP_WRITE;
	else if (enif_is_identical(term, enif_make_atom(env, "read_write")))
		*access = ERX_TMP_READ_WRITE;
	else
		return (false);
	return (true);
}

/* The rights of the entry a path resolved through: ro, rw or rx. */
static bool
get_rights(ErlNifEnv *env, ERL_NIF_TERM term, erx_file_rights_t *rights)
{
	if (enif_is_identical(term, enif_make_atom(env, "ro")))
		*rights = ERX_FILE_RO;
	else if (enif_is_identical(term, enif_make_atom(env, "rw")))
		*rights = ERX_FILE_RW;
	else if (enif_is_identical(term, enif_make_atom(env, "rx")))
		*rights = ERX_FILE_RX;
	else
		return (false);
	return (true);
}

/*
 * Closes the open once, under its lock: 0, or the close's errno; a second close is EINVAL. A
 * close the domain's pages refused ran no step, so the open stays open for the next close
 * (close/1 again, its opener's exit, or its collection) rather than leaving the core's row.
 */
static int
close_once(core_open_t *o)
{
	core_call_t k = { .op = OP_CLOSE };
	int error = EINVAL;

	enif_mutex_lock(o->lock);
	if (!o->closed) {
		k.open = o->number;
		error = run(&k);
		o->closed = error != ENOMEM;
	}
	enif_mutex_unlock(o->lock);
	return (error);
}

/* Collected: no term holds it, so no other call can; the close is the last thing done. */
static void
open_dtor(ErlNifEnv *env, void *obj)
{
	core_open_t *o = obj;

	(void)env;
	if (o->lock == NULL)
		return;
	(void)close_once(o);
	enif_mutex_destroy(o->lock);
}

/* The opener exited: its open closes, as stock's raw file does. */
static void
open_down(ErlNifEnv *env, void *obj, ErlNifPid *pid, ErlNifMonitor *mon)
{
	(void)env;
	(void)pid;
	(void)mon;
	(void)close_once(obj);
}

/*
 * open_nif(Names, Access, Options, Mode, Rights): an open of Names, read, write or read_write,
 * with Options (get_options) and Mode, the permission bits of a file it makes, through an
 * entry of Rights (get_rights), which the open's description keeps as its authority.
 */
static ERL_NIF_TERM
open_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_OPEN };
	core_open_t *o;
	ErlNifPid self;
	ERL_NIF_TERM term;
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names) || !get_access(env, argv[1], &k.access) ||
	    !get_options(env, argv[2], &k.options) || !enif_get_uint(env, argv[3], &k.mode) || k.mode > 07777 ||
	    !get_rights(env, argv[4], &k.rights) || enif_self(env, &self) == NULL)
		return (posix_error(env, EINVAL));
	o = enif_alloc_resource(open_type, sizeof(*o));
	o->closed = true;
	o->lock = enif_mutex_create("erx_core_file_open");
	if (o->lock == NULL) {
		enif_release_resource(o);
		return (posix_error(env, ENOMEM));
	}
	if ((error = run(&k)) != 0) {
		enif_release_resource(o);
		return (posix_error(env, error));
	}
	o->number = k.answer.open;
	o->closed = false;
	if (enif_monitor_process(env, o, &self, &o->opener) != 0)
		(void)close_once(o);
	term = enif_make_resource(env, o);
	enif_release_resource(o);
	return (ok(env, term));
}

/* The resource argv[0] names, or NULL. */
static core_open_t *
get_open(ErlNifEnv *env, ERL_NIF_TERM term)
{
	void *o;

	return (enif_get_resource(env, term, open_type, &o) ? o : NULL);
}

/* Runs k on the open's number under the open's lock: EINVAL once it is closed. */
static int
run_on(core_open_t *o, core_call_t *k)
{
	int error = EINVAL;

	enif_mutex_lock(o->lock);
	if (!o->closed) {
		k->open = o->number;
		error = run(k);
	}
	enif_mutex_unlock(o->lock);
	return (error);
}

/* close_nif(Open): ok, or the close's error; a second close answers einval. */
static ERL_NIF_TERM
close_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	core_open_t *o = get_open(env, argv[0]);
	int error;

	(void)argc;
	if (o == NULL)
		return (posix_error(env, EINVAL));
	if ((error = close_once(o)) != 0)
		return (posix_error(env, error));
	(void)enif_demonitor_process(env, o, &o->opener);
	return (enif_make_atom(env, "ok"));
}

/* fstat_nif(Open): the open's attributes. */
static ERL_NIF_TERM
fstat_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	core_open_t *o = get_open(env, argv[0]);
	core_call_t k = { .op = OP_FSTAT };
	int error;

	(void)argc;
	if (o == NULL)
		return (posix_error(env, EINVAL));
	if ((error = run_on(o, &k)) != 0)
		return (posix_error(env, error));
	return (ok(env, attr_term(env, &k.answer.attr)));
}

/*
 * A time of a setattr: omit, now, or nanoseconds since the epoch, which sets the field's
 * bit, and its _NOW bit as well for now.
 */
static bool
change_time(ErlNifEnv *env, ERL_NIF_TERM term, unsigned int bit, unsigned int now_bit, int64_t *at, unsigned int *set)
{
	ErlNifSInt64 ns;

	if (enif_is_identical(term, enif_make_atom(env, "omit")))
		return (true);
	if (enif_is_identical(term, enif_make_atom(env, "now"))) {
		*set |= bit | now_bit;
		return (true);
	}
	if (!enif_get_int64(env, term, &ns))
		return (false);
	*at = ns;
	*set |= bit;
	return (true);
}

/* A setattr's Change: {size, Bytes}, {mode, Bits} or {times, Atime, Mtime} (change_time). */
static bool
get_change(ErlNifEnv *env, ERL_NIF_TERM term, erx_tmp_changes_t *changes)
{
	const ERL_NIF_TERM *change;
	ErlNifSInt64 size;
	char what[8];
	int arity;

	if (!enif_get_tuple(env, term, &arity, &change) || arity < 2 ||
	    enif_get_atom(env, change[0], what, sizeof(what), ERL_NIF_LATIN1) <= 0)
		return (false);
	if (arity == 2 && strcmp(what, "size") == 0 && enif_get_int64(env, change[1], &size)) {
		changes->set = ERX_TMP_SET_SIZE;
		changes->size = size;
		return (true);
	}
	if (arity == 2 && strcmp(what, "mode") == 0 && enif_get_uint(env, change[1], &changes->mode))
		return ((changes->set = ERX_TMP_SET_MODE, changes->mode <= 07777));
	return (arity == 3 && strcmp(what, "times") == 0 &&
	    change_time(env, change[1], ERX_TMP_SET_ATIME, ERX_TMP_SET_ATIME_NOW, &changes->atime, &changes->set) &&
	    change_time(env, change[2], ERX_TMP_SET_MTIME, ERX_TMP_SET_MTIME_NOW, &changes->mtime, &changes->set));
}

/* setattr_nif(Open, Change): an fchmod, ftruncate or futimens of the open (get_change). */
static ERL_NIF_TERM
setattr_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	core_open_t *o = get_open(env, argv[0]);
	core_call_t k = { .op = OP_SETATTR };
	int error;

	(void)argc;
	if (o == NULL || !get_change(env, argv[1], &k.changes))
		return (posix_error(env, EINVAL));
	if ((error = run_on(o, &k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

/*
 * set_attr_nif(Names, Change, Rights): a chmod, truncate or utimens of the node Names lead
 * to, no link followed, with no open (get_change); EROFS through an entry that is not rw.
 */
static ERL_NIF_TERM
set_attr_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_SET_NAMES };
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names) || !get_change(env, argv[1], &k.changes) ||
	    !get_rights(env, argv[2], &k.rights))
		return (posix_error(env, EINVAL));
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

/* pread_nif(Open, Offset, Size): at most ERX_TMP_READ_MAX bytes from Offset; <<>> at the end. */
static ERL_NIF_TERM
pread_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	core_open_t *o = get_open(env, argv[0]);
	core_call_t k = { .op = OP_READ };
	ErlNifSInt64 offset;
	ErlNifUInt64 size;
	ErlNifBinary data;
	int error;

	(void)argc;
	if (o == NULL || !enif_get_int64(env, argv[1], &offset) || offset < 0 || !enif_get_uint64(env, argv[2], &size))
		return (posix_error(env, EINVAL));
	k.offset = offset;
	k.count = size < ERX_TMP_READ_MAX ? size : ERX_TMP_READ_MAX;
	if (!enif_alloc_binary(k.count, &data))
		return (posix_error(env, ENOMEM));
	k.out = data.data;
	if ((error = run_on(o, &k)) != 0 || !enif_realloc_binary(&data, k.answer.count)) {
		enif_release_binary(&data);
		return (posix_error(env, error != 0 ? error : ENOMEM));
	}
	return (ok(env, enif_make_binary(env, &data)));
}

/*
 * pwrite_nif(Open, Offset, Bytes): at most ERX_TMP_WRITE_MAX bytes of Bytes at Offset, or at the
 * end for an append open; {Count, At}, the bytes written and where they went.
 */
static ERL_NIF_TERM
pwrite_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	core_open_t *o = get_open(env, argv[0]);
	core_call_t k = { .op = OP_WRITE };
	ErlNifSInt64 offset;
	ErlNifBinary data;
	int error;

	(void)argc;
	if (o == NULL || !enif_get_int64(env, argv[1], &offset) || offset < 0 ||
	    !enif_inspect_binary(env, argv[2], &data))
		return (posix_error(env, EINVAL));
	k.offset = offset;
	k.data = data.data;
	k.count = data.size < ERX_TMP_WRITE_MAX ? data.size : ERX_TMP_WRITE_MAX;
	if ((error = run_on(o, &k)) != 0)
		return (posix_error(env, error));
	return (ok(env, enif_make_tuple2(env, enif_make_uint64(env, k.answer.count),
	    enif_make_uint64(env, k.answer.at))));
}

/* statfs_nif(): {ok, #{bsize, blocks, bfree, bavail, files, ffree, namelen}}, /tmp's cap and holdings. */
static ERL_NIF_TERM
statfs_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	static const char *const keys[] = { "bsize", "blocks", "bfree", "bavail", "files", "ffree", "namelen" };
	core_call_t k = { .op = OP_STATFS };
	enum { FIELDS = sizeof(keys) / sizeof(keys[0]) };
	ERL_NIF_TERM names[FIELDS], values[FIELDS], map;
	const uint64_t *const fields[FIELDS] = { &k.statfs.bsize, &k.statfs.blocks, &k.statfs.bfree, &k.statfs.bavail,
	    &k.statfs.files, &k.statfs.ffree, &k.statfs.namelen };
	int error;

	(void)argc;
	(void)argv;
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	for (size_t i = 0; i < FIELDS; i++) {
		names[i] = enif_make_atom(env, keys[i]);
		values[i] = enif_make_uint64(env, *fields[i]);
	}
	if (!enif_make_map_from_arrays(env, names, values, FIELDS, &map))
		return (posix_error(env, ENOMEM));
	return (ok(env, map));
}

/* readdir_nif(Open, Cookie): {ok, [{Name, Kind, Inode, Cookie}]}, the rows after Cookie, [] at the end. */
static ERL_NIF_TERM
readdir_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	core_open_t *o = get_open(env, argv[0]);
	core_call_t k = { .op = OP_READDIR, .count = READDIR_ROWS };
	erx_file_dirent_t rows[READDIR_ROWS];
	ERL_NIF_TERM list, name;
	ErlNifSInt64 cookie;
	int error;

	(void)argc;
	if (o == NULL || !enif_get_int64(env, argv[1], &cookie) || cookie < 0)
		return (posix_error(env, EINVAL));
	k.offset = cookie;
	k.out = rows;
	if ((error = run_on(o, &k)) != 0)
		return (posix_error(env, error));
	list = enif_make_list(env, 0);
	for (uint64_t i = k.answer.count; i > 0; i--) {
		const erx_file_dirent_t *row = &rows[i - 1];

		memcpy(enif_make_new_binary(env, row->len, &name), row->name, row->len);
		list = enif_make_list_cell(env, enif_make_tuple4(env, name, kind_atom(env, row->kind),
		    enif_make_uint64(env, row->ino), enif_make_uint64(env, row->seq)), list);
	}
	return (ok(env, list));
}

/* make_dir_nif(Names, Mode, Rights): ok, or the mkdir's error; EROFS through an entry that is not rw. */
static ERL_NIF_TERM
make_dir_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_MKDIR };
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names) || !enif_get_uint(env, argv[1], &k.mode) || k.mode > 07777 ||
	    !get_rights(env, argv[2], &k.rights))
		return (posix_error(env, EINVAL));
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

/* delete_nif(Names, What, Rights): the file or link (file), or the empty directory (directory), Names leads to. */
static ERL_NIF_TERM
delete_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_UNLINK };
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names) || !get_rights(env, argv[2], &k.rights))
		return (posix_error(env, EINVAL));
	if (enif_is_identical(argv[1], enif_make_atom(env, "file")))
		k.unlink = ERX_TMP_UNLINK_FILE;
	else if (enif_is_identical(argv[1], enif_make_atom(env, "directory")))
		k.unlink = ERX_TMP_UNLINK_DIRECTORY;
	else
		return (posix_error(env, EINVAL));
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

/* rename_nif(From, To, Rights): moves the name From to To, within /tmp. */
static ERL_NIF_TERM
rename_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t from, to;
	core_call_t k = { .op = OP_RENAME };
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &from, &k.names) || !get_names(env, argv[1], &to, &k.to) ||
	    !get_rights(env, argv[2], &k.rights))
		return (posix_error(env, EINVAL));
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

/* read_link_nif(Names): {ok, Text}, the link's text as a binary. */
static ERL_NIF_TERM
read_link_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_READLINK };
	char text[ERX_PATH_MAX];
	ERL_NIF_TERM bytes;
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names))
		return (posix_error(env, EINVAL));
	k.out = text;
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	if (k.answer.count > sizeof(text))
		return (posix_error(env, EIO));
	memcpy(enif_make_new_binary(env, k.answer.count, &bytes), text, k.answer.count);
	return (ok(env, bytes));
}

/* make_symlink_nif(Names, Text, Rights): a symbolic link at Names holding Text, which the tree checks. */
static ERL_NIF_TERM
make_symlink_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t room;
	core_call_t k = { .op = OP_SYMLINK };
	ErlNifBinary text;
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &room, &k.names) || !enif_inspect_binary(env, argv[1], &text) ||
	    !get_rights(env, argv[2], &k.rights))
		return (posix_error(env, EINVAL));
	k.data = text.data;
	k.count = text.size;
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

/* make_link_nif(Existing, New, Rights): the node Existing leads to, no link followed, named again at New. */
static ERL_NIF_TERM
make_link_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	erx_release_fs_names_t from, to;
	core_call_t k = { .op = OP_LINK };
	int error;

	(void)argc;
	if (!get_names(env, argv[0], &from, &k.names) || !get_names(env, argv[1], &to, &k.to) ||
	    !get_rights(env, argv[2], &k.rights))
		return (posix_error(env, EINVAL));
	if ((error = run(&k)) != 0)
		return (posix_error(env, error));
	return (enif_make_atom(env, "ok"));
}

static int
load(ErlNifEnv *env, void **priv, ERL_NIF_TERM info)
{
	ErlNifResourceTypeInit init = { .dtor = open_dtor, .down = open_down, .members = 3 };

	(void)priv;
	(void)info;
	open_type = enif_init_resource_type(env, "erx_core_file_open", &init, ERL_NIF_RT_CREATE, NULL);
	return (open_type == NULL ? -1 : 0);
}

/* Every call may wait on the core's lock and on the domain's pages: dirty, as the release's walk is. */
#define IO	ERL_NIF_DIRTY_JOB_IO_BOUND

static ErlNifFunc nif_funcs[] = {
	{ "walk_nif", 1, walk_nif, IO },
	{ "info_nif", 1, info_nif, IO },
	{ "open_nif", 5, open_nif, IO },
	{ "close_nif", 1, close_nif, IO },
	{ "fstat_nif", 1, fstat_nif, IO },
	{ "setattr_nif", 2, setattr_nif, IO },
	{ "pread_nif", 3, pread_nif, IO },
	{ "pwrite_nif", 3, pwrite_nif, IO },
	{ "readdir_nif", 2, readdir_nif, IO },
	{ "make_dir_nif", 3, make_dir_nif, IO },
	{ "delete_nif", 3, delete_nif, IO },
	{ "rename_nif", 3, rename_nif, IO },
	{ "read_link_nif", 1, read_link_nif, IO },
	{ "set_attr_nif", 3, set_attr_nif, IO },
	{ "make_symlink_nif", 3, make_symlink_nif, IO },
	{ "make_link_nif", 3, make_link_nif, IO },
	{ "statfs_nif", 0, statfs_nif, IO },
};

ERL_NIF_INIT(erx_core_file, nif_funcs, load, NULL, NULL, NULL)
