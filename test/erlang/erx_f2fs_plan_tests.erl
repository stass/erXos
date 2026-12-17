%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_plan_tests).
-moduledoc """
EUnit cases for erXos's F2FS volume state and checkpoint plan
(docs/design-f2fs.md, "The volume state", "Allocation", "Checkpoints" and
"Read-write mounts: the mount checkpoint"): mounting read-write and
committing an unchanged tree, over erx_f2fs_format's fresh volume and the
corpus images that mount read-write, some with sections of two segments,
gives a checkpoint erXos's own mount accepts, its table copies flipped
exactly where it wrote, and repeated cycles stay valid. After every commit
the six current segments lie in six sections, the free set holds no
section with a durable block, and every main-area block written lies in a
section free at the last commit or past its log's next block. Every crash
state at the plan's phase boundaries, under a device that honours flushes
and writes a sector whole or not at all, mounts to the old checkpoint or
the new one. set_node keeps the counters and i_blocks through creating,
moving and freeing nodes, and a dirty dentry block goes to the warm data
log. A write stays within the space the volume offers, and the room
rule bounds the epoch by the matching blocks the walk passes. An unmount
checkpoint sets UMOUNT and carries the node logs' summaries, which an
ordinary one does not. The fsync decision takes a record exactly when
every fact of the file and the epoch admits one, and the volume keeps
each fact where the change that makes it is made.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(BLOCK, 4096).
%% The most needs a step of these tests answers in (erx_f2fs_cached).
-define(ROUNDS, 16).
-define(SECTOR, 512).
-define(SEG, 512).
-define(MIB_SECTORS, 2048).
-define(ALLOWANCE, (64 bsl 20)).
%% A 4 GiB partition.
-define(SECTORS, (4096 * ?MIB_SECTORS)).
-define(WARM_DATA, 1).
-define(WARM_NODE, 4).
-define(COLD_NODE, 5).
%% A dirty state's share the 512-block charge and the free sections reach first.
-define(CHARGE_FIRST, (64 bsl 20)).

%%% The medium: blocks by address, zeros where nothing was written

fresh() -> fresh(?SECTORS).

fresh(Sectors) ->
    Geometry = #{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
    {ok, Plan} = erx_f2fs_format:plan(Geometry, #{version => 16#2468ace1, uuid => binary:copy(<<16#5a>>, 16),
                                                  time => 1700000000}),
    {Sectors div 8, written(#{}, Plan)}.

%% The fresh volume re-described with sections of two segments, as another
%% writer may leave one: only its superblock and copy change, the main area
%% trimmed to whole sections, so each pair of its six logs, in segments 0
%% to 5, shares a section.
wide({Partition, Medium}) ->
    {ok, #{segment_count_main := Segments} = Super} = erx_f2fs_codec:superblock(maps:get(0, Medium)),
    Block = erx_f2fs_codec:encode_superblock(Super#{segs_per_sec := 2, section_count := Segments div 2,
                                                    segment_count_main := Segments div 2 * 2}),
    {Partition, Medium#{0 => Block, 1 => Block}}.

written(Medium, Plan) ->
    lists:foldl(fun({Address, Block}, M) -> M#{Address => Block} end, Medium, erx_f2fs_plan:blocks(lists:append(Plan))).

mount({Partition, Medium}) ->
    erx_f2fs_cached:mounted(fun(Blocks) -> erx_f2fs_mount:mount(Partition, ?ALLOWANCE, Blocks) end, Medium, ?ROUNDS).

state(Mounted, Medium) -> state(Mounted, Medium, ?ERX_F2FS_DIRTY_BYTES).

%% The writable state of Mounted with a dirty state's share of Share bytes.
state(Mounted, Medium, Share) ->
    {ok, State} = erx_f2fs_cached:answered(Mounted, fun(Blocks) -> erx_f2fs_core:state(Mounted, Share, Blocks) end, Medium, ?ROUNDS),
    State.

checkpoint(State, Medium) -> checkpoint(State, ordinary, Medium).

checkpoint(State, Kind, Medium) ->
    {ok, Plan, _Kinds, Committed} = erx_f2fs_cached:answered(State, fun(Blocks) -> erx_f2fs_plan:checkpoint(State, Kind, Blocks) end, Medium, ?ROUNDS),
    {Plan, Committed}.

%% The root's names, as a mount of Medium lists them.
names(Mounted, Medium) ->
    #{root := Root} = Mounted,
    {ok, {Entries, done}} = erx_f2fs_cached:answered(Mounted, fun(Blocks) -> erx_f2fs_core:readdir(Mounted, Root, 0, Blocks) end, Medium, ?ROUNDS),
    lists:sort([Name || #{name := Name} <- Entries]).

%%% Mount and commit cycles

fresh_volumes_commit_and_remount_test_() ->
    {timeout, 300, ?_test(cycles(fresh(), 4))}.

corpus_images_commit_and_remount_test_() ->
    {timeout, 600,
     fun() ->
             Writable = [Image || Pin <- erx_f2fs_corpus:pins(os:getenv("ERX_DEPS_LOCK")),
                                  Image <- [corpus_image(Pin)],
                                  {ok, #{mode := read_write}} <- [mount(Image)]],
             ?assertMatch([_, _ | _], Writable),
             [cycles(Image, 3) || Image <- Writable]
     end}.

corpus_image(Pin) ->
    {ok, Image} = erx_f2fs_corpus:image(Pin, erx_f2fs_corpus:fetched(os:getenv("ERX_F2FS_CORPUS"), Pin)),
    Partition = byte_size(Image) div ?BLOCK,
    {Partition, maps:from_list([{A, binary:part(Image, A * ?BLOCK, ?BLOCK)}
                                || A <- lists:seq(0, Partition - 1)])}.

cycles(_Image, 0) -> ok;
cycles({Partition, Medium} = Image, N) ->
    {ok, #{checkpoint := Old} = Mounted} = mount(Image),
    State = state(Mounted, Medium),
    {Plan, Committed} = checkpoint(State, Medium),
    check_plan(Mounted, State, Plan, Committed),
    crash_states(Image, Mounted, Plan),
    After = written(Medium, Plan),
    {ok, #{checkpoint := New} = Remounted} = mount({Partition, After}),
    ?assertEqual(maps:get(checkpoint_ver, Old) + 1, maps:get(checkpoint_ver, New)),
    ?assertEqual(names(Mounted, Medium), names(Remounted, After)),
    ?assertEqual(maps:with([valid_block_count, valid_node_count, valid_inode_count], Old),
                 maps:with([valid_block_count, valid_node_count, valid_inode_count], New)),
    ?assertNotEqual(maps:get(pack, Mounted), maps:get(pack, Remounted)),
    cycles({Partition, After}, N - 1).

%% The properties of one commit: six logs in six sections, a free set
%% clear of the new durable view, writes only into what was free or past a
%% log's next block, and table copies flipped exactly where written.
check_plan(#{superblock := #{segs_per_sec := S, main_blkaddr := Main} = Super,
             checkpoint := Old},
           Before, [_Body, [_Last]] = Plan, Committed) ->
    Section = fun(A) -> (A - Main) div ?SEG div S end,
    #{volume := #{sit := Sit, checkpoint := New}} = erx_f2fs_core:epoch(Committed),
    Logs = erx_f2fs_core:logs(Committed),
    ?assertEqual(6, length(lists:usort([Section(A) || A <- Logs]))),
    Durable = lists:usort([Section(lists:nth(?WARM_NODE + 1, Logs)) |
                           [Segno div S || {Segno, #{valid_blocks := V}}
                                               <- lists:enumerate(0, erx_f2fs_sit:to_list(Sit)), V > 0]]),
    ?assertEqual([], ordsets:intersection(Durable, erx_f2fs_core:free_sections(Committed))),
    Free = erx_f2fs_core:free_sections(Before),
    Positions = erx_f2fs_core:logs(Before),
    MainWrites = [A || {A, _} <- erx_f2fs_plan:blocks(lists:append(Plan)), A >= Main],
    ?assertEqual([], [A || A <- MainWrites, not lists:member(Section(A), Free),
                           not lists:any(fun(P) -> Section(P) =:= Section(A) andalso A >= P end,
                                         Positions)]),
    lists:foreach(fun(Table) -> check_flips(Table, Super, Old, New, erx_f2fs_plan:blocks(lists:append(Plan))) end, [nat, sit]).

check_flips(Table, Super, Old, New, Writes) ->
    Key = #{nat => nat_version_bitmap, sit => sit_version_bitmap},
    OldBits = maps:get(maps:get(Table, Key), Old),
    NewBits = maps:get(maps:get(Table, Key), New),
    Flipped = [I || I <- lists:seq(0, bit_size(OldBits) - 1),
                    erx_f2fs_codec:bit(OldBits, I) =/= erx_f2fs_codec:bit(NewBits, I)],
    Addresses = maps:from_list([{A, ok} || {A, _} <- Writes]),
    Written = [I || I <- lists:seq(0, bit_size(OldBits) - 1),
                    is_map_key(erx_f2fs_codec:current_block(Table, Super, New, I), Addresses)],
    ?assertEqual(Written, Flipped).

%%% Crash states

%% Every crash state at the plan's phase boundaries mounts to the old
%% checkpoint or the new one with the same root: each phase's blocks over
%% the medium of the phases before it, any of its sectors landed, sampled
%% as none, all, all but each one block, each block torn in half, and
%% random subsets of whole blocks and sectors.
crash_states({Partition, Medium}, #{checkpoint := Old} = Mounted, Plan) ->
    rand:seed(exsss, {16#c2a5, 7, length(lists:append(Plan))}),
    {ok, #{checkpoint := New}} = mount({Partition, written(Medium, Plan)}),
    Versions = [maps:get(checkpoint_ver, C) || C <- [Old, New]],
    Names = names(Mounted, Medium),
    lists:foldl(
      fun(Phase, Prefix) ->
              [begin
                   Crashed = written(Prefix, [Landed]),
                   case mount({Partition, Crashed}) of
                       {ok, #{checkpoint := #{checkpoint_ver := V}} = Got} ->
                           ?assert(lists:member(V, Versions)),
                           ?assertEqual(Names, names(Got, Crashed));
                       Failed ->
                           ?assertEqual({landed, length(Landed), ok}, {landed, length(Landed), Failed})
                   end
               end || Landed <- landings(Phase, Prefix)],
              written(Prefix, [Phase])
      end, Medium, Plan).

landings(Phase, Medium) ->
    Torn = fun({A, Block}) ->
                   OldBlock = maps:get(A, Medium, <<0:(?BLOCK * 8)>>),
                   {A, <<(binary:part(Block, 0, ?BLOCK div 2))/binary,
                         (binary:part(OldBlock, ?BLOCK div 2, ?BLOCK div 2))/binary>>}
           end,
    Sectors = fun({A, Block}) ->
                      OldBlock = maps:get(A, Medium, <<0:(?BLOCK * 8)>>),
                      {A, << <<(case rand:uniform(2) of
                                    1 -> binary:part(Block, I * ?SECTOR, ?SECTOR);
                                    2 -> binary:part(OldBlock, I * ?SECTOR, ?SECTOR)
                                end)/binary>> || I <- lists:seq(0, ?BLOCK div ?SECTOR - 1) >>}
              end,
    [[], Phase] ++
        [Phase -- [Write] || Write <- Phase] ++
        [[Torn(Write) | Phase -- [Write]] || Write <- Phase] ++
        [[case rand:uniform(3) of
              1 -> Write;
              2 -> Sectors(Write);
              3 -> Torn(Write)
          end || Write <- Phase, rand:uniform(2) =:= 1] || _ <- lists:seq(1, 8)].

%%% The log positions at mount

a_read_only_mount_gets_no_writable_state_test() ->
    Image = fresh(),
    {ok, Mounted} = mount(Image),
    ?assertEqual({error, {mode, read_only}},
                 erx_f2fs_core:state(Mounted#{mode := {read_only, [{section_count, 16}]}}, ?ERX_F2FS_DIRTY_BYTES, erx_f2fs_cached:cache(Mounted))).

%% A block live in a later segment of the warm node log's section moves the
%% log past it, here to a free section, since the segment it would resume
%% in holds a live block whose summary only its SSA block has; a footprint
%% block there moves it to the block after, in that segment. The volume is
%% the wide one, its cold node log, which shares the warm node log's
%% section, moved to a section of its own.
a_log_resumes_past_the_durable_blocks_of_its_whole_section_test() ->
    {_, Medium} = Image = wide(fresh()),
    {ok, #{superblock := #{main_blkaddr := Main, segs_per_sec := 2}, sit := Sit,
           logs := Shared} = Wide} = mount(Image),
    {?COLD_NODE, _, 0, Alloc} = lists:keyfind(?COLD_NODE, 1, Shared),
    Logs = lists:keyreplace(?COLD_NODE, 1, Shared, {?COLD_NODE, 2 * ?COLD_NODE, 0, Alloc}),
    Mounted = Wide#{logs := Logs},
    {?WARM_NODE, Segno, 1, _} = lists:keyfind(?WARM_NODE, 1, Logs),
    Later = Segno + 1,
    Entry = erx_f2fs_sit:get(Later, Sit),
    Live = Mounted#{sit := erx_f2fs_sit:put(Later, Entry#{valid_blocks := 1, type := ?WARM_NODE,
                                                         valid_map := <<0:7, 1:1, 0:504>>}, Sit)},
    Moved = lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(state(Live, Medium))),
    ?assertNotEqual(Segno div 2, (Moved - Main) div ?SEG div 2),
    ?assertEqual(0, (Moved - Main) rem (2 * ?SEG)),
    Walked = Mounted#{footprint := [Main + Later * ?SEG + 3]},
    ?assertEqual(Main + Later * ?SEG + 4,
                 lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(state(Walked, Medium)))),
    %% Blocks 0, 16, 18 and 19 live in the log's own segment: it resumes
    %% after the last of them, the last set bit of a byte holding several.
    Own = erx_f2fs_sit:get(Segno, Sit),
    Scattered = Mounted#{sit := erx_f2fs_sit:put(Segno, Own#{valid_blocks := 4,
                                                            valid_map := <<1:1, 0:15, 2#10110000:8, 0:488>>}, Sit)},
    ?assertEqual(Main + Segno * ?SEG + 20,
                 lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(state(Scattered, Medium)))).

%% A log the checkpoint leaves in an empty segment whose SIT type is
%% another log's, as a checkpoint another writer left may, gives the
%% segment its own type when it resumes there, so the root the mount
%% checkpoint writes into it is counted as a node and the medium mounts
%% again. The volume is the fresh one, its warm node log moved to the
%% first empty segment typed for data that no log holds.
a_log_resumed_in_a_segment_of_another_type_gives_it_its_own_test_() ->
    {timeout, 60, fun resumed_in_another_type/0}.

resumed_in_another_type() ->
    {Partition, Medium} = Image = fresh(),
    {ok, #{sit := Sit, logs := Logs, root := Root} = Fresh} = mount(Image),
    Held = [Segno || {_, Segno, _, _} <- Logs],
    [Segno | _] = [S || S <- lists:seq(0, erx_f2fs_sit:segments(Sit) - 1), not lists:member(S, Held),
                        #{valid_blocks := 0, type := Type} <- [erx_f2fs_sit:get(S, Sit)],
                        Type < ?ERX_F2FS_LOG_HOT_NODE],
    {?WARM_NODE, _, _, Alloc} = lists:keyfind(?WARM_NODE, 1, Logs),
    Mounted = Fresh#{logs := lists:keyreplace(?WARM_NODE, 1, Logs, {?WARM_NODE, Segno, 0, Alloc})},
    #{footer := #{ino := Ino}} = Root,
    State = erx_f2fs_core:put_node(state(Mounted, Medium), Ino, {inode, Root}),
    {Plan, _Committed} = checkpoint(State, Medium),
    Remounted = mount({Partition, written(Medium, Plan)}),
    ?assertMatch({ok, #{}}, Remounted),
    {ok, #{sit := After}} = Remounted,
    ?assertMatch(#{type := ?WARM_NODE, valid_blocks := 1}, erx_f2fs_sit:get(Segno, After)).

%%% set_node, set_slot and the dirty blocks

%% Creating a direct, an indirect and an xattr node of the root, writing
%% them at a checkpoint and freeing one keeps valid_node_count,
%% valid_block_count and the root's i_blocks equal to a recount, and every
%% crash state of each checkpoint mounts to one of its two sides.
set_node_keeps_every_count_a_node_is_in_test_() ->
    {timeout, 120, fun set_node_counts/0}.

set_node_counts() ->
    {Partition, Medium} = Image = fresh(),
    {ok, #{root := Root, checkpoint := Header} = Mounted} = mount(Image),
    Root3 = ?ERX_F2FS_ROOT_INO,
    Footer = fun(Nid, Offset) -> #{nid => Nid, ino => Root3, flag => Offset bsl ?ERX_F2FS_NODE_MARK_BITS,
                                   cp_ver => 0, next_blkaddr => 0} end,
    Nodes = [{4, {direct, <<0:(?ERX_F2FS_ADDRS_PER_BLOCK * 32)>>, Footer(4, 1)}},
             {5, {indirect, <<0:(?ERX_F2FS_NIDS_PER_BLOCK * 32)>>, Footer(5, 3)}},
             {6, {direct, <<0:(?ERX_F2FS_ADDRS_PER_BLOCK * 32)>>,
                  Footer(6, ?ERX_F2FS_XATTR_NODE_OFFSET)}}],
    Created = lists:foldl(
                fun({Nid, Value}, S) ->
                        S1 = erx_f2fs_core:put_node(S, Nid, Value),
                        {ok, S2} = erx_f2fs_cached:answered(S1, fun(B) -> erx_f2fs_core:set_node(S1, Nid, Root3, ?ERX_F2FS_NEW_ADDR, B)
                                        end, Medium, ?ROUNDS),
                        S2
                end, erx_f2fs_core:put_node(state(Mounted, Medium), Root3, {inode, Root}), Nodes),
    expect_counts(Created, Header, 3, 2 + 3),
    %% A dirty node freed is gone: no checkpoint writes it back.
    {ok, Dropped} = erx_f2fs_cached:answered(Created, fun(B) -> erx_f2fs_core:set_node(Created, 6, Root3, ?ERX_F2FS_NULL_ADDR, B) end,
                         Medium, ?ROUNDS),
    expect_counts(Dropped, Header, 2, 2 + 2),
    {DroppedPlan, _} = checkpoint(Dropped, Medium),
    ?assertEqual(3, length([A || {A, _} <- hd(DroppedPlan), A >= main(Mounted)])),
    {Plan, Committed} = checkpoint(Created, Medium),
    crash_states(Image, Mounted, Plan),
    check_plan(Mounted, Created, Plan, Committed),
    expect_counts(Committed, Header, 3, 2 + 3),
    ?assertEqual([], [A || {A, _} <- hd(Plan), A >= main(Mounted), not in_log(A, Created, Committed)]),
    After = written(Medium, Plan),
    {ok, #{root := #{i_blocks := 5}} = Remounted} = mount({Partition, After}),
    Freed0 = erx_f2fs_core:put_node(state(Remounted, After), Root3, {inode, maps:get(root, Remounted)}),
    {ok, Freed} = erx_f2fs_cached:answered(Freed0, fun(B) -> erx_f2fs_core:set_node(Freed0, 5, Root3, ?ERX_F2FS_NULL_ADDR, B) end, After, ?ROUNDS),
    expect_counts(Freed, Header, 2, 2 + 2),
    {Plan2, Committed2} = checkpoint(Freed, After),
    crash_states({Partition, After}, Remounted, Plan2),
    {ok, #{root := #{i_blocks := 4}, checkpoint := #{valid_node_count := 3}}} =
        mount({Partition, written(After, Plan2)}),
    expect_counts(Committed2, Header, 2, 2 + 2).

%% set_node/5's free of an inode decides its nid itself (docs/design-f2fs.md,
%% "Inodes"): the fresh volume's root, of a generation ahead of the
%% mount's epochs as every inode an earlier life made is, freed through
%% set_node/5 alone retires its nid, so at the NAT's end a step that needs
%% one nid more than the pool holds is spent, which only a new life
%% serves. A set_node/5 that left the nid pending for a commit to return
%% would answer checkpoint.
an_inode_freed_through_set_node_retires_its_nid_test() ->
    Scanned = root_freed_at_nat_end(),
    ?assertEqual(spent, erx_f2fs_core:scan(Scanned, erx_f2fs_core:free_nids(Scanned) + 1, #{})).

%% A step that needs more nids than the pool, the pending and the retired
%% nids hold together is refused enospc rather than spent, since a new
%% life, which takes the retired nids again, could not serve it either
%% (docs/design-f2fs.md, "The volume state"): with the root's nid retired,
%% one nid past the pool is spent and two are enospc.
a_step_no_life_could_serve_answers_enospc_test() ->
    Scanned = root_freed_at_nat_end(),
    ?assertEqual({error, {refused, enospc}},
                 erx_f2fs_core:scan(Scanned, erx_f2fs_core:free_nids(Scanned) + 2, #{})).

%% The fresh volume's state with its root freed through set_node/5, which
%% retires the root's nid, and the scan run to the NAT's end.
root_freed_at_nat_end() ->
    {_Partition, Medium} = Image = fresh(),
    {ok, #{root := Root} = Mounted} = mount(Image),
    Ino = ?ERX_F2FS_ROOT_INO,
    State = erx_f2fs_core:put_node(state(Mounted, Medium), Ino, {inode, Root}),
    {ok, Freed} = erx_f2fs_cached:answered(
                    State, fun(B) -> erx_f2fs_core:set_node(State, Ino, Ino, ?ERX_F2FS_NULL_ADDR, B) end,
                    Medium, ?ROUNDS),
    scanned_to_nat_end(Freed, Medium).

%% State with the scan run to the NAT's end, one nid past the pool each run.
scanned_to_nat_end(State, Medium) ->
    Need = erx_f2fs_core:free_nids(State) + 1,
    case erx_f2fs_cached:answered(State, fun(B) -> erx_f2fs_core:scan(State, Need, B) end, Medium, ?ROUNDS) of
        {ok, Scanned} -> scanned_to_nat_end(Scanned, Medium);
        _AtTheEnd -> State
    end.

%% The counters Created nodes past the format's and the root's i_blocks.
expect_counts(State, #{valid_block_count := Blocks, valid_node_count := Nodes, valid_inode_count := Inodes},
              Created, IBlocks) ->
    #{counts := Counts, nodes := Dirty} = erx_f2fs_core:epoch(State),
    ?assertEqual(#{valid_block_count => Blocks + Created, valid_node_count => Nodes + Created,
                   valid_inode_count => Inodes}, Counts),
    case lists:keyfind(?ERX_F2FS_ROOT_INO, 1, Dirty) of
        {_, {inode, #{i_blocks := Got}}} -> ?assertEqual(IBlocks, Got);
        false -> ok
    end.

main(#{superblock := #{main_blkaddr := Main}}) -> Main.

%% Whether A lies in the warm node or warm data log, at or past its next
%% block before the plan and before its next block after it.
in_log(A, Before, After) ->
    lists:any(fun(Type) ->
                      From = lists:nth(Type + 1, erx_f2fs_core:logs(Before)),
                      To = lists:nth(Type + 1, erx_f2fs_core:logs(After)),
                      A >= From andalso A < To
              end, [?WARM_DATA, ?WARM_NODE]).

%% The root's dentry block, dirty, goes to the warm data log and its slot
%% follows it; its old block's section stays out of the free set, and the
%% other four logs keep their places.
a_dirty_dentry_block_goes_to_the_warm_data_log_test() ->
    {Partition, Medium} = Image = fresh(),
    {ok, #{root := #{addresses := <<Old:32/little, _/binary>>} = Root, checkpoint := Header} = Mounted} = mount(Image),
    Dentries = maps:get(Old, Medium),
    {ok, _} = erx_f2fs_codec:dentry_block(Dentries),
    State0 = erx_f2fs_core:put_node(state(Mounted, Medium), ?ERX_F2FS_ROOT_INO, {inode, Root}),
    {ok, Cleared} = erx_f2fs_cached:answered(State0, fun(B) -> erx_f2fs_core:set_slot(State0, ?ERX_F2FS_ROOT_INO, 0,
                                                         ?ERX_F2FS_NULL_ADDR, B) end, Medium, ?ROUNDS),
    #{superblock := #{segs_per_sec := S}} = Mounted,
    ?assertNot(lists:member((Old - main(Mounted)) div ?SEG div S, erx_f2fs_core:free_sections(Cleared))),
    State = erx_f2fs_core:put_block(State0, {?ERX_F2FS_ROOT_INO, 0}, {dentry, Dentries}),
    {Plan, Committed} = checkpoint(State, Medium),
    check_plan(Mounted, State, Plan, Committed),
    Main = main(Mounted),
    [Dentry, Inode] = [A || {A, _} <- hd(Plan), A >= Main],
    ?assertEqual({?WARM_DATA, ?WARM_NODE}, {log_of(Dentry, State), log_of(Inode, State)}),
    Untouched = [0, 2, 3, 5],
    ?assertEqual([lists:nth(T + 1, erx_f2fs_core:logs(State)) || T <- Untouched],
                 [lists:nth(T + 1, erx_f2fs_core:logs(Committed)) || T <- Untouched]),
    After = written(Medium, Plan),
    {ok, #{root := #{addresses := <<Dentry:32/little, _/binary>>, i_blocks := 2},
           checkpoint := #{valid_block_count := Valid}} = Remounted} = mount({Partition, After}),
    ?assertEqual(maps:get(valid_block_count, Header), Valid),
    ?assertEqual([<<".">>, <<"..">>], names(Remounted, After)).

log_of(A, State) ->
    hd([T || T <- lists:seq(0, 5), lists:nth(T + 1, erx_f2fs_core:logs(State)) =:= A]).

%%% Dirty file blocks (docs/design-f2fs.md, "Dirty file blocks")

%% World with file block Index of node Owner dirty, holding Bytes:
%% put_block/3 gives a hole's slot NEW_ADDR, as a write counts it, and
%% keeps a written block's address.
dirty_block({State, Cache, Medium}, Slot, Bytes) ->
    {erx_f2fs_core:put_block(State, Slot, {data, Bytes}), Cache, Medium}.

%% World's drain of Which: {Runs, Kinds, Drained}.
drain({State, Cache, Medium}, Which) ->
    {ok, Runs, Kinds, Drained} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_plan:drain(State, Which, B) end,
                                                      Medium, ?ROUNDS),
    {Runs, Kinds, Drained}.

block_of(Byte) -> binary:copy(<<Byte>>, ?BLOCK).

%% A dentry block of no entries, as a dirty one is held.
empty_dentries() ->
    Slots = erx_f2fs_codec:dentry_slots(?BLOCK),
    erx_f2fs_codec:encode_dentry_block(#{bitmap => <<0:Slots>>, entries => []}).

%% Files a and b made in the root, and a's first block past its inode's
%% slots written at once, under a direct node made after b: {A, B, Direct,
%% World}, World with the root's dentry block dirty, and a's block 0, the
%% written block and b's block 0 dirty with their own bytes.
two_files() ->
    {A, Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"a">>, regular),
    {B, {State0, Cache, Medium}} = made(Made, ?ERX_F2FS_ROOT_INO, <<"b">>, regular),
    {inode, #{addresses := Addresses}} = proplists:get_value(A, maps:get(nodes, erx_f2fs_core:epoch(State0))),
    State1 = written_block(Cache, State0, A, byte_size(Addresses) div 4, Medium),
    {inode, #{i_nid := [Direct | _]}} = proplists:get_value(A, maps:get(nodes, erx_f2fs_core:epoch(State1))),
    World = lists:foldl(fun({Slot, Byte}, W) -> dirty_block(W, Slot, block_of(Byte)) end,
                        {State1, Cache, Medium},
                        [{{B, 0}, $b}, {{Direct, 0}, $d}, {{A, 0}, $a}]),
    {A, B, Direct, World}.

%% A drain gives the dirty file blocks the warm data log's addresses in
%% file order, by inode and then by block, whatever their owners' nids:
%% the root's dentry block, a's blocks, its inode's before its direct
%% node's, then b's, as one run joined once, with each block's kind. Each
%% slot holds its block's address, and the charge is smaller by exactly
%% the drained blocks. A drain of data leaves the dentry block, and a
%% drain of a file only that file's data.
a_drain_writes_dirty_file_blocks_in_file_order_test() ->
    {A, B, Direct, {State, _, _} = World} = two_files(),
    ?assert(Direct > B),
    Start = lists:nth(?WARM_DATA + 1, erx_f2fs_core:logs(State)),
    [{{?ERX_F2FS_ROOT_INO, 0}, dentry, ?ERX_F2FS_ROOT_INO, Dentries} | _] = erx_f2fs_core:file_blocks(State, all),
    {Runs, Kinds, Drained} = drain(World, all),
    ?assertEqual([{Start, iolist_to_binary([Dentries, block_of($a), block_of($d),
                                            block_of($b)])}], Runs),
    ?assertEqual(#{Start => dentry, Start + 1 => data, Start + 2 => data, Start + 3 => data}, Kinds),
    #{nodes := Nodes} = erx_f2fs_core:epoch(Drained),
    First = fun(Nid) ->
                    case proplists:get_value(Nid, Nodes) of
                        {inode, #{addresses := <<At:32/little, _/binary>>}} -> At;
                        {direct, <<At:32/little, _/binary>>, _Footer} -> At
                    end
            end,
    ?assertEqual([Start, Start + 1, Start + 2, Start + 3], [First(Nid) || Nid <- [?ERX_F2FS_ROOT_INO, A, Direct, B]]),
    #{file_blocks := 4} = Charge = erx_f2fs_core:charge(State),
    ?assertEqual(Charge#{file_blocks := 0}, erx_f2fs_core:charge(Drained)),
    ?assertEqual([], erx_f2fs_core:file_blocks(Drained, all)),
    {_, DataKinds, Data} = drain(World, data),
    ?assertEqual([data, data, data], maps:values(DataKinds)),
    ?assertMatch([{{?ERX_F2FS_ROOT_INO, 0}, dentry, _, _}], erx_f2fs_core:file_blocks(Data, all)),
    {[{Start, Bytes}], #{Start := data}, OfB} = drain(World, {file, B}),
    ?assertEqual(block_of($b), Bytes),
    ?assertEqual(3, maps:get(file_blocks, erx_f2fs_core:charge(OfB))).

%% A checkpoint's first phase, before its flush, carries every dirty file
%% block its drain wrote, and its plan names each one's kind, dentry for
%% the root's block and data for a file's.
a_checkpoint_writes_dirty_data_in_its_first_phase_test() ->
    {_A, _B, _Direct, {State, Cache, Medium}} = two_files(),
    Start = lists:nth(?WARM_DATA + 1, erx_f2fs_core:logs(State)),
    {ok, [Phase1, _Last], Kinds, Committed} =
        erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_plan:checkpoint(State, ordinary, B) end, Medium, ?ROUNDS),
    {Start, Run} = lists:keyfind(Start, 1, Phase1),
    ?assertEqual([block_of($a), block_of($d), block_of($b)], [binary:part(Run, I * ?BLOCK, ?BLOCK) || I <- [1, 2, 3]]),
    ?assertEqual(#{Start => dentry, Start + 1 => data, Start + 2 => data, Start + 3 => data}, Kinds),
    ?assertEqual([], erx_f2fs_core:file_blocks(Committed, all)).

%% A record of a file with a dirty data block drains it in its first phase,
%% before the first flush, beside the pre-image, and its commit block, in
%% the second, names the block's address. The fsync's facts count the
%% block among the blocks the record allocates and not in the charge left
%% for the next checkpoint, and the record leaves it clean.
a_record_carries_its_files_dirty_data_in_its_first_phase_test() ->
    {F, Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {State, Cache, Medium} = Dirty = dirty_block(Made, {F, 0}, block_of($f)),
    {#{blocks := Blocks, charge := Charge}, record} = route(Made, F),
    ?assertMatch({#{blocks := Blocks1, charge := Charge}, record} when Blocks1 =:= Blocks + 1, route(Dirty, F)),
    Start = lists:nth(?WARM_DATA + 1, erx_f2fs_core:logs(State)),
    {ok, [Phase1, [{At, Commit}]], Kinds, Recorded} =
        erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_plan:fsync(State, F, B) end, Medium, ?ROUNDS),
    ?assertEqual(#{Start => data}, Kinds),
    ?assertEqual(lists:sort([At, Start]), lists:sort([A || {A, _} <- Phase1])),
    ?assertEqual({Start, block_of($f)}, lists:keyfind(Start, 1, Phase1)),
    #{volume := #{superblock := Super}} = erx_f2fs_core:epoch(Recorded),
    ?assertMatch({ok, {inode, #{addresses := <<Start:32/little, _/binary>>}}}, erx_f2fs_codec:node(Super, Commit)),
    ?assertMatch([{{?ERX_F2FS_ROOT_INO, 0}, dentry, _, _}], erx_f2fs_core:file_blocks(Recorded, all)).

%% A read answers a dirty block's bytes before its slot's address, over a
%% hole and over a written block the cache holds, and zeros over a hole
%% no dirty block fills.
a_read_answers_dirty_blocks_before_their_addresses_test() ->
    {A, _B, _Direct, {State, Cache, Medium}} = two_files(),
    View = erx_f2fs_core:view(State),
    {ok, Inode} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:inode(View, A, B) end, Medium, ?ROUNDS),
    Past = byte_size(maps:get(addresses, Inode)) div 4,
    Read = fun(Block) ->
                   erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:read(View, Inode, Block * ?BLOCK, ?BLOCK, B) end,
                                        Medium, ?ROUNDS)
           end,
    ?assertEqual([{ok, block_of($a)}, {ok, block_of(0)}, {ok, block_of($d)}], [Read(0), Read(1), Read(Past)]).

%% Within one file a drain follows file order, not its owners' nids: a
%% block in the inode's slots, one under the first direct node and one
%% under the first direct node below the first indirect node, whose nodes
%% a write made before the first direct node's, so they hold smaller
%% nids. The owners' footer offsets, 0, 1 and 4, number the nodes in the
%% order of the file blocks they map.
a_drain_follows_file_order_through_a_files_node_tree_test() ->
    {F, {State0, Cache, Medium}} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {inode, #{addresses := Addresses}} = proplists:get_value(F, maps:get(nodes, erx_f2fs_core:epoch(State0))),
    Past = byte_size(Addresses) div 4,
    State1 = written_block(Cache, State0, F, Past + 2 * ?ERX_F2FS_ADDRS_PER_BLOCK, Medium),
    State2 = written_block(Cache, State1, F, Past, Medium),
    #{nodes := Nodes} = erx_f2fs_core:epoch(State2),
    {inode, #{i_nid := [Direct, _, Indirect | _]}} = proplists:get_value(F, Nodes),
    {indirect, <<Below:32/little, _/binary>>, _Footer} = proplists:get_value(Indirect, Nodes),
    ?assert(Below < Direct),
    {State, _, _} = World = lists:foldl(fun({Slot, Byte}, W) -> dirty_block(W, Slot, block_of(Byte)) end,
                                        {State2, Cache, Medium},
                                        [{{Below, 0}, $i}, {{Direct, 0}, $d}, {{F, 0}, $f}]),
    ?assertEqual([{F, 0}, {Direct, 0}, {Below, 0}], [Slot || {Slot, _, _, _} <- erx_f2fs_core:file_blocks(State, {file, F})]),
    Start = lists:nth(?WARM_DATA + 1, erx_f2fs_core:logs(State)),
    {Runs, _Kinds, _Drained} = drain(World, {file, F}),
    ?assertEqual([{Start, iolist_to_binary([block_of($f), block_of($d), block_of($i)])}], Runs).

%% A drain joins each run of contiguous addresses once, and encodes no
%% block, a dirty dentry block held as the bytes it writes: the four
%% blocks of two_files/0, the root's dentry block among them, one run.
%% join/1 is the one place a drain joins blocks, so its count is the
%% count of joins.
a_drain_joins_each_run_once_test() ->
    {_A, _B, _Direct, World} = two_files(),
    Join = {erx_f2fs_plan, join, 1},
    Encode = {erx_f2fs_codec, encode_dentry_block, 1},
    ?assertEqual(#{Join => 1, Encode => 0}, calls([Join, Encode], fun() -> drain(World, all) end)).

%% A truncate, its setattr and its prune, drops the dirty file blocks it
%% cuts off, so no drain places them: the one in an inode slot it clears
%% (set_slot/5) and the one under the direct node it frees (forget); it
%% keeps the one it leaves.
a_truncate_drops_the_dirty_blocks_it_cuts_off_test() ->
    {F, {State0, Cache, Medium}} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {inode, #{addresses := Addresses}} = proplists:get_value(F, maps:get(nodes, erx_f2fs_core:epoch(State0))),
    State1 = written_block(Cache, State0, F, byte_size(Addresses) div 4, Medium),
    {inode, #{i_nid := [Direct | _]}} = proplists:get_value(F, maps:get(nodes, erx_f2fs_core:epoch(State1))),
    Dirty = lists:foldl(fun({Slot, Byte}, W) -> dirty_block(W, Slot, block_of(Byte)) end,
                        {State1, Cache, Medium},
                        [{{F, 0}, $k}, {{F, 1}, $c}, {{Direct, 0}, $d}]),
    {State, _, _} = pruned(changed(Dirty, [{setattr, F, #{size => ?BLOCK}}]), F, 1),
    ?assertEqual([{{F, 0}, data, F, block_of($k)}], erx_f2fs_core:file_blocks(State, data)).

%% A truncate visits only the slots past the cut that hold an address or
%% NEW_ADDR, never the inode's empty slots after them, and frees exactly
%% those (docs/design-f2fs.md, "Performance"): a file of three written
%% blocks, the last of them rewritten and dirty, and a dirty block over
%% the hole between them, cut to one block, clears its three slots past
%% the cut, one maps:remove/2 of the dirty file blocks each, and drops
%% both of its dirty blocks.
a_truncate_visits_only_the_held_slots_past_the_cut_test() ->
    {F, {State0, Cache, Medium}} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    State1 = lists:foldl(fun(Block, S) -> written_block(Cache, S, F, Block, Medium) end, State0, [0, 2, 3]),
    Dirty = lists:foldl(fun(Slot, W) -> dirty_block(W, Slot, block_of($d)) end,
                        {State1, Cache, Medium}, [{F, 3}, {F, 1}]),
    Cut = changed(Dirty, [{setattr, F, #{size => ?BLOCK}}]),
    {inode, #{addresses := <<First:32/little, _/binary>> = Before, i_blocks := Blocks}} = inode_in(Cut, F),
    Remove = {maps, remove, 2},
    Prune = fun() -> put(pruned, change(Cut, {prune, F, 1})) end,
    ?assertEqual(#{Remove => 3}, calls([Remove], Prune)),
    {done, {State, _, _}} = erase(pruned),
    {inode, #{addresses := After, i_blocks := Left}} = inode_in({State, Cache, Medium}, F),
    ?assertEqual(<<First:32/little, 0:((byte_size(Before) - 4) * 8)>>, After),
    ?assertEqual(Blocks - 3, Left),
    ?assertEqual([], [Slot || {{Owner, _} = Slot, _, _, _} <- erx_f2fs_core:file_blocks(State, all), Owner =:= F]).

inode_in({State, _Cache, _Medium}, Ino) -> proplists:get_value(Ino, maps:get(nodes, erx_f2fs_core:epoch(State))).

%% A slot that takes NULL_ADDR loses its dirty file block, so no dirty
%% block's slot holds NULL_ADDR and the charge is smaller by each dropped
%% block (docs/design-f2fs.md, "Dirty file blocks"): set_slot/5 itself, in
%% the inode's slots and a direct node's; a truncate that cuts inside the
%% direct node, then one inside the inode's slots that frees the direct
%% node; and an unlink. A file of a written block under its first direct
%% node, with dirty blocks over the inode's slot 1 (a hole), the direct
%% node's slot 0 (written) and its slot 1 (a hole).
null_addr_in_a_slot_drops_its_dirty_block_test() ->
    {F, {State0, Cache, Medium}} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {inode, #{addresses := Addresses}} = inode_in({State0, Cache, Medium}, F),
    InodeSlots = byte_size(Addresses) div 4,
    State1 = written_block(Cache, State0, F, InodeSlots, Medium),
    {inode, #{i_nid := [Direct | _]}} = inode_in({State1, Cache, Medium}, F),
    Dirty = lists:foldl(fun(Slot, W) -> dirty_block(W, Slot, block_of($d)) end,
                        {State1, Cache, Medium}, [{F, 1}, {Direct, 0}, {Direct, 1}]),
    Held = fun({S, _, _}) -> lists:sort([Slot || {{Owner, _} = Slot, _, _, _} <- erx_f2fs_core:file_blocks(S, all),
                                                 Owner =:= F orelse Owner =:= Direct]) end,
    Charge = fun({S, _, _}) -> erx_f2fs_core:charged(S) end,
    ?assertEqual([{F, 1}, {Direct, 0}, {Direct, 1}], Held(Dirty)),
    Nulled = fun({S, C, M}, {Owner, Index}) ->
                     {ok, Set} = erx_f2fs_cached:over(C, fun(B) -> erx_f2fs_core:set_slot(S, Owner, Index,
                                                                                          ?ERX_F2FS_NULL_ADDR, B) end,
                                                      M, ?ROUNDS),
                     {Set, C, M}
             end,
    lists:foreach(fun(Slot) ->
                          Set = Nulled(Dirty, Slot),
                          ?assertEqual(Held(Dirty) -- [Slot], Held(Set)),
                          ?assertEqual(Charge(Dirty) - 1, Charge(Set))
                  end, Held(Dirty)),
    InDirect = pruned(changed(Dirty, [{setattr, F, #{size => (InodeSlots + 1) * ?BLOCK}}]), F, InodeSlots + 1),
    ?assertEqual([{F, 1}, {Direct, 0}], Held(InDirect)),
    ?assertEqual(Charge(Dirty) - 1, Charge(InDirect)),
    InInode = pruned(changed(InDirect, [{setattr, F, #{size => ?BLOCK}}]), F, 1),
    ?assertEqual([], Held(InInode)),
    Unlinked = pruned(changed(Dirty, [{unlink, ?ERX_F2FS_ROOT_INO, <<"f">>}]), F),
    ?assertEqual([], Held(Unlinked)).

%% put_block/3 gives a hole's slot NEW_ADDR itself, so no dirty block's
%% slot holds NULL_ADDR whichever caller puts the block: over a hole of
%% the inode or of a direct node the block counts once in i_blocks and
%% valid_block_count, and over a written block or a NEW_ADDR slot the
%% slot and the counts stay.
a_put_block_over_a_hole_gives_its_slot_new_addr_test() ->
    {F, {State0, Cache, Medium}} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {inode, #{addresses := Addresses}} = inode_in({State0, Cache, Medium}, F),
    State1 = written_block(Cache, State0, F, byte_size(Addresses) div 4, Medium),
    {inode, #{i_nid := [Direct | _]}} = inode_in({State1, Cache, Medium}, F),
    Nodes = fun(S) -> maps:get(nodes, erx_f2fs_core:epoch(S)) end,
    SlotOf = fun(S, {Owner, Index}) -> erx_f2fs_core:value_slot(proplists:get_value(Owner, Nodes(S)), Index) end,
    Counted = fun(S) ->
                      {inode, #{i_blocks := IBlocks}} = proplists:get_value(F, Nodes(S)),
                      {IBlocks, maps:get(valid_block_count, maps:get(counts, erx_f2fs_core:epoch(S)))}
              end,
    Put = fun(Slot, S) ->
                  Before = SlotOf(S, Slot),
                  {IBlocks, Valid} = Counted(S),
                  Next = erx_f2fs_core:put_block(S, Slot, {data, block_of($p)}),
                  case Before of
                      ?ERX_F2FS_NULL_ADDR ->
                          ?assertEqual(?ERX_F2FS_NEW_ADDR, SlotOf(Next, Slot)),
                          ?assertEqual({IBlocks + 1, Valid + 1}, Counted(Next));
                      _ ->
                          ?assertEqual(Before, SlotOf(Next, Slot)),
                          ?assertEqual({IBlocks, Valid}, Counted(Next))
                  end,
                  ?assertEqual([], [Held || {Held, _, _, _} <- erx_f2fs_core:file_blocks(Next, all),
                                            SlotOf(Next, Held) =:= ?ERX_F2FS_NULL_ADDR]),
                  Next
          end,
    Slots = [{F, 1}, {Direct, 1}, {Direct, 0}, {F, 1}],
    ?assertMatch([?ERX_F2FS_NULL_ADDR, ?ERX_F2FS_NULL_ADDR, Written | _]
                     when Written =/= ?ERX_F2FS_NULL_ADDR andalso Written =/= ?ERX_F2FS_NEW_ADDR,
                 [SlotOf(State1, Slot) || Slot <- Slots]),
    Done = lists:foldl(Put, State1, Slots),
    ?assertEqual([{F, 1}, {Direct, 0}, {Direct, 1}],
                 lists:sort([Held || {{Owner, _} = Held, _, _, _} <- erx_f2fs_core:file_blocks(Done, all),
                                     Owner =:= F orelse Owner =:= Direct])).

%% A dirty file block's kind is held with the block, not read from its
%% file's inode: a dentry block of the root's under a direct node drains
%% as a dentry block, and no data drain takes it, while the root's inode
%% is not dirty: the slot holds NEW_ADDR already, so the put counts
%% nothing in the inode.
a_dirty_blocks_kind_is_held_with_it_test() ->
    {_Partition, Medium} = Image = fresh(),
    {ok, Mounted} = mount(Image),
    Root = ?ERX_F2FS_ROOT_INO,
    Direct = {direct, <<?ERX_F2FS_NEW_ADDR:32/little, 0:((?ERX_F2FS_ADDRS_PER_BLOCK - 1) * 32)>>,
              #{nid => 4, ino => Root, flag => 1 bsl ?ERX_F2FS_NODE_MARK_BITS, cp_ver => 0, next_blkaddr => 0}},
    State = erx_f2fs_core:put_block(erx_f2fs_core:put_node(state(Mounted, Medium), 4, Direct), {4, 0}, {dentry, empty_dentries()}),
    ?assertEqual([], [Nid || {Nid, inode, _Ino} <- maps:get(nodes, erx_f2fs_core:dirty(State))]),
    ?assertEqual([{{4, 0}, dentry, Root, empty_dentries()}], erx_f2fs_core:file_blocks(State, all)),
    ?assertEqual([], erx_f2fs_core:file_blocks(State, data)).

%% An overwrite of a block whose slot holds an address in a direct node
%% outside the inode, clean since a checkpoint, makes that direct node
%% dirty in the write's own step, and a drain then leaves the charge less
%% exactly the block it wrote (docs/design-f2fs.md, "Dirty file blocks").
%% A write into a hole or into the inode's own slots would not show a node
%% dirtied at the drain instead: NEW_ADDR and the times dirty their node at
%% the write anyway.
an_overwrite_under_a_clean_direct_node_dirties_it_in_its_step_test() ->
    {F, {State0, Cache, Medium}} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {inode, #{addresses := Addresses}} = proplists:get_value(F, maps:get(nodes, erx_f2fs_core:epoch(State0))),
    Block = byte_size(Addresses) div 4,
    State1 = written_block(Cache, State0, F, Block, Medium),
    {inode, #{i_nid := [Direct | _]}} = proplists:get_value(F, maps:get(nodes, erx_f2fs_core:epoch(State1))),
    {Clean, CleanCache, CleanMedium} = committed({State1, Cache, Medium}),
    ?assertEqual(#{nodes => []}, erx_f2fs_core:dirty(Clean)),
    {ok, {_, Written}} = erx_f2fs_cached:over(CleanCache, fun(B) -> erx_f2fs_core:write(Clean, F, [{Block, block_of($o)}],
                                                                                        (Block + 1) * ?BLOCK, 0, B) end,
                                              CleanMedium, ?ROUNDS),
    ?assertEqual(lists:sort([{Direct, direct, F}, {F, inode, F}]), maps:get(nodes, erx_f2fs_core:dirty(Written))),
    #{file_blocks := 1} = Charge = erx_f2fs_core:charge(Written),
    {_Runs, _Kinds, Drained} = drain({Written, CleanCache, CleanMedium}, data),
    ?assertEqual(Charge#{file_blocks := 0}, erx_f2fs_core:charge(Drained)).

%% The dirty state's share counts a dirty NAT entry and an unpublished
%% segment's summaries beside the dirty blocks (docs/design-f2fs.md, "The
%% volume state"): a committed state holds none of them; the warm data
%% log moved on to a new section leaves its old segment's summaries
%% unpublished with nothing dirty; a create adds its nid's NAT entry.
the_dirty_states_share_counts_nat_entries_and_summaries_test() ->
    {State0, Cache, Medium} = committed(world()),
    ?assertEqual(0, erx_f2fs_core:dirty_state_bytes(State0)),
    #{volume := Volume} = erx_f2fs_core:epoch(State0),
    Moved = to_tail(State0, ?WARM_DATA, 0, Volume),
    ?assertEqual(#{nodes => []}, erx_f2fs_core:dirty(Moved)),
    ?assertEqual(#{nodes => 0, blocks => 0, nat_entries => 0, summaries => 1}, erx_f2fs_core:dirty_state(Moved)),
    ?assert(erx_f2fs_core:dirty_state_bytes(Moved) > 0),
    {_F, {Made, _, _}} = made({State0, Cache, Medium}, ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    #{nodes := Nodes, blocks := Blocks, nat_entries := Entries} = erx_f2fs_core:dirty_state(Made),
    ?assert(Entries >= 1),
    ?assert(erx_f2fs_core:dirty_state_bytes(Made) > (Nodes + Blocks) * ?BLOCK).

%% The bytes the dirty state's share counts bound the memory the state
%% holds (docs/design-f2fs.md, "The volume state"): the share filled
%% through the core's own steps with items of every kind at their widest,
%% inodes of 255-byte names in a directory, each file's direct nodes and
%% indirect node, data and dentry blocks, NAT entries and an unpublished
%% segment's summaries, the dirty parts measured as the state holds them,
%% heap words and the binaries they refer to, never pass the bytes counted.
the_dirty_states_counted_bytes_bound_its_memory_test() ->
    {State0, Cache, Medium} = committed(world()),
    #{volume := Volume} = erx_f2fs_core:epoch(State0),
    {Dir, {State1, _, _}} = made({to_tail(State0, ?WARM_DATA, 0, Volume), Cache, Medium},
                                 ?ERX_F2FS_ROOT_INO, <<"d">>, directory),
    Share = ?ERX_F2FS_DIRTY_BYTES,
    Full = filled(Cache, State1, Dir, 1, Share, Medium),
    Counted = erx_f2fs_core:dirty_state_bytes(Full),
    Held = dirty_held(Full, Volume),
    #{nodes := Nodes} = erx_f2fs_core:dirty(Full),
    ?assertEqual([direct, indirect, inode], lists:usort([Kind || {_, Kind, _} <- Nodes])),
    ?assertEqual([data, dentry], lists:usort([Kind || {_, Kind, _, _} <- erx_f2fs_core:file_blocks(Full, all)])),
    ?assert(Counted > Share - 64 * ?BLOCK),
    ?assert(Counted =< Share),
    ?assertEqual(ok, if Held =< Counted -> ok; true -> {held, Held, counted, Counted} end).

%% State with files of 255-byte names made in Dir from the N-th, each
%% written at a block of its inode, of its first direct node and of its
%% indirect node's first direct node, while the dirty state stays within
%% Share.
filled(Cache, State, Dir, N, Share, Medium) ->
    Name = <<(integer_to_binary(N))/binary, (binary:copy(<<"n">>, 254))/binary>>,
    Make = fun(S0, B) ->
                   {ok, {{made, Ino, _}, _, S1}} =
                       erx_f2fs_core:change(S0, {create, Dir, binary:part(Name, 0, 255), regular, 8#644}, 0, B),
                   Placed = [{Block, binary:copy(<<(N + Block)>>, ?BLOCK)} || Block <- [0, 1000, 3000]],
                   case erx_f2fs_core:write(S1, Ino, Placed, 3001 * ?BLOCK, 0, B) of
                       {ok, {_, S2}} -> {ok, S2};
                       Other -> Other
                   end
           end,
    {{ok, Next}, _} = erx_f2fs_cached:pooled(Cache, State, Make, Medium, ?ROUNDS),
    case erx_f2fs_core:dirty_state_bytes(Next) =< Share of
        true -> filled(Cache, Next, Dir, N + 1, Share, Medium);
        false -> State
    end.

%% The memory State's dirty parts take as the state holds them, each a map
%% (the unpublished summaries a map of tuples): their heap words and the
%% bytes of each binary off the heap they refer to, whole.
dirty_held(State, #{superblock := #{main_blkaddr := Main}}) ->
    #{nodes := Nodes, nat := Nat, summaries := Summaries} = erx_f2fs_core:epoch(State),
    Logs = [(A - Main) div ?SEG || A <- erx_f2fs_core:logs(State)],
    Parts = {maps:from_list(Nodes),
             maps:from_list([{Slot, {Kind, Bytes}} || {Slot, Kind, _, Bytes} <- erx_f2fs_core:file_blocks(State, all)]),
             maps:from_list(Nat),
             maps:from_list([{Segno, list_to_tuple(S)} || {Segno, S} <- Summaries, not lists:member(Segno, Logs)])},
    erts_debug:flat_size(Parts) * 8 + lists:sum([binary:referenced_byte_size(B) || B <- binaries(Parts),
                                                                                    binary:referenced_byte_size(B) > 64]).

binaries(B) when is_binary(B) -> [B];
binaries(T) when is_tuple(T) -> binaries(tuple_to_list(T));
binaries(M) when is_map(M) -> binaries(maps:to_list(M));
binaries(L) when is_list(L) -> lists:flatmap(fun binaries/1, L);
binaries(_) -> [].

%% A record whose drained data block is the last of the warm data log's
%% section and whose inode is the last of the warm node log's takes two
%% free sections, one for each log, and the room rule admits it only
%% where it leaves need + 2 (docs/design-f2fs.md, "The room rule"): from
%% need + 4 free sections it leaves need + 2, and from need + 3 the fsync
%% checkpoints, though its facts route it to a record. The volume is
%% fragmented(), so the cold node log, which no need counts, takes the
%% sections between within user_block_count.
a_record_crossing_both_logs_section_ends_takes_two_sections_test() ->
    {F, Fragmented} = fragmented(),
    %% f's inode dirty, as the owner of a dirty block's slot must be.
    {State0, Cache, Medium} = changed(Fragmented, [{setattr, F, #{mode => 8#600}}]),
    #{volume := Volume} = erx_f2fs_core:epoch(State0),
    DataAtEnd = to_tail(State0, ?WARM_DATA, 1, Volume),
    AtEnds = to_tail(DataAtEnd, ?WARM_NODE, 1, Volume),
    {Base, _, _} = dirty_block({AtEnds, Cache, Medium}, {F, 0}, block_of($f)),
    {ok, _Plan, Probe} = fsync_plan({Base, Cache, Medium}, F),
    ?assertEqual(erx_f2fs_core:free_count(Base) - 2, erx_f2fs_core:free_count(Probe)),
    Need = erx_f2fs_plan:need(Probe),
    Leaving = fun(Free) ->
                      Taken = erx_f2fs_core:free_count(Base) - Free,
                      {lists:foldl(fun(_, S) -> to_tail(S, ?COLD_NODE, 0, Volume) end, Base, lists:seq(1, Taken)),
                       Cache, Medium}
              end,
    {ok, _, Recorded} = fsync_plan(Leaving(Need + 4), F),
    ?assertEqual({Need, Need + 2}, {erx_f2fs_plan:need(Recorded), erx_f2fs_core:free_count(Recorded)}),
    Short = Leaving(Need + 3),
    ?assertMatch({_, record}, route(Short, F)),
    ?assertEqual(checkpoint, fsync_plan(Short, F)).

%% The small volume with file f made and committed, holding one block in
%% each section the warm data log passed until about ten free sections
%% were left, as a fragmented volume holds its blocks: few free sections
%% and few valid blocks, so taking sections stays within
%% user_block_count, which the record decision checks.
fragmented() ->
    {F, {State0, Cache, Medium}} = made(world(small()), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    #{volume := Volume} = erx_f2fs_core:epoch(State0),
    Spread = lists:foldl(fun(Block, S) -> to_tail(written_block(Cache, S, F, Block, Medium), ?WARM_DATA, 0, Volume) end,
                         State0, lists:seq(0, erx_f2fs_core:free_count(State0) - 10)),
    {F, committed({Spread, Cache, Medium})}.

%% set_slot clears a block's valid bit only when the block's summary names
%% the slot it clears: a crafted second slot of the root naming the root's
%% dentry block, its i_blocks counting both slots, cleared, leaves the
%% block live and valid_block_count as it was, the root's i_blocks one
%% less; clearing the owner's slot then frees the block. (A crafted slot
%% that i_blocks does not count would take a live inode's i_blocks below
%% its own block, which counts_never_fall_below_their_floors_test_ of
%% erx_f2fs_volume_tests refuses.) The summary is the pack's on the fresh volume, and its SSA
%% block's once the wide volume's first checkpoint has moved its logs away.
set_slot_clears_only_what_the_summary_confirms_test_() ->
    {timeout, 120, fun() ->
                           confirmed_clears(fresh(), pack),
                           {Partition, Medium} = Wide = wide(fresh()),
                           {ok, Mounted} = mount(Wide),
                           {Plan, _} = checkpoint(state(Mounted, Medium), Medium),
                           confirmed_clears({Partition, written(Medium, Plan)}, ssa)
                   end}.

%% Source names where the dentry block's summary lies: in the pack when its
%% segment is a committed log's, else in the segment's SSA block.
confirmed_clears({_Partition, Medium} = Image, Source) ->
    {ok, #{root := #{addresses := <<Old:32/little, _:32, Rest/binary>>, i_blocks := IBlocks} = Root, logs := Logs} = Mounted} =
        mount(Image),
    ?assertEqual(Source =:= pack, lists:keymember((Old - main(Mounted)) div ?SEG, 2, Logs)),
    Root3 = ?ERX_F2FS_ROOT_INO,
    State0 = erx_f2fs_core:put_node(state(Mounted, Medium), Root3,
                                    {inode, Root#{addresses := <<Old:32/little, Old:32/little, Rest/binary>>,
                                                  i_blocks := IBlocks + 1}}),
    {ok, Kept} = erx_f2fs_cached:answered(State0, fun(B) -> erx_f2fs_core:set_slot(State0, Root3, 1, ?ERX_F2FS_NULL_ADDR, B) end,
                      Medium, ?ROUNDS),
    ?assertEqual({1, 0, IBlocks}, slot_effect(Kept, State0, Old)),
    {ok, Freed} = erx_f2fs_cached:answered(Kept, fun(B) -> erx_f2fs_core:set_slot(Kept, Root3, 0, ?ERX_F2FS_NULL_ADDR, B) end,
                       Medium, ?ROUNDS),
    ?assertEqual({0, -1, IBlocks - 1}, slot_effect(Freed, State0, Old)),
    %% statfs reads the state's counts, not the last checkpoint's.
    ?assertEqual({free(State0), free(State0) + 1}, {free(Kept), free(Freed)}).

%% The free blocks statfs answers on State's view.
free(State) ->
    {reply, {ok, #{bfree := Free}}} = erx_f2fs_request:start(statfs, erx_f2fs_request:reader(erx_f2fs_core:view(State), fun(_Nid) -> 0 end)),
    Free.

%% Address's valid bit in State, State's valid_block_count less Before's,
%% and the root's i_blocks.
slot_effect(State, Before, Address) ->
    #{volume := #{superblock := #{main_blkaddr := Main}, sit := Sit},
      counts := #{valid_block_count := Count}, nodes := Nodes} = erx_f2fs_core:epoch(State),
    #{counts := #{valid_block_count := Was}} = erx_f2fs_core:epoch(Before),
    #{valid_map := Map} = erx_f2fs_sit:get((Address - Main) div ?SEG, Sit),
    {_, {inode, #{i_blocks := IBlocks}}} = lists:keyfind(?ERX_F2FS_ROOT_INO, 1, Nodes),
    {erx_f2fs_codec:bit(Map, (Address - Main) rem ?SEG), Count - Was, IBlocks}.

%%% Logs that share a section

%% A volume another writer left with logs sharing sections, as mkfs.f2fs
%% leaves two to four ([T 19]): the wide volume, whose six logs share three
%% sections. The mount checkpoint moves all six to free sections, writes
%% the SSA blocks of the segments the warm logs leave, naming the root's
%% inode and dentry block, and its crash states and the cycles after it
%% stay valid.
logs_sharing_a_section_move_at_the_mount_checkpoint_test_() ->
    {timeout, 120, fun shared_sections/0}.

shared_sections() ->
    {Partition, Medium} = Shared = wide(fresh()),
    {ok, #{superblock := #{main_blkaddr := Main, ssa_blkaddr := Ssa}, logs := Logs} = Mounted} = mount(Shared),
    {?WARM_DATA, WarmData, 1, _} = lists:keyfind(?WARM_DATA, 1, Logs),
    {?WARM_NODE, WarmNode, 1, _} = lists:keyfind(?WARM_NODE, 1, Logs),
    State = state(Mounted, Medium),
    Section = fun(A) -> (A - Main) div ?SEG div 2 end,
    Before = [Section(Main + Segno * ?SEG) || {_, Segno, _, _} <- Logs],
    After = [Section(A) || A <- erx_f2fs_core:logs(State)],
    ?assertEqual(3, length(lists:usort(Before))),
    ?assertEqual([], [T || {T, B, A} <- lists:zip3(lists:seq(0, 5), Before, After), B =:= A]),
    {Plan, Committed} = checkpoint(State, Medium),
    check_plan(Mounted, State, Plan, Committed),
    crash_states(Shared, Mounted, Plan),
    Written = maps:from_list(erx_f2fs_plan:blocks(lists:append(Plan))),
    Root = #{nid => ?ERX_F2FS_ROOT_INO, version => 0, ofs_in_node => 0},
    [?assertMatch({ok, #{entries := [Root | _], entry_type := Type}},
                  erx_f2fs_codec:summary_block(maps:get(Ssa + Segno, Written)))
     || {Segno, Type} <- [{WarmNode, ?ERX_F2FS_SUMMARY_NODE}, {WarmData, ?ERX_F2FS_SUMMARY_DATA}]],
    cycles({Partition, written(Medium, Plan)}, 2).

%%% Two checkpoints in one mount

%% The second checkpoint of a mount writes its first node at the walk's
%% start of the checkpoint the first committed, with that checkpoint's
%% version and no fsync mark, so a cut before its last block leaves nodes
%% the walk passes: every crash state mounts to one side or the other.
a_second_checkpoint_in_one_mount_cuts_to_either_side_test_() ->
    {timeout, 300,
     fun() ->
             {Partition, Medium} = fresh(),
             {ok, #{root := #{footer := #{ino := Ino}} = Root} = Mounted} = mount({Partition, Medium}),
             Dirty = fun(State) -> erx_f2fs_core:put_node(State, Ino, {inode, Root}) end,
             {Plan1, Committed1} = checkpoint(Dirty(state(Mounted, Medium)), Medium),
             After1 = written(Medium, Plan1),
             {ok, Mounted1} = mount({Partition, After1}),
             {Plan2, _} = checkpoint(Dirty(Committed1), After1),
             crash_states({Partition, After1}, Mounted1, Plan2)
     end}.

%%% The space a volume offers and the room rule

%% A volume whose checkpoint offers two blocks more than it holds takes
%% two new blocks in the root's empty slots, refuses a third with {space,
%% full}, still rewrites a block it holds, and its checkpoint remounts at
%% exactly its space; a volume already past its space rewrites a block.
a_write_stays_within_the_space_the_volume_offers_test_() ->
    {timeout, 120,
     fun() ->
             {Partition, Medium} = Fresh = fresh(),
             {ok, #{checkpoint := #{valid_block_count := Valid} = Header} = Mounted} = mount(Fresh),
             Space = Valid + 2,
             State0 = state(Mounted#{checkpoint := Header#{user_block_count := Space}}, Medium),
             Write = fun(State, Slots) ->
                             erx_f2fs_cached:answered(State, fun(B) -> erx_f2fs_core:write(State, ?ERX_F2FS_ROOT_INO,
                                                                [{S, block_of(0)} || S <- Slots], 0, 0, B) end,
                                  Medium, ?ROUNDS)
                     end,
             {ok, {_, Full}} = Write(State0, [1, 2]),
             ?assertEqual({error, {space, full}}, Write(Full, [3])),
             {ok, {_, Rewritten}} = Write(Full, [0]),
             {Plan, _} = checkpoint(Rewritten, Medium),
             ?assertMatch({ok, #{checkpoint := #{valid_block_count := Space, user_block_count := Space}}},
                          mount({Partition, written(Medium, Plan)})),
             Past = state(Mounted#{checkpoint := Header#{user_block_count := Valid - 1}}, Medium),
             ?assertMatch({ok, _}, Write(Past, [0])),
             ?assertEqual({error, {space, full}}, Write(Past, [1]))
     end}.

%%% The room rule

%% The epoch's charge stays within one segment's blocks, the least a section
%% holds, and the walk's bound is that charge: an epoch of 512 dirty nodes
%% has room, and one more dentry block or data block has none.
the_charge_stays_within_a_segment_and_bounds_the_walk_test() ->
    {_Partition, Medium} = Fresh = fresh(),
    {ok, #{root := Root} = Mounted} = mount(Fresh),
    State = state(Mounted, Medium, ?CHARGE_FIRST),
    ?assertEqual(?SEG, erx_f2fs_core:charge_bound()),
    ?assertEqual(erx_f2fs_core:charge_bound(), erx_f2fs_mount:walk_blocks()),
    ?assert(erx_f2fs_core:room(dirtied(State, 512, Root), step)),
    ?assertNot(erx_f2fs_core:room(dirtied(State, 513, Root), step)),
    ?assertNot(erx_f2fs_core:room(erx_f2fs_core:put_block(dirtied(State, 512, Root), {1000, 0}, {dentry, empty_dentries()}), step)),
    ?assertNot(erx_f2fs_core:room(erx_f2fs_core:put_block(dirtied(State, 512, Root), {1000, 1}, {data, block_of(0)}), step)),
    ?assertNot(erx_f2fs_core:changed(State)),
    ?assert(erx_f2fs_core:changed(dirtied(State, 1, Root))).

%% The rule leaves need free sections for a cleaning step and need + 2 for
%% any other step. need is 0 for a clean epoch with room in its logs, 1 for
%% a dentry block that fills the warm data log's section, and 2 for a node
%% that fills the warm node log's: a mount after a cut during its
%% checkpoint finds that node in the section and the block after it in the
%% next one, which it leaves for a fresh section.
the_room_rule_leaves_need_and_two_more_for_a_step_test() ->
    {_Partition, Medium} = Image = small(),
    {ok, #{root := Root} = Mounted} = mount(Image),
    State = state(Mounted, Medium, ?CHARGE_FIRST),
    Admits = fun(S) -> {erx_f2fs_core:room(S, step), erx_f2fs_core:room(S, cleaning)} end,
    Clean = drained(State, 2, Mounted),
    ?assertEqual(0, erx_f2fs_plan:need(Clean)),
    ?assertEqual({true, true}, Admits(Clean)),
    ?assertEqual({false, true}, Admits(drained(Clean, 1, Mounted))),
    Dentry = erx_f2fs_core:put_block(erx_f2fs_core:put_node(to_tail(drained(State, 3, Mounted), ?WARM_DATA, 1, Mounted),
                                                           ?ERX_F2FS_ROOT_INO, {inode, Root}),
                                        {?ERX_F2FS_ROOT_INO, 0}, {dentry, empty_dentries()}),
    ?assertEqual(1, erx_f2fs_plan:need(Dentry)),
    ?assertEqual({true, true}, Admits(Dentry)),
    Node = dirtied(to_tail(drained(State, 4, Mounted), ?WARM_NODE, 1, Mounted), 1, Root),
    ?assertEqual(2, erx_f2fs_plan:need(Node)),
    ?assertEqual({true, true}, Admits(Node)),
    ?assertEqual({false, true}, Admits(drained(Node, 3, Mounted))),
    ?assertEqual({false, false}, Admits(drained(Node, 1, Mounted))).

%% need is what the next checkpoint takes, measured after a commit, when
%% the warm node log's next block is the committed one: the free sections
%% its plan's logs take, and those a mount after a cut before the plan's
%% last block finds gone. With T blocks left in the warm node log's section, a
%% checkpoint of up to T - 2 nodes leaves the log and the walk's end block
%% in it, of T - 1 nodes ends the walk at the section's last block, so the
%% mount moves the log to a free section, and of T nodes or more spills
%% into a free section, which the mount leaves for a fresh one.
need_is_what_a_checkpoint_and_a_mount_after_its_cut_take_test_() ->
    [{lists:flatten(io_lib:format("~p nodes past T", [Delta])), {timeout, 60, fun() -> cut_need(Delta, Need) end}}
     || {Delta, Need} <- [{none, 0}, {-2, 0}, {-1, 1}, {0, 2}, {1, 2}]].

cut_need(Delta, Expected) ->
    {Partition, Formatted} = Image = small(),
    {ok, Mounted} = mount(Image),
    {MountPlan, State} = checkpoint(state(Mounted, Formatted), Formatted),
    Medium = written(Formatted, MountPlan),
    {ok, #{root := Root, checkpoint := #{checkpoint_ver := Version}}} = mount({Partition, Medium}),
    Nodes = case Delta of
                none -> 0;
                _ -> tail(State, ?WARM_NODE, Mounted) + Delta
            end,
    Before = dirtied(State, Nodes, Root),
    Need = erx_f2fs_plan:need(Before),
    {ok, [Tables, _Last], _Kinds, Committed} = erx_f2fs_cached:answered(Before, fun(B) -> erx_f2fs_plan:checkpoint(Before, ordinary, B) end, Medium, ?ROUNDS),
    Cut = written(Medium, [Tables]),
    %% The walk reads one chain block a round.
    {ok, #{checkpoint := #{checkpoint_ver := Version}} = CutMounted} =
        erx_f2fs_cached:mounted(fun(B) -> erx_f2fs_mount:mount(Partition, ?ALLOWANCE, B) end, Cut, ?ROUNDS),
    Free = fun(S) -> length(erx_f2fs_core:free_sections(S)) end,
    Taken = max(Free(Before) - Free(Committed), Free(Before) - Free(state(CutMounted, Cut))),
    ?assertEqual({Nodes, Expected, Expected}, {Nodes, Need, Taken}).

%% A volume of 256 MiB, whose free sections a test can use up.
small() ->
    Sectors = 256 * ?MIB_SECTORS,
    Geometry = #{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
    {ok, Plan} = erx_f2fs_format:plan(Geometry, #{version => 16#2468ace1, uuid => binary:copy(<<16#5a>>, 16),
                                                  time => 1700000000}),
    {Sectors div 8, written(#{}, Plan)}.

%% State with Count dirty nodes: the root inode and copies of it at nids from
%% 1000 on, which a checkpoint writes as the root's.
dirtied(State, 0, _Root) ->
    State;
dirtied(State, Count, Root) ->
    lists:foldl(fun(Nid, S) -> erx_f2fs_core:put_node(S, Nid, {inode, Root}) end,
                State, [?ERX_F2FS_ROOT_INO | lists:seq(1000, 998 + Count)]).

%% The blocks left in log Type's section from its next block on.
tail(State, Type, #{superblock := #{segs_per_sec := S}} = Mounted) ->
    Section = S * ?SEG,
    Section - (lists:nth(Type + 1, erx_f2fs_core:logs(State)) - main(Mounted)) rem Section.

%% State with log Type moved on until Left blocks remain in its section;
%% at 0 the log has taken the next free section.
to_tail(State, Type, Left, Mounted) ->
    {ok, _Addresses, Moved} = erx_f2fs_core:allocate(State, Type, tail(State, Type, Mounted) - Left),
    Moved.

%% State with the warm data log moved on until Count free sections remain.
drained(State, Count, Mounted) ->
    case length(erx_f2fs_core:free_sections(State)) > Count of
        true -> drained(to_tail(State, ?WARM_DATA, 0, Mounted), Count, Mounted);
        false -> State
    end.

%%% The unmount checkpoint

%% An unmount checkpoint (docs/design-f2fs.md, "Checkpoints", step 3 and
%% the flags) sets UMOUNT and writes the three node logs' summaries in its
%% pack after the data logs', three blocks more than an ordinary
%% checkpoint of the same state, which sets no UMOUNT and writes none. A
%% mount of what it leaves reads the node logs' summaries from the pack,
%% and they equal, at every valid block of the logs' segments, those the
%% committed state holds (erx_f2fs_volume_tests compares them with the
%% footers of the nodes a workload wrote; the copies of the root here all
%% carry the root's nid in their footers); every crash state of it mounts
%% to the old checkpoint or the new one, and the mount checkpoint after it
%% clears UMOUNT. The state is a fresh volume's with twenty dirty nodes, so
%% the warm node log's segment holds the nodes the unmount wrote.
an_unmount_checkpoint_carries_umount_and_the_node_summaries_test_() ->
    {timeout, 300,
     fun() ->
             {Partition, Formatted} = Image = fresh(),
             {ok, Mounted} = mount(Image),
             {MountPlan, _} = checkpoint(state(Mounted, Formatted), Formatted),
             Medium = written(Formatted, MountPlan),
             {ok, #{root := Root} = Remounted} = mount({Partition, Medium}),
             Before = dirtied(state(Remounted, Medium), 20, Root),
             {Ordinary, _} = checkpoint(Before, Medium),
             {ok, #{checkpoint := OrdinaryHeader, node_summaries := none}} =
                 mount({Partition, written(Medium, Ordinary)}),
             ?assertEqual(0, maps:get(ckpt_flags, OrdinaryHeader) band ?ERX_F2FS_CP_UMOUNT),
             {Plan, Committed} = checkpoint(Before, unmount, Medium),
             check_plan(Remounted, Before, Plan, Committed),
             crash_states({Partition, Medium}, Remounted, Plan),
             After = written(Medium, Plan),
             {ok, #{checkpoint := Header, node_summaries := [_, _, _]} = Unmounted} = mount({Partition, After}),
             ?assertNotEqual(0, maps:get(ckpt_flags, Header) band ?ERX_F2FS_CP_UMOUNT),
             ?assertEqual(maps:get(cp_pack_total_block_count, OrdinaryHeader) + 3,
                          maps:get(cp_pack_total_block_count, Header)),
             Packed = valid_node_summaries(state(Unmounted, After), Unmounted),
             ?assertEqual(valid_node_summaries(Committed, Unmounted), Packed),
             ?assert(length(lists:append([Entries || {_Segno, Entries} <- Packed])) >= 20),
             {Again, _} = checkpoint(state(Unmounted, After), After),
             {ok, #{checkpoint := AgainHeader, node_summaries := none}} = mount({Partition, written(After, Again)}),
             ?assertEqual(0, maps:get(ckpt_flags, AgainHeader) band ?ERX_F2FS_CP_UMOUNT)
     end}.

%% Each node log's summary entries at its segment's valid blocks, by
%% segment, as State holds them, the logs and the SIT a mount's.
valid_node_summaries(State, #{logs := Logs, sit := Sit}) ->
    #{summaries := Summaries} = erx_f2fs_core:epoch(State),
    [{Segno, [lists:nth(I + 1, Entries)
              || {I, 1} <- lists:enumerate(0, [B || <<B:1>> <= maps:get(valid_map, erx_f2fs_sit:get(Segno, Sit))])]}
     || {Type, Segno, _, _} <- Logs, Type >= ?ERX_F2FS_LOG_HOT_NODE,
        {_, Entries} <- [lists:keyfind(Segno, 1, Summaries)]].

%%% Facts made once (docs/design-f2fs.md, "Every fact is decoded once"
%%% and "Performance"), counted by call counts on the functions that make them

%% A checkpoint of a state with many dirty nodes reads the epoch once:
%% after creates of 1, 64 and 512 files, each plan calls epoch/1 one time,
%% where reading it once per dirty node would cost one sort of the nodes
%% and one expansion of the summaries each. The plan is counted on a cache
%% its first run filled, so it runs once, needing nothing.
a_checkpoint_reads_the_epoch_once_test_() ->
    {timeout, 300,
     fun() ->
             {_Partition, Medium} = Fresh = fresh(),
             {ok, Mounted} = mount(Fresh),
             State = state(Mounted, Medium),
             Cache = erx_f2fs_cached:cache(Mounted),
             lists:foreach(
               fun(Files) ->
                       Made = created(Cache, State, Files, Medium),
                       #{nodes := Dirty} = erx_f2fs_core:dirty(Made),
                       ?assert(length(Dirty) > Files),
                       Plan = fun() ->
                                      {ok, _, _, _} = erx_f2fs_cached:over(
                                                     Cache, fun(B) -> erx_f2fs_plan:checkpoint(Made, ordinary, B) end,
                                                     Medium, ?ROUNDS)
                              end,
                       Plan(),
                       ?assertEqual(#{{erx_f2fs_core, epoch, 1} => 1}, calls([{erx_f2fs_core, epoch, 1}], Plan))
               end, [1, 64, 512])
     end}.

%% Lookups, stats and a write of a file whose inode and direct node are
%% dirty read each as the value the state holds: no node block is
%% encoded, and none decoded, outside a checkpoint's plan.
a_dirty_node_is_read_as_its_value_test() ->
    {_Partition, Medium} = Fresh = fresh(),
    {ok, Mounted} = mount(Fresh),
    State = state(Mounted, Medium),
    Cache = erx_f2fs_cached:cache(Mounted),
    {{ok, {{made, Ino, _}, _, Made}}, _} =
        erx_f2fs_cached:pooled(Cache, State, fun(S, B) -> erx_f2fs_core:change(S, create(), 0, B) end, Medium, ?ROUNDS),
    {ok, #{addresses := Array}} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:inode(erx_f2fs_core:view(Made), Ino, B) end,
                                                        Medium, ?ROUNDS),
    First = byte_size(Array) div 4,
    Written = written_block(Cache, Made, Ino, First, Medium),
    #{nodes := Dirty} = erx_f2fs_core:dirty(Written),
    ?assert(lists:keymember(Ino, 1, Dirty)),
    ?assert(lists:any(fun({_Nid, Kind, Of}) -> Kind =:= direct andalso Of =:= Ino end, Dirty)),
    Uses = fun() ->
                   View = erx_f2fs_core:view(Written),
                   [begin
                        {ok, Root} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:inode(View, ?ERX_F2FS_ROOT_INO, B) end, Medium, ?ROUNDS),
                        {ok, #{ino := Ino}} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:lookup(View, Root, <<"f">>, B) end, Medium, ?ROUNDS),
                        {ok, _} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:inode(View, Ino, B) end, Medium, ?ROUNDS)
                    end || _ <- lists:seq(1, 10)],
                   written_block(Cache, Written, Ino, First + 1, Medium)
           end,
    Made0 = maps:from_keys(node_codec(), 0),
    ?assertEqual(Made0, calls(node_codec(), Uses)).

%% A change of one block's valid bit and a log entering a segment each
%% copy one chunk of the SIT, not the table (docs/design-f2fs.md, "The SIT
%% in memory"): on a volume of 60 GiB, about 30 k main segments, a log
%% filling a segment and entering the next, then 16 one-block writes, the
%% valid_bit/4 and the enter/3 calls each allocate at most ?CHANGE_WORDS
%% words a call on average, where one copy of the whole table is 30 k.
a_valid_bit_change_copies_a_chunk_of_the_sit_not_the_table_test_() ->
    {timeout, 300, fun valid_bit_words/0}.

-define(CHANGE_WORDS, 2048).

valid_bit_words() ->
    {_Partition, Medium} = Fresh = fresh(60 * 1024 * ?MIB_SECTORS),
    {ok, Mounted} = mount(Fresh),
    State = state(Mounted, Medium),
    Cache = erx_f2fs_cached:cache(Mounted),
    {{ok, {{made, Ino, _}, _, Made}}, _} =
        erx_f2fs_cached:pooled(Cache, State, fun(S, B) -> erx_f2fs_core:change(S, create(), 0, B) end, Medium, ?ROUNDS),
    Changes = [{erx_f2fs_core, valid_bit, 4}, {erx_f2fs_core, enter, 3}],
    Words = words(Changes, fun() ->
                                   {ok, _, Filled} = erx_f2fs_core:allocate(Made, ?WARM_DATA, ?SEG),
                                   lists:foldl(fun(Block, S) -> written_block(Cache, S, Ino, Block, Medium) end,
                                               Filled, lists:seq(0, 15))
                           end),
    ?assertEqual([], [{MFA, Calls, Total} || MFA := {Calls, Total} <- Words,
                                            Calls =:= 0 orelse Total div Calls > ?CHANGE_WORDS]).

%% The room rule's check of a write request counts the sections the
%% epoch's blocks take; it does not allocate them block by block
%% (docs/design-f2fs.md, "The room rule"): on a volume of 60 GiB, an epoch
%% of 128 dirty nodes, a dirty dentry block and a chain of 96 blocks, each
%% of 16 one-block writes is followed by room/2, as the volume's step is,
%% and room/2 allocates at most ?ROOM_WORDS words a call on average.
room_check_counts_the_epoch_and_allocates_no_block_test_() ->
    {timeout, 300, fun room_words/0}.

-define(ROOM_WORDS, 512).

room_words() ->
    {_Partition, Medium} = Fresh = fresh(60 * 1024 * ?MIB_SECTORS),
    {ok, #{root := Root} = Mounted} = mount(Fresh),
    Cache = erx_f2fs_cached:cache(Mounted),
    {{ok, {{made, Ino, _}, _, Made}}, _} =
        erx_f2fs_cached:pooled(Cache, state(Mounted, Medium),
                               fun(S, B) -> erx_f2fs_core:change(S, create(), 0, B) end, Medium, ?ROUNDS),
    Epoch = erx_f2fs_core:recorded(erx_f2fs_core:put_block(dirtied(Made, 128, Root), {1000, 0}, {dentry, empty_dentries()}),
                                   Ino, [], 96, false),
    Room = {erx_f2fs_core, room, 2},
    #{Room := {Calls, Words}} =
        words([Room], fun() ->
                              lists:foldl(fun(Block, S) ->
                                                  Written = written_block(Cache, S, Ino, Block, Medium),
                                                  true = erx_f2fs_core:room(Written, step),
                                                  Written
                                          end, Epoch, lists:seq(0, 15))
                      end),
    ?assertEqual(16, Calls),
    ?assert(Words div Calls =< ?ROOM_WORDS, {room_words_a_call, Words div Calls}).

%% need/1 answers what the block-by-block form below answers, the
%% allocator run over the epoch's blocks and the mount's position rule over
%% the section the warm node log is in, over random churns of a volume with
%% sections of one segment and of one with sections of two whose logs share
%% sections in pairs: logs moved on, sections drained to none, nodes and
%% dentry and data blocks dirtied and chains charged.
need_counts_what_the_allocator_and_the_mount_take_test_() ->
    [{Name, {timeout, 120, fun() -> churned_need(Image) end}} || {Name, Image} <- [{"one segment a section", small()},
                                                                               {"two segments a section", wide(small())}]].

churned_need({_Partition, Medium} = Image) ->
    {ok, #{root := Root} = Mounted} = mount(Image),
    State = state(Mounted, Medium),
    rand:seed(exsss, {16#f2f5, 16#7004, 16#0c11}),
    Differ = lists:filtermap(fun(_) ->
                                     Churned = churned(State, Root, Mounted),
                                     Old = block_by_block_need(Churned),
                                     case erx_f2fs_plan:need(Churned) of
                                         Old -> false;
                                         New -> {true, {Old, New, erx_f2fs_core:logs(Churned), erx_f2fs_core:charge(Churned),
                                                        erx_f2fs_core:free_count(Churned)}}
                                     end
                             end, lists:seq(1, 400)),
    ?assertEqual([], Differ).

%% State with its logs moved on, its free sections drained and an epoch
%% charged, each by a random amount.
churned(State, Root, Mounted) ->
    Moved = lists:foldl(fun(Type, S) ->
                                {ok, _, Next} = erx_f2fs_core:allocate(S, Type, rand:uniform(700) - 1),
                                Next
                        end, State, [?WARM_DATA, ?WARM_NODE, ?WARM_NODE]),
    Free = erx_f2fs_core:free_count(Moved),
    %% Drained to a few free sections, or to any number of them.
    Left = case rand:uniform(2) of
               1 -> rand:uniform(min(Free + 1, 4)) - 1;
               2 -> rand:uniform(Free + 1) - 1
           end,
    Drained = drained(Moved, Left, Mounted),
    %% The warm data log moved on within its section, which draining leaves
    %% at its start, so the file blocks can cross the section's end.
    Placed = to_tail(Drained, ?WARM_DATA, rand:uniform(tail(Drained, ?WARM_DATA, Mounted)), Mounted),
    %% An empty epoch; one whose nodes and chain end within two blocks of
    %% the warm node log's section end; or one at random. Dirty nodes from
    %% 1000 on exist from two nodes on: the root, whose slots the dentry
    %% blocks take, and at 1000 a regular file of its own, whose slots the
    %% data blocks take, as a dirty file block's kind is its file's.
    Chain = rand:uniform(250) - 1,
    Epoch = case rand:uniform(3) of
                1 -> empty;
                2 -> max(2, tail(Placed, ?WARM_NODE, Mounted) - Chain + rand:uniform(4) - 3);
                3 -> rand:uniform(300) + 1
            end,
    case Epoch of
        empty ->
            Placed;
        Nodes ->
            #{footer := Footer} = Root,
            File = Root#{i_mode := ?ERX_F2FS_MODE_REG bor 8#644, footer := Footer#{nid := 1000, ino := 1000}},
            Dirtied = erx_f2fs_core:put_node(dirtied(Placed, Nodes, Root), 1000, {inode, File}),
            Dentries = lists:foldl(fun(Block, S) ->
                                           erx_f2fs_core:put_block(S, {?ERX_F2FS_ROOT_INO, Block}, {dentry, empty_dentries()})
                                   end, Dirtied, lists:seq(1, rand:uniform(64) - 1)),
            Data = lists:foldl(fun(Block, S) -> erx_f2fs_core:put_block(S, {1000, Block}, {data, block_of($x)}) end,
                               Dentries, lists:seq(64, 62 + rand:uniform(300))),
            erx_f2fs_core:recorded(Data, ?ERX_F2FS_ROOT_INO, [], Chain, false)
    end.

%% need/1 as the allocator and the mount compute it block by block: the
%% sections allocate/3 takes for the charge's file blocks and nodes, and
%% those it takes for the nodes and the chain in the warm node log, with
%% one more when the mount's position rule, over the live blocks of the
%% log's section and the blocks the walk reads, the chain and the block
%% after it, leaves that section; one more than the free sections when
%% they cannot take it.
block_by_block_need(State) ->
    Free = erx_f2fs_core:free_count(State),
    #{nodes := Nodes, file_blocks := Files, chain := Chain} = erx_f2fs_core:charge(State),
    Running = case erx_f2fs_core:allocate(State, ?WARM_DATA, Files) of
                  {ok, _, WithFiles} -> erx_f2fs_core:allocate(WithFiles, ?WARM_NODE, Nodes);
                  {error, enospc} -> {error, enospc}
              end,
    Mount = case erx_f2fs_core:allocate(State, ?WARM_NODE, Nodes + Chain) of
                {ok, Written, Placed} ->
                    Left = erx_f2fs_core:free_count(Placed),
                    case {left_section(State, Written ++ [lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(Placed))]), Left} of
                        {true, 0} -> Free + 1;
                        {true, _} -> Free - Left + 1;
                        {false, _} -> Free - Left
                    end;
                {error, enospc} ->
                    Free + 1
            end,
    max(case Running of
            {ok, _, Placed1} -> Free - erx_f2fs_core:free_count(Placed1);
            {error, enospc} -> Free + 1
        end, Mount).

%% Whether the mount's position rule moves State's warm node log out of its
%% section after a walk that read Footprint: past the last live block or
%% walked block in the section, the log is at its end, another log shares
%% the section, or the block it would resume at lies in a later segment of
%% the section that holds a live block.
left_section(State, Footprint) ->
    #{superblock := #{main_blkaddr := Main, segs_per_sec := S}, sit := Sit} = erx_f2fs_core:view(State),
    Logs = erx_f2fs_core:logs(State),
    At = lists:nth(?WARM_NODE + 1, Logs),
    Segno = (At - Main) div ?SEG,
    Sec = Segno div S,
    First = Main + Sec * S * ?SEG,
    End = First + S * ?SEG,
    Live = [First + K * ?SEG + I || K <- lists:seq(0, S - 1),
                                    #{valid_map := Map} <- [erx_f2fs_sit:get(Sec * S + K, Sit)],
                                    {I, 1} <- lists:enumerate(0, [B || <<B:1>> <= Map])],
    Next = lists:max([At | [A + 1 || A <- Live ++ Footprint, A >= First, A < End]]),
    NextSegno = (Next - Main) div ?SEG,
    Shared = length([L || L <- Logs, (L - Main) div ?SEG div S =:= Sec]) > 1,
    Stranded = NextSegno =/= Segno andalso Next < End andalso
        maps:get(valid_blocks, erx_f2fs_sit:get(NextSegno, Sit)) > 0,
    Shared orelse Stranded orelse Next =:= End.

%% The calls of each of MFAs while Fun runs in this process, and the words
%% they allocate, each call's with those of what it calls.
words(MFAs, Fun) ->
    [erlang:trace_pattern(MFA, true, [call_memory]) || MFA <- MFAs],
    erlang:trace(self(), true, [call]),
    try
        Fun(),
        maps:from_list([{MFA, case erlang:trace_info(MFA, call_memory) of
                                  {call_memory, [{_Pid, Calls, Words}]} -> {Calls, Words};
                                  {call_memory, []} -> {0, 0}
                              end} || MFA <- MFAs])
    after
        erlang:trace(self(), false, [call]),
        [erlang:trace_pattern(MFA, false, [call_memory]) || MFA <- MFAs]
    end.

%% The codec's node encoders and its node decoder.
node_codec() ->
    [{erx_f2fs_codec, encode_inode, 2}, {erx_f2fs_codec, encode_node, 2}, {erx_f2fs_codec, node, 2}].

%% State with Files more files created in the root, through Cache.
created(Cache, State, Files, Medium) ->
    lists:foldl(fun(N, S) ->
                        Name = integer_to_binary(N),
                        Create = fun(S1, B) -> erx_f2fs_core:change(S1, {create, ?ERX_F2FS_ROOT_INO, Name, regular, 8#644}, 0, B) end,
                        {{ok, {{made, _, _}, _, Made}}, _} = erx_f2fs_cached:pooled(Cache, S, Create, Medium, ?ROUNDS),
                        Made
                end, State, lists:seq(1, Files)).

%% State with block Block of file Ino written at a fresh address.
written_block(Cache, State, Ino, Block, Medium) ->
    Write = fun(S, B) ->
                    {ok, {_, Dirty}} = erx_f2fs_core:write(S, Ino, [{Block, block_of($w)}], (Block + 1) * ?BLOCK, 0, B),
                    case erx_f2fs_plan:drain(Dirty, {file, Ino}, B) of
                        {ok, _Runs, _Kinds, Drained} -> {ok, Drained};
                        Other -> Other
                    end
            end,
    {{ok, Written}, _} = erx_f2fs_cached:pooled(Cache, State, Write, Medium, ?ROUNDS),
    Written.

%% How many times each of MFAs is called while Fun runs, by any process.
calls(MFAs, Fun) ->
    [{module, M} = code:ensure_loaded(M) || {M, _F, _A} <- MFAs],
    [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- MFAs],
    try
        Fun(),
        maps:from_list([{MFA, element(2, erlang:trace_info(MFA, call_count))} || MFA <- MFAs])
    after
        [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- MFAs]
    end.

%%% The free nid scan

%% A sparse write that makes three nodes, a direct node under the inode's
%% first node id and an indirect node with its first direct node, on a
%% volume whose free nids lie one each in NAT blocks 0, 40 and 80: the
%% scan runs between the write's runs, a run of 32 NAT blocks at a time,
%% each NAT block is read once and the write answers on its fourth run;
%% with only the first two, the scan answers enospc at the NAT's end
%% (docs/design-f2fs.md, "Performance"), its state keeping the two nids
%% the scan found. A step short of nids that asked
%% for one where it needs one more than the pool held would run again on
%% every scan and pass the bound on its runs.
nat_scan_fills_the_pool_between_runs_test_() ->
    {timeout, 120,
     fun() ->
             {Partition, Medium0} = Fresh = fresh(),
             {ok, Mounted0} = mount(Fresh),
             Create = fun(S, B) -> erx_f2fs_core:change(S, create(), 0, B) end,
             {{ok, {{made, Ino, _}, _, Made}}, _} = erx_f2fs_cached:pooled(state(Mounted0, Medium0), Create, Medium0, ?ROUNDS),
             {Plan, _} = checkpoint(Made, Medium0),
             Medium1 = written(Medium0, Plan),
             Per = ?ERX_F2FS_NAT_ENTRIES_PER_BLOCK,
             Free = [Index * Per + 10 || Index <- [0, 40, 80]],
             ?assertMatch({{ok, {_, _}}, _}, scanned_write(Partition, erx_f2fs_cached:nat_free(Partition, Medium1, Free), Ino)),
             {Refused, Scanned} = scanned_write(Partition, erx_f2fs_cached:nat_free(Partition, Medium1, lists:droplast(Free)), Ino),
             ?assertEqual({error, {refused, enospc}}, Refused),
             ?assertEqual(2, erx_f2fs_core:free_nids(Scanned))
     end}.

%% A step that empties the free nid pool answers nids alone: how many the
%% scan must find is erx_f2fs_core:pooled/3's to count, from the state it
%% handed the step.
short_step_answers_nids_test() ->
    {_Partition, Medium} = Fresh = fresh(),
    {ok, Mounted} = mount(Fresh),
    State = state(Mounted, Medium),
    ?assertEqual(0, erx_f2fs_core:free_nids(State)),
    ?assertEqual(nids, erx_f2fs_cached:answered(State, fun(B) -> erx_f2fs_core:change(State, create(), 0, B) end,
                                                Medium, ?ROUNDS)).

%% A create on a volume whose only free nid lies in the NAT's last block,
%% and on one with none: the scan reads each NAT block once, and the
%% cache, trimmed after each step as the volume trims it, never holds
%% more blocks than its share and one run of 32 NAT blocks; the second
%% answers enospc at the NAT's end (docs/design-f2fs.md, "Performance").
%% A scan that read the NAT to its end in one need would hold every NAT
%% block past the cursor at once.
nat_scan_of_the_last_block_test_() ->
    {timeout, 120,
     fun() ->
             {Partition, Medium} = Fresh = fresh(),
             {ok, #{superblock := Super}} = mount(Fresh),
             Last = erx_f2fs_codec:nat_capacity(Super) - 1,
             ?assert(erx_f2fs_codec:valid_nid(Super, Last)),
             ?assertMatch({{ok, {{made, Last, _}, _, _}}, _}, scanned_create(Partition, erx_f2fs_cached:nat_free(Partition, Medium, [Last]))),
             ?assertMatch({{error, {refused, enospc}}, _}, scanned_create(Partition, erx_f2fs_cached:nat_free(Partition, Medium, [])))
     end}.

%% A mount's life is spent at the checkpoint 2^32 versions above the
%% mounted one, and not at the one below it (docs/design-f2fs.md,
%% "Inodes"): from there on a new inode's generation, the low 32 bits of
%% its epoch's version, could repeat one an earlier epoch gave at its nid.
a_mounts_life_is_spent_at_2_to_the_32_epochs_test() ->
    {_Partition, Medium} = Fresh = fresh(),
    {ok, #{checkpoint := #{checkpoint_ver := Mounted} = Header} = Volume} = mount(Fresh),
    State = state(Volume, Medium),
    Pack = maps:get(pack, erx_f2fs_core:view(State)),
    At = fun(Version) -> erx_f2fs_core:committed(State, Header#{checkpoint_ver := Version}, Pack) end,
    ?assertEqual(false, erx_f2fs_core:spent(At(Mounted + (1 bsl 32) - 1))),
    ?assertEqual(epochs, erx_f2fs_core:spent(At(Mounted + (1 bsl 32)))).

%% A freed inode whose i_generation is ahead of its epoch, counted from the
%% epoch after the mounted one, retires its nid: the commit that records the
%% nid free leaves it out of the pool (docs/design-f2fs.md, "Inodes"). On a
%% volume one epoch below its bound, an inode of the generation the last
%% epoch gives, the low 32 bits of the mounted version, is freed, and the
%% create after the commit, in that last epoch, takes another nid. Counted
%% from the mounted version, that generation would be the life's first,
%% and the create would repeat it at the nid.
a_freed_generation_the_last_epoch_gives_retires_its_nid_test() ->
    {_Partition, Medium} = Fresh = fresh(),
    {ok, #{checkpoint := #{checkpoint_ver := Mounted} = Header} = Volume} = mount(Fresh),
    State = state(Volume, Medium),
    Pack = maps:get(pack, erx_f2fs_core:view(State)),
    At = fun(S, Version) -> erx_f2fs_core:committed(S, Header#{checkpoint_ver := Version}, Pack) end,
    Cache = erx_f2fs_cached:cache(Volume),
    Changed = fun(S, Change) ->
                      {{ok, {Answer, _Altered, S1}}, _} =
                          erx_f2fs_cached:pooled(Cache, S, fun(S2, B) -> erx_f2fs_core:change(S2, Change, 0, B) end,
                                                 Medium, ?ROUNDS),
                      {Answer, S1}
              end,
    Bound = Mounted + (1 bsl 32),
    {{made, Ino, _}, Made} = Changed(At(State, Bound - 2), create()),
    {ok, Inode} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:inode(erx_f2fs_core:view(Made), Ino, B) end,
                                       Medium, ?ROUNDS),
    Found = erx_f2fs_core:put_node(Made, Ino, {inode, Inode#{i_generation := Mounted band 16#ffffffff}}),
    {ok, Unlinked} = Changed(Found, {unlink, ?ERX_F2FS_ROOT_INO, <<"f">>}),
    {done, Reaped} = Changed(Unlinked, {reap, Ino}),
    {{made, Next, _}, _} = Changed(At(Reaped, Bound - 1), create()),
    ?assertNotEqual(Ino, Next).

create() -> {create, ?ERX_F2FS_ROOT_INO, <<"f">>, regular, 8#644}.

%% A create in the root of the volume on Medium through
%% erx_f2fs_core:pooled/3 over a cache of a share of 16 blocks, trimmed
%% after each run, with every NAT block read at most once and the bytes
%% the cache holds bounded by the share and one run of the scan.
scanned_create(Partition, Medium) ->
    {ok, #{superblock := Super} = Mounted} = mount({Partition, Medium}),
    State = state(Mounted, Medium),
    Share = 16 * ?BLOCK,
    Cache = erx_blk_cache:new(#{kinds => erx_f2fs_core:kinds(Super), shares => #{metadata => Share, data => 0}}),
    Read = ets:new(read, [set, private]),
    Medium1 = fun(Wanted) ->
                      [?assert(ets:insert_new(Read, {A})) || A <- Wanted, nat_block(Mounted, A)],
                      maps:from_list([{A, maps:get(A, Medium, <<0:(?BLOCK * 8)>>)} || A <- Wanted])
              end,
    Run = fun(Step) ->
                  Answer = erx_f2fs_cached:over(Cache, Step, Medium1, ?ROUNDS),
                  Held = lists:sum([byte_size(Bytes) || {_, Bytes, _} <- erx_blk_cache:entries(Cache)]),
                  ?assert(Held =< Share + 32 * ?BLOCK),
                  erx_blk_cache:trim(Cache),
                  Answer
          end,
    erx_f2fs_core:pooled(fun(S, B) -> erx_f2fs_core:change(S, create(), 0, B) end, State, Run).

%% Whether Address lies in the NAT's area of Mounted, either copy.
nat_block(#{superblock := #{nat_blkaddr := Nat, segment_count_nat := Segments}}, Address) ->
    Address >= Nat andalso Address < Nat + Segments * ?SEG.

%% The three-node write of file Ino on Medium through one cache, its runs
%% that answer counted and bounded at four, and every block read at most once.
scanned_write(Partition, Medium, Ino) ->
    {ok, Mounted} = mount({Partition, Medium}),
    State = state(Mounted, Medium),
    {ok, #{addresses := Array}} =
        erx_f2fs_cached:answered(State, fun(B) -> erx_f2fs_core:inode(Mounted, Ino, B) end, Medium, ?ROUNDS),
    First = byte_size(Array) div 4,
    Blocks = [First, First + 2 * ?ERX_F2FS_ADDRS_PER_BLOCK],
    Runs = counters:new(1, []),
    Size = (lists:last(Blocks) + 1) * ?BLOCK,
    Write = fun(S, B) ->
                    case erx_f2fs_core:write(S, Ino, [{Block, block_of($s)} || Block <- Blocks], Size, 0, B) of
                        {need, _} = Need ->
                            Need;
                        Answer ->
                            counters:add(Runs, 1, 1),
                            ?assert(counters:get(Runs, 1) =< 4),
                            Answer
                    end
            end,
    Read = fun(Wanted) ->
                   [?assertNot(is_map_key(A, get(read))) || A <- Wanted],
                   put(read, maps:merge(get(read), maps:from_keys(Wanted, true))),
                   maps:from_list([{A, maps:get(A, Medium, <<0:(?BLOCK * 8)>>)} || A <- Wanted])
           end,
    put(read, #{}),
    Answer = erx_f2fs_cached:pooled(erx_f2fs_cached:cache(Mounted), State, Write, Read, ?ROUNDS),
    erase(read),
    Answer.

%%% The fsync decision (docs/design-f2fs.md, "fsync")

%% The facts of a regular file of one link that nothing since the
%% checkpoint keeps from a record.
recordable() ->
    #{regular => true, inline => false, links => 1, names_changed => false, freed => false, created => none,
      recorded => false, record_nodes => 1, blocks => 100, user_blocks => 100, charge => erx_f2fs_core:charge_bound() - 3}.

a_one_link_regular_file_takes_a_record_test() ->
    New = #{parent_created => false, name_held => false},
    ?assertEqual(record, erx_f2fs_plan:fsync_route(recordable())),
    ?assertEqual(record, erx_f2fs_plan:fsync_route((recordable())#{created := New, charge := 0})).

each_route_the_design_sends_to_a_checkpoint_takes_one_test_() ->
    Bound = erx_f2fs_core:charge_bound(),
    New = #{parent_created => false, name_held => false},
    Routes = [{"a directory, a symlink or another kind", #{regular => false}},
              {"a file of inline data, which replay refuses", #{inline => true}},
              {"a file of two links", #{links => 2}},
              {"a file of no link", #{links => 0}},
              {"a name linked, moved or removed", #{names_changed => true}},
              {"created in a directory created since", #{created => New#{parent_created := true}, charge => 0}},
              {"created under a name the committed tree holds", #{created => New#{name_held := true}, charge => 0}},
              {"a node freed", #{freed => true}},
              {"more blocks than user_block_count", #{blocks => 101}},
              {"the record's nodes past the charge bound", #{record_nodes => 2}},
              {"the dentry mark past the charge bound", #{created => New, charge => Bound - 10}}],
    [{Name, ?_assertEqual(checkpoint, erx_f2fs_plan:fsync_route(maps:merge(recordable(), Facts)))}
     || {Name, Facts} <- Routes].

%% Over every combination of the epoch's facts, a record exactly when
%% each holds its one value that admits it.
the_decision_over_every_combination_of_the_facts_test() ->
    Bound = erx_f2fs_core:charge_bound(),
    Created = [none | [#{parent_created => P, name_held => H} || P <- [false, true], H <- [false, true]]],
    Combinations = [#{regular => R, inline => I, links => L, names_changed => N, freed => F, created => C,
                      recorded => Rec, record_nodes => 1, blocks => B, user_blocks => 100, charge => Charge}
                    || R <- [true, false], I <- [false, true], L <- [0, 1, 2], N <- [false, true],
                       F <- [false, true], C <- Created, Rec <- [false, true], B <- [100, 101],
                       Charge <- [0, Bound - 3, Bound - 11]],
    Admits = fun(#{regular := R, inline := I, links := L, names_changed := N, freed := F, created := C,
                   recorded := Rec, blocks := B, charge := Charge}) ->
                     Mark = case {C, Rec} of {none, _} -> 0; {#{}, true} -> 0; {#{}, false} -> 8 end,
                     R andalso not I andalso L =:= 1 andalso not N andalso not F andalso B =< 100 andalso
                         lists:member(C, [none, #{parent_created => false, name_held => false}]) andalso
                         Charge + 3 + Mark =< Bound
             end,
    ?assertEqual([], [Facts || Facts <- Combinations,
                               (erx_f2fs_plan:fsync_route(Facts) =:= record) =/= Admits(Facts)]),
    ?assert(lists:any(Admits, Combinations)).

%% The longest chain the mount takes erXos's writer to leave,
%% recorded_nodes/0, is the most records of one node each an epoch takes:
%% the last of them is still a record and one more takes a checkpoint, at
%% three blocks of the charge each.
the_chain_bound_is_the_most_one_node_records_an_epoch_takes_test() ->
    Nodes = erx_f2fs_plan:recorded_nodes(),
    Last = (recordable())#{charge := 3 * (Nodes - 1)},
    ?assertEqual(record, erx_f2fs_plan:fsync_route(Last)),
    ?assertEqual(checkpoint, erx_f2fs_plan:fsync_route(Last#{charge := 3 * Nodes})).

%% A fresh volume mounted read-write: its state, a cache and its medium.
world() -> world(fresh()).

%% Image mounted read-write: its state, a cache and its medium.
world({_Partition, Medium} = Image) ->
    {ok, Mounted} = mount(Image),
    {state(Mounted, Medium), erx_f2fs_cached:cache(Mounted), Medium}.

%% Change's answer, and the world with it made.
change({State, Cache, Medium}, Change) ->
    {{ok, {Answer, _Altered, Changed}}, _} =
        erx_f2fs_cached:pooled(Cache, State, fun(S, B) -> erx_f2fs_core:change(S, Change, 0, B) end, Medium, ?ROUNDS),
    {Answer, {Changed, Cache, Medium}}.

%% The world with each of Changes made in order.
changed(World, Changes) ->
    lists:foldl(fun(Change, W) -> element(2, change(W, Change)) end, World, Changes).

%% The inode a create of Name in Dir makes, of Kind, and the world after it.
made(World, Dir, Name, Kind) ->
    {{made, Ino, _Inode}, Made} = change(World, {create, Dir, Name, Kind, 8#644}),
    {Ino, Made}.

%% The world once a checkpoint commits it, over a fresh cache of the
%% medium the checkpoint wrote.
committed({State, _Cache, Medium}) ->
    {Plan, Committed} = checkpoint(State, Medium),
    {Committed, erx_f2fs_cached:cache(Committed), written(Medium, Plan)}.

%% The facts an fsync of Ino decides on in World, and its route.
route({State, Cache, Medium}, Ino) ->
    {ok, Facts} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:fsync_facts(State, Ino, B) end,
                                       Medium, ?ROUNDS),
    {Facts, erx_f2fs_plan:fsync_route(Facts)}.

%% An fsync's plan in World: {ok, Plan, State}, or checkpoint.
fsync_plan({State, Cache, Medium}, Ino) ->
    case erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_plan:fsync(State, Ino, B) end, Medium, ?ROUNDS) of
        {ok, Plan, _Kinds, Recorded} -> {ok, Plan, Recorded};
        checkpoint -> checkpoint
    end.

%% A new file's record (docs/design-f2fs.md, "fsync"): two phases, the
%% first the pre-image at the address the commit block takes, the second
%% the commit block, with the fsync and dentry marks and the epoch's
%% cp_ver, which the pre-image holds inverted and is otherwise the same.
%% Once written the inode lives at that block and is clean, the record's
%% charge is on the chain, and a second fsync of the clean file writes
%% nothing; a change makes it dirty again, and its record then carries no
%% dentry mark, the file having one in the epoch.
a_record_writes_the_commit_block_over_its_pre_image_and_leaves_the_file_clean_test() ->
    {F, {State0, _, _} = Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    #{chain := Chain0} = erx_f2fs_core:charge(State0),
    {ok, [[{A, Pre}], [{A, Commit}]], Recorded} = fsync_plan(Made, F),
    #{volume := #{superblock := Super, checkpoint := #{checkpoint_ver := Version, crc := Crc}}} =
        erx_f2fs_core:epoch(Recorded),
    {ok, {inode, #{footer := #{flag := Flag, cp_ver := CpVer}}}} = erx_f2fs_codec:node(Super, Commit),
    Marks = ?ERX_F2FS_NODE_MARK_FSYNC bor ?ERX_F2FS_NODE_MARK_DENTRY,
    ?assertEqual(Marks, Flag band Marks),
    ?assertEqual(Version bor (Crc bsl 32), CpVer),
    <<Same:4084/binary, PreVer:64, Tail:4/binary>> = Pre,
    ?assertEqual(<<Same/binary, (bnot PreVer band (1 bsl 64 - 1)):64, Tail/binary>>, Commit),
    #{nodes := Dirty} = erx_f2fs_core:dirty(Recorded),
    ?assertNot(lists:keymember(F, 1, Dirty)),
    ?assertEqual(Chain0 + 3 + 8, maps:get(chain, erx_f2fs_core:charge(Recorded))),
    Written = {Recorded, erx_f2fs_cached:cache(Recorded), written(element(3, Made), [[{A, Commit}]])},
    ?assertMatch({ok, #{address := A, dirty := false}},
                 erx_f2fs_cached:over(element(2, Written), fun(B) -> erx_f2fs_core:held_node(Recorded, F, B) end,
                                      element(3, Written), ?ROUNDS)),
    ?assertMatch({ok, [], _}, fsync_plan(Written, F)),
    Changed = changed(Written, [{setattr, F, #{mode => 8#600}}]),
    {ok, [_, [{_, Again}]], _} = fsync_plan(Changed, F),
    {ok, {inode, #{footer := #{flag := AgainFlag}}}} = erx_f2fs_codec:node(Super, Again),
    ?assertEqual(?ERX_F2FS_NODE_MARK_FSYNC, AgainFlag band Marks).

%% A file of two links takes a checkpoint, never a record.
a_file_of_two_links_takes_a_checkpoint_test() ->
    {F, Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    Linked = changed(committed(Made), [{link, ?ERX_F2FS_ROOT_INO, <<"g">>, F}]),
    ?assertEqual(checkpoint, fsync_plan(committed(Linked), F)).

%% A name a record's dentry mark made durable is a committed name: a file
%% renamed away from it after its record, and a new file made under it,
%% takes a checkpoint, since the new file's dentry mark would remove the
%% first file's replayed name and free it.
a_name_a_record_made_durable_is_held_test() ->
    {F, Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"n">>, regular),
    {ok, Plan, Recorded} = fsync_plan(Made, F),
    Written = {Recorded, erx_f2fs_cached:cache(Recorded), written(element(3, Made), Plan)},
    Renamed = changed(Written, [{rename, ?ERX_F2FS_ROOT_INO, <<"n">>, ?ERX_F2FS_ROOT_INO, <<"m">>}]),
    {G, Again} = made(Renamed, ?ERX_F2FS_ROOT_INO, <<"n">>, regular),
    ?assertMatch({#{created := #{name_held := true}}, checkpoint}, route(Again, G)).

a_new_file_and_a_committed_one_of_one_link_take_a_record_test() ->
    {F, Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    ?assertMatch({#{created := #{parent_created := false, name_held := false}, record_nodes := 1}, record},
                 route(Made, F)),
    ?assertMatch({#{created := none, names_changed := false, freed := false}, record}, route(committed(Made), F)).

%% Each change that keeps a file from a record is a fact the volume keeps
%% where the change is made, and the checkpoint empties.
each_fact_is_kept_where_its_change_is_made_test_() ->
    Root = ?ERX_F2FS_ROOT_INO,
    {timeout, 120,
     fun() ->
             {F, Made} = made(world(), Root, <<"f">>, regular),
             Committed = committed(Made),
             Linked = changed(Made, [{link, Root, <<"g">>, F}]),
             ?assertMatch({#{links := 2, names_changed := true}, checkpoint}, route(Linked, F)),
             ?assertMatch({#{links := 1, names_changed := true}, checkpoint},
                          route(changed(Linked, [{unlink, Root, <<"g">>}]), F)),
             ?assertMatch({#{names_changed := true}, checkpoint},
                          route(changed(Committed, [{rename, Root, <<"f">>, Root, <<"h">>}]), F)),
             %% A committed second name removed leaves one link, but the
             %% committed tree still holds both names.
             TwoNames = committed(changed(Made, [{link, Root, <<"g">>, F}])),
             ?assertMatch({#{links := 1, names_changed := true}, checkpoint},
                          route(changed(TwoNames, [{unlink, Root, <<"g">>}]), F)),
             ?assertMatch({#{created := none, names_changed := false}, checkpoint}, route(TwoNames, F)),
             {D, WithDir} = made(world(), Root, <<"d">>, directory),
             {InDir, InNewDir} = made(WithDir, D, <<"f">>, regular),
             ?assertMatch({#{created := #{parent_created := true}}, checkpoint}, route(InNewDir, InDir)),
             ?assertMatch({#{regular := false}, checkpoint}, route(InNewDir, D)),
             {Again, Reused} = made(changed(Committed, [{unlink, Root, <<"f">>}]), Root, <<"f">>, regular),
             ?assertMatch({#{created := #{name_held := true}}, checkpoint}, route(Reused, Again)),
             {Twice, Uncommitted} = made(changed(Made, [{unlink, Root, <<"f">>}]), Root, <<"f">>, regular),
             ?assertMatch({#{created := #{name_held := false}}, record}, route(Uncommitted, Twice)),
             {Moved, RenamedAway} = made(changed(Committed, [{rename, Root, <<"f">>, Root, <<"h">>}]),
                                         Root, <<"f">>, regular),
             ?assertMatch({#{created := #{name_held := true}}, checkpoint}, route(RenamedAway, Moved))
     end}.

a_freed_node_keeps_its_file_from_a_record_test() ->
    {F, {State, Cache, Medium} = Made} = made(world(), ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    {ok, #{addresses := Array}} = erx_f2fs_cached:over(Cache, fun(B) -> erx_f2fs_core:inode(erx_f2fs_core:view(State), F, B) end,
                                                        Medium, ?ROUNDS),
    Dirty = setelement(1, Made, written_block(Cache, State, F, byte_size(Array) div 4, Medium)),
    %% Its record writes its dirty direct node beside its inode block.
    ?assertMatch({#{record_nodes := 2}, record}, route(Dirty, F)),
    Written = committed(Dirty),
    ?assertMatch({#{freed := false, record_nodes := 1}, record}, route(Written, F)),
    ?assertMatch({#{freed := true}, checkpoint}, route(pruned(Written, F), F)).

%% The world with file Ino's blocks freed from block 0 on, a step at a time.
pruned(World, Ino) -> pruned(World, Ino, 0).

%% The world with file Ino's blocks freed from block From on, a step at a
%% time.
pruned(World, Ino, From) ->
    case change(World, {prune, Ino, From}) of
        {done, Pruned} -> Pruned;
        {more, Pruned} -> pruned(Pruned, Ino, From)
    end.

%%% The free set and count a commit leaves (docs/design-f2fs.md, "Checkpoints")

%% Over random runs of writes and rewrites of up to 128 blocks, truncates,
%% fsyncs, checkpoints and remounts that replay their chain, of three files
%% of up to 192 blocks a checkpoint committed, on volumes with sections of
%% one segment and of two, the free set and the header's
%% free_segment_count after every commit are what a recount of the SIT
%% gives, and the SIT's count of empty entries is its recount after every
%% step. The files are small and rewritten often, so sections empty and
%% join the free set through the epoch's changed segments and through the
%% sections withheld; the walks see at least ?WALK_JOINED join, and at
%% least one join that no segment the epoch changed explains, a section
%% freed only because it was withheld, so a commit that drops the withheld
%% sections fails here whatever the walks' seeds.
-define(WALK_STEPS, 400).
-define(WALK_FILES, 3).
-define(WALK_BLOCKS, 192).
-define(WALK_JOINED, 40).

the_free_set_and_count_are_the_recount_after_every_commit_test_() ->
    Small = fresh(128 * ?MIB_SECTORS),
    {timeout, 900, fun() ->
                           Joins = [free_walk(Image, Seed) || {Image, Seed} <- [{Small, 1}, {Small, 2}, {Small, 3},
                                                                              {wide(Small), 4}, {wide(Small), 5},
                                                                              {wide(Small), 6}]],
                           {Joined, Withheld} = lists:foldl(fun joins/2, {0, 0}, Joins),
                           ?assertMatch(J when J >= ?WALK_JOINED, Joined),
                           ?assertMatch(W when W > 0, Withheld)
                   end}.

%% How many sections joined the free set over a walk of Image, and how
%% many of them only because they were withheld.
free_walk({Partition, _} = Image, Seed) ->
    rand:seed(exsss, {16#f2ee, Seed, 16#5e7}),
    {Files, World} = lists:mapfoldl(fun(N, W) -> made(W, ?ERX_F2FS_ROOT_INO, integer_to_binary(N), regular) end,
                                    world(Image), lists:seq(1, ?WALK_FILES)),
    {_, Joins} = lists:foldl(fun(_, {W, J}) -> walk_step(Partition, Files, W, J) end, walk_commit(World),
                             lists:seq(1, ?WALK_STEPS)),
    Joins.

joins({Joined, Withheld}, {AllJoined, AllWithheld}) -> {AllJoined + Joined, AllWithheld + Withheld}.

%% World after one random step on one of Files, and Joins with the joins
%% the step's commit made, if it made one.
walk_step(Partition, Files, {_State, _Cache, Medium} = World, Joins) ->
    File = lists:nth(rand:uniform(length(Files)), Files),
    {{Stepped, _, _} = Next, StepJoins} = case rand:uniform(20) of
                                              N when N =< 10 -> walk_write(World, File);
                                              N when N =< 12 -> {walk_truncate(World, File), {0, 0}};
                                              N when N =< 15 ->
                                                  case fsync_plan(World, File) of
                                                      {ok, Plan, Recorded} -> {recached(Recorded, written(Medium, Plan)), {0, 0}};
                                                      checkpoint -> walk_commit(World)
                                                  end;
                                              N when N =< 18 -> walk_commit(World);
                                              _ -> walk_remount(Partition, Medium)
                                          end,
    #{volume := #{sit := Sit}} = erx_f2fs_core:epoch(Stepped),
    ?assertEqual(length([E || #{valid_blocks := 0} = E <- erx_f2fs_sit:to_list(Sit)]), erx_f2fs_sit:empty(Sit)),
    {Next, joins(StepJoins, Joins)}.

%% A write of 1 to 128 blocks of File within its first ?WALK_BLOCKS,
%% drained to the medium; a checkpoint instead when its step cannot be
%% taken.
walk_write({State, Cache, Medium} = World, File) ->
    First = rand:uniform(?WALK_BLOCKS div 3) - 1,
    Blocks = [{B, block_of(B)} || B <- lists:seq(First, First + rand:uniform(?WALK_BLOCKS * 2 div 3) - 1)],
    Size = (First + length(Blocks)) * ?BLOCK,
    Write = fun(S, B) ->
                    case erx_f2fs_core:write(S, File, Blocks, Size, 0, B) of
                        {ok, {_, Dirty}} -> erx_f2fs_plan:drain(Dirty, {file, File}, B);
                        Other -> Other
                    end
            end,
    case erx_f2fs_cached:pooled(Cache, State, Write, Medium, ?ROUNDS) of
        {{ok, Runs, _Kinds, Drained}, _} -> {recached(Drained, written(Medium, [Runs])), {0, 0}};
        {_Refused, _} -> walk_commit(World)
    end.

%% File cut to a random size below ?WALK_BLOCKS blocks, its blocks past
%% it freed.
walk_truncate(World, File) ->
    Blocks = rand:uniform(?WALK_BLOCKS) - 1,
    pruned(changed(World, [{setattr, File, #{size => Blocks * ?BLOCK}}]), File, Blocks).

%% World once a checkpoint commits it, its free set and the header's free
%% segment count checked against a recount of the SIT, and the commit's
%% joins: how many sections joined the free set, and how many of them no
%% segment the epoch changed holds, so only their being withheld made
%% them candidates. The epoch is the one of the state committed/3 is
%% handed, which the checkpoint's own writes have changed too.
walk_commit({State, _Cache, Medium}) ->
    {{Plan, Committed}, Handed} = committing(fun() -> checkpoint(State, Medium) end),
    #{volume := #{checkpoint := #{free_segment_count := Count}}} = erx_f2fs_core:epoch(Committed),
    ?assertEqual(recount(Committed), {erx_f2fs_core:free_sections(Committed), Count}),
    #{volume := #{superblock := #{segs_per_sec := S}}, sit_segments := Changed} = erx_f2fs_core:epoch(Handed),
    Joined = erx_f2fs_core:free_sections(Committed) -- erx_f2fs_core:free_sections(Handed),
    Withheld = Joined -- [Segno div S || Segno <- Changed],
    {recached(Committed, written(Medium, Plan)), {length(Joined), length(Withheld)}}.

%% Fun's value, and the state the one erx_f2fs_core:committed/3 call Fun
%% makes is handed. A process's calls trace only to another process, so a
%% tracer of its own collects the call, every trace message delivered to
%% it before trace_delivered/1 answers.
committing(Fun) ->
    MFA = {erx_f2fs_core, committed, 3},
    {module, _} = code:ensure_loaded(erx_f2fs_core),
    Tracer = spawn_link(fun() -> commits([]) end),
    1 = erlang:trace_pattern(MFA, true, [local]),
    1 = erlang:trace(self(), true, [call, {tracer, Tracer}]),
    try
        Value = Fun(),
        erlang:trace(self(), false, [call]),
        Delivered = erlang:trace_delivered(self()),
        receive {trace_delivered, _, Delivered} -> ok end,
        Tracer ! {commits, self()},
        receive {Tracer, Handed} -> ?assertMatch([_], Handed), {Value, hd(Handed)} end
    after
        erlang:trace(self(), false, [call]),
        erlang:trace_pattern(MFA, false, [local]),
        unlink(Tracer),
        exit(Tracer, kill)
    end.

%% The states committed/3 was handed, as the tracer collects them.
commits(Handed) ->
    receive
        {trace, _, call, {erx_f2fs_core, committed, [State | _]}} -> commits([State | Handed]);
        {commits, From} -> From ! {self(), Handed}
    end.

%% The medium mounted again, as a cut leaves it: its chain replayed and
%% the mount checkpoint committed.
walk_remount(Partition, Medium) ->
    {ok, Mounted} = mount({Partition, Medium}),
    State = state(Mounted, Medium),
    {{ok, Replayed}, _} = erx_f2fs_cached:pooled(erx_f2fs_cached:cache(Mounted), State,
                                                 fun(S, B) -> erx_f2fs_core:replay(S, Mounted, 0, B) end, Medium, ?ROUNDS),
    walk_commit(recached(Replayed, Medium)).

recached(State, Medium) -> {State, erx_f2fs_cached:cache(State), Medium}.

%% The free sections and the free segment count a recount of State's SIT
%% gives: sections with no valid block that no log holds, and segments
%% with none that are no log's.
recount(State) ->
    #{volume := #{superblock := #{segs_per_sec := S, main_blkaddr := Main}, sit := Sit}} = erx_f2fs_core:epoch(State),
    Empty = ordsets:from_list([Segno || {Segno, #{valid_blocks := 0}} <- lists:enumerate(0, erx_f2fs_sit:to_list(Sit))]),
    LogSegments = lists:usort([(A - Main) div ?SEG || A <- erx_f2fs_core:logs(State)]),
    LogSections = [Segno div S || Segno <- LogSegments],
    Free = [Sec || Sec <- lists:seq(0, erx_f2fs_sit:segments(Sit) div S - 1), not lists:member(Sec, LogSections),
                   lists:all(fun(Segno) -> ordsets:is_element(Segno, Empty) end, lists:seq(Sec * S, Sec * S + S - 1))],
    {Free, length(ordsets:subtract(Empty, LogSegments))}.

%% A commit reads the SIT entries of its candidates only, and no
%% checkpoint walks the SIT (docs/design-f2fs.md, "Checkpoints"): on a
%% volume of 60 GiB, about 30 k sections, after 16 one-block writes,
%% committed/3 reads at most segs_per_sec entries for each section of a
%% segment the epoch changed and each log's section, which the mount
%% withheld (a fresh mount moves no log, so the logs' sections now are the
%% ones it withheld), and the checkpoint walks the SIT never.
a_commit_reads_the_sit_entries_of_its_candidates_only_test_() ->
    {timeout, 300, fun commit_reads/0}.

commit_reads() ->
    {_Partition, Medium} = Fresh = fresh(60 * 1024 * ?MIB_SECTORS),
    {ok, #{superblock := #{segs_per_sec := S, main_blkaddr := Main}} = Mounted} = mount(Fresh),
    Cache = erx_f2fs_cached:cache(Mounted),
    {Ino, {Made, _, _}} = made({state(Mounted, Medium), Cache, Medium}, ?ERX_F2FS_ROOT_INO, <<"f">>, regular),
    Written = lists:foldl(fun(Block, St) -> written_block(Cache, St, Ino, Block, Medium) end, Made, lists:seq(0, 15)),
    #{sit_segments := Dirty, volume := #{checkpoint := Header}} = erx_f2fs_core:epoch(Written),
    Candidates = lists:usort([Segno div S || Segno <- Dirty] ++
                                 [(A - Main) div ?SEG div S || A <- erx_f2fs_core:logs(Written)]),
    Get = {erx_f2fs_sit, get, 2},
    Walks = [{erx_f2fs_sit, fold, 3}, {erx_f2fs_sit, to_list, 1}],
    #{Get := Reads} = calls([Get], fun() -> erx_f2fs_core:committed(Written, Header, 0) end),
    ?assertMatch({R, Bound} when R =< Bound, {Reads, S * length(Candidates)}),
    ?assertEqual(maps:from_keys(Walks, 0), calls(Walks, fun() -> checkpoint(Written, Medium) end)).
