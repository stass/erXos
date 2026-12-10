/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The calls under erx_file (docs/design-file-requests.md, "The serving core"): the edge of
 * the owner's NIF calls into the runtime's file core, each one step under the core's lock.
 * In a session, reply/2 answers a record the core's port carried from a program's image, by
 * the record's tag and through no port, so a record is answered, and finished, whether or
 * not its image still runs (docs/design-file-requests.md, "A waiting record ends once").
 */

#define STATIC_ERLANG_NIF 1

#include "erl_nif.h"

#include "erx_file_thread.h"

/*
 * reply_nif(Entry, Generation, Op, Reply): the calling process's reply, Reply's bytes in the
 * caller's form, to the record tagged {Entry, Generation}, of operation Op, which only the
 * process the record was handed to answers. erx_file:reply/2 checked each field's range;
 * the core holds the reply to its record.
 */
static ERL_NIF_TERM
reply_nif(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
	unsigned int entry, op;
	ErlNifUInt64 generation;
	ErlNifBinary reply;
	ErlNifPid self;

	(void)argc;
	if (!enif_get_uint(env, argv[0], &entry) || !enif_get_uint64(env, argv[1], &generation) ||
	    !enif_get_uint(env, argv[2], &op) || op > UINT16_MAX || !enif_inspect_binary(env, argv[3], &reply))
		return (enif_make_badarg(env));
	if (enif_self(env, &self) == NULL ||
	    !erx_file_thread_reply((ErlDrvTermData)self.pid, entry, generation, (uint16_t)op, reply.data, reply.size))
		return (enif_make_tuple2(env, enif_make_atom(env, "error"), enif_make_atom(env, "einval")));
	return (enif_make_atom(env, "ok"));
}

static ErlNifFunc nif_funcs[] = {
	{ "reply_nif", 4, reply_nif, 0 },
};

ERL_NIF_INIT(erx_file, nif_funcs, NULL, NULL, NULL, NULL)
