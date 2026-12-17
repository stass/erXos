# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/app_cells'

# The runtime cell's answer from root's Erlang shell (AppCells.check_runtime_cost): both
# fixture packages started and logged, and the jit session's cost beyond the emu
# session's under JIT_EXTRA_BOUND. Nothing boots here.
class AppCellsTest < Minitest::Test
  Cells = Erx::AppCells
  BOUND = Cells::JIT_EXTRA_BOUND

  def answer(emu, jit) = "erx_runtime: {#{emu.join(',')}} {#{jit.join(',')}}\r\n"

  def test_a_jit_session_within_the_bound_of_the_emu_sessions_cost_passes
    Cells.check_runtime_cost(answer(['ok', true, 30 << 20], ['ok', true, (30 << 20) + BOUND - 1]))
  end

  def test_a_jit_session_past_the_bound_or_a_start_that_failed_is_refused
    [answer(['ok', true, 30 << 20], ['ok', true, (30 << 20) + BOUND]),
     answer(['ok', true, 0], ['{error,enoent}', false, 0]),
     answer(['ok', false, 0], ['ok', true, 0])].each do |line|
      assert_raises(Erx::Error, line) { Cells.check_runtime_cost(line) }
    end
  end

  # The typed expression's echo reaches the serial log, which check_runtime scans for
  # the sessions' lines: no text of it may read as one, or as the answer.
  def test_the_typed_expression_reads_as_no_session_line_and_no_answer
    refute_match Cells::FLAVOR, "#{Cells::RUNTIME_EXPRESSION}\n"
    refute_match Cells::RUNTIME_ANSWER, "#{Cells::RUNTIME_EXPRESSION}\n"
    assert_includes Cells::RUNTIME_EXPRESSION, '<<"flavoremu">>'
    assert_includes Cells::RUNTIME_EXPRESSION, '<<"flavorjit">>'
  end
end
