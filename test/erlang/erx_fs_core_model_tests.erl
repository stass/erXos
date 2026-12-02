%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_core_model_tests).
-moduledoc """
The grant's core, `erx_fs_grant`, with a model keeper, explored over every
order, up to eight events long, of a set of events (docs/design-files.md,
"Verification and testing", "Waiting requests"): two reads that wait, one on each of two fids whose
handles are equal, a write answered at once on the second fid, the keeper
beginning the first read, a flush of the first read, a clunk of the first
fid, a flush of that clunk, a walk that reuses the clunked fid's number, the
keeper's answer to each read, its turn at each flush it was sent, and its
end. After each order the keeper takes every flush and answers what it still
holds, and the properties are checked.

This module is also the tree: one stream file, `s`, whose every open answers
the same handle, whose reads wait at the keeper and whose writes are answered
at once; its `clunk` counts its calls in the process dictionary.
""".

-include_lib("eunit/include/eunit.hrl").

-export([root/1, walk/3, getattr/2, open/3, read/4, write/4, readdir/4, statfs/1, clunk/2]).

-define(NOFID, 16#ffffffff).
-define(O_RDWR, 2).
-define(DEPTH, 8).
-define(EVENTS, [read2, read3, write3, begin2, flush2, clunk2, flush_clunk, walk,
                 {answer, read2}, {answer, read3}, deliver, keeper_down]).

every_order_of_the_events_keeps_the_waiting_rules_test_() ->
    {timeout, 300, fun() -> explore(?DEPTH, start(), []) end}.

%% The tree --------------------------------------------------------------

root(_) -> called(), {ok, <<"test">>, root, {16#80, 0, 1}}.
walk(root, <<"s">>, _) -> called(), {ok, s, {0, 0, 2}};
walk(_, _, _) -> {error, enoent}.
getattr(_, _) -> {ok, #{mode => 8#100666, size => 0}}.
open(s, _, _) -> called(), {ok, stream}.
read(stream, _, Count, Keeper) -> {wait, Keeper, {read, Count}}.
write(stream, Offset, Data, _) -> {ok, byte_size(Data), Offset}.
readdir(_, _, _, _) -> {ok, []}.
statfs(_) -> {error, enotsup}.
%% Each callback a request runs is counted, so the pending root's model sees that
%% nothing runs before admission.
called() -> put(calls, calls() + 1).
calls() -> case get(calls) of undefined -> 0; N -> N end.

clunk(stream, _) ->
    put(clunks, get(clunks) + 1),
    ok.

%% The world -------------------------------------------------------------

%% A grant with fids 2 and 3 opened on the stream, and an empty record of what
%% happened: the alias of each event's frame, every reply in order, the requests
%% the keeper holds (each by its keeper alias, waiting or begun), the flushes
%% sent to it not yet taken and every flush sent to it, the events used, and the reads begun.
start() ->
    put(clunks, 0),
    Keeper = spawn(fun() -> ok end),
    {ok, Core} = erx_fs_grant:new(#{module => ?MODULE, fs => {ok, Keeper}, rights => rw, client => own}),
    World = #{core => Core, keeper => Keeper, sent => #{}, replies => [], held => #{},
              inbox => [], flushed => [], used => [], begun => [], clunks => 0},
    lists:foldl(fun(Request, W) -> frame(none, Request, W) end, World,
                [{attach, 1, ?NOFID, <<"u">>, <<"test">>, 0},
                 {walk, 1, 2, [<<"s">>]}, {walk, 1, 3, [<<"s">>]},
                 {lopen, 2, ?O_RDWR}, {lopen, 3, ?O_RDWR}]).

explore(0, World, Trace) ->
    check(settle(World), Trace);
explore(Depth, World, Trace) ->
    check(settle(World), Trace),
    [explore(Depth - 1, event(Event, World), [Event | Trace])
     || Event <- ?EVENTS, enabled(Event, World)],
    ok.

enabled(deliver, #{inbox := Inbox}) -> Inbox =/= [];
enabled(Event, #{used := Used} = World) -> not lists:member(Event, Used) andalso ready(Event, World).

ready(begin2, World) -> held_state(read2, World) =:= waiting;
ready({answer, Name}, World) -> held_state(Name, World) =/= none;
ready(flush2, #{sent := Sent}) -> is_map_key(read2, Sent);
ready(flush_clunk, #{sent := Sent}) -> is_map_key(clunk2, Sent);
ready(_, _) -> true.

%% Whether the keeper holds the read Name, and if it does whether it began it.
held_state(Name, #{held := Held}) ->
    case [State || _ := {N, State} <- Held, N =:= Name] of
        [State] -> State;
        [] -> none
    end.

event(Event, #{used := Used} = World) ->
    happen(Event, World#{used := [Event | Used]}).

happen(read2, World) -> frame(read2, {read, 2, 0, 8}, World);
happen(read3, World) -> frame(read3, {read, 3, 0, 8}, World);
happen(write3, World) ->
    %% The other fid's requests run while a clunk waits: answered in their step.
    #{replies := Replies} = World1 = frame(write3, {write, 3, 0, <<"w">>}, World),
    ?assertEqual({ok, 1, 0}, reply_to(write3, World1)),
    ?assertEqual(length(maps:get(replies, World)) + 1, length(Replies)),
    World1;
happen(begin2, #{held := Held, begun := Begun} = World) ->
    [Ref] = [R || R := {read2, waiting} <- Held],
    World#{held := Held#{Ref := {read2, begun}}, begun := [read2 | Begun]};
happen(flush2, #{sent := #{read2 := Read}} = World) -> frame(flush2, {flush, Read}, World);
happen(clunk2, #{held := Held} = World) ->
    %% A clunk sends its keeper a flush of each request of its fid it holds.
    #{flushed := Flushed} = World1 = frame(clunk2, {clunk, 2}, World),
    ?assertEqual([], [Ref || Ref := {read2, _} <- Held, not lists:member(Ref, Flushed)]),
    World1;
happen(flush_clunk, #{sent := #{clunk2 := Clunk}} = World) -> frame(flush_clunk, {flush, Clunk}, World);
happen(walk, World) ->
    %% A walk to the clunked fid's number fails while the number is alive and
    %% succeeds once the clunk is answered.
    Expected = case reply_to(clunk2, World) of
                   none -> {error, einval};
                   _ -> {ok, []}
               end,
    World1 = frame(walk, {walk, 1, 2, []}, World),
    ?assertEqual(Expected, reply_to(walk, World1)),
    World1;
happen({answer, Name}, #{held := Held} = World) ->
    [Ref] = [R || R := {N, _} <- Held, N =:= Name],
    keeper_answers(Ref, {ok, <<"k">>}, World);
happen(deliver, #{inbox := [Ref | Rest], held := Held} = World) ->
    %% The keeper answers a waiting request eintr at its flush; a begun one is
    %% answered when its effect ends, and one already answered needs nothing.
    case Held of
        #{Ref := {_, waiting}} -> keeper_answers(Ref, {error, eintr}, World#{inbox := Rest});
        #{} -> World#{inbox := Rest}
    end;
happen(keeper_down, #{held := Held, keeper := Keeper} = World) ->
    lists:foldl(fun(Ref, W) -> perform(erx_fs_grant:down(Ref, Keeper, core(W)), none, W) end,
                World#{held := #{}, inbox := []}, lists:sort(maps:keys(Held))).

keeper_answers(Ref, Result, #{held := Held, inbox := Inbox} = World) ->
    W = World#{held := maps:remove(Ref, Held), inbox := Inbox -- [Ref]},
    perform(erx_fs_grant:answered(Ref, Result, core(W)), none, W).

%% Every flush the keeper was sent is taken, then every request it still holds
%% is answered.
settle(#{inbox := [_ | _]} = World) ->
    settle(happen(deliver, World));
settle(#{held := Held} = World) when map_size(Held) > 0 ->
    settle(keeper_answers(lists:min(maps:keys(Held)), {ok, <<"k">>}, World));
settle(World) ->
    World.

%% The shell -------------------------------------------------------------

frame(Name, Request, #{sent := Sent} = World) ->
    Alias = make_ref(),
    Named = case Name of
                none -> World;
                _ -> World#{sent := Sent#{Name => Alias}}
            end,
    perform(erx_fs_grant:handle_frame({erx_9p, Alias, self(), Request}, core(Named)), Name, Named).

%% The core's effects, performed as erx_fs performs them; a flush reaches the
%% keeper only for a request it holds. A step that ran the tree's clunk ran it
%% after the first fid's read was answered.
perform({Effects, Core}, _, World) ->
    Done = lists:foldl(fun effect/2, World#{core := Core}, Effects),
    Clunks = get(clunks),
    case Clunks > maps:get(clunks, World) of
        true -> ?assertNotEqual(none, read_settled(Done));
        false -> ok
    end,
    Done#{clunks := Clunks}.

effect({reply, Alias, Reply}, #{replies := Replies} = World) ->
    World#{replies := Replies ++ [{Alias, Reply}]};
effect({monitor, Pid}, World) ->
    World#{core := erx_fs_grant:monitored(Pid, make_ref(), core(World))};
effect({demonitor, _}, World) ->
    World;
effect({wait, Alias, _, {read, _}}, #{held := Held, sent := Sent} = World) ->
    [Name] = [N || N := A <- Sent, A =:= Alias],
    Ref = make_ref(),
    World#{core := erx_fs_grant:waiting(Alias, Ref, core(World)), held := Held#{Ref => {Name, waiting}}};
effect({flush, _, Ref}, #{held := Held, inbox := Inbox, flushed := Flushed} = World) ->
    ?assert(is_map_key(Ref, Held)),
    World#{inbox := Inbox ++ [Ref], flushed := [Ref | Flushed]}.

%% The world's core, about to be called: the tree's count of clunks is set to the
%% world's, since the exploration returns to earlier worlds.
core(#{core := Core, clunks := Clunks}) ->
    put(clunks, Clunks),
    Core.

%% The properties ----------------------------------------------------------

check(#{sent := Sent, replies := Replies, begun := Begun} = World, Trace) ->
    try
        %% Every request is answered exactly once.
        [?assertEqual({Name, 1}, {Name, length([R || {A, R} <- Replies, A =:= Alias])})
         || Name := Alias <- Sent],
        %% A flush is answered after its request, the clunk's after the clunk.
        [?assert(position(Of, World) < position(Flush, World))
         || {Flush, Of} <- [{flush2, read2}, {flush_clunk, clunk2}], is_map_key(Flush, Sent)],
        %% A clunk is answered after its fid's read sent before it.
        [?assert(position(read2, World) < position(clunk2, World))
         || sent_before(read2, clunk2, World)],
        %% Each fid's clunk runs once: the first fid's, if it was clunked.
        ?assertEqual(length([clunk2 || is_map_key(clunk2, Sent)]), maps:get(clunks, World)),
        %% A clunk of one fid answers no request of the other, and a begun
        %% request is answered only with the keeper's answer or eio.
        [?assert(lists:member(reply_to(Name, World), [{ok, <<"k">>}, {error, eio}]))
         || Name <- [read3 | Begun], is_map_key(Name, Sent)]
    catch
        error:Failure -> erlang:error({Failure, lists:reverse(Trace)})
    end.

reply_to(Name, #{sent := Sent, replies := Replies}) ->
    case [R || {A, R} <- Replies, A =:= maps:get(Name, Sent, none)] of
        [Reply | _] -> Reply;
        [] -> none
    end.

%% The first fid's read's reply, none while it waits; read_settled is answered
%% for a read never sent too.
read_settled(#{sent := Sent} = World) when is_map_key(read2, Sent) -> reply_to(read2, World);
read_settled(_) -> settled.

position(Name, #{sent := Sent, replies := Replies}) ->
    #{Name := Alias} = Sent,
    length(lists:takewhile(fun({A, _}) -> A =/= Alias end, Replies)).

sent_before(First, Second, #{used := Used}) ->
    lists:member(First, Used) andalso lists:member(Second, Used)
        andalso length(lists:takewhile(fun(E) -> E =/= First end, Used))
                > length(lists:takewhile(fun(E) -> E =/= Second end, Used)).

%% The pending root ----------------------------------------------------------
%%
%% The same core from a pending root (docs/design-startup.md, "Tests";
%% docs/design-files.md, "A mint's grant runs nothing until its root is
%% admitted"), with `in_flight` 3, explored over every order, up to
%% ?PENDING_DEPTH events long, of: a walk from NOFID to fid 5 by an owner of its
%% own, its open, two reads of it, a flush of the second read, a frame on the
%% first read's live alias, a clunk of a fid no request names, a clunk of fid 5,
%% the outcome `{ok, Keeper}` or `none`, the client's end and the walk owner's
%% end. Once the outcome has come the keeper answers every read it holds, and
%% then the properties are checked: no callback runs before admission; admission
%% answers the held requests exactly as a serving grant answers the same frames
%% sent to it in the same order; every request is answered at most once, and
%% exactly once unless the grant ended; a flush is answered after its request;
%% the clunk of a fid no request names is ebadf.

-define(PENDING_DEPTH, 7).
-define(PENDING_EVENTS, [walk5, open5, read_a, read_b, flush_b, dup_a, clunk9, clunk5,
                         outcome, none, client_end, owner_end]).

every_order_from_a_pending_root_answers_as_a_serving_grant_test_() ->
    {timeout, 300, fun() -> pending_explore(?PENDING_DEPTH, pending_start(), []) end}.

pending_start() ->
    put(calls, 0),
    put(clunks, 0),
    {ok, Core} = erx_fs_grant:new(pending_options(#{tree => <<"test">>})),
    #{core => Core, keeper => spawn(fun() -> ok end), owner => spawn(fun() -> ok end),
      owner_ended => false, owner_monitor => none, phase => pending, sent => #{}, order => [],
      replies => [], held => #{}, used => []}.

pending_options(Root) ->
    Root#{module => ?MODULE, rights => rw, client => own, in_flight => 3}.

pending_explore(Depth, World, Trace) ->
    pending_check(pending_settle(World), Trace),
    [pending_explore(Depth - 1, pending_event(Event, World), [Event | Trace])
     || Depth > 0, Event <- ?PENDING_EVENTS, pending_enabled(Event, World)],
    ok.

pending_enabled(_, #{phase := ended}) -> false;
pending_enabled(Event, #{used := Used} = World) ->
    not lists:member(Event, Used) andalso pending_ready(Event, World).

pending_ready(flush_b, #{sent := Sent}) -> is_map_key(read_b, Sent);
pending_ready(dup_a, #{sent := Sent, phase := Phase} = World) ->
    Phase =:= pending andalso is_map_key(read_a, Sent) andalso not answered(maps:get(read_a, Sent), World);
pending_ready(Outcome, #{phase := Phase}) when Outcome =:= outcome; Outcome =:= none -> Phase =:= pending;
pending_ready(owner_end, #{sent := Sent}) -> is_map_key(walk5, Sent);
pending_ready(_, _) -> true.

pending_event(Event, #{used := Used} = World) ->
    pending_happen(Event, World#{used := [Event | Used]}).

pending_happen(walk5, #{owner := Owner} = World) ->
    pending_frame(walk5, Owner, {walk, ?NOFID, 5, [<<"s">>]}, World);
pending_happen(open5, World) -> pending_frame(open5, self(), {lopen, 5, ?O_RDWR}, World);
pending_happen(read_a, World) -> pending_frame(read_a, self(), {read, 5, 0, 8}, World);
pending_happen(read_b, World) -> pending_frame(read_b, self(), {read, 5, 0, 8}, World);
pending_happen(flush_b, #{sent := #{read_b := Read}} = World) ->
    pending_frame(flush_b, self(), {flush, Read}, World);
pending_happen(dup_a, #{sent := #{read_a := Alias}} = World) ->
    %% A second frame on the first read's alias: dropped while that alias is live.
    pending_send(Alias, self(), {statfs, 5}, World);
pending_happen(clunk9, World) -> pending_frame(clunk9, self(), {clunk, 9}, World);
pending_happen(clunk5, World) -> pending_frame(clunk5, self(), {clunk, 5}, World);
pending_happen(outcome, #{keeper := Keeper} = World) ->
    Expected = serving_answers(World),
    {ok, Rooted} = erx_fs_grant:admit_root({ok, Keeper}, pending_core(World)),
    #{replies := Before} = World,
    {#{replies := After} = Admitted, Waits} = run_held(World#{core := Rooted, phase := serving}, []),
    ?assertEqual(Expected, {lists:nthtail(length(Before), After), Waits}),
    owner_down_if_ended(Admitted);
pending_happen(none, World) ->
    World#{phase := ended};
pending_happen(client_end, World) ->
    (pending_perform(erx_fs_grant:client_ended(pending_core(World)), World))#{phase := ended};
pending_happen(owner_end, World) ->
    owner_down_if_ended(World#{owner_ended := true}).

%% The answers a serving grant gives the frames the pending grant holds at its
%% outcome, sent to it in the same order: the replies, then the reads it hands
%% its keeper, by alias.
serving_answers(#{keeper := Keeper, order := Order} = World) ->
    {ok, Serving} = erx_fs_grant:new(pending_options(#{fs => {ok, Keeper}})),
    %% Held: each alias's first frame that has had no answer; a second frame on a
    %% live alias was dropped.
    Held = [Frame || {Alias, _, _} = Frame <- first_frames(lists:reverse(Order)), not answered(Alias, World)],
    {_, Replies, Waits} =
        lists:foldl(fun({Alias, Owner, Request}, {C, R, W}) ->
                            {Effects, C1} = erx_fs_grant:handle_frame({erx_9p, Alias, Owner, Request}, C),
                            {lists:foldl(fun serving_effect/2, C1, Effects),
                             R ++ [{A, Reply} || {reply, A, Reply} <- Effects],
                             W ++ waits({Effects, C1})}
                    end, {Serving, [], []}, Held),
    {Replies, Waits}.

serving_effect({monitor, Pid}, Core) -> erx_fs_grant:monitored(Pid, make_ref(), Core);
serving_effect({wait, Alias, _, _}, Core) -> erx_fs_grant:waiting(Alias, make_ref(), Core);
serving_effect(_, Core) -> Core.

first_frames(Frames) ->
    lists:foldl(fun({Alias, _, _} = Frame, Kept) ->
                        case lists:keymember(Alias, 1, Kept) of
                            true -> Kept;
                            false -> Kept ++ [Frame]
                        end
                end, [], Frames).

answered(Alias, #{replies := Replies}) ->
    lists:keymember(Alias, 1, Replies).

waits({Effects, _}) -> [Alias || {wait, Alias, _, _} <- Effects].

%% The held requests run one step at a time, each step's effects performed before the
%% next, with the aliases handed to the keeper.
run_held(World, Waits) ->
    case erx_fs_grant:next_held(pending_core(World)) of
        none -> {World, Waits};
        Step -> run_held(pending_perform(Step, World), Waits ++ waits(Step))
    end.

%% The walk owner's end reaches the grant as its monitor's DOWN once the grant
%% monitors it; an owner that ended before the walk ran is seen at its monitor.
owner_down_if_ended(#{owner_ended := true, owner_monitor := Ref, owner := Owner, phase := serving} = World)
  when is_reference(Ref) ->
    pending_perform(erx_fs_grant:down(Ref, Owner, pending_core(World)), World#{owner_monitor := downed});
owner_down_if_ended(World) ->
    World.

pending_frame(Name, Owner, Request, #{sent := Sent} = World) ->
    Alias = make_ref(),
    pending_send(Alias, Owner, Request, World#{sent := Sent#{Name => Alias}}).

%% A frame the grant takes; while its root is pending, no callback runs for it.
pending_send(Alias, Owner, Request, #{order := Order, phase := Phase} = World) ->
    Frame = {erx_9p, Alias, Owner, Request},
    put(calls, 0),
    Step = erx_fs_grant:handle_frame(Frame, pending_core(World)),
    [?assertEqual(0, calls()) || Phase =:= pending],
    pending_perform(Step, World#{order := [{Alias, Owner, Request} | Order]}).

pending_perform({Effects, Core}, World) ->
    lists:foldl(fun pending_effect/2, World#{core := Core}, Effects).

pending_effect({reply, Alias, Reply}, #{replies := Replies} = World) ->
    World#{replies := Replies ++ [{Alias, Reply}]};
pending_effect({monitor, Pid}, #{owner := Pid} = World) ->
    Ref = make_ref(),
    World#{core := erx_fs_grant:monitored(Pid, Ref, pending_core(World)), owner_monitor := Ref};
pending_effect({monitor, Pid}, World) ->
    World#{core := erx_fs_grant:monitored(Pid, make_ref(), pending_core(World))};
pending_effect({wait, Alias, _, _}, #{held := Held} = World) ->
    Ref = make_ref(),
    World#{core := erx_fs_grant:waiting(Alias, Ref, pending_core(World)), held := Held#{Ref => Alias}};
pending_effect(_, World) ->
    World.

pending_core(#{core := Core, clunks := Clunks}) ->
    put(clunks, Clunks),
    Core;
pending_core(#{core := Core}) ->
    Core.

%% The outcome comes if it has not, then the walk owner's end if it ended, then the
%% keeper answers every read it holds.
pending_settle(#{phase := pending} = World) ->
    pending_settle(pending_happen(outcome, World));
pending_settle(#{phase := serving, held := Held} = World) when map_size(Held) > 0 ->
    Ref = lists:min(maps:keys(Held)),
    W = World#{held := maps:remove(Ref, Held)},
    pending_settle(pending_perform(erx_fs_grant:answered(Ref, {ok, <<"k">>}, pending_core(W)), W));
pending_settle(World) ->
    World.

pending_check(#{sent := Sent, replies := Replies, phase := Phase} = World, Trace) ->
    try
        Counts = [{Name, length([R || {A, R} <- Replies, A =:= Alias])} || Name := Alias <- Sent],
        %% Every request is answered at most once, and once unless the grant ended.
        [?assert(Count =< 1) || {_, Count} <- Counts],
        [?assertEqual({Name, 1}, {Name, Count}) || {Name, Count} <- Counts, Phase =/= ended],
        %% A flush is answered after its request.
        [?assert(pending_position(read_b, World) < pending_position(flush_b, World))
         || Phase =/= ended, is_map_key(flush_b, Sent)],
        %% The clunk of a fid no request names finds no fid.
        [?assertEqual({error, ebadf}, pending_reply(clunk9, World)) || Phase =/= ended, is_map_key(clunk9, Sent)]
    catch
        error:Failure -> erlang:error({Failure, lists:reverse(Trace)})
    end.

pending_reply(Name, #{sent := Sent, replies := Replies}) ->
    hd([R || {A, R} <- Replies, A =:= maps:get(Name, Sent)]).

pending_position(Name, #{sent := Sent, replies := Replies}) ->
    #{Name := Alias} = Sent,
    length(lists:takewhile(fun({A, _}) -> A =/= Alias end, Replies)).

%% Endings held while the root is pending -------------------------------------
%%
%% A clunk or a remove of a fid a held request names is held behind it, once:
%% a further ending of that fid would find no fid at a serving grant, so it is
%% answered ebadf at once and holds nothing, which bounds what endings the hold
%% keeps by the fids its window's requests name. A flush of a held ending does
%% not cancel it: it is answered after the clunk runs, as at a serving grant.

held_endings_of_one_fid_hold_one_test() ->
    {World, Walk} = held_send({walk, ?NOFID, 5, [<<"s">>]}, held_start()),
    {World1, Clunk} = held_send({clunk, 5}, World),
    {World2, Again} = lists:foldl(fun(Request, {W, As}) ->
                                          {W1, A} = held_send(Request, W),
                                          {W1, [A | As]}
                                  end, {World1, []}, lists:duplicate(50, {clunk, 5}) ++ [{remove, 5}]),
    ?assertEqual([{A, {error, ebadf}} || A <- lists:reverse(Again)], held_replies(World2)),
    ?assertMatch(#{held := 2}, erx_fs_grant:info(held_core(World2))),
    #{replies := Replies} = held_admit(World2),
    ?assertMatch([{Walk, {ok, _}}, {Clunk, ok}], lists:nthtail(length(Again), Replies)).

a_flush_of_a_held_clunk_is_answered_after_the_clunk_test() ->
    {World, Walk} = held_send({walk, ?NOFID, 5, [<<"s">>]}, held_start()),
    {World1, Clunk} = held_send({clunk, 5}, World),
    {World2, Flush} = held_send({flush, Clunk}, World1),
    ?assertEqual([], held_replies(World2)),
    #{replies := Replies} = held_admit(World2),
    ?assertMatch([{Walk, {ok, _}}, {Clunk, ok}, {Flush, ok}], Replies).

%% A flush that cancels the last held request naming a held ending's fid runs that
%% ending at once, on the empty fid table, as a serving grant answers a clunk of a fid
%% no request made: so a client that holds a clunk behind each walk and then flushes
%% the walk leaves nothing held.
a_flush_of_the_request_an_ending_waits_behind_runs_the_ending_test() ->
    World = lists:foldl(fun(Fid, W) ->
                                {W1, Walk} = held_send({walk, ?NOFID, Fid, [<<"s">>]}, W),
                                {W2, Clunk} = held_send({clunk, Fid}, W1),
                                {W3, Flush} = held_send({flush, Walk}, W2),
                                ?assertEqual([{Walk, {error, eintr}}, {Clunk, {error, ebadf}}, {Flush, ok}],
                                             lists:nthtail(length(held_replies(W)), held_replies(W3))),
                                W3
                        end, held_start(), lists:seq(5, 104)),
    ?assertMatch(#{held := 0, in_flight := 0, aliases := 0}, erx_fs_grant:info(held_core(World))).

held_start() ->
    put(calls, 0),
    put(clunks, 0),
    {ok, Core} = erx_fs_grant:new(pending_options(#{tree => <<"test">>})),
    #{core => Core, replies => []}.

held_core(#{core := Core}) -> Core.

held_replies(#{replies := Replies}) -> Replies.

held_send(Request, World) ->
    Alias = make_ref(),
    {held_perform(erx_fs_grant:handle_frame({erx_9p, Alias, self(), Request}, held_core(World)), World), Alias}.

held_perform({Effects, Core}, World) ->
    lists:foldl(fun({reply, Alias, Reply}, #{replies := Replies} = W) -> W#{replies := Replies ++ [{Alias, Reply}]};
                   ({monitor, Pid}, #{core := C} = W) -> W#{core := erx_fs_grant:monitored(Pid, make_ref(), C)};
                   (_, W) -> W
                end, World#{core := Core}, Effects).

held_admit(World) ->
    {ok, Rooted} = erx_fs_grant:admit_root({ok, spawn(fun() -> ok end)}, held_core(World)),
    held_run(World#{core := Rooted}).

held_run(World) ->
    case erx_fs_grant:next_held(held_core(World)) of
        none -> World;
        Step -> held_run(held_perform(Step, World))
    end.
