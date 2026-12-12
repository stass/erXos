/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's spawn program (tools/lib/erx/programs.rb): a program
 * that starts programs (docs/design-programs.md, "Starting a program"). Run
 * as "spawnio /bin/spawnio", it starts itself by that absolute path in its
 * other modes and checks what they do:
 *
 * - echo, with its output dup2'd onto a pipe by a file action: the parent
 *   reads "hi\n" from the pipe and waitpid returns exit status 7;
 * - a two-program pipeline, echo into cat, whose output the parent reads,
 *   and waits for both: 7 for echo, 0 for cat;
 * - hold, which blocks reading a pipe the parent keeps open: kill with
 *   SIGKILL ends it, and waitpid returns it signaled SIGKILL;
 * - echo again, by posix_spawnp of the bare name, which PATH, unset, finds
 *   in /bin, with its output on a file a file action opens with O_CREAT |
 *   O_TRUNC over stale contents, and a descriptor the parent holds open
 *   without close-on-exec closed by another;
 * - /bin/ls, an Erlang command, which a program cannot start: ENOEXEC;
 * - the output file, which has no execute bit and lies on no entry that
 *   allows execution: EACCES;
 * - big, with one argument of BIG bytes, a request larger than the
 *   channel's ring, which liberx streams: the child finds the argument
 *   whole and exits 0;
 * - busy, which makes BUSY requests of its handler, a stat each, and writes
 *   one byte to its output, a pipe, after each: by the time the parent first
 *   finds the pipe empty after posix_spawn returns, it has read fewer than
 *   half of them, so the spawn's reply does not wait for the child's work,
 *   even on one CPU, where the child runs first;
 * - echo once more, its output dup2'd from the parent's own open of SHARED, an
 *   absolute /tmp path and so a core open, which the child inherits as a share
 *   of the same open: the parent writes HEAD before the start and TAIL after
 *   the child's end, and the child's line lands between them, since the two
 *   programs move one offset.
 *
 * Every pipe is close-on-exec, so a child holds only the ends its file
 * actions dup2 onto its descriptors, and a reader sees its end of file.
 * echo also checks that descriptor HELD is closed, so no child holds the
 * descriptor the parent keeps for the close action.
 *
 * The parent exits 0 when every check holds, and otherwise the number of
 * the first check that failed, so the case's answer names it.
 */

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define	ECHO_STATUS	7
/* The descriptor the parent holds open without close-on-exec and closes in a child. */
#define	HELD		9
#define	OUT		"/tmp/spawnio.out"
#define	SHARED		"/tmp/spawnio.shared"
#define	HEAD		"head\n"
#define	TAIL		"tail\n"
#define	STALE		"stale contents, longer than the line\n"
#define	LINE		"hi\n"
#define	LINE_LEN	(sizeof(LINE) - 1)
/* big's argument: 100 KiB, past the 16 KiB lane and within ARG_MAX. */
#define	BIG		(100 * 1024)
/*
 * busy's requests, a stat each, about 40 us on one HVF CPU. Its bytes fit
 * its end's lane, which holds 512 one-byte writes (a 16 KiB lane of 32-byte
 * records), so busy never blocks on the pipe and the parent runs early only
 * when the spawn's reply reached it.
 */
#define	BUSY		400

extern char **environ;

int	main(int, char **);

static const char *self;

/* Starts self in mode with stdin from in and stdout to out, -1 for none. */
static pid_t
start(const char *mode, int in, int out)
{
	posix_spawn_file_actions_t fa;
	char *argv[] = { "spawnio", (char *)mode, NULL };
	pid_t pid;
	int error;

	if (posix_spawn_file_actions_init(&fa) != 0)
		return (-1);
	error = 0;
	if (in >= 0)
		error = posix_spawn_file_actions_adddup2(&fa, in, 0);
	if (error == 0 && out >= 0)
		error = posix_spawn_file_actions_adddup2(&fa, out, 1);
	if (error == 0)
		error = posix_spawn(&pid, self, &fa, NULL, argv, environ);
	posix_spawn_file_actions_destroy(&fa);
	return (error == 0 ? pid : -1);
}

/* Whether fd reads exactly LINE before its end. */
static int
reads_line(int fd)
{
	char buf[16];
	size_t got;
	ssize_t n;

	got = 0;
	while ((n = read(fd, buf + got, sizeof(buf) - got)) > 0)
		got += (size_t)n;
	return (n == 0 && got == LINE_LEN && memcmp(buf, LINE, LINE_LEN) == 0);
}

/* Whether pid ends with the wait status ok says is right. */
static int
waited(pid_t pid, int (*ok)(int))
{
	int status;

	return (waitpid(pid, &status, 0) == pid && ok(status));
}

/* posix_spawn's answer for path, which must refuse it. */
static int
refused(const char *path)
{
	char *argv[] = { "spawnio", "echo", NULL };
	pid_t pid;

	return (posix_spawn(&pid, path, NULL, NULL, argv, environ));
}

static int exited_echo(int s) { return (WIFEXITED(s) && WEXITSTATUS(s) == ECHO_STATUS); }

/*
 * Starts echo by posix_spawnp, its stdout OUT opened by a file action that
 * truncates what was there, and HELD, open in the parent, closed by another:
 * 0 when it exits ECHO_STATUS, else what failed, so the parent's status names
 * it: 11 for the parent's own setup, 20 + the error of a file action or the
 * spawn, 120 + the child's exit status, 250 for a child that did not exit.
 */
static int
spawnp_into_file(void)
{
	posix_spawn_file_actions_t fa;
	char *argv[] = { "spawnio", "echo", NULL };
	pid_t pid;
	int error, fd, status;

	if ((fd = open(OUT, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644)) < 0)
		return (11);
	error = write(fd, STALE, sizeof(STALE) - 1) != (ssize_t)(sizeof(STALE) - 1);
	if (dup2(fd, HELD) != HELD)
		error = 1;
	close(fd);
	if (error || posix_spawn_file_actions_init(&fa) != 0)
		return (11);
	error = posix_spawn_file_actions_addopen(&fa, 1, OUT, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (error == 0)
		error = posix_spawn_file_actions_addclose(&fa, HELD);
	if (error == 0)
		error = posix_spawnp(&pid, "spawnio", &fa, NULL, argv, environ);
	posix_spawn_file_actions_destroy(&fa);
	close(HELD);
	if (error != 0)
		return (20 + error);
	if (waitpid(pid, &status, 0) != pid)
		return (11);
	if (!WIFEXITED(status))
		return (250);
	return (WEXITSTATUS(status) == ECHO_STATUS ? 0 : 120 + WEXITSTATUS(status));
}
static int exited_zero(int s) { return (WIFEXITED(s) && WEXITSTATUS(s) == 0); }

/* Starts self in mode big with an argument of BIG bytes: whether it exits 0. */
static int
spawn_big(void)
{
	static char arg[BIG + 1];
	char *argv[] = { "spawnio", "big", arg, NULL };
	pid_t pid;

	memset(arg, 'x', BIG);
	return (posix_spawn(&pid, self, NULL, NULL, argv, environ) == 0 && waited(pid, exited_zero));
}

/* Whether arg is big's: BIG bytes, each 'x'. */
static int
is_big(const char *arg)
{
	size_t n;

	for (n = 0; arg[n] == 'x'; n++)
		;
	return (n == BIG && arg[n] == '\0');
}

/*
 * Reads fd until a read fails or finds its end, adding what it read to
 * *count: the read's answer, 0 at the end, -1 with errno set otherwise.
 */
static ssize_t
drained(int fd, size_t *count)
{
	char buf[256];
	ssize_t n;

	while ((n = read(fd, buf, sizeof(buf))) > 0)
		*count += (size_t)n;
	return (n);
}

/*
 * Starts self in mode busy with its output on a pipe whose read end alone
 * is non-blocking, and reads it as soon as posix_spawn returns: 0 when that
 * read takes fewer than half of busy's bytes before it finds the pipe empty,
 * or at its end when busy finished first, and busy then writes the rest and
 * exits 0; 12 when the set-up fails, 13
 * when the spawn's reply came after half of busy's work, 14 when busy's
 * bytes or its exit are wrong.
 */
static int
spawn_busy(void)
{
	size_t early, total;
	ssize_t n;
	pid_t pid;
	int p[2];

	if (pipe2(p, O_CLOEXEC) != 0 || fcntl(p[0], F_SETFL, O_NONBLOCK) != 0 ||
	    (pid = start("busy", -1, p[1])) < 0)
		return (12);
	close(p[1]);
	/* The pipe found empty, or at its end when busy finished first. */
	early = 0;
	if ((n = drained(p[0], &early)) == -1 && errno != EAGAIN)
		return (12);
	if (early >= BUSY / 2)
		return (13);
	total = early;
	if (n == -1) {
		if (fcntl(p[0], F_SETFL, 0) != 0)
			return (12);
		n = drained(p[0], &total);
	}
	if (n != 0 || total != BUSY || !waited(pid, exited_zero))
		return (14);
	close(p[0]);
	return (0);
}

/*
 * Starts echo with its output on the parent's open of SHARED, after HEAD:
 * 0 when the child's end leaves the open's offset past HEAD and LINE, and
 * the file reads HEAD, LINE and TAIL once the parent writes TAIL there; 15
 * when the open or HEAD fails, 17 when the start does, 18 and 19 when the
 * wait does or the child did not exit, 120 + a status other than echo's,
 * 16 when the offset or the bytes are wrong.
 */
static int
spawn_shared(void)
{
	static const char want[] = HEAD LINE TAIL;
	char buf[sizeof(want)];
	pid_t pid;
	int fd, ok, status;

	if ((fd = open(SHARED, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0644)) < 0 ||
	    write(fd, HEAD, sizeof(HEAD) - 1) != (ssize_t)(sizeof(HEAD) - 1))
		return (15);
	if ((pid = start("echo", -1, fd)) < 0)
		return (17);
	if (waitpid(pid, &status, 0) != pid)
		return (18);
	if (!exited_echo(status))
		return (WIFEXITED(status) ? 120 + WEXITSTATUS(status) : 19);
	ok = lseek(fd, 0, SEEK_CUR) == (off_t)(sizeof(HEAD) - 1 + LINE_LEN) &&
	    write(fd, TAIL, sizeof(TAIL) - 1) == (ssize_t)(sizeof(TAIL) - 1) &&
	    pread(fd, buf, sizeof(buf), 0) == (ssize_t)(sizeof(want) - 1) &&
	    memcmp(buf, want, sizeof(want) - 1) == 0;
	close(fd);
	return (ok ? 0 : 16);
}

/* busy's work: BUSY stats of /bin, each followed by one byte on stdout. */
static int
busy(void)
{
	struct stat st;
	int i;

	for (i = 0; i < BUSY; i++)
		if (stat("/bin", &st) != 0 || write(1, "b", 1) != 1)
			return (106);
	return (0);
}

static int killed(int s) { return (WIFSIGNALED(s) && WTERMSIG(s) == SIGKILL); }

static int
parent(void)
{
	int p[2], q[2];
	pid_t a, b;
	int failed;

	/* 1-2: one child, its output on a pipe through a file action. */
	if (pipe2(p, O_CLOEXEC) != 0 || (a = start("echo", -1, p[1])) < 0)
		return (1);
	close(p[1]);
	if (!reads_line(p[0]) || !waited(a, exited_echo))
		return (2);
	close(p[0]);

	/* 3-4: a pipeline, echo into cat. */
	if (pipe2(p, O_CLOEXEC) != 0 || pipe2(q, O_CLOEXEC) != 0 || (a = start("echo", -1, q[1])) < 0 ||
	    (b = start("cat", q[0], p[1])) < 0)
		return (3);
	close(q[0]);
	close(q[1]);
	close(p[1]);
	if (!reads_line(p[0]) || !waited(a, exited_echo) || !waited(b, exited_zero))
		return (4);
	close(p[0]);

	/* 5-6: kill of a child that blocks. */
	if (pipe2(p, O_CLOEXEC) != 0 || (a = start("hold", p[0], -1)) < 0)
		return (5);
	if (kill(a, SIGKILL) != 0 || !waited(a, killed))
		return (6);
	close(p[0]);
	close(p[1]);

	/* 7-8: posix_spawnp of a /bin name; addopen with O_CREAT | O_TRUNC; addclose. */
	if ((failed = spawnp_into_file()) != 0)
		return (failed);
	if ((a = open(OUT, O_RDONLY | O_CLOEXEC)) < 0 || !reads_line(a))
		return (8);
	close(a);

	/* 9: an Erlang command is no program's to start. */
	if (refused("/bin/ls") != ENOEXEC)
		return (9);

	/* 10: a file that may not run. */
	if (refused(OUT) != EACCES)
		return (10);

	/* 11: a request past the ring, streamed. */
	if (!spawn_big())
		return (11);

	/* 12-14: the spawn's reply comes before the child's work. */
	if ((failed = spawn_busy()) != 0)
		return (failed);

	/* 15-19 and 120 + echo's status: a child writes through an inherited core open at the offset it shares. */
	return (spawn_shared());
}

int
main(int argc, char **argv)
{
	char buf[64];
	ssize_t n;

	if (argc == 3 && strcmp(argv[1], "big") == 0)
		return (is_big(argv[2]) ? 0 : 105);
	if (argc != 2)
		return (100);
	if (strcmp(argv[1], "echo") == 0) {
		if (fcntl(HELD, F_GETFD) != -1 || errno != EBADF)
			return (104);
		return (write(1, LINE, LINE_LEN) == (ssize_t)LINE_LEN ? ECHO_STATUS : 101);
	}
	if (strcmp(argv[1], "cat") == 0) {
		while ((n = read(0, buf, sizeof(buf))) > 0)
			if (write(1, buf, (size_t)n) != n)
				return (102);
		return (n == 0 ? 0 : 103);
	}
	if (strcmp(argv[1], "busy") == 0)
		return (busy());
	if (strcmp(argv[1], "hold") == 0) {
		while (read(0, buf, sizeof(buf)) > 0)
			;
		return (0);
	}
	self = argv[1];
	return (parent());
}
