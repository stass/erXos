%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_wifi_elements, the walker of information elements
%% (docs/design-wifi.md, "Verification"): element lists built byte by byte, well
%% formed, cut short, over-long, empty and duplicated, and RSN elements whose suite
%% counts run past their body.
-module(erx_wifi_elements_tests).

-include_lib("eunit/include/eunit.hrl").

-define(OUI, 16#00, 16#0f, 16#ac).
-define(CCMP, <<?OUI, 4>>).
-define(TKIP, <<?OUI, 2>>).
-define(PSK, <<?OUI, 2>>).
-define(SAE, <<?OUI, 8>>).

%% An element's bytes.
ie(Id, Body) -> <<Id, (byte_size(Body)), Body/binary>>.

%% An RSN element's body: version 1, the group cipher, the pairwise and AKM suites with
%% their counts, then whatever the case puts after them.
rsn_body(Group, Pairwise, Akms, Tail) ->
    iolist_to_binary([<<1:16/little>>, Group, <<(length(Pairwise)):16/little>>, Pairwise,
                      <<(length(Akms)):16/little>>, Akms, Tail]).

rsn(Body) -> ie(48, Body).

walk_lists_every_element_in_order_test() ->
    Bytes = <<(ie(0, <<"home">>))/binary, (ie(3, <<6>>))/binary, (ie(221, <<>>))/binary,
              (ie(7, binary:copy(<<"x">>, 255)))/binary>>,
    ?assertEqual({ok, [{0, <<"home">>}, {3, <<6>>}, {221, <<>>}, {7, binary:copy(<<"x">>, 255)}]},
                 erx_wifi_elements:walk(Bytes)),
    ?assertEqual({ok, []}, erx_wifi_elements:walk(<<>>)).

walk_refuses_bytes_cut_inside_a_header_test() ->
    ?assertEqual({error, truncated}, erx_wifi_elements:walk(<<0>>)),
    ?assertEqual({error, truncated}, erx_wifi_elements:walk(<<(ie(0, <<"a">>))/binary, 48>>)).

walk_refuses_a_length_past_the_bytes_test() ->
    ?assertEqual({error, overrun}, erx_wifi_elements:walk(<<0, 3, "ab">>)),
    ?assertEqual({error, overrun}, erx_wifi_elements:walk(<<(ie(0, <<"a">>))/binary, 221, 255, 0:80>>)),
    ?assertEqual({error, overrun}, erx_wifi_elements:read(<<(rsn(rsn_body(?CCMP, [?CCMP], [?PSK], <<>>)))/binary,
                                                            0, 1>>)).

read_parses_the_rsn_element_and_rsnxe_test() ->
    Bytes = <<(ie(0, <<"home">>))/binary,
              (rsn(rsn_body(?CCMP, [?CCMP, ?TKIP], [?PSK, ?SAE], <<16#80, 0>>)))/binary,
              (ie(244, <<16#20>>))/binary>>,
    ?assertEqual({ok, #{rsn => #{group => ccmp, pairwise => [ccmp, tkip], akms => [psk, sae],
                                 mfpc => true, mfpr => false},
                        h2e => true}},
                 erx_wifi_elements:read(Bytes)).

read_without_rsn_or_rsnxe_test() ->
    ?assertEqual({ok, #{rsn => none, h2e => false}}, erx_wifi_elements:read(<<>>)),
    ?assertEqual({ok, #{rsn => none, h2e => false}},
                 erx_wifi_elements:read(<<(ie(0, binary:copy(<<"s">>, 40)))/binary, (ie(244, <<16#0f>>))/binary>>)).

read_rsn_capabilities_test_() ->
    Read = fun(Tail) -> {ok, #{rsn := Rsn}} = erx_wifi_elements:read(rsn(rsn_body(?CCMP, [?CCMP], [?SAE], Tail))),
                        maps:with([mfpc, mfpr], Rsn) end,
    [?_assertEqual(#{mfpc => false, mfpr => false}, Read(<<>>)),
     ?_assertEqual(#{mfpc => true, mfpr => true}, Read(<<16#c0, 0>>)),
     ?_assertEqual(#{mfpc => false, mfpr => true}, Read(<<16#40, 0, 1, 0, 0:128>>))].

read_keeps_suites_it_does_not_know_test() ->
    Vendor = <<16#00, 16#50, 16#f2, 2>>,
    {ok, #{rsn := Rsn}} = erx_wifi_elements:read(rsn(rsn_body(<<?OUI, 1>>, [Vendor], [<<?OUI, 1>>, ?PSK], <<>>))),
    ?assertMatch(#{group := {other, 16#000fac01}, pairwise := [{other, 16#0050f202}],
                   akms := [{other, 16#000fac01}, psk]}, Rsn).

read_keeps_empty_suite_lists_for_the_choice_to_refuse_test() ->
    ?assertMatch({ok, #{rsn := #{pairwise := [], akms := []}}},
                 erx_wifi_elements:read(rsn(rsn_body(?CCMP, [], [], <<>>)))).

read_refuses_a_second_rsn_element_or_rsnxe_test_() ->
    Rsn = rsn(rsn_body(?CCMP, [?CCMP], [?PSK], <<>>)),
    Rsnxe = ie(244, <<16#20>>),
    [?_assertEqual({error, {duplicate, rsn}}, erx_wifi_elements:read(<<Rsn/binary, Rsnxe/binary, Rsn/binary>>)),
     ?_assertEqual({error, {duplicate, rsnxe}}, erx_wifi_elements:read(<<Rsnxe/binary, Rsn/binary, Rsnxe/binary>>))].

read_refuses_empty_rsn_and_rsnxe_test_() ->
    [?_assertEqual({error, {rsn, truncated}}, erx_wifi_elements:read(ie(48, <<>>))),
     ?_assertEqual({error, {rsnxe, truncated}}, erx_wifi_elements:read(ie(244, <<>>)))].

read_refuses_a_malformed_rsn_element_test_() ->
    Full = rsn_body(?CCMP, [?CCMP], [?PSK], <<>>),
    Read = fun(Body) -> erx_wifi_elements:read(rsn(Body)) end,
    [?_assertEqual({error, {rsn, version}}, Read(<<2:16/little, (binary:part(Full, 2, byte_size(Full) - 2))/binary>>)),
     ?_assertEqual({error, {rsn, version}}, Read(<<0:16>>)),
     ?_assertEqual({error, {rsn, truncated}}, Read(<<1>>)),
     %% Cut inside the group cipher, the pairwise count, and the AKM count.
     ?_assertEqual({error, {rsn, truncated}}, Read(binary:part(Full, 0, 4))),
     ?_assertEqual({error, {rsn, truncated}}, Read(binary:part(Full, 0, 7))),
     ?_assertEqual({error, {rsn, truncated}}, Read(binary:part(Full, 0, 12))),
     ?_assertEqual({error, {rsn, truncated}}, Read(binary:part(Full, 0, 13))),
     %% One byte of capabilities.
     ?_assertEqual({error, {rsn, truncated}}, Read(<<Full/binary, 0>>))].

read_refuses_suite_counts_past_the_rsn_element_test_() ->
    Read = fun(Body) -> erx_wifi_elements:read(rsn(Body)) end,
    [%% Two pairwise suites counted, one present.
     ?_assertEqual({error, {rsn, overrun}}, Read(<<1:16/little, ?CCMP/binary, 2:16/little, ?CCMP/binary>>)),
     %% The largest pairwise count.
     ?_assertEqual({error, {rsn, overrun}},
                   Read(<<1:16/little, ?CCMP/binary, 16#ffff:16/little, ?CCMP/binary, 1:16/little, ?PSK/binary>>)),
     %% Three AKM suites counted, two present, and the capabilities' bytes that
     %% would make up the third if a count were not bounded by the element.
     ?_assertEqual({error, {rsn, overrun}},
                   Read(<<1:16/little, ?CCMP/binary, 1:16/little, ?CCMP/binary, 3:16/little, ?PSK/binary,
                          ?SAE/binary, 16#c0, 0>>)),
     %% An AKM count past an element that has other elements after it.
     ?_assertEqual({error, {rsn, overrun}},
                   erx_wifi_elements:read(<<(rsn(<<1:16/little, ?CCMP/binary, 1:16/little, ?CCMP/binary, 2:16/little,
                                                   ?PSK/binary>>))/binary,
                                            (ie(221, <<?OUI, 8, 0, 0, 0>>))/binary>>))].

read_refuses_a_malformed_walk_before_parsing_test() ->
    ?assertEqual({error, truncated}, erx_wifi_elements:read(<<(ie(244, <<16#20>>))/binary, 48>>)).

%% The station's own RSN element: CCMP-128 as group and pairwise, the one AKM, and
%% capabilities of MFPC alone when PMF is offered and MFPC with MFPR when required.
station_rsn_is_the_standards_layout_test_() ->
    [?_assertEqual(rsn(rsn_body(?CCMP, [?CCMP], [?PSK], <<0, 0>>)), erx_wifi_elements:station_rsn(psk, none)),
     ?_assertEqual(rsn(rsn_body(?CCMP, [?CCMP], [<<?OUI, 6>>], <<16#80, 0>>)),
                   erx_wifi_elements:station_rsn(psk_sha256, capable)),
     ?_assertEqual(rsn(rsn_body(?CCMP, [?CCMP], [?SAE], <<16#c0, 0>>)), erx_wifi_elements:station_rsn(sae, required))].

%% What station_rsn/2 builds, read/1 reads back as the AKM and PMF it was built from.
station_rsn_reads_back_as_built_test_() ->
    [?_assertEqual({ok, #{rsn => #{akms => [Akm], pairwise => [ccmp], group => ccmp,
                                   mfpc => Pmf =/= none, mfpr => Pmf =:= required},
                          h2e => false}},
                   erx_wifi_elements:read(erx_wifi_elements:station_rsn(Akm, Pmf)))
     || Akm <- [psk, psk_sha256, sae], Pmf <- [none, capable, required]].
