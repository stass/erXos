%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_starter).
-moduledoc """
A stub of the start service's `packages/2` for erx_pkg's tests: each
publication is logged in the case's public ETS table erx_pkg_stubs under `published`,
answered `{error, eio}` while `fail_publish` is set, and `{error, no_table}`, as
before the table starts, while `no_table` is set, each such answer counted under
`refused`.
""".
-export([packages/2]).

packages(Lifetime, Set) ->
    case {ets:lookup(erx_pkg_stubs, fail_publish), ets:lookup(erx_pkg_stubs, no_table)} of
        {[{fail_publish, true}], _} ->
            {error, eio};
        {_, [{no_table, true}]} ->
            _ = ets:update_counter(erx_pkg_stubs, refused, 1, {refused, 0}),
            {error, no_table};
        _ ->
            Log = case ets:lookup(erx_pkg_stubs, published) of
                      [{published, Sets}] -> Sets;
                      [] -> []
                  end,
            ets:insert(erx_pkg_stubs, {published, Log ++ [{Lifetime, Set}]}),
            ok
    end.
