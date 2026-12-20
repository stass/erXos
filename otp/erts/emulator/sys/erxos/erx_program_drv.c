/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The erx_program port driver's effects (docs/design-runtime.md, "Programs as ports"): a
 * port runs one program of the session's release. Every decision is erx_program_core.c's;
 * this file applies each action the core returns with the kernel call it names and feeds
 * the outcome back, so the order of the start, its undo and the end are the core's alone.
 *
 * The driver's start callback runs the whole start: the core's steps, or their undos once one
 * fails. A port whose start failed stays open with nothing made, so that erx_program:start/1
 * reads the failure with port_control and closes it. The start stops before the first
 * thread runs: erx_program:start/1 reads the data area's value from the start's answer,
 * hands the startup message it builds with it to SEND, which writes it into the
 * channel's inbound lane as room returns, and then starts the thread with RUN;
 * the end admits each (docs/design-runtime.md, "Programs as ports"). The end runs in the input task: the
 * gate worker keeps each exit and fault record of the program's spaces in the port's slot
 * and triggers the port's IRQ object, whose delivery schedules this port's input task,
 * which takes the records and feeds them to the core. Each of the program's two spaces
 * carries a label of its own, so the label a record was kept for says which space it is
 * from. Reading the start's answer and closing the port feed the core too. All of these run
 * under the port's lock, so a port's start, input tasks, control calls and stop follow one
 * another, and the input task first runs after the start returned.
 *
 * The start also makes the program's channel and data area from the session's own budget,
 * maps the channel into the session, and installs the program's copies into its image's
 * table (docs/design-programs.md, "The channel"); the session keeps every DESTROY.
 *
 * A program's pipe ends reach it as hand-offs of the pipe NIF (docs/design-pipes.md,
 * "Hand-offs"), named by number alone: at a start, each number the open command carries,
 * which the start takes after the lease, installs after the program's own copies and binds
 * after the program's doorbell; while the program runs, the one INSTALL names. The driver
 * passes each copy with the rights the NIF gives it, within the most a pipe's copy carries
 * (erx_program_hand_rights), binds the end's doorbell to the program's group with the
 * hand-off's label, lets the hand-off go whatever the installs answered, and answers the
 * values the copies took, in the hand-off's order. A start whose take fails partway lets go
 * what it took and fails whole.
 *
 * A take answers a hand-off only for the program the open command names and only to the
 * port's owner, at a start and at an INSTALL alike. The owner is the process that opened the
 * port, always: the driver sets ERL_DRV_FLAG_ERX_NO_CONNECT, so ERTS refuses port_connect/2
 * on it (docs/design-runtime.md, "Programs as ports").
 *
 * A take also takes the port's hold on the program's holder entry, and the port keeps
 * whether one of its takes did (held). Only then does the release let the hold go, after
 * the anchor's destroy ended every image of the program and just before the lease's
 * return, so the pipe server reads the program's gone only once nothing of it runs, and a
 * port that took nothing, such as a failed start under a running program's pid, leaves
 * that program's hold alone.
 *
 * The input task also reads the program's frames from the channel's outbound lane: each whole
 * record passes the funnel's channel mode, then ERTS's safe decode, then the program's credit
 * (erx_program_credit_take), and goes to the owner as {erx_channel, Port, Frame}; a record that
 * fails any of them ends the program with SIGSYS (REFUSED). It takes at most INPUT_ALLOWANCE
 * frames a run and rings its own doorbell for the rest, so a program that writes fast holds a
 * scheduler no longer than a lane port does; a run that holds a fault or exit record of the
 * program first takes every frame written before the record, so none is lost to the
 * channel's unmap at the program's end. It reads nothing once the program is ending.
 * A record is copied whole before it is checked, up to ERX_PROG_FRAME_MAX bytes, and nothing
 * else is kept of it, so a program that writes without end costs the session one frame's
 * buffer and the handler one message per credit.
 *
 * This file is ERTS's one caller of erx_space_create, erx_image_map, erx_thread_create and
 * erx_cap_pass, of erx_space_stop on another space, and of ERTS's decoder of a term's
 * external form, which it calls only in safe mode (tools/lib/erx/chokepoint_rules/program.rb),
 * and of the pipe NIF's take and holder release (tools/lib/erx/chokepoint_rules/pipe.rb).
 */

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "sys.h"
#include "erl_vm.h"
#include "global.h"
#include "erl_port.h"
#include "erl_driver.h"
#include "external.h"
#include "liberx/backend/api.h"
#include "erx/file_core.h"
#include "erx/funnel.h"
#include "erx/lane.h"
#include "erx/release_fs.h"
#include "erx_area.h"
#include "erx_event.h"
#include "erx_file_thread.h"
#include "erx_gate.h"
#include "erx_pipe.h"
#include "erx_program_core.h"

/*
 * The owner's port_control commands, abi/erx_abi.txt's program_control, which erx/abi.h
 * gives as ERX_PROGRAM_CONTROL_STARTED and so on (program_control() reads them; nothing is
 * defined here). Each answers "ok" or the refusing status's
 * e-prefixed name: STARTED how the start ended, "ok" followed by the data area's value in
 * the program's table, 8 bytes big-endian, then for each hand-off the open command names, in
 * its order, the count of its copies, 4 bytes, and the value each copy took, 8 bytes each;
 * SEND the frame it carries, which the driver writes into the inbound lane as room returns,
 * or "busy" while an earlier frame is still being written (send_parse has its payload); RUN,
 * with no payload, the first thread's start; STOP, with a status of 8 bytes big-endian, the
 * anchor's stop with that status; INSTALL, with a hand-off's number of 8 bytes and the count
 * of copies its descriptor names, 8 bytes, its install into the running program, "ok"
 * followed by the value each copy took, 8 bytes each. Every word is big-endian. A carried
 * record's reply goes to the file core by erx_file:reply/2, through no port.
 */
/* What end_feed hands back for a SEND the end found busy: no status is positive. */
#define SEND_BUSY		1
/* The frames one run of the input task takes before it rings for the next run. */
#define INPUT_ALLOWANCE		16
/*
 * The due notices a program's credit holds (docs/design-programs.md, "Credit"): {closed} ones
 * by two for each descriptor a program holds, since a socketpair gives two pipe ends, so
 * every startup message the grammar accepts fits; and {drained} ones by ERX_PIPES_QUOTA, the
 * most any session's pipes quota may be, which bounds the gone writers of the read ends the
 * program holds.
 */
#define CLOSED_MAX		(2u * ERX_PROG_FDS_MAX)
/*
 * The program's anchor holds at most ERX_PROGRAM_CAP_LIMIT capabilities, and the install,
 * ERX_PROGRAM_INSTALLS of them, must fit there. The image's table takes the install, every
 * copy of the hand-offs the start takes and of those INSTALL passes while the program runs,
 * and the program's own, so it is made with the largest table the backend takes,
 * erx_space_cap_limit_max(), which the backend grows only as it fills; liberx's interface
 * promises that is never below ERX_PROGRAM_CAP_LIMIT, so the install fits the image too
 * (liberx/backend/api.h; abi/erx_abi.txt, program_cap_limit).
 */
_Static_assert(ERX_PROGRAM_INSTALLS <= ERX_PROGRAM_CAP_LIMIT, "the install fits the anchor's table");
/*
 * The session's pool for programs, which a spec's cap must not exceed. The Fiasco backend keeps
 * budgets as records and reports no budget's cap, so the session has no pool to read yet;
 * until it does, the carve of the program's budget is the only bound (docs/track).
 */
#define PROGRAM_POOL		UINT64_MAX

/*
 * The labels programs' spaces carry, two per program and never reused, so that no record
 * of an ended program's space reaches a later port (erx_gate.h). 0 is never one; at two
 * labels a start, the count cannot wrap within any machine's life.
 */
static _Atomic uint64_t labels_given;

/*
 * The session's program ports open, each counted from its start to its stop, the whole time
 * it may hold entries of the session's handle table; a start past ERX_PROGRAMS_QUOTA is
 * refused with ERX_ELIMIT before any step (erx_program_spec_check).
 */
static _Atomic uint32_t ports_open;

/*
 * The channel's two sides, each one memory object in a lane side's layout
 * (erx_lane_side_bytes), named by their writer: the session's side holds the inbound ring
 * and the outbound reader page, the program's side the outbound ring and the inbound reader
 * page. channel_sides gives each the program_arg index its value takes in the program,
 * named from the program's view, and the session maps each as the core says
 * (erx_program_session_prot), so the core's rights decide both parties' access to each side.
 */
enum { SESSION_SIDE, PROGRAM_SIDE, CHANNEL_SIDES };
static const uint32_t channel_sides[CHANNEL_SIDES] = {
	[SESSION_SIDE] = ERX_PROGRAM_ARG_PEER_SIDE,
	[PROGRAM_SIDE] = ERX_PROGRAM_ARG_OWN_SIDE,
};

typedef struct {
	ErlDrvPort		port;
	erx_program_spec_t	spec;
	uint8_t			image_path[ERX_PACK_PATH_MAX];
	int			start_error;	/* the start's run's answer */
	erx_program_end_t	end;		/* meaningful once the start answered ERX_OK */
	uint64_t		anchor_label;	/* what the anchor's records are kept under */
	uint64_t		image_label;	/* and the image's */
	/*
	 * What the start made, each ERX_CAP_NULL, or address 0, until its step made it. entries
	 * is every entry of the session's handle table the program holds, as many as the ABI's
	 * program_session_handles, which sizes the table (abi/erx_abi.txt, programs_quota).
	 */
	struct {
		uint64_t	side[CHANNEL_SIDES];	/* the channel's sides, by SESSION_SIDE and PROGRAM_SIDE */
		uint64_t	bell;		/* the program's doorbell */
		uint64_t	data;		/* the program's data area */
		uint64_t	file_gate;	/* the image's file gate */
		uint64_t	budget;
		uint64_t	group;
		uint64_t	irq;		/* the session's doorbell, the port's own IRQ object */
		uint64_t	anchor;
		uint64_t	image;
		uint64_t	thread;
	}			entries;
	uint64_t		side_addr[CHANNEL_SIDES]; /* the session's mappings of the sides */
	uint64_t		data_addr;	/* and of the data area */
	uint32_t		sink;		/* the event table's label for the port */
	uint64_t		file_label;	/* the image's label in the file core, from its start to its end */
	/* What the image starts with, its table made with malloc and the file thread's from the start on. */
	erx_file_start_t	file_start;
	erx_area_lease_t	*lease;		/* the window's buffer, from its take to its return */
	uint64_t		pc;		/* the image's entry, from erx_image_map */
	/* What the install made of each copy: its value in the image's table, by install index. */
	uint64_t		installed[ERX_PROGRAM_INSTALLS];
	/*
	 * The pipe hand-offs the open command names, in its order: each one's number, the
	 * hand-off taken, from its take until hands_let_go, and the count of its copies.
	 * hand_values holds the value each of their copies took in the image's table,
	 * hand_copies of them in the hand-offs' order, which STARTED answers. Only a HANDS_TAKE
	 * that took every hand-off sets the counts, with hand_values made for their sum, so
	 * every count is 0 unless hand_values holds hand_copies values. held is whether a take of
	 * this port took the port's hold on the program's holder entry, which HOLD_RELEASE then
	 * lets go.
	 */
	uint32_t		hand_count;
	struct {
		uint64_t	number;
		erx_pipe_hand_t	*taken;
		uint32_t	copies;
	}			hand[ERX_PROG_FDS_MAX];
	uint64_t		*hand_values;
	size_t			hand_copies;
	bool			held;
	/*
	 * The core opens the open command names, in its order: each one the open number of the
	 * image with label from, which the start shares as a new open of this image right after
	 * the image starts, and, once shared, the new open's number and its access, ERX_FILE_ACCESS_MODE_READ,
	 * ERX_FILE_ACCESS_MODE_WRITE or both, which STARTED answers.
	 */
	uint32_t		share_count;
	/* The file core's errno for the share it refused, which STARTED answers; 0 for none. */
	int			share_refusal;
	struct {
		uint64_t	from;
		uint64_t	number;
		uint64_t	open;
		unsigned int	access;
	}			share[ERX_PROG_FDS_MAX];
	/*
	 * The inbound lane's writer, ready once the channel is mapped, and the one frame it
	 * writes, NULL but between a WRITE and the frame's WRITTEN or BROKEN; offered is
	 * SEND's copy while the end decides on it.
	 */
	erx_lane_writer_t	writer;
	uint8_t			*frame;
	size_t			frame_len;
	uint8_t			*offered;
	size_t			 offered_len;
	/*
	 * The outbound lane's reader, ready while mapped is, and the record it copies: in, of
	 * in_len bytes with in_have taken, NULL between records.
	 */
	erx_lane_reader_t	reader;
	bool			mapped;
	uint8_t			*in;
	size_t			in_len;
	size_t			in_have;
	/* The program's credit, over due[CLOSED_MAX + ERX_PIPES_QUOTA]. */
	erx_program_credit_t	credit;
	erx_program_notice_t	*due;
} program_t;
_Static_assert(sizeof(((program_t *)0)->entries) == ERX_PROGRAM_SESSION_HANDLES * sizeof(uint64_t),
    "a program holds the ABI's program_session_handles of the session's entries, which size its table");

/*
 * The funnel's scratch for channel records, made once for the session at the first record and
 * shared by every program's port under scratch_lock (docs/design-domains.md, "Channel mode").
 */
static ErlDrvMutex	*scratch_lock;
static void		*scratch;
static size_t		 scratch_len;

extern ErlDrvEntry erx_program_driver_entry;

/*
 * The port's owner: the process that opened it, since ERTS refuses port_connect/2 on a port
 * of a driver that sets ERL_DRV_FLAG_ERX_NO_CONNECT. Every take and every message is for it.
 */
static ErlDrvTermData
owner(const program_t *program)
{
	return (driver_connected(program->port));
}

/* One decimal word and the space after it, into *value: false on anything else or above UINT64_MAX. */
static bool
open_word(const char **at, uint64_t *value)
{
	const char *p = *at;
	uint64_t v = 0;

	if (*p < '0' || *p > '9')
		return (false);
	for (; *p >= '0' && *p <= '9'; p++) {
		if (v > (UINT64_MAX - (uint64_t)(*p - '0')) / 10)
			return (false);
		v = v * 10 + (uint64_t)(*p - '0');
	}
	if (*p != ' ')
		return (false);
	*at = p + 1;
	*value = v;
	return (true);
}

/*
 * "erx_program Pid Guarantee Cap Slots Lease Pages Hands Number... Shares (From Open)... Start
 * Image", as erx_program:start/1 writes it: decimal words, Lease and Pages 0 for a program given
 * no window's buffer, Hands of them the numbers of the pipe hand-offs the program inherits, at
 * most ERX_PROG_FDS_MAX, one for each descriptor, Shares of them the core opens it inherits,
 * each the label of the image that holds it and its number there, at most ERX_PROG_FDS_MAX, then what its image's file calls start with
 * (erx_file_start_read: its user, group, working directory and table, laid out in memory of
 * its own), then the image's path, the rest of the command. Only the form is checked here;
 * the core checks the spec's values whole.
 */
static bool
program_open_parse(const char *command, program_t *program)
{
	static const char name[] = "erx_program ";
	const char *at = command;
	uint64_t pid, hands, shares;
	size_t len, room;
	void *mem;

	if (strncmp(at, name, sizeof(name) - 1) != 0)
		return (false);
	at += sizeof(name) - 1;
	if (!open_word(&at, &pid) || !open_word(&at, &program->spec.guarantee) ||
	    !open_word(&at, &program->spec.cap) || !open_word(&at, &program->spec.slots) ||
	    !open_word(&at, &program->spec.lease) || !open_word(&at, &program->spec.lease_pages) ||
	    !open_word(&at, &hands) || pid > (uint64_t)INT64_MAX || hands > ERX_PROG_FDS_MAX)
		return (false);
	program->hand_count = (uint32_t)hands;
	for (uint32_t at_hand = 0; at_hand < program->hand_count; at_hand++) {
		if (!open_word(&at, &program->hand[at_hand].number))
			return (false);
	}
	if (!open_word(&at, &shares) || shares > ERX_PROG_FDS_MAX)
		return (false);
	program->share_count = (uint32_t)shares;
	for (uint32_t at_share = 0; at_share < program->share_count; at_share++) {
		if (!open_word(&at, &program->share[at_share].from) ||
		    !open_word(&at, &program->share[at_share].number))
			return (false);
	}
	len = strlen(at);
	room = erx_file_ns_room(len);
	if ((mem = malloc(room)) == NULL)
		return (false);
	if (!erx_file_start_read(&at, at + len, mem, room, &program->file_start)) {
		free(mem);
		return (false);
	}
	len = strlen(at);
	if (len > sizeof(program->image_path)) {
		free(mem);
		program->file_start.ns = NULL;
		return (false);
	}
	memcpy(program->image_path, at, len);
	program->spec.image = program->image_path;
	program->spec.image_len = len;
	program->spec.pid = (int64_t)pid;
	return (true);
}

/*
 * The index of the session release's program entry named exactly by the spec's image, the
 * entry erx_image_map takes from the release's slice, found in the runtime's table of names
 * with no request: ERX_OK, or ERX_EINVAL when no program of the release has that name. The
 * table numbers the files as erx_release_entry and the slice do.
 */
static int
release_index(const program_t *program, uint64_t *index)
{
	uint32_t found;

	if (!erx_release_fs_program(erx_runtime_release(), program->spec.image,
	    program->spec.image_len, &found))
		return (ERX_EINVAL);
	*index = found;
	return (ERX_OK);
}

/*
 * The first thread's starting registers, as erx_thread_create reads them: the image's entry;
 * in each program_arg register of an object the value the install made of that index's
 * copy, and in hwcap and hwcap2 the CPU feature words of this domain's own boot information
 * page (abi/erx_abi.txt), so a program claims exactly the features its session does; every
 * other register 0.
 */
static void
first_registers(const program_t *program)
{
	const erx_boot_info_t *const boot = erx_runtime_boot();
	erx_thread_start_t start;
	uint64_t words[sizeof(start) / sizeof(uint64_t)];

	memset(&start, 0, sizeof(start));
	start.regs.pc = program->pc;
	for (uint32_t arg = 0; arg < ERX_PROGRAM_INSTALL_DATA; arg++)
		start.regs.gpr[arg] = program->installed[arg];
	start.regs.gpr[ERX_PROGRAM_ARG_HWCAP] = boot->hwcap;
	start.regs.gpr[ERX_PROGRAM_ARG_HWCAP2] = boot->hwcap2;
	memcpy(words, &start, sizeof(words));
	for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
		(void)erx_utcb_mr_store(erx_utcb_self(), word, words[word]);
}

/* Destroys an object the start made, if it did, and closes the session's capability to it. */
static int
destroy(uint64_t *object)
{
	int status;

	if (*object == ERX_CAP_NULL)
		return (ERX_OK);
	status = erx_object_destroy(*object);
	(void)erx_cap_close((erx_cap_t){ .raw = *object });
	*object = ERX_CAP_NULL;
	return (status);
}

/* Destroys the channel's memory objects the start made. */
static void
channel_destroy(program_t *program)
{
	for (uint32_t side = 0; side < CHANNEL_SIDES; side++)
		(void)destroy(&program->entries.side[side]);
}

/* Releases the session's mappings of the channel the start made. */
static void
channel_unmap(program_t *program)
{
	const uint64_t bytes = erx_lane_side_bytes(ERX_PROGRAM_LANE);

	program->mapped = false;
	for (uint32_t side = 0; side < CHANNEL_SIDES; side++) {
		if (program->side_addr[side] != 0)
			(void)erx_vm_release(ERX_CAP_SELF, program->side_addr[side], bytes);
		program->side_addr[side] = 0;
	}
}

/*
 * The channel's two sides, from the session's budget, each one lane side's bytes. A step
 * makes all or nothing, so a failure destroys those already made.
 */
static int
channel_create(program_t *program, uint64_t budget)
{
	for (uint32_t side = 0; side < CHANNEL_SIDES; side++) {
		const int status = erx_mem_create(budget, erx_lane_side_bytes(ERX_PROGRAM_LANE), 0,
		    &program->entries.side[side]);

		if (status != ERX_OK) {
			channel_destroy(program);
			return (status);
		}
	}
	return (ERX_OK);
}

/*
 * The session's mappings of the channel, as erx_program_session_prot says, all or none,
 * and the lanes' writer and reader over them: the session's side holds the inbound ring and
 * the outbound reader page, the program's side the outbound ring and the inbound reader
 * page, and the size is the ABI's.
 */
static int
channel_map(program_t *program)
{
	const uint64_t bytes = erx_lane_side_bytes(ERX_PROGRAM_LANE);

	for (uint32_t side = 0; side < CHANNEL_SIDES; side++) {
		uint64_t addr = 0;
		int status = erx_vm_reserve(ERX_CAP_SELF, 0, bytes, 0, &addr);

		if (status == ERX_OK) {
			status = erx_vm_map(ERX_CAP_SELF, addr, bytes, program->entries.side[side], 0,
			    erx_program_session_prot(channel_sides[side]));
			if (status != ERX_OK)
				(void)erx_vm_release(ERX_CAP_SELF, addr, bytes);
		}
		if (status != ERX_OK) {
			channel_unmap(program);
			return (status);
		}
		program->side_addr[side] = addr;
	}
	if (!erx_lane_writer_init(&program->writer, (void *)(uintptr_t)program->side_addr[SESSION_SIDE],
	    (const void *)(uintptr_t)program->side_addr[PROGRAM_SIDE], ERX_PROGRAM_LANE) ||
	    !erx_lane_reader_init(&program->reader, (const void *)(uintptr_t)program->side_addr[PROGRAM_SIDE],
	    (void *)(uintptr_t)program->side_addr[SESSION_SIDE], ERX_PROGRAM_LANE)) {
		channel_unmap(program);
		return (ERX_EINVAL);
	}
	program->mapped = true;
	return (ERX_OK);
}

/* The data area's bytes: its cells, then the spec's slots, 1 to ERX_PROG_DATA_SLOTS_MAX (erx/file_core.h). */
static uint64_t
data_bytes(const program_t *program)
{
	return (erx_file_area_bytes(program->spec.slots));
}

/* The session's mapping of the data area, as erx_program_session_prot says, or none. */
static int
data_map(program_t *program)
{
	uint64_t addr = 0;
	int status = erx_vm_reserve(ERX_CAP_SELF, 0, data_bytes(program), 0, &addr);

	if (status != ERX_OK)
		return (status);
	status = erx_vm_map(ERX_CAP_SELF, addr, data_bytes(program), program->entries.data, 0,
	    erx_program_session_prot(ERX_PROGRAM_INSTALL_DATA));
	if (status != ERX_OK) {
		(void)erx_vm_release(ERX_CAP_SELF, addr, data_bytes(program));
		return (status);
	}
	program->data_addr = addr;
	return (ERX_OK);
}

/* Releases the session's mapping of the data area; a copy then finds none (data_slot). */
static void
data_unmap(program_t *program)
{
	if (program->data_addr != 0)
		(void)erx_vm_release(ERX_CAP_SELF, program->data_addr, data_bytes(program));
	program->data_addr = 0;
}

/* Drops the frame being written, if any. */
static void
frame_drop(program_t *program)
{
	if (program->frame != NULL)
		driver_free(program->frame);
	program->frame = NULL;
	program->frame_len = 0;
}

/* Drops the record being read, if any. */
static void
record_drop(program_t *program)
{
	if (program->in != NULL)
		driver_free(program->in);
	program->in = NULL;
	program->in_len = program->in_have = 0;
}

/* Item item of the next erx_cap_pass: a copy of cap, never a move, carrying rights. */
static void
pass_item(uint32_t item, uint64_t cap, uint32_t rights)
{
	erx_utcb_t *const utcb = erx_utcb_self();
	uint64_t desc = 0;

	(void)erx_msg_item_desc_rights_set(&desc, rights);
	(void)erx_msg_item_desc_move_set(&desc, false);
	(void)erx_utcb_mr_store(utcb, 2 * item, desc);
	(void)erx_utcb_mr_store(utcb, 2 * item + 1, cap);
}

/* Passes the count items pass_item stored into image's table, and reads each one's value there. */
static int
pass_items(uint64_t image, uint32_t count, uint64_t values[])
{
	erx_utcb_t *const utcb = erx_utcb_self();
	const int status = erx_cap_pass(ERX_CAP_SELF, image, count);

	if (status != ERX_OK)
		return (status);
	for (uint32_t item = 0; item < count; item++)
		(void)erx_utcb_mr_load(utcb, 2 * item + 1, &values[item]);
	return (ERX_OK);
}

/*
 * Passes the program's copies into the image's table, each with the rights the core gives
 * its index, in the passes the core sizes, and keeps the value each copy took there. A
 * pass refused partway leaves copies in the image's table, which go with the image.
 */
static int
install(program_t *program)
{
	uint64_t handles[ERX_PROGRAM_INSTALLS] = {
		[ERX_PROGRAM_ARG_BUDGET] = program->entries.budget,
		[ERX_PROGRAM_ARG_GROUP] = program->entries.group,
		[ERX_PROGRAM_ARG_DOORBELL] = program->entries.irq,
		[ERX_PROGRAM_INSTALL_DATA] = program->entries.data,
		[ERX_PROGRAM_INSTALL_FILE_GATE] = program->entries.file_gate,
	};
	uint32_t count;

	for (uint32_t side = 0; side < CHANNEL_SIDES; side++)
		handles[channel_sides[side]] = program->entries.side[side];
	for (uint32_t first = 0; (count = erx_program_pass_batch(first, ERX_PROGRAM_INSTALLS)) > 0;
	    first += count) {
		int status;

		for (uint32_t item = 0; item < count; item++)
			pass_item(item, handles[first + item], erx_program_install_rights(first + item));
		status = pass_items(program->entries.image, count, &program->installed[first]);
		if (status != ERX_OK)
			return (status);
	}
	return (ERX_OK);
}

/*
 * Passes a hand-off's copies into the image's table in its order, each with the rights the
 * NIF gives it within what a pipe's copy may carry, and writes the value each took into
 * values[0, count). A pass refused partway leaves the earlier copies in the image's table,
 * so its caller ends the image: a start fails whole, and an install stops the program
 * (pass_or_stop).
 */
static int
hand_pass(uint64_t image, const erx_pipe_hand_t *hand, uint64_t values[])
{
	const uint32_t copies = erx_pipe_hand_count(hand);
	uint32_t count;

	for (uint32_t first = 0; (count = erx_program_pass_batch(first, copies)) > 0; first += count) {
		int status;

		for (uint32_t item = 0; item < count; item++) {
			uint64_t cap;
			uint32_t rights;

			erx_pipe_hand_copy(hand, first + item, &cap, &rights);
			pass_item(item, cap, erx_program_hand_rights(rights));
		}
		status = pass_items(image, count, &values[first]);
		if (status != ERX_OK)
			return (status);
	}
	return (ERX_OK);
}

/* Binds the doorbell of the end a hand-off gives, if it gives one, to group with its label. */
static int
hand_bind(const erx_pipe_hand_t *hand, uint64_t group)
{
	uint64_t bell, label;

	if (!erx_pipe_hand_bell(hand, &bell, &label))
		return (ERX_OK);
	return (erx_irq_bind(bell, group, label));
}

/* Lets go every hand-off the port still holds; each is the driver's to let go once. */
static void
hands_let_go(program_t *program)
{
	for (uint32_t at = 0; at < program->hand_count; at++) {
		if (program->hand[at].taken != NULL)
			erx_pipe_hand_release(program->hand[at].taken);
		program->hand[at].taken = NULL;
	}
}

/*
 * HOLD_RELEASE, an undo just before the lease's return: lets go what the port still holds
 * of the program's hand-offs, then, if one of its takes took it, the port's hold on the
 * program's holder entry, after which no take for the program succeeds. A port that took
 * nothing lets nothing go, so it never ends the hold of a program another port runs.
 */
static void
hold_release(program_t *program)
{
	hands_let_go(program);
	if (program->held)
		erx_pipe_holder_release((uint64_t)program->spec.pid);
	program->held = false;
}

/*
 * Takes hand-off number for the program the open command names, as caller. A take that
 * answers a hand-off also holds the port's hold on the program's holder entry, so this, the
 * driver's one take, records that the port has it (held) for HOLD_RELEASE to let go.
 */
static erx_pipe_hand_t *
hand_take(program_t *program, uint64_t number, ERL_NIF_TERM caller)
{
	erx_pipe_hand_t *const hand = erx_pipe_hand_take(number, (uint64_t)program->spec.pid, caller);

	if (hand != NULL)
		program->held = true;
	return (hand);
}

/*
 * HANDS_TAKE: takes each hand-off the open command names for the program its pid names, as
 * the port's owner, and makes room for the value of each of their copies. ERX_EINVAL for a
 * hand-off the NIF refuses, the same number twice among them, or one it answers with more
 * copies than any hand-off holds; ERX_ENOMEM. A step that fails makes nothing, so this one lets go what it took, and the
 * port's hold, itself, and records no copies.
 */
static int
hands_take(program_t *program)
{
	size_t copies = 0;
	int status = ERX_OK;

	for (uint32_t at = 0; status == ERX_OK && at < program->hand_count; at++) {
		erx_pipe_hand_t *const hand = hand_take(program, program->hand[at].number,
		    (ERL_NIF_TERM)owner(program));

		if (hand == NULL) {
			status = ERX_EINVAL;
			break;
		}
		program->hand[at].taken = hand;
		if (erx_pipe_hand_count(hand) > ERX_PIPE_HAND_COPIES_MAX)
			status = ERX_EINVAL;
		else
			copies += erx_pipe_hand_count(hand);
	}
	/* At most ERX_PROG_FDS_MAX hand-offs of ERX_PIPE_HAND_COPIES_MAX copies: no product overflows. */
	if (status == ERX_OK && copies > 0 &&
	    (program->hand_values = driver_alloc(copies * sizeof(uint64_t))) == NULL)
		status = ERX_ENOMEM;
	if (status != ERX_OK) {
		hold_release(program);
		return (status);
	}
	for (uint32_t at = 0; at < program->hand_count; at++)
		program->hand[at].copies = erx_pipe_hand_count(program->hand[at].taken);
	program->hand_copies = copies;
	return (ERX_OK);
}

/*
 * HANDS_INSTALL: each hand-off's copies after the program's own, in the open command's
 * order. A hand-off of no copies passes nothing, and hand_values is NULL when none has any.
 */
static int
hands_install(program_t *program)
{
	size_t first = 0;

	for (uint32_t at = 0; at < program->hand_count; at++) {
		int status;

		if (program->hand[at].copies == 0)
			continue;
		status = hand_pass(program->entries.image, program->hand[at].taken, &program->hand_values[first]);
		if (status != ERX_OK)
			return (status);
		first += program->hand[at].copies;
	}
	return (ERX_OK);
}

/* HANDS_BIND: each hand-off's doorbell to the program's group, before its first thread runs. */
static int
hands_bind(program_t *program)
{
	for (uint32_t at = 0; at < program->hand_count; at++) {
		const int status = hand_bind(program->hand[at].taken, program->entries.group);

		if (status != ERX_OK)
			return (status);
	}
	return (ERX_OK);
}

/*
 * Takes the lease the spec names, for this port's owner, which erx_program:start/1 made
 * the lease's holder by calling it itself (docs/design-display.md, "The pixel area").
 * A spec that names none takes nothing. The area NIF answers no lease for a number with
 * no held lease, another holder's or another length's, and the start fails with einval.
 */
static int
lease_take(program_t *program)
{
	if (program->spec.lease == 0)
		return (ERX_OK);
	program->lease = erx_area_lease_take(program->spec.lease, (ERL_NIF_TERM)owner(program),
	    program->spec.lease_pages);
	return (program->lease == NULL ? ERX_EINVAL : ERX_OK);
}

static int
close_cap(uint64_t *cap)
{
	const int status = erx_cap_close((erx_cap_t){ .raw = *cap });

	*cap = ERX_CAP_NULL;
	return (status);
}

/* {Port, {exit_status, Status}} to the port's owner. */
static void
report(program_t *program, int64_t status)
{
	ErlDrvSInt64 value = status;
	ErlDrvTermData message[] = {
		ERL_DRV_PORT, driver_mk_port(program->port),
		ERL_DRV_ATOM, driver_mk_atom("exit_status"),
		ERL_DRV_INT64, (ErlDrvTermData)&value,
		ERL_DRV_TUPLE, 2,
		ERL_DRV_TUPLE, 2,
	};

	(void)erl_drv_output_term(driver_mk_port(program->port), message,
	    (int)(sizeof(message) / sizeof(message[0])));
}

/* {erx_channel_room, Port} to the port's owner: the owed frame may be sent again. */
static void
room(program_t *program)
{
	ErlDrvTermData message[] = {
		ERL_DRV_ATOM, driver_mk_atom("erx_channel_room"),
		ERL_DRV_PORT, driver_mk_port(program->port),
		ERL_DRV_TUPLE, 2,
	};

	(void)erl_drv_output_term(driver_mk_port(program->port), message,
	    (int)(sizeof(message) / sizeof(message[0])));
}

/*
 * The core's port (docs/design-file-requests.md, "The port hands on what the core queues"):
 * one dedicated port of this driver, the hand-on queue's one taker and the one sender of what
 * it takes. It is opened at the first image's start, when the file core is laid out, with
 * init as its owner, and lives as long as the runtime; its data is core_port's address, which
 * no program's port has, and it takes no command. Its IRQ object is bound to its sink, and
 * the file thread triggers it when a step queues for it. Each piece is made once, under
 * core_port_lock, and kept: a start refused on the way keeps what it made for the next.
 */
static struct {
	ErlDrvPort	port;
	uint64_t	irq;
	uint32_t	sink;
	bool		registered;
	bool		ready;		/* bound and given to the file thread */
	ErlNifEnv	*env;		/* the input task's environment for the terms it sends */
} core_port = { .port = ERTS_INVALID_ERL_DRV_PORT, .irq = ERX_CAP_NULL };
static ErlDrvMutex	*core_port_lock;

#define	CORE_PORT_DATA	((ErlDrvData)&core_port)

/* Opens the core's port, from the start of program's image, unless it is open: ERX_OK, or the refusing step's status. */
static int
core_port_open(program_t *program)
{
	const erx_boot_info_t *const boot = erx_runtime_boot();
	int status = ERX_OK;

	erl_drv_mutex_lock(core_port_lock);
	if (core_port.ready)
		goto done;
	if (core_port.env == NULL && (core_port.env = enif_alloc_env()) == NULL)
		status = ERX_ENOMEM;
	if (status == ERX_OK && core_port.irq == ERX_CAP_NULL)
		status = erx_irq_create(boot->budget.raw, 0, ERX_IRQ_SOFT, 0, &core_port.irq, NULL);
	if (status == ERX_OK && core_port.port == ERTS_INVALID_ERL_DRV_PORT) {
		core_port.port = driver_create_port(program->port, (ErlDrvTermData)erts_init_process_id, "erx_file_core",
		    CORE_PORT_DATA);
		if (core_port.port == ERTS_INVALID_ERL_DRV_PORT)
			status = ERX_ENOMEM;
	}
	if (status == ERX_OK && !core_port.registered) {
		status = erx_event_register_port(driver_mk_port(core_port.port), 0, &core_port.sink);
		core_port.registered = status == ERX_OK;
	}
	if (status == ERX_OK)
		status = erx_irq_bind(core_port.irq, ERX_CAP_SELF, core_port.sink);
	/* A trigger the closed port missed is answered at once: the queue may hold what it never took. */
	if (status == ERX_OK) {
		erx_file_thread_port(core_port.irq);
		core_port.ready = true;
		(void)erx_irq_trigger(core_port.irq);
	}
done:
	erl_drv_mutex_unlock(core_port_lock);
	return (status);
}

/*
 * Hands an image's record or cancel to the owner of the image's port, as one message sent
 * with enif_send(NULL, ...), the input task's one primitive: a record as
 * {erx_file_record, Port, Entry, Generation, Bytes}, Bytes written once, by
 * erx_file_record_write, from m into the binary, a cancel as
 * {erx_file_cancel, Port, Entry, Generation}. A session's core queues nothing else for an
 * owner: it has no rows to end and no owner's words.
 */
static void
core_port_send(const erx_file_message_t *m, const erx_file_route_t *route)
{
	ErlNifEnv *const env = core_port.env;
	const ErlNifPid to = { .pid = (ERL_NIF_TERM)route->owner };
	const erx_file_record_t *const r = m->carry.record;
	ERL_NIF_TERM entry = enif_make_uint(env, m->carry.tag.entry);
	ERL_NIF_TERM generation = enif_make_uint64(env, m->carry.tag.generation);
	ERL_NIF_TERM msg, bytes;
	uint8_t *at;

	if (m->carry.op == ERX_FILE_OP_CANCEL) {
		msg = enif_make_tuple4(env, am_erx_file_cancel, (ERL_NIF_TERM)route->port, entry, generation);
	} else if (r != NULL) {
		/* The binary is exactly the record's size, so the write always fits. */
		at = enif_make_new_binary(env, r->op->size + r->tail.len, &bytes);
		(void)erx_file_record_write(r, m->bytes, at, at + r->op->size, r->tail.len);
		msg = enif_make_tuple5(env, am_erx_file_record, (ERL_NIF_TERM)route->port, entry, generation, bytes);
	} else {
		return;
	}
	(void)enif_send(NULL, &to, env, msg);
	enif_clear_env(env);
}

/*
 * The image's end, behind every record it queued: lets go of the session's mapping of its
 * data area and of the area's memory object, which erx_file_thread_image_end handed over.
 * An image whose gate was never bound handed nothing, and its port lets its area go itself.
 */
static void
core_port_let_go(erx_file_route_t *route)
{
	if (route->area != 0)
		(void)erx_vm_release(ERX_CAP_SELF, route->area, route->bytes);
	(void)destroy(&route->data);
}

/*
 * The core's port's input task: takes the queue to empty, in its order, and acts on each
 * entry. One run of a port's input task never overlaps another, and every send has one
 * sender, so a cancel never overtakes its record, nor an image's end its records
 * (docs/design-file-requests.md, "The port hands on what the core queues"). It first
 * watches every receiver it does not watch yet, so a process's end is reported before
 * anything reaches it. The message is as large as a slot, so it is static: only this task
 * uses it.
 */
static void
core_port_input(void)
{
	static erx_file_message_t m;
	erx_file_route_t route;

	erx_file_thread_watch(core_port.port);
	while (erx_file_thread_next(&m, &route)) {
		if (m.carry.end == ERX_FILE_END_CALLER)
			core_port_let_go(&route);
		else
			core_port_send(&m, &route);
	}
}

/*
 * The rest of FILE_IMAGE_START: shares each core open the open command names as a new open of
 * the image, which has run nothing yet, so no record of it is queued. A share the core refuses
 * ends the image as a refused gate bind does (erx_file_thread_image_start), its opens with it,
 * and the step answers ERX_EINVAL, every open shared before it closing at that end; STARTED
 * answers the core's own errno for the share, EBADF, ENFILE or EMFILE, which the starter's
 * spawn reports as it is.
 */
static int
shares_take(program_t *program)
{
	for (uint32_t at = 0; at < program->share_count; at++) {
		const int status = erx_file_thread_share(program->share[at].from, program->share[at].number,
		    program->file_label, &program->share[at].open, &program->share[at].access, &program->share_refusal);

		if (status != ERX_OK) {
			(void)erx_file_thread_image_end(program->file_label, 0, 0, ERX_CAP_NULL);
			program->file_label = 0;
			return (status);
		}
	}
	return (ERX_OK);
}

/*
 * Applies one of the core's actions, other than ERX_PROGRAM_DONE and ERX_PROGRAM_CLOSE_PORT,
 * which the callers act on themselves: the kernel's answer for a start step, which the
 * core reads, the answer to the owner's command for THREAD_START and WRITE, and any status
 * for the rest, which nothing reads. The session's budget and
 * group are the boot information's; the program's spaces name the domain's fault gate and
 * carry their own labels (erx_gate.h).
 */
static int
apply(program_t *program, erx_program_action_t action)
{
	const erx_boot_info_t *const boot = erx_runtime_boot();
	erx_file_start_t start;
	uint64_t index;
	int status;

	switch (action.act) {
	case ERX_PROGRAM_LEASE_TAKE:
		return (lease_take(program));
	case ERX_PROGRAM_HANDS_TAKE:
		return (hands_take(program));
	case ERX_PROGRAM_CHANNEL_CREATE:
		return (channel_create(program, boot->budget.raw));
	case ERX_PROGRAM_CHANNEL_MAP:
		return (channel_map(program));
	case ERX_PROGRAM_BELL_CREATE:
		return (erx_irq_create(boot->budget.raw, 0, ERX_IRQ_SOFT, 0, &program->entries.bell, NULL));
	case ERX_PROGRAM_DATA_CREATE:
		return (erx_mem_create(boot->budget.raw, data_bytes(program), 0, &program->entries.data));
	case ERX_PROGRAM_DATA_MAP:
		return (data_map(program));
	case ERX_PROGRAM_FILE_GATE_CREATE:
		return (erx_gate_create(boot->budget.raw, &program->entries.file_gate));
	case ERX_PROGRAM_FILE_IMAGE_START:
		status = core_port_open(program);
		if (status != ERX_OK)
			return (status);
		/* The table is the file thread's from here, whatever the start answers. */
		start = program->file_start;
		program->file_start.ns = NULL;
		status = erx_file_thread_image_start(owner(program), driver_mk_port(program->port), program->entries.bell,
		    (void *)(uintptr_t)program->data_addr, data_bytes(program), (uint32_t)program->spec.slots,
		    &start, program->entries.file_gate, &program->file_label);
		return (status == ERX_OK ? shares_take(program) : status);
	case ERX_PROGRAM_BUDGET_CREATE:
		return (erx_budget_create(boot->budget.raw, ERX_BUDGET_ELASTIC, program->spec.guarantee,
		    program->spec.cap, &program->entries.budget));
	case ERX_PROGRAM_GROUP_CREATE:
		return (erx_group_create(program->entries.budget, boot->spaces_group.raw, &program->entries.group));
	case ERX_PROGRAM_IRQ_CREATE:
		return (erx_irq_create(boot->budget.raw, 0, ERX_IRQ_SOFT, 0, &program->entries.irq, NULL));
	case ERX_PROGRAM_SINK_REGISTER:
		return (erx_event_register_port(driver_mk_port(program->port), 0, &program->sink));
	case ERX_PROGRAM_IRQ_BIND:
		return (erx_irq_bind(program->entries.irq, ERX_CAP_SELF, program->sink));
	case ERX_PROGRAM_GATE_REGISTER_ANCHOR:
		return (erx_gate_worker_register(program->anchor_label, program->entries.irq));
	case ERX_PROGRAM_GATE_REGISTER_IMAGE:
		return (erx_gate_worker_register(program->image_label, program->entries.irq));
	case ERX_PROGRAM_ANCHOR_CREATE:
		return (erx_space_create(program->entries.budget, ERX_CAP_SELF, erx_gate_worker_handle(),
		    program->anchor_label, 0, ERX_PROGRAM_CAP_LIMIT, &program->entries.anchor));
	case ERX_PROGRAM_IMAGE_CREATE:
		return (erx_space_create(program->entries.budget, program->entries.anchor, erx_gate_worker_handle(),
		    program->image_label, 0, erx_space_cap_limit_max(), &program->entries.image));
	case ERX_PROGRAM_LEASE_MAP:
		return (program->lease == NULL ? ERX_OK : erx_area_lease_map(program->lease, program->entries.image));
	case ERX_PROGRAM_IMAGE_MAP:
		status = release_index(program, &index);
		if (status != ERX_OK)
			return (status);
		return (erx_image_map(program->entries.image, boot->release.raw, index, &program->pc));
	case ERX_PROGRAM_INSTALL:
		return (install(program));
	case ERX_PROGRAM_HANDS_INSTALL:
		return (hands_install(program));
	case ERX_PROGRAM_HANDS_BIND:
		return (hands_bind(program));
	case ERX_PROGRAM_BELL_BIND:
		/* The channel's fixed label, which no pipe end's label equals (abi/protocols/prog.txt). */
		return (erx_irq_bind(program->entries.bell, program->entries.group, ERX_PROG_CHANNEL_LABEL));
	case ERX_PROGRAM_THREAD_CREATE:
		first_registers(program);
		return (erx_thread_create(program->entries.budget, program->entries.image, program->entries.group,
		    ERX_THREAD_CLASS_WORKER, &program->entries.thread));
	case ERX_PROGRAM_THREAD_START:
		return (erx_thread_start(program->entries.thread));
	case ERX_PROGRAM_WRITE:
		/* The offered frame becomes the one written; frame_write writes it. */
		program->frame = program->offered;
		program->frame_len = program->offered_len;
		program->offered = NULL;
		return (ERX_OK);
	case ERX_PROGRAM_BUSY:
		return (SEND_BUSY);
	case ERX_PROGRAM_ROOM:
		room(program);
		return (ERX_OK);
	case ERX_PROGRAM_THREAD_CLOSE:
		return (close_cap(&program->entries.thread));
	case ERX_PROGRAM_BELL_UNBIND:
		return (erx_irq_bind(program->entries.bell, ERX_CAP_NULL, 0));
	case ERX_PROGRAM_IMAGE_CLOSE:
		return (close_cap(&program->entries.image));
	case ERX_PROGRAM_ANCHOR_DESTROY:
		return (destroy(&program->entries.anchor));
	case ERX_PROGRAM_GATE_UNREGISTER_IMAGE:
		erx_gate_worker_unregister(program->image_label);
		return (ERX_OK);
	case ERX_PROGRAM_GATE_UNREGISTER_ANCHOR:
		erx_gate_worker_unregister(program->anchor_label);
		return (ERX_OK);
	case ERX_PROGRAM_IRQ_UNBIND:
		return (erx_irq_bind(program->entries.irq, ERX_CAP_NULL, 0));
	case ERX_PROGRAM_SINK_UNREGISTER:
		erx_event_unregister(program->sink);
		return (ERX_OK);
	case ERX_PROGRAM_IRQ_CLOSE:
		/* The object is charged to the session's budget, which outlives the program. */
		return (destroy(&program->entries.irq));
	case ERX_PROGRAM_GROUP_CLOSE:
		return (close_cap(&program->entries.group));
	case ERX_PROGRAM_BUDGET_DESTROY:
		return (destroy(&program->entries.budget));
	/* What the session made from its own budget, deleted only after the program's. */
	case ERX_PROGRAM_FILE_IMAGE_END:
		/*
		 * The data area goes to the core's port, which lets it go behind the image's records
		 * still queued: DATA_UNMAP and DATA_DESTROY then find nothing.
		 */
		if (erx_file_thread_image_end(program->file_label, program->data_addr, data_bytes(program),
		    program->entries.data)) {
			program->data_addr = 0;
			program->entries.data = ERX_CAP_NULL;
		}
		return (ERX_OK);
	case ERX_PROGRAM_FILE_GATE_DESTROY:
		return (destroy(&program->entries.file_gate));
	case ERX_PROGRAM_DATA_UNMAP:
		data_unmap(program);
		return (ERX_OK);
	case ERX_PROGRAM_DATA_DESTROY:
		return (destroy(&program->entries.data));
	case ERX_PROGRAM_BELL_DESTROY:
		return (destroy(&program->entries.bell));
	case ERX_PROGRAM_CHANNEL_UNMAP:
		/* A frame part-written or part-read goes with the lane it was in. */
		frame_drop(program);
		record_drop(program);
		channel_unmap(program);
		return (ERX_OK);
	case ERX_PROGRAM_LEASE_RETURN:
		if (program->lease != NULL)
			erx_area_lease_return(program->lease);
		program->lease = NULL;
		return (ERX_OK);
	case ERX_PROGRAM_CHANNEL_DESTROY:
		channel_destroy(program);
		return (ERX_OK);
	case ERX_PROGRAM_HOLD_RELEASE:
		hold_release(program);
		return (ERX_OK);
	case ERX_PROGRAM_REPORT:
		report(program, action.status);
		return (ERX_OK);
	case ERX_PROGRAM_STOP_ANCHOR:
		return (erx_space_stop(program->entries.anchor, action.status));
	case ERX_PROGRAM_DONE:
	case ERX_PROGRAM_CLOSE_PORT:
		break;
	}
	return (ERX_EINVAL);
}

/*
 * Feeds one input to the end and applies what it returns. True when the last action closed
 * the port: the core puts nothing after ERX_PROGRAM_CLOSE_PORT, and the port's stop may
 * already have freed program, so the caller touches it no more. When reply is not NULL it
 * receives the answer to the owner's command the input carries: apply's for THREAD_START,
 * WRITE or BUSY, ERX_OK for a STOP the end acted on, or ERX_EINVAL when the end admitted
 * none.
 */
static bool
end_feed(program_t *program, erx_program_input_t input, int *reply)
{
	erx_program_action_t actions[ERX_PROGRAM_ACTIONS_MAX];
	const size_t count = erx_program_end_next(&program->end, input, actions);

	if (reply != NULL)
		*reply = ERX_EINVAL;
	for (size_t at = 0; at < count; at++) {
		int status;

		if (actions[at].act == ERX_PROGRAM_CLOSE_PORT) {
			(void)driver_failure_eof(program->port);
			return (true);
		}
		status = apply(program, actions[at]);
		if (reply != NULL && (actions[at].act == ERX_PROGRAM_THREAD_START || actions[at].act == ERX_PROGRAM_WRITE ||
		    actions[at].act == ERX_PROGRAM_BUSY || (input.kind == ERX_PROGRAM_STOP && actions[at].act == ERX_PROGRAM_STOP_ANCHOR)))
			*reply = status;
	}
	return (false);
}

/*
 * Writes what fits of the frame being written into the inbound lane, ringing the program's
 * doorbell when the program waits for it. Once the frame's last byte is in, the end gets
 * WRITTEN; when the program's reader page fails the writer's check, BROKEN, and the frame
 * is dropped either way. A put that ran short waits for the program's ring on the session's
 * doorbell, which brings program_ready_input back here. Nothing to write is nothing done.
 * True when the end closed the port, as end_feed's.
 */
static bool
frame_write(program_t *program)
{
	const erx_lane_iov_t iov = { .base = program->frame, .len = program->frame_len };
	const erx_lane_item_t item = { .iov = &iov, .iovcnt = 1, .kind = ERX_REC_FRAME };
	erx_program_input_t input;
	erx_lane_put_t put;
	erx_lane_put_status_t status;

	if (program->frame == NULL)
		return (false);
	memset(&put, 0, sizeof(put));
	status = erx_lane_put_armed(&program->writer, &item, &put);
	/* A failed ring leaves the program waiting, which its end or the owner's close ends. */
	if (put.ring)
		(void)erx_irq_trigger(program->entries.bell);
	switch (status) {
	case ERX_LANE_PUT_SHORT:
		return (false);
	case ERX_LANE_PUT_DONE:
		input = (erx_program_input_t){ .kind = ERX_PROGRAM_WRITTEN };
		break;
	case ERX_LANE_PUT_MALFORMED:
		input = (erx_program_input_t){ .kind = ERX_PROGRAM_BROKEN };
		break;
	case ERX_LANE_PUT_REFUSED:
	default:
		/*
		 * SEND's bound keeps every frame within what a put takes, so a refusal is
		 * the session's own error: the program is killed, not blamed with SIGSYS.
		 */
		input = (erx_program_input_t){ .kind = ERX_PROGRAM_STOP, .status = ERX_PROGRAM_KILLED };
		break;
	}
	frame_drop(program);
	return (end_feed(program, input, NULL));
}
_Static_assert(ERX_PROG_FRAME_MAX <= ERX_FRAME_MAX, "a put takes every frame SEND admits");

/*
 * Takes the next part of the outbound lane: into the record being copied, or its header
 * alone between records. Rings the program when the take freed room it waits for. The
 * lane's own check refuses what the program wrote out of bounds.
 */
static erx_lane_status_t
input_take(program_t *program, erx_lane_part_t *part)
{
	uint8_t *const into = program->in == NULL ? NULL : program->in + program->in_have;
	const size_t room = program->in == NULL ? 0 : program->in_len - program->in_have;
	erx_lane_status_t status;

	*part = (erx_lane_part_t){ 0 };
	status = erx_lane_take(&program->reader, into, room, part);
	if (status == ERX_LANE_EMPTY) {
		/* Nothing new: publish the wait, so the program rings at its next byte. */
		*part = (erx_lane_part_t){ 0 };
		status = erx_lane_take_armed(&program->reader, into, room, part);
	}
	if (part->ring)
		(void)erx_irq_trigger(program->entries.bell);
	return (status);
}

/*
 * {erx_channel, Port, Frame} to the port's owner, Frame the record decoded by ERTS's safe
 * decode, which makes no atom, into a message of its own, sent as a port's message is. The
 * shape is read from the record and spent from the credit first, so a frame outside the
 * credit reaches no process, and every frame read spends credit whether or not it is
 * delivered, which bounds what one run can read. False when the credit or the decode
 * refuses it, and nothing is sent. An owner that is gone, as when the port outlives an owner
 * that unlinked from it and exited, has no use for the frame, which is dropped undecoded
 * once its credit is spent.
 */
static bool
frame_deliver(program_t *program)
{
	Port *const prt = erts_drvport2port(program->port);
	const byte *ext = program->in;
	ErtsHeapFactory factory;
	Process *to;
	Sint words;
	Eterm frame, *hp;

	if (erx_program_credit_take(&program->credit,
	    erx_program_frame_shape(program->in, program->in_len)) != ERX_PROGRAM_DELIVER)
		return (false);
	if (prt == ERTS_INVALID_ERL_DRV_PORT)
		return (true);
	to = erts_proc_lookup((Eterm)owner(program));
	if (to == NULL)
		return (true);
	words = erts_decode_ext_size(program->in, (Uint)program->in_len);
	if (words < 0)
		return (false);
	(void)erts_factory_message_create(&factory, NULL, NULL, (Uint)words + 4);
	frame = erts_decode_ext(&factory, &ext, ERTS_DIST_EXT_BTT_SAFE);
	if (is_non_value(frame))
		return (false);	/* the decode undid the factory */
	if (ext != program->in + program->in_len) {
		erts_factory_undo(&factory);
		return (false);
	}
	hp = erts_produce_heap(&factory, 4, 0);
	frame = TUPLE3(hp, driver_mk_atom("erx_channel"), prt->common.id, frame);
	erts_factory_close(&factory);
	erts_queue_message(to, 0, factory.message, frame, prt->common.id);
	return (true);
}

/* What the funnel's channel mode found of a whole record. */
typedef enum {
	CHECK_PASSED,		/* within the channel's checks: frame_deliver decides the rest */
	CHECK_REFUSED,		/* outside them: the end's REFUSED */
	CHECK_NO_MEMORY		/* the session could not make the funnel's scratch */
} check_t;

/* Checks the whole record with the funnel's channel mode, over the session's one scratch. */
static check_t
record_check(program_t *program)
{
	const erx_funnel_limits_t limits = { .max_words = erx_runtime_limits()->max_message_heap,
		.depth = erx_runtime_limits()->funnel_depth };
	erx_etf_result_t result;
	erx_etf_verdict_t verdict = ERX_ETF_OVER_LIMIT;
	bool have_scratch;

	erl_drv_mutex_lock(scratch_lock);
	if (scratch == NULL) {
		scratch_len = erx_funnel_channel_scratch_bytes(&limits);
		scratch = driver_alloc(scratch_len);
	}
	have_scratch = scratch != NULL;
	if (have_scratch)
		verdict = erx_funnel_channel(program->in, program->in_len, &limits, scratch, scratch_len, &result);
	erl_drv_mutex_unlock(scratch_lock);
	if (!have_scratch)
		return (CHECK_NO_MEMORY);
	return (verdict == ERX_ETF_ACCEPTED ? CHECK_PASSED : CHECK_REFUSED);
}

/* How input_run left the outbound lane. */
typedef enum {
	INPUT_DONE,	/* empty and armed, or no longer read: the program's end may go on */
	INPUT_MORE,	/* records remain past the allowance, and the port's own ring brings the next run */
	INPUT_CLOSED	/* the end closed the port, as end_feed's true */
} input_t;

/* Feeds the end the input that ends a run of input_run: INPUT_CLOSED when the end closed the port. */
static input_t
input_end(program_t *program, erx_program_input_t input)
{
	return (end_feed(program, input, NULL) ? INPUT_CLOSED : INPUT_DONE);
}

/*
 * The input task's reading of the outbound lane: whole records, each copied, checked and
 * delivered (frame_deliver), while the program runs. A header that is not a frame within
 * ERX_PROG_FRAME_MAX, a lane that fails its checks and a record that fails its check or its
 * delivery are each the end's REFUSED, after which nothing more is read.
 *
 * How far it reads: to_stop, for a reader stopped at a fixed write position
 * (erx_lane_reader_stop), reads to that position, which bounds the read. Otherwise, after
 * INPUT_ALLOWANCE records it rings the port's own doorbell for the rest and answers
 * INPUT_MORE; when that ring fails nothing else would bring the port back for them, so it
 * reads on to the armed take of an empty lane, and the credit, which every record read
 * spends, bounds that read.
 */
static input_t
input_run(program_t *program, bool to_stop)
{
	const erx_program_input_t refused = { .kind = ERX_PROGRAM_REFUSED };
	const erx_program_input_t killed = { .kind = ERX_PROGRAM_STOP, .status = ERX_PROGRAM_KILLED };
	erx_lane_part_t part;
	check_t check;
	bool delivered;

	for (uint32_t frames = 0; program->mapped && program->end.phase == ERX_PROGRAM_RUNNING;) {
		if (!to_stop && frames == INPUT_ALLOWANCE) {
			if (erx_irq_trigger(program->entries.irq) == ERX_OK)
				return (INPUT_MORE);
			/* frames passes the allowance, so the run reads on to the empty lane. */
		}
		switch (input_take(program, &part)) {
		case ERX_LANE_EMPTY:
			return (INPUT_DONE);
		case ERX_LANE_MALFORMED:
			return (input_end(program, refused));
		case ERX_LANE_TOOK:
			break;
		}
		if (part.opened) {
			if (part.kind != ERX_REC_FRAME || part.zero != 0 || part.len == 0 ||
			    part.len > ERX_PROG_FRAME_MAX)
				return (input_end(program, refused));
			program->in = driver_alloc(part.len);
			if (program->in == NULL)
				return (input_end(program, killed));
			program->in_len = part.len;
			continue;
		}
		program->in_have += part.copied;
		if (!part.closed)
			continue;
		frames++;
		check = record_check(program);
		delivered = false;
		if (check == CHECK_PASSED)
			delivered = frame_deliver(program);
		record_drop(program);
		if (!delivered)
			return (input_end(program, check == CHECK_NO_MEMORY ? killed : refused));
	}
	return (INPUT_DONE);
}

/*
 * Opens a program's port and runs its start whole: the spec's form, then the core's run
 * until it is DONE. A form the parse refuses is badarg; any other failure leaves the port
 * open with the run's answer, which STARTED reads.
 */
static ErlDrvData
program_start(ErlDrvPort port, char *command, SysDriverOpts *opts)
{
	program_t *program;
	erx_program_session_t session = { .pool = PROGRAM_POOL, .quota = ERX_PROGRAMS_QUOTA };
	erx_program_start_t run;
	erx_program_act_t act;
	int result = ERX_OK;

	(void)opts;
	program = driver_alloc(sizeof(*program));
	if (program == NULL)
		return (ERL_DRV_ERROR_GENERAL);
	memset(program, 0, sizeof(*program));
	program->port = port;
	if (!program_open_parse(command, program)) {
		driver_free(program);
		return (ERL_DRV_ERROR_BADARG);
	}
	program->due = driver_alloc(sizeof(*program->due) * (CLOSED_MAX + ERX_PIPES_QUOTA));
	if (program->due == NULL) {
		free(program->file_start.ns);
		driver_free(program);
		return (ERL_DRV_ERROR_GENERAL);
	}
	erx_program_credit_init(&program->credit, program->due, CLOSED_MAX, ERX_PIPES_QUOTA);
	set_port_control_flags(port, PORT_CONTROL_FLAG_BINARY);
	program->image_label = atomic_fetch_add_explicit(&labels_given, 2, memory_order_relaxed) + 2;
	program->anchor_label = program->image_label - 1;
	/* Counted until program_stop, which every port returned from here reaches. */
	session.open = atomic_fetch_add_explicit(&ports_open, 1, memory_order_relaxed) + 1;
	erx_program_start_begin(&run, &program->spec, &session);
	while ((act = erx_program_start_next(&run, result)) != ERX_PROGRAM_DONE)
		result = apply(program, (erx_program_action_t){ .act = act });
	/* Installed and bound, or undone: the hand-offs go whatever the start answered, and a table no image took. */
	hands_let_go(program);
	free(program->file_start.ns);
	program->file_start.ns = NULL;
	program->start_error = run.error;
	program->end = erx_program_end_begin();
	return ((ErlDrvData)program);
}

/* The port is closing, by port_close/1, its owner's exit or the end's own close. */
static void
program_stop(ErlDrvData data)
{
	program_t *const program = (program_t *)data;

	/*
	 * The core's port closes as the runtime stops, when init kills every port, or when a
	 * process of the session kills it: its object is unbound and its sink let go, and the next
	 * image's start opens a new one, which takes what was queued meanwhile.
	 */
	if (data == CORE_PORT_DATA) {
		erx_file_thread_unwatch();
		erl_drv_mutex_lock(core_port_lock);
		(void)erx_irq_bind(core_port.irq, ERX_CAP_NULL, 0);
		erx_event_unregister(core_port.sink);
		core_port.port = ERTS_INVALID_ERL_DRV_PORT;
		core_port.registered = false;
		core_port.ready = false;
		erl_drv_mutex_unlock(core_port_lock);
		return;
	}
	if (program->start_error == ERX_OK)
		(void)end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_CLOSE }, NULL);
	if (program->hand_values != NULL)
		driver_free(program->hand_values);
	driver_free(program->due);
	driver_free(program);
	atomic_fetch_sub_explicit(&ports_open, 1, memory_order_relaxed);
}

/*
 * The port's IRQ object was delivered, by the program's ring, the gate worker or the input
 * task's own ring at its allowance. A delivery is a hint, so a step that finds nothing does
 * nothing. In order:
 *
 *   1. Writes what now fits of a frame being written (frame_write).
 *   2. Takes what the gate worker kept for each of the program's two labels: faults, exits
 *      and a loss (erx_gate.h).
 *   3. With records in hand, stops the lane's reader at the write position it finds
 *      (erx_lane_reader_stop) and reads every frame up to it, past the allowance; with
 *      none, reads up to the allowance (input_run).
 *   4. Feeds the records to the end, a loss first, each as an input of the space its label
 *      names.
 *
 * Why the read comes between the take and the feed: a frame the program wrote before the
 * fault or exit a record tells of is in the lane before the record was kept, so the read
 * after the take finds it, and the owner has every frame the program wrote before its end
 * is fed. Every record ends the program: a fault, the image's exit or a loss directly, and
 * the anchor's exit by ending the image with it, since a space never outlives its parent.
 * So what the program writes after the stop, as one of its threads may after another
 * faulted, is never read, and the channel's unmap drops it.
 * The stop bounds that read to one lane's bytes.
 */
static void
program_ready_input(ErlDrvData data, ErlDrvEvent event)
{
	program_t *const program = (program_t *)data;
	erx_fault_t image[ERX_GATE_SLOT_RECORDS], anchor[ERX_GATE_SLOT_RECORDS];
	uint64_t image_lost, anchor_lost;
	size_t image_count, anchor_count;
	bool records;

	(void)event;
	if (data == CORE_PORT_DATA) {
		core_port_input();
		return;
	}
	if (program->start_error != ERX_OK || frame_write(program))
		return;
	image_count = erx_gate_worker_take(program->image_label, image, &image_lost);
	anchor_count = erx_gate_worker_take(program->anchor_label, anchor, &anchor_lost);
	records = image_count > 0 || anchor_count > 0 || image_lost > 0 || anchor_lost > 0;
	/* A refused lane makes the read's first take MALFORMED, which ends the program. */
	if (records && program->mapped)
		(void)erx_lane_reader_stop(&program->reader);
	if (input_run(program, records) != INPUT_DONE)
		return;
	if ((image_lost > 0 || anchor_lost > 0) &&
	    end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_LOST }, NULL))
		return;
	for (size_t at = 0; at < image_count; at++) {
		if (end_feed(program, erx_program_input_of(&image[at], ERX_PROGRAM_SPACE_IMAGE), NULL))
			return;
	}
	for (size_t at = 0; at < anchor_count; at++) {
		if (end_feed(program, erx_program_input_of(&anchor[at], ERX_PROGRAM_SPACE_ANCHOR), NULL))
			return;
	}
}

/*
 * STARTED's answer for a start whose share the file core refused: the errno's own name,
 * "enfile", which the starter's spawn reports as it is. Its length, or -1.
 */
static ErlDrvSSizeT
refusal_answer(int error, char **rbuf)
{
	const char *name = erl_errno_id(error);
	ErlDrvBinary *bin = driver_alloc_binary((ErlDrvSizeT)strlen(name));

	if (bin == NULL)
		return (-1);
	memcpy(bin->orig_bytes, name, strlen(name));
	*rbuf = (char *)bin;
	return ((ErlDrvSSizeT)strlen(name));
}

/*
 * A command's answer into *rbuf: "ok" followed by extra's extra_len bytes when status is
 * ERX_OK, else "e" and the status's name, "eunknown" for a status with none. Its length,
 * or -1 when no binary could be made.
 */
static ErlDrvSSizeT
answer(int status, const uint8_t *extra, size_t extra_len, char **rbuf)
{
	const char *name = status == ERX_OK ? "ok" : erx_status_name(status);
	const size_t prefix = status == ERX_OK ? 0 : 1;
	ErlDrvBinary *bin;
	size_t need;

	if (name == NULL)
		name = "unknown";
	if (status != ERX_OK)
		extra_len = 0;
	need = prefix + strlen(name) + extra_len;
	bin = driver_alloc_binary((ErlDrvSizeT)need);
	if (bin == NULL)
		return (-1);
	if (prefix > 0)
		bin->orig_bytes[0] = 'e';
	memcpy(&bin->orig_bytes[prefix], name, strlen(name));
	if (extra_len > 0)
		memcpy(&bin->orig_bytes[prefix + strlen(name)], extra, extra_len);
	*rbuf = (char *)bin;
	return ((ErlDrvSSizeT)need);
}

/* A command's answer that is text alone, as "busy": its length, or -1 as answer's. */
static ErlDrvSSizeT
answer_text(const char *text, char **rbuf)
{
	const size_t need = strlen(text);
	ErlDrvBinary *const bin = driver_alloc_binary((ErlDrvSizeT)need);

	if (bin == NULL)
		return (-1);
	memcpy(bin->orig_bytes, text, need);
	*rbuf = (char *)bin;
	return ((ErlDrvSSizeT)need);
}

/* A big-endian word of size bytes at at. */
static uint64_t
word_at(const uint8_t *at, size_t size)
{
	uint64_t value = 0;

	for (size_t i = 0; i < size; i++)
		value = value << 8 | at[i];
	return (value);
}

/* Writes value as a big-endian word of size bytes at at: the byte after it. */
static uint8_t *
word_put(uint8_t *at, uint64_t value, size_t size)
{
	for (size_t i = 0; i < size; i++)
		at[i] = (uint8_t)(value >> (8 * (size - 1 - i)));
	return (at + size);
}

/*
 * Each grant of SEND's payload: its kind, ERX_PROGRAM_GRANT_CLOSED or ERX_PROGRAM_GRANT_DRAINED
 * (erx_abi.txt's program_grant), then three words.
 */
#define GRANT_BYTES		(1 + 3 * 4)
/*
 * What precedes the grants: the reply slot, ERX_PROGRAM_SEND_NO_REPLY for none, and the
 * grants' count.
 */
#define SEND_HEAD_BYTES	(1 + 4)

/*
 * SEND's payload, as erx_program:send/2 writes it: the reply slot the frame answers
 * (ERX_PROGRAM_SEND_NO_REPLY for none), the count of its grants, each grant, then the
 * frame's bytes, at least one and at most ERX_PROG_FRAME_MAX. The words are big-endian.
 * The grants, at most CLOSED_MAX + ERX_PIPES_QUOTA of them, more than any send the credit
 * admits, are copied into memory of their own, which the caller frees as send->grants
 * when it is not NULL. ERX_OK, ERX_EINVAL for a payload of another form, or ERX_ENOMEM.
 */
static int
send_parse(const uint8_t *buf, size_t len, erx_program_send_t *send, const uint8_t **frame,
    size_t *frame_len)
{
	erx_program_notice_t *grants = NULL;
	uint64_t count;

	if (len < SEND_HEAD_BYTES)
		return (ERX_EINVAL);
	count = word_at(buf + 1, 4);
	if (count > CLOSED_MAX + ERX_PIPES_QUOTA || len - SEND_HEAD_BYTES <= count * GRANT_BYTES ||
	    len - SEND_HEAD_BYTES - count * GRANT_BYTES > ERX_PROG_FRAME_MAX)
		return (ERX_EINVAL);
	if (count > 0) {
		grants = driver_alloc(sizeof(*grants) * count);
		if (grants == NULL)
			return (ERX_ENOMEM);
	}
	for (uint64_t at = 0; at < count; at++) {
		const uint8_t *const grant = buf + SEND_HEAD_BYTES + at * GRANT_BYTES;
		erx_program_notice_kind_t kind;

		switch (grant[0]) {
		case ERX_PROGRAM_GRANT_CLOSED:
			kind = ERX_PROGRAM_NOTICE_CLOSED;
			break;
		case ERX_PROGRAM_GRANT_DRAINED:
			kind = ERX_PROGRAM_NOTICE_DRAINED;
			break;
		default:
			driver_free(grants);
			return (ERX_EINVAL);
		}
		grants[at] = (erx_program_notice_t){ .kind = kind,
		    .pipe = (uint32_t)word_at(grant + 1, 4), .end = (uint32_t)word_at(grant + 5, 4),
		    .writer = (uint32_t)word_at(grant + 9, 4) };
	}
	*send = (erx_program_send_t){ .grants = grants, .count = (uint32_t)count,
	    .reply = buf[0] == ERX_PROGRAM_SEND_NO_REPLY ? ERX_PROGRAM_NO_REPLY : buf[0] };
	*frame = buf + SEND_HEAD_BYTES + count * GRANT_BYTES;
	*frame_len = len - SEND_HEAD_BYTES - count * GRANT_BYTES;
	return (ERX_OK);
}

/*
 * SEND: checks the payload's form and that the credit admits what its frame gives,
 * copies the frame and offers it to the end, which admits it as WRITE only while the program
 * lives and no other frame is being written, or answers SEND_BUSY while one is. The credit
 * takes the frame's reply and grants only once the end admitted it. The frame is the owner's,
 * built with the program protocol's grammar; here only its size is bounded, and the program
 * checks the rest.
 */
static int
frame_send(program_t *program, const char *buf, size_t len)
{
	erx_program_send_t send = { .grants = NULL };
	const uint8_t *frame;
	size_t frame_len;
	int status;

	status = send_parse((const uint8_t *)buf, len, &send, &frame, &frame_len);
	if (status == ERX_OK && !erx_program_credit_admits(&program->credit, &send))
		status = ERX_EINVAL;
	if (status == ERX_OK && (program->offered = driver_alloc(frame_len)) == NULL)
		status = ERX_ENOMEM;
	if (status == ERX_OK) {
		memcpy(program->offered, frame, frame_len);
		program->offered_len = frame_len;
		/* A SEND closes no port. */
		(void)end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_SEND }, &status);
		if (status == ERX_OK)
			erx_program_credit_sent(&program->credit, &send);
		if (program->offered != NULL)
			driver_free(program->offered);
		program->offered = NULL;
	}
	if (send.grants != NULL)
		driver_free((void *)send.grants);
	return (status);
}

/*
 * STARTED's answer after "ok": the data area's value and the file gate's, then each hand-off's count of copies
 * and their values, then each share's new open number, 64 bits, and its access, 32, into memory of its own, which the caller frees; NULL when there is none.
 * A failed start answers no payload, so only a start that installed every copy answers
 * hand-offs, and the counts it walks are those hand_values was made for.
 */
static uint8_t *
started_values(const program_t *program, size_t *len)
{
	const uint64_t *value = program->hand_values;
	const uint32_t hands = program->start_error == ERX_OK ? program->hand_count : 0;
	uint8_t *bytes, *at;

	*len = 2 * sizeof(uint64_t);
	if (hands > 0)
		*len += hands * sizeof(uint32_t) + program->hand_copies * sizeof(uint64_t);
	if (program->start_error == ERX_OK)
		*len += program->share_count * (sizeof(uint64_t) + sizeof(uint32_t));
	if ((bytes = driver_alloc(*len)) == NULL)
		return (NULL);
	at = word_put(bytes, program->installed[ERX_PROGRAM_INSTALL_DATA], sizeof(uint64_t));
	at = word_put(at, program->installed[ERX_PROGRAM_INSTALL_FILE_GATE], sizeof(uint64_t));
	for (uint32_t hand = 0; hand < hands; hand++) {
		const uint32_t copies = program->hand[hand].copies;

		at = word_put(at, copies, sizeof(uint32_t));
		for (uint32_t copy = 0; copy < copies; copy++)
			at = word_put(at, *value++, sizeof(uint64_t));
	}
	for (uint32_t share = 0; program->start_error == ERX_OK && share < program->share_count; share++) {
		at = word_put(at, program->share[share].open, sizeof(uint64_t));
		at = word_put(at, program->share[share].access, sizeof(uint32_t));
	}
	return (bytes);
}

/* "ok", which starts a command's answer that succeeded. */
#define ANSWER_OK_LEN	2

/*
 * Passes a hand-off's copies into the running program's image, or stops the program. A
 * pass refused partway leaves its earlier copies in the image's table, where the program
 * could find and use them though no frame names them, and a mapping it made from one
 * outlives moving the copy back out. So a refused pass, a refusal the driver cannot undo,
 * stops the program with 256 + SIGKILL, and every copy and mapping ends with the image
 * (docs/design-pipes.md, "Hand-offs").
 */
static int
pass_or_stop(program_t *program, const erx_pipe_hand_t *hand, uint64_t copies[])
{
	const int status = hand_pass(program->entries.image, hand, copies);

	if (status != ERX_OK)
		(void)end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_STOP,
		    .status = ERX_PROGRAM_KILLED }, NULL);
	return (status);
}

/*
 * INSTALL: takes hand-off number for the running program as the port's owner, binds its
 * doorbell to the program's group, passes its copies into the image, and lets it go whatever
 * those answered. Its refusals come in the order that keeps them clean. First every one that
 * touches nothing: ERX_EINVAL for a start that failed, a hand-off the NIF refuses, or one
 * whose copies are not the count expected, the {hand, I} its descriptor
 * holds; ERX_EDEAD once the program is ending; ERX_ENOMEM for the answer or the values'
 * room. Then the bind's, which leaves the image as it was, since no copy has gone yet.
 * Last the pass's, which stops the program (pass_or_stop). Nothing can fail after the
 * pass: on ERX_OK *ok is the whole answer, made before the bind, "ok" and the value each
 * copy took, 8 bytes each; on a refusal it is NULL. A failed install names nothing to the
 * program: the owner does not send the frame that would carry the values.
 */
static int
hand_install(program_t *program, uint64_t number, uint64_t expected, ErlDrvBinary **ok)
{
	erx_pipe_hand_t *hand;
	uint64_t *copies = NULL;
	uint32_t count;
	int status = ERX_OK;

	*ok = NULL;
	if (program->start_error != ERX_OK)
		return (ERX_EINVAL);
	if (!erx_program_end_installs(&program->end))
		return (ERX_EDEAD);
	hand = hand_take(program, number, (ERL_NIF_TERM)owner(program));
	if (hand == NULL)
		return (ERX_EINVAL);
	count = erx_pipe_hand_count(hand);
	if (count != expected || count > ERX_PIPE_HAND_COPIES_MAX)
		status = ERX_EINVAL;
	/* At most ERX_PIPE_HAND_COPIES_MAX copies: the answer's length does not overflow. */
	if (status == ERX_OK &&
	    ((*ok = driver_alloc_binary(ANSWER_OK_LEN + (ErlDrvSizeT)count * sizeof(uint64_t))) == NULL ||
	    (count > 0 && (copies = driver_alloc(count * sizeof(uint64_t))) == NULL)))
		status = ERX_ENOMEM;
	if (status == ERX_OK)
		status = hand_bind(hand, program->entries.group);
	if (status == ERX_OK)
		status = pass_or_stop(program, hand, copies);
	erx_pipe_hand_release(hand);
	if (status == ERX_OK) {
		uint8_t *at = (uint8_t *)(*ok)->orig_bytes;

		memcpy(at, "ok", ANSWER_OK_LEN);
		at += ANSWER_OK_LEN;
		for (uint32_t copy = 0; copy < count; copy++)
			at = word_put(at, copies[copy], sizeof(uint64_t));
	} else if (*ok != NULL) {
		driver_free_binary(*ok);
		*ok = NULL;
	}
	if (copies != NULL)
		driver_free(copies);
	return (status);
}

/*
 * The first of count bytes in the session's mapping of the program's data area at slot, for
 * the handler's copy out of it (DATA_READ) or into it (DATA_WRITE), in *at. ERX_EINVAL for
 * a start that failed, or a slot or a count the core refuses (erx_program_data_span), so a
 * copy never leaves the slot it names; ERX_EDEAD once the release has unmapped the area.
 */
static int
data_slot(program_t *program, uint64_t slot, uint64_t count, uint8_t **at)
{
	uint64_t offset;
	int status;

	if (program->start_error != ERX_OK)
		return (ERX_EINVAL);
	if (program->data_addr == 0)
		return (ERX_EDEAD);
	status = erx_program_data_span(program->spec.slots, slot, count, &offset);
	if (status == ERX_OK)
		*at = (uint8_t *)(uintptr_t)(program->data_addr + offset);
	return (status);
}

/*
 * Replaces the running image's table with the one len bytes at buf give, in
 * erx_file_ns_read's form and nothing after it: ERX_OK, ERX_EINVAL for another
 * form or an image not started, ERX_ENOMEM when its memory is refused.
 */
static int
table_replace(program_t *program, const char *buf, size_t len)
{
	const size_t room = erx_file_ns_room(len);
	const char *at = buf;
	erx_file_ns_t *ns;
	void *mem;

	if (program->start_error != ERX_OK || program->file_label == 0)
		return (ERX_EINVAL);
	if ((mem = malloc(room)) == NULL)
		return (ERX_ENOMEM);
	if ((ns = erx_file_ns_read(&at, buf + len, mem, room)) == NULL || at != buf + len) {
		free(mem);
		return (ERX_EINVAL);
	}
	return (erx_file_thread_ns_replace(program->file_label, ns));
}

/*
 * CWD: the working directory of the running image, which the core alone keeps
 * (docs/design-file-requests.md, "The working directory has one keeper, the core"),
 * set to the place len bytes at buf give, plain names joined by '/', for a chdir the
 * handler resolved; einval for an image not started or bytes that are no place.
 */
static ErlDrvSSizeT
cwd_set(program_t *program, const char *buf, size_t len, char **rbuf)
{
	if (program->start_error != ERX_OK || program->file_label == 0)
		return (answer(ERX_EINVAL, NULL, 0, rbuf));
	return (answer(erx_file_thread_cwd_set(program->file_label, buf, len), NULL, 0, rbuf));
}

/*
 * PLACE: "ok" and, plain names, the running image's working directory for no bytes at
 * buf, or for eight, a big-endian open of its table in the session's file core, the
 * place that directory's description holds, for the handler to resolve a path from
 * (docs/design-file-requests.md, "The handler's places"); einval for an image not
 * started or other bytes, ebadf for an open its table does not hold and enotdir for one
 * that holds no place.
 */
static ErlDrvSSizeT
place_read(program_t *program, const char *buf, size_t len, char **rbuf)
{
	char place[ERX_PATH_MAX];
	uint64_t open = 0;
	size_t got = 0;
	int error;

	if (program->start_error != ERX_OK || program->file_label == 0 || (len != 0 && len != sizeof(open)))
		return (answer(ERX_EINVAL, NULL, 0, rbuf));
	for (size_t i = 0; i < len; i++)
		open = open << 8 | (uint8_t)buf[i];
	if ((error = erx_file_thread_place_get(program->file_label, open, place, &got)) != 0)
		return (refusal_answer(error, rbuf));
	return (answer(ERX_OK, (const uint8_t *)place, got, rbuf));
}

/*
 * OPEN: a /tmp open the handler resolved, installed in this image's table
 * (docs/design-file-requests.md, "The handler's places"). buf holds the open's
 * 9P2000.L flags, the mode a create gives or UINT64_MAX for an open that
 * creates nothing, and the mount point's length, each a word, then the mount
 * point and the names below the entry's root, each plain names joined by '/'.
 * Its answer is "ok" and the open's number, or the core's errno by name.
 */
static ErlDrvSSizeT
open_at(program_t *program, const uint8_t *buf, size_t len, char **rbuf)
{
	const uint64_t flags = word_at(buf, sizeof(uint64_t));
	const uint64_t mode = word_at(buf + sizeof(uint64_t), sizeof(uint64_t));
	const uint64_t point_len = word_at(buf + 2 * sizeof(uint64_t), sizeof(uint64_t));
	const char *point = (const char *)buf + 3 * sizeof(uint64_t);
	const size_t names_len = len - 3 * sizeof(uint64_t);
	uint8_t number[sizeof(uint64_t)];
	uint64_t open;
	int refusal = 0, status;

	if (program->start_error != ERX_OK || program->file_label == 0 || flags > UINT32_MAX ||
	    (mode != UINT64_MAX && mode > 07777) || point_len > names_len)
		return (answer(ERX_EINVAL, NULL, 0, rbuf));
	status = erx_file_thread_tmp_open_at(program->file_label, point, (size_t)point_len, point + point_len,
	    names_len - (size_t)point_len, (uint32_t)flags, mode != UINT64_MAX, mode == UINT64_MAX ? 0 : (uint32_t)mode,
	    &open, &refusal);
	if (status == ERX_EINVAL && refusal != 0)
		return (refusal_answer(refusal, rbuf));
	if (status != ERX_OK)
		return (answer(status, NULL, 0, rbuf));
	(void)word_put(number, open, sizeof(number));
	return (answer(ERX_OK, number, sizeof(number), rbuf));
}

/*
 * The owner's commands. ERTS lets any process of the runtime call port_control on a port it
 * names, so every caller but the owner, the process that opened the port, is refused einval
 * before the command is read, as is a caller ERTS cannot name (NIL, which driver_caller and
 * driver_connected both answer for a port they cannot find), and every command is the
 * owner's alone. STARTED reads the start's answer, which feeds the end,
 * and the end closes the port here when the program already ended; the answer is built
 * first, since that close frees program. SEND, RUN and STOP act only on a program whose
 * start succeeded; the end decides whether each is admitted. A STOP's status
 * is the one the program's end reports, from 0 to 2^32 - 1. DATA_READ's slot and count, and
 * DATA_WRITE's slot, are 64-bit words; DATA_WRITE's bytes follow its slot, and DATA_READ
 * answers "ok" and the slot's first count bytes.
 */
static ErlDrvSSizeT
program_control(ErlDrvData data, unsigned int command, char *buf, ErlDrvSizeT len, char **rbuf, ErlDrvSizeT rlen)
{
	program_t *const program = (program_t *)data;
	ErlDrvTermData caller;
	ErlDrvBinary *installed;
	uint8_t *values, *at = NULL;
	size_t values_len;
	ErlDrvSSizeT need;
	uint64_t stop, count;
	int status;

	(void)rlen;
	if (data == CORE_PORT_DATA)
		return (answer(ERX_EINVAL, NULL, 0, rbuf));
	caller = driver_caller(program->port);
	if (caller == (ErlDrvTermData)NIL || caller != owner(program))
		return (answer(ERX_EINVAL, NULL, 0, rbuf));
	switch (command) {
	case ERX_PROGRAM_CONTROL_STARTED:
		if (len != 0 || (values = started_values(program, &values_len)) == NULL)
			return (-1);
		need = program->share_refusal != 0 ? refusal_answer(program->share_refusal, rbuf) :
		    answer(program->start_error, values, values_len, rbuf);
		driver_free(values);
		if (need >= 0 && program->start_error == ERX_OK)
			(void)end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_ANSWERED }, NULL);
		return (need);
	case ERX_PROGRAM_CONTROL_FILE_LABEL:
		/* The label a child's start shares this image's core opens from, the session's alone to read. */
		if (len != 0)
			return (-1);
		if (program->start_error != ERX_OK || program->file_label == 0)
			return (answer(ERX_EINVAL, NULL, 0, rbuf));
		{
			uint8_t label[sizeof(uint64_t)];

			(void)word_put(label, program->file_label, sizeof(label));
			return (answer(ERX_OK, label, sizeof(label), rbuf));
		}
	case ERX_PROGRAM_CONTROL_INSTALL:
		if (len != 2 * sizeof(uint64_t))
			return (-1);
		status = hand_install(program, word_at((const uint8_t *)buf, sizeof(uint64_t)),
		    word_at((const uint8_t *)buf + sizeof(uint64_t), sizeof(uint64_t)), &installed);
		if (status != ERX_OK)
			return (answer(status, NULL, 0, rbuf));
		*rbuf = (char *)installed;
		return ((ErlDrvSSizeT)installed->orig_size);
	case ERX_PROGRAM_CONTROL_SEND:
		status = program->start_error == ERX_OK ? frame_send(program, buf, len) : ERX_EINVAL;
		need = status == SEND_BUSY ? answer_text("busy", rbuf) : answer(status, NULL, 0, rbuf);
		/* A put that ends the frame feeds the end, which closes no port at its WRITTEN, BROKEN or STOP. */
		if (status == ERX_OK)
			(void)frame_write(program);
		return (need);
	case ERX_PROGRAM_CONTROL_RUN:
		if (len != 0)
			return (-1);
		status = ERX_EINVAL;
		if (program->start_error == ERX_OK)
			(void)end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_RUN }, &status);
		return (answer(status, NULL, 0, rbuf));
	case ERX_PROGRAM_CONTROL_STOP:
		if (len != sizeof(uint64_t))
			return (-1);
		stop = word_at((const uint8_t *)buf, sizeof(uint64_t));
		status = ERX_EINVAL;
		/* The stop's actions close no port: the image's exit record ends the program. */
		if (program->start_error == ERX_OK && stop <= UINT32_MAX)
			(void)end_feed(program, (erx_program_input_t){ .kind = ERX_PROGRAM_STOP,
			    .status = (int64_t)stop }, &status);
		return (answer(status, NULL, 0, rbuf));
	case ERX_PROGRAM_CONTROL_DATA_READ:
		if (len != 2 * sizeof(uint64_t))
			return (-1);
		count = word_at((const uint8_t *)buf + sizeof(uint64_t), sizeof(uint64_t));
		status = data_slot(program, word_at((const uint8_t *)buf, sizeof(uint64_t)), count, &at);
		/* answer takes the bytes only on ERX_OK, when the count is at most a slot's. */
		return (answer(status, at, (size_t)count, rbuf));
	case ERX_PROGRAM_CONTROL_DATA_WRITE:
		if (len < sizeof(uint64_t))
			return (-1);
		count = len - sizeof(uint64_t);
		status = data_slot(program, word_at((const uint8_t *)buf, sizeof(uint64_t)), count, &at);
		if (status == ERX_OK)
			memcpy(at, buf + sizeof(uint64_t), (size_t)count);
		return (answer(status, NULL, 0, rbuf));
	case ERX_PROGRAM_CONTROL_REPLACE:
		return (answer(table_replace(program, buf, len), NULL, 0, rbuf));
	case ERX_PROGRAM_CONTROL_OPEN_CORE:
		if (len < 3 * sizeof(uint64_t))
			return (-1);
		return (open_at(program, (const uint8_t *)buf, len, rbuf));
	case ERX_PROGRAM_CONTROL_CWD:
		return (cwd_set(program, buf, len, rbuf));
	case ERX_PROGRAM_CONTROL_PLACE:
		return (place_read(program, buf, len, rbuf));
	default:
		return (-1);
	}
}

/* The session's one lock over the funnel's scratch, made at boot as every driver's init runs. */
/*
 * A monitor's report: only the core's port monitors, each receiver of an image's records
 * (erx_file_thread_watch), whose end ends it as an owner of the core.
 */
static void
program_process_exit(ErlDrvData data, ErlDrvMonitor *monitor)
{
	if (data == CORE_PORT_DATA)
		erx_file_thread_receiver_end(driver_get_monitored_process(core_port.port, monitor));
}

static int
program_init(void)
{
	scratch_lock = erl_drv_mutex_create("erx_program_scratch");
	core_port_lock = erl_drv_mutex_create("erx_program_core_port");
	return (scratch_lock == NULL || core_port_lock == NULL ? -1 : 0);
}

ErlDrvEntry erx_program_driver_entry = {
	.init = program_init,
	.start = program_start,
	.stop = program_stop,
	.ready_input = program_ready_input,
	.driver_name = "erx_program",
	.control = program_control,
	.process_exit = program_process_exit,
	.extended_marker = ERL_DRV_EXTENDED_MARKER,
	.major_version = ERL_DRV_EXTENDED_MAJOR_VERSION,
	.minor_version = ERL_DRV_EXTENDED_MINOR_VERSION,
	.driver_flags = ERL_DRV_FLAG_USE_PORT_LOCKING | ERL_DRV_FLAG_ERX_NO_CONNECT,
};
