%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of a native program's listing pages (erx_prog_listing,
%% docs/design-programs.md, "Listing a directory"): a provider's page less the
%% names of the mount points below the directory, then the mount points at
%% 2^62 + 1 on, each with its qid, as 9P2000.L packs a readdir's entries; and a
%% directory read whole, the release's or an image's, paged as a server pages it.
%% test/host/erx_prog_handler_test.rb runs them.
-module(erx_prog_listing_tests).
-include_lib("eunit/include/eunit.hrl").

-define(BASE, (1 bsl 62)).
-define(DIR, 4).
-define(REG, 8).
-define(COUNT, 4096).
-define(QID(Path), {16#80, 0, Path}).

entry(Name, Offset) -> {{0, 0, Offset + 100}, Offset, ?REG, Name}.

%% The packed entries of Bytes as {Name, Offset, Type}, each length checked.
unpacked(<<_QType:8, _QVersion:32/little, _QPath:64/little, Offset:64/little, Type:8, Length:16/little,
           Name:Length/binary, Rest/binary>>) ->
    [{Name, Offset, Type} | unpacked(Rest)];
unpacked(<<>>) ->
    [].

page({page, Bytes, Last}) -> {unpacked(Bytes), Last}.

%% A page is the provider's entries as given, a mount point's name hidden, and the
%% position moves to the last entry's offset.
a_mount_point_hides_the_providers_entry_test() ->
    Step = erx_prog_listing:provider_page([entry(<<"a">>, 1), entry(<<"m">>, 2), entry(<<"b">>, 3)], 1, ?COUNT,
                                          [<<"m">>]),
    ?assertEqual({[{<<"a">>, 1, ?REG}, {<<"b">>, 3, ?REG}], 3}, page(Step)).

%% The provider's end is followed by the mount points, from the first; then each is
%% a directory at 2^62 + i.
the_providers_end_lists_the_mount_points_test() ->
    ?assertEqual({mounts, 1, [<<"m">>, <<"n">>]}, erx_prog_listing:provider_page([], 1, ?COUNT, [<<"m">>, <<"n">>])),
    ?assertEqual({[{<<"m">>, ?BASE + 1, ?DIR}, {<<"n">>, ?BASE + 2, ?DIR}], ?BASE + 2},
                 page(erx_prog_listing:mount_page(1, ?COUNT, [{<<"m">>, ?QID(7)}, {<<"n">>, ?QID(8)}]))),
    ?assertEqual(eof, erx_prog_listing:provider_page([], 1, ?COUNT, [])).

%% A position from 2^62 up asks no provider: it answers the mount points after it,
%% and the end after the last.
a_position_past_the_provider_asks_none_test() ->
    ?assertEqual({ask, 7}, erx_prog_listing:start(7, ?COUNT, {true, [<<"m">>]})),
    ?assertEqual({mounts, 2, [<<"n">>]}, erx_prog_listing:start(?BASE + 1, ?COUNT, {true, [<<"m">>, <<"n">>]})),
    ?assertEqual({[{<<"n">>, ?BASE + 2, ?DIR}], ?BASE + 2},
                 page(erx_prog_listing:mount_page(2, ?COUNT, [{<<"n">>, ?QID(8)}]))),
    ?assertEqual(eof, erx_prog_listing:start(?BASE + 2, ?COUNT, {true, [<<"m">>, <<"n">>]})).

%% A directory of the empty root has no provider: its listing is only the names
%% below it, and the end.
the_empty_root_lists_only_the_names_below_it_test() ->
    ?assertEqual({mounts, 1, [<<"data">>]}, erx_prog_listing:start(0, ?COUNT, {false, [<<"data">>]})),
    ?assertEqual(eof, erx_prog_listing:start(?BASE + 1, ?COUNT, {false, [<<"data">>]})),
    ?assertEqual(eof, erx_prog_listing:start(0, ?COUNT, {false, []})).

%% A mount entry carries the qid the description found for its mount point, so its
%% d_ino is the mount point's st_ino, not 0.
a_mount_entry_carries_its_qid_test() ->
    {page, Bytes, _} = erx_prog_listing:mount_page(1, ?COUNT, [{<<"m">>, ?QID(4242)}]),
    ?assertMatch(<<16#80, 0:32/little, 4242:64/little, _/binary>>, Bytes).

%% A directory read whole pages as a server answers: entry i at the offset i, those
%% after the offset asked that fit, none past the last; paging from each page's last
%% offset visits every entry once, in order.
a_whole_directory_pages_as_a_server_test() ->
    Whole = list_to_tuple([{?QID(I), ?REG, iolist_to_binary(io_lib:format("entry-~3..0b", [I]))} || I <- lists:seq(1, 40)]),
    ?assertEqual([{?QID(1), 1, ?REG, <<"entry-001">>}, {?QID(2), 2, ?REG, <<"entry-002">>}],
                 erx_prog_listing:local_page(Whole, 0, 2 * (24 + 9))),
    ?assertEqual([{?QID(40), 40, ?REG, <<"entry-040">>}], erx_prog_listing:local_page(Whole, 39, ?COUNT)),
    ?assertEqual([], erx_prog_listing:local_page(Whole, 40, ?COUNT)),
    ?assertEqual([], erx_prog_listing:local_page(Whole, ?BASE - 1, ?COUNT)),
    ?assertEqual([{Qid, I, Type, Name} || {I, {Qid, Type, Name}} <- lists:enumerate(tuple_to_list(Whole))],
                 walked(Whole, 0, 100)).

walked(Whole, Offset, Count) ->
    case erx_prog_listing:local_page(Whole, Offset, Count) of
        [] -> [];
        Page -> Page ++ walked(Whole, element(2, lists:last(Page)), Count)
    end.

%% A page whose every entry is hidden is no end: the provider is asked again from its
%% last offset, at most once more for each mount point.
a_page_of_hidden_names_asks_again_test() ->
    Hidden = [entry(<<"m">>, 5)],
    ?assertEqual({ask, 5}, erx_prog_listing:provider_page(Hidden, 1, ?COUNT, [<<"m">>])),
    ?assertEqual({error, eio}, erx_prog_listing:provider_page(Hidden, 2, ?COUNT, [<<"m">>])).

%% A provider's offset of 2^62 or more is eoverflow, and a page larger than asked eio.
an_offset_of_the_mount_entries_is_eoverflow_test() ->
    ?assertEqual({error, eoverflow}, erx_prog_listing:provider_page([entry(<<"a">>, ?BASE)], 1, ?COUNT, [])),
    ?assertEqual({error, eio}, erx_prog_listing:provider_page([entry(<<"abc">>, 1)], 1, 26, [])).

%% A name no directory may hold is eio, before the position moves.
a_bad_name_is_eio_test() ->
    [?assertEqual({error, eio}, erx_prog_listing:provider_page([entry(Name, 1)], 1, ?COUNT, []))
     || Name <- [<<>>, <<"a/b">>, <<"a", 0, "b">>, binary:copy(<<"n">>, 256)]].

%% Mount entries fill the page while they fit, and the position moves to the last one
%% that did, so the next page starts with the first that did not; the description
%% stats only the mount points the page takes.
mount_entries_fill_the_page_test() ->
    [{Name, _}, {Name2, _}] = Named = [{binary:copy(<<"x">>, 255), ?QID(1)}, {binary:copy(<<"y">>, 255), ?QID(2)}],
    {[{_, Offset, ?DIR}], Last} = page(erx_prog_listing:mount_page(1, erx_prog_listing:entry_max(), Named)),
    ?assertEqual({?BASE + 1, ?BASE + 1}, {Offset, Last}),
    ?assertEqual({mounts, 1, [Name]}, erx_prog_listing:start(0, erx_prog_listing:entry_max(), {false, [N || {N, _} <- Named]})),
    ?assertEqual({mounts, 2, [Name2]}, erx_prog_listing:start(Last, ?COUNT, {true, [N || {N, _} <- Named]})),
    ?assertMatch({[{<<"y", _/binary>>, _, ?DIR}], _},
                 page(erx_prog_listing:mount_page(2, erx_prog_listing:entry_max(), tl(Named)))).

%% An entry packs as 9P2000.L packs it: 24 bytes and its name.
an_entry_packs_in_24_bytes_and_its_name_test() ->
    {page, Bytes, 9} = erx_prog_listing:provider_page([{{16#80, 3, 77}, 9, ?DIR, <<"ab">>}], 1, ?COUNT, []),
    ?assertEqual(<<16#80, 3:32/little, 77:64/little, 9:64/little, ?DIR, 2:16/little, "ab">>, Bytes).
