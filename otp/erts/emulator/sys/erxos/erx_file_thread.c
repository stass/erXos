/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The file thread's effects (erx_file_thread.h): the core's lock, the thread that waits at
 * the file gates, the binds to it, the trigger of the core's port and the routes the port
 * hands an image's records by. What a record does is the core's decision
 * (liberx/erx_file_core.c). The thread is an ERTS thread that is not a scheduler, so the
 * adapter makes it a worker, which may wait in IPC (docs/design-runtime.md, R3); it touches no
 * process, port or term, and sends nothing: a step that queues for the core's port triggers
 * the port's IRQ object, and the port's input task takes and sends.
 */

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include <errno.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "sys.h"
#include "erl_vm.h"
#include "global.h"
#include "erl_driver.h"
#include "liberx/backend/api.h"
#include "erx_file_thread.h"
#include "erx/file_core.h"
#include "erx/release.h"

/* The runtime's core is a session's (include/erx/file_core.h, erx_file_session_shape). */
#define	FILE_IMAGES	ERX_FILE_SESSION_IMAGES
#define	FILE_OWNERS	ERX_FILE_SESSION_OWNERS

/*
 * file_lock is the core's one lock (include/erx/file_core.h); it covers the core, the routes
 * and the start's handshake. No lock but the allocator's is taken under it, and one kernel
 * call is made under it: a reply's ring of its image's doorbell, which the image's end,
 * taking the lock, orders before the doorbell's destroy. The gate's bind, the port's trigger
 * and the reserve's pages, taken from the domain and given back, are made after it is let go.
 */
static erts_mtx_t file_lock;
static erts_cnd_t file_started;
/*
 * The core, laid out by erx_file_thread_init before any scheduler runs, and never changed
 * after; NULL only in a runtime whose start has not reached it.
 */
static erx_file_core_t *core;
/* The label of the runtime's own Erlang's image, which no gate is bound to, set with core. */
static uint64_t erlang_label;
/*
 * Each image's route, by its index, written at its start and at its end and cleared when the
 * core's port takes its end: the core gives an index out again only after that take, so a
 * record or a cancel always finds its own image's route.
 */
static erx_file_route_t routes[FILE_IMAGES];
/*
 * The receivers (docs/design-file-requests.md, "Waiting"): each process the core's port
 * hands an image's records to, the owner of them in the core, owner its number, never 0, and
 * 0 in a free row. One row a process, made at its first image's start, so a reply's owner is
 * the process that sends it; watched once the core's port monitors it. Only the core's port
 * watches a row and frees it, at its process's end, in its own callbacks, which never run
 * at once; an image's start only makes rows.
 */
typedef struct receiver {
	ErlDrvTermData	pid;
	uint32_t	owner;
	bool		watched;
} receiver_t;

static receiver_t receivers[FILE_OWNERS];
/* erx_file_thread_receiver_end's room for the labels of the images whose doorbells to ring, under file_lock. */
static uint64_t rung[FILE_IMAGES];
/* The core's port's IRQ object, ERX_CAP_NULL until erx_file_thread_port; set once, under file_lock. */
static uint64_t port_irq = ERX_CAP_NULL;
/*
 * The file thread's own handle (erx_thread_self), set under file_lock before the start's
 * handshake ends and never changed after: the thread lives as long as the runtime, so the
 * handle, which has no generation, names it for as long as anyone binds to it.
 */
static uint64_t self = ERX_CAP_NULL;
static bool starting;
static int start_status;

/* erx_file_thread_reply's room for a reply's decoding, under file_lock. */
static erx_file_reply_t replied;
static uint8_t replied_copy[ERX_FILE_COPY_MAX];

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
 * Every step's one exit, under file_lock: the port's trigger, which the caller pulls once the
 * lock is let go; ring is the caller's own, and the reserve's pages are core_step's.
 */
static uint64_t
trigger_of(erx_file_effects_t fx)
{
	return (fx.port ? port_irq : ERX_CAP_NULL);
}

/* After the lock is let go: wakes the core's port's input task, when the step queued for it. */
static void
trigger(uint64_t irq)
{
	if (irq != ERX_CAP_NULL)
		(void)erx_irq_trigger(irq);
}

/* The route of the image whose label is label, by its index, which this core keeps below FILE_IMAGES. */
static erx_file_route_t *
route_of(uint64_t label)
{
	return (&routes[label & (ERX_FILE_IMAGES_MAX - 1)]);
}

/* The receiver row of pid, or NULL, under file_lock. */
static receiver_t *
receiver_of(ErlDrvTermData pid)
{
	for (size_t i = 0; i < FILE_OWNERS; i++)
		if (receivers[i].owner != 0 && receivers[i].pid == pid)
			return (&receivers[i]);
	return (NULL);
}

/* A new receiver row of pid, an owner of the core c, or NULL when no row or owner is free, under file_lock. */
static receiver_t *
receiver_made(erx_file_core_t *c, ErlDrvTermData pid)
{
	for (size_t i = 0; i < FILE_OWNERS; i++) {
		if (receivers[i].owner != 0)
			continue;
		if (!erx_file_owner_start(c, &(const erx_file_owner_shape_t){ 0 }, &receivers[i].owner))
			return (NULL);
		receivers[i].pid = pid;
		receivers[i].watched = false;
		return (&receivers[i]);
	}
	return (NULL);
}

/*
 * What a step leaves for after its lock: the reserve's pages it listed past the keep, each
 * wholly zero, back to the domain, and the table whose last hold it let go, which the
 * program driver made with malloc (erx_file_thread_image_start, erx_file_thread_ns_replace).
 */
static void
after_step(erx_file_effects_t fx)
{
	void *page;

	while ((page = erx_file_reserve_next(&fx.spare)) != NULL)
		free(page);
	free(fx.let_go);
}

/*
 * lack pages from the domain into the core's reserve, taken before the lock is: false, with
 * none given, when the domain refuses one.
 */
static bool
pages_given(uint32_t lack)
{
	void *pages[ERX_FILE_KEEP];

	for (uint32_t i = 0; i < lack; i++) {
		pages[i] = aligned_alloc(ERX_FILE_RESERVE_PAGE, ERX_FILE_RESERVE_PAGE);
		if (pages[i] == NULL) {
			while (i > 0)
				free(pages[--i]);
			return (false);
		}
		memset(pages[i], 0, ERX_FILE_RESERVE_PAGE);
	}
	erts_mtx_lock(&file_lock);
	for (uint32_t i = 0; i < lack; i++)
		erx_file_give(core, pages[i]);
	erts_mtx_unlock(&file_lock);
	return (true);
}

int
erx_file_thread_core_step(erx_file_effects_t (*step)(erx_file_core_t *, void *), void *arg)
{
	erx_file_effects_t fx;
	uint64_t irq;

	for (;;) {
		erts_mtx_lock(&file_lock);
		fx = step(core, arg);
		irq = trigger_of(fx);
		erts_mtx_unlock(&file_lock);
		trigger(irq);
		after_step(fx);
		/* A short step changed nothing; another may take the pages first, so it runs again until it is not short. */
		if (fx.lack == 0 && fx.check == 0)
			return (0);
		/* The check hashes the file, outside the lock; its flag, once set, stays, so the step runs again past it. */
		if (fx.check != 0) {
			if (erx_runtime_release_check(fx.check - 1) != 0)
				return (EIO);
			continue;
		}
		if (fx.lack > ERX_FILE_KEEP || !pages_given(fx.lack))
			return (ENOMEM);
	}
}

uint64_t
erx_file_thread_erlang(void)
{
	return (erlang_label);
}

/* A gate's record, as erx_file_thread_core_step steps it. */
typedef struct gate_step {
	uint64_t		label;
	const uint64_t		*msg;
	size_t			len;
	erx_file_answer_t	*answer;
} gate_step_t;

static erx_file_effects_t
gate_step(erx_file_core_t *c, void *arg)
{
	const gate_step_t *g = arg;

	return (erx_file_step(c, g->label, g->msg, g->len, erts_os_system_time(), g->answer));
}

/*
 * Steps the message the wait took with label under the message tag got, its words in the
 * thread's public UTCB, and writes the gate's answer back there: the reply's tag. A file call
 * is a plain message with no item (docs/design-file-requests.md, "The file gate and the file
 * thread"); anything else is stepped as an empty message, which the core answers EINVAL
 * without reading the UTCB. A record the core queues for its owner is answered wait, and the
 * core's port, triggered after the lock is let go, hands it on.
 */
static uint64_t
serve(uint64_t label, uint64_t got)
{
	const bool plain = erx_msgtag_raw_kind_get(got) == ERX_MSG_MESSAGE && erx_msgtag_raw_items_get(got) == 0;
	const size_t sent = erx_msgtag_raw_words_get(got);
	const size_t words = !plain ? 0 : sent < ERX_MSG_WORDS ? sent : ERX_MSG_WORDS;
	uint64_t msg[ERX_MSG_WORDS], tag = 0;
	erx_file_answer_t answer;
	size_t answered;
	int status;

	for (size_t word = 0; word < words; word++)
		(void)erx_utcb_mr_load(erx_utcb_self(), word, &msg[word]);
	/*
	 * A step the domain's pages cannot cover changed nothing, and its record is answered ENOMEM;
	 * one that met a release file its check refused, EIO.
	 */
	if ((status = erx_file_thread_core_step(gate_step, &(gate_step_t){ label, msg, words * sizeof(uint64_t),
	    &answer })) != 0) {
		memset(&answer, 0, sizeof(answer));
		memcpy(answer.head, &(int32_t){ status == EIO ? ERX_FILE_EIO : ERX_FILE_ENOMEM }, sizeof(int32_t));
		answer.size = ERX_FILE_STATUS_BYTES;
	}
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
		status = erx_ipc_reply_wait(serve(label, got.raw), ERX_WAIT_FOREVER, &got, &label);
	}
	erts_exit(ERTS_ABORT_EXIT, "erx: the file thread's wait was refused: %s\n", status_text(status, buffer));
	return (NULL);
}

/*
 * The runtime's own Erlang's table: /tmp, a tree of this core, at its root.  Its steps name
 * the entry's rights, rw, themselves (docs/design-tmp.md, "Starting and mounting"); its image
 * never ends, so the table is never let go.
 */
static const erx_ns_entry_t erlang_entries[] = { { .point = { "tmp", 3 }, .root = { "", 0 } } };
static const erx_file_provider_t erlang_providers[] = { { .kind = ERX_FILE_PROVIDER_TMP,
    .entry = { .rights = ERX_FILE_RW, .dev = ERX_FILE_TREE_DEV(ERX_FILE_PROVIDER_TMP) } } };
static erx_file_ns_t erlang_ns = { .table = { erlang_entries, 1 }, .providers = erlang_providers };

/* /tmp's tree, with the cap of the runtime's startup limits, as one step. */
static erx_file_effects_t
tmp_step(erx_file_core_t *c, void *arg)
{
	(void)arg;
	return (erx_file_tmp_start(c, erx_runtime_tmp_limit(), erts_os_system_time()));
}

/*
 * Lays the core out at the runtime's start, in every runtime and in hosted mode too
 * (docs/design-tmp.md, "Starting and mounting"), with /tmp's tree and the runtime's own
 * Erlang as an image of one slot that no gate is bound to, so its records come only as its
 * NIFs' steps and its opens are numbered by the one open table.  Without its memory the
 * runtime has no /tmp and no program's file calls, so the runtime does not start.
 */
static void
core_start(void)
{
	const bool programs = erx_runtime_boot()->spaces_group.raw != ERX_CAP_NULL;
	const erx_file_shape_t shape = erx_file_session_shape(programs);
	const size_t area_bytes = (erx_file_area_bytes(1) + ERX_FILE_RESERVE_PAGE - 1) & ~(size_t)(ERX_FILE_RESERVE_PAGE - 1);
	void *mem = erts_alloc_fnf(ERTS_ALC_T_ERX_FILE_CORE, erx_file_core_size(&shape) + ERTS_CACHE_LINE_SIZE);
	void *area = aligned_alloc(ERX_FILE_RESERVE_PAGE, area_bytes);
	erx_file_area_t mapped;

	/* Never freed, so the core's block is aligned by hand. */
	if (mem != NULL)
		core = erx_file_core_init((void *)(((UWord)mem + ERTS_CACHE_LINE_MASK) & ~(UWord)ERTS_CACHE_LINE_MASK), &shape);
	if (core == NULL || area == NULL)
		erts_exit(ERTS_ABORT_EXIT, "erx: the file core cannot be laid out\n");
	erx_file_core_release(core, erx_runtime_release(), erx_release_addr());
	memset(area, 0, area_bytes);
	if (erx_file_area_of(area, erx_file_area_bytes(1), 1, &mapped) != ERX_OK ||
	    !erx_file_image_start(core, &mapped, ERX_FILE_OWNER_SESSION, &(const erx_file_start_t){ .ns = &erlang_ns },
	    &erlang_label))
		erts_exit(ERTS_ABORT_EXIT, "erx: the runtime's Erlang has no image in its file core\n");
	if (erx_file_thread_core_step(tmp_step, NULL) != 0)
		erts_exit(ERTS_ABORT_EXIT, "erx: /tmp's tree cannot be made\n");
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
	core_start();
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

void
erx_file_thread_port(uint64_t irq)
{
	erts_mtx_lock(&file_lock);
	port_irq = irq;
	erts_mtx_unlock(&file_lock);
}


int
erx_file_thread_image_start(ErlDrvTermData owner, ErlDrvTermData port, uint64_t bell, void *area,
    uint64_t bytes, uint32_t slots, const erx_file_start_t *start, uint64_t gate, uint64_t *label)
{
	erx_file_area_t mapped;
	receiver_t *r = NULL;
	uint64_t irq = ERX_CAP_NULL;
	bool started = false;
	int status;

	if (self == ERX_CAP_NULL) {
		free(start->ns);
		return (ERX_ENOTSUP);
	}
	status = erx_file_area_of(area, bytes, slots, &mapped);
	if (status != ERX_OK) {
		free(start->ns);
		return (status);
	}
	erts_mtx_lock(&file_lock);
	if (port_irq == ERX_CAP_NULL) {
		erts_mtx_unlock(&file_lock);
		free(start->ns);
		return (ERX_ENOTSUP);
	}
	if ((r = receiver_of(owner)) == NULL && (r = receiver_made(core, owner)) != NULL)
		irq = port_irq;
	if (r != NULL && erx_file_image_start(core, &mapped, r->owner, start, label)) {
		*route_of(*label) = (erx_file_route_t){ .owner = owner, .port = port, .bell = bell };
		started = true;
	}
	erts_mtx_unlock(&file_lock);
	/* A new receiver: the core's port's input task watches it before it takes anything. */
	trigger(irq);
	/* A table the core did not take stays the maker's; one it took goes with the image's end. */
	if (!started) {
		free(start->ns);
		return (ERX_ENOMEM);
	}
	status = erx_gate_bind(gate, self, *label);
	/* No record came, since the gate is not bound: the end queues alone, and the area stays the caller's. */
	if (status != ERX_OK)
		(void)erx_file_thread_image_end(*label, 0, 0, ERX_CAP_NULL);
	return (status);
}

/* A replace, as erx_file_thread_core_step steps it. */
typedef struct replace_step {
	uint64_t	label;
	erx_file_ns_t	*ns;
	bool		taken;
} replace_step_t;

static erx_file_effects_t
replace_step(erx_file_core_t *c, void *arg)
{
	replace_step_t *r = arg;
	erx_file_effects_t fx = erx_file_ns_replace(c, r->label, r->ns);

	r->taken = fx.ok;
	return (fx);
}

int
erx_file_thread_ns_replace(uint64_t label, erx_file_ns_t *ns)
{
	replace_step_t r = { label, ns, false };

	/* A replace takes no page, so its step is never short. */
	(void)erx_file_thread_core_step(replace_step, &r);
	if (r.taken)
		return (ERX_OK);
	free(ns);
	return (ERX_EINVAL);
}

/* A working directory set or read, as erx_file_thread_core_step steps each. */
typedef struct cwd_step {
	uint64_t	label;
	erx_ns_names_t	place;		/* the set's */
	uint64_t	open;		/* the read's: 0, or a directory's open */
	char		*out;		/* the read's, ERX_PATH_MAX bytes */
	size_t		len;
	int		error;		/* the read's */
	bool		ok;
} cwd_step_t;

static erx_file_effects_t
cwd_set_step(erx_file_core_t *c, void *arg)
{
	cwd_step_t *s = arg;
	erx_file_effects_t fx = erx_file_cwd_set(c, s->label, s->place);

	s->ok = fx.ok;
	return (fx);
}

static erx_file_effects_t
place_get_step(erx_file_core_t *c, void *arg)
{
	cwd_step_t *s = arg;
	erx_file_effects_t fx = erx_file_place_get(c, s->label, s->open, s->out, &s->len, &s->error);

	s->ok = fx.ok;
	return (fx);
}

int
erx_file_thread_cwd_set(uint64_t label, const char *place, size_t len)
{
	cwd_step_t s = { .label = label, .place = { place, len } };

	/* Neither step takes a page, so neither is ever short. */
	(void)erx_file_thread_core_step(cwd_set_step, &s);
	return (s.ok ? ERX_OK : ERX_EINVAL);
}

int
erx_file_thread_place_get(uint64_t label, uint64_t open, char *out, size_t *len)
{
	cwd_step_t s = { .label = label, .open = open, .out = out };

	(void)erx_file_thread_core_step(place_get_step, &s);
	*len = s.len;
	return (s.ok ? s.error : EINVAL);
}

/* A share, as erx_file_thread_core_step steps it. */
typedef struct share_step {
	uint64_t		from, number, to;
	erx_file_tmp_answer_t	answer;
} share_step_t;

static erx_file_effects_t
share_step(erx_file_core_t *c, void *arg)
{
	share_step_t *s = arg;

	return (erx_file_open_share(c, s->from, s->number, s->to, &s->answer));
}

int
erx_file_thread_share(uint64_t from, uint64_t number, uint64_t to, uint64_t *open, unsigned int *access,
    int *refusal)
{
	share_step_t s = { .from = from, .number = number, .to = to };
	/* A share meets no release file, so a step that fails lacked pages the domain refused. */
	if (erx_file_thread_core_step(share_step, &s) != 0)
		return (ERX_ENOMEM);
	if (s.answer.error != 0) {
		*refusal = s.answer.error;
		return (ERX_EINVAL);
	}
	*open = s.answer.open;
	*access = ((s.answer.access & ERX_TMP_READ) != 0 ? ERX_FILE_ACCESS_MODE_READ : 0) |
	    ((s.answer.access & ERX_TMP_WRITE) != 0 ? ERX_FILE_ACCESS_MODE_WRITE : 0);
	return (ERX_OK);
}

/* A handler's open of a /tmp name, as erx_file_thread_core_step steps it. */
typedef struct open_at_step {
	uint64_t		label;
	erx_ns_names_t		point, below;
	enum erx_tmp_access	access;
	unsigned int		options;
	uint32_t		mode;
	erx_file_tmp_answer_t	answer;
} open_at_step_t;

static erx_file_effects_t
open_at_step(erx_file_core_t *c, void *arg)
{
	open_at_step_t *o = arg;

	return (erx_file_tmp_open_at(c, o->label, o->point, o->below, o->access, o->options, o->mode,
	    erts_os_system_time(), &o->answer));
}

int
erx_file_thread_tmp_open_at(uint64_t label, const char *point, size_t point_len, const char *below,
    size_t below_len, uint32_t p9_flags, bool create, uint32_t mode, uint64_t *open, int *refusal)
{
	static const enum erx_tmp_access access_of[] = { [0] = ERX_TMP_READ,
	    [ERX_P9_O_WRONLY] = ERX_TMP_WRITE, [ERX_P9_O_RDWR] = ERX_TMP_READ_WRITE };
	const uint32_t accmode = p9_flags & ERX_P9_O_ACCMODE;
	open_at_step_t o = { .label = label, .point = { point, point_len }, .below = { below, below_len },
	    .mode = mode };

	if (accmode >= sizeof(access_of) / sizeof(access_of[0])) {
		*refusal = EINVAL;
		return (ERX_EINVAL);
	}
	o.access = access_of[accmode];
	o.options = (create ? ERX_FILE_O_CREAT : 0) | ((p9_flags & ERX_P9_O_EXCL) != 0 ? ERX_TMP_O_EXCL : 0) |
	    ((p9_flags & ERX_P9_O_TRUNC) != 0 ? ERX_TMP_O_TRUNC : 0) |
	    ((p9_flags & ERX_P9_O_APPEND) != 0 ? ERX_TMP_O_APPEND : 0) |
	    ((p9_flags & ERX_P9_O_DIRECTORY) != 0 ? ERX_TMP_O_DIRECTORY : 0);
	/* An open below /tmp meets no release file, so a step that fails lacked pages the domain refused. */
	if (erx_file_thread_core_step(open_at_step, &o) != 0)
		return (ERX_ENOMEM);
	if (o.answer.error != 0) {
		*refusal = o.answer.error;
		return (ERX_EINVAL);
	}
	*open = o.answer.open;
	return (ERX_OK);
}

bool
erx_file_thread_image_end(uint64_t label, uint64_t area, uint64_t bytes, uint64_t data)
{
	erx_file_effects_t fx;
	uint64_t irq;
	erx_file_route_t *r;

	erts_mtx_lock(&file_lock);
	fx = erx_file_image_end(core, label);
	irq = trigger_of(fx);
	if (fx.ok) {
		r = route_of(label);
		r->area = area;
		r->bytes = bytes;
		r->data = data;
	}
	erts_mtx_unlock(&file_lock);
	trigger(irq);
	after_step(fx);
	return (fx.ok);
}

bool
erx_file_thread_reply(ErlDrvTermData from, uint32_t entry, uint64_t generation, uint16_t op, const void *bytes,
    size_t len)
{
	erx_file_effects_t fx = { 0 };
	uint64_t irq = ERX_CAP_NULL;
	receiver_t *r;

	erts_mtx_lock(&file_lock);
	/* A process that is no receiver holds no record: its reply is dropped. */
	if ((r = receiver_of(from)) != NULL) {
		fx = erx_file_reply_bytes(core, r->owner, (erx_file_tag_t){ entry, generation }, op, bytes, len, &replied,
		    replied_copy);
		irq = trigger_of(fx);
		/* The core rings only a live image, whose doorbell its port destroys after the image's end. */
		if (fx.ring != 0)
			(void)erx_irq_trigger(route_of(fx.ring)->bell);
	}
	erts_mtx_unlock(&file_lock);
	trigger(irq);
	after_step(fx);
	return (fx.ok);
}

bool
erx_file_thread_next(erx_file_message_t *m, erx_file_route_t *route)
{
	erx_file_route_t *r;
	bool taken;

	erts_mtx_lock(&file_lock);
	taken = erx_file_next(core, m);
	if (taken) {
		r = route_of(m->carry.caller);
		*route = *r;
		if (m->carry.end == ERX_FILE_END_CALLER)
			*r = (erx_file_route_t){ 0 };
	}
	erts_mtx_unlock(&file_lock);
	return (taken);
}

void
erx_file_thread_watch(ErlDrvPort port)
{
	ErlDrvTermData pids[FILE_OWNERS];
	ErlDrvMonitor monitor;
	size_t n = 0;

	erts_mtx_lock(&file_lock);
	for (size_t i = 0; i < FILE_OWNERS; i++) {
		if (receivers[i].owner == 0 || receivers[i].watched)
			continue;
		receivers[i].watched = true;
		pids[n++] = receivers[i].pid;
	}
	erts_mtx_unlock(&file_lock);
	/*
	 * Outside file_lock: the monitor takes the process's lock, which a reply's sender holds
	 * while it takes file_lock. A process already gone (> 0) ends here, as its report would.
	 */
	for (size_t i = 0; i < n; i++)
		if (driver_monitor_process(port, pids[i], &monitor) > 0)
			erx_file_thread_receiver_end(pids[i]);
}

void
erx_file_thread_unwatch(void)
{
	erts_mtx_lock(&file_lock);
	for (size_t i = 0; i < FILE_OWNERS; i++)
		receivers[i].watched = false;
	erts_mtx_unlock(&file_lock);
}

void
erx_file_thread_receiver_end(ErlDrvTermData pid)
{
	erx_file_effects_t fx = { 0 };
	uint64_t irq = ERX_CAP_NULL;
	uint32_t nrung = 0;
	receiver_t *r;

	erts_mtx_lock(&file_lock);
	r = receiver_of(pid);
	if (r != NULL) {
		fx = erx_file_owner_end(core, r->owner, rung, &nrung);
		irq = trigger_of(fx);
		/* The core rings only live images, whose doorbells their ports destroy after their ends. */
		for (uint32_t i = 0; i < nrung; i++)
			(void)erx_irq_trigger(route_of(rung[i])->bell);
		*r = (receiver_t){ 0 };
	}
	erts_mtx_unlock(&file_lock);
	trigger(irq);
	after_step(fx);
}
