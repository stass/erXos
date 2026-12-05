/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The child table (child.h): pure functions of the table and a frame's or a wait's fields. */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "liberx/program/child.h"

/* The status words of <sys/wait.h>: WEXITSTATUS reads bits 8 to 15, WTERMSIG bits 0 to 6. */
#define EXIT_SHIFT	8
#define SIGNAL_MASK	0x7f

int
erx_prog_child_exited(uint8_t code)
{
	return ((int)code << EXIT_SHIFT);
}

int
erx_prog_child_signaled(int signo)
{
	return (signo & SIGNAL_MASK);
}

/* The entry holding pid, or ERX_PROG_CHILDREN_MAX. */
static size_t
entry_of(const erx_prog_children_t *c, uint32_t pid)
{
	size_t at = 0;

	while (at < ERX_PROG_CHILDREN_MAX && !(c->at[at].state != ERX_PROG_CHILD_FREE && c->at[at].pid == pid))
		at++;
	return (at);
}

/* A free entry, or ERX_PROG_CHILDREN_MAX. */
static size_t
free_entry(const erx_prog_children_t *c)
{
	size_t at = 0;

	while (at < ERX_PROG_CHILDREN_MAX && c->at[at].state != ERX_PROG_CHILD_FREE)
		at++;
	return (at);
}

bool
erx_prog_children_start(erx_prog_children_t *c, uint32_t pid)
{
	size_t at;

	if (entry_of(c, pid) < ERX_PROG_CHILDREN_MAX)
		return (true);
	if ((at = free_entry(c)) == ERX_PROG_CHILDREN_MAX)
		return (false);
	c->at[at] = (erx_prog_child_t){ .state = ERX_PROG_CHILD_RUNS, .pid = pid };
	return (true);
}

bool
erx_prog_children_end(erx_prog_children_t *c, uint32_t pid, uint32_t count, int status, bool reap)
{
	size_t at = entry_of(c, pid);

	if (at < ERX_PROG_CHILDREN_MAX && c->at[at].count >= count)
		return (true);
	if (at == ERX_PROG_CHILDREN_MAX && (at = free_entry(c)) == ERX_PROG_CHILDREN_MAX)
		return (false);
	c->at[at] = (erx_prog_child_t){ .state = reap ? ERX_PROG_CHILD_REAPING : ERX_PROG_CHILD_ENDED,
	    .pid = pid, .count = count, .status = status };
	return (true);
}

erx_prog_wait_verdict_t
erx_prog_children_wait(const erx_prog_children_t *c, uint32_t pid, bool exited, size_t *at)
{
	erx_prog_wait_verdict_t verdict = ERX_PROG_WAIT_NONE;

	for (size_t i = 0; i < ERX_PROG_CHILDREN_MAX; i++) {
		const erx_prog_child_t *const child = &c->at[i];

		if ((child->state != ERX_PROG_CHILD_RUNS && child->state != ERX_PROG_CHILD_ENDED) ||
		    (pid != 0 && child->pid != pid))
			continue;
		if (exited && child->state == ERX_PROG_CHILD_ENDED) {
			*at = i;
			return (ERX_PROG_WAIT_TAKE);
		}
		verdict = ERX_PROG_WAIT_SLEEP;
	}
	return (verdict);
}

size_t
erx_prog_children_reaping(const erx_prog_children_t *c, size_t from)
{
	while (from < ERX_PROG_CHILDREN_MAX && c->at[from].state != ERX_PROG_CHILD_REAPING)
		from++;
	return (from);
}

void
erx_prog_children_drop(erx_prog_children_t *c, size_t at)
{
	c->at[at] = (erx_prog_child_t){ .state = ERX_PROG_CHILD_FREE };
}
