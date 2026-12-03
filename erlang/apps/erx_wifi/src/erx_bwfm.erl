%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm).
-moduledoc """
The chip process (docs/design-wifi.md, "The chip"): the one process that talks to
the card, through the WiFi domain's `wifi_sdio` facet of the storage domain's SDIO
host. Its start touches nothing; after it, the process waits for the facet in
the registry, attaches, reads the firmware and the NVRAM text from `erx_wifi`'s
`priv` directory under the names its `firmware` and `nvram` parameters give
("The files"), runs the bring-up erx_bwfm_boot decides over them to a firmware
whose function 2 is ready, logs the chip and its revision, `CYW43455 rev N`, and
holds the attachment.

Recovery (docs/design-wifi.md, "Failure handling"; docs/design-recovery.md):

* a facet not yet installed is waited for in the registry, erx_facets:await/3
  (docs/design-system.md, "Waiting for a grant");
* an attach answered `failed` while no host is registered, or `busy` while the
  previous incarnation's attachment is still ending, is an absent peer: the
  process asks again after erx_ladder's pause, `wifi_attach_pause_ms` doubled up
  to `wifi_attach_pause_max_ms`, for as long as it runs, and logs the wait once;
* `no_card` ends the process after one line naming the board facts the design
  does not have, and any other refused attach, a file it cannot read, and every
  failure of the bring-up (a step's error, a wait past its bound as `{wait,
  Name}`, a chip other than the 43455, files that do not fit, a read-back that
  differs) ends it with the reason in the log;
* the attachment's end ends it: erx_sdio:attach/1 sets the monitor, whose 'DOWN'
  arrives when the SDIO host restarts or the storage domain ends; and a facet
  that has ended fails the attach call, which ends it too.

Every end ends erx_wifi_sup and so the WiFi domain, whose restart by the domain
service, paced by its row's restarts, is granted a new facet and attaches afresh.
""".
-behaviour(gen_server).

-include("generated/erx_abi.hrl").

-export([start_link/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {
    facet :: fun(() -> {ok, pid()}),   % waits for the wifi_sdio facet in the registry
    files :: fun(() -> {ok, erx_bwfm_boot:files()} | {error, term()}),
    pause :: erx_ladder:pause(),       % before the next attach of an absent peer
    %% Where the process is: attaching (the first, or the next after a pause), the
    %% bring-up waiting on its timer, or the chip up and its attachment held.
    phase = attaching :: attaching | {waiting, erx_bwfm_boot:boot(), reference()} | up,
    waiting_logged = false :: boolean(),
    attached = none :: none | #{ref := reference(), attachment := pid(), monitor := reference()}
}).

-doc """
Starts the chip process, registered under its module's name. Options: `facet`, a
function that answers `{ok, Facet}` once the registry holds the `wifi_sdio` facet
(erx_facets:await/3 with no deadline by default), `files`, a function that answers
the firmware and NVRAM bytes (read from `priv` by default), and `pace`, the attach
pause's first wait and cap in ms.
""".
-spec start_link(#{facet => fun(() -> {ok, pid()}), files => fun(() -> {ok, erx_bwfm_boot:files()} | {error, term()}),
                   pace => {pos_integer(), pos_integer()}}) -> {ok, pid()}.
start_link(Options) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Options, []).

init(Options) ->
    {First, Cap} = maps:get(pace, Options, {?ERX_WIFI_ATTACH_PAUSE_MS, ?ERX_WIFI_ATTACH_PAUSE_MAX_MS}),
    Facet = maps:get(facet, Options, fun() -> erx_facets:await(wifi_sdio, none, infinity) end),
    Files = maps:get(files, Options, fun priv_files/0),
    {ok, #state{facet = Facet, files = Files, pause = erx_ladder:pause(First, Cap)}, {continue, attach}}.

handle_continue(attach, State) ->
    attach(State).

handle_call(_Request, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

handle_info(attach, #state{phase = attaching, attached = none} = State) ->
    attach(State);
handle_info({timeout, Timer, waited}, #state{phase = {waiting, Boot, Timer}} = State) ->
    act(erx_bwfm_boot:next(waited, now_ms(), Boot), State);
handle_info({'DOWN', MRef, process, _Attachment, _Detached}, #state{attached = #{monitor := MRef}} = State) ->
    log("the card's attachment ended", []),
    {stop, {shutdown, detached}, State};
handle_info(_Message, State) ->
    %% The host's interrupt notices, which the bring-up has not armed, and anything else.
    {noreply, State}.

%%% Attaching

attach(#state{facet = Await, files = Read} = State) ->
    {ok, Facet} = Await(),
    case erx_sdio:attach(Facet) of
        {ok, Attached} ->
            Up = State#state{attached = maps:with([ref, attachment, monitor], Attached),
                             pause = erx_ladder:reset_pause(State#state.pause)},
            case Read() of
                {ok, Files} -> act(erx_bwfm_boot:start(Files), Up);
                {error, Why} -> act({{fail, Why}, done}, Up)
            end;
        {error, Absent} when Absent =:= failed; Absent =:= busy ->
            {Ms, Pause} = erx_ladder:take_pause(State#state.pause),
            erlang:send_after(Ms, self(), attach),
            {noreply, waiting_logged(Absent, State#state{pause = Pause})};
        {error, no_card} ->
            log("no card answers CMD5; open board facts: F1, the slot's pins at handover; "
                "F2, WL_REG_ON at handover; F4, the controller's base clock", []),
            {stop, {shutdown, no_card}, State};
        {error, Why} ->
            log("attach refused: ~0p", [Why]),
            {stop, {shutdown, {attach, Why}}, State}
    end.

%% The first pause of a wait is logged, so a domain that waits on its host shows so once.
waiting_logged(_Absent, #state{waiting_logged = true} = State) ->
    State;
waiting_logged(Absent, State) ->
    log("the SDIO host answers ~s; asking again after a pause", [Absent]),
    State#state{waiting_logged = true}.

%%% The bring-up

act({{run, Steps}, Boot}, #state{attached = #{ref := Ref, attachment := Attachment}} = State) ->
    act(erx_bwfm_boot:next(erx_sdio:run(Attachment, Ref, Steps), now_ms(), Boot), State);
act({{wait, Ms}, Boot}, State) ->
    {noreply, State#state{phase = {waiting, Boot, erlang:start_timer(Ms, self(), waited)}}};
act({{up, #{rev := Rev}}, done}, State) ->
    log("CYW43455 rev ~b", [Rev]),
    {noreply, State#state{phase = up}};
act({{fail, Why}, done}, State) ->
    log("bring-up failed: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

%% The files under the names the domain's row gives `erx_wifi`'s parameters.
priv_files() ->
    maybe
        {ok, Firmware} ?= priv_file(firmware),
        {ok, Nvram} ?= priv_file(nvram),
        {ok, #{firmware => Firmware, nvram => Nvram}}
    end.

priv_file(Parameter) ->
    maybe
        {ok, Name} ?= application:get_env(erx_wifi, Parameter),
        {ok, _Bytes} ?= file:read_file(filename:join(code:priv_dir(erx_wifi), Name))
    else
        undefined -> {error, {files, Parameter, unset}};
        {error, Why} -> {error, {files, Parameter, Why}}
    end.

now_ms() ->
    erlang:monotonic_time(millisecond).

log(Format, Arguments) ->
    _ = erx_log:debug(["erx_bwfm: ", io_lib:format(Format, Arguments)]),
    ok.
