%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of a volume's writes (docs/design-storage.md, "Removable media: FAT",
%% "Durability"; docs/design-drives.md, "The writable rule"): a volume process over a
%% window proxy that holds fsimg's FAT16 or FAT32 volume as one binary in RAM, answers
%% writes and flushes and logs them, and may be cut after any write, as a stick pulled
%% out mid-batch. The image the volume leaves is checked by fsimg's verify and extract.
%% ERX_FAT_IMAGES as erx_media_volume_tests; ERX_FSIMG fsimg's binary.

-module(erx_media_volume_write_tests).
-include_lib("eunit/include/eunit.hrl").

%% fsimg's reading of an image, which erx_media_tree_tests shares.
-export([extracted/1, unreadable/1]).

-import(erx_ram_window, [ram/2, ram_final/1, counts/1]).

-define(SECTOR, 512).
%% The small files of the board's workload (stickio:small): their count and size, one
%% 4 KiB cluster each, and how many the last batch removed: the board removed 200 in
%% 7.04 s, so its first removal timer, 5 s on, committed about 142 of them.
-define(SMALL_FILES, 200).
-define(SMALL_BYTES, 3000).
-define(LAST_REMOVALS, 58).

sectors({synthesized, Sectors, _Sector}) -> Sectors;
sectors(Medium) -> byte_size(Medium) div ?SECTOR.

image(Name) ->
    {ok, Bytes} = file:read_file(filename:join(os:getenv("ERX_FAT_IMAGES"), Name)),
    Bytes.

%% The volume of the whole medium behind Proxy, mounted.
volume(Proxy, Medium) ->
    ok = erx_media_volume:new_mounts(),
    process_flag(trap_exit, true),
    {ok, Pid} = erx_media_volume:start_link(Proxy, #{number => 1, first => 0, length => sectors(Medium)}),
    Pid.

%% The volume finished as its supervisor ends it.
finish(Pid) ->
    exit(Pid, shutdown),
    receive {'EXIT', Pid, _} -> ok end.

%% ---------------------------------------------------------------------------
%% The round trip
%% ---------------------------------------------------------------------------

round_trip_test_() ->
    [{Name, {timeout, 300, fun() -> round_trip(Name) end}} || Name <- ["fat16.img", "fat32.img"]].

round_trip(Name) ->
    Base = image(Name),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    ?assertMatch(#{mount := rw}, erx_media_volume:outcome(Pid)),
    Expected = changes(Pid),
    finish(Pid),
    {Medium, _, Log} = ram_final(Proxy),
    flushed_between_steps(Base, Log),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
    ?assertEqual(Expected(extracted(Base)), extracted(Medium)),
    %% The volume mounts writable again: clean, and its tree passes the check.
    Again = volume(ram(Medium, infinity), Medium),
    ?assertMatch(#{mount := rw}, erx_media_volume:outcome(Again)),
    finish(Again).

%% The changes every volume takes, through the volume's calls; the function that
%% turns the volume's tree before them into the tree after.
changes(Pid) ->
    {ok, dir, Root} = erx_media_volume:root(Pid),
    Big = << <<(I rem 251)>> || I <- lists:seq(1, 60000) >>,
    {ok, dir, Docs} = erx_media_volume:mkdir(Pid, Root, <<"Documents">>),
    {ok, file, Notes} = erx_media_volume:create(Pid, Docs, <<"notes for the stick.txt">>),
    {ok, 6} = erx_media_volume:write(Pid, Notes, 0, <<"hello\n">>),
    {ok, 6} = erx_media_volume:write(Pid, Notes, 6, <<"again\n">>),
    {ok, file, BigPath} = erx_media_volume:create(Pid, Root, <<"big.bin">>),
    [{ok, 20000} = erx_media_volume:write(Pid, BigPath, N * 20000, binary:part(Big, N * 20000, 20000)) || N <- [0, 1, 2]],
    ok = erx_media_volume:fsync(Pid),
    ok = erx_media_volume:truncate(Pid, BigPath, 25000),
    ?assertMatch({ok, #{size := 25000}, BigPath}, erx_media_volume:attr(Pid, BigPath)),
    ok = erx_media_volume:rename(Pid, Docs, <<"notes for the stick.txt">>, Root, <<"Notes moved.txt">>),
    %% The renamed file keeps its path.
    ?assertMatch({ok, file, Notes}, erx_media_volume:walk(Pid, Root, <<"notes moved.txt">>)),
    ok = erx_media_volume:rename(Pid, Root, <<"hello.txt">>, Docs, <<"hello.txt">>),
    {ok, dir, _} = erx_media_volume:mkdir(Pid, Root, <<"Gone">>),
    ok = erx_media_volume:rmdir(Pid, Root, <<"gone">>),
    ?assertEqual({error, enotempty}, erx_media_volume:rmdir(Pid, Root, <<"Documents">>)),
    ?assertEqual({error, eexist}, erx_media_volume:create(Pid, Root, <<"BIG.BIN">>)),
    %% A removed file reads and writes through its path while its create's fid names
    %% it, and is gone once that fid is clunked.
    {ok, file, Doomed} = erx_media_volume:create(Pid, Root, <<"doomed">>),
    {ok, 4} = erx_media_volume:write(Pid, Doomed, 0, <<"bye\n">>),
    ok = erx_media_volume:remove(Pid, Root, <<"doomed">>),
    ?assertEqual({error, enoent}, erx_media_volume:walk(Pid, Root, <<"doomed">>)),
    ?assertMatch({ok, #{size := 4}, Doomed}, erx_media_volume:attr(Pid, Doomed)),
    ?assertEqual({ok, 1}, erx_media_volume:write(Pid, Doomed, 4, <<"x">>)),
    ?assertEqual({ok, <<"bye\nx">>}, read(Pid, Doomed, 0, 10)),
    ok = erx_media_volume:forget(Pid, Doomed),
    ?assertEqual({error, enoent}, erx_media_volume:attr(Pid, Doomed)),
    fun(Tree) ->
            Hello = proplists:get_value(<<"hello.txt">>, Tree),
            lists:sort([{<<"Documents/hello.txt">>, Hello}, {<<"Notes moved.txt">>, <<"hello\nagain\n">>},
                        {<<"big.bin">>, binary:part(Big, 0, 25000)}
                        | proplists:delete(<<"hello.txt">>, Tree)])
    end.

%% No sector before Medium's data region, a FAT sector or one of FAT16's fixed root
%% directory, is written twice between two flushes: only a commit's steps write those,
%% so a sector two steps write, as a FAT sector a chain is marked in at preparation and
%% linked in at linking, is flushed between, as every step is. A data sector may be
%% written twice: two changes that put bytes in one sector each send it before the
%% commit (docs/design-storage.md, "Durability").
flushed_between_steps(Medium, Log) ->
    Data = first_data(Medium),
    lists:foldl(fun(flush, _Seen) -> #{};
                   ({write, Lba, Count}, Seen) ->
                        Sectors = [S || S <- lists:seq(Lba, Lba + Count - 1), S < Data],
                        ?assertEqual([], [S || S <- Sectors, is_map_key(S, Seen)]),
                        maps:merge(Seen, maps:from_keys(Sectors, true))
                end, #{}, Log).

%% The first sector of a FAT16 or FAT32 volume's data region, from its boot sector:
%% after its reserved sectors, its FATs and FAT16's fixed root directory.
first_data(<<_:14/binary, Reserved:16/little, Fats, RootEntries:16/little, _:3/binary,
             Size16:16/little, _:12/binary, Size32:32/little, _/binary>>) ->
    FatSectors = case Size16 of 0 -> Size32; _ -> Size16 end,
    Reserved + Fats * FatSectors + (RootEntries * 32 + ?SECTOR - 1) div ?SECTOR.

%% A 1 MiB file written in order reaches the window in runs: each batch's data,
%% FAT sectors and directory sector as runs of contiguous sectors of at most the
%% window's max_sectors, so its 2,048 sectors of data take about 2,048 / 64 window
%% writes, with each batch's FAT runs, one to each FAT, and its directory sector
%% beside them; never one write a sector.
a_sequential_mib_reaches_the_window_in_runs_test_() ->
    [{Name, {timeout, 300, fun() -> sequential_mib(Name) end}} || Name <- ["fat16.img", "fat32.img"]].

sequential_mib(Name) ->
    Base = image(Name),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, Path} = erx_media_volume:create(Pid, Root, <<"mib.bin">>),
    ok = erx_media_volume:fsync(Pid),
    {_, Before} = counts(Proxy),
    %% Each write a binary of its own, as a 9P server hands the volume, not a part of
    %% the 1 MiB one, which the volume's memory bound would count whole.
    Mib = << <<(I rem 253)>> || I <- lists:seq(1, 1 bsl 20) >>,
    [{ok, 65536} = erx_media_volume:write(Pid, Path, N * 65536, binary:copy(binary:part(Mib, N * 65536, 65536))) || N <- lists:seq(0, 15)],
    ok = erx_media_volume:fsync(Pid),
    {_, After} = counts(Proxy),
    Sectors = (1 bsl 20) div ?SECTOR,
    %% A run of data for each max_sectors of it, and for each batch, at most one for
    %% each of the 16 writes, a data run cut where the batch's clusters break, a FAT run
    %% to each FAT in its preparation and linking steps, and its directory sector. On
    %% fat32.img's 512-byte clusters a write's 128 FAT entries, with the FAT sectors
    %% they span, take more than half the batch's room, so the next write commits it:
    %% 16 batches of 5 writes and 32 data runs, 112. fat16.img's 1 KiB clusters take 60.
    Bound = Sectors div erx_ram_window:max_sectors() + 16 * 6,
    ?assert(After - Before =< Bound, {Name, After - Before, Bound}),
    finish(Pid),
    {Medium, _, Log} = ram_final(Proxy),
    flushed_between_steps(Base, Log),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
    ?assertEqual({<<"mib.bin">>, Mib}, lists:keyfind(<<"mib.bin">>, 1, extracted(Medium))).

%% A 1 MiB read and a 1 MiB write of a 64 MiB file of 4 KiB clusters, as a 9P
%% server hands them to the volume in 64 KiB pieces, reach the window in runs at the
%% file's start and at its 63rd MiB alike: its data as runs of up to max_sectors
%% contiguous sectors, a sector a write covers whole not read first, and the chain's
%% FAT in runs too, so what a request costs barely grows with its offset. The bytes
%% read back are the ones written.
reads_and_writes_reach_the_window_in_runs_at_any_offset_test_() ->
    [{integer_to_list(Mib), {timeout, 300, fun() -> runs_at(Mib) end}} || Mib <- [0, 63]].

runs_at(Mib) ->
    Medium = long_file(8, 16_384),
    Proxy = ram(Medium, infinity),
    Pid = volume(Proxy, Medium),
    ?assertMatch(#{mount := rw}, erx_media_volume:outcome(Pid)),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, F} = erx_media_volume:walk(Pid, Root, <<"LONG.DAT">>),
    Offset = Mib bsl 20,
    Pieces = lists:seq(0, 15),
    Data = << <<((I * 7 + Mib) rem 251)>> || I <- lists:seq(1, 1 bsl 20) >>,
    Piece = fun(N) -> binary:copy(binary:part(Data, N * 65536, 65536)) end,
    ReadBack = fun() -> << <<(element(2, {ok, _} = read(Pid, F, Offset + N * 65536, 65536)))/binary>> || N <- Pieces >> end,
    {Reads0, Writes0} = counts(Proxy),
    ?assertEqual(<<0:((1 bsl 20) * 8)>>, ReadBack()),
    {Reads1, Writes1} = counts(Proxy),
    [{ok, 65536} = erx_media_volume:write(Pid, F, Offset + N * 65536, Piece(N)) || N <- Pieces],
    {Reads2, _} = counts(Proxy),
    ?assertEqual(Data, ReadBack()),
    {Reads3, _} = counts(Proxy),
    ok = erx_media_volume:fsync(Pid),
    Runs = (1 bsl 20) div ?SECTOR div erx_ram_window:max_sectors(),
    %% Each 64 KiB request a run or two of the chain's FAT, three at most.
    Chain = 16 * 3,
    ?assert(Reads1 - Reads0 =< Runs + Chain andalso Writes1 =:= Writes0, {read, Mib, Reads1 - Reads0, Runs + Chain}),
    ?assert(Reads3 - Reads2 =< Runs + Chain, {read_back, Mib, Reads3 - Reads2, Runs + Chain}),
    %% A write reads no data, its chain's FAT as a read does, and its file's entry and
    %% directory, five sectors at most.
    ?assert(Reads2 - Reads1 =< Chain + 16 * 5, {write, Mib, Reads2 - Reads1, Chain + 16 * 5}),
    finish(Pid).

%% The last MiB of a 64 MiB file of 4 KiB clusters, read in order in 64 KiB pieces
%% from a fresh walk, follows the chain from its first cluster once: each piece after
%% the first resumes from the cluster the one before it reached and reads only the
%% FAT sectors of its own sixteen links, one or two, and no piece follows the chain
%% to its end again once one has. So the FAT sectors the MiB reads are one pass over
%% the chain's 128 and two a piece, not 128 a piece; the data's sectors are exactly
%% the MiB's 2,048, in runs of max_sectors.
a_sequential_read_resumes_where_the_last_one_reached_test() ->
    Medium = long_file(8, 16_384),
    Proxy = ram(Medium, infinity),
    Pid = volume(Proxy, Medium),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, F} = erx_media_volume:walk(Pid, Root, <<"LONG.DAT">>),
    Data = (1 bsl 20) div ?SECTOR,
    ChainFat = 16_384 * 4 div ?SECTOR,
    {Requests0, _} = counts(Proxy),
    Tally0 = erx_ram_window:reads(Proxy),
    [?assertEqual({ok, <<0:(65536 * 8)>>}, read(Pid, F, (63 bsl 20) + N * 65536, 65536)) || N <- lists:seq(0, 15)],
    {Requests1, _} = counts(Proxy),
    Sectors = lists:sum([Count * (N - maps:get(Count, Tally0, 0)) || Count := N <- erx_ram_window:reads(Proxy)]),
    Fat = Sectors - Data,
    ?assert(Fat =< ChainFat + 16 * 2 + 2, {fat_sectors, Fat, ChainFat + 16 * 2 + 2}),
    Runs = Data div erx_ram_window:max_sectors(),
    ?assert(Requests1 - Requests0 =< Runs + 2 + 16 * 2, {requests, Requests1 - Requests0, Runs + 2 + 16 * 2}),
    finish(Pid).

%% A read answers every write answered before it, whose bytes the change sent to the
%% medium before it answered: after each 64 KiB write, a read from 16 KiB before it,
%% whose first run of 32 KiB holds sectors of it and of the write before it, answers
%% both writes' bytes, wherever the batch's commits fall.
a_read_answers_the_writes_before_it_test() ->
    Medium = long_file(8, 512),
    Proxy = ram(Medium, infinity),
    Pid = volume(Proxy, Medium),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, F} = erx_media_volume:walk(Pid, Root, <<"LONG.DAT">>),
    Data = << <<((I * 13) rem 251)>> || I <- lists:seq(1, 8 * 65536) >>,
    {ok, 65536} = erx_media_volume:write(Pid, F, 0, binary:copy(binary:part(Data, 0, 65536))),
    [begin
         {ok, 65536} = erx_media_volume:write(Pid, F, N * 65536, binary:copy(binary:part(Data, N * 65536, 65536))),
         ?assertEqual({N, {ok, binary:part(Data, N * 65536 - 16384, 65536)}},
                      {N, read(Pid, F, N * 65536 - 16384, 65536)})
     end || N <- lists:seq(1, 7)],
    finish(Pid).

%% A synthesized FAT32 medium of 70,000 clusters of PerCluster sectors and two FATs
%% whose root, cluster 2, holds LONG.DAT, a file of Clusters clusters chained in
%% order from cluster 3, its data zeroes.
long_file(PerCluster, Clusters) ->
    Count = 70_000,
    FatSectors = ((Count + 2) * 4 + ?SECTOR - 1) div ?SECTOR,
    Data = 32 + 2 * FatSectors,
    Total = Data + Count * PerCluster,
    Last = Clusters + 2,
    Boot = <<16#eb, 16#58, 16#90, "ERXOS   ", ?SECTOR:16/little, PerCluster, 32:16/little, 2, 0:16, 0:16, 16#f8,
             0:16, 0:16, 0:16, 0:32, Total:32/little, FatSectors:32/little, 0:16, 0:16, 2:32/little, 0:16, 0:16,
             0:96, 16#80, 0, 16#29, 1:32/little, "NO NAME    ", "FAT32   ", 0:(420 * 8), 16#55, 16#aa>>,
    Entry = fun(0) -> 16#0ffffff8;
               (C) when C =:= 1; C =:= 2; C =:= Last -> 16#0fffffff;
               (C) when C >= 3, C < Last -> C + 1;
               (_) -> 0
            end,
    Root = erx_fat_entry:encode(erx_fat_entry:with_size(erx_fat_entry:new(<<"LONG    DAT">>, 0, file, 3, 315532800),
                                                        Clusters * PerCluster * ?SECTOR)),
    Sector = fun(0) -> Boot;
                (S) when S >= 32, S < Data ->
                     First = (S - 32) rem FatSectors * (?SECTOR div 4),
                     << <<(Entry(C)):32/little>> || C <- lists:seq(First, First + ?SECTOR div 4 - 1) >>;
                (S) when S =:= Data -> <<Root/binary, 0:((?SECTOR - byte_size(Root)) * 8)>>;
                (_) -> <<0:(?SECTOR * 8)>>
             end,
    {synthesized, Total, Sector}.

%% ---------------------------------------------------------------------------
%% Cuts and refusals
%% ---------------------------------------------------------------------------

%% A stick pulled out after any write of the round trip's batches: the volume ends,
%% and the medium it leaves mounts read-only as dirty, or, cut before the dirty flag's
%% write landed, writable with a tree that passes the check. Never a wrong answer.
cuts_test_() ->
    [{Name, {timeout, 600, fun() -> cuts(Name) end}} || Name <- ["fat16.img", "fat32.img"]].

cuts(Name) ->
    Base = image(Name),
    Whole = ram(Base, infinity),
    Pid = volume(Whole, Base),
    _ = changes(Pid),
    finish(Pid),
    {_, Total, _} = ram_final(Whole),
    lists:foreach(fun(Cut) -> cut(Base, Cut) end, lists:seq(0, Total - 1, max(1, Total div 40))).

cut(Base, Cut) ->
    Proxy = ram(Base, Cut),
    Pid = volume(Proxy, Base),
    _ = try changes(Pid) catch error:_Ended -> cut end,
    receive {'EXIT', Pid, _} -> ok after 0 -> finish(Pid) end,
    {Medium, Cut, _} = ram_final(Proxy),
    Remounted = ram(Medium, infinity),
    Again = volume(Remounted, Medium),
    Outcome = erx_media_volume:outcome(Again),
    ?assert(lists:member(maps:get(mount, Outcome), [rw, {ro, dirty}])),
    ?assertEqual({Cut, []}, {Cut, unreadable(Again)}),
    finish(Again),
    _ = ram_final(Remounted).

%% The steps a stick took from rc on a board: a file written, then appended to, a
%% directory made, the file moved into it and removed there, each through the calls
%% the file server makes, each group committed as a batch of its own.
removal(Pid) ->
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, Hello} = erx_media_volume:create(Pid, Root, <<"note.txt">>),
    {ok, 6} = erx_media_volume:write(Pid, Hello, 0, <<"hello\n">>),
    erx_media_volume:forget(Pid, Hello),
    {ok, file, Again} = erx_media_volume:walk(Pid, Root, <<"note.txt">>),
    {ok, 6, _} = erx_media_volume:append(Pid, Again, <<"again\n">>),
    erx_media_volume:forget(Pid, Again),
    ok = erx_media_volume:fsync(Pid),
    {ok, dir, New} = erx_media_volume:mkdir(Pid, Root, <<"newdir">>),
    ok = erx_media_volume:rename(Pid, Root, <<"note.txt">>, New, <<"moved.txt">>),
    ok = erx_media_volume:fsync(Pid),
    ok = erx_media_volume:remove(Pid, New, <<"moved.txt">>),
    ok = erx_media_volume:fsync(Pid).

%% Every write of the removal cut in turn: the medium left mounts writable, clean
%% and passing fsimg's verify, or read-only as dirty, and either way every directory
%% of its tree reads, the root first.
every_cut_of_a_removal_leaves_a_tree_that_reads_test_() ->
    [{Name, {timeout, 600, fun() -> removal_cuts(Name) end}} || Name <- ["fat16.img", "fat32.img"]].

removal_cuts(Name) ->
    Base = image(Name),
    Whole = ram(Base, infinity),
    Pid = volume(Whole, Base),
    ok = removal(Pid),
    finish(Pid),
    {_, Total, _} = ram_final(Whole),
    lists:foreach(fun(Cut) -> removal_cut(Base, Cut) end, lists:seq(0, Total)).

removal_cut(Base, Cut) ->
    Proxy = ram(Base, Cut),
    Pid = volume(Proxy, Base),
    _ = try removal(Pid) catch error:_Ended -> cut end,
    receive {'EXIT', Pid, _} -> ok after 0 -> finish(Pid) end,
    {Medium, _, _} = ram_final(Proxy),
    Window = ram(Medium, infinity),
    Again = volume(Window, Medium),
    ?assertEqual({Cut, []}, {Cut, unreadable(Again)}),
    Mount = maps:get(mount, erx_media_volume:outcome(Again)),
    finish(Again),
    %% A cut that left the dirty flag with nothing behind it mounts rw, the mount having
    %% written the flag clean, so the medium verified is the one the mount leaves.
    {Mounted, _, _} = ram_final(Window),
    case Mount of
        rw -> ?assertMatch({Cut, {0, _}}, {Cut, erx_fat_alloc_tests:verify(Mounted)});
        _ -> ?assertEqual({Cut, {ro, dirty}}, {Cut, Mount})
    end.

%% Directory Dir's entries on the FAT volume Pid, each name, kind and path, read a page
%% at a time from offset 0 as the media tree reads them, or the volume's refusal.
entries(Pid, Dir) ->
    case erx_media_volume:list(Pid, Dir) of
        {ok, paged} -> pages(Pid, Dir, 0, unknown, []);
        Refused -> Refused
    end.

pages(Pid, Dir, From, End, Got) ->
    case erx_media_volume:page(Pid, Dir, From, 64, End) of
        {ok, [], _End} ->
            {ok, lists:append(lists:reverse(Got))};
        {ok, Page, Found} ->
            {_Name, _Kind, _Path, Next} = lists:last(Page),
            pages(Pid, Dir, Next, Found, [[{Name, Kind, Path} || {Name, Kind, Path, _} <- Page] | Got]);
        {error, _} = Refused ->
            Refused
    end.

%% The directories of the volume Pid that do not read, from the root down, each with
%% its refusal: [] for a tree that reads whole.
unreadable(Pid) ->
    {ok, dir, Root} = erx_media_volume:root(Pid),
    unreadable(Pid, Root, <<>>).

unreadable(Pid, Dir, Name) ->
    case entries(Pid, Dir) of
        {ok, Entries} ->
            lists:append([case erx_media_volume:walk(Pid, Dir, Sub) of
                              {ok, dir, Path} -> unreadable(Pid, Path, <<Name/binary, "/", Sub/binary>>);
                              Refused -> [{<<Name/binary, "/", Sub/binary>>, Refused}]
                          end || {Sub, dir, _} <- Entries]);
        Refused ->
            [{<<Name/binary, "/">>, Refused}]
    end.

%% The removal on a volume shaped as an 8 GB FAT32 stick, 1,953,534 clusters of 4 KiB
%% and FATs of 15,263 sectors each: the remove and its batch read and write a
%% handful of sectors, not the FAT, whose size never enters what a removal costs.
a_removal_on_a_large_volume_costs_a_handful_of_sectors_test_() ->
    {timeout, 300, fun() ->
                           Medium = erx_media_volume_tests:fat32_shaped(15_628_288, 8, 4, 40),
                           Proxy = ram(Medium, infinity),
                           Pid = volume(Proxy, Medium),
                           ?assertMatch(#{mount := rw}, erx_media_volume:outcome(Pid)),
                           {ok, dir, Root} = erx_media_volume:root(Pid),
                           {ok, file, F} = erx_media_volume:create(Pid, Root, <<"moved.txt">>),
                           {ok, 6} = erx_media_volume:write(Pid, F, 0, <<"hello\n">>),
                           erx_media_volume:forget(Pid, F),
                           ok = erx_media_volume:fsync(Pid),
                           {Reads, Writes} = counts(Proxy),
                           ok = erx_media_volume:remove(Pid, Root, <<"moved.txt">>),
                           ok = erx_media_volume:fsync(Pid),
                           {ReadsAfter, WritesAfter} = counts(Proxy),
                           ?assert(ReadsAfter - Reads =< 16),
                           ?assert(WritesAfter - Writes =< 8),
                           finish(Pid)
                   end}.

%% A volume whose boot sector declares 255 FATs, which the specification allows,
%% cuts a file of 32,768 clusters to nothing and syncs within its memory bound: the
%% release's plan names each FAT sector once, its 257 sectors reach every copy in runs, and
%% every copy then holds the first FAT's bytes with the chain free. Were each copy a
%% write of its own, the plan would hold 65,280 writes, past the volume's bound.
a_volume_of_255_fats_frees_a_long_chain_test_() ->
    {timeout, 300, fun() ->
                           Fats = 255,
                           {Medium, FatSectors} = many_fats(Fats, 32_768),
                           Proxy = ram(Medium, infinity),
                           Pid = volume(Proxy, Medium),
                           ?assertMatch(#{mount := rw}, erx_media_volume:outcome(Pid)),
                           {ok, dir, Root} = erx_media_volume:root(Pid),
                           {ok, file, F} = erx_media_volume:walk(Pid, Root, <<"LONG.DAT">>),
                           {_, Before} = counts(Proxy),
                           ok = erx_media_volume:truncate(Pid, F, 0),
                           ok = erx_media_volume:fsync(Pid),
                           ?assert(is_process_alive(Pid)),
                           {_, After} = counts(Proxy),
                           %% Each copy's 257 sectors in runs of the window's max_sectors.
                           Runs = (257 + erx_ram_window:max_sectors() - 1) div erx_ram_window:max_sectors(),
                           ?assert(After - Before >= Runs * Fats),
                           Sector = fun(Lba) -> {ok, Bytes} = erx_media_medium:window(Proxy, {read, Lba, 1}), Bytes end,
                           [begin
                                First = Sector(32 + Index),
                                [?assertEqual({Index, Copy, First}, {Index, Copy, Sector(32 + Copy * FatSectors + Index)})
                                 || Copy <- lists:seq(1, Fats - 1)]
                            end || Index <- [0, 128, 256]],
                           <<_:12/binary, Third:32/little, _/binary>> = Sector(32),
                           <<_:8/binary, Last:32/little, _/binary>> = Sector(32 + 256),
                           ?assertEqual({0, 0}, {Third, Last}),
                           finish(Pid)
                   end}.

%% A synthesized FAT32 medium of 70,000 one-sector clusters and Fats FATs whose root,
%% cluster 2, holds LONG.DAT, a file of Clusters clusters chained from cluster 3; with
%% the sectors of each FAT.
many_fats(Fats, Clusters) ->
    Count = 70_000,
    FatSectors = ((Count + 2) * 4 + ?SECTOR - 1) div ?SECTOR,
    Data = 32 + Fats * FatSectors,
    Total = Data + Count,
    Last = Clusters + 2,
    Boot = <<16#eb, 16#58, 16#90, "ERXOS   ", ?SECTOR:16/little, 1, 32:16/little, Fats, 0:16, 0:16, 16#f8, 0:16,
             0:16, 0:16, 0:32, Total:32/little, FatSectors:32/little, 0:16, 0:16, 2:32/little, 0:16, 0:16,
             0:96, 16#80, 0, 16#29, 1:32/little, "NO NAME    ", "FAT32   ", 0:(420 * 8), 16#55, 16#aa>>,
    Entry = fun(0) -> 16#0ffffff8;
               (C) when C =:= 1; C =:= 2; C =:= Last -> 16#0fffffff;
               (C) when C >= 3, C < Last -> C + 1;
               (_) -> 0
            end,
    Root = erx_fat_entry:encode(erx_fat_entry:with_size(erx_fat_entry:new(<<"LONG    DAT">>, 0, file, 3, 315532800),
                                                        Clusters * ?SECTOR)),
    Sector = fun(0) -> Boot;
                (S) when S >= 32, S < Data ->
                     First = (S - 32) rem FatSectors * (?SECTOR div 4),
                     << <<(Entry(C)):32/little>> || C <- lists:seq(First, First + ?SECTOR div 4 - 1) >>;
                (S) when S =:= Data -> <<Root/binary, 0:((?SECTOR - byte_size(Root)) * 8)>>;
                (_) -> <<0:(?SECTOR * 8)>>
             end,
    {{synthesized, Total, Sector}, FatSectors}.

%% ---------------------------------------------------------------------------
%% Files by fid
%% ---------------------------------------------------------------------------

%% A file removed while a walked fid names it, never opened, lives by that fid: a
%% file created in its slots is another file with a path of its own, the removed
%% file reads its own bytes and writes them without touching the new file, and the
%% last clunk releases its clusters alone, so the finished volume passes fsimg's
%% verify and holds the new file whole.
a_removed_file_lives_by_its_fids_test() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    Old = pattern(9000, 1),
    New = pattern(30000, 2),
    {ok, file, Created} = erx_media_volume:create(Pid, Root, <<"slot">>),
    {ok, 9000} = erx_media_volume:write(Pid, Created, 0, Old),
    ok = erx_media_volume:forget(Pid, Created),
    {ok, file, Walked} = erx_media_volume:walk(Pid, Root, <<"slot">>),
    ok = erx_media_volume:fsync(Pid),
    ok = erx_media_volume:remove(Pid, Root, <<"slot">>),
    ok = erx_media_volume:fsync(Pid),
    {ok, file, Again} = erx_media_volume:create(Pid, Root, <<"slot">>),
    ?assertNotEqual(Walked, Again),
    {ok, 30000} = erx_media_volume:write(Pid, Again, 0, New),
    ok = erx_media_volume:fsync(Pid),
    ?assertEqual({ok, Old}, read(Pid, Walked, 0, 9000)),
    {ok, 4} = erx_media_volume:write(Pid, Walked, 9000, <<"more">>),
    ok = erx_media_volume:fsync(Pid),
    ?assertEqual({ok, <<Old/binary, "more">>}, read(Pid, Walked, 0, 9004)),
    %% As FreeBSD's msdosfs, its attributes and size change in its node alone.
    ok = erx_media_volume:setattr(Pid, Walked, #{read_only => true, mtime => 1700000001}),
    ok = erx_media_volume:truncate(Pid, Walked, 9002),
    ?assertMatch({ok, #{size := 9002, read_only := true, mtime := 1700000000}, Walked},
                 erx_media_volume:attr(Pid, Walked)),
    ?assertEqual({ok, New}, read(Pid, Again, 0, 30000)),
    ok = erx_media_volume:forget(Pid, Walked),
    ?assertEqual({error, enoent}, erx_media_volume:attr(Pid, Walked)),
    finish(Pid),
    {Medium, _, _} = ram_final(Proxy),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
    ?assertEqual(New, proplists:get_value(<<"slot">>, extracted(Medium))).

%% A directory removed while a hold names it keeps its chain until its last forget:
%% files written after the removal take other clusters, so a listing of the held
%% directory reads no other file's data and stays empty, and the forget releases its
%% chain alone, so the finished volume passes fsimg's verify.
a_removed_directory_keeps_its_chain_while_held_test() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, Held} = erx_media_volume:mkdir(Pid, Root, <<"HELD">>),
    ok = erx_media_volume:fsync(Pid),
    ok = erx_media_volume:rmdir(Pid, Root, <<"HELD">>),
    ok = erx_media_volume:fsync(Pid),
    Files = [{<<"after", (integer_to_binary(N))/binary>>, pattern(30000, N)} || N <- lists:seq(1, 4)],
    Made = [begin
                {ok, file, File} = erx_media_volume:create(Pid, Root, Name),
                {ok, 30000} = erx_media_volume:write(Pid, File, 0, Bytes),
                File
            end || {Name, Bytes} <- Files],
    ok = erx_media_volume:fsync(Pid),
    ?assertEqual({ok, []}, entries(Pid, Held)),
    [?assertEqual({ok, Bytes}, read(Pid, File, 0, 30000)) || {File, {_, Bytes}} <- lists:zip(Made, Files)],
    ok = erx_media_volume:forget(Pid, Held),
    ?assertEqual({error, enoent}, erx_media_volume:attr(Pid, Held)),
    [ok = erx_media_volume:forget(Pid, File) || File <- Made],
    finish(Pid),
    {Medium, _, _} = ram_final(Proxy),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
    [?assertEqual(Bytes, proplists:get_value(Name, extracted(Medium))) || {Name, Bytes} <- Files].

%% One owner serves every grant of the media tree, so the walks of all its grants
%% hold a node as the one owner process, and a file an open uses is held by the
%% open's handle until its clunk: one grant's last forget of a removed file leaves
%% another grant's open reading it, and its clunk lets the file go.
an_opens_hold_is_its_handle_test() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    Old = pattern(9000, 1),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"slot">>),
    {ok, 9000} = erx_media_volume:write(Pid, File, 0, Old),
    Node = {volume, Pid, file, File},
    {ok, First} = erx_media_tree:open(Node, 0, media),
    {ok, Second} = erx_media_tree:open(Node, 0, media),
    ok = erx_media_volume:remove(Pid, Root, <<"slot">>),
    ok = erx_media_tree:clunk(First, media),
    ok = erx_media_tree:forget(Node, media),
    ok = erx_media_volume:fsync(Pid),
    {ok, file, Again} = erx_media_volume:create(Pid, Root, <<"slot">>),
    {ok, 30000} = erx_media_volume:write(Pid, Again, 0, pattern(30000, 2)),
    ok = erx_media_volume:fsync(Pid),
    {work, Pid, Request} = erx_media_tree:read(Second, 0, 9000, media),
    ?assertEqual({ok, Old}, waited(Pid, Request)),
    ok = erx_media_tree:clunk(Second, media),
    ?assertEqual({error, enoent}, erx_media_volume:attr(Pid, File)),
    ok = erx_media_volume:forget(Pid, Again),
    finish(Pid),
    {Medium, _, _} = ram_final(Proxy),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)).

%% A request the media tree hands its volume as work, answered as the owner takes it.
waited(Pid, Request) ->
    Alias = alias(),
    Pid ! {erx_fs_wait, {grant, Alias}, Request},
    receive {erx_fs_answer, Alias, Answer} -> unalias(Alias), Answer end.

%% A removed file's place leads to no path, even while a fid names the file: a name
%% the volume never walked, renamed into the removed file's entry, walks to a path of
%% its own and reads its own bytes, before the removed file's fid is clunked and after.
a_removed_files_place_leads_to_no_path_test() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, Dir} = erx_media_volume:mkdir(Pid, Root, <<"PLACES">>),
    {ok, file, Removed} = erx_media_volume:create(Pid, Dir, <<"AAA">>),
    {ok, file, Unwalked} = erx_media_volume:create(Pid, Dir, <<"BBB">>),
    {ok, 3} = erx_media_volume:write(Pid, Unwalked, 0, <<"bbb">>),
    ok = erx_media_volume:forget(Pid, Unwalked),
    ok = erx_media_volume:remove(Pid, Dir, <<"AAA">>),
    ok = erx_media_volume:fsync(Pid),
    %% CCC takes the first free entry, the one AAA had.
    ok = erx_media_volume:rename(Pid, Dir, <<"BBB">>, Dir, <<"CCC">>),
    {ok, file, Renamed} = erx_media_volume:walk(Pid, Dir, <<"CCC">>),
    ?assertNotEqual(Removed, Renamed),
    ?assertEqual({ok, <<"bbb">>}, read(Pid, Renamed, 0, 10)),
    ok = erx_media_volume:forget(Pid, Removed),
    ok = erx_media_volume:forget(Pid, Renamed),
    {ok, file, Again} = erx_media_volume:walk(Pid, Dir, <<"CCC">>),
    ?assertEqual({ok, <<"bbb">>}, read(Pid, Again, 0, 10)),
    finish(Pid).

%% The table holds as many holds as fit its share of the volume's memory bound, a
%% removed file's among them: past it a create answers enfile and changes nothing,
%% and the volume lives on (a table bound past what its memory holds would end it,
%% and each call after would answer eio). The table full, each file holding the
%% chain position its read left, its keys and the grants it watches, costs no more
%% than its quarter of the bound at what a collection counts for a live heap word
%% (erx_media_medium:memory_costs/0, docs/design-drives.md, "Time and memory"), and
%% a clunk makes room again.
the_table_holds_what_its_memory_share_holds_test_() ->
    {timeout, 600, fun() -> table_bound() end}.

table_bound() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    %% The root is one node, and each round leaves a removed file the fid of a grant of
    %% its own names, so every hold is its grant's first, the dearest.
    Removed = fill(Pid, Root, []),
    ?assertEqual({error, enoent}, erx_media_volume:walk(Pid, Root, <<"x">>)),
    #{nodes := Nodes, places := Places, holders := Holders} = sys:get_state(Pid),
    ?assertEqual(length(Removed) + 1, map_size(Nodes)),
    ?assertEqual(erx_media_volume:table_max(), holds(Pid)),
    #{bound := Bound, heap_word := Word} = erx_media_medium:memory_costs(),
    Table = erts_debug:flat_size({Nodes, Places, Holders}),
    ?assert(Table * Word =< Bound / 4, {table, Table, Word, Bound}),
    [{Grant, Path} | _] = Removed,
    Grant ! {forget, Path},
    receive {forgot, Grant} -> ok end,
    ?assertMatch({ok, file, _}, erx_media_volume:create(Pid, Root, <<"x">>)),
    [G ! stop || {G, _} <- Removed],
    finish(Pid).

%% Removed files made until a create answers enfile, each by a grant of its own that
%% holds it until told: the grants and paths, the last first. A grant that ends
%% first, as when the volume passed its bound and ended, fails the test: the test
%% traps exits, so its end arrives as a message.
fill(Pid, Root, Acc) ->
    Self = self(),
    Grant = spawn_link(fun() -> Self ! {filled, self(), filled(Pid, Root)}, held_until_told(Pid, Self) end),
    receive
        {filled, Grant, {ok, Path}} -> fill(Pid, Root, [{Grant, Path} | Acc]);
        {filled, Grant, enfile} -> Grant ! stop, Acc;
        {'EXIT', Grant, Why} -> error({grant_ended, length(Acc), Why})
    end.

filled(Pid, Root) ->
    case erx_media_volume:create(Pid, Root, <<"x">>) of
        {ok, file, Path} ->
            {ok, 10} = erx_media_volume:write(Pid, Path, 0, <<"0123456789">>),
            {ok, <<"0123456789">>} = read(Pid, Path, 0, 10),
            ok = erx_media_volume:remove(Pid, Root, <<"x">>),
            {ok, Path};
        {error, enfile} ->
            enfile
    end.

%% A grant's hold kept until told to forget it; its forget is ordered before its next
%% call, so the volume has taken it when the grant says so to Owner.
held_until_told(Pid, Owner) ->
    receive
        {forget, Path} ->
            erx_media_volume:forget(Pid, Path),
            {ok, _} = erx_media_volume:root_path(Pid),
            Owner ! {forgot, self()},
            receive stop -> ok end;
        stop ->
            ok
    end.

%% The table counts holds, one grant's on one file, so a file every grant walks
%% fills it as many files do, and past it a walk by another grant answers enfile
%% while a grant that already holds the file walks it again. A grant is watched only
%% from its first hold to its last, however that hold ends, the last forget of a
%% removed directory among them, so the grants the volume watches never outnumber the holds however
%% many come and go (docs/design-storage.md, "File identity and version").
a_grant_is_watched_only_while_it_holds_test_() ->
    {timeout, 300, fun() -> watched_while_holding() end}.

watched_while_holding() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"shared">>),
    {ok, dir, Dir} = erx_media_volume:mkdir(Pid, Root, <<"d">>),
    #{holders := Watched} = sys:get_state(Pid),
    Grants = [walker(Pid, Root, <<"shared">>, {ok, file, File}) || _ <- lists:seq(1, erx_media_volume:table_max() - holds(Pid))],
    ?assertEqual(erx_media_volume:table_max(), holds(Pid)),
    Late = walker(Pid, Root, <<"shared">>, {error, enfile}),
    ?assertEqual({ok, file, File}, erx_media_volume:walk(Pid, Root, <<"shared">>)),
    [Grant ! {forget, File} || Grant <- Grants],
    [receive {forgot, Grant} -> ok end || Grant <- Grants],
    ?assertEqual(Watched, maps:get(holders, sys:get_state(Pid))),
    %% A grant whose one hold is a directory another grant removes: it holds the
    %% removed directory until it forgets it.
    InDir = walker(Pid, Root, <<"d">>, {ok, dir, Dir}),
    ok = erx_media_volume:forget(Pid, Dir),
    ok = erx_media_volume:rmdir(Pid, Root, <<"d">>),
    ?assert(is_map_key(InDir, maps:get(holders, sys:get_state(Pid)))),
    ?assertEqual({error, enoent}, erx_media_volume:walk(Pid, Dir, <<"x">>)),
    InDir ! {forget, Dir},
    receive {forgot, InDir} -> ok end,
    ?assertEqual(Watched, maps:get(holders, sys:get_state(Pid))),
    [Grant ! stop || Grant <- [InDir, Late | Grants]],
    finish(Pid).

%% A directory's path is its cluster's (erx_media_volume, "A qid path"): two walks
%% with no hold between answer one path, a rename keeps it, and the path names the
%% directory while no holder does, so a walk from it finds what the directory holds;
%% a change in it moves only a node a hold names. A file's path stays while it is
%% held, across a rename too.
a_directory_has_one_path_held_or_not_test() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, Dir} = erx_media_volume:mkdir(Pid, Root, <<"d">>),
    {ok, file, File} = erx_media_volume:create(Pid, Dir, <<"f">>),
    ok = erx_media_volume:forget(Pid, Dir),
    ?assertNot(is_map_key(Dir, maps:get(nodes, sys:get_state(Pid)))),
    ?assertEqual({ok, file, File}, erx_media_volume:walk(Pid, Dir, <<"f">>)),
    ?assertEqual({ok, dir, Dir}, erx_media_volume:walk(Pid, Root, <<"d">>)),
    ok = erx_media_volume:forget(Pid, Dir),
    ?assertEqual({error, enoent}, erx_media_volume:mkdir(Pid, Dir, <<"x">>)),
    ?assertEqual({error, enoent}, erx_media_volume:rename(Pid, Root, <<"d">>, Dir, <<"x">>)),
    ok = erx_media_volume:rename(Pid, Root, <<"d">>, Root, <<"e">>),
    ok = erx_media_volume:rename(Pid, Dir, <<"f">>, Root, <<"g">>),
    ?assertEqual({ok, dir, Dir}, erx_media_volume:walk(Pid, Root, <<"e">>)),
    ?assertEqual({ok, file, File}, erx_media_volume:walk(Pid, Root, <<"g">>)),
    ?assertEqual({error, enoent}, erx_media_volume:walk(Pid, Root, <<"d">>)),
    finish(Pid).

%% A crafted volume whose two entries name one directory's cluster: a walk of either
%% answers the cluster's one path, but while one holds it, a walk that finds it at the
%% other entry answers enoent, so no two entries lead to one held directory.
two_entries_lead_to_no_held_directory_test() ->
    V0 = erx_fat_damage:volume(16, [{dir, <<"A">>, []}, {dir, <<"B">>, []}]),
    V = erx_fat_damage:start(V0, <<"/B">>, erx_fat_damage:first(V0, <<"/A">>)),
    Read = erx_fat_damage:read(V),
    Base = << <<Sector/binary>> || I <- lists:seq(0, erx_fat_damage:sectors(V) - 1), {ok, Sector} <- [Read(I)] >>,
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, A} = erx_media_volume:walk(Pid, Root, <<"A">>),
    ?assertEqual({error, enoent}, erx_media_volume:walk(Pid, Root, <<"B">>)),
    ok = erx_media_volume:forget(Pid, A),
    ?assertEqual({ok, dir, A}, erx_media_volume:walk(Pid, Root, <<"B">>)),
    ?assertEqual({error, enoent}, erx_media_volume:walk(Pid, Root, <<"A">>)),
    finish(Pid).

%% An open's hold takes the walk's hold of its process (hold/2): on a full table it
%% is not refused and adds no hold, the walk's forget then lets nothing go, and its
%% release frees the one hold (docs/design-drives.md, "Time and memory").
an_open_takes_its_walks_hold_test_() ->
    {timeout, 300, fun() -> open_takes_walk_hold() end}.

open_takes_walk_hold() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"shared">>),
    {ok, file, File} = erx_media_volume:walk(Pid, Root, <<"shared">>),
    Grants = [walker(Pid, Root, <<"shared">>, {ok, file, File}) || _ <- lists:seq(1, erx_media_volume:table_max() - holds(Pid))],
    Full = holds(Pid),
    {ok, Hold} = erx_media_volume:hold(Pid, File),
    ?assertEqual(Full, holds(Pid)),
    ok = erx_media_volume:forget(Pid, File),
    ?assertEqual(Full, holds(Pid)),
    ok = erx_media_volume:release(Pid, File, Hold),
    ?assertEqual(Full - 1, holds(Pid)),
    [Grant ! stop || Grant <- Grants],
    finish(Pid).

%% A grant that walks Root's Name, answered Expected, and holds what it walked until
%% told to forget it.
walker(Pid, Root, Name, Expected) ->
    Self = self(),
    Grant = spawn_link(fun() ->
                               Self ! {walked, self(), erx_media_volume:walk(Pid, Root, Name)},
                               held_until_told(Pid, Self)
                       end),
    receive {walked, Grant, Answer} -> ?assertEqual(Expected, Answer) end,
    Grant.

holds(Pid) ->
    maps:fold(fun(_Path, {_Held, _Node, Holders}, Acc) -> Acc + map_size(Holders) end, 0,
              maps:get(nodes, sys:get_state(Pid))).

%% A mkdir the full table refuses writes nothing, even when the batch it would join
%% is full: the table's bound is checked before the change reaches the batch, so the
%% batch's commit, which would write the release of the chain it holds waiting, never
%% runs for a refused change, and the state the refusal keeps is the medium's. The
%% chain is released once, by the commit the volume goes on to make, and the file
%% created then reads back whole from a medium with no cross-link or lost cluster.
%% The batch's room is what the same changes on a first volume left held, so the
%% mkdir, whose cluster's entry the batch must take, is the first change it cannot
%% hold.
a_refused_create_writes_nothing_test_() ->
    {timeout, 300, fun refused_create/0}.

refused_create() ->
    Base = image("fat16.img"),
    Measured = volume(ram(Base, infinity), Base),
    Room = erx_fat_dir:held(waiting_release(Measured)),
    finish(Measured),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    Costs = erx_media_medium:memory_costs(),
    sys:replace_state(Pid, fun(#{fat := Fat} = S) -> S#{batch := erx_fat_dir:new(Fat, erx_fat_alloc:room(Room, Costs))} end),
    ?assertEqual(Room, erx_fat_dir:held(waiting_release(Pid))),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    #{nodes := Nodes} = Before = sys:get_state(Pid),
    {named, RootNode, _} = maps:get(Root, Nodes),
    Full = maps:merge(Nodes, maps:from_keys([-I || I <- lists:seq(1, erx_media_volume:table_max() - holds(Pid))],
                                            {named, RootNode, #{self() => []}})),
    sys:replace_state(Pid, fun(S) -> S#{nodes := Full} end),
    {_, Written} = erx_ram_window:counts(Proxy),
    ?assertEqual({error, enfile}, erx_media_volume:mkdir(Pid, Root, <<"new">>)),
    ?assertEqual({error, enfile}, erx_media_volume:create(Pid, Root, <<"new">>)),
    ?assertEqual(Written, element(2, erx_ram_window:counts(Proxy))),
    sys:replace_state(Pid, fun(S) -> S#{nodes := Nodes} end),
    ?assertEqual(Before, sys:get_state(Pid)),
    {ok, file, New} = erx_media_volume:create(Pid, Root, <<"new">>),
    {ok, 16384} = erx_media_volume:write(Pid, New, 0, pattern(16384, 5)),
    ok = erx_media_volume:fsync(Pid),
    finish(Pid),
    {Medium, _, _} = ram_final(Proxy),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
    ?assertEqual(pattern(16384, 5), proplists:get_value(<<"new">>, extracted(Medium))).

%% Pid's batch once a file of 16 KiB is removed with no fid naming it, so its chain
%% waits in the batch for its release.
waiting_release(Pid) ->
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, Big} = erx_media_volume:create(Pid, Root, <<"big">>),
    {ok, 16384} = erx_media_volume:write(Pid, Big, 0, pattern(16384, 3)),
    ok = erx_media_volume:forget(Pid, Big),
    ok = erx_media_volume:remove(Pid, Root, <<"big">>),
    #{batch := B} = sys:get_state(Pid),
    B.

%% A change refused for a path that names nothing writes nothing: the lookup comes
%% before the dirty flag, so a clean volume stays clean on the medium as in the
%% volume's state, and its finish leaves the medium as it was.
a_refused_change_leaves_a_clean_volume_clean_test() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    %% The mount's last number, a file's no hold names.
    Nothing = Root + (1 bsl 40) - 1,
    ?assertEqual({error, enoent}, erx_media_volume:mkdir(Pid, Nothing, <<"d">>)),
    ?assertEqual({error, enoent}, erx_media_volume:remove(Pid, Nothing, <<"d">>)),
    {ok, [{Name, _, _} | _]} = entries(Pid, Root),
    ?assertEqual({error, enoent}, erx_media_volume:rename(Pid, Root, Name, Nothing, <<"e">>)),
    ?assertEqual({error, eexist}, erx_media_volume:mkdir(Pid, Root, Name)),
    ?assertMatch(#{dirty := false}, sys:get_state(Pid)),
    finish(Pid),
    {Medium, _, _} = ram_final(Proxy),
    ?assert(Medium =:= Base).

%% A write far past a file's end grows the file in parts all the way to the write's
%% offset, so the write's own change holds only its own clusters: on a volume of
%% 512-byte clusters, a 64 KiB write 64 KiB past the end takes 128 FAT entries for
%% its growth and 128 for its data, each of which fits the batch's room of 256 while
%% both together do not. The file reads back as zeroes up to the write and the
%% write's bytes after, from a medium with no cross-link or lost cluster.
a_write_far_past_the_end_grows_in_parts_test_() ->
    {timeout, 300, fun far_write/0}.

far_write() ->
    Base = small_clusters(81920),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, Far} = erx_media_volume:create(Pid, Root, <<"far.bin">>),
    ?assertEqual({ok, 65536}, erx_media_volume:write(Pid, Far, 65536, pattern(65536, 7))),
    ok = erx_media_volume:fsync(Pid),
    finish(Pid),
    {Medium, _, _} = ram_final(Proxy),
    ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
    ?assertEqual(<<0:(65536 * 8), (pattern(65536, 7))/binary>>, proplists:get_value(<<"far.bin">>, extracted(Medium))).

%% A FAT32 medium of Sectors sectors in 512-byte clusters, freshly formatted.
small_clusters(Sectors) ->
    {ok, Layout} = erx_fat_format:layout(#{time => {0, 0}, fat_type => 32, cluster => {b, 512}}, Sectors),
    Formatted = erx_fat_format:extent(Layout),
    iolist_to_binary([[erx_fat_format:sector(Layout, N) || N <- lists:seq(0, Formatted - 1)],
                      binary:copy(<<0>>, (Sectors - Formatted) * ?SECTOR)]).

%% A read through the volume's waiting request, as the media tree sends it.
read(Pid, Path, Offset, Count) ->
    Alias = alias(),
    Pid ! {erx_fs_wait, {grant, Alias}, {read, Path, Offset, Count}},
    receive {erx_fs_answer, Alias, Answer} -> unalias(Alias), Answer end.

pattern(N, Seed) -> << <<((I * 7 + Seed) rem 251)>> || I <- lists:seq(1, N) >>.

%% A commit that cannot read the medium, as a stick pulled before an fsync, ends the
%% volume: once a commit may have written part of a plan, the batch before it no
%% longer describes the medium, so no later change may build on it.
%% A crash report of a volume holding written data shows its outcome and counts, and
%% neither the batch's bytes nor a request's: the report holds no file's contents and
%% stays small whatever the batch holds.
a_crash_report_holds_no_file_contents_test() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"secret.bin">>),
    Secret = binary:copy(<<"SECRET-BYTES-">>, 2000),
    {ok, _} = erx_media_volume:write(Pid, File, 0, Secret),
    State = sys:get_state(Pid),
    Shown = erx_media_volume:format_status(#{state => State, message => {write, File, 0, Secret},
                                             reason => {function_clause, [{erx_fat_dir, write, [Secret], []}]},
                                             log => [{in, Secret}]}),
    Report = term_to_binary(Shown),
    ?assertEqual(nomatch, binary:match(Report, <<"SECRET-BYTES-">>)),
    ?assert(byte_size(Report) < 2048),
    #{state := #{outcome := #{mount := rw}, nodes := Nodes, batch_bytes := Held}, message := Message,
      reason := Reason, log := []} = Shown,
    ?assert(Nodes >= 2 andalso Held > 0),
    ?assertEqual(write, Message),
    ?assertEqual(function_clause, Reason),
    finish(Pid).

a_commit_that_cannot_read_ends_the_volume_test() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, F} = erx_media_volume:create(Pid, Root, <<"f">>),
    {ok, 5000} = erx_media_volume:write(Pid, F, 0, pattern(5000, 3)),
    ok = erx_ram_window:fail_reads(Proxy),
    %% The end, which the drive's status no longer shows, is logged with its reason.
    ok = logger:add_handler(?MODULE, erx_media_volume_tests, #{config => #{test => self()}}),
    try
        ?assertEqual({error, eio}, erx_media_volume:fsync(Pid)),
        receive {'EXIT', Pid, Why} -> ?assertMatch({shutdown, {failed, _}}, Why)
        after 5000 -> error(volume_lives_on)
        end,
        ?assertEqual(<<"erx_media: volume s1 ended: its commit failed: read_failed">>,
                     receive {logged, Line} -> Line after 0 -> none end)
    after
        logger:remove_handler(?MODULE)
    end.

%% A volume whose names and chains do not form one tree mounts read-only, `tree`.
a_crossed_chain_mounts_read_only_test() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, A} = erx_media_volume:create(Pid, Root, <<"a">>),
    {ok, 1} = erx_media_volume:write(Pid, A, 0, <<"a">>),
    {ok, file, B} = erx_media_volume:create(Pid, Root, <<"b">>),
    {ok, 1} = erx_media_volume:write(Pid, B, 0, <<"b">>),
    finish(Pid),
    %% b's entry given a's first cluster: two names, one chain.
    {Medium, _, _} = ram_final(Proxy),
    Crossed = crossed(Medium, <<"B          ">>, <<"A          ">>),
    Again = volume(ram(Crossed, infinity), Crossed),
    ?assertMatch(#{mount := {ro, tree}}, erx_media_volume:outcome(Again)),
    {ok, dir, Root2} = erx_media_volume:root(Again),
    ?assertEqual({error, erofs}, erx_media_volume:create(Again, Root2, <<"c">>)),
    finish(Again).

%% Medium with short entry Victim's first cluster set to short entry Source's.
crossed(Medium, Victim, Source) ->
    {S, _} = binary:match(Medium, Source),
    {V, _} = binary:match(Medium, Victim),
    <<_:(S + 26)/binary, Low:2/binary, _/binary>> = Medium,
    <<Head:(V + 26)/binary, _:2/binary, Tail/binary>> = Medium,
    <<Head/binary, Low/binary, Tail/binary>>.

%% fsimg's extract of Bytes: every file under its path, sorted.
extracted(Bytes) ->
    Image = filename:absname("volume-extract.img"),
    Out = filename:absname("volume-extracted"),
    ok = file:write_file(Image, Bytes),
    _ = file:del_dir_r(Out),
    ok = file:make_dir(Out),
    Port = open_port({spawn_executable, os:getenv("ERX_FSIMG")},
                     [{args, ["x", "-f", Image, "-C", Out]}, exit_status, stderr_to_stdout, binary]),
    {0, _} = erx_fat_alloc_tests:collect(Port, <<>>),
    {ok, [Top]} = file:list_dir(Out),
    lists:sort(files(filename:join(Out, Top), <<>>)).

files(Dir, Prefix) ->
    {ok, Names} = file:list_dir(Dir),
    lists:append([begin
                      Path = filename:join(Dir, Name),
                      Rel = case Prefix of <<>> -> unicode:characters_to_binary(Name);
                                _ -> <<Prefix/binary, "/", (unicode:characters_to_binary(Name))/binary>>
                            end,
                      case filelib:is_dir(Path) of
                          true -> files(Path, Rel);
                          false -> {ok, Data} = file:read_file(Path), [{Rel, Data}]
                      end
                  end || Name <- Names]).

%% ---------------------------------------------------------------------------
%% Create or open
%% ---------------------------------------------------------------------------

%% lcreate's create-or-open is one call: a directory at the name answers eisdir and an
%% O_EXCL create of a name there eexist, each holding nothing for the caller; a file
%% there is opened, or emptied for truncate, and held.
create_or_open_holds_only_what_it_answers_test_() ->
    {timeout, 300, fun create_or_open/0}.

create_or_open() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, _} = erx_media_volume:mkdir(Pid, Root, <<"Docs">>),
    {ok, file, Notes} = erx_media_volume:create(Pid, Root, <<"notes.txt">>),
    {ok, 6} = erx_media_volume:write(Pid, Notes, 0, <<"hello\n">>),
    Before = held_by_me(Pid),
    ?assertEqual({error, eisdir}, erx_media_volume:create(Pid, Root, <<"docs">>, open)),
    ?assertEqual({error, eisdir}, erx_media_volume:create(Pid, Root, <<"DOCS">>, truncate)),
    ?assertEqual({error, eexist}, erx_media_volume:create(Pid, Root, <<"docs">>, refuse)),
    ?assertEqual({error, eexist}, erx_media_volume:create(Pid, Root, <<"Notes.TXT">>, refuse)),
    ?assertEqual(Before, held_by_me(Pid)),
    ?assertEqual({ok, file, Notes}, erx_media_volume:create(Pid, Root, <<"NOTES.txt">>, open)),
    ?assertEqual({ok, <<"hello\n">>}, read(Pid, Notes, 0, 10)),
    ?assertEqual({ok, file, Notes}, erx_media_volume:create(Pid, Root, <<"notes.txt">>, truncate)),
    ?assertMatch({ok, #{size := 0}, Notes}, erx_media_volume:attr(Pid, Notes)),
    {ok, file, New} = erx_media_volume:create(Pid, Root, <<"new.txt">>, truncate),
    ?assertEqual(lists:sort([New | Before]), held_by_me(Pid)),
    finish(Pid).

%% The paths of the nodes the volume holds for the calling process.
held_by_me(Pid) ->
    #{nodes := Nodes} = sys:get_state(Pid),
    lists:sort([Path || Path := {named, _, Holders} <- Nodes, is_map_key(self(), Holders)]).

%% FAT's read-only attribute is shown, not enforced, as FreeBSD's msdosfs grants a
%% write and a truncate of such a file (docs/design-storage.md, "Attributes").
a_read_only_file_still_writes_test_() ->
    {timeout, 300, fun read_only_writes/0}.

read_only_writes() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"locked.txt">>),
    ok = erx_media_volume:setattr(Pid, File, #{read_only => true}),
    ?assertMatch({ok, #{read_only := true}, File}, erx_media_volume:attr(Pid, File)),
    ?assertEqual({ok, file, File}, erx_media_volume:create(Pid, Root, <<"locked.txt">>, truncate)),
    ?assertEqual({ok, 3}, erx_media_volume:write(Pid, File, 0, <<"abc">>)),
    ?assertEqual(ok, erx_media_volume:truncate(Pid, File, 1)),
    ?assertEqual({ok, <<"a">>}, read(Pid, File, 0, 10)),
    finish(Pid).

%% finish/1 writes the volume's last batch and the clean bit before it answers, so a
%% volume changed, synced, which writes the medium dirty, and then finished, still
%% running, has left its medium clean: FAT16's clean bit, bit 15 of FAT entry 1, is set
%% again, the file is there, and the medium mounts writable.
finish_writes_the_clean_bit_test_() ->
    {timeout, 300, fun finish_writes_the_clean_bit/0}.

finish_writes_the_clean_bit() ->
    Base = image("fat16.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"changed.txt">>),
    ?assertEqual({ok, 6}, erx_media_volume:write(Pid, File, 0, <<"hello\n">>)),
    ?assertEqual(ok, erx_media_volume:fsync(Pid)),
    ?assertEqual(ok, erx_media_volume:finish(Pid)),
    {Medium, _, _} = ram_final(Proxy),
    <<_:14/binary, Reserved:16/little, _/binary>> = Medium,
    <<_:(Reserved * ?SECTOR + 2)/binary, Entry1:16/little, _/binary>> = Medium,
    ?assertNotEqual(0, Entry1 band 16#8000),
    ?assert(lists:member({<<"changed.txt">>, <<"hello\n">>}, extracted(Medium))),
    Again = volume(ram(Medium, infinity), Medium),
    ?assertMatch(#{mount := rw}, erx_media_volume:outcome(Again)),
    finish(Again),
    finish(Pid).

%% A finished volume changes nothing more: a forget that reaches it after finish/1
%% leaves its table as the finish left it, so nothing it does can write after the clean bit.
a_finished_volume_ignores_a_forget_test_() ->
    {timeout, 300, fun finished_ignores_forget/0}.

finished_ignores_forget() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, File} = erx_media_volume:create(Pid, Root, <<"kept.txt">>),
    ?assertEqual(ok, erx_media_volume:finish(Pid)),
    Before = sys:get_state(Pid),
    ok = erx_media_volume:forget(Pid, File),
    ?assertEqual(Before, sys:get_state(Pid)),
    finish(Pid).

%% A batch held past half its room costs no more than held/1 counts for it, its heap
%% words and the bytes of its images each at what a collection counts for them
%% (erx_media_medium:memory_costs/0), beyond the batch the creates start from.
%% Creates fill it, since a write's bytes leave the batch when it answers
%% (docs/design-storage.md, "A batch's room"): an item costed below what it holds
%% would let a batch end its volume before it commits (docs/design-drives.md, "Time
%% and memory").
a_held_item_costs_what_the_room_counts_test() ->
    Base = image("fat16.img"),
    Pid = volume(ram(Base, infinity), Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, Dir} = erx_media_volume:mkdir(Pid, Root, <<"held">>),
    #{batch := Before} = sys:get_state(Pid),
    Room = batch_share(),
    Batch = filled(Pid, Dir, 1, erx_fat_dir:held(Before), Room / 2),
    #{heap_word := Word, binary_byte := Byte} = erx_media_medium:memory_costs(),
    Counted = (erts_debug:flat_size(Batch) - erts_debug:flat_size(Before)) * Word
        + (binary_bytes(Batch) - binary_bytes(Before)) * Byte,
    Held = erx_fat_dir:held(Batch) - erx_fat_dir:held(Before),
    ?assert(Counted =< Held, {counted, Counted, Held}),
    finish(Pid).

%% The bytes of the distinct binaries Term holds.
binary_bytes(Term) -> lists:sum([byte_size(B) || B <- lists:usort(binaries(Term, []))]).

binaries(B, Acc) when is_binary(B) -> [B | Acc];
binaries(T, Acc) when is_tuple(T) -> binaries(tuple_to_list(T), Acc);
binaries(M, Acc) when is_map(M) -> binaries(maps:to_list(M), Acc);
binaries([H | T], Acc) -> binaries(T, binaries(H, Acc));
binaries(_Other, Acc) -> Acc.

%% The volume's batch once creates in Dir from the Nth make it hold more than Past,
%% each create adding to the batch the last one left, which held Last.
filled(Pid, Dir, N, Last, Past) ->
    {ok, file, Path} = erx_media_volume:create(Pid, Dir, <<"a long name for a held sector ", (integer_to_binary(N))/binary>>),
    ok = erx_media_volume:forget(Pid, Path),
    #{batch := Batch} = sys:get_state(Pid),
    Held = erx_fat_dir:held(Batch),
    ?assert(Held >= Last, {committed_before, N, Held, Last}),
    case Held > Past of
        true -> Batch;
        false -> filled(Pid, Dir, N + 1, Held, Past)
    end.

%% A batch filled by creates of the longest names until one answers `full`, with a
%% long chain waiting for its release, and then a write of the file protocol's
%% largest count 4 MiB past a file's end, which grows the file in parts: no commit's
%% plan holds more than the batch's share of the memory bound, three eighths, at
%% what a collection counts for what the plan holds live, from ERTS's own figures
%% rather than the volume's (counted/1) (docs/design-drives.md, "Time and memory";
%% docs/design-storage.md, "A batch's room").
a_full_batch_commits_within_its_share_test_() ->
    {timeout, 600, fun() -> full_volume() end}.

full_volume() ->
    Medium = long_file(8, 30_000),
    Pid = volume(ram(Medium, infinity), Medium),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, Dir} = erx_media_volume:mkdir(Pid, Root, <<"held">>),
    {ok, file, Grown} = erx_media_volume:create(Pid, Root, <<"grown">>),
    ok = erx_media_volume:fsync(Pid),
    {ok, file, Long} = erx_media_volume:walk(Pid, Root, <<"LONG.DAT">>),
    Filled = plans_of(Pid, fun() ->
                                   ok = erx_media_volume:remove(Pid, Root, <<"LONG.DAT">>),
                                   ok = erx_media_volume:forget(Pid, Long),
                                   #{batch := B} = sys:get_state(Pid),
                                   created_until_commit(Pid, Dir, 1, erx_fat_dir:held(B))
                           end),
    Run = 65536,
    Gapped = plans_of(Pid, fun() -> {ok, Run} = erx_media_volume:write(Pid, Grown, 4 bsl 20, pattern(Run, 7)) end),
    {ok, Data} = read(Pid, Grown, 4 bsl 20, Run),
    ?assertEqual(pattern(Run, 7), Data),
    Released = [Plan || {_Batch, Plan} <- Filled, lists:keymember(release, 1, Plan)],
    Costs = [counted(Plan) || Plan <- Filled ++ Gapped],
    Share = batch_share(),
    ?assert(Released =/= [] andalso length(Gapped) > 1, {plans, length(Filled), length(Released), length(Gapped)}),
    ?assert(lists:max(Costs) =< Share, {costs, Costs, Share}),
    finish(Pid).

%% Creates of names of 255 characters in Dir from the Nth until one commits, which
%% the batch's measure falling below what the create before it left, Last, shows.
created_until_commit(Pid, Dir, N, Last) ->
    Name = iolist_to_binary(io_lib:format("~255.10.xB", [N])),
    {ok, file, Path} = erx_media_volume:create(Pid, Dir, Name),
    ok = erx_media_volume:forget(Pid, Path),
    #{batch := Batch} = sys:get_state(Pid),
    Held = erx_fat_dir:held(Batch),
    case Held < Last of
        true -> ok;
        false when N < 5000 -> created_until_commit(Pid, Dir, N + 1, Held);
        false -> error({no_commit, N, Held})
    end.

%% Each batch the volume Pid commits while Act runs with its plan, traced as
%% erx_fat_dir:commit/1 takes and returns them.
plans_of(Pid, Act) ->
    1 = erlang:trace_pattern({erx_fat_dir, commit, 1}, [{'_', [], [{return_trace}]}], [global]),
    1 = erlang:trace(Pid, true, [call]),
    Act(),
    Ref = erlang:trace_delivered(Pid),
    receive {trace_delivered, Pid, Ref} -> ok end,
    _ = erlang:trace(Pid, false, [call]),
    _ = erlang:trace_pattern({erx_fat_dir, commit, 1}, false, [global]),
    traced_plans([]).

traced_plans(Acc) ->
    receive
        {trace, _, call, {erx_fat_dir, commit, [Batch]}} -> traced_plans([Batch | Acc]);
        {trace, _, return_from, {erx_fat_dir, commit, 1}, {ok, Plan, _}} -> [Batch | Rest] = Acc, traced_plans([{Batch, Plan} | Rest])
    after 0 -> lists:reverse(Acc)
    end.

%% What a collection counts for a commit's terms live, Batch and the Plan it makes
%% from it, from ERTS's own figures rather than the volume's: the heap words of each
%% as traced, which copies a binary's reference once for each place that holds it,
%% and the bytes of every distinct binary of the two; a heap word at 4 x (1 + phi)
%% words, the young block up to four times what it holds live beside the block a
%% collection copies into a size step above it, and a binary byte at 4/3 x phi, the
%% binary heap's growth over three quarters of what is live; phi the ratio of two of
%% ERTS's heap sizes.
counted({Batch, Plan}) ->
    Sizes = erlang:system_info(heap_sizes),
    Phi = lists:nth(22, Sizes) / lists:nth(21, Sizes),
    Word = 4 * (1 + Phi) * erlang:system_info(wordsize),
    (erts_debug:flat_size(Batch) + erts_debug:flat_size(Plan)) * Word
        + lists:sum([byte_size(B) || B <- lists:usort(binaries({Batch, Plan}, []))]) * 4 / 3 * Phi.

%% The batch's share of the volume's memory bound, three eighths, from the bound its
%% spawn options give it.
batch_share() ->
    {max_heap_size, #{size := Words}} = lists:keyfind(max_heap_size, 1, erx_media_medium:spawn_options()),
    Words * erlang:system_info(wordsize) * 3 / 8.

%% ---------------------------------------------------------------------------
%% Releases without a finish
%% ---------------------------------------------------------------------------

%% A removed file's chain reaches the medium in the batch the volume's own timer
%% commits, with no fsync and no finish: of 200 small files, half are removed by name
%% with no fid on them, and half removed while a walked fid names them, read through
%% that fid before and after the remove, so the removed node holds a chain position,
%% then forgotten. After the last change the batch holds the removals and the timer is
%% armed; once the timer has committed, the batch holds nothing, no removed file is
%% left in the table, and the medium as the volume leaves it, killed without its
%% finish (last_batch/1), holds no lost cluster: erx_fat_check finds the volume dirty
%% and nothing else.
removed_chains_reach_the_medium_without_a_finish_test_() ->
    {timeout, 120, fun released_without_finish/0}.

released_without_finish() ->
    Base = image("fat32.img"),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, dir, Small} = erx_media_volume:mkdir(Pid, Root, <<"small">>),
    {Unheld, Held} = lists:partition(fun(Seed) -> Seed rem 2 =:= 0 end, lists:seq(1, 200)),
    [small_file(Pid, Small, Seed) || Seed <- Unheld ++ Held],
    [removed_by_name(Pid, Small, Seed) || Seed <- Unheld],
    [removed_under_a_fid(Pid, Small, Seed) || Seed <- Held],
    #{timer := Timer, batch := Waiting} = sys:get_state(Pid),
    ?assert(is_reference(Timer) andalso erx_fat_dir:held(Waiting) > 0),
    #{batch := B, nodes := Nodes} = timer_committed(Pid, 200),
    ?assertEqual({0, []}, {erx_fat_dir:held(B), [Path || Path := {removed, _, _} <- Nodes]}),
    exit(Pid, kill),
    receive {'EXIT', Pid, killed} -> ok end,
    {Medium, _, _} = ram_final(Proxy),
    Read = fun(Lba) -> {ok, binary:part(Medium, Lba * ?SECTOR, ?SECTOR)} end,
    ?assertMatch({ok, [dirty], _}, erx_fat_check:check(Read, byte_size(Medium) div ?SECTOR)).

small_file(Pid, Dir, Seed) ->
    {ok, file, F} = erx_media_volume:create(Pid, Dir, integer_to_binary(Seed)),
    {ok, ?SMALL_BYTES} = erx_media_volume:write(Pid, F, 0, pattern(?SMALL_BYTES, Seed)),
    ok = erx_media_volume:forget(Pid, F).

removed_by_name(Pid, Dir, Seed) ->
    ok = erx_media_volume:remove(Pid, Dir, integer_to_binary(Seed)).

removed_under_a_fid(Pid, Dir, Seed) ->
    {ok, file, F} = erx_media_volume:walk(Pid, Dir, integer_to_binary(Seed)),
    ?assertEqual({ok, pattern(?SMALL_BYTES, Seed)}, read(Pid, F, 0, 65536)),
    ok = erx_media_volume:remove(Pid, Dir, integer_to_binary(Seed)),
    ?assertEqual({ok, pattern(?SMALL_BYTES, Seed)}, read(Pid, F, 0, 65536)),
    ok = erx_media_volume:forget(Pid, F).

%% The volume's state once its batch timer has fired and committed, polled every 100 ms
%% at most Rounds times.
timer_committed(Pid, Rounds) ->
    case sys:get_state(Pid) of
        #{timer := none} = State -> State;
        #{} when Rounds > 0 -> timer:sleep(100), timer_committed(Pid, Rounds - 1)
    end.

%% ---------------------------------------------------------------------------
%% The board's workload
%% ---------------------------------------------------------------------------

%% The Pi 4 stick's stickio workload (erxos-history 3492d9b,
%% pi-stick-fat-chain-position-2026-11-28, scripts/sio.erl), as the file server sends
%% it, on a FAT32 volume of 4 KiB clusters, the stick's: large files written in 64 KiB
%% pieces and truncated, random 4 KiB writes, and small one-cluster files created,
%% read back and removed by name with no fid on them, committed in batches. Finished
%% as an eject finishes it, the medium holds no lost cluster: erx_fat_check finds
%% nothing. A cut during the large files, at the first write of the small files and
%% at each write of the last batch leaves what erx_crash_run allows a cut to leave,
%% and a cut in the last batch between its directory sectors and its FAT sectors
%% leaves every chain the batch released lost, each file's one cluster, and no
%% directory entry reaching it.
%% The workload takes about 20 s. It runs in a fun of the generator's own, so eunit
%% prints the generator's name on its line, the case a seeded run names.
the_boards_workload_leaves_no_lost_chain_test_() ->
    {timeout, 300, fun() -> board_workload() end}.

board_workload() ->
    Base = stick(),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    Counts = workload(Pid, Proxy),
    finish(Pid),
    {Medium, Total, _} = ram_final(Proxy),
    ?assertEqual({ok, [], none}, erx_fat_check:check(sector_read(Medium), sectors(Medium))),
    #{small := Small, last_batch := Last} = Counts,
    [_ = lost_after_cut(Base, Cut, any) || Cut <- [Total div 7, Small + 1]],
    Lost = [lost_after_cut(Base, Cut, Counts) || Cut <- lists:seq(Last, Total - 1)],
    ?assert(lists:member(?LAST_REMOVALS, Lost), {lost, Lost}).

%% The count of lost chains on the medium a run of the workload cut after Cut writes
%% leaves, once erx_crash_run has found nothing a cut may not leave; Counts, unless
%% any, the counts the cut run's workload must answer, as the uncut run's did, so a
%% batch timer firing at another point fails here rather than moving the cut.
lost_after_cut(Base, Cut, Counts) ->
    Proxy = ram(Base, Cut),
    Pid = volume(Proxy, Base),
    Answered = try workload(Pid, Proxy) catch error:_Ended -> cut end,
    ?assert(Counts =:= any orelse Answered =:= Counts, {Cut, Answered, Counts}),
    receive {'EXIT', Pid, _} -> ok after 0 -> finish(Pid) end,
    {Medium, Cut, _} = ram_final(Proxy),
    ?assertEqual({Cut, pass}, {Cut, erx_crash_run:fscked(sector_read(Medium), sectors(Medium))}),
    {ok, Findings, _Repair} = erx_fat_check:check(sector_read(Medium), sectors(Medium)),
    length([Head || {lost_chain, Head, 1, _Fate} <- Findings]).

sector_read(Medium) -> fun(Lba) -> {ok, binary:part(Medium, Lba * ?SECTOR, ?SECTOR)} end.

%% A 300 MiB FAT32 volume of 4 KiB clusters, as newfs_msdos lays it out, the least
%% FAT32 takes with them by a margin.
stick() ->
    Sectors = 614400,
    {ok, Layout} = erx_fat_format:layout(#{time => {0, 0}, fat_type => 32, cluster => {b, 4096}}, Sectors),
    Formatted = erx_fat_format:extent(Layout),
    iolist_to_binary([[erx_fat_format:sector(Layout, N) || N <- lists:seq(0, Formatted - 1)],
                      binary:copy(<<0>>, (Sectors - Formatted) * ?SECTOR)]).

%% The workload, sio.erl's phases in order, and the counts of writes the window had
%% applied when the small files' phase began (small) and when the last batch of
%% removals began (last_batch).
workload(Pid, Proxy) ->
    {ok, dir, Root} = erx_media_volume:root(Pid),
    large_files(Pid, Root),
    {_, Small} = counts(Proxy),
    {ok, dir, Dir} = erx_media_volume:mkdir(Pid, Root, <<"small">>),
    small_files(Pid, Dir),
    {_, Last} = counts(Proxy),
    [removed_by_name(Pid, Dir, Seed) || Seed <- lists:seq(?SMALL_FILES - ?LAST_REMOVALS + 1, ?SMALL_FILES)],
    #{small => Small, last_batch => Last}.

%% seq.bin, 64 MiB, and rand.bin, 16 MiB, written in 64 KiB pieces; 1000 random
%% 4 KiB writes into rand.bin, then 200 each followed by an fsync; rand.bin truncated
%% to 8 MiB by its size and seq.bin to nothing by its open, then given 64 KiB.
large_files(Pid, Root) ->
    sequential(Pid, Root, <<"seq.bin">>, 64, 1),
    sequential(Pid, Root, <<"rand.bin">>, 16, 2),
    {ok, file, R} = erx_media_volume:walk(Pid, Root, <<"rand.bin">>),
    Rand = random_writes(Pid, R, 1000, none, rand:seed_s(exsss, 11)),
    ok = erx_media_volume:fsync(Pid),
    _ = random_writes(Pid, R, 200, each, Rand),
    ok = erx_media_volume:truncate(Pid, R, 8 bsl 20),
    ok = erx_media_volume:forget(Pid, R),
    {ok, file, S} = erx_media_volume:create(Pid, Root, <<"seq.bin">>, truncate),
    {ok, 65536} = erx_media_volume:write(Pid, S, 0, piece(3)),
    ok = erx_media_volume:forget(Pid, S),
    ok = erx_media_volume:fsync(Pid).

%% The small files created, each read back through a fid of its own, and all but
%% the last batch's removed by name, with an fsync where the board's 5 s batch timer
%% committed: after every 70 creates (13.5 a second) and once the removals' first
%% timer fired, 5 s into the board's 7.04 s of 200 removals, which leaves
%% ?LAST_REMOVALS to the last batch.
small_files(Pid, Dir) ->
    Seeds = lists:seq(1, ?SMALL_FILES),
    lists:foreach(fun(Seed) -> small_file(Pid, Dir, Seed), synced_every(Pid, 70, Seed) end, Seeds),
    lists:foreach(fun(Seed) ->
                          {ok, file, F} = erx_media_volume:walk(Pid, Dir, integer_to_binary(Seed)),
                          ?assertEqual({ok, pattern(?SMALL_BYTES, Seed)}, read(Pid, F, 0, 65536)),
                          ok = erx_media_volume:forget(Pid, F)
                  end, Seeds),
    [removed_by_name(Pid, Dir, Seed) || Seed <- lists:seq(1, ?SMALL_FILES - ?LAST_REMOVALS)],
    ok = erx_media_volume:fsync(Pid).

synced_every(Pid, N, Seed) when Seed rem N =:= 0 -> ok = erx_media_volume:fsync(Pid);
synced_every(_Pid, _N, _Seed) -> ok.

%% A file of MiB mebibytes written in 64 KiB pieces, then an fsync.
sequential(Pid, Dir, Name, MiB, Seed) ->
    {ok, file, F} = erx_media_volume:create(Pid, Dir, Name, truncate),
    [{ok, 65536} = erx_media_volume:write(Pid, F, I * 65536, piece(Seed * 100000 + I)) || I <- lists:seq(0, MiB * 16 - 1)],
    ok = erx_media_volume:fsync(Pid),
    ok = erx_media_volume:forget(Pid, F).

%% Ops 4 KiB writes at random blocks of rand.bin's 16 MiB, each followed by an fsync
%% (each) or none; the random state after them.
random_writes(_Pid, _F, 0, _Fsync, Rand) -> Rand;
random_writes(Pid, F, Ops, Fsync, Rand) ->
    {Block, Next} = rand:uniform_s(4096, Rand),
    {ok, 4096} = erx_media_volume:write(Pid, F, (Block - 1) * 4096, binary:part(piece(Ops), 0, 4096)),
    Fsync =:= each andalso (ok = erx_media_volume:fsync(Pid)),
    random_writes(Pid, F, Ops - 1, Fsync, Next).

%% 64 KiB of Seed's pattern.
piece(Seed) -> binary:copy(<<Seed:32>>, 16384).

%% ---------------------------------------------------------------------------
%% An ordinary batch within the memory bound
%% ---------------------------------------------------------------------------

%% The FAT interop test's batch (docs/design-drives.md, "Time and memory"): on a
%% 40 MiB FAT32 volume of 512-byte clusters, over 400 changes with no fsync between
%% them, appends, writes into and past a 1.5 MiB file, a shrink, a rename, 100
%% creates and removes and 150 creates in a new directory, all answered by one volume
%% under its own memory bound, and the files read back after its finish.
an_ordinary_batch_stays_within_the_memory_bound_test_() ->
    {timeout, 600, fun ordinary_batch/0}.

ordinary_batch() ->
    Base = small_clusters(81920),
    Proxy = ram(Base, infinity),
    Pid = volume(Proxy, Base),
    {ok, dir, Root} = erx_media_volume:root(Pid),
    {ok, file, Big} = erx_media_volume:create(Pid, Root, <<"big.bin">>),
    [{ok, 65536} = erx_media_volume:write(Pid, Big, I * 65536, pattern(65536, I)) || I <- lists:seq(0, 23)],
    ok = erx_media_volume:fsync(Pid),
    {ok, file, Log} = erx_media_volume:create(Pid, Root, <<"log.txt">>),
    [{ok, 1000, _} = erx_media_volume:append(Pid, Log, pattern(1000, I)) || I <- lists:seq(1, 72)],
    {ok, 4096} = erx_media_volume:write(Pid, Big, 100000, pattern(4096, 3)),
    {ok, 65536} = erx_media_volume:write(Pid, Big, 1700000, pattern(65536, 4)),
    ok = erx_media_volume:truncate(Pid, Log, 30000),
    ok = erx_media_volume:rename(Pid, Root, <<"log.txt">>, Root, <<"renamed log.txt">>),
    Name = fun(N) -> <<"a file of the batch number ", (integer_to_binary(N))/binary, ".txt">> end,
    Made = fun(Dir, N) -> {ok, file, Path} = erx_media_volume:create(Pid, Dir, Name(N)),
                          ok = erx_media_volume:forget(Pid, Path) end,
    [Made(Root, N) || N <- lists:seq(1, 100)],
    [ok = erx_media_volume:remove(Pid, Root, Name(N)) || N <- lists:seq(1, 100)],
    {ok, dir, Many} = erx_media_volume:mkdir(Pid, Root, <<"many">>),
    [Made(Many, N) || N <- lists:seq(1, 150)],
    ?assert(is_process_alive(Pid)),
    ok = erx_media_volume:fsync(Pid),
    finish(Pid),
    {Final, _, _} = ram_final(Proxy),
    Again = volume(ram(Final, infinity), Final),
    {ok, dir, Root2} = erx_media_volume:root(Again),
    {ok, file, Renamed} = erx_media_volume:walk(Again, Root2, <<"renamed log.txt">>),
    Logged = binary:part(iolist_to_binary([pattern(1000, I) || I <- lists:seq(1, 72)]), 0, 30000),
    ?assertEqual({ok, Logged}, read(Again, Renamed, 0, 30000)),
    {ok, file, Big2} = erx_media_volume:walk(Again, Root2, <<"big.bin">>),
    ?assertEqual({ok, pattern(65536, 4)}, read(Again, Big2, 1700000, 65536)),
    finish(Again).
