/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_VM_IMPL_H
#define ERX_FIASCO_VM_IMPL_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/fiasco/vm.h"

/*
 * What vm.c gives only the modules that own records (docs/design-fiasco.md, "What a
 * body can reach"): the range tables' and memory objects' operations on a task's or a
 * record's index, for the owners of records. No body file includes it.
 */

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
 * the root's quota refusing sigma0's map ERX_ENOMEM, and sigma0's refusal, which RAM gets,
 * ERX_ERANGE, each with the range unmapped and given back. Its arguments are checked already.
 */
int	erx_fiasco_vm_physical_create(uint32_t object, uint64_t base, uint64_t size) ERX_WARN_UNUSED_RESULT;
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
 * The loader's map of an image or program entry's read-only or read-execute segment from its slice
 * (erx_fiasco_task_image_map_body alone): an object that is not a code slice, or a
 * protection other than R and RX, ERX_ERIGHTS; otherwise erx_fiasco_vm_object_map's
 * results. erx_vm_map of a slice is read-only, so this is the one map that executes
 * the archive's pages, and only those of the slices erx_fiasco_vm_slice_code marked.
 */
int	erx_fiasco_vm_image_map(uint32_t task, uint32_t object, uint64_t addr, uint64_t size, uint64_t offset, uint32_t prot)
	    ERX_WARN_UNUSED_RESULT;
/*
 * Makes a slice an image or program entry's code slice (erx_fiasco_slice_code alone), which
 * the image map may map: the first call cleans and invalidates the slice's pages for
 * instruction fetch and then marks it; a later one finds it marked and does neither.
 */
void	erx_fiasco_vm_slice_code(uint32_t object);
/* A slice's run of archive entries; another kind of object is ERX_ETYPE. */
int	erx_fiasco_vm_slice_entries(uint32_t object, uint32_t *first, uint32_t *count) ERX_WARN_UNUSED_RESULT;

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

#endif /* ERX_FIASCO_VM_IMPL_H */
