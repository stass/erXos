/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SERVICE_H
#define ERX_FIASCO_SERVICE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/grant.h"
#include "erx/cdefs.h"
#include "erx/core/boot_handoff.h"
#include "erx/core/crash.h"
#include "erx/core/dt.h"
#include "erx/release.h"
#include "erx/watchdog.h"
#include "liberx/backend/fiasco/end.h"
#include "liberx/backend/fiasco/entropy.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

/*
 * The root service (docs/design-fiasco.md, "The root service"): one thread that
 * owns the root's tables and receives every request and every fault of the root's
 * threads through one gate. It also declares the task-side calls; these take raw handles,
 * which in the root name the root's own table, so no body file includes this header (the
 * chokepoint fiasco-body-includes). The bodies' effects of service.c are in service_effects.h.
 */

/*
 * The quantum of a root that reads no manifest: a slice the manifest reader would take, one of
 * Fiasco's 1 ms scheduler ticks.
 */
#define ERX_FIASCO_ROOT_SLICE_US 1000
_Static_assert(ERX_FIASCO_ROOT_SLICE_US >= ERX_SLICE_MIN_US && ERX_FIASCO_ROOT_SLICE_US <= ERX_SLICE_MAX_US,
    "a root that reads no manifest takes a slice the manifest reader would take");

/*
 * The root's first steps, on its first thread: maps its image, touches each page
 * of the archive so it maps read-only, builds the pool and thread table, starts
 * the service and makes it this thread's pager. From its return every fault of a
 * root thread ends the machine. dma_bytes is the devices' memory the root will
 * make, which sizes the contiguous pool (erx_fiasco_vm_init): the manifest's total
 * for the program root, a test's own figure for a native test root. seeds are
 * what the tree gave (erx_fiasco_program_tree), which the generator mixes in, or NULL
 * for a root that reads no tree; they stay the caller's to erase. system is the system
 * domain's effective grant, which the root's own row holds as every domain row holds its
 * domain's: its slice is the quantum of the root's own threads, the service's included, and
 * its run is where they sit. The program root passes the manifest's system share, whose slice
 * the manifest reader holds to ERX_SLICE_MIN_US .. ERX_SLICE_MAX_US, and a root that reads no
 * manifest passes NULL, for every online CPU, uncapped, at ERX_FIASCO_ROOT_SLICE_US. Returns
 * NULL, or why the boot cannot go on.
 */
const char	*erx_fiasco_root_up(const void *archive, size_t archive_bytes, uint64_t dma_bytes,
	    erx_fiasco_seeds_t *seeds, erx_entropy_rule_t rule, const erx_grant_effective_t *system);
/*
 * Keeps what bootstrap's handoff said of the machine, its build identifier and boot
 * value, for erx_object_info's machine report. It runs once, before
 * erx_fiasco_root_up starts the service thread that reads them, so they never
 * change under it. The program root calls it. A root that does not call it
 * reports neither: libc_root, and the native test guests, though they read a handoff.
 */
void		 erx_fiasco_service_boot(const erx_boot_handoff_view_t *handoff);
/* The CPUs the kernel reports online, as a mask. */
uint64_t	 erx_fiasco_cpus_online(void);

/*
 * Sends one request of bytes to the service and waits for its reply. Returns the
 * reply's status, with *reply holding the rest.
 */
uint64_t	erx_fiasco_service_gate(void);
/* In the root, the semaphore a task's end ups, for the launcher's wait. */
/* In the root, the service thread, which every gate is bound to. */
uint64_t	erx_fiasco_service_thread(void);

/*
 * Task calls of the call table. fault is a gate the caller holds, or ERX_CAP_NULL in the
 * launcher's test create alone, else the lookup's refusal (ERX_ESTALE for a value that
 * names nothing, ERX_CAP_NULL among them, ERX_ETYPE for another type), and the space's records go to it with label as their label; parent
 * is ERX_CAP_SELF or a space the caller created, else the lookup's refusal, and one
 * that is stopping is ERX_EINVAL; the new space joins parent's tree and stops when
 * parent stops; budget charges the space as for every create
 * (erx_budget_create below); cap_limit bounds the task's handle table, counting ERX_CAP_NULL as erXos's
 * kernel does, and outside 2 to ERX_CAPS_MAX, or past ERX_FIASCO_CAP_LIMIT_MAX, whose IRQ and gate
 * windows would pass Fiasco's object space, is ERX_EINVAL; with the task table or the root's
 * slot pool full the create is ERX_ENOMEM; any task makes a task below its own
 * space or one it created. erx_image_map loads into a space the caller created: image is
 * 0, the whole boot archive, from the root alone, or a slice the caller holds, and entry
 * is an index in it; *start is where the task's first thread will start. A task stops
 * itself with ERX_CAP_SELF, and on success that call does not return; a holder of a
 * space's handle may stop it.
 */
int	erx_space_create(uint64_t budget, uint64_t parent, uint64_t fault, uint64_t label, uint32_t flags,
	    uint32_t cap_limit, uint64_t *space) ERX_WARN_UNUSED_RESULT;
int	erx_image_map(uint64_t space, uint64_t image, uint64_t entry, uint64_t *start) ERX_WARN_UNUSED_RESULT;
/*
 * What erx_image_map checks in the calling thread before its request: in the root
 * (slice.c), an image entry named by archive index has its file checked once, so the
 * service, which maps it only with a good verdict, never hashes it; ERX_ECORRUPT for a
 * damaged file, ERX_OK otherwise. A task holds no archive, and its own is always ERX_OK
 * (task_start.c): the service refuses an archive index from a task, and a slice holds
 * no image entry.
 */
int	erx_fiasco_image_check(uint64_t image, uint64_t entry) ERX_WARN_UNUSED_RESULT;
int	erx_space_stop(uint64_t space, int64_t status);

/*
 * Slices and copies (docs/design-fiasco.md, "The call table"). erx_image_slice, from the
 * root alone, makes a memory object of entries [first, first + count) of the boot archive,
 * charged to budget; image is ignored, as this backend has the one image. A map of it is
 * read-only. erx_mem_copy copies len bytes between two memory objects the caller holds,
 * 64 pages a request: either gone ERX_ESTALE, a range past its object ERX_ERANGE, a
 * device's object ERX_ETYPE, a slice as dst ERX_ERIGHTS, each before any byte moves.
 * erx_fiasco_release_entry is a task's erx_release_entry over the slice release names, its
 * file checked first when check is set; with entry NULL only the check is made.
 * A paged object (erx_mem_create_paged) maps nowhere until sealed and is never mapped
 * writable; erx_mem_supply copies into it as erx_mem_copy does until erx_mem_seal, and
 * then ERX_ERIGHTS. Only the root makes one with ERX_MEM_CODE, the one that may run.
 * erx_mem_child copies size bytes of a slice or a sealed paged object from offset into
 * a new object charged to budget, which maps read and write and never to run: another
 * parent, a child's included, ERX_ETYPE; a size of 0 or a size or offset off a page
 * ERX_EINVAL; a range past the parent's end ERX_ERANGE; and the copy's refusals.
 */
int	erx_image_slice(uint64_t budget, uint64_t image, uint64_t first, uint64_t count, uint64_t *slice)
	    ERX_WARN_UNUSED_RESULT;
int	erx_mem_copy(uint64_t dst, uint64_t dst_offset, uint64_t src, uint64_t src_offset, uint64_t len)
	    ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_release_entry(uint64_t release, uint64_t index, bool check, erx_release_entry_t *entry)
	    ERX_WARN_UNUSED_RESULT;
int	erx_mem_create_paged(uint64_t budget, uint64_t size, uint32_t flags, uint64_t *mem) ERX_WARN_UNUSED_RESULT;
int	erx_mem_supply(uint64_t mem, uint64_t offset, uint64_t src, uint64_t src_offset, uint64_t len)
	    ERX_WARN_UNUSED_RESULT;
int	erx_mem_seal(uint64_t mem) ERX_WARN_UNUSED_RESULT;
int	erx_mem_child(uint64_t parent, uint64_t budget, uint64_t offset, uint64_t size, uint64_t *child)
	    ERX_WARN_UNUSED_RESULT;

/*
 * Handle calls (docs/design-fiasco.md, "Capabilities in Fiasco's object space"): a
 * handle that names no entry in use at its generation, or whose object has gone, is
 * ERX_ESTALE. A dup needs ERX_HR_DUP and makes a copy holding the rights of cap's entry
 * that mask (ERX_HR_*) keeps, so never one the entry lacks; UINT32_MAX keeps them all.
 * A dup into a full table is ERX_ELIMIT. A close frees the entry, a stale one too,
 * and the object goes with its last handle unless it is mapped. A destroy from a task
 * other than the object's creator's, or of an object the root keeps, is ERX_ERIGHTS,
 * and of a group that still has threads ERX_ENOTSUP; a destroy revokes every mapping
 * of the object, and the handles to a destroyed object stay, answering ERX_ESTALE.
 */
int	erx_cap_dup(uint64_t cap, uint32_t mask, uint64_t *copy) ERX_WARN_UNUSED_RESULT;
int	erx_cap_close(erx_cap_t cap) ERX_WARN_UNUSED_RESULT;
int	erx_object_destroy(uint64_t object) ERX_WARN_UNUSED_RESULT;

/*
 * Budgets as records (docs/design-fiasco.md, "Budgets and groups as records"). Only
 * the root carves and resizes; a task's call is ERX_ENOTSUP. A create makes a budget
 * under parent, ERX_CAP_SELF for the root's own or a budget the root holds, with kind
 * ERX_BUDGET_WALL or ERX_BUDGET_ELASTIC, else ERX_EINVAL, and guarantee and cap in pages,
 * recorded and never checked. A resize records the two values; the root's own budget
 * is resized by no one, ERX_ENOTSUP. A watch is ERX_ENOTSUP. A budget goes, at its
 * destroy or its last handle's close, with everything charged to it or to a budget
 * carved from it: its spaces stop and go, and every handle to any of it answers
 * ERX_ESTALE. Every create's budget is ERX_CAP_SELF or ERX_CAP_NULL for the budget
 * the caller's own space is charged to, or a budget handle the caller holds.
 */
int	erx_budget_create(uint64_t parent, uint32_t kind, uint64_t guarantee, uint64_t cap, uint64_t *budget)
	    ERX_WARN_UNUSED_RESULT;
int	erx_budget_resize(uint64_t budget, uint64_t guarantee, uint64_t cap) ERX_WARN_UNUSED_RESULT;
int	erx_budget_watch(uint64_t budget, uint64_t irq, uint64_t threshold) ERX_WARN_UNUSED_RESULT;

/*
 * erx_cap_pass (docs/design-fiasco.md, "Passing a handle"), the creator's case from
 * any task: from is ERX_CAP_SELF and to a live space the caller created. Its n
 * items, at most ERX_MSG_CAPS, are erx_msg_item_t in the calling thread's public UTCB,
 * each a copy or a move of one of the caller's handles with a rights mask. They pass in
 * order, each rewritten there with its value, type and rights in to's table; the first
 * refused stops the pass with its status, and the items before it stay passed for the
 * caller to undo. A call from another space, into the caller's own, or of a space or
 * gate handle is ERX_ENOTSUP.
 */
int	erx_cap_pass(uint64_t from, uint64_t to, uint32_t n) ERX_WARN_UNUSED_RESULT;

/*
 * Fault gates (docs/design-fiasco.md, "Fault gates"): a gate carries the fault and
 * exit records of the spaces made naming it, and nothing else. budget charges it as for every create. A
 * bind's thread is ERX_CAP_SELF_THREAD or a handle of one of the caller's own
 * threads, another task's ERX_ENOTSUP; ERX_CAP_NULL unbinds, and a bind replaces the
 * thread bound before. label is ignored: a record's label is its space's. A destroy
 * drops the gate's records and leaves its spaces with no gate, whose later records
 * are dropped. erx_ipc_wait takes the oldest record of the gates bound to the
 * calling thread into the head of its UTCB's mr, an erx_fault_t, its tag into *tag
 * (an erx_fault_t's words, no items, protocol 0) and its label into *label, or waits for one until the deadline, ERX_ETIMEDOUT; a thread no gate is
 * bound to waits for its deadline.
 */
int	erx_gate_create(uint64_t budget, uint64_t *gate) ERX_WARN_UNUSED_RESULT;
int	erx_gate_bind(uint64_t gate, uint64_t thread, uint64_t label) ERX_WARN_UNUSED_RESULT;
int	erx_ipc_wait(uint64_t wait_by, erx_msgtag_t *tag, uint64_t *label) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_service_call(uint32_t number, const void *request, size_t bytes,
	    erx_fiasco_reply_t *reply);

/*
 * A task's standard output and standard error: the service writes these bytes to the
 * console unchanged, one call per ERX_UTCB_BYTES_MAX. Like the console, it drops what
 * it cannot deliver: a write's result never depends on it.
 */
void	erx_fiasco_task_write(const void *bytes, size_t length);
/*
 * Stores length bytes, at most ERX_UTCB_BYTES_MAX, in the calling thread's public UTCB
 * message words, as erx_debug_log and task_write read them, the last word zero-padded.
 */
void	erx_fiasco_utcb_store_bytes(const void *bytes, size_t length);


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

/*
 * Makes a group record with no home and returns its handle, from any task (the root's
 * stub in group.c, a task's in task_start.c). The root's first also starts the root's
 * dispatcher in it, which makes it the root's own group. parent is ignored: a recorded difference.
 */
int	erx_group_create(uint64_t budget, uint64_t parent, uint64_t *group) ERX_WARN_UNUSED_RESULT;

/*
 * Writes up to max listed objects' labels, at most ERX_MSG_WORDS, into the caller's
 * public UTCB and returns how many, each object once however often it fired. Never
 * blocks. A worker is ERX_ETYPE. Local to the home task (park.c).
 */
int	erx_group_take_ready(uint32_t max) ERX_WARN_UNUSED_RESULT;

/*
 * IRQ objects (docs/design-fiasco.md, "Interrupts and readiness"): kind is
 * ERX_IRQ_SOFT, a doorbell, which any task makes, ERX_IRQ_LINE with selector the line,
 * or ERX_IRQ_MSI with selector 0, the lowest free line of the manifest's MSI frame
 * (docs/design-pcie.md, "The MSI frame on Fiasco"), which only the root makes; resource
 * is ignored. An MSI's message is the frame's doorbell and the line's interrupt id, and
 * every other kind's is zero. A line the kernel will not attach, taken or not there, is
 * ERX_EBUSY; an object past the machine's ERX_FIASCO_IRQS_MAX, ERX_ENOMEM; an MSI when
 * every line of the frame has an object, ERX_ELIMIT; a task's line or MSI, or an MSI on
 * a platform without a frame, ERX_ENOTSUP; an MSI that names a selector, ERX_EINVAL.
 */
int	erx_irq_create(uint64_t budget, uint64_t resource, uint32_t kind, uint64_t selector,
	    uint64_t *irq, erx_msi_message_t *message) ERX_WARN_UNUSED_RESULT;
/*
 * Binds the object to the group, or ERX_CAP_SELF for the caller's home, with the label
 * its deliveries report; a line stays masked until the first ack after the bind. A bind waits until the group has a
 * home with a dispatcher. Binding a bound object to its group again moves its label; to
 * another group, ERX_ENOTSUP. A group's 65th object is ERX_ELIMIT. A group of ERX_CAP_NULL
 * unbinds it. A task other than the root names only the group it is the home of or a
 * group it created, as the target and as the group a bound object is in, and any other
 * is ERX_ETYPE. The object needs BIND and the group SIGNAL, else ERX_ERIGHTS. The target may
 * instead be a thread of the caller's own task (CONFIGURE), whose erx_ipc_wait then returns
 * the label; the thread and the task's home group share the task's 64 entries, and the
 * thread's reaping or its task's stop unbinds the object.
 */
int	erx_irq_bind(uint64_t irq, uint64_t target, uint64_t label) ERX_WARN_UNUSED_RESULT;
/*
 * From any task holding the object. On a bound object, the first ack after the bind lets a line deliver, and each later
 * one lets it deliver again after a delivery; an ack on an unbound object opens nothing, so a driver binds before its
 * first ack, which differs from erXos's kernel, where it unmasks.
 */
int	erx_irq_ack(uint64_t irq) ERX_WARN_UNUSED_RESULT;
int	erx_irq_trigger(uint64_t irq) ERX_WARN_UNUSED_RESULT;

/* how is ERX_END_OFF or ERX_END_RESET; res is ignored. Returns only on a refusal. */
int	erx_machine_end(uint64_t res, uint32_t how);

#ifdef ERX_FIASCO_TEST_HOOKS
#include <stdatomic.h>
#include <stdbool.h>

/*
 * See service.c and service_task.c: the start step to fail, whether the capabilities of the
 * root's own thread a handle names are gone (false for any other value),
 * whether every free pair of the slot pool reads empty, and how many pairs are free.
 */
extern _Atomic uint32_t erx_fiasco_test_start_fails;
bool erx_fiasco_test_thread_caps_gone(uint64_t);
bool erx_fiasco_test_pool_slots_gone(void);
uint32_t erx_fiasco_test_pool_free(void);
uint64_t erx_fiasco_test_dropped(void);
/* Every byte erx_image_map has copied from the archive into a space (service_task.c). */
uint64_t erx_fiasco_test_image_copied(void);
/* Every message the service received: a direct ring or ack leaves it unchanged. */
uint64_t erx_fiasco_test_received(void);
uint32_t erx_fiasco_test_cpu_count(void);
int erx_fiasco_test_thread_priority(uint32_t, uint32_t, uint64_t);
/*
 * The cheapest call Fiasco answers alone (docs/design-bench.md, "3. `nullcall`: the
 * decoder-refusal round trip"): an IPC call to the empty slot 0, which Fiasco answers
 * from its capability lookup without reaching an object (kernel/src/kern/syscalls.cpp,
 * sys_ipc_wrapper). Its result is Fiasco's IPC error, ERX_FIASCO_TEST_EMPTY_SLOT_ERROR
 * (l4sys's L4_IPC_ENOT_EXISTENT) for an empty slot.
 */
#define ERX_FIASCO_TEST_EMPTY_SLOT_ERROR	UINT64_C(4)
uint64_t erx_fiasco_test_empty_slot_call(void);
/*
 * See service_stubs.c: while set, erx_fiasco_test_hold is called after every empty take of a
 * wait, on the waiting thread, and erx_fiasco_test_take_hold, taken out of the hook, by the next
 * wait to receive a notice, before its take.
 */
typedef void (*erx_fiasco_test_hold_t)(void);
extern _Atomic(erx_fiasco_test_hold_t) erx_fiasco_test_hold;
extern _Atomic(erx_fiasco_test_hold_t) erx_fiasco_test_take_hold;
/*
 * Fiasco's answer to a UTCB area of 2^order bytes at address in the root's space: 0 when it
 * grants the area, ERX_FIASCO_TEST_KU_MEM_REFUSED (l4sys's -L4_EINVAL) when it refuses one
 * whose kernel alias could differ from the address in bits 12 and 13 (docs/design-fiasco.md,
 * "Congruent UTCB areas").
 */
#define ERX_FIASCO_TEST_KU_MEM_REFUSED	INT64_C(-22)
int64_t erx_fiasco_test_ku_mem_add(uint64_t, unsigned);
/* Places at Fiasco's last object-space slot and past it (irq.c); NULL, or the failure line. */
const char	*erx_fiasco_test_object_space_probe(uint64_t irq);
/*
 * The words of the root's UTCB area that a message the kernel let run past the service
 * thread's message registers would reach and nothing else writes (the system-call fuzz
 * campaign's UTCB canary, test/guest/syscall_fuzz/guest.c): the service thread's buffer
 * registers from the first the kernel's page fault IPC leaves alone, and the first words
 * of the next slot of the area, the watchdog thread's, unused in a root that starts none.
 * Valid once the service has started.
 */
typedef struct {
	volatile uint64_t	*br;
	uint32_t		 br_words;
	volatile uint64_t	*next;
	uint32_t		 next_words;
} erx_fiasco_test_utcb_watch_t;
erx_fiasco_test_utcb_watch_t erx_fiasco_test_utcb_watch(void);
/*
 * How many of a task's messages the decoder refused (erx_fiasco_wire_decode): the root's
 * for ERX_CAP_SELF, else the task a space handle of the root's names, until its join;
 * UINT64_MAX for a handle that names none.
 */
uint64_t erx_fiasco_test_refused(uint64_t space);
#endif

#endif /* ERX_FIASCO_SERVICE_H */
