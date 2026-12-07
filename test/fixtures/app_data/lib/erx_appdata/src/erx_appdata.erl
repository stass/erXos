%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_appdata).
-moduledoc """
The kiosk suite's app data fixture (tools/lib/erx/app_cells.rb, the data cell;
docs/design-packaging.md, "Where an app's files lie" and PK4): the one
application of two fixture packages, `dataone` and `datatwo`, each of
which declares `needs data`. Each package holds its own name in
`share/package`, which the harness writes before it packs it.

Its one process writes a file named after its package, holding that name
and a newline, at the root of `/data`, which the storage service roots at
the app's own directory, apps/NAME/SIGNER/, sleeps SETTLE_MS so that the
other package's session has most likely written its own file too, and logs
one line, the package's name and what
listing `/data` answered, sorted:

    erx_appdata: dataone {ok,["dataone"]}

A failed write is logged in the listing's place, as `{write, Error}`. A
grant rooted anywhere the other app's grant also reaches lists both files,
or more.
""".

-behaviour(application).

-export([start/2, stop/1]).

-define(PACKAGE, "/app/share/package").
-define(SETTLE_MS, 10000).

-doc false.
start(_Type, _Args) ->
    {ok, spawn_link(fun probe/0)}.

-doc false.
stop(_State) ->
    ok.

probe() ->
    {ok, Read} = file:read_file(?PACKAGE),
    Package = string:trim(Read),
    Seen = case file:write_file(<<"/data/", Package/binary>>, [Package, $\n]) of
               ok ->
                   timer:sleep(?SETTLE_MS),
                   sorted(file:list_dir("/data"));
               {error, _} = Error ->
                   {write, Error}
           end,
    logger:notice("erx_appdata: ~ts ~0tp", [Package, Seen]),
    receive after infinity -> ok end.

sorted({ok, Names}) -> {ok, lists:sort(Names)};
sorted({error, _} = Error) -> Error.
