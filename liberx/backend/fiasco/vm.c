/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The effects under vm_table.c and page_pool.c: taking sigma0's memory, and the
 * root mapping window pages into a task at the addresses its range table names.
 * Every decision is in those cores.
 *
 * The window maps all RAM, read, write and execute, as sigma0 gives it, and is
 * never unmapped: it is where a page lives, and a task's mapping of the page is
 * the window's child, so unmapping that child leaves the page and its contents
 * alone. The root is always the sender, and for its own memory the receiver too.
 *
 * Every table shares one page index, keyed by address and label. A label names one
 * table, a task's or an object's, and is below ERX_PAGE_SIZE, so live tasks and
 * objects together hold at most that many; the label map says which task's space a
 * task table's label is. A shared object is a table of its own over offsets, so it
 * owns its pages as a task does, comes from the pool and goes back with no second way
 * to hold a page. An object's table is kept by its object record's index (object.c),
 * which alone says whether the object lives.
 *
 * A mapping is a record in the task's table (vm_table.c) naming the object's record
 * index; object.c counts them, so an object without a handle lives while one remains.
 *
 * A physical, contiguous or slice object is a table over a run (vm_table.h): pages that
 * lie in order outside the pool, a device's registers in the device window, a run of the
 * contiguous pool or the archive's pages, each at the run's start plus its offset. Such a
 * table holds no index entry and no label, and never takes or gives a page, so no way of
 * ending an object can put a run's page on the free list. Each physical object maps its
 * registers at a fresh range of the device window, which goes back when the object ends,
 * once the root has unmapped it from every space.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <l4/sigma0/sigma0.h>
#include <l4/sys/consts.h>
#include <l4/sys/err.h>
#include <l4/sys/task.h>
#include <l4/sys/utcb.h>

#include "erx/abi.h"
#include "liberx/backend/core/mem.h"
#include "liberx/backend/fiasco/cache.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/page_pool.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_device_impl.h"
#include "liberx/backend/fiasco/vm_impl.h"
#include "liberx/backend/fiasco/vm_records_impl.h"
#include "liberx/backend/fiasco/vm_rules.h"
#include "liberx/backend/core/vm_table.h"

/* The backend's address layout: above all RAM, and below 2^39, Fiasco's user limit here. */
#define VM_WINDOW_BASE	UINT64_C(0x1000000000)
#define VM_AREA_END	UINT64_C(0x8000000000)
/*
 * Below the window and above all RAM: the device window, where the root maps device
 * registers, and above it the contiguous pool, one flexpage of the order the manifest's
 * devices ask for (erx_fiasco_contig_order). The pool starts at a place aligned to the
 * largest order, so a flexpage of any smaller one is naturally aligned there too. The
 * device window's first pages are the root's own, which it maps once and keeps for its
 * life (erx_fiasco_vm_device_page), some before the pool exists; the rest, up to the
 * root's UTCB area (ERX_FIASCO_UTCB_AREA), is where each physical object's registers are
 * mapped (erx_fiasco_device_window_t). The UTCB area lies below the contiguous pool.
 */
#define VM_DEVICE_BASE		UINT64_C(0xE00000000)
#define VM_ROOT_DEVICE_PAGES	16u
#define VM_DEVICE_OBJECTS_BASE	(VM_DEVICE_BASE + ((uint64_t)VM_ROOT_DEVICE_PAGES << L4_PAGESHIFT))
#define VM_CONTIG_BASE		(VM_WINDOW_BASE - (UINT64_C(1) << ERX_FIASCO_CONTIG_ORDER_MAX))
/*
 * A teardown piece's pages: 2 MiB, one flexpage where it is aligned, whose walk of the
 * page index and of the task's page tables is the longest any other call waits behind.
 */
#define VM_SHED_PAGES	512u
/* The window's two grains: sigma0 gives 2 MiB until refused, then 4 KiB until refused. */
#define VM_SUPERPAGE_ORDER	21u
/* An object's offsets, as addresses of its own table: page zero stays an empty key. */
#define VM_OBJECT_AREA_START	((uint64_t)ERX_PAGE_SIZE)
#define VM_OBJECT_AREA_END	(VM_AREA_END - ERX_FIASCO_AREA_START)
/* The page index's labels, which a page address's low bits hold: the ABI's fiasco_page_labels, one a byte of a page. */
#define VM_LABELS	((uint32_t)ERX_FIASCO_PAGE_LABELS)
/* What the label map holds for a free label, and for an object's; a task's is its index plus one. */
#define VM_LABEL_FREE	0u
#define VM_LABEL_OBJECT	UINT32_MAX

_Static_assert(VM_WINDOW_BASE % (UINT64_C(1) << VM_SUPERPAGE_ORDER) == 0,
    "the window starts on a superpage");
_Static_assert(ERX_FIASCO_CONTIG_PAGES == UINT64_C(1) << (ERX_FIASCO_CONTIG_ORDER_MAX - L4_PAGESHIFT) &&
    ERX_FIASCO_CONTIG_ORDER_MIN >= L4_PAGESHIFT && ERX_FIASCO_CONTIG_ORDER_MIN <= ERX_FIASCO_CONTIG_ORDER_MAX,
    "the largest contiguous pool is one flexpage of whole pages");
_Static_assert(VM_CONTIG_BASE % (UINT64_C(1) << ERX_FIASCO_CONTIG_ORDER_MAX) == 0 &&
    VM_DEVICE_OBJECTS_BASE < ERX_FIASCO_UTCB_AREA &&
    ERX_FIASCO_UTCB_AREA + (UINT64_C(1) << ERX_FIASCO_UTCB_AREA_ORDER) <= VM_CONTIG_BASE,
    "the largest contiguous pool is aligned to its size, between the device window and the window");
_Static_assert(ERX_MEM_CONTIGUOUS_MAX <= (uint64_t)ERX_FIASCO_CONTIG_PAGES << L4_PAGESHIFT,
    "the largest contiguous object fits the pool");
_Static_assert(ERX_FIASCO_KIP_WINDOW % ERX_PAGE_SIZE == 0 && ERX_FIASCO_KIP_WINDOW + ERX_PAGE_SIZE <= VM_DEVICE_BASE,
    "the kernel information page's window is a page below the device window");

typedef struct vm_object {
	erx_fiasco_vm_traits_t	traits;		/* what vm_rules.c decides by */
	uint64_t		device_base;	/* ERX_FIASCO_VM_CONTIGUOUS: offset 0's device address */
	uint32_t		slice_first;	/* ERX_FIASCO_VM_SLICE: its first archive entry */
	uint32_t		slice_count;	/* ERX_FIASCO_VM_SLICE: how many entries it holds */
	uint64_t		size;
	erx_backend_vm_table_t	table;
} vm_object_t;

typedef struct vm_task {
	erx_backend_vm_table_t	table;
} vm_task_t;

_Static_assert(sizeof(vm_task_t) <= ERX_PAGE_SIZE, "a task's record fits a page of its table");
_Static_assert(sizeof(vm_object_t) <= ERX_PAGE_SIZE, "an object's record fits a page of its table");

static unsigned	fpage_rights(uint32_t);
static int	vm_map(uint32_t, uintptr_t, uint64_t, uint32_t);
static void	vm_raise(uint32_t, uintptr_t, uint64_t, uint32_t);
static void	vm_unmap(uint32_t, uint64_t, uint64_t, uint32_t);
static void	vm_unmap_range(l4_cap_idx_t, uint64_t, uint64_t, unsigned);
static int	vm_no_map(uint32_t, uintptr_t, uint64_t, uint32_t);
static void	vm_no_raise(uint32_t, uintptr_t, uint64_t, uint32_t);
static void	vm_no_unmap(uint32_t, uint64_t, uint64_t, uint32_t);
static uintptr_t vm_take(uint64_t);
static void	vm_give(uintptr_t, uint64_t);
static void	vm_unmapped(uint32_t);
static uint64_t	window_grow(uint64_t, unsigned);
static uintptr_t vm_record_take(void);
static void	vm_record_give(uintptr_t);
static uint32_t	vm_label_take(uint32_t);
static void	vm_label_put(uint32_t);
static vm_task_t *vm_task(uint32_t);
static vm_object_t *vm_object(uint32_t);
static uint32_t	vm_label_task(uint32_t);
static _Noreturn void vm_refused(const char *);
static int	device_map(uint64_t, uint64_t, uint64_t);
static int	object_map(uint32_t, uint32_t, uint64_t, uint64_t, uint64_t, uint32_t);
static int	object_copy(uint32_t, uint64_t, uint32_t, uint64_t, uint64_t, uint64_t *);

const erx_backend_grow_pages_t erx_fiasco_vm_records = { .take = vm_record_take, .give = vm_record_give };

static const erx_backend_vm_effects_t vm_effects = { .map = vm_map, .raise = vm_raise, .unmap = vm_unmap, .take = vm_take,
    .give = vm_give, .free_pages = erx_fiasco_vm_free_pages, .unmapped = vm_unmapped };
/* For a table no space sees: an object's, a task's whose mappings went with it, or a piece a shed has unmapped. */
static const erx_backend_vm_effects_t vm_no_effects = { .map = vm_no_map, .raise = vm_no_raise, .unmap = vm_no_unmap, .take = vm_take,
    .give = vm_give, .free_pages = erx_fiasco_vm_free_pages, .unmapped = vm_unmapped };
static erx_fiasco_contig_t vm_contig;
static uint64_t vm_contig_physical;
/* The root's own device pages mapped, from the device window's first. */
static uint32_t vm_root_device_pages;
static erx_fiasco_device_window_t vm_device_window;
/* Each task's record, by its index. */
static erx_backend_grow_table_t vm_tasks;
/* Each memory object's pages, by its object record's index. */
static erx_backend_grow_table_t vm_objects;
/* By label: VM_LABEL_FREE, VM_LABEL_OBJECT, or the task index plus one of the task whose range table it is. */
static uint32_t vm_label_map[VM_LABELS];
static erx_backend_vm_page_t *vm_index;
static size_t vm_index_slots;
static erx_fiasco_pool_t vm_pool;

static uintptr_t
vm_take(uint64_t addr)
{
	(void)addr;
	return (erx_fiasco_pool_take(&vm_pool));
}

static void
vm_give(uintptr_t window, uint64_t addr)
{
	(void)addr;
	erx_fiasco_pool_put(&vm_pool, window);
}

/* A mapping's record went by a release or its task's end: the object counts one fewer. */
static void
vm_unmapped(uint32_t object)
{
	erx_fiasco_object_unmapped(object);
}

static uintptr_t
vm_record_take(void)
{
	return (erx_fiasco_pool_take(&vm_pool));
}

static void
vm_record_give(uintptr_t page)
{
	erx_fiasco_pool_put(&vm_pool, page);
}

/* The lowest free label, now owner's, or VM_LABELS when every one is held. */
static uint32_t
vm_label_take(uint32_t owner)
{
	for (uint32_t label = 0; label < VM_LABELS; label++)
		if (vm_label_map[label] == VM_LABEL_FREE) {
			vm_label_map[label] = owner;
			return (label);
		}
	return (VM_LABELS);
}

static void
vm_label_put(uint32_t label)
{
	vm_label_map[label] = VM_LABEL_FREE;
}

/* The task whose range table holds this label: only a task's table maps, so its label's owner is a task. */
static uint32_t
vm_label_task(uint32_t label)
{
	return (vm_label_map[label] - 1);
}

/* An open task's record. */
static vm_task_t *
vm_task(uint32_t task)
{
	return (erx_backend_grow_table_at(&vm_tasks, task));
}

/* A live memory object's record. */
static vm_object_t *
vm_object(uint32_t object)
{
	return (erx_backend_grow_table_at(&vm_objects, object));
}

const char *
erx_fiasco_vm_init(uint64_t dma_bytes)
{
	const unsigned contig_order = erx_fiasco_contig_order(dma_bytes);
	uint64_t cursor = VM_WINDOW_BASE;
	uint64_t window_pages;
	erx_backend_vm_layout_t layout;
	l4_addr_t contig_physical;

	if (contig_order == 0)
		return ("memory: the devices' memory asked for is more than the 16 MiB contiguous pool");
	if (l4sigma0_map_anypage(L4_BASE_PAGER_CAP, (l4_addr_t)VM_CONTIG_BASE, contig_order, &contig_physical,
	    contig_order) != 0)
		return ("memory: sigma0 gave no run for the contiguous pool");
	vm_contig.pages = (uint32_t)(UINT64_C(1) << (contig_order - L4_PAGESHIFT));
	vm_contig_physical = contig_physical;
	cursor = window_grow(cursor, VM_SUPERPAGE_ORDER);
	cursor = window_grow(cursor, L4_PAGESHIFT);
	window_pages = (cursor - VM_WINDOW_BASE) >> L4_PAGESHIFT;
	/* Only a committed pool page takes an entry: a table over a run takes none. */
	layout = erx_backend_vm_layout(window_pages);
	if (layout.index_pages >= window_pages)
		return ("memory: sigma0 gave too little to hold the page index");

	vm_index = (erx_backend_vm_page_t *)(uintptr_t)VM_WINDOW_BASE;
	vm_index_slots = (size_t)layout.index_slots;
	erx_backend_vm_index_init(vm_index, vm_index_slots);
	for (uint64_t page = layout.index_pages; page < window_pages; page++)
		erx_fiasco_pool_add(&vm_pool, (uintptr_t)(VM_WINDOW_BASE + (page << L4_PAGESHIFT)));
	erx_backend_grow_table_init(&vm_tasks, sizeof(vm_task_t), &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&vm_objects, sizeof(vm_object_t), &erx_fiasco_vm_records);
	erx_fiasco_device_window_init(&vm_device_window, VM_DEVICE_OBJECTS_BASE, ERX_FIASCO_UTCB_AREA, &erx_fiasco_vm_records);
	/* The first page now, as object.c takes its records', so a first object's page count is its own pages. */
	if (erx_backend_grow_table_room(&vm_objects, 1) != ERX_OK)
		return ("memory: the pool cannot hold the object table");
	if (erx_fiasco_vm_task_open(0) != ERX_OK)
		return ("memory: the pool cannot hold the root's range table");
	return (NULL);
}

uint64_t
erx_fiasco_vm_free_pages(void)
{
	return (vm_pool.free_pages);
}

uint64_t
erx_fiasco_vm_used_pages(void)
{
	return (vm_pool.held_pages);
}

uint64_t
erx_fiasco_vm_pool_pages(void)
{
	return (vm_pool.pages);
}

int
erx_fiasco_vm_task_open(uint32_t task)
{
	uint32_t label;

	/* A label map entry holds the task plus one, so the last two indices have none. */
	if (task >= VM_LABEL_OBJECT - 1)
		return (ERX_ENOMEM);
	if (erx_backend_grow_table_room(&vm_tasks, task + 1) != ERX_OK)
		return (ERX_ENOMEM);
	label = vm_label_take(task + 1);
	if (label == VM_LABELS)
		return (ERX_ENOMEM);
	*vm_task(task) = (vm_task_t){ 0 };
	erx_backend_vm_table_init(&vm_task(task)->table, label, vm_index, vm_index_slots, ERX_FIASCO_AREA_START, VM_AREA_END,
	    &erx_fiasco_vm_records);
	return (ERX_OK);
}

void
erx_fiasco_vm_task_close(uint32_t task)
{
	vm_task_t *const row = vm_task(task);

	erx_backend_vm_table_clear(&row->table, &vm_no_effects);
	vm_label_put(row->table.label);
}

bool
erx_fiasco_vm_task_shed(uint32_t task)
{
	erx_backend_vm_table_t *const table = &vm_task(task)->table;
	erx_backend_vm_range_t piece;

	if (!erx_backend_vm_shed_piece(table, VM_SHED_PAGES, &piece))
		return (false);
	/* Out of the task's space first, so no page goes back to the pool while the task maps it. */
	vm_unmap_range(erx_fiasco_task_cap(task), piece.start, piece.end, L4_FPAGE_RWX);
	erx_backend_vm_shed(table, &vm_no_effects, &piece);
	return (true);
}

/* Every kind has its case, so a new one is a build warning here. */
void
erx_fiasco_vm_object_free(uint32_t index)
{
	vm_object_t *const object = vm_object(index);

	erx_backend_vm_table_clear(&object->table, &vm_no_effects);
	switch (object->traits.kind) {
	case ERX_FIASCO_VM_PHYSICAL:
		/*
		 * Out of every space now, so no mapping made from this range outlives the object, and
		 * then back, so the range taken again holds nothing of it.
		 */
		vm_unmap_range(L4_BASE_TASK_CAP, object->table.run, object->table.run + object->size, L4_FPAGE_RWX);
		erx_fiasco_device_window_give(&vm_device_window, object->table.run);
		break;
	case ERX_FIASCO_VM_CONTIGUOUS:
	case ERX_FIASCO_VM_SLICE:
		/* A device may still write a contiguous run, and the archive's pages are no one's to give. */
		break;
	case ERX_FIASCO_VM_PAGES:
	case ERX_FIASCO_VM_JIT:
	case ERX_FIASCO_VM_PAGED:
	case ERX_FIASCO_VM_CHILD:
		vm_label_put(object->table.label);
		break;
	}
}

uintptr_t
erx_fiasco_vm_task_window(uint32_t task, uint64_t addr)
{
	return (erx_backend_vm_window(&vm_task(task)->table, addr));
}

uintptr_t
erx_fiasco_vm_object_window(uint32_t object, uint64_t offset)
{
	return (erx_backend_vm_window(&vm_object(object)->table, VM_OBJECT_AREA_START + offset));
}

/* A new object over size bytes of pool pages, committed now. A refused fill holds no label or page. */
static int
object_fill(uint32_t index, uint64_t size, erx_fiasco_vm_kind_t kind)
{
	const erx_backend_vm_request_t reserve = { .op = ERX_BACKEND_VM_RESERVE, .addr = VM_OBJECT_AREA_START,
	    .size = size, .flags = ERX_VM_FIXED };
	const erx_backend_vm_request_t commit = { .op = ERX_BACKEND_VM_COMMIT, .addr = VM_OBJECT_AREA_START, .size = size };
	vm_object_t *object;
	uint32_t label;
	int status;

	if (erx_backend_grow_table_room(&vm_objects, index + 1) != ERX_OK)
		return (ERX_ENOMEM);
	object = vm_object(index);
	label = vm_label_take(VM_LABEL_OBJECT);
	if (label == VM_LABELS)
		return (ERX_ENOMEM);
	erx_backend_vm_table_init(&object->table, label, vm_index, vm_index_slots, VM_OBJECT_AREA_START, VM_OBJECT_AREA_END,
	    &erx_fiasco_vm_records);
	status = erx_backend_vm_call(&object->table, &vm_no_effects, &reserve, NULL);
	if (status == ERX_OK)
		status = erx_backend_vm_call(&object->table, &vm_no_effects, &commit, NULL);
	if (status != ERX_OK) {
		erx_backend_vm_table_clear(&object->table, &vm_no_effects);
		vm_label_put(label);
		return (status == ERX_ERANGE ? ERX_ENOMEM : status);
	}
	object->traits = (erx_fiasco_vm_traits_t){ .kind = kind };
	object->size = size;
	return (ERX_OK);
}

/*
 * A new object over size bytes of pages from run on, outside the pool: its table takes
 * no label and no page, only the object record's room. size is at most the device
 * window's, the contiguous pool's or the archive's, so the table's area does not wrap.
 */
static int
object_over_run(uint32_t index, uint64_t size, erx_fiasco_vm_kind_t kind, uintptr_t run)
{
	vm_object_t *object;

	if (erx_backend_grow_table_room(&vm_objects, index + 1) != ERX_OK)
		return (ERX_ENOMEM);
	object = vm_object(index);
	erx_backend_vm_run_init(&object->table, run, VM_OBJECT_AREA_START, size, &erx_fiasco_vm_records);
	object->traits = (erx_fiasco_vm_traits_t){ .kind = kind };
	object->size = size;
	return (ERX_OK);
}

int
erx_fiasco_vm_object_create(uint32_t object, uint64_t size, bool jit)
{
	return (object_fill(object, size, jit ? ERX_FIASCO_VM_JIT : ERX_FIASCO_VM_PAGES));
}

int
erx_fiasco_vm_paged_create(uint32_t object, uint64_t size, bool code)
{
	const int status = object_fill(object, size, ERX_FIASCO_VM_PAGED);

	if (status == ERX_OK)
		vm_object(object)->traits.code = code;
	return (status);
}

/* The parent is read by value: object_fill's room may move every record. */
int
erx_fiasco_vm_child_create(uint32_t object, uint32_t parent, uint64_t offset, uint64_t size)
{
	const erx_fiasco_vm_traits_t traits = vm_object(parent)->traits;
	const uint64_t parent_size = vm_object(parent)->size;
	const int status = erx_fiasco_vm_child_rule(traits, parent_size, offset, size);

	return (status != ERX_OK ? status : object_fill(object, size, ERX_FIASCO_VM_CHILD));
}

/*
 * No supply or copy writes the object again, and nothing mapped it before, so its
 * pages are final: a code object's are made coherent for instruction fetch once, here.
 */
int
erx_fiasco_vm_object_seal(uint32_t index)
{
	vm_object_t *const object = vm_object(index);
	const erx_fiasco_vm_seal_t seal = erx_fiasco_vm_seal_rule(object->traits);

	if (seal.status != ERX_OK)
		return (seal.status);
	/* The one service thread maps nothing meanwhile: every page is coherent before the flag lets a map succeed. */
	if (seal.coherent)
		for (uint64_t offset = 0; offset < object->size; offset += ERX_PAGE_SIZE)
			erx_fiasco_cache_make_coherent(erx_backend_vm_window(&object->table, VM_OBJECT_AREA_START + offset),
			    ERX_PAGE_SIZE);
	object->traits.sealed = true;
	return (ERX_OK);
}

/*
 * Maps size bytes of device memory at base into the root at window, all page-aligned, or,
 * refused (erx_fiasco_charge_iomem), unmaps the whole window, since sigma0 keeps the chunks
 * before the refused one.
 */
static int
device_map(uint64_t base, uint64_t size, uint64_t window)
{
	const int status = erx_fiasco_charge_iomem(base, size, window);

	if (status != ERX_OK)
		vm_unmap_range(L4_BASE_TASK_CAP, window, window + size, L4_FPAGE_RWX);
	return (status);
}

/*
 * The object's own range of the device window: taken here, and on a refusal unmapped,
 * whatever sigma0 mapped of it, and given back before anything else sees it.
 */
int
erx_fiasco_vm_physical_create(uint32_t object, uint64_t base, uint64_t size)
{
	uint64_t window;
	int status;

	status = erx_fiasco_device_window_take(&vm_device_window, size, &window);
	if (status != ERX_OK)
		return (status);
	status = device_map(base, size, window);
	if (status != ERX_OK) {
		erx_fiasco_device_window_give(&vm_device_window, window);
		return (status);
	}
	status = object_over_run(object, size, ERX_FIASCO_VM_PHYSICAL, (uintptr_t)window);
	if (status != ERX_OK) {
		vm_unmap_range(L4_BASE_TASK_CAP, window, window + size, L4_FPAGE_RWX);
		erx_fiasco_device_window_give(&vm_device_window, window);
	}
	return (status);
}

int
erx_fiasco_vm_device_page(uint64_t page, uintptr_t *window)
{
	const uint64_t at = VM_DEVICE_BASE + ((uint64_t)vm_root_device_pages << L4_PAGESHIFT);
	int status;

	if (vm_root_device_pages == VM_ROOT_DEVICE_PAGES)
		return (ERX_ENOMEM);
	status = device_map(page, L4_PAGESIZE, at);
	if (status != ERX_OK)
		return (status);
	vm_root_device_pages++;
	*window = (uintptr_t)at;
	return (ERX_OK);
}

int
erx_fiasco_vm_contiguous_create(uint32_t object, uint64_t size, uint64_t cpu, uint64_t bus, uint64_t last)
{
	const uint32_t pages = (uint32_t)(size >> L4_PAGESHIFT);
	const uint32_t reach = erx_fiasco_contig_reach(vm_contig_physical, vm_contig.pages, cpu, last);
	uint32_t first;
	uintptr_t window;
	int status;

	if (reach < pages)
		return (ERX_ERANGE);
	first = erx_fiasco_contig_take(&vm_contig, pages, reach);
	if (first == ERX_FIASCO_CONTIG_NONE)
		return (ERX_ENOMEM);
	window = (uintptr_t)(VM_CONTIG_BASE + ((uint64_t)first << L4_PAGESHIFT));
	bzero((void *)window, (size_t)size);
	status = object_over_run(object, size, ERX_FIASCO_VM_CONTIGUOUS, window);
	if (status != ERX_OK)
		return (status);
	/*
	 * The run starts at or above cpu, since reach is 0 for a window that starts above the
	 * pool, and ends at or below last; the range's last bus address is below 2^64
	 * (erx_backend_dma_range_check). So neither step wraps.
	 */
	vm_object(object)->device_base = vm_contig_physical + ((uint64_t)first << L4_PAGESHIFT) - cpu + bus;
	return (ERX_OK);
}

int
erx_fiasco_vm_object_dma_addr(uint32_t index, uint64_t offset, uint64_t *addr)
{
	const vm_object_t *const object = vm_object(index);

	if (object->traits.kind != ERX_FIASCO_VM_CONTIGUOUS)
		return (ERX_ETYPE);
	if (offset >= object->size)
		return (ERX_ERANGE);
	*addr = object->device_base + offset;
	return (ERX_OK);
}

int
erx_fiasco_vm_slice_create(uint32_t object, uintptr_t window, uint64_t size, uint32_t first, uint32_t count)
{
	const int status = object_over_run(object, size, ERX_FIASCO_VM_SLICE, window);

	if (status != ERX_OK)
		return (status);
	vm_object(object)->slice_first = first;
	vm_object(object)->slice_count = count;
	return (ERX_OK);
}

/* A slice's run is the archive's own contiguous pages, so its first page's window starts them all. */
void
erx_fiasco_vm_slice_code(uint32_t index)
{
	vm_object_t *const object = vm_object(index);

	if (object->traits.code)
		return;
	erx_fiasco_cache_make_coherent(erx_backend_vm_window(&object->table, VM_OBJECT_AREA_START), (size_t)object->size);
	object->traits.code = true;
}

int
erx_fiasco_vm_slice_entries(uint32_t index, uint32_t *first, uint32_t *count)
{
	const vm_object_t *const object = vm_object(index);

	if (object->traits.kind != ERX_FIASCO_VM_SLICE)
		return (ERX_ETYPE);
	*first = object->slice_first;
	*count = object->slice_count;
	return (ERX_OK);
}

/* The byte at an offset of an object, through its window page. The offset is inside the object. */
static uint8_t *
object_byte(const vm_object_t *object, uint64_t offset)
{
	const uint64_t within = offset & ERX_BACKEND_VM_PAGE_MASK;

	return ((uint8_t *)erx_backend_vm_window(&object->table, VM_OBJECT_AREA_START + offset - within) + within);
}

int
erx_fiasco_vm_object_copy(uint32_t dst_index, uint64_t dst_offset, uint32_t src_index, uint64_t src_offset, uint64_t len,
    uint64_t *done)
{
	const int status = erx_fiasco_vm_copy_rule(vm_object(dst_index)->traits, vm_object(src_index)->traits);

	return (status != ERX_OK ? status : object_copy(dst_index, dst_offset, src_index, src_offset, len, done));
}

int
erx_fiasco_vm_object_supply(uint32_t dst_index, uint64_t dst_offset, uint32_t src_index, uint64_t src_offset,
    uint64_t len, uint64_t *done)
{
	const int status = erx_fiasco_vm_supply_rule(vm_object(dst_index)->traits, vm_object(src_index)->traits);

	return (status != ERX_OK ? status : object_copy(dst_index, dst_offset, src_index, src_offset, len, done));
}

/* One request's part of a copy or a supply that its rule admitted: the ranges are checked before any byte moves. */
static int
object_copy(uint32_t dst_index, uint64_t dst_offset, uint32_t src_index, uint64_t src_offset, uint64_t len,
    uint64_t *done)
{
	const vm_object_t *const dst = vm_object(dst_index);
	const vm_object_t *const src = vm_object(src_index);
	uint64_t dst_end, src_end, cursor, stop;

	if (__builtin_add_overflow(dst_offset, len, &dst_end) || dst_end > dst->size ||
	    __builtin_add_overflow(src_offset, len, &src_end) || src_end > src->size)
		return (ERX_ERANGE);
	if (*done > len)
		return (ERX_EINVAL);
	cursor = *done;
	stop = len - cursor < ERX_FIASCO_VM_COPY_BYTES_MAX ? len : cursor + ERX_FIASCO_VM_COPY_BYTES_MAX;
	/* Each part stays within one page of each object; the parts go forward. */
	while (cursor < stop) {
		const uint64_t from = src_offset + cursor;
		const uint64_t to = dst_offset + cursor;
		const uint64_t from_room = ERX_PAGE_SIZE - (from & ERX_BACKEND_VM_PAGE_MASK);
		const uint64_t to_room = ERX_PAGE_SIZE - (to & ERX_BACKEND_VM_PAGE_MASK);
		uint64_t part = stop - cursor;

		part = part < from_room ? part : from_room;
		part = part < to_room ? part : to_room;
		bcopy(object_byte(src, from), object_byte(dst, to), (size_t)part);
		cursor += part;
	}
	*done = cursor;
	return (ERX_OK);
}

int
erx_fiasco_vm_object_map(uint32_t task, uint32_t index, uint64_t addr, uint64_t size, uint64_t offset, uint32_t prot)
{
	const int status = erx_fiasco_vm_map_rule(vm_object(index)->traits, prot);

	return (status != ERX_OK ? status : object_map(task, index, addr, size, offset, prot));
}

/*
 * An image or program entry's code or read-only data: the archive's pages, which the root holds read
 * and execute and no task writes, so neither right lets a task change what another runs.
 */
int
erx_fiasco_vm_image_map(uint32_t task, uint32_t index, uint64_t addr, uint64_t size, uint64_t offset, uint32_t prot)
{
	const int status = erx_fiasco_vm_image_map_rule(vm_object(index)->traits, prot);

	return (status != ERX_OK ? status : object_map(task, index, addr, size, offset, prot));
}

static int
object_map(uint32_t task, uint32_t index, uint64_t addr, uint64_t size, uint64_t offset, uint32_t prot)
{
	const int status = erx_backend_vm_map_object(&vm_task(task)->table, &vm_object(index)->table, index, &vm_effects,
	    addr, size, offset, prot);

	/* Each record counts once, here, and goes once, by vm_unmapped or a revoke: the count is the records' number. */
	if (status == ERX_OK)
		erx_fiasco_object_mapped(index);
	return (status);
}

/*
 * Every mapping of the object goes, the root's own aliases included, each before its
 * record is dropped. By its records, for a slice (vm_rules.c): each mapping record's
 * range, from its task's space with every mapping made from it, which leaves another
 * slice's mappings of the same archive pages alone; every page map writes a record
 * (vm_map is the only caller of erx_fiasco_charge_map, the fiasco-page-map chokepoint).
 * By its pages, for every other kind: each window page from the other spaces, which
 * removes every mapping derived from it, in every task, and keeps the window's; each
 * task's table then drops its records with no effect. A row of a task that never
 * opened, or has closed, holds no record, and a stopping task's space lives while its
 * table holds one.
 */
void
erx_fiasco_vm_object_revoke(uint32_t index)
{
	const vm_object_t *const object = vm_object(index);
	const bool by_records = erx_fiasco_vm_revoke_by_records(object->traits.kind);

	if (!by_records) {
		for (uint64_t offset = 0; offset < object->size; offset += ERX_PAGE_SIZE) {
			const uintptr_t window = erx_backend_vm_window(&object->table, VM_OBJECT_AREA_START + offset);
			const l4_msgtag_t tag = l4_task_unmap(L4_BASE_TASK_CAP, l4_fpage(window, L4_PAGESHIFT, L4_FPAGE_RWX),
			    L4_FP_OTHER_SPACES);

			if (l4_error(tag) < 0)
				vm_refused("erx: memory: the kernel refused a revoke\n");
		}
	}
	for (uint32_t task = 0; task < erx_backend_grow_table_capacity(&vm_tasks); task++)
		erx_backend_vm_revoke_object(&vm_task(task)->table, by_records ? &vm_effects : &vm_no_effects, index);
}

int
erx_fiasco_vm_range_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space, erx_backend_vm_op_t op,
    uint64_t addr, uint64_t size, uint32_t word, uint64_t *reserved)
{
	uint32_t task;
	const int status = erx_fiasco_task_space_live(caller, space, &task);

	return (status != ERX_OK ? status : erx_fiasco_vm_body(task, op, addr, size, word, reserved));
}

int
erx_fiasco_vm_body(uint32_t task, erx_backend_vm_op_t op, uint64_t addr, uint64_t size, uint32_t word, uint64_t *reserved)
{
	const erx_backend_vm_request_t request = { .op = op, .addr = addr, .size = size,
	    .flags = op == ERX_BACKEND_VM_RESERVE ? word : 0,
	    .prot = op == ERX_BACKEND_VM_PROTECT ? word : ERX_PROT_NONE };

	return (erx_backend_vm_call(&vm_task(task)->table, &vm_effects, &request, reserved));
}

/*
 * Extends the window in pages of one order until sigma0 refuses or the window
 * meets the area; returns its new end.
 */
static uint64_t
window_grow(uint64_t cursor, unsigned order)
{
	l4_addr_t physical;

	while (cursor < ERX_FIASCO_AREA_START &&
	    l4sigma0_map_anypage(L4_BASE_PAGER_CAP, (l4_addr_t)cursor, order, &physical, order) == 0)
		cursor += UINT64_C(1) << order;
	return (cursor);
}

static int
vm_no_map(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	(void)label;
	(void)window;
	(void)addr;
	(void)prot;
	return (ERX_OK);
}

static void
vm_no_raise(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	(void)vm_no_map(label, window, addr, prot);
}

static void
vm_no_unmap(uint32_t label, uint64_t addr, uint64_t size, uint32_t rights)
{
	(void)label;
	(void)addr;
	(void)size;
	(void)rights;
}

/* A fresh map charges the task's quota; a refusal is ERX_ENOMEM, and the core undoes the call. */
static int
vm_map(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	return (erx_fiasco_charge_map(erx_fiasco_task_cap(vm_label_task(label)), window, fpage_rights(prot), addr));
}

/* A raise of rights over a present entry takes no kernel memory, so its refusal is the root's defect. */
static void
vm_raise(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	if (vm_map(label, window, addr, prot) != ERX_OK)
		vm_refused("erx: memory: the kernel refused a raise of rights\n");
}

static void
vm_unmap(uint32_t label, uint64_t addr, uint64_t size, uint32_t rights)
{
	vm_unmap_range(erx_fiasco_task_cap(vm_label_task(label)), addr, addr + size, fpage_rights(rights));
}

/*
 * The rights (the kernel's spelling) of [start, end) of a space, page-aligned, by the
 * fewest aligned flexpages that tile it, from that space and every mapping made from it.
 */
static void
vm_unmap_range(l4_cap_idx_t space, uint64_t start, uint64_t end, unsigned rights)
{
	for (uint64_t addr = start; addr < end;) {
		const unsigned order = erx_fiasco_vm_fpage_order(addr, end);
		const l4_msgtag_t tag = l4_task_unmap(space, l4_fpage(addr, order, rights), L4_FP_ALL_SPACES);

		if (l4_error(tag) < 0)
			vm_refused("erx: memory: the kernel refused an unmap\n");
		addr += UINT64_C(1) << order;
	}
}

/* The kernel spells rights differently from ERX_PROT_*: read 4, write 2, execute 1. */
static unsigned
fpage_rights(uint32_t rights)
{
	return (((rights & ERX_PROT_R) != 0 ? L4_FPAGE_RO : 0u) |
	    ((rights & (ERX_PROT_RW & ~ERX_PROT_R)) != 0 ? L4_FPAGE_W : 0u) |
	    ((rights & (ERX_PROT_RX & ~ERX_PROT_R)) != 0 ? L4_FPAGE_X : 0u));
}

static _Noreturn void
vm_refused(const char *line)
{
	erx_fiasco_end_refused(line);
}
