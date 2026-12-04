%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_talk).
-moduledoc """
The firmware's conversation as a pure core (docs/design-wifi.md, "The chip",
its "Bring-up", "The CLM blob", "The address" and "Settings"): from a running
firmware's first request to the chip's description. It makes one request at a
time and the next only once the last is answered, so it never has more than
one request waiting in the bus's queue:

* `ver`;
* `cur_etheraddr`, set to the random address when the answer, or its refusal,
  could not be this board's own;
* the CLM blob in `clmload` chunks of at most 1,400 bytes, the first flagged as
  the beginning and the last as the end, and after a refused chunk one read of
  `clmload_status`, then the end;
* `clmver`, `cap` and `mfp`;
* the scan's forms: `scan_ver`, whose refusal reads as version 0, and the io
  type `BWFM_C_GET_VERSION` answers, named `io_type`; the chip process
  decodes version 0's escan and the 802.11ac io type, 2, the forms the
  pinned firmware answers (F19), and any other answer ends the conversation
  as `{unsupported, Name, Value}`;
* the 14 settings but `up`, the three scan dwell times among them, the event
  mask extended when `cap` names `sae_ext`;
* then the description.

Every request must be answered with status 0, but for `mfp`, `scan_ver`, `cur_etheraddr`'s
read, whose refusal is replaced like any answer that could not be this board's
address, and the settings whose refusal both OpenBSD and brcmfmac pass over: `txbf`, `ap` 0 and the
offloads `arp_ol`, `arpoe` and `ndoe`, whose refusal is logged and the next
setting made. `mfp` answered at all is the chip's PMF.

start/3 starts it over the chip the bring-up reported, the CLM's bytes and six
random bytes; heard/2 takes the reply to its request. Each answers the lines
for the log, in order (a text of the firmware's after its label, the address
with its source, a setting refused and passed over), then what follows: the
next request, the description, or the end.
""".

-include("generated/erx_abi.hrl").

-export([start/3, heard/2]).

-export_type([talk/0, note/0, next/0, description/0, reason/0]).

%% An answer to cur_etheraddr that could be this board's own (docs/design-wifi.md, "The
%% address"): unicast, not zero, not Broadcom's default (brcmfmac common.c:258) and not the
%% NVRAM text's, which every Pi shares.
-define(BROADCOM_DEFAULT, <<16#00, 16#90, 16#4C, 16#C5, 16#12, 16#38>>).

%% The settings whose refusal both drivers pass over: `txbf` (OpenBSD bwfm.c:553; brcmfmac
%% common.c:467-468), `ap` 0 (bwfm.c:556; cfg80211.c:5566-5568) and the offloads (bwfm.c:
%% 559-561; core.c:113-134). Every other setting's refusal ends the bring-up, as one driver
%% or both end theirs (bwfm.c:469-551; common.c:420-460; cfg80211.c:1479-1484, 7982-7984),
%% and `roam_off`'s, which only brcmfmac makes and ends on (cfg80211.c:7095-7099).
-define(PASSED_OVER, [txbf, ap, arp_ol, arpoe, ndoe]).

-doc """
The chip's description, `{chip, _}`'s fields: its id and revision, the firmware's
and the CLM's version texts and `cap`'s words, each the firmware's bytes before
their first NUL and within the buffer it was asked into, whether `mfp` answered,
and wlan0's address with its source.
""".
-type description() :: #{id := ?ERX_BWFM_CHIP_43455, rev := 0..?ERX_BWFM_CHIP_REV_MASK, firmware := binary(),
                         clm := binary(), cap := [binary()], mfp := boolean(),
                         address := {chip | random, <<_:48>>}}.
-doc """
A line for the log: a text of the firmware's after its label, logged as one
record; the address with its source; a setting refused and passed over, with
the firmware's status.
""".
-type note() :: {text, binary(), binary()} | {address, chip | random, <<_:48>>} | {passed_over, atom(), integer()}.
-doc "What follows a reply: the next request, the description, or the end.".
-type next() :: {ask, erx_bwfm_bus:kind(), atom(), binary()} | {chip, description()} | {fail, reason()}.
-doc """
Why the conversation ends: a request refused with the firmware's status, or
answered with a text without its NUL or a word too short; a CLM chunk refused,
with its number, its status and what `clmload_status` read; a scan form of
another value than the one the chip process decodes.
""".
-type reason() :: {control, atom(), integer() | short | erx_bwfm_bcdc:reason()}
                | {clmload, pos_integer(), integer(), integer() | {unread, erx_bwfm_bus:answer()}}
                | {unsupported, scan_ver | io_type, non_neg_integer()}.

-type setting() :: {erx_bwfm_bus:kind(), atom(), binary()}.
%% The conversation: the chip, the random address, the CLM still to send and the chunks
%% sent, what the description holds so far, the request in flight and where it stands.
-record(talk, {
    chip :: erx_bwfm_boot:chip(),
    random :: <<_:48>>,
    clm :: binary(),
    chunk = 0 :: non_neg_integer(),
    firmware = <<>> :: binary(),
    address :: {chip | random, <<_:48>>} | undefined,
    clm_version = <<>> :: binary(),
    cap = [] :: [binary()],
    mfp = false :: boolean(),
    asked :: atom(),
    doing :: ver | address | set_address | {clm, pos_integer()} | {clm_refused, pos_integer(), integer()}
           | clmver | cap | mfp | scan_ver | io_type | {settings, [setting()]} | done
}).
-opaque talk() :: #talk{}.

-doc "The first request, over the chip the bring-up reported, the CLM blob and six random bytes.".
-spec start(erx_bwfm_boot:chip(), binary(), <<_:48>>) -> {[note()], next(), talk()}.
start(Chip, Clm, <<First, Rest:5/binary>>) when is_binary(Clm) ->
    %% Unicast and locally administered: the first byte's two low bits 10.
    Random = <<((First band 16#FC) bor 16#02), Rest/binary>>,
    ask(get, ver, text_buffer(), [], #talk{chip = Chip, clm = Clm, random = Random, doing = ver}).

-doc "What follows the reply Answer to the request in flight.".
-spec heard(erx_bwfm_bus:answer(), talk()) -> {[note()], next(), talk()}.
heard(Answer, #talk{doing = Doing} = Talk) ->
    try
        heard(Doing, Answer, Talk)
    catch
        throw:Why -> {[], {fail, Why}, Talk#talk{doing = done}}
    end.

heard(ver, {ok, Value}, Talk) ->
    Text = text(ver, Value, ?ERX_BWFM_TEXT_BYTES),
    ask(get, cur_etheraddr, <<0:48>>, [{text, <<"firmware ver ">>, Text}],
        Talk#talk{firmware = Text, doing = address});
heard(address, Answer, #talk{chip = #{mac := Nvram}, random = Random} = Talk) ->
    case own(Answer, Nvram) of
        {ok, Mac} -> clm([{address, chip, Mac}], Talk#talk{address = {chip, Mac}});
        other -> ask(set, cur_etheraddr, Random, [], Talk#talk{doing = set_address})
    end;
heard(set_address, {ok, _}, #talk{random = Random} = Talk) ->
    clm([{address, random, Random}], Talk#talk{address = {random, Random}});
heard({clm, _Chunk}, {ok, _}, Talk) ->
    clm([], Talk);
heard({clm, Chunk}, {error, Status}, Talk) ->
    ask(get, clmload_status, <<0:32>>, [], Talk#talk{doing = {clm_refused, Chunk, Status}});
heard({clm_refused, Chunk, Status}, Answer, _Talk) ->
    throw({clmload, Chunk, Status, clm_status(Answer)});
heard(clmver, {ok, Value}, Talk) ->
    Text = text(clmver, Value, ?ERX_BWFM_TEXT_BYTES),
    ask(get, cap, <<0:(?ERX_BWFM_CAP_BYTES * 8)>>, [{text, <<"firmware clmver ">>, Text}],
        Talk#talk{clm_version = Text, doing = cap});
heard(cap, {ok, Value}, Talk) ->
    Text = text(cap, Value, ?ERX_BWFM_CAP_BYTES),
    ask(get, mfp, <<0:32>>, [{text, <<"firmware cap ">>, Text}],
        Talk#talk{cap = binary:split(Text, <<" ">>, [global, trim_all]), doing = mfp});
heard(mfp, Answer, Talk) ->
    ask(get, scan_ver, <<0:32>>, [], Talk#talk{mfp = element(1, Answer) =:= ok, doing = scan_ver});
heard(scan_ver, {error, _Unsupported}, Talk) ->
    io_type(Talk);
heard(scan_ver, Answer, Talk) ->
    case word(scan_ver, Answer) of
        ?ERX_BWFM_SCAN_PARAMS_VERSION -> io_type(Talk);
        Other -> throw({unsupported, scan_ver, Other})
    end;
heard(io_type, {ok, _} = Answer, #talk{cap = Cap} = Talk) ->
    case word(io_type, Answer) of
        ?ERX_BWFM_IO_TYPE_D11AC -> setting([], settings(lists:member(<<"sae_ext">>, Cap)), Talk);
        Other -> throw({unsupported, io_type, Other})
    end;
heard({settings, Left}, {ok, _}, Talk) ->
    setting([], Left, Talk);
heard({settings, Left}, {error, Status}, #talk{asked = Name} = Talk) ->
    lists:member(Name, ?PASSED_OVER) orelse throw({control, Name, Status}),
    setting([{passed_over, Name, Status}], Left, Talk);
heard(_Doing, {error, Status}, #talk{asked = Name}) ->
    throw({control, Name, Status}).

%% The next CLM chunk, after Notes, or `clmver` once the blob is loaded.
clm(Notes, #talk{clm = <<>>} = Talk) ->
    ask(get, clmver, text_buffer(), Notes, Talk#talk{doing = clmver});
clm(Notes, #talk{clm = Clm, chunk = Sent} = Talk) ->
    Size = min(byte_size(Clm), ?ERX_BWFM_DLOAD_MAX),
    <<Chunk:Size/binary, Rest/binary>> = Clm,
    Flags = ?ERX_BWFM_DLOAD_HANDLER_1
        bor case Sent of 0 -> ?ERX_BWFM_DLOAD_BEGIN; _ -> 0 end
        bor case Rest of <<>> -> ?ERX_BWFM_DLOAD_END; _ -> 0 end,
    Header = erx_abi_layout:encode(bwfm_dload, #{flags => Flags, type => ?ERX_BWFM_DLOAD_TYPE_CLM,
                                                 length => Size, crc => 0}),
    ask(set, clmload, <<Header/binary, Chunk/binary>>, Notes,
        Talk#talk{clm = Rest, chunk = Sent + 1, doing = {clm, Sent + 1}}).

%% The io type, read by the command whose name in OpenBSD is BWFM_C_GET_VERSION.
io_type(Talk) ->
    ask({get, ?ERX_BWFM_COMMAND_GET_VERSION}, io_type, <<0:32>>, [], Talk#talk{doing = io_type}).

%% A word answer's value, unsigned; an answer too short for one ends the conversation.
word(_Name, {ok, <<Word:32/little, _/binary>>}) -> Word;
word(Name, {ok, _Short}) -> throw({control, Name, short}).

%% The next setting, after Notes, or the description once every setting is answered.
setting(Notes, [], Talk) ->
    {Notes, {chip, description(Talk)}, Talk#talk{doing = done}};
setting(Notes, [{Kind, Name, Buffer} | Left], Talk) ->
    ask(Kind, Name, Buffer, Notes, Talk#talk{doing = {settings, Left}}).

%% The settings of OpenBSD's bwfm_init but `up`, `toe` and `sup_wpa` 0 (bwfm.c:435-578), the
%% scan's dwell times among them (bwfm.c:523-537), and `roam_off`, in the order of
%% docs/design-wifi.md's "Settings". The Pi 4's firmware refuses `toe` and `sup_wpa`.
settings(Extended) ->
    Off = <<0:32/little>>,
    On = <<1:32/little>>,
    Events = case Extended of
                 true -> {set, event_msgs_ext, erx_bwfm_event:mask(extended)};
                 false -> {set, event_msgs, erx_bwfm_event:mask(plain)}
             end,
    [Events,
     {{set, ?ERX_BWFM_COMMAND_SET_PM}, pm, <<?ERX_BWFM_PM_FAST_PS:32/little>>},
     {set, join_pref, <<?ERX_BWFM_JOIN_PREF_RSSI_DELTA, 2, ?ERX_BWFM_JOIN_PREF_RSSI_BOOST, ?ERX_BWFM_JOIN_PREF_BAND_5G,
                        ?ERX_BWFM_JOIN_PREF_RSSI, 2, 0, 0>>},
     {set, mpc, On}, {set, txbf, On},
     {{set, ?ERX_BWFM_COMMAND_SET_INFRA}, infra, On}, {{set, ?ERX_BWFM_COMMAND_SET_AP}, ap, Off},
     {{set, ?ERX_BWFM_COMMAND_SET_SCAN_CHANNEL_TIME}, scan_channel_time, <<?ERX_BWFM_SCAN_CHANNEL_MS:32/little>>},
     {{set, ?ERX_BWFM_COMMAND_SET_SCAN_UNASSOC_TIME}, scan_unassoc_time, <<?ERX_BWFM_SCAN_UNASSOC_MS:32/little>>},
     {{set, ?ERX_BWFM_COMMAND_SET_SCAN_PASSIVE_TIME}, scan_passive_time, <<?ERX_BWFM_SCAN_PASSIVE_MS:32/little>>},
     {set, arp_ol, Off}, {set, arpoe, Off}, {set, ndoe, Off}, {set, roam_off, On}].

ask(Kind, Name, Buffer, Notes, Talk) ->
    {Notes, {ask, Kind, Name, Buffer}, Talk#talk{asked = Name}}.

description(#talk{chip = #{id := Id, rev := Rev}, firmware = Firmware, clm_version = Clm, cap = Cap, mfp = Mfp,
                  address = Address}) ->
    #{id => Id, rev => Rev, firmware => Firmware, clm => Clm, cap => Cap, mfp => Mfp, address => Address}.

text_buffer() ->
    <<0:(?ERX_BWFM_TEXT_BYTES * 8)>>.

%% A text answer's bytes before its first NUL, and at most the Bytes the value was asked
%% into: the reply's buffer is the request's, the variable's name and its NUL included, so
%% a text runs past Bytes only into the room the name took, which no sink is sized for; one
%% without a NUL ends the conversation.
text(Name, Value, Bytes) ->
    case erx_bwfm_bcdc:text(Value) of
        {ok, Text} -> binary:part(Text, 0, min(byte_size(Text), Bytes));
        {error, unterminated} -> throw({control, Name, unterminated})
    end.

own({ok, <<Mac:6/binary, _/binary>>}, Nvram) ->
    case binary:first(Mac) band 1 =:= 0 andalso not lists:member(Mac, [<<0:48>>, ?BROADCOM_DEFAULT, Nvram]) of
        true -> {ok, Mac};
        false -> other
    end;
own(_ShortOrRefused, _Nvram) ->
    other.

clm_status({ok, <<Status:32/little-signed, _/binary>>}) -> Status;
clm_status(Answer) -> {unread, Answer}.
