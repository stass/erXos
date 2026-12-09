%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_blk_cache, the metadata cache (docs/design-storage.md, "The metadata
%% cache"): a model run against a fake medium, the charge against ETS's own report, a walk
%% that passes through probation, a stream of data held to its share apart from the
%% metadata, a data share of 0 kept for one step, protected ordered by first hit since
%% the trim, the cost of a hit and of a trim after no change in ETS calls, a hit that
%% copies no entry, and the tables' privacy.
%% Each has the seeded fault of test/host/erx_blk_cache_test.rb that must fail it.
-module(erx_blk_cache_tests).

-include_lib("eunit/include/eunit.hrl").

-define(BLOCK, 4096).
%% A first byte of 255 is what the test kinds' decoders refuse.
-define(BAD, 255).

%% Two metadata kinds and a data kind, each decoding a block to a different form.
kinds() ->
    #{meta => {metadata, fun(<<?BAD, _/binary>>) -> {error, bad}; (<<Tag, _/binary>>) -> {ok, {tag, Tag}} end},
      other => {metadata, fun(<<_, Second, _/binary>>) -> {ok, {second, Second}} end},
      data => {data, fun(Bytes) -> {ok, byte_size(Bytes)} end},
      raw => {metadata, fun(Bytes) -> {ok, Bytes} end},
      big => {metadata, fun(<<Tag, _/binary>>) -> {ok, lists:seq(Tag, Tag + 999)} end}}.

%% A cache of ShareBlocks of metadata and DataBlocks of data, by default none.
new(ShareBlocks) -> new(ShareBlocks, 0).

new(ShareBlocks, DataBlocks) ->
    erx_blk_cache:new(#{kinds => kinds(), shares => #{metadata => ShareBlocks * ?BLOCK, data => DataBlocks * ?BLOCK}}).

block(Tag, Second) -> <<Tag, Second, 0:((?BLOCK - 2) * 8)>>.

decode(Kind, Bytes) ->
    {_, Decoder} = maps:get(Kind, kinds()),
    Decoder(Bytes).

%% The cache's form of Kind at Address, read from Medium on a miss: the form, and the
%% reads made, 0 or 1.
read(Cache, Medium, Address, Kind) ->
    case erx_blk_cache:form(Cache, Address, Kind) of
        miss ->
            erx_blk_cache:admit(Cache, {Address, Kind}, maps:get(Address, Medium)),
            {erx_blk_cache:form(Cache, Address, Kind), 1};
        Form ->
            {Form, 0}
    end.

%% The two tables this process made for a cache, as ETS lists them.
tables() ->
    [T || T <- ets:all(), lists:member(ets:info(T, name), [erx_blk_cache_entries, erx_blk_cache_order]),
          ets:info(T, owner) =:= self()].

%%% A model run

%% Random reads, writes, discards and trims over 32 addresses through a cache of 8 blocks
%% of metadata and 4 of data: after every step each entry's bytes are the medium's and each
%% form its decoder's answer for them, and the charge is the blocks' bytes and the tables'
%% memory; after every trim it is within the two shares.
model_run_test() ->
    rand:seed(exsss, {1, 2, 3}),
    Cache = new(8, 4),
    Medium = maps:from_list([{A, block(A rem 7, 0)} || A <- lists:seq(0, 31)]),
    lists:foldl(fun(_, M) -> model_step(Cache, M) end, Medium, lists:seq(1, 2000)).

model_step(Cache, Medium) ->
    Address = rand:uniform(32) - 1,
    Kind = lists:nth(rand:uniform(3), [meta, other, data]),
    Next = case rand:uniform(10) of
               N when N =< 5 ->
                   read(Cache, Medium, Address, Kind),
                   Medium;
               N when N =< 8 ->
                   %% A write's block arrives as part of its run.
                   Bytes = block(rand:uniform(256) - 1, rand:uniform(256) - 1),
                   <<_:?BLOCK/binary, Written:?BLOCK/binary>> = <<0:(?BLOCK * 8), Bytes/binary>>,
                   erx_blk_cache:written(Cache, Address, Kind, Written),
                   Medium#{Address := Bytes};
               9 ->
                   Count = rand:uniform(4),
                   erx_blk_cache:discarded(Cache, Address, Count),
                   maps:merge(Medium, maps:from_list([{A, block(0, 0)} || A <- lists:seq(Address, Address + Count - 1),
                                                                          is_map_key(A, Medium)]));
               10 ->
                   erx_blk_cache:trim(Cache),
                   ?assert(erx_blk_cache:charge(Cache) =< 12 * ?BLOCK),
                   Medium
           end,
    Entries = erx_blk_cache:entries(Cache),
    [begin
         ?assertEqual(maps:get(A, Next), Bytes),
         [?assertEqual(decode(K, Bytes), Form) || K := Form <- Forms]
     end || {A, Bytes, Forms} <- Entries],
    Words = lists:sum([ets:info(T, memory) || T <- tables()]),
    ?assertEqual(lists:sum([byte_size(B) || {_, B, _} <- Entries]) + Words * erlang:system_info(wordsize),
                 erx_blk_cache:charge(Cache)),
    Next.

%%% Scans

%% A block in use, used in two steps so it is protected, is read once while walks of ten
%% times the share, each block in a step of its own, pass between its later uses.
walk_passes_through_probation_test() ->
    Cache = new(16),
    Hot = 1000000,
    Medium = maps:from_list([{A, block(1, 0)} || A <- [Hot | lists:seq(0, 159)]]),
    Reads = lists:sum([begin
                           {_, Read} = read(Cache, Medium, Hot, meta),
                           erx_blk_cache:trim(Cache),
                           read(Cache, Medium, Hot, meta),
                           erx_blk_cache:trim(Cache),
                           [begin read(Cache, Medium, A, meta), erx_blk_cache:trim(Cache) end
                            || A <- lists:seq(0, 159)],
                           Read
                       end || _ <- lists:seq(1, 5)]),
    ?assertEqual(1, Reads).

%% Forms far larger than their blocks still leave probation room: protected is held to its
%% part of the share by weight, so each new block used in two steps is read once.
large_forms_leave_probation_room_test() ->
    Cache = erx_blk_cache:new(#{kinds => kinds(), shares => #{metadata => 100 * 1024, data => 0}}),
    Medium = maps:from_list([{A, block(A, 0)} || A <- lists:seq(1, 10)]),
    Reads = lists:sum([begin
                           {_, First} = read(Cache, Medium, A, big),
                           erx_blk_cache:trim(Cache),
                           {_, Second} = read(Cache, Medium, A, big),
                           erx_blk_cache:trim(Cache),
                           First + Second
                       end || A <- lists:seq(1, 10)]),
    ?assertEqual(10, Reads).

%% A stream of data blocks, each read once in a step of its own, ten times the data
%% share: after each trim the data held is within its share, and the metadata read before
%% the stream, in use in every step, is never read again.
data_stream_keeps_its_share_and_evicts_no_metadata_test() ->
    Cache = new(16, 8),
    Hot = lists:seq(1000000, 1000003),
    Stream = lists:seq(0, 79),
    Medium = maps:from_list([{A, block(1, 0)} || A <- Hot ++ Stream]),
    [read(Cache, Medium, A, meta) || A <- Hot],
    erx_blk_cache:trim(Cache),
    Reads = lists:sum([begin
                           Again = lists:sum([element(2, read(Cache, Medium, H, meta)) || H <- Hot]),
                           read(Cache, Medium, A, data),
                           erx_blk_cache:trim(Cache),
                           Data = [X || {X, _, _} <- erx_blk_cache:entries(Cache), X < 1000000],
                           ?assert(length(Data) =< 8),
                           Again
                       end || A <- Stream]),
    ?assertEqual(0, Reads).

%% A data block read in one step is read from the cache in a later one, and a write over it
%% is what the next read gets.
data_block_is_kept_and_replaced_by_a_write_test() ->
    Cache = new(16, 8),
    Medium = #{7 => block(1, 2)},
    ?assertEqual({{ok, ?BLOCK}, 1}, read(Cache, Medium, 7, data)),
    erx_blk_cache:trim(Cache),
    ?assertEqual({{ok, ?BLOCK}, 0}, read(Cache, Medium, 7, data)),
    erx_blk_cache:written(Cache, 7, data, block(3, 4)),
    erx_blk_cache:trim(Cache),
    ?assertEqual([{7, block(3, 4), #{}}], erx_blk_cache:entries(Cache)).

%% With a data share of 0 a data block is gone after the trim that ends its step.
data_block_with_no_share_leaves_at_trim_test() ->
    Cache = new(16),
    Medium = #{7 => block(1, 2)},
    ?assertEqual({{ok, ?BLOCK}, 1}, read(Cache, Medium, 7, data)),
    ?assertEqual({ok, ?BLOCK}, erx_blk_cache:form(Cache, 7, data)),
    erx_blk_cache:trim(Cache),
    ?assertEqual(miss, erx_blk_cache:form(Cache, 7, data)).

%% A refused decode is the form until the next trim, and then the block is read again.
failure_leaves_at_trim_test() ->
    Cache = new(16),
    Medium = #{3 => block(?BAD, 0)},
    ?assertEqual({{error, bad}, 1}, read(Cache, Medium, 3, meta)),
    ?assertEqual({error, bad}, erx_blk_cache:form(Cache, 3, meta)),
    erx_blk_cache:trim(Cache),
    ?assertEqual(miss, erx_blk_cache:form(Cache, 3, meta)).

%% A written block has no form until its first use, which decodes the written bytes.
written_block_decodes_at_first_use_test() ->
    Cache = new(16),
    erx_blk_cache:admit(Cache, {5, meta}, block(1, 0)),
    erx_blk_cache:written(Cache, 5, meta, block(2, 9)),
    ?assertEqual([{5, block(2, 9), #{}}], erx_blk_cache:entries(Cache)),
    ?assertEqual({ok, {second, 9}}, erx_blk_cache:form(Cache, 5, other)),
    ?assertEqual({ok, {tag, 2}}, erx_blk_cache:form(Cache, 5, meta)).

%% A block that arrives as part of a run is copied before it is decoded, so neither it nor
%% a form referring into it keeps the run alive.
admitted_block_keeps_no_run_alive_test() ->
    Cache = new(16),
    <<_:?BLOCK/binary, Block:?BLOCK/binary, _/binary>> = binary:copy(<<0:(16 * ?BLOCK * 8)>>),
    erx_blk_cache:admit(Cache, {1, raw}, Block),
    {ok, Form} = erx_blk_cache:form(Cache, 1, raw),
    [{1, Bytes, _}] = erx_blk_cache:entries(Cache),
    ?assertEqual([?BLOCK, ?BLOCK], [binary:referenced_byte_size(B) || B <- [Bytes, Form]]).

%%% A hit's cost

%% 1,000 hits on a protected entry after a trim make one lookup of the entry and one read
%% of the mark each, and one move in the order, the first hit's: a hit on an entry moved
%% since the last trim makes no move. Counted by call counts on the ets functions the
%% module calls.
hit_cost_test() ->
    Cache = new(16),
    erx_blk_cache:admit(Cache, {1, meta}, block(1, 0)),
    erx_blk_cache:trim(Cache),
    %% A use in a later step than the read promotes it, and the trim after that ends
    %% the step.
    {ok, _} = erx_blk_cache:form(Cache, 1, meta),
    erx_blk_cache:trim(Cache),
    Counted = [{ets, lookup, 2}, {ets, lookup_element, 3}, {ets, insert, 2}, {ets, delete, 2},
               {ets, update_element, 3}],
    [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- Counted],
    [{ok, {tag, 1}} = erx_blk_cache:form(Cache, 1, meta) || _ <- lists:seq(1, 1000)],
    Counts = [{F, element(2, erlang:trace_info(MFA, call_count))} || {_, F, _} = MFA <- Counted],
    [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- Counted],
    ?assertEqual([{lookup, 1000}, {lookup_element, 1000}, {insert, 1}, {delete, 1},
                  {update_element, 1}], Counts).

%% The first hits after a trim on 1,000 protected entries whose forms are far larger than
%% their blocks make one ETS allocation each, the order row of the move: the entry is
%% updated in place, never copied into a new allocation of the table, which would make
%% 2,000. The bound leaves room for another process's few allocations in ETS during the
%% hits.
hit_copies_no_entry_test() ->
    Cache = new(8192),
    Addresses = lists:seq(1, 1000),
    [erx_blk_cache:admit(Cache, {A, big}, block(1, 0)) || A <- Addresses],
    erx_blk_cache:trim(Cache),
    [{ok, _} = erx_blk_cache:form(Cache, A, big) || A <- Addresses],
    erx_blk_cache:trim(Cache),
    Before = ets_allocations(),
    [{ok, [1 | _]} = erx_blk_cache:form(Cache, A, big) || A <- Addresses],
    Allocations = ets_allocations() - Before,
    ?assert(Allocations >= 1000 andalso Allocations < 1100, Allocations).

%% The allocations and reallocations ETS has made in all its allocator instances.
ets_allocations() ->
    lists:sum([Giga * 1000000000 + Calls
               || {instance, _, Info} <- erlang:system_info({allocator, ets_alloc}),
                  {calls, AllCalls} <- Info, {Call, Giga, Calls} <- AllCalls,
                  Call =:= ets_alloc orelse Call =:= ets_realloc]).

%% 1,000 steps that each hit a protected entry and then trim: the hits change no counter,
%% so each trim makes one ETS read and nothing else, the mark stays, and only the first
%% hit moves the entry; a trim after a change still evicts to the share.
unchanged_trim_cost_test() ->
    Cache = new(4),
    erx_blk_cache:admit(Cache, {1, meta}, block(1, 0)),
    erx_blk_cache:trim(Cache),
    {ok, _} = erx_blk_cache:form(Cache, 1, meta),
    erx_blk_cache:trim(Cache),
    Counted = [{ets, lookup, 2}, {ets, lookup_element, 3}, {ets, insert, 2}, {ets, delete, 2},
               {ets, update_element, 3}, {ets, update_counter, 3}, {ets, next, 2}, {ets, info, 2},
               {ets, take, 2}],
    [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- Counted],
    [begin {ok, {tag, 1}} = erx_blk_cache:form(Cache, 1, meta), erx_blk_cache:trim(Cache) end
     || _ <- lists:seq(1, 1000)],
    Counts = [{F, element(2, erlang:trace_info(MFA, call_count))} || {_, F, _} = MFA <- Counted],
    [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- Counted],
    ?assertEqual([{lookup, 1000}, {lookup_element, 2000}, {insert, 1}, {delete, 1},
                  {update_element, 1}, {update_counter, 0}, {next, 0}, {info, 0}, {take, 0}],
                 Counts),
    [erx_blk_cache:admit(Cache, {A, meta}, block(A, 0)) || A <- lists:seq(2, 5)],
    erx_blk_cache:trim(Cache),
    ?assert(erx_blk_cache:charge(Cache) =< 4 * ?BLOCK).

%% Protected is ordered by first hit since the trim: of two protected blocks hit in one
%% step, A, then B, then A again, A is the one a promotion past three quarters of the
%% share sends back to probation, and a walk then evicts it. Each big entry weighs about
%% 20 KiB and the empty tables about 4.3 KiB, so two entries fit protected's 54 KiB and
%% three do not, and all three with a walk block fit the 72 KiB share; the reads of the
%% second and third steps, all from the cache, confirm it.
protected_is_ordered_by_first_hit_test() ->
    Cache = new(18),
    Medium = maps:from_list([{A, block(A, 0)} || A <- lists:seq(1, 7)]),
    [read(Cache, Medium, A, big) || A <- [1, 2, 3]],
    erx_blk_cache:trim(Cache),
    [{_, 0}, {_, 0}] = [read(Cache, Medium, A, big) || A <- [1, 2]],
    erx_blk_cache:trim(Cache),
    [{_, 0}, {_, 0}, {_, 0}, {_, 0}] = [read(Cache, Medium, A, big) || A <- [1, 2, 1, 3]],
    erx_blk_cache:trim(Cache),
    [begin read(Cache, Medium, A, meta), erx_blk_cache:trim(Cache) end || A <- lists:seq(4, 7)],
    ?assertEqual([1, 0], [element(2, read(Cache, Medium, A, big)) || A <- [1, 2]]).

%% A form decoded onto held entries changes no segment but grows the charge, and the next
%% trim evicts to the share.
reweigh_is_seen_by_the_next_trim_test() ->
    Cache = new(4),
    [erx_blk_cache:admit(Cache, {A, meta}, block(A, 0)) || A <- lists:seq(1, 2)],
    erx_blk_cache:trim(Cache),
    ?assertEqual(2, length(erx_blk_cache:entries(Cache))),
    [{ok, _} = erx_blk_cache:form(Cache, A, big) || A <- lists:seq(1, 2)],
    ?assert(erx_blk_cache:charge(Cache) > 4 * ?BLOCK),
    erx_blk_cache:trim(Cache),
    ?assert(erx_blk_cache:charge(Cache) =< 4 * ?BLOCK).

%%% Privacy

%% A cache made by one process cannot be read by another.
other_process_is_refused_test() ->
    Cache = new(16),
    erx_blk_cache:admit(Cache, {1, meta}, block(1, 0)),
    Self = self(),
    spawn(fun() ->
                  Answer = try erx_blk_cache:form(Cache, 1, meta) catch error:Reason -> {error, Reason} end,
                  Self ! {read, Answer}
          end),
    receive {read, Answer} -> ?assertEqual({error, badarg}, Answer) end.
