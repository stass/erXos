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
replies go to processes of another domain's node, which stock cannot reach, so the tests
read them from a trace of the owner's calls of erlang:send/2. A grantee's records go in
its envelope, `{erx_origin, D, Message}`, tagged with an entry of its sender's pools.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([export/3]).

-define(SYSTEM, 1).
-define(GRANTEE, 5).
-define(THIRD, 9).
-define(PRINCIPAL, <<"alpha">>).
-define(WAIT, 5000).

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

%% A row's rights become the grant's, rw where it states none, and its tree the grant's root;
%% its quantities bind no grant. A row with rights other than ro, rw and rx, or with a
%% tree that is no member of files_tree, is refused.
grant_options_test() ->
    ?assertEqual({ok, #{rights => rw}}, erx_fs_grants:grant_options(#{})),
    ?assertEqual({ok, #{rights => rw}},
                 erx_fs_grants:grant_options(#{in_flight => 16, max_request => 65560,
                                              max_heap_size => 65536, reductions => 100})),
    [?assertEqual({ok, #{rights => Rights}}, erx_fs_grants:grant_options(#{rights => Rights}))
     || Rights <- [ro, rw, rx]],
    [?assertEqual({ok, #{rights => rx, tree => Tree}},
                  erx_fs_grants:grant_options(#{rights => rx, tree => Tree})) || Tree <- [apps, installed]],
    [?assertEqual({error, einval}, erx_fs_grants:grant_options(Limits))
     || Limits <- [#{rights => rwx}, #{rights => <<"ro">>}, #{rights => 1},
                   #{tree => packages}, #{tree => <<"installed">>}, #{tree => 2}]].

%% Limits a row would refuse start no grant and export nothing.
refused_limits_start_no_grant_test() ->
    with_grants(fun(Grants) ->
        ?assertEqual({error, einval}, grant(Grants, #{rights => rwx}, connection())),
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
%% grantee (erx_fs's subtree/3): the grant starts from the rooted arguments, so its tree
%% is the one named installed and not the unrooted test, its mint answers with that tree
%% (docs/design-system.md, "the mint's reply"), and the grantee's records are served
%% there; the module was asked with the grantee's domain and the principal its mint
%% request named.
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
        trace_sends(Grant),
        ?assertMatch({ok, #{}}, asked(Grant, ?GRANTEE, 1, {getattr, root(Grant)}))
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

%% The grantee's records, in its own envelope, are served; the same record in a third
%% domain's envelope, or bare from this domain, names no grant of theirs and is answered
%% eacces.
an_enveloped_exchange_is_served_test() ->
    with_grants(fun(Grants) ->
        {ok, Grant, _Tree} = grant(Grants, #{}, connection()),
        trace_sends(Grant),
        Getattr = {getattr, root(Grant)},
        ?assertEqual({error, eacces}, asked(Grant, ?THIRD, 1, Getattr)),
        ?assertEqual({error, eacces}, asked(Grant, own, 1, Getattr)),
        ?assertMatch({ok, #{}}, asked(Grant, ?GRANTEE, 1, Getattr))
    end).

%% A grant takes its row's rights: through an ro grant the grantee's create, open for
%% writing and mkdir each answer erofs, as through an rx grant they do, while an rw
%% grant, the rights of a row that states none, makes each.
a_grant_serves_its_row_s_rights_test_() ->
    Writes = fun(Grant) ->
                     [{open, place(Grant, [<<"n">>]), read, [create], 8#644},
                      {open, place(Grant, [<<"f">>]), write, [], 0},
                      {mkdir, root(Grant), <<"d">>, 8#755, false}]
             end,
    Answers = fun(Limits) ->
                      with_grants(fun(Grants) ->
                          {ok, Grant, _Tree} = grant(Grants, Limits, connection()),
                          trace_sends(Grant),
                          [asked(Grant, ?GRANTEE, Entry, Record)
                           || {Entry, Record} <- lists:enumerate(Writes(Grant))]
                      end)
              end,
    [{"ro", fun() -> ?assertEqual(lists:duplicate(3, {error, erofs}), Answers(#{rights => ro})) end},
     {"rx", fun() -> ?assertEqual(lists:duplicate(3, {error, erofs}), Answers(#{rights => rx})) end},
     {"rw", fun() -> ?assertMatch([{ok, _, _}, {ok, _, _}, {ok, _}], Answers(#{})) end}].

%% A grant's row ends with its connection, and the owner, the grants supervisor and the
%% mint, here the test, outlive it. The grantee's next incarnation is a new domain id
%% over a new connection with a new grant number: the old number answers eacces, the
%% new one answers the old domain eacces and serves the new one.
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
        trace_sends(NewGrant),
        ?assertEqual({error, eacces}, asked(Grant, ?GRANTEE, 1, {getattr, root(Grant)})),
        ?assertEqual({error, eacces}, asked(NewGrant, ?GRANTEE, 2, {getattr, root(NewGrant)})),
        ?assertMatch({ok, #{}}, asked(NewGrant, Next, 1, {getattr, root(NewGrant)}))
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

%% The place of Grant's root, and of Names under it.
root(Grant) -> place(Grant, []).
place({_Owner, No}, Names) -> {grant, No, Names, follow}.

%% Sends Request, a record without its tag, to Grant's owner from domain D on work entry
%% Entry, in D's envelope; or, for own, bare from the test, tagged with a reference. The
%% tag.
ask({Owner, _No}, own, _Entry, Request) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Request, Tag)),
    Tag;
ask({Owner, _No}, D, Entry, Request) ->
    Tag = {work, Entry, 0},
    Owner ! {erx_origin, D, ?ERX_FILE_MSG_RECORD(domain_pid(D), erlang:insert_element(2, Request, Tag))},
    Tag.

%% Grant's reply under Tag since trace_sends/1, within Wait ms, or none.
replied({Owner, _No}, Tag, Wait) ->
    receive
        {trace, Owner, call, {erlang, send, [_, ?ERX_FILE_MSG_REPLY(Tag, Reply)]}} -> Reply
    after Wait ->
        none
    end.

asked(Grant, D, Entry, Request) ->
    replied(Grant, ask(Grant, D, Entry, Request), ?WAIT).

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

%% Traces the sends of the grant's owner to the test, before the test sends it any
%% record. Stock drops a send to another node's name without a send event, as no node
%% is connected, so the trace is of the owner's calls of erlang:send/2, through which
%% erx_dist's stand-in answers.
trace_sends({Owner, _No}) ->
    _ = erlang:trace_pattern({erlang, send, 2}, true, []),
    1 = erlang:trace(Owner, true, [call]).

%% A process of domain D's node, as another domain's arrive here: the node's creation is
%% the domain id, which erx_dist's stand-in reads as the BIF does.
domain_pid(D) ->
    binary_to_term(<<131, 88, 119, 9, "d@erxos11", 1:32, 0:32, D:32>>).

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

%% Sends Request to Grant in the system domain's envelope on work entry Entry; the tag.
system_ask(Grant, Entry, Request) ->
    ask(Grant, erx_kernel_records:system_domain(), Entry, Request).

%% A held Mount, which tells the test its pid and answers {ok, []} once told to go.
held_mount() ->
    Test = self(),
    fun() -> Test ! {mounting, self()}, receive go -> {ok, []} end end.

preparer() ->
    receive {mounting, Preparer} -> Preparer after ?WAIT -> error(no_mount) end.

%% A mint request is answered while no outcome has come, and its grant serves the record
%% it holds once the preparer sends {ok, Args}: sent by the test as the preparer, and run
%% by a held Mount of start_link/4.
a_mint_answers_before_its_outcome_test_() ->
    [{"start_link/3", fun() -> answered_before_outcome(none, fun(Mint) -> erx_fs_mint:outcome(Mint, {ok, []}) end) end},
     {"start_link/4", fun() -> answered_before_outcome(held_mount(), fun(_) -> preparer() ! go, ok end) end}].

answered_before_outcome(Mount, Outcome) ->
    with_mint(Mount, fun(Mint) ->
        {ok, Grant, <<"test">>} = mint(Mint, 1),
        trace_sends(Grant),
        Held = system_ask(Grant, 1, {getattr, root(Grant)}),
        ?assertEqual(none, replied(Grant, Held, 200)),
        ok = Outcome(Mint),
        ?assertMatch({ok, #{}}, replied(Grant, Held, ?WAIT))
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
        ?assertMatch({ok, #{}}, replied(Last, system_ask(Last, 1, {getattr, root(Last)}), ?WAIT))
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

%% Records held while the mount runs take nothing with it: the mount, which no record
%% owns, goes on, and at the outcome the held records run in order, a read through the
%% open one of them made included, and a later record is answered from the mounted tree.
held_records_run_at_the_mounts_outcome_test() ->
    with_mint(held_mount(), fun(Mint) ->
        {ok, Grant, _} = mint(Mint, 1),
        trace_sends(Grant),
        Held = [system_ask(Grant, Entry, Request)
                || {Entry, Request} <- lists:enumerate([{getattr, root(Grant)}, {getattr, place(Grant, [<<"a">>])},
                                                        {open, place(Grant, [<<"f">>]), read, [], 0}])],
        ?assertEqual(none, replied(Grant, hd(Held), 200)),
        preparer() ! go,
        ?assertMatch([{ok, #{}}, {ok, #{}}, {ok, _, _}], [replied(Grant, Tag, ?WAIT) || Tag <- Held]),
        ?assertMatch({ok, #{}}, replied(Grant, system_ask(Grant, 4, {getattr, root(Grant)}), ?WAIT))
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
