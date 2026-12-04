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

Once function 2 is ready the process runs the bus and control ("The bus",
"Control") as erx_bwfm_bus, their pure core, decides them: the process hands
the core each interrupt notice, each `more` it sent itself, the answers of
each list the core asks it to read, each control request of the firmware
conversation and each control deadline, and carries out the actions the core
answers, in order: it runs the lists, rearms the card, sends itself `more`,
arms a deadline and takes the replies. The conversation's first request, the
firmware's first answer that the design takes as its ready signal, reads
`ver`, logged as one line, `firmware ver TEXT`, of the firmware's bytes up to
their first NUL: the kernel log, the one sink, escapes every record's text, so
the process hands the bytes over unchanged and in one record. What the bus
drops is counted by the core and read with counts/0.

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
* once the firmware runs, a list the host refuses or answers in another shape
  ends it as `{bus, Why}`, a control reply missing past its deadline as
  `{control_timeout, Name}`, and a refused control request as `{control, Name,
  Status}`;
* the attachment's end ends it: erx_sdio:attach/1 sets the monitor, whose 'DOWN'
  arrives when the SDIO host restarts or the storage domain ends; and a facet
  that has ended fails the attach call, which ends it too.

Every end ends erx_wifi_sup and so the WiFi domain, whose restart by the domain
service, paced by its row's restarts, is granted a new facet and attaches afresh.
""".
-behaviour(gen_server).

-include("generated/erx_abi.hrl").

-export([start_link/1, counts/0]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {
    facet :: fun(() -> {ok, pid()}),   % waits for the wifi_sdio facet in the registry
    files :: fun(() -> {ok, erx_bwfm_boot:files()} | {error, term()}),
    pause :: erx_ladder:pause(),       % before the next attach of an absent peer
    %% Where the process is: attaching (the first, or the next after a pause), the
    %% bring-up waiting on its timer, or the firmware running over the bus.
    phase = attaching :: attaching | {waiting, erx_bwfm_boot:boot(), reference()} | running,
    waiting_logged = false :: boolean(),
    attached = none :: none | #{ref := reference(), attachment := pid(), monitor := reference()},
    %% The bus, once the firmware runs: erx_bwfm_bus, its pure core.
    bus = none :: none | erx_bwfm_bus:bus()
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

-doc "What the bus dropped, each tagged reason with its count, and the data word's bits counted.".
-spec counts() -> #{term() => pos_integer()}.
counts() ->
    gen_server:call(?MODULE, counts).

init(Options) ->
    {First, Cap} = maps:get(pace, Options, {?ERX_WIFI_ATTACH_PAUSE_MS, ?ERX_WIFI_ATTACH_PAUSE_MAX_MS}),
    Facet = maps:get(facet, Options, fun() -> erx_facets:await(wifi_sdio, none, infinity) end),
    Files = maps:get(files, Options, fun priv_files/0),
    {ok, #state{facet = Facet, files = Files, pause = erx_ladder:pause(First, Cap)}, {continue, attach}}.

handle_continue(attach, State) ->
    attach(State).

handle_call(counts, _From, #state{bus = none} = State) ->
    {reply, #{}, State};
handle_call(counts, _From, #state{bus = Bus} = State) ->
    {reply, erx_bwfm_bus:counts(Bus), State};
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
handle_info({timeout, _Timer, {control, Asked}}, #state{phase = running} = State) ->
    bus({deadline, Asked}, State);
handle_info(more, #state{phase = running} = State) ->
    bus(notice, State);
handle_info(Message, #state{phase = running, attached = #{ref := Ref}} = State) ->
    case erx_sdio:interrupt(Message, Ref) of
        true -> bus(notice, State);
        false -> {noreply, State}
    end;
handle_info(_Message, State) ->
    %% The host's interrupt notices before the bus is armed, and anything else.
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
act({{up, #{rev := Rev, sdio := Sdio}}, done}, State) ->
    log("CYW43455 rev ~b", [Rev]),
    effects(fun(Running) -> arm(Sdio, Running) end, State#state{phase = running});
act({{fail, Why}, done}, State) ->
    log("bring-up failed: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

%%% The bus

%% The bus armed and the conversation's first request, `ver`, made.
arm(Sdio, State) ->
    ask(get, ver, <<0:(?ERX_BWFM_TEXT_BYTES * 8)>>, carry(start(erx_bwfm_bus:start(Sdio)), State)).

%% The bus core's answer to Input carried out.
bus(Input, #state{bus = Bus} = State) ->
    effects(fun(Running) -> carry(erx_bwfm_bus:next(Input, Bus), Running) end, State).

%% A request of the firmware conversation.
ask(Kind, Name, Buffer, #state{bus = Bus} = State) ->
    carry(erx_bwfm_bus:next({request, Kind, Name, Buffer}, Bus), State).

%% The core's effects carried out in order, then what follows them: a read whose
%% answers are its next input, nothing, or the end it names.
carry({Effects, Then, Bus}, State) ->
    then(Then, lists:foldl(fun effect/2, State#state{bus = Bus}, Effects)).

then({read, Steps}, #state{bus = Bus} = State) ->
    carry(erx_bwfm_bus:next({ran, run(State, Steps)}, Bus), State);
then(done, State) ->
    State;
then({stop, Why}, _State) ->
    throw({stop, Why}).

effect({write, Steps}, State) ->
    _ = run(State, Steps),
    State;
effect(rearm, State) ->
    _ = run(State, [rearm]),
    State;
effect(more, State) ->
    self() ! more,
    State;
effect({deadline, Asked}, State) ->
    _ = erlang:start_timer(?ERX_BWFM_CONTROL_MS, self(), {control, Asked}),
    State;
effect({version, Version}, State) ->
    log("the firmware's protocol version is ~b, the host's ~b", [Version, ?ERX_BWFM_SDPCM_VERSION]),
    State;
effect({reply, Name, Answer}, State) ->
    took(Name, Answer, State).

%% The firmware conversation's answers: `ver`'s text logged as one record of its bytes
%% before the first NUL; a refused request ends the process.
took(ver, {ok, Value}, State) ->
    case erx_bwfm_bcdc:text(Value) of
        {ok, Text} -> text_line(<<"firmware ver ">>, Text);
        {drop, Reason} -> throw({stop, {control, ver, Reason}})
    end,
    State;
took(_Name, {ok, _Value}, State) ->
    State;
took(Name, {error, Status}, _State) ->
    throw({stop, {control, Name, Status}}).

%%% Effects

start({Effects, Bus}) ->
    {Effects, done, Bus}.


%% A step of the running firmware, whose failures end the process with their reason.
effects(Step, State) ->
    try Step(State) of
        Next -> {noreply, Next}
    catch
        throw:{stop, Why} -> stop(Why, State)
    end.

stop(detached, State) ->
    log("the card's attachment ended", []),
    {stop, {shutdown, detached}, State};
stop(Why, State) ->
    log("the firmware's conversation ended: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

%% One list on the attachment and its answers; a list refused ends the process.
run(#state{attached = #{ref := Ref, attachment := Attachment}}, Steps) ->
    case erx_sdio:run(Attachment, Ref, Steps) of
        {ok, Results} when length(Results) =:= length(Steps) -> Results;
        {ok, _Results} -> throw({stop, {bus, malformed}});
        {error, {Index, Why}, _Results} -> throw({stop, {bus, {step, Index, Why}}});
        {error, failed} -> throw({stop, detached});
        {error, Why} -> throw({stop, {bus, Why}})
    end.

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

%% The firmware's text as one record, its bytes unchanged: the kernel log escapes them.
text_line(Label, Text) ->
    _ = erx_log:debug([<<"erx_bwfm: ">>, Label, Text]),
    ok.
