%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ramfs_tests).
-moduledoc """
EUnit tests of /tmp's owner over the real tree (docs/design-tmp.md, Verification;
docs/design-file-requests.md, "Trees"): an open that keeps a removed file and never
reaches a file made after it, a stat and an open that a rename over their name falls
inside, a stopped walk, a removed directory's open, a removed file freed by its last
open's close, one message each way per record, and the "Grammar on the local route"
case, names and link texts at and past their limits sent to the owner as records of
its own domain and refused before any callback, and statfs back at its start after
every way a file gives up its space. The tree is `erx_ramfs` under `erx_fs`, as
`erx_ramfs_sup` starts them, and the cases reach it as a caller of the owner's own
domain does: each record bare, tagged with a reference. test/host/erx_ramfs_test.rb
runs these on stock OTP and seeds a fault for each.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(CAP, 1000000).
%% How long a case waits for a reply or for a condition, in milliseconds. Each wait is
%% short of the EUnit timeout that test/host/erx_ramfs_test.rb gives a case, and the waits
%% along any one case's path add up to less, so a case that never sees what it waits for
%% fails with its reason and is not timed out.
-define(REPLY_BOUND, 30000).
-define(CONDITION_BOUND, 10000).

%% Fixtures --------------------------------------------------------------

%% A grant of its own tree, {Owner, GrantNo}; the file version counter is the one the
%% tests share.
start() ->
    start(#{}).

start(Options) ->
    ok = erx_fs_version:init(),
    {ok, Owner, Handle} = erx_fs:start_link(erx_ramfs, maps:get(cap, Options, ?CAP), rw,
                                            maps:without([cap], Options)),
    unlink(Owner),
    {Owner, erx_fs:handle_number(Handle)}.

stop({Owner, _}) ->
    exit(Owner, kill).

pid({Owner, _}) -> Owner.

%% A place under the grant's root, or under an open.
at({_, No}, Names) -> {grant, No, Names, follow}.
in(Open, Names) -> {open, Open, Names, follow}.

%% Sends Request, a record without its tag, bare and tagged with a reference, as a
%% caller of the owner's own domain sends one: the tag.
send({Owner, _}, Request) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Request, Tag)),
    Tag.

%% An owner that ends while the record is out fails the case at once with the record,
%% so that an owner that crashed on it is a failed case and not a timed out one. The
%% reply bound is generous, as the host may be starved of CPU for seconds; only an owner
%% that is alive and silent reaches it.
call(Grant, Request) ->
    Monitor = monitor(process, pid(Grant)),
    Tag = send(Grant, Request),
    receive
        ?ERX_FILE_MSG_REPLY(Tag, Reply) ->
            demonitor(Monitor, [flush]),
            Reply;
        {'DOWN', Monitor, process, _, Reason} ->
            erlang:error({owner_ended, Reason, Request})
    after ?REPLY_BOUND ->
        erlang:error({no_reply, Request})
    end.

%% Records sent as one exchange, every one before the first reply is read, and their
%% replies in order; an owner that ends meanwhile fails the case at once, as in call/2.
exchange(Grant, Requests) ->
    Monitor = monitor(process, pid(Grant)),
    Tags = [send(Grant, Request) || Request <- Requests],
    Replies = [receive
                   ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply;
                   {'DOWN', Monitor, process, _, Reason} -> erlang:error({owner_ended, Reason, Request})
               after ?REPLY_BOUND -> erlang:error({no_reply, Request})
               end || {Tag, Request} <- lists:zip(Tags, Requests)],
    demonitor(Monitor, [flush]),
    Replies.

%% An open of Place with Access: its number.
open(Grant, Place, Access) ->
    open(Grant, Place, Access, []).

open(Grant, Place, Access, Flags) ->
    {ok, Open, _} = call(Grant, {open, Place, Access, Flags, 8#644}),
    Open.

%% An open with no access, which holds its node and names nothing else.
hold(Grant, Names) ->
    open(Grant, at(Grant, Names), none).

close(Grant, Open) ->
    ok = call(Grant, {close, Open}).

unlink(Grant, Name) ->
    ok = call(Grant, {unlink, at(Grant, []), Name, false}).

getattr(Grant, Place) ->
    call(Grant, {getattr, Place}).

%% A file made and opened under Name in the grant's root: its open.
create(Grant, Name) ->
    open(Grant, at(Grant, [Name]), rdwr, [create]).

%% A closed, empty file under Name in the grant's root.
make_file(Grant, Name) ->
    close(Grant, create(Grant, Name)).

%% A closed file under Name in the grant's root holding Data.
write_file(Grant, Name, Data) ->
    Open = create(Grant, Name),
    Size = byte_size(Data),
    {ok, Size, _} = call(Grant, {write, Open, 0, Data}),
    close(Grant, Open).

%% A closed file of 50000 bytes, enough to show in statfs's free blocks.
make_data_file(Grant, Name) ->
    write_file(Grant, Name, binary:copy(<<1>>, 50000)).

%% A process of the owner's domain other than the case's, which sends the records it is
%% handed as its own and hands back their replies, so that its end is a caller's end.
agent(Grant) ->
    spawn(fun() -> agent_loop(Grant) end).

agent_loop(Grant) ->
    receive
        {call, From, Ref, Request} ->
            From ! {Ref, call(Grant, Request)},
            agent_loop(Grant)
    end.

as(Agent, Request) ->
    Ref = make_ref(),
    Agent ! {call, self(), Ref, Request},
    receive {Ref, Reply} -> Reply after ?REPLY_BOUND -> erlang:error({no_reply, Request}) end.

%% Opens and nodes ---------------------------------------------------------

%% An open with no access of a file, the file removed, then a getattr and an open through
%% it: the open keeps the file, so getattr finds it with no links and an open for reading
%% opens it. Once the open is closed the file is gone, and a file made after it must not
%% take its inode number.
a_fid_never_reaches_a_file_made_after_its_own_test() ->
    Grant = start(),
    make_file(Grant, <<"f">>),
    Held = hold(Grant, [<<"f">>]),
    {ok, #{qid := {_, _, Old}}} = getattr(Grant, in(Held, [])),
    unlink(Grant, <<"f">>),
    ?assertMatch({ok, #{nlink := 0, qid := {_, _, Old}}}, getattr(Grant, in(Held, []))),
    close(Grant, open(Grant, in(Held, []), read)),
    close(Grant, Held),
    make_file(Grant, <<"g">>),
    {ok, #{qid := {_, _, New}}} = getattr(Grant, at(Grant, [<<"g">>])),
    ?assertNotEqual(Old, New),
    stop(Grant).

%% A stat through an open with no access of b, and a rename of a over b between that
%% open and the getattr, as the owner's mailbox can order them. On UNIX a rename over an
%% existing name is atomic, and the open holds the node it was walked to, so the stat
%% finds the old file and never answers enoent.
a_stat_finds_a_name_renamed_over_between_its_walk_and_getattr_test() ->
    Grant = start(),
    make_file(Grant, <<"a">>),
    make_file(Grant, <<"b">>),
    Held = hold(Grant, [<<"b">>]),
    ok = call(Grant, {rename, at(Grant, []), <<"a">>, at(Grant, []), <<"b">>}),
    ?assertMatch({ok, #{nlink := 0}}, getattr(Grant, in(Held, []))),
    close(Grant, Held),
    stop(Grant).

%% An open for reading through an open with no access of b, and a rename of a over b
%% between them. A rename replaces its target atomically, so the open finds the old file,
%% as an open made before the rename would, and reads its bytes; it never answers enoent.
an_open_finds_a_name_renamed_over_between_its_walk_and_lopen_test() ->
    Grant = start(),
    write_file(Grant, <<"a">>, <<"new">>),
    write_file(Grant, <<"b">>, <<"old">>),
    Held = hold(Grant, [<<"b">>]),
    ok = call(Grant, {rename, at(Grant, []), <<"a">>, at(Grant, []), <<"b">>}),
    Open = open(Grant, in(Held, []), read),
    ?assertEqual({ok, <<"old">>}, call(Grant, {read, Open, 0, 10})),
    close(Grant, Open),
    close(Grant, Held),
    stop(Grant).

%% A walk that stops after its first name makes no open, so it keeps nothing: the file it
%% passed is freed with its name.
a_stopped_walk_keeps_nothing_test() ->
    Grant = start(),
    Free = free(Grant),
    make_data_file(Grant, <<"f">>),
    ?assertMatch({walked, place, 1, enotdir, [_]}, call(Grant, {open, at(Grant, [<<"f">>, <<"x">>]), none, [], 0})),
    unlink(Grant, <<"f">>),
    ?assertEqual(Free, free(Grant)),
    stop(Grant).

%% An open of a directory that is removed: the directory finds no name, no walk goes on
%% from it, ".." is no name, and its close lets the directory go.
a_removed_directorys_fid_keeps_it_until_its_clunk_test() ->
    Grant = start(),
    Free = free(Grant),
    {ok, _} = call(Grant, {mkdir, at(Grant, []), <<"d">>, 8#755, false}),
    Held = hold(Grant, [<<"d">>]),
    ok = call(Grant, {unlink, at(Grant, []), <<"d">>, true}),
    ?assertMatch({ok, #{nlink := 0}}, getattr(Grant, in(Held, []))),
    ?assertEqual({error, enoent}, getattr(Grant, in(Held, [<<"x">>]))),
    ?assert(free(Grant) < Free),
    ?assertEqual({error, einval}, getattr(Grant, in(Held, [<<"..">>]))),
    ?assertMatch({ok, #{nlink := 0}}, getattr(Grant, in(Held, []))),
    close(Grant, Held),
    ?assertEqual(Free, free(Grant)),
    stop(Grant).

%% An open with no access holds its node by its tree's hold/2 alone, past the record
%% that walked it (docs/design-file-requests.md, "Trees"): the file it names, unlinked,
%% still answers its attributes until that open closes.
an_open_with_no_access_holds_an_unlinked_file_test() ->
    Grant = start(),
    make_data_file(Grant, <<"f">>),
    Held = hold(Grant, [<<"f">>]),
    unlink(Grant, <<"f">>),
    ?assertMatch({ok, #{nlink := 0, size := 50000}}, getattr(Grant, in(Held, []))),
    close(Grant, Held),
    stop(Grant).

%% A removed file stays while any open names it, and its last close frees it.
clunking_every_fid_frees_a_nameless_file_test() ->
    Grant = start(),
    Free = free(Grant),
    make_data_file(Grant, <<"f">>),
    First = hold(Grant, [<<"f">>]),
    Second = open(Grant, in(First, []), none),
    unlink(Grant, <<"f">>),
    close(Grant, First),
    ?assert(free(Grant) < Free),
    ?assertMatch({ok, #{nlink := 0, size := 50000}}, getattr(Grant, in(Second, []))),
    close(Grant, Second),
    ?assertEqual(Free, free(Grant)),
    stop(Grant).

%% One message each way: while a process reads a file's attributes, opens it, reads it
%% and closes it, the owner takes one message and sends one reply per record, and no
%% callback sends a message or takes a monitor, since the tree is the owner's own. The
%% one monitor the owner takes is its watch of the caller while an open it made is open
%% (docs/design-file-requests.md, "Crossings").
each_request_is_one_message_each_way_test() ->
    Grant = start(),
    write_file(Grant, <<"f">>, binary:copy(<<7>>, 4096)),
    Self = self(),
    Monitors = [{erlang, monitor, 2}, {erlang, monitor, 3}],
    [1 = erlang:trace_pattern(P, true, [global]) || P <- Monitors],
    1 = erlang:trace(pid(Grant), true, [send, 'receive', call, {tracer, Self}]),
    Replies = try
                  Attr = getattr(Grant, at(Grant, [<<"f">>])),
                  {ok, Open, _} = Opened = call(Grant, {open, at(Grant, [<<"f">>]), rdwr, [], 0}),
                  [Attr, Opened, call(Grant, {read, Open, 0, 4096}), call(Grant, {close, Open})]
              after
                  _ = erlang:trace(pid(Grant), false, [send, 'receive', call]),
                  [erlang:trace_pattern(P, false, [global]) || P <- Monitors]
              end,
    ?assertMatch([{ok, #{}}, {ok, _, _}, {ok, <<7:8, _/binary>>}, ok], Replies),
    Events = drain_trace(erlang:trace_delivered(pid(Grant)), []),
    Received = [M || {trace, _, 'receive', M} <- Events, not is_tuple(M) orelse element(1, M) =/= 'DOWN'],
    Sent = [M || {trace, _, send, M, _} <- Events],
    Calls = [C || {trace, _, call, C} <- Events, not watch(C, Self)],
    ?assertEqual(length(Replies), length(Received)),
    ?assertEqual(length(Replies), length(Sent)),
    ?assert(lists:all(fun(?ERX_FILE_MSG_REPLY(Tag, _)) -> is_reference(Tag); (_) -> false end, Sent)),
    ?assertEqual([], Calls),
    stop(Grant).

%% The owner's watch of the case, its own caller.
watch({erlang, monitor, [process, Caller | _]}, Caller) -> true;
watch(_, _) -> false.

drain_trace(Ref, Seen) ->
    receive
        {trace_delivered, _, Ref} -> lists:reverse(Seen);
        {trace, _, _, _} = Event -> drain_trace(Ref, [Event | Seen]);
        {trace, _, _, _, _} = Event -> drain_trace(Ref, [Event | Seen])
    end.

%% Grammar on the local route ----------------------------------------------

-define(BAD_NAMES, [<<"a", 0, "b">>, <<"a/b">>, <<".">>, <<"..">>, <<>>, <<16#ff, 16#fe>>,
                    binary:copy(<<"n">>, 256)]).
-define(GOOD_NAMES, [<<"x">>, binary:copy(<<"n">>, 255), <<"..x">>, <<"a.b">>]).

%% Every record that carries a name, with Name in it: as the name it makes, removes or
%% renames, and as a name of its place.
named_requests(Grant, Name) ->
    Root = at(Grant, []),
    [{open, at(Grant, [Name]), rdwr, [create], 8#644},
     {open, at(Grant, [Name]), none, [], 0},
     {getattr, at(Grant, [Name])},
     {mkdir, Root, Name, 8#755, false},
     {symlink, Root, Name, <<"t">>},
     {link, at(Grant, [<<"f">>]), Root, Name},
     {unlink, Root, Name, false},
     {rename, Root, Name, Root, <<"to">>},
     {rename, Root, <<"from">>, Root, Name}].

%% Whether the callbacks that take a name were called while Fun ran.
callbacks_called_during(Fun) ->
    Self = self(),
    Pattern = [{erx_ramfs, walk, 3}, {erx_ramfs, make, 4}, {erx_ramfs, unlink, 4}, {erx_ramfs, rename, 5}],
    [1 = erlang:trace_pattern(P, true, [local]) || P <- Pattern],
    _ = erlang:trace(all, true, [call, {tracer, Self}]),
    try Fun() of
        Result -> {Result, drain_calls()}
    after
        _ = erlang:trace(all, false, [call]),
        [erlang:trace_pattern(P, false, [local]) || P <- Pattern]
    end.

%% The calls traced so far. erlang:trace_delivered/1 answers once every trace message
%% generated before the call has reached this process, so no wait on the clock decides what
%% was seen. That covers each callback, as the owner makes them before it sends the reply
%% that Fun waited for.
drain_calls() ->
    drain_calls(erlang:trace_delivered(all), []).

drain_calls(Ref, Seen) ->
    receive
        {trace, _, call, {erx_ramfs, Function, _}} -> drain_calls(Ref, [Function | Seen]);
        {trace_delivered, all, Ref} -> lists:reverse(Seen)
    end.

names_that_break_the_grammar_are_refused_before_a_callback_test() ->
    Grant = start(),
    {Replies, Called} =
        callbacks_called_during(fun() ->
                                        [{Name, call(Grant, Request)}
                                         || Name <- ?BAD_NAMES, Request <- named_requests(Grant, Name)]
                                end),
    %% An owner that answered by crashing is not an owner that refused.
    ?assert(is_process_alive(pid(Grant))),
    ?assertEqual([], [Reply || {_, Reply} <- Replies, Reply =/= {error, einval}]),
    ?assertEqual([], Called),
    %% Nothing was made.
    ?assertEqual({ok, []}, call(Grant, {readdir, open(Grant, at(Grant, []), read), 0, 4096})),
    stop(Grant).

names_at_the_limit_are_made_test() ->
    Grant = start(),
    [close(Grant, create(Grant, Name)) || Name <- ?GOOD_NAMES],
    stop(Grant).

link_texts_are_held_to_their_limit_test() ->
    Grant = start(),
    {Replies, Called} =
        callbacks_called_during(fun() ->
                                        [call(Grant, {symlink, at(Grant, []), <<"s", (integer_to_binary(Size))/binary>>,
                                                      binary:copy(<<"t">>, Size)})
                                         || Size <- [4095, 4096, 4097]]
                                end),
    ?assertMatch([{ok, _}, {error, einval}, {error, einval}], Replies),
    %% Only the 4,095-byte text reached the tree.
    ?assertEqual([make], Called),
    stop(Grant).

%% Open after unlink ----------------------------------------------------------

%% The free blocks, then the free nodes, which show a node's own charge.
free(Grant) ->
    {ok, #{bfree := Blocks, ffree := Nodes}} = call(Grant, {statfs, at(Grant, [])}),
    {Blocks, Nodes}.

%% Ends Pid and returns once it is gone. The owner that watched it learns of it a moment
%% later, in an order nothing fixes, which wait_free/2 waits out.
kill_and_wait(Pid) ->
    Monitor = monitor(process, Pid),
    exit(Pid, kill),
    receive
        {'DOWN', Monitor, process, Pid, _} -> ok
    after ?CONDITION_BOUND ->
        erlang:error({not_killed, Pid})
    end.

%% Polls until statfs shows Free again and returns ok, or returns timeout after
%% ?CONDITION_BOUND milliseconds.
wait_free(Grant, Free) ->
    wait_free(Grant, Free, erlang:monotonic_time(millisecond) + ?CONDITION_BOUND).

wait_free(Grant, Free, Deadline) ->
    case free(Grant) of
        Free ->
            ok;
        _ ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(20), wait_free(Grant, Free, Deadline);
                false -> timeout
            end
    end.

%% A process opens a file, removes it and writes it, then ends: the owner closes the
%% opens it made, so what the file held is given back.
a_dead_owners_open_file_gives_back_what_it_held_test() ->
    Grant = start(),
    Free = free(Grant),
    Agent = agent(Grant),
    {ok, Open, _} = as(Agent, {open, at(Grant, [<<"f">>]), rdwr, [create], 8#644}),
    ok = as(Agent, {unlink, at(Grant, []), <<"f">>, false}),
    {ok, 50000, _} = as(Agent, {write, Open, 0, binary:copy(<<1>>, 50000)}),
    ?assert(free(Grant) < Free),
    kill_and_wait(Agent),
    ?assertEqual(ok, wait_free(Grant, Free)),
    stop(Grant).

%% Space comes back ----------------------------------------------------------

%% A chmod through the owner changes the mode and nothing else: the size, the owner and
%% the times stay as they were.
a_chmod_through_the_grant_changes_only_the_mode_test() ->
    Grant = start(),
    make_data_file(Grant, <<"a">>),
    {ok, Before} = getattr(Grant, at(Grant, [<<"a">>])),
    ok = call(Grant, {setattr, at(Grant, [<<"a">>]), #{mode => 8#600}}),
    {ok, After} = getattr(Grant, at(Grant, [<<"a">>])),
    Kept = [size, uid, gid, atime, mtime],
    ?assertEqual({8#100644, 50000}, {maps:get(mode, Before), maps:get(size, Before)}),
    ?assertEqual(8#100600, maps:get(mode, After)),
    ?assertEqual(maps:with(Kept, Before), maps:with(Kept, After)).

%% The tree's setattr/3 takes the changes the owner decoded (erx_fs:changes()).
the_tree_takes_decoded_changes_test() ->
    ok = erx_fs_version:init(),
    {own, Tree} = erx_ramfs:init(0),
    Root = erx_ramfs_core:root(Tree),
    ?assertMatch({ok, _}, erx_ramfs:setattr({node, Root}, #{mode => 8#700}, Tree)).

%% Every way a file's bytes are given back, one after another on one tree: a file held
%% by an open with no access, closed and removed; one truncated by its place, through an
%% open one and by an open with trunc, each truncation giving its chunks back at once;
%% one renamed over; and one open in a process that is killed. statfs's free blocks and
%% nodes come back to their start each time the last name goes. A killed caller's opens
%% are closed when the owner sees its end, so the counts are awaited rather than read once.
every_way_of_letting_go_gives_the_space_back_test() ->
    Grant = start(),
    Free = free(Grant),
    Data = binary:copy(<<7>>, 50000),
    %% Written, held, closed and removed.
    make_data_file(Grant, <<"a">>),
    close(Grant, hold(Grant, [<<"a">>])),
    unlink(Grant, <<"a">>),
    ?assertEqual(ok, wait_free(Grant, Free, 100)),
    %% An empty file's own cost, against which each truncation is measured.
    make_file(Grant, <<"b">>),
    Empty = free(Grant),
    unlink(Grant, <<"b">>),
    %% Truncated to 0 by its place.
    make_data_file(Grant, <<"b">>),
    ok = call(Grant, {setattr, at(Grant, [<<"b">>]), #{size => 0}}),
    ?assertEqual(ok, wait_free(Grant, Empty, 100)),
    %% Written and truncated to 0 through an open.
    Open = open(Grant, at(Grant, [<<"b">>]), rdwr),
    {ok, 50000, _} = call(Grant, {write, Open, 0, Data}),
    ok = call(Grant, {setattr, in(Open, []), #{size => 0}}),
    close(Grant, Open),
    ?assertEqual(ok, wait_free(Grant, Empty, 100)),
    %% Written, then opened with trunc.
    make_data_file(Grant, <<"b">>),
    close(Grant, open(Grant, at(Grant, [<<"b">>]), rdwr, [trunc])),
    ?assertEqual(ok, wait_free(Grant, Empty, 100)),
    unlink(Grant, <<"b">>),
    ?assertEqual(ok, wait_free(Grant, Free, 100)),
    %% Renamed over, and the survivor removed.
    make_data_file(Grant, <<"c">>),
    make_data_file(Grant, <<"d">>),
    ok = call(Grant, {rename, at(Grant, []), <<"c">>, at(Grant, []), <<"d">>}),
    unlink(Grant, <<"d">>),
    ?assertEqual(ok, wait_free(Grant, Free, 100)),
    %% Opened, written and held by a process that is killed with its file open, then
    %% removed.
    Agent = agent(Grant),
    {ok, Written, _} = as(Agent, {open, at(Grant, [<<"e">>]), rdwr, [create], 8#644}),
    {ok, 50000, _} = as(Agent, {write, Written, 0, Data}),
    {ok, _, _} = as(Agent, {open, at(Grant, [<<"e">>]), none, [], 0}),
    exit(Agent, kill),
    unlink(Grant, <<"e">>),
    ?assertEqual(ok, wait_free(Grant, Free, 100)),
    stop(Grant).

%% A grant at its bounds ---------------------------------------------------------

-define(WRITE, 65536).

%% A grant of a tmp of Cap bytes, not sensitive, so that a case can trace it.
tmp_grant(Cap) ->
    start(#{cap => Cap}).

%% The words Process's heaps hold after a full sweep, which leaves no garbage and
%% moves every live term into the young heap.
live_words(Process) ->
    true = erlang:garbage_collect(Process),
    {garbage_collection_info, Info} = process_info(Process, garbage_collection_info),
    proplists:get_value(heap_size, Info) + proplists:get_value(old_heap_size, Info).

%% Opens of Place with no access until the grant's opens are all taken; answers the opens
%% made. The open past the last is refused with emfile.
fill_opens(Grant, Place) ->
    case call(Grant, {open, Place, none, [], 0}) of
        {ok, Open, _} -> [Open | fill_opens(Grant, Place)];
        {error, emfile} -> []
    end.

%% 64 writes of 64 KiB each through Open, all sent before any reply is read, so all are
%% in the owner's mailbox at once; answers their replies.
writes_in_flight(Grant, Open) ->
    Data = binary:copy(<<5>>, ?WRITE),
    exchange(Grant, [{write, Open, Offset * ?WRITE, Data} || Offset <- lists:seq(0, 63)]).

%% A directory chain from the open Cursor, each step an open of the directory just made
%% and the close of the one before, as deep as the cap allows or Depth at most; answers
%% its depth and the open at its bottom.
chain(Grant, Cursor, Depth) -> chain(Grant, Cursor, Depth, 0).

chain(_Grant, Cursor, Depth, Depth) ->
    {Depth, Cursor};
chain(Grant, Cursor, Depth, Made) ->
    case call(Grant, {mkdir, in(Cursor, []), <<"d">>, 8#755, false}) of
        {ok, _} ->
            Next = open(Grant, in(Cursor, [<<"d">>]), none),
            close(Grant, Cursor),
            chain(Grant, Next, Depth, Made + 1);
        {error, enospc} ->
            {Made, Cursor}
    end.

%% A directory name of 255 bytes, distinct for each N.
long_name(N) ->
    Digits = integer_to_binary(N),
    <<Digits/binary, (binary:copy(<<"x">>, 255 - byte_size(Digits)))/binary>>.

%% Opens with no access of Names in turn until the grant's opens are all taken; answers
%% the opens made.
walk_pool(Grant, Names) -> walk_pool(Grant, Names, 0).

walk_pool(Grant, Names, N) ->
    Name = lists:nth(N rem length(Names) + 1, Names),
    case call(Grant, {open, at(Grant, [Name]), none, [], 0}) of
        {ok, Open, _} -> [Open | walk_pool(Grant, Names, N + 1)];
        {error, emfile} -> []
    end.

%% Opens with no access, each walked on its own from the grant's root Depth directories
%% down the chain of "d", 16 names a record, each step's open closed once the next is
%% made, until the grant's opens are all taken; answers the opens made. The last one
%% started takes the grant's last open and cannot step, so it is closed again.
deep_pool(Grant, Depth) ->
    [First | Rest] = [lists:duplicate(min(16, Depth - At), <<"d">>) || At <- lists:seq(0, Depth - 1, 16)],
    case call(Grant, {open, at(Grant, First), none, [], 0}) of
        {ok, Open, _} ->
            case deep_steps(Grant, Open, Rest) of
                {ok, Deep} -> [Deep | deep_pool(Grant, Depth)];
                full -> []
            end;
        {error, emfile} ->
            []
    end.

deep_steps(_Grant, Open, []) ->
    {ok, Open};
deep_steps(Grant, Open, [Names | Rest]) ->
    case call(Grant, {open, in(Open, Names), none, [], 0}) of
        {ok, Next, _} -> close(Grant, Open), deep_steps(Grant, Next, Rest);
        {error, emfile} -> close(Grant, Open), full
    end.

%% Files of 4 KiB named by number in the root until the cap refuses one; answers how
%% many were made.
fill_small(Grant) -> fill_small(Grant, 0).

fill_small(Grant, N) ->
    Name = integer_to_binary(N),
    case call(Grant, {open, at(Grant, [Name]), rdwr, [create], 8#644}) of
        {ok, Open, _} ->
            Reply = call(Grant, {write, Open, 0, binary:copy(<<3>>, 4096)}),
            close(Grant, Open),
            case Reply of
                {ok, 4096, _} -> fill_small(Grant, N + 1);
                {error, enospc} -> unlink(Grant, Name), N
            end;
        {error, enospc} ->
            N
    end.

%% One open file in the root written 4 KiB at a time until the cap stops a write;
%% answers the open, left open, and the size it reached.
fill_one(Grant) ->
    Open = create(Grant, <<"big">>),
    {Open, fill_one(Grant, Open, 0, binary:copy(<<1>>, 4096))}.

fill_one(Grant, Open, Size, Data) ->
    case call(Grant, {write, Open, Size, Data}) of
        {ok, 4096, _} -> fill_one(Grant, Open, Size + 4096, Data);
        {ok, Count, _} -> Size + Count;
        {error, enospc} -> Size
    end.

%% The tree the owner holds, as the step that answers a statfs returns it, checked with
%% erx_ramfs_core:check/1: a return trace of the core's step/4 shows it.
check_tree(Grant) ->
    Owner = pid(Grant),
    1 = erlang:trace_pattern({erx_ramfs_core, step, 4}, [{'_', [], [{return_trace}]}], [local]),
    1 = erlang:trace(Owner, true, [call, {tracer, self()}]),
    try
        {ok, _} = call(Grant, {statfs, at(Grant, [])}),
        receive
            {trace, Owner, return_from, {erx_ramfs_core, step, 4}, {_, Tree}} ->
                ?assertEqual(ok, erx_ramfs_core:check(Tree))
        after ?REPLY_BOUND ->
            erlang:error(no_step_traced)
        end
    after
        _ = erlang:trace(Owner, false, [call]),
        erlang:trace_pattern({erx_ramfs_core, step, 4}, false, [local])
    end.

%% An owner still alive, its monitor never fired.
assert_serving(Grant, Monitor) ->
    receive
        {'DOWN', Monitor, process, _, Reason} -> erlang:error({owner_killed, Reason})
    after 0 ->
        ?assert(is_process_alive(pid(Grant)))
    end.

%% docs/design-tmp.md, "What a grant may hold", at a tmp of 0: the grant holds its whole set of
%% opens on the root, every creation answers enospc, and 64 writes of 64 KiB wait in the
%% owner's mailbox at once; it serves throughout.
a_tmp_of_0_serves_at_its_bounds_test() ->
    Grant = tmp_grant(0),
    Monitor = monitor(process, pid(Grant)),
    Opens = fill_opens(Grant, at(Grant, [])),
    ?assertEqual(erx_fs_owner:opens_max(), length(Opens)),
    [close(Grant, Open) || Open <- lists:nthtail(length(Opens) - 2, Opens)],
    Root = open(Grant, at(Grant, []), read),
    ?assertEqual({error, enospc}, call(Grant, {open, at(Grant, [<<"f">>]), rdwr, [create], 8#644})),
    ?assertEqual({error, enospc}, call(Grant, {mkdir, at(Grant, []), <<"d">>, 8#755, false})),
    ?assertEqual({error, enospc}, call(Grant, {symlink, at(Grant, []), <<"l">>, <<"t">>})),
    ?assert(lists:all(fun({error, _}) -> true; (_) -> false end, writes_in_flight(Grant, Root))),
    assert_serving(Grant, Monitor),
    check_tree(Grant),
    stop(Grant).

%% docs/design-tmp.md, "What a grant may hold": a client at its declared limits meets
%% them as refusals, and its owner serves on. A grant of a tmp of 64 KiB takes its
%% whole set of opens, the next is refused emfile, and with the opens closed, a file
%% written by 64 writes of 64 KiB in flight and the owner collected after each of two
%% such rounds, the owner still serves.
a_full_grant_is_refused_emfile_and_its_owner_serves_test() ->
    Grant = tmp_grant(64 * 1024),
    Monitor = monitor(process, pid(Grant)),
    Name = long_name(1),
    {ok, _} = call(Grant, {mkdir, at(Grant, []), Name, 8#755, false}),
    Opens = walk_pool(Grant, [Name]),
    ?assertEqual(erx_fs_owner:opens_max(), length(Opens)),
    ?assertEqual({error, emfile}, call(Grant, {open, at(Grant, [Name]), none, [], 0})),
    [close(Grant, Open) || Open <- Opens],
    Big = create(Grant, <<"big">>),
    lists:foreach(fun(_) ->
                          _ = writes_in_flight(Grant, Big),
                          true = erlang:garbage_collect(pid(Grant))
                  end, [first, second]),
    assert_serving(Grant, Monitor),
    stop(Grant).

%% The grant erx_ramfs_sup starts is sensitive: its state is the domain's files, so
%% process_info shows none of its dictionary, which proc_lib fills for any other process.
the_supervisors_grant_hides_its_state_test() ->
    Grant = start(maps:merge(#{cap => 0}, erx_ramfs_sup:grant_options())),
    ?assertMatch({ok, _}, getattr(Grant, at(Grant, []))),
    ?assertEqual({dictionary, []}, process_info(pid(Grant), dictionary)),
    stop(Grant).

%% docs/design-tmp.md, "What a grant may hold", at a tmp of 64 KiB, the opens on four
%% directories they share, since 4,096 directories of 255-byte names would pass the cap.
a_64_kib_tmp_serves_at_its_bounds_test() ->
    serves_at_its_bounds(64 * 1024, 4).

%% The same at a tmp of 32 MiB, each open on a directory of its own.
a_32_mib_tmp_serves_at_its_bounds_test_() ->
    {timeout, 600, fun() -> serves_at_its_bounds(32 * 1024 * 1024, erx_fs_owner:opens_max()) end}.

%% The grant's whole set of opens walked to Dirs directories of 255-byte names and 64
%% writes of 64 KiB in flight; then the opens and directories gone, the tree filled to
%% its cap with 4 KiB files, then emptied and filled with one file, every chunk of it
%% overwritten a hundred times with the writes in flight again, and then everything
%% removed and the 4 KiB files made again. The owner serves throughout and check/1 holds
%% at the end.
serves_at_its_bounds(Cap, Dirs) ->
    Grant = tmp_grant(Cap),
    Monitor = monitor(process, pid(Grant)),
    Names = [long_name(N) || N <- lists:seq(1, Dirs)],
    [{ok, _} = call(Grant, {mkdir, at(Grant, []), Name, 8#755, false}) || Name <- Names],
    Opens = walk_pool(Grant, Names),
    ?assertEqual(erx_fs_owner:opens_max(), length(Opens)),
    Spare = lists:last(Opens),
    close(Grant, Spare),
    Listing = open(Grant, at(Grant, [lists:last(Names)]), read),
    _ = writes_in_flight(Grant, Listing),
    assert_serving(Grant, Monitor),
    [close(Grant, Open) || Open <- [Listing | lists:droplast(Opens)]],
    [ok = call(Grant, {unlink, at(Grant, []), Name, true}) || Name <- Names],
    Small = fill_small(Grant),
    ?assert(Small > 0),
    [unlink(Grant, integer_to_binary(N)) || N <- lists:seq(0, Small - 1)],
    {Big, Size} = fill_one(Grant),
    ?assert(Size > 0),
    Data = binary:copy(<<9>>, ?WRITE),
    lists:foreach(fun(_) ->
                          [{ok, _, _} = call(Grant, {write, Big, At, binary:part(Data, 0, min(?WRITE, Size - At))})
                           || At <- lists:seq(0, Size - 1, ?WRITE)]
                  end, lists:seq(1, 100)),
    _ = writes_in_flight(Grant, Big),
    close(Grant, Big),
    unlink(Grant, <<"big">>),
    ?assertEqual(Small, fill_small(Grant)),
    assert_serving(Grant, Monitor),
    check_tree(Grant),
    stop(Grant).

%% docs/design-tmp.md, "What a grant may hold", the deep-open case at a tmp of 32 MiB:
%% one open stepped down one directory at a time, the deepest chain the cap allows, and
%% the rest of the grant's opens each walked on its own 400 directories down it. An
%% open's cost is fixed, so after a full sweep the opens hold no more than one grant's
%% figure (erx_fs_owner:grant_words/1) at any depth; the owner serves throughout, and
%% ends with its tree rather than climbing back out of it.
deep_fids_serve_at_their_bounds_test_() ->
    {timeout, 600,
     fun() ->
             Grant = tmp_grant(32 * 1024 * 1024),
             Monitor = monitor(process, pid(Grant)),
             {Depth, _Bottom} = chain(Grant, hold(Grant, []), infinity),
             %% A directory's node and name take a cell of 384 bytes each.
             ?assert(Depth > 32 * 1024 * 1024 div (2 * 384) - 100),
             Before = live_words(pid(Grant)),
             Opens = deep_pool(Grant, 400),
             ?assertEqual(erx_fs_owner:opens_max(), length(Opens) + 2),
             {Figure, _OffHeap} = erx_fs_owner:grant_words(16#ffffffffffffffff),
             ?assert(live_words(pid(Grant)) - Before =< Figure),
             assert_serving(Grant, Monitor),
             check_tree(Grant),
             stop(Grant)
     end}.

%% docs/design-tmp.md, "What a grant may hold": 64 opens with no access at a tmp of
%% 64 KiB, each walked by a 255-byte name carved from a binary of its own of 1 MiB; the
%% owner keeps only each name's own bytes, so after a full sweep it holds none of them.
carved_names_pin_nothing_test() ->
    Grant = tmp_grant(64 * 1024),
    Monitor = monitor(process, pid(Grant)),
    Name = long_name(1),
    {ok, _} = call(Grant, {mkdir, at(Grant, []), Name, 8#755, false}),
    Carried = [<<Name/binary, (binary:copy(<<N:32>>, 262080))/binary>> || N <- lists:seq(1, 64)],
    [{ok, _, _} = call(Grant, {open, at(Grant, [binary:part(Big, 0, 255)]), none, [], 0}) || Big <- Carried],
    true = erlang:garbage_collect(pid(Grant)),
    {binary, Held} = process_info(pid(Grant), binary),
    ?assertEqual([], [Size || {_, Size, _} <- Held, Size > 65536]),
    assert_serving(Grant, Monitor),
    check_tree(Grant),
    ?assertEqual(64, length(Carried)),
    stop(Grant).
