%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_fake_test_app).
-moduledoc """
Test only: the application callback that plays the card of the `virt` test image's WiFi
domain (docs/design-wifi.md, "The fake chip and its air"). Only a test image's storage
domain boot script boots erx_wifi_fake_test, and there it starts, under one supervisor,
the stand-in SDIO host registered as `erx_sdio_host` over a CYW43455 model whose scans
play the access points of SCENARIO, then the air that answers for them. The `sdio`
facet, its mint and the attachment's proxy are the storage domain's real ones.

The order is rest_for_one: the air configures the host's chip with its peer, so a host
that ends takes the air with it, and both start again over a fresh card.
""".

-behaviour(application).
-behaviour(supervisor).

-export([start/2, stop/1]).
-export([init/1, start_air/1, scenario/0]).

%% The access points of the `virt` case, on the one channel the air plays: an open one,
%% whose host the air's network serves (erx_wifi_air_net, at the first access point),
%% and a WPA2 one under a test passphrase, never a real one.
-define(OPEN, #{ssid => <<"erxos-open">>, bssid => <<2, 0, 0, 0, 0, 9>>, channel => 36, signal => -40,
                security => open}).
-define(WPA2, #{ssid => <<"erxos-wpa2">>, bssid => <<2, 0, 0, 0, 0, 10>>, channel => 36, signal => -45,
                security => wpa2, passphrase => <<"erxos test passphrase">>}).

-doc "The scenario the image's air plays.".
-spec scenario() -> map().
scenario() ->
    #{aps => [?OPEN, ?WPA2]}.

start(_Type, _Args) ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, scenario()).

stop(_State) ->
    ok.

init(Scenario) ->
    Model = erx_bwfm_fake:model(#{air => erx_wifi_air:records(Scenario), plan => erx_wifi_air:plan(Scenario),
                                  join => played}),
    Children = [#{id => host, start => {erx_sdio_fake_host, start_link, [Model]}},
                #{id => air, start => {?MODULE, start_air, [Scenario]}}],
    {ok, {#{strategy => rest_for_one, intensity => 5, period => 60}, Children}}.

-doc "Starts the air of Scenario over the registered host's card, linked to the supervisor.".
-spec start_air(map()) -> {ok, pid()}.
start_air(Scenario) ->
    {ok, erx_wifi_air:start(#{stand_in => whereis(erx_sdio_host)}, Scenario)}.
