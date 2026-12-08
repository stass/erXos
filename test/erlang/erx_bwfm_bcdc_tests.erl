%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the BCDC core (erx_bwfm_bcdc; docs/design-wifi.md, "The chip", its
%% "Control" and "Data"). Headers are built here byte by byte, by the field offsets of
%% bwfmreg.h:314-342, not through the codec the core reads them with.

-module(erx_bwfm_bcdc_tests).
-include_lib("eunit/include/eunit.hrl").

-define(B, erx_bwfm_bcdc).
-define(GET_VAR, 262).
-define(SET_VAR, 263).

%% A control reply: Flags is the whole flags word.
reply_bytes(Flags, Status, Body) ->
    <<?GET_VAR:32/little, (byte_size(Body)):32/little, Flags:32/little, Status:32/little, Body/binary>>.

id_flags(Id) ->
    Id bsl 16.

request_header_test() ->
    {ok, Get, _} = ?B:request(get, ?GET_VAR, <<"ver", 0, 0:(60 * 8)>>, tag, ?B:new()),
    ?assertEqual(<<?GET_VAR:32/little, 64:32/little, 0:32/little, 0:32/little>>, binary_part(Get, 0, 16)),
    ?assertEqual(80, byte_size(Get)),
    {ok, _, Next} = ?B:request(get, ?GET_VAR, <<>>, tag, ?B:new()),
    {{reply, _}, Idle} = ?B:reply(reply_bytes(id_flags(0), 0, <<>>), Next),
    {ok, Set, _} = ?B:request(set, ?SET_VAR, <<"mpc", 0, 1:32/little>>, tag, Idle),
    ?assertEqual(<<?SET_VAR:32/little, 8:32/little, (id_flags(1) bor 2):32/little, 0:32/little>>,
                 binary_part(Set, 0, 16)).

one_request_in_flight_test() ->
    {ok, _, Pending} = ?B:request(get, ?GET_VAR, <<"ver", 0>>, tag, ?B:new()),
    ?assertEqual(tag, ?B:pending(Pending)),
    ?assertError(function_clause, ?B:request(get, ?GET_VAR, <<"cap", 0>>, tag, Pending)).

reply_is_matched_by_its_id_test() ->
    {ok, _, Pending} = ?B:request(get, ?GET_VAR, <<"ver", 0, 0:32>>, tag, ?B:new()),
    {{drop, bcdc_id}, Still} = ?B:reply(reply_bytes(id_flags(1), 0, <<"late">>), Pending),
    ?assertEqual(tag, ?B:pending(Still)),
    {{reply, {ok, <<"v7", 0>>}}, Idle} = ?B:reply(reply_bytes(id_flags(0), 0, <<"v7", 0>>), Still),
    ?assertMatch({ok, _, _}, ?B:request(get, ?GET_VAR, <<>>, tag, Idle)).

reply_longer_than_the_request_allows_is_refused_test() ->
    {ok, _, Pending} = ?B:request(get, ?GET_VAR, <<"ver", 0>>, tag, ?B:new()),
    ?assertMatch({{drop, bcdc_length}, _}, ?B:reply(reply_bytes(0, 0, <<"ver", 0, 1>>), Pending)),
    ?assertMatch({{reply, {ok, <<"ver", 0>>}}, _}, ?B:reply(reply_bytes(0, 0, <<"ver", 0>>), Pending)).

reply_without_a_request_is_unsolicited_test() ->
    ?assertMatch({{drop, bcdc_unsolicited}, _}, ?B:reply(reply_bytes(0, 0, <<>>), ?B:new())).

short_reply_test() ->
    {ok, _, Pending} = ?B:request(get, ?GET_VAR, <<>>, tag, ?B:new()),
    ?assertMatch({{drop, bcdc_short}, _}, ?B:reply(<<1, 2, 3>>, Pending)).

error_status_is_a_signed_word_test() ->
    {ok, _, Pending} = ?B:request(set, ?SET_VAR, <<"x", 0>>, tag, ?B:new()),
    ?assertMatch({{reply, {error, -23}}, _}, ?B:reply(reply_bytes(1, 16#FFFFFFE9, <<>>), Pending)).

flag_bits_no_range_names_are_refused_test() ->
    {ok, _, Pending} = ?B:request(get, ?GET_VAR, <<>>, tag, ?B:new()),
    [?assertMatch({{drop, bcdc_flags}, _}, ?B:reply(reply_bytes(1 bsl Bit, 0, <<>>), Pending)) || Bit <- lists:seq(2, 11)].

request_id_wraps_at_16_bits_test() ->
    Last = lists:foldl(fun(Id, Control) ->
                               {ok, Request, Pending} = ?B:request(get, ?GET_VAR, <<>>, tag, Control),
                               <<_:8/binary, Flags:32/little, _/binary>> = Request,
                               ?assertEqual(Id band 16#FFFF, Flags bsr 16),
                               {{reply, _}, Idle} = ?B:reply(reply_bytes(id_flags(Id band 16#FFFF), 0, <<>>), Pending),
                               Idle
                       end, ?B:new(), lists:seq(0, 16#10001)),
    {ok, <<_:8/binary, Flags:32/little, _/binary>>, _} = ?B:request(get, ?GET_VAR, <<>>, tag, Last),
    ?assertEqual(2, Flags bsr 16).

data_header_and_offset_test() ->
    ?assertEqual({ok, <<"frame">>}, ?B:data(<<16#20, 0, 0, 0, "frame">>)),
    ?assertEqual({ok, <<"frame">>}, ?B:data(<<16#24, 5, 0, 1, 0:32, "frame">>)),
    ?assertEqual({ok, <<>>}, ?B:data(<<16#20, 0, 0, 1, "abcd">>)),
    ?assertEqual({drop, bcdc_data_offset}, ?B:data(<<16#20, 0, 0, 2, "abcdefg">>)),
    ?assertEqual({drop, bcdc_short}, ?B:data(<<16#20, 0, 0>>)),
    %% Another interface's frame, from fuzz_bwfm_bcdc's seed 1: only wlan0, interface 0, is made.
    ?assertEqual({drop, bcdc_interface}, ?B:data(<<36, 0, 8, 0, 187, 227, 138, 80>>)),
    ?assertEqual({drop, bcdc_interface}, ?B:data(<<16#20, 0, 1, 0, "frame">>)),
    [?assertEqual({drop, bcdc_flags}, ?B:data(Header)) || Header <- [<<1, 0, 0, 0>>, <<2, 0, 0, 0>>, <<0, 8, 0, 0>>,
                                                                 <<0, 0, 16#10, 0>>]].

data_header_written_test() ->
    ?assertEqual(<<16#20, 5, 0, 0>>, ?B:data_header(5)).

text_test() ->
    ?assertEqual({ok, <<"wl0: version 7.45.265">>}, ?B:text(<<"wl0: version 7.45.265", 0, "junk", 0>>)),
    ?assertEqual({error, unterminated}, ?B:text(<<"no end">>)).

mutated_replies_never_crash_test() ->
    rand:seed(exsss, {26, 12, 5}),
    Reasons = [bcdc_short, bcdc_flags, bcdc_unsolicited, bcdc_id, bcdc_length],
    lists:foreach(fun(_) ->
                          {ok, _, Pending} = ?B:request(get, ?GET_VAR, rand:bytes(rand:uniform(8)), tag, ?B:new()),
                          Bytes = rand:bytes(rand:uniform(32) - 1),
                          case ?B:reply(Bytes, Pending) of
                              {{drop, Reason}, _} -> ?assert(lists:member(Reason, Reasons));
                              {{reply, _}, _} -> ok
                          end,
                          case ?B:data(Bytes) of
                              {drop, Reason2} -> ?assert(lists:member(Reason2, [bcdc_short, bcdc_flags, bcdc_data_offset, bcdc_interface]));
                              {ok, _} -> ok
                          end
                  end, lists:seq(1, 2000)).
