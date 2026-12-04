%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_svc_status).
-moduledoc """
The format of a service tree's `status` file (docs/design-app-trees.md,
"A status line"): one attribute a line,

    NAME <tab> VALUE <newline>

NAME a system identifier, `[a-z0-9][a-z0-9_-]*` of at most 63 bytes, at
most once in a file, and VALUE the field escape of the attribute's bytes
(erx_text:escape_field/1), which holds no tab, no newline and no character
the line escape changes. It is the form of a `/proc` `status` file's first
two fields.

render/1 is the one writer, which erx_svc:set_status/1 calls, and parse/1
the one reader, which `service` and `ntpctl` show a status through: a
line it did not accept is never shown (AT7).

A reader reads at most `svc_status_max` + 1 bytes (erx_svc_client:read/4),
so input longer than `svc_status_max` is a file that was cut: parse/1
reads the lines of its first `svc_status_max` bytes, drops what follows
their last newline and ends with `partial`, so a cut file is never taken
for a whole one wherever the cut falls.
""".

-include("generated/erx_abi.hrl").

-export([render/1, parse/1]).
-export_type([attribute/0, line/0]).

%% The longest attribute name, as every system identifier (docs/design.md, Decisions).
-define(NAME_MAX, 63).

-doc "An attribute as set_status/1 takes it: its name and its value's bytes.".
-type attribute() :: {Name :: binary(), Value :: binary()}.
-doc """
A line as parse/1 answers it: its name and its value, still field-escaped;
`invalid` for a line the format does not accept; `partial` last, for a file
that was cut.
""".
-type line() :: {Name :: binary(), Escaped :: binary()} | invalid | partial.

-doc """
The text of the status that holds Attributes, in their order, each value
field-escaped; `{error, badarg}` when a name is not an identifier, is
repeated, or a value is not a binary.
""".
-spec render([attribute()]) -> {ok, binary()} | {error, badarg}.
render(Attributes) when is_list(Attributes) ->
    Names = [Name || {Name, Value} <- Attributes, is_identifier(Name), is_binary(Value)],
    Unique = length(lists:usort(Names)) =:= length(Names),
    case length(Names) =:= length(Attributes) andalso Unique of
        true ->
            {ok, iolist_to_binary([[Name, $\t, erx_text:escape_field(Value), $\n]
                                   || {Name, Value} <- Attributes])};
        false ->
            {error, badarg}
    end;
render(_Attributes) ->
    {error, badarg}.

-doc """
The lines of Bytes, a status as a reader read it with a `Max` of
`svc_status_max`: each `{Name, Escaped}`, or `invalid` for a line that is
not an identifier, one tab and text erx_text:unescape_field/1 accepts, for
a name an earlier line holds and for a last line with no newline; and
`partial` last when Bytes is longer than `svc_status_max`, whose lines are
then those of its first `svc_status_max` bytes up to their last newline.
""".
-spec parse(binary()) -> [line()].
parse(Bytes) when byte_size(Bytes) > ?ERX_SVC_STATUS_MAX ->
    Kept = binary:part(Bytes, 0, ?ERX_SVC_STATUS_MAX),
    Whole = case binary:matches(Kept, <<"\n">>) of
                [] -> <<>>;
                Newlines -> {Last, 1} = lists:last(Newlines), binary:part(Kept, 0, Last + 1)
            end,
    lines(Whole) ++ [partial];
parse(Bytes) when is_binary(Bytes) ->
    lines(Bytes).

%% Each line of Bytes; a last one with no newline is invalid.
lines(Bytes) ->
    {Lines, _Seen} = lists:mapfoldl(fun line/2, #{}, split(Bytes)),
    Lines.

%% The lines of Bytes, each {line, Text} for one its newline ends, and {cut, Text}
%% for a last one with none.
split(<<>>) ->
    [];
split(Bytes) ->
    case binary:split(Bytes, <<"\n">>) of
        [Text, Rest] -> [{line, Text} | split(Rest)];
        [Text] -> [{cut, Text}]
    end.

line({cut, _Text}, Seen) ->
    {invalid, Seen};
line({line, Text}, Seen) ->
    case binary:split(Text, <<"\t">>) of
        [Name, Escaped] ->
            Valid = is_identifier(Name) andalso not is_map_key(Name, Seen)
                %% erx-seed: svc-status-a-value-taken-without-the-field-escape-s
                andalso element(1, erx_text:unescape_field(Escaped)) =:= ok,
            case Valid of
                true -> {{Name, Escaped}, Seen#{Name => []}};
                false -> {invalid, Seen}
            end;
        [_NoTab] ->
            {invalid, Seen}
    end.

%% A system identifier: [a-z0-9][a-z0-9_-]*, at most NAME_MAX bytes.
is_identifier(<<First, Rest/binary>> = Name) when byte_size(Name) =< ?NAME_MAX ->
    lower_or_digit(First) andalso
        lists:all(fun(C) -> lower_or_digit(C) orelse C =:= $_ orelse C =:= $- end,
                  binary_to_list(Rest));
is_identifier(_Name) ->
    false.

lower_or_digit(C) -> (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9).
