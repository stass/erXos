/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A core's servers: the client's side of record lanes
 * (docs/design-file-requests.md, "Record lanes", "Admission" and
 * "Waiting").  A record for another domain goes to that domain's serving
 * core over the pair of lanes the connection has, on an entry of one of the
 * domain's two pools there, which are the lane's positions: work entries for
 * what an owner answers within its own work, wait entries for what waits on
 * another party.  This core is the one point of its domain that keeps both
 * pools, so no caller has a count of its own: a record that finds its pool
 * taken waits here, in the order it came, and is sent when a reply frees an
 * entry, and none is refused for a pool.
 *
 * Everything the server writes is untrusted, and is read only through the
 * lane's client end (erx_file_lane_reply), which loads each word once for
 * each decision and takes a reply only for the record in flight at its entry,
 * held to it, and the core's own state alone names the image, slot and
 * record a reply reaches.  A record keeps its entry until its reply: a cancel frees
 * none, so a cancelled record holds its entry until its owner answers it,
 * and an owner's end at the server reaches this core as its EIO replies.
 * No deadline is armed here.
 */

#include <stdbool.h>
#include <stdint.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"

static server_t *
live_server(erx_file_core_t *c, uint32_t server)
{
	return (server < c->servers && c->server[server].live ? &c->server[server] : NULL);
}

bool
erx_file_server_up(erx_file_core_t *c, erx_file_lane_client_t *end, uint64_t domain, uint32_t *server)
{
	uint32_t free = SERVER_NONE;
	server_t *sv;

	for (uint32_t i = 0; i < c->servers; i++) {
		if (c->server[i].live && c->server[i].domain == domain)
			return (false);
		if (!c->server[i].live && free == SERVER_NONE)
			free = i;
	}
	if (free == SERVER_NONE || end == NULL)
		return (false);
	sv = &c->server[free];
	*sv = (server_t){ .live = true, .domain = domain, .end = end,
	    .wait_head = { FLIGHT_NONE, FLIGHT_NONE }, .wait_tail = { FLIGHT_NONE, FLIGHT_NONE } };
	for (uint32_t i = 0; i < ERX_FILE_LANE_POSITIONS; i++)
		sv->flight[i] = FLIGHT_NONE;
	*server = free;
	return (true);
}

/* A free entry of pool p, or POSITION_NONE: a retired entry is never free, so a pool shrinks by it. */
static uint32_t
entry_free(const server_t *sv, pool_t p)
{
	for (uint32_t i = p * ERX_FILE_RECORDS; i < (p + 1) * ERX_FILE_RECORDS; i++)
		if (sv->flight[i] == FLIGHT_NONE && erx_file_lane_free(sv->end, i))
			return (i);
	return (POSITION_NONE);
}

/* The data slot of the image request slot whose record is in flight at f. */
static uint8_t *
image_slot(erx_file_core_t *c, const flight_t *f)
{
	return (c->image[f->image].area.slots + (size_t)f->slot * ERX_PROG_DATA_SLOT_BYTES);
}

/*
 * Sends the record in flight at e on entry i of the server: its checked
 * copies from its room, the bytes nothing checks copied once from its
 * caller's data slot, which the program may rewrite meanwhile and which a
 * record sent again after held is copied from again.
 */
static void
send(erx_file_core_t *c, uint32_t server, uint32_t e, uint32_t i)
{
	server_t *sv = &c->server[server];
	flight_t *f = &c->flight[e];
	erx_file_record_t r = f->record;

	r.tail.copy = c->room[f->place].copy;
	/* Never false: the entry is free, the record of the owner's form and decoded against a slot's bound. */
	(void)erx_file_lane_send(sv->end, i, &r, image_slot(c, f));
	sv->flight[i] = e;
	f->position = i;
	c->bells |= UINT64_C(1) << server;
}

/* The record at e joins the end of pool p's wait list, so a pool is taken in the order records came. */
static void
wait_append(erx_file_core_t *c, server_t *sv, uint32_t e, pool_t p)
{
	flight_t *f = &c->flight[e];

	f->position = POSITION_NONE;
	f->next = FLIGHT_NONE;
	if (sv->wait_tail[p] == FLIGHT_NONE)
		sv->wait_head[p] = e;
	else
		c->flight[sv->wait_tail[p]].next = e;
	sv->wait_tail[p] = e;
}

static void	admit_waiting(erx_file_core_t *, uint32_t server, pool_t);

/* The record at e waits behind every record waiting for an entry of pool p, and what can go goes. */
static void
admit(erx_file_core_t *c, uint32_t server, uint32_t e, pool_t p)
{
	wait_append(c, &c->server[server], e, p);
	admit_waiting(c, server, p);
}

/* Sends what waits in pool p, in order, on the entries free. */
static void
admit_waiting(erx_file_core_t *c, uint32_t server, pool_t p)
{
	server_t *sv = &c->server[server];
	uint32_t i;

	while (sv->wait_head[p] != FLIGHT_NONE && (i = entry_free(sv, p)) != POSITION_NONE) {
		uint32_t e = sv->wait_head[p];

		sv->wait_head[p] = c->flight[e].next;
		if (sv->wait_head[p] == FLIGHT_NONE)
			sv->wait_tail[p] = FLIGHT_NONE;
		c->flight[e].next = FLIGHT_NONE;
		send(c, server, e, i);
	}
}

/* Takes the record at e, waiting in one of the server's pools, out of its list. */
static void
unwait(erx_file_core_t *c, server_t *sv, uint32_t e)
{
	for (int p = 0; p < POOLS; p++) {
		uint32_t prev = FLIGHT_NONE;

		for (uint32_t k = sv->wait_head[p]; k != FLIGHT_NONE; prev = k, k = c->flight[k].next) {
			if (k != e)
				continue;
			if (prev == FLIGHT_NONE)
				sv->wait_head[p] = c->flight[e].next;
			else
				c->flight[prev].next = c->flight[e].next;
			if (sv->wait_tail[p] == e)
				sv->wait_tail[p] = prev;
			c->flight[e].next = FLIGHT_NONE;
			return;
		}
	}
}

static done_t
server_run(erx_file_core_t *c, uint64_t label, uint8_t index, uint32_t number, uint32_t server,
    const erx_file_record_t *r)
{
	image_t *im = erx_file_live_image(c, label);
	uint32_t image, e = c->free_flight;
	flight_t *f;
	slot_t *s;

	if (im == NULL || index >= im->area.nslots || im->slot[index].state == SLOT_WAITING ||
	    live_server(c, server) == NULL || r->form != ERX_FILE_OWNER || r->tail.len > ERX_PROG_DATA_SLOT_BYTES ||
	    e == FLIGHT_NONE)
		return ((done_t){ .ok = false });
	image = (uint32_t)(im - c->image);
	s = &im->slot[index];
	f = erx_file_flight_take(c, FLIGHT_IMAGE, erx_file_image_place(c, image, index));
	f->owner = ERX_FILE_OWNER_NONE;
	f->image = image;
	f->slot = index;
	f->server = server;
	f->record = *r;
	f->record.tail.copy = NULL;
	*s = (slot_t){ .state = SLOT_WAITING, .number = number, .entry = e };
	/* A lock that asks to wait takes a wait entry, which record locks decide; every other record a work entry. */
	admit(c, server, e, POOL_WORK);
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_server_run(erx_file_core_t *c, uint64_t label, uint8_t slot, uint32_t number, uint32_t server,
    const erx_file_record_t *r)
{
	return (erx_file_leave(c, server_run(c, label, slot, number, server, r)));
}

/* The record at e, on an entry, gets its cancel: its odd word, once. */
static void
cancel_sent(erx_file_core_t *c, const flight_t *f)
{
	if (erx_file_lane_cancel(c->server[f->server].end, f->position))
		c->bells |= UINT64_C(1) << f->server;
}

void
erx_file_server_cancel(erx_file_core_t *c, uint32_t e)
{
	const flight_t *f = &c->flight[e];

	/* A record still waiting in the core is a lock, whose cancel record locks decide. */
	if (f->position != POSITION_NONE && f->position >= ERX_FILE_RECORDS)
		cancel_sent(c, f);
}

bool
erx_file_server_end(erx_file_core_t *c, uint32_t e)
{
	const flight_t *f = &c->flight[e];

	if (f->position != POSITION_NONE) {
		cancel_sent(c, f);
		return (false);
	}
	unwait(c, &c->server[f->server], e);
	erx_file_flight_finish(c, e);
	return (true);
}

/*
 * The reply on entry i, taken: a held record waits for a wait entry, unless
 * its caller ended, since nothing of it has begun; any other reply is its
 * caller's, published, or let go with its detached record.
 */
static void
replied(erx_file_core_t *c, uint32_t server, uint32_t i, const erx_file_reply_t *out, const void *slot,
    uint64_t *ring, uint32_t *nring)
{
	server_t *sv = &c->server[server];
	uint32_t e = sv->flight[i];
	flight_t *f = &c->flight[e];

	sv->flight[i] = FLIGHT_NONE;
	f->position = POSITION_NONE;
	if (out->status == ERX_FILE_STATUS_HELD && f->attached)
		wait_append(c, sv, e, POOL_WAIT);
	else if (f->attached)
		erx_file_ring_once(ring, nring, erx_file_image_reply(c, e, out, slot));
	else
		erx_file_flight_finish(c, e);
}

static done_t
server_look(erx_file_core_t *c, uint32_t server, uint64_t *ring, uint32_t *nring)
{
	server_t *sv = live_server(c, server);

	*nring = 0;
	if (sv == NULL)
		return ((done_t){ .ok = false });
	for (uint32_t i = 0; i < ERX_FILE_LANE_POSITIONS; i++) {
		uint32_t e = sv->flight[i];
		erx_file_record_t r;
		erx_file_reply_t out;
		const void *slot;

		if (e == FLIGHT_NONE)
			continue;
		/* The reply is held to the record as decoded, its copies in its room. */
		r = c->flight[e].record;
		r.tail.copy = c->room[c->flight[e].place].copy;
		if (erx_file_lane_reply(sv->end, i, &r, &slot, c->answer_copy, &out) == ERX_FILE_LANE_REPLIED)
			replied(c, server, i, &out, slot, ring, nring);
	}
	admit_waiting(c, server, POOL_WORK);
	admit_waiting(c, server, POOL_WAIT);
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_server_look(erx_file_core_t *c, uint32_t server, uint64_t *ring, uint32_t *nring)
{
	return (erx_file_leave(c, server_look(c, server, ring, nring)));
}

/* The record at e, of the ended server, answers EIO, or goes with its detached caller. */
static void
answer_eio(erx_file_core_t *c, uint32_t e, uint64_t *ring, uint32_t *nring)
{
	if (c->flight[e].attached)
		erx_file_ring_once(ring, nring, erx_file_image_status(c, e, ERX_FILE_EIO));
	else
		erx_file_flight_finish(c, e);
}

static done_t
server_down(erx_file_core_t *c, uint32_t server, uint64_t *ring, uint32_t *nring)
{
	server_t *sv = live_server(c, server);

	*nring = 0;
	if (sv == NULL)
		return ((done_t){ .ok = false });
	for (uint32_t i = 0; i < ERX_FILE_LANE_POSITIONS; i++)
		if (sv->flight[i] != FLIGHT_NONE)
			answer_eio(c, sv->flight[i], ring, nring);
	for (int p = 0; p < POOLS; p++)
		for (uint32_t e = sv->wait_head[p], next; e != FLIGHT_NONE; e = next) {
			next = c->flight[e].next;
			answer_eio(c, e, ring, nring);
		}
	*sv = (server_t){ .live = false };
	c->bells &= ~(UINT64_C(1) << server);
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_server_down(erx_file_core_t *c, uint32_t server, uint64_t *ring, uint32_t *nring)
{
	return (erx_file_leave(c, server_down(c, server, ring, nring)));
}
