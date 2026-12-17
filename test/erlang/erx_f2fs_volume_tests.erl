%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The read-only F2FS volume, erx_f2fs_volume, through its erx_fs callback
%% module erx_f2fs (docs/design-f2fs.md, "One process owns a volume" and
%% "The interface"), over a real erx_blk_window bound to a block device of
%% this module that serves an image from memory: every corpus image that
%% mounts lists through the callbacks as it lists through erx_f2fs_core read
%% straight from the image, names, sizes, modes, links, the first MiB of
%% each file's contents and
%% symlink targets; each callback's refusal; erofs for every mutation; the
%% mount's refusals; the cache's bound over a whole tree's reads; and, read-write,
%% the unmount and freezing checkpoints, UMOUNT and the node summaries in
%% the pack, and a frozen volume's erofs.
%% oracle_images/1 gives the F2FS oracle guest's test
%% (test/host/f2fs_oracle_guest_test.rb) the corpus images, and
%% oracle_verdicts/1 judges Linux's observation of each against erXos's by
%% erx_f2fs_corpus:verdict/2; oracle_compare/1 compares Linux's listing of
%% each image erXos wrote with erXos's through erx_f2fs_corpus:compared/2.

-module(erx_f2fs_volume_tests).

-export([oracle_images/1, oracle_written/1, oracle_compare/1, oracle_verdicts/1, oracle_churn_seed/1,
         oracle_churn_facts/1, oracle_chain_refused/1, oracle_corpus/1, oracle_semantics/1, oracle_cuts/1]).
%% A volume on a fresh medium, its reader and its checkpoint version, for
%% the interpreter's volume backend (erx_f2fs_backend_volume).
-export([fresh/0, fresh/1, start_on/2, root_of/1, stop/1, volume_reader/1, volume_reader/2, version/1]).
%% A file made on a volume, a setattr and a file's contents, for the
%% data share's cases (erx_f2fs_data_cache_tests).
-export([file/3, set_attrs/3, contents/2]).
%% A volume over a device that answers as told from the start, and the
%% format's plan, for the power-cut harness (erx_f2fs_harness).
-export([start_on/3, format_plan/1]).
%% A medium's blocks, writes landed on it and its mount, for the power-cut
%% harness (erx_f2fs_harness).
-export([block/2, landed/2, mount_of/1]).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-include_lib("kernel/include/file.hrl").

-define(BLOCK, 4096).
%% The most needs a step of these tests answers in (erx_f2fs_cached): a reap
%% step frees up to 64 nodes, each read through its NAT entry apart.
-define(ROUNDS, 256).
-define(SECTOR, 512).
-define(ALLOWANCE, (1 bsl 30)).
%% The metadata cache's shares the storage domain starts its volume with.
-define(SHARES, #{metadata => ?ERX_F2FS_CACHE_METADATA_BYTES, data => ?ERX_F2FS_CACHE_DATA_BYTES,
                  dirty => ?ERX_F2FS_DIRTY_BYTES}).
%% The shares with a dirty state's share the 512-block charge reaches first.
-define(CHARGE_FIRST, #{metadata => ?ERX_F2FS_CACHE_METADATA_BYTES, data => ?ERX_F2FS_CACHE_DATA_BYTES,
                       dirty => 8 bsl 20}).
%% Shares that keep no data block past its step, as a volume whose data share has
%% evicted every block finds it.
-define(NO_DATA_SHARE, #{metadata => ?ERX_F2FS_CACHE_METADATA_BYTES, data => 0, dirty => ?ERX_F2FS_DIRTY_BYTES}).
%% The chunk a reader folds a file in, and the bytes of each file it folds.
-define(CHUNK, 65536).
-define(FOLD_BYTES, (1 bsl 20)).
-define(TYPE_MASK, 8#170000).
%% The checkpoint timer's period in the timer's cases, and in every other
%% read-write case one longer than any case runs, in milliseconds.
-define(TEST_PERIOD, 50).
-define(LONG_PERIOD, (24 * 3600 * 1000)).

%%% The device and the window

%% A block device for erx_blk_window over Image: it answers {read, Sector,
%% Count, Accepted}, ignoring the acceptance time erx_blk stamps, with the
%% image's bytes, einval for more than MaxSectors, as a transport refuses a
%% request longer than it carries, or eio once told to fail, and counts the
%% reads of each block it served. Its bytes are a copy, as a device's are its
%% own, so the volume holds what it read and not the whole image each answer is
%% part of.
device(Image, MaxSectors) ->
    spawn_link(fun() -> device_loop(Image, MaxSectors, false, #{}) end).

device_loop(Image, MaxSectors, Failing, Served) ->
    receive
        {'$gen_call', From, {read, current, _Sector, Count, _Accepted}} when Count > MaxSectors ->
            gen_server:reply(From, {error, einval}),
            device_loop(Image, MaxSectors, Failing, Served);
        {'$gen_call', From, {read, current, _Sector, _Count, _Accepted}} when Failing ->
            gen_server:reply(From, {error, eio}),
            device_loop(Image, MaxSectors, Failing, Served);
        {'$gen_call', From, {read, current, Sector, Count, _Accepted}} ->
            gen_server:reply(From, {ok, binary:copy(binary:part(Image, Sector * ?SECTOR, Count * ?SECTOR))}),
            Blocks = lists:seq(Sector * ?SECTOR div ?BLOCK, ((Sector + Count) * ?SECTOR - 1) div ?BLOCK),
            device_loop(Image, MaxSectors, Failing,
                        lists:foldl(fun(B, S) -> S#{B => maps:get(B, S, 0) + 1} end, Served, Blocks));
        {'$gen_call', From, served} ->
            gen_server:reply(From, Served),
            device_loop(Image, MaxSectors, Failing, Served);
        {'$gen_call', From, {failing, Failing1}} ->
            gen_server:reply(From, ok),
            device_loop(Image, MaxSectors, Failing1, Served)
    end.

%% A volume over Image through a window of MaxSectors a request: the
%% volume's start answer and the device; start/4 asks for a mount in Mode.
start(Image, MaxSectors, Allowance) -> start(Image, MaxSectors, Allowance, read_only).

start(Image, MaxSectors, Allowance, Mode) ->
    ok = erx_fs_version:init(),
    Device = device(Image, MaxSectors),
    {ok, Window} = erx_blk_window:start_link({data, 0, byte_size(Image) div ?SECTOR}, Device,
                                             {MaxSectors, own_domain}),
    {erx_f2fs_volume:start_link(Window, #{shares => ?SHARES, allowance => Allowance, mode => Mode}), Device}.

start(Image) ->
    {{ok, Volume}, Device} = start(Image, 64, ?ALLOWANCE),
    {Volume, Device}.

image(Partition, Blocks) ->
    << <<(maps:get(A, Blocks, <<0:(?BLOCK * 8)>>))/binary>> || A <- lists:seq(0, Partition - 1) >>.

corpus_images() -> [Image || {_Name, Image} <- corpus()].

%% Each corpus image by its deps.lock id, and the cleared Fuchsia image.
corpus() ->
    [{Id, corpus_image(Pin)} || #{id := Id} = Pin <- erx_f2fs_corpus:pins(os:getenv("ERX_DEPS_LOCK"))]
        ++ [{"f2fs-fuchsia-cleared", erx_f2fs_mount_tests:cleared_fuchsia()}].

corpus_image(Pin) ->
    {ok, Image} = erx_f2fs_corpus:image(Pin, erx_f2fs_corpus:fetched(os:getenv("ERX_F2FS_CORPUS"), Pin)),
    Image.

%% Each corpus image as a read of it, in corpus/0's order. A test that
%% needs only the first image fit for it reads only the images up to that
%% one: each read hashes a whole image, and such tests must stay inside
%% EUnit's five seconds on a slow host.
corpus_reads() ->
    [fun() -> corpus_image(Pin) end || Pin <- erx_f2fs_corpus:pins(os:getenv("ERX_DEPS_LOCK"))]
        ++ [fun erx_f2fs_mount_tests:cleared_fuchsia/0].

%% The first corpus image that mounts, with its mount.
first_mounted() -> first_mounted(corpus_reads()).

first_mounted([Read | Rest]) ->
    Image = Read(),
    case mounted(Image) of
        {ok, Mounted} -> {Image, Mounted};
        _ -> first_mounted(Rest)
    end.

%% The image's mount straight from its bytes, as erx_f2fs_core's reader
%% below reads it.
mounted(Image) ->
    erx_f2fs_cached:mounted(fun(Blocks) -> erx_f2fs_mount:mount(byte_size(Image) div ?BLOCK, ?ALLOWANCE, Blocks) end,
                            image(Image), ?ROUNDS).

%% Step's answer over a fresh cache of Of's kinds, each need read from Image.
direct(Image, Of, Step) -> erx_f2fs_cached:answered(Of, Step, image(Image), ?ROUNDS).

image(Image) -> fun(Addresses) -> #{A => binary:part(Image, A * ?BLOCK, ?BLOCK) || A <- Addresses} end.

%%% Two readers of erx_f2fs_listing

kind(Mode) ->
    case Mode band ?TYPE_MASK of
        8#040000 -> directory;
        8#100000 -> regular;
        8#120000 -> symlink;
        8#020000 -> character;
        8#060000 -> block;
        8#010000 -> fifo;
        8#140000 -> socket
    end.

%% A path's node, each path resolved once, from its parent's: Child(Node,
%% Name) answers {ok, ChildNode} or an error, and Memo, an ETS table,
%% keeps what every path resolved to.
resolved(Memo, Root, Child, Path) ->
    case ets:lookup(Memo, Path) of
        [{Path, Resolved}] ->
            Resolved;
        [] ->
            Resolved = case Path of
                           [] -> {ok, Root};
                           _ -> maybe
                                    {ok, Parent} ?= resolved(Memo, Root, Child, lists:droplast(Path)),
                                    Child(Parent, lists:last(Path))
                                end
                       end,
            ets:insert(Memo, {Path, Resolved}),
            Resolved
    end.

%% The bytes of Size from Offset that a reader's fold covers, chunk by
%% chunk: its first Limit.
chunks(Size, Limit) -> [{At, min(?CHUNK, Limit - At)} || At <- lists:seq(0, min(Size, Limit) - 1, ?CHUNK)].

%% The tree through erx_f2fs's callbacks, each file's bytes folded up to
%% its first ?FOLD_BYTES, or its first FoldBytes.
volume_reader(Volume) -> volume_reader(Volume, ?FOLD_BYTES).

volume_reader(Volume, FoldBytes) ->
    {ok, <<"data">>, Root, _Qid} = erx_f2fs_calls:root(Volume),
    Memo = ets:new(volume_paths, [set, private]),
    Child = fun(Node, Name) ->
                    case erx_f2fs_calls:walk(Node, Name, Volume) of
                        {ok, ChildNode, _} -> {ok, ChildNode};
                        Error -> Error
                    end
            end,
    On = fun(Path, Then) ->
                 maybe
                     {ok, Node} ?= resolved(Memo, Root, Child, Path),
                     Then(Node)
                 end
         end,
    #{list => fun(Path) -> On(Path, fun(Node) -> listed(Volume, Node) end) end,
      stat => fun(Path) ->
                      On(Path, fun(Node) ->
                                       case erx_f2fs_calls:getattr(Node, Volume) of
                                           {ok, #{mode := Mode, nlink := Links, size := Size,
                                                  qid := {_, _, QidPath}}} ->
                                               {ok, #{kind => kind(Mode), mode => Mode band 8#7777,
                                                      links => Links, inode => QidPath band 16#ffffffff,
                                                      size => Size}};
                                           Error -> Error
                                       end
                               end)
              end,
      sha256 => fun(Path) ->
                        On(Path, fun(Node) ->
                                         erx_f2fs_listing:sha256_of(fun(Fun, Acc) -> folded(Volume, Node, FoldBytes, Fun, Acc) end)
                                 end)
                end,
      read_link => fun(Path) -> On(Path, fun(Node) -> erx_f2fs_calls:readlink(Node, Volume) end) end}.

%% Every name of directory Node, "." and ".." left out, a readdir of at
%% most 7 entries at a time, so listings take several calls; each entry's
%% offset is past the one before it.
listed(Volume, Node) ->
    {ok, Handle} = erx_f2fs_calls:open(Node, 0, Volume),
    listed(Volume, Handle, 0, []).

listed(Volume, Handle, Offset, Names) ->
    case erx_f2fs_calls:readdir(Handle, Offset, 7, Volume) of
        {ok, []} ->
            {ok, [Name || Name <- lists:reverse(Names), Name =/= <<".">>, Name =/= <<"..">>]};
        {ok, Entries} ->
            Offsets = [At || {_, At, _, _} <- Entries],
            ?assert(hd(Offsets) > Offset andalso Offsets =:= lists:usort(Offsets)),
            listed(Volume, Handle, lists:last(Offsets),
                   lists:reverse([Name || {_, _, _, Name} <- Entries], Names));
        Error ->
            Error
    end.

%% Fun folded over the file's first FoldBytes, read through the volume
%% until it answers no bytes or the bound; the handle is clunked after.
folded(Volume, Node, FoldBytes, Fun, Acc) ->
    maybe
        {ok, Handle} ?= erx_f2fs_calls:open(Node, 0, Volume),
        Folded = folded(Volume, Handle, 0, FoldBytes, Fun, Acc),
        ok = erx_f2fs_calls:clunk(Handle, Volume),
        Folded
    end.

folded(_Volume, _Handle, Offset, FoldBytes, _Fun, Acc) when Offset >= FoldBytes ->
    {ok, Acc};
folded(Volume, Handle, Offset, FoldBytes, Fun, Acc) ->
    case erx_f2fs_calls:read(Handle, Offset, min(?CHUNK, FoldBytes - Offset), Volume) of
        {ok, <<>>} -> {ok, Acc};
        {ok, Bytes} -> folded(Volume, Handle, Offset + byte_size(Bytes), FoldBytes, Fun, Fun(Bytes, Acc));
        Error -> Error
    end.

%% The tree through erx_f2fs_core alone, every block read straight from
%% Image: no window, no cache and no volume process. A check of the medium
%% that fails answers the core's failure, the structure and the rule it
%% broke, where the volume answers eio, so a comparison can tell which
%% rule refused an entry (an encrypted directory's names among them). Its
%% fold covers a file's first ?FOLD_BYTES, or its first FoldBytes.
core_reader(Image, Volume) -> core_reader(Image, Volume, ?FOLD_BYTES).

core_reader(Image, #{superblock := #{root_ino := Root}} = Volume, FoldBytes) ->
    Run = fun(Step) -> direct(Image, Volume, Step) end,
    Inode = fun(Nid) -> Run(fun(Blocks) -> erx_f2fs_core:inode(Volume, Nid, Blocks) end) end,
    Memo = ets:new(core_paths, [set, private]),
    Child = fun(Nid, Name) ->
                    {ok, Dir} = Inode(Nid),
                    case Run(fun(B) -> erx_f2fs_core:lookup(Volume, Dir, Name, B) end) of
                        {ok, #{ino := ChildNid}} -> {ok, ChildNid};
                        {ok, none} -> {error, enoent};
                        Error -> Error
                    end
            end,
    On = fun(Path, Then) ->
                 maybe
                     {ok, Nid} ?= resolved(Memo, Root, Child, Path),
                     {ok, Node} ?= Inode(Nid),
                     Then(Nid, Node)
                 end
         end,
    #{list => fun(Path) -> On(Path, fun(_Nid, Dir) -> core_listed(Run, Volume, Dir, 0, []) end) end,
      stat => fun(Path) ->
                      On(Path, fun(Nid, #{i_mode := Mode, i_links := Links, i_size := Size}) ->
                                       {ok, #{kind => kind(Mode), mode => Mode band 8#7777, links => Links,
                                              inode => Nid, size => Size}}
                               end)
              end,
      sha256 => fun(Path) ->
                        On(Path, fun(_Nid, #{i_size := Size} = File) ->
                                         Read = [Run(fun(B) -> erx_f2fs_core:read(Volume, File, At, Count, B) end)
                                                 || {At, Count} <- chunks(Size, FoldBytes)],
                                         erx_f2fs_listing:sha256_of(
                                           fun(Fun, Acc) ->
                                                   {ok, lists:foldl(fun({ok, Bytes}, A) -> Fun(Bytes, A) end, Acc, Read)}
                                           end)
                                 end)
                end,
      read_link => fun(Path) ->
                           On(Path, fun(_Nid, Link) -> Run(fun(B) -> erx_f2fs_core:symlink(Volume, Link, B) end) end)
                   end}.

core_listed(Run, Volume, Dir, Position, Names) ->
    case Run(fun(B) -> erx_f2fs_core:readdir(Volume, Dir, Position, B) end) of
        {ok, {Entries, Next}} ->
            Names1 = Names ++ [Name || #{name := Name} <- Entries, Name =/= <<".">>, Name =/= <<"..">>],
            case Next of
                done -> {ok, Names1};
                _ -> core_listed(Run, Volume, Dir, Next, Names1)
            end;
        Error ->
            Error
    end.

%%% The tree

%% Every corpus image that mounts lists through the volume as through the
%% core read straight from the image; the listings hold every name the
%% core tests count, and the cache's charge stays within its two shares
%% though the largest tree's reads cover more bytes than one holds. Each reader
%% resolves a path once, from its parent's, and folds a file's first MiB.
corpus_trees_list_through_the_volume_as_through_the_core_test_() ->
    {timeout, 300,
     fun() ->
             Results = [tree(Image) || Image <- corpus_images()],
             Mounted = [R || R <- Results, R =/= unmounted],
             ?assert(length(Mounted) >= 2),
             ?assert(lists:sum([Names || #{names := Names} <- Mounted]) > 2000),
             ?assert(lists:any(fun(#{read := Read, limit := Limit}) -> Read > Limit end, Mounted)),
             ?assert(lists:all(fun(#{cache := Cache, limit := Limit}) -> Cache =< 2 * Limit end, Mounted))
     end}.

tree(Image) ->
    case mounted(Image) of
        {ok, Mounted} ->
            {Volume, Device} = start(Image),
            %% The volume answers eio where the core names the rule a read broke.
            Expected = [{Path, case Entry of {error, _} -> {error, eio}; _ -> Entry end}
                        || {Path, Entry} <- erx_f2fs_listing:of_tree(core_reader(Image, Mounted))],
            Got = erx_f2fs_listing:of_tree(volume_reader(Volume)),
            ?assertEqual([], erx_f2fs_listing:diff(Expected, Got)),
            ?assertEqual(length(Expected), length(Got)),
            %% The cache's tables are the volume process's own, so it weighs them.
            #{charge := Charge} = erx_f2fs_calls:replace_state(Volume, fun(#{cache := Cache} = S) ->
                                                                    S#{charge => erx_blk_cache:charge(Cache)}
                                                            end),
            Served = gen_server:call(Device, served),
            stop(Volume),
            #{names => length(Got), read => map_size(Served) * ?BLOCK, cache => Charge, limit => ?ERX_F2FS_CACHE_METADATA_BYTES};
        {error, _} ->
            unmounted
    end.

stop(Volume) ->
    unlink(Volume),
    exit(Volume, kill).

%% A volume started over a recording device and stopped with it leaves no
%% process behind: a window left running per volume takes the power-cut
%% harness's host runs past the process limit.
a_stopped_volume_leaves_no_process_test() ->
    Medium = fresh(),
    Cycle = fun() ->
                    {Volume, Device} = start_on(Medium, read_only),
                    stop(Volume),
                    unlink(Device),
                    exit(Device, kill)
            end,
    Cycle(),
    Settled = fun() -> timer:sleep(200), erlang:system_info(process_count) end,
    Before = Settled(),
    lists:foreach(fun(_) -> Cycle() end, lists:seq(1, 20)),
    ?assert(Settled() < Before + 5).

%%% Refusals

%% The first corpus image that mounts, its volume and device, and a path of
%% each kind its tree holds.
some_tree() ->
    {Image, Mounted} = first_mounted(),
    Listing = erx_f2fs_listing:of_tree(core_reader(Image, Mounted)),
    Of = fun(Kind) -> hd([Path || {Path, #{kind := K}} <- Listing, K =:= Kind, Path =/= []]) end,
    {Volume, Device} = start(Image),
    {Volume, Device, Mounted, #{file => Of(regular), dir => Of(directory), symlink => Of(symlink)}}.

node(Volume, Path) ->
    {ok, <<"data">>, Root, _} = erx_f2fs_calls:root(Volume),
    lists:foldl(fun(Name, Node) -> {ok, Child, _} = erx_f2fs_calls:walk(Node, Name, Volume), Child end, Root, Path).

%% A window whose `info` names max_sectors as no integer, as a buggy serving domain's
%% might, is refused einval at the mount rather than crashing it.
a_window_naming_no_integer_max_sectors_is_refused_test() ->
    [begin
         Window = spawn(fun() ->
                                receive {'$gen_call', From, info} ->
                                        gen:reply(From, {ok, #{role => drive, sectors => 4096, max_sectors => Max}})
                                end
                        end),
         ?assertEqual({error, einval}, erx_f2fs_volume:start_link(Window, #{shares => ?SHARES, allowance => ?ALLOWANCE}))
     end || Max <- [many, 128.0]].

each_callback_refuses_what_it_cannot_do_test() ->
    {Volume, _Device, #{superblock := Super, checkpoint := Header}, Paths} = some_tree(),
    {ok, _, Root, {?ERX_P9_QTDIR, _, _}} = erx_f2fs_calls:root(Volume),
    File = node(Volume, maps:get(file, Paths)),
    Dir = node(Volume, maps:get(dir, Paths)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:walk(Root, <<"no such name here">>, Volume)),
    ?assertEqual({error, enotdir}, erx_f2fs_calls:walk(File, <<"x">>, Volume)),
    [?assertEqual({error, einval}, erx_f2fs_calls:walk(Root, Name, Volume))
     || Name <- [<<>>, <<".">>, <<"..">>, <<"a/b">>, <<"a", 0>>]],
    ?assertEqual({error, enametoolong}, erx_f2fs_calls:walk(Root, binary:copy(<<"n">>, 256), Volume)),
    {ok, FileHandle} = erx_f2fs_calls:open(File, 0, Volume),
    {ok, DirHandle} = erx_f2fs_calls:open(Dir, 0, Volume),
    ?assertEqual({error, enotdir}, erx_f2fs_calls:readdir(FileHandle, 0, 16, Volume)),
    ?assertEqual({error, eisdir}, erx_f2fs_calls:read(DirHandle, 0, 16, Volume)),
    %% A directory opened for writing answers eisdir, before erofs; a
    %% symlink is never opened, as the server follows none.
    ?assertEqual({error, eisdir}, erx_f2fs_calls:open(Dir, ?ERX_P9_O_WRONLY, Volume)),
    ?assertEqual({error, eloop}, erx_f2fs_calls:open(node(Volume, maps:get(symlink, Paths)), 0, Volume)),
    ?assertEqual({error, einval}, erx_f2fs_calls:readlink(File, Volume)),
    %% "." is the directory itself, ".." its parent, at positions 0 and 1.
    {ok, [{DotQid, 1, ?ERX_P9_DT_DIR, <<".">>}, {_, 2, ?ERX_P9_DT_DIR, <<"..">>} | _]} =
        erx_f2fs_calls:readdir(DirHandle, 0, 256, Volume),
    {ok, #{qid := DotQid}} = erx_f2fs_calls:getattr(Dir, Volume),
    {ok, #{type := ?ERX_P9_MAGIC_F2FS, bsize := ?BLOCK, blocks := Blocks, bfree := Free,
           namelen := 255}} = erx_f2fs_calls:statfs(Volume),
    ?assertEqual({maps:get(user_block_count, Header),
                  maps:get(user_block_count, Header) - maps:get(valid_block_count, Header)},
                 {Blocks, Free}),
    ?assert(erx_f2fs_codec:nat_capacity(Super) > 0),
    stop(Volume).

%% A read-only volume answers every mutation erofs, an open for writing or
%% truncation among them; xattr is enotsup; fsync and clunk have nothing
%% to do.
every_mutation_answers_erofs_test() ->
    {Volume, _Device, _Mounted, Paths} = some_tree(),
    {ok, _, Root, _} = erx_f2fs_calls:root(Volume),
    File = node(Volume, maps:get(file, Paths)),
    [?assertEqual({error, erofs}, erx_f2fs_calls:open(File, Flags, Volume))
     || Flags <- [?ERX_P9_O_WRONLY, ?ERX_P9_O_RDWR, ?ERX_P9_O_TRUNC]],
    {ok, Handle} = erx_f2fs_calls:open(File, 0, Volume),
    ?assertEqual([{error, erofs} || _ <- lists:seq(1, 8)],
                 [erx_f2fs_calls:write(Handle, 0, <<"x">>, Volume),
                  erx_f2fs_calls:make(Root, <<"new">>, {file, 8#644, 0}, Volume),
                  erx_f2fs_calls:make(Root, <<"new">>, {directory, 8#755, self()}, Volume),
                  erx_f2fs_calls:make(Root, <<"new">>, {symlink, <<"t">>}, Volume),
                  set_attrs({open, Handle}, #{mode => 8#644}, Volume),
                  set_attrs({node, File}, #{mode => 8#644}, Volume),
                  erx_f2fs_calls:unlink(Root, lists:last(maps:get(file, Paths)), file, Volume),
                  erx_f2fs_calls:rename(Root, <<"a">>, Root, <<"b">>, Volume)]),
    ?assertEqual({error, enotsup}, erx_f2fs_calls:xattr(File, list, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:clunk(Handle, Volume)),
    stop(Volume).

%% A block the window cannot read answers eio and the volume goes on: what
%% the cache holds still reads, and once the device reads again so does
%% the rest.
a_failed_read_answers_eio_test() ->
    {Volume, Device, _Mounted, Paths} = some_tree(),
    {ok, _, Root, _} = erx_f2fs_calls:root(Volume),
    ok = gen_server:call(Device, {failing, true}),
    ?assertEqual({error, eio}, erx_f2fs_calls:walk(Root, hd(maps:get(file, Paths)), Volume)),
    ?assertMatch({ok, _, Root, _}, erx_f2fs_calls:root(Volume)),
    ok = gen_server:call(Device, {failing, false}),
    ?assertMatch({ok, _, _}, erx_f2fs_calls:walk(Root, hd(maps:get(file, Paths)), Volume)),
    stop(Volume).

%% A window that ends while the volume is idle ends the volume, so an fsync
%% with nothing to commit, which would not reach the window, answers eio
%% rather than ok over a medium the volume can no longer write.
an_ended_window_ends_the_volume_test() ->
    {Volume, Device} = start_on(fresh(), read_write),
    unlink(Volume),
    Ended = monitor(process, Volume),
    {ok, Handle} = erx_f2fs_calls:open(root_of(Volume), 0, Volume),
    %% The device's links are the caller's and the window's, which window_on moved to it.
    {links, Links} = process_info(Device, links),
    [Window] = Links -- [self()],
    unlink(Device),
    exit(Window, kill),
    receive {'DOWN', Ended, process, Volume, _} -> ok after 2000 -> error(volume_outlived_its_window) end,
    ?assertEqual({error, eio}, erx_f2fs_calls:fsync(Handle, Volume)),
    exit(Device, kill).

%%% Requests over the core's fixtures

%% The node of inode Ino on a view, as a walk answers it.
at({Volume, Blocks}, Ino) ->
    {ok, Inode} = erx_f2fs_cached:answered(Volume, fun(Given) -> erx_f2fs_core:inode(Volume, Ino, Given) end, Blocks, ?ROUNDS),
    erx_f2fs_core:file_ref(Inode).

%% A handle on inode Ino of View, as an open with Flags answers it.
opened(View, Ino, Flags) ->
    {ok, Handle} = requested(View, {open, at(View, Ino), Flags}),
    Handle.

%% Request through erx_f2fs_request's moves over the fixture {Volume,
%% Blocks}, each step's needs answered from Blocks, every file at version
%% 1: the reply, or {failed, Nid, Failure}.
requested({Volume, Blocks}, Request) ->
    Reader = erx_f2fs_request:reader(Volume, fun(_Nid) -> 1 end),
    moved(erx_f2fs_request:start(Request, Reader), Reader, erx_f2fs_cached:cache(Volume), Blocks).

%% Each step over one cache, as the volume runs a request's steps.
moved({then, Step}, Reader, Cache, Blocks) ->
    moved(erx_f2fs_cached:over(Cache, fun(Given) -> Step(Reader, Given) end, Blocks, ?ROUNDS), Reader, Cache, Blocks);
moved({reply, Reply}, _Reader, _Cache, _Blocks) ->
    Reply;
moved({failed, _Nid, _Failure} = Failed, _Reader, _Cache, _Blocks) ->
    Failed;
moved(Move, _Reader, _Cache, _Blocks) ->
    {move, Move}.

%% A read of a core step's value over Blocks, a medium's, the cache made
%% from the kinds of Of, a mounted volume.
reader(Of, Blocks) -> fun(Call) -> {ok, Value} = erx_f2fs_cached:answered(Of, Call, Blocks, ?ROUNDS), Value end.

%% A directory held in nodes lists through the request's core calls, the
%% calls that find nothing read on past: every entry once, each with its
%% inode's qid and the offset past its slot, "." the directory's own
%% though its slot names the root, as ".." does; a maximum cuts the
%% listing where the next request resumes.
a_readdir_reads_on_through_the_core_calls_test() ->
    {Ino, Dir} = erx_f2fs_core_tests:fixture_node_directory(0),
    {Ino, Named} = erx_f2fs_core_tests:fixture_node_directory(Ino),
    {ok, Entries} = requested(Named, {readdir, opened(Named, Ino, 0), 0, 256}),
    ?assertEqual([<<".">>, <<"..">> | [<<"n", D>> || D <- "01234"]], [Name || {_, _, _, Name} <- Entries]),
    {ok, #{qid := Qid}} = requested(Named, {getattr, at(Named, Ino)}),
    {ok, #{qid := RootQid}} = requested(Named, {getattr, at(Named, ?ERX_F2FS_ROOT_INO)}),
    ?assertNotEqual(Qid, RootQid),
    ?assertEqual([{Qid, 1}, {RootQid, 2}, {Qid, 3}], [{Q, At} || {Q, At, _, _} <- lists:sublist(Entries, 3)]),
    ?assertEqual([Qid], lists:usort([Q || {Q, _, _, _} <- lists:nthtail(2, Entries)])),
    ?assertEqual({ok, lists:sublist(Entries, 2)}, requested(Named, {readdir, opened(Named, Ino, 0), 0, 2})),
    ?assertEqual({ok, lists:nthtail(2, Entries)}, requested(Named, {readdir, opened(Named, Ino, 0), 2, 256})),
    %% An entry whose inode fails its check fails the readdir, naming that
    %% inode's nid, not the directory's.
    ?assertMatch({failed, 0, _}, requested(Dir, {readdir, opened(Dir, Ino, 0), 0, 256})).

%% A directory's core calls are bounded by its i_blocks: one whose 1,018
%% slots each name an empty dentry block of its own lists, reading on past
%% every call that finds nothing, while its i_blocks counts each slot, and
%% fails once it claims only three blocks.
a_readdir_is_bounded_by_the_blocks_its_directory_holds_test() ->
    {Ino, Honest} = erx_f2fs_core_tests:fixture_repeating_directory(1020),
    ?assertEqual({ok, []}, requested(Honest, {readdir, opened(Honest, Ino, 0), 0, 256})),
    {Ino, Claimed} = erx_f2fs_core_tests:fixture_repeating_directory(3),
    ?assertEqual({failed, Ino, {dir, blocks}}, requested(Claimed, {readdir, opened(Claimed, Ino, 0), 0, 256})).

%%% The mount

%%% Replay (docs/design-f2fs.md, "Replay")

%% A read-write mount replays the records erXos's writer leaves after its
%% checkpoint: a's two records and b's one, b's block under an indirect
%% node the replay makes, each data block kept where the record wrote it;
%% the mount checkpoint commits them, so the next mount walks no chain and
%% finds the same files, as a read-only mount of it does.
a_read_write_mount_replays_records_test() ->
    {Partition, Medium, _Chain} = erx_f2fs_mount_tests:chained_volume(erx_f2fs_mount_tests:file_records()),
    [{_, A0}, {B, B1}, {_, A0b}] = [hd(Blocks) || {_Name, Blocks} <- erx_f2fs_mount_tests:file_records()],
    {_, [_, {A3, A3Bytes}]} = lists:last(erx_f2fs_mount_tests:file_records()),
    ?assertNotEqual(A0, A0b),
    Expected = #{<<"a">> => <<A0b/binary, 0:((A3 - 1) * ?BLOCK * 8), A3Bytes/binary>>,
                 <<"b">> => <<0:(B * ?BLOCK * 8), B1/binary>>},
    {Volume, Device} = start_on({Partition, Medium}, read_write),
    ?assertEqual(Expected, #{Name => file_bytes(Volume, Name) || Name <- [<<"a">>, <<"b">>]}),
    stop(Volume),
    {{Partition, Committed}, _Journal} = gen_server:call(Device, journal),
    ?assertMatch({ok, #{chain := []}}, erx_f2fs_mount_tests:chain_mounted(Partition, Committed)),
    ?assertEqual(maps:get(<<"a">>, Expected), file_on({Partition, Committed}, [<<"a">>])),
    {Again, _} = start_on({Partition, Committed}, read_write),
    ?assertEqual(maps:get(<<"b">>, Expected), file_bytes(Again, <<"b">>)),
    stop(Again).

%% A record whose data blocks run past the warm data log's segment into
%% the next, which no log held at the checkpoint, is replayed with every
%% block where the record wrote it: the mount adopts the next segment,
%% whose committed SIT entry holds no valid block ("Replay").
a_record_past_its_logs_segment_is_replayed_test_() ->
    {timeout, 120,
     fun() ->
             %% More blocks than a segment holds, so some reach the next.
             Written = [{Block, integer_to_binary(Block)} || Block <- lists:seq(0, 519)],
             {Partition, Medium, _} = erx_f2fs_mount_tests:chained_volume([{<<"a">>, Written}]),
             {Volume, _Device} = start_on({Partition, Medium}, read_write),
             ?assertEqual(<< <<Bytes/binary, 0:((?BLOCK - byte_size(Bytes)) * 8)>> || {_, Bytes} <- Written >>,
                          file_bytes(Volume, <<"a">>)),
             stop(Volume)
     end}.

%% A record whose commit block a cut kept from the medium is not replayed:
%% a keeps its first record's block and size.
a_torn_record_is_not_replayed_test() ->
    {Partition, Medium, [_A1, _B1, A2]} = erx_f2fs_mount_tests:chained_volume(erx_f2fs_mount_tests:file_records()),
    [{<<"a">>, [{0, A0}]} | _] = erx_f2fs_mount_tests:file_records(),
    {Volume, _Device} = start_on({Partition, maps:remove(lists:last(A2), Medium)}, read_write),
    ?assertEqual(A0, file_bytes(Volume, <<"a">>)),
    stop(Volume).

%% A record's name that another inode holds at the checkpoint, which only
%% a file made under a name unlinked since leaves, takes the name: the
%% other inode loses it and, at its last link, is freed by the mount.
a_replayed_name_removes_another_inodes_test() ->
    {Partition, Medium, _} = erx_f2fs_mount_tests:chained_volume(
                               [{<<"a">>, [{0, <<"old">>}]}, checkpoint, {unlink, <<"a">>},
                                {<<"a">>, [{0, <<"new">>}]}]),
    {Volume, _Device} = start_on({Partition, Medium}, read_write),
    ?assertEqual(<<"new", 0:((?BLOCK - 3) * 8)>>, file_bytes(Volume, <<"a">>)),
    {ok, #{ffree := Files}} = erx_f2fs_calls:statfs(Volume),
    stop(Volume),
    {Fresh, _} = start_on(erx_f2fs_mount_tests:fresh_volume(), read_write),
    {ok, #{ffree := FreshFiles}} = erx_f2fs_calls:statfs(Fresh),
    stop(Fresh),
    ?assertEqual(FreshFiles - 1, Files).

%% A read-only mount, a trial's, replays the chain in memory and serves what
%% the read-write mount serves (docs/design-f2fs.md, "Read-only mounts"):
%% the records' bytes, and statfs counting the files they made. It writes
%% nothing, through a mutation it refuses, a freezing checkpoint and its
%% unmount, so the medium stays byte for byte as it was (F2-R5).
a_read_only_mount_serves_the_replayed_records_test() ->
    {Partition, Medium, _} = erx_f2fs_mount_tests:chained_volume(erx_f2fs_mount_tests:file_records()),
    Names = [<<"a">>, <<"b">>],
    {Written, _} = start_on({Partition, Medium}, read_write),
    Replayed = #{Name => file_bytes(Written, Name) || Name <- Names},
    {ok, #{ffree := Files}} = erx_f2fs_calls:statfs(Written),
    stop(Written),
    {Volume, Device} = start_on({Partition, Medium}, read_only),
    ?assertEqual(Replayed, #{Name => file_bytes(Volume, Name) || Name <- Names}),
    ?assertMatch({ok, #{ffree := Files}}, erx_f2fs_calls:statfs(Volume)),
    ?assertEqual({error, erofs}, erx_f2fs_calls:make(node(Volume, []), <<"c">>, {file, 8#644, 0}, Volume)),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => true}),
    ok = erx_f2fs_volume:unmount(Volume),
    ?assertEqual({{Partition, Medium}, []}, gen_server:call(Device, journal)).

file_bytes(Volume, Name) ->
    {ok, Handle} = erx_f2fs_calls:open(node(Volume, [Name]), 0, Volume),
    contents(Volume, Handle).

%% Tables past the allowance, a medium that cannot be read and a window
%% whose requests cannot carry a block each refuse the mount, and a volume
%% that mounts read-write is still served read-only. Only the mount
%% reader's verdicts, such as the allowance's, answer
%% {refused, Errno} (start_link/2); a read the window fails, eio, does not.
the_mount_refuses_what_it_cannot_serve_test() ->
    Partition = 16384,
    Fixture = image(Partition, erx_f2fs_mount_tests:fixture_volume()),
    ?assertMatch({{error, {refused, enomem}}, _}, start(Fixture, 64, 0)),
    ?assertMatch({{error, einval}, _}, start(Fixture, 4, ?ALLOWANCE)),
    Device = device(Fixture, 64),
    ok = gen_server:call(Device, {failing, true}),
    {ok, Window} = erx_blk_window:start_link({data, 0, byte_size(Fixture) div ?SECTOR}, Device, {64, own_domain}),
    ?assertEqual({error, eio}, erx_f2fs_volume:start_link(Window, #{shares => ?SHARES, allowance => ?ALLOWANCE})),
    {{ok, Volume}, _} = start(Fixture, 8, ?ALLOWANCE),
    {ok, _, Root, _} = erx_f2fs_calls:root(Volume),
    ?assertEqual({error, erofs}, erx_f2fs_calls:make(Root, <<"new">>, {file, 8#644, 0}, Volume)),
    stop(Volume).

%%% The oracle's trees

%% oracle_images([Directory]) writes each corpus image to Directory as
%% NAME.img, for the F2FS oracle guest to list.
oracle_images([Directory]) ->
    lists:foreach(fun({Name, Image}) -> ok = file:write_file(filename:join(Directory, Name ++ ".img"), Image) end,
                  corpus()).

%% oracle_written([Directory]) writes to Directory, as NAME.img, the image
%% erXos's read-write volume leaves after each workload of the namespace
%% operations, for the F2FS oracle guest to check and list.
oracle_written([Directory]) ->
    Made = fun(Workload) -> fun() -> made_on(fresh(), Workload) end end,
    lists:foreach(fun({Name, Make}) ->
                          {{Partition, Blocks} = After, Expected} = Make(),
                          Expected = paths_on(After),
                          ok = file:write_file(filename:join(Directory, Name ++ ".img"), image(Partition, Blocks))
                  end, [{"namespace", Made(fun namespace_workload/2)}, {"names", Made(fun names_workload/2)},
                        {"levels", Made(fun levels_workload/2)}, {"truncate", Made(fun truncate_workload/2)},
                        {"links", Made(fun(V, R) -> {Paths, _Links} = links_workload(V, R), Paths end)},
                        {"nids", Made(fun(Volume, Root) -> _ = nid_churn_workload(Volume, Root),
                                                           paths(Volume, Root) end)},
                        {"orphan", fun() -> {Mid, _A} = orphan_between_steps(), {Mid, paths_on(Mid)} end}]).

%% oracle_cuts([Directory, Count]) writes to Directory, as
%% LABEL-rREQUEST-pPHASE-sSTATE.img, the power-cut harness's cuts
%% (erx_f2fs_harness:cuts/3) of each fixed workload of the corpus
%% (erx_f2fs_workload:fixed/0) and of the general profile's first
%% generated one at the small geometry, Count of each, for the F2FS oracle
%% guest to check in fsck.f2fs and list through Linux's mounts with and
%% without recovery (docs/design-f2fs.md, "The power-cut harness"). The
%% harness checks every state of each run first, so a run whose states
%% erXos's crash rule refuses writes no cut.
oracle_cuts([Directory, Count]) ->
    Options = #{geometry => small, unflushed => 4, samples => 8, mount_samples => 1, seed => 1},
    Workloads = erx_f2fs_workload:fixed() ++ [{"general1", erx_f2fs_workload:generate(1, general)}],
    lists:foreach(fun({Label, Workload}) ->
                          {_Report, Cuts} = erx_f2fs_harness:cuts(Options, Workload, list_to_integer(Count)),
                          [ok = file:write_file(filename:join(Directory, io_lib:format("~s-r~b-p~b-s~b.img",
                                                                                       [Label, Request, Phase, State])),
                                                image(Partition, Blocks))
                           || {{Request, Phase, State}, {Partition, Blocks}} <- Cuts]
                  end, Workloads).

%% oracle_churn_seed([Directory]) writes to Directory, as seed.img, the
%% image erXos's read-write volume leaves after churn_seed_workload/2, for
%% the F2FS oracle guest to check, churn in Linux and check again
%% (docs/design-f2fs.md, "Unit and property tests"): its warm node log
%% holds a directory's inode and a file's first indirect node, both
%% written by erx_f2fs_plan's checkpoint.
oracle_churn_seed([Directory]) ->
    {{Partition, Blocks} = After, {Expected, Dir, Big}} = made_on(fresh(), fun churn_seed_workload/2),
    Expected = paths_on(After),
    Image = image(Partition, Blocks),
    {ok, #{superblock := #{main_blkaddr := Main},
           checkpoint := #{cur_node_segno := [_Hot, Warm | _]}} = Mounted} = mounted(Image),
    %% An inode's third node id is its first indirect node ([F 53]).
    {ok, #{i_nid := [_Direct, _Direct2, Indirect | _]}} =
        direct(Image, Mounted, fun(B) -> erx_f2fs_core:inode(Mounted, Big, B) end),
    Nat = nat_on(Image, Mounted),
    Segment = fun(Nid) -> (maps:get(block_addr, maps:get(Nid, Nat)) - Main) bsr ?ERX_F2FS_LOG_BLOCKS_PER_SEG end,
    ?assertNotEqual(0, Indirect),
    ?assertEqual([Warm, Warm], [Segment(Dir), Segment(Indirect)]),
    ok = file:write_file(filename:join(Directory, "seed.img"), Image).

%% A directory holding a file whose blocks reach past its inode's two
%% direct nodes, so that its first indirect node is made, beside files
%% Linux's churn appends to, overwrites and removes, one of them with a
%% direct node, all committed by an fsync and the unmount: the paths, the
%% directory's node id and the file's. The guest's workload
%% (test/f2fs/oracle_guest.sh) names these files and their blocks.
churn_seed_workload(Volume, Root) ->
    D = directory(Volume, Root, <<"d">>),
    {Big, BigHandle} = file(Volume, D, <<"big">>),
    ok = marked(Volume, BigHandle, [{0, 1}, {1000, 2}, {3500, 3}]),
    {_Small, Small} = file(Volume, D, <<"small">>),
    ?assertEqual({ok, 5, 0}, erx_f2fs_calls:write(Small, 0, <<"hello">>, Volume)),
    {_Gone, Gone} = file(Volume, Root, <<"gone">>),
    ok = marked(Volume, Gone, [{0, 4}, {1000, 5}]),
    _E = directory(Volume, D, <<"e">>),
    ?assertEqual(ok, erx_f2fs_calls:fsync(BigHandle, Volume)),
    {paths(Volume, Root), nid(D), nid(Big)}.

%% oracle_churn_facts([Directory]) writes to Directory, as facts.txt, what
%% Linux's churn changed between seed.img and churned.img there: a line
%% `log TYPE SEGMENT OFFSET SEGMENT OFFSET` per log in type order, hot,
%% warm and cold data, then node, its current segment and next block
%% before and after; and a line `nat NID VERSION INO ADDRESS VERSION INO`
%% per node id the churned NAT holds free (block address 0) with a
%% nonzero version or ino, its entry before and its version and ino
%% after, so a node id erXos wrote and Linux freed is one whose address
%% before is not 0.
oracle_churn_facts([Directory]) ->
    Read = fun(Name) ->
                   {ok, Image} = file:read_file(filename:join(Directory, Name)),
                   {ok, Mounted} = mounted(Image),
                   {Mounted, nat_on(Image, Mounted)}
           end,
    {Seed, SeedNat} = Read("seed.img"),
    {Churned, ChurnedNat} = Read("churned.img"),
    Logs = fun(#{checkpoint := #{cur_data_segno := Ds, cur_data_blkoff := Do,
                                  cur_node_segno := Ns, cur_node_blkoff := No}}) ->
                   lists:zip(lists:sublist(Ds, 3) ++ lists:sublist(Ns, 3),
                             lists:sublist(Do, 3) ++ lists:sublist(No, 3))
           end,
    LogLines = [io_lib:format("log ~b ~b ~b ~b ~b~n", [Type, S0, O0, S1, O1])
                || {Type, {{S0, O0}, {S1, O1}}} <- lists:enumerate(0, lists:zip(Logs(Seed), Logs(Churned)))],
    Freed = fun(#{block_addr := Address, version := Version, ino := Ino}) ->
                    Address =:= 0 andalso (Version =/= 0 orelse Ino =/= 0)
            end,
    NatLines = [io_lib:format("nat ~b ~b ~b ~b ~b ~b~n", [Nid, V0, I0, A0, V1, I1])
                || {Nid, #{version := V1, ino := I1} = After} <- lists:sort(maps:to_list(ChurnedNat)),
                   Freed(After),
                   #{version := V0, ino := I0, block_addr := A0} <- [maps:get(Nid, SeedNat)]],
    ok = file:write_file(filename:join(Directory, "facts.txt"), [LogLines, NatLines]).

%% oracle_chain_refused([Directory, Ino]) checks cut.img in Directory, the
%% image Linux left in the F2FS oracle guest when its power cut followed an
%% fdatasync of the file it wrote, whose inode number Linux printed as Ino: the mount
%% reader keeps the roll-forward chain, a node of the file's inode in it, and
%% a read-only volume replays it or refuses it, writing nothing ("Replay" of
%% docs/design-f2fs.md). With the chain left out the mount meets it as an
%% interrupted checkpoint's blocks and mounts at its checkpoint, which
%% fails here. Whether replay takes Linux's chain or refuses a shape only
%% Linux writes is the oracle's question (docs/track/storage).
oracle_chain_refused([Directory, Ino]) ->
    {ok, Image} = file:read_file(filename:join(Directory, "cut.img")),
    Nid = list_to_integer(Ino),
    {ok, #{chain := Chain}} = mounted(Image),
    ?assertMatch([_ | _], [Node || #{ino := I} = Node <- Chain, I =:= Nid]),
    %% A read-only volume replays the chain in memory or refuses it,
    %% eintegrity; the stand-in device answers reads alone, so a start that
    %% wrote would not answer.
    case start(Image, 64, ?ALLOWANCE, read_only) of
        {{ok, Volume}, _Device} -> stop(Volume);
        Started -> ?assertMatch({{error, eintegrity}, _}, Started)
    end.

%% Every NAT entry on Image as Mounted reads it, by node id: each NAT
%% block's in the copy the checkpoint selects, decoded once, under the
%% checkpoint's journal.
nat_on(Image, #{superblock := Super, checkpoint := Header, nat := Journal}) ->
    PerBlock = ?ERX_F2FS_NAT_ENTRIES_PER_BLOCK,
    Stored = [{Index * PerBlock + Slot, Entry}
              || Index <- lists:seq(0, erx_f2fs_codec:nat_capacity(Super) div PerBlock - 1),
                 Address <- [erx_f2fs_codec:current_block(nat, Super, Header, Index)],
                 {ok, Entries} <- [erx_f2fs_codec:nat_block(binary:part(Image, Address * ?BLOCK, ?BLOCK))],
                 {Slot, Entry} <- lists:enumerate(0, Entries)],
    maps:merge(maps:from_list(Stored), Journal).

%% Every record kind the caller names is read for every image, each named
%% in its own lines: one missing, one refused.
oracle_compare_reads_every_record_test() ->
    Directory = filename:join(os:getenv("TMPDIR", "/tmp"), "erx-oracle-compare-" ++ os:getpid()),
    ok = filelib:ensure_path(Directory),
    try
        {Partition, Blocks} = fresh(erx_f2fs_workload:geometry_sectors(small)),
        ok = file:write_file(filename:join(Directory, "one.img"), image(Partition, Blocks)),
        ok = file:write_file(filename:join(Directory, "one.recovered"), <<"no record">>),
        oracle_compare([Directory, "4096", "linux", "recovered"]),
        ?assertEqual({ok, <<"one\n">>}, file:read_file(filename:join(Directory, "compared.txt"))),
        {ok, Differences} = file:read_file(filename:join(Directory, "differences.txt")),
        ?assertMatch([<<"one.linux: Linux did not list it">>, <<"one.recovered: Linux's record is refused: ", _/binary>>],
                     binary:split(Differences, <<"\n">>, [global, trim]))
    after
        ok = file:del_dir_r(Directory)
    end.

%% oracle_compare([Directory, HashedBytes, Kind...]) compares, for each
%% image Directory holds as NAME.img that erx_f2fs_mount mounts, each of
%% Linux's listings of it with erXos's listing of the whole tree, each
%% file's first HashedBytes hashed, by erx_f2fs_corpus:compared/2. Each
%% Kind names one of Linux's listings, read from NAME.KIND, the guest's
%% record, which the host writes only for an image Linux mounted and
%% listed that way: `linux` for its `ro,norecovery` mount, `recovered` for
%% its mount of a copy with recovery. erXos's mount refuses a roll-forward
%% chain, so its listing is both the checkpoint's tree and the replayed one.
%% Writes to Directory the names compared (compared.txt), a line per
%% difference or per listing Linux did not make or whose record is refused
%% (differences.txt), and a line per difference compared/2 excuses
%% (uncompared.txt), each line naming its image and its listing.
oracle_compare([Directory, HashedBytes | [_ | _] = Kinds]) ->
    Images = [{filename:basename(Path, ".img"), Image}
              || Path <- lists:sort(filelib:wildcard(filename:join(Directory, "*.img"))),
                 {ok, Image} <- [file:read_file(Path)]],
    Results = [{Name, lists:unzip([oracle_compared(Name ++ "." ++ Kind, Erxos,
                                                   file:read_file(filename:join(Directory, Name ++ "." ++ Kind)))
                                   || Kind <- Kinds])}
               || {Name, Image} <- Images, {ok, Mounted} <- [mounted(Image)],
                  Erxos <- [erx_f2fs_listing:of_tree(core_reader(Image, Mounted, list_to_integer(HashedBytes)))]],
    Write = fun(File, Lines) -> ok = file:write_file(filename:join(Directory, File), Lines) end,
    Write("compared.txt", [[Name, $\n] || {Name, _} <- Results]),
    Write("differences.txt", [Lines || {_, {Lines, _}} <- Results]),
    Write("uncompared.txt", [Lines || {_, {_, Lines}} <- Results]).

%% Linux's listing Name of an image against Erxos, erXos's listing of it:
%% the lines of its differences and of those compared/2 excuses.
oracle_compared(Name, Erxos, {ok, Record}) ->
    case erx_f2fs_listing:record_reader(Record) of
        {ok, LinuxReader} ->
            {Differences, Uncompared} = erx_f2fs_corpus:compared(erx_f2fs_listing:of_tree(LinuxReader), Erxos),
            {[oracle_line(Name, Entry) || Entry <- Differences], [oracle_line(Name, Entry) || Entry <- Uncompared]};
        {error, Reason} ->
            {[io_lib:format("~s: Linux's record is refused: ~0p~n", [Name, Reason])], []}
    end;
oracle_compared(Name, _Erxos, {error, enoent}) ->
    {[io_lib:format("~s: Linux did not list it~n", [Name])], []}.

oracle_line(Name, {Path, Linux, Erxos}) ->
    io_lib:format("~s: ~0p: Linux ~0p, erXos ~0p~n", [Name, Path, Linux, Erxos]).

%% oracle_corpus([File]) writes to File the F2FS oracle guest's input for
%% erx_f2fs_backend_posix:guest/1: each workload of the file-semantics
%% corpus (erx_f2fs_workload:corpus/0) with its cell and its geometry's
%% sectors, in the external term format.
oracle_corpus([File]) ->
    Runs = [{Cell, erx_f2fs_workload:geometry_sectors(Geometry), Ops}
            || {_Label, #{geometry := Geometry} = Cell, Ops} <- erx_f2fs_workload:corpus()],
    ok = file:write_file(File, term_to_binary(Runs)).

%% oracle_semantics([Directory | Kinds]) judges the guest's traces of the
%% corpus, Directory's KIND.traces for each of Kinds (f2fs, tmpfs): each
%% against the model, and against erXos's F2FS's trace of the same
%% workload, run here (erx_f2fs_interp:compare/2). Writes to Directory a
%% line per workload and kind, LABEL KIND model VERDICT erxos VERDICT, in
%% semantics.txt in UTF-8, each verdict ok, same or the first difference.
%% Traces erx_f2fs_backend_posix:traces/2 refuses fail the run. A line
%% shows at most about VERDICT_CHARS characters of the guest's terms.
-define(VERDICT_CHARS, 4096).

oracle_semantics([Directory | Kinds]) ->
    Corpus = erx_f2fs_workload:corpus(),
    Workloads = [Ops || {_, _, Ops} <- Corpus],
    Erxos = [erx_f2fs_interp:run(Cell#{backend => erx_f2fs_backend_volume}, Ops) || {_, Cell, Ops} <- Corpus],
    Lines = [semantics_line(Label, Kind, Trace, Own)
             || Kind <- Kinds,
                {{Label, _, _}, Own, Trace} <- lists:zip3(Corpus, Erxos, guest_traces(Directory, Kind, Workloads))],
    ok = file:write_file(filename:join(Directory, "semantics.txt"), Lines).

guest_traces(Directory, Kind, Workloads) ->
    {ok, Bytes} = file:read_file(filename:join(Directory, Kind ++ ".traces")),
    case erx_f2fs_backend_posix:traces(Bytes, Workloads) of
        {ok, Traces} -> Traces;
        {error, Why} -> error({guest_traces, Kind, Why})
    end.

semantics_line(Label, Kind, Trace, Own) ->
    unicode:characters_to_binary(
      io_lib:format("~s ~s model ~0tp erxos ~0tp~n",
                    [Label, Kind, erx_f2fs_interp:check(Trace), erx_f2fs_interp:compare(Own, Trace)],
                    [{chars_limit, ?VERDICT_CHARS}])).

%% oracle_verdicts([Directory, HashedBytes]) judges each image Directory
%% holds as NAME.img by erx_f2fs_corpus:verdict/2, from Linux's observation
%% of it in a hostile-image guest and erXos's on the host. Linux's is
%% NAME.observed, one word the host writes (mounted, unlisted, refused,
%% ended_timed_out or ended_failed), with the guest's record in NAME.linux
%% when it is mounted.
%% erXos's is erx_f2fs_mount's mount of the image and, when it mounts, its
%% whole tree listed through the core, each file's first HashedBytes
%% hashed. Writes to Directory a line per image with both observations and
%% the verdict (verdicts.txt), the lines of the images that fail, an image
%% Linux never observed among them (failures.txt), and the lines of the
%% images whose batch ended during them, Linux's findings (findings.txt).
oracle_verdicts([Directory, HashedBytes]) ->
    Judged = [oracle_judged(filename:rootname(Path), list_to_integer(HashedBytes))
              || Path <- lists:sort(filelib:wildcard(filename:join(Directory, "*.img")))],
    Write = fun(File, Lines) -> ok = file:write_file(filename:join(Directory, File), Lines) end,
    Line = fun({Name, Linux, Erxos, Verdict}) ->
                   io_lib:format("~s: Linux ~0p, erXos ~0p: ~0p~n", [Name, Linux, Erxos, Verdict])
           end,
    Write("verdicts.txt", [Line(J) || J <- Judged]),
    Write("failures.txt", [Line(J) || {_, _, _, {fail, _}} = J <- Judged]),
    Write("findings.txt", [Line(J) || {_, _, _, {linux_finding, _}} = J <- Judged]).

%% One image's name, its observations, each cut to its kind for the line,
%% and its verdict.
oracle_judged(Base, HashedBytes) ->
    {ok, Image} = file:read_file(Base ++ ".img"),
    {Erxos, ErxosKind} = case mounted(Image) of
                             {ok, Mounted} ->
                                 {{mounted, erx_f2fs_listing:of_tree(core_reader(Image, Mounted, HashedBytes))},
                                  mounted};
                             {error, Failure} ->
                                 {{refused, Failure}, {refused, Failure}}
                         end,
    {LinuxKind, Verdict} = case oracle_observed(Base) of
                               {mounted, {error, Reason}} -> {mounted, {fail, {linux_record_refused, Reason}}};
                               {mounted, {ok, Reader}} ->
                                   {mounted, erx_f2fs_corpus:verdict({mounted, erx_f2fs_listing:of_tree(Reader)}, Erxos)};
                               unobserved -> {unobserved, {fail, linux_did_not_observe_it}};
                               Linux -> {Linux, erx_f2fs_corpus:verdict(Linux, Erxos)}
                           end,
    {filename:basename(Base), LinuxKind, ErxosKind, Verdict}.

%% Linux's observation of the image at Base, as the host wrote it: a mount
%% with the reader of its record, unlisted, refused or ended; unobserved
%% when the host wrote none or a word of no known form.
oracle_observed(Base) ->
    case file:read_file(Base ++ ".observed") of
        {ok, <<"mounted">>} ->
            {ok, Record} = file:read_file(Base ++ ".linux"),
            {mounted, erx_f2fs_listing:record_reader(Record)};
        {ok, <<"unlisted">>} -> unlisted;
        {ok, <<"refused">>} -> refused;
        {ok, <<"ended_timed_out">>} -> ended_timed_out;
        {ok, <<"ended_failed">>} -> ended_failed;
        _None -> unobserved
    end.

%%% Read-write volumes

%% A medium is {Partition, Blocks}: its size in blocks and its blocks by
%% address, zeros where Blocks has none, so a crash state shares every
%% block it does not change.
medium(Image) ->
    Zero = <<0:(?BLOCK * 8)>>,
    {byte_size(Image) div ?BLOCK,
     maps:from_list([{A, B} || A <- lists:seq(0, byte_size(Image) div ?BLOCK - 1),
                               B <- [binary:part(Image, A * ?BLOCK, ?BLOCK)], B =/= Zero])}.

block({_Partition, Blocks}, A) -> maps:get(A, Blocks, <<0:(?BLOCK * 8)>>).

%% Medium with Writes, {Block, Bytes} each, landed in order.
landed({Partition, Blocks}, Writes) -> {Partition, maps:merge(Blocks, maps:from_list(Writes))}.

%% A block device over Medium that also writes and flushes, recording every
%% write and flush in the order it served them, for the crash states; once
%% told to fail reads, writes or flushes, or writes_and_flushes for both,
%% flushes, it answers each eio and records nothing; once told {slow, Ms},
%% it serves each read Ms milliseconds a block late; once told {reread,
%% #{}}, it serves each block's first read and answers eio to a read that
%% holds a block it served. It starts as Failing.
recorder(Medium) -> recorder(Medium, none).

recorder(Medium, Failing) -> spawn_link(fun() -> recorder_loop(Medium, [], Failing) end).

recorder_loop(Medium, Journal, Failing) ->
    receive
        {link, Window} ->
            link(Window),
            recorder_loop(Medium, Journal, Failing);
        {'$gen_call', From, {read, current, _Sector, _Count, _Accepted}} when Failing =:= read ->
            gen_server:reply(From, {error, eio}),
            recorder_loop(Medium, Journal, Failing);
        {'$gen_call', From, {read, current, Sector, Count, _Accepted}} when element(1, Failing) =:= reread ->
            {reread, Read} = Failing,
            Addresses = lists:seq(Sector * ?SECTOR div ?BLOCK, (Sector + Count) * ?SECTOR div ?BLOCK - 1),
            case [A || A <- Addresses, is_map_key(A, Read)] of
                [] ->
                    gen_server:reply(From, {ok, << <<(block(Medium, A))/binary>> || A <- Addresses >>}),
                    recorder_loop(Medium, Journal, {reread, maps:merge(Read, maps:from_keys(Addresses, true))});
                _Again ->
                    gen_server:reply(From, {error, eio}),
                    recorder_loop(Medium, Journal, Failing)
            end;
        {'$gen_call', From, {read, current, Sector, Count, _Accepted}} ->
            case Failing of
                {slow, Ms} -> timer:sleep(Ms * Count * ?SECTOR div ?BLOCK);
                _ -> ok
            end,
            First = Sector * ?SECTOR div ?BLOCK,
            put(reads, get_reads() + Count * ?SECTOR div ?BLOCK),
            gen_server:reply(From, {ok, << <<(block(Medium, A))/binary>>
                                           || A <- lists:seq(First, First + Count * ?SECTOR div ?BLOCK - 1) >>}),
            recorder_loop(Medium, Journal, Failing);
        {'$gen_call', From, {write, current, _Sector, _Bytes, _Accepted}} when Failing =:= write; Failing =:= writes_and_flushes ->
            gen_server:reply(From, {error, eio}),
            recorder_loop(Medium, Journal, Failing);
        {'$gen_call', From, {write, current, Sector, Bytes, _Accepted}} ->
            gen_server:reply(From, ok),
            Blocks = [{Sector * ?SECTOR div ?BLOCK + I, binary:part(Bytes, I * ?BLOCK, ?BLOCK)}
                      || I <- lists:seq(0, byte_size(Bytes) div ?BLOCK - 1)],
            recorder_loop(landed(Medium, Blocks), [{write, Blocks} | Journal], Failing);
        {'$gen_call', From, {flush, current, _Accepted}} when Failing =:= flush; Failing =:= writes_and_flushes ->
            gen_server:reply(From, {error, eio}),
            recorder_loop(Medium, Journal, Failing);
        {'$gen_call', From, {flush, current, _Accepted}} ->
            gen_server:reply(From, ok),
            recorder_loop(Medium, [flush | Journal], Failing);
        {'$gen_call', From, {failing, Failing1}} ->
            gen_server:reply(From, ok),
            recorder_loop(Medium, Journal, Failing1);
        {'$gen_call', From, journal} ->
            gen_server:reply(From, {Medium, lists:reverse(Journal)}),
            recorder_loop(Medium, Journal, Failing);
        {'$gen_call', From, reads} ->
            gen_server:reply(From, get_reads()),
            recorder_loop(Medium, Journal, Failing)
    end.

%% The blocks a recorder has served reads of, kept in its own dictionary
%% beside the journal, which holds only what changes the medium.
get_reads() ->
    case get(reads) of
        undefined -> 0;
        Reads -> Reads
    end.

%% A volume over Medium in Mode, and its device.
start_on(Medium, Mode) ->
    {ok, Volume, Device} = start_on(Medium, Mode, #{}),
    {Volume, Device}.

%% A volume over Medium in Mode whose device starts answering as failing
%% says (recorder/2), none unless given, whose cache has shares, ?SHARES
%% unless given, whose window takes requests of at most sectors, 64
%% unless given, and whose mount holds at most allowance bytes, ?ALLOWANCE
%% unless given; or the start's error.
start_on(Medium, Mode, Options) ->
    ok = erx_fs_version:init(),
    Device = recorder(Medium, maps:get(failing, Options, none)),
    case erx_f2fs_volume:start_link(window_on(Medium, Device, maps:get(sectors, Options, 64)),
                                    #{shares => maps:get(shares, Options, ?SHARES), allowance => maps:get(allowance, Options, ?ALLOWANCE),
                                      mode => Mode, period => ?LONG_PERIOD}) of
        {ok, Volume} ->
            {ok, Volume, Device};
        {error, _} = Error ->
            unlink(Device),
            exit(Device, kill),
            Error
    end.

%% A window over Medium, through its own device or Device.
window_on(Medium) -> window_on(Medium, recorder(Medium)).

%% The window's link moves from the caller to Device, so the window ends with
%% the device every stop kills: a window outlives its device's end by design,
%% waiting to be bound again, and one left linked to a long-lived caller is
%% a process per volume started, which a power-cut harness run of some
%% 100,000 states takes past the process limit.
window_on(Medium, Device) -> window_on(Medium, Device, 64).

window_on({Partition, _}, Device, Sectors) ->
    {ok, Window} = erx_blk_window:start_link({data, 0, Partition * ?BLOCK div ?SECTOR}, Device, {Sectors, own_domain}),
    Device ! {link, Window},
    unlink(Window),
    Window.

%% Medium's checkpoint version, as a mount reads it.
version(Medium) ->
    #{checkpoint := #{checkpoint_ver := Version}} = mount_of(Medium),
    Version.

%% Medium's mount, erx_f2fs_mount's answer.
%% A refusal raises {refused, Failure}, so a caller tells it from a crash.
mount_of({Partition, _} = Medium) ->
    case erx_f2fs_cached:mounted(fun(Given) -> erx_f2fs_mount:mount(Partition, ?ALLOWANCE, Given) end, blocks_of(Medium), ?ROUNDS) of
        {ok, Mounted} -> Mounted;
        {error, Failure} -> error({refused, Failure})
    end.

%% Medium's blocks as a need loop reads them.
blocks_of(Medium) -> fun(Addresses) -> maps:from_list([{A, block(Medium, A)} || A <- Addresses]) end.

%% The counts Medium's checkpoint commits.
counts_on(Medium) ->
    #{checkpoint := Header} = mount_of(Medium),
    maps:with([valid_block_count, valid_node_count, valid_inode_count], Header).

%% A file's bytes through a volume's handle, read to its end.
contents(Volume, Handle) -> contents(Volume, Handle, 0, <<>>).

contents(Volume, Handle, At, Acc) ->
    case erx_f2fs_calls:read(Handle, At, 65536, Volume) of
        {ok, <<>>} -> Acc;
        {ok, Bytes} -> contents(Volume, Handle, At + byte_size(Bytes), <<Acc/binary, Bytes/binary>>)
    end.

%% A file's bytes on Medium, through a read-only volume, which replays the
%% chain in memory, or through a volume of Mode.
file_on(Medium, Path) -> file_on(Medium, Path, read_only).

file_on(Medium, Path, Mode) ->
    {Volume, _Device} = start_on(Medium, Mode),
    {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), 0, Volume),
    Bytes = contents(Volume, Handle),
    stop(Volume),
    Bytes.

%% The first corpus image that mounts read-write with a regular file of
%% more than two blocks whose size Wanted accepts: the image as a medium,
%% the file's path, the image's mount and the file's inode nid and size.
writable_file(Wanted) -> writable_file(Wanted, corpus_reads()).

writable_file(Wanted, [Read | Reads]) ->
    Image = Read(),
    Files = case mounted(Image) of
                {ok, #{mode := read_write} = Mounted} ->
                    #{stat := Stat} = Reader = core_reader(Image, Mounted),
                    [{Path, Mounted, Nid, Size}
                     || {Path, #{kind := regular, size := Size}} <- erx_f2fs_listing:of_tree(Reader),
                        Size > 2 * ?BLOCK, Wanted(Size), {ok, #{inode := Nid}} <- [Stat(Path)]];
                _ -> []
            end,
    case Files of
        [{Path, Found, Nid, Size} | _] -> {medium(Image), Path, Found, {Nid, Size}};
        [] -> writable_file(Wanted, Reads)
    end.

any_size(_Size) -> true.

%% Old with Bytes written at At, zeros filling any gap past its end.
overwritten(Old, At, Bytes) ->
    Padded = <<Old/binary, 0:(max(0, At - byte_size(Old)) * 8)>>,
    End = At + byte_size(Bytes),
    <<(binary:part(Padded, 0, At))/binary, Bytes/binary,
      (binary:part(Padded, min(End, byte_size(Padded)), max(0, byte_size(Padded) - End)))/binary>>.

%% A read-write volume writes its mount checkpoint, reads a write back
%% before and after the fsync whose record commits it, and its unmount
%% checkpoint leaves a medium whose file holds the write. Every crash
%% state of what it wrote mounts at one of its checkpoints, read-only and
%% read-write alike, replaying the record where it is whole, the one in
%% memory, the other committing it: the file's old bytes before the
%% record's second phase ([C 7]), old or new bytes during it, its commit
%% block whole or its pre-image, and its new bytes from then on; each
%% phase between two flushes over the medium as the flushes before left
%% it, sampled as none of its blocks, all, all but each one, each torn in
%% half and random subsets.
a_write_survives_fsync_unmount_and_every_cut_test_() ->
    {timeout, 900,
     fun() ->
             {Medium, Path, _Mounted, _File} = writable_file(fun any_size/1),
             V0 = version(Medium),
             Old = file_on(Medium, Path),
             {Volume, Device} = start_on(Medium, read_write),
             {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), ?ERX_P9_O_RDWR, Volume),
             Patch = binary:copy(<<16#c3>>, ?BLOCK + 1000),
             At = ?BLOCK - 500,
             ?assertEqual({ok, byte_size(Patch), At}, erx_f2fs_calls:write(Handle, At, Patch, Volume)),
             New = overwritten(Old, At, Patch),
             ?assertEqual(New, contents(Volume, Handle)),
             ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
             ?assertEqual(New, contents(Volume, Handle)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             %% The corpus file takes a record, or a checkpoint where its
             %% facts or the room rule send it to one.
             Recorded = version(After) =:= V0 + 2,
             ?assert(Recorded orelse version(After) =:= V0 + 3),
             ?assertEqual(New, file_on(After, Path)),
             Commit = case Recorded of
                          true -> commit_phase(phases(Journal));
                          false -> 3
                      end,
             indexed_cuts(Medium, Journal,
                          fun(Crashed, Phase) ->
                                  V = version(Crashed),
                                  ?assert(V >= V0 andalso V =< version(After)),
                                  Expected = if
                                                 Phase < Commit -> [Old];
                                                 Phase =:= Commit -> [Old, New];
                                                 true -> [New]
                                             end,
                                  Read = file_on(Crashed, Path, read_only),
                                  ?assertEqual(Read, file_on(Crashed, Path, read_write), {V, Phase}),
                                  ?assert(lists:member(Read, Expected), {V, Phase})
                          end)
     end}.

%% On the 64 GiB disk's first boot's volume, whose SIT and NAT copies span
%% more than one segment each, a file made, written and fsynced beside one
%% written and not synced, as the block device suite's guest writes them, is
%% whole on the medium as written when the fsync answers, read back by a
%% read-only mount and by a read-write one, which writes its mount checkpoint.
a_new_file_fsynced_is_on_a_64_gib_disks_volume_test_() ->
    {timeout, 120,
     fun() ->
             %% The data partition the first boot grows: to the disk's last whole
             %% erase unit (BlockDevice.grown_mib).
             Sectors = (64 bsl 30) div ?SECTOR div ?ERX_MEDIUM_ERASE_SECTORS * ?ERX_MEDIUM_ERASE_SECTORS
                 - ?ERX_MEDIUM_DATA_START,
             {Volume, Device} = start_on(fresh(Sectors), read_write),
             Root = root_of(Volume),
             Synced = binary:copy(<<16#5a>>, 10000),
             {_U, UH} = file(Volume, Root, <<"unsynced">>),
             ?assertEqual({ok, 10000, 0}, erx_f2fs_calls:write(UH, 0, binary:copy(<<16#a5>>, 10000), Volume)),
             {_S, SH} = file(Volume, Root, <<"synced">>),
             ?assertEqual({ok, 10000, 0}, erx_f2fs_calls:write(SH, 0, Synced, Volume)),
             ?assertEqual(ok, erx_f2fs_calls:fsync(SH, Volume)),
             {Written, _Journal} = gen_server:call(Device, journal),
             stop(Volume),
             {Again, _} = start_on(Written, read_write),
             ?assertEqual({[<<"synced">>], Synced}, lists:keyfind([<<"synced">>], 1, paths(Again, root_of(Again)))),
             stop(Again)
     end}.

%% Check over every crash state of Journal's writes on Medium.
cuts(Medium, Journal, Check) -> indexed_cuts(Medium, Journal, fun(Crashed, _Phase) -> Check(Crashed) end).

%%% fsync records (docs/design-f2fs.md, "fsync")

%% The journal's entries a call made: Journal less the Before it extends.
since(Before, Journal) -> lists:nthtail(length(Before), Journal).

%% A one-link file of one block, made, written and fsynced, its first
%% fsync a record: the write writes nothing, and the record's first phase
%% is the file's data block and the commit block's pre-image, two
%% requests, then a flush, the commit block at the pre-image's address and
%% a flush ("Dirty file blocks", "fsync"), and no checkpoint, so the
%% volume's version stays the mount checkpoint's.
a_one_block_files_fsync_is_a_record_of_three_writes_and_two_flushes_test() ->
    {Volume, Device} = start_on(fresh(), read_write),
    {_F, Handle} = file(Volume, root_of(Volume), <<"f">>),
    Bytes = binary:copy(<<16#7e>>, ?BLOCK),
    {Mounted, Before} = gen_server:call(Device, journal),
    ?assertEqual({ok, ?BLOCK, 0}, erx_f2fs_calls:write(Handle, 0, Bytes, Volume)),
    {_Written, Wrote} = gen_server:call(Device, journal),
    ?assertEqual([], since(Before, Wrote)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
    {Synced, Journal} = gen_server:call(Device, journal),
    stop(Volume),
    ?assertMatch([{write, [_]}, {write, [_]}, flush, {write, [_]}, flush], since(Before, Journal)),
    [{write, [First]}, {write, [Second]}, flush, {write, [{Commit, _}]}, flush] = since(Before, Journal),
    ?assertEqual([pre_image, {data, Bytes}], lists:sort([record_block(B, Commit, Bytes) || B <- [First, Second]])),
    ?assertEqual(version(Mounted), version(Synced)).

record_block({_Address, Bytes}, _Commit, Bytes) -> {data, Bytes};
record_block({Commit, _PreImage}, Commit, _Bytes) -> pre_image.

%% dets's calls for one kv-fsync sample, an insert of a key and a value
%% and a sync, as the history repository's
%% bench-investigations/2026-12-14-kv-fsync-write-kinds traced them on a
%% table of about 10 KiB, blocks 0 to 2: the insert's mark of the header,
%% fsync and truncate of the free lists, then the sync's read and write
%% of a slot pointer, its record, the free lists written at the end, the
%% header and fsync ("Performance", the counting tests). Twenty
%% samples on a 12 KiB file with no checkpoint due each make at most 6
%% write requests of 8 blocks and 4 flushes, none of them between the two
%% fsyncs: a record of block 0 and the inode's pre-image, its commit, a
%% record of blocks 0 to 2 as one run and the pre-image, its commit
%% ("Dirty file blocks", "Performance"). Each block of each write is
%% merged once, 6 merges, and each drained block joined once, 4.
the_kv_fsync_sequence_cost_test_() ->
    {timeout, 120,
     fun() ->
             {Volume, Device} = start_on(fresh(), read_write),
             {F, Handle} = file(Volume, root_of(Volume), <<"kv">>),
             ?assertEqual({ok, 3 * ?BLOCK, 0}, erx_f2fs_calls:write(Handle, 0, binary:copy(<<16#11>>, 3 * ?BLOCK), Volume)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             Samples = 20,
             {Counts, Joined} =
                 joined_blocks(Volume,
                               fun() ->
                                       calls([{erx_f2fs_request, merge, 3}],
                                             fun() -> [kv_sample(Volume, Device, F, Handle, S) || S <- lists:seq(1, Samples)] end)
                               end),
             {Costs, #{{erx_f2fs_request, merge, 3} := Merges}} = Counts,
             ?debugFmt("kv-fsync samples, {requests, blocks, flushes, between the fsyncs}: ~p", [Costs]),
             stop(Volume),
             ?assertEqual([], [Cost || {Requests, Blocks, Flushes, Between} = Cost <- Costs,
                                       Requests > 6 orelse Blocks > 8 orelse Flushes > 4 orelse Between =/= []]),
             ?assertEqual(6 * Samples, Merges),
             ?assertEqual(4 * Samples, Joined)
     end}.

%% One sample of dets's calls (the_kv_fsync_sequence_cost_test_) on file
%% F, the bytes it writes moving with Sample: {Requests, Blocks, Flushes,
%% Between}, Between what the medium saw between the two fsyncs.
kv_sample(Volume, Device, F, Handle, Sample) ->
    {_, Before} = gen_server:call(Device, journal),
    ?assertMatch({ok, 4, 8}, erx_f2fs_calls:write(Handle, 8, <<Sample:32>>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
    {_, Synced} = gen_server:call(Device, journal),
    ?assertEqual(ok, set_attrs({node, F}, #{size => 10314}, Volume)),
    ?assertMatch({ok, <<_:64>>}, erx_f2fs_calls:read(Handle, 4248, 8, Volume)),
    ?assertMatch({ok, 8, _}, erx_f2fs_calls:write(Handle, 4248, <<Sample:64>>, Volume)),
    ?assertMatch({ok, 141, _}, erx_f2fs_calls:write(Handle, 9784, binary:copy(<<Sample>>, 141), Volume)),
    ?assertMatch({ok, 336, 10314}, erx_f2fs_calls:write(Handle, 10314, binary:copy(<<16#f1>>, 336), Volume)),
    ?assertMatch({ok, 312, 0}, erx_f2fs_calls:write(Handle, 0, binary:copy(<<16#4e>>, 312), Volume)),
    {_, Written} = gen_server:call(Device, journal),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
    {_, After} = gen_server:call(Device, journal),
    Sampled = since(Before, After),
    {length([W || {write, _} = W <- Sampled]), lists:sum([length(Blocks) || {write, Blocks} <- Sampled]),
     length([flush || flush <- Sampled]), since(Synced, Written)}.

%% A sequential write of 4 MiB, sixteen 64-block writes, on a window of
%% 1,024 sectors, then an fsync: the room rule's drain writes the dirty
%% data blocks each time the charge would pass 512, so nothing is flushed
%% before the fsync, and the 1,024 data blocks go out in at most 12
%% requests, each block merged once and joined once ("Dirty file blocks",
%% "The room rule"). Each write's blocks carry a byte of their own, so a
%% data request is one whose blocks all carry a write's byte.
a_sequential_write_drains_without_a_checkpoint_test_() ->
    {timeout, 120,
     fun() ->
             {ok, Volume, Device} = start_on(fresh(), read_write, #{sectors => 1024}),
             {_F, Handle} = file(Volume, root_of(Volume), <<"seq">>),
             Run = 64 * ?BLOCK,
             {_, Before} = gen_server:call(Device, journal),
             {{{Written, Synced}, #{{erx_f2fs_request, merge, 3} := Merges}}, Joined} =
                 joined_blocks(Volume,
                               fun() ->
                                       calls([{erx_f2fs_request, merge, 3}],
                                             fun() ->
                                                     [?assertMatch({ok, Run, _}, erx_f2fs_calls:write(Handle, N * Run, binary:copy(<<(N + 1)>>, Run), Volume))
                                                      || N <- lists:seq(0, 15)],
                                                     {_, W} = gen_server:call(Device, journal),
                                                     ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
                                                     {_, S} = gen_server:call(Device, journal),
                                                     {W, S}
                                             end)
                               end),
             stop(Volume),
             Data = [Blocks || {write, Blocks} <- since(Before, Synced),
                               lists:all(fun({_Address, Block}) -> sequential_block(Block) end, Blocks)],
             ?debugFmt("sequential write, data requests: ~p", [[length(Blocks) || Blocks <- Data]]),
             ?assertEqual([], [flush || flush <- since(Before, Written)]),
             ?assertEqual(1024, length(lists:append(Data))),
             ?assert(length(Data) =< 12),
             ?assertEqual(1024, Merges),
             ?assertEqual(1024, Joined)
     end}.

%% Whether Block carries one of a_sequential_write_drains_without_a_
%% checkpoint_test_'s sixteen bytes throughout.
sequential_block(<<Byte, _/binary>> = Block) -> Byte >= 1 andalso Byte =< 16 andalso Block =:= binary:copy(<<Byte>>, ?BLOCK).

%% A 64-block write into a hole within the size of a clean file, under a
%% new indirect node and a new direct node, while the charge is 448, mostly
%% another file's
%% dirty data: the write's step counts 67 blocks, its data and the three
%% nodes, so the room rule drains the dirty data first, and every charge
%% adopted stays within 512 and equals a recount of the dirty nodes and
%% file blocks (docs/design-f2fs.md, "The room rule"). The other file's
%% data overwrites blocks under its clean direct node, which the first
%% overwrite's step makes dirty with the inode, and the drain leaves the
%% charge less exactly the blocks it wrote, writing them before any flush.
a_write_past_the_charge_drains_the_dirty_data_first_test_() ->
    {timeout, 120,
     fun() ->
             {ok, Volume, Device} = start_on(fresh(), read_write, #{shares => ?CHARGE_FIRST}),
             {F, Big} = file(Volume, root_of(Volume), <<"big">>),
             %% The first indirect node's range: past the inode's 923 addresses
             %% and its two direct nodes' 1,018 each, within the size, so the
             %% write is one step.
             Hole = 923 + 2 * 1018,
             ?assertEqual(ok, set_attrs({node, F}, #{size => (Hole + 64) * ?BLOCK}, Volume)),
             {_G, Other} = file(Volume, root_of(Volume), <<"other">>),
             %% The other file's first direct node holds file blocks 923 on.
             Under = 923,
             Over = fun(Byte) ->
                            [?assertMatch({ok, _, _}, erx_f2fs_calls:write(Other, (Under + At) * ?BLOCK,
                                                                           binary:copy(<<Byte>>, min(64, 446 - At) * ?BLOCK), Volume))
                             || At <- lists:seq(0, 445, 64)]
                    end,
             Over($a),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             {_, Before} = gen_server:call(Device, journal),
             Adopted = adopted_charges(Volume,
                                       fun() ->
                                               Over($b),
                                               ?assertMatch({ok, _, _}, erx_f2fs_calls:write(Big, Hole * ?BLOCK,
                                                                                             binary:copy(<<$c>>, 64 * ?BLOCK), Volume))
                                       end),
             {_, After} = gen_server:call(Device, journal),
             stop(Volume),
             ?assertEqual([], [Adopt || {Charge, Recount} = Adopt <- Adopted, Charge > 512 orelse Charge =/= Recount]),
             %% The first overwrite's step dirties the direct node and the inode with its 64 blocks.
             ?assertEqual([66, 130, 194, 258, 322, 386, 448, 69], [Charge || {Charge, _} <- Adopted]),
             Drained = [Blocks || {write, Blocks} <- since(Before, After)],
             ?assertEqual(446, length(lists:append(Drained))),
             ?assertEqual([binary:copy(<<$b>>, ?BLOCK)], lists:usort([Block || {_, Block} <- lists:append(Drained)])),
             ?assertEqual([], [flush || flush <- since(Before, After)])
     end}.

%% Six 64-block writes of a file, 384 blocks, within the 512-block charge
%% but past the dirty state's share of 1 MiB, about 249 data blocks: the room rule's
%% drain writes the dirty data each time a write's step would pass the
%% share, so no state adopted holds more than the share's blocks, the
%% data goes out with no flush, and only the last writes stay dirty
%% (docs/design-f2fs.md, "The volume state" and "The room rule").
a_write_past_the_dirty_states_share_drains_test_() ->
    {timeout, 120,
     fun() ->
             {Volume, Device} = start_on(fresh(), read_write),
             {_F, Handle} = file(Volume, root_of(Volume), <<"share">>),
             Run = 64 * ?BLOCK,
             {_, Before} = gen_server:call(Device, journal),
             Adopted = adopted_charges(Volume,
                                       fun() ->
                                               [?assertMatch({ok, Run, _}, erx_f2fs_calls:write(Handle, N * Run, binary:copy(<<(N + 1)>>, Run), Volume))
                                                || N <- lists:seq(0, 5)]
                                       end),
             {_, After} = gen_server:call(Device, journal),
             stop(Volume),
             Shared = ?ERX_F2FS_DIRTY_BYTES div ?BLOCK,
             ?assertEqual([], [Adopt || {Charge, _} = Adopt <- Adopted, Charge > Shared]),
             Drained = lists:append([Blocks || {write, Blocks} <- since(Before, After)]),
             ?assert(length(Drained) >= 6 * 64 - Shared),
             ?assertEqual([], [flush || flush <- since(Before, After)])
     end}.

%% The charge of each state Volume adopted for a step while Fun ran, beside
%% a recount of the state's dirty nodes and file blocks: {Charge, Recount}
%% each, oldest first, the chain counted in both.
adopted_charges(Volume, Fun) ->
    Adopted = {erx_f2fs_volume, adopted, 4},
    {module, _} = code:ensure_loaded(erx_f2fs_volume),
    1 = erlang:trace_pattern(Adopted, true, [local]),
    1 = erlang:trace(Volume, true, [call]),
    try
        Fun()
    after
        erlang:trace(Volume, false, [call]),
        erlang:trace_pattern(Adopted, false, [local])
    end,
    Ref = erlang:trace_delivered(Volume),
    receive {trace_delivered, Volume, Ref} -> ok end,
    adopted_charges().

adopted_charges() ->
    receive
        {trace, _Pid, call, {erx_f2fs_volume, adopted, [Core | _]}} ->
            #{nodes := Nodes, file_blocks := Files, chain := Chain} = erx_f2fs_core:charge(Core),
            Recount = length(maps:get(nodes, erx_f2fs_core:dirty(Core))) + length(erx_f2fs_core:file_blocks(Core, all)) + Chain,
            [{Nodes + Files + Chain, Recount} | adopted_charges()]
    after 0 -> []
    end.

%% Fun's answer, and the blocks erx_f2fs_plan:join/1 joined in Volume
%% while it ran: join/1 is the one place a drain joins blocks, so the
%% blocks it is handed are the blocks drained.
joined_blocks(Volume, Fun) ->
    Join = {erx_f2fs_plan, join, 1},
    {module, _} = code:ensure_loaded(erx_f2fs_plan),
    1 = erlang:trace_pattern(Join, true, [local]),
    1 = erlang:trace(Volume, true, [call]),
    Answer = try
                 Fun()
             after
                 erlang:trace(Volume, false, [call]),
                 erlang:trace_pattern(Join, false, [local])
             end,
    Ref = erlang:trace_delivered(Volume),
    receive {trace_delivered, Volume, Ref} -> ok end,
    {Answer, joined(0)}.

joined(Count) ->
    receive
        {trace, _Pid, call, {erx_f2fs_plan, join, [Values]}} -> joined(Count + length(Values))
    after 0 -> Count
    end.

%% How many times each of MFAs is called while Fun runs, by any process,
%% beside Fun's answer.
calls(MFAs, Fun) ->
    [{module, M} = code:ensure_loaded(M) || {M, _F, _A} <- MFAs],
    [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- MFAs],
    try
        Answer = Fun(),
        {Answer, maps:from_list([{MFA, element(2, erlang:trace_info(MFA, call_count))} || MFA <- MFAs])}
    after
        [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- MFAs]
    end.

%% No binary a dirty value holds refers into a larger one, so a cached
%% block the cache drops is not kept alive behind it ("The volume state"):
%% g's inode, clean since a checkpoint, made dirty again by a chmod from
%% its block as the cache holds it, its address array kept as read; and
%% f's data blocks, from a write of 64 blocks from inside a block, one
%% inside a block, and a truncate's block.
a_dirty_value_refers_into_no_larger_binary_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    {G, GHandle} = file(Volume, root_of(Volume), <<"g">>),
    ?assertEqual({ok, ?BLOCK, 0}, erx_f2fs_calls:write(GHandle, 0, binary:copy(<<7>>, ?BLOCK), Volume)),
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    ?assertEqual(ok, set_attrs({node, G}, #{mode => 8#600}, Volume)),
    {F, Handle} = file(Volume, root_of(Volume), <<"f">>),
    Large = binary:copy(<<16#5a>>, 64 * ?BLOCK),
    {ok, Wrote, 100} = erx_f2fs_calls:write(Handle, 100, Large, Volume),
    ?assertEqual(64 * ?BLOCK - 100, Wrote),
    ?assertMatch({ok, 10, _}, erx_f2fs_calls:write(Handle, 70 * ?BLOCK + 7, binary:copy(<<1>>, 10), Volume)),
    ?assertEqual(ok, set_attrs({node, F}, #{size => 30 * ?BLOCK + 9}, Volume)),
    Core = maps:get(core, erx_f2fs_calls:state(Volume)),
    stop(Volume),
    ?assertMatch({inode, _}, proplists:get_value(nid(G), maps:get(nodes, erx_f2fs_core:epoch(Core)))),
    Blocks = [Bytes || {_Slot, data, _Ino, Bytes} <- erx_f2fs_core:file_blocks(Core, data)],
    ?assertEqual(31, length(Blocks)),
    Held = Blocks ++ [V || {_Nid, Value} <- maps:get(nodes, erx_f2fs_core:epoch(Core)), V <- node_binaries(Value)],
    ?assertEqual([], [{byte_size(B), binary:referenced_byte_size(B)} || B <- Held,
                                                                        binary:referenced_byte_size(B) > byte_size(B)]).

node_binaries({inode, Inode}) -> [V || _Field := V <- Inode, is_binary(V)];
node_binaries({_Kind, Words, _Footer}) -> [Words].

%% A record is durable without a checkpoint: a volume stopped after an
%% fsync's record, with no checkpoint after it, leaves a medium whose next
%% read-write mount replays the record and serves the file as written,
%% beside a file written and not synced, which it does not hold. Every
%% cut of the record ([C 7]) mounts with the file whole or absent: absent
%% before its second phase, either during it, whole after it.
a_record_is_replayed_by_the_next_read_write_mount_test() ->
    {Volume, Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    Bytes = binary:copy(<<16#3c>>, 3 * ?BLOCK + 100),
    {_S, SH} = file(Volume, Root, <<"synced">>),
    ?assertEqual({ok, byte_size(Bytes), 0}, erx_f2fs_calls:write(SH, 0, Bytes, Volume)),
    {_U, UH} = file(Volume, Root, <<"unsynced">>),
    ?assertEqual({ok, 10, 0}, erx_f2fs_calls:write(UH, 0, binary:copy(<<1>>, 10), Volume)),
    {Mounted, Before} = gen_server:call(Device, journal),
    ?assertEqual(ok, erx_f2fs_calls:fsync(SH, Volume)),
    {Written, Journal} = gen_server:call(Device, journal),
    stop(Volume),
    ?assertEqual(version(Mounted), version(Written)),
    ?assertEqual([{[<<"synced">>], Bytes}], replayed_paths(Written)),
    indexed_cuts(Mounted, since(Before, Journal),
                 fun(Crashed, Phase) ->
                         Expected = case Phase of
                                        0 -> [[]];
                                        1 -> [[], [{[<<"synced">>], Bytes}]];
                                        _ -> [[{[<<"synced">>], Bytes}]]
                                    end,
                         ?assert(lists:member(replayed_paths(Crashed), Expected), Phase)
                 end).

%% The paths on Medium through a read-write volume, which replays its chain.
replayed_paths(Medium) ->
    {Volume, _Device} = start_on(Medium, read_write),
    Paths = paths(Volume, root_of(Volume)),
    stop(Volume),
    Paths.

%% A file of two links takes a checkpoint, never a record, and a one-link
%% file a record, so only the first fsync moves the volume's version.
an_fsync_of_a_file_of_two_links_takes_a_checkpoint_test() ->
    {Volume, Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {F, FH} = file(Volume, Root, <<"f">>),
    ?assertMatch({ok, F, _}, erx_f2fs_calls:make(Root, <<"g">>, {link, F}, Volume)),
    {_O, OH} = file(Volume, Root, <<"one">>),
    {Mounted, _} = gen_server:call(Device, journal),
    ?assertEqual(ok, erx_f2fs_calls:fsync(FH, Volume)),
    {Checkpointed, _} = gen_server:call(Device, journal),
    ?assertEqual(version(Mounted) + 1, version(Checkpointed)),
    ?assertEqual({ok, 5, 0}, erx_f2fs_calls:write(OH, 0, <<"hello">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(OH, Volume)),
    {Recorded, _} = gen_server:call(Device, journal),
    stop(Volume),
    ?assertEqual(version(Checkpointed), version(Recorded)).

%% Check over every crash state of Journal's writes on Medium, each with
%% the index of the phase it cut, from 0.
indexed_cuts(Medium, Journal, Check) ->
    rand:seed(exsss, {16#f2f5, 10, length(Journal)}),
    lists:foldl(fun({Index, Phase}, Prefix) ->
                        Writes = lists:append([Blocks || {write, Blocks} <- Phase]),
                        [Check(landed(Prefix, Landed), Index) || Landed <- landings(Writes, Prefix)],
                        landed(Prefix, Writes)
                end, Medium, lists:enumerate(0, phases(Journal))),
    ok.

%% The index of a record's second phase among Phases: the first phase
%% that writes only blocks the phase before wrote, its commit block over
%% the pre-image.
commit_phase(Phases) ->
    Addresses = [lists:usort([A || {write, Blocks} <- P, {A, _} <- Blocks]) || P <- Phases],
    hd([I || {I, {Before, Now}} <- lists:enumerate(1, lists:zip(lists:droplast(Addresses), tl(Addresses))),
             Now =/= [], Now -- Before =:= []]).

%% The journal's writes between flushes, a list for each.
phases(Journal) ->
    {Last, Done} = lists:foldl(fun(flush, {Current, Acc}) -> {[], [lists:reverse(Current) | Acc]};
                                  (Write, {Current, Acc}) -> {[Write | Current], Acc}
                               end, {[], []}, Journal),
    lists:reverse([lists:reverse(Last) | Done]).

landings(Writes, Medium) ->
    Torn = fun({A, Bytes}) -> {A, <<(binary:part(Bytes, 0, ?BLOCK div 2))/binary,
                                    (binary:part(block(Medium, A), ?BLOCK div 2, ?BLOCK div 2))/binary>>}
           end,
    [[], Writes] ++ [Writes -- [W] || W <- Writes] ++ [[Torn(W) | Writes -- [W]] || W <- Writes] ++
        [[W || W <- Writes, rand:uniform(2) =:= 1] || _ <- lists:seq(1, 4)].

%%% Unmounting and freezing

%% An unmount writes an unmount checkpoint even when its epoch changed
%% nothing (docs/design-f2fs.md, "Checkpoints"): the medium it leaves has
%% UMOUNT set and the node logs' summaries in its pack, and a read-write
%% mount of it writes its mount checkpoint, which clears UMOUNT. After a
%% workload of creates the pack's summaries equal, at every valid block of
%% the node logs' segments, those a mount rebuilds from the footers.
an_unmount_leaves_umount_and_the_node_summaries_test_() ->
    {timeout, 120,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 2, version(After)),
             ?assert(unmounted(After)),
             {Again, AgainDevice} = start_on(After, read_write),
             {Remounted, _} = gen_server:call(AgainDevice, journal),
             ?assertEqual(V0 + 3, version(Remounted)),
             ?assertNot(unmounted(Remounted)),
             stop(Again),
             {Made, _} = made_on(After, fun(Volume1, Root) ->
                                                D = directory(Volume1, Root, <<"d">>),
                                                [file(Volume1, Dir, Name) || Dir <- [Root, D],
                                                                             Name <- [<<"a">>, <<"b">>]]
                                        end),
             ?assert(unmounted(Made)),
             Packed = valid_node_summaries(Made, pack),
             ?assertEqual(valid_node_summaries(Made, footers), Packed),
             ?assert(length(lists:append([Entries || {_Segno, Entries} <- Packed])) >= 6)
     end}.

%% Each node log's summary entries at its segment's valid blocks on Medium,
%% by segment, as a read-write mount's state holds them: read from the
%% pack, or rebuilt from the blocks' footers.
valid_node_summaries(Medium, From) ->
    #{logs := Logs, sit := Sit} = Mounted = mount_of(Medium),
    Given = case From of
                pack -> Mounted;
                footers -> Mounted#{node_summaries := none}
            end,
    {ok, State} = on_medium(Medium, Given, fun(Blocks) -> erx_f2fs_core:state(Given, ?ERX_F2FS_DIRTY_BYTES, Blocks) end),
    #{summaries := Summaries} = erx_f2fs_core:epoch(State),
    [{Segno, [lists:nth(I + 1, Entries)
              || {I, 1} <- lists:enumerate(0, [B || <<B:1>> <= maps:get(valid_map, erx_f2fs_sit:get(Segno, Sit))])]}
     || {Type, Segno, _, _} <- Logs, Type >= ?ERX_F2FS_LOG_HOT_NODE,
        {_, Entries} <- [lists:keyfind(Segno, 1, Summaries)]].

%% A pure step run through its need loop over Medium's blocks, over a
%% fresh cache of Of's kinds.
on_medium(Medium, Of, Step) -> erx_f2fs_cached:answered(Of, Step, blocks_of(Medium), ?ROUNDS).

%% The volume's classifier, erx_f2fs_volume:errno/1, answers every failure
%% the mount's and a request's failure types name, one of each constructor
%% read from the types' own definitions in the modules' abstract code, so a
%% constructor added to a type without a clause fails here; a rule of
%% erXos's own writer and the window's answer eio, never formatting under
%% the recovery option; and a failure outside the types has no clause, so
%% it ends the volume rather than answering eintegrity.
every_failure_has_an_errno_test() ->
    Failures = lists:usort(values(erx_f2fs_mount, {user_type, 0, failure, []}) ++
                               values(erx_f2fs_request, {user_type, 0, failure, []})),
    ?assert(length(Failures) > 60),
    Errnos = maps:from_list([{Failure, erx_f2fs_volume:errno(Failure)} || Failure <- Failures]),
    ?assertEqual([], [F || F := E <- Errnos, not lists:member(E, [eintegrity, eio, enospc, enomem,
                                                                   emlink, enametoolong])]),
    ?assertEqual(#{}, maps:filter(fun(F, E) -> E =/= eio andalso lists:member(F, writer_rules()) end, Errnos)),
    ?assertEqual(eio, maps:get({partition, short}, Errnos)),
    ?assertEqual(eintegrity, maps:get({sit, log_next_block}, Errnos)),
    %% A data block the cache was handed that is not a block breaks the
    %% size rule every decoder's block_size names, and answers as theirs do;
    %% a window read already admits whole blocks alone, a short one eio.
    ?assertEqual(eintegrity, maps:get({data, block_size}, Errnos)),
    ?assertEqual(eintegrity, erx_f2fs_volume:errno({nat_block, block_size})),
    ?assertError(function_clause, erx_f2fs_volume:errno({unforeseen, rule})).

%% The rules of erXos's own writer and its callers that erx_f2fs_core:failure()'s
%% doc names.
writer_rules() ->
    [{nat, epoch_nid}, {sit, valid_bit}, {sit, summary}, {sit, block_addr}, {file, inline}, {file, unmapped},
     {dir, entry}, {mode, read_only}].

%% One value of each constructor of Type, a type form of Module: each atom
%% of a union, each tuple of its elements' values, a sample for an integer,
%% an atom or a list. A form it does not know fails the test, so a type
%% that grows one is not read short.
values(Module, {type, _, union, Types}) -> lists:flatmap(fun(Type) -> values(Module, Type) end, Types);
values(Module, {type, _, tuple, Types}) ->
    [list_to_tuple(Elements) || Elements <- product([values(Module, Type) || Type <- Types])];
values(_Module, {atom, _, Atom}) -> [Atom];
values(_Module, {type, _, non_neg_integer, []}) -> [0];
values(_Module, {type, _, atom, []}) -> [rule];
values(Module, {type, _, list, [Type]}) -> [[Value] || Value <- values(Module, Type)];
values(Module, {user_type, _, Name, []}) -> values(Module, definition(Module, Name));
values(_Module, {remote_type, _, [{atom, _, Module}, {atom, _, Name}, []]}) ->
    values(Module, definition(Module, Name)).

product([]) -> [[]];
product([Values | Rest]) -> [[Value | Tail] || Value <- Values, Tail <- product(Rest)].

definition(Module, Name) ->
    {ok, {Module, [{abstract_code, {raw_abstract_v1, Forms}}]}} =
        beam_lib:chunks(code:which(Module), [abstract_code]),
    [Type] = [Type || {attribute, _, Kind, {N, Type, []}} <- Forms, Kind =:= type orelse Kind =:= opaque,
                      N =:= Name],
    Type.

%% A read-write mount whose orphans cleaning left no room to free mounts
%% read-only (docs/design-f2fs.md, "Orphan cleanup"), from the state
%% erx_f2fs_volume:read_only_from/2 chooses. Once that cleaning committed a
%% checkpoint, the core's header is no longer the mounted one, and the
%% choice is to freeze what the cleaning left: the mounted checkpoint's
%% sections may since have been freed and written over.
read_only_from_freezes_once_the_header_moved_test() ->
    Medium = fresh(),
    {Mounted, Core} = mounted_core(Medium),
    {ok, _Plan, _Kinds, Committed} =
        on_medium(Medium, Core, fun(Blocks) -> erx_f2fs_plan:checkpoint(Core, ordinary, Blocks) end),
    #{checkpoint := #{checkpoint_ver := Before}} = Mounted,
    #{checkpoint := #{checkpoint_ver := After}} = erx_f2fs_core:view(Committed),
    ?assert(After > Before),
    Freed = #{core => Committed},
    ?assertEqual({freeze, Freed}, erx_f2fs_volume:read_only_from(#{volume => Mounted}, Freed)).

%% With the mounted header still the core's, the choice is the volume it
%% mounted, whole on the medium still.
read_only_from_keeps_the_mount_while_the_header_holds_test() ->
    {Mounted, Core} = mounted_core(fresh()),
    State = #{volume => Mounted},
    ?assertEqual({ok, State}, erx_f2fs_volume:read_only_from(State, #{core => Core})).

%% Medium's mount and the core state built from it.
mounted_core(Medium) ->
    Mounted = mount_of(Medium),
    {ok, Core} = on_medium(Medium, Mounted, fun(Blocks) -> erx_f2fs_core:state(Mounted, ?ERX_F2FS_DIRTY_BYTES, Blocks) end),
    {Mounted, Core}.

%% A freezing checkpoint (docs/design-f2fs.md, "Freezing") commits what the
%% epoch holds as an unmount checkpoint, and from its commit the volume
%% answers every mutation erofs, serves reads, writes nothing on its ticks,
%% and answers a second freeze, a checkpoint and its unmount at once with
%% nothing written. A checkpoint without a freeze is an ordinary one.
a_frozen_volume_answers_every_mutation_erofs_test_() ->
    {timeout, 120,
     fun() ->
             {Medium, Path, _Mounted, _File} = writable_file(fun any_size/1),
             V0 = version(Medium),
             Old = file_on(Medium, Path),
             {Volume, Device} = start_timed(Medium, ?TEST_PERIOD),
             {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), ?ERX_P9_O_RDWR, Volume),
             ?assertEqual({ok, 3, 0}, erx_f2fs_calls:write(Handle, 0, <<"abc">>, Volume)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             {Ordinary, _} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 2, version(Ordinary)),
             ?assertNot(unmounted(Ordinary)),
             ?assertEqual({ok, 3, 3}, erx_f2fs_calls:write(Handle, 3, <<"def">>, Volume)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => true})),
             {Frozen, Journal} = gen_server:call(Device, journal),
             ?assert(unmounted(Frozen)),
             Expected = overwritten(Old, 0, <<"abcdef">>),
             ?assertEqual(Expected, file_on(Frozen, Path)),
             Root = root_of(Volume),
             File = node(Volume, Path),
             ?assertEqual([{error, erofs} || _ <- lists:seq(1, 7)],
                          [erx_f2fs_calls:write(Handle, 0, <<"x">>, Volume),
                           erx_f2fs_calls:open(File, ?ERX_P9_O_RDWR, Volume),
                           erx_f2fs_calls:make(Root, <<"new">>, {file, 8#644, 0}, Volume),
                           erx_f2fs_calls:make(Root, <<"new">>, {directory, 8#755, self()}, Volume),
                           set_attrs({open, Handle}, #{mode => 8#644}, Volume),
                           erx_f2fs_calls:unlink(Root, lists:last(Path), file, Volume),
                           erx_f2fs_calls:rename(Root, <<"a">>, Root, <<"b">>, Volume)]),
             ?assertEqual(Expected, contents(Volume, Handle)),
             ?assertEqual([], idle_writes(Volume, Device)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => true})),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             ?assertEqual({Frozen, Journal}, gen_server:call(Device, journal))
     end}.

%% Whether Medium's checkpoint is an unmount checkpoint: UMOUNT set and the
%% three node logs' summaries in its pack.
unmounted(Medium) ->
    case mount_of(Medium) of
        #{checkpoint := #{ckpt_flags := Flags}, node_summaries := [_, _, _]} ->
            Flags band ?ERX_F2FS_CP_UMOUNT =/= 0;
        #{checkpoint := #{ckpt_flags := Flags}, node_summaries := none} ->
            ?assertEqual(0, Flags band ?ERX_F2FS_CP_UMOUNT),
            false
    end.

%%% The checkpoint timer

%% A write no fsync commits is in a checkpoint the timer takes within its
%% period, and so is a second one made after that checkpoint; once the
%% epoch is clean its ticks write nothing more ("What is durable when").
an_unsynced_write_is_in_the_checkpoint_the_timer_takes_test_() ->
    {timeout, 120,
     fun() ->
             {Medium, Path, _Mounted, _File} = writable_file(fun any_size/1),
             V0 = version(Medium),
             Old = file_on(Medium, Path),
             {Volume, Device} = start_timed(Medium, ?TEST_PERIOD),
             {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), ?ERX_P9_O_RDWR, Volume),
             First = binary:copy(<<16#5a>>, 1000),
             ?assertEqual({ok, 1000, 0}, erx_f2fs_calls:write(Handle, 0, First, Volume)),
             After1 = checkpointed(Device, V0 + 2),
             ?assertEqual(overwritten(Old, 0, First), file_on(After1, Path)),
             Second = binary:copy(<<16#a5>>, 1000),
             ?assertEqual({ok, 1000, ?BLOCK}, erx_f2fs_calls:write(Handle, ?BLOCK, Second, Volume)),
             After2 = checkpointed(Device, V0 + 3),
             ?assertEqual(overwritten(overwritten(Old, 0, First), ?BLOCK, Second), file_on(After2, Path)),
             ?assertEqual([], idle_writes(Volume, Device)),
             stop(Volume)
     end}.

%% A volume that mounts read-write and is then left idle writes nothing
%% after its mount checkpoint, however many of its ticks pass.
an_idle_clean_volume_writes_nothing_test_() ->
    {timeout, 120,
     fun() ->
             {Medium, _Path, _Mounted, _File} = writable_file(fun any_size/1),
             {Volume, Device} = start_timed(Medium, ?TEST_PERIOD),
             {Mounted, _Journal} = gen_server:call(Device, journal),
             ?assertEqual(version(Medium) + 1, version(Mounted)),
             ?assertEqual([], idle_writes(Volume, Device)),
             stop(Volume)
     end}.

%% A volume started with no period ticks f2fs_checkpoint_period_ms after
%% its mount: a write made just after the mount is in no checkpoint half
%% that period on, and is in the one the tick took two seconds past it
%% ("What is durable when").
the_default_timer_checkpoints_an_unsynced_write_within_its_period_test_() ->
    {timeout, 60,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             ok = erx_fs_version:init(),
             Device = recorder(Medium),
             {ok, Volume} = erx_f2fs_volume:start_link(window_on(Medium, Device),
                                                       #{shares => ?SHARES, allowance => ?ALLOWANCE, mode => read_write}),
             Mounted = erlang:monotonic_time(millisecond),
             {_Nid, Handle} = file(Volume, root_of(Volume), <<"f">>),
             Bytes = binary:copy(<<16#3c>>, 100),
             ?assertEqual({ok, 100, 0}, erx_f2fs_calls:write(Handle, 0, Bytes, Volume)),
             Early = medium_at(Device, Mounted + ?ERX_F2FS_CHECKPOINT_PERIOD_MS div 2),
             ?assertEqual(V0 + 1, version(Early)),
             After = medium_at(Device, Mounted + ?ERX_F2FS_CHECKPOINT_PERIOD_MS + 2000),
             ?assertEqual(V0 + 2, version(After)),
             ?assertEqual([{[<<"f">>], Bytes}], paths_on(After)),
             stop(Volume)
     end}.

%% Device's medium at monotonic millisecond Time.
medium_at(Device, Time) ->
    timer:sleep(max(0, Time - erlang:monotonic_time(millisecond))),
    {Medium, _Journal} = gen_server:call(Device, journal),
    Medium.

%% A light steady load, one 100-byte write a second to one file for a
%% minute, with a checkpoint each period's worth of writes, as the timer
%% takes one, the block dirty until each ("Dirty file blocks"): the blocks written and the flushes in that minute, at the
%% 30 s period and at f2fs_checkpoint_period_ms, each no more than
%% docs/design-f2fs.md, "Performance", states for those periods, 30 s
%% and 5 s.
the_checkpoint_periods_cost_test_() ->
    {timeout, 120,
     fun() ->
             Costs = [{Seconds, steady_load_cost(Seconds)}
                      || Seconds <- [30, ?ERX_F2FS_CHECKPOINT_PERIOD_MS div 1000]],
             ?debugFmt("blocks written and flushes a minute, by period in s: ~p", [Costs]),
             ?assertMatch([{30, {Blocks30, Flushes30}}, {5, {Blocks5, Flushes5}}]
                            when Blocks30 =< 18 andalso Flushes30 =< 4
                                 andalso Blocks5 =< 108 andalso Flushes5 =< 24, Costs)
     end}.

%% The blocks written and the flushes of steady_load_cost/1's minute at a
%% checkpoint every Seconds writes, one write a second, after the mount
%% checkpoint.
steady_load_cost(Seconds) ->
    Medium = fresh(),
    {Volume, Device} = start_on(Medium, read_write),
    {_Nid, Handle} = file(Volume, root_of(Volume), <<"log">>),
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    {_Medium, Before} = gen_server:call(Device, journal),
    [begin
         ?assertEqual({ok, 100, 0}, erx_f2fs_calls:write(Handle, 0, binary:copy(<<Second>>, 100), Volume)),
         case Second rem Seconds of
             0 -> ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false}));
             _ -> ok
         end
     end || Second <- lists:seq(1, 60)],
    {_Medium1, After} = gen_server:call(Device, journal),
    stop(Volume),
    Minute = lists:nthtail(length(Before), After),
    {lists:sum([length(Blocks) || {write, Blocks} <- Minute]), length([flush || flush <- Minute])}.

%% A read-write volume over Medium whose checkpoint timer runs every
%% Period milliseconds, and its device.
start_timed(Medium, Period) ->
    ok = erx_fs_version:init(),
    Device = recorder(Medium),
    {ok, Volume} = erx_f2fs_volume:start_link(window_on(Medium, Device),
                                              #{shares => ?SHARES, allowance => ?ALLOWANCE, mode => read_write, period => Period}),
    {Volume, Device}.

%% The medium once Device's checkpoint version reaches Version, polled
%% once a timer period for at most 200 periods.
checkpointed(Device, Version) -> checkpointed(Device, Version, 200).

checkpointed(Device, Version, Polls) ->
    {Medium, _Journal} = gen_server:call(Device, journal),
    case version(Medium) of
        V when V >= Version ->
            ?assertEqual(Version, V),
            Medium;
        V when Polls =:= 0 ->
            error({no_checkpoint, Version, V});
        _ ->
            timer:sleep(?TEST_PERIOD),
            checkpointed(Device, Version, Polls - 1)
    end.

%% What Device records while Volume sits idle for ten timer periods; a
%% call to the volume before and after them sees any checkpoint it was
%% taking finished first.
idle_writes(Volume, Device) ->
    _ = erx_f2fs_calls:state(Volume),
    {_Medium, Before} = gen_server:call(Device, journal),
    timer:sleep(10 * ?TEST_PERIOD),
    _ = erx_f2fs_calls:state(Volume),
    {_Medium1, After} = gen_server:call(Device, journal),
    lists:nthtail(length(Before), After).

%% A tick that falls due while a long request runs is taken between that
%% request's steps, not after its answer: a truncate of 200 nodes, four
%% steps whose node reads take longer than the period, leaves a checkpoint
%% that lists nodes its later steps free and holds another file's unsynced
%% write ("What is durable when").
an_overdue_tick_is_taken_between_a_long_requests_steps_test_() ->
    {timeout, 300,
     fun() ->
             {Medium, F} =
                 made_on(fresh(), fun(Volume, Root) ->
                                          {F, H} = file(Volume, Root, <<"f">>),
                                          ok = marked(Volume, H, [{B, 16#77} || B <- sparse_blocks(200)]),
                                          _ = file(Volume, Root, <<"g">>),
                                          F
                                  end),
             {Volume, Device} = start_timed(Medium, 4 * ?TEST_PERIOD),
             {ok, Handle} = erx_f2fs_calls:open(node(Volume, [<<"g">>]), ?ERX_P9_O_RDWR, Volume),
             Written = binary:copy(<<16#3c>>, 1000),
             ?assertEqual({ok, 1000, 0}, erx_f2fs_calls:write(Handle, 0, Written, Volume)),
             {Mounted, _Journal} = gen_server:call(Device, journal),
             #{valid_node_count := Whole} = counts_on(Mounted),
             ok = gen_server:call(Device, {failing, {slow, 10}}),
             Test = self(),
             _ = spawn_link(fun() -> Test ! {truncated, set_attrs({node, F}, #{size => 0}, Volume)} end),
             During = checkpoint_after(Device, version(Mounted)),
             ?assertEqual(ok, receive {truncated, Answer} -> Answer end),
             ok = gen_server:call(Device, {failing, none}),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {Truncated, _} = gen_server:call(Device, journal),
             %% The checkpoint fell between the truncate's steps: it lists
             %% fewer of f's nodes than the mount's, and some the truncate's
             %% last steps free.
             #{valid_node_count := Freed} = counts_on(Truncated),
             ?assertMatch(#{valid_node_count := Held} when Held > Freed andalso Held < Whole, counts_on(During)),
             ?assertEqual(Written, file_on(During, [<<"g">>]))
     end}.

%% A setattr that lowers the size and sets the mode and mtime publishes
%% them in the move that sets the size, so a checkpoint taken between its
%% steps holds the new size with the new mode and mtime, the tree after
%% it, never the new size with the old ones ("The crash rule"): to 0, a
%% setattr change of the size, and into a block a slot holds, the rewrite
%% of that block.
a_checkpoint_between_a_setattrs_steps_holds_all_its_attributes_test_() ->
    [{timeout, 300, fun() -> setattr_checkpointed_between_steps(Size) end} || Size <- [0, 1000 * ?BLOCK + 10]].

setattr_checkpointed_between_steps(Size) ->
    {Medium, F} =
        made_on(fresh(), fun(Volume, Root) ->
                                 {F, H} = file(Volume, Root, <<"f">>),
                                 ok = marked(Volume, H, [{B, 16#77} || B <- sparse_blocks(200)]),
                                 F
                         end),
    {Volume, Device} = start_timed(Medium, 4 * ?TEST_PERIOD),
    {Mounted, _Journal} = gen_server:call(Device, journal),
    #{valid_node_count := Whole} = counts_on(Mounted),
    #{i_mode := OldMode} = inode_on(Mounted, F),
    Mode = 8#600,
    ?assertNotEqual(Mode, OldMode band 8#7777),
    Mtime = 1234567890123456789,
    ok = gen_server:call(Device, {failing, {slow, 10}}),
    Test = self(),
    _ = spawn_link(fun() ->
                           Test ! {set, set_attrs({node, F}, #{size => Size, mode => Mode, mtime => Mtime},
                                                         Volume)}
                   end),
    During = checkpoint_after(Device, version(Mounted)),
    ?assertEqual(ok, receive {set, Answer} -> Answer end),
    ok = gen_server:call(Device, {failing, none}),
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {Set, _} = gen_server:call(Device, journal),
    %% The checkpoint fell between the setattr's steps, and holds every
    %% attribute it sets.
    #{valid_node_count := Freed} = counts_on(Set),
    ?assertMatch(#{valid_node_count := Held} when Held > Freed andalso Held < Whole, counts_on(During)),
    Attributes = fun(#{i_size := S, i_mode := M, i_mtime := Seconds, i_mtime_nsec := Nanos}) ->
                         {S, M band 8#7777, Seconds * 1000000000 + Nanos}
                 end,
    ?assertEqual({Size, Mode, Mtime}, Attributes(inode_on(During, F))),
    ?assertEqual({Size, Mode, Mtime}, Attributes(inode_on(Set, F))).

%% The medium once Device's checkpoint version passes Version, polled once
%% a timer period for at most 200 periods.
checkpoint_after(Device, Version) -> checkpoint_after(Device, Version, 200).

checkpoint_after(Device, Version, Polls) ->
    {Medium, _Journal} = gen_server:call(Device, journal, infinity),
    case version(Medium) of
        V when V > Version -> Medium;
        V when Polls =:= 0 -> error({no_checkpoint, Version, V});
        _ -> timer:sleep(?TEST_PERIOD), checkpoint_after(Device, Version, Polls - 1)
    end.

%%% What a write refuses, cuts and ends

%% Fixture as a read-write view, whose requests take the write path.
%% A read-write view of {Volume, Blocks}, holding no dirty node yet and
%% the checkpoint's counts, as erx_f2fs_core:view/1 gives one at mount.
writable({#{checkpoint := Header} = Volume, Blocks}) ->
    Counts = maps:with([valid_block_count, valid_node_count, valid_inode_count], Header),
    {Volume#{dirty => #{}, counts => Counts, writable => true}, Blocks}.

%% A handle answers only the access it was opened for: a write through one
%% opened to read, appending or not, and a read through one opened only to
%% write answer ebadf. An open for writing or truncation needs the owner's
%% permission bits for its access, as erx_ramfs_core's opens do, whoever
%% opens it.
a_handle_answers_its_access_and_a_write_open_needs_the_owners_bits_test() ->
    {Ino, ReadOnly} = erx_f2fs_core_tests:fixture_file_mode(8#100444),
    {ok, Reader} = requested(writable(ReadOnly), {open, at(writable(ReadOnly), Ino), 0}),
    {ok, Appender} = requested(writable(ReadOnly), {open, at(writable(ReadOnly), Ino), ?ERX_P9_O_APPEND}),
    [?assertEqual({error, ebadf}, requested(writable(ReadOnly), {write, {Handle, 0, <<"x">>}}))
     || Handle <- [Reader, Appender]],
    [?assertEqual({error, eacces}, requested(writable(ReadOnly), {open, at(writable(ReadOnly), Ino), Flags}))
     || Flags <- [?ERX_P9_O_WRONLY, ?ERX_P9_O_RDWR, ?ERX_P9_O_TRUNC]],
    ?assertEqual({error, einval}, requested(writable(ReadOnly), {open, at(writable(ReadOnly), Ino), ?ERX_P9_O_ACCMODE})),
    {Ino, WriteOnly} = erx_f2fs_core_tests:fixture_file_mode(8#100200),
    {ok, Writer} = requested(writable(WriteOnly), {open, at(writable(WriteOnly), Ino), ?ERX_P9_O_WRONLY}),
    ?assertEqual({error, ebadf}, requested(writable(WriteOnly), {read, Writer, 0, 1})),
    ?assertEqual({error, eacces}, requested(writable(WriteOnly), {open, at(writable(WriteOnly), Ino), ?ERX_P9_O_RDWR})),
    {Ino, Owned} = erx_f2fs_core_tests:fixture_file_mode(8#100600),
    {ok, Both} = requested(writable(Owned), {open, at(writable(Owned), Ino), ?ERX_P9_O_RDWR}),
    ?assertMatch({ok, <<_>>}, requested(writable(Owned), {read, Both, 0, 1})).

%% An open to read needs the owner's read bit, as erx_ramfs_core's does, on
%% a read-only volume and a read-write one alike.
an_open_to_read_needs_the_owners_read_bit_test() ->
    {Ino, WriteOnly} = erx_f2fs_core_tests:fixture_file_mode(8#100200),
    [?assertEqual({error, eacces}, requested(View, {open, at(View, Ino), Flags}))
     || View <- [WriteOnly, writable(WriteOnly)], Flags <- [0, ?ERX_P9_O_APPEND]],
    {Ino, Readable} = erx_f2fs_core_tests:fixture_file_mode(8#100400),
    {ok, Reader} = requested(Readable, {open, at(Readable, Ino), 0}),
    ?assertEqual({error, ebadf}, requested(writable(Readable), {write, {Reader, 0, <<"x">>}})).

%% A walk through a directory needs the owner's x bit, as erx_ramfs_core's
%% does, whoever walks: a directory without it, whatever its group's and
%% others' bits, refuses every name, present or not, with eacces before its
%% lookup; a walk from a file answers enotdir first; and a directory with
%% x alone finds the name.
a_walk_needs_the_directorys_search_bit_test() ->
    [?assertEqual({error, eacces}, requested(View, {walk, at(View, Dir), Name}))
     || Mode <- [8#40644, 8#40011],
        {Dir, Shut} <- [erx_f2fs_core_tests:fixture_directory_mode(Mode)],
        View <- [Shut, writable(Shut)], Name <- [<<"zero">>, <<"absent">>]],
    {File, Unsearchable} = erx_f2fs_core_tests:fixture_file_mode(8#100644),
    ?assertEqual({error, enotdir}, requested(Unsearchable, {walk, at(Unsearchable, File), <<"x">>})),
    {Dir, Searchable} = erx_f2fs_core_tests:fixture_directory_mode(8#40100),
    ?assertEqual({error, enoent}, requested(Searchable, {walk, at(Searchable, Dir), <<"absent">>})),
    %% The lookup found "zero": the walk's next step reads its inode, nid 20,
%% which the fixture does not hold.
?assertMatch({failed, 20, _}, requested(Searchable, {walk, at(Searchable, Dir), <<"zero">>})).

%% statfs counts the space the volume offers on a read-write mount, so its
%% free blocks run out when writes answer enospc, and none are free once
%% the volume is past it; a read-only mount counts the checkpoint's user
%% blocks. A main area of 40 one-segment sections offers 40 less the
%% cleaner's 16 sections of 512 blocks each.
statfs_counts_the_space_a_read_write_volume_offers_test() ->
    {_Ino, {Volume, Blocks}} = erx_f2fs_core_tests:fixture_file_mode(8#100644),
    #{superblock := Super, checkpoint := Header} = Volume,
    Offered = (40 - 16) * 512,
    Counted = fun(Valid) ->
                      {Volume#{superblock := Super#{section_count := 40, segs_per_sec := 1},
                               checkpoint := Header#{user_block_count := Offered + 512,
                                                     valid_block_count := Valid}}, Blocks}
              end,
    ?assertEqual(Offered, erx_f2fs_mount:offered(element(1, Counted(0)))),
    Space = fun(View) ->
                    {ok, #{blocks := Total, bfree := Free, bavail := Avail}} = requested(View, statfs),
                    {Total, Free, Avail}
            end,
    ?assertEqual({Offered, Offered - 1000, Offered - 1000}, Space(writable(Counted(1000)))),
    ?assertEqual({Offered, 0, 0}, Space(writable(Counted(Offered + 100)))),
    ?assertEqual({Offered + 512, Offered - 488, Offered - 488}, Space(Counted(1000))),
    ?assertEqual({Offered + 512, 412, 412}, Space(Counted(Offered + 100))).

%% Three writes, each committed by an fsync, read back through the volume
%% after each, and a medium after unmount whose file holds all three: each
%% checkpoint reads the tables and nodes the one before it wrote, which the
%% cache must hold as written.
writes_read_back_across_checkpoints_test_() ->
    {timeout, 300,
     fun() ->
             {Medium, Path, _Mounted, _File} = writable_file(fun any_size/1),
             Old = file_on(Medium, Path),
             {Volume, Device} = start_on(Medium, read_write),
             {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), ?ERX_P9_O_RDWR, Volume),
             New = lists:foldl(fun(Round, Was) ->
                                       Patch = binary:copy(<<Round>>, 100),
                                       At = Round * 1000,
                                       {ok, 100, At} = erx_f2fs_calls:write(Handle, At, Patch, Volume),
                                       ok = erx_f2fs_calls:fsync(Handle, Volume),
                                       Now = overwritten(Was, At, Patch),
                                       ?assertEqual(Now, contents(Volume, Handle)),
                                       Now
                               end, Old, [1, 2, 3]),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             ?assertEqual(New, file_on(After, Path))
     end}.

%% A write needs a node to hold each block's slot, and blocks of the file's
%% own: one reaching a block no node holds, from it or from the block
%% before; one into inline data writes block 0, its bytes below the size
%% merged with the write's, which converts the file.
a_write_makes_the_nodes_a_slot_needs_and_converts_inline_data_test() ->
    {Ino, Block, File} = erx_f2fs_core_tests:fixture_unmapped_file(),
    ?assertMatch({move, {write, Ino, [{Block, _}], _, _}},
                 requested(writable(File), {write, {opened(writable(File), Ino, ?ERX_P9_O_RDWR), Block * ?BLOCK, <<"x">>}})),
    ?assertMatch({move, {write, Ino, [{_, _}, {Block, _}], _, _}},
                 requested(writable(File), {write, {opened(writable(File), Ino, ?ERX_P9_O_RDWR), Block * ?BLOCK - 1, <<"xy">>}})),
    {InlineIno, Inline} = erx_f2fs_core_tests:fixture_inline_file(),
    Block0 = <<"hexlo", 0:((?BLOCK - 5) * 8)>>,
    ?assertMatch({move, {write, InlineIno, [{0, Block0}], 5, {ok, 1, 2}}},
                 requested(writable(Inline), {write, {opened(writable(Inline), InlineIno, ?ERX_P9_O_RDWR), 2, <<"x">>}})).

%% Linux's inline files, planted on an erXos volume, convert to blocks at
%% their first content change (docs/design-f2fs.md, "Directories"): a write
%% inside the inline bytes, one past block 0, a truncate, a raised size and
%% an open with O_TRUNC each leave the file's bytes as a block file holds
%% them, block 0 its old bytes below the size and zeros after them, and a
%% remount reads them back from the file's blocks, the inode inline no
%% more. The emptied file holds no block, only its inode.
inline_files_convert_to_blocks_at_their_first_change_test_() ->
    {timeout, 600,
     fun() ->
             Names = [<<"inside">>, <<"past">>, <<"cut">>, <<"raised">>, <<"emptied">>],
             {Base, Files} = made_on(fresh(), fun(Volume, Root) ->
                                                      [element(1, file(Volume, Root, N)) || N <- Names]
                                              end),
             Hello = <<"hello, world">>,
             Planted = crafted(Base, inline_files_patch([{F, Hello} || F <- Files])),
             ?assert(lists:all(fun(F) -> is_map_key(inline_data, inode_on(Planted, F)) end, Files)),
             ?assertEqual([{[N], Hello} || N <- lists:sort(Names)], paths_on(Planted)),
             {After, _} = made_on(Planted, fun(Volume, Root) ->
                                                   Open = fun(Name) ->
                                                                  {ok, F, _} = erx_f2fs_calls:walk(Root, Name, Volume),
                                                                  {ok, H} = erx_f2fs_calls:open(F, ?ERX_P9_O_RDWR, Volume),
                                                                  {F, H}
                                                          end,
                                                   {_, Inside} = Open(<<"inside">>),
                                                   {ok, 2, 7} = erx_f2fs_calls:write(Inside, 7, <<"WO">>, Volume),
                                                   {_, Past} = Open(<<"past">>),
                                                   {ok, 1, 5000} = erx_f2fs_calls:write(Past, 5000, <<"!">>, Volume),
                                                   {Cut, _} = Open(<<"cut">>),
                                                   ok = set_attrs({node, Cut}, #{size => 4}, Volume),
                                                   {Raised, _} = Open(<<"raised">>),
                                                   ok = set_attrs({node, Raised}, #{size => 20}, Volume),
                                                   {ok, Emptied, _} = erx_f2fs_calls:walk(Root, <<"emptied">>, Volume),
                                                   {ok, _} = erx_f2fs_calls:open(Emptied, ?ERX_P9_O_RDWR bor ?ERX_P9_O_TRUNC, Volume)
                                           end),
             Expected = [{[<<"cut">>], <<"hell">>},
                         {[<<"emptied">>], <<>>},
                         {[<<"inside">>], <<"hello, WOrld">>},
                         {[<<"past">>], <<Hello/binary, 0:((5000 - byte_size(Hello)) * 8), "!">>},
                         {[<<"raised">>], <<Hello/binary, 0:64>>}],
             ?assertEqual(Expected, paths_on(After)),
             ?assert(lists:all(fun(F) -> is_map_key(addresses, inode_on(After, F)) end, Files)),
             ?assertMatch(#{i_blocks := 1, i_size := 0}, inode_on(After, lists:last(Files)))
     end}.

%% A Linux inline directory at i_dir_level 2, planted on an erXos volume
%% with the entries erXos gave it, converts to a level-0 block directory
%% at its first change (docs/design-f2fs.md, "Directories"): every entry
%% keeps its position and is found in its hash's bucket, the new name
%% among them. At level 2 some entry's level-0 bucket is not block 0's, so
%% a conversion that kept the level would lose it.
an_inline_directory_converts_with_every_entry_in_its_hash_bucket_test_() ->
    {timeout, 600,
     fun() ->
             Names = [<<"n", D>> || D <- "01234567"],
             ?assert(lists:any(fun(N) -> erx_f2fs_codec:dentry_hash(N) rem 4 =/= 0 end, Names)),
             {Base, Dir} = made_on(fresh(), fun(Volume, Root) ->
                                                    D = directory(Volume, Root, <<"d">>),
                                                    _ = [file(Volume, D, N) || N <- Names],
                                                    D
                                            end),
             Planted = crafted(Base, inline_directory_patch(Dir, 2)),
             ?assertMatch(#{inline_dentries := _, i_dir_level := 2}, inode_on(Planted, Dir)),
             Expected = [{[<<"d">>], directory} | [{[<<"d">>, N], <<>>} || N <- Names]],
             ?assertEqual(Expected, paths_on(Planted)),
             Positions = positions_on(Planted, Dir),
             {After, _} = made_on(Planted, fun(Volume, Root) ->
                                                   {ok, D, _} = erx_f2fs_calls:walk(Root, <<"d">>, Volume),
                                                   file(Volume, D, <<"new">>)
                                           end),
             ?assertEqual(lists:sort([{[<<"d">>, <<"new">>], <<>>} | Expected]), paths_on(After)),
             ?assertMatch(#{i_dir_level := 0, i_size := ?BLOCK, addresses := _}, inode_on(After, Dir)),
             ?assertEqual(Positions, lists:keydelete(<<"new">>, 1, positions_on(After, Dir)))
     end}.

%% A patch that rewrites each empty file of Contents, {Node, Bytes} each,
%% as an inline file holding Bytes, as Linux writes a small file ([F 48]).
inline_files_patch(Contents) ->
    fun(Core, Read) ->
            #{superblock := Super} = View = erx_f2fs_core:view(Core),
            lists:foldl(fun({Node, Bytes}, Patched) ->
                                Ino = nid(Node),
                                Inode = Read(fun(Given) -> erx_f2fs_core:inode(View, Ino, Given) end),
                                {ok, Inline} = erx_f2fs_codec:inline_data(Super, Inode#{i_size := byte_size(Bytes)},
                                                                          Bytes),
                                erx_f2fs_core:put_node(Patched, Ino, {inode, Inline})
                        end, Core, Contents)
    end.

%% A patch that rewrites directory Node, which erXos made with one dentry
%% block, as a Linux inline directory at i_dir_level Level holding the same
%% entries at the same slots ([F 48], [F 59]): its block freed, INLINE_DENTRY
%% set, and with it the 50 words of inline xattr area the flag reserves.
inline_directory_patch(Node, Level) ->
    Ino = nid(Node),
    fun(Core, Read) ->
            View = erx_f2fs_core:view(Core),
            #{i_inline := Flags, i_extra_isize := Extra, i_blocks := Held} = Inode =
                Read(fun(Given) -> erx_f2fs_core:inode(View, Ino, Given) end),
            {Entries, done} = Read(fun(Given) -> erx_f2fs_core:readdir(View, Inode, 0, Given) end),
            Freed = Read(fun(Given) ->
                                 erx_f2fs_core:set_slot(erx_f2fs_core:put_node(Core, Ino, {inode, Inode}),
                                                        Ino, 0, ?ERX_F2FS_NULL_ADDR, Given)
                         end),
            Bytes = 4 * (?ERX_F2FS_ADDRS_PER_INODE - ?ERX_F2FS_INLINE_XATTR_WORDS - 1) - Extra,
            Slots = erx_f2fs_codec:dentry_slots(Bytes),
            RecordsAt = Bytes - Slots * (?ERX_F2FS_DIR_ENTRY_SIZE + ?ERX_F2FS_NAME_SLOT_SIZE),
            Area = erx_f2fs_codec_tests:dentry_area(Bytes, {(Slots + 7) div 8, RecordsAt,
                                                            RecordsAt + ?ERX_F2FS_DIR_ENTRY_SIZE * Slots},
                                                    [{At, Name, To, Hash} || #{position := At, name := Name, ino := To,
                                                                               hash_code := Hash} <- Entries]),
            Inline = (maps:remove(addresses, Inode))#{i_inline := Flags bor ?ERX_F2FS_INLINE_DENTRY,
                                                      inline_dentries => Area,
                                                      inline_xattr := <<0:(?ERX_F2FS_INLINE_XATTR_WORDS * 32)>>,
                                                      i_dir_level := Level, i_blocks := Held - 1},
            erx_f2fs_core:put_node(Freed, Ino, {inode, Inline})
    end.

%% Node's inode on Medium, as a mount reads it.
inode_on({Partition, Blocks}, Node) ->
    Image = image(Partition, Blocks),
    {ok, Mounted} = mounted(Image),
    {ok, Inode} = direct(Image, Mounted, fun(B) -> erx_f2fs_core:inode(Mounted, nid(Node), B) end),
    Inode.

%% Directory Node's entries on Medium, {Name, Position} each, sorted.
positions_on({Partition, Blocks} = Medium, Node) ->
    Image = image(Partition, Blocks),
    {ok, Mounted} = mounted(Image),
    {ok, {Entries, done}} = direct(Image, Mounted, fun(B) -> erx_f2fs_core:readdir(Mounted, inode_on(Medium, Node), 0, B) end),
    lists:sort([{Name, At} || #{name := Name, position := At} <- Entries]).

%% A write through a handle opened with O_APPEND lands at the file's end,
%% whatever offset it names and whatever the medium held past the size, and
%% answers the offset it wrote at; a write that starts past the block
%% holding the size reads zeros between; an open with O_TRUNC empties the
%% file.
a_read_write_volume_appends_and_fills_gaps_with_zeros_test() ->
    {{Partition, Blocks} = Clean, Path, Mounted, {Nid, Size}} =
        writable_file(fun(S) -> S rem ?BLOCK > 0 andalso S rem ?BLOCK < ?BLOCK - 200 end),
    {ok, Inode} = direct(image(Partition, Blocks), Mounted, fun(B) -> erx_f2fs_core:inode(Mounted, Nid, B) end),
    {ok, {_, _, Tail}} = direct(image(Partition, Blocks), Mounted,
                                fun(B) -> erx_f2fs_core:slot(Mounted, Inode, Size div ?BLOCK, B) end),
    Kept = Size rem ?BLOCK,
    Medium = landed(Clean, [{Tail, <<(binary:part(block(Clean, Tail), 0, Kept))/binary,
                                     (binary:copy(<<16#5a>>, ?BLOCK - Kept))/binary>>}]),
    Old = file_on(Medium, Path),
    {Volume, _Device} = start_on(Medium, read_write),
    File = node(Volume, Path),
    {ok, Handle} = erx_f2fs_calls:open(File, ?ERX_P9_O_RDWR, Volume),
    At = (Size div ?BLOCK + 2) * ?BLOCK + 10,
    ?assertEqual({ok, 1, At}, erx_f2fs_calls:write(Handle, At, <<"x">>, Volume)),
    Gapped = overwritten(Old, At, <<"x">>),
    ?assertEqual(Gapped, contents(Volume, Handle)),
    {ok, Appends} = erx_f2fs_calls:open(File, ?ERX_P9_O_RDWR bor ?ERX_P9_O_APPEND, Volume),
    {ok, Also} = erx_f2fs_calls:open(File, ?ERX_P9_O_WRONLY bor ?ERX_P9_O_APPEND, Volume),
    ?assertEqual({ok, 3, At + 1}, erx_f2fs_calls:write(Appends, 0, <<"abc">>, Volume)),
    ?assertEqual({ok, 2, At + 4}, erx_f2fs_calls:write(Also, 7, <<"de">>, Volume)),
    ?assertEqual({ok, 0, At + 6}, erx_f2fs_calls:write(Also, 0, <<>>, Volume)),
    ?assertEqual(<<Gapped/binary, "abcde">>, contents(Volume, Appends)),
    {ok, Truncated} = erx_f2fs_calls:open(File, ?ERX_P9_O_RDWR bor ?ERX_P9_O_TRUNC, Volume),
    ?assertEqual(<<>>, contents(Volume, Truncated)),
    ?assertMatch({ok, #{size := 0}}, erx_f2fs_calls:getattr(File, Volume)),
    stop(Volume).

%% The bytes of the size's block past the size read as zeros, whatever the
%% medium holds there, so a write past the size within that block shows
%% nothing of what the block held beyond its file; and a write takes at
%% most 64 blocks from its first, answering the bytes it took.
a_write_reads_zeros_past_the_size_and_is_cut_at_64_blocks_test_() ->
    {timeout, 300,
     fun() ->
             {{Partition, Blocks} = Clean, Path, Mounted, {Nid, Size}} =
                 writable_file(fun(S) -> S rem ?BLOCK > 0 andalso S rem ?BLOCK < ?BLOCK - 200 end),
             Image = image(Partition, Blocks),
             {ok, Inode} = direct(Image, Mounted, fun(B) -> erx_f2fs_core:inode(Mounted, Nid, B) end),
             {ok, {_, _, Tail}} = direct(Image, Mounted, fun(B) -> erx_f2fs_core:slot(Mounted, Inode, Size div ?BLOCK, B) end),
             Kept = Size rem ?BLOCK,
             Medium = landed(Clean, [{Tail, <<(binary:part(block(Clean, Tail), 0, Kept))/binary,
                                              (binary:copy(<<16#5a>>, ?BLOCK - Kept))/binary>>}]),
             Old = file_on(Medium, Path),
             {Volume, _Device} = start_on(Medium, read_write),
             {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), ?ERX_P9_O_RDWR, Volume),
             ?assertEqual({ok, 4, Size + 100}, erx_f2fs_calls:write(Handle, Size + 100, <<"tail">>, Volume)),
             Tailed = overwritten(Old, Size + 100, <<"tail">>),
             ?assertEqual(Tailed, contents(Volume, Handle)),
             Long = binary:copy(<<16#e7>>, 65 * ?BLOCK),
             ?assertEqual({ok, 64 * ?BLOCK - 100, 100}, erx_f2fs_calls:write(Handle, 100, Long, Volume)),
             ?assertEqual(overwritten(Tailed, 100, binary:part(Long, 0, 64 * ?BLOCK - 100)),
                          contents(Volume, Handle)),
             stop(Volume)
     end}.

%% A write's first step needs the old contents only of a partial first or
%% last block whose bytes it keeps, the count docs/design-f2fs.md's
%% "Operations" states: over a file's first two blocks an aligned
%% overwrite of one or both reads no old data block, one with a partial
%% head only or a partial tail only reads that edge's block, one with both
%% reads both, and one inside a single block reads it once; a write from
%% the start of the block holding the size to past the size reads none,
%% the edge it keeps lying past the size; an edge the epoch holds dirty
%% reads no block, its dirty value its old bytes. The step makes dirty exactly
%% the blocks the write covers, each holding the file's old bytes wherever the
%% write does not cover them and zeros past the size.
a_write_reads_only_the_partial_edges_it_keeps_test_() ->
    {timeout, 300,
     fun() ->
             {{_Partition, Blocks} = Medium, _Path, Mounted, {Nid, Size}} =
                 writable_file(fun(S) -> S rem ?BLOCK > 0 andalso S < 16 * ?BLOCK end),
             Sized = Size div ?BLOCK,
             {ok, State} = on_medium(Medium, Mounted, fun(B) -> erx_f2fs_core:state(Mounted, ?ERX_F2FS_DIRTY_BYTES, B) end),
             View = erx_f2fs_core:view(State),
             {ok, Inode} = on_medium(Medium, Mounted, fun(B) -> erx_f2fs_core:inode(View, Nid, B) end),
             Data = [Address || Block <- [0, 1, Sized],
                                {ok, {_, _, Address}} <- [on_medium(Medium, Mounted,
                                                                    fun(B) -> erx_f2fs_core:slot(View, Inode, Block, B) end)]],
             ?assertMatch([_, _, _], [A || A <- Data, A =/= ?ERX_F2FS_NULL_ADDR, A =/= ?ERX_F2FS_NEW_ADDR]),
             {ok, Old} = on_medium(Medium, Mounted, fun(B) -> erx_f2fs_core:read(View, Inode, 0, Size, B) end),
             ReadsOver = fun(Over, Contents) ->
                                 Handle = opened({Over, Blocks}, Nid, ?ERX_P9_O_RDWR),
                                 fun(Offset, Length) ->
                                         Bytes = binary:copy(<<16#c3>>, Length),
                                         {{write, Nid, Writes, _, _}, Needed} =
                                             needed(Over, Blocks, {write, {Handle, Offset, Bytes}}),
                                         Merged = <<(overwritten(Contents, Offset, Bytes))/binary, 0:(?BLOCK * 8)>>,
                                         ?assertEqual([{B, binary:part(Merged, B * ?BLOCK, ?BLOCK)}
                                                       || B <- lists:seq(Offset div ?BLOCK, (Offset + Length - 1) div ?BLOCK)],
                                                      Writes),
                                         length([A || A <- Needed, lists:member(A, Data)])
                                 end
                         end,
             Reads = ReadsOver(View, Old),
             ?assertEqual([{aligned_two, 0}, {aligned_one, 0}, {head_only, 1}, {tail_only, 1}, {both, 2},
                           {inside_one, 1}, {past_size, 0}],
                          [{aligned_two, Reads(0, 2 * ?BLOCK)}, {aligned_one, Reads(?BLOCK, ?BLOCK)},
                           {head_only, Reads(100, 2 * ?BLOCK - 100)}, {tail_only, Reads(0, 2 * ?BLOCK - 100)},
                           {both, Reads(100, 2 * ?BLOCK - 200)}, {inside_one, Reads(100, 200)},
                           {past_size, Reads(Sized * ?BLOCK, Size rem ?BLOCK + 1)}]),
             %% An edge the epoch holds dirty is kept from its dirty value, so
             %% the write reads no block for it: over a dirty block 0, a write
             %% with a partial head there reads nothing, and one whose tail lies
             %% in the clean block 1 reads that block alone.
             Dirty0 = binary:copy(<<16#5a>>, ?BLOCK),
             {ok, {_, Dirtied}} = on_medium(Medium, Mounted,
                                            fun(B) -> erx_f2fs_core:write(State, Nid, [{0, Dirty0}], Size, 0, B) end),
             DirtyReads = ReadsOver(erx_f2fs_core:view(Dirtied), overwritten(Old, 0, Dirty0)),
             ?assertEqual([{dirty_head, 0}, {dirty_inside, 0}, {dirty_head_clean_tail, 1}],
                          [{dirty_head, DirtyReads(100, ?BLOCK - 100)}, {dirty_inside, DirtyReads(100, 200)},
                           {dirty_head_clean_tail, DirtyReads(100, 2 * ?BLOCK - 200)}])
     end}.

%% A truncate into a file whose blocks past the new size are dirty, a
%% rewrite over checkpointed blocks and a write into a hole past a gap,
%% drops them, and keeps the block holding the size with zeros past it: an
%% extension then reads zeros there, before the checkpoint that drains the
%% rest and after it. i_blocks and valid_block_count count the file's own
%% blocks at each step, through the writes into holes, the rewrites, the
%% truncate and the drain (docs/design-f2fs.md, "Dirty file blocks").
a_truncate_past_dirty_blocks_then_an_extension_reads_zeros_test_() ->
    {timeout, 300,
     fun() ->
             {Volume, _Device} = start_on(fresh(), read_write),
             {F, Handle} = file(Volume, root_of(Volume), <<"f">>),
             #{valid_block_count := Fresh} = counts(Volume),
             Held = fun(Data) ->
                            {ok, #{blocks := Sectors}} = erx_f2fs_calls:getattr(F, Volume),
                            ?assertEqual({1 + Data, Fresh + Data},
                                         {Sectors div (?BLOCK div 512), maps:get(valid_block_count, counts(Volume))})
                    end,
             Fill = fun(K, Length) -> binary:copy(<<K>>, Length) end,
             ?assertMatch({ok, _, 0}, erx_f2fs_calls:write(Handle, 0, Fill(1, 4 * ?BLOCK), Volume)),
             Held(4),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             ?assertMatch({ok, _, ?BLOCK}, erx_f2fs_calls:write(Handle, ?BLOCK, Fill(2, 2 * ?BLOCK), Volume)),
             Held(4),
             ?assertMatch({ok, _, _}, erx_f2fs_calls:write(Handle, 6 * ?BLOCK, Fill(3, ?BLOCK), Volume)),
             Held(5),
             ?assertEqual(ok, set_attrs({node, F}, #{size => ?BLOCK + 100}, Volume)),
             Held(2),
             ?assertEqual(ok, set_attrs({node, F}, #{size => 8 * ?BLOCK}, Volume)),
             Extended = [Fill(1, ?BLOCK), <<(Fill(2, 100))/binary, 0:((?BLOCK - 100) * 8)>>
                         | [<<0:(?BLOCK * 8)>> || _ <- lists:seq(2, 7)]],
             ?assertEqual(Extended, [block_at(Volume, Handle, B) || B <- lists:seq(0, 7)]),
             Held(2),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             ?assertEqual(Extended, [block_at(Volume, Handle, B) || B <- lists:seq(0, 7)]),
             Held(2),
             stop(Volume)
     end}.

%% Request's moves over View, each step's needs answered from the block map
%% Blocks over a fresh metadata cache: its first move that is not a step,
%% and every address its steps needed, in the order they asked, an address
%% asked twice listed twice.
needed(View, Blocks, Request) ->
    Reader = erx_f2fs_request:reader(View, fun(_Nid) -> 1 end),
    needed_moves(erx_f2fs_request:start(Request, Reader), View, Reader, Blocks, []).

needed_moves({then, Step}, View, Reader, Blocks, Needed) ->
    {Move, Asked} = needed_blocks(fun(Cache) -> Step(Reader, Cache) end, erx_f2fs_cached:cache(View), Blocks, []),
    needed_moves(Move, View, Reader, Blocks, Needed ++ Asked);
needed_moves(Move, _View, _Reader, _Blocks, Needed) ->
    {Move, Needed}.

needed_blocks(Step, Cache, Blocks, Asked) ->
    case Step(Cache) of
        {need, Needs} ->
            lists:foreach(fun({Address, _Kind} = Need) ->
                                  erx_blk_cache:admit(Cache, Need, maps:get(Address, Blocks, <<0:(?BLOCK * 8)>>))
                          end, Needs),
            needed_blocks(Step, Cache, Blocks, Asked ++ [Address || {Address, _Kind} <- Needs]);
        Move ->
            {Move, Asked}
    end.

%% A file's version, getattr's data_version with its valid bit, is drawn
%% from the domain's counter and changes with the file's data or size: a
%% write, a truncate by a setattr or an open, and, for a directory, a
%% change to its entries; a read, a setattr of the mode alone and a rename
%% of the file leave it. Every qid answered for the file carries its low
%% 32 bits, the qid of an open that truncates included, and a remount
%% gives the volume's files versions no earlier mount answered.
a_files_version_follows_its_data_and_size_test() ->
    ok = erx_fs_version:init(),
    {Volume, Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {F, FH} = file(Volume, Root, <<"f">>),
    Version = fun data_version/2,
    Made = Version(Volume, F),
    ?assert(Made > 0),
    {ok, 3, 0} = erx_f2fs_calls:write(FH, 0, <<"abc">>, Volume),
    Written = Version(Volume, F),
    ?assertNotEqual(Made, Written),
    {ok, <<"abc">>} = erx_f2fs_calls:read(FH, 0, 16, Volume),
    ?assertEqual(Written, Version(Volume, F)),
    ok = set_attrs({node, F}, #{mode => 8#600}, Volume),
    ?assertEqual(Written, Version(Volume, F)),
    ok = set_attrs({node, F}, #{size => 1}, Volume),
    Truncated = Version(Volume, F),
    ?assertNotEqual(Written, Truncated),
    RootBefore = Version(Volume, Root),
    ok = erx_f2fs_calls:rename(Root, <<"f">>, Root, <<"g">>, Volume),
    ?assertEqual(Truncated, Version(Volume, F)),
    Renamed = Version(Volume, Root),
    ?assertNotEqual(RootBefore, Renamed),
    _ = directory(Volume, Root, <<"d">>),
    ?assertNotEqual(Renamed, Version(Volume, Root)),
    {ok, F, {_, OpenLow, _}, _Handle} =
        erx_f2fs_calls:make(Root, <<"g">>, {file, 8#644, ?ERX_P9_O_RDWR bor ?ERX_P9_O_TRUNC}, Volume),
    Emptied = Version(Volume, F),
    ?assertNotEqual(Truncated, Emptied),
    ?assertEqual(Emptied band 16#ffffffff, OpenLow),
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {After, _Journal} = gen_server:call(Device, journal),
    {Again, _} = start_on(After, read_only),
    ?assert(Version(Again, node(Again, [<<"g">>])) > Emptied),
    stop(Again).

%% A rename that moves a directory to another parent rewrites the moved
%% directory's ".." entry, so the moved directory draws a new version, as
%% both parents do.
a_moved_directorys_version_follows_its_parent_entry_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    A = directory(Volume, Root, <<"a">>),
    B = directory(Volume, Root, <<"b">>),
    D = directory(Volume, A, <<"d">>),
    Before = [data_version(Volume, Node) || Node <- [A, B, D]],
    ok = erx_f2fs_calls:rename(A, <<"d">>, B, <<"d">>, Volume),
    After = [data_version(Volume, Node) || Node <- [A, B, D]],
    ?assertEqual([], [Old || {Old, New} <- lists:zip(Before, After), Old =:= New]),
    stop(Volume).

%% A volume keeps the versions of at most f2fs_versions_max files apart from
%% its mount's: writing as many files as that, after the makes that change
%% only their directory, empties what it keeps at the last write, and
%% through it every write still gives the file it changed a version above
%% any it had, as files no step since changed take one too ("Nodes and
%% identity"). The bound has no observable but the volume's own state, so
%% the case reads the size of what it keeps from there.
a_volumes_kept_versions_stay_bounded_test_() ->
    {timeout, 600,
     fun() ->
             {Volume, _Device} = start_on(fresh(), read_write),
             Root = root_of(Volume),
             Kept = fun() -> #{versions := {_Stamp, Changed}} = erx_f2fs_calls:state(Volume), map_size(Changed) end,
             Files = [file(Volume, Root, <<"f", (integer_to_binary(I))/binary>>)
                      || I <- lists:seq(1, ?ERX_F2FS_VERSIONS_MAX)],
             ?assertEqual(1, Kept()),
             Made = data_version(Volume, Root),
             Written = [begin
                            Before = data_version(Volume, F),
                            ?assertEqual({ok, 1, 0}, erx_f2fs_calls:write(Handle, 0, <<"x">>, Volume)),
                            After = data_version(Volume, F),
                            ?assert(After > Before),
                            {After, Kept()}
                        end || {F, Handle} <- Files],
             {[FirstWritten | _], Sizes} = lists:unzip(Written),
             ?assertEqual(?ERX_F2FS_VERSIONS_MAX, lists:max(Sizes)),
             ?assertEqual(0, lists:last(Sizes)),
             [{First, FirstHandle} | _] = Files,
             ?assert(data_version(Volume, Root) > Made),
             Renewed = data_version(Volume, First),
             ?assert(Renewed > FirstWritten),
             ?assertEqual({ok, 1, 1}, erx_f2fs_calls:write(FirstHandle, 1, <<"y">>, Volume)),
             ?assert(data_version(Volume, First) > Renewed),
             stop(Volume)
     end}.

%% A file the volume has not changed since its mount has the mount's
%% version, a new file among them, even when its nid was a changed file's
%% that was freed: the freed file's version leaves with its reap, and the
%% two files' qids differ by their i_generations, each its epoch's
%% (docs/design-f2fs.md, "Inodes").
a_reused_nid_takes_the_mounts_version_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {K, _KH} = file(Volume, Root, <<"k">>),
    Stamp = data_version(Volume, K),
    {F, FH} = file(Volume, Root, <<"f">>),
    {ok, 3, 0} = erx_f2fs_calls:write(FH, 0, <<"abc">>, Volume),
    ?assertNotEqual(Stamp, data_version(Volume, F)),
    ok = erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume),
    [ok = erx_f2fs_calls:Release(Held, Volume) || {Release, Held} <- [{clunk, FH}, {forget, F}]],
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    {G, _} = file(Volume, Root, <<"g">>),
    ?assertEqual(nid(F), nid(G)),
    ?assertEqual(Stamp, data_version(Volume, G)),
    stop(Volume).

%% A create on a volume whose NAT leaves one nid free, once the file that
%% took it is unlinked and reaped: the one free nid waits for the next
%% commit, so the create checkpoints, which returns it to the pool, and
%% runs again, taking it (docs/design-f2fs.md, "The volume state"). Before
%% the freeing the create answers enospc, as no nid waits. A volume that
%% answered enospc while a freed nid waited would refuse the second create.
a_create_short_of_nids_takes_a_freed_one_after_a_checkpoint_test() ->
    {Partition, Blocks} = fresh(),
    Free = 1000,
    {Volume, Device} = start_on({Partition, erx_f2fs_cached:nat_free(Partition, Blocks, [Free])}, read_write),
    Root = root_of(Volume),
    {F, FH} = file(Volume, Root, <<"f">>),
    ?assertEqual(Free, nid(F)),
    ?assertEqual({error, enospc}, erx_f2fs_calls:make(Root, <<"g">>, {file, 8#644, ?ERX_P9_O_RDWR}, Volume)),
    ok = erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume),
    [ok = erx_f2fs_calls:Release(Held, Volume) || {Release, Held} <- [{clunk, FH}, {forget, F}]],
    {Freed, _} = gen_server:call(Device, journal),
    {G, _} = file(Volume, Root, <<"g">>),
    ?assertEqual(Free, nid(G)),
    {Committed, _} = gen_server:call(Device, journal),
    ?assertEqual(version(Freed) + 1, version(Committed)),
    stop(Volume).

%% A volume whose checkpoint version is 2^64 - 1 mounts read-write and
%% commits version 0, its successor modulo 2^64, which a later mount takes
%% as the newer pack, and goes on committing (docs/design-f2fs.md, "Mount",
%% [F 22]). A plan that wrote the version plus one unwrapped would pass the
%% field's 64 bits, which the encoder refuses, ending the volume at its
%% mount checkpoint.
a_volume_at_the_last_version_commits_the_wrapped_one_test() ->
    {Volume, Device} = start_on(at_version(fresh(), 1 bsl 64 - 1), read_write),
    {Mounted, _} = gen_server:call(Device, journal),
    ?assertEqual(0, version(Mounted)),
    _ = file(Volume, root_of(Volume), <<"f">>),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    {Committed, _} = gen_server:call(Device, journal),
    ?assertEqual(1, version(Committed)),
    stop(Volume),
    {Remounted, _} = start_on(Committed, read_only),
    ?assertEqual({ok, [<<"f">>]}, listed(Remounted, root_of(Remounted))),
    stop(Remounted).

%% Medium with each valid checkpoint pack's header and its copy at the
%% pack's end re-encoded at Version, the older pack at Version - 1, so the
%% newer pack stays the one a mount chooses.
at_version({Partition, Blocks} = Medium, Version) ->
    #{superblock := #{cp_blkaddr := First, cp_payload := Payload} = Super,
      checkpoint := #{checkpoint_ver := Chosen}} = mount_of(Medium),
    Packs = [{Start, Header}
             || Start <- [First, First + 512],
                {ok, Header} <- [erx_f2fs_codec:checkpoint(Super, block(Medium, Start),
                                                          [block(Medium, A) || A <- lists:seq(Start + 1, Start + Payload)])]],
    Rewritten = fun({Start, #{checkpoint_ver := Was, cp_pack_total_block_count := Total} = Header}, In) ->
                        Ver = case Was of
                                  Chosen -> Version;
                                  _ -> Version - 1
                              end,
                        {Block, _Payload} = erx_f2fs_codec:encode_checkpoint(Super, Header#{checkpoint_ver := Ver}),
                        In#{Start => Block, Start + Total - 1 => Block}
                end,
    {Partition, lists:foldl(Rewritten, Blocks, Packs)}.

%% A volume frees as many files as it is asked to and serves on, whether
%% the mount found them or made them: nothing it keeps grows with the
%% files it frees (docs/design-f2fs.md, "The volume state"). Two files the
%% mount found and one it made are freed across two checkpoints, and the
%% volume still answers and commits. A volume that kept an entry for each
%% file it freed, bounded by a share, would end at the checkpoint past
%% the share, ending a life no bound of the design ends.
freeing_files_leaves_the_volume_serving_test() ->
    Found = made_files(fresh(), [<<"a">>, <<"b">>]),
    {Volume, _Device} = start_on(Found, read_write),
    Root = root_of(Volume),
    Freed = fun(Name, Node) ->
                    ok = erx_f2fs_calls:forget(Node, Volume),
                    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, Name, file, Volume))
            end,
    Freed(<<"a">>, node(Volume, [<<"a">>])),
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    Freed(<<"b">>, node(Volume, [<<"b">>])),
    {C, CH} = file(Volume, Root, <<"c">>),
    ok = erx_f2fs_calls:clunk(CH, Volume),
    Freed(<<"c">>, C),
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    ?assertEqual({ok, []}, listed(Volume, Root)),
    stop(Volume).

%% An open's hold is its handle, never its caller (docs/design-f2fs.md, "The
%% interface", Holds): one process opens a file twice and the file is
%% unlinked; a second clunk of the first handle releases nothing, so the
%% second handle still reads it. A hold taken then keeps the file alone once
%% the second handle is clunked and its node forgotten: getattr answers it,
%% and its freeing starts at the hold's clunk. A volume that counted an
%% open's hold by process and node would let the repeated clunk release the
%% second open's hold, whose read would answer estale.
an_opens_hold_is_its_handle_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {F, First} = file(Volume, Root, <<"f">>),
    {ok, _, _} = erx_f2fs_calls:write(First, 0, <<"kept">>, Volume),
    {ok, Second} = erx_f2fs_calls:open(F, 0, Volume),
    ok = erx_f2fs_calls:forget(F, Volume),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume)),
    ok = erx_f2fs_calls:clunk(First, Volume),
    ok = erx_f2fs_calls:clunk(First, Volume),
    ?assertEqual({ok, <<"kept">>}, erx_f2fs_calls:read(Second, 0, 4, Volume)),
    {ok, Held} = erx_f2fs_calls:hold(F, Volume),
    ?assertEqual({error, ebadf}, erx_f2fs_calls:read(Held, 0, 4, Volume)),
    ok = erx_f2fs_calls:clunk(Second, Volume),
    ok = erx_f2fs_calls:forget(F, Volume),
    ?assertMatch({ok, #{}}, erx_f2fs_calls:getattr(F, Volume)),
    ok = erx_f2fs_calls:clunk(Held, Volume),
    ?assertEqual({error, estale}, erx_f2fs_calls:getattr(F, Volume)),
    stop(Volume).

%% A file the mount found whose i_generation a later epoch of the mount's
%% life could give retires its nid when it is freed: a create after the
%% freeing and the commit that records it does not take the nid, so no
%% new file repeats the freed file's qid path (docs/design-f2fs.md,
%% "Inodes"). A file the mount made returns its nid at that commit
%% (a_reused_nid_takes_the_mounts_version_test). A volume that returned
%% every freed nid would hand the found file's nid to the create.
a_found_file_freed_retires_its_nid_test() ->
    Found = made_files(fresh(), [<<"f">>]),
    {Volume, _Device} = start_on(Found, read_write),
    Root = root_of(Volume),
    F = node(Volume, [<<"f">>]),
    ok = erx_f2fs_calls:forget(F, Volume),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume)),
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    {G, _} = file(Volume, Root, <<"g">>),
    ?assertNotEqual(nid(F), nid(G)),
    stop(Volume).

%% A volume whose only free nids are retired ones ends after the commit
%% of the step that finds no nid, as at its other bounds, and the next mount
%% takes the nids again (docs/design-f2fs.md, "The volume state"): on a
%% NAT that leaves one nid free, a file made there in an earlier mount is
%% freed, a create finds no nid, the volume checkpoints and ends with eio,
%% and a later mount's create takes the nid. A volume that returned the
%% retired nid would serve the create; one that answered enospc would
%% refuse a create the next mount serves.
a_volume_short_of_all_but_retired_nids_ends_test() ->
    {Partition, Blocks} = fresh(),
    Free = 1000,
    Found = made_files({Partition, erx_f2fs_cached:nat_free(Partition, Blocks, [Free])}, [<<"f">>]),
    {Volume, Device} = start_on(Found, read_write),
    unlink(Volume),
    Root = root_of(Volume),
    F = node(Volume, [<<"f">>]),
    ?assertEqual(Free, nid(F)),
    ok = erx_f2fs_calls:forget(F, Volume),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume)),
    {Before, _} = gen_server:call(Device, journal),
    Monitor = monitor(process, Volume),
    ?assertEqual({error, eio}, erx_f2fs_calls:make(Root, <<"g">>, {file, 8#644, ?ERX_P9_O_RDWR}, Volume)),
    receive {'DOWN', Monitor, process, Volume, Why} -> ?assertEqual(eio, Why) after 5000 -> error(alive) end,
    {After, _} = gen_server:call(Device, journal),
    ?assertEqual(version(Before) + 1, version(After)),
    unlink(Device),
    exit(Device, kill),
    {Remounted, _} = start_on(After, read_write),
    RemountedRoot = root_of(Remounted),
    ?assertEqual({ok, []}, listed(Remounted, RemountedRoot)),
    {G, _} = file(Remounted, RemountedRoot, <<"g">>),
    ?assertEqual(Free, nid(G)),
    stop(Remounted).

%% A file block in the first direct node below a file's first indirect
%% node: past the address array's 920 blocks with E = 3 and the two
%% direct nodes' 2 x 1018 (docs/design-f2fs.md, "Inodes").
-define(INDIRECT_BLOCK, 3000).

%% A step that needs more nids than the pool holds, in a life whose other
%% free nids are retired, ends the volume after a commit as when the pool
%% is empty, and the next mount serves the step (docs/design-f2fs.md, "The
%% volume state"): on a NAT that leaves three nids free, two files made
%% there in an earlier mount take two, one of them is freed, retiring its
%% nid, and a write to the other at a block below its first indirect node
%% needs two nids, the indirect node's and its direct node's, with one in
%% the pool. A volume that refused the write enospc would refuse it in
%% every later epoch of the life, though the next mount serves it.
a_step_short_of_nids_with_some_retired_ends_the_volume_test() ->
    {Partition, Blocks} = fresh(),
    Free = [1000, 1001, 1002],
    Found = made_files({Partition, erx_f2fs_cached:nat_free(Partition, Blocks, Free)}, [<<"f">>, <<"h">>]),
    {Volume, Device} = start_on(Found, read_write),
    unlink(Volume),
    Root = root_of(Volume),
    F = node(Volume, [<<"f">>]),
    ok = erx_f2fs_calls:forget(F, Volume),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume)),
    {ok, Handle} = erx_f2fs_calls:open(node(Volume, [<<"h">>]), ?ERX_P9_O_RDWR, Volume),
    Monitor = monitor(process, Volume),
    At = ?INDIRECT_BLOCK * ?BLOCK,
    ?assertEqual({error, eio}, erx_f2fs_calls:write(Handle, At, <<"x">>, Volume)),
    receive {'DOWN', Monitor, process, Volume, Why} -> ?assertEqual(eio, Why) after 5000 -> error(alive) end,
    {After, _} = gen_server:call(Device, journal),
    unlink(Device),
    exit(Device, kill),
    {Remounted, _} = start_on(After, read_write),
    {ok, Reopened} = erx_f2fs_calls:open(node(Remounted, [<<"h">>]), ?ERX_P9_O_RDWR, Remounted),
    ?assertEqual({ok, 1, At}, erx_f2fs_calls:write(Reopened, At, <<"x">>, Remounted)),
    stop(Remounted).

%% Medium after a read-write mount made a file of each of Names in its
%% root and unmounted, so a later mount finds them.
made_files(Medium, Names) ->
    {Volume, Device} = start_on(Medium, read_write),
    Root = root_of(Volume),
    [begin
         {Node, Handle} = file(Volume, Root, Name),
         ok = erx_f2fs_calls:clunk(Handle, Volume),
         ok = erx_f2fs_calls:forget(Node, Volume)
     end || Name <- Names],
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {After, _} = gen_server:call(Device, journal),
    unlink(Device),
    exit(Device, kill),
    After.

%% Node's version: getattr's data_version, with its valid bit, whose low
%% 32 bits are its qid's version.
data_version(Volume, Node) ->
    {ok, #{valid := Valid, data_version := Drawn, qid := {_, Low, _}}} = erx_f2fs_calls:getattr(Node, Volume),
    ?assertNotEqual(0, Valid band ?ERX_P9_GETATTR_MASK_DATA_VERSION),
    ?assertEqual(Drawn band 16#ffffffff, Low),
    Drawn.

%% A write the medium refuses, or a flush it fails, ends the volume with
%% eio, and every later request answers eio: a file's write writes
%% nothing, and its fsync's record drains it ("Dirty file blocks").
a_failed_write_or_flush_ends_the_volume_with_eio_test_() ->
    {timeout, 300,
     fun() ->
             {Medium, Path, _Mounted, _File} = writable_file(fun any_size/1),
             Fsync = fun(Handle, Volume) ->
                             {ok, 1, 0} = erx_f2fs_calls:write(Handle, 0, <<"x">>, Volume),
                             erx_f2fs_calls:fsync(Handle, Volume)
                     end,
             [begin
                  {Volume, Device} = start_on(Medium, read_write),
                  unlink(Volume),
                  Down = monitor(process, Volume),
                  {ok, Handle} = erx_f2fs_calls:open(node(Volume, Path), ?ERX_P9_O_RDWR, Volume),
                  ok = gen_server:call(Device, {failing, Failing}),
                  ?assertEqual({Failing, {error, eio}}, {Failing, Request(Handle, Volume)}),
                  ?assertEqual({Failing, eio}, receive {'DOWN', Down, process, Volume, Why} -> {Failing, Why}
                                               after 5000 -> {Failing, running}
                                               end),
                  ?assertEqual({error, eio}, erx_f2fs_calls:read(Handle, 0, 1, Volume))
              end || {Failing, Request} <- [{write, Fsync}, {flush, Fsync}]],
             ok
     end}.

%% The volume's setattr of Changes, as erx_f2fs:setattr/3 sends the changes a
%% grant decoded from 9P's attributes (erx_fs:setattr_changes/1).
set_attrs(Target, Changes, Volume) -> erx_f2fs_volume:call(Volume, {setattr, {Target, Changes}}).

%%% Through a grant

%% An owner over the volume takes setattr records as a program's chmod,
%% utimes and ftruncate send them: the mode and the times by path, the size
%% through an open. As erx_ssh_dev installs its host key, a directory made
%% 0755 becomes 0700 and a file made 0644 becomes 0600 by path while its
%% write open is open, before its bytes are written. The times land and the
%% size truncates; an owner other than the domain's is eperm.
a_grant_sets_modes_times_and_sizes_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Grant = started(erx_fs:grant(Volume, rw, #{args => {<<"/">>, #{}}})),
    Ssh = place(Grant, [<<"ssh">>]),
    Key = place(Grant, [<<"ssh">>, <<"key">>]),
    try
        {ok, _} = recorded(Grant, {mkdir, place(Grant, []), <<"ssh">>, 8#755, false}),
        ok = recorded(Grant, {setattr, Ssh, #{mode => 8#700}}),
        ok = recorded(Grant, {setattr, Ssh, #{atime => {54, 0}, mtime => {55, 0}}}),
        ?assertMatch({ok, #{mode := 8#40700, atime := {54, 0}, mtime := {55, 0}}}, recorded(Grant, {getattr, Ssh})),
        {ok, Open, _} = recorded(Grant, {open, Key, rdwr, [create], 8#644}),
        ok = recorded(Grant, {setattr, Key, #{mode => 8#600}}),
        ?assertMatch({ok, #{mode := 8#100600, size := 0}}, recorded(Grant, {getattr, Key})),
        {ok, 3, _} = recorded(Grant, {write, Open, 0, <<"abc">>}),
        ok = recorded(Grant, {setattr, {open, Open, [], follow}, #{size => 1}}),
        ?assertMatch({ok, #{mode := 8#100600, size := 1}}, recorded(Grant, {getattr, Key})),
        ?assertEqual({error, eperm}, recorded(Grant, {setattr, Key, #{uid => 1}}))
    after
        ok = erx_fs:revoke(pid(Grant), element(2, Grant)),
        true = stop(Volume)
    end.

%% A host key installed on a fresh volume, through the calls prim_file makes on a
%% grant for erx_ssh_dev's host_key_file/1 and erx_private_file:install/3: the
%% directory's listing and the key's info (missing), the directory made, narrowed to 0700
%% with the times stock's change_mode sets, the temporary file created exclusively and
%% made 0600 before its bytes are written and synced, walked as a rename's source is
%% settled (prim_file's erx_settle/2) and renamed over the key, and the directory
%% opened and synced. Each call answers as it does on a fresh volume. The sequence is
%% written out here, so a change to what those modules call is followed by hand.
a_host_key_installs_on_a_fresh_volume_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    {ok, {_, _, _, Rights} = Handle} = erx_fs:grant(Volume, rw, #{args => {<<"/">>, #{}}}),
    Grant = {Volume, erx_fs:handle_number(Handle), Rights},
    {Ssh, Key, Temporary} = {<<"ssh">>, <<"ssh_host_ed25519_key">>, <<"ssh_host_ed25519_key.new.1">>},
    Now = os:system_time(second),
    Narrowed = fun(Names, Mode) ->
                       erx_file_remote:write_file_info(Grant, {target, Names},
                                                       #file_info{mode = Mode, atime = Now, mtime = Now})
               end,
    try
        ?assertEqual({error, enoent}, erx_file_remote:list_dir(Grant, {target, [Ssh]})),
        ?assertEqual({error, enoent}, erx_file_remote:read_file_info(Grant, {target, [Ssh, Key]}, true)),
        ?assertEqual(ok, erx_file_remote:make_dir(Grant, {parent, [], Ssh})),
        ?assertEqual(ok, Narrowed([Ssh], 8#700)),
        {ok, File} = erx_file_remote:open(Grant, {parent, [Ssh], Temporary}, [write, exclusive, binary]),
        ?assertEqual(ok, Narrowed([Ssh, Temporary], 8#600)),
        ?assertEqual(ok, erx_file_remote:write(File, <<"key">>)),
        ?assertEqual(ok, erx_file_remote:sync(File)),
        ?assertEqual(ok, erx_file_remote:close(File)),
        ?assertEqual({[directory, other], ok}, erx_file_remote:walk(Grant, [Ssh, Temporary])),
        ?assertEqual(ok, erx_file_remote:rename(Grant, {parent, [Ssh], Temporary}, {parent, [Ssh], Key})),
        {ok, Dir} = erx_file_remote:open(Grant, {target, [Ssh]}, [read, directory]),
        ?assertEqual(ok, erx_file_remote:sync(Dir)),
        ?assertEqual(ok, erx_file_remote:close(Dir)),
        ?assertMatch(#file_info{type = regular, mode = 8#100600, size = 3},
                     erx_file_remote:read_file_info(Grant, {target, [Ssh, Key]}, true)),
        ?assertMatch(#file_info{type = directory, mode = 8#40700}, erx_file_remote:read_file_info(Grant, {target, [Ssh]}, true))
    after
        _ = erx_fs:revoke(Volume, element(2, Handle)),
        stop(Volume)
    end.

%% An owner serves a record in one message (docs/design-file-requests.md,
%% "Counting tests"): the volume is its tree's owner, so a stat of a path of
%% three names, once its blocks are cached, is the one message the volume
%% receives, its record, whose walk and getattr run as steps of the volume's
%% own, and it leaves no open behind.
a_stat_of_three_names_is_one_message_to_the_volume_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Grant = started(erx_fs:grant(Volume, rw, #{args => {<<"/">>, #{}}})),
    Names = [<<"a">>, <<"b">>, <<"c">>],
    try
        _ = [{ok, _} = recorded(Grant, {mkdir, place(Grant, lists:sublist(Names, N - 1)), lists:nth(N, Names), 8#755, false})
             || N <- [1, 2, 3]],
        Stat = {getattr, place(Grant, Names)},
        {ok, _} = recorded(Grant, Stat),
        1 = erlang:trace(Volume, true, ['receive']),
        Answer = recorded(Grant, Stat),
        1 = erlang:trace(Volume, false, ['receive']),
        Delivered = erlang:trace_delivered(Volume),
        receive {trace_delivered, Volume, Delivered} -> ok end,
        ?assertMatch({ok, #{mode := 8#40755}}, Answer),
        ?assertMatch([?ERX_FILE_MSG_RECORD(_, _)], traced(Volume)),
        ?assertMatch(#{opens := 0}, erx_fs:info(Volume))
    after
        true = stop(Volume)
    end.

%% A volume mounted under the storage domain's allowance of 8 MiB serves 2,000
%% files of 4 KiB written in 20 directories through one grant, each statted and
%% the volume checkpointed, and goes on serving.
a_volume_serves_two_thousand_files_through_one_grant_test_() ->
    {timeout, 120, fun() ->
        {ok, Volume} = erx_f2fs_volume:start_link(window_on(fresh()), #{allowance => 8 bsl 20, shares => ?SHARES, mode => read_write,
                                                                        period => ?LONG_PERIOD}),
        Down = monitor(process, Volume),
        unlink(Volume),
        Grant = started(erx_fs:grant(Volume, rw, #{args => {<<"/">>, #{}}})),
        Payload = binary:copy(<<"x">>, 4096),
        Places = [[integer_to_binary(D), integer_to_binary(F)] || D <- lists:seq(1, 20), F <- lists:seq(1, 100)],
        try
            [{ok, _} = recorded(Grant, {mkdir, place(Grant, []), integer_to_binary(D), 8#755, false}) || D <- lists:seq(1, 20)],
            [begin
                 {ok, Open, _} = recorded(Grant, {open, place(Grant, Place), rdwr, [create], 8#644}),
                 {ok, 4096, _} = recorded(Grant, {write, Open, 0, Payload}),
                 ok = recorded(Grant, {close, Open})
             end || Place <- Places],
            [{ok, _} = recorded(Grant, {getattr, place(Grant, Place)}) || Place <- Places],
            ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
            ?assertEqual(alive, receive {'DOWN', Down, _, _, Why} -> {ended, Why} after 0 -> alive end)
        after
            exit(Volume, kill)
        end
    end}.

%% The messages Process received while traced, oldest first.
traced(Process) ->
    receive
        {trace, Process, 'receive', Message} -> [Message | traced(Process)]
    after 0 ->
        []
    end.

%% A chmod through a grant changes the mode and nothing else: the size, the
%% owner and the times stay as they were.
a_chmod_through_a_grant_changes_only_the_mode_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Grant = started(erx_fs:grant(Volume, rw, #{args => {<<"/">>, #{}}})),
    Key = place(Grant, [<<"key">>]),
    try
        {ok, Open, _} = recorded(Grant, {open, Key, rdwr, [create], 8#644}),
        {ok, 3, _} = recorded(Grant, {write, Open, 0, <<"abc">>}),
        {ok, Before} = recorded(Grant, {getattr, Key}),
        ok = recorded(Grant, {setattr, Key, #{mode => 8#600}}),
        {ok, After} = recorded(Grant, {getattr, Key}),
        Kept = [size, uid, gid, atime, mtime],
        ?assertEqual({8#100644, 3}, {maps:get(mode, Before), maps:get(size, Before)}),
        ?assertEqual(8#100600, maps:get(mode, After)),
        ?assertEqual(maps:with(Kept, Before), maps:with(Kept, After))
    after
        ok = erx_fs:revoke(pid(Grant), element(2, Grant)),
        true = stop(Volume)
    end.

%% erx_f2fs's setattr/3 takes the changes the grant decoded (erx_fs:changes()),
%% never 9P's attributes.
the_tree_takes_decoded_changes_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    try
        {ok, _, Root, _} = erx_f2fs_calls:root(Volume),
        ?assertEqual(ok, erx_f2fs_calls:setattr({node, Root}, #{mode => 8#700}, Volume))
    after
        true = stop(Volume)
    end.

%%% The namespace

%% A volume erxos formats on the data partition, as a medium, with the
%% checkpoint version the format gives it: at the partition's least, or of
%% Sectors.
fresh() -> fresh(?ERX_MEDIUM_DATA_SECTORS_MIN).

fresh(Sectors) ->
    {Sectors * ?SECTOR div ?BLOCK,
     lists:foldl(fun({Address, Block}, Blocks) -> Blocks#{Address => Block} end, #{},
                 lists:append(format_plan(Sectors)))}.

%% The format's plan of fresh/1's volume of Sectors: its three phases.
format_plan(Sectors) ->
    Geometry = #{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
    {ok, Plan} = erx_f2fs_format:plan(Geometry, #{version => 16#2468ace1, uuid => binary:copy(<<16#5a>>, 16),
                                                  time => 1700000000}),
    Plan.

root_of(Volume) ->
    {ok, <<"data">>, Root, _} = erx_f2fs_calls:root(Volume),
    Root.

file(Volume, Dir, Name) ->
    {ok, Nid, _Qid, Handle} = erx_f2fs_calls:make(Dir, Name, {file, 8#644, ?ERX_P9_O_RDWR}, Volume),
    {Nid, Handle}.

directory(Volume, Dir, Name) ->
    {ok, Nid, _Qid} = erx_f2fs_calls:make(Dir, Name, {directory, 8#755, self()}, Volume),
    Nid.

%% Every path below Node, each with a file's bytes or the atom directory,
%% sorted.
paths(Volume, Node) -> lists:sort(paths(Volume, Node, [])).

paths(Volume, Node, Prefix) ->
    {ok, Names} = listed(Volume, Node),
    lists:append([begin
                      {ok, Child, {Type, _, _}} = erx_f2fs_calls:walk(Node, Name, Volume),
                      Path = Prefix ++ [Name],
                      case Type of
                          ?ERX_P9_QTDIR -> [{Path, directory} | paths(Volume, Child, Path)];
                          ?ERX_P9_QTSYMLINK ->
                              {ok, Target} = erx_f2fs_calls:readlink(Child, Volume),
                              [{Path, {symlink, Target}}];
                          _ ->
                              {ok, Handle} = erx_f2fs_calls:open(Child, 0, Volume),
                              [{Path, contents(Volume, Handle)}]
                      end
                  end || Name <- Names]).

%% The paths on Medium, through a read-only volume.
paths_on(Medium) ->
    {Volume, _Device} = start_on(Medium, read_only),
    Paths = paths(Volume, root_of(Volume)),
    stop(Volume),
    Paths.

%% Files and directories made, written, renamed within and across
%% directories, over a file and onto themselves, and removed on Volume
%% below Root, read back before and after the fsync that commits them:
%% the paths left.
namespace_workload(Volume, Root) ->
    {_A, Handle} = file(Volume, Root, <<"a">>),
    ?assertEqual({ok, 5, 0}, erx_f2fs_calls:write(Handle, 0, <<"hello">>, Volume)),
    D = directory(Volume, Root, <<"d">>),
    {_B, B} = file(Volume, D, <<"b">>),
    ?assertEqual({ok, 3, 0}, erx_f2fs_calls:write(B, 0, <<"bye">>, Volume)),
    {_Gone, _} = file(Volume, D, <<"gone">>),
    E = directory(Volume, D, <<"e">>),
    _F = directory(Volume, E, <<"f">>),
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"a">>, D, <<"c">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:rename(D, <<"b">>, D, <<"gone">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:rename(D, <<"gone">>, D, <<"gone">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:rename(D, <<"e">>, Root, <<"e2">>, Volume)),
    directory(Volume, Root, <<"tmp">>),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"tmp">>, directory, Volume)),
    Expected = [{[<<"d">>], directory}, {[<<"d">>, <<"c">>], <<"hello">>},
                {[<<"d">>, <<"gone">>], <<"bye">>}, {[<<"e2">>], directory},
                {[<<"e2">>, <<"f">>], directory}],
    ?assertEqual(Expected, paths(Volume, Root)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
    ?assertEqual(Expected, paths(Volume, Root)),
    Expected.

%% The namespace workload's changes read back from the medium the unmount
%% leaves; every crash state of what the volume wrote mounts at one of its
%% checkpoints, with the empty root before the fsync's and the whole tree
%% from it on.
namespace_changes_survive_fsync_unmount_and_every_cut_test_() ->
    {timeout, 900,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             Expected = namespace_workload(Volume, root_of(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 3, version(After)),
             ?assertEqual(Expected, paths_on(After)),
             cuts(Medium, Journal, fun(Crashed) ->
                                           V = version(Crashed),
                                           ?assert(V >= V0 andalso V =< V0 + 3),
                                           Paths = case V of
                                                       _ when V >= V0 + 2 -> Expected;
                                                       _ -> []
                                                   end,
                                           ?assertEqual({V, Paths}, {V, paths_on(Crashed)})
                                   end)
     end}.

%% Hard links made, unlinked and renamed over, symlinks short and long made
%% and moved, and appends through two handles on Volume below Root, read
%% back before and after the fsync that commits them: the paths left and
%% each file's link count.
links_workload(Volume, Root) ->
    {A, AH} = file(Volume, Root, <<"a">>),
    ?assertEqual({ok, 3, 0}, erx_f2fs_calls:write(AH, 0, <<"one">>, Volume)),
    D = directory(Volume, Root, <<"d">>),
    ?assertMatch({ok, A, _}, erx_f2fs_calls:make(D, <<"a2">>, {link, A}, Volume)),
    ?assertMatch({ok, A, _}, erx_f2fs_calls:make(Root, <<"a3">>, {link, A}, Volume)),
    ?assertMatch({ok, #{nlink := 3}}, erx_f2fs_calls:getattr(A, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"a3">>, file, Volume)),
    {B, BH} = file(Volume, Root, <<"b">>),
    ?assertEqual({ok, 3, 0}, erx_f2fs_calls:write(BH, 0, <<"bee">>, Volume)),
    ?assertMatch({ok, B, _}, erx_f2fs_calls:make(Root, <<"b2">>, {link, B}, Volume)),
    %% A rename over one name of B keeps its other; a rename of one name of A
    %% moves that name alone.
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"a">>, Root, <<"b">>, Volume)),
    Long = binary:copy(<<"../d/">>, 600),
    [?assertMatch({ok, _, {?ERX_P9_QTSYMLINK, _, _}}, erx_f2fs_calls:make(Dir, Name, {symlink, Target}, Volume))
     || {Dir, Name, Target} <- [{Root, <<"s">>, <<"d/a2">>}, {D, <<"up">>, <<"../b">>},
                                {Root, <<"l">>, Long}]],
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"s">>, D, <<"s2">>, Volume)),
    %% A rename of one name of A over another of its names changes nothing.
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"b">>, D, <<"a2">>, Volume)),
    {ok, Appends} = erx_f2fs_calls:open(A, ?ERX_P9_O_WRONLY bor ?ERX_P9_O_APPEND, Volume),
    {ok, _, _, Also} = erx_f2fs_calls:make(Root, <<"b">>, {file, 8#644, ?ERX_P9_O_RDWR bor ?ERX_P9_O_APPEND}, Volume),
    ?assertEqual({ok, 3, 3}, erx_f2fs_calls:write(Appends, 0, <<"two">>, Volume)),
    ?assertEqual({ok, 1, 6}, erx_f2fs_calls:write(Also, 1, <<"!">>, Volume)),
    Expected = {[{[<<"b">>], <<"onetwo!">>}, {[<<"b2">>], <<"bee">>}, {[<<"d">>], directory},
                 {[<<"d">>, <<"a2">>], <<"onetwo!">>}, {[<<"d">>, <<"s2">>], {symlink, <<"d/a2">>}},
                 {[<<"d">>, <<"up">>], {symlink, <<"../b">>}}, {[<<"l">>], {symlink, Long}}],
                [{[<<"b">>], 2}, {[<<"b2">>], 1}, {[<<"d">>, <<"a2">>], 2}, {[<<"l">>], 1}]},
    ?assertEqual(Expected, linked_paths(Volume, Root)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Appends, Volume)),
    ?assertEqual(Expected, linked_paths(Volume, Root)),
    Expected.

%% The paths below Root and the link counts of the links workload's files.
linked_paths(Volume, Root) ->
    Paths = paths(Volume, Root),
    {Paths, [{Path, Links} || {Path, Contents} <- Paths, is_binary(Contents) orelse Path =:= [<<"l">>],
                              {ok, #{nlink := Links}} <- [erx_f2fs_calls:getattr(node(Volume, Path), Volume)]]}.

linked_paths_on(Medium) ->
    {Volume, _Device} = start_on(Medium, read_only),
    Linked = linked_paths(Volume, root_of(Volume)),
    stop(Volume),
    Linked.

%% The links workload's changes read back from the medium the unmount
%% leaves, and every crash state of what the volume wrote mounts at one of
%% its checkpoints: the empty root before the fsync's, and from it on every
%% name, link count, symlink target and appended byte.
links_symlinks_and_appends_survive_fsync_unmount_and_every_cut_test_() ->
    {timeout, 900,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             Expected = links_workload(Volume, root_of(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 3, version(After)),
             ?assertEqual(Expected, linked_paths_on(After)),
             cuts(Medium, Journal, fun(Crashed) ->
                                           V = version(Crashed),
                                           ?assert(V >= V0 andalso V =< V0 + 3),
                                           Linked = case V of
                                                        _ when V >= V0 + 2 -> Expected;
                                                        _ -> {[], []}
                                                    end,
                                           ?assertEqual({V, Linked}, {V, linked_paths_on(Crashed)})
                                   end)
     end}.

%% A file replaced as editors and package managers replace one: a new file
%% made, written and closed with no fsync, then renamed over the old one's
%% name. The rename is durable only with the new file's data: every crash
%% state of what the volume wrote after the old file's checkpoint mounts
%% with the old file whole under the name until the checkpoint that
%% commits the rename, and the new file whole from it on, never the name
%% on a file whose data is missing or zeros ("What is durable when").
a_rename_over_a_name_is_durable_only_with_the_files_data_test_() ->
    {timeout, 900,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             Root = root_of(Volume),
             Old = binary:copy(<<16#11>>, 3 * ?BLOCK + 100),
             New = binary:copy(<<16#77>>, 2 * ?BLOCK + 7),
             {_B, BH} = file(Volume, Root, <<"b">>),
             ?assertEqual({ok, byte_size(Old), 0}, erx_f2fs_calls:write(BH, 0, Old, Volume)),
             ok = erx_f2fs_calls:clunk(BH, Volume),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             {Committed, Before} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 2, version(Committed)),
             {_T, TH} = file(Volume, Root, <<"b.new">>),
             ?assertEqual({ok, byte_size(New), 0}, erx_f2fs_calls:write(TH, 0, New, Volume)),
             ok = erx_f2fs_calls:clunk(TH, Volume),
             ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"b.new">>, Root, <<"b">>, Volume)),
             ?assertEqual([{[<<"b">>], New}], paths(Volume, Root)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 3, version(After)),
             ?assertEqual([{[<<"b">>], New}], paths_on(After)),
             cuts(Committed, lists:nthtail(length(Before), Journal),
                  fun(Crashed) ->
                          V = version(Crashed),
                          Expected = case V - V0 of
                                         3 -> [{[<<"b">>], New}];
                                         2 -> [{[<<"b">>], Old}]
                                     end,
                          ?assertEqual({V, Expected}, {V, paths_on(Crashed)})
                  end)
     end}.

%% A name of every dentry slot length, 1 to 32 slots of 8 bytes, made on
%% Volume below Root, found by its walk and listed by readdir: the paths.
names_workload(Volume, Root) ->
    Names = [binary:copy(<<"n">>, 1)] ++
        [<<(integer_to_binary(K))/binary, ":", (binary:copy(<<"x">>, 8 * K - 1 - byte_size(integer_to_binary(K))))/binary>>
         || K <- lists:seq(1, 31)] ++ [binary:copy(<<"y">>, 255)],
    ?assertEqual(lists:seq(1, 32), lists:usort([(byte_size(N) + 7) div 8 || N <- Names])),
    [file(Volume, Root, Name) || Name <- Names],
    Expected = lists:sort([{[Name], <<>>} || Name <- Names]),
    ?assertEqual(Expected, paths(Volume, Root)),
    Expected.

%% A directory whose level 0 bucket fills and opens level 1, made on
%% Volume below Root, with one name removed and one renamed out of it: the
%% paths.
levels_workload(Volume, Root) ->
    D = directory(Volume, Root, <<"d">>),
    Names = [<<"a", (integer_to_binary(I))/binary>> || I <- lists:seq(1, 440)],
    [file(Volume, D, Name) || Name <- Names],
    ?assertEqual(ok, erx_f2fs_calls:unlink(D, <<"a7">>, file, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:rename(D, <<"a8">>, Root, <<"out">>, Volume)),
    Expected = lists:sort([{[<<"d">>], directory}, {[<<"out">>], <<>>}] ++
                              [{[<<"d">>, Name], <<>>} || Name <- Names -- [<<"a7">>, <<"a8">>]]),
    ?assertEqual(Expected, paths(Volume, Root)),
    Expected.

%% The names workload's names listed after the unmount too.
names_of_every_slot_length_test_() ->
    {timeout, 600,
     fun() ->
             {Volume, Device} = start_on(fresh(), read_write),
             Expected = names_workload(Volume, root_of(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             ?assertEqual(Expected, paths_on(After))
     end}.

%% A directory whose level 0 bucket fills opens level 1, and names whose
%% hashes share a level 1 bucket fill it and open level 2: each name is
%% found and listed, the directory's size covers the blocks in use, and
%% the checkpoints the epoch's charge takes between the creates keep them.
a_full_bucket_opens_the_next_level_test_() ->
    {timeout, 900,
     fun() ->
             Level0 = [<<"a", (integer_to_binary(I))/binary>> || I <- lists:seq(1, 426)],
             Even = lists:sublist([N || I <- lists:seq(1, 4000), N <- [<<"b", (integer_to_binary(I))/binary>>],
                                        erx_f2fs_codec:dentry_hash(N) rem 2 =:= 0], 429),
             {Volume, Device} = start_on(fresh(), read_write),
             Root = root_of(Volume),
             D = directory(Volume, Root, <<"d">>),
             Size = fun() -> {ok, #{size := S}} = erx_f2fs_calls:getattr(D, Volume), S div ?BLOCK end,
             [file(Volume, D, Name) || Name <- Level0],
             ?assertEqual(2, Size()),
             [file(Volume, D, Name) || Name <- lists:sublist(Even, 428)],
             ?assert(Size() > 2 andalso Size() =< 6),
             file(Volume, D, lists:last(Even)),
             ?assert(Size() > 6 andalso Size() =< 14),
             Expected = lists:sort([{[<<"d">>, Name], <<>>} || Name <- Level0 ++ Even]),
             ?assertEqual([{[<<"d">>], directory} | Expected], paths(Volume, Root)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             ?assertEqual([{[<<"d">>], directory} | Expected], paths_on(After))
     end}.

%% What a make, an unlink and a rename refuse, each with the errno
%% erx_ramfs_core answers.
namespace_refusals_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    D = directory(Volume, Root, <<"d">>),
    {F, FH} = file(Volume, D, <<"f">>),
    Make = fun(Dir, Name, What) -> erx_f2fs_calls:make(Dir, Name, What, Volume) end,
    ?assertEqual({error, eexist}, Make(D, <<"f">>, {file, 8#644, ?ERX_P9_O_RDWR bor ?ERX_P9_O_EXCL})),
    ?assertMatch({ok, F, _, _}, Make(D, <<"f">>, {file, 8#644, ?ERX_P9_O_RDWR})),
    ?assertEqual({error, eexist}, Make(Root, <<"d">>, {directory, 8#755, self()})),
    ?assertEqual({error, eisdir}, Make(Root, <<"d">>, {file, 8#644, 0})),
    ?assertEqual({error, eperm}, Make(Root, <<"dev">>, {node, 8#644, 1, 2})),
    %% A symlink's target: empty, holding a zero byte, or leaving no zero
    %% byte in the inline area of a new inode, 3676 bytes at E = 3 and X = 0;
    %% a name that is taken.
    ?assertEqual({error, enoent}, Make(Root, <<"l">>, {symlink, <<>>})),
    ?assertEqual({error, einval}, Make(Root, <<"l">>, {symlink, <<"a", 0, "b">>})),
    ?assertEqual({error, enametoolong}, Make(F, <<"l">>, {symlink, binary:copy(<<"p">>, 4096)})),
    ?assertEqual({error, enametoolong}, Make(Root, <<"l">>, {symlink, binary:copy(<<"p">>, 3676)})),
    ?assertEqual({error, enoent}, erx_f2fs_calls:walk(Root, <<"l">>, Volume)),
    ?assertMatch({ok, _, _}, Make(Root, <<"l">>, {symlink, binary:copy(<<"p">>, 3675)})),
    ?assertEqual({ok, binary:copy(<<"p">>, 3675)}, erx_f2fs_calls:readlink(node(Volume, [<<"l">>]), Volume)),
    ?assertEqual({error, eexist}, Make(Root, <<"l">>, {symlink, <<"f">>})),
    ?assertEqual({error, eexist}, Make(Root, <<"d">>, {symlink, <<"f">>})),
    %% A hard link to a directory, to a name that is taken, and to a file
    %% that lost its last name while a handle held it.
    ?assertEqual({error, eperm}, Make(Root, <<"dl">>, {link, D})),
    ?assertEqual({error, eexist}, Make(Root, <<"l">>, {link, F})),
    {G, _} = file(Volume, Root, <<"g">>),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"g">>, file, Volume)),
    ?assertEqual({error, enoent}, Make(Root, <<"g2">>, {link, G})),
    ?assertEqual({error, enoent}, erx_f2fs_calls:walk(Root, <<"g2">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"l">>, file, Volume)),
    %% A truncating make of an existing file truncates it and an appending
    %% make answers a handle that appends, as the open of a file does; a
    %% truncating make of a new name creates it.
    {ok, 3, 0} = erx_f2fs_calls:write(FH, 0, <<"fff">>, Volume),
    ?assertMatch({ok, F, _, _}, Make(D, <<"f">>, {file, 8#644, ?ERX_P9_O_RDWR bor ?ERX_P9_O_TRUNC})),
    ?assertMatch({ok, #{size := 0}}, erx_f2fs_calls:getattr(F, Volume)),
    {ok, F, _, Appending} = Make(D, <<"f">>, {file, 8#644, ?ERX_P9_O_WRONLY bor ?ERX_P9_O_APPEND}),
    ?assertEqual({ok, 1, 0}, erx_f2fs_calls:write(Appending, 5, <<"g">>, Volume)),
    {ok, A, _, Appends} = Make(Root, <<"a">>, {file, 8#644, ?ERX_P9_O_WRONLY bor ?ERX_P9_O_APPEND}),
    ?assertEqual({ok, 2, 0}, erx_f2fs_calls:write(Appends, 9, <<"aa">>, Volume)),
    ?assertMatch({ok, #{size := 2}}, erx_f2fs_calls:getattr(A, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"a">>, file, Volume)),
    {ok, _, _, Truncating} = Make(Root, <<"t">>, {file, 8#644, ?ERX_P9_O_WRONLY bor ?ERX_P9_O_TRUNC}),
    ?assertEqual({error, ebadf}, erx_f2fs_calls:read(Truncating, 0, 1, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"t">>, file, Volume)),
    ?assertEqual({error, enametoolong}, Make(Root, binary:copy(<<"z">>, 256), {file, 8#644, 0})),
    ?assertEqual({error, enotdir}, Make(F, <<"x">>, {file, 8#644, 0})),
    ?assertEqual({error, enoent}, erx_f2fs_calls:unlink(Root, <<"absent">>, file, Volume)),
    ?assertEqual({error, eisdir}, erx_f2fs_calls:unlink(Root, <<"d">>, file, Volume)),
    ?assertEqual({error, enotdir}, erx_f2fs_calls:unlink(D, <<"f">>, directory, Volume)),
    ?assertEqual({error, enotempty}, erx_f2fs_calls:unlink(Root, <<"d">>, directory, Volume)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:unlink(D, <<"f">>, {node, D}, Volume)),
    ?assertEqual({error, einval}, erx_f2fs_calls:rename(Root, <<"d">>, D, <<"inside">>, Volume)),
    ?assertEqual({error, enotempty}, erx_f2fs_calls:rename(D, <<"f">>, Root, <<"d">>, Volume)),
    O = directory(Volume, Root, <<"o">>),
    ?assertEqual({error, eisdir}, erx_f2fs_calls:rename(D, <<"f">>, Root, <<"o">>, Volume)),
    directory(Volume, O, <<"inner">>),
    directory(Volume, Root, <<"x">>),
    ?assertEqual({error, enotempty}, erx_f2fs_calls:rename(Root, <<"x">>, Root, <<"o">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(O, <<"inner">>, directory, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"x">>, Root, <<"o">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"o">>, directory, Volume)),
    directory(Volume, Root, <<"y">>),
    ?assertEqual({error, enotdir}, erx_f2fs_calls:rename(Root, <<"y">>, D, <<"f">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"y">>, directory, Volume)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:rename(Root, <<"absent">>, D, <<"x">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(D, <<"f">>, {node, F}, Volume)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:walk(D, <<"f">>, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"d">>, directory, Volume)),
    ?assertEqual({ok, []}, listed(Volume, Root)),
    stop(Volume).

%% The counts a checkpoint commits follow the nodes and blocks the
%% namespace holds, and a directory's links its subdirectories: a removed
%% file and directory give back what their making took.
counts_return_after_removal_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    Counts = fun() -> #{counts := C} = erx_f2fs_core:view(maps:get(core, erx_f2fs_calls:state(Volume))), C end,
    Links = fun(Node) -> {ok, #{nlink := N}} = erx_f2fs_calls:getattr(Node, Volume), N end,
    Before = Counts(),
    ?assertEqual(2, Links(Root)),
    D = directory(Volume, Root, <<"d">>),
    ?assertEqual({3, 2}, {Links(Root), Links(D)}),
    {F, H} = file(Volume, D, <<"f">>),
    ?assertEqual({ok, 4096, 0}, erx_f2fs_calls:write(H, 0, binary:copy(<<1>>, 4096), Volume)),
    #{valid_node_count := N, valid_inode_count := I, valid_block_count := B} = Counts(),
    ?assertEqual(maps:get(valid_node_count, Before) + 2, N),
    ?assertEqual(maps:get(valid_inode_count, Before) + 2, I),
    ?assertEqual(maps:get(valid_block_count, Before) + 4, B),
    ?assertEqual(ok, erx_f2fs_calls:fsync(H, Volume)),
    [ok = erx_f2fs_calls:Release(Held, Volume) || {Release, Held} <- [{clunk, H}, {forget, F}, {forget, D}]],
    ?assertEqual(ok, erx_f2fs_calls:unlink(D, <<"f">>, file, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"d">>, directory, Volume)),
    ?assertEqual(Before, Counts()),
    ?assertEqual(2, Links(Root)),
    stop(Volume).

%% A request the volume refuses after the free nid scan ran for it keeps
%% what the scan found: a symlink whose target leaves no zero byte in its
%% inode answers enametoolong once the scan has filled the pool, and the
%% pool keeps the nids, so the next make takes one without scanning the
%% NAT again (docs/design-f2fs.md, "The volume state").
a_refused_request_keeps_the_free_nid_scan_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    Free = fun() -> erx_f2fs_core:free_nids(maps:get(core, erx_f2fs_calls:state(Volume))) end,
    ?assertEqual(0, Free()),
    ?assertEqual({error, enametoolong},
                 erx_f2fs_calls:make(Root, <<"l">>, {symlink, binary:copy(<<"p">>, 3676)}, Volume)),
    Scanned = Free(),
    ?assert(Scanned > 0),
    _ = file(Volume, Root, <<"f">>),
    ?assertEqual(Scanned - 1, Free()),
    stop(Volume).

%% A change that would take a crafted inode's count below its floor fails
%% that inode's check, eintegrity, which its client sees as eio, and
%% nothing of it is adopted, so the writer never writes an inode its own
%% decoder refuses or a count the encoder cannot hold: a truncate of a
%% file whose i_blocks counts its own block alone
%% though it holds a data block, an unlink of a file of no link that no
%% orphan list names, and a rmdir under a directory of two links that
%% holds a subdirectory (docs/design-f2fs.md, "Allocation"). The unlink
%% and the rmdir leave every name; the truncate's size, set by the step
%% before the one that frees the block, stays at zero.
counts_never_fall_below_their_floors_test_() ->
    {timeout, 300,
     fun() ->
             {Base, {F, G, D}} =
                 made_on(fresh(), fun(Volume, Root) ->
                                          {F, FH} = file(Volume, Root, <<"f">>),
                                          {ok, 5, 0} = erx_f2fs_calls:write(FH, 0, <<"hello">>, Volume),
                                          {G, _} = file(Volume, Root, <<"g">>),
                                          D = directory(Volume, Root, <<"d">>),
                                          _ = directory(Volume, D, <<"s">>),
                                          {F, G, D}
                                  end),
             Understated = fun(Core, Read) ->
                                   View = erx_f2fs_core:view(Core),
                                   Inode = fun(Node) -> Read(fun(B) -> erx_f2fs_core:inode(View, nid(Node), B) end) end,
                                   #{i_blocks := 2} = FInode = Inode(F),
                                   #{i_links := 1} = GInode = Inode(G),
                                   #{i_links := 3} = DInode = Inode(D),
                                   lists:foldl(fun({Node, Patched}, C) -> erx_f2fs_core:put_node(C, nid(Node), {inode, Patched}) end,
                                               Core, [{F, FInode#{i_blocks := 1}}, {G, GInode#{i_links := 0}},
                                                      {D, DInode#{i_links := 2}}])
                           end,
             Planted = crafted(Base, Understated),
             {After, Answers} = made_on(Planted, fun(Volume, Root) ->
                                                     [set_attrs({node, F}, #{size => 0}, Volume),
                                                      erx_f2fs_calls:unlink(Root, <<"g">>, file, Volume),
                                                      erx_f2fs_calls:unlink(D, <<"s">>, directory, Volume)]
                                             end),
             ?assertEqual([{error, eio}, {error, eio}, {error, eio}], Answers),
             ?assertEqual([{[<<"d">>], directory}, {[<<"d">>, <<"s">>], directory}, {[<<"f">>], <<>>},
                           {[<<"g">>], <<>>}],
                          lists:sort(paths_on(After)))
     end}.

%% A nid whose inode was freed is not handed out again in the epoch that
%% freed it, and a handle that named the freed inode answers estale.
a_freed_nid_is_not_handed_out_again_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {F, Handle} = file(Volume, Root, <<"f">>),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume)),
    ?assertEqual({ok, <<>>}, erx_f2fs_calls:read(Handle, 0, 1, Volume)),
    [ok = erx_f2fs_calls:Release(Held, Volume) || {Release, Held} <- [{clunk, Handle}, {forget, F}]],
    {G, _} = file(Volume, Root, <<"g">>),
    ?assertNotEqual(F, G),
    ?assertEqual({error, estale}, erx_f2fs_calls:read(Handle, 0, 1, Volume)),
    stop(Volume).

%% The file block whose write makes a file's first direct node: past every
%% inode's address array.
-define(CHURN_BLOCK, 1000).

%% Three rounds on Volume below Root of two files made, each with a direct
%% node, committed by a checkpoint, then removed and freed, with a file made in
%% the same epoch before the checkpoint that commits the freeing. No file made
%% in the epoch that freed a nid takes it; each later round's inodes take
%% the nids the round before freed, lowest first, each with a greater
%% i_generation than the freed inode's, its later epoch's (docs/design-f2fs.md,
%% "The volume state" and "Inodes"). The paths each checkpoint commits, their bytes digested, from
%% what the rounds wrote: a walk would hold the files it reads, and a held
%% file is not freed.
nid_churn_workload(Volume, Root) ->
    {_Freed, _Kept, Snapshots} =
        lists:foldl(fun(Round, Acc) -> churn_round(Volume, Root, Round, Acc) end, {[], [], []}, [1, 2, 3]),
    ?assertEqual(hd(Snapshots), digested(paths(Volume, Root))),
    lists:reverse(Snapshots).

churn_round(Volume, Root, Round, {Freed, Kept, Snapshots}) ->
    Made = [begin
                {ok, Node, {_, _, Path}, Handle} = erx_f2fs_calls:make(Root, churn_name(Round, K),
                                                                  {file, 8#644, ?ERX_P9_O_RDWR}, Volume),
                ok = marked(Volume, Handle, [{0, Round}, {?CHURN_BLOCK, K}]),
                {Node, Path band 16#ffffffff, Path bsr 32, Handle}
            end || K <- [1, 2]],
    Taken = [{Nid, Generation} || {_, Nid, Generation, _} <- Made],
    [?assertEqual({reused, [Nid || {Nid, _} <- Freed]}, {reused, [Nid || {Nid, _} <- Taken]}) || Freed =/= []],
    [?assert(Generation > Was) || {{_, Was}, {_, Generation}} <- lists:zip(Freed, Taken, trim)],
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    Removed = [{[churn_name(Round, K)], churned(Round, K)} || K <- [1, 2]],
    [begin
         ?assertEqual(ok, erx_f2fs_calls:unlink(Root, churn_name(Round, K), file, Volume)),
         ok = erx_f2fs_calls:clunk(Handle, Volume),
         ok = erx_f2fs_calls:forget(Node, Volume)
     end || {K, {Node, _, _, Handle}} <- lists:zip([1, 2], Made)],
    Name = <<"kept", (integer_to_binary(Round))/binary>>,
    {ok, _, {_, _, OtherPath}, Handle} = erx_f2fs_calls:make(Root, Name, {file, 8#644, ?ERX_P9_O_RDWR}, Volume),
    ok = marked(Volume, Handle, [{0, 10 + Round}, {?CHURN_BLOCK, 9}]),
    ?assertEqual({in_the_freeing_epoch, false},
                 {in_the_freeing_epoch, lists:keymember(OtherPath band 16#ffffffff, 1, Taken)}),
    ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
    Kept1 = [{[Name], churned(10 + Round, 9)} | Kept],
    {Taken, Kept1, [digested(lists:sort(Kept1)), digested(lists:sort(Removed ++ Kept)) | Snapshots]}.

churn_name(Round, K) -> <<"r", (integer_to_binary(Round))/binary, "-", (integer_to_binary(K))/binary>>.

%% A churned file's bytes: block 0 filled with First, ?CHURN_BLOCK with Last
%% and zeros between.
churned(First, Last) ->
    <<(binary:copy(<<First>>, ?BLOCK))/binary, 0:((?CHURN_BLOCK - 1) * ?BLOCK * 8),
      (binary:copy(<<Last>>, ?BLOCK))/binary>>.

%% Paths with each file's bytes as their SHA-256.
digested(Paths) ->
    [{Path, case Bytes of
                directory -> directory;
                _ -> crypto:hash(sha256, Bytes)
            end} || {Path, Bytes} <- Paths].

%% The nid churn's rounds in one mount, and every crash state of what the
%% volume wrote mounts at one of its checkpoints with the paths that
%% checkpoint committed: the empty root at the mounted one and the mount
%% checkpoint, each fsync's from it on, and the unmount checkpoint the
%% last fsync's.
freed_nids_return_at_the_next_commit_and_survive_every_cut_test_() ->
    {timeout, 900,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             Snapshots = nid_churn_workload(Volume, root_of(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             Last = V0 + 2 + length(Snapshots),
             ?assertEqual(Last, version(After)),
             ?assertEqual(lists:last(Snapshots), digested(paths_on(After))),
             cuts(Medium, Journal, fun(Crashed) ->
                                           V = version(Crashed),
                                           ?assert(V >= V0 andalso V =< Last),
                                           Expected = case V - V0 of
                                                          N when N =< 1 -> [];
                                                          N -> lists:nth(min(N - 1, length(Snapshots)), Snapshots)
                                                      end,
                                           ?assertEqual({V, Expected}, {V, digested(paths_on(Crashed))})
                                   end)
     end}.

%% A node and a handle name one file, not its nid: once the file is freed
%% and a new file takes its nid after the next commit, the old node and the
%% old handle answer estale and never reach the new file, whose mode
%% refuses the access the old handle was opened for; a stale forget or
%% clunk releases none of the new file's holds (docs/design-f2fs.md, "The
%% interface").
stale_nodes_and_handles_never_reach_the_file_at_their_nid_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {ok, RootHandle} = erx_f2fs_calls:open(Root, 0, Volume),
    {ok, Old, {_, _, OldPath}, OldHandle} = erx_f2fs_calls:make(Root, <<"old">>, {file, 8#644, ?ERX_P9_O_RDWR}, Volume),
    ok = erx_f2fs_calls:clunk(OldHandle, Volume),
    ok = erx_f2fs_calls:forget(Old, Volume),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"old">>, file, Volume)),
    %% Freed, its nid not yet taken: still estale, never a medium's eio.
    ?assertEqual({error, estale}, erx_f2fs_calls:getattr(Old, Volume)),
    ?assertEqual({error, estale}, erx_f2fs_calls:read(OldHandle, 0, 16, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(RootHandle, Volume)),
    {ok, New, {_, _, NewPath}, NewHandle} = erx_f2fs_calls:make(Root, <<"new">>, {file, 8#644, ?ERX_P9_O_RDWR}, Volume),
    {ok, 3, 0} = erx_f2fs_calls:write(NewHandle, 0, <<"new">>, Volume),
    ok = set_attrs({node, New}, #{mode => 8#444}, Volume),
    ?assertEqual({same_nid, true}, {same_nid, OldPath band 16#ffffffff =:= NewPath band 16#ffffffff}),
    ?assertNotEqual(OldPath, NewPath),
    ?assertEqual({error, eacces}, erx_f2fs_calls:open(New, ?ERX_P9_O_RDWR, Volume)),
    [?assertEqual({Call, {error, estale}}, {Call, Answer})
     || {Call, Answer} <- [{write, erx_f2fs_calls:write(OldHandle, 0, <<"x">>, Volume)},
                           {read, erx_f2fs_calls:read(OldHandle, 0, 16, Volume)},
                           {setattr_open, set_attrs({open, OldHandle}, #{size => 0}, Volume)},
                           {getattr, erx_f2fs_calls:getattr(Old, Volume)},
                           {open, erx_f2fs_calls:open(Old, 0, Volume)},
                           {walk, erx_f2fs_calls:walk(Old, <<"x">>, Volume)},
                           {setattr_node, set_attrs({node, Old}, #{mode => 8#666}, Volume)},
                           {make_in, erx_f2fs_calls:make(Old, <<"x">>, {file, 8#644, 0}, Volume)},
                           {link_to, erx_f2fs_calls:make(Root, <<"x">>, {link, Old}, Volume)},
                           {rename_to, erx_f2fs_calls:rename(Root, <<"new">>, Old, <<"x">>, Volume)}]],
    ?assertEqual({error, enoent}, erx_f2fs_calls:unlink(Root, <<"new">>, {node, Old}, Volume)),
    ?assertEqual({ok, <<"new">>}, erx_f2fs_calls:read(NewHandle, 0, 16, Volume)),
    %% The new file, unlinked while its make holds it, stays readable
    %% through stale releases of its nid.
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"new">>, file, Volume)),
    ok = erx_f2fs_calls:clunk(OldHandle, Volume),
    ok = erx_f2fs_calls:forget(Old, Volume),
    ?assertEqual({ok, <<"new">>}, erx_f2fs_calls:read(NewHandle, 0, 16, Volume)),
    stop(Volume).

%% A node a peer sends malformed is no node of any file, so the requests
%% that present one (a hard link's target, a setattr's node) answer estale
%% and the volume stays up.
a_malformed_node_answers_estale_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    [begin
         ?assertEqual({Bad, {error, estale}}, {Bad, erx_f2fs_calls:make(Root, <<"l">>, {link, Bad}, Volume)}),
         ?assertEqual({Bad, {error, estale}}, {Bad, set_attrs({node, Bad}, #{mode => 8#444}, Volume)})
     end || Bad <- [not_a_node, {1, 2, 3}, {-1, 0}, {1, foo}, {foo, 1}, {1.0, 1}]],
    ?assertMatch({ok, _, _, _}, erx_f2fs_calls:make(Root, <<"alive">>, {file, 8#644, 0}, Volume)),
    stop(Volume).

%%% Crafted images

%% Medium as Patch(Core, Read) leaves it: a read-write mount whose core
%% state Patch rewrites, Read running a core read over the mounted medium's
%% blocks, and the unmount that writes what Patch made dirty. The image so
%% carries fields no request makes, written by erXos's own encoder.
crafted(Medium, Patch) ->
    {Volume, Device} = start_on(Medium, read_write),
    {{_Partition, Blocks}, _Journal} = gen_server:call(Device, journal),
    Read = reader(maps:get(volume, erx_f2fs_calls:state(Volume)), Blocks),
    erx_f2fs_calls:replace_state(Volume, fun(#{core := Core} = State) -> State#{core := Patch(Core, Read)} end),
    ok = erx_f2fs_volume:unmount(Volume),
    {After, _Journal2} = gen_server:call(Device, journal),
    After.

%% A patch that rewrites inode Ino as Change makes it.
inode_patch(Node, Change) ->
    Ino = nid(Node),
    fun(Core, Read) ->
            Inode = Read(fun(Given) -> erx_f2fs_core:inode(erx_f2fs_core:view(Core), Ino, Given) end),
            erx_f2fs_core:put_node(Core, Ino, {inode, Change(Inode)})
    end.

%% A drained data block enters the cache as data, the kind the plan's
%% drain names it (erx_f2fs_plan:drain/3), and a dentry block as dentry:
%% with f's block dirty in the volume's core over the block a write wrote,
%% the next checkpoint drains it beside the root's dentry block, and a
%% volume whose data share keeps no block holds only the dentry block's
%% entry, then reads f's block back.
a_drained_data_block_enters_the_cache_as_data_test() ->
    {ok, Volume, _Device} = start_on(fresh(), read_write, #{shares => ?NO_DATA_SHARE}),
    {F, Handle} = file(Volume, root_of(Volume), <<"f">>),
    ?assertEqual({ok, ?BLOCK, 0}, erx_f2fs_calls:write(Handle, 0, binary:copy(<<$w>>, ?BLOCK), Volume)),
    Dirty = binary:copy(<<$y>>, ?BLOCK),
    #{core := Core} = erx_f2fs_calls:replace_state(Volume, fun(#{core := C} = S) ->
                                                                   S#{core := erx_f2fs_core:put_block(C, {nid(F), 0}, {data, Dirty})}
                                                           end),
    %% The warm data log, log 1 of the six.
    Start = lists:nth(2, erx_f2fs_core:logs(Core)),
    Drained = lists:enumerate(Start, [Kind || {_Slot, Kind, _Ino, _Value} <- erx_f2fs_core:file_blocks(Core, all)]),
    ?assertEqual([dentry, data], [Kind || {_, Kind} <- Drained]),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    Cached = erx_f2fs_volume:call(Volume, {apply, fun(#{cache := Cache} = S) ->
                                                          {[A || {A, _, _} <- erx_blk_cache:entries(Cache)], S}
                                                  end}),
    ?assertEqual([dentry], [Kind || {Address, Kind} <- Drained, lists:member(Address, Cached)]),
    ?assertEqual({ok, Dirty}, erx_f2fs_calls:read(Handle, 0, ?BLOCK, Volume)),
    ok = erx_f2fs_volume:unmount(Volume).

%% write_runs/2 cuts a run a drain joined into requests of at most Max
%% blocks, each a part of the run, never a copy, and joins the single
%% blocks after it at contiguous addresses: a five-block run at 10 with
%% Max 2, then blocks at 15 and 16.
a_joined_run_is_cut_into_requests_by_reference_test() ->
    Block = fun(Byte) -> binary:copy(<<Byte>>, ?BLOCK) end,
    Run = iolist_to_binary([Block(Byte) || Byte <- lists:seq(1, 5)]),
    Requests = erx_f2fs_volume:write_runs([{10, Run}, {15, Block(6)}, {16, Block(7)}], 2),
    ?assertEqual([{10, 2}, {12, 2}, {14, 1}, {15, 2}], [{First, Count} || {First, Count, _} <- Requests]),
    ?assertEqual(iolist_to_binary([Run, Block(6), Block(7)]), iolist_to_binary([Bytes || {_, _, Bytes} <- Requests])),
    {Parts, _Joined} = lists:split(3, Requests),
    ?assertEqual([byte_size(Run)], lists:usort([binary:referenced_byte_size(Bytes) || {_, _, Bytes} <- Parts])).

%% The nid of Node, for a crafted patch of the core or a match on what a
%% mount lists.
nid(Node) -> erx_f2fs_core:ref_nid(Node).

%% Medium after Make(Volume, Root) made its files on a read-write mount,
%% and Make's answer.
made_on(Medium, Make) ->
    {Volume, Device} = start_on(Medium, read_write),
    Made = Make(Volume, root_of(Volume)),
    ok = erx_f2fs_volume:unmount(Volume),
    {After, _Journal} = gen_server:call(Device, journal),
    {After, Made}.

%% A name whose bucket at level 0 of a directory at i_dir_level 10, 1024
%% buckets of two blocks, starts at file block 1024 to 1800: past every
%% inode's address array, within the span of its first direct node.
far_name(Prefix) ->
    hd([N || I <- lists:seq(1, 10000), N <- [<<Prefix/binary, (integer_to_binary(I))/binary>>],
             erx_f2fs_codec:dentry_hash(N) rem 1024 >= 512, erx_f2fs_codec:dentry_hash(N) rem 1024 =< 900]).

%% The direct node a far name's insertion makes in directory Dir: its
%% first node id once the name is placed.
far_node(Volume, Dir) ->
    DirNid = nid(Dir),
    #{dirty := #{DirNid := {inode, #{i_nid := [Nid | _]}}}} = erx_f2fs_core:view(maps:get(core, erx_f2fs_calls:state(Volume))),
    Nid.

%% A directory's slot walk takes no node but the directory's own at the
%% place its path gives (review H1). On a crafted image whose directory d
%% names its own inode as its first direct node, and whose directory e
%% names the direct node a far name's insertion in directory f made in the
%% same mount, a far name's make in d or in e fails with eio, the volume
%% runs on, and f keeps its entry, before the unmount and after it.
a_crafted_node_id_never_holds_another_nodes_slot_test_() ->
    {timeout, 300,
     fun() ->
             %% Both direct trees name Nid, so a far name reaches it whichever
             %% tree its block falls in.
             Far = fun(Inode, Nid) -> Inode#{i_dir_level := 10, i_nid := [Nid, Nid, 0, 0, 0]} end,
             {Base, {D, E, F}} = made_on(fresh(), fun(Volume, Root) ->
                                                          {directory(Volume, Root, <<"d">>),
                                                           directory(Volume, Root, <<"e">>),
                                                           directory(Volume, Root, <<"f">>)}
                                                  end),
             %% The nid f's first direct node takes, found on a mount of the same image.
             {Volume0, _Device0} = start_on(crafted(Base, inode_patch(F, fun(I) -> Far(I, 0) end)), read_write),
             file(Volume0, F, far_name(<<"f">>)),
             Node = far_node(Volume0, F),
             stop(Volume0),
             Medium = crafted(Base, fun(Core, Read) ->
                                            lists:foldl(fun({Ino, Nid}, C) ->
                                                                (inode_patch(Ino, fun(I) -> Far(I, Nid) end))(C, Read)
                                                        end, Core, [{D, nid(D)}, {E, Node}, {F, 0}])
                                    end),
             {Volume, Device} = start_on(Medium, read_write),
             {_, _} = file(Volume, F, far_name(<<"f">>)),
             ?assertEqual(Node, far_node(Volume, F)),
             Make = fun(Dir) -> erx_f2fs_calls:make(Dir, far_name(<<"x">>), {file, 8#644, ?ERX_P9_O_RDWR}, Volume) end,
             ?assertEqual({error, eio}, Make(E)),
             ?assertEqual({error, eio}, Make(D)),
             Expected = [{[<<"d">>], directory}, {[<<"e">>], directory}, {[<<"f">>], directory},
                         {[<<"f">>, far_name(<<"f">>)], <<>>}],
             ?assertEqual(Expected, paths(Volume, root_of(Volume))),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             ?assertEqual(Expected, paths_on(After))
     end}.

%% An inode's xattr node is freed only when it is the inode's (review H2):
%% on a crafted image whose file f names file g's inode as its xattr node,
%% f's unlink fails with eio and g keeps its bytes, before the unmount and
%% after it.
a_crafted_xattr_nid_never_frees_another_files_node_test() ->
    {Base, {F, G}} = made_on(fresh(), fun(Volume, Root) ->
                                              {Nf, _} = file(Volume, Root, <<"f">>),
                                              {Ng, H} = file(Volume, Root, <<"g">>),
                                              {ok, 3, 0} = erx_f2fs_calls:write(H, 0, <<"ggg">>, Volume),
                                              {Nf, Ng}
                                      end),
    {Volume, Device} = start_on(crafted(Base, inode_patch(F, fun(I) -> I#{i_xattr_nid := nid(G)} end)), read_write),
    Root = root_of(Volume),
    %% The unlink takes the name; the orphan's freeing fails its check and
    %% leaves it an orphan, so g's node is never freed, and a read-write
    %% mount of what the unmount leaves refuses the orphan: eintegrity, its
    %% start's, never the mount reader's {refused, eintegrity}.
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume)),
    Expected = [{[<<"g">>], <<"ggg">>}],
    ?assertEqual(Expected, paths(Volume, Root)),
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {After, _Journal} = gen_server:call(Device, journal),
    ?assertEqual(Expected, paths_on(After)),
    FNid = nid(F),
    ?assertMatch(#{orphans := [FNid]}, mount_of(After)),
    process_flag(trap_exit, true),
    ?assertEqual({error, eintegrity}, erx_f2fs_volume:start_link(window_on(After), #{shares => ?SHARES, allowance => ?ALLOWANCE,
                                                                                  mode => read_write})),
    process_flag(trap_exit, false).

%% A rename takes the moved inode's kind from its i_mode, not from its
%% entry's file type (review M3): on a crafted image whose root names
%% directory e with a regular file's type, moving e into directory o
%% rewrites e's "..", and e's i_pino, so o is then below e and cannot move
%% into it, and moves a link from the root to o; the moved entry is a
%% directory's.
a_rename_takes_the_kind_from_the_inode_test() ->
    {Base, {Root, E, O}} = made_on(fresh(), fun(Volume, Root) ->
                                                    {Root, directory(Volume, Root, <<"e">>),
                                                     directory(Volume, Root, <<"o">>)}
                                            end),
    Retyped = fun(Core0, Read) ->
                      %% The root dirty, as the owner of the dentry block's slot must be.
                      Core = (inode_patch(Root, fun(I) -> I end))(Core0, Read),
                      View = erx_f2fs_core:view(Core),
                      RootNid = nid(Root),
                      RootInode = Read(fun(Given) -> erx_f2fs_core:inode(View, RootNid, Given) end),
                      {RootNid, 0, Address} = Read(fun(Given) -> erx_f2fs_core:slot(View, RootInode, 0, Given) end),
                      [#{entries := Entries} = Area] =
                          Read(fun(Cache) -> erx_f2fs_core:forms(Cache, dentry, [Address]) end),
                      ENid = nid(E),
                      Typed = [case Entry of
                                     #{ino := ENid} -> Entry#{file_type := ?ERX_F2FS_FT_REG_FILE};
                                     #{} -> Entry
                                 end || Entry <- Entries],
                      erx_f2fs_core:put_block(Core, {RootNid, 0}, {dentry, erx_f2fs_codec:encode_dentry_block(Area#{entries := Typed})})
              end,
    {Volume, _Device} = start_on(crafted(Base, Retyped), read_write),
    Links = fun(Node) -> {ok, #{nlink := N}} = erx_f2fs_calls:getattr(Node, Volume), N end,
    ?assertEqual({4, 2}, {Links(Root), Links(O)}),
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"e">>, O, <<"e">>, Volume)),
    ?assertEqual({3, 3}, {Links(Root), Links(O)}),
    %% A directory has one name, so its i_pino follows it, as fsck.f2fs
    %% checks against its "..".
    {MovedNid, ONid} = {nid(E), nid(O)},
    ?assertMatch(#{dirty := #{MovedNid := {inode, #{i_pino := ONid, i_name := <<"e">>}}}},
                 erx_f2fs_core:view(maps:get(core, erx_f2fs_calls:state(Volume)))),
    ?assertEqual({error, einval}, erx_f2fs_calls:rename(Root, <<"o">>, E, <<"o">>, Volume)),
    ?assertMatch({ok, E, {?ERX_P9_QTDIR, _, _}}, erx_f2fs_calls:walk(O, <<"e">>, Volume)),
    {ok, Handle} = erx_f2fs_calls:open(O, 0, Volume),
    {ok, Dirents} = erx_f2fs_calls:readdir(Handle, 0, 64, Volume),
    ?assertMatch([{_, _, ?ERX_P9_DT_DIR, <<"e">>}], [Dirent || {_, _, _, <<"e">>} = Dirent <- Dirents]),
    stop(Volume).

%%% Holds, orphans and truncates

%% The counts a running volume's state holds.
counts(Volume) ->
    #{counts := Counts} = erx_f2fs_core:view(maps:get(core, erx_f2fs_calls:state(Volume))),
    Counts.

%% Counts with Delta added to each.
plus(Counts, Delta) -> maps:map(fun(_Name, Count) -> Count + Delta end, Counts).

%% Done() once it answers true, polled for at most two seconds.
wait_until(Done) -> wait_until(Done, 200).

wait_until(Done, 0) -> ?assert(Done());
wait_until(Done, Tries) ->
    case Done() of
        true -> ok;
        false -> timer:sleep(10), wait_until(Done, Tries - 1)
    end.

%% The bytes of file block Block through Handle, up to the size.
block_at(Volume, Handle, Block) ->
    {ok, Bytes} = erx_f2fs_calls:read(Handle, Block * ?BLOCK, ?BLOCK, Volume),
    Bytes.

%% A file unlinked while its handle holds it, and one replaced by a rename
%% while another grant's handle holds it, stay readable through their
%% handles with no link, and the first is an orphan of the checkpoint an
%% fsync writes; each is freed once its last hold goes, by a clunk and a
%% forget or by the grant's end, and the counts and the medium the unmount
%% leaves show nothing of either.
an_unlinked_file_stays_readable_until_its_last_hold_goes_test() ->
    {Volume, Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    Before = counts(Volume),
    {A, Handle} = file(Volume, Root, <<"a">>),
    Bytes = binary:copy(<<"held">>, 3000),
    ?assertEqual({ok, byte_size(Bytes), 0}, erx_f2fs_calls:write(Handle, 0, Bytes, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"a">>, file, Volume)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:walk(Root, <<"a">>, Volume)),
    ?assertEqual(Bytes, contents(Volume, Handle)),
    ?assertMatch({ok, #{nlink := 0}}, erx_f2fs_calls:getattr(A, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(Handle, Volume)),
    {Synced, _} = gen_server:call(Device, journal),
    ANid = nid(A),
    ?assertMatch(#{orphans := [ANid]}, mount_of(Synced)),
    Test = self(),
    Grant = spawn_link(fun() ->
                               {N, H} = file(Volume, Root, <<"b">>),
                               {ok, 4, 0} = erx_f2fs_calls:write(H, 0, <<"bbbb">>, Volume),
                               Test ! {made, N, H},
                               receive stop -> ok end
                       end),
    {B, BHandle} = receive {made, N, H} -> {N, H} end,
    {_C, _CHandle} = file(Volume, Root, <<"c">>),
    ?assertEqual(ok, erx_f2fs_calls:rename(Root, <<"c">>, Root, <<"b">>, Volume)),
    ?assertEqual(<<"bbbb">>, contents(Volume, BHandle)),
    Down = monitor(process, Grant),
    unlink(Grant),
    Grant ! stop,
    receive {'DOWN', Down, process, Grant, _} -> ok end,
    wait_until(fun() -> erx_f2fs_calls:getattr(B, Volume) =:= {error, estale} end),
    ?assertEqual(Bytes, contents(Volume, Handle)),
    ok = erx_f2fs_calls:clunk(Handle, Volume),
    ?assertEqual(Bytes, contents(Volume, Handle)),
    ok = erx_f2fs_calls:forget(A, Volume),
    ?assertEqual({error, estale}, erx_f2fs_calls:read(Handle, 0, 1, Volume)),
    Expected = plus(Before, 1),
    ?assertEqual(Expected, counts(Volume)),
    ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
    {After, _Journal} = gen_server:call(Device, journal),
    ?assertMatch({#{orphans := []}, Expected}, {mount_of(After), counts_on(After)}),
    ?assertEqual([{[<<"b">>], <<>>}], paths_on(After)).

%% A removed directory a walk still holds takes no new name.
a_removed_directory_takes_no_name_test() ->
    {Volume, _Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    D = directory(Volume, Root, <<"d">>),
    {_F, _} = file(Volume, Root, <<"f">>),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"d">>, directory, Volume)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:make(D, <<"x">>, {file, 8#644, ?ERX_P9_O_RDWR}, Volume)),
    ?assertEqual({error, enoent}, erx_f2fs_calls:rename(Root, <<"f">>, D, <<"f">>, Volume)),
    ?assertMatch({ok, #{nlink := 0}}, erx_f2fs_calls:getattr(D, Volume)),
    stop(Volume).

%% The marks a workload writes: a block of byte K at file block Block for
%% each {Block, K}.
marked(Volume, Handle, Marks) ->
    [?assertEqual({ok, ?BLOCK, Block * ?BLOCK},
                  erx_f2fs_calls:write(Handle, Block * ?BLOCK, binary:copy(<<K>>, ?BLOCK), Volume))
     || {Block, K} <- Marks],
    ok.

%% The file blocks of a sparse file whose node trees take Nodes direct
%% nodes, each block in a direct node of its own: past every inode's
%% address array and within the first direct node's span, then a node's
%% span on.
sparse_blocks(Nodes) -> [1000 + K * 1018 || K <- lists:seq(0, Nodes - 1)].

%% Truncates free the slots and nodes past the size they set, across the
%% address array and the direct, indirect and double indirect trees, a
%% node cut by the size keeping what lies before it; the block holding a
%% size inside it is rewritten with zeros past the size; a size raised by
%% setattr, or by a write past the block holding it, reads zeros past the
%% old size; i_blocks and the counts follow each step. Every crash state of
%% the checkpoints between mounts at one of them, with the size and the
%% marks of that checkpoint.
truncates_free_what_lies_past_the_size_and_survive_every_cut_test_() ->
    {timeout, 1800,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             Root = root_of(Volume),
             {F, Handle} = file(Volume, Root, <<"f">>),
             Fresh = counts(Volume),
             Marks = [{0, 1}, {5, 2}, {1000, 3}, {2500, 4}, {3500, 5}, {600000, 6}, {1020000, 7},
                      {1500000, 8}, {2100000, 9}],
             ok = marked(Volume, Handle, Marks),
             Size = fun() -> {ok, #{size := S}} = erx_f2fs_calls:getattr(F, Volume), S end,
             IBlocks = fun() -> {ok, #{blocks := Bs}} = erx_f2fs_calls:getattr(F, Volume), Bs div (?BLOCK div 512) end,
             Read = fun(Block) -> block_at(Volume, Handle, Block) end,
             ?assertEqual(2100001 * ?BLOCK, Size()),
             [?assertEqual(binary:copy(<<K>>, ?BLOCK), Read(Block)) || {Block, K} <- Marks],
             ?assertEqual(<<0:(?BLOCK * 8)>>, Read(7)),
             %% Nine data blocks; nodes: the inode, two direct, two indirect
             %% and the double indirect trees' nodes on the marks' paths.
             Nodes = 1 + 2 + (1 + 3) + (1 + 1) + (1 + 1 + 1),
             #{valid_block_count := FreshBlocks, valid_node_count := FreshNodes} = Fresh,
             ?assertEqual(Fresh#{valid_block_count := FreshBlocks + 9 + Nodes - 1,
                                 valid_node_count := FreshNodes + Nodes - 1}, counts(Volume)),
             ?assertEqual(9 + Nodes, IBlocks()),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             Setattr = fun(Changes) -> set_attrs({node, F}, Changes, Volume) end,
             Step = fun(NewSize, Data, Freed) ->
                            Counts = counts(Volume),
                            I0 = IBlocks(),
                            ?assertEqual(ok, Setattr(#{size => NewSize})),
                            ?assertEqual(NewSize, Size()),
                            ?assertEqual(I0 - Data - Freed, IBlocks()),
                            ?assertEqual(Counts#{valid_block_count := maps:get(valid_block_count, Counts) - Data - Freed,
                                                 valid_node_count := maps:get(valid_node_count, Counts) - Freed},
                                         counts(Volume))
                    end,
             %% Inside indirect tree 1: the double indirect tree, indirect
             %% tree 2 and the mark past the cut in tree 1 go.
             Step(1000000 * ?BLOCK + 7, 3, 3 + 2 + 1),
             [?assertEqual(binary:copy(<<K>>, ?BLOCK), Read(Block)) || {Block, K} <- Marks, Block < 1000000],
             ?assertEqual(<<>>, Read(1500000)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             %% Inside the second direct tree: indirect tree 1 goes whole.
             Step(2600 * ?BLOCK + 10, 2, 3),
             %% Inside a mapped block: its bytes past the size are zeroed,
             %% and the second direct tree goes.
             Step(1000 * ?BLOCK + 100, 1, 1),
             ?assertEqual(binary:copy(<<3>>, 100), Read(1000)),
             %% Raised by setattr, then by a write past the size's block.
             ?assertEqual(ok, Setattr(#{size => 5000 * ?BLOCK})),
             ?assertEqual(<<(binary:copy(<<3>>, 100))/binary, 0:((?BLOCK - 100) * 8)>>, Read(1000)),
             ?assertEqual(<<0:(?BLOCK * 8)>>, Read(3000)),
             ?assertEqual({ok, 4, 7000 * ?BLOCK + 1}, erx_f2fs_calls:write(Handle, 7000 * ?BLOCK + 1, <<"tail">>, Volume)),
             ?assertEqual(<<0:(?BLOCK * 8)>>, Read(4999)),
             ?assertEqual(<<0, "tail">>, Read(7000)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             %% Emptied by an open with O_TRUNC: only the inode is left.
             ?assertMatch({ok, _}, erx_f2fs_calls:open(F, ?ERX_P9_O_RDWR bor ?ERX_P9_O_TRUNC, Volume)),
             ?assertEqual({0, 1, Fresh}, {Size(), IBlocks(), counts(Volume)}),
             %% A setattr of the mode and the times, kept by the checkpoint.
             ?assertEqual(ok, Setattr(#{mode => 8#600, atime => 1234567890123456789, mtime => now})),
             ?assertMatch({ok, #{mode := 8#100600, atime_sec := 1234567890, atime_nsec := 123456789}},
                          erx_f2fs_calls:getattr(F, Volume)),
             ?assertEqual({error, einval}, Setattr(#{atime => -1})),
             ?assertEqual({error, eperm}, Setattr(#{uid => 7})),
             ?assertEqual({error, einval}, set_attrs({open, element(2, erx_f2fs_calls:open(F, 0, Volume))}, #{size => 0}, Volume)),
             ?assertEqual({error, eisdir}, set_attrs({node, Root}, #{size => 0}, Volume)),
             ?assertEqual({error, efbig}, Setattr(#{size => 1 bsl 50})),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             ?assertEqual({V0 + 5, Fresh}, {version(After), counts_on(After)}),
             {V2, _} = start_on(After, read_only),
             ?assertMatch({ok, #{mode := 8#100600, size := 0, atime_sec := 1234567890}},
                          erx_f2fs_calls:getattr(node(V2, [<<"f">>]), V2)),
             stop(V2),
             %% What each checkpoint commits: the size and the marks read.
             Committed = #{V0 => absent, V0 + 1 => absent, V0 + 2 => {2100001 * ?BLOCK, Marks},
                           V0 + 3 => {1000000 * ?BLOCK + 7, [M || {B, _} = M <- Marks, B < 1000000]},
                           V0 + 4 => {7000 * ?BLOCK + 5, [{0, 1}, {5, 2}]}, V0 + 5 => {0, []}},
             cuts(Medium, Journal, fun(Crashed) -> committed_file(Crashed, Committed) end)
     end}.

%% Crashed's file f as the checkpoint it mounts at committed it, by
%% version in Committed: absent, or its size and its marks, {Block, K}
%% each.
committed_file(Crashed, Committed) ->
    V = version(Crashed),
    {RO, _} = start_on(Crashed, read_only),
    Root = root_of(RO),
    case maps:get(V, Committed) of
        absent ->
            ?assertEqual({V, {error, enoent}}, {V, erx_f2fs_calls:walk(Root, <<"f">>, RO)});
        {Size, Kept} ->
            {ok, Node, _} = erx_f2fs_calls:walk(Root, <<"f">>, RO),
            {ok, H} = erx_f2fs_calls:open(Node, 0, RO),
            ?assertMatch({V, {ok, #{size := Size}}}, {V, erx_f2fs_calls:getattr(Node, RO)}),
            [?assertEqual({V, binary:copy(<<K>>, ?BLOCK)}, {V, block_at(RO, H, B)}) || {B, K} <- Kept]
    end,
    stop(RO).

%% A file of more nodes than one step frees, removed while a handle holds
%% it: every crash state of the volume's writes mounts at one of its
%% checkpoints, the one a checkpoint call wrote while the handle held the file
%% listing it as an orphan, and a read-write mount frees that orphan in
%% steps before its mount checkpoint, so its counts return to the fresh
%% volume's and the orphan list is empty.
an_orphan_is_freed_by_the_mount_after_every_cut_test_() ->
    {timeout, 1800,
     fun() ->
             Medium = fresh(),
             V0 = version(Medium),
             Fresh = counts_on(Medium),
             {Volume, Device} = start_on(Medium, read_write),
             Root = root_of(Volume),
             {A, Handle} = file(Volume, Root, <<"a">>),
             Marks = [{Block, 16#a5} || Block <- sparse_blocks(66)],
             ok = marked(Volume, Handle, Marks),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             Written = counts(Volume),
             ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"a">>, file, Volume)),
             ?assertEqual(ok, erx_f2fs_volume:checkpoint(Volume, #{freeze => false})),
             [?assertEqual(binary:copy(<<K>>, ?BLOCK), block_at(Volume, Handle, B)) || {B, K} <- Marks],
             ok = erx_f2fs_calls:clunk(Handle, Volume),
             ok = erx_f2fs_calls:forget(A, Volume),
             ?assertEqual(Fresh, counts(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, Journal} = gen_server:call(Device, journal),
             ?assertEqual(V0 + 4, version(After)),
             cuts(Medium, Journal, fun(Crashed) ->
                                           #{checkpoint := #{checkpoint_ver := V}, orphans := Orphans} =
                                               mount_of(Crashed),
                                           ?assertEqual({V, V =:= V0 + 3}, {V, Orphans =:= [nid(A)]}),
                                           {RW, D} = start_on(Crashed, read_write),
                                           Names = case V of
                                                       _ when V =:= V0 + 2 -> [<<"a">>];
                                                       _ -> []
                                                   end,
                                           ?assertEqual({V, {ok, Names}}, {V, listed(RW, root_of(RW))}),
                                           ok = erx_f2fs_volume:unmount(RW),
                                           {Mounted, _} = gen_server:call(D, journal),
                                           Counts = case V of
                                                        _ when V =:= V0 + 2 -> Written;
                                                        _ -> Fresh
                                                    end,
                                           ?assertMatch({V, #{orphans := []}, Counts},
                                                        {V, mount_of(Mounted), counts_on(Mounted)})
                                   end)
     end}.

%% Files truncated within a block and raised by setattr, through a handle
%% and through the node; one whose indirect node a truncate cuts away and
%% that a write past a gap extends; one emptied by O_TRUNC; and one removed
%% while its handle holds it, checkpointed so, then released: the paths.
truncate_workload(Volume, Root) ->
    {F1, H1} = file(Volume, Root, <<"t1">>),
    ok = marked(Volume, H1, [{0, 1}, {1, 2}, {2, 3}]),
    ?assertEqual(ok, set_attrs({open, H1}, #{size => 5000}, Volume)),
    ?assertEqual(ok, set_attrs({node, F1}, #{size => 20000}, Volume)),
    {_F2, H2} = file(Volume, Root, <<"t2">>),
    ok = marked(Volume, H2, [{0, 4}, {3500, 5}]),
    ?assertEqual(ok, set_attrs({open, H2}, #{size => 2600 * ?BLOCK + 10}, Volume)),
    ?assertEqual({ok, 1, 2700 * ?BLOCK}, erx_f2fs_calls:write(H2, 2700 * ?BLOCK, <<"z">>, Volume)),
    {F3, H3} = file(Volume, Root, <<"t3">>),
    ok = marked(Volume, H3, [{0, 6}]),
    ?assertMatch({ok, _}, erx_f2fs_calls:open(F3, ?ERX_P9_O_RDWR bor ?ERX_P9_O_TRUNC, Volume)),
    {F4, H4} = file(Volume, Root, <<"gone">>),
    ok = marked(Volume, H4, [{0, 7}, {1000, 8}]),
    ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"gone">>, file, Volume)),
    ?assertEqual(ok, erx_f2fs_calls:fsync(H4, Volume)),
    ok = erx_f2fs_calls:clunk(H4, Volume),
    ok = erx_f2fs_calls:forget(F4, Volume),
    {_F5, H5} = file(Volume, Root, <<"t4">>),
    ok = marked(Volume, H5, [{0, 9}]),
    ?assertEqual(ok, set_attrs({open, H5}, #{size => 1}, Volume)),
    Paths = paths(Volume, Root),
    T1 = <<(binary:copy(<<1>>, ?BLOCK))/binary, (binary:copy(<<2>>, 5000 - ?BLOCK))/binary, 0:(15000 * 8)>>,
    ?assertMatch([{[<<"t1">>], T1}, {[<<"t2">>], _}, {[<<"t3">>], <<>>}, {[<<"t4">>], <<9>>}], Paths),
    [_, {_, T2}, _, _] = Paths,
    ?assertEqual({2700 * ?BLOCK + 1, binary:copy(<<4>>, ?BLOCK), <<"z">>},
                 {byte_size(T2), binary:part(T2, 0, ?BLOCK), binary:part(T2, 2700 * ?BLOCK, 1)}),
    ?assertEqual(<<0:((2700 - 1) * ?BLOCK * 8)>>, binary:part(T2, ?BLOCK, (2700 - 1) * ?BLOCK)),
    Paths.

the_truncate_workload_reads_back_after_unmount_test_() ->
    {timeout, 600,
     fun() ->
             {{Partition, Blocks} = After, Expected} = made_on(fresh(), fun truncate_workload/2),
             ?assertEqual(Expected, paths_on(After)),
             ?assertMatch(#{orphans := []}, mount_of(After)),
             %% The block holding t4's size of one byte holds zeros past it
             %% on the medium, not the bytes the file held there.
             {ok, Mounted} = mounted(image(Partition, Blocks)),
             #{stat := Stat} = core_reader(image(Partition, Blocks), Mounted),
             {ok, #{inode := Nid}} = Stat([<<"t4">>]),
             {ok, Inode} = direct(image(Partition, Blocks), Mounted, fun(B) -> erx_f2fs_core:inode(Mounted, Nid, B) end),
             {ok, {_, _, Address}} = direct(image(Partition, Blocks), Mounted, fun(B) -> erx_f2fs_core:slot(Mounted, Inode, 0, B) end),
             ?assertEqual(<<9, 0:((?BLOCK - 1) * 8)>>, block(After, Address))
     end}.

%% A medium with a file of more nodes than one step frees, removed, and
%% checkpointed after the first of its freeing steps, beside a file kept:
%% the medium and the removed file's nid.
orphan_between_steps() ->
    {Medium, {Root, A}} = made_on(fresh(), fun(Volume, Root) ->
                                                    {A, H} = file(Volume, Root, <<"a">>),
                                                    ok = marked(Volume, H, [{B, 16#3c} || B <- sparse_blocks(66)]),
                                                    {_K, HK} = file(Volume, Root, <<"keep">>),
                                                    {ok, 4, 0} = erx_f2fs_calls:write(HK, 0, <<"keep">>, Volume),
                                                    {Root, A}
                                            end),
    Step = fun(Core, Change, Read) ->
                   {Answer, _Altered, Changed} = Read(fun(Given) -> erx_f2fs_core:change(Core, Change, 0, Given) end),
                   {Answer, Changed}
           end,
    Mid = crafted(Medium, fun(Core, Read) ->
                                  {ok, Unlinked} = Step(Core, {unlink, nid(Root), <<"a">>}, Read),
                                  {more, Stepped} = Step(Unlinked, {reap, nid(A)}, Read),
                                  Stepped
                          end),
    {Mid, nid(A)}.

%% A file of more nodes than one step frees, removed and checkpointed
%% between its freeing steps, is an orphan of that checkpoint, which lists
%% nothing of it, and a read-write mount frees the rest of it.
an_orphan_checkpointed_between_its_freeing_steps_is_freed_by_the_mount_test_() ->
    {timeout, 600,
     fun() ->
             {Mid, A} = orphan_between_steps(),
             ?assertMatch(#{orphans := [A]}, mount_of(Mid)),
             ?assertEqual([{[<<"keep">>], <<"keep">>}], paths_on(Mid)),
             {Volume, Device} = start_on(Mid, read_write),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             %% What is left is the kept file: its inode and its one block.
             #{valid_block_count := Blocks, valid_node_count := Nodes, valid_inode_count := Inodes} =
                 counts_on(fresh()),
             ?assertEqual({#{orphans => []}, #{valid_block_count => Blocks + 2, valid_node_count => Nodes + 1,
                                               valid_inode_count => Inodes + 1}},
                          {maps:with([orphans], mount_of(After)), counts_on(After)}),
             ?assertEqual([{[<<"keep">>], <<"keep">>}], paths_on(After))
     end}.

%%% Failure paths of orphans and truncates

%% The log no request of erXos's volume writes, in which a crafted state
%% takes sections.
-define(COLD_DATA, 2).
-define(WARM_NODE, (?ERX_F2FS_LOG_HOT_NODE + 1)).
%% A section's blocks on erXos's volumes, one segment a section.
-define(SECTION_BLOCKS, (1 bsl ?ERX_F2FS_LOG_BLOCKS_PER_SEG)).

%% A read-write mount whose orphan's freeing fails a block read refuses the
%% volume eio, never eintegrity: the block's bytes are unknown, not wrong.
%% The orphan is held open across an ordinary checkpoint, which lists it,
%% and the next mount's core state reads its nodes once, rebuilding the node
%% logs' summaries; with a data share of 0 the freeing reads them again, as
%% after the share evicted them, and the device refuses each block's second
%% read.
a_mount_whose_orphan_freeing_fails_a_read_answers_eio_test() ->
    {Volume, Device} = start_on(fresh(), read_write),
    Root = root_of(Volume),
    {_Orphan, _Held} = file(Volume, Root, <<"orphan">>),
    ok = erx_f2fs_calls:unlink(Root, <<"orphan">>, file, Volume),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    {Orphaned, _Journal} = gen_server:call(Device, journal),
    stop(Volume),
    ?assertMatch(#{orphans := [_]}, mount_of(Orphaned)),
    process_flag(trap_exit, true),
    Refused = start_on(Orphaned, read_write, #{failing => {reread, #{}}, shares => ?NO_DATA_SHARE}),
    process_flag(trap_exit, false),
    ?assertEqual({error, eio}, Refused).

%% An orphan whose freeing fails a read stays one for the mount, logged:
%% no later request tries it again, its blocks and nodes stay counted, and
%% the unmount's checkpoint lists it, and the next read-write mount frees
%% it. (A mount whose freeing fails refuses the volume, eintegrity, as
%% a_crafted_xattr_nid_never_frees_another_files_node_test shows for a
%% failed check.)
an_orphan_whose_freeing_fails_a_read_stays_one_for_the_mount_test_() ->
    {timeout, 600,
     fun() ->
             {Medium, A} = made_on(fresh(), fun(Volume, Root) ->
                                                    {A, H} = file(Volume, Root, <<"a">>),
                                                    ok = marked(Volume, H, [{B, 16#5a} || B <- sparse_blocks(3)]),
                                                    A
                                            end),
             {Volume, Device} = start_on(Medium, read_write),
             Root = root_of(Volume),
             ?assertMatch({ok, A, _}, erx_f2fs_calls:walk(Root, <<"a">>, Volume)),
             ?assertEqual(ok, erx_f2fs_calls:unlink(Root, <<"a">>, file, Volume)),
             Held = counts(Volume),
             ok = gen_server:call(Device, {failing, read}),
             ok = erx_f2fs_calls:forget(A, Volume),
             _ = erx_f2fs_calls:state(Volume),
             ok = gen_server:call(Device, {failing, none}),
             ?assertEqual(Held, counts(Volume)),
             %% A request after it, which reads, leaves the orphan as it is.
             {_B, _} = file(Volume, Root, <<"b">>),
             ?assertEqual(plus(Held, 1), counts(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {After, _Journal} = gen_server:call(Device, journal),
             Counts = plus(Held, 1),
             Orphan = nid(A),
             ?assertMatch({#{orphans := [Orphan]}, Counts}, {mount_of(After), counts_on(After)}),
             {Healthy, HealthyDevice} = start_on(After, read_write),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Healthy)),
             {Freed, _} = gen_server:call(HealthyDevice, journal),
             ?assertEqual({#{orphans => []}, plus(counts_on(fresh()), 1)},
                          {maps:with([orphans], mount_of(Freed)), counts_on(Freed)})
     end}.

%% Core with one block of file G set in the last block of each section
%% the cold data log leaves, from file block Block on, until Left free
%% sections remain, so a mount counts none of those sections free but the
%% log's own.
filled(Core, G, Block, Left, Read) ->
    case length(erx_f2fs_core:free_sections(Core)) > Left of
        false ->
            Core;
        true ->
            {ok, Addresses, Claimed} = erx_f2fs_core:allocate(Core, ?COLD_DATA, ?SECTION_BLOCKS),
            Set = Read(fun(Given) ->
                               case erx_f2fs_core:write(Claimed, nid(G), [{Block, <<0:(?BLOCK * 8)>>}],
                                                        (Block + 1) * ?BLOCK, 0, Given) of
                                   {ok, {_Altered, Dirty}} ->
                                       [{{Owner, Index}, data, _, _}] = erx_f2fs_core:file_blocks(Dirty, {file, nid(G)}),
                                       erx_f2fs_core:drained(Dirty, Owner, Index, lists:last(Addresses), Given);
                                   Other ->
                                       Other
                               end
                       end),
            filled(Set, G, Block + 1, Left, Read)
    end.

%% A read-write mount whose checkpoint lists an orphan, on a volume of
%% one free section, fewer than need + 2 for any need, where the room rule
%% refuses its freeing, cleans first: the sections each holding one block
%% of g are victims, and once their blocks are moved and the sections
%% freed, the orphan is freed and the volume mounts read-write.
a_mount_with_no_room_to_free_its_orphans_cleans_to_free_them_test_() ->
    {timeout, 600,
     fun() ->
             {Base, {Root, O, G}} = made_on(fresh(), fun(Volume, Root) ->
                                                            {O, HO} = file(Volume, Root, <<"o">>),
                                                            ok = marked(Volume, HO, [{0, 1}]),
                                                            {G, _} = file(Volume, Root, <<"g">>),
                                                            {Root, O, G}
                                                    end),
             Medium = crafted(Base, fun(Core, Read) ->
                                            {ok, _Altered, Unlinked} =
                                                Read(fun(Given) ->
                                                             erx_f2fs_core:change(Core, {unlink, nid(Root), <<"o">>}, 0, Given)
                                                     end),
                                            filled(Unlinked, G, 0, 1, Read)
                                    end),
             ?assertEqual([nid(O)], maps:get(orphans, mount_of(Medium))),
             {Volume, Device} = start_on(Medium, read_write),
             ?assertMatch({ok, _, _, _},
                          erx_f2fs_calls:make(root_of(Volume), <<"x">>, {file, 8#644, ?ERX_P9_O_RDWR}, Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             ?assertEqual([], maps:get(orphans, mount_of(element(1, gen_server:call(Device, journal)))))
     end}.

%% A truncate whose later step the room rule refuses, on a volume the
%% cleaner can make no room on, answers enospc with
%% the size already set, which the checkpoint the refusal took commits,
%% and every node and block past the size still counted; the next
%% truncate, on a mount with room, frees them.
a_truncate_the_room_rule_stops_keeps_its_size_and_the_next_frees_the_rest_test_() ->
    {timeout, 900,
     fun() ->
             {Medium, {F, G, Pads}} =
                 made_on(fresh(), fun(Volume, Root) ->
                                          {F, H} = file(Volume, Root, <<"f">>),
                                          ok = marked(Volume, H, [{B, 16#77} || B <- sparse_blocks(66)]),
                                          {G, _} = file(Volume, Root, <<"g">>),
                                          {F, G, [element(1, file(Volume, Root, <<"p", (integer_to_binary(I))/binary>>))
                                               || I <- lists:seq(1, 20)]}
                                  end),
             {ok, Volume, Device} = start_on(Medium, read_write, #{shares => ?CHARGE_FIRST}),
             Root = root_of(Volume),
             {{_Partition, Blocks}, _} = gen_server:call(Device, journal),
             Read = reader(maps:get(volume, erx_f2fs_calls:state(Volume)), Blocks),
             %% Three free sections, the others each holding a block of g;
             %% dirty blocks one short of the charge's bound: new files'
             %% inodes and the root's blocks, then committed inodes made
             %% dirty, f's among them; and the warm node log placed so that a
             %% checkpoint of the dirty nodes ends at its section's last
             %% block, which a mount after a cut moves past: need is 1. The
             %% size step fits; the first prune step, which dirties the node
             %% the size cuts, makes need 2, so the volume checkpoints, which
             %% takes no section, and the retry, whose dirty nodes the log's
             %% one block left cannot hold, finds need 2 again.
             Bound = erx_f2fs_mount:walk_blocks(),
             ok = made_until(Volume, Root, 1, fun() -> dirty_blocks(Volume) >= Bound - length(Pads) end),
             Patch = fun(P) -> erx_f2fs_calls:replace_state(Volume, fun(#{core := Core} = S) -> S#{core := P(Core)} end) end,
             Patch(fun(Core) -> filled(Core, G, 0, 4, Read) end),
             Top = lists:sublist([F | Pads], Bound - 1 - dirty_blocks(Volume)),
             Patch(fun(Core) -> dirtied(Core, Top, Read) end),
             #{volume := #{superblock := #{main_blkaddr := Main}}} = erx_f2fs_calls:state(Volume),
             Patch(fun(Core) -> ending_its_section(Core, Main) end),
             Patch(fun(Core) -> filled(Core, G, 1000, 3, Read) end),
             %% Every closed section passed over, as if a cleaning step over
             %% each had failed, so cleaning makes no room.
             Patch(fun(Core) -> lists:foldl(fun({Sec, _}, C) -> erx_f2fs_core:pass_over(C, Sec) end,
                                            Core, erx_f2fs_core:closed(Core))
                   end),
             ?assertEqual({Bound - 1, 3, 1},
                          {dirty_blocks(Volume), free_sections(Volume), erx_f2fs_plan:need(core(Volume))}),
             Before = counts(Volume),
             Size = hd(sparse_blocks(66)) * ?BLOCK,
             V0 = version(element(1, gen_server:call(Device, journal))),
             ?assertEqual({error, enospc}, set_attrs({node, F}, #{size => Size}, Volume)),
             %% The refusal's checkpoint committed the size step.
             ?assertEqual({V0 + 1, 3}, {version(element(1, gen_server:call(Device, journal))), free_sections(Volume)}),
             ?assertMatch({ok, #{size := Size}}, erx_f2fs_calls:getattr(F, Volume)),
             ?assertEqual(Before, counts(Volume)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Volume)),
             {Stopped, _} = gen_server:call(Device, journal),
             ?assertEqual(Before, counts_on(Stopped)),
             %% Room made: g removed and freed, as no step of the volume at
             %% two free sections can.
             Roomy = crafted(Stopped, fun(Core, CRead) ->
                                              {ok, _Altered, Unlinked} =
                                                  CRead(fun(Given) ->
                                                                erx_f2fs_core:change(Core, {unlink, nid(Root), <<"g">>}, 0, Given)
                                                        end),
                                              reaped_whole(Unlinked, nid(G), CRead)
                                      end),
             {Again, AgainDevice} = start_on(Roomy, read_write),
             Base = counts(Again),
             ?assertMatch({ok, #{size := Size}}, erx_f2fs_calls:getattr(F, Again)),
             ?assertEqual(ok, set_attrs({node, F}, #{size => Size - ?BLOCK}, Again)),
             %% The second direct node, the first indirect node and its 64
             %% direct nodes, and the 66 marks' blocks go; the first direct
             %% node, cut by the size, stays.
             #{valid_block_count := BaseBlocks, valid_node_count := BaseNodes} = Base,
             Expected = Base#{valid_block_count := BaseBlocks - 66 - 66, valid_node_count := BaseNodes - 66},
             ?assertEqual(Expected, counts(Again)),
             ?assertEqual(ok, erx_f2fs_volume:unmount(Again)),
             {After, _} = gen_server:call(AgainDevice, journal),
             ?assertEqual(Expected, counts_on(After))
     end}.

%% The dirty nodes and dentry blocks of a running volume's state.
dirty_blocks(Volume) ->
    #{dirty := Nodes, dirty_blocks := Dentries} = erx_f2fs_core:view(maps:get(core, erx_f2fs_calls:state(Volume))),
    map_size(Nodes) + map_size(Dentries).

%% Files q1, q2, ... made in Root until Done() answers true.
made_until(Volume, Root, I, Done) ->
    case Done() of
        true ->
            ok;
        false ->
            file(Volume, Root, <<"q", (integer_to_binary(I))/binary>>),
            made_until(Volume, Root, I + 1, Done)
    end.

%% Core with orphan Ino freed by its reap steps.
reaped_whole(Core, Ino, Read) ->
    case Read(fun(Given) -> erx_f2fs_core:change(Core, {reap, Ino}, 0, Given) end) of
        {more, _Altered, Stepped} -> reaped_whole(Stepped, Ino, Read);
        {done, _Altered, Freed} -> Freed
    end.

%% Core with the committed inodes Nids made dirty, unchanged.
dirtied(Core, Nids, Read) ->
    lists:foldl(fun(Nid, C) -> (inode_patch(Nid, fun(Inode) -> Inode end))(C, Read) end, Core, Nids).

%% Core with the warm node log moved on, within its section or into the
%% next, until a checkpoint of its dirty nodes ends at the section's last
%% block.
ending_its_section(Core, Main) ->
    #{nodes := Nodes} = erx_f2fs_core:charge(Core),
    Next = lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(Core)),
    Tail = ?SECTION_BLOCKS - (Next - Main) rem ?SECTION_BLOCKS,
    {ok, _, Moved} = erx_f2fs_core:allocate(Core, ?WARM_NODE, (Tail - Nodes - 1 + ?SECTION_BLOCKS) rem ?SECTION_BLOCKS),
    Moved.

%% The core state of a running volume.
core(Volume) -> maps:get(core, erx_f2fs_calls:state(Volume)).

%% The free sections of a running volume's state.
free_sections(Volume) -> length(erx_f2fs_core:free_sections(core(Volume))).

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, {Owner, _No, _Tree, _Rights} = Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.

%% Names under grant Grant's root, as a record's place.
place({_Owner, No}, Names) -> {grant, No, Names, follow}.

%% Request, a record without its tag, sent to Grant's owner as a caller of its own
%% domain sends one, tagged with a reference, and its reply.
recorded({Owner, _No}, Request) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Request, Tag)),
    receive
        ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply
    after 5000 ->
        erlang:error({no_reply, Request})
    end.
