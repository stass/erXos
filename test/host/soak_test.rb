# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/soak'
require_relative '../../tools/lib/erx/kiosk'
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
      when 'echo soak: up'
        Outcome.new(state: :succeeded, exit: 0, output: "soak: up\n", error: nil)
      else
        raise "unexpected #{name}" unless command.start_with?('mkdir /data/soak && date -u ')

        Outcome.new(state: :succeeded, exit: 0, output: '', error: nil)
      end
    end
  end

  def self.status(fields) = fields.map { |name, value| "#{name}\t#{value}\tservice\n" }.join

  # One inspect's output, as the machine's commands print it.
  def self.inspect_output(time, free: '1500M', mem: nil, ets: 10, uptime: nil, state: 'running', ends: 0, domains: nil,
                          shown: time, rows: 3, dashboard: nil, states: {}, texts: {}, threads: 4)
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
               "soak: domain /proc/domains/#{id}/status\n#{texts.fetch(id) do
                 status('name' => name, 'state' => states.fetch(id, 'running'), 'processes' => 40, 'atoms' => 900,
                        'ets_tables' => name == 'dashboard' ? ets : 12, 'modules' => 80, 'threads' => threads)
               end}"
             end]
    parts.join
  end

  def quotes_console(lines = ['quotes: btc stale 61000.0 {status,503}', 'quotes: eth fresh 3456.78 kraken_eth',
                              'quotes: sol fresh 142.75 kraken_sol'])
    "erXos\r\nerx_syslog: start 0.2\r\n#{lines.map { |line| "#12 3.0 info space 5: #{line}\r\n" }.join}% echo soak: end\r\nsoak: end\r\n"
  end

  # Runs a soak of length seconds, 10 s slots, against a machine whose figures are given, and judges it.
  def soak(length: 1200, console: quotes_console, seed: nil, quotes: Erx::Kiosk::SOAK_STATES, &figures)
    Dir.mktmpdir('soak-test') do |work|
      clock = Clock.new(START)
      record = Soak::Record.new(directory: File.join(work, 'run'))
      record.start(target: 'qemu', commit: 'abc', image_sha256: '0' * 64, slot: 10, length: length, quotes: quotes, seed: seed)
      Soak::Rounds.new(record: record, login: Machine.new(clock, &figures), clock: clock, target: 'qemu', length: length).call
      log = File.join(work, 'console')
      File.binwrite(log, console)
      yield_report = Soak.judge_directory(record.directory, console: log)
      @kept = Dir.children(record.directory).sort
      @finish = JSON.parse(File.read(record.path('end.json')))
      @modes = [record.directory, record.path('logins.jsonl'), record.known_hosts].map { |path| File.stat(path).mode & 0o777 }
      yield_report
    end
  end

  def check(report, name) = report.checks.find { |check| check.name == name }

  def login(round:, kind:, state:, **fields)
    Judge::Login.new(round: round, kind: kind, state: state, exit: nil, ended: START.iso8601, output: nil, readback: nil,
                     error: nil, raw: nil).with(**fields)
  end

  def record(logins) = Judge::Record.new(quotes: Judge.quotes_of(Erx::Kiosk::SOAK_STATES), logins: logins, whole: false, seed: nil, harness: nil)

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
    assert_equal %w[end.json known_hosts logins.jsonl record.json report.txt], @kept
    assert_equal [0o700, 0o600, 0o600], @modes
  end

  # A runner that fails every login as ssh would, its error output in a log and its
  # report beside it, as Erx::Runner leaves them in build/logs.
  class FailingSsh
    attr_reader :kept

    def initialize(directory, error)
      @directory = directory
      @error = error
      @kept = []
    end

    def run(_argv, name:, **)
      log = File.join(@directory, "#{name}.log")
      report = File.join(@directory, "#{name}.json")
      File.binwrite(log, @error)
      File.write(report, '{}')
      @kept = [log, report]
      raise Erx::CommandError, { 'argv' => %w[ssh], 'state' => 'failed', 'exit_status' => 255, 'log' => log, 'report' => report }
    end
  end

  # ssh's error output names the identity file, the known-hosts file, the home directory
  # and the machine's address; none of them reaches the outcome the record keeps, and the
  # login's log and report do not stay behind it.
  def test_a_logins_error_output_keeps_no_path_or_address_and_its_logs_go
    Dir.mktmpdir('soak-ssh') do |work|
      record = Soak::Record.new(directory: File.join(work, 'run'))
      pair = Erx::DevKey::Pair.new(directory: File.join(work, 'key'), public_line: 'ssh-ed25519 AAAA')
      home = ENV.fetch('HOME')
      error = %(Load key "#{pair.private_path}": invalid format\n) +
              "Offending ED25519 key in #{record.known_hosts}:1\n" \
              "Could not create directory '#{home}/.ssh'.\n" \
              "ssh: connect to host 192.168.1.20 port 22: Connection refused\n" \
              "Connection closed by fe80::1%en0 port 22\n"
      runner = FailingSsh.new(work, error)
      outcome = Soak::SshLogin.new(identity: pair.private_path, port: 2222, known_hosts: record.known_hosts, runner: runner)
                              .call(name: 'soak-inspect-1', command: 'echo', input: nil)
      [pair.private_path, record.known_hosts, home, '192.168.1.20', 'fe80::1'].each { |word| refute_includes outcome.error, word }
      assert_includes outcome.error, 'Load key "IDENTITY"'
      assert_includes outcome.error, 'connect to host MACHINE port 22'
      assert_equal :host_error, outcome.state
      assert_equal [], runner.kept.select { |path| File.exist?(path) }
    end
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
      assert_raises(Erx::Error) { Soak::Rounds.new(record: record, login: nil, clock: Clock.new(START), target: 'qemu', length: 1190) }
    end
    # A length whose boot would exceed the host tools' deadline cap is refused before
    # anything is built: Soak.qemu checks the length first.
    assert_raises(Erx::Error) { Soak.check_length(Soak::MAX_LENGTHS.fetch('qemu') + 1, target: 'qemu') }
    Soak.check_length(86_400, target: 'board')
    refused = assert_raises(Erx::Error) { Soak.qemu(root: '/nonexistent', run: 'x', length: Erx::Runner::MAX_DEADLINE, kiosk: nil, runner: nil) }
    assert_match(/at most/, refused.message)
  end

  # A seeded soak answers whether its seed was caught: the leaking fixture's soak must
  # fail the growth rule on dashboard.ets_tables, whatever else grew, and its exit says so.
  def test_a_leaking_seed_is_caught_only_by_growth_on_its_series
    leak = soak(seed: 'leaking') { |round| { ets: 10 + round, free: "#{1500 - round}M" } }
    assert_equal [:failed, :caught], [leak.answer, leak.seed.status], Judge.text(leak)
    assert_match(/\Aseed leaking: caught: dashboard\.ets_tables: median /, Judge.text(leak).lines[-2])
    assert_equal 0, Judge.exit_status(leak)
    steady = soak(seed: 'leaking')
    assert_equal [:passed, :missed], [steady.answer, steady.seed.status]
    assert_equal 1, Judge.exit_status(steady)
    plain = soak
    assert_nil plain.seed
    assert_equal 0, Judge.exit_status(plain)
  end

  # A boot that ended timed out or failed after rounds that passed leaves the soak
  # incomplete, and the record says so, so judging it again gives the same answer.
  def test_a_harness_failure_kept_in_the_record_leaves_a_passing_soak_incomplete
    Dir.mktmpdir('soak-test') do |work|
      clock = Clock.new(START)
      record = Soak::Record.new(directory: File.join(work, 'run'))
      record.start(target: 'qemu', commit: 'abc', image_sha256: '0' * 64, slot: 10, length: 1200, quotes: Erx::Kiosk::SOAK_STATES)
      Soak::Rounds.new(record: record, login: Machine.new(clock) { {} }, clock: clock, target: 'qemu', length: 1200).call
      log = File.join(work, 'console')
      File.binwrite(log, quotes_console)
      assert_equal :passed, Soak.judge_directory(record.directory, console: log).answer
      record.harness("the deadline \e[31mpassed")
      report = Soak.judge_directory(record.directory, console: log)
      assert_equal :incomplete, report.answer
      assert_includes report.notes, 'harness: the deadline <U+001B>[31mpassed'
      assert_match(/^answer: incomplete$/, File.read(record.path('report.txt')))
      assert_equal 0o600, File.stat(record.path('harness.txt')).mode & 0o777
    end
  end

  def test_a_record_naming_an_unknown_seed_is_refused
    files = { 'record.json' => JSON.generate('quotes' => Erx::Kiosk::SOAK_STATES, 'seed' => 'other'), 'logins.jsonl' => '' }
    error = assert_raises(Judge::Refused) { Judge.parse(files) }
    assert_match(/record\.json: seed is not one of leaking/, error.message)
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
    # 10M is 10,240 KiB, so 8999K is a fall of 1,241 KiB, more than the 1,024 KiB step of
    # an M figure, which the printed 10 and 8999 hide.
    units = ->(round) { { free: round > 90 ? '8999K' : '10M' } }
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
    top = Judge::Top.new(time: (23 * 3600) + (59 * 60) + 50, mem: true, free: Judge.gap('test'), rows: 0)
    round = Judge::Inspect.new(round: 1, ended: '2026-11-29T00:00:20Z', ps: nil, top: top, status: Judge::MISSING,
                               apps: Judge::MISSING, dashboard: Judge::MISSING, domains: {}, unreadable: nil)
    assert_nil Judge.clock_finding(round)
    off = round.with(top: top.with(time: 23 * 3600))
    assert_equal :failed, Judge.clock_finding(off).status
  end

  def test_the_console_span_needs_its_end_mark_and_no_loss_line
    assert_equal :passed, check(soak, 'quotes').status
    no_end = quotes_console.sub("soak: end\r\n", '')
    assert_equal :unknown, check(soak(console: no_end), 'quotes').status
    lost = quotes_console.sub('% echo', "erx_syslog: 3 kernel log records lost\r\n% echo")
    assert_equal :unknown, check(soak(console: lost), 'quotes').status
    fresh_btc = quotes_console(['quotes: btc fresh 1.0 kraken_btc', 'quotes: eth fresh 1.0 kraken_eth', 'quotes: sol fresh 1.0 kraken_sol'])
    assert_equal :failed, check(soak(console: fresh_btc), 'quotes').status
  end

  # The dashboard also logs each quote's hourly history request (`quotes: eth history
  # failed: ...`), four words like a state line; only a state line is the quote's state.
  def test_a_history_line_after_a_quotes_last_state_line_is_not_its_state
    history = quotes_console(['quotes: btc stale 61000.0 {status,503}', 'quotes: eth fresh 3456.78 kraken_eth',
                              'quotes: sol fresh 145.20 kraken_sol', 'quotes: eth history failed: {status,404}',
                              'quotes: sol history 96 entries'])
    assert_equal :passed, check(soak(console: history), 'quotes').status
    seeded(:quote_state?, ->(_state) { true }) do
      assert_equal :failed, check(soak(console: history), 'quotes').status
    end
  end

  # The quotes the judge expects are the record's, which the driver wrote from the
  # boot's sources: on QEMU btc's answers end in 503, so btc ends stale and the others
  # fresh; a record expecting every quote fresh passes a console where all are fresh.
  def test_the_quotes_check_expects_the_quotes_the_record_names
    assert_equal({ 'btc' => { 'state' => 'stale', 'reason' => '{status,503}' }, 'eth' => { 'state' => 'fresh' },
                   'sol' => { 'state' => 'fresh' } }, Erx::Kiosk::SOAK_STATES)
    all_fresh = Erx::QuotesFixture::QUOTES.to_h { |quote| [quote.name, { 'state' => 'fresh' }] }
    fresh = quotes_console(['quotes: btc fresh 1.0 kraken_btc', 'quotes: eth fresh 1.0 kraken_eth', 'quotes: sol fresh 1.0 kraken_sol'])
    assert_equal :passed, check(soak(console: fresh, quotes: all_fresh), 'quotes').status
    assert_equal :failed, check(soak(quotes: all_fresh), 'quotes').status
    # The seeded fault: a judge with an expectation of its own instead of the record's.
    qemu = Judge.quotes_of(Erx::Kiosk::SOAK_STATES)
    seeded(:quotes_of, ->(_value) { qemu }) do
      assert_equal :failed, check(soak(console: fresh, quotes: all_fresh), 'quotes').status
    end
  end

  # A refusal quotes at most the first 32 bytes of a quote's name, however long it is.
  def test_a_refusal_truncates_the_quote_name_it_quotes
    text = JSON.generate('quotes' => { 'x' * 500 => { 'state' => 'fresh' } })
    error = assert_raises(Judge::Refused) { Judge.parse('record.json' => text, 'logins.jsonl' => '') }
    assert_operator error.message.size, :<, 200
  end

  # A record expecting what no whole soak ends in (waiting, no_data, a fresh quote with a
  # reason), a name or reason that is not one word, or text that is not UTF-8 (a raw
  # 0xff byte, a lone low surrogate's escape) is refused, never raised on.
  def test_a_record_whose_quotes_do_not_parse_is_refused
    texts = [nil, {}, { 'btc' => { 'state' => 'gone' } }, { 'btc' => { 'state' => 'waiting' } }, { 'btc' => { 'state' => 'no_data' } },
             { 'b c' => { 'state' => 'fresh' } }, { 'btc' => { 'state' => 'stale', 'reason' => 'two words' } },
             { 'btc' => { 'state' => 'fresh', 'reason' => 'x' } }, { 'btc' => { 'state' => 'stale' } },
             { 'btc' => { 'state' => 'fresh', 'extra' => 1 } }].map { |quotes| JSON.generate('quotes' => quotes) }
    texts += ["{\"quotes\":{\"b\xff\":{\"state\":\"fresh\"}}}", '{"quotes":{"\udc80":{"state":"fresh"}}}',
              "{\"quotes\":{\"btc\":{\"state\":\"stale\",\"reason\":\"a\xff\"}}}"]
    texts.each do |text|
      error = assert_raises(Judge::Refused, text.dump) { Judge.parse('record.json' => text, 'logins.jsonl' => '') }
      assert_match(/\Arecord\.json(: quote| is not valid UTF-8| has an invalid UTF-8)/, error.message)
    end
  end

  def test_a_read_back_differing_at_200000_fails_where_hashing_64_kib_passes
    wrong = Judge.payload(1).dup
    wrong.setbyte(200_000, wrong.getbyte(200_000) ^ 1)
    read = login(round: 2, kind: 'read', state: :succeeded, readback: Judge.readback(wrong, number: 1))
    assert_equal 200_000, read.readback.first_difference
    assert_equal :failed, Judge.data_check([read]).status
    seeded(:digest, ->(bytes) { Digest::SHA256.hexdigest(bytes.byteslice(0, 65_536)) }) do
      assert_equal :passed, Judge.data_check([read.with(readback: Judge.readback(wrong, number: 1))]).status
    end
  end

  def test_top_with_eighteen_rows_passes_and_nineteen_fails
    assert_equal :passed, check(soak { { rows: 18 } }, 'top').status
    assert_equal :failed, check(soak { |round| { rows: round == 3 ? 19 : 18 } }, 'top').status
  end

  # A count its reporter says it cannot measure in every round (Fiasco's kernel threads,
  # `[unsupported]`) has no number in any round, so it is not reported, not unknown; one
  # that is an `[error]` in every round may have stopped for the reason the soak looks for.
  def test_a_count_unsupported_in_every_round_is_not_reported
    unsupported = soak { { threads: '[unsupported]' } }
    assert_equal :passed, check(unsupported, 'growth').status, Judge.text(unsupported)
    assert_includes unsupported.notes, 'dashboard.threads is not reported'
    assert_equal :unknown, check(soak { { threads: '[error]' } }, 'growth').status
    seeded(:unmeasured?, ->(figure) { figure.reason == Judge::NOT_REPORTED }) do
      assert_equal :unknown, check(soak { { threads: '[unsupported]' } }, 'growth').status
    end
  end

  # A status file that is `[unsupported]` as a whole leaves every figure of that record a
  # gap and a check that needs one unknown: only a field the reporter marks `[unsupported]`
  # is not reported, so a domain whose whole record is unsupported is not passed unjudged.
  def test_a_status_file_unsupported_as_a_whole_leaves_growth_unknown
    whole = soak { |round| { texts: { '5' => "[unsupported]\n" }, ets: round } }
    assert_equal :unknown, check(whole, 'growth').status, Judge.text(whole)
    refute_includes whole.notes, 'dashboard.ets_tables is not reported'
    seeded(:figure, ->(file, name) { file.gap ? gap(file.gap) : file.fields.fetch(name) { gap(Judge::NOT_REPORTED) } }) do
      assert_equal :passed, check(soak { |round| { texts: { '5' => "[unsupported]\n" }, ets: round } }, 'growth').status
    end
  end

  # The notes name the series the verdict calls not reported and no other: a count that is
  # an `[error]` in every round is unknown, so it is not noted as not reported.
  def test_an_error_series_is_unknown_and_not_noted_as_not_reported
    errors = soak { { threads: '[error]' } }
    assert_equal :unknown, check(errors, 'growth').status
    refute_includes errors.notes, 'dashboard.threads is not reported'
    seeded(:unreported_notes, lambda { |inspects|
      series(inspects).select { |name, figures| name != 'memory_free' && figures.none?(&:value) }.map { |name, _| "#{name} is not reported" }
    }) do
      assert_includes soak { { threads: '[error]' } }.notes, 'dashboard.threads is not reported'
    end
  end

  def test_fewer_than_120_rounds_leave_growth_unknown
    report = Judge.judge(record([]), console: nil)
    assert_equal :incomplete, report.answer
    assert_equal :unknown, check(report, 'growth').status
  end

  def test_a_failed_login_fails_the_soak_and_a_host_error_leaves_it_incomplete
    failed = login(round: 4, kind: 'write', state: :timed_out, error: "\e[2J")
    report = Judge.judge(record([failed]), console: nil)
    assert_equal :failed, report.answer
    refute_includes check(report, 'login').evidence, "\e"
    assert_equal :unknown, Judge.login_check([failed.with(state: :host_error)]).status
  end

  def test_a_record_file_that_does_not_parse_is_refused_with_its_line
    error = assert_raises(Judge::Refused) do
      Judge.parse('record.json' => JSON.generate('quotes' => Erx::Kiosk::SOAK_STATES), 'logins.jsonl' => "{\"round\":1}\n")
    end
    assert_match(/logins.jsonl line 1/, error.message)
  end

  # The hangs table: what the console says of a failure.
  def test_attribution_of_each_row_of_the_hangs_table
    frame = Erx::CrashFrameFuzz
    watchdog = frame.frame_of(frame.brief_record)
    pc = Erx::Platform.development(File.expand_path('../..', __dir__)).ram_first + RootFaultLog::PC_ABOVE_RAM
    fault = RootFaultLog.log(kind: Erx::RootFault::MEMORY, cause: RootFaultLog::READ, pc: pc, address: RootFaultLog::TOUCHED)
    halt = frame.frame_of(frame.full_record(cause: :halt, fault: { 'kind' => Erx::CrashFrame::CODEC.member('fault_kind', 'exit'), 'status' => 1 }, text: 'root task halt'))
    rows = {
      "erXos\nboot\n#{watchdog}erx: end reset\nerXos\n" => 'a missed pet',
      "erXos\nboot\n#{fault}erXos\n" => 'a fault of the root task',
      "erXos\nboot\n#{halt}erx: end reset\nerXos\n" => 'a halt of the root task',
      "erXos\nboot\nerx: end off\n" => 'a requested end',
      "erXos\nboot\nerXos\n" => 'a reset nobody logged',
      "erXos\nboot\n" => 'a hang nothing reset'
    }
    failed = [login(round: 9, kind: 'inspect', state: :timed_out)]
    rows.each do |console, said|
      assert_includes Judge.attribution(console, failed).first, said, console.dump
    end
  end
  def test_free_memory_moves_by_one_step_of_its_printed_unit
    noise = ->(round) { { free: round > 90 ? '1499M' : '1500M' } }
    assert_equal :passed, check(soak(&noise), 'growth').status
    seeded(:allowance, ->(_figures, medians:) { 1 }) { assert_equal :failed, check(soak(&noise), 'growth').status }
  end

  # The allowance is the unit the two medians were printed in, not the coarsest of any
  # compared figure: one round printed in M does not let a fall of 1,000 KiB printed in K pass.
  def test_the_allowance_is_the_medians_unit
    fall = ->(round) { { free: if round == 40 then '10M' elsif round > 90 then '8000K' else '9000K' end } }
    assert_equal :failed, check(soak(&fall), 'growth').status
    coarsest = ->(figures, medians:) { figures.filter_map { |figure| figure.value && figure.step }.max }
    seeded(:allowance, coarsest) { assert_equal :passed, check(soak(&fall), 'growth').status }
  end

  def test_a_gap_in_a_domain_state_or_in_round_one_leaves_domains_unknown
    state_gap = soak { |round| round == 50 ? { states: { '3' => '[unknown]' } } : {} }
    assert_equal :unknown, check(state_gap, 'domains').status
    assert_equal 50, check(state_gap, 'domains').round
    seeded(:domain_gap, ->(_round, names:) {}) do
      assert_equal :failed, check(soak { |round| round == 50 ? { states: { '3' => '[unknown]' } } : {} }, 'domains').status
    end
    first_gap = soak { |round| round == 1 ? { texts: { '3' => "[unsupported]\n" } } : {} }
    assert_equal :unknown, check(first_gap, 'domains').status
    refute_equal :failed, first_gap.answer
  end

  def test_a_host_tools_failure_is_the_hosts
    state = ->(exit, error, state: 'failed', output: '') { Soak.login_state(state: state, exit: exit, output: output, error: error) }
    assert_equal :host_error, state.call(127, "gtimeout: failed to run command 'ssh': No such file or directory\n")
    assert_equal :host_error, state.call(125, "gtimeout: invalid time interval\n")
    assert_equal :host_error, state.call(255, "ssh: Could not resolve hostname x: nodename nor servname provided\n")
    assert_equal :host_error, state.call(255, %(Load key "/k": No such file or directory\n))
    assert_equal :failed, state.call(255, "Connection to 127.0.0.1 closed by remote host.\n")
    assert_equal :failed, state.call(255, '')
    assert_equal :failed, state.call(255, "Host key verification failed.\n")
    assert_equal :failed, state.call(255, "Connection timed out during banner exchange\n")
    assert_equal :failed, state.call(255, "root@127.0.0.1: Permission denied (publickey).\n")
    assert_equal :failed, state.call(255, '', output: 'partial')
    assert_equal :failed, state.call(127, "rc: date: not found\n")
    assert_equal :timed_out, state.call(124, '', state: 'timed_out')
    assert_equal :host_error, state.call(nil, '', state: 'setup_error')
  end

  def test_the_driver_stops_at_the_first_round_the_judge_fails
    report = soak { |round| { ends: round >= 5 ? 1 : 0 } }
    assert_equal :failed, report.answer
    assert_equal({ 'cause' => 'machine', 'round' => 5, 'login' => 'inspect', 'check' => 'kiosk' }, @finish['stop'])
    assert_equal 5, @finish['rounds']
  end
  # On QEMU the command shell's verify waits for the daemon, then runs the rounds; the end
  # mark is typed after, and only its output line, not its echo, ends the boot.
  def test_the_qemu_points_run_the_rounds_in_the_shells_verify_and_wait_for_the_mark
    ran = []
    shell = { name: 'release-shell', pattern: /%/, seconds: 30 }.freeze
    points = Soak.qemu_points(shell, rounds: -> { ran << :rounds }, admitted: -> { ran << :admitted },
                                     screens: -> { ran << :screens }, length: 1200)
    points.first.fetch(:verify).call('% ')
    assert_equal %i[admitted rounds screens], ran
    assert_equal [Soak::END_MARK, 1200 + Soak::TAIL_SECONDS], points.first.values_at(:type, :verify_seconds)
    assert_match points.last.fetch(:pattern), "soak: end\r\n"
    refute_match points.last.fetch(:pattern), "% echo soak: end\r\n"
  end

  def test_admission_waits_for_a_login_and_gives_up_after_its_seconds
    clock = Clock.new(START)
    answers = [:failed, :host_error, :succeeded]
    login = ->(**) { Outcome.new(state: answers.shift, exit: nil, output: '', error: '') }
    assert_equal 3, Soak.await_admission(login, clock: clock)
    never = ->(**) { clock.advance(30) && Outcome.new(state: :failed, exit: 255, output: '', error: 'Connection refused') }
    assert_raises(Erx::Error) { Soak.await_admission(never, clock: Clock.new(START)) }
  end
  # Each login's session domain may end between the inspect's glob and its cat, and a
  # session's record is never a configured domain's: neither decides the domains check.
  def test_an_ended_or_a_session_domain_leaves_the_domains_check_alone
    domains = { '2' => 'net', '3' => 'display', '5' => 'dashboard', '8' => 'session', '9' => 'session' }
    report = soak { |round| round == 50 ? { domains: domains, states: { '8' => '[unknown]' }, texts: { '9' => '' } } : {} }
    assert_equal %i[passed passed], %w[domains readable].map { |name| check(report, name).status }
    no_header = Judge.read_inspect(round: 1, ended: START.iso8601, output: "soak: top\nMem: 1M Total, 1M Free\n")
    assert_equal :failed, Judge.top_finding(no_header).status
  end
  # The leaking fixture plants its table in a copy of the dashboard as the tree has it,
  # and refuses a source whose answers it no longer finds.
  def test_the_leaking_fixture_seeds_a_copy_of_the_dashboard
    Dir.mktmpdir('soak-leak') do |work|
      app = File.join(work, 'app')
      FileUtils.cp_r(File.join(__dir__, '../../examples/dashboard'), app)
      Erx::Kiosk.leaking(app)
      source = File.read(File.join(app, Erx::Kiosk::LEAK_SOURCE))
      assert_includes source, Erx::Kiosk::LEAK_LINE + Erx::Kiosk::LEAK_ANCHOR
      refute_includes File.read(File.join(__dir__, '../../examples/dashboard', Erx::Kiosk::LEAK_SOURCE)), 'erx_soak_leak'
      File.write(File.join(app, Erx::Kiosk::LEAK_SOURCE), source.sub(Erx::Kiosk::LEAK_ANCHOR, ''))
      assert_raises(Erx::Error) { Erx::Kiosk.leaking(app) }
    end
  end

  # The board's soak (docs/design-platforms.md, "The soak") ---------------------------

  CARD = 'c' * 64
  BOARD_LENGTH = Soak::MIN_SLOTS * 60

  # A card's build record as BootPartition writes it: the card as its artifact and the
  # source it was built from.
  def card_receipt(work, sha256: CARD, source: { 'commit' => 'a' * 40, 'dirty' => false })
    path = File.join(work, "#{sha256[0, 8]}-sdcard.img.receipt.json")
    File.write(path, JSON.generate({ 'version' => 1, 'kind' => 'assembled', 'artifact' => { 'path' => 'sdcard.img', 'sha256' => sha256 },
                                     'components' => [], 'source' => source }))
    path
  end

  def fresh_console = quotes_console(Erx::QuotesFixture.fresh_lines)

  # The board runs the QEMU soak's rounds and judge, its slot a minute, against a machine
  # booted by hand from the card its build record names. Its record names that card and
  # expects every quote fresh; with no console the quotes are unknown, so the soak is
  # incomplete until judged again with the console the operator kept, which passes it.
  def test_the_board_soak_runs_the_same_rounds_and_judge_against_the_named_card
    Dir.mktmpdir('soak-board') do |work|
      clock = Clock.new(START)
      directory = File.join(work, 'run')
      report = Soak.board(directory: directory, receipt: card_receipt(work), card_sha256: CARD, length: BOARD_LENGTH,
                          login: ->(**) { Machine.new(clock) }, clock: clock)
      assert_equal :incomplete, report.answer, Judge.text(report)
      assert_equal 'unknown', check(report, 'quotes').status.to_s
      facts = JSON.parse(File.read(File.join(directory, 'record.json')))
      assert_equal ['board', 'a' * 40, CARD, 60, BOARD_LENGTH], facts.values_at('target', 'commit', 'image_sha256', 'slot_seconds', 'length_seconds')
      assert_equal(Erx::QuotesFixture::QUOTES.to_h { |quote| [quote.name, { 'state' => 'fresh' }] }, facts.fetch('quotes'))
      assert_operator JSON.parse(File.read(File.join(directory, 'end.json'))).fetch('rounds'), :>=, Soak::MIN_SLOTS
      console = File.join(work, 'screenlog.0')
      File.binwrite(console, fresh_console)
      judged = Soak.judge_directory(directory, console: console)
      assert_equal :passed, judged.answer, Judge.text(judged)
    end
  end

  # A card built from a changed tree is named so in the record's commit.
  def test_the_board_soak_names_a_changed_trees_card
    Dir.mktmpdir('soak-board') do |work|
      clock = Clock.new(START)
      directory = File.join(work, 'run')
      receipt = card_receipt(work, source: { 'commit' => 'b' * 40, 'dirty' => true })
      Soak.board(directory: directory, receipt: receipt, card_sha256: CARD, length: BOARD_LENGTH, login: ->(**) { Machine.new(clock) }, clock: clock)
      assert_equal "#{'b' * 40}-dirty", JSON.parse(File.read(File.join(directory, 'record.json'))).fetch('commit')
    end
  end

  # Before any login and before the record's directory is made, the board's soak refuses
  # a build record of another card, one that is no card's, a card named in another form,
  # and a length under 120 slots of a minute.
  def test_the_board_soak_refuses_another_card_and_a_short_length_before_any_login
    Dir.mktmpdir('soak-board') do |work|
      directory = File.join(work, 'run')
      never = ->(**) { flunk 'a refused soak logged in' }
      other = card_receipt(work, sha256: 'd' * 64)
      run = ->(**given) { Soak.board(directory: directory, clock: Clock.new(START), **{ login: never }, **given) }
      [{ receipt: other, card_sha256: CARD, length: BOARD_LENGTH },
       { receipt: card_receipt(work), card_sha256: CARD.upcase, length: BOARD_LENGTH },
       { receipt: card_receipt(work), card_sha256: CARD, length: BOARD_LENGTH - 1 },
       { receipt: File.join(work, 'none.json'), card_sha256: CARD, length: BOARD_LENGTH }].each do |given|
        assert_raises(Erx::Error) { run.call(**given) }
        refute File.exist?(directory)
      end
      File.write(other, '{"artifact":')
      assert_raises(Erx::Error) { run.call(receipt: other, card_sha256: CARD, length: BOARD_LENGTH) }
      File.write(other, JSON.generate({ 'artifact' => { 'path' => 'sdcard.img', 'sha256' => CARD }, 'source' => { 'commit' => '-o x', 'dirty' => false } }))
      assert_raises(Erx::Error) { run.call(receipt: other, card_sha256: CARD, length: BOARD_LENGTH) }
      bad = lambda do |known_hosts:|
        Soak::SshLogin.new(identity: File.join(work, 'id'), host: '-oProxyCommand=x', port: 2222, known_hosts: known_hosts, runner: nil)
      end
      assert_raises(Erx::Error) { run.call(receipt: card_receipt(work), card_sha256: CARD, length: BOARD_LENGTH, login: bad) }
      refute File.exist?(directory)
    end
  end

  # ssh names a board by the host name it was given; the record keeps MACHINE instead.
  def test_a_board_logins_error_output_keeps_no_host_name
    Dir.mktmpdir('soak-ssh') do |work|
      record = Soak::Record.new(directory: File.join(work, 'run'))
      runner = FailingSsh.new(work, "ssh: Could not resolve hostname pi4.lab.example: nodename nor servname provided\n")
      outcome = Soak::SshLogin.new(identity: File.join(work, 'id'), host: 'Pi4.Lab.Example', port: 2222, known_hosts: record.known_hosts,
                                   runner: runner).call(name: 'soak-inspect-1', command: 'echo', input: nil)
      refute_includes outcome.error, 'pi4.lab.example'
      refute_includes outcome.error.downcase, 'pi4.lab.example'
      assert_includes outcome.error, 'Could not resolve hostname MACHINE'
      assert_equal :host_error, outcome.state
    end
  end

  # On QEMU the verify keeps two screenshots of the machine's screen 61 s apart in the
  # record, owner-only, for a person to look at; the judge reads neither.
  def test_the_qemu_soak_keeps_two_screenshots_61_s_apart
    Dir.mktmpdir('soak-screens') do |work|
      record = Soak::Record.new(directory: File.join(work, 'run'))
      clock = Clock.new(START)
      taken = []
      image = Erx::Ppm::Image.new(width: 1, height: 1, pixels: "\x01\x02\x03".b)
      Soak.screenshots(lambda { |index|
        taken << [index, clock.now]
        image
      }, record: record, clock: clock)
      assert_equal [[0, START], [1, START + 61]], taken
      %w[screen-0.ppm screen-1.ppm].each do |name|
        assert_equal image.to_ppm, File.binread(record.path(name))
        assert_equal 0o600, File.stat(record.path(name)).mode & 0o777
      end
    end
  end
end
