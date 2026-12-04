/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test-task launcher in the root (docs/design-fiasco.md, "The call table"): a
 * task from a boot-image program, started, and later waited for. It uses the
 * ordinary calls but two of the backend's own: the create, which marks the task as a
 * test task whose task_write reaches the console ("The console"), and the wait, as a
 * task has no exit record.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/pack.h"
#include "liberx/backend/fiasco/launcher.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/umtx.h"

/* A test task's handles: room enough for any test, and pages are taken only as they fill. */
#define LAUNCHER_CAP_LIMIT	4096u

static bool	launcher_path_equal(const uint8_t *, size_t, const char *);
static int	launcher_space_create(uint32_t, uint64_t *);

static bool
launcher_path_equal(const uint8_t *path, size_t length, const char *wanted)
{
	size_t index = 0;

	while (index < length && wanted[index] != '\0' && path[index] == (uint8_t)wanted[index])
		index++;
	return (index == length && wanted[index] == '\0');
}

/*
 * erx_space_create of a child of the root, charged to the root's own budget, with no fault gate,
 * marked as a test task: test_space_create, whose fault alone admits ERX_CAP_NULL.
 */
static int
launcher_space_create(uint32_t flags, uint64_t *space)
{
	const erx_fiasco_space_create_request_t request = { .caller = erx_fiasco_thread_self()->index,
	    .budget.raw = ERX_CAP_SELF, .parent.raw = ERX_CAP_SELF, .fault.raw = ERX_CAP_NULL, .flags = flags,
	    .cap_limit = LAUNCHER_CAP_LIMIT };
	erx_fiasco_reply_t reply;
	const int status = erx_fiasco_service_call(ERX_FIASCO_CALL_TEST_SPACE_CREATE, &request, sizeof(request), &reply);

	if (status == ERX_OK)
		*space = reply.first;
	return (status);
}

int
erx_fiasco_launcher_find(const erx_pack_view_t *view, const char *path, uint32_t *entry)
{
	for (uint32_t index = 0; index < view->header.nentries; index++) {
		const uint8_t *name;
		size_t length;

		if (erx_pack_path_at(view, index, &name, &length) && launcher_path_equal(name, length, path)) {
			*entry = index;
			return (ERX_OK);
		}
	}
	return (ERX_EINVAL);
}

int
erx_fiasco_launch(uint32_t entry, uint32_t flags, uint64_t argument, uint64_t *task)
{
	uint64_t space, pc;
	int status = erx_fiasco_launch_make(entry, flags, &space, &pc);

	if (status == ERX_OK)
		status = erx_fiasco_launch_start(space, pc, argument);
	if (status == ERX_OK)
		*task = space;
	return (status);
}

int
erx_fiasco_launch_make(uint32_t entry, uint32_t flags, uint64_t *task, uint64_t *pc)
{
	uint64_t space;
	int64_t ignored;
	int status = launcher_space_create(flags, &space);

	if (status != ERX_OK)
		return (status);
	status = erx_image_map(space, 0, entry, pc);
	if (status != ERX_OK) {
		(void)erx_space_stop(space, status);
		(void)erx_fiasco_task_join(space, &ignored);
		return (status);
	}
	*task = space;
	return (ERX_OK);
}

void
erx_fiasco_launch_set_registers(uint64_t pc, const uint64_t args[static ERX_FIASCO_START_ARGS])
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;
	erx_utcb_t *const utcb = erx_utcb_self();

	start.regs.pc = pc;
	for (size_t arg = 0; arg < ERX_FIASCO_START_ARGS; arg++)
		start.regs.gpr[arg] = args[arg];
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		atomic_store_explicit(&utcb->mr[word], words[word], memory_order_relaxed);
}

int
erx_fiasco_launch_start(uint64_t task, uint64_t pc, uint64_t argument)
{
	uint64_t thread;
	int64_t ignored;
	int status;

	erx_fiasco_launch_set_registers(pc, (const uint64_t[ERX_FIASCO_START_ARGS]){ argument });
	status = erx_thread_create(ERX_CAP_SELF, task, 0, ERX_THREAD_CLASS_WORKER, &thread);
	if (status == ERX_OK)
		status = erx_thread_start(thread);
	if (status != ERX_OK) {
		(void)erx_space_stop(task, status);
		(void)erx_fiasco_task_join(task, &ignored);
	}
	return (status);
}

int
erx_fiasco_task_join(uint64_t task, int64_t *status)
{
	return (erx_fiasco_task_join_until(task, ERX_FIASCO_UMTX_FOREVER, status));
}

int
erx_fiasco_task_join_until(uint64_t task, uint64_t deadline, int64_t *status)
{
	const erx_fiasco_task_join_request_t request = { .caller = erx_fiasco_thread_self()->index, .task.raw = task };
	erx_fiasco_reply_t reply;
	int result;

	/* While the space runs the service answers with the root's slot of its ended semaphore, which the stub waits on. */
	result = erx_fiasco_service_call(ERX_FIASCO_CALL_TASK_JOIN, &request, sizeof(request), &reply);
	if (result == ERX_EBUSY) {
		if (!erx_fiasco_semaphore_down(reply.second, deadline))
			return (ERX_ETIMEDOUT);
		result = erx_fiasco_service_call(ERX_FIASCO_CALL_TASK_JOIN, &request, sizeof(request), &reply);
	}
	if (result == ERX_OK)
		*status = (int64_t)reply.first;
	return (result);
}
