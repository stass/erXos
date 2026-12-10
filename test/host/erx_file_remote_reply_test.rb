# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# prim_file's client over file records: test/erlang/erx_file_remote_tests.erl runs on
# stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies) against a stand-in
# owner built on erx_fs_owner, of the caller's own domain and of another reached
# through erx_file_sender, and against the seeded fault of
# docs/design-file-requests.md#tests, where the named case, run alone, must fail.
class ErxFileRemoteReplyTest < Minitest::Test
  APPLICATIONS = %w[erx_files erx].freeze
  TESTS = %w[
    test/erlang/stand_in/erx_dist.erl
    test/erlang/erx_fs_owner_test_tree.erl
    test/erlang/erx_file_remote_tests.erl
  ].freeze
  CLIENT = 'otp/erts/preloaded/src/erx_file_remote.erl'

  Fault = Data.define(:name, :from, :to, :caught_by)

  FAULTS = [
    Fault.new(name: "a reply's count taken without checking it against what was asked",
              from: "    case erx_file_grammar:decode_reply(owner, Record, Reply) of\n",
              to: "    case {ok, Reply} of\n",
              caught_by: 'a_count_past_what_was_asked_is_eio_test')
  ].freeze

  def test_the_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  FAULTS.each_with_index do |fault, index|
    define_method(:"test_seeded_fault_#{index}_is_caught") do
      original = File.read(File.join(ErlangBuild::ROOT, CLIENT))
      assert_equal 1, original.scan(fault.from).size, "#{fault.name}: passage not found once"
      output, status = eunit({ CLIENT => original.sub(fault.from) { fault.to } }, only: fault.caught_by)
      refute status.success?, "#{fault.name}: the tests passed\n#{output}"
      assert_match(/#{Regexp.escape(fault.caught_by)}[^\n]*\*(?:failed|timed out)\*/, output, fault.name)
    end
  end

  private

  def eunit(replaced, only: nil)
    Dir.mktmpdir('erx-file-remote-reply') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval(ErlangBuild.eunit_spec(TESTS, only)),
                                chdir: work, stdin_data: '')
    end
  end
end
