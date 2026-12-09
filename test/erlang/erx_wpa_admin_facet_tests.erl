%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The `wpa_admin` facet (docs/design-wifi.md, "Credentials", "Where the holder runs"):
%% what `wlankey set` derives in the session reaches the development holder only as the
%% administrator's operation, and a network given an SAE password alone then answers the
%% station's sae_commit. The holder runs over a keys file in a scratch directory and the
%% tree's crypto; every password here is made up.
-module(erx_wpa_admin_facet_tests).

-include_lib("eunit/include/eunit.hrl").

-define(SSID, <<"SD-test">>).
-define(SPA, <<2, 0, 0, 0, 0, 1>>).
-define(AA, <<2, 0, 0, 0, 0, 2>>).

facet_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [fun an_sae_password_set_through_the_facet_answers_a_commit/1,
      fun a_station_operation_is_refused/1,
      fun no_holder_is_unavailable/1,
      fun the_facet_is_sensitive/1]}.

setup() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
                        "erx_wpa_admin_facet_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Dir),
    #{dir => Dir, path => filename:join(Dir, "keys")}.

cleanup(#{dir := Dir}) ->
    case whereis(erx_wifi_keys_dev) of
        undefined -> ok;
        Pid -> gen_server:stop(Pid)
    end,
    ok = file:del_dir_r(Dir).

start(Path) ->
    {ok, Pid} = erx_wifi_keys_dev:start_link(Path),
    unlink(Pid),
    Pid.

%% What the facet does with Request: the holder's answer to a forward, or the refusal.
through_the_facet(Request) ->
    {ok, State} = erx_wpa_admin_facet:init(#{grantee => 7}),
    case erx_wpa_admin_facet:admit(Request, self(), State) of
        {forward, Holder, Forwarded, _State} -> gen_server:call(Holder, Forwarded);
        {refuse, Reason, _State} -> {error, Reason}
    end.

an_sae_password_set_through_the_facet_answers_a_commit(#{path := Path}) ->
    _ = start(Path),
    {ok, Set} = erx_wpa_secret:set(?SSID, <<>>, {<<"made-up sae word">>, none}),
    Commit = {sae_commit, #{ssid => ?SSID, spa => ?SPA, aa => ?AA}},
    [?_assertEqual(ok, through_the_facet(Set)),
     ?_assertEqual({ok, [#{ssid => ?SSID, psk => false, sae => true, identifier => none, mark => none}]},
                   erx_wifi_keys_dev:request(names)),
     ?_assertMatch({ok, <<_:256>>, <<_:512>>}, erx_wifi_keys_dev:request(Commit)),
     ?_assertEqual(ok, through_the_facet({forget, ?SSID})),
     ?_assertEqual({error, no_secret}, erx_wifi_keys_dev:request(Commit))].

a_station_operation_is_refused(#{path := Path}) ->
    _ = start(Path),
    [?_assertEqual({error, badarg}, through_the_facet(names)),
     ?_assertEqual({error, badarg}, through_the_facet({mark, ?SSID})),
     ?_assertEqual({error, badarg}, through_the_facet(garbage))].

no_holder_is_unavailable(_) ->
    ?_assertEqual({error, unavailable}, through_the_facet({forget, ?SSID})).

%% The facet's process holds a set's PMK and hashed values in transit, so it is
%% sensitive from its init on, as the holder is: process_info/2 reads no dictionary.
the_facet_is_sensitive(_) ->
    Test = self(),
    Pid = spawn(fun() ->
                        {ok, _} = erx_wpa_admin_facet:init(#{grantee => 7}),
                        put(secret, true),
                        Test ! {self(), ready},
                        receive stop -> ok end
                end),
    receive {Pid, ready} -> ok end,
    Info = process_info(Pid, dictionary),
    Pid ! stop,
    ?_assertEqual({dictionary, []}, Info).
