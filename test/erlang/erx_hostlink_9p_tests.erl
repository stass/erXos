%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_hostlink_9p_tests).
-moduledoc """
EUnit cases of the host link's 9P bridge (docs/design-file-requests.md, "The
bridge"): `erx_hostlink_9p`'s pure core, driven with 9P2000.L bytes as the
host sends them, over a stand-in owner, the owner core erx_fs_owner on the
stand-in tree erx_fs_owner_test_tree, whose records it answers as an owner
of the bridge's own domain does; or over a late owner, whose records the
case answers itself. The process cases run `erx_hostlink_files` over an
owner process of that core.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(TREE, erx_fs_owner_test_tree).
-define(NOFID, 16#ffffffff).
-define(MSIZE, 8192).
-define(RDONLY, 0).
-define(GRANT, 11).

%% A world: the bridge, the stand-in owner's core and its tree, the owner's pid
%% the bridge names, the host's replies in order, and, for a late owner, the
%% records and cancels it holds, oldest first, and the operation of every record
%% the bridge sent, oldest first.
-record(w, {bridge, owner, fs, pid, late = false, held = [], out = [], sent = []}).

world() -> world(#{}).

world(Options) ->
    Fs = ?TREE:new(),
    {ok, Root} = ?TREE:ino(Fs, []),
    Pid = spawn(fun() -> receive stop -> ok end end),
    {{ok, _, _}, Owner} = erx_fs_owner:grant(?GRANT, own, {ok, {element(1, Fs), Root}}, rw,
                                             erx_fs_owner:new(?TREE, spawn(fun() -> ok end))),
    Trees = fun(<<"t">>) -> {ok, {Pid, ?GRANT}, <<"t">>};
               (_) -> error
            end,
    Bridge = erx_hostlink_9p:new((maps:without([late], Options))#{trees => Trees, ref => fun make_ref/0,
                                                                   clock => fun() -> {7, 0} end}),
    #w{bridge = Bridge, owner = Owner, fs = Fs, pid = Pid, late = maps:get(late, Options, false)}.

%% A session of msize 8192 with fid 1 at the tree's root.
attached() -> attached(#{}).

attached(Options) ->
    W = host(1, {version, ?MSIZE, <<"9P2000.L">>}, world(Options)),
    W1 = host(2, {attach, 1, ?NOFID, <<"u">>, <<"t">>, 0}, W),
    {[{1, {ok, ?MSIZE, <<"9P2000.L">>}}, {2, {ok, _}}], W2} = replies(deliver(W1)),
    W2#w{late = W1#w.late}.

host(Tag, Request, W) ->
    step({host, erx_9p:encode(Tag, Request)}, W).

step(Event, #w{bridge = B} = W) ->
    {B1, Effects} = erx_hostlink_9p:step(Event, B),
    lists:foldl(fun effect/2, W#w{bridge = B1}, Effects).

effect({host, Bytes}, #w{out = Out} = W) ->
    {ok, Tag, {reply, _, Reply}} = erx_9p:decode(Bytes, ?MSIZE),
    W#w{out = Out ++ [{Tag, Reply}]};
effect({record, Pid, Ref, Record}, #w{pid = Pid, sent = Sent} = W) ->
    owner(setelement(2, Record, Ref), W#w{sent = Sent ++ [element(1, Record)]});
effect({cancel, Pid, Ref}, #w{pid = Pid} = W) ->
    owner({cancel, Ref}, W);
effect({monitor, Pid}, #w{pid = Pid} = W) ->
    W.

%% A record reaches the owner at once, or waits for deliver/1 at a late one.
owner(Term, #w{late = true, held = Held} = W) ->
    W#w{held = Held ++ [Term]};
owner(Term, #w{owner = O} = W) ->
    {Effects, O1} = erx_fs_owner:local_record(self(), Term, O),
    lists:foldl(fun({send_once, _, Tag, Reply}, Acc) -> step({reply, Tag, Reply}, Acc);
                   (_, Acc) -> Acc
                end, W#w{owner = O1}, Effects).

%% A late owner answers what it holds, in order, as the stand-in owner does.
deliver(#w{late = true, held = Held} = W) ->
    lists:foldl(fun owner/2, W#w{late = false, held = []}, Held);
deliver(W) ->
    W.

replies(#w{out = Out} = W) -> {Out, W#w{out = []}}.

%% One request's reply, with every record it sends answered.
call(Tag, Request, W) ->
    {[{Tag, Reply}], W1} = replies(host(Tag, Request, W)),
    {Reply, W1}.

opens(#w{owner = O}) -> maps:get(opens, erx_fs_owner:info(O)).

%% The record a late owner holds whose operation is Operation.
held(Operation, #w{held = Held}) ->
    [Record] = [R || R <- Held, element(1, R) =:= Operation],
    Record.

%%% The bridge's fids

%% Design, Tests, "The bridge's fids": a walked fid names its file, not its
%% path, so after a rename of the file its getattr answers the file.
a_walked_fid_names_its_file_across_a_rename_test() ->
    W = attached(),
    {{ok, [_, Qid]}, W1} = call(3, {walk, 1, 2, [<<"a">>, <<"f">>]}, W),
    {{ok, [_]}, W2} = call(4, {walk, 1, 3, [<<"a">>]}, W1),
    {ok, W3} = call(5, {renameat, 3, <<"f">>, 3, <<"g">>}, W2),
    {{ok, #{qid := Qid}}, _} = call(6, {getattr, 2, 16#7ff}, W3).

%% A rename of a fid moves its file and keeps the fid, so a remove of it then
%% removes the file under its new name.
a_rename_then_a_remove_of_a_fid_acts_on_its_new_name_test() ->
    W = attached(),
    {{ok, _}, W1} = call(3, {walk, 1, 2, [<<"a">>, <<"f">>]}, W),
    {{ok, _}, W2} = call(4, {walk, 1, 3, [<<"a">>]}, W1),
    {ok, W3} = call(5, {rename, 2, 3, <<"g">>}, W2),
    ?assertEqual(none, ?TREE:ino(W3#w.fs, [<<"a">>, <<"f">>])),
    ?assertMatch({ok, _}, ?TREE:ino(W3#w.fs, [<<"a">>, <<"g">>])),
    {ok, W4} = call(6, {remove, 2}, W3),
    ?assertEqual(none, ?TREE:ino(W4#w.fs, [<<"a">>, <<"g">>])),
    ?assertEqual({error, ebadf}, element(1, call(7, {getattr, 2, 1}, W4))).

%% A remove or a rename of a fid whose name another file took since acts on
%% neither: it answers enoent and the new file stays.
a_fid_whose_name_was_taken_moves_and_removes_nothing_test() ->
    W = attached(),
    {{ok, _}, W1} = call(3, {walk, 1, 2, [<<"a">>, <<"f">>]}, W),
    {{ok, _}, W2} = call(4, {walk, 1, 3, [<<"a">>]}, W1),
    {ok, W3} = call(5, {renameat, 3, <<"f">>, 3, <<"h">>}, W2),
    {{ok, _}, W4} = call(6, {walk, 1, 4, [<<"a">>]}, W3),
    {{ok, _, _}, W5} = call(7, {lcreate, 4, <<"f">>, ?RDONLY, 8#644, 0}, W4),
    ?assertEqual({error, enoent}, element(1, call(8, {rename, 2, 3, <<"k">>}, W5))),
    {{error, enoent}, W6} = call(9, {remove, 2}, W5),
    ?assertMatch({ok, _}, ?TREE:ino(W6#w.fs, [<<"a">>, <<"f">>])),
    ?assertMatch({ok, _}, ?TREE:ino(W6#w.fs, [<<"a">>, <<"h">>])),
    ?assertEqual(none, ?TREE:ino(W6#w.fs, [<<"a">>, <<"k">>])).

%% A walk that stops short answers the qids it walked and makes no fid; a clone
%% answers none; an lopen makes the fid name the opened file, whose old open
%% with no access is closed.
walks_clones_and_lopen_test() ->
    W = attached(),
    {{ok, [_]}, W1} = call(3, {walk, 1, 2, [<<"a">>, <<"nosuch">>]}, W),
    {{error, ebadf}, W2} = call(4, {getattr, 2, 1}, W1),
    {{ok, []}, W3} = call(5, {walk, 1, 2, []}, W2),
    {{ok, [_]}, W4} = call(6, {walk, 1, 3, [<<"top">>]}, W3),
    Opens = opens(W4),
    {{ok, _, Iounit}, W5} = call(7, {lopen, 3, ?RDONLY}, W4),
    ?assertEqual(?MSIZE - 24, Iounit),
    ?assertEqual(Opens, opens(W5)),
    ?assertMatch({{ok, <<"top">>}, _}, call(8, {read, 3, 0, 100}, W5)).

%% Design, Counting tests: a walk of three names, a mkdir and a getattr through the
%% bridge are one record each, and the bridge sends no getattr for a qid: a walk's
%% qids come from its open's reply, a mkdir's from its own.
a_walk_a_mkdir_and_a_getattr_are_one_record_each_test() ->
    {{ok, _}, W} = call(3, {mkdir, 1, <<"x">>, 8#755, 0}, attached()),
    {{ok, [_]}, W1} = call(4, {walk, 1, 2, [<<"x">>]}, W),
    {{ok, _}, W2} = call(5, {mkdir, 2, <<"y">>, 8#755, 0}, W1),
    Counted = fun(Tag, Request, Before) ->
                      {Reply, After} = call(Tag, Request, Before#w{sent = []}),
                      {Reply, After#w.sent, After}
              end,
    {{ok, [_, _]}, Walked, W3} = Counted(6, {walk, 1, 3, [<<"x">>, <<"y">>]}, W2),
    {{ok, [_, _, _]}, Walked3, W4} = Counted(7, {walk, 1, 4, [<<"x">>, <<"y">>, <<"z">>]},
                                             element(3, Counted(8, {mkdir, 3, <<"z">>, 8#755, 0}, W3))),
    {{ok, _}, Made, W5} = Counted(9, {mkdir, 4, <<"w">>, 8#755, 0}, W4),
    {{ok, #{}}, Got, _} = Counted(10, {getattr, 4, 16#7ff}, W5),
    ?assertEqual({[open], [open], [mkdir], [getattr]}, {Walked, Walked3, Made, Got}).

%% Every fid's open is closed at a version, which answers once nothing is in
%% flight; the version opens a new session.
nothing_is_held_after_a_version_test() ->
    W = attached(#{late => true}),
    W1 = deliver(host(3, {walk, 1, 2, [<<"a">>]}, W)),
    W2 = host(4, {walk, 1, 3, [<<"top">>]}, W1#w{late = true}),
    {[{3, {ok, _}}], W3} = replies(W2),
    W4 = host(5, {version, ?MSIZE, <<"9P2000.L">>}, W3),
    ?assertEqual({[], W4}, replies(W4)),
    {[{5, {ok, ?MSIZE, <<"9P2000.L">>}}], W5} = replies(deliver(W4)),
    ?assertEqual(0, opens(W5)),
    ?assertMatch(#{fids := 0, tags := 0, closing := 0}, erx_hostlink_9p:info(W5#w.bridge)).

%% A request on a fid whose walk is in flight waits for it, then goes.
a_request_on_a_fid_being_walked_waits_for_the_walk_test() ->
    W = attached(#{late => true}),
    W1 = host(4, {getattr, 2, 1}, host(3, {walk, 1, 2, [<<"top">>]}, W)),
    ?assertEqual([open], [element(1, R) || R <- W1#w.held]),
    {[{3, {ok, [_]}}, {4, {ok, _}}], _} = replies(deliver(W1)).

%% A clunk waits for every earlier call on its fid; the fid ends with it.
a_clunk_waits_for_the_calls_on_its_fid_test() ->
    W = attached(),
    {{ok, _}, W1} = call(3, {walk, 1, 2, [<<"top">>]}, W),
    {{ok, _, _}, W2} = call(4, {lopen, 2, ?RDONLY}, W1),
    W3 = host(6, {clunk, 2}, host(5, {read, 2, 0, 3}, W2#w{late = true})),
    ?assertEqual([read], [element(1, R) || R <- W3#w.held]),
    {[{5, {ok, <<"top">>}}, {6, ok}], _} = replies(deliver(W3)).

%% Bounds and refusals the bridge answers itself.
refusals_test() ->
    W = attached(#{pool => 2}),
    ?assertEqual({error, ebadf}, element(1, call(3, {walk, ?NOFID, 2, [<<"a">>]}, W))),
    ?assertEqual({error, enoent}, element(1, call(3, {attach, 5, ?NOFID, <<"u">>, <<"x">>, 0}, W))),
    {{ok, _}, W1} = call(3, {walk, 1, 2, [<<"a">>]}, W),
    ?assertEqual({error, emfile}, element(1, call(4, {walk, 1, 3, [<<"a">>]}, W1))),
    ?assertEqual({error, einval}, element(1, call(4, {walk, 1, 2, [<<"a">>]}, W1))),
    ?assertEqual({error, enotsup}, element(1, call(4, {xattrwalk, 1, 3, <<>>}, W1))).

%% An owner that ends fails its records in flight with eio and its fids go.
an_owner_that_ends_fails_its_records_test() ->
    W = attached(#{late => true}),
    W1 = step({owner_down, W#w.pid}, host(3, {walk, 1, 2, [<<"a">>]}, W)),
    {[{3, {error, eio}}], W2} = replies(W1),
    ?assertMatch(#{fids := 0}, erx_hostlink_9p:info(W2#w.bridge)).

%% A reply that fails its record's check reaches the host as eio.
a_reply_that_fails_its_check_is_eio_test() ->
    W = attached(#{late => true}),
    W1 = host(3, {statfs, 1}, W),
    [{statfs, Ref, _}] = W1#w.held,
    {[{3, {error, eio}}], _} = replies(step({reply, Ref, {ok, wrong}}, W1)).

%%% A flush

%% Design, Tests, "A flush": a flushed read gets its Rflush after the read's
%% own reply, never before, and the read's owner gets the cancel.
a_flushed_read_is_answered_before_its_rflush_test() ->
    W = attached(#{late => true}),
    W1 = host(4, {flush, 3}, host(3, {getattr, 1, 1}, W)),
    ?assertEqual({[], W1}, replies(W1)),
    Ref = element(2, held(getattr, W1)),
    ?assertEqual([{cancel, Ref}], [C || {cancel, _} = C <- W1#w.held]),
    {[{3, {error, eintr}}, {4, ok}], W2} = replies(step({reply, Ref, {error, eintr}}, W1)),
    %% A later request on the tag gets its own reply.
    {[{3, {ok, _}}], _} = replies(deliver(host(3, {statfs, 1}, W2#w{held = []}))).

%% A flush of a held request ends it with eintr at once, then Rflush; two
%% flushes of one request answer in the order they came.
a_flush_of_a_held_request_and_two_flushes_in_order_test() ->
    W = attached(#{late => true}),
    W1 = host(5, {flush, 4}, host(4, {getattr, 2, 1}, host(3, {walk, 1, 2, [<<"top">>]}, W))),
    {[{4, {error, eintr}}, {5, ok}], W2} = replies(W1),
    W3 = host(7, {flush, 3}, host(6, {flush, 3}, W2)),
    ?assertEqual({[], W3}, replies(W3)),
    {[{3, {ok, [_]}}, {6, ok}, {7, ok}], _} = replies(deliver(W3)).

%%% The process

%% The bridge process sends its records bare to an owner of its own domain,
%% under the record's reference, and a host reads what it walked to.
the_process_serves_a_host_test() ->
    {Bridge, Owner} = bridge(),
    {ok, ?MSIZE, <<"9P2000.L">>} = exchange(Bridge, 1, {version, ?MSIZE, <<"9P2000.L">>}),
    {ok, _} = exchange(Bridge, 2, {attach, 1, ?NOFID, <<"u">>, <<"t">>, 0}),
    {ok, [_, _]} = exchange(Bridge, 3, {walk, 1, 2, [<<"a">>, <<"f">>]}),
    {ok, _, _} = exchange(Bridge, 4, {lopen, 2, ?RDONLY}),
    ?assertEqual({ok, <<"hello">>}, exchange(Bridge, 5, {read, 2, 0, 100})),
    ended(Bridge, Owner).

%% A record its tree's keeper holds crosses the bridge: a read of a pipe is answered
%% when the keeper answers it, and a flush of one cancels it, whose keeper answers
%% eintr before the Rflush goes.
a_held_record_crosses_the_bridge_test() ->
    {Bridge, Owner} = bridge(),
    {ok, ?MSIZE, <<"9P2000.L">>} = exchange(Bridge, 1, {version, ?MSIZE, <<"9P2000.L">>}),
    {ok, _} = exchange(Bridge, 2, {attach, 1, ?NOFID, <<"u">>, <<"t">>, 0}),
    {ok, [_]} = exchange(Bridge, 3, {walk, 1, 2, [<<"p">>]}),
    {ok, _, _} = exchange(Bridge, 4, {lopen, 2, ?RDONLY}),
    Bridge ! {files_in, self(), erx_9p:encode(5, {read, 2, 0, 100})},
    Alias = receive {held, A, {read, _, 100}} -> A after 5000 -> erlang:error(not_held) end,
    receive {files_out, Bridge, Early} -> erlang:error({answered_before_its_keeper, Early}) after 50 -> ok end,
    Owner ! {keeper, Alias, {ok, <<"late">>}},
    ?assertEqual({5, {ok, <<"late">>}}, host_reply(Bridge)),
    Bridge ! {files_in, self(), erx_9p:encode(6, {read, 2, 0, 100})},
    Held = receive {held, H, {read, _, 100}} -> H after 5000 -> erlang:error(not_held) end,
    Bridge ! {files_in, self(), erx_9p:encode(7, {flush, 6})},
    receive {flushed, Held} -> Owner ! {keeper, Held, {error, eintr}} after 5000 -> erlang:error(not_flushed) end,
    ?assertEqual({6, {error, eintr}}, host_reply(Bridge)),
    ?assertEqual({7, ok}, host_reply(Bridge)),
    ended(Bridge, Owner).

%% A bridge over an owner process of the stand-in tree, whose keeper's waits the
%% case plays: each wait is told to the case as {held, Alias, Request} and each
%% flush of one as {flushed, Alias}, and {keeper, Alias, Answer} answers it.
bridge() ->
    Case = self(),
    Owner = spawn_link(fun() -> owner_loop(Case, element(3, world())) end),
    Trees = fun(<<"t">>) -> {ok, {Owner, ?GRANT}, <<"t">>}; (_) -> error end,
    {Bridge, _} = erx_hostlink_files:start(self(), #{trees => Trees}),
    {Bridge, Owner}.

ended(Bridge, Owner) ->
    exit(Bridge, kill),
    unlink(Owner),
    exit(Owner, kill).

owner_loop(Case, O) ->
    receive
        ?ERX_FILE_MSG_RECORD(From, Term) ->
            {Effects, O1} = erx_fs_owner:local_record(From, Term, O),
            owner_loop(Case, lists:foldl(fun(E, Acc) -> owner_effect(Case, E, Acc) end, O1, Effects));
        {keeper, Alias, Answer} ->
            {Effects, O1} = erx_fs_owner:answered(Alias, Answer, O),
            owner_loop(Case, lists:foldl(fun(E, Acc) -> owner_effect(Case, E, Acc) end, O1, Effects));
        _ ->
            owner_loop(Case, O)
    end.

owner_effect(_, {send_once, To, Tag, Reply}, O) ->
    To ! ?ERX_FILE_MSG_REPLY(Tag, Reply),
    O;
owner_effect(_, {send, Domain, Replies}, O) ->
    [To ! ?ERX_FILE_MSG_REPLY(Tag, Reply) || {To, Tag, Reply} <- Replies],
    erx_fs_owner:sent(Domain, length(Replies), O);
owner_effect(Case, {wait, Domain, Tag, _Keeper, Request}, O) ->
    Alias = make_ref(),
    Case ! {held, Alias, Request},
    erx_fs_owner:waiting(Domain, Tag, Alias, O);
owner_effect(Case, {flush, _Keeper, Alias}, O) ->
    Case ! {flushed, Alias},
    O;
owner_effect(_, _, O) ->
    O.

exchange(Bridge, Tag, Request) ->
    Bridge ! {files_in, self(), erx_9p:encode(Tag, Request)},
    {Tag, Reply} = host_reply(Bridge),
    Reply.

host_reply(Bridge) ->
    receive
        {files_out, Bridge, Bytes} ->
            {ok, Tag, {reply, _, Reply}} = erx_9p:decode(Bytes, ?MSIZE),
            {Tag, Reply}
    after 5000 ->
        erlang:error(no_answer)
    end.

%%% The trees the host may reach

a_development_build_serves_the_designs_trees_test() ->
    ?assertEqual([<<"proc">>, <<"data">>], erx_hostlink_files:default_trees(true)).

%% A manifest's development flag marks a development build, a partial boot's too.
the_development_flag_marks_a_development_build_test() ->
    ?assert(erx_build:development_flag(?ERX_MANIFEST_DEVELOPMENT)),
    ?assert(erx_build:development_flag(?ERX_MANIFEST_DEVELOPMENT bor ?ERX_MANIFEST_PARTIAL_BOOT)),
    ?assertNot(erx_build:development_flag(?ERX_MANIFEST_MODE_RELEASE)).

%% A manifest that cannot be read, or does not parse, is no development build's
%% (erx_build:development/1), so the build serves no tree.
a_release_build_or_an_unread_manifest_serves_none_test() ->
    ?assertEqual([], erx_hostlink_files:default_trees(false)),
    ?assertNot(erx_build:development({error, enoent})),
    ?assertNot(erx_build:development({ok, <<"not a manifest">>})).

%% The configuration's list of trees is atoms; any other entry, or a value that is no
%% list, refuses the configuration with that entry named, line-escaped, rather than
%% serving fewer trees than it meant.
configured_trees_test() ->
    Old = application:get_env(erx_uart, files_trees),
    try
        ?assertEqual({ok, [<<"proc">>, <<"data">>]}, configured_trees([proc, data])),
        ?assertEqual({ok, []}, configured_trees([])),
        ?assertEqual({error, {files_trees, <<"\"data\"">>}}, configured_trees([proc, "data"])),
        ?assertEqual({error, {files_trees, <<"proc">>}}, configured_trees(proc)),
        ?assertEqual({error, {files_trees, <<"tail">>}}, configured_trees([proc | tail])),
        {error, {files_trees, Named}} = configured_trees([proc, <<"x", 16#202E/utf8, "\n">>]),
        ?assertEqual(nomatch, binary:match(Named, [<<16#202E/utf8>>, <<"\n">>]))
    after
        case Old of
            {ok, Value} -> application:set_env(erx_uart, files_trees, Value);
            undefined -> application:unset_env(erx_uart, files_trees)
        end
    end.

configured_trees(Value) ->
    application:set_env(erx_uart, files_trees, Value),
    erx_hostlink_files:configured_trees().


tree_grant_selects_by_point_test() ->
    [Data, Packages, Deep, Sub] = [list_to_pid("<0.1." ++ integer_to_list(N) ++ ">") || N <- [1, 2, 3, 4]],
    Table = [#{point => [<<"packages">>], provider => {grant, Packages, <<"data">>}, root => []},
             #{point => [<<"data">>], provider => {grant, Data, <<"data">>}, root => []},
             #{point => [<<"a">>, <<"proc">>], provider => {grant, Deep, <<"proc">>}, root => []},
             #{point => [<<"proc">>], provider => {grant, Sub, <<"proc">>}, root => [<<"x">>]}],
    Names = [<<"data">>, <<"packages">>, <<"proc">>],
    ?assertEqual({ok, Data, <<"data">>}, erx_hostlink_files:tree_grant(<<"data">>, Names, Table)),
    ?assertEqual({ok, Packages, <<"data">>}, erx_hostlink_files:tree_grant(<<"packages">>, Names, Table)),
    ?assertEqual(error, erx_hostlink_files:tree_grant(<<"proc">>, Names, Table)),
    ?assertEqual(error, erx_hostlink_files:tree_grant(<<"packages">>, [<<"data">>], Table)).
