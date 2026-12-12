/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_SYSFUZZ_GEN_H
#define ERX_SYSFUZZ_GEN_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/*
 * The system-call fuzz campaign's generator (docs/design-fiasco.md, "The system-call
 * fuzz campaign"): the pure decision of what a fuzz thread invokes next, and the count
 * of inputs that reached each operation of each surface. It knows no Fiasco number: the
 * guest passes the slots of each surface and how many operations each offers, and
 * turns a drawn call into a tag, message registers and an invocation. A call is a
 * function of the run's seed, the thread and the call's index alone, so every call of a
 * finding regenerates from those three numbers.
 */

/*
 * The surfaces an app reaches, with each one's name in the campaign's report. ANY is
 * the campaign itself, every slot index of the object space; every operation of every
 * other surface is a seed of the corpus, which the verdict requires a run to reach.
 */
#define ERX_SYSFUZZ_SURFACE_LIST(X)					\
	X(ANY, "any")		/* any slot, placed or empty */		\
	X(IRQ, "irq")		/* an IRQ object: trigger, unmask, bind, detach */ \
	X(SEMAPHORE, "semaphore") /* a semaphore: up, down */		\
	X(GATE, "gate")		/* the request gate: send, call */	\
	X(EMPTY, "empty")	/* a slot nothing is placed in */	\
	X(WAIT, "wait")		/* the open wait and the reply forms */	\
	X(SELF, "self")		/* the special selector: the self table */

#define ERX_SYSFUZZ_SURFACE_ENUM(name, text)	ERX_SYSFUZZ_##name,
typedef enum {
	ERX_SYSFUZZ_SURFACE_LIST(ERX_SYSFUZZ_SURFACE_ENUM)
	ERX_SYSFUZZ_SURFACES
} erx_sysfuzz_surface_t;
#undef ERX_SYSFUZZ_SURFACE_ENUM

/* The message registers every call fills, and the most operations a surface offers. */
#define ERX_SYSFUZZ_MRS		64u
#define ERX_SYSFUZZ_OPS_MAX	64u
/* The values of the tag's flags field: its four bits. */
#define ERX_SYSFUZZ_TAG_FLAGS	16u

/* A run of slot indices: first, first + 1, ..., first + count - 1. */
typedef struct {
	uint32_t	first;
	uint32_t	count;
} erx_sysfuzz_range_t;

/* What one surface offers: the slots it is invoked on and its operations. */
typedef struct {
	const erx_sysfuzz_range_t	*ranges;	/* none: the call names no slot */
	size_t				 range_count;
	uint32_t			 ops;		/* 1 to ERX_SYSFUZZ_OPS_MAX */
} erx_sysfuzz_surface_limits_t;

/*
 * The guest's facts: each surface's slots and operations, the most untyped words and
 * typed items the tag holds, how many timeouts the guest's table of bounded ones has
 * (at least one), and how many labels its table of labels a receiver knows has (at
 * least one), such as the root service's call numbers. reserved is the guest's own slots
 * that no call names, whatever surface's ranges cover them: a call there would disturb
 * only the guest itself, and its harm could pass for a kernel finding. A surface whose
 * every slot is reserved names none (slot 0), as one with no ranges does.
 */
typedef struct {
	erx_sysfuzz_surface_limits_t	surface[ERX_SYSFUZZ_SURFACES];
	erx_sysfuzz_range_t		reserved;
	uint32_t			words_max;
	uint32_t			items_max;
	uint32_t			timeouts;
	uint32_t			labels;
} erx_sysfuzz_limits_t;

/*
 * One call. slot is 0 for a surface with no slots. words and items are what the tag
 * says, each within its maximum, so together they may pass the message registers. mr
 * holds a value for every register whatever the tag says, and the guest copies all
 * ERX_SYSFUZZ_MRS of them, or the kernel's fewer, never a count the tag gives. The
 * label is, for an operation that names no protocol of its own, the tag's label: when
 * known, an index of the guest's table of labels, else any value. flags is the tag's
 * flags field, below ERX_SYSFUZZ_TAG_FLAGS.
 */
typedef struct {
	erx_sysfuzz_surface_t	surface;
	uint32_t		slot;
	uint32_t		op;
	uint32_t		words;
	uint32_t		items;
	uint32_t		timeout;
	bool			label_known;
	uint64_t		label;
	uint32_t		flags;
	uint64_t		mr[ERX_SYSFUZZ_MRS];
} erx_sysfuzz_call_t;

/* The inputs that reached each operation of each surface, as the guest judged from each answer. */
typedef struct {
	uint64_t	count[ERX_SYSFUZZ_SURFACES][ERX_SYSFUZZ_OPS_MAX];
} erx_sysfuzz_reach_t;

/*
 * Whether the guest's limits keep every draw within them: each surface offers 1 to
 * ERX_SYSFUZZ_OPS_MAX operations and there is a timeout and a label. The guest checks its limits
 * once, before its first draw; erx_sysfuzz_draw assumes them.
 */
bool	erx_sysfuzz_limits_valid(const erx_sysfuzz_limits_t *limits);

/* The index-th call of thread's stream in the run of run_seed. */
void	erx_sysfuzz_draw(const erx_sysfuzz_limits_t *limits, uint64_t run_seed, uint32_t thread,
	    uint64_t index, erx_sysfuzz_call_t *call);

/* Counts a drawn call that reached its operation. */
void	erx_sysfuzz_reach_add(erx_sysfuzz_reach_t *reach, const erx_sysfuzz_call_t *call);

/*
 * The verdict: true when every operation of every surface but ANY was reached, or false
 * with the first one no input reached in *surface and *op.
 */
bool	erx_sysfuzz_reach_complete(const erx_sysfuzz_reach_t *reach, const erx_sysfuzz_limits_t *limits,
	    erx_sysfuzz_surface_t *surface, uint32_t *op);

/* The surface's name in the campaign's report. */
const char	*erx_sysfuzz_surface_name(erx_sysfuzz_surface_t surface);

#endif /* ERX_SYSFUZZ_GEN_H */
