%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_g5).
-moduledoc """
Gate G5's workload (tools/lib/erx/bench_g5.rb; docs/plan.md, G5) in an
app's session: the one application of two fixture packages, `g5emu`, whose
declaration leaves `runtime` out, and `g5jit`, which declares `runtime jit`
(property 21 of docs/design-system.md). Each package holds its own name in
`share/package` and the run's plan in `share/plan`, `{Length, Samples}.`,
both of which the harness writes before it packs it.

`start/2` takes the time since the runtime started, which spans the
session's boot up to this application's start, and its process measures
and logs one line: the package's name, then one term of integers and the
flavour's atom, in the order of `BenchG5::SCALARS` and `BenchG5::WORKLOADS`:

    erx_g5: g5jit {g5,jit,Start,Modules,Bytes,Prepare,Refused,Total,Code,System,Processes,[..],[..],[..],[..]}

The process then waits, so the app stays running until the harness stops
its session and its start row does not restart it.
""".

-behaviour(application).

-export([start/2, stop/1, line/4]).

-define(PACKAGE, "/app/share/package").
-define(PLAN, "/app/share/plan").

-doc false.
start(_Type, _Args) ->
    Start = erlang:convert_time_unit(erlang:monotonic_time() - erlang:system_info(start_time),
                                     native, microsecond),
    {ok, spawn_link(fun() -> report(Start) end)}.

-doc false.
stop(_State) ->
    ok.

report(Start) ->
    {ok, Package} = file:read_file(?PACKAGE),
    {ok, [{Length, Samples}]} = file:consult(?PLAN),
    logger:notice("~ts", [line(string:trim(Package), Start, Length, Samples)]),
    receive after infinity -> ok end.

-doc """
The line a session logs: the package's name, then the measurement's term on one line,
as the harness's BenchG5::LINE reads it. The host test of BenchG5 calls it.
""".
-spec line(unicode:chardata(), non_neg_integer(), pos_integer(), pos_integer()) -> unicode:chardata().
line(Package, Start, Length, Samples) ->
    io_lib:format("erx_g5: ~ts ~w", [Package, measure(Start, Length, Samples)]).

%% The loaded modules whose object code the code path holds, each prepared
%% once more from the bytes in memory, then each workload timed Samples
%% times over the same list, its JSON text and that text as a string.
measure(Start, Length, Samples) ->
    Memory = erlang:memory(),
    Code = [{Mod, Bin} || {Mod, _} <- code:all_loaded(), {_, Bin, _} <- [code:get_object_code(Mod)]],
    {Prepare, Refused} =
        timer:tc(fun() ->
                         length([E || {Mod, Bin} <- Code,
                                      {error, _} = E <- [erlang:prepare_loading(Mod, Bin)]])
                 end),
    L = [(X * 7919) rem 1000003 || X <- lists:seq(1, Length)],
    J = iolist_to_binary(json:encode(L)),
    S = binary_to_list(J),
    T = fun(F) -> [element(1, timer:tc(F)) || _ <- lists:seq(1, Samples)] end,
    {g5, erlang:system_info(emu_flavor), Start, length(Code),
     lists:sum([byte_size(Bin) || {_, Bin} <- Code]), Prepare, Refused,
     proplists:get_value(total, Memory), proplists:get_value(code, Memory),
     proplists:get_value(system, Memory), proplists:get_value(processes, Memory),
     T(fun() -> lists:sort(L) end), T(fun() -> json:encode(L) end),
     T(fun() -> json:decode(J) end), T(fun() -> erl_scan:string(S) end)}.
