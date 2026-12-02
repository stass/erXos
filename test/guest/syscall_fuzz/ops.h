/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_SYSFUZZ_OPS_H
#define ERX_SYSFUZZ_OPS_H

#include <stdint.h>

#include <l4/sys/types.h>

#include "test/guest/syscall_fuzz/gen.h"

/*
 * The operations of each surface, the one table the program makes its calls from and
 * the root judges the run's reach over. Each program that includes it has its own copy.
 */

#define COUNT(array)	(sizeof(array) / sizeof((array)[0]))

/* How a call is made: which IPC form, and whether it names a slot. */
typedef enum {
	FORM_SEND,
	FORM_CALL,
	FORM_WAIT,		/* the open wait */
	FORM_REPLY_WAIT,	/* a reply to the last caller, then the open wait */
	FORM_WAIT_EXT,		/* the open wait that keeps the caller's reply capability in the slot */
	FORM_REPLY_WAIT_EXT,	/* a reply through the slot's reply capability, then the same */
} form_t;

/* No opcode: the tag's label and the first register are what gen.c drew. */
#define DRAWN	(-1)

/* One operation of a surface: its form, its protocol's label and its opcode, or DRAWN for each. */
typedef struct {
	form_t	form;
	long	label;
	long	opcode;
} operation_t;

/*
 * Each surface's operations, in the order of gen.c's operation index. The opcodes are
 * Fiasco's: Irq::Op (irq.cpp:24-28, Trigger 2 and Eoi 4, the unmask), Irq_sender::Op
 * (irq.cpp:65-71, Detach 1, Bind_vcpu 2, Bind 0x10 on the kobject protocol), Semaphore::Op
 * (semaphore.cpp:16-19, Down 0; up is the IRQ protocol's trigger) and Thread::Op
 * (thread.cpp:52-67, 0 to 9 and the architecture's Set_tpidruro_arm 0x10).
 */
static const operation_t ops_any[] = { { FORM_SEND, DRAWN, DRAWN }, { FORM_CALL, DRAWN, DRAWN } };
static const operation_t ops_irq[] = {
	{ FORM_SEND, L4_PROTO_IRQ, 2 },		/* trigger */
	{ FORM_SEND, L4_PROTO_IRQ, 4 },		/* unmask */
	{ FORM_CALL, L4_PROTO_KOBJECT, 0x10 },	/* bind, refused without the special right */
	{ FORM_CALL, L4_PROTO_IRQ_SENDER, 1 },	/* detach, refused the same way */
	{ FORM_CALL, L4_PROTO_IRQ_SENDER, 2 },	/* a vCPU bind */
};
static const operation_t ops_semaphore[] = {
	{ FORM_SEND, L4_PROTO_IRQ, 2 },		/* up */
	{ FORM_CALL, L4_PROTO_SEMAPHORE, 0 },	/* down */
};
static const operation_t ops_gate[] = { { FORM_SEND, DRAWN, DRAWN }, { FORM_CALL, DRAWN, DRAWN } };
static const operation_t ops_empty[] = { { FORM_SEND, DRAWN, DRAWN }, { FORM_CALL, DRAWN, DRAWN } };
static const operation_t ops_wait[] = {
	{ FORM_WAIT, DRAWN, DRAWN }, { FORM_REPLY_WAIT, DRAWN, DRAWN },
	{ FORM_WAIT_EXT, DRAWN, DRAWN }, { FORM_REPLY_WAIT_EXT, DRAWN, DRAWN },
};
static const operation_t ops_self[] = {
	{ FORM_CALL, L4_PROTO_THREAD, 0 },	/* Control */
	{ FORM_CALL, L4_PROTO_THREAD, 1 },	/* Ex_regs */
	{ FORM_CALL, L4_PROTO_THREAD, 2 },	/* Switch */
	{ FORM_CALL, L4_PROTO_THREAD, 3 },	/* Stats */
	{ FORM_CALL, L4_PROTO_THREAD, 4 },	/* Vcpu_resume */
	{ FORM_CALL, L4_PROTO_THREAD, 5 },	/* Register_del_irq */
	{ FORM_CALL, L4_PROTO_THREAD, 6 },	/* Modify_senders */
	{ FORM_CALL, L4_PROTO_THREAD, 7 },	/* Vcpu_control */
	{ FORM_CALL, L4_PROTO_THREAD, 8 },	/* Register_doorbell_irq */
	{ FORM_CALL, L4_PROTO_THREAD, 9 },	/* Pf_tramp_control */
	{ FORM_CALL, L4_PROTO_THREAD, 0x10 },	/* Set_tpidruro_arm */
};

#define OPS(array)	{ .ops = (array), .count = COUNT(array) }

static const struct {
	const operation_t	*ops;
	uint32_t		 count;
} surface_ops[ERX_SYSFUZZ_SURFACES] = {
	[ERX_SYSFUZZ_ANY] = OPS(ops_any),
	[ERX_SYSFUZZ_IRQ] = OPS(ops_irq),
	[ERX_SYSFUZZ_SEMAPHORE] = OPS(ops_semaphore),
	[ERX_SYSFUZZ_GATE] = OPS(ops_gate),
	[ERX_SYSFUZZ_EMPTY] = OPS(ops_empty),
	[ERX_SYSFUZZ_WAIT] = OPS(ops_wait),
	[ERX_SYSFUZZ_SELF] = OPS(ops_self),
};

#endif /* ERX_SYSFUZZ_OPS_H */
