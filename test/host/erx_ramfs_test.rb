# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_ramfs_tests.erl, the EUnit cases of /tmp's owner over its real tree,
# reached by file records of the owner's own domain, on stock's emulator (ERX_ERL and
# ERX_ERLC, which make check supplies) against the sources as they are. Then each seeded
# fault of docs/design-tmp.md's "Fids and nodes", "One message each way", "The heap bound"
# and "Grammar on the local route" items, applied to a copy of one module, must fail the
# case named for it, which alone is run and so shows that case runs the code the fault
# breaks. The open that held a node is the owner's open (erx_fs_owner), which took the
# fid's place.
class ErxRamfsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APP = 'erlang/apps/erx_files/src'
  OWNER = "#{APP}/erx_fs_owner.erl"
  # The application the suite exercises, compiled whole (ErlangBuild).
  APPLICATIONS = %w[erx_files].freeze
  # The suite.
  TESTS = %w[test/erlang/erx_ramfs_tests.erl].freeze
  # EUnit's default allowance for a case is 5 seconds; each case gets this many times that.
  # It exceeds the longest wait a case makes (?REPLY_BOUND and ?CONDITION_BOUND in the
  # tests, which add up along a case), so a host starved of CPU is not read as a hang, and
  # a seeded fault that is never cured still ends as "failed", not "timed out".
  TIMEOUT_SCALE = 24
  # Seconds for one EUnit run: every seeded fault may use its case's whole allowance.
  RUN_DEADLINE = 600

  Fault = Data.define(:name, :file, :from, :to, :caught_by)

  FAULTS = [
    Fault.new(name: 'a tree that gives the next node a freed inode number', file: "#{APP}/erx_ramfs_core.erl",
              from: 'case decide(Request, Stamp, Now, Tree) of',
              to: 'case decide(Request, case Request of {make, _, _, _} -> map_size(Tree#tree.nodes) + 1; ' \
                  '_ -> Stamp end, Now, Tree) of',
              caught_by: 'a_fid_never_reaches_a_file_made_after_its_own_test'),
    Fault.new(name: 'an owner that skips the grammar for a caller of its own domain', file: OWNER,
              from: "local_decoded(Caller, Term, #owner{refused = Refused} = Owner) ->\n    case erx_file_grammar:decode(Term) of",
              to: "local_decoded(Caller, Term, #owner{refused = Refused} = Owner) ->\n    case {ok, Term} of",
              caught_by: 'names_that_break_the_grammar_are_refused_before_a_callback_test'),
    Fault.new(name: "an owner that does not close a dead caller's opens", file: OWNER,
              from: 'fun(#open{opener = By}) -> By =:= Caller end',
              to: 'fun(#open{opener = By}) -> By =:= Caller andalso By =:= none end',
              caught_by: 'a_dead_owners_open_file_gives_back_what_it_held_test'),
    Fault.new(name: 'an owner that never forgets a walked node', file: OWNER,
              from: "{_, Fs1, T1} = callback(Module, forget, [Node], ok, Fs, T),\n                        {G#grant{fs = Fs1}, T1}",
              to: "_ = {Module, Node, Fs},\n                        {G, T}",
              caught_by: 'clunking_every_fid_frees_a_nameless_file_test'),
    Fault.new(name: 'a forget that leaves the node in walked', file: "#{APP}/erx_ramfs_core.erl",
              from: '            Tree1 = Tree#tree{walked = sets:del_element(Ino, Walked)},',
              to: '            Tree1 = Tree,',
              caught_by: 'clunking_every_fid_frees_a_nameless_file_test'),
    Fault.new(name: 'an open with no access that holds nothing', file: "#{APP}/erx_ramfs_core.erl",
              from: '{done, {ok, {Ino, none, false}}, opened(Ino, N, [], Stamp, Now, Tree)}',
              to: '{done, {ok, {Ino, none, false}}, Tree}',
              caught_by: 'an_open_with_no_access_holds_an_unlinked_file_test'),
    # A callback that calls a process of its own, as a tree process would be called:
    # a monitored keeper asked for each step and its answer awaited.
    Fault.new(name: 'a callback that calls a process of its own', file: "#{APP}/erx_ramfs.erl",
              from: '        {ok, Stamp} -> erx_ramfs_core:step(Request, Stamp, time_ns(), Tree);',
              to: '        {ok, Stamp} -> Keeper = spawn(fun() -> receive {From, R, _} -> From ! {R, ok} end end), ' \
                  'R = monitor(process, Keeper), Keeper ! {self(), R, Request}, ' \
                  'receive {R, ok} -> demonitor(R, [flush]) end, ' \
                  'erx_ramfs_core:step(Request, Stamp, time_ns(), Tree);',
              caught_by: 'each_request_is_one_message_each_way_test'),
    Fault.new(name: 'a grant that is not sensitive', file: "#{APP}/erx_ramfs_sup.erl",
              from: '    #{max_heap_size => heap_words(Cap), sensitive => true}.',
              to: '    #{max_heap_size => heap_words(Cap), sensitive => false}.',
              caught_by: 'the_supervisors_grant_hides_its_state_test'),
    Fault.new(name: 'a heap bound of the tree alone, without the reserve', file: "#{APP}/erx_ramfs_sup.erl",
              from: '    erx_fs:reserve_words(erx_ramfs, ceil(TreeBytes / erlang:system_info(wordsize))).',
              to: '    3 * ceil(TreeBytes / erlang:system_info(wordsize)).',
            caught_by: 'a_64_kib_tmp_serves_at_its_bounds_test'),
    # docs/design-tmp.md, "The heap bound": an owner that keeps each place a walk passes
    # through, as the chain of directories a fid once kept did, so what it holds grows with
    # its opens' depth.
    Fault.new(name: 'an owner that keeps the places its walks passed', file: OWNER,
              from: "            Kept = binary:copy(Name),\n            case tree(walk, [Dir, Kept], Step) of\n",
              to: "            Kept = binary:copy(Name),\n            put({passed, make_ref()}, {Dir, Kept}),\n" \
                  "            case tree(walk, [Dir, Kept], Step) of\n",
              caught_by: 'deep_fids_serve_at_their_bounds_test_'),
    Fault.new(name: "an open's name kept as the record carried it", file: OWNER,
              from: "            Kept = binary:copy(Name),\n", to: "            Kept = Name,\n",
              caught_by: 'carved_names_pin_nothing_test')
  ].freeze

  def test_the_cases_pass
    output, status = eunit({}, ErlangBuild.eunit_spec(TESTS))
    assert ErlangBuild.eunit_passed?(output, status), output
  end

  FAULTS.each_with_index do |fault, index|
    define_method(:"test_seeded_fault_#{index}_is_caught") do
      original = File.read(File.join(ROOT, fault.file))
      assert_equal 1, original.scan(fault.from).size, "#{fault.name}: passage not found once"
      output, status = eunit({ fault.file => original.sub(fault.from) { fault.to } },
                             ErlangBuild.eunit_spec(TESTS, fault.caught_by))
      refute status.success?, "#{fault.name}: the tests passed\n#{output}"
      assert_match(/#{Regexp.escape(fault.caught_by)}[^\n]*\*failed\*/, output, fault.name)
    end
  end

  private

  def eunit(replaced, spec)
    Dir.mktmpdir('erx-ramfs-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', RUN_DEADLINE.to_s, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec, scale_timeouts: TIMEOUT_SCALE),
                                chdir: work, stdin_data: '')
    end
  end
end
