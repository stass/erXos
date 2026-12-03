/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_THREAD_IMPL_H
#define ERX_FIASCO_THREAD_IMPL_H

#include <stdint.h>

#include "liberx/backend/fiasco/thread.h"

/*
 * A task's own threads by their index in its thread table: the record, the native
 * UTCB and the capabilities. The thread library, the service and the task create's
 * fill use them; never a body file (docs/design-fiasco.md, "What a body can reach"),
 * whose only thread is its caller.
 */
erx_fiasco_thread_record_t *erx_fiasco_thread_record(uint32_t);

/*
 * Where each index's native UTCB is in the table's area, and its capabilities in
 * the root. Index 0, the first thread, has the kernel-given UTCB instead, which is
 * why a claim starts at 1.
 */
uint64_t	erx_fiasco_thread_native_slot(uint32_t);
uint64_t	erx_fiasco_thread_semaphore_cap(uint32_t);
uint64_t	erx_fiasco_thread_cap(uint32_t);

#endif /* ERX_FIASCO_THREAD_IMPL_H */
