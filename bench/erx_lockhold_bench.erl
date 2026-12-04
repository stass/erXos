%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_lockhold_bench).
-moduledoc """
The lockhold benchmark's Erlang guest (docs/design-bench.md, "7. `lockhold`: a
runtime's locks beside another runtime"), W6 of docs/design-scheduler.md: the
throughput of an ERTS domain whose processes contend for its locks, alone and
beside a neighbour domain on the same CPUs at the same base level.

cells/2 runs in the system domain. It creates the victim domain with
erx_domain:create, from the spec its caller gives (a grant on the machine's CPUs,
whose runtime starts a scheduler on each), loads this module into it by erpc, and times each
cell there. For a load other than idle it creates a neighbour domain from the same
spec and starts the load in it before the cells and stops it after them, so each
load has a fresh neighbour.

A sample is one round of work by two processes per online scheduler of the
victim, all released at once; its value is the round's ticks from the release to
the last one's report, in the boot's CLOCK line's ticks. Half the processes
update a counter Ops times, the other half do Ops exchanges:

  * ets-counter, W6: the counter is one key of one set table every updater shares,
    made without write_concurrency, so every update takes the table's one lock;
    an exchange spawns a process, sends it a message and waits for its reply,
    which takes the process table's lock and both processes' queue locks.
  * own-counter, the lock-free control: each updater's counter is in a table of
    its own, and an exchange is a message to itself.

The loads: idle, no neighbour; spinner, one process per online scheduler of the
neighbour that loops without ever blocking, so its executors never park; and w6,
the neighbour running ets-counter's work without end. A cell whose samples raise
is failed with the reason, and so is every cell a domain that does not come up
or a load that does not start leaves unmeasured; the others are still printed.
""".
-export([cells/2, samples/4, neighbour/2]).

-define(BENCHMARK, <<"lockhold">>).
%% How long a domain may take to answer at its node once created, and how long a
%% cell's samples may take, in milliseconds. Each such wait is also cut to what is
%% left of the run's deadline (within/2).
-define(UP_MS, 60000).
%% How long a stopped domain may take to end: a cleanup, never cut by the run's
%% deadline, so a run at its deadline still stops what it made. The host's margin
%% holds a run's few stops.
-define(STOP_MS, 10000).
-define(CELL_MS, 300000).
%% How long a neighbour's load runs before the first cell.
-define(SETTLE_MS, 200).

-doc """
The cells Cells asks for, each #{operation, load}, as the fields of their BENCH
lines, in the order Cells gives their loads. Spec is erx_domain:create's request
without its name, Beam this module's object code, Warmup and Samples the
profile's sizes, Ops each process's operations a sample and RunMs the most the
whole run may wait, from its start; Clock is the boot's calibration
(erx_bench_hist:calibrate/0).
""".
-spec cells(#{warmup := non_neg_integer(), samples := pos_integer(), ops := pos_integer(),
              run_ms := pos_integer(), spec := map(), beam := binary(), cells := [map()]}, map()) -> [map()].
cells(#{cells := Cells, run_ms := RunMs} = Given, Clock) ->
    Arguments = Given#{ends => erlang:monotonic_time(millisecond) + RunMs},
    Operations = fun(Load) -> [Op || #{operation := Op, load := L} <- Cells, L =:= Load] end,
    Up = guarded("the victim domain did not come up", Arguments, Clock,
                 fun() -> {up, up(<<"lockvictim">>, Arguments)} end),
    case Up of
        {up, Victim} ->
            try
                lists:append([guarded("the load did not run", Arguments, Clock,
                                      fun() -> load_cells(Load, Operations(Load), Victim, Arguments, Clock) end,
                                      Load, Operations(Load))
                              || Load <- loads(Cells)])
            after
                down(Victim)
            end;
        Failed ->
            lists:append([Failed(Load, Operations(Load)) || Load <- loads(Cells)])
    end.

%% Fun's result, or, when it raises, the failed cells of a load as a fun of the load
%% and its operations (guarded/4), or that load's failed cells (guarded/6), each
%% with Text and the exception as its reason, so a failure costs only the cells it
%% reaches and the run still prints every other cell.
guarded(Text, Arguments, Clock, Fun) ->
    try Fun()
    catch
        Class:Why ->
            fun(Load, Operations) -> failed(Text, {Class, Why}, Load, Operations, Arguments, Clock) end
    end.

guarded(Text, Arguments, Clock, Fun, Load, Operations) ->
    try Fun()
    catch
        Class:Why -> failed(Text, {Class, Why}, Load, Operations, Arguments, Clock)
    end.

failed(Text, Exception, Load, Operations, #{ops := Ops}, Clock) ->
    Reason = erx_bench_hist:reason(Text, Exception),
    [summary(Operation, Load, Ops, Clock, {failed, Reason, []}) || Operation <- Operations].

%% Cells' loads, each once, in the order they first appear.
loads(Cells) ->
    lists:foldr(fun(#{load := Load}, Seen) -> [Load | lists:delete(Load, Seen)] end, [], Cells).

load_cells(<<"idle">> = Load, Operations, Victim, Arguments, Clock) ->
    [cell(Operation, Load, Victim, Arguments, Clock) || Operation <- Operations];
load_cells(Load, Operations, Victim, Arguments, Clock) ->
    {_, Node} = Neighbour = up(<<"lockneighbour">>, Arguments),
    try
        ok = erpc:call(Node, ?MODULE, neighbour, [Load, maps:get(ops, Arguments)], within(Arguments, ?UP_MS)),
        timer:sleep(?SETTLE_MS),
        [cell(Operation, Load, Victim, Arguments, Clock) || Operation <- Operations]
    after
        down(Neighbour)
    end.

%% A domain named Name from Arguments' spec, up at its node with this module
%% loaded, as {Domain, Node}.
up(Name, #{spec := Spec, beam := Beam} = Arguments) ->
    {ok, Domain} = erx_domain:create(Spec#{name => Name}),
    [_, Host] = binary:split(atom_to_binary(node()), <<"@">>),
    Node = binary_to_atom(<<Name/binary, "@", Host/binary>>),
    try
        reachable(Node, within(Arguments, ?UP_MS) div 1100),
        {module, ?MODULE} = erpc:call(Node, code, load_binary, [?MODULE, "erx_lockhold_bench.beam", Beam],
                                      within(Arguments, ?UP_MS)),
        {Domain, Node}
    catch
        Class:Why:Stack ->
            down({Domain, Node}),
            erlang:raise(Class, Why, Stack)
    end.

reachable(Node, 0) ->
    error({unreachable, Node});
reachable(Node, Tries) ->
    try erpc:call(Node, erlang, node, [], 1000) of
        Node -> ok
    catch
        _:_ -> timer:sleep(100), reachable(Node, Tries - 1)
    end.

%% Stops the domain and waits for its end, so its place and memory are free for the
%% next create. A cleanup, so it never raises: a domain still up after STOP_MS is
%% its answer, and only a later create that finds no room fails, with its own cells.
down({Domain, _Node}) ->
    Monitor = monitor(process, erx_domain:pid(Domain)),
    ok = erx_domain:stop(Domain, shutdown),
    receive
        {'DOWN', Monitor, process, _, _} -> ok
    after ?STOP_MS ->
        demonitor(Monitor, [flush]),
        {not_stopped, erx_domain:id(Domain)}
    end.

%% The wait a step may take: Bound, cut to what is left of the run's deadline, so
%% the run waits no longer than its run_ms in all, whatever fails; the host's
%% deadline for the run is that and a margin.
within(#{ends := Ends}, Bound) ->
    max(0, min(Bound, Ends - erlang:monotonic_time(millisecond))).

%% One cell, timed in the victim by a process it monitors. A cell past its deadline
%% kills that process, and with it the round's workers linked to it, so no later
%% cell runs beside a failed one's work.
cell(Operation, Load, {_, Node}, #{warmup := Warmup, samples := Samples, ops := Ops} = Arguments, Clock) ->
    Deadline = within(Arguments, ?CELL_MS),
    {Pid, Monitor} = spawn_monitor(Node, fun() -> exit({taken, samples(Operation, Warmup, Samples, Ops)}) end),
    Run = receive
              {'DOWN', Monitor, process, Pid, {taken, Taken}} -> {measured, <<>>, Taken};
              {'DOWN', Monitor, process, Pid, Why} -> {failed, erx_bench_hist:reason("the samples raised", Why), []}
          after Deadline ->
              exit(Pid, kill),
              receive {'DOWN', Monitor, process, Pid, _} -> ok after within(Arguments, ?UP_MS) -> ok end,
              {failed, erx_bench_hist:reason("the samples ran past their deadline", Deadline), []}
          end,
    summary(Operation, Load, Ops, Clock, Run).

-doc """
In the domain the cells time: Samples rounds of Operation after Warmup untimed
ones, each round's ticks in order.
""".
-spec samples(binary(), non_neg_integer(), pos_integer(), pos_integer()) -> [non_neg_integer()].
samples(Operation, Warmup, Samples, Ops) ->
    Table = shared(),
    Round = fun(_) -> round(Operation, Table, Ops) end,
    _ = lists:map(Round, lists:seq(1, Warmup)),
    Taken = lists:map(Round, lists:seq(1, Samples)),
    ets:delete(Table),
    Taken.

-doc """
In the neighbour domain: starts Load, which runs until the domain stops. spinner
is one never-blocking loop per online scheduler; w6 is ets-counter's processes,
each repeating its Ops operations without end.
""".
-spec neighbour(binary(), pos_integer()) -> ok.
neighbour(<<"spinner">>, _Ops) ->
    _ = [spawn(fun() -> spin(0) end) || _ <- lists:seq(1, erlang:system_info(schedulers_online))],
    ok;
neighbour(<<"w6">>, Ops) ->
    Holder = self(),
    _ = spawn(fun() -> Holder ! {table, shared()}, receive after infinity -> ok end end),
    Table = receive {table, T} -> T end,
    _ = [spawn(fun Forever() -> work(prepare(Kind, <<"ets-counter">>, Table), Ops), Forever() end)
         || Kind <- kinds()],
    ok.

spin(N) -> spin(N + 1).

%% The table ets-counter's updaters share: a set without write_concurrency, so one
%% lock serializes every update, public so every process of the domain reaches it.
shared() ->
    Table = ets:new(?MODULE, [set, public]),
    true = ets:insert(Table, {counter, 0}),
    Table.

%% Two processes per online scheduler: half updaters, half exchangers.
kinds() ->
    lists:append(lists:duplicate(erlang:system_info(schedulers_online), [update, exchange])).

%% One round: every process prepares, all are released together, and the round
%% ends at the last one's report.
round(Operation, Table, Ops) ->
    Parent = self(),
    Pids = [spawn_link(fun() ->
                               Work = prepare(Kind, Operation, Table),
                               Parent ! {ready, self()},
                               receive go -> ok end,
                               work(Work, Ops),
                               Parent ! {done, self()}
                       end)
            || Kind <- kinds()],
    _ = [receive {ready, Pid} -> ok end || Pid <- Pids],
    Start = erlang:monotonic_time(),
    _ = [Pid ! go || Pid <- Pids],
    _ = [receive {done, Pid} -> ok end || Pid <- Pids],
    erlang:monotonic_time() - Start.

%% What a process works on, made before the round's release.
prepare(update, <<"ets-counter">>, Table) -> {update, Table};
prepare(update, <<"own-counter">>, _Table) -> {update, shared()};
prepare(exchange, <<"ets-counter">>, _Table) -> spawned;
prepare(exchange, <<"own-counter">>, _Table) -> self.

work(_Work, 0) -> ok;
work({update, Table} = Work, Left) ->
    _ = ets:update_counter(Table, counter, 1),
    work(Work, Left - 1);
work(spawned, Left) ->
    Ref = make_ref(),
    Echo = spawn(fun() -> receive {From, M} -> From ! M end end),
    Echo ! {self(), Ref},
    receive Ref -> ok end,
    work(spawned, Left - 1);
work(self, Left) ->
    self() ! Left,
    receive Left -> ok end,
    work(self, Left - 1).

summary(Operation, Load, Ops, Clock, {Status, Why, Taken}) ->
    Said = case Why of
               <<>> -> #{};
               _ -> #{reason => Why}
           end,
    Conditions = #{load => Load, placement => <<"runtime">>, clock => maps:get(clock, Clock),
                   batch => 1, parameters => #{ops => Ops}},
    Fields = #{benchmark => ?BENCHMARK, operation => Operation, conditions => Conditions,
               frequency_hz => maps:get(frequency_hz, Clock), status => atom_to_binary(Status),
               counts => #{lost => 0, early => 0, missed => 0}, raw => Taken},
    erx_bench_hist:cell(maps:merge(Fields, Said), Taken).
