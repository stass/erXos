%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_hostlink_9p_exhaustive).
-moduledoc """
The exhaustive test of the host link's 9P bridge core, `erx_hostlink_9p`, run
by test/host/erx_hostlink_9p_exhaustive_test.rb on stock's emulator.

It enumerates every interleaving of a host and one owner over a small bound,
from a session with fid 1 attached: the host sends getattrs of fid 1,
flushes of a tag in use (at most two for each request, a flush of a flush
counted for the request it ends in) and one `version`, within a budget of
messages and always on its lowest free tag; the owner answers any record it
holds in any order, a getattr well formed or malformed, takes a cancel by
answering its record `eintr` if it still holds it, and may end once. Each
configuration sets the bridge's bounds small, so the bound paths are part
of the enumeration.

On every trace it checks, as the host and the owner see the bridge:

* (a) no tag is answered while not in use, so none twice (`tag_not_in_use`);
* (b) whenever the owner holds nothing, every message the bridge admitted is
  answered (`unanswered`);
* (c) a flush is answered after the request it names and after every
  earlier flush of it (`flush_before_its_target`, `flush_out_of_order`);
* (d) the requests and tags in use stay within the bounds, and the bridge's
  derived counts agree with what the owner holds (`out_of_bounds`,
  `count_mismatch`);
* (e) a `version` is answered only once the owner holds no record of the
  session it ends (`version_before_its_records`), and nothing it ended is
  answered after it, as (a) checks.
""".

-export([run/0]).

-define(MSIZE, 8192).
-define(NOFID, 16#ffffffff).
-define(VERSION_TAG, 16#ffff).
-define(FLUSHES_PER_REQUEST, 2).
-define(TAGS, [1, 2, 3]).
-define(QID, {16#80, 0, 1}).

%% The owner holds records and cancels by reference; each host tag in use names
%% a request, or a flush with the request it ends in and its place in the order.
-record(world, {bridge,
                owner :: pid(),
                held = [] :: [{reference(), tuple()}],
                host = #{} :: #{non_neg_integer() => request | {flush, non_neg_integer(), pos_integer()}},
                flushes = #{} :: #{non_neg_integer() => non_neg_integer()},
                next = 1 :: pos_integer(),
                budget :: non_neg_integer(),
                version = true :: boolean(),
                down = true :: boolean(),
                limits :: {pos_integer(), pos_integer()},
                trace = [] :: list()}).

-define(CONFIGURATIONS, [{1, 2, 5}, {2, 2, 5}, {3, 6, 5}, {2, 4, 5}, {3, 3, 6}]).

run() ->
    lists:foreach(fun({Requests, Tags, Budget}) ->
                          {Traces, Steps} = explore(start(Requests, Tags, Budget), {0, 0}),
                          io:format("exhaustive: requests ~b tags ~b budget ~b: ~b traces, ~b steps ok~n",
                                    [Requests, Tags, Budget, Traces, Steps])
                  end, ?CONFIGURATIONS).

start(Requests, Tags, Budget) ->
    Owner = spawn(fun() -> ok end),
    Trees = fun(_) -> {ok, {Owner, 1}, <<"t">>} end,
    B0 = erx_hostlink_9p:new(#{trees => Trees, ref => fun make_ref/0, clock => fun() -> {0, 0} end,
                               requests => Requests, tags => Tags}),
    W0 = #world{bridge = B0, owner = Owner, budget = Budget, limits = {Requests, Tags}},
    W1 = host(?VERSION_TAG, {version, ?MSIZE, <<"9P2000.L">>}, W0#world{host = #{?VERSION_TAG => request}}),
    W2 = host(0, {attach, 1, ?NOFID, <<"u">>, <<"t">>, 0}, W1#world{host = #{0 => request}}),
    [{Ref, _}] = W2#world.held,
    owner_reply(Ref, {ok, 0, [?QID]}, W2).

%% Depth first over every move; a leaf is a world with no move left.
explore(W, {Traces, Steps}) ->
    case moves(W) of
        [] ->
            leaf(W),
            {Traces + 1, Steps};
        Moves ->
            lists:foldl(fun(Move, {T, S}) -> explore(Move(), {T, S + 1}) end, {Traces, Steps}, Moves)
    end.

moves(#world{budget = Budget, host = Host, held = Held, down = Down, version = Version} = W) ->
    Free = [T || T <- ?TAGS, not is_map_key(T, Host)],
    Sends = case {Budget > 0 andalso not is_map_key(?VERSION_TAG, Host), Free} of
                {true, [Tag | _]} ->
                    [fun() -> host(Tag, {getattr, 1, 1}, spend(Tag, request, W)) end]
                    ++ [fun() -> host(Tag, {flush, Old}, spend(Tag, flush_of(Old, W), W)) end
                        || Old := _ <- Host, flushable(Old, W)]
                    ++ [fun() -> host(?VERSION_TAG, {version, ?MSIZE, <<"9P2000.L">>}, versioning(W)) end
                        || Version];
                _ ->
                    []
            end,
    Answers = lists:append([answers(Entry, W) || Entry <- Held]),
    Ends = [fun() -> step({owner_down, W#world.owner}, W#world{held = [], down = false}) end || Down, Held =/= []],
    Sends ++ Answers ++ Ends.

%% What the owner may do with one entry it holds.
answers({Ref, {getattr, _, _}}, W) ->
    [fun() -> owner_reply(Ref, {ok, attr()}, W) end, fun() -> owner_reply(Ref, malformed, W) end];
answers({Ref, {close, _, _}}, W) ->
    [fun() -> owner_reply(Ref, ok, W) end];
answers({Ref, {cancel, Target}}, #world{held = Held} = W) ->
    Dropped = W#world{held = lists:keydelete(Ref, 1, Held)},
    case lists:keymember(Target, 1, Held) of
        true -> [fun() -> owner_reply(Target, {error, eintr}, Dropped) end];
        false -> [fun() -> Dropped end]
    end.

owner_reply(Ref, Reply, #world{held = Held} = W) ->
    step({reply, Ref, Reply}, W#world{held = lists:keydelete(Ref, 1, Held)}).

attr() ->
    #{valid => 1, mode => 8#40755, uid => 0, gid => 0, nlink => 1, rdev => 0, qid => ?QID, size => 0,
      blksize => 4096, blocks => 0, atime => {0, 0}, mtime => {0, 0}, ctime => {0, 0}, btime => {0, 0},
      gen => 0, data_version => 0}.

%% A flush of Old ends in the request Old names; a request takes at most two.
flush_of(Old, #world{host = Host, next = Next}) ->
    case map_get(Old, Host) of
        request -> {flush, Old, Next};
        {flush, Target, _} -> {flush, Target, Next}
    end.

flushable(Old, #world{flushes = Flushes} = W) ->
    {flush, Target, _} = flush_of(Old, W),
    maps:get(Target, Flushes, 0) < ?FLUSHES_PER_REQUEST.

spend(Tag, What, #world{host = Host, budget = Budget, next = Next, flushes = Flushes} = W) ->
    Flushes1 = case What of
                   {flush, Target, _} -> maps:update_with(Target, fun(N) -> N + 1 end, 1, Flushes);
                   request -> Flushes
               end,
    W#world{host = Host#{Tag => What}, budget = Budget - 1, next = Next + 1, flushes = Flushes1}.

%% A version ends every tag in use: the host awaits none of their replies.
versioning(#world{budget = Budget} = W) ->
    W#world{host = #{?VERSION_TAG => request}, flushes = #{}, budget = Budget - 1, version = false}.

%% A message the bridge discards at the tags bound is never answered, so the
%% host does not await it.
host(Tag, Request, #world{bridge = B} = W) ->
    Full = fun(Bridge) -> maps:get(tags_full, maps:get(counts, erx_hostlink_9p:info(Bridge)), 0) end,
    W1 = step({host, erx_9p:encode(Tag, Request)}, W),
    case Full(W1#world.bridge) > Full(B) of
        true -> W1#world{host = maps:remove(Tag, W1#world.host)};
        false -> W1
    end.

step(Event, #world{bridge = B, trace = Trace} = W) ->
    {B1, Effects} = erx_hostlink_9p:step(Event, B),
    W1 = lists:foldl(fun effect/2, W#world{bridge = B1, trace = [Event | Trace]}, Effects),
    bounds(W1),
    W1.

effect({host, Bytes}, #world{host = Host, held = Held} = W) ->
    {ok, Tag, {reply, Operation, _}} = erx_9p:decode(Bytes, ?MSIZE),
    case Host of
        #{Tag := {flush, Target, Seq}} ->
            is_map_key(Target, Host) andalso fail(flush_before_its_target, W),
            [fail(flush_out_of_order, W) || _ := {flush, T, S} <- Host, T =:= Target, S < Seq],
            W#world{host = maps:remove(Tag, Host)};
        #{Tag := request} ->
            Records = [R || {_, R} <- Held, element(1, R) =/= close, element(1, R) =/= cancel],
            (Operation =:= version andalso Records =/= []) andalso fail(version_before_its_records, W),
            W#world{host = maps:remove(Tag, Host)};
        #{} ->
            fail(tag_not_in_use, W)
    end;
effect({record, Owner, Ref, Record}, #world{owner = Owner, held = Held} = W) ->
    W#world{held = Held ++ [{Ref, Record}]};
effect({cancel, Owner, Ref}, #world{owner = Owner, held = Held} = W) ->
    W#world{held = Held ++ [{make_ref(), {cancel, Ref}}]};
effect({monitor, Owner}, #world{owner = Owner} = W) ->
    W.

bounds(#world{bridge = B, held = Held, limits = {Requests, Tags}} = W) ->
    #{requests := R, tags := T, awaited := A, closing := C} = erx_hostlink_9p:info(B),
    (R =< Requests andalso T =< Tags) orelse fail(out_of_bounds, W),
    A + C =:= length([R1 || {_, R1} <- Held, element(1, R1) =/= cancel]) orelse fail(count_mismatch, W).

leaf(#world{host = Host} = W) ->
    map_size(Host) =:= 0 orelse fail(unanswered, W).

fail(Why, #world{trace = Trace}) ->
    erlang:error({Why, lists:reverse(Trace)}).
