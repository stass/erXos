%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% wlankey's arguments (docs/design-wifi.md, "Giving a secret"): `set [-s [-i ID]] SSID`
%% and `forget SSID`, an SSID written as text or as `0x` and hexadecimal digits.
-module(erx_cmd_wlankey_tests).

-include_lib("eunit/include/eunit.hrl").

parse_test_() ->
    [?_assertEqual({ok, {set, #{ssid => <<"home">>, sae => false, identifier => none}}},
                   erx_cmd_wlankey:parse([<<"set">>, <<"home">>])),
     ?_assertEqual({ok, {set, #{ssid => <<"home">>, sae => true, identifier => none}}},
                   erx_cmd_wlankey:parse([<<"set">>, <<"-s">>, <<"home">>])),
     ?_assertEqual({ok, {set, #{ssid => <<"home">>, sae => true, identifier => <<"me">>}}},
                   erx_cmd_wlankey:parse([<<"set">>, <<"-s">>, <<"-i">>, <<"me">>, <<"home">>])),
     ?_assertEqual({ok, {set, #{ssid => <<"home">>, sae => true, identifier => <<"me">>}}},
                   erx_cmd_wlankey:parse([<<"set">>, <<"-si">>, <<"me">>, <<"home">>])),
     ?_assertEqual({ok, {forget, <<"home">>}}, erx_cmd_wlankey:parse([<<"forget">>, <<"home">>])),
     ?_assertEqual({ok, {forget, <<0, 1, 255>>}}, erx_cmd_wlankey:parse([<<"forget">>, <<"0x0001fF">>]))].

parse_refusals_test_() ->
    [?_assertEqual({error, usage}, erx_cmd_wlankey:parse(Args))
     || Args <- [[], [<<"set">>], [<<"forget">>], [<<"list">>, <<"home">>], [<<"set">>, <<"a">>, <<"b">>],
                 [<<"set">>, <<"-i">>, <<"me">>, <<"home">>], [<<"forget">>, <<"-s">>, <<"home">>],
                 [<<"set">>, <<"-x">>, <<"home">>]]] ++
    [?_assertEqual({error, {ssid, Ssid}}, erx_cmd_wlankey:parse([<<"set">>, Ssid]))
     || Ssid <- [<<>>, <<"0x">>, <<"0x123">>, <<"0xzz">>, binary:copy(<<"s">>, 33),
                 <<"0x", (binary:copy(<<"00">>, 33))/binary>>]].
