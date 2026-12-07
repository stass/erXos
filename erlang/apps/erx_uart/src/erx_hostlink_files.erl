%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_hostlink_files).
-moduledoc """
The host link's 9P bridge process (docs/design-live.md, "Files between the
host and the machine"): the effects around `erx_hostlink_9p`'s pure core.

`erx_hostlink` starts one bridge for each host-link session and ends it with
the session, so the files stream's 9P session lives exactly as long as the
host-link session it rides in. Its records' opens are its own, so its end,
at a session's end or at any failure, closes them: an owner of its own
domain closes them at its monitor of the bridge, and the sender closes
those at other domains (docs/design-file-requests.md, "Crossings"); a
replaced session leaves nothing open on the machine. It ends too when
`erx_hostlink` does.

It takes the files stream's bodies as `{files_in, Link, Bytes}` and hands
the core's host messages back as `{files_out, Bridge, Bytes}`. It sends the
core's file records and cancels as every Erlang caller does, by
`erx_file_remote:put_record/2` and `cancel/1`, which route each by its
owner's domain (docs/design-file-requests.md, "Crossings"), and tells
each record's answer from its other messages by `answered/2`, which
holds an own-domain owner's reply to its record and answers `eio` at the
owner's or the sender's end; the core takes it as the reply to the
reference it sent the record under. Anything else the bridge receives is
dropped. The sender's end ends the bridge, whose opens at other domains
it closed. The core still watches each owner of its own domain for the
fids at it, so a record in flight at an owner that ends is failed twice,
by the core and by its own pending's end, and the second is counted as a
stray reply.

Which trees the host may reach is the host-link configuration's:
`files_trees` in `erx_uart`'s environment, a list of atoms, when it sets
one, and otherwise the build's (`default_trees/1`): `proc` and `data` in a
development build, none in a release build, as erx_build:development/0
tells them apart, a manifest that cannot be read counting as a release
build's. Each name is found among the system domain's namespace entries as
the grant mounted whole at the top-level point of that name, whose root the
attach opens (`tree_grant/3`).
""".

-export([start/2, tree_grant/3, configured_trees/0, default_trees/1]).
-export([init/2]).

-include("generated/erx_abi.hrl").

%% The bridge's heap: its tables are bounded by the pool, 256 fids, and 64
%% slots, and a message it holds by the stream's msize.
-define(MAX_HEAP_WORDS, 1048576).

%% The bridge's process: the host link's process, the core, and each record in
%% flight by the reference the core sent it under, as erx_file_remote sent it.
-record(shell, {link :: pid(),
                bridge :: erx_hostlink_9p:bridge(),
                pending = #{} :: #{reference() => erx_file_remote:pending()}}).

-doc """
Starts a bridge for `Link`, the host link's process, and monitors it from the
caller. `Options` may set `trees`, the core's tree lookup, and `pool`, for
the tests.
""".
-spec start(pid(), map()) -> {pid(), reference()}.
start(Link, Options) ->
    Heap = #{size => ?MAX_HEAP_WORDS, kill => true, include_shared_binaries => true},
    spawn_opt(?MODULE, init, [Link, Options], [monitor, {max_heap_size, Heap}]).

-doc false.
-spec init(pid(), map()) -> no_return().
init(Link, Options) ->
    _ = erlang:monitor(process, Link),
    Trees = case Options of
                #{trees := Given} ->
                    Given;
                #{} ->
                    %% A refused configuration ends the bridge with the reason, which
                    %% names the bad entry, and the files stream has no bridge.
                    Names = case configured_trees() of
                                {ok, Configured} -> Configured;
                                {error, Reason} -> error(Reason)
                            end,
                    fun(Aname) -> tree_grant(Aname, Names, prim_file:erx_table()) end
            end,
    %% kernel_sup starts the sender before any host-link session; with none a
    %% record for another domain is answered eio.
    _ = [erlang:monitor(process, Sender, [{tag, sender_down}]) || Sender <- [whereis(erx_file_sender)], is_pid(Sender)],
    Clock = fun() -> {erlang:system_time(second), erlang:system_time(nanosecond) rem 1000000000} end,
    Bridge = erx_hostlink_9p:new((maps:with([pool], Options))#{trees => Trees, ref => fun make_ref/0,
                                                                clock => Clock}),
    loop(#shell{link = Link, bridge = Bridge}).

loop(#shell{link = Link} = S) ->
    receive
        {files_in, Link, Bytes} when is_binary(Bytes) ->
            loop(step({host, Bytes}, S));
        {'DOWN', _Ref, process, Link, _Reason} ->
            exit(normal);
        {{owner_down, Owner}, _Ref, process, Owner, _Reason} ->
            loop(step({owner_down, Owner}, S));
        {sender_down, _Ref, process, _Sender, Reason} ->
            exit({sender_down, Reason});
        Message ->
            loop(answer(Message, S))
    end.

%% The record a message answers, among the records and closes in flight, is told by
%% erx_file_remote.
answer(Message, #shell{pending = Pending} = S) ->
    Answers = [{Ref, Answer} || Ref := Sent <- Pending,
                                {answer, Answer} <- [erx_file_remote:answered(Message, Sent)]],
    case Answers of
        [{Ref, Answer} | _] -> step({reply, Ref, Answer}, S#shell{pending = maps:remove(Ref, Pending)});
        [] -> S
    end.

step(Event, #shell{bridge = Bridge} = S) ->
    {Bridge1, Effects} = erx_hostlink_9p:step(Event, Bridge),
    lists:foldl(fun act/2, S#shell{bridge = Bridge1}, Effects).

act({host, Bytes}, #shell{link = Link} = S) ->
    Link ! {files_out, self(), Bytes},
    S;
%% A record the domain cannot send, to another domain while it runs no sender, is
%% answered eio at once.
act({record, Owner, Ref, Record}, #shell{pending = Pending} = S) ->
    case erx_file_remote:put_record(Owner, Record) of
        {ok, Sent} -> S#shell{pending = Pending#{Ref => Sent}};
        {error, eio} -> step({reply, Ref, {error, eio}}, S)
    end;
act({cancel, _Owner, Ref}, #shell{pending = Pending} = S) ->
    ok = erx_file_remote:cancel(map_get(Ref, Pending)),
    S;
%% Only an owner of the bridge's own domain is watched: the sender answers eio
%% for an owner of another domain that ends, after any reply it already sent,
%% which a monitor of its own could overtake.
act({monitor, Owner}, S) ->
    _ = [erlang:monitor(process, Owner, [{tag, {owner_down, Owner}}]) || erx_dist:owner(Owner) =:= erx_dist:owner(self())],
    S.

-doc """
The grant `Aname` names when it is one of `Names` and the namespace `Table`
mounts a whole grant at the top-level point `Aname`, as an `erx_ns` entry
`{grant, Pid, Tree}` with root `[]`, and the tree `Tree` that grant answers,
which the relayed attach names: several grants may answer one tree, so the
point, not the tree, selects the grant; `error` otherwise. Pure, for the tests.
""".
-spec tree_grant(binary(), [binary()], erx_ns:table()) -> {ok, erx_fs_grants:address(), binary()} | error.
tree_grant(Aname, Names, Table) ->
    Mounted = [{Pid, Tree} || #{point := [Point], provider := {grant, Pid, Tree}, root := []} <- Table,
                              Point =:= Aname],
    case {lists:member(Aname, Names), Mounted} of
        {true, [{Pid, Tree} | _]} -> {ok, Pid, Tree};
        _ -> error
    end.

-doc """
The trees the host may reach, as the names attach's Aname takes: those the
host link's configuration lists, a list of atoms, or the build's when it
lists none. A configuration that is not a list of atoms is refused with
`{files_trees, Text}`, `Text` the first entry that is no atom, or the tail
or value that is no list, as written and line-escaped.
""".
-spec configured_trees() -> {ok, [binary()]} | {error, {files_trees, binary()}}.
configured_trees() ->
    case application:get_env(erx_uart, files_trees) of
        {ok, Names} ->
            tree_names(Names, []);
        undefined ->
            {ok, default_trees(erx_build:development())}
    end.

tree_names([], Acc) ->
    {ok, lists:reverse(Acc)};
tree_names([Name | Rest], Acc) when is_atom(Name) ->
    tree_names(Rest, [atom_to_binary(Name) | Acc]);
tree_names([Bad | _], _Acc) ->
    refused(Bad);
tree_names(Bad, _Acc) ->
    refused(Bad).

refused(Bad) ->
    {error, {files_trees, erx_text:escape_line(io_lib:format("~tP", [Bad, 12]))}}.

-doc """
The trees a build serves when its configuration lists none: `proc` and
`data` in a development build, and none in any other, a release build or
one whose manifest cannot be read (docs/design-live.md, "Files between the
host and the machine"). Pure, for the tests.
""".
-spec default_trees(boolean()) -> [binary()].
default_trees(true) ->
    [<<"proc">>, <<"data">>];
default_trees(false) ->
    [].
