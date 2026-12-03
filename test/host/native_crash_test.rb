# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/native_crash'
require_relative 'root_fault_log_helper'

# NativeCrash.judge against logs as the crash suite's guests write them, built from
# each case: each log agrees with its own case, and a log held to another case, or
# changed, is refused for the right reason.
class NativeCrashTest < Minitest::Test
  PLATFORM = Erx::Platform.development(File.expand_path('../..', __dir__))
  CASES = Erx::NativeCrash::CASES.to_h { |kase| [kase.name, kase] }.freeze
  # Fiasco's fault word for each case's touch.
  CAUSES = { 'decommitted' => RootFaultLog::READ, 'read_only_write' => RootFaultLog::READ_ONLY_WRITE,
             'other_thread' => RootFaultLog::READ, 'trap' => RootFaultLog::TRAP }.freeze

  # The kernel's lines after the root's own reset line: its stop names the root's end
  # and the record's address, and it resets.
  def kernel_end(cause) = "erx: kernel stop: the root task's end: #{cause}, its record at 0x4000ab000\r\nerx: end reset\r\n"

  # The guest's address line, then the record of its touch: a memory case's at the
  # touched page, the trap's at address 0, as test/guest/native_crash prints them;
  # each case's pc is its own. Then the kernel's end. The halt case's record is its
  # exit, with the guest's status.
  def log(name, status: Erx::NativeCrash::HALT_STATUS)
    kase = CASES.fetch(name)
    return halt_log(status) if name == 'halt'

    address = kase.kind == Erx::NativeCrash::MEMORY ? RootFaultLog::TOUCHED : 0
    RootFaultLog.log(kind: kase.kind, cause: CAUSES.fetch(name), pc: PLATFORM.ram_first + RootFaultLog::PC_ABOVE_RAM + 4 * kase.number,
                     address: address, before: format("erx: crash: address %016x\r\n", address)) + kernel_end('fault')
  end

  def halt_log(status)
    record = Erx::CrashFrameFuzz.full_record(cause: :halt, fault: { 'kind' => Erx::NativeCrash::EXIT, 'status' => status },
                                             text: "root task halt")
    "erx: crash: address #{'0' * 16}\r\n#{Erx::CrashFrameFuzz.frame_of(record).gsub("\n", "\r\n")}erx: end reset\r\n" \
      "#{kernel_end('halt')}"
  end

  def refusal(serial, name)
    assert_raises(Erx::Error) { Erx::NativeCrash.judge(serial, CASES.fetch(name), ram_first: PLATFORM.ram_first) }.message
  end

  def test_each_log_agrees_with_its_own_case
    CASES.each do |name, kase|
      fault = Erx::NativeCrash.judge(log(name), kase, ram_first: PLATFORM.ram_first)
      assert_equal kase.kind, fault.fetch('kind'), name
    end
  end

  def test_a_read_held_to_the_write_case_disagrees_on_the_access
    assert_match(/disagree/, refusal(log('decommitted'), 'read_only_write'))
    assert_match(/access/, refusal(log('decommitted'), 'read_only_write'))
  end

  def test_a_write_held_to_the_read_case_disagrees_on_the_access
    assert_match(/access/, refusal(log('read_only_write'), 'decommitted'))
  end

  def test_a_halt_with_another_status_disagrees_on_the_status
    assert_match(/status/, refusal(log('halt', status: 8), 'halt'))
  end

  def test_a_halt_held_to_a_fault_case_disagrees_on_the_cause
    assert_match(/cause/, refusal(log('halt'), 'trap'))
  end

  def test_a_root_end_the_kernel_did_not_take_is_refused
    assert_match(/did not take the root's end/, refusal(log('trap').sub(/^erx: kernel stop: [^\n]*\n/n, ''), 'trap'))
  end

  def test_a_kernel_stop_that_names_another_cause_is_refused
    assert_match(/names cause halt, not fault/, refusal(log('trap').sub("end: fault,", 'end: halt,'), 'trap'))
  end

  def test_a_root_fault_that_powered_off_is_refused
    powered_off = log('trap').sub(/erx: end reset\r*\n\z/n, "erx: end off\r\n")
    refute_equal log('trap'), powered_off
    assert_match(/did not end by a reset/, refusal(powered_off, 'trap'))
  end

  def test_a_trap_held_to_a_memory_case_disagrees_on_the_kind
    assert_match(/kind/, refusal(log('trap'), 'decommitted'))
  end

  def test_a_memory_fault_held_to_the_trap_case_disagrees_on_the_kind
    assert_match(/kind/, refusal(log('decommitted'), 'trap'))
  end

  def test_an_address_other_than_the_guests_disagrees
    changed = log('decommitted').sub(/address [0-9a-f]{16}/n, 'address 0000000000001000')
    assert_match(/address/, refusal(changed, 'decommitted'))
  end

  def test_a_log_without_the_guests_address_is_refused
    assert_match(/no address line/, refusal(log('decommitted').sub(/\Aerx: crash: address [^\n]*\n/n, ''), 'decommitted'))
  end

  def test_a_log_without_a_frame_is_refused
    address_only = log('decommitted').lines.first
    assert_match(/absent/, refusal(address_only, 'decommitted'))
  end

  def test_a_guest_that_reports_an_uncaught_touch_is_refused_with_its_line
    serial = "erx: crash: UNCAUGHT touch returned\r\n#{log('decommitted')}"
    assert_match(/erx: crash: UNCAUGHT/, refusal(serial, 'decommitted'))
  end
end
