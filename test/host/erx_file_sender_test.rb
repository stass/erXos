# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/generated'

# A domain's sender (docs/design-file-requests.md, "Crossings" and "Admission"):
# test/erlang/erx_file_sender_tests.erl, the core against a model of its callers and owners
# and the process against stand-in owners, run on stock's emulator (ERX_ERL and ERX_ERLC,
# which make check supplies). Each fault of FAULTS replaces one passage of the core or the
# process, and the one case it names, run alone, must fail.
class ErxFileSenderTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The generated erx_file_grammar and erx_abi.hrl are in build/gen.
  Erx::Generated.ensure(root: ROOT)
  CORE = 'erlang/apps/erx/src/erx_file_sender_core.erl'
  SENDER = 'erlang/apps/erx/src/erx_file_sender.erl'
  TESTS = %w[test/erlang/erx_file_sender_tests.erl].freeze

  Fault = Data.define(:name, :file, :from, :to, :caught_by)
  FAULTS = [
    # The pools kept for each caller: each sends file_records records to one owner, which
    # holds them all and answers eagain to the rest.
    Fault.new(name: 'a count kept per caller', file: CORE,
              from: '    finish(admit(#entry{owner = Owner, record = Record, to = {Caller, Ref}}, Domain, Core1)).',
              to: '    finish(admit(#entry{owner = Owner, record = Record, to = {Caller, Ref}}, {Domain, Caller}, Core1)).',
              caught_by: 'one_count_of_work_entries_test'),
    # A cancelled lock's wait entry freed before its owner answers it: the next waiting
    # lock comes on an entry whose row the owner still holds, and is answered eagain.
    Fault.new(name: 'an entry freed at its cancel', file: CORE,
              from: '            emit({send, Owner, {cancel, element(2, Record)}}, put_peer(Domain, Peer1, Core))',
              to: '            {_, Core1} = free(Domain, wait, Entry, owner_done(Owner, put_peer(Domain, Peer1, Core))), ' \
                  'emit({send, Owner, {cancel, element(2, Record)}}, Core1)',
              caught_by: 'one_count_of_work_entries_test'),
    # An owner's end that keeps its entries: their callers are never answered, and a
    # record queued for another owner of the domain is never sent.
    Fault.new(name: "entries kept after the owner's end", file: CORE,
              from: '            {Freed, Core1} = lists:mapfoldl(fun({Name, Entry}, C) -> ' \
                    "free(Domain, Name, Entry, C) end,\n" \
                    '                                            Core#core{owners = maps:remove(Owner, Owners)}, Keys),',
              to: '            {Freed, Core1} = {[], Core#core{owners = maps:remove(Owner, Owners)}}, _ = Keys,',
              caught_by: 'an_owners_end_test'),
    # A record for an owner of the sender's own domain, whose reply no envelope brings.
    Fault.new(name: "a record for the sender's own domain sent", file: SENDER,
              from: '    case DomainOf(self()) of', to: '    case none of',
              caught_by: 'an_owner_of_the_own_domain_test'),
    # The sender without async_dist, which a busy connection would suspend.
    Fault.new(name: 'the sender run without async_dist', file: SENDER,
              from: 'process_flag(async_dist, true),', to: 'process_flag(async_dist, false),',
              caught_by: 'no_stopped_server_holds_the_sender_test')
  ].freeze

  def test_the_cases_pass
    output = eunit_output('erx_file_sender_tests', deadline: 300)
    assert output.fetch(:passed), output.fetch(:text)
  end

  # The async_dist seed is caught by the flag alone: one node has no connection to make busy, so the
  # suspension itself is the programs suite's half of the row.
  def test_the_cases_catch_each_seeded_fault
    FAULTS.each do |fault|
      source = File.read(File.join(ROOT, fault.file))
      assert_includes source, fault.from, fault.name
      spec = ErlangBuild.eunit_spec(TESTS, fault.caught_by)
      output = eunit_output(spec, deadline: 120, replaced: { fault.file => source.sub(fault.from, fault.to) })
      refute output.fetch(:passed), "#{fault.name} passed:\n#{output.fetch(:text)}"
      assert_match(/\*(failed|timed out)\*/, output.fetch(:text), fault.name)
    end
  end

  private

  # Compiles erx and the cases, with any source replaced, and runs spec (a test module, or
  # the one case ErlangBuild.eunit_spec names): whether it passed, and the run's text.
  def eunit_output(spec, deadline:, replaced: {})
    Dir.mktmpdir('erx-file-sender-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx], tests: TESTS, replaced: replaced)
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', deadline.to_s, ENV.fetch('ERX_ERL'),
                                                 '-noshell', '-pa', work, '-eval', ErlangBuild.eunit_eval(spec),
                                                 chdir: work, stdin_data: '')
      { passed: status.success?, text: output }
    end
  end
end
