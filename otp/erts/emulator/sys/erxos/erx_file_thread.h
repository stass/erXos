/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The file thread (docs/design-file-requests.md, "The file gate and the file thread"): the
 * runtime's one worker that takes file records at its programs' file gates, steps the file
 * core (liberx/erx_file_core.c) under the core's one lock, answers each gate call, and
 * carries a record the step cannot answer to the owner of its image's port. Its own thread
 * handle never leaves this module: a port binds an image's gate to the thread through
 * erx_file_thread_image_start, with the label the core gives the image, so this module
 * alone gives labels to binds to the thread. The image's cookie in the core is its port.
 *
 * A carried record reaches the port's owner as
 * {erx_file_record, Port, Entry, Generation, Bytes}, Bytes the record in the caller's form,
 * its head then its tail; the owner answers through the port with erx_file_thread_reply.
 */

#ifndef ERX_FILE_THREAD_H
#define ERX_FILE_THREAD_H

#include <stddef.h>
#include <stdint.h>

#include "erl_driver.h"

/*
 * At start-up, from erl_sys_init: starts the file thread, which reads its own handle
 * (erx_thread_self) before its first wait. The core is laid out at the first image's start,
 * so a runtime that runs no program never spends its bytes. Where the backend has no thread
 * handle to give, as the hosted one has none, there is no file thread and every image start
 * is ERX_ENOTSUP. A core that cannot be made, or a thread whose handle is refused otherwise,
 * ends the start.
 */
void	erx_file_thread_init(void);

/*
 * Gives an image an entry in the core with its data area of slots slots, as the session
 * maps it at area, bytes long, laid out as include/erx/file_core.h states. Binds gate to the
 * file thread with the image's label, and records port as the port whose owner its records
 * are carried to. *label is the image's, for erx_file_thread_image_end. ERX_ENOTSUP with no
 * file thread, ERX_EINVAL for slots out of range or bytes not that area's
 * (erx_file_area_of), ERX_ENOMEM when the core has no free index or its memory is refused, or
 * the bind's status, with nothing kept.
 */
int	erx_file_thread_image_start(ErlDrvTermData port, void *area, uint64_t bytes, uint32_t slots, uint64_t gate,
	    uint64_t *label);

/*
 * Ends the image with label: after it returns the core writes nothing into its data area, so
 * its port unmaps the area only after this, and no record of it is carried any more. Its
 * records in flight are finished with nothing written: their owner answers only through
 * the image's port, which closes with the image, so no reply to them can come.
 */
void	erx_file_thread_image_end(uint64_t label);

/*
 * The owner's reply, bytes of len, to the record entry and generation name, of operation op, through
 * the port of the image with label, whose records alone it may answer.
 * True when the core took it, *ring then the label of the image whose doorbell to ring, or 0
 * when its image has ended; false when the core dropped it.
 */
bool	erx_file_thread_reply(uint64_t label, uint32_t entry, uint64_t generation, uint16_t op, const void *bytes, size_t len,
	    uint64_t *ring);

#endif /* !ERX_FILE_THREAD_H */
