/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SERVICE_TASK_H
#define ERX_FIASCO_SERVICE_TASK_H

#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

/*
 * The effects of the space, image and memory calls that service_task.c owns, which the
 * bodies call with the dispatch's caller and their admitted arguments (docs/design-fiasco.md,
 * "What a body can reach"): none takes a task's or a record's index. The operations that do,
 * on a task or a record no request names, are service_task_impl.h's, which only the owner
 * modules include. Each result is the call table's.
 */

/*
 * erx_space_create, the launcher's test_space_create and the domain library's
 * domain_space_create: a space below the admitted parent, whose faults go to the admitted
 * gate. Only the test create's row admits ERX_CAP_NULL as the fault gate, a test task's
 * having none; the test and domain creates are `caller root` on the wire.
 */
int	erx_fiasco_task_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_space_create_request_t *request,
	    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault,
	    uint64_t *space) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_task_create_test_body(const erx_fiasco_caller_t *caller,
	    const erx_fiasco_space_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
	    const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault, uint64_t *space) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_task_create_domain_body(const erx_fiasco_caller_t *caller,
	    const erx_fiasco_domain_space_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
	    const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault, uint64_t *space) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_task_image_map_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space,
	    const erx_fiasco_arg_memory_t *image, uint64_t entry, uint64_t *start) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_task_stop_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space, int64_t status)
	    ERX_WARN_UNUSED_RESULT;
/*
 * The root's join of a space it created: ERX_EBUSY with the slot of the task's ended
 * semaphore in *ended while the space runs, for the stub to wait on; once it has stopped,
 * its status, its deletion with every space below it, and the root's own close of the
 * handle request names, whose object the deletion ended.
 */
int	erx_fiasco_task_join_body(const erx_fiasco_caller_t *caller, const erx_fiasco_task_join_request_t *request,
	    const erx_fiasco_arg_space_t *space, int64_t *status, uint64_t *ended) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_task_mem_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_create_request_t *request,
	    const erx_fiasco_arg_budget_t *budget, uint64_t *mem);
/*
 * erx_mem_create_paged and erx_mem_seal (docs/design-fiasco.md, "The call table"):
 * erx_fiasco_vm_paged_rule's refusals, then the object's charge to its budget; a seal
 * of the admitted object, erx_fiasco_vm_object_seal's results; erx_mem_child's child of
 * the admitted parent, charged to its budget, erx_fiasco_vm_child_create's refusals and
 * results; erx_mem_dma_addr's device address of the admitted object.
 */
int	erx_fiasco_task_mem_paged_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_create_request_t *request,
	    const erx_fiasco_arg_budget_t *budget, uint64_t *mem);
int	erx_fiasco_task_mem_seal_body(const erx_fiasco_arg_memory_t *mem);
int	erx_fiasco_task_mem_child_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_child_request_t *request,
	    const erx_fiasco_arg_memory_t *parent, const erx_fiasco_arg_budget_t *budget, uint64_t *mem);
int	erx_fiasco_task_mem_dma_body(const erx_fiasco_arg_memory_t *mem, uint64_t offset, uint64_t *addr);
int	erx_fiasco_task_mem_physical_body(const erx_fiasco_caller_t *caller,
	    const erx_fiasco_mem_physical_request_t *request, const erx_fiasco_arg_budget_t *budget, uint64_t *mem);
int	erx_fiasco_task_mem_contiguous_body(const erx_fiasco_caller_t *caller,
	    const erx_fiasco_mem_contiguous_request_t *request, const erx_fiasco_arg_budget_t *budget, uint64_t *mem);
int	erx_fiasco_task_vm_map_body(const erx_fiasco_caller_t *caller, const erx_fiasco_vm_map_request_t *request,
	    const erx_fiasco_arg_space_t *space, const erx_fiasco_arg_memory_t *mem);

#endif /* ERX_FIASCO_SERVICE_TASK_H */
