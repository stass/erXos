# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/raspi4b_shell'

# The raspi4b suite's decision of which configured domains the serial log
# still lacks the expected line of (Raspi4bShell.missing_lines), which the
# system's Erlang shell waits on before it halts the machine: a domain whose
# line the log holds is not missing, one whose line has not come yet is, and
# a domain with no expected line fails the run rather than pass unchecked.
class Raspi4bConfiguredTest < Minitest::Test
  SHELL = Erx::Raspi4bShell

  def record(text) = "#3 21.912345 debug space 7: #{text}\r\n"

  def display_line = record(SHELL::DRIVER_LINE)
  def bt_line = record("#{SHELL::BT_HCI_END}0.81.0>, reason: line_reset_refused")
  def wifi_line = record('erx_bwfm: attach refused: {device,{status,{power,off}}}')

  def test_a_domain_whose_line_has_not_come_is_missing
    assert_equal %w[bt], SHELL.missing_lines(display_line, names: %w[display bt])
  end

  def test_no_domain_is_missing_once_every_line_has_come
    assert_empty SHELL.missing_lines(display_line + bt_line, names: %w[display bt])
  end

  # The writer's end before the bring-up reset the line, and the core's final verdict on
  # a timed-out reset, are not the expected line.
  def test_other_bluetooth_records_are_not_the_expected_line
    [record("error: label: {gen_server,terminate}, name: erx_bt_line_tx, process: <0.81.0>, reason: line_write"),
     record('bluetooth: the controller is unusable, {line_reset_refused,etimedout}; not restarted'),
     record("#{SHELL::BT_HCI_END}0.81.0>, reason: line_reset_refused_later")].each do |line|
      assert_equal %w[bt], SHELL.missing_lines(display_line + line, names: %w[display bt]), line
    end
  end

  def test_the_wifi_domains_refused_attach_is_its_line
    assert_empty SHELL.missing_lines(display_line + wifi_line, names: %w[display wifi])
  end

  # The chip process's end on a card that does not answer CMD5, and a refused attach for a
  # reason other than the bus power the model's controller clears, are not the expected line.
  def test_other_wifi_records_are_not_the_expected_line
    [record("erx_bwfm: no card answers CMD5; open board facts: F1, the slot's pins at handover; " \
            "F2, WL_REG_ON at handover; F4, the controller's base clock"),
     record('erx_bwfm: attach refused: {device,timeout}'),
     record('erx_bwfm: attach refused: {device,{status,{power,off}}} later')].each do |line|
      assert_equal %w[wifi], SHELL.missing_lines(display_line + line, names: %w[display wifi]), line
    end
  end

  def test_a_domain_with_no_expected_line_fails
    error = assert_raises(Erx::Error) { SHELL.missing_lines(display_line, names: %w[display serial]) }
    assert_match(/configured domain serial has no expected line/, error.message)
  end
end
