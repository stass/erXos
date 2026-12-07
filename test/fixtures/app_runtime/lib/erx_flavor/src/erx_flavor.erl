%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_flavor).
-moduledoc """
The kiosk suite's runtime fixture (tools/lib/erx/app_cells.rb, the runtime cell;
docs/design-packaging.md, "An app's runtime"): the one application of two
fixture packages, `flavoremu`, whose declaration leaves `runtime` out, and
`flavorjit`, which declares `runtime jit`. Each package holds its own name in
`share/package`, which the harness writes before it packs it.

Its one process starts the domain release's JIT probe, `bin/jitmem`
(test/guest/programs/jitmem.c), with erx_prog_handler:start/1, waits for the
probe to end, and logs one line: the name of the package its session mounted
at `/app`, the session's `erlang:system_info(emu_flavor)` and the probe's end:

    erx_flavor: flavorjit jit {exited,0}

The probe ends `{exited, 0}` when the kernel refused it a JIT object. A probe
that did not start is logged as `{start,Errno}`, and a handler that ended
without the probe's status as `{handler,Reason}`. The process then waits, so
the app stays running and its start row does not restart it.
""".

-behaviour(application).

-export([start/2, stop/1]).

-define(PACKAGE, "/app/share/package").
-define(PROBE, <<"bin/jitmem">>).

-doc false.
start(_Type, _Args) ->
    {ok, spawn_link(fun report/0)}.

-doc false.
stop(_State) ->
    ok.

report() ->
    {ok, Package} = file:read_file(?PACKAGE),
    Flavor = erlang:system_info(emu_flavor),
    logger:notice("erx_flavor: ~ts ~ts ~0tp", [string:trim(Package), Flavor, probe_end()]),
    receive after infinity -> ok end.

probe_end() ->
    Spec = #{image => ?PROBE, argv => [?PROBE], env => [], cwd => <<"/">>,
             spawn => false, sigmask => [], sigignore => [], umask => 8#022},
    case erx_prog_handler:start(Spec) of
        {ok, _Handler, Monitor, _Offsets} ->
            receive
                {'DOWN', Monitor, process, _, {shutdown, {program_exit, Status}}} -> Status;
                {'DOWN', Monitor, process, _, Reason} -> {handler, Reason}
            end;
        {error, Errno} ->
            {start, Errno}
    end.
