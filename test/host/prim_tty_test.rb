# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/otp_eunit'

# Runs the EUnit cases of prim_tty's differences from stock against the tree's prim_tty,
# otp/lib/kernel/src/prim_tty.erl, loaded over the kernel's once the emulator has started:
# test/erlang/prim_tty_caret_tests.erl and test/erlang/prim_tty_wrap_tests.erl.
class PrimTtyTest < Minitest::Test
  SOURCES = %w[otp/lib/kernel/src/prim_tty.erl].freeze

  def test_control_characters_are_shown_in_caret_notation_by_the_trees_prim_tty
    assert_eunit_passes 'test/erlang/prim_tty_caret_tests.erl'
  end

  def test_a_line_filling_its_last_column_shows_once_by_the_trees_prim_tty
    assert_eunit_passes 'test/erlang/prim_tty_wrap_tests.erl'
  end

  private

  def assert_eunit_passes(test)
    Dir.mktmpdir('erx-prim-tty') do |work|
      result = OtpEunit.run(work, sources: SOURCES, test: test, late: SOURCES)
      assert result.passed, result.output
    end
  end
end
