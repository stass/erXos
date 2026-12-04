%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_station).
-moduledoc """
The station (docs/design-wifi.md, "The station"), as far as it is built: the process
that keeps the chip's description and reports what `/proc/wifi` shows of the chip and
the radio. erx_wifi_sup starts it before the chip process, which sends it `{chip,
Description}` once its firmware runs and before it offers `wlan0` ("The chip's
description"), to the station's registered name, so a chip process that finds no
station ends instead of leaving `/proc` without its chip.

The station keeps the description as the chip process sent it and parses none of it:
the firmware's texts stay the bytes the firmware sent, which reach a sink only through
that sink's escaping function. No country is configured yet, so the radio is `down`
with the reason `no_country`, and the country is unset; where the chip process found no
firmware configured it says so, `{radio, {down, no_firmware}}`, and the radio is down with
that reason, which no country changes. view/1 answers the view; the
chip is `none` until the description has come. A second description replaces the first.
""".
-behaviour(gen_server).

-export([start_link/0, view/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).
-export_type([view/0]).

-doc """
What the station reports: the chip's description or `none` before it has come, the
country or `none` while none is set, and the radio's state with its reason.
""".
-type view() :: #{chip := none | erx_bwfm_talk:description(), country := none,
                  radio := {down, no_country | no_firmware}}.

-doc "Starts the station, registered under its module's name.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc "The station's view, answered within Wait milliseconds or exiting as gen_server:call/3 does.".
-spec view(timeout()) -> view().
view(Wait) ->
    gen_server:call(?MODULE, view, Wait).

init([]) ->
    {ok, #{chip => none, country => none, radio => {down, no_country}}}.

handle_call(view, _From, View) ->
    {reply, View, View}.

handle_cast(_Request, View) ->
    {noreply, View}.

handle_info({chip, #{} = Description}, View) ->
    {noreply, View#{chip := Description}};
handle_info({radio, {down, no_firmware} = Radio}, View) ->
    {noreply, View#{radio := Radio}};
handle_info(_Message, View) ->
    {noreply, View}.
