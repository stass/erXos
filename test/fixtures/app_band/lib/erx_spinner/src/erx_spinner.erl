%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_spinner).
-moduledoc """
The kiosk suite's band fixture (tools/lib/erx/app_cells.rb, the band cell;
docs/design-fiasco.md, "Verification", app session band): the one application
of the package `spinner`, an app whose code keeps every normal scheduler of its
session busy, as untrusted code may.

It binds one process to each online normal scheduler, each looping for ever,
and once all of them run logs one line with their count:

    erx_spinner: spinning 1

The band cell's measurement in root's session starts the session and waits for
that line in the kernel log before it measures its own work beside it.
""".

-behaviour(application).

-export([start/2, stop/1]).

-doc false.
start(_Type, _Args) ->
    {ok, spawn_link(fun spin_all/0)}.

-doc false.
stop(_State) ->
    ok.

spin_all() ->
    Count = erlang:system_info(schedulers_online),
    Parent = self(),
    _ = [spawn_link(fun() -> bound(Parent, Scheduler) end) || Scheduler <- lists:seq(1, Count)],
    [receive {spinning, Scheduler} -> ok end || Scheduler <- lists:seq(1, Count)],
    logger:notice("erx_spinner: spinning ~b", [Count]),
    receive after infinity -> ok end.

%% Moves to Scheduler, which takes effect at the next schedule, says so and spins there.
bound(Parent, Scheduler) ->
    process_flag(scheduler, Scheduler),
    erlang:yield(),
    Parent ! {spinning, Scheduler},
    spin().

%% Never ends: the loop is the load.
spin() ->
    spin().
