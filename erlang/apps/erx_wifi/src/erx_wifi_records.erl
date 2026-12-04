%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_records).
-moduledoc """
The collector of `/proc/wifi` in the WiFi domain's runtime (docs/design-wifi.md, "Control
and inspection"; docs/design-live.md, "A path a configured domain serves"), which the
domain's inspection agent calls through erx_inspector for the paths the schema marks
`served_by wifi`.

* `[wifi]` is the chip, the radio and `want` from the station's view
  (erx_wifi_station:view/1), and the counts from the chip process (erx_bwfm:counts/1)
  and the station. The chip's attributes are its description's fields: the id, the
  revision, the firmware's and the CLM's texts and `cap`'s words, one space between
  them, as the bytes the firmware sent, which `/proc` and every other sink escape,
  `mfp`, and the address in its colon form with its source, `chip` or `random`. Before
  the description has come each of them is `unknown`. The country, while none is set,
  is `{error, unset}`; the radio is `up`, its reason `{error, unset}`, or `down` with
  its reason: `no_country`, `starting`, `country_refused`, or `no_firmware` where the
  chip process found no firmware configured. `want` is shown as the station holds it:
  `any`, `none`, or `only` or `open` and the SSID. The counts are the chip process's
  and the station's `bss_dropped`, each tagged reason as its words, `sdpcm checksum`
  for `{sdpcm, checksum}`, with its count, in the words' order. `keeper` names the
  chip process. The counts start again with it, and with the station too, since the
  supervisor starts and ends the two together. The schema shows the counts and
  `keeper` to the machine-wide scope alone.
* `[wifi, scan]` lists the station's last scan, strongest first, one record a BSS
  keyed by its address in colon form, and `[wifi, scan, Address]` is that BSS: its
  SSID and its element bytes as the access point sent them, which every sink escapes;
  its channel, signal, noise, beacon interval, capability field and rates' octets; and
  its verdict as the choice's words, as of the scan's end. The schema shows the verdict
  to the machine-wide scope alone. Before the first scan the listing is empty.

Each source is asked once per answer, within a third of inspect_agent_wait, so the agent
answers within the worker's wait: an answer missing past it is `{timeout, Wait}`, and a
process that is not running is `unknown`, for every attribute it would have given. A
listing whose station does not answer is partial and empty, and a BSS of it
`{error, failed}`, statuses the inspection worker takes. Every record is checked whole by
erx_schema:validate_record/1; the pure cores, wifi/2 and scan/1, take the sources'
answers as data.
""".

-export([collect/1, entries/1]).
-export([wifi/2, scan/1]).
-export_type([answer/1]).

-include("generated/erx_abi.hrl").

-define(WAIT, (?ERX_INSPECT_AGENT_WAIT div 3)).

-doc "A source's answer, or what stands in for it.".
-type answer(T) :: {ok, T} | unknown | {timeout, pos_integer()}.

-doc "The record of Path, a path below `[wifi]` the schema declares.".
-spec collect([erx_schema:segment()]) -> {ok, erx_schema:record()} | {error, scope | failed}.
collect([wifi]) ->
    wifi(view(), ask(fun chip_counts/0));
collect([wifi, scan] = Path) ->
    erx_inspector:listing(Path, entries(Path));
collect([wifi, scan, Address]) ->
    case view() of
        {ok, #{table := Table}} ->
            case [bss(Bss, Verdict) || {#{bssid := Bssid} = Bss, Verdict} <- Table,
                                       erx_bwfm:address_text(Bssid) =:= Address] of
                [Record] -> {ok, Record};
                [] -> {error, scope}
            end;
        _Missed ->
            {error, failed}
    end.

-doc "The records of the entries of the listing at Path: the last scan's BSSs.".
-spec entries([erx_schema:segment()]) -> {ok | partial, [erx_schema:record()]} | {error, unsupported}.
entries([wifi, scan]) ->
    scan(view());
entries(_Path) ->
    {error, unsupported}.

-doc "The record of `[wifi]` from the station's view Station and the chip process and its counts, Counts.".
-spec wifi(answer(erx_wifi_station:view()), answer({pid(), #{term() => pos_integer()}})) -> {ok, erx_schema:record()}.
wifi(Station, Counts) ->
    Attrs = maps:merge(station(Station), counts(Station, Counts)),
    {ok, #{children := {literals, Children}}} = erx_schema:resolve([wifi]),
    {ok, _} = erx_schema:validate_record(#{schema => erx_schema:schema(), path => [wifi], kind => wifi, id => wifi,
                                           attrs => #{Key => {runtime, Value} || Key := Value <- Attrs},
                                           children => Children}).

-doc """
The records of the last scan's BSSs in the station's view Station, in the table's order;
with no view, none, and the listing partial.
""".
-spec scan(answer(erx_wifi_station:view())) -> {ok | partial, [erx_schema:record()]}.
scan({ok, #{table := Table}}) ->
    {ok, [bss(Bss, Verdict) || {Bss, Verdict} <- Table]};
scan(_Missed) ->
    {partial, []}.

%% The station's view, asked once for the answer.
view() ->
    ask(fun() -> erx_wifi_station:view(?WAIT) end).

%% The station's attributes: the chip's from its description, unknown before it has come;
%% the country, the radio and `want` from the station's own state.
station({ok, #{chip := Chip, country := Country, radio := Radio, want := Want}}) ->
    maps:merge(chip(Chip), (radio(Radio))#{country => country(Country), want => {ok, want(Want)}});
station(Missed) when Missed =:= unknown; element(1, Missed) =:= timeout ->
    #{Key => Missed || Key <- [country, radio, radio_reason, want | chip_keys()]}.

country(none) -> {error, unset};
country(Country) -> {ok, Country}.

%% The radio and why it is down; an up radio has no reason.
radio(up) -> #{radio => {ok, up}, radio_reason => {error, unset}};
radio({down, Reason}) -> #{radio => {ok, down}, radio_reason => {ok, Reason}}.

want(any) -> <<"any">>;
want(none) -> <<"none">>;
want({Which, Ssid}) when Which =:= only; Which =:= open -> <<(atom_to_binary(Which))/binary, " ", Ssid/binary>>.

chip(#{id := Id, rev := Rev, firmware := Firmware, clm := Clm, cap := Cap, mfp := Mfp,
       address := {Source, Mac}}) ->
    #{chip => {ok, Id}, revision => {ok, Rev}, firmware => {ok, Firmware}, clm => {ok, Clm},
      cap => {ok, iolist_to_binary(lists:join(<<" ">>, Cap))},
      mfp => {ok, Mfp}, address => {ok, erx_bwfm:address_text(Mac)}, address_source => {ok, Source}};
chip(none) ->
    #{Key => unknown || Key <- chip_keys()}.

chip_keys() ->
    [chip, revision, firmware, clm, cap, mfp, address, address_source].

%% The counts, the chip process's and the station's, each tagged reason as its words with
%% its count, in the words' order. They are whole only when both sources answered, and
%% otherwise the missing source's status. The station's one key, `bss_dropped`, is none of
%% the chip process's, so the merge loses nothing. `keeper` is the chip process's alone.
counts({ok, #{counts := Station}}, {ok, {Keeper, Chip}}) ->
    #{counts => {ok, lists:sort([{words(Reason), Count} || Reason := Count <- maps:merge(Chip, Station)])},
      keeper => {ok, erx_inspector:proc_id(Keeper)}};
counts(Missed, {ok, {Keeper, _Chip}}) ->
    #{counts => Missed, keeper => {ok, erx_inspector:proc_id(Keeper)}};
counts(_Station, Missed) ->
    #{counts => Missed, keeper => Missed}.

%% The chip process and its counts, the process named since its counts count from its start
%% (docs/design-live.md, "Which incarnation answered").
chip_counts() ->
    case whereis(erx_bwfm) of
        undefined -> exit(noproc);
        Chip -> {Chip, erx_bwfm:counts(?WAIT)}
    end.

%% A count's tag as words: atoms, and the firmware status numbers the seam's core counts by
%% (erx_bwfm_mlme's counted/1, `escan_status 5`), in decimal.
words(Reason) when is_atom(Reason) -> atom_to_binary(Reason);
words(Status) when is_integer(Status) -> integer_to_binary(Status);
words({Layer, Reason}) -> <<(words(Layer))/binary, " ", (words(Reason))/binary>>.

%% The record of a scanned BSS with its verdict, keyed by its address in colon form.
bss(#{bssid := Bssid, ssid := Ssid, channel := Channel, signal := Signal, noise := Noise, beacon := Beacon,
      capability := Capability, rates := Rates, elements := Elements}, Verdict) ->
    Address = erx_bwfm:address_text(Bssid),
    Attrs = #{bssid => Address, ssid => Ssid, channel => Channel, signal => Signal, noise => Noise,
              beacon => Beacon, capability => Capability, rates => binary_to_list(Rates), elements => Elements,
              verdict => verdict(Verdict)},
    {ok, Record} = erx_schema:validate_record(#{schema => erx_schema:schema(), path => [wifi, scan, Address],
                                                kind => wifi_bss, id => Address,
                                                attrs => #{Key => {runtime, {ok, Value}} || Key := Value <- Attrs},
                                                children => []}),
    Record.

%% A verdict as the choice's words; a hold without its end, a time of the station's clock.
verdict(Word) when is_atom(Word) -> atom_to_binary(Word);
verdict({candidate, Akm, Pmf}) -> spaced([candidate, Akm, Pmf]);
verdict({held, Hold, _Until}) -> spaced([held, Hold]);
verdict({refused, Reason}) -> spaced([refused, Reason]).

spaced(Words) ->
    iolist_to_binary(lists:join(<<" ">>, [atom_to_binary(Word) || Word <- Words])).

%% One source's answer within ?WAIT: a process that is not running is unknown.
ask(Fun) ->
    try {ok, Fun()}
    catch
        exit:{timeout, _} -> {timeout, ?WAIT};
        exit:_ -> unknown
    end.
