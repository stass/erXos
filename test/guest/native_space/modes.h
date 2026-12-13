/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_NATIVE_SPACE_MODES_H
#define ERX_NATIVE_SPACE_MODES_H

#include <stdint.h>

/* What the program does: the low byte of the root's argument to it; the next byte is its signal slot. */
#define MODE_WRITER	1	/* finds the root's pattern, writes its own, releases the range: ends with 0 */
#define MODE_READER	2	/* finds the writer's pattern read-only, releases the range: ends with 0 */
#define MODE_REVOKED	3	/* finds the root's pattern, raises its signal, reads until a fault ends it */
#define MODE_CREATOR	4	/* creates spaces below its own, runs one from the slice passed, ends with 0 */
#define MODE_FIRST	5	/* finds FIRST_TAG above its mode, ends with FIRST_STATUS */
#define MODE_GROUP	6	/* in its domain group: its take is its own, which a worker may not make: ends with 0 */
#define MODE_HOLDER	7	/* maps the object whose handle the root passed it, the next bytes, read-only: ends with 0 */
#define MODE_TIME	8	/* finds TIME_FIRST_NS, raises its signal, sees TIME_SECOND_NS: ends with 0 */
#define MODE_BELL	9	/* in its domain group: waits for its bell, then acks it and rings the root's: ends with 0 */
#define MODE_RELEASE	10	/* lists the slice whose handle the root passed, mapped at SLICE_ADDR: ends with 0 */
#define MODE_DATA	11	/* finds DATA_PATTERN in its own writable data and writes WRITER_PATTERN there: ends with 0 */
#define MODE_CODE_READ	12	/* ends with the first word of its own code as its status */
#define MODE_CODE_WRITE	13	/* writes the first word of its own code, which faults at its gate */
#define MODE_MAKER	14	/* in its domain group: makes and installs a program's handles, runs it: ends with 0 */
#define MODE_RINGER	15	/* beside MODE_MAKER's child: may not unbind the child's doorbell, rings it: ends with 0 */
#define MODE_CODE_RUN	16	/* may not make a code object, runs the root's at CODE_ADDR: ends with its result */
#define MODE_CLOCK	17	/* sets the clock, maps the time page writable and copies into it, through the handle the root passed: ends with 0 */
#define MODE_SHRINK	18	/* passes its read-only time page handle on with WRITE added, to a copy and a child: ends with 0 */
#define MODE_RIGHTS	19	/* each call refused for each right its handle lacks, and allowed with it: ends with the refusals it missed */
#define MODE_CARVE	20	/* carves through a budget entry without CARVE and one without SPACES: ends with the checks it missed */
#define MODE_GATE	21	/* makes a message gate, passes it into a child at CALL, serves its calls: ends with GATE_ENDED */
#define MODE_CALLER	22	/* calls through the gate MODE_GATE passed it, raw calls too: ends with 0 */
#define MODE_ALIAS	23	/* sends one of its own pages as a typed item to a window of its own: ends with 0 when Fiasco refuses */
#define MODE_SLICE_READ	24	/* counts its reads of SHARED_ADDR at its signal word while the word stays: a fault ends it */
#define MODE_MASK	UINT64_C(0xff)
#define SLOT_SHIFT	8u
/*
 * The argument register that holds the budget the root passed a task that makes spaces
 * (MODE_CREATOR, MODE_SHRINK, MODE_RIGHTS) with ALLOC and SPACES, or that also carves
 * (MODE_MAKER) with CARVE too: a test task's own budget, ERX_CAP_SELF, carries ALLOC alone, which only
 * the root's exceeds (docs/design-fiasco.md, "Reserved values").
 */
#define BUDGET_ARG	1u
/* MODE_CLOCK's second handle, above the first at SLOT_SHIFT. */
#define CLOCK_OTHER_SHIFT	32u
/* Where MODE_CLOCK reserves a page to map the time page. */
#define CLOCK_MAP_ADDR	UINT64_C(0x4001000000)

/* Where the root maps into each task: the shared object's pages, and the root's signal page. */
#define SHARED_ADDR	UINT64_C(0x4000400000)
#define SHARED_PAGES	2u
#define SIGNAL_ADDR	UINT64_C(0x4000600000)

/* Where the root maps a slice of the image's domain release into a task, and its pages. */
#define SLICE_ADDR	UINT64_C(0x4000800000)
#define CODE_ADDR	UINT64_C(0x4000e00000)
#define CODE_STATUS	79	/* what the root's code object returns: mov x0, #79; ret */
#define SLICE_PAGES	2u
/*
 * The image's domains/sample/ release, which tools/lib/erx/native_space.rb writes: a
 * short file, and one whose path, without the prefix, is RELEASE_LONG_PARTS copies of
 * RELEASE_LONG_PART and then RELEASE_LONG_TAIL, longer than a public UTCB holds.
 */
#define RELEASE_FIRST_PATH	"domains/sample/alpha"
#define RELEASE_ALPHA		"alpha"
#define RELEASE_ALPHA_BYTES	"alpha file\n"
#define RELEASE_LONG_PART	"long-name/"
#define RELEASE_LONG_PARTS	60u
#define RELEASE_LONG_TAIL	"end"
#define RELEASE_LONG_BYTES	"long file\n"

#define ROOT_PATTERN	UINT64_C(0x5ea5ea5ea5ea5ea5)
#define WRITER_PATTERN	UINT64_C(0x0ddba11c0ffee000)
#define DATA_PATTERN	UINT64_C(0xda7ada7ada7ada7a)
/* What the root passes a first thread it starts above MODE_FIRST, and what that thread ends with. */
#define FIRST_TAG	UINT64_C(0x5eed)
#define FIRST_STATUS	55
/* The wall clock the root sets before it makes a MODE_TIME task, and once the task has read it. */
#define TIME_FIRST_NS	UINT64_C(0x1000000000000000)
#define TIME_SECOND_NS	UINT64_C(0x2000000000000000)
/* How far past either setting a read may land: the case's whole wait. */
#define TIME_SLACK_NS	UINT64_C(10000000000)
/* The offset the root holds while a MODE_CLOCK task asks for CLOCK_ASKED_NS, which no setter of the task may store. */
#define CLOCK_HELD_NS	UINT64_C(0x0123456789abcdef)
#define CLOCK_ASKED_NS	UINT64_C(0x0fedcba987654321)
/*
 * MODE_SHRINK's argument: the time page handle the root passed it without WRITE, at
 * SLOT_SHIFT, and the slice of the program's entry, at SHRINK_SLICE_SHIFT. Its child
 * reports under SHRINK_LABEL.
 */
#define SHRINK_SLICE_SHIFT	32u
#define SHRINK_LABEL	UINT64_C(9)
/*
 * MODE_CARVE's argument: a budget handle the root passed it without CARVE, at
 * SLOT_SHIFT, and one of the same budget without SPACES, at CARVE_NO_SPACES_SHIFT. Its
 * status is the checks it missed, one CARVE_MISSED_ bit each: the carve through the
 * first refused (REFUSED), the carve through the second made (MADE), the budget that
 * carve made refused as a space's budget, which needs SPACES (SPACES), and destroyed
 * by its carver (DESTROY).
 */
#define CARVE_NO_SPACES_SHIFT	32u
#define CARVE_MISSED_REFUSED	INT64_C(1)
#define CARVE_MISSED_MADE	INT64_C(2)
#define CARVE_MISSED_SPACES	INT64_C(4)
#define CARVE_MISSED_DESTROY	INT64_C(8)

/* The doorbells case: where MODE_BELL finds its two handles, and the labels their binds give. */
#define BELL_SHIFT	8u
#define BACK_SHIFT	32u
#define HANDLE_MASK	UINT64_C(0xffffff)
#define BELL_LABEL	UINT64_C(0xbe11000000000001)
#define BACK_LABEL	UINT64_C(0xbe11000000000002)

/*
 * MODE_CREATOR's argument: the handle of the slice of the program's entry the root
 * passed it; the program's archive index, which the creator may not map without a
 * slice; and, whole in the top half, the root's handle of another task's first thread,
 * a value of the root's table that names nothing in the creator's. The root checks
 * that each fits its field. Its child reports under CREATOR_LABEL and the grandchild
 * under the next label.
 */
#define CREATOR_SLICE_SHIFT	8u
#define CREATOR_SLICE_MASK	UINT64_C(0xffff)
#define CREATOR_ENTRY_SHIFT	24u
#define CREATOR_ENTRY_MASK	UINT64_C(0xff)
#define CREATOR_THREAD_SHIFT	32u
#define CREATOR_LABEL	UINT64_C(1)
#define CREATOR_WAIT_NS	UINT64_C(10000000000)

/*
 * MODE_MAKER's argument: the handle of the slice of the program's entry the root passed
 * it. Its child reports under MAKER_LABEL, its second program, MODE_RINGER, under
 * RINGER_LABEL, and the budget it carves from the one the root passed it (BUDGET_ARG) holds
 * MAKER_PAGES as guarantee and cap.
 */
#define MAKER_SLICE_SHIFT	8u
#define MAKER_LABEL	UINT64_C(7)
#define RINGER_LABEL	UINT64_C(8)
#define MAKER_PAGES	UINT64_C(64)

/*
 * The program MODE_MAKER starts, as a session starts one: its first thread finds
 * PROGRAM_TAG in its last argument register, which no mode's argument reaches, the
 * values the maker installed in program_arg's object registers, budget to doorbell,
 * and PROGRAM_MARK with its index in each register past them, where a session puts
 * its feature words. Each party maps the program's
 * side of the channel at PROGRAM_SIDE_ADDR and the session's at SESSION_SIDE_ADDR. The
 * program's doorbell rings under CHANNEL_LABEL, and the maker leaves the value of a
 * group the program may not bind into at CHANNEL_OTHER_WORD of the session's side.
 */
#define PROGRAM_TAG_ARG	7u
#define PROGRAM_TAG	UINT64_C(0x9e0a9e0a9e0a9e0a)
#define PROGRAM_MARK	UINT64_C(0x3a3a3a3a00000000)
#define PROGRAM_STATUS	57
#define PROGRAM_SIDE_ADDR	UINT64_C(0x4000a00000)
#define SESSION_SIDE_ADDR	UINT64_C(0x4000c00000)
#define CHANNEL_LABEL	UINT64_C(0xc4a1000000000001)
#define CHANNEL_OTHER_WORD	1u

/*
 * MODE_RIGHTS's handles, one word each at SHARED_ADDR, in order: the slice of the program's
 * entry held READ alone and MAP alone; a sealed code object held without CHILD, without
 * READ, and with both; an unsealed paged object held without SUPPLY and another held with
 * SUPPLY alone; a contiguous run held without PHYS and with it. The task's status is the
 * checks it missed, one RIGHTS_MISSED_ bit each: refused without the right (SLICE_READ,
 * PARENT_NO_CHILD, PARENT_NO_READ, OPEN, RUN_NO_PHYS) or allowed with it (the rest), and
 * CALLER_ROOT, a root-only call that answered the task anything but ERX_ENOTSUP.
 */
enum { RIGHTS_SLICE_READ, RIGHTS_SLICE_MAP, RIGHTS_PARENT_NO_CHILD, RIGHTS_PARENT_NO_READ, RIGHTS_PARENT,
    RIGHTS_OPEN, RIGHTS_OPEN_SUPPLY, RIGHTS_RUN_NO_PHYS, RIGHTS_RUN, RIGHTS_HANDLES };
#define RIGHTS_MISSED_SLICE_READ	(INT64_C(1) << RIGHTS_SLICE_READ)
#define RIGHTS_MISSED_SLICE_MAP	(INT64_C(1) << RIGHTS_SLICE_MAP)
#define RIGHTS_MISSED_PARENT_NO_CHILD	(INT64_C(1) << RIGHTS_PARENT_NO_CHILD)
#define RIGHTS_MISSED_PARENT_NO_READ	(INT64_C(1) << RIGHTS_PARENT_NO_READ)
#define RIGHTS_MISSED_PARENT	(INT64_C(1) << RIGHTS_PARENT)
#define RIGHTS_MISSED_OPEN	(INT64_C(1) << RIGHTS_OPEN)
#define RIGHTS_MISSED_OPEN_SUPPLY	(INT64_C(1) << RIGHTS_OPEN_SUPPLY)
#define RIGHTS_MISSED_RUN_NO_PHYS	(INT64_C(1) << RIGHTS_RUN_NO_PHYS)
#define RIGHTS_MISSED_RUN	(INT64_C(1) << RIGHTS_RUN)
#define RIGHTS_MISSED_SETUP	(INT64_C(1) << RIGHTS_HANDLES)
#define RIGHTS_MISSED_CALLER_ROOT	(INT64_C(1) << (RIGHTS_HANDLES + 1))
#define RIGHTS_LABEL	UINT64_C(10)

/*
 * The raw calls at a message gate (MODE_GATE, docs/design-file-requests.md, "Tests", the row "Raw calls at
 * the gate"): its argument is the slice handle at MAKER_SLICE_SHIFT; its child, MODE_CALLER,
 * reports under GATE_CHILD_LABEL and calls under GATE_LABEL, two words GATE_WORD with an
 * index, which the server answers with their sum, and any other count with no word. The
 * server's status is GATE_ENDED with the low bits Fiasco's IPC error for the child's call
 * that carried an item, which the child sends in its last call. GATE_WINDOW_ENTRY is the
 * entry whose slot the server opens a receive window at before every wait, and finds empty
 * after every call, since the wait closes the window first. The child's argument holds its
 * entry of the gate at SLOT_SHIFT and, at GATE_DEAD_SHIFT, its entry of a second message
 * gate, whose thread ended before the child started.
 */
#define GATE_DEAD_SHIFT	32u
#define GATE_LABEL	UINT64_C(0x0123456789abcde)
#define GATE_CHILD_LABEL	UINT64_C(9)
#define GATE_WORD	UINT64_C(0x6a7e000000000000)
#define GATE_ENDED	INT64_C(0x10000)
#define GATE_WINDOW_ENTRY	200u

/*
 * The typed item a task sends itself (MODE_ALIAS, docs/design-fiasco.md, "Typed items come
 * only from sigma0"): the task commits a private page at ALIAS_ADDR, makes a message gate,
 * binds it to its first thread and passes it into a child so that its own copy of the entry
 * holds the gate, and a second thread of the task grants the page through that gate to a
 * window the first thread opens at ALIAS_TARGET_ADDR. The status is 0 when Fiasco refuses the
 * item with the send phase's overflow and ends the wait with the receive phase's, so the window
 * takes nothing, ALIAS_MOVED when the page
 * reached the window and stayed there once the root took it back at ALIAS_ADDR, and
 * ALIAS_SCRUBBED when it stayed mapped there but the root cleared it on taking it back, and
 * ALIAS_REUSED when the same page, given out again at ALIAS_REUSE_ADDR, shows there too.
 */
#define ALIAS_ADDR	UINT64_C(0x4001200000)
#define ALIAS_TARGET_ADDR	UINT64_C(0x4001400000)
#define ALIAS_REUSE_ADDR	UINT64_C(0x4001600000)
#define ALIAS_PATTERN	UINT64_C(0xa11a5a11a5a11a5a)
#define ALIAS_REUSE_PATTERN	UINT64_C(0x5e05e05e05e05e05)
#define ALIAS_WAIT_US	UINT64_C(2000000)
#define ALIAS_MOVED	INT64_C(186)
#define ALIAS_REUSED	INT64_C(187)
#define ALIAS_SCRUBBED	INT64_C(188)

#endif /* ERX_NATIVE_SPACE_MODES_H */
