%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of F2FS's data share (docs/design-storage.md, "The metadata cache";
%% docs/design-f2fs.md, "Every fact is decoded once"), through the volume over a
%% recording device that counts the blocks it reads: a file's block read twice
%% reaches the device once, and a write, a truncate and an unlink leave no old bytes
%% for a later read, since every change the volume makes to the medium passes the
%% cache at the addresses it covers: after each, every block the cache holds is the
%% medium's. A stale entry needs its address written again, which F2FS's out-of-place
%% writes do only once the address is freed and reused; the cache's own cases
%% (erx_blk_cache_tests) seed that fault.
-module(erx_f2fs_data_cache_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(BLOCK, 4096).
%% Two blocks, so the file's data is in blocks of its own, never inline.
-define(SIZE, (2 * ?BLOCK)).

%% A read-write volume over a fresh medium holding the file f of ?SIZE bytes of Byte,
%% started again on what the medium holds, so no block of f's data is cached: the
%% volume, its device, f's node and an open handle.
remounted(Byte) ->
    {Volume, Device} = erx_f2fs_volume_tests:start_on(erx_f2fs_volume_tests:fresh(), read_write),
    Root = erx_f2fs_volume_tests:root_of(Volume),
    {_F, FH} = erx_f2fs_volume_tests:file(Volume, Root, <<"f">>),
    {ok, ?SIZE, 0} = erx_f2fs_calls:write(FH, 0, binary:copy(<<Byte>>, ?SIZE), Volume),
    ok = erx_f2fs_calls:fsync(FH, Volume),
    {Medium, _Journal} = gen_server:call(Device, journal),
    erx_f2fs_volume_tests:stop(Volume),
    {Again, Device1} = erx_f2fs_volume_tests:start_on(Medium, read_write),
    Root1 = erx_f2fs_volume_tests:root_of(Again),
    {ok, F, _} = erx_f2fs_calls:walk(Root1, <<"f">>, Again),
    {ok, Handle} = erx_f2fs_calls:open(F, ?ERX_P9_O_RDWR, Again),
    {Again, Device1, F, Handle}.

%% The blocks Fun's request read from Device, and its answer.
counted(Device, Fun) ->
    Before = gen_server:call(Device, reads),
    Answer = Fun(),
    {gen_server:call(Device, reads) - Before, Answer}.

%% Every block Volume's cache holds is what Device's medium holds at its address.
cache_agrees(Volume, Device) ->
    Entries = erx_f2fs_volume:call(Volume, {apply, fun(#{cache := Cache} = State) ->
                                                           {erx_blk_cache:entries(Cache), State}
                                                   end}),
    {Medium, _Journal} = gen_server:call(Device, journal),
    ?assertNotEqual([], Entries),
    [?assertEqual({A, erx_f2fs_volume_tests:block(Medium, A)}, {A, Bytes}) || {A, Bytes, _Forms} <- Entries],
    ok.

%% The design's counting row: a 4 KiB read of a block never read reads the device once,
%% and a second read of the same block not at all.
a_block_read_twice_reaches_the_device_once_test() ->
    {Volume, Device, _F, Handle} = remounted($a),
    Read = fun() -> erx_f2fs_calls:read(Handle, ?BLOCK, ?BLOCK, Volume) end,
    Expected = {ok, binary:copy(<<$a>>, ?BLOCK)},
    ?assertEqual({1, Expected}, counted(Device, Read)),
    ?assertEqual({0, Expected}, counted(Device, Read)),
    erx_f2fs_volume_tests:stop(Volume).

%% A write over part of a cached block is what the next read gets, from the cache and
%% from the medium after a remount.
a_write_over_a_cached_block_is_read_back_test() ->
    {Volume, Device, _F, Handle} = remounted($a),
    {ok, _} = erx_f2fs_calls:read(Handle, 0, ?SIZE, Volume),
    {ok, 100, 10} = erx_f2fs_calls:write(Handle, 10, binary:copy(<<$b>>, 100), Volume),
    Expected = <<(binary:copy(<<$a>>, 10))/binary, (binary:copy(<<$b>>, 100))/binary,
                 (binary:copy(<<$a>>, ?SIZE - 110))/binary>>,
    ?assertEqual(Expected, erx_f2fs_volume_tests:contents(Volume, Handle)),
    cache_agrees(Volume, Device),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    cache_agrees(Volume, Device),
    {Medium, _} = gen_server:call(Device, journal),
    erx_f2fs_volume_tests:stop(Volume),
    {Again, _} = erx_f2fs_volume_tests:start_on(Medium, read_only),
    {ok, F, _} = erx_f2fs_calls:walk(erx_f2fs_volume_tests:root_of(Again), <<"f">>, Again),
    {ok, Reader} = erx_f2fs_calls:open(F, 0, Again),
    ?assertEqual(Expected, erx_f2fs_volume_tests:contents(Again, Reader)),
    erx_f2fs_volume_tests:stop(Again).

%% A file truncated to nothing and grown again reads as zeros, not the bytes its cached
%% blocks held.
a_truncate_leaves_no_cached_bytes_test() ->
    {Volume, Device, F, Handle} = remounted($a),
    {ok, _} = erx_f2fs_calls:read(Handle, 0, ?SIZE, Volume),
    ok = erx_f2fs_volume_tests:set_attrs({node, F}, #{size => 0}, Volume),
    ok = erx_f2fs_volume_tests:set_attrs({node, F}, #{size => ?SIZE}, Volume),
    ?assertEqual(<<0:(?SIZE * 8)>>, erx_f2fs_volume_tests:contents(Volume, Handle)),
    cache_agrees(Volume, Device),
    erx_f2fs_volume_tests:stop(Volume).

%% After a cached file is unlinked, a new file's blocks, wherever they land, read as what
%% was written to them.
an_unlink_leaves_no_cached_bytes_test() ->
    {Volume, Device, F, Handle} = remounted($a),
    {ok, _} = erx_f2fs_calls:read(Handle, 0, ?SIZE, Volume),
    Root = erx_f2fs_volume_tests:root_of(Volume),
    ok = erx_f2fs_calls:unlink(Root, <<"f">>, file, Volume),
    [ok = erx_f2fs_calls:Release(Held, Volume) || {Release, Held} <- [{clunk, Handle}, {forget, F}]],
    Files = [erx_f2fs_volume_tests:file(Volume, Root, <<"g", N>>) || N <- lists:seq($0, $9)],
    [{ok, ?SIZE, 0} = erx_f2fs_calls:write(GH, 0, binary:copy(<<N>>, ?SIZE), Volume) || {N, {_, GH}} <- lists:enumerate(Files)],
    [?assertEqual(binary:copy(<<N>>, ?SIZE), erx_f2fs_volume_tests:contents(Volume, GH))
     || {N, {_, GH}} <- lists:enumerate(Files)],
    cache_agrees(Volume, Device),
    erx_f2fs_volume_tests:stop(Volume).
