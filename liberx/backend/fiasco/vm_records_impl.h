/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_VM_RECORDS_IMPL_H
#define ERX_FIASCO_VM_RECORDS_IMPL_H

#include "liberx/backend/core/grow_table.h"

/*
 * Pool pages for the service's own tables (docs/design-fiasco.md, "Table sizes"), for the
 * modules that keep those tables. Its give takes back any page it is handed, so it is never
 * included by a body file (docs/design-fiasco.md, "What a body can reach").
 */
extern const erx_backend_grow_pages_t erx_fiasco_vm_records;

#endif /* ERX_FIASCO_VM_RECORDS_IMPL_H */
