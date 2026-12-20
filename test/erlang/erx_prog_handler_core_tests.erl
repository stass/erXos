%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_prog_handler_core_tests).
-moduledoc """
erx_prog_handler_core, the handler's decisions: the descriptors are
reserved one at a time in order and the start follows; a refusal at any
step undoes exactly what was reserved; reports queue behind the start and
one is out at a time, an owed one waiting for room; a hand-off report is
installed before it is sent and a refused install becomes the pipe
server's install_failed; notices name the program; a kill or probe is
answered on its own slot, behind the frames already queued, and reaches
the program itself alone; a pipe installs both ends before its reply, and
a refused install closes both; a frame the grammar refuses stops the program
with SIGSYS; a stop is asked once;
and the exit status tells the starter and ends the handler. A bounded
exhaustive walk over every sequence of the running phase's events, a
pipe's request with each of its outcomes among them, checks that at most
one frame is ever out, that frames reach the program in the order they
were queued, that a pipe does exactly what its outcome asks, and that
nothing follows the end.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-include_lib("kernel/include/file.hrl").

-define(PID, 21).
%% A child of the program, by its process id.
-define(CHILD, 40).
%% The path a spawn names.
-define(CAT, <<"/bin/cat">>).
-define(HAND(N), {pipe_hand, N, {pipe, read, {9, N}, #{lock => {hand, 1}}}}).
-define(ASK(Slot, Request), {frame, {erx_prog, 1, Slot, Request}}).
-define(ANSWER(Slot, Reply), {send, {erx_prog, 1, Slot, Reply}}).
%% The status of a stop for a refused frame, 256 + SIGSYS, and of a SIGKILL.
-define(REFUSED, 268).
-define(KILLED, 265).
-define(TABLE, [#{point => [], provider => release, root => [], rights => ro}]).
%% The session's export with its rw grant for /dev alone, and with both grants.
-define(DEV(Handle), #{dev => Handle, bin => none}).
-define(EXPORT(Dev, Bin), #{dev => Dev, bin => Bin}).
%% The program's table an open or a path call carries, with where its /dev names come
%% from: the session's export until the program has a window, and its own /dev after.
-define(PROGRAM(Table), {program, erx_facets:program(Table), shared}).
-define(WINDOWED(Table), {program, erx_facets:program(Table), own}).

new_refuses_bad_specs_test_() ->
    [?_assertEqual({error, einval}, new(1, [])),
     ?_assertEqual({error, einval}, new(?PID, [{0, {pipe, a}}, {0, {pipe, b}}])),
     ?_assertEqual({error, einval}, new(?PID, [{1024, {pipe, a}}])),
     ?_assertEqual({error, einval}, new(?PID, [{3, {buffer, 1, 4096}}, {4, {buffer, 1, 4096}}])),
     ?_assertEqual({error, einval}, new(?PID, [{3, {mem, 1, 1}}])),
     ?_assertMatch({ok, _, [holder]}, new(?PID, []))].

reserves_in_order_then_starts_test() ->
    {ok, C0, [holder]} = new(?PID, [{0, {pipe, r}}, {3, {buffer, 5, 8192}}, {1, {pipe, w}}]),
    {C1, [{inherit, r}]} = erx_prog_handler_core:step(C0, {holder, ok}),
    {C2, [{lend, 5, 8192}]} = erx_prog_handler_core:step(C1, {reserved, ?HAND(1)}),
    {C3, [{inherit, w}]} = erx_prog_handler_core:step(C2, {reserved, {mem, 77, 2, 4096}}),
    {C4, [{start, Fds}]} = erx_prog_handler_core:step(C3, {reserved, ?HAND(2)}),
    ?assertEqual([{0, ?HAND(1)}, {3, {mem, 77, 2}}, {1, ?HAND(2)}], Fds),
    {C5, [{answer, {ok, [{3, 4096}]}}]} = erx_prog_handler_core:step(C4, started),
    ?assertEqual(running, erx_prog_handler_core:phase(C5)).

refused_start_undoes_everything_test() ->
    {ok, C0, _} = new(?PID, [{0, {pipe, r}}, {3, {buffer, 5, 8192}}, {1, {pipe, w}}]),
    C3 = run(C0, [{holder, ok}, {reserved, ?HAND(1)}, {reserved, {mem, 77, 2, 4096}}, {reserved, ?HAND(2)}]),
    {C4, Actions} = erx_prog_handler_core:step(C3, {refused, enomem}),
    ?assertEqual([{hand_drop, 1}, {hand_drop, 2}, {unlend, 77}, holder_drop, {answer, {error, enomem}}],
                 Actions),
    ?assertEqual({ended, normal}, erx_prog_handler_core:phase(C4)).

refused_reservation_undoes_what_came_before_test_() ->
    {ok, C0, _} = new(?PID, [{0, {pipe, r}}, {1, {pipe, w}}]),
    C1 = run(C0, [{holder, ok}, {reserved, ?HAND(1)}]),
    {_, Actions} = erx_prog_handler_core:step(C1, {refused, ebadf}),
    {_, Refused} = erx_prog_handler_core:step(run(C0, []), {holder, {error, eexist}}),
    {_, NoMemory} = erx_prog_handler_core:step(run(C0, []), {holder, {error, enomem}}),
    [?_assertEqual([{hand_drop, 1}, holder_drop, {answer, {error, ebadf}}], Actions),
     %% Another handler's entry is not this handler's to drop.
     ?_assertEqual([{answer, {error, einval}}], Refused),
     ?_assertEqual([{answer, {error, enomem}}], NoMemory)].

reports_wait_for_the_start_test() ->
    {ok, C0, _} = new(?PID, [{0, {pipe, r}}]),
    C1 = run(C0, [{holder, ok}, {report, {pipe_lost, 9, 1}}, {reserved, ?HAND(1)}]),
    {_, Actions} = erx_prog_handler_core:step(C1, started),
    ?assertEqual([{answer, {ok, []}}, {send, {erx_prog, 1, {pipe_lost, 9, 1}}}], Actions).

owed_frame_waits_for_room_test() ->
    C0 = running(),
    {C1, [{send, F1}]} = erx_prog_handler_core:step(C0, {report, {pipe_lost, 9, 1}}),
    {C2, []} = erx_prog_handler_core:step(C1, {report, {pipe_lost, 9, 2}}),
    {C3, []} = erx_prog_handler_core:step(C2, {sent, busy}),
    {C4, []} = erx_prog_handler_core:step(C3, {report, {pipe_lost, 9, 3}}),
    {C5, [{send, F1}]} = erx_prog_handler_core:step(C4, room),
    {_, [{send, F2}]} = erx_prog_handler_core:step(C5, {sent, ok}),
    ?assertEqual({erx_prog, 1, {pipe_lost, 9, 2}}, F2).

hand_off_is_installed_then_sent_test_() ->
    Report = {pipe_reader, 9, 1, 2, {hand, 1}, open},
    C0 = running(),
    {C1, [{install, {pipe_hand, 4, Report}}]} = erx_prog_handler_core:step(C0, {report, {pipe_hand, 4, Report}}),
    {_, Sent} = erx_prog_handler_core:step(C1, {installed, {pipe_reader, 9, 1, 2, 500, open}}),
    {C2, Refused} = erx_prog_handler_core:step(C1, {install_refused, einval}),
    [?_assertEqual([{send, {erx_prog, 1, {pipe_reader, 9, 1, 2, 500, open}}}], Sent),
     ?_assertEqual([{forward, {install_failed, {program, ?PID}, 9, 1}}], Refused),
     ?_assertEqual(running, erx_prog_handler_core:phase(C2))].

notices_name_the_program_test_() ->
    C = running(),
    [?_assertEqual({C, [{forward, {closed, {program, ?PID}, 9, 1}}]},
                   erx_prog_handler_core:step(C, {frame, {erx_prog, 1, {closed, 9, 1}}})),
     ?_assertEqual({C, [{forward, {drained, {program, ?PID}, 9, 1, 3}}]},
                   erx_prog_handler_core:step(C, {frame, {erx_prog, 1, {drained, 9, 1, 3}}})),
     ?_assertMatch({_, [{end_program, ?REFUSED}]}, erx_prog_handler_core:step(C, {frame, {erx_prog, 1, {closed, 0, 1}}}))].

%% A program's kill and probe reach the program itself and the children of
%% its record, and no other process, as it holds no signal right.
kill_of_itself_with_sigkill_stops_it_and_answers_ok_test() ->
    ?assertMatch({_, [{end_program, ?KILLED}, ?ANSWER(3, ok)]},
                 asked(running(), ?ASK(3, {kill, ?PID, sigkill}))).

kill_beyond_reach_is_esrch_test_() ->
    [?_assertMatch({_, [?ANSWER(3, {error, esrch})]},
                   erx_prog_handler_core:step(child(running(), ?CHILD), ?ASK(3, {kill, Target, Signal})))
     || Target <- [2, ?PID + 1, 16#7fffffff], Signal <- [sigterm, sigkill, sigstop]].

kill_of_itself_with_a_job_control_signal_is_eperm_test_() ->
    [?_assertMatch({_, [?ANSWER(0, {error, eperm})]},
                   asked(running(), ?ASK(0, {kill, ?PID, Signal})))
     || Signal <- [sigstop, sigttin, sigttou, sigcont]].

%% A kill of itself with any other signal, sigtstp included, queues the
%% program's report ahead of the reply, so it takes the signal before its
%% kill returns.
kill_of_itself_sends_its_report_before_the_reply_test_() ->
    [?_test(begin
                {C1, Report} = asked(running(), ?ASK(15, {kill, ?PID, Signal})),
                ?assertEqual([{send, {erx_prog, 1, {signal, Signal, ?PID}}}], Report),
                ?assertMatch({_, [?ANSWER(15, ok)]}, erx_prog_handler_core:step(C1, {sent, ok}))
            end)
     || Signal <- [sigterm, sigint, sigusr1, sigtstp]].

%% A waited that names no child the record holds changes nothing, so ok.
waited_of_no_child_is_ok_test() ->
    ?assertMatch({_, [?ANSWER(3, ok)]}, asked(running(), ?ASK(3, {waited, 2, 1}))).

%% Step 3 of a spawn, validate: each refusal is the reply and nothing else,
%% so nothing is resolved, reserved or started (docs/design-programs.md,
%% "Starting a program").
spawn_without_the_right_is_eperm_test() ->
    ?assertMatch({_, [?ANSWER(1, {error, eperm})]},
                 asked(running(), ?ASK(1, {spawn, ?CAT, spawn_start([])}))).

spawn_at_the_children_quota_is_eagain_test() ->
    Full = lists:foldl(fun(N, C) -> {ok, C1} = erx_prog_handler_core:add_child(C, ?CHILD + N, handler(N), 8), C1 end,
                       spawner(), lists:seq(1, ?ERX_PROGRAMS_QUOTA div 4)),
    ?assertMatch({_, [?ANSWER(1, {error, eagain})]},
                 asked(Full, ?ASK(1, {spawn, ?CAT, spawn_start([])}))).

spawn_descriptors_are_checked_test_() ->
    {C, Open} = lopen_answered(spawner(), self()),
    Ask = fun(Fds) -> asked(C, ?ASK(1, {spawn, ?CAT, spawn_start(Fds)})) end,
    [?_assertMatch({_, [?ANSWER(1, {error, ebadf})]}, Ask([{0, {open, Open + 1}}])),
     ?_assertMatch({_, [?ANSWER(1, {error, ebadf})]}, Ask([{0, {pipe, {7, 1}}}, {1, {pipe, {7, 1}}}])),
     ?_assertMatch({_, [?ANSWER(1, {error, ebadf})]}, Ask([{0, {open, Open}}, {1, {open, Open}}])),
     ?_assertMatch({_, [?ANSWER(1, {error, ebadf})]}, Ask([{0, null}, {1, {dup, 0}}])),
     %% A dup of a dup the grammar refuses, as any frame outside it.
     ?_assertMatch({_, [{end_program, ?REFUSED}]}, Ask([{0, {pipe, {7, 1}}}, {1, {dup, 0}}, {2, {dup, 1}}])),
     ?_assertMatch({_, [?ANSWER(1, {error, enotsup})]}, Ask([{0, {socketpair, {7, 1}, {8, 2}}}])),
     ?_assertMatch({_, [{spawn_resolve, ?CAT, _}]}, Ask([{0, {pipe, {7, 1}}}, {1, {dup, 0}}, {2, null}]))].

%% Step 4, resolve: an Erlang command is enoexec, an executable file enotsup
%% until the filler reads it, and a refusal is the resolution's; none reserves
%% anything, and the next spawn starts afresh.
spawn_resolution_refusals_test_() ->
    [?_assertMatch({_, [?ANSWER(1, {error, Errno})]}, resolved(spawner(), Image))
     || {Image, Errno} <- [{{command, <<"ls">>}, enoexec}, {{file, hd(?TABLE), [<<"x">>]}, enotsup},
                           {{error, enoent}, enoent}, {{error, eacces}, eacces}]] ++
    [?_assertMatch({_, [{spawn_resolve, _, _}]},
                   erx_prog_handler_core:step(sent(element(1, resolved(spawner(), {command, <<"ls">>}))),
                                              ?ASK(2, {spawn, ?CAT, spawn_start([])})))].

%% Step 5, reserve: the command server's handler enters the record, starting,
%% and gets the child's start; the reply waits for its answer, which comes
%% before any report about the child. A kill reaches the child meanwhile.
spawn_of_a_program_reserves_then_starts_it_test() ->
    Fds = [{0, {pipe, {7, 1}}}, {1, {dup, 0}}, {2, null}],
    {C1, [reserve_child]} = resolved(spawner(), {program, <<"cat">>}, Fds),
    Key = make_ref(),
    H = handler(1),
    {C2, [{start_child, H, Key, Spec}]} = erx_prog_handler_core:step(C1, {child_reserved, {ok, H, ?CHILD, Key}}),
    ?assertMatch(#{image := <<"bin/cat">>, fds := Fds, holder := {program, ?PID}, spawn := true,
                   argv := [<<"cat">>], cwd := <<"/">>}, Spec),
    ?assertEqual(?TABLE, maps:get(table, Spec)),
    ?assertMatch({_, [{signal_child, H, sigterm, ?PID}, ?ANSWER(4, ok)]},
                 asked(C2, ?ASK(4, {kill, ?CHILD, sigterm}))),
    {C3, [?ANSWER(1, {ok, ?CHILD})]} = erx_prog_handler_core:step(C2, {child_started, H, {ok, []}}),
    ?assertMatch({_, [{send, {erx_prog, 1, {exit, 1, ?CHILD, {exited, 0}}}}]},
                 erx_prog_handler_core:step(sent(C3), {child_down, H, {shutdown, {program_exit, {exited, 0}}}})).

%% Step 5's opens (docs/design-programs.md, "Starting a program"): an open
%% handed on gives the child an open of its own naming the same description,
%% with the requester's access and no wider; the description counts the
%% child's handler as the holder of one more open before the child's start
%% goes, so the requester's close cannot end it first.
spawn_hands_an_open_on_its_description_test_() ->
    Desc = handler(9),
    H = handler(1),
    Handed = fun(Flags) ->
                     {C, Open} = lopen_answered(spawner(), Desc, Flags),
                     {C1, [reserve_child]} = resolved(C, {program, <<"cat">>}, [{0, {open, Open}}, {1, {dup, 0}}]),
                     {_, [Share, {start_child, H, key, #{fds := Fds}}]} =
                         erx_prog_handler_core:step(C1, {child_reserved, {ok, H, ?CHILD, key}}),
                     {Share, Fds}
             end,
    [?_assertEqual({{share, Desc, H}, [{0, {open, {Desc, Kind, Access}}}, {1, {dup, 0}}]}, Handed(Flags))
     || {Flags, Kind, Access} <- [{0, file, read}, {?ERX_P9_O_WRONLY, file, write},
                                  {?ERX_P9_O_RDWR bor ?ERX_P9_O_APPEND, file, read_write},
                                  {?ERX_P9_O_DIRECTORY, {dir, [<<"data">>, <<"x">>]}, read}]].

%% The child's open names the description it was handed: a seek of the
%% requester's open and a read of the child's go to the one description, so
%% they share its offset. The child's startup message names the open with
%% its access, a directory's with none.
handed_open_is_the_childs_own_on_the_same_description_test_() ->
    Desc = handler(9),
    {Parent, Open} = lopen_answered(spawner(), Desc, 0),
    {_, Seek} = asked(Parent, ?ASK(3, {local, seek, Open, 5, bof})),
    {ok, C0, [holder]} = new(?CHILD, [{0, {open, {Desc, file, read}}}, {1, {dup, 0}}, {2, {open, {Desc, {dir, [<<"d">>]}, read}}}]),
    {C1, Start} = erx_prog_handler_core:step(C0, {holder, ok}),
    {_, Read} = asked(run(C1, [started]), ?ASK(4, {file, read, 0, 4, 2})),
    [?_assertEqual([{seek, Desc, 3, 5, bof}], Seek),
     ?_assertEqual([{start, [{0, {file, 0, read}}, {1, {dup, 0}}, {2, {dir, 1}}]}], Start),
     ?_assertEqual([{read, Desc, 4, 4}], Read),
     ?_assertEqual({error, einval}, new(?CHILD, [{0, {open, {Desc, file, execute}}}])),
     ?_assertEqual({error, einval}, new(?CHILD, [{0, {open, {not_a_pid, file, read}}}]))].

%% A closed open hands nothing on: the spawn that names it is ebadf.
spawn_of_a_closed_open_is_ebadf_test() ->
    {C, Open} = lopen_answered(spawner(), handler(9), 0),
    ?assertMatch({_, [?ANSWER(1, {error, ebadf})]},
                 asked(clunked(C, Open), ?ASK(1, {spawn, ?CAT, spawn_start([{0, {open, Open}}])}))).

%% A core open handed on (docs/design-programs.md, "The startup message"):
%% the request names it {core, Index, Generation}, which this handler cannot
%% check, and the child's start names it by the requester's number alone,
%% {core_share, Number}; the label it is shared from is the requester's
%% image's, which erx_prog_handler reads from the requester's port, never a
%% field of the request. One named twice is ebadf, a dup must name it instead.
spawn_hands_a_core_open_by_its_number_test_() ->
    H = handler(1),
    Number = 7 bsl 32 bor 5,
    {C1, [reserve_child]} = resolved(spawner(), {program, <<"cat">>}, [{0, {core, 5, 7}}, {1, {dup, 0}}]),
    {_, Started} = erx_prog_handler_core:step(C1, {child_reserved, {ok, H, ?CHILD, key}}),
    [?_assertMatch([{start_child, H, key, #{fds := [{0, {core_share, Number}}, {1, {dup, 0}}]}}], Started),
     ?_assertMatch({_, [?ANSWER(1, {error, ebadf})]},
                   asked(spawner(), ?ASK(1, {spawn, ?CAT, spawn_start([{0, {core, 5, 7}},
                                                                                             {1, {core, 5, 7}}])})))].

%% The child's handler passes a core share to its start as it is, reserving
%% nothing; the share itself is the driver's, right after the image starts.
core_share_goes_to_the_start_as_it_is_test_() ->
    {ok, C0, [holder]} = new(?CHILD, [{0, {core_share, 3, 7 bsl 32 bor 5}}, {1, null}]),
    {_, Start} = erx_prog_handler_core:step(C0, {holder, ok}),
    [?_assertEqual([{start, [{0, {core_share, 3, 7 bsl 32 bor 5}}, {1, null}]}], Start),
     ?_assertEqual({error, einval}, new(?CHILD, [{0, {core_share, 0, 1}}])),
     ?_assertEqual({error, einval}, new(?CHILD, [{0, {core_share, 3, 0}}]))].

%% A refused reservation or start is the reply, and the child leaves the
%% record: a kill of it is esrch and its quota place is free again.
spawn_refusals_after_the_reservation_test_() ->
    {C1, [reserve_child]} = resolved(spawner(), {program, <<"cat">>}),
    H = handler(1),
    {C2, _} = erx_prog_handler_core:step(C1, {child_reserved, {ok, H, ?CHILD, make_ref()}}),
    Gone = fun({C, _}) -> asked(sent(C), ?ASK(4, {kill, ?CHILD, sigterm})) end,
    [?_assertMatch({_, [?ANSWER(1, {error, eagain})]},
                   erx_prog_handler_core:step(C1, {child_reserved, {error, eagain}})),
     ?_assertMatch({_, [?ANSWER(1, {error, eagain})]}, erx_prog_handler_core:step(C2, {child_started, H, {error, elimit}})),
     ?_assertMatch({_, [?ANSWER(1, {error, ebadf})]}, erx_prog_handler_core:step(C2, {child_started, H, {error, ebadf}})),
     ?_assertMatch({_, [?ANSWER(1, {error, eio})]}, erx_prog_handler_core:step(C2, {child_down, H, killed})),
     ?_assertMatch({_, [?ANSWER(4, {error, esrch})]},
                   Gone(erx_prog_handler_core:step(C2, {child_started, H, {error, ebadf}}))),
     ?_assertMatch({_, [?ANSWER(4, {error, esrch})]}, Gone(erx_prog_handler_core:step(C2, {child_down, H, killed}))),
     ?_assertMatch({_, []}, erx_prog_handler_core:step(element(1, erx_prog_handler_core:step(C2, {child_started, H, {error, ebadf}})),
                                                       {child_down, H, normal}))].

%% A child whose handler ends with no status (a lost port, a crash, a window
%% that failed) ends signaled sigkill, as a stop by the session reads.
a_child_handler_lost_ends_the_child_with_sigkill_test_() ->
    [?_assertMatch({_, [{send, {erx_prog, 1, {exit, 1, ?CHILD, {signaled, sigkill}}}}]},
                   erx_prog_handler_core:step(child(running(), ?CHILD), {child_down, handler(1), Reason}))
     || Reason <- [program_lost, killed, {shutdown, {window, enodev}}, normal]].

%% A dup and none reserve nothing and go to the start as they are.
plain_descriptors_go_to_the_start_test() ->
    {ok, C0, [holder]} = new(?PID, [{3, {pipe, e}}, {4, {dup, 3}}, {5, null}]),
    {C1, [{inherit, e}]} = erx_prog_handler_core:step(C0, {holder, ok}),
    ?assertEqual([{start, [{3, ?HAND(1)}, {4, {dup, 3}}, {5, null}]}],
                 element(2, erx_prog_handler_core:step(C1, {reserved, ?HAND(1)}))).

%% A signal for the program: sigkill stops it as a stop does, once; sigstop,
%% the session's job control, does nothing; every other signal is its
%% report, naming its sender.
session_sigkill_stops_the_program_test_() ->
    {C1, Stop} = erx_prog_handler_core:step(running(), {signal, sigkill, 1}),
    [?_assertEqual([{end_program, ?ERX_EXIT_SIGNAL + 9}], Stop),
     ?_assertMatch({_, []}, erx_prog_handler_core:step(C1, {signal, sigkill, 1})),
     ?_assertMatch({_, []}, erx_prog_handler_core:step(running(), {signal, sigstop, 1})),
%% A name outside the signal table, or a sender past the last process id,
%% would fail the program's grammar, so the core drops it.
?_assertMatch({_, []}, erx_prog_handler_core:step(running(), {signal, nosuch, 1})),
?_assertMatch({_, []}, erx_prog_handler_core:step(running(), {signal, sigterm, ?ERX_PROG_PID_MAX + 1}))
     | [?_assertEqual({send, {erx_prog, 1, {signal, Signal, Sender}}},
                      hd(element(2, erx_prog_handler_core:step(running(), {signal, Signal, Sender}))))
        || Signal <- [sigint, sigterm, sigchld, sigtstp, sigcont], Sender <- [1, ?PID + 3]]].

%% The child record (docs/design-programs.md, "The program record"): a child
%% enters it at its reservation, within the children quota.
add_child_test_() ->
    {ok, C1} = erx_prog_handler_core:add_child(running(), ?CHILD, handler(1), 2),
    {ok, C2} = erx_prog_handler_core:add_child(C1, ?CHILD + 1, handler(2), 2),
    [?_assertEqual({error, eagain}, erx_prog_handler_core:add_child(C2, ?CHILD + 2, handler(3), 2)),
     ?_assertEqual({error, eagain}, erx_prog_handler_core:add_child(running(), ?CHILD, handler(1), 0)),
     ?_assertError(function_clause, erx_prog_handler_core:add_child(C1, ?CHILD, handler(1), 2)),
?_assertError({badmatch, _}, erx_prog_handler_core:add_child(C1, ?CHILD + 2, handler(1), 2)),
     ?_assertError(function_clause, erx_prog_handler_core:add_child(running(), ?PID, handler(1), 2)),
     ?_assertError(function_clause, erx_prog_handler_core:add_child(element(2, new(?PID, [])), ?CHILD,
                                                                    handler(1), 2))].

%% A quota past prog_children_max, liberx's child table, is held at the table's
%% size: one more child would end the program with SIGSYS, so it is eagain.
add_child_never_passes_the_table_test() ->
    Quota = ?ERX_PROG_CHILDREN_MAX + 1,
    Full = lists:foldl(fun(N, C) -> {ok, C1} = erx_prog_handler_core:add_child(C, ?CHILD + N, handler(N), Quota), C1 end,
                       running(), lists:seq(1, ?ERX_PROG_CHILDREN_MAX)),
    ?assertEqual({error, eagain}, erx_prog_handler_core:add_child(Full, ?CHILD, handler(0), Quota)).

%% A child's end, told by its handler's exit, is the exit report of its
%% first state change; a second telling, or a handler of no child, is none.
an_ended_child_is_reported_to_its_parent_test() ->
    C = child(running(), ?CHILD),
    {C1, Report} = erx_prog_handler_core:step(C, {child_down, handler(1), {shutdown, {program_exit, {signaled, sigsegv}}}}),
    ?assertEqual([{send, {erx_prog, 1, {exit, 1, ?CHILD, {signaled, sigsegv}}}}], Report),
    ?assertMatch({_, []}, erx_prog_handler_core:step(sent(C1), {child_down, handler(1), {shutdown, {program_exit, {exited, 0}}}})),
    ?assertMatch({_, []}, erx_prog_handler_core:step(C, {child_down, handler(9), {shutdown, {program_exit, {exited, 0}}}})).

%% A kill of a running child has its handler carry the signal out, and a
%% stop or continue signal, sigtstp included, is eperm.
kill_of_a_running_child_reaches_its_handler_test_() ->
    C = child(running(), ?CHILD),
    Handler = handler(1),
    [?_assertMatch({_, [{signal_child, Handler, Signal, ?PID}, ?ANSWER(4, ok)]},
                   asked(C, ?ASK(4, {kill, ?CHILD, Signal})))
     || Signal <- [sigkill, sigterm, sigint, sighup]] ++
    [?_assertMatch({_, [?ANSWER(4, {error, eperm})]}, asked(C, ?ASK(4, {kill, ?CHILD, Signal})))
     || Signal <- [sigstop, sigtstp, sigttin, sigttou, sigcont]] ++
    [?_assertMatch({_, [?ANSWER(4, ok)]}, asked(C, ?ASK(4, {probe, ?CHILD})))].

%% An ended child stays in the record, reached by a kill that does nothing
%% and by a probe, until a waited names its latest count; a stale count, or
%% a waited of a child that runs, takes nothing. Once waited for it is
%% gone: a kill or a probe of it is esrch, and its quota is free again.
a_child_is_forgotten_only_once_waited_test() ->
    Running = child(running(), ?CHILD),
    Ended = sent(element(1, erx_prog_handler_core:step(Running, {child_down, handler(1), {shutdown, {program_exit, {exited, 7}}}}))),
    ?assertEqual({error, eagain}, erx_prog_handler_core:add_child(Ended, ?CHILD + 1, handler(2), 1)),
    ?assertEqual(Running, waited(Running, ?CHILD, 1)),
    ?assertMatch({_, [?ANSWER(4, ok)]}, asked(Ended, ?ASK(4, {kill, ?CHILD, sigterm}))),
    ?assertMatch({_, [?ANSWER(4, ok)]}, asked(Ended, ?ASK(4, {probe, ?CHILD}))),
    ?assertEqual(Ended, waited(Ended, ?CHILD, 2)),
    ?assertEqual(Ended, waited(Ended, ?PID, 1)),
    Reaped = waited(Ended, ?CHILD, 1),
    ?assertMatch({_, [?ANSWER(4, {error, esrch})]}, asked(Reaped, ?ASK(4, {kill, ?CHILD, sigterm}))),
    ?assertMatch({_, [?ANSWER(4, {error, esrch})]}, asked(Reaped, ?ASK(4, {probe, ?CHILD}))),
    ?assertMatch({ok, _}, erx_prog_handler_core:add_child(Reaped, ?CHILD + 1, handler(2), 1)).

%% Every state of a record of three children, each absent, running or
%% ended, within a quota of two, and every event of the child protocol from
%% each: a reservation, a child's end, a waited, a kill and a probe, each
%% naming each child, the program itself or a stranger. The core's sends and
%% other actions must be the model's, and the record the model's after it.
exhaustive_child_record_test() ->
    Explored = explore([#{}], sets:new([{version, 2}])),
    %% Every state the quota allows: 3^3 less the three-child states.
    ?assertEqual(27 - 8, sets:size(Explored)).

explore([], Seen) ->
    Seen;
explore([M | Rest], Seen) ->
    case sets:is_element(M, Seen) of
        true ->
            explore(Rest, Seen);
        false ->
            Next = [child_event(M, Event) || Event <- child_events(M)],
            explore(Rest ++ Next, sets:add_element(M, Seen))
    end.

%% The children by process id, each with its handler's number.
-define(KIDS, [{?CHILD, 1}, {?CHILD + 1, 2}, {?CHILD + 2, 3}]).
-define(QUOTA, 2).

child_events(M) ->
    Targets = [?CHILD, ?CHILD + 1, ?CHILD + 2, ?PID, ?PID + 50],
    [{add, Pid, N} || {Pid, N} <- ?KIDS, not is_map_key(Pid, M)] ++
        [{child_ended, Kid, {exited, N}} || {_, N} = Kid <- ?KIDS ++ [{none, 9}]] ++
        [?ASK(5, {waited, Pid, Count}) || Pid <- Targets, Count <- [1, 2]] ++
        [?ASK(6, {kill, Pid, Signal}) || Pid <- Targets, Signal <- [sigterm, sigkill, sigtstp, sigstop, sigcont]] ++
        [?ASK(7, {probe, Pid}) || Pid <- Targets].

%% The core built for model M, stepped with Event against the model: what it
%% sends and does, and its record after it, read back by kills (observed/2);
%% the model after it.
child_event(M, Event) ->
    C = maps:fold(fun(Pid, State, Acc) -> modelled(Acc, Pid, State) end, running(), M),
    {Expected, M1} = child_model(M, Event),
    {Observed, C1} = drained(C, Event),
    ?assertEqual({Event, Expected}, {Event, Observed}),
    ?assertEqual({Event, M1}, {Event, maps:from_list([{Pid, State} || {Pid, _} <- ?KIDS,
                                                                    State <- [observed(C1, Pid)], State =/= absent])}),
    M1.

%% Child Pid as a kill of it with sigterm finds it in C's record: absent when
%% the kill is esrch, running when its handler carries it out, ended when it
%% answers ok and does nothing.
observed(C, Pid) ->
    case asked(C, ?ASK(8, {kill, Pid, sigterm})) of
        {_, [?ANSWER(8, {error, esrch})]} -> absent;
        {_, [{signal_child, _, sigterm, ?PID}, ?ANSWER(8, ok)]} -> running;
        {_, [?ANSWER(8, ok)]} -> ended
    end.

%% A core with child Pid in State: running, or ended with its exit report taken.
modelled(C, Pid, State) ->
    {Pid, N} = lists:keyfind(Pid, 1, ?KIDS),
    C1 = child(C, Pid, handler(N)),
    case State of
        running -> C1;
        ended -> sent(element(1, erx_prog_handler_core:step(C1, {child_down, handler(N), {shutdown, {program_exit, {exited, N}}}})))
    end.

%% Event's actions with every frame they send taken in order, as
%% {Frames, OtherActions}, a reservation's answer standing for its actions,
%% and the core after them.
drained(C, {add, Pid, N}) ->
    case erx_prog_handler_core:add_child(C, Pid, handler(N), ?QUOTA) of
        {ok, C1} -> {{[], [ok]}, C1};
        {error, Errno} -> {{[], [Errno]}, C}
    end;
drained(C, {child_ended, {_Pid, N}, Status}) ->
    drained(C, {child_down, handler(N), {shutdown, {program_exit, Status}}});
drained(C, Event) ->
    {C1, Actions} = erx_prog_handler_core:step(C, Event),
    drain(C1, Actions, [], []).

drain(C, [], Frames, Other) ->
    {{lists:reverse(Frames), lists:reverse(Other)}, C};
drain(C, [{send, Frame} | Rest], Frames, Other) ->
    {C1, More} = erx_prog_handler_core:step(C, {sent, ok}),
    drain(C1, Rest ++ More, [Frame | Frames], Other);
drain(C, [Action | Rest], Frames, Other) ->
    drain(C, Rest, Frames, [Action | Other]).

%% The model: what each event sends and does, and the record after it.
child_model(M, {add, Pid, _N}) when map_size(M) < ?QUOTA -> {{[], [ok]}, M#{Pid => running}};
child_model(M, {add, _Pid, _N}) -> {{[], [eagain]}, M};
child_model(M, {child_ended, {Pid, _N}, Status}) ->
    case maps:get(Pid, M, none) of
        running -> {{[{erx_prog, 1, {exit, 1, Pid, Status}}], []}, M#{Pid := ended}};
        _ -> {{[], []}, M}
    end;
child_model(M, ?ASK(Slot, {waited, Pid, Count})) ->
    M1 = case {maps:get(Pid, M, none), Count} of
             {ended, 1} -> maps:remove(Pid, M);
             _ -> M
         end,
    {{[{erx_prog, 1, Slot, ok}], []}, M1};
child_model(M, ?ASK(Slot, {kill, Pid, Signal})) ->
    {{kill_frames(M, Slot, Pid, Signal), kill_actions(M, Pid, Signal)}, M};
child_model(M, ?ASK(Slot, {probe, Pid})) ->
    Reply = case Pid =:= ?PID orelse is_map_key(Pid, M) of
                true -> ok;
                false -> {error, esrch}
            end,
    {{[{erx_prog, 1, Slot, Reply}], []}, M}.

%% A kill's outcome by its target and signal, written out: the program
%% itself takes sigterm and sigtstp as reports and sigkill as a stop; a child
%% of the record takes sigterm and sigkill; the rest is job control.
kill_frames(_M, Slot, ?PID, Signal) when Signal =:= sigterm; Signal =:= sigtstp ->
    [{erx_prog, 1, {signal, Signal, ?PID}}, {erx_prog, 1, Slot, ok}];
kill_frames(_M, Slot, ?PID, sigkill) -> [{erx_prog, 1, Slot, ok}];
kill_frames(_M, Slot, ?PID, _JobControl) -> [{erx_prog, 1, Slot, {error, eperm}}];
kill_frames(M, Slot, Pid, Signal) ->
    case {is_map_key(Pid, M), Signal} of
        {false, _} -> [{erx_prog, 1, Slot, {error, esrch}}];
        {true, sigterm} -> [{erx_prog, 1, Slot, ok}];
        {true, sigkill} -> [{erx_prog, 1, Slot, ok}];
        {true, _} -> [{erx_prog, 1, Slot, {error, eperm}}]
    end.

kill_actions(_M, ?PID, sigkill) ->
    [{end_program, ?KILLED}];
kill_actions(M, Pid, Signal) when Signal =:= sigterm; Signal =:= sigkill ->
    case {maps:get(Pid, M, none), lists:keyfind(Pid, 1, ?KIDS)} of
        {running, {Pid, N}} -> [{signal_child, handler(N), Signal, ?PID}];
        _ -> []
    end;
kill_actions(_M, _Pid, _Signal) ->
    [].

%% Core C with child Pid, whose handler is handler(1) or Handler, within any quota.
child(C, Pid) -> child(C, Pid, handler(1)).

child(C, Pid, Handler) ->
    {ok, C1} = erx_prog_handler_core:add_child(C, Pid, Handler, 16),
    C1.

%% A child's handler as the core holds it, which it never sends to.
handler(N) -> list_to_pid("<0." ++ integer_to_list(10000 + N) ++ ".0>").

%% C once a waited of Pid and Count was answered and its reply taken.
waited(C, Pid, Count) ->
    {C1, [?ANSWER(5, ok)]} = asked(C, ?ASK(5, {waited, Pid, Count})),
    sent(C1).


open_is_relayed_then_answered_with_an_open_test_() ->
    {C1, Relayed} = asked(running(), ?ASK(7, {file, lopen, cwd, <<"doom.wad">>, 0})),
    {C2, Answered} = erx_prog_handler_core:step(C1, {file_opened, 7, {ok, desc, file}}),
    {_, Second} = asked(sent(C2), ?ASK(8, {file, lcreate, cwd, <<"f">>, 1, 8#644})),
    [?_assertEqual([{open, 7, <<"doom.wad">>, 0, none, ?PROGRAM(?TABLE), [<<"data">>]}], Relayed),
     ?_assertEqual([?ANSWER(7, {ok, 0})], Answered),
     ?_assertEqual([{open, 8, <<"f">>, 1, 8#644, ?PROGRAM(?TABLE), [<<"data">>]}], Second)].

refused_open_answers_its_errno_test_() ->
    {C1, _} = asked(running(), ?ASK(7, {file, lopen, cwd, <<"x">>, 0})),
    [?_assertMatch({_, [?ANSWER(7, {error, enoent})]},
                   erx_prog_handler_core:step(C1, {file_opened, 7, {error, enoent}})),
     %% An error the protocol has no name for is eio.
     ?_assertMatch({_, [?ANSWER(7, {error, eio})]},
                   erx_prog_handler_core:step(C1, {file_opened, 7, {error, no_such_errno}}))].

unknown_open_flags_are_einval_test_() ->
    [?_assertMatch({_, [?ANSWER(7, {error, einval})]}, asked(running(), ?ASK(7, Request)))
     || Request <- [{file, lopen, cwd, <<"x">>, 16#40}, {file, lopen, cwd, <<"x">>, 3},
                    {file, lcreate, cwd, <<"x">>, 16#40000, 8#644},
                    {file, lcreate, cwd, <<"x">>, ?ERX_P9_O_EXCL bor ?ERX_P9_O_DIRECTORY, 8#644}]].

%% O_DIRECTORY and O_NOFOLLOW go to the resolution as the program sent them; an lcreate
%% with O_DIRECTORY, which creates nothing, goes as a lookup, and an lopen with O_EXCL
%% and O_DIRECTORY, whose O_EXCL means nothing without O_CREAT, goes too.
directory_and_nofollow_are_relayed_test_() ->
    Directory = ?ERX_P9_O_DIRECTORY,
    Both = ?ERX_P9_O_DIRECTORY bor ?ERX_P9_O_NOFOLLOW,
    Excl = ?ERX_P9_O_EXCL bor ?ERX_P9_O_DIRECTORY,
    [?_assertMatch({_, [{open, 7, <<"d">>, Flags, Mode, _, _}]},
                   asked(running(), ?ASK(7, Request)))
     || {Request, Flags, Mode} <- [{{file, lopen, cwd, <<"d">>, Both}, Both, none},
                                   {{file, lcreate, cwd, <<"d">>, ?ERX_P9_O_NOFOLLOW, 8#644}, ?ERX_P9_O_NOFOLLOW, 8#644},
                                   {{file, lcreate, cwd, <<"d">>, Directory, 8#644}, Directory, none},
                                   {{file, lopen, cwd, <<"d">>, Excl}, Excl, none}]].

opens_past_the_descriptor_bound_are_emfile_test() ->
    Full = lists:foldl(fun(N, C) -> opened(C, 7, N) end, running(), lists:seq(1, 1024)),
    ?assertMatch({_, [?ANSWER(7, {error, emfile})]},
                 asked(Full, ?ASK(7, {file, lopen, cwd, <<"x">>, 0}))).

%% A first open of /dev/draw waits for its window outside the pending
%% requests and still counts toward the bound: with 1023 opens held and it
%% waiting, another open is emfile.
an_open_waiting_for_its_window_counts_toward_the_bound_test() ->
    Held = lists:foldl(fun(N, C) -> opened(C, 7, N) end, running(), lists:seq(1, 1023)),
    {Waiting, [{first_window, none}]} =
        asked(Held, ?ASK(9, {file, lopen, cwd, <<"/dev/draw">>, 2})),
    ?assertMatch({_, [?ANSWER(8, {error, emfile})]},
                 asked(Waiting, ?ASK(8, {file, lopen, cwd, <<"y">>, 0}))).

read_copies_then_answers_its_count_test() ->
    C = opened(running(), 7, desc),
    {C1, Relayed} = asked(C, ?ASK(3, {file, read, 0, 4, 2})),
    {C2, Copy} = erx_prog_handler_core:step(C1, {file_done, 3, {ok, <<"wad!">>}}),
    {_, Answer} = erx_prog_handler_core:step(C2, {file_copied, 3, ok}),
    ?assertEqual([{read, desc, 3, 4}], Relayed),
    ?assertEqual([{copy_in, 3, 2, <<"wad!">>}], Copy),
    ?assertEqual([?ANSWER(3, {ok, 4})], Answer).

%% A readdir is a read of the listing: its packed entries are copied into the
%% slot and answered with their count, 0 at the end; a Count below one entry
%% of the largest shape, 24 bytes and a 255-byte name, is einval.
readdir_copies_then_answers_its_count_test() ->
    C = opened(running(), 7, desc),
    {C1, Relayed} = asked(C, ?ASK(3, {file, readdir, 0, 279, 2})),
    {C2, Copy} = erx_prog_handler_core:step(C1, {file_done, 3, {ok, <<0:200>>}}),
    {_, Answer} = erx_prog_handler_core:step(C2, {file_copied, 3, ok}),
    ?assertEqual([{readdir, desc, 3, 279}], Relayed),
    ?assertEqual([{copy_in, 3, 2, <<0:200>>}], Copy),
    ?assertEqual([?ANSWER(3, {ok, 25})], Answer),
    {C3, _} = asked(C, ?ASK(4, {file, readdir, 0, 279, 2})),
    ?assertEqual({ok, 0}, answer(erx_prog_handler_core:step(C3, {file_done, 4, eof}))).

readdir_below_one_largest_entry_is_einval_test() ->
    ?assertMatch({_, [?ANSWER(3, {error, einval})]},
                 erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, readdir, 0, 278, 2}))),
    ?assertMatch({_, [?ANSWER(4, {error, ebadf})]},
                 asked(running(), ?ASK(4, {file, readdir, 5, 279, 2}))).

read_at_the_end_answers_zero_test() ->
    {C1, _} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, read, 0, 4, 2})),
    ?assertEqual({ok, 0}, answer(erx_prog_handler_core:step(C1, {file_done, 3, eof}))).

%% A read's answer longer than its count is never copied.
read_longer_than_its_count_is_eio_test() ->
    {C1, _} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, read, 0, 4, 2})),
    ?assertMatch({_, [?ANSWER(3, {error, eio})]},
                 erx_prog_handler_core:step(C1, {file_done, 3, {ok, <<"five!">>}})).

failed_copy_answers_its_errno_test() ->
    {C1, _} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, read, 0, 4, 2})),
    {C2, _} = erx_prog_handler_core:step(C1, {file_done, 3, {ok, <<"ab">>}}),
    ?assertEqual({error, enosys}, answer(erx_prog_handler_core:step(C2, {file_copied, 3, {error, enosys}}))).

write_answers_its_count_test() ->
    {C1, Relayed} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, write, 0, 9, 1})),
    ?assertEqual([{write, desc, 3, 1, 9}], Relayed),
    ?assertEqual({ok, 9}, answer(erx_prog_handler_core:step(C1, {file_done, 3, ok}))).

clunk_takes_the_open_out_at_once_test() ->
    {C1, Relayed} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, clunk, 0})),
    {C2, Answer} = erx_prog_handler_core:step(C1, {file_done, 3, ok}),
    ?assertEqual([{clunk, desc, 3}], Relayed),
    ?assertEqual([?ANSWER(3, ok)], Answer),
    ?assertEqual({error, ebadf}, answer(asked(sent(C2), ?ASK(4, {file, read, 0, 1, 0})))).

%% A clunk frees its open's number, and the next open takes the lowest number
%% free: 0, 1 and 2 open, 1 then 0 clunked, and the next three opens are 0, 1
%% and 3.
clunked_numbers_are_reused_lowest_first_test() ->
    C3 = lists:foldl(fun(Desc, C) -> opened(C, 7, Desc) end, running(), [d0, d1, d2]),
    C5 = lists:foldl(fun(Open, C) -> clunked(C, Open) end, C3, [1, 0]),
    {C6, Open0} = lopen_answered(C5, e0),
    {C7, Open1} = lopen_answered(C6, e1),
    {_, Open3} = lopen_answered(C7, e2),
    ?assertEqual([0, 1, 3], [Open0, Open1, Open3]).

%% Every sequence of opens and clunks up to seven steps, a clunk of each
%% number up to 4 whether open or not, against the rule written as a scan of
%% a plain map: an open takes the lowest number the table does not hold, and
%% a clunk relays the description its number names, or is ebadf. A step's
%% description is the depth left, which only falls along a path, so no two
%% descriptions on one path are alike.
opens_take_the_lowest_free_number_in_every_order_test_() ->
    {timeout, 60, fun() -> ?assertEqual(ok, opens_walk(7, running(), #{})) end}.

opens_walk(0, _C, _Oracle) ->
    ok;
opens_walk(Depth, C, Oracle) ->
    lists:foreach(fun(Step) ->
                          {C1, Oracle1} = opens_step(Step, Depth, C, Oracle),
                          opens_walk(Depth - 1, C1, Oracle1)
                  end, [open | [{clunk, N} || N <- lists:seq(0, 4)]]).

opens_step(open, Desc, C, Oracle) ->
    {C1, Open} = lopen_answered(C, Desc),
    ?assertEqual(hd([N || N <- lists:seq(0, map_size(Oracle)), not is_map_key(N, Oracle)]), Open),
    {C1, Oracle#{Open => Desc}};
opens_step({clunk, N}, _Desc, C, Oracle) ->
    {C1, Relayed} = asked(C, ?ASK(3, {file, clunk, N})),
    case maps:take(N, Oracle) of
        {Desc, Oracle1} ->
            ?assertEqual([{clunk, Desc, 3}], Relayed),
            {C2, [?ANSWER(3, ok)]} = erx_prog_handler_core:step(C1, {file_done, 3, ok}),
            {sent(C2), Oracle1};
        error ->
            ?assertEqual([?ANSWER(3, {error, ebadf})], Relayed),
            {sent(C1), Oracle}
    end.

unknown_open_is_ebadf_test_() ->
    [?_assertMatch({_, [?ANSWER(3, {error, ebadf})]},
                   erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, Request)))
     || Request <- [{file, read, 1, 4, 0}, {file, write, 1, 4, 0}, {file, clunk, 1},
                    {file, pread, 1, 0, 4, 0}, {file, pwrite, 1, 0, 4, 0}, {local, seek, 1, 0, bof},
                    {file, fsync, 1}, {file, ftruncate, 1, 0}, {file, fchmod, 1, 8#644},
                    {file, futimens, 1, now, now}]].

%% A pread goes to the description at its own offset, and its bytes are copied as a
%% read's are, never more than it asked for.
pread_copies_then_answers_its_count_test() ->
    At = 1 bsl 40,
    {C1, Relayed} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, pread, 0, At, 4, 2})),
    {C2, Copy} = erx_prog_handler_core:step(C1, {file_done, 3, {ok, <<"wad!">>}}),
    ?assertEqual([{pread, desc, 3, At, 4}], Relayed),
    ?assertEqual([{copy_in, 3, 2, <<"wad!">>}], Copy),
    ?assertEqual({ok, 4}, answer(erx_prog_handler_core:step(C2, {file_copied, 3, ok}))).

pread_past_the_end_answers_zero_test() ->
    {C1, _} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, pread, 0, 99, 4, 2})),
    ?assertEqual({ok, 0}, answer(erx_prog_handler_core:step(C1, {file_done, 3, eof}))).

pread_longer_than_its_count_is_eio_test() ->
    {C1, _} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, pread, 0, 0, 4, 2})),
    ?assertEqual({error, eio}, answer(erx_prog_handler_core:step(C1, {file_done, 3, {ok, <<"five!">>}}))).

pwrite_answers_its_count_test() ->
    {C1, Relayed} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, pwrite, 0, 7, 9, 1})),
    ?assertEqual([{pwrite, desc, 3, 1, 7, 9}], Relayed),
    ?assertEqual({ok, 9}, answer(erx_prog_handler_core:step(C1, {file_done, 3, ok}))),
    {C2, _} = erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, {file, pwrite, 0, 7, 9, 1})),
    ?assertEqual({error, enospc}, answer(erx_prog_handler_core:step(C2, {file_done, 3, {error, enospc}}))).

%% A path call goes to the effect side over the program's table from its working
%% directory, holding no open, and its answer is its reply: ok, an error, or a stat's
%% attributes as a getattr's are given; an error the protocol lacks is eio.
path_calls_are_relayed_then_answered_test_() ->
    Ask = fun(Request) -> asked(running(), ?ASK(3, Request)) end,
    Done = fun(C, Result) -> answer(erx_prog_handler_core:step(C, {file_done, 3, Result})) end,
    Relayed = fun(Call) -> [{path_call, 3, Call, ?PROGRAM(?TABLE), [<<"data">>]}] end,
    {Mkdir, MkdirSent} = Ask({file, mkdir, cwd, <<"d">>, 8#755}),
    {Unlink, UnlinkSent} = Ask({file, unlinkat, cwd, <<"d">>, 16#200}),
    {Rename, RenameSent} = Ask({file, renameat, cwd, <<"a">>, cwd, <<"/data/b">>}),
    {Stat, StatSent} = Ask({file, stat, cwd, <<"l">>, nofollow}),
    {Access, AccessSent} = Ask({file, access, cwd, <<"f">>, 6, follow}),
    {Chmod, ChmodSent} = Ask({file, chmod, cwd, <<"l">>, 8#4755, nofollow}),
    {Truncate, TruncateSent} = Ask({file, truncate, cwd, <<"/data/f">>, 1 bsl 40}),
    {Utimens, UtimensSent} = Ask({file, utimens, cwd, <<"f">>, now, {set, 7, 1}, nofollow}),
    [?_assertEqual(Relayed({utimens, <<"f">>, now, {set, 7, 1}, nofollow}), UtimensSent),
     ?_assertEqual({error, erofs}, Done(Utimens, {error, erofs})),
     ?_assertEqual(ok, Done(Utimens, ok)),
     ?_assertEqual(Relayed({mkdir, <<"d">>, 8#755}), MkdirSent),
     ?_assertEqual(Relayed({access, <<"f">>, 6, follow}), AccessSent),
     ?_assertEqual(Relayed({chmod, <<"l">>, 8#4755, nofollow}), ChmodSent),
     ?_assertEqual([{path_call, 3, {truncate, <<"/data/f">>, 1 bsl 40}, ?PROGRAM(?TABLE), []}], TruncateSent),
     ?_assertEqual(ok, Done(Access, ok)),
     ?_assertEqual({error, eacces}, Done(Access, {error, eacces})),
     ?_assertEqual({error, erofs}, Done(Chmod, {error, erofs})),
     ?_assertEqual({error, eisdir}, Done(Truncate, {error, eisdir})),
     ?_assertEqual(ok, Done(Truncate, ok)),
     ?_assertEqual(Relayed({unlinkat, <<"d">>, 16#200}), UnlinkSent),
     ?_assertEqual(Relayed({renameat, <<"a">>, [], <<"/data/b">>}), RenameSent),
     ?_assertEqual(Relayed({stat, <<"l">>, nofollow}), StatSent),
     ?_assertEqual(ok, Done(Mkdir, ok)),
     ?_assertEqual({error, eexist}, Done(Mkdir, {error, eexist})),
     ?_assertEqual({error, enotempty}, Done(Unlink, {error, enotempty})),
     ?_assertEqual(ok, Done(Rename, ok)),
     ?_assertEqual({error, eio}, Done(Rename, {error, badarg})),
     ?_assertEqual({ok, #{mode => 8#120777, size => 3}}, Done(Stat, {ok, #file_info{mode = 8#120777, size = 3}})),
     ?_assertEqual({error, eoverflow}, Done(Stat, {ok, #file_info{links = 1 bsl 32}})),
     ?_assertEqual({error, enoent}, Done(Stat, {error, enoent}))].

%% A chdir is resolved as a path call from the working directory; the place it reached
%% is set in the core, its one keeper, and only then is the chdir's reply, while an
%% error, a place erx_path:cwd/1 would not read, or the core's refusal of the place
%% answers an error (docs/design-file-requests.md, "The working directory has one
%% keeper, the core").
chdir_sets_the_working_directory_in_the_core_test_() ->
    Done = fun(C, Result) -> erx_prog_handler_core:step(C, {file_done, 3, Result}) end,
    Set = fun(C, Result) -> erx_prog_handler_core:step(C, {cwd_set, 3, <<"/data/d">>, Result}) end,
    {Chdir, ChdirSent} = asked(running(), ?ASK(3, {local, chdir, cwd, <<"d">>})),
    {Setting, SetSent} = Done(Chdir, {cwd, <<"/data/d">>}),
    [?_assertEqual([{path_call, 3, {chdir, <<"d">>}, ?PROGRAM(?TABLE), [<<"data">>]}], ChdirSent),
     ?_assertEqual([{set_cwd, 3, [<<"data">>, <<"d">>], <<"/data/d">>}], SetSent),
     ?_assertEqual({ok, <<"/data/d">>}, answer(Set(Setting, ok))),
     ?_assertEqual({error, ebadf}, answer(Set(Setting, {error, ebadf}))),
     ?_assertEqual({error, enotdir}, answer(Done(Chdir, {error, enotdir}))),
     ?_assertEqual({error, einval}, answer(Done(Chdir, {cwd, <<"/data/d/">>})))].

%% A path from the working directory waits while the core's is read with place, then
%% is resolved from the place the core answers, renameat's two paths from one read;
%% a refused read answers the request; an absolute path starts at / and reads
%% nothing; a path from a directory's open in the core reads that open's place. The handler keeps no working directory.
a_path_from_the_working_directory_reads_the_core_test_() ->
    Step = fun erx_prog_handler_core:step/2,
    {Stat, StatRead} = Step(running(), ?ASK(3, {file, stat, cwd, <<"f">>, follow})),
    {Rename, RenameRead} = Step(running(), ?ASK(3, {file, renameat, cwd, <<"a">>, cwd, <<"b">>})),
    {Core, CoreRead} = Step(running(), ?ASK(3, {file, stat, {core, 5, 1}, <<"f">>, follow})),
    Place = [<<"tmp">>, <<"e">>],
    [?_assertEqual([{place, 3, [cwd]}], StatRead),
     ?_assertEqual([{path_call, 3, {stat, <<"/tmp/f">>, follow}, ?PROGRAM(?TABLE), []}],
                   element(2, Step(running(), ?ASK(3, {file, stat, cwd, <<"/tmp/f">>, follow})))),
     ?_assertEqual([{path_call, 3, {stat, <<"f">>, follow}, ?PROGRAM(?TABLE), Place}],
                   element(2, Step(Stat, {placed, 3, {ok, #{cwd => Place}}}))),
     ?_assertEqual({error, ebadf}, answer(Step(Stat, {placed, 3, {error, ebadf}}))),
     ?_assertEqual([{place, 3, [cwd]}], RenameRead),
     ?_assertEqual([{path_call, 3, {renameat, <<"a">>, Place, <<"b">>}, ?PROGRAM(?TABLE), Place}],
                   element(2, Step(Rename, {placed, 3, {ok, #{cwd => Place}}}))),
     ?_assertEqual([{place, 3, [{core, 5, 1}]}], CoreRead),
     ?_assertEqual([{path_call, 3, {stat, <<"f">>, follow}, ?PROGRAM(?TABLE), Place}],
                   element(2, Step(Core, {placed, 3, {ok, #{{core, 5, 1} => Place}}})))].

%% An fsync, an ftruncate or an fchmod goes to the open's description, which
%% answers ok or an errno, and its answer is the reply.
open_calls_are_relayed_to_the_description_test_() ->
    Ask = fun(Request) -> erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, Request)) end,
    Done = fun(C, Result) -> answer(erx_prog_handler_core:step(C, {file_done, 3, Result})) end,
    {Fsync, FsyncSent} = Ask({file, fsync, 0}),
    {Ftruncate, FtruncateSent} = Ask({file, ftruncate, 0, 4096}),
    {Fchmod, FchmodSent} = Ask({file, fchmod, 0, 8#600}),
    {Futimens, FutimensSent} = Ask({file, futimens, 0, omit, now}),
    [?_assertEqual([{open_call, desc, 3, {futimens, omit, now}}], FutimensSent),
     ?_assertEqual({error, erofs}, Done(Futimens, {error, erofs})),
     ?_assertEqual([{open_call, desc, 3, fsync}], FsyncSent),
     ?_assertEqual([{open_call, desc, 3, {ftruncate, 4096}}], FtruncateSent),
     ?_assertEqual([{open_call, desc, 3, {fchmod, 8#600}}], FchmodSent),
     ?_assertEqual(ok, Done(Fsync, ok)),
     ?_assertEqual({error, eio}, Done(Fsync, {error, eio})),
     ?_assertEqual({error, einval}, Done(Ftruncate, {error, einval})),
     ?_assertEqual(ok, Done(Fchmod, ok)),
     ?_assertEqual({error, erofs}, Done(Fchmod, {error, erofs})),
     ?_assertEqual({error, eio}, Done(Fchmod, {error, badarg}))].

%% A seek goes to the description, which answers the offset it reached or its error.
seek_answers_the_offset_reached_test_() ->
    Ask = fun(Request) -> erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, Request)) end,
    {C1, Relayed} = Ask({local, seek, 0, -5, cur}),
    [?_assertEqual([{seek, desc, 3, -5, cur}], Relayed),
     ?_assertEqual({ok, 95}, answer(erx_prog_handler_core:step(C1, {file_done, 3, {ok, 95}}))),
     ?_assertEqual({error, einval}, answer(erx_prog_handler_core:step(C1, {file_done, 3, {error, einval}}))),
     ?_assertEqual({error, eoverflow}, answer(erx_prog_handler_core:step(C1, {file_done, 3, {error, eoverflow}}))),
     %% An offset past off_t from the description is never sent as one.
     ?_assertEqual({error, eio}, answer(erx_prog_handler_core:step(C1, {file_done, 3, {ok, 1 bsl 63}})))].


%% The program was started with 4 slots: slot 4 is past them.
data_slot_past_the_program_slots_is_einval_test_() ->
    [?_assertMatch({_, [?ANSWER(3, {error, einval})]},
                   erx_prog_handler_core:step(opened(running(), 7, desc), ?ASK(3, Request)))
     || Request <- [{file, read, 0, 4, 4}, {file, write, 0, 4, 15}, {file, pread, 0, 0, 4, 4},
                    {file, pwrite, 0, 0, 4, 15}]].

%% A kill reaches the program while a file request waits.
kill_while_a_file_request_waits_test() ->
    {C1, _} = asked(running(), ?ASK(7, {file, lopen, cwd, <<"x">>, 0})),
    ?assertMatch({_, [{end_program, ?KILLED}, ?ANSWER(3, ok)]},
                 asked(C1, ?ASK(3, {kill, ?PID, sigkill}))).

%% Narrowing: each path an entry of its own, rooted where the path lies on
%% the starter's deepest entry holding it, with its rights or read-only.
narrowing_test_() ->
    %% The grants' provider, one row for the table and the expected entries alike.
    Provider = {self(), 1},
    Table = [#{point => [], provider => release, root => [], rights => ro},
             #{point => [<<"data">>], provider => {grant, Provider, <<"t">>}, root => [<<"r">>], rights => rw}],
    Narrow = fun(Within) -> files_of(erx_prog_handler_core:new(?PID, [], (files())#{table := Table, within := Within})) end,
    [?_assertEqual(?PROGRAM([#{point => [<<"data">>, <<"logs">>], provider => {grant, Provider, <<"t">>},
                               root => [<<"r">>, <<"logs">>], rights => ro}]),
                   Narrow([{<<"/data/logs">>, ro}])),
     ?_assertEqual(?PROGRAM([(lists:last(Table))#{point := [<<"data">>]}]), Narrow([{<<"/data">>, rw}])),
     %% A mount below a narrowed path stays, read-only when that was asked.
     ?_assertEqual(?PROGRAM([#{point => [<<"data">>], provider => {grant, Provider, <<"t">>}, root => [<<"r">>], rights => ro},
                             #{point => [<<"data">>, <<"logs">>], provider => {grant, Provider, <<"l">>}, root => [], rights => ro}]),
                   files_of(erx_prog_handler_core:new(?PID, [], (files())#{
                       table := Table ++ [#{point => [<<"data">>, <<"logs">>], provider => {grant, Provider, <<"l">>},
                                            root => [], rights => rw}],
                       within := [{<<"/data">>, ro}]}))),
     ?_assertEqual({error, eacces}, Narrow([{<<"/bin">>, rw}])),
     ?_assertEqual({error, eacces}, Narrow([{<<"/data">>, rx}])),
     ?_assertEqual({error, einval}, Narrow([{<<"data">>, ro}])),
     ?_assertEqual({error, einval}, Narrow([{<<"/data/../etc">>, ro}])),
     ?_assertEqual({error, einval}, Narrow([{<<"/data">>, ro}, {<<"/data">>, ro}])),
     ?_assertEqual({error, enoent}, files_of(erx_prog_handler_core:new(?PID, [], (files())#{table := [], within := [{<<"/x">>, ro}]})))].

%% A display's facet in a program's table (docs/design-files.md, "Narrowing for a
%% program"): the core keeps its entry, and a bind of it, as any facet's, since
%% erx_facets:program_table/1 leaves it out at each resolution; so a narrowing to a
%% place on it is not refused.
display_facet_entries_pass_the_core_test_() ->
    Display = #{point => [<<"n">>, <<"display">>], provider => {facet, display}, root => [], rights => rw},
    Alias = Display#{point := [<<"mnt">>, <<"w">>], root := [<<"client">>]},
    Table = ?TABLE ++ [Display, Alias],
    Narrow = fun(Within) -> files_of(erx_prog_handler_core:new(?PID, [], (files())#{table := Table, within := Within})) end,
    [?_assertEqual(?PROGRAM(Table), Narrow(all)),
     ?_assertEqual(?PROGRAM([Alias#{point := [<<"mnt">>, <<"w">>, <<"w1">>], root := [<<"client">>, <<"w1">>]}]),
                   Narrow([{<<"/mnt/w/w1">>, rw}]))].

%% The names the export serves at /dev and /etc: a start whose table holds an
%% entry at or below one is refused, since the entry would hide the name or
%% put a mount beneath a file.
export_names_test_() ->
    Provider = {self(), 1},
    Bind = fun(Point) -> #{point => Point, provider => {grant, Provider, <<"t">>}, root => [], rights => rw} end,
    Start = fun(Entries, Within) ->
                    files_of(erx_prog_handler_core:new(?PID, [], (files())#{table := ?TABLE ++ Entries,
                                                                           within := Within}))
            end,
    [?_assertEqual({error, einval}, Start([Bind([<<"dev">>, <<"null">>])], all)),
     ?_assertEqual({error, einval}, Start([Bind([<<"dev">>, <<"tty">>, <<"x">>])], all)),
     ?_assertEqual({error, einval}, Start([Bind([<<"etc">>, <<"passwd">>])], all)),
     ?_assertEqual({error, einval}, Start([Bind([<<"etc">>, <<"group">>, <<"x">>])], all)),
     ?_assertEqual({error, einval}, Start([Bind([<<"dev">>, <<"tty">>, <<"x">>])], [{<<"/dev">>, ro}])),
     %% Beside the export's names, and at /dev or /etc itself, an entry stays.
     ?_assertEqual(?PROGRAM(?TABLE ++ [Bind([<<"etc">>, <<"app">>])]), Start([Bind([<<"etc">>, <<"app">>])], all)),
     ?_assertEqual(?PROGRAM(?TABLE ++ [Bind([<<"etc">>])]), Start([Bind([<<"etc">>])], all)),
     ?_assertEqual(?PROGRAM(?TABLE ++ [Bind([<<"dev">>, <<"draw">>])]), Start([Bind([<<"dev">>, <<"draw">>])], all)),
     ?_assertEqual(?PROGRAM(?TABLE ++ [Bind([<<"dev">>])]), Start([Bind([<<"dev">>])], all))].
%% A program's window (docs/design-files.md, "A program's window"): after the
%% holder entry and the descriptors, the window action; its /dev grant takes
%% the place of every entry at /dev; a window beside a buffer, an entry at or
%% below one of the window's names and a table with no room for /dev refuse.
window_test_() ->
    NewOn = fun(Entries, Fds, Display) ->
                    erx_prog_handler_core:new(?PID, Fds, (files())#{table := ?TABLE ++ Entries, window => Display})
            end,
    Provider = {self(), 1},
    Bind = fun(Point) -> #{point => Point, provider => {grant, Provider, <<"t">>}, root => [], rights => rw} end,
    Grant = list_to_pid("<0.4242.0>"),
    %% The entry takes its tree and rights from the grant's handle.
    Dev = #{point => [<<"dev">>], provider => {grant, {Grant, 1}, <<"dev-tree">>}, root => [<<"dev">>], rights => rw},
    New = fun(Entries, Fds) -> NewOn(Entries, Fds, display) end,
    Narrowed = fun(Within) ->
                       Table = ?TABLE ++ [Bind([<<"data">>]), Bind([<<"dev">>])],
                       erx_prog_handler_core:new(?PID, [], (files())#{table := Table, within => Within,
                                                                      window => display})
               end,
    {ok, C0, [holder]} = New([Bind([<<"data">>]), Bind([<<"dev">>]), Bind([<<"dev">>, <<"usb">>])], []),
    {C1, Window} = erx_prog_handler_core:step(C0, {holder, ok}),
    {C2, Start} = erx_prog_handler_core:step(C1, {windowed, {Grant, 1, <<"dev-tree">>, rw}}),
    {_, [{open, _, _, _, _, Table, _}]} =
        asked(run(C2, [started]), ?ASK(7, {file, lopen, cwd, <<"x">>, 0})),
    {_, Refused} = erx_prog_handler_core:step(C1, {refused, enodev}),
    Full = [Bind([integer_to_binary(N)]) || N <- lists:seq(2, ?ERX_NS_MOUNTS_MAX)],
    [?_assertEqual([{window, display}], Window),
     %% A display may be named none: it still gets its window.
     ?_assertMatch({_, [{window, none}]},
                   erx_prog_handler_core:step(element(2, NewOn([], [], none)), {holder, ok})),
     ?_assertEqual([{start, []}], Start),
     ?_assertEqual(?WINDOWED(?TABLE ++ [Bind([<<"data">>]), Bind([<<"dev">>, <<"usb">>]), Dev]), Table),
     ?_assertEqual([holder_drop, {answer, {error, enodev}}], Refused),
     ?_assertEqual({error, einval}, New([], [{3, {buffer, 1, 4096}}])),
     ?_assertEqual({error, einval}, New([Bind([<<"dev">>, <<"kbd">>, <<"x">>])], [])),
     ?_assertEqual({error, einval}, New([Bind([<<"dev">>, <<"clipboard">>])], [])),
     ?_assertMatch({ok, _, _}, erx_prog_handler_core:new(?PID, [], (files())#{table := ?TABLE ++ [Bind([<<"dev">>, <<"kbd">>, <<"x">>])]})),
     ?_assertEqual({error, einval}, New(Full, [])),
     ?_assertMatch({ok, _, _}, New(tl(Full) ++ [Bind([<<"dev">>])], [])),
     ?_assertEqual({error, einval}, erx_prog_handler_core:new(?PID, [], (files())#{window => "d"})),
     %% Rights only shrink: the window's /dev entry is rw and replaces the
     %% entries at /dev itself, so one that is read-only there, the starter's or
     %% left by a narrowing to /dev or to / read-only, refuses the start before
     %% anything is made. A table with no entry at /dev, as a session's is with
     %% its release slice read-only at / alone, leaves /dev to the export, which
     %% every program reaches, and starts; so does a narrowing away from /dev.
     ?_assertMatch({ok, _, [holder]}, New([], [])),
     ?_assertMatch({ok, _, [holder]}, New([Bind([<<"data">>])], [])),
     ?_assertMatch({ok, _, [holder]}, New([Bind([<<"dev">>])], [])),
     ?_assertEqual({error, eacces}, New([(Bind([<<"dev">>]))#{rights := ro}], [])),
     ?_assertEqual({error, eacces}, New([(Bind([<<"dev">>]))#{rights := rx}], [])),
     %% An entry that hides one of the window's names refuses with einval first.
     ?_assertEqual({error, einval}, New([(Bind([<<"dev">>]))#{rights := ro}, Bind([<<"dev">>, <<"kbd">>])], [])),
     ?_assertEqual({error, eacces}, Narrowed([{<<"/dev">>, ro}])),
     ?_assertEqual({error, eacces}, Narrowed([{<<"/">>, ro}])),
     ?_assertMatch({ok, _, [holder]}, Narrowed([{<<"/data">>, rw}])),
     ?_assertMatch({ok, _, [holder]}, Narrowed([{<<"/dev">>, rw}]))].

%% A window at the first open of /dev/draw (docs/design-programs.md, "The handler").
first_window_test_() ->
    Draw = ?ASK(7, {file, lopen, cwd, <<"/dev/draw">>, 2}),
    {C1, Asked} = asked(running(), Draw),
    Dev = #{point => [<<"dev">>], provider => {grant, {self(), 1}, <<"dev-tree">>}, root => [<<"dev">>], rights => rw},
    {C2, Opened} = erx_prog_handler_core:step(C1, {first_window, {ok, {self(), 1, <<"dev-tree">>, rw}}}),
    {C3, Refused} = erx_prog_handler_core:step(C1, {first_window, {error, enodev}}),
    Failed = run(C1, [{first_window, {failed, enomem}}]),
    Relayed = fun(C, Path) -> element(2, asked(sent(C), ?ASK(8, {file, lopen, cwd, Path, 0}))) end,
    Buffered = run(element(2, new(?PID, [{3, {buffer, 1, 4096}}])),
                   [{holder, ok}, {reserved, {mem, 1, 1, 0}}, started]),
    {ok, Named, _} = erx_prog_handler_core:new(?PID, [], (files())#{display => <<"hdmi">>}),
    OnDev = fun(Entry) ->
                    {ok, C, _} = erx_prog_handler_core:new(?PID, [], (files())#{table => ?TABLE ++ [Entry]}),
                    run(C, [{holder, ok}, started])
            end,
    %% A windowed parent's own /dev, as a child it forks holds it, read-only as a
    %% spawn narrowed to /dev read-only holds it.
    ParentDev = #{point => [<<"dev">>], provider => {grant, {self(), 1}, <<"export">>}, root => [<<"dev">>], rights => rw},
    %% The release slice narrowed to /dev read-only.
    ReleaseDev = #{point => [<<"dev">>], provider => release, root => [<<"dev">>], rights => ro},
    %% The device catalogue as root's session mounts it, a facet at /dev.
    DeviceDev = #{point => [<<"dev">>], provider => {facet, dev}, root => [], rights => rw},
    {Catalogued, [{first_window, none}]} = asked(OnDev(DeviceDev), Draw),
    {_, CatalogueOpened} = erx_prog_handler_core:step(Catalogued, {first_window, {ok, {self(), 1, <<"dev-tree">>, rw}}}),
    [?_assertEqual([{first_window, none}], Asked),
     %% The window's /dev stands at /dev: the image's table is replaced with it
     %% ("One resolver"), and the open goes there.
     ?_assertEqual([{table, ?TABLE ++ [Dev], own}, {open, 7, <<"/dev/draw">>, 2, none, ?WINDOWED(?TABLE ++ [Dev]), []}],
                   Opened),
     %% One window: a later open of /dev/draw meets the program's own tree.
     ?_assertEqual([{open, 8, <<"/dev/draw">>, 0, none, ?WINDOWED(?TABLE ++ [Dev]), []}],
                   Relayed(run(C2, [{file_opened, 7, {ok, d, file}}]), <<"/dev/draw">>)),
     %% A display refused before anything opened fails the open; a later open tries again.
     ?_assertEqual([?ANSWER(7, {error, enodev})], Refused),
     ?_assertEqual(running, erx_prog_handler_core:phase(C3)),
     ?_assertEqual([{first_window, none}], Relayed(C3, <<"/dev/draw">>)),
     %% A failure once the opening began ends the handler, and answers nothing.
     ?_assertEqual({ended, {shutdown, {window, enomem}}}, erx_prog_handler_core:phase(Failed)),
     %% Other window names, a relative path, a path with .., go to the shared /dev.
     ?_assertEqual([{open, 8, <<"/dev/ctl">>, 0, none, ?PROGRAM(?TABLE), []}], Relayed(running(), <<"/dev/ctl">>)),
     ?_assertEqual([{open, 8, <<"/dev/kbd">>, 0, none, ?PROGRAM(?TABLE), []}], Relayed(running(), <<"/dev/kbd">>)),
     ?_assertEqual([{first_window, none}], Relayed(running(), <<"//dev/./draw">>)),
     %% An open the window's /dev would refuse opens no window.
     ?_assertMatch([{open, 8, <<"/dev/draw/">>, _, _, _, _}], Relayed(running(), <<"/dev/draw/">>)),
     ?_assertMatch([{open, 8, <<"/dev/draw/.">>, _, _, _, _}], Relayed(running(), <<"/dev/draw/.">>)),
     ?_assertMatch([{open, 8, <<"/dev/draw">>, _, _, _, _}],
                   element(2, asked(running(),
                                         ?ASK(8, {file, lopen, cwd, <<"/dev/draw">>, ?ERX_P9_O_DIRECTORY})))),
     ?_assertMatch([{open, 8, <<"../dev/draw">>, _, _, _, _}], Relayed(running(), <<"../dev/draw">>)),
     ?_assertMatch([{open, 8, <<"dev/draw">>, _, _, _, _}], Relayed(running(), <<"dev/draw">>)),
     %% A program with a buffer gets no window.
     ?_assertMatch([{open, 8, <<"/dev/draw">>, _, _, _, _}], Relayed(Buffered, <<"/dev/draw">>)),
     %% The display variable is handed on.
     ?_assertEqual([{first_window, <<"hdmi">>}], Relayed(run(Named, [{holder, ok}, started]), <<"/dev/draw">>)),
     %% A facet the session mounts at /dev gives /dev/draw up to the window: the
     %% window's /dev takes its place, and a read-only one refuses the open.
     ?_assertEqual([{table, ?TABLE ++ [Dev], own}, {open, 7, <<"/dev/draw">>, 2, none, ?WINDOWED(?TABLE ++ [Dev]), []}],
                   CatalogueOpened),
     ?_assertEqual([?ANSWER(8, {error, eacces})], Relayed(OnDev(DeviceDev#{rights := ro}), <<"/dev/draw">>)),
     %% Any other entry at /dev takes /dev/draw, whatever its rights, so the open
     %% goes to that entry's draw and opens no window.
     ?_assertEqual([{open, 8, <<"/dev/draw">>, 0, none, ?PROGRAM(?TABLE ++ [ParentDev]), []}],
                   Relayed(OnDev(ParentDev), <<"/dev/draw">>)),
     ?_assertEqual([{open, 8, <<"/dev/draw">>, 0, none, ?PROGRAM(?TABLE ++ [ParentDev#{rights := ro}]), []}],
                   Relayed(OnDev(ParentDev#{rights := ro}), <<"/dev/draw">>)),
     ?_assertEqual([{open, 8, <<"/dev/draw">>, 0, none, ?PROGRAM(?TABLE ++ [ReleaseDev]), []}],
                   Relayed(OnDev(ReleaseDev), <<"/dev/draw">>)),
     %% A table the window start refuses, here with an entry at one of the
     %% window's names, refuses the open.
     ?_assertEqual([?ANSWER(8, {error, einval})],
                   Relayed(OnDev(DeviceDev#{point := [<<"dev">>, <<"kbd">>]}), <<"/dev/draw">>))].

%% Where the export and a grant meet (docs/design-files.md, "Narrowing for a
%% program"): joined/3 joins a program's table with the session's export, Export,
%% at each resolution. With no entry at exactly /dev or /etc, the place is the
%% export's; with a grant there, the export's names stand before it and every
%% other name, draw among them, reaches the grant; /etc's entries are read-only
%% whatever the grant's rights. A program's own /dev joins no
%% /dev but keeps the export's /etc, a table narrowed away from / keeps both, and
%% a domain with no export joins nothing.
joined_test_() ->
    Export = list_to_pid("<0.4343.0>"),
    Handle = {Export, 1, <<"export">>, rw},
    On = fun(Point) -> #{point => Point, provider => {grant, {Export, 1}, <<"export">>}, root => Point, rights => rw} end,
    Dev = On([<<"dev">>]),
    Etc = (On([<<"etc">>]))#{rights := ro},
    Devices = [<<"null">>, <<"tty">>, <<"urandom">>, <<"zero">>],
    %% The device service's tree as an administrator's session mounts it.
    DeviceDev = #{point => [<<"dev">>], provider => {facet, dev}, root => [], rights => ro},
    Below = #{point => [<<"dev">>, <<"usb">>], provider => {facet, usb}, root => [], rights => rw},
    %% The start service's etc tree as a session holding its grant mounts it,
    %% narrowed read-only, and an entry below /etc beside the export's names.
    StartEtc = #{point => [<<"etc">>], provider => {facet, start}, root => [<<"etc">>], rights => ro},
    EtcApp = #{point => [<<"etc">>, <<"app">>], provider => {facet, app}, root => [], rights => rw},
    %% A table narrowed to /tmp alone, with no entry at its root.
    Tmp = #{point => [<<"tmp">>], provider => {grant, {self(), 1}, <<"t">>}, root => [], rights => rw},
    Joined = ?TABLE ++ [DeviceDev, StartEtc] ++ [On([<<"dev">>, Name]) || Name <- Devices]
        ++ [(On([<<"etc">>, Name]))#{rights := ro} || Name <- [<<"group">>, <<"passwd">>]],
    Reached = fun(Path, Table) ->
                      Walk = fun(_Entry, Walked) -> {[directory || _ <- Walked], ok} end,
                      {target, Entry, Walked, _} =
                          erx_path:resolve(Path, lookup, #{follow => true, willbedir => false}, Table, [],
                                           #{walk => Walk, read_link => Walk}),
                      {maps:get(provider, Entry), maps:get(rights, Entry), Walked}
              end,
    Export1 = {grant, {Export, 1}, <<"export">>},
    [%% With no entry at /dev or /etc, each is the export's, below the release
     %% slice's root and beside an entry below it.
     ?_assertEqual(?TABLE ++ [Dev, Etc], erx_prog_handler_core:joined(?TABLE, shared, ?DEV(Handle))),
     ?_assertEqual(?TABLE ++ [Below, Dev, Etc], erx_prog_handler_core:joined(?TABLE ++ [Below], shared, ?DEV(Handle))),
     ?_assertEqual(?TABLE ++ [EtcApp, Dev, Etc], erx_prog_handler_core:joined(?TABLE ++ [EtcApp], shared, ?DEV(Handle))),
     ?_assertEqual({Export1, ro, [<<"etc">>, <<"passwd">>]},
                   Reached(<<"/etc/passwd">>, erx_prog_handler_core:joined(?TABLE ++ [EtcApp], shared, ?DEV(Handle)))),
     ?_assertEqual({{facet, app}, rw, [<<"x">>]},
                   Reached(<<"/etc/app/x">>, erx_prog_handler_core:joined(?TABLE ++ [EtcApp], shared, ?DEV(Handle)))),
     %% A grant at /dev or /etc is joined: the export's names stand before it.
     ?_assertEqual(Joined, erx_prog_handler_core:joined(?TABLE ++ [DeviceDev, StartEtc], shared, ?DEV(Handle))),
     [?_assertEqual({Export1, rw, [<<"dev">>, Name]}, Reached(<<"/dev/", Name/binary>>, Joined))
      || Name <- Devices],
     [?_assertEqual({Export1, ro, [<<"etc">>, Name]}, Reached(<<"/etc/", Name/binary>>, Joined))
      || Name <- [<<"group">>, <<"passwd">>]],
     ?_assertEqual({{facet, dev}, ro, [<<"virtio0">>, <<"status">>]}, Reached(<<"/dev/virtio0/status">>, Joined)),
     ?_assertEqual({{facet, dev}, ro, [<<"draw">>]}, Reached(<<"/dev/draw">>, Joined)),
     %% Every other name of /etc reaches the grant, within its root and rights.
     ?_assertEqual({{facet, start}, ro, [<<"etc">>, <<"start.conf">>]}, Reached(<<"/etc/start.conf">>, Joined)),
     %% A listing shows the grant's names and the export's, each once.
     ?_assertEqual([<<"virtio0">>, <<"null">>, <<"tty">>, <<"urandom">>, <<"zero">>],
                   erx_path:listing({target, DeviceDev, [], none}, [<<"virtio0">>, <<"null">>], Joined)),
     ?_assertEqual([<<"start.conf">>, <<"group">>, <<"passwd">>],
                   erx_path:listing({target, StartEtc, [<<"etc">>], none}, [<<"start.conf">>], Joined)),
     %% A program's own /dev joins no /dev, and its /etc is the export's.
     ?_assertEqual(?TABLE ++ [DeviceDev, Etc], erx_prog_handler_core:joined(?TABLE ++ [DeviceDev], own, ?DEV(Handle))),
     %% A table narrowed away from / keeps the export's /dev and /etc.
     ?_assertEqual([Tmp, Dev, Etc], erx_prog_handler_core:joined([Tmp], shared, ?DEV(Handle))),
     ?_assertEqual({Export1, ro, [<<"etc">>, <<"group">>]},
                   Reached(<<"/etc/group">>, erx_prog_handler_core:joined([Tmp], shared, ?DEV(Handle)))),
     %% A domain with no export joins nothing.
     ?_assertEqual(?TABLE, erx_prog_handler_core:joined(?TABLE, shared, ?DEV(none))),
     ?_assertEqual(?TABLE, erx_prog_handler_core:joined(?TABLE, own, ?DEV(none))),
     %% The join adds at most ns_join_max entries, here with an entry at /, /dev and
     %% /etc and both grants, so a narrowed table of ns_mounts_max entries still starts.
     ?_assert(length(erx_prog_handler_core:joined(?TABLE ++ [DeviceDev, StartEtc], shared,
                                                  #{dev => Handle, bin => Handle}))
              - length(?TABLE ++ [DeviceDev, StartEtc]) =< ?ERX_NS_JOIN_MAX)].

%% The session's rx grant stands at /bin, rooted at the export's bin, whatever the
%% program's /dev, where the table reaches /bin from its root and has no entry at
%% exactly /bin: a table narrowed without /bin gets none (docs/design-shell.md,
%% "Starting programs"); a spawn's path
%% resolved through it names [bin, Name] beneath the rx grant, which bin_image/2 tells
%% apart as a command or a program (docs/design-programs.md, "What a program can start").
bin_joined_test_() ->
    Export = list_to_pid("<0.4344.0>"),
    Rx = {Export, 1, <<"export">>, rx},
    Bin = #{point => [<<"bin">>], provider => {grant, {Export, 1}, <<"export">>}, root => [<<"bin">>], rights => rx},
    Own = #{point => [<<"bin">>], provider => {facet, apps}, root => [], rights => rx},
    Tmp = #{point => [<<"tmp">>], provider => {grant, {self(), 1}, <<"t">>}, root => [], rights => rw},
    Walk = fun(_Entry, Names) -> {[directory || _ <- tl(Names)] ++ [other], ok} end,
    Info = fun(_Entry, _Names) -> #file_info{type = regular, mode = 8#100555} end,
    Callbacks = #{walk => Walk, info => Info},
    Spawned = fun(Path) ->
                      {ok, #{provider := Provider}, Names} =
                          erx_prog_handler_core:resolve_image(Path, erx_prog_handler_core:joined(?TABLE, own, ?EXPORT(none, Rx)),
                                                              Callbacks),
                      {Names, erx_session_export:bin_image(Provider, Names)}
              end,
    {setup,
     fun() -> persistent_term:put({erx_session_export, bin}, {Rx, [<<"ls">>]}) end,
     fun(_) -> persistent_term:erase({erx_session_export, bin}) end,
     [?_assertEqual(?TABLE ++ [Bin], erx_prog_handler_core:joined(?TABLE, own, ?EXPORT(none, Rx))),
      ?_assertEqual(?TABLE ++ [Bin], erx_prog_handler_core:joined(?TABLE, shared, ?EXPORT(none, Rx))),
      ?_assertEqual(?TABLE ++ [Own], erx_prog_handler_core:joined(?TABLE ++ [Own], own, ?EXPORT(none, Rx))),
      ?_assertEqual([Tmp], erx_prog_handler_core:joined([Tmp], own, ?EXPORT(none, Rx))),
      ?_assertEqual({[<<"bin">>, <<"spawnio">>], {program, <<"spawnio">>}}, Spawned(<<"/bin/spawnio">>)),
      ?_assertEqual({[<<"bin">>, <<"ls">>], {command, <<"ls">>}}, Spawned(<<"/bin/ls">>)),
      ?_assertEqual(erx_session_export:bin_grant(), Rx)]}.

%% A grant the session mounts at /dev is one of the entries a window's /dev replaces
%% (docs/design-files.md, "A program's window", step 4), so a read-only one refuses a
%% windowed start, and a writable one is replaced by the window's own /dev.
a_grant_at_dev_caps_a_window_test_() ->
    DeviceDev = #{point => [<<"dev">>], provider => {facet, dev}, root => [], rights => rw},
    Window = {self(), 1, <<"export">>, rw},
    New = fun(Entry) -> erx_prog_handler_core:new(?PID, [], (files())#{table := ?TABLE ++ [Entry], window => display}) end,
    {ok, Writable, [holder]} = New(DeviceDev),
    {_, [{open, _, _, _, _, Table, _}]} =
        asked(run(Writable, [{holder, ok}, {windowed, Window}, started]),
        ?ASK(7, {file, lopen, cwd, <<"x">>, 0})),
    Own = #{point => [<<"dev">>], provider => {grant, {self(), 1}, <<"export">>}, root => [<<"dev">>], rights => rw},
    [?_assertEqual({error, eacces}, New(DeviceDev#{rights := ro})),
     ?_assertEqual(?WINDOWED(?TABLE ++ [Own]), Table)].

%% A windowed program's child shares its parent's window (docs/design-files.md,
%% "A program's children"): it starts on the parent's table, whose /dev is the
%% window's own tree, and its open of /dev/draw goes there and opens no window
%% of its own, even started from root's session, whose /dev is a facet.
a_windowed_programs_child_shares_its_window_test() ->
    DeviceDev = #{point => [<<"dev">>], provider => {facet, dev}, root => [], rights => rw},
    {ok, Parent0, [holder]} =
        erx_prog_handler_core:new(?PID, [], (files())#{table := ?TABLE ++ [DeviceDev], window => display, spawn => true}),
    Parent = run(Parent0, [{holder, ok}, {windowed, {self(), 1, <<"export">>, rw}}, started]),
    {C1, [reserve_child]} = resolved(Parent, {program, <<"cat">>}),
    {_, [{start_child, _, _, #{table := Table}}]} =
        erx_prog_handler_core:step(C1, {child_reserved, {ok, handler(1), ?CHILD, make_ref()}}),
    {ok, Child0, [holder]} = erx_prog_handler_core:new(?CHILD, [], (files())#{table := Table}),
    Child = run(Child0, [{holder, ok}, started]),
    ?assertEqual([{open, 7, <<"/dev/draw">>, 2, none, ?PROGRAM(Table), []}],
                 element(2, asked(Child, ?ASK(7, {file, lopen, cwd, <<"/dev/draw">>, 2})))).

display_test_() ->
    [?_assertEqual({ok, display}, erx_prog_handler_core:display(none, [display])),
     ?_assertEqual({error, enodev}, erx_prog_handler_core:display(none, [])),
     ?_assertEqual({error, enodev}, erx_prog_handler_core:display(none, [display, hdmi])),
     ?_assertEqual({ok, hdmi}, erx_prog_handler_core:display(<<"hdmi">>, [display, hdmi])),
     ?_assertEqual({error, enodev}, erx_prog_handler_core:display(<<"nosuch_display_name">>, [display]))].

probe_test_() ->
    [?_assertMatch({_, [?ANSWER(5, ok)]}, asked(running(), ?ASK(5, {probe, ?PID}))),
     ?_assertMatch({_, [?ANSWER(5, {error, esrch})]},
                   asked(running(), ?ASK(5, {probe, ?PID + 1})))].

replies_name_the_slot_of_their_request_test_() ->
    [?_assertMatch({_, [?ANSWER(Slot, ok)]}, asked(running(), ?ASK(Slot, {probe, ?PID})))
     || Slot <- lists:seq(0, 15)].

%% A pipe: the request asks the pipe server with the program's flags, the
%% read end's hand-off is installed, then the write end's, and the reply
%% names the values the installs gave.
-define(READ_HAND, {pipe_hand, 1, {pipe, read, {9, 1}, #{rix => 0, lock => {hand, 1}, wends => 1,
                                                      writers => [{1, {hand, 2}, {hand, 3}, 65536, {open, {hand, 4}}}],
                                                      readers => []}}}).
-define(WRITE_HAND, {pipe_hand, 2, {pipe, write, {9, 2}, #{wend => 1, ring => {hand, 1}, rpage => {hand, 2},
                                                        size => 65536, readers => [{0, {hand, 3}}]}}}).
-define(READ, {pipe, read, {9, 1}, #{rix => 0, lock => 101, wends => 1, writers => [{1, 102, 103, 65536, {open, 104}}],
                                     readers => []}}).
-define(WRITE, {pipe, write, {9, 2}, #{wend => 1, ring => 105, rpage => 106, size => 65536, readers => [{0, 107}]}}).

pipe_asks_the_pipe_server_with_the_programs_flags_test_() ->
    [?_assertMatch({_, [{make_pipe, Flags}]}, asked(running(), ?ASK(4, {pipe, Flags})))
     || Flags <- [[], [cloexec], [nonblock], [cloexec, nonblock]]].

pipe_installs_both_ends_then_replies_test() ->
    {C1, [{make_pipe, []}]} = asked(running(), ?ASK(4, {pipe, []})),
    {C2, Install1} = erx_prog_handler_core:step(C1, {pipe_made, {ok, ?READ_HAND, ?WRITE_HAND}}),
    {C3, Install2} = erx_prog_handler_core:step(C2, {end_installed, ?READ}),
    {_, Reply} = erx_prog_handler_core:step(C3, {end_installed, ?WRITE}),
    ?assertEqual([{install_end, ?READ_HAND}], Install1),
    ?assertEqual([{install_end, ?WRITE_HAND}], Install2),
    ?assertEqual([{send, {erx_prog, 1, 4, {ok, ?READ, ?WRITE}}}], Reply).

pipe_server_refusal_is_the_reply_test_() ->
    {C1, _} = asked(running(), ?ASK(4, {pipe, [cloexec]})),
    [?_assertMatch({_, [?ANSWER(4, {error, Errno})]}, erx_prog_handler_core:step(C1, {pipe_made, {error, Given}}))
     || {Given, Errno} <- [{enfile, enfile}, {enomem, enomem}, {eio, eio}, {ebadf, enomem}, {emfile, enomem}]].

%% An install the driver refuses undoes the whole pipe: the hand-off not yet
%% installed goes back, and the pipe server closes both ends, an installed
%% one's too, so nothing of the pipe holds the session's quota.
pipe_install_refused_first_closes_both_ends_test() ->
    C1 = run(running(), [?ASK(4, {pipe, []}), {pipe_made, {ok, ?READ_HAND, ?WRITE_HAND}}]),
    ?assertMatch({_, [{hand_drop, 1}, {hand_drop, 2}, {forward, {closed, {program, ?PID}, 9, 1}},
                      {forward, {closed, {program, ?PID}, 9, 2}}, ?ANSWER(4, {error, enomem})]},
                 erx_prog_handler_core:step(C1, {end_refused, einval})).

pipe_install_refused_second_closes_both_ends_test() ->
    C2 = run(running(), [?ASK(4, {pipe, []}), {pipe_made, {ok, ?READ_HAND, ?WRITE_HAND}}, {end_installed, ?READ}]),
    ?assertMatch({_, [{hand_drop, 2}, {forward, {closed, {program, ?PID}, 9, 1}},
                      {forward, {closed, {program, ?PID}, 9, 2}}, ?ANSWER(4, {error, enomem})]},
                 erx_prog_handler_core:step(C2, {end_refused, elimit})).

%% A reply queues behind the frame out, each on its own request's slot.
replies_queue_behind_the_frame_out_test() ->
    {C1, [{send, _}]} = erx_prog_handler_core:step(running(), {report, {pipe_lost, 9, 1}}),
    {C2, []} = asked(C1, ?ASK(7, {probe, ?PID + 1})),
    {C3, []} = asked(C2, ?ASK(2, {probe, ?PID})),
    {C4, [?ANSWER(7, {error, esrch})]} = erx_prog_handler_core:step(C3, {sent, ok}),
    ?assertMatch({_, [?ANSWER(2, ok)]}, erx_prog_handler_core:step(C4, {sent, ok})).

%% A frame the program's grammar refuses stops the program, as the driver
%% stops one for a malformed record, and the handler goes on.
refused_frames_stop_the_program_test_() ->
    [?_assertMatch({_, [{end_program, ?REFUSED}]}, erx_prog_handler_core:step(running(), {frame, Frame}))
     || Frame <- [{erx_prog, 1, 0, anything}, {erx_prog, 1, 0, {kill, ?PID, 0}},
                  {erx_prog, 1, 0, {kill, 1, sigterm}}, {erx_prog, 1, 16, {probe, ?PID}},
                  {erx_prog, 2, 0, {probe, ?PID}}, {erx_prog, 1, 0, {probe, ?PID, extra}},
                  {erx_prog, 1, {closed, 9}}, {erx_start, 1, #{}}, <<"bytes">>, [], self()]].

refused_frames_after_a_stop_ask_nothing_more_test() ->
    {C1, [{end_program, ?REFUSED}]} = erx_prog_handler_core:step(running(), {frame, {erx_prog, 1, 0, nope}}),
    ?assertMatch({_, []}, erx_prog_handler_core:step(C1, {frame, {erx_prog, 1, 0, nope}})),
    ?assertMatch({_, []}, erx_prog_handler_core:step(C1, stop)).

stop_once_then_exit_test() ->
    {C1, [{end_program, 265}]} = erx_prog_handler_core:step(running(), stop),
    {C2, []} = erx_prog_handler_core:step(C1, stop),
    {C3, []} = erx_prog_handler_core:step(C2, {exit_status, 265}),
    ?assertEqual({ended, {shutdown, {program_exit, {signaled, sigkill}}}}, erx_prog_handler_core:phase(C3)),
    ?assertEqual({C3, []}, erx_prog_handler_core:step(C3, {report, {pipe_lost, 9, 1}})).

%% A program that exited before the stop reached it keeps its own status.
a_stop_behind_an_exit_keeps_its_status_test() ->
    {C1, [{end_program, 265}]} = erx_prog_handler_core:step(running(), stop),
    {C2, []} = erx_prog_handler_core:step(C1, {exit_status, 3}),
    ?assertEqual({ended, {shutdown, {program_exit, {exited, 3}}}}, erx_prog_handler_core:phase(C2)).

a_port_closed_without_a_status_is_lost_test() ->
    {C1, []} = erx_prog_handler_core:step(running(), port_closed),
    ?assertEqual({ended, program_lost}, erx_prog_handler_core:phase(C1)).

refused_send_stops_the_program_test() ->
    {C1, [{send, _}]} = erx_prog_handler_core:step(running(), {report, {pipe_lost, 9, 1}}),
    {C2, []} = erx_prog_handler_core:step(C1, {report, {pipe_lost, 9, 2}}),
    {C3, Actions} = erx_prog_handler_core:step(C2, {sent, {error, enomem}}),
    ?assertEqual([{end_program, 265}], Actions),
    %% Nothing queued behind the lost frame reaches the program.
    ?assertEqual({C3, []}, erx_prog_handler_core:step(C3, room)),
    %% Nor does a report that arrives after it, while the stop takes effect.
    ?assertMatch({_, []}, erx_prog_handler_core:step(C3, {report, {pipe_lost, 9, 3}})).

%% Every sequence of up to DEPTH running-phase events, the driver's answers
%% included wherever they may come, an open, its answer, a read of the
%% first open and the read's two answers, and a pipe's request.
-define(DEPTH, 6).

exhaustive_running_walk_test_() ->
    {timeout, 300, fun exhaustive_running_walk/0}.

exhaustive_running_walk() ->
    Count = walk(running(), #{out => none, queued => [], sent => [], next => 1, ended => false,
                              pending => #{}, opens => []}, ?DEPTH, 0),
    ?assert(Count > 10000).

walk(_C, _M, 0, Count) ->
    Count + 1;
walk(C, M, Depth, Count) ->
    lists:foldl(fun(Event, Acc) ->
                        {C1, Actions} = walk_step(C, Event),
                        M1 = check(Event, Actions, M),
                        walk(C1, M1, Depth - 1, Acc)
                end, Count + 1, events(M)).

%% The reports are numbered so the order they reach the program can be
%% checked; a probe of the program itself and a pipe's request queue their
%% replies among them.
events(#{next := N}) ->
    [{report, {pipe_lost, 9, N}}, {sent, ok}, {sent, busy}, room, stop, {exit_status, 0},
     {frame, {erx_prog, 1, {closed, 9, 1}}}, ?ASK(N rem 16, {probe, ?PID}),
     ?ASK(14, {file, lopen, cwd, <<"x">>, 0}), {file_opened, 14, {ok, desc, file}}, ?ASK(13, {file, read, 0, 4, 0}),
     {file_done, 13, {ok, <<"ab">>}}, {file_copied, 13, ok}
     | [{pipe_request, N rem 16, Outcome} || Outcome <- [installed, read_refused, write_refused, enfile]]].

%% The files of the model: an open waits on slot 14 and becomes the lowest
%% free open; a read of open 0 on slot 13 is ebadf until it exists, then
%% waits, is copied, and answers the copied count.
file_model(?ASK(14, {file, lopen, _, _, _}), #{pending := P} = M) ->
    M#{pending := P#{14 => open}};
file_model({file_opened, 14, {ok, _, _}}, #{pending := #{14 := open} = P, opens := Opens} = M) ->
    Open = hd([N || N <- lists:seq(0, 1023), not lists:member(N, Opens)]),
    M#{pending := maps:remove(14, P), opens := [Open | Opens],
       queued := maps:get(queued, M) ++ [{erx_prog, 1, 14, {ok, Open}}]};
file_model(?ASK(13, {file, read, 0, _, _}), #{pending := P, opens := Opens} = M) ->
    case lists:member(0, Opens) of
        true -> M#{pending := P#{13 => read}};
        false -> M#{queued := maps:get(queued, M) ++ [{erx_prog, 1, 13, {error, ebadf}}]}
    end;
file_model({file_done, 13, _}, #{pending := #{13 := read} = P} = M) ->
    M#{pending := P#{13 := copied}};
file_model({file_copied, 13, ok}, #{pending := #{13 := copied} = P} = M) ->
    M#{pending := maps:remove(13, P), queued := maps:get(queued, M) ++ [{erx_prog, 1, 13, {ok, 2}}]};
file_model(_Event, M) ->
    M.

%% A pipe's request is one event of the walk together with the effect
%% layer's answers to it, which come within the steps of that event: the
%% pipe made and both ends installed, made and the read end's install
%% refused, made and the write end's install refused, or refused by the
%% session's quota.
walk_step(C, {pipe_request, Slot, Outcome}) ->
    lists:foldl(fun(Event, {Ci, Actions}) ->
                        {Cj, More} = erx_prog_handler_core:step(Ci, Event),
                        {Cj, Actions ++ More}
                end, {C, []}, [?ASK(Slot, {pipe, []}) | pipe_answers(Outcome)]);
%% A read of the working directory is answered within its event, as the effect side does.
walk_step(C, Event) ->
    asked(C, Event).

pipe_answers(installed) -> [{pipe_made, {ok, ?READ_HAND, ?WRITE_HAND}}, {end_installed, ?READ}, {end_installed, ?WRITE}];
pipe_answers(read_refused) -> [{pipe_made, {ok, ?READ_HAND, ?WRITE_HAND}}, {end_refused, einval}];
pipe_answers(write_refused) -> [{pipe_made, {ok, ?READ_HAND, ?WRITE_HAND}}, {end_installed, ?READ}, {end_refused, elimit}];
pipe_answers(enfile) -> [{pipe_made, {error, enfile}}].

%% What a pipe's request does besides its reply, and the reply it queues. A
%% refusal drops the hand-offs not installed, numbered 1 and 2 in ?READ_HAND
%% and ?WRITE_HAND, and closes both ends, {9, 1} and {9, 2}.
pipe_effects(installed) -> [{make_pipe, []}, {install_end, ?READ_HAND}, {install_end, ?WRITE_HAND}];
pipe_effects(read_refused) ->
    [{make_pipe, []}, {install_end, ?READ_HAND}, {hand_drop, 1}, {hand_drop, 2},
     {forward, {closed, {program, ?PID}, 9, 1}}, {forward, {closed, {program, ?PID}, 9, 2}}];
pipe_effects(write_refused) ->
    [{make_pipe, []}, {install_end, ?READ_HAND}, {install_end, ?WRITE_HAND}, {hand_drop, 2},
     {forward, {closed, {program, ?PID}, 9, 1}}, {forward, {closed, {program, ?PID}, 9, 2}}];
pipe_effects(enfile) -> [{make_pipe, []}].

pipe_reply(installed) -> {ok, ?READ, ?WRITE};
pipe_reply(read_refused) -> {error, enomem};
pipe_reply(write_refused) -> {error, enomem};
pipe_reply(enfile) -> {error, enfile}.

%% The model: each report and each reply is queued; a send takes the oldest
%% unsent; at most one send is out; after the end nothing happens.
check(_Event, Actions, #{ended := true} = M) ->
    ?assertEqual([], Actions),
    M;
check(Event, Actions, M0) ->
    M1 = case {Event, maps:get(out, M0)} of
             {{report, {pipe_lost, _, N} = Report}, _} ->
                 M0#{queued := maps:get(queued, M0) ++ [{erx_prog, 1, Report}], next := N + 1};
             {?ASK(Slot, {probe, _}), _} -> M0#{queued := maps:get(queued, M0) ++ [{erx_prog, 1, Slot, ok}]};
             {?ASK(_, {file, _, _, _}), _} -> file_model(Event, M0);
             {?ASK(_, {file, _, _, _, _}), _} -> file_model(Event, M0);
             {{file_opened, _, _}, _} -> file_model(Event, M0);
             {{file_done, _, _}, _} -> file_model(Event, M0);
             {{file_copied, _, _}, _} -> file_model(Event, M0);
             {{pipe_request, Slot, Outcome}, _} ->
                 ?assertEqual(pipe_effects(Outcome), [Action || Action <- Actions, element(1, Action) =/= send]),
                 M0#{queued := maps:get(queued, M0) ++ [{erx_prog, 1, Slot, pipe_reply(Outcome)}]};
             {{sent, ok}, sending} ->
                 [_ | Rest] = maps:get(queued, M0),
                 M0#{out := none, queued := Rest};
             %% busy keeps the head owed; room lets the same head go again.
             {{sent, busy}, sending} -> M0#{out := owed};
             {room, owed} -> M0#{out := none};
             {{exit_status, _}, _} -> M0#{ended := true};
             _ -> M0
         end,
    lists:foldl(fun({send, Frame}, M) ->
                        ?assertEqual(none, maps:get(out, M)),
                        [Oldest | _] = maps:get(queued, M),
                        ?assertEqual(Oldest, Frame),
                        M#{out := sending, sent := maps:get(sent, M) ++ [Frame]};
                   (_, M) ->
                        M
                end, M1, Actions).

%% Resolve, step 4 of "Starting a program", for an executable file, over the reader's
%% compact fixture image (erx_erofs_tests) mounted at /app: a/b/c/leaf is a file,
%% to-small a link to the file small, to-b a link to the directory /a/b.
resolve_test_() ->
    {setup, fun mounted/0,
     fun(Fs) ->
             Rx = [#{point => [<<"app">>], provider => {erofs, Fs}, root => [], rights => rx}],
             Ro = [#{point => [<<"app">>], provider => {erofs, Fs}, root => [], rights => ro}],
             [{"an rx entry resolves to its file",
               ?_assertEqual({ok, hd(Rx), [<<"a">>, <<"b">>, <<"c">>, <<"leaf">>]},
                             resolve(<<"/app/a/b/c/leaf">>, Rx))},
              {"an ro entry is eacces", ?_assertEqual({error, eacces}, resolve(<<"/app/a/b/c/leaf">>, Ro))},
              {"an unknown path is enoent", ?_assertEqual({error, enoent}, resolve(<<"/app/nope">>, Rx))},
              {"a path no entry holds is enoent", ?_assertEqual({error, enoent}, resolve(<<"/bin/sh">>, Rx))},
              {"a directory is eacces", ?_assertEqual({error, eacces}, resolve(<<"/app/a/b">>, Rx))},
              {"an entry's top is eacces", ?_assertEqual({error, eacces}, resolve(<<"/app">>, Rx))},
              {"a last link is never followed", ?_assertEqual({error, eacces}, resolve(<<"/app/to-small">>, Rx))},
              {"a last link after a dot-dot is never followed",
               ?_assertEqual({error, eacces}, resolve(<<"/app/a/b/../../to-small">>, Rx))},
              {"a link on the way is never followed",
               ?_assertEqual({error, eacces}, resolve(<<"/app/to-b/c/leaf">>, Rx))},
              {"a file without an execute bit is eacces through rx",
               ?_assertEqual({error, eacces}, resolve(<<"/app/a/b/c/leaf">>, Rx, 8#644))},
              {"any one execute bit is enough",
               [?_assertMatch({ok, _, _}, resolve(<<"/app/a/b/c/leaf">>, Rx, Mode)) || Mode <- [8#100, 8#010, 8#001]]},
              {"a mode the server does not give allows no execution",
               ?_assertEqual({error, eacces}, resolve(<<"/app/a/b/c/leaf">>, Rx, undefined))},
              {"an ro entry is eacces whatever the mode",
               ?_assertEqual({error, eacces}, resolve(<<"/app/a/b/c/leaf">>, Ro, 8#755))},
              {"an ro entry whose attributes cannot be read gives that error, as access(2) does",
               ?_assertEqual({error, eio}, erx_prog_handler_core:resolve_image(
                                             <<"/app/a/b/c/leaf">>, Ro,
                                             #{walk => fun erofs_walk/2,
                                               info => fun(_Entry, _Names) -> {error, eio} end}))},
              {"a file whose attributes cannot be read gives that error",
               ?_assertEqual({error, eio}, erx_prog_handler_core:resolve_image(
                                             <<"/app/a/b/c/leaf">>, Rx,
                                             #{walk => fun erofs_walk/2,
                                               info => fun(_Entry, _Names) -> {error, eio} end}))}]
     end}.

%% A start whose image is an absolute path resolves it first, through the starter's
%% table, before it reserves anything, so a refusal there has nothing to undo; one that
%% resolves is enotsup, since the filler that opens it is not built. A release image
%% starts as before.
start_resolves_an_absolute_image_test_() ->
    Files = (files())#{image => <<"/app/bin/x">>},
    {ok, C0, Actions} = erx_prog_handler_core:new(?PID, [{0, {pipe, r}}], Files),
    Entry = hd(?TABLE),
    Narrowing = Files#{within => [{<<"/data">>, ro}]},
    [?_assertEqual([{resolve, erx_facets:program(?TABLE), <<"/app/bin/x">>}], Actions),
     %% The starter's own table, not the program's narrowed one.
     ?_assertEqual([{resolve, erx_facets:program(?TABLE), <<"/app/bin/x">>}],
                   element(3, erx_prog_handler_core:new(?PID, [], Narrowing))),
     ?_assertMatch({ok, _, [holder]}, erx_prog_handler_core:new(?PID, [], (files())#{image => <<"bin/x">>})),
     [?_assertEqual([{answer, {error, Errno}}], element(2, erx_prog_handler_core:step(C0, {resolved, {error, Errno}})))
      || Errno <- [enoent, eacces]],
     ?_assertEqual([{answer, {error, enotsup}}],
                   element(2, erx_prog_handler_core:step(C0, {resolved, {ok, Entry, [<<"bin">>, <<"x">>]}}))),
     ?_assertEqual({ended, normal},
                   erx_prog_handler_core:phase(run(C0, [{resolved, {error, enoent}}]))),
     %% A resolve answer outside the resolve changes nothing.
     ?_assertEqual(reserving, erx_prog_handler_core:phase(run(running_after_holder(), [{resolved, {error, enoent}}])))].

running_after_holder() ->
    {ok, C0, [holder]} = new(?PID, [{0, {pipe, r}}]),
    run(C0, [{holder, ok}]).

mounted() ->
    {ok, Fs} = erx_erofs:mount_source(erx_erofs_tests:source(erx_erofs_tests:fixture("compact")), fun(_Line) -> ok end),
    Fs.

%% Path resolved over Table on the fixture, the file there read as having Mode: the
%% walk and the attributes are the reader's own, with the mode each case names, so a
%% case states the bits it tests.
resolve(Path, Table) ->
    resolve(Path, Table, 8#555).

resolve(Path, Table, Mode) ->
    erx_prog_handler_core:resolve_image(
      Path, Table,
      #{walk => fun erofs_walk/2,
        info => fun(#{provider := {erofs, Fs}}, Names) ->
                        #file_info{} = Info = erx_erofs:file_info(Fs, Names),
                        Info#file_info{mode = Mode}
                end}).

erofs_walk(#{provider := {erofs, Fs}}, Names) -> erx_erofs:walk(Fs, Names).

running() ->
    {ok, C0, _} = new(?PID, []),
    run(C0, [{holder, ok}, started]).

%% Steps C with Frame, and a read of the working directory it asks for with the
%% answer the program's port gives: /data, where files/0 starts the program.
asked(C, Frame) ->
    case erx_prog_handler_core:step(C, Frame) of
        {Asked, [{place, Slot, Bases}]} ->
            erx_prog_handler_core:step(Asked, {placed, Slot, {ok, maps:from_list([{B, [<<"data">>]} || B <- Bases])}});
        Stepped -> Stepped
    end.

run(C, Events) ->
    lists:foldl(fun(E, Acc) -> element(1, erx_prog_handler_core:step(Acc, E)) end, C, Events).

%% A handler's core with the test's files: the whole table, from /data, 4 slots.
new(Pid, Fds) ->
    erx_prog_handler_core:new(Pid, Fds, files()).

files() ->
    #{table => ?TABLE, within => all, cwd => <<"/data">>, slots => 4}.

%% The narrowed table a core holds, read from the open it relays.
files_of({ok, C0, _}) ->
    {_, [{open, _, _, _, _, Table, _}]} =
        asked(run(C0, [{holder, ok}, started]), ?ASK(7, {file, lopen, cwd, <<"x">>, 0})),
    Table;
files_of({error, _} = Refused) ->
    Refused.

%% C with one more open, whose description is Desc, its answer sent.
opened(C, Slot, Desc) ->
    {C1, _} = asked(C, ?ASK(Slot, {file, lopen, cwd, <<"x">>, 0})),
    {C2, [?ANSWER(Slot, {ok, _})]} = erx_prog_handler_core:step(C1, {file_opened, Slot, {ok, Desc, file}}),
    sent(C2).

%% C once the frame out was taken.
sent(C) ->
    element(1, erx_prog_handler_core:step(C, {sent, ok})).

%% A running program with the right to start commands.
spawner() ->
    {ok, C0, _} = erx_prog_handler_core:new(?PID, [], (files())#{spawn => true}),
    run(C0, [{holder, ok}, started]).

spawn_start(Fds) ->
    #{argv => [<<"cat">>], env => [], cwd => <<"/">>, sigmask => [], sigignore => [], umask => 0, fds => Fds}.

%% The step that answers a spawn of ?CAT with Fds whose path resolved to Image.
resolved(C, Image) ->
    resolved(C, Image, []).

resolved(C, Image, Fds) ->
    {C1, [{spawn_resolve, ?CAT, _}]} = asked(C, ?ASK(1, {spawn, ?CAT, spawn_start(Fds)})),
    erx_prog_handler_core:step(C1, {spawn_resolved, Image}).

%% C with an lopen answered with Desc, and the open number the answer named.
lopen_answered(C, Desc) ->
    lopen_answered(C, Desc, 0).

%% The same, opened with Flags.
lopen_answered(C, Desc, Flags) ->
    {C1, _} = asked(C, ?ASK(7, {file, lopen, cwd, <<"x">>, Flags})),
    Kind = case Flags band ?ERX_P9_O_DIRECTORY of
               0 -> file;
               _ -> {dir, [<<"data">>, <<"x">>]}
           end,
    {C2, [?ANSWER(7, {ok, Open})]} = erx_prog_handler_core:step(C1, {file_opened, 7, {ok, Desc, Kind}}),
    {sent(C2), Open}.

%% C with Open clunked and its clunk answered.
clunked(C, Open) ->
    {C1, [{clunk, _, 3}]} = asked(C, ?ASK(3, {file, clunk, Open})),
    {C2, [?ANSWER(3, ok)]} = erx_prog_handler_core:step(C1, {file_done, 3, ok}),
    sent(C2).

%% The reply a step sent.
answer({_, [{send, {erx_prog, 1, _Slot, Reply}}]}) ->
    Reply.

%% Where a path starts (docs/design-programs.md, "Descriptors and files"): an open's
%% answer names what it reached, and a directory's open keeps the place it reached. A
%% path request based on it is resolved from that place over the program's own table,
%% each of renameat's two paths from its own base; one based on an open the table does
%% not hold is ebadf, and on a file's open enotdir, before anything is relayed.
a_path_starts_at_its_directory_open_test_() ->
    Place = [<<"data">>, <<"d">>],
    {C1, _} = asked(running(), ?ASK(7, {file, lopen, cwd, <<"d">>, 0})),
    {C2, [?ANSWER(7, {ok, Dir})]} = erx_prog_handler_core:step(C1, {file_opened, 7, {ok, dd, {dir, Place}}}),
    {C3, _} = asked(sent(C2), ?ASK(7, {file, lopen, cwd, <<"f">>, 0})),
    {C4, [?ANSWER(7, {ok, File})]} = erx_prog_handler_core:step(C3, {file_opened, 7, {ok, ff, file}}),
    C = sent(C4),
    Ask = fun(Request) -> asked(C, ?ASK(3, Request)) end,
    Relayed = fun(Request) -> element(2, Ask(Request)) end,
    [?_assertEqual([{open, 3, <<"g">>, 0, none, ?PROGRAM(?TABLE), Place}],
                   Relayed({file, lopen, {dir, Dir}, <<"g">>, 0})),
     ?_assertEqual([{path_call, 3, {stat, <<"../g">>, follow}, ?PROGRAM(?TABLE), Place}],
                   Relayed({file, stat, {dir, Dir}, <<"../g">>, follow})),
     ?_assertEqual([{path_call, 3, {chdir, <<".">>}, ?PROGRAM(?TABLE), Place}],
                   Relayed({local, chdir, {dir, Dir}, <<".">>})),
     ?_assertEqual([{path_call, 3, {renameat, <<"a">>, [<<"data">>], <<"b">>}, ?PROGRAM(?TABLE), Place}],
                   Relayed({file, renameat, {dir, Dir}, <<"a">>, cwd, <<"b">>})),
     ?_assertEqual([{path_call, 3, {renameat, <<"a">>, Place, <<"b">>}, ?PROGRAM(?TABLE), [<<"data">>]}],
                   Relayed({file, renameat, cwd, <<"a">>, {dir, Dir}, <<"b">>})),
     ?_assertEqual([{path_call, 3, {readlink, <<"l">>}, ?PROGRAM(?TABLE), Place}],
                   Relayed({file, readlink, {dir, Dir}, <<"l">>})),
     ?_assertEqual({error, enotdir}, answer(Ask({file, stat, {dir, File}, <<"g">>, follow}))),
     ?_assertEqual({error, enotdir}, answer(Ask({file, lopen, {dir, File}, <<"g">>, 0}))),
     ?_assertEqual({error, ebadf}, answer(Ask({file, mkdir, {dir, 99}, <<"g">>, 8#755}))),
     ?_assertEqual({error, ebadf}, answer(Ask({file, renameat, cwd, <<"a">>, {dir, 99}, <<"b">>})))].

%% A readlink's answer is the link's text, and a text the protocol cannot carry, with a
%% NUL, is eio.
readlink_answers_the_links_text_test_() ->
    {C1, _} = asked(running(), ?ASK(3, {file, readlink, cwd, <<"l">>})),
    Done = fun(Result) -> answer(erx_prog_handler_core:step(C1, {file_done, 3, Result})) end,
    [?_assertEqual({ok, <<"/data/f">>}, Done({ok, <<"/data/f">>})),
     ?_assertEqual({error, einval}, Done({error, einval})),
     ?_assertEqual({error, eio}, Done({ok, <<"a", 0>>}))].

%% A directory open handed to a child resolves the child's paths over the child's own
%% table from the place the open reached, never over the table it was opened with: the
%% open carries the place alone, so `..` and an absolute path stay in the child's table.
a_handed_directory_resolves_over_the_childs_table_test() ->
    Narrow = [#{point => [<<"data">>], provider => release, root => [<<"data">>], rights => ro}],
    Place = [<<"data">>, <<"d">>],
    {ok, C0, _} = erx_prog_handler_core:new(?CHILD, [{3, {open, {self(), {dir, Place}, read}}}],
                                            (files())#{table => Narrow}),
    C = run(C0, [{holder, ok}, started]),
    ?assertEqual([{path_call, 3, {stat, <<"../../../secret">>, follow}, ?PROGRAM(Narrow), Place}],
                 element(2, asked(C, ?ASK(3, {file, stat, {dir, 0}, <<"../../../secret">>,
                                                                   follow})))).

%% A record the image's file gate carried is always answered through the port: a
%% getattr of an open by its description, with each attribute it gives and the tree's
%% device; one of an open the program does not hold ebadf; any other record enotsup;
%% bytes that are no record einval.
carried_record_is_answered_test_() ->
    Tag = {5, 9},
    Getattr = {getattr, make_ref(), {at, 0, <<>>, follow}},
    Carried = fun(R) -> {file_record, Tag, erx_file_record:encode(caller, R)} end,
    Reply = fun(R, Answer) -> {file_record_reply, Tag, 5, erx_file_record:encode_reply(caller, R, Answer)} end,
    {C1, Relayed} = erx_prog_handler_core:step(opened(running(), 7, desc), Carried(Getattr)),
    Info = #file_info{size = 5, mode = 8#100600, links = 1, inode = 77, major_device = 7, minor_device = 9},
    {_, [Answered]} = erx_prog_handler_core:step(C1, {file_done, {record, Tag}, {ok, Info}}),
    {ok, {ok, Attr, Dev}} = erx_file_record:decode_reply(caller, Getattr, element(4, Answered)),
    {_, Unheld} = erx_prog_handler_core:step(running(), Carried(Getattr)),
    {_, Other} = erx_prog_handler_core:step(opened(running(), 7, desc), Carried({getattr, make_ref(), {cwd, <<"a">>, follow}})),
    {_, Garbage} = erx_prog_handler_core:step(running(), {file_record, Tag, <<5:16/little, 0:16>>}),
    {_, Failed} = erx_prog_handler_core:step(C1, {file_done, {record, Tag}, {error, eacces}}),
    {_, Past} = erx_prog_handler_core:step(C1, {file_done, {record, Tag}, {ok, Info#file_info{links = 1 bsl 64}}}),
    [?_assertEqual([{getattr, desc, {record, Tag}}], Relayed),
     ?_assertMatch({file_record_reply, Tag, 5, _}, Answered),
     ?_assertEqual({7, 5, 8#100600, {0, 0, 77}, 9}, {Dev, maps:get(size, Attr), maps:get(mode, Attr), maps:get(qid, Attr),
                                                       maps:get(rdev, Attr)}),
     ?_assertEqual([mode, nlink, rdev, ino, size], maps:get(valid, Attr)),
     ?_assertEqual([Reply(Getattr, {error, ebadf})], Unheld),
     ?_assertEqual([Reply(Getattr, {error, enotsup})], Other),
     ?_assertEqual([Reply(Getattr, {error, einval})], Garbage),
     ?_assertEqual([Reply(Getattr, {error, eacces})], Failed),
     ?_assertEqual([Reply(Getattr, {error, eoverflow})], Past),
     %% The core's tag is the carried record's own: the grammar holds it, an entry a u32
     %% and a generation a u64, and nothing else of that shape.
     ?_assertMatch({ok, {getattr, Tag, {at, 0, <<>>, follow}}},
                   erx_file_record:decode(caller, Tag, erx_file_record:encode(caller, Getattr))),
     ?_assertEqual({error, einval}, erx_file_record:decode(caller, {1 bsl 32, 0}, erx_file_record:encode(caller, Getattr))),
     ?_assertEqual({error, einval}, erx_file_record:decode(caller, {0, 1 bsl 64}, erx_file_record:encode(caller, Getattr))),
     ?_assertEqual({error, einval}, erx_file_record:decode(caller, {0, 0, 0}, erx_file_record:encode(caller, Getattr)))].

