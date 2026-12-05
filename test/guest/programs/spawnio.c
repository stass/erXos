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
 *   SIGKILL ends it, and waitpid returns it signaled SIGKILL.
 *
 * Every pipe is close-on-exec, so a child holds only the ends its file
 * actions dup2 onto its descriptors, and a reader sees its end of file.
 *
 * The parent exits 0 when every check holds, and otherwise the number of
 * the first check that failed, so the case's answer names it.
 */

#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define	ECHO_STATUS	7
#define	LINE		"hi\n"
#define	LINE_LEN	(sizeof(LINE) - 1)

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

static int exited_echo(int s) { return (WIFEXITED(s) && WEXITSTATUS(s) == ECHO_STATUS); }
static int exited_zero(int s) { return (WIFEXITED(s) && WEXITSTATUS(s) == 0); }
static int killed(int s) { return (WIFSIGNALED(s) && WTERMSIG(s) == SIGKILL); }

static int
parent(void)
{
	int p[2], q[2];
	pid_t a, b;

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
	return (0);
}

int
main(int argc, char **argv)
{
	char buf[64];
	ssize_t n;

	if (argc != 2)
		return (100);
	if (strcmp(argv[1], "echo") == 0)
		return (write(1, LINE, LINE_LEN) == (ssize_t)LINE_LEN ? ECHO_STATUS : 101);
	if (strcmp(argv[1], "cat") == 0) {
		while ((n = read(0, buf, sizeof(buf))) > 0)
			if (write(1, buf, (size_t)n) != n)
				return (102);
		return (n == 0 ? 0 : 103);
	}
	if (strcmp(argv[1], "hold") == 0) {
		while (read(0, buf, sizeof(buf)) > 0)
			;
		return (0);
	}
	self = argv[1];
	return (parent());
}
