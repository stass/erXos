%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the SDPCM core (erx_bwfm_sdpcm; docs/design-wifi.md, "The chip", "The
%% bus" and "The channel is the frame's kind"; "Verification"). Frames are built here byte
%% by byte, by the field offsets of if_bwfm_sdio.h:151-178, not through the codec the core
%% reads them with.

-module(erx_bwfm_sdpcm_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(S, erx_bwfm_sdpcm).
-define(CONTROL, 0).
-define(EVENT, 1).
-define(DATA, 2).
-define(GLOM, 3).

%% A frame as the chip writes it: the length and its complement, then the software
%% header; Fields overrides the length, the check, the channel byte, the data offset,
%% the next length and the chip's largest sequence number.
frame(Channel, Payload) ->
    frame(Channel, Payload, #{}).

frame(Channel, Payload, Fields) ->
    Length = maps:get(length, Fields, 12 + byte_size(Payload)),
    Check = maps:get(check, Fields, bnot Length band 16#FFFF),
    <<Length:16/little, Check:16/little, (maps:get(sequence, Fields, 7)), (maps:get(channel, Fields, Channel)),
      (maps:get(next, Fields, 0)), (maps:get(offset, Fields, 12)), 0, (maps:get(max, Fields, 0)), 0:16,
      Payload/binary>>.

%% An Ethernet frame of the event ethertype 0x886c behind a 4-byte BCDC header.
event_shaped() ->
    <<16#20, 0, 0, 0, 1:48, 2:48, 16#886c:16, "event-shaped">>.

drops(Bytes) ->
    {Answer, _} = ?S:frame(Bytes, ?S:new()),
    Answer.

header_first_reads_a_1500_byte_frame_test() ->
    Payload = binary:copy(<<"x">>, 1500),
    <<Headers:12/binary, _/binary>> = Frame = frame(?DATA, Payload),
    ?assertEqual({ok, 1500}, ?S:header(Headers)),
    ?assertMatch({{ok, {data, Payload}, 0}, _}, ?S:frame(Frame, ?S:new())).

header_first_rounds_the_rest_to_4_bytes_test() ->
    ?assertEqual({ok, 4}, ?S:header(binary_part(frame(?CONTROL, <<"abc">>), 0, 12))),
    ?assertEqual({ok, 0}, ?S:header(binary_part(frame(?CONTROL, <<>>), 0, 12))).

empty_header_means_no_frame_test() ->
    ?assertEqual(none, ?S:header(<<0:96>>)),
    ?assertMatch({none, _}, ?S:frame(<<0:96>>, ?S:new())).

length_is_checked_against_its_complement_test() ->
    Bad = frame(?CONTROL, <<"abcd">>, #{check => 16#FFFF}),
    ?assertEqual({drop, {sdpcm, checksum}}, ?S:header(binary_part(Bad, 0, 12))),
    ?assertEqual({drop, {sdpcm, checksum}}, drops(Bad)).

length_below_the_headers_is_short_test() ->
    ?assertEqual({drop, {sdpcm, short}}, ?S:header(binary_part(frame(?CONTROL, <<>>, #{length => 11}), 0, 12))),
    ?assertEqual({drop, {sdpcm, short}}, drops(<<1, 2, 3>>)).

over_declared_read_ahead_is_refused_test() ->
    %% A read-ahead of 32 bytes whose header declares 40.
    Read = frame(?CONTROL, binary:copy(<<1>>, 20), #{length => 40}),
    ?assertEqual(32, byte_size(Read)),
    ?assertEqual({drop, {sdpcm, over_read}}, drops(Read)),
    ?assertMatch({ok, {control, _}, 0}, drops(<<Read/binary, 0:64>>)).

next_length_is_the_read_ahead_in_16_byte_units_test() ->
    ?assertMatch({ok, {control, <<"ab">>}, 80}, drops(frame(?CONTROL, <<"ab">>, #{next => 5}))),
    ?assertMatch({ok, empty, 4080}, drops(frame(?DATA, <<>>, #{next => 255}))).

data_offset_must_lie_inside_the_frame_test() ->
    ?assertEqual({drop, {sdpcm, data_offset}}, drops(frame(?DATA, <<"abcd">>, #{offset => 11}))),
    ?assertEqual({drop, {sdpcm, data_offset}}, drops(frame(?DATA, <<"abcd">>, #{offset => 17}))),
    ?assertMatch({ok, {data, <<>>}, 0}, drops(frame(?DATA, <<"abcd">>, #{offset => 16}))),
    ?assertMatch({ok, {data, <<"cd">>}, 0}, drops(frame(?DATA, <<"abcd">>, #{offset => 14}))).

data_and_event_frames_are_bounded_control_is_not_test() ->
    Long = binary:copy(<<7>>, 2048 - 12 + 1),
    ?assertEqual({drop, {sdpcm, too_long}}, drops(frame(?DATA, Long))),
    ?assertEqual({drop, {sdpcm, too_long}}, drops(frame(?EVENT, Long))),
    ?assertMatch({ok, {data, _}, 0}, drops(frame(?DATA, binary_part(Long, 0, 2048 - 12)))),
    ?assertMatch({ok, {control, Long}, 0}, drops(frame(?CONTROL, Long))).

channel_is_the_frames_kind_test() ->
    ?assertMatch({ok, {event, <<"e">>}, 0}, drops(frame(?EVENT, <<"e">>))),
    ?assertMatch({ok, {control, <<"c">>}, 0}, drops(frame(?CONTROL, <<"c">>))),
    ?assertEqual({drop, {sdpcm, channel}}, drops(frame(4, <<"x">>))),
    ?assertEqual({drop, {sdpcm, channel}}, drops(frame(15, <<"x">>))),
    %% A glom superframe's header arriving where a frame is read.
    ?assertEqual({drop, {sdpcm, channel}}, drops(frame(?GLOM, <<"xx">>))),
    %% The descriptor flag on a channel other than glom.
    ?assertEqual({drop, {sdpcm, channel}}, drops(frame(?DATA, <<"x">>, #{channel => ?DATA bor 16#80}))).

event_shaped_frame_on_the_data_channel_is_data_test() ->
    Shaped = event_shaped(),
    ?assertMatch({ok, {data, Shaped}, 0}, drops(frame(?DATA, Shaped))).

channel_byte_bits_no_range_names_are_refused_test() ->
    [?assertEqual({drop, {sdpcm, flags}}, drops(frame(?DATA, <<"x">>, #{channel => ?DATA bor Bit})))
     || Bit <- [16#10, 16#20, 16#40]].

glom_descriptor_and_superframe_test() ->
    Data = frame(?DATA, event_shaped()),
    Event = frame(?EVENT, <<"ev">>),
    Lengths = [12 + byte_size(Data), byte_size(Event)],
    Descriptor = frame(?GLOM, << <<L:16/little>> || L <- Lengths >>, #{channel => ?GLOM bor 16#80}),
    ?assertMatch({glom, Lengths}, drops(Descriptor)),
    Super = <<(frame(?GLOM, <<>>, #{length => lists:sum(Lengths), next => 3, max => 40}))/binary,
              Data/binary, Event/binary>>,
    {{ok, Results, 48}, Window} = ?S:glom(Lengths, Super, ?S:new()),
    Shaped = event_shaped(),
    ?assertEqual([{ok, {data, Shaped}}, {ok, {event, <<"ev">>}}], Results),
    ?assertEqual(32, ?S:credit(Window)).

glom_subframes_of_control_or_glom_are_dropped_test() ->
    Control = frame(?CONTROL, <<"cc">>),
    Glom = frame(?GLOM, <<"gg">>),
    Good = frame(?DATA, <<"dd">>),
    Lengths = [12 + byte_size(Control), byte_size(Glom), byte_size(Good)],
    Super = <<(frame(?GLOM, <<>>, #{length => lists:sum(Lengths)}))/binary, Control/binary, Glom/binary,
              Good/binary>>,
    ?assertMatch({{ok, [{drop, {sdpcm, channel}}, {drop, {sdpcm, channel}}, {ok, {data, <<"dd">>}}], 0}, _},
                 ?S:glom(Lengths, Super, ?S:new())).

glom_superframe_header_is_checked_test() ->
    Sub = frame(?DATA, <<"dd">>),
    Lengths = [12 + byte_size(Sub)],
    Wrong = <<(frame(?DATA, <<>>, #{length => 12}))/binary, Sub/binary>>,
    ?assertMatch({{drop, {sdpcm, channel}}, _}, ?S:glom(Lengths, Wrong, ?S:new())),
    Short = <<(frame(?GLOM, <<>>))/binary, Sub/binary>>,
    ?assertMatch({{drop, {sdpcm, over_read}}, _}, ?S:glom(Lengths ++ [100], Short, ?S:new())),
    Bad = <<(frame(?GLOM, <<>>, #{check => 0}))/binary, Sub/binary>>,
    ?assertMatch({{drop, {sdpcm, checksum}}, _}, ?S:glom(Lengths, Bad, ?S:new())).

glom_descriptor_is_checked_test() ->
    Desc = fun(Bytes) -> drops(frame(?GLOM, Bytes, #{channel => ?GLOM bor 16#80})) end,
    ?assertEqual({drop, {sdpcm, descriptor}}, Desc(<<>>)),
    ?assertEqual({drop, {sdpcm, descriptor}}, Desc(<<24, 0, 1>>)),
    ?assertEqual({drop, {sdpcm, descriptor}}, Desc(<<23:16/little>>)),
    ?assertEqual({drop, {sdpcm, descriptor}}, Desc(<<24:16/little, 11:16/little>>)),
    ?assertEqual({drop, {sdpcm, descriptor}}, Desc(<<65535:16/little, 12:16/little>>)),
    ?assertMatch({glom, [65524, 12]}, Desc(<<65524:16/little, 12:16/little>>)).

%% A glom names at most a pass's frames, bwfm_list_frames, since the bus counts each
%% subframe as one: one more is refused whole.
glom_names_at_most_a_passs_frames_test() ->
    Desc = fun(N) -> drops(frame(?GLOM, << <<24:16/little>> || _ <- lists:seq(1, N) >>,
                                 #{channel => ?GLOM bor 16#80})) end,
    ?assertMatch({glom, [_ | _]}, Desc(?ERX_BWFM_LIST_FRAMES)),
    ?assertEqual({drop, {sdpcm, descriptor}}, Desc(?ERX_BWFM_LIST_FRAMES + 1)).

window_opens_from_the_chips_largest_sequence_test() ->
    New = ?S:new(),
    ?assertEqual(1, ?S:credit(New)),
    {_, Ten} = ?S:frame(frame(?CONTROL, <<>>, #{max => 10}), New),
    ?assertEqual(11, ?S:credit(Ten)),
    {_, Wide} = ?S:frame(frame(?CONTROL, <<>>, #{max => 100}), New),
    ?assertEqual(32, ?S:credit(Wide)).

window_whose_top_bit_is_set_is_closed_test() ->
    %% The chip's largest is 254, one behind the next sequence 255: the distance, 255, has
    %% its top bit set, so the window is closed, not 255 frames wide.
    {_, Behind} = ?S:frame(frame(?CONTROL, <<>>, #{max => 254}), ?S:new()),
    ?assertEqual(0, ?S:credit(Behind)),
    ?assertEqual(no_credit, ?S:encode(control, <<"x">>, Behind)),
    {_, Shut} = ?S:frame(frame(?CONTROL, <<>>, #{max => 255}), ?S:new()),
    ?assertEqual(0, ?S:credit(Shut)).

dropped_frame_leaves_the_window_test() ->
    {{drop, {sdpcm, checksum}}, Window} = ?S:frame(frame(?CONTROL, <<>>, #{max => 50, check => 1}), ?S:new()),
    ?assertEqual(1, ?S:credit(Window)).

sequence_wraps_and_the_window_follows_it_test() ->
    %% 300 frames sent, the chip keeping its largest 5 ahead: sequence numbers 255, 0, 1,
    %% ..., and the credit across the wrap is the distance modulo 256.
    {Sequences, _} =
        lists:mapfoldl(fun(_, Window) ->
                               {ok, Frame, Sent} = ?S:encode(data, <<"p">>, Window),
                               <<_:4/binary, Sequence, _/binary>> = Frame,
                               {_, Opened} = ?S:frame(frame(?CONTROL, <<>>, #{max => (Sequence + 5) band 255}), Sent),
                               ?assertEqual(4, ?S:credit(Opened)),
                               {Sequence, Opened}
                       end, ?S:new(), lists:seq(1, 300)),
    ?assertEqual([255 | lists:seq(0, 254)] ++ lists:seq(255, 255) ++ lists:seq(0, 42), Sequences).

encode_builds_the_headers_and_pads_test() ->
    {ok, Frame, _} = ?S:encode(control, <<"abcd">>, ?S:new()),
    ?assertEqual(<<16:16/little, (bnot 16 band 16#FFFF):16/little, 255, 0, 0, 12, 0, 0, 0:16, "abcd">>, Frame),
    Size = fun(N) -> {ok, F, _} = ?S:encode(data, binary:copy(<<1>>, N), ?S:new()), byte_size(F) end,
    ?assertEqual(16, Size(1)),
    ?assertEqual(512, Size(500)),
    ?assertEqual(1024, Size(501)),
    ?assertEqual(1024, Size(1012)),
    ?assertEqual(1536, Size(1013)).

encode_refuses_what_no_frame_holds_test() ->
    ?assertEqual(too_long, ?S:encode(data, binary:copy(<<1>>, 2048 - 12 + 1), ?S:new())),
    ?assertMatch({ok, _, _}, ?S:encode(data, binary:copy(<<1>>, 2048 - 12), ?S:new())),
    ?assertEqual(too_long, ?S:encode(control, binary:copy(<<1>>, 16#FFFF - 12 + 1), ?S:new())),
    ?assertMatch({ok, _, _}, ?S:encode(control, binary:copy(<<1>>, 16#FFFF - 12), ?S:new())).

encoded_frames_read_back_test() ->
    rand:seed(exsss, {26, 12, 3}),
    lists:foreach(fun(_) ->
                          Channel = lists:nth(rand:uniform(2), [control, data]),
                          Payload = rand:bytes(rand:uniform(2036) - 1),
                          {ok, Frame, _} = ?S:encode(Channel, Payload, ?S:new()),
                          <<Headers:12/binary, _/binary>> = Frame,
                          {ok, More} = ?S:header(Headers),
                          ?assertEqual(byte_size(Frame), 12 + More + pad_beyond_4(byte_size(Payload) + 12)),
                          ?assertMatch({{ok, {Channel, Payload}, 0}, _}, ?S:frame(Frame, ?S:new()))
                  end, lists:seq(1, 300)).

%% What block padding adds beyond the 4-byte rounding the header-first read makes.
pad_beyond_4(Length) when Length > 512, Length rem 512 =/= 0 ->
    (Length + 511) div 512 * 512 - (Length + 3) div 4 * 4;
pad_beyond_4(_Length) ->
    0.

mutated_frames_never_crash_test() ->
    rand:seed(exsss, {26, 12, 4}),
    Reasons = [{sdpcm, R} || R <- [checksum, short, over_read, flags, data_offset, too_long, channel, descriptor]],
    lists:foreach(fun(_) ->
                          Base = frame(lists:nth(rand:uniform(4), [0, 1, 2, 3]), rand:bytes(rand:uniform(64))),
                          At = rand:uniform(byte_size(Base)) - 1,
                          <<Before:At/binary, _, After/binary>> = Base,
                          Mutated = <<Before/binary, (rand:uniform(256) - 1), After/binary>>,
                          case ?S:frame(Mutated, ?S:new()) of
                              {{drop, Reason}, _} -> ?assert(lists:member(Reason, Reasons));
                              {{ok, _, _}, _} -> ok;
                              {none, _} -> ok
                          end
                  end, lists:seq(1, 2000)).
