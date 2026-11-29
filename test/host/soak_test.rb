# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/soak'
require_relative '../../tools/fuzz/crash_frame'
require_relative '../../tools/lib/erx/platform'
require_relative '../../tools/lib/erx/root_fault'
require_relative 'root_fault_log_helper'

# The soak's driver and judge (docs/design-platforms.md, "The soak") over records a
# test makes: the rounds run against a made-up machine on a made-up clock, and the judge
# reads what they kept. Each rule the design names a seeded fault for has a test that
# plants the fault in the judge and sees the judge then give the wrong answer.
class SoakTest < Minitest::Test
  Judge = Erx::SoakJudge
  Soak = Erx::Soak
  Outcome = Soak::Outcome
  START = Time.utc(2026, 11, 28, 12, 0, 0)

  # The host's clock, moved only by sleeps and by each login's second.
  class Clock
    attr_reader :now

    def initialize(now) = @now = now
    def sleep(seconds) = @now += seconds
    def advance(seconds) = @now += seconds
  end

  # A machine that answers the soak's logins: inspect prints its /proc and top, and
  # /data/soak keeps what each write typed. figures.call(round) gives a round's figures,
  # which a test changes to make a failure.
  class Machine
    attr_reader :files

    def initialize(clock, &figures)
      @clock = clock
      @figures = figures || ->(_round) { {} }
      @files = {}
      @inspects = 0
    end

    def call(name:, command:, input:)
      @clock.advance(1)
      case command
      when Soak::INSPECT
        @inspects += 1
        Outcome.new(state: :succeeded, exit: 0, output: SoakTest.inspect_output(@clock.now, **@figures.call(@inspects)), error: nil)
      when %r{\Acat > /data/soak/([0-9]+)\z}
        @files[Regexp.last_match(1)] = input
        Outcome.new(state: :succeeded, exit: 0, output: '', error: nil)
      when %r{\Acat /data/soak/([0-9]+) && rm}
        Outcome.new(state: :succeeded, exit: 0, output: @files.delete(Regexp.last_match(1)), error: nil)
      else
        raise "unexpected #{name}" unless command.start_with?('mkdir /data/soak && date -u ')

        Outcome.new(state: :succeeded, exit: 0, output: '', error: nil)
      end
    end
  end

  def self.status(fields) = fields.map { |name, value| "#{name}\t#{value}\tservice\n" }.join

  # One inspect's output, as the machine's commands print it.
  def self.inspect_output(time, free: '1500M', mem: nil, ets: 10, uptime: nil, state: 'running', ends: 0, domains: nil,
                          shown: time, rows: 3, dashboard: nil)
    domains ||= { '2' => 'net', '3' => 'display', '5' => 'dashboard' }
    top = ["run queue: 0;  up 0+00:05:12    #{shown.strftime('%H:%M:%S')}", '57 processes:  2 running, 55 sleeping',
           mem || "Mem: 1906M Total, #{free} Free", '', '  PID RES STATE TIME WCPU COMMAND',
           *Array.new(rows) { |index| "#{index + 10} 1K run - - p#{index}" }]
    parts = ["soak: ps\n  PID TT STAT TIME COMMAND\n 4.1.0 - S - rc\n 4.2.0 - R - ps\n",
             "soak: top\n#{top.join("\n")}\n",
             "soak: status\n#{status('uptime' => uptime || ((time - START) * 1e9).to_i)}",
             "soak: apps\n#{status('boot_order' => '[<<"net">>,<<"display">>]', 'rc_conf' => 'read')}",
             "soak: dashboard\n#{dashboard || status('state' => state, 'domain' => 5, 'ends' => ends)}",
             *domains.map do |id, name|
               "soak: domain /proc/domains/#{id}\n#{status('name' => name, 'state' => 'running', 'processes' => 40, 'atoms' => 900,
                                                           'ets_tables' => name == 'dashboard' ? ets : 12, 'modules' => 80, 'threads' => 4)}"
             end]
    parts.join
  end

  def quotes_console(lines = ['quotes: btc stale 61000.0 {status,503}', 'quotes: eth fresh 3456.78 kraken_eth',
                              'quotes: spx fresh 5900.1 kraken_spx'])
    "erXos\r\nerx_syslog: start 0.2\r\n#{lines.map { |line| "#12 3.0 info space 5: #{line}\r\n" }.join}% echo soak: end\r\nsoak: end\r\n"
  end

  # Runs a soak of length seconds, 10 s slots, against a machine whose figures are given, and judges it.
  def soak(length: 1200, console: quotes_console, &figures)
    Dir.mktmpdir('soak-test') do |work|
      clock = Clock.new(START)
      record = Soak::Record.new(directory: File.join(work, 'run'))
      record.start(target: 'qemu', commit: 'abc', image_sha256: '0' * 64, slot: 10, length: length)
      Soak::Rounds.new(record: record, login: Machine.new(clock, &figures), clock: clock, slot: 10, length: length).call
      log = File.join(work, 'console')
      File.binwrite(log, console)
      yield_report = Soak.judge_directory(record.directory, console: log)
      @kept = Dir.children(record.directory).sort
      @modes = [record.directory, record.path('logins.jsonl')].map { |path| File.stat(path).mode & 0o777 }
      yield_report
    end
  end

  def check(report, name) = report.checks.find { |check| check.name == name }

  # Plants a seeded fault: method of the judge answers by replacement for the block.
  def seeded(method, replacement)
    original = Judge.method(method)
    Judge.singleton_class.send(:define_method, method, &replacement)
    yield
  ensure
    Judge.singleton_class.send(:define_method, method, original)
  end

  def test_a_steady_soak_passes_and_keeps_its_record_owner_only
    report = soak
    assert_equal :passed, report.answer, Judge.text(report)
    assert_equal %w[end.json logins.jsonl record.json report.txt], @kept
    assert_equal [0o700, 0o600], @modes
  end

  def test_a_record_directory_that_holds_files_is_refused
    Dir.mktmpdir do |work|
      File.write(File.join(work, 'x'), '')
      assert_raises(Erx::Error) { Soak::Record.new(directory: work) }
    end
  end

  def test_a_length_under_120_slots_is_refused
    Dir.mktmpdir do |work|
      record = Soak::Record.new(directory: File.join(work, 'run'))
      assert_raises(Erx::Error) { Soak::Rounds.new(record: record, login: nil, clock: Clock.new(START), slot: 10, length: 1190) }
    end
  end

  def test_a_series_that_settles_after_warm_up_passes_unless_warm_up_is_judged
    settle = ->(round) { { ets: round <= 20 ? round : 30 } }
    assert_equal :passed, check(soak(&settle), 'growth').status
    seeded(:quarters, ->(figures) { [figures[0...(figures.size / 4)], figures[(figures.size * 3 / 4)..]] }) do
      assert_equal :failed, check(soak(&settle), 'growth').status
    end
  end

  def test_a_rise_hidden_by_a_spike_fails_where_comparing_extremes_passes
    rise = ->(round) { { ets: (round == 40 ? 200 : 10) + (round > 90 ? 5 : 0) } }
    assert_equal :failed, check(soak(&rise), 'growth').status
    extremes = ->(values) { values.max }
    seeded(:median, extremes) { assert_equal :passed, check(soak(&rise), 'growth').status }
  end

  def test_an_even_quarter_takes_its_lower_middle_value
    assert_equal 2, Judge.median([1, 2, 3, 4])
    # 128 inspects, quarters of 32: the second 10 and 12 alternating, the last 12 and 13,
    # whose lower middles 10 and 12 differ by 2 and upper middles 12 and 13 by 1.
    alternate = ->(round) { { ets: round > 90 ? (round.even? ? 12 : 13) : (round.even? ? 10 : 12) } }
    assert_equal :failed, check(soak(length: 1260, &alternate), 'growth').status
    seeded(:median, ->(values) { values.sort[values.size / 2] }) do
      assert_equal :passed, check(soak(length: 1260, &alternate), 'growth').status
    end
  end

  def test_free_memory_in_k_and_m_is_compared_in_kib
    # 10M is 10,240 KiB, so 9999K is a fall of 241 KiB, which the printed 10 and 9999 hide.
    units = ->(round) { { free: round > 90 ? '9999K' : '10M' } }
    assert_equal :failed, check(soak(&units), 'growth').status
    seeded(:kib, ->(count, _unit) { count }) { assert_equal :passed, check(soak(&units), 'growth').status }
  end

  def test_noise_within_one_unit_passes_where_no_allowance_fails
    noise = ->(round) { { ets: round > 90 ? 11 : 10 } }
    assert_equal :passed, check(soak(&noise), 'growth').status
    seeded(:grown, lambda do |figures, memory:|
      second, last = Judge.quarters(figures)
      Judge.median(last.filter_map(&:value)) == Judge.median(second.filter_map(&:value)) ? [:passed, nil] : [:failed, 'moved']
    end) { assert_equal :failed, check(soak(&noise), 'growth').status }
  end

  def test_a_falling_partial_free_memory_is_judged_and_named
    partial = ->(round) { { mem: "Mem (root pool): 118M Total, #{round > 90 ? 60 : 74}M Free" } }
    report = soak(&partial)
    assert_equal :failed, check(report, 'growth').status
    assert_includes report.notes, 'memory_free is partial, reporter root pool'
  end

  def test_a_count_that_stops_being_reported_is_unknown_and_a_dash_is_no_zero
    stops = ->(round) { round > 90 ? { ets: '[unknown]' } : {} }
    report = soak(&stops)
    assert_equal :unknown, check(report, 'growth').status
    seeded(:grown, ->(figures, memory:) { figures.count(&:value) * 2 < figures.size ? [:not_reported, 'seeded'] : [:passed, nil] }) do
      assert_equal :passed, soak(&stops).answer
    end
    lost = soak { |round| round > 90 ? { mem: 'Mem: 1906M Total, - Free [unknown]' } : {} }
    assert_equal :unknown, check(lost, 'growth').status
    odd = soak { |round| round == 100 ? { ets: '12x' } : {} }
    assert_equal :passed, check(odd, 'growth').status
    lost_dashboard = soak { |round| { dashboard: SoakTest.status('state' => 'running', 'ends' => 0), ets: round } }
    assert_equal :unknown, check(lost_dashboard, 'growth').status, 'a dashboard with no domain is no series not reported'
    assert_equal :incomplete, report.answer
    assert_nil Judge.free_memory('Mem: 1906M Total, - Free [unknown]').value
  end

  def test_status_only_records_leave_the_kiosk_unknown
    report = soak { |round| round == 50 ? { dashboard: "[unsupported]\n" } : {} }
    assert_equal :unknown, check(report, 'kiosk').status
    assert_equal 50, check(report, 'kiosk').round
    unreadable = soak { |round| round == 7 ? { dashboard: "state running\n" } : {} }
    assert_equal :failed, check(unreadable, 'readable').status
  end

  def test_a_kiosk_that_ended_fails
    assert_equal :failed, check(soak { |round| { ends: round > 60 ? 1 : 0 } }, 'kiosk').status
  end

  def test_a_domain_under_a_new_id_fails
    moved = ->(round) { round > 30 ? { domains: { '2' => 'net', '9' => 'display', '5' => 'dashboard' } } : {} }
    report = soak(&moved)
    assert_equal :failed, check(report, 'domains').status
    assert_equal 31, check(report, 'domains').round
  end

  def test_a_late_reset_fails_where_comparing_with_the_first_round_misses_it
    late = ->(round) { round > 100 ? { uptime: (round - 100) * 10_000_000_000 + 900_000_000_000 } : {} }
    assert_equal :failed, check(soak(&late), 'reset').status
    seeded(:previous_rounds, ->(inspects) { [nil, *Array.new(inspects.size - 1, inspects.first)] }) do
      assert_equal :passed, check(soak(&late), 'reset').status
    end
  end

  def test_the_clock_is_compared_around_midnight
    round = Judge::Inspect.new(round: 1, at: '2026-11-29T00:00:20Z', ps: nil, top: { time: (23 * 3600) + (59 * 60) + 50 },
                               status: nil, apps: nil, dashboard: nil, domains: {}, unreadable: nil)
    assert_nil Judge.clock_finding(round)
    off = round.with(top: { time: 23 * 3600 })
    assert_equal :failed, Judge.clock_finding(off).first
  end

  def test_the_console_span_needs_its_end_mark_and_no_loss_line
    assert_equal :passed, check(soak, 'quotes').status
    no_end = quotes_console.sub("soak: end\r\n", '')
    assert_equal :unknown, check(soak(console: no_end), 'quotes').status
    lost = quotes_console.sub('% echo', "erx_syslog: 3 kernel log records lost\r\n% echo")
    assert_equal :unknown, check(soak(console: lost), 'quotes').status
    fresh_btc = quotes_console(['quotes: btc fresh 1.0 kraken_btc', 'quotes: eth fresh 1.0 kraken_eth', 'quotes: spx fresh 1.0 kraken_spx'])
    assert_equal :failed, check(soak(console: fresh_btc), 'quotes').status
  end

  def test_a_read_back_differing_at_200000_fails_where_hashing_64_kib_passes
    wrong = Judge.payload(1).dup
    wrong.setbyte(200_000, wrong.getbyte(200_000) ^ 1)
    login = { 'round' => 2, 'login' => 'read', 'state' => 'succeeded', 'ended' => START.iso8601,
              'readback' => Judge.readback(wrong, number: 1) }
    assert_equal 200_000, login['readback']['first_difference']
    assert_equal :failed, Judge.data_check([login]).status
    seeded(:digest, ->(bytes) { Digest::SHA256.hexdigest(bytes.byteslice(0, 65_536)) }) do
      login['readback'] = Judge.readback(wrong, number: 1)
      assert_equal :passed, Judge.data_check([login]).status
    end
  end

  def test_top_with_eighteen_rows_passes_and_nineteen_fails
    assert_equal :passed, check(soak { { rows: 18 } }, 'top').status
    assert_equal :failed, check(soak { |round| { rows: round == 3 ? 19 : 18 } }, 'top').status
  end

  def test_fewer_than_120_rounds_leave_growth_unknown
    record = { 'record' => { 'target' => 'qemu' }, 'logins' => [], 'end' => nil }
    report = Judge.judge(record, console: nil)
    assert_equal :incomplete, report.answer
    assert_equal :unknown, check(report, 'growth').status
  end

  def test_a_failed_login_fails_the_soak_and_a_host_error_leaves_it_incomplete
    failed = { 'round' => 4, 'login' => 'write', 'state' => 'timed_out', 'ended' => START.iso8601, 'exit' => nil, 'error' => "\e[2J" }
    report = Judge.judge({ 'record' => { 'target' => 'qemu' }, 'logins' => [failed], 'end' => nil }, console: nil)
    assert_equal :failed, report.answer
    refute_includes check(report, 'login').evidence, "\e"
    host = failed.merge('state' => 'host_error')
    assert_equal :unknown, Judge.login_check([host]).status
  end

  def test_a_record_file_that_does_not_parse_is_refused_with_its_line
    error = assert_raises(Judge::Refused) do
      Judge.parse('record.json' => '{"target":"qemu"}', 'logins.jsonl' => "{\"round\":1}\n")
    end
    assert_match(/logins.jsonl line 1/, error.message)
  end

  # The hangs table: what the console says of a failure.
  def test_attribution_of_each_row_of_the_hangs_table
    frame = Erx::CrashFrameFuzz
    watchdog = frame.frame_of(frame.brief_record)
    pc = Erx::Platform.development(File.expand_path('../..', __dir__)).ram_first + RootFaultLog::PC_ABOVE_RAM
    fault = RootFaultLog.log(kind: Erx::RootFault::MEMORY, cause: RootFaultLog::READ, pc: pc, address: RootFaultLog::TOUCHED)
    rows = {
      "erXos\nboot\n#{watchdog}erx: end reset\nerXos\n" => 'a missed pet',
      "erXos\nboot\n#{fault}erXos\n" => 'a fault of the root task',
      "erXos\nboot\nerx: end off\n" => 'a requested end',
      "erXos\nboot\nerXos\n" => 'a reset nobody logged',
      "erXos\nboot\n" => 'a hang nothing reset'
    }
    failed = [{ 'round' => 9, 'login' => 'inspect', 'state' => 'timed_out', 'ended' => START.iso8601 }]
    rows.each do |console, said|
      assert_includes Judge.attribution(console, failed).first, said, console.dump
    end
  end
end
