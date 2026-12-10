%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_file).
-moduledoc """
The owner's calls into its runtime's file core (docs/design-file-requests.md,
"The serving core"), each one step under the core's lock. In a session, the
core's port carries a program's record to the owner of its image's port as
`{erx_file_record, Port, Entry, Generation, Bytes}`, and the owner answers it
with reply/2, by the record's tag and through no port: a record is answered
whether or not its image still runs, so an image that ended with a record held
frees its index once that record's reply comes (docs/design-file-requests.md,
"A waiting record ends once").
""".

-export([reply/2]).

-nifs([reply_nif/4]).
-on_load(on_load/0).

-type tag() :: {Entry :: non_neg_integer(), Generation :: non_neg_integer()}.
-export_type([tag/0]).

-spec on_load() -> ok | {error, term()}.
on_load() ->
    erlang:load_nif(atom_to_list(?MODULE), #{}).

-doc """
Hands the core `Reply`, the bytes of the reply in the caller's form, to the
record tagged `Tag`, of operation `Op`: `ok` when the core took it, publishing it
into its image's reply cell and ringing the image's doorbell, or, when the image
has ended, finishing the record with nothing written; `{error, einval}` when the
core dropped it: no record of that tag and operation in flight, as after a reply
already taken, or a reply its record refuses, and, in a runtime with no file
core, every reply. A field outside its range fails the guard (`function_clause`).
""".
-spec reply(tag(), {non_neg_integer(), binary()}) -> ok | {error, einval}.
reply({Entry, Generation}, {Op, Reply})
  when is_integer(Entry), Entry >= 0, Entry =< 16#ffffffff, is_integer(Generation), Generation >= 0,
       Generation =< 16#ffffffffffffffff, is_integer(Op), Op >= 0, Op =< 16#ffff, is_binary(Reply) ->
    reply_nif(Entry, Generation, Op, Reply).

reply_nif(_Entry, _Generation, _Op, _Reply) ->
    erlang:nif_error(not_loaded).
