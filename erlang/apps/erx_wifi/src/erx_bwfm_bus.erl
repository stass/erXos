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
ignored. A request's frame goes as soon as SDPCM's window lets it; the frame
is held until then, and a control frame that arrives while it is held answers
nothing sent and is dropped as `bcdc_unsolicited`. A deadline's timer is not
cancelled when its request is answered: its tag no longer matches.

What the bus drops is counted by its reason, a member of /proc/wifi's
`wifi_count_reason`: a frame erx_bwfm_sdpcm
refuses, a control frame that is not the reply in flight, an event frame
erx_bwfm_event refuses, and a data frame while the port is closed, `port_closed`; and the data word's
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

-export_type([bus/0, input/0, effect/0, then/0, kind/0, answer/0, reason/0]).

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
    taken = [] :: [effect()]
}).

-record(bus, {
    sdio :: non_neg_integer(),                       % the SDIO core's base
    window = erx_bwfm_sdpcm:new() :: erx_bwfm_sdpcm:window(),
    ahead = 0 :: non_neg_integer(),                  % the next frame's read-ahead
    %% The control request in flight, tagged {Name, Asked, Due}: the caller's name, the
    %% count of requests sent, which its timer names, and its absolute deadline in ms.
    control = erx_bwfm_bcdc:new() :: erx_bwfm_bcdc:control(),
    held = none :: none | binary(),                  % its frame, while the window holds it
    waiting = queue:new() :: queue:queue({kind(), atom(), binary()}),  % behind it, oldest first
    asked = 0 :: non_neg_integer(),                  % the requests sent
    now = 0 :: integer(),                            % the time of the input taken
    pass = idle :: idle | #pass{},
    counts = #{} :: #{atom() => pos_integer()}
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
core asked for, a control request of Kind under Name with its Buffer, or the
deadline of the request Asked.
""".
-type input() :: notice | {ran, [term()]} | {request, kind(), atom(), binary()} | {deadline, pos_integer()}.
-doc """
What the chip process carries out: a list whose answers only end the process
when refused; a trigger, `rearm` or `more`; a control deadline to arm; the
firmware's protocol version to log; a reply to the request Name; an event
erx_bwfm_event took, for erx_bwfm_mlme.
""".
-type effect() :: {write, [erx_sdio:step(), ...]} | rearm | more | {deadline, pos_integer()}
                | {version, non_neg_integer()} | {reply, atom(), answer()} | {event, erx_bwfm_event:event()}.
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
-spec counts(bus()) -> #{atom() => pos_integer()}.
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
step({deadline, Asked}, #bus{control = Control} = Bus) ->
    case erx_bwfm_bcdc:pending(Control) of
        {Name, Asked, _Due} -> throw({stop, {control_timeout, Name}});
        _AnsweredOrAnother -> {[], done, Bus}
    end.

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
%% erx_bwfm_event and, taken, to the chip process; a data frame is
%% counted while the port is closed.
route(empty, Bus) ->
    Bus;
route({control, _Bytes}, #bus{held = Held} = Bus) when Held =/= none ->
    count(bcdc_unsolicited, Bus);
route({control, Bytes}, #bus{control = Control, pass = Pass, now = Now} = Bus) ->
    case {erx_bwfm_bcdc:reply(Bytes, Control), erx_bwfm_bcdc:pending(Control)} of
        {{{reply, _Answer}, _Next}, {Name, _Asked, Due}} when Now > Due ->
            throw({stop, {control_timeout, Name}});
        {{{reply, Answer}, Next}, {Name, _Asked, _Due}} ->
            Bus#bus{control = Next, pass = Pass#pass{taken = [{reply, Name, Answer} | Pass#pass.taken]}};
        {{{drop, Reason}, Next}, _Tag} ->
            count(Reason, Bus#bus{control = Next})
    end;
route({event, Bytes}, #bus{pass = #pass{taken = Taken} = Pass} = Bus) ->
    case erx_bwfm_event:decode(Bytes) of
        {ok, Event} -> Bus#bus{pass = Pass#pass{taken = [{event, Event} | Taken]}};
        {drop, Reason} -> count(Reason, Bus)
    end;
route({data, _Bytes}, Bus) ->
    count(port_closed, Bus).

%% The pass's end: its one trigger, the request the window held if it now lets it go,
%% the reply and the events the pass took, in the order read, and the next request waiting, now that none is in flight.
finish(Trigger, #bus{pass = #pass{taken = Taken}} = Bus) ->
    {Send, Sent} = send(Bus#bus{pass = idle}),
    {Asked, Asking} = ask(Sent),
    {[Trigger | Send] ++ lists:reverse(Taken) ++ Asked, done, Asking}.

%% The data word's halt bit ends the process; its ready bit is counted, and the firmware's
%% protocol version compared with the host's and a mismatch counted, the first also logged.
host_word(Word, _Bus) when Word band ?ERX_BWFM_TO_HOST_FIRMWARE_HALT =/= 0 ->
    throw({stop, firmware_halt});
host_word(Word, Bus) ->
    Version = (Word bsr ?ERX_BWFM_SDPCM_VERSION_SHIFT) band ?ERX_BWFM_SDPCM_VERSION_MASK,
    Ready = Word band (?ERX_BWFM_TO_HOST_FIRMWARE_READY bor ?ERX_BWFM_TO_HOST_DEVICE_READY) =/= 0,
    Mismatch = Ready andalso Version =/= ?ERX_BWFM_SDPCM_VERSION,
    First = Mismatch andalso not maps:is_key(version_mismatch, Bus#bus.counts),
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
            {Send, Sent} = send(Bus#bus{control = Next, held = Frame, waiting = Behind, asked = Asked + 1}),
            {[{deadline, Asked + 1} | Send], Sent};
        _InFlightOrNoneWaiting ->
            {[], Bus}
    end.

%% A request's BCDC command and payload: a variable's name, its zero and its buffer, or
%% a command's buffer alone.
command(get, Name, Buffer) -> {?ERX_BWFM_COMMAND_GET_VAR, <<(atom_to_binary(Name))/binary, 0, Buffer/binary>>};
command(set, Name, Buffer) -> {?ERX_BWFM_COMMAND_SET_VAR, <<(atom_to_binary(Name))/binary, 0, Buffer/binary>>};
command({_GetOrSet, Command}, _Name, Buffer) -> {Command, Buffer}.

%% The request in flight sent once the window lets it go.
send(#bus{held = none} = Bus) ->
    {[], Bus};
send(#bus{held = Frame, window = Window, control = Control} = Bus) ->
    case erx_bwfm_sdpcm:encode(control, Frame, Window) of
        {ok, Bytes, Next} ->
            {[{write, [{write, 2, 0, Bytes, incr}]}], Bus#bus{held = none, window = Next}};
        no_credit ->
            {[], Bus};
        too_long ->
            {Name, _Asked, _Due} = erx_bwfm_bcdc:pending(Control),
            throw({stop, {control, Name, too_long}})
    end.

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

count(Reason, #bus{counts = Counts} = Bus) when ?ERX_IS_WIFI_COUNT_REASON(Reason) ->
    Bus#bus{counts = maps:update_with(Reason, fun(N) -> N + 1 end, 1, Counts)}.
