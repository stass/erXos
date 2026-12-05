%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_counts_tests).
-moduledoc """
The counts' one owner, erx_wifi_counts (docs/design-wifi.md, "Control and inspection"):
it counts only a declared reason and sums what it merges, and no producer of
`/proc/wifi`'s counts keeps a count map of its own.
""".

-include_lib("eunit/include/eunit.hrl").

%% The modules that hold counts: the chip process's cores, the chip process that merges
%% them, the station's core and the collector of `/proc/wifi`.
-define(HOLDERS, [erx_bwfm_bus, erx_bwfm_mlme, erx_bwfm_lend, erx_bwfm, erx_wifi_sta, erx_wifi_records, erx_wifi_join]).

%% Each declared reason counts; a count adds, adding none changes nothing, and the list
%% is sorted by reason name.
counting_test() ->
    {ok, {atoms, Declared}} = erx_schema:type(wifi_count_reason),
    All = lists:foldl(fun erx_wifi_counts:bump/2, erx_wifi_counts:new(), Declared),
    ?assertEqual([{Reason, 1} || Reason <- lists:sort(Declared)], erx_wifi_counts:to_list(All)),
    Once = erx_wifi_counts:bump(ready, erx_wifi_counts:new()),
    Thrice = erx_wifi_counts:add(port_closed, 3, Once),
    Counts = erx_wifi_counts:add(ready, 0, Thrice),
    ?assertEqual([{port_closed, 3}, {ready, 1}], erx_wifi_counts:to_list(Counts)),
    ?assertEqual(3, erx_wifi_counts:count(port_closed, Counts)),
    ?assertEqual(0, erx_wifi_counts:count(over_credit, Counts)).

%% A reason the schema does not declare is refused, so the counts never hold more
%% reasons than `/proc/wifi`'s list may.
an_undeclared_reason_is_refused_test() ->
    ?assertError(function_clause, erx_wifi_counts:bump(not_a_reason, erx_wifi_counts:new())),
    ?assertError(function_clause, erx_wifi_counts:add(not_a_reason, 0, erx_wifi_counts:new())).

%% A merge sums the counts of a reason both sides hold.
merge_sums_test() ->
    A = erx_wifi_counts:add(ready, 2, erx_wifi_counts:bump(bss_dropped, erx_wifi_counts:new())),
    B = erx_wifi_counts:add(ready, 3, erx_wifi_counts:bump(over_credit, erx_wifi_counts:new())),
    ?assertEqual([{bss_dropped, 1}, {over_credit, 1}, {ready, 5}],
                 erx_wifi_counts:to_list(erx_wifi_counts:merge(A, B))).

%% No holder builds a count map itself: none increments or sums a map's values, which
%% is the owner's job, and each reaches the owner.
no_holder_keeps_its_own_count_map_test() ->
    ?assertEqual([], [{Module, Call} || Module <- ?HOLDERS, Call <- calls(Module), counting(Call)]),
    ?assertEqual([], [Module || Module <- ?HOLDERS, not lists:any(fun owner/1, calls(Module))]).

counting({maps, update_with, _}) -> true;
counting({maps, merge_with, _}) -> true;
counting(_Call) -> false.

owner({erx_wifi_counts, _, _}) -> true;
owner(_Call) -> false.

%% Every remote call Module's compiled forms make, as {Module, Function, Arity}.
calls(Module) ->
    {ok, {Module, [{abstract_code, {raw_abstract_v1, Forms}}]}} = beam_lib:chunks(code:which(Module), [abstract_code]),
    remote(Forms).

remote({call, _, {remote, _, {atom, _, M}, {atom, _, F}}, Args}) ->
    [{M, F, length(Args)} | remote(Args)];
remote(Form) when is_tuple(Form) ->
    remote(tuple_to_list(Form));
remote(Forms) when is_list(Forms) ->
    lists:flatmap(fun remote/1, Forms);
remote(_Leaf) ->
    [].
