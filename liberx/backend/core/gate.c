/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Fault gates' core: queues of records linked through their entries, the binding
 * of each gate to a thread, which gate's notice each step triggers, and the wait.
 * See gate.h.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/core/gate.h"

static void	gate_unlink(erx_backend_gate_entry_t *);

void
erx_backend_gates_init(erx_backend_gates_t *gates, const erx_backend_grow_pages_t *source)
{
	erx_backend_grow_table_init(&gates->table, sizeof(erx_backend_gate_t), source);
	gates->posted = 0;
}

void
erx_backend_gates_clear(erx_backend_gates_t *gates)
{
	erx_backend_grow_table_clear(&gates->table);
}

int
erx_backend_gate_open(erx_backend_gates_t *gates, uint32_t index)
{
	erx_backend_gate_t *gate;

	if (index == UINT32_MAX || erx_backend_grow_table_room(&gates->table, index + 1) != ERX_OK)
		return (ERX_ENOMEM);
	gate = erx_backend_grow_table_at(&gates->table, index);
	*gate = (erx_backend_gate_t){ .index = index, .live = true };
	return (ERX_OK);
}

erx_backend_gate_t *
erx_backend_gate_at(const erx_backend_gates_t *gates, uint32_t index)
{
	erx_backend_gate_t *const gate = erx_backend_grow_table_at(&gates->table, index);

	return (gate != NULL && gate->live ? gate : NULL);
}

void
erx_backend_gate_close(erx_backend_gates_t *gates, uint32_t index)
{
	erx_backend_gate_t *const gate = erx_backend_gate_at(gates, index);

	if (gate == NULL)
		return;
	while (gate->head != NULL)
		gate_unlink(gate->head);
	*gate = (erx_backend_gate_t){ .live = false };
}

/*
 * Fiasco moves a queued notice to the new thread, but not one the old thread received
 * and has not yet taken for: only this trigger is sure to reach the new thread then.
 */
erx_backend_gate_t *
erx_backend_gate_bind(erx_backend_gate_t *gate, uint64_t thread)
{
	gate->thread = thread;
	return (thread != ERX_BACKEND_GATE_NO_THREAD && gate->head != NULL ? gate : NULL);
}

erx_backend_gate_t *
erx_backend_gate_post(erx_backend_gates_t *gates, erx_backend_gate_t *gate, erx_backend_gate_entry_t *entry,
    const erx_fault_t *record, uint64_t label)
{
	/* An entry is in one queue at most, so a queued one leaves its place first. */
	erx_backend_gate_withdraw(entry);
	*entry = (erx_backend_gate_entry_t){ .prev = gate->tail, .gate = gate, .order = gates->posted++, .label = label,
	    .record = *record };
	if (gate->tail != NULL)
		gate->tail->next = entry;
	else
		gate->head = entry;
	gate->tail = entry;
	return (gate);
}

bool
erx_backend_gate_take(erx_backend_gates_t *gates, uint64_t thread, erx_fault_t *record, uint64_t *label,
    erx_backend_gate_t **again)
{
	const uint32_t capacity = erx_backend_grow_table_capacity(&gates->table);
	erx_backend_gate_entry_t *oldest = NULL;

	*again = NULL;
	for (uint32_t index = 0; index < capacity; index++) {
		const erx_backend_gate_t *const gate = erx_backend_gate_at(gates, index);

		if (gate != NULL && gate->thread == thread && gate->head != NULL &&
		    (oldest == NULL || gate->head->order < oldest->order))
			oldest = gate->head;
	}
	if (oldest == NULL)
		return (false);
	*record = oldest->record;
	*label = oldest->label;
	gate_unlink(oldest);
	for (uint32_t index = 0; index < capacity && *again == NULL; index++) {
		erx_backend_gate_t *const gate = erx_backend_gate_at(gates, index);

		if (gate != NULL && gate->thread == thread && gate->head != NULL)
			*again = gate;
	}
	return (true);
}

void
erx_backend_gate_withdraw(erx_backend_gate_entry_t *entry)
{
	if (entry->gate != NULL)
		gate_unlink(entry);
}

void
erx_backend_gate_thread_gone(erx_backend_gates_t *gates, uint64_t thread)
{
	const uint32_t capacity = erx_backend_grow_table_capacity(&gates->table);

	for (uint32_t index = 0; index < capacity; index++) {
		erx_backend_gate_t *const gate = erx_backend_gate_at(gates, index);

		if (gate != NULL && gate->thread == thread)
			gate->thread = ERX_BACKEND_GATE_NO_THREAD;
	}
}

/*
 * Receives until a record or another delivery comes, or the deadline passes. A notice
 * is a hint: its record may have been withdrawn, or taken by an earlier take, so an
 * empty take reads the clock and receives again only before the deadline. The
 * receive alone cannot end such a wait, since the kernel hands over a queued notice
 * before it looks at the timeout.
 */
int
erx_backend_gate_wait(const erx_backend_gate_wait_effects_t *effects, void *context, uint64_t deadline,
    erx_backend_gate_got_t *got)
{
	int status = ERX_OK;

	for (;;) {
		const erx_backend_gate_got_t got_now = effects->receive(context, deadline);

		switch (got_now) {
		case ERX_BACKEND_GATE_GOT_TIMEOUT:
			return (ERX_ETIMEDOUT);
		case ERX_BACKEND_GATE_GOT_DELIVERY:
		case ERX_BACKEND_GATE_GOT_MESSAGE:
			*got = got_now;
			return (ERX_OK);
		case ERX_BACKEND_GATE_GOT_NOTICE:
			if (effects->take(context, &status)) {
				*got = ERX_BACKEND_GATE_GOT_NOTICE;
				return (ERX_OK);
			}
			if (status != ERX_OK)
				return (status);
			break;
		case ERX_BACKEND_GATE_GOT_NOTHING:
			break;
		}
		if (effects->clock_ns(context) >= deadline)
			return (ERX_ETIMEDOUT);
	}
}

static void
gate_unlink(erx_backend_gate_entry_t *entry)
{
	erx_backend_gate_t *const gate = entry->gate;

	if (entry->prev != NULL)
		entry->prev->next = entry->next;
	else
		gate->head = entry->next;
	if (entry->next != NULL)
		entry->next->prev = entry->prev;
	else
		gate->tail = entry->prev;
	entry->next = entry->prev = NULL;
	entry->gate = NULL;
}

_Static_assert(ERX_FIASCO_GATE_LABEL_END << 2 == ERX_FIASCO_GATE_MARK && ERX_FIASCO_NOTICE_LABEL < ERX_FIASCO_GATE_MARK,
    "a message gate's word is its label past the rights bits, under the mark, and no notice's");
_Static_assert(ERX_FIASCO_NOTICE_LABEL >= ERX_BACKEND_PARK_OBJECTS_MAX && ERX_FIASCO_NOTICE_LABEL < ERX_BACKEND_GATE_WORD_STRIDE,
    "the notice's word is no bind's: no entry, and no generation");

/* The generation before the label, so a reader that sees this label sees this generation too. */
uint64_t
erx_backend_gate_label_store(_Atomic uint64_t *page, uint32_t entry, uint64_t generation, uint64_t label)
{
	atomic_store_explicit(&page[ERX_BACKEND_GATE_GENERATION_BASE + entry], generation, memory_order_relaxed);
	atomic_store_explicit(&page[entry], label, memory_order_release);
	return (entry + generation * ERX_BACKEND_GATE_WORD_STRIDE);
}

/*
 * The label first, then the generation: a label a later bind stored comes with that
 * bind's generation or a later one, which is not the word's, so it is nothing; a label
 * read with the word's own generation is the word's bind's, at most moved by a relabel.
 */
erx_backend_gate_got_t
erx_backend_gate_delivery(const _Atomic uint64_t *page, uint64_t word, uint64_t *label)
{
	const uint64_t entry = word % ERX_BACKEND_GATE_WORD_STRIDE, generation = word / ERX_BACKEND_GATE_WORD_STRIDE;
	uint64_t stored;

	if (word == ERX_FIASCO_NOTICE_LABEL)
		return (ERX_BACKEND_GATE_GOT_NOTICE);
	if ((word & ERX_FIASCO_GATE_MARK) != 0) {
		*label = (word & ~ERX_FIASCO_GATE_MARK) >> 2;
		return (ERX_BACKEND_GATE_GOT_MESSAGE);
	}
	if (entry >= ERX_BACKEND_PARK_OBJECTS_MAX || generation == 0)
		return (ERX_BACKEND_GATE_GOT_NOTHING);
	stored = atomic_load_explicit(&page[entry], memory_order_acquire);
	if (atomic_load_explicit(&page[ERX_BACKEND_GATE_GENERATION_BASE + entry], memory_order_relaxed) != generation)
		return (ERX_BACKEND_GATE_GOT_NOTHING);
	*label = stored;
	return (ERX_BACKEND_GATE_GOT_DELIVERY);
}
