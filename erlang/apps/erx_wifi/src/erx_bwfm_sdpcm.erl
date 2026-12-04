%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_sdpcm).
-moduledoc """
SDPCM, the framing of the chip's function 2, as a pure core (docs/design-wifi.md,
"The chip", its "The bus" and "The channel is the frame's kind"): the hardware and
software headers both ways, the read-ahead length, glom descriptors and
superframes, and the transmit window across sequence wraparound.

Every byte the chip sends is untrusted. A read is one of two kinds, as OpenBSD
reads it (if_bwfm_sdio.c:1213-1263): `header/1` takes the 12 bytes of a
header-first read and answers how many more to read; `frame/2` takes the whole
read, header-first or read-ahead, and checks the frame whole before any field
is used: the length against its complement, at least the 12 bytes of headers,
no more than was read, the software header through the generated codec, which
refuses a channel-byte bit no range names, the data offset inside the frame, at
most `bwfm_data_bytes` for a data or event frame (brcmfmac sdio.c:304,
1419-1425), and the channel. Each frame comes back tagged by its channel alone,
`{control, Bytes}`, `{event, Bytes}` or `{data, Bytes}`, so an Ethernet frame on
the data channel is never read as an event whatever its ethertype (WF10). A
glom descriptor comes back as its subframe lengths, and `glom/3` splits the
superframe read by them, each subframe checked as a frame of its own whose
channel is data or event. A failed check answers `{drop, Reason}`, one of a
closed set the process counts by; the process then reads the next frame header
first.

The window holds two bytes: the sequence number the next frame carries and the
largest the chip takes, which every accepted software header replaces. Nothing
the chip sends grows it.
""".

-include("generated/erx_abi.hrl").

-export([new/0, header/1, frame/2, glom/3, credit/1, encode/3]).

-export_type([window/0, channel/0, frame/0, reason/0]).

%% A frame's two headers, 12 bytes.
-define(HEADERS, (?ERX_BWFM_SDPCM_HW_SIZE + ?ERX_BWFM_SDPCM_SW_SIZE)).

-record(window, {next = 16#FF :: byte(), max = 0 :: byte()}).
-doc """
The transmit window: `next`, the sequence number the next frame carries, and
`max`, the largest the chip takes. OpenBSD starts at 255 and 0, so the first
control request goes before any frame has come from the chip
(if_bwfm_sdio.c:268).
""".
-opaque window() :: #window{}.
-doc "A frame's kind, its SDPCM channel.".
-type channel() :: control | event | data.
-doc """
An accepted frame: a channel's payload from the data offset to the frame's
length, or `empty`, a frame of headers alone, which carries only the window and
the next length.
""".
-type frame() :: {channel(), binary()} | empty.
-doc """
Why a frame was dropped, `sdpcm_` before each name below so that a count names
its layer: its
length and complement disagree (`checksum`); it declares less than its headers
(`short`) or more than was read (`over_read`);
its software header sets a bit no range names (`flags`); its data offset is
outside the frame (`data_offset`); a data or event frame is longer than
`bwfm_data_bytes` (`too_long`); its channel is none the place takes
(`channel`); or a glom descriptor is empty, odd, names more subframes than
`bwfm_list_frames`, a subframe shorter than its headers or a superframe longer
than `bwfm_frame_bytes`
(`descriptor`).
""".
-type reason() :: sdpcm_checksum | sdpcm_short | sdpcm_over_read | sdpcm_flags | sdpcm_data_offset | sdpcm_too_long
                | sdpcm_channel | sdpcm_descriptor.

-doc "The window before the chip's first frame.".
-spec new() -> window().
new() ->
    #window{}.

-doc """
A header-first read's 12 bytes: `none` when both length words are zero, the
chip's sign that it has no frame; otherwise how many more bytes to read, the
rest of the declared length rounded up to 4 bytes (if_bwfm_sdio.c:1257-1263).
The 16-bit length bounds the whole read at 65,536 bytes, `bwfm_frame_bytes`.
""".
-spec header(<<_:96>>) -> none | {ok, non_neg_integer()} | {drop, reason()}.
header(<<Hw:?ERX_BWFM_SDPCM_HW_SIZE/binary, _:?ERX_BWFM_SDPCM_SW_SIZE/binary>>) ->
    try hw(Hw) of
        none -> none;
        Length -> {ok, round_up(Length, 4) - ?HEADERS}
    catch
        throw:Drop -> Drop
    end.

-doc """
A frame as it was read, the headers and the rest of a header-first read or one
read-ahead read, checked whole. An accepted frame answers its kind and the
length the next read-ahead takes, 0 when the next read starts from a header,
and its software header's largest sequence number replaces the window's. A glom
descriptor answers its subframe lengths and no read-ahead: the next read is the
superframe, whose length is their sum, and it goes to `glom/3`.
""".
-spec frame(binary(), window()) ->
          {none | {ok, frame(), Next :: non_neg_integer()} | {glom, [pos_integer(), ...]} | {drop, reason()},
           window()}.
frame(Bytes, Window) ->
    try accept(Bytes) of
        {{glom, _} = Descriptor, _Next, Max} -> {Descriptor, Window#window{max = Max}};
        {Frame, Next, Max} -> {{ok, Frame, Next}, Window#window{max = Max}}
    catch
        throw:Answer -> {Answer, Window}
    end.

-doc """
A superframe read by its descriptor's Lengths: the superframe's own headers,
then each subframe, the first after those 12 bytes as OpenBSD splits it
(if_bwfm_sdio.c:1350-1356). The superframe's headers must pass a frame's
checks on the glom channel, without the descriptor flag; their largest
sequence number replaces the window's, and their next length is the next
read-ahead. Each subframe is accepted or dropped on its own.
""".
-spec glom([pos_integer(), ...], binary(), window()) ->
          {{ok, [{ok, {event | data, binary()}} | {drop, reason()}], Next :: non_neg_integer()}
           | {drop, reason()}, window()}.
glom([First | Rest] = Lengths, Bytes, Window) ->
    try superframe(Bytes, lists:sum(Lengths)) of
        {Next, Max} ->
            <<_:?HEADERS/binary, Subframes/binary>> = Bytes,
            Results = split([First - ?HEADERS | Rest], Subframes),
            {{ok, Results, Next}, Window#window{max = Max}}
    catch
        throw:Drop -> {Drop, Window}
    end.

-doc """
How many frames the window lets the next list send: the distance from the next
sequence number to the chip's largest, modulo 256, none when that distance's
top bit is set, since the chip's largest is then behind, and at most
`bwfm_list_frames` (if_bwfm_sdio.c:1077-1093).
""".
-spec credit(window()) -> 0..?ERX_BWFM_LIST_FRAMES.
credit(Window) ->
    min(open(Window), ?ERX_BWFM_LIST_FRAMES).

-doc """
A frame to function 2 on Channel, carrying the window's next sequence number,
padded as OpenBSD pads it: to whole blocks of function 2 when it is longer
than one block and not a whole number of them, to 4 bytes otherwise
(if_bwfm_sdio.c:1120-1124). `no_credit` when the window is closed; `too_long`
for a data frame longer than `bwfm_data_bytes`, or any longer than its 16-bit
length holds. The payload is copied once, into the frame.
""".
-spec encode(control | data, iodata(), window()) -> {ok, binary(), window()} | no_credit | too_long.
encode(Channel, Payload, #window{next = Sequence} = Window) ->
    Length = ?HEADERS + iolist_size(Payload),
    case open(Window) of
        0 ->
            no_credit;
        _ when Length > ?ERX_BWFM_DATA_BYTES, Channel =:= data; Length > 16#FFFF ->
            too_long;
        _ ->
            Hw = erx_abi_layout:encode(bwfm_sdpcm_hw, #{length => Length, check => bnot Length band 16#FFFF}),
            Sw = erx_abi_layout:encode(bwfm_sdpcm_sw,
                                       #{sequence => Sequence,
                                         channel => #{number => number(Channel), glom_descriptor => 0},
                                         next_length => 0, data_offset => ?HEADERS, flow_control => 0,
                                         max_sequence => 0, reserved => 0}),
            Pad = padded(Length) - Length,
            Frame = iolist_to_binary([Hw, Sw, Payload, <<0:Pad/unit:8>>]),
            {ok, Frame, Window#window{next = (Sequence + 1) band 16#FF}}
    end.

%% The frame's checks, in the order the design gives them; each failure is a throw
%% the public entry catches.
accept(<<Hw:?ERX_BWFM_SDPCM_HW_SIZE/binary, Sw:?ERX_BWFM_SDPCM_SW_SIZE/binary, _/binary>> = Bytes) ->
    Length = case hw(Hw) of
                 none -> throw(none);
                 Declared -> Declared
             end,
    Length =< byte_size(Bytes) orelse throw({drop, sdpcm_over_read}),
    #{channel := #{number := Number, glom_descriptor := Descriptor}, data_offset := Offset,
      next_length := NextLength, max_sequence := Max} = sw(Sw),
    Frame = binary_part(Bytes, 0, Length),
    {kind(Number, Descriptor, Offset, Frame), NextLength * 16, Max};
accept(_Short) ->
    throw({drop, sdpcm_short}).

%% A frame of headers alone carries only the window and the next length
%% (if_bwfm_sdio.c:1252-1255).
kind(_Number, 0, _Offset, Frame) when byte_size(Frame) =:= ?HEADERS ->
    empty;
%% erx-seed: bwfm-sdpcm-offset
kind(_Number, _Descriptor, Offset, Frame) when Offset < ?HEADERS; Offset > byte_size(Frame) ->
    throw({drop, sdpcm_data_offset});
kind(?ERX_BWFM_CHANNEL_CONTROL, 0, Offset, Frame) ->
    {control, payload(Offset, Frame)};
kind(?ERX_BWFM_CHANNEL_GLOM, 1, _Offset, Frame) ->
    {glom, descriptor(Frame)};
kind(Number, 0, Offset, Frame) ->
    Channel = data_or_event(Number),
    {Channel, sized(Offset, Frame)};
kind(_Number, _Descriptor, _Offset, _Frame) ->
    throw({drop, sdpcm_channel}).

%% A glom descriptor follows the headers, as both drivers read it (if_bwfm_sdio.c:1294-1300;
%% brcmfmac sdio.c:2026-2027): whole 16-bit lengths, each subframe at least its headers,
%% the first also the superframe's, all of them within one read, and at most a pass's
%% frames, `bwfm_list_frames`, since the bus counts each subframe as a frame.
descriptor(<<_:?HEADERS/binary, Descriptor/binary>>)
  when Descriptor =/= <<>>, byte_size(Descriptor) rem 2 =:= 0, byte_size(Descriptor) =< 2 * ?ERX_BWFM_LIST_FRAMES ->
    [First | _] = Lengths = [Length || <<Length:16/little>> <= Descriptor],
    First >= 2 * ?HEADERS andalso lists:all(fun(Length) -> Length >= ?HEADERS end, Lengths)
        andalso lists:sum(Lengths) =< ?ERX_BWFM_FRAME_BYTES
        orelse throw({drop, sdpcm_descriptor}),
    Lengths;
descriptor(_Frame) ->
    throw({drop, sdpcm_descriptor}).

superframe(<<Hw:?ERX_BWFM_SDPCM_HW_SIZE/binary, Sw:?ERX_BWFM_SDPCM_SW_SIZE/binary, _/binary>> = Bytes, Total) ->
    Total =< byte_size(Bytes) orelse throw({drop, sdpcm_over_read}),
    case hw(Hw) of
        none -> throw({drop, sdpcm_short});
        Length -> Length =< byte_size(Bytes) orelse throw({drop, sdpcm_over_read})
    end,
    case sw(Sw) of
        #{channel := #{number := ?ERX_BWFM_CHANNEL_GLOM, glom_descriptor := 0},
          next_length := NextLength, max_sequence := Max} -> {NextLength * 16, Max};
        _ -> throw({drop, sdpcm_channel})
    end;
superframe(_Short, _Total) ->
    throw({drop, sdpcm_short}).

split([], _Bytes) ->
    [];
split([Length | Rest], Bytes) ->
    <<Subframe:Length/binary, More/binary>> = Bytes,
    [subframe(Subframe) | split(Rest, More)].

%% A subframe passes a frame's checks, and only data and event are taken inside a glom
%% (if_bwfm_sdio.c:1386-1403; brcmfmac sdio.c:1427-1437).
subframe(Subframe) ->
    try accept(Subframe) of
        {{Channel, _} = Frame, _Next, _Max} when Channel =:= data; Channel =:= event -> {ok, Frame};
        {empty, _Next, _Max} -> {drop, sdpcm_short};
        _ -> {drop, sdpcm_channel}
    catch
        throw:none -> {drop, sdpcm_short};
        throw:Drop -> Drop
    end.

%% The hardware header: none for the chip's empty sign, else the length checked against
%% its complement and the headers' size.
hw(Hw) ->
    case erx_abi_layout:decode(bwfm_sdpcm_hw, Hw) of
        {ok, #{length := 0, check := 0}} -> none;
        {ok, #{length := Length, check := Check}} when Length bxor Check =/= 16#FFFF -> throw({drop, sdpcm_checksum});
        {ok, #{length := Length}} when Length < ?HEADERS -> throw({drop, sdpcm_short});
        {ok, #{length := Length}} -> Length
    end.

sw(Sw) ->
    case erx_abi_layout:decode(bwfm_sdpcm_sw, Sw) of
        {ok, Header} -> Header;
        {error, _} -> throw({drop, sdpcm_flags})
    end.

data_or_event(?ERX_BWFM_CHANNEL_DATA) -> data;
data_or_event(?ERX_BWFM_CHANNEL_EVENT) -> event;
data_or_event(_Number) -> throw({drop, sdpcm_channel}).

%% brcmfmac bounds a data or event frame's whole length (sdio.c:1419-1425).
sized(Offset, Frame) when byte_size(Frame) =< ?ERX_BWFM_DATA_BYTES ->
    payload(Offset, Frame);
sized(_Offset, _Frame) ->
    throw({drop, sdpcm_too_long}).

payload(Offset, Frame) ->
    binary_part(Frame, Offset, byte_size(Frame) - Offset).

number(control) -> ?ERX_BWFM_CHANNEL_CONTROL;
number(data) -> ?ERX_BWFM_CHANNEL_DATA.

open(#window{next = Next, max = Max}) ->
    case (Max - Next) band 16#FF of
        Open when Open band 16#80 =/= 0 -> 0;
        Open -> Open
    end.

padded(Length) when Length > ?ERX_BWFM_F2_BLOCK, Length rem ?ERX_BWFM_F2_BLOCK =/= 0 ->
    round_up(Length, ?ERX_BWFM_F2_BLOCK);
padded(Length) ->
    round_up(Length, 4).

round_up(Length, Unit) ->
    (Length + Unit - 1) div Unit * Unit.
