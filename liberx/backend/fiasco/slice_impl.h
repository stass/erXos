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
 * The service's own slice of one image entry, which erx_image_map maps every space's
 * read-only segments of the entry from: charged to the root's budget, named by no
 * handle and kept (erx_fiasco_object_keep), so it lasts until the machine ends, and
 * its pages made coherent for instruction fetch. Its record's index in *object; an
 * entry without a good verdict ERX_ECORRUPT, or a create's refusal. It hashes nothing:
 * the root's erx_image_map checked the file first (erx_fiasco_image_check, service.h).
 */
int	erx_fiasco_slice_image(uint32_t entry, uint32_t *object) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_SLICE_IMPL_H */
