/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The file thread (docs/design-file-requests.md, "The file gate and the file thread"): the
 * runtime's one worker that takes file records at its programs' file gates, steps the file
 * core (liberx/erx_file_core.c) under the core's one lock, answers each gate call, and
 * triggers the core's port when a step queues something for it. It never sends: the core's
 * port, a dedicated port of the program driver, is the hand-on queue's one taker and the one
 * sender of what it takes (docs/design-file-requests.md, "The port hands on what the core
 * queues"). Its own thread handle never leaves this module: a port binds an image's gate to
 * the thread through erx_file_thread_image_start, with the label the core gives the image, so
 * this module alone gives labels to binds to the thread.
 *
 * An image's record reaches the owner of the image's port as
 * {erx_file_record, Port, Entry, Generation, Bytes}, Bytes the record in the caller's form,
 * its head then its tail, and a cancel of it as {erx_file_cancel, Port, Entry, Generation};
 * the owner answers with erx_file:reply/2, whose NIF calls erx_file_thread_reply and needs no
 * port, so a record is answered whether or not its image's port still lives.
 */

#ifndef ERX_FILE_THREAD_H
#define ERX_FILE_THREAD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erl_driver.h"

/* include/erx/file_core.h's, which sys.c, built without the tree's include directory, never reads. */
struct erx_file_core;
struct erx_file_ns;
struct erx_file_start;
struct erx_file_effects;
struct erx_file_message;

/*
 * Where the core's port hands an image's records, and what it lets go at the image's end:
 * the image's port and that port's owner, and, from erx_file_thread_image_end on, the
 * session's mapping of its data area, area of bytes, and the area's memory object data;
 * and bell, the image's doorbell, which a reply published into its cell rings.
 */
typedef struct erx_file_route {
	ErlDrvTermData	owner;
	ErlDrvTermData	port;
	uint64_t	bell;
	uint64_t	area;
	uint64_t	bytes;
	uint64_t	data;
} erx_file_route_t;

/*
 * At start-up, from erl_sys_init: starts the file thread, which reads its own handle
 * (erx_thread_self) before its first wait, once the core is laid out with /tmp's tree and the
 * runtime's own Erlang's image, which every runtime pays for at its start. Where the backend has no thread
 * handle to give, as the hosted one has none, there is no file thread and every image start
 * is ERX_ENOTSUP. A core that cannot be made, or a thread whose handle is refused otherwise,
 * ends the start.
 */
/*
 * Runs step over the runtime's file core as one step, taking the core's lock itself
 * (docs/design-file-requests.md, "Trees"), and applies its effects once the lock is let go:
 * the port's trigger and the reserve's spare pages back to the domain.  A step that answered
 * short changed nothing: the pages it lacked are taken from the domain outside the lock and
 * given to the core, and step runs again; a step that met a release file not yet checked runs the
 * release's check outside the lock and runs again.  0; ENOMEM, with nothing changed, when the
 * domain refuses those pages; or EIO, with nothing changed, when the check refuses the file.  step reads its arguments from arg and writes its answer
 * there; it runs under the lock, so it calls only into the core.
 */
__attribute__((__warn_unused_result__)) int erx_file_thread_core_step(struct erx_file_effects (*step)(struct erx_file_core *, void *), void *arg);

/*
 * The label of the runtime's own Erlang's image, the caller prim_file's core provider kind
 * steps /tmp as, through erx_file_tmp_open and the core's other steps by names and on opens
 * (include/erx/file_core.h): its opens are numbered by the core's one open table, and its
 * steps name /tmp's entry's rights, ERX_FILE_RW.  Every step's now is erts_os_system_time().
 */
uint64_t	erx_file_thread_erlang(void);

void	erx_file_thread_init(void);

/*
 * The core's port's IRQ object, which every step that queues for the port triggers. The
 * program driver opens the core's port and gives its object here once, before the first
 * image's start; both live as long as the runtime.
 */
void	erx_file_thread_port(uint64_t irq);

/*
 * Gives an image an entry in the core with its data area of slots slots, as the session
 * maps it at area, bytes long, laid out as include/erx/file_core.h states. Binds gate to the
 * file thread with the image's label, and routes the image's records through port to the
 * process owner, the image's receiver: its owner in the core, one for each process, made at
 * its first image's start and ended at its process's end (erx_file_thread_receiver_end). A
 * reply published into the image's cell rings bell, which lives until the image has ended.
 * The image starts with start's table, working directory, user and group; the table, made
 * with malloc, is the thread's from the call on, freed at its last hold or at a refusal.
 * *label is the image's, for erx_file_thread_image_end. ERX_ENOTSUP with no file thread or no
 * core's port, ERX_EINVAL for slots out of range or bytes not that area's (erx_file_area_of),
 * ERX_ENOMEM when the core has no free index or receiver row or its memory is refused, or the
 * bind's status, with nothing kept.
 */
int	erx_file_thread_image_start(ErlDrvTermData owner, ErlDrvTermData port, uint64_t bell, void *area,
	    uint64_t bytes, uint32_t slots, const struct erx_file_start *start, uint64_t gate, uint64_t *label);

/*
 * Replaces the table of the image with label by ns, whole (docs/design-file-requests.md, "One
 * resolver"), for the first open of /dev/draw: ns, made with malloc, is the thread's from the
 * call on. ERX_OK, or ERX_EINVAL, with ns freed, when label names no live image.
 */
int	erx_file_thread_ns_replace(uint64_t label, struct erx_file_ns *ns);

/*
 * The working directory of the image with label, which the core alone keeps
 * (docs/design-file-requests.md, "The working directory has one keeper, the core"), as
 * plain names joined by '/': erx_file_thread_cwd_set makes the len bytes at place it,
 * ERX_EINVAL when label names no live image or the bytes are no place within
 * ERX_PATH_MAX; erx_file_thread_place_get copies it, or for an open not 0 the place
 * that directory's description holds, to out, ERX_PATH_MAX bytes, and its length to
 * *len: 0, or an errno, EINVAL when label names no live image, EBADF for an open its
 * table does not hold and ENOTDIR for one that holds no place.
 */
int	erx_file_thread_cwd_set(uint64_t label, const char *place, size_t len);
int	erx_file_thread_place_get(uint64_t label, uint64_t open, char *out, size_t *len);

/*
 * Shares the open number of the image with label from as a new open of the image with label
 * to, on the same description (docs/design-programs.md, "The startup message"): ERX_OK with
 * the new open's number in *open and the description's access, ERX_FILE_ACCESS_MODE_READ,
 * ERX_FILE_ACCESS_MODE_WRITE or both, in *access, which the new open has and never more;
 * ERX_EINVAL with the core's errno in *refusal when it refuses the share: EBADF when from
 * holds no such open or to names no live image, EINVAL when to is the session's Erlang,
 * ENFILE past the programs' pool and EMFILE past to's opens; ERX_ENOMEM.
 */
int	erx_file_thread_share(uint64_t from, uint64_t number, uint64_t to, uint64_t *open, unsigned int *access,
	    int *refusal);

/*
 * Opens below, below_len bytes of names under the root of the core entry at the mount point
 * point, point_len bytes, of the
 * table of the image with label, for that image (docs/design-file-requests.md, "The
 * handler's places"): p9_flags are the open's 9P2000.L flags, and create with mode makes
 * the file when no name leads to one. ERX_OK with the image's new open in *open; ERX_EINVAL
 * with the core's errno in *refusal when it refuses the open: EINVAL for an access mode 3
 * or no core entry at point, EISDIR for a directory, which stays the handler's, EROFS,
 * EMLINK at a link, ENFILE past the programs' pool and EMFILE past the image's opens,
 * and every errno erx_file_tmp_open answers; ERX_ENOMEM.
 */
int	erx_file_thread_tmp_open_at(uint64_t label, const char *point, size_t point_len, const char *below,
	    size_t below_len, uint32_t p9_flags, bool create, uint32_t mode, uint64_t *open, int *refusal);

/*
 * Ends the image with label and hands its data area, the session's mapping at area of bytes
 * and the memory object data, to the core's port, which lets them go when it takes the
 * image's end, behind every record of the image still queued. After it returns the core
 * writes nothing into the area. True when the port took the area; false, with nothing
 * taken, when label names no live image, and the caller lets the area go itself.
 */
bool	erx_file_thread_image_end(uint64_t label, uint64_t area, uint64_t bytes, uint64_t data);

/*
 * erx_file:reply/2: the reply of the process from, bytes of len, to the record entry and
 * generation name, of operation op, from any thread of the runtime. Only the process the
 * record was handed to answers it: from is the owner of its image's records (a receiver).
 * True when the core took it: published into its image's cell, the image's doorbell rung
 * under the core's lock, or, when its image has ended, finished with nothing written, the
 * image's index freed with its last such record
 * (docs/design-file-requests.md, "A waiting record ends once"). False when from is no receiver
 * or the core dropped the reply.
 */
bool	erx_file_thread_reply(ErlDrvTermData from, uint32_t entry, uint64_t generation, uint16_t op,
	    const void *bytes, size_t len);

/*
 * The core's port's take, under the core's lock: the next queued into m, by erx_file_next,
 * and in *route where an image's record or cancel goes, or, for an image's end, the area it
 * lets go. False when nothing is queued. Only the core's port's input task calls it.
 */
bool	erx_file_thread_next(struct erx_file_message *m, erx_file_route_t *route);

/*
 * The core's port's input task, before it takes anything: monitors from port every receiver it does
 * not watch yet, a process an image's start made the owner of the image's records
 * (docs/design-file-requests.md, "Waiting"), and ends at once one already gone. An image's
 * start that makes a receiver triggers the port, so each is watched before its records
 * reach it, and again after the port closed and opened, since its monitors closed with it.
 */
void	erx_file_thread_watch(ErlDrvPort port);

/* The core's port's close: its monitors are gone, so the next port watches every receiver again. */
void	erx_file_thread_unwatch(void);

/*
 * The end of the process pid, which the core's port's monitor reports: when it is a
 * receiver, its owner ends in the core (erx_file_owner_end), which answers EIO every record
 * of it not yet answered, rings each live image that wrote one, finishes the rest, so an
 * ended image's index comes free, and answers EIO every later record of its images.
 */
void	erx_file_thread_receiver_end(ErlDrvTermData pid);

#endif /* !ERX_FILE_THREAD_H */
