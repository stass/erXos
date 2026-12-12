/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The IRQ row of Fiasco's function API test: function_api_irq_cases is what both
 * backends pass (irq_cases.c), then what holds only where an object reaches a task
 * through its dispatcher, a thread target's cases (a thread's own handle among them),
 * and the closing of a handle, which only native has a call for (docs/design-fiasco.md,
 * "The hosted backend"). The hosted
 * harness passes its own list, function_api_hosted_irq_cases.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/service.h"
#include "test/guest/function_api/cases.h"

#define LABEL_A	UINT64_C(0xa11ce)
#define LABEL_B	UINT64_C(0xb0b)
#define WAIT_NS	UINT64_C(10000000000)
/* Asks of erx_thread_self while counting the root's requests: one would do, but a reap the case before left may land in the window. */
#define SELF_TRIES	3

static _Atomic uint32_t executor_answer;
static _Atomic uint64_t worker_self, worker_label;

/*
 * A thread of the caller's own task is a bind's target (docs/design-fiasco.md, "Urgency",
 * "A bind to a thread"): the fire ends the thread's wait with the label; bound, the object
 * does not move to a group; unbound, a group takes it.
 */
/* Call table row: `erx_irq_create` (FD13, FD14, FD23). */
static bool
case_irq_thread_target(void)
{
	uint64_t irq, label;
	erx_msgtag_t tag;

	return (erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) == ERX_OK &&
	    erx_irq_bind(irq, ERX_CAP_SELF_THREAD, LABEL_A) == ERX_OK && erx_irq_trigger(irq) == ERX_OK &&
	    erx_ipc_wait(erx_clock_ns() + WAIT_NS, &tag, &label) == ERX_OK && label == LABEL_A &&
	    erx_irq_bind(irq, function_api_group(), LABEL_A) == ERX_ENOTSUP && erx_irq_bind(irq, ERX_CAP_NULL, 0) == ERX_OK &&
	    erx_irq_bind(irq, function_api_group(), LABEL_A) == ERX_OK && erx_irq_bind(irq, ERX_CAP_NULL, 0) == ERX_OK);
}

/* An executor's own bind of an object to itself, whose answer it leaves in executor_answer. */
static void
irq_executor_helper(uint64_t irq)
{
	atomic_store(&executor_answer, (uint32_t)erx_irq_bind(irq, ERX_CAP_SELF_THREAD, LABEL_A));
	function_api_bump_done();
	erx_thread_exit();
}

/*
 * An executor is no bind's target (docs/design-fiasco.md, the IRQ row): its wait is its
 * group's ready list, which a thread's deliveries never reach. Its own bind to itself is
 * ERX_ETYPE, and the object stays unbound, so a group then takes it; the object goes,
 * whatever the steps answered.
 */
/* Call table rows: `erx_irq_create` (FD13, FD14, FD23) and `erx_park` (FD16). */
static bool
case_irq_executor_target(void)
{
	uint64_t irq;
	bool ok;

	atomic_store(&function_api_done, 0);
	atomic_store(&executor_answer, (uint32_t)ERX_OK);
	if (erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) != ERX_OK)
		return (false);
	ok = function_api_spawn_executor(irq_executor_helper, irq) == ERX_OK && function_api_wait_for(&function_api_done, 1) &&
	    atomic_load(&executor_answer) == (uint32_t)ERX_ETYPE && erx_irq_bind(irq, function_api_group(), LABEL_A) == ERX_OK &&
	    erx_irq_bind(irq, ERX_CAP_NULL, 0) == ERX_OK;
	return (erx_cap_close((erx_cap_t){ .raw = irq }) == ERX_OK && ok);
}

/*
 * A worker reads its own handle and publishes it, then waits, as a runtime's file thread does
 * (docs/design-file-requests.md, "The file gate and the file thread"); a fire that comes before
 * its wait waits for it, as Fiasco keeps it. It bumps the count twice whatever its calls answer.
 */
static void
self_worker_helper(uint64_t arg)
{
	uint64_t self = ERX_CAP_NULL, label = 0;
	erx_msgtag_t tag;

	(void)arg;
	if (erx_thread_self(&self) != ERX_OK)
		self = ERX_CAP_NULL;
	atomic_store(&worker_self, self);
	function_api_bump_done();
	if (erx_ipc_wait(erx_clock_ns() + WAIT_NS, &tag, &label) == ERX_OK)
		atomic_store(&worker_label, label);
	function_api_bump_done();
	erx_thread_exit();
}

/* The caller's own handle, in mine, taken while the root receives no request, in one of SELF_TRIES tries. */
static bool
self_without_request(uint64_t *mine)
{
	for (unsigned attempt = 0; attempt < SELF_TRIES; attempt++) {
		const uint64_t received = erx_fiasco_test_received();

		if (erx_thread_self(mine) != ERX_OK)
			return (false);
		if (erx_fiasco_test_received() == received)
			return (true);
	}
	return (false);
}

/*
 * A thread's own handle (docs/design-fiasco.md, "Thread creation", "Thread handles") comes with
 * no request and is the one its create returned, the base plus its record's index, so each
 * thread's differs; another thread of the task binds to it, and the bind's fire ends the
 * owner's wait with the label. Once the worker runs, the case waits for both its bumps
 * whatever failed, so none lands in the next case's count.
 */
/* Call table row: `erx_thread_self` (FD2). */
static bool
case_thread_self(void)
{
	uint64_t mine = ERX_CAP_NULL, made = ERX_CAP_NULL, irq = ERX_CAP_NULL, theirs;
	bool ok, made_irq;

	atomic_store(&function_api_done, 0);
	atomic_store(&worker_self, ERX_CAP_NULL);
	atomic_store(&worker_label, 0);
	if (!self_without_request(&mine) || mine == ERX_CAP_NULL ||
	    function_api_spawn_worker(self_worker_helper, 0, &made) != ERX_OK)
		return (false);
	ok = function_api_wait_for(&function_api_done, 1);
	theirs = atomic_load(&worker_self);
	ok = ok && theirs == made && theirs != mine;
	made_irq = ok && erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) == ERX_OK;
	ok = made_irq && erx_irq_bind(irq, theirs, LABEL_B) == ERX_OK && erx_irq_trigger(irq) == ERX_OK;
	ok = function_api_wait_for(&function_api_done, 2) && ok && atomic_load(&worker_label) == LABEL_B;
	if (made_irq)
		ok = erx_irq_bind(irq, ERX_CAP_NULL, 0) == ERX_OK && erx_cap_close((erx_cap_t){ .raw = irq }) == ERX_OK && ok;
	return (ok);
}

const function_api_case_t function_api_irq_cases[] = {
	{ "irq_refusals", function_api_case_irq_refusals },
	{ "irq_ack_unbound", function_api_case_irq_ack_unbound },
	{ "irq_thread_target", case_irq_thread_target },
	{ "irq_executor_target", case_irq_executor_target },
	{ "thread_self", case_thread_self },
	{ "irq_wakes_parked", function_api_case_irq_wakes_parked },
	{ "irq_objects_run_out", function_api_case_irq_objects_run_out },
};
const size_t function_api_irq_case_count = sizeof(function_api_irq_cases) / sizeof(function_api_irq_cases[0]);
