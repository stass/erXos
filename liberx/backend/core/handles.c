/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Object records and handle tables: see handles.h. Both are grow tables, so a record
 * or an entry never moves and every reference is an index. A record is taken by a
 * linear search, lowest first; an entry from the head of its table's free list, whose
 * links live in the free entries themselves.
 */

#include <stdbool.h>
#include <stdint.h>

#include "liberx/backend/core/handles.h"


_Static_assert(ERX_CAP_SLOT_BITS + ERX_CAP_GENERATION_BITS == 64, "a handle is an entry's number and its generation");
/* The grow table's limit bounds every table, the root's included, whatever limit it was opened with. */
_Static_assert((uint64_t)ERX_BACKEND_GROW_PAGES_MAX * (ERX_PAGE_SIZE / sizeof(erx_backend_handle_entry_t)) <= ERX_CAPS_MAX,
    "every entry's number is at most caps_max");
_Static_assert(ERX_CAPS_MAX < (ERX_CAP_SELF_THREAD & ERX_BACKEND_HANDLE_NUMBER_MASK) && ERX_CAPS_MAX < (ERX_CAP_SELF & ERX_BACKEND_HANDLE_NUMBER_MASK),
    "no entry's number is a reserved value's");

/* reserved_admit's answer for a value that is no reserved value of the type: the lookup's to admit. No status is positive. */
#define NOT_RESERVED	1

static int	field_admit(const erx_backend_grow_table_t *, const erx_backend_handles_t *, const erx_backend_admit_facts_t *,
		    const erx_backend_admit_field_t *, uint64_t, erx_backend_admitted_t *);
static int	reserved_admit(const erx_backend_admit_facts_t *, const erx_backend_admit_alternative_t *, uint64_t,
		    erx_backend_admitted_t *);
static bool	caller_root(const erx_backend_admit_facts_t *);
static int	entry_admit(const erx_backend_grow_table_t *, const erx_backend_handles_t *, const erx_backend_admit_field_t *,
		    uint64_t, erx_backend_admitted_t *);
static int	handle_lookup(const erx_backend_grow_table_t *, const erx_backend_handles_t *, uint64_t,
		    const erx_backend_admit_alternative_t *, uint32_t, const erx_backend_handle_entry_t **);
static const erx_backend_admit_alternative_t *alternative_matching(const erx_backend_admit_alternative_t *, uint32_t,
		    erx_ktype_t);
static bool	rights_hold(uint32_t, uint32_t);
static uint32_t	entries_usable(const erx_backend_handles_t *);
static int	entries_grow(erx_backend_handles_t *);
static erx_backend_handle_entry_t *entry_slot(const erx_backend_handles_t *, uint32_t);
static erx_backend_handle_entry_t *entry_in_use(const erx_backend_handles_t *, uint64_t);
static erx_backend_handle_entry_t *entry_step(const erx_backend_handles_t *, uint64_t);
static bool	entry_live(const erx_backend_grow_table_t *, const erx_backend_handle_entry_t *);
static void	entry_close(erx_backend_grow_table_t *, erx_backend_handles_t *, uint32_t, bool *, uint32_t *);
static void	entry_append(erx_backend_handles_t *, uint32_t);

void
erx_backend_objects_init(erx_backend_grow_table_t *objects, const erx_backend_grow_pages_t *source)
{
	erx_backend_grow_table_init(objects, sizeof(erx_backend_object_t), source);
}

erx_backend_object_t *
erx_backend_object_at(const erx_backend_grow_table_t *objects, uint32_t index)
{
	return (erx_backend_grow_table_at(objects, index));
}

int
erx_backend_object_take(erx_backend_grow_table_t *objects, erx_ktype_t type, uint32_t creator, uint64_t budget,
    uint32_t *index)
{
	const uint32_t capacity = erx_backend_grow_table_capacity(objects);
	uint32_t found = 0;
	erx_backend_object_t *record;

	while (found < capacity && erx_backend_object_at(objects, found)->type != ERX_BACKEND_OBJECT_FREE)
		found++;
	/* A record a grow adds reads zero: free, at generation 0. */
	if (found == capacity && (capacity == UINT32_MAX || erx_backend_grow_table_room(objects, capacity + 1) != ERX_OK))
		return (ERX_ENOMEM);
	record = erx_backend_object_at(objects, found);
	record->type = type;
	record->creator = creator;
	record->budget = budget;
	record->handles = 0;
	record->mappings = 0;
	record->ending = 0;
	record->kept = 0;
	*index = found;
	return (ERX_OK);
}

bool
erx_backend_object_free(erx_backend_grow_table_t *objects, uint32_t index)
{
	erx_backend_object_t *const record = erx_backend_object_at(objects, index);
	const bool held = record->handles != 0;

	record->handles = 0;
	record->mappings = 0;
	record->ending = 0;
	record->kept = 0;
	if (record->generation == UINT32_MAX) {
		record->type = ERX_BACKEND_OBJECT_RETIRED;
		return (held);
	}
	record->generation++;
	record->type = ERX_BACKEND_OBJECT_FREE;
	return (held);
}

void
erx_backend_object_unmake(erx_backend_grow_table_t *objects, uint32_t index)
{
	erx_backend_object_at(objects, index)->type = ERX_BACKEND_OBJECT_FREE;
}

bool
erx_backend_object_live(const erx_backend_object_t *record)
{
	return (record->type != ERX_BACKEND_OBJECT_FREE && record->type != ERX_BACKEND_OBJECT_RETIRED);
}

bool
erx_backend_object_unreferenced(const erx_backend_object_t *record)
{
	return (record->handles == 0 && record->mappings == 0 && record->kept == 0);
}

void
erx_backend_handles_init(erx_backend_handles_t *handles, uint32_t limit, const erx_backend_grow_pages_t *source)
{
	erx_backend_grow_table_init(&handles->entries, sizeof(erx_backend_handle_entry_t), source);
	handles->limit = limit;
	handles->free_first = 0;
	handles->free_last = 0;
}

uint32_t
erx_backend_handles_used(const erx_backend_handles_t *handles)
{
	uint32_t used = 0;

	for (uint32_t slot = 0; slot < entries_usable(handles); slot++)
		used += entry_slot(handles, slot)->object != 0;
	return (used);
}

int
erx_backend_handle_add(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, uint32_t index,
    uint32_t rights, uint64_t *handle)
{
	erx_backend_object_t *const record = erx_backend_object_at(objects, index);
	erx_backend_handle_entry_t *entry;
	uint32_t number;

	if (handles->free_first == 0) {
		const int status = entries_grow(handles);

		if (status != ERX_OK)
			return (status);
	}
	number = handles->free_first;
	entry = entry_slot(handles, number - 1);
	handles->free_first = entry->next_free;
	if (handles->free_first == 0)
		handles->free_last = 0;
	entry->next_free = 0;
	entry->object = index + 1;
	entry->object_generation = record->generation;
	entry->rights = rights;
	record->handles++;
	*handle = entry->generation << ERX_CAP_SLOT_BITS | number;
	return (ERX_OK);
}

int
erx_backend_handles_admit(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles,
    const erx_backend_admit_facts_t *facts, const erx_backend_admit_plan_t *plan, const uint64_t *words,
    erx_backend_admitted_t *admitted)
{
	int status = ERX_OK;

	for (uint32_t at = 0; at < plan->count && status == ERX_OK; at++)
		status = field_admit(objects, handles, facts, &plan->fields[at], words[plan->fields[at].word], &admitted[at]);
	return (status);
}

int
erx_backend_handle_copy(erx_backend_grow_table_t *objects, const erx_backend_admitted_t *source,
    erx_backend_handles_t *to, uint32_t mask, uint64_t *copy, uint32_t *rights)
{
	if (source->named != ERX_BACKEND_NAMED_RECORD || source->entry == 0)
		return (ERX_ESTALE);
	*rights = source->rights & mask;
	return (erx_backend_handle_add(objects, to, source->index, *rights, copy));
}

int
erx_backend_handle_close(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, uint64_t handle,
    bool *freed, uint32_t *index)
{
	erx_backend_handle_entry_t *const entry = entry_step(handles, handle);

	if (entry == NULL)
		return (ERX_ESTALE);
	entry_close(objects, handles, (uint32_t)(handle & ERX_BACKEND_HANDLE_NUMBER_MASK), freed, index);
	return (ERX_OK);
}

int
erx_backend_handle_close_admitted(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles,
    const erx_backend_admitted_t *argument, bool *freed, uint32_t *index)
{
	if (argument->named != ERX_BACKEND_NAMED_RECORD || argument->entry == 0 ||
	    entry_step(handles, argument->generation << ERX_CAP_SLOT_BITS | argument->entry) == NULL)
		return (ERX_ESTALE);
	entry_close(objects, handles, argument->entry, freed, index);
	return (ERX_OK);
}

void
erx_backend_handles_close_all(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles,
    void (*unheld)(uint32_t index))
{
	for (uint32_t number = 1; number <= entries_usable(handles); number++) {
		uint32_t index;
		bool freed;

		if (entry_slot(handles, number - 1)->object == 0)
			continue;
		entry_close(objects, handles, number, &freed, &index);
		if (freed)
			unheld(index);
	}
}

void
erx_backend_handles_reap(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles)
{
	for (uint32_t number = 1; number <= entries_usable(handles); number++) {
		const erx_backend_handle_entry_t *const entry = entry_slot(handles, number - 1);
		uint32_t index;
		bool freed;

		if (entry->object != 0 && !entry_live(objects, entry))
			entry_close(objects, handles, number, &freed, &index);
	}
}

void
erx_backend_handles_clear(erx_backend_handles_t *handles)
{
	erx_backend_grow_table_clear(&handles->entries);
	handles->free_first = 0;
	handles->free_last = 0;
}

/*
 * One capability field: no object, a reserved value resolved by the first of the
 * field's types that gives it a meaning, or an entry the one lookup admits. The
 * argument is stored only once admitted.
 */
static int
field_admit(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles,
    const erx_backend_admit_facts_t *facts, const erx_backend_admit_field_t *field, uint64_t value,
    erx_backend_admitted_t *admitted)
{
	erx_backend_admitted_t argument = { .named = ERX_BACKEND_NAMED_NOTHING };
	int status = NOT_RESERVED;

	if (value == ERX_CAP_NULL && field->null) {
		*admitted = argument;
		return (ERX_OK);
	}
	for (uint32_t at = 0; at < field->count && status == NOT_RESERVED; at++)
		status = reserved_admit(facts, &field->alternatives[at], value, &argument);
	if (status == NOT_RESERVED)
		status = entry_admit(objects, handles, field, value, &argument);
	if (status == ERX_OK)
		*admitted = argument;
	return (status);
}

/*
 * A reserved value as an argument of the alternative's type ("Reserved values"):
 * ERX_CAP_SELF names the own space, the own budget or the home group, and
 * ERX_CAP_SELF_THREAD and an own thread's handle a thread, each with the rights its
 * kind carries: reserved_space and reserved_thread, as on erXos's kernel, and the
 * wire's fiasco_own_budget (in a task, ALLOC alone, whichever budget the task is charged
 * to) or fiasco_root_budget (in the root alone: caller_root), fiasco_home_group and
 * fiasco_own_thread. NOT_RESERVED for any other value, and for every value on a type that
 * gives none a meaning, ERX_BACKEND_TYPE_ANY's included; ERX_EINVAL for a home group or
 * an own thread that is not there; then ERX_ERIGHTS for a right the alternative needs
 * that the value lacks.
 */
static int
reserved_admit(const erx_backend_admit_facts_t *facts, const erx_backend_admit_alternative_t *alternative,
    uint64_t value, erx_backend_admitted_t *argument)
{
	const uint64_t own_thread = value - facts->thread_base;	/* past threads for a value below the base, too */

	*argument = (erx_backend_admitted_t){ .type = alternative->type };
	switch (alternative->type) {
	case ERX_K_SPACE:
		if (value != ERX_CAP_SELF)
			return (NOT_RESERVED);
		argument->named = caller_root(facts) ? ERX_BACKEND_NAMED_ROOT_SPACE : ERX_BACKEND_NAMED_RECORD;
		argument->index = caller_root(facts) ? 0 : facts->space - 1;
		argument->rights = erx_kind_default_mask(ERX_KIND_RESERVED_SPACE);
		break;
	case ERX_K_BUDGET:
		if (value != ERX_CAP_SELF)
			return (NOT_RESERVED);
		argument->named = facts->budget == 0 ? ERX_BACKEND_NAMED_ROOT_BUDGET : ERX_BACKEND_NAMED_RECORD;
		argument->index = facts->budget == 0 ? 0 : facts->budget - 1;
		argument->rights = erx_kind_default_mask(caller_root(facts) ? ERX_KIND_FIASCO_ROOT_BUDGET :
		    ERX_KIND_FIASCO_OWN_BUDGET);
		break;
	case ERX_K_GROUP:
		if (value != ERX_CAP_SELF)
			return (NOT_RESERVED);
		if (facts->group == 0)
			return (ERX_EINVAL);
		argument->named = ERX_BACKEND_NAMED_RECORD;
		argument->index = facts->group - 1;
		argument->rights = erx_kind_default_mask(ERX_KIND_FIASCO_HOME_GROUP);
		break;
	case ERX_K_THREAD:
		if (value == ERX_CAP_SELF_THREAD) {
			argument->named = ERX_BACKEND_NAMED_CALLING_THREAD;
			argument->rights = erx_kind_default_mask(ERX_KIND_RESERVED_THREAD);
			break;
		}
		if (own_thread >= facts->threads)
			return (NOT_RESERVED);
		if ((facts->threads_live[own_thread / 64] >> (own_thread % 64) & 1) == 0)
			return (ERX_EINVAL);
		argument->named = ERX_BACKEND_NAMED_OWN_THREAD;
		argument->index = (uint32_t)own_thread;
		argument->rights = erx_kind_default_mask(ERX_KIND_FIASCO_OWN_THREAD);
		break;
	default:
		return (NOT_RESERVED);
	}
	return (rights_hold(argument->rights, alternative->rights) ? ERX_OK : ERX_ERIGHTS);
}

/*
 * Whether the caller is the root: the one fact that decides what a reserved value
 * carries beyond a task's. Only the root's space has no record (object_facts refuses
 * a task without one), so the budget a space is charged to never decides it: a task
 * the root charges to its own budget is a task.
 */
static bool
caller_root(const erx_backend_admit_facts_t *facts)
{
	return (facts->space == 0);
}

/* An entry of the caller's table, through the one lookup with the field's types and rights. */
static int
entry_admit(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles,
    const erx_backend_admit_field_t *field, uint64_t value, erx_backend_admitted_t *argument)
{
	const erx_backend_handle_entry_t *entry;
	const int status = handle_lookup(objects, handles, value, field->alternatives, field->count, &entry);

	if (status != ERX_OK)
		return (status);
	*argument = (erx_backend_admitted_t){
		.named = ERX_BACKEND_NAMED_RECORD,
		.type = erx_backend_object_at(objects, entry->object - 1)->type,
		.index = entry->object - 1,
		.entry = ERX_BACKEND_HANDLE_NUMBER(value),
		.generation = value >> ERX_CAP_SLOT_BITS,
		.rights = entry->rights,
	};
	return (ERX_OK);
}

/*
 * The one lookup. The entry step (the number within the table, the entry in use, the
 * generation) and then the object step (the record live at the entry's record
 * generation) each fail ERX_ESTALE, before the type and the rights are looked at, so
 * ERX_ETYPE means a live object of none of the argument's types and nothing else. The
 * rights are those of the first of its types the object has.
 */
static int
handle_lookup(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles, uint64_t handle,
    const erx_backend_admit_alternative_t *alternatives, uint32_t count, const erx_backend_handle_entry_t **found)
{
	const erx_backend_handle_entry_t *const entry = entry_step(handles, handle);
	const erx_backend_admit_alternative_t *alternative;

#ifdef ERX_BACKEND_HANDLES_TEST_HOOKS
	erx_backend_handles_test_lookup();
#endif
	if (entry == NULL || !entry_live(objects, entry))
		return (ERX_ESTALE);
	alternative = alternative_matching(alternatives, count, erx_backend_object_at(objects, entry->object - 1)->type);
	if (alternative == NULL)
		return (ERX_ETYPE);
	if (!rights_hold(entry->rights, alternative->rights))
		return (ERX_ERIGHTS);
	*found = entry;
	return (ERX_OK);
}

/* The first alternative a live object of type matches, ERX_BACKEND_TYPE_ANY matching every type, or NULL. */
static const erx_backend_admit_alternative_t *
alternative_matching(const erx_backend_admit_alternative_t *alternatives, uint32_t count, erx_ktype_t type)
{
	for (uint32_t at = 0; at < count; at++) {
		if (alternatives[at].type == type || alternatives[at].type == ERX_BACKEND_TYPE_ANY)
			return (&alternatives[at]);
	}
	return (NULL);
}

/* Whether held holds every right of needed: the one rights compare, of entries and reserved values alike. */
static bool
rights_hold(uint32_t held, uint32_t needed)
{
	return ((held & needed) == needed);
}

/* How many entries may be used: those the table has pages for, up to its limit. */
static uint32_t
entries_usable(const erx_backend_handles_t *handles)
{
	const uint32_t capacity = erx_backend_grow_table_capacity(&handles->entries);

	return (capacity < handles->limit ? capacity : handles->limit);
}

/*
 * Grows the table by a page for an add that found the free list empty: the page's
 * entries up to the limit join the list in index order. ERX_ELIMIT when the table has
 * every entry its limit allows; ERX_ENOMEM when it cannot grow.
 */
static int
entries_grow(erx_backend_handles_t *handles)
{
	const uint32_t usable = entries_usable(handles);

	if (usable >= handles->limit)
		return (ERX_ELIMIT);
	if (erx_backend_grow_table_room(&handles->entries, usable + 1) != ERX_OK)
		return (ERX_ENOMEM);
	for (uint32_t number = usable + 1; number <= entries_usable(handles); number++)
		entry_append(handles, number);
	return (ERX_OK);
}

/* The entry at an index below the capacity, free or in use. */
static erx_backend_handle_entry_t *
entry_slot(const erx_backend_handles_t *handles, uint32_t slot)
{
	return (erx_backend_grow_table_at(&handles->entries, slot));
}

/* The entry in use that handle's number names within the table, whatever its generation, or NULL. */
static erx_backend_handle_entry_t *
entry_in_use(const erx_backend_handles_t *handles, uint64_t handle)
{
	const uint64_t number = handle & ERX_BACKEND_HANDLE_NUMBER_MASK;
	erx_backend_handle_entry_t *entry;

	if (number == 0 || number > entries_usable(handles))
		return (NULL);
	entry = entry_slot(handles, (uint32_t)(number - 1));
	return (entry->object != 0 ? entry : NULL);
}

/* The lookup's entry step: the entry in use that handle names, at handle's generation, or NULL. */
static erx_backend_handle_entry_t *
entry_step(const erx_backend_handles_t *handles, uint64_t handle)
{
	erx_backend_handle_entry_t *const entry = entry_in_use(handles, handle);

	return (entry != NULL && entry->generation == handle >> ERX_CAP_SLOT_BITS ? entry : NULL);
}

/* The lookup's object step: whether the record an entry in use names is still the object the entry was made for. */
static bool
entry_live(const erx_backend_grow_table_t *objects, const erx_backend_handle_entry_t *entry)
{
	const erx_backend_object_t *const record = erx_backend_object_at(objects, entry->object - 1);

	return (record != NULL && erx_backend_object_live(record) && record->generation == entry->object_generation);
}

/*
 * Frees the entry in use at number: a holder off its record while the record is the
 * object the entry was made for, then the entry's generation advanced and the entry at
 * the free list's tail, or, at its last generation, retired and never taken again.
 */
static void
entry_close(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, uint32_t number, bool *freed,
    uint32_t *index)
{
	erx_backend_handle_entry_t *const entry = entry_slot(handles, number - 1);
	erx_backend_object_t *record;

	*freed = false;
	if (entry_live(objects, entry)) {
		record = erx_backend_object_at(objects, entry->object - 1);
		record->handles--;
		*freed = erx_backend_object_unreferenced(record);
		*index = entry->object - 1;
	}
	entry->object = 0;
	if (entry->generation == ERX_BACKEND_HANDLE_GENERATION_LAST)
		return;
	entry->generation++;
	entry_append(handles, number);
}

/* Puts the free entry at number at the free list's tail. */
static void
entry_append(erx_backend_handles_t *handles, uint32_t number)
{
	entry_slot(handles, number - 1)->next_free = 0;
	if (handles->free_last == 0)
		handles->free_first = number;
	else
		entry_slot(handles, handles->free_last - 1)->next_free = number;
	handles->free_last = number;
}
