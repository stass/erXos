%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm).
-moduledoc """
The chip process (docs/design-wifi.md, "The chip"): the one process that talks to
the card, through the WiFi domain's `wifi_sdio` facet of the storage domain's SDIO
host. Its start touches nothing; after it, the process attaches, runs the
bring-up erx_bwfm_boot decides, logs the chip and its revision, `CYW43455 rev N`,
and holds the attachment.

Recovery (docs/design-wifi.md, "Failure handling"; docs/design-recovery.md):

* a facet not yet installed, one whose server has ended, or an attach answered
  `failed` while no host is registered is an absent peer: the process asks again
  after erx_ladder's pause, `wifi_attach_pause_ms` doubled up to
  `wifi_attach_pause_max_ms`, for as long as it runs;
* `no_card` ends the process after one line naming the board facts the design
  does not have, and any other refused attach, a step's error, a ready wait past
  its bound or a chip other than the 43455 ends it with the reason in the log;
* the end of its attachment, which the monitor erx_sdio:attach/1 sets reports, the
  SDIO host's restart and the storage domain's end included, ends it.

Every end ends erx_wifi_sup and so the WiFi domain, whose restart by the domain
service, paced by its row's restarts, attaches afresh.
""".
-behaviour(gen_server).

-include("generated/erx_abi.hrl").

-export([start_link/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {
    facet :: fun(() -> pid() | undefined),  % finds the wifi_sdio facet at each attach
    pause :: erx_ladder:pause(),            % before the next attach of an absent peer
    attached = none :: none | #{ref := reference(), attachment := pid(), monitor := reference()},
    boot = none :: none | up | {erx_bwfm_boot:boot(), reference()}  % a wait and its timer
}).

-doc """
Starts the chip process, registered under its module's name. Options: `facet`, a
function answering the `wifi_sdio` facet's pid or `undefined` (erx:cap/1 by
default), and `pace`, the attach pause's first wait and cap in ms.
""".
-spec start_link(#{facet => fun(() -> pid() | undefined), pace => {pos_integer(), pos_integer()}}) ->
          {ok, pid()}.
start_link(Options) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Options, []).

init(Options) ->
    {First, Cap} = maps:get(pace, Options, {?ERX_WIFI_ATTACH_PAUSE_MS, ?ERX_WIFI_ATTACH_PAUSE_MAX_MS}),
    Facet = maps:get(facet, Options, fun() -> erx:cap(wifi_sdio) end),
    {ok, #state{facet = Facet, pause = erx_ladder:pause(First, Cap)}, {continue, attach}}.

handle_continue(attach, State) ->
    attach(State).

handle_call(_Request, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

handle_info(attach, #state{attached = none} = State) ->
    attach(State);
handle_info({timeout, Timer, waited}, #state{boot = {Boot, Timer}} = State) ->
    act(erx_bwfm_boot:next(waited, now_ms(), Boot), State);
handle_info({'DOWN', MRef, process, _Attachment, _Detached}, #state{attached = #{monitor := MRef}} = State) ->
    log("the card's attachment ended", []),
    {stop, {shutdown, detached}, State};
handle_info(_Message, State) ->
    %% The host's interrupt notices, which the bring-up has not armed, and anything else.
    {noreply, State}.

%%% Attaching

attach(#state{facet = Find} = State) ->
    case attached(Find()) of
        {ok, Attached} ->
            act(erx_bwfm_boot:start(now_ms()), State#state{attached = maps:with([ref, attachment, monitor], Attached),
                                                           pause = erx_ladder:reset_pause(State#state.pause)});
        {error, failed} ->
            {Ms, Pause} = erx_ladder:take_pause(State#state.pause),
            erlang:send_after(Ms, self(), attach),
            {noreply, State#state{pause = Pause}};
        {error, no_card} ->
            log("no card answers CMD5; open board facts: F1, the slot's pins at handover; "
                "F2, WL_REG_ON at handover; F4, the controller's base clock", []),
            {stop, {shutdown, no_card}, State};
        {error, Why} ->
            log("attach refused: ~0p", [Why]),
            {stop, {shutdown, {attach, Why}}, State}
    end.

%% A facet not yet installed is as absent as one that answers failed.
attached(undefined) -> {error, failed};
attached(Facet) -> erx_sdio:attach(Facet).

%%% The bring-up

act({{run, Steps}, Boot}, #state{attached = #{ref := Ref, attachment := Attachment}} = State) ->
    act(erx_bwfm_boot:next(erx_sdio:run(Attachment, Ref, Steps), now_ms(), Boot), State);
act({{wait, Ms}, Boot}, State) ->
    {noreply, State#state{boot = {Boot, erlang:start_timer(Ms, self(), waited)}}};
act({{up, #{rev := Rev}}, done}, State) ->
    log("CYW43455 rev ~b", [Rev]),
    {noreply, State#state{boot = up}};
act({{fail, Why}, done}, State) ->
    log("bring-up failed: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

now_ms() ->
    erlang:monotonic_time(millisecond).

log(Format, Arguments) ->
    _ = erx_log:debug(["erx_bwfm: ", io_lib:format(Format, Arguments)]),
    ok.
