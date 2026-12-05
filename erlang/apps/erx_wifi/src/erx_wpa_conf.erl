%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_conf).

-moduledoc """
The reader of `wpa_supplicant.conf` (docs/design-wifi.md, "Configuration,
credentials and control"; its fuzz target is `fuzz_wpa_conf`): a pure function from
the file's bytes, which are untrusted, to the country it sets and the network blocks
of erx_wifi_choose, each with every key filled in.

The subset read is the design's, in the form FreeBSD's wpa_supplicant.conf(5)
describes: `parameter=value` lines with no spaces around `=`, `network={` and `}`
on lines of their own, and comments as whole lines that start with `#`. Blank space
at a line's ends is not part of it.

* Globals: `country=CC`, two letters `A` to `Z`, at most once; `ctrl_interface`,
  `ctrl_interface_group` and `update_config`, taken and ignored.
* A block's keys, each at most once: `ssid`, required, quoted or hexadecimal, 1 to
  32 bytes, named by no other block; `scan_ssid` 0 or 1; `key_mgmt`, a
  space-separated list of `NONE`, `WPA-PSK`, `WPA-PSK-SHA256` and `SAE`, `NONE`
  only alone; `ieee80211w` 0, 1 or 2; and `priority`, a signed 32-bit integer. A
  quoted SSID holds printable ASCII bytes other than `"` and `\`; any other SSID is
  written in hexadecimal, so no escape is read differently here and by
  wpa_supplicant.
* A key a block leaves out has the default block's value, except that an open
  block (`key_mgmt=NONE`) has `ieee80211w` 0, as the open block of `want` has: no
  open network protects management frames, so an open block that states 1 or 2 is
  refused, as is a block that allows `SAE` with `ieee80211w` 0, since SAE never
  joins without PMF. Each is refused at the later of the two keys' lines, or at the
  block's `network={` line where it states neither.
* `psk`, `sae_password` and `sae_password_id`, in a block or not, are refused as
  `secret_in_file`: the key holder keeps secrets, never the file.

Anything else refuses the whole file as `{config, Line, Key}`, since a key not
understood may narrow what a block allows. `Key` is the line's key as written, a
binary of at most `?KEY_MAX` bytes of `a` to `z`, `0` to `9` and `_`, or the line's
form where it has none: `syntax` for a line of no form above, a `}` outside a block,
a `network={` inside one or a block the file never closes (at its `network={`
line), `too_large` for the line holding the first byte past `wifi_conf_max`, and
`too_many_networks` for the `network={` line of a block past `wifi_networks_max`. A
block without `ssid` is refused at its `network={` line.

A refusal leaves at its first error: one throw, caught in parse/1. No atom is made
from the file.
""".

-export([parse/1]).
-export_type([conf/0, refusal/0]).

-include("generated/erx_abi.hrl").

-type ssid() :: erx_wifi_mlme:ssid().
-type conf() :: #{country := erx_wifi_mlme:country() | none, blocks := #{ssid() => erx_wifi_choose:block()}}.
-type key() :: binary() | syntax | too_large | too_many_networks | secret_in_file.
-type refusal() :: {config, pos_integer(), key()}.

%% A block being read: the line of its `network={` and each key stated, by the block's
%% field it fills, with its line and value.
-type field() :: ssid | scan_ssid | key_mgmt | ieee80211w | priority.
-type open_block() :: #{line := pos_integer(), keys := #{field() => {pos_integer(), term()}}}.
-type state() :: #{country := erx_wifi_mlme:country() | none, blocks := #{ssid() => erx_wifi_choose:block()},
                   block := open_block() | none}.

-define(PRIORITY_MIN, -16#80000000).
-define(PRIORITY_MAX, 16#7fffffff).
%% The longest key the file may hold, `ctrl_interface_group`'s, so a refusal's key is
%% short wherever it is shown.
-define(KEY_MAX, 20).

-doc """
The file's country, `none` where it sets none, and its blocks by SSID; or the
refusal of its first error, where whether a block's `key_mgmt` and `ieee80211w`
agree is an error of its `}`.
""".
-spec parse(binary()) -> {ok, conf()} | {error, refusal()}.
parse(Bytes) ->
    try
        {ok, read(Bytes)}
    catch
        throw:{config, _, _} = Refusal -> {error, Refusal}
    end.

read(Bytes) when byte_size(Bytes) > ?ERX_WIFI_CONF_MAX ->
    refuse(line_of_byte(Bytes, ?ERX_WIFI_CONF_MAX), too_large);
read(Bytes) ->
    Lines = lists:enumerate(binary:split(Bytes, <<"\n">>, [global])),
    case lists:foldl(fun line/2, #{country => none, blocks => #{}, block => none}, Lines) of
        #{block := #{line := Open}} -> refuse(Open, syntax);
        #{country := Country, blocks := Blocks} -> #{country => Country, blocks => Blocks}
    end.

%% The line, counted from 1, that holds the byte at offset At.
line_of_byte(Bytes, At) -> 1 + length(binary:matches(Bytes, <<"\n">>, [{scope, {0, At}}])).

-spec line({pos_integer(), binary()}, state()) -> state().
line({Line, Text}, State) ->
    case {form(Line, trim(Text)), State} of
        {blank, _} -> State;
        {open, #{block := none, blocks := Blocks}} when map_size(Blocks) >= ?ERX_WIFI_NETWORKS_MAX ->
            refuse(Line, too_many_networks);
        {open, #{block := none}} -> State#{block := #{line => Line, keys => #{}}};
        {close, #{block := #{} = Block, blocks := Blocks}} -> State#{block := none, blocks := close(Block, Blocks)};
        {{Key, Value}, #{block := none}} -> global(Line, Key, Value, State);
        {{Key, Value}, #{block := #{keys := Keys} = Block, blocks := Blocks}} ->
            {Field, Read} = block_value(Line, Key, Value),
            is_map_key(Field, Keys) andalso refuse(Line, Key),
            Field =:= ssid andalso is_map_key(Read, Blocks) andalso refuse(Line, Key),
            State#{block := Block#{keys := Keys#{Field => {Line, Read}}}};
        {_OpenOrClose, _} -> refuse(Line, syntax)
    end.

%% A line's form: blank or a comment, `network={`, `}`, or a key and its value. The
%% three secrets are refused here, in a block or not.
form(_Line, <<>>) -> blank;
form(_Line, <<"#", _/binary>>) -> blank;
form(_Line, <<"network={">>) -> open;
form(_Line, <<"}">>) -> close;
form(Line, Text) ->
    case binary:split(Text, <<"=">>) of
        [Secret, _] when Secret =:= <<"psk">>; Secret =:= <<"sae_password">>; Secret =:= <<"sae_password_id">> ->
            refuse(Line, secret_in_file);
        [Key, Value] when Key =/= <<>>, byte_size(Key) =< ?KEY_MAX ->
            is_key(Key) orelse refuse(Line, syntax),
            {binary:copy(Key), Value};
        _ ->
            refuse(Line, syntax)
    end.

is_key(Key) -> lists:all(fun(C) -> (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9) orelse C =:= $_ end,
                         binary_to_list(Key)).

%% A line without the blanks at its ends.
trim(<<C, Rest/binary>>) when C =:= $\s; C =:= $\t; C =:= $\r -> trim(Rest);
trim(Text) -> trim_end(Text, byte_size(Text)).

trim_end(Text, End) when End > 0 ->
    case binary:at(Text, End - 1) of
        C when C =:= $\s; C =:= $\t; C =:= $\r -> trim_end(Text, End - 1);
        _ -> binary:part(Text, 0, End)
    end;
trim_end(_Text, 0) -> <<>>.

global(Line, <<"country">>, Value, #{country := none} = State) -> State#{country := country_code(Line, Value)};
global(_Line, <<"ctrl_interface">>, _Value, State) -> State;
global(_Line, <<"ctrl_interface_group">>, _Value, State) -> State;
global(_Line, <<"update_config">>, _Value, State) -> State;
global(Line, Key, _Value, _State) -> refuse(Line, Key).

country_code(_Line, <<A, B>> = Code) when A >= $A, A =< $Z, B >= $A, B =< $Z -> binary:copy(Code);
country_code(Line, _Value) -> refuse(Line, <<"country">>).

%% A block key's field and the value it reads.
block_value(Line, <<"ssid">> = Key, Value) -> {ssid, ssid(Line, Key, Value)};
block_value(Line, <<"scan_ssid">> = Key, Value) -> {scan_ssid, choice(Line, Key, Value, #{<<"0">> => false, <<"1">> => true})};
block_value(Line, <<"key_mgmt">> = Key, Value) -> {key_mgmt, key_mgmt(Line, Key, binary:split(Value, <<" ">>, [global, trim_all]))};
block_value(Line, <<"ieee80211w">> = Key, Value) -> {ieee80211w, choice(Line, Key, Value, #{<<"0">> => 0, <<"1">> => 1, <<"2">> => 2})};
block_value(Line, <<"priority">> = Key, Value) -> {priority, priority(Line, Key, Value)};
block_value(Line, Key, _Value) -> refuse(Line, Key).

choice(Line, Key, Value, Choices) ->
    case Choices of
        #{Value := Chosen} -> Chosen;
        #{} -> refuse(Line, Key)
    end.

%% A quoted SSID of printable ASCII other than `"` and `\`, or hexadecimal; 1 to 32
%% bytes either way.
ssid(Line, Key, <<"\"", Rest/binary>>) when byte_size(Rest) >= 2 ->
    Ssid = binary:part(Rest, 0, byte_size(Rest) - 1),
    binary:last(Rest) =:= $" orelse refuse(Line, Key),
    lists:all(fun quotable/1, binary_to_list(Ssid)) orelse refuse(Line, Key),
    ssid_bytes(Line, Key, binary:copy(Ssid));
ssid(Line, Key, Hex) when byte_size(Hex) rem 2 =:= 0 ->
    lists:all(fun hex_digit/1, binary_to_list(Hex)) orelse refuse(Line, Key),
    ssid_bytes(Line, Key, binary:decode_hex(Hex));
ssid(Line, Key, _Value) ->
    refuse(Line, Key).

%% erx-seed: wpa-conf-ssid-32-bytes
ssid_bytes(_Line, _Key, Ssid) when byte_size(Ssid) >= 1, byte_size(Ssid) =< 32 -> Ssid;
ssid_bytes(Line, Key, _Ssid) -> refuse(Line, Key).

quotable(C) -> C >= 16#20 andalso C =< 16#7e andalso C =/= $" andalso C =/= $\\.

hex_digit(C) -> (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F).

%% `NONE` alone is open; otherwise every name is a protected AKM.
key_mgmt(_Line, _Key, [<<"NONE">>]) -> [none];
key_mgmt(Line, Key, [_ | _] = Names) ->
    Akms = #{<<"WPA-PSK">> => psk, <<"WPA-PSK-SHA256">> => psk_sha256, <<"SAE">> => sae},
    lists:usort([choice(Line, Key, Name, Akms) || Name <- Names]);
key_mgmt(Line, Key, []) ->
    refuse(Line, Key).

%% A decimal integer, its sign optional, within a signed 32-bit integer.
priority(Line, Key, Value) ->
    Digits = case Value of
                 <<"-", Rest/binary>> -> Rest;
                 _ -> Value
             end,
    Decimal = Digits =/= <<>> andalso byte_size(Digits) =< 10
                  andalso lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Digits)),
    Decimal orelse refuse(Line, Key),
    case binary_to_integer(Value) of
        Priority when Priority >= ?PRIORITY_MIN, Priority =< ?PRIORITY_MAX -> Priority;
        _ -> refuse(Line, Key)
    end.

%% A block at its `}`, with its SSID and every key it leaves out filled in: an open
%% block never protects management frames, and SAE never joins without them.
close(#{line := Open, keys := Keys}, Blocks) ->
    Ssid = case Keys of
               #{ssid := {_Line, Named}} -> Named;
               #{} -> refuse(Open, <<"ssid">>)
           end,
    Stated = #{Field => Value || Field := {_Line, Value} <- maps:remove(ssid, Keys)},
    Block = maps:merge(defaults(Stated), Stated),
    unprotected(Block) andalso refuse_at_last(Open, Keys),
    Blocks#{Ssid => Block}.

defaults(#{key_mgmt := [none]}) -> (erx_wifi_choose:default_block())#{ieee80211w := 0};
defaults(#{}) -> erx_wifi_choose:default_block().

unprotected(#{key_mgmt := [none], ieee80211w := W}) -> W =/= 0;
%% erx-seed: wpa-conf-sae-pmf
unprotected(#{key_mgmt := KeyMgmt, ieee80211w := 0}) -> lists:member(sae, KeyMgmt);
unprotected(#{}) -> false.

%% The refusal of a block whose `key_mgmt` and `ieee80211w` disagree, at the later of
%% the two it states, or at its `network={` line where it states neither.
-spec refuse_at_last(pos_integer(), #{atom() => {pos_integer(), term()}}) -> no_return().
refuse_at_last(Open, Keys) ->
    Stated = [{Line, atom_to_binary(Field)} || Field := {Line, _} <- maps:with([key_mgmt, ieee80211w], Keys)],
    {Line, Key} = lists:max([{Open, <<"network">>} | Stated]),
    refuse(Line, Key).

-spec refuse(pos_integer(), key()) -> no_return().
refuse(Line, Key) -> throw({config, Line, Key}).
