%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_sup).
-moduledoc """
The WiFi stack's supervisor (docs/design-wifi.md, "The WiFi domain"), which
erx_wifi_top:start_stack/0 starts from the domain row's `-eval` once init holds the
ready answer's facets: the station, erx_wifi_station, and then the chip process,
erx_bwfm, which waits for its `wifi_sdio` facet in the registry and sends the station
the chip's description, so the station runs first.

The supervisor is one_for_all with intensity 0: it restarts nothing. The end of
any of its processes ends it, and so erx_wifi_top, the permanent application and the
domain, and the domain service's restart, within its row's restarts, is the one
recovery: the chip's state, the station's and the medium's are rebuilt together.
""".
-behaviour(supervisor).

-export([start_link/0, init/1]).

-doc "Starts the supervisor, registered under its module's name.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    {ok, {#{strategy => one_for_all, intensity => 0, period => 1},
          [#{id => erx_wifi_station, start => {erx_wifi_station, start_link, []}},
           #{id => erx_bwfm, start => {erx_bwfm, start_link, [#{}]}}]}}.
