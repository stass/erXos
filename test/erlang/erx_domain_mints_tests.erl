%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_domain_mints, the domain service's pure core for facets
%% a configured domain serves (docs/design-system.md, "Facets a configured
%% domain serves"): named scenarios, then an exhaustive exploration of every
%% order of its events.
%%
%% Rows: S (0) serves data, G (1) is granted it, T (2) serves only other.
%% Domain D's node is dD@h, and a pid of D is a remote pid of that node with
%% creation D: mint(D) is D's mint, facet(D) a facet D minted, and owner/1
%% reads the creation back, as erx:owner/1 does on the system domain.
%% forged(D) has D's creation but domain 99's node, so a send to it would
%% reach 99. Domain 99 is a third domain the manifest never names.
%%
%% The explorer drives the core from a model of its environment written
%% independently of it: up to two incarnations of S and of G, each started,
%% reporting its agent, then ready, and ending in any order; T, id 50, running from the start
%% and claiming data; a ready report that may arrive after its domain's end;
%% introductions that succeed or fail; a server that answers each mint
%% request or stays silent; a grantee that acknowledges each install or stays
%% silent; every armed deadline firing; replies delivered in any order, one
%% of them twice; and one hostile act: S naming domain 99's mint or a forged
%% one, S answering with a facet of 99 or a forged one, a refused mint or
%% introduction, or any domain the model started, or 99, answering any tag
%% as a mint or as a grantee. It runs with the grant to G alone, with the
%% grant to the system domain alone, with grants to G and to the system
%% domain side by side, over fewer incarnations, and with the grant to
%% template 0's sessions: one session
%% beside two incarnations of S, and two sessions beside one, each started, reporting its agent, then ready, and ending in any order beside
%% S's incarnations. An agent report and a session's ready report reach the core when made,
%% before its end, as erx_domain_srv passes it on; a session answers
%% hostile acts like any other domain, so one session may acknowledge
%% another's install. Every step the model allows is taken from every reachable
%% state, breadth first, and these hold everywhere:
%%
%% * one_timer: the armed deadlines are exactly the pending operations' tags,
%%   so every operation ends and none has two;
%% * current_pair: every grant that is not idle carries its server's current
%%   ready incarnation and its grantee's current one, reachable or ready (a
%%   grantee from its agent report), and an installed facet is the server's;
%% * authentic_mint: every mint request goes to the mint of the server's
%%   current incarnation, never to another domain's;
%% * authentic_install: every install goes to a current grantee, a row
%%   grantee only after its introduction, and names a facet of the server's
%%   current incarnation with the interface of data's service row;
%% * acknowledged: a grant becomes installed only on its grantee's
%%   acknowledgement of the install sent for that operation;
%% * session_entries: the core holds a session's grant exactly while the
%%   session is reachable or ready, so an ended session leaves nothing behind;
%% * session_mark: every mint, the first and each one after the server's
%%   restart, carries session => true exactly when its grantee is a session
%%   whose report marked the grant, and its row's limits else;
%% * honest_progress: once nothing is in flight in a run with no hostile act,
%%   no refused step and no fired deadline, every grant that has a pair is
%%   installed;
%% * grant_answer: where the system domain is a grantee, a wait for its grant
%%   (settled/3) for any domain id the model has issued, and the next, is
%%   answered with a facet only for S's ready incarnation and with that
%%   incarnation's own facet, failed or unprovided only for S's ready
%%   incarnation, and ended for any other; one for an id older than S's ready
%%   incarnation is answered ended; and with no deadline armed, one for S's
%%   ready incarnation is answered, so no wait for an incarnation the core has
%%   heard ready outlasts its operation;
%% * system_delivery and system_entries: in the run where G and each session also
%%   hold start, a service the system domain serves, its grant is never an operation,
%%   only idle or installed from its grantee's own system_installed report for its
%%   current incarnation, with the facet that report named; G holds its record from
%%   the start and a session exactly while reachable or ready.

-module(erx_domain_mints_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([owner/1]).

-define(S, 0).
-define(G, 1).
-define(T, 2).
-define(THIRD, 99).
-define(LIMITS, #{max_request => 4096}).
%% The rows of a session of template 0 of config/1: data, from S.
-define(ROWS, [{data, ?S, ?LIMITS}]).
%% A marked grant's limits as its mint carries them: the session mark added.
-define(MARKED_LIMITS, #{max_request => 4096, session => true}).
%% The interface of each service row, as the manifest states it: S's data and T's other
%% of the files interface, and start, which the system domain serves, of svc.
-define(INTERFACES, #{{?S, data} => ?ERX_SERVICE_FILES, {?T, other} => ?ERX_SERVICE_FILES,
                      {system, start} => ?ERX_SERVICE_SVC}).

owner(Pid) ->
    <<131, 88, 119, Length, _Node:Length/binary, _Id:32, _Serial:32, Creation:32>> = term_to_binary(Pid),
    Creation.

node_of(Domain) -> list_to_atom("d" ++ integer_to_list(Domain) ++ "@h").

pid(Node, Creation, Number) ->
    Name = atom_to_binary(Node),
    binary_to_term(<<131, 88, 119, (byte_size(Name)), Name/binary, Number:32, 0:32, Creation:32>>).

mint(Domain) -> pid(node_of(Domain), Domain, 1).
facet(Domain) -> pid(node_of(Domain), Domain, 2).
forged(Domain) -> pid(node_of(?THIRD), Domain, 2).

%% Data is a files service, served as a tree: its mint's honest reply names the grant's
%% tree, and the grantee holds the facet on that tree with the rights of the grant's
%% row, rw where the row states none.
-define(TREE, <<"data">>).
%% The app whose tree the app tree cases and the exploration grant.
-define(DASH, <<"dash">>).
%% Where a tree service's grant is: its owner and its grant's number (erx_fs_grants:started/1).
address(Domain) -> {facet(Domain), 1}.
reply(Domain) -> {ok, address(Domain), ?TREE}.
held(Domain) -> {address(Domain), ?TREE, rw}.

ready(Row, Id, Provides) -> {ready, Row, Id, node_of(Id), Provides}.

config(Grantees) ->
    config(Grantees, #{}).

%% With system_served, G's row is also granted start, which the system domain serves.
config(Grantees, Options) ->
    System = [{?G, start, system, ?LIMITS} || maps:get(system_served, Options, false), lists:member(?G, Grantees)],
    #{services => [{?S, data}, {?T, other}], grants => [{Grantee, data, ?S, ?LIMITS} || Grantee <- Grantees] ++ System,
      interfaces => ?INTERFACES, owner => fun ?MODULE:owner/1, deadline => 10000}.

new() -> erx_domain_mints:new(config([?G])).

%% Steps Events in order; the actions of each, and the last state. An event that is a
%% list of events, a session's two reports, is one step whose actions are theirs in order.
run(Events, State) ->
    lists:mapfoldl(fun(Many, S) when is_list(Many) ->
                           {Actions, Next} = run(Many, S),
                           {lists:append(Actions), Next};
                      (Event, S) ->
                           {Next, Actions} = erx_domain_mints:step(Event, S),
                           {Actions, Next}
                   end, State, Events).

grant(State) -> maps:get({?G, data}, erx_domain_mints:grants(State)).

%% S1 = 5 and G1 = 6 ready, the introduction done: the grant is minting tag 1.
minting() ->
    {_, State} = run([ready(?S, 5, #{data => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok}], new()),
    {minting, {5, 6}, 1} = grant(State),
    State.

%% Named scenarios.

%% The last actions of a grant of data whose service row has interface Interface and
%% whose facet row has limits Limits, once data's server replies Reply to its mint.
installed_by(Interface, Limits, Reply) ->
    Config = (config([?G]))#{grants := [{?G, data, ?S, Limits}],
                             interfaces := maps:put({?S, data}, Interface, ?INTERFACES)},
    {Actions, _} = run([ready(?S, 5, #{data => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok},
                        {minted, 5, 1, Reply}], erx_domain_mints:new(Config)),
    lists:last(Actions).

%% A facet of a service served as a tree goes to its grantee on the tree its server's
%% reply names, with its facet row's rights, rw where the row states none, and a facet of
%% any other service as its pid alone: the rights come from the manifest's row, which the
%% service holds, never from the server's reply (docs/design-files.md, "The tree beneath
%% an entry" and "Rights beneath an entry").
a_tree_install_carries_its_replys_tree_and_its_rows_rights_test() ->
    Files = fun(Limits) -> installed_by(?ERX_SERVICE_FILES, Limits, reply(5)) end,
    ?assertEqual([{install, 1, 6, data, ?ERX_SERVICE_FILES, {address(5), ?TREE, rx}}], Files(#{rights => rx})),
    ?assertEqual([{install, 1, 6, data, ?ERX_SERVICE_FILES, {address(5), ?TREE, ro}}],
                 Files(#{rights => ro, max_request => 4096})),
    ?assertEqual([{install, 1, 6, data, ?ERX_SERVICE_FILES, held(5)}], Files(#{})),
    ?assertEqual([{install, 1, 6, data, ?ERX_SERVICE_LOG, facet(5)}],
                 installed_by(?ERX_SERVICE_LOG, #{rights => ro}, {ok, facet(5)})).

%% The mint's reply is untrusted (docs/design-system.md, "the mint's reply"). A tree
%% service's reply names its tree as a plain name (erx_9p_grammar:is_name/1), so a tree
%% that climbs out of the grant's or reaches beneath another, or that is no binary, fails
%% the operation, as does a bare pid, with a tree or without, which names no grant of the
%% owner's; a message service's reply
%% that names a tree fails it too. Nothing is installed.
a_reply_names_a_plain_tree_exactly_for_a_tree_service_test() ->
    Failed = [{disarm, 1}, {failed, {?G, data}, {5, 6}, bad_reply}],
    [?assertEqual(Failed, installed_by(?ERX_SERVICE_FILES, ?LIMITS, {ok, address(5), Tree}))
     || Tree <- [<<"../x">>, <<"..">>, <<"a/b">>, <<>>, data]],
    ?assertEqual(Failed, installed_by(?ERX_SERVICE_FILES, ?LIMITS, {ok, facet(5)})),
    ?assertEqual(Failed, installed_by(?ERX_SERVICE_FILES, ?LIMITS, {ok, facet(5), ?TREE})),
    [?assertEqual(Failed, installed_by(?ERX_SERVICE_FILES, ?LIMITS, {ok, {facet(5), No}, ?TREE})) || No <- [0, -1, x]],
    ?assertEqual(Failed, installed_by(?ERX_SERVICE_LOG, ?LIMITS, reply(5))).

%% A grant of an input service is read-only by construction (abi/services/input.txt): its
%% server is asked to mint it with rights ro and its grantee holds it with ro, whatever its
%% limits hold, a rights limit the manifest's parameter check would refuse among them.
an_input_grant_is_minted_and_held_read_only_test() ->
    Mint = fun(Limits) ->
                   Config = (config([?G]))#{grants := [{?G, data, ?S, Limits}], inputs => [data]},
                   {Actions, _} = run([ready(?S, 5, #{data => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok},
                                       {minted, 5, 1, reply(5)}], erx_domain_mints:new(Config)),
                   lists:nthtail(2, Actions)
           end,
    [?assertEqual([[{mint, 1, mint(5), data, 6, maps:put(rights, ro, ?LIMITS)}], [{install, 1, 6, data, ?ERX_SERVICE_FILES, {address(5), ?TREE, ro}}]],
                  Mint(Limits)) || Limits <- [?LIMITS, maps:put(rights, rw, ?LIMITS)]].

in_order_test() ->
    {Actions, State} = run([ready(?S, 5, #{data => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok},
                            {minted, 5, 1, reply(5)}, {installed, 6, 1}], new()),
    ?assertEqual([[],
                  [{arm, 1, 10000}, {introduce, 1, 5, 6}],
                  [{mint, 1, mint(5), data, 6, ?LIMITS}],
                  [{install, 1, 6, data, ?ERX_SERVICE_FILES, held(5)}],
                  [{disarm, 1}]], Actions),
    ?assertEqual({installed, {5, 6}, held(5)}, grant(State)).

%% The pixel area is a fact of the pair (pair_area/3): a windows grant's server reads
%% an area of the grant's pixels in whole pages, or windows_pixels_default where its
%% limits state none, for a pair of that server's row and the grantee's row, or a session
%% whose facet rows hold the grant, in either order and whatever incarnation is ready; any
%% other pair, a grant of another service's or a request's domain, has none.
windows(Grants) ->
    erx_domain_mints:new(#{services => [{?S, display}, {?S, data}], grants => Grants,
                           interfaces => #{{?S, display} => ?ERX_SERVICE_WINDOWS, {?S, data} => ?ERX_SERVICE_FILES},
                           owner => fun ?MODULE:owner/1, windows => [display]}).

windows_pair_has_the_grants_pixels_test() ->
    Mints = windows([{?G, display, ?S, #{pixels => 8 * 4096}}]),
    ?assertEqual({8 * 4096, 5}, erx_domain_mints:pair_area({5, {configured, ?S}}, {6, {configured, ?G}}, Mints)),
    ?assertEqual({8 * 4096, 5}, erx_domain_mints:pair_area({6, {configured, ?G}}, {5, {configured, ?S}}, Mints)).

windows_pair_rounds_its_pixels_to_pages_test() ->
    Mints = windows([{?G, display, ?S, #{pixels => 4096 + 1}}]),
    ?assertEqual({2 * 4096, 5}, erx_domain_mints:pair_area({5, {configured, ?S}}, {6, {configured, ?G}}, Mints)).

windows_pair_without_pixels_has_the_default_test() ->
    Mints = windows([{?G, display, ?S, #{}}]),
    ?assertEqual({8 bsl 20, 5}, erx_domain_mints:pair_area({5, {configured, ?S}}, {6, {configured, ?G}}, Mints)).

other_pairs_have_no_area_test() ->
    Mints = windows([{?G, data, ?S, #{pixels => 4096}}, {{template, 0}, display, ?S, #{}}]),
    ?assertEqual(none, erx_domain_mints:pair_area({5, {configured, ?S}}, {6, {configured, ?G}}, Mints)),
    %% A session that holds no display row has no area, though its template is granted one.
    ?assertEqual(none, erx_domain_mints:pair_area({5, {configured, ?S}}, {9, {rows, []}}, Mints)),
    ?assertEqual(none, erx_domain_mints:pair_area({5, {configured, ?S}}, {9, {rows, [{data, ?S, #{pixels => 4096}}]}},
                                                  Mints)),
    ?assertEqual(none, erx_domain_mints:pair_area({5, {configured, ?S}}, {9, request}, Mints)),
    ?assertEqual(none, erx_domain_mints:pair_area({5, {configured, ?T}}, {9, {rows, [{display, ?S, #{}}]}}, Mints)).

%% Record lanes are a fact of the pair too (pair_files/3): a pair of a files service's
%% server row and a row or session that holds a grant of it, in either order, has them;
%% a pair joined only by another service's grant, a session whose rows hold none though
%% its template is granted one, a grant of another server's, and a request's domain have
%% none.
files(Grants) ->
    (windows(Grants))#{files := [data]}.

files_pair_has_record_lanes_test() ->
    Mints = files([{?G, data, ?S, #{}}]),
    ?assert(erx_domain_mints:pair_files({5, {configured, ?S}}, {6, {configured, ?G}}, Mints)),
    ?assert(erx_domain_mints:pair_files({6, {configured, ?G}}, {5, {configured, ?S}}, Mints)),
    ?assert(erx_domain_mints:pair_files({9, {rows, [{data, ?S, #{}}]}}, {5, {configured, ?S}}, Mints)).

pair_without_a_files_grant_has_no_record_lanes_test() ->
    Mints = files([{?G, display, ?S, #{}}, {{template, 0}, data, ?S, #{}}, {?T, data, ?G, #{}}]),
    ?assertNot(erx_domain_mints:pair_files({5, {configured, ?S}}, {6, {configured, ?G}}, Mints)),
    ?assertNot(erx_domain_mints:pair_files({5, {configured, ?S}}, {9, {rows, []}}, Mints)),
    ?assertNot(erx_domain_mints:pair_files({5, {configured, ?S}}, {9, {rows, [{display, ?S, #{}}]}}, Mints)),
    ?assertNot(erx_domain_mints:pair_files({5, {configured, ?S}}, {9, {rows, [{data, ?G, #{}}]}}, Mints)),
    ?assertNot(erx_domain_mints:pair_files({5, {configured, ?S}}, {9, request}, Mints)),
    ?assertNot(erx_domain_mints:pair_files({5, {configured, ?S}}, {7, {configured, ?T}}, Mints)).

%% A session's area is its own row's, whatever its template is granted.
session_pair_has_its_rows_pixels_test() ->
    Mints = windows([{{template, 0}, display, ?S, #{pixels => 3 * 4096}}]),
    Rows = [{data, system, #{}}, {display, ?S, #{pixels => 5 * 4096}}],
    ?assertEqual({5 * 4096, 5}, erx_domain_mints:pair_area({9, {rows, Rows}}, {5, {configured, ?S}}, Mints)).

%% Two displays granted to each other share one connection: the lower server row's
%% grant gives the pair its area (docs/track, pair_area/3).
displays_granted_to_each_other_test() ->
    Mints = erx_domain_mints:new(#{services => [{?S, display}, {?G, view}],
                                   grants => [{?G, display, ?S, #{pixels => 4096}}, {?S, view, ?G, #{pixels => 8192}}],
                                   owner => fun ?MODULE:owner/1, windows => [display, view]}),
    ?assertEqual({4096, 5}, erx_domain_mints:pair_area({6, {configured, ?G}}, {5, {configured, ?S}}, Mints)).

%% The introduction of a windows grant names only the pair; the area is the pair's.
windows_grant_introduces_the_pair_test() ->
    {Actions, _} = run([ready(?S, 5, #{display => mint(5)}), ready(?G, 6, #{})],
                       windows([{?G, display, ?S, #{pixels => 8 * 4096}}])),
    ?assertEqual([[], [{arm, 1, 10000}, {introduce, 1, 5, 6}]], Actions).

%% An installation carries the interface of its grant's service row, which the manifest
%% states and no reply of the server's sets, so the grantee's registry tells a display's
%% facet from a files facet (docs/design-files.md, "Narrowing for a program"): row S's
%% display that of windows, its data that of files.
an_install_carries_its_service_rows_interface_test() ->
    {Actions, Stepped} = run([ready(?S, 5, #{display => mint(5), data => mint(5)}), ready(?G, 6, #{})],
                             windows([{?G, display, ?S, #{}}, {?G, data, ?S, ?LIMITS}])),
    {Mints, Minting} = run([{introduced, Tag, ok} || {introduce, Tag, _, _} <- lists:append(Actions)], Stepped),
    {Installs, _} = run([{minted, 5, Tag, reply(5)} || {mint, Tag, _, _, _, _} <- lists:append(Mints)], Minting),
    ?assertEqual([{data, ?ERX_SERVICE_FILES}, {display, ?ERX_SERVICE_WINDOWS}],
                 lists:sort([{Name, Interface} || {install, _, 6, Name, Interface, _} <- lists:append(Installs)])).

grantee_first_test() ->
    {Actions, _} = run([ready(?G, 6, #{}), ready(?S, 7, #{data => mint(7)})], new()),
    ?assertEqual([[], [{arm, 1, 10000}, {introduce, 1, 7, 6}]], Actions).

system_grantee_skips_the_introduction_test() ->
    {Actions, State} = run([ready(?S, 5, #{data => mint(5)}), {minted, 5, 1, reply(5)},
                            {installed, 4, 1}], erx_domain_mints:new(config([system]))),
    ?assertEqual([[{arm, 1, 10000}, {mint, 1, mint(5), data, 4, ?LIMITS}],
                  [{install, 1, 4, data, ?ERX_SERVICE_FILES, held(5)}],
                  [{disarm, 1}]], Actions),
    ?assertEqual(#{{system, data} => {installed, {5, 4}, held(5)}}, erx_domain_mints:grants(State)).

%% The settlement wait (docs/design-system.md, "Waiting for a grant"): settled/3 answers
%% each query as its decision does. The system domain's namespace waits for its data
%% grant, of a files service here, to settle; data's server has settled once row ?S is
%% not starting, and a name no row serves at once; and a wait for one incarnation's
%% grant is answered with that incarnation's facet, never with a predecessor's.
settled_answers_each_query_as_its_decision_test() ->
    Settled = fun erx_domain_mints:settled/3,
    Idle = erx_domain_mints:new((config([system]))#{files => [data]}),
    ?assertEqual(wait, Settled(namespace, [?S], Idle)),
    ?assertEqual(ok, Settled(namespace, [], Idle)),
    ?assertEqual(wait, Settled({server, data}, [?S], Idle)),
    ?assertEqual(ok, Settled({server, data}, [], Idle)),
    ?assertEqual(ok, Settled({server, other}, [?S], Idle)),
    ?assertEqual(wait, Settled({grant, data, 5}, [?S], Idle)),
    {_, Minting} = run([ready(?S, 5, #{data => mint(5)})], Idle),
    ?assertEqual(wait, Settled(namespace, [], Minting)),
    ?assertEqual(wait, Settled({grant, data, 5}, [], Minting)),
    {_, Installed} = run([{minted, 5, 1, reply(5)}, {installed, 4, 1}], Minting),
    ?assertEqual(ok, Settled(namespace, [], Installed)),
    ?assertEqual({ok, held(5)}, Settled({grant, data, 5}, [], Installed)),
    ?assertEqual({error, ended}, Settled({grant, data, 8}, [], Installed)),
    ?assertEqual({error, unprovided}, Settled({grant, other, 5}, [], Installed)),
    {_, Failed} = run([{deadline, 1}], Minting),
    ?assertEqual(ok, Settled(namespace, [], Failed)),
    ?assertEqual({error, failed}, Settled({grant, data, 5}, [], Failed)),
    {_, Successor} = run([{ended, ?S, 5}, ready(?S, 8, #{data => mint(8)})], Installed),
    ?assertEqual({error, ended}, Settled({grant, data, 5}, [], Successor)),
    ?assertEqual(wait, Settled({grant, data, 8}, [], Successor)),
    {_, Unprovided} = run([ready(?S, 5, #{})], Idle),
    ?assertEqual({error, unprovided}, Settled({grant, data, 5}, [], Unprovided)).

%% A wait for an incarnation that never comes is answered once its server row is not
%% starting, so no query waits past the row's boot timeout (docs/design-system.md, "One
%% incarnation's grant"): an id the core has not heard of, past the row's newest
%% incarnation, ready or ended, or of a row the core never heard, is ended, since the
%% core will hear of it no more. While the row starts, the wait goes on.
a_grant_query_for_no_incarnation_of_its_row_is_answered_test() ->
    Settled = fun erx_domain_mints:settled/3,
    Idle = erx_domain_mints:new((config([system]))#{files => [data]}),
    ?assertEqual({error, ended}, Settled({grant, data, 5}, [], Idle)),
    {_, Ready} = run([ready(?S, 5, #{})], Idle),
    ?assertEqual({error, ended}, Settled({grant, data, 9}, [], Ready)),
    ?assertEqual(wait, Settled({grant, data, 9}, [?S], Ready)),
    {_, Ended} = run([{ended, ?S, 5}], Ready),
    ?assertEqual({error, ended}, Settled({grant, data, 5}, [], Ended)),
    ?assertEqual({error, ended}, Settled({grant, data, 9}, [], Ended)),
    ?assertEqual(wait, Settled({grant, data, 9}, [?S], Ended)).

two_grants_keep_their_own_operations_test() ->
    {Actions, State} = run([ready(?S, 5, #{data => mint(5)}), ready(?G, 6, #{}), {minted, 5, 2, reply(5)},
                            {installed, 6, 1}, {installed, 4, 1}],
                           erx_domain_mints:new(config([?G, system]))),
    ?assertEqual([[{arm, 1, 10000}, {mint, 1, mint(5), data, 4, ?LIMITS}],
                  [{arm, 2, 10000}, {introduce, 2, 5, 6}],
                  [{dropped, unexpected, {minted, 5}}],
                  [{dropped, unexpected, {installed, 6}}],
                  [{dropped, unexpected, {installed, 4}}]], Actions),
    ?assertEqual(#{{?G, data} => {introducing, {5, 6}, 2}, {system, data} => {minting, {5, 4}, 1}},
                 erx_domain_mints:grants(State)).

restart_installs_the_new_facet_test() ->
    {_, Installed} = run([{minted, 5, 1, reply(5)}, {installed, 6, 1}], minting()),
    {Actions, State} = run([{ended, ?S, 5}, ready(?S, 8, #{data => mint(8)}), {introduced, 2, ok},
                            {minted, 8, 2, reply(8)}, {installed, 6, 2}], Installed),
    ?assertEqual([[], [{arm, 2, 10000}, {introduce, 2, 8, 6}], [{mint, 2, mint(8), data, 6, ?LIMITS}],
                  [{install, 2, 6, data, ?ERX_SERVICE_FILES, held(8)}], [{disarm, 2}]], Actions),
    ?assertEqual({installed, {8, 6}, held(8)}, grant(State)).

reply_with_a_facet_of_another_domain_fails_test() ->
    lists:foreach(fun(Facet) ->
                          {[Actions], State} = run([{minted, 5, 1, {ok, {Facet, 1}, ?TREE}}], minting()),
                          ?assertEqual([{disarm, 1}, {failed, {?G, data}, {5, 6}, bad_reply}], Actions),
                          ?assertEqual({failed, {5, 6}, bad_reply}, grant(State))
                  end, [facet(?THIRD), forged(5)]).

malformed_replies_fail_test() ->
    lists:foreach(fun(Reply) ->
                          {[Actions], _} = run([{minted, 5, 1, Reply}], minting()),
                          ?assertEqual([{disarm, 1}, {failed, {?G, data}, {5, 6}, bad_reply}], Actions)
                  end, [ok, {ok, "<0.5.2>"}, {ok, facet(5), extra}, {error, enospc}, facet(5)]).

malformed_tags_match_nothing_test() ->
    {Actions, State} = run([{minted, 5, 1.0, reply(5)}, {minted, 5, none, reply(5)},
                            {minted, 5, [1], reply(5)}, {installed, 6, 1.0}], minting()),
    ?assertEqual([[{dropped, unknown_tag, {minted, 5}}], [{dropped, unknown_tag, {minted, 5}}],
                  [{dropped, unknown_tag, {minted, 5}}], [{dropped, unknown_tag, {installed, 6}}]], Actions),
    ?assertEqual({minting, {5, 6}, 1}, grant(State)).

%% A server's refusal crosses as the atom refused (erx_facet:minted/2), and the
%% operation fails for that reason, not as a malformed reply: a tree with nothing to
%% serve on this boot refuses every later grant, which is no defect of the server.
refused_mint_fails_and_stays_failed_test() ->
    {[Actions, _], State} = run([{minted, 5, 1, refused}, ready(?T, 7, #{})], minting()),
    ?assertEqual([{disarm, 1}, {failed, {?G, data}, {5, 6}, refused}], Actions),
    ?assertEqual({failed, {5, 6}, refused}, grant(State)).

wrong_provider_claiming_data_is_refused_test() ->
    {Actions, State} = run([ready(?T, 7, #{data => mint(7)}), ready(?G, 6, #{})], new()),
    ?assertEqual([[{refused, undeclared, {?T, 7}}], []], Actions),
    ?assertEqual(idle, grant(State)).

mint_of_another_domain_is_refused_and_never_called_test() ->
    lists:foreach(fun(Mint) ->
                          {Actions, State} = run([ready(?S, 5, #{data => Mint}), ready(?G, 6, #{})], new()),
                          ?assertEqual([[{refused, foreign_mint, {?S, 5, data}}], []], Actions),
                          ?assertEqual(idle, grant(State))
                  end, [mint(?THIRD), pid(node_of(5), ?THIRD, 1), pid(node_of(?THIRD), 5, 1)]).

callbacks_as_mints_are_refused_test() ->
    Fun = fun() -> ok end,
    lists:foreach(fun(Mint) ->
                          {[Actions], _} = run([ready(?S, 5, #{data => Mint})], new()),
                          ?assertEqual([{refused, not_a_pid, {?S, 5, data}}], Actions)
                  end, [Fun, {erx_storage, mint, []}, erx_fs_mint, "data"]).

malformed_provides_are_refused_whole_test() ->
    {[NotMap], _} = run([ready(?S, 5, [{data, mint(5)}])], new()),
    ?assertEqual([{refused, not_a_map, {?S, 5}}], NotMap),
    {[Oversized, []], State} = run([ready(?S, 5, #{data => mint(5), other => mint(5)}), ready(?G, 6, #{})], new()),
    ?assertEqual([{refused, oversized, {?S, 5, 2}}], Oversized),
    ?assertEqual(idle, grant(State)).

stale_report_provides_nothing_test() ->
    {Actions, State} = run([ready(?G, 6, #{}), {ended, ?S, 5}, ready(?S, 5, #{data => mint(5)}),
                            ready(?S, 8, #{data => mint(8)}), ready(?S, 5, #{data => mint(5)})], new()),
    ?assertEqual([[], [], [{refused, stale_report, {?S, 5}}], [{arm, 1, 10000}, {introduce, 1, 8, 6}],
                  [{refused, stale_report, {?S, 5}}]], Actions),
    ?assertEqual({introducing, {8, 6}, 1}, grant(State)).

silent_mint_meets_its_deadline_test() ->
    {Actions, State} = run([{deadline, 1}, ready(?T, 7, #{}), {minted, 5, 1, reply(5)}, {deadline, 1}],
                           minting()),
    ?assertEqual([[{failed, {?G, data}, {5, 6}, {deadline, minting}}], [], [{dropped, unknown_tag, {minted, 5}}], []],
                 Actions),
    ?assertEqual({failed, {5, 6}, {deadline, minting}}, grant(State)).

old_reply_after_a_new_grant_is_dropped_test() ->
    {Actions, State} = run([{ended, ?S, 5}, ready(?S, 8, #{data => mint(8)}), {introduced, 2, ok},
                            {minted, 5, 1, reply(5)}, {minted, 5, 2, reply(5)},
                            {minted, 8, 2, reply(8)}, {installed, 6, 2}],
                           minting()),
    ?assertEqual([[{disarm, 1}], [{arm, 2, 10000}, {introduce, 2, 8, 6}], [{mint, 2, mint(8), data, 6, ?LIMITS}],
                  [{dropped, unknown_tag, {minted, 5}}], [{dropped, wrong_domain, {minted, 5}}],
                  [{install, 2, 6, data, ?ERX_SERVICE_FILES, held(8)}], [{disarm, 2}]],
                 Actions),
    ?assertEqual({installed, {8, 6}, held(8)}, grant(State)).

grantee_exit_while_minting_cancels_test() ->
    {Actions, State} = run([{ended, ?G, 6}, {minted, 5, 1, reply(5)}], minting()),
    ?assertEqual([[{disarm, 1}], [{dropped, unknown_tag, {minted, 5}}]], Actions),
    ?assertEqual(idle, grant(State)).

second_trigger_leaves_one_operation_test() ->
    {Actions, State} = run([ready(?G, 6, #{}), ready(?T, 7, #{}), ready(?S, 5, #{data => mint(5)})], minting()),
    ?assertEqual([[{refused, stale_report, {?G, 6}}], [], [{refused, stale_report, {?S, 5}}]], Actions),
    ?assertEqual({minting, {5, 6}, 1}, grant(State)).

replies_from_the_wrong_domain_or_step_are_dropped_test() ->
    {Actions, _} = run([{minted, ?THIRD, 1, reply(?THIRD)}, {minted, 6, 1, reply(6)}, {installed, 6, 1},
                        {minted, 5, 7, reply(5)}, {minted, 5, 1, reply(5)}, {minted, 5, 1, reply(5)},
                        {installed, ?THIRD, 1}, {installed, 5, 1}, {installed, 6, 1}, {installed, 6, 1}], minting()),
    ?assertEqual([[{dropped, wrong_domain, {minted, ?THIRD}}], [{dropped, wrong_domain, {minted, 6}}],
                  [{dropped, unexpected, {installed, 6}}], [{dropped, unknown_tag, {minted, 5}}],
                  [{install, 1, 6, data, ?ERX_SERVICE_FILES, held(5)}], [{dropped, unexpected, {minted, 5}}],
                  [{dropped, wrong_domain, {installed, ?THIRD}}], [{dropped, wrong_domain, {installed, 5}}],
                  [{disarm, 1}], [{dropped, unknown_tag, {installed, 6}}]], Actions).

failed_introduction_fails_the_operation_test() ->
    {_, Ready} = run([ready(?S, 5, #{data => mint(5)}), ready(?G, 6, #{})], new()),
    {[Actions], State} = run([{introduced, 1, {error, elimit}}], Ready),
    ?assertEqual([{disarm, 1}, {failed, {?G, data}, {5, 6}, {introduce, {error, elimit}}}], Actions),
    ?assertMatch({failed, _, _}, grant(State)).

%% Sessions: template 0's sessions are granted data. A session's id is never reused
%% within a boot, and the service passes on its ready report at most once, before its end.

sessions() -> erx_domain_mints:new(config([{template, 0}])).

session_grants(State) -> erx_domain_mints:grants(State).

%% S1 = 5 ready, session 9 ready and introduced: its grant is minting tag 1.
session_minting() -> session_minting(sessions()).

session_minting(Start) ->
    {_, State} = run([ready(?S, 5, #{data => mint(5)}), {session_reachable, ?ROWS, 9, node_of(9), none, #{}}, {session_ready, 9, node_of(9), #{}, #{}}, {introduced, 1, ok}], Start),
    ?assertEqual(#{{{session, 9}, data} => {minting, {5, 9}, 1}}, session_grants(State)),
    State.

%% Session 9's grant installed, and session 10's.
two_sessions_installed() -> two_sessions_installed(sessions()).

two_sessions_installed(Start) ->
    {_, State} = run([{session_reachable, ?ROWS, 10, node_of(10), none, #{}}, {session_ready, 10, node_of(10), #{}, #{}}, {introduced, 2, ok}, {minted, 5, 1, reply(5)},
                      {minted, 5, 2, reply(5)}, {installed, 9, 1}, {installed, 10, 2}],
                     session_minting(Start)),
    State.

%% A grantee is one from its agent report (docs/design-startup.md, "A grantee from its
%% agent report"): its grant is installed while it is reachable, before its ready
%% report, whose incarnation then changes no grant; a second agent report is stale.
reachable_grantee_installs_test() ->
    {_, State} = run([ready(?S, 5, #{data => mint(5)}), {reachable, ?G, 6, node_of(6)}, {introduced, 1, ok},
                      {minted, 5, 1, reply(5)}, {installed, 6, 1}], new()),
    ?assertMatch({installed, {5, 6}, _}, grant(State)),
    {[[]], Ready} = run([ready(?G, 6, #{})], State),
    ?assertEqual(grant(State), grant(Ready)),
    ?assertMatch({[[{refused, stale_report, {?G, 6}}]], _}, run([{reachable, ?G, 6, node_of(6)}], Ready)),
    ?assertMatch({[[{refused, stale_report, {?G, 6}}]], _}, run([ready(?G, 6, #{})], Ready)).

session_ready_installs_test() ->
    {Actions, State} = run([ready(?S, 5, #{data => mint(5)}), {session_reachable, ?ROWS, 9, node_of(9), none, #{}}, {session_ready, 9, node_of(9), #{}, #{}}, {introduced, 1, ok},
                            {minted, 5, 1, reply(5)}, {installed, 9, 1}], sessions()),
    ?assertEqual([[],
                  [{arm, 1, 10000}, {introduce, 1, 5, 9}],
                  [],
                  [{mint, 1, mint(5), data, 9, ?LIMITS}],
                  [{install, 1, 9, data, ?ERX_SERVICE_FILES, held(5)}],
                  [{disarm, 1}]], Actions),
    ?assertEqual(#{{{session, 9}, data} => {installed, {5, 9}, held(5)}}, session_grants(State)).

%% A namespace in place (docs/design-system.md, "A session takes the console"): each
%% grant of a files service to the grantee is installed or failed, or has no operation
%% while its server is not starting. data is a files service here.
files_sessions() -> erx_domain_mints:new((config([{template, 0}]))#{files => [data]}).

in_place(Starting, State) -> erx_domain_mints:in_place({session, 9}, Starting, State).

namespace_waits_for_its_files_grants_test() ->
    {_, Idle} = run([{session_reachable, ?ROWS, 9, node_of(9), none, #{}}, {session_ready, 9, node_of(9), #{}, #{}}], files_sessions()),
    %% No operation: the session waits while its server is starting, and not once it
    %% has ended or never started, when /data answers I/O error.
    ?assertNot(in_place([?S], Idle)),
    ?assert(in_place([], Idle)),
    {_, Minting} = run([ready(?S, 5, #{data => mint(5)}), {introduced, 1, ok}], Idle),
    ?assertNot(in_place([], Minting)),
    {_, Installed} = run([{minted, 5, 1, reply(5)}, {installed, 9, 1}], Minting),
    ?assert(in_place([], Installed)),
    {_, Failed} = run([{deadline, 1}], Minting),
    ?assert(in_place([], Failed)),
    {_, Ended} = run([{ended, ?S, 5}], Minting),
    ?assert(in_place([], Ended)),
    ?assertNot(in_place([?S], Ended)),
    %% A ready server that does not provide the name gives the grant no operation to wait for.
    {_, Unprovided} = run([ready(?S, 5, #{})], Idle),
    ?assert(in_place([], Unprovided)).

namespace_waits_for_no_other_grant_test() ->
    {_, Minting} = run([ready(?S, 5, #{data => mint(5)}), {session_reachable, ?ROWS, 9, node_of(9), none, #{}}, {session_ready, 9, node_of(9), #{}, #{}}, {introduced, 1, ok}], sessions()),
    ?assert(in_place([?S], Minting)),
    ?assert(erx_domain_mints:in_place({session, 10}, [?S], Minting)),
    ?assert(erx_domain_mints:in_place({session, 10}, [?S], files_sessions())).

session_before_its_server_waits_test() ->
    {Actions, State} = run([{session_reachable, ?ROWS, 9, node_of(9), none, #{}}, {session_ready, 9, node_of(9), #{}, #{}}, ready(?S, 5, #{data => mint(5)})], sessions()),
    ?assertEqual([[], [], [{arm, 1, 10000}, {introduce, 1, 5, 9}]], Actions),
    ?assertEqual(#{{{session, 9}, data} => {introducing, {5, 9}, 1}}, session_grants(State)).

session_end_cancels_and_drops_its_late_replies_test() ->
    {Actions, State} = run([{session_ended, 9}, {minted, 5, 1, reply(5)}, {installed, 9, 1}],
                           session_minting()),
    ?assertEqual([[{disarm, 1}], [{dropped, unknown_tag, {minted, 5}}], [{dropped, unknown_tag, {installed, 9}}]],
                 Actions),
    ?assertEqual(#{}, session_grants(State)).

two_sessions_get_two_grants_test() ->
    {Actions, State} = run([{session_reachable, ?ROWS, 10, node_of(10), none, #{}}, {session_ready, 10, node_of(10), #{}, #{}}, {introduced, 2, ok}, {minted, 5, 1, reply(5)},
                            {minted, 5, 2, reply(5)}, {installed, 10, 1}, {installed, 9, 2},
                            {installed, 9, 1}, {installed, 10, 2}], session_minting()),
    ?assertEqual([[{arm, 2, 10000}, {introduce, 2, 5, 10}],
                  [],
                  [{mint, 2, mint(5), data, 10, ?LIMITS}],
                  [{install, 1, 9, data, ?ERX_SERVICE_FILES, held(5)}],
                  [{install, 2, 10, data, ?ERX_SERVICE_FILES, held(5)}],
                  [{dropped, wrong_domain, {installed, 10}}],
                  [{dropped, wrong_domain, {installed, 9}}],
                  [{disarm, 1}],
                  [{disarm, 2}]], Actions),
    ?assertEqual(#{{{session, 9}, data} => {installed, {5, 9}, held(5)},
                   {{session, 10}, data} => {installed, {5, 10}, held(5)}}, session_grants(State)).

one_session_ending_leaves_the_other_its_grant_test() ->
    {Actions, State} = run([{session_ended, 9}, {deadline, 2}], two_sessions_installed()),
    ?assertEqual([[], []], Actions),
    ?assertEqual(#{{{session, 10}, data} => {installed, {5, 10}, held(5)}}, session_grants(State)).

server_restart_regrants_every_live_session_test() ->
    {Actions, State} = run([{ended, ?S, 5}, ready(?S, 8, #{data => mint(8)})], two_sessions_installed()),
    ?assertEqual([[], [{arm, 3, 10000}, {introduce, 3, 8, 9}, {arm, 4, 10000}, {introduce, 4, 8, 10}]], Actions),
    ?assertEqual(#{{{session, 9}, data} => {introducing, {8, 9}, 3},
                   {{session, 10}, data} => {introducing, {8, 10}, 4}}, session_grants(State)).

second_report_of_a_live_session_is_refused_test() ->
    {Actions, State} = run([{session_reachable, ?ROWS, 9, node_of(9), none, #{}}, {session_ready, 9, node_of(9), #{}, #{}}, {session_ended, 77}], session_minting()),
    ?assertEqual([[{refused, stale_report, {session, 9}}], [{refused, stale_report, {session, 9}}], []], Actions),
    ?assertEqual(#{{{session, 9}, data} => {minting, {5, 9}, 1}}, session_grants(State)).

session_of_no_rows_holds_nothing_test() ->
    {Actions, State} = run([{session_reachable, [], 11, node_of(11), none, #{}}, {session_ready, 11, node_of(11), #{}, #{}}, {session_ended, 11}], session_minting()),
    ?assertEqual([[], [], []], Actions),
    ?assertEqual(#{{{session, 9}, data} => {minting, {5, 9}, 1}}, session_grants(State)).

%% Coverage (docs/design-service-namespace.md, "Who reads it"): the services a
%% domain holds are those whose grant to it is installed now, its configured
%% servers' and the system domain's alike, all from the core's records.

installed(Id, State) -> erx_domain_mints:installed_services(Id, State).

%% A configuration that also grants G start, a service the system domain serves.
with_system_grant() ->
    Config = config([?G]),
    erx_domain_mints:new(Config#{grants := maps:get(grants, Config) ++ [{?G, start, system, #{}}]}).

%% The system domain's grant has one record and one lifecycle, as any grant: it is
%% kept from the configuration, idle until its grantee's facets answer installs it on
%% the pair {system domain, its incarnation}, and idle again once that incarnation
%% ends. Only its delivery differs: the core starts no operation for it, as the
%% answer delivers it. An answer for an incarnation that is not its grantee's
%% current one records nothing.
system_domains_grants_are_recorded_from_the_answer_test() ->
    Declared = with_system_grant(),
    ?assertEqual(idle, maps:get({?G, start}, erx_domain_mints:grants(Declared))),
    {Actions, State} = run([{reachable, ?G, 6, node_of(6)}, {system_installed, ?G, 6, #{start => facet(4)}},
                            {system_installed, ?G, 5, #{start => facet(5)}}], Declared),
    ?assertEqual([[], [], []], Actions),
    ?assertEqual({installed, {?ERX_SYSTEM_DOMAIN_ID, 6}, facet(4)},
                 maps:get({?G, start}, erx_domain_mints:grants(State))),
    ?assertEqual([start], installed(6, State)),
    %% The grants still to come by a mint, which the facets answer names beside its own.
    ?assertEqual([data], erx_domain_mints:granted_names(?G, State)),
    {Later, Restarted} = run([{ended, ?G, 6}, {reachable, ?G, 7, node_of(7)}], State),
    ?assertEqual([[], []], Later),
    ?assertEqual([], installed(6, Restarted)),
    ?assertEqual([], installed(7, Restarted)),
    ?assertEqual(idle, maps:get({?G, start}, erx_domain_mints:grants(Restarted))),
    {_, Again} = run([{system_installed, ?G, 7, #{start => facet(4)}}], Restarted),
    ?assertEqual([start], installed(7, Again)).

%% A session's: kept from its rows, the system domain's beside its configured
%% servers', installed from its answer, and gone with the session.
a_sessions_system_grants_end_with_it_test() ->
    Rows = ?ROWS ++ [{start, system, #{}}, {code_objects, system, #{}}],
    {_, State} = run([{session_reachable, Rows, 9, node_of(9), none, #{}},
                      {system_installed, {session, 9}, 9, #{start => facet(4), code_objects => facet(4)}}],
                     sessions()),
    %% code_objects, of no service row of the interface svc, covers nothing.
    ?assertEqual([start], installed(9, State)),
    {_, Ended} = run([{session_ended, 9}], State),
    ?assertEqual([], installed(9, Ended)),
    ?assertEqual(#{}, session_grants(Ended)).

%% A configured server's grant covers its grantee while installed, and not once the
%% server's incarnation ends (revoked); a session whose plan gave it no row of data
%% holds none, though another session does (never given).
installed_services_follow_the_grants_test() ->
    Svc = erx_domain_mints:new((config([{template, 0}]))#{interfaces := maps:put({?S, data}, ?ERX_SERVICE_SVC, ?INTERFACES)}),
    {_, State} = run([{session_reachable, [], 11, node_of(11), none, #{}}], two_sessions_installed(Svc)),
    ?assertEqual([data], installed(9, State)),
    ?assertEqual([], installed(11, State)),
    ?assertEqual([], installed(5, State)),
    {_, Revoked} = run([{ended, ?S, 5}], State),
    ?assertEqual([], installed(9, Revoked)),
    ?assertEqual([], installed(10, Revoked)).

%% Only a service of the interface svc is at /svc, so only its grant covers: data, a
%% files service, installed in both sessions, covers neither, whatever its name.
a_grant_of_another_interface_covers_nothing_test() ->
    State = two_sessions_installed(),
    ?assertMatch(#{{{session, 9}, data} := {installed, _, _}}, session_grants(State)),
    ?assertEqual([], installed(9, State)),
    ?assertEqual([], installed(10, State)).

%% Each ended session leaves nothing behind: the core is the same size after many as
%% after one.
repeated_sessions_leave_no_entry_test() ->
    {_, Ready} = run([ready(?S, 5, #{data => mint(5)})], sessions()),
    Cycle = fun(Id, State) ->
                    {[_, [{arm, Tag, _}, _] | _], Next} =
                        run([{session_ended, Id - 1}, {session_reachable, ?ROWS, Id, node_of(Id), none, #{}}, {session_ready, Id, node_of(Id), #{}, #{}}], State),
                    {_, Done} = run([{introduced, Tag, ok}, {minted, 5, Tag, reply(5)}, {installed, Id, Tag}], Next),
                    Done
            end,
    One = Cycle(1000, Ready),
    Many = lists:foldl(Cycle, One, lists:seq(1001, 1100)),
    ?assertEqual(#{{{session, 1100}, data} => {installed, {5, 1100}, held(5)}}, session_grants(Many)),
    ?assertEqual(erts_debug:flat_size(One), erts_debug:flat_size(Many)).

%% The session mark (docs/design-system.md, "Facets a configured domain serves"): template
%% 0's sessions are granted data and other, and row G data, its row's limits naming
%% session, which no facet row may set.
marked() ->
    erx_domain_mints:new(#{services => [{?S, data}, {?T, other}],
                           grants => [{{template, 0}, data, ?S, ?LIMITS}, {{template, 0}, other, ?T, ?LIMITS},
                                      {?G, data, ?S, ?MARKED_LIMITS}],
                           interfaces => ?INTERFACES, owner => fun ?MODULE:owner/1, deadline => 10000,
                           windows => [data]}).

%% The limits of every mint the core asks for once Events are stepped and each
%% introduction they start succeeds, by grantee id and name; and the last state.
minted_limits(Events, State) ->
    {Actions, Stepped} = run(Events, State),
    {More, Last} = run([{introduced, Tag, ok} || {introduce, Tag, _, _} <- lists:append(Actions)], Stepped),
    {#{{GranteeId, Name} => Limits || {mint, _, _, Name, GranteeId, Limits} <- lists:append(Actions ++ More)}, Last}.

session_mark_test() ->
    %% Session 9 is data's display session; session 10 and session 11, which names a
    %% display its template is not granted, are not, and row G's limits lose session.
    {First, Minting} = minted_limits([ready(?S, 5, #{data => mint(5)}), ready(?T, 6, #{other => mint(6)}),
                                      ready(?G, 7, #{}), {session_reachable, marked_rows(), 9, node_of(9), {display, data}, #{}}, {session_ready, 9, node_of(9), #{}, #{}},
                                      {session_reachable, marked_rows(), 10, node_of(10), none, #{}}, {session_ready, 10, node_of(10), #{}, #{}}, {session_reachable, marked_rows(), 11, node_of(11), {display, log}, #{}}, {session_ready, 11, node_of(11), #{}, #{}}],
                                     marked()),
    ?assertEqual(#{{7, data} => ?LIMITS,
                   {9, data} => ?MARKED_LIMITS, {9, other} => ?LIMITS,
                   {10, data} => ?LIMITS, {10, other} => ?LIMITS,
                   {11, data} => ?LIMITS, {11, other} => ?LIMITS}, First),
    %% Data's server restarts: its new incarnation mints session 9's grant with the mark again.
    {Again, _} = minted_limits([{ended, ?S, 5}, ready(?S, 8, #{data => mint(8)})], Minting),
    ?assertEqual(#{{7, data} => ?LIMITS, {9, data} => ?MARKED_LIMITS,
                   {10, data} => ?LIMITS, {11, data} => ?LIMITS}, Again).

%% The rows of a session of marked()'s template 0: data and other.
marked_rows() -> [{data, ?S, ?LIMITS}, {other, ?T, ?LIMITS}].

%% An app's session holds the rows its plan gave it and no other row of its template
%% (docs/design-packaging.md, "An app's session"): session 12 of template 0 holds only
%% data, and no mint of other is asked for it, while session 10 holds both; each one's
%% grants end with it alone.
session_holds_only_its_rows_test() ->
    {Minted, State} = minted_limits([ready(?S, 5, #{data => mint(5)}), ready(?T, 6, #{other => mint(6)}),
                                     {session_reachable, marked_rows(), 10, node_of(10), none, #{}}, {session_ready, 10, node_of(10), #{}, #{}},
                                     {session_reachable, [{data, ?S, ?LIMITS}], 12, node_of(12), none, #{}}, {session_ready, 12, node_of(12), #{}, #{}}],
                                    marked()),
    ?assertEqual(#{{10, data} => ?LIMITS, {10, other} => ?LIMITS, {12, data} => ?LIMITS}, Minted),
    ?assertEqual([{?G, data}, {{session, 10}, data}, {{session, 10}, other}, {{session, 12}, data}],
                 lists:sort(maps:keys(erx_domain_mints:grants(State)))),
    {_, Ended} = run([{session_ended, 12}], State),
    ?assertEqual([{?G, data}, {{session, 10}, data}, {{session, 10}, other}],
                 lists:sort(maps:keys(erx_domain_mints:grants(Ended)))).

%% A start may name as its display only a windows service its session holds: data,
%% and not other, a grant of another interface, nor anything for a session of no rows.
granted_names_the_templates_displays_test() ->
    ?assert(erx_domain_mints:granted(marked_rows(), data, marked())),
    ?assertNot(erx_domain_mints:granted(marked_rows(), other, marked())),
    ?assertNot(erx_domain_mints:granted(marked_rows(), log, marked())),
    ?assertNot(erx_domain_mints:granted([], data, marked())),
    ?assertNot(erx_domain_mints:granted(marked_rows(), "data", marked())).


%% Exhaustive exploration.

explore_row_grantee_test_() ->
    {timeout, 300, fun() -> explore_and_report([?G], 2, 0) end}.

explore_system_grantee_test_() ->
    {timeout, 300, fun() -> explore_and_report([system], 2, 0) end}.

explore_two_grants_test_() ->
    {timeout, 300, fun() -> explore_and_report([?G, system], 1, 0) end}.

explore_session_regrant_test_() ->
    {timeout, 300, fun() -> explore_and_report([{template, 0}], 2, 1) end}.

explore_two_sessions_test_() ->
    {timeout, 300, fun() -> explore_and_report([{template, 0}], 1, 2) end}.

%% App trees (docs/design-app-trees.md, "Providing" and "Granting"): two sessions,
%% each a provider of dash, a commander or both by its id (tree_role/1), which may
%% report a forged mint while the hostile act is left. No incarnation of S starts: an app
%% tree's server is its provider, never S, and S's grants to two sessions are
%% explore_two_sessions_test_'s, so S's moves would only interleave with the trees'. Two
%% sessions, not three: a third session's state space outruns the module's deadline, so
%% two commanders beside a provider are pinned by
%% an_app_tree_is_granted_to_each_commander_test and
%% a_newer_provider_replaces_the_older_and_is_logged_test instead.
explore_app_trees_test_() ->
    {timeout, 300, fun() -> explore_and_report([], 0, 2, #{trees => true}) end}.

%% Grants of a service the system domain serves (docs/design-service-namespace.md, "Who
%% reads it"): G and each session also hold start, whose facet erx_domain_srv installs
%% from the facets answer at the grantee's agent report and then reports to the core as
%% {system_installed, ...} in the same step. Here that report is a message in flight that
%% may arrive after its grantee's end or twice, a deliberate superset of what the service
%% sends. Beside data from S to G, or to template 0's session, so the system grants'
%% records live among operations: over one incarnation of each row, and one session.
explore_system_served_row_test_() ->
    {timeout, 300, fun() -> explore_and_report([?G], 1, 0, #{system_served => true}) end}.

explore_system_served_session_test_() ->
    {timeout, 300, fun() -> explore_and_report([{template, 0}], 1, 1, #{system_served => true}) end}.

explore_and_report(Grantees, Incarnations, Sessions) ->
    explore_and_report(Grantees, Incarnations, Sessions, #{}).

%% Options: trees, sessions taking part in app trees; system_served, G and each session
%% holding start of the system domain.
explore_and_report(Grantees, Incarnations, Sessions, Options) ->
    {States, Transitions} = explore(Grantees, Incarnations, Sessions, Options),
    io:format(user, "~nerx_domain_mints, grantees ~p: ~b states, ~b transitions~n", [Grantees, States, Transitions]).

%% The model's state: per row its incarnations started and its live one, as
%% {running | reachable | reported | ready, Id, Honest}; the next domain id; the messages
%% in flight to the core; the requests the core made of a party; the armed
%% deadlines; of the armed tags, those whose introduction succeeded and the installs
%% sent, as {Tag, GranteeId}, sorted; the highest tag issued; the hostile act and the duplicate
%% left; whether the run is honest; and each session started, running or
%% ready by its id, and how many more may start; whether sessions take part in app
%% trees, and the current provider of dash, if any; whether grantees hold start of the
%% system domain.
initial(Grantees, Incarnations, Sessions, Options) ->
    Rows = maps:from_list([{?S, {0, none}}, {?T, {1, {running, 50, true}}}] ++
                              [{?G, {0, none}} || lists:member(?G, Grantees)]),
    #{rows => Rows, incarnations => Incarnations, next_id => 5, msgs => [], reqs => [], armed => [],
      introduced => [], installs => [], tags => 0, hostile => 1, dup => 1, honest => true,
      sessions => #{}, session_starts => Sessions, trees => maps:get(trees, Options, false), provider => none,
      system_served => maps:get(system_served, Options, false)}.

explore(Grantees, Incarnations, Sessions, Options) ->
    Start = {erx_domain_mints:new(config(Grantees, Options)), initial(Grantees, Incarnations, Sessions, Options)},
    bfs(queue:from_list([Start]), #{Start => root}, 0).

bfs(Queue, Seen, Transitions) ->
    case queue:out(Queue) of
        {empty, _} ->
            {map_size(Seen), Transitions};
        {{value, {Core, Env} = Node}, Rest} ->
            check_state(Core, Env, Node, Seen),
            Next = [{Label, step(Event, Core, Env1, Node, Label, Seen)}
                    || {Label, Event, Env1} <- moves(Env)],
            {Queue1, Seen1} = lists:foldl(fun({Label, Child}, {Q, S}) ->
                                                  case S of
                                                      #{Child := _} -> {Q, S};
                                                      #{} -> {queue:in(Child, Q), S#{Child => {Node, Label}}}
                                                  end
                                          end, {Rest, Seen}, Next),
            bfs(Queue1, Seen1, Transitions + length(Next))
    end.

%% The core's step, then its actions applied to the model, each checked as it goes.
step(none, Core, Env, _Node, _Label, _Seen) ->
    {Core, Env};
step(Event, Core, Env, Node, Label, Seen) ->
    {Core1, Actions} = erx_domain_mints:step(Event, Core),
    check_acknowledged(Event, Core, Core1, Env, Node, Label, Seen),
    Env1 = lists:foldl(fun(Action, E) -> apply_action(Action, E, Node, Label, Seen) end, Env, Actions),
    {Core1, Env1}.

%% A grant that became installed did so on its grantee's acknowledgement of its install.
check_acknowledged(Event, Before, After, #{installs := Installs}, Node, Label, Seen) ->
    Old = erx_domain_mints:grants(Before),
    lists:foreach(fun({{Grantee, Name} = Key, {installed, {?ERX_SYSTEM_DOMAIN_ID, GranteeId}, _} = Grant}) when Grant =/= map_get(Key, Old) ->
                          case Event of
                              {system_installed, Grantee, GranteeId, #{Name := _}} -> ok;
                              _ -> violation(acknowledged, Node, Label, Seen)
                          end;
                     ({Key, {installed, {_, GranteeId}, _} = Grant}) when Grant =/= map_get(Key, Old) ->
                          case Event of
                              {installed, GranteeId, Tag} ->
                                  {installing, _, Tag, _} = map_get(Key, Old),
                                  lists:member({Tag, GranteeId}, Installs)
                                      orelse violation(acknowledged, Node, Label, Seen);
                              _ ->
                                  violation(acknowledged, Node, Label, Seen)
                          end;
                     (_) ->
                          ok
                  end, maps:to_list(erx_domain_mints:grants(After))).

apply_action({arm, Tag, _}, #{armed := Armed, tags := Tags} = Env, Node, Label, Seen) ->
    Tag > Tags orelse violation(fresh_tag, Node, Label, Seen),
    Env#{armed := lists:sort([Tag | Armed]), tags := Tag};
apply_action({disarm, Tag}, #{armed := Armed} = Env, Node, Label, Seen) ->
    lists:member(Tag, Armed) orelse violation(one_timer, Node, Label, Seen),
    retire(Tag, Env);
apply_action({introduce, Tag, ServerId, GranteeId}, #{reqs := Reqs} = Env, Node, Label, Seen) ->
    (lists:member(ServerId, [ready_id(?S, Env), provider_id(Env)]) andalso GranteeId =/= 4
     andalso is_grantee(GranteeId, Env))
        orelse violation(current_pair, Node, Label, Seen),
    Env#{reqs := lists:sort([{introduce, Tag} | Reqs])};
apply_action({mint, Tag, Mint, svc, GranteeId, Limits}, #{reqs := Reqs} = Env, Node, Label, Seen) ->
    Provider = provider_id(Env),
    (Mint =:= mint(Provider) andalso is_commander(GranteeId, Env) andalso GranteeId =/= Provider)
        orelse violation(authentic_tree_mint, Node, Label, Seen),
    Limits =:= tree_limits(tree_rights(GranteeId)) orelse violation(tree_limits, Node, Label, Seen),
    Env#{reqs := lists:sort([{mint, Tag, Provider} | Reqs])};
apply_action({install, Tag, GranteeId, {svc, ?DASH}, Interface, Facet},
             #{reqs := Reqs, introduced := Introduced, installs := Installs} = Env, Node, Label, Seen) ->
    (is_commander(GranteeId, Env) andalso Interface =:= ?ERX_SERVICE_SVC
     andalso Facet =:= {address(provider_id(Env)), ?TREE, tree_rights(GranteeId)} andalso lists:member(Tag, Introduced))
        orelse violation(authentic_tree_install, Node, Label, Seen),
    Env#{reqs := lists:sort([{install, Tag, GranteeId} | Reqs]), installs := lists:sort([{Tag, GranteeId} | Installs])};
apply_action({mint, Tag, Mint, data, GranteeId, Limits}, #{reqs := Reqs} = Env, Node, Label, Seen) ->
    ServerId = ready_id(?S, Env),
    (Mint =:= mint(ServerId) andalso honest_report(?S, Env) andalso is_grantee(GranteeId, Env))
        orelse violation(authentic_mint, Node, Label, Seen),
    Limits =:= session_limits(GranteeId, Env) orelse violation(session_mark, Node, Label, Seen),
    Env#{reqs := lists:sort([{mint, Tag, ServerId} | Reqs])};
apply_action({install, Tag, GranteeId, data, Interface, Facet},
             #{reqs := Reqs, introduced := Introduced, installs := Installs} = Env, Node, Label, Seen) ->
    (is_grantee(GranteeId, Env) andalso Interface =:= ?ERX_SERVICE_FILES andalso Facet =:= held(ready_id(?S, Env))
     andalso (GranteeId =:= 4 orelse lists:member(Tag, Introduced)))
        orelse violation(authentic_install, Node, Label, Seen),
    Env#{reqs := lists:sort([{install, Tag, GranteeId} | Reqs]), installs := lists:sort([{Tag, GranteeId} | Installs])};
apply_action({Log, _Reason, _Detail}, Env, _Node, _Label, _Seen) when Log =:= refused; Log =:= dropped; Log =:= superseded ->
    Env;
apply_action({failed, _Key, _Pair, _Reason}, Env, _Node, _Label, _Seen) ->
    Env;
apply_action(Action, _Env, Node, Label, Seen) ->
    violation({unknown_action, Action}, Node, Label, Seen).

check_state(Core, Env, Node, Seen) ->
    Grants = erx_domain_mints:grants(Core),
    check_one_timer(Grants, Env, Node, Seen),
    check_current_pair(Grants, Env, Node, Seen),
    check_session_entries(Grants, Env, Node, Seen),
    check_system_served(Grants, Env, Node, Seen),
    check_tree_entries(Grants, Env, Node, Seen),
    check_honest_progress(Grants, Env, Node, Seen),
    is_map_key({system, data}, Grants) andalso check_grant_answer(Core, Env, Node, Seen).

%% Every domain id the model has issued, and the next, asked for the system domain's grant.
check_grant_answer(Core, #{next_id := NextId, armed := Armed} = Env, Node, Seen) ->
    Ready = ready_id(?S, Env),
    lists:foreach(fun(Id) ->
                          Answer = erx_domain_mints:settled({grant, data, Id}, [], Core),
                          Expected = case Answer of
                                         {ok, Facet} -> Id =:= Ready andalso Facet =:= held(Id);
                                         _ when is_integer(Ready), Id < Ready -> Answer =:= {error, ended};
                                         wait -> not (Id =:= Ready andalso Armed =:= []);
                                         {error, ended} -> Id =/= Ready;
                                         {error, _FailedOrUnprovided} -> Id =:= Ready
                                     end,
                          Expected orelse violation(grant_answer, Node, state, Seen)
                  end, lists:seq(5, NextId)).

check_one_timer(Grants, #{armed := Armed}, Node, Seen) ->
    Pending = lists:sort([Tag || {Step, _, Tag} <- maps:values(Grants), Step =/= installed, Step =/= failed] ++
                         [Tag || {installing, _, Tag, _} <- maps:values(Grants)]),
    Pending =:= Armed orelse violation(one_timer, Node, state, Seen).

check_current_pair(Grants, Env, Node, Seen) ->
    maps:foreach(fun(_Key, idle) -> ok;
                    (Key, {installed, Pair, Facet}) ->
                         (Pair =:= current_pair(Key, Env) andalso Facet =:= installed_facet(Key, Pair))
                             orelse violation(current_pair, Node, state, Seen);
                    (Key, Grant) ->
                         element(2, Grant) =:= current_pair(Key, Env) orelse violation(current_pair, Node, state, Seen)
                 end, Grants).

%% A session holds a grant exactly while it is reachable or ready and its rows name the
%% grant: an app's session whose rows leave data out never holds data, though its
%% template does.
check_session_entries(Grants, #{sessions := Sessions}, Node, Seen) ->
    Held = lists:sort([Id || {{session, Id}, data} := _ <- Grants]),
    Held =:= lists:sort([Id || Id := Life <- Sessions, Life =/= running, rows(Id) =/= []])
        orelse violation(session_entries, Node, state, Seen).

%% A grant of start, which the system domain serves, is never an operation: it is idle or
%% installed from its grantee's report; and with system_served, G, where it is a row of
%% the run, holds its record from the start and a session exactly while it is reachable
%% or ready, whatever its rows of other servers.
check_system_served(Grants, #{rows := Rows, sessions := Sessions, system_served := Served}, Node, Seen) ->
    lists:all(fun(Grant) -> Grant =:= idle orelse element(1, Grant) =:= installed end,
              [Grant || {_, start} := Grant <- Grants])
        orelse violation(system_delivery, Node, state, Seen),
    Holders = lists:sort([Grantee || {Grantee, start} := _ <- Grants]),
    Expected = case Served of
                   true -> lists:sort([?G || is_map_key(?G, Rows)] ++
                                          [{session, Id} || Id := Life <- Sessions, Life =/= running]);
                   false -> []
               end,
    Holders =:= Expected orelse violation(system_entries, Node, state, Seen).

check_honest_progress(Grants, #{msgs := Msgs, reqs := Reqs, honest := Honest} = Env, Node, Seen) ->
    Stuck = [Key || Key := Grant <- Grants, Grant =:= idle orelse element(1, Grant) =/= installed,
                    honest_server(Key, Env), not lists:member(none, tuple_to_list(current_pair(Key, Env)))],
    (Honest andalso Msgs =:= [] andalso Reqs =:= [] andalso Stuck =/= [])
        andalso violation(honest_progress, Node, state, Seen).

%% Whether grant Key's server reported honestly: S's ready incarnation for data; an app
%% tree's provider always, since a forged mint spends the hostile act.
honest_server({_Grantee, data}, Env) -> honest_report(?S, Env);
honest_server({_Grantee, {svc, _Name}}, _Env) -> true;
honest_server({_Grantee, start}, _Env) -> true.

%% The pair the model says grant Key should carry.
current_pair({system, data}, Env) -> {ready_id(?S, Env), 4};
current_pair({?G, data}, Env) -> {ready_id(?S, Env), grantee_id(?G, Env)};
current_pair({{session, Id}, data}, Env) -> {ready_id(?S, Env), grantee_session(Id, Env)};
current_pair({{session, Id}, {svc, ?DASH}}, Env) -> {provider_id(Env), grantee_session(Id, Env)};
current_pair({?G, start}, Env) -> {?ERX_SYSTEM_DOMAIN_ID, grantee_id(?G, Env)};
current_pair({{session, Id}, start}, Env) -> {?ERX_SYSTEM_DOMAIN_ID, grantee_session(Id, Env)}.

%% The facet an installed grant Key with Pair carries: its server's, with rw, or for an
%% app tree its commander's start rights.
installed_facet({{session, Id}, {svc, ?DASH}}, {ServerId, Id}) -> {address(ServerId), ?TREE, tree_rights(Id)};
installed_facet({_Grantee, start}, {_System, GranteeId}) -> system_facet(GranteeId);
installed_facet(_Key, {ServerId, _GranteeId}) -> held(ServerId).

%% A commander holds a grant of dash exactly while it is a grantee, from its agent
%% report, and some provider of dash has stood since its ready report, and never while
%% it is dash's provider itself, which serves the tree; a record a provider's end left
%% idle stays for the next.
check_tree_entries(Grants, #{sessions := Sessions} = Env, Node, Seen) ->
    Held = [Id || {{session, Id}, {svc, ?DASH}} := _ <- Grants],
    Provider = provider_id(Env),
    lists:all(fun(Id) -> is_commander(Id, Env) andalso Id =/= Provider end, Held)
        orelse violation(tree_entries, Node, state, Seen),
    Provider =:= none orelse
        lists:all(fun(Id) -> lists:member(Id, Held) end,
                  [Id || Id := _ <- Sessions, is_commander(Id, Env), Id =/= Provider])
        orelse violation(tree_entries, Node, state, Seen).

%% A session's part in app trees by its id: a provider of dash, a commander, or both.
tree_role(Id) when Id rem 3 =:= 0 -> provider;
tree_role(Id) when Id rem 3 =:= 1 -> commander;
tree_role(_Id) -> both.

tree_rights(Id) when Id rem 3 =:= 1 -> ro;
tree_rights(_Id) -> rw.

session_trees(Id, #{trees := true}) ->
    maps:merge(case tree_role(Id) of commander -> #{}; _ -> #{serves => ?DASH} end,
               case tree_role(Id) of provider -> #{}; _ -> #{commands => tree_rights(Id)} end);
session_trees(_Id, _Env) ->
    #{}.

is_commander(Id, #{trees := true} = Env) -> tree_role(Id) =/= provider andalso grantee_session(Id, Env) =:= Id;
is_commander(_Id, _Env) -> false.

provider_id(#{provider := Provider}) -> Provider.

%% The rows a session's report carries: a session whose id is a multiple of three is an
%% app's session that kept no row of its template, any other holds the template's data.
rows(Id) when Id rem 3 =:= 0 -> [];
rows(_Id) -> ?ROWS.

%% A session with an odd id is its display's session: its report marks data.
mark(Id) when Id rem 2 =:= 1 -> {display, data};
mark(_Id) -> none.

%% The limits a mint for GranteeId must carry: the row's, with session => true for a
%% session whose report marked data.
session_limits(GranteeId, #{sessions := Sessions}) ->
    case is_map_key(GranteeId, Sessions) andalso mark(GranteeId) =/= none of
        true -> ?MARKED_LIMITS;
        false -> ?LIMITS
    end.

%% A grantee from its agent report (docs/design-startup.md): a configured row's
%% incarnation and a session are grantees once reachable, ready or not.
is_grantee(4, _Env) -> true;
is_grantee(Id, Env) -> Id =:= grantee_id(?G, Env) orelse Id =:= grantee_session(Id, Env).

grantee_session(Id, #{sessions := Sessions}) ->
    case Sessions of
        #{Id := running} -> none;
        #{Id := _Reachable} -> Id;
        #{} -> none
    end.

%% Every move the model allows from Env: {Label, Event | none, Env1}.
moves(Env) ->
    lists:append([row_moves(Env), session_moves(Env), message_moves(Env), request_moves(Env), deadline_moves(Env), third_moves(Env)]).

row_moves(#{rows := Rows} = Env) ->
    lists:append([row_moves(Row, Live, Env) || Row := Live <- Rows]).

row_moves(Row, {Started, none}, #{next_id := Id, incarnations := Most} = Env) ->
    [{{start, Row, Id}, none, set_row(Row, {Started + 1, {running, Id, true}}, Env#{next_id := Id + 1})}
     || Started < Most];
row_moves(Row, {Started, {running, Id, Honest}}, Env) ->
    [{{agent, Row, Id}, {reachable, Row, Id, node_of(Id)},
      system_installed(Row, Id, set_row(Row, {Started, {reachable, Id, Honest}}, Env))}]
        ++ end_move(Row, Started, Id, Env);
row_moves(Row, {Started, {reachable, Id, _}}, Env) ->
    [{{report, Row, Id, Kind}, none,
      spend(Kind, set_row(Row, {Started, {reported, Id, Kind =:= honest}},
                          send(ready(Row, Id, provides(Row, Id, Kind)), Env)))}
     || Kind <- report_kinds(Row, Env)] ++ end_move(Row, Started, Id, Env);
row_moves(Row, {Started, {_Phase, Id, _}}, Env) ->
    end_move(Row, Started, Id, Env).

end_move(?T, _Started, _Id, _Env) ->
    [];
end_move(Row, Started, Id, #{reqs := Reqs} = Env) ->
    %% A dead party answers nothing: its requests go.
    Live = [Req || Req <- Reqs, party(Req) =/= Id],
    [{{'end', Row, Id}, {ended, Row, Id}, set_row(Row, {Started, none}, Env#{reqs := Live})}].

report_kinds(?S, #{hostile := 1}) -> [honest, third_mint, forged_mint];
report_kinds(_Row, _Env) -> [honest].

provides(?S, Id, honest) -> #{data => mint(Id)};
provides(?S, _Id, third_mint) -> #{data => mint(?THIRD)};
provides(?S, Id, forged_mint) -> #{data => pid(node_of(?THIRD), Id, 1)};
provides(?G, _Id, honest) -> #{};
provides(?T, Id, honest) -> #{data => mint(Id)}.

%% A session started with the next id while starts are left; a running session's agent
%% reporting, then its ready report, each of which the core hears at once; any session ending, its requests
%% gone with it.
session_moves(#{sessions := Sessions, session_starts := Left, next_id := Next, reqs := Reqs} = Env) ->
    [{{session_start, Id}, none, Env#{sessions := Sessions#{Id => running}, session_starts := Left - 1, next_id := Id + 1}}
     || Left > 0, Id <- session_ids(Next, Env)] ++
    [{{session_agent, S}, {session_reachable, rows(S) ++ system_rows(Env), S, node_of(S), mark(S), session_trees(S, Env)},
      system_installed({session, S}, S, Env#{sessions := Sessions#{S := reachable}})}
     || S := running <- Sessions] ++
    lists:append([session_reports(S, Env#{sessions := Sessions#{S := ready}}) || S := reachable <- Sessions]) ++
    [{{session_end, S}, {session_ended, S},
      Env#{sessions := maps:remove(S, Sessions), reqs := [Req || Req <- Reqs, party(Req) =/= S],
           provider := case provider_id(Env) of S -> none; Other -> Other end}}
     || S := _ <- Sessions].

%% Session S's ready reports: with app trees, a session that serves dash provides its
%% own mint and becomes dash's provider, or, while the hostile act is left, a mint of
%% another node, which is refused and leaves the provider as it was.
session_reports(S, #{trees := true} = Env) when S rem 3 =/= 1 ->
    [{{session_report, S}, session_ready(S, #{svc => mint(S)}, Env), Env#{provider := S}} |
     [{{session_report, S, forged}, session_ready(S, #{svc => forged(S)}, Env), spend(hostile, Env)} || hostile(Env)]];
session_reports(S, Env) ->
    [{{session_report, S}, session_ready(S, #{}, Env), Env}].

session_ready(S, Provides, Env) -> {session_ready, S, node_of(S), session_trees(S, Env), Provides}.

%% The ids a session may start with: the next, or with app trees, where no row starts,
%% also either of the two after it, as if another domain had taken them, so two sessions
%% take any two of the three parts tree_role/1 gives.
session_ids(Next, #{trees := true}) -> [Next, Next + 1, Next + 2];
session_ids(Next, _Env) -> [Next].

%% Each message in flight delivered, once, or once and kept for a duplicate.
message_moves(#{msgs := Msgs, dup := Dup} = Env) ->
    lists:append([deliver(Msg, Env#{msgs := Msgs -- [Msg]}) ++
                      [{{duplicate, Msg}, Msg, Env#{dup := 0}} || Dup =:= 1, element(1, Msg) =/= ready]
                  || Msg <- lists:usort(Msgs)]).

deliver({ready, Row, Id, _, _} = Msg, #{rows := Rows} = Env) ->
    Delivered = case maps:get(Row, Rows) of
                    {Started, {reported, Id, Honest}} -> set_row(Row, {Started, {ready, Id, Honest}}, Env);
                    _Stale -> Env
                end,
    [{{deliver, Msg}, Msg, Delivered}];
deliver(Msg, Env) ->
    [{{deliver, Msg}, Msg, Env}].

request_moves(#{reqs := Reqs} = Env) ->
    lists:append([answers(Req, Env#{reqs := Reqs -- [Req]}) || Req <- lists:usort(Reqs)]).

answers({introduce, Tag}, #{introduced := Introduced, armed := Armed} = Env) ->
    Kept = case lists:member(Tag, Armed) of
               true -> lists:sort([Tag | Introduced]);
               false -> Introduced
           end,
    [{{introduced, Tag}, {introduced, Tag, ok}, Env#{introduced := Kept}} |
     [{{introduce_refused, Tag}, {introduced, Tag, {error, elimit}}, spend(hostile, Env)} || hostile(Env)]];
answers({mint, Tag, ServerId}, Env) ->
    Replies = [{honest, reply(ServerId)}] ++
        [{Kind, Reply} || hostile(Env), {Kind, Reply} <- [{third_facet, reply(?THIRD)},
                                                          {forged_facet, {ok, {forged(ServerId), 1}, ?TREE}},
                                                          {refused, {error, enospc}}]],
    [{{answer, Tag, Kind}, none, spend(Kind, send({minted, ServerId, Tag, Reply}, Env))} || {Kind, Reply} <- Replies];
answers({install, Tag, GranteeId}, Env) ->
    [{{acknowledge, Tag}, none, send({installed, GranteeId, Tag}, Env)}].

deadline_moves(#{armed := Armed} = Env) ->
    [{{deadline, Tag}, {deadline, Tag}, (retire(Tag, Env))#{honest := false}} || Tag <- Armed].

%% Tag's operation is over: its deadline is gone, and so is what the model kept of its
%% introduction and installs, which a check reads only for an armed tag. A step the core
%% took for a retired tag finds neither, so forgetting them makes the model no laxer, and
%% runs that differ only in a finished operation's history become one state.
retire(Tag, #{armed := Armed, introduced := Introduced, installs := Installs} = Env) ->
    Env#{armed := Armed -- [Tag], introduced := Introduced -- [Tag],
         installs := [Install || {Installed, _} = Install <- Installs, Installed =/= Tag]}.

%% Any domain the model started, or 99, answers any tag issued so far, as a mint
%% with a facet of its own or as a grantee.
third_moves(#{tags := Tags, next_id := NextId} = Env) ->
    [{{third, Event}, Event, spend(hostile, Env)}
     || hostile(Env), Domain <- [?THIRD, 50 | lists:seq(5, NextId - 1)], Tag <- lists:seq(1, Tags),
        Event <- [{minted, Domain, Tag, reply(Domain)}, {installed, Domain, Tag}]].

hostile(#{hostile := Left}) -> Left =:= 1.

spend(honest, Env) -> Env;
spend(_Hostile, Env) -> Env#{hostile := 0, honest := false}.

send(Msg, #{msgs := Msgs} = Env) -> Env#{msgs := lists:sort([Msg | Msgs])}.

%% With system_served, the report of start's facet the facets answer installed in
%% grantee Grantee's incarnation Id, which erx_domain_srv makes at the agent report; the
%% grantees of data alone hold no grant of start.
system_installed(Grantee, Id, #{system_served := true} = Env) when Grantee =:= ?G; element(1, Grantee) =:= session ->
    send({system_installed, Grantee, Id, #{start => system_facet(Id)}}, Env);
system_installed(_Grantee, _Id, Env) ->
    Env.

%% A session's row of start, with system_served.
system_rows(#{system_served := true}) -> [{start, system, ?LIMITS}];
system_rows(_Env) -> [].

%% The facet of start the system domain installs in domain Id.
system_facet(Id) -> pid(node(), Id, 3).

set_row(Row, Live, #{rows := Rows} = Env) -> Env#{rows := Rows#{Row := Live}}.

party({introduce, _Tag}) -> none;
party({mint, _Tag, ServerId}) -> ServerId;
party({install, _Tag, GranteeId}) -> GranteeId.

ready_id(Row, #{rows := Rows}) ->
    case maps:get(Row, Rows, {0, none}) of
        {_, {ready, Id, _}} -> Id;
        _ -> none
    end.

grantee_id(Row, #{rows := Rows}) ->
    case maps:get(Row, Rows, {0, none}) of
        {_, {Phase, Id, _}} when Phase =/= running -> Id;
        _ -> none
    end.

honest_report(Row, #{rows := Rows}) ->
    case maps:get(Row, Rows) of
        {_, {ready, _, Honest}} -> Honest;
        _ -> false
    end.

%% The violated property and the moves that led to it, from the start.
violation(Property, Node, Label, Seen) ->
    error({Property, lists:reverse([Label | trace(Node, Seen)])}).

trace(Node, Seen) ->
    case maps:get(Node, Seen) of
        root -> [];
        {Parent, Label} -> [Label | trace(Parent, Seen)]
    end.

%% A session's lines (docs/design-system.md, "A session's lines"): session 9 provides
%% web_line and tty_line; the web domain, configured row ?G, is incarnation 6; the
%% opening is a process of the system domain.
-define(SESSION, 9).
-define(PEER, 6).
-define(OPENING, pid(node_of(4), 4, 7)).

%% The session's two reports, its agent's and its ready report naming Provides.
line_ready(Provides) ->
    [{session_reachable, [], ?SESSION, node_of(?SESSION), none, #{}}, {session_ready, ?SESSION, node_of(?SESSION), #{}, Provides}].

line_mints() -> #{web_line => mint(?SESSION), tty_line => pid(node_of(?SESSION), ?SESSION, 3)}.

line_request(Asker) -> {line, Asker, web_line, ?SESSION, ?PEER, ?OPENING}.

%% The web line's mint request carries ?ERX_LINES's quantities and the opening.
line_limits() -> (maps:get(web_line, ?ERX_LINES))#{opening => ?OPENING}.

lines_started() ->
    {_, State} = run([ready(?G, ?PEER, #{}) | line_ready(line_mints())], new()),
    State.

answers(Actions) -> [Reply || {answer, asker, Reply} <- lists:append(Actions)].

line_mints_and_answers_test() ->
    {Actions, _} = run([line_request(asker), {introduced, 1, ok}, {minted, ?SESSION, 1, {ok, facet(?SESSION)}}],
                       lines_started()),
    ?assertEqual([[{arm, 1, 10000}, {introduce, 1, ?SESSION, ?PEER}],
                  [{mint, 1, mint(?SESSION), web_line, ?PEER, line_limits()}],
                  [{disarm, 1}, {answer, asker, {ok, facet(?SESSION)}}]], Actions).

%% The session providers: a pid of another node refuses its entry alone, a name outside
%% ?ERX_LINES the map whole, and a refused line answers no_line.
session_line_providers_test() ->
    Foreign = (line_mints())#{tty_line := forged(?SESSION)},
    {[_, _, Refused], One} = run([ready(?G, ?PEER, #{}) | line_ready(Foreign)], new()),
    ?assertEqual([{refused, foreign_mint, {session, ?SESSION, tty_line}}], Refused),
    {[_, _, NoPid], _} = run([ready(?G, ?PEER, #{}) | line_ready((line_mints())#{tty_line := not_a_pid})], new()),
    ?assertEqual([{refused, not_a_pid, {session, ?SESSION, tty_line}}], NoPid),
    ?assertMatch({[[{arm, 1, _}, _]], _}, run([line_request(asker)], One)),
    ?assertEqual([{error, no_line}],
                 answers(element(1, run([{line, asker, tty_line, ?SESSION, ?PEER, ?OPENING}], One)))),
    {[_, _, Whole], None} = run([ready(?G, ?PEER, #{}) | line_ready((line_mints())#{data => mint(?SESSION)})], new()),
    ?assertEqual([{refused, undeclared, {session, ?SESSION}}], Whole),
    ?assertEqual([{error, no_line}], answers(element(1, run([line_request(asker)], None)))),
    ?assertEqual([{error, no_line}],
                 answers(element(1, run([{line, asker, data, ?SESSION, ?PEER, ?OPENING}], lines_started())))).

%% A second request while one is pending answers busy and sends no second mint request.
line_peer_not_live_test() ->
    {Actions, State} = run([{ended, ?G, ?PEER}, line_request(asker), {line, asker, web_line, ?SESSION, 55, ?OPENING}],
                           lines_started()),
    ?assertEqual([{error, ended}, {error, ended}], answers(Actions)),
    ?assertEqual(#{}, maps:get(line_ops, State)).

line_busy_test() ->
    {Actions, _} = run([line_request(first), line_request(second), {introduced, 1, ok}], lines_started()),
    ?assertEqual([[{answer, second, {error, busy}}],
                  [{mint, 1, mint(?SESSION), web_line, ?PEER, line_limits()}]], tl(Actions)).

%% Replies: another domain's or another tag's are dropped and counted; the session's
%% naming a pid of another node or domain, or of another shape, answers refused at once.
line_replies_test() ->
    {_, Minting} = run([line_request(asker), {introduced, 1, ok}], lines_started()),
    ?assertMatch({_, [{dropped, wrong_domain, {minted, ?PEER}}]},
                 erx_domain_mints:step({minted, ?PEER, 1, {ok, facet(?PEER)}}, Minting)),
    ?assertMatch({_, [{dropped, unknown_tag, {minted, ?SESSION}}]},
                 erx_domain_mints:step({minted, ?SESSION, 2, {ok, facet(?SESSION)}}, Minting)),
    [?assertEqual({error, refused}, lists:last(answers([element(2, erx_domain_mints:step({minted, ?SESSION, 1, Reply},
                                                                                           Minting))])))
     || Reply <- [{ok, forged(?SESSION)}, {ok, facet(?PEER)}, {error, refused}, ok, {ok, self()}]].

%% Every order of the events that can follow a request: the introduction, the mint
%% reply, the session's end, the peer's end and the deadline. Whatever the order, the
%% asker is answered exactly once, by the first event that settles the operation, a
%% late or second event answers nothing, and no operation is left.
line_event_orders_test() ->
    Events = [{introduced, 1, ok}, {minted, ?SESSION, 1, {ok, facet(?SESSION)}}, {session_ended, ?SESSION},
              {ended, ?G, ?PEER}, {deadline, 1}],
    [begin
         {Actions, State} = run([line_request(asker) | Order], lines_started()),
         Answers = answers(Actions),
         ?assertEqual({Order, [expected_answer(Order)]}, {Order, Answers}),
         ?assertEqual({Order, #{}}, {Order, maps:get(line_ops, State)})
     end || Order <- permutations(Events)].

%% The answer of the first event in Order that settles the operation: a mint reply counts
%% only once the introduction is done.
expected_answer([{introduced, 1, ok} | Rest]) -> after_introduction(Rest);
expected_answer([{minted, _, _, _} | Rest]) -> expected_answer(Rest);
expected_answer([Event | _]) -> ending_answer(Event).

after_introduction([{minted, _, _, Reply} | _]) -> Reply;
after_introduction([Event | _]) -> ending_answer(Event).

ending_answer({session_ended, _}) -> {error, no_line};
ending_answer({ended, _, _}) -> {error, ended};
ending_answer({deadline, _}) -> {error, unavailable}.

permutations([]) -> [[]];
permutations(List) -> [[X | Rest] || X <- List, Rest <- permutations(List -- [X])].

%% A drive window row's grant (docs/design-system.md, "A drive window as a grant"): its
%% record's service is drive, which its serving row's ready report provides a mint for
%% and the mint request names, and its installed name {drive, N}, which keys it and names
%% the facet in the grantee's registry, so one mint serves the serving row's every drive,
%% each minted with drive => N and the interface's limits, and installed with the drive
%% interface's number, which no service row of the manifest states.
drive_config() ->
    #{services => [{?S, data}], grants => [], drives => [{?S, ?G, 0}, {?S, ?G, 1}], interfaces => ?INTERFACES,
      owner => fun ?MODULE:owner/1, deadline => 10000}.

a_drive_grant_mints_under_its_service_and_installs_under_its_number_test() ->
    {Actions, State} = run([ready(?S, 5, #{drive => mint(5)}), ready(?G, 6, #{}),
                            {introduced, 1, ok}, {introduced, 2, ok}],
                           erx_domain_mints:new(drive_config())),
    Mints = [Mint || Step <- Actions, {mint, _, _, _, _, _} = Mint <- Step],
    Window = maps:get(drive, ?ERX_DRIVE_GRANTS),
    ?assertEqual([{mint, 1, mint(5), drive, 6, Window#{drive => 0}},
                  {mint, 2, mint(5), drive, 6, Window#{drive => 1}}], Mints),
    ?assertEqual([window], maps:get(operations, Window)),
    ?assertEqual(9, maps:get(in_flight, Window)),
    {Installs, _} = run([{minted, 5, 2, {ok, facet(5)}}], State),
    ?assertEqual([[{install, 2, 6, {drive, 1}, ?ERX_SERVICE_DRIVE, facet(5)}]], Installs).

%% Only a row with drives declares drive: a ready report of any other row that names it
%% is refused as a name no row declares, and no drive grant follows that row.
a_drive_mint_from_a_row_without_drives_is_refused_test() ->
    {[Actions | _], State} = run([ready(?T, 7, #{drive => mint(7)}), ready(?G, 6, #{})],
                                 erx_domain_mints:new((drive_config())#{services := [{?S, data}, {?T, other}]})),
    ?assertMatch([{refused, undeclared, _}], [A || {refused, _, _} = A <- Actions]),
    ?assertEqual([idle, idle], [G || _ := G <- maps:with([{?G, {drive, 0}}, {?G, {drive, 1}}],
                                                                       erx_domain_mints:grants(State))]).

%% A drive's grant follows its pair as a facet row's does: the grantee's restart mints it
%% again under the same service and number.
a_drive_grant_is_minted_again_for_a_new_grantee_test() ->
    Config = (drive_config())#{drives := [{?S, ?G, 3}]},
    {_, State} = run([ready(?S, 5, #{drive => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok},
                      {minted, 5, 1, {ok, facet(5)}}, {installed, 6, 1}], erx_domain_mints:new(Config)),
    {Actions, _} = run([{ended, ?G, 6}, ready(?G, 8, #{}), {introduced, 2, ok}], State),
    ?assertMatch([{mint, 2, _, drive, 8, #{drive := 3}}], [M || Step <- Actions, {mint, _, _, _, _, _} = M <- Step]).

%% A drive grant names no service of its grantee's: the media domain learns its drives from
%% its registry, so granted_services/2 and granted_names/2 list only the grants installed
%% under their service's name, and the domain service finds every listed one's interface.
a_drive_grant_is_no_granted_service_test() ->
    State = erx_domain_mints:new((drive_config())#{grants := [{?G, data, ?S, ?LIMITS}]}),
    ?assertEqual([{data, ?S}], erx_domain_mints:granted_services(?G, State)),
    ?assertEqual([data], erx_domain_mints:granted_names(?G, State)).

%% S1 = 5 ready, G1 = 6 ready: drive 3's grant installed as {drive, 3}, minted by 5's mint.
drive_installed() ->
    {_, State} = run([ready(?S, 5, #{drive => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok},
                      {minted, 5, 1, {ok, facet(5)}}, {installed, 6, 1}],
                     erx_domain_mints:new((drive_config())#{drives := [{?S, ?G, 3}]})),
    ?assertMatch(#{{?G, {drive, 3}} := {installed, {5, 6}, _}}, erx_domain_mints:grants(State)),
    State.

%% The serving domain's restart (docs/design-drives.md, "Restarts need nothing new"): its
%% end leaves the grant waiting, and its next incarnation's ready report mints it again
%% for the grantee's same incarnation, from the new mint, under the same number.
a_drive_grant_is_minted_again_for_a_new_server_test() ->
    {_, Ended} = run([{ended, ?S, 5}], drive_installed()),
    ?assertNotMatch(#{{?G, {drive, 3}} := {installed, _, _}}, erx_domain_mints:grants(Ended)),
    {Actions, State} = run([ready(?S, 9, #{drive => mint(9)}), {introduced, 2, ok}, {minted, 9, 2, {ok, facet(9)}}],
                           Ended),
    Mint = mint(9),
    Facet = facet(9),
    ?assertMatch([{mint, 2, Mint, drive, 6, #{drive := 3}}], [M || Step <- Actions, {mint, _, _, _, _, _} = M <- Step]),
    ?assertMatch([{install, 2, 6, {drive, 3}, ?ERX_SERVICE_DRIVE, Facet}], [I || Step <- Actions, {install, _, _, _, _, _} = I <- Step]),
    ?assertMatch(#{{?G, {drive, 3}} := {installing, {9, 6}, 2, Facet}}, erx_domain_mints:grants(State)).

%% A serving row's ready report that provides no drive mint mints nothing for its drives:
%% the grant is never installed, so the media domain lists no such drive.
a_serving_report_without_drive_mints_nothing_test() ->
    {Actions, State} = run([ready(?S, 5, #{}), ready(?G, 6, #{}), {introduced, 1, ok}],
                           erx_domain_mints:new((drive_config())#{drives := [{?S, ?G, 3}]})),
    ?assertEqual([], [M || Step <- Actions, {mint, _, _, _, _, _} = M <- Step]),
    ?assertNotMatch(#{{?G, {drive, 3}} := {installed, _, _}}, erx_domain_mints:grants(State)).

%% A hostile ready report cannot move a drive: while the serving row is ready, another
%% row's report that names a drive mint is refused, as undeclared from a row that serves
%% another service and as oversized from the grantee, which serves none, and the grant
%% stays the serving row's: the grantee's restart is introduced to the serving row again.
another_row_s_drive_mint_moves_no_drive_test() ->
    {_, Installed} = run([ready(?S, 5, #{drive => mint(5)}), ready(?G, 6, #{}), {introduced, 1, ok},
                          {minted, 5, 1, {ok, facet(5)}}, {installed, 6, 1}],
                         erx_domain_mints:new((drive_config())#{services := [{?S, data}, {?T, other}],
                                                                 drives := [{?S, ?G, 3}]})),
    {Actions, State} = run([ready(?T, 7, #{drive => mint(7)}), ready(?G, 8, #{drive => mint(8)})], Installed),
    ?assertMatch([{refused, undeclared, {?T, 7}}, {refused, oversized, {?G, 8, 1}}],
                 [A || Step <- Actions, {refused, _, _} = A <- Step]),
    ?assertEqual([], [M || Step <- Actions, {mint, _, _, _, _, _} = M <- Step]),
    ?assertMatch(#{{?G, {drive, 3}} := {introducing, {5, 8}, _}}, erx_domain_mints:grants(State)).

%% An app's tree (docs/design-app-trees.md, "Providing" and "Granting"): session 20 is
%% the app dash's, started for its row with a plan that serves svc; session 30's
%% template holds start read-only; the manifest's own svc service is start, which the
%% system domain serves, so no app may be named start (AT9).
-define(APP, 20).
-define(ADMIN, 30).

trees_new() ->
    Interfaces = maps:put({system, start}, ?ERX_SERVICE_SVC, ?INTERFACES),
    erx_domain_mints:new((config([?G]))#{interfaces => Interfaces}).

%% Session Id's agent and ready reports, with its part in app trees Trees.
app_ready(Id, Trees, Provides) ->
    [{session_reachable, [], Id, node_of(Id), none, Trees}, {session_ready, Id, node_of(Id), Trees, Provides}].

provider() -> app_ready(?APP, #{serves => ?DASH}, #{svc => mint(?APP)}).

tree_limits(Rights) -> (maps:get(svc, ?ERX_TREE_QUANTITIES))#{rights => Rights}.

tree_grant(State, Commander) -> maps:get({{session, Commander}, {svc, ?DASH}}, erx_domain_mints:grants(State)).

%% The provider's mint, asked for the commander with the interface's quantities and the
%% commander's start rights, and the tree installed under {svc, Name} with the svc
%% interface's number and those rights, whichever session reports first.
an_app_tree_is_granted_to_each_commander_test() ->
    Expected = [[{arm, 1, 10000}, {introduce, 1, ?APP, ?ADMIN}],
                [{mint, 1, mint(?APP), svc, ?ADMIN, tree_limits(ro)}],
                [{install, 1, ?ADMIN, {svc, ?DASH}, ?ERX_SERVICE_SVC, {address(?APP), ?DASH, ro}}],
                [{disarm, 1}]],
    Rest = [{introduced, 1, ok}, {minted, ?APP, 1, {ok, address(?APP), ?DASH}}, {installed, ?ADMIN, 1}],
    {[[], First | Steps], Installed} = run([provider(), app_ready(?ADMIN, #{commands => ro}, #{}) | Rest], trees_new()),
    ?assertEqual(Expected, [First | Steps]),
    ?assertEqual({installed, {?APP, ?ADMIN}, {address(?APP), ?DASH, ro}}, tree_grant(Installed, ?ADMIN)),
    %% An app's tree is no service's grant: it covers nothing.
    ?assertEqual([], erx_domain_mints:installed_services(?ADMIN, Installed)),
    {[[], Again | More], _} = run([app_ready(?ADMIN, #{commands => ro}, #{}), provider() | Rest], trees_new()),
    ?assertEqual(Expected, [Again | More]).

%% Only a session the service says serves a name may provide svc, never for a name the
%% manifest gives a service of the svc interface, and only with a mint it owns; each
%% refusal leaves the rest of the report standing and grants no commander anything.
a_tree_only_its_serving_session_provides_test() ->
    Lines = #{web_line => mint(?APP)},
    Cases = [{#{}, #{svc => mint(?APP)}, {refused, not_serving, {session, ?APP}}},
             {#{commands => rw}, #{svc => mint(?APP)}, {refused, not_serving, {session, ?APP}}},
             {#{serves => <<"start">>}, #{svc => mint(?APP)}, {refused, reserved_name, {session, ?APP}}},
             {#{serves => ?DASH}, #{svc => forged(?APP)}, {refused, foreign_mint, {session, ?APP, svc}}},
             {#{serves => ?DASH}, #{svc => not_a_pid}, {refused, not_a_pid, {session, ?APP, svc}}}],
    lists:foreach(
      fun({Trees, Provides, Refusal}) ->
              {[[], [Refused]], State} = run([app_ready(?ADMIN, #{commands => rw}, #{}),
                                              app_ready(?APP, Trees, maps:merge(Lines, Provides))], trees_new()),
              ?assertEqual(Refusal, Refused),
              ?assertEqual([], [Key || {{session, _}, {svc, _}} = Key <- maps:keys(erx_domain_mints:grants(State))]),
              ?assertMatch({[[{arm, 1, _}, {introduce, 1, ?APP, ?PEER}]], _},
                           run([{line, asker, web_line, ?APP, ?PEER, ?OPENING}],
                               element(2, run([ready(?G, ?PEER, #{})], State))))
      end, Cases).

%% A provider's end leaves its commander's grant idle, and the next session of the
%% app's row carries it on; a commander's end deletes its grants.
a_tree_follows_its_provider_and_ends_with_its_commander_test() ->
    Installed = [provider(), app_ready(?ADMIN, #{commands => rw}, #{}), {introduced, 1, ok},
                 {minted, ?APP, 1, {ok, address(?APP), ?DASH}}, {installed, ?ADMIN, 1}],
    {_, Ended} = run(Installed ++ [{session_ended, ?APP}], trees_new()),
    ?assertEqual(idle, tree_grant(Ended, ?ADMIN)),
    Next = ?APP + 1,
    {[[{arm, 2, 10000}, {introduce, 2, Next, ?ADMIN}]], _} =
        run([app_ready(Next, #{serves => ?DASH}, #{svc => mint(Next)})], Ended),
    {_, Installing} = run(Installed -- [{installed, ?ADMIN, 1}], trees_new()),
    {[[{disarm, 1}]], Gone} = run([{session_ended, ?ADMIN}], Installing),
    ?assertEqual(#{}, maps:filter(fun({{session, _}, {svc, _}}, _) -> true; (_, _) -> false end,
                                  erx_domain_mints:grants(Gone))).

%% A session that both provides and commands holds no grant of its own tree, which it
%% serves itself, and is granted each other app's tree: session 20 provides dash and
%% commands, so it is granted cal, which session 21 provides, and not dash; session
%% 21, which only provides, holds nothing.
a_provider_that_commands_holds_no_grant_of_its_own_tree_test() ->
    Cal = <<"cal">>,
    {_, State} = run([app_ready(?APP, #{serves => ?DASH, commands => rw}, #{svc => mint(?APP)}),
                      app_ready(?APP + 1, #{serves => Cal}, #{svc => mint(?APP + 1)})], trees_new()),
    ?assertEqual([{{session, ?APP}, {svc, Cal}}],
                 [Key || {{session, _}, {svc, _}} = Key <- maps:keys(erx_domain_mints:grants(State))]).

%% A second provider of a name while the first stands, which the domain service never
%% makes, replaces it and is logged as the first provider superseded: the commander's
%% grant moves to the newer provider, which is asked to mint it with the commander's
%% start rights, ro, as the older was.
a_newer_provider_replaces_the_older_and_is_logged_test() ->
    Newer = ?APP + 1,
    {Actions, State} = run([provider(), app_ready(?ADMIN, #{commands => ro}, #{}),
                            app_ready(Newer, #{serves => ?DASH}, #{svc => mint(Newer)})], trees_new()),
    ?assertEqual([{superseded, provider_replaced, {session, ?APP}}],
                 [A || {superseded, _, _} = A <- lists:last(Actions)]),
    {introducing, {Newer, ?ADMIN}, Tag} = tree_grant(State, ?ADMIN),
    {[Minted], _} = run([{introduced, Tag, ok}], State),
    ?assertEqual([{mint, Tag, mint(Newer), svc, ?ADMIN, tree_limits(ro)}], Minted).
