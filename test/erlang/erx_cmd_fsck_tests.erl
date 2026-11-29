%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The commands `fsck_fat` and `fsck` (docs/design-fsck-fat.md, "The surface" and
%% "Host tests"), run as lines of the shell over FAT16 images erx_fat_damage lays
%% out and writes to a file, and fsck_fat's medium over a fake that records every
%% write. `fsck` runs through a test command, fsckin, that hands erx_cmd_fsck a
%% scratch directory in place of /media, holding a drive's `status` and its raw
%% file at raw/diskN/sN.data, as the media domain serves them.

-module(erx_cmd_fsck_tests).

-include_lib("eunit/include/eunit.hrl").

-behaviour(erx_cmd).
-erx_command(fsckin).
-erx_usage("fsckin [-n | -y] [-t fat] volume ...").

-export([run/2]).

-define(SECTOR, 512).

%%% The test command: fsck, by its name, under the directory the case keeps.

run(Args, Ctx) -> erx_cmd_fsck:run(Args, Ctx#{name := <<"fsck">>}, persistent_term:get({?MODULE, media})).

%%% Images

tree() ->
    [{file, <<"HELLO.TXT">>, 1000},
     {dir, <<"LOST.DIR">>, []},
     {file, <<"X.TXT">>, 1000}].

clean() -> erx_fat_damage:volume(16, tree()).

%% The volume marked dirty, nothing else wrong.
dirty() -> erx_fat_damage:fat(clean(), 1, 16#7fff).

%% X.TXT's chain crossing HELLO.TXT's at its second cluster: X.TXT is cut, and its
%% own second cluster, lost, is named in /LOST.DIR.
crossed() ->
    V = clean(),
    erx_fat_damage:fat(V, erx_fat_damage:first(V, <<"/X.TXT">>), erx_fat_damage:first(V, <<"/HELLO.TXT">>) + 1).

%% HELLO.TXT's entry deleted on a volume without /LOST.DIR, so its chain is lost and
%% kept.
kept() ->
    V = erx_fat_damage:volume(16, [{file, <<"HELLO.TXT">>, 1000}, {file, <<"X.TXT">>, 1000}]),
    {Sector, At} = erx_fat_damage:entry_at(V, <<"/HELLO.TXT">>),
    erx_fat_damage:poke(V, Sector, At, <<16#e5>>).

image(V) ->
    Read = erx_fat_damage:read(V),
    iolist_to_binary([element(2, Read(S)) || S <- lists:seq(0, erx_fat_damage:sectors(V) - 1)]).

%% The findings and repair the checker answers over the bytes of an image.
checked(Bytes) ->
    erx_fat_check:check(fun(S) -> {ok, binary:part(Bytes, S * ?SECTOR, ?SECTOR)} end, byte_size(Bytes) div ?SECTOR).

%%% Running a line

run_line(Source, Dir) ->
    {Table, []} = erx_shell_namespace:build(
                    [{Module, Module:module_info(attributes), Module:module_info(exports)}
                     || Module <- [?MODULE, erx_cmd_fsck_fat, erx_cmd_fsck, erx_cmd_echo]]),
    State = erx_shell_runner:state(#{cwd => Dir, fds => #{0 => null, 1 => sink(out), 2 => sink(err)},
                                     table => Table, facets => fun() -> #{} end}),
    Shell = erx_shell_eval:new(#{}, erx_shell_runner:runner(), State),
    {ok, Done} = erx_shell_eval:run_source(Source, Shell),
    {erx_shell_eval:status(Done), shown(out), shown(err)}.

sink(Stream) ->
    Me = self(),
    {tty, fun(Bytes) -> Me ! {Stream, iolist_to_binary(Bytes)}, ok end}.

shown(Stream) -> shown(Stream, []).

shown(Stream, Acc) ->
    receive {Stream, Bytes} -> shown(Stream, [Acc, Bytes])
    after 0 -> iolist_to_binary(Acc)
    end.

%% Fun run in a scratch directory holding the image of V as img.
with_image(V, Fun) ->
    Dir = erx_test_dir:new(),
    try
        Image = image(V),
        ok = file:write_file(filename:join(Dir, "img"), Image),
        Fun(list_to_binary(Dir), Image)
    after
        file:del_dir_r(Dir)
    end.

read_image(Dir) ->
    {ok, Bytes} = file:read_file(filename:join(Dir, "img")),
    Bytes.

%% Whether Needle occurs in Haystack, and the offset of its first occurrence.
at(Haystack, Needle) ->
    case binary:match(Haystack, Needle) of
        {Offset, _} -> Offset;
        nomatch -> nomatch
    end.

%%% fsck_fat over a file

clean_volume_exits_0_test() ->
    with_image(clean(), fun(Dir, Image) ->
        {Status, Out, Err} = run_line(<<"fsck_fat -n img">>, Dir),
        ?assertEqual({<<>>, <<>>}, {Status, Err}),
        ?assertEqual(<<"img: FAT16\nnothing to repair\n">>, Out),
        ?assertEqual(Image, read_image(Dir))
    end).

n_writes_nothing_and_exits_8_test() ->
    with_image(crossed(), fun(Dir, Image) ->
        {Status, Out, _} = run_line(<<"fsck_fat -n img">>, Dir),
        ?assertEqual(<<"8">>, Status),
        ?assertNotEqual(nomatch, at(Out, <<"1. Cluster ">>)),
        ?assertNotEqual(nomatch, at(Out, <<"crossed another chain">>)),
        ?assertNotEqual(nomatch, at(Out, <<"3 repairs needed; fsck_fat -y applies them\n">>)),
        ?assertEqual(nomatch, at(Out, <<"Apply">>)),
        ?assertEqual(Image, read_image(Dir))
    end).

y_answer_writes_the_repair_test() ->
    with_image(crossed(), fun(Dir, _Image) ->
        {Status, Out, Err} = run_line(<<"echo y | fsck_fat img">>, Dir),
        ?assertEqual({<<"|">>, <<>>}, {Status, Err}),
        Asked = at(Out, <<"Apply 3 repairs to img? [yn] ">>),
        ?assertNotEqual(nomatch, Asked),
        %% Every finding is listed before the question.
        ?assert(at(Out, <<"3. Lost cluster chain">>) < Asked),
        ?assertNotEqual(nomatch, at(Out, <<"3 repairs written; nothing left to repair\n">>)),
        ?assertMatch({ok, [], none}, checked(read_image(Dir)))
    end).

declined_and_unanswered_write_nothing_test() ->
    with_image(dirty(), fun(Dir, Image) ->
        {Status, Out, _} = run_line(<<"echo n | fsck_fat img">>, Dir),
        ?assertEqual(<<"|8">>, Status),
        ?assertNotEqual(nomatch, at(Out, <<"nothing written\n">>)),
        ?assertEqual(Image, read_image(Dir)),
        %% End of input is no answer.
        ?assertMatch({<<"8">>, _, _}, run_line(<<"fsck_fat img">>, Dir)),
        ?assertEqual(Image, read_image(Dir))
    end).

y_flag_asks_nothing_test() ->
    with_image(dirty(), fun(Dir, _Image) ->
        {Status, Out, _} = run_line(<<"fsck_fat -y img">>, Dir),
        ?assertEqual(<<>>, Status),
        ?assertEqual(<<"img: FAT16, dirty\n1. the volume is marked dirty\n1 repair written; nothing left to repair\n">>, Out),
        ?assertMatch({ok, [], none}, checked(read_image(Dir)))
    end).

kept_lost_chain_exits_8_test() ->
    with_image(kept(), fun(Dir, _Image) ->
        {Status, Out, _} = run_line(<<"fsck_fat -y img">>, Dir),
        ?assertEqual(<<"8">>, Status),
        ?assertNotEqual(nomatch, at(Out, <<"kept: no /LOST.DIR">>)),
        ?assertNotEqual(nomatch, at(Out, <<"1 lost chain kept; the volume is writable; to name it, make /LOST.DIR, then run fsck_fat again\n">>)),
        %% What is left is the kept chain alone.
        ?assertMatch({ok, [{lost_chain, _, 2, no_lost_dir}], _}, checked(read_image(Dir)))
    end).

usage_errors_test() ->
    with_image(dirty(), fun(Dir, Image) ->
        [?assertMatch({<<"usage">>, <<>>, <<"usage: fsck_fat [-n | -y] file ...\n">>}, run_line(Line, Dir))
         || Line <- [<<"fsck_fat -p img">>, <<"fsck_fat -f img">>, <<"fsck_fat -n -y img">>, <<"fsck_fat -ny img">>,
                     <<"fsck_fat">>]],
        ?assertEqual(Image, read_image(Dir))
    end).

directory_and_missing_file_refused_test() ->
    with_image(clean(), fun(Dir, _Image) ->
        ?assertEqual({<<"8">>, <<>>, <<"fsck_fat: .: a directory\n">>}, run_line(<<"fsck_fat -n .">>, Dir)),
        ?assertMatch({<<"8">>, <<>>, <<"fsck_fat: none: ", _/binary>>}, run_line(<<"fsck_fat -n none">>, Dir)),
        %% The status of several files is the largest.
        ?assertMatch({<<"8">>, _, _}, run_line(<<"fsck_fat -n img none">>, Dir))
    end).

refusal_writes_nothing_test() ->
    %% FAT12: the boot sector claims too few clusters for FAT16.
    V = erx_fat_damage:poke(dirty(), 0, 19, <<(67 + 4000):16/little>>),
    with_image(V, fun(Dir, Image) ->
        ?assertMatch({<<"8">>, _, <<"fsck_fat: img: ", _/binary>>}, run_line(<<"fsck_fat -y img">>, Dir)),
        ?assertEqual(Image, read_image(Dir))
    end).

%%% fsck_fat over a fake medium

%% A medium over V's sectors that records each write in the calling process and
%% answers Flush to each flush.
fake(V, Flush) ->
    Me = self(),
    #{sectors => erx_fat_damage:sectors(V), read => erx_fat_damage:read(V),
      write => fun(Sector, _Bytes) -> Me ! {wrote, Sector}, ok end,
      flush => fun() -> Flush end}.

writes() ->
    receive {wrote, Sector} -> [Sector | writes()]
    after 0 -> []
    end.

ctx() ->
    Me = self(),
    #{name => <<"fsck_fat">>, cwd => <<"/">>, env => #{}, stdin => null, facets => #{},
      stdout => {tty, fun(Bytes) -> Me ! {out, iolist_to_binary(Bytes)}, ok end},
      stderr => {tty, fun(Bytes) -> Me ! {err, iolist_to_binary(Bytes)}, ok end}}.

first_flush_refused_writes_nothing_test() ->
    ?assertEqual(8, erx_cmd_fsck_fat:medium_checked(y, <<"fake">>, fake(dirty(), {error, enotsup}), ctx())),
    ?assertEqual([], writes()),
    ?assertEqual(<<"fsck_fat: fake: cannot flush (operation not supported); nothing written\n">>, shown(err)),
    _ = shown(out).

declined_repair_writes_nothing_on_the_medium_test() ->
    ?assertEqual(8, erx_cmd_fsck_fat:medium_checked(ask, <<"fake">>, fake(crossed(), ok), ctx())),
    ?assertEqual([], writes()),
    _ = {shown(out), shown(err)}.

written_repair_reaches_the_medium_test() ->
    ?assertEqual(0, erx_cmd_fsck_fat:medium_checked(y, <<"fake">>, fake(dirty(), ok), ctx())),
    ?assertNotEqual([], writes()),
    _ = {shown(out), shown(err)}.

%%% fsck

%% Fun run with a scratch /media holding drive 0's status and, unless Raw is
%% false, its raw file s1.data with V's image.
with_media(Status, V, Raw, Fun) ->
    Media = erx_test_dir:new(),
    persistent_term:put({?MODULE, media}, list_to_binary(Media)),
    try
        ok = file:make_dir(filename:join(Media, "disk0")),
        ok = file:write_file(filename:join([Media, "disk0", "status"]), Status),
        Image = image(V),
        Raw andalso begin
                        ok = filelib:ensure_path(filename:join([Media, "raw", "disk0"])),
                        ok = file:write_file(filename:join([Media, "raw", "disk0", "s1.data"]), Image)
                    end,
        Fun(list_to_binary(Media), Image)
    after
        persistent_term:erase({?MODULE, media}),
        file:del_dir_r(Media)
    end.

raw_image(Media) ->
    {ok, Bytes} = file:read_file(filename:join([Media, "raw", "disk0", "s1.data"])),
    Bytes.

fsck_maps_a_volume_to_its_raw_file_test() ->
    with_media(<<"medium\tready\ns1\tfat\ns1_mount\tro\n">>, dirty(), true, fun(Media, _Image) ->
        {Status, Out, Err} = run_line(<<"fsckin -y ", Media/binary, "/disk0/s1">>, Media),
        ?assertEqual({<<>>, <<>>}, {Status, Err}),
        ?assertEqual(<<Media/binary, "/raw/disk0/s1.data: FAT16, dirty\n1. the volume is marked dirty\n",
                       "1 repair written; nothing left to repair\n">>, Out),
        ?assertMatch({ok, [], none}, checked(raw_image(Media)))
    end).

fsck_takes_the_format_from_status_test() ->
    %% A FAT image under a volume status calls erofs: fsck has no checker for it, and
    %% never reads the volume's boot sector to decide otherwise.
    with_media(<<"s1\terofs\n">>, dirty(), true, fun(Media, Image) ->
        ?assertEqual({<<"8">>, <<>>, <<"fsck: ", Media/binary, "/disk0/s1: no checker for erofs volumes\n">>},
                     run_line(<<"fsckin -y disk0/s1">>, Media)),
        ?assertEqual(Image, raw_image(Media))
    end).

fsck_status_text_is_escaped_test() ->
    %% The status file is another domain's text: a control byte in a format name
    %% reaches standard error only escaped.
    with_media(<<"s1\tero", 27, "]52;x", 7, "fs\n">>, dirty(), true, fun(Media, _Image) ->
        {Status, <<>>, Err} = run_line(<<"fsckin -n disk0/s1">>, Media),
        ?assertEqual(<<"8">>, Status),
        ?assertNotEqual(nomatch, at(Err, <<"no checker for ero">>)),
        ?assertEqual(nomatch, binary:match(Err, [<<27>>, <<7>>]))
    end).

fsck_unknown_format_needs_t_test() ->
    with_media(<<"s1\tunknown\n">>, dirty(), true, fun(Media, Image) ->
        ?assertEqual({<<"8">>, <<>>, <<"fsck: ", Media/binary, "/disk0/s1: unknown format; give -t\n">>},
                     run_line(<<"fsckin -y disk0/s1">>, Media)),
        ?assertEqual(Image, raw_image(Media)),
        ?assertMatch({<<>>, _, <<>>}, run_line(<<"fsckin -y -t fat disk0/s1">>, Media)),
        ?assertMatch({ok, [], none}, checked(raw_image(Media))),
        ?assertEqual({<<"8">>, <<>>, <<"fsck: ", Media/binary, "/disk0/s1: no checker for ext2 volumes\n">>},
                     run_line(<<"fsckin -t ext2 disk0/s1">>, Media))
    end).

fsck_mounted_rw_is_shown_test() ->
    with_media(<<"s1\tfat\ns1_mount\trw\n">>, clean(), true, fun(Media, _Image) ->
        {Status, Out, _} = run_line(<<"fsckin -n disk0/s1">>, Media),
        ?assertEqual(<<>>, Status),
        ?assertEqual(<<Media/binary, "/raw/disk0/s1.data: FAT16, mounted rw\nnothing to repair\n">>, Out)
    end).

fsck_refusals_test() ->
    with_media(<<"s1\tfat\n">>, clean(), false, fun(Media, _Image) ->
        ?assertEqual({<<"8">>, <<>>, <<"fsck: ", Media/binary, "/disk0/s1: no raw sectors in this session\n">>},
                     run_line(<<"fsckin -n disk0/s1">>, Media)),
        ?assertEqual({<<"8">>, <<>>, <<"fsck: name a volume\n">>}, run_line(<<"fsckin -n">>, Media)),
        ?assertEqual({<<"8">>, <<>>, <<"fsck: ", Media/binary, "/x: not a drive's volume; name it /media/diskN/sN\n">>},
                     run_line(<<"fsckin -n x">>, Media)),
        ?assertMatch({<<"usage">>, _, _}, run_line(<<"fsckin -n -y disk0/s1">>, Media)),
        ?assertMatch({<<"usage">>, _, _}, run_line(<<"fsckin -p disk0/s1">>, Media))
    end).
