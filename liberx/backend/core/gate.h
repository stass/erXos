/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_BACKEND_GATE_H
#define ERX_BACKEND_GATE_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/cdefs.h"
#include "liberx/backend/core/grow_table.h"
#include "liberx/backend/core/park_table.h"

/*
 * Fault gates' core (docs/design-fiasco.md, "Fault gates"), which the Fiasco backend
 * runs. A gate is a queue of records, each an erx_fault with its space's label, and the
 * one thread bound to it. It carries records and nothing else.
 *
 * Every queue entry lives in the record it stands for, which the caller owns: a
 * fault's in its space's fault entries, an exit's in its space's row. So posting
 * allocates nothing, and an entry is queued at one gate at most. Each gate keeps
 * its entries oldest first, and a thread's take gets the oldest record of every
 * gate bound to it, by the order of posting.
 *
 * Each gate has a notice, a kernel object that says "a record waits" to the bound
 * thread, which keeps one undelivered notice and coalesces further triggers into it.
 * One rule makes every wake: whenever a gate holds a record and is bound to a thread,
 * a notice is queued at that thread, or the thread has received one and not yet
 * taken. The steps below keep it by naming the gate whose notice the caller triggers
 * after the step: every post, a bind that leaves a record for its thread, and a take
 * that leaves one for its thread. The core keeps no list of waiters and owes no up.
 *
 * It reads no clock and calls no kernel, so the host's tests run this same code.
 * The service-side steps run under the caller's serialisation (the Fiasco
 * service's one thread); erx_backend_gate_wait is the waiting thread's side.
 */

typedef struct erx_backend_gate erx_backend_gate_t;

/* A thread is named by the caller's own nonzero id below 2^32; 0 names none. */
#define ERX_BACKEND_GATE_NO_THREAD	UINT64_C(0)

typedef struct erx_backend_gate_entry erx_backend_gate_entry_t;
struct erx_backend_gate_entry {
	erx_backend_gate_entry_t *next;		/* towards the newest, while queued */
	erx_backend_gate_entry_t *prev;
	erx_backend_gate_t	*gate;		/* where it is queued, or NULL */
	uint64_t		 order;		/* when it was posted, among every gate's records */
	uint64_t		 label;		/* its space's label */
	erx_fault_t		 record;
};

struct erx_backend_gate {
	erx_backend_gate_entry_t  *head;	/* the oldest record */
	erx_backend_gate_entry_t  *tail;
	uint64_t		   thread;	/* the bound thread, or ERX_BACKEND_GATE_NO_THREAD */
	uint32_t		   index;	/* its creator's, as erx_backend_gate_open took it */
	bool			   live;
};

/* Every gate, by the index its creator gave it, and the order of the next post. */
typedef struct erx_backend_gates {
	erx_backend_grow_table_t table;		/* erx_backend_gate_t */
	uint64_t		 posted;
} erx_backend_gates_t;

/* No gate; the table's pages come from source. */
void	erx_backend_gates_init(erx_backend_gates_t *, const erx_backend_grow_pages_t *source);

/* An unbound gate at index, with an empty queue. ERX_ENOMEM when the table cannot grow to it. */
int	erx_backend_gate_open(erx_backend_gates_t *, uint32_t index) ERX_WARN_UNUSED_RESULT;

/* The live gate at index, or NULL. */
erx_backend_gate_t *erx_backend_gate_at(const erx_backend_gates_t *, uint32_t index);

/*
 * A gate's end: its queue is dropped, each entry left unqueued, and it is unbound.
 * Who names it as a fault gate is the caller's to clear.
 */
void	erx_backend_gate_close(erx_backend_gates_t *, uint32_t index);

/*
 * Binds the gate to thread, replacing the thread bound before, or unbinds it for
 * ERX_BACKEND_GATE_NO_THREAD. The gate itself when its queue holds a record for the
 * new thread, whose notice the caller triggers; else NULL.
 */
erx_backend_gate_t *erx_backend_gate_bind(erx_backend_gate_t *, uint64_t thread);

/*
 * Queues the entry at the gate, first withdrawing it if it is queued, with this record
 * and label, as the newest. Returns the gate, since every post triggers its notice,
 * after the append.
 */
erx_backend_gate_t *erx_backend_gate_post(erx_backend_gates_t *, erx_backend_gate_t *, erx_backend_gate_entry_t *,
	    const erx_fault_t *record, uint64_t label);

/*
 * A take: the oldest record of every gate bound to thread, into *record and *label,
 * its entry unqueued, and true; false with none. A gate bound to thread that still
 * holds a record after the take is returned in *again, whose notice the caller
 * triggers, so the records two coalesced posts left behind are not stranded; else
 * *again is NULL.
 */
bool	erx_backend_gate_take(erx_backend_gates_t *, uint64_t thread, erx_fault_t *record, uint64_t *label,
	    erx_backend_gate_t **again);

/* Unqueues an entry, wherever it is queued; an unqueued one stays as it is. */
void	erx_backend_gate_withdraw(erx_backend_gate_entry_t *);

/*
 * A thread's deletion: every gate bound to it is left unbound with its queue kept.
 * The caller detaches those gates' notices first, which it finds as the gates whose
 * thread is this one.
 */
void	erx_backend_gate_thread_gone(erx_backend_gates_t *, uint64_t thread);

/* Gives every page of the table back, leaving no gate. */
void	erx_backend_gates_clear(erx_backend_gates_t *);

/* What a thread's receive took. */
typedef enum erx_backend_gate_got {
	ERX_BACKEND_GATE_GOT_NOTICE,	/* a gate's notice: a record may wait */
	ERX_BACKEND_GATE_GOT_DELIVERY,	/* anything else bound to the thread, for the caller */
	ERX_BACKEND_GATE_GOT_MESSAGE,	/* a call through a message gate, with its binder's label, for the caller */
	ERX_BACKEND_GATE_GOT_NOTHING,	/* no delivery for the caller: an IPC error, a stray label, a timeout short of the deadline */
	ERX_BACKEND_GATE_GOT_TIMEOUT,	/* the deadline, which the receive never reports early */
} erx_backend_gate_got_t;

/*
 * The waiting thread's side, over its own effects. receive blocks in the thread's
 * one receive until a delivery or the absolute deadline, taking its timeout from the
 * deadline afresh. take asks for the oldest record of the gates bound to the thread:
 * true with it in hand, false for none or a refusal in *status. clock_ns reads the
 * clock the deadline is on.
 */
typedef struct erx_backend_gate_wait_effects {
	erx_backend_gate_got_t	(*receive)(void *context, uint64_t deadline);
	bool			(*take)(void *context, int *status);
	uint64_t		(*clock_ns)(void *context);
} erx_backend_gate_wait_effects_t;

/*
 * Waits for a record or another delivery until the deadline: ERX_OK with *got
 * ERX_BACKEND_GATE_GOT_NOTICE for a record taken, or ERX_BACKEND_GATE_GOT_DELIVERY for
 * a delivery the receive left with the caller; ERX_ETIMEDOUT at the deadline; or a
 * take's refusal. A notice is never returned: a notice whose record has gone costs
 * one take that finds nothing, and the clock read after it ends a wait whose deadline
 * has passed, however many empty notices keep arriving.
 */
int	erx_backend_gate_wait(const erx_backend_gate_wait_effects_t *, void *context, uint64_t deadline,
	    erx_backend_gate_got_t *got) ERX_WARN_UNUSED_RESULT;

/*
 * A task's label page (docs/design-fiasco.md, "A bind to a thread"), which the root's
 * binds write and the task's receives read: entry n's label at index n, and at
 * ERX_BACKEND_GATE_GENERATION_BASE + n the generation of the bind that label is. A
 * generation names one bind to a thread: the root counts each task's from 1 and never
 * gives one twice in the task's life; a group's bind, and an unbind, are generation 0.
 * Every store writes the generation with the label, so a label on the page always comes
 * with its own bind's generation, and Fiasco's word for a thread's bind carries its
 * generation beside the entry: a delivery received for a bind that has since gone, its
 * entry taken again by any bind before the thread read the page, is nothing rather than
 * the newer bind's.
 */
#define ERX_BACKEND_GATE_GENERATION_BASE	ERX_BACKEND_PARK_OBJECTS_MAX
/* The words a label page holds. */
#define ERX_BACKEND_GATE_PAGE_WORDS	(2u * ERX_BACKEND_PARK_OBJECTS_MAX)
/*
 * A word's parts: the entry in its low part, then a bit that is set only in the notice's
 * word, then the generation, so a group's word is its entry alone (park.c's dispatcher
 * receives those) and a thread's is at least one stride.
 */
#define ERX_BACKEND_GATE_WORD_STRIDE	(2u * ERX_BACKEND_PARK_OBJECTS_MAX)
/*
 * Below this a generation's word fits Fiasco's label word below a message gate's mark
 * (docs/design-fiasco.md, "Message gates"), so no bind's word carries the mark.
 */
#define ERX_BACKEND_GATE_GENERATION_END	(ERX_FIASCO_GATE_MARK / ERX_BACKEND_GATE_WORD_STRIDE)
/*
 * A message gate's word for its binder's label, below ERX_FIASCO_GATE_LABEL_END: the label
 * shifted past the two bits in which Fiasco reports the sender's rights, and the mark.
 */
#define ERX_BACKEND_GATE_MESSAGE_WORD(label)	(ERX_FIASCO_GATE_MARK | (uint64_t)(label) << 2)

/*
 * Stores the entry's label under generation, which is 0 for a group's bind and for an
 * unbind's label 0, and a thread bind's own (from 1, below
 * ERX_BACKEND_GATE_GENERATION_END) for its bind and for a move of its label; gives the
 * word Fiasco's label carries for the bind's deliveries.
 */
uint64_t	erx_backend_gate_label_store(_Atomic uint64_t *page, uint32_t entry, uint64_t generation, uint64_t label);
/*
 * What a thread's receive of Fiasco's label word took: a notice; a call through a message
 * gate, with its binder's label in *label, the rights bits masked off; a delivery, with its
 * bind's label in *label, while the entry holds the word's generation; or nothing, for a
 * word of a bind that has gone, of a group's entry, or of no entry.
 */
erx_backend_gate_got_t	erx_backend_gate_delivery(const _Atomic uint64_t *page, uint64_t word, uint64_t *label);

#endif /* ERX_BACKEND_GATE_H */
