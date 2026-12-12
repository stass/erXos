/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SLICE_IMPL_H
#define ERX_FIASCO_SLICE_IMPL_H

#include <stdint.h>

#include "erx/cdefs.h"

/*
 * The image map's slice of an archive entry by its number, for service_task.c's image
 * map; never included by a body file (docs/design-fiasco.md, "What a body can reach").
 */
/*
 * The service's own slice of one image or program entry, which erx_image_map maps every
 * space's shared read-only and read-execute segments of the entry from: charged to the
 * root's budget, named by no handle and kept (erx_fiasco_object_keep), so it lasts
 * until the machine ends, and its pages made coherent for instruction fetch. Its
 * record's index in *object; an entry without a good verdict ERX_ECORRUPT, or a
 * create's refusal. It hashes nothing: an image entry's file the root's erx_image_map
 * checked first (erx_fiasco_image_check, service.h), a program entry's the service's
 * map did (erx_fiasco_slice_program_check).
 */
int	erx_fiasco_slice_image(uint32_t entry, uint32_t *object) ERX_WARN_UNUSED_RESULT;
/*
 * The verdict on a program entry's file, which every map of the entry takes before it
 * reads the file: ERX_OK when good, ERX_ECORRUPT when refused, hashing the file in the
 * service thread first while it is unchecked, as a task's erx_release_entry check does,
 * so each file is hashed once.
 */
int	erx_fiasco_slice_program_check(uint32_t entry) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_SLICE_IMPL_H */
