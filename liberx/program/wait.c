/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The effects around the child table (wait.h): its lock, the waits that
 * sleep on it, and the {waited} sends.  The executor adds started
 * children as it reads their spawn's reply (channel.h), and workers take
 * ended ones; only the executor records ends and touches reaping
 * entries, so the entry of the reap in flight stays where it was until
 * its reply.
 */

#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>

#include "erx/abi.h"
#include "erx/etf.h"
#include "liberx/backend/api.h"
#include "liberx/program/channel.h"
#include "liberx/program/child.h"
#include "liberx/program/program.h"
#include "liberx/program/signal.h"
#include "liberx/program/wait.h"
#include "liberx/program/wake.h"

/* {waited, Pid, N} with its version byte: at most 21 bytes. */
#define WAITED_VALUE_MAX	32

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
/* Under lock. */
static erx_prog_children_t children;
static erx_prog_waitq_t waiters;
/* The executor's: the entry whose reap awaits its reply, or ERX_PROG_CHILDREN_MAX. */
static size_t reap_sent = ERX_PROG_CHILDREN_MAX;

bool
erx_prog_child_started(uint32_t pid)
{
	bool added;

	(void)pthread_mutex_lock(&lock);
	added = erx_prog_children_start(&children, pid);
	(void)pthread_mutex_unlock(&lock);
	return (added);
}

/* POSIX's automatic reaping: SIGCHLD ignored, or its action with SA_NOCLDWAIT. */
static bool
reaps_itself(void)
{
	struct sigaction now;

	(void)erx_prog_sigaction(ERX_SIGCHLD, NULL, &now);
	return (now.sa_handler == SIG_IGN || (now.sa_flags & SA_NOCLDWAIT) != 0);
}

bool
erx_prog_child_report(const erx_prog_report_t *report)
{
	const erx_prog_child_status_t *const how = &report->u.exit.child_status;
	const int status = how->which == ERX_PROG_CHILD_STATUS_EXITED ?
	    erx_prog_child_exited(how->u.exited.exit_code) : erx_prog_child_signaled(how->u.signaled.signal);
	const bool reap = reaps_itself();
	bool recorded;

	(void)pthread_mutex_lock(&lock);
	recorded = erx_prog_children_end(&children, report->u.exit.process_id, report->u.exit.state_count,
	    status, reap);
	erx_prog_waitq_wake(&waiters);
	(void)pthread_mutex_unlock(&lock);
	return (recorded);
}

/* {waited, Pid, N} into value: its length. */
static size_t
waited_value(uint32_t pid, uint32_t count, uint8_t value[WAITED_VALUE_MAX])
{
	erx_etf_writer_t writer;
	size_t len;

	erx_etf_writer_init(&writer, value, WAITED_VALUE_MAX);
	erx_etf_put_tuple(&writer, 3);
	erx_etf_put_atom(&writer, "waited", strlen("waited"));
	erx_etf_put_integer(&writer, pid);
	erx_etf_put_integer(&writer, count);
	if (!erx_etf_writer_done(&writer, &len))
		len = 0;	/* not reached: WAITED_VALUE_MAX holds it */
	return (len);
}

void
erx_prog_child_reap_flush(void)
{
	uint8_t value[WAITED_VALUE_MAX];
	erx_prog_child_t next;
	size_t at;

	if (reap_sent != ERX_PROG_CHILDREN_MAX) {
		if (!erx_prog_channel_executor_answered())
			return;
		(void)pthread_mutex_lock(&lock);
		erx_prog_children_drop(&children, reap_sent);
		(void)pthread_mutex_unlock(&lock);
		reap_sent = ERX_PROG_CHILDREN_MAX;
	}
	(void)pthread_mutex_lock(&lock);
	at = erx_prog_children_reaping(&children, 0);
	if (at < ERX_PROG_CHILDREN_MAX)
		next = children.at[at];
	(void)pthread_mutex_unlock(&lock);
	if (at == ERX_PROG_CHILDREN_MAX)
		return;
	/* A lane without room keeps the reap owed; the room's ring brings the next try. */
	if (erx_prog_channel_executor_request(ERX_PROG_REQUEST_WAITED, value,
	    waited_value(next.pid, next.count, value)) == ERX_OK)
		reap_sent = at;
}

/* The worker's {waited}: the handler answers ok whatever it marks. */
static void
reply_ignore(const erx_prog_reply_t *reply, void *arg)
{
	(void)reply;
	(void)arg;
}

/*
 * The one wait both calls make: for a child pid asks for (0: any), until
 * one ended when exited, or at once under nohang. 0 with *got the child
 * whose end it took, left in the table when keep, or with got->pid 0
 * under nohang; or -ECHILD.
 */
static int
wait_child(uint32_t pid, bool exited, bool nohang, bool keep, erx_prog_child_t *got)
{
	erx_prog_wait_verdict_t verdict;
	size_t at;

	got->pid = 0;
	(void)pthread_mutex_lock(&lock);
	while ((verdict = erx_prog_children_wait(&children, pid, exited, &at)) == ERX_PROG_WAIT_SLEEP &&
	    !nohang) {
		const uint32_t seen = erx_prog_wake_seen();
		erx_prog_waiter_t me;

		erx_prog_waitq_join(&waiters, &me);
		(void)pthread_mutex_unlock(&lock);
		erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
		(void)pthread_mutex_lock(&lock);
		erx_prog_waitq_leave(&waiters, &me);
	}
	if (verdict == ERX_PROG_WAIT_TAKE) {
		*got = children.at[at];
		if (!keep)
			erx_prog_children_drop(&children, at);
	}
	(void)pthread_mutex_unlock(&lock);
	if (verdict == ERX_PROG_WAIT_NONE)
		return (-ECHILD);
	if (verdict == ERX_PROG_WAIT_TAKE && !keep) {
		uint8_t value[WAITED_VALUE_MAX];

		/* A channel that cannot carry it is a program that is ending: the end is the wait's. */
		(void)erx_prog_channel_request(ERX_PROG_REQUEST_WAITED, value,
		    waited_value(got->pid, got->count, value), reply_ignore, NULL);
	}
	return (0);
}

/* The process group gid names: every child for the program's own, none for another. */
static bool
own_group(uint32_t gid)
{
	return (gid == erx_prog_self()->pgid);
}

long
erx_prog_wait4(pid_t pid, int *status, int options, struct rusage *usage)
{
	erx_prog_child_t got;
	int error;

	if ((options & ~(WNOHANG | WUNTRACED | WCONTINUED)) != 0)
		return (-EINVAL);
	/* POSIX_SPAWN_SETPGROUP is refused, so every child is in the program's own group. */
	if (pid < -1 && !own_group((uint32_t)-(int64_t)pid))
		return (-ECHILD);
	error = wait_child(pid > 0 ? (uint32_t)pid : 0, true, (options & WNOHANG) != 0, false, &got);
	if (error != 0)
		return (error);
	if (got.pid != 0 && status != NULL)
		*status = got.status;
	/* The handler reports no resource usage, so none is given. */
	if (usage != NULL)
		memset(usage, 0, sizeof(*usage));
	return (got.pid);
}

long
erx_prog_waitid(int idtype, id_t id, siginfo_t *info, int options)
{
	erx_prog_child_t got;
	uint32_t pid;
	int error;

	if ((options & ~(WNOHANG | WNOWAIT | WEXITED | WSTOPPED | WCONTINUED)) != 0 ||
	    (options & (WEXITED | WSTOPPED | WCONTINUED)) == 0 || info == NULL)
		return (-EINVAL);
	switch (idtype) {
	case P_ALL:
		pid = 0;
		break;
	case P_PID:
		if (id == 0 || id > ERX_PROG_PID_MAX)
			return (-ECHILD);
		pid = (uint32_t)id;
		break;
	case P_PGID:
		if (id != 0 && !own_group((uint32_t)id))
			return (-ECHILD);
		pid = 0;
		break;
	default:
		return (-EINVAL);
	}
	error = wait_child(pid, (options & WEXITED) != 0, (options & WNOHANG) != 0, (options & WNOWAIT) != 0,
	    &got);
	if (error != 0)
		return (error);
	memset(info, 0, sizeof(*info));
	if (got.pid != 0) {
		info->si_signo = SIGCHLD;
		info->si_code = WIFEXITED(got.status) ? CLD_EXITED : CLD_KILLED;
		info->si_pid = (pid_t)got.pid;
		info->si_status = WIFEXITED(got.status) ? WEXITSTATUS(got.status) : WTERMSIG(got.status);
	}
	return (0);
}
