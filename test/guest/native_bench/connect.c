/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The connect benchmark's cells (docs/design-bench.md, "6. `connect`: a connection's
 * setup by the domain library"): the root's domain library, brought up as the
 * native_domain suite's root brings it up (test/guest/native_domain/library.c), creates
 * two domains it never starts, then connects them with erx_dom_lib_connect and
 * disconnects them with erx_dom_lib_disconnect, each call timed on its own, on the
 * root's thread on the service's CPU, 0. On more than one CPU the root calibrates CPU 0
 * against the last before and after the cells, the pair every native bench boot's CLOCK
 * line carries. The domains' program is the cycle probe's stand-in task, which never
 * runs here; their release is the native_domain suite's.
 *
 * The count of every message the root service received (erx_fiasco_test_received) is
 * read around each call, outside its interval: each connect and each disconnect, the
 * warm-up's included, must take no more requests than the figure the root is built
 * with (ERX_BENCH_CONNECT_REQUESTS, ERX_BENCH_DISCONNECT_REQUESTS), or its cell is
 * failed with ERX_BENCH_OVERCOUNT. No other thread or task sends the service a request
 * meanwhile, so the count is the call's alone; a line names the largest counts seen.
 * Built with ERX_BENCH_SEED_EXTRA_REQUEST, each connect also makes nullcall's refused
 * request, and its cell must come back failed.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/dom.h"
#include "erx/dom_lib.h"
#include "erx/lane.h"
#include "erx/pack.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/launcher.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/service.h"
#include "test/guest/native_bench/bench_root.h"
#include "test/guest/native_bench/nullcall.h"
#include "test/guest/native_domain/library.h"

#if !defined(ERX_BENCH_EXPENSIVE_WARMUP) || !defined(ERX_BENCH_EXPENSIVE_SAMPLES)
#error "the build passes the expensive profile's sizes"
#endif
#if !defined(ERX_BENCH_CONNECT_REQUESTS) || !defined(ERX_BENCH_DISCONNECT_REQUESTS) || !defined(ERX_BENCH_OVERCOUNT)
#error "the build passes the stated requests of a connect and a disconnect, and the reason of a cell above them"
#endif

#define PROGRAM		"boot/native-task"
#define SAMPLES		ERX_BENCH_EXPENSIVE_SAMPLES

const char bench_benchmark[] = "connect";

/*
 * One timed call's cell: its samples, its largest count of requests, its figure, and
 * whether a call of it was refused, which ends the run.
 */
typedef struct {
	const char	*operation;
	uint64_t	figure;
	uint64_t	requests;
	bool		refused;
	uint64_t	samples[SAMPLES];
} call_cell_t;

static call_cell_t cells[] = {
	{ .operation = "connect", .figure = ERX_BENCH_CONNECT_REQUESTS },
	{ .operation = "disconnect", .figure = ERX_BENCH_DISCONNECT_REQUESTS },
};
enum { CONNECT, DISCONNECT };

/* Two domains, made and never started, that each connect joins. */
static void
parties_make(const erx_pack_view_t *pack, uint32_t *ids)
{
	erx_dom_created_t created;
	erx_dom_refusal_t refusal;
	uint32_t program;
	const char *reason;

	if (erx_fiasco_launcher_find(pack, PROGRAM, &program) != ERX_OK)
		bench_fail("erx: bench: no program for the domains FAILED\n");
	reason = library_up(pack, program);
	if (reason != NULL) {
		bench_say(reason);
		bench_fail("erx: bench: the domain library did not come up FAILED\n");
	}
	for (int party = 0; party < 2; party++) {
		if (erx_dom_lib_create(&lib, request_for("wait", program, 1), NULL, 0, &created, &refusal) != ERX_OK)
			bench_fail("erx: bench: a party was not created FAILED\n");
		ids[party] = created.id;
	}
}

/* Raises cell's largest count to the requests the service received between before and after. */
static void
count(call_cell_t *cell, uint64_t before, uint64_t after)
{
	if (after - before > cell->requests)
		cell->requests = after - before;
}

/*
 * Connects the parties and disconnects them, each call stamped on its own and counted
 * outside its stamps: their ticks, or false on a refused call.
 */
static bool
round_trip(const uint32_t *ids, uint64_t *connect_ticks, uint64_t *disconnect_ticks)
{
	erx_dom_linked_t linked;
	uint64_t received, start;
	erx_status_t status;

	received = erx_fiasco_test_received();
	start = erx_fiasco_counter();
#ifdef ERX_BENCH_SEED_EXTRA_REQUEST
	/* The seed: a connect whose path makes one request more, which its count must refuse. */
	(void)nullcall_refusal();
#endif
	status = erx_dom_lib_connect(&lib, ids[0], ids[1], ERX_LANE_MIN, ERX_LANE_MIN, 0, 0, false, &linked);
	*connect_ticks = erx_fiasco_counter() - start;
	count(&cells[CONNECT], received, erx_fiasco_test_received());
	cells[CONNECT].refused = status != ERX_OK;
	if (status != ERX_OK)
		return (false);
	received = erx_fiasco_test_received();
	start = erx_fiasco_counter();
	status = erx_dom_lib_disconnect(&lib, linked.number);
	*disconnect_ticks = erx_fiasco_counter() - start;
	count(&cells[DISCONNECT], received, erx_fiasco_test_received());
	cells[DISCONNECT].refused = status != ERX_OK;
	return (status == ERX_OK);
}

static void
print_cell(const call_cell_t *call, uint32_t taken)
{
	erx_bench_cell_t cell = bench_cell_of(call->operation, "service-cpu");
	erx_bench_sample_t top[ERX_BENCH_LARGEST];

	cell.raw = call->samples;
	cell.nraw = taken;
	bench_summarize(&cell, call->samples, taken, top);
	if (call->refused) {
		cell.status = "failed";
		cell.reason = "wrong result";
	} else if (call->requests > call->figure) {
		cell.status = "failed";
		cell.reason = ERX_BENCH_OVERCOUNT;
	}
	bench_print(&cell);
}

/* Prints the largest count of requests a call of cell took, for the record. */
static void
say_requests(const call_cell_t *cell)
{
	char digits[24];
	size_t at = sizeof(digits) - 1;
	uint64_t value = cell->requests;

	digits[at] = '\0';
	do {
		digits[--at] = (char)('0' + value % 10);
		value /= 10;
	} while (value != 0 && at > 0);
	bench_say("erx: bench: connect: a ");
	bench_say(cell->operation);
	bench_say(" took at most ");
	bench_say(&digits[at]);
	bench_say(" root requests\n");
}

void
bench_cells(uint32_t cpus, const erx_pack_view_t *pack)
{
	erx_bench_pair_t pair = { .cpus = { 0, cpus - 1 } };
	uint32_t ids[2];
	uint64_t connect_ticks, disconnect_ticks;
	uint32_t taken = 0;
	bool wrong = false;

	parties_make(pack, ids);
	if (cpus > 1)
		pair.before = bench_calibrate_on(0, cpus - 1);
	for (uint32_t warm = 0; warm < ERX_BENCH_EXPENSIVE_WARMUP && !wrong; warm++)
		wrong = !round_trip(ids, &connect_ticks, &disconnect_ticks);
	/* A refused call ends the run without its sample. */
	while (taken < SAMPLES && !wrong) {
		wrong = !round_trip(ids, &cells[CONNECT].samples[taken], &cells[DISCONNECT].samples[taken]);
		taken += wrong ? 0u : 1u;
	}
	if (cpus > 1)
		pair.after = bench_calibrate_on(1, cpus - 1);
	say_requests(&cells[CONNECT]);
	say_requests(&cells[DISCONNECT]);
	print_cell(&cells[CONNECT], taken);
	print_cell(&cells[DISCONNECT], taken);
	bench_print_clock(cpus > 1 ? &pair : NULL, cpus > 1 ? 1 : 0);
}
