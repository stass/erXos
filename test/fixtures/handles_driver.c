/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A host driver for liberx/backend/core/handles.c. It replays every sequence of
 * creates, dups, closes, destroys, reaps and one aging hook up to a fixed depth on a table of
 * three entries, and after each step checks every value the table ever handed out,
 * and some it never did, against a model: each object has a serial, a destroy ends it,
 * a reap frees, in entry order, every entry whose object a destroy ended,
 * an entry's generation advances at each close and the entry retires at its last one,
 * free entries are taken first in, first out, and a value is good exactly while its
 * entry is in use at its generation and its object lives. The hook sets the lowest free
 * record's generation, and the generation of the entry the next add takes, to their last
 * values, as the Fiasco backend's test hook does for records, so a sequence that reuses
 * either meets its retirement. Then the fixed cases: a value used after its entry is
 * taken again, an entry's retirement, the reuse order, the limit and the pool running
 * dry, every refusal of the lookup, and the reap after a destroy. Admission's cases
 * come first: an argument of one type, of several and of any, ERX_CAP_NULL, each
 * reserved value, and a request's order and lookups, counted by the core's test hook.
 * Prints "ok: N checks" or fails with the case and what disagreed.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/abi.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/service_wire.h"

#ifndef ERX_BACKEND_HANDLES_TEST_HOOKS
#error "the driver counts lookups through the core's test hook"
#endif

#define PAGE		((size_t)ERX_PAGE_SIZE)
#define LIMIT		3u
#define DEPTH		6u
#define SERIALS		(DEPTH + 1u)
#define OTHER_TYPE	ERX_K_GATE
#define RIGHTS		(ERX_HR_READ | ERX_HR_MAP)
#define GENERATION_LAST	ERX_BACKEND_HANDLE_GENERATION_LAST
#define NUMBER_MASK	((UINT64_C(1) << ERX_CAP_SLOT_BITS) - 1)

typedef enum op {
	OP_CREATE,
	OP_DUP,
	OP_CLOSE,
	OP_DESTROY,
	OP_REAP,
	OP_AGE
} op_t;

/* A step names an entry by number; the driver uses the value the model says that entry has, or last had. */
typedef struct step {
	op_t		op;
	uint32_t	number;
} step_t;

/* What the driver knows of objects, entries and the free list, with no record or table in it. */
typedef struct model {
	uint32_t	entry[LIMIT];		/* the serial plus one an entry names, or 0 */
	uint64_t	generation[LIMIT];	/* an entry's: its value's while in use, the next one's while free */
	uint64_t	issued[LIMIT];		/* the generation of the last value an entry gave, while given[] */
	bool		given[LIMIT];
	uint32_t	queue[LIMIT];		/* the free entries' numbers, first in first */
	uint32_t	queued;
	bool		grown;			/* whether the table has its page, whose entries joined the list */
	bool		live[SERIALS];
	uint32_t	refs[SERIALS];
	uint32_t	record[SERIALS];
	uint32_t	serials;
} model_t;

static uint32_t		 pages_left;
static uint32_t		 pages_held;
static const char	*current_case = "setup";
static unsigned long	 checks;
static step_t		 path[DEPTH];
static uint32_t		 unheld_count;
static uint32_t		 unheld_last;

static _Noreturn void
fail(const char *what, uint64_t detail)
{
	fprintf(stderr, "%s: %s (0x%llx)\n", current_case, what, (unsigned long long)detail);
	for (uint32_t i = 0; i < DEPTH; i++)
		fprintf(stderr, " step %u: op %d entry %u\n", i, (int)path[i].op, path[i].number);
	exit(1);
}

static void
check(bool ok, const char *what, uint64_t detail)
{
	checks++;
	if (!ok)
		fail(what, detail);
}

static uintptr_t
source_take(void)
{
	void *page = NULL;

	if (pages_left == 0)
		return (0);
	if (posix_memalign(&page, PAGE, PAGE) != 0)
		fail("the host gave no page", 0);
	pages_left--;
	pages_held++;
	memset(page, 0xa5, PAGE);
	return ((uintptr_t)page);
}

static void
source_give(uintptr_t page)
{
	if (pages_held == 0)
		fail("more pages given back than taken", page);
	pages_held--;
	free((void *)page);
}

static const erx_backend_grow_pages_t source = { .take = source_take, .give = source_give };

/*
 * The one lookup as a request's one capability field reaches it (docs/design-fiasco.md,
 * "Verification"): admission by a plan of that one field, of type needing needed, with
 * no own space, budget, group or thread, so every value goes to the lookup. *index is
 * the record.
 */
static int
find(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles, uint64_t value, erx_ktype_t type,
    uint32_t needed, uint32_t *index)
{
	const erx_backend_admit_alternative_t alternative = { .type = type, .rights = needed };
	const erx_backend_admit_field_t field = { .word = 0, .null = false, .count = 1, .alternatives = &alternative };
	const erx_backend_admit_plan_t plan = { .caller = ERX_BACKEND_CALLER_ANY, .count = 1, .fields = &field };
	static const uint64_t no_threads[1];
	const erx_backend_admit_facts_t facts = { .threads_live = no_threads };
	erx_backend_admitted_t admitted;
	const int status = erx_backend_handles_admit(objects, handles, &facts, &plan, &value, &admitted);

	if (status == ERX_OK)
		*index = admitted.index;
	return (status);
}

/*
 * The core's one copy of the entry value names in from, admitted first as the service
 * admits a duplicate's or a pass's handle: an argument of any type needing no right, so
 * every value, a reserved one included, goes to the lookup. *index is the record.
 */
static int
copy_value(erx_backend_grow_table_t *objects, const erx_backend_handles_t *from, uint64_t value,
    erx_backend_handles_t *to, uint32_t mask, uint64_t *copy, uint32_t *index, uint32_t *rights)
{
	static const erx_backend_admit_alternative_t any = { .type = ERX_BACKEND_TYPE_ANY, .rights = 0 };
	static const erx_backend_admit_field_t field = { .word = 0, .null = false, .count = 1, .alternatives = &any };
	static const erx_backend_admit_plan_t plan = { .caller = ERX_BACKEND_CALLER_ANY, .count = 1, .fields = &field };
	static const uint64_t no_threads[1];
	const erx_backend_admit_facts_t facts = { .threads_live = no_threads };
	erx_backend_admitted_t admitted;
	const int status = erx_backend_handles_admit(objects, from, &facts, &plan, &value, &admitted);

	if (status != ERX_OK)
		return (status);
	*index = admitted.index;
	return (erx_backend_handle_copy(objects, &admitted, to, mask, copy, rights));
}

static uint64_t
value_of(uint32_t number, uint64_t generation)
{
	return (generation << ERX_CAP_SLOT_BITS | number);
}

/* The value a step on entry number uses: the one it holds, else the last it gave, else generation 0's. */
static uint64_t
model_value(const model_t *model, uint32_t number)
{
	const uint32_t at = number - 1;

	if (model->entry[at] != 0)
		return (value_of(number, model->generation[at]));
	return (value_of(number, model->given[at] ? model->issued[at] : 0));
}

/* Whether value names an entry in use at its generation, the lookup's entry step, by the model alone. */
static bool
model_entry(const model_t *model, uint64_t value)
{
	const uint64_t number = value & NUMBER_MASK;

	return (number != 0 && number <= LIMIT && model->entry[number - 1] != 0 &&
	    model->generation[number - 1] == value >> ERX_CAP_SLOT_BITS);
}

/* What the lookup must answer for value, of any type and needing no right, by the model alone. */
static int
model_find(const model_t *model, uint64_t value)
{
	if (!model_entry(model, value))
		return (ERX_ESTALE);
	return (model->live[model->entry[(value & NUMBER_MASK) - 1] - 1] ? ERX_OK : ERX_ESTALE);
}

/* The entry an add takes, first in, first out, the table's one page joining in index order at the first; 0 when none. */
static uint32_t
model_take(model_t *model)
{
	uint32_t number;

	if (model->queued == 0 && !model->grown) {
		model->grown = true;
		for (number = 1; number <= LIMIT; number++)
			model->queue[model->queued++] = number;
	}
	if (model->queued == 0)
		return (0);
	number = model->queue[0];
	memmove(&model->queue[0], &model->queue[1], (model->queued - 1) * sizeof(model->queue[0]));
	model->queued--;
	return (number);
}

/* An add's value, checked against the entry the model took, and that entry given to serial. */
static void
model_give(model_t *model, uint32_t number, uint32_t serial, uint64_t value)
{
	const uint32_t at = number - 1;

	check(value == value_of(number, model->generation[at]), "an add took another entry or generation", value);
	model->entry[at] = serial + 1;
	model->issued[at] = model->generation[at];
	model->given[at] = true;
}

/* A closed entry: its generation advanced and the entry at the list's tail, or retired at its last generation. */
static void
model_release(model_t *model, uint32_t number)
{
	const uint32_t at = number - 1;

	model->entry[at] = 0;
	if (model->generation[at] == GENERATION_LAST)
		return;
	model->generation[at]++;
	model->queue[model->queued++] = number;
}

/* Sets a free entry's generation, as a test hook does. */
static void
entry_age(erx_backend_handles_t *handles, uint32_t number, uint64_t generation)
{
	((erx_backend_handle_entry_t *)erx_backend_grow_table_at(&handles->entries, number - 1))->generation = generation;
}

/* The lowest free record and the entry the next add takes, each set to its last generation. */
static void
age(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, model_t *model)
{
	for (uint32_t index = 0; index < erx_backend_grow_table_capacity(objects); index++)
		if (erx_backend_object_at(objects, index)->type == ERX_BACKEND_OBJECT_FREE) {
			erx_backend_object_at(objects, index)->generation = UINT32_MAX;
			break;
		}
	if (model->queued == 0)
		return;
	model->generation[model->queue[0] - 1] = GENERATION_LAST;
	entry_age(handles, model->queue[0], GENERATION_LAST);
}

/* One value the core must answer as the model does; a good one names its serial's record. */
static void
check_value(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles, const model_t *model,
    uint64_t value)
{
	uint32_t index = UINT32_MAX;
	const int want = model_find(model, value);
	const int got = find(objects, handles, value, ERX_K_MEMORY, 0, &index);

	check(got == want, "a handle answers otherwise than the model", value);
	if (got == ERX_OK)
		check(index == model->record[model->entry[(value & NUMBER_MASK) - 1] - 1], "a handle names another record",
		    value);
}

/* Every value an entry holds, last gave or gives next, its generation 0's, and values that name no entry. */
static void
check_all(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *handles, const model_t *model)
{
	static const uint64_t strays[] = { ERX_CAP_NULL, LIMIT + 1u, ERX_CAP_SELF, ERX_CAP_SELF_THREAD, UINT64_MAX };
	uint32_t used = 0;

	for (uint32_t number = 1; number <= LIMIT; number++) {
		check_value(objects, handles, model, value_of(number, model->generation[number - 1]));
		check_value(objects, handles, model, model_value(model, number));
		check_value(objects, handles, model, value_of(number, 0));
		used += model->entry[number - 1] != 0;
	}
	for (size_t at = 0; at < sizeof(strays) / sizeof(strays[0]); at++)
		check_value(objects, handles, model, strays[at]);
	check(erx_backend_handles_used(handles) == used, "the table miscounts its entries in use", used);
}

static void
apply(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, model_t *model, const step_t *step)
{
	const uint64_t value = step->number == 0 ? 0 : model_value(model, step->number);
	uint32_t index = UINT32_MAX, number, serial, dup_index, dup_rights;
	uint64_t handle = 0;
	bool freed = true, live;
	int status;

	switch (step->op) {
	case OP_CREATE:
		check(erx_backend_object_take(objects, ERX_K_MEMORY, 7, 9, &index) == ERX_OK, "a take failed", 0);
		for (serial = 0; serial < model->serials; serial++)
			check(!model->live[serial] || model->record[serial] != index, "a take reused a live record", index);
		status = erx_backend_handle_add(objects, handles, index, RIGHTS, &handle);
		number = model_take(model);
		if (number == 0) {
			check(status == ERX_ELIMIT, "an add past the limit was given", (uint64_t)status);
			erx_backend_object_unmake(objects, index);
			return;
		}
		check(status == ERX_OK, "an add failed", (uint64_t)status);
		model->record[model->serials] = index;
		model->live[model->serials] = true;
		model->refs[model->serials] = 1;
		model_give(model, number, model->serials++, handle);
		return;
	case OP_DUP:
		status = copy_value(objects, handles, value, handles, UINT32_MAX, &handle, &dup_index,
		    &dup_rights);
		if (model_find(model, value) != ERX_OK) {
			check(status == model_find(model, value), "a dup of a bad handle answered otherwise", value);
			return;
		}
		number = model_take(model);
		if (number == 0) {
			check(status == ERX_ELIMIT, "a dup past the limit was given", (uint64_t)status);
			return;
		}
		check(status == ERX_OK, "a dup failed", (uint64_t)status);
		serial = model->entry[step->number - 1] - 1;
		model->refs[serial]++;
		model_give(model, number, serial, handle);
		return;
	case OP_CLOSE:
		status = erx_backend_handle_close(objects, handles, value, &freed, &index);
		if (!model_entry(model, value)) {
			check(status == ERX_ESTALE, "a close of no entry answered otherwise", (uint64_t)status);
			return;
		}
		check(status == ERX_OK, "a close failed", (uint64_t)status);
		serial = model->entry[step->number - 1] - 1;
		live = model->live[serial];
		if (live)
			model->refs[serial]--;
		check(freed == (live && model->refs[serial] == 0), "a close's last reference misjudged", serial);
		if (freed) {
			check(index == model->record[serial], "a close freed another record", index);
			erx_backend_object_free(objects, index);
			model->live[serial] = false;
		}
		model_release(model, step->number);
		return;
	case OP_DESTROY:
		status = find(objects, handles, value, ERX_BACKEND_TYPE_ANY, 0, &index);
		check(status == model_find(model, value), "a destroy's find answered otherwise", value);
		if (status == ERX_OK) {
			erx_backend_object_free(objects, index);
			model->live[model->entry[step->number - 1] - 1] = false;
		}
		return;
	case OP_REAP:
		erx_backend_handles_reap(objects, handles);
		for (number = 1; number <= LIMIT; number++)
			if (model->entry[number - 1] != 0 && !model->live[model->entry[number - 1] - 1])
				model_release(model, number);
		return;
	case OP_AGE:
		age(objects, handles, model);
		return;
	}
}

/* Replays path[0..depth) on fresh tables, checking after each step. */
static void
replay(uint32_t depth)
{
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles;
	model_t model = { 0 };

	pages_left = UINT32_MAX;
	erx_backend_objects_init(&objects, &source);
	erx_backend_handles_init(&handles, LIMIT, &source);
	for (uint32_t i = 0; i < depth; i++) {
		apply(&objects, &handles, &model, &path[i]);
		check_all(&objects, &handles, &model);
	}
	erx_backend_handles_clear(&handles);
	erx_backend_grow_table_clear(&objects);
	check(pages_held == 0, "a table kept a page", pages_held);
}

static void
explore(uint32_t depth)
{
	static const op_t entry_ops[] = { OP_DUP, OP_CLOSE, OP_DESTROY };

	replay(depth);
	if (depth == DEPTH)
		return;
	path[depth] = (step_t){ .op = OP_CREATE };
	explore(depth + 1);
	path[depth] = (step_t){ .op = OP_AGE };
	explore(depth + 1);
	path[depth] = (step_t){ .op = OP_REAP };
	explore(depth + 1);
	for (size_t op = 0; op < sizeof(entry_ops) / sizeof(entry_ops[0]); op++)
		for (uint32_t number = 1; number <= LIMIT; number++) {
			path[depth] = (step_t){ .op = entry_ops[op], .number = number };
			explore(depth + 1);
		}
	path[depth] = (step_t){ 0 };
}

/* Fresh tables with every page they ask for: the records, and a handle table of limit entries. */
static void
open_tables(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, uint32_t limit, const char *name)
{
	current_case = name;
	pages_left = UINT32_MAX;
	erx_backend_objects_init(objects, &source);
	erx_backend_handles_init(handles, limit, &source);
}

static void
close_tables(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles)
{
	erx_backend_handles_clear(handles);
	erx_backend_grow_table_clear(objects);
	check(pages_held == 0, "a table kept a page", pages_held);
}

/* A new record of type with an entry naming it; returns the entry's value. */
static uint64_t
create(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, erx_ktype_t type, uint32_t *index)
{
	uint64_t value = 0;

	check(erx_backend_object_take(objects, type, 0, 0, index) == ERX_OK &&
	    erx_backend_handle_add(objects, handles, *index, RIGHTS, &value) == ERX_OK, "a create failed", type);
	return (value);
}

/* Closes value's entry as the last reference to its record, and frees the record. */
static void
close_last(erx_backend_grow_table_t *objects, erx_backend_handles_t *handles, uint64_t value)
{
	uint32_t index = UINT32_MAX;
	bool freed = false;

	check(erx_backend_handle_close(objects, handles, value, &freed, &index) == ERX_OK && freed, "a last close failed",
	    value);
	erx_backend_object_free(objects, index);
}

static void
count_unheld(uint32_t index)
{
	unheld_count++;
	unheld_last = index;
}

/*
 * The old value, used after its entry is taken again, names nothing: ERX_ESTALE, never
 * the new object, whether the new object is of the old one's type or of another.
 */
static void
case_stale_after_reuse(void)
{
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles;
	uint32_t index, found = UINT32_MAX;
	uint64_t old, fresh, other;

	open_tables(&objects, &handles, 1, "stale_after_reuse");
	old = create(&objects, &handles, ERX_K_MEMORY, &index);
	close_last(&objects, &handles, old);
	fresh = create(&objects, &handles, ERX_K_MEMORY, &index);
	check((fresh & NUMBER_MASK) == (old & NUMBER_MASK), "a table of one entry gave another", fresh);
	check(find(&objects, &handles, old, ERX_K_MEMORY, 0, &found) == ERX_ESTALE,
	    "the old value names the new object", found);
	close_last(&objects, &handles, fresh);
	other = create(&objects, &handles, OTHER_TYPE, &index);
	check(find(&objects, &handles, fresh, ERX_K_MEMORY, 0, &found) == ERX_ESTALE,
	    "a value whose entry another type took answers otherwise than ERX_ESTALE", other);
	close_tables(&objects, &handles);
}

/* An entry closed at its last generation retires: its value names nothing, and no add takes it again. */
static void
case_retirement(void)
{
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles;
	uint32_t index, found;
	uint64_t first, second, last, refused = 0;

	open_tables(&objects, &handles, 2, "retirement");
	first = create(&objects, &handles, ERX_K_MEMORY, &index);
	close_last(&objects, &handles, first);
	entry_age(&handles, 1, GENERATION_LAST);
	second = create(&objects, &handles, ERX_K_MEMORY, &index);
	last = create(&objects, &handles, ERX_K_MEMORY, &index);
	check(second == value_of(2, 0) && last == value_of(1, GENERATION_LAST), "the entries came in another order", last);
	check(find(&objects, &handles, last, ERX_K_MEMORY, 0, &found) == ERX_OK,
	    "a value at the last generation was refused", last);
	close_last(&objects, &handles, last);
	check(find(&objects, &handles, last, ERX_K_MEMORY, 0, &found) == ERX_ESTALE &&
	    find(&objects, &handles, first, ERX_K_MEMORY, 0, &found) == ERX_ESTALE,
	    "a retired entry's value was found", last);
	check(erx_backend_object_take(&objects, ERX_K_MEMORY, 0, 0, &index) == ERX_OK, "a take failed", 0);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &refused) == ERX_ELIMIT,
	    "a retired entry was taken again", refused);
	close_last(&objects, &handles, second);
	check(erx_backend_object_take(&objects, ERX_K_MEMORY, 0, 0, &index) == ERX_OK, "a take failed", 0);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &refused) == ERX_OK && refused == value_of(2, 1),
	    "the one entry left was not taken", refused);
	check(erx_backend_handles_used(&handles) == 1, "a retired entry counts as in use", 0);
	close_tables(&objects, &handles);
}

/* Never-used entries in index order, then the entry freed first is taken first. */
static void
case_reuse_order(void)
{
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles;
	uint64_t value[4];
	uint32_t index;

	open_tables(&objects, &handles, 4, "reuse_order");
	value[0] = create(&objects, &handles, ERX_K_MEMORY, &index);
	value[1] = create(&objects, &handles, ERX_K_MEMORY, &index);
	check(value[0] == value_of(1, 0) && value[1] == value_of(2, 0), "never-used entries were taken out of index order",
	    value[0]);
	close_last(&objects, &handles, value[0]);
	value[2] = create(&objects, &handles, ERX_K_MEMORY, &index);
	value[3] = create(&objects, &handles, ERX_K_MEMORY, &index);
	check(value[2] == value_of(3, 0) && value[3] == value_of(4, 0),
	    "a closed entry was taken before a never-used one", value[2]);
	value[0] = create(&objects, &handles, ERX_K_MEMORY, &index);
	check(value[0] == value_of(1, 1), "the closed entry was not taken last", value[0]);
	close_last(&objects, &handles, value[2]);
	close_last(&objects, &handles, value[0]);
	value[2] = create(&objects, &handles, ERX_K_MEMORY, &index);
	value[0] = create(&objects, &handles, ERX_K_MEMORY, &index);
	check(value[2] == value_of(3, 1) && value[0] == value_of(1, 2), "the entry freed first was not taken first",
	    value[2]);
	close_tables(&objects, &handles);
}

/*
 * A table limited only by its pages: an add with a free entry takes no page, the add
 * after the first page's last entry needs a grow, and close_all frees the record once.
 */
static void
case_limits_and_pool(void)
{
	const uint32_t per_page = (uint32_t)(PAGE / sizeof(erx_backend_handle_entry_t));
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles;
	uint32_t index, found;
	uint64_t handle, fifth = 0;
	bool freed;

	current_case = "limits_and_pool";
	pages_left = 0;
	erx_backend_objects_init(&objects, &source);
	check(erx_backend_object_take(&objects, ERX_K_MEMORY, 0, 0, &index) == ERX_ENOMEM,
	    "a take with no page was given", 0);
	pages_left = 2;
	check(erx_backend_object_take(&objects, ERX_K_MEMORY, 0, 0, &index) == ERX_OK && index == 0,
	    "the first take is not record 0", index);
	erx_backend_handles_init(&handles, per_page + 1, &source);
	pages_left = 0;
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_ENOMEM,
	    "an add with no page was given", 0);
	check(erx_backend_object_at(&objects, index)->handles == 0, "a refused add counted", 0);
	pages_left = 2;
	for (uint32_t i = 0; i < per_page; i++) {
		check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_OK && handle == i + 1u,
		    "an add within the first page failed", i);
		fifth = i == 4 ? handle : fifth;
	}
	pages_left = 0;
	check(erx_backend_handle_close(&objects, &handles, fifth, &freed, &found) == ERX_OK && !freed,
	    "a close of one of many handles failed", fifth);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_OK && handle == value_of(5, 1),
	    "an add with a free entry did not take it", handle);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_ENOMEM,
	    "a grow with no page was given", 0);
	pages_left = 1;
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_OK && handle == per_page + 1u,
	    "the add the limit allows failed", handle);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_ELIMIT,
	    "an add past the limit was given", 0);
	check(find(&objects, &handles, per_page + 2u, ERX_BACKEND_TYPE_ANY, 0, &found) == ERX_ESTALE,
	    "an entry past the limit was found", 0);
	check(erx_backend_object_at(&objects, 0)->handles == per_page + 1u &&
	    erx_backend_handles_used(&handles) == per_page + 1u, "the record or the table miscounts its handles", 0);
	unheld_count = 0;
	erx_backend_handles_close_all(&objects, &handles, count_unheld);
	check(unheld_count == 1 && unheld_last == 0 && erx_backend_object_at(&objects, 0)->handles == 0 &&
	    erx_backend_handles_used(&handles) == 0, "close_all misjudged the last handle", unheld_count);
	erx_backend_handles_clear(&handles);
	erx_backend_grow_table_clear(&objects);
	check(pages_held == 0, "a table kept a page", pages_held);
}

/*
 * Every refusal of the lookup, in its order; a copy's rights, its source's within the mask,
 * in its own table and in another; and a mapped or kept object outliving its last handle.
 */
static void
case_refusals(void)
{
	static const uint64_t strays[] = { ERX_CAP_NULL, 2, ERX_CAP_SELF, ERX_CAP_SELF_THREAD, UINT64_MAX };
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles, other;
	uint32_t index, found, copy_rights;
	uint64_t handle, copy = 0, theirs = 0, narrow = 0;
	bool freed;

	open_tables(&objects, &handles, 0, "refusals");
	check(erx_backend_object_take(&objects, ERX_K_MEMORY, 3, 4, &index) == ERX_OK, "a take failed", 0);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_ELIMIT,
	    "a table of no entries took one", 0);
	erx_backend_handles_init(&handles, ERX_CAPS_MAX, &source);
	check(erx_backend_handle_add(&objects, &handles, index, RIGHTS, &handle) == ERX_OK && handle == 1, "an add failed",
	    0);
	for (size_t at = 0; at < sizeof(strays) / sizeof(strays[0]); at++)
		check(find(&objects, &handles, strays[at], ERX_BACKEND_TYPE_ANY, 0, &found) == ERX_ESTALE,
		    "a value that names no entry in use was found", strays[at]);
	check(find(&objects, &handles, value_of(1, 1), ERX_BACKEND_TYPE_ANY, 0, &found) == ERX_ESTALE,
	    "a value of another generation was found", 0);
	check(find(&objects, &handles, handle, OTHER_TYPE, 0, &found) == ERX_ETYPE,
	    "a type was not checked", 0);
	check(find(&objects, &handles, handle, OTHER_TYPE, ERX_HR_WRITE, &found) == ERX_ETYPE,
	    "the rights were checked before the type", 0);
	check(find(&objects, &handles, handle, ERX_K_MEMORY, RIGHTS | ERX_HR_WRITE,
	    &found) == ERX_ERIGHTS, "a right the entry lacks was granted", 0);
	check(find(&objects, &handles, handle, ERX_K_MEMORY, RIGHTS, &found) == ERX_OK &&
	    found == index, "the rights the entry holds were refused", found);
	check(copy_value(&objects, &handles, handle, &handles, UINT32_MAX, &copy, &found, &copy_rights) ==
	    ERX_OK && found == index && copy_rights == RIGHTS &&
	    find(&objects, &handles, copy, ERX_K_MEMORY, RIGHTS, &found) == ERX_OK &&
	    find(&objects, &handles, copy, ERX_K_MEMORY, ERX_HR_WRITE, &found) ==
	    ERX_ERIGHTS, "a dup's rights are not its source's", copy);
	check(copy_value(&objects, &handles, handle, &handles, ERX_HR_READ, &narrow, &found, &copy_rights) ==
	    ERX_OK && copy_rights == ERX_HR_READ &&
	    find(&objects, &handles, narrow, ERX_K_MEMORY, ERX_HR_MAP, &found) ==
	    ERX_ERIGHTS, "a copy kept a right its mask left out", narrow);
	erx_backend_handles_init(&other, 1, &source);
	check(copy_value(&objects, &handles, handle, &other, RIGHTS | ERX_HR_WRITE, &theirs, &found,
	    &copy_rights) == ERX_OK && found == index && copy_rights == RIGHTS &&
	    find(&objects, &other, theirs, ERX_K_MEMORY, ERX_HR_WRITE, &found) ==
	    ERX_ERIGHTS, "a copy into another table gained a right its source lacks", theirs);
	check(erx_backend_handle_close(&objects, &other, theirs, &freed, &found) == ERX_OK && !freed &&
	    erx_backend_handle_close(&objects, &handles, narrow, &freed, &found) == ERX_OK && !freed,
	    "a copy's close failed", theirs);
	erx_backend_handles_clear(&other);
	check(copy_value(&objects, &handles, ERX_CAP_NULL, &handles, UINT32_MAX, &copy, &found,
	    &copy_rights) == ERX_ESTALE &&
	    erx_backend_handle_close(&objects, &handles, ERX_CAP_NULL, &freed, &found) == ERX_ESTALE,
	    "the null handle was dup'd or closed", 0);
	check(erx_backend_object_at(&objects, index)->creator == 3 && erx_backend_object_at(&objects, index)->budget == 4,
	    "a record lost its creator or budget", 0);
	check(erx_backend_handle_close(&objects, &handles, copy, &freed, &found) == ERX_OK && !freed, "a dup's close failed",
	    copy);
	erx_backend_object_at(&objects, index)->mappings = 1;
	check(erx_backend_handle_close(&objects, &handles, 1, &freed, &found) == ERX_OK && !freed,
	    "a mapped object went with its last handle", 0);
	check(erx_backend_handle_close(&objects, &handles, 1, &freed, &found) == ERX_ESTALE, "a closed entry closed again",
	    0);
	erx_backend_object_at(&objects, index)->mappings = 0;
	erx_backend_object_at(&objects, index)->kept = 1;
	check(!erx_backend_object_unreferenced(erx_backend_object_at(&objects, index)), "a kept record went unreferenced",
	    0);
	erx_backend_object_at(&objects, index)->kept = 0;
	check(erx_backend_object_unreferenced(erx_backend_object_at(&objects, index)), "an unreferenced record kept", 0);
	/* A record taken again is not kept, whatever its last object was. */
	erx_backend_object_at(&objects, index)->kept = 1;
	erx_backend_object_free(&objects, index);
	check(erx_backend_object_at(&objects, index)->type == ERX_BACKEND_OBJECT_FREE &&
	    erx_backend_object_at(&objects, index)->generation == 1, "a free did not move the generation on", 0);
	check(erx_backend_object_take(&objects, ERX_K_MEMORY, 3, 4, &found) == ERX_OK && found == index,
	    "a freed record was not taken again", found);
	check(erx_backend_object_at(&objects, index)->kept == 0, "a freed record kept its keep", 0);
	erx_backend_object_unmake(&objects, index);
	check(erx_backend_object_at(&objects, index)->type == ERX_BACKEND_OBJECT_FREE &&
	    erx_backend_object_at(&objects, index)->generation == 1, "an unmake moved the generation", 0);
	close_tables(&objects, &handles);
}

/*
 * The reap after a destroy, with the destroyed object's record already taken again for
 * a new object, as K25 has a deletion clear every slot naming the object: the creator's
 * entry and another table's entry to the object that went are both freed, so neither
 * table counts them and each old value answers ERX_ESTALE to a find and to a close; the
 * new object keeps every holder; and the other table's freed entry, taken again, gives
 * a value its old one does not equal.
 */
static void
case_reap_after_destroy(void)
{
	erx_backend_grow_table_t objects;
	erx_backend_handles_t creator, other;
	uint32_t index, again, found = UINT32_MAX;
	uint64_t gone, theirs = 0, kept, kept_theirs = 0, fresh = 0;
	bool freed = true;

	open_tables(&objects, &creator, 4, "reap_after_destroy");
	erx_backend_handles_init(&other, 2, &source);
	gone = create(&objects, &creator, ERX_K_MEMORY, &index);
	check(erx_backend_handle_add(&objects, &other, index, RIGHTS, &theirs) == ERX_OK && theirs == value_of(1, 0),
	    "the other table's add failed", theirs);
	erx_backend_object_free(&objects, index);
	kept = create(&objects, &creator, OTHER_TYPE, &again);
	check(again == index, "the record was not taken again", again);
	check(erx_backend_handle_add(&objects, &other, again, RIGHTS, &kept_theirs) == ERX_OK &&
	    kept_theirs == value_of(2, 0), "the other table's second add failed", kept_theirs);
	check(find(&objects, &other, theirs, ERX_BACKEND_TYPE_ANY, 0, &found) == ERX_ESTALE,
	    "a destroyed object's entry names the new one", found);
	erx_backend_handles_reap(&objects, &creator);
	erx_backend_handles_reap(&objects, &other);
	check(erx_backend_handles_used(&creator) == 1 && erx_backend_handles_used(&other) == 1,
	    "a destroyed object's entry stayed taken", erx_backend_handles_used(&other));
	check(erx_backend_object_at(&objects, again)->handles == 2, "the new object lost a holder",
	    erx_backend_object_at(&objects, again)->handles);
	check(find(&objects, &creator, gone, ERX_BACKEND_TYPE_ANY, 0, &found) == ERX_ESTALE &&
	    find(&objects, &other, theirs, ERX_BACKEND_TYPE_ANY, 0, &found) == ERX_ESTALE &&
	    erx_backend_handle_close(&objects, &other, theirs, &freed, &found) == ERX_ESTALE,
	    "a reaped entry's value answers otherwise than ERX_ESTALE", theirs);
	check(find(&objects, &other, kept_theirs, OTHER_TYPE, 0, &found) == ERX_OK && found == again,
	    "the new object's handle went with the reap", kept_theirs);
	check(erx_backend_handle_close(&objects, &other, kept_theirs, &freed, &found) == ERX_OK && !freed,
	    "a close of one of two handles failed", kept_theirs);
	check(erx_backend_handle_add(&objects, &other, again, RIGHTS, &fresh) == ERX_OK, "the other table's add failed",
	    fresh);
	check(find(&objects, &other, theirs, OTHER_TYPE, 0, &found) == ERX_ESTALE,
	    "a reaped entry's old value names the new object", found);
	check(fresh == value_of(1, 1), "the reaped entry was not taken first", fresh);
	check(erx_backend_handle_close(&objects, &other, fresh, &freed, &found) == ERX_OK && !freed,
	    "a close of one of two handles failed", fresh);
	erx_backend_handles_clear(&other);
	close_last(&objects, &creator, kept);
	close_tables(&objects, &creator);
}

/*
 * An own thread's handle names no entry, however many entries the table holds: a close
 * or a dup of it is ERX_ESTALE and every entry stays as it was, so a pass of one passes
 * no object. No entry's value reads as such a handle either.
 */
static void
case_thread_handle_names_no_entry(void)
{
	enum { ENTRIES = 1000 };
	static uint64_t values[ENTRIES];
	erx_backend_grow_table_t objects;
	erx_backend_handles_t handles;
	uint32_t index, found, rights, slot;
	uint64_t copy;
	bool freed;

	open_tables(&objects, &handles, ENTRIES, "thread_handle_names_no_entry");
	for (uint32_t at = 0; at < ENTRIES; at++)
		values[at] = create(&objects, &handles, ERX_K_MEMORY, &index);
	for (uint32_t at = 0; at < ERX_FIASCO_TASK_THREADS; at++) {
		const uint64_t thread = erx_fiasco_thread_handle(at);

		check(copy_value(&objects, &handles, thread, &handles, UINT32_MAX, &copy, &found, &rights) ==
		    ERX_ESTALE,
		    "a thread handle duplicated an entry", thread);
		check(erx_backend_handle_close(&objects, &handles, thread, &freed, &found) == ERX_ESTALE,
		    "a thread handle closed an entry", thread);
		check(erx_fiasco_thread_handle_index(thread, &slot) && slot == at, "a thread handle names another thread",
		    thread);
	}
	for (uint32_t at = 0; at < ENTRIES; at++) {
		check(find(&objects, &handles, values[at], ERX_K_MEMORY, 0, &found) == ERX_OK,
		    "an entry went with a thread handle's close", values[at]);
		check(!erx_fiasco_thread_handle_index(values[at], &slot), "an entry reads as a thread handle", values[at]);
		close_last(&objects, &handles, values[at]);
	}
	close_tables(&objects, &handles);
}

/*
 * Admission, through hand-written plans read from design-fiasco.md's "Admission" and
 * "Reserved values", never from the wire's rows. Each plan's field lies in word 1, so
 * a field read from another word answers otherwise.
 */
#define OWN_THREAD_LIVE		3u	/* the one index the facts' own threads hold */
#define OWN_THREAD_GONE		4u
#define OWN_BUDGET		ERX_HR_ALLOC	/* a task own budget: what its threads need */
#define ROOT_BUDGET		(ERX_HR_ALLOC | ERX_HR_SPACES | ERX_HR_CARVE | ERX_HR_INSPECT | ERX_HR_DUP | ERX_HR_GIVE)
#define ADMIT(a, takes, null, value, out) \
	admit_one((a), (takes), (uint32_t)(sizeof(takes) / sizeof((takes)[0])), (null), (value), (out))

static const erx_backend_admit_alternative_t takes_memory[] = { { .type = ERX_K_MEMORY, .rights = ERX_HR_MAP } };
static const erx_backend_admit_alternative_t takes_target[] = {
	{ .type = ERX_K_GROUP, .rights = ERX_HR_SIGNAL },
	{ .type = ERX_K_THREAD, .rights = ERX_HR_CONFIGURE },
};
static const erx_backend_admit_alternative_t takes_any[] = { { .type = ERX_BACKEND_TYPE_ANY, .rights = 0 } };
static const erx_backend_admit_alternative_t takes_space[] = { { .type = ERX_K_SPACE, .rights = ERX_HR_MAP } };
static const erx_backend_admit_alternative_t takes_space_destroy[] = { { .type = ERX_K_SPACE, .rights = ERX_HR_DESTROY } };
static const erx_backend_admit_alternative_t takes_budget[] = { { .type = ERX_K_BUDGET, .rights = ERX_HR_ALLOC } };
static const erx_backend_admit_alternative_t takes_budget_spaces[] = { { .type = ERX_K_BUDGET, .rights = ERX_HR_SPACES } };
static const erx_backend_admit_alternative_t takes_budget_destroy[] = { { .type = ERX_K_BUDGET, .rights = ERX_HR_DESTROY } };
static const erx_backend_admit_alternative_t takes_group[] = { { .type = ERX_K_GROUP, .rights = ERX_HR_SIGNAL } };
static const erx_backend_admit_alternative_t takes_thread_control[] = { { .type = ERX_K_THREAD, .rights = ERX_HR_CONTROL } };

static unsigned long	 lookups;

/* The core's test hook: one call for each run of the one lookup. */
void
erx_backend_handles_test_lookup(void)
{
	lookups++;
}

/* A record of each type the plans take, each named by an entry; the own threads; and the caller's facts. */
typedef struct admission {
	erx_backend_grow_table_t  objects;
	erx_backend_handles_t	  handles;
	uint64_t		  memory;	/* RIGHTS */
	uint64_t		  memory_read;	/* the same record, ERX_HR_READ alone */
	uint64_t		  group;	/* ERX_HR_SIGNAL */
	uint64_t		  thread;	/* ERX_HR_CONTROL, no ERX_HR_CONFIGURE */
	uint64_t		  stale;	/* a closed entry's value */
	uint32_t		  memory_index;
	uint32_t		  group_index;	/* also the home group */
	uint32_t		  budget_index;	/* the budget the facts' space is charged to */
	uint32_t		  space_index;	/* the facts' own space */
	uint64_t		  live[(ERX_FIASCO_TASK_THREADS + 63) / 64];
	erx_backend_admit_facts_t facts;
} admission_t;

static uint64_t
admission_entry(admission_t *a, uint32_t index, uint32_t rights)
{
	uint64_t value = 0;

	check(erx_backend_handle_add(&a->objects, &a->handles, index, rights, &value) == ERX_OK, "an add failed", index);
	return (value);
}

static void
admission_open(admission_t *a, const char *name)
{
	uint32_t index;
	bool freed;

	*a = (admission_t){ 0 };
	open_tables(&a->objects, &a->handles, 16, name);
	a->memory = create(&a->objects, &a->handles, ERX_K_MEMORY, &a->memory_index);
	a->memory_read = admission_entry(a, a->memory_index, ERX_HR_READ);
	check(erx_backend_object_take(&a->objects, ERX_K_GROUP, 0, 0, &a->group_index) == ERX_OK, "a take failed", 0);
	a->group = admission_entry(a, a->group_index, ERX_HR_SIGNAL);
	check(erx_backend_object_take(&a->objects, ERX_K_THREAD, 0, 0, &index) == ERX_OK, "a take failed", 0);
	a->thread = admission_entry(a, index, ERX_HR_CONTROL);
	check(erx_backend_object_take(&a->objects, ERX_K_BUDGET, 0, 0, &a->budget_index) == ERX_OK, "a take failed", 0);
	check(erx_backend_object_take(&a->objects, ERX_K_SPACE, 0, 0, &a->space_index) == ERX_OK, "a take failed", 0);
	a->stale = create(&a->objects, &a->handles, ERX_K_MEMORY, &index);
	check(erx_backend_handle_close(&a->objects, &a->handles, a->stale, &freed, &index) == ERX_OK, "a close failed", 0);
	a->live[OWN_THREAD_LIVE / 64] |= UINT64_C(1) << (OWN_THREAD_LIVE % 64);
	a->facts = (erx_backend_admit_facts_t){
		.space = a->space_index + 1,
		.budget = a->budget_index + 1,
		.group = a->group_index + 1,
		.threads = ERX_FIASCO_TASK_THREADS,
		.thread_base = ERX_FIASCO_THREAD_HANDLE_BASE,
		.threads_live = a->live,
	};
}

/* Admits value through a plan of one field, in word 1, that takes alternatives. */
static int
admit_one(const admission_t *a, const erx_backend_admit_alternative_t *alternatives, uint32_t count, bool null,
    uint64_t value, erx_backend_admitted_t *out)
{
	const erx_backend_admit_field_t field = { .word = 1, .null = null, .count = count, .alternatives = alternatives };
	const erx_backend_admit_plan_t plan = { .caller = ERX_BACKEND_CALLER_ANY, .count = 1, .fields = &field };
	const uint64_t words[] = { a->memory, value };

	return (erx_backend_handles_admit(&a->objects, &a->handles, &a->facts, &plan, words, out));
}

/* Whether out is what an admission named. */
static bool
admitted_is(const erx_backend_admitted_t *out, erx_backend_named_t named, erx_ktype_t type, uint32_t index,
    uint32_t entry, uint32_t rights)
{
	return (out->named == named && out->type == type && out->index == index && out->entry == entry &&
	    out->rights == rights);
}

/* An argument of one type: its entry's object and rights, then each refusal of the lookup. */
static void
case_admission_one_type(void)
{
	admission_t a;
	erx_backend_admitted_t out;

	admission_open(&a, "admission_one_type");
	check(ADMIT(&a, takes_memory, false, a.memory, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_RECORD, ERX_K_MEMORY, a.memory_index,
	    ERX_BACKEND_HANDLE_NUMBER(a.memory), RIGHTS), "an entry with the right was not admitted as itself", a.memory);
	check(ADMIT(&a, takes_memory, false, a.memory_read, &out) == ERX_ERIGHTS,
	    "an entry without the right the plan names was admitted", a.memory_read);
	check(ADMIT(&a, takes_memory, false, a.group, &out) == ERX_ETYPE, "an object of another type was admitted", a.group);
	check(ADMIT(&a, takes_memory, false, a.stale, &out) == ERX_ESTALE, "a closed entry was admitted", a.stale);
	close_tables(&a.objects, &a.handles);
}

/* An argument of several types: whichever of them the object has, with that type's rights. */
static void
case_admission_several_types(void)
{
	admission_t a;
	erx_backend_admitted_t out;

	admission_open(&a, "admission_several_types");
	check(ADMIT(&a, takes_target, false, a.group, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_RECORD, ERX_K_GROUP, a.group_index, ERX_BACKEND_HANDLE_NUMBER(a.group),
	    ERX_HR_SIGNAL), "a group was not admitted as one of two types", a.group);
	check(ADMIT(&a, takes_target, false, a.thread, &out) == ERX_ERIGHTS,
	    "a thread without its type's right was admitted", a.thread);
	check(ADMIT(&a, takes_target, false, a.memory, &out) == ERX_ETYPE,
	    "an object of none of the field's types was admitted", a.memory);
	check(ADMIT(&a, takes_target, false, a.stale, &out) == ERX_ESTALE, "a closed entry was admitted", a.stale);
	close_tables(&a.objects, &a.handles);
}

/* An argument of any type: every live object, and no reserved value, which goes to the lookup. */
static void
case_admission_any(void)
{
	const uint64_t reserved[] = { ERX_CAP_SELF, ERX_CAP_SELF_THREAD, erx_fiasco_thread_handle(OWN_THREAD_LIVE),
		ERX_CAP_NULL };
	admission_t a;
	erx_backend_admitted_t out;

	admission_open(&a, "admission_any");
	check(ADMIT(&a, takes_any, false, a.memory_read, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_RECORD, ERX_K_MEMORY, a.memory_index,
	    ERX_BACKEND_HANDLE_NUMBER(a.memory_read), ERX_HR_READ), "a memory entry was not admitted as any", a.memory_read);
	check(ADMIT(&a, takes_any, false, a.group, &out) == ERX_OK && out.type == ERX_K_GROUP,
	    "a group entry was not admitted as any", a.group);
	for (size_t at = 0; at < sizeof(reserved) / sizeof(reserved[0]); at++)
		check(ADMIT(&a, takes_any, false, reserved[at], &out) == ERX_ESTALE,
		    "a reserved value was admitted on an argument of any type", reserved[at]);
	close_tables(&a.objects, &a.handles);
}

/* ERX_CAP_NULL: no object, with no right, where the field admits it; the lookup's ERX_ESTALE where it does not. */
static void
case_admission_null(void)
{
	admission_t a;
	erx_backend_admitted_t out;

	admission_open(&a, "admission_null");
	check(ADMIT(&a, takes_memory, true, ERX_CAP_NULL, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_NOTHING, 0, 0, 0, 0), "ERX_CAP_NULL was not admitted as no object", 0);
	check(ADMIT(&a, takes_memory, true, a.memory, &out) == ERX_OK && out.named == ERX_BACKEND_NAMED_RECORD,
	    "a field that admits ERX_CAP_NULL refused an entry", a.memory);
	check(ADMIT(&a, takes_memory, false, ERX_CAP_NULL, &out) == ERX_ESTALE,
	    "ERX_CAP_NULL was admitted where the field does not admit it", 0);
	check(ADMIT(&a, takes_target, false, ERX_CAP_NULL, &out) == ERX_ESTALE,
	    "ERX_CAP_NULL was admitted where the field does not admit it", 0);
	close_tables(&a.objects, &a.handles);
}

/* Each reserved value, as the table of "Reserved values" resolves it, with the rights it carries, and no lookup. */
static void
case_admission_reserved(void)
{
	const uint64_t own = erx_fiasco_thread_handle(OWN_THREAD_LIVE);
	admission_t a;
	erx_backend_admitted_t out;

	admission_open(&a, "admission_reserved");
	lookups = 0;
	check(ADMIT(&a, takes_space, false, ERX_CAP_SELF, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_RECORD, ERX_K_SPACE, a.space_index, 0,
	    ERX_HR_MAP | ERX_HR_THREADS | ERX_HR_CAPS | ERX_HR_STOP), "ERX_CAP_SELF is not the own space", 0);
	check(ADMIT(&a, takes_space_destroy, false, ERX_CAP_SELF, &out) == ERX_ERIGHTS,
	    "the own space carried a right reserved_space lacks", 0);
	check(ADMIT(&a, takes_budget, false, ERX_CAP_SELF, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_RECORD, ERX_K_BUDGET, a.budget_index, 0, OWN_BUDGET),
	    "ERX_CAP_SELF is not the budget the own space is charged to", 0);
	check(ADMIT(&a, takes_budget_destroy, false, ERX_CAP_SELF, &out) == ERX_ERIGHTS,
	    "the own budget carried ERX_HR_DESTROY", 0);
	check(ADMIT(&a, takes_budget_spaces, false, ERX_CAP_SELF, &out) == ERX_ERIGHTS,
	    "a task own budget carried ERX_HR_SPACES, which its installed budget may lack", 0);
	check(ADMIT(&a, takes_group, false, ERX_CAP_SELF, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_RECORD, ERX_K_GROUP, a.group_index, 0, ERX_HR_SIGNAL),
	    "ERX_CAP_SELF is not the home group", 0);
	check(ADMIT(&a, takes_target, false, ERX_CAP_SELF, &out) == ERX_OK && out.type == ERX_K_GROUP &&
	    out.index == a.group_index, "ERX_CAP_SELF on a group or a thread is not the home group", 0);
	check(ADMIT(&a, takes_target, false, ERX_CAP_SELF_THREAD, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_CALLING_THREAD, ERX_K_THREAD, 0, 0, ERX_HR_CONFIGURE),
	    "ERX_CAP_SELF_THREAD is not the calling thread", 0);
	check(ADMIT(&a, takes_thread_control, false, ERX_CAP_SELF_THREAD, &out) == ERX_ERIGHTS,
	    "ERX_CAP_SELF_THREAD carried ERX_HR_CONTROL", 0);
	check(ADMIT(&a, takes_thread_control, false, own, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_OWN_THREAD, ERX_K_THREAD, OWN_THREAD_LIVE, 0,
	    ERX_HR_CONTROL | ERX_HR_CONFIGURE), "an own thread's handle is not that thread", own);
	check(ADMIT(&a, takes_target, false, own, &out) == ERX_OK && out.named == ERX_BACKEND_NAMED_OWN_THREAD,
	    "an own thread's handle on a group or a thread is not that thread", own);
	check(ADMIT(&a, takes_thread_control, false, erx_fiasco_thread_handle(OWN_THREAD_GONE), &out) == ERX_EINVAL,
	    "an own thread's handle with no thread at its index was admitted", OWN_THREAD_GONE);
	check(lookups == 0, "a reserved value took a lookup", lookups);
	check(ADMIT(&a, takes_thread_control, false, erx_fiasco_thread_handle(ERX_FIASCO_TASK_THREADS), &out) ==
	    ERX_ESTALE, "a handle past the own threads was not the lookup's", ERX_FIASCO_TASK_THREADS);
	check(ADMIT(&a, takes_thread_control, false, ERX_FIASCO_THREAD_HANDLE_BASE - 1, &out) == ERX_ESTALE,
	    "a handle below the own threads was not the lookup's", 0);
	check(ADMIT(&a, takes_memory, false, ERX_CAP_SELF, &out) == ERX_ESTALE &&
	    ADMIT(&a, takes_space, false, ERX_CAP_SELF_THREAD, &out) == ERX_ESTALE &&
	    ADMIT(&a, takes_group, false, own, &out) == ERX_ESTALE,
	    "a reserved value was admitted on a type that gives it no meaning", 0);
	a.facts.group = 0;
	check(ADMIT(&a, takes_group, false, ERX_CAP_SELF, &out) == ERX_EINVAL, "a home group was admitted with none", 0);
	a.facts.budget = 0;
	check(ADMIT(&a, takes_budget, false, ERX_CAP_SELF, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_ROOT_BUDGET, ERX_K_BUDGET, 0, 0, OWN_BUDGET),
	    "a task's ERX_CAP_SELF charged to the root's budget is not that budget with ALLOC alone", 0);
	check(ADMIT(&a, takes_budget_spaces, false, ERX_CAP_SELF, &out) == ERX_ERIGHTS,
	    "a task charged to the root's budget carried the root's ERX_HR_SPACES", 0);
	a.facts.space = 0;
	check(ADMIT(&a, takes_space, false, ERX_CAP_SELF, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_ROOT_SPACE, ERX_K_SPACE, 0, 0,
	    ERX_HR_MAP | ERX_HR_THREADS | ERX_HR_CAPS | ERX_HR_STOP), "the root's ERX_CAP_SELF is not its own space", 0);
	check(ADMIT(&a, takes_budget_spaces, false, ERX_CAP_SELF, &out) == ERX_OK &&
	    admitted_is(&out, ERX_BACKEND_NAMED_ROOT_BUDGET, ERX_K_BUDGET, 0, 0, ROOT_BUDGET),
	    "the root's ERX_CAP_SELF is not its own budget with the root's set", 0);
	close_tables(&a.objects, &a.handles);
}

/*
 * The core's copy and close of an admitted argument: an entry's copy holds the entry's
 * rights the mask keeps and names its record, and the close frees the entry admitted,
 * once: a second close of the same argument finds it free, ERX_ESTALE;
 * an argument a reserved value gave names no entry, so neither copies what it carries
 * (the own space's rights here) nor closes anything: ERX_ESTALE, the table as it was.
 */
static void
case_admission_copy_and_close(void)
{
	static const erx_backend_admit_alternative_t any = { .type = ERX_BACKEND_TYPE_ANY, .rights = 0 };
	static const erx_backend_admit_alternative_t space = { .type = ERX_K_SPACE, .rights = 0 };
	admission_t a;
	erx_backend_admitted_t source, own, copied;
	uint64_t copy = 0, none = 0;
	uint32_t rights = 0, used, index = UINT32_MAX;
	bool freed = true;

	admission_open(&a, "admission_copy_and_close");
	check(admit_one(&a, &any, 1, false, a.memory, &source) == ERX_OK, "an entry was not admitted", 0);
	check(erx_backend_handle_copy(&a.objects, &source, &a.handles, ERX_HR_READ | ERX_HR_JIT, &copy, &rights) ==
	    ERX_OK && rights == ERX_HR_READ, "a copy holds other than its entry's rights the mask keeps", rights);
	check(admit_one(&a, &any, 1, false, copy, &copied) == ERX_OK && copied.index == a.memory_index &&
	    copied.rights == ERX_HR_READ, "a copy names another record or holds other rights", copied.index);
	used = erx_backend_handles_used(&a.handles);
	check(erx_backend_handle_close_admitted(&a.objects, &a.handles, &copied, &freed, &index) == ERX_OK && !freed &&
	    index == a.memory_index && erx_backend_handles_used(&a.handles) == used - 1,
	    "an admitted close freed other than its entry", index);
	check(erx_backend_handle_close_admitted(&a.objects, &a.handles, &copied, &freed, &index) == ERX_ESTALE &&
	    erx_backend_handles_used(&a.handles) == used - 1, "an admitted entry was freed twice", used);
	check(admit_one(&a, &any, 1, false, copy, &copied) == ERX_ESTALE, "a closed copy was admitted", copy);

	check(admit_one(&a, &space, 1, false, ERX_CAP_SELF, &own) == ERX_OK && own.entry == 0,
	    "the own space was not admitted", 0);
	own.rights = UINT32_MAX;
	used = erx_backend_handles_used(&a.handles);
	check(erx_backend_handle_copy(&a.objects, &own, &a.handles, UINT32_MAX, &none, &rights) == ERX_ESTALE &&
	    erx_backend_handle_close_admitted(&a.objects, &a.handles, &own, &freed, &index) == ERX_ESTALE &&
	    erx_backend_handles_used(&a.handles) == used, "a reserved value's argument was copied or closed", used);
	close_tables(&a.objects, &a.handles);
}

/*
 * A request of three fields: the first refusal answers, whatever follows it; an admitted
 * request gives each field its own argument, from its own word, with one lookup for each
 * argument that is not a reserved value, the cost "What admission costs" states.
 */
static void
case_admission_request(void)
{
	const erx_backend_admit_field_t fields[] = {
		{ .word = 2, .null = false, .count = 1, .alternatives = takes_memory },
		{ .word = 0, .null = false, .count = 2, .alternatives = takes_target },
		{ .word = 1, .null = true, .count = 1, .alternatives = takes_space },
	};
	const erx_backend_admit_plan_t plan = { .caller = ERX_BACKEND_CALLER_ROOT, .count = 3, .fields = fields };
	admission_t a;
	erx_backend_admitted_t out[3];

	admission_open(&a, "admission_request");
	check(erx_backend_handles_admit(&a.objects, &a.handles, &a.facts, &plan,
	    (const uint64_t[]){ a.stale, ERX_CAP_SELF, a.group }, out) == ERX_ETYPE,
	    "a request whose first two arguments are refused answered otherwise than the first's", 0);
	check(erx_backend_handles_admit(&a.objects, &a.handles, &a.facts, &plan,
	    (const uint64_t[]){ a.memory, ERX_CAP_SELF, a.memory_read }, out) == ERX_ERIGHTS,
	    "a request whose first argument is refused answered otherwise", 0);
	lookups = 0;
	check(erx_backend_handles_admit(&a.objects, &a.handles, &a.facts, &plan,
	    (const uint64_t[]){ erx_fiasco_thread_handle(OWN_THREAD_LIVE), ERX_CAP_SELF, a.memory }, out) == ERX_OK &&
	    out[0].index == a.memory_index && out[1].named == ERX_BACKEND_NAMED_OWN_THREAD &&
	    out[2].type == ERX_K_SPACE && out[2].index == a.space_index, "a request's arguments are not its own fields'", 0);
	check(lookups == 1, "an admitted request took other than one lookup for its one entry", lookups);
	lookups = 0;
	check(erx_backend_handles_admit(&a.objects, &a.handles, &a.facts, &plan,
	    (const uint64_t[]){ a.group, ERX_CAP_NULL, a.memory }, out) == ERX_OK &&
	    out[1].named == ERX_BACKEND_NAMED_RECORD && out[2].named == ERX_BACKEND_NAMED_NOTHING,
	    "a request of two entries and no object was refused", 0);
	check(lookups == 2, "an admitted request took other than one lookup for each entry", lookups);
	close_tables(&a.objects, &a.handles);
}

int
main(void)
{
	case_admission_one_type();
	case_admission_several_types();
	case_admission_null();
	case_admission_any();
	case_admission_reserved();
	case_admission_request();
	case_admission_copy_and_close();
	case_stale_after_reuse();
	case_reuse_order();
	case_retirement();
	case_limits_and_pool();
	case_refusals();
	case_reap_after_destroy();
	case_thread_handle_names_no_entry();
	current_case = "sequences";
	explore(0);
	printf("ok: %lu checks\n", checks);
	return (0);
}
