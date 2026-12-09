/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root service's thread: the root's first steps up to it, its loop, and the
 * calls' bodies. It runs each body, and each piece of a stopped task's teardown, to
 * its end before the next receive, so what only it touches needs no lock, and a body
 * never sends a request. A fault is one
 * more message, not answered while its task lives: every committed page is already mapped, so the
 * fault of a root thread ends the machine, and a task's goes to its fault gate or,
 * with none, ends the task. The
 * service's own fault goes to sigma0, which repairs nothing: a recorded gap.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include <l4/sigma0/sigma0.h>
#include <l4/sys/consts.h>
#include <l4/sys/err.h>
#include <l4/sys/factory.h>
#include <l4/sys/ipc.h>
#include <l4/sys/scheduler.h>
#include <l4/sys/task.h>
#include <l4/sys/thread.h>
#include <l4/sys/utcb.h>

#include "erx/abi.h"
#include "erx/core/debug_log.h"
#include "erx/core/dispatch.h"
#include "liberx/backend/core/object_info.h"
#include "liberx/backend/core/trace_ring.h"
#include "liberx/backend/fiasco/band.h"
#include "liberx/backend/fiasco/budget.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/entropy.h"
#include "liberx/backend/fiasco/exception.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/fault_gate.h"
#include "liberx/backend/fiasco/fault_gate_impl.h"
#include "liberx/backend/fiasco/group.h"
#include "liberx/backend/fiasco/group_impl.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#include "liberx/backend/fiasco/reply_slots.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/service_effects.h"
#include "liberx/backend/fiasco/service_receive.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/slice.h"
#include "liberx/backend/fiasco/service_wire.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/thread_impl.h"
#include "liberx/backend/fiasco/time.h"
#include "liberx/backend/fiasco/trace.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_impl.h"

#define SERVICE_STACK_BYTES	16384u
/* A thread the fault cannot name. */
#define SERVICE_THREAD_UNKNOWN	UINT64_MAX
/* The fault word's low bits say how the page was touched. */
#define SERVICE_FAULT_ACCESS	UINT64_C(7)

_Static_assert(L4_PROTO_PAGE_FAULT == ERX_FIASCO_WIRE_PAGE_FAULT, "Fiasco's page fault protocol");
_Static_assert(L4_PROTO_EXCEPTION == ERX_FIASCO_WIRE_EXCEPTION, "Fiasco's exception protocol");
_Static_assert(L4_UTCB_EXCEPTION_REGS_SIZE == ERX_FIASCO_WIRE_EXCEPTION_WORDS, "Fiasco's exception length");

/*
 * Only the test suites' images, built with ERX_FIASCO_TEST_HOOKS, have this hook: the step of
 * a start to fail, 1 to 3 in the order they run, with 0 failing none.
 */
#ifdef ERX_FIASCO_TEST_HOOKS
_Atomic uint32_t erx_fiasco_test_start_fails;
#define SERVICE_START_FAILS(step) \
	(atomic_load_explicit(&erx_fiasco_test_start_fails, memory_order_relaxed) == (step))
#else
#define SERVICE_START_FAILS(step) false
#endif

extern char erx_fiasco_image_start[];
extern char erx_fiasco_image_end[];

static void	service_main(void);
static bool	service_message(l4_msgtag_t, l4_umword_t, const l4_msg_regs_t *, erx_fiasco_reply_t *);
static int	service_thread_target(const erx_fiasco_caller_t *, const erx_fiasco_arg_thread_t *, uint32_t *, uint32_t *);
static bool	service_thread_steps(uint32_t, uint32_t, uint64_t);
static l4_sched_param_t service_sched_param(uint32_t, uint32_t);
static uint64_t service_cpus_online(void);
static const char *service_thread_table_init(void);
static bool	service_log_window_valid(uint64_t, uint64_t);
static int service_log_reply(const erx_log_copy_result_t *, erx_fiasco_reply_t *);
static void service_log_kernel_lines(void);
static const char *service_start(void);
static bool	service_failed(l4_msgtag_t);
static l4_cap_idx_t service_reply_cap(uint32_t);
static void	service_replies_empty(l4_utcb_t *);
static void	service_fault(uint32_t, const erx_fault_t *);
static void	service_page_fault(const l4_msg_regs_t *, uint32_t);
static void	service_exception(const l4_exc_regs_t *, uint32_t);

static _Alignas(16) uint8_t service_stack[SERVICE_STACK_BYTES];
/* The service thread's UTCB, set before it runs and never again. */
static l4_utcb_t *service_utcb;
/* What the boot handoff said of the machine: written once, before the service thread exists. */
static bool	service_boot_known;
static uint8_t	service_build[sizeof(((erx_info_facts_t *)0)->build)];
static uint32_t	service_boot_value;
_Static_assert(sizeof(service_build) == sizeof(((erx_boot_handoff_view_t *)0)->build_id),
    "the machine report's build identifier is the handoff's");
/* Which explicit reply slot the next receive fills, and which hold faults (reply_slots.h). */
static erx_fiasco_reply_slots_t service_replies;
/* Counted, never printed: a label naming no live task. */
static _Atomic uint64_t service_dropped;
/* Counted, never printed: every message the service received, a request, a fault or a drop. */
static _Atomic uint64_t service_received;

/* The gate and the service thread sit past the root's window of IRQ slots (thread.h). */
uint64_t
erx_fiasco_service_gate(void)
{
	return (erx_fiasco_root_slot_cap(ERX_FIASCO_SLOT_SERVICE_GATE));
}

uint64_t
erx_fiasco_service_thread(void)
{
	return (erx_fiasco_root_slot_cap(ERX_FIASCO_SLOT_SERVICE_THREAD));
}

/* In a root, the service thread alone runs the debug log's cores (erx_fiasco_debug_log_body). */
bool
erx_fiasco_log_owned(void)
{
	return (l4_utcb() == service_utcb);
}

void
erx_fiasco_service_boot(const erx_boot_handoff_view_t *handoff)
{
	__builtin_memcpy(service_build, handoff->build_id, sizeof(service_build));
	service_boot_value = handoff->boot.value;
	service_boot_known = true;
}

const char *
erx_fiasco_root_up(const void *archive, size_t archive_bytes, uint64_t dma_bytes,
    erx_fiasco_seeds_t *seeds, erx_entropy_rule_t rule, const erx_grant_effective_t *system)
{
	const erx_share_t unread = { .cpuset = UINT64_MAX, .quota_ns = ERX_QUOTA_NONE, .slice_us = ERX_FIASCO_ROOT_SLICE_US };
	erx_grant_effective_t every_cpu;
	const char *reason;

	/*
	 * sigma0's RAM request maps read, write and execute whatever the page's
	 * sub-type says, which the archive's read-only pages must not get: it stays on
	 * the fault path, and the touch below is what maps it.
	 */
	if (l4sigma0_map_mem(L4_BASE_PAGER_CAP, (l4_addr_t)erx_fiasco_image_start,
	    (l4_addr_t)erx_fiasco_image_start,
	    (l4_addr_t)(erx_fiasco_image_end - erx_fiasco_image_start)) != 0)
		return ("image: sigma0 refused to map the root's own pages");
	for (size_t offset = 0; offset < archive_bytes; offset += ERX_PAGE_SIZE)
		(void)*(const volatile uint8_t *)((const char *)archive + offset);

	reason = erx_fiasco_vm_init(dma_bytes);
	if (reason != NULL)
		return (reason);
	reason = service_thread_table_init();
	if (reason != NULL)
		return (reason);
	erx_fiasco_entropy_init(seeds, rule);
	if (system == NULL) {
		reason = erx_grant_effective(&unread, service_cpus_online(), &every_cpu);
		if (reason != NULL)
			return (reason);
		system = &every_cpu;
	}
	reason = erx_fiasco_task_table_init(system);
	if (reason != NULL)
		return (reason);
	reason = erx_fiasco_time_init();
	if (reason != NULL)
		return (reason);
	reason = service_start();
	if (reason != NULL)
		return (reason);
	return (erx_fiasco_reaper_start());
}

/* What a boot whose kernel refused map_trace prints; it reads no kernel trace. */
static const char trace_refused[] = "trace: the kernel refused its trace rings' window; no kernel trace this boot\n";

/*
 * The root's thread table: its pages, its native UTCB slots, and the first thread's
 * semaphore; its locks' semaphores, before a second thread can contend for one; then the
 * root's trace ring, and the window onto the kernel's.
 */
static const char *
service_thread_table_init(void)
{
	const uint64_t table = (uint64_t)(uintptr_t)erx_fiasco_thread_record(0);
	l4_fpage_t area = l4_fpage(erx_fiasco_thread_native_slot(0), ERX_FIASCO_UTCB_AREA_ORDER, L4_FPAGE_RW);
	uint64_t reserved;

	if (erx_fiasco_vm_body(ERX_FIASCO_TASK_ROOT, ERX_BACKEND_VM_RESERVE, table, ERX_FIASCO_TASK_AREA_BYTES, ERX_VM_FIXED,
	    &reserved) != ERX_OK ||
	    erx_fiasco_vm_body(ERX_FIASCO_TASK_ROOT, ERX_BACKEND_VM_COMMIT, table, ERX_FIASCO_TASK_AREA_BYTES, 0, NULL) != ERX_OK)
		return ("threads: no memory for the thread table");
	if (erx_fiasco_charge_ku_mem(L4_BASE_TASK_CAP, area) != ERX_OK)
		return ("threads: the kernel refused the UTCB area");
	if (erx_fiasco_charge_semaphore(erx_fiasco_thread_semaphore_cap(0)) != ERX_OK)
		return ("threads: the kernel refused the first thread's semaphore");
	for (uint32_t lock = 0; lock < ERX_FIASCO_TASK_LOCKS; lock++)
		if (erx_fiasco_charge_semaphore(erx_fiasco_task_lock_cap(ERX_FIASCO_TASK_ROOT, lock)) != ERX_OK)
			return ("threads: the kernel refused a task lock's semaphore");
	if (erx_fiasco_charge_semaphore(erx_fiasco_root_slot_cap(ERX_FIASCO_SLOT_TRACE_LOCK)) != ERX_OK ||
	    erx_fiasco_charge_semaphore(erx_fiasco_root_slot_cap(ERX_FIASCO_SLOT_MAILBOX_LOCK)) != ERX_OK)
		return ("threads: the kernel refused a root lock's semaphore");
	erx_fiasco_thread_first_init();
	erx_trace_ring_touch();
	if (!erx_fiasco_trace_window_map())
		erx_fiasco_console_write(trace_refused, sizeof(trace_refused) - 1);
	return (NULL);
}

static bool
service_failed(l4_msgtag_t tag)
{
	return (l4_error(tag) < 0);
}

/*
 * The service keeps sigma0 as its pager, so its own fault never reaches itself,
 * and takes the free slot of the kernel-given UTCB area: it holds no thread index.
 */
static const char *
service_start(void)
{
	/* At the root's row's level and quantum, the base: it takes the locks every configured domain's threads take. */
	const l4_sched_param_t param = service_sched_param(ERX_FIASCO_TASK_ROOT, 0);

	if (erx_fiasco_charge_thread(erx_fiasco_service_thread()) != ERX_OK)
		return ("service: the kernel refused its thread");
	l4_thread_control_start();
	l4_thread_control_pager(L4_BASE_PAGER_CAP);
	l4_thread_control_exc_handler(L4_BASE_PAGER_CAP);
	service_utcb = (l4_utcb_t *)((char *)l4_utcb() + L4_UTCB_OFFSET);
	l4_thread_control_bind(service_utcb, L4_BASE_TASK_CAP);
	if (service_failed(l4_thread_control_commit(erx_fiasco_service_thread())))
		return ("service: the kernel refused its thread's control");
	if (erx_fiasco_charge_gate(erx_fiasco_service_gate(), erx_fiasco_service_thread(),
	    ERX_FIASCO_TASK_ROOT << ERX_FIASCO_WIRE_LABEL_SHIFT) != ERX_OK)
		return ("service: the kernel refused the root's gate");

	l4_thread_control_start();
	l4_thread_control_pager(erx_fiasco_service_gate());
	l4_thread_control_exc_handler(erx_fiasco_service_gate());
	if (service_failed(l4_thread_control_commit(L4_BASE_THREAD_CAP)))
		return ("service: the kernel refused the root's new pager");

	if (service_failed(l4_thread_ex_regs(erx_fiasco_service_thread(), (l4_addr_t)service_main,
	    (l4_addr_t)(service_stack + sizeof(service_stack)), 0)))
		return ("service: the kernel refused its registers");
	if (service_failed(l4_scheduler_run_thread(L4_BASE_SCHEDULER_CAP, erx_fiasco_service_thread(), &param)))
		return ("service: the kernel would not run it");
	/* The root's first thread, which Fiasco started at its default priority, joins the service's band. */
	if (service_failed(l4_scheduler_run_thread(L4_BASE_SCHEDULER_CAP, L4_BASE_THREAD_CAP, &param)))
		return ("service: the kernel would not move the first thread to the root band");
	return (NULL);
}

/*
 * The loop (docs/design-fiasco.md, "The root service"). After each message, and while a
 * stopped task's teardown is pending after each receive that found none, the service
 * runs one piece of the teardown, then ends what the message or the piece marked and
 * empties the reply slot of every fault whose task has stopped, before it answers or
 * receives. It answers each message but a fault from the reply slot the message came
 * in, and receives the next into that slot; a fault's slot waits for its task's stop
 * (reply_slots.h), so no receive fills a slot that still holds a caller. While a
 * teardown is pending every receive has a zero timeout, and one that finds no message
 * first gives the CPU to the ready threads of the service's level, the base, so the
 * threads it answered, the root's and every configured domain's, run before the next
 * piece; app-level threads wait for the service to block. Every receive goes through
 * erx_fiasco_service_receive, which closes the receive window first.
 */
static void
service_main(void)
{
	l4_utcb_t *const utcb = l4_utcb();
	l4_msg_regs_t *const mr = l4_utcb_mr_u(utcb);
	erx_fiasco_reply_t reply;
	l4_umword_t label;
	l4_msgtag_t tag;
	bool answer;

	tag = erx_fiasco_service_receive(utcb, service_reply_cap(service_replies.receive), NULL, false, &label);
	for (;;) {
		answer = false;
		/* An error is no message: a failed reply, a receive that timed out, or a request refused for a map item. */
		if (l4_ipc_error(tag, utcb) == 0)
			answer = service_message(tag, label, mr, &reply);
		else if (erx_fiasco_task_teardown_pending())
			(void)l4_thread_yield();
		erx_fiasco_task_teardown_step();
		erx_fiasco_object_drain();
		service_replies_empty(utcb);
		tag = erx_fiasco_service_receive(utcb, service_reply_cap(service_replies.receive), answer ? &reply : NULL,
		    erx_fiasco_task_teardown_pending(), &label);
	}
}

/*
 * One message the receive took: a request's body, or a fault's. Returns whether the loop
 * answers it, with the answer in *reply. A fault is not answered: its reply slot waits for
 * its task's stop. The loop ends what the body marked.
 */
static bool
service_message(l4_msgtag_t tag, l4_umword_t label, const l4_msg_regs_t *mr, erx_fiasco_reply_t *reply)
{
	const erx_fiasco_wire_input_t input = { .label = label, .tag_label = l4_msgtag_label(tag),
	    .words = (uint32_t)l4_msgtag_words(tag), .task_live = erx_fiasco_task_live, .mr = (const uint64_t *)mr->mr };
	const erx_fiasco_wire_decoded_t decoded = erx_fiasco_wire_decode(&input);

	atomic_fetch_add_explicit(&service_received, 1, memory_order_relaxed);
	switch (decoded.kind) {
	case ERX_FIASCO_WIRE_DROP:
		atomic_fetch_add_explicit(&service_dropped, 1, memory_order_relaxed);
		/* A thread that called is one its task's stop deleted: the answer only empties its slot. */
		*reply = (erx_fiasco_reply_t){ .status = ERX_EDEAD };
		return (true);
	case ERX_FIASCO_WIRE_FAULT_PAGE:
		service_page_fault(mr, decoded.task);
		erx_fiasco_reply_park(&service_replies, decoded.task);
		return (false);
	case ERX_FIASCO_WIRE_FAULT_EXCEPTION:
		service_exception(l4_utcb_exc_u(l4_utcb()), decoded.task);
		erx_fiasco_reply_park(&service_replies, decoded.task);
		return (false);
	case ERX_FIASCO_WIRE_REFUSE:
		atomic_fetch_add_explicit(&erx_fiasco_task(decoded.task)->refused, 1, memory_order_relaxed);
		*reply = (erx_fiasco_reply_t){ .status = decoded.status };
		return (true);
	case ERX_FIASCO_WIRE_REQUEST:
		*reply = (erx_fiasco_reply_t){ .status = 0 };
		reply->status = erx_fiasco_wire_dispatch(&(const erx_fiasco_caller_t){ .task = decoded.task,
		    .thread = decoded.caller }, decoded.call, decoded.request, reply);
		return (true);
	}
	return (false);
}

/*
 * erx_log_read and erx_log_take (docs/design-fiasco.md, "The console"). The window is an
 * address in the root, whose address space the service shares, so it is written in place
 * and a task's read, whose address would name its own space, is refused.
 */
static bool
service_log_window_valid(uint64_t window, uint64_t size)
{
	return (window != 0 && size <= UINT64_MAX - window);
}

/* The reply's three words: the next cursor, the records lost and the bytes written. */
static int
service_log_reply(const erx_log_copy_result_t *copied, erx_fiasco_reply_t *reply)
{
	if (copied->status != ERX_OK)
		return (copied->status);
	reply->first = copied->next_cursor;
	reply->second = copied->lost;
	reply->third = copied->written;
	return (ERX_OK);
}

/* Any reader of the root but the console: a copy from the caller's own cursor. */
int
erx_fiasco_log_read_body(const erx_fiasco_log_read_view_t *request, erx_fiasco_reply_t *reply)
{
	erx_log_copy_result_t copied;

	if (!service_log_window_valid(request->window, request->size))
		return (ERX_EINVAL);
	copied = erx_debug_log_read(request->cursor, (uint8_t *)(uintptr_t)request->window, (size_t)request->size);
	return (service_log_reply(&copied, reply));
}

/*
 * One take of the kernel's ring console, logged: the count of lines it lost as a record of
 * its own, then each line. A take the kernel refuses logs nothing, and the route stays where
 * it was. The records wait for the log's take (erx_debug_log_kernel_line), never the
 * early console, whose write would land in the ring they came from.
 */
static void
service_log_kernel_lines(void)
{
	erx_console_reply_words_t words;
	erx_console_reply_t reply;
	erx_console_loss_text_t loss;
	erx_console_line_t line;
	size_t offset = 0;

	if (!erx_fiasco_console_take(&words) || !erx_console_reply_read(&words, &reply))
		return;
	if (reply.lost != 0) {
		loss = erx_console_loss_text(reply.lost);
		(void)erx_debug_log_kernel_line(loss.bytes, loss.length);
	}
	while (erx_console_reply_next_line(&reply, &offset, &line))
		(void)erx_debug_log_kernel_line(line.bytes, line.length);
}

/*
 * The console's read: what neither the early console nor an earlier take had. The first
 * take is the handoff (docs/design-fiasco.md, "The console"), and each later take hands over
 * again, which changes nothing: from the first on the early console
 * writes no record, and records wait in the ring for the next take. The log service makes
 * it as it starts, before the console's driver touches the UART, so the handoff names the
 * console's reader, never an address another device's record could share. Each take also
 * takes the kernel's ring console, the first moving the kernel's lines from the UART to its
 * ring, and logs what it hands over as kernel records ahead of the copy, so the same take
 * carries them (docs/design-fiasco.md, "The kernel's lines").
 */
int
erx_fiasco_log_take_body(const erx_fiasco_log_take_view_t *request, erx_fiasco_reply_t *reply)
{
	erx_log_copy_result_t copied;

	if (!service_log_window_valid(request->window, request->size))
		return (ERX_EINVAL);
	erx_debug_log_hand_to_console();
	service_log_kernel_lines();
	copied = erx_debug_log_take((uint8_t *)(uintptr_t)request->window, (size_t)request->size);
	return (service_log_reply(&copied, reply));
}

/*
 * erx_object_info's topics but group, which erx_object_info answers locally
 * (docs/design-fiasco.md, "Reporting kernel objects"). The facts come from the service's
 * own tables and the kernel, never from a task's memory, and the report is written in
 * place, as erx_log_read's records are, so only the root may ask.
 */
int
erx_fiasco_object_info_body(const erx_fiasco_caller_t *caller, const erx_fiasco_object_info_view_t *request,
    const erx_fiasco_arg_space_t *object)
{
	erx_info_facts_t facts = { 0 };
	uint32_t space = ERX_FIASCO_TASK_ROOT;

	if (request->topic > UINT32_MAX || request->window == 0 || request->size > UINT64_MAX - request->window)
		return (ERX_EINVAL);
	switch (request->topic) {
	case ERX_INFO_MACHINE:
		facts.boot_known = service_boot_known;
		__builtin_memcpy(facts.build, service_build, sizeof(facts.build));
		facts.boot_value = service_boot_value;
		facts.uptime_ns = erx_fiasco_clock_ns();
		facts.pool_pages = erx_fiasco_vm_pool_pages();
		facts.pool_free_pages = erx_fiasco_vm_free_pages();
		/* FALLTHROUGH */
	case ERX_INFO_CPU:
		facts.cpus_online = service_cpus_online();
		break;
	case ERX_INFO_GROUP:
		return (ERX_ENOTSUP);
	case ERX_INFO_BUDGET:
		/* The caller's own budget alone: ERX_CAP_SELF, the one value of a space that names no entry. */
		if (erx_fiasco_arg_absent(object) || erx_fiasco_arg_space_record(object) != NULL)
			return (ERX_ENOTSUP);
		facts.budget_used = erx_fiasco_vm_used_pages();
		break;
	case ERX_INFO_THREAD:
		if (erx_fiasco_arg_absent(object) || erx_fiasco_task_space_live(caller, object, &space) != ERX_OK)
			return (ERX_ENOTSUP);
		erx_fiasco_task_thread_map(space, facts.threads);
		break;
	}
	return (erx_info_report((uint32_t)request->topic, request->index, &facts, (void *)(uintptr_t)request->window,
	    request->size));
}
/*
 * The text stays in the caller's public UTCB, and the kernel's dispatch and log cores
 * read it through the window, loading each word once. Every byte passes their escape,
 * and each line opens with their sequence number and the task's. A long line takes
 * several console writes, so another writer's bytes can fall between them.
 */
int
erx_fiasco_debug_log_body(const erx_fiasco_caller_t *caller, const erx_fiasco_debug_log_view_t *request)
{
	const uint32_t task = caller->task;
	const erx_fiasco_thread_record_t *const record = erx_fiasco_task_record(task, (uint32_t)request->caller);
	const uint64_t args[ERX_TRAP_ARG_COUNT] = { request->len };
	uint64_t results[ERX_TRAP_RESULT_COUNT];

	if (record == NULL)
		return (ERX_EINVAL);
	erx_dispatch(&(erx_sys_caller_t){ .utcb = &record->utcb, .log_rate = &erx_fiasco_task(task)->log_rate, .space = task },
	    ERX_CALL_DEBUG_LOG, args, results);
	return ((int)(int32_t)(uint32_t)results[0]);
}

/*
 * A task's standard output and standard error, which reach the console as the program
 * wrote them (docs/design-fiasco.md, "The console"), for a test task alone: any other
 * task, a domain's or a program's, has no raw way to the console. The bytes stay in the
 * caller's public UTCB, and this copy loads each word once. A program that wants a
 * labelled, escaped record calls erx_debug_log instead.
 */
int
erx_fiasco_task_write_body(const erx_fiasco_caller_t *caller, const erx_fiasco_task_write_view_t *request)
{
	const uint32_t task = caller->task;
	const erx_fiasco_thread_record_t *const record = erx_fiasco_task_record(task, (uint32_t)request->caller);
	char text[ERX_UTCB_BYTES_MAX];

	if (!erx_fiasco_task(task)->test_task)
		return (ERX_ENOTSUP);
	if (record == NULL || request->len > sizeof(text))
		return (ERX_EINVAL);
	for (size_t done = 0; done < request->len; done += sizeof(uint64_t)) {
		const size_t left = request->len - done;
		uint64_t word = 0;

		(void)erx_utcb_mr_load(&record->utcb, done / sizeof(word), &word);
		__builtin_memcpy(text + done, &word, left < sizeof(word) ? left : sizeof(word));
	}
	erx_fiasco_console_write(text, request->len);
	return (ERX_OK);
}

/*
 * Makes the kernel's objects for an index the stub claimed, or for the first thread
 * of a space its creator names, and takes the starting registers from the caller's
 * public UTCB. Everything goes through the window, so the record may be another task's.
 * A task holds its semaphore at the same slot the root's own threads use. A created
 * space takes one first thread from its creator, ever, the caller holding the space's
 * handle: a second create there is ERX_ENOTSUP. The thread joins the group the request
 * names, whose home its task becomes (group.c). The creator's entry to a first thread is
 * charged to the admitted budget. The row keeps whether the thread is an executor, the
 * class an IRQ bind asks about (irq.c), since the task's own record is the task's to write.
 */
int
erx_fiasco_thread_create_body(const erx_fiasco_caller_t *calling, const erx_fiasco_thread_create_view_t *request,
    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_space_t *space, const erx_fiasco_arg_group_t *group_arg,
    erx_fiasco_reply_t *reply)
{
	erx_fiasco_thread_record_t *record;
	const erx_fiasco_thread_record_t *from;
	erx_fiasco_domain_band_t domain;
	erx_fiasco_task_t *row;
	uint64_t *start;
	const uint32_t caller = calling->task;
	uint32_t index, group, task = caller;
	int status;

	if (request->thread_class != ERX_THREAD_CLASS_WORKER && request->thread_class != ERX_THREAD_CLASS_EXECUTOR)
		return (ERX_EINVAL);
	if (erx_fiasco_arg_space_record(space) != NULL) {
		status = erx_fiasco_task_space_live(calling, space, &task);
		if (status != ERX_OK)
			return (status);
		if (task == caller || request->index != 0)
			return (ERX_EINVAL);
		if (erx_fiasco_task(task)->first_made)
			return (ERX_ENOTSUP);
	}
	row = erx_fiasco_task(task);
	if (request->index >= ERX_FIASCO_TASK_THREADS || row->state != ERX_FIASCO_TASK_LIVE ||
	    row->threads[request->index] != ERX_FIASCO_TASK_THREAD_ABSENT)
		return (ERX_EINVAL);
	index = (uint32_t)request->index;
	record = erx_fiasco_task_record(task, index);
	from = erx_fiasco_task_record(caller, (uint32_t)request->caller);
	if (record == NULL || from == NULL)
		return (ERX_EINVAL);
	status = erx_fiasco_group_admit(caller, task, group_arg, &group);
	if (status != ERX_OK)
		return (status);
	/* A task's thread may fault, and its fault takes an entry it has before it runs. */
	if (task != ERX_FIASCO_TASK_ROOT && erx_fiasco_gate_thread_room(task, index) != ERX_OK)
		return (ERX_ENOMEM);
	/* The pair before any Fiasco call, so a full pool is ERX_ENOMEM with nothing created. */
	if (erx_fiasco_task_thread_pair_take(task, index) != ERX_OK)
		return (ERX_ENOMEM);
	if (erx_fiasco_charge_thread(erx_fiasco_task_thread_cap(task, index)) != ERX_OK ||
	    erx_fiasco_charge_semaphore(erx_fiasco_task_semaphore_cap(task, index)) != ERX_OK ||
	    (task != ERX_FIASCO_TASK_ROOT && erx_fiasco_charge_place_semaphore(task, index) != ERX_OK)) {
		erx_fiasco_thread_delete(task, index);
		return (ERX_ENOMEM);
	}
	/* The creator's entry last, so a refusal of it deletes only what this create made. */
	if (task != caller) {
		status = erx_fiasco_object_create(calling, ERX_KIND_NEW_THREAD, budget, erx_fiasco_task_first_fill, &task,
		    &reply->first);
		if (status != ERX_OK) {
			erx_fiasco_thread_delete(task, index);
			return (status);
		}
		row->first_made = true;
	} else {
		reply->first = erx_fiasco_thread_handle(index);
	}

	/* Any slot is a seat of the run, which is fixed for the domain's life, so the row keeps the seat. */
	domain = erx_fiasco_task_domain(task);
	row->seat[index] = (uint8_t)erx_seat(&domain.run,
	    request->slot > ERX_SLOT_NONE ? ERX_SLOT_NONE : (uint32_t)request->slot);
	start = (uint64_t *)(void *)&record->start;
	for (size_t word = 0; word < sizeof(record->start) / sizeof(uint64_t); word++)
		start[word] = atomic_load_explicit(&from->utcb.mr[word], memory_order_relaxed);
	erx_fiasco_task_thread_executor_set(row, index, request->thread_class == ERX_THREAD_CLASS_EXECUTOR);
	row->threads[index] = ERX_FIASCO_TASK_THREAD_CREATED;
	erx_fiasco_group_join(task, group);
	reply->second = erx_fiasco_thread_semaphore_cap(index);
	return (ERX_OK);
}

/*
 * The task and index of the thread a start or an affinity names (docs/design-fiasco.md,
 * "Thread creation"): the first thread of a space the caller created, through the entry
 * admission found, ERX_EINVAL once that space's task is not live; or one of the caller's
 * own threads, as erx_fiasco_arg_thread_own gives it.
 */
static int
service_thread_target(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread, uint32_t *task,
    uint32_t *index)
{
	const uint32_t *const first = erx_fiasco_arg_thread_record(thread);

	if (first == NULL) {
		*task = caller->task;
		return (erx_fiasco_arg_thread_own(caller, thread, index));
	}
	*task = erx_fiasco_task_first_task(*first);
	*index = 0;
	return (erx_fiasco_task_live(*task) ? ERX_OK : ERX_EINVAL);
}

/*
 * If a step fails the thread and semaphore go first, and only then the reply: the
 * thread was never runnable, or the deletion's return means it never reaches user
 * mode again, so the caller may free its stack. A thread starts at its own task's
 * trampoline, whose address its stub sends; a task's first thread starts at the pc of
 * the starting registers its creator wrote, as on erXos's kernel.
 */
int
erx_fiasco_thread_start_body(const erx_fiasco_caller_t *caller, const erx_fiasco_thread_start_view_t *request,
    const erx_fiasco_arg_thread_t *thread)
{
	const erx_fiasco_thread_record_t *record;
	uint32_t index, task;
	uint64_t ip = request->trampoline;
	const int status = service_thread_target(caller, thread, &task, &index);

	if (status != ERX_OK)
		return (status);
	if (erx_fiasco_task(task)->threads[index] != ERX_FIASCO_TASK_THREAD_CREATED)
		return (ERX_EINVAL);
	/* Only a created space's first thread is another task's, since no thread entry passes. */
	if (task != caller->task) {
		record = erx_fiasco_task_record(task, index);
		if (record == NULL)
			return (ERX_EINVAL);
		ip = record->start.regs.pc;
	}

	if (!service_thread_steps(task, index, ip)) {
		erx_fiasco_thread_delete(task, index);
		return (ERX_ENOMEM);
	}
	erx_fiasco_task(task)->threads[index] = ERX_FIASCO_TASK_THREAD_STARTED;
	return (ERX_OK);
}

/* The three steps of a start, in order. The first refusal stops them. */
static bool
service_thread_steps(uint32_t task, uint32_t index, uint64_t ip)
{
	const l4_cap_idx_t cap = erx_fiasco_task_thread_cap(task, index);
	const l4_sched_param_t param = service_sched_param(task, index);

	l4_thread_control_start();
	l4_thread_control_pager(erx_fiasco_task_gate_slot(task));
	l4_thread_control_exc_handler(erx_fiasco_task_gate_slot(task));
	l4_thread_control_bind((l4_utcb_t *)(uintptr_t)erx_fiasco_thread_native_slot(index), erx_fiasco_task_cap(task));
	if (SERVICE_START_FAILS(1) || service_failed(l4_thread_control_commit(cap)))
		return (false);
	if (SERVICE_START_FAILS(2) || service_failed(l4_thread_ex_regs(cap, (l4_addr_t)ip,
	    (l4_addr_t)(uintptr_t)erx_fiasco_thread_record(index), 0)))
		return (false);
	if (SERVICE_START_FAILS(3) || service_failed(l4_scheduler_run_thread(L4_BASE_SCHEDULER_CAP, cap, &param)))
		return (false);
	if (task == ERX_FIASCO_TASK_ROOT)
		erx_fiasco_trace_set_mask(index, param.affinity.map);
	return (true);
}

/*
 * A thread of the task runs at its band's base level, with its domain row's slice as its quantum,
 * at its start and at every move, on one CPU: its seat's in its domain's run if its mask as last
 * set holds it, else that mask's lowest CPU in the domain's set; a thread that set none takes
 * the domain's whole set (docs/design-fiasco.md, "Scheduling"). A one-CPU mask leaves Fiasco
 * no choice, so no thread lands on the root service's CPU unless its seat is there.
 */
static l4_sched_param_t
service_sched_param(uint32_t task, uint32_t index)
{
	const erx_fiasco_task_t *const row = erx_fiasco_task(task);
	const erx_fiasco_domain_band_t domain = erx_fiasco_task_domain(task);
	const uint64_t mask = row->affinity[index] & domain.run.cpuset;
	const uint32_t cpu = erx_seat_cpu(&domain.run, row->seat[index], mask != 0 ? mask : domain.run.cpuset);
	l4_sched_param_t param = l4_sched_param(erx_fiasco_band_levels(row->bands.band).base, domain.slice_us);

	param.affinity = l4_sched_cpu_set(0, 0, (l4_umword_t)1 << cpu);
	return (param);
}

static uint64_t
service_cpus_online(void)
{
	l4_umword_t cpu_max;
	l4_sched_cpu_set_t cpus = l4_sched_cpu_set(0, 0, 0);

	if (service_failed(l4_scheduler_info(L4_BASE_SCHEDULER_CAP, &cpu_max, &cpus)))
		return (0);
	return (cpus.map);
}

/*
 * A thread not started yet takes the mask at its start, and a running one moves now, to the CPU
 * service_sched_param gives within the mask. A mask that names no CPU of the thread's domain's
 * set is ERX_EINVAL and changes nothing (docs/design-fiasco.md, "Scheduling").
 */
int
erx_fiasco_thread_set_affinity_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread,
    uint64_t mask)
{
	erx_fiasco_task_t *row;
	l4_sched_param_t param;
	uint32_t index, task;
	const int status = service_thread_target(caller, thread, &task, &index);

	if (status != ERX_OK)
		return (status);
	row = erx_fiasco_task(task);
	if (row->threads[index] == ERX_FIASCO_TASK_THREAD_ABSENT ||
	    (mask & erx_fiasco_task_domain(task).run.cpuset) == 0)
		return (ERX_EINVAL);
	row->affinity[index] = mask;
	if (row->threads[index] != ERX_FIASCO_TASK_THREAD_STARTED)
		return (ERX_OK);
	if (task == ERX_FIASCO_TASK_ROOT)
		erx_fiasco_trace_set_mask(index, 0);
	param = service_sched_param(task, index);
	if (service_failed(l4_scheduler_run_thread(L4_BASE_SCHEDULER_CAP, erx_fiasco_task_thread_cap(task, index), &param)))
		return (ERX_EINVAL);
	if (task == ERX_FIASCO_TASK_ROOT)
		erx_fiasco_trace_set_mask(index, param.affinity.map);
	return (ERX_OK);
}

/*
 * The reaper's request: the thread, one of the caller's own other than the one the request
 * names as calling, has exited, and asked for this by its record.
 */
int
erx_fiasco_thread_reap_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread)
{
	uint32_t index;
	const int status = erx_fiasco_arg_thread_own(caller, thread, &index);

	if (status != ERX_OK)
		return (status);
	if (index == caller->thread || erx_fiasco_task(caller->task)->threads[index] != ERX_FIASCO_TASK_THREAD_STARTED)
		return (ERX_EINVAL);
	erx_fiasco_thread_delete(caller->task, index);
	return (ERX_OK);
}

/*
 * The thread and its semaphore go in one kernel call, behind one grace period. Once it
 * returns the thread never reaches user mode again and their pair is free.
 */
void
erx_fiasco_thread_delete(uint32_t task, uint32_t index)
{
	erx_fiasco_task_t *const row = erx_fiasco_task(task);
	const uint64_t caps[] = { erx_fiasco_task_thread_cap(task, index), erx_fiasco_task_semaphore_cap(task, index) };

	row->threads[index] = ERX_FIASCO_TASK_THREAD_ABSENT;
	row->affinity[index] = 0;
	erx_fiasco_irq_thread_gone(task, index);
	erx_fiasco_gate_thread_gone(task, index);
	if (task == ERX_FIASCO_TASK_ROOT)
		erx_fiasco_trace_set_mask(index, 0);
	erx_fiasco_caps_delete(caps, sizeof(caps) / sizeof(caps[0]));
	erx_fiasco_task_thread_pair_free(task, index);
}

uint64_t
erx_fiasco_cpus_online(void)
{
	return (service_cpus_online());
}

#ifdef ERX_FIASCO_TEST_HOOKS
_Static_assert(ERX_FIASCO_TEST_KU_MEM_REFUSED == -L4_EINVAL, "Fiasco's refusal of a UTCB area");

/* Adds a UTCB area to the root's own space; an area Fiasco grants stays there for the root's life. */
int64_t
erx_fiasco_test_ku_mem_add(uint64_t address, unsigned order)
{
	l4_fpage_t area = l4_fpage(address, order, L4_FPAGE_RW);

	return (erx_fiasco_charge_test_ku_mem(area));
}

/*
 * A tag counts words and items in six bits each, and each item takes two words, so a
 * message run past the service thread's message registers ends at word
 * TEST_TAG_COUNT_MAX + 2 * (TEST_TAG_COUNT_MAX - 1) of its UTCB: over the buffer
 * descriptor, the buffer registers and the thread control registers, and on into the
 * next slot of the area (service_start binds the service to the area's second slot, so
 * the next is its third, inside the area). The kernel's page fault IPC rewrites the
 * descriptor and the buffer registers before TEST_UTCB_BR_FIRST, so those, and the
 * thread control registers, are not watched.
 */
#define TEST_TAG_COUNT_MAX	63u
#define TEST_UTCB_WORDS		(L4_UTCB_OFFSET / sizeof(uint64_t))
#define TEST_UTCB_REACH_WORDS	(TEST_TAG_COUNT_MAX + 2u * (TEST_TAG_COUNT_MAX - 1u) + 1u)
#define TEST_UTCB_BR_FIRST	2u
_Static_assert(TEST_UTCB_REACH_WORDS > TEST_UTCB_WORDS && TEST_UTCB_REACH_WORDS - TEST_UTCB_WORDS < TEST_UTCB_WORDS,
    "a write runs into the next slot only");

erx_fiasco_test_utcb_watch_t
erx_fiasco_test_utcb_watch(void)
{
	volatile uint64_t *const br = (volatile uint64_t *)l4_utcb_br_u(service_utcb)->br;

	return ((erx_fiasco_test_utcb_watch_t){
		.br = br + TEST_UTCB_BR_FIRST,
		.br_words = (uint32_t)(sizeof(l4_utcb_br_u(service_utcb)->br) / sizeof(uint64_t) - TEST_UTCB_BR_FIRST),
		.next = (volatile uint64_t *)(void *)((char *)service_utcb + L4_UTCB_OFFSET),
		.next_words = (uint32_t)(TEST_UTCB_REACH_WORDS - TEST_UTCB_WORDS),
	});
}

bool
erx_fiasco_test_thread_caps_gone(uint64_t thread)
{
	uint32_t index;

	if (!erx_fiasco_thread_handle_index(thread, &index))
		return (false);
	return (l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, erx_fiasco_task_thread_cap(ERX_FIASCO_TASK_ROOT, index))) == 0 &&
	    l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, erx_fiasco_thread_semaphore_cap(index))) == 0);
}

uint64_t
erx_fiasco_test_dropped(void)
{
	return (atomic_load_explicit(&service_dropped, memory_order_relaxed));
}

uint64_t
erx_fiasco_test_received(void)
{
	return (atomic_load_explicit(&service_received, memory_order_relaxed));
}

uint32_t
erx_fiasco_test_cpu_count(void)
{
	return ((uint32_t)__builtin_popcountll(service_cpus_online()));
}

/* Raises a root thread above its CPU's others, at the root's quantum, which is how the suite sees where it runs. */
int
erx_fiasco_test_thread_priority(uint32_t index, uint32_t priority, uint64_t mask)
{
	l4_sched_param_t param = l4_sched_param(priority, erx_fiasco_task_domain(ERX_FIASCO_TASK_ROOT).slice_us);

	param.affinity = l4_sched_cpu_set(0, 0, mask);
	return (service_failed(l4_scheduler_run_thread(L4_BASE_SCHEDULER_CAP, erx_fiasco_thread_cap(index), &param)) ?
	    ERX_EINVAL : ERX_OK);
}
#endif

/* Explicit reply slot n's selector: its index above Fiasco's capability flags, with no special bit. */
static l4_cap_idx_t
service_reply_cap(uint32_t slot)
{
	return ((l4_cap_idx_t)slot << L4_CAP_SHIFT);
}

/*
 * Answers, with nothing, each fault whose task has stopped. The stop deleted the faulting
 * thread, so the answer resumes nothing and only empties the slot for a later receive.
 */
static void
service_replies_empty(l4_utcb_t *utcb)
{
	uint32_t slot;

	while (erx_fiasco_reply_take(&service_replies, erx_fiasco_task_live, &slot))
		(void)l4_ipc_reply(service_reply_cap(slot), utcb, l4_msgtag(0, 0, 0, 0), L4_IPC_SEND_TIMEOUT_0);
}

/* The root's fault resets the machine; a task's goes to its fault gate, or ends only the task. */
static void
service_fault(uint32_t task, const erx_fault_t *fault)
{
	if (task == ERX_FIASCO_TASK_ROOT)
		erx_fiasco_end(ERX_FIASCO_END_FAULT, fault);
	erx_fiasco_task_fault(task, fault);
}

static void
service_page_fault(const l4_msg_regs_t *mr, uint32_t task)
{
	const erx_fault_t fault = { .kind = ERX_FAULT_MEMORY,
	    .cause = (uint32_t)(mr->mr[0] & SERVICE_FAULT_ACCESS), .addr = mr->mr[0] & ~SERVICE_FAULT_ACCESS,
	    .pc = mr->mr[1], .thread = SERVICE_THREAD_UNKNOWN, .space = task };

	service_fault(task, &fault);
}

static void
service_exception(const l4_exc_regs_t *regs, uint32_t task)
{
	const erx_fault_t fault = { .kind = erx_fiasco_exception_kind(regs->err),
	    .cause = (uint32_t)regs->err, .addr = erx_fiasco_exception_addr(regs->err, regs->pfa),
	    .pc = regs->pc, .thread = SERVICE_THREAD_UNKNOWN, .space = task };

	service_fault(task, &fault);
}
