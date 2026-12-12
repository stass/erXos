/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SLICE_IMPL_H
#define ERX_FIASCO_SLICE_IMPL_H

#include <stdint.h>

#include "erx/abi.h"
#include "erx/cdefs.h"

/*
 * The image map's slice of an archive entry by its number, for service_task.c's image
 * map; never included by a body file (docs/design-fiasco.md, "What a body can reach").
 */
/*
 * The service's own slice of one image or program entry, which erx_image_map maps every
 * space's shared read-only and read-execute segments of the entry from: made for every
 * such entry of the archive at the root's start (erx_fiasco_task_table_init), before any
 * domain is admitted, charged to the root's budget, named by no handle and kept
 * (erx_fiasco_object_keep), so it lasts until the machine ends. Its record's index in
 * *object; a run with no page of its own ERX_ERANGE, or a create's refusal. It reads no
 * byte of the entry's file, so it is made whatever the file's verdict, and it is not
 * code until erx_fiasco_slice_code makes it so: the image map maps no other slice.
 */
int	erx_fiasco_slice_image(uint32_t entry, uint32_t *object) ERX_WARN_UNUSED_RESULT;
/*
 * The gate of every map of an entry of kind (ERX_ENTRY_IMAGE or ERX_ENTRY_PROGRAM), before
 * the map reads the entry's file: the entry's verdict, ERX_ECORRUPT unless good; then its
 * slice, object, made code (erx_fiasco_vm_slice_code), its pages cleaned and invalidated
 * at the first such call. A program entry's file the service hashes here while it is
 * unchecked, as a task's erx_release_entry check does, so each file is hashed once; an
 * image entry's file the root's erx_image_map checked first (erx_fiasco_image_check,
 * service.h), so the service never hashes a runtime image.
 */
int	erx_fiasco_slice_code(uint32_t entry, erx_entry_kind_t kind, uint32_t object) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_SLICE_IMPL_H */
