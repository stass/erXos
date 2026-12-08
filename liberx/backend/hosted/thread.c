/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The thread calls and the machine's end in a macOS process: a thread is a pthread
 * that moves to the stack its start record names and moves back to end
 * (docs/design-fiasco.md, "The hosted backend"). The pthread's own stack holds
 * nothing but the way back, so a joiner may reuse or release the caller's stack as
 * soon as the thread's clear word reads 0, as natively. The thread pointer is a
 * field here, since the host owns the register.
 */

#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/hosted/internal.h"
#include "liberx/pthread_executor.h"

#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define HOSTED_ASAN 1
#include <sanitizer/common_interface_defs.h>
#endif
#endif

#define THREADS_MAX	128u
/* A handle is never 0, nor an IRQ object's. */
#define HANDLE_BASE	UINT64_C(0x10000)
/* An ordinary exit status apart from 0, for a reset. */
#define EXIT_RESET	75
/* How much of a caller's stack the address sanitizer is told of: it reads only the top. */
#define ASAN_STACK_SPAN	UINT64_C(65536)

/*
 * A thread's record goes FREE, CREATED, STARTED, ENDED, FREE. erx_pthread_create_executor's
 * record goes FREE, STARTED, FREE: the host joins that pthread, never through a clear word.
 */
typedef enum thread_state {
	THREAD_FREE = 0,
	THREAD_CREATED,
	THREAD_STARTED,
	/* Gone, as a deleted thread natively: its handle names no thread, but its index waits for the word's clear. */
	THREAD_ENDED
} thread_state_t;

/* The creator writes these under thread_lock; once started, the thread reads its own start record freely. */
typedef struct hosted_thread {
	thread_state_t	state;		/* under thread_lock */
	erx_thread_start_t start;
	uint32_t	slot;
	uint64_t	clear_word;
	uint64_t	release_base;
	uint64_t	release_size;
	uint64_t	host_sp;	/* the way back to the pthread's stack */
	void		*asan_fake_stack;	/* the pthread stack's, while on the caller's */
	void		*(*pthread_start)(void *);	/* erx_pthread_create_executor's thread: it never changes stack */
	void		*pthread_arg;
} hosted_thread_t;

static pthread_mutex_t thread_lock = PTHREAD_MUTEX_INITIALIZER;
static hosted_thread_t threads[THREADS_MAX];
static _Thread_local hosted_thread_t *thread_self;

_Static_assert(sizeof(erx_thread_start_t) <= sizeof(((erx_utcb_t *)NULL)->mr), "a start record fits the message registers");

/*
 * The record a handle indexes, free or not, or NULL for a value outside the handles. Under thread_lock.
 * A handle is its index with no generation, as on Fiasco: after a join, a handle of the old thread
 * names the index's next thread (docs/design-fiasco.md, downsides table, FD2).
 */
static hosted_thread_t *
thread_slot(uint64_t thread)
{
	if (thread < HANDLE_BASE || thread - HANDLE_BASE >= THREADS_MAX)
		return (NULL);
	return (&threads[thread - HANDLE_BASE]);
}

/* Whether a record holds a thread a handle can name: created or running, not ended or free. */
static bool
thread_exists(const hosted_thread_t *record)
{
	return (record->state == THREAD_CREATED || record->state == THREAD_STARTED);
}

/* save keeps the stack being left's fake frames for its return; NULL ends them, for a stack never returned to. */
static void
sanitizer_before_switch(void **save, uint64_t top)
{
#ifdef HOSTED_ASAN
	__sanitizer_start_switch_fiber(save, (const void *)(uintptr_t)(top - ASAN_STACK_SPAN), ASAN_STACK_SPAN);
#else
	(void)save;
	(void)top;
#endif
}

static void
sanitizer_after_switch(void *saved)
{
#ifdef HOSTED_ASAN
	__sanitizer_finish_switch_fiber(saved, NULL, NULL);
#else
	(void)saved;
#endif
}

/*
 * On the pthread's own stack again: nothing of the caller's stack is used from here on.
 * The order is native's contract (docs/design-fiasco.md, "Thread exit"): the thread ends
 * first, so a joiner woken by the word finds its handle naming no thread; the index goes
 * back last, so no new thread can be mistaken for it by the word's holder.
 */
static _Noreturn void
thread_finish(void *arg)
{
	hosted_thread_t *const self = arg;
	const uint32_t slot = self->slot;
	uint64_t word;

	sanitizer_after_switch(self->asan_fake_stack);
	(void)pthread_mutex_lock(&thread_lock);
	word = self->clear_word;
	self->state = THREAD_ENDED;
	(void)pthread_mutex_unlock(&thread_lock);
	if (self->release_size != 0 && erx_vm_release(ERX_CAP_SELF, self->release_base, self->release_size) != ERX_OK)
		erx_hosted_fatal("erx: hosted: a thread's stack would not release\n");
	if (word != 0) {
		atomic_store_explicit((_Atomic uint32_t *)(uintptr_t)word, 0, memory_order_release);
		(void)erx_umtx_wake(word, 1);
	}
	if (slot != ERX_NO_EXECUTOR_SLOT)
		erx_hosted_executor_release(slot);
	(void)pthread_mutex_lock(&thread_lock);
	*self = (hosted_thread_t){ .state = THREAD_FREE };
	(void)pthread_mutex_unlock(&thread_lock);
	thread_self = NULL;
	pthread_exit(NULL);
}

static _Noreturn void
thread_leave(uint64_t base, uint64_t size)
{
	hosted_thread_t *const self = thread_self;

	if (self == NULL)
		pthread_exit(NULL);
	if (self->pthread_start != NULL) {
		if (size != 0 && erx_vm_release(ERX_CAP_SELF, base, size) != ERX_OK)
			erx_hosted_fatal("erx: hosted: a thread's stack would not release\n");
		pthread_exit(NULL);
	}
	self->release_base = base;
	self->release_size = size;
	sanitizer_before_switch(NULL, self->host_sp);
	erx_hosted_switch_stack(self->host_sp, thread_finish, self, &self->host_sp);
}

/* On the caller's stack, where the start record said. An entry that returned has no place to go. */
static _Noreturn void
thread_run(void *arg)
{
	hosted_thread_t *const self = arg;
	void (*const entry)(uint64_t) = (void (*)(uint64_t))(uintptr_t)self->start.regs.pc;

	sanitizer_after_switch(NULL);
	entry(self->start.regs.gpr[0]);
	erx_hosted_fatal("erx: hosted: a thread's entry returned\n");
}

static void *
thread_main(void *arg)
{
	hosted_thread_t *const self = arg;

	thread_self = self;
	sanitizer_before_switch(&self->asan_fake_stack, self->start.regs.sp);
	erx_hosted_switch_stack(self->start.regs.sp, thread_run, self, &self->host_sp);
}

int
erx_thread_create(uint64_t budget, uint64_t space, uint64_t group, uint64_t thread_class, uint64_t *thread)
{
	erx_utcb_t *const utcb = erx_utcb_self();
	erx_thread_start_t start;
	uint64_t *const words = (uint64_t *)(void *)&start;
	int status = ERX_ENOMEM;

	(void)group;
	/*
	 * As natively, the class comes first, then the handles in order: ERX_CAP_NULL names no
	 * budget, and the own space is ERX_CAP_SELF, the only space here, so any other space names no
	 * object.
	 */
	if (thread_class != ERX_THREAD_CLASS_WORKER && thread_class != ERX_THREAD_CLASS_EXECUTOR)
		return (ERX_EINVAL);
	if (budget == ERX_CAP_NULL || space != ERX_CAP_SELF)
		return (ERX_ESTALE);
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		words[word] = atomic_load_explicit(&utcb->mr[word], memory_order_relaxed);
	(void)pthread_mutex_lock(&thread_lock);
	for (uint32_t index = 0; index < THREADS_MAX; index++) {
		if (threads[index].state == THREAD_FREE) {
			const uint32_t slot = thread_class == ERX_THREAD_CLASS_EXECUTOR ? erx_hosted_executor_claim() :
			    ERX_NO_EXECUTOR_SLOT;

			if (thread_class != ERX_THREAD_CLASS_EXECUTOR || slot != ERX_NO_EXECUTOR_SLOT) {
				threads[index] = (hosted_thread_t){ .state = THREAD_CREATED, .start = start, .slot = slot };
				*thread = HANDLE_BASE + index;
				status = ERX_OK;
			}
			break;
		}
	}
	(void)pthread_mutex_unlock(&thread_lock);
	return (status);
}

int
erx_thread_start(uint64_t thread)
{
	hosted_thread_t *self;
	pthread_attr_t attr;
	pthread_t pthread;
	int status = ERX_EINVAL;

	(void)pthread_mutex_lock(&thread_lock);
	self = thread_slot(thread);
	/*
	 * A value outside the thread handles is ERX_ESTALE, as a stale capability is on every
	 * backend. A handle inside them is an index, as natively: a thread that is not
	 * created, a joined one included, is refused with ERX_EINVAL.
	 */
	if (self == NULL)
		status = ERX_ESTALE;
	if (self != NULL && self->state == THREAD_CREATED) {
		self->state = THREAD_STARTED;
		status = ERX_OK;
		if (pthread_attr_init(&attr) != 0 || pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED) != 0 ||
		    pthread_create(&pthread, &attr, thread_main, self) != 0)
			erx_hosted_fatal("erx: hosted: the host refused a thread\n");
		(void)pthread_attr_destroy(&attr);
	}
	(void)pthread_mutex_unlock(&thread_lock);
	return (status);
}

static void
executor_give_back(hosted_thread_t *self)
{
	erx_hosted_executor_release(self->slot);
	(void)pthread_mutex_lock(&thread_lock);
	*self = (hosted_thread_t){ .state = THREAD_FREE };
	(void)pthread_mutex_unlock(&thread_lock);
}

/* Runs when the thread returns and when it calls pthread_exit, so neither can keep the slot. */
static void
executor_cleanup(void *arg)
{
	hosted_thread_t *const self = arg;

	executor_give_back(self);
	thread_self = NULL;
}

static void *
executor_main(void *arg)
{
	hosted_thread_t *const self = arg;
	void *result;

	thread_self = self;
	pthread_cleanup_push(executor_cleanup, self);
	result = self->pthread_start(self->pthread_arg);
	pthread_cleanup_pop(1);
	return (result);
}

/* The record and the slot, both or neither. NULL when either has run out. */
static hosted_thread_t *
executor_claim(void *(*start)(void *), void *arg)
{
	hosted_thread_t *self = NULL;

	(void)pthread_mutex_lock(&thread_lock);
	for (uint32_t index = 0; index < THREADS_MAX && self == NULL; index++) {
		if (threads[index].state == THREAD_FREE) {
			const uint32_t slot = erx_hosted_executor_claim();

			if (slot == ERX_NO_EXECUTOR_SLOT)
				break;
			self = &threads[index];
			*self = (hosted_thread_t){ .state = THREAD_STARTED, .slot = slot, .pthread_start = start,
			    .pthread_arg = arg };
		}
	}
	(void)pthread_mutex_unlock(&thread_lock);
	return (self);
}

int
erx_pthread_create_executor(pthread_t *thread, const pthread_attr_t *attr, void *(*start)(void *), void *arg)
{
	hosted_thread_t *const self = executor_claim(start, arg);
	int result;

	if (self == NULL)
		return (EAGAIN);
	result = pthread_create(thread, attr, executor_main, self);
	if (result != 0)
		executor_give_back(self);
	return (result);
}

void
erx_hosted_thread_map(uint64_t map[2])
{
	_Static_assert(THREADS_MAX <= 2 * 64, "the threads fit the map");

	map[0] = map[1] = 0;
	(void)pthread_mutex_lock(&thread_lock);
	for (uint32_t index = 0; index < THREADS_MAX; index++)
		if (thread_exists(&threads[index]))
			map[index / 64] |= UINT64_C(1) << (index % 64);
	(void)pthread_mutex_unlock(&thread_lock);
}

/*
 * A mask is checked as natively, so it must hold a CPU that exists, and is otherwise
 * kept to the host: macOS has no way to hold a thread to a CPU, and a caller can tell
 * only by its timing.
 */
int
erx_thread_set_affinity(uint64_t thread, uint64_t mask)
{
	const long cpus = sysconf(_SC_NPROCESSORS_ONLN);
	const uint64_t all = cpus >= 64 ? UINT64_MAX : (UINT64_C(1) << (cpus > 0 ? cpus : 1)) - 1;
	const hosted_thread_t *slot;
	bool exists;

	(void)pthread_mutex_lock(&thread_lock);
	slot = thread_slot(thread);
	exists = slot != NULL && thread_exists(slot);
	(void)pthread_mutex_unlock(&thread_lock);
	if (slot == NULL)
		return (ERX_ESTALE);
	return (exists && (mask & all) != 0 ? ERX_OK : ERX_EINVAL);
}

int
erx_thread_set_clear_word(uint64_t thread, uint64_t word)
{
	hosted_thread_t *self;
	int status = ERX_EINVAL;

	(void)pthread_mutex_lock(&thread_lock);
	self = thread_slot(thread);
	if (self != NULL && thread_exists(self)) {
		self->clear_word = word;
		status = ERX_OK;
	}
	(void)pthread_mutex_unlock(&thread_lock);
	return (status);
}

void
erx_thread_exit(void)
{
	thread_leave(0, 0);
}

void
erx_thread_exit_release(uint64_t base, uint64_t size)
{
	thread_leave(base, size);
}

uint64_t
erx_thread_pointer(void)
{
	return (thread_self != NULL ? thread_self->start.tls : 0);
}

uint32_t
erx_executor_slot(void)
{
	return (thread_self != NULL ? thread_self->slot : ERX_NO_EXECUTOR_SLOT);
}

/* Hosted mode has no machine to end, so no watchdog to tell. */
int
erx_watchdog_pet(void)
{
	return (ERX_OK);
}

/* The sanitizers' own exit paths run, so what they found decides the status. */
int
erx_machine_end(uint64_t res, uint32_t how)
{
	(void)res;
	if (how != ERX_END_OFF && how != ERX_END_RESET)
		return (ERX_EINVAL);
	exit(how == ERX_END_OFF ? EXIT_SUCCESS : EXIT_RESET);
}
