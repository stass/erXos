# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# The owner's record core: test/erlang/erx_fs_owner_tests.erl runs on stock's emulator
# (ERX_ERL and ERX_ERLC, which make check supplies) against erx_fs_owner as it is, and
# against each seeded fault of docs/design-file-requests.md#tests, where the named case,
# run alone, must fail.
class ErxFsOwnerTest < Minitest::Test
  APPLICATIONS = %w[erx_files].freeze
  TESTS = %w[
    test/erlang/erx_fs_owner_test_tree.erl
    test/erlang/erx_fs_owner_tests.erl
  ].freeze
  OWNER = 'erlang/apps/erx_files/src/erx_fs_owner.erl'

  Fault = Data.define(:name, :from, :to, :caught_by)

  # Each fault replaces one passage of the owner; the case named in caught_by must fail.
  FAULTS = [
    Fault.new(name: "a keeper that is the owner itself waited on, so its record is never answered",
              from: 'when is_pid(Keeper), Keeper =/= Shell ->', to: 'when is_pid(Keeper) ->',
              caught_by: 'a_keeper_that_is_the_owner_is_answered_eio_test'),
    Fault.new(name: 'a record past the limit dropped instead of answered eagain',
              from: '{[{send_once, From, Tag, {error, eagain}}], Owner#owner{refused = Refused + 1}};',
              to: '{[], Owner#owner{refused = Refused + 1}};',
              caught_by: 'a_record_past_the_owners_limit_test'),
    Fault.new(name: "a grant row looked up by the domain and the tree, not the record's number",
              from: "        \#{No := #grant{domain = Domain} = Grant} -> Grant;\n        \#{} -> refuse(eacces)",
              to: "        _ -> case [G || _ := #grant{domain = D} = G <- Grants, D =:= Domain] of\n" \
                  "                 [Grant | _] -> Grant;\n                 [] -> refuse(eacces)\n             end",
              caught_by: 'grants_are_their_domains_test'),
    Fault.new(name: 'the operation run at the start after a walk that stopped',
              from: '{stopped, Reply, Step1} -> {{reply, Reply}, Step1}',
              to: '{stopped, _Reply, Step1} -> Op(Start, Step1)',
              caught_by: 'a_stopped_walk_runs_nothing_test'),
    Fault.new(name: 'a remove by the walked name without its check',
              from: "how = {path, {Dir, Name}}} = Open}, Step) ->\n    case still_named(Dir, Name, Qid, Step) of",
              to: "how = {path, {Dir, Name}}} = Open}, Step) ->\n    case {ok, Step} of",
              caught_by: 'remove_checks_its_walked_name_test'),
    Fault.new(name: "a local caller's end ends every open of its domain, not only those it made",
              from: '#open{grant = No, opener = By} = Open, O) when By =:= Caller ->',
              to: '#open{grant = No, opener = By} = Open, O) when is_pid(By) ->',
              caught_by: 'a_local_open_serves_its_whole_domain_test'),
    Fault.new(name: 'a local caller watched only while it has opens, so a read it left held takes the next line',
              from: 'maps:merge(#{From => 0 || _ := #row{from = From} <- Rows}, Openers)',
              to: 'maps:merge(#{}, Openers)',
              caught_by: 'a_local_callers_held_read_ends_with_it_test'),
    Fault.new(name: 'a close that leaves the reads its keeper holds on the open unsettled',
              from: 'not is_map_key(element(3, Record), Opens)',
              to: 'not is_map_key(element(3, Record), Opens) andalso false',
              caught_by: 'a_close_settles_the_reads_held_on_its_open_test')
  ].freeze

  def test_the_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  FAULTS.each_with_index do |fault, index|
    define_method(:"test_seeded_fault_#{index}_is_caught") do
      original = File.read(File.join(ErlangBuild::ROOT, OWNER))
      assert_equal 1, original.scan(fault.from).size, "#{fault.name}: passage not found once"
      output, status = eunit({ OWNER => original.sub(fault.from) { fault.to } }, only: fault.caught_by)
      refute status.success?, "#{fault.name}: the tests passed\n#{output}"
      assert_match(/#{Regexp.escape(fault.caught_by)}[^\n]*\*(?:failed|timed out)\*/, output, fault.name)
    end
  end

  private

  def eunit(replaced, only: nil)
    Dir.mktmpdir('erx-fs-owner-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval(ErlangBuild.eunit_spec(TESTS, only)),
                                chdir: work, stdin_data: '')
    end
  end
end
