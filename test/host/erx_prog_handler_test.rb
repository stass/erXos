# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# A program's handler (docs/design-programs.md, "The handler"): its pure core,
# erx_prog_handler_core, by test/erlang/erx_prog_handler_core_tests.erl, and its
# effect process, erx_prog_handler, with the real pipe server over a fake pipe NIF
# and stand-ins (test/erlang/stand_in) for the program driver, the pixel allocator
# and the NIF calls the handler makes, by
# test/erlang/erx_prog_handler_tests.erl. The core's resolve of an executable file
# walks the EROFS reader's fixture images (erx_erofs_tests), and the table a program's
# resolution walks, erx_facets:program_table/1, is read over the real facet registry
# by the same suite, and the handler's two resolutions of a program's paths, its
# image's and each open's, over a table the stand-in erx_prim_file_stand_in hands out.
# erx_file_description is the real one, compiled to call that stand-in in place of
# prim_file, so a path call runs in the process it starts, as on erXos.
# Each seeded fault must fail the EUnit case named beside it.
class ErxProgHandlerTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_files].freeze
  TESTS = %w[test/erlang/erx_pipe_fake_nif.erl test/erlang/erx_prog_handler_fakes.erl
             test/erlang/stand_in/erx_win.erl test/erlang/stand_in/erx_draw_conn.erl
             erlang/apps/erx_session/src/erx_session_export.erl
             test/erlang/stand_in/erx_program.erl test/erlang/stand_in/erx_file.erl test/erlang/stand_in/erx_pixels.erl
             test/erlang/stand_in/erx_pipe_nif.erl test/erlang/stand_in/erx_prim_file_stand_in.erl
             test/erlang/host_bytes/erx_bytes.erl
             test/erlang/erx_erofs_tests.erl
             erlang/apps/erx_media/src/erx_media_blocks.erl erlang/apps/erx_media/src/erx_media_table.erl
             test/erlang/erx_prog_handler_core_tests.erl test/erlang/erx_prog_handler_tests.erl
             test/erlang/erx_prog_listing_tests.erl].freeze
  SUITES = %w[erx_prog_handler_core_tests erx_prog_handler_tests erx_prog_listing_tests].freeze
  # The reader's fixture images, which the core's resolve cases mount at /app.
  FIXTURES = File.join(ROOT, 'test/fixtures/erofs')
  INCLUDES = %w[otp/lib/kernel/include].freeze
  CORE = 'erlang/apps/erx/src/erx_prog_handler_core.erl'
  HANDLER = 'erlang/apps/erx/src/erx_prog_handler.erl'
  EXPORT = 'erlang/apps/erx_session/src/erx_session_export.erl'
  FACETS = 'otp/erts/preloaded/src/erx_facets.erl'
  DESCRIPTION = 'erlang/apps/erx/src/erx_file_description.erl'

  def test_the_handler_starts_forwards_and_ends
    text, ok = run_eunit({}, "[#{SUITES.join(', ')}]")
    assert ok, text
  end

  # A seeded fault: the file it edits, the text it replaces and its replacement,
  # and the EUnit case that must catch it.
  Mutant = Data.define(:file, :original, :replacement, :caught_by)
  # reach/2's line before its last, so a mutant of the last edits that line alone.
  REACHED_ENDED = "        \#{Target := #child{state = {ended, _}}} -> ended;\n"
  # program_table/1's filter of the windows interface, which each display mutant replaces.
  FILTER = '                                 Interface =/= ?ERX_SERVICE_WINDOWS].'
  MUTANTS = {
    # The X_OK rule both the image check and access(2) ask (erx_file_remote:runs/2);
    # erx_prog_path_calls_test.rb seeds the same fault, which access(2) must catch too.
    'an X_OK rule that admits an entry without rx' =>
      Mutant.new(file: 'otp/erts/preloaded/src/erx_file_remote.erl',
                 original: '    Rights =:= rx andalso executable(Mode).',
                 replacement: '    executable(Mode).', caught_by: 'an ro entry is eacces'),
    # The predicate every reader of an execute bit shares; erx_session_export_test.rb
    # seeds the same fault, which /bin's listing must catch too.
    'an execute-bit predicate that ignores the bit' =>
      Mutant.new(file: 'otp/erts/preloaded/src/erx_file_remote.erl',
                 original: '    is_integer(Mode) andalso Mode band 8#111 =/= 0.',
                 replacement: '    is_integer(Mode).',
                 caught_by: 'a file without an execute bit is eacces through rx'),
    'a resolve that follows a link beneath the mount' =>
      Mutant.new(file: CORE, original: 'unfollowed(_Entry, _Names) -> {error, eacces}.',
                 replacement: 'unfollowed(#{provider := {erofs, Fs}}, Names) -> erx_erofs:read_link(Fs, Names).',
                 caught_by: 'a last link is never followed'),
    'a /dev tree grant that does not end with the handler' =>
      Mutant.new(file: EXPORT, original: '#{client => own, ends_with => self()}', replacement: '#{client => own}',
                 caught_by: 'a_refused_windowed_start_ends_what_it_made'),
    'a first window that fails once opening answers the errno and keeps the handler' =>
      Mutant.new(file: CORE,
                 original: "first_window(C, _Slot, _Case, _Path, _Flags, _Mode, {failed, Errno}) when is_atom(Errno) ->\n" \
                           '    {C#core{phase = {ended, {shutdown, {window, Errno}}}, queue = queue:new()}, []}.',
                 replacement: "first_window(C, Slot, Case, _Path, _Flags, _Mode, {failed, Errno}) when is_atom(Errno) ->\n" \
                              '    file_reply(C, Case, Slot, {error, Errno}).',
                 caught_by: 'a_first_draw_the_connection_refuses_ends_the_program'),
    'a window check against the export names of a program without a window' =>
      Mutant.new(file: CORE, original: '|| Dir := Names <- exported(Window), Name <- Names]',
                 replacement: '|| Dir := Names <- exported(), Name <- Names]', caught_by: 'window_test_'),
    'a window whose /dev entry is not capped at a read-only entry at /dev itself' =>
      Mutant.new(file: CORE, original: '{not writes_dev(Window, Table), eacces}', replacement: '{false, eacces}',
                 caught_by: 'window_test_'),
    'a window capped at the deepest entry covering /dev, which refuses a table with none at /dev' =>
      Mutant.new(file: CORE,
                 original: 'writes_dev({window, _}, Table) -> lists:all(fun(Rights) -> Rights =:= rw end, dev_rights(Table)).',
                 replacement: 'writes_dev({window, _}, Table) -> ' \
                              'case deepest_entry(Table, [<<"dev">>]) of #{rights := rw} -> true; _ -> false end.',
                 caught_by: 'window_test_'),
    'a program whose table is not joined with the export' =>
      Mutant.new(file: CORE, original: 'Point <- shared_points([atom_to_binary(Dir)], Names, Table)].',
                 replacement: 'Point <- shared_points([atom_to_binary(Dir)], Names, Table), Point =:= none].',
                 caught_by: 'joined_test_'),
    'a program whose table is not joined with the export etc' =>
      Mutant.new(file: CORE, original: 'joins(_Dir, _Dev) -> true.',
                 replacement: 'joins(Dir, _Dev) -> Dir =/= etc.', caught_by: 'joined_test_'),
    'a window whose own /dev still joins the export dev' =>
      Mutant.new(file: CORE, original: 'joins(dev, own) -> false;', replacement: 'joins(dev, own) -> true;',
                 caught_by: 'joined_test_'),
    'a program whose /etc entries carry the grant write right' =>
      Mutant.new(file: CORE, original: 'shared_rights(etc, Rights) -> erx_path:lesser(ro, Rights);',
                 replacement: 'shared_rights(etc, Rights) -> Rights;', caught_by: 'joined_test_'),
    'a grant at /dev or /etc that stands before the export names' =>
      Mutant.new(file: CORE, original: '[_ | _] -> [Top ++ [Name] || Name <- Names]',
                 replacement: '[_ | _] -> []', caught_by: 'joined_test_'),
    'a window whose own /dev is still joined with the export' =>
      Mutant.new(file: CORE, original: 'C#core{table = window_dev(Table, DevGrant), dev = own}.',
                 replacement: 'C#core{table = window_dev(Table, DevGrant)}.', caught_by: 'window_test_'),
    'an open that walks no export' =>
      Mutant.new(file: HANDLER, original: 'Mode, walked(Program), Cwd),',
                 replacement: 'Mode, erx_facets:program_table(element(1, Program)), Cwd),',
                 caught_by: 'a_path_call_walks_the_export_as_it_stands'),
    'a path call that walks no export' =>
      Mutant.new(file: HANDLER, original: 'erx_prog_handler_core:joined(erx_facets:program_table(Program), Dev, export()).',
                 replacement: 'erx_prog_handler_core:joined(erx_facets:program_table(Program), Dev, #{dev => none, bin => none}).',
                 caught_by: 'a_path_call_walks_the_export_as_it_stands'),
    'a window admitted to a table with no room for its /dev' =>
      Mutant.new(file: CORE, original: 'length(without_dev(Table)) < ?ERX_NS_MOUNTS_MAX',
                 replacement: 'length(without_dev(Table)) =< ?ERX_NS_MOUNTS_MAX', caught_by: 'window_test_'),
    'a narrowing that drops the starter mounts below the narrowed path' =>
      Mutant.new(file: CORE, original: "     | Below];", replacement: "     | []];", caught_by: 'narrowing_test_'),
    'a narrowed path that keeps the starter entry root, so the program reaches above it' =>
      Mutant.new(file: CORE, original: 'root := Root ++ lists:nthtail(length(Point), Place)', replacement: 'root := Root',
                 caught_by: 'narrowing_test_'),
    'a narrowing that grants rights the starter lacks' =>
      Mutant.new(file: CORE, original: "  when Rights =:= Own; Rights =:= ro ->\n    Below",
                 replacement: "  when is_atom(Own) ->\n    Below", caught_by: 'narrowing_test_'),
    'a read answer longer than its count copied into the slot' =>
      Mutant.new(file: CORE, original: '{ok, Bytes}) when byte_size(Bytes) =< Count ->', replacement: '{ok, Bytes}) when is_integer(Count) ->',
                 caught_by: 'read_longer_than_its_count_is_eio'),
    'O_NOFOLLOW refused as a flag the protocol lacks' =>
      Mutant.new(file: CORE, original: 'bor ?ERX_P9_O_DIRECTORY bor ?ERX_P9_O_NOFOLLOW)).',
                 replacement: 'bor ?ERX_P9_O_DIRECTORY)).', caught_by: 'directory_and_nofollow_are_relayed_test_'),
    'an lcreate with O_EXCL and O_DIRECTORY admitted' =>
      Mutant.new(file: CORE, original: 'Case =:= file_lcreate, Flags band ?EXCL_DIRECTORY =:= ?EXCL_DIRECTORY ->',
                 replacement: 'Case =:= file_lcreate, Flags band ?EXCL_DIRECTORY =:= -1 ->',
                 caught_by: 'unknown_open_flags_are_einval_test_'),
    'an lcreate with O_DIRECTORY relayed to create' =>
      Mutant.new(file: CORE, original: 'create_mode(Flags, _Mode) when Flags band ?ERX_P9_O_DIRECTORY =/= 0 -> none;',
                 replacement: 'create_mode(Flags, _Mode) when Flags band ?ERX_P9_O_DIRECTORY =:= -1 -> none;',
                 caught_by: 'directory_and_nofollow_are_relayed_test_'),
    'a carried getattr field the server did not give sent as known' =>
      Mutant.new(file: CORE, original: '#{valid => [Name || {Name, Value} <- Fields, is_integer(Value)],',
                 replacement: '#{valid => [Name || {Name, _Value} <- Fields],',
                 caught_by: 'carried_record_is_answered'),
    'a carried getattr past its field sent' =>
      Mutant.new(file: CORE, original: "               {error, eio} when element(1, Reply) =:= ok -> {error, eoverflow};\n",
                 replacement: "               {error, eio} when element(1, Reply) =:= ok -> Reply;\n",
                 caught_by: 'carried_record_is_answered'),
    'a data slot past the program slots admitted' =>
      Mutant.new(file: CORE, original: 'true when Data >= Slots ->', replacement: 'true when Data > Slots ->',
                 caught_by: 'data_slot_past_the_program_slots_is_einval'),
    "a start that takes a core open's label from its request" =>
      Mutant.new(file: HANDLER, original: "starter_only({core_share, _, _}) -> true;\n", replacement: '',
                 caught_by: 'a_start_naming_a_core_label_is_refused'),
    'a refused start that keeps its hand-offs' =>
      Mutant.new(file: CORE, original: '[{hand_drop, Number} || {_, {pipe_hand, Number, _}} <- Made] ++',
                 replacement: '[] ++', caught_by: 'refused_start_undoes_everything'),
    'a busy send treated as taken, so a newer frame passes the owed one' =>
      Mutant.new(file: CORE, original: "{C#core{out = owed}, []};\n",
                 replacement: "pump(drop_head(C));\n", caught_by: 'owed_report_waits_for_room'),
    'a stop asked again at every stop event' =>
      Mutant.new(file: CORE, original: 'stop(C, _Status) -> {C, []}.',
                 replacement: 'stop(C, Status) -> {C, [{end_program, Status}]}.', caught_by: 'stop_once_then_exit'),
    'a kill that reaches a process that is no child, as one that ended' =>
      Mutant.new(file: CORE, original: "#{REACHED_ENDED}        \#{} -> none",
                 replacement: "#{REACHED_ENDED}        \#{} -> ended", caught_by: 'kill_beyond_reach_is_esrch'),
    'a kill of itself answered ok without its signal report' =>
      Mutant.new(file: CORE, original: '{C1, Report} = queued(C, {erx_prog, 1, {signal, Signal, Pid}}),',
                 replacement: '{C1, Report} = {C, []},',
                 caught_by: 'kill_of_itself_sends_its_report_before_the_reply'),
    'a child\'s end that sends no exit report' =>
      Mutant.new(file: CORE, original: 'queued(Ended, {erx_prog, 1, {exit, N + 1, Pid, Status}});',
                 replacement: '{Ended, []};', caught_by: 'an_ended_child_is_reported_to_its_parent_test'),
    'a child forgotten at its end, before its parent waited' =>
      Mutant.new(file: CORE,
                 original: 'Ended = C#core{children = Children#{Pid := Child#child{count = N + 1, state = {ended, Status}}}},',
                 replacement: 'Ended = C#core{children = maps:remove(Pid, Children#{Pid := Child})},',
                 caught_by: 'a_child_is_forgotten_only_once_waited_test'),
    'a waited with a stale count that takes the child' =>
      Mutant.new(file: CORE, original: '#{Pid := #child{count = N, state = {ended, _}}} ->',
                 replacement: '#{Pid := #child{count = Count, state = {ended, _}}} when Count =/= N; Count =:= N ->',
                 caught_by: 'a_child_is_forgotten_only_once_waited_test'),
    'a continue signal taken for one of the program\'s own' =>
      Mutant.new(file: CORE, original: 'default_action(Signal), [stop, continue]).',
                 replacement: 'default_action(Signal), [stop]).',
                 caught_by: 'kill_of_itself_with_a_job_control_signal_is_eperm'),
    'a frame the grammar refuses read anyway' =>
      Mutant.new(file: CORE, original: '{error, _} -> stop(C, ?REFUSED_STATUS)', replacement: '{error, _} -> from_program(C, Frame)',
                 caught_by: 'refused_frames_stop_the_program'),
    'pipe2 ignoring O_CLOEXEC: the flags dropped before the pipe server' =>
      Mutant.new(file: CORE, original: '[{make_pipe, Flags}]', replacement: '[{make_pipe, []}]',
                 caught_by: 'pipe_asks_the_pipe_server_with_the_programs_flags'),
    'an install that leaks the first hand-off when the second is refused' =>
      Mutant.new(file: CORE, original: '[PipeEnd || {pipe, _, PipeEnd, _} <- lists:reverse(Done)] ++',
                 replacement: '[] ++',
                 caught_by: 'pipe_install_refused_second_closes_both_ends'),
    'a refused install that keeps the hand-off not yet installed' =>
      Mutant.new(file: CORE, original: '[{hand_drop, Number} || {pipe_hand, Number, _} <- Hands] ++',
                 replacement: '[] ++',
                 caught_by: 'pipe_install_refused_first_closes_both_ends'),
    'a reply sent at once, ahead of the frame out' =>
      Mutant.new(file: CORE, original: '    pump(enqueue(C, {frame, Frame})).',
                 replacement: '    {C, [{send, Frame}]}.', caught_by: 'replies_queue_behind_the_frame_out'),
    'a starter whose exit leaves its program running' =>
      Mutant.new(file: HANDLER, original: "{'DOWN', _, process, Starter, _} -> stop;",
                 replacement: '', caught_by: 'starters_exit_stops_the_program'),
    'a handler that stays after its program ends' =>
      Mutant.new(file: HANDLER, original: "            ok = log_end(Pid, Reason),\n            exit(Reason);\n",
                 replacement: "            ok = log_end(Pid, Reason),\n            receive after infinity -> ok end;\n",
                 caught_by: 'exit_is_the_monitors_down'),
    'a handler that exits normal, which the starter reads as a lost status' =>
      Mutant.new(file: HANDLER, original: '            exit(Reason);', replacement: '            exit(normal);',
                 caught_by: 'exit_is_the_monitors_down'),
    'a handler that reports sigkill for every stop, which loses the exit 3' =>
      Mutant.new(file: CORE, original: 'erx_prog:status(Status)',
                 replacement: 'erx_prog:status(case C#core.stopping of true -> ?STOP_STATUS; false -> Status end)',
                 caught_by: 'an_end_behind_a_closed_port_keeps_its_status'),
    'a start past its deadline that leaves its handler holding the range and the holder entry' =>
      Mutant.new(file: HANDLER,
                 original: "        exit(Handler, kill),\n        receive {'DOWN', Watch, process, Handler, _} -> ok end,\n",
                 replacement: '',
                 caught_by: 'a_start_past_its_deadline_frees_what_it_holds'),
    'a refused start that keeps the program\'s holder entry, so its ends are never gone' =>
      Mutant.new(file: CORE, original: "        [holder_drop].\n", replacement: "        [].\n",
                 caught_by: 'an_end_of_another_process_is_refused'),
    'a program table that knows a display by its name, which keeps one installed as notes' =>
      Mutant.new(file: FACETS, original: FILTER,
                 replacement: '                                 maps:get(point, Entry) =/= [<<"display">>]].',
                 caught_by: 'a_display_under_another_name_and_its_bind_are_left_out'),
    'a program table that knows a display by the tree its server names' =>
      Mutant.new(file: FACETS, original: FILTER,
                 replacement: '                                 case Entry of #{provider := {grant, _, ' \
                              '?ERX_WINDOWS_TREE_BYTES}} -> false; _ -> true end].',
                 caught_by: 'a_display_under_another_name_and_its_bind_are_left_out'),
    'a program table that is table/1\'s, which a display installed after the start reaches' =>
      Mutant.new(file: FACETS, original: FILTER, replacement: '                                 true].',
                 caught_by: 'a_display_installed_after_the_start_is_left_out'),
    # The session's /bin in a program's table (joined/3), over an entry the starter put at
    # /bin; a spawn resolved without the join is caught by the QEMU spawn case alone.
    'a /bin join that overrides the table\'s own /bin' =>
      Mutant.new(file: CORE, original: "        _ -> Table\n    end.\n",
                 replacement: "        _ -> Table ++ [\#{point => [<<\"bin\">>], provider => {grant, {Owner, No}, Tree}, " \
                              "root => [<<\"bin\">>], rights => Rights}]\n    end.\n",
                 caught_by: 'bin_joined_test_'),
    'a program image resolved through table/1, which refuses a program table' =>
      Mutant.new(file: HANDLER, original: 'image(Image, erx_facets:program_table(Program))',
                 replacement: 'image(Image, erx_facets:table(Program))',
                 caught_by: 'an_image_beneath_a_display_is_not_found'),
    'a program open or path call resolved through table/1, which refuses a program table' =>
      Mutant.new(file: HANDLER, original: 'joined(erx_facets:program_table(Program), Dev, export())',
                 replacement: 'joined(erx_facets:table(Program), Dev, export())',
                 caught_by: 'an_open_walks_no_display'),
    'a path call run in the handler, which then waits on the server' =>
      Mutant.new(file: DESCRIPTION,
                 original: "Caller ! {path_call, Slot, Call, Table, Cwd},\n    ok.",
                 replacement: "self() ! {erx_path_done, Caller, Slot, prim_file:erx_call_at(Call, Table, Cwd)},\n    ok.",
                 caught_by: 'a_withheld_path_call_leaves_the_other_slots_served'),
    'a path call given to the kept process while it still waits on a server' =>
      Mutant.new(file: HANDLER, original: "Caller, Slot, Call, Table, Cwd),\n    H#h{path_caller = none}.",
                 replacement: "Caller, Slot, Call, Table, Cwd),\n    H#h{path_caller = Caller}.",
                 caught_by: 'a_path_call_behind_a_held_one_takes_a_process_of_its_own'),
    'a path call on the core given to a path call\'s process, where it waits behind a server' =>
      Mutant.new(file: HANDLER,
                 original: "elsewhere -> path_call(Slot, Call, Table, Cwd, H);\n        Answer -> {event, {file_done, Slot, Answer}, H}",
                 replacement: "_ -> path_call(Slot, Call, Table, Cwd, H)",
                 caught_by: 'a_path_call_on_the_core_runs_in_the_handler'),
    # Any entry at /dev, a windowed parent's own /dev among them, giving draw up: a
    # windowed program's child would open a second window.
    'a first draw that takes any entry at /dev for the shared /dev, which opens a window on its grant' =>
      Mutant.new(file: CORE, original: '#{point := [<<"dev">>], provider := {facet, _}} -> true;',
                 replacement: '#{point := [<<"dev">>]} -> true;',
                 caught_by: 'a_windowed_programs_child_shares_its_window_test'),
    'a check that refuses only an entry exactly at an export name' =>
      Mutant.new(file: CORE, original: 'lists:any(fun(Name) -> lists:prefix(Name, Point) end, Names)',
                 replacement: 'lists:member(Point, Names)', caught_by: 'export_names_test_'),
    'an open number scan that starts past 0' =>
      Mutant.new(file: CORE, original: "Open = lowest_free(0, Opens),\n    file_reply(",
                 replacement: "Open = lowest_free(1, Opens),\n    file_reply(",
                 caught_by: 'opens_take_the_lowest_free_number_in_every_order_test_'),
    'a first open of /dev/draw waiting for its window that the open bound does not count' =>
      Mutant.new(file: CORE, original: '+ length([Waiting || {opening, _, _, _, _, _, _, _} = Waiting <- [First]]),',
                 replacement: '+ 0 * length([First]),',
                 caught_by: 'an_open_waiting_for_its_window_counts_toward_the_bound_test'),
    'a directory open\'s path resolved from / rather than its place' =>
      Mutant.new(file: CORE, original: '#{Open := {_, {dir, Place}, _}} -> {ok, Place};',
                 replacement: '#{Open := {_, {dir, _Place}, _}} -> {ok, []};',
                 caught_by: 'a_path_starts_at_its_directory_open_test_'),
    'a file\'s open taken as where a path starts' =>
      Mutant.new(file: CORE, original: '#{Open := _} -> {error, enotdir};',
                 replacement: '#{Open := _} -> {ok, []};',
                 caught_by: 'a_path_starts_at_its_directory_open_test_'),
    'a clunk that does not free its number' =>
      Mutant.new(file: CORE, original: '_Access}, Rest} -> relay(C#core{opens = Rest}, Slot, file_clunk,',
                 replacement: '_Access}, _Rest} -> relay(C, Slot, file_clunk,',
                 caught_by: 'opens_take_the_lowest_free_number_in_every_order_test_'),
    'a refused child start that keeps the child in the record (an undo skipped)' =>
      Mutant.new(file: CORE, original: 'checked_reply(C#core{children = maps:remove(Pid, Children)}, spawn, Slot,',
                 replacement: 'checked_reply(C, spawn, Slot,', caught_by: 'spawn_refusals_after_the_reservation_test_'),
    'a spawn at the children quota that passes (a quota bypass)' =>
      Mutant.new(file: CORE, original: 'map_size(Children) < min(Quota, ?ERX_PROG_CHILDREN_MAX).',
                 replacement: 'map_size(Children) =< min(Quota, ?ERX_PROG_CHILDREN_MAX).',
                 caught_by: 'spawn_at_the_children_quota_is_eagain_test'),
    'a spawn naming an open outside the requester\'s table' =>
      Mutant.new(file: CORE, original: 'Bad = [N || {N, {open, Open}} <- Fds, not is_map_key(Open, Opens)]',
                 replacement: 'Bad = [N || {N, {open, Open}} <- Fds, false]',
                 caught_by: 'spawn_descriptors_are_checked_test_'),
    'a spawn that starts an Erlang command as a program' =>
      Mutant.new(file: CORE, original: '= C, Slot, {program, Name}) ->',
                 replacement: '= C, Slot, {Kind, Name}) when Kind =:= program; Kind =:= command ->',
                 caught_by: 'spawn_resolution_refusals_test_'),
    'a child handler lost that never ends the child' =>
      Mutant.new(file: CORE, original: '                         _ -> {signaled, sigkill}',
                 replacement: '                         _ -> erlang:error(lost)',
                 caught_by: 'a_child_handler_lost_ends_the_child_with_sigkill_test_'),
    'a spawn that hands an open on with wider access than the requester\'s (rights widened)' =>
      Mutant.new(file: CORE, original: '    {N, {open, {Desc, Kind, Access}}};',
                 replacement: '    {N, {open, {Desc, Kind, read_write}}};',
                 caught_by: 'spawn_hands_an_open_on_its_description_test_'),
    'a child whose open names a fresh description instead of the one it was handed' =>
      Mutant.new(file: CORE, original: 'opens = Opens#{Open => {Desc, Kind, Access}}});',
                 replacement: 'opens = Opens#{Open => {self(), Kind, Access}}});',
                 caught_by: 'handed_open_is_the_childs_own_on_the_same_description_test_'),
    'a share the description does not count, so another holder\'s clunk closes the file' =>
      Mutant.new(file: DESCRIPTION,
                 original: 'serve(File, Dir, maps:update_with(Handler, fun(N) -> N + 1 end, 1, Opens));',
                 replacement: 'serve(File, Dir, Opens);', caught_by: 'shared_description_test'),
    'a holder\'s end that keeps its opens, so the file never closes' =>
      Mutant.new(file: DESCRIPTION, original: 'left(File, Dir, maps:remove(Handler, Opens))',
                 replacement: 'left(File, Dir, Opens)', caught_by: 'shared_description_holder_end_test')
  }.freeze

  # The test function that runs each catching case that is not itself a case's name: a
  # title of a generator's case, a fun of a foreach instantiator, or a case named
  # without its _test suffix. A seeded run runs only that function.
  HOLDERS = {
    'an ro entry is eacces' => 'resolve_test_',
    'a last link is never followed' => 'resolve_test_',
    'a file without an execute bit is eacces through rx' => 'resolve_test_',
    'a_refused_windowed_start_ends_what_it_made' => 'handler_test_',
    'a_first_draw_the_connection_refuses_ends_the_program' => 'handler_test_',
    'read_longer_than_its_count_is_eio' => 'read_longer_than_its_count_is_eio_test',
    'carried_record_is_answered' => 'carried_record_is_answered_test_',
    'data_slot_past_the_program_slots_is_einval' => 'data_slot_past_the_program_slots_is_einval_test_',
    'refused_start_undoes_everything' => 'refused_start_undoes_everything_test',
    'owed_report_waits_for_room' => 'handler_test_',
    'stop_once_then_exit' => 'stop_once_then_exit_test',
    'kill_beyond_reach_is_esrch' => 'kill_beyond_reach_is_esrch_test_',
    'kill_of_itself_sends_its_report_before_the_reply' => 'kill_of_itself_sends_its_report_before_the_reply_test_',
    'kill_of_itself_with_a_job_control_signal_is_eperm' => 'kill_of_itself_with_a_job_control_signal_is_eperm_test_',
    'refused_frames_stop_the_program' => 'refused_frames_stop_the_program_test_',
    'pipe_asks_the_pipe_server_with_the_programs_flags' => 'pipe_asks_the_pipe_server_with_the_programs_flags_test_',
    'pipe_install_refused_second_closes_both_ends' => 'pipe_install_refused_second_closes_both_ends_test',
    'pipe_install_refused_first_closes_both_ends' => 'pipe_install_refused_first_closes_both_ends_test',
    'replies_queue_behind_the_frame_out' => 'replies_queue_behind_the_frame_out_test',
    'starters_exit_stops_the_program' => 'handler_test_',
    'exit_is_the_monitors_down' => 'handler_test_',
    'an_end_behind_a_closed_port_keeps_its_status' => 'handler_test_',
    'a_start_past_its_deadline_frees_what_it_holds' => 'handler_test_',
    'an_end_of_another_process_is_refused' => 'handler_test_',
    'a_display_under_another_name_and_its_bind_are_left_out' => 'program_table_test_',
    'a_display_installed_after_the_start_is_left_out' => 'program_table_test_',
    'an_image_beneath_a_display_is_not_found' => 'handler_test_',
    'an_open_walks_no_display' => 'handler_test_',
    'a_withheld_path_call_leaves_the_other_slots_served' => 'handler_test_',
    'a_path_call_behind_a_held_one_takes_a_process_of_its_own' => 'handler_test_',
    'a_path_call_on_the_core_runs_in_the_handler' => 'handler_test_',
    'a_path_call_walks_no_display' => 'handler_test_',
    'a_path_call_walks_the_export_as_it_stands' => 'handler_test_',
    'a_start_naming_a_core_label_is_refused' => 'handler_test_'
  }.freeze

  # The test function a seeded run of mutant runs: its catching case's own name when that is a
  # test function, else the HOLDERS entry. A catching case with neither fails when the file loads,
  # naming the entry to add, so a new seed cannot break the run late and obscurely.
  def self.holder(mutant)
    HOLDERS.fetch(mutant.caught_by) do
      return mutant.caught_by if mutant.caught_by.match?(/_test_?\z/)

      raise "HOLDERS has no entry for the catching case #{mutant.caught_by}: it is a title or a fun inside a generator, " \
            'so name the generator that runs it'
    end
  end

  MUTANTS.each_value { |mutant| holder(mutant) }

  # Seeded runs at once: each compiles and runs the suites in its own directory; one after
  # another they come near the host tests' per-file deadline.
  MUTANT_JOBS = 6

  def test_seeded_faults_are_caught
    sources = MUTANTS.values.map(&:file).uniq.to_h { |file| [file, File.read(File.join(ROOT, file))] }
    MUTANTS.each do |name, mutant|
      assert_equal 1, sources.fetch(mutant.file).scan(mutant.original).size,
                   "mutant #{name} must edit exactly one place"
    end
    runs = MUTANTS.each_slice(MUTANT_JOBS).flat_map do |slice|
      slice.map do |name, mutant|
        seeded = sources.fetch(mutant.file).sub(mutant.original) { mutant.replacement }
        spec = ErlangBuild.eunit_spec(TESTS, self.class.holder(mutant))
        Thread.new { [name, mutant, *run_eunit({ mutant.file => seeded }, spec)] }
      end.map(&:value)
    end
    runs.each do |name, mutant, text, ok|
      refute ok, "seeded fault not caught: #{name}"
      # Verbose EUnit names every case, so only the named case's failure line counts.
      assert_match(/#{mutant.caught_by}.*\*failed\*/, text, "seeded fault not caught by its case: #{name}")
    end
  end

  private

  # The text of the cases spec names and whether they passed, with replaced's sources in
  # place of the tree's.
  def run_eunit(replaced, spec)
    Dir.mktmpdir('erx-prog-handler-test') do |work|
      description = replaced.fetch(DESCRIPTION) { File.read(File.join(ROOT, DESCRIPTION)) }
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, includes: INCLUDES,
                                replaced: replaced.merge(DESCRIPTION => description.gsub('prim_file:', 'erx_prim_file_stand_in:')))
      eval_text = ErlangBuild.eunit_eval(spec)
      text, status = ErlangBuild.capture_eunit({ 'ERX_EROFS_FIXTURES' => FIXTURES }, 'gtimeout', '-k', '10', '180',
                                               ENV.fetch('ERX_ERL'), '-noshell',
                                               '-pa', work, '-eval', eval_text, chdir: work, stdin_data: '')
      [text, status.success?]
    end
  end
end
