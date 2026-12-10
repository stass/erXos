%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% A program's own /dev (docs/design-files.md, "A program's window") over the real window
%% system of erx_win_tests's fixture: erx_winfs under the single policy, erx_win and
%% erx_draw_conn, with the tree started as erx_session_export:start_window/1 starts it, an
%% erx_session_export grant in program-window mode. The test is the program: a client of
%% that grant of the owner's own domain, sending file records as the handler sends them
%% once the resolver has reduced a path to plain names (docs/design-file-requests.md, "The
%% file record"). A recorder traces erx_winfs's walk/3 and write/4, the display's side of
%% every walk and every write, so a case can show that nothing the program sends reaches
%% the window's ctl or directory. test/host/erx_win_test.rb runs these cases with the
%% fixture's and applies the seeded faults.
%%
%% Cases: the corpus of the program's requests reaches no walk and no write at the display;
%% a window removed and made again under the same name is never reached through the old
%% tree; a resize reaches the program as an r record of mouse, after which ctl shows the
%% new rectangle; a kbd read waiting for a key holds up no other request of the grant, a
%% flush answers it eintr and gives the next key to the next read, and the window's end
%% answers a read still held eio; the connection sends one read of a file to the display
%% at a time, so the kbd reads waiting on two windows send one read each on to the
%% display and leave the session's display grant free for a present, and a read flushed while it waits behind another never reaches the
%% display; start_window/1's handler and its tree end at the connection's end; erx_win's
%% clipboard probe answers the grant's clipboard, an open
%% the display refuses leaves its opener unwatched by the display's grant, and an open
%% has the grant watch its opener.

-module(erx_win_dev_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(SERVICE, screen).
-define(CLIP, clip).
-define(SYSTEM, 1).
-define(SESSION, 10).
-define(WAIT, 5000).
-define(WINDOW_DEV, [<<"null">>, <<"tty">>, <<"urandom">>, <<"zero">>, <<"draw">>, <<"ctl">>, <<"kbd">>,
                     <<"mouse">>, <<"wctl">>, <<"label">>]).

%% Fixtures ------------------------------------------------------------------

%% The case under erx_win_tests's fixture, with a program's /dev on a window named w1;
%% the tree's grant and any tracing end with the case.
with_dev(Case) ->
    erx_win_tests:with(fun(Fixture) ->
                               #{tree := Tree} = Dev = dev(<<"w1">>),
                               try Case(Fixture, Dev)
                               after
                                   _ = erlang:trace(all, false, [call]),
                                   exit(pid(Tree), kill)
                               end
                       end).

%% The window, its connection and the tree's grant, as erx_session_export:start_window/1 makes
%% them, presented once, but for the window's name, Name, which the cases walk to, the tree's end, which
%% with_dev/1 brings about rather than the test process's, and the link to the connection.
dev(Name) ->
    ok = erx_fs_version:init(),
    {ok, Window} = erx_win:open(?SERVICE, #{name => Name}),
    %% Its frame on the screen, so the keys the cases type reach it.
    ok = erx_win:present(Window, []),
    {ok, Conn} = erx_draw_conn:start(#{window => Window}),
    Args = #{window => #{window => Window, conn => Conn, display => ?SERVICE,
                         clipboard => erx_win:clipboard(?SERVICE)}},
    Tree = started(erx_fs:start_link(erx_session_export, Args, rw, #{client => own})),
    unlink(pid(Tree)),
    #{tree => Tree, window => Window, conn => Conn}.

%% One record and its reply.
call(Grant, Record) ->
    case replied(send(Grant, Record), ?WAIT) of
        none -> erlang:error({no_reply, Record});
        Reply -> Reply
    end.

%% One record sent and not waited for, as a client of the owner's own domain sends it:
%% bare, its tag a fresh reference, which its reply carries.
send({Owner, _No}, Record) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), setelement(2, Record, Tag)),
    Tag.

%% The reply to the record tagged Tag, or none when none arrives within Wait milliseconds.
replied(Tag, Wait) ->
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after Wait -> none end.

%% A cancel of the record tagged Tag, which has no reply of its own.
cancel({Owner, _No}, Tag) ->
    Owner ! ?ERX_FILE_MSG_RECORD(self(), {cancel, Tag}),
    ok.

%% An open of Path from Grant's root with no access, as a walk reaches it: the open, or
%% the walk's error, enoent for one that stopped short.
walk(Grant, Path) ->
    open(Grant, Path, none).

%% An open of Path with the access of the 9P2000.L access mode Flags, or none.
open({_, No} = Grant, Path, Flags) ->
    case call(Grant, {open, tag, {grant, No, Path, follow}, access(Flags), [], 0}) of
        {ok, N, _Qids} -> {ok, N};
        {walked, _, _, _, _} -> {error, enoent};
        {error, _} = Error -> Error
    end.

access(none) -> none;
access(0) -> read;
access(?ERX_P9_O_WRONLY) -> write;
access(?ERX_P9_O_RDWR) -> rdwr.

read(Grant, Path, Count) ->
    maybe
        {ok, N} ?= open(Grant, Path, 0),
        call(Grant, {read, tag, N, 0, Count})
    end.

write(Grant, Path, Bytes) ->
    maybe
        {ok, N} ?= open(Grant, Path, ?ERX_P9_O_RDWR),
        call(Grant, {write, tag, N, 0, Bytes})
    end.

%% Count reads of the grant's kbd, each sent and not waited for.
send_reads(Grant, Count) ->
    {ok, Kbd} = open(Grant, [<<"dev">>, <<"kbd">>], 0),
    [send(Grant, {read, tag, Kbd, 0, 64}) || _ <- lists:seq(1, Count)].

listing(Grant, Path) ->
    {ok, N} = open(Grant, Path, 0),
    {ok, Entries} = call(Grant, {readdir, tag, N, 0, 8192}),
    [Name || {_Ino, _Offset, _Type, Name} <- Entries].

%% The rectangle the tree's ctl shows: its fifth to eighth fields.
ctl_rect(Tree) ->
    {ok, Text} = read(Tree, [<<"dev">>, <<"ctl">>], 4096),
    [binary_to_integer(Field) || Field <- lists:sublist(binary:split(Text, <<" ">>, [global, trim_all]), 5, 4)].

%% Records erx_winfs's walk/3 and write/4 calls, in any process, from now until
%% recorded/1: each walk as {walk, Node, Name} and each write as {write, Node, Bytes}.
record() ->
    Recorder = spawn_link(fun() -> recording([]) end),
    1 = erlang:trace_pattern({erx_winfs, walk, 3}, true, [local]),
    1 = erlang:trace_pattern({erx_winfs, write, 4}, true, [local]),
    _ = erlang:trace(all, true, [call, {tracer, Recorder}]),
    Recorder.

recording(Calls) ->
    receive
        {trace, _, call, {erx_winfs, walk, [Node, Name, _]}} -> recording([{walk, Node, Name} | Calls]);
        {trace, _, call, {erx_winfs, write, [Node, _, Bytes, _]}} -> recording([{write, Node, Bytes} | Calls]);
        {recorded, Test} -> Test ! {recorded, lists:reverse(Calls)}
    end.

%% What the recorder saw, every trace message delivered first.
recorded(Recorder) ->
    _ = erlang:trace(all, false, [call]),
    Ref = erlang:trace_delivered(all),
    receive {trace_delivered, all, Ref} -> ok end,
    _ = erlang:trace_pattern({erx_winfs, '_', '_'}, false, [local]),
    Recorder ! {recorded, self()},
    receive {recorded, Calls} -> Calls after ?WAIT -> error(no_record) end.

%% A clipboard-carrying grant of the display for the same session, installed where the
%% stand-in erx:cap/1 finds it as ?CLIP.
clipboard_grant() ->
    Tag = erlang:unique_integer([positive]),
    erx_winfs ! {erx_origin, ?SYSTEM, {erx_facet_mint, Tag, ?SERVICE, ?SESSION, root,
                                       #{session => true, windows => 2, clipboard => true}}},
    Grant = receive {minted, Tag, {ok, G, _Tree}} -> G after ?WAIT -> error(no_mint) end,
    persistent_term:put({erx_stand_in, cap, ?CLIP}, Grant),
    persistent_term:put({erx_stand_in, owner, Grant}, ?SESSION),
    persistent_term:put({erx_stand_in, file_grant, ?CLIP}, erlang:append_element(Grant, rw)),
    Grant.

%% Whether Grant watches Owner, as a grant watches a client of its own domain holding an
%% open of it.
watches(Grant, Owner) ->
    {monitored_by, Watchers} = process_info(Owner, monitored_by),
    lists:member(pid(Grant), Watchers).

%% Runs Fun in a process of its own that stays alive, so the opens it makes stay its own
%% until it ends: its answer and the process.
in_holder(Fun) ->
    Test = self(),
    Holder = spawn(fun() -> Test ! {held, self(), Fun()}, receive stop -> ok end end),
    receive {held, Holder, Answer} -> {Answer, Holder} after ?WAIT -> error(no_holder) end.

%% Cases ---------------------------------------------------------------------

the_corpus_reaches_no_window_file_test() ->
    with_dev(fun(_Fixture, #{tree := Tree}) ->
        Recorder = record(),
        ?assertEqual([<<"dev">>], listing(Tree, [])),
        ?assertEqual(?WINDOW_DEV, listing(Tree, [<<"dev">>])),
        Each = [{Name, walk(Tree, [<<"dev">>, Name])} || Name <- ?WINDOW_DEV],
        ?assertEqual([], [Name || {Name, Walked} <- Each, element(1, Walked) =/= ok]),
        %% /dev/ctl is the connection's 144 bytes, and no open of it writes.
        {ok, Ctl} = read(Tree, [<<"dev">>, <<"ctl">>], 4096),
        ?assertEqual(144, byte_size(Ctl)),
        ?assertEqual({error, eacces}, open(Tree, [<<"dev">>, <<"ctl">>], ?ERX_P9_O_WRONLY)),
        ?assertEqual({error, eacces}, write(Tree, [<<"dev">>, <<"ctl">>], <<"present 0 0 1 1\n">>)),
        %% No name leads into the window's directory.
        ?assertMatch({error, _}, walk(Tree, [<<"dev">>, <<"kbd">>, <<"x">>])),
        ?assertMatch({error, _}, walk(Tree, [<<"dev">>, <<"kbd">>, <<"ctl">>])),
        ?assertMatch({error, _}, walk(Tree, [<<"dev">>, <<"w1">>, <<"ctl">>])),
        ?assertMatch({error, _}, walk(Tree, [<<"dev">>, <<"w1">>])),
        ?assertMatch({error, _}, walk(Tree, [<<"w1">>])),
        %% The one relayed write the corpus makes shows the recorder sees the display's side.
        {ok, 2, _} = write(Tree, [<<"dev">>, <<"label">>], <<"me">>),
        ?assertMatch([{write, {file, _, _, label}, <<"me">>}], recorded(Recorder))
    end).

a_window_removed_under_the_program_is_never_reached_again_test() ->
    with_dev(fun(#{grant := Display}, #{tree := Tree}) ->
        %% The session removes w1 through its own grant and makes another w1.
        {ok, Old} = walk(Display, [<<"w1">>]),
        ok = call(Display, {remove, tag, Old}),
        {ok, New} = erx_win:open(?SERVICE, #{name => <<"w1">>}),
        {ok, 3, _} = erx_win:write_at(New, label, 0, <<"new">>),
        Recorder = record(),
        ?assertMatch({error, _}, read(Tree, [<<"dev">>, <<"label">>], 64)),
        ?assertMatch({error, _}, write(Tree, [<<"dev">>, <<"label">>], <<"evil">>)),
        ?assertMatch({error, _}, write(Tree, [<<"dev">>, <<"wctl">>], <<"move -r 0 0 2 2\n">>)),
        Calls = recorded(Recorder),
        ?assertEqual({ok, <<"new">>}, erx_win:read_at(New, label, 0, 64)),
        %% Every write the old tree sent named the removed window, whose process is gone.
        ?assertEqual([], [Call || {write, {file, _, Proc, _}, _} = Call <- Calls, is_process_alive(Proc)])
    end).

a_resize_reaches_ctl_before_the_program_sees_its_r_test() ->
    with_dev(fun(_Fixture, #{tree := Tree}) ->
        ?assertEqual([0, 0, 8, 4], ctl_rect(Tree)),
        _ = erx_winfs:attach({0, 0, 6, 3}, <<"x8r8g8b8">>),
        {ok, <<Kind, _/binary>>} = read(Tree, [<<"dev">>, <<"mouse">>], ?ERX_WINDOWS_MOUSE_RECORD),
        ?assertEqual($r, Kind),
        ?assertEqual([0, 0, 6, 3], ctl_rect(Tree))
    end).

%% A kbd read waits at the draw connection, its keeper, not in the grant
%% (docs/design-files.md, "A program's window"): while no key comes, the grant answers
%% another open's record and a close; a cancel answers the read eintr, and the key typed
%% then goes to the next read, none of it to the flushed one; the window's end answers
%% a read still held eio.
a_waiting_kbd_read_holds_up_nothing_of_its_grant_test() ->
    with_dev(fun(#{grant := Display}, #{tree := Tree}) ->
        {ok, Kbd} = open(Tree, [<<"dev">>, <<"kbd">>], 0),
        Flushed = send(Tree, {read, tag, Kbd, 0, 64}),
        ?assertEqual({ok, <<>>}, read(Tree, [<<"dev">>, <<"null">>], 16)),
        {ok, Null} = open(Tree, [<<"dev">>, <<"null">>], 0),
        ?assertEqual(ok, call(Tree, {close, tag, Null})),
        ok = cancel(Tree, Flushed),
        ?assertEqual({error, eintr}, replied(Flushed, ?WAIT)),
        ok = erx_winfs:input(<<"kbd">>, {key, down, 30}),
        %% The key down is a k record and the rune it types a c record.
        ?assertMatch({ok, <<"k", _/binary>>}, call(Tree, {read, tag, Kbd, 0, 64})),
        ?assertMatch({ok, <<"c", _/binary>>}, call(Tree, {read, tag, Kbd, 0, 64})),
        ?assertEqual(none, replied(Flushed, 0)),
        Held = send(Tree, {read, tag, Kbd, 0, 64}),
        {ok, W1} = walk(Display, [<<"w1">>]),
        ok = call(Display, {remove, tag, W1}),
        ?assertEqual({error, eio}, replied(Held, ?WAIT))
    end).

waiting_kbd_reads_on_two_windows_send_one_read_each_to_the_display_test() ->
    with_dev(fun(_Fixture, #{tree := Tree1, window := Window1, conn := Conn1}) ->
        #{tree := Tree2, conn := Conn2} = dev(<<"w2">>),
        try
            %% The connections' sends to the display; a display of another domain holds
            %% each on one of the session's eight wait entries there.
            1 = erlang:trace_pattern({erx_win, send_read, 4}, true, []),
            [1 = erlang:trace(Conn, true, [call]) || Conn <- [Conn1, Conn2]],
            Reads = lists:append([send_reads(Tree, 40) || Tree <- [Tree1, Tree2]]),
            %% A grant serves its frames in order, so a round trip on each has handed
            %% every read to its connection, and a call to each connection then has
            %% each read it holds sent on, or held back.
            [{ok, <<>>} = read(Tree, [<<"dev">>, <<"null">>], 16) || Tree <- [Tree1, Tree2]],
            [{ok, _} = erx_draw_conn:ctl(Conn) || Conn <- [Conn1, Conn2]],
            ?assertEqual(ok, erx_win:present(Window1, [{0, 0, 1, 1}])),
            ?assertEqual([], [Answer || Read <- Reads, (Answer = replied(Read, 0)) =/= none]),
            [_ = erlang:trace(Conn, false, [call]) || Conn <- [Conn1, Conn2]],
            _ = erlang:trace_pattern({erx_win, send_read, 4}, false, []),
            [receive {trace_delivered, Conn, Ref} -> ok end
             || Conn <- [Conn1, Conn2], Ref <- [erlang:trace_delivered(Conn)]],
            %% One read of each window's kbd reached the display.
            ?assertEqual([64, 64], sent_counts())
        after
            exit(pid(Tree2), kill)
        end
    end).

a_read_flushed_behind_another_never_reaches_the_display_test() ->
    with_dev(fun(_Fixture, #{tree := Tree, conn := Conn}) ->
        %% The connection's sends to the display, each told apart by its count.
        1 = erlang:trace_pattern({erx_win, send_read, 4}, true, []),
        1 = erlang:trace(Conn, true, [call]),
        {ok, Kbd} = open(Tree, [<<"dev">>, <<"kbd">>], 0),
        [First, Second, Third] = [send(Tree, {read, tag, Kbd, 0, Count}) || Count <- [64, 63, 62]],
        ok = cancel(Tree, Second),
        ?assertEqual({error, eintr}, replied(Second, ?WAIT)),
        ok = erx_winfs:input(<<"kbd">>, {key, down, 30}),
        %% The key down is a k record and the rune it types a c record.
        ?assertMatch({ok, <<"k", _/binary>>}, replied(First, ?WAIT)),
        ?assertMatch({ok, <<"c", _/binary>>}, replied(Third, ?WAIT)),
        _ = erlang:trace(Conn, false, [call]),
        _ = erlang:trace_pattern({erx_win, send_read, 4}, false, []),
        Ref = erlang:trace_delivered(Conn),
        receive {trace_delivered, Conn, Ref} -> ok end,
        ?assertEqual([64, 62], sent_counts())
    end).

%% The counts of the traced erx_win:send_read/4 calls in this process's mailbox.
sent_counts() ->
    receive {trace, _, call, {erx_win, send_read, [_, kbd, _, Count]}} -> [Count | sent_counts()]
    after 0 -> []
    end.

the_handler_and_its_dev_end_at_the_connection_s_end_test() ->
    erx_win_tests:with(fun(_Fixture) ->
        ok = erx_fs_version:init(),
        {{ok, {Tree, _, _, _}}, Handler} = in_holder(fun() -> erx_session_export:start_window(?SERVICE) end),
        {links, Links} = process_info(Handler, links),
        [Conn] = Links -- [Tree],
        Watches = [monitor(process, Ended) || Ended <- [Handler, Tree]],
        exit(Conn, kill),
        ?assertEqual([ended, ended], [receive {'DOWN', Watch, process, _, _} -> ended after ?WAIT -> lives end
                                      || Watch <- Watches])
    end).

the_clipboard_opens_on_an_open_of_its_own_test() ->
    erx_win_tests:with(fun(_Fixture) ->
        Clip = clipboard_grant(),
        ?assert(erx_win:clipboard(?CLIP)),
        ?assertNot(erx_win:clipboard(?SERVICE)),
        {{error, einval}, Refused} = in_holder(fun() -> erx_win:clipboard_open(?CLIP, ?ERX_P9_O_APPEND) end),
        {{ok, _Opened}, Holder} = in_holder(fun() -> erx_win:clipboard_open(?CLIP, ?ERX_P9_O_RDWR) end),
        ?assertNot(watches(Clip, Refused)),
        ?assert(watches(Clip, Holder)),
        %% A grant without the clipboard cannot walk to it.
        ?assertMatch({error, _}, erx_win:clipboard_open(?SERVICE, 0)),
        [Pid ! stop || Pid <- [Refused, Holder]]
    end).

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.
