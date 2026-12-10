%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the media tree (docs/design-drives.md, "The media tree"): its status
%% text, its refusals, its qids and its files, read through a grant of the tree over
%% drive 0, whose facet answers a fake window proxy (erx_media_volume_tests) over a
%% medium held as one binary. ERX_FAT_IMAGES: fat16.img and fat32.img, fsimg's
%% (test/fixtures/fat_volumes.rb).

-module(erx_media_tree_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

%% The stand-in for erx_media_sup, under which the drive processes start.
-export([init/1]).
%% A grant of the tree over a medium, and its requests, for erx_media_recovery_tests.
-export([start/1, stop/1, getattr/2, opened/4, contents/2]).

-import(erx_media_volume_tests, [image/1, mbr/2, sectors/1, facet/1, fat32_long_named/3, long_name/1]).
-import(erx_media_volume_write_tests, [extracted/1]).
-import(erx_ram_window, [proxy/2, ram/2, ram_final/1]).

-define(START, 2048).
-define(NODE_BITS, 40).
%% A grant's reply bound: the host may be starved of CPU for seconds, so only a grant
%% that is alive and silent reaches it.
-define(REPLY_BOUND, 30000).

-doc false.
init(stand_in) ->
    {ok, {#{strategy => one_for_one, intensity => 0, period => 1}, []}}.

%% Fixtures --------------------------------------------------------------

%% The tree over drive 0, whose medium Medium a fake proxy serves, and a grant of it. The
%% registry holds drive 0 as a stand-in facet that answers the proxy, and erx_media_sup
%% is a stand-in supervisor with no child. The grant is rw, as the manifest grants root's
%% session its media, so every refusal is the tree's own.
start(Medium) ->
    start_proxy(proxy(Medium, ok)).

%% The same over the window proxy Proxy, which a test made.
start_proxy(Proxy) ->
    ok = erx_media_volume:new_mounts(),
    {ok, Sup} = supervisor:start_link({local, erx_media_sup}, ?MODULE, stand_in),
    Facet = spawn_link(fun() -> facet(Proxy) end),
    ok = erx_facets:install(#{{drive, 0} => {?ERX_SERVICE_DRIVE, Facet}}),
    Grant = attached(),
    [unlink(Pid) || Pid <- [Sup, Proxy, Facet]],
    #{grant => Grant, proxy => Proxy, ended => [pid(Grant), Sup, Facet, Proxy]}.

%% A grant of the tree, not linked to the test.
attached() ->
    Grant = started(erx_fs:start_link(erx_media_tree, media, rw)),
    unlink(pid(Grant)),
    Grant.

stop(#{ended := Pids}) ->
    lists:foreach(fun kill_and_wait/1, Pids).

kill_and_wait(Pid) ->
    Monitor = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Monitor, process, Pid, _} -> ok end.

%% Record's reply within the reply bound, or the case fails with the record.
call(Grant, Record) ->
    case reply_within(send(Grant, Record), ?REPLY_BOUND) of
        none -> erlang:error({no_reply, Record});
        Reply -> Reply
    end.

%% Sends Record, a file record without its tag, as a caller of the owner's own domain
%% sends it, bare and tagged with a reference of its own (abi/protocols/file.txt); the
%% tag, for a reply the test collects later.
send({Owner, _No}, Record) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Record, Tag)),
    Tag.

reply_within(Tag, Timeout) ->
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after Timeout -> none end.

%% Where Names lead from the grant's root, as a record's place field names it.
place(Grant, Names) -> place(Grant, Names, follow).

%% The place Names on the grant, its last link followed or not as Link says.
place({_Owner, No}, Names, Link) -> {grant, No, Names, Link}.

%% The answer to an open of Path for Access with Flags: {ok, Open}, its qids dropped, or
%% a refusal.
opened(Grant, Path, Access, Flags) ->
    case call(Grant, {open, place(Grant, Path), Access, Flags, 8#644}) of
        {ok, Open, _Qids} -> {ok, Open};
        Refused -> Refused
    end.

%% The open Open of the node at Path, holding it without access as a walk held it.
held(Grant, Path) ->
    {ok, Open} = opened(Grant, Path, none, []),
    Open.

%% The names of the directory at Path.
names(Grant, Path) ->
    [Name || {_Qid, _Offset, _Type, Name} <- entries(Grant, Path)].

entries(Grant, Path) ->
    {ok, Dir} = opened(Grant, Path, read, [directory]),
    Entries = lists:append(pages(Grant, Dir, 0)),
    ok = call(Grant, {close, Dir}),
    Entries.

%% The pages of the listing of the open directory Dir from Offset on, each readdir's
%% answer to a count of 64 KiB, until one answers none.
pages(Grant, Dir, Offset) ->
    case call(Grant, {readdir, Dir, Offset, 65536}) of
        {ok, []} -> [];
        {ok, Page} -> {_Qid, Next, _Type, _Name} = lists:last(Page), [Page | pages(Grant, Dir, Next)]
    end.

%% The file at Path's first 64 KiB.
contents(Grant, Path) ->
    {ok, Open} = opened(Grant, Path, read, []),
    Read = call(Grant, {read, Open, 0, 65536}),
    ok = call(Grant, {close, Open}),
    Read.

%% The attributes of the node at Path, or the walk's or the getattr's refusal.
getattr(Grant, Path) ->
    call(Grant, {getattr, place(Grant, Path)}).

%% The inode number, a qid path, of the node at Path.
ino(Grant, Path) ->
    {ok, #{qid := {_, _, Ino}}} = getattr(Grant, Path),
    Ino.

mount_number(Ino) -> Ino bsr ?NODE_BITS.

%% Once drive 0's process holds no medium, its proxy's end taken: polled every 20 ms,
%% at most 250 times.
held_none() -> held_none(250).

held_none(0) ->
    timeout;
held_none(Rounds) ->
    [Drive] = [Pid || {{drive, 0}, Pid, _, _} <- supervisor:which_children(erx_media_sup)],
    case sys:get_state(Drive) of
        #{medium := none} -> ok;
        #{} -> timer:sleep(20), held_none(Rounds - 1)
    end.

two_volumes() ->
    [Fat16, Fat32] = [image("fat16.img"), image("fat32.img")],
    Second = ?START + sectors(Fat16),
    mbr([{16#0e, ?START, sectors(Fat16)}, {16#0c, Second, sectors(Fat32)}], [{?START, Fat16}, {Second, Fat32}]).

%% Cases -----------------------------------------------------------------

%% The tree's name is `media`, the name every mount of the media facet asks.
the_tree_is_named_media_test() ->
    ?assertMatch({ok, <<"media">>, root, _}, erx_media_tree:root(media)).

%% A value a medium supplies reaches status through the field escape: a backslash, a
%% tab and a CP437 byte in a label stay on the label's one line.
status_escapes_what_the_medium_supplies_test() ->
    Label = <<"A\\B\tC", 16#82>>,
    Table = {mbr, [{#{number => 1, length => 100}, self()}, {#{number => 2, length => 0}, extended}], 0},
    Outcome = fun(_Pid) -> #{format => fat, fat => 16, label => Label, serial => 16#1234, mount => rw} end,
    Text = erx_media_tree:status({ok, #{sectors => 4096}}, Table, Outcome),
    Lines = [binary:split(Line, <<"\t">>) || Line <- binary:split(Text, <<"\n">>, [global, trim])],
    ?assertEqual([[<<"medium">>, <<"ready">>], [<<"transport">>, <<"unknown">>], [<<"sectors">>, <<"4096">>],
                  [<<"flush">>, <<"unknown">>], [<<"table">>, <<"mbr">>], [<<"s1">>, <<"fat">>],
                  [<<"s1_mount">>, <<"rw">>], [<<"s1_sectors">>, <<"100">>], [<<"s1_fat">>, <<"16">>],
                  [<<"s1_label">>, <<"A\\\\B\\tC\\x82">>], [<<"s1_serial">>, <<"4660">>],
                  [<<"s2">>, <<"extended">>], [<<"s2_mount">>, <<"none extended">>], [<<"unserved">>, <<"0">>]],
                 Lines),
    ?assertEqual(<<"medium\tnone\n">>, erx_media_tree:status(none, none, Outcome)).

%% A read-only volume shows `ro` and, on a line of its own, the reason the writable rule
%% gave, the same line erx_media_volume:ro_reason/1 makes for the mount's log line.
status_names_why_a_volume_is_read_only_test() ->
    Table = {none, [{#{number => 1, length => 100}, self()}], 0},
    Outcome = fun(_Pid) -> #{format => fat, fat => 32, mount => {ro, {also, 'hfs+'}}} end,
    Lines = binary:split(erx_media_tree:status({ok, #{sectors => 100}}, Table, Outcome), <<"\n">>, [global, trim]),
    ?assertEqual([<<"s1\tfat">>, <<"s1_mount\tro">>, <<"s1_ro_reason\ta hfs+ signature is also on the volume">>,
                  <<"s1_sectors\t100">>, <<"s1_fat\t32">>],
                 lists:sublist(Lines, 6, 5)).

%% A rename between two volumes answers exdev from the two nodes alone: neither
%% volume's process is asked.
exdev_is_decided_before_any_volume_is_asked_test() ->
    Asked = fun() -> receive Message -> exit({asked, Message}) end end,
    [One, Two] = [spawn(Asked), spawn(Asked)],
    Node = fun(Pid) -> {volume, Pid, dir, 1} end,
    ?assertEqual({error, exdev}, erx_media_tree:rename(Node(One), <<"a">>, Node(Two), <<"b">>, media)),
    ?assertEqual({error, eacces}, erx_media_tree:rename(Node(One), <<"a">>, {drive, 0}, <<"b">>, media)),
    ?assertEqual([true, true], [is_process_alive(Pid) || Pid <- [One, Two]]),
    [exit(Pid, kill) || Pid <- [One, Two]].

%% The tree's own entries take no change (eacces), and ctl takes eject alone, which
%% finds no mounted medium on a drive the registry does not hold.
the_tree_refuses_every_change_test() ->
    Tree = [root, {drive, 0}],
    [?assertEqual({error, eacces}, erx_media_tree:make(Dir, <<"x">>, dir, media)) || Dir <- Tree],
    [?assertEqual({error, eacces}, erx_media_tree:unlink(Dir, <<"x">>, file, media)) || Dir <- Tree],
    ?assertEqual({error, eacces}, erx_media_tree:rename(root, <<"a">>, root, <<"b">>, media)),
    ?assertEqual({error, eacces}, erx_media_tree:open({status, 0}, ?ERX_P9_O_WRONLY, media)),
    ?assertEqual({error, eacces}, erx_media_tree:open({drive, 0}, ?ERX_P9_O_RDWR, media)),
    ?assertEqual({error, eacces}, erx_media_tree:write({text, <<>>}, 0, <<"x">>, media)),
    ?assertEqual({error, enxio}, erx_media_tree:write({ctl, 9}, 0, <<"eject">>, media)),
    ?assertEqual({error, enxio}, erx_media_tree:write({ctl, 9}, 0, <<"eject\n">>, media)),
    [?assertEqual({error, einval}, erx_media_tree:write({ctl, 0}, 0, Command, media))
     || Command <- [<<"eject\n\n">>, <<"EJECT">>, <<" eject">>, <<>>]],
    [?assertEqual({error, eacces}, erx_media_tree:setattr(Target, #{size => 0}, media))
     || Target <- [{node, {drive, 0}}, {node, root}, {open, {text, <<>>}}]].

%% ctl is reached as prim_file writes a file, by a create of the existing name: eject
%% finishes the drive's medium, after which the drive's directory lists status and ctl
%% alone, status shows the medium idle as ejected, and a second eject finds no mounted
%% medium; anything else answers einval, and a create of any other name is refused.
ctl_takes_a_command_through_a_create_test() ->
    #{grant := Grant} = Tree = start(image("fat16.img")),
    try
        {ok, Ctl} = opened(Grant, [<<"disk0">>, <<"ctl">>], write, [create, trunc]),
        ?assertEqual({error, einval}, call(Grant, {write, Ctl, 0, <<"format\n">>})),
        ?assertMatch({ok, 6, _}, call(Grant, {write, Ctl, 0, <<"eject\n">>})),
        ?assertEqual([<<"status">>, <<"ctl">>], names(Grant, [<<"disk0">>])),
        {ok, Status} = contents(Grant, [<<"disk0">>, <<"status">>]),
        ?assertMatch([<<"medium\tidle ejected">> | _], binary:split(Status, <<"\n">>, [global])),
        ?assertEqual({error, enxio}, call(Grant, {write, Ctl, 0, <<"eject\n">>})),
        ok = call(Grant, {close, Ctl}),
        ?assertEqual({error, eacces}, opened(Grant, [<<"disk0">>, <<"new">>], write, [create]))
    after
        stop(Tree)
    end.

%% The tree's own nodes take the fixed paths of mount number 0; a volume's root is
%% path 0 of its own mount, and its files paths of that mount.
the_tree_s_own_qids_are_fixed_test() ->
    Qid = fun(Node) -> {ok, #{qid := Q}} = erx_media_tree:getattr(Node, media), Q end,
    ?assertEqual([{?ERX_P9_QTDIR, 0, 0}, {?ERX_P9_QTDIR, 0, 1}, {0, 0, 2}, {0, 0, 3}, {?ERX_P9_QTDIR, 0, 5},
                  {0, 0, 14}],
                 [Qid(Node) || Node <- [root, {drive, 0}, {status, 0}, {ctl, 0}, {drive, 1}, {status, 3}]]).

%% Two volumes and two mounts of one medium are distinct sets of files: their roots
%% and their files carry distinct mount numbers, never 0.
two_mounts_are_distinct_test() ->
    #{grant := Grant} = Tree = start(two_volumes()),
    try
        Roots = [ino(Grant, [<<"disk0">>, Volume]) || Volume <- [<<"s1">>, <<"s2">>]],
        Files = [ino(Grant, [<<"disk0">>, Volume, <<"hello.txt">>]) || Volume <- [<<"s1">>, <<"s2">>]],
        [One, Two] = [mount_number(Ino) || Ino <- Roots],
        ?assert(One > 0 andalso Two > 0 andalso One =/= Two),
        ?assertEqual([0, 0], [Ino band (1 bsl ?NODE_BITS - 1) || Ino <- Roots]),
        ?assertEqual([One, Two], [mount_number(Ino) || Ino <- Files]),
        ?assertEqual(Roots, [Ino || {{_, _, Ino}, _, _, Name} <- entries(Grant, [<<"disk0">>]),
                                    lists:member(Name, [<<"s1">>, <<"s2">>])]),
        %% The same medium inserted again is another mount.
        kill_and_wait(maps:get(proxy, Tree)),
        ok = held_none(),
        Again = proxy(two_volumes(), ok),
        unlink(Again),
        Facet = spawn(fun() -> facet(Again) end),
        ok = erx_facets:install(#{{drive, 0} => {?ERX_SERVICE_DRIVE, Facet}}),
        Remounted = ino(Grant, [<<"disk0">>, <<"s1">>, <<"hello.txt">>]),
        ?assert(mount_number(Remounted) > max(One, Two)),
        [kill_and_wait(Pid) || Pid <- [Facet, Again]]
    after
        stop(Tree)
    end.

%% Through the grant: the root lists disk0, disk0 lists every volume of its table by
%% its root's inode number, one that mounted no files answering eio at its walk, and a
%% volume's directories and files read as fsimg wrote them.
list_and_read_through_the_tree_test() ->
    Fat16 = image("fat16.img"),
    Unknown = 64,
    Second = ?START + sectors(Fat16),
    #{grant := Grant} = Tree = start(mbr([{16#0e, ?START, sectors(Fat16)}, {16#0c, Second, Unknown}],
                                         [{?START, Fat16}, {Second, <<0:(Unknown * 512)/unit:8>>}])),
    try
        ?assertEqual([<<"raw">>, <<"disk0">>], names(Grant, [])),
        Listed = entries(Grant, [<<"disk0">>]),
        ?assertEqual([<<"status">>, <<"ctl">>, <<"s1">>, <<"s2">>], [Name || {_, _, _, Name} <- Listed]),
        {{_, _, S1Ino}, _, _, <<"s1">>} = lists:keyfind(<<"s1">>, 4, Listed),
        ?assertEqual([1, S1Ino], [ino(Grant, Path) || Path <- [[<<"disk0">>], [<<"disk0">>, <<"s1">>]]]),
        ?assertMatch({walked, place, 1, eio, _}, getattr(Grant, [<<"disk0">>, <<"s2">>])),
        ?assertEqual(lists:sort([<<"hello.txt">>, <<"empty">>, <<"sub">>]), lists:sort(names(Grant, [<<"disk0">>, <<"s1">>]))),
        ?assertEqual({ok, <<"hello, stick\n">>}, contents(Grant, [<<"disk0">>, <<"s1">>, <<"hello.txt">>])),
        ?assertEqual({ok, <<"deep\n">>}, contents(Grant, [<<"disk0">>, <<"s1">>, <<"sub">>, <<"Deeper">>, <<"x.TXT">>])),
        {ok, Status} = contents(Grant, [<<"disk0">>, <<"status">>]),
        ?assertMatch({_, _}, binary:match(Status, <<"s2_mount\tnone unknown\n">>))
    after
        stop(Tree)
    end.

%% A directory of 2,000 names of 255 characters, 21 slots each and 1.3 MiB of
%% directory, is listed through a grant a page of at most media_list_entries names at
%% a time, each name once and in the directory's order, by a volume that lives under
%% its memory bound throughout: its last name walks afterwards. A listing held whole,
%% in the volume and again in the tree's handle, ends the volume
%% (docs/design-storage.md, "Listing").
a_directory_of_2000_long_names_is_listed_a_page_at_a_time_test_() ->
    {timeout, 300,
     fun() ->
             #{grant := Grant} = Tree = start(fat32_long_named(80_000, 1, 2_000)),
             try
                 {ok, Dir} = opened(Grant, [<<"disk0">>, <<"s1">>], read, [directory]),
                 Pages = pages(Grant, Dir, 0),
                 ?assertEqual([], [length(Page) || Page <- Pages, length(Page) > ?ERX_MEDIA_LIST_ENTRIES]),
                 ?assertEqual([long_name(N) || N <- lists:seq(0, 1_999)],
                              [Name || {_Qid, _Offset, _Type, Name} <- lists:append(Pages)]),
                 ?assertMatch({ok, _}, getattr(Grant, [<<"disk0">>, <<"s1">>, long_name(1_999)]))
             after
                 stop(Tree)
             end
     end}.

%% An open directory's handle keeps the end its first readdir found: a name made after
%% it lies past that end, so a readdir from the old end lists nothing, and a readdir at
%% offset 0, a rewinddir, finds the end afresh and lists the new name, as POSIX has
%% rewinddir see the directory as it is then (docs/design-storage.md, "Listing").
a_rewound_listing_sees_a_name_made_after_its_end_was_found_test() ->
    #{grant := Grant} = Tree = start_proxy(ram(image("fat16.img"), infinity)),
    S1 = [<<"disk0">>, <<"s1">>],
    try
        {ok, Dir} = opened(Grant, S1, read, [directory]),
        Before = lists:append(pages(Grant, Dir, 0)),
        {_Qid, End, _Type, _Name} = lists:last(Before),
        {ok, Made} = opened(Grant, S1 ++ [<<"made later">>], write, [create]),
        ok = call(Grant, {close, Made}),
        ?assertEqual({ok, []}, call(Grant, {readdir, Dir, End, 65536})),
        Rewound = [Name || {_, _, _, Name} <- lists:append(pages(Grant, Dir, 0))],
        ?assertEqual([Name || {_, _, _, Name} <- Before] ++ [<<"made later">>], Rewound)
    after
        stop(Tree)
    end.

%% No node the tree presents is a link: every attribute is a directory's or a regular
%% file's, every listed entry a directory or a regular file, and no qid a symlink's.
no_node_is_a_link_test() ->
    #{grant := _} = Tree = start(image("fat16.img")),
    try
        {ok, <<"media">>, Root, _} = erx_media_tree:root(media),
        Kinds = lists:usort(kinds(Root)),
        ?assertEqual([{?ERX_P9_S_IFDIR, ?ERX_P9_DT_DIR}, {?ERX_P9_S_IFREG, ?ERX_P9_DT_REG}], Kinds)
    after
        stop(Tree)
    end.

%% The mode's type and the listing's type of every node under Dir, Dir itself
%% included as a directory.
kinds(Dir) ->
    {ok, #{mode := Mode, qid := {Type, _, _}}} = erx_media_tree:getattr(Dir, media),
    0 = Type band ?ERX_P9_QTSYMLINK,
    {ok, Listing} = erx_media_tree:open(Dir, 0, media),
    {ok, Entries} = erx_media_tree:readdir(Listing, 0, 4096, media),
    [{Mode band ?ERX_P9_S_IFMT, ?ERX_P9_DT_DIR}
     | lists:append([child(Dir, Name, DirentType) || {_Qid, _Offset, DirentType, Name} <- Entries])].

child(Dir, Name, DirentType) ->
    case erx_media_tree:walk(Dir, Name, media) of
        {ok, Node, {_, _, _}} when DirentType =:= ?ERX_P9_DT_DIR ->
            kinds(Node);
        {ok, Node, {Type, _, _}} ->
            0 = Type band ?ERX_P9_QTSYMLINK,
            {ok, #{mode := Mode}} = erx_media_tree:getattr(Node, media),
            [{Mode band ?ERX_P9_S_IFMT, DirentType}]
    end.

%% A stick removed while a read waits on it answers that read eio, not a hang, and
%% every request on its nodes from then on eio at once.
a_removed_stick_answers_eio_test() ->
    #{grant := Grant, proxy := Proxy} = Tree = start(image("fat16.img")),
    try
        {ok, File} = opened(Grant, [<<"disk0">>, <<"s1">>, <<"sub">>, <<"Long File Name.dat">>], read, []),
        Volume = held(Grant, [<<"disk0">>, <<"s1">>]),
        ok = erx_ram_window:fault(Proxy, {read, silent}),
        Tag = send(Grant, {read, File, 0, 4096}),
        ?assertEqual(none, reply_within(Tag, 200)),
        exit(Proxy, kill),
        ?assertEqual({error, eio}, reply_within(Tag, ?REPLY_BOUND)),
        ?assertEqual({error, eio}, call(Grant, {read, File, 0, 4096})),
        ?assertEqual({error, eio}, call(Grant, {getattr, {open, Volume, [<<"hello.txt">>], follow}})),
        ?assertEqual({error, eio}, call(Grant, {getattr, {open, Volume, [], follow}}))
    after
        stop(Tree)
    end.

%% Writing -----------------------------------------------------------------

-define(SET0, (maps:from_keys([valid, mode, uid, gid, size, atime_sec, atime_nsec, mtime_sec, mtime_nsec], 0))).

%% A session that copies a file in, appends, truncates, makes a directory, moves the
%% file into it, removes a file and an empty directory leaves an image fsimg verifies
%% and extracts as the tree before with the moved file added.
a_session_writes_a_volume_test_() ->
    [{Name, {timeout, 300, fun() -> session(Name) end}} || Name <- ["fat16.img", "fat32.img"]].

session(Name) ->
    Base = image(Name),
    Proxy = ram(Base, infinity),
    #{grant := Grant} = Tree = start_proxy(Proxy),
    try
        Copied = << <<(I rem 251)>> || I <- lists:seq(1, 20000) >>,
        Volume = held(Grant, [<<"disk0">>, <<"s1">>]),
        In = fun(Names) -> {open, Volume, Names, follow} end,
        Before = table_size(),
        {ok, Copy, _} = call(Grant, {open, In([<<"copy.txt">>]), write, [create], 8#644}),
        ?assertEqual({ok, 20000, 0}, call(Grant, {write, Copy, 0, Copied})),
        ok = call(Grant, {close, Copy}),
        {ok, Append, _} = call(Grant, {open, In([<<"copy.txt">>]), write, [append], 0}),
        ?assertEqual({ok, 5, 20000}, call(Grant, {write, Append, 0, <<"tail\n">>})),
        ok = call(Grant, {close, Append}),
        ?assertMatch({ok, #{size := 20005}}, call(Grant, {getattr, In([<<"copy.txt">>])})),
        ok = call(Grant, {setattr, In([<<"copy.txt">>]), #{size => 12000}}),
        {ok, _} = call(Grant, {mkdir, In([]), <<"New Dir">>, 8#755, false}),
        {ok, _} = call(Grant, {mkdir, In([]), <<"Kept">>, 8#755, false}),
        {ok, NewDir, _} = call(Grant, {open, In([<<"New Dir">>]), none, [], 0}),
        ok = call(Grant, {rename, In([]), <<"copy.txt">>, {open, NewDir, [], follow}, <<"moved.txt">>}),
        {ok, Gone, _} = call(Grant, {open, In([<<"gone.txt">>]), write, [create], 8#644}),
        ok = call(Grant, {close, Gone}),
        ok = call(Grant, {unlink, In([]), <<"gone.txt">>, false}),
        {ok, _} = call(Grant, {mkdir, In([]), <<"empty dir">>, 8#755, false}),
        ok = call(Grant, {unlink, In([]), <<"empty dir">>, true}),
        Moved = binary:part(Copied, 0, 12000),
        ?assertEqual({ok, Moved}, read_all(Grant, [<<"disk0">>, <<"s1">>, <<"New Dir">>, <<"moved.txt">>])),
        ?assertEqual({error, enoent}, call(Grant, {getattr, In([<<"copy.txt">>])})),
        %% Every node an open, create or mkdir reached is let go once no open holds it.
        ok = call(Grant, {close, NewDir}),
        ?assertEqual(Before, table_size()),
        ok = call(Grant, {close, Volume}),
        finish_volume(),
        {Medium, _, _} = ram_final(Proxy),
        ?assertMatch({0, _}, erx_fat_alloc_tests:verify(Medium)),
        ?assertEqual(lists:sort([{<<"New Dir/moved.txt">>, Moved} | extracted(Base)]), extracted(Medium))
    after
        stop(Tree)
    end.

%% A user's rc lines over a volume, as a client sends them: a file written and appended
%% to, a directory made, a walk to the target that stops short, then the file moved into the
%% directory under its own name by one rename record, as erx_file_remote:rename/3 sends it.
a_file_moves_into_a_new_directory_test_() ->
    {timeout, 120, fun moves_into_a_new_directory/0}.

moves_into_a_new_directory() ->
    #{grant := Grant} = Tree = start_proxy(ram(image("fat16.img"), infinity)),
    S1 = [<<"disk0">>, <<"s1">>],
    try
        {ok, Made} = opened(Grant, S1 ++ [<<"made.txt">>], write, [create, trunc]),
        {ok, 6, 0} = call(Grant, {write, Made, 0, <<"hello\n">>}),
        ok = call(Grant, {close, Made}),
        {ok, Again} = opened(Grant, S1 ++ [<<"made.txt">>], write, [append]),
        {ok, 6, 6} = call(Grant, {write, Again, 0, <<"again\n">>}),
        ok = call(Grant, {close, Again}),
        {ok, _} = call(Grant, {mkdir, place(Grant, S1), <<"docs">>, 8#755, false}),
        ?assertMatch({walked, place, 3, enoent, _}, getattr(Grant, S1 ++ [<<"docs">>, <<"made.txt">>])),
        ok = call(Grant, {rename, place(Grant, S1), <<"made.txt">>, place(Grant, S1 ++ [<<"docs">>]), <<"made.txt">>}),
        ?assertEqual({ok, <<"hello\nagain\n">>}, read_all(Grant, S1 ++ [<<"docs">>, <<"made.txt">>])),
        ?assertMatch({walked, place, 2, enoent, _}, getattr(Grant, S1 ++ [<<"made.txt">>]))
    after
        stop(Tree)
    end.

%% Opens: an open of three names with no access, which holds the node it reached and
%% not the directory of its entry, whose walk ends with its step, two opens of one node and a second grant's opens each
%% leave the volume's table as it was once they are closed or their grant ends, and a
%% removed file stays readable through an open that still holds it.
opens_leave_the_table_as_they_found_it_test() ->
    Base = image("fat16.img"),
    #{grant := Grant} = Tree = start_proxy(ram(Base, infinity)),
    S1 = [<<"disk0">>, <<"s1">>],
    try
        Volume = held(Grant, S1),
        Before = table_size(),
        Deep = held(Grant, S1 ++ [<<"sub">>, <<"Deeper">>, <<"x.TXT">>]),
        ?assertEqual(Before + 1, table_size()),
        ok = call(Grant, {close, Deep}),
        ?assertEqual(Before, table_size()),
        %% The same node opened twice holds one entry until the last close.
        [One, Two] = [held(Grant, S1 ++ [<<"hello.txt">>]) || _ <- [1, 2]],
        ?assertEqual(Before + 1, table_size()),
        ok = call(Grant, {close, One}),
        ?assertEqual(Before + 1, table_size()),
        ok = call(Grant, {close, Two}),
        ?assertEqual(Before, table_size()),
        %% A removed file read through the open that alone still holds it.
        {ok, Reader} = opened(Grant, S1 ++ [<<"hello.txt">>], read, []),
        ok = call(Grant, {unlink, {open, Volume, [], follow}, <<"hello.txt">>, false}),
        ?assertEqual({ok, <<"hello, stick\n">>}, call(Grant, {read, Reader, 0, 4096})),
        ok = call(Grant, {close, Reader}),
        ?assertEqual(Before, table_size()),
        %% Another grant's close leaves this grant's node, and its end lets go of its own.
        Other = attached(),
        Empty = held(Grant, S1 ++ [<<"empty">>]),
        OtherEmpty = held(Other, S1 ++ [<<"empty">>]),
        _OtherSub = held(Other, S1 ++ [<<"sub">>]),
        ok = call(Other, {close, OtherEmpty}),
        ?assertMatch({ok, #{size := 0}}, call(Grant, {getattr, {open, Empty, [], follow}})),
        ?assertEqual(Before + 2, table_size()),
        kill_and_wait(pid(Other)),
        ?assertEqual(Before + 1, table_size()),
        ok = call(Grant, {close, Empty}),
        ?assertEqual(Before, table_size())
    after
        stop(Tree)
    end.

%% An open's access bounds it: one opened for reading neither writes nor truncates,
%% one opened for writing does not read.
an_open_does_only_what_its_access_allows_test() ->
    #{grant := Grant} = Tree = start_proxy(ram(image("fat16.img"), infinity)),
    Hello = [<<"disk0">>, <<"s1">>, <<"hello.txt">>],
    try
        {ok, Reader} = opened(Grant, Hello, read, []),
        ?assertEqual({error, ebadf}, call(Grant, {write, Reader, 0, <<"x">>})),
        ?assertEqual({error, einval}, call(Grant, {setattr, {open, Reader, [], follow}, #{size => 0}})),
        ok = call(Grant, {close, Reader}),
        {ok, Writer} = opened(Grant, Hello, write, []),
        ?assertEqual({error, ebadf}, call(Grant, {read, Writer, 0, 16})),
        ok = call(Grant, {close, Writer}),
        ?assertEqual({ok, <<"hello, stick\n">>}, contents(Grant, Hello))
    after
        stop(Tree)
    end.

%% remove takes a name away only while it names the fid's node: after a rename and a
%% new file of the old name, a remove of the old node answers enoent and both stay.
remove_takes_only_the_node_its_fid_names_test() ->
    #{grant := Grant} = Tree = start_proxy(ram(image("fat16.img"), infinity)),
    try
        {ok, <<"media">>, Root, _} = erx_media_tree:root(media),
        {ok, Drive, _} = erx_media_tree:walk(Root, <<"disk0">>, media),
        {ok, Volume, _} = erx_media_tree:walk(Drive, <<"s1">>, media),
        {ok, Old, _} = erx_media_tree:walk(Volume, <<"hello.txt">>, media),
        ok = erx_media_tree:rename(Volume, <<"hello.txt">>, Volume, <<"moved.txt">>, media),
        {ok, _, _, _} = erx_media_tree:make(Volume, <<"hello.txt">>, {file, 8#644, ?ERX_P9_O_WRONLY}, media),
        ?assertEqual({error, enoent}, erx_media_tree:unlink(Volume, <<"hello.txt">>, {node, Old}, media)),
        ?assertMatch({ok, _, _}, erx_media_tree:walk(Volume, <<"hello.txt">>, media)),
        ok = erx_media_tree:unlink(Volume, <<"moved.txt">>, {node, Old}, media),
        ?assertEqual({error, enoent}, erx_media_tree:walk(Volume, <<"moved.txt">>, media)),
        ?assertMatch({ok, _}, getattr(Grant, [<<"disk0">>]))
    after
        stop(Tree)
    end.

%% A remove and a rename_open through an open with no access act on the name it was
%% walked to while no open holds the directory it was walked in, as each record's step
%% walks nothing but the open's own node (docs/design-file-requests.md, "The file
%% record"): the directory is a node of the table only while a step or an open holds it.
an_open_with_no_access_removes_and_renames_in_an_unheld_directory_test() ->
    #{grant := Grant} = Tree = start_proxy(ram(image("fat16.img"), infinity)),
    D = [<<"disk0">>, <<"s1">>, <<"d">>],
    try
        {ok, _} = call(Grant, {mkdir, place(Grant, [<<"disk0">>, <<"s1">>]), <<"d">>, 8#755, false}),
        [ok = call(Grant, {close, element(2, opened(Grant, D ++ [Name], write, [create]))})
         || Name <- [<<"f">>, <<"g">>]],
        F = held(Grant, D ++ [<<"f">>]),
        G = held(Grant, D ++ [<<"g">>]),
        ?assertEqual(ok, call(Grant, {remove, F})),
        ?assertEqual(ok, call(Grant, {rename_open, G, place(Grant, D), <<"h">>})),
        ?assertEqual([<<"h">>], names(Grant, D) -- [<<".">>, <<"..">>])
    after
        stop(Tree)
    end.

%% A volume mounted read-only refuses every change with erofs, an open for writing among
%% them, and its status says why.
a_read_only_volume_refuses_every_change_test() ->
    #{grant := Grant} = Tree = start_proxy(proxy(image("fat16.img"), {error, enotsup})),
    S1 = [<<"disk0">>, <<"s1">>],
    Hello = S1 ++ [<<"hello.txt">>],
    try
        ?assertEqual({error, erofs}, opened(Grant, S1 ++ [<<"n.txt">>], write, [create])),
        ?assertEqual({error, erofs}, call(Grant, {mkdir, place(Grant, S1), <<"d">>, 8#755, false})),
        ?assertEqual({error, erofs}, call(Grant, {unlink, place(Grant, S1), <<"hello.txt">>, false})),
        ?assertEqual({error, erofs}, call(Grant, {rename, place(Grant, S1), <<"hello.txt">>, place(Grant, S1), <<"h.txt">>})),
        ?assertEqual({error, erofs}, call(Grant, {setattr, place(Grant, Hello), #{size => 0}})),
        ?assertEqual({error, erofs}, opened(Grant, Hello, write, [])),
        ?assertEqual({ok, <<"hello, stick\n">>}, contents(Grant, Hello)),
        {ok, Status} = contents(Grant, [<<"disk0">>, <<"status">>]),
        ?assertMatch({_, _}, binary:match(Status, <<"s1_mount\tro\ns1_ro_reason\tthe medium cannot flush\n">>))
    after
        stop(Tree)
    end.

%% The changes the grant decoded (erx_fs:changes()) as FAT keeps them: a size, an
%% mtime given in nanoseconds or now, the mode's write bits as the read-only
%% attribute; an owner's or a group's change eperm.
fat_changes_test() ->
    ?assertEqual({ok, 7, #{}}, erx_media_tree:fat_changes(#{size => 7})),
    ?assertEqual({ok, none, #{mtime => 99, read_only => true}},
                 erx_media_tree:fat_changes(#{mtime => 99 * 1000000000 + 999999999, mode => 8#444})),
    ?assertMatch({ok, none, #{mtime := Now}} when is_integer(Now), erx_media_tree:fat_changes(#{mtime => now})),
    ?assertEqual({ok, none, #{read_only => false}}, erx_media_tree:fat_changes(#{mode => 8#600})),
    ?assertEqual({ok, none, #{}}, erx_media_tree:fat_changes(#{atime => now})),
    [?assertEqual({error, eperm}, erx_media_tree:fat_changes(#{Owner => 0})) || Owner <- [uid, gid]].

%% A chmod through the grant changes the read-only attribute and nothing else: the
%% size and the mtime stay as they were (FAT keeps no owner or atime, so those compare
%% what getattr makes up).
a_chmod_through_the_grant_changes_only_the_mode_test() ->
    Proxy = ram(image("fat16.img"), infinity),
    #{grant := Grant} = Tree = start_proxy(Proxy),
    Path = [<<"disk0">>, <<"s1">>, <<"mode.txt">>],
    try
        {ok, File} = opened(Grant, Path, write, [create]),
        ?assertEqual({ok, 3, 0}, call(Grant, {write, File, 0, <<"abc">>})),
        ok = call(Grant, {close, File}),
        {ok, Before} = getattr(Grant, Path),
        ok = call(Grant, {setattr, place(Grant, Path), #{mode => 8#444}}),
        {ok, After} = getattr(Grant, Path),
        Kept = [size, uid, gid, atime, mtime],
        ?assertEqual({0, 3}, {maps:get(mode, After) band 8#222, maps:get(size, Before)}),
        ?assertNotEqual(0, maps:get(mode, Before) band 8#222),
        ?assertEqual(maps:with(Kept, Before), maps:with(Kept, After))
    after
        stop(Tree)
    end.

%% The whole file at Path, read 4 KiB at a time.
read_all(Grant, Path) ->
    {ok, Open} = opened(Grant, Path, read, []),
    Read = read_from(Grant, Open, 0, <<>>),
    ok = call(Grant, {close, Open}),
    Read.

read_from(Grant, Open, Offset, Acc) ->
    case call(Grant, {read, Open, Offset, 4096}) of
        {ok, <<>>} -> {ok, Acc};
        {ok, Bytes} -> read_from(Grant, Open, Offset + byte_size(Bytes), <<Acc/binary, Bytes/binary>>);
        {error, _} = Refused -> Refused
    end.

%% Drive 0's one volume.
the_volume() ->
    {ok, #{table := {_Scheme, [{_, Pid}], _Unserved}}} = erx_media_drive:medium(0),
    Pid.

%% The number of nodes the volume's table holds.
table_size() ->
    #{nodes := Nodes} = sys:get_state(the_volume()),
    map_size(Nodes).

%% The volume ended as its supervisor ends it, which writes its finish.
finish_volume() ->
    Pid = the_volume(),
    Monitor = monitor(process, Pid),
    ok = sys:terminate(Pid, shutdown),
    receive {'DOWN', Monitor, process, Pid, _} -> ok end.

%% A stick ---------------------------------------------------------------------
%% holding an EROFS image (docs/design-drives.md, "EROFS, unauthenticated"), the
%% fixtures tools/erofs_fixtures.rb wrote (erx_erofs_tests:fixture/1).

%% Its volume, at sector 2048 of an MBR, is served read-only from the image's root: files read as the image holds
%% them, a link is a link, whose text readlink answers, which no open opens and no walk
%% passes, every change answers erofs, and status shows the superblock's volume name and
%% UUID as sN_label and sN_serial.
an_erofs_stick_is_served_read_only_from_its_root_test() ->
    Image = erx_erofs_tests:fixture("compact"),
    #{grant := Grant} = Tree = start(mbr([{16#83, ?START, sectors(Image)}], [{?START, Image}])),
    try
        S1 = [<<"disk0">>, <<"s1">>],
        Link = S1 ++ [<<"to-small">>],
        Small = S1 ++ [<<"small">>],
        ?assertEqual({ok, erx_erofs_tests:contents(100, 1)}, contents(Grant, Small)),
        ?assertEqual({ok, erx_erofs_tests:contents(10, 4)},
                     contents(Grant, S1 ++ [<<"a">>, <<"b">>, <<"c">>, <<"leaf">>])),
        ?assertEqual({ok, erx_erofs_tests:contents(12388, 3)}, read_all(Grant, S1 ++ [<<"big">>])),
        ?assertEqual(lists:sort([<<"a">>, <<"big">>, <<"block">>, <<"empty">>, <<"many">>, <<"small">>,
                                 <<"small-again">>, <<"to-b">>, <<"to-small">>]), lists:sort(names(Grant, S1))),
        {ok, #{mode := Mode, qid := {_, _, LinkIno}}} = call(Grant, {getattr, place(Grant, Link, nofollow)}),
        ?assertEqual(?ERX_P9_S_IFLNK, Mode band ?ERX_P9_S_IFMT),
        ?assertEqual(mount_number(ino(Grant, S1)), mount_number(LinkIno)),
        ?assertEqual({ok, <<"small">>}, call(Grant, {readlink, place(Grant, Link, nofollow)})),
        ?assertEqual({error, emlink}, call(Grant, {open, place(Grant, Link, nofollow), read, [], 8#644})),
        ?assertMatch({walked, place, 2, link, _}, opened(Grant, Link, read, [])),
        ?assertMatch({walked, place, 2, link, _}, getattr(Grant, Link)),
        ?assertMatch({walked, place, 2, link, _}, getattr(Grant, Link ++ [<<"x">>])),
        ?assertEqual({error, einval}, call(Grant, {readlink, place(Grant, S1)})),
        ?assertMatch({ok, _}, getattr(Grant, Small)),
        ?assertEqual({error, erofs}, opened(Grant, Small, write, [])),
        ?assertEqual({error, erofs}, call(Grant, {setattr, place(Grant, Small), #{size => 0}})),
        ?assertEqual({error, erofs}, call(Grant, {setattr, place(Grant, Link, nofollow), #{mtime => {1, 0}}})),
        ?assertEqual({error, erofs}, opened(Grant, S1 ++ [<<"n">>], write, [create])),
        ?assertEqual({error, erofs}, call(Grant, {mkdir, place(Grant, S1), <<"d">>, 8#755, false})),
        ?assertEqual({error, erofs}, call(Grant, {unlink, place(Grant, S1), <<"small">>, false})),
        ?assertEqual({error, erofs}, call(Grant, {rename, place(Grant, S1), <<"small">>, place(Grant, S1), <<"s">>})),
        {ok, Status} = contents(Grant, [<<"disk0">>, <<"status">>]),
        ?assertMatch({_, _}, binary:match(Status, <<"s1\terofs\ns1_mount\tro\ns1_ro_reason\terXos does not write erofs\n">>)),
        ?assertMatch({_, _}, binary:match(Status, <<"s1_label\tFSIMG\ns1_serial\t6572786f-732d-6572-6f66-732d74657374\n">>))
    after
        stop(Tree)
    end.

%% Listing a directory of the tree every EROFS mount shares decodes its entries once:
%% the listing reads the directory's inode and each of its blocks once from the medium,
%% whatever its entry count, and no entry's inode; an open of it reads the inode once
%% more, for its type (docs/design-storage.md, "Reading EROFS images"). Each entry's
%% qid and dirent type are the ones a walk to it answers. The image's `many` directory
%% holds 200 entries over more than one block.
an_erofs_listing_reads_its_directory_once_test() ->
    Reads = counters:new(1, []),
    Counted = fun(_First, _Blocks, Part) -> counters:add(Reads, 1, 1), {ok, Part} end,
    {ok, Fs} = erx_erofs:mount_source(erx_erofs_tests:source(erx_erofs_tests:fixture("compact"), Counted),
                                      fun(_Line) -> ok end),
    {ok, Tree} = erx_media_erofs:tree(Fs, 0),
    {ok, _Name, Root, _} = erx_erofs_tree:root(Tree),
    {ok, Many, _} = erx_erofs_tree:walk(Root, <<"many">>, Tree),
    {ok, #{size := Size}} = erx_erofs:read_file_info(Fs, [<<"many">>]),
    Blocks = (Size + ?ERX_EROFS_BLOCK_SIZE - 1) div ?ERX_EROFS_BLOCK_SIZE,
    ?assert(Blocks > 1),
    Measured = fun(Operation) ->
                       Before = counters:get(Reads, 1),
                       Answer = Operation(),
                       {Answer, counters:get(Reads, 1) - Before}
               end,
    {{ok, Entries}, Listed} = Measured(fun() -> erx_erofs_tree:entries(Many, Tree) end),
    ?assertEqual(1 + Blocks, Listed),
    {{ok, _Listing}, Opened} = Measured(fun() -> erx_erofs_tree:open(Many, 0, Tree) end),
    ?assertEqual(2 + Blocks, Opened),
    ?assertEqual(lists:sort([Name || {regular, [<<"many">>, Name], _, _} <- erx_erofs_tests:expected()]),
                 lists:sort([Name || {_, _, Name} <- Entries])),
    [?assertEqual({{ok, Qid}, ?ERX_P9_DT_REG}, {walked(Many, Name, Tree), Type}) || {Qid, Type, Name} <- Entries].

walked(Dir, Name, Tree) ->
    case erx_erofs_tree:walk(Dir, Name, Tree) of
        {ok, _Node, Qid} -> {ok, Qid};
        {error, _} = Error -> Error
    end.

%% A listing checks the entry words it answers: a file type the format does not name, or
%% an inode number outside the image, fails the listing with eio and a diagnostic of
%% numbers, while a walk, which reads neither, still reaches the entry's siblings. A
%% FIFO's entry is listed as a FIFO, and only reaching it answers enotsup.
an_erofs_listing_checks_the_entries_it_answers_test() ->
    Image = erx_erofs_tests:fixture("compact"),
    First = <<"entry-0000-with-a-name-long-enough-to-fill-blocks">>,
    Second = <<"entry-0001-with-a-name-long-enough-to-fill-blocks">>,
    Entry = many_entry(Image, First),
    Typed = [{Entry + ?ERX_EROFS_DIRENT_OFF_FILE_TYPE, <<8>>}],
    Far = [{Entry + ?ERX_EROFS_DIRENT_OFF_NID_LO, <<0:32, 256:32/little>>}],
    [begin
         {Fs, Logged} = mounted(Image, Patches),
         ?assertEqual({error, eio}, erx_erofs:list_dir(Fs, [<<"many">>])),
         ?assertMatch([<<"erofs: inode ", _/binary>>], Logged()),
         ?assertMatch({ok, #{type := regular}}, erx_erofs:read_file_info(Fs, [<<"many">>, Second]))
     end || Patches <- [Typed, Far]],
    {Plain, _} = mounted(Image, []),
    {ok, #{inode := Nid}} = erx_erofs:read_file_info(Plain, [<<"many">>, First]),
    <<_:(?ERX_EROFS_SUPER_OFFSET + ?ERX_EROFS_SUPER_BLOCK_OFF_META_BLKADDR)/binary, Meta:32/little, _/binary>> = Image,
    Mode = Meta * ?ERX_EROFS_BLOCK_SIZE + Nid * 32 + ?ERX_EROFS_INODE_COMPACT_OFF_I_MODE,
    {Fs, _} = mounted(Image, [{Entry + ?ERX_EROFS_DIRENT_OFF_FILE_TYPE, <<?ERX_EROFS_FT_FIFO>>},
                              {Mode, <<8#010644:16/little>>}]),
    {ok, Tree} = erx_media_erofs:tree(Fs, 0),
    {ok, _Name, Root, _} = erx_erofs_tree:root(Tree),
    {ok, Many, _} = erx_erofs_tree:walk(Root, <<"many">>, Tree),
    {ok, Entries} = erx_erofs_tree:entries(Many, Tree),
    [{{0, 0, Path}, ?ERX_P9_DT_FIFO, First}] = [Listed || {_, Type, _} = Listed <- Entries, Type =/= ?ERX_P9_DT_REG],
    Node = erx_erofs_tree:path_node(Path, Tree),
    ?assertEqual(Nid, Node),
    ?assertEqual({error, enotsup}, erx_erofs_tree:walk(Many, First, Tree)),
    ?assertEqual({error, enotsup}, erx_erofs_tree:getattr(Node, Tree)),
    ?assertEqual({error, enotsup}, erx_erofs_tree:open(Node, 0, Tree)),
    ?assertMatch({ok, _, _}, erx_erofs_tree:walk(Many, Second, Tree)).

%% The byte offset in Image of the directory entry of Name, a name of the `many`
%% directory's first block, which starts on a block boundary.
many_entry(Image, Name) ->
    {At, _} = binary:match(Image, Name),
    Block = At - At rem ?ERX_EROFS_BLOCK_SIZE,
    <<_:Block/binary, Dirents/binary>> = Image,
    Count = name_offset(Dirents, 0) div ?ERX_EROFS_DIRENT_SIZE,
    [Entry] = [Block + K * ?ERX_EROFS_DIRENT_SIZE || K <- lists:seq(0, Count - 1), name_offset(Dirents, K) =:= At - Block],
    Entry.

name_offset(Dirents, K) ->
    <<_:(K * ?ERX_EROFS_DIRENT_SIZE + ?ERX_EROFS_DIRENT_OFF_NAMEOFF)/binary, Offset:16/little, _/binary>> = Dirents,
    Offset.

patched(Image, Patches) ->
    lists:foldl(fun({At, Bytes}, Patched) ->
                        <<Head:At/binary, _:(byte_size(Bytes))/binary, Tail/binary>> = Patched,
                        <<Head/binary, Bytes/binary, Tail/binary>>
                end, Image, Patches).

%% A mount of Image with Patches applied, as a drive's volume mounts, and a function
%% that answers the diagnostics it has logged since the last call. The medium answers
%% Image's own blocks until the mount ends, since the fixture's inodes share block 0,
%% whose superblock CRC-32C the mount checks (as erx_erofs_tests' compressed inode).
mounted(Image, Patches) ->
    Mounted = atomics:new(1, []),
    Serve = fun(First, Blocks, Part) ->
                    case atomics:get(Mounted, 1) of
                        0 -> {ok, binary:part(Image, First * ?ERX_EROFS_BLOCK_SIZE, Blocks * ?ERX_EROFS_BLOCK_SIZE)};
                        1 -> {ok, Part}
                    end
            end,
    Self = self(),
    {ok, Fs} = erx_erofs:mount_source(erx_erofs_tests:source(patched(Image, Patches), Serve),
                                      fun(Line) -> Self ! {erofs_log, Line} end),
    atomics:put(Mounted, 1, 1),
    {Fs, fun() -> logged_lines([]) end}.

logged_lines(Lines) ->
    receive {erofs_log, Line} -> logged_lines([Line | Lines])
    after 0 -> lists:reverse(Lines)
    end.

%% An image that declares compression is refused by name: its volume serves no files,
%% and its status says why in the decoder's words.
a_compressed_erofs_stick_is_refused_by_name_test() ->
    #{grant := Grant} = Tree = start(erx_erofs_tests:fixture("lz4")),
    try
        ?assertMatch({walked, place, 1, eio, _}, getattr(Grant, [<<"disk0">>, <<"s1">>])),
        {ok, Status} = contents(Grant, [<<"disk0">>, <<"status">>]),
        ?assertMatch({_, _}, binary:match(Status, <<"s1\terofs\ns1_mount\tnone failed erofs: compressed images are not supported\n">>))
    after
        stop(Tree)
    end.

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.
