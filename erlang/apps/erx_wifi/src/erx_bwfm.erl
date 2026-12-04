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
What the bus drops is counted by the core and read with counts/0.

Once the description is held, the process lends the medium, `wlan0`, to the network
domain ("The `ether` interface and `wlan0`") through erx_ether_lender: it offers the
address, an MTU of 1,500 and a credit of `wifi_ether_credit`, and takes an answer
missing after `wifi_offer_ms` as unanswered, so a facet that stops answering never holds
the process. An offer answered tells the link's driver the port's state, `link down`
while the port is closed, at once and before anything else, and the process monitors
the driver. A facet not installed, an offer refused `busy` or `failed`, one unanswered
and the driver's end, the network domain's among them, are an absent peer: the process
offers again after erx_ladder's pause, the attach's, which an offer answered starts
afresh. While the port is closed, the frames the driver sends are dropped, each counted
`{ether, port_closed}`, and their credit returned at once; a message of an ended link is
counted `{ether, stale}`, one of no shape `{ether, malformed}`, and frames past the
credit, or a credit return, since the process sends the driver no frames while the port
is closed, `{ether, over_credit}`.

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

%% wlan0's MTU, Ethernet's (docs/design-wifi.md, "The `ether` interface and `wlan0`").
-define(MTU, 1500).

-export([start_link/1, counts/0]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {
    facet :: fun(() -> {ok, pid()}),   % waits for the wifi_sdio facet in the registry
    files :: fun(() -> {ok, erx_bwfm_boot:files()} | {error, term()}),
    entropy :: fun((6) -> <<_:48>>),   % the random address's bytes
    pause :: erx_ladder:pause(),       % before the next attach of an absent peer
    %% Where the process is: attaching (the first, or the next after a pause), the
    %% bring-up waiting on its timer, or the firmware running over the bus.
    phase = attaching :: attaching | {waiting, erx_bwfm_boot:boot(), reference()} | running,
    waiting_logged = false :: boolean(),
    attached = none :: none | #{ref := reference(), attachment := pid(), monitor := reference()},
    %% The bus, once the firmware runs: erx_bwfm_bus, its pure core.
    bus = none :: none | erx_bwfm_bus:bus(),
%% wlan0 lent to the network domain: the facet's finder, the pause between offers,
%% where the offer stands (waiting out a pause, asked under its deadline, or a link
%% with its driver), the port's state, which the link's state is, and what the
%% medium dropped.
lend :: fun(() -> pid() | undefined),
lend_pause :: erx_ladder:pause(),
lent = none :: none | pausing | {asking, gen_server:request_id(), reference()}
             | #{driver := pid(), ref := reference(), monitor := reference()},
port = closed :: closed | open,
dropped = #{} :: #{{ether, atom()} => pos_integer()},
    %% The CLM blob until the conversation takes it, the conversation, and the chip's
    %% description once it ends.
    clm = <<>> :: binary(),
    talk = none :: none | erx_bwfm_talk:talk(),
    chip = none :: none | erx_bwfm_talk:description()
}).

-doc """
Starts the chip process, registered under its module's name. Options: `facet`, a
function that answers `{ok, Facet}` once the registry holds the `wifi_sdio` facet
(erx_facets:await/3 with no deadline by default), `files`, a function that answers
the firmware, NVRAM and CLM bytes (read from `priv` by default), `entropy`, a
function that answers six random bytes (erx_bytes:entropy/1 by default), `lend`, a
function that answers the `wlan0` facet or `undefined` (erx_facets:find/1 by default),
and `pace`, the pause's first wait and cap in ms, for the attach and the offer alike.
""".
-spec start_link(#{facet => fun(() -> {ok, pid()}), files => fun(() -> {ok, erx_bwfm_boot:files()} | {error, term()}),
                   entropy => fun((6) -> <<_:48>>), lend => fun(() -> pid() | undefined),
                   pace => {pos_integer(), pos_integer()}}) -> {ok, pid()}.
start_link(Options) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Options, []).

-doc "What the bus and the medium dropped, each tagged reason with its count, and the data word's bits counted.".
-spec counts() -> #{term() => pos_integer()}.
counts() ->
    gen_server:call(?MODULE, counts).

init(Options) ->
    {First, Cap} = maps:get(pace, Options, {?ERX_WIFI_ATTACH_PAUSE_MS, ?ERX_WIFI_ATTACH_PAUSE_MAX_MS}),
    Facet = maps:get(facet, Options, fun() -> erx_facets:await(wifi_sdio, none, infinity) end),
    Files = maps:get(files, Options, fun priv_files/0),
    Entropy = maps:get(entropy, Options, fun erx_bytes:entropy/1),
    Lend = maps:get(lend, Options, fun() -> erx_facets:find(wlan0) end),
    {ok, #state{facet = Facet, files = Files, entropy = Entropy, lend = Lend,
                pause = erx_ladder:pause(First, Cap), lend_pause = erx_ladder:pause(First, Cap)},
     {continue, attach}}.

handle_continue(attach, State) ->
    attach(State).

handle_call(counts, _From, #state{bus = none, dropped = Dropped} = State) ->
    {reply, Dropped, State};
handle_call(counts, _From, #state{bus = Bus, dropped = Dropped} = State) ->
    {reply, maps:merge(erx_bwfm_bus:counts(Bus), Dropped), State};
handle_call(_Request, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

%% The offer's answer is recognized among every message while it is asked.
handle_info(Message, #state{lent = {asking, Request, Timer}} = State) ->
    case erx_ether_lender:answer(Message, Request) of
        no_reply ->
            info(Message, State);
        Answer ->
            _ = erlang:cancel_timer(Timer),
            offered(Answer, State)
    end;
handle_info(Message, State) ->
    info(Message, State).

info(attach, #state{phase = attaching, attached = none} = State) ->
    attach(State);
info({timeout, Timer, waited}, #state{phase = {waiting, Boot, Timer}} = State) ->
    act(erx_bwfm_boot:next(waited, now_ms(), Boot), State);
info({'DOWN', MRef, process, _Attachment, _Detached}, #state{attached = #{monitor := MRef}} = State) ->
    log("the card's attachment ended", []),
    {stop, {shutdown, detached}, State};
info({timeout, _Timer, {control, Asked}}, #state{phase = running} = State) ->
    bus({deadline, Asked}, State);
info(more, #state{phase = running} = State) ->
    bus(notice, State);
info({timeout, Timer, offer}, #state{lent = {asking, Request, Timer}} = State) ->
    case erx_ether_lender:abandon(Request) of
        timeout ->
            log("the network domain did not answer wlan0's offer in ~b ms", [?ERX_WIFI_OFFER_MS]),
            {noreply, lend_later(State)};
        Answer ->
            offered(Answer, State)
    end;
info(offer, #state{lent = pausing} = State) ->
    {noreply, offer(State)};
info({'DOWN', MRef, process, _Driver, _Why}, #state{lent = #{monitor := MRef}} = State) ->
    log("wlan0's link ended; offering again after a pause", []),
    {noreply, lend_later(State)};
info(Message, #state{phase = running, attached = #{ref := Ref}} = State) ->
    case erx_ether_lender:message(Message, link_ref(State)) of
        other ->
            case erx_sdio:interrupt(Message, Ref) of
                true -> bus(notice, State);
                false -> {noreply, State}
            end;
        Lent ->
            {noreply, lent(Lent, State)}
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
act({{up, #{rev := Rev} = Chip}, done}, State) ->
    log("CYW43455 rev ~b", [Rev]),
    effects(fun(Running) -> arm(Chip, Running) end, State#state{phase = running});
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
    {Requests, Started} = talked(Notes, Next, [], Armed#state{clm = <<>>, talk = Talk}),
    hand(Requests, Started).

%% The bus core's answer to Input carried out.
bus(Input, State) ->
    effects(fun(Running) -> step(Input, Running) end, State).

%% Input handed to the core and its answer carried out; then the request the
%% conversation made on hearing a reply among the effects, handed to the core only now
%% that the core waits for its next input.
step(Input, #state{bus = Bus} = State) ->
    {Requests, Carried} = carry(erx_bwfm_bus:next(Input, Bus), State),
    hand(Requests, Carried).

hand(Requests, State) ->
    lists:foldl(fun step/2, State, Requests).

%% The core's effects carried out in order, then what follows them: a read whose
%% answers are its next input, nothing, or the end it names. The effects run while the
%% state holds no bus, so none of them can hand the core an input; they answer the
%% requests the conversation made, for step/2 to hand over after them.
carry({Effects, Then, Bus}, State) ->
    {Requests, Done} = lists:foldl(fun effect/2, {[], State#state{bus = none}}, Effects),
    then(Then, Requests, Done#state{bus = Bus}).

then({read, Steps}, Requests, #state{bus = Bus} = State) ->
    {More, Read} = carry(erx_bwfm_bus:next({ran, run(State, Steps)}, Bus), State),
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
effect({reply, _Name, Answer}, {Requests, #state{talk = Talk} = State}) ->
    {Notes, Next, Heard} = erx_bwfm_talk:heard(Answer, Talk),
    talked(Notes, Next, Requests, State#state{talk = Heard}).

%% What the conversation answers carried out: each note logged, the firmware's text as
%% one record of its bytes, unchanged, since the kernel log escapes them, the address
%% with its source, a setting passed over with its status; then its next request kept
%% for the core, the description held, or the end.
talked(Notes, Next, Requests, State) ->
    lists:foreach(fun note/1, Notes),
    case Next of
        {ask, Kind, Name, Buffer} -> {Requests ++ [{request, Kind, Name, Buffer}], State};
        {chip, Description} -> {Requests, offer(State#state{chip = Description})};
        {fail, Why} -> throw({stop, Why})
    end.

note({text, Label, Text}) ->
    text_line(Label, Text);
note({address, Source, Mac}) ->
    log("address ~s (~s)", [lists:join($:, [io_lib:format("~2.16.0b", [B]) || <<B>> <= Mac]), Source]);
note({passed_over, Name, Status}) ->
    log("the firmware refused ~s with ~b; passed over", [Name, Status]).

%%% wlan0

%% The offer of wlan0 to the network domain's facet, answered within wifi_offer_ms; a
%% facet not yet installed is an absent peer.
offer(#state{lend = Find, chip = #{address := {_Source, Mac}}} = State) ->
    case Find() of
        undefined ->
            lend_later(State);
        Facet ->
            Request = erx_ether_lender:offer(Facet, #{lladdr => Mac, mtu => ?MTU, credit => ?ERX_WIFI_ETHER_CREDIT}),
            State#state{lent = {asking, Request, erlang:start_timer(?ERX_WIFI_OFFER_MS, self(), offer)}}
    end.

%% The next offer after erx_ladder's pause.
lend_later(#state{lend_pause = Pause} = State) ->
    {Ms, Next} = erx_ladder:take_pause(Pause),
    _ = erlang:send_after(Ms, self(), offer),
    State#state{lent = pausing, lend_pause = Next}.

%% An offer answered: the link told the port's state before anything else and its
%% driver monitored, and the pause started afresh. An offer refused as badarg is the
%% process's own fault and ends it; any other refusal is an absent peer.
offered({ok, #{driver := Driver, ref := Ref}}, #state{port = Port, lend_pause = Pause} = State) ->
    ok = erx_ether_lender:link(Driver, Ref, link_state(Port)),
    log("wlan0 lent to the network domain", []),
    {noreply, State#state{lent = #{driver => Driver, ref => Ref, monitor => monitor(process, Driver)},
                          lend_pause = erx_ladder:reset_pause(Pause)}};
offered({error, badarg}, State) ->
    log("the network domain refused wlan0's offer as badarg", []),
    {stop, {shutdown, {offer, badarg}}, State};
offered({error, _Absent}, State) ->
    {noreply, lend_later(State)}.

link_state(closed) -> down;
link_state(open) -> up.

link_ref(#state{lent = #{ref := Ref}}) -> Ref;
link_ref(_State) -> none.

%% A message of the link, or of an ended one. While the port is closed the frames the
%% driver sends are dropped and their credit returned at once; the process sends the
%% driver no frames while the port is closed, so any credit return is over the credit.
lent({frames, Frames}, #state{lent = #{driver := Driver, ref := Ref}, port = closed} = State)
  when length(Frames) =< ?ERX_WIFI_ETHER_CREDIT ->
    case length(Frames) of
        0 -> State;
        N -> ok = erx_ether_lender:credit(Driver, Ref, N), drop(port_closed, N, State)
    end;
lent({frames, _PastTheCredit}, State) ->
    drop(over_credit, 1, State);
lent({credit, _N}, State) ->
    drop(over_credit, 1, State);
lent({drop, Why}, State) ->
    drop(Why, 1, State).

drop(Why, N, #state{dropped = Dropped} = State) ->
    State#state{dropped = maps:update_with({ether, Why}, fun(Count) -> Count + N end, N, Dropped)}.

%%% Effects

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
        {ok, Clm} ?= priv_file(clm),
        {ok, #{firmware => Firmware, nvram => Nvram, clm => Clm}}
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
