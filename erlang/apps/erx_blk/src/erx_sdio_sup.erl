%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio_sup).
-moduledoc """
The SDIO host's supervisor (docs/design-wifi.md, "Supervision"): a temporary
child of erx_blk_sup, started after the block driver, whose one child is the
SDIO host, erx_sdio_host, for the domain's sdio sdhci record. A card or
controller error is a result of the host's, never its end, so only a defect
of the host ends it. The host lives at least its hold, `sdio_host_hold_ms`,
once started (erx_driver_hold), so a host that fails at every attach
restarts at most once per hold, for as long as the domain runs; the
supervisor counts restarts over `sdio_restart_window_s` and its intensity is
the most starts a hold apart that fit in it
(erx_driver_hold:starts_within/2), so holds alone never exhaust it
(docs/design-recovery.md, "Restarts are paced"). A supervisor that ends
anyway has met a defect rather than the card, a host whose own start fails
on a restart, and ends nothing else in the storage domain, since it is
temporary. The host never enables a signal, so no end leaves anything on
the shared line.

A domain without an sdio record starts no host: start_link/0 answers
ignore, and so does any start that fails, with one log line, when the
records cannot be read or name more than one controller, or the host does
not start. This runs in erx_blk_sup's process, whose start an error of a
temporary child still fails, so a raise is a refusal too.
""".

-behaviour(supervisor).

-include("generated/erx_abi.hrl").

-export([start_link/0, start_link/1, init/1]).

-doc "The supervisor for the domain's sdio record, or ignore when it has none it can drive.".
-spec start_link() -> {ok, pid()} | ignore | {error, term()}.
start_link() ->
    case record() of
        {ok, Record} -> start_link(Record);
        none -> ignore;
        {error, Reason} -> log("the SDIO host is not started: ~0p", [Reason]), ignore
    end.

-doc """
The supervisor for Record, an sdio sdhci record; or ignore, with one log
line, when it or its host does not start.
""".
-spec start_link(erx_device_record:spec()) -> {ok, pid()} | ignore.
start_link(Record) ->
    try supervisor:start_link({local, ?MODULE}, ?MODULE, Record) of
        {ok, Pid} -> {ok, Pid};
        Failed -> log("the SDIO host is not started: ~0p", [Failed]), ignore
    catch
        Class:Reason -> log("the SDIO host is not started: ~0p", [{Class, Reason}]), ignore
    end.

init(Record) ->
    Host = #{id => erx_sdio_host,
             start => {erx_sdio_host, start_link, [Record]},
             restart => permanent,
             shutdown => 2000,
             type => worker,
             modules => [erx_sdio_host]},
    Period = ?ERX_SDIO_RESTART_WINDOW_S,
    Flags = #{strategy => one_for_one,
              intensity => erx_driver_hold:starts_within(Period, ?ERX_SDIO_HOST_HOLD_MS),
              period => Period},
    {ok, {Flags, [Host]}}.

%% The domain's one sdio sdhci record, none when it holds none.
record() ->
    try erx_device_record:find(sdio, sdhci) of
        {ok, []} -> none;
        {ok, [Record]} -> {ok, Record};
        {ok, _Several} -> {error, several_records};
        {error, _Unread} = Error -> Error
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

%% One line of the kernel log, of fixed atoms and the reader's own reason.
log(Format, Arguments) ->
    _ = erx_log:debug(["erx_sdio: ", io_lib:format(Format, Arguments)]),
    ok.
