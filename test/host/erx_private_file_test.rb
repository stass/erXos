# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_private_file_tests.erl, the cases of erx_private_file (the one way
# a private file reaches a medium: a host key, a bonding store, a copy of a user's keys),
# compiled from source on stock's emulator (ERX_ERL and ERX_ERLC). Then each seeded fault,
# applied to a copy of the module, must fail the case named for it: the file not made
# 0600 before its first byte, the directory not narrowed, the temporary opened where a
# name is already, its bytes not synced, the directory not synced after the rename, a
# failed install's file left, a planted name removed on its refusal, stale names
# removed by any ".new." name or not removed.
class ErxPrivateFileTest < Minitest::Test
  APPLICATIONS = %w[erx].freeze
  TESTS = %w[test/erlang/erx_private_file_tests.erl].freeze
  MODULE = 'erlang/apps/erx/src/erx_private_file.erl'
  DEADLINE_SECONDS = '300'
  Seed = Data.define(:fault, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'the file not narrowed to 0600, so the umask decides who reads it',
             anchor: "                  ok ?= called(change_mode, Temporary, kept_modes(file:change_mode(Temporary, 8#600))),\n",
             replacement: '',
             catching_case: 'install_calls_are_in_order_test'),
    Seed.new(fault: 'the file made 0600 after its bytes are written',
             anchor: "                  ok ?= called(change_mode, Temporary, kept_modes(file:change_mode(Temporary, 8#600))),\n" \
                     "                  ok ?= called(write, Temporary, file:write(Device, Bytes)),\n",
             replacement: "                  ok ?= called(write, Temporary, file:write(Device, Bytes)),\n" \
                          "                  ok ?= called(change_mode, Temporary, kept_modes(file:change_mode(Temporary, 8#600))),\n",
             catching_case: 'install_calls_are_in_order_test'),
    Seed.new(fault: 'the directory left as wide as it was',
             anchor: 'kept_modes(file:change_mode(Dir, 8#700))',
             replacement: 'kept_modes(file:change_mode(Dir, 8#755))',
             catching_case: 'a_wider_directory_is_narrowed_test'),
    Seed.new(fault: 'the temporary file opened where a name is already, so a planted link is followed',
             anchor: '[write, exclusive, binary]',
             replacement: '[write, binary]',
             catching_case: 'a_planted_name_is_refused_test'),
    Seed.new(fault: 'the bytes not synced before the rename',
             anchor: "                  called(sync, Temporary, file:sync(Device))\n",
             replacement: "                  ok\n",
             catching_case: 'install_calls_are_in_order_test'),
    Seed.new(fault: "the directory not synced after the rename, so a power cut loses the name",
             anchor: "                unsynced(synced_dir(Dir));",
             replacement: "                ok;",
             catching_case: 'install_calls_are_in_order_test'),
    Seed.new(fault: "a failed install's file left behind",
             anchor: "                _ = file:delete(Temporary),\n",
             replacement: '',
             catching_case: 'a_failed_install_leaves_no_temporary_test'),
    Seed.new(fault: 'a refused planted name deleted with the failed install',
             anchor: "        {ok, Device} ?= called(open, Temporary, file:open(Temporary, [write, exclusive, binary])),",
             replacement: "        {ok, Device} ?= case file:open(Temporary, [write, exclusive, binary]) of\n" \
                          "                            {error, _} = Refused -> _ = file:delete(Temporary), Refused;\n" \
                          "                            Opened -> Opened\n" \
                          "                        end,",
             catching_case: 'a_planted_name_is_refused_test'),
    Seed.new(fault: 'every name with .new. removed, another file\'s included',
             anchor: "string:prefix(Listed, [Name, ?NEW_SUFFIX])",
             replacement: "case string:split(Listed, ?NEW_SUFFIX, trailing) of [_, Digits] -> Digits; _ -> nomatch end",
             catching_case: 'stale_removed_touches_only_its_pattern_test'),
    Seed.new(fault: 'a number with another character taken for one',
             anchor: "Number =/= \"\" andalso lists:all(fun(Digit) -> Digit >= $0 andalso Digit =< $9 end, Number)",
             replacement: 'Number =/= ""',
             catching_case: 'stale_removed_touches_only_its_pattern_test'),
    Seed.new(fault: 'stale temporaries not removed',
             anchor: '[Listed || Listed <- Names, is_temporary(Name, Listed)]',
             replacement: '[Listed || Listed <- Names, is_temporary(Name, Listed), false]',
             catching_case: 'stale_removed_touches_only_its_pattern_test')
  ].freeze

  def test_cases_pass_under_eunit
    output, status = run_cases({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      source = File.binread(File.join(ErlangBuild::ROOT, MODULE))
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ MODULE => source.sub(seed.anchor) { seed.replacement } }, only: seed.catching_case)
      refute status.success?, "#{seed.fault}: the case passed"
      assert_match(/#{Regexp.escape(seed.catching_case)}[^\n]*\*failed\*/, output, seed.fault)
    end
  end

  private

  def run_cases(replaced, only: nil)
    Dir.mktmpdir('erx-private-file-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(ErlangBuild.eunit_spec(TESTS, only)),
                                chdir: work, stdin_data: '')
    end
  end
end
