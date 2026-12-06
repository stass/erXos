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
core's file records by their owner's domain
(docs/design-file-requests.md, "Crossings"): to an owner of its own
domain, the system domain's `/proc` among them, bare, tagged with the
record's reference, as erx_file_remote's put_record does; to one of
another domain, through the domain's sender, `erx_file_sender`. The two
routes' replies, `?ERX_FILE_MSG_REPLY` from its own domain and
`?ERX_FILE_MSG_ANSWER` from the sender, are the core's replies by that
reference; anything else the bridge receives is dropped. The sender's end
ends the bridge, whose records in flight there would get no reply.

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

-doc """
Starts a bridge for `Link`, the host link's process, and monitors it from the
caller. `Options` may set `trees`, the core's tree lookup, `local`, which
tells an owner of the bridge's own domain, and `pool`, for the tests.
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
    %% kernel_safe_sup starts the sender before any host-link session; with none
    %% the bridge ends at its first record for another domain.
    _ = [erlang:monitor(process, Sender, [{tag, sender_down}]) || Sender <- [whereis(erx_file_sender)], is_pid(Sender)],
    Local = maps:get(local, Options, fun(Owner) -> erx_dist:owner(Owner) =:= erx_dist:owner(self()) end),
    Clock = fun() -> {erlang:system_time(second), erlang:system_time(nanosecond) rem 1000000000} end,
    Bridge = erx_hostlink_9p:new((maps:with([pool], Options))#{trees => Trees, ref => fun make_ref/0,
                                                                clock => Clock}),
    loop(Link, Local, Bridge).

loop(Link, Local, Bridge) ->
    receive
        {files_in, Link, Bytes} when is_binary(Bytes) ->
            loop(Link, Local, step({host, Bytes}, Link, Local, Bridge));
        ?ERX_FILE_MSG_REPLY(Ref, Reply) when is_reference(Ref) ->
            loop(Link, Local, step({reply, Ref, Reply}, Link, Local, Bridge));
        ?ERX_FILE_MSG_ANSWER(Ref, Reply) when is_reference(Ref) ->
            loop(Link, Local, step({reply, Ref, Reply}, Link, Local, Bridge));
        {'DOWN', _Ref, process, Link, _Reason} ->
            exit(normal);
        {{owner_down, Owner}, _Ref, process, Owner, _Reason} ->
            loop(Link, Local, step({owner_down, Owner}, Link, Local, Bridge));
        {sender_down, _Ref, process, _Sender, Reason} ->
            exit({sender_down, Reason});
        _Other ->
            loop(Link, Local, Bridge)
    end.

step(Event, Link, Local, Bridge) ->
    {Bridge1, Effects} = erx_hostlink_9p:step(Event, Bridge),
    lists:foreach(fun(Effect) -> act(Effect, Link, Local) end, Effects),
    Bridge1.

act({host, Bytes}, Link, _Local) ->
    Link ! {files_out, self(), Bytes};
act({record, Owner, Ref, Record}, _Link, Local) ->
    case Local(Owner) of
        true -> Owner ! ?ERX_FILE_MSG_RECORD(self(), setelement(2, Record, Ref));
        false -> erx_file_sender ! ?ERX_FILE_MSG_SEND(self(), Ref, Owner, Record)
    end;
act({cancel, Owner, Ref}, _Link, Local) ->
    case Local(Owner) of
        true -> Owner ! ?ERX_FILE_MSG_RECORD(self(), {cancel, Ref});
        false -> erx_file_sender ! ?ERX_FILE_MSG_CANCEL(self(), Ref)
    end;
%% Only an owner of the bridge's own domain is watched: the sender answers eio
%% for an owner of another domain that ends, after any reply it already sent,
%% which a monitor of its own could overtake.
act({monitor, Owner}, _Link, Local) ->
    _ = [erlang:monitor(process, Owner, [{tag, {owner_down, Owner}}]) || Local(Owner)],
    ok.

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
