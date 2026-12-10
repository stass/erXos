/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The file thread's effects (erx_file_thread.h): the core's lock, the thread that waits at
 * the file gates, the binds to it and the carrying of records to their ports' owners. What a
 * record does is the core's decision (liberx/erx_file_core.c). The thread is an ERTS thread
 * that is not a scheduler, so the adapter makes it a worker, which may wait in IPC
 * (docs/design-runtime.md, R3); it touches no process or term but the message
 * erl_drv_output_term builds, which ERTS allows from any thread.
 */

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include <stdbool.h>
#include <string.h>

#include "sys.h"
#include "erl_vm.h"
#include "global.h"
#include "erl_driver.h"
#include "liberx/backend/api.h"
#include "erx_file_thread.h"

/*
 * The images one runtime's core holds at once: a session's live programs, each an image, and
 * an image that ended with records in flight until they finish. A start past it is ERX_ENOMEM,
 * which the program's start reports as any refused start step.
 */
#define	FILE_IMAGES	256u

/* What this module keeps of a live image, beside its core entry: its port and its data area. */
typedef struct image {
	ErlDrvTermData	port;
	erx_file_area_t	area;
} image_t;

/*
 * file_lock is the core's one lock (include/erx/file_core.h); it covers the core, images[]
 * and the start's handshake. No other lock is taken under it, and no kernel call is made
 * under it: the gate's bind and the carry are made after it is let go.
 */
static erts_mtx_t file_lock;
static erts_cnd_t file_started;
static erx_file_core_t *core;
static image_t images[FILE_IMAGES];
/*
 * The file thread's own handle (erx_thread_self), set under file_lock before the start's
 * handshake ends and never changed after: the thread lives as long as the runtime, so the
 * handle, which has no generation, names it for as long as anyone binds to it.
 */
static uint64_t self = ERX_CAP_NULL;
static bool starting;
static int start_status;

/* The file thread's room for a step's decoded record and a carried record's bytes. */
static erx_file_record_t carried;
static uint8_t carried_copy[ERX_FILE_COPY_MAX];
static uint8_t carried_bytes[ERX_FILE_HEAD_MAX + ERX_PROG_DATA_SLOT_BYTES];
/* erx_file_thread_reply's room for a reply's decoding, under file_lock. */
static erx_file_reply_t replied;
static uint8_t replied_copy[ERX_FILE_COPY_MAX];

/* A label's image index: its low bits, as erx_file_core_init lays labels out. */
static uint32_t
index_of(uint64_t label)
{
	return ((uint32_t)(label & (ERX_FILE_IMAGES_MAX - 1)));
}

/* A status's ABI name, or its number for one the ABI does not list. */
static const char *
status_text(int status, char buffer[static 16])
{
	const char *const name = erx_status_name(status);

	if (name != NULL)
		return (name);
	erts_snprintf(buffer, 16, "%d", status);
	return (buffer);
}

/*
 * Writes the record the step decoded into carried back as bytes, under file_lock, since its
 * uncovered tail is read from data slot slot of area, which the image's end unmaps once the
 * lock is let go: its head, then its tail. 0 for a tail that does not fit, whose record is
 * not carried and waits for its image's end, as one whose owner never answers.
 */
static size_t
carried_write(const erx_file_area_t *area, uint8_t slot)
{
	const size_t head = carried.op->size;

	if (!erx_file_record_write(&carried, area->slots + (size_t)slot * ERX_PROG_DATA_SLOT_BYTES, carried_bytes,
	    carried_bytes + head, sizeof(carried_bytes) - head))
		return (0);
	return (head + carried.tail.len);
}

/* Sends the record's len bytes in carried_bytes to port's owner, with tag. */
static void
carry(ErlDrvTermData port, erx_file_tag_t tag, size_t len)
{
	ErlDrvUInt64 generation = tag.generation;
	ErlDrvTermData message[] = {
		ERL_DRV_ATOM, AM_erx_file_record,
		ERL_DRV_PORT, port,
		ERL_DRV_UINT, (ErlDrvTermData)tag.entry,
		ERL_DRV_UINT64, (ErlDrvTermData)&generation,
		ERL_DRV_BUF2BINARY, (ErlDrvTermData)carried_bytes, (ErlDrvTermData)len,
		ERL_DRV_TUPLE, 5,
	};

	(void)erl_drv_output_term(port, message, (int)(sizeof(message) / sizeof(message[0])));
}

/* Tells port's owner that the record tag names is cancelled, as the core decided. */
static void
cancel(ErlDrvTermData port, erx_file_tag_t tag)
{
	ErlDrvUInt64 generation = tag.generation;
	ErlDrvTermData message[] = {
		ERL_DRV_ATOM, AM_erx_file_cancel,
		ERL_DRV_PORT, port,
		ERL_DRV_UINT, (ErlDrvTermData)tag.entry,
		ERL_DRV_UINT64, (ErlDrvTermData)&generation,
		ERL_DRV_TUPLE, 4,
	};

	(void)erl_drv_output_term(port, message, (int)(sizeof(message) / sizeof(message[0])));
}

/*
 * Steps the message the wait took with label, words words in the thread's public UTCB, and
 * writes the gate's answer back there: the reply's tag. A record the core carries goes to its
 * image's port's owner before the answer, so the owner may answer it before the caller wakes.
 */
static uint64_t
serve(uint64_t label, size_t words)
{
	uint64_t msg[ERX_MSG_WORDS];
	erx_file_answer_t answer;
	ErlDrvTermData port = 0;
	uint64_t tag = 0;
	size_t answered, len = 0;

	if (words > ERX_MSG_WORDS)
		words = ERX_MSG_WORDS;
	for (size_t word = 0; word < words; word++)
		(void)erx_utcb_mr_load(erx_utcb_self(), word, &msg[word]);
	erts_mtx_lock(&file_lock);
	erx_file_step(core, label, msg, words * sizeof(uint64_t), &carried, carried_copy, &answer);
	if (answer.then == ERX_FILE_THEN_CARRY) {
		const image_t *const image = &images[index_of(label)];
		erx_file_call_word_t call;

		/* The core took the call word from msg, the thread's own copy, so it holds a slot of the image. */
		memcpy(&call, msg, sizeof(call));
		port = image->port;
		len = carried_write(&image->area, call.slot);
	} else if (answer.then == ERX_FILE_THEN_CANCEL) {
		port = images[index_of(label)].port;
	}
	erts_mtx_unlock(&file_lock);
	if (len != 0)
		carry(port, answer.tag, len);
	else if (answer.then == ERX_FILE_THEN_CANCEL)
		cancel(port, answer.tag);
	answered = (answer.size + sizeof(uint64_t) - 1) / sizeof(uint64_t);
	for (size_t word = 0; word < answered; word++)
		(void)erx_utcb_mr_store(erx_utcb_self(), word, answer.head[word]);
	(void)erx_msgtag_raw_words_set(&tag, answered);
	return (tag);
}

/*
 * The file thread: reads its own handle and reports it, then for ever takes a gate's caller,
 * steps its record and replies while it waits for the next. A caller gone before its reply
 * (ERX_ENOCALLER: its deadline passed, or its thread or space ended) costs only that reply, and
 * the thread waits again, so no program can end its runtime. Any other refused wait ends it:
 * with no file thread no program's file call is ever answered, and the domain's restart is
 * the recovery that already exists.
 */
static void *
file_main(void *arg)
{
	char buffer[16];
	erx_msgtag_t got;
	uint64_t handle = ERX_CAP_NULL, label;
	int status;

	(void)arg;
	status = erx_thread_self(&handle);
	erts_mtx_lock(&file_lock);
	self = status == ERX_OK ? handle : ERX_CAP_NULL;
	start_status = status;
	starting = false;
	erts_cnd_signal(&file_started);
	erts_mtx_unlock(&file_lock);
	if (status != ERX_OK)
		return (NULL);
	status = erx_ipc_wait(ERX_WAIT_FOREVER, &got, &label);
	for (;;) {
		if (status == ERX_ENOCALLER)
			status = erx_ipc_wait(ERX_WAIT_FOREVER, &got, &label);
		if (status != ERX_OK)
			break;
		status = erx_ipc_reply_wait(serve(label, erx_msgtag_raw_words_get(got.raw)), ERX_WAIT_FOREVER, &got,
		    &label);
	}
	erts_exit(ERTS_ABORT_EXIT, "erx: the file thread's wait was refused: %s\n", status_text(status, buffer));
	return (NULL);
}

void
erx_file_thread_init(void)
{
	erts_thr_opts_t opts = ERTS_THR_OPTS_DEFAULT_INITER;
	char buffer[16];
	erts_tid_t tid;
	int status;

	erts_mtx_init(&file_lock, "erx_file", NIL, ERTS_LOCK_FLAGS_PROPERTY_STATIC | ERTS_LOCK_FLAGS_CATEGORY_IO);
	erts_cnd_init(&file_started);
	core = erx_file_core_init(erts_alloc_permanent_cache_aligned(ERTS_ALC_T_PREF_TAB, erx_file_core_size(FILE_IMAGES)),
	    FILE_IMAGES, ERX_GATE_LABEL_END);
	if (core == NULL)
		erts_exit(ERTS_ABORT_EXIT, "erx: the file core cannot be laid out\n");
	opts.detached = 1;
	opts.name = "erx_file";
	starting = true;
	erts_thr_create(&tid, file_main, NULL, &opts);
	erts_mtx_lock(&file_lock);
	while (starting)
		erts_cnd_wait(&file_started, &file_lock);
	status = start_status;
	erts_mtx_unlock(&file_lock);
	if (status != ERX_OK && status != ERX_ENOTSUP)
		erts_exit(ERTS_ABORT_EXIT, "erx: the file thread has no handle: %s\n", status_text(status, buffer));
}

int
erx_file_thread_image_start(ErlDrvTermData port, const erx_file_area_t *area, uint64_t gate, uint64_t *label)
{
	bool started;
	int status;

	if (self == ERX_CAP_NULL)
		return (ERX_ENOTSUP);
	erts_mtx_lock(&file_lock);
	started = erx_file_image_start(core, area, label);
	if (started)
		images[index_of(*label)] = (image_t){ .port = port, .area = *area };
	erts_mtx_unlock(&file_lock);
	if (!started)
		return (ERX_ENOMEM);
	status = erx_gate_bind(gate, self, *label);
	if (status != ERX_OK)
		erx_file_thread_image_end(*label);
	return (status);
}

void
erx_file_thread_image_end(uint64_t label)
{
	erts_mtx_lock(&file_lock);
	if (erx_file_image_end(core, label))
		images[index_of(label)] = (image_t){ 0 };
	erts_mtx_unlock(&file_lock);
}

bool
erx_file_thread_reply(uint32_t entry, uint64_t generation, uint16_t op, const void *bytes, size_t len,
    uint64_t *ring)
{
	bool taken;

	*ring = 0;
	if (core == NULL)
		return (false);
	erts_mtx_lock(&file_lock);
	taken = erx_file_reply_bytes(core, ERX_FILE_OWNER_SESSION, (erx_file_tag_t){ entry, generation }, op, bytes,
	    len, &replied, replied_copy, ring);
	erts_mtx_unlock(&file_lock);
	return (taken);
}
