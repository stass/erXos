%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_identity).
-moduledoc """
Whose session this runtime is: the principal's number and name, and the
session's own name, read from the session's start record
(docs/design-authority-ux.md, "Identity").

Where each comes from:

* the number is the runtime's `principal` variable, which the domain
  library sets when it plans the session (liberx/system/dom_core.c);
* the session's name is the runtime's node name before `@`, which the
  domain service makes as the principal's session prefix, an underscore
  and a number (erx_domain_core:session_prefix/3 and session_name/3):
  `root_1` for the system principal's first session, `alice_1` for a
  person's;
* the principal's name is that prefix, login/1: `root` for the system
  principal and the manifest's name for any other.

The shell keeps its variables in its own state and a program has an
environment of its own, so neither a shell variable nor a program's
`USER` or `LOGNAME` reaches what is read here. Erlang code the session
itself runs, its `erl` command among it, can change the runtime's
environment and so what `id` reports, but not what the session holds:
its grants were fixed when it started.

A domain that is not a session, which the domain library starts with no
`principal` variable, has no identity: `none`.
""".

-include("generated/erx_abi.hrl").

-export([session/0, of_start/2, login/1]).

-export_type([identity/0]).

-doc "A session's principal, by its number and name, and the session's own name.".
-type identity() :: #{number := pos_integer(), name := binary(), session := binary()}.

-doc "This runtime's identity, or `none` in a domain that is not a session.".
-spec session() -> {ok, identity()} | none.
session() ->
    of_start(os:getenv(binary_to_list(?ERX_PRINCIPAL_KEY_BYTES)), node()).

-doc """
The identity of a session whose `principal` variable is Number and whose
node is Node, or `none` when the variable is absent.
""".
-spec of_start(string() | false, node()) -> {ok, identity()} | none.
of_start(false, _Node) ->
    none;
of_start(Number, Node) ->
    {ok, #{number => list_to_integer(Number), name => login(Node), session => session_name(Node)}}.

-doc "The login name of the session whose node is Node: its session name's prefix.".
-spec login(node()) -> binary().
login(Node) ->
    [Prefix, _N] = string:split(session_name(Node), <<"_">>, trailing),
    Prefix.

session_name(Node) ->
    [Session, _Host] = string:split(atom_to_binary(Node), <<"@">>),
    Session.
