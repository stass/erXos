%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the route of a service's path (docs/design-service-namespace.md,
%% "Who reports a service's state"): the query worker finds the service's server in
%% the domain service's view, collects a system-served service's record in its own
%% runtime and asks a configured server's agent for the rest, and an agent answers
%% a service's path only when its own declaration serves it. abi/inspection.txt
%% declares no svc path yet, so test/host/erx_inspector_test.rb runs these against
%% erx_schema generated with ROUTE_PATHS added: radio at [svc, radio], whose
%% attributes runtime reports, channel of class any and peers of class owner, and
%% probe at [svc, probe], marked visible owner, whose attributes the service
%% reports, level of class any and secret of class owner (erx_probe_records).
-module(erx_inspect_route_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(WIFI, 10).
-define(RADIO, 11).

%% An agent of domain D that answers every question with the record of [svc, radio]
%% whose channel is Channel, in the envelope the system connection would put on its frame.
agent(D, Channel) ->
    spawn_link(fun() -> agent_loop(D, Channel) end).

agent_loop(D, Channel) ->
    receive
        {erx_inspect_ask, Alias, _Query} ->
            Alias ! {erx_origin, D, {Alias, {ok, radio(Channel)}}},
            agent_loop(D, Channel)
    end.

radio(Channel) ->
    #{schema => erx_schema:schema(), path => [svc, radio], kind => radio, id => radio,
      attrs => #{channel => {runtime, {ok, Channel}}, peers => {runtime, {ok, 2}}}, children => []}.

%% Configured domain D named Name, living with Agent, as the domain service's view gives it.
configured(D, Name, Agent) ->
    {D, Agent, #{name => Name, principal => 1, state => running, configured => true}}.

%% Worker options over the view of Domains, a machine whose service rows give the
%% servers Servers, and whose grantee of a principal's scope holds Held.
options(Domains, Servers, Held) ->
    #{view => fun(_Scope) ->
                      {ok, #{domains => Domains, configured => [<<"wifi">>, <<"radio">>], servers => Servers,
                             services => Held}}
              end}.

call(Query, Scope, Options) -> erx_inspect_worker:call(Query, Scope, Options).

channel(Answer) ->
    {ok, #{attrs := #{channel := {runtime, Channel}}}} = Answer,
    Channel.

%% radio's server is the configured row wifi: its living incarnation's agent answers,
%% and the configured domain named radio, though named like the service, is never asked.
a_configured_servers_service_is_asked_of_its_agent_test() ->
    Domains = [configured(?WIFI, <<"wifi">>, agent(?WIFI, 3)), configured(?RADIO, <<"radio">>, agent(?RADIO, 9))],
    Options = options(Domains, #{<<"radio">> => <<"wifi">>}, []),
    ?assertEqual({ok, 3}, channel(call({inspect, [svc, radio], #{}}, all, Options))).

%% With no living incarnation of its server each runtime attribute is unavailable,
%% and with the view unknown it is unknown, never absent.
a_configured_servers_service_without_its_domain_test() ->
    ?assertEqual({error, unavailable},
                 channel(call({inspect, [svc, radio], #{}}, all, options([], #{<<"radio">> => <<"wifi">>}, [])))),
    Unknown = #{view => fun(_Scope) -> unavailable end},
    ?assertEqual(unknown, channel(call({inspect, [svc, radio], #{}}, all, Unknown))),
    ?assertEqual({ok, [radio, probe]}, call({literals, [svc]}, all, Unknown)).

%% probe's server is the system domain: the worker collects it here, by
%% erx_probe_records, and asks no agent, though a configured domain named probe lives.
a_system_servers_service_is_collected_here_test() ->
    Namesake = configured(?RADIO, <<"probe">>, agent(?RADIO, 9)),
    {ok, #{attrs := Attrs}} = call({inspect, [svc, probe], #{}}, all, options([Namesake], #{<<"probe">> => system}, [])),
    ?assertEqual(#{level => {service, {ok, 1}}, secret => {service, {ok, 2}}}, Attrs).

%% A service no service row declares names nothing: its path answers as one outside
%% the scope does, and the listing of /svc leaves it out.
a_service_no_row_declares_names_nothing_test() ->
    Domains = [configured(?WIFI, <<"wifi">>, agent(?WIFI, 3))],
    None = options(Domains, #{}, []),
    [?assertEqual({error, scope}, call(Query, all, None))
     || Query <- [{inspect, [svc, radio], #{}}, {inspect, [svc, probe], #{}}, {literals, [svc, radio]}]],
    ?assertEqual({ok, []}, call({literals, [svc]}, all, None)),
    ?assertEqual({ok, [radio]}, call({literals, [svc]}, all, options(Domains, #{<<"radio">> => <<"wifi">>}, []))).

%% A service's owner attributes follow the grantee's grant of it: a principal's scope
%% whose grantee holds radio reads peers, one that holds nothing reads channel alone; a
%% path marked visible owner is reached only by a scope that holds its service.
a_services_owner_attributes_follow_its_grant_test() ->
    Domains = [configured(?WIFI, <<"wifi">>, agent(?WIFI, 3))],
    Servers = #{<<"radio">> => <<"wifi">>, <<"probe">> => system},
    Scope = {principal, 7, 20},
    Keys = fun(Held) ->
                   {ok, #{attrs := Attrs}} = call({inspect, [svc, radio], #{}}, Scope, options(Domains, Servers, Held)),
                   lists:sort(maps:keys(Attrs))
           end,
    ?assertEqual([channel, peers], Keys([radio])),
    ?assertEqual([channel], Keys([])),
    ?assertEqual({error, scope}, call({inspect, [svc, probe], #{}}, Scope, options(Domains, Servers, [radio]))),
    {ok, #{attrs := Probe}} = call({inspect, [svc, probe], #{}}, Scope, options(Domains, Servers, [probe])),
    ?assertEqual([level, secret], lists:sort(maps:keys(Probe))).

%% An agent answers a service's path only when its own declaration serves the
%% service as svc, whatever its domain's name; a session declares nothing.
an_agent_answers_only_the_services_it_declares_test() ->
    Reports = fun(Declared, Path) ->
                      persistent_term:put(erx_serves, Declared),
                      try erx_inspect_agent:reports(Path, {?WIFI, <<"radio">>})
                      after persistent_term:erase(erx_serves)
                      end
              end,
    ?assert(Reports([{<<"radio">>, ?ERX_SERVICE_SVC}], [svc, radio])),
    ?assertNot(Reports([{<<"radio">>, ?ERX_SERVICE_SVC}], [svc, probe])),
    ?assertNot(Reports([{<<"radio">>, ?ERX_SERVICE_FILES}], [svc, radio])),
    ?assertNot(Reports([], [svc, radio])),
    persistent_term:put(erx_serves, []),
    try
        ?assertEqual({error, scope}, erx_inspect_agent:answer({inspect, [svc, radio], #{}}, {?WIFI, <<"radio">>}))
    after
        persistent_term:erase(erx_serves)
    end.
