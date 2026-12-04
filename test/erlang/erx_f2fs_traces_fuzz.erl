%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of the host's reader of the F2FS oracle guest's traces,
%% erx_f2fs_backend_posix:traces/2 (docs/design-f2fs.md, "The Linux oracle
%% guest"), run by tools/fuzz/erx_f2fs_traces.rb. The seed is the fixed
%% workloads' traces as the guest writes them, the model's in place of
%% Linux's: no durable listing, compressed. Each round mutates the bytes, a
%% decoded trace's events, or the stated size, or sends a term past the
%% bound; the reader answers {ok, Traces}, whose every request is the host's
%% workload's and which are the seed's when the input was, or refuses with
%% {error, Why}, and makes no atom either way.

-module(erx_f2fs_traces_fuzz).
-export([run/1]).

-define(ROUNDS, 3000).
-define(MIN_ACCEPTED, ?ROUNDS div 10).
%% A trace past the reader's bound: twice its 32 MiB, as zeros, which
%% compress to a few hundred KiB.
-define(BOMB_BYTES, (64 bsl 20)).

%% The backend module, named by an external fun so that the closure of the fuzz driver
%% (tools/lib/erx/fuzz_warm.rb), which follows calls, finds its source.
backend() ->
    {module, Backend} = erlang:fun_info(fun erx_f2fs_backend_model:start/1, module),
    Backend.

run([Seed]) ->
    rand:seed(exsss, {13, 12, list_to_integer(Seed)}),
    ok = erx_fuzz_warm:closure(?MODULE),
    Corpus = [{Ops, erx_f2fs_interp:run(Cell#{backend => backend()}, Ops)}
              || {Label, Cell, Ops} <- erx_f2fs_workload:corpus(), lists:member(Label, ["directories", "files"])],
    Workloads = [Ops || {Ops, _} <- Corpus],
    Traces = [as_the_guest_writes(Trace) || {_, Trace} <- Corpus],
    {ok, Traces} = erx_f2fs_backend_posix:traces(encoded(Traces), Workloads),
    Bomb = encoded([(hd(Traces))#{image := <<0:(?BOMB_BYTES * 8)>>} | tl(Traces)]),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS),
                             round_of(case_of(Traces, Bomb), Workloads, Traces) =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

%% A model trace as erx_f2fs_backend_posix's: its committed version never
%% moves from 0, and no event holds a durable listing.
as_the_guest_writes(#{events := Events} = Trace) ->
    Trace#{started := 0, events := [maps:remove(durable, Event#{committed := 0}) || Event <- Events]}.

encoded(Traces) -> term_to_binary(Traces, [compressed]).

%% Each round's input and what the reader must answer: the seed's traces,
%% a refusal named, or either (any).
round_of({Bytes, Expected}, Workloads, Traces) ->
    Atoms = erlang:system_info(atom_count),
    Said = erx_f2fs_backend_posix:traces(Bytes, Workloads),
    erlang:system_info(atom_count) =:= Atoms orelse error({atoms_made, Said}),
    case {Said, Expected} of
        {{ok, Read}, _} ->
            [Op || #{events := Events} <- Read, #{op := Op} <- Events] =:= lists:append(Workloads)
                orelse error(accepted_foreign_ops),
            Expected =:= too_large andalso error(accepted_over_bound),
            Expected =:= not_the_workload andalso error(accepted_foreign_ops),
            Expected =:= misshapen andalso error(accepted_misshapen),
            Expected =:= seed andalso Read =/= Traces andalso error({not_the_seed, Read}),
            accepted;
        {{error, _}, not_the_workload} -> refused;
        {{error, too_large}, too_large} -> refused;
        {{error, _}, misshapen} -> refused;
        {{error, _}, any} -> refused;
        _ -> error({unexpected, Expected, Said})
    end.

case_of(Traces, Bomb) ->
    case rand:uniform(8) of
        1 -> {encoded(Traces), seed};
        2 -> {mutated(encoded(Traces)), any};
        3 -> {mutated(term_to_binary(Traces)), any};
        4 -> {encoded(other_request(Traces)), not_the_workload};
        5 -> {encoded(dropped_event(Traces)), not_the_workload};
        6 -> {Bomb, too_large};
        7 -> {stated_size(encoded(Traces)), any};
        8 -> {encoded(reshaped(Traces)), misshapen}
    end.

%% A byte flipped, the input cut short, or bytes inserted.
mutated(Bytes) ->
    At = rand:uniform(byte_size(Bytes)) - 1,
    <<Head:At/binary, Byte, Tail/binary>> = Bytes,
    case rand:uniform(3) of
        1 -> <<Head/binary, (Byte bxor rand:uniform(255)), Tail/binary>>;
        2 -> Head;
        3 -> <<Head/binary, (rand:bytes(rand:uniform(16)))/binary, Byte, Tail/binary>>
    end.

%% One event's request replaced by another of its workload's.
other_request(Traces) ->
    on_a_trace(Traces, fun(#{events := Events} = Trace) ->
                               Ops = lists:usort([Op || #{op := Op} <- Events]),
                               At = rand:uniform(length(Events)),
                               #{op := Op} = Event = lists:nth(At, Events),
                               Other = pick([O || O <- Ops, O =/= Op]),
                               Trace#{events := replace(At, Event#{op := Other}, Events)}
                       end).

dropped_event(Traces) ->
    on_a_trace(Traces, fun(#{events := Events} = Trace) ->
                               At = rand:uniform(length(Events)),
                               Trace#{events := lists:sublist(Events, At - 1) ++ lists:nthtail(At, Events)}
                       end).

%% A trace or event with a key added, dropped or retyped, or a reply no
%% call gives.
reshaped(Traces) ->
    on_a_trace(Traces, fun(#{events := Events} = Trace) ->
                               At = rand:uniform(length(Events)),
                               Event = lists:nth(At, Events),
                               case rand:uniform(6) of
                                   1 -> maps:remove(final, Trace);
                                   2 -> Trace#{started := -1};
                                   3 -> Trace#{events := replace(At, Event#{durable => []}, Events)};
                                   4 -> Trace#{events := replace(At, Event#{committed := none}, Events)};
                                   5 -> Trace#{events := replace(At, maps:remove(index, Event), Events)};
                                   6 -> Trace#{events := replace(At, Event#{reply := {ok, rand:bytes(70000)}}, Events)}
                               end
                       end).

%% The compressed form's stated size changed, mostly near its own, or
%% anywhere up to 4 GiB.
stated_size(<<131, 80, Size:32, Stream/binary>>) ->
    Stated = case rand:uniform(2) of
                 1 -> max(0, Size + rand:uniform(64) - 32);
                 2 -> rand:uniform(1 bsl 32) - 1
             end,
    <<131, 80, Stated:32, Stream/binary>>.

on_a_trace(Traces, Fun) ->
    At = rand:uniform(length(Traces)),
    replace(At, Fun(lists:nth(At, Traces)), Traces).

replace(At, Element, List) -> lists:sublist(List, At - 1) ++ [Element | lists:nthtail(At, List)].

pick(List) -> lists:nth(rand:uniform(length(List)), List).
