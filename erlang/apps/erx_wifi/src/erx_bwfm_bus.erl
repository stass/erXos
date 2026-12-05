%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_bus).
-moduledoc """
The bus and control of a running firmware as a pure core (docs/design-wifi.md,
"The chip", its "The bus" and "Control"): for each input the chip process
hands it, the effects the process carries out, in order, and what it does
then. erx_bwfm keeps only the effects: it runs the lists, arms the timers,
sends itself `more` and takes the replies.

The inputs are a notice (the card's interrupt, or the `more` a capped notice
left), the answers of the read it asked for, a control request, and a
request's deadline. A notice starts a pass: one list reads the SDIO core's
interrupt status; the next clears the bits read, and reads and acknowledges the
host mailbox's data word when the status raises it, before any frame is read,
so a frame that arrives after the clear raises the next notice; then function
2's frames, at most `bwfm_list_frames` a pass, a glom's subframes each a frame,
each header first or by the last frame's read-ahead, checked by erx_bwfm_sdpcm
and routed by its channel. A pass
ends with exactly one trigger for the next: `rearm` once function 2 has nothing
more, or `more` at the cap and no rearm, so a card still asserting its
interrupt adds no second trigger. Then a request the window held is sent, the
reply and the events the pass took are delivered in the order it read them, and
the next request waiting goes in flight. An event erx_bwfm_event takes goes to
the chip process for erx_bwfm_mlme, which decides what concerns the station.

What follows the effects is the input's `then`: a read whose answers the
process owes the core before any other input, nothing, or the process's end.
So a read is last and an end is alone by the type, not by the order of a list.

Every input comes with the chip process's monotonic time in ms when it is handed
over, and a control request in flight holds its absolute deadline in its tag,
`bwfm_control_ms` after the time it went in flight: a reply that the pass reads
after it ends the process as `{control_timeout, Name}`, as its timer would, so a
slow pass cannot stretch the deadline.

Control: the requests come only from the chip process, in the order it makes
them, and only while no pass is reading. Each caller makes its next request
only once its last is answered, so the queue holds at most one request a
caller, and the core has no bound of its own to keep. One is in flight on
the wire, erx_bwfm_bcdc's, under the caller's name and the count of
requests sent, which tags its deadline, armed as it goes in flight, so a
deadline that fires after its request was answered names no request and is
ignored. A request's frame joins the frames to the chip as it goes in flight
and is held there until SDPCM's window lets it go; a control frame that arrives
while it is held answers nothing sent and is dropped as `bcdc_unsolicited`. A
deadline's timer is not cancelled when its request is answered: its tag no
longer matches.

Data: a data frame read is taken behind its BCDC header as a sub-binary of the
frame read, not copied: one of EAPOL's ethertype in its order among the events,
for the station; the pass's others in one `data` effect at its end, for the lent
link, which decides on the port and the credit. Data frames to the chip come
from the chip process, the station's and the lent link's, each with its owner.
They and the requests' frames make one queue, in the order the chip process
handed them over, and go, each data frame behind a BCDC header given as an
iolist, in lists of at most `bwfm_list_frames` as SDPCM's window lets them, so a
frame never overtakes a request made before it nor a request a frame; each
link's frames that left are one `sent` effect. A link forgotten, as its port
closes or it ends, has its frames still queued dropped, counted
`ether_port_closed`, and their credit returned in one `sent` effect. The
station's frames are its connection's, named by the connection's reference: a
connection forgotten, as it ends, has its frames still queued dropped, counted
`stale`, so none reaches the chip after its end; and at most `wifi_ind_credit`
of the station's frames wait, since the station answers an indication with at
most one frame, so one past them, which only a window the firmware holds shut
lets pile up, is dropped and counted `eapol_queue_full`.

What the bus drops is counted by its reason, a member of /proc/wifi's
`wifi_count_reason`: a frame erx_bwfm_sdpcm
refuses, a control frame that is not the reply in flight, an event frame
erx_bwfm_event refuses, a data frame whose BCDC header it refuses or shorter
than an Ethernet header (`ether_short`); and the data word's
ready bit and a protocol version other than the host's, the first mismatch also
as a `version` effect for the log, so a firmware cannot fill the kernel log with
it (brcmfmac sdio.c:1143-1152). The data word's halt bit is the firmware's
trap, after which it answers nothing: it ends the process as `firmware_halt`,
the first rung of the recovery ladder (docs/design-wifi.md, "Failure handling").

A read whose answers do not have the shape it asked for and a request too
long for a frame end the process.
""".

-include("generated/erx_abi.hrl").

-export([start/1, next/3, counts/1]).

-export_type([bus/0, input/0, owner/0, effect/0, then/0, kind/0, answer/0, reason/0]).


%% The interrupt status bits the bus takes and clears: the host mailbox's and the chip's
%% activity (if_bwfm_sdio.c:716-720).
-define(TAKEN, (?ERX_BWFM_INT_HOST_MASK bor ?ERX_BWFM_INT_CHIP_ACTIVE)).
-define(HEADERS, (?ERX_BWFM_SDPCM_HW_SIZE + ?ERX_BWFM_SDPCM_SW_SIZE)).

%% A pass from a notice to its trigger: the read it waits on, the frames it may still
%% read, and the reply and the events it took, newest first, delivered at its end in the
%% order read. A header-first frame goes
%% status -> mailbox (when the status raises it) -> header -> {rest, ...} -> the next
%% frame; a read-ahead frame is one {ahead, N}; a glom adds one {glom, ...} read.
-record(pass, {
    await = none :: none | status | mailbox | header | {rest, binary(), pos_integer()}
                  | {ahead, pos_integer()} | {glom, [pos_integer(), ...], pos_integer()},
    left = ?ERX_BWFM_LIST_FRAMES :: 0..?ERX_BWFM_LIST_FRAMES,
    taken = [] :: [effect()],
    data = [] :: [binary()]                          % the data frames it read, newest first
}).

-record(bus, {
    sdio :: non_neg_integer(),                       % the SDIO core's base
    window = erx_bwfm_sdpcm:new() :: erx_bwfm_sdpcm:window(),
    ahead = 0 :: non_neg_integer(),                  % the next frame's read-ahead
    %% The control request in flight, tagged {Name, Asked, Due}: the caller's name, the
    %% count of requests sent, which its timer names, and its absolute deadline in ms.
    control = erx_bwfm_bcdc:new() :: erx_bwfm_bcdc:control(),
    waiting = queue:new() :: queue:queue({kind(), atom(), binary()}),  % behind it, oldest first
    %% The frames to the chip, oldest first: data frames by their owner, and the request
    %% in flight's frame (`control`) while the window holds it.
    tx = queue:new() :: queue:queue({owner() | control, binary()}),
    asked = 0 :: non_neg_integer(),                  % the requests sent
    now = 0 :: integer(),                            % the time of the input taken
    pass = idle :: idle | #pass{},
    counts = erx_wifi_counts:new() :: erx_wifi_counts:counts()
}).
-doc "The bus of a running firmware: its window, the requests, the pass and the drops.".
-opaque bus() :: #bus{}.

-doc """
A control request's kind: a variable read or set by its name, or a command read
or set by its number, whose name only tags the reply.
""".
-type kind() :: get | set | {get | set, non_neg_integer()}.
-doc """
What the chip process hands the core: a notice, the answers of the read the
core asked for, a control request of Kind under Name with its Buffer, the
deadline of the request Asked, an owner's data frames to the chip, or an owner
whose frames still queued are to be dropped.
""".
-type input() :: notice | {ran, [term()]} | {request, kind(), atom(), binary()} | {deadline, pos_integer()}
               | {transmit, owner(), [binary()]} | {forget, owner()}.
-doc """
Whose data frames the bus sends: the station's connection's, named by the
connection's reference, which hold no credit, or a lent link's, named by its
reference, whose credit returns as they leave for the chip.
""".
-type owner() :: {station, reference()} | reference().
-doc """
What the chip process carries out: a list whose answers only end the process
when refused; a trigger, `rearm` or `more`; a control deadline to arm; the
firmware's protocol version to log; a reply to the request Name; an event
erx_bwfm_event took, for erx_bwfm_mlme; an EAPOL frame's source address and body,
behind its Ethernet header, for the station; the pass's
other data frames, for the lent link; and a lent link's frames written to the chip.
""".
-type effect() :: {write, [erx_sdio:step(), ...]} | rearm | more | {deadline, pos_integer()}
                | {version, non_neg_integer()} | {reply, atom(), answer()} | {event, erx_bwfm_event:event()}
                | {eapol, <<_:48>>, binary()} | {data, [binary(), ...]} | {sent, reference(), pos_integer()}.
-doc """
What the process does after the effects: run a list whose answers are the
core's next input, wait for the next input, or end.
""".
-type then() :: {read, [erx_sdio:step(), ...]} | done | {stop, reason()}.
-doc "A reply: the firmware's value or error status.".
-type answer() :: {ok, binary()} | {error, integer()}.
-doc "Why the bus ends the process.".
-type reason() :: {bus, malformed} | {control_timeout, atom()} | {control, atom(), too_long} | firmware_halt.

-doc """
The bus of the firmware whose SDIO core is at Sdio, and the list that arms it:
function 1's window left on the SDIO core for every list after it, then the
card's interrupt rearmed.
""".
-spec start(non_neg_integer()) -> {[effect()], bus()}.
start(Sdio) ->
    {[{write, [{write, 1, ?ERX_BWFM_F1_WINDOW_LOW, (Sdio bsr 8) band 16#80},
               {write, 1, ?ERX_BWFM_F1_WINDOW_MID, (Sdio bsr 16) band 16#FF},
               {write, 1, ?ERX_BWFM_F1_WINDOW_HIGH, (Sdio bsr 24) band 16#FF},
               rearm]}],
     #bus{sdio = Sdio}}.

-doc "The effects that follow Input, handed over at Now ms, what the process does then, and the bus after it.".
-spec next(input(), integer(), bus()) -> {[effect()], then(), bus()}.
next(Input, Now, Bus) ->
    try
        step(Input, Bus#bus{now = Now})
    catch
        throw:{stop, Why} -> {[], {stop, Why}, Bus}
    end.

-doc "What the bus dropped, each reason with its count, and the data word's bits counted.".
-spec counts(bus()) -> erx_wifi_counts:counts().
counts(#bus{counts = Counts}) ->
    Counts.

%%% The inputs

step(notice, #bus{pass = idle} = Bus) ->
    await(status, [core_read(Bus, ?ERX_BWFM_SDIO_INT_STATUS)], Bus#bus{pass = #pass{}});
step({ran, Results}, #bus{pass = #pass{await = Await} = Pass} = Bus) ->
    ran(Await, Results, Bus#bus{pass = Pass#pass{await = none}});
step({request, Kind, Name, Buffer}, #bus{pass = idle, waiting = Waiting} = Bus) ->
    {Effects, Asking} = ask(Bus#bus{waiting = queue:in({Kind, Name, Buffer}, Waiting)}),
    {Effects, done, Asking};
step({transmit, Owner, Frames}, #bus{pass = idle} = Bus) ->
    Queued = lists:foldl(fun(Frame, Queuing) -> queued(Owner, Frame, Queuing) end, Bus, Frames),
    {Effects, Sent} = send(Queued),
    {Effects, done, Sent};
step({forget, Owner}, #bus{pass = idle, tx = Tx} = Bus) ->
    {Kept, Forgotten} = lists:partition(fun({Queued, _Frame}) -> Queued =/= Owner end, queue:to_list(Tx)),
    forgot(Owner, length(Forgotten), Bus#bus{tx = queue:from_list(Kept)});
step({deadline, Asked}, #bus{control = Control} = Bus) ->
    case erx_bwfm_bcdc:pending(Control) of
        {Name, Asked, _Due} -> throw({stop, {control_timeout, Name}});
        _AnsweredOrAnother -> {[], done, Bus}
    end.

%% A frame queued behind those waiting, or, the station's past the bound, dropped.
queued(Owner, Frame, #bus{tx = Tx} = Bus) ->
    case full(Owner, Tx) of
        true -> count(eapol_queue_full, Bus);
        false -> Bus#bus{tx = queue:in({Owner, Frame}, Tx)}
    end.

full({station, _Ref}, Tx) ->
    length([Frame || {{station, _}, Frame} <- queue:to_list(Tx)]) >= ?ERX_WIFI_IND_CREDIT;
full(_Link, _Tx) ->
    false.

%% N frames of Owner dropped from the queue: a connection's counted `stale`, a lent
%% link's counted `ether_port_closed` and their credit returned.
forgot({station, _Ref}, N, #bus{counts = Counts} = Bus) ->
    {[], done, Bus#bus{counts = erx_wifi_counts:add(stale, N, Counts)}};
forgot(Ref, N, #bus{counts = Counts} = Bus) ->
    {[{sent, Ref, N} || N > 0], done, Bus#bus{counts = erx_wifi_counts:add(ether_port_closed, N, Counts)}}.

%% The answers of the read the pass waited on.
ran(status, Results, Bus) ->
    Status = word(Results) band ?TAKEN,
    Clear = [core_write(Bus, ?ERX_BWFM_SDIO_INT_STATUS, Status) || Status =/= 0],
    case Status band ?ERX_BWFM_INT_HOST_MAILBOX of
        0 ->
            prepend([{write, Clear} || Clear =/= []], frames(Bus));
        _ ->
            await(mailbox, Clear ++ [core_read(Bus, ?ERX_BWFM_SDIO_TO_HOST_MAILBOX_DATA),
                                     core_write(Bus, ?ERX_BWFM_SDIO_TO_CHIP_MAILBOX, ?ERX_BWFM_TO_CHIP_INT_ACK)],
                  Bus)
    end;
ran(mailbox, [ok, Word, ok], Bus) ->
    {Logged, Counted} = host_word(word([Word]), Bus),
    prepend(Logged, frames(Counted));
ran(header, [<<Header:?HEADERS/binary>>], Bus) ->
    case erx_bwfm_sdpcm:header(Header) of
        none -> finish(rearm, Bus);
        {drop, Reason} -> counted(count(Reason, Bus));
        {ok, 0} -> taken(erx_bwfm_sdpcm:frame(Header, Bus#bus.window), Bus);
        {ok, More} -> await({rest, Header, More}, f2_read(More), Bus)
    end;
ran({rest, Header, More}, Results, Bus) ->
    taken(erx_bwfm_sdpcm:frame(<<Header/binary, (joined(Results, More))/binary>>, Bus#bus.window), Bus);
ran({ahead, Ahead}, Results, Bus) ->
    case erx_bwfm_sdpcm:frame(joined(Results, Ahead), Bus#bus.window) of
        {none, Window} -> finish(rearm, Bus#bus{window = Window, ahead = 0});
        Taken -> taken(Taken, Bus)
    end;
ran({glom, Lengths, Total}, Results, Bus) ->
    case erx_bwfm_sdpcm:glom(Lengths, joined(Results, Total), Bus#bus.window) of
        {{ok, Subframes, Next}, Window} ->
            counted(length(Subframes),
                    lists:foldl(fun({ok, Frame}, B) -> route(Frame, B);
                                   ({drop, Reason}, B) -> count(Reason, B)
                                end, Bus#bus{window = Window, ahead = Next}, Subframes));
        {{drop, Reason}, Same} ->
            counted(count(Reason, Bus#bus{window = Same, ahead = 0}))
    end;
ran(_Await, _Results, _Bus) ->
    throw({stop, {bus, malformed}}).

%%% The pass

%% Function 2's next read, header first or the read-ahead the last frame gave, or, once
%% the pass has read its frames, its end with `more` in place of the rearm.
frames(#bus{pass = #pass{left = 0}} = Bus) ->
    finish(more, Bus);
frames(#bus{ahead = 0} = Bus) ->
    await(header, f2_read(?HEADERS), Bus);
frames(#bus{ahead = Ahead} = Bus) ->
    await({ahead, Ahead}, f2_read(Ahead), Bus).

%% A frame accepted and routed, a glom's superframe read next, or a drop; a drop ends
%% the read-ahead, so the next read starts from a header.
taken({{ok, Frame, Next}, Window}, Bus) ->
    counted(route(Frame, Bus#bus{window = Window, ahead = Next}));
taken({{glom, Lengths}, Window}, Bus) ->
    Total = lists:sum(Lengths),
    await({glom, Lengths, Total}, f2_read(Total), Bus#bus{window = Window});
taken({{drop, Reason}, Window}, Bus) ->
    counted(count(Reason, Bus#bus{window = Window, ahead = 0}));
taken({none, Window}, Bus) ->
    counted(Bus#bus{window = Window, ahead = 0}).

%% One more frame of the pass read, or a glom's N subframes, each a frame, and the next
%% read. A glom's subframes are routed whole, at most `bwfm_list_frames` of them
%% (erx_bwfm_sdpcm), so a pass routes fewer than twice the cap.
counted(Bus) ->
    counted(1, Bus).

counted(N, #bus{pass = #pass{left = Left} = Pass} = Bus) ->
    frames(Bus#bus{pass = Pass#pass{left = max(0, Left - N)}}).

%% A control frame is the reply in flight or dropped, and so is one while the request's
%% frame is still held, since it answers nothing sent; an event frame goes to
%% erx_bwfm_event and, taken, to the chip process; a data frame's Ethernet frame,
%% behind its BCDC header, is taken in its order among the events when its ethertype
%% is EAPOL's, for the station, and gathered with the pass's other data frames
%% otherwise, for the lent link. Each is a sub-binary of the bytes read.
route(empty, Bus) ->
    Bus;
route({control, Bytes}, #bus{tx = Tx} = Bus) ->
    case lists:keymember(control, 1, queue:to_list(Tx)) of
        true -> count(bcdc_unsolicited, Bus);
        false -> reply(Bytes, Bus)
    end;
route({event, Bytes}, #bus{pass = #pass{taken = Taken} = Pass} = Bus) ->
    case erx_bwfm_event:decode(Bytes) of
        {ok, Event} -> Bus#bus{pass = Pass#pass{taken = [{event, Event} | Taken]}};
        {drop, Reason} -> count(Reason, Bus)
    end;
route({data, Bytes}, #bus{pass = #pass{taken = Taken, data = Data} = Pass} = Bus) ->
    case erx_bwfm_bcdc:data(Bytes) of
        {ok, <<_Destination:6/binary, Source:6/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, Body/binary>>} ->
            Bus#bus{pass = Pass#pass{taken = [{eapol, Source, Body} | Taken]}};
        {ok, <<_:14/binary, _/binary>> = Frame} ->
            Bus#bus{pass = Pass#pass{data = [Frame | Data]}};
        {ok, _ShorterThanItsHeader} ->
            count(ether_short, Bus);
        {drop, Reason} ->
            count(Reason, Bus)
    end.

%% A control frame while the request in flight has gone: its reply, or dropped.
reply(Bytes, #bus{control = Control, pass = Pass, now = Now} = Bus) ->
    case {erx_bwfm_bcdc:reply(Bytes, Control), erx_bwfm_bcdc:pending(Control)} of
        {{{reply, _Answer}, _Next}, {Name, _Asked, Due}} when Now > Due ->
            throw({stop, {control_timeout, Name}});
        {{{reply, Answer}, Next}, {Name, _Asked, _Due}} ->
            Bus#bus{control = Next, pass = Pass#pass{taken = [{reply, Name, Answer} | Pass#pass.taken]}};
        {{{drop, Reason}, Next}, _Tag} ->
            count(Reason, Bus#bus{control = Next})
    end.

%% The pass's end: its one trigger, what the window now lets go, the reply, the events
%% and the EAPOL frames the pass took, in the order read, its other data frames in one
%% effect, and the next request waiting, now that none is in flight.
finish(Trigger, #bus{pass = #pass{taken = Taken, data = Data}} = Bus) ->
    {Send, Sent} = send(Bus#bus{pass = idle}),
    {Asked, Asking} = ask(Sent),
    Received = lists:reverse(Taken) ++ [{data, lists:reverse(Data)} || Data =/= []],
    {[Trigger | Send] ++ Received ++ Asked, done, Asking}.

%% The data word's halt bit ends the process; its ready bit is counted, and the firmware's
%% protocol version compared with the host's and a mismatch counted, the first also logged.
host_word(Word, _Bus) when Word band ?ERX_BWFM_TO_HOST_FIRMWARE_HALT =/= 0 ->
    throw({stop, firmware_halt});
host_word(Word, Bus) ->
    Version = (Word bsr ?ERX_BWFM_SDPCM_VERSION_SHIFT) band ?ERX_BWFM_SDPCM_VERSION_MASK,
    Ready = Word band (?ERX_BWFM_TO_HOST_FIRMWARE_READY bor ?ERX_BWFM_TO_HOST_DEVICE_READY) =/= 0,
    Mismatch = Ready andalso Version =/= ?ERX_BWFM_SDPCM_VERSION,
    First = Mismatch andalso erx_wifi_counts:count(version_mismatch, Bus#bus.counts) =:= 0,
    Readied = case Word band ?ERX_BWFM_TO_HOST_FIRMWARE_READY of
                  0 -> Bus;
                  _ -> count(ready, Bus)
              end,
    Counted = case Mismatch of
                  true -> count(version_mismatch, Readied);
                  false -> Readied
              end,
    {[{version, Version} || First], Counted}.

%%% Control

%% The oldest request waiting put in flight, with its deadline, its timer's and its own
%% absolute one, when none is; its frame sent if the window lets it go.
ask(#bus{control = Control, waiting = Waiting, asked = Asked, now = Now} = Bus) ->
    case {erx_bwfm_bcdc:pending(Control), queue:out(Waiting)} of
        {none, {{value, {Kind, Name, Buffer}}, Behind}} ->
            {Command, Payload} = command(Kind, Name, Buffer),
            Set = case Kind of get -> get; {get, _} -> get; _ -> set end,
            Tag = {Name, Asked + 1, Now + ?ERX_BWFM_CONTROL_MS},
            {ok, Frame, Next} = erx_bwfm_bcdc:request(Set, Command, Payload, Tag, Control),
            {Send, Sent} = send(Bus#bus{control = Next, tx = queue:in({control, Frame}, Bus#bus.tx),
                                        waiting = Behind, asked = Asked + 1}),
            {[{deadline, Asked + 1} | Send], Sent};
        _InFlightOrNoneWaiting ->
            {[], Bus}
    end.

%% A request's BCDC command and payload: a variable's name, its zero and its buffer, or
%% a command's buffer alone.
command(get, Name, Buffer) -> {?ERX_BWFM_COMMAND_GET_VAR, <<(atom_to_binary(Name))/binary, 0, Buffer/binary>>};
command(set, Name, Buffer) -> {?ERX_BWFM_COMMAND_SET_VAR, <<(atom_to_binary(Name))/binary, 0, Buffer/binary>>};
command({_GetOrSet, Command}, _Name, Buffer) -> {Command, Buffer}.

%% What the window lets go: the frames queued, oldest first, the request in flight's
%% among them in the order it went in flight, so a frame handed over before a request
%% reaches the chip before it, as the station's EAPOL frames must reach it before the key
%% requests that follow them (docs/design-wifi.md, "Concurrency and ordering"), and a
%% frame handed over after a request reaches it after. A list holds at most
%% `bwfm_list_frames` frames; each lent link's frames that left, written or dropped too
%% long, are one `sent` effect, which returns their credit.
send(Bus) ->
    case to_chip(erx_bwfm_sdpcm:credit(Bus#bus.window), [], Bus) of
        {[], Sent} ->
            {[], Sent};
        {Left, Sent} ->
            {Effects, Rest} = send(Sent),
            Writes = [Step || {_Owner, Step} <- Left, Step =/= none],
            {[{write, Writes} || Writes =/= []] ++ credits(Left) ++ Effects, Rest}
    end.

%% At most Room frames encoded, each with its owner, in the order they go: a data frame
%% behind its BCDC header, the request's frame as it is. A data frame too long for SDPCM
%% is dropped and counted, its step `none`; a request too long ends the process.
to_chip(0, Left, Bus) ->
    {lists:reverse(Left), Bus};
to_chip(Room, Left, #bus{tx = Tx, window = Window} = Bus) ->
    case queue:out(Tx) of
        {{value, {Owner, Frame}}, Behind} ->
            case encode(Owner, Frame, Window) of
                {ok, Bytes, Next} ->
                    Written = {Owner, {write, 2, 0, Bytes, incr}},
                    to_chip(Room - 1, [Written | Left], Bus#bus{tx = Behind, window = Next});
                too_long when Owner =:= control ->
                    {Name, _Asked, _Due} = erx_bwfm_bcdc:pending(Bus#bus.control),
                    throw({stop, {control, Name, too_long}});
                too_long ->
                    to_chip(Room, [{Owner, none} | Left], count(sdpcm_too_long, Bus#bus{tx = Behind}))
            end;
        {empty, _} ->
            {lists:reverse(Left), Bus}
    end.

%% One queued frame as SDPCM carries it; Room, the window's credit, leaves it open.
encode(control, Frame, Window) -> erx_bwfm_sdpcm:encode(control, Frame, Window);
encode(_Owner, Frame, Window) -> erx_bwfm_sdpcm:encode(data, [erx_bwfm_bcdc:data_header(0), Frame], Window).

%% Each lent link's frames that left, counted once a link.
credits(Left) ->
    Links = [Ref || {Ref, _Step} <- Left, is_reference(Ref)],
    [{sent, Ref, length(Sent)} || Ref := Sent <- maps:groups_from_list(fun(Link) -> Link end, Links)].

%%% Helpers

%% A read the pass waits on, after no effects.
await(What, Steps, #bus{pass = Pass} = Bus) ->
    {[], {read, Steps}, Bus#bus{pass = Pass#pass{await = What}}}.

prepend(First, {Effects, Then, Bus}) ->
    {First ++ Effects, Then, Bus}.

word([<<Word:32/little>>]) -> Word;
word(_Results) -> throw({stop, {bus, malformed}}).

%% Function 2's read of Length bytes: one step, or, for more than one block and not a
%% whole number of them, its whole blocks and then the tail, since a CMD53 carries either
%% at most one block's bytes or whole blocks (docs/design-wifi.md, "The `sdio`
%% interface"). The FIFO's address is the same for both.
f2_read(Length) when Length > ?ERX_BWFM_F2_BLOCK, Length rem ?ERX_BWFM_F2_BLOCK =/= 0 ->
    Tail = Length rem ?ERX_BWFM_F2_BLOCK,
    [{read, 2, 0, Length - Tail, incr}, {read, 2, 0, Tail, incr}];
f2_read(Length) ->
    [{read, 2, 0, Length, incr}].

%% A read's answers joined, each a binary, Length bytes in all.
joined(Results, Length) ->
    case lists:all(fun is_binary/1, Results) andalso iolist_size(Results) =:= Length of
        true -> iolist_to_binary(Results);
        false -> throw({stop, {bus, malformed}})
    end.

%% An SDIO core register through function 1's window, which start/1 left on the core.
core_read(#bus{sdio = Sdio}, Offset) ->
    {read, 1, core_address(Sdio, Offset), 4, incr}.

core_write(#bus{sdio = Sdio}, Offset, Value) ->
    {write, 1, core_address(Sdio, Offset), <<Value:32/little>>, incr}.

core_address(Sdio, Offset) ->
    ((Sdio + Offset) band ?ERX_BWFM_WINDOW_OFFSET_MASK) bor ?ERX_BWFM_WINDOW_ACCESS_4B.

count(Reason, #bus{counts = Counts} = Bus) ->
    Bus#bus{counts = erx_wifi_counts:bump(Reason, Counts)}.
