/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_ROOT_OPEN_H
#define ERX_FIASCO_ROOT_OPEN_H

#include "erx/abi_reader.h"
#include "erx/core/boot_handoff.h"
#include "erx/pack.h"
#include "erx/release.h"

/*
 * The root's steps before its memory: finds bootstrap's handoff record through the
 * kernel information page and accepts it, starts from the archive the record names as
 * the hosted entry does, given the record's index hash (erx_release_open: the archive,
 * that it is the one the record names, its system manifest and the release, each
 * checked once), and names it as the archive tasks' programs are read from
 * (erx_fiasco_task_set_archive), so pack outlives the root. *manifest is the manifest
 * the reader accepted, pointing into the archive; a root that reads none passes NULL.
 * A refusal leaves *pack and *manifest zero.
 * Returns NULL, or why the boot cannot go on.
 */
const char	*erx_fiasco_root_open(erx_boot_handoff_view_t *handoff, erx_pack_accepted_t *pack,
		    erx_manifest_accepted_t *manifest);


/*
 * The bytes erx_boot_tree gives, writable, for the root's one write to its tree's copy:
 * erx_dt_seeds_take zeroes /chosen's seeds there as it reads them, so their bytes are in
 * no tree once the generator holds them (docs/design-device-tree.md, "On Fiasco"). NULL
 * until erx_fiasco_root_open accepts a record.
 */
void		*erx_fiasco_root_tree_bytes(void);

#endif /* ERX_FIASCO_ROOT_OPEN_H */
