# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/native_task'
require_relative '../../tools/fuzz/bench_line'

# The native-task suite's share case is judged by the benchmarks' WINDOW reader: a serial
# log holding one sealed line per window and spinner passes, and a spinner that made no
# pass in a window fails the case, naming both.
class NativeTaskShareTest < Minitest::Test
  Task = Erx::NativeTask

  def serial(passes)
    (0...Task::SHARE_WINDOWS).flat_map do |window|
      (0...Task::SHARE_SPINNERS).map do |spinner|
        Erx::BenchLineFuzz.window_line(window: window, worker: spinner, iterations: passes.call(window, spinner))
      end
    end.join("\r\n")
  end

  def test_every_spinner_running_in_every_window_passes
    assert_nil Task.judge_share(serial(->(window, spinner) { 1000 + window + spinner }))
  end

  def test_an_idle_spinner_fails_the_case
    idle = serial(->(window, spinner) { window == 1 && spinner == 2 ? 0 : 1000 })
    error = assert_raises(Erx::Error) { Task.judge_share(idle) }
    assert_equal 'share: spinner 2 made no pass in window 1', error.message
  end
end
