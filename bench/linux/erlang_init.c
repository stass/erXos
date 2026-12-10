/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * erlang_init: process 1 of Linux's Erlang guest (docs/design-bench.md, "Linux's Erlang
 * guest"), which sets stock OTP's two nodes beside erXos's xdomain cells. It mounts /proc
 * and /sys, brings the loopback interface up, starts epmd on the loopback and waits until
 * it accepts a connection, then starts the echo node (see below) and the client node, each by
 * executing erlexec with the environment the erl script would give it, since the guest has
 * no shell. It waits for the client under its deadline, ERX_INIT_DEADLINE_S, says how the
 * client ended unless it exited with 0, prints the end line the host waits for and powers
 * the machine off (launch.h). A boot with a data disk (ERX_INIT_DISK, the erl boot's)
 * first loads the kernel modules the disk needs (ERX_INIT_MODULES), in the order the build
 * lists them, mounts devtmpfs at /dev and the disk at /data with F2FS; when any step
 * fails it says so and leaves no /data, so the rows that need one report it absent
 * rather than run on the initramfs. Only a boot that carries the echo node's module (ERX_INIT_ECHO, the
 * xdomain boot's) starts the echo node.
 *
 * Built with ERX_INIT_BOARD, it is process 1 of Linux's Erlang runs on the Raspberry
 * Pi 4 (docs/design-bench.md, "Workloads: real work and the wire"), as init.c is of
 * its C runs: it takes the netboot entry's boot name off its arguments, prints the
 * naming line before the run and its end line after, and restarts the board. The
 * kernel has configured the wired interface by DHCP (ip=dhcp) before init runs, and the
 * erl boot's disk is the card's data partition, whose driver the vendor's kernel
 * builds in with F2FS, so it loads no module.
 *
 * The console carries only the client's lines and init's own: epmd's and the echo node's
 * output go to /dev/null. The client's one argument, the benchmark's guest modules and
 * their arguments as an Erlang term (XdomainBench.guests), is the file ERX_INIT_GUESTS of
 * the initramfs, which the build appends to each run's archive; the kernel's command line
 * carries, after "--", only the number of ERTS schedulers each node runs (+S), since the
 * board's firmware and kernel cut a long line short. Where the build puts the export's
 * ERTS, the term, the bench modules' directory and, for the seeded fault, the echo node's
 * other cookie, come from tools/lib/erx/linux_erlang_guest.rb.
 */

#define _DEFAULT_SOURCE

#include <fcntl.h>
#include <string.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>

#include "launch.h"

#if !defined(ERX_INIT_ROOTDIR) || !defined(ERX_INIT_BINDIR) || !defined(ERX_INIT_BEAMS) || \
    !defined(ERX_INIT_BOOT) || !defined(ERX_INIT_GUESTS) || !defined(ERX_INIT_TERM_MAX)
#error "the build passes the export's directories, its boot's name, the bench modules' directory and the term's file and limit"
#endif

#define CLIENT		"bench_client"
#define EPMD_PORT	4369
#define EPMD_POLL_NS	10000000L
#define EPMD_WAIT_S	10
#define DISK_WAIT_S	10
#define EXEC_FAILED	127
#define CLIENT_EVAL	"erx_bench_hist:main(%s)"
#define SCHEDULERS_MAX	3
/*
 * The nodes listen on the loopback alone, also on the board, whose wired interface has an
 * address, so the cookie guards nothing but the seeded fault.
 */
#define COOKIE		"erx_bench"
#ifdef ERX_INIT_SEED_ECHO_COOKIE
#define ECHO_COOKIE	"erx_bench_seeded"
#else
#define ECHO_COOKIE	COOKIE
#endif

/* What the erl script would set before it executes erlexec, and nothing else. */
static char *environment[] = {
	"ROOTDIR=" ERX_INIT_ROOTDIR, "BINDIR=" ERX_INIT_BINDIR, "EMU=beam", "PROGNAME=erl", NULL
};

#ifdef ERX_INIT_DISK
#ifdef ERX_INIT_MODULES
static const char *const modules[] = { ERX_INIT_MODULES };
#endif

/*
 * Loads the data disk's modules, if any, mounts devtmpfs and waits for the disk, then mounts it at
 * /data; on a failure, says which step failed and leaves no /data. Answers whether /data
 * is mounted.
 */
static bool
mount_data(void)
{
	const struct timespec poll = { .tv_nsec = EPMD_POLL_NS };
	const int64_t deadline = monotonic_s() + DISK_WAIT_S;
	struct stat disk;

#ifdef ERX_INIT_MODULES
	for (size_t i = 0; i < sizeof(modules) / sizeof(modules[0]); i++) {
		const int fd = open(modules[i], O_RDONLY | O_CLOEXEC);

		if (fd < 0 || syscall(SYS_finit_module, fd, "", 0) != 0) {
			printf("erx: init: the module %s did not load: %s\n", modules[i], strerror(errno));
			if (fd >= 0)
				close(fd);
			return (false);
		}
		close(fd);
	}
#endif
	if (mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) != 0) {
		printf("erx: init: /dev did not mount: %s\n", strerror(errno));
		return (false);
	}
	while (stat(ERX_INIT_DISK, &disk) != 0) {
		if (monotonic_s() >= deadline) {
			printf("erx: init: %s did not appear\n", ERX_INIT_DISK);
			return (false);
		}
		nanosleep(&poll, NULL);
	}
	if (mkdir("/data", 0755) != 0 || mount(ERX_INIT_DISK, "/data", "f2fs", 0, NULL) != 0) {
		printf("erx: init: %s did not mount at /data: %s\n", ERX_INIT_DISK, strerror(errno));
		rmdir("/data");
		return (false);
	}
	return (true);
}

/*
 * Ends every process but init and unmounts /data, so nothing writes the disk after its
 * file system is closed and the machine's end leaves the volume whole for erXos, whose
 * data partition it is on the board.
 */
static void
unmount_data(void)
{
	kill(-1, SIGKILL);
	while (waitpid(-1, NULL, 0) > 0 || errno == EINTR)
		continue;
	if (umount("/data") != 0)
		printf("erx: init: /data did not unmount: %s\n", strerror(errno));
}
#endif

/* Answers whether epmd accepts a connection on the loopback. */
static bool
epmd_answers(void)
{
	struct sockaddr_in epmd = { .sin_family = AF_INET, .sin_port = htons(EPMD_PORT),
				    .sin_addr = { .s_addr = htonl(INADDR_LOOPBACK) } };
	bool answered;
	int s;

	if ((s = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0)) < 0)
		return (false);
	answered = connect(s, (const struct sockaddr *)&epmd, sizeof(epmd)) == 0;
	close(s);
	return (answered);
}

/*
 * Starts argv[0] with argv and the erl environment, the signal mask init was given,
 * before, and, when quiet, its output on /dev/null. A program that does not run says so
 * on the console, through a descriptor its exec would have closed. Answers its pid, or -1.
 */
static pid_t
spawn(char *const argv[], bool quiet, const sigset_t *before)
{
	pid_t child;
	int console, null;

	fflush(stdout);
	if ((child = fork()) != 0)
		return (child);
	sigprocmask(SIG_SETMASK, before, NULL);
	if ((console = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 0)) < 0)
		_exit(EXEC_FAILED);
	if (quiet && ((null = open("/dev/null", O_WRONLY | O_CLOEXEC)) < 0 || dup2(null, STDOUT_FILENO) < 0 ||
	    dup2(null, STDERR_FILENO) < 0))
		_exit(EXEC_FAILED);
	execve(argv[0], argv, environment);
	dprintf(console, "erx: init: %s did not run: %s\n", argv[0], strerror(errno));
	_exit(EXEC_FAILED);
}

/* Waits until the epmd started as pid epmd answers, for at most EPMD_WAIT_S and while it runs. */
static bool
epmd_ready(pid_t epmd)
{
	const struct timespec poll = { .tv_nsec = EPMD_POLL_NS };
	const int64_t deadline = monotonic_s() + EPMD_WAIT_S;

	while (!epmd_answers()) {
		int status;

		if (waitpid(epmd, &status, WNOHANG) == epmd) {
			report("epmd", status);
			return (false);
		}
		if (monotonic_s() >= deadline)
			return (false);
		nanosleep(&poll, NULL);
	}
	return (true);
}

/*
 * A node's command line: its schedulers, name on the loopback alone with cookie, the
 * epmd init started, the bench modules on its path, and eval.
 */
#define NODE(name, cookie, eval) {						\
	ERX_INIT_BINDIR "/erlexec", "+S", schedulers, "-noshell", "-boot", ERX_INIT_BOOT,	\
	"-name", name "@127.0.0.1", "-setcookie", cookie, "-start_epmd", "false",	\
	"-kernel", "inet_dist_use_interface", "{127,0,0,1}", "-pa", ERX_INIT_BEAMS,	\
	"-eval", eval, NULL }

/*
 * Starts epmd, the echo node where the boot has one, and the client with guests, the nodes with count schedulers
 * each; answers the client's pid.
 */
static pid_t
start(char *guests, const char *count, const sigset_t *before)
{
	/* The -eval has room for the longest term read_guests takes. */
	static char eval[sizeof(CLIENT_EVAL) + ERX_INIT_TERM_MAX], schedulers[2 * SCHEDULERS_MAX + 2];
	char *const epmd[] = { ERX_INIT_BINDIR "/epmd", "-address", "127.0.0.1", NULL };
#ifdef ERX_INIT_ECHO
	char *const echo[] = NODE("bench_echo", ECHO_COOKIE, "erx_xdomain_bench:serve(erx_xdomain_echo)");
#endif
	char *const client[] = NODE(CLIENT, COOKIE, eval);
	const size_t digits = strspn(count, "0123456789");
	pid_t listener;

	if (digits == 0 || digits > SCHEDULERS_MAX || count[digits] != '\0' || count[0] == '0') {
		printf("erx: init: the scheduler count is not a positive number of at most %d digits\n", SCHEDULERS_MAX);
		return (-1);
	}
	snprintf(schedulers, sizeof(schedulers), "%s:%s", count, count);
	snprintf(eval, sizeof(eval), CLIENT_EVAL, guests);
	if ((listener = spawn(epmd, true, before)) < 0) {
		printf("erx: init: epmd could not be started\n");
		return (-1);
	}
	if (!epmd_ready(listener)) {
		printf("erx: init: epmd did not answer\n");
		return (-1);
	}
#ifdef ERX_INIT_ECHO
	if (spawn(echo, true, before) < 0) {
		printf("erx: init: the echo node could not be started\n");
		return (-1);
	}
#endif
	return (spawn(client, false, before));
}

/*
 * Reads the client's term from ERX_INIT_GUESTS; answers it, or says why not and answers
 * NULL when the file does not open, does not read, is empty or is longer than
 * ERX_INIT_TERM_MAX bytes.
 */
static char *
read_guests(void)
{
	static char term[ERX_INIT_TERM_MAX + 1];
	const int fd = open(ERX_INIT_GUESTS, O_RDONLY | O_CLOEXEC);
	size_t length = 0;
	ssize_t got = 0;
	bool whole;

	if (fd < 0) {
		printf("erx: init: %s did not open: %s\n", ERX_INIT_GUESTS, strerror(errno));
		return (NULL);
	}
	while (length < sizeof(term) && (got = read(fd, term + length, sizeof(term) - length)) > 0)
		length += (size_t)got;
	/* An end of file before the buffer filled leaves room for the term's NUL. */
	whole = got == 0 && length > 0;
	if (got < 0)
		printf("erx: init: %s did not read: %s\n", ERX_INIT_GUESTS, strerror(errno));
	else if (!whole)
		printf("erx: init: %s is empty or longer than %d bytes\n", ERX_INIT_GUESTS, ERX_INIT_TERM_MAX);
	close(fd);
	if (!whole)
		return (NULL);
	term[length] = '\0';
	return (term);
}

/*
 * Starts the nodes and waits for the client under the deadline; reports its end. Answers
 * whether the deadline ended it.
 */
static bool
run(char *guests, const char *count)
{
	const int64_t deadline = monotonic_s() + ERX_INIT_DEADLINE_S;
	sigset_t chld, before;
	pid_t client;
	bool late = false;
#ifdef ERX_INIT_DISK
	bool mounted;
#endif

	if (!catch_children(&chld, &before)) {
		printf("erx: init: SIGCHLD could not be caught\n");
		return (false);
	}
#ifdef ERX_INIT_DISK
	mounted = mount_data();
#endif
	if ((client = start(guests, count, &before)) >= 0) {
		const int status = await(client, CLIENT, &chld, deadline);

		report(CLIENT, status);
		late = timed_out(status);
	}
#ifdef ERX_INIT_DISK
	if (mounted)
		unmount_data();
#endif
	return (late);
}

int
main(int argc, char **argv)
{
	bool late = false;
	char *guests;
#ifdef ERX_INIT_BOARD
	const char *name = boot_name(&argc, argv);

	if (name != NULL)
		printf("erx: bench: boot %s\n", name);
#endif

	if (argc != 2)
		printf("erx: init: expected the scheduler count, got %d arguments\n", argc - 1);
	else if (mount("proc", "/proc", "proc", 0, NULL) != 0 || mount("sysfs", "/sys", "sysfs", 0, NULL) != 0)
		printf("erx: init: /proc or /sys did not mount: %s\n", strerror(errno));
	else if (!loopback_up())
		printf("erx: init: the loopback interface did not come up: %s\n", strerror(errno));
	else if ((guests = read_guests()) != NULL)
		late = run(guests, argv[1]);
	printf("erx: bench: done\n");
#ifdef ERX_INIT_BOARD
	/* The end line's deadline form marks the cells the run did not report timed out. */
	if (name != NULL)
		printf("erx: bench: boot %s %s\n", name, late ? "deadline" : "done");
	restart();
#else
	(void)late;
	power_off();
#endif
	return (1);
}
