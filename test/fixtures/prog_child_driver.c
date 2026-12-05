/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The child table (liberx/program/child.h), exhaustively over every table
 * whose first three entries hold any state and pid of a small set, the
 * rest free, and once over a full table.  For each table the driver checks
 * every wait, start and exit against what child.h says of them, and that a
 * start and an exit of the same child give one table in either order.
 * Prints "ok" or the first disagreement.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "liberx/program/child.h"

#define USED	3	/* the entries the enumeration varies */
#define PIDS	3	/* pids 2, 3 and 4 in tables; waits and frames also name 5 */
#define CHOICES	(1 + 3 * PIDS)

static void
fail(const char *why, size_t table)
{
	printf("table %zu: %s\n", table, why);
	exit(1);
}

/* Table number n: each used entry free, or one of three states with one of the pids. */
static bool
table_of(size_t n, erx_prog_children_t *c)
{
	memset(c, 0, sizeof(*c));
	for (size_t at = 0; at < USED; at++, n /= CHOICES) {
		const size_t choice = n % CHOICES;

		if (choice == 0)
			continue;
		c->at[at] = (erx_prog_child_t){ .state = (erx_prog_child_state_t)(1 + (choice - 1) / PIDS),
		    .pid = (uint32_t)(2 + (choice - 1) % PIDS), .count = (uint32_t)at, .status = (int)at };
		for (size_t before = 0; before < at; before++)
			if (c->at[before].state != ERX_PROG_CHILD_FREE && c->at[before].pid == c->at[at].pid)
				return (false);	/* a pid is in one entry at most */
	}
	return (true);
}

/* How many entries hold pid (0: any) in state. */
static size_t
count_of(const erx_prog_children_t *c, uint32_t pid, erx_prog_child_state_t state)
{
	size_t n = 0;

	for (size_t at = 0; at < ERX_PROG_CHILDREN_MAX; at++)
		n += c->at[at].state == state && (pid == 0 || c->at[at].pid == pid);
	return (n);
}

/* The entries of a and b that differ: their count, the last at *at. */
static size_t
differ(const erx_prog_children_t *a, const erx_prog_children_t *b, size_t *at)
{
	size_t n = 0;

	for (size_t i = 0; i < ERX_PROG_CHILDREN_MAX; i++)
		if (memcmp(&a->at[i], &b->at[i], sizeof(a->at[i])) != 0) {
			n++;
			*at = i;
		}
	return (n);
}

static void
check_wait(const erx_prog_children_t *c, size_t n)
{
	for (uint32_t pid = 0; pid <= 5; pid = pid == 0 ? 2 : pid + 1) {
		for (int exited = 0; exited < 2; exited++) {
			const size_t ended = count_of(c, pid, ERX_PROG_CHILD_ENDED);
			const size_t runs = count_of(c, pid, ERX_PROG_CHILD_RUNS);
			size_t at = SIZE_MAX;
			const erx_prog_wait_verdict_t v = erx_prog_children_wait(c, pid, exited, &at);

			if (exited && ended > 0) {
				if (v != ERX_PROG_WAIT_TAKE || at >= ERX_PROG_CHILDREN_MAX ||
				    c->at[at].state != ERX_PROG_CHILD_ENDED || (pid != 0 && c->at[at].pid != pid))
					fail("a wait did not take an ended child it asked for", n);
				for (size_t before = 0; before < at; before++)
					if (c->at[before].state == ERX_PROG_CHILD_ENDED && (pid == 0 || c->at[before].pid == pid))
						fail("a wait took a later end than the first", n);
			} else if (v != (ended + runs > 0 ? ERX_PROG_WAIT_SLEEP : ERX_PROG_WAIT_NONE)) {
				fail("a wait slept with no child, or failed with one", n);
			}
		}
	}
	if (erx_prog_children_reaping(c, 0) != (c->at[0].state == ERX_PROG_CHILD_REAPING ? 0 :
	    c->at[1].state == ERX_PROG_CHILD_REAPING ? 1 : c->at[2].state == ERX_PROG_CHILD_REAPING ? 2 :
	    ERX_PROG_CHILDREN_MAX))
		fail("the first reaping child is not the one found", n);
}

static void
check_frames(const erx_prog_children_t *c, size_t n)
{
	for (uint32_t pid = 2; pid <= 5; pid++) {
		const bool held = count_of(c, pid, ERX_PROG_CHILD_RUNS) + count_of(c, pid, ERX_PROG_CHILD_ENDED) +
		    count_of(c, pid, ERX_PROG_CHILD_REAPING) > 0;
		erx_prog_children_t after = *c;
		size_t at = 0;

		if (!erx_prog_children_start(&after, pid))
			fail("a start was refused with room", n);
		if (held ? differ(c, &after, &at) != 0 :
		    differ(c, &after, &at) != 1 || c->at[at].state != ERX_PROG_CHILD_FREE ||
		    after.at[at].state != ERX_PROG_CHILD_RUNS || after.at[at].pid != pid || after.at[at].count != 0)
			fail("a start did other than add a running child it did not hold", n);
		for (uint32_t count = 1; count <= 3; count++) {
			for (int reap = 0; reap < 2; reap++) {
				size_t was = ERX_PROG_CHILDREN_MAX;
				erx_prog_children_t ended = *c, other = *c;

				for (size_t i = 0; i < USED; i++)
					if (c->at[i].state != ERX_PROG_CHILD_FREE && c->at[i].pid == pid)
						was = i;
				if (!erx_prog_children_end(&ended, pid, count, 40 + (int)count, reap))
					fail("an exit was refused with room", n);
				if (was < ERX_PROG_CHILDREN_MAX && c->at[was].count >= count) {
					if (differ(c, &ended, &at) != 0)
						fail("an exit older than the state held changed the table", n);
					continue;
				}
				if (differ(c, &ended, &at) != 1 || (was < ERX_PROG_CHILDREN_MAX && at != was) ||
				    (was == ERX_PROG_CHILDREN_MAX && c->at[at].state != ERX_PROG_CHILD_FREE) ||
				    ended.at[at].state != (reap ? ERX_PROG_CHILD_REAPING : ERX_PROG_CHILD_ENDED) ||
				    ended.at[at].pid != pid || ended.at[at].count != count ||
				    ended.at[at].status != 40 + (int)count)
					fail("an exit did other than record the child's end", n);
				/* A start the exit overtook changes nothing; one before it gives the same end. */
				if (!erx_prog_children_start(&other, pid) ||
				    !erx_prog_children_end(&other, pid, count, 40 + (int)count, reap) ||
				    !erx_prog_children_start(&ended, pid) || (!held && differ(&ended, &other, &at) != 0))
					fail("a start and an exit give two tables in their two orders", n);
			}
		}
	}
}

/* A full table refuses a new child, and still records the end of one it holds. */
static void
check_full(void)
{
	erx_prog_children_t c;
	size_t at = ERX_PROG_CHILDREN_MAX;

	memset(&c, 0, sizeof(c));
	for (uint32_t pid = 2; pid < 2 + ERX_PROG_CHILDREN_MAX; pid++)
		if (!erx_prog_children_start(&c, pid))
			fail("a start was refused with room", 0);
	if (erx_prog_children_start(&c, 1000) || erx_prog_children_end(&c, 1000, 1, 0, false))
		fail("a full table took a new child", 0);
	if (!erx_prog_children_end(&c, 2, 1, 0, false) ||
	    erx_prog_children_wait(&c, 0, true, &at) != ERX_PROG_WAIT_TAKE || at != 0)
		fail("a full table lost the end of a child it holds", 0);
	erx_prog_children_drop(&c, at);
	if (!erx_prog_children_start(&c, 1000))
		fail("a dropped entry was not free again", 0);
}

int
main(void)
{
	size_t tables = 1;

	for (int at = 0; at < USED; at++)
		tables *= CHOICES;
	for (size_t n = 0; n < tables; n++) {
		erx_prog_children_t c;

		if (!table_of(n, &c))
			continue;
		check_wait(&c, n);
		check_frames(&c, n);
	}
	check_full();
	if (erx_prog_child_exited(7) != 7 << 8 || erx_prog_child_signaled(15) != 15)
		fail("a status word is not as <sys/wait.h> reads it", 0);
	printf("ok\n");
	return (0);
}
