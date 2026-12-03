/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_OBJECT_H
#define ERX_FIASCO_OBJECT_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/core/handles.h"

/*
 * The service's object records and each task's handle table (docs/design-fiasco.md,
 * "Capabilities in Fiasco's object space"), over the core in handles.c. Only the
 * service thread calls these. A memory object's pages are vm.c's, a gate's queue
 * fault_gate.c's, a space's task service_task.c's and a budget's values budget.c's,
 * each kept by the record's index. A record goes at its creator's destroy, at its
 * creator's end, once it has neither a handle nor a mapping and is not kept
 * (erx_backend_object_unreferenced), or with its budget; a space's record goes at the
 * space's deletion too. The operations on a record's index are object_impl.h's.
 */

/*
 * The task and thread that made a request (docs/design-fiasco.md, "Admission"): what an
 * effect on the caller's own task takes, never a task index. Only the dispatch makes
 * one, and only object_impl.h's owners read it.
 */
typedef struct erx_fiasco_caller	erx_fiasco_caller_t;
/*
 * The admitted space and object arguments, generated/wire.h's erx_fiasco_arg_space_t and
 * erx_fiasco_arg_object_t, and a pass's request view, erx_fiasco_cap_pass_view_t: wire.h
 * defines them and includes this header first.
 */
struct erx_fiasco_arg_space;
struct erx_fiasco_arg_object;
struct erx_fiasco_cap_pass_view;

/*
 * Admits a request's capability fields, as plan names them in the words the decoder
 * accepted, into one argument each, for the caller's task: erx_backend_handles_admit
 * over the caller's handle table, the object records and the facts of its task's row
 * (its space, the budget that space is charged to, its home group and its live
 * threads). Returns the first refusal; no table changes either way. Only the dispatch,
 * object.c's own effects and the test hook erx_fiasco_test_refused call it.
 */
int	erx_fiasco_object_admit(const erx_fiasco_caller_t *caller, const erx_backend_admit_plan_t *plan,
	    const uint64_t *words, erx_backend_admitted_t *admitted) ERX_WARN_UNUSED_RESULT;

/*
 * Whether the caller is the root: what the dispatch checks of a `caller root` member before
 * admission, and what a body's rule that follows a value of the request asks.
 */
bool	erx_fiasco_caller_root(const erx_fiasco_caller_t *caller);

/*
 * What wire.c's argument accessors read: the rights of the entry that admitted an argument,
 * or those its reserved value carries; whether it is no object, ERX_CAP_NULL on a field that
 * admits it; and the object type it was admitted as, 0 for no object.
 */
uint32_t	erx_fiasco_admitted_rights(const erx_backend_admitted_t *argument);
bool	erx_fiasco_admitted_absent(const erx_backend_admitted_t *argument);
erx_ktype_t	erx_fiasco_admitted_type(const erx_backend_admitted_t *argument);

/* The record table and the root's handle table, which only the pool bounds. NULL or why not. */
const char	*erx_fiasco_object_init(void);

/*
 * Ends the records a task's end left marked: what its handles' close freed and what it
 * created; then, if an object that went had holders, frees every entry naming such an
 * object in every task's table (erx_backend_handles_reap), as K25 of
 * docs/design-kernel.md has a deletion clear every slot naming the object. The service
 * runs it after each request, fault and teardown piece, before it answers or receives,
 * so no record ends inside a task's end, and no holder sees an entry whose object went.
 */
void	erx_fiasco_object_drain(void);

/*
 * The effects of erx_cap_dup, erx_cap_close, erx_object_destroy and erx_cap_pass for their
 * caller, on the entries and spaces admission took (docs/design-fiasco.md, "What a body can
 * reach"), each with no second lookup; service.h says what each does. A duplicate holds
 * the rights of its source entry that mask keeps.
 */
int	erx_fiasco_cap_dup_body(const erx_fiasco_caller_t *caller, const struct erx_fiasco_arg_object *cap, uint32_t mask,
	    uint64_t *copy) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_cap_close_body(const erx_fiasco_caller_t *caller, const struct erx_fiasco_arg_object *cap)
	    ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_object_destroy_body(const erx_fiasco_caller_t *caller, const struct erx_fiasco_arg_object *object)
	    ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_cap_pass_body(const erx_fiasco_caller_t *caller, const struct erx_fiasco_cap_pass_view *request,
	    const struct erx_fiasco_arg_space *from, const struct erx_fiasco_arg_space *to) ERX_WARN_UNUSED_RESULT;

/*
 * The entries in use in the root's handle table, and in every task's together: what a
 * test compares before and after a run to find a handle nothing closed. Read them only
 * while no request runs, as erx_fiasco_test_object_age says.
 */
uint32_t	erx_fiasco_object_handles_used_root(void);
uint32_t	erx_fiasco_object_handles_used_all(void);

#ifdef ERX_FIASCO_TEST_HOOKS
/*
 * Sets the lowest free record's generation to its last value, so the next object
 * made there retires its record when it goes. Call it only while no request runs: the
 * IPC of the caller's next request orders this write before the service reads it.
 */
void	erx_fiasco_test_object_age(void);

/*
 * How many of a task's messages the decoder refused (erx_fiasco_wire_decode): the root's
 * for ERX_CAP_SELF, else the task a space handle of the root's names, until its join;
 * UINT64_MAX for a handle that names none.
 */
uint64_t erx_fiasco_test_refused(uint64_t space);
#endif

#endif /* ERX_FIASCO_OBJECT_H */
