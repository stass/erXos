# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_cmd_tty_tests.erl, a command's terminal calls
# (erx_cmd:tty/2, watch/1, read/2 and read/1 on the terminal, and open_tty/1) against a real
# terminal relay (docs/design-shell.md, "Interfaces"), compiled with warnings
# as errors on stock's emulator (ERX_ERL and ERX_ERLC, which make check
# supplies). Each seeded fault is a copy of one module with one rule broken,
# which must fail the cases that guard it.
class ErxCmdTtyTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CASES = %w[test/erlang/erx_cmd_tty_tests.erl].freeze
  DEADLINE = '120'
  SECRET_CASES = %w[a_secret_read_that_returns_test a_secret_read_that_fails_test
                    a_secret_read_killed_test a_secret_read_interrupted_test].freeze
  # A broken rule: the module, the text that keeps it there, what replaces it, and
  # the cases that must then fail.
  Fault = Data.define(:source, :text, :broken, :case_names)
  FAULTS = {
    # The console's hand-over keeps a job's echo off, so a secret read leaves the
    # next job's terminal silent after every exit path, an interrupt included.
    echo_left_off: Fault.new(source: 'erlang/apps/erx/src/erx_tty_modes.erl',
                             text: 'lflag => {[echo, echoctl, echoe, icanon, iexten, isig],',
                             broken: 'lflag => {[echoctl, echoe, icanon, iexten, isig],',
                             case_names: SECRET_CASES),
    # An open made under a tag other than the caller's job: the job's own
    # tcsetattr is a background job's, so the secret read never turns echo off.
    open_not_the_jobs: Fault.new(source: 'erlang/apps/erx_shell/src/erx_cmd.erl',
                                 text: 'erx_session_relay:open_reader(Relay, group_leader())',
                                 broken: 'erx_session_relay:open_reader(Relay, console)',
                                 case_names: %w[a_secret_read_that_returns_test a_background_open_stops_test]),
    # A terminal call that falls back to the session's terminal the context names,
    # where standard input is redirected and the command did not open it.
    falls_back_to_the_tty: Fault.new(source: 'erlang/apps/erx_shell/src/erx_cmd.erl',
                                     text: "terminal(\#{}) ->\n    none.",
                                     broken: "terminal(\#{tty := Relay} = Ctx) ->\n    terminal(Ctx\#{stdin := {terminal, Relay}});\n" \
                                             "terminal(\#{}) ->\n    none.",
                                     case_names: %w[not_a_terminal_test]),
    # The hand-over keeps the input a job left with echo off, so half a secret
    # typed for a read that still waits becomes the console line editor's keys.
    takeback_flush_removed: Fault.new(source: 'erlang/apps/erx_session/src/erx_session_relay_core.erl',
                                      text: "job_leaves({job, _, _, _}, _Next, Core) ->\n    drop_unseen(Core);",
                                      broken: "job_leaves({job, _, _, _}, _Next, Core) ->\n    Core;",
                                      case_names: %w[a_secret_read_left_waiting_test]),
    # A reader's end keeps the input it left with echo off, so the line's next
    # command reads half a secret.
    reader_end_flush_removed: Fault.new(source: 'erlang/apps/erx_session/src/erx_session_relay_core.erl',
                                        text: '_HolderReads -> drop_unseen(Core)',
                                        broken: '_HolderReads -> Core',
                                        case_names: %w[a_killed_secret_read_leaves_nothing_for_its_line_test])
  }.freeze

  def test_the_cases_pass
    output, status = eunit({})
    assert ErlangBuild.eunit_passed?(output, status), output
  end

  FAULTS.each_key do |name|
    define_method(:"test_fault_#{name}_fails") { assert_fault_fails(name) }
  end

  private

  def assert_fault_fails(name)
    fault = FAULTS.fetch(name)
    source = File.binread(File.join(ROOT, fault.source))
    assert_equal 1, source.scan(fault.text).size, "#{fault.source} must hold #{fault.text.inspect} once"

    output, status = eunit(fault.source => source.sub(fault.text) { fault.broken })
    refute status.success?, output
    fault.case_names.each { |case_name| assert_match(/#{case_name}\S*\.\.\.\*failed\*/, output) }
  end

  def eunit(replaced)
    Dir.mktmpdir('erx-cmd-tty-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_session erx_shell], tests: CASES, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval('erx_cmd_tty_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end
