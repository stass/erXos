%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_clean_volume_tests).
-moduledoc """
EUnit cases for the cleaner as erx_f2fs_volume runs it (docs/design-f2fs.md,
"The cleaner"): through the volume's requests, over a recording device
(erx_f2fs_volume_tests), a volume filled until a write answers enospc and
then churned with overwrites answers every overwrite, regains room for new
writes once files are deleted, and reads every file back as last written
after a fresh mount, at the smallest volume erXos formats and the data
partition's least, and with sections of 2, 4 and 8 segments. After every
request the six logs lie in six sections and only the warm data and warm
node logs have moved. A cleaning step that fails passes its section over
rather than being taken again at the next request.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(BLOCK, 4096).
-define(SEG, 512).
-define(MIB_SECTORS, 2048).
-define(WARM_DATA, 1).
-define(COLD_DATA, 2).
-define(WARM_NODE, (?ERX_F2FS_LOG_HOT_NODE + 1)).
%% The blocks a filling write and a churning overwrite write at most.
-define(FILL_RUN, 64).
-define(RUN, 16).
-define(FILES, 4).

%%% The cases

filling_churning_and_deleting_makes_room_again_test_() ->
    [{lists:flatten(io_lib:format("~b MiB", [MiB])),
      {timeout, 900, fun() -> churned(erx_f2fs_volume_tests:fresh(MiB * ?MIB_SECTORS)) end}}
     || MiB <- [56, 128]].

filling_churning_and_deleting_with_wide_sections_test_() ->
    [{lists:flatten(io_lib:format("~b-segment sections", [S])),
      {timeout, 900, fun() ->
                             churned(erx_f2fs_clean_tests:wide(erx_f2fs_volume_tests:fresh((48 * S + 16) * ?MIB_SECTORS),
                                                               S))
                     end}}
     || S <- [2, 4, 8]].

%% A walk, an open, a read and a getattr change only holds, which the
%% volume keeps beside its core state, so they leave that state as it was,
%% the volume answers them from the verdict it kept over it and reads no
%% free-section count; and once the cleaner is
%% due, such a request, here a getattr, still asks for a cleaning step.
%% The file's make holds are released first, so the walk and the open
%% place new ones.
a_request_that_changes_only_holds_reads_no_free_count_test() ->
    {Volume, _Device} = erx_f2fs_volume_tests:start_on(erx_f2fs_volume_tests:fresh(), read_write),
    Root = erx_f2fs_volume_tests:root_of(Volume),
    {Name, Made} = made(Volume, Root, <<"a">>),
    {ok, _, _} = erx_f2fs_calls:write(Made, 0, block(Name, 0, 1), Volume),
    {ok, Held, _} = erx_f2fs_calls:walk(Root, Name, Volume),
    ok = erx_f2fs_calls:clunk(Made, Volume),
    ok = erx_f2fs_calls:forget(Held, Volume),
    Before = core(Volume),
    {Node, Counted} = counted({erx_f2fs_core, free_count, 1},
                              fun() ->
                                      {ok, Walked, _} = erx_f2fs_calls:walk(Root, Name, Volume),
                                      {ok, Handle} = erx_f2fs_calls:open(Walked, 0, Volume),
                                      {ok, _} = erx_f2fs_calls:read(Handle, 0, ?BLOCK, Volume),
                                      {ok, _} = erx_f2fs_calls:getattr(Walked, Volume),
                                      Walked
                              end),
    ?assertEqual(0, Counted),
    ?assert(core(Volume) =:= Before),
    erx_f2fs_calls:replace_state(Volume, fun(#{core := Core} = S) -> S#{core := until_due(Core)} end),
    {_, Steps} = counted({erx_f2fs_clean, step, 2},
                         fun() ->
                                 {ok, _} = erx_f2fs_calls:getattr(Node, Volume),
                                 erx_f2fs_calls:state(Volume)
                         end),
    ?assert(Steps > 0),
    erx_f2fs_volume_tests:stop(Volume).

%% A step past the charge whose room rule's drain the rule refuses gives
%% way to a round of cleaning or a checkpoint, as any refused step does,
%% and is answered (docs/design-f2fs.md, "The room rule"). The drain is
%% refused where it takes a section and need stays: the warm data log's
%% section ends within the dirty data, so the drain takes a section, while
%% the warm node log's holds the dirty nodes but not the block a mount's
%% walk reads after them, so the mount's need, which the drain leaves as
%% it was, is need; and the free sections are need + 2.
a_refused_drain_gives_way_to_cleaning_or_a_checkpoint_test_() ->
    {timeout, 120,
     fun() ->
             {Volume, Device} = erx_f2fs_volume_tests:start_on(erx_f2fs_volume_tests:fresh(), read_write),
             Root = erx_f2fs_volume_tests:root_of(Volume),
             {_Name, Made} = made(Volume, Root, <<"a">>),
             [{ok, _, _} = erx_f2fs_calls:write(Made, At * ?BLOCK, binary:copy(<<$a>>, 64 * ?BLOCK), Volume)
              || At <- lists:seq(0, 447, 64)],
             erx_f2fs_calls:replace_state(Volume, fun(#{core := Core} = S) -> S#{core := refusing(Core)} end),
             {_, Before} = gen_server:call(Device, journal),
             {Answer, Steps} = counted({erx_f2fs_clean, step, 2},
                                       fun() -> erx_f2fs_calls:write(Made, 448 * ?BLOCK, binary:copy(<<$b>>, 64 * ?BLOCK), Volume) end),
             {_, After} = gen_server:call(Device, journal),
             erx_f2fs_volume_tests:stop(Volume),
             ?assertMatch({ok, _, _}, Answer),
             Flushes = length([flush || flush <- lists:nthtail(length(Before), After)]),
             ?debugFmt("refused drain: ~w cleaning steps, ~w flushes", [Steps, Flushes]),
             ?assert(Steps + Flushes > 0)
     end}.

%% Core with the warm data log 16 blocks short of its section's end, the
%% warm node log one block more than its dirty nodes short of its own, and
%% the cold data log taking whole sections until the free ones are need +
%% 2 (a_refused_drain_gives_way_to_cleaning_or_a_checkpoint_test_).
refusing(Core) ->
    #{nodes := Nodes} = erx_f2fs_core:charge(Core),
    Placed = to_tail(to_tail(Core, ?WARM_DATA, 16), ?WARM_NODE, Nodes + 1),
    taken_to(Placed, erx_f2fs_plan:need(Placed) + 2).

%% Core with log Type moved on until Left blocks remain in its section.
to_tail(Core, Type, Left) ->
    #{superblock := #{main_blkaddr := Main, segs_per_sec := Segs}} = erx_f2fs_core:view(Core),
    Next = lists:nth(Type + 1, erx_f2fs_core:logs(Core)),
    Section = Segs * ?SEG,
    {ok, _, Moved} = erx_f2fs_core:allocate(Core, Type, Section - (Next - Main) rem Section - Left),
    Moved.

%% Core with whole sections taken by the cold data log until Free remain.
taken_to(Core, Free) ->
    case erx_f2fs_core:free_count(Core) > Free of
        true ->
            {ok, _, Taken} = erx_f2fs_core:allocate(Core, ?COLD_DATA, ?SEG),
            taken_to(Taken, Free);
        false ->
            Core
    end.

%% A cleaning step that fails a check, here over a section whose SSA block
%% names for each of a's blocks the slot after its own, passes the section
%% over: the volume adopts the state the step answers, so the next steps
%% choose other victims, and the section stays passed over until it is
%% free.
a_failed_cleaning_step_passes_its_section_over_test_() ->
    {timeout, 300,
     fun() ->
             {Medium, Section, Ssa} = one_partial_section(erx_f2fs_volume_tests:fresh(56 * ?MIB_SECTORS)),
             {Partition, Blocks} = Medium,
             {ok, #{entries := Entries, entry_type := Type}} =
                 erx_f2fs_codec:summary_block(maps:get(Ssa + Section, Blocks)),
             Shifted = erx_f2fs_codec:encode_summary_block(
                         [shifted(E) || E <- Entries], Type),
             {Volume, _Device} = erx_f2fs_volume_tests:start_on({Partition, Blocks#{Ssa + Section => Shifted}},
                                                                read_write),
             erx_f2fs_calls:replace_state(Volume, fun(#{core := Core} = S) ->
                                               S#{core := erx_f2fs_core:put_victim(until_due(Core), Section)}
                                       end),
             {ok, Node, _} = erx_f2fs_calls:walk(erx_f2fs_volume_tests:root_of(Volume), <<"a">>, Volume),
             {ok, _} = erx_f2fs_calls:getattr(Node, Volume),
             Passed = core(Volume),
             ?assertEqual({[Section], none}, {gb_sets:to_list(erx_f2fs_core:passed(Passed)),
                                              erx_f2fs_core:victim(Passed)}),
             {ok, _} = erx_f2fs_calls:getattr(Node, Volume),
             ?assertEqual([Section], gb_sets:to_list(erx_f2fs_core:passed(core(Volume)))),
             erx_f2fs_volume_tests:stop(Volume)
     end}.

%%% Filling, churning and deleting

%% Image's volume filled with ?FILES files until a write answers enospc,
%% overwritten in runs for twice the space it offers, every overwrite
%% answered; two files deleted and a new one written with half the room
%% they freed; and every file left read back through a fresh mount.
churned(Image) ->
    {Volume, Device} = erx_f2fs_volume_tests:start_on(Image, read_write),
    Root = erx_f2fs_volume_tests:root_of(Volume),
    Fixed = fixed_logs(core(Volume)),
    Files = [made(Volume, Root, <<"f", (integer_to_binary(N))/binary>>) || N <- lists:seq(1, ?FILES)],
    Model0 = filled(Volume, Files, Fixed, #{}, 0),
    Space = erx_f2fs_mount:offered(erx_f2fs_core:view(core(Volume))),
    Rand = rand:seed_s(exsss, {Space, 7, 11}),
    Model1 = overwritten(Volume, Files, Fixed, Model0, sizes(Files, Model0), Rand, 2 * Space),
    {Deleted, Kept} = lists:split(2, Files),
    lists:foreach(fun(File) -> deleted(Volume, Root, File) end, Deleted),
    Freed = lists:sum([maps:get(Name, sizes(Files, Model1)) || {Name, _Handle} <- Deleted]),
    G = made(Volume, Root, <<"g">>),
    Model2 = maps:filter(fun({Name, _}, _) -> not lists:keymember(Name, 1, Deleted) end, Model1),
    Model = lists:foldl(fun(First, M) -> written(Volume, G, First, min(?FILL_RUN, Freed div 2 - First), Fixed, M) end,
                        Model2, lists:seq(0, Freed div 2 - 1, ?FILL_RUN)),
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {Medium, _} = gen_server:call(Device, journal),
    read_back(Medium, [Name || {Name, _} <- Kept ++ [G]], Model).

%% The model after writing every file in turn, ?FILL_RUN blocks at its end,
%% until a write answers enospc.
filled(Volume, Files, Fixed, Model, Round) ->
    case lists:foldl(fun(_File, {full, M}) ->
                             {full, M};
                        (File, {more, M}) ->
                             case written(Volume, File, Round * ?FILL_RUN, ?FILL_RUN, Fixed, M, enospc) of
                                 full -> {full, M};
                                 Written -> {more, Written}
                             end
                     end, {more, Model}, Files) of
        {full, Filled} -> Filled;
        {more, Filled} -> filled(Volume, Files, Fixed, Filled, Round + 1)
    end.

%% The model after Count overwritten blocks, in runs of up to ?RUN of a
%% random file at a random block within what it holds.
overwritten(_Volume, _Files, _Fixed, Model, _Sizes, _Rand, Count) when Count =< 0 ->
    Model;
overwritten(Volume, Files, Fixed, Model, Sizes, Rand0, Count) ->
    {I, Rand1} = rand:uniform_s(length(Files), Rand0),
    {Name, _} = File = lists:nth(I, Files),
    Size = maps:get(Name, Sizes),
    {At, Rand2} = rand:uniform_s(Size, Rand1),
    Run = min(?RUN, Size - At + 1),
    overwritten(Volume, Files, Fixed, written(Volume, File, At - 1, Run, Fixed, Model), Sizes, Rand2, Count - Run).

%% Each file's blocks in Model.
sizes(Files, Model) ->
    maps:from_list([{Name, length([B || {N, B} <- maps:keys(Model), N =:= Name])} || {Name, _} <- Files]).

%% The model with Count blocks of File written from block First, a write
%% that must be answered.
written(Volume, File, First, Count, Fixed, Model) -> written(Volume, File, First, Count, Fixed, Model, none).

%% The model with Count blocks of File written from block First, each
%% tagged one past its last tag, and the logs checked; full when the write
%% answers Ending.
written(Volume, {Name, Handle}, First, Count, Fixed, Model, Ending) ->
    Tags = [{B, maps:get({Name, B}, Model, 0) + 1} || B <- lists:seq(First, First + Count - 1)],
    Bytes = << <<(block(Name, B, T))/binary>> || {B, T} <- Tags >>,
    case erx_f2fs_calls:write(Handle, First * ?BLOCK, Bytes, Volume) of
        {ok, Written, _} when Written =:= Count * ?BLOCK ->
            logs_apart(core(Volume), Fixed),
            lists:foldl(fun({B, T}, M) -> M#{{Name, B} => T} end, Model, Tags);
        {error, Ending} ->
            logs_apart(core(Volume), Fixed),
            full;
        Answered ->
            error({write, Name, First, Count, Answered})
    end.

%% File unlinked from Root and its holds released, its handle's and the
%% walk's, so the volume frees it.
deleted(Volume, Root, {Name, Handle}) ->
    {ok, Node, _Qid} = erx_f2fs_calls:walk(Root, Name, Volume),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, Name, file, Volume)),
    ok = erx_f2fs_calls:clunk(Handle, Volume),
    ok = erx_f2fs_calls:forget(Node, Volume).

made(Volume, Root, Name) ->
    {ok, _Nid, _Qid, Handle} = erx_f2fs_calls:make(Root, Name, {file, 8#644, ?ERX_P9_O_RDWR}, Volume),
    {Name, Handle}.

%% Block B of file Name at tag T.
block(Name, B, T) ->
    Head = <<(erlang:phash2(Name)):32, B:32, T:32>>,
    <<Head/binary, 0:((?BLOCK - byte_size(Head)) * 8)>>.

%% Each of Names read through a fresh read-only volume over Medium, block
%% by block as Model last wrote it.
read_back(Medium, Names, Model) ->
    {Volume, _Device} = erx_f2fs_volume_tests:start_on(Medium, read_only),
    Root = erx_f2fs_volume_tests:root_of(Volume),
    lists:foreach(fun(Name) ->
                          {ok, Node, _} = erx_f2fs_calls:walk(Root, Name, Volume),
                          {ok, Handle} = erx_f2fs_calls:open(Node, 0, Volume),
                          Expected = lists:sort([{B, T} || {{N, B}, T} <- maps:to_list(Model), N =:= Name]),
                          lists:foreach(fun({B, T}) ->
                                                ?assertEqual({ok, block(Name, B, T)},
                                                             erx_f2fs_calls:read(Handle, B * ?BLOCK, ?BLOCK, Volume))
                                        end, Expected)
                  end, Names),
    erx_f2fs_volume_tests:stop(Volume).

%%% The logs

%% The next blocks of the four logs nothing but a mount writes into.
fixed_logs(Core) ->
    [Next || {Type, Next} <- lists:enumerate(0, erx_f2fs_core:logs(Core)), not lists:member(Type, [?WARM_DATA, ?WARM_NODE])].

%% Core's six logs in six sections, the four of fixed_logs/1 where Fixed
%% has them.
logs_apart(Core, Fixed) ->
    #{superblock := #{main_blkaddr := Main, segs_per_sec := S}} = erx_f2fs_core:view(Core),
    Sections = [(Next - Main) div ?SEG div S || Next <- erx_f2fs_core:logs(Core)],
    ?assertEqual(6, length(lists:usort(Sections))),
    ?assertEqual(Fixed, fixed_logs(Core)).

%%% The failed step's volume

%% Image with one file, a, of a section and 64 blocks, its first block
%% overwritten, through a volume and its unmount: the medium, the one closed
%% data section with an invalid block, and the SSA's address.
one_partial_section(Image) ->
    {Volume, Device} = erx_f2fs_volume_tests:start_on(Image, read_write),
    Root = erx_f2fs_volume_tests:root_of(Volume),
    A = made(Volume, Root, <<"a">>),
    Model = lists:foldl(fun(First, M) -> written(Volume, A, First, ?FILL_RUN, fixed_logs(core(Volume)), M) end,
                        #{}, lists:seq(0, ?SEG, ?FILL_RUN)),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    _ = written(Volume, A, 0, 1, fixed_logs(core(Volume)), Model),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    Core = core(Volume),
    #{sit := Sit} = erx_f2fs_core:view(Core),
    [Section] = [Sec || {Sec, Valid} <- erx_f2fs_core:closed(Core), Valid > 0, Valid < ?SEG,
                        map_get(type, erx_f2fs_sit:get(Sec, Sit)) < ?ERX_F2FS_LOG_HOT_NODE],
    #{superblock := #{ssa_blkaddr := Ssa, segs_per_sec := 1}} = erx_f2fs_core:view(Core),
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {Medium, _} = gen_server:call(Device, journal),
    {Medium, Section, Ssa}.

%% A summary entry naming the slot after its own, unless it is the root's:
%% the drain that writes a's first blocks writes the root's dentry block
%% before them in the same section, and the walk to a must still find
%% that block's owner.
shifted(#{nid := ?ERX_F2FS_ROOT_INO} = Entry) -> Entry;
shifted(#{ofs_in_node := I} = Entry) -> Entry#{ofs_in_node := I + 1}.

%% Core with whole sections taken by the cold data log until the cleaner is
%% due, none of their blocks valid.
until_due(Core) ->
    case erx_f2fs_clean:due(Core) of
        true ->
            Core;
        false ->
            {ok, _, Taken} = erx_f2fs_core:allocate(Core, ?COLD_DATA, ?SEG),
            until_due(Taken)
    end.

%% The core state of a running volume.
core(Volume) -> maps:get(core, erx_f2fs_calls:state(Volume)).

%% What Run answers and the calls of exported function MFA it made, in any
%% process.
counted(MFA, Run) ->
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    try
        Answer = Run(),
        {call_count, Count} = erlang:trace_info(MFA, call_count),
        {Answer, Count}
    after
        erlang:trace_pattern(MFA, false, [call_count])
    end.
