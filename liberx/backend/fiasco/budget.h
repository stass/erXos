/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_BUDGET_H
#define ERX_FIASCO_BUDGET_H

#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

/*
 * Budgets as records (docs/design-fiasco.md, "Budgets and groups as records"). A
 * budget is an object record of type budget, and like every object record it names
 * the budget it is charged to, which for a budget is its parent. Its kind, guarantee
 * and cap are kept here by the record's index, as given: nothing reads them back, so
 * no create, commit or carve is refused for them. The root's own budget has no record,
 * since only the machine's end ends it; a record charged to it names
 * ERX_BACKEND_BUDGET_ROOT.
 *
 * The one property kept is that an object goes with its budget: a budget's end, at
 * its destroy, at its last handle's close or as a step of an outer budget's end, ends
 * everything charged to it or to a budget carved from it. Any task carves, from its own
 * budget or one it holds, and only the root resizes. A budget record is in its
 * creator's handle table, and a task's end leaves the end of a budget it held to the
 * drain after it (erx_fiasco_object_drain).
 * Only the service thread calls these.
 */

/* The budget rows, empty but for their first page. NULL or why not. */
const char	*erx_fiasco_budget_init(void);

/*
 * erx_budget_create's effect, for any task: a record carved from parent, admitted with
 * CARVE, with the three values recorded. Its entry holds the carved_budget kind's rights
 * that parent's entry holds, and DESTROY. A kind other than wall or elastic is
 * ERX_EINVAL.
 */
int	erx_fiasco_budget_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_budget_t *parent,
	    uint64_t kind,
	    uint64_t guarantee, uint64_t cap, uint64_t *budget) ERX_WARN_UNUSED_RESULT;

/*
 * erx_budget_resize's effect, for the root, the wire's `caller root`: records the two
 * values for a budget admitted with DESTROY. Admission has refused the root's own budget,
 * ERX_CAP_SELF, whose rights hold no DESTROY (ERX_ERIGHTS).
 */
int	erx_fiasco_budget_resize_body(const erx_fiasco_arg_budget_t *budget, uint64_t guarantee, uint64_t cap)
	    ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_BUDGET_H */
