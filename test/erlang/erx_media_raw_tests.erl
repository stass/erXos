%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the drives' raw sectors (docs/design-drives.md, "Raw sectors"): the
%% barrier's state machine, erx_media_raw_barrier, over every sequence of events up to a
%% bound; a request's plan, erx_media_raw:plan/3; and the raw tree and its raw process
%% over a fake window holding a medium of two volumes, each sector of which holds its own
%% number, so a sector read names where it came from and the sectors around each volume
%% are its sentinels.
-module(erx_media_raw_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-include("erx_fs_waits.hrl").

-define(SECTOR, 512).
%% The domains of the counting case: the raw tree's owner's, as its replies arrive, and
%% its client's, as its records arrive; and the client's grant there.
-define(OWNER_DOMAIN, 7).
-define(CLIENT_DOMAIN, 1).
-define(REMOTE_GRANT, 41).
-define(BOUND, 30000).
%% The medium: 512 sectors, volume 1 at 64 and volume 2 at 256, 128 sectors each.
-define(CAPACITY, 512).
%% The name each case runs under, to which the fake window tells its requests.
-define(LISTENER, erx_media_raw_tests_listener).

%% The barrier ---------------------------------------------------------------

%% Every sequence of up to Depth events the counts allow, from a new barrier, checked
%% after each step against the rule's properties; the model beside it is what the
%% sequence has done so far.
the_barrier_holds_its_rule_over_every_sequence_test() ->
    ?assert(explore(erx_media_raw_barrier:new(), model(), 7) > 10000).

model() -> #{writers => 0, sent => 0, wrote => false, held => [], flush => none, finishing => false, finished => false,
             failed => false}.

explore(_Barrier, _Model, 0) ->
    1;
explore(Barrier, Model, Depth) ->
    lists:sum([explore(B1, M1, Depth - 1) || Event <- events(Model),
                                             {B1, M1} <- [stepped(Event, Barrier, Model)]]) + 1.

%% The events the counts allow next, none once the process has failed. A flush answered
%% is the one on its way.
events(#{failed := true}) ->
    [];
events(#{writers := W, sent := S, flush := F, finished := Finished}) ->
    [arrive]
    ++ [leave || W > 0]
    ++ [{took, [{volume, 1}]}, {took, [medium]}]
    ++ [queued]
    ++ [wrote || S > 0, F =:= none]
    ++ [answered || S > 0, F =:= none orelse S > 1]
    ++ [{flushed, Answer} || F =/= none, Answer <- [ok, {error, eio}]]
    ++ [finish || not Finished].

stepped(Event, Barrier, Model) ->
    {Actions, Barrier1} = erx_media_raw_barrier:step(Event, Barrier),
    Model1 = after_event(Event, Model),
    {Barrier1, checked(Actions, Event, Model1, Barrier1)}.

after_event(arrive, #{writers := W} = M) -> M#{writers := W + 1};
after_event(leave, #{writers := W} = M) -> M#{writers := W - 1};
after_event({took, Covers}, #{held := H} = M) -> M#{held := lists:usort(H ++ Covers)};
after_event(queued, #{sent := S} = M) -> M#{sent := S + 1};
after_event(wrote, M) -> M#{wrote := true};
after_event(answered, #{sent := S} = M) -> M#{sent := S - 1};
after_event({flushed, _}, #{sent := S} = M) -> M#{sent := S - 1, flush := none};
after_event(finish, M) -> M#{finishing := true, finished := true}.

%% After its finish is answered, the barrier answers nothing more.

%% The rule's properties for the actions one event answered:
%% * a hand-back happens only with no writer, nothing sent, no flush on its way and no
%%   finish, gives back everything held, and only after a flush when a write was sent;
%% * the barrier flushes only when it wrote; the finish, once nothing is sent, flushes
%%   when it wrote and otherwise answers ok at once;
%% * a failed barrier flush fails the process; a finish's flush answers the finish;
%% * once nothing blocks the barrier, nothing stays held without a flush on its way.
checked(Actions, Event, Model, Barrier) ->
    Next = lists:foldl(fun(Action, M) -> acted(Action, Event, M) end, Model, Actions),
    #{writers := W, sent := S, held := H, flush := F, finishing := Finishing, finished := Finished,
      failed := Failed} = Next,
    ?assertEqual(H, erx_media_raw_barrier:holds(Barrier)),
    case {W, S, H, F, Finishing} of
        {0, 0, [_ | _], none, false} when not Finished -> erlang:error({held_with_barrier_open, Event, Next});
        {_, 0, _, none, true} when not Failed -> erlang:error({finish_unanswered, Event, Next});
        _ -> Next
    end.

acted({hand_back, Covers}, _Event, #{writers := 0, sent := 0, flush := none, finishing := false, wrote := false, held := Covers} = M) ->
    M#{held := []};
acted(flush, _Event, #{writers := 0, sent := 0, flush := none, finishing := false, wrote := true, held := [_ | _]} = M) ->
    M#{sent := 1, flush := barrier, wrote := false};
acted(flush, _Event, #{sent := 0, flush := none, finishing := true, wrote := true} = M) ->
    M#{sent := 1, flush := finish};
acted({finished, ok}, _Event, #{sent := 0, flush := none, finishing := true, wrote := false} = M) ->
    M#{finishing := false};
acted({fail, {flush, {error, eio}}}, {flushed, {error, eio}}, #{flush := none} = M) ->
    M#{failed := true, finished := true};
acted({finished, Answer}, {flushed, Answer}, #{finishing := true} = M) ->
    M#{finishing := false};
acted(Action, Event, M) ->
    erlang:error({unexpected_action, Action, Event, M}).

%% A refusal is a leave like any other: an open whose take failed leaves its volumes
%% held while a first writer still writes, and they return only once it has closed and
%% its write is answered, after a flush.
a_refused_open_hands_nothing_back_test() ->
    Steps = [arrive, {took, [{volume, 1}]}, queued, wrote, arrive, {took, [medium]}, leave],
    B = lists:foldl(fun(E, B0) -> {[], B1} = erx_media_raw_barrier:step(E, B0), B1 end,
                    erx_media_raw_barrier:new(), Steps),
    ?assertEqual([medium, {volume, 1}], erx_media_raw_barrier:holds(B)),
    {[], B2} = erx_media_raw_barrier:step(leave, B),
    {[flush], B3} = erx_media_raw_barrier:step(answered, B2),
    ?assertMatch({[{hand_back, [medium, {volume, 1}]}], _}, erx_media_raw_barrier:step({flushed, ok}, B3)).

%% Requests -------------------------------------------------------------------

plan_test_() ->
    V = #{first => 256, length => 128},
    Max = ?ERX_P9_IO_MAX,
    [?_assertEqual({ok, [{read, 256, 1}]}, erx_media_raw:plan({read, 0, 512}, V, 8)),
     ?_assertEqual({error, einval}, erx_media_raw:plan({read, 1, 512}, V, 8)),
     ?_assertEqual({error, einval}, erx_media_raw:plan({read, 0, 100}, V, 8)),
     ?_assertEqual({error, einval}, erx_media_raw:plan({read, 0, Max + 512}, V, 8)),
     ?_assertEqual({error, einval}, erx_media_raw:plan({write, 0, <<0:100/unit:8>>}, V, 8)),
     ?_assertEqual({error, einval}, erx_media_raw:plan({write, 513, <<0:512/unit:8>>}, V, 8)),
     %% A write that ends past the file, and one whose sum does.
     ?_assertEqual({error, einval}, erx_media_raw:plan({write, 127 * 512, <<0:1024/unit:8>>}, V, 8)),
     ?_assertEqual({error, einval}, erx_media_raw:plan({write, 16#ffffffffffffffff - 511, <<0:512/unit:8>>}, V, 8)),
     %% A 64 KiB read whose last 4 KiB lie past the end is cut to 60 KiB.
     ?_assertEqual(60 * 1024, read_bytes(erx_media_raw:plan({read, (128 - 120) * 512, 65536}, V, 8))),
     ?_assertEqual({ok, []}, erx_media_raw:plan({read, 128 * 512, 512}, V, 8)),
     ?_assertEqual({ok, []}, erx_media_raw:plan({read, 1 bsl 60, 512}, V, 8)),
     %% A 64 KiB write lands as pieces of the window's max_sectors, in order: 16 of 8
     %% sectors (virtio, SD), 2 of 64 (USB).
     ?_assertEqual([{write, 8 * I} || I <- lists:seq(0, 15)],
                   [{write, Lba} || {write, Lba, <<_:4096/binary>>} <- element(2, erx_media_raw:plan({write, 0, <<0:Max/unit:8>>}, #{first => 0, length => 512}, 8))]),
     ?_assertEqual([{write, 0}, {write, 64}],
                   [{write, Lba} || {write, Lba, <<_:32768/binary>>} <- element(2, erx_media_raw:plan({write, 0, <<0:Max/unit:8>>}, #{first => 0, length => 512}, 64))]),
     %% Placement keeps a volume's sectors inside it.
     ?_assertEqual({ok, [{write, 256 + 127, <<1:4096>>}]}, erx_media_raw:plan({write, 127 * 512, <<1:4096>>}, V, 8))].

read_bytes({ok, Pieces}) -> lists:sum([N * 512 || {read, _, N} <- Pieces]).

%% The raw tree over a fake window -------------------------------------------

medium() ->
    Sector0 = erx_media_volume_tests:mbr([{16#0c, 64, 128}, {16#0c, 256, 128}], []),
    iolist_to_binary([Sector0 | [<<Lba:32, 0:(508 * 8)>> || Lba <- lists:seq(1, ?CAPACITY - 1)]]).

%% A fake window: sectors of Medium, every write and flush told to the test, and, while
%% asked to, a write held until released, a flush answered from a list and reads of the
%% listed sectors failed. Reads are not told: each volume probes its sectors on its own
%% whenever it starts, so its reads would land among the writes and flushes a case waits
%% for, and no case asserts a read.
window(Test, Medium) ->
    serve(Test, #{medium => Medium, hold => false, held => none, flushes => [], unreadable => #{}}).

serve(Test, #{medium := Medium, held := Held, flushes := Flushes, unreadable := Unreadable} = State) ->
    receive
        {'$gen_call', From, info} ->
            gen:reply(From, {ok, #{role => drive, sectors => ?CAPACITY, max_sectors => 8}}), serve(Test, State);
        {'$gen_call', From, {read, Lba, _N}} when is_map_key(Lba, Unreadable) ->
            gen:reply(From, {error, eio}), serve(Test, State);
        {'$gen_call', From, {read, Lba, N}} ->
            gen:reply(From, {ok, binary:part(Medium, Lba * ?SECTOR, N * ?SECTOR)}), serve(Test, State);
        {'$gen_call', From, {write, Lba, Bytes}} when map_get(hold, State) ->
            tell({window, {held, Lba}}),
            serve(Test, State#{held := {From, Lba, Bytes}, hold := false});
        {'$gen_call', From, {write, Lba, Bytes}} ->
            tell({window, {write, Lba}}),
            gen:reply(From, ok), serve(Test, State#{medium := written(Medium, Lba, Bytes)});
        {'$gen_call', From, flush} ->
            {Answer, Rest} = case Flushes of [A | R] -> {A, R}; [] -> {ok, []} end,
            tell({window, flush}),
            gen:reply(From, Answer), serve(Test, State#{flushes := Rest});
        hold -> serve(Test, State#{hold := true});
        {flushes, Answers} -> serve(Test, State#{flushes := Answers});
        {unreadable, Lbas} -> serve(Test, State#{unreadable := maps:from_keys(Lbas, true)});
        release when Held =/= none ->
            {From, Lba, Bytes} = Held,
            tell({window, {write, Lba}}),
            gen:reply(From, ok), serve(Test, State#{medium := written(Medium, Lba, Bytes), held := none})
    end.

tell(Message) ->
    case whereis(?LISTENER) of
        undefined -> ok;
        Listener -> Listener ! Message
    end.

written(Medium, Lba, Bytes) ->
    <<Before:(Lba * ?SECTOR)/binary, _:(byte_size(Bytes))/binary, After/binary>> = Medium,
    <<Before/binary, Bytes/binary, After/binary>>.

start() ->
    ok = erx_media_volume:new_mounts(),
    {ok, Sup} = supervisor:start_link({local, erx_media_sup}, erx_media_tree_tests, stand_in),
    Test = self(),
    Window = spawn_link(fun() -> window(Test, medium()) end),
    Facet = spawn_link(fun() -> erx_media_volume_tests:facet(Window) end),
    ok = erx_facets:install(#{{drive, 0} => {?ERX_SERVICE_DRIVE, Facet}}),
    [unlink(P) || P <- [Sup, Window, Facet]],
    #{window => Window, ended => [Sup, Facet, Window]}.

stop(#{ended := Pids}) ->
    [begin M = monitor(process, P), exit(P, kill), receive {'DOWN', M, _, _, _} -> ok end end || P <- Pids],
    flush_window(),
    ok.

flush_window() -> receive {window, _} -> flush_window() after 0 -> ok end.

%% A grant of Tree served by Module, its own owner's one row: {Owner, GrantNo}.
grant(Module, Tree) ->
    {ok, Owner, Handle} = erx_fs:start_link(Module, Tree, rw),
    unlink(Owner),
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.

%% Where Names lead from the grant's root, as a record's place field names it.
place({_Owner, No}, Names) -> {grant, No, Names, follow}.

%% Record's reply, sent as a caller of the owner's own domain sends it.
call(Grant, Record) ->
    case reply_within(send(Grant, Record)) of
        none -> erlang:error({no_reply, Record});
        Reply -> Reply
    end.

%% Sends Record, a file record without its tag, bare and tagged with a reference of its
%% own (abi/protocols/file.txt); the tag, for a reply the test collects later.
send({Owner, _No}, Record) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Record, Tag)),
    Tag.

reply(Tag) ->
    case reply_within(Tag) of
        none -> erlang:error(no_reply);
        Reply -> Reply
    end.

reply_within(Tag) ->
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after ?BOUND -> none end.

%% Opens the file at Path for Access: the open's answer, {ok, Open}, its qids dropped,
%% or an error.
opened(Grant, Path, Access) ->
    case call(Grant, {open, place(Grant, Path), Access, [], 0}) of
        {ok, Open, _Qids} -> {ok, Open};
        Refused -> Refused
    end.

names(Grant, Path) ->
    {ok, Dir, _} = call(Grant, {open, place(Grant, Path), read, [directory], 0}),
    {ok, Entries} = call(Grant, {readdir, Dir, 0, 4096}),
    ok = call(Grant, {close, Dir}),
    [Name || {_Qid, _Offset, _Type, Name} <- Entries].

%% Volume N's process as drive 0 holds its medium: a pid, raw, or the table, raw or
%% failed. It asks only while the drive holds no medium yet, so a discard shows rather
%% than a medium mounted afresh by the next ask.
volume(N) ->
    case erx_media_drive:shown(0) of
        {ok, #{table := {_, Volumes, _}}} -> hd([P || {#{number := V}, P} <- Volumes, V =:= N]);
        {ok, #{table := Table}} -> Table;
        {error, no_medium} -> {ok, _} = erx_media_drive:medium(0), volume(N)
    end.

%% Once volume N is served by a live process: polled every 20 ms, at most 250 times.
returned(N) -> returned(N, 250).
returned(_N, 0) -> timeout;
returned(N, Rounds) ->
    case volume(N) of
        Pid when is_pid(Pid) -> ok;
        _ -> timer:sleep(20), returned(N, Rounds - 1)
    end.

raw_tree_test_() ->
    {foreach, fun start/0, fun stop/1,
     [fun(F) -> {Name, {timeout, 60, fun() -> register(?LISTENER, self()), Case(F) end}} end
      || {Name, Case} <- [{"listing and placement", fun listing_and_placement/1},
                          {"a reading open disturbs nothing", fun reading/1},
                          {"a writing open takes its volume until its close", fun writing/1},
                          {"a create of a raw file opens it", fun created/1},
                          {"a flush that cannot flush refuses the open", fun enotsup/1},
                          {"a refused open hands nothing back", fun refused_while_writing/1},
                          {"a volume killed under a raw writer ends the medium", fun sibling_killed/1},
                          {"a grant's end is a close behind its held write", fun grant_end/1},
                          {"eject finishes the raw process", fun eject/1},
                          {"the raw process's end ends the medium", fun raw_killed/1},
                          {"a failed barrier flush ends the medium with its cause", fun barrier_flush_failed/1},
                          {"a medium whose table read failed serves data", fun failed_table/1},
                          {"a volume whose boot sector is unreadable has its sN.data", fun unreadable_volume/1},
                          {"a writing open of data mounts the medium afresh at its close", fun data_writer/1},
                          {"two writers closing in both orders", fun two_writers/1},
                          {"a close behind its held write", fun held_while_closed/1},
                          {"another domain's read and write are one round trip each", fun one_round_trip/1},
                          {"a write held while its holder ends", fun holder_end/1},
                          {"a finish after reads alone sends no flush", fun eject_after_reads/1},
                          {"a media grant reaches no sector", fun media_reaches_no_sector/1}]]}.

listing_and_placement(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    ?assertEqual([<<"disk0">>], names(Raw, [])),
    ?assertEqual([<<"data">>, <<"s1.data">>, <<"s2.data">>], names(Raw, [<<"disk0">>])),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s2.data">>], read),
    ?assertMatch({ok, <<256:32, _/binary>>}, call(Raw, {read, Open, 0, 512})),
    ?assertEqual({error, einval}, call(Raw, {read, Open, 1, 512})),
    %% A read cut at the end, and one past it.
    {ok, Cut} = call(Raw, {read, Open, 120 * 512, 8192}),
    ?assertEqual(8 * 512, byte_size(Cut)),
    ?assertEqual({ok, <<>>}, call(Raw, {read, Open, 128 * 512, 512})),
    ?assertMatch({ok, #{size := 65536}}, call(Raw, {getattr, {open, Open, [], follow}})),
    ok = call(Raw, {close, Open}).

reading(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], read),
    ?assertMatch({ok, <<64:32, _/binary>>}, call(Raw, {read, Open, 0, 512})),
    ?assert(is_pid(volume(1))),
    ?assertEqual({error, ebadf}, call(Raw, {write, Open, 0, <<0:4096>>})),
    ok = call(Raw, {close, Open}).

writing(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    Before = volume(1),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    ?assertEqual(raw, volume(1)),
    ?assert(is_pid(volume(2))),
    ?assertMatch(flush, last_window()),
    %% A write past the volume's end is refused; one inside lands inside it.
    ?assertEqual({error, einval}, call(Raw, {write, Open, 128 * 512, <<9:4096>>})),
    ?assertMatch({ok, 512, _}, call(Raw, {write, Open, 127 * 512, <<9:4096>>})),
    ?assertEqual({write, 64 + 127}, last_window()),
    ok = call(Raw, {close, Open}),
    ok = returned(1),
    ?assertNotEqual(Before, volume(1)).

%% A create of an existing raw file opens it, as O_CREAT does on FreeBSD, so `dd of=` and
%% prim_file's writing opens reach the sectors; a new name is refused.
created(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    ?assertEqual({error, eacces}, call(Raw, {open, place(Raw, [<<"disk0">>, <<"new">>]), rdwr, [create], 8#644})),
    {ok, Open, _} = call(Raw, {open, place(Raw, [<<"disk0">>, <<"s1.data">>]), rdwr, [create, trunc], 8#644}),
    ?assertEqual(raw, volume(1)),
    ok = call(Raw, {close, Open}),
    ok = returned(1).

enotsup(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    Window ! {flushes, [{error, enotsup}]},
    {ok, _} = call(Raw, {getattr, place(Raw, [<<"disk0">>, <<"s1.data">>])}),
    flush_window(),
    ?assertEqual({error, erofs}, opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr)),
    ok = returned(1),
    %% One flush, the open's, and no write: no write was sent, so the barrier sent none.
    ?assertEqual([flush], windows()).

refused_while_writing(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    flush_window(),
    Window ! hold,
    Write = send(Raw, {write, Open, 0, <<7:4096>>}),
    ?assertEqual({held, 64}, next_window()),
    %% A writer of data whose finish of s2 fails is refused while the write is held. s2
    %% was finished before, so the take's finish of it answers eio; s2 stays a live
    %% writer, whose end would discard the window instead.
    ok = erx_media_volume:finish(volume(2)),
    ?assertEqual({error, eio}, opened(Raw, [<<"disk0">>, <<"data">>], rdwr)),
    timer:sleep(100),
    ?assertEqual(raw, volume(1)),
    Window ! release,
    ?assertMatch({ok, 512, _}, reply(Write)),
    ok = call(Raw, {close, Open}),
    ok = returned(1),
    %% The barrier flushed once the write was answered, before the medium mounted again.
    ?assert(lists:member(flush, windows())).

%% A volume killed while a raw writer holds a write at the window is a writer's end
%% other than by its finish (docs/design-drives.md, "Time and memory"): the medium's
%% supervisor ends, the raw process with it, and status names the volume.
sibling_killed(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    flush_window(),
    Window ! hold,
    _Write = send(Raw, {write, Open, 0, <<7:4096>>}),
    ?assertEqual({held, 64}, next_window()),
    exit(volume(2), kill),
    ?assertEqual(ok, failed_medium({volume, 2, killed}, 250)),
    Window ! release.

grant_end(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    flush_window(),
    Window ! hold,
    _Write = send(Raw, {write, Open, 0, <<7:4096>>}),
    ?assertEqual({held, 64}, next_window()),
    exit(pid(Raw), kill),
    timer:sleep(100),
    ?assertEqual(raw, volume(1)),
    Window ! release,
    ?assertEqual({write, 64}, next_window()),
    ?assertEqual(flush, next_window()),
    ok = returned(1).

eject(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    flush_window(),
    Window ! hold,
    _First = send(Raw, {write, Open, 0, <<7:4096>>}),
    ?assertEqual({held, 64}, next_window()),
    Queued = send(Raw, {write, Open, 512, <<8:4096>>}),
    Eject = spawn_monitor(fun() -> exit({eject, erx_media_drive:eject(0)}) end),
    timer:sleep(100),
    Window ! release,
    ?assertEqual({error, eio}, reply(Queued)),
    {EjectPid, _} = Eject,
    receive {'DOWN', _, process, EjectPid, {eject, Answer}} -> ?assertEqual(ok, Answer) after ?BOUND -> erlang:error(no_eject) end,
    ?assertEqual([{write, 64}, flush], windows()),
    ?assertMatch({ok, #{table := ejected}}, erx_media_drive:medium(0)).

raw_killed(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, _Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    [Drive] = [P || {{drive, 0}, P, _, _} <- supervisor:which_children(erx_media_sup)],
    #{medium := #{raw := {RawPid, _}}} = sys:get_state(Drive),
    %% A reason that carries bytes shows as its leading atom alone.
    exit(RawPid, {killed, <<"queued write bytes">>}),
    ?assertEqual(ok, failed_medium({raw, killed}, 250)),
    %% The next walk asks the grant again and mounts the medium afresh.
    ?assertEqual([<<"data">>, <<"s1.data">>, <<"s2.data">>], names(Raw, [<<"disk0">>])).

%% Once drive 0's medium shows the failure Why: polled every 20 ms.
failed_medium(_Why, 0) -> timeout;
failed_medium(Why, Rounds) ->
    case erx_media_drive:shown(0) of
        {ok, #{table := {failed, Why}}} -> ok;
        _ -> timer:sleep(20), failed_medium(Why, Rounds - 1)
    end.

%% The barrier's flush that fails at the last close ends the medium, its status naming
%% the flush and its errno.
barrier_flush_failed(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    ?assertMatch({ok, 512, _}, call(Raw, {write, Open, 0, <<7:4096>>})),
    Window ! {flushes, [{error, eio}]},
    ok = call(Raw, {close, Open}),
    ?assertEqual(ok, failed_medium({raw, {flush, eio}}, 250)).

media_reaches_no_sector(_F) ->
    Media = grant(erx_media_tree, media),
    ?assertEqual([<<"raw">>, <<"disk0">>], names(Media, [])),
    ?assertEqual([], names(Media, [<<"raw">>])),
    %% Each walk stops at the drive's directory, or at raw.
    ?assertMatch({walked, _, 1, _, _}, call(Media, {getattr, place(Media, [<<"disk0">>, <<"data">>])})),
    ?assertMatch({walked, _, 1, _, _}, call(Media, {getattr, place(Media, [<<"raw">>, <<"disk0">>])})).

%% A medium whose table read failed has its window discarded (docs/design-drives.md,
%% "Time and memory"): no raw file is listed, and status shows the reading's failure.
failed_table(#{window := Window}) ->
    Window ! {unreadable, [0]},
    Raw = grant(erx_media_raw_tree, media_raw),
    ?assertEqual([], names(Raw, [<<"disk0">>])),
    ?assertMatch({ok, #{proxy := none, table := {failed, _}, raw := []}}, erx_media_drive:shown(0)).

%% A volume whose boot sector cannot be read is still listed, and its sectors read.
unreadable_volume(#{window := Window}) ->
    Window ! {unreadable, [64]},
    Raw = grant(erx_media_raw_tree, media_raw),
    ?assertEqual([<<"data">>, <<"s1.data">>, <<"s2.data">>], names(Raw, [<<"disk0">>])),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], read),
    ?assertMatch({ok, <<65:32, _/binary>>}, call(Raw, {read, Open, 512, 512})),
    ok = call(Raw, {close, Open}).

%% A writing open of data takes the whole medium, which lists data alone; its last close
%% mounts the medium afresh, its table read again, so volume 1 is served by a new process
%% (the fake window tells no read, so the table's read is seen only through that).
data_writer(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    Before = volume(1),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"data">>], rdwr),
    ?assertEqual(raw, volume(1)),
    ?assertEqual([<<"data">>], names(Raw, [<<"disk0">>])),
    flush_window(),
    ok = call(Raw, {close, Open}),
    ok = returned(1),
    ?assertNotEqual(Before, volume(1)).

%% Of two writers of s1.data, s1 returns only at the second close, whichever closes first.
two_writers(_F) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    [begin
         {ok, A} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
         {ok, B} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
         {First, Second} = Order({A, B}),
         ok = call(Raw, {close, First}),
         timer:sleep(100),
         ?assertEqual(raw, volume(1)),
         ok = call(Raw, {close, Second}),
         ok = returned(1)
     end || Order <- [fun(Pair) -> Pair end, fun({A, B}) -> {B, A} end]].

%% A close while its open's write is held at the window waits for that write: the owner
%% flushes the raw process, which has begun the write and answers it with what the window
%% did, so a write that lands is answered as landed; only then is the open's handle
%% clunked and the close answered (docs/design-file-requests.md#trees). Meanwhile the
%% open takes no record: one that names it answers eio, as every open number the owner
%% does not have does (docs/design-file-requests.md, "The serving core", check 3); a program's
%% own core answers ebadf for a descriptor it closed and sends nothing. s1 returns once
%% the window has flushed.
held_while_closed(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
    flush_window(),
    Window ! hold,
    Write = send(Raw, {write, Open, 0, <<7:4096>>}),
    ?assertEqual({held, 64}, next_window()),
    Close = send(Raw, {close, Open}),
    ?assertEqual(none, reply_after(Write, 200)),
    ?assertEqual(none, reply_after(Close, 0)),
    ?assertEqual({error, eio}, call(Raw, {read, Open, 0, 512})),
    ?assertEqual(raw, volume(1)),
    Window ! release,
    ?assertEqual({write, 64}, next_window()),
    ?assertMatch({ok, 512, _}, reply(Write)),
    ?assertEqual(ok, reply(Close)),
    ?assertEqual(flush, next_window()),
    ok = returned(1).

%% Tag's reply if it comes within Ms milliseconds, or none.
reply_after(Tag, Ms) ->
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after Ms -> none end.

%% Design, Counting tests (docs/design-file-requests.md): a 64 KiB read and a 64 KiB
%% write of another domain's raw medium file, sent through the client domain's sender to
%% an owner of the raw tree, are each one record and one reply between the domains, on a
%% work entry, the write's bytes carried once; and one message from the owner to the raw
%% process, its keeper, and one answer back. No record takes a wait entry: the raw tree
%% answers `work`, so nothing is answered `held` and sent again.
one_round_trip(_F) ->
    Owner = remote_owner(),
    %% The owner is of another domain than the sender, which is of the client's.
    {ok, Sender} = erx_file_sender:start_link(fun(Pid) when Pid =:= Owner -> ?OWNER_DOMAIN; (_) -> ?CLIENT_DOMAIN end),
    unlink(Sender),
    %% The owner's core takes the sender's records as the client domain's (erx_dist's stand-in).
    persistent_term:put({erx_dist, Sender}, ?CLIENT_DOMAIN),
    try
        Place = {grant, ?REMOTE_GRANT, [<<"disk0">>, <<"s1.data">>], follow},
        {ok, Open, _} = remote(Owner, {open, 0, Place, rdwr, [], 0}),
        #{records := 1} = remote_counts(Owner),
        Bytes = binary:copy(<<16#a5>>, 65536),
        ?assertMatch({ok, 65536, 0}, remote(Owner, {write, 0, Open, 0, Bytes})),
        ?assertEqual(#{records => 1, work => 1, bytes => 65536, replies => 1, to_keeper => 1, answers => 1},
                     remote_counts(Owner)),
        ?assertEqual({ok, Bytes}, remote(Owner, {read, 0, Open, 0, 65536})),
        ?assertEqual(#{records => 1, work => 1, replies => 1, to_keeper => 1, answers => 1},
                     remote_counts(Owner)),
        ?assertEqual(ok, remote(Owner, {close, 0, Open})),
        ok = returned(1)
    after
        exit(Owner, kill),
        gen_server:stop(Sender)
    end.

%% The client domain's record through its sender, and the reply.
remote(Owner, Record) ->
    Ref = erx_file_sender:send(Owner, Record),
    receive ?ERX_FILE_MSG_ANSWER(Ref, Reply) -> Reply after ?BOUND -> erlang:error({no_answer, Record}) end.

%% An owner of the raw tree in another domain than its client's: erx_fs_owner's core
%% with one read-write grant for the client domain, its effects performed as erx_fs
%% performs them, its replies in the envelope the client's runtime gives them, and each
%% message between the domains and with the keeper counted.
remote_owner() ->
    Test = self(),
    Pid = spawn(fun() ->
                        Core = erx_fs_owner:new(erx_media_raw_tree, self()),
                        {{ok, _, _}, Core1} = erx_fs_owner:grant(?REMOTE_GRANT, ?CLIENT_DOMAIN,
                                                                 erx_media_raw_tree:init(media_raw), rw, Core),
                        Test ! {ready, self()},
                        remote_serve(Core1, #{})
                end),
    receive {ready, Pid} -> Pid after ?BOUND -> erlang:error(no_owner) end.

%% What the owner counted since the last ask.
remote_counts(Owner) ->
    Owner ! {counts, self()},
    receive {counts, Owner, Counts} -> Counts after ?BOUND -> erlang:error(no_counts) end.

remote_serve(Core, Counts) ->
    receive
        {counts, From} ->
            From ! {counts, self(), Counts},
            remote_serve(Core, #{});
        ?ERX_FILE_MSG_RECORD(From, Record) ->
            {Pool, _, _} = element(2, Record),
            Carried = case Record of {write, _, _, _, Data} -> [{bytes, byte_size(Data)}]; _ -> [] end,
            {Effects, Core1} = erx_fs_owner:record(?CLIENT_DOMAIN, From, Record, Core),
            remote_effects(Effects, Core1, counted([{records, 1}, {Pool, 1} | Carried], Counts));
        ?ERX_FS_ANSWER(Alias, Result) ->
            {Effects, Core1} = erx_fs_owner:answered(Alias, Result, Core),
            remote_effects(Effects, Core1, counted([{answers, 1}], Counts));
        {'DOWN', Alias, process, _, _} ->
            {Effects, Core1} = erx_fs_owner:keeper_down(Alias, Core),
            remote_effects(Effects, Core1, Counts)
    end.

remote_effects(Effects, Core, Counts) ->
    {Core1, Counts1} = lists:foldl(fun remote_effect/2, {Core, Counts}, Effects),
    remote_serve(Core1, Counts1).

remote_effect({send, Domain, Replies}, {Core, Counts}) ->
    [From ! {erx_origin, ?OWNER_DOMAIN, ?ERX_FILE_MSG_REPLY(Tag, Reply)} || {From, Tag, Reply} <- Replies],
    {erx_fs_owner:sent(Domain, length(Replies), Core), counted([{replies, length(Replies)}], Counts)};
remote_effect({send_once, From, Tag, Reply}, {Core, Counts}) ->
    From ! {erx_origin, ?OWNER_DOMAIN, ?ERX_FILE_MSG_REPLY(Tag, Reply)},
    {Core, counted([{replies, 1}], Counts)};
remote_effect({wait, Domain, Tag, Keeper, Request}, {Core, Counts}) ->
    Alias = erlang:monitor(process, Keeper, [{alias, reply_demonitor}]),
    Keeper ! ?ERX_FS_WAIT({self(), Alias}, Request),
    {erx_fs_owner:waiting(Domain, Tag, Alias, Core), counted([{to_keeper, 1}], Counts)};
remote_effect({flush, Keeper, Alias}, {Core, Counts}) ->
    Keeper ! ?ERX_FS_FLUSH({self(), Alias}),
    {Core, Counts}.

counted(Adds, Counts) ->
    lists:foldl(fun({Key, N}, C) -> C#{Key => maps:get(Key, C, 0) + N} end, Counts, Adds).

%% The end of the process that made a writing open closes it, as its close would, and
%% flushes its held write from the raw process, which still waits for the window's answer.
holder_end(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    Test = self(),
    Holder = spawn(fun() ->
                           {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], rdwr),
                           Window ! hold,
                           _ = send(Raw, {write, Open, 0, <<7:4096>>}),
                           Test ! sent,
                           receive after infinity -> ok end
                   end),
    receive sent -> ok after ?BOUND -> erlang:error(not_sent) end,
    ?assertEqual(ok, until_window({held, 64})),
    exit(Holder, kill),
    timer:sleep(100),
    ?assertEqual(raw, volume(1)),
    Window ! release,
    ?assertEqual({write, 64}, next_window()),
    ?assertEqual(flush, next_window()),
    ok = returned(1).

%% A finish after raw reads alone sends no flush, so a window whose flush answers enotsup
%% ejects cleanly.
eject_after_reads(#{window := Window}) ->
    Raw = grant(erx_media_raw_tree, media_raw),
    {ok, Open} = opened(Raw, [<<"disk0">>, <<"s1.data">>], read),
    ?assertMatch({ok, <<64:32, _/binary>>}, call(Raw, {read, Open, 0, 512})),
    Window ! {flushes, [{error, enotsup}]},
    ?assertEqual(ok, erx_media_drive:eject(0)),
    ?assertEqual([], [W || W <- windows(), W =:= flush]).

%% The window's requests the test has been told of so far, in order.
windows() -> receive {window, R} -> [R | windows()] after 200 -> [] end.

%% The window's next write, held write or flush; reads are skipped, since a volume's mount
%% reads at its own pace beside the raw process's requests.
next_window() -> receive {window, R} -> R after ?BOUND -> none end.

last_window() -> lists:last([none | windows()]).

%% Once the window has told Request, skipping what it told before.
until_window(Request) ->
    receive {window, Request} -> ok; {window, _Other} -> until_window(Request) after ?BOUND -> timeout end.
