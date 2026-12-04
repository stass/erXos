%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_records).
-moduledoc """
The collector of `/proc/wifi` in the WiFi domain's runtime (docs/design-wifi.md, "Control
and inspection"; docs/design-live.md, "A path a configured domain serves"), which the
domain's inspection agent calls through erx_inspector for the paths the schema marks
`served_by wifi`.

`[wifi]` is the chip and the radio from the station's view (erx_wifi_station:view/1), and
the counts from the chip process (erx_bwfm:counts/1). The chip's attributes are its
description's fields: the id, the revision, the firmware's and the CLM's texts and `cap`'s
words, one space between them, as the bytes the firmware sent, which `/proc` and every
other sink escape, `mfp`,
and the address in its colon form with its source, `chip` or `random`. Before the
description has come each of them is `unknown`. The country, while none is set, is
`{error, unset}`; the radio is `up`, its reason `{error, unset}`, or `down` with its
reason: `no_country`, `starting`, `country_refused`, or `no_firmware` where the chip
process found no firmware configured. The counts are
each tagged reason as its words, `sdpcm checksum` for `{sdpcm, checksum}`, with its count,
in the words' order, and `keeper` names the chip process that counted them, since the
counts start again with it; the schema shows both to the machine-wide scope alone.

Each source is asked once per answer, within a third of inspect_agent_wait, so the agent
answers within the worker's wait: an answer missing past it is `{timeout, Wait}`, and a
process that is not running is `unknown`, for every attribute it would have given. The
record is checked whole by erx_schema:validate_record/1; the pure core, wifi/2, takes the
sources' answers as data.
""".

-export([collect/1, entries/1]).
-export([wifi/2]).
-export_type([answer/1]).

-include("generated/erx_abi.hrl").

-define(WAIT, (?ERX_INSPECT_AGENT_WAIT div 3)).

-doc "A source's answer, or what stands in for it.".
-type answer(T) :: {ok, T} | unknown | {timeout, pos_integer()}.

-doc "The record of Path, a path below `[wifi]` the schema declares.".
-spec collect([erx_schema:segment()]) -> {ok, erx_schema:record()}.
collect([wifi]) ->
    wifi(ask(fun() -> erx_wifi_station:view(?WAIT) end), ask(fun chip_counts/0)).

-doc "`[wifi]` has no listing below it.".
-spec entries([erx_schema:segment()]) -> {error, unsupported}.
entries(_Path) ->
    {error, unsupported}.

-doc "The record of `[wifi]` from the station's view Station and the chip process and its counts, Counts.".
-spec wifi(answer(erx_wifi_station:view()), answer({pid(), #{term() => pos_integer()}})) -> {ok, erx_schema:record()}.
wifi(Station, Counts) ->
    Attrs = maps:merge(station(Station), counts(Counts)),
    {ok, #{children := {literals, Children}}} = erx_schema:resolve([wifi]),
    {ok, _} = erx_schema:validate_record(#{schema => erx_schema:schema(), path => [wifi], kind => wifi, id => wifi,
                                           attrs => #{Key => {runtime, Value} || Key := Value <- Attrs},
                                           children => Children}).

%% The station's attributes: the chip's from its description, unknown before it has come;
%% the country and the radio from the station's own state.
station({ok, #{chip := Chip, country := Country, radio := Radio}}) ->
    maps:merge(chip(Chip), (radio(Radio))#{country => country(Country)});
station(Missed) when Missed =:= unknown; element(1, Missed) =:= timeout ->
    #{Key => Missed || Key <- [country, radio, radio_reason | chip_keys()]}.

country(none) -> {error, unset};
country(Country) -> {ok, Country}.

%% The radio and why it is down; an up radio has no reason.
radio(up) -> #{radio => {ok, up}, radio_reason => {error, unset}};
radio({down, Reason}) -> #{radio => {ok, down}, radio_reason => {ok, Reason}}.

chip(#{id := Id, rev := Rev, firmware := Firmware, clm := Clm, cap := Cap, mfp := Mfp,
       address := {Source, Mac}}) ->
    #{chip => {ok, Id}, revision => {ok, Rev}, firmware => {ok, Firmware}, clm => {ok, Clm},
      cap => {ok, iolist_to_binary(lists:join(<<" ">>, Cap))},
      mfp => {ok, Mfp}, address => {ok, erx_bwfm:address_text(Mac)}, address_source => {ok, Source}};
chip(none) ->
    #{Key => unknown || Key <- chip_keys()}.

chip_keys() ->
    [chip, revision, firmware, clm, cap, mfp, address, address_source].

%% The counts, each tagged reason as its words with its count, in the words' order.
counts({ok, {Keeper, Counts}}) ->
    #{counts => {ok, lists:sort([{words(Reason), Count} || Reason := Count <- Counts])},
      keeper => {ok, erx_inspector:proc_id(Keeper)}};
counts(Missed) ->
    #{counts => Missed, keeper => Missed}.

%% The chip process and its counts, the process named since its counts count from its start
%% (docs/design-live.md, "Which incarnation answered").
chip_counts() ->
    case whereis(erx_bwfm) of
        undefined -> exit(noproc);
        Chip -> {Chip, erx_bwfm:counts(?WAIT)}
    end.

words(Reason) when is_atom(Reason) -> atom_to_binary(Reason);
words({Layer, Reason}) -> <<(words(Layer))/binary, " ", (words(Reason))/binary>>.

%% One source's answer within ?WAIT: a process that is not running is unknown.
ask(Fun) ->
    try {ok, Fun()}
    catch
        exit:{timeout, _} -> {timeout, ?WAIT};
        exit:_ -> unknown
    end.
