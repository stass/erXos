%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_svcecho).
-moduledoc """
The kiosk suite's app tree fixture (tools/lib/erx/app_cells.rb, the svc cell;
docs/design-app-trees.md, "Serving: `erx_svc`"): the one application of two fixture
packages, `svcecho`, whose declaration says `serves svc`, and `svcnone`,
whose declaration does not. Each package holds its own name in
`share/package`, which the harness writes before it packs it.

Its one process sets the tree's `status` to `state ready`, names itself the
taker of `ctl` and logs one line, the package's name and `serving`:

    erx_svcecho: svcecho serving

A session that serves no tree runs no erx_svc, so the first call ends with
`{erx_svc, not_serving}`; the process logs `not_serving` in its place and
waits. A serving process answers each command written to `ctl` with ok,
after setting `status` to `state ready` and `last` the command's line, and
logs the line:

    erx_svcecho: svcecho ctl hello
""".

-behaviour(application).

-export([start/2, stop/1]).

-define(PACKAGE, "/app/share/package").

-doc false.
start(_Type, _Args) ->
    {ok, spawn_link(fun serve/0)}.

-doc false.
stop(_State) ->
    ok.

serve() ->
    {ok, Read} = file:read_file(?PACKAGE),
    Package = string:trim(Read),
    try
        ok = erx_svc:set_status([{<<"state">>, <<"ready">>}]),
        ok = erx_svc:set_ctl(self())
    of
        ok ->
            logger:notice("erx_svcecho: ~ts serving", [Package]),
            commands(Package)
    catch
        exit:{erx_svc, not_serving} ->
            logger:notice("erx_svcecho: ~ts not_serving", [Package]),
            receive after infinity -> ok end
    end.

commands(Package) ->
    receive
        {erx_svc_ctl, From, Line} ->
            ok = erx_svc:set_status([{<<"state">>, <<"ready">>}, {<<"last">>, Line}]),
            ok = erx_svc:reply(From, ok),
            logger:notice("erx_svcecho: ~ts ctl ~ts", [Package, Line]),
            commands(Package)
    end.
