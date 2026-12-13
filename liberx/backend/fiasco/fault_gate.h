/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_FAULT_GATE_H
#define ERX_FIASCO_FAULT_GATE_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/cdefs.h"
#include "erx/core/crash.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

/*
 * Fault gates on the service (docs/design-fiasco.md, "Fault gates"), over the core in
 * liberx/backend/core/gate.c. A gate is an object record of kind gate, made and
 * destroyed through object.c like any object. Each space keeps here the fault gate
 * and label its creator named, its exit record's entry and a pool of fault entries,
 * one more for each thread index it uses, so posting allocates nothing. Only the
 * service thread calls these, each to its end before the next receive.
 *
 * A fault in a space with a fault gate is queued there, its thread field unknown,
 * since Fiasco's fault message names only the task, and the faulting thread stays
 * blocked in its fault message until its space stops. A space whose gate has gone
 * drops its records and counts them; a space made with no fault gate is the test
 * launcher's, whose fault ends it with a crash record.
 */

/* The gate table and the root's space. NULL, or why the boot cannot go on. */
const char	*erx_fiasco_gate_init(void);

/*
 * The effects of erx_gate_create, erx_gate_bind, erx_ipc_wait's request and erx_ipc_call's
 * refusal, for the caller and the arguments admission gave.
 */
int	erx_fiasco_gate_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_budget_t *budget,
	    uint64_t *gate)
	    ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_gate_bind_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_gate_t *gate,
	    const erx_fiasco_arg_thread_t *thread, uint64_t label) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_gate_take_body(const erx_fiasco_caller_t *caller, uint64_t *taken, uint64_t *label)
	    ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_gate_call_body(const erx_fiasco_arg_gate_t *gate) ERX_WARN_UNUSED_RESULT;

#ifdef ERX_FIASCO_TEST_HOOKS
#include <stdatomic.h>
#include <stdbool.h>

/* See fault_gate.c: while set, a take that finds nothing triggers a notice of the caller's gate again. */
extern _Atomic bool erx_fiasco_test_notice_on_empty;
#endif

#endif /* ERX_FIASCO_FAULT_GATE_H */
