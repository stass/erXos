/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_VM_H
#define ERX_FIASCO_VM_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/core/grow_table.h"
#include "liberx/backend/core/vm_table.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/service_wire.h"

/*
 * Where the root maps the kernel information page: a page of the backend's address
 * layout (vm.c), above all RAM of every board and below the device window, so no
 * platform record carries it.
 */
#define ERX_FIASCO_KIP_WINDOW	UINT64_C(0xDFFFFF000)
/*
 * The root's native UTCB slots (thread.c), one area of 2^ERX_FIASCO_UTCB_AREA_ORDER bytes
 * the kernel takes as the root's kernel-user memory; the device window ends below it
 * (vm.c), so no device range is ever mapped over it.
 */
#define ERX_FIASCO_UTCB_AREA	UINT64_C(0xF00000000)

/* The first address of the area the root's range table hands out. */
#define ERX_FIASCO_AREA_START	UINT64_C(0x4000000000)

/*
 * The root task's own memory on Fiasco (docs/design-fiasco.md, "Budgets and the
 * ownership of pages"). The results are those of the call table's row for these
 * calls; vm_table.h lists each refusal. The service alone runs the bodies, and the
 * root's first thread before the service runs, so nothing here takes a lock. The
 * calls themselves are stubs that send it a request (service_stubs.c).
 */

/*
 * Takes the contiguous pool, sized for dma_bytes of devices' memory
 * (erx_fiasco_contig_order), then all of sigma0's other free memory into the
 * window, and readies the pool and the root's range table. Returns NULL, or why
 * the boot cannot go on.
 */
const char	*erx_fiasco_vm_init(uint64_t dma_bytes);

/* How many pages the pool holds now. */
uint64_t	erx_fiasco_vm_free_pages(void);
/* How many pages the pool has handed out and not taken back: the root budget's used. */
uint64_t	erx_fiasco_vm_used_pages(void);
/* How many pages the pool was built with, free or handed out. */
uint64_t	erx_fiasco_vm_pool_pages(void);
/* Pool pages for the service's own tables (docs/design-fiasco.md, "Table sizes"). */
extern const erx_backend_grow_pages_t erx_fiasco_vm_records;

/*
 * Readies a task's empty range table, before the task's first page. ERX_ENOMEM when
 * the pool cannot hold its record or every label of the page index is held.
 */
int	erx_fiasco_vm_task_open(uint32_t task) ERX_WARN_UNUSED_RESULT;
/* Gives back every page of a task's range table: the task's space must be gone. */
void	erx_fiasco_vm_task_close(uint32_t task);
/*
 * One piece of a stopped task's teardown (docs/design-fiasco.md, "Task exit"): the next
 * piece of its range table, unmapped from its space and then given back. False, with
 * nothing done, once the table is empty. No thread of the task may run.
 */
bool	erx_fiasco_vm_task_shed(uint32_t task);
/* The window page behind a task's committed address, or 0. */
uintptr_t	erx_fiasco_vm_task_window(uint32_t task, uint64_t addr);
/* The window page behind a committed offset of the memory object at index, or 0. */
uintptr_t	erx_fiasco_vm_object_window(uint32_t object, uint64_t offset);

/*
 * A range call's effect in the caller's own space or one it created, which the admitted
 * space argument names: erx_fiasco_vm_body's in its live task, ERX_EINVAL for a space
 * that has stopped. word is the flags of a reserve or the protection of a protect, and
 * otherwise 0; *reserved is set by a reserve alone.
 */
int	erx_fiasco_vm_range(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space,
	    erx_backend_vm_op_t op, uint64_t addr, uint64_t size, uint32_t word, uint64_t *reserved) ERX_WARN_UNUSED_RESULT;
/* The same in a task no request names, by its index: a segment's load, the root's own setup. */
int	erx_fiasco_vm_body(uint32_t task, erx_backend_vm_op_t op, uint64_t addr, uint64_t size,
	    uint32_t word, uint64_t *reserved) ERX_WARN_UNUSED_RESULT;

/*
 * The pages of the memory object whose record object.c took at this index, every page
 * taken at once (docs/design-fiasco.md, "Shared objects and the JIT alias"). No room
 * for it or no pages is ERX_ENOMEM, and then it holds nothing. object.c frees it.
 * With jit it is a JIT object (ERX_MEM_JIT), which no copy or supply reads or writes.
 */
int	erx_fiasco_vm_object_create(uint32_t object, uint64_t size, bool jit) ERX_WARN_UNUSED_RESULT;
/*
 * A paged object at this index (erx_mem_create_paged): erx_fiasco_vm_object_create's
 * pages and results, mapped only once sealed and to run only with code.
 */
int	erx_fiasco_vm_paged_create(uint32_t object, uint64_t size, bool code) ERX_WARN_UNUSED_RESULT;
/*
 * A child at this index of size bytes of the object at parent from offset
 * (erx_mem_child): erx_fiasco_vm_child_rule's refusals, then the same pages and results
 * as erx_fiasco_vm_object_create's, zero until the caller's copy fills
 * them, and mapped read and write at most.
 */
int	erx_fiasco_vm_child_create(uint32_t object, uint32_t parent, uint64_t offset, uint64_t size) ERX_WARN_UNUSED_RESULT;
/* Seals a paged object, sealed already or not; another kind of object is ERX_ETYPE. */
int	erx_fiasco_vm_object_seal(uint32_t object) ERX_WARN_UNUSED_RESULT;
/*
 * Gives back a memory object's pages and label, and a physical object's device window
 * range once it is unmapped from every space; nothing may map the object any more.
 */
void	erx_fiasco_vm_object_free(uint32_t object);
/*
 * An object over a device's registers, mapped at a fresh range of the device window and
 * from there anywhere its task reserves. No free range of its size is ERX_ENOMEM;
 * sigma0's refusal, which RAM gets, is ERX_ERANGE. Its arguments are checked already.
 */
int	erx_fiasco_vm_physical_create(uint32_t object, uint64_t base, uint64_t size) ERX_WARN_UNUSED_RESULT;
/*
 * Maps the device page at physical address page, page-aligned, into the root for
 * the root's own use and gives its address in *window. The mapping lasts the root's
 * life. Past the root's own pages of the device window is ERX_ENOMEM, and sigma0's
 * refusal ERX_ERANGE. It works before erx_fiasco_vm_init.
 */
int	erx_fiasco_vm_device_page(uint64_t page, uintptr_t *window) ERX_WARN_UNUSED_RESULT;
/*
 * An object over a zeroed run of the contiguous pool, wholly inside CPU addresses cpu
 * through last, whose device address is its physical address less cpu plus bus
 * (erx_mem_create_contiguous_in). A window that covers fewer of the pool's pages than
 * the run needs is ERX_ERANGE, and no free run inside it ERX_ENOMEM. Its size and range
 * are checked already. The run stays held when the object goes: a device may still write it.
 */
int	erx_fiasco_vm_contiguous_create(uint32_t object, uint64_t size, uint64_t cpu, uint64_t bus, uint64_t last)
	    ERX_WARN_UNUSED_RESULT;
/* A contiguous object's device address at an offset in it; another kind of object is ERX_ETYPE, an offset past it ERX_ERANGE. */
int	erx_fiasco_vm_object_dma_addr(uint32_t object, uint64_t offset, uint64_t *addr) ERX_WARN_UNUSED_RESULT;
/*
 * A slice: an object over size bytes of the boot archive's own pages from window, the
 * root's address of entry first's run, holding count entries. Its pages are never
 * written and never join the pool.
 */
int	erx_fiasco_vm_slice_create(uint32_t object, uintptr_t window, uint64_t size, uint32_t first, uint32_t count)
	    ERX_WARN_UNUSED_RESULT;
/*
 * The loader's map of an image entry's read-only or read-execute segment from its slice
 * (erx_fiasco_task_image_map_body alone): an object that is not a code slice, or a
 * protection other than R and RX, ERX_ERIGHTS; otherwise erx_fiasco_vm_object_map's
 * results. erx_vm_map of a slice is read-only, so this is the one map that executes
 * the archive's pages, and only those of the slices erx_fiasco_vm_slice_code marked.
 */
int	erx_fiasco_vm_image_map(uint32_t task, uint32_t object, uint64_t addr, uint64_t size, uint64_t offset, uint32_t prot)
	    ERX_WARN_UNUSED_RESULT;
/* Marks a slice an image entry's code slice (erx_fiasco_slice_image alone), which the image map may execute. */
void	erx_fiasco_vm_slice_code(uint32_t object);
/* A slice's run of archive entries; another kind of object is ERX_ETYPE. */
int	erx_fiasco_vm_slice_entries(uint32_t object, uint32_t *first, uint32_t *count) ERX_WARN_UNUSED_RESULT;

/* The most one erx_mem_copy request copies, so the stub loops for a longer copy. */
#define ERX_FIASCO_VM_COPY_BYTES_MAX	((uint64_t)64 * ERX_PAGE_SIZE)
/*
 * One request of erx_mem_copy: len bytes from src at src_offset to dst at dst_offset,
 * of which *done are copied; copies up to ERX_FIASCO_VM_COPY_BYTES_MAX more and
 * advances *done. Before any byte moves: erx_fiasco_vm_copy_rule's refusals, either
 * range past its object ERX_ERANGE, *done past len ERX_EINVAL. Overlapping ranges of
 * one object copy forward, page by page.
 */
int	erx_fiasco_vm_object_copy(uint32_t dst, uint64_t dst_offset, uint32_t src, uint64_t src_offset, uint64_t len,
	    uint64_t *done) ERX_WARN_UNUSED_RESULT;
/* One request of erx_mem_supply into a paged object: a copy under erx_fiasco_vm_supply_rule. */
int	erx_fiasco_vm_object_supply(uint32_t dst, uint64_t dst_offset, uint32_t src, uint64_t src_offset, uint64_t len,
	    uint64_t *done) ERX_WARN_UNUSED_RESULT;
/* Removes every mapping of the object at index from every space, and their records. */
void	erx_fiasco_vm_object_revoke(uint32_t index);
/*
 * Maps an object's pages into task and counts the mapping in its record: vm_table.h lists
 * each refusal. A device's object mapped to run is ERX_ERIGHTS.
 */
int	erx_fiasco_vm_object_map(uint32_t task, uint32_t object, uint64_t addr, uint64_t size,
	    uint64_t offset, uint32_t prot) ERX_WARN_UNUSED_RESULT;

/* Without ERX_VM_FIXED the address is ignored; *reserved says where it landed. */
int	erx_vm_reserve(uint64_t space, uint64_t addr, uint64_t size, uint32_t flags, uint64_t *reserved)
	    ERX_WARN_UNUSED_RESULT;
int	erx_vm_commit(uint64_t space, uint64_t addr, uint64_t size) ERX_WARN_UNUSED_RESULT;
int	erx_vm_decommit(uint64_t space, uint64_t addr, uint64_t size) ERX_WARN_UNUSED_RESULT;
int	erx_vm_release(uint64_t space, uint64_t addr, uint64_t size) ERX_WARN_UNUSED_RESULT;
int	erx_space_protect(uint64_t space, uint64_t addr, uint64_t size, uint32_t prot) ERX_WARN_UNUSED_RESULT;
/*
 * flags is ERX_MEM_JIT or 0; a JIT object is ERX_ERIGHTS from a task made without
 * ERX_SPACE_JIT.
 */
int	erx_mem_create(uint64_t budget, uint64_t size, uint32_t flags, uint64_t *mem) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_VM_H */
