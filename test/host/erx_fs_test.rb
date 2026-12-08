# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# The erx_fs owner, the domain's file version counter and storage's data mint:
# test/erlang/erx_fs_tests.erl, erx_fs_version_tests.erl and erx_fs_mint_tests.erl run on
# stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies) against the sources
# as they are, and against each seeded fault, where the named test, run alone, must fail.
# The owner's faults are planted in its shell (erx_fs) and its core (erx_fs_owner), which
# hold what the 9P grant held; erx_fs_owner_test.rb seeds the core's own.
class ErxFsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The applications are compiled whole with those they declare (ErlangBuild), erx among
  # them; the stand-ins below replace the erx modules the grant and the mint call.
  APPLICATIONS = %w[erx_files erx_storage].freeze
  TESTS = %w[
    test/erlang/erx_fs_test_tree.erl
    test/erlang/erx_fs_owner_test_tree.erl
    test/erlang/erx_fs_stale_tree.erl
    test/erlang/erx_fs_stream_tree.erl
    test/erlang/erx_fs_tests.erl
    test/erlang/erx_fs_version_tests.erl
    test/erlang/erx_fs_waits_tests.erl
    test/erlang/erx_fs_mint_tests.erl
    test/erlang/stand_in/erx_dist.erl
    test/erlang/stand_in/erx_connections.erl
  ].freeze
  OWNER = 'erlang/apps/erx_files/src/erx_fs_owner.erl'
  SERVER = 'erlang/apps/erx_files/src/erx_fs.erl'
  MINT = 'erlang/apps/erx_files/src/erx_fs_mint.erl'
  VERSION = 'erlang/apps/erx_files/src/erx_fs_version.erl'
  WAITS = 'erlang/apps/erx/src/erx_fs_waits.erl'
  NODE = 'erlang/apps/erx_files/src/erx_fs_node.erl'
  STREAM = 'test/erlang/erx_fs_stream_tree.erl'

  Fault = Data.define(:name, :file, :from, :to, :caught_by)

  # Each fault replaces one passage of one source; the test named in caught_by must fail.
  FAULTS = [
    Fault.new(name: "a callback whose crash ends the owner", file: OWNER,
              from: "Class:_ when Class =/= exit -> {crashed, Fs, Shared}",
              to: "Class:undef when Class =/= exit -> {crashed, Fs, Shared}",
              caught_by: 'a_crashing_callback_fails_only_its_record_test'),
    Fault.new(name: "a keeper's answer outside its record's shapes reaching the client", file: OWNER,
              from: "case erx_file_grammar:decode_reply(Record, Reply) of",
              to: "case {ok, Reply} of",
              caught_by: 'a_keepers_answer_is_held_to_its_shapes_test'),
    Fault.new(name: "a read-only grant that writes", file: OWNER,
              from: "true when Rights =/= rw -> refuse(erofs);",
              to: "true when Rights =:= none -> refuse(erofs);",
              caught_by: 'read_only_grants_refuse_every_writing_operation_test_'),
    Fault.new(name: "an open with directory that opens a file", file: OWNER,
              from: "true -> {{reply, {error, enotdir}}, Step};\n                false -> open_node(",
              to: "true -> open_node(Access, Flags, Node, Qid, reached(Walked, At), Step);\n                false -> open_node(",
              caught_by: 'lopen_with_directory_opens_only_a_directory_test'),
    Fault.new(name: "a walk that continues past a link", file: OWNER,
              from: "case is_link(Qid1) andalso Names =/= [] of",
              to: "case false andalso Names =/= [] of",
              caught_by: 'walk_through_a_link_stops_at_it_test'),
    Fault.new(name: "a create with excl that opens the file it finds", file: OWNER,
              from: "true -> {{reply, {error, eexist}}, S2};",
              to: "true -> open_at(Access, Flags, Names, Walked ++ [Qid], {Node, Qid, {Dir, Last}}, S2);",
              caught_by: 'lcreate_with_exclusive_answers_eexist_test'),
    Fault.new(name: "a create without excl that answers eexist", file: OWNER,
              from: "false -> open_at(Access, Flags, Names, Walked ++ [Qid], {Node, Qid, {Dir, Last}}, S2)",
              to: "false -> {{reply, {error, eexist}}, S2}",
              caught_by: 'two_openers_of_one_new_name_both_succeed_test'),
    Fault.new(name: "a write answers its count and offset swapped", file: OWNER,
              from: "io_answer(write, {ok, Count, At}) -> {ok, Count, At};",
              to: "io_answer(write, {ok, Count, At}) -> {ok, At, Count};",
              caught_by: 'write_answers_where_it_wrote_test'),
    Fault.new(name: "a write answers an offset of its own, not where the tree wrote", file: OWNER,
              from: "io_answer(write, {ok, Count, At}) -> {ok, Count, At};",
              to: "io_answer(write, {ok, Count, _At}) -> {ok, Count, 0};",
              caught_by: 'append_answers_order_two_appenders_test'),
    Fault.new(name: "a listing not fitted to its count", file: OWNER,
              from: "        Left when Left >= 0 -> dirents(Entries, Left, [{Path, Offset, Type, Name} | Kept]);",
              to: "        Left -> dirents(Entries, Left, [{Path, Offset, Type, Name} | Kept]);",
              caught_by: 'readdir_fills_its_count_test'),
    Fault.new(name: "a readdir of a file that reaches the tree", file: OWNER,
              from: "    access(Open, [read, rdwr]),\n    is_dir(Qid) orelse refuse(enotdir);",
              to: "    access(Open, [read, rdwr]),\n    is_dir(Qid) orelse true;",
              caught_by: 'directory_operations_on_a_file_or_a_link_reach_no_tree_test'),
    Fault.new(name: "a grant's report that shows the message that was being handled", file: SERVER,
              from: "    erx_report:status(Status, \#{}).",
              to: "    erx_report:status(Status, \#{message => keep}).",
              caught_by: 'a_grants_report_shows_no_term_test'),
    Fault.new(name: "a grant for its own domain ignores ends_with", file: SERVER,
              from: "ends(_Client, \#{ends_with := Ends}) when is_port(Ends); is_pid(Ends); Ends =:= none -> {ok, Ends};",
              to: "ends(Client, \#{ends_with := Ends}) when Client =/= own, is_port(Ends) orelse is_pid(Ends) orelse Ends =:= none -> {ok, Ends};",
              caught_by: 'own_grant_ends_with_what_it_names_test'),
    Fault.new(name: "a grant's number drawn from a counter of its owner's", file: SERVER,
              from: "    No = erlang:unique_integer([positive, monotonic]),",
              to: "    No = map_size(Rows) + 1,",
              caught_by: 'two_owners_in_one_runtime_test'),
    Fault.new(name: "the owner's plain send of a reply, which waits on a client that stops reading", file: SERVER,
              from: "    erx_dist:send_notify(To, Message).",
              to: "    erlang:send(To, Message),\n    ok.",
              caught_by: 'a_stopped_reader_stops_no_owner_test'),
    Fault.new(name: "an init whose crash ends the owner", file: SERVER,
              from: "    catch\n        Class:_ when Class =/= exit -> {error, init}",
              to: "    catch\n        Class:undef when Class =/= exit -> {error, init}",
              caught_by: 'a_crashing_init_refuses_only_its_grant_test'),
    Fault.new(name: "an owner that holds 64 words an open more than grant_words/1 counts", file: OWNER,
              from: "    Grant1 = Grant#grant{opens = Count + 1},\n",
              to: "    put({seeded, N}, lists:duplicate(32, N)),\n    Grant1 = Grant#grant{opens = Count + 1},\n",
              caught_by: 'a_full_grant_holds_within_its_figure_test'),
    # docs/design-files.md, "Bounds": an owner of one client under no heap bound, whose
    # client can then grow it past its domain's budget; and one that takes a second
    # grant, whose kill would end that grant's client too.
    Fault.new(name: 'an owner of one client under no heap bound', file: SERVER,
              from: '#{size => grant_heap(), kill => true,',
              to: '#{size => 0, kill => true,',
              caught_by: 'an_owner_of_one_client_past_its_bound_ends_alone_test'),
    Fault.new(name: 'an owner of one grant that takes another', file: SERVER,
              from: "control({grant, _Rights, _Options}, #owner{lone = true} = Owner) ->\n    {{error, lone}, Owner};\n",
              to: '',
              caught_by: 'a_full_grant_of_one_client_lives_under_its_bound_test'),
    Fault.new(name: "a pending tree that holds its own domain's records past file_records", file: SERVER,
              from: "  when Own >= ?ERX_FILE_RECORDS ->",
              to: "  when Own >= 2 * ?ERX_FILE_RECORDS ->",
              caught_by: 'a_pending_tree_holds_file_records_of_its_own_domain_test'),
    Fault.new(name: "an enveloped record taken as one of the owner's own domain", file: SERVER,
              from: "perform(erx_fs_owner:record(Domain, From, Record, Core), Owner);",
              to: "perform(erx_fs_owner:local_record(From, Record, Core), element(1, {Owner, Domain}));",
              caught_by: 'grants_are_their_domains_test'),
    Fault.new(name: "records run before the outcome, so they are answered from no grant", file: SERVER,
              from: "handle(?ERX_FILE_MSG_RECORD(_, _) = Message, #owner{base = {pending, _}, held = Held, held_own = Own} = Owner) ->\n    Owner#owner{held = [Message | Held], held_own = Own + 1};\nhandle(Message, #owner{base = {pending, _}, held = Held} = Owner) ->\n    Owner#owner{held = [Message | Held]};\n",
              to: "",
              caught_by: 'a_pending_grant_runs_pipelined_requests_after_its_outcome_test'),
    Fault.new(name: "a grant that outlives its connection's 'DOWN'", file: SERVER,
              from: "    Ended = [No || No := #row{ends = E} <- Rows, E =:= Ends],",
              to: "    Ended = [No || No := #row{ends = E} <- Rows, E =:= Ends, E =:= none],",
              caught_by: 'a_pending_grant_ends_with_its_connection_test'),
    Fault.new(name: "a client domain's records kept past its end", file: SERVER,
              from: "perform(erx_fs_owner:domain_down(Client, Core),\n                                         O#owner{blocked = maps:remove(Client, Blocked)})",
              to: "element(2, {Core, O#owner{blocked = maps:remove(Client, Blocked)}})",
              caught_by: 'a_refused_queue_ends_with_its_domain_test'),
    Fault.new(name: "a revoke that leaves the grant in the core", file: SERVER,
              from: "{ok, remove(No, perform(erx_fs_owner:revoke(No, Core), Owner))};",
              to: "{ok, remove(No, element(2, {Core, Owner}))};",
              caught_by: 'a_revoke_flushes_its_grants_held_records_test'),
    Fault.new(name: "a callback's exit caught as its crash is, so a tree cannot end its owner", file: OWNER,
              from: '                Class:_ when Class =/= exit -> {crashed, Fs, Shared}',
              to: '                _:_ -> {crashed, Fs, Shared}',
              caught_by: 'a_callbacks_exit_ends_the_owner_and_its_crash_does_not_test_'),
    Fault.new(name: "a size change through a read-only open left to the tree", file: OWNER,
              from: '#open{how = {io, read, _}} when is_map_key(size, Changes) ->',
              to: '#open{how = {io, read, _}} when false ->',
              caught_by: 'truncate_through_a_read_only_open_is_refused_test'),
    Fault.new(name: "a pending root naming another tree served", file: SERVER,
              from: 'named(Pending, none, {ok, Tree, _Served, _Owner}) when Tree =/= Pending -> {error, {tree, Tree}};',
              to: 'named(_Pending, none, {ok, _Tree, _Served, _Owner}) when false -> {error, tree};',
              caught_by: 'a_refused_pending_root_ends_the_grant_test_'),
    Fault.new(name: "a crash of a record's callback left out of the owner's count", file: OWNER,
              from: 'crashed = Owner#owner.crashed + Crashed}.',
              to: 'crashed = Owner#owner.crashed}.',
              caught_by: 'a_crashing_callback_fails_only_its_record_test'),
    Fault.new(name: "a refused pending root that keeps the grant's row", file: SERVER,
              from: "its root was refused (~0p)\", [Client, Reason]),\n            remove(No, Owner)",
              to: "its root was refused (~0p)\", [Client, Reason]),\n            element(1, {Owner, No})",
              caught_by: 'a_refused_pending_root_ends_the_grant_test_'),
    Fault.new(name: 'the mint waiting for the outcome before it takes requests', file: MINT,
              from: "        Message ->\n            ok = mint_one(",
              to: "        Message when Outcome =/= pending ->\n            ok = mint_one(",
              caught_by: 'a_mint_answers_before_its_outcome_test_'),
    Fault.new(name: 'the mint ending at none, so a machine without the tree restarts its domain for good', file: MINT,
              from: "            ok = erx_fs_grants:outcome(Grants, Came),\n",
              to: "            ok = erx_fs_grants:outcome(Grants, Came),\n            Came =/= none orelse exit(no_tree),\n",
              caught_by: 'none_ends_every_grant_and_not_the_mint_test'),
    Fault.new(name: "the one-step preparer ending at its outcome, so what Mount started outlives the mint",
              file: MINT,
              from: "    ok = outcome(Mint, Mount()),\n    receive after infinity -> ok end.",
              to: '    ok = outcome(Mint, Mount()).',
              caught_by: 'what_a_mount_starts_ends_with_the_mint_test'),
    Fault.new(name: "the mint takes a request outside the system domain's envelope", file: MINT,
              from: 'mint_request(System, Service, {erx_origin, System,',
              to: 'mint_request(_System, Service, {erx_origin, _Origin,',
              caught_by: 'only_the_system_domains_mint_request_is_granted_test'),
    Fault.new(name: 'a minted grant serves another domain than its grantee', file: MINT,
              from: '#{client => Grantee, principal => Principal,',
              to: '#{client => Grantee + 1, principal => Principal,',
              caught_by: 'an_enveloped_exchange_is_served_test'),
    Fault.new(name: "the mint ties no grantee's grant to its connection", file: MINT,
              from: 'connection_to(_System, Grantee) -> erx_connections:connection(Grantee).',
              to: 'connection_to(_System, _Grantee) -> {ok, none}.',
              caught_by: 'the_grant_ends_with_its_connection_test'),
    Fault.new(name: 'the version counter wraps', file: VERSION,
              from: "draw(_, ?LAST) ->\n    {error, eio};",
              to: "draw(Counter, ?LAST) ->\n    {ok, atomics:add_get(Counter, 1, 1)};",
            caught_by: 'the_last_value_is_drawn_once_then_refused_test'),
    Fault.new(name: 'a stream tree whose read waits inside its callback', file: STREAM,
              from: "read({stream, _}, _Offset, Count, Keeper) ->\n    {wait, Keeper, {read, Count}};",
              to: "read({stream, _}, _Offset, _Count, _Keeper) ->\n    receive after 3000 -> {error, eintr} end;",
              caught_by: 'a_write_is_answered_while_a_read_waits_test'),
    Fault.new(name: 'an answer/3 that leaves its entry', file: WAITS,
              from: "erlang:send(Alias, ?ERX_FS_ANSWER(Alias, Result)),\n            forget(Wait, Waits);",
              to: "erlang:send(Alias, ?ERX_FS_ANSWER(Alias, Result)),\n            Waits;",
              caught_by: 'a_keeper_that_answers_a_thousand_reads_holds_nothing_test'),
    Fault.new(name: 'a set that does not monitor the grant', file: WAITS,
              from: '#{} -> {erlang:monitor(process, Grant), #{}}',
              to: '#{} -> {make_ref(), #{}}',
              caught_by: 'a_grants_end_drops_its_requests_test'),
    Fault.new(name: "a made listing's page walked from its head", file: NODE,
              from: '{ok, [element(At, Entries) || At <- lists:seq(Offset + 1, Last)]};',
              to: '{ok, lists:sublist(tuple_to_list(Entries), Offset + 1, Last - Offset)};',
              caught_by: 'made_listing_pages_cost_their_own_entries_test')
  ].freeze

  def test_the_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  FAULTS.each_with_index do |fault, index|
    define_method(:"test_seeded_fault_#{index}_is_caught") do
      original = File.read(File.join(ROOT, fault.file))
      assert_equal 1, original.scan(fault.from).size, "#{fault.name}: passage not found once"
      output, status = eunit({ fault.file => original.sub(fault.from) { fault.to } }, only: fault.caught_by)
      refute status.success?, "#{fault.name}: the tests passed\n#{output}"
      # EUnit's verbose line for one test: its name, then its verdict on the same line.
      assert_match(/#{Regexp.escape(fault.caught_by)}[^\n]*\*(?:failed|timed out)\*/, output, fault.name)
    end
  end

  private

  # Compiles the applications and the cases, with any source replaced by the given text, and
  # runs the suites: all of them, or with only: the one case named, which a seeded fault must
  # fail (the full pool's deep-fid case alone takes seconds, so the seeds' runs skip it).
  def eunit(replaced, only: nil)
    Dir.mktmpdir('erx-fs-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval(ErlangBuild.eunit_spec(TESTS, only)),
                                chdir: work, stdin_data: '')
    end
  end
end
