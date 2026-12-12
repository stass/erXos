/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A spawn's request and answer, host driver (test/host/spawn_request_test.rb).
 * argv[1] names one case, which prints "ok CASE" or aborts:
 *
 *   encode	a planned spawn's request, framed as the channel frames it,
 *		passes the protocol's own check, abi/protocols/prog.txt's
 *		generated grammar, and reads back as the plan made it;
 *   bound	argv of ERX_PROG_ARGS_MAX, as two long strings or as the
 *		most one-byte strings, is planned and its request, sized
 *		without a buffer to the length it encodes to, fits a frame and
 *		passes the protocol's check; one string more is E2BIG;
 *   opens	the opens go in the order the addopens apply, each against the
 *		working directory of its moment, and one a later action replaced
 *		is let go of at once;
 *   undo	an open that fails lets go of every open made before it, and
 *		no open after it is made;
 *   answer	{ok, Pid} is the child's pid, and {error, Errno} the errno.
 */

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <erx/abi.h>
#include <erx/etf.h>
#include <erx/lane.h>
#include <erx/profile.h>
#include <erx/prog_profile.h>

#include "liberx/program/file.h"
#include "liberx/program/pipe.h"
#include "liberx/program/spawn_request.h"

static erx_prog_obj_t null_obj = { .kind = ERX_PROG_OBJ_NULL };
static erx_pipe_end_t pipe_end = { .obj = { .kind = ERX_PROG_OBJ_PIPE }, .pipe = 7, .end = 2 };
static erx_prog_file_t file = { .obj = { .kind = ERX_PROG_OBJ_FILE }, .open = 300 };
/* A core open: generation 7, row 5 of the session core's image open table. */
static erx_prog_file_t core_file = { .obj = { .kind = ERX_PROG_OBJ_FILE }, .way = ERX_PROG_FILE_CORE,
    .open = UINT64_C(7) << 32 | 5 };
static erx_prog_slot_t table[ERX_PROG_FDS_MAX];
static erx_spawn_plan_t plan;
static erx_spawn_opens_t opens;
static uint8_t value[ERX_PROG_REQUEST_VALUE_MAX];
static char *const no_strings[] = { NULL };

static void
check(bool held)
{
	if (!held)
		abort();
}

static erx_spawn_action_t *
action(erx_spawn_op_t op, int fd, const char *path, erx_spawn_action_t *next)
{
	erx_spawn_action_t *a = calloc(1, sizeof(*a) + strlen(path) + 1);

	check(a != NULL);
	*a = (erx_spawn_action_t){ .next = next, .op = op, .fd = fd, .src = -1, .oflag = O_RDONLY };
	memcpy(a->path, path, strlen(path) + 1);
	return (a);
}

static erx_spawn_starter_t
starter(void)
{
	erx_prog_sigset_t ignored = { { 0, 0 } };

	/* Two signals whose names sort against their numbers: sigalrm (14) before sigpipe (13). */
	ignored.bits[(ERX_SIGPIPE - 1) / 64] |= UINT64_C(1) << ((ERX_SIGPIPE - 1) % 64);
	ignored.bits[(ERX_SIGALRM - 1) / 64] |= UINT64_C(1) << ((ERX_SIGALRM - 1) % 64);
	return ((erx_spawn_starter_t){ .table = table, .ignored = ignored, .umask = 022, .cwd = "/home" });
}

/* The fake opener: opens number from 40 in order; fail_at fails that open (1-based) with EACCES. */
typedef struct fake {
	unsigned	opened, closed, fail_at;
	char		paths[4][ERX_PROG_PATH_MAX + 1];
	uint16_t	closed_opens[8];
} fake_t;

static int
fake_open(void *arg, const char *path, int oflag, mode_t mode, uint16_t umask, erx_spawn_open_t *open)
{
	fake_t *f = arg;

	(void)oflag;
	(void)mode;
	check(umask == 022);
	if (f->opened + 1 == f->fail_at)
		return (EACCES);
	check(f->opened < 4);
	memcpy(f->paths[f->opened], path, strlen(path) + 1);
	*open = (erx_spawn_open_t){ .way = ERX_PROG_FILE_HANDLER, .number = 40 + f->opened++ };
	return (0);
}

static void
fake_close(void *arg, erx_spawn_open_t open)
{
	fake_t *f = arg;

	check(f->closed < 8);
	check(open.way == ERX_PROG_FILE_HANDLER);
	f->closed_opens[f->closed++] = (uint16_t)open.number;
}

/* {erx_prog, Version, Slot, Value} as the channel frames value, judged by the protocol's check. */
static bool
judged(const uint8_t *v, size_t len, erx_prog_request_t *out, size_t *frame_len, uint8_t *frame)
{
	const erx_profile_frame_t *f = &erx_prog_profile.frames[ERX_PROG_FRAME_REQUEST];
	erx_profile_refusal_t refusal;
	erx_etf_writer_t w;
	size_t envelope;
	uint8_t slot;
	void *scratch;
	bool ok;

	erx_etf_writer_init(&w, frame, ERX_PROG_ENVELOPE_MAX);
	erx_etf_put_tuple(&w, 4);
	erx_etf_put_atom(&w, f->tag, strlen(f->tag));
	erx_etf_put_integer(&w, (int64_t)erx_prog_profile.version);
	erx_etf_put_integer(&w, 3);
	check(erx_etf_writer_done(&w, &envelope));
	memcpy(frame + envelope, v + 1, len - 1);
	*frame_len = envelope + len - 1;
	scratch = malloc(erx_profile_scratch_bytes(&erx_prog_profile, *frame_len));
	check(scratch != NULL);
	ok = erx_profile_check(&erx_prog_profile, ERX_PROG_FRAME_REQUEST, frame, *frame_len, scratch,
	    erx_profile_scratch_bytes(&erx_prog_profile, *frame_len), NULL, &slot, out, &refusal);
	free(scratch);
	return (ok);
}

static bool
text_is(const erx_profile_text_t *t, const char *s)
{
	return (t->len == strlen(s) && memcmp(t->bytes, s, t->len) == 0);
}

static void
case_encode(void)
{
	static uint8_t frame[ERX_PROG_REQUEST_VALUE_MAX + ERX_PROG_ENVELOPE_MAX];
	char *const argv[] = { "prog", "a b", NULL };
	char *const envp[] = { "X=1", NULL };
	erx_spawn_action_t *opens_at_5 = action(ERX_SPAWN_OPEN, 5, "out", NULL);
	erx_spawn_action_t *dup2 = action(ERX_SPAWN_DUP2, 6, "", NULL);
	const erx_spawn_starter_t s = starter();
	erx_spawn_request_t req = { .path = "bin/prog", .argv = argv, .envp = envp, .actions = opens_at_5 };
	erx_prog_spawn_fd_entry_t e;
	erx_prog_request_t got;
	size_t len, frame_len;
	unsigned n = 0;

	dup2->src = 5;
	opens_at_5->next = dup2;
	req.mask.bits[(ERX_SIGUSR1 - 1) / 64] |= UINT64_C(1) << ((ERX_SIGUSR1 - 1) % 64);
	table[0] = (erx_prog_slot_t){ .obj = &null_obj };
	table[1] = (erx_prog_slot_t){ .obj = &pipe_end.obj };
	table[2] = (erx_prog_slot_t){ .obj = &file.obj };
	table[3] = (erx_prog_slot_t){ .obj = &file.obj };
	check(erx_spawn_plan(&req, &s, &plan) == 0);
	opens.at[5] = (erx_spawn_open_t){ .way = ERX_PROG_FILE_HANDLER, .number = 9 };
	opens.made[5] = true;
	check(erx_spawn_request_encode(&plan, &opens, value, &len) == 0);
	check(judged(value, len, &got, &frame_len, frame));
	check(got.which == ERX_PROG_REQUEST_SPAWN && text_is(&got.u.spawn.file_path, "/home/bin/prog"));
	check(text_is(&got.u.spawn.spawn_start.cwd, "/home") && got.u.spawn.spawn_start.umask == 022);
	while (erx_prog_spawn_fds_next(&got.u.spawn.spawn_start.fds, &e)) {
		const erx_prog_spawn_descriptor_t *d = &e.spawn_descriptor;
		static const struct { uint16_t fd, which; } want[] = {
			{ 0, ERX_PROG_SPAWN_DESCRIPTOR_NULL }, { 1, ERX_PROG_SPAWN_DESCRIPTOR_PIPE },
			{ 2, ERX_PROG_SPAWN_DESCRIPTOR_OPEN }, { 3, ERX_PROG_SPAWN_DESCRIPTOR_DUP },
			{ 5, ERX_PROG_SPAWN_DESCRIPTOR_OPEN }, { 6, ERX_PROG_SPAWN_DESCRIPTOR_DUP },
		};

		check(n < sizeof(want) / sizeof(want[0]) && e.fd == want[n].fd && d->which == want[n].which);
		check(d->which != ERX_PROG_SPAWN_DESCRIPTOR_PIPE ||
		    (d->u.pipe.pipe_end.pipe_id == 7 && d->u.pipe.pipe_end.end_id == 2));
		check(d->which != ERX_PROG_SPAWN_DESCRIPTOR_OPEN || d->u.open.open == (e.fd == 2 ? 300 : 9));
		check(d->which != ERX_PROG_SPAWN_DESCRIPTOR_DUP || d->u.dup.spawn_dup_target == (e.fd == 3 ? 2 : 5));
		n++;
	}
	check(n == 6);
	/* Counted with the open at its longest, the request is no shorter. */
	{
		size_t longest;

		check(erx_spawn_request_encode(&plan, NULL, value, &longest) == 0 && longest >= len);
	}
	puts("ok encode");
}

/* Plans argv, sizes its request without a buffer, encodes it and has the protocol judge it. */
static void
bound_fits(char *const *argv)
{
	static uint8_t frame[ERX_PROG_REQUEST_VALUE_MAX + ERX_PROG_ENVELOPE_MAX];
	const erx_spawn_starter_t s = starter();
	const erx_spawn_request_t req = { .path = "/bin/x", .argv = argv, .envp = no_strings };
	erx_prog_request_t got;
	size_t sized, len, frame_len;

	check(erx_spawn_plan(&req, &s, &plan) == 0 && plan.args_bytes == ERX_PROG_ARGS_MAX);
	check(erx_spawn_request_encode(&plan, NULL, NULL, &sized) == 0);
	check(erx_spawn_request_encode(&plan, NULL, value, &len) == 0 && len == sized);
	check(judged(value, len, &got, &frame_len, frame) && frame_len <= ERX_PROG_FRAME_MAX);
}

static void
case_bound(void)
{
	enum { LONG = ERX_PROG_ARGS_MAX / 2 - 1 - sizeof(char *), SHORT = ERX_PROG_ARGS_MAX / ERX_SPAWN_ARG_COST(1) };
	static char long_arg[LONG + 1];
	static char *many[SHORT + 2];
	static char last[sizeof(char *) + 2];
	char *const two[] = { long_arg, long_arg, NULL };
	char *const past[] = { long_arg, long_arg, "", NULL };
	const erx_spawn_starter_t s = starter();
	erx_spawn_request_t req = { .path = "/bin/x", .argv = past, .envp = no_strings };

	memset(long_arg, 'a', LONG);
	bound_fits(two);
	check(erx_spawn_plan(&req, &s, &plan) == E2BIG);
	/* One-byte strings encode to six bytes each beside their count of ten, the most there can be. */
	for (size_t at = 0; at < SHORT; at++)
		many[at] = "a";
	/* The last string takes up what is left, so the count reaches ARG_MAX exactly. */
	memset(last, 'a', 1 + ERX_PROG_ARGS_MAX % ERX_SPAWN_ARG_COST(1));
	many[SHORT - 1] = last;
	bound_fits(many);
	many[SHORT] = "a";
	req.argv = many;
	check(erx_spawn_plan(&req, &s, &plan) == E2BIG);
	puts("ok bound");
}

/* addopen 3 "a", addchdir "sub", addopen 4 "b", addopen 4 "/abs/c": four actions, three opens. */
static erx_spawn_request_t
three_opens(void)
{
	static char *const argv[] = { "x", NULL };
	erx_spawn_action_t *c = action(ERX_SPAWN_OPEN, 4, "/abs/c", NULL);
	erx_spawn_action_t *b = action(ERX_SPAWN_OPEN, 4, "b", c);
	erx_spawn_action_t *chdir = action(ERX_SPAWN_CHDIR, -1, "sub", b);

	return ((erx_spawn_request_t){ .path = "/bin/x", .argv = argv, .envp = no_strings,
	    .actions = action(ERX_SPAWN_OPEN, 3, "a", chdir) });
}

static void
case_opens(void)
{
	const erx_spawn_starter_t s = starter();
	const erx_spawn_request_t req = three_opens();
	fake_t f = { 0 };
	const erx_spawn_opener_t opener = { .open = fake_open, .close = fake_close, .arg = &f };

	check(erx_spawn_plan(&req, &s, &plan) == 0);
	check(erx_spawn_opens_make(&req, &s, &plan, &opener, &opens) == 0);
	check(f.opened == 3 && strcmp(f.paths[0], "/home/a") == 0 && strcmp(f.paths[1], "/home/sub/b") == 0 &&
	    strcmp(f.paths[2], "/abs/c") == 0);
	/* "b" was replaced at 4 before the child starts: let go of at once. */
	check(f.closed == 1 && f.closed_opens[0] == 41);
	check(opens.made[3] && opens.at[3].number == 40 && opens.made[4] && opens.at[4].number == 42);
	erx_spawn_opens_close(&opener, &opens);
	check(f.closed == 3 && !opens.made[3] && !opens.made[4]);
	puts("ok opens");
}

static void
case_undo(void)
{
	const erx_spawn_starter_t s = starter();
	const erx_spawn_request_t req = three_opens();
	fake_t f = { .fail_at = 3 };
	const erx_spawn_opener_t opener = { .open = fake_open, .close = fake_close, .arg = &f };

	check(erx_spawn_plan(&req, &s, &plan) == 0);
	check(erx_spawn_opens_make(&req, &s, &plan, &opener, &opens) == EACCES);
	check(f.opened == 2 && f.closed == 2 && f.closed_opens[0] == 41 && f.closed_opens[1] == 40);
	for (size_t fd = 0; fd < ERX_PROG_FDS_MAX; fd++)
		check(!opens.made[fd]);
	puts("ok undo");
}

static void
case_answer(void)
{
	const erx_prog_spawn_reply_t ok = { .which = ERX_PROG_SPAWN_REPLY_OK, .u.ok.process_id = 42 };
	const erx_prog_spawn_reply_t no = { .which = ERX_PROG_SPAWN_REPLY_ERROR, .u.error.errnum = ENOENT };
	pid_t pid = 0;

	check(erx_spawn_request_answer(&ok, &pid) == 0 && pid == 42);
	pid = 0;
	check(erx_spawn_request_answer(&no, &pid) == ENOENT && pid == 0);
	puts("ok answer");
}

/*
 * A held core open goes as {core, Index, Generation}, its row and its
 * generation, beside an open of the handler's as {open, Open}; the child's
 * start shares it from this image's.
 */
static void
case_core(void)
{
	static uint8_t frame[ERX_PROG_REQUEST_VALUE_MAX + ERX_PROG_ENVELOPE_MAX];
	char *const argv[] = { "prog", NULL };
	const erx_spawn_starter_t s = starter();
	erx_spawn_request_t req = { .path = "bin/prog", .argv = argv, .envp = no_strings };
	erx_prog_spawn_fd_entry_t e;
	erx_prog_request_t got;
	size_t len, frame_len;
	unsigned n = 0;

	memset(table, 0, sizeof(table));
	table[0] = (erx_prog_slot_t){ .obj = &core_file.obj };
	table[1] = (erx_prog_slot_t){ .obj = &file.obj };
	check(erx_spawn_plan(&req, &s, &plan) == 0);
	check(erx_spawn_request_encode(&plan, NULL, value, &len) == 0);
	check(judged(value, len, &got, &frame_len, frame));
	while (erx_prog_spawn_fds_next(&got.u.spawn.spawn_start.fds, &e)) {
		const erx_prog_spawn_descriptor_t *d = &e.spawn_descriptor;

		check(n < 2 && e.fd == n);
		check(n != 0 || (d->which == ERX_PROG_SPAWN_DESCRIPTOR_CORE && d->u.core.core_index == 5 &&
		    d->u.core.core_generation == 7));
		check(n != 1 || (d->which == ERX_PROG_SPAWN_DESCRIPTOR_OPEN && d->u.open.open == 300));
		n++;
	}
	check(n == 2);
	puts("ok core");
}

int
main(int argc, char **argv)
{
	static const struct { const char *name; void (*run)(void); } cases[] = {
		{ "encode", case_encode }, { "bound", case_bound }, { "opens", case_opens },
		{ "undo", case_undo }, { "answer", case_answer }, { "core", case_core },
	};

	if (argc != 2)
		return (2);
	for (size_t at = 0; at < sizeof(cases) / sizeof(cases[0]); at++)
		if (strcmp(argv[1], cases[at].name) == 0) {
			cases[at].run();
			return (0);
		}
	return (2);
}
