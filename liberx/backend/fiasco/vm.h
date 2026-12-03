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
 * A range call's effect in the caller's own space or one it created, which the admitted
 * space argument names: erx_fiasco_vm_body's in its live task, ERX_EINVAL for a space
 * that has stopped. word is the flags of a reserve or the protection of a protect, and
 * otherwise 0; *reserved is set by a reserve alone.
 */
int	erx_fiasco_vm_range(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space,
	    erx_backend_vm_op_t op, uint64_t addr, uint64_t size, uint32_t word, uint64_t *reserved) ERX_WARN_UNUSED_RESULT;

/*
 * Maps the device page at physical address page, page-aligned, into the root for
 * the root's own use and gives its address in *window. The mapping lasts the root's
 * life. Past the root's own pages of the device window is ERX_ENOMEM, and sigma0's
 * refusal ERX_ERANGE. It works before erx_fiasco_vm_init.
 */
int	erx_fiasco_vm_device_page(uint64_t page, uintptr_t *window) ERX_WARN_UNUSED_RESULT;

/* The most one erx_mem_copy request copies, so the stub loops for a longer copy. */
#define ERX_FIASCO_VM_COPY_BYTES_MAX	((uint64_t)64 * ERX_PAGE_SIZE)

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
