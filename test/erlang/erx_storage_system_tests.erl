%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the `system` tree's backend, erx_storage_system, through erx_fs grants
%% of erx_erofs_tree over a RAM window (erx_erofs_tests:window/1) on the partitions
%% test/host/erx_storage_system_test.rb writes in ERX_SYSTEM_CASES, each opened with the
%% record words written beside it.
-module(erx_storage_system_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([export/3]).

-define(SYSTEM, 4).
-define(TREE, <<"system">>).
%% The one line a mount that serves its tree hands its log.
-define(SERVED, <<"serving the system tree">>).

%% Fixtures --------------------------------------------------------------

%% The partition Name's bytes and its boot records, the system_image record alone.
partition(Name) ->
    Dir = os:getenv("ERX_SYSTEM_CASES"),
    {ok, Cases} = file:consult(filename:join(Dir, "system.terms")),
    {Name, Words} = lists:keyfind(Name, 1, Cases),
    {ok, Bytes} = file:read_file(filename:join(Dir, Name ++ ".img")),
    {Bytes, [Words]}.

%% The tree mounted on partition Name with the layout its records name, through mount/3,
%% which the module exports to TEST alone, its log lines sent to the caller; lines an
%% earlier mount of the same process sent and no case read are dropped first.
open(Name) ->
    {Bytes, Records} = partition(Name),
    {ok, Tree} = open(Bytes, Records),
    Tree.

%% The outcome of the mount of Bytes with Records: {ok, Tree} or none.
open(Bytes, Records) ->
    _ = logged(),
    Self = self(),
    erx_storage_system:mount(erx_erofs_tests:window(Bytes), erx_device_record:system_image(Records),
                             fun(Line) -> Self ! {log, Line} end).

%% A grant with Rights on Tree.
grant(Tree, Rights) ->
    Grant = started(erx_fs:start_link(erx_erofs_tree, Tree, Rights)),
    unlink(pid(Grant)),
    Grant.

%% Where Names lead from Grant's root, as a record's place field names it.
place({_Owner, No}, Names) -> {grant, No, Names, follow}.

%% Record's reply from Grant's owner, sent as a caller of the owner's own domain sends
%% it: bare and tagged with a reference of its own (abi/protocols/file.txt).
call({Owner, _No}, Record) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Record, Tag)),
    receive
        ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply
    after 5000 ->
        erlang:error({no_reply, Record})
    end.

%% The open of the file Name under Grant's root for reading.
opened(Grant, Name) ->
    {ok, Open, _} = call(Grant, {open, place(Grant, [Name]), read, [], 0}),
    Open.

%% The open of Grant's root for listing.
root_listing(Grant) ->
    {ok, Open, _} = call(Grant, {open, place(Grant, []), read, [directory], 0}),
    Open.

%% The whole file at Open, open for reading, read in pieces of Count bytes.
read_all(Grant, Open, Count) -> read_all(Grant, Open, Count, 0, []).

read_all(Grant, Open, Count, Offset, Read) ->
    case call(Grant, {read, Open, Offset, Count}) of
        {ok, <<>>} -> {ok, iolist_to_binary(lists:reverse(Read))};
        {ok, Bytes} -> read_all(Grant, Open, Count, Offset + byte_size(Bytes), [Bytes | Read]);
        {error, _} = Error -> Error
    end.

%% The names a directory open for reading lists.
names(Grant, Open) -> names(Grant, Open, 0, []).

names(Grant, Open, Offset, Names) ->
    case call(Grant, {readdir, Open, Offset, 4096}) of
        {ok, []} -> {ok, lists:sort(Names)};
        {ok, Entries} ->
            {_, Next, _, _} = lists:last(Entries),
            names(Grant, Open, Next, Names ++ [Name || {_Qid, _Offset, _Type, Name} <- Entries]);
        {error, _} = Error -> Error
    end.

%% The names the partitions' apps/ holds, sorted, as the host test wrote them.
listed() ->
    {ok, Cases} = file:consult(filename:join(os:getenv("ERX_SYSTEM_CASES"), "system.terms")),
    {names, Names} = lists:keyfind(names, 1, Cases),
    Names.

logged() ->
    receive {log, Line} -> [Line | logged()]
    after 0 -> []
    end.

%% A good partition ----------------------------------------------------------

%% The tree roots at apps/: it lists the packages, reads each whole and in pieces across
%% its blocks, and reaches nothing outside apps/: the grammar refuses a place naming `.`
%% or `..` before the tree sees it.
good_partition_serves_apps_test() ->
    Grant = grant(open("good"), rx),
    ?assertEqual({ok, listed()}, names(Grant, root_listing(Grant))),
    ?assertMatch({ok, #{size := 20000, mode := Mode}} when Mode band ?ERX_P9_S_IFMT =:= ?ERX_P9_S_IFREG,
                 call(Grant, {getattr, place(Grant, [<<"big.app">>])})),
    Big = opened(Grant, <<"big.app">>),
    ?assertEqual({ok, erx_erofs_tests:contents(20000, 3)}, read_all(Grant, Big, 4096)),
    ?assertEqual({ok, erx_erofs_tests:contents(20000, 3)}, read_all(Grant, Big, 3000)),
    ?assertEqual({ok, binary:part(erx_erofs_tests:contents(20000, 3), 4090, 20)},
                 call(Grant, {read, Big, 4090, 20})),
    Small = opened(Grant, <<"small.app">>),
    ?assertEqual({ok, erx_erofs_tests:contents(100, 1)}, read_all(Grant, Small, 4096)),
    ?assertEqual({error, enoent}, call(Grant, {getattr, place(Grant, [<<"README">>])})),
    ?assertEqual({error, enoent}, call(Grant, {getattr, place(Grant, [<<"apps">>])})),
    ?assertEqual({error, einval}, call(Grant, {getattr, place(Grant, [<<"..">>])})),
    ?assertEqual({error, einval}, call(Grant, {getattr, place(Grant, [<<".">>])})),
    ?assertMatch({ok, #{type := ?ERX_P9_MAGIC_EROFS}}, call(Grant, {statfs, place(Grant, [])})),
    ?assertEqual([?SERVED], logged()).

%% The packer's partition serves the image's packages, written at apps/NAME.app of the
%% system partition, and nothing of the release beside them.
packed_partition_serves_the_image_packages_test() ->
    Grant = grant(open("packed"), ro),
    ?assertEqual({ok, [<<"big.app">>, <<"small.app">>]}, names(Grant, root_listing(Grant))),
    ?assertEqual({ok, erx_erofs_tests:contents(20000, 3)}, read_all(Grant, opened(Grant, <<"big.app">>), 4096)),
    ?assertEqual({ok, erx_erofs_tests:contents(100, 1)}, read_all(Grant, opened(Grant, <<"small.app">>), 4096)),
    ?assertEqual({error, enoent}, call(Grant, {getattr, place(Grant, [<<"system">>])})),
    ?assertEqual({error, enoent}, call(Grant, {getattr, place(Grant, [<<"README">>])})),
    ?assertEqual([?SERVED], logged()).

%% The packer's partition of an image with no package still holds apps/, so the
%% tree mounts and serves it empty, logging only that it serves it.
packed_partition_without_packages_serves_an_empty_tree_test() ->
    Grant = grant(open("packed-empty"), ro),
    ?assertEqual({ok, []}, names(Grant, root_listing(Grant))),
    ?assertEqual({error, enoent}, call(Grant, {getattr, place(Grant, [<<"system">>])})),
    ?assertEqual([?SERVED], logged()).

%% Writing -------------------------------------------------------------------

%% Every grant of the tree refuses each writing operation with erofs, an rw grant too,
%% since the tree has no writing callback.
writes_through_a_grant_are_refused_test_() ->
    Tree = open("good"),
    [{atom_to_list(Rights), fun() -> refuses_writes(Tree, Rights) end} || Rights <- [ro, rx, rw]].

refuses_writes(Tree, Rights) ->
    Grant = grant(Tree, Rights),
    Big = place(Grant, [<<"big.app">>]),
    Root = place(Grant, []),
    ?assertEqual({error, erofs}, call(Grant, {open, Big, write, [], 0})),
    ?assertEqual({error, erofs}, call(Grant, {open, Big, read, [trunc], 0})),
    ?assertEqual({error, erofs}, call(Grant, {open, place(Grant, [<<"new.app">>]), rdwr, [create], 8#644})),
    ?assertEqual({error, erofs}, call(Grant, {mkdir, Root, <<"d">>, 8#755, false})),
    ?assertEqual({error, erofs}, call(Grant, {unlink, Root, <<"big.app">>, false})),
    ?assertEqual({error, erofs}, call(Grant, {rename, Root, <<"big.app">>, Root, <<"b.app">>})),
    ?assertEqual({error, erofs}, call(Grant, {setattr, Big, #{mode => 0, uid => 0, gid => 0, size => 0,
                                                              atime => {0, 0}, mtime => {0, 0}}})),
    Open = opened(Grant, <<"big.app">>),
    ?assertEqual({error, erofs}, call(Grant, {write, Open, 0, <<"x">>})),
    ?assertEqual({ok, erx_erofs_tests:contents(20000, 3)}, read_all(Grant, Open, 4096)).

%% No tree -------------------------------------------------------------------

%% A record that is absent or refused opens no image: the tree's outcome is none, and the
%% refusal is logged.
refused_record_serves_no_tree_test_() ->
    {Bytes, _} = partition("good"),
    [fun() -> serves_nothing(open(Bytes, Records)) end
     || Records <- [[], [["system_image", "1"]]]].

serves_nothing(Outcome) ->
    ?assertEqual(none, Outcome),
    ?assertMatch([<<"no system tree: ", _/binary>>], logged()).

%% A flipped bit of the apps/ directory's entries, which turns big.app into big.apq and
%% keeps their order, answers eio before the reader parses the block: neither a walk to
%% either name nor an open of the listing answers anything else.
flipped_directory_bit_answers_eio_test() ->
    Grant = grant(open("directory"), rx),
    ?assertEqual({error, eio}, call(Grant, {getattr, place(Grant, [<<"big.app">>])})),
    ?assertEqual({error, eio}, call(Grant, {getattr, place(Grant, [<<"big.apq">>])})),
    ?assertEqual({error, eio}, call(Grant, {open, place(Grant, []), read, [directory], 0})).

%% A changed partition whose tree was rebuilt to match it, opened with the record of the
%% original: its image does not open, so the tree's outcome is none and none of the
%% changed bytes is served. With the record of its own tree the same partition serves
%% them, so the image itself is sound.
changed_partition_under_the_original_root_serves_no_tree_test() ->
    {Bytes, Records} = partition("changed"),
    ?assertEqual(none, open(Bytes, Records)),
    Logged = logged(),
    ?assert(Logged =/= [] andalso not lists:member(?SERVED, Logged)),
    Own = grant(open("changed-own"), rx),
    ?assertEqual({ok, erx_erofs_tests:contents(20000, 4)}, read_all(Own, opened(Own, <<"big.app">>), 4096)).

%% The mint ------------------------------------------------------------------

%% The service's mint over the mounted tree names itself the mint of `system`.
the_mint_names_itself_system_s_mint_test() ->
    {ok, Mint} = erx_fs_mint:start_link(system, <<"system">>, erx_erofs_tree, fun() -> {ok, open("good")} end),
    unlink(Mint),
    ?assertMatch(#{system := Mint}, persistent_term:get({erx, provides})),
    exit(Mint, kill).

%% The mint has started and named itself before it mounts the tree, and the mount runs in a
%% process of its own, the preparer, so the supervisor that starts it, and with it the domain's ready report,
%% waits for no mount. Here the mount waits until it is told to go: started by a process
%% of its own, which stands in for the supervisor, the start must answer meanwhile.
the_mint_starts_before_it_mounts_its_tree_test() ->
    Self = self(),
    Mount = fun() -> Self ! {mounting, self()}, receive go -> {ok, open("good")} end end,
    Starter = spawn(fun() -> Self ! {started, erx_fs_mint:start_link(system, <<"system">>, erx_erofs_tree, Mount)},
                             receive after infinity -> ok end end),
    Started = receive {started, Answer} -> Answer after 2000 -> no_answer end,
    ?assertMatch({ok, _}, Started),
    {ok, Mint} = Started,
    ?assertMatch(#{system := Mint}, persistent_term:get({erx, provides})),
    Preparer = receive {mounting, Pid} -> Pid after 2000 -> no_mount end,
    ?assert(is_pid(Preparer) andalso Preparer =/= Mint),
    Preparer ! go,
    exit(Starter, kill).

%% The mint's start returns while the block service has not yet answered for the
%% `system` window, so the storage domain's start waits on no device; only the mint,
%% once started, asks for the window.
the_start_waits_on_no_device_test() ->
    ?assertMatch({{ok, _}, {window, system}}, start_with_silent_service(fun erx_storage_system:start_mint/0)).

%% The block service's answer for the system window: none, the machine has no such
%% tree, makes the outcome none and leaves the mint up; an error, such as a device that
%% did not answer within its deadline, ends the preparer and with it the mint and the
%% domain, whose restart is paced (docs/design-startup.md, "Waiting at use").
a_window_refusal_ends_the_mint_unless_there_is_no_tree_test() ->
    Answers = [none, {error, no_answer}, {error, {read, boot, eio}}, {error, no_service}],
    ?assertEqual(lists:zip(Answers, [running, ended, ended, ended]),
                 [{Answer, after_window_answer(fun erx_storage_system:start_mint/0, Answer)} || Answer <- Answers]).

%% Whether the mint Start starts is running or has ended 300 ms after the block
%% service's stand-in answered the preparer's window ask with Answer.
after_window_answer(Start, Answer) ->
    Self = self(),
    Service = spawn(fun() -> forward(Self) end),
    true = register(erx_blk_service, Service),
    Starter = spawn(fun() -> Self ! {started, Start()}, receive stop -> ok end end),
    try
        {ok, Mint} = receive {started, Started} -> Started after 2000 -> error(no_start) end,
        Down = monitor(process, Mint),
        From = receive {asked, Caller, {window, system}} -> Caller after 2000 -> error(no_window_asked) end,
        gen_server:reply(From, Answer),
        receive {'DOWN', Down, _, _, _} -> ended after 300 -> running end
    after
        exit(Starter, kill),
        exit(Service, kill),
        _ = persistent_term:erase({erx, provides}),
        wait_unregistered()
    end.

%% Start's answer, run by a process that stays up as the supervisor would, while a
%% stand-in of the block service answers nothing, no_answer if it waits 2 s, and
%% the first call the stand-in took within 200 ms after it, or none.
start_with_silent_service(Start) ->
    Self = self(),
    Service = spawn(fun() -> forward(Self) end),
    true = register(erx_blk_service, Service),
    Starter = spawn(fun() -> Self ! {started, Start()}, receive stop -> ok end end),
    Started = receive {started, Answer} -> Answer after 2000 -> no_answer end,
    Asked = receive {asked, _, Request} -> Request after 200 -> none end,
    exit(Starter, kill),
    exit(Service, kill),
    _ = persistent_term:erase({erx, provides}),
    wait_unregistered(),
    {Started, Asked}.

%% The block service's stand-in: each call it takes handed to Test with its caller.
forward(Test) ->
    receive
        {'$gen_call', From, Request} -> Test ! {asked, From, Request}
    end,
    forward(Test).

wait_unregistered() ->
    case whereis(erx_blk_service) of
        undefined -> ok;
        _ -> timer:sleep(1), wait_unregistered()
    end.

%% A grant the mint makes for the system domain, as it makes one for each row, with the
%% row's rights, ro or rx, reads a file of the tree and answers each write erofs before any
%% callback; at the outcome none, a tree mounted from no record, the grant ends.
minted_grants_read_and_refuse_writes_test_() ->
    Tree = open("good"),
    [{atom_to_list(Rights), fun() -> minted_reads(Tree, Rights) end} || Rights <- [ro, rx]].

minted_reads(Tree, Rights) ->
    Grant = minted({ok, Tree}, Rights),
    trace_sends(Grant),
    Small = place(Grant, [<<"small.app">>]),
    ?assertEqual({error, erofs}, asked(Grant, 0, {open, Small, write, [], 0})),
    {ok, Open, _} = asked(Grant, 1, {open, Small, read, [], 0}),
    ?assertEqual({ok, erx_erofs_tests:contents(100, 1)}, asked(Grant, 2, {read, Open, 0, 4096})),
    ?assertEqual({error, erofs}, asked(Grant, 3, {write, Open, 0, <<"x">>})),
    ?assertEqual({error, erofs}, asked(Grant, 4, {open, place(Grant, [<<"new.app">>]), rdwr, [create], 8#644})).

minted_grants_of_no_tree_end_test() ->
    {Bytes, _} = partition("good"),
    Outcome = open(Bytes, []),
    ?assertEqual(none, Outcome),
    ?assertMatch([<<"no system tree: ", _/binary>>], logged()),
    %% Watched while its root is pending: the outcome is a message, and the grant may end
    %% on it before a monitor set after it, which would then see noproc.
    Grant = pending(ro),
    Monitor = monitor(process, pid(Grant)),
    ok = erx_fs:outcome(pid(Grant), Outcome),
    ?assertEqual({shutdown, no_tree}, receive {'DOWN', Monitor, _, _, Why} -> Why after 5000 -> alive end).

%% The system domain's grant with Rights, as the mint makes it, handed Outcome, the
%% tree's outcome.
minted(Outcome, Rights) ->
    Grant = pending(Rights),
    ok = erx_fs:outcome(pid(Grant), Outcome),
    Grant.

%% The system domain's grant with Rights, as the mint makes it: under the mint's
%% grants supervisor, bound to the system domain, exported through export/3, its root
%% pending until it is handed the tree's outcome.
pending(Rights) ->
    {ok, Grants} = erx_fs_grants:start_pending(erx_erofs_tree, ?TREE),
    unlink(Grants),
    {ok, Grant, _Tree} = erx_fs_mint:grant(Grants, ?SYSTEM, ?SYSTEM, <<"system">>, #{rights => Rights}, ?MODULE),
    Grant.

%% The stand-in of the export table, which exports every grant.
-doc false.
export(_Name, _Rights, _Peer) -> ok.

%% Record's reply, sent from the system domain on work entry Entry in its envelope, as
%% its sender sends it. Stock drops a send to another node's name without a send event,
%% as no node is connected, so the reply is read from a trace of the grant's owner's
%% calls of erlang:send/2 (trace_sends/1), as erx_fs_mint_tests reads them.
asked({Owner, _No}, Entry, Record) ->
    Tag = {work, Entry, 0},
    Sender = binary_to_term(<<131, 88, 119, 9, "d@erxos11", 1:32, 0:32, ?SYSTEM:32>>),
    Owner ! {erx_origin, ?SYSTEM, ?ERX_FILE_MSG_RECORD(Sender, erlang:insert_element(2, Record, Tag))},
    receive
        {trace, Owner, call, {erlang, send, [_, ?ERX_FILE_MSG_REPLY(Tag, Reply)]}} -> Reply
    after 5000 ->
        erlang:error({no_reply, Record})
    end.

trace_sends({Owner, _No}) ->
    _ = erlang:trace_pattern({erlang, send, 2}, true, []),
    1 = erlang:trace(Owner, true, [call]).

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.

