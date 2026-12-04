%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_counts).
-moduledoc """
What the chip process and the station count, `/proc/wifi`'s counts (docs/design-wifi.md,
"Control and inspection"): each reason, a member of the inspection schema's
`wifi_count_reason`, with how many times it was counted.

This module is the counts' one owner. A producer holds a counts() it does not look
inside and counts only through bump/2 and add/3, which refuse a reason the schema does
not declare, so the counts hold at most one entry for each declared reason, the bound
of `/proc/wifi`'s list. merge/2 sums two producers' counts, and to_list/1 gives them
to the record sorted by reason name.
""".

-include("generated/erx_abi.hrl").

-export([new/0, bump/2, add/3, count/2, merge/2, to_list/1]).
-export_type([counts/0, reason/0]).

-doc "A member of `wifi_count_reason`, which `?ERX_IS_WIFI_COUNT_REASON` tests.".
-type reason() :: atom().
-doc "Each reason counted, with its count; a reason not yet counted is absent.".
-opaque counts() :: #{reason() => pos_integer()}.

-doc "No count yet.".
-spec new() -> counts().
new() ->
    #{}.

-doc "Counts with Reason counted once more.".
-spec bump(reason(), counts()) -> counts().
bump(Reason, Counts) ->
    add(Reason, 1, Counts).

-doc "Counts with Reason counted N times more; a reason not declared is a function_clause error.".
-spec add(reason(), non_neg_integer(), counts()) -> counts().
add(Reason, 0, Counts) when ?ERX_IS_WIFI_COUNT_REASON(Reason) ->
    Counts;
add(Reason, N, Counts) when ?ERX_IS_WIFI_COUNT_REASON(Reason), is_integer(N), N > 0 ->
    maps:update_with(Reason, fun(Count) -> Count + N end, N, Counts).

-doc "How many times Reason was counted.".
-spec count(reason(), counts()) -> non_neg_integer().
count(Reason, Counts) ->
    maps:get(Reason, Counts, 0).

-doc "Both counts, a reason's counts in each summed.".
-spec merge(counts(), counts()) -> counts().
merge(Counts, More) ->
    maps:merge_with(fun(_Reason, Count, Other) -> Count + Other end, Counts, More).

-doc "Each reason counted with its count, sorted by reason name.".
-spec to_list(counts()) -> [{reason(), pos_integer()}].
to_list(Counts) ->
    lists:sort(maps:to_list(Counts)).
