%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_sup).
-moduledoc """
The WiFi stack's supervisor (docs/design-wifi.md, "The WiFi domain"), which
erx_wifi_top:start_stack/0 starts from the domain row's `-eval` once init holds the
domain's facets and its storage grants: the station, erx_wifi_station, and then the chip process,
erx_bwfm, which waits for its `wifi_sdio` facet in the registry and sends the station
the chip's description, so the station runs first.

The supervisor is one_for_all with intensity 0: it restarts nothing. The end of
any of its processes ends it, and so erx_wifi_top, the permanent application and the
domain, and the domain service's restart, within its row's restarts, is the one
recovery: the chip's state, the station's and the medium's are rebuilt together.
""".
-behaviour(supervisor).

-include("generated/erx_abi.hrl").

-export([start_link/0, start_link/1, init/1]).

-doc "Starts the supervisor, registered under its module's name.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    start_link(#{}).

-doc """
Starts the supervisor with Options' `station` and `chip`, the options of
erx_wifi_station:start_link/1 and erx_bwfm:start_link/1, which a hosted test sets to
run the domain's processes over the fake chip.
""".
-spec start_link(#{station => map(), chip => map()}) -> {ok, pid()}.
start_link(Options) ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, Options).

%% The chip process has twice its leave's deadline, 1 s, to stop (docs/design-wifi.md,
%% "Leaving as the stack stops"); it stops before the station, so it leaves while the
%% station still holds the association's keys.
init(Options) ->
    {ok, {#{strategy => one_for_all, intensity => 0, period => 1},
          [#{id => erx_wifi_station, start => {erx_wifi_station, start_link, [maps:get(station, Options, #{})]}},
           #{id => erx_bwfm, start => {erx_bwfm, start_link, [maps:get(chip, Options, #{})]},
             shutdown => 2 * ?ERX_WIFI_LEAVE_MS}]}}.
