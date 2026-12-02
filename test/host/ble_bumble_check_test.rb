# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'json'
require 'minitest/autorun'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/gatt_decl'
require_relative '../../tools/lib/erx/ble_bumble_check'

# The verdicts of tools/ble_bumble_check.rb on what test/bt/board_peer.py reports:
# the peer's lines read strictly, the discovered table judged against abi/gatt's
# declarations, the advertised UUIDs against the table's advertise services, and a
# run that stopped early shown as failed. TABLE is the table the Pi 4 served to
# the peer (2026-11-23) under SERVED, the served set it was recorded under.
class BleBumbleCheckTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Check = Erx::BleBumbleCheck
  NUS = '6e400001-b5a3-f393-e0a9-e50e24dcca9e'
  TABLE = [
    { 'uuid' => '1800', 'characteristics' => [{ 'uuid' => '2a00', 'properties' => 2, 'descriptors' => [] },
                                              { 'uuid' => '2a01', 'properties' => 2, 'descriptors' => [] }] },
    { 'uuid' => '1801', 'characteristics' => [{ 'uuid' => '2a05', 'properties' => 32, 'descriptors' => ['2902'] }] },
    { 'uuid' => NUS, 'characteristics' => [
      { 'uuid' => '6e400002-b5a3-f393-e0a9-e50e24dcca9e', 'properties' => 12, 'descriptors' => [] },
      { 'uuid' => '6e400003-b5a3-f393-e0a9-e50e24dcca9e', 'properties' => 16, 'descriptors' => ['2902'] }
    ] }
  ].freeze
  SERVED = %w[nus].freeze

  def self.schema = @schema ||= Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT))
  def self.declared = @declared ||= Check.served(Erx::GattDecl.services(root: ROOT, schema: schema), SERVED)

  def lines(*objects) = objects.map { |object| "#{JSON.generate(object)}\n" }.join

  def passed(name) = { 'step' => name, 'status' => 'passed', 'detail' => 'as the peer saw it' }

  def run_lines(table: TABLE, advertised: [NUS], done: true, extra: [])
    lines(passed('scan'), { 'fact' => 'advertised', 'uuids' => advertised }, passed('connect'), passed('exchange MTU'),
          passed('discover'), { 'fact' => 'table', 'services' => table }, *extra, passed('pairing request'),
          passed('disconnect'), *(done ? [{ 'done' => true }] : []))
  end

  def verdicts(text, run_state: 'succeeded')
    Check.steps(Check.read_report(text), run_state: run_state,
                                         expected: Check.expected_table(self.class.declared, schema: self.class.schema),
                                         advertise: Check.advertised_uuids(self.class.declared))
  end

  def status_of(steps, name) = steps.find { |step| step.name == name }&.status

  def test_the_peer_expects_the_level_each_readable_characteristic_declares
    bondcheck = Check.served(Erx::GattDecl.services(root: ROOT, schema: self.class.schema), %w[bondcheck])
    assert_equal({ 'eb417d8e-58b1-4f45-b9f5-e9e24e229b0f/eb417d8f-58b1-4f45-b9f5-e9e24e229b0f' => 'encrypted',
                   'eb417d8e-58b1-4f45-b9f5-e9e24e229b0f/eb417d90-58b1-4f45-b9f5-e9e24e229b0f' => 'authenticated',
                   'eb417d8e-58b1-4f45-b9f5-e9e24e229b0f/eb417d91-58b1-4f45-b9f5-e9e24e229b0f' => 'bonded' },
                 Check.read_levels(bondcheck))
    assert_empty Check.read_levels(self.class.declared), 'nus declares no read'
  end

  def test_the_served_table_and_its_advertising_pass
    steps = verdicts(run_lines)
    assert_equal ['scan', 'connect', 'exchange MTU', 'discover', 'table as declared', 'advertised services',
                  'pairing request', 'disconnect'], steps.map(&:name)
    assert_equal ['passed'], steps.map(&:status).uniq
    assert_equal 0, Check.exit_status(steps)
  end

  # Seeded faults: a characteristic whose properties lose write, a CCCD missing,
  # and a service out of the declared order each fail the table step.
  def test_a_table_unlike_the_declarations_fails
    nus = TABLE.last
    lost_write = nus.merge('characteristics' => [nus['characteristics'].first.merge('properties' => 4),
                                                 nus['characteristics'].last])
    no_cccd = nus.merge('characteristics' => [nus['characteristics'].first,
                                              nus['characteristics'].last.merge('descriptors' => [])])
    [TABLE[0..1] + [lost_write], TABLE[0..1] + [no_cccd], [TABLE[2], TABLE[0], TABLE[1]], TABLE[0..1]].each do |table|
      steps = verdicts(run_lines(table: table))
      assert_equal 'failed', status_of(steps, 'table as declared'), table.inspect
      assert_equal 1, Check.exit_status(steps)
    end
  end

  def test_advertising_without_the_advertise_services_fails
    steps = verdicts(run_lines(advertised: []))
    assert_equal 'failed', status_of(steps, 'advertised services')
    assert_match(/advertises none; the served services that say advertise are #{NUS}/o,
                 steps.find { |step| step.name == 'advertised services' }.detail)
  end

  def test_a_run_without_its_done_line_fails
    steps = verdicts(run_lines(done: false), run_state: 'timed_out')
    assert_equal Check::Step.new(name: 'peer', status: 'failed', detail: 'stopped after disconnect; its run timed_out'),
                 steps.last
  end

  # A done line vouches for nothing: a finished run that left out a step, a fact,
  # or whose peer did not end succeeded, fails for each.
  def test_a_finished_run_missing_what_it_reports_fails
    bare = verdicts(lines({ 'done' => true }))
    assert_equal [*Check::REQUIRED_STEPS, 'table as declared', 'advertised services'], bare.map(&:name)
    assert_equal ['failed'], bare.map(&:status).uniq
    no_table = verdicts(run_lines.lines.grep_v(/"fact":"table"/).join)
    assert_equal 'failed', status_of(no_table, 'table as declared')
    killed = verdicts(run_lines, run_state: 'failed')
    assert_equal Check::Step.new(name: 'peer', status: 'failed', detail: 'its run failed'), killed.last
    assert_equal 1, Check.exit_status(killed)
  end

  def test_unsupported_passes_and_timed_out_fails
    unsupported = run_lines(extra: [{ 'step' => 'notification', 'status' => 'unsupported', 'detail' => 'no app' }])
    timed_out = run_lines(extra: [{ 'step' => 'notification', 'status' => 'timed out', 'detail' => 'none' }])
    assert_equal 0, Check.exit_status(verdicts(unsupported))
    assert_equal 1, Check.exit_status(verdicts(timed_out))
  end

  def test_lines_not_of_the_peer_are_refused
    ["[1]\n", lines({ 'step' => 'scan', 'status' => 'fabricated', 'detail' => '' }),
     lines({ 'step' => 'scan', 'status' => 'passed', 'detail' => '', 'extra' => 1 }),
     lines({ 'done' => true }, { 'done' => true }),
     lines({ 'fact' => 'table', 'services' => [{ 'uuid' => '1800', 'characteristics' => [{ 'uuid' => 1 }] }] }),
     lines({ 'step' => 'x' * 513, 'status' => 'passed', 'detail' => '' }),
     lines({ 'fact' => 'advertised', 'uuids' => [] }, { 'fact' => 'advertised', 'uuids' => [] })].each do |text|
      assert_raises(Erx::BleBumbleCheck::ResultError) { Check.read_report(text) }
    end
    assert_raises(Erx::Error) { Check.read_report("{\"done\": tru\n") }
  end

  def test_a_service_abi_gatt_does_not_declare_is_refused
    error = assert_raises(Erx::Error) { Check.served(self.class.declared, %w[nus nope]) }
    assert_match(/abi\/gatt declares no service nope/, error.message)
  end

  def test_uuids_are_spelled_as_abi_gatt_spells_them
    assert_equal '2a00', Check.spelling(Erx::GattDecl::Uuid.new(bits: 16, value: 0x2a00))
    assert_equal NUS, Check.spelling(Erx::GattDecl::Uuid.new(bits: 128, value: 0x6e400001_b5a3_f393_e0a9_e50e24dcca9e))
  end
end
