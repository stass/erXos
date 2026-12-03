/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_BACKEND_HANDLES_H
#define ERX_BACKEND_HANDLES_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/cdefs.h"
#include "liberx/backend/core/grow_table.h"

/*
 * Object records and handle tables (docs/design-fiasco.md, "Handles"). The service
 * keeps one table of object records and one handle table per task. A handle's value is
 * laid out as every capability value is (abi/kernel.txt, "Capability values and
 * tables"): bits 0-23 hold the entry's number, its index plus one, so 0 stays
 * ERX_CAP_NULL, and bits 24-63 the entry's generation. An entry names a record and the
 * generation the record had when the entry was made, and holds the rights its holder
 * has to the object.
 *
 * Two generations, each advanced by the one free that changes it. A close advances the
 * entry's, so the value its holder had names nothing from then on; a record's free
 * advances the record's, so an entry made for the object that went names nothing
 * either; the reap frees such an entry in whichever table holds it, as K25 of
 * docs/design-kernel.md has a deletion clear every slot naming the object. An entry or
 * a record that reaches the last value of its generation retires at its free and is
 * never taken again, so no generation wraps back to a value a holder may still keep.
 * Free entries are taken first in, first out, and a table grows by a page only when
 * none is free.
 *
 * Every use of a handle goes through erx_backend_handles_admit, erx_backend_handle_find,
 * or erx_backend_handle_close for the holder's own entry, and so through the one lookup:
 * the entry's number within the table, the entry in use and the value's generation
 * equal to the entry's, then the record live at the entry's record generation, each
 * failing ERX_ESTALE; then the type, ERX_ETYPE; then the rights, ERX_ERIGHTS.
 *
 * Every decision is here and every effect is the caller's: the core says which record
 * a create took, or that a close left a record with no handle and no mapping, and the
 * caller frees what the record's type holds before it frees the record. The core takes
 * pages only through each table's source, so it builds for the host and its tests run
 * there.
 */

/*
 * What a record is: the ABI object type of the object it holds (ERX_K_*), or one of
 * the two record states, free and retired. The ABI numbers its types from 1 to 65535
 * (abi/kernel.txt, "Object types"), so neither state is a type number, and a record
 * that a grow adds reads zero, free.
 */
#define ERX_BACKEND_OBJECT_FREE		UINT32_C(0)
#define ERX_BACKEND_OBJECT_RETIRED	UINT32_MAX

/* The number of the entry a handle names: its index plus one, 0 for ERX_CAP_NULL's, which names none. */
#define ERX_BACKEND_HANDLE_NUMBER_MASK	((UINT64_C(1) << ERX_CAP_SLOT_BITS) - 1)
#define ERX_BACKEND_HANDLE_NUMBER(handle)	((uint32_t)((handle) & ERX_BACKEND_HANDLE_NUMBER_MASK))

/* A plan's `any`, and erx_backend_handle_find's: a live object of any type will do. Neither a type number nor a state. */
#define ERX_BACKEND_TYPE_ANY	(UINT32_MAX - 1)

/* The last value of an entry's generation, the most a handle's generation bits hold. */
#define ERX_BACKEND_HANDLE_GENERATION_LAST	((UINT64_C(1) << ERX_CAP_GENERATION_BITS) - 1)

/* A record's budget when it is charged to the root's own budget, which has no record. */
#define ERX_BACKEND_BUDGET_ROOT	UINT64_MAX

typedef struct erx_backend_object {
	erx_ktype_t	type;		/* ERX_K_*, or ERX_BACKEND_OBJECT_FREE or _RETIRED */
	uint32_t	creator;	/* the task that made it, the one whose destroy is honoured */
	uint64_t	budget;		/* the index of the budget record it is charged to, or ERX_BACKEND_BUDGET_ROOT */
	uint32_t	generation;
	uint32_t	handles;	/* entries in any table naming this record at this generation */
	uint32_t	mappings;	/* maps made of it, which keep it while it has no handle */
	uint32_t	ending;		/* nonzero: ended by the service before it answers (fiasco/object.c) */
	uint32_t	kept;		/* nonzero: kept until the machine ends (erx_fiasco_object_keep) */
} erx_backend_object_t;

typedef struct erx_backend_handle_entry {
	uint64_t	generation;		/* the entry's own: a handle's bits 24-63 while in use, the next one's while free */
	uint32_t	object;			/* the record's index plus one, or 0 for an entry not in use */
	uint32_t	object_generation;	/* the record's generation when the entry was made */
	uint32_t	rights;			/* the holder's erXos rights to the object (ERX_HR_*) */
	uint32_t	next_free;		/* on the free list: the next free entry's number, or 0 at its tail */
} erx_backend_handle_entry_t;

typedef struct erx_backend_handles {
	erx_backend_grow_table_t entries;	/* erx_backend_handle_entry_t */
	uint32_t	limit;			/* the most entries, the cap_limit its space was made with */
	uint32_t	free_first;		/* the free list's head and tail, as entry numbers, or 0 when empty */
	uint32_t	free_last;
} erx_backend_handles_t;

/*
 * Admission (docs/design-fiasco.md, "Admission"). Each call the service answers has an
 * admission plan, a constant the wire's generator emits from the call's rows in
 * abi/erx_abi.txt: who may make the call, and each capability field of its request in
 * the request's order, with the word it lies in, the object types it takes, each with
 * the rights it needs, and whether it admits ERX_CAP_NULL as no object.
 * erx_backend_handles_admit takes the fields in that order and gives one admitted
 * argument for each, or the first refusal.
 */

/*
 * Who may make a call. The dispatch checks it before admission, which does not read it.
 * The root alone is zero, so a plan that leaves it out fails closed.
 */
typedef enum erx_backend_caller_rule {
	ERX_BACKEND_CALLER_ROOT,
	ERX_BACKEND_CALLER_ANY
} erx_backend_caller_rule_t;

/*
 * One object type a field takes, ERX_K_* or ERX_BACKEND_TYPE_ANY, with the rights
 * (ERX_HR_*) it needs. A field's types are distinct, at most one of them space, budget
 * or group, and ERX_BACKEND_TYPE_ANY stands alone, as the wire's rows are, so no value
 * depends on their order.
 */
typedef struct erx_backend_admit_alternative {
	erx_ktype_t	type;
	uint32_t	rights;
} erx_backend_admit_alternative_t;

typedef struct erx_backend_admit_field {
	uint32_t	word;		/* its index in the request's words */
	bool		null;		/* whether it admits ERX_CAP_NULL, as no object */
	uint32_t	count;		/* how many alternatives, at least one */
	const erx_backend_admit_alternative_t *alternatives;	/* in the row's order */
} erx_backend_admit_field_t;

typedef struct erx_backend_admit_plan {
	erx_backend_caller_rule_t caller;
	uint32_t	count;		/* how many capability fields */
	const erx_backend_admit_field_t *fields;	/* in the request's order */
} erx_backend_admit_plan_t;

/*
 * What admission knows of the caller beside its handle table, from its task's row: its
 * space, the budget its space is charged to, its home group, and which of its own
 * threads live. An own thread's handle is thread_base plus its index (the backend's
 * wire gives both), and threads_live has a bit for each of threads indices. Each record
 * is its index plus one, 0 for the root's own space and budget, which have none, and
 * for no home group.
 */
typedef struct erx_backend_admit_facts {
	uint32_t	space;		/* its space's record */
	uint32_t	budget;		/* the budget record its space is charged to */
	uint32_t	group;		/* its home group's record */
	uint32_t	threads;	/* how many indices an own thread may have */
	uint64_t	thread_base;	/* the handle of the own thread at index 0 */
	const uint64_t	*threads_live;	/* a bit for each index, set while a thread is there */
} erx_backend_admit_facts_t;

/* What an admitted argument names. */
typedef enum erx_backend_named {
	ERX_BACKEND_NAMED_NOTHING,		/* ERX_CAP_NULL, where the field admits it */
	ERX_BACKEND_NAMED_RECORD,		/* the record at index: an entry's, or the own space, budget or home group */
	ERX_BACKEND_NAMED_ROOT_SPACE,		/* the root's own space, which has no record */
	ERX_BACKEND_NAMED_ROOT_BUDGET,		/* the own budget when it is the root's, which has no record */
	ERX_BACKEND_NAMED_CALLING_THREAD,	/* the thread that made the request */
	ERX_BACKEND_NAMED_OWN_THREAD		/* the caller's own thread at index */
} erx_backend_named_t;

typedef struct erx_backend_admitted {
	erx_backend_named_t named;
	erx_ktype_t	type;		/* the record's type, or the type a reserved value resolved by; 0 for nothing */
	uint32_t	index;		/* the record's index, or the own thread's; else 0 */
	uint32_t	entry;		/* the number of the entry that reached it, or 0 */
	uint64_t	generation;	/* that entry's generation when it was admitted, or 0 */
	uint32_t	rights;		/* the entry's rights, or those the reserved value carries */
} erx_backend_admitted_t;

/* The object records, empty, whose pages come from source. */
void	erx_backend_objects_init(erx_backend_grow_table_t *objects, const erx_backend_grow_pages_t *source);

/* The record at index, or NULL past the table. */
erx_backend_object_t	*erx_backend_object_at(const erx_backend_grow_table_t *objects, uint32_t index);

/*
 * Takes the lowest free record for an object of this type and creator, with no handle
 * and no mapping. ERX_ENOMEM when the table cannot grow.
 */
int	erx_backend_object_take(erx_backend_grow_table_t *objects, erx_ktype_t type, uint32_t creator, uint64_t budget,
	    uint32_t *index) ERX_WARN_UNUSED_RESULT;

/*
 * Frees a live record: every entry naming it is stale from now on. A record at its
 * last generation is retired and never taken again. Returns whether any entry still
 * named it, so that the caller reaps (erx_backend_handles_reap).
 */
bool	erx_backend_object_free(erx_backend_grow_table_t *objects, uint32_t index);

/*
 * Returns a record no entry has ever named, as a create that failed leaves it, to free
 * at the generation it had, so a record that never held an object stays at generation 0.
 */
void	erx_backend_object_unmake(erx_backend_grow_table_t *objects, uint32_t index);

/* Whether a record holds an object: neither free nor retired. */
bool	erx_backend_object_live(const erx_backend_object_t *);

/* Whether a live record has no handle, no mapping and no keep, and so is to be freed. */
bool	erx_backend_object_unreferenced(const erx_backend_object_t *);

/*
 * An empty handle table of at most limit entries; a table holds no more than its
 * grow table's limit either, whatever limit says.
 */
void	erx_backend_handles_init(erx_backend_handles_t *, uint32_t limit, const erx_backend_grow_pages_t *source);

/* How many of the table's entries are in use. */
uint32_t	erx_backend_handles_used(const erx_backend_handles_t *);

/*
 * Adds an entry naming the live record at index with these rights, in the free list's
 * first entry, and counts it in the record. ERX_ELIMIT when every entry up to the
 * limit is in use; ERX_ENOMEM when the list is empty and the table cannot grow.
 */
int	erx_backend_handle_add(erx_backend_grow_table_t *objects, erx_backend_handles_t *, uint32_t index,
	    uint32_t rights, uint64_t *handle) ERX_WARN_UNUSED_RESULT;

/*
 * The record a handle names, which must be of type, or of any live type for
 * ERX_BACKEND_TYPE_ANY, through an entry holding every right of needed. ERX_ESTALE
 * for a value that names no entry in use at its generation, or whose object has gone;
 * ERX_ETYPE for a live object of another type; ERX_ERIGHTS for an entry that lacks a
 * right of needed.
 */
int	erx_backend_handle_find(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *, uint64_t handle,
	    erx_ktype_t type, uint32_t needed, uint32_t *index) ERX_WARN_UNUSED_RESULT;

/*
 * Admits a request's capability fields, as plan names them, into one argument each, in
 * the request's order: admitted holds plan->count of them, and words every word a
 * field names, as the decoder accepted them. ERX_CAP_NULL is no object on a field that
 * admits it. A reserved value resolves by the first of the field's types that gives it
 * a meaning (docs/design-fiasco.md, "Reserved values"): ERX_CAP_SELF names the own
 * space, the own budget or the home group, ERX_EINVAL when there is none;
 * ERX_CAP_SELF_THREAD the calling thread; an own thread's handle that thread, ERX_EINVAL
 * when its index holds none; and ERX_ERIGHTS when what it carries lacks a right the
 * type needs. Every other value goes through the one lookup with the field's types and
 * rights, and on a field of several types answers ERX_ETYPE when its object has none of
 * them. Returns the first refusal; the arguments from the refused field on are then
 * unset, and no table changes.
 */
int	erx_backend_handles_admit(const erx_backend_grow_table_t *objects, const erx_backend_handles_t *,
	    const erx_backend_admit_facts_t *facts, const erx_backend_admit_plan_t *plan, const uint64_t *words,
	    erx_backend_admitted_t *admitted) ERX_WARN_UNUSED_RESULT;

#ifdef ERX_BACKEND_HANDLES_TEST_HOOKS
/* Called at each run of the one lookup; the host driver defines it to count admission's lookups. */
void	erx_backend_handles_test_lookup(void);
#endif

/*
 * Adds an entry to to's table naming the record source names, holding the rights of
 * source's entry that mask keeps, and gives the rights the copy holds. source is an
 * argument erx_backend_handles_admit took from an entry in the request being served, so
 * the copy needs no second lookup; a reserved value names no entry, ERX_ESTALE, and
 * nothing is copied from what it carries. It is the one way an entry is made from
 * another, a duplicate (to is the table that admitted source) or a pass, so a copy never
 * holds a right its source lacks. Then erx_backend_handle_add's refusals.
 */
int	erx_backend_handle_copy(erx_backend_grow_table_t *objects, const erx_backend_admitted_t *source,
	    erx_backend_handles_t *to, uint32_t mask, uint64_t *copy, uint32_t *rights) ERX_WARN_UNUSED_RESULT;

/*
 * Frees handle's entry, whether or not its object still lives: the lookup's entry step
 * alone, so ERX_ESTALE for a value that names no entry in use at its generation. The
 * entry takes a holder off its record only while the record is the object the entry
 * was made for. *freed is set to whether the entry was the last reference to a live
 * record, which the caller then frees. *index is set to the record whenever the entry
 * named a live one, and left alone for a stale entry.
 */
int	erx_backend_handle_close(erx_backend_grow_table_t *objects, erx_backend_handles_t *, uint64_t handle,
	    bool *freed, uint32_t *index) ERX_WARN_UNUSED_RESULT;

/*
 * Frees the entry of handles that argument, admitted from it in the request being
 * served, names, as erx_backend_handle_close frees one, with no second lookup: its
 * record is live, so *freed and *index are always set. A reserved value names no entry,
 * and an entry no longer in use at the generation admission saw (an argument paired with
 * another table, or closed already) is not freed again: ERX_ESTALE for both.
 */
int	erx_backend_handle_close_admitted(erx_backend_grow_table_t *objects, erx_backend_handles_t *,
	    const erx_backend_admitted_t *argument, bool *freed, uint32_t *index) ERX_WARN_UNUSED_RESULT;

/*
 * Closes every entry in use, as erx_backend_handle_close does, and calls unheld with
 * each live record whose last reference that was, which the caller then frees.
 */
void	erx_backend_handles_close_all(erx_backend_grow_table_t *objects, erx_backend_handles_t *,
	    void (*unheld)(uint32_t index));

/*
 * Frees every entry in use whose object has gone, its record no longer live at the
 * generation the entry was made for, in entry order. Each frees as a close frees it:
 * its generation advanced and the entry at the free list's tail, or retired at its last
 * generation. No record's holders change, since an entry whose object went holds none,
 * whatever object its record holds now.
 */
void	erx_backend_handles_reap(erx_backend_grow_table_t *objects, erx_backend_handles_t *);

/* Gives the table's pages back; its entries must all have been closed. */
void	erx_backend_handles_clear(erx_backend_handles_t *);

#endif /* ERX_BACKEND_HANDLES_H */
