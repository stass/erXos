/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the service does about a task as a whole: its capabilities in the root, its
 * creation, its image, and its end (docs/design-fiasco.md, "Task exit"). The root
 * holds a capability to everything it makes, in a run of slots per task past its
 * own; the task holds only its gate and its semaphores, which the root maps to it.
 *
 * A task's end needs no list of what it holds: every thread and semaphore has its
 * slot by index, and every page is in the task's range table or one of its objects.
 */

#include <stddef.h>
#include <stdint.h>

#include <l4/sys/consts.h>
#include <l4/sys/factory.h>
#include <l4/sys/semaphore.h>
#include <l4/sys/task.h>

#include "erx/abi.h"
#include "erx/core/crash.h"
#include "erx/core/debug_log.h"
#include "erx/elf_plan.h"
#include "erx/pack.h"
#include "liberx/backend/fiasco/cache.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/lock.h"
#include "liberx/backend/fiasco/root_mem.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/core/device_check.h"
#include "liberx/backend/core/grow_table.h"
#include "liberx/backend/fiasco/budget.h"
#include "liberx/backend/fiasco/fault_gate.h"
#include "liberx/backend/fiasco/fault_gate_impl.h"
#include "liberx/backend/fiasco/group_impl.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/service_task.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/slice.h"
#include "liberx/backend/fiasco/slice_impl.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/thread_impl.h"
#include "liberx/backend/fiasco/time.h"
#include "liberx/backend/fiasco/time_impl.h"
#include "liberx/backend/fiasco/trace.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_impl.h"
#include "liberx/backend/fiasco/vm_records_impl.h"
#include "liberx/backend/fiasco/vm_rules.h"

/* The two slots of a pair of the root's slot pool. */
typedef enum pair_slot {
	PAIR_FIRST = 0,
	PAIR_SECOND = 1
} pair_slot_t;

/*
 * The slots of a task's pairs, two a pair in this order: its objects pair, its
 * semaphores pair and its locks pair (service_task_impl.h, erx_fiasco_task_pairs_t).
 */
typedef enum task_slot {
	TASK_SLOT_GATE,
	TASK_SLOT_TASK,
	TASK_SLOT_ENDED,
	TASK_SLOT_LOCKS,	/* plus the lock's erx_fiasco_task_lock_t */
	TASK_SLOTS = TASK_SLOT_LOCKS + ERX_FIASCO_TASK_LOCKS
} task_slot_t;
_Static_assert((TASK_SLOTS + 1) / 2 == ERX_FIASCO_TASK_PAIRS,
    "a task's pairs, which the ABI's generator counts (abi_model.rb, FIASCO_TASK_OBJECTS), hold its slots");

/* What erx_space_create hands the fill of its space record. */
typedef struct task_create {
	const erx_fiasco_space_create_view_t *request;
	const erx_fiasco_arg_budget_t *budget;		/* the admitted budget */
	/* A domain's space create's bands, checked, less its own index, and its domain record; NULL for any other create. */
	const erx_fiasco_task_band_t *bands;
	const erx_fiasco_domain_band_t *domain;
	const erx_fiasco_arg_space_t *parent_space;	/* the admitted parent */
	const erx_fiasco_arg_gate_t *fault;		/* the admitted fault gate */
	uint32_t	caller;
	uint32_t	parent;		/* the parent's task */
	uint32_t	gate;		/* as erx_fiasco_gate_named gave it */
	bool		test_task;	/* the launcher's create, from the root */
} task_create_t;

static uint64_t	pair_cap(erx_slot_pair_t, pair_slot_t);
static bool	task_pairs_take(erx_fiasco_task_pairs_t *);
static void	task_pairs_free(erx_fiasco_task_pairs_t *);
static void	pair_free(erx_slot_pool_t *, erx_slot_pair_t *);
static uint64_t	task_slot_cap(uint32_t, task_slot_t);
static uint64_t	task_ended_cap(uint32_t);
static bool	task_tables_open(uint32_t, const task_create_t *);
static uint32_t	*task_space_of(uint32_t);
static uint32_t	task_named(const erx_fiasco_caller_t *, const erx_fiasco_arg_space_t *);
static bool	task_failed(l4_msgtag_t);
static bool	task_objects_make(uint32_t);
static int	task_create(const erx_fiasco_caller_t *, task_create_t *, uint64_t *);
static int	task_fill_space(uint32_t, const void *);
static void	task_unrun(uint32_t);
static void	task_domain_set(uint32_t, const erx_fiasco_domain_band_t *);
static void	task_unmake(uint32_t);
static void	task_stop(uint32_t, uint32_t, int64_t);
static void	task_finish(uint32_t);
static bool	task_within(uint32_t, uint32_t);
static bool	task_first_stopping(uint32_t, uint32_t *);
static void	task_teardown_piece(uint32_t);
static void	task_settle(uint32_t);
static uint32_t	task_live_child(uint32_t);
static void	task_stop_tree(uint32_t, uint32_t, int64_t);
static void	task_remove(uint32_t);
static void	task_delete_tree(uint32_t);
static void	task_delete(uint64_t);
static bool	task_segment_load(uint32_t, const uint8_t *, const erx_elf_load_t *, uint64_t);
static bool	task_segment_share(uint32_t, uint32_t, const erx_elf_load_t *, uint64_t);
static const char	*task_slices_make(void);
static int	task_image_slice(uint32_t, erx_entry_kind_t, uint32_t *);
static int	task_fill_pages(uint32_t, const void *);
static int	task_fill_paged(uint32_t, const void *);
static int	task_fill_child(uint32_t, const void *);
static int	task_fill_physical(uint32_t, const void *);
static int	task_fill_contiguous(uint32_t, const void *);

/* The task table's rows, which the ABI writes down for the figures that share it out, are what its one directory page holds. */
_Static_assert(ERX_FIASCO_TASK_ROWS == ERX_BACKEND_GROW_PAGES_MAX * (ERX_PAGE_SIZE / sizeof(erx_fiasco_task_t)),
    "ERX_FIASCO_TASK_ROWS is two rows a page in the task table's one directory page");

/* erx_fiasco_task_t by index, the root's first. */
static erx_backend_grow_table_t task_rows;
/*
 * A uint32_t by the index of a space's record, or of its first thread's: its task's
 * index plus one while the task's row lives, so a live record always names a row; 0
 * once the space is deleted, as its records are ended.
 */
static erx_backend_grow_table_t task_spaces;
static const erx_pack_view_t *task_archive;
/* By archive entry: its kept slice's object record index plus one (task_slices_make), or 0 for an entry with none. */
static erx_backend_grow_table_t task_image_slices;
/* One plan at a time, as the service runs one body: too large for its stack to spare. */
static erx_elf_plan_t task_plan;
/*
 * The root's slot pool (docs/design-fiasco.md, "Handles"), in its two shares, the task
 * rows' first and then the threads': taken and freed only by the service's bodies.
 */
static erx_slot_pool_t task_pairs;
static uint64_t task_pairs_taken[ERX_SLOT_POOL_WORDS(ERX_FIASCO_POOL_TASK_PAIRS)];
static erx_slot_pool_t thread_pairs;
static uint64_t thread_pairs_taken[ERX_SLOT_POOL_WORDS(ERX_FIASCO_POOL_THREAD_PAIRS)];
/* How many stops the service has made: a stopping row keeps the count its own made, which orders the teardowns. */
static uint64_t task_stops;

erx_fiasco_task_t *
erx_fiasco_task(uint32_t task)
{
	return (erx_backend_grow_table_at(&task_rows, task));
}

erx_fiasco_domain_band_t
erx_fiasco_task_domain(uint32_t task)
{
	erx_fiasco_domain_band_t domain;

	bcopy(erx_fiasco_task(erx_fiasco_task(task)->bands.domain)->domain_record.opaque, &domain, sizeof(domain));
	return (domain);
}

/* The record of a domain row the task table just filled; no other row holds one. */
static void
task_domain_set(uint32_t task, const erx_fiasco_domain_band_t *domain)
{
	bcopy(domain, erx_fiasco_task(task)->domain_record.opaque, sizeof(*domain));
}

bool
erx_fiasco_task_live(uint32_t task)
{
	const erx_fiasco_task_t *const row = erx_backend_grow_table_at(&task_rows, task);

	return (row != NULL && row->state == ERX_FIASCO_TASK_LIVE);
}

bool
erx_fiasco_task_group_home(uint32_t record, uint32_t *task)
{
	for (uint32_t index = 0; index < erx_backend_grow_table_capacity(&task_rows); index++) {
		const erx_fiasco_task_t *const row = erx_fiasco_task(index);

		if (row->state == ERX_FIASCO_TASK_LIVE && row->group == record + 1) {
			*task = index;
			return (true);
		}
	}
	return (false);
}

const char *
erx_fiasco_task_table_init(const erx_grant_effective_t *system)
{
	const erx_share_t grant = erx_grant_effective_read(system);
	const char *reason;

	erx_slot_pool_init(&task_pairs, task_pairs_taken, 0, ERX_FIASCO_POOL_TASK_PAIRS);
	erx_slot_pool_init(&thread_pairs, thread_pairs_taken, ERX_FIASCO_POOL_TASK_PAIRS, ERX_FIASCO_POOL_THREAD_PAIRS);
	erx_backend_grow_table_init(&task_rows, sizeof(erx_fiasco_task_t), &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&task_spaces, sizeof(uint32_t), &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&task_image_slices, sizeof(uint32_t), &erx_fiasco_vm_records);
	/* Both first pages now, so a task's first create takes no table page a page count would miss. */
	if (erx_backend_grow_table_room(&task_rows, 1) != ERX_OK || erx_backend_grow_table_room(&task_spaces, 1) != ERX_OK)
		return ("memory: the pool cannot hold the task table");
	reason = erx_fiasco_object_init();
	if (reason == NULL)
		reason = erx_fiasco_gate_init();
	if (reason == NULL)
		reason = erx_fiasco_budget_init();
	if (reason != NULL)
		return (reason);
	erx_fiasco_task(ERX_FIASCO_TASK_ROOT)->state = ERX_FIASCO_TASK_LIVE;
	/* The root's row is the system domain's domain row: its own threads in the root band, the spaces it makes in the app band. */
	erx_fiasco_task(ERX_FIASCO_TASK_ROOT)->bands = (erx_fiasco_task_band_t){ .domain = ERX_FIASCO_TASK_ROOT,
	    .band = ERX_FIASCO_BAND_ROOT };
	task_domain_set(ERX_FIASCO_TASK_ROOT, &(erx_fiasco_domain_band_t){ .space_band = ERX_BAND_APP,
	    .slice_us = grant.slice_us, .run = erx_seat_run(grant.cpuset, grant.capacity_first, erx_grant_rate_mcpu(&grant)) });
	erx_fiasco_task(ERX_FIASCO_TASK_ROOT)->threads[0] = ERX_FIASCO_TASK_THREAD_STARTED;
	/* The first thread, which bootstrap started, is a worker; the service thread sits at its seat. */
	erx_fiasco_task(ERX_FIASCO_TASK_ROOT)->seat[0] = 0;
	return (task_slices_make());
}

void
erx_fiasco_task_set_archive(const erx_pack_view_t *view)
{
	task_archive = view;
}

const erx_pack_view_t *
erx_fiasco_task_archive(void)
{
	return (task_archive);
}

static uint32_t *
task_space_of(uint32_t record)
{
	return (erx_backend_grow_table_at(&task_spaces, record));
}

/*
 * The one way from a space argument to a task, stopped or not: the caller's own task for
 * its own space, which names no record, and else the task of the space record its handle
 * names, which only the space's creator holds, since no space handle passes.
 */
static uint32_t
task_named(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space)
{
	const uint32_t *const record = erx_fiasco_arg_space_record(space);

	return (record == NULL ? caller->task : *task_space_of(*record) - 1);
}

int
erx_fiasco_task_space_live(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space, uint32_t *task)
{
	*task = task_named(caller, space);
	return (erx_fiasco_task(*task)->state == ERX_FIASCO_TASK_LIVE ? ERX_OK : ERX_EINVAL);
}

/* A record that names no pair names no slot either, so a stale use is Fiasco's refusal. */
static uint64_t
pair_cap(erx_slot_pair_t pair, pair_slot_t slot)
{
	if (pair.number == 0)
		return (L4_INVALID_CAP);
	return (erx_fiasco_root_slot_cap(ERX_FIASCO_SLOT_POOL + 2u * ((uint32_t)pair.number - 1u) + slot));
}

/*
 * Gives the record's pair back and leaves the record naming none. A pair the share does
 * not hold as taken is a service that lost track of its slots: the machine ends.
 */
static void
pair_free(erx_slot_pool_t *share, erx_slot_pair_t *pair)
{
	static const char line[] = "erx: service: a free of a slot pair its share holds free\n";

	if (!erx_slot_pool_free(share, pair)) {
		erx_fiasco_end_refused(line);
	}
}

/* All of a new task's pairs, or none. */
static bool
task_pairs_take(erx_fiasco_task_pairs_t *pairs)
{
	for (uint32_t taken = 0; taken < ERX_FIASCO_TASK_PAIRS; taken++) {
		if (!erx_slot_pool_take(&task_pairs, &pairs->pair[taken])) {
			while (taken-- > 0)
				pair_free(&task_pairs, &pairs->pair[taken]);
			return (false);
		}
	}
	return (true);
}

/* Once the last object in them is deleted. */
static void
task_pairs_free(erx_fiasco_task_pairs_t *pairs)
{
	for (uint32_t pair = 0; pair < ERX_FIASCO_TASK_PAIRS; pair++)
		pair_free(&task_pairs, &pairs->pair[pair]);
}

/* The root's slot of one of a task's objects other than the root. */
static uint64_t
task_slot_cap(uint32_t task, task_slot_t slot)
{
	return (pair_cap(erx_fiasco_task(task)->pairs.pair[slot / 2], (pair_slot_t)(slot % 2)));
}

int
erx_fiasco_task_thread_pair_take(uint32_t task, uint32_t index)
{
	if (task == ERX_FIASCO_TASK_ROOT)
		return (ERX_OK);
	return (erx_slot_pool_take(&thread_pairs, &erx_fiasco_task(task)->thread_pairs[index]) ? ERX_OK : ERX_ENOMEM);
}

void
erx_fiasco_task_thread_pair_free(uint32_t task, uint32_t index)
{
	if (task != ERX_FIASCO_TASK_ROOT)
		pair_free(&thread_pairs, &erx_fiasco_task(task)->thread_pairs[index]);
}

bool
erx_fiasco_task_pool_pair_take(erx_slot_pair_t *pair)
{
	return (erx_slot_pool_take(&thread_pairs, pair));
}

void
erx_fiasco_task_pool_pair_free(erx_slot_pair_t *pair)
{
	pair_free(&thread_pairs, pair);
}

uint64_t
erx_fiasco_task_pool_pair_cap(erx_slot_pair_t pair)
{
	return (pair_cap(pair, PAIR_FIRST));
}

/* The first thread's capability is the one the kernel gave it. */
uint64_t
erx_fiasco_task_thread_cap(uint32_t task, uint32_t index)
{
	if (task != ERX_FIASCO_TASK_ROOT)
		return (pair_cap(erx_fiasco_task(task)->thread_pairs[index], PAIR_FIRST));
	return (index == 0 ? L4_BASE_THREAD_CAP : erx_fiasco_thread_cap(index));
}

uint64_t
erx_fiasco_task_semaphore_cap(uint32_t task, uint32_t index)
{
	if (task != ERX_FIASCO_TASK_ROOT)
		return (pair_cap(erx_fiasco_task(task)->thread_pairs[index], PAIR_SECOND));
	return (erx_fiasco_thread_semaphore_cap(index));
}

uint64_t
erx_fiasco_task_gate_cap(uint32_t task)
{
	return (task != ERX_FIASCO_TASK_ROOT ? task_slot_cap(task, TASK_SLOT_GATE) : erx_fiasco_service_gate());
}

uint64_t
erx_fiasco_task_lock_cap(uint32_t task, uint32_t lock)
{
	return (task != ERX_FIASCO_TASK_ROOT ? task_slot_cap(task, (task_slot_t)(TASK_SLOT_LOCKS + lock)) :
	    ERX_FIASCO_TASK_LOCK_CAP(lock));
}

void
erx_fiasco_task_thread_map(uint32_t task, uint64_t map[ERX_FIASCO_TASK_THREAD_MAP_WORDS])
{
	const erx_fiasco_task_t *const row = erx_fiasco_task(task);

	for (uint32_t word = 0; word < ERX_FIASCO_TASK_THREAD_MAP_WORDS; word++)
		map[word] = 0;
	for (uint32_t index = 0; index < ERX_FIASCO_TASK_THREADS; index++)
		if (row->threads[index] != ERX_FIASCO_TASK_THREAD_ABSENT)
			map[index / 64] |= UINT64_C(1) << (index % 64);
}

uint64_t
erx_fiasco_task_gate_slot(uint32_t task)
{
	return (task != ERX_FIASCO_TASK_ROOT ? L4_BASE_PAGER_CAP : erx_fiasco_service_gate());
}

uint64_t
erx_fiasco_task_cap(uint32_t task)
{
	return (task != ERX_FIASCO_TASK_ROOT ? task_slot_cap(task, TASK_SLOT_TASK) : L4_BASE_TASK_CAP);
}

erx_fiasco_task_kind_t
erx_fiasco_task_kind(uint32_t task)
{
	return (task != ERX_FIASCO_TASK_ROOT ? ERX_FIASCO_TASK_KIND_TASK : ERX_FIASCO_TASK_KIND_ROOT);
}

static uint64_t
task_ended_cap(uint32_t task)
{
	return (task_slot_cap(task, TASK_SLOT_ENDED));
}

void *
erx_fiasco_task_record(uint32_t task, uint32_t index)
{
	const uint64_t record = (uint64_t)(uintptr_t)erx_fiasco_thread_record(index);
	const uintptr_t window = erx_fiasco_vm_task_window(task, record & ~ERX_BACKEND_VM_PAGE_MASK);

	return (window != 0 ? (void *)(window + (uintptr_t)(record & ERX_BACKEND_VM_PAGE_MASK)) : NULL);
}

static bool
task_failed(l4_msgtag_t tag)
{
	return (l4_error(tag) < 0);
}

/* Each of the task's locks' semaphores, mapped at its fixed slot in the task. */
static bool
task_locks_make(uint32_t task)
{
	for (uint32_t lock = 0; lock < ERX_FIASCO_TASK_LOCKS; lock++)
		if (erx_fiasco_charge_semaphore(erx_fiasco_task_lock_cap(task, lock)) != ERX_OK ||
		    erx_fiasco_charge_place_lock(task, lock) != ERX_OK)
			return (false);
	return (true);
}

/*
 * Everything a task has before its first thread: its space, with the thread table's
 * UTCB area, its ended semaphore, its locks' semaphores, its gate mapped where its threads
 * call, its committed thread table and the time page. False at the first step that fails,
 * with what ran still there.
 */
static bool
task_objects_make(uint32_t task)
{
	l4_fpage_t area = l4_fpage(erx_fiasco_thread_native_slot(0), ERX_FIASCO_UTCB_AREA_ORDER, L4_FPAGE_RW);
	const uint64_t table = (uint64_t)(uintptr_t)erx_fiasco_thread_record(0);
	uint64_t reserved;

	if (erx_fiasco_charge_task(erx_fiasco_task_cap(task), area) != ERX_OK ||
	    erx_fiasco_charge_semaphore(task_ended_cap(task)) != ERX_OK || !task_locks_make(task) ||
	    erx_fiasco_charge_gate(erx_fiasco_task_gate_cap(task), erx_fiasco_service_thread(),
	    task << ERX_FIASCO_WIRE_LABEL_SHIFT) != ERX_OK ||
	    erx_fiasco_charge_place_pager(task) != ERX_OK)
		return (false);
	return (erx_fiasco_vm_body(task, ERX_BACKEND_VM_RESERVE, table, ERX_FIASCO_TASK_AREA_BYTES, ERX_VM_FIXED,
	    &reserved) == ERX_OK &&
	    erx_fiasco_vm_body(task, ERX_BACKEND_VM_COMMIT, table, ERX_FIASCO_TASK_AREA_BYTES, 0, NULL) == ERX_OK &&
	    erx_fiasco_vm_body(task, ERX_BACKEND_VM_RESERVE, ERX_FIASCO_TIME_PAGE_ADDR, ERX_PAGE_SIZE, ERX_VM_FIXED,
	    &reserved) == ERX_OK && erx_fiasco_time_page_map(task) == ERX_OK);
}

/*
 * A space is an object record of type space, which the caller's handle names, and a
 * task row, which the record names by task_spaces: the record is made, then filled by
 * task_fill_space, then the handle added, all through object.c's one create path.
 */
int
erx_fiasco_task_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_space_create_view_t *request,
    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault,
    uint64_t *space)
{
	return (task_create(caller, &(task_create_t){ .request = request, .budget = budget, .parent_space = parent,
	    .fault = fault }, space));
}

/* The launcher's create, from the root: a test task, whose fault gate may be none. */
int
erx_fiasco_task_create_test_body(const erx_fiasco_caller_t *caller, const erx_fiasco_space_create_view_t *request,
    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault,
    uint64_t *space)
{
	return (task_create(caller, &(task_create_t){ .request = request, .budget = budget, .parent_space = parent,
	    .fault = fault, .test_task = true }, space));
}

/* A domain's space: only the domain library, in the root, makes a domain row. */
int
erx_fiasco_task_create_domain_body(const erx_fiasco_caller_t *caller,
    const erx_fiasco_domain_space_create_view_t *request, const erx_fiasco_arg_budget_t *budget,
    const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault, uint64_t *space)
{
	erx_fiasco_domain_band_t domain;
	erx_fiasco_task_band_t row;

	if (erx_fiasco_band_domain(request, &row, &domain) != ERX_OK)
		return (ERX_EINVAL);
	return (task_create(caller, &(task_create_t){ .request = &request->space, .budget = budget, .bands = &row,
	    .domain = &domain, .parent_space = parent, .fault = fault }, space));
}

static int
task_create(const erx_fiasco_caller_t *from, task_create_t *create, uint64_t *space)
{
	const erx_fiasco_space_create_view_t *const request = create->request;
	const uint64_t flags = request->flags, cap_limit = request->cap_limit;
	const uint32_t caller = from->task;
	int status;

	if ((flags & ~(uint64_t)ERX_SPACE_JIT) != 0 || cap_limit < 2 ||
	    cap_limit > ERX_FIASCO_CAP_LIMIT_MAX)
		return (ERX_EINVAL);
	create->caller = caller;
	create->parent = task_named(from, create->parent_space);
	status = erx_fiasco_gate_named(create->fault, &create->gate);
	if (status != ERX_OK)
		return (status);
	/* A stopped space takes no child, so a stop's walk of the tree below it is final. */
	if (erx_fiasco_task(create->parent)->state != ERX_FIASCO_TASK_LIVE)
		return (ERX_EINVAL);
	/* The right to make code follows from the image: only the root, or a JIT space, makes a JIT space. */
	if ((flags & ERX_SPACE_JIT) != 0 && caller != ERX_FIASCO_TASK_ROOT &&
	    (erx_fiasco_task(caller)->flags & ERX_SPACE_JIT) == 0)
		return (ERX_ERIGHTS);
	return (erx_fiasco_object_create(from, ERX_KIND_NEW_SPACE, create->budget, task_fill_space, create, space));
}

/*
 * The fill of a new space record: a free task row with everything a task has before
 * its first thread, on its parent's list. On failure nothing of the task is left.
 */
static int
task_fill_space(uint32_t record, const void *argument)
{
	const task_create_t *const create = argument;
	const uint32_t domain = erx_fiasco_task(create->caller)->bands.domain;
	const erx_fiasco_domain_band_t creator = erx_fiasco_task_domain(create->caller);
	erx_fiasco_task_band_t bands = create->domain != NULL ? *create->bands : erx_fiasco_band_inherit(&creator, domain);
	erx_fiasco_task_pairs_t pairs;
	erx_fiasco_task_t *parent;
	uint32_t task = 1;

	while (task < erx_backend_grow_table_capacity(&task_rows) && erx_fiasco_task(task)->state != ERX_FIASCO_TASK_ABSENT)
		task++;
	/* A domain row names itself. */
	if (create->domain != NULL)
		bands.domain = task;
	/* A row past the capacity takes a page that stays the table's if the range table cannot open. */
	if (erx_backend_grow_table_room(&task_rows, task + 1) != ERX_OK ||
	    erx_backend_grow_table_room(&task_spaces, record + 1) != ERX_OK)
		return (ERX_ENOMEM);
	if (!task_pairs_take(&pairs))
		return (ERX_ENOMEM);
	if (!task_tables_open(task, create)) {
		task_pairs_free(&pairs);
		return (ERX_ENOMEM);
	}

	*erx_fiasco_task(task) = (erx_fiasco_task_t){ .state = ERX_FIASCO_TASK_LIVE, .flags = (uint32_t)create->request->flags,
	    .pairs = pairs, .test_task = create->test_task, .bands = bands };
	if (create->domain != NULL)
		task_domain_set(task, create->domain);
	if (!task_objects_make(task)) {
		/* No thread ever ran, so nobody waits on the ended semaphore, no status is owed, and its memory is a few pages. */
		task_unrun(task);
		task_unmake(task);
		erx_fiasco_gate_space_close(task);
		task_delete(task_ended_cap(task));
		task_pairs_free(&erx_fiasco_task(task)->pairs);
		*erx_fiasco_task(task) = (erx_fiasco_task_t){ .state = ERX_FIASCO_TASK_ABSENT };
		return (ERX_ENOMEM);
	}
	parent = erx_fiasco_task(create->parent);
	erx_fiasco_task(task)->tree = (erx_fiasco_task_tree_t){ .parent = create->parent, .sibling = parent->tree.child,
	    .space = record + 1 };
	parent->tree.child = task;
	*task_space_of(record) = task + 1;
	erx_fiasco_trace_service(ERX_TRACE_EVENT_SPACE_START, (uint64_t)task + 1, 0, 0);
	return (ERX_OK);
}

/* A new task's handle table, range table and gate space, or none of them. */
static bool
task_tables_open(uint32_t task, const task_create_t *create)
{
	/* As on erXos's kernel, the limit counts slot 0, ERX_CAP_NULL, which no entry is. */
	if (erx_fiasco_object_task_open(task, (uint32_t)create->request->cap_limit - 1) != ERX_OK)
		return (false);
	if (erx_fiasco_vm_task_open(task) != ERX_OK) {
		erx_fiasco_object_task_close(task);
		return (false);
	}
	if (erx_fiasco_gate_space_open(task, create->gate, create->request->label) != ERX_OK) {
		erx_fiasco_vm_task_close(task);
		erx_fiasco_object_task_close(task);
		return (false);
	}
	return (true);
}

#ifdef ERX_FIASCO_TEST_HOOKS
#include <stdatomic.h>

/* The bytes image maps have copied from the archive into spaces (erx_fiasco_test_image_copied). */
static _Atomic uint64_t task_copied;
#define TASK_COPIED(length)	((void)atomic_fetch_add_explicit(&task_copied, (length), memory_order_relaxed))
#else
#define TASK_COPIED(length)	((void)0)
#endif

/*
 * One segment's pages: committed read-write, filled through the window, whose rest
 * is the pool's zeroes, and then given the segment's protection. Code is cleaned and
 * invalidated through the window before any thread can run it.
 */
static bool
task_segment_load(uint32_t task, const uint8_t *image, const erx_elf_load_t *load, uint64_t base)
{
	const uint64_t start = base + load->segment.mem_offset;
	const uint64_t size = (load->segment.mem_size + ERX_BACKEND_VM_PAGE_MASK) & ~ERX_BACKEND_VM_PAGE_MASK;
	uint64_t reserved;

	if (erx_fiasco_vm_body(task, ERX_BACKEND_VM_RESERVE, start, size, ERX_VM_FIXED | ERX_VM_NOREPLACE, &reserved) != ERX_OK ||
	    erx_fiasco_vm_body(task, ERX_BACKEND_VM_COMMIT, start, size, 0, NULL) != ERX_OK)
		return (false);
	for (uint64_t done = 0; done < size; done += ERX_PAGE_SIZE) {
		const uintptr_t window = erx_fiasco_vm_task_window(task, start + done);

		if (done < load->segment.file_size) {
			const uint64_t rest = load->segment.file_size - done;
			const size_t length = rest < ERX_PAGE_SIZE ? (size_t)rest : ERX_PAGE_SIZE;

			bcopy(image + load->source_offset + done, (void *)window, length);
			TASK_COPIED(length);
		}
		if (load->segment.prot == ERX_PROT_RX)
			erx_fiasco_cache_make_coherent(window, ERX_PAGE_SIZE);
	}
	return (erx_fiasco_vm_body(task, ERX_BACKEND_VM_PROTECT, start, size, load->segment.prot, NULL) == ERX_OK);
}

/*
 * One read-only or read-execute segment of an image or program entry: the entry's own
 * pages in the archive, mapped from its slice at the segment's protection. The pack tool
 * stores an image entry's such segment whole from a page boundary, zero past its file
 * bytes, which the file check the slice's gate takes holds, and a program entry's segment
 * maps here only when its file lays it out so (erx_fiasco_vm_program_shares), so its
 * pages are the slice's from its file offset; the map refuses an offset off a page and
 * pages past the slice.
 */
static bool
task_segment_share(uint32_t task, uint32_t slice, const erx_elf_load_t *load, uint64_t base)
{
	const uint64_t start = base + load->segment.mem_offset;
	const uint64_t size = (load->segment.mem_size + ERX_BACKEND_VM_PAGE_MASK) & ~ERX_BACKEND_VM_PAGE_MASK;
	uint64_t reserved;

	return (erx_fiasco_vm_body(task, ERX_BACKEND_VM_RESERVE, start, size, ERX_VM_FIXED | ERX_VM_NOREPLACE, &reserved) ==
	    ERX_OK && erx_fiasco_vm_image_map(task, slice, start, size, load->source_offset, load->segment.prot) == ERX_OK);
}

/*
 * Every image and program entry's slice, at the root's start, before any domain is
 * admitted: the table's rows, one per archive entry, and each slice's object record take
 * their root pool pages here, so no map takes one, and the pool the root's startup check
 * reads is already short of them. A boot whose pool cannot hold them stops here. An entry
 * whose run has no page of its own gets no slice, and every map of it is refused.
 */
static const char *
task_slices_make(void)
{
	erx_pack_entry_t file;
	uint32_t slice;
	int status;

	if (task_archive == NULL)
		return (NULL);
	if (erx_backend_grow_table_room(&task_image_slices, task_archive->header.nentries) != ERX_OK)
		return ("memory: the pool cannot hold the table of entry slices");
	for (uint32_t entry = 0; entry < task_archive->header.nentries; entry++) {
		if (!erx_pack_entry_at(task_archive, entry, &file) ||
		    (file.kind != ERX_ENTRY_IMAGE && file.kind != ERX_ENTRY_PROGRAM))
			continue;
		status = erx_fiasco_slice_image(entry, &slice);
		if (status == ERX_ERANGE)
			continue;
		if (status != ERX_OK)
			return ("memory: the pool cannot hold a slice for every image and program entry");
		*(uint32_t *)erx_backend_grow_table_at(&task_image_slices, entry) = slice + 1;
	}
	return (NULL);
}

/*
 * The entry's slice, which task_slices_make made, made code for this map once the entry's
 * verdict is good (erx_fiasco_slice_code). entry names an entry of the archive, whose rows
 * task_slices_make made room for; no row, or a row of 0, is an entry with no slice.
 */
static int
task_image_slice(uint32_t entry, erx_entry_kind_t kind, uint32_t *slice)
{
	const uint32_t *const row = erx_backend_grow_table_at(&task_image_slices, entry);

	if (row == NULL || *row == 0)
		return (ERX_EINVAL);
	*slice = *row - 1;
	return (erx_fiasco_slice_code(entry, kind, *slice));
}

/*
 * The archive index a map names. A slice, which admission reached through an entry holding
 * MAP, names its run of entries, and entry counts from the run's first, ERX_ERANGE past its
 * last; another memory object is ERX_ETYPE. The root alone may name ERX_CAP_NULL, the whole
 * archive, and then entry is the archive's own index: how the domain library maps a
 * runtime's image entry, which no slice may hold. ERX_CAP_NULL from any other task is
 * ERX_EINVAL.
 */
static int
task_image_entry(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_memory_t *image, uint64_t entry,
    uint32_t *index)
{
	const uint32_t *const slice = erx_fiasco_arg_memory_record(image);
	uint32_t first, count;
	int status;

	if (slice == NULL) {
		if (!erx_fiasco_caller_root(caller) || entry > UINT32_MAX)
			return (ERX_EINVAL);
		*index = (uint32_t)entry;
		return (ERX_OK);
	}
	status = erx_fiasco_vm_slice_entries(*slice, &first, &count);
	if (status != ERX_OK)
		return (status);
	if (entry >= count)
		return (ERX_ERANGE);
	/* The slice's run lies inside the archive, so first + entry does not wrap. */
	*index = first + (uint32_t)entry;
	return (ERX_OK);
}

/*
 * Loads an entry of the image into a space the caller created: any task's call, as a
 * session starts a program from its release's slice. An entry loads in either of its
 * two forms: an image entry (a domain's runtime) by the manifest the pack tool wrote,
 * through erx_image_plan, or a program entry, an ELF executable (the test
 * launcher's and a session's programs), through erx_elf_plan; any other entry is refused. Only a program linked at
 * fixed addresses can load, as there is no relocation here. Either entry is read only
 * once its file has a good verdict, which its slice's gate takes (erx_fiasco_slice_code). An image entry's
 * read-only and read-execute segments, and a program entry's that its file lays out on
 * pages of their own (erx_fiasco_vm_program_shares), are the entry's slice's pages,
 * shared by every space that runs it and writable by none; every other segment is
 * copied into the space, each space its own.
 */
int
erx_fiasco_task_image_map_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space,
    const erx_fiasco_arg_memory_t *image, uint64_t entry, uint64_t *start)
{
	erx_pack_entry_t file;
	erx_elf_error_t error;
	const uint8_t *bytes;
	uint32_t task, index, slice = 0;
	bool planned;
	int status;

	status = erx_fiasco_task_space_live(caller, space, &task);
	if (status == ERX_OK)
		status = task_image_entry(caller, image, entry, &index);
	if (status != ERX_OK)
		return (status);
	/* Only an image or a program maps as code: a file of data never runs, whatever its bytes. */
	if (task == caller->task || task_archive == NULL || !erx_pack_entry_at(task_archive, index, &file) ||
	    (file.kind != ERX_ENTRY_IMAGE && file.kind != ERX_ENTRY_PROGRAM))
		return (ERX_EINVAL);
	bytes = task_archive->bytes + file.data_off;
	/* Nothing reads the file before its verdict is good. */
	status = task_image_slice(index, file.kind, &slice);
	if (status != ERX_OK)
		return (status);
	planned = file.kind == ERX_ENTRY_IMAGE ? erx_image_plan(bytes, (size_t)file.data_size, &task_plan, &error) :
	    erx_elf_plan(bytes, (size_t)file.data_size, UINT64_MAX, &task_plan, &error);
	if (!planned || (task_plan.flags & ERX_IMAGE_FIXED) == 0)
		return (ERX_EINVAL);
	for (uint32_t step = 0; step < task_plan.nloads; step++) {
		const erx_elf_load_t *const load = &task_plan.loads[step];
		const bool shared = file.kind == ERX_ENTRY_IMAGE ? load->segment.prot != ERX_PROT_RW :
		    erx_fiasco_vm_program_shares(load, bytes, file.data_size);
		bool loaded;

		if (shared)
			loaded = task_segment_share(task, slice, load, task_plan.fixed_base);
		else
			loaded = task_segment_load(task, bytes, load, task_plan.fixed_base);
		if (!loaded)
			return (ERX_ENOMEM);
	}
	*start = task_plan.fixed_base + task_plan.entry;
	return (ERX_OK);
}

/*
 * One kernel call deletes at most what its message holds: the operation word and the map
 * mask, then one flexpage per object.
 */
#define CAPS_DELETE_BATCH	(L4_UTCB_GENERIC_DATA_SIZE - 2u)

void
erx_fiasco_caps_delete(const uint64_t *caps, size_t count)
{
	static const char line[] = "erx: service: the kernel refused a deletion\n";
	l4_fpage_t fpages[CAPS_DELETE_BATCH];

	for (size_t done = 0; done < count;) {
		const size_t batch = count - done < CAPS_DELETE_BATCH ? count - done : CAPS_DELETE_BATCH;

		for (size_t item = 0; item < batch; item++)
			fpages[item] = l4_obj_fpage(caps[done + item], 0, L4_CAP_FPAGE_RWSD);
		if (task_failed(l4_task_unmap_batch(L4_BASE_TASK_CAP, fpages, (unsigned)batch, L4_FP_DELETE_OBJ)))
			erx_fiasco_end_refused(line);
		done += batch;
	}
}

static void
task_delete(uint64_t cap)
{
	erx_fiasco_caps_delete(&cap, 1);
}

/*
 * Step 1 of the design: nothing of the task runs again. Its threads go first, newest first,
 * and only once every one is dead its semaphores and gate: Fiasco's unmap removes all of a
 * call's capabilities before it kills that call's threads, so a thread still running on
 * another CPU would otherwise find its pager gate gone and fault. Each half takes as few
 * calls as erx_fiasco_caps_delete needs, so a stop waits for a grace period per batch, not
 * per object. Deleting a thread leaves its slots empty and its IPC gone, so a thread blocked
 * on the gate is no request any more. Deleting what a failed create never made is a no-op to
 * the kernel. A group goes with its home, whose threads are gone. Every IRQ object bound to
 * one of its threads is detached before any of them goes.
 */
static void
task_unrun(uint32_t task)
{
	const erx_fiasco_task_t *const row = erx_fiasco_task(task);
	uint64_t caps[ERX_FIASCO_TASK_THREADS + 1 + ERX_FIASCO_TASK_LOCKS];
	size_t count = 0;

	erx_fiasco_irq_task_gone(task);
	for (uint32_t index = ERX_FIASCO_TASK_THREADS; index-- > 0;)
		if (row->threads[index] != ERX_FIASCO_TASK_THREAD_ABSENT)
			caps[count++] = erx_fiasco_task_thread_cap(task, index);
	erx_fiasco_caps_delete(caps, count);
	count = 0;
	for (uint32_t index = ERX_FIASCO_TASK_THREADS; index-- > 0;)
		if (row->threads[index] != ERX_FIASCO_TASK_THREAD_ABSENT)
			caps[count++] = erx_fiasco_task_semaphore_cap(task, index);
	for (uint32_t lock = 0; lock < ERX_FIASCO_TASK_LOCKS; lock++)
		caps[count++] = erx_fiasco_task_lock_cap(task, lock);
	caps[count++] = erx_fiasco_task_gate_cap(task);
	erx_fiasco_caps_delete(caps, count);
	for (uint32_t index = 0; index < ERX_FIASCO_TASK_THREADS; index++)
		if (row->threads[index] != ERX_FIASCO_TASK_THREAD_ABSENT)
			erx_fiasco_task_thread_pair_free(task, index);
	erx_fiasco_gate_task_gone(task);
	if (row->group != 0)
		erx_fiasco_object_end(row->group - 1);
}

/*
 * Step 3: the task object, which unmaps whatever its range table still holds, then the
 * table and the handle table. The object close only marks what it frees and what the
 * task created, so no space or budget ends here.
 */
static void
task_unmake(uint32_t task)
{
	task_delete(erx_fiasco_task_cap(task));
	erx_fiasco_vm_task_close(task);
	erx_fiasco_object_task_close(task);
}

/*
 * One live task's stop, by the task stopper: step 1, then the row is stopping and keeps
 * only what the teardown needs, its place in the tree, the status, the stopper and its
 * place among the stops, and its count of refusals, which the root may read until the join.
 */
static void
task_stop(uint32_t task, uint32_t stopper, int64_t status)
{
	erx_fiasco_task_t *const row = erx_fiasco_task(task);
	erx_fiasco_task_pairs_t pairs;
	erx_fiasco_task_tree_t tree;
	uint64_t refused;

	task_unrun(task);
	tree = row->tree;
	pairs = row->pairs;
	refused = atomic_load_explicit(&row->refused, memory_order_relaxed);
	task_stops++;
	*row = (erx_fiasco_task_t){ .state = ERX_FIASCO_TASK_STOPPING, .tree = tree, .pairs = pairs, .status = status,
	    .stopper = stopper, .stop_order = task_stops, .refused = refused };
}

/*
 * Steps 3 and 4 for a stopping task whose memory is back: its objects go, the row keeps
 * its status and its place in the tree until its deletion, the exit record goes to the
 * space's fault gate, and the ended semaphore's up lets the root's join go.
 */
static void
task_finish(uint32_t task)
{
	erx_fiasco_task_t *const row = erx_fiasco_task(task);
	const erx_fiasco_task_tree_t tree = row->tree;
	const erx_fiasco_task_pairs_t pairs = row->pairs;
	const uint32_t stopper = row->stopper;
	const int64_t status = row->status;
	const uint64_t refused = atomic_load_explicit(&row->refused, memory_order_relaxed);

	task_unmake(task);
	*row = (erx_fiasco_task_t){ .state = ERX_FIASCO_TASK_ENDED, .tree = tree, .pairs = pairs, .status = status,
	    .refused = refused };
	erx_fiasco_gate_exit(task, stopper, status);
	erx_fiasco_trace_service(ERX_TRACE_EVENT_SPACE_END, (uint64_t)task + 1, (uint64_t)status, 0);
	(void)l4_semaphore_up(task_ended_cap(task));
}

/* Whether the task is top or lies below it in the tree. The root is every task's ancestor. */
static bool
task_within(uint32_t task, uint32_t top)
{
	if (top == ERX_FIASCO_TASK_ROOT)
		return (true);
	while (task != top && task != ERX_FIASCO_TASK_ROOT)
		task = erx_fiasco_task(task)->tree.parent;
	return (task == top);
}

/*
 * The stopping task within top's tree that stopped first, if any. A task stops after
 * every space below it, so the first of a tree has no stopping child.
 */
static bool
task_first_stopping(uint32_t top, uint32_t *first)
{
	bool found = false;

	for (uint32_t task = 1; task < erx_backend_grow_table_capacity(&task_rows); task++) {
		const erx_fiasco_task_t *const row = erx_fiasco_task(task);

		if (row->state != ERX_FIASCO_TASK_STOPPING || !task_within(task, top))
			continue;
		if (!found || row->stop_order < erx_fiasco_task(*first)->stop_order)
			*first = task;
		found = true;
	}
	return (found);
}

/* One piece of the stopping task's teardown: the next piece of its memory, or its end once that is back. */
static void
task_teardown_piece(uint32_t task)
{
	if (!erx_fiasco_vm_task_shed(task))
		task_finish(task);
}

bool
erx_fiasco_task_teardown_pending(void)
{
	uint32_t task;

	return (task_first_stopping(ERX_FIASCO_TASK_ROOT, &task));
}

void
erx_fiasco_task_teardown_step(void)
{
	uint32_t task;

	if (task_first_stopping(ERX_FIASCO_TASK_ROOT, &task))
		task_teardown_piece(task);
}

/*
 * The teardown of the stopping task and of every space below it, which stopped before
 * it, until the task has ended. Stops elsewhere in the tree wait for the loop.
 */
static void
task_settle(uint32_t task)
{
	uint32_t first;

	while (task_first_stopping(task, &first))
		task_teardown_piece(first);
}

/* The first live child on the task's list, or 0 when it has none. */
static uint32_t
task_live_child(uint32_t task)
{
	uint32_t child = erx_fiasco_task(task)->tree.child;

	while (child != 0 && erx_fiasco_task(child)->state != ERX_FIASCO_TASK_LIVE)
		child = erx_fiasco_task(child)->tree.sibling;
	return (child);
}

/*
 * A stop: the live task and every live space below it stop, children first, each
 * child with ERX_EXIT_PARENT and the same stopper (docs/design-fiasco.md, "Task
 * exit"). The walk goes down to a live space with no live child, stops it, and goes
 * back up to its parent; a stopped space is never live again and takes no child, so
 * each step stops one space, the walk is iterative whatever the tree's depth, and a
 * child stops before its parent, so its teardown, which follows the order of the stops,
 * finishes first and its exit record is posted before its parent's.
 *
 * No task_stop deletes a space or ends a budget, so every row the walk reads stands
 * until it returns.
 */
static void
task_stop_tree(uint32_t task, uint32_t stopper, int64_t status)
{
	uint32_t at = task;

	for (;;) {
		const uint32_t child = task_live_child(at);

		if (child != 0) {
			at = child;
			continue;
		}
		task_stop(at, stopper, at == task ? status : ERX_EXIT_PARENT);
		if (at == task)
			return;
		at = erx_fiasco_task(at)->tree.parent;
	}
}

/*
 * One stopped task's deletion, once it has no child: its unread records withdrawn,
 * its ended semaphore and its row gone, off its parent's list, and its space record
 * ended, so every handle to it answers ERX_ESTALE.
 */
static void
task_remove(uint32_t task)
{
	erx_fiasco_task_t *const row = erx_fiasco_task(task);
	const uint32_t record = row->tree.space, first = row->tree.first;
	uint32_t *link = &erx_fiasco_task(row->tree.parent)->tree.child;

	while (*link != task)
		link = &erx_fiasco_task(*link)->tree.sibling;
	*link = row->tree.sibling;
	erx_fiasco_gate_space_close(task);
	task_delete(task_ended_cap(task));
	/* The ended semaphore was the last object in the task's pairs. */
	task_pairs_free(&row->pairs);
	*row = (erx_fiasco_task_t){ .state = ERX_FIASCO_TASK_ABSENT };
	/* Each cleared first, so the record's end finds no space or thread left to release. */
	if (record != 0) {
		*task_space_of(record - 1) = 0;
		erx_fiasco_object_end(record - 1);
	}
	if (first != 0) {
		*task_space_of(first - 1) = 0;
		erx_fiasco_object_end(first - 1);
	}
}

int
erx_fiasco_task_first_fill(uint32_t record, const void *task)
{
	const uint32_t named = *(const uint32_t *)task;

	if (erx_backend_grow_table_room(&task_spaces, record + 1) != ERX_OK)
		return (ERX_ENOMEM);
	*task_space_of(record) = named + 1;
	erx_fiasco_task(named)->tree.first = record + 1;
	return (ERX_OK);
}

uint32_t
erx_fiasco_task_first_task(uint32_t record)
{
	return (*task_space_of(record) - 1);
}

bool
erx_fiasco_task_first_started(uint32_t record)
{
	const uint32_t task = *task_space_of(record);

	return (task != 0 && erx_fiasco_task(task - 1)->threads[0] == ERX_FIASCO_TASK_THREAD_STARTED);
}

void
erx_fiasco_task_first_release(uint32_t record)
{
	uint32_t *const of = task_space_of(record);
	uint32_t task;

	if (*of == 0)
		return;
	task = *of - 1;
	*of = 0;
	erx_fiasco_task(task)->tree.first = 0;
	if (erx_fiasco_task(task)->state == ERX_FIASCO_TASK_LIVE &&
	    erx_fiasco_task(task)->threads[0] == ERX_FIASCO_TASK_THREAD_CREATED)
		erx_fiasco_thread_delete(task, 0);
}

/*
 * A stopped task's deletion with every space below it, which a stop has ended too:
 * children first, by the same walk as a stop's, each removal taking one off the tree.
 */
static void
task_delete_tree(uint32_t task)
{
	uint32_t at = task;

	for (;;) {
		const uint32_t child = erx_fiasco_task(at)->tree.child;
		const uint32_t parent = erx_fiasco_task(at)->tree.parent;

		if (child != 0) {
			at = child;
			continue;
		}
		task_remove(at);
		if (at == task)
			return;
		at = parent;
	}
}

void
erx_fiasco_task_space_release(uint32_t record)
{
	uint32_t *const space = task_space_of(record);
	uint32_t task;

	if (*space == 0)
		return;
	task = *space - 1;
	*space = 0;
	erx_fiasco_task(task)->tree.space = 0;
	/* The exit record this posts is withdrawn at once by the deletion: nothing reads a released space's end. */
	if (erx_fiasco_task(task)->state == ERX_FIASCO_TASK_LIVE)
		task_stop_tree(task, task, ERX_EXIT_RELEASED);
	/* So a budget's end returns its guarantee only with the pages, and no stopping row is deleted. */
	task_settle(task);
	task_delete_tree(task);
}

/*
 * A task stops itself or a space it created; the root's own stop is the machine's end.
 * A stopped space stays stopped with its first status. The kernel's own statuses are
 * refused, so a record that carries one was written by the backend. A task that stops
 * itself is answered too: its thread is deleted, so the answer only empties the
 * service's reply slot.
 */
int
erx_fiasco_task_stop_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space, int64_t status)
{
	const uint32_t task = task_named(caller, space);

	if (status == ERX_EXIT_PARENT || status == ERX_EXIT_RELEASED || status == ERX_EXIT_NOTHREAD)
		return (ERX_EINVAL);
	if (task == ERX_FIASCO_TASK_ROOT) {
		/* The root's halt outside an ordered shutdown: its record carries the exit. */
		const erx_fault_t exit = { .kind = ERX_FAULT_EXIT, .status = status };

		erx_fiasco_end(ERX_FIASCO_END_STOP, &exit);
	}
	if (erx_fiasco_task(task)->state == ERX_FIASCO_TASK_LIVE)
		task_stop_tree(task, caller->task, status);
	return (ERX_OK);
}

int
erx_fiasco_task_join_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space,
    int64_t *status, uint64_t *ended)
{
	const uint32_t named = task_named(caller, space);

	if (named == caller->task)
		return (ERX_EINVAL);
	if (erx_fiasco_task(named)->state != ERX_FIASCO_TASK_ENDED) {
		*ended = task_ended_cap(named);
		return (ERX_EBUSY);
	}
	*status = erx_fiasco_task(named)->status;
	task_delete_tree(named);
	/* The deletion ended the space's record and left its entry stale; the close of that entry frees it. */
	return (erx_fiasco_object_space_close(caller, space));
}

int
erx_fiasco_task_mem_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_create_view_t *request,
    const erx_fiasco_arg_budget_t *budget, uint64_t *mem)
{
	if ((request->flags & ~(uint64_t)ERX_MEM_JIT) != 0 || request->size == 0 ||
	    (request->size & ERX_BACKEND_VM_PAGE_MASK) != 0)
		return (ERX_EINVAL);
	if ((request->flags & ERX_MEM_JIT) != 0 && (erx_fiasco_task(caller->task)->flags & ERX_SPACE_JIT) == 0)
		return (ERX_ERIGHTS);
	return (erx_fiasco_object_create(caller, (request->flags & ERX_MEM_JIT) != 0 ? ERX_KIND_JIT_MEMORY :
	    ERX_KIND_SHARED_MEMORY, budget, task_fill_pages, request, mem));
}

static int
task_fill_pages(uint32_t object, const void *request)
{
	const erx_fiasco_mem_create_view_t *const pages = request;

	return (erx_fiasco_vm_object_create(object, pages->size, (pages->flags & ERX_MEM_JIT) != 0));
}

int
erx_fiasco_task_mem_paged_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_create_view_t *request,
    const erx_fiasco_arg_budget_t *budget, uint64_t *mem)
{
	const int status = erx_fiasco_vm_paged_rule(request->flags, request->size, erx_fiasco_caller_root(caller));

	if (status != ERX_OK)
		return (status);
	return (erx_fiasco_object_create(caller, (request->flags & ERX_MEM_CODE) != 0 ? ERX_KIND_PAGED_CODE_MEMORY :
	    ERX_KIND_PAGED_MEMORY, budget, task_fill_paged, request, mem));
}

static int
task_fill_paged(uint32_t object, const void *request)
{
	const erx_fiasco_mem_create_view_t *const paged = request;

	return (erx_fiasco_vm_paged_create(object, paged->size, (paged->flags & ERX_MEM_CODE) != 0));
}

/* A child's request and its parent's record, which the fill reads. */
typedef struct task_child {
	const erx_fiasco_mem_child_view_t	*request;
	uint32_t				parent;
} task_child_t;

int
erx_fiasco_task_mem_child_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_child_view_t *request,
    const erx_fiasco_arg_memory_t *parent, const erx_fiasco_arg_budget_t *budget, uint64_t *mem)
{
	const task_child_t child = { .request = request, .parent = *erx_fiasco_arg_memory_record(parent) };

	return (erx_fiasco_object_create(caller, ERX_KIND_COW_CHILD, budget, task_fill_child, &child, mem));
}

static int
task_fill_child(uint32_t object, const void *request)
{
	const task_child_t *const child = request;

	return (erx_fiasco_vm_child_create(object, child->parent, child->request->offset, child->request->size));
}

int
erx_fiasco_task_mem_seal_body(const erx_fiasco_arg_memory_t *mem)
{
	return (erx_fiasco_vm_object_seal(*erx_fiasco_arg_memory_record(mem)));
}

static int
task_fill_physical(uint32_t object, const void *request)
{
	const erx_fiasco_mem_physical_view_t *const physical = request;

	return (erx_fiasco_vm_physical_create(object, physical->base, physical->size));
}

static int
task_fill_contiguous(uint32_t object, const void *request)
{
	const erx_fiasco_mem_contiguous_view_t *const contiguous = request;

	return (erx_fiasco_vm_contiguous_create(object, contiguous->size, contiguous->cpu, contiguous->bus,
	    contiguous->last));
}

/*
 * Device memory, a physical object or a contiguous run, comes from the root only
 * (docs/design-fiasco.md, "The call table"): both members are `caller root` on the wire,
 * so the dispatch has refused any other task before its request is read. The root's own
 * drivers make theirs, and the domain library makes every other holder's and passes it.
 */
int
erx_fiasco_task_mem_physical_body(const erx_fiasco_caller_t *caller, const erx_fiasco_mem_physical_view_t *request,
    const erx_fiasco_arg_budget_t *budget, uint64_t *mem)
{
	int status;

	status = request->attr > UINT32_MAX ? ERX_EINVAL :
	    erx_backend_physical_check(request->base, request->size, (uint32_t)request->attr);
	if (status != ERX_OK)
		return (status);
	return (erx_fiasco_object_create(caller, ERX_KIND_PHYSICAL_MEMORY, budget, task_fill_physical, request, mem));
}

int
erx_fiasco_task_mem_contiguous_body(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_contiguous_view_t *request, const erx_fiasco_arg_budget_t *budget, uint64_t *mem)
{
	int status;

	status = erx_backend_contiguous_check(request->size);
	if (status == ERX_OK)
		status = erx_backend_dma_range_check(request->cpu, request->bus, request->last);
	if (status != ERX_OK)
		return (status);
	return (erx_fiasco_object_create(caller, ERX_KIND_CONTIGUOUS_MEMORY, budget, task_fill_contiguous, request, mem));
}

/*
 * A memory object, admitted through an entry holding MAP, into the caller's own space or
 * one it created. The rights prot needs beyond MAP follow a value of the request, so they
 * are this body's rule over the admitted rights (erx_fiasco_vm_map_rights): ERX_ERIGHTS
 * without them.
 */
int
erx_fiasco_task_vm_map_body(const erx_fiasco_caller_t *caller, const erx_fiasco_vm_map_view_t *request,
    const erx_fiasco_arg_space_t *space, const erx_fiasco_arg_memory_t *mem)
{
	uint32_t needed, target;
	int status;

	if (request->prot > UINT32_MAX)
		return (ERX_EINVAL);
	needed = erx_fiasco_vm_map_rights((uint32_t)request->prot);
	if ((erx_fiasco_arg_rights(mem) & needed) != needed)
		return (ERX_ERIGHTS);
	status = erx_fiasco_task_space_live(caller, space, &target);
	if (status == ERX_OK)
		status = erx_fiasco_vm_object_map(target, *erx_fiasco_arg_memory_record(mem), request->addr, request->size,
		    request->offset, (uint32_t)request->prot);
	return (status);
}

int
erx_fiasco_task_mem_dma_body(const erx_fiasco_arg_memory_t *mem, uint64_t offset, uint64_t *addr)
{
	return (erx_fiasco_vm_object_dma_addr(*erx_fiasco_arg_memory_record(mem), offset, addr));
}

void
erx_fiasco_task_fault(uint32_t task, const erx_fault_t *fault)
{
	if (erx_fiasco_gate_fault(task, fault))
		return;
	erx_fiasco_task_crash_write(fault);
	task_stop_tree(task, task, ERX_FIASCO_TASK_STATUS_FAULT);
}

#ifdef ERX_FIASCO_TEST_HOOKS
#include <stdbool.h>

/* Every byte the service's image maps copied: what a counting test of a start reads. */
uint64_t
erx_fiasco_test_image_copied(void)
{
	return (atomic_load_explicit(&task_copied, memory_order_relaxed));
}

/*
 * Whether both slots of every pair the pool holds free read as gone: no pair is free
 * while Fiasco still holds an object in it. Call it only while no request runs: it reads
 * the service's pool.
 */
bool
erx_fiasco_test_pool_slots_gone(void)
{
	for (uint32_t index = 0; index < ERX_FIASCO_POOL_PAIRS; index++) {
		const erx_slot_pair_t pair = { .number = (uint16_t)(index + 1) };

		if (!erx_slot_pool_taken(&task_pairs, pair) && !erx_slot_pool_taken(&thread_pairs, pair) &&
		    (l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, pair_cap(pair, PAIR_FIRST))) != 0 ||
		    l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, pair_cap(pair, PAIR_SECOND))) != 0))
			return (false);
	}
	return (true);
}

/*
 * The free pairs of both shares. A read while a request runs sees a count some body left,
 * so a case waiting for a count to settle reads it again.
 */
uint32_t
erx_fiasco_test_pool_free(void)
{
	return (erx_slot_pool_free_count(&task_pairs) + erx_slot_pool_free_count(&thread_pairs));
}
#endif
