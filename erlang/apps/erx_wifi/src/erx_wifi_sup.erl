%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_sup).
-moduledoc """
The WiFi application and its top supervisor (docs/design-wifi.md, "The WiFi
domain"). The domain row's `-eval` starts the application, permanent, once init
holds the ready answer's facets; the supervisor starts the station, erx_wifi_station,
and then the chip process, erx_bwfm, which waits for its `wifi_sdio` facet in the
registry and sends the station the chip's description, so the station runs first.

The supervisor is one_for_all with intensity 0: it restarts nothing. The end of
any of its processes ends it, so the permanent application stops and the domain
with it, and the domain service's restart, within its row's restarts, is the one
recovery: the chip's state, the station's and the medium's are rebuilt together.
""".
-behaviour(application).
-behaviour(supervisor).

-export([start/2, stop/1]).
-export([start_link/0, init/1]).

-doc "The application's start: the supervisor and the chip process below it.".
start(_Type, _Args) ->
    start_link().

stop(_State) ->
    ok.

-doc "Starts the supervisor, registered under its module's name.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    {ok, {#{strategy => one_for_all, intensity => 0, period => 1},
          [#{id => erx_wifi_station, start => {erx_wifi_station, start_link, []}},
           #{id => erx_bwfm, start => {erx_bwfm, start_link, [#{}]}}]}}.
