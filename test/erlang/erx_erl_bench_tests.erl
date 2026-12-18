%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the Erlang workload rows' guest (bench/erx_erl_bench.erl) on stock
%% OTP over scratch directories of the host. test/host/erx_erl_bench_test.rb writes the
%% generator's inputs into the working directory first (inputs/source.tar, its digest
%% list, the start .rel and a .rel naming an application no release holds) and names
%% the emulator's erl in ERX_ERL; its seeded runs replace the guest's source.

-module(erx_erl_bench_tests).

-include_lib("eunit/include/eunit.hrl").

-define(CLOCK, #{clock => <<"monotonic">>, frequency_hz => 1000000000}).
-define(SLOW, 600).

archive_rows_test_() ->
    {timeout, ?SLOW, fun() ->
        [Extract, Compile] = cells([cell(<<"tar-extract">>), cell(<<"compile">>)], #{}),
        ?assertEqual({<<"measured">>, 2, none}, measured(Extract)),
        ?assertEqual({<<"measured">>, 2, none}, measured(Compile))
    end}.

kv_fsync_reopens_every_key_test_() ->
    {timeout, ?SLOW, fun() ->
        [Kv] = cells([cell(<<"kv-fsync">>)], #{samples => 20}),
        ?assertEqual({<<"measured">>, 20, none}, measured(Kv))
    end}.

node_boots_to_its_ready_line_test_() ->
    {timeout, ?SLOW, fun() ->
        [Node] = cells([cell(<<"node">>, #{schedulers => 2})], #{}),
        ?assertEqual({<<"measured">>, 2, none}, measured(Node))
    end}.

%% A .rel naming an application the release does not hold makes no boot script.
node_of_a_release_that_cannot_boot_fails_test_() ->
    {timeout, ?SLOW, fun() ->
        [Node] = cells([cell(<<"node">>, #{schedulers => 2})], #{rel => <<"inputs/bad/erx_bench_start.rel">>}),
        ?assertMatch(#{status := <<"failed">>, reason := <<"systools made no boot script", _/binary>>}, Node)
    end}.

%% A part the system lacks is named before any sample: no parent for the table's
%% directory, a module out of the code path, no erl.
unsupported_parts_are_named_test() ->
    [Kv] = cells([cell(<<"kv-fsync">>)], #{data => <<"/nonexistent-erx-data">>}),
    ?assertEqual(#{status => <<"unsupported">>, reason => <<"no data directory">>},
                 maps:with([status, reason], Kv)),
    [Node] = cells([cell(<<"node">>, #{schedulers => 1})], #{erl => <<"/nonexistent-erx-erl">>}),
    ?assertEqual(#{status => <<"unsupported">>, reason => <<"no erl">>},
                 maps:with([status, reason], Node)),
    [Domain] = cells([cell(<<"node">>, #{schedulers => 1})], #{spec => #{}}),
    ?assertEqual(#{status => <<"unsupported">>, reason => <<"erx_domain not in the code path">>},
                 maps:with([status, reason], Domain)).

%% An empty digest list would let both archive rows pass over nothing.
empty_digest_list_fails_test() ->
    ok = filelib:ensure_path("scratch"),
    ok = file:write_file("scratch/empty.digests", <<>>),
    [Extract] = cells([cell(<<"tar-extract">>)], #{digests => <<"scratch/empty.digests">>}),
    ?assertEqual({<<"failed">>, 0, <<"the digest list is empty">>}, measured(Extract)).

every_cell_removes_its_directory_test_() ->
    {timeout, ?SLOW, fun() ->
        _ = cells([cell(<<"tar-extract">>), cell(<<"kv-fsync">>), cell(<<"node">>, #{schedulers => 1})], #{}),
        ?assertEqual({ok, []}, file:list_dir("scratch/tmp")),
        ?assertEqual({ok, []}, file:list_dir("scratch/data"))
    end}.

%% A cell that names schedulers-online runs with that many online, as wire's httpd does,
%% so compile has a cell at one scheduler on Linux's four-scheduler node as on erXos's
%% one; a count above the node's fails the cell, and the node keeps its own count.
compile_runs_at_its_cells_schedulers_test_() ->
    {timeout, ?SLOW, fun() ->
        Own = erlang:system_info(schedulers_online),
        Over = erlang:system_info(schedulers) + 1,
        [One, Above] = cells([cell(<<"compile">>, #{'schedulers-online' => 1}),
                              cell(<<"compile">>, #{'schedulers-online' => Over})], #{}),
        ?assertMatch({<<"measured">>, 2, none}, measured(One)),
        Reason = <<"the node has fewer than ", (integer_to_binary(Over))/binary, " schedulers">>,
        ?assertEqual({<<"failed">>, 0, Reason}, measured(Above)),
        ?assertEqual(Own, erlang:system_info(schedulers_online))
    end}.

cell(Operation) -> cell(Operation, #{}).
cell(Operation, Parameters) -> #{operation => Operation, parameters => Parameters}.

%% A cell's status, sample count and reason, which a failed assertion shows.
measured(#{status := Status, samples := Samples} = Cell) -> {Status, Samples, maps:get(reason, Cell, none)}.

cells(Declared, Given) ->
    ok = filelib:ensure_path("scratch/tmp"),
    ok = filelib:ensure_path("scratch/data"),
    Arguments = maps:merge(#{benchmark => <<"erl">>, warmup => 1, samples => 2, cells => Declared,
                             tmp => <<"scratch/tmp">>, data => <<"scratch/data">>,
                             archive => <<"inputs/source.tar">>, digests => <<"inputs/source.digests">>,
                             rel => <<"inputs/erx_bench_start.rel">>, erl => list_to_binary(os:getenv("ERX_ERL"))},
                           Given),
    erx_erl_bench:cells(Arguments, ?CLOCK).
