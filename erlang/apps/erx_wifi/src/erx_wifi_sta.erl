%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_sta).
-moduledoc """
The station's pure function (docs/design-wifi.md, "The station" and "Scanning and the
lifecycle"): `step(State, Event, Ctx) -> {State, Actions}`. erx_wifi_station is the
process around it, which performs the actions, owns the timers and gives every step the
time and a fresh reference in Ctx, and an EAPOL frame's step 32 random bytes, message 2's
SNonce; this module reads nothing else.

The radio is down until the chip process has been handed a country and has answered:
`no_country` before a `ctl` `country CC`, `starting` from that command until the chip
process answers `started` or `{start_refused, Status}`, and `country_refused` after a
refusal; `no_firmware` where the chip process found none configured, which no country
changes. With no firmware a `country` write answers `enxio`, a definite refusal. The
country is handed as `{start, Country}` once the chip has described itself, and the
`ctl` write is answered with the chip process's answer, so no answer reports a country
the firmware did not take. A write before the chip has described itself waits for it
at most `wifi_describe_ms`, within the `svc_wait_max` `ifconfig` waits, and is then
refused `etimedout`, the radio back to `no_country`: nothing reached the chip process, so the
refusal is definite. While a start is in flight or the radio is up a `country` write
answers `ebusy` (F20).

One scan is in flight at a time, and only while the join machine is `idle` or `open`: a
`scan` write during a join answers `ebusy`, and one that finds a scan in flight waits
for it with the others; all are answered `ok` at its end, however it ended. Each result
is merged as it comes: per BSSID the whole record of the strongest report is kept, an
equal signal keeping the one already kept, with the SSID another report named where the
kept one's is empty, and never more than `wifi_bss_max` BSSIDs, a new one taking the
weakest one's place only when it is stronger; `bss_dropped` counts each BSSID evicted or
dropped.

A scan probes for the SSIDs of the blocks with `scan_ssid` and, in a second pass, for the
network an `ssid` command names (erx_wifi_choose:commanded/2) when the first pass neither
probed for it nor found a BSS that names it, so the station sends no probe that a block
or a command did not ask for and none for a network a passive pass sees. The second pass
merges into what the first found, and the scan ends at its end.

A choice follows every scan's end, after the key holder's names are read: the station
asks them with the action `{names, {choose, BSSs}}`, which the process answers at once
with the event `{names, {choose, BSSs}, Answer}`, so nothing comes between. The choice
replaces the table, strongest first, with every BSS's verdict from erx_wifi_choose; with
the join machine `idle` its pick is joined under the step's fresh reference, and with
no pick the next scan is due after the backoff, `wifi_scan_min` doubling to
`wifi_scan_max` while no scan yields a pick, or when the earliest hold of an admitted
BSS ends, if sooner; with `want` `none` none is due. With the machine in any other state
the choice changes only the table.

The station also scans when the radio comes up, on `scan`, after `ssid`, `names` and
`reconfigure`, and when a join ends. A join's end, the join machine's `{ended, Class,
Reason}`, goes to the failure memory: a port that stayed open `wifi_short_link` forgets
the records of its BSS and SSID, any other end counts by its class. The join machine's
other actions are the station's: its requests to the chip process, its requests to the
key holder, which the process answers at once with `{key, Ref, Answer}`, and its
deadline, which the station keeps as the timer `join` and hands to the machine only
once it is due.

After every change of `want`, the configuration or the names, and at every choice, the
joined BSS is admitted again as it was joined, and left, with the reason `auth_leave`,
when its verdict is no longer `joined`: `want` narrowed to another network or to none,
a block that no longer allows its AKM, an open network's block gone.

`ssid NAME` makes `want` `{only, NAME}`, `ssid NAME open` `{open, NAME}` and `ssid -`
`any`, each answered at once, the first two forgetting the network's holds; `leave`
makes it `none` and leaves the network. `names` reads the names again: answered `ok`
once the holder has answered, forgetting every secret's hold, `eagain` while it answers
`unavailable` and `etimedout` past its deadline, a failed one changing nothing.

Each indication the air may repeat (erx_wifi_mlme:repeatable/1), a `scan_result`, an
`eapol` or an `auth_frame`, spends a unit of the chip process's credit, so the step that
takes one returns it with `{credit, 1}`, whatever scan or join it belongs to; the station
grants the chip process `wifi_ind_credit` units when the chip first describes itself.
The configuration, `/etc/wpa_supplicant.conf` read through erx_wpa_conf ("Configuration,
credentials and control"), arrives as `{conf, Origin, Read}`: the file's bytes, at most
`wifi_conf_max` + 1 of them, or why it could not be read, the station's start's or a
`reconfigure` writer's. A missing file is the empty configuration: no country, no blocks.
A file erx_wpa_conf refuses, or one that cannot be read, changes nothing: the station
keeps the configuration it had, none at its start, logs the refusal, shows it at `/proc`
and fails a `reconfigure` with `einval`. A file it takes replaces the configuration; a
`reconfigure` also clears the failure memory, sets `want` to `any`, leaves the network
and chooses afresh, and is answered `ok`. A country it sets starts the radio as `ctl`
`country` does, with no writer and no deadline, since the chip process loads its
firmware after the station starts: while the radio is down for `no_country` or
`country_refused`; one read while the radio is starting or up is kept for the next start
of the domain (F20). The blocks are the choice's.

A join request carries, for a protected pick, the station's own RSN element and RSNXE
and the ones the scan reported for the BSS. The choice reads the key holder's last
names and the station's marks ("The SAE-only mark"). The join machine's
`{transition_disable, SSID}` adds the SSID to the marks in the step that takes it, and
the station asks the holder to `mark` it with the action `{mark, SSID}`, which the
process answers at once with the event `{marked, SSID, Answer}`; before each choice it
asks again for every mark it keeps. A mark comes only from an SAE join and forbids only
PSK, so it never leaves the join that reported it. An answer that lists the names is
the names from then on, logged `mark_pending` while the SSID's mark is `pending`; one
the holder could not give, `unavailable` or past its deadline, is logged
`mark_not_recorded`. The station drops its mark once any names it takes show the mark
`kept`, the holder's to keep from then on, or no longer list the SSID's entry, which
`no_entry` also says: the administrator's `forget`, so a secret set again is not
marked again by the station.
""".

-export([new/0, step/3, view/1]).
-export_type([state/0, event/0, action/0, deadline/0, ctx/0, command/0, answer/0, view/0, read/0,
              conf_refusal/0, names/0]).

-include("generated/erx_abi.hrl").

-type ssid() :: erx_wifi_mlme:ssid().
-type bssid() :: erx_wifi_mlme:bssid().
-type country() :: erx_wifi_mlme:country().
-type bss() :: erx_wifi_mlme:bss().
-type from() :: gen_server:from().
-type down() :: no_firmware | no_country | country_refused.
-type candidate() :: erx_wifi_choose:candidate().

-doc "A `ctl` command, as erx_wifi_fs parses a line of the tree's table.".
-type command() :: scan | {country, country()} | {ssid, ssid()} | {ssid_open, ssid()} | ssid_any
                 | leave | names | reconfigure.
-doc "A `ctl` command's answer.".
-type answer() :: ok | {error, einval | enxio | ebusy | etimedout | eagain}.
-doc "The configuration file as the process read it: its first bytes, or why it could not be.".
-type read() :: {ok, binary()} | {error, atom()}.
-doc "Why the configuration was not taken: erx_wpa_conf's refusal, or the read's failure.".
-type conf_refusal() :: erx_wpa_conf:refusal() | {read, atom()}.
-doc """
The key holder's answer to `names`: its entries, `unavailable`, or `timeout` when it did
not answer by its deadline.
""".
-type names() :: erx_wifi_choose:names() | timeout.
-doc "Whom a names request is for: the choice over a scan's BSSs, or a `ctl` writer.".
-type names_for() :: {choose, [bss()]} | {ctl, from()}.
-doc """
What a step takes: an indication of the chip process's (erx_wifi_mlme), the chip's
description or its report that no firmware is configured, a `ctl` command with its
writer, a timer's deadline, the configuration file read at the station's start or for a
`reconfigure` writer, the key holder's names, or its answer to the join machine's request.
""".
-type event() :: erx_wifi_mlme:indication() | {chip, erx_bwfm_talk:description()}
               | {radio, {down, no_firmware}} | {ctl, from(), command()} | {deadline, deadline()}
               | {conf, start | from(), read()} | {names, names_for(), names()}
               | {marked, ssid(), names() | {error, no_entry}} | {key, reference(), erx_wpa_holder:answer()}.
-doc """
A deadline the process keeps a timer for, one timer each: the next scan's, the chip's
description's, and the join machine's.
""".
-type deadline() :: scan | chip | join.
-doc "What a step asks of the process.".
-type action() :: {chip, erx_wifi_mlme:request()} | {reply, from(), answer()}
                | {timer, deadline(), non_neg_integer()} | {read_conf, from()} | {names, names_for()}
                | {keys, reference(), erx_wpa_holder:key_operation()} | {mark, ssid()}
                | {log, {start_refused, integer()} | {conf_refused, conf_refusal()} | erx_wifi_join:sent_rsn()
                        | {mark_pending | mark_not_recorded, ssid()}}.
-doc "The step's inputs from the process: the time in milliseconds, a fresh reference, and for an EAPOL frame 32 random bytes.".
-type ctx() :: #{now := integer(), ref := reference(), random => <<_:256>>}.
-doc """
The radio: up, starting with the country handed to the chip process and the writers
waiting for its answer, or down with its reason.
""".
-type radio() :: up | {starting, country(), [from()]} | {down, down()}.
-doc """
A scan in flight: its pass, the pass's reference and the SSIDs it probes for, the
writers waiting for the scan's end, the BSSs found.
""".
-type scan() :: #{ref := reference(), pass := first | second, probed := [ssid()], waiters := [from()],
                  found := #{bssid() => bss()}}.
-doc """
The station: the chip's description, the country the firmware took, the radio, `want`,
the failure memory, the scan in flight, the last choice's table with its verdicts, the
next backoff interval, the counts, the configuration and the refusal of the last read
of it, `none` once a read was taken; the names and the marks, in SSID order; the join
machine, the candidate it joins, and how the last join ended.
""".
-type state() :: #{chip := none | erx_bwfm_talk:description(), country := none | country(),
                     conf := erx_wpa_conf:conf(), conf_refused := none | conf_refusal(),
                     radio := radio(), want := erx_wifi_choose:want(), memory := erx_wifi_memory:memory(),
                     scan := none | scan(), table := [{bss(), erx_wifi_choose:verdict()}],
                     backoff := pos_integer(), counts := erx_wifi_counts:counts(),
                     names := erx_wifi_choose:names(), marks := [ssid()],
                     join := erx_wifi_join:join(), joined := none | candidate(),
                     last_end := none | {erx_wifi_memory:class(), term()}}.
-doc """
What the station reports: the chip's description or `none`, the country the firmware
took or `none`, the radio, `want`, the last choice's table with each BSS's verdict, the
counts, the join machine's among them, the configuration's blocks and the refusal of its
last read, the names, the end of each secret's hold, the join machine's state, the
candidate it joins and how the last join ended.
""".
-type view() :: #{chip := none | erx_bwfm_talk:description(), country := none | country(),
                  blocks := #{ssid() => erx_wifi_choose:block()}, conf_refused := none | conf_refusal(),
                  radio := up | {down, down() | starting}, want := erx_wifi_choose:want(),
                  table := [{bss(), erx_wifi_choose:verdict()}], counts := erx_wifi_counts:counts(),
                  names := erx_wifi_choose:names(), secret_holds := #{ssid() => integer()},
                  join := atom(), joined := none | candidate(),
                  last_end := none | {erx_wifi_memory:class(), term()}}.

-doc "The station at its start: no chip, no country, no configuration, wanting any network.".
-spec new() -> state().
new() ->
    #{chip => none, country => none, radio => {down, no_country}, want => any,
      conf => #{country => none, blocks => #{}}, conf_refused => none,
      memory => erx_wifi_memory:new(), scan => none, table => [], backoff => ?ERX_WIFI_SCAN_MIN,
      counts => erx_wifi_counts:new(), names => unavailable, marks => [], join => erx_wifi_join:new(), joined => none,
      last_end => none}.

-doc "The station after Event, and what the process is to do.".
-spec step(state(), event(), ctx()) -> {state(), [action()]}.
step(State, Event, Ctx) ->
    {Next, Actions} = event(Event, State, Ctx),
    {Next, Actions ++ credit(Event)}.

-doc "What the station reports of State.".
-spec view(state()) -> view().
view(#{chip := Chip, country := Country, radio := Radio, want := Want, table := Table, counts := Counts,
       conf := #{blocks := Blocks}, conf_refused := Refused, names := Names, memory := Memory,
       join := #{counts := JoinCounts} = Join, joined := Joined, last_end := LastEnd}) ->
    #{chip => Chip, country => Country, radio => view_radio(Radio), want => Want, table => Table,
      counts => erx_wifi_counts:merge(Counts, JoinCounts), blocks => Blocks, conf_refused => Refused,
      names => Names, secret_holds => erx_wifi_memory:secret_holds(Memory), join => erx_wifi_join:state(Join),
      joined => Joined, last_end => LastEnd}.

view_radio({starting, _, _}) -> {down, starting};
view_radio(Radio) -> Radio.

%% The credit the step took, returned: one unit for an indication the chip process
%% charged one for.
credit(Event) ->
    case erx_wifi_mlme:repeatable(Event) of
        true -> [{chip, {credit, 1}}];
        false -> []
    end.

event({chip, Description}, #{chip := none, radio := Radio} = State, _Ctx) ->
    Start = case Radio of
                {starting, Country, _} -> [{chip, {start, Country}}];
                _ -> []
            end,
    {State#{chip := Description}, [{chip, {credit, ?ERX_WIFI_IND_CREDIT}} | Start]};
event({chip, Description}, State, _Ctx) ->
    {State#{chip := Description}, []};
event({radio, {down, no_firmware} = Down}, #{radio := Radio} = State, _Ctx) ->
    {State#{radio := Down}, replies(starters(Radio), {error, enxio})};
event(started, #{radio := {starting, Country, Writers}} = State, Ctx) ->
    {Up, Scan} = scan(State#{radio := up, country := Country}, [], Ctx),
    {Up, replies(Writers, ok) ++ Scan};
event({start_refused, Status}, #{radio := {starting, _, Writers}} = State, _Ctx) ->
    {State#{radio := {down, country_refused}},
     [{log, {start_refused, Status}} | replies(Writers, {error, einval})]};
event({scan_result, Ref, Bss}, #{scan := #{ref := Ref, found := Found} = Scan, counts := Counts} = State, _Ctx) ->
    {Kept, Dropped} = keep(Bss, Found),
    {State#{scan := Scan#{found := Kept}, counts := erx_wifi_counts:add(bss_dropped, Dropped, Counts)}, []};
event({scan_end, Ref, _End}, #{scan := #{ref := Ref} = Scan} = State, Ctx) ->
    pass_ended(Scan, State, Ctx);
event({names, {choose, Bsss}, Names}, State, Ctx) ->
    chain(with_names(known(Names), State), [fun(S) -> recheck(S, Ctx) end, fun(S) -> choose(Bsss, S, Ctx) end]);
event({names, {ctl, From}, unavailable}, State, _Ctx) ->
    {State, replies([From], {error, eagain})};
event({names, {ctl, From}, timeout}, State, _Ctx) ->
    {State, replies([From], {error, etimedout})};
event({names, {ctl, From}, {ok, _} = Names}, #{memory := Memory} = State, Ctx) ->
    {Next, Actions} = chain(with_names(Names, State#{memory := erx_wifi_memory:forget_secrets(Memory)}),
                            [fun(S) -> recheck(S, Ctx) end, fun(S) -> rescan(S, Ctx) end]),
    {Next, replies([From], ok) ++ Actions};
event({deadline, scan}, #{radio := up, scan := none, want := Want, join := Join} = State, Ctx) when Want =/= none ->
    %% Periodic scans look for a network while there is none: an open port looks
    %% for nothing better.
    case erx_wifi_join:state(Join) of
        idle -> scan(State, [], Ctx);
        _Joined -> {State, []}
    end;
event({deadline, chip}, #{chip := none, radio := {starting, _, Writers}} = State, _Ctx) ->
    {State#{radio := {down, no_country}}, replies(Writers, {error, etimedout})};
event({deadline, join}, #{join := #{ref := Ref} = Join} = State, #{now := Now} = Ctx) ->
    case erx_wifi_join:deadline(Join) of
        Deadline when is_integer(Deadline), Now >= Deadline -> join_step({deadline, Ref}, State, Ctx);
        _Outlived -> {State, []}
    end;
event({ctl, From, Command}, State, Ctx) ->
    ctl(Command, From, State, Ctx);
event({conf, Origin, Read}, State, Ctx) ->
    configure(Origin, taken(Read), State, Ctx);
event({marked, Ssid, Answer}, State, Ctx) ->
    marked(Ssid, Answer, State, Ctx);
event(Event, State, Ctx) ->
    case for_join(Event) of
        true -> join_step(Event, State, Ctx);
        %% An indication the state does not wait for: a result or an end of a scan no
        %% longer in flight, an answer to no start, a deadline the state has outlived.
        false -> {State, []}
    end.

%% The events the join machine takes from the station's mailbox: the chip process's
%% indications of a join and the key holder's answers. Those of an earlier join are its
%% to count.
for_join({connect_confirm, _, _}) -> true;
for_join({auth_request, _}) -> true;
for_join({auth_frame, _, _}) -> true;
for_join({auth_tx, _, _}) -> true;
for_join({eapol, _, _}) -> true;
for_join({set_keys_confirm, _, _, _}) -> true;
for_join({disconnected, _, _, _}) -> true;
for_join({key, _, _}) -> true;
for_join(_Event) -> false.

ctl(scan, From, #{radio := up, scan := none} = State, Ctx) ->
    case scannable(State) of
        true -> scan(State, [From], Ctx);
        %% The radio is the join's until it ends or its port opens.
        false -> {State, replies([From], {error, ebusy})}
    end;
ctl(scan, From, #{radio := up, scan := #{waiters := Waiters} = Scan} = State, _Ctx) ->
    {State#{scan := Scan#{waiters := [From | Waiters]}}, []};
ctl(scan, From, State, _Ctx) ->
    %% The radio is down, so nothing runs to scan with: FreeBSD's net80211 answers that
    %% ENXIO (ieee80211_ioctl.c, ieee80211_scanreq); eio on a ctl reads as "unknown".
    {State, replies([From], {error, enxio})};
ctl({country, _}, From, #{radio := {down, no_firmware}} = State, _Ctx) ->
    %% No firmware is configured, so the radio never runs: a definite refusal, ENXIO,
    %% "device not configured", as for a scan with the radio down.
    {State, replies([From], {error, enxio})};
ctl({country, Country}, From, #{radio := {down, _}, chip := Chip} = State, _Ctx) ->
    Actions = case Chip of
                  none -> [{timer, chip, ?ERX_WIFI_DESCRIBE_MS}];
                  #{} -> [{chip, {start, Country}}]
              end,
    {State#{radio := {starting, Country, [From]}}, Actions};
ctl({country, _}, From, State, _Ctx) ->
    {State, replies([From], {error, ebusy})};
ctl({ssid, Ssid}, From, State, Ctx) ->
    wanted({only, Ssid}, From, forgotten(Ssid, State), Ctx);
ctl({ssid_open, Ssid}, From, State, Ctx) ->
    wanted({open, Ssid}, From, forgotten(Ssid, State), Ctx);
ctl(ssid_any, From, State, Ctx) ->
    wanted(any, From, State, Ctx);
ctl(leave, From, State, Ctx) ->
    {Next, Actions} = leave(State#{want := none}, Ctx),
    {Next, replies([From], ok) ++ Actions};
ctl(names, From, State, _Ctx) ->
    {State, [{names, {ctl, From}}]};
ctl(reconfigure, From, State, _Ctx) ->
    {State, [{read_conf, From}]}.

%% `want` set by an `ssid` command, answered at once: a join it no longer admits is
%% left, and the station scans to choose under it.
wanted(Want, From, State, Ctx) ->
    {Next, Actions} = chain(State#{want := Want}, [fun(S) -> recheck(S, Ctx) end, fun(S) -> rescan(S, Ctx) end]),
    {Next, replies([From], ok) ++ Actions}.

%% State with the holds of SSID's network forgotten: its secret's, and those of its
%% BSSs in the table.
forgotten(Ssid, #{memory := Memory, table := Table} = State) ->
    State#{memory := erx_wifi_memory:forget(Memory, Ssid, [Bssid || {#{bssid := Bssid, ssid := S}, _} <- Table,
                                                                    S =:= Ssid])}.

%% The holder's answer to `mark`: names it lists are the names from then on, the joined
%% BSS admitted again under them, logged while SSID's mark is `pending`; a holder that
%% could not answer leaves the names, logged; `no_entry` changes nothing.
marked(Ssid, {ok, Entries} = Names, State, Ctx) ->
    Pending = case Entries of
                  #{Ssid := #{mark := pending}} -> [{log, {mark_pending, Ssid}}];
                  #{} -> []
              end,
    {Next, Actions} = recheck(with_names(Names, State), Ctx),
    {Next, Pending ++ Actions};
marked(Ssid, {error, no_entry}, #{marks := Marks} = State, _Ctx) ->
    {State#{marks := lists:delete(Ssid, Marks)}, []};
marked(Ssid, _Unanswered, State, _Ctx) ->
    {State, [{log, {mark_not_recorded, Ssid}}]}.

%% State with the holder's names Names. The station's own marks are those the holder
%% has not yet kept: a mark the names show `kept` is the holder's to keep from then on,
%% and one whose entry they no longer list was forgotten, the one way a mark ends, so a
%% secret set again after a `forget` is never marked again by the station.
with_names(Names, #{marks := Marks} = State) ->
    State#{names := Names, marks := [Ssid || Ssid <- Marks, not settled(Ssid, Names)]}.

settled(Ssid, {ok, Entries}) ->
    case Entries of
        #{Ssid := #{mark := kept}} -> true;
        #{Ssid := _} -> false;
        #{} -> true
    end;
settled(_Ssid, unavailable) ->
    false.

%% The marks to ask the holder for again before a choice: every one the station still
%% keeps, since the holder has not kept it.
unkept(#{marks := Marks}) ->
    [{mark, Ssid} || Ssid <- Marks].

%% The configuration Read gives: a missing file is the empty one.
taken({error, enoent}) -> {ok, #{country => none, blocks => #{}}};
taken({ok, Bytes}) -> erx_wpa_conf:parse(Bytes);
taken({error, Reason}) -> {error, {read, Reason}}.

%% A read configuration taken or refused, for the station's start or a reconfigure writer.
configure(Origin, {ok, #{country := Country} = Conf}, State, Ctx) ->
    {Next, Actions} = chain(State#{conf := Conf, conf_refused := none},
                            [fun(S) -> configured_country(Country, S) end, fun(S) -> afresh(Origin, S, Ctx) end]),
    {Next, Actions ++ answered(Origin, ok)};
configure(Origin, {error, Refusal}, State, _Ctx) ->
    {State#{conf_refused := Refusal}, [{log, {conf_refused, Refusal}} | answered(Origin, {error, einval})]}.

%% The station's start's configuration is the first, so no join is left by it; a
%% reconfigure starts the choice afresh: no failure remembered, every known network
%% wanted, the network left and a scan to choose again.
afresh(start, State, _Ctx) ->
    {State, []};
afresh(_From, State, Ctx) ->
    {Left, Actions} = leave(State#{memory := erx_wifi_memory:new(), want := any}, Ctx),
    {Scanned, More} = rescan(Left, Ctx),
    {Scanned, Actions ++ More}.

answered(start, _Answer) -> [];
answered(From, Answer) -> replies([From], Answer).

%% A configured country starts a radio that is down for want of one, as a `country` write
%% does but with no writer to answer and no deadline: the chip process starts after the
%% station, so the start is handed once the chip has described itself. A radio starting
%% or up keeps its country, and one with no firmware never runs.
configured_country(Country, #{radio := {down, Down}, chip := Chip} = State)
  when Country =/= none, (Down =:= no_country orelse Down =:= country_refused) ->
    {State#{radio := {starting, Country, []}}, [{chip, {start, Country}} || is_map(Chip)]};
configured_country(_Country, State) ->
    {State, []}.

%% A scan started with its waiting writers. Its first pass probes for the SSID of each
%% configuration block with `scan_ssid`, so a hidden network answers, and for no other:
%% with none such it is passive (docs/design-wifi.md, the `scan` row of "The MLME seam").
scan(#{conf := #{blocks := Blocks}} = State, Waiters, Ctx) ->
    pass(first, lists:sort([Ssid || Ssid := #{scan_ssid := true} <- Blocks]), #{waiters => Waiters, found => #{}},
         State, Ctx).

%% A pass of a scan probing for Ssids, under the step's fresh reference.
pass(Pass, Ssids, Scan, State, #{ref := Ref}) ->
    {State#{scan := Scan#{ref => Ref, pass => Pass, probed => Ssids}}, [{chip, {scan, Ref, #{ssids => Ssids}}}]}.

%% A pass's end: the second pass when one is due, otherwise the scan's end, its writers
%% answered and a choice over what it found.
pass_ended(#{waiters := Waiters, found := Found} = Scan, State, Ctx) ->
    case second_pass(Scan, State) of
        none -> {State#{scan := none}, replies(Waiters, ok) ++ unkept(State) ++ [{names, {choose, table(Found)}}]};
        Ssid -> pass(second, [Ssid], Scan, State, Ctx)
    end.

%% The SSID a scan's second pass probes for, or none. It is the network an `ssid` command
%% names (erx_wifi_choose:commanded/2), when the first pass neither probed for it nor
%% found a BSS that names it, and the join machine still leaves the radio to a scan. So a
%% hidden network the user named answers, a visible one is never probed for, and a scan
%% has at most two passes.
second_pass(#{pass := first, probed := Probed, found := Found}, #{want := Want, conf := #{blocks := Blocks}} = State) ->
    Ssid = erx_wifi_choose:commanded(Want, Blocks),
    Missed = Ssid =/= none andalso not lists:member(Ssid, Probed)
        andalso not lists:member(Ssid, [Seen || _ := #{ssid := Seen} <- Found]),
    case Missed andalso scannable(State) of
        true -> Ssid;
        false -> none
    end;
second_pass(#{pass := second}, _State) ->
    none.

%% A scan when one is due and may run: the radio up, none in flight, a network wanted,
%% and the join machine `idle` or `open`.
rescan(#{radio := up, scan := none, want := Want} = State, Ctx) when Want =/= none ->
    case scannable(State) of
        true -> scan(State, [], Ctx);
        false -> {State, []}
    end;
rescan(State, _Ctx) ->
    {State, []}.

%% Whether the join machine leaves the radio to a scan: in `idle` and `open` only.
scannable(#{join := Join}) ->
    lists:member(erx_wifi_join:state(Join), [idle, open]).

%% The choice over a scan's BSSs: the table replaced, and with the radio free (the join
%% machine idle, no scan in flight) its pick joined, or with none the next scan's timer.
%% A join the recheck before the choice left has started a scan, whose end chooses.
choose(Bsss, #{join := Join, scan := Scan} = State, #{now := Now} = Ctx) ->
    #{verdicts := Table, pick := Pick} = erx_wifi_choose:choose(choice_view(State, Bsss, Now)),
    Chosen = State#{table := Table},
    case {erx_wifi_join:state(Join), Scan, Pick} of
        {idle, none, none} -> backoff(Table, Chosen, Now);
        {idle, none, Candidate} -> join(Candidate, Chosen#{backoff := ?ERX_WIFI_SCAN_MIN}, Ctx);
        {_Busy, _Scan, _Pick} -> {Chosen, []}
    end.

%% The next scan's timer after a choice with no pick: the backoff, or the end of the
%% earliest hold of an admitted BSS when that is sooner; the backoff doubles up to its cap.
backoff(_Table, #{want := none} = State, _Now) ->
    {State, []};
backoff(Table, #{backoff := Ms} = State, Now) ->
    Holds = [Until - Now || {_, {held, _, Until}} <- Table],
    {State#{backoff := min(2 * Ms, ?ERX_WIFI_SCAN_MAX)}, [{timer, scan, lists:min([Ms | Holds])}]}.

%% The pick joined under the step's fresh reference: for a protected network with the
%% station's own RSN element and RSNXE, of which the join machine sends the RSNXE for SAE
%% alone, and the BSS's as its scan reported them, for the 4-way handshake's checks.
join(Candidate, #{chip := #{address := {_Source, Address}}} = State, #{ref := Ref} = Ctx) ->
    {Own, Scan} = elements(Candidate),
    Request = #{candidate => Candidate, address => Address, own => Own, scan => Scan},
    join_step({join, Ref, Request}, State#{joined := Candidate}, Ctx).

%% The station's elements and the scan's for a candidate. The BSS's elements were walked
%% whole when its record was decoded (erx_bwfm_bss), so they are read here without a
%% failure to handle.
elements(#{akm := none}) ->
    None = #{rsn => none, rsnxe => none},
    {None, None};
elements(#{akm := Akm, pmf := Pmf, bss := #{elements := Reported}}) ->
    {ok, Scan} = erx_wifi_elements:reported(Reported),
    {#{rsn => erx_wifi_elements:station_rsn(Akm, Pmf), rsnxe => erx_wifi_elements:station_rsnxe()}, Scan}.

%% The network left, when the join machine has one.
leave(#{join := Join} = State, Ctx) ->
    case erx_wifi_join:state(Join) of
        idle -> {State, []};
        _Joined -> join_step(leave, State, Ctx)
    end.

%% A join the view no longer admits as it was joined, left: the joined BSS's verdict is
%% `joined` only while the choice admits it with the join's AKM and PMF.
recheck(#{joined := none} = State, _Ctx) ->
    {State, []};
recheck(#{joined := #{bss := Bss} = Joined} = State, #{now := Now} = Ctx) ->
case erx_wifi_choose:choose((choice_view(State, [Bss], Now))#{joined := Joined}) of
    #{verdicts := [{_, joined}]} -> {State, []};
    #{verdicts := [_NotAdmitted]} -> leave(State, Ctx)
end.

%% One event of the join machine: its actions the station's, its deadline the timer
%% `join` when it moves, a Transition Disable indication the marks' and the holder's
%% `mark`, and its end the lifecycle's.
join_step(Event, #{join := Join, marks := Marks} = State, #{now := Now} = Ctx) ->
    {Next, Actions} = erx_wifi_join:step(Join, Event, maps:with([now, random], Ctx)),
    Deadline = erx_wifi_join:deadline(Next),
    Timer = [{timer, join, max(0, Deadline - Now)} || Deadline =/= none, Deadline =/= erx_wifi_join:deadline(Join)],
    Own = [Action || Action <- Actions, element(1, Action) =/= ended, element(1, Action) =/= transition_disable],
    Disabled = [Ssid || {transition_disable, Ssid} <- Actions],
    Marked = State#{join := Next, marks := lists:usort(Disabled ++ Marks)},
    Asks = [{mark, Ssid} || Ssid <- Disabled],
    case [{Class, Reason} || {ended, Class, Reason} <- Actions] of
        [] ->
            {Marked, Own ++ Timer ++ Asks};
        [End] ->
            {Ended, More} = ended(End, erx_wifi_join:opened(Join), Marked, Ctx),
            {Ended, Own ++ Asks ++ More}
    end.

%% A join's end, to the memory: a port that stayed open `wifi_short_link` forgets its
%% BSS's and SSID's records, any other end counts by its class; then a scan.
ended({Class, _Reason} = End, Opened, #{joined := #{bss := #{bssid := Bssid, ssid := Ssid}}, memory := Memory} = State,
      #{now := Now} = Ctx) ->
    Remembered = case Opened =/= none andalso Now - Opened >= ?ERX_WIFI_SHORT_LINK_MS of
                     true -> erx_wifi_memory:ok(Memory, {Bssid, Ssid});
                     false -> erx_wifi_memory:fail(Memory, {Class, Bssid, Ssid}, Now)
                 end,
    rescan(State#{memory := Remembered, joined := none, last_end := End}, Ctx).

%% The names a choice reads: a holder past its deadline has none to give.
known(timeout) -> unavailable;
known(Names) -> Names.

%% Found with Bss merged in, and how many BSSIDs that dropped: a known BSSID keeps the
%% stronger report, with the SSID another report named where the stronger one's is empty,
%% a new one is kept while there is room and otherwise takes the weakest one's place when
%% it is stronger.
keep(#{bssid := Bssid, signal := Signal} = Bss, Found) ->
    case Found of
        #{Bssid := #{signal := Kept} = Old} when Signal > Kept -> {Found#{Bssid := named(Bss, Old)}, 0};
        #{Bssid := Old} -> {Found#{Bssid := named(Old, Bss)}, 0};
        #{} when map_size(Found) < ?ERX_WIFI_BSS_MAX -> {Found#{Bssid => Bss}, 0};
        #{} ->
            case lists:min([{Weak, Id} || Id := #{signal := Weak} <- Found]) of
                {Weak, Weakest} when Weak < Signal -> {(maps:remove(Weakest, Found))#{Bssid => Bss}, 1};
                _ -> {Found, 1}
            end
    end.

%% The kept report of a BSSID, named by the other report when its own SSID is a hidden
%% network's and the other's is not, so the name a probe's answer gave is never lost to
%% a stronger beacon. FreeBSD's net80211 lets a report fill an empty SSID likewise
%% (ieee80211_scan_sta.c:275-277); a report here does not say whether it was a beacon.
named(#{ssid := Own} = Kept, #{ssid := Other}) ->
    case hidden(Own) andalso not hidden(Other) of
        true -> Kept#{ssid := Other};
        false -> Kept
    end.

%% Whether an SSID is a hidden network's: empty, or every byte of it zero.
hidden(Ssid) -> Ssid =:= <<0:(bit_size(Ssid))>>.

%% The scan's table, strongest first, then by address.
table(Found) ->
    [Bss || {_, _, Bss} <- lists:sort([{-Signal, Id, Bss} || Id := #{signal := Signal} = Bss <- Found])].

%% The choice's view: the configuration's blocks, the key holder's last names, the
%% station's marks, and as joined the candidate of a join whose port is open.
choice_view(#{chip := #{cap := Cap, mfp := Mfp}, want := Want, memory := Memory, conf := #{blocks := Blocks},
              names := Names, marks := Marks, join := Join, joined := Joined}, Bsss, Now) ->
    Open = lists:member(erx_wifi_join:state(Join), [open, rekey]),
    #{blocks => Blocks, names => Names, marks => Marks, bsss => Bsss, memory => Memory, want => Want,
      chip => #{sae_ext => lists:member(<<"sae_ext">>, Cap), mfp => Mfp},
      joined => case Open of true -> Joined; false -> none end, now => Now}.

%% Steps run in order on State, each a function of the state returning the next one and
%% its actions; the actions in order.
chain(State, Steps) ->
    lists:foldl(fun(Step, {Current, Done}) ->
                        {Next, Actions} = Step(Current),
                        {Next, Done ++ Actions}
                end, {State, []}, Steps).

starters({starting, _, Writers}) -> Writers;
starters(_Radio) -> [].

replies(Writers, Answer) ->
    [{reply, From, Answer} || From <- Writers].
