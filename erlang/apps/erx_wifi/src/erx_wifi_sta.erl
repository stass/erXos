%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_sta).
-moduledoc """
The station's pure function (docs/design-wifi.md, "The station" and "Scanning and the
lifecycle"): `step(State, Event, Ctx) -> {State, Actions}`, as far as the lifecycle is
built. erx_wifi_station is the process around it, which performs the actions, owns the
one timer and gives every step the time and a fresh reference in Ctx; this module reads
nothing else.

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

One scan is in flight at a time, and a `scan` write that finds one waits for it with the
others; all are answered `ok` at its end, however it ended. The station scans when the
radio comes up, on `scan`, and while `want` is not `none` every `wifi_scan_min` after
each scan's end, doubling to `wifi_scan_max`. Each result is merged as it comes: per
BSSID the whole record of the strongest report is kept, an equal signal keeping the one
already kept, and never more than `wifi_bss_max` BSSIDs, a new one taking the weakest
one's place only when it is stronger; `bss_dropped` counts each BSSID evicted or
dropped. At the scan's end the table is replaced once, strongest first, with every BSS's
verdict from erx_wifi_choose. Nothing joins the pick: the join machine is not part of
this lifecycle, so the choice reads the configuration's blocks, the names `unavailable`
and no marks, and every protected BSS is `keys_unavailable` (WF16).

Each indication the air may repeat (erx_wifi_mlme:repeatable/1), a `scan_result` here,
spends a unit of the chip process's credit, so the step that takes one returns it with
`{credit, 1}`, whatever scan a result belongs to; the station
grants the chip process `wifi_ind_credit` units when the chip first describes itself.
The configuration, `/etc/wpa_supplicant.conf` read through erx_wpa_conf ("Configuration,
credentials and control"), arrives as `{conf, Origin, Read}`: the file's bytes, at most
`wifi_conf_max` + 1 of them, or why it could not be read, the station's start's or a
`reconfigure` writer's. A missing file is the empty configuration: no country, no blocks.
A file erx_wpa_conf refuses, or one that cannot be read, changes nothing: the station
keeps the configuration it had, none at its start, logs the refusal, shows it at `/proc`
and fails a `reconfigure` with `einval`. A file it takes replaces the configuration; a
`reconfigure` also clears the failure memory and sets `want` to `any`, and is answered
`ok`. A country it sets starts the radio as `ctl` `country` does, with no writer and no
deadline, since the chip process loads its firmware after the station starts: while the
radio is down for `no_country` or `country_refused`; one read while the radio is starting
or up is kept for the next start of the domain (F20). The blocks are the choice's.

Of `ctl`'s commands `scan`, `country` and `reconfigure` are served; every other answers
`enotsup`.
""".

-export([new/0, step/3, view/1]).
-export_type([state/0, event/0, action/0, deadline/0, ctx/0, command/0, answer/0, view/0, read/0,
              conf_refusal/0]).

-include("generated/erx_abi.hrl").

-type ssid() :: erx_wifi_mlme:ssid().
-type bssid() :: erx_wifi_mlme:bssid().
-type country() :: erx_wifi_mlme:country().
-type bss() :: erx_wifi_mlme:bss().
-type from() :: gen_server:from().
-type down() :: no_firmware | no_country | country_refused.

-doc "A `ctl` command, as erx_wifi_fs parses a line of the tree's table.".
-type command() :: scan | {country, country()} | {ssid, ssid()} | {ssid_open, ssid()} | ssid_any
                 | leave | names | reconfigure.
-doc "A `ctl` command's answer.".
-type answer() :: ok | {error, einval | enxio | ebusy | etimedout | enotsup}.
-doc "The configuration file as the process read it: its first bytes, or why it could not be.".
-type read() :: {ok, binary()} | {error, atom()}.
-doc "Why the configuration was not taken: erx_wpa_conf's refusal, or the read's failure.".
-type conf_refusal() :: erx_wpa_conf:refusal() | {read, atom()}.
-doc """
What a step takes: an indication of the chip process's (erx_wifi_mlme), the chip's
description or its report that no firmware is configured, a `ctl` command with its
writer, a timer's deadline (the next scan's, or the chip's description's), or the
configuration file read at the station's start or for a `reconfigure` writer.
""".
-type event() :: erx_wifi_mlme:indication() | {chip, erx_bwfm_talk:description()}
               | {radio, {down, no_firmware}} | {ctl, from(), command()} | {deadline, deadline()}
               | {conf, start | from(), read()}.
-doc "A deadline the process keeps a timer for, one timer each.".
-type deadline() :: scan | chip.
-doc "What a step asks of the process.".
-type action() :: {chip, erx_wifi_mlme:request()} | {reply, from(), answer()} | {timer, deadline(), pos_integer()}
                | {read_conf, from()} | {log, {start_refused, integer()} | {conf_refused, conf_refusal()}}.
-doc "The step's inputs from the process: the time in milliseconds and a fresh reference.".
-type ctx() :: #{now := integer(), ref := reference()}.
-doc """
The radio: up, starting with the country handed to the chip process and the writers
waiting for its answer, or down with its reason.
""".
-type radio() :: up | {starting, country(), [from()]} | {down, down()}.
-doc "A scan in flight: its reference, the writers waiting for its end, the BSSs found.".
-type scan() :: #{ref := reference(), waiters := [from()], found := #{bssid() => bss()}}.
-doc """
The station: the chip's description, the country the firmware took, the radio, `want`,
the failure memory, the scan in flight, the last scan's table with its verdicts, the
next backoff interval, the counts, the configuration and the refusal of the last read
of it, `none` once a read was taken.
""".
-type state() :: #{chip := none | erx_bwfm_talk:description(), country := none | country(),
                     conf := erx_wpa_conf:conf(), conf_refused := none | conf_refusal(),
                     radio := radio(), want := erx_wifi_choose:want(), memory := erx_wifi_memory:memory(),
                     scan := none | scan(), table := [{bss(), erx_wifi_choose:verdict()}],
                     backoff := pos_integer(), counts := erx_wifi_counts:counts()}.
-doc """
What the station reports: the chip's description or `none`, the country the firmware
took or `none`, the radio, `want`, the last scan's table with each BSS's verdict, and
the counts, the configuration's blocks and the refusal of its last read.
""".
-type view() :: #{chip := none | erx_bwfm_talk:description(), country := none | country(),
                  blocks := #{ssid() => erx_wifi_choose:block()}, conf_refused := none | conf_refusal(),
                  radio := up | {down, down() | starting}, want := erx_wifi_choose:want(),
                  table := [{bss(), erx_wifi_choose:verdict()}], counts := erx_wifi_counts:counts()}.

-doc "The station at its start: no chip, no country, no configuration, wanting any network.".
-spec new() -> state().
new() ->
    #{chip => none, country => none, radio => {down, no_country}, want => any,
      conf => #{country => none, blocks => #{}}, conf_refused => none,
      memory => erx_wifi_memory:new(), scan => none, table => [], backoff => ?ERX_WIFI_SCAN_MIN,
      counts => erx_wifi_counts:new()}.

-doc "The station after Event, and what the process is to do.".
-spec step(state(), event(), ctx()) -> {state(), [action()]}.
step(State, Event, Ctx) ->
    {Next, Actions} = event(Event, State, Ctx),
    {Next, Actions ++ credit(Event)}.

-doc "What the station reports of State.".
-spec view(state()) -> view().
view(#{chip := Chip, country := Country, radio := Radio, want := Want, table := Table, counts := Counts,
       conf := #{blocks := Blocks}, conf_refused := Refused}) ->
    #{chip => Chip, country => Country, radio => view_radio(Radio), want => Want, table => Table, counts => Counts,
      blocks => Blocks, conf_refused => Refused}.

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
event({scan_end, Ref, _End}, #{scan := #{ref := Ref, waiters := Waiters, found := Found}} = State, #{now := Now}) ->
    #{verdicts := Table} = erx_wifi_choose:choose(choice_view(State, table(Found), Now)),
    {Next, Timer} = backoff(State#{scan := none, table := Table}),
    {Next, Timer ++ replies(Waiters, ok)};
event({deadline, scan}, #{radio := up, scan := none, want := Want} = State, Ctx) when Want =/= none ->
    scan(State, [], Ctx);
event({deadline, chip}, #{chip := none, radio := {starting, _, Writers}} = State, _Ctx) ->
    {State#{radio := {down, no_country}}, replies(Writers, {error, etimedout})};
event({ctl, From, Command}, State, Ctx) ->
    ctl(Command, From, State, Ctx);
event({conf, Origin, Read}, State, _Ctx) ->
    configure(Origin, taken(Read), State);
event(_Unexpected, State, _Ctx) ->
    %% An indication the state does not wait for: a result or an end of a scan no
    %% longer in flight, an answer to no start, a deadline the state has outlived.
    {State, []}.

ctl(scan, From, #{radio := up, scan := none} = State, Ctx) ->
    scan(State, [From], Ctx);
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
ctl(reconfigure, From, State, _Ctx) ->
    {State, [{read_conf, From}]};
ctl(_Command, From, State, _Ctx) ->
    {State, replies([From], {error, enotsup})}.

%% The configuration Read gives: a missing file is the empty one.
taken({error, enoent}) -> {ok, #{country => none, blocks => #{}}};
taken({ok, Bytes}) -> erx_wpa_conf:parse(Bytes);
taken({error, Reason}) -> {error, {read, Reason}}.

%% A read configuration taken or refused, for the station's start or a reconfigure writer.
configure(Origin, {ok, #{country := Country} = Conf}, State) ->
    {Next, Actions} = configured_country(Country, cleared(Origin, State#{conf := Conf, conf_refused := none})),
    {Next, Actions ++ answered(Origin, ok)};
configure(Origin, {error, Refusal}, State) ->
    {State#{conf_refused := Refusal}, [{log, {conf_refused, Refusal}} | answered(Origin, {error, einval})]}.

%% A reconfigure starts the choice afresh: no failure remembered, every known network wanted.
cleared(start, State) -> State;
cleared(_From, State) -> State#{memory := erx_wifi_memory:new(), want := any}.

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

%% A scan started with its waiting writers. It is passive: no configuration block asks
%% to probe for its SSID.
scan(State, Waiters, #{ref := Ref}) ->
    {State#{scan := #{ref => Ref, waiters => Waiters, found => #{}}}, [{chip, {scan, Ref, #{ssids => []}}}]}.

%% The next scan's timer after a scan's end, the interval doubling up to its cap.
backoff(#{want := none} = State) ->
    {State, []};
backoff(#{backoff := Ms} = State) ->
    {State#{backoff := min(2 * Ms, ?ERX_WIFI_SCAN_MAX)}, [{timer, scan, Ms}]}.

%% Found with Bss merged in, and how many BSSIDs that dropped: a known BSSID keeps the
%% stronger report, a new one is kept while there is room and otherwise takes the
%% weakest one's place when it is stronger.
keep(#{bssid := Bssid, signal := Signal} = Bss, Found) ->
    case Found of
        #{Bssid := #{signal := Kept}} when Signal > Kept -> {Found#{Bssid := Bss}, 0};
        #{Bssid := _} -> {Found, 0};
        #{} when map_size(Found) < ?ERX_WIFI_BSS_MAX -> {Found#{Bssid => Bss}, 0};
        #{} ->
            case lists:min([{Weak, Id} || Id := #{signal := Weak} <- Found]) of
                {Weak, Weakest} when Weak < Signal -> {(maps:remove(Weakest, Found))#{Bssid => Bss}, 1};
                _ -> {Found, 1}
            end
    end.

%% The scan's table, strongest first, then by address.
table(Found) ->
    [Bss || {_, _, Bss} <- lists:sort([{-Signal, Id, Bss} || Id := #{signal := Signal} = Bss <- Found])].

%% The choice's view: the configuration's blocks, the names unavailable and no marks, as
%% nothing here asks the key holder.
choice_view(#{chip := #{cap := Cap, mfp := Mfp}, want := Want, memory := Memory, conf := #{blocks := Blocks}},
            Bsss, Now) ->
    #{blocks => Blocks, names => unavailable, marks => [], bsss => Bsss, memory => Memory, want => Want,
      chip => #{sae_ext => lists:member(<<"sae_ext">>, Cap), mfp => Mfp}, joined => none, now => Now}.

starters({starting, _, Writers}) -> Writers;
starters(_Radio) -> [].

replies(Writers, Answer) ->
    [{reply, From, Answer} || From <- Writers].

