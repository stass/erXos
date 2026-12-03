/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SLICE_H
#define ERX_FIASCO_SLICE_H

#include <stdint.h>

#include "erx/abi.h"
#include "erx/cdefs.h"
#include "liberx/backend/fiasco/generated/wire.h"

/*
 * The service's bodies of erx_image_slice, erx_mem_copy and a task's erx_release_entry
 * (slice.c), over the request's admitted arguments; each result is the call table's.
 */

/*
 * For the root, the wire's `caller root`: entries [first, first + count) of the
 * archive erx_fiasco_task_set_archive named, as a memory object charged to budget. The
 * archive is the one image here, named by an absent image; a memory object there is
 * ERX_ETYPE.
 * No entry, a run past the index, a run without a page of its own, or a run holding an
 * image entry, whose one slice is erx_fiasco_slice_image's, ERX_ERANGE.
 */
int	erx_fiasco_slice_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_image_slice_view_t *request,
	    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_memory_t *image, uint64_t *slice)
	    ERX_WARN_UNUSED_RESULT;
/* One request of a copy from src into dst: erx_fiasco_vm_object_copy's results. */
int	erx_fiasco_mem_copy_body(const erx_fiasco_mem_copy_view_t *request, const erx_fiasco_arg_memory_t *dst,
	    const erx_fiasco_arg_memory_t *src, uint64_t *done) ERX_WARN_UNUSED_RESULT;
/* One request of a supply, dst a paged object: erx_fiasco_vm_object_supply's results. */
int	erx_fiasco_mem_supply_body(const erx_fiasco_mem_copy_view_t *request, const erx_fiasco_arg_memory_t *dst,
	    const erx_fiasco_arg_memory_t *src, uint64_t *done) ERX_WARN_UNUSED_RESULT;
/*
 * The index-th entry of the slice release names, into the calling thread's UTCB: a memory
 * object that is not a slice ERX_ETYPE, an index past the slice or a piece past the path
 * ERX_ERANGE, a file whose check fails ERX_ECORRUPT.
 */
int	erx_fiasco_release_entry_body(const erx_fiasco_caller_t *caller, const erx_fiasco_release_entry_view_t *request,
	    const erx_fiasco_arg_memory_t *release, erx_fiasco_reply_t *reply) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_SLICE_H */
