%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_mint_tests).
-moduledoc """
EUnit for erx_fs_mint, the mint of a configured domain's files service, on stock's
emulator: which messages it takes as mint requests, the erx_fs options a facet row's
limits give a grant, and the grants it makes, each a row of the one erx_fs owner of a
test tree (erx_fs_test_tree) under the mint's grants supervisor. This module stands in for the
export table (export/3), as test/erlang/erx_net_grant_tests.erl does for the network
mint, and a port stands in for this domain's connection to the grantee, which
erx_connections' stand-in answers. A grant's
answers go to aliases of another domain's node, which stock cannot reach, so the tests
read them from a trace of the owner's calls of erlang:send/2.
""".

-include_lib("eunit/include/eunit.hrl").

-export([export/3]).

-define(SYSTEM, 1).
-define(GRANTEE, 5).
-define(THIRD, 9).
-define(PRINCIPAL, <<"alpha">>).
-define(WAIT, 5000).
-define(VERSION, <<"9P2000.L">>).
-define(O_WRONLY, 1).

%% Mint requests -------------------------------------------------------------

%% Only a mint request in the system domain's envelope, for this service, is granted.
only_the_system_domains_mint_request_is_granted_test() ->
    Request = {erx_facet_mint, 7, data, ?GRANTEE, <<"user">>, #{in_flight => 16}},
    ?assertEqual({grant, 7, ?GRANTEE, <<"user">>, #{in_flight => 16}},
                 erx_fs_mint:mint_request(?SYSTEM, data, {erx_origin, ?SYSTEM, Request})),
    Dropped = [Request,
               {erx_origin, ?GRANTEE, Request},
               {erx_origin, ?SYSTEM, {erx_origin, ?SYSTEM, Request}},
               {erx_origin, ?SYSTEM, setelement(3, Request, net)},
               {erx_origin, ?SYSTEM, setelement(2, Request, 0)},
               {erx_origin, ?SYSTEM, setelement(4, Request, 0)},
               {erx_origin, ?SYSTEM, setelement(5, Request, [])}],
    [?assertEqual(unknown, erx_fs_mint:mint_request(?SYSTEM, data, Message)) || Message <- Dropped].

%% Grant options -------------------------------------------------------------

%% A row's limits become the grant's bounds, capped at erx_fs_grant's, and its rights the
%% grant's, rw where it states none, and its tree the grant's root, the tree's own where
%% it states none; a row below 9P's least message size, with a bound that is not
%% positive, with rights other than ro, rw and rx, or with a tree that is no member of
%% files_tree, is refused.
grant_options_test() ->
    ?assertEqual({ok, #{rights => rw, in_flight => 64, msize => 65560}}, erx_fs_grants:grant_options(#{})),
    ?assertEqual({ok, #{rights => rw, in_flight => 16, msize => 65560, max_heap_size => 262144}},
                 erx_fs_grants:grant_options(#{in_flight => 16, max_request => 65560,
                                              max_heap_size => 262144, reductions => 100})),
    ?assertEqual({ok, #{rights => rw, in_flight => 64, msize => 65560}},
                 erx_fs_grants:grant_options(#{in_flight => 1000, max_request => 131072})),
    ?assertEqual({ok, #{rights => rw, in_flight => 1, msize => 4096}},
                 erx_fs_grants:grant_options(#{in_flight => 1, max_request => 4096})),
    [?assertEqual({ok, #{rights => Rights, in_flight => 64, msize => 65560}},
                  erx_fs_grants:grant_options(#{rights => Rights})) || Rights <- [ro, rw, rx]],
    [?assertEqual({ok, #{rights => rx, tree => Tree, in_flight => 64, msize => 65560}},
                  erx_fs_grants:grant_options(#{rights => rx, tree => Tree})) || Tree <- [apps, installed]],
    [?assertEqual({error, einval}, erx_fs_grants:grant_options(Limits))
     || Limits <- [#{max_request => 4095}, #{in_flight => 0}, #{max_heap_size => 0}, #{max_heap_size => 100},
                   #{in_flight => many}, #{max_request => -1}, #{max_heap_size => big},
                   #{rights => rwx}, #{rights => <<"ro">>}, #{rights => 1},
                   #{tree => packages}, #{tree => <<"installed">>}, #{tree => 2}]].

%% Limits a row would refuse start no grant and export nothing.
refused_limits_start_no_grant_test() ->
    with_grants(fun(Grants) ->
        ?assertEqual({error, einval}, grant(Grants, #{max_request => 1}, connection())),
        receive {exported, _, _, _, _} -> error(exported) after 0 -> ok end,
        ?assertEqual(0, rows(Grants))
    end).

%% A row's tree that its tree's module roots no grant at, as a test tree with no subtree argument,
%% starts no grant and exports nothing, so no grant reaches past the root it names.
unrooted_tree_starts_no_grant_test() ->
    with_grants(fun(Grants) ->
        ?assertEqual({error, einval}, grant(Grants, #{rights => rx, tree => installed}, connection())),
        receive {exported, _, _, _, _} -> error(exported) after 0 -> ok end,
        ?assertEqual(0, rows(Grants))
    end).

%% A row's tree roots the grant where the tree's module answers for that tree and that
%% grantee (erx_fs's subtree/3): the grant starts from the rooted arguments, so it
%% attaches as the tree named installed and not as the unrooted test, its mint answers with
%% that tree (docs/design-system.md, "the mint's reply"), and the module
%% was asked with the grantee's domain and the principal its mint request named.
a_rooted_grant_starts_from_its_tree_s_arguments_test() ->
    with_grants([{subtree, installed}, {observer, self()}], fun(Grants) ->
        {ok, Grant, <<"installed">>} = grant(Grants, #{rights => rx, tree => installed}, connection()),
        Owner = element(1, Grant),
        receive {exported, Owner, _, _, _} -> ok after 0 -> error(not_exported) end,
        receive
            {tree_subtree, installed, Grantee} ->
                ?assertEqual(#{client => ?GRANTEE, principal => ?PRINCIPAL}, Grantee)
        after 0 ->
            error(not_asked)
        end,
        Alias = domain_ref(?GRANTEE),
        trace_sends(Grant),
        Attach = fun(Fid, Aname) ->
                     {erx_9p, Alias, domain_pid(?GRANTEE), {attach, Fid, 16#ffffffff, <<"u">>, Aname, 0}}
                 end,
        to(Grant, ?GRANTEE, Attach(1, <<"test">>)),
        ?assertMatch({Alias, {erx_9p, Alias, {error, _}}}, first_send(Grant)),
        to(Grant, ?GRANTEE, Attach(2, <<"installed">>)),
        ?assertMatch({Alias, {erx_9p, Alias, {ok, _}}}, first_send(Grant))
    end).

%% Minted grants -------------------------------------------------------------

%% The owner is exported to the grantee, with send alone, before the grant's row is
%% answered, so no answer names a grant the grantee cannot reach.
the_export_comes_before_the_start_returns_test() ->
    with_grants(fun(Grants) ->
        {ok, {Owner, _No}, _Tree} = grant(Grants, #{}, connection()),
        receive
            {exported, Exported, Rights, Peer, Alive} ->
                ?assertEqual({Owner, [send], ?GRANTEE, true}, {Exported, Rights, Peer, Alive})
        after 0 ->
            error(answered_before_export)
        end,
        ?assertEqual(1, rows(Grants))
    end).

%% A refused export is the answer, and no row is left; the owner serves on.
a_refused_export_leaves_no_grant_test() ->
    with_grants(fun(Grants) ->
        persistent_term:put({?MODULE, export}, {error, noconnection}),
        ?assertEqual({error, noconnection}, grant(Grants, #{}, connection())),
        Owner = receive {exported, O, _, _, true} -> O after 0 -> error(not_exported) end,
        ?assertEqual(0, rows(Grants)),
        ?assert(is_process_alive(Owner))
    end).

%% The grantee's frames, in its own envelope and with its own names, are served, within
%% the row's max_request; a frame in a third domain's envelope, or bare, is dropped.
an_enveloped_exchange_is_served_test() ->
    with_grants(fun(Grants) ->
        {ok, Grant, _Tree} = grant(Grants, #{max_request => 8192}, connection()),
        Alias = domain_ref(?GRANTEE),
        Frame = {erx_9p, Alias, domain_pid(?GRANTEE), {version, 65560, ?VERSION}},
        trace_sends(Grant),
        to(Grant, ?THIRD, Frame),
        to(Grant, own, Frame),
        to(Grant, ?GRANTEE, Frame),
        ?assertEqual({Alias, {erx_9p, Alias, {ok, 8192, ?VERSION}}}, first_send(Grant))
    end).

%% A grant takes its row's rights: through an ro grant the grantee's 9P create, open for
%% writing and write each answer erofs, as through an rx grant its create and write do,
%% while an rw grant, the rights of a row that states none, refuses none of them so. The
%% refusal comes as the request is decoded, before its fid is looked up (F5), so no
%% attach is needed, and the rw grant answers ebadf for the fid none attached.
a_grant_serves_its_row_s_rights_test_() ->
    Create = {lcreate, 1, <<"n">>, 0, 8#644, 0},
    Refused = fun(Rights, Request) ->
                      ?assertEqual({error, erofs}, granted_exchange(#{rights => Rights}, Request))
              end,
    [{"ro create", fun() -> Refused(ro, Create) end},
     {"ro open for writing", fun() -> Refused(ro, {lopen, 1, ?O_WRONLY}) end},
     {"ro write", fun() -> Refused(ro, {write, 1, 0, <<"x">>}) end},
     {"rx write", fun() -> Refused(rx, {write, 1, 0, <<"x">>}) end},
     {"rx create", fun() -> Refused(rx, Create) end},
     {"rw does not refuse", fun() -> ?assertEqual({error, ebadf}, granted_exchange(#{}, Create)) end}].

%% A grant's row ends with its connection, and the owner, the grants supervisor and the
%% mint, here the test, outlive it. The grantee's next incarnation is a new domain id
%% over a new connection with a new grant number: the old number answers eacces, the
%% new one answers the old domain eacces, and the new grant drops a frame with the old
%% domain's names.
the_grant_ends_with_its_connection_test() ->
    with_grants(fun(Grants) ->
        Old = connection(),
        {ok, {Owner, _} = Grant, _Tree} = grant(Grants, #{}, Old),
        true = port_close(Old),
        ok = rows_left(Grants, 0, ?WAIT),
        ?assert(is_process_alive(Owner)),
        Next = ?GRANTEE + 1,
        ok = erx_connections:set(Next, connection()),
        {ok, {Owner, _} = NewGrant, _NewTree} = erx_fs_mint:grant(Grants, ?SYSTEM, Next, ?PRINCIPAL, #{}, ?MODULE),
        ?assertNotEqual(Grant, NewGrant),
        OldAlias = domain_ref(?GRANTEE),
        Stale = {erx_9p, OldAlias, domain_pid(?GRANTEE), {version, 8192, ?VERSION}},
        trace_sends(NewGrant),
        to(Grant, ?GRANTEE, Stale),
        ?assertEqual({OldAlias, {erx_9p, OldAlias, {error, eacces}}}, first_send(NewGrant)),
        to(NewGrant, ?GRANTEE, Stale),
        ?assertEqual({OldAlias, {erx_9p, OldAlias, {error, eacces}}}, first_send(NewGrant)),
        to(NewGrant, Next, Stale),
        Alias = domain_ref(Next),
        to(NewGrant, Next, {erx_9p, Alias, domain_pid(Next), {version, 8192, ?VERSION}}),
        ?assertEqual({Alias, {erx_9p, Alias, {ok, 8192, ?VERSION}}}, first_send(NewGrant))
    end).

%% The system domain's grant ends with no connection, as it lives as long as this
%% domain; another grantee with no connection to this domain gets no grant.
only_the_system_domains_grant_has_no_connection_test() ->
    with_grants(fun(Grants) ->
        {ok, _Grant, _Tree} = erx_fs_mint:grant(Grants, ?SYSTEM, ?SYSTEM, ?PRINCIPAL, #{}, ?MODULE),
        ?assertEqual(1, rows(Grants)),
        ?assertEqual({error, noconnection}, erx_fs_mint:grant(Grants, ?SYSTEM, ?THIRD, ?PRINCIPAL, #{}, ?MODULE)),
        ?assertEqual(1, rows(Grants))
    end).

%% Fixtures ------------------------------------------------------------------

%% Runs Fun with a grants supervisor of the test tree, linked to the test as it is to the
%% mint, and with this module as the export table, answering ok.
with_grants(Fun) ->
    with_grants([], Fun).

%% As with_grants/1, of the test tree that TreeArgs give.
with_grants(TreeArgs, Fun) ->
    persistent_term:put({?MODULE, test}, self()),
    persistent_term:put({?MODULE, export}, ok),
    {ok, Grants} = erx_fs_grants:start_link(erx_fs_test_tree, TreeArgs),
    try
        Fun(Grants)
    after
        unlink(Grants),
        exit(Grants, kill),
        persistent_term:erase({?MODULE, export}),
        persistent_term:erase({?MODULE, test})
    end.

%% The grantee's grant, over Connection, its stand-in's connection to the grantee.
grant(Grants, Limits, Connection) ->
    ok = erx_connections:set(?GRANTEE, Connection),
    erx_fs_mint:grant(Grants, ?SYSTEM, ?GRANTEE, ?PRINCIPAL, Limits, ?MODULE).

%% The answer to Request, in the grantee's envelope, from the grantee's grant with Limits.
granted_exchange(Limits, Request) ->
    with_grants(fun(Grants) ->
        {ok, Grant, _Tree} = grant(Grants, Limits, connection()),
        Alias = domain_ref(?GRANTEE),
        trace_sends(Grant),
        to(Grant, ?GRANTEE, {erx_9p, Alias, domain_pid(?GRANTEE), Request}),
        {Alias, {erx_9p, Alias, Reply}} = first_send(Grant),
        Reply
    end).

%% The rows of the one owner under Grants.
rows(Grants) ->
    [Owner] = [Pid || {_, Pid, _, _} <- supervisor:which_children(Grants)],
    maps:get(rows, erx_fs:info(Owner)).

%% Waits up to Wait ms for the owner under Grants to hold Count rows: its client's end
%% reaches it as a 'DOWN' of its own.
rows_left(Grants, Count, Wait) ->
    case rows(Grants) of
        Count -> ok;
        _ when Wait > 0 -> timer:sleep(10), rows_left(Grants, Count, Wait - 10);
        Rows -> error({rows, Rows})
    end.

%% A frame for the grant at {Owner, No}, in domain D's envelope, or bare for own.
to({Owner, No}, own, Frame) ->
    Owner ! {No, Frame};
to({Owner, No}, D, Frame) ->
    Owner ! {erx_origin, D, {No, Frame}}.

%% A stand-in of the domain's connection to the grantee: a port, whose end is the
%% connection's end.
connection() ->
    open_port({spawn, "cat"}, [binary]).

%% The stand-in of the export table: it tells the test what it was asked and whether the
%% grant ran then, and answers what the test set.
-doc false.
export(Name, Rights, Peer) ->
    persistent_term:get({?MODULE, test}) ! {exported, Name, Rights, Peer, is_process_alive(Name)},
    persistent_term:get({?MODULE, export}).

%% Traces the sends of the grant's owner to the test, before the test sends it any frame.
%% Stock drops a send to another node's name without a send event, as no node is
%% connected, so the trace is of the owner's calls of erlang:send/2, through which
%% erx_dist's stand-in answers.
trace_sends({Owner, _No}) ->
    _ = erlang:trace_pattern({erlang, send, 2}, true, []),
    1 = erlang:trace(Owner, true, [call]).

%% The first answer Grant sent since trace_sends/1, with its destination. The grant
%% handles the test's frames in order, so an answer to a frame it should have dropped
%% would come first.
first_send({Owner, _No}) ->
    receive
        {trace, Owner, call, {erlang, send, [To, {erx_9p, _, _} = Message]}} -> {To, Message}
    after ?WAIT ->
        error(no_answer)
    end.

%% Names of domain D's node, as another domain's arrive here: the node's creation is the
%% domain id, which erx_dist's stand-in reads as the BIF does.
domain_pid(D) ->
    binary_to_term(<<131, 88, 119, 9, "d@erxos11", 1:32, 0:32, D:32>>).

domain_ref(D) ->
    binary_to_term(<<131, 90, 3:16, 119, 9, "d@erxos11", D:32, 1:32, 2:32, 3:32>>).

%% The pending root (docs/design-startup.md, "The pending root") ------------
%%
%% A real mint, of the test tree, for the system domain as its grantee, whose grant needs
%% no connection; the test is the domain pid the mint answers and the tree's preparer.

-define(SERVICE, fs_mint_test).

%% Runs Fun with a mint of the test tree whose preparer is Mount, or none, linked to the
%% test, which traps its exit.
with_mint(Mount, Fun) ->
    Trap = process_flag(trap_exit, true),
    persistent_term:put({erx, domain_pid}, self()),
    {ok, Mint} = erx_fs_mint:start_link(?SERVICE, <<"test">>, erx_fs_test_tree, Mount),
    try
        Fun(Mint)
    after
        unlink(Mint),
        exit(Mint, kill),
        persistent_term:erase({erx, domain_pid}),
        persistent_term:erase({erx, provides}),
        process_flag(trap_exit, Trap)
    end.

%% The mint's answer to a mint request tagged Tag with Limits, within 1 s, or none.
mint(Mint, Tag) ->
    mint(Mint, Tag, #{}).

mint(Mint, Tag, Limits) ->
    System = erx_kernel_records:system_domain(),
    Mint ! {erx_origin, System, {erx_facet_mint, Tag, ?SERVICE, System, ?PRINCIPAL, Limits}},
    receive {erx_facet_minted, Tag, Reply} -> Reply after 1000 -> none end.

%% Sends Request to Grant in the system domain's envelope, from owner N on an alias of
%% its own, N, and answers the alias; system_send/4 names the owner apart.
system_send(Grant, N, Request) ->
    system_send(Grant, N, N, Request).

system_send(Grant, Owner, N, Request) ->
    System = erx_kernel_records:system_domain(),
    Alias = binary_to_term(<<131, 90, 3:16, 119, 9, "d@erxos11", System:32, N:32, 2:32, 3:32>>),
    Pid = binary_to_term(<<131, 88, 119, 9, "d@erxos11", Owner:32, 0:32, System:32>>),
    to(Grant, System, {erx_9p, Alias, Pid, Request}),
    Alias.

%% Grant's answer to Alias since trace_sends/1, within Wait ms, or none.
answer_to({Owner, _No}, Alias, Wait) ->
    receive
        {trace, Owner, call, {erlang, send, [Alias, {erx_9p, Alias, Reply}]}} -> Reply
    after Wait ->
        none
    end.

%% A held Mount, which tells the test its pid and answers {ok, []} once told to go.
held_mount() ->
    Test = self(),
    fun() -> Test ! {mounting, self()}, receive go -> {ok, []} end end.

preparer() ->
    receive {mounting, Preparer} -> Preparer after ?WAIT -> error(no_mount) end.

%% A mint request is answered while no outcome has come, and its grant serves the request
%% it holds once the preparer sends {ok, Args}: sent by the test as the preparer, and run
%% by a held Mount of start_link/4.
a_mint_answers_before_its_outcome_test_() ->
    [{"start_link/3", fun() -> answered_before_outcome(none, fun(Mint) -> erx_fs_mint:outcome(Mint, {ok, []}) end) end},
     {"start_link/4", fun() -> answered_before_outcome(held_mount(), fun(_) -> preparer() ! go, ok end) end}].

answered_before_outcome(Mount, Outcome) ->
    with_mint(Mount, fun(Mint) ->
        {ok, Grant, <<"test">>} = mint(Mint, 1),
        trace_sends(Grant),
        Version = system_send(Grant, 1, {version, 8192, ?VERSION}),
        ?assertEqual(none, answer_to(Grant, Version, 200)),
        ok = Outcome(Mint),
        ?assertEqual({ok, 8192, ?VERSION}, answer_to(Grant, Version, ?WAIT))
    end).

%% Over every order of two mint requests, the first grant's end and the outcome, the
%% mint sends the outcome once, to the tree's one owner, which holds every grant, and a
%% grant minted after it serves at once.
every_order_hands_each_live_grant_the_outcome_once_test() ->
    Events = [{mint, 1}, {mint, 2}, {'end', 1}, outcome],
    Orders = [Order || Order <- permutations(Events),
                       index({mint, 1}, Order) < index({'end', 1}, Order)],
    ?assertEqual(12, length(Orders)),
    lists:foreach(fun outcome_order/1, Orders).

outcome_order(Order) ->
    with_mint(none, fun(Mint) ->
        1 = erlang:trace(Mint, true, [send]),
        [Grants] = [Pid || Pid <- element(2, process_info(Mint, links)), Pid =/= self()],
        Minted = lists:foldl(fun(Event, Acc) -> order_event(Event, Mint, Grants, Acc) end, #{}, Order),
        %% A last request, answered only after the mint took every message before it.
        {ok, {Owner, _} = Last, _} = mint(Mint, 99),
        Sent = [To || {trace, M, send, {erx_fs_outcome, {ok, []}}, To} <- flush_trace(), M =:= Mint],
        ?assertEqual({Order, [Owner]}, {Order, Sent}),
        ?assertEqual([Owner, Owner], [O || {O, _No} <- maps:values(Minted)]),
        trace_sends(Last),
        ?assertEqual({ok, 8192, ?VERSION}, answer_to(Last, system_send(Last, 1, {version, 8192, ?VERSION}), ?WAIT))
    end).

order_event({mint, Tag}, Mint, _Grants, Minted) ->
    {ok, Grant, _} = mint(Mint, Tag),
    Minted#{Tag => Grant};
order_event({'end', Tag}, _Mint, _Grants, Minted) ->
    {Owner, No} = maps:get(Tag, Minted),
    ok = erx_fs:revoke(Owner, No),
    Minted;
order_event(outcome, Mint, _Grants, Minted) ->
    ok = erx_fs_mint:outcome(Mint, {ok, []}),
    ok = taken(Mint, ?WAIT),
    Minted.

%% Once Mint has taken every message sent to it: its queue empty and Mint waiting in its
%% receive.
taken(Mint, Wait) ->
    case process_info(Mint, [message_queue_len, status]) of
        [{message_queue_len, 0}, {status, waiting}] -> ok;
        _ when Wait > 0 -> timer:sleep(1), taken(Mint, Wait - 1);
        Info -> error({busy, Info})
    end.

flush_trace() ->
    receive {trace, _, send, _, _} = Trace -> [Trace | flush_trace()] after 100 -> [] end.

permutations([]) -> [[]];
permutations(List) -> [[Head | Tail] || Head <- List, Tail <- permutations(List -- [Head])].

index(Event, Order) ->
    length(lists:takewhile(fun(Other) -> Other =/= Event end, Order)).

%% At none the tree's owner ends, and every grant with it; the mint stays up and refuses
%% a later request, as there is no tree to grant; a second outcome ends the mint.
none_ends_every_grant_and_not_the_mint_test() ->
    with_mint(none, fun(Mint) ->
        {ok, {Owner, _}, _} = mint(Mint, 1),
        OwnerDown = monitor(process, Owner),
        ok = erx_fs_mint:outcome(Mint, none),
        ?assertEqual({shutdown, no_tree}, receive {'DOWN', OwnerDown, _, _, Why} -> Why after ?WAIT -> running end),
        ?assert(is_process_alive(Mint)),
        ?assertEqual(refused, mint(Mint, 2)),
        ok = erx_fs_mint:outcome(Mint, none),
        ?assertEqual({second_outcome, ?SERVICE}, receive {'EXIT', Mint, Why3} -> Why3 after ?WAIT -> running end)
    end).

%% A Mount that crashes ends the mint and the tree's owner, and every grant with it.
a_crashing_mount_ends_the_mint_and_its_grants_test() ->
    Test = self(),
    Mount = fun() -> Test ! {mounting, self()}, receive go -> exit(boom) end end,
    with_mint(Mount, fun(Mint) ->
        {ok, {Owner, _}, _} = mint(Mint, 1),
        Down = monitor(process, Owner),
        preparer() ! go,
        ?assertEqual(boom, receive {'EXIT', Mint, Why} -> Why after ?WAIT -> running end),
        ?assertEqual(ended, receive {'DOWN', Down, _, _, _} -> ended after ?WAIT -> running end)
    end).

%% A caller that leaves while its requests are held takes nothing with it: its four
%% requests fill a window of four, which refuses a fifth emfile, and the mount, which no
%% request owns, goes on; at admission they run, the caller's fids end with it, its slots
%% are free, and a second caller's attach is answered from the mounted tree.
a_caller_that_leaves_leaves_the_mount_running_test() ->
    with_mint(held_mount(), fun(Mint) ->
        {ok, Grant, _} = mint(Mint, 1, #{in_flight => 4}),
        trace_sends(Grant),
        Left = [system_send(Grant, 1, N, Request)
                || {N, Request} <- lists:enumerate([{attach, 1, 16#ffffffff, <<"u">>, <<"test">>, 0},
                                                    {walk, 1, 2, [<<"a">>]}, {getattr, 2, 16#7ff},
                                                    {getattr, 1, 16#7ff}])],
        ?assertEqual({error, emfile}, answer_to(Grant, system_send(Grant, 5, {getattr, 1, 16#7ff}), ?WAIT)),
        preparer() ! go,
        ?assertMatch([{ok, _}, {ok, [_]}, {ok, _}, {ok, _}], [answer_to(Grant, Alias, ?WAIT) || Alias <- Left]),
        Second = system_send(Grant, 6, {attach, 3, 16#ffffffff, <<"u">>, <<"test">>, 0}),
        ?assertMatch({ok, _}, answer_to(Grant, Second, ?WAIT))
    end).

%% The one-step preparer stays linked to the mint after its outcome, so a process Mount
%% starts linked to itself, as the login_keys tree's holder, lives and ends with the mint.
what_a_mount_starts_ends_with_the_mint_test() ->
    Test = self(),
    Mount = fun() ->
                    Test ! {held, spawn_link(fun() -> receive after infinity -> ok end end)},
                    {ok, []}
            end,
    with_mint(Mount, fun(Mint) ->
        Held = receive {held, Pid} -> Pid after ?WAIT -> error(no_mount) end,
        Down = monitor(process, Held),
        ?assertEqual(running, receive {'DOWN', Down, _, _, _} -> ended after 200 -> running end),
        exit(Mint, kill),
        ?assertEqual(ended, receive {'DOWN', Down, _, _, _} -> ended after ?WAIT -> running end)
    end).

%% The signer (docs/design-system.md, "Parameters the domain service computes at the
%% mint") ------------------------------------------------------------------

%% A mint whose limits carry a signer, an app's data grant's, hands it to the tree's
%% subtree/3 in the grantee beside the principal, on both of a grant's starts: one whose
%% tree is held already and one whose root is pending until the tree's outcome; it
%% reaches no other option of the grant, which starts.
the_signer_reaches_the_subtree_rule_test_() ->
    Signer = <<"00112233445566778899aabbccddeeff">>,
    Limits = #{rights => rw, tree => apps, signer => Signer},
    [{"held", fun() ->
          with_grants([{subtree, apps}, {observer, self()}], fun(Grants) ->
              {ok, _Grant, <<"apps">>} = grant(Grants, Limits, connection()),
              ?assertEqual(#{client => ?GRANTEE, principal => ?PRINCIPAL, signer => Signer}, asked_grantee())
          end)
      end},
     {"pending", fun() ->
          with_mint(none, fun(Mint) ->
              {ok, _Grant, <<"test">>} = mint(Mint, 1, Limits),
              ok = erx_fs_mint:outcome(Mint, {ok, [{subtree, apps}, {observer, self()}]}),
              ?assertEqual(#{client => erx_kernel_records:system_domain(), principal => ?PRINCIPAL, signer => Signer},
                           asked_grantee())
          end)
      end}].

asked_grantee() ->
    receive {tree_subtree, apps, Grantee} -> Grantee after ?WAIT -> error(not_asked) end.
