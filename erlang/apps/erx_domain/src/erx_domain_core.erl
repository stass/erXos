%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_domain_core).
-moduledoc """
The domain service's pure core (docs/design-system.md, "The domain service's
record"; docs/design-domains.md, "Domain ids, pids and references"): ids,
names, each domain's life, death records, configured restarts, the scope
of a domain's inspect facet (inspect_scope/4) and the plan of an app's
session (app_session/4). It makes
no call; erx_domain_srv does the effects and keeps the state in its own heap.

Ids. The system domain is 4, since a domain's id is its node's creation and
stock ERTS gives no node a creation below 4. Every other domain takes the
next id from 5 on, once, whether or not its creation succeeds, so ids
increase and none is reused within a boot; past 2^32 - 1 admit/4 answers
system_limit. The manifest's configured domains are admitted first, in boot
order, so the domain at place P of it is 5 + P, as the manifest check's host
planner assumes.

Names. A name binds to the principal whose domain first takes it, for the
boot; at most one living domain holds it. Each principal binds at most
?NAMES_QUOTA names by request or session start, which bounds the node-name atoms admit/4 makes
(D5): the atom is made once, when the name is first bound and after the
quota check, and every later domain of the name reuses it. The configured
domains bind theirs at boot outside the quota, since the checked manifest
bounds them.

A domain's life: building (admitted, the library not yet asked) -> built
(the library made it) -> running (its first thread started) -> reachable (its
connection agent reported, docs/design-startup.md) -> ready (its init reported
ready), and at its end the domain leaves the table, as the
library retires it then. A running or reachable domain whose boot timeout passed, or
whose report arrives once the machine's end has begun, is stopping instead of ready, so no late
report makes it reachable or ready; a domain may end from built,
running, reachable, ready or stopping. A creation the library refuses
goes from building to nothing, freeing its name. A transition from any other
state is a bug of the caller and fails with a badmatch.
""".

-export([new/1, host/1, end_begin/1, end_stop/3, stop_ended/3, may_stop/2, admit/4, built/5, running/2, reachable/2, ready/3, stopping/2, failed/2, ended/5,
         restart/6, held_start/4, held/1, intensity/4, fetch/2, find_pid/2, deaths/2, domains/1, info/1, fault_where/2, session_prefix/3,
         session_name/3, session_reserved/1, names_quota/0, system_user/0, app_session/4]).
-export([inspect_scope/4, inspect_view/2, system_report/3]).
-export_type([state/0, domain/0, origin/0, info/0, slogan/0, inspect_scope/0, inspect_entry/0, system_report/0,
              app_session/0, template_row/0, session_row/0, intensity/0, reached/0, restart/0, counts/0]).

-include("generated/erx_abi.hrl").

-define(ID_MAX, 16#ffffffff).
-define(NAMES_QUOTA, 64).
%% The prefix of the system principal's session names.
-define(SYSTEM_PREFIX, <<"root">>).
-define(DEATHS_KEPT, 16).

-type origin() :: request | {configured, Row :: non_neg_integer()} | {session, Template :: non_neg_integer()}.
-type life() :: building | built | running | reachable | ready | stopping.
-type info() :: {halt, integer()} | crash | {fault, integer()} | stopped.
%% A restart intensity (intensity/4): at most restarts restarts that still count.
-type intensity() :: #{restarts := non_neg_integer(), period_s := non_neg_integer()}.
%% How far the boot of what ended got: stopped at its boot timeout, ended before its
%% init reported ready, or ended after.
-type reached() :: timed_out | before_ready | ready.
%% A restart a history keeps: timed_out for one after a boot timeout, which no time
%% ages, or the monotonic second of any other.
-type restart() :: timed_out | integer().
%% A configured row's held start (restart/6): when it is due, the row's restart
%% intensity, how far the boot of the end that held it got, which its start is recorded
%% with, and the token of the timer the service armed for it, whose delivery alone
%% starts it (held_start/4).
-type hold() :: #{due := integer(), intensity := intensity(), reached := reached(), timer := reference()}.
-type domain() :: #{id := pos_integer(), name := erx_ident:t(), node := node(),
                    principal := pos_integer(), origin := origin(), state := life(),
                    pid := pid() | undefined, ref := reference() | undefined,
                    connection := non_neg_integer(),
                    ctl_slots := non_neg_integer(), reader := non_neg_integer(),
                    facets := #{atom() => {pid(), map()}}, start := start(), inspect := pid() | none,
                    rows := [session_row()], app := erx:app_record() | none,
                    tree := binary() | none}.
%% A session's facet row, decided once as the session is planned (erx_domain_srv): the
%% service's name, its server, a configured row or system, and the grant's limits; a
%% domain of no session holds none. An app's session alone carries the app's record.
-type session_row() :: {atom(), non_neg_integer() | system, map()}.
%% A session's start beyond its console (erx_domain:start_session/2): the display it is
%% the session of, or the display it only takes as its default; a domain of no session has
%% none.
-type start() :: #{display => atom(), default_display => atom()}.
-type binding() :: #{principal := pos_integer(), node := node(), holder := none | pos_integer()}.
-type death() :: #{id := pos_integer(), name := erx_ident:t(), info := info(), at := integer(),
                   slogan => slogan()}.
%% This service's report of the system domain (system_report/3): its state
%% and principal, and its name where its runtime is alive.
-type system_report() :: #{name => binary(), principal := pos_integer(), state := booting | running}.
%% Every domain and service, or the domains of one principal and the services
%% its grantee's domain holds (inspect_scope/4).
-type inspect_scope() :: all | {principal, pos_integer(), pos_integer()}.
%% A domain of the inspect view (inspect_view/2): its id, its inspection
%% agent, and this service's report of it, none for a domain that ended;
%% configured holds for a domain of a configured row alone, so a path such a
%% domain serves is never asked of one started on request or as a session.
-type inspect_entry() :: {pos_integer(), pid() | none | ended,
                          #{name := binary(), principal := pos_integer(),
                            state := booting | running | ending, configured := boolean()} | none}.
%% The plan of an app's session (app_session/4): the app's entry and principal, the
%% prefix of the session's name, the session's own memory and the app template's
%% facet rows the session holds, each as the caller gave it but the ble row, whose
%% services the plan narrows.
-type app_session() :: #{entry := non_neg_integer(), principal := pos_integer(),
                         prefix := binary(),
                         memory := pos_integer(), runtime := erx_pkg_header:runtime(),
                         serves := erx_pkg_header:serves(),
                         rows := [template_row()]}.
%% A facet row of the app template as the domain service keeps it: its service's
%% name, its server, and its limits, each parameter among them under its
%% abi/services name (erx_domain_lib:configured/0).
-type template_row() :: {atom(), non_neg_integer() | system, map()}.
%% A crash's slogan as the domain wrote it, untrusted text, or why its crash area could not be read.
-type slogan() :: binary() | {unreadable, atom() | {status, integer()}}.
%% The ordered end's stop: none before the begin; from the begin (end_begin/1) to the
%% stop, begun with each domain that ended since, by its end's info, a set no
%% admission grows; and from the stop (end_stop/3), the stop itself.
-type stop() :: none | {begun, #{pos_integer() => info()}} | stopping().
%% The stop: each domain of the cohort still awaited, by what the stop did to it
%% (ask_or_stop/1), the ends counted so far, and the coordinator's call to answer.
-type stopping() :: #{awaited := #{pos_integer() => ask | stop | await}, counts := counts(), from := gen_server:from()}.
%% The stop's ends: the domains that halted with status 0, those an ask did not stop
%% before the library stopped them at the stop's deadline, and those that ended otherwise.
-type counts() :: #{halted := non_neg_integer(), deadline := non_neg_integer(), otherwise := non_neg_integer()}.
-opaque state() :: #{host := binary(), next_id := pos_integer(),
                     names := #{binary() => binding()},
                     bound := #{pos_integer() => non_neg_integer()},
                     domains := #{pos_integer() => domain()},
                     deaths := #{pos_integer() => [death()]},
                     restarts := #{non_neg_integer() => [restart()]},
                     held := #{non_neg_integer() => hold()},
                     ending := boolean(),
                     stop := stop()}.

-doc "The state of a boot whose machine is named Host, an identifier.".
-spec new(binary()) -> state().
new(Host) when is_binary(Host) ->
    #{host => Host, next_id => ?ERX_SYSTEM_DOMAIN_ID + 1, names => #{}, bound => #{}, domains => #{},
      deaths => #{}, restarts => #{}, held => #{}, ending => false, stop => none}.

-spec host(state()) -> binary().
host(#{host := Host}) -> Host.

-doc """
The state once the machine's end has begun (docs/design-system.md, "Shutting
down"): from then until the machine ends no domain is created or restarted,
so a service the end prepared cannot come back writable. admit/4 refuses
every domain with ending, restart/6 answers every row ending, a domain
admitted before whose agent reports after is stopping, not reachable
(reachable/2), a ready report after it makes no domain ready (ready/3), the
service stops no domain whose agent has reported (may_stop/2), each end is
kept for the stop (end_stop/3), and the holds go, so each hold's timer is
stale. Nothing undoes it: an end, once begun, is not taken back.
""".
-spec end_begin(state()) -> state().
end_begin(#{stop := none} = State) ->
    State#{ending := true, held := #{}, stop := {begun, #{}}};
end_begin(State) ->
    State#{ending := true, held := #{}}.

-doc """
The stop of the machine's ordered end (docs/design-system.md, "Stopping the
domains") over Cohort, the ids the domain library's erx_dom_end_stop fixed,
which the coordinator's call From asked for: what to do to each domain of it
(ask_or_stop/1), and done with the counts for From once no domain of it is left
to await, or waiting. An id no longer in the table ended since the begin and is
counted at once by the end the begin kept. A stop before the begin is refused
with not_begun, and a second stop with busy; neither changes anything.
""".
-spec end_stop([pos_integer()], gen_server:from(), state()) ->
          {[{ask | stop, domain()}], waiting | {done, gen_server:from(), counts()}, state()}
          | {error, not_begun | busy}.
end_stop(Cohort, From, #{domains := Domains, stop := {begun, Ends}} = State) ->
    {Live, Gone} = lists:partition(fun(Id) -> is_map_key(Id, Domains) end, lists:usort(Cohort)),
    Awaited = #{Id => ask_or_stop(map_get(Id, Domains)) || Id <- Live},
    Counts = lists:foldl(fun(Id, Sum) -> count({gone, map_get(Id, Ends)}, Sum) end,
                         #{halted => 0, deadline => 0, otherwise => 0}, [Id || Id <- Gone, is_map_key(Id, Ends)]),
    Actions = [{How, map_get(Id, Domains)} || Id := How <- maps:iterator(Awaited, ordered), How =/= await],
    stopped_answer(Actions, State#{stop := #{awaited => Awaited, counts => Counts, from => From}});
end_stop(_Cohort, _From, #{stop := none}) ->
    {error, not_begun};
end_stop(_Cohort, _From, #{}) ->
    {error, busy}.

%% What the stop does to a domain of its cohort: it asks one whose agent has reported,
%% whose domain pid sends that agent erx_stop; it only awaits one already stopping; and
%% it stops any other at once, one still booting, which has started no application and
%% holds no facet, or one with no system connection, which has no agent to ask.
ask_or_stop(Domain) ->
    case {reported(Domain), Domain} of
        {true, _} -> ask;
        {false, #{state := stopping}} -> await;
        {false, #{}} -> stop
    end.

-doc """
Whether the domain service may stop domain Id for a reason of its own: its boot
timeout, a request to stop it, the loss of its system connection or of its
domain pid, or the end of a process its session is bound to (docs/design-system.md,
"Who stops a domain during the end"). Always before the machine's end has begun;
after it, only while the domain's agent has not reported, since an asked
domain's end stopped is then the library's stop at the stop's deadline alone and
a stop for another reason would cut its applications' stop short.
""".
-spec may_stop(pos_integer(), state()) -> boolean().
may_stop(Id, #{ending := true, domains := Domains}) ->
    not (is_map_key(Id, Domains) andalso reported(map_get(Id, Domains)));
may_stop(_Id, #{}) ->
    true.

%% Whether a domain's connection agent has reported: reachable or ready, with a system
%% connection, since a domain with none is made reachable and ready at its start.
reported(#{state := Life, connection := Connection}) ->
    (Life =:= reachable orelse Life =:= ready) andalso Connection =/= 0;
reported(#{}) ->
    false.

-doc """
Domain Id ended with Info (ended/5): its count in the stop, deadline for a domain
asked and then stopped, which only the library's stop at the stop's deadline
does (may_stop/2), and the stop's answer as end_stop/3 gives it; none for a
domain the stop does not await, or with no stop.
""".
-spec stop_ended(pos_integer(), info(), state()) ->
          {halted | deadline | otherwise, waiting | {done, gen_server:from(), counts()}, state()} | none.
stop_ended(Id, Info, #{stop := #{awaited := Awaited, counts := Counts} = Stop} = State) when is_map_key(Id, Awaited) ->
    How = map_get(Id, Awaited),
    Kind = tally({How, Info}),
    {[], Answer, Next} = stopped_answer([], State#{stop := Stop#{awaited := maps:remove(Id, Awaited),
                                                                 counts := count({How, Info}, Counts)}}),
    {Kind, Answer, Next};
stop_ended(_Id, _Info, #{}) ->
    none.

count(End, Counts) ->
    maps:update_with(tally(End), fun(N) -> N + 1 end, Counts).

tally({_How, {halt, 0}}) -> halted;
tally({ask, stopped}) -> deadline;
tally({_How, _Info}) -> otherwise.

stopped_answer(Actions, #{stop := #{awaited := Awaited, counts := Counts, from := From}} = State)
  when map_size(Awaited) =:= 0 ->
    {Actions, {done, From, Counts}, State};
stopped_answer(Actions, State) ->
    {Actions, waiting, State}.

-doc """
Admits a domain named Name for Principal: spends the next id, binds the name
and records the domain as building. It refuses with ending once the
machine's end has begun (end_begin/1), and otherwise with system_limit,
name_taken or quota, leaving the state as it was. A name session naming keeps
(session_reserved/1) is name_taken for every origin but a session, which the
service names (session_name/3), so one funnel keeps each prefix's session names
for its own principal's sessions.
""".
-spec admit(erx_ident:t(), pos_integer(), origin(), state()) ->
          {ok, domain(), state()} | {error, ending | system_limit | name_taken | quota}.
admit(_Name, _Principal, _Origin, #{ending := true}) ->
    {error, ending};
admit(_Name, _Principal, _Origin, #{next_id := Id}) when Id > ?ID_MAX ->
    {error, system_limit};
admit(Name, Principal, Origin, #{names := Names, bound := Bound} = State) ->
    Bytes = erx_ident:to_binary(Name),
    Count = maps:get(Principal, Bound, 0),
    %% Only the configured domains, which the checked manifest bounds, bind outside it.
    Counted = case Origin of {configured, _} -> false; _ -> true end,
    Reserved = not is_session(Origin) andalso session_reserved(Bytes),
    case Names of
        %% First, so a request cannot take even a session name that is bound and free.
        #{} when Reserved ->
            {error, name_taken};
        #{Bytes := #{principal := Principal, holder := none} = Binding} ->
            take(Name, Binding, Principal, Origin, State);
        #{Bytes := _} ->
            {error, name_taken};
        #{} when Count >= ?NAMES_QUOTA, Counted ->
            {error, quota};
        #{} ->
            Node = binary_to_atom(<<Bytes/binary, $@, (host(State))/binary>>, latin1),
            Binding = #{principal => Principal, node => Node, holder => none},
            take(Name, Binding, Principal, Origin, State#{bound := Bound#{Principal => Count + 1}})
    end.

is_session({session, _Template}) -> true;
is_session(_Origin) -> false.

-doc "How many names each principal binds, its app principals included.".
-spec names_quota() -> pos_integer().
names_quota() -> ?NAMES_QUOTA.

-doc """
The system principal's user name, root, the prefix of its session names and
the name its grants carry (docs/design-files.md, "A user's home").
""".
-spec system_user() -> binary().
system_user() -> ?SYSTEM_PREFIX.

-doc """
The prefix of Principal's session names (docs/design-apps.md, "Starting a
session"): root for the system principal System, so its sessions stay
root_1, root_2 and on, and for any other principal its name in the system
manifest, of Names, the manifest's principal names by number, so a session
of principal clock is clock_1. error for a principal Names does not name.
""".
-spec session_prefix(pos_integer(), pos_integer() | unknown, #{pos_integer() => binary()}) ->
          {ok, binary()} | error.
session_prefix(System, System, _Names) -> {ok, ?SYSTEM_PREFIX};
session_prefix(Principal, _System, Names) -> maps:find(Principal, Names).

-doc """
The plan of a session of the app Name (docs/design-packaging.md, "An app's
session"), from App, Name's record in the registry of app principals
(erx_principal:app/2), Apps, the app entries the domain library placed
(erx_domain_lib:apps/0), and TemplateRows, the app template's facet rows,
each {Index, Row} by its index in the manifest's facet table:

* the principal is the app's entry, Apps' first + the record's entry, and
  every facet's parameters, its inspect scope among them, are computed from
  it, as any session's are from its principal;
* the session's names are drawn from the app's own pool, Name_N;
* the entry is what the library plans the session under: it plans the app
  template for an app entry and no other (erx_dom_plan_app_session), so the
  plan names no template, and no grant keyed by the template's whole row
  set follows from it;
* the memory is the declared one the record holds, the session's own budget;
* the runtime is the record's, the image the library plans the session on,
  of the two the app template names (docs/design-packaging.md, "An app's
  runtime");
* the rows are those of TemplateRows whose index the record kept, the
  `packages` row and one for each need, each whole, and the `ble` row when
  the record holds one, its `services` replaced by the intersection of the
  row's set and the record's GATT services, so the grant never names a
  service the row does not offer, whatever the record holds, and names only
  the services admission gave the app (PK13); and no other.

Nothing of the plan depends on the record's signer, so one header admitted
as an image package and as an installed one gives one plan (PK10). The
record is the domain service's own (erx_principal:register/2), written
in the entry erx_app_admit:entry/4 gives below the registry's max, Apps'
count, from an admission against the same manifest, so its rows are the
template's.
""".
-spec app_session(binary(), erx_principal:app(), erx_domain_lib:apps(), [{non_neg_integer(), template_row()}]) ->
          app_session().
app_session(Name, #{entry := Entry, memory := Memory, runtime := Runtime, serves := Serves, rows := Kept, ble := Ble},
            #{first := First}, TemplateRows) ->
    #{entry => Entry, principal => First + Entry, prefix => Name, memory => Memory, runtime => Runtime,
      serves => Serves,
      rows => [Granted || {Index, Row} <- TemplateRows, Granted <- granted(Index, Row, Kept, Ble)]}.

%% A template row as the session holds it: the ble row narrowed to the record's
%% services, a kept row whole, any other not at all. The ble index is never in
%% Kept, so a ble row without its services parameter is granted to no session.
granted(Index, {Name, Server, #{services := Offered} = Limits}, _Kept, #{row := Index, gatt := Gatt}) ->
    [{Name, Server, Limits#{services := [Service || Service <- Offered, lists:member(Service, Gatt)]}}];
granted(Index, Row, Kept, _Ble) ->
    [Row || lists:member(Index, Kept)].

-doc """
The name Principal's next session takes: Prefix_N for the lowest N from 1 whose
name Principal may take without a new binding or, if none, the first one no
principal has bound. A refused or ended session's name is so taken again, and a
principal's session names are bounded by its living sessions, not by its starts.
""".
-spec session_name(binary(), pos_integer(), state()) -> binary().
session_name(Prefix, Principal, #{names := Names}) ->
    session_name(Prefix, Principal, Names, 1).

%% Ends: each step passes a name bound in the finite Names.
session_name(Prefix, Principal, Names, N) ->
    Name = <<Prefix/binary, $_, (integer_to_binary(N))/binary>>,
    case Names of
        #{Name := #{principal := Principal, holder := none}} -> Name;
        #{Name := _} -> session_name(Prefix, Principal, Names, N + 1);
        #{} -> Name
    end.

-doc """
Whether session naming keeps Name: root, the system principal's prefix, or a
name of a session name's form, an identifier's bytes, `_` and decimal digits.
Only a session takes either (admit/4), and no app is named either
(erx_app_admit). Name is an identifier's bytes.
""".
-spec session_reserved(binary()) -> boolean().
session_reserved(?SYSTEM_PREFIX) ->
    true;
session_reserved(Name) ->
    case string:split(Name, <<"_">>, trailing) of
        [Prefix, Digits] when Prefix =/= <<>>, Digits =/= <<>> ->
            lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Digits));
        _ ->
            false
    end.

take(Name, #{node := Node} = Binding, Principal, Origin,
     #{next_id := Id, names := Names, domains := Domains} = State) ->
    Domain = #{id => Id, name => Name, node => Node, principal => Principal, origin => Origin,
               state => building, pid => undefined, ref => undefined, connection => 0,
               ctl_slots => 0, reader => 0, facets => #{}, start => #{}, inspect => none, rows => [], app => none,
               tree => none},
    Next = State#{next_id := Id + 1, names := Names#{erx_ident:to_binary(Name) => Binding#{holder := Id}},
                  domains := Domains#{Id => Domain}},
    {ok, Domain, Next}.

-doc """
The library built domain Id, with system connection Connection, whose control table has
CtlSlots slots, one per connection the domain may hold, and whose rings it reads have
Reader bytes of data each; Pid and Ref are its domain pid's.
Facets, if given, are the processes the domain gets a facet in front of when it reports
ready (erx_domain_srv), and Start, if given, is a session's start beyond its console.
""".
-spec built(pos_integer(), #{connection := non_neg_integer(), ctl_slots := non_neg_integer(),
                             reader := non_neg_integer(), atom() => term()},
            pid(), reference(), state()) -> state().
built(Id, #{connection := Connection, ctl_slots := CtlSlots, reader := Reader} = Created, Pid, Ref, State) ->
    update(Id, building, #{state => built, connection => Connection, ctl_slots => CtlSlots, reader => Reader,
                           pid => Pid, ref => Ref, facets => maps:get(facets, Created, #{}),
                           start => maps:get(start, Created, #{}), rows => maps:get(rows, Created, []),
                           app => maps:get(app, Created, none), tree => maps:get(tree, Created, none)}, State).

-doc "Domain Id's first thread started.".
-spec running(pos_integer(), state()) -> state().
running(Id, State) ->
    update(Id, built, #{state => running}, State).

-doc """
Domain Id's connection agent reported (docs/design-startup.md, "The agent
report"): reachable, and the domain gets its facets answer, its connections'
records and its configured grants. Once the machine's end has begun
(end_begin/1) the report is answered ending and the domain is stopping
instead, as at its boot timeout: a domain started before the end began, such
as a media domain restarted just before halt, would otherwise mount and take
writes the end loses.
""".
-spec reachable(pos_integer(), state()) -> {reachable | ending, state()}.
reachable(Id, #{ending := true} = State) ->
    {ending, stopping(Id, State)};
reachable(Id, State) ->
    {reachable, update(Id, running, #{state => reachable}, State)}.

-doc """
Domain Id's init reported ready, naming Inspect as its inspection agent, which
the domain's pid kept only when the domain owns it, or none: ready, and the
domain's providers serve. Once the machine's end has begun the report is
answered ending and changes nothing: the domain, whose agent has reported, stays
reachable, publishes no provider and is not stopped, so the end's stop asks it
and its applications' stop runs (docs/design-system.md, "Who stops a domain
during the end").
""".
-spec ready(pos_integer(), pid() | none, state()) -> {ready | ending, state()}.
ready(_Id, _Inspect, #{ending := true} = State) ->
    {ending, State};
ready(Id, Inspect, State) ->
    {ready, update(Id, reachable, #{state => ready, inspect => Inspect}, State)}.

-doc """
Domain Id is being stopped before its init reported ready, running or reachable:
its boot timeout passed, or its agent reported once the machine's end had begun
(reachable/2).
""".
-spec stopping(pos_integer(), state()) -> state().
stopping(Id, #{domains := Domains} = State) ->
    #{Id := #{state := Life}} = Domains,
    update(Id, unready(Life), #{state => stopping}, State).

%% A life a domain stops from before it reported ready.
unready(running) -> running;
unready(reachable) -> reachable.

-doc "The library refused to build domain Id: its record goes and its name is free. Its id stays spent.".
-spec failed(pos_integer(), state()) -> state().
failed(Id, #{domains := Domains} = State) ->
    #{Id := #{state := building} = Domain} = Domains,
    free_name(Domain, State#{domains := maps:remove(Id, Domains)}).

-doc """
Domain Id ended with End, the library's {Kind, Status}, at Now: the domain's
Info for {domain_down, Id, Info}, the domain as it was, and the state without
the domain, its name free and its death recorded, the last ?DEATHS_KEPT per
principal. Slogan is what the domain service read from a crash's crash
area, which the crash's death record keeps; none for any other end. The end
of an unknown id, or of a domain neither built, running, reachable, ready nor stopping,
is none.
""".
-spec ended(pos_integer(), {atom(), integer()}, slogan() | none, integer(), state()) ->
          {info(), domain(), state()} | none.
ended(Id, End, Slogan, Now, #{domains := Domains, deaths := Deaths, stop := Stop} = State) ->
    case Domains of
        #{Id := #{state := Life, principal := Principal, name := Name} = Domain}
          when Life =:= built; Life =:= running; Life =:= reachable; Life =:= ready; Life =:= stopping ->
            Info = info(End),
            Death = death(#{id => Id, name => Name, info => Info, at => Now}, Slogan),
            Kept = lists:sublist([Death | maps:get(Principal, Deaths, [])], ?DEATHS_KEPT),
            Next = State#{domains := maps:remove(Id, Domains),
                          deaths := Deaths#{Principal => Kept},
                          stop := kept_end(Id, Info, Stop)},
            {Info, Domain, free_name(Domain, Next)};
        #{} ->
            none
    end.

%% The stop with domain Id's end Info kept, between the begin and the stop, for
%% end_stop/3 to count; the deaths keep only the last ?DEATHS_KEPT per principal.
kept_end(Id, Info, {begun, Ends}) -> {begun, Ends#{Id => Info}};
kept_end(_Id, _Info, Stop) -> Stop.

-doc """
When configured row Row starts again after one of its domains ended in life
Life (ended/5), or its start was refused (as an end in life built), at Now, in
seconds: now while Intensity (intensity/4) allows it, the restart recorded at
Now; past it {at, Due}, held, never left down (docs/design-recovery.md, "A
domain is paced too"), with the hold kept under Timer, the token of the timer
the service arms for Due, until held_start/4 takes it. A row has at most one
hold, and none while it starts: another answer replaces or ends it, and the
replaced timer's delivery is stale. A row
whose restarts is 0 declares a domain started once, at boot, and is answered
never. Once the machine's end has begun (end_begin/1), every row is answered
ending and nothing is held.
""".
-spec restart(non_neg_integer(), intensity(), life(), integer(), reference(), state()) ->
          {now | {at, integer()} | never | ending, state()}.
restart(_Row, _Intensity, _Life, _Now, _Timer, #{ending := true} = State) ->
    {ending, State};
restart(Row, #{restarts := 0}, _Life, _Now, _Timer, #{held := Held} = State) ->
    {never, State#{held := maps:remove(Row, Held)}};
restart(Row, Intensity, Life, Now, Timer, #{restarts := History, held := Held} = State) ->
    Reached = reached(Life),
    case intensity(maps:get(Row, History, []), Intensity, Reached, Now) of
        {yes, Kept} ->
            {now, State#{restarts := History#{Row => Kept}, held := maps:remove(Row, Held)}};
        {no, Counted} ->
            Due = due(Counted, Intensity, Now),
            Hold = #{due => Due, intensity => Intensity, reached => Reached, timer => Timer},
            {{at, Due}, State#{restarts := History#{Row => Counted}, held := Held#{Row => Hold}}}
    end.

-doc """
Whether the delivery of Timer at Now, in seconds, starts row Row: start when
Timer is the token of the row's hold (restart/6) and its start is due, which
ends the hold, the start
recorded at Now, when it actually starts, so a late delivery is counted from
then; stale for any other delivery, which changes nothing. The history drops
only restarts that left the period by Now and timeouts beyond Intensity's
restarts, which can change no answer, so it holds at most restarts of each kind.
""".
-spec held_start(non_neg_integer(), reference(), integer(), state()) -> {start | stale, state()}.
held_start(Row, Timer, Now, #{restarts := History, held := Held} = State) ->
    case Held of
        #{Row := #{timer := Timer, due := Due, intensity := #{restarts := Restarts, period_s := PeriodS},
                   reached := Reached}} when Now >= Due ->
            Counted = [Restart || Restart <- maps:get(Row, History, []), counts(Restart, Reached, Now, PeriodS)],
            {Timeouts, Stamps} = lists:partition(fun(Restart) -> Restart =:= timed_out end,
                                                 [record(Reached, Now) | Counted]),
            Kept = lists:sublist(Timeouts, Restarts) ++ Stamps,
            {start, State#{restarts := History#{Row => Kept}, held := maps:remove(Row, Held)}};
        #{} ->
            {stale, State}
    end.

-doc "When each held row's next start is due (restart/6), in monotonic seconds.".
-spec held(state()) -> #{non_neg_integer() => integer()}.
held(#{held := Held}) ->
    maps:map(fun(_Row, #{due := Due}) -> Due end, Held).

%% When a held start is due, from the restarts that still count, at least Intensity's
%% restarts of them. Room is how many of the timed ones must leave the period: once the
%% Room-th newest leaves it, fewer than restarts count. When the timeouts alone reach
%% restarts, which only a boot that reached ready ends, it is a period from Now.
due(Counted, #{restarts := Restarts, period_s := PeriodS}, Now) ->
    {Timeouts, Stamps} = lists:partition(fun(Restart) -> Restart =:= timed_out end, Counted),
    case Restarts - length(Timeouts) of
        Room when Room =< 0 -> Now + PeriodS;
        Room -> lists:nth(Room, lists:sort(fun erlang:'>='/2, Stamps)) + PeriodS
    end.

%% How far an ended domain's boot got, from its life at its end: a stopping domain is
%% one stopped before it reported ready (stopping/2), counted as timed out. One stopped
%% for a report once the end had begun is never counted, since restart/6 answers
%% ending first.
reached(stopping) -> timed_out;
reached(ready) -> ready;
reached(Life) when Life =:= built; Life =:= running; Life =:= reachable -> before_ready.

-doc """
The restart intensity, as OTP's supervisors count it, except for boots that
time out. It decides whether something with the earlier restarts Earlier
restarts at Now, in seconds, after an end whose boot reached Reached: yes
while fewer than restarts of them still count, with this restart kept beside
them; no with those alone. A configured row's restarts (restart/6) and the
console's login (erx_console) are counted here.

A restart after a boot timeout counts until a boot that reached ready ends,
however long that takes and however briefly that boot was ready; a restart
after any other end counts for period_s seconds. A boot that hangs is stopped
only at each timeout, so its restarts come a boot timeout apart, and counting
them by time would restart it without end on a machine whose boot timeout is
long against period_s / restarts. Counted this way, a boot that hangs every
time reaches the limit after restarts restarts in a row, whatever the boot
timeout; past it restart/6 holds a configured row, and the console gives its
login up for the system shell.
""".
-spec intensity([restart()], intensity(), reached(), integer()) -> {yes | no, [restart()]}.
intensity(Earlier, #{restarts := Restarts, period_s := PeriodS}, Reached, Now) ->
    Counted = [Restart || Restart <- Earlier, counts(Restart, Reached, Now, PeriodS)],
    case length(Counted) < Restarts of
        true -> {yes, [record(Reached, Now) | Counted]};
        false -> {no, Counted}
    end.

%% Whether an earlier restart still counts at an end whose boot reached Reached.
counts(timed_out, Reached, _Now, _PeriodS) -> Reached =/= ready;
counts(At, _Reached, Now, PeriodS) -> Now - At < PeriodS.

%% The restart a history keeps for one at Now after an end whose boot reached Reached.
record(timed_out, _Now) -> timed_out;
record(_Reached, Now) -> Now.

-doc "Domain Id's record, or none.".
-spec fetch(pos_integer(), state()) -> {ok, domain()} | none.
fetch(Id, #{domains := Domains}) ->
    case Domains of
        #{Id := Domain} -> {ok, Domain};
        #{} -> none
    end.

-doc "The domain whose domain pid is Pid, or none.".
-spec find_pid(pid(), state()) -> {ok, domain()} | none.
find_pid(Pid, #{domains := Domains}) ->
    case [Domain || #{pid := P} = Domain <- maps:values(Domains), P =:= Pid] of
        [Domain] -> {ok, Domain};
        [] -> none
    end.

-doc "Principal's last deaths, newest first.".
-spec deaths(pos_integer(), state()) -> [death()].
deaths(Principal, #{deaths := Deaths}) ->
    maps:get(Principal, Deaths, []).

-doc "Every domain the state keeps, by id.".
-spec domains(state()) -> [domain()].
domains(#{domains := Domains}) ->
    [Domain || {_, Domain} <- lists:sort(maps:to_list(Domains))].

-doc "The Info of {domain_down, D, Info} for the library's end {Kind, Status}.".
-spec info({atom(), integer()}) -> info().
info({halt, Status}) -> {halt, Status};
info({crash, _}) -> crash;
info({fault, Kind}) -> {fault, Kind};
info({stopped, _}) -> stopped.

-doc """
Where a fault struck, as the tail of a configured domain's end line: the fault record of
the stop that ended the domain, which erx_domain_lib reports as the exit record's fault, as
" at pc 0xP, cause 0xC, addr 0xA". These are the kernel's own record of the fault, nothing
read from the domain's memory. Only a memory, deleted or alignment fault names an
address; any other reads "addr unknown" rather than a number the kernel did not report.
An asynchronous error (an SError on AArch64) is taken at a later return to user mode, on
whatever thread runs then, so its thread is only presumed to be the source and its pc is
where that thread was: its tail begins "presumed at pc". "" for any other end, and for a
record without the fault.
""".
-spec fault_where({atom(), integer()}, map()) -> iodata().
fault_where({fault, _Kind}, #{fault := #{kind := Kind, cause := Cause, addr := Addr, pc := Pc}}) ->
    [fault_at(Kind), hex(Pc), ", cause ", hex(Cause), ", addr ", fault_addr(Kind, Addr)];
fault_where(_End, _Record) ->
    "".

fault_at(?ERX_FAULT_ASYNC_ERROR) -> " presumed at pc ";
fault_at(_Kind) -> " at pc ".

fault_addr(Kind, Addr) when Kind =:= ?ERX_FAULT_MEMORY; Kind =:= ?ERX_FAULT_DELETED;
                            Kind =:= ?ERX_FAULT_ALIGNMENT ->
    hex(Addr);
fault_addr(_Kind, _Addr) ->
    "unknown".

hex(N) -> ["0x", string:lowercase(integer_to_list(N, 16))].

-doc """
The scope of the inspect facet the service mints for Grantee, a domain of
Principal (docs/design-live.md, "The inspect service";
docs/design-service-namespace.md, "The scope"): `all`, every domain and
service, for root in a development build, and otherwise
`{principal, Principal, Grantee}`: the principal's own domains, and the
services whose grant to Grantee is installed, both of which the inspector
resolves at each query, so no set of services is fixed here. Root is any of
Roots, the system manifest's system-shell principals, and Development is the
manifest's development flag (erx_build:development/0); the caller reads
both, so no principal number is root by itself. This is the one decision of
an inspect facet's scope.
""".
-spec inspect_scope(pos_integer(), [pos_integer()], boolean(), pos_integer()) -> inspect_scope().
inspect_scope(Principal, Roots, Development, Grantee)
  when is_integer(Principal), Principal > 0, is_list(Roots), is_boolean(Development),
       is_integer(Grantee), Grantee > 0 ->
    case Development andalso lists:member(Principal, Roots) of
        true -> all;
        false -> {principal, Principal, Grantee}
    end.

-doc """
The domains Scope covers, for the inspector's query worker
(docs/design-live.md, "The inspect service"), in id order: each living
domain of the scope with the inspection agent its ready report named,
`none` while it has none, and this service's report of it, its name,
principal and state; and each domain whose death record is kept, `ended`
with no report. `{principal, P, D}` covers P's domains, living and ended,
so the inspector resolves a principal's scope from these records at each
query; the services D holds are the mint core's to say
(erx_domain_mints:installed_services/2).
""".
-spec inspect_view(inspect_scope(), state()) -> [inspect_entry()].
inspect_view(Scope, #{domains := Domains, deaths := Deaths}) ->
    Living = [{Id, Agent, #{name => erx_ident:to_binary(Name), principal => Principal,
                            state => inspect_state(Life), configured => configured(Origin)}}
              || Id := #{principal := Principal, inspect := Agent, name := Name, state := Life,
                         origin := Origin} <- Domains,
                 covers(Scope, Principal)],
    Ended = [{Id, ended, none} || Principal := Kept <- Deaths, covers(Scope, Principal),
                                  #{id := Id} <- Kept, not is_map_key(Id, Domains)],
    lists:usort(Living ++ Ended).

-doc """
This service's report of the system domain, which it did not build and
which is not in the inspect view, for the inspector's own record of it
(docs/design-live.md, "Inspection"): its principal, the system
principal, whose acts the system domain's own are; its state, from
init's own status Init (init:get_status/0), since the system domain's
life is the machine's: `booting` while init starts the system release,
`running` once it has, and `ending` once init stops the system; and
its name, the identifier its node name Node carries before `@`
(docs/design-system.md, "Identifiers"), left out for a runtime that is
not alive, which has no node name. none with no system principal.
""".
-spec system_report(pos_integer() | none, node(), starting | started | stopping) -> system_report() | none.
system_report(none, _Node, _Init) ->
    none;
system_report(Principal, Node, Init) ->
    State = case Init of starting -> booting; started -> running; stopping -> ending end,
    Report = #{principal => Principal, state => State},
    case string:split(atom_to_binary(Node), <<"@">>) of
        [Name, _Host] when Node =/= nonode@nohost -> Report#{name => Name};
        _NotAlive -> Report
    end.

%% Whether a domain of Origin is one the system manifest configures.
configured({configured, _Row}) -> true;
configured(_Origin) -> false.

%% A domain's life as the inspection schema's domain_state names it: booting
%% until its init reports ready, and ending once it is stopping.
inspect_state(building) -> booting;
inspect_state(built) -> booting;
inspect_state(running) -> booting;
inspect_state(reachable) -> booting;
inspect_state(ready) -> running;
inspect_state(stopping) -> ending.

covers(all, _Principal) -> true;
covers({principal, Principal, _Grantee}, Principal) -> true;
covers({principal, _Other, _Grantee}, _Principal) -> false.

%% Only a crash's death carries a slogan.
death(#{info := crash} = Death, Slogan) when Slogan =/= none -> Death#{slogan => Slogan};
death(Death, none) -> Death.

update(Id, From, Changes, #{domains := Domains} = State) ->
    #{Id := #{state := From} = Domain} = Domains,
    State#{domains := Domains#{Id := maps:merge(Domain, Changes)}}.

free_name(#{id := Id, name := Name}, #{names := Names} = State) ->
    Bytes = erx_ident:to_binary(Name),
    case Names of
        #{Bytes := #{holder := Id} = Binding} -> State#{names := Names#{Bytes := Binding#{holder := none}}};
        #{} -> State
    end.
