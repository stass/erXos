/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef FILE_SERVE_DRIVER_H
#define FILE_SERVE_DRIVER_H

/*
 * Host driver for the serving core's rows (liberx/erx_file_serve.c), run by
 * test/host/erx_file_serve_test.rb, one mode per case of
 * docs/design-file-requests.md's tests: client domains send records on real
 * record lanes, and stand-in owners take what the core carries, answer it,
 * and keep a ledger of the words they gave and got back.
 *
 * file_serve_driver.c is the world every mode runs in (the core, the ledger,
 * the client lanes, the stand-in owner and edge) and the mode table;
 * file_serve_offers.c the owner's replies that offer fills and reports.  The modes live by concern:
 * file_serve_grants.c, file_serve_lanes.c, file_serve_rows.c,
 * file_serve_owner_end.c, file_serve_fills.c, file_serve_answers.c and
 * file_serve_model.c.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"
#include "file_serve_charge.h"
#include "file_serve_edge.h"
#include "file_serve_msgs.h"

#define	OPENS		ERX_FILE_GRANT_OPENS
#define	WORDS		120000u
/* An owner share no test here reaches. */
#define	SHARE		(UINT64_C(1) << 40)
/* An owner's shape of share s and price p, its tree filling names. */
#define	SHAPE(s, p)	(&(erx_file_owner_shape_t){ .share = (s), .price = (p), .names = true })
#define	ROOT_TOP	100u
#define	ROOT_SUB	200u

#define	CHECK(cond, ...) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);	\
		fprintf(stderr, __VA_ARGS__);				\
		fputc('\n', stderr);					\
		exit(1);						\
	}								\
} while (0)

/* A node row's name as it stands, for the tests that name a live row by its index. */
#define	NAME(n)	((node_name_t){ .index = (n), .generation = core->node[(n)].row.generation })

/* A record as a pointer to its own copy, for the calls that take one. */
#define	M(x)	((msg_t[1]){ x })

/* What became of each word the stand-in owner gave, in the ledger. */
typedef enum word_state {
	WORD_UNGIVEN,
	WORD_HELD,		/* held by a row of the core */
	WORD_CLUNKED,		/* handed back clunk, and clunked by the owner */
	WORD_FREED		/* handed back free, or let go at its owner's end, and freed by the edge unseen */
} word_state_t;

/* What the driver's tests read of a step's effects, and back, the answer in the place of the word handed in. */
typedef struct served {
	uint64_t	ring;
	erx_file_back_t	back;
	bool		port;
} served_t;

/* What a lane step handed on: nothing, the step's record, or its cancel. */
enum lane_then { LANE_NOTHING, LANE_CARRY, LANE_CANCEL };

/* send_record's answer for a close the core answered ok itself. */
#define	CLOSED_AT_CORE	(-1)

extern erx_file_core_t *core;
/* The last step's answer to trigger the core's port. */
extern bool port;
extern word_state_t ledger[WORDS];
extern uint64_t words_next;
/* The lanes' ends the stand-in runtime has taken: a caller's end goes to the runtime, never to an owner. */
extern uint32_t caller_ends;
/* The server's slot the tail of the last reply a client read lies in. */
extern const uint8_t *reply_slot;

/* The core's calls, their effects as served_t or the port's trigger in *p. */
bool		serve_reply(uint32_t, erx_file_tag_t, uint16_t, const void *, size_t, const void *, size_t,
		    const uint64_t *, erx_file_reply_t *, uint8_t *, served_t *);
int		revoke(uint32_t, uint64_t, bool *);
bool		lane_down(uint64_t, bool *);
bool		owner_end(uint32_t, uint64_t *, uint32_t *, bool *);
bool		release_row(uint32_t, served_t *);
bool		take_next(erx_file_carry_t *);
enum lane_then	lane_stepped(uint64_t, uint32_t, erx_file_carry_t *);
uint32_t	node_make(uint32_t, uint64_t, uint64_t);
bool		step_mark(void);
uint32_t	edge(bool);

/* The ledger. */
uint64_t	give(void);
void		back(uint64_t);
void		freed(uint64_t);
void		words_start(void);
void		words_let_go(void);
void		all_back(void);

/* The core, owners and grants. */
void		core_shaped(const erx_file_shape_t *);
uint32_t	owner_shaped(const erx_file_owner_shape_t *);
uint32_t	owner_new(void);
uint64_t	grant_new(uint32_t, uint64_t, erx_file_rights_t, uint64_t, uint64_t);
uint32_t	grant_row(uint64_t);
void		holds_nothing(void);

/* A client domain's lane and its records. */
void		lane_up(edge_lane_t *, uint64_t);
void		lane_put(edge_lane_t *, const msg_t *, uint32_t);
uint32_t	entry_free(const edge_lane_t *);
int32_t		send_record(edge_lane_t *, const msg_t *, erx_file_carry_t *, uint32_t *);
int32_t		client_status(edge_lane_t *, uint32_t, erx_file_reply_t *);
bool		reaches(edge_lane_t *, const msg_t *, erx_file_carry_t *, uint32_t *, erx_file_reply_t *);
int32_t		at_core(edge_lane_t *, const msg_t *, erx_file_reply_t *);
erx_file_carry_t at_owner(edge_lane_t *, const msg_t *);
uint64_t	open_of(const erx_file_reply_t *);

/* The stand-in owner. */
void		owner_takes(const erx_file_carry_t *);
bool		answer_status(const erx_file_carry_t *, int32_t, served_t *);
bool		answer_made(const erx_file_carry_t *, uint32_t, bool, uint64_t, served_t *);
uint64_t	open_now(edge_lane_t *, place_t, uint8_t, int32_t *);
uint64_t	open_answered(edge_lane_t *, const msg_t *, uint32_t, bool);
int32_t		close_now(edge_lane_t *, uint64_t);
int32_t		call(edge_lane_t *, const msg_t *, int32_t, uint64_t *);
uint32_t	drain(void);

/* The owner's offers (file_serve_offers.c). */
extern uint64_t call_words, call_let_go;
extern uint8_t fill_page[ERX_FILE_FILL_PAGE];
/* Names "n00000" to "n02099", in erx_name_cmp order as their numbers are. */
#define	FILL_NAMES	2100
extern char name_text[FILL_NAMES][8];
extern erx_file_fill_name_t fill_names[FILL_NAMES];
extern bool fill_opens;
extern const erx_file_fill_name_t root_names[3];
extern uint64_t watched;

uint64_t	call_word(void);
void		place_answered(const erx_file_given_t *);
void		places_unanswered(const erx_file_offer_t *, const erx_file_given_t *);
void		fill_taken(const erx_file_fill_t *);
void		fills_not_taken_from(const erx_file_offer_t *, uint32_t);
void		fills_not_taken(const erx_file_offer_t *);
erx_file_fill_t	dir_fill(uint64_t, uint32_t, uint32_t);
erx_file_fill_t	file_fill(uint64_t, uint64_t, uint64_t, uint32_t);
void		fills_free(erx_file_offer_t *);
erx_file_effects_t offer_reply(const erx_file_carry_t *, int32_t, erx_file_given_t *, erx_file_offer_t *);
erx_file_effects_t offer_given(const erx_file_carry_t *, erx_file_offer_t *);
void		names_made(void);
owner_t		*owner_of(uint32_t);
node_row_t	*row_of(const owner_t *, uint64_t);
void		handed(edge_lane_t *, uint64_t, erx_file_carry_t *, uint32_t *);
msg_t		read_msg(uint64_t, uint64_t, uint32_t);
void		tree_filled(edge_lane_t *, uint64_t);
void		driver_published(void);

/* The modes, by the file that holds them. */
void	grants(void), bounded(void), words(void), outlives(void), exdev(void), later(void), moves(void),
	    generations(void);
void	lanes(void), labels(void), qids(void), lanecancel(void), takes(void), lanedown(void);
void	rows(void), table(void), triggers(void), release(void), nodewords(void), names(void);
void	owners(void), orphans(void), rings(void), ending(void), ownerlane(void), ownerend(void);
void	fills(void), meets(void), installs(void), refill(void);
void	answers(void), nonames(void), reportfirst(void);
void	model(void);

#endif /* !FILE_SERVE_DRIVER_H */
