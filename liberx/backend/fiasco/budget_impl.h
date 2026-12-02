/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_BUDGET_IMPL_H
#define ERX_FIASCO_BUDGET_IMPL_H

#include <stdint.h>

#include "liberx/backend/fiasco/budget.h"

/*
 * What budget.c gives only the modules that own records (docs/design-fiasco.md, "What a
 * body can reach"): a budget's sweeps, by its record's index, for object.c's end of a
 * budget record. A body reaches a budget only through an admitted argument.
 */

/*
 * A budget's end, before its record is freed: ends every space charged to it or to a
 * budget carved from it, then every other such object, then the carved budgets,
 * leaves first.
 */
void	erx_fiasco_budget_end(uint32_t index);

#endif /* ERX_FIASCO_BUDGET_IMPL_H */
