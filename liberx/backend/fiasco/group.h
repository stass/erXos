/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_GROUP_H
#define ERX_FIASCO_GROUP_H

#include <stdint.h>

#include <stdbool.h>

#include "erx/abi.h"
#include "erx/cdefs.h"
#include "liberx/backend/fiasco/generated/wire.h"

/*
 * Groups as records and interrupts (docs/design-fiasco.md, "Budgets and groups as
 * records", "Interrupts and readiness"): the service's group records and the bodies'
 * effects; the task-side group and IRQ calls, which take raw handles, are in service.h.
 * An IRQ object is an object record, which handles name as they name every other.
 */

/* What erx_fiasco_group_admit gives for a thread that names no group. */
#define ERX_FIASCO_GROUP_NONE	UINT32_MAX

/* The service's group bodies. */
int	erx_fiasco_group_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_budget_t *budget,
	    uint64_t *group) ERX_WARN_UNUSED_RESULT;
/* Names the caller's dispatcher, one of its own threads, once; a second is ERX_EINVAL. */
int	erx_fiasco_dispatcher_set_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread);

/*
 * The calls' bodies, on the service, for the calling task and the arguments admission
 * gave them (docs/design-fiasco.md, "Admission"). A create's reply carries the
 * object in its first word and the message's address and data in its second and third
 * (abi/erx_abi.txt, erx_fiasco_irq_create_request).
 */
int	erx_fiasco_irq_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_irq_create_view_t *request,
	    const erx_fiasco_arg_budget_t *budget, erx_fiasco_reply_t *reply) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_irq_bind_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_irq_t *irq,
	    const erx_fiasco_arg_object_t *target, uint64_t label);
int	erx_fiasco_irq_unbind_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_irq_t *irq);
/*
 * Takes the manifest's MSI frame for ERX_IRQ_MSI's lines, at the root's boot before any
 * create; false for a frame of lines but no base, lines past msi_frame_lines_max or a
 * doorbell whose address wraps. Until then, and for a frame of no lines, an MSI is
 * ERX_ENOTSUP.
 */
bool	erx_fiasco_irq_msi_frame(const erx_mf_msi_frame_t *frame) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_GROUP_H */
