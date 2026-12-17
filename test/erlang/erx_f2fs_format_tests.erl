%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_format_tests).
-moduledoc """
EUnit cases for erx_f2fs_format (docs/design-f2fs.md, "Formatting a volume"
and "Unit and property tests"): a fresh volume mounts read-write in erXos's
own mount, every table check passing, and its root lists only "." and "..";
over generated geometries, from the smallest partition the format takes to
8 GiB, the plan writes only inside the partition, in its four phases, with
the partition stamp first over both superblock blocks and the second copy
before the first, the format's last write, one segment a section, segment 0 on an absolute segment boundary of the
medium, each log in its own section and the SIT's valid blocks exactly the
main-area blocks the plan fills; and on the Pi 4's data partition
erx_f2fs:format/2 writes those blocks alone, in as few requests as its
window allows, with one flush a phase, holding at each write its plan
and that one request alone. Whether
Linux's fsck.f2fs and mount accept the volume is the oracle guest's check.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(BLOCK, 4096).
-define(SECTOR, 512).
%% The most needs a step of these tests answers in (erx_f2fs_cached).
-define(ROUNDS, 16).
-define(SEGMENT_SECTORS, 4096).
-define(MIB_SECTORS, 2048).
-define(ALLOWANCE, (64 bsl 20)).

options() -> #{version => 16#2468ace1, uuid => binary:copy(<<16#5a>>, 16), time => 1700000000}.

%% The data partition as the medium packs it, and the vault's.
data() -> #{start => ?ERX_MEDIUM_DATA_START, sectors => ?ERX_MEDIUM_DATA_SECTORS_MIN}.
vault() -> #{start => ?ERX_MEDIUM_VAULT_START, sectors => ?ERX_MEDIUM_VAULT_SECTORS}.

%% The final content of every block the plan writes: a later phase's
%% block over an earlier one's.
written(Plan) ->
    lists:foldl(fun({Address, Block}, Blocks) -> Blocks#{Address => Block} end, #{},
                lists:append(Plan)).

%% Mounts the written blocks as the volume process does; a block the plan
%% left unwritten holds an earlier volume's bytes, so the mount, readdir and
%% lookup may ask only for written blocks, each once.
mount(Partition, Blocks) ->
    erx_f2fs_cached:mounted(fun(Given) -> erx_f2fs_mount:mount(Partition, ?ALLOWANCE, Given) end, written_only(Blocks), ?ROUNDS).

%% The medium of the written blocks, which a need may name only them of.
written_only(Blocks) ->
    fun(Addresses) ->
            ?assertEqual([], [A || A <- Addresses, not is_map_key(A, Blocks)]),
            maps:with(Addresses, Blocks)
    end.

%% A fresh volume on the data partition mounts read-write, and its root
%% is an empty directory: "." and ".." alone, both the root.
a_fresh_volume_mounts_read_write_with_an_empty_root_test() ->
    #{sectors := Sectors} = Geometry = data(),
    {ok, Plan} = erx_f2fs_format:plan(Geometry, options()),
    Blocks = written(Plan),
    {ok, #{mode := Mode, root := Root, orphans := Orphans} = Volume} = mount(Sectors div 8, Blocks),
    ?assertEqual(read_write, Mode),
    ?assertEqual([], Orphans),
    ?assertMatch({ok, {[#{name := <<".">>, ino := 3, position := 0},
                        #{name := <<"..">>, ino := 3, position := 1}], done}},
                 erx_f2fs_cached:answered(Volume, fun(Given) -> erx_f2fs_core:readdir(Volume, Root, 0, Given) end,
                                          written_only(Blocks), ?ROUNDS)),
    ?assertEqual({ok, none},
                 erx_f2fs_cached:answered(Volume, fun(Given) -> erx_f2fs_core:lookup(Volume, Root, <<"absent">>, Given) end,
                                          written_only(Blocks), ?ROUNDS)).

%% Pack 2 is a whole pack at version 0, as mkfs.f2fs writes one ([T 28]):
%% its header and its copy pass the checksum checks and carry one version, so a
%% mount finds both packs valid and takes pack 1, the later. A zeroed
%% header names its checksum at offset 0, which Linux's mount reports as
%% "invalid crc_offset: 0".
pack_2_is_a_valid_pack_at_version_0_test() ->
    #{sectors := Sectors} = Geometry = data(),
    #{cp_blkaddr := Pack1} = superblock(Geometry),
    {ok, Plan} = erx_f2fs_format:plan(Geometry, options()),
    Blocks = written(Plan),
    Pack2 = Pack1 + ?SEGMENT_SECTORS div 8,
    {ok, #{checkpoint_ver := 0, cp_pack_total_block_count := Total}} =
        erx_f2fs_codec:checkpoint(maps:get(Pack2, Blocks)),
    ?assertMatch({ok, #{checkpoint_ver := 0}},
                 erx_f2fs_codec:checkpoint_copy(maps:get(Pack2 + Total - 1, Blocks))),
    ?assertMatch({ok, #{pack := Pack1}}, mount(Sectors div 8, Blocks)).

%% The data partition's segment 0 is 2 MiB in, at 592 MiB.
the_data_partitions_segment0_is_at_592_mib_test() ->
    ?assertMatch(#{segment0_blkaddr := 512}, superblock(data())).

superblock(Geometry) ->
    {ok, [_, _, [{1, Block}], [{0, Block}]]} = erx_f2fs_format:plan(Geometry, options()),
    {ok, Super} = erx_f2fs_codec:superblock(Block),
    Super.

%% The smallest partition the format takes has 20 main segments, 56 MiB at
%% the data partition's start; one block less is refused.
the_smallest_partition_holds_twenty_main_sections_test() ->
    Smallest = #{start => ?ERX_MEDIUM_DATA_START, sectors => 56 * ?MIB_SECTORS},
    ?assertMatch(#{segment_count_main := 20}, superblock(Smallest)),
    ?assertEqual({error, {geometry, too_small}},
                 erx_f2fs_format:plan(Smallest#{sectors := 56 * ?MIB_SECTORS - 8}, options())).

refusals_test_() ->
    [?_assertEqual({error, Failure}, erx_f2fs_format:plan(Geometry, maps:merge(options(), Options)))
     || {Geometry, Options, Failure} <-
            [{(data())#{start := ?ERX_MEDIUM_DATA_START + 1}, #{}, {geometry, start}},
             {(data())#{sectors := 0}, #{}, {geometry, too_small}},
             {data(), #{version => 16#2468ace0}, {options, version}},
             {data(), #{version => 1 bsl 31 + 1}, {options, version}},
             {data(), #{uuid => <<1, 2, 3>>}, {options, uuid}},
             {data(), #{time => -1}, {options, time}}]].

%%% Properties over geometries

%% Explicit geometries at the start of the data partition, of the vault
%% and on no segment boundary, and generated ones from the smallest
%% partition to 8 GiB and starts to 4 GiB.
geometries() ->
    rand:seed(exsss, {16#f2f5, 2010, 8}),
    Explicit = [data(), vault(),
                #{start => ?ERX_MEDIUM_DATA_START, sectors => 1024 * ?MIB_SECTORS},
                #{start => ?ERX_MEDIUM_VAULT_START, sectors => 2048 * ?MIB_SECTORS},
                #{start => 8, sectors => 4096 * ?MIB_SECTORS},
                #{start => 3 * ?SEGMENT_SECTORS + 8, sectors => 8192 * ?MIB_SECTORS}],
    Generated = [#{start => 8 * (rand:uniform(1 bsl 20) - 1),
                   sectors => 56 * ?MIB_SECTORS + 8 * rand:uniform(8192 * ?MIB_SECTORS div 8)}
                 || _ <- lists:seq(1, 24)],
    Explicit ++ Generated.

%% The format admits a geometry exactly when the mount's worst of it fits
%% the allowance, and that worst is what the mount's own admission
%% charges a volume holding a retired nid's mask for every NAT block of a
%% copy, the longest chain erXos's writer leaves and replay's dirty blocks
%% at the epoch's bound: the fresh volume mounts within it, the admission
%% at those bounds holds within it, and one byte less refuses both.
the_format_admits_a_geometry_exactly_when_its_worst_fits_test_() ->
    {timeout, 120,
     fun() ->
             [begin
                  Worst = erx_f2fs_format:worst(Geometry),
                  ?assertEqual(ok, erx_f2fs_format:admitted(Geometry, Worst)),
                  ?assertMatch({error, {allowance, #{}}}, erx_f2fs_format:admitted(Geometry, Worst - 1)),
                  {ok, Plan} = erx_f2fs_format:plan(Geometry, options()),
                  Partition = maps:get(sectors, Geometry) * ?SECTOR div ?BLOCK,
                  {ok, Fresh} = mount(Partition, written(Plan)),
                  #{superblock := #{segment_count_nat := Nat}, checkpoint := Header} = Fresh,
                  Full = Fresh#{checkpoint := Header#{valid_node_count := erx_f2fs_codec:copy_blocks(Nat)},
                                chain := lists:duplicate(erx_f2fs_plan:recorded_nodes(), kept)},
                  Dirty = erx_f2fs_core:charge_bound(),
                  ?assertEqual(ok, erx_f2fs_mount:admit_replay(Full, Worst, Dirty)),
                  ?assertMatch({error, {allowance, {replay, Worst}}}, erx_f2fs_mount:admit_replay(Full, Worst - 1, Dirty))
              end || Geometry <- lists:sublist(geometries(), 8)]
     end}.

%% Past 3 TiB the SIT's bitmap moves to payload blocks, which the pack
%% carries before its summaries; past 2^23 segments, 16 TiB, the format
%% refuses ([F 23], [F 54]).
a_large_volume_carries_the_sit_bitmap_in_payload_blocks_test_() ->
    {timeout, 120,
     fun() ->
             {ok, [_, Body, [{1, Block}], _]} =
                 erx_f2fs_format:plan(#{start => 0, sectors => 7 bsl 31}, options()),
             {ok, #{cp_payload := Payload, cp_blkaddr := Pack} = Super} = erx_f2fs_codec:superblock(Block),
             ?assert(Payload > 0),
             Written = maps:from_list(Body),
             ?assertMatch({ok, #{cp_pack_start_sum := Start}} when Start =:= 1 + Payload,
                          erx_f2fs_codec:checkpoint(Super, maps:get(Pack, Written),
                                                    [maps:get(Pack + K, Written) || K <- lists:seq(1, Payload)])),
             ?assertEqual({error, {geometry, too_large}},
                          erx_f2fs_format:plan(#{start => 0, sectors => 17 bsl 31}, options()))
     end}.

each_plan_writes_a_valid_volume_inside_its_partition_test_() ->
    {timeout, 300, [?_test(valid(Geometry)) || Geometry <- geometries()]}.

valid(#{start := Start, sectors := Sectors} = Geometry) ->
    Partition = Sectors div 8,
    {ok, [Stamps, Body, Second, First] = Plan} = erx_f2fs_format:plan(Geometry, options()),
    Zero = <<0:(?BLOCK * 8)>>,
    %% The stamp over both copies first, so block 0 holds it until the
    %% format's last write, the first copy, which follows the second's flush.
    Stamp = binary:copy(?ERX_MEDIUM_PARTITION_STAMP_BYTES, ?BLOCK div ?ERX_MEDIUM_PARTITION_STAMP_SIZE),
    ?assertEqual([{0, Stamp}, {1, Stamp}], Stamps),
    ?assertMatch([{1, _}], Second),
    ?assertEqual([{0, element(2, hd(Second))}], First),
    ?assertEqual([], [A || {A, _} <- Body, A < 2]),
    ?assertEqual([], [A || {A, Block} <- lists:append(Plan), A >= Partition orelse
                                                             byte_size(Block) =/= ?BLOCK]),
    ?assertEqual(length(Body), length(lists:ukeysort(1, Body))),
    Blocks = written(Plan),
    {ok, #{superblock := Super, sit := Sit, mode := Mode}} =
        mount(Partition, Blocks),
    ?assertEqual(read_write, Mode),
    #{segs_per_sec := 1, segment0_blkaddr := Segment0, main_blkaddr := Main,
      segment_count_main := MainSegments} = Super,
    %% Segment 0 on an absolute segment boundary.
    ?assertEqual(0, (Start div 8 + Segment0) rem 512),
    %% The SIT marks valid exactly the main-area blocks the plan fills.
    Valid = [Main + Segno * 512 + Offset
             || Segno <- lists:seq(0, MainSegments - 1),
                #{valid_map := Map} <- [erx_f2fs_sit:get(Segno, Sit)],
                Offset <- lists:seq(0, 511), erx_f2fs_codec:bit(Map, Offset) =:= 1],
    Filled = lists:sort([A || {A, Block} <- maps:to_list(Blocks), A >= Main, Block =/= Zero]),
    ?assertEqual(Filled, Valid),
    %% The tables' first copies are written whole, so no earlier volume's
    %% entry stays selected: the SIT's the area's first half ([F 38]), the
    %% NAT's the first segment of each pair ([F 34]).
    #{sit_blkaddr := SitAt, segment_count_sit := SitSegments, nat_blkaddr := NatAt,
      segment_count_nat := NatSegments} = Super,
    Area = fun(At, Segments) -> [A || A <- lists:seq(At, At + Segments * 512 - 1), is_map_key(A, Blocks)] end,
    ?assertEqual(lists:seq(SitAt, SitAt + SitSegments div 2 * 512 - 1), Area(SitAt, SitSegments)),
    ?assertEqual([NatAt + 1024 * (I div 512) + I rem 512 || I <- lists:seq(0, NatSegments div 2 * 512 - 1)],
                 Area(NatAt, NatSegments)).

%%% The format's cost

%% The Pi 4's data partition on a 64 GB card, 60316 MiB, formatted through a
%% window of the SD host's largest request on the Pi 4's 1 MiB of DMA memory,
%% 512 KiB, for a client in the window's own domain, as the storage domain's
%% data volume is (docs/design-f2fs.md, "Formatting a volume", its cost). The
%% sizing mirrors raspi4b.json's SD dma_memory and erx_blk_service's own_domain
%% windows. It writes
%% each block the layout needs written once, but the two superblock blocks
%% twice, the stamp and then a copy; the checkpoint's pack 1 and pack 2,
%% whole; the SIT's and the NAT's first copies whole; the root's three blocks
%% and nothing else of the main area; nothing of the SSA or the tables' second
%% copies; contiguous blocks in one request; and one flush a phase. At 128
%% blocks a request that is 247 requests: the superblock 3 (the stamp pair,
%% then each copy), the checkpoint 2, the SIT 1,024 / 128 = 8, the NAT
%% 29,696 / 128 = 232 and the root 2.
the_formats_cost_test_() ->
    {timeout, 120,
     fun() ->
             Geometry = #{start => ?ERX_MEDIUM_DATA_START, sectors => 60316 * ?MIB_SECTORS},
             Super = superblock(Geometry),
             Journal = formatted(Geometry, {erx_blk_sd_host:max_sectors(1 bsl 20), own_domain}),
             Requests = [Run || {write, _, _} = Run <- Journal],
             Written = lists:append([lists:seq(First, First + Count - 1) || {write, First, Count} <- Requests]),
             Regions = maps:groups_from_list(fun(Address) -> region(Super, Address) end, Written),
             ?assertEqual(#{superblock => 4, checkpoint => 16, sit => 1024, nat => 29696, main => 3},
                          maps:map(fun(_, Addresses) -> length(Addresses) end, Regions)),
             ?assertEqual(247, length(Requests)),
             ?assertEqual(4, length([flush || flush <- Journal]))
     end}.

%% The same partition and window: at each write, the formatting process holds
%% no more binary bytes, live and distinct, than the plan alone holds plus one
%% request's bytes, so each run is built only when it is written
%% (docs/design-f2fs.md, "Formatting a volume", its memory). Phase 2 here is
%% 30,739 blocks, about 120 MiB were its runs built before its first write.
the_format_holds_its_plan_and_one_request_test_() ->
    {timeout, 120,
     fun() ->
             Geometry = #{start => ?ERX_MEDIUM_DATA_START, sectors => 60316 * ?MIB_SECTORS},
             Max = erx_blk_sd_host:max_sectors(1 bsl 20),
             PlanBytes = plan_bytes(Geometry),
             AtWrites = [Bytes || {held, Bytes} <- formatted(Geometry, {Max, own_domain})],
             ?assertEqual(247, length(AtWrites)),
             ?assertEqual([], [Bytes || Bytes <- AtWrites, Bytes > PlanBytes + Max * ?SECTOR])
     end}.

%% The binary bytes a process holds live once it has made Geometry's plan and
%% keeps it.
plan_bytes(Geometry) ->
    Parent = self(),
    Holder = spawn_link(fun() ->
                                {ok, Plan} = erx_f2fs_format:plan(Geometry, options()),
                                Parent ! {planned, self()},
                                receive stop -> Plan end
                        end),
    receive {planned, Holder} -> ok end,
    Bytes = binary_bytes(Holder),
    Holder ! stop,
    Bytes.

%% The bytes of the distinct off-heap binaries Pid's live terms reference,
%% after a collection drops its garbage.
binary_bytes(Pid) ->
    true = erlang:garbage_collect(Pid),
    {binary, Binaries} = process_info(Pid, binary),
    lists:sum([Size || {_Id, Size, _Count} <- lists:ukeysort(1, Binaries)]).

%% The journal of erx_f2fs:format/2, run in a process of its own, over a
%% window of Geometry's length and Sizing (erx_blk_window:sizing()):
%% {write, First, Count} in blocks of the partition, each after {held, Bytes},
%% what binary_bytes/1 answers for the formatting process as that write
%% reaches the device, and flush, in the order the device served them.
formatted(#{start := Start, sectors := Sectors}, Sizing) ->
    Parent = self(),
    Options = maps:merge(options(), #{start => Start, allowance => ?ALLOWANCE}),
    Formatter = spawn_link(fun() -> receive {format, Window} -> Parent ! {formatted, erx_f2fs:format(Window, Options)} end end),
    Device = spawn_link(fun() -> counted(Formatter, []) end),
    {ok, Window} = erx_blk_window:start_link({data, 0, Sectors}, Device, Sizing),
    try
        Formatter ! {format, Window},
        receive {formatted, Result} -> ?assertEqual(ok, Result) end,
        gen_server:call(Device, journal)
    after
        [begin unlink(Pid), exit(Pid, kill) end || Pid <- [Window, Device, Formatter]]
    end.

%% A device that counts the window's requests and measures what Formatter
%% holds at each write; a write that is not of whole blocks at a block's
%% start fails, and so the format.
counted(Formatter, Journal) ->
    receive
        {'$gen_call', From, {write, current, Sector, Bytes, _Accepted}}
          when Sector * ?SECTOR rem ?BLOCK =:= 0, byte_size(Bytes) rem ?BLOCK =:= 0 ->
            Held = binary_bytes(Formatter),
            gen_server:reply(From, ok),
            counted(Formatter, [{write, Sector * ?SECTOR div ?BLOCK, byte_size(Bytes) div ?BLOCK}, {held, Held} | Journal]);
        {'$gen_call', From, {write, current, _Sector, _Bytes, _Accepted}} ->
            gen_server:reply(From, {error, einval}),
            counted(Formatter, Journal);
        {'$gen_call', From, {flush, current, _Accepted}} ->
            gen_server:reply(From, ok),
            counted(Formatter, [flush | Journal]);
        {'$gen_call', From, journal} ->
            gen_server:reply(From, lists:reverse(Journal)),
            counted(Formatter, Journal)
    end.

%% The area of the volume that holds Address.
region(#{segment0_blkaddr := Segment0, sit_blkaddr := Sit, nat_blkaddr := Nat,
         ssa_blkaddr := Ssa, main_blkaddr := Main}, Address) ->
    if Address < Segment0 -> superblock;
       Address < Sit -> checkpoint;
       Address < Nat -> sit;
       Address < Ssa -> nat;
       Address < Main -> ssa;
       true -> main
    end.
