%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_bwfm_event against frames built byte by byte, big-endian, from bwfmreg.h:764-786
%% (docs/design-wifi.md, "The chip", its "Events"), not from the generated codec, so a
%% byte order or offset the layout got wrong fails here.

-module(erx_bwfm_event_tests).
-include_lib("eunit/include/eunit.hrl").

-define(E, erx_bwfm_event).
-define(ADDRESS, <<2, 0, 0, 0, 0, 1>>).
-define(KEYS, [address, data, kind, reason, status]).
-define(EVENT_REASONS, [short, ethertype, oui, subtype, length, unknown]).
-define(BCDC_REASONS, [short, flags, data_offset]).

%% An event frame: the BCDC data header (version 2, offset 0), the Ethernet header,
%% Broadcom's header and the event message, then Data, with the fields Over replaces.
frame(Over, Data) ->
    F = maps:merge(#{ethertype => 16#886c, oui => <<0, 16#10, 16#18>>, subtype => 1, type => 16,
                     status => 0, reason => 0, length => byte_size(Data), name => <<"wlan0", 0:88>>},
                   Over),
    #{ethertype := Ethertype, oui := Oui, subtype := Subtype, type := Type, status := Status,
      reason := Reason, length := Length, name := Name} = F,
    <<16#20, 0, 0, 0,
      16#ff, 16#ff, 16#ff, 16#ff, 16#ff, 16#ff, 0, 16#10, 16#18, 1, 2, 3, Ethertype:16,
      16#8000:16, (Length + 48):16, 0, Oui/binary, Subtype:16,
      2:16, 0:16, Type:32, Status:32, Reason:32, 0:32, Length:32, ?ADDRESS/binary, Name:16/binary, 0, 0,
      Data/binary>>.

link_event_decodes_to_its_record_test() ->
    ?assertEqual({ok, #{kind => link, status => 1, reason => 2, address => ?ADDRESS, data => <<"abc">>}},
                 ?E:decode(frame(#{status => 1, reason => 2}, <<"abc">>))).

every_station_event_has_its_kind_test() ->
    Kinds = [{3, auth}, {5, deauth}, {7, assoc}, {11, disassoc}, {16, link}, {25, eapol}, {54, interface},
             {69, escan_result}],
    [?assertMatch({ok, #{kind := Kind}}, ?E:decode(frame(#{type => Type}, <<>>))) || {Type, Kind} <- Kinds].

%% Byte order: 16 read little-endian would be 0x10000000, an unknown number.
fields_are_big_endian_test() ->
    ?assertMatch({ok, #{kind := link, status := 16#01020304}},
                 ?E:decode(frame(#{status => 16#01020304}, <<>>))).

unknown_event_number_is_counted_test() ->
    [?assertEqual({drop, {event, unknown}}, ?E:decode(frame(#{type => Type}, <<>>)))
     || Type <- [0, 1, 4, 138, 139, 187, 190, 16#10000000, 16#FFFFFFFF]].

data_length_past_the_frame_is_refused_test() ->
    ?assertEqual({drop, {event, length}}, ?E:decode(frame(#{length => 4}, <<"abc">>))),
    ?assertEqual({drop, {event, length}}, ?E:decode(frame(#{length => 16#FFFFFFFF}, <<"abc">>))).

data_stops_at_its_length_test() ->
    ?assertMatch({ok, #{data := <<"ab">>}}, ?E:decode(frame(#{length => 2}, <<"abc">>))),
    ?assertMatch({ok, #{data := <<>>}}, ?E:decode(frame(#{length => 0}, <<"abc">>))).

oui_is_checked_test() ->
    [?assertEqual({drop, {event, oui}}, ?E:decode(frame(#{oui => Oui}, <<>>)))
     || Oui <- [<<1, 16#10, 16#18>>, <<0, 16#11, 16#18>>, <<0, 16#10, 16#19>>, <<16#18, 16#10, 0>>]].

ethertype_and_subtype_are_checked_test() ->
    ?assertEqual({drop, {event, ethertype}}, ?E:decode(frame(#{ethertype => 16#888e}, <<>>))),
    ?assertEqual({drop, {event, ethertype}}, ?E:decode(frame(#{ethertype => 16#6c88}, <<>>))),
    ?assertEqual({drop, {event, subtype}}, ?E:decode(frame(#{subtype => 2}, <<>>))),
    ?assertEqual({drop, {event, subtype}}, ?E:decode(frame(#{subtype => 16#0100}, <<>>))).

short_frames_are_refused_by_their_layer_test() ->
    Frame = frame(#{}, <<>>),
    ?assertEqual({drop, {bcdc, short}}, ?E:decode(binary_part(Frame, 0, 3))),
    ?assertEqual({drop, {event, short}}, ?E:decode(binary_part(Frame, 0, 4))),
    ?assertEqual({drop, {event, short}}, ?E:decode(binary_part(Frame, 0, byte_size(Frame) - 1))),
    ?assertMatch({ok, _}, ?E:decode(Frame)).

%% The BCDC header's data offset is honoured before the event is read.
bcdc_data_offset_is_skipped_test() ->
    <<_:4/binary, Event/binary>> = frame(#{}, <<"x">>),
    ?assertMatch({ok, #{data := <<"x">>}}, ?E:decode(<<16#20, 0, 0, 1, 0:32, Event/binary>>)),
    ?assertEqual({drop, {bcdc, data_offset}}, ?E:decode(<<16#20, 0, 0, 255, Event/binary>>)).

%% Whatever the firmware writes as the interface name, control and escape bytes
%% included, the record holds no text of it.
record_carries_no_firmware_text_test() ->
    rand:seed(exsss, {5, 6, 7}),
    lists:foreach(fun(_) ->
                          Name = << <<(pick([0, 27, $[, $], 16#9b, 16#c2, $\n, rand:uniform(256) - 1]))>>
                                    || _ <- lists:seq(1, 16) >>,
                          {ok, Event} = ?E:decode(frame(#{name => Name}, <<>>)),
                          ?assertEqual(?KEYS, lists:sort(maps:keys(Event))),
                          ?assertEqual({ok, Event}, ?E:decode(frame(#{}, <<>>)))
                  end, lists:seq(1, 200)).

%% Random mutations of good frames: every answer is a record of the closed shape or a
%% drop of the closed set, never a crash.
mutated_frames_never_crash_test() ->
    rand:seed(exsss, {8, 9, 10}),
    lists:foreach(fun(_) ->
                          Bytes = mutate(frame(#{type => pick([3, 16, 69, 200])}, rand:bytes(rand:uniform(40) - 1))),
                          case ?E:decode(Bytes) of
                              {ok, Event} ->
                                  ?assertEqual(?KEYS, lists:sort(maps:keys(Event))),
                                  ?assert(byte_size(maps:get(data, Event)) < byte_size(Bytes));
                              {drop, {event, Reason}} -> ?assert(lists:member(Reason, ?EVENT_REASONS));
                              {drop, {bcdc, Reason}} -> ?assert(lists:member(Reason, ?BCDC_REASONS))
                          end
                  end, lists:seq(1, 3000)).

mutate(Bytes) ->
    case rand:uniform(3) of
        1 -> binary_part(Bytes, 0, rand:uniform(byte_size(Bytes)) - 1);
        2 -> flip(Bytes, rand:uniform(byte_size(Bytes)) - 1);
        3 -> flip(Bytes, 4 + 44 + rand:uniform(4) - 1)
    end.

flip(Bytes, At) ->
    <<Before:At/binary, B, After/binary>> = Bytes,
    <<Before/binary, (B bxor (1 bsl (rand:uniform(8) - 1))), After/binary>>.

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).
