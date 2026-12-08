%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm).
-moduledoc """
The chip process (docs/design-wifi.md, "The chip"): the one process that talks to
the card, through the WiFi domain's `wifi_sdio` facet of the storage domain's SDIO
host. Its start touches nothing; after it, the process waits for the facet in
the registry, attaches, reads the firmware and the NVRAM text from `erx_wifi`'s
`priv` directory under the names its `firmware` and `nvram` parameters give,
and the CLM blob under its `clm` ("The files"), runs the bring-up
erx_bwfm_boot decides over them to a firmware whose function 2 is ready, logs
the chip and its revision, `CYW43455 rev N`, and holds the attachment.

Where the WiFi domain's row names no firmware, which the image does not supply until
its files are pinned, the bring-up only identifies the chip: the process logs `CYW43455
rev N`, tells the station the radio is `{down, no_firmware}`, which `/proc/wifi`
shows, and holds the attachment without restarting, until the attachment ends.

Once function 2 is ready the process runs the bus and control ("The bus",
"Control") as erx_bwfm_bus, their pure core, decides them: the process hands
the core each interrupt notice, each `more` it sent itself, the answers of
each list the core asks it to read, each control request of the firmware
conversation and each control deadline, and carries out the effects the core
answers, in order: it runs the lists, rearms the card, sends itself `more`,
arms a deadline and hands each reply to the conversation, then runs the read
the core asks for. The effects run while the state holds no bus, so the
request the conversation makes on hearing a reply goes to the core only after
them, once the core waits for its next input. The conversation,
erx_bwfm_talk, reads `ver`, whose answer the design takes as the firmware's
ready signal, and `cur_etheraddr`, loads the CLM blob, reads `clmver`, `cap`
and `mfp`, makes the settings one at a time and ends in the chip's
description, which the process holds. Each of
the firmware's texts, `ver`, `clmver` and `cap`, is logged as one line,
`firmware NAME TEXT`, of its bytes up to their first NUL: the kernel log, the one
sink, escapes every record's text, so the process hands the bytes over unchanged
and in one record; the address is logged with its source, `chip` or `random`.
What the bus drops is counted by the core and read with counts/1.

Once the description is held, the process runs the seam to the station ("The seam to
the station") as erx_bwfm_mlme, its pure core, decides it: the conversation hands the
bus over to the core when it ends, so each reply goes to the one caller whose request
is in flight, the conversation's until the description and the core's after it. The
process hands the core the station's requests, `{credit, N}`, `{start, Country}` and
`{scan, Ref, Spec}`, each reply to the core's requests, each event the bus takes, an
escan result with its data decoded by erx_bwfm_bss, and the scan's deadline, and
carries out the effects it answers, in order: it hands each control request to the bus,
once the bus has carried out the effects of its own input, sends each indication to
the station and arms a timer for the deadline, an absolute time on the process's
clock. The station's requests are trusted: only the station, in the WiFi domain,
sends them (a message from another domain arrives wrapped and matches none), and
one of another shape ends the process. The core starts with no
credit: the station grants it when the description reaches it. An escan result that
erx_bwfm_bss refuses reaches the core as a drop by the check's name, `bss_` first, a
closed set of names that carries none of the firmware's values. The station's process
and this one end together (erx_wifi_sup restarts nothing), so a station never meets
a chip process that has already described itself to another.

Once the description is held, the process lends the medium, `wlan0`, to the network
domain ("The `ether` interface and `wlan0`") through erx_ether_lender, as erx_bwfm_lend,
the lending's pure core, decides: the process hands the core the description's address,
the offer's answer, recognized among its messages or taken at the offer's deadline, its
timers by their references, the driver's end and the driver's messages, and carries out
the actions the core answers, in order: it looks the facet up and sends the offer under
its deadline, starts a pause, gives an offer up, tells the driver the port's state,
monitors it, returns its credit, logs, or ends. An action that makes a request or a timer
hands it back to the core as an input in the same step.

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
  ends it as `{bus, Why}`, a control reply missing past its deadline, or read
  after it, as `{control_timeout, Name}`, a refused control request of the
  bring-up's own as `{control, Name, Status}`, `up` among them, a scan form the
  process does not decode as `{unsupported, Name, Value}`, and the firmware's halt
  bit in the mailbox's data word as `firmware_halt`; a refused `country` or
  `escan` is the seam's, answered to the station;
* a message to the lent link's driver is sent without suspending the process: one
  the network domain's lane refuses ends the link, and the offer is made again
  after the pause;
* the attachment's end ends it: erx_sdio:attach/1 sets the monitor, whose 'DOWN'
  arrives when the SDIO host restarts or the storage domain ends; and a facet
  that has ended fails the attach call, which ends it too.

Every end ends erx_wifi_sup and so the WiFi domain, whose restart by the domain
service, paced by its row's restarts, is granted a new facet and attaches afresh.

Leaving as the stack stops (docs/design-wifi.md, "Leaving as the stack stops"): the
process traps exits, so its supervisor's stop, `shutdown`, reaches terminate/2, which
then, while the seam's core holds a connection, hands the core the station's own
request for it, `{disconnect, Ref, auth_leave}`, and carries out the bus's actions
itself until the request's reply, or the reply to a disassociation the station asked
for that is still unanswered, or `wifi_leave_ms` from terminate/2's start. Each
wait is for what remains of that deadline and each list runs with erx_sdio:run/4,
which takes it, so neither the firmware, the SDIO host nor the connection to the
storage domain keeps the process past it. Any other end sends nothing: the bus it
would send over is what failed. An exit signal from any process but the supervisor
ends the process with its reason, as it would if the process did not trap exits.
""".
-behaviour(gen_server).

-include("generated/erx_abi.hrl").

-export([start_link/1, counts/0, counts/1, address_text/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, terminate/2, format_status/1]).

-record(state, {
    facet :: fun(() -> {ok, pid()}),   % waits for the wifi_sdio facet in the registry
    files :: fun(() -> {ok, erx_bwfm_boot:files()} | none | {error, term()}),
    entropy :: fun((6) -> <<_:48>>),   % the random address's bytes
    station :: pid() | atom(),         % where the chip's description goes
    pause :: erx_ladder:pause(),       % before the next attach of an absent peer
    %% Where the process is: attaching (the first, or the next after a pause), the
    %% bring-up waiting on its timer, or the firmware running over the bus.
    %% With no firmware configured, the chip identified is where the process stays.
    phase = attaching :: attaching | {waiting, erx_bwfm_boot:boot(), reference()} | running | identified,
    waiting_logged = false :: boolean(),
    attached = none :: none | #{ref := reference(), attachment := pid(), monitor := reference()},
    %% The bus, once the firmware runs: erx_bwfm_bus, its pure core.
    bus = none :: none | erx_bwfm_bus:bus(),
    %% The inputs for the bus that an effect made while the core was busy, oldest first:
    %% the conversation's and the seam's requests and the lending's frames and forgets.
    %% Only hand/2 gives them to the core, once it waits for its next input.
    bus_inputs = [] :: [erx_bwfm_bus:input()],
    %% The absolute monotonic time in ms that bounds each list on the attachment:
    %% `infinity` while the process runs, the leave's deadline once its supervisor stops it.
    deadline = infinity :: infinity | integer(),
    %% wlan0 lent to the network domain: the facet's finder and the lending's core.
    find :: fun(() -> pid() | undefined),
    lend :: erx_bwfm_lend:lend(),
    %% The CLM blob until the conversation takes it, the conversation, and the chip's
    %% description once it ends.
    clm = <<>> :: binary(),
    talk = none :: none | erx_bwfm_talk:talk(),
    %% The seam's core, which takes the bus over once the conversation ends.
    mlme = none :: none | erx_bwfm_mlme:mlme(),
    clock :: fun(() -> integer()),     % the monotonic time in ms every core is handed
    timer :: fun((non_neg_integer(), deadline) -> reference()),  % arms the scan's deadline
    chip = none :: none | erx_bwfm_talk:description()
}).

-doc """
Starts the chip process, registered under its module's name. Options: `facet`, a
function that answers `{ok, Facet}` once the registry holds the `wifi_sdio` facet
(erx_facets:await/3 with no deadline by default), `files`, a function that answers
the firmware, NVRAM and CLM bytes, or `none` where no firmware is configured (read
from `priv` by default), `entropy`, a
function that answers six random bytes (erx_bytes:entropy/1 by default), `lend`, a
function that answers the `wlan0` facet or `undefined` (erx_facets:find/1 by default),
`pace`, the pause's first wait and cap in ms, for the attach and the offer alike,
`offer_ms`, the offer's deadline (`wifi_offer_ms` by default), `station`, where the
chip's description and the seam's indications go (erx_wifi_station's registered name
by default), `clock`, the monotonic time in ms the cores are handed (now_ms/0 by
default), which a test may run ahead, and `timer`, which arms a timer of Ms that
sends the process Message (erlang:start_timer/3 by default), which a test may watch.
""".
-spec start_link(#{facet => fun(() -> {ok, pid()}), files => fun(() -> {ok, erx_bwfm_boot:files()} | none | {error, term()}),
                   entropy => fun((6) -> <<_:48>>), lend => fun(() -> pid() | undefined),
                   pace => {pos_integer(), pos_integer()}, offer_ms => pos_integer(),
                   station => pid() | atom(), clock => fun(() -> integer()),
                   timer => fun((non_neg_integer(), deadline) -> reference())}) -> {ok, pid()}.
start_link(Options) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Options, []).

-doc "What the bus, the seam and the medium dropped, each reason with its count, and the data word's bits counted.".
-spec counts() -> erx_wifi_counts:counts().
counts() ->
    counts(5000).

-doc "counts/0's answer within Wait milliseconds, or an exit as gen_server:call/3's.".
-spec counts(timeout()) -> erx_wifi_counts:counts().
counts(Wait) ->
    gen_server:call(?MODULE, counts, Wait).

init(Options) ->
    %% A queued wsec_key request carries key bytes until the chip takes it (docs/design-wifi.md,
    %% "What diagnostics carry"): a crash dump of the domain leaves out its state and no trace reaches it.
    process_flag(sensitive, true),
    %% The supervisor's stop reaches terminate/2, which leaves the network first.
    process_flag(trap_exit, true),
    {First, Cap} = maps:get(pace, Options, {?ERX_WIFI_ATTACH_PAUSE_MS, ?ERX_WIFI_ATTACH_PAUSE_MAX_MS}),
    Facet = maps:get(facet, Options, fun() -> erx_facets:await(wifi_sdio, none, infinity) end),
    Files = maps:get(files, Options, fun priv_files/0),
    Entropy = maps:get(entropy, Options, fun erx_bytes:entropy/1),
    Find = maps:get(lend, Options, fun() -> erx_facets:find(wlan0) end),
    Lend = erx_bwfm_lend:new(#{pace => {First, Cap}, offer_ms => maps:get(offer_ms, Options, ?ERX_WIFI_OFFER_MS)}),
    {ok, #state{facet = Facet, files = Files, entropy = Entropy, find = Find, lend = Lend,
                station = maps:get(station, Options, erx_wifi_station), clock = maps:get(clock, Options, fun now_ms/0),
                timer = maps:get(timer, Options, fun(Ms, Message) -> erlang:start_timer(Ms, self(), Message) end),
                pause = erx_ladder:pause(First, Cap)},
     {continue, attach}}.

handle_continue(attach, State) ->
    attach(State).

handle_call(counts, _From, #state{bus = none, lend = Lend} = State) ->
    {reply, erx_bwfm_lend:dropped(Lend), State};
handle_call(counts, _From, #state{bus = Bus, mlme = Mlme, lend = Lend} = State) ->
    Counts = erx_wifi_counts:merge(erx_bwfm_bus:counts(Bus), erx_bwfm_mlme:counts(Mlme)),
    {reply, erx_wifi_counts:merge(Counts, erx_bwfm_lend:dropped(Lend)), State};
handle_call(_Request, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

%% The offer's answer is recognized among every message while it is asked.
handle_info(Message, #state{lend = Lend} = State) ->
    case erx_bwfm_lend:asked(Lend) of
        none ->
            info(Message, State);
        Asked ->
            case erx_ether_lender:answer(Message, Asked) of
                no_reply -> info(Message, State);
                Answer -> lend({answer, Answer}, State)
            end
    end.

%% An exit signal from any process but the supervisor, whose stop gen_server takes to
%% terminate/2 itself, ends the process with its reason, as the signal would if the
%% process did not trap exits; `shutdown` so leaves as the supervisor's stop does.
info({'EXIT', _Pid, normal}, State) ->
    {noreply, State};
info({'EXIT', _Pid, Reason}, State) ->
    {stop, Reason, State};
info(attach, #state{phase = attaching, attached = none} = State) ->
    attach(State);
info({timeout, Timer, waited}, #state{phase = {waiting, Boot, Timer}, clock = Clock} = State) ->
    act(erx_bwfm_boot:next(waited, Clock(), Boot), State);
info({'DOWN', MRef, process, _Attachment, _Detached}, #state{attached = #{monitor := MRef}} = State) ->
    log("the card's attachment ended", []),
    {stop, {shutdown, detached}, State};
info({timeout, _Timer, {control, Asked}}, #state{phase = running} = State) ->
    bus({deadline, Asked}, State);
info(more, #state{phase = running} = State) ->
    bus(notice, State);
%% The seam's inputs, once the conversation has handed it the bus (talk = none).
info({timeout, _Timer, deadline}, #state{phase = running, talk = none} = State) ->
    seam(deadline, State);
info({start, _Country} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({credit, _N} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({scan, _Ref, _Spec} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({connect, _Ref, _Bss, _Akm, _Pmf, _Elements} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({disconnect, _Ref, _Reason} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({set_keys, _Ref, _Id, _Keys} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({delete_keys, _Ref} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({eapol, _Ref, _Frame} = Message, #state{phase = running, talk = none} = State) ->
    seam({request, Message}, State);
info({auth_frame, _Ref, Frame} = Message, #state{phase = running, talk = none} = State) when is_binary(Frame) ->
    seam({request, Message}, State);
info({auth_result, _Ref, Result} = Message, #state{phase = running, talk = none} = State)
  when Result =:= ok; Result =:= failed ->
    seam({request, Message}, State);
%% The station's port: the gate on data frames, and wlan0's link.
info({port, _Ref, Port}, #state{phase = running, talk = none} = State) when Port =:= open; Port =:= closed ->
    lend({port, Port}, State);
info({timeout, Timer, lend}, State) ->
    lend({timeout, Timer}, State);
info({'DOWN', _MRef, process, Driver, _Why}, State) ->
    lend({down, Driver}, State);
info(Message, #state{phase = running, attached = #{ref := Ref}, lend = Lend} = State) ->
    case erx_ether_lender:message(Message, erx_bwfm_lend:link_ref(Lend), ?ERX_ETHER_MTU_MAX) of
        other ->
            case erx_sdio:interrupt(Message, Ref) of
                true -> bus(notice, State);
                false -> {noreply, State}
            end;
        Decoded ->
            lend({message, Decoded}, State)
    end;
info(_Message, State) ->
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
                {ok, #{clm := Clm} = Files} -> act(erx_bwfm_boot:start(Files), Up#state{clm = Clm});
                none -> act(erx_bwfm_boot:start(none), Up);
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

act({{run, Steps}, Boot}, #state{attached = #{ref := Ref, attachment := Attachment}, clock = Clock} = State) ->
    Answer = erx_sdio:run(Attachment, Ref, Steps),
    act(erx_bwfm_boot:next(Answer, Clock(), Boot), State);
act({{wait, Ms}, Boot}, State) ->
    {noreply, State#state{phase = {waiting, Boot, erlang:start_timer(Ms, self(), waited)}}};
act({{up, #{rev := Rev} = Chip}, done}, State) ->
    log("CYW43455 rev ~b", [Rev]),
    effects(fun(Running) -> arm(Chip, Running) end, State#state{phase = running});
act({{identified, #{rev := Rev}}, done}, #state{station = Station} = State) ->
    log("CYW43455 rev ~b", [Rev]),
    log("no firmware configured: the radio stays down", []),
    Station ! {radio, {down, no_firmware}},
    {noreply, State#state{phase = identified}};
act({{fail, Why}, done}, State) ->
    log("bring-up failed: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

%%% The bus

%% The bus armed and the firmware's conversation started over the chip, the CLM and six
%% random bytes for an address the chip's answer may not give; its first request goes
%% to the core once the arming list is carried out.
arm(#{sdio := Sdio} = Chip, #state{clm = Clm, entropy = Entropy} = State) ->
    {Effects, Bus} = erx_bwfm_bus:start(Sdio),
    {[], Armed} = carry({Effects, done, Bus}, State),
    {Notes, Next, Talk} = erx_bwfm_talk:start(Chip, Clm, Entropy(6)),
    {Requests, Started} = talked(Notes, Next, [], Armed#state{clm = <<>>, talk = Talk, mlme = erx_bwfm_mlme:new()}),
    hand(Requests, Started).

%% The bus core's answer to Input carried out.
bus(Input, State) ->
    effects(fun(Running) -> step(Input, Running) end, State).

%% Input handed to the core and its answer carried out; then the requests the
%% conversation or the seam made on hearing a reply among the effects, and the lending's
%% inputs, handed to the core only now that the core waits for its next input.
step(Input, #state{bus = Bus, clock = Clock} = State) ->
    {Requests, Carried} = carry(erx_bwfm_bus:next(Input, Clock(), Bus), State),
    hand(Requests, Carried).

%% Requests added to the inputs waiting for the bus, then each handed to it in turn,
%% oldest first, until none waits.
hand(Requests, #state{bus_inputs = Waiting} = State) ->
    case Waiting ++ Requests of
        [] -> State;
        [Input | Rest] -> step(Input, State#state{bus_inputs = Rest})
    end.

%% The core's effects carried out in order, then what follows them: a read whose
%% answers are its next input, nothing, or the end it names. The effects run while the
%% state holds no bus, so none of them can hand the core an input; they answer the
%% requests the conversation made, for step/2 to hand over after them.
carry({Effects, Then, Bus}, State) ->
    {Requests, Done} = lists:foldl(fun effect/2, {[], State#state{bus = none}}, Effects),
    then(Then, Requests, Done#state{bus = Bus}).

then({read, Steps}, Requests, #state{bus = Bus, clock = Clock} = State) ->
    Answers = run(State, Steps),
    {More, Read} = carry(erx_bwfm_bus:next({ran, Answers}, Clock(), Bus), State),
    {Requests ++ More, Read};
then(done, Requests, State) ->
    {Requests, State};
then({stop, Why}, _Requests, _State) ->
    throw({stop, Why}).

effect({write, Steps}, {Requests, State}) ->
    _ = run(State, Steps),
    {Requests, State};
effect(rearm, {Requests, State}) ->
    _ = run(State, [rearm]),
    {Requests, State};
effect(more, {Requests, State}) ->
    self() ! more,
    {Requests, State};
effect({deadline, Asked}, {Requests, State}) ->
    _ = erlang:start_timer(?ERX_BWFM_CONTROL_MS, self(), {control, Asked}),
    {Requests, State};
effect({version, Version}, {Requests, State}) ->
    log("the firmware's protocol version is ~b, the host's ~b", [Version, ?ERX_BWFM_SDPCM_VERSION]),
    {Requests, State};
%% A reply goes to the caller whose request is in flight: the seam's core once the
%% conversation has ended (talk = none), the conversation before.
effect({reply, _Name, Answer}, {Requests, #state{talk = none} = State}) ->
    seam_step({reply, Answer}, Requests, State);
effect({reply, _Name, Answer}, {Requests, #state{talk = Talk} = State}) ->
    {Notes, Next, Heard} = erx_bwfm_talk:heard(Answer, Talk),
    talked(Notes, Next, Requests, State#state{talk = Heard});
effect({event, Event}, {Requests, State}) ->
    seam_step(event(Event), Requests, State);
%% The data channel: an EAPOL frame to the seam's core by its source, the pass's other
%% frames to the lent link's, and the credit of the link's frames that left for the chip
%% to it.
effect({eapol, Source, Body}, {Requests, State}) ->
    seam_step({eapol, Source, Body}, Requests, State);
effect({data, Frames}, {Requests, State}) ->
    {Requests, lend_step({received, Frames}, State)};
effect({sent, Ref, N}, {Requests, State}) ->
    {Requests, lend_step({sent, Ref, N}, State)}.

%% What the conversation answers carried out: each note logged, the firmware's text as
%% one record of its bytes, unchanged, since the kernel log escapes them, the address
%% with its source, a setting passed over with its status; then its next request kept
%% for the core, the description held and sent to the station before wlan0 is offered,
%% with the bus handed to the seam's core, or the end. The station is a registered
%% name, so a station not running ends the process (badarg) rather than leave /proc
%% without its chip.
talked(Notes, Next, Requests, #state{station = Station} = State) ->
    lists:foreach(fun note/1, Notes),
    case Next of
        {ask, Kind, Name, Buffer} -> {Requests ++ [{request, Kind, Name, Buffer}], State};
        {chip, #{address := {_Source, Mac}} = Description} ->
            Station ! {chip, Description},
            {Requests, lend_step({chip, Mac}, State#state{talk = none, chip = Description})};
        {fail, Why} -> throw({stop, Why})
    end.

note({text, Label, Text}) ->
    text_line(Label, Text);
note({address, Source, Mac}) ->
    log("address ~s (~s)", [address_text(Mac), Source]);
note({passed_over, Name, Status}) ->
    log("the firmware refused ~s with ~b; passed over", [Name, Status]).

%% A hardware address in its colon form, as `ifconfig` prints an ether address: the one
%% form of every address erXos's WiFi shows, wlan0's in this log and at /proc/wifi, and
%% each BSSID at /proc/wifi/scan (erx_wifi_records).
-spec address_text(<<_:48>>) -> binary().
address_text(Mac) ->
    iolist_to_binary(lists:join($:, [io_lib:format("~2.16.0b", [Octet]) || <<Octet>> <= Mac])).

%%% The seam

%% The seam's core's answer to Input carried out for a message, then its requests handed
%% to the bus, which waits for its next input.
seam(Input, State) ->
    effects(fun(Running) -> seam_hand(Input, Running) end, State).

seam_hand(Input, State) ->
    {Requests, Carried} = seam_step(Input, [], State),
    hand(Requests, Carried).

%% The seam's core's answer to Input carried out in order after Requests: a control
%% request kept for the bus, the station's EAPOL frame kept for it behind those, as the
%% connection's data frame from wlan0's address, the connection's frames still at the bus
%% forgotten at its end, an indication sent to the station, a line logged, a timer armed
%% for the scan's deadline, Due on the process's clock, or the end.
seam_step(Input, Requests, #state{mlme = Mlme, clock = Clock} = State) ->
    case erx_bwfm_mlme:next(Input, Clock(), Mlme) of
        {Effects, done, Next} -> lists:foldl(fun seam_effect/2, {Requests, State#state{mlme = Next}}, Effects);
        {[], {stop, Why}, _Mlme} -> throw({stop, Why})
    end.

seam_effect({request, Kind, Name, Buffer}, {Requests, State}) ->
    {Requests ++ [{request, Kind, Name, Buffer}], State};
seam_effect({eapol, Ref, Destination, Body}, {Requests, #state{chip = #{address := {_Source, Wlan0}}} = State}) ->
    Frame = <<Destination/binary, Wlan0/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, Body/binary>>,
    {Requests ++ [{transmit, {station, Ref}, [Frame]}], State};
seam_effect({forget, Ref}, {Requests, State}) ->
    {Requests ++ [{forget, {station, Ref}}], State};
seam_effect({indicate, Indication}, {Requests, #state{station = Station} = State}) ->
    Station ! Indication,
    {Requests, State};
seam_effect({log, Format, Arguments}, {Requests, State}) ->
    log(Format, Arguments),
    {Requests, State};
seam_effect({deadline, Due}, {Requests, #state{clock = Clock, timer = Timer} = State}) ->
    _ = Timer(max(0, Due - Clock()), deadline),
    {Requests, State}.

%% An event as the seam's core takes it: an escan result with its data decoded, a refusal
%% by its check's name, or the kind of any other event.
event(#{kind := escan_result, status := Status, data := Data}) ->
    case erx_bwfm_bss:decode(Data) of
        {ok, SyncId, Bsss} -> {escan_result, Status, {SyncId, Bsss}};
        {error, Why} -> {escan_result, Status, {drop, erx_bwfm_bss:reason(Why)}}
    end;
event(Event) ->
    {event, Event}.

%%% Leaving as the stack stops

%% The supervisor's stop, `shutdown`, of the running firmware: the leave, under its
%% deadline, wifi_leave_ms from now on the emulator's monotonic clock, which no test runs
%% ahead as it may the cores' clock. The station may have ended first, its crash being
%% what stops the stack, so the leave's indications come back to this process, which
%% drops them, rather than fail on a station not running. Every other end sends nothing.
terminate(shutdown, #state{phase = running, talk = none} = State) ->
    leave(State#state{station = self(), deadline = now_ms() + ?ERX_WIFI_LEAVE_MS});
terminate(_Why, _State) ->
    ok.

%% The station's own disconnect for the connection the core holds, if it holds one, then
%% the wait for the disassociation's reply, the station's own included when it asked for
%% one that has not been answered yet; its end logged unless the reply came: the end the
%% bus or the attachment made, `{bus, timeout}` for a list erx_sdio:run/4 cut off at the
%% deadline among them, or no reply by the deadline. A connect that failed still counts
%% as a connection: the core holds it until the station's next request.
leave(#state{mlme = Mlme} = State) ->
    try awaited(disconnected(erx_bwfm_mlme:connection(Mlme), State)) of
        answered -> ok;
        unanswered -> log("the leave had no reply within ~b ms", [?ERX_WIFI_LEAVE_MS])
    catch
        throw:{stop, Why} -> log("the leave ended: ~0p", [Why])
    end.

disconnected(none, State) ->
    State;
disconnected(Ref, State) ->
    seam_hand({request, {disconnect, Ref, auth_leave}}, State).

%% The leave's one wait, while the disassociation waits for its reply and the deadline
%% has not passed, so no stream of messages stretches it:
%% * the card's notices, `more` and the control deadlines are handed to the bus;
%% * the attachment's end ends the leave;
%% * every other message is dropped, since the process is ending.
awaited(#state{mlme = Mlme, deadline = Deadline} = State) ->
    Remaining = Deadline - now_ms(),
    case erx_bwfm_mlme:leaving(Mlme) of
        false ->
            answered;
        true when Remaining =< 0 ->
            unanswered;
        true ->
            receive
                Message -> awaited(heard(Message, State))
            after Remaining ->
                unanswered
            end
    end.

heard(more, State) ->
    step(notice, State);
heard({timeout, _Timer, {control, Asked}}, State) ->
    step({deadline, Asked}, State);
heard({'DOWN', MRef, process, _Attachment, _Detached}, #state{attached = #{monitor := MRef}}) ->
    throw({stop, detached});
heard(Message, #state{attached = #{ref := Ref}} = State) ->
    case erx_sdio:interrupt(Message, Ref) of
        true -> step(notice, State);
        false -> State
    end.

%%% Keys in the status

-doc """
The process's status and crash report, which never show a key (docs/design-wifi.md,
"Untrusted input"): a `set_keys`'s keys wait in the clear in the buffers of the seam's
core and of the bus, in every state the debug log records and in the message a crash
report names. So the status shows an allow-listed summary, not those terms: the
state's phase, the chip's description and the counts; of the message, only its tag;
and erx_report drops the debug log.
""".
format_status(Status) ->
    erx_report:status(Status, #{state => fun summary/1, message => fun tag/1}).

summary(#state{phase = Phase, chip = Chip, bus = Bus, mlme = Mlme}) ->
    Counts = [erx_bwfm_bus:counts(Bus) || Bus =/= none] ++ [erx_bwfm_mlme:counts(Mlme) || Mlme =/= none],
    #{phase => case Phase of {waiting, _Boot, _Timer} -> waiting; Named -> Named end, chip => Chip,
      counts => erx_wifi_counts:to_list(lists:foldl(fun erx_wifi_counts:merge/2, erx_wifi_counts:new(), Counts))};
summary(_Other) ->
    unknown.

%% A message or a debug log entry by its first atom, never its terms.
%% erx-seed: bwfm-keys-redacted
tag(Entry) when is_tuple(Entry), tuple_size(Entry) > 0, is_atom(element(1, Entry)) -> element(1, Entry);
tag(Entry) when is_atom(Entry) -> Entry;
tag(_Entry) -> term.

%%% wlan0

%% The core's answer to Input carried out, for a message: an action that ends the process
%% ends it with its reason.
lend(Input, State) ->
    effects(fun(Running) -> hand([], lend_step(Input, Running)) end, State).

%% The core's answer to Input carried out, in order; an action that makes a handle the
%% core needs answers the input that hands it back, given to the core once every action
%% of the answer has run, so no action runs on a state its own answer did not make.
lend_step(Input, #state{lend = Lend} = State) ->
    {Actions, Next} = erx_bwfm_lend:next(Input, Lend),
    {Inputs, Carried} = lists:foldl(fun lend_effect/2, {[], State#state{lend = Next}}, Actions),
    lists:foldl(fun lend_step/2, Carried, lists:reverse(Inputs)).

lend_effect({offer, Offer, Ms}, {Inputs, #state{find = Find} = State}) ->
    case Find() of
        undefined -> {[no_facet | Inputs], State};
        Facet ->
            %% The send never suspends the process, so the deadline starts once it is sent.
            case erx_ether_lender:offer(Facet, Offer) of
                {ok, Asked} -> {[{asked, Asked, erlang:start_timer(Ms, self(), lend)} | Inputs], State};
                refused -> {[refused | Inputs], State}
            end
    end;
lend_effect({pause, Ms}, {Inputs, State}) ->
    {[{paused, erlang:start_timer(Ms, self(), lend)} | Inputs], State};
lend_effect({abandon, Asked}, {Inputs, State}) ->
    {[{answer, erx_ether_lender:abandon(Asked)} | Inputs], State};
lend_effect({cancel, Timer}, {Inputs, State}) ->
    _ = erlang:cancel_timer(Timer),
    {Inputs, State};
lend_effect({link, Driver, Ref, Link}, {Inputs, State}) ->
    {sent(erx_ether_lender:link(Driver, Ref, Link), Driver, Inputs), State};
lend_effect({monitor, Driver}, {Inputs, State}) ->
    _ = monitor(process, Driver),
    {Inputs, State};
lend_effect({credit, Driver, Ref, N}, {Inputs, State}) ->
    {sent(erx_ether_lender:credit(Driver, Ref, N), Driver, Inputs), State};
lend_effect({frames, Driver, Ref, Frames}, {Inputs, State}) ->
    {sent(erx_ether_lender:frames(Driver, Ref, Frames), Driver, Inputs), State};
%% The driver's frames to the bus, which hands back the credit of those that left, and a
%% link whose frames the bus is to forget: inputs for the bus, handed to it by hand/2.
lend_effect({transmit, _Ref, _Frames} = Input, {Inputs, State}) ->
    {Inputs, bus_input(Input, State)};
lend_effect({forget, _Ref} = Input, {Inputs, State}) ->
    {Inputs, bus_input(Input, State)};
lend_effect({log, Format, Arguments}, {Inputs, State}) ->
    log(Format, Arguments),
    {Inputs, State};
lend_effect({stop, Why}, _Carried) ->
    throw({stop, Why}).

bus_input(Input, #state{bus_inputs = Waiting} = State) ->
    State#state{bus_inputs = Waiting ++ [Input]}.

%% A message to the driver that its lane refused, rather than suspend the process, is the
%% link's end: the core hears it as the driver's, and offers again after the pause.
sent(ok, _Driver, Inputs) -> Inputs;
sent(busy, Driver, Inputs) -> [{down, Driver} | Inputs].

%%% Effects

%% A step of the running firmware, whose failures end the process with their reason.
effects(Step, State) ->
    try Step(State) of
        Next -> {noreply, Next}
    catch
        throw:{stop, Why} -> stop(Why, State)
    end.

stop({offer, badarg} = Why, State) ->
    {stop, {shutdown, Why}, State};
stop(detached, State) ->
    log("the card's attachment ended", []),
    {stop, {shutdown, detached}, State};
stop(Why, State) ->
    log("the firmware's conversation ended: ~0p", [Why]),
    {stop, {shutdown, Why}, State}.

%% One list on the attachment and its answers, bounded by the state's deadline; a list
%% refused or past the deadline ends the process.
run(#state{attached = #{ref := Ref, attachment := Attachment}, deadline = Deadline}, Steps) ->
    case sdio_run(Attachment, Ref, Steps, Deadline) of
        {ok, Results} when length(Results) =:= length(Steps) -> Results;
        {ok, _Results} -> throw({stop, {bus, malformed}});
        {error, {Index, Why}, _Results} -> throw({stop, {bus, {step, Index, Why}}});
        {error, failed} -> throw({stop, detached});
        {error, Why} -> throw({stop, {bus, Why}})
    end.

sdio_run(Attachment, Ref, Steps, infinity) -> erx_sdio:run(Attachment, Ref, Steps);
sdio_run(Attachment, Ref, Steps, Deadline) -> erx_sdio:run(Attachment, Ref, Steps, Deadline).

%% The files under the names the domain's row gives `erx_wifi`'s parameters, or `none`
%% where the row names no firmware.
priv_files() ->
    maybe
        {ok, _Name} ?= application:get_env(erx_wifi, firmware),
        {ok, Firmware} ?= priv_file(firmware),
        {ok, Nvram} ?= priv_file(nvram),
        {ok, Clm} ?= priv_file(clm),
        {ok, #{firmware => Firmware, nvram => Nvram, clm => Clm}}
    else
        undefined -> none;
        {error, _Why} = Error -> Error
    end.

priv_file(Parameter) ->
    maybe
        {ok, Name} ?= application:get_env(erx_wifi, Parameter),
        {ok, _Bytes} ?= file:read_file(filename:join(code:priv_dir(erx_wifi), Name))
    else
        undefined -> {error, {files, Parameter, unset}};
        {error, Why} -> {error, {files, Parameter, Why}}
    end.

%% The monotonic time in ms, the clock every core is handed by default.
now_ms() ->
    erlang:monotonic_time(millisecond).

log(Format, Arguments) ->
    _ = erx_log:debug(["erx_bwfm: ", io_lib:format(Format, Arguments)]),
    ok.

%% The firmware's text as one record, its bytes unchanged: the kernel log escapes them. A
%% record holds at most ERX_UTCB_BYTES_MAX bytes, so a longer text, which a firmware's
%% `cap` may be, is cut to fit and ends in `...`.
text_line(Label, Text) ->
    Prefix = <<"erx_bwfm: ", Label/binary>>,
    Room = ?ERX_UTCB_BYTES_MAX - byte_size(Prefix),
    Fitted = case byte_size(Text) > Room of
                 true -> <<(binary:part(Text, 0, Room - 3))/binary, "...">>;
                 false -> Text
             end,
    _ = erx_log:debug([Prefix, Fitted]),
    ok.
