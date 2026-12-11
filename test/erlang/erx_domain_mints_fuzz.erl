%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Random sequences of events through erx_domain_mints, the domain service's pure core
%% for facets configured domains serve (docs/design-system.md, "Facets a configured
%% domain serves"), with two targets over the two untrusted inputs it reads:
%% * report: ready reports whose provides are any term a server could send: maps of
%%   declared, undeclared and malformed names to mints its incarnation owns, pids of
%%   another domain, pids with its creation and another domain's node, funs, {M, F, A},
%%   registered names and deep terms; maps larger than the row declares; no map at all;
%%   reports of stale incarnations and of a row that serves nothing;
%% * reply: mint replies and installation acknowledgements with the right and wrong
%%   tags (finished, never issued, not integers), from the server, the grantee and a
%%   third domain, naming facets the server owns, facets of a third domain and forged
%%   pids, trees that are no plain name, grant numbers that are no positive integer, a
%%   tree's reply without its grant, the reply shape of the other kind of service, or no
%%   {ok, Pid} at all; interleaved with ends, restarts and deadlines.
%% A shell here performs the core's actions as erx_domain_srv does: it arms and disarms
%% deadlines, answers an installation in the system domain at once, and feeds back
%% introductions, replies and deadlines later, in any order.
%%
%% Whatever arrives, the core never raises, and after every step:
%% * each grant's pair is the one an oracle computes from the reports so far: the
%%   server row's newest ready incarnation, if a mint it owns (node and creation) was
%%   accepted for the name, and the grantee's newest ready incarnation;
%% * a mint request goes only to the mint the oracle accepted for that incarnation;
%% * an installation names only a facet the pair's server owns, from that server's
%%   reply to the operation's tag, for the pair's grantee, with the interface the
%%   configuration gives the grant's service row;
%% * every pending operation has exactly one armed deadline, a tag is armed once, and
%%   only an armed tag is disarmed;
%% * every refusal and drop carries only atoms and integers, at most three of them;
%% * no mint carries the session mark: no session here marks a grant, and every facet
%%   row's limits name session, which the core strips, so each mint carries its row's
%%   other limits alone (docs/design-system.md, "Facets a configured domain serves"). No
%%   event here is a session's, so this covers row and system grants; erx_domain_mints_tests'
%%   explorer and session_mark_test cover a session's marked grant;
%% * G's grant of start, which the system domain serves, starts no operation: it is
%%   idle, or installed with the facet of the newest system_installed report for G's
%%   ready incarnation, the one the oracle holds. erx_domain_srv makes that report in
%%   the same step as the agent report, so it is never stale or repeated; the reports
%%   here are, some naming no facet, a deliberate superset of what it sends.
%% The seed comes from make check-fuzz.

-module(erx_domain_mints_fuzz).
-export([run/1, owner/1]).

-include("generated/erx_abi.hrl").

-define(CORE, erx_domain_mints).
-define(SEQUENCES, 20000).
-define(STEPS, 40).
%% Rows: S serves data and log, T serves other, G is a grantee, U serves nothing.
-define(S, 0).
-define(G, 1).
-define(T, 2).
-define(U, 7).
-define(SYSTEM, 4).
-define(THIRD, 99).
-define(DECLARED, #{?S => [data, log], ?T => [other]}).
%% Each service row's interface number, distinct, as the manifest would state them: data's
%% and other's served as trees (?ERX_TREE_SERVICES), log's as messages.
-define(INTERFACES, #{{?S, data} => 5, {?S, log} => 13, {?T, other} => 8}).
-define(GRANTS, [{?G, data, ?S}, {system, data, ?S}, {?G, other, ?T}, {system, log, ?S}, {?G, start, system}]).
%% Every grant's facet row limits, naming session, as no facet row may; and the limits
%% every mint must carry.
-define(ROW_LIMITS, #{max_request => 4096, session => true}).
-define(MINT_LIMITS, #{max_request => 4096}).

%% The shell's view of one sequence: the core; the oracle's rows, each {Id, ready, Node,
%% Accepted} or {Id, ended}; every id handed out, and by row; the tags armed now and ever; the
%% operations the shell owes an answer, by tag: introductions to feed back, mints asked
%% (server id, name) and installations sent (grantee id); the system domain's facets the
%% core must hold installed, by grant, each {GranteeId, Facet}; and a tally of what happened.
-record(shell, {core, rows = #{}, next_id = 10, ids = [], row_ids = #{}, armed = #{}, ever = #{},
                intros = #{}, mints = #{}, installs = #{}, delivered = #{}, tally = #{}}).

run([Target, Seed]) ->
    rand:seed(exsss, {16#d0, 16#4a, list_to_integer(Seed)}),
    Kind = list_to_existing_atom(Target),
    true = lists:member(Kind, [report, reply]),
    Tally = lists:foldl(fun(_, T) -> sequence(Kind, T) end, #{}, lists:seq(1, ?SEQUENCES)),
    io:format("fuzz: ~p sequences ok~n", [?SEQUENCES]),
    [io:format("~p: ~p~n", [Key, N]) || Key := N <- maps:iterator(Tally, ordered)],
    ok.

%% erx:owner/1 as the system domain reads it: the pid's creation.
owner(Pid) ->
    <<131, 88, 119, Length, _Node:Length/binary, _Number:32, _Serial:32, Creation:32>> = term_to_binary(Pid),
    Creation.

sequence(Kind, Tally) ->
    Config = #{services => [{Row, Name} || Row := Names <- ?DECLARED, Name <- Names],
               grants => [{Grantee, Name, Server, ?ROW_LIMITS} || {Grantee, Name, Server} <- ?GRANTS],
               interfaces => ?INTERFACES, owner => fun ?MODULE:owner/1, deadline => 10000},
    Shell = #shell{core = ?CORE:new(Config), tally = Tally},
    %% The reply target starts with every row ready and serving, so its steps reach
    %% minting and installing.
    Prologue = case Kind of
                   reply -> [fun(S) -> ready(Row, good, S) end || Row <- [?S, ?T, ?G]];
                   report -> []
               end,
    Steps = [fun(S) -> event(Kind, S) end || _ <- lists:seq(1, ?STEPS)],
    %% Any exception but a failed check, the core's or the shell's, fails the check
    %% that the core never raises.
    try lists:foldl(fun(Step, S) -> Step(S) end, Shell, Prologue ++ Steps) of
        #shell{tally = Done} -> Done
    catch
        error:{check_failed, _, _} = Failed -> error(Failed);
        Class:Reason -> fail(raised, {Class, Reason})
    end.

event(report, Shell) ->
    weighted([{6, fun(S) -> ready(pick([?S, ?S, ?T, ?G, ?U]), random, S) end},
              {1, fun ended/1}, {2, fun introduced/1}, {2, fun minted/1},
              {1, fun installed/1}, {1, fun deadline/1}, {1, fun system_installed/1}], Shell);
event(reply, Shell) ->
    weighted([{1, fun(S) -> ready(pick([?S, ?T, ?G]), good, S) end},
              {1, fun ended/1}, {3, fun introduced/1}, {6, fun minted/1},
              {4, fun installed/1}, {1, fun deadline/1}, {1, fun system_installed/1}], Shell).

%%% Events.

%% A ready report of Row: mostly a new incarnation, sometimes a stale or repeated one,
%% at its own node or, rarely, another's. The ids and the rows come from the domain
%% service's own records, which give an id to one row only.
ready(Row, Provides, #shell{next_id = Next, ids = Ids, rows = Rows, row_ids = RowIds} = Shell) ->
    Id = case {rand:uniform(6), maps:get(Row, RowIds, [])} of
             {1, [_ | _] = Own} -> pick(Own);
             _ -> Next
         end,
    Node = case rand:uniform(10) of
               1 -> node_of(pick([?THIRD | Ids ++ [Next + 1]]));
               _ -> node_of(Id)
           end,
    Report = provides(Provides, Row, Id, Node),
    Oracle = case Rows of
                 #{Row := Newest} when Id =< element(1, Newest) -> Rows;
                 #{} -> Rows#{Row => {Id, ready, Node, accepted(Row, Id, Node, Report)}}
             end,
    step({ready, Row, Id, Node, Report},
         Shell#shell{rows = Oracle, next_id = max(Next, Id + 1), ids = lists:usort([Id | Ids]),
                     row_ids = RowIds#{Row => lists:usort([Id | maps:get(Row, RowIds, [])])}}).

%% An end of a row's newest incarnation, mostly, or of an older one of the row.
ended(#shell{rows = Rows, row_ids = RowIds} = Shell) ->
    Row = pick([?S, ?T, ?G, ?U]),
    Id = case {Rows, rand:uniform(4), maps:get(Row, RowIds, [])} of
             {#{Row := Newest}, N, _} when N > 1 -> element(1, Newest);
             {_, _, [_ | _] = Own} -> pick(Own);
             _ -> Shell#shell.next_id
         end,
    Next = max(Shell#shell.next_id, Id + 1),
    Oracle = case Rows of
                 #{Row := Newest2} when Id < element(1, Newest2) -> Rows;
                 #{} -> Rows#{Row => {Id, ended}}
             end,
    step({ended, Row, Id}, Shell#shell{rows = Oracle, next_id = Next,
                                       row_ids = (Shell#shell.row_ids)#{Row => lists:usort([Id | maps:get(Row, Shell#shell.row_ids, [])])}}).

%% An introduction the shell started, settled, or one of a tag it never started.
introduced(#shell{intros = Intros} = Shell) ->
    Result = pick([ok, ok, ok, {error, refused}, {error, noconnection}]),
    case maps:keys(Intros) of
        [] -> step({introduced, random_tag(Shell), Result}, Shell);
        Tags ->
            Tag = pick(Tags),
            step({introduced, Tag, Result}, Shell#shell{intros = maps:remove(Tag, Intros)})
    end.

%% A mint's reply: to a request the shell sent, from its server, mostly with a facet the
%% server owns; or from the wrong domain, with the wrong tag, or with a facet of a
%% third domain, a forged pid, a tree that is no plain name, a grant number that is no
%% positive integer, a tree reply with a bare pid, the other kind of service's reply or no
%% {ok, Pid}.
minted(#shell{mints = Mints, ids = Ids} = Shell) ->
    {Origin, Tag, Facet, Name} =
        case maps:to_list(Mints) of
            [] -> {pick([?THIRD | Ids]), random_tag(Shell), pid(node_of(?THIRD), ?THIRD, 2), pick([data, log])};
            Asked ->
                {T, {ServerId, Service}} = pick(Asked),
                case rand:uniform(8) of
                    1 -> {pick([?THIRD, ?SYSTEM | Ids]), T, pid(node_of(ServerId), ServerId, 2), Service};
                    2 -> {ServerId, random_tag(Shell), pid(node_of(ServerId), ServerId, 2), Service};
                    _ -> {ServerId, T, pick([pid(node_of(ServerId), ServerId, 2), pid(node_of(ServerId), ServerId, 2),
                                             pid(node_of(?THIRD), ?THIRD, 2), pid(node_of(?THIRD), ServerId, 2),
                                             pid(node_of(ServerId), ?THIRD, 2)]), Service}
                end
        end,
    Reply = case rand:uniform(6) of
                1 -> random_term();
                2 -> pick([refused, {error, busy}, {ok, self()}, {ok, Facet, extra}, ok, {ok, fun() -> Facet end},
                           {ok, {Facet, 1}, <<"../x">>}, {ok, {Facet, 1}, <<"a/b">>}, {ok, Facet},
                           {ok, {Facet, 1}, <<"t">>}, {ok, {Facet, 9}, <<"data">>}, {ok, Facet, <<"data">>},
                           {ok, {Facet, 0}, <<"data">>}, {ok, {Facet, -1}, <<"data">>},
                           {ok, {Facet, 1.0}, <<"data">>}, {ok, {Facet}, <<"data">>}, {ok, {Facet, 1}}]);
                _ -> honest_reply(Name, Facet)
            end,
    step({minted, Origin, Tag, Reply}, Shell#shell{mints = maps:remove(Tag, Mints)}).

%% An installation's acknowledgement: from the grantee the shell sent it to, mostly.
installed(#shell{installs = Installs, ids = Ids} = Shell) ->
    {Origin, Tag} = case maps:to_list(Installs) of
                        [] -> {pick([?THIRD | Ids]), random_tag(Shell)};
                        Sent ->
                            {T, GranteeId} = pick(Sent),
                            case rand:uniform(5) of
                                1 -> {pick([?THIRD, ?SYSTEM | Ids]), T};
                                2 -> {GranteeId, random_tag(Shell)};
                                _ -> {GranteeId, T}
                            end
                    end,
    step({installed, Origin, Tag}, Shell#shell{installs = maps:remove(Tag, Installs)}).

%% The report of the system domain's facets an answer installed in G: for its newest
%% incarnation mostly, else an older one or an id never handed out, naming start's facet
%% or none, as an answer that left the service out. The core holds the facet only for the
%% incarnation the oracle holds ready.
system_installed(#shell{rows = Rows, row_ids = RowIds, next_id = Next, delivered = Delivered} = Shell) ->
    Id = case {Rows, rand:uniform(4)} of
             {#{?G := {Newest, ready, _, _}}, N} when N > 1 -> Newest;
             _ -> pick([Next | maps:get(?G, RowIds, [])])
         end,
    Facets = pick([#{start => pid(node(), Id, rand:uniform(3))}, #{}]),
    Current = case Rows of
                  #{?G := {Id, ready, _, _}} -> true;
                  #{} -> false
              end,
    Kept = case Facets of
               #{start := Facet} when Current -> Delivered#{{?G, start} => {Id, Facet}};
               #{} -> Delivered
           end,
    step({system_installed, ?G, Id, Facets}, Shell#shell{delivered = Kept}).

%% An armed deadline firing: erx_domain_srv forgets the timer before it feeds the event.
deadline(#shell{armed = Armed} = Shell) ->
    case maps:keys(Armed) of
        [] -> Shell;
        Tags ->
            Tag = pick(Tags),
            step({deadline, Tag}, Shell#shell{armed = maps:remove(Tag, Armed)})
    end.

%%% The step, the shell's effects and the checks.

step(Event, #shell{core = Core, tally = Tally} = Shell) ->
    {Next, Actions} = ?CORE:step(Event, Core),
    progressed(Event, ?CORE:grants(Core), Actions, ?CORE:grants(Next), Shell),
    After = lists:foldl(fun(Action, S) -> act(Action, Event, Next, S) end,
                        Shell#shell{core = Next, tally = Tally#{element(1, Event) => maps:get(element(1, Event), Tally, 0) + 1}},
                        Actions),
    checked(After).

act({arm, Tag, _Ms}, _Event, _Core, #shell{armed = Armed, ever = Ever} = Shell) ->
    is_map_key(Tag, Ever) andalso fail(tag_armed_twice, Tag),
    Shell#shell{armed = Armed#{Tag => true}, ever = Ever#{Tag => true}};
act({disarm, Tag}, _Event, _Core, #shell{armed = Armed} = Shell) ->
    is_map_key(Tag, Armed) orelse fail(disarmed_unarmed_tag, Tag),
    Shell#shell{armed = maps:remove(Tag, Armed)};
act({introduce, Tag, ServerId, GranteeId}, _Event, Core, #shell{intros = Intros} = Shell) ->
    {Key, {introducing, {ServerId, GranteeId}, Tag}} = pending(Tag, Core),
    element(1, Key) =/= system orelse fail(introduced_system, Tag),
    Shell#shell{intros = Intros#{Tag => true}};
act({mint, Tag, Mint, Name, GranteeId, Limits}, _Event, Core, #shell{mints = Mints} = Shell) ->
    Limits =:= ?MINT_LIMITS orelse fail(session_mark, Tag),
    {{_, Name} = Key, {minting, {ServerId, GranteeId}, Tag}} = pending(Tag, Core),
    {Server, _} = grant_of(Key),
    case Shell#shell.rows of
        #{Server := {ServerId, ready, _, #{Name := Mint}}} -> ok;
        #{} -> fail(mint_not_accepted, {Server, ServerId, Name})
    end,
    Shell#shell{mints = Mints#{Tag => {ServerId, Name}}};
act({install, Tag, GranteeId, Name, Interface, Facet}, Event, Core, Shell) ->
    {{_, Name} = Key, {installing, {ServerId, GranteeId}, Tag, Facet}} = pending(Tag, Core),
    {Server, _} = grant_of(Key),
    #{Server := {ServerId, ready, Node, _}} = Shell#shell.rows,
    %% A tree service's facet carries the grant and the plain name its server's reply gave
    %% and the rights of its row, rw since no facet row of the model states rights; any
    %% other's is the pid.
    {Pid, Reply} = case Facet of
                       {{P, No} = Grant, Tree, Rights} ->
                           (is_integer(No) andalso No > 0) orelse fail(install_of_unnumbered_grant, Tag),
                           (is_tree(Name) andalso erx_9p_grammar:is_name(Tree))
                               orelse fail(install_of_unnamed_tree, Tag),
                           Rights =:= rw orelse fail(install_with_other_rights, Tag),
                           {P, {ok, Grant, Tree}};
                       P ->
                           is_tree(Name) andalso fail(install_without_tree, Tag),
                           {P, {ok, P}}
                   end,
    Event =:= {minted, ServerId, Tag, Reply} orelse fail(install_without_reply, Tag),
    (is_pid(Pid) andalso node(Pid) =:= Node andalso owner(Pid) =:= ServerId)
        orelse fail(install_of_foreign_facet, Tag),
    Interface =:= map_get({Server, Name}, ?INTERFACES) orelse fail(install_of_another_interface, Tag),
    case GranteeId of
        %% erx_domain_srv installs in the system domain's own registry and feeds the
        %% acknowledgement back at once.
        ?SYSTEM -> step({installed, ?SYSTEM, Tag}, Shell);
        _ -> Shell#shell{installs = (Shell#shell.installs)#{Tag => GranteeId}}
    end;
act({Kind, Reason, Detail}, _Event, _Core, Shell) when Kind =:= refused; Kind =:= dropped ->
    (is_atom(Reason) andalso is_tuple(Detail) andalso tuple_size(Detail) =< 3
     andalso lists:all(fun(F) -> is_atom(F) orelse is_integer(F) end, tuple_to_list(Detail)))
        orelse fail(unbounded_detail, Kind),
    Shell;
act({failed, Key, _Pair, _Reason}, _Event, _Core, Shell) ->
    lists:keymember(Key, 1, [{{G, N}, S} || {G, N, S} <- ?GRANTS]) orelse fail(failed_unknown_grant, Key),
    Shell.

%% An honest answer moves its operation on: an introduction's ok to its mint request, a
%% reply from the pair's server naming a facet it owns to its installation, and the
%% grantee's acknowledgement to installed.
progressed({introduced, Tag, ok}, Before, Actions, _After, _Shell) ->
    case [Key || Key := {introducing, _, T} <- Before, T =:= Tag] of
        [_] -> lists:keymember(mint, 1, Actions) orelse fail(introduction_stalled, Tag);
        [] -> ok
    end;
progressed({minted, Origin, Tag, Reply}, Before, Actions, _After, #shell{rows = Rows})
  when is_tuple(Reply), tuple_size(Reply) >= 2, element(1, Reply) =:= ok ->
    Pid = reply_pid(element(2, Reply)),
    Owned = [Key || is_pid(Pid), {_, Name} = Key := {minting, {S, _}, T} <- Before, T =:= Tag, S =:= Origin,
                    Reply =:= honest_reply(Name, Pid),
                    {S2, ready, Node, _} <- [maps:get(element(1, grant_of(Key)), Rows, none)], S2 =:= S,
                    node(Pid) =:= Node, owner(Pid) =:= S],
    case Owned of
        [_] -> lists:keymember(install, 1, Actions) orelse fail(honest_reply_refused, Tag);
        [] -> ok
    end;
progressed({installed, Origin, Tag}, Before, _Actions, After, _Shell) ->
    case [Key || Key := {installing, {_, G}, T, _} <- Before, T =:= Tag, G =:= Origin] of
        [Key] -> element(1, maps:get(Key, After)) =:= installed orelse fail(acknowledgement_ignored, Tag);
        [] -> ok
    end;
progressed(_Event, _Before, _Actions, _After, _Shell) ->
    ok.

%% The pid a mint reply's second element names, the facet of a message service or the
%% owner in a tree's grant; whatever else a reply holds there, which no honest reply
%% does, is returned as it is, and progressed/5 asks nothing of it.
reply_pid({Pid, _No}) -> Pid;
reply_pid(Pid) -> Pid.

%% After a step: each grant carries the oracle's pair, and the armed deadlines are
%% exactly the pending operations'.
checked(#shell{core = Core, armed = Armed} = Shell) ->
    Grants = ?CORE:grants(Core),
    [carried(Grant) =:= oracle_pair(Key, Shell) orelse fail(pair_differs, {Key, Grant})
     || Key := Grant <- Grants],
    [Facet =:= element(2, maps:get(Key, Shell#shell.delivered)) orelse fail(facet_differs, {Key, Facet})
     || Key := {installed, {?SYSTEM, _GranteeId}, Facet} <- Grants],
    Pending = lists:sort([tag(Grant) || _ := Grant <- Grants, tag(Grant) =/= none]),
    Pending =:= lists:sort(maps:keys(Armed)) orelse fail(deadlines_differ, {Pending, maps:keys(Armed)}),
    Shell.

oracle_pair({Grantee, Name} = Key, #shell{rows = Rows, delivered = Delivered}) ->
    {Server, _} = grant_of(Key),
    GranteeId = case {Grantee, Rows} of
                    {system, _} -> ?SYSTEM;
                    {_, #{Grantee := {Id, ready, _, _}}} -> Id;
                    _ -> none
                end,
    case {Server, Rows, Delivered} of
        {system, _, #{Key := {GranteeId, _}}} when GranteeId =/= none -> {?SYSTEM, GranteeId};
        {system, _, _} -> none;
        {_, #{Server := {ServerId, ready, _, #{Name := _}}}, _} when GranteeId =/= none -> {ServerId, GranteeId};
        {_, #{}, _} -> none
    end.

%% What the design lets a report provide: nothing from a value that is no map or holds
%% more entries than the row declares; else each declared name whose mint the
%% incarnation owns, node and creation.
accepted(Row, Id, Node, Provides) ->
    Names = maps:get(Row, ?DECLARED, []),
    case is_map(Provides) andalso map_size(Provides) =< length(Names) of
        false -> #{};
        true ->
            #{Name => Mint || Name := Mint <- Provides, lists:member(Name, Names), is_pid(Mint),
                              node(Mint) =:= Node, owner(Mint) =:= Id}
    end.

carried(idle) -> none;
carried(Grant) -> element(2, Grant).

tag({introducing, _, Tag}) -> Tag;
tag({minting, _, Tag}) -> Tag;
tag({installing, _, Tag, _}) -> Tag;
tag(_) -> none.

pending(Tag, Core) ->
    case [{Key, Grant} || Key := Grant <- ?CORE:grants(Core), tag(Grant) =:= Tag] of
        [Found] -> Found;
        Other -> fail(no_pending_operation, {Tag, Other})
    end.

%% The reply an honest server sends to a mint of service Name with facet Facet: for a
%% service served as a tree, the grant {Facet, 1} and its tree, named after the service;
%% for any other, the facet alone.
honest_reply(Name, Facet) ->
    case is_tree(Name) of
        true -> {ok, {Facet, 1}, atom_to_binary(Name)};
        false -> {ok, Facet}
    end.

%% Whether service Name's interface is served as a tree.
is_tree(Name) ->
    [Interface] = [I || {_Row, N} := I <- ?INTERFACES, N =:= Name],
    lists:member(Interface, ?ERX_TREE_SERVICES).

grant_of({Grantee, Name}) ->
    [Server] = [S || {G, N, S} <- ?GRANTS, G =:= Grantee, N =:= Name],
    {Server, Name}.

fail(What, Detail) ->
    error({check_failed, What, Detail}).

%%% Inputs.

%% A report's provides: a server's honest one, each declared name to a mint it owns, or
%% anything a server could send.
provides(good, Row, Id, Node) ->
    #{Name => pid(Node, Id, 1) || Name <- maps:get(Row, ?DECLARED, [])};
provides(random, Row, Id, Node) ->
    case rand:uniform(10) of
        1 -> pick([[{data, pid(Node, Id, 1)}], data, <<"data">>, {data, pid(Node, Id, 1)}, random_term()]);
        2 -> maps:from_list([{list_to_atom("n" ++ integer_to_list(N)), pid(Node, Id, N)} || N <- lists:seq(1, 50)]);
        3 -> provides(good, Row, Id, Node);
        _ ->
            Keys = [data, log, other, junk, <<"data">>, 7, {data}],
            maps:from_list([{pick(Keys), mint_value(Node, Id)} || _ <- lists:seq(1, rand:uniform(4) - 1)])
    end.

mint_value(Node, Id) ->
    pick([pid(Node, Id, 1), pid(Node, Id, 1), pid(Node, ?THIRD, 1), pid(node_of(?THIRD), Id, 1),
          pid(node_of(?THIRD), ?THIRD, 1), self(), fun() -> ok end, {erlang, halt, []},
          erx_domain_srv, make_ref(), random_term()]).

random_tag(#shell{ever = Ever}) ->
    pick([0, -1, 1.0, 1 bsl 70, tag, make_ref(), {1}, 1 + map_size(Ever) + rand:uniform(3)
          | maps:keys(Ever)]).

random_term() ->
    pick([[], <<0, 255>>, {}, lists:duplicate(1000, x), #{a => {b, [c]}}, 3.5, {ok},
          lists:foldl(fun(_, T) -> {T} end, x, lists:seq(1, 200))]).

node_of(Id) -> list_to_atom("d" ++ integer_to_list(Id) ++ "@h").

%% A pid of Node with creation Creation, as another domain's pid reaches the system domain.
pid(Node, Creation, Number) ->
    Name = atom_to_binary(Node),
    binary_to_term(<<131, 88, 119, (byte_size(Name)), Name/binary, Number:32, 0:32, Creation:32>>).

weighted(Choices, Shell) ->
    Total = lists:sum([W || {W, _} <- Choices]),
    pick_weighted(rand:uniform(Total), Choices, Shell).

pick_weighted(N, [{W, Fun} | _], Shell) when N =< W -> Fun(Shell);
pick_weighted(N, [{W, _} | Rest], Shell) -> pick_weighted(N - W, Rest, Shell).

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).
