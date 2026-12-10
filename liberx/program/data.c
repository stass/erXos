/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The data area's slots (data.h).  taken has a bit set for each slot a
 * request holds, under lock; a slot is free while its bit is clear, so the
 * area needs no setup beyond program.c's mapping.  A taker that finds no
 * free slot waits on waiters, as a sender waits for a reply slot
 * (channel.c), and every give wakes them, each looking again under the
 * lock.
 *
 * A file record's slot also keeps the number of the last record sent on it
 * and, while a record waits, a bit in waiting and its requester in
 * cell_waiters, under lock.  The requester marks the slot waiting and joins
 * before its gate call and reads its wake word before each look at the
 * cell, and the executor looks at the cell of each waiting slot at every
 * doorbell, so a reply published before the gate's wait reaches the
 * requester is found at its first look, and one published later wakes it.
 */

#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/file_core.h"
#include "liberx/backend/api.h"
#include "liberx/program/data.h"
#include "liberx/program/program.h"
#include "liberx/program/wake.h"

_Static_assert(ERX_PROG_DATA_SLOTS_MAX <= 32, "taken holds a bit for each slot");

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static uint32_t taken;
static erx_prog_waitq_t waiters;
static uint32_t numbers[ERX_PROG_DATA_SLOTS_MAX];
static uint32_t waiting;
static erx_prog_waitq_t cell_waiters[ERX_PROG_DATA_SLOTS_MAX];

/* The area's slots, as program.c mapped them: 1 to ERX_PROG_DATA_SLOTS_MAX. */
static uint32_t
slot_count(void)
{
	return (erx_prog_self()->data_slots);
}

/* The lowest free slot of all, or all when every one is taken; the caller holds lock. */
static uint32_t
free_slot(uint32_t all)
{
	uint32_t slot;

	for (slot = 0; slot < all && (taken & (UINT32_C(1) << slot)) != 0; slot++)
		continue;
	return (slot);
}

uint32_t
erx_prog_data_take(void)
{
	const uint32_t all = slot_count();
	uint32_t slot;

	(void)pthread_mutex_lock(&lock);
	while ((slot = free_slot(all)) == all) {
		const uint32_t seen = erx_prog_wake_seen();
		erx_prog_waiter_t me;

		erx_prog_waitq_join(&waiters, &me);
		(void)pthread_mutex_unlock(&lock);
		erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
		(void)pthread_mutex_lock(&lock);
		erx_prog_waitq_leave(&waiters, &me);
	}
	taken |= UINT32_C(1) << slot;
	(void)pthread_mutex_unlock(&lock);
	return (slot);
}

void
erx_prog_data_give(uint32_t slot)
{
	(void)pthread_mutex_lock(&lock);
	taken &= ~(UINT32_C(1) << slot);
	erx_prog_waitq_wake(&waiters);
	(void)pthread_mutex_unlock(&lock);
}

void *
erx_prog_data_bytes(uint32_t slot)
{
	return ((uint8_t *)erx_prog_self()->data_area + erx_file_area_slot_offset(slot));
}

/* Slot's reply cell, which the session writes and the program only reads. */
static const erx_file_cell_t *
cell_of(uint32_t slot)
{
	return ((const erx_file_cell_t *)erx_prog_self()->data_area + slot);
}

/* Whether slot's cell holds the reply to its record number, read with the acquire that pairs with the session's publish. */
static bool
cell_answered(uint32_t slot, uint32_t number)
{
	return (atomic_load_explicit(&cell_of(slot)->sequence, memory_order_acquire) == number);
}

/*
 * The gate call: the call word and the head into the message words, its reply's words back.
 * The status of erx_ipc_call, and the reply's words in *words.
 */
static int
gate_call(uint32_t slot, uint32_t number, const void *head, size_t len, uint64_t reply[static ERX_MSG_WORDS],
    size_t *words)
{
	uint64_t msg[ERX_MSG_WORDS] = { 0 };
	const erx_file_call_word_t w = { .sequence = number, .slot = (uint8_t)slot };
	const size_t sent = (sizeof(w) + len + sizeof(uint64_t) - 1) / sizeof(uint64_t);
	erx_msgtag_t got;
	uint64_t tag = 0;
	int status;

	memcpy(msg, &w, sizeof(w));
	memcpy((uint8_t *)msg + sizeof(w), head, len);
	for (size_t word = 0; word < sent; word++)
		(void)erx_utcb_mr_store(erx_utcb_self(), word, msg[word]);
	(void)erx_msgtag_raw_words_set(&tag, sent);
	status = erx_ipc_call(erx_prog_self()->file_gate.raw, tag, ERX_WAIT_FOREVER, ERX_WAIT_FOREVER, &got);
	*words = erx_msgtag_raw_words_get(got.raw) < ERX_MSG_WORDS ? erx_msgtag_raw_words_get(got.raw) : ERX_MSG_WORDS;
	for (size_t word = 0; status == ERX_OK && word < *words; word++)
		(void)erx_utcb_mr_load(erx_utcb_self(), word, &reply[word]);
	return (status);
}

int
erx_prog_data_call(uint32_t slot, const void *head, size_t len, void *reply, size_t size)
{
	const uint32_t bit = UINT32_C(1) << slot;
	uint64_t words[ERX_MSG_WORDS] = { 0 };
	erx_prog_waiter_t me;
	uint32_t number;
	int32_t status;
	size_t got = 0;

	if (len > ERX_FILE_HEAD_MAX)
		return (-EIO);
	(void)pthread_mutex_lock(&lock);
	number = ++numbers[slot];
	waiting |= bit;
	erx_prog_waitq_join(&cell_waiters[slot], &me);
	(void)pthread_mutex_unlock(&lock);
	if (gate_call(slot, number, head, len, words, &got) != ERX_OK || got == 0) {
		status = -EIO;
	} else {
		memcpy(&status, words, sizeof(status));
		(void)pthread_mutex_lock(&lock);
		if (status == ERX_FILE_STATUS_WAIT) {
			/* A closed wait: the record in flight is the thread's obligation until its reply. */
			for (uint32_t seen = erx_prog_wake_seen(); !cell_answered(slot, number); seen = erx_prog_wake_seen()) {
				(void)pthread_mutex_unlock(&lock);
				erx_prog_wake_sleep(seen, ERX_WAIT_FOREVER);
				(void)pthread_mutex_lock(&lock);
			}
			memcpy(reply, cell_of(slot)->head, size < sizeof(cell_of(slot)->head) ? size : sizeof(cell_of(slot)->head));
		} else {
			memcpy(reply, words, size < got * sizeof(uint64_t) ? size : got * sizeof(uint64_t));
		}
		(void)pthread_mutex_unlock(&lock);
		status = 0;
	}
	(void)pthread_mutex_lock(&lock);
	waiting &= ~bit;
	erx_prog_waitq_leave(&cell_waiters[slot], &me);
	(void)pthread_mutex_unlock(&lock);
	return (status);
}

void
erx_prog_data_cells(void)
{
	(void)pthread_mutex_lock(&lock);
	for (uint32_t slot = 0; slot < ERX_PROG_DATA_SLOTS_MAX; slot++)
		if ((waiting & (UINT32_C(1) << slot)) != 0 && cell_answered(slot, numbers[slot]))
			erx_prog_waitq_wake(&cell_waiters[slot]);
	(void)pthread_mutex_unlock(&lock);
}
