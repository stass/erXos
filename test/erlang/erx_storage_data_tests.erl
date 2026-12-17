%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The data partition's layout, erx_storage_data, over each file system that can
%% serve it: the trees, where each roots, the subtree rules and the directories the
%% mount step makes. Every case takes a backend, a fun that starts a fresh read-write
%% volume and answers {Module, Volume, Stop}: the erx_fs callback module, the volume
%% the grant arguments name and a fun that ends it. Its EUnit cases run over erXos's
%% F2FS on a RAM window (test/host/erx_storage_data_test.rb).
%% The mount step's cases, F2FS's alone, run over a window of the partition process
%% that this module stands in, which names its partition fresh and clears the flag.
%% Nodes are opaque here: a node of one grant is compared with another's by its qid
%% path, the identity both grants share.
-module(erx_storage_data_tests).

-export([cases/0, run/2]).
-export([log/2]).
-export([a_tree_reaches_only_its_own/3, a_state_tree_reaches_only_its_own/3,
         a_home_reaches_only_its_own/3, a_home_grant_never_leaves_its_root/3,
         two_apps_reach_only_their_own/3, a_root_that_names_dot_dot_is_refused/3,
         a_grant_without_its_root_is_not_started/3,
         a_large_directory_lists_and_empties_through_a_grant/3]).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(RDWR, {file, 8#644, ?ERX_P9_O_RDWR}).
-define(BLOCK, 4096).
-define(SECTOR, 512).
-define(MIB_SECTORS, ((1 bsl 20) div ?SECTOR)).
-define(DIRECTORY, {directory, 8#755, self()}).
%% The data facet row's grant heap, in words (config/manifest/development.txt, facet data).
-define(DATA_HEAP_WORDS, 262144).
%% The files the fs bench's directory cells make, and one more.
-define(LARGE_ENTRIES, 2001).
%% The Pi 4's card, in sectors (docs/research-sd-board-probe.md).
-define(PI_CARD, 124735488).

%% Two signers' SIGNERs, as erx_pkg_header:signer_id/1 names a key's.
-define(SIGNER_A, <<"00112233445566778899aabbccddeeff">>).
-define(SIGNER_B, <<"ffeeddccbbaa99887766554433221100">>).

-doc "The layout's cases, each run by run/2.".
cases() ->
    [a_home_reaches_only_its_own, a_home_grant_never_leaves_its_root, a_tree_reaches_only_its_own,
     a_state_tree_reaches_only_its_own, two_apps_reach_only_their_own, a_root_that_names_dot_dot_is_refused,
     a_grant_without_its_root_is_not_started, a_large_directory_lists_and_empties_through_a_grant].

-doc "Case over a fresh volume of Start's backend, after the mount step made its layout.".
run(Case, Start) ->
    {Module, Volume, Stop} = Start(),
    try
        ok = erx_f2fs_volume:call(Volume, {apply, fun(State) -> {ok, erx_storage_data:make_layout(erx_f2fs, State)} end}),
        ok = ?MODULE:Case(Module, Volume, Stop)
    after
        Stop()
    end.

%%% erXos's F2FS

a_home_reaches_only_its_own_test() -> run(a_home_reaches_only_its_own, fun f2fs/0).
a_home_grant_never_leaves_its_root_test() -> run(a_home_grant_never_leaves_its_root, fun f2fs/0).
a_tree_reaches_only_its_own_test() -> run(a_tree_reaches_only_its_own, fun f2fs/0).
a_state_tree_reaches_only_its_own_test() -> run(a_state_tree_reaches_only_its_own, fun f2fs/0).
two_apps_reach_only_their_own_test() -> run(two_apps_reach_only_their_own, fun f2fs/0).
a_root_that_names_dot_dot_is_refused_test() -> run(a_root_that_names_dot_dot_is_refused, fun f2fs/0).
a_grant_without_its_root_is_not_started_test() -> run(a_grant_without_its_root_is_not_started, fun f2fs/0).
a_large_directory_lists_and_empties_through_a_grant_test_() ->
    {timeout, 300, fun() -> run(a_large_directory_lists_and_empties_through_a_grant, fun f2fs/0) end}.

f2fs() ->
    {Volume, _Device} = erx_f2fs_volume_tests:start_on(erx_f2fs_volume_tests:fresh(), read_write),
    {erx_f2fs_calls, Volume, fun() -> true = erx_f2fs_volume_tests:stop(Volume), ok end}.

%% The arguments of a grant of Tree over Volume, as erx_f2fs_calls takes them.
args(_Module, Volume, Tree) -> {Volume, erx_storage_data:args(Tree)}.

%% The mount step's answer with its mounted state handed to a volume of its own.
volume_mount(Window, Mode, Recovery) ->
    case erx_storage_data:mount(Window, Mode, Recovery) of
        {ok, State} ->
            {ok, Volume} = erx_f2fs_volume:start(),
            ok = erx_f2fs_volume:hand(Volume, State),
            {ok, Volume};
        Failed ->
            Failed
    end.

%%% The mount step (docs/design-storage.md, "The first boot")

%% A partition whose blocks 0 and 1 carry littlefs's superblock name at byte
%% 8, the probe's test image, over a window that fails every write: the mount
%% step refuses it, eintegrity, and sends no write and no flush, whether its
%% fresh flag is clear or set, since block 0 is not the stamp.
a_partition_without_a_volume_is_refused_and_written_nothing_test() ->
    Littlefs = <<0:64, "littlefs", 0:((?BLOCK - 16) * 8)>>,
    Medium = {partition(), #{0 => Littlefs, 1 => Littlefs}},
    [begin
         Window = window(Medium, #{flag => Flag, failing => true}),
         ?assertEqual({error, eintegrity}, volume_mount(Window, read_write, none)),
         ?assertEqual([], journal(Window))
     end || Flag <- [false, true]].

%% The first mount of a fresh partition, its flag set and its block 0 the
%% stamp the packer wrote, formats it, mounts it and only then clears the
%% flag, and the layout's every directory is there; a second mount of what
%% the first left neither formats nor makes a directory: each has the qid
%% path the first mount made it with.
a_fresh_partition_is_formatted_mounted_and_laid_out_once_test() ->
    First = window({partition(), stamped()}, #{flag => true, failing => false}),
    {ok, Volume} = volume_mount(First, read_write, none),
    Made = layout_qids(Volume),
    ok = erx_f2fs_volume:unmount(Volume),
    %% Before the clear, the format's last write, the superblock's first copy
    %% in block 0, its flush, and then the mount's checkpoint.
    {Cleared, [clear | _]} = lists:splitwith(fun(Entry) -> Entry =/= clear end, journal(First)),
    %% The second copy, in block 1, is flushed before the first is written.
    {MountedLastFirst, [{write, 0, Super}, flush, {write, 1, Super} | _]} =
        lists:splitwith(fun(Entry) -> not is_tuple(Entry) orelse element(2, Entry) =/= 0 end,
                        lists:reverse(Cleared)),
    ?assertMatch(<<_:1024/binary, ?ERX_F2FS_MAGIC:32/little, _/binary>>, Super),
    [flush | Mounted] = lists:reverse(MountedLastFirst),
    ?assertMatch([{write, _, _} | _], Mounted),
    Second = window(medium(First), #{flag => true, failing => false}),
    {ok, Again} = volume_mount(Second, read_write, none),
    ?assertEqual(Made, layout_qids(Again)),
    ?assertEqual([], [Entry || {write, Block, _} = Entry <- journal(Second), Block < 2] ++
                     [clear || clear <- journal(Second)]),
    ok = erx_f2fs_volume:unmount(Again).

%% The largest data partition erXos formats, abi/medium.txt's, a fresh one
%% of which formats and mounts read-write in the storage domain's mount
%% step at the allowance the domain passes (erx_storage_data:allowance/0):
%% partition growth gives the data window the card's end, so a larger card
%% is a larger data partition.
the_largest_fresh_partition_formats_and_mounts_test_() ->
    {timeout, 120, fun() -> partition_mounts_blocks(?ERX_MEDIUM_DATA_SECTORS_MAX * ?SECTOR div ?BLOCK) end}.

%% A volume on the Pi 4's own card's data partition, its NAT holding about
%% 900 nodes, after a cut that left the longest chain erXos's writer makes,
%% 170 record nodes, each a node replay makes dirty: the mount holds it
%% within the storage domain's allowance, chain and replay included
%% (erx_f2fs_mount:admit_replay/3, the mount's last admission), so /data
%% mounts after such a crash instead of failing every mount with enomem.
a_filled_volume_with_a_long_chain_mounts_on_the_pis_card_test_() ->
    {timeout, 120,
     fun() ->
             Sectors = ?PI_CARD - ?ERX_MEDIUM_DATA_START,
             {ok, Phases} = erx_f2fs_format:plan(#{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
                                                 #{version => 1, uuid => <<0:128>>, time => 0}),
             Blocks = maps:from_list(lists:append(Phases)),
             Allowance = erx_storage_data:allowance(),
             {ok, Fresh} = erx_f2fs_cached:mounted(
                             fun(Given) -> erx_f2fs_mount:mount(Sectors * ?SECTOR div ?BLOCK, Allowance, Given) end,
                             fun(Addresses) -> maps:with(Addresses, Blocks) end, 16),
             #{checkpoint := Header} = Fresh,
             Crashed = Fresh#{checkpoint := Header#{valid_node_count := 900}, chain := lists:duplicate(170, kept)},
             ?assertEqual(ok, erx_f2fs_mount:admit_replay(Crashed, Allowance, 170))
     end}.

%% A fresh data partition whose volume the mount's allowance would refuse, a
%% 128 GiB card's, is refused before the format's first write: the mount step
%% answers the partition's length and the largest the allowance admits, both
%% in sectors, and logs one error line naming both, the window holds no write
%% and keeps its flag, so the partition stays fresh, and the largest lies
%% between the largest data partition erXos formats and the partition.
a_fresh_partition_past_the_allowance_is_refused_unwritten_test() ->
    Sectors = 128 * (1 bsl 30) div ?SECTOR,
    {Sectors, Largest} = refused_unwritten(Sectors),
    ?assert(Largest >= ?ERX_MEDIUM_DATA_SECTORS_MAX),
    ?assert(Largest < Sectors).

%% The allowance's boundary, where the format's admission and the mount's
%% must agree: the largest partition the refusal names formats and mounts,
%% and one block more, a whole segment more of the main area, is refused
%% unwritten. The allowance is the worst of abi/medium.txt's largest data
%% partition, so the largest is that partition to its segment's last block.
the_allowance_boundary_is_the_mounts_test_() ->
    {timeout, 300,
     fun() ->
             {_, Largest} = refused_unwritten(128 * (1 bsl 30) div ?SECTOR),
             ?assert(Largest >= ?ERX_MEDIUM_DATA_SECTORS_MAX),
             ?assert(Largest < ?ERX_MEDIUM_DATA_SECTORS_MAX + ?BLOCK div ?SECTOR * 512),
             partition_mounts_blocks(Largest * ?SECTOR div ?BLOCK),
             Over = Largest + ?BLOCK div ?SECTOR,
             ?assertEqual({Over, Largest}, refused_unwritten(Over))
     end}.

%% A volume formatted elsewhere, as plan/2 makes one without the format's
%% admission, on a partition whose SIT alone passes the allowance, 512 GiB,
%% fails its mount with enomem,
%% writing nothing, and one error line names its size, what its tables need,
%% the allowance and the largest partition the mount takes, the one the
%% format's refusal names.
a_volume_past_the_allowance_fails_its_mount_by_name_test_() ->
    {timeout, 300,
     fun() ->
             Sectors = 512 * (1 bsl 30) div ?SECTOR,
             {_, Largest} = refused_unwritten(Sectors),
             {ok, Phases} = erx_f2fs_format:plan(#{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
                                                 #{version => 1, uuid => <<0:128>>, time => 0}),
             Window = window({Sectors * ?SECTOR div ?BLOCK, maps:from_list(lists:append(Phases))},
                             #{flag => false, failing => false}),
             ?assertEqual({error, enomem},
                          logged(Window, fun() -> erx_storage_data:mount(Window, read_write, none) end, [error])),
             [{logged, Line}] = journal(Window),
             Named = fun(Format, Args) -> lists:flatten(io_lib:format(Format, Args)) end,
             ?assert(lists:prefix(Named("f2fs: a volume of ~b MiB needs ", [Sectors div ?MIB_SECTORS]), Line)),
             ?assertNotEqual(nomatch, string:find(Line, "bytes for its tables, past the mount's allowance of ")),
             ?assert(lists:suffix(Named(" bytes; this mount takes partitions of at most ~b MiB as erXos formats them",
                                        [Largest div ?MIB_SECTORS]), Line)),
             unlink(Window),
             exit(Window, kill)
     end}.

%% The mount step's refusal of a fresh partition of Sectors past the allowance,
%% {Sectors, Largest}, once it is confirmed that its one error line reached the
%% log and nothing reached the window.
refused_unwritten(Sectors) ->
    Window = window({Sectors * ?SECTOR div ?BLOCK, stamped()}, #{flag => true, failing => false}),
    {error, {allowance, #{sectors := Answered, largest := Largest}}} =
        logged(Window, fun() -> erx_storage_data:mount(Window, read_write, none) end, [error]),
    Line = lists:flatten(io_lib:format("storage: data partition of ~b MiB is larger than /data supports, "
                                       "~b MiB at most; not formatted, nothing written",
                                       [Answered div ?MIB_SECTORS, Largest div ?MIB_SECTORS])),
    ?assertEqual([{logged, Line}], journal(Window)),
    unlink(Window),
    exit(Window, kill),
    {Answered, Largest}.

%% The window, which keeps every block the format wrote, is ended with the case.
partition_mounts_blocks(Blocks) ->
    Window = window({Blocks, stamped()}, #{flag => true, failing => false}),
    {ok, Volume} = volume_mount(Window, read_write, none),
    ok = erx_f2fs_volume:unmount(Volume),
    unlink(Window),
    exit(Window, kill).

%% The data volume mounts read-only on a trial boot of either slot, whose
%% mount writes nothing (docs/design-f2fs.md, F2-R5), and on boot words
%% erx_blk_table refuses, which cannot be told from a trial's; read-write on
%% any other; a trial's mount step refuses a fresh partition, erofs, writing
%% nothing.
a_trial_boot_mounts_read_only_test() ->
    ?assertEqual([read_only, read_only, read_write, read_write, read_write, read_write],
                 [erx_storage_data:mode(Records)
                  || Records <- [[["build", "7"], ["boot", "trial", "b"]], [["boot", "trial", "a"]],
                                 [["boot", "normal", "a"]], [["boot", "normal", "b"]],
                                 [["boot", "unknown", "none"]], []]]),
    ?assertEqual([read_only, read_only, read_only],
                 [erx_storage_data:mode(Records)
                  || Records <- [[["boot", "trial", "b", "x"]], [["boot", "normal", "c"]],
                                 [["boot", "normal", "a"], ["boot", "normal", "b"]]]]),
    Window = window({partition(), stamped()}, #{flag => true, failing => false}),
    ?assertEqual({error, erofs}, volume_mount(Window, read_only, none)),
    ?assertEqual([], journal(Window)).

%% A trial boot after a power cut that followed answered fsyncs mounts the
%% data volume and serves what the records hold, replayed in memory, with
%% no read-write mount first (docs/design-f2fs.md, "Read-only mounts"); its
%% mount and its unmount write nothing, over a window that fails every
%% write and flush.
a_trial_mount_serves_the_records_a_cut_left_test() ->
    Records = erx_f2fs_mount_tests:file_records(),
    {Partition, Blocks, _Chain} = erx_f2fs_mount_tests:chained_volume(Records),
    [{_, A0}, {B, B1}, {_, A0b}] = [hd(Written) || {_Name, Written} <- Records],
    {_, [_, {A3, A3Bytes}]} = lists:last(Records),
    ?assertNotEqual(A0, A0b),
    Window = window({Partition, Blocks}, #{flag => false, failing => true}),
    {ok, Volume} = volume_mount(Window, erx_storage_data:mode([["boot", "trial", "b"]]), none),
    ?assertEqual(#{<<"a">> => <<A0b/binary, 0:((A3 - 1) * ?BLOCK * 8), A3Bytes/binary>>,
                   <<"b">> => <<0:(B * ?BLOCK * 8), B1/binary>>},
                 #{Name => file_bytes(Volume, Name) || Name <- [<<"a">>, <<"b">>]}),
    ok = erx_f2fs_volume:unmount(Volume),
    ?assertEqual([], journal(Window)).

file_bytes(Volume, Name) ->
    {ok, File, _Qid} = in_root(Volume, fun(Root, Fs) -> erx_f2fs_calls:walk(Root, Name, Fs) end),
    {ok, Handle} = erx_f2fs_calls:open(File, 0, Volume),
    file_bytes(Volume, Handle, 0, <<>>).

file_bytes(Volume, Handle, At, Acc) ->
    case erx_f2fs_calls:read(Handle, At, 65536, Volume) of
        {ok, <<>>} -> Acc;
        {ok, Bytes} -> file_bytes(Volume, Handle, At + byte_size(Bytes), <<Acc/binary, Bytes/binary>>)
    end.

%% A clear that fails after the format and the mount fails the mount step,
%% which answers the failure and so hands the volume no state, the flag kept,
%% so the domain's restart asks again.
a_failed_clear_ends_the_volume_test() ->
    Window = window({partition(), stamped()}, #{flag => true, failing => clear}),
    ?assertEqual({error, eio}, erx_storage_data:mount(Window, read_write, none)),
    ?assertEqual([], [clear || clear <- journal(Window)]).

%% A first boot answers no request before the clear's answer
%% (docs/design-storage.md, "The first boot"): the volume, registered from
%% its start, holds every request until the mount hands it the mounted
%% state, which mount/3 answers only after the clear. A request sent to the
%% pending volume before the mount is still unanswered when the clear
%% reaches the window, and answered once the state is handed.
no_request_is_answered_before_the_clear_test() ->
    {ok, Volume} = erx_storage_data:start_volume(),
    {Requester, Answered} = spawn_monitor(fun() -> exit({answered, erx_f2fs_volume:call(Volume, statfs)}) end),
    Window = window({partition(), stamped()}, #{flag => true, failing => false,
                                                at_clear => fun() -> is_process_alive(Requester) end}),
    try
        {ok, State} = erx_storage_data:mount(Window, read_write, none),
        ok = erx_f2fs_volume:hand(Volume, State),
        ?assertMatch({answered, {ok, _}}, receive {'DOWN', Answered, _, _, Why} -> Why after 5000 -> waiting end),
        ?assertEqual([{probed, true}, clear], [Entry || Entry <- journal(Window), is_clear_or_probe(Entry)])
    after
        unlink(Volume),
        unregister(erx_storage_volume),
        exit(Volume, kill)
    end.

is_clear_or_probe(clear) -> true;
is_clear_or_probe({probed, _}) -> true;
is_clear_or_probe(_Entry) -> false.

%% A fresh window holding a volume that mounts, one with a file, is formatted
%% without a mount tried first, so the new volume holds no file of the old
%% one, and its flag is cleared.
a_fresh_window_is_formatted_whatever_it_holds_test() ->
    Old = window(unmounted(), #{flag => false, failing => false}),
    {ok, Volume} = volume_mount(Old, read_write, none),
    {ok, _Node, _Qid, _Handle} = in_root(Volume, fun(Root, Fs) -> erx_f2fs_calls:make(Root, <<"old">>, ?RDWR, Fs) end),
    ok = erx_f2fs_volume:unmount(Volume),
    {ok, Kept} = volume_mount(window(medium(Old), #{flag => false, failing => false}), read_write, none),
    ?assertMatch({ok, _, _}, in_root(Kept, fun(Root, Fs) -> erx_f2fs_calls:walk(Root, <<"old">>, Fs) end)),
    ok = erx_f2fs_volume:unmount(Kept),
    Fresh = window(medium(Old), #{flag => true, failing => false, fresh => flag}),
    {ok, New} = volume_mount(Fresh, read_write, none),
    ?assertMatch({error, _}, in_root(New, fun(Root, Fs) -> erx_f2fs_calls:walk(Root, <<"old">>, Fs) end)),
    ?assertEqual([clear], [clear || clear <- journal(Fresh)]),
    ok = erx_f2fs_volume:unmount(New).

%% Under the recovery option, erx.data=format, a data partition whose mount
%% fails, its flag clear or set over blocks that are not the stamp, is
%% formatted and mounted after one warning line, logged before the first
%% write; nothing is cleared, so the flag stays as it was, and the new volume
%% has its layout.
a_data_partition_that_fails_its_mount_is_formatted_under_the_option_test() ->
    Littlefs = <<0:64, "littlefs", 0:((?BLOCK - 16) * 8)>>,
    [begin
         Window = window({partition(), #{0 => Littlefs, 1 => Littlefs}}, #{flag => Flag, failing => false}),
         {ok, Volume} = logged(Window, fun() -> volume_mount(Window, read_write, format) end),
         ?assertEqual(4, map_size(layout_qids(Volume))),
         ok = erx_f2fs_volume:unmount(Volume),
         [{logged, Line}, {write, _, _} | _] = Journal = journal(Window),
         ?assertEqual("storage: data partition does not mount (eintegrity); erx.data=format: formatting it, "
                      "128 MiB, its files are lost", Line),
         ?assertEqual([], [clear || clear <- Journal]),
         %% The format ends at the superblock written over block 0.
         ?assertMatch(<<_:1024/binary, ?ERX_F2FS_MAGIC:32/little, _/binary>>,
                      lists:last([Super || {write, 0, Super} <- Journal]))
     end || Flag <- [false, true]].

%% Under the option a data partition whose volume mounts is mounted, never
%% formatted: no write reaches the superblocks and its directories keep the
%% qid paths they were made with.
a_volume_that_mounts_is_not_formatted_under_the_option_test() ->
    Stamp = binary:copy(?ERX_MEDIUM_PARTITION_STAMP_BYTES, ?BLOCK div ?ERX_MEDIUM_PARTITION_STAMP_SIZE),
    First = window({partition(), #{0 => Stamp, 1 => Stamp}}, #{flag => true, failing => false}),
    {ok, Volume} = volume_mount(First, read_write, none),
    Made = layout_qids(Volume),
    ok = erx_f2fs_volume:unmount(Volume),
    Second = window(medium(First), #{flag => false, failing => false}),
    {ok, Again} = logged(Second, fun() -> volume_mount(Second, read_write, format) end),
    ?assertEqual(Made, layout_qids(Again)),
    ok = erx_f2fs_volume:unmount(Again),
    ?assertEqual([], [Entry || {Kind, Block, _} = Entry <- journal(Second), Kind =:= write, Block < 2] ++
                     [Line || {logged, Line} <- journal(Second)]).

%% The option formats only a read-write mount of the data window: the vault's
%% window, and a trial's mount, whose mount writes nothing, answer the mount's
%% eintegrity with no write and no warning.
the_option_formats_only_the_data_window_read_write_test() ->
    Littlefs = <<0:64, "littlefs", 0:((?BLOCK - 16) * 8)>>,
    [begin
         Window = window({partition(), #{0 => Littlefs, 1 => Littlefs}},
                         #{role => Role, flag => false, failing => false}),
         ?assertEqual({error, eintegrity},
                      logged(Window, fun() -> volume_mount(Window, Mode, format) end)),
         ?assertEqual([], journal(Window))
     end || {Role, Mode} <- [{vault, read_write}, {data, read_only}]].

%% Under the option a volume whose checkpoint its checks refuse, a superblock
%% that holds a volume and both packs zeros, is formatted as one whose
%% superblock they refuse is.
a_volume_whose_checkpoint_is_refused_is_formatted_under_the_option_test() ->
    {Partition, Blocks} = unmounted(),
    {ok, #{cp_blkaddr := Pack}} = erx_f2fs_codec:superblock(maps:get(0, Blocks)),
    Zero = <<0:(?BLOCK * 8)>>,
    Window = window({Partition, Blocks#{Pack => Zero, Pack + 512 => Zero}}, #{flag => false, failing => false}),
    {ok, Volume} = logged(Window, fun() -> volume_mount(Window, read_write, format) end),
    ok = erx_f2fs_volume:unmount(Volume),
    ?assertMatch([{logged, "storage: data partition does not mount (eintegrity)" ++ _}, {write, _, _} | _],
                 journal(Window)).

%% Under the option a mount that fails for any cause but a volume its checks
%% refuse answers that cause as without the option, with no write and no
%% warning, and the domain's paced restart asks again: a window whose every
%% read fails, eio. (A volume whose SIT passes the allowance answers enomem,
%% erx_f2fs_volume_tests' the_mount_refuses_what_it_cannot_serve_test; one
%% whose orphan's freeing fails a read answers eio,
%% a_mount_whose_orphan_freeing_fails_a_read_answers_eio_test.)
a_mount_that_fails_its_reads_is_not_formatted_under_the_option_test() ->
    unformatted(eio, unmounted(), #{failing => read}).

%% Only the mount reader's verdict on what the medium holds formats: a check
%% named for the medium that fails after it, over state erXos's own writer
%% changed, answers its eintegrity as without the option, with no write and
%% no warning. Here an orphan the writer left with a link fails its freeing's
%% {orphan, links}, and a mount checkpoint's plan fails {nat, owner},
%% answered through the volume's test hook.
an_orphan_whose_freeing_fails_a_check_is_not_formatted_under_the_option_test() ->
    unformatted(eintegrity, linked_orphan(), #{failing => false}).

a_check_the_mount_checkpoint_fails_is_not_formatted_under_the_option_test() ->
    Medium = unmounted(),
    persistent_term:put({erx_f2fs_volume, plan}, fun(_Core, _Kind, _Blocks) -> {error, {nat, owner}} end),
    try unformatted(eintegrity, Medium, #{failing => false})
    after persistent_term:erase({erx_f2fs_volume, plan})
    end.

%% A rule of erXos's own writer that its mount checkpoint's plan breaks, here
%% {sit, summary}, says nothing of the medium: under the option the mount
%% answers eio, as without it, with no write and no warning. No medium leads
%% a correct plan there, so the volume's test hook answers it for the plan.
a_writer_rule_the_mount_checkpoint_breaks_is_not_formatted_under_the_option_test() ->
    Medium = unmounted(),
    persistent_term:put({erx_f2fs_volume, plan}, fun(_Core, _Kind, _Blocks) -> {error, {sit, summary}} end),
    try unformatted(eio, Medium, #{failing => false})
    after persistent_term:erase({erx_f2fs_volume, plan})
    end.

%% A window shorter than the volume its superblocks describe is a question of
%% the partition table, not proof that the medium is corrupt: under the
%% option the mount answers eio, with no write and no warning.
a_window_shorter_than_its_volume_is_not_formatted_under_the_option_test() ->
    {Partition, Blocks} = unmounted(),
    unformatted(eio, {Partition div 2, Blocks}, #{failing => false}).

%%% Cuts in the first boot (docs/design-storage.md, "Verification and testing")

%% Each crash state of a fresh partition's first boot, followed by a boot,
%% mounts a whole volume with its layout, and the boot formats and clears
%% exactly when block 0 is still the stamp whole: a state before the format's
%% last write is formatted anew, and so must have kept its flag; one after it
%% and before the clear mounts the volume the format made, its flag left set
%% and naming nothing; one after the clear mounts as it was. The states are
%% erx_crash_states's per-sector states of the boot's write trace
%% (docs/design-crash-states.md), sampled past ?CUT_BOUND states an epoch,
%% and an epoch that writes block 0 is enumerated whole. So a cut of the
%% format's last write leaves every mix of the stamp's sectors and the
%% superblock's first copy; each mix but the stamp whole must mount, behind
%% the first copy if the cut kept the copy whole and behind the second if it
%% tore it (docs/design-f2fs.md, "Formatting a volume"). The flag is cleared in a state whose earliest
%% moment follows the clear, set in one whose epoch ends before it, and
%% either in one that may precede or follow it, as the partition process
%% answers the clear only once its flush made it durable.
cuts_in_the_first_boot_end_in_a_whole_volume_test_() ->
    {timeout, 100, fun() ->
                           States = crash_states(),
                           %% Fresh again, mounted under the flag, mounted after the clear.
                           ?assertEqual([{false, false}, {false, true}, {true, true}],
                                        lists:usort(lists:map(fun boot_state/1, States)))
                   end}.

-define(CUT_BOUND, 256).
-define(CUT_SEED, 20261202).

%% The crash states of a fresh partition's first boot, each {Epoch, Blocks,
%% Flag}: the epoch of the boot's trace the state belongs to, the blocks it
%% leaves and whether the flag is still set.
crash_states() ->
    Journal = first_boot(),
    Trace = trace(Journal),
    Base = base(Trace),
    [Clear] = [Pos || {Pos, clear} <- lists:enumerate(Trace)],
    Epochs = [{Epoch, erx_crash_states:states(Epoch, #{mode => atomic, bound => ?CUT_BOUND, seed => ?CUT_SEED})}
              || Epoch <- erx_crash_states:epochs(Trace, Base)],
    ?assertEqual([], [Index || {#{index := Index, values := Values}, #{coverage := Coverage}} <- Epochs,
                               Coverage =/= exhaustive,
                               lists:any(fun(Lba) -> Lba < ?BLOCK div ?SECTOR end, maps:keys(Values))]),
    [{Index, blocks(Base, Epoch, Choice), Flag}
     || {#{index := Index} = Epoch, #{states := States}} <- Epochs,
        #{choice := Choice, t := T} <- States,
        Flag <- flags(Epoch, T, Clear)].

%% The journal of a fresh partition's first boot.
first_boot() ->
    Window = window({partition(), stamped()}, #{flag => true, failing => false}),
    {ok, Volume} = volume_mount(Window, read_write, none),
    ok = erx_f2fs_volume:unmount(Volume),
    journal(Window).

%% The journal as a write trace of erx_crash_states, its writes in sectors; the
%% clear stays a mark the epochs pass over, at its position.
trace(Journal) ->
    [case Entry of
         {write, Block, Bytes} -> {write, Block * (?BLOCK div ?SECTOR), Bytes, ok};
         flush -> {flush, ok};
         clear -> clear
     end || Entry <- Journal].

%% The partition before the first boot, as far as the trace writes: the stamp
%% over blocks 0 and 1, zeros after. A reused card keeps old bytes past the
%% stamp, over which a lost zero write would be a state of its own; the zeros
%% here leave such states out, which no order of the format's flushes needs,
%% as every state before the last write keeps the stamp in block 0.
base(Trace) ->
    End = lists:max([Lba + byte_size(Bytes) div ?SECTOR || {write, Lba, Bytes, _} <- Trace]),
    Stamped = <<(stamp())/binary, (stamp())/binary>>,
    <<Stamped/binary, 0:((max(End * ?SECTOR, byte_size(Stamped)) - byte_size(Stamped)) * 8)>>.

%% The flag in a state of Epoch whose earliest moment is T: a crash falls
%% after T and before the epoch's end, and leaves the flag clear once the
%% clear, at trace position Clear, was answered. The partition process's
%% flush of the clear is not taken to flush this window's writes too, as
%% the window promises no order between windows' flushes.
flags(#{'end' := End}, T, Clear) ->
    Set = case Clear > T of
              true -> [true];
              false -> []
          end,
    Cleared = case Clear < End of
                  true -> [false];
                  false -> []
              end,
    Set ++ Cleared.

%% The blocks of Choice of Epoch: each block a sector of it touches, read
%% through erx_crash_states, over the stamped partition.
blocks(Base, #{durable := Durable} = Epoch, Choice) ->
    Read = erx_crash_states:read_fun(Base, Epoch, Choice),
    PerBlock = ?BLOCK div ?SECTOR,
    Touched = lists:usort([Lba div PerBlock || Lba <- maps:keys(Durable) ++ maps:keys(Choice)]),
    Sector = fun(Lba) ->
                     {ok, Bytes} = Read(Lba),
                     Bytes
             end,
    maps:merge(stamped(), #{Block => << <<(Sector(Block * PerBlock + I))/binary>> || I <- lists:seq(0, PerBlock - 1) >>
                            || Block <- Touched}).

%% A boot of one crash state: it mounts a volume with the layout, and formats
%% and clears exactly when block 0 is the stamp whole, which the state's flag
%% must name; {Fresh, Flag}.
boot_state({Epoch, Blocks, Flag}) ->
    Fresh = maps:get(0, Blocks) =:= stamp(),
    Window = window({partition(), Blocks}, #{flag => Flag, failing => false}),
    Mounted = volume_mount(Window, read_write, none),
    ?assertMatch({_, _, {ok, _}}, {Epoch, Flag, Mounted}),
    {ok, Volume} = Mounted,
    ?assertEqual(4, map_size(layout_qids(Volume))),
    ok = erx_f2fs_volume:unmount(Volume),
    Journal = journal(Window),
    ?assertEqual({Epoch, Fresh, Fresh}, {Epoch, writes_block_zero(Journal), lists:member(clear, Journal)}),
    {Fresh, Flag}.

writes_block_zero(Journal) -> [Write || {write, 0, _} = Write <- Journal] =/= [].

%%% Cuts in the first boot, through the partition process and the mount step together

%% The cuts of the table's rewrite and of the clear, each booted through the partition
%% process, erx_blk_service, over erx_blk_service_tests's stand-in device, and the mount
%% step over the data window the process names (docs/design-storage.md, "Verification and
%% testing", "Cuts in the first boot"); the medium ends past the packed table, so the first
%% boot grows the data partition.

%% Every mix of old, new and torn among the three length records that a cut of the rewrite
%% leaves, booted: the partition process mends it and names the data window fresh at the
%% grown end, and the mount step formats a volume of the window's length, mounts it and
%% clears the data flag alone. A file made on that volume is there at the next boot, which
%% writes no record, no fresh sector and no block 0, and formats nothing.
every_cut_of_the_rewrite_boots_to_a_volume_at_the_grown_end_test_() ->
    {timeout, 300, fun() ->
                           Mixes = erx_blk_service_tests:mixes(erx_blk_service_tests:new_records()),
                           ?assertEqual(27, length(Mixes)),
                           lists:foreach(fun rewrite_cut_booted/1, Mixes)
                   end}.

rewrite_cut_booted(Mix) ->
    erx_blk_service_tests:start(fresh_sector([vault, data]), #{}, maps:from_list(Mix),
                                erx_blk_service_tests:long()),
    try
        Grown = erx_blk_service_tests:grown(),
        ?assertMatch({_, {ok, #{sectors := Grown, fresh := true}}}, {Mix, erx_blk_window:info(data_window())}),
        Volume = booted(Mix),
        ok = made(Volume, <<"kept">>),
        ok = erx_f2fs_volume:unmount(Volume),
        ?assertEqual({Mix, fresh_sector([vault])}, {Mix, erx_blk_service_tests:medium_sector(erx_blk_table:fresh_place())}),
        ?assertEqual({Mix, Grown div (?BLOCK div ?SECTOR)}, {Mix, volume_blocks()}),
        Before = length(erx_blk_service_tests:ops()),
        erx_blk_service_tests:restart(#{}),
        ?assertMatch({_, {ok, #{sectors := Grown, fresh := false}}}, {Mix, erx_blk_window:info(data_window())}),
        Again = booted(Mix),
        ?assertMatch({_, {ok, _, _}}, {Mix, walked_root(Again, <<"kept">>)}),
        ok = erx_f2fs_volume:unmount(Again),
        ?assertEqual({Mix, []}, {Mix, first_boot_writes(lists:nthtail(Before, erx_blk_service_tests:ops()))})
    after
        erx_blk_service_tests:stop()
    end.

%% Every state a cut of the data window's clear leaves in the fresh sector, the sector as
%% it was, as the clear writes it and torn, over the volume the first boot made and
%% mounted, booted: the data window is not fresh, its block 0 no longer the stamp, and the
%% mount step mounts the volume made, writing no block 0, and nothing writes the fresh
%% sector, whose data flag, where the cut kept it, names nothing and stays. The vault's
%% flag is kept, its window fresh, unless the cut tore the sector: then its window is not
%% fresh and the vault's partition, still the stamp, fails its mount, eintegrity, with no
%% write.
every_cut_of_the_clear_boots_to_the_volume_made_test_() ->
    {timeout, 120, fun() ->
                           Made = medium_before_the_clear(),
                           Cleared = fresh_sector([vault]),
                           Torn = erx_blk_service_tests:torn(Cleared),
                           ?assertEqual([], erx_blk_table:flags(Torn)),
                           lists:foreach(fun({Sector, Vault}) -> clear_cut_booted(Made, Sector, Vault) end,
                                         [{fresh_sector([vault, data]), kept}, {Cleared, kept}, {Torn, refused}])
                   end}.

%% The medium of a first boot whose clear the device refused: the table grown, the data
%% partition formatted and mounted, the fresh sector as the packer wrote it.
medium_before_the_clear() ->
    Fresh = erx_blk_table:fresh_place(),
    erx_blk_service_tests:start(fresh_sector([vault, data]), #{{write, Fresh} => {error, eio}}, #{},
                                erx_blk_service_tests:long()),
    try
        ok = erx_fs_version:init(),
        ?assertEqual({error, eio}, erx_storage_data:mount(data_window(), read_write, none)),
        erx_blk_service_tests:medium()
    after
        erx_blk_service_tests:stop()
    end.

%% Vault: kept, its flag kept and its window fresh, or refused, its window not fresh
%% and its mount eintegrity.
clear_cut_booted(Made, Sector, Vault) ->
    Fresh = erx_blk_table:fresh_place(),
    erx_blk_service_tests:start(Sector, #{}, maps:remove(Fresh, Made), erx_blk_service_tests:long()),
    try
        ?assertMatch({_, {ok, #{fresh := false}}}, {Sector, erx_blk_window:info(data_window())}),
        Volume = booted(Sector),
        ok = erx_f2fs_volume:unmount(Volume),
        {ok, VaultWindow} = erx_blk_service:window(vault),
        Kept = Vault =:= kept,
        ?assertMatch({_, {ok, #{fresh := Kept}}}, {Sector, erx_blk_window:info(VaultWindow)}),
        case Vault of
            refused -> ?assertEqual({Sector, {error, eintegrity}}, {Sector, erx_storage_data:mount(VaultWindow, read_write, none)});
            kept -> ok
        end,
        ?assertEqual({Sector, Sector}, {Sector, erx_blk_service_tests:medium_sector(Fresh)}),
        ?assertEqual({Sector, []}, {Sector, first_boot_writes(erx_blk_service_tests:ops())}),
        ?assertEqual({Sector, []}, {Sector, [Op || {write, S, _} = Op <- erx_blk_service_tests:ops(),
                                                  S >= ?ERX_MEDIUM_VAULT_START, S < ?ERX_MEDIUM_DATA_START]})
    after
        erx_blk_service_tests:stop()
    end.

%% The mount step over the data window the partition process names, its volume
%% started: the volume, which must mount with the layout; Label names the state booted
%% in a failure.
booted(Label) ->
    ok = erx_fs_version:init(),
    Mounted = volume_mount(data_window(), read_write, none),
    ?assertMatch({_, {ok, _}}, {Label, Mounted}),
    {ok, Volume} = Mounted,
    ?assertEqual({Label, 4}, {Label, map_size(layout_qids(Volume))}),
    Volume.

data_window() ->
    {ok, Window} = erx_blk_service:window(data),
    Window.

fresh_sector(Fresh) -> erx_blk_table:fresh_sector(Fresh).

%% The writes among Ops that only a first boot makes: a length record, the fresh sector
%% or block 0 of the vault's or the data partition, the stamp's or a format's.
first_boot_writes(Ops) ->
    Firsts = [0, ?ERX_MEDIUM_VAULT_EBR, ?ERX_MEDIUM_DATA_EBR, erx_blk_table:fresh_place()],
    Blocks0 = [{Start, Start + ?BLOCK div ?SECTOR} || Start <- [?ERX_MEDIUM_VAULT_START, ?ERX_MEDIUM_DATA_START]],
    [{write, S, Bytes} || {write, S, Bytes} <- Ops,
                          lists:member(S, Firsts) orelse
                              lists:any(fun({First, End}) -> S < End andalso S + byte_size(Bytes) div ?SECTOR > First end, Blocks0)].

%% The data volume's length in blocks, as its superblock's first copy names it.
volume_blocks() ->
    Block0 = << <<(erx_blk_service_tests:medium_sector(?ERX_MEDIUM_DATA_START + I))/binary>>
                || I <- lists:seq(0, ?BLOCK div ?SECTOR - 1) >>,
    {ok, #{block_count := Blocks}} = erx_f2fs_codec:superblock(Block0),
    Blocks.

%% A file Name made in the root of Volume.
made(Volume, Name) ->
    {ok, _, Root, _} = erx_f2fs_calls:root(Volume),
    {ok, _Node, _Qid, _Handle} = erx_f2fs_calls:make(Root, Name, ?RDWR, Volume),
    ok.

walked_root(Volume, Name) ->
    {ok, _, Root, _} = erx_f2fs_calls:root(Volume),
    erx_f2fs_calls:walk(Root, Name, Volume).

%% The packer's stamp over one block, and a fresh partition's blocks 0 and 1.
stamp() -> binary:copy(?ERX_MEDIUM_PARTITION_STAMP_BYTES, ?BLOCK div ?ERX_MEDIUM_PARTITION_STAMP_SIZE).

stamped() -> #{0 => stamp(), 1 => stamp()}.

%% Fun(Root, Fs) over a whole-volume grant Fs of Volume and its root directory.
in_root(Volume, Fun) ->
    Fs = Volume,
    {ok, _, Root, _} = erx_f2fs_calls:root(Fs),
    Fun(Root, Fs).

%% A read-write mount of Medium under the option, over a data window failing
%% as Options says, answers Reason and writes and logs nothing.
unformatted(Reason, Medium, Options) ->
    Window = window(Medium, Options#{flag => false}),
    ?assertEqual({error, Reason}, logged(Window, fun() -> volume_mount(Window, read_write, format) end)),
    ?assertEqual([], journal(Window)).

%% The medium a fresh partition's first mount and its unmount leave.
unmounted() ->
    Window = window({partition(), stamped()}, #{flag => true, failing => false}),
    {ok, Volume} = volume_mount(Window, read_write, none),
    ok = erx_f2fs_volume:unmount(Volume),
    medium(Window).

%% The medium a volume leaves that ended after an ordinary checkpoint listing
%% an orphan, a file unlinked while it is open, the volume's state first
%% rewritten by Patch(Core, Ino), Ino the orphan's.
orphaned(Patch) ->
    Window = window(unmounted(), #{flag => false, failing => false}),
    {ok, Volume} = volume_mount(Window, read_write, none),
    Fs = Volume,
    {ok, _, Root, _} = erx_f2fs_calls:root(Fs),
    {ok, Node, _Qid, _Handle} = erx_f2fs_calls:make(Root, <<"orphan">>, ?RDWR, Fs),
    ok = erx_f2fs_calls:unlink(Root, <<"orphan">>, file, Fs),
    Ino = erx_f2fs_core:ref_nid(Node),
    ok = erx_f2fs_volume:call(Volume, {apply, fun(#{core := Core} = State) -> {ok, State#{core := Patch(Core, Ino)}} end}),
    ok = erx_f2fs_volume:checkpoint(Volume, #{freeze => false}),
    unlink(Volume),
    exit(Volume, kill),
    medium(Window).

%% The medium of orphaned/1 with its orphan's inode given a link again by the
%% writer's own state, as a writer's bug would leave it: the checkpoint lists
%% an orphan whose freeing fails its check, {orphan, links}.
linked_orphan() ->
    orphaned(fun(Core, Ino) ->
                     {ok, Inode} = erx_f2fs_core:inode(erx_f2fs_core:view(Core), Ino, #{}),
                     erx_f2fs_core:put_node(Core, Ino, {inode, Inode#{i_links := 1}})
             end).

%% The qid path of each directory the layout makes, by its path.
layout_qids(Volume) ->
    Fs = Volume,
    {ok, _, Top, _} = erx_f2fs_calls:root(Fs),
    maps:from_list([{Path, walked(Fs, Top, binary:split(Path, <<"/">>, [global, trim_all]))}
                    || Path <- [<<"/packages">>, <<"/packages/installed">>, <<"/bt">>, <<"/ssh">>]]).

walked(_Fs, _Dir, []) -> error(empty_path);
walked(Fs, Dir, [Name]) ->
    {ok, _, {?ERX_P9_QTDIR, _, Path}} = erx_f2fs_calls:walk(Dir, Name, Fs),
    Path;
walked(Fs, Dir, [Name | Rest]) ->
    {ok, Next, {?ERX_P9_QTDIR, _, _}} = erx_f2fs_calls:walk(Dir, Name, Fs),
    walked(Fs, Next, Rest).

%%% A window of the partition process, over a medium in memory

%% The data partition's least length in blocks.
partition() -> ?ERX_MEDIUM_DATA_SECTORS_MIN * ?SECTOR div ?BLOCK.

%% A window over Medium, {Partition, Blocks}, zeros where Blocks has none, as
%% erx_blk_window answers its client: a window of the role Options names, data
%% unless it names one, whose info names it fresh
%% while its flag is set and its block 0 is the stamp, read anew at each info,
%% as the partition process decides, or, with Options' fresh `flag`, while its
%% flag is set whatever block 0 holds, a verdict the mount step takes as given,
%% and whose clear_fresh clears the flag; with Options' `at_clear` fun, it
%% runs the fun as a clear reaches it and journals its answer, {probed, Answer},
%% before the clear.
%% Failing true, it answers every write, flush and clear eio; failing clear,
%% only every clear; failing read, every read and clear. It journals, in
%% order, every write and flush asked for, a write by its first block, every
%% clear it answered ok and every warning logged/2 hands it. The domain's file version counter is
%% made first, as the runtime makes it before any file server starts, so a
%% case run alone mounts as it does after others.
window(Medium, #{flag := Flag, failing := Failing} = Options) ->
    ok = erx_fs_version:init(),
    Role = maps:get(role, Options, data),
    Rule = maps:get(fresh, Options, stamp),
    Probe = maps:get(at_clear, Options, none),
    spawn_link(fun() -> window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, []) end).

window_loop({Partition, Blocks} = Medium, {Role, Flag, Rule, Probe}, Failing, Journal) ->
    Stamp = binary:copy(?ERX_MEDIUM_PARTITION_STAMP_BYTES, ?BLOCK div ?ERX_MEDIUM_PARTITION_STAMP_SIZE),
    receive
        {'$gen_call', From, info} ->
            Fresh = Flag andalso (Rule =:= flag orelse maps:get(0, Blocks, none) =:= Stamp),
            gen_server:reply(From, {ok, #{role => Role, sectors => Partition * ?BLOCK div ?SECTOR,
                                          max_sectors => 64, fresh => Fresh}}),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, Journal);
        {'$gen_call', From, {read, Sector, Count}} ->
            First = Sector * ?SECTOR div ?BLOCK,
            Addresses = lists:seq(First, First + Count * ?SECTOR div ?BLOCK - 1),
            gen_server:reply(From, case Failing of
                                       read -> {error, eio};
                                       _ -> {ok, << <<(maps:get(A, Blocks, <<0:(?BLOCK * 8)>>))/binary>>
                                                    || A <- Addresses >>}
                                   end),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, Journal);
        {'$gen_call', From, {write, Sector, Bytes}} when Failing =:= true ->
            gen_server:reply(From, {error, eio}),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, [{write, Sector * ?SECTOR div ?BLOCK, Bytes} | Journal]);
        {'$gen_call', From, {write, Sector, Bytes}} ->
            gen_server:reply(From, ok),
            First = Sector * ?SECTOR div ?BLOCK,
            Written = maps:from_list([{First + I, binary:part(Bytes, I * ?BLOCK, ?BLOCK)}
                                      || I <- lists:seq(0, byte_size(Bytes) div ?BLOCK - 1)]),
            window_loop({Partition, maps:merge(Blocks, Written)}, {Role, Flag, Rule, Probe}, Failing,
                        [{write, First, Bytes} | Journal]);
        {'$gen_call', From, flush} when Failing =:= true ->
            gen_server:reply(From, {error, eio}),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, [flush | Journal]);
        {'$gen_call', From, flush} ->
            gen_server:reply(From, ok),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, [flush | Journal]);
        {'$gen_call', From, clear_fresh} when Failing =/= false ->
            gen_server:reply(From, {error, eio}),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, Journal);
        {'$gen_call', From, clear_fresh} when Flag ->
            Probed = case Probe of
                         none -> [];
                         _ -> [{probed, Probe()}]
                     end,
            gen_server:reply(From, ok),
            window_loop(Medium, {Role, false, Rule, Probe}, Failing, [clear | Probed ++ Journal]);
        {'$gen_call', From, clear_fresh} ->
            gen_server:reply(From, {error, einval}),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, Journal);
        {'$gen_call', From, journal} ->
            gen_server:reply(From, lists:reverse(Journal)),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, Journal);
        {'$gen_call', From, medium} ->
            gen_server:reply(From, Medium),
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, Journal);
        {logged, Line} ->
            window_loop(Medium, {Role, Flag, Rule, Probe}, Failing, [{logged, Line} | Journal])
    end.

%% The logger handler logged/3 installs: each line of a level it names that the
%% mount step logs, journalled by the window in its order among the requests,
%% since a handler runs in the logging process, the one that sends the window
%% its requests.
-doc false.
log(#{level := Level, msg := {Format, Args}}, #{config := #{window := Window, levels := Levels}}) ->
    case lists:member(Level, Levels) of
        true -> Window ! {logged, lists:flatten(io_lib:format(Format, Args))};
        false -> ok
    end;
log(_Event, _Config) ->
    ok.

%% Fun's answer, with every warning logged meanwhile journalled by Window.
logged(Window, Fun) -> logged(Window, Fun, [warning]).

logged(Window, Fun, Levels) ->
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{window => Window, levels => Levels}}),
    try Fun() after ok = logger:remove_handler(?MODULE) end.

journal(Window) -> gen_server:call(Window, journal).

medium(Window) -> gen_server:call(Window, medium).

%%% The cases

%% A grant of the packages tree reaches the volume's packages/ directory, which the
%% mount step made, and nothing beside or above it: no name walks, makes, removes or
%% renames out of it. The data tree, as root's session holds it at /data, sees what
%% the grant wrote. A grant rooted at installed/, as the app template's row states,
%% reaches installed/ alone, neither new/ beside it, where an upload in progress
%% lies, nor anything above, and no other row's tree roots a grant of either tree.
a_tree_reaches_only_its_own(Module, Volume, _Stop) ->
    Data = grant(Module, Volume, data),
    Packages = grant(Module, Volume, packages),
    {ok, <<"data">>, Top, _} = Module:root(Data),
    {ok, <<"data">>, Root, {?ERX_P9_QTDIR, _, RootPath}} = Module:root(Packages),
    {ok, Seen, {?ERX_P9_QTDIR, _, RootPath}} = Module:walk(Top, <<"packages">>, Data),
    ok = made(Module, Top, <<"secret">>, Data),
    {error, enoent} = Module:walk(Root, <<"secret">>, Packages),
    [{error, einval}] = lists:usort(escapes(Module, Root, <<"x">>, Packages)),
    ok = made(Module, Root, <<"a.app">>, Packages),
    [<<"a.app">>, <<"installed">>] = listed(Module, Root, Packages),
    {ok, _, _} = Module:walk(Top, <<"secret">>, Data),
    {ok, _, {0, _, _}} = Module:walk(Seen, <<"a.app">>, Data),
    Installed = rooted(Module, Volume, packages, installed, <<"clock">>),
    {ok, <<"data">>, Under, {?ERX_P9_QTDIR, _, UnderPath}} = Module:root(Installed),
    {ok, Accepting, {?ERX_P9_QTDIR, _, UnderPath}} = Module:walk(Root, <<"installed">>, Packages),
    {ok, New, _} = Module:make(Root, <<"new">>, ?DIRECTORY, Packages),
    ok = made(Module, New, <<"tmp.1">>, Packages),
    ok = made(Module, Accepting, <<"b.app">>, Packages),
    {ok, _, {0, _, _}} = Module:walk(Under, <<"b.app">>, Installed),
    [{error, enoent}] = lists:usort([Module:walk(Under, Name, Installed) || Name <- [<<"new">>, <<"a.app">>]]),
    {error, einval} = Module:walk(Under, <<"..">>, Installed),
    [{error, einval}] = lists:usort([subtree(Module, Volume, data, installed, <<"clock">>),
                                     subtree(Module, Volume, packages, apps, <<"clock">>),
                                     subtree(Module, Volume, packages, packages, <<"clock">>),
                                     subtree(Module, Volume, packages, home, <<"clock">>)]),
    %% A grant rooted by a rule carries no rules: nothing roots within it.
    {ok, InstalledArgs} = Module:subtree(args(Module, Volume, packages), installed, grantee(<<"clock">>)),
    {error, einval} = Module:subtree(InstalledArgs, installed, grantee(<<"clock">>)),
    ok.

%% A grant of a tree of its own, bt_state, ssh_state, wifi_state or wifi_etc, reaches the
%% volume's bt/, ssh/, wifi/ or wifi_etc/ directory, which the mount step made, and nothing beside or above it:
%% neither the other trees' files nor the data tree's, and no name walks, makes,
%% removes or renames out of it. The data tree sees what the grant wrote. No row's
%% tree roots a state grant anywhere else.
a_state_tree_reaches_only_its_own(Module, Volume, _Stop) ->
    Data = grant(Module, Volume, data),
    {ok, <<"data">>, Top, _} = Module:root(Data),
    ok = made(Module, Top, <<"secret">>, Data),
    Trees = [{bt_state, <<"bt">>, <<"bonds.1">>}, {ssh_state, <<"ssh">>, <<"ssh_host_ed25519_key">>},
             {wifi_state, <<"wifi">>, <<"keys">>},
             {wifi_etc, <<"wifi_etc">>, <<"wpa_supplicant.conf">>}],
    Grants = [begin
                  Grant = grant(Module, Volume, Tree),
                  {ok, <<"data">>, Root, {?ERX_P9_QTDIR, _, RootPath}} = Module:root(Grant),
                  {ok, Seen, {?ERX_P9_QTDIR, _, RootPath}} = Module:walk(Top, Dir, Data),
                  [] = listed(Module, Root, Grant),
                  ok = made(Module, Root, Name, Grant),
                  {ok, _, {0, _, _}} = Module:walk(Seen, Name, Data),
                  [{error, einval}] = lists:usort(escapes(Module, Root, Name, Grant)),
                  [{error, einval}] = lists:usort([subtree(Module, Volume, Tree, Sub, <<"root">>)
                                                   || Sub <- [installed, home, bt_state, ssh_state, wifi_state, wifi_etc]]),
                  {Grant, Root, Name}
              end || {Tree, Dir, Name} <- Trees],
%% No grant reaches another tree's file, the data tree's, or another tree by its name.
Names = [Name || {_, _, Name} <- Grants] ++ [<<"secret">> | [Dir || {_, Dir, _} <- Trees]],
[{error, enoent}] = lists:usort([Module:walk(Root, Other, Grant)
                                 || {Grant, Root, Own} <- Grants, Other <- Names, Other =/= Own]),
ok.

%% A home grant (docs/design-files.md, "A user's home") is rooted at its user's home
%% alone: root's at /root and any other user's at /home/NAME, each made by the grant's
%% start, so the grant sees neither the volume's other files nor another user's home,
%% and a name that is not one path name, a tree other than home, or a home grant with
%% no tree roots nothing.
a_home_reaches_only_its_own(Module, Volume, _Stop) ->
    Data = grant(Module, Volume, data),
    {ok, <<"data">>, Top, _} = Module:root(Data),
    ok = made(Module, Top, <<"secret">>, Data),
    Home = fun(User) ->
                   Grant = rooted(Module, Volume, home, home, User),
                   {ok, <<"data">>, Root, {?ERX_P9_QTDIR, _, RootPath}} = Module:root(Grant),
                   {Grant, Root, RootPath}
           end,
    {RootHome, RootRoot, RootPath} = Home(<<"root">>),
    {Alice, AliceRoot, AlicePath} = Home(<<"alice">>),
    {ok, RootSeen, {?ERX_P9_QTDIR, _, RootPath}} = Module:walk(Top, <<"root">>, Data),
    {ok, Homes, _} = Module:walk(Top, <<"home">>, Data),
    {ok, _, {?ERX_P9_QTDIR, _, AlicePath}} = Module:walk(Homes, <<"alice">>, Data),
    ok = made(Module, AliceRoot, <<"note">>, Alice),
    %% The data grant and root's home grant overlap: both answer the tree data, and
    %% /root/notes through the data grant and notes through the home grant are one
    %% file, one qid path of that tree's numbering.
    {ok, _, {_, _, NotesPath}, Notes} = Module:make(RootRoot, <<"notes">>, ?RDWR, RootHome),
    ok = Module:clunk(Notes, RootHome),
    {ok, _, {0, _, NotesPath}} = Module:walk(RootSeen, <<"notes">>, Data),
    ok = Module:unlink(RootRoot, <<"notes">>, file, RootHome),
    [] = listed(Module, RootRoot, RootHome),
    [{error, enoent}] = lists:usort([Module:walk(RootRoot, Name, RootHome)
                                     || Name <- [<<"secret">>, <<"note">>, <<"home">>, <<"alice">>]]),
    [{error, einval}] = lists:usort(escapes(Module, RootRoot, <<"x">>, RootHome) ++
                                    [Module:walk(AliceRoot, <<"..">>, Alice)]),
    {Again, AgainRoot, AlicePath} = Home(<<"alice">>),
    {ok, _, {0, _, _}} = Module:walk(AgainRoot, <<"note">>, Again),
    Refused = [subtree(Module, Volume, home, home, Bad)
               || Bad <- [<<>>, <<".">>, <<"..">>, <<"a/b">>, <<"../root">>, <<"a", 0, "b">>]] ++
              [subtree(Module, Volume, data, home, <<"root">>),
               subtree(Module, Volume, packages, home, <<"root">>),
               subtree(Module, Volume, home, installed, <<"root">>),
               Module:subtree(args(Module, Volume, home), home, #{client => 5})],
    [{error, einval}] = lists:usort(Refused),
    ok = try Module:init(args(Module, Volume, home)) of
             Started -> error({home_grant_started, Started})
         catch
             error:function_clause -> ok
         end,
    ok.

%% A second user's home grant never reaches the first user's files (docs/design-files.md,
%% "A user's home", "The entry"): bob's grant, and root's, find no other home and none
%% of the volume's other directories (packages, log, etc, apps, bt, ssh) below their
%% roots, so a walk to alice's note answers enoent; a name that is absolute, holds more
%% than one path name or holds a zero byte is refused before any walk, make, remove or
%% rename; and a symlink bob makes pointing above his home, relative or absolute, is a
%% node of his own that the server never follows: a walk below it answers enotdir, an
%% open eloop, and its readlink only the target text, which a client resolves in its own
%% namespace. This is the file system's own line; the 9P grammar refuses the same names
%% before a grant's callback, and a client names only nodes its fids reached from the root.
a_home_grant_never_leaves_its_root(Module, Volume, _Stop) ->
    Data = grant(Module, Volume, data),
    {ok, <<"data">>, Top, _} = Module:root(Data),
    _ = [{ok, _, _} = Module:make(Top, Dir, ?DIRECTORY, Data) || Dir <- [<<"log">>, <<"etc">>, <<"apps">>]],
    {Alice, AliceRoot} = home_grant(Module, Volume, <<"alice">>),
    {Bob, BobRoot} = home_grant(Module, Volume, <<"bob">>),
    {RootsHome, RootsRoot} = home_grant(Module, Volume, <<"root">>),
    ok = made(Module, AliceRoot, <<"note">>, Alice),
    Others = [<<"alice">>, <<"home">>, <<"root">>, <<"note">>, <<"packages">>, <<"log">>, <<"etc">>,
              <<"apps">>, <<"bt">>, <<"ssh">>],
    [{error, enoent}] = lists:usort([Module:walk(Root, Name, Grant)
                                     || {Grant, Root} <- [{Bob, BobRoot}, {RootsHome, RootsRoot}], Name <- Others]),
    Paths = [<<"/">>, <<"/home/alice/note">>, <<"/data/home/alice">>, <<"alice/note">>,
             <<"home/alice/note">>, <<"../alice">>, <<"./alice">>, <<"alice", 0>>],
    [{error, einval}] = lists:usort([Module:walk(BobRoot, Path, Bob) || Path <- Paths] ++
                                    [Module:make(BobRoot, Path, ?RDWR, Bob) || Path <- Paths] ++
                                    [Module:make(BobRoot, Path, ?DIRECTORY, Bob) || Path <- Paths] ++
                                    [Module:unlink(BobRoot, Path, file, Bob) || Path <- Paths] ++
                                    [Module:rename(BobRoot, Path, BobRoot, <<"moved">>, Bob) || Path <- Paths]),
    ok = made(Module, BobRoot, <<"mine">>, Bob),
    [{error, einval}] = lists:usort([Module:rename(BobRoot, <<"mine">>, BobRoot, Path, Bob) || Path <- Paths]),
    Targets = [<<"../alice/note">>, <<"../alice">>, <<"/data/home/alice/note">>, <<"/home/alice">>, <<"/">>],
    LinkNames = [link_never_followed(Module, BobRoot, <<"link", (integer_to_binary(Index))/binary>>, Target, Bob)
                 || {Index, Target} <- lists:enumerate(Targets)],
    Listed = lists:sort([<<"mine">> | LinkNames]),
    Listed = listed(Module, BobRoot, Bob),
    [<<"note">>] = listed(Module, AliceRoot, Alice),
    ok.

%% Name, made in Root a symlink to Target, which stays a node of Fs's own: its walk and
%% readlink answer the link itself, its open eloop and a walk below it enotdir.
link_never_followed(Module, Root, Name, Target, Fs) ->
    {ok, _, {?ERX_P9_QTSYMLINK, _, _}} = Module:make(Root, Name, {symlink, Target}, Fs),
    {ok, Link, {?ERX_P9_QTSYMLINK, _, _}} = Module:walk(Root, Name, Fs),
    {ok, Target} = Module:readlink(Link, Fs),
    {error, eloop} = Module:open(Link, 0, Fs),
    [{error, enotdir}] = lists:usort([Module:walk(Link, Below, Fs) || Below <- [<<"note">>, <<"alice">>]]),
    Name.

%% The home grant of User and its root.
home_grant(Module, Volume, User) ->
    Grant = rooted(Module, Volume, home, home, User),
    {ok, <<"data">>, Root, {?ERX_P9_QTDIR, _, _}} = Module:root(Grant),
    {Grant, Root}.

%% An app's data grant (docs/design-packaging.md, "Where an app's files lie", PK4) is
%% rooted at apps/NAME/SIGNER/ of the data tree alone, made by the grant's start: two
%% apps of different names, or of one name under two signers, each see their own
%% directory and nothing of the other's files nor of the volume's; the data grant finds
%% each at its path; the same app's grant again finds its files. A grantee without a
%% principal or a signer, either one not a single path name, or a tree other than data,
%% roots nothing.
two_apps_reach_only_their_own(Module, Volume, _Stop) ->
    Data = grant(Module, Volume, data),
    {ok, <<"data">>, Top, _} = Module:root(Data),
    ok = made(Module, Top, <<"secret">>, Data),
    App = fun({Name, Signer}) ->
                  {ok, Args} = Module:subtree(args(Module, Volume, data), apps,
                                              app_grantee(Name, Signer)),
                  {ok, Fs} = Module:init(Args),
                  {ok, <<"data">>, Root, {?ERX_P9_QTDIR, _, RootPath}} = Module:root(Fs),
                  {Fs, Root, RootPath}
          end,
    Apps = [{<<"clock">>, ?SIGNER_A}, {<<"clock">>, ?SIGNER_B}, {<<"notes">>, ?SIGNER_A}],
    Note = fun({Name, Signer}) -> <<Name/binary, "-", Signer/binary>> end,
    Granted = [{Key, App(Key)} || Key <- Apps],
    lists:foreach(fun({{Name, Signer} = Key, {Fs, Root, RootPath}}) ->
                          RootPath = walked(Data, Top, [<<"apps">>, Name, Signer]),
                          [] = listed(Module, Root, Fs),
                          ok = made(Module, Root, Note(Key), Fs)
                  end, Granted),
    lists:foreach(fun({Key, {Fs, Root, _}}) ->
                          Own = Note(Key),
                          [Own] = listed(Module, Root, Fs),
                          [{error, enoent}] = lists:usort([Module:walk(Root, Name, Fs)
                                                          || Name <- [<<"secret">>, <<"apps">>, <<"clock">>, <<"notes">>
                                                                      | [Note(Other) || Other <- Apps, Other =/= Key]]]),
                          [{error, einval}] = lists:usort(escapes(Module, Root, Own, Fs))
                  end, Granted),
    {Again, AgainRoot, _} = App(hd(Apps)),
    {ok, _, {0, _, _}} = Module:walk(AgainRoot, Note(hd(Apps)), Again),
    DataArgs = args(Module, Volume, data),
    Bad = [<<>>, <<".">>, <<"..">>, <<"a/b">>, <<"../root">>, <<"a", 0, "b">>],
    Refused = [Module:subtree(DataArgs, apps, app_grantee(Name, ?SIGNER_A)) || Name <- Bad] ++
              [Module:subtree(DataArgs, apps, app_grantee(<<"clock">>, Signer)) || Signer <- Bad] ++
              [Module:subtree(DataArgs, apps, #{client => 5, principal => <<"clock">>}),
               Module:subtree(DataArgs, apps, #{client => 5, signer => ?SIGNER_A}),
               Module:subtree(DataArgs, apps, #{client => 5}),
               Module:subtree(args(Module, Volume, home), apps, app_grantee(<<"clock">>, ?SIGNER_A)),
               Module:subtree(args(Module, Volume, packages), apps,
                              app_grantee(<<"clock">>, ?SIGNER_A))],
    [{error, einval}] = lists:usort(Refused),
    ok.

%% A grant whose root names `..` anywhere, which no rule answers, is refused at its
%% start's root/1 (erx_f2fs_request:name/1), so no root climbs out of where its path
%% names, even to a directory the volume holds.
a_root_that_names_dot_dot_is_refused(Module, Volume, _Stop) ->
    [{error, einval}] = lists:usort([begin
                                         {ok, Fs} = Module:init({Volume, {Root, #{}}}),
                                         Module:root(Fs)
                                     end || Root <- [<<"/bt/..">>, <<"/packages/../bt">>, <<"/..">>,
                                                     <<"/packages/installed/../..">>, <<"/packages/./installed">>]]),
    ok.

%% A grant whose root the volume lacks fails its start at root/1 rather than fixing a
%% made-up root, and a grant of a volume that has ended answers eio.
a_grant_without_its_root_is_not_started(Module, Volume, Stop) ->
    Data = grant(Module, Volume, data),
    {ok, <<"data">>, Top, _} = Module:root(Data),
    {ok, Packages, _} = Module:walk(Top, <<"packages">>, Data),
    ok = Module:unlink(Packages, <<"installed">>, directory, Data),
    Installed = rooted(Module, Volume, packages, installed, <<"clock">>),
    {error, enoent} = Module:root(Installed),
    ok = Stop(),
    {error, eio} = Module:root(Data),
    ok.

%% Large directories made, listed a page of p9_io_max bytes at a time and emptied
%% through a grant of the data tree under the data facet row's limits
%% (config/manifest/development.txt, facet data): 2,001 files of short names, as the
%% fs bench's dir-lookup and dir-list cells fill, and 400 of 255-byte names, which
%% F2FS packs a few to a dentry block. The grant serves throughout, every name lists
%% once, and each emptied directory lists nothing and is removed. How many names a
%% client makes in one directory, and how long, must not end the grant that serves it.
a_large_directory_lists_and_empties_through_a_grant(Module, Volume, _Stop) ->
    {ok, Options} = erx_fs_grants:grant_options(#{max_request => ?ERX_FILES_MAX_FRAME_MIN,
                                                  in_flight => 16, max_heap_size => ?DATA_HEAP_WORDS}),
    Grant = started(erx_fs:start_link(Module, args(Module, Volume, data), rw, Options)),
    unlink(pid(Grant)),
    Monitor = monitor(process, pid(Grant)),
    try
        Short = [integer_to_binary(Index) || Index <- lists:seq(1, ?LARGE_ENTRIES)],
        Long = [iolist_to_binary(io_lib:format("~255..0w", [Index])) || Index <- lists:seq(1, 400)],
        ok = filled_listed_emptied(Grant, <<"short">>, Short),
        ok = filled_listed_emptied(Grant, <<"long">>, Long),
        true = erlang:garbage_collect(pid(Grant)),
        receive
            {'DOWN', Monitor, _, _, Reason} -> erlang:error({grant_ended, Reason})
        after 0 -> ok
        end
    after
        exit(pid(Grant), kill)
    end.

%%% The supervisor's start (docs/design-startup.md, "Starts and devices")

%% The supervisor's start returns within a second while the block service has not
%% answered for the data window, every declared data tree's mint named; the holder asks
%% for the window only after the start, and a service that answers none, the machine has
%% no data window, leaves the supervisor and its mints up with nothing to serve.
the_data_start_waits_on_no_device_test() ->
    with_silent_service(fun(Down, From) ->
        gen_server:reply(From, none),
        ?assertEqual(running, receive {'DOWN', Down, _, _, Why} -> {ended, Why} after 200 -> running end),
        ?assert(lists:all(fun is_process_alive/1, maps:values(persistent_term:get({erx, provides}))))
    end).

%% A block service that answers none at once, as for a medium it does not serve,
%% may end the volume before the mints start: every mint still starts, and the
%% supervisor and its mints stay up with nothing to serve.
a_data_start_answered_none_at_once_keeps_its_mints_test() ->
    persistent_term:put(erx_serves, [{<<"data">>, ?ERX_SERVICE_FILES}, {<<"packages">>, ?ERX_SERVICE_FILES}]),
    Service = spawn(fun Answer() ->
                        receive {'$gen_call', From, {window, data}} -> gen_server:reply(From, none) end,
                        Answer()
                    end),
    true = register(erx_blk_service, Service),
    Test = self(),
    Starter = spawn(fun() -> Test ! {started, erx_storage_data:start_link()}, receive stop -> ok end end),
    try
        {ok, Sup} = receive {started, Started} -> Started after 2000 -> error(no_start) end,
        Down = monitor(process, Sup),
        ?assertEqual(running, receive {'DOWN', Down, _, _, Why} -> {ended, Why} after 200 -> running end),
        ?assert(lists:all(fun is_process_alive/1, maps:values(persistent_term:get({erx, provides}))))
    after
        exit(Starter, kill),
        exit(Service, kill),
        persistent_term:erase(erx_serves),
        persistent_term:erase({erx, provides})
    end.

%% A window ask that answers an error, as the block service answers no_answer when the
%% device did not answer within its deadline, a failed read of the medium or no service,
%% is a failed mount: the holder ends, and with it the supervisor, whose domain's
%% restart is paced, so a silent device never leaves /data absent for a run.
a_failed_window_ask_ends_the_data_supervisor_test_() ->
    [{lists:flatten(io_lib:format("~0p", [Answer])),
      fun() -> with_silent_service(fun(Down, From) ->
                   gen_server:reply(From, Answer),
                   ?assertMatch({ended, _}, receive {'DOWN', Down, _, _, Why} -> {ended, Why} after 2000 -> running end)
               end) end}
     || Answer <- [{error, no_answer}, {error, {read, boot, eio}}, {error, no_service}]].

%% Runs Then(Down, From), Down the test's monitor of the supervisor, once
%% erx_storage_data's start, by a process standing for erx_storage_sup, has returned
%% within a second, with the data and packages trees declared, and the block service's
%% stand-in has taken the holder's ask for the data window, From, which it has not
%% answered.
with_silent_service(Then) ->
    Test = self(),
    persistent_term:put(erx_serves, [{<<"data">>, ?ERX_SERVICE_FILES}, {<<"packages">>, ?ERX_SERVICE_FILES}]),
    Service = spawn(fun() -> true = register(erx_blk_service, self()), Test ! registered, forward(Test) end),
    receive registered -> ok end,
    Starter = spawn(fun() -> Test ! {started, erx_storage_data:start_link()}, receive stop -> ok end end),
    try
        Sup = receive {started, {ok, Pid}} -> Pid after 1000 -> error(the_start_waited_on_the_device) end,
        Down = monitor(process, Sup),
        ?assertMatch(#{data := _, packages := _}, persistent_term:get({erx, provides})),
        From = receive {asked, Caller, {window, data}} -> Caller after 2000 -> error(no_window_asked) end,
        Then(Down, From)
    after
        exit(Starter, kill),
        exit(Service, kill),
        persistent_term:erase(erx_serves),
        persistent_term:erase({erx, provides})
    end.

%% A boot with no data window, as the block service decides once per boot, has
%% acknowledged no write to /data: the freeze answers ok, though the volume has ended.
a_freeze_with_no_data_window_answers_ok_test() ->
    with_window(none, fun() -> ?assertEqual(ok, erx_storage_data:freeze(ended(normal))) end).

%% A served data window whose volume ended, as one does on a failed write, answers eio:
%% writes it acknowledged may not be on the medium.
a_freeze_of_an_ended_volume_with_a_window_answers_eio_test() ->
    Window = spawn(fun() -> receive stop -> ok end end),
    try
        with_window({ok, Window},
                    fun() -> ?assertEqual({error, eio}, erx_storage_data:freeze(ended({write, eio}))) end)
    after
        exit(Window, kill)
    end.

%% Runs Then with a block service stand-in registered that answers every window ask Answer.
with_window(Answer, Then) ->
    Service = spawn(fun Serve() ->
                        receive {'$gen_call', From, {window, _Role}} -> gen_server:reply(From, Answer) end,
                        Serve()
                    end),
    true = register(erx_blk_service, Service),
    try Then() after ended_by_kill(Service) end.

%% Kills Pid and returns once it has ended, so its registered name is free again.
ended_by_kill(Pid) ->
    Down = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Down, process, Pid, _} -> ok end.

%% A process that has ended with Why.
ended(Why) ->
    {Pid, Down} = spawn_monitor(fun() -> exit(Why) end),
    receive {'DOWN', Down, process, Pid, _} -> Pid end.

%% The block service's stand-in: each call it takes, handed to Test to answer.
forward(Test) ->
    receive
        {'$gen_call', From, Request} -> Test ! {asked, From, Request}
    end,
    forward(Test).

%%% Helpers

grantee(User) -> #{client => 5, principal => User}.

%% Directory Name made at the grant's root, Names made in it, listed, removed, listed
%% again and the directory removed, all through Grant.
filled_listed_emptied(Grant, Name, Names) ->
    {ok, _} = call(Grant, {mkdir, place(Grant, []), Name, 8#755, false}),
    [begin
         {ok, Open, _} = call(Grant, {open, place(Grant, [Name, Entry]), rdwr, [create], 8#644}),
         ok = call(Grant, {close, Open})
     end || Entry <- Names],
    ?assertEqual(lists:sort(Names), grant_listed(Grant, Name)),
    [ok = call(Grant, {unlink, place(Grant, [Name]), Entry, false}) || Entry <- Names],
    ?assertEqual([], grant_listed(Grant, Name)),
    ok = call(Grant, {unlink, place(Grant, []), Name, true}).

%% Record's reply from Grant's owner, sent as a caller of the owner's own domain sends
%% it: bare and tagged with a reference of its own (abi/protocols/file.txt).
call({Owner, _No}, Record) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Record, Tag)),
    receive
        ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply;
        {'DOWN', _, process, _, Reason} -> erlang:error({grant_ended, Reason, Record})
    after 10000 ->
        erlang:error({no_reply, Record})
    end.

%% Where Names lead from Grant's root, as a record's place field names it, following a
%% last link.
place({_Owner, No}, Names) -> {grant, No, Names, follow}.

%% The names directory Dir lists through Grant, less `.` and `..`, sorted: opened, read
%% a page of p9_io_max bytes at a time to the end, and closed.
grant_listed(Grant, Dir) ->
    {ok, Open, _} = call(Grant, {open, place(Grant, [Dir]), read, [directory], 0}),
    Entries = grant_pages(Grant, Open, 0, []),
    ok = call(Grant, {close, Open}),
    lists:sort([Name || {_, _, _, Name} <- Entries, Name =/= <<".">>, Name =/= <<"..">>]).

grant_pages(Grant, Open, Offset, Seen) ->
    case call(Grant, {readdir, Open, Offset, ?ERX_P9_IO_MAX}) of
        {ok, []} -> lists:append(lists:reverse(Seen));
        {ok, Page} -> grant_pages(Grant, Open, element(2, lists:last(Page)), [Page | Seen])
    end.

%% The grantee of an app's data grant: the app's name and its signer as its mint names
%% them (docs/design-system.md, "Parameters the domain service computes at the mint").
app_grantee(Name, Signer) -> #{client => 5, principal => Name, signer => Signer}.

%% A grant of Tree as its mint starts one: the tree's arguments, with no row's tree.
grant(Module, Volume, Tree) ->
    {ok, Fs} = Module:init(args(Module, Volume, Tree)),
    Fs.

%% A grant of Tree rooted at Sub, as a facet row stating the tree Sub starts one for User.
rooted(Module, Volume, Tree, Sub, User) ->
    {ok, Args} = subtree(Module, Volume, Tree, Sub, User),
    {ok, Fs} = Module:init(Args),
    Fs.

subtree(Module, Volume, Tree, Sub, User) ->
    Module:subtree(args(Module, Volume, Tree), Sub, grantee(User)).

%% A file Name made in Dir, its handle clunked.
made(Module, Dir, Name, Fs) ->
    {ok, _, _, Handle} = Module:make(Dir, Name, ?RDWR, Fs),
    ok = Module:clunk(Handle, Fs).

%% The names Dir lists, less `.` and `..`, sorted.
listed(Module, Dir, Fs) ->
    {ok, Handle} = Module:open(Dir, 0, Fs),
    {ok, Entries} = Module:readdir(Handle, 0, 16, Fs),
    ok = Module:clunk(Handle, Fs),
    lists:sort([Name || {_, _, _, Name} <- Entries, Name =/= <<".">>, Name =/= <<"..">>]).

%% Every way out of Root through `.` or `..`, each of which must answer einval: a
%% walk, a make, a remove and a rename each way. Name names an entry of Root or none.
escapes(Module, Root, Name, Fs) ->
    [Module:walk(Root, <<"..">>, Fs),
     Module:make(Root, <<"..">>, ?DIRECTORY, Fs),
     Module:make(Root, <<"..">>, ?RDWR, Fs),
     Module:unlink(Root, <<"..">>, directory, Fs),
     Module:unlink(Root, <<".">>, directory, Fs),
     Module:rename(Root, <<"..">>, Root, <<"moved">>, Fs),
     Module:rename(Root, Name, Root, <<"..">>, Fs)].

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.
