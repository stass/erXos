%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_interp).
-moduledoc """
The interpreter every F2FS host test runs a workload through
(docs/design-f2fs.md, "Testing on the host"): run/2 runs a workload on one
backend and answers its trace, and check/1 judges a trace against the
reference model, erx_f2fs_model.

A backend is a module with this module's callbacks: erx_f2fs_backend_model
runs the model itself and erx_f2fs_backend_volume erXos's F2FS over the
test window, and erx_f2fs_backend_posix OTP's file module over a mounted
directory, Linux's F2FS or tmpfs in the oracle guest. compare/2 sets two
traces of one workload side by side. The client, a process of its
own, holds the backend and runs the workload, and reports every request
and reply to the run's recorder, a second process, with the version the
backend's medium has committed after the reply. It also reports listings:
the current tree after every sync and remount and at the end, and the
durable tree, through a fresh read of the medium, after every fsync, sync
and remount and whenever the committed version moves.

The trace is what the recorder received, in order, with the run's cell:
its seed, geometry, profile and backend, and the SHA-256 of the image the
backend started on. check/1 replays the trace on the model: every reply
must be one the model answers, every current listing the model's tree T,
and every durable listing one of its durable trees D. A version that moves
on a request is a checkpoint: the one a sync, a remount or an fsync no
record serves takes, or one the backend took of its own during or at the
end of the request, so D becomes the request's states of progress
(erx_f2fs_model:committed/2) before the request is stepped. A version that
stays where it was keeps D, or the record an fsync makes over it. The first
disagreement is the run's failure, with the trace's index of the event.
""".

-export([run/2, check/1, check/2, compare/2, agree/2, advance/2]).
-export_type([trace/0, event/0, failure/0, cell/0]).

-doc """
What a run is made of: its seed and profile (none for a fixed workload),
the geometry the backend formats, and the backend module.
""".
-type cell() :: #{seed := pos_integer() | none, profile := erx_f2fs_workload:profile() | fixed,
                  geometry := erx_f2fs_workload:geometry(), backend := module()}.
-doc """
One request and its reply, with the version committed after it and the
listings taken there.
""".
-type event() :: #{index := pos_integer(), op := erx_f2fs_model:op(), reply := erx_f2fs_model:reply(),
                   committed := non_neg_integer(), current => erx_f2fs_listing:listing(),
                   durable => erx_f2fs_listing:listing()}.
-doc "A run's record: its cell, starting image and version, events and final listing.".
-type trace() :: #{cell := cell(), image := binary(), started := non_neg_integer(),
                   events := [event()], final := erx_f2fs_listing:listing()}.
-type failure() :: {Index :: pos_integer() | final, erx_f2fs_model:op() | none,
                    {reply, erx_f2fs_model:reply(), model, [erx_f2fs_model:reply()]}
                    | {current | durable, [term()]}}.

-doc """
The backend's state from a fresh volume of the geometry, and the SHA-256
of the image it starts on.
""".
-callback start(erx_f2fs_workload:geometry()) -> {State :: term(), Image :: binary()}.
-doc "Op run on the backend: its reply and the next state.".
-callback request(erx_f2fs_model:op(), State) -> {erx_f2fs_model:reply(), State}.
-doc "The version the backend's medium has committed.".
-callback committed(State :: term()) -> non_neg_integer().
-doc "The listing of the backend's current tree, comparable to the model's.".
-callback current(State :: term()) -> erx_f2fs_listing:listing().
-doc """
The listing of what the backend's medium holds durably, or none for a
backend that reads its medium only through its mount (a mounted
directory), whose trace then holds no durable listing; {unmountable, Why}
when the medium does not mount, which fails the run at that request.
""".
-callback durable(State :: term()) -> erx_f2fs_listing:listing() | {unmountable, term()} | none.
-callback stop(State :: term()) -> ok.

%%% Running

-doc """
Workload run on Cell's backend in a client of its own: the trace. A run
that never ends is ended by its caller's deadline, the EUnit case's.
""".
-spec run(cell(), [erx_f2fs_model:op()]) -> trace().
run(#{backend := Backend, geometry := Geometry} = Cell, Workload) ->
    Runner = self(),
    Recorder = spawn_link(fun() -> recorder(Runner, []) end),
    Client = spawn_link(fun() -> client(Recorder, Backend, Geometry, Workload) end),
    receive
        {Recorder, Image, Started, Events, Final} ->
            unlink(Client),
            #{cell => Cell, image => Image, started => Started, events => Events, final => Final}
    end.

%% The recorder: every event the client reports, in the order received,
%% answered to the runner once the client is done.
recorder(Runner, Events) ->
    receive
        {event, Event} -> recorder(Runner, [Event | Events]);
        {done, Image, Started, Final} -> Runner ! {self(), Image, Started, lists:reverse(Events), Final}
    end.

client(Recorder, Backend, Geometry, Workload) ->
    {State0, Image} = Backend:start(Geometry),
    Started = Backend:committed(State0),
    {State, _Version} =
        lists:foldl(fun({Index, Op}, {S, Version}) ->
                            {Reply, S1} = Backend:request(Op, S),
                            Committed = Backend:committed(S1),
                            Listings = listings(Backend, S1, Op, Committed =/= Version),
                            Recorder ! {event, Listings#{index => Index, op => Op, reply => Reply,
                                                         committed => Committed}},
                            {S1, Committed}
                    end, {State0, Started}, lists:enumerate(Workload)),
    Final = Backend:current(State),
    ok = Backend:stop(State),
    Recorder ! {done, Image, Started, Final}.

%% The listings taken after Op: the current tree after a sync or remount,
%% the durable tree after an fsync, sync or remount and whenever the
%% committed version moved.
listings(Backend, State, Op, Moved) ->
    Current = case Op of
                  sync -> #{current => Backend:current(State)};
                  remount -> #{current => Backend:current(State)};
                  _ -> #{}
              end,
    case (Moved orelse durable_point(Op)) andalso Backend:durable(State) of
        false -> Current;
        none -> Current;
        Durable -> Current#{durable => Durable}
    end.

%% Where a client lists the durable tree whatever the version did: an
%% operation that asks for durability.
durable_point(sync) -> true;
durable_point(remount) -> true;
durable_point({fsync, _}) -> true;
durable_point(_Op) -> false.

%%% Judging

-doc "Trace judged against the model: ok, or its first disagreement.".
-spec check(trace()) -> ok | {failed, failure()}.
check(Trace) -> check(Trace, fun(Listing) -> Listing end).

-doc """
Trace judged against the model with every listing, the model's and the
backend's, seen through View, which leaves out what a backend does not
keep.
""".
-spec check(trace(), fun((erx_f2fs_listing:listing()) -> erx_f2fs_listing:listing())) -> ok | {failed, failure()}.
check(#{started := Started, events := Events, final := Final}, View) ->
    try lists:foldl(fun(Event, Acc) -> judged(Event, Acc, View) end, {erx_f2fs_model:new(), Started}, Events) of
        {Model, _Version} ->
            case erx_f2fs_listing:diff(View(erx_f2fs_model:listing(erx_f2fs_model:tree(Model))), View(Final)) of
                [] -> ok;
                Diff -> {failed, {final, none, {current, Diff}}}
            end
    catch
        throw:{failed, _} = Failed -> Failed
    end.

judged(#{index := Index, op := Op} = Event, {Model, Version}, View) ->
    {Model2, Committed} = advance(Event, {Model, Version}),
    case Event of
        #{current := Current} -> listed(Index, Op, current, [erx_f2fs_model:tree(Model2)], Current, View);
        #{} -> ok
    end,
    case Event of
        #{durable := Durable} -> listed(Index, Op, durable, erx_f2fs_model:durable(Model2), Durable, View);
        #{} -> ok
    end,
    {Model2, Committed}.

-doc """
The model after Event, from the model and the committed version before
it: Op stepped, its reply one the model answers, on the model with a
checkpoint during Op or at its end when the version moved, which is the
request's own or one of the backend's. A reply the model does not answer
throws {failed, Failure}.
""".
-spec advance(event(), {erx_f2fs_model:model(), non_neg_integer()}) ->
          {erx_f2fs_model:model(), non_neg_integer()}.
advance(#{index := Index, op := Op, reply := Reply, committed := Committed}, {Model, Version}) ->
    {Model1, Replies} = erx_f2fs_model:step(Op, Model),
    lists:member(Reply, Replies) orelse throw({failed, {Index, Op, {reply, Reply, model, Replies}}}),
    Model2 = case Committed =/= Version of
                 true -> element(1, erx_f2fs_model:step(Op, erx_f2fs_model:committed(Model, Op)));
                 false -> Model1
             end,
    {Model2, Committed}.

%% Listing is one of Trees', or the run fails with its difference from the
%% first of them, or with the reason a medium that held none did not mount.
listed(Index, Op, Which, _Trees, {unmountable, _} = Unmountable, _View) ->
    throw({failed, {Index, Op, {Which, Unmountable}}});
listed(Index, Op, Which, [First | _] = Trees, Listing, View) ->
    Diffs = [erx_f2fs_listing:diff(View(erx_f2fs_model:listing(T)), View(Listing)) || T <- Trees],
    case lists:member([], Diffs) of
        true -> ok;
        false -> throw({failed, {Index, Op, {Which, erx_f2fs_listing:diff(View(erx_f2fs_model:listing(First)), View(Listing))}}})
    end.

-doc """
Two traces of one workload compared with each other, as the corpus
compares erXos's F2FS with Linux's: same, or their first difference, a
reply, a listing after a sync or remount, or the final listing. Two
replies the model both allows are no difference, since POSIX leaves open
which of several failures an operation reports; whether a reply is one
the model allows at all is check/1's question. Durable listings are left
out, since a backend over a mounted directory takes none.
""".
-spec compare(trace(), trace()) ->
          same | {differs, {pos_integer() | final, erx_f2fs_model:op() | none,
                            {reply, erx_f2fs_model:reply(), erx_f2fs_model:reply()} | {current, [term()]}}}.
compare(#{events := Events, final := Final}, #{events := Others, final := OtherFinal}) ->
    [Op || #{op := Op} <- Events] =:= [Op || #{op := Op} <- Others] orelse error({compare, traces_of_two_workloads}),
    {_Model, Differing} =
        lists:foldl(fun({#{index := Index, op := Op} = Event, Other}, {Model, Found}) ->
                            {Model1, Replies} = erx_f2fs_model:step(Op, Model),
                            case event_difference(Event, Other, Replies) of
                                none -> {Model1, Found};
                                Difference -> {Model1, [{Index, Op, Difference} | Found]}
                            end
                    end, {erx_f2fs_model:new(), []}, lists:zip(Events, Others)),
    case {lists:reverse(Differing), erx_f2fs_listing:diff(Final, OtherFinal)} of
        {[First | _], _} -> {differs, First};
        {[], []} -> same;
        {[], Diff} -> {differs, {final, none, {current, Diff}}}
    end.

%% Two replies differ unless they are equal or both among the replies the
%% model allows, where POSIX leaves open which failure an operation
%% reports; two listings differ in any entry.
event_difference(#{reply := Reply} = Event, #{reply := OtherReply} = Other, Replies) ->
    Agree = Reply =:= OtherReply orelse (lists:member(Reply, Replies) andalso lists:member(OtherReply, Replies)),
    case {Agree, Event, Other} of
        {false, _, _} -> {reply, Reply, OtherReply};
        {true, #{current := Current}, #{current := OtherCurrent}} ->
            case erx_f2fs_listing:diff(Current, OtherCurrent) of
                [] -> none;
                Diff -> {current, Diff}
            end;
        {true, _, _} -> none
    end.

%%% For EUnit

-doc """
Cell's workload run and judged, for an EUnit case: ok, or an error naming
the cell, the failure and the trace's events up to it.
""".
-spec agree(cell(), [erx_f2fs_model:op()]) -> ok.
agree(Cell, Workload) ->
    Trace = run(Cell, Workload),
    case check(Trace) of
        ok -> ok;
        {failed, {Index, _, _} = Failure} ->
            Upto = [{I, Op, Reply} || #{index := I, op := Op, reply := Reply} <- maps:get(events, Trace),
                                      Index =:= final orelse I =< Index],
            error({disagreement, Cell, Failure, {image, maps:get(image, Trace)}, {trace, Upto}})
    end.
