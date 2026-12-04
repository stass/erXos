%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_bcdc).
-moduledoc """
BCDC, the firmware's control and data protocol inside SDPCM, as a pure core
(docs/design-wifi.md, "The chip", its "Control" and "Data"): control requests
built, replies matched, data headers read and written, and the text and
word-list answers of `ver`, `clmver` and `cap` read.

One control request is in flight at a time. A request carries the next request
id, a 16-bit count that wraps, and allows a reply of at most its own length
after the 16-byte header, as OpenBSD reads the reply back into the request's
buffer (bwfm.c:1617-1644, 1741-1774). A reply is taken only for the request in
flight, by its id, and only within that length; anything else is dropped and
counted by its reason, and the request stays in flight until its own reply or
the control deadline, which the process keeps. Every header the chip sends is
read through the generated codec, which refuses a flag bit no range names.
""".

-include("generated/erx_abi.hrl").

-export([new/0, request/5, pending/1, reply/2, data/1, data_header/1, text/1, words/1]).

-export_type([control/0, reason/0, data_reason/0]).

-define(CONTROL, ?ERX_BWFM_BCDC_CONTROL_SIZE).
-define(DATA, ?ERX_BWFM_BCDC_DATA_SIZE).

-type id() :: 0..?ERX_BWFM_BCDC_CONTROL_FLAGS_ID_MAX.
-record(control, {id = 0 :: id(), pending = none :: none | {id(), non_neg_integer(), term()}}).
-doc "The next request id and the request in flight, with the reply length it allows and its caller's tag.".
-opaque control() :: #control{}.
-doc """
Why a reply, a data frame or an answer was dropped, tagged `bcdc` so that a
count names its layer: shorter than its header (`short`); a flag bit no range
names (`flags`); no request in flight (`unsolicited`); another request's id
(`id`); longer than the request allows
(`length`); a data offset past the frame (`data_offset`); a text without its
terminating zero (`text`).
""".
-type reason() :: {bcdc, short | flags | unsolicited | id | length | data_offset | text}.
-doc "The reasons a data or event frame's header is dropped for, a subset of `reason/0`.".
-type data_reason() :: {bcdc, short | flags | data_offset}.

-doc "No request in flight; the first id is 0.".
-spec new() -> control().
new() ->
    #control{}.

-doc """
A control request of Command, to get or set, carrying Payload, for interface 0,
and the reply it waits for, under the caller's Tag; `busy` while another is in
flight.
""".
-spec request(get | set, non_neg_integer(), binary(), term(), control()) -> {ok, binary(), control()} | busy.
request(Kind, Command, Payload, Tag, #control{id = Id, pending = none}) ->
    Header = erx_abi_layout:encode(bwfm_bcdc_control,
                                   #{command => Command, length => byte_size(Payload),
                                     flags => #{error => 0, set => set(Kind), interface => 0, id => Id},
                                     status => 0}),
    {ok, <<Header/binary, Payload/binary>>,
     #control{id = (Id + 1) rem (?ERX_BWFM_BCDC_CONTROL_FLAGS_ID_MAX + 1), pending = {Id, byte_size(Payload), Tag}}};
request(_Kind, _Command, _Payload, _Tag, #control{}) ->
    busy.

-doc "The tag of the request in flight, `none` when there is none.".
-spec pending(control()) -> term().
pending(#control{pending = none}) -> none;
pending(#control{pending = {_Id, _Allowed, Tag}}) -> Tag.

-doc """
A control-channel frame: the reply to the request in flight, its body or the
firmware's error status as a signed word, which ends the wait; or a drop,
after which the request stays in flight.
""".
-spec reply(binary(), control()) ->
          {{reply, {ok, binary()} | {error, integer()}} | {drop, reason()}, control()}.
reply(Bytes, Control) ->
    try match(Bytes, Control) of
        Answer -> {{reply, Answer}, Control#control{pending = none}}
    catch
        throw:Drop -> {Drop, Control}
    end.

-doc """
A data or event frame's BCDC header: the bytes after it and its data offset,
which counts 4-byte words (bwfm.c:1776-1790).
""".
-spec data(binary()) -> {ok, binary()} | {drop, data_reason()}.
data(<<Header:?DATA/binary, Rest/binary>>) ->
    case erx_abi_layout:decode(bwfm_bcdc_data, Header) of
        {ok, #{data_offset := Words}} when Words * 4 =< byte_size(Rest) ->
            {ok, binary_part(Rest, Words * 4, byte_size(Rest) - Words * 4)};
        {ok, _} -> {drop, {bcdc, data_offset}};
        {error, _} -> {drop, {bcdc, flags}}
    end;
data(_Short) ->
    {drop, {bcdc, short}}.

-doc """
The header of a frame to the chip, for interface 0 at Priority, the frame
right behind it, as OpenBSD writes it (if_bwfm_sdio.c:1178-1182).
""".
-spec data_header(0..?ERX_BWFM_BCDC_DATA_PRIORITY_USER_PRIORITY_MAX) -> binary().
data_header(Priority) ->
    erx_abi_layout:encode(bwfm_bcdc_data,
                          #{flags => #{sum_good => 0, sum_needed => 0, version => ?ERX_BWFM_BCDC_VERSION},
                            priority => #{user_priority => Priority}, flags2 => #{interface => 0},
                            data_offset => 0}).

-doc """
A text answer, such as `ver`'s or `clmver`'s: the bytes before the first zero,
refused without one. Its bytes are the firmware's; they reach a log or `/proc`
only through that sink's escaping.
""".
-spec text(binary()) -> {ok, binary()} | {drop, reason()}.
text(Body) ->
    case binary:match(Body, <<0>>) of
        {End, 1} -> {ok, binary_part(Body, 0, End)};
        nomatch -> {drop, {bcdc, text}}
    end.

-doc "A word-list answer, such as `cap`'s: the text's words, split at spaces.".
-spec words(binary()) -> {ok, [binary()]} | {drop, reason()}.
words(Body) ->
    case text(Body) of
        {ok, Text} -> {ok, binary:split(Text, <<" ">>, [global, trim_all])};
        Drop -> Drop
    end.

match(<<Header:?CONTROL/binary, Body/binary>>, #control{pending = Pending}) ->
    #{flags := #{error := Error, id := Id}, status := Status} =
        case erx_abi_layout:decode(bwfm_bcdc_control, Header) of
            {ok, Decoded} -> Decoded;
            {error, _} -> throw({drop, {bcdc, flags}})
        end,
    case Pending of
        none -> throw({drop, {bcdc, unsolicited}});
        {Waited, _, _} when Waited =/= Id -> throw({drop, {bcdc, id}});
        {_Waited, Allowed, _} -> byte_size(Body) =< Allowed orelse throw({drop, {bcdc, length}})
    end,
    case Error of
        0 -> {ok, Body};
        1 -> <<Signed:32/signed>> = <<Status:32>>, {error, Signed}
    end;
match(_Short, #control{}) ->
    throw({drop, {bcdc, short}}).

set(get) -> 0;
set(set) -> 1.
