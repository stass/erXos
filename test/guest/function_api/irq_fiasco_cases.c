/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The IRQ row of Fiasco's function API test: function_api_irq_cases is what both
 * backends pass (irq_cases.c), then what holds only where an object reaches a task
 * through its dispatcher, a thread target's cases, and the closing of a handle, which
 * only native has a call for (docs/design-fiasco.md, "The hosted backend"). The hosted
 * harness passes its own list, function_api_hosted_irq_cases.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "test/guest/function_api/cases.h"

#define LABEL_A	UINT64_C(0xa11ce)

static _Atomic uint32_t executor_answer;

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
	    erx_ipc_wait(erx_clock_ns() + UINT64_C(10000000000), &tag, &label) == ERX_OK && label == LABEL_A &&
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

const function_api_case_t function_api_irq_cases[] = {
	{ "irq_refusals", function_api_case_irq_refusals },
	{ "irq_ack_unbound", function_api_case_irq_ack_unbound },
	{ "irq_thread_target", case_irq_thread_target },
	{ "irq_executor_target", case_irq_executor_target },
	{ "irq_wakes_parked", function_api_case_irq_wakes_parked },
	{ "irq_objects_run_out", function_api_case_irq_objects_run_out },
};
const size_t function_api_irq_case_count = sizeof(function_api_irq_cases) / sizeof(function_api_irq_cases[0]);
