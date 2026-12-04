%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_nvram).
-moduledoc """
The NVRAM text to the chip's form as a pure core (docs/design-wifi.md, "The
NVRAM"), as OpenBSD's `bwfm_nvram_convert` makes it (bwfm.c:3025-3043,
3068-3080).

The text is a pinned third-party file, so its bytes are checked as any
input's: at most `bwfm_nvram_bytes`, or refused as `too_large`. Each line,
carriage returns dropped, is kept unless it is empty or begins with `#`; a
kept line ends in a NUL where its newline was, and a last line with no newline
in none of its own. One to four NULs pad the text to a whole number of words,
and the length token follows: the count of those words in its low 16 bits and
their complement in its high 16, little-endian. The output is at most the
input plus 8 bytes, and `bwfm_nvram_bytes` is a u16, so the count fits its 16
bits. Every other byte passes as it is.

The firmware reads the image as variables between NULs, so the `macaddr`
variable is looked for there, a NUL inside a line starting one: a variable
whose name, the bytes before its first `=`, is `macaddr` must be six fields of
two hexadecimal digits joined by `:` and nothing more, and comes at most once,
or the text is refused as `macaddr`. The chip process compares the chip's
address with it, so an address the converter could not read never passes as
the board's own.
""".

-include("generated/erx_abi.hrl").

-export([convert/1]).

-export_type([reason/0]).

-type reason() :: too_large | macaddr.

-doc "The NVRAM text's image for the chip and its `macaddr` as six bytes, or `none`.".
-spec convert(binary()) -> {ok, binary(), <<_:48>> | none} | {error, {nvram, reason()}}.
convert(Text) when byte_size(Text) > ?ERX_BWFM_NVRAM_BYTES ->
    {error, {nvram, too_large}};
convert(Text) ->
    try
        Body = iolist_to_binary(lines(binary:split(Text, <<"\n">>, [global]))),
        Mac = macaddr(binary:split(Body, <<0>>, [global])),
        Padded = <<Body/binary, 0:((4 - byte_size(Body) rem 4) * 8)>>,
        Words = byte_size(Padded) div 4,
        %% erx-seed: bwfm-nvram-words
        {ok, <<Padded/binary, Words:16/little, (bnot Words):16/little>>, Mac}
    catch
        throw:Reason -> {error, {nvram, Reason}}
    end.

%% Every line but the last had a newline, which a kept one trades for a NUL.
lines([Last]) -> [line(Last)];
lines([Line | More]) -> [ended(line(Line)) | lines(More)].

ended([]) -> [];
ended(Line) -> [Line, 0].

line(Line) -> kept(binary:replace(Line, <<"\r">>, <<>>, [global])).

kept(<<>>) -> [];
kept(<<"#", _/binary>>) -> [];
kept(Line) -> Line.

macaddr(Variables) ->
    case [Value || <<"macaddr=", Value/binary>> <- Variables] of
        [] -> none;
        [Mac] -> address(Mac);
        [_, _ | _] -> throw(macaddr)
    end.

address(<<A:2/binary, $:, B:2/binary, $:, C:2/binary, $:, D:2/binary, $:, E:2/binary, $:, F:2/binary>>) ->
    << <<(octet(Field))>> || Field <- [A, B, C, D, E, F] >>;
address(_Value) ->
    throw(macaddr).

octet(<<High, Low>>) -> hex(High) * 16 + hex(Low).

hex(Byte) when Byte >= $0, Byte =< $9 -> Byte - $0;
hex(Byte) when Byte >= $a, Byte =< $f -> Byte - $a + 10;
hex(Byte) when Byte >= $A, Byte =< $F -> Byte - $A + 10;
hex(_Byte) -> throw(macaddr).
