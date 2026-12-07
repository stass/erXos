%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ramfs_sup).
-moduledoc """
The domain's `/tmp` as one unit (docs/design-tmp.md#starting-and-mounting):
the grant for the domain itself, which holds the tree as an own tree of
`erx_fs`, under `one_for_all`, started by `kernel_safe_sup`.

The grant's start loads every module the grant can call
(`erx_ramfs_serving`, generated with `xref`), so none of them asks the code
server for code while the code server may itself be waiting on `/tmp` (T6),
starts the grant with the cap of the runtime's startup limits
(`erx_ns:tmp_limit/0`), and mounts it at `/tmp`, after removing any entry
an earlier instance left there. When the grant ends, by a crash, `/tmp`
restarts empty and is mounted again, and the old grant's open files answer
`eio` to their clients.
""".

-behaviour(supervisor).

-export([start_link/0, start_link/2, start_grant/2, grant_options/0]).
-export([init/1]).

-define(POINT, <<"/tmp">>).

-doc "Starts `/tmp` with the runtime's cap, mounted at `/tmp`.".
-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    start_link(erx_ns:tmp_limit(), ?POINT).

-doc """
Starts a RAM file system under a cap of `Cap` bytes, mounted at `Point`; tests
start a second one with a small cap.
""".
-spec start_link(non_neg_integer(), binary()) -> supervisor:startlink_ret().
start_link(Cap, Point) ->
    supervisor:start_link(?MODULE, {Cap, Point}).

-doc false.
init({Cap, Point}) ->
    Flags = #{strategy => one_for_all, intensity => 1, period => 5},
    Grant = #{id => grant, start => {?MODULE, start_grant, [Cap, Point]},
              restart => permanent, shutdown => brutal_kill, type => worker,
              modules => [erx_fs, erx_ramfs]},
    {ok, {Flags, [Grant]}}.

-doc false.
-spec start_grant(non_neg_integer(), binary()) -> {ok, pid()} | {error, term()}.
start_grant(Cap, Point) ->
    ok = code:ensure_modules_loaded(erx_ramfs_serving:modules()),
    erx_fs:start_mounted(erx_ramfs, Cap, rw, Point, grant_options()).

-doc """
The options of the grant: a sensitive process, since its state is the domain's
files, so no `process_info/2`, trace or crash dump shows them.
""".
-spec grant_options() -> #{sensitive := true}.
grant_options() ->
    #{sensitive => true}.
