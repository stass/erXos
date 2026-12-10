%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The domain's sender (docs/design-file-requests.md, "Crossings",
%% "Admission" and "Waiting"; its Tests rows). The core, erx_file_sender_core,
%% is checked against a model of its callers and owners over every sequence
%% of five events on pools of one entry, and over random walks on pools of
%% two: no owner meets a second record on an entry it holds, every record
%% of a live caller is answered once, a cancel goes only for a waiting lock,
%% the sender monitors exactly the callers with records or opens and the
%% live owners it has sent records to, and once every caller has ended and
%% every owner has answered, nothing is held and every open made is closed
%% once.
%% The process, erx_file_sender, is run against stand-in owners for the
%% Tests rows. test/host/erx_file_sender_test.rb runs these with seeded
%% faults.
-module(erx_file_sender_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(CORE, erx_file_sender_core).
-define(RECORDS, 16).
-define(DEADLINE, 2000).
-define(STREAM, 2).

%%% The core against a model

%% The model: the core, the owners' side (each owner's records unanswered,
%% the domain's rows by pool and entry, the opens the owners made), the
%% callers' side (each record sent, its answers, the opens each holds), the
%% monitors the core asked for, and the ended processes.
-record(world, {core, domains, size,
                held = #{}, rows = #{}, opens = #{}, next_open = 1,
                sent = #{}, answers = #{}, holds = #{}, cancels = #{},
                monitors = #{}, ended = #{}}).

new_world(Size, Domains) ->
    #world{core = ?CORE:new(Size), domains = Domains, size = Size}.

-define(CALLERS, [c1, c2]).

%% Each read at an offset of its own, which its answer carries back.
record(read) -> {read, none, 1, erlang:unique_integer([positive]) rem 100000000, 8};
%% A read of open 2, a stream file its tree hands a keeper: the model owner
%% answers it held on a work entry and its bytes on a wait entry.
record(stream) -> {read, none, ?STREAM, erlang:unique_integer([positive]) rem 100000000, 8};
record(lock) -> {lock, none, 1, wrlck, 0, 1, 7, true};
record(open) -> {open, none, {grant, 1, [<<"f">>], follow}, read, [], 0};
record(mkdir) -> {mkdir, none, {grant, 1, [], follow}, <<"d">>, 8#755, true};
record({close, Open}) -> {close, none, Open}.

%% Every event the model can take next.
events(#world{domains = Domains, held = Held, sent = Sent, answers = Answers, holds = Holds,
              ended = Ended}) ->
    Callers = [C || C <- ?CALLERS, not is_map_key(C, Ended)],
    Owners = [O || O := _ <- Domains, not is_map_key(O, Ended)],
    [{submit, C, O, Kind} || C <- Callers, O <- Owners, Kind <- [read, stream, lock, open]]
        ++ [{submit, C, O, {close, N}} || C <- Callers, {O, N} <- maps:get(C, Holds, []),
                                          not is_map_key(O, Ended)]
        ++ [{answer, O, Tag} || O := Records <- Held, Tag := _ <- Records]
        ++ [{cancel, C, Ref} || Ref := {C, _} <- Sent, not is_map_key(Ref, Answers),
                                not is_map_key(C, Ended)]
        ++ [{stray, D, {work, 0, 1 bsl 31}} || D <- lists:usort(maps:values(Domains))]
        ++ [{stray, D, Stray} || O := Records <- Held, {P, E, G} := _ <- Records,
                                 {D, Stray} <- [{map_get(O, Domains), {P, E, G + 1}}
                                                | [{D1, {P, E, G}} || D1 <- lists:usort(maps:values(Domains)),
                                                                      D1 =/= map_get(O, Domains)]]]
        ++ [{'end', P} || P <- Callers ++ Owners].

%% One event and everything that follows from it, the ends of monitored
%% processes included, then the checks.
step(Event, W) ->
    check(act(Event, W)).

act({submit, Caller, Owner, Kind}, #world{core = Core, domains = Domains, sent = Sent} = W) ->
    Ref = make_ref(),
    Record = record(Kind),
    Holds = case Kind of
                {close, N} -> #{Caller => maps:get(Caller, W#world.holds, []) -- [{Owner, N}]};
                _ -> #{}
            end,
    apply_step(?CORE:submit(Caller, Ref, map_get(Owner, Domains), Owner, Record, Core),
               W#world{sent = Sent#{Ref => {Caller, Record}}, holds = maps:merge(W#world.holds, Holds)});
act({answer, Owner, Tag}, #world{held = Held, rows = Rows, opens = Opens, domains = Domains} = W) ->
    #{Owner := #{Tag := Record} = Records} = Held,
    {Pool, Entry, _} = Tag,
    W1 = W#world{held = Held#{Owner := maps:remove(Tag, Records)},
                 rows = maps:remove({map_get(Owner, Domains), Pool, Entry}, Rows)},
    {Reply, W2} = case Record of
                      {read, {work, _, _}, ?STREAM, _, _} -> {held, W1};
                      {read, _, _, Offset, _} -> {{ok, integer_to_binary(Offset)}, W1};
                      {lock, _, _, _, _, _, _, _} -> {ok, W1};
                      {close, _, _} -> {ok, W1};
                      {open, _, _, _, _, _} ->
                          N = W1#world.next_open,
                          {{ok, N, [{0, 0, N}]}, W1#world{opens = Opens#{{Owner, N} => made}, next_open = N + 1}}
                  end,
    apply_step(?CORE:reply(map_get(Owner, Domains), Tag, Reply, W2#world.core), W2);
act({cancel, Caller, Ref}, #world{core = Core, cancels = Cancels} = W) ->
    apply_step(?CORE:cancel(Caller, Ref, Core), W#world{cancels = Cancels#{Ref => true}});
%% A reply of another domain or another generation than the record in flight.
act({stray, Domain, Tag}, #world{core = Core} = W) ->
    #{dropped := Dropped} = ?CORE:info(Core),
    {Effects, Core1} = ?CORE:reply(Domain, Tag, ok, Core),
    ?assertEqual({[], Dropped + 1}, {Effects, maps:get(dropped, ?CORE:info(Core1))}),
    W#world{core = Core1};
act({'end', Pid}, #world{ended = Ended} = W) ->
    W1 = W#world{ended = Ended#{Pid => true}},
    W2 = case W#world.domains of
             #{Pid := Domain} ->
                 %% An owner's end ends its rows and its opens.
                 W1#world{held = maps:remove(Pid, W1#world.held),
                          rows = maps:filter(fun({D, _, _}, O) -> D =/= Domain orelse O =/= Pid end, W1#world.rows),
                          opens = maps:filter(fun({O, _}, _) -> O =/= Pid end, W1#world.opens)};
             #{} ->
                 W1
         end,
    down(Pid, W2).

%% The core's end of a process it monitors comes at once, in each role it
%% monitors it in.
down(Pid, W) ->
    lists:foldl(fun(Role, Acc) -> down(Role, Pid, Acc) end, W, [caller, owner]).

down(Role, Pid, #world{monitors = Monitors} = W) ->
    case Monitors of
        #{{Role, Pid} := _} ->
            apply_step(?CORE:down(Role, Pid, W#world.core), W#world{monitors = maps:remove({Role, Pid}, Monitors)});
        #{} ->
            W
    end.

apply_step({Effects, Core}, W) ->
    {W1, Downs} = lists:foldl(fun effect/2, {W#world{core = Core}, []}, Effects),
    lists:foldl(fun({Role, Pid}, Acc) -> down(Role, Pid, Acc) end, W1, lists:reverse(Downs)).

effect({send, Owner, {cancel, Tag}}, {W, Downs}) ->
    case W#world.held of
        #{Owner := #{Tag := {lock, _, _, _, _, _, _, true}}} -> ok;
        #{Owner := #{Tag := {read, {wait, _, _}, ?STREAM, _, _}}} -> ok;
        _ -> ?assert(is_map_key(Owner, W#world.ended))
    end,
    ?assertMatch({wait, _, _}, Tag),
    {W, Downs};
effect({send, Owner, Record}, {#world{ended = Ended} = W, Downs}) when is_map_key(Owner, Ended) ->
    ?assertEqual({ok, Record}, erx_file_grammar:decode(owner, Record)),
    {W, Downs};
effect({send, Owner, Record}, {#world{held = Held, rows = Rows, opens = Opens, domains = Domains, size = Size} = W, Downs}) ->
    ?assertEqual({ok, Record}, erx_file_grammar:decode(owner, Record)),
    {Pool, Entry, _} = Tag = element(2, Record),
    Row = {map_get(Owner, Domains), Pool, Entry},
    %% No owner of the domain holds a record on this entry: it would answer eagain.
    ?assertNot(is_map_key(Row, Rows)),
    ?assert(Entry < Size),
    Opens1 = case Record of
                 {close, _, N} ->
                     %% Each open made is closed once.
                     ?assertEqual(made, maps:get({Owner, N}, Opens, not_made)),
                     maps:remove({Owner, N}, Opens);
                 _ ->
                     Opens
             end,
    {W#world{held = Held#{Owner => (maps:get(Owner, Held, #{}))#{Tag => Record}}, rows = Rows#{Row => Owner},
             opens = Opens1}, Downs};
effect({reply, Caller, Ref, Answer}, {#world{sent = Sent, answers = Answers, holds = Holds} = W, Downs}) ->
    ?assertNot(is_map_key(Caller, W#world.ended)),
    ?assertMatch(#{Ref := {Caller, _}}, Sent),
    ?assertNot(is_map_key(Ref, Answers)),
    %% The answer is the one the owner gave this very record, or eio.
    case {map_get(Ref, Sent), Answer} of
        {_, {error, eio}} -> ok;
        %% eintr only for a record its caller cancelled.
        {_, {error, eintr}} -> ?assert(is_map_key(Ref, W#world.cancels));
        {{_, {read, _, _, Offset, _}}, _} -> ?assertEqual({ok, integer_to_binary(Offset)}, Answer);
        {{_, {open, _, _, _, _, _}}, _} -> ?assertMatch({ok, _, [_]}, Answer);
        {_, _} -> ?assertEqual(ok, Answer)
    end,
    Holds1 = case {map_get(Ref, Sent), Answer} of
                 {{_, {open, _, _, _, _, _}}, {ok, N, _}} ->
                     [Owner] = [O || {O, N1} := made <- W#world.opens, N1 =:= N],
                     Holds#{Caller => [{Owner, N} | maps:get(Caller, Holds, [])]};
                 _ ->
                     Holds
             end,
    {W#world{answers = Answers#{Ref => Answer}, holds = Holds1}, Downs};
effect({monitor, Role, Pid}, {#world{monitors = Monitors, ended = Ended} = W, Downs}) ->
    ?assertNot(is_map_key({Role, Pid}, Monitors)),
    {W#world{monitors = Monitors#{{Role, Pid} => true}}, [{Role, Pid} || is_map_key(Pid, Ended)] ++ Downs};
effect({demonitor, Role, Pid}, {#world{monitors = Monitors} = W, Downs}) ->
    ?assert(is_map_key({Role, Pid}, Monitors)),
    {W#world{monitors = maps:remove({Role, Pid}, Monitors)}, Downs}.

%% After every step: the core holds what the owners hold, and monitors
%% exactly the live callers with records or opens and the live owners it
%% has sent a record to.
check(#world{core = Core, rows = Rows, held = Held, sent = Sent, answers = Answers, holds = Holds,
             monitors = Monitors, ended = Ended} = W) ->
    #{held := InFlight} = ?CORE:info(Core),
    ?assertEqual(map_size(Rows), InFlight),
    Callers = [C || C <- ?CALLERS, not is_map_key(C, Ended),
                    maps:get(C, Holds, []) =/= []
                        orelse lists:any(fun({Ref, {C1, _}}) -> C1 =:= C andalso not is_map_key(Ref, Answers) end,
                                         maps:to_list(Sent))],
    Owners = maps:keys(Held),
    ?assertEqual(lists:sort([{caller, C} || C <- Callers] ++ [{owner, O} || O <- Owners]),
                 lists:sort(maps:keys(Monitors))),
    W.

%% Every owner answers until nothing is held: every record of a live caller
%% is answered once. Then every caller ends and the owners answer again:
%% the sender holds nothing, and every open made is closed.
drain(W) ->
    W1 = answer_all(W),
    #world{sent = Sent, answers = Answers, ended = Ended} = W1,
    [?assert(is_map_key(Ref, Answers)) || Ref := {C, _} <- Sent, not is_map_key(C, Ended)],
    W2 = answer_all(lists:foldl(fun(C, Acc) -> step({'end', C}, Acc) end, W1,
                                [C || C <- ?CALLERS, not is_map_key(C, Ended)])),
    ?assertEqual(#{}, W2#world.opens),
    ?assertMatch(#{held := 0, queued := 0, callers := 0}, ?CORE:info(W2#world.core)),
    ?assertEqual(map_size(W2#world.held), maps:get(owners, ?CORE:info(W2#world.core))),
    W2.

answer_all(W) ->
    case [{answer, O, Tag} || O := Records <- W#world.held, Tag := _ <- Records] of
        [] -> W;
        [Answer | _] -> answer_all(step(Answer, W))
    end.

%% Every sequence of five events, on pools of one entry, with two callers
%% and two owners of one domain, then the drain.
every_sequence_of_five_events_test_() ->
    {timeout, 300, fun() -> explore(5, new_world(1, #{o1 => d1, o2 => d1})) end}.

%% Every sequence of four events with a second domain.
every_sequence_of_four_events_over_two_domains_test_() ->
    {timeout, 300, fun() -> explore(4, new_world(1, #{o1 => d1, o2 => d1, o3 => d2})) end}.

explore(0, W) ->
    drain(W);
explore(Depth, W) ->
    [explore(Depth - 1, step(Event, W)) || Event <- events(W)],
    ok.

%% Random walks of 60 events on pools of two entries, over two domains.
random_walks_test_() ->
    {timeout, 300,
     fun() ->
             rand:seed(exsss, {7, 11, 13}),
             [walk(60, new_world(2, #{o1 => d1, o2 => d1, o3 => d2})) || _ <- lists:seq(1, 400)]
     end}.

walk(0, W) ->
    drain(W);
walk(N, W) ->
    %% An end is rare, so a walk builds up records before its processes go.
    Events = events(W),
    Pick = case [E || E <- Events, element(1, E) =/= 'end'] of
               [_ | _] = Live when N rem 15 =/= 0 -> Live;
               _ -> Events
           end,
    walk(N - 1, step(lists:nth(rand:uniform(length(Pick)), Pick), W)).

%% A lock that asks to wait takes a wait entry; with every wait entry taken
%% it takes a work entry, and a further record waits for a work entry.
pools_test() ->
    Core = ?CORE:new(1),
    {[{monitor, caller, c1}, {send, o1, {lock, {wait, 0, 0}, _, _, _, _, _, true}}, {monitor, owner, o1}], Core1} =
        ?CORE:submit(c1, r1, d1, o1, record(lock), Core),
    {[{send, o1, {lock, {work, 0, 1}, _, _, _, _, _, true}}], Core2} =
        ?CORE:submit(c1, r2, d1, o1, record(lock), Core1),
    {[], Core3} = ?CORE:submit(c1, r3, d1, o1, record(read), Core2),
    ?assertMatch(#{held := 2, queued := 1}, ?CORE:info(Core3)),
    %% The answer to the work entry sends the queued read on it, in a new generation.
    {[{reply, c1, r2, ok}, {send, o1, {read, {work, 0, 2}, _, _, _}}], Core4} =
        ?CORE:reply(d1, {work, 0, 1}, ok, Core3),
    %% A cancel goes for the waiting lock alone, once, and frees nothing.
    {[], Core4a} = ?CORE:cancel(c1, r3, Core4),
    {[{send, o1, {cancel, {wait, 0, 0}}}], Core5} = ?CORE:cancel(c1, r1, Core4a),
    {[], Core5} = ?CORE:cancel(c1, r1, Core5),
    ?assertMatch(#{held := 2}, ?CORE:info(Core5)),
    %% A reply from another domain, or of an earlier generation, is dropped.
    {[], Core6} = ?CORE:reply(d2, {wait, 0, 0}, ok, Core5),
    {[], Core7} = ?CORE:reply(d1, {work, 0, 1}, {ok, <<>>}, Core6),
    ?assertMatch(#{dropped := 2, held := 2}, ?CORE:info(Core7)),
    %% The caller's end cancels no lock twice.
    {[{reply, c1, r3, {ok, <<>>}}], Core8} = ?CORE:reply(d1, {work, 0, 2}, {ok, <<>>}, Core7),
    {[], _} = ?CORE:down(caller, c1, Core8).

%% Records waiting for a work entry are sent in the order they came, and a
%% waiting lock among them takes a wait entry once one is free.
queued_records_go_in_order_test() ->
    Read = fun(Offset) -> {read, none, 1, Offset, 8} end,
    {_, Core1} = ?CORE:submit(c1, r0, d1, o1, record(lock), ?CORE:new(1)),
    {_, Core2} = ?CORE:submit(c1, r1, d1, o1, Read(1), Core1),
    Core3 = lists:foldl(fun({Ref, Record}, C) -> element(2, ?CORE:submit(c2, Ref, d1, o1, Record, C)) end, Core2,
                        [{r2, Read(2)}, {r3, record(lock)}, {r4, Read(4)}]),
    ?assertMatch(#{queued := 3}, ?CORE:info(Core3)),
    %% The wait entry frees first: the head of the queue, a read, still waits.
    {[{reply, c1, r0, ok}], Core4} = ?CORE:reply(d1, {wait, 0, 0}, ok, Core3),
    ?assertMatch(#{queued := 3}, ?CORE:info(Core4)),
    {[{reply, c1, r1, {ok, <<>>}}, {send, o1, {read, Tag2, _, 2, _}}, {send, o1, {lock, {wait, 0, _}, _, _, _, _, _, true}},
      {demonitor, caller, c1}], Core5} =
        ?CORE:reply(d1, {work, 0, 1}, {ok, <<>>}, Core4),
    ?assertMatch({work, 0, _}, Tag2),
    {[{reply, c2, r2, {ok, <<>>}}, {send, o1, {read, _, _, 4, _}}], _} = ?CORE:reply(d1, Tag2, {ok, <<>>}, Core5).

%% A reply that breaks its record's grammar answers eio and frees its entry;
%% the owner's monitor stays.
a_malformed_reply_answers_eio_test() ->
    {_, Core} = ?CORE:submit(c1, r1, d1, o1, record(read), ?CORE:new(1)),
    {[{reply, c1, r1, {error, eio}}, {demonitor, caller, c1}], Core1} =
        ?CORE:reply(d1, {work, 0, 0}, {ok, binary:copy(<<0>>, 9)}, Core),
    ?assertMatch(#{held := 0, callers := 0, owners := 1}, ?CORE:info(Core1)).

%% A record its owner answered held, waiting for a wait entry another
%% owner's record takes: the owner's monitor stays, and the owner's end
%% answers the record eio.
a_held_record_waiting_for_a_wait_entry_ends_with_its_owner_test() ->
    {_, Core1} = ?CORE:submit(c1, r1, d1, o2, record(stream), ?CORE:new(1)),
    {[{send, o2, {read, {wait, 0, 1}, _, _, _}}], Core2} = ?CORE:reply(d1, {work, 0, 0}, held, Core1),
    {[{send, o1, {read, {work, 0, 2}, _, _, _}}, {monitor, owner, o1}], Core3} =
        ?CORE:submit(c1, r2, d1, o1, record(stream), Core2),
    {[], Core4} = ?CORE:reply(d1, {work, 0, 2}, held, Core3),
    ?assertMatch(#{queued := 1, owners := 2}, ?CORE:info(Core4)),
    {[{reply, c1, r2, {error, eio}}], Core5} = ?CORE:down(owner, o1, Core4),
    ?assertMatch(#{queued := 0, owners := 1}, ?CORE:info(Core5)).

%% An open answered after its caller ended is closed behind the record that
%% was queued for the entry the open's answer frees, never ahead of it.
a_close_for_an_ended_caller_passes_no_queued_record_test() ->
    {_, Core1} = ?CORE:submit(c1, r1, d1, o1, record(open), ?CORE:new(1)),
    {[{monitor, caller, c2}], Core2} = ?CORE:submit(c2, r2, d1, o1, {read, none, 1, 2, 8}, Core1),
    {_, Core3} = ?CORE:down(caller, c1, Core2),
    {[{send, o1, {read, {work, 0, 1}, 1, 2, 8}}], Core4} = ?CORE:reply(d1, {work, 0, 0}, {ok, 5, [{0, 0, 5}]}, Core3),
    ?assertMatch(#{held := 1, queued := 1}, ?CORE:info(Core4)),
    {[{reply, c2, r2, {ok, <<>>}}, {send, o1, {close, {work, 0, 2}, 5}}, {demonitor, caller, c2}], _} =
        ?CORE:reply(d1, {work, 0, 1}, {ok, <<>>}, Core4).

%%% The process against stand-in owners

%% one_count_of_work_entries_test (host, rung 3): two handlers and an Erlang
%% caller of one client domain each send 16 reads to one owner, which
%% answers one at a time, and one handler ends while its reads wait. Then
%% 16 waiting locks of a caller that ends are cancelled, and another
%% caller's 16 waiting locks come while the owner still holds them. The
%% owner never holds more than file_records records of a pool, answers
%% none eagain, and every live caller's record is answered once.
one_count_of_work_entries_test() ->
    with_sender(
      fun(Domains) ->
              Owner = stand_in(Domains, 2),
              [A, B, C] = [caller() || _ <- [a, b, c]],
              [run(P, fun() -> [erx_file_sender:send(Owner, record(read)) || _ <- lists:seq(1, ?RECORDS)] end)
               || P <- [A, B, C]],
              until(fun() -> #{held := H, queued := Q} = erx_file_sender:info(), H + Q =:= 3 * ?RECORDS end),
              ?assertMatch(#{received := ?RECORDS, eagain := 0}, owner_state(Owner)),
              ?assertMatch(#{queued := 32}, erx_file_sender:info()),
              stop(B),
              answer_until(Owner, fun() -> length(replies(A)) + length(replies(C)) =:= 2 * ?RECORDS end),
              %% The ended handler's reads were still sent, and each freed its
              %% entry only at its answer.
              until(fun() -> maps:get(received, owner_state(Owner)) =:= 3 * ?RECORDS end),
              answer_until(Owner, fun() -> maps:get(held, erx_file_sender:info()) =:= 0 end),
              [?assertEqual(lists:duplicate(?RECORDS, {ok, <<>>}), [R || {_, R} <- replies(P)]) || P <- [A, C]],
              D = caller(),
              run(D, fun() -> [erx_file_sender:send(Owner, record(lock)) || _ <- lists:seq(1, ?RECORDS)] end),
              until(fun() -> maps:get(held, owner_state(Owner)) =:= ?RECORDS end),
              stop(D),
              until(fun() -> maps:get(cancels, owner_state(Owner)) =:= ?RECORDS end),
              E = caller(),
              run(E, fun() -> [erx_file_sender:send(Owner, record(lock)) || _ <- lists:seq(1, ?RECORDS)] end),
              until(fun() -> maps:get(received, owner_state(Owner)) >= 4 * ?RECORDS + ?RECORDS end),
              answer_until(Owner, fun() -> length(replies(E)) =:= ?RECORDS end),
              #{eagain := Eagain, max := Max} = owner_state(Owner),
              ?assertEqual({0, ?RECORDS}, {Eagain, Max}),
              ?assertEqual(lists:duplicate(?RECORDS, ok), [R || {_, R} <- replies(E)])
      end).

%% an_owners_end_test (host): two owners of one serving domain, the first
%% holding 16 reads of the client domain until it ends. Each of the 16
%% answers eio, and the read for the second owner, which waited for a work
%% entry, is sent at the first owner's end and answered.
an_owners_end_test() ->
    with_sender(
      fun(Domains) ->
              [First, Second] = [stand_in(Domains, 2) || _ <- [1, 2]],
              A = caller(),
              run(A, fun() -> [erx_file_sender:send(First, record(read)) || _ <- lists:seq(1, ?RECORDS)] end),
              until(fun() -> maps:get(held, owner_state(First)) =:= ?RECORDS end),
              run(A, fun() -> erx_file_sender:send(Second, record(read)) end),
              until(fun() -> maps:get(queued, erx_file_sender:info()) =:= 1 end),
              ?assertEqual(0, maps:get(received, owner_state(Second))),
              stop(First),
              until(fun() -> length(replies(A)) =:= ?RECORDS end),
              ?assertEqual(lists:duplicate(?RECORDS, {error, eio}), [R || {_, R} <- replies(A)]),
              answer_until(Second, fun() -> length(replies(A)) =:= ?RECORDS + 1 end),
              ?assertMatch({_, {ok, <<>>}}, lists:last(replies(A))),
              %% The first owner's monitor ended with it; the second's stays.
              until(fun() -> maps:get(owners, erx_file_sender:info()) =:= 1 end)
      end).

%% a_record_outlives_its_caller_test (host, the Erlang process's half): a
%% process ends with an open in flight. The owner's answer reaches no one,
%% the open it made is closed once, and the sender holds nothing.
a_record_outlives_its_caller_test() ->
    with_sender(
      fun(Domains) ->
              Owner = stand_in(Domains, 2),
              A = caller(),
              run(A, fun() -> erx_file_sender:send(Owner, record(open)) end),
              until(fun() -> maps:get(held, owner_state(Owner)) =:= 1 end),
              stop(A),
              until(fun() -> maps:get(callers, erx_file_sender:info()) =:= 0 end),
              answer_until(Owner, fun() -> maps:get(closes, owner_state(Owner)) =:= 1 end),
              answer_until(Owner, fun() -> maps:get(held, erx_file_sender:info()) =:= 0 end),
              ?assertMatch(#{opens := #{}, held := 0, eagain := 0}, owner_state(Owner)),
              ?assertMatch(#{held := 0, queued := 0, callers := 0, owners := 1}, erx_file_sender:info())
      end).

%% A mkdir with hold makes an open as an open does: one answered after its
%% caller ended is closed, and so is one its caller held when it ended.
a_held_mkdirs_open_ends_with_its_caller_test() ->
    with_sender(
      fun(Domains) ->
              Owner = stand_in(Domains, 2),
              A = caller(),
              run(A, fun() -> erx_file_sender:send(Owner, record(mkdir)) end),
              until(fun() -> maps:get(held, owner_state(Owner)) =:= 1 end),
              stop(A),
              answer_until(Owner, fun() -> maps:get(closes, owner_state(Owner)) =:= 1 end),
              B = caller(),
              run(B, fun() -> erx_file_sender:send(Owner, record(mkdir)) end),
              answer_until(Owner, fun() -> length(replies(B)) =:= 1 end),
              stop(B),
              answer_until(Owner, fun() -> maps:get(closes, owner_state(Owner)) =:= 2 end),
              ?assertMatch(#{opens := #{}}, owner_state(Owner))
      end).

%% A process that ends with no record in flight, holding an open at each of
%% two owners of two domains: the sender's monitor of it outlived its last
%% record, and it closes each open once.
an_open_held_by_an_ended_caller_test() ->
    with_sender(
      fun(Domains) ->
              Owners = [stand_in(Domains, D) || D <- [2, 3]],
              A = caller(),
              [run(A, fun() -> erx_file_sender:send(O, record(open)) end) || O <- Owners],
              [answer_until(O, fun() -> maps:get(opens, owner_state(O)) =/= #{} end) || O <- Owners],
              until(fun() -> length(replies(A)) =:= 2 end),
              until(fun() -> maps:get(held, erx_file_sender:info()) =:= 0 end),
              ?assertMatch(#{callers := 1, owners := 2}, erx_file_sender:info()),
              stop(A),
              [answer_until(O, fun() -> maps:get(closes, owner_state(O)) =:= 1 end) || O <- Owners],
              [?assertMatch(#{opens := #{}}, owner_state(O)) || O <- Owners]
      end).

%% The host half of no_stopped_server_holds_the_sender_test: an owner that
%% never reads holds at most file_records of the domain's records in its
%% queue, and the sender goes on with another domain's records. The flag
%% that keeps a busy connection from suspending the sender is set.
no_stopped_server_holds_the_sender_test() ->
    with_sender(
      fun(Domains) ->
              Stopped = spawn(fun() -> receive never -> ok end end),
              true = ets:insert(Domains, {Stopped, 2}),
              Live = stand_in(Domains, 3),
              A = caller(),
              run(A, fun() -> [erx_file_sender:send(Stopped, record(read)) || _ <- lists:seq(1, 40)] end),
              until(fun() -> maps:get(queued, erx_file_sender:info()) =:= 40 - ?RECORDS end),
              ?assertEqual({message_queue_len, ?RECORDS}, process_info(Stopped, message_queue_len)),
              run(A, fun() -> erx_file_sender:send(Live, record(read)) end),
              answer_until(Live, fun() -> length(replies(A)) =:= 1 end),
              ?assertEqual({async_dist, true}, process_info(whereis(erx_file_sender), async_dist)),
              exit(Stopped, kill)
      end).

%% The counting row of an Erlang caller's read at rung 3 on a stand-in owner,
%% after the first record at that owner: one message each way through the
%% sender, and one frame each way between the domains, monitor signals
%% counted, so the sender's monitor of the owner outlives the read.
a_read_is_one_message_each_way_test() ->
    with_sender(
      fun(Domains) ->
              Owner = stand_in(Domains, 2),
              Sender = whereis(erx_file_sender),
              Read = fun(N) ->
                             Ref = erx_file_sender:send(Owner, record(read)),
                             answer_until(Owner, fun() -> #{received := R, order := O} = owner_state(Owner),
                                                          {R, O} =:= {N, []} end),
                             receive ?ERX_FILE_MSG_ANSWER(Ref, {ok, <<>>}) -> Ref after ?DEADLINE -> error(no_reply) end
                     end,
              _ = Read(1),
              %% The monitors the sender holds, by reference, and the ones it
              %% makes while traced, from each monitor call's return.
              Held = #{M => Pid || {_, Pid} := M <- element(4, sys:get_state(Sender))},
              Calls = [{erlang, monitor, 2}, {erlang, demonitor, 2}],
              [erlang:trace_pattern(MFA, [{'_', [], [{return_trace}]}], [global]) || MFA <- Calls],
              erlang:trace(Sender, true, ['receive', send, call]),
              Ref = Read(2),
              erlang:trace(Sender, false, ['receive', send, call]),
              [erlang:trace_pattern(MFA, false, [global]) || MFA <- Calls],
              Trace = erlang:trace_delivered(Sender),
              receive {trace_delivered, Sender, Trace} -> ok end,
              Events = trace_events(Sender),
              ?assertMatch([{'receive', ?ERX_FILE_MSG_SEND(_, Ref, Owner, _)},
                            {send, ?ERX_FILE_MSG_RECORD(Sender, _), Owner},
                            {'receive', {erx_origin, 2, ?ERX_FILE_MSG_REPLY(_, _)}},
                            {send, ?ERX_FILE_MSG_ANSWER(Ref, _), _}],
                           [E || E <- Events, element(1, E) =/= call, element(1, E) =/= return_from]),
              %% Between the domains: the record out, the reply in, and no
              %% monitor or demonitor of the owner. The sender's own calls
              %% for its caller stay inside the domain.
              Out = [E || {send, _, To} = E <- Events, To =:= Owner]
                  ++ [E || {_, Pid} = E <- monitor_calls(Events, Held), Pid =:= Owner],
              In = [E || {'receive', {erx_origin, _, _}} = E <- Events],
              ?assertEqual({1, 1}, {length(Out), length(In)}),
              ?assertMatch(#{received := 2}, owner_state(Owner))
      end).

%% An owner that ends with a record in flight, after an earlier record there
%% was answered: the monitor the first record made still reports the end,
%% and the second record answers eio.
an_owner_that_ends_mid_call_fails_the_call_test() ->
    with_sender(
      fun(Domains) ->
              Owner = stand_in(Domains, 2),
              A = caller(),
              run(A, fun() -> erx_file_sender:send(Owner, record(read)) end),
              answer_until(Owner, fun() -> length(replies(A)) =:= 1 end),
              run(A, fun() -> erx_file_sender:send(Owner, record(read)) end),
              until(fun() -> maps:get(held, owner_state(Owner)) =:= 1 end),
              stop(Owner),
              until(fun() -> length(replies(A)) =:= 2 end),
              ?assertMatch([{_, {ok, <<>>}}, {_, {error, eio}}], replies(A)),
              ?assertMatch(#{held := 0, owners := 0}, erx_file_sender:info())
      end).

%% A process that is both a caller and an owner, monitored in each role,
%% and a cancel handed in as a record, which is the sender's alone: the
%% sender answers each and goes on.
a_caller_that_is_also_an_owner_test() ->
    with_sender(
      fun(Domains) ->
              true = ets:insert(Domains, {self(), 2}),
              Ref = erx_file_sender:send(self(), record(read)),
              Record = receive ?ERX_FILE_MSG_RECORD(_, R) -> R after ?DEADLINE -> error(no_record) end,
              erx_file_sender ! {erx_origin, 2, ?ERX_FILE_MSG_REPLY(element(2, Record), {ok, <<"1">>})},
              receive ?ERX_FILE_MSG_ANSWER(Ref, {ok, <<"1">>}) -> ok after ?DEADLINE -> error(no_reply) end,
              Cancel = erx_file_sender:send(self(), {cancel, none}),
              receive ?ERX_FILE_MSG_ANSWER(Cancel, {error, einval}) -> ok after ?DEADLINE -> error(no_refusal) end,
              ?assertMatch(#{held := 0, queued := 0, callers := 0, owners := 1}, erx_file_sender:info())
      end).

%% An owner of the sender's own domain is reached directly, never through
%% the sender (docs/design-file-requests.md#crossings), and its reply
%% comes in no envelope: a record for one is refused at once and holds
%% nothing, rather than sent and never answered.
an_owner_of_the_own_domain_test() ->
    with_sender(
      fun(_) ->
              Owner = spawn(fun() -> receive never -> ok end end),
              Ref = erx_file_sender:send(Owner, record(read)),
              receive ?ERX_FILE_MSG_ANSWER(Ref, Reply) -> ?assertEqual({error, einval}, Reply)
              after ?DEADLINE -> error(no_refusal)
              end,
              ?assertMatch(#{held := 0, queued := 0, callers := 0, owners := 0}, erx_file_sender:info()),
              exit(Owner, kill)
      end).

%% A reply whose tag names no record in flight is dropped and counted.
a_stray_reply_is_counted_test() ->
    with_sender(
      fun(_) ->
              erx_file_sender ! {erx_origin, 2, ?ERX_FILE_MSG_REPLY({work, 3, 9}, ok)},
              erx_file_sender ! {erx_origin, 2, ?ERX_FILE_MSG_REPLY(not_a_tag, ok)},
              until(fun() -> maps:get(dropped, erx_file_sender:info()) =:= 2 end)
      end).

trace_events(Sender) ->
    receive
        {trace, Sender, 'receive', Message} -> [{'receive', Message} | trace_events(Sender)];
        {trace, Sender, send, Message, To} -> [{send, Message, To} | trace_events(Sender)];
        {trace, Sender, call, {M, F, Args}} -> [{call, M, F, Args} | trace_events(Sender)];
        {trace, Sender, return_from, _, Value} -> [{return_from, Value} | trace_events(Sender)]
    after 0 ->
        []
    end.

%% Each monitor and demonitor in traced Events, with the process it names:
%% a demonitor names its monitor by reference, Known or made in Events.
monitor_calls([{call, erlang, monitor, [process, Pid]}, {return_from, Ref} | Events], Known) ->
    [{monitor, Pid} | monitor_calls(Events, Known#{Ref => Pid})];
monitor_calls([{call, erlang, demonitor, [Ref, _]} | Events], Known) ->
    [{demonitor, map_get(Ref, Known)} | monitor_calls(Events, Known)];
monitor_calls([_ | Events], Known) ->
    monitor_calls(Events, Known);
monitor_calls([], _) ->
    [].

%%% Helpers

with_sender(Test) ->
    Domains = ets:new(domains, [public]),
    %% A process the table does not place, the sender among them, is of the
    %% sender's own domain, 1.
    {ok, Sender} = erx_file_sender:start_link(fun(Pid) -> ets:lookup_element(Domains, Pid, 2, 1) end),
    try
        Test(Domains)
    after
        unlink(Sender),
        exit(Sender, kill),
        ets:delete(Domains)
    end.

%% A caller: runs what it is handed and keeps the replies it receives.
caller() ->
    spawn(fun() -> caller_loop([]) end).

caller_loop(Replies) ->
    receive
        {run, Fun} -> _ = Fun(), caller_loop(Replies);
        ?ERX_FILE_MSG_ANSWER(Ref, Reply) -> caller_loop([{Ref, Reply} | Replies]);
        {replies, From} -> From ! {replies, self(), lists:reverse(Replies)}, caller_loop(Replies)
    end.

run(Caller, Fun) -> Caller ! {run, Fun}.

replies(Caller) ->
    Caller ! {replies, self()},
    receive {replies, Caller, Replies} -> Replies after ?DEADLINE -> error(no_replies) end.

stop(Pid) ->
    Monitor = erlang:monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Monitor, process, Pid, _} -> ok end.

until(Done) -> until(Done, erlang:monotonic_time(millisecond) + ?DEADLINE).

until(Done, Deadline) ->
    case Done() of
        true -> ok;
        false ->
            erlang:monotonic_time(millisecond) < Deadline orelse error(deadline),
            timer:sleep(2),
            until(Done, Deadline)
    end.

%% Answers one record at a time, oldest first, until Done.
answer_until(Owner, Done) -> answer_until(Owner, Done, erlang:monotonic_time(millisecond) + ?DEADLINE).

answer_until(Owner, Done, Deadline) ->
    case Done() of
        true -> ok;
        false ->
            erlang:monotonic_time(millisecond) < Deadline orelse error(deadline),
            Owner ! answer,
            timer:sleep(1),
            answer_until(Owner, Done, Deadline)
    end.

%% A stand-in owner of Domain: it checks each record against the grammar,
%% holds it until told to answer, and answers eagain at once for a record on
%% an entry whose row it holds, as an owner does. A cancel marks its lock,
%% which still waits to be answered.
stand_in(Domains, Domain) ->
    Owner = spawn(fun() -> owner_loop(Domain, #{order => [], rows => #{}, received => 0, eagain => 0,
                                               max => 0, cancels => 0, opens => #{}, next => 1,
                                               closes => 0}) end),
    true = ets:insert(Domains, {Owner, Domain}),
    Owner.

owner_loop(Domain, State) ->
    receive
        ?ERX_FILE_MSG_RECORD(Sender, Record) -> owner_loop(Domain, take(Domain, Sender, Record, State));
        answer -> owner_loop(Domain, answer(Domain, State));
        {state, From} -> From ! {state, self(), State}, owner_loop(Domain, State)
    end.

take(_Domain, _Sender, {cancel, Tag}, #{cancels := Cancels, rows := Rows} = State) ->
    #{Tag := {_, {lock, _, _, _, _, _, _, true}}} = Rows,
    State#{cancels := Cancels + 1};
take(Domain, Sender, Record, #{order := Order, rows := Rows, received := Received, eagain := Eagain,
                               max := Max, opens := Opens, closes := Closes} = State) ->
    {ok, Record} = erx_file_grammar:decode(owner, Record),
    {Pool, Entry, _} = Tag = element(2, Record),
    State1 = State#{received := Received + 1},
    case [T || {P, E, _} = T := _ <- Rows, P =:= Pool, E =:= Entry] of
        [_] ->
            Sender ! {erx_origin, Domain, ?ERX_FILE_MSG_REPLY(Tag, {error, eagain})},
            State1#{eagain := Eagain + 1};
        [] ->
            Rows1 = Rows#{Tag => {Sender, Record}},
            Held = length([T || {P, _, _} = T := _ <- Rows1, P =:= Pool]),
            {Opens1, Closes1} = case Record of
                                    {close, _, N} -> {maps:remove(N, Opens), Closes + 1};
                                    _ -> {Opens, Closes}
                                end,
            State1#{order := Order ++ [Tag], rows := Rows1, max := max(Max, Held), opens := Opens1,
                    closes := Closes1}
    end.

answer(_Domain, #{order := []} = State) ->
    State;
answer(Domain, #{order := [Tag | Order], rows := Rows, opens := Opens, next := Next} = State) ->
    {Sender, Record} = map_get(Tag, Rows),
    {Reply, State1} = case Record of
                          {read, _, _, _, _} -> {{ok, <<>>}, State};
                          {lock, _, _, _, _, _, _, _} -> {ok, State};
                          {close, _, _} -> {ok, State};
                          {open, _, _, _, _, _} -> {{ok, Next, [{0, 0, Next}]}, State#{opens := Opens#{Next => made}, next := Next + 1}};
                          {mkdir, _, _, _, _, true} -> {{ok, Next, {0, 0, Next}}, State#{opens := Opens#{Next => made}, next := Next + 1}}
                      end,
    Sender ! {erx_origin, Domain, ?ERX_FILE_MSG_REPLY(Tag, Reply)},
    State1#{order := Order, rows := maps:remove(Tag, Rows)}.

owner_state(Owner) ->
    Owner ! {state, self()},
    receive {state, Owner, State} -> State#{held => map_size(maps:get(rows, State))} after ?DEADLINE -> error(no_state) end.

%% Design, Tests: "A held read holds up nothing", the sender's half: sixteen
%% reads of a stream file are answered held on work entries and sent again
%% on wait entries; a stat and a read of a stored file then take work
%% entries at once; a seventeenth held read waits in the sender for a wait
%% entry, holding no work entry, and is sent when a held read is answered.
a_held_read_holds_up_nothing_test() ->
    Stream = fun(Offset) -> {read, none, ?STREAM, Offset, 8} end,
    Core1 = lists:foldl(fun(I, C) ->
                                {[_ | _], C1} = ?CORE:submit(c1, {r, I}, d1, o1, Stream(I), C),
                                {Effects, C2} = ?CORE:reply(d1, {work, 0, 2 * I}, held, C1),
                                ?assertMatch([{send, o1, {read, {wait, _, _}, ?STREAM, I, 8}} | _],
                                             [E || {send, _, _} = E <- Effects]),
                                C2
                        end, ?CORE:new(?RECORDS), lists:seq(0, 15)),
    ?assertMatch(#{held := 16, queued := 0}, ?CORE:info(Core1)),
    {[{send, o1, {getattr, {work, 0, _}, _}}], Core2} =
        ?CORE:submit(c1, stat, d1, o1, {getattr, none, {open, 1, [], follow}}, Core1),
    {[{send, o1, {read, {work, 1, _}, 1, _, 8}}], Core3} = ?CORE:submit(c1, file, d1, o1, record(read), Core2),
    {[{send, o1, {read, {work, 2, G}, ?STREAM, 16, 8}}], Core4} = ?CORE:submit(c1, {r, 16}, d1, o1, Stream(16), Core3),
    {[], Core5} = ?CORE:reply(d1, {work, 2, G}, held, Core4),
    ?assertMatch(#{held := 18, queued := 1}, ?CORE:info(Core5)),
    {[{reply, c1, {r, 0}, {ok, <<"x">>}}, {send, o1, {read, {wait, 0, _}, ?STREAM, 16, 8}}], Core6} =
        ?CORE:reply(d1, {wait, 0, 1}, {ok, <<"x">>}, Core5),
    ?assertMatch(#{held := 18, queued := 0}, ?CORE:info(Core6)).

%% Design, Tests: "A flush", the sender's half: a cancel of a held read on a
%% wait entry is one cancel to its owner, and the owner's eintr frees the
%% entry; a cancel that reaches a read on a work entry marks it, and the
%% owner's held answers it eintr, never sent again; a cancel of a held read
%% waiting for a wait entry answers it eintr at once; and a caller's end
%% sends none of its held records again.
a_cancel_finds_a_held_read_where_it_is_test() ->
    Stream = fun(Offset) -> {read, none, ?STREAM, Offset, 8} end,
    {_, C1} = ?CORE:submit(c1, a, d1, o1, Stream(1), ?CORE:new(1)),
    {[{send, o1, {read, {wait, 0, 1}, _, _, _}}], C2} = ?CORE:reply(d1, {work, 0, 0}, held, C1),
    {[{send, o1, {cancel, {wait, 0, 1}}}], C3} = ?CORE:cancel(c1, a, C2),
    {[], C3} = ?CORE:cancel(c1, a, C3),
    {[{send, o1, {read, {work, 0, 2}, _, _, _}}], C4} = ?CORE:submit(c1, b, d1, o1, Stream(2), C3),
    {[], C5} = ?CORE:cancel(c1, b, C4),
    {[{reply, c1, b, {error, eintr}}], C6} = ?CORE:reply(d1, {work, 0, 2}, held, C5),
    {[{reply, c1, a, {error, eintr}} | _], C7} = ?CORE:reply(d1, {wait, 0, 1}, {error, eintr}, C6),
    ?assertMatch(#{held := 0, queued := 0}, ?CORE:info(C7)),
    {_, C8} = ?CORE:submit(c1, d, d1, o1, Stream(4), ?CORE:new(1)),
    {_, C9} = ?CORE:reply(d1, {work, 0, 0}, held, C8),
    {_, C10} = ?CORE:submit(c1, e, d1, o1, Stream(5), C9),
    {[], C11} = ?CORE:reply(d1, {work, 0, 2}, held, C10),
    ?assertMatch(#{held := 1, queued := 1}, ?CORE:info(C11)),
    {[{reply, c1, e, {error, eintr}}], C12} = ?CORE:cancel(c1, e, C11),
    ?assertMatch(#{held := 1, queued := 0}, ?CORE:info(C12)),
    {_, C13} = ?CORE:submit(c1, f, d1, o1, Stream(6), C12),
    {Ended, C14} = ?CORE:down(caller, c1, C13),
    ?assertEqual([{send, o1, {cancel, {wait, 0, 1}}}], [E || {send, _, _} = E <- Ended]),
    {[], C15} = ?CORE:reply(d1, {work, 0, 3}, held, C14),
    ?assertMatch(#{held := 1, queued := 0}, ?CORE:info(C15)).
