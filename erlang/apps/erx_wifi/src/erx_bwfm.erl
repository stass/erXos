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

Once function 2 is ready the process arms the card's interrupt and runs the bus
("The bus"): on each interrupt notice, one list reads the SDIO core's interrupt
status, the next clears the bits read, and reads and acknowledges the host
mailbox's data word when the status raises it, before any frame is read, so a
frame that arrives after the clear raises the next notice; then function 2's
frames, at most `bwfm_list_frames` a notice, each header first or by the last
frame's read-ahead, checked by erx_bwfm_sdpcm and routed by its channel; then
`rearm`. A notice that stops at the cap sends the process `more`, behind the
messages already in its mailbox, in place of the rearm, so one trigger at a time
leads to the next list. The data word's ready and
halt bits are counted and a protocol version other than the host's is logged.

Control ("Control"): one BCDC request in flight, under erx_bwfm_bcdc's id, sent
as soon as SDPCM's window allows and answered within `bwfm_control_ms`. The
first, the firmware's first answer that the design takes as its ready signal,
reads `ver`, logged as one line, `firmware ver TEXT`, of the firmware's bytes up to
their first NUL: the kernel log, the one sink, escapes every record's text, so the
process hands the bytes over unchanged and in one record.

What the bus drops is counted by its tagged reason (counts/0): a frame
erx_bwfm_sdpcm refuses, a control frame that is not the reply in flight, an event
frame erx_bwfm_event refuses or, with no connection to take it, `unexpected_event`,
and a data frame while the port is closed, `port_closed`.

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

%% The interrupt status bits the bus takes and clears: the host mailbox's and the chip's
%% activity (if_bwfm_sdio.c:716-720).
-define(TAKEN, (?ERX_BWFM_INT_HOST_MASK bor ?ERX_BWFM_INT_CHIP_ACTIVE)).

-record(state, {
    facet :: fun(() -> {ok, pid()}),   % waits for the wifi_sdio facet in the registry
    files :: fun(() -> {ok, erx_bwfm_boot:files()} | {error, term()}),
    pause :: erx_ladder:pause(),       % before the next attach of an absent peer
    %% Where the process is: attaching (the first, or the next after a pause), the
    %% bring-up waiting on its timer, or the firmware running over the bus.
    phase = attaching :: attaching | {waiting, erx_bwfm_boot:boot(), reference()} | running,
    waiting_logged = false :: boolean(),
    attached = none :: none | #{ref := reference(), attachment := pid(), monitor := reference()},
    %% The bus, once the firmware runs: the SDIO core's base, SDPCM's window and the next
    %% frame's read-ahead, whether the last list left frames, the control request in
    %% flight (its frame until the window lets it go), the reply it took, and the drops.
    sdio = 0 :: non_neg_integer(),
    window = erx_bwfm_sdpcm:new() :: erx_bwfm_sdpcm:window(),
    ahead = 0 :: non_neg_integer(),
    more = false :: boolean(),
    control = erx_bwfm_bcdc:new() :: erx_bwfm_bcdc:control(),
    request = none :: none | #{name := atom(), timer := reference(), frame := binary() | sent},
    answer = none :: none | {ok, binary()} | {error, integer()},
    counts = #{} :: #{term() => pos_integer()}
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

handle_call(counts, _From, #state{counts = Counts} = State) ->
    {reply, Counts, State};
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
handle_info({timeout, Timer, control}, #state{request = #{timer := Timer, name := Name}} = State) ->
    stop({control_timeout, Name}, State);
handle_info(more, #state{phase = running} = State) ->
    effect(fun bus/1, State);
handle_info(Message, #state{phase = running, attached = #{ref := Ref}} = State) ->
    case erx_sdio:interrupt(Message, Ref) of
        true -> effect(fun bus/1, State);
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
    effect(fun arm/1, State#state{phase = running, sdio = Sdio});
act({{fail, Why}, done}, State) ->
    log("bring-up failed: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

%% The bus armed, function 1's window left on the SDIO core for every list after it, and
%% the firmware's first request sent.
arm(#state{sdio = Sdio} = State) ->
    _ = run(State, [{write, 1, ?ERX_BWFM_F1_WINDOW_LOW, (Sdio bsr 8) band 16#80},
                    {write, 1, ?ERX_BWFM_F1_WINDOW_MID, (Sdio bsr 16) band 16#FF},
                    {write, 1, ?ERX_BWFM_F1_WINDOW_HIGH, (Sdio bsr 24) band 16#FF},
                    rearm]),
    request(get, ver, <<0:(?ERX_BWFM_TEXT_BYTES * 8)>>, State).

%% The firmware's answer to the request in flight.
answered(#state{answer = none} = State) ->
    State;
answered(#state{answer = Answer, request = #{name := Name, timer := Timer}} = State) ->
    _ = erlang:cancel_timer(Timer),
    took(Name, Answer),
    State#state{answer = none, request = none}.

took(ver, {ok, Value}) ->
    case erx_bwfm_bcdc:text(Value) of
        {ok, Text} -> text_line(<<"firmware ver ">>, Text);
        {drop, Reason} -> throw({stop, {control, ver, Reason}})
    end;
took(Name, {error, Status}) ->
    throw({stop, {control, Name, Status}}).

%%% The bus

%% One notice's lists: the status, its clear with the mailbox, the frames, the rearm; then
%% the answer taken and a request the window held sent.
bus(State) ->
    Read = frames(mailbox(State), ?ERX_BWFM_LIST_FRAMES),
    next_trigger(Read),
    send(answered(Read)).

%% Exactly one trigger for the next list: the card rearmed once function 2 has nothing
%% more, or, at the cap, the message `more` and no rearm, so a card still asserting its
%% interrupt adds no second trigger.
next_trigger(#state{more = true}) ->
    self() ! more;
next_trigger(State) ->
    _ = run(State, [rearm]),
    ok.

mailbox(State) ->
    Status = word(run(State, [core_read(State, ?ERX_BWFM_SDIO_INT_STATUS)])) band ?TAKEN,
    Clear = [core_write(State, ?ERX_BWFM_SDIO_INT_STATUS, Status) || Status =/= 0],
    case Status band ?ERX_BWFM_INT_HOST_MAILBOX of
        0 ->
            _ = [run(State, Clear) || Clear =/= []],
            State;
        _ ->
            case run(State, Clear ++ [core_read(State, ?ERX_BWFM_SDIO_TO_HOST_MAILBOX_DATA),
                                      core_write(State, ?ERX_BWFM_SDIO_TO_CHIP_MAILBOX, ?ERX_BWFM_TO_CHIP_INT_ACK)]) of
                [ok, Word, ok] -> host_word(word([Word]), State);
                _ -> throw({stop, {bus, malformed}})
            end
    end.

%% The data word's ready and halt bits counted; at a ready bit, the firmware's protocol
%% version compared with the host's and a mismatch counted, the first logged, so a firmware
%% cannot fill the kernel log with it (brcmfmac sdio.c:1143-1152).
host_word(Word, State) ->
    Version = (Word bsr ?ERX_BWFM_SDPCM_VERSION_SHIFT) band ?ERX_BWFM_SDPCM_VERSION_MASK,
    Ready = Word band (?ERX_BWFM_TO_HOST_FIRMWARE_READY bor ?ERX_BWFM_TO_HOST_DEVICE_READY) =/= 0,
    Mismatch = Ready andalso Version =/= ?ERX_BWFM_SDPCM_VERSION,
    First = not maps:is_key(version_mismatch, State#state.counts),
    _ = [log("the firmware's protocol version is ~b, the host's ~b", [Version, ?ERX_BWFM_SDPCM_VERSION])
         || Mismatch, First],
    lists:foldl(fun count/2, State, [Bit || {Bit, true} <- [{ready, Word band ?ERX_BWFM_TO_HOST_FIRMWARE_READY =/= 0},
                                                            {halt, Word band ?ERX_BWFM_TO_HOST_FIRMWARE_HALT =/= 0},
                                                            {version_mismatch, Mismatch}]]).

%% Function 2's frames, at most Left: header first, or the read-ahead the last frame gave.
frames(State, 0) ->
    State#state{more = true};
frames(#state{ahead = 0} = State, Left) ->
    case run(State, [{read, 2, 0, ?ERX_BWFM_SDPCM_HW_SIZE + ?ERX_BWFM_SDPCM_SW_SIZE, incr}]) of
        [<<Header:12/binary>>] ->
            case erx_bwfm_sdpcm:header(Header) of
                none -> State#state{more = false};
                {drop, Reason} -> frames(count(Reason, State), Left - 1);
                {ok, More} -> frames(frame(<<Header/binary, (rest(State, More))/binary>>, State), Left - 1)
            end;
        _ ->
            throw({stop, {bus, malformed}})
    end;
frames(#state{ahead = Ahead} = State, Left) ->
    case erx_bwfm_sdpcm:frame(rest(State, Ahead), State#state.window) of
        {none, Window} -> State#state{window = Window, ahead = 0, more = false};
        Taken -> frames(taken(Taken, State), Left - 1)
    end.

frame(Bytes, State) ->
    taken(erx_bwfm_sdpcm:frame(Bytes, State#state.window), State).

%% A frame accepted, a glom's subframes read and routed each by its channel, or a drop;
%% a drop ends the read-ahead, so the next read starts from a header.
taken({{ok, Frame, Next}, Window}, State) ->
    route(Frame, State#state{window = Window, ahead = Next});
taken({{glom, Lengths}, Window}, State) ->
    case erx_bwfm_sdpcm:glom(Lengths, rest(State, lists:sum(Lengths)), Window) of
        {{ok, Subframes, Next}, Glommed} ->
            lists:foldl(fun({ok, Frame}, S) -> route(Frame, S);
                           ({drop, Reason}, S) -> count(Reason, S)
                        end, State#state{window = Glommed, ahead = Next}, Subframes);
        {{drop, Reason}, Same} ->
            count(Reason, State#state{window = Same, ahead = 0})
    end;
taken({{drop, Reason}, Window}, State) ->
    count(Reason, State#state{window = Window, ahead = 0});
taken({none, Window}, State) ->
    State#state{window = Window, ahead = 0}.

%% A control frame is the reply in flight or dropped; an event frame goes to
%% erx_bwfm_event and, with no connection to take it, is counted; a data frame is
%% counted while the port is closed.
route(empty, State) ->
    State;
route({control, Bytes}, #state{control = Control} = State) ->
    case erx_bwfm_bcdc:reply(Bytes, Control) of
        {{reply, Answer}, Next} -> State#state{control = Next, answer = Answer};
        {{drop, Reason}, Next} -> count(Reason, State#state{control = Next})
    end;
route({event, Bytes}, State) ->
    case erx_bwfm_event:decode(Bytes) of
        {ok, _Event} -> count(unexpected_event, State);
        {drop, Reason} -> count(Reason, State)
    end;
route({data, _Bytes}, State) ->
    count(port_closed, State).

rest(_State, 0) ->
    <<>>;
rest(State, Length) ->
    case run(State, [{read, 2, 0, Length, incr}]) of
        [Bytes] when byte_size(Bytes) =:= Length -> Bytes;
        _ -> throw({stop, {bus, malformed}})
    end.

%%% Control

%% A request made: one in flight, under its deadline, sent once the window lets it go.
request(Kind, Name, Buffer, #state{control = Control} = State) ->
    Command = case Kind of get -> ?ERX_BWFM_COMMAND_GET_VAR; set -> ?ERX_BWFM_COMMAND_SET_VAR end,
    {ok, Frame, Next} = erx_bwfm_bcdc:request(Kind, Command, <<(atom_to_binary(Name))/binary, 0, Buffer/binary>>,
                                              Control),
    Timer = erlang:start_timer(?ERX_BWFM_CONTROL_MS, self(), control),
    send(State#state{control = Next, request = #{name => Name, timer => Timer, frame => Frame}}).

send(#state{request = #{frame := Frame} = Request, window = Window} = State) when is_binary(Frame) ->
    case erx_bwfm_sdpcm:encode(control, Frame, Window) of
        {ok, Bytes, Next} ->
            _ = run(State, [{write, 2, 0, Bytes, incr}]),
            State#state{request = Request#{frame := sent}, window = Next};
        no_credit ->
            State;
        too_long ->
            throw({stop, {control, maps:get(name, Request), too_long}})
    end;
send(State) ->
    State.

%%% Effects

%% A step of the running firmware, whose failures end the process with their reason.
effect(Step, State) ->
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

word([<<Word:32/little>>]) -> Word;
word(_Results) -> throw({stop, {bus, malformed}}).

%% An SDIO core register through function 1's window, which arm/1 left on the core.
core_read(#state{sdio = Sdio}, Offset) ->
    {read, 1, core_address(Sdio, Offset), 4, incr}.

core_write(#state{sdio = Sdio}, Offset, Value) ->
    {write, 1, core_address(Sdio, Offset), <<Value:32/little>>, incr}.

core_address(Sdio, Offset) ->
    ((Sdio + Offset) band ?ERX_BWFM_WINDOW_OFFSET_MASK) bor ?ERX_BWFM_WINDOW_ACCESS_4B.

count(Reason, #state{counts = Counts} = State) ->
    State#state{counts = maps:update_with(Reason, fun(N) -> N + 1 end, 1, Counts)}.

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
