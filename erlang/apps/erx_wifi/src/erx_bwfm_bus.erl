%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_bus).
-moduledoc """
The bus and control of a running firmware as a pure core (docs/design-wifi.md,
"The chip", its "The bus" and "Control"): for each input the chip process
hands it, the actions the process carries out next, in order. erx_bwfm keeps
only the effects: it runs the lists, arms the timers, sends itself `more` and
takes the replies.

The inputs are a notice (the card's interrupt, or the `more` a capped notice
left), the answers of the read it asked for, a control request, and a
request's deadline. A notice starts a pass: one list reads the SDIO core's
interrupt status; the next clears the bits read, and reads and acknowledges the
host mailbox's data word when the status raises it, before any frame is read,
so a frame that arrives after the clear raises the next notice; then function
2's frames, at most `bwfm_list_frames` a pass, each header first or by the last
frame's read-ahead, checked by erx_bwfm_sdpcm and routed by its channel. A pass
ends with exactly one trigger for the next: `rearm` once function 2 has nothing
more, or `more` at the cap and no rearm, so a card still asserting its
interrupt adds no second trigger. Then a request the window held is sent, and
the reply the pass took is delivered.

Control: one BCDC request in flight, erx_bwfm_bcdc's, under the caller's name
and the count of requests made, which tags its deadline, so a deadline that
fires after its request was answered names no request and is ignored. A second
request while one is in flight is answered `busy`. The request's frame goes as
soon as SDPCM's window lets it; the frame is held until then. A deadline's timer
is not cancelled when its request is answered: its tag no longer matches.

The process owes the core the answers of a read before any other input: a read
is the last action of its list, and a pass ends before the next notice or request.

What the bus drops is counted by its tagged reason: a frame erx_bwfm_sdpcm
refuses, a control frame that is not the reply in flight, an event frame
erx_bwfm_event refuses or, with no connection to take it, `unexpected_event`,
and a data frame while the port is closed, `port_closed`; and the data word's
ready and halt bits and a protocol version other than the host's, the first
mismatch also as a `version` action for the log, so a firmware cannot fill the
kernel log with it (brcmfmac sdio.c:1143-1152).

A read whose answers do not have the shape it asked for, and a request too long
for a frame, end the process with a `stop` action.
""".

-include("generated/erx_abi.hrl").

-export([start/1, next/2, counts/1]).

-export_type([bus/0, input/0, action/0, answer/0, reason/0]).

%% The interrupt status bits the bus takes and clears: the host mailbox's and the chip's
%% activity (if_bwfm_sdio.c:716-720).
-define(TAKEN, (?ERX_BWFM_INT_HOST_MASK bor ?ERX_BWFM_INT_CHIP_ACTIVE)).
-define(HEADERS, (?ERX_BWFM_SDPCM_HW_SIZE + ?ERX_BWFM_SDPCM_SW_SIZE)).

%% A pass from a notice to its trigger: the read it waits on, the frames it may still
%% read, and the reply it took, delivered at its end. A header-first frame goes
%% status -> mailbox (when the status raises it) -> header -> {rest, ...} -> the next
%% frame; a read-ahead frame is one {ahead, N}; a glom adds one {glom, ...} read.
-record(pass, {
    await = none :: none | status | mailbox | header | {rest, binary(), pos_integer()}
                  | {ahead, pos_integer()} | {glom, [pos_integer(), ...], pos_integer()},
    left = ?ERX_BWFM_LIST_FRAMES :: 0..?ERX_BWFM_LIST_FRAMES,
    reply = [] :: [action()]
}).

-record(bus, {
    sdio :: non_neg_integer(),                       % the SDIO core's base
    window = erx_bwfm_sdpcm:new() :: erx_bwfm_sdpcm:window(),
    ahead = 0 :: non_neg_integer(),                  % the next frame's read-ahead
    control = erx_bwfm_bcdc:new() :: erx_bwfm_bcdc:control(),  % its tag {Name, Asked}
    held = none :: none | binary(),                  % its frame, while the window holds it
    asked = 0 :: non_neg_integer(),                  % the requests made
    pass = idle :: idle | #pass{},
    counts = #{} :: #{term() => pos_integer()}
}).
-doc "The bus of a running firmware: its window, the request in flight, the pass and the drops.".
-opaque bus() :: #bus{}.

-doc """
What the chip process hands the core: a notice, the answers of the read the
core asked for, a control request of a variable Name with its Buffer, or the
deadline of the request Asked.
""".
-type input() :: notice | {ran, [term()]} | {request, get | set, atom(), binary()} | {deadline, pos_integer()}.
-doc """
What the chip process does next: a list whose answers are the core's next
input (`read`, always the last action) or only end the process when refused
(`write`); a trigger, `rearm` or `more`; a control deadline to arm; the
firmware's protocol version to log; a reply to the request Name; the end of the
process.
""".
-type action() :: {read, [erx_sdio:step(), ...]} | {write, [erx_sdio:step(), ...]} | rearm | more
                | {deadline, pos_integer()} | {version, non_neg_integer()} | {reply, atom(), answer()}
                | {stop, reason()}.
-doc "A reply: the firmware's value or error status, or `busy` for a second request.".
-type answer() :: {ok, binary()} | {error, integer()} | busy.
-doc "Why the bus ends the process.".
-type reason() :: {bus, malformed} | {control_timeout, atom()} | {control, atom(), too_long}.

-doc """
The bus of the firmware whose SDIO core is at Sdio, and the list that arms it:
function 1's window left on the SDIO core for every list after it, then the
card's interrupt rearmed.
""".
-spec start(non_neg_integer()) -> {[action()], bus()}.
start(Sdio) ->
    {[{write, [{write, 1, ?ERX_BWFM_F1_WINDOW_LOW, (Sdio bsr 8) band 16#80},
               {write, 1, ?ERX_BWFM_F1_WINDOW_MID, (Sdio bsr 16) band 16#FF},
               {write, 1, ?ERX_BWFM_F1_WINDOW_HIGH, (Sdio bsr 24) band 16#FF},
               rearm]}],
     #bus{sdio = Sdio}}.

-doc "The actions that follow Input, and the bus after it.".
-spec next(input(), bus()) -> {[action()], bus()}.
next(Input, Bus) ->
    try
        step(Input, Bus)
    catch
        throw:{stop, Why} -> {[{stop, Why}], Bus}
    end.

-doc "What the bus dropped, each tagged reason with its count, and the data word's bits counted.".
-spec counts(bus()) -> #{term() => pos_integer()}.
counts(#bus{counts = Counts}) ->
    Counts.

%%% The inputs

step(notice, #bus{pass = idle} = Bus) ->
    await(status, [core_read(Bus, ?ERX_BWFM_SDIO_INT_STATUS)], Bus#bus{pass = #pass{}});
step({ran, Results}, #bus{pass = #pass{await = Await} = Pass} = Bus) ->
    ran(Await, Results, Bus#bus{pass = Pass#pass{await = none}});
step({request, Kind, Name, Buffer}, #bus{pass = idle, control = Control, asked = Asked} = Bus) ->
    Command = case Kind of get -> ?ERX_BWFM_COMMAND_GET_VAR; set -> ?ERX_BWFM_COMMAND_SET_VAR end,
    Payload = <<(atom_to_binary(Name))/binary, 0, Buffer/binary>>,
    case erx_bwfm_bcdc:request(Kind, Command, Payload, {Name, Asked + 1}, Control) of
        {ok, Frame, Next} ->
            {Send, Sent} = send(Bus#bus{control = Next, held = Frame, asked = Asked + 1}),
            {[{deadline, Asked + 1} | Send], Sent};
        busy ->
            {[{reply, Name, busy}], Bus}
    end;
step({deadline, Asked}, #bus{control = Control} = Bus) ->
    case erx_bwfm_bcdc:pending(Control) of
        {Name, Asked} -> throw({stop, {control_timeout, Name}});
        _AnsweredOrAnother -> {[], Bus}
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
        {ok, More} -> await({rest, Header, More}, [f2_read(More)], Bus)
    end;
ran({rest, Header, More}, [Rest], Bus) when byte_size(Rest) =:= More ->
    taken(erx_bwfm_sdpcm:frame(<<Header/binary, Rest/binary>>, Bus#bus.window), Bus);
ran({ahead, Ahead}, [Bytes], Bus) when byte_size(Bytes) =:= Ahead ->
    case erx_bwfm_sdpcm:frame(Bytes, Bus#bus.window) of
        {none, Window} -> finish(rearm, Bus#bus{window = Window, ahead = 0});
        Taken -> taken(Taken, Bus)
    end;
ran({glom, Lengths, Total}, [Bytes], Bus) when byte_size(Bytes) =:= Total ->
    case erx_bwfm_sdpcm:glom(Lengths, Bytes, Bus#bus.window) of
        {{ok, Subframes, Next}, Window} ->
            counted(lists:foldl(fun({ok, Frame}, B) -> route(Frame, B);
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
    await(header, [f2_read(?HEADERS)], Bus);
frames(#bus{ahead = Ahead} = Bus) ->
    await({ahead, Ahead}, [f2_read(Ahead)], Bus).

%% A frame accepted and routed, a glom's superframe read next, or a drop; a drop ends
%% the read-ahead, so the next read starts from a header.
taken({{ok, Frame, Next}, Window}, Bus) ->
    counted(route(Frame, Bus#bus{window = Window, ahead = Next}));
taken({{glom, Lengths}, Window}, Bus) ->
    Total = lists:sum(Lengths),
    await({glom, Lengths, Total}, [f2_read(Total)], Bus#bus{window = Window});
taken({{drop, Reason}, Window}, Bus) ->
    counted(count(Reason, Bus#bus{window = Window, ahead = 0}));
taken({none, Window}, Bus) ->
    counted(Bus#bus{window = Window, ahead = 0}).

%% One more frame of the pass read, a glom with its subframes counting as one, and the
%% next read.
counted(#bus{pass = #pass{left = Left} = Pass} = Bus) ->
    frames(Bus#bus{pass = Pass#pass{left = Left - 1}}).

%% A control frame is the reply in flight or dropped; an event frame goes to
%% erx_bwfm_event and, with no connection to take it, is counted; a data frame is
%% counted while the port is closed.
route(empty, Bus) ->
    Bus;
route({control, Bytes}, #bus{control = Control, pass = Pass} = Bus) ->
    Tag = erx_bwfm_bcdc:pending(Control),
    case erx_bwfm_bcdc:reply(Bytes, Control) of
        {{reply, Answer}, Next} ->
            {Name, _Asked} = Tag,
            Bus#bus{control = Next, held = none, pass = Pass#pass{reply = [{reply, Name, Answer}]}};
        {{drop, Reason}, Next} ->
            count(Reason, Bus#bus{control = Next})
    end;
route({event, Bytes}, Bus) ->
    case erx_bwfm_event:decode(Bytes) of
        {ok, _Event} -> count(unexpected_event, Bus);
        {drop, Reason} -> count(Reason, Bus)
    end;
route({data, _Bytes}, Bus) ->
    count(port_closed, Bus).

%% The pass's end: its one trigger, then the request the window held, if it now lets it
%% go, and the reply the pass took.
finish(Trigger, #bus{pass = #pass{reply = Reply}} = Bus) ->
    {Send, Sent} = send(Bus#bus{pass = idle}),
    {[Trigger | Send] ++ Reply, Sent}.

%% The data word's ready and halt bits counted; at a ready bit, the firmware's protocol
%% version compared with the host's and a mismatch counted, the first also logged.
host_word(Word, Bus) ->
    Version = (Word bsr ?ERX_BWFM_SDPCM_VERSION_SHIFT) band ?ERX_BWFM_SDPCM_VERSION_MASK,
    Ready = Word band (?ERX_BWFM_TO_HOST_FIRMWARE_READY bor ?ERX_BWFM_TO_HOST_DEVICE_READY) =/= 0,
    Mismatch = Ready andalso Version =/= ?ERX_BWFM_SDPCM_VERSION,
    First = Mismatch andalso not maps:is_key(version_mismatch, Bus#bus.counts),
    Bits = [Bit || {Bit, true} <- [{ready, Word band ?ERX_BWFM_TO_HOST_FIRMWARE_READY =/= 0},
                                   {halt, Word band ?ERX_BWFM_TO_HOST_FIRMWARE_HALT =/= 0},
                                   {version_mismatch, Mismatch}]],
    {[{version, Version} || First], lists:foldl(fun count/2, Bus, Bits)}.

%%% Control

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
            {Name, _Asked} = erx_bwfm_bcdc:pending(Control),
            throw({stop, {control, Name, too_long}})
    end.

%%% Helpers

%% The actions of a read the pass waits on.
await(What, Steps, #bus{pass = Pass} = Bus) ->
    {[{read, Steps}], Bus#bus{pass = Pass#pass{await = What}}}.

prepend(First, {Actions, Bus}) ->
    {First ++ Actions, Bus}.

word([<<Word:32/little>>]) -> Word;
word(_Results) -> throw({stop, {bus, malformed}}).

f2_read(Length) ->
    {read, 2, 0, Length, incr}.

%% An SDIO core register through function 1's window, which start/1 left on the core.
core_read(#bus{sdio = Sdio}, Offset) ->
    {read, 1, core_address(Sdio, Offset), 4, incr}.

core_write(#bus{sdio = Sdio}, Offset, Value) ->
    {write, 1, core_address(Sdio, Offset), <<Value:32/little>>, incr}.

core_address(Sdio, Offset) ->
    ((Sdio + Offset) band ?ERX_BWFM_WINDOW_OFFSET_MASK) bor ?ERX_BWFM_WINDOW_ACCESS_4B.

count(Reason, #bus{counts = Counts} = Bus) ->
    Bus#bus{counts = maps:update_with(Reason, fun(N) -> N + 1 end, 1, Counts)}.
