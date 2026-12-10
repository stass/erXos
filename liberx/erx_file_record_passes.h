/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_RECORD_PASSES_H
#define ERX_FILE_RECORD_PASSES_H

/*
 * The record decoder's two passes, for liberx/erx_file_record.c and the
 * record lane's reader, liberx/erx_file_lane.c, alone.  A reader that copies
 * a slot out of shared memory itself runs the head pass on its copy of the
 * head, copies the tail's len bytes the head names, and runs the tail pass on
 * that copy (docs/design-file-requests.md, "Reading a word").  A record or a
 * reply between its passes is half decoded: its tail is unchecked and its
 * copies are not made, so nothing but the tail pass may read it.
 */

#include <erx/file_record.h>

bool	erx_file_record_head_decode(erx_file_form_t, const void *, size_t, uint8_t *, erx_file_record_t *);
bool	erx_file_record_tail_decode(erx_file_record_t *, const void *, size_t);
bool	erx_file_reply_head_decode(const erx_file_record_t *, const void *, size_t, uint8_t *, erx_file_reply_t *);
bool	erx_file_reply_tail_decode(const erx_file_record_t *, erx_file_reply_t *, const void *, size_t);

#endif /* !ERX_FILE_RECORD_PASSES_H */
