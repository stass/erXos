%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_tests).
-moduledoc """
EUnit tests of an `erx_fs` owner (docs/design-file-requests.md, "Trees",
"Admission", "Concurrency and failure") reached by file records, over
erx_fs_test_tree and its stale and stream variants: the shell's rows and
their ends, exports, its report, its numbers, a client that stops reading, a
revoke, crashing callbacks and inits, a flood of records, the pending root;
and, through the owner's core on a real tree, the read-only refusals of F5,
opens of directories, links met on a walk, create with and without excl,
writes answering where they landed, a size change through a read-only open,
listings fitted to their count, callbacks answering outside their shapes,
and reads that wait at a keeper. Records of the owner's own domain go bare,
tagged with a reference; another domain's go in its envelope,
`{erx_origin, D, Message}`, tagged with an entry of its sender's pools.
erx_fs_owner_tests covers the core's rows, lookups and opens on their own.
test/host/erx_fs_test.rb runs these on stock OTP and seeds a fault for each.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([log/2]).

-define(TREE, <<"test">>).
-define(CLIENT, 5).
-define(THIRD, 9).

%% Own-domain grants ------------------------------------------------------

%% A grant of the test tree with Args and Rights, {Owner, GrantNo}, unlinked.
grant(Rights) ->
    grant([], Rights, #{}).

grant(Args, Rights, Options) ->
    {ok, Owner, Handle} = erx_fs:start_link(erx_fs_test_tree, Args, Rights, Options),
    unlink(Owner),
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _}) -> Owner.

stop(Grant) ->
    exit(pid(Grant), kill).

at({_, No}, Names) -> {grant, No, Names, follow}.

%% Sends Request, a record without its tag, bare and tagged with a reference, as a
%% caller of the owner's own domain sends one: the tag.
send({Owner, _}, Request) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Request, Tag)),
    Tag.

answer(Tag) ->
    case reply_within(Tag, 2000) of
        none -> erlang:error({no_reply, Tag});
        Reply -> Reply
    end.

reply_within(Tag, Within) ->
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after Within -> none end.

call(Grant, Request) ->
    answer(send(Grant, Request)).

open(Grant, Place, Access) ->
    open(Grant, Place, Access, []).

open(Grant, Place, Access, Flags) ->
    {ok, Open, _} = call(Grant, {open, Place, Access, Flags, 8#644}),
    Open.

%% The callbacks erx_fs_test_tree reported to its observer since the last call.
tree_calls() ->
    receive {tree_call, Callback} -> [Callback | tree_calls()] after 0 -> [] end.

%% The report ------------------------------------------------------------------

%% An owner's crash report shows neither its state nor the message it was handling,
%% which hold the domain's files.
a_grants_report_shows_no_term_test() ->
    {module, erx_fs} = code:ensure_loaded(erx_fs),
    ?assert(erlang:function_exported(erx_fs, format_status, 1)),
    Secret = <<"GRANT-SECRET">>,
    Status = erx_fs:format_status(#{reason => {tree_ended, Secret}, state => {grant, Secret},
                                    message => ?ERX_FILE_MSG_RECORD(self(), {write, make_ref(), 1, 0, Secret})}),
    ?assertEqual(#{reason => tree_ended, state => hidden, message => hidden}, Status).

%% Rows and their ends ---------------------------------------------------------

%% A grant of the owner's own domain ends with what its ends_with names: the owner of
%% that one grant ends with it.
own_grant_ends_with_what_it_names_test() ->
    Holder = spawn(fun() -> receive go -> ok end end),
    Grant = grant([], rw, #{ends_with => Holder}),
    Watch = monitor(process, pid(Grant)),
    ?assertMatch({ok, #{}}, call(Grant, {getattr, at(Grant, [])})),
    Holder ! go,
    %% An owner that stays fails here, within EUnit's 5 s, so the module's other cases
    %% still run.
    receive
        {'DOWN', Watch, process, _, Reason} -> ?assertEqual({shutdown, connection_ended}, Reason)
    after 4000 ->
        stop(Grant),
        ?assert(false)
    end.

%% Another domain's records ------------------------------------------------------
%%
%% The owner's replies to another domain leave through erx_dist's stand-in, whose sends
%% the cases read from a trace of the owner's calls of erlang:send/2, as stock reaches no
%% other domain's node. The pids are built for domain D's node, so the stand-in reads D
%% from them as the BIF does.

domain_pid(D) ->
    binary_to_term(<<131, 88, 119, 9, "d@erxos11", 1:32, 0:32, D:32>>).

%% An owner of the test tree with no grant, unlinked.
bare_owner() ->
    {ok, Owner} = erx_fs:start_owner(erx_fs_test_tree, {ok, []}, #{}),
    unlink(Owner),
    Owner.

%% A grant of Owner for Domain with Rights, its number.
domain_grant(Owner, Domain, Rights) ->
    {ok, {Owner, No, ?TREE, Rights}} = erx_fs:grant(Owner, Rights, #{client => Domain, ends_with => none}),
    No.

trace_replies(Owner) ->
    _ = erlang:trace_pattern({erlang, send, 2}, true, []),
    1 = erlang:trace(Owner, true, [call]).

%% Sends Request, a record without its tag, from domain D on work entry Entry; the tag.
ask(Owner, D, Entry, Request) ->
    Tag = {work, Entry, 0},
    Owner ! {erx_origin, D, ?ERX_FILE_MSG_RECORD(domain_pid(D), erlang:insert_element(2, Request, Tag))},
    Tag.

%% Owner's reply under Tag since trace_replies/1, within Wait ms, or none.
replied(Owner, Tag, Wait) ->
    receive
        {trace, Owner, call, {erlang, send, [_, ?ERX_FILE_MSG_REPLY(Tag, Reply)]}} -> Reply
    after Wait ->
        none
    end.

asked(Owner, D, Entry, Request) ->
    replied(Owner, ask(Owner, D, Entry, Request), 2000).

%% A mkdir under grant No's root: what it answers shows whose grant it reached.
mkdir(No, Name) -> {mkdir, {grant, No, [], follow}, Name, 8#755, false}.

%% One domain's two grants on one tree keep their own rights, each record reaching the
%% grant its number names; a grant taken back answers eacces to its old number and, made
%% again, has a new one, while the other grant serves on; a third domain that sends
%% either number is answered eacces.
grants_are_their_domains_test() ->
    Owner = bare_owner(),
    Wide = domain_grant(Owner, ?CLIENT, rw),
    Narrow = domain_grant(Owner, ?CLIENT, ro),
    trace_replies(Owner),
    ?assertMatch({ok, _}, asked(Owner, ?CLIENT, 1, mkdir(Wide, <<"n1">>))),
    ?assertEqual({error, erofs}, asked(Owner, ?CLIENT, 2, mkdir(Narrow, <<"n2">>))),
    ?assertEqual({error, eacces}, asked(Owner, ?THIRD, 3, mkdir(Wide, <<"n3">>))),
    ?assertEqual({error, eacces}, asked(Owner, ?THIRD, 4, mkdir(Narrow, <<"n4">>))),
    ok = erx_fs:revoke(Owner, Narrow),
    ok = rows_left(Owner, 1, 2000),
    Again = domain_grant(Owner, ?CLIENT, ro),
    ?assertNotEqual(Narrow, Again),
    ?assertEqual({error, eacces}, asked(Owner, ?CLIENT, 5, mkdir(Narrow, <<"n5">>))),
    ?assertEqual({error, erofs}, asked(Owner, ?CLIENT, 6, mkdir(Again, <<"n6">>))),
    ?assertMatch({ok, _}, asked(Owner, ?CLIENT, 7, mkdir(Wide, <<"n7">>))),
    exit(Owner, kill).

%% Two owners of one runtime never issue one number: each record reaches its own owner's
%% grant and rights, and either number at the other owner answers eacces. The first
%% owner restarted issues a new number, its old one answers eacces there, and the second
%% owner's grant is unchanged.
two_owners_in_one_runtime_test() ->
    First = bare_owner(),
    Second = bare_owner(),
    FirstNo = domain_grant(First, ?CLIENT, rw),
    SecondNo = domain_grant(Second, ?CLIENT, ro),
    ?assertNotEqual(FirstNo, SecondNo),
    [trace_replies(Owner) || Owner <- [First, Second]],
    ?assertMatch({ok, _}, asked(First, ?CLIENT, 1, mkdir(FirstNo, <<"n1">>))),
    ?assertEqual({error, erofs}, asked(Second, ?CLIENT, 2, mkdir(SecondNo, <<"n2">>))),
    ?assertEqual({error, eacces}, asked(First, ?CLIENT, 3, mkdir(SecondNo, <<"n3">>))),
    ?assertEqual({error, eacces}, asked(Second, ?CLIENT, 4, mkdir(FirstNo, <<"n4">>))),
    exit(First, kill),
    Restarted = bare_owner(),
    RestartedNo = domain_grant(Restarted, ?CLIENT, rw),
    ?assertEqual(false, lists:member(RestartedNo, [FirstNo, SecondNo])),
    trace_replies(Restarted),
    ?assertEqual({error, eacces}, asked(Restarted, ?CLIENT, 5, mkdir(FirstNo, <<"n5">>))),
    ?assertMatch({ok, _}, asked(Restarted, ?CLIENT, 6, mkdir(RestartedNo, <<"n6">>))),
    ?assertEqual({error, erofs}, asked(Second, ?CLIENT, 7, mkdir(SecondNo, <<"n7">>))),
    [exit(Owner, kill) || Owner <- [Second, Restarted]].

%% A client domain whose connection refuses every send holds its own 16 answered records
%% in the owner, which sends none of them while it refuses and answers a second domain's
%% 100 records meanwhile. A 17th record of the first on an entry still held breaks its
%% sender's count: it is answered eagain at once, takes no row, and its refused answer is
%% counted lost. At the connection's ready notice the 16 replies go, once each and in
%% order, and the owner holds none.
a_stopped_reader_stops_no_owner_test() ->
    Owner = bare_owner(),
    Stopped = domain_grant(Owner, ?CLIENT, rw),
    Reading = domain_grant(Owner, ?THIRD, rw),
    Getattr = fun(No) -> {getattr, {grant, No, [], follow}} end,
    trace_replies(Owner),
    ok = erx_dist:refuse(?CLIENT, true),
    try
        Held = [ask(Owner, ?CLIENT, Entry, Getattr(Stopped)) || Entry <- lists:seq(0, ?ERX_FILE_RECORDS - 1)],
        Answers = [asked(Owner, ?THIRD, N rem ?ERX_FILE_RECORDS, Getattr(Reading)) || N <- lists:seq(1, 100)],
        ?assertEqual([], [A || A <- Answers, element(1, A) =/= ok]),
        ?assertMatch(#{rows := 2, records := 16, lost := 0}, erx_fs:info(Owner)),
        Past = ask(Owner, ?CLIENT, 0, Getattr(Stopped)),
        ?assertMatch(#{rows := 2, records := 16, refused := 1, lost := 1}, erx_fs:info(Owner)),
        ?assertEqual([], [Tag || Tag <- [Past | Held], replied(Owner, Tag, 0) =/= none]),
        ok = erx_dist:refuse(?CLIENT, false),
        Sent = [Tag || {_, ?ERX_FILE_MSG_REPLY(Tag, {ok, _})} <- traced_sends(Owner, 16)],
        ?assertEqual(Held, Sent),
        ?assertEqual([], traced_sends(Owner, 1)),
        ?assertMatch(#{records := 0}, erx_fs:info(Owner))
    after
        erx_dist:refuse(?CLIENT, false),
        exit(Owner, kill)
    end.

%% The next Count sends traced from Owner, in order, each within a second; fewer if no
%% more come.
traced_sends(_Owner, 0) ->
    [];
traced_sends(Owner, Count) ->
    receive
        {trace, Owner, call, {erlang, send, [To, Message]}} -> [{To, Message} | traced_sends(Owner, Count - 1)]
    after 1000 ->
        []
    end.

%% Replies a client domain's connection refused go with the domain: at its end its rows
%% drain and the owner holds none of its replies, which no one would take.
a_refused_queue_ends_with_its_domain_test() ->
    Owner = bare_owner(),
    Holder = spawn(fun() -> receive go -> ok end end),
    {ok, {Owner, No, ?TREE, rw}} = erx_fs:grant(Owner, rw, #{client => ?CLIENT, ends_with => Holder}),
    ok = erx_dist:refuse(?CLIENT, true),
    try
        _ = [ask(Owner, ?CLIENT, Entry, {getattr, {grant, No, [], follow}}) || Entry <- lists:seq(0, 2)],
        ?assertMatch(#{rows := 1, records := 3}, erx_fs:info(Owner)),
        Holder ! go,
        ok = rows_left(Owner, 0, 2000),
        ?assertMatch(#{records := 0}, erx_fs:info(Owner))
    after
        erx_dist:refuse(?CLIENT, false),
        exit(Owner, kill)
    end.

%% Waits up to Wait ms for Owner to hold Count rows.
rows_left(Owner, Count, Wait) ->
    case erx_fs:info(Owner) of
        #{rows := Count} -> ok;
        _ when Wait > 0 -> timer:sleep(10), rows_left(Owner, Count, Wait - 10);
        Info -> error({rows, Info})
    end.

%% A grant of the owner's own domain, as start_link/3 answers one: its owner and number.
own_grant(Owner) ->
    {ok, Handle} = erx_fs:grant(Owner, rw, #{}),
    {Owner, erx_fs:handle_number(Handle)}.

%% A grant taken back while a read of it waits at its keeper (docs/design-file-requests.md,
%% "Concurrency and failure"): the keeper is flushed and answers the read, eintr since it
%% had not begun, as the reply to it; the request is
%% flushed and the file closed, a further record of the caller is answered rather than
%% dropped, and the row goes while the owner serves on.
a_revoke_flushes_its_grants_held_records_test() ->
    Keeper = erx_fs_stream_tree:start_keeper(),
    {ok, Owner} = erx_fs:start_owner(erx_fs_stream_tree, {ok, Keeper}, #{}),
    unlink(Owner),
    {Owner, No} = Grant = own_grant(Owner),
    Open = open(Grant, at(Grant, [<<"s">>]), read),
    Read = send(Grant, {read, Open, 0, 16}),
    ?assertMatch([_], wait_held(Keeper, 1, 2000)),
    ok = erx_fs:revoke(Owner, No),
    ?assertEqual({error, eintr}, reply_within(Read, 2000)),
    ?assertEqual({error, eacces}, call(Grant, {getattr, at(Grant, [])})),
    ok = rows_left(Owner, 0, 2000),
    ?assert(lists:member(flushed, erx_fs_stream_tree:log(Keeper))),
    ?assertEqual(none, reply_within(Read, 0)),
    ?assert(is_process_alive(Owner)),
    exit(Owner, kill),
    unlink(Keeper),
    exit(Keeper, kill).

%% The requests Keeper holds once it holds Count, within Wait ms.
wait_held(Keeper, Count, Wait) ->
    case erx_fs_stream_tree:held(Keeper) of
        Held when length(Held) =:= Count -> Held;
        Held when Wait =< 0 -> Held;
        _ -> timer:sleep(10), wait_held(Keeper, Count, Wait - 10)
    end.

%% A callback that crashes fails the record it serves, eio, and no other: the owner's
%% core raises nothing, counts the crash, and serves its other grant on. The first grant's tree is gone,
%% so every callback of it crashes.
a_crashing_callback_fails_only_its_record_test() ->
    {Tab, O0} = core_grant(1, erx_fs_owner:new(erx_fs_owner_test_tree, shell())),
    {_, O1} = core_grant(2, O0),
    true = ets:delete(Tab),
    {T1, T2} = {make_ref(), make_ref()},
    {E1, O2} = erx_fs_owner:local_record(self(), {getattr, T1, {grant, 1, [<<"top">>], follow}}, O1),
    ?assertEqual([{error, eio}], replies(E1, T1)),
    {E2, O3} = erx_fs_owner:local_record(self(), {getattr, T2, {grant, 2, [<<"top">>], follow}}, O2),
    ?assertMatch([{ok, #{}}], replies(E2, T2)),
    ?assertMatch(#{crashed := 1}, erx_fs_owner:info(O3)).

%% A callback that raises an error or throws fails what it serves eio and is counted
%% in the core's info, while one that exits raises out of the core, so the owner ends
%% with it, as a tree that ends its owner means it to. The root's callback of a new
%% grant raises here.
a_callbacks_exit_ends_the_owner_and_its_crash_does_not_test_() ->
    Grant = fun(Raise) ->
                    {ok, Fs} = erx_fs_test_tree:init([{root_answer, fun(_) -> Raise() end}]),
                    erx_fs_owner:grant(1, own, {ok, Fs}, rw, erx_fs_owner:new(erx_fs_test_tree, shell()))
            end,
    Crashed = fun(Raise) ->
                      {{error, eio}, Core} = Grant(Raise),
                      ?assertMatch(#{crashed := 1, grants := 0}, erx_fs_owner:info(Core))
              end,
    [{"error", fun() -> Crashed(fun() -> error(boom) end) end},
     {"throw", fun() -> Crashed(fun() -> throw(boom) end) end},
     {"exit", fun() -> ?assertExit(boom, Grant(fun() -> exit(boom) end)) end}].

%% A grant numbered No of a new erx_fs_owner_test_tree in the core Owner, for the
%% owner's own domain: the tree's table and the core.
core_grant(No, Owner) ->
    {Tab, _} = Fs = erx_fs_owner_test_tree:new(),
    {ok, Root} = erx_fs_owner_test_tree:ino(Fs, []),
    {{ok, _, _}, Owner1} = erx_fs_owner:grant(No, own, {ok, {Tab, Root}}, rw, Owner),
    {Tab, Owner1}.

%% The replies under Tag among a core's effects.
replies(Effects, Tag) ->
    [R || {send_once, _, T, R} <- Effects, T =:= Tag] ++ [R || {send, _, Rs} <- Effects, {_, T, R} <- Rs, T =:= Tag].

%% The shell a core of these cases is run by, which stands for the owner's process: a
%% process other than the test, which erx_fs_owner_test_tree's pipe names its keeper.
shell() -> spawn(fun() -> ok end).

%% A tree whose init crashes refuses the grant it would start, and on a pending tree
%% answers the records its grant held as any record for no grant is; the owner, whose
%% other grants it would end, goes on.
a_crashing_init_refuses_only_its_grant_test() ->
    {ok, Owner} = erx_fs:start_owner(erx_fs_test_tree, {ok, not_a_list}, #{}),
    unlink(Owner),
    ?assertMatch({error, _}, erx_fs:grant(Owner, rw, #{})),
    ?assert(is_process_alive(Owner)),
    {ok, Pending} = erx_fs:start_owner(erx_fs_test_tree, {pending, ?TREE}, #{}),
    unlink(Pending),
    Grant = own_grant(Pending),
    Held = send(Grant, {getattr, at(Grant, [])}),
    ok = erx_fs:outcome(Pending, {ok, not_a_list}),
    ?assertEqual({error, eacces}, reply_within(Held, 2000)),
    ok = rows_left(Pending, 0, 2000),
    ?assert(is_process_alive(Pending)),
    [exit(O, kill) || O <- [Owner, Pending]].

%% What one grant may make its owner hold, erx_fs_owner:grant_words/1, is what a grant
%% at its bounds holds: a grant's whole set of opens taken on one file, each reading it,
%% and the next refused emfile; after a full sweep the owner's live words beyond those
%% it held before the opens stay within the figure for the tree's handle. The figure
%% is a worst case, of the largest qids and handles, so this tree's small ones sit
%% about 30 words an open under it; its seeded fault holds 64 words more an open.
a_full_grant_holds_within_its_figure_test() ->
    Owner = bare_owner(),
    Grant = own_grant(Owner),
    ok = call(Grant, {close, open(Grant, at(Grant, [<<"f">>]), rdwr, [create])}),
    Before = live_words(Owner),
    Opens = [open(Grant, at(Grant, [<<"f">>]), read) || _ <- lists:seq(1, erx_fs_owner:opens_max())],
    ?assertEqual({error, emfile}, call(Grant, {open, at(Grant, [<<"f">>]), read, [], 8#644})),
    {Figure, _OffHeap} = erx_fs_owner:grant_words({16#ffffffffffffffff, read, false}),
    Held = live_words(Owner) - Before,
    ?assert(Held =< Figure),
    ?assertEqual(erx_fs_owner:opens_max(), length(Opens)),
    exit(Owner, kill).

%% The words Process's heaps hold after a full sweep: the sweep leaves no garbage
%% and moves every live term into the young heap.
live_words(Process) ->
    true = erlang:garbage_collect(Process),
    {garbage_collection_info, Info} = process_info(Process, garbage_collection_info),
    proplists:get_value(heap_size, Info) + proplists:get_value(old_heap_size, Info).

%% An owner of one client (docs/design-files.md, "Bounds") ------------------

%% An owner of Module's tree from Args whose one grant is for domain D, unlinked, and
%% the grant's number.
lone_grant(Module, Args, D) ->
    {ok, Owner, {Owner, No, _Tree, rw}} = erx_fs:start_link(Module, Args, rw, #{client => D, ends_with => none}),
    unlink(Owner),
    {Owner, No}.

%% An owner whose one grant is for another domain has that one client: it runs under
%% erx_fs:grant_heap/0's words and takes no second grant. Its grant at its full counts,
%% every open taken and the next refused emfile, and a record held on each work entry
%% by a connection that refuses its replies, lives under that bound through full
%% sweeps. Replies held off the heap at their full frames take at most the off-heap
%% part of the figure, which the bound counts four times over (erx_fs:grant_heap/0).
a_full_grant_of_one_client_lives_under_its_bound_test() ->
    {Owner, No} = lone_grant(erx_fs_test_tree, [], ?CLIENT),
    Bound = erx_fs:grant_heap(),
    ?assertMatch({max_heap_size, #{size := Bound, kill := true, include_shared_binaries := true}},
                 process_info(Owner, max_heap_size)),
    ?assertEqual({error, lone}, erx_fs:grant(Owner, rw, #{client => ?THIRD, ends_with => none})),
    trace_replies(Owner),
    Open = fun(N) -> asked(Owner, ?CLIENT, N rem ?ERX_FILE_RECORDS, {open, {grant, No, [<<"f">>], follow}, read, [], 0}) end,
    Opens = [Open(N) || N <- lists:seq(1, erx_fs_owner:opens_max())],
    ?assertEqual([], [Answer || Answer <- Opens, element(1, Answer) =/= ok]),
    ?assertEqual({error, emfile}, Open(0)),
    ok = erx_dist:refuse(?CLIENT, true),
    try
        _ = [ask(Owner, ?CLIENT, Entry, {getattr, {grant, No, [], follow}}) || Entry <- lists:seq(0, ?ERX_FILE_RECORDS - 1)],
        ?assertMatch(#{records := ?ERX_FILE_RECORDS}, erx_fs:info(Owner)),
        [true = erlang:garbage_collect(Owner) || _ <- lists:seq(1, 4)],
        ?assert(is_process_alive(Owner))
    after
        erx_dist:refuse(?CLIENT, false),
        exit(Owner, kill)
    end.

%% Its kill past that bound ends that one client's grant alone: erx_ramfs holds a
%% file's bytes in its owner, so a file past erx_fs:grant_heap/0's words twice over
%% ends its owner killed, while another client's owner under the same bound serves on.
%% The client's records then answer eio from its domain's sender
%% (erx_file_sender_tests, an_owners_end_test).
an_owner_of_one_client_past_its_bound_ends_alone_test() ->
    ok = erx_fs_version:init(),
    Block = 65536,
    Bytes = 2 * erx_fs:grant_heap() * erlang:system_info(wordsize),
    {Past, No} = lone_grant(erx_ramfs, 2 * Bytes, ?CLIENT),
    {Other, OtherNo} = lone_grant(erx_ramfs, Block, ?THIRD),
    Watch = monitor(process, Past),
    [trace_replies(Owner) || Owner <- [Past, Other]],
    {ok, Big, _} = asked(Past, ?CLIENT, 0, {open, {grant, No, [<<"big">>], follow}, rdwr, [create], 8#644}),
    Data = binary:copy(<<7>>, Block),
    Blocks = lists:seq(0, Bytes div Block),
    Write = fun(N) -> replied(Past, ask(Past, ?CLIENT, N rem ?ERX_FILE_RECORDS, {write, Big, N * Block, Data}), 500) end,
    Written = lists:takewhile(fun(N) -> Write(N) =/= none end, Blocks),
    ?assert(length(Written) < length(Blocks)),
    ?assertEqual(killed, receive {'DOWN', Watch, process, Past, Reason} -> Reason after 2000 -> none end),
    ?assertMatch({ok, _}, asked(Other, ?THIRD, 0, {getattr, {grant, OtherNo, [], follow}})),
    exit(Other, kill).

%% The pending root (docs/design-startup.md, "The pending root") -----------

%% A grant of the test tree whose root is pending, with Options, unlinked.
pending_grant(Options) ->
    {ok, Owner} = erx_fs:start_owner(erx_fs_test_tree, {pending, ?TREE}, #{}),
    unlink(Owner),
    {ok, {Owner, No, ?TREE, rw}} = erx_fs:grant(Owner, rw, Options),
    {Owner, No}.

%% A pending tree holds its own domain's records as a sender holds another domain's:
%% file_records of them, and one past is answered eagain at once and counted. At the
%% outcome the held ones run and are answered, once each.
a_pending_tree_holds_file_records_of_its_own_domain_test() ->
    Grant = pending_grant(#{}),
    Tags = [send(Grant, {getattr, at(Grant, [])}) || _ <- lists:seq(1, ?ERX_FILE_RECORDS + 1)],
    {Held, [Past]} = lists:split(?ERX_FILE_RECORDS, Tags),
    ?assertEqual({error, eagain}, answer(Past)),
    ?assertMatch(#{refused := 1}, erx_fs:info(pid(Grant))),
    ?assertEqual(none, reply_within(hd(Held), 0)),
    ok = erx_fs:outcome(pid(Grant), {ok, []}),
    ?assertMatch([{ok, _}], lists:usort([setelement(2, answer(Tag), x) || Tag <- Held])),
    ?assertEqual(none, reply_within(hd(Held), 100)),
    stop(Grant).

%% A pending grant answers its start at once; a getattr and an open sent before the
%% outcome are answered none before it and both, in order, after it, and the open reads
%% what the outcome's tree holds.
a_pending_grant_runs_pipelined_requests_after_its_outcome_test() ->
    Grant = pending_grant(#{}),
    Tags = [send(Grant, Request) || Request <- [{getattr, at(Grant, [<<"x">>])},
                                                {open, at(Grant, [<<"x">>]), read, [], 0}]],
    ?assertEqual([none, none], [reply_within(Tag, 100) || Tag <- Tags]),
    ok = erx_fs:outcome(pid(Grant), {ok, [{file, <<"x">>, <<"hello">>}]}),
    [Attr, {ok, Open, _}] = [answer(Tag) || Tag <- Tags],
    ?assertMatch({ok, #{size := 5}}, Attr),
    ?assertEqual({ok, <<"hello">>}, call(Grant, {read, Open, 0, 100})),
    stop(Grant).

%% The connection's 'DOWN' while the root is pending ends the grant's row and not its
%% owner: its held record is never run, even at the outcome, and its number answers
%% eacces from then on.
a_pending_grant_ends_with_its_connection_test() ->
    Connection = spawn(fun() -> receive stop -> ok end end),
    Grant = pending_grant(#{ends_with => Connection}),
    Held = send(Grant, {getattr, at(Grant, [])}),
    Connection ! stop,
    ok = rows_left(pid(Grant), 0, 2000),
    ok = erx_fs:outcome(pid(Grant), {ok, []}),
    ?assertEqual({error, eacces}, reply_within(Held, 2000)),
    ?assertEqual({error, eacces}, call(Grant, {getattr, at(Grant, [])})),
    stop(Grant).

%% An outcome whose root is no directory, or names another tree than the pending one its
%% mint answered, ends the grant's row
%% with one log line: its held record is answered as any record for no grant is and
%% never run, and the owner, which another grant's client may be using, goes on.
a_refused_pending_root_ends_the_grant_test_() ->
    File = fun({ok, Tree, _, _}) -> {ok, Tree, 6, {0, 0, 6}} end,
    [fun() -> refused_pending_root([{root_answer, File}]) end,
     fun() -> refused_pending_root([{name, <<"other">>}]) end].

refused_pending_root(Args) ->
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{test => self()}, level => all}),
    try
        Grant = pending_grant(#{}),
        Held = send(Grant, {getattr, at(Grant, [])}),
        ok = erx_fs:outcome(pid(Grant), {ok, Args}),
        ?assertEqual({error, eacces}, answer(Held)),
        ?assertMatch(#{rows := 0}, erx_fs:info(pid(Grant))),
        ?assertMatch([_], pending_root_log([])),
        stop(Grant)
    after
        logger:remove_handler(?MODULE)
    end.

%% The log lines a grant's refused root gave, as the handler handed them over.
pending_root_log(Lines) ->
    receive
        {logged, #{msg := {Format, _}}} when is_list(Format) ->
            pending_root_log([Format || lists:prefix("files: a grant for", Format)] ++ Lines)
    after 100 ->
        Lines
    end.

-doc false.
log(Event, #{config := #{test := Test}}) ->
    Test ! {logged, Event}.

%% The core on a real tree ---------------------------------------------------------

%% F5: a read-only grant refuses every record that changes anything, erofs, before any
%% callback, and still reads.
read_only_grants_refuse_every_writing_operation_test_() ->
    [fun() -> read_only_refuses(N) end || N <- lists:seq(1, length(writes({self(), 0})))] ++
        [fun() ->
                 Grant = grant([], ro, #{}),
                 ?assertEqual({ok, <<>>}, call(Grant, {read, open(Grant, at(Grant, [<<"f">>]), read), 0, 10})),
                 stop(Grant)
         end].

read_only_refuses(N) ->
    Grant = grant([{observer, self()}], ro, #{}),
    _ = tree_calls(),
    ?assertEqual({error, erofs}, call(Grant, lists:nth(N, writes(Grant)))),
    ?assertEqual([], tree_calls()),
    stop(Grant).

%% Every kind of record that changes the tree, through Grant.
writes(G) ->
    Root = at(G, []),
    [{open, at(G, [<<"f">>]), write, [], 0}, {open, at(G, [<<"f">>]), rdwr, [], 0},
     {open, at(G, [<<"f">>]), read, [trunc], 0}, {open, at(G, [<<"n">>]), read, [create], 8#644},
     {mkdir, Root, <<"d">>, 8#755, false}, {unlink, Root, <<"f">>, false},
     {rename, Root, <<"f">>, Root, <<"g">>}, {link, at(G, [<<"f">>]), Root, <<"h">>},
     {symlink, Root, <<"s">>, <<"t">>}, {setattr, at(G, [<<"f">>]), #{mode => 8#600}}].

%% An open with directory opens only a directory: of a file it is enotdir.
lopen_with_directory_opens_only_a_directory_test() ->
    Grant = grant(rw),
    ?assertEqual({error, enotdir}, call(Grant, {open, at(Grant, [<<"f">>]), read, [directory], 0})),
    ?assertMatch({ok, _, _}, call(Grant, {open, at(Grant, [<<"a">>]), read, [directory], 0})),
    stop(Grant).

%% A walk that meets a link short of its last name stops there, says how many names it
%% walked, and runs nothing past it.
walk_through_a_link_stops_at_it_test() ->
    Grant = grant([{observer, self()}], rw, #{}),
    _ = tree_calls(),
    ?assertMatch({walked, place, 0, link, [{2, _, _}]}, call(Grant, {getattr, at(Grant, [<<"l">>, <<"b">>])})),
    ?assertEqual([], [C || C <- tree_calls(), C =/= walk]),
    stop(Grant).

%% Two opens with create of one new name both succeed, the second opening what the first
%% made; one with excl answers eexist.
two_openers_of_one_new_name_both_succeed_test() ->
    Grant = grant(rw),
    Create = {open, at(Grant, [<<"n">>]), rdwr, [create], 8#644},
    ?assertMatch([{ok, _, _}, {ok, _, _}], [call(Grant, Create), call(Grant, Create)]),
    stop(Grant).

lcreate_with_exclusive_answers_eexist_test() ->
    Grant = grant(rw),
    ?assertMatch({ok, _, _}, call(Grant, {open, at(Grant, [<<"n">>]), rdwr, [create, excl], 8#644})),
    ?assertEqual({error, eexist}, call(Grant, {open, at(Grant, [<<"n">>]), rdwr, [create, excl], 8#644})),
    ?assertEqual({error, eexist}, call(Grant, {open, at(Grant, [<<"f">>]), rdwr, [create, excl], 8#644})),
    stop(Grant).

%% A write answers its count and where it wrote: through an append open, at the end,
%% wherever it was sent; so two appenders' writes land one after the other.
append_answers_order_two_appenders_test() ->
    Grant = grant(rw),
    First = open(Grant, at(Grant, [<<"f">>]), write, [append]),
    Second = open(Grant, at(Grant, [<<"f">>]), write, [append]),
    ?assertEqual({ok, 3, 0}, call(Grant, {write, First, 0, <<"abc">>})),
    ?assertEqual({ok, 2, 3}, call(Grant, {write, Second, 0, <<"de">>})),
    ?assertEqual({ok, 1, 5}, call(Grant, {write, First, 0, <<"f">>})),
    ?assertEqual({ok, <<"abcdef">>}, call(Grant, {read, open(Grant, at(Grant, [<<"f">>]), read), 0, 10})),
    stop(Grant).

write_answers_where_it_wrote_test() ->
    Grant = grant(rw),
    Open = open(Grant, at(Grant, [<<"f">>]), write),
    ?assertEqual({ok, 4, 7}, call(Grant, {write, Open, 7, <<"data">>})),
    stop(Grant).

%% A size change through an open is the open's, as ftruncate's is: through one opened
%% only for reading the owner refuses it before any callback, by its node's place it
%% is not. erx_fs_owner_test_tree takes every setattr, so the refusal is the owner's.
truncate_through_a_read_only_open_is_refused_test() ->
    {Tab, O0} = core_grant(1, erx_fs_owner:new(erx_fs_owner_test_tree, shell())),
    {T1, T2, T3} = {make_ref(), make_ref(), make_ref()},
    {E1, O1} = erx_fs_owner:local_record(self(), {open, T1, {grant, 1, [<<"top">>], follow}, read, [], 0}, O0),
    [{ok, Open, _}] = replies(E1, T1),
    {E2, O2} = erx_fs_owner:local_record(self(), {setattr, T2, {open, Open, [], follow}, #{size => 0}}, O1),
    ?assertEqual([{error, einval}], replies(E2, T2)),
    ?assertEqual(0, erx_fs_owner_test_tree:calls({Tab, none}, setattr)),
    {E3, _} = erx_fs_owner:local_record(self(), {setattr, T3, {grant, 1, [<<"top">>], follow}, #{size => 0}}, O2),
    ?assertEqual([ok], replies(E3, T3)).

%% A listing fills its count with as many entries as fit as they are packed, and a count
%% too small for the first entry is einval.
readdir_fills_its_count_test() ->
    Grant = grant(rw),
    [{ok, _} = call(Grant, {mkdir, at(Grant, [<<"a">>]), <<(integer_to_binary(N))/binary, (binary:copy(<<"x">>, 18))/binary>>, 8#755, false})
     || N <- lists:seq(10, 49)],
    Open = open(Grant, at(Grant, [<<"a">>]), read),
    Entry = ?ERX_P9_DIRENT_FIXED + 20,
    {ok, Fitted} = call(Grant, {readdir, Open, 0, 10 * Entry}),
    ?assert(length(Fitted) >= 10),
    ?assert(lists:sum([?ERX_P9_DIRENT_FIXED + byte_size(Name) || {_, _, _, Name} <- Fitted]) =< 10 * Entry),
    ?assertEqual({error, einval}, call(Grant, {readdir, Open, 0, ?ERX_P9_DIRENT_FIXED})),
    stop(Grant).

%% A readdir, mkdir or rename that names a file or a link where it needs a directory
%% reaches no tree: enotdir.
directory_operations_on_a_file_or_a_link_reach_no_tree_test() ->
    Grant = grant([{observer, self()}], rw, #{}),
    File = open(Grant, at(Grant, [<<"f">>]), read),
    _ = tree_calls(),
    ?assertEqual({error, enotdir}, call(Grant, {readdir, File, 0, 4096})),
    ?assertEqual({error, enotdir}, call(Grant, {mkdir, at(Grant, [<<"f">>]), <<"d">>, 8#755, false})),
    ?assertEqual([], [C || C <- tree_calls(), C =/= walk]),
    stop(Grant).

%% A tree's answers outside the erx_fs behaviour (erx_fs_stale_tree) are eio at the
%% client, and the owner serves on.
stale(Args) ->
    {ok, Owner, Handle} = erx_fs:start_link(erx_fs_stale_tree, Args, rw, #{}),
    unlink(Owner),
    {Owner, erx_fs:handle_number(Handle)}.

answers_with_a_state_are_eio_in_the_grant_test() ->
    Grant = stale([{stale, [make, getattr]}]),
    ?assertEqual({error, eio}, call(Grant, {mkdir, at(Grant, []), <<"d">>, 8#755, false})),
    ?assertEqual({error, eio}, call(Grant, {getattr, at(Grant, [<<"a">>])})),
    ?assertMatch({ok, _, _}, call(Grant, {open, at(Grant, [<<"a">>]), read, [], 0})),
    stop(Grant).

improper_listing_is_eio_test() ->
    Grant = stale([{malformed, [readdir]}]),
    Open = open(Grant, at(Grant, []), read),
    ?assertEqual({error, eio}, call(Grant, {readdir, Open, 0, 4096})),
    ?assertMatch({ok, #{}}, call(Grant, {getattr, at(Grant, [])})),
    stop(Grant).

%% Waiting reads (erx_fs_stream_tree) ---------------------------------------------

stream() ->
    Keeper = erx_fs_stream_tree:start_keeper(),
    {ok, Owner, Handle} = erx_fs:start_link(erx_fs_stream_tree, Keeper, rw, #{}),
    unlink(Owner),
    {{Owner, erx_fs:handle_number(Handle)}, Keeper}.

stop_stream({Grant, Keeper}) ->
    stop(Grant),
    unlink(Keeper),
    exit(Keeper, kill).

%% A read that waits at its keeper holds up no write: the write is answered first, and
%% the bytes the keeper is handed then answer the read, once.
a_write_is_answered_while_a_read_waits_test() ->
    {Grant, Keeper} = Stream = stream(),
    In = open(Grant, at(Grant, [<<"s">>]), read),
    Out = open(Grant, at(Grant, [<<"s">>]), write),
    Read = send(Grant, {read, In, 0, 16}),
    ?assertMatch({ok, 3, _}, call(Grant, {write, Out, 0, <<"cmd">>})),
    ?assertEqual(none, reply_within(Read, 0)),
    [_] = wait_held(Keeper, 1, 2000),
    ok = erx_fs_stream_tree:hand(Keeper, <<"bytes">>),
    ?assertEqual({ok, <<"bytes">>}, answer(Read)),
    ?assertEqual(none, reply_within(Read, 100)),
    stop_stream(Stream).

%% A keeper's end answers each read it held eio, and the owner goes on.
a_keepers_end_answers_its_reads_eio_test() ->
    {Grant, Keeper} = stream(),
    In = open(Grant, at(Grant, [<<"s">>]), read),
    Reads = [send(Grant, {read, In, 0, 16}) || _ <- [1, 2]],
    [_, _] = wait_held(Keeper, 2, 2000),
    unlink(Keeper),
    exit(Keeper, kill),
    ?assertEqual([{error, eio}, {error, eio}], [answer(Read) || Read <- Reads]),
    ?assert(is_process_alive(pid(Grant))),
    stop(Grant).

%% A keeper's answer is held to the record it answers: a read of 16 bytes answered with
%% 40 reaches the caller eio. The core's pipe p waits with the caller
%% as its keeper (erx_fs_owner_test_tree).
a_keepers_answer_is_held_to_its_shapes_test() ->
    {_, O0} = core_grant(1, erx_fs_owner:new(erx_fs_owner_test_tree, shell())),
    {T1, T2} = {make_ref(), make_ref()},
    {E1, O1} = erx_fs_owner:local_record(self(), {open, T1, {grant, 1, [<<"p">>], follow}, read, [], 0}, O0),
    [{ok, Open, _}] = replies(E1, T1),
    {E2, O2} = erx_fs_owner:local_record(self(), {read, T2, Open, 0, 16}, O1),
    [{wait, own, T2, _, _}] = [E || {wait, _, _, _, _} = E <- E2],
    Alias = make_ref(),
    {E3, _} = erx_fs_owner:answered(Alias, {ok, binary:copy(<<1>>, 40)}, erx_fs_owner:waiting(own, T2, Alias, O2)),
    ?assertEqual([{error, eio}], replies(E3, T2)).

%% Listings made by erx_fs_node ------------------------------------------------------

%% A made listing's pages cost their own entries, not the entries before them: listing
%% four times the entries costs well under six times the reductions.
made_listing_pages_cost_their_own_entries_test() ->
    Cost = fun(N) ->
                   Handle = erx_fs_node:listing([{{0, 0, I}, ?ERX_P9_DT_REG, integer_to_binary(I)}
                                                 || I <- lists:seq(1, N)]),
                   true = erlang:garbage_collect(),
                   {reductions, Before} = process_info(self(), reductions),
                   N = length(made_pages(Handle, 0)),
                   {reductions, After} = process_info(self(), reductions),
                   After - Before
           end,
    Small = Cost(2000),
    ?assert(Cost(8000) < 6 * Small).

made_pages(Handle, Offset) ->
    case erx_fs_node:readdir(Handle, Offset, 16) of
        {ok, []} -> [];
        {ok, Page} -> Page ++ made_pages(Handle, Offset + length(Page))
    end.
