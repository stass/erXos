/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The end path (docs/design-fiasco.md, "The end path"), and the effects the crash
 * codec asks of it. Best effort, with no lock. No thread is stopped first. An end on the
 * thread that owns the debug log (erx_fiasco_log_owned) first writes the records that
 * wait for a reader to the console, so none is lost; on any other thread a write to the
 * ring may be under way, so the ring is skipped, and the watchdog's end writes only its
 * frame. Every end names its cause, which with the handoff's boot value decides how it
 * ends (end_how.c): it
 * writes its last line, erx: end off or erx: end reset, and only a requested power-off
 * and, on a boot that is not a trial, a release's refusal of a short seed turn the
 * machine off. machine_end is static, so nothing ends the machine without a
 * cause.
 */

#include <l4/sys/consts.h>
#include <l4/sys/ipc.h>
#include <l4/sys/platform_control.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/core/crash.h"
#include "erx/core/debug_log.h"
#include "erx/core/effects.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/end_how.h"
#include "liberx/backend/fiasco/end_record.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/end.h"
#include "liberx/backend/fiasco/service.h"

/* A refused boot's line, as long as the root's other lines (root.c). */
#define END_LINE_MAX	640u

static _Atomic uint32_t end_taken;
static _Alignas(ERX_CRASH_BUFFER_ALIGN) uint8_t end_record[ERX_CRASH_SIZE];
static _Alignas(ERX_CRASH_BUFFER_ALIGN) uint8_t end_scratch[ERX_CRASH_SCRATCH_BYTES];
/*
 * The first caller goes on; every other sleeps. The winner closes the kernel's route at
 * once, so the ring's lines reach the UART ahead of the end's own first line, and
 * every line the kernel prints from here on goes there (docs/design-fiasco.md,
 * "The kernel's lines").
 */
static void
end_take(void)
{
	if (atomic_exchange_explicit(&end_taken, 1, memory_order_acq_rel) != 0)
		erx_fiasco_sleep_forever();
	erx_fiasco_console_close();
}

bool
erx_fiasco_end_taken(void)
{
	return (atomic_load_explicit(&end_taken, memory_order_acquire) != 0);
}

/*
 * The machine's end, which under -no-reboot QEMU turns into its own exit,
 * whichever is asked, so its last line, erx: end off or erx: end reset, is what
 * tells a test which end it took, as erXos's kernel's last line does
 * (docs/design-kernel.md, "Ending the machine"). A kernel that returns from the
 * call has no way to do it, so the thread sleeps and the harness's deadline
 * reports the boot as hung. An end after the root's crash record, of cause RECORDED,
 * asks the kernel for a reset after a record, with the cause and end_record's address,
 * so the kernel stops every CPU and names the cause before it resets
 * (docs/design-fiasco.md, "The end path"); RECORDED is zero for every other end. A
 * request the kernel refuses (a cause it does not take, such as a watchdog's panic)
 * falls back to the plain reset, so the end still resets.
 */
static _Noreturn void
machine_end(erx_fiasco_end_cause_t cause, uint32_t recorded)
{
	static const char off[] = "erx: end off\n";
	static const char reset[] = "erx: end reset\n";
	const bool reboot = erx_fiasco_end_how(cause, erx_fiasco_end_boot_value()) == ERX_END_RESET;

	if (reboot)
		erx_fiasco_console_write(reset, sizeof(reset) - 1);
	else
		erx_fiasco_console_write(off, sizeof(off) - 1);
	if (reboot && recorded != 0) {
		l4_msg_regs_t *const mr = l4_utcb_mr();

		mr->mr[0] = ERX_FIASCO_PFC_SHUTDOWN;
		mr->mr[1] = ERX_FIASCO_PFC_SHUTDOWN_RECORD;
		mr->mr[ERX_FIASCO_PFC_SHUTDOWN_CAUSE_WORD] = recorded;
		mr->mr[ERX_FIASCO_PFC_SHUTDOWN_ADDRESS_WORD] = (l4_umword_t)(uintptr_t)end_record;
		(void)l4_ipc_call(L4_BASE_ICU_CAP, l4_utcb(),
		    l4_msgtag(L4_PROTO_PLATFORM_CTL, ERX_FIASCO_PFC_SHUTDOWN_RECORD_WORDS, 0, 0), L4_IPC_NEVER);
	}
	(void)l4_platform_ctl_system_shutdown(L4_BASE_ICU_CAP, reboot ? 1 : 0);
	erx_fiasco_sleep_forever();
}

_Noreturn void
erx_fiasco_end_watchdog(const erx_watchdog_end_t *end)
{
	static const char message[] = "the watchdog's pet was missed";

	end_take();
	const erx_crash_input_t input = { .cause = end->cause,
	    .boot_value = ERX_BOOT_VALUE_UNKNOWN, .boot_slot = ERX_BOOT_SLOT_NONE,
	    .uptime_ns = end->uptime_ns, .since_pet_ns = end->since_pet_ns, .message = message,
	    .message_length = sizeof(message) - 1 };

	(void)erx_fiasco_end_record_write(input, true, end_record, end_scratch);
	erx_crash_frame_write(end_record, ERX_CRASH_END_WATCHDOG);
	machine_end(ERX_FIASCO_END_PET, end->cause);
}

/* Takes the end, and on the log's owning thread gives the UART back to the early console. */
static void
end_begin(void)
{
	end_take();
	if (erx_fiasco_log_owned())
		erx_debug_log_take_back();
}

_Noreturn void
erx_fiasco_end(erx_fiasco_end_cause_t cause, const erx_fault_t *fault)
{
	static const char fault_text[] = "root task fault";
	static const char halt_text[] = "root task halt";
	uint32_t recorded = 0;

	end_begin();
	if (fault != NULL) {
		/* The root's own stop's record is its halt, its fault the exit (service_task.c). */
		const bool halt = cause == ERX_FIASCO_END_STOP;
		const erx_crash_input_t input = { .cause = halt ? ERX_CRASH_CAUSE_HALT : ERX_CRASH_CAUSE_FAULT,
		    .boot_value = ERX_BOOT_VALUE_UNKNOWN, .boot_slot = ERX_BOOT_SLOT_NONE,
		    .uptime_ns = erx_fiasco_clock_ns(), .fault = *fault, .message = halt ? halt_text : fault_text,
		    .message_length = halt ? sizeof(halt_text) - 1 : sizeof(fault_text) - 1 };

		(void)erx_fiasco_end_record_write(input, true, end_record, end_scratch);
		erx_crash_frame_write(end_record, ERX_CRASH_END_FAULT);
		recorded = input.cause;
	}
	machine_end(cause, recorded);
}

/* TEXT, a NUL-terminated fixed string of the root's own, to the console. */
static void
end_say(const char *text)
{
	size_t length = 0;

	while (text[length] != '\0')
		length++;
	erx_fiasco_console_write(text, length);
}

_Noreturn void
erx_fiasco_end_refused(const char *line)
{
	end_begin();
	end_say(line);
	machine_end(ERX_FIASCO_END_REFUSED, 0);
}

/* TEXT after the USED bytes of LINE, cut at END_LINE_MAX. */
static void
end_append(char *line, size_t *used, const char *text)
{
	while (*text != '\0' && *used < END_LINE_MAX)
		line[(*used)++] = *text++;
}

/* The line is whole before it is written, so nothing else on the console falls inside it. */
_Noreturn void
erx_fiasco_end_boot_refused(const char *reason)
{
	char line[END_LINE_MAX];
	size_t used = 0;

	end_begin();
	end_append(line, &used, "erx: root task refused the boot: ");
	end_append(line, &used, reason);
	end_append(line, &used, "\n");
	erx_fiasco_console_write(line, used);
	machine_end(ERX_FIASCO_END_REFUSED, 0);
}

/* Buffers of its own: the watchdog's end may run at the same time and takes the others. */
void
erx_fiasco_task_crash_write(const erx_fault_t *fault)
{
	static const char message[] = "task fault";
	static _Alignas(ERX_CRASH_BUFFER_ALIGN) uint8_t record[ERX_CRASH_SIZE];
	static _Alignas(ERX_CRASH_BUFFER_ALIGN) uint8_t scratch[ERX_CRASH_SCRATCH_BYTES];
	const erx_crash_input_t input = { .cause = ERX_CRASH_CAUSE_FAULT,
	    .boot_value = ERX_BOOT_VALUE_UNKNOWN, .boot_slot = ERX_BOOT_SLOT_NONE,
	    .uptime_ns = erx_fiasco_clock_ns(), .fault = *fault, .message = message,
	    .message_length = sizeof(message) - 1 };

	(void)erx_fiasco_end_record_write(input, false, record, scratch);
	erx_crash_frame_write(record, ERX_CRASH_END_TASK);
}

/*
 * The cores' one caller in a root is one thread, the service, or a probe's one thread
 * with no service (log.c), so the debug log's lock is empty, and an end drains the ring
 * only on that thread.
 */
void
erx_effect_log_lock(void)
{
}

void
erx_effect_log_unlock(void)
{
}

uint64_t
erx_effect_clock_ns(void)
{
	return (erx_fiasco_clock_ns());
}

void
erx_effect_console_write(const char *line, size_t length)
{
	erx_fiasco_console_write(line, length);
}
