%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the block driver's pure core: erx_blk_request's checks, headers and
%% decoding of what the device wrote, and the segments erx_blk_write, the one module that posts, builds.
%% test/host/erx_blk_request_test.rb runs them on stock's emulator.

-module(erx_blk_request_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(SECTOR, 512).
%% The DMA memory of a virtio-blk device record (docs/design-storage.md, "Data model").
-define(MEMORY, (1 bsl 20)).
-define(MAX, (erx_blk_request:max_sectors(?MEMORY))).

capacity_test_() ->
    [?_assertEqual(16, erx_blk_request:capacity(16, 0)),
     ?_assertEqual(16#100000010, erx_blk_request:capacity(16, 1)),
     ?_assertEqual(16#ffffffffffffffff, erx_blk_request:capacity(16#ffffffff, 16#ffffffff))].

range_test_() ->
    Max = ?MAX,
    [?_assertEqual(ok, erx_blk_request:range(0, 1, Max, 16)),
     ?_assertEqual(ok, erx_blk_request:range(15, 1, Max, 16)),
     ?_assertEqual(ok, erx_blk_request:range(Max, Max, Max, 2 * Max)),
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(16, 1, Max, 16)),
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(15, 2, Max, 16)),
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(-1, 1, Max, 16)),
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(0, 1, Max, 0)),
     %% A capacity that is not an integer admits no sector.
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(0, 1, Max, undefined)),
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(sector, 1, Max, 16)),
     ?_assertEqual({error, out_of_range}, erx_blk_request:range(1 bsl 64, 1, Max, 1 bsl 64)),
     ?_assertEqual({error, bad_count}, erx_blk_request:range(0, 0, Max, 16)),
     ?_assertEqual({error, bad_count}, erx_blk_request:range(0, Max + 1, Max, 1 bsl 20)),
     ?_assertEqual({error, bad_count}, erx_blk_request:range(0, 1.0, Max, 16))].

%% A buffer holds one request of the most sectors: header, sectors, status. The most is
%% the largest power of two whose whole queue, 16 buffers of one request each at whole
%% pages and three ring pages, fits the record's DMA memory: 64 sectors for its 1 MiB,
%% whose 128-sector queue's buffers alone pass it.
buffer_size_test() ->
    Max = ?MAX,
    ?assertEqual(64, Max),
    ?assertEqual(16 + Max * ?SECTOR + 1, erx_blk_request:buffer_size(Max)),
    ?assertEqual(16, erx_blk_request:queue_size()),
    ?assert(queue_bytes(Max) =< ?MEMORY),
    ?assert(queue_bytes(2 * Max) > ?MEMORY),
    ?assert(erx_blk_request:buffer_size(Max) =< ?ERX_DEVICE_BUFFER_MAX).

%% The limit follows the memory, never a buffer alone, and memory that holds no queue of
%% one sector gives 0, which the start refuses.
max_sectors_test_() ->
    [?_assertEqual(128, erx_blk_request:max_sectors(2 * ?MEMORY)),
     %% A buffer of whole pages: the page a one-sector request takes holds four.
     ?_assertEqual(4, erx_blk_request:max_sectors(queue_bytes(1))),
     ?_assertEqual(0, erx_blk_request:max_sectors(queue_bytes(1) - 1)),
     ?_assertEqual(0, erx_blk_request:max_sectors(0)),
     %% However large the memory, one request stays within device_buffer_max.
     ?_assert(erx_blk_request:buffer_size(erx_blk_request:max_sectors(1 bsl 30)) =< ?ERX_DEVICE_BUFFER_MAX),
     ?_assert(erx_blk_request:buffer_size(2 * erx_blk_request:max_sectors(1 bsl 30)) > ?ERX_DEVICE_BUFFER_MAX)].

queue_bytes(Sectors) ->
    Page = ?ERX_PAGE_SIZE,
    3 * Page + erx_blk_request:queue_size() * ((erx_blk_request:buffer_size(Sectors) + Page - 1) div Page * Page).

read_segments_test_() ->
    [?_assertEqual({ok, [{out, <<0:32/little, 0:32/little, 3:64/little>>}, {in, 2 * ?SECTOR}, {in, 1}]},
                   erx_blk_write:read_segments(3, 2, ?MAX, 16)),
     ?_assertEqual({error, out_of_range}, erx_blk_write:read_segments(16, 1, ?MAX, 16)),
     ?_assertEqual({error, bad_count}, erx_blk_write:read_segments(0, 0, ?MAX, 16))].

write_segments_test_() ->
    Data = binary:copy(<<"w">>, ?SECTOR),
    [?_assertEqual({ok, [{out, <<1:32/little, 0:32/little, 7:64/little>>}, {out, Data}, {in, 1}]},
                   erx_blk_write:write_segments(7, Data, ?MAX, 16)),
     ?_assertEqual({error, out_of_range}, erx_blk_write:write_segments(16, Data, ?MAX, 16)),
     ?_assertEqual({error, bad_count}, erx_blk_write:write_segments(0, <<>>, ?MAX, 16)),
     ?_assertEqual({error, bad_count}, erx_blk_write:write_segments(0, <<0>>, ?MAX, 16)),
     ?_assertEqual({error, bad_count}, erx_blk_write:write_segments(0, [Data], ?MAX, 16)),
     ?_assertEqual({error, bad_count},
                   erx_blk_write:write_segments(0, binary:copy(Data, ?MAX + 1), ?MAX, 1 bsl 20))].

decode_read_test_() ->
    Data = binary:copy(<<"r">>, 2 * ?SECTOR),
    [?_assertEqual({ok, Data}, erx_blk_request:decode({read, 2}, <<Data/binary, 0>>)),
     ?_assertEqual({error, ioerr}, erx_blk_request:decode({read, 2}, <<Data/binary, 1>>)),
     ?_assertEqual({error, unsupp}, erx_blk_request:decode({read, 2}, <<Data/binary, 2>>)),
     ?_assertEqual({error, {status, 255}}, erx_blk_request:decode({read, 2}, <<Data/binary, 255>>)),
     ?_assertEqual({error, {length, 1024}}, erx_blk_request:decode({read, 2}, Data)),
     ?_assertEqual({error, {length, 1026}}, erx_blk_request:decode({read, 2}, <<Data/binary, 0, 0>>)),
     ?_assertEqual({error, {length, 0}}, erx_blk_request:decode({read, 2}, <<>>))].

decode_write_test_() ->
    [?_assertEqual(ok, erx_blk_request:decode(write, <<0>>)),
     ?_assertEqual({error, ioerr}, erx_blk_request:decode(write, <<1>>)),
     ?_assertEqual({error, {status, 3}}, erx_blk_request:decode(write, <<3>>)),
     ?_assertEqual({error, {length, 0}}, erx_blk_request:decode(write, <<>>)),
     ?_assertEqual({error, {length, 2}}, erx_blk_request:decode(write, <<0, 0>>))].

%% A flush is a header of type 4 naming sector 0 and a status byte, and decodes as a write.
flush_segments_test() ->
    ?assertEqual({ok, [{out, <<4:32/little, 0:32/little, 0:64/little>>}, {in, 1}]}, erx_blk_write:flush_segments()).

decode_flush_test_() ->
    [?_assertEqual(ok, erx_blk_request:decode(flush, <<0>>)),
     ?_assertEqual({error, unsupp}, erx_blk_request:decode(flush, <<2>>)),
     ?_assertEqual({error, {length, 0}}, erx_blk_request:decode(flush, <<>>)),
     ?_assertEqual({error, {length, 2}}, erx_blk_request:decode(flush, <<0, 0>>))].
