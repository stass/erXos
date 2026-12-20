%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of a native program's path calls (docs/design-programs.md, "Descriptors
%% and files"): prim_file:erx_call_at/3, which resolves each over the program's table
%% from its working directory, with erx_file_remote:make_dir/3 beneath it, and
%% erx_file_description:path_call/4, the process that runs one for the handler.
%% test/host/erx_prog_path_calls_test.rb runs them on stock's emulator against erXos's
%% prim_file compiled as erx_prim_file_under_test, since stock's own prim_file is
%% preloaded, and seeds the faults that would resolve a program's path over the
%% runtime's own table.
%%
%% The grants are /tmp's, erx_ramfs under erx_fs. The program's grant holds sub, which
%% the program's table binds at /data read-write and at /ro read-only, and secret beside
%% it, which no entry of the program's table reaches. A second grant is bound at /other,
%% and the release at the root. The runtime's own table, the persistent term erx_ns,
%% binds a third grant read-write at /data, /ro and /other, whose f is of another size
%% and which holds no link, so a path resolved over it gives another answer, not a crash.
-module(erx_prog_path_calls_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").
-include("generated/erx_abi.hrl").

-define(AT_REMOVEDIR, 16#200).
-define(CAP, 1000000).
-define(REPLY_BOUND, 30000).
-define(PRIM, erx_prim_file_under_test).
%% Within EUnit's own five seconds a case, so a process that does not end fails its
%% assertion.
-define(DOWN_BOUND, 2000).

%% Fixtures --------------------------------------------------------------

grant() ->
    ok = erx_fs_version:init(),
    Grant = started(erx_fs:start_link(erx_ramfs, ?CAP, rw)),
    unlink(pid(Grant)),
    Grant.

%% The record grant prim_file makes of a table entry's grant.
remote({Owner, No}) -> {Owner, No, rw}.

dir(Grant, Names, Name) ->
    ok = erx_file_remote:make_dir(remote(Grant), {parent, Names, Name}).

file(Grant, Names, Name, Data) ->
    {ok, Fd} = erx_file_remote:open(remote(Grant), {parent, Names, Name}, [write, binary]),
    ok = erx_file_remote:write(Fd, Data),
    ok = erx_file_remote:close(Fd).

link(Grant, Names, Name, Target) ->
    ok = erx_file_remote:make_symlink(remote(Grant), {parent, Names, Name}, Target).

entry(Point, Provider, Root, Rights) ->
    #{point => Point, provider => Provider, root => Root, rights => Rights}.

%% The program's table, with the runtime's own put in its place, and the grants ended
%% after Case.
with_tables(Case) ->
    Program = grant(),
    [dir(Program, [], Name) || Name <- [<<"sub">>, <<"secret">>]],
    file(Program, [<<"sub">>], <<"f">>, <<"abc">>),
    [dir(Program, [<<"sub">>], Name) || Name <- [<<"d">>, <<"e">>, <<"full">>]],
    file(Program, [<<"sub">>, <<"full">>], <<"x">>, <<>>),
    link(Program, [<<"sub">>], <<"l">>, <<"/data/f">>),
    Other = grant(),
    Runtime = grant(),
    file(Runtime, [], <<"f">>, <<"runtime">>),
    Table = [entry([], release, [], ro),
             entry([<<"data">>], {grant, Program, <<"tmp">>}, [<<"sub">>], rw),
             entry([<<"ro">>], {grant, Program, <<"tmp">>}, [<<"sub">>], ro),
             entry([<<"other">>], {grant, Other, <<"tmp">>}, [], rw),
             entry([<<"bin">>], {grant, Program, <<"tmp">>}, [<<"sub">>], rx)],
    persistent_term:put(erx_ns, [entry([], release, [], ro),
                                 entry([<<"data">>], {grant, Runtime, <<"tmp">>}, [], rw),
                                 entry([<<"ro">>], {grant, Runtime, <<"tmp">>}, [], rw),
                                 entry([<<"other">>], {grant, Runtime, <<"tmp">>}, [], rw)]),
    try Case(Table)
    after
        persistent_term:erase(erx_ns),
        [exit(pid(Grant), kill) || Grant <- [Program, Other, Runtime]]
    end.

at(Call, Table) -> ?PRIM:erx_call_at(Call, Table, []).

size_at(Path, Table) ->
    {ok, #file_info{size = Size}} = at({stat, Path, follow}, Table),
    Size.

%% A directory opened through a description (erx_file_description:open/6) with Flags for
%% slot 1: the description, or the open's error.
opened(Path, Flags, Table) ->
    _ = erx_file_description:open(1, Path, Flags, none, Table, []),
    receive {erx_file_opened, 1, Answer} -> Answer after ?REPLY_BOUND -> error(no_open) end.

%% Every entry of the description's listing from its position on, as {Name, Offset,
%% Type}, a page at a time until the end's empty page.
listed(D) ->
    ok = erx_file_description:readdir(D, 2, 512),
    receive
        {erx_file_done, 2, eof} -> [];
        {erx_file_done, 2, {ok, Bytes}} -> unpacked(Bytes) ++ listed(D)
    after ?REPLY_BOUND -> error(no_page)
    end.

unpacked(<<_:13/binary, Offset:64/little, Type:8, Length:16/little, Name:Length/binary, Rest/binary>>) ->
    [{Name, Offset, Type} | unpacked(Rest)];
unpacked(<<>>) ->
    [].

%% Every entry of the description's listing from its position on, as {Name, Offset,
%% Type, Ino}, Ino its qid's path, in pages of Count bytes until the end's empty page.
paged(D, Count) ->
    ok = erx_file_description:readdir(D, 2, Count),
    receive
        {erx_file_done, 2, eof} -> [];
        {erx_file_done, 2, {ok, Bytes}} -> with_inodes(Bytes) ++ paged(D, Count)
    after ?REPLY_BOUND -> error(no_page)
    end.

with_inodes(<<_:8, _:32, Ino:64/little, Offset:64/little, Type:8, Length:16/little, Name:Length/binary,
              Rest/binary>>) ->
    [{Name, Offset, Type, Ino} | with_inodes(Rest)];
with_inodes(<<>>) ->
    [].

%% The inode a program's stat of Path answers, its st_ino.
inode_at(Path, Table) ->
    {ok, #file_info{inode = Inode}} = at({stat, Path, follow}, Table),
    Inode.

%% The compact fixture image of erx_erofs_tests, mounted over its bytes.
image() ->
    {ok, Bytes} = file:read_file(filename:join(os:getenv("ERX_EROFS_FIXTURES"), "compact.img")),
    Source = fun(First, Count) -> {ok, [binary:part(Bytes, Block * 4096, 4096) || Block <- lists:seq(First, First + Count - 1)]} end,
    {ok, Fs} = erx_erofs:mount_source(Source, fun(_) -> ok end),
    Fs.

%% Cases ------------------------------------------------------------------

%% A program's listing (docs/design-programs.md, "Listing a directory"): a grant's
%% directory lists its server's entries less a mount point's name, then the mount point
%% as a directory at 2^62 + 1; a directory of the empty root, which this table has at
%% /, lists only the names leading to the mount points, and an lseek back to 0 lists it
%% again; an open of it that writes is eisdir.
listing_shows_the_mount_points_below_a_directory_test() ->
    with_tables(fun(T0) ->
                        [Program] = [P || #{point := [<<"data">>], provider := {grant, P, _}} <- T0],
                        [Other] = [P || #{point := [<<"other">>], provider := {grant, P, _}} <- T0],
                        T = [entry([<<"data">>], {grant, Program, <<"tmp">>}, [<<"sub">>], rw),
                             entry([<<"data">>, <<"e">>], {grant, Other, <<"tmp">>}, [], rw)],
                        {ok, D, _} = opened(<<"/data">>, 16#10000, T),
                        Listed = listed(D),
                        {Served, [Mount]} = lists:split(length(Listed) - 1, Listed),
                        ?assertEqual({<<"e">>, (1 bsl 62) + 1, 4}, Mount),
                        ?assertEqual([<<"d">>, <<"f">>, <<"full">>, <<"l">>],
                                     lists:sort([N || {N, _, _} <- Served] -- [<<".">>, <<"..">>])),
                        ?assertEqual([], listed(D)),
                        {ok, Root, _} = opened(<<"/">>, 16#10000, T),
                        ?assertEqual([{<<"data">>, (1 bsl 62) + 1, 4}], listed(Root)),
                        ok = erx_file_description:seek(Root, 3, 0, bof),
                        receive {erx_file_done, 3, {ok, 0}} -> ok after ?REPLY_BOUND -> error(no_seek) end,
                        ?assertEqual([{<<"data">>, (1 bsl 62) + 1, 4}], listed(Root)),
                        ?assertEqual({error, eisdir}, opened(<<"/">>, 2, T))
                end).

%% A directory of an EROFS image (the compact fixture at /app) lists as its reader
%% lists it: every entry once, in the image's order, entry i at the offset i, each a
%% regular file whose qid path is the inode a stat of it answers, over pages of a few
%% entries. A grant mounted at /app/many/m lists after them, at 2^62 + 1, with the
%% inode a stat of the mount point answers, which is not 0.
an_image_directory_lists_as_its_reader_does_test() ->
    with_tables(fun(T0) ->
                        [Other] = [P || #{point := [<<"other">>], provider := {grant, P, _}} <- T0],
                        Fs = image(),
                        T = [entry([<<"app">>], {erofs, Fs}, [], ro),
                             entry([<<"app">>, <<"many">>, <<"m">>], {grant, Other, <<"tmp">>}, [], rw)],
                        {ok, Names} = erx_erofs:list_dir(Fs, [<<"many">>]),
                        %% A description that ends, as one resolving over another
                        %% table may, fails this case alone.
                        Trapping = process_flag(trap_exit, true),
                        _ = erx_file_description:open(1, <<"/app/many">>, 16#10000, none, T, []),
                        {ok, D, {dir, [<<"app">>, <<"many">>]}} = receive
                                      {erx_file_opened, 1, Answer} -> Answer;
                                      {'EXIT', _, Why} -> {ended, Why}
                                  after ?DOWN_BOUND -> no_open
                                  end,
                        process_flag(trap_exit, Trapping),
                        Listed = paged(D, 512),
                        ?assertMatch({ok, _, {dir, [<<"app">>, <<"many">>]}}, opened(<<"/app/many">>, 0, T)),
                        ?assertMatch({ok, _, file}, opened(<<"/app/many/", (hd(Names))/binary>>, 0, T)),
                        ?assertEqual(length(Names) + 1, length(Listed)),
                        {Image, [Mount]} = lists:split(length(Names), Listed),
                        ?assertEqual([{Name, I, 8} || {I, Name} <- lists:enumerate(Names)],
                                     [{Name, Offset, Type} || {Name, Offset, Type, _} <- Image]),
                        ?assertEqual([inode_at(<<"/app/many/", Name/binary>>, T) || {Name, _, _, _} <- Image],
                                     [Inode || {_, _, _, Inode} <- Image]),
                        {<<"m">>, MountOffset, 4, MountInode} = Mount,
                        ?assertEqual((1 bsl 62) + 1, MountOffset),
                        ?assertNotEqual(0, MountInode),
                        ?assertEqual(inode_at(<<"/app/many/m">>, T), MountInode),
                        ?assertEqual([], paged(D, 512))
                end).

%% Erlang's change_mode carries the sticky bit to the server as a program's chmod does,
%% ALLPERMS whole, so `chmod +t` works from the shell (erx_file_remote's mode_attr/1).
change_mode_carries_the_sticky_bit_test() ->
    with_tables(fun(T) ->
                        [Program] = [P || #{point := [<<"data">>], provider := {grant, P, _}} <- T],
                        Grant = remote(Program),
                        File = {target, [<<"sub">>, <<"f">>]},
                        ok = erx_file_remote:write_file_info(Grant, File,
                                                             #file_info{mode = 8#1750, atime = 0, mtime = 0}),
                        ?assertMatch(#file_info{mode = 8#101750}, erx_file_remote:read_file_info(Grant, File, true))
                end).

%% A rename between two grants is exdev, as between two UNIX file systems, and leaves
%% the file where it was.
rename_across_two_grants_is_exdev_test() ->
    with_tables(fun(T) ->
                        ?assertEqual({error, exdev}, at({renameat, <<"/data/f">>, [], <<"/other/f">>}, T)),
                        ?assertEqual(3, size_at(<<"/data/f">>, T)),
                        ?assertEqual({error, enoent}, at({stat, <<"/other/f">>, follow}, T))
                end).

%% A rename onto or from a read-only entry of a grant the program also holds read-write,
%% or onto the release, is erofs.
rename_on_a_read_only_entry_is_erofs_test() ->
    with_tables(fun(T) ->
                        ?assertEqual({error, erofs}, at({renameat, <<"/data/f">>, [], <<"/ro/g">>}, T)),
                        ?assertEqual({error, erofs}, at({renameat, <<"/ro/f">>, [], <<"/data/g">>}, T)),
                        ?assertEqual({error, erofs}, at({renameat, <<"/data/f">>, [], <<"/g">>}, T)),
                        ?assertEqual(3, size_at(<<"/data/f">>, T))
                end).

%% ".." stops at the program's root: /data's ".." is the program's root, never the
%% directory of the grant above the entry's root, whose secret the program cannot reach.
dot_dot_stops_at_the_programs_root_test() ->
    with_tables(fun(T) ->
                        Bare = tl(T),
                        ?assertEqual({error, enoent}, at({stat, <<"/data/../secret">>, follow}, Bare)),
                        ?assertEqual({error, enoent},
                                     ?PRIM:erx_call_at({stat, <<"../../../secret">>, follow}, Bare, [<<"data">>])),
                        ?assertMatch({ok, #file_info{size = 3}},
                                     ?PRIM:erx_call_at({stat, <<"../../data/f">>, follow}, Bare, [<<"data">>])),
                        ?assertEqual({error, enoent}, at({mkdir, <<"/data/../../secret/m">>, 8#755}, Bare))
                end).

%% A path call that names the empty root of a table with no / answers it as the
%% read-only directory it is, as a getattr of its open does: a stat by "/" or by ".."
%% past an entry's mount point is a directory, access(2) of it refuses only W_OK, and a
%% chmod of it is erofs, never eio.
the_empty_root_answers_path_calls_test() ->
    with_tables(fun(T) ->
                        Bare = tl(T),
                        Up = fun(Call) -> ?PRIM:erx_call_at(Call, Bare, [<<"data">>, <<"d">>]) end,
                        ?assertMatch({ok, #file_info{type = directory}}, at({stat, <<"/">>, follow}, Bare)),
                        ?assertMatch({ok, #file_info{type = directory}}, Up({stat, <<"../..">>, follow})),
                        ?assertMatch({ok, #file_info{type = directory}}, Up({stat, <<"../../">>, nofollow})),
                        ?assertEqual(ok, Up({access, <<"../..">>, 4 bor 1, follow})),
                        ?assertEqual({error, erofs}, Up({access, <<"../..">>, 2, follow})),
                        ?assertEqual({error, erofs}, Up({chmod, <<"../..">>, 8#755, follow}))
                end).

%% chdir(2) as FreeBSD's kern_chdir answers it, over the program's table: a directory,
%% named from / or from the working directory and through ".." held at the program's
%% root, answers the place it reached as text, which getcwd then answers, a directory of
%% the empty root included; a file, and a
%% link followed to one, are enotdir, and a missing name enoent.
chdir_answers_the_place_it_reached_test() ->
    with_tables(fun(T) ->
                        Bare = tl(T),
                        [?assertEqual({Path, Answer}, {Path, ?PRIM:erx_call_at({chdir, Path}, Bare, Cwd)})
                         || {Path, Cwd, Answer} <- [{<<"/data">>, [], {cwd, <<"/data">>}},
                                                    {<<"/">>, [], {cwd, <<"/">>}},
                                                    {<<"..">>, [<<"data">>], {cwd, <<"/">>}},
                                                    {<<"d">>, [<<"data">>], {cwd, <<"/data/d">>}},
                                                    {<<"/data/d/../e/.">>, [], {cwd, <<"/data/e">>}},
                                                    {<<"../../../secret">>, [<<"data">>], {error, enoent}},
                                                    {<<"/data/f">>, [], {error, enotdir}},
                                                    {<<"l">>, [<<"data">>], {error, enotdir}},
                                                    {<<"/data/missing">>, [], {error, enoent}}]]
                end).

%% An absolute link's text resolves over the program's table: /data/l leads to the
%% program's /data/f, never to the runtime's.
absolute_link_resolves_over_the_programs_table_test() ->
    with_tables(fun(T) ->
                        ?assertMatch({ok, #file_info{type = regular, size = 3}}, at({stat, <<"/data/l">>, follow}, T)),
                        ?assertMatch({ok, #file_info{type = symlink}}, at({stat, <<"/data/l">>, nofollow}, T))
                end).

%% unlink(2) as FreeBSD's kern_funlinkat answers it: a directory is eperm, its mount
%% point's too; a last "." is the lookup's einval, which unlink turns into eperm; and
%% "/" is the degenerate name's eisdir, which it keeps.
unlink_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        [?assertEqual({Path, Answer}, {Path, at({unlinkat, Path, 0}, T)})
                         || {Path, Answer} <- [{<<"/data/d">>, {error, eperm}},
                                               {<<"/data/d/.">>, {error, eperm}},
                                               {<<"/data">>, {error, eperm}},
                                               {<<"/">>, {error, eisdir}},
                                               {<<"/data/missing">>, {error, enoent}},
                                               {<<"/ro/f">>, {error, erofs}},
                                               {<<"/data/f">>, ok}]],
                        ?assertEqual({error, enoent}, at({stat, <<"/data/f">>, follow}, T))
                end).

%% rmdir(2) as kern_frmdirat answers it: a non-empty directory is enotempty, a file
%% enotdir, a last "." einval, "/" eisdir and a mount point ebusy.
rmdir_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        [?assertEqual({Path, Answer}, {Path, at({unlinkat, Path, ?AT_REMOVEDIR}, T)})
                         || {Path, Answer} <- [{<<"/data/full">>, {error, enotempty}},
                                               {<<"/data/f">>, {error, enotdir}},
                                               {<<"/data/e/.">>, {error, einval}},
                                               {<<"/">>, {error, eisdir}},
                                               {<<"/data">>, {error, ebusy}},
                                               {<<"/data/e">>, ok}]],
                        ?assertEqual({error, enoent}, at({stat, <<"/data/e">>, follow}, T))
                end).

%% mkdir(2) makes the directory with the program's mode masked to ACCESSPERMS, as
%% kern_mkdirat does, answers eexist for a name that exists and erofs on a read-only
%% entry.
mkdir_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        ?assertEqual(ok, at({mkdir, <<"/data/m">>, 8#7750}, T)),
                        {ok, #file_info{type = directory, mode = Mode}} = at({stat, <<"/data/m">>, follow}, T),
                        ?assertEqual(8#750, Mode band 8#7777),
                        ?assertEqual({error, eexist}, at({mkdir, <<"/data/f">>, 8#755}, T)),
                        ?assertEqual({error, erofs}, at({mkdir, <<"/ro/n">>, 8#755}, T))
                end).

%% access(2) answers as FreeBSD's kern_accessat: a name that is missing is enoent,
%% W_OK through an entry that takes no write erofs, as ufs_access answers on a
%% read-only mount, and X_OK of a file eacces unless its entry allows execution and
%% its mode has an execute bit (design-app-model.md, The execute bit); a directory
%% is searched through any entry.
access_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        [?assertEqual({Path, Amode, Answer}, {Path, Amode, at({access, Path, Amode, follow}, T)})
                         || {Path, Amode, Answer} <- [{<<"/data/f">>, 0, ok},
                                                      {<<"/data/f">>, 4 bor 2, ok},
                                                      {<<"/data/nope">>, 0, {error, enoent}},
                                                      {<<"/ro/f">>, 4, ok},
                                                      {<<"/ro/f">>, 2, {error, erofs}},
                                                      {<<"/bin/f">>, 2, {error, erofs}},
                                                      {<<"/bin/f">>, 1, {error, eacces}},
                                                      {<<"/ro/d">>, 1, ok},
                                                      {<<"/bin/d">>, 1, ok},
                                                      {<<"/bin">>, 2, {error, erofs}}]],
                        ok = at({chmod, <<"/data/f">>, 8#755, follow}, T),
                        ?assertEqual(ok, at({access, <<"/bin/f">>, 4 bor 1, follow}, T)),
                        %% The same file, its execute bits set, through an rw and an ro entry.
                        ?assertEqual({error, eacces}, at({access, <<"/data/f">>, 1, follow}, T)),
                        ?assertEqual({error, eacces}, at({access, <<"/ro/f">>, 1, follow}, T)),
                        %% The owner's bits gate R_OK, W_OK and a directory's X_OK, as the
                        %% trees' own opens and walks check them (erx_fs:open_permitted/3).
                        ok = at({chmod, <<"/data/f">>, 8#444, follow}, T),
                        ?assertEqual({error, eacces}, at({access, <<"/data/f">>, 2, follow}, T)),
                        ?assertEqual(ok, at({access, <<"/data/f">>, 4, follow}, T)),
                        ok = at({chmod, <<"/data/f">>, 8#200, follow}, T),
                        ?assertEqual({error, eacces}, at({access, <<"/data/f">>, 4, follow}, T)),
                        ?assertEqual(ok, at({access, <<"/data/f">>, 0, follow}, T)),
                        ok = at({chmod, <<"/data/f">>, 8#644, follow}, T),
                        ok = at({mkdir, <<"/data/shut">>, 8#600}, T),
                        ?assertEqual({error, eacces}, at({access, <<"/data/shut">>, 1, follow}, T)),
                        %% A link is followed, or with nofollow answered for itself.
                        ?assertEqual(ok, at({access, <<"/data/l">>, 2, follow}, T)),
                        ?assertEqual(ok, at({access, <<"/data/l">>, 0, nofollow}, T))
                end).

%% chmod(2) sets the mode masked to ALLPERMS, as setfmode does; on an entry that takes
%% no write, an rx entry among them, it is erofs, so a chmod reaches no further than
%% the entry's rights.
chmod_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        ?assertEqual(ok, at({chmod, <<"/data/f">>, 8#600, follow}, T)),
                        {ok, #file_info{mode = Mode}} = at({stat, <<"/data/f">>, follow}, T),
                        ?assertEqual(8#600, Mode band 8#7777),
                        ?assertEqual({error, erofs}, at({chmod, <<"/ro/f">>, 8#755, follow}, T)),
                        ?assertEqual({error, erofs}, at({chmod, <<"/bin/f">>, 8#755, follow}, T)),
                        ?assertEqual({error, enoent}, at({chmod, <<"/data/nope">>, 8#755, follow}, T)),
                        ?assertEqual({error, enoent}, at({chmod, <<"/ro/nope">>, 8#755, follow}, T)),
                        {ok, #file_info{mode = Unchanged}} = at({stat, <<"/ro/f">>, follow}, T),
                        ?assertEqual(8#600, Unchanged band 8#7777)
                end).

%% utimensat(2) sets each time it names and leaves an omitted one, as kern_utimensat
%% does, now being the handler's clock; through an entry that takes no write it is
%% erofs, as on a read-only mount, and a time before the epoch, which the file protocol
%% cannot carry, einval. Both omitted set nothing, yet a missing file is still enoent.
utimens_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        ?assertEqual(ok, at({utimens, <<"/data/f">>, {set, 1000, 5}, {set, 2000, 0}, follow}, T)),
                        ?assertMatch({ok, #file_info{atime = 1000, mtime = 2000}}, at({stat, <<"/data/f">>, follow}, T)),
                        Before = os:system_time(second),
                        ?assertEqual(ok, at({utimens, <<"/data/f">>, omit, now, follow}, T)),
                        {ok, #file_info{atime = 1000, mtime = Now}} = at({stat, <<"/data/f">>, follow}, T),
                        ?assert(Now >= Before),
                        ?assertEqual(ok, at({utimens, <<"/data/f">>, omit, omit, follow}, T)),
                        ?assertEqual({error, einval}, at({utimens, <<"/data/f">>, {set, -1, 0}, omit, follow}, T)),
                        ?assertEqual({error, erofs}, at({utimens, <<"/ro/f">>, now, now, follow}, T)),
                        ?assertEqual({error, erofs}, at({utimens, <<"/bin/f">>, now, omit, follow}, T)),
                        ?assertEqual({error, enoent}, at({utimens, <<"/data/nope">>, now, now, follow}, T)),
                        ?assertEqual({error, enoent}, at({utimens, <<"/data/nope">>, omit, omit, follow}, T)),
                        ?assertMatch({ok, #file_info{atime = 1000}}, at({stat, <<"/data/f">>, follow}, T))
                end).

%% truncate(2) sets the size, as kern_truncate does: a directory is eisdir before
%% the entry's rights are asked, and a read-only entry erofs.
truncate_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        ?assertEqual(ok, at({truncate, <<"/data/f">>, 1}, T)),
                        ?assertEqual(1, size_at(<<"/data/f">>, T)),
                        ?assertEqual(ok, at({truncate, <<"/data/f">>, 5}, T)),
                        ?assertEqual(5, size_at(<<"/data/f">>, T)),
                        ?assertEqual({error, eisdir}, at({truncate, <<"/data/d">>, 0}, T)),
                        ?assertEqual({error, eisdir}, at({truncate, <<"/ro/d">>, 0}, T)),
                        ?assertEqual({error, erofs}, at({truncate, <<"/ro/f">>, 0}, T)),
                        ?assertEqual({error, enoent}, at({truncate, <<"/data/nope">>, 0}, T)),
                        ?assertEqual(5, size_at(<<"/ro/f">>, T))
                end).

%% An open's fsync, ftruncate and fchmod: ftruncate needs the open to write, einval
%% otherwise, as kern_ftruncate answers, and moves no offset; fchmod needs the entry
%% to take a write, whatever the open's access; fsync answers once the server has.
open_calls_answer_as_freebsd_test() ->
    with_tables(fun(T) ->
                        {ok, W, _, _} = ?PRIM:erx_open_at(<<"/data/f">>, 2, none, T, []),
                        {ok, 2} = file:position(W, 2),
                        ?assertEqual(ok, ?PRIM:erx_open_call(W, {ftruncate, 1})),
                        ?assertEqual({ok, 2}, file:position(W, cur)),
                        ?assertEqual(1, size_at(<<"/data/f">>, T)),
                        ?assertEqual(ok, ?PRIM:erx_open_call(W, fsync)),
                        ok = file:close(W),
                        {ok, R, _, _} = ?PRIM:erx_open_at(<<"/data/f">>, 0, none, T, []),
                        ?assertEqual({error, einval}, ?PRIM:erx_open_call(R, {ftruncate, 0})),
                        ?assertEqual(ok, ?PRIM:erx_open_call(R, {fchmod, 8#640})),
                        ?assertEqual(ok, ?PRIM:erx_open_call(R, {futimens, {set, 7, 0}, {set, 9, 1}})),
                        ?assertEqual({error, einval}, ?PRIM:erx_open_call(R, {futimens, omit, {set, -1, 0}})),
                        ?assertMatch({ok, #file_info{atime = 7, mtime = 9}}, at({stat, <<"/data/f">>, follow}, T)),
                        ok = file:close(R),
                        {ok, #file_info{mode = Mode}} = at({stat, <<"/data/f">>, follow}, T),
                        ?assertEqual(8#640, Mode band 8#7777),
                        {ok, Ro, _, _} = ?PRIM:erx_open_at(<<"/ro/f">>, 0, none, T, []),
                        ?assertEqual({error, erofs}, ?PRIM:erx_open_call(Ro, {fchmod, 8#777})),
                        ?assertEqual({error, erofs}, ?PRIM:erx_open_call(Ro, {futimens, now, omit})),
                        ?assertEqual(ok, ?PRIM:erx_open_call(Ro, fsync)),
                        ok = file:close(Ro)
                end).

%% A directory renamed onto a non-empty one is enotempty, as rename(2) answers; the file
%% module's eexist is rename/2's alone.
rename_onto_a_full_directory_is_enotempty_test() ->
    with_tables(fun(T) ->
                        ?assertEqual({error, enotempty}, at({renameat, <<"/data/e">>, [], <<"/data/full">>}, T)),
                        ?assertEqual(ok, at({renameat, <<"/data/f">>, [], <<"/data/g">>}, T)),
                        ?assertEqual(3, size_at(<<"/data/g">>, T))
                end).

%% The handler's runner: one process runs each call over the table it is handed from
%% the working directory and answers the calling process on the call's slot, every open
%% it made already closed, so the owner holds nothing of it while it waits for the next
%% call; it ends at path_caller_end/1. A proxy in front of the program's grant tells
%% the test each open and who made it.
path_call_answers_the_handler_on_its_slot_test() ->
    with_tables(fun([Release, #{provider := {grant, {_, No} = Program, Tree}} = Data | Rest]) ->
                        Test = self(),
                        Proxy = spawn(fun() -> withholding(Program, Test, none) end),
                        T = [Release, Data#{provider := {grant, {Proxy, No}, Tree}} | Rest],
                        Runner = erx_file_description:path_caller(),
                        Monitor = monitor(process, Runner),
                        Answer = fun(Slot, Call, Cwd) ->
                                         ok = erx_file_description:path_call(Runner, Slot, Call, T, Cwd),
                                         receive {erx_path_done, Runner, Slot, Done} -> Done
                                         after ?REPLY_BOUND -> none
                                         end
                                 end,
                        Stat = Answer(7, {stat, <<"f">>, follow}, [<<"data">>]),
                        Changed = Answer(8, {chmod, <<"f">>, 8#600, follow}, [<<"data">>]),
                        Again = Answer(9, {stat, <<"/data/none">>, follow}, []),
                        Opened = opened(),
                        Held = opens_left(Program, 0, 50),
                        ok = erx_file_description:path_caller_end(Runner),
                        Down = receive {'DOWN', Monitor, _, _, Why} -> Why after ?REPLY_BOUND -> none end,
                        exit(Proxy, kill),
                        ?assertMatch({ok, #file_info{size = 3}}, Stat),
                        ?assertEqual(ok, Changed),
                        ?assertEqual([], lists:usort(Opened) -- [Runner]),
                        ?assertEqual(0, Held),
                        ?assertEqual({error, enoent}, Again),
                        ?assertEqual(shutdown, Down)
                end).

%% The runner makes every open of its calls, so the handler's end, which ends the
%% runner linked to it, ends those opens too, while the server still withholds the
%% call's answer. The call is a chmod, a setattr on the file's place. A proxy in front
%% of the program's grant tells the test each open and who made it, and holds back the
%% setattr.
a_handlers_end_releases_its_path_calls_fids_test() ->
    with_tables(fun([Release, #{provider := {grant, {_, No} = Program, Tree}} = Data | Rest]) ->
                        Test = self(),
                        Proxy = spawn(fun() -> withholding(Program, Test, setattr) end),
                        T = [Release, Data#{provider := {grant, {Proxy, No}, Tree}} | Rest],
                        Handler = spawn(fun() ->
                                                Runner = erx_file_description:path_caller(),
                                                ok = erx_file_description:path_call(Runner, 7, {chmod, <<"/data/f">>, 8#600, follow}, T, []),
                                                Test ! {runner, Runner},
                                                receive stop -> ok end
                                        end),
                        Runner = receive {runner, R} -> R after ?REPLY_BOUND -> none end,
                        Opened = withheld_opens(),
                        Monitor = monitor(process, Runner),
                        exit(Handler, kill),
                        Down = receive {'DOWN', Monitor, _, _, Why} -> Why after ?DOWN_BOUND -> none end,
                        exit(Proxy, kill),
                        ?assertEqual([], lists:usort(Opened) -- [Runner]),
                        ?assertEqual(killed, Down),
                        ?assertEqual(0, opens_left(Program, 0, 50))
                end).

%% Takes records as an owner of the caller's own domain does and forwards to Owner
%% every one but those of the operation Held, which it holds back (none holds back
%% nothing, as no record is a none), telling Test the caller of each open and each
%% record held.
withholding({Owner, _No} = Grant, Test, Held) ->
    receive
        ?ERX_FILE_MSG_RECORD(_, Record) when element(1, Record) =:= Held ->
            Test ! withheld;
        ?ERX_FILE_MSG_RECORD(Caller, Record) = Message ->
            [Test ! {opened, Caller} || element(1, Record) =:= open],
            Owner ! Message
    end,
    withholding(Grant, Test, Held).

%% The callers of the opens the proxy has told of so far.
opened() ->
    receive {opened, Caller} -> [Caller | opened()] after 0 -> [] end.

%% The callers of the opens the proxy told of before it held back the setattr.
withheld_opens() ->
    receive
        {opened, Caller} -> [Caller | withheld_opens()];
        withheld -> []
    after ?REPLY_BOUND -> erlang:error(no_setattr)
    end.

%% The opens the grant's owner holds, asked Tries times at most until it holds Count:
%% the owner ends an open at its opener's DOWN, which may reach it after the test's.
opens_left({Owner, _}, _Count, 0) ->
    maps:get(opens, erx_fs:info(Owner));
opens_left({Owner, _} = Grant, Count, Tries) ->
    case erx_fs:info(Owner) of
        #{opens := Count} -> Count;
        #{} -> timer:sleep(20), opens_left(Grant, Count, Tries - 1)
    end.

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.


%% An open names what it reached: a directory opened to read without O_DIRECTORY opens,
%% as FreeBSD's vn_open_vnode opens one, and answers its place, and so does one with
%% O_DIRECTORY; a file answers file. A directory opened to write is eisdir.
an_open_names_what_it_reached_test() ->
    with_tables(fun(T) ->
                        ?assertMatch({ok, _, {dir, [<<"data">>, <<"d">>]}}, opened(<<"/data/d">>, 0, T)),
                        ?assertMatch({ok, _, {dir, [<<"data">>]}}, opened(<<"/data">>, 16#10000, T)),
                        ?assertMatch({ok, _, file}, opened(<<"/data/f">>, 0, T)),
                        ?assertEqual({error, eisdir}, opened(<<"/data/d">>, 2, T))
                end).

%% readlink(2) as FreeBSD's kern_readlinkat answers it: a link's text, its last link
%% not followed, einval for anything else, a directory of the empty root included.
readlink_answers_as_freebsd_test() ->
    with_tables(fun(T) ->
                        ?assertEqual({ok, <<"/data/f">>}, at({readlink, <<"/data/l">>}, T)),
                        ?assertEqual({ok, <<"/data/f">>}, ?PRIM:erx_call_at({readlink, <<"l">>}, T, [<<"data">>])),
                        ?assertEqual({error, einval}, at({readlink, <<"/data/f">>}, T)),
                        ?assertEqual({error, einval}, at({readlink, <<"/data/d">>}, T)),
                        ?assertEqual({error, enoent}, at({readlink, <<"/data/none">>}, T)),
                        ?assertEqual({error, einval}, at({readlink, <<"/">>}, tl(T)))
                end).

%% renameat(2)'s two paths each start from their own place: the source from the call's,
%% the destination from its own.
rename_resolves_each_path_from_its_own_place_test() ->
    with_tables(fun(T) ->
                        ?assertEqual(ok, ?PRIM:erx_call_at({renameat, <<"f">>, [<<"data">>, <<"d">>], <<"g">>},
                                                           T, [<<"data">>])),
                        ?assertEqual(3, size_at(<<"/data/d/g">>, T)),
                        ?assertEqual({error, enoent}, at({stat, <<"/data/f">>, follow}, T))
                end).

%% An lcreate that meets an existing directory is eisdir, as open(2) with O_CREAT
%% answers one (FreeBSD's vn_open_cred): a create never opens a directory, so no
%% directory open is left without the place its relative paths start from.
a_create_never_opens_a_directory_test() ->
    with_tables(fun(T) ->
                        ?assertEqual({error, eisdir}, ?PRIM:erx_open_at(<<"/data/d">>, 0, 8#644, T, [])),
                        ?assertEqual({error, eisdir}, ?PRIM:erx_open_at(<<"/ro/d">>, 0, 8#644, T, []))
                end).
