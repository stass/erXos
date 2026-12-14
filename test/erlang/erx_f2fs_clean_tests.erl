%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_clean_tests).
-moduledoc """
EUnit cases for erXos's F2FS cleaner, erx_f2fs_clean (docs/design-f2fs.md,
"The cleaner", and the unit rows of "Unit and property tests"), over core
states built directly from erx_f2fs_format's volumes on a medium held in a
map: a driver that does what the volume does with a step, admitting it by
the room rule, cleaning between requests while erx_f2fs_clean:due/1 says
so and in the foreground when the rule refuses a request, and taking the
checkpoints the cleaner asks for, fills a volume with a few files and
churns them with overwrites. At every format size, and with sections of
1, 2, 4 and 8 segments, every state it adopts leaves need free sections,
no write meets enospc, the cleaner empties victims, no cleaning step moves
more than a segment's 512 blocks, and a fresh mount reads every file's
blocks as last written.
""".

%% A volume re-described with wider sections, for the volume's cleaning
%% cases (erx_f2fs_clean_volume_tests).
-export([wide/2]).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(BLOCK, 4096).
%% The most needs a step of these tests answers in (erx_f2fs_cached).
-define(ROUNDS, 64).
-define(SEG, 512).
-define(MIB_SECTORS, 2048).
-define(ALLOWANCE, (64 bsl 20)).
%% The blocks one churn write overwrites at most, and the steps one request
%% waits on at most before the driver calls the volume stuck.
-define(RUN, 16).
-define(STEPS, 4096).
%% The blocks one write covers at most, erx_f2fs_request's.
-define(WRITE_BLOCKS, erx_f2fs_request:write_blocks()).
%% The cleaning steps the driver runs between two requests at most.
-define(BACKGROUND, 4).
-define(FILES, 4).

%%% The cases

filling_and_churning_at_every_format_size_keeps_need_covered_test_() ->
    [{lists:flatten(io_lib:format("~b MiB", [MiB])), {timeout, 600, fun() -> churned(format(MiB), 1) end}}
     || MiB <- [64, 96]].

filling_and_churning_with_wide_sections_moves_a_segment_a_step_test_() ->
    [{lists:flatten(io_lib:format("~b-segment sections", [S])),
      {timeout, 600, fun() -> churned(wide(format(48 * S + 16), S), S) end}}
     || S <- [1, 2, 4, 8]].

%% A victim never outlives its section's freeing: once its blocks are moved
%% and the checkpoint it asks for commits, the section is free and no
%% victim is in progress, so a log that takes the section and fills it
%% again never makes it the victim of a cleaning that gains nothing; and
%% a section passed over is a candidate again once that commit frees it.
a_victim_ends_with_the_commit_that_frees_it_test() ->
    {Ino, World0} = created(mounted(format(64)), <<"f">>),
    #{state := State0} = World1 = checkpointed(written(World0, Ino, lists:seq(0, ?SEG + 63))),
    [{Section, _} | _] = lists:reverse(lists:keysort(2, erx_f2fs_core:closed(State0))),
    World = World1#{state := erx_f2fs_core:put_victim(State0, Section)},
    {moved, #{state := Emptied, medium := Medium} = Moved} = cleaning(World),
    ?assertEqual({ok, checkpoint}, erx_f2fs_cached:answered(Emptied, fun(B) -> erx_f2fs_clean:step(Emptied, B) end, Medium, ?ROUNDS)),
    #{state := Committed} = checkpointed(Moved),
    ?assert(lists:member(Section, erx_f2fs_core:free_sections(Committed))),
    ?assertEqual(none, erx_f2fs_core:victim(Committed)),
    #{state := Unpassed} = checkpointed(Moved#{state := erx_f2fs_core:pass_over(Emptied, Section)}),
    ?assertEqual({true, []}, {lists:member(Section, erx_f2fs_core:free_sections(Unpassed)),
                              gb_sets:to_list(erx_f2fs_core:passed(Unpassed))}).

%% A cleaning step is held to the dirty state's share like any step
%% (docs/design-f2fs.md, "The room rule"): its moves are capped to the
%% nodes the share has room for, so the state it leaves is within the
%% share, and with no room left the cleaner asks for the checkpoint that
%% empties the dirty state. Nine files of 64 blocks each fill the first
%% data section with the blocks of eight inodes, and a tenth of 440
%% leaves the warm data log 8 blocks short of its segment's end, so the
%% moves cross into the next and leave one segment's summaries
%% unpublished; remounted with a share of those summaries and three
%% blocks, a step over that section dirties at most three nodes.
a_cleaning_step_stays_within_the_dirty_states_share_test() ->
    {Partition, _} = Image = format(64),
    Filled = lists:foldl(fun(N, World0) ->
                                 {Ino, World} = created(World0, <<"f", (integer_to_binary(N))/binary>>),
                                 written(World, Ino, lists:seq(0, 63))
                         end, mounted(Image), lists:seq(1, 9)),
    {Last, Tenth} = created(Filled, <<"f10">>),
    #{state := Full, medium := Medium} = checkpointed(written(Tenth, Last, lists:seq(0, 439))),
    [{Section, _} | _] = lists:reverse(lists:keysort(2, erx_f2fs_core:closed(Full))),
    #{nodes := Node, summaries := Summaries} = erx_f2fs_core:dirty_charges(Full),
    Share = 3 * Node + Summaries,
    #{state := State0} = World0 = mounted({Partition, Medium}, Share),
    World = World0#{state := erx_f2fs_core:put_victim(State0, Section)},
    {moved, #{state := Moved}} = cleaning(World),
    ?assert(erx_f2fs_core:dirty_state_bytes(Moved) =< Share),
    ?assert(erx_f2fs_core:within_bounds(Moved)),
    #{state := None} = mounted({Partition, Medium}, 0),
    ?assertEqual({ok, checkpoint},
                 erx_f2fs_cached:answered(None, fun(B) -> erx_f2fs_clean:step(erx_f2fs_core:put_victim(None, Section), B) end,
                                          Medium, ?ROUNDS)).

%% Whether the cleaner is due, and whether the room rule admits a step,
%% cost the same on any volume: due/1 and room/2 read the free set's size,
%% which the set keeps itself, and never walk it, so asking of a volume of
%% 4 GiB, with 64 times the segments of one of 64 MiB, takes no more
%% reductions (docs/design-f2fs.md, "The cleaner").
the_due_check_costs_the_same_on_any_volume_test_() ->
    {timeout, 600,
     fun() ->
             Checks = [fun erx_f2fs_clean:due/1, fun(State) -> erx_f2fs_core:room(State, step) end],
             [Small, Large] = [[reductions(Check, State) || Check <- Checks]
                               || MiB <- [64, 4096], #{state := State} <- [mounted(format(MiB))]],
             ?assertMatch([{S, L}, {S2, L2}] when L =< S andalso L2 =< S2, lists:zip(Small, Large))
     end}.

%% A data block is live only while the node its summary entry names holds
%% its address at the entry's index: a closed section moves each of its
%% valid blocks, but with every entry of its SSA block naming the slot
%% after its own, no block of it is moved and the step answers that no
%% node holds them, with the state that passes the section over, so the
%% next step does not choose it again.
a_block_is_moved_only_while_its_summary_slot_holds_it_test() ->
    {Ino, World} = created(mounted(format(64)), <<"f">>),
    #{state := State, medium := Medium} = checkpointed(written(World, Ino, lists:seq(0, ?SEG + 63))),
    [{Section, Valid} | _] = lists:reverse(lists:keysort(2, erx_f2fs_core:closed(State))),
    #{superblock := #{ssa_blkaddr := Ssa, segs_per_sec := 1}} = erx_f2fs_core:view(State),
    {ok, #{entries := Entries, entry_type := Type}} = erx_f2fs_codec:summary_block(maps:get(Ssa + Section, Medium)),
    Shifted = erx_f2fs_codec:encode_summary_block([E#{ofs_in_node := I + 1} || #{ofs_in_node := I} = E <- Entries],
                                                  Type),
    Victim = erx_f2fs_core:put_victim(State, Section),
    {ok, {moved, Moved, _Next}} = erx_f2fs_cached:answered(Victim, fun(B) -> erx_f2fs_clean:step(Victim, B) end, Medium, ?ROUNDS),
    ?assertEqual(Valid, length(Moved)),
    Damaged = Medium#{Ssa + Section => Shifted},
    {error, {clean, unowned}, Passed} = erx_f2fs_cached:answered(Victim, fun(B) -> erx_f2fs_clean:step(Victim, B) end, Damaged, ?ROUNDS),
    ?assertEqual({[Section], none}, {gb_sets:to_list(erx_f2fs_core:passed(Passed)), erx_f2fs_core:victim(Passed)}),
    ?assertMatch({ok, _}, erx_f2fs_cached:answered(Passed, fun(B) -> erx_f2fs_clean:step(Passed, B) end, Damaged, ?ROUNDS)).

%% Fills Image's volume to nine tenths of the space it offers with
%% ?FILES files, overwrites twice that space in runs, and checks the
%% driver's findings and a fresh mount's reads.
churned({Partition, _} = Image, S) ->
    #{state := State0} = World0 = mounted(Image),
    #{superblock := #{section_count := Sections, segs_per_sec := S}} = Volume = erx_f2fs_core:view(State0),
    ?assert(Sections > 16),
    Space = erx_f2fs_mount:offered(Volume),
    FileBlocks = Space * 9 div 10 div ?FILES,
    {Inos, World1} = lists:mapfoldl(fun(N, W) -> created(W, <<"f", (integer_to_binary(N))/binary>>) end,
                                    World0, lists:seq(1, ?FILES)),
    World2 = lists:foldl(fun({Ino, First}, W) ->
                                 written(W, Ino, lists:seq(First, min(First + 63, FileBlocks - 1)))
                         end, World1, [{Ino, First} || Ino <- Inos, First <- lists:seq(0, FileBlocks - 1, 64)]),
    Churned = churn(World2#{rand := rand:seed_s(exsss, {S, Sections, 7})}, Inos, FileBlocks, 2 * Space),
    #{medium := Medium, victims := Victims, largest := Largest, model := Model} = checkpointed(Churned),
    ?assert(Victims >= 3),
    ?assert(Largest =< ?SEG),
    {ok, Mounted} = erx_f2fs_cached:mounted(fun(B) -> erx_f2fs_mount:mount(Partition, ?ALLOWANCE, B) end, Medium, ?ROUNDS),
    lists:foreach(fun(Ino) -> read_back(Mounted, Medium, Ino, FileBlocks, Model) end, Inos).

%%% The driver: what the volume does with each step

%% The world after Count overwritten blocks, in runs of up to ?RUN of a
%% random file at a random block.
churn(World, _Inos, _FileBlocks, Count) when Count =< 0 ->
    World;
churn(#{rand := Rand0} = World, Inos, FileBlocks, Count) ->
    {I, Rand1} = rand:uniform_s(length(Inos), Rand0),
    {Length, Rand2} = rand:uniform_s(?RUN, Rand1),
    {First, Rand3} = rand:uniform_s(FileBlocks - Length + 1, Rand2),
    Blocks = lists:seq(First - 1, First + Length - 2),
    churn(written(World#{rand := Rand3}, lists:nth(I, Inos), Blocks), Inos, FileBlocks, Count - Length).

%% The world with file Ino's Blocks written afresh, each a block of a tag
%% one past the tag it held, by writes of at most the ?WRITE_BLOCKS blocks the volume
%% takes in one (docs/design-f2fs.md, "Operations"), each a step.
written(World, Ino, Blocks) ->
    case length(Blocks) > ?WRITE_BLOCKS of
        true ->
            {First, Rest} = lists:split(?WRITE_BLOCKS, Blocks),
            written(written(World, Ino, First), Ino, Rest);
        false ->
            written_step(World, Ino, Blocks)
    end.

%% One write of Blocks, at most ?WRITE_BLOCKS of them, as written/3 takes it.
written_step(#{model := Model} = World, Ino, Blocks) ->
    Tagged = [{Block, (maps:get({Ino, Block}, Model, 0) + 1) band 255} || Block <- Blocks],
    Size = (lists:max(Blocks) + 1) * ?BLOCK,
    Step = fun(State, B) ->
                   case erx_f2fs_core:write(State, Ino, [{Block, pattern(Tag)} || {Block, Tag} <- Tagged], Size, 0, B) of
                       {ok, {_Altered, Written}} -> {ok, {ok, Written, []}};
                       Other -> Other
                   end
           end,
    {ok, Done} = requested(World, Step, ?STEPS),
    Done#{model := put_all([{{Ino, Block}, Tag} || {Block, Tag} <- Tagged], Model)}.

%% File Name made in the root: its inode's nid and the world after.
created(World, Name) ->
    Step = fun(State, B) ->
                   case erx_f2fs_core:change(State, {create, ?ERX_F2FS_ROOT_INO, Name, regular, 8#644}, 0, B) of
                       {ok, {{made, Nid, _Inode}, _Altered, Made}} -> {ok, {Nid, Made, []}};
                       Other -> Other
                   end
           end,
    requested(World, Step, ?STEPS).

%% Request Step's answer and the world after it, run as the volume runs
%% it, Step answering {ok, {Answer, State, Writes}}: admitted when
%% the state it leaves has room for a step, else tried again once a
%% cleaning step or a checkpoint has made progress; then cleaning between
%% requests while it is due.
requested(_World, _Step, 0) ->
    error(stuck);
requested(#{state := State, medium := Medium} = World, Step, Left) ->
    {Stepped, Scanned} = erx_f2fs_cached:pooled(State, Step, Medium, ?ROUNDS),
    case Stepped of
        {ok, {Answer, Next, Writes}} ->
            case erx_f2fs_core:room(Next, step) of
                true -> {Answer, background(adopted(World, Next, Writes), ?BACKGROUND)};
                false -> requested(cleaned(World#{state := Scanned}), Step, Left - 1)
            end;
        no_room ->
            requested(cleaned(World#{state := Scanned}), Step, Left - 1);
        {error, {space, full}} = Full ->
            error(Full)
    end.

%% Cleaning steps between requests, up to Left, while the cleaner is due
%% and each step has room.
background(World, 0) ->
    World;
background(#{state := State} = World, Left) ->
    case erx_f2fs_clean:due(State) andalso cleaning(World) of
        {moved, Next} -> background(Next, Left - 1);
        _ -> World
    end.

%% The world after one round of foreground cleaning: a cleaning step the
%% rule admits, else a checkpoint; stuck when neither can be taken.
cleaned(#{state := State} = World) ->
    case cleaning(World) of
        {moved, Next} -> Next;
        _ ->
            ?assert(erx_f2fs_core:changed(State)),
            checkpointed(World)
    end.

%% One cleaning step: {moved, World1} when it moved blocks and the rule
%% admits the state it leaves, else what it answered.
cleaning(#{state := State, medium := Medium, victims := Victims, largest := Largest} = World) ->
    case erx_f2fs_cached:answered(State, fun(B) -> erx_f2fs_clean:step(State, B) end, Medium, ?ROUNDS) of
        {ok, {moved, Writes, Next}} ->
            #{nodes := Before} = erx_f2fs_core:charge(State),
            #{nodes := After} = erx_f2fs_core:charge(Next),
            Moved = max(length(Writes), After - Before),
            ?assert(Moved > 0),
            #{counts := Counts} = erx_f2fs_core:view(State),
            ?assertMatch(#{counts := Counts}, erx_f2fs_core:view(Next)),
            case erx_f2fs_core:room(Next, cleaning) of
                true ->
                    Taken = case erx_f2fs_core:victim(Next) =:= erx_f2fs_core:victim(State) of
                                true -> 0;
                                false -> 1
                            end,
                    {moved, (adopted(World, Next, Writes))#{victims := Victims + Taken,
                                                             largest := max(Largest, Moved)}};
                false ->
                    refused
            end;
        {ok, Answer} ->
            Answer
    end.

%% The world with State adopted once Writes are on the medium; every state
%% adopted leaves need free sections.
adopted(#{medium := Medium} = World, State, Writes) ->
    ?assert(erx_f2fs_core:free_count(State) >= erx_f2fs_plan:need(State)),
    World#{medium := put_all(Writes, Medium), state := State}.

%% The world once State's checkpoint is on the medium. Its drain asks for
%% the summary block of each segment a drained block's old address lies
%% in, so its needs are bounded by the main area's segments beside a
%% step's.
checkpointed(#{state := State, medium := Medium} = World) ->
    #{superblock := #{segment_count_main := Segments}} = erx_f2fs_core:view(State),
    {ok, Plan, _Kinds, Committed} = erx_f2fs_cached:answered(State, fun(B) -> erx_f2fs_plan:checkpoint(State, ordinary, B) end,
                                                              Medium, ?ROUNDS + Segments),
    adopted(World, Committed, erx_f2fs_plan:blocks(lists:append(Plan))).

%%% Volumes

format(MiB) ->
    Sectors = MiB * ?MIB_SECTORS,
    {ok, Plan} = erx_f2fs_format:plan(#{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
                                      #{version => 16#2468ace1, uuid => binary:copy(<<16#5a>>, 16),
                                        time => 1700000000}),
    {Sectors div 8, maps:from_list(lists:append(Plan))}.

%% A volume re-described with sections of S segments, as another writer
%% may leave one: only its superblock and copy change, the main area
%% trimmed to whole sections.
wide(Image, 1) ->
    Image;
wide({Partition, Medium}, S) ->
    {ok, #{segment_count_main := Segments} = Super} = erx_f2fs_codec:superblock(maps:get(0, Medium)),
    Block = erx_f2fs_codec:encode_superblock(Super#{segs_per_sec := S, section_count := Segments div S,
                                                    segment_count_main := Segments div S * S}),
    {Partition, Medium#{0 => Block, 1 => Block}}.

%% Image mounted read-write and its mount checkpoint taken.
mounted(Image) -> mounted(Image, ?ERX_F2FS_DIRTY_BYTES).

%% Image mounted read-write with a dirty state's share of Share bytes.
mounted({Partition, Medium}, Share) ->
    {ok, Mounted} = erx_f2fs_cached:mounted(fun(B) -> erx_f2fs_mount:mount(Partition, ?ALLOWANCE, B) end, Medium, ?ROUNDS),
    {ok, State} = erx_f2fs_cached:answered(Mounted, fun(B) -> erx_f2fs_core:state(Mounted, Share, B) end, Medium, ?ROUNDS),
    checkpointed(#{medium => Medium, state => State, model => #{}, rand => none, victims => 0, largest => 0}).

%% Each of file Ino's blocks, read through a fresh mount, as last written.
read_back(Mounted, Medium, Ino, FileBlocks, Model) ->
    {ok, Inode} = erx_f2fs_cached:answered(Mounted, fun(B) -> erx_f2fs_core:inode(Mounted, Ino, B) end, Medium, ?ROUNDS),
    {ok, Bytes} = erx_f2fs_cached:answered(Mounted, fun(B) -> erx_f2fs_core:read(Mounted, Inode, 0, FileBlocks * ?BLOCK, B) end, Medium, ?ROUNDS),
    Read = [Block || <<Block:?BLOCK/binary>> <= Bytes],
    Expected = [pattern(maps:get({Ino, Block}, Model)) || Block <- lists:seq(0, FileBlocks - 1)],
    ?assertEqual(FileBlocks, length(Read)),
    ?assert(Read =:= Expected).

%% The block of a tag: a byte repeated, one binary per tag, so the medium
%% shares them.
pattern(Tag) ->
    Key = {?MODULE, pattern, Tag},
    case persistent_term:get(Key, none) of
        none ->
            Block = binary:copy(<<Tag>>, ?BLOCK),
            persistent_term:put(Key, Block),
            Block;
        Block ->
            Block
    end.

%% The reductions Check of State takes: the least of five calls after a
%% collection, so a garbage collection that falls in one call is not
%% counted as Check's work.
reductions(Check, State) ->
    true = erlang:garbage_collect(),
    lists:min([begin
                   {reductions, Before} = process_info(self(), reductions),
                   _ = Check(State),
                   {reductions, After} = process_info(self(), reductions),
                   After - Before
               end || _ <- lists:seq(1, 5)]).

%% Map with each {Key, Value} of Pairs put in it: one put each, where a
%% merge would copy the medium on every write.
put_all(Pairs, Map) -> lists:foldl(fun({Key, Value}, M) -> M#{Key => Value} end, Map, Pairs).
