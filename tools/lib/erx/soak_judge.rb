# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'json'
require 'time'
require_relative 'block_device'
require_relative 'crash_frame'
require_relative 'error'
require_relative 'json_input'
require_relative 'line_escape'

module Erx
  # The soak's judge (docs/design-platforms.md, "The soak"): one pure function from a
  # soak's record, the logins the driver ran and what they printed, and the machine's
  # console log to a report, every check passed, failed or unknown and the soak's answer
  # passed, failed or incomplete. Nothing here runs a command or reads a clock, so a kept
  # record is judged again by a corrected judge and every decision is tested over records
  # a test makes. The driver asks the same per-round findings after each round, so it
  # stops at the first round the judge fails (round_failure).
  #
  # Every byte the machine printed is untrusted: each reader bounds what it takes, a text
  # that is not what it should be leaves its figure a gap or its round unreadable, never a
  # value, and what a report quotes of it passes through LineEscape. Only the record's
  # own files, which the driver wrote, raise when they do not parse (Refused).
  module SoakJudge
    # A record file that does not parse: the judge names the file and line and gives no
    # answer for it.
    class Refused < Error; end

    # The figures the growth rule follows of each domain the soak follows.
    COUNTS = %w[processes atoms ets_tables modules threads].freeze
    # The rule needs quarters of at least 30 rounds.
    MIN_ROUNDS = 120
    CLOCK_SECONDS = 60
    TOP_ROWS = 18
    QUOTED_BYTES = 200
    # The longest harness.txt line: Soak::MAX_ERROR bytes, each escaped to at most 10.
    HARNESS_BYTES = 40_960
    # The states a quote's state line names (erx_quotes_view:state/3).
    QUOTE_LINE_STATES = %w[waiting no_data fresh stale].freeze
    # What a record may expect of a quote at the end, by the sorted keys of its object: a
    # quote that ran a whole soak has had data, so it is fresh or, its source failing,
    # stale with a reason.
    EXPECTED = { %w[state] => 'fresh', %w[reason state] => 'stale' }.freeze
    # A quote's name and a stale quote's reason as record.json gives them: one word each,
    # as a state line prints them; matched as bytes, so text that is not UTF-8 is refused
    # rather than raised on.
    QUOTE_NAME = /\A[a-z]{1,16}\z/n
    QUOTE_REASON = /\A[\x21-\x7e]{1,64}\z/n
    KINDS = %w[setup inspect write read].freeze
    STATES = %i[succeeded failed timed_out host_error].freeze
    # The checks every inspect answers, in the order the report lists them.
    ROUND_CHECKS = %w[readable ps top clock kiosk domains reset].freeze
    UNITS = 'KMGTPE'
    RESET = /erx: end reset\r?$/n
    NOT_REPORTED = '[not reported]'
    UNSUPPORTED = '[unsupported]'
    # A value /proc prints for a figure with no number (erx_render:value/1).
    GAP = /\A\[(?:partial|unknown|unsupported|error|timeout [0-9]{1,20})\]\z/

    # A check's outcome: its name, :passed, :failed or :unknown, and for a failure or an
    # unknown the round, the host's time and the evidence, already escaped.
    Check = Data.define(:name, :status, :round, :at, :evidence)
    # What one round says of one check when it does not pass: :failed or :unknown, and
    # the evidence, not yet escaped.
    Finding = Data.define(:status, :evidence)
    # A figure: a number, or a gap (value nil) with the reason the machine printed; partial
    # names the reporter of a partial figure, and step is one unit of the figure as the
    # machine printed it, 1 for a count and 1024 for free memory printed in M.
    Figure = Data.define(:value, :reason, :partial, :step)
    # A /proc status file: its figures by name, or, when the file is a gap (`[unsupported]`,
    # `[error]`, missing or unreadable), no figures and the gap's reason.
    StatusFile = Data.define(:fields, :gap)
    # top -b's display: the time of day of its first line in seconds (nil when it printed
    # none), whether it printed a Mem line, free memory in KiB and its count of process rows
    # (nil when it printed no PID header).
    Top = Data.define(:time, :mem, :free, :rows)
    # One inspect's readings: its round and host end time, ps's text and top's display (nil
    # for a part the output lacked), each status file, the domains' by id, and the first
    # part that is not what it should be.
    Inspect = Data.define(:round, :ended, :ps, :top, :status, :apps, :dashboard, :domains, :unreadable)
    # What a read-back returned, kept instead of its bytes.
    Readback = Data.define(:size, :sha256, :first_difference)
    # One login of the record: its round, kind (KINDS), state (STATES), exit status and
    # host end time; an inspect's output bytes, a read-back's evidence, and a failed
    # login's error output and raw output, both already escaped.
    Login = Data.define(:round, :kind, :state, :exit, :ended, :output, :readback, :error, :raw)
    # A quote's expected last state at the soak's end: fresh, or stale with the reason its
    # state line ends with (nil for fresh).
    Quote = Data.define(:state, :reason)
    # The parsed record: each quote's expected Quote by name, as the driver wrote them from
    # the boot's sources, its logins, whether the driver ran every round and the closing
    # round, and the seeded fault its image carries, or nil.
    # The harness's failure, when the QEMU boot ended timed out or failed, is kept as
    # harness, already escaped, or nil.
    Record = Data.define(:quotes, :logins, :whole, :seed, :harness)
    # The seeded faults a record may name, each with the series whose growth the judge
    # must fail on it (docs/design-platforms.md, "The soak's own tests"): the leaking
    # fixture keeps an ETS table of the dashboard's for every answer.
    SEEDS = { 'leaking' => 'dashboard.ets_tables' }.freeze
    # A seeded soak's result: :caught when the growth rule failed on the seed's series,
    # whatever else failed, and :missed otherwise, with the rule's evidence.
    Seed = Data.define(:name, :series, :status, :evidence)
    # The answer, the checks and notes, and the Seed of a seeded record, or nil.
    Report = Data.define(:answer, :checks, :notes, :seed)

    MISSING = StatusFile.new(fields: {}.freeze, gap: 'missing')
    UNREADABLE = 'unreadable'

    module_function

    # The report for record, a Record, and console, the console log's bytes or nil.
    def judge(record, console:)
      inspects = record.logins.select { |login| login.kind == 'inspect' && login.state == :succeeded }.map { |login| inspect_of(login) }
      checks = [login_check(record.logins), *round_checks(inspects), data_check(record.logins),
                quotes_check(console, expected: record.quotes), growth_check(inspects)]
      notes = [*record.harness&.then { |text| "harness: #{text}" }, *attribution(console, record.logins),
               *partial_notes(inspects), *unreported_notes(inspects)]
      Report.new(answer: answer(checks, whole: record.whole && record.harness.nil?), checks: checks.freeze, notes: notes.freeze,
                 seed: record.seed && seed_of(record.seed, inspects))
    end

    # The exit status of a soak's tool: 0 for a seeded soak whose seed was caught and for
    # a plain soak that passed, 1 otherwise.
    def exit_status(report)
      caught = report.seed ? report.seed.status == :caught : report.answer == :passed
      caught ? 0 : 1
    end

    # The report as text, one line per check and note and the answer last.
    def text(report)
      lines = report.checks.map do |check|
        where = check.round ? " (round #{check.round} at #{check.at})" : ''
        "check #{check.name}: #{check.status}#{where}#{check.evidence ? ": #{check.evidence}" : ''}"
      end
      seed = report.seed && "seed #{report.seed.name}: #{report.seed.status}: #{report.seed.series}#{report.seed.evidence && ": #{report.seed.evidence}"}"
      [*lines, *report.notes.map { |note| "note: #{note}" }, *seed, "answer: #{report.answer}"].join("\n") << "\n"
    end

    # The answer: failed when a check failed, passed only when every check passed and the
    # driver ran every round and the closing round, and otherwise incomplete.
    def answer(checks, whole:)
      return :failed if checks.any? { |check| check.status == :failed }

      whole && checks.all? { |check| check.status == :passed } ? :passed : :incomplete
    end

    # The parsed record of a record directory's file texts, refusing any file that does
    # not parse with its name and line.
    def parse(files)
      meta = json_object(files.fetch('record.json'), name: 'record.json')
      quotes = quotes_of(meta['quotes'])

      logins = files.fetch('logins.jsonl').each_line.with_index(1).map do |line, number|
        name = "logins.jsonl line #{number}"
        login_of(json_object(line, name: name), name: name)
      end
      finish = files['end.json'] && json_object(files['end.json'], name: 'end.json')
      whole = !finish.nil? && finish['closing'] == true && finish['stop'].nil?
      seed = meta['seed']
      raise Refused, "record.json: seed is not one of #{SEEDS.keys.join(', ')}" unless seed.nil? || SEEDS.key?(seed)

      Record.new(quotes: quotes, logins: logins.freeze, whole: whole, seed: seed, harness: harness_of(files['harness.txt']))
    end

    # The expected quotes of record.json's quotes object, which the driver wrote: each
    # name maps to {"state": "fresh"} or {"state": "stale", "reason": REASON}.
    def quotes_of(value)
      raise Refused, 'record.json: quotes is not a non-empty object' unless value.is_a?(Hash) && !value.empty?

      value.to_h { |name, quote| [name, quote_of(name, quote)] }.freeze
    end

    def quote_of(name, quote)
      refuse = ->(why) { raise Refused, "record.json: quote #{name.byteslice(0, 32).dump}: #{why}" }
      refuse.call('the name is not one lowercase word') unless name.b.match?(QUOTE_NAME)
      unless quote.is_a?(Hash) && EXPECTED[quote.keys.sort] == quote['state']
        refuse.call('not {"state": "fresh"} or {"state": "stale", "reason": REASON}')
      end
      reason = quote['reason']
      refuse.call('the reason is not one printable ASCII word') unless reason.nil? || (reason.is_a?(String) && reason.b.match?(QUOTE_REASON))

      Quote.new(state: quote['state'], reason: reason)
    end

    def json_object(text, name:)
      value = begin
        JsonInput.parse(text, label: name)
      rescue Erx::Error => e
        raise Refused, e.message
      end
      raise Refused, "#{name}: not a JSON object" unless value.is_a?(Hash)

      value
    end

    # A login of a logins.jsonl row, which the driver wrote with row_of.
    def login_of(row, name:)
      fields = { 'round' => Integer, 'login' => String, 'state' => String, 'ended' => String }
      fields.each { |key, type| raise Refused, "#{name}: #{key} is not a #{type}" unless row[key].is_a?(type) }
      raise Refused, "#{name}: login #{row['login'].dump} is not one of #{KINDS.join(', ')}" unless KINDS.include?(row['login'])

      state = STATES.find { |known| known.to_s == row['state'] }
      raise Refused, "#{name}: state #{row['state'].dump} is not one of #{STATES.join(', ')}" unless state

      %w[output error raw].each { |key| raise Refused, "#{name}: #{key} is not a String" unless row[key].nil? || row[key].is_a?(String) }
      raise Refused, "#{name}: exit is not an Integer" unless row['exit'].nil? || row['exit'].is_a?(Integer)
      raise Refused, "#{name}: ended is not an ISO 8601 time" unless iso8601?(row['ended'])

      Login.new(round: row['round'], kind: row['login'], state: state, exit: row['exit'], ended: row['ended'],
                output: row['output'] && decode(row['output'], name: name),
                readback: readback_of(row, name: name), error: row['error'], raw: row['raw'])
    end

    # harness.txt's one line, escaped when it was kept, so printable ASCII alone, at most
    # HARNESS_BYTES; nil when the record has none.
    def harness_of(text)
      return nil unless text
      raise Refused, 'harness.txt line 1: not one line of printable text' unless text.match?(/\A[\x20-\x7e]{1,#{HARNESS_BYTES}}\n\z/)

      text.chomp
    end

    def iso8601?(text)
      Time.iso8601(text)
      true
    rescue ArgumentError
      false
    end

    def decode(text, name:)
      text.unpack1('m0')
    rescue ArgumentError
      raise Refused, "#{name}: output is not base64"
    end

    # A succeeded read-back's row holds its evidence; any other row holds none.
    def readback_of(row, name:)
      back = row['readback']
      return nil if back.nil? && !(row['login'] == 'read' && row['state'] == 'succeeded')

      sound = back.is_a?(Hash) && back['size'].is_a?(Integer) && back['sha256'].is_a?(String) &&
              (back['first_difference'].nil? || back['first_difference'].is_a?(Integer))
      raise Refused, "#{name}: readback is not a size, a sha256 and a first_difference" unless sound

      Readback.new(size: back['size'], sha256: back['sha256'], first_difference: back['first_difference'])
    end

    # The logins.jsonl row of a login: the driver's one writer of the format login_of reads.
    def row_of(login)
      { 'round' => login.round, 'login' => login.kind, 'state' => login.state.to_s, 'exit' => login.exit, 'ended' => login.ended,
        'output' => login.output && [login.output].pack('m0'),
        'readback' => login.readback&.to_h&.transform_keys(&:to_s), 'error' => login.error, 'raw' => login.raw }.compact
    end

    # login: every login was admitted and ended in time with status 0; one the host's own
    # tools failed decides nothing about the machine.
    def login_check(logins)
      bad = logins.find { |login| %i[failed timed_out].include?(login.state) }
      return check_of('login', bad, failed("#{bad.kind} #{bad.state} (exit #{bad.exit.inspect}): #{bad.error}")) if bad
      return Check.new(name: 'login', status: :unknown, round: nil, at: nil, evidence: 'no login ran') if logins.empty?

      host = logins.find { |login| login.state == :host_error }
      return check_of('login', host, unknown("the host's tools failed: #{host.error}")) if host

      passed('login')
    end

    # Each of ROUND_CHECKS over the rounds in order: the first failure decides, and
    # otherwise any round that could not tell makes the check unknown.
    def round_checks(inspects)
      if inspects.empty?
        return ROUND_CHECKS.map { |name| Check.new(name: name, status: :unknown, round: nil, at: nil, evidence: 'no inspect ran') }
      end

      found = inspects.zip(previous_rounds(inspects)).map { |round, before| [round, round_findings(round, first: inspects.first, before: before)] }
      ROUND_CHECKS.map do |name|
        rounds = found.filter_map { |round, findings| findings[name] && [round, findings[name]] }
        decided = rounds.find { |_, finding| finding.status == :failed } || rounds.find { |_, finding| finding.status == :unknown }
        decided ? check_of(name, *decided) : passed(name)
      end
    end

    # What one round says of each of ROUND_CHECKS, nil for a check it passes, against the
    # first round (domain ids) and the round before (uptime, nil for the first).
    def round_findings(round, first:, before:)
      { 'readable' => round.unreadable && Finding.new(status: :failed, evidence: "unreadable #{round.unreadable}"),
        'ps' => ps_finding(round), 'top' => top_finding(round), 'clock' => clock_finding(round),
        'kiosk' => kiosk_finding(round), 'domains' => domains_finding(round, first: first),
        'reset' => reset_finding(round, before) }
    end

    # The first check one round fails, as [name, Finding], or nil: the driver stops there.
    def round_failure(round, first:, before:)
      round_findings(round, first: first, before: before).find { |_, finding| finding&.status == :failed }
    end

    # Each round's round before, against which its uptime is compared.
    def previous_rounds(inspects) = [nil, *inspects]

    def ps_finding(round)
      return unknown('no ps output') unless round.ps

      commands = round.ps.lines.drop(1).map do |line|
        _pid, _tt, _stat, _time, command = line.split
        command
      end
      missing = %w[rc ps].reject { |name| commands.include?(name) }
      missing.empty? ? nil : failed("ps lists no #{missing.join(' and no ')}")
    end

    def top_finding(round)
      top = round.top
      return unknown('no top output') unless top
      return failed('top printed no Mem line') unless top.mem
      return failed('top printed no PID header') unless top.rows
      return failed("top printed #{top.rows} process rows, more than #{TOP_ROWS}") if top.rows > TOP_ROWS

      nil
    end

    # The machine's time of day against the host's at the login's end, counted around
    # midnight, so 23:59:50 and 00:00:20 are 30 s apart.
    def clock_finding(round)
      shown = round.top&.time
      return unknown('top printed no time of day') unless shown

      host = Time.iso8601(round.ended).utc
      distance = (shown - ((host.hour * 3600) + (host.min * 60) + host.sec)) % 86_400
      apart = [distance, 86_400 - distance].min
      apart > CLOCK_SECONDS ? failed("the machine read #{clock_text(shown)}, #{apart} s from the host's #{host.strftime('%H:%M:%S')}") : nil
    end

    def clock_text(seconds) = format('%02d:%02d:%02d', seconds / 3600, seconds / 60 % 60, seconds % 60)

    def kiosk_finding(round)
      file = round.dashboard
      return unknown("the dashboard's record is #{file.gap}") if file.gap

      state = figure(file, 'state')
      ends = figure(file, 'ends')
      return unknown("the dashboard's state is a gap: #{state.reason}") if state.value.nil?
      return failed("the dashboard's state is #{state.value}") unless state.value == 'running'
      return unknown("the dashboard's ends is a gap: #{ends.reason || 'not a number'}") unless ends.value.is_a?(Integer)
      return failed("the dashboard's ends is #{ends.value}") if ends.value.positive?

      nil
    end

    # Each configured domain, by boot_order's names, has exactly one running domain, under
    # the id it had in the first round. A gap in this round's domain records, or in the
    # first round's, leaves the round unknown: a domain whose state or name is a gap may be
    # the one that is running.
    def domains_finding(round, first:)
      names = boot_order(round)
      return unknown('no readable boot_order') unless names

      gap = domain_gap(round, names: names)
      return unknown(gap) if gap

      gap = domain_gap(first, names: names)
      return unknown("in the first round, #{gap}") if gap

      now = running(round)
      was = running(first)
      names.each do |name|
        ids = now.fetch(name, [])
        return failed("#{name} has #{ids.size} running domains") unless ids.size == 1
        return failed("#{name} runs as domain #{ids.first}, not #{was.fetch(name, []).first.inspect} as in the first round") unless was[name] == ids
      end
      nil
    end

    # The first domain record of round that may be one of names' and whose name or state
    # is a gap, described, or nil: a record whose name is another's, a session's, cannot be
    # the one running.
    def domain_gap(round, names:)
      id, file = round.domains.find do |_id, record|
        name = figure(record, 'name').value
        (name.nil? || names.include?(name)) && figure(record, 'state').value.nil?
      end
      return nil unless id

      file.gap ? "domain #{id}'s record is #{file.gap}" : "domain #{id}'s name or state is a gap"
    end

    # The ids of round's running domains by name.
    def running(round)
      round.domains.select { |_id, file| figure(file, 'state').value == 'running' }
           .group_by { |_id, file| figure(file, 'name').value }.transform_values { |rows| rows.map(&:first) }
    end

    # boot_order as /proc prints a list of names, [<<"a">>,<<"b">>], or nil.
    def boot_order(round)
      value = figure(round.apps, 'boot_order').value
      return nil unless value.is_a?(String) && /\A\[(?:<<"[a-z0-9_]+">>(?:,<<"[a-z0-9_]+">>)*)?\]\z/.match?(value)

      value.scan(/<<"([a-z0-9_]+)">>/).flatten
    end

    # The machine booted between two rounds when its uptime went down: compared with the
    # round before, not the first, so a late reset shows.
    def reset_finding(round, before)
      now = uptime(round)
      return unknown('no uptime') if now.nil?
      return nil if before.nil?

      was = uptime(before)
      return nil if was.nil?

      now < was ? failed("uptime #{now} ns is below the previous round's #{was} ns") : nil
    end

    def uptime(round) = figure(round.status, 'uptime').value.then { |value| value.is_a?(Integer) ? value : nil }

    # /data: each read-back returned exactly payload M, judged by its digest against the
    # payload made again from its number.
    def data_check(logins)
      reads = logins.select { |login| login.kind == 'read' && login.state == :succeeded }
      return Check.new(name: 'data', status: :unknown, round: nil, at: nil, evidence: 'no read-back ran') if reads.empty?

      wrong = reads.lazy.filter_map { |login| readback_finding(login.readback, number: login.round - 1)&.then { |finding| [login, finding] } }.first
      wrong ? check_of('data', *wrong) : passed('data')
    end

    # A read-back of file number that is not exactly its payload, as a failed Finding, or nil.
    def readback_finding(readback, number:)
      return nil if readback.sha256 == digest(payload(number))

      failed("file #{number} returned #{readback.size} bytes, differing from its payload at offset #{readback.first_difference.inspect}")
    end

    # Payload N, the 256 KiB the write login of round N types: the block suite's
    # power-cut files' rule.
    def payload(number) = BlockDevice.data_content(number, bytes: 256 * 1024)

    # The digest of a file's every byte.
    def digest(bytes) = Digest::SHA256.hexdigest(bytes)

    # The read-back's evidence: what the record keeps of bytes instead of the bytes.
    def readback(bytes, number:)
      expected = payload(number)
      offset = (0...[bytes.bytesize, expected.bytesize].min).find { |index| bytes.getbyte(index) != expected.getbyte(index) }
      offset ||= bytes.bytesize == expected.bytesize ? nil : [bytes.bytesize, expected.bytesize].min
      Readback.new(size: bytes.bytesize, sha256: digest(bytes), first_difference: offset)
    end

    # quotes: within the console's one whole span, from the last `erx_syslog: start` to the
    # `soak: end` mark, each quote the record expects has its last state line in its
    # expected state, expected a Hash of names to Quote.
    def quotes_check(console, expected:)
      return quotes_check_of(unknown('no console log')) unless console

      lines = console_lines(console)
      start = lines.rindex { |line| line.include?('erx_syslog: start') }
      return quotes_check_of(unknown('the console has no erx_syslog: start line')) unless start

      finish = (start...lines.size).find { |index| lines[index] == 'soak: end' }
      return quotes_check_of(unknown('the console has no soak: end mark after the log service started')) unless finish

      span = lines[(start + 1)...finish]
      loss = span.find { |line| line.include?('erx_syslog:') }
      return quotes_check_of(unknown("the console span has a log service line: #{loss}")) if loss

      last = {}
      span.each do |line|
        index = line.index('quotes: ')
        next unless index

        words = line[(index + 8)..].split(' ')
        return quotes_check_of(unknown("a quotes line does not parse: #{line}")) unless words.size == 4

        name, state, = words
        last[name] = words if quote_state?(state)
      end
      expected.each do |name, quote|
        seen = last[name]
        return quotes_check_of(failed("no quotes line for #{name}")) unless seen

        _, state, _, reason = seen
        next if state == quote.state && (quote.reason.nil? || reason == quote.reason)

        return quotes_check_of(failed("quotes: #{seen.join(' ')}, not #{[quote.state, *quote.reason].join(' ')}"))
      end
      passed('quotes')
    end

    # Whether a quotes line's second word makes it a quote's state line (erx_quotes_view's
    # states): the dashboard also logs each quote's history request, `NAME history ...`,
    # which says nothing of the quote's state.
    def quote_state?(state) = QUOTE_LINE_STATES.include?(state)

    def quotes_check_of(finding) = Check.new(name: 'quotes', status: finding.status, round: nil, at: nil, evidence: escape(finding.evidence))

    # The console's lines without their line ends, as binary text.
    def console_lines(console) = console.b.split("\n").map { |line| line.delete_suffix("\r") }

    # growth: no followed series moves one way between the second quarter and the last.
    def growth_check(inspects)
      return growth_check_of(unknown("#{inspects.size} rounds, fewer than the #{MIN_ROUNDS} the rule needs")) if inspects.size < MIN_ROUNDS

      verdicts = verdicts_of(inspects)
      grew, _, evidence = verdicts.find { |_, verdict, _| verdict == :failed }
      return growth_check_of(failed("#{grew}: #{evidence}")) if grew

      unjudged, _, evidence = verdicts.find { |name, verdict, _| verdict == :unknown || (name == 'memory_free' && verdict == :not_reported) }
      return growth_check_of(unknown("#{unjudged}: #{evidence}")) if unjudged

      passed('growth')
    end

    # The Seed of a record seeded with name: the growth rule over its series alone, so a
    # series that failed before it in the growth check's order cannot hide it.
    def seed_of(name, inspects)
      series_name = SEEDS.fetch(name)
      figures = series(inspects).to_h.fetch(series_name)
      verdict, evidence = inspects.size < MIN_ROUNDS ? [:unknown, "#{inspects.size} rounds"] : grown(figures, memory: false)
      Seed.new(name: name, series: series_name, status: verdict == :failed ? :caught : :missed, evidence: evidence && escape(evidence))
    end

    def growth_check_of(finding) = Check.new(name: 'growth', status: finding.status, round: nil, at: nil, evidence: escape(finding.evidence))

    # The series by name: free memory, and each count of each configured domain and of
    # the dashboard's domain, a figure per round (a gap when the round lacks it).
    def series(inspects)
      names = inspects.flat_map { |round| boot_order(round) || [] }.uniq
      followed = names.map { |name| [name, ->(round) { domain_record(round, name) }] }
      followed << ['dashboard', ->(round) { dashboard_domain(round) }]
      counts = followed.flat_map do |name, find|
        COUNTS.map { |count| ["#{name}.#{count}", inspects.map { |round| count_of(find.call(round), count) }] }
      end
      [['memory_free', inspects.map { |round| round.top ? round.top.free : gap('no top output') }], *counts]
    end

    def domain_record(round, name) = round.domains.values.find { |file| figure(file, 'name').value == name } || MISSING

    def dashboard_domain(round)
      id = figure(round.dashboard, 'domain').value
      id ? round.domains.fetch(id.to_s, MISSING) : MISSING
    end

    def count_of(file, name)
      count = figure(file, name)
      count.value.nil? || count.value.is_a?(Integer) ? count : gap('a count that is not a number')
    end

    # Whether a gap says the machine does not report this figure at all: the record has no
    # such line, or its reporter marks the field `[unsupported]`. A record that is a gap
    # as a whole says nothing of any one figure.
    def unmeasured?(figure) = [NOT_REPORTED, UNSUPPORTED].include?(figure.reason)

    # [name, verdict, evidence] for each series: the one source of what growth judges and
    # of which series the notes call not reported.
    def verdicts_of(inspects) = series(inspects).map { |name, figures| [name, *grown(figures, memory: name == 'memory_free')] }

    # :passed, :failed, :unknown or :not_reported, with the evidence, for one series.
    def grown(figures, memory:)
      # Not reported only when no round has a number for it, each because the record holds
      # no such figure or its reporter says it cannot measure it (`[unsupported]`, as
      # Fiasco's kernel says of a domain's threads); a series that is a gap for any other
      # reason in some round, or whose record is missing, is unknown.
      if figures.none?(&:value)
        return figures.all? { |figure| unmeasured?(figure) } ? [:not_reported, 'no number in any round'] : [:unknown, 'no number in any round']
      end

      second, last = quarters(figures)
      short = [second, last].any? { |quarter| quarter.count(&:value) * 2 < quarter.size }
      return [:unknown, 'too few numbers in its second or last quarter'] if short

      before = median(second.filter_map(&:value))
      after = median(last.filter_map(&:value))
      moved = memory ? before - after : after - before
      moved > allowance([*second, *last], medians: [before, after]) ? [:failed, "median #{before} in the second quarter, #{after} in the last"] : [:passed, nil]
    end

    # One step of the unit the machine printed the two medians in: 1 for a count, and for
    # free memory the coarser of the medians' units, 1024 KiB when either was printed in
    # M. A median is an observed value; where it was printed in more than one unit, the
    # coarsest counts, since each of those figures stands for it.
    def allowance(figures, medians:) = figures.filter_map { |figure| figure.step if medians.include?(figure.value) }.max

    # The second and last of four quarters, at floor(size * k / 4); the first is warm-up
    # and the third the distance between them, neither compared.
    def quarters(figures)
      size = figures.size
      [figures[(size / 4)...(size / 2)], figures[(size * 3 / 4)..]]
    end

    # The lower middle value, always one that was observed.
    def median(values) = values.sort[(values.size - 1) / 2]

    def unreported_notes(inspects)
      return [] if inspects.size < MIN_ROUNDS

      verdicts_of(inspects).filter_map { |name, verdict, _| "#{name} is not reported" if verdict == :not_reported && name != 'memory_free' }
    end

    def partial_notes(inspects)
      reporter = inspects.filter_map { |round| round.top&.free&.partial }.first
      reporter ? ["memory_free is partial, reporter #{reporter}"] : []
    end

    # What the console says of a failure: from the soak's boot to the next boot line.
    def attribution(console, logins)
      return [] unless console && logins.any? { |login| %i[failed timed_out].include?(login.state) }

      bytes = console.b
      boots = bytes.enum_for(:scan, /^erXos\r?\n/n).map { Regexp.last_match.begin(0) }
      after = bytes.byteslice(boots.first.to_i, bytes.bytesize)
      next_boot = boots[1] ? boots[1] - boots.first.to_i : nil
      before = next_boot ? after.byteslice(0, next_boot) : after
      ["console: #{attribution_of(before, next_boot: !next_boot.nil?)}"]
    end

    def attribution_of(text, next_boot:)
      frame = CrashFrame.read(text)
      return "a crash record that does not read: #{frame.reason}" unless %i[valid absent].include?(frame.status)

      cause = frame.record && frame.record['cause']
      return 'a missed pet: a watchdog crash record, then erx: end reset' if cause == CrashFrame::CAUSE[:watchdog] && RESET.match?(text)
      return 'a halt of the root task outside an ordered shutdown: a crash record of a halt' if cause == CrashFrame::CAUSE[:halt]
      return 'a fault of the root task: a crash record of a fault' if cause && cause != CrashFrame::CAUSE[:watchdog]
      return 'a requested end: erx: end reset or erx: end off with no crash record' if frame.status == :absent && /erx: end (?:reset|off)\r?$/n.match?(text)
      return 'a reset nobody logged: a boot line with nothing before it' if next_boot

      'a hang nothing reset: no boot line after the soak\'s'
    end

    # One inspect login's readings.
    def inspect_of(login) = read_inspect(round: login.round, ended: login.ended, output: login.output.to_s)

    # The readings of an inspect's output, split at its `soak: SECTION` lines.
    def read_inspect(round:, ended:, output:)
      parts = sections(output)
      # A domain section with no text is a domain that ended between the inspect's glob of
      # /proc/domains and its cat, as each login's session domain does: it is no record.
      files = parts.select { |name, text| %w[status apps dashboard].include?(name) || (name.start_with?('domain ') && !text.empty?) }
                   .transform_values { |text| status_file(text) }
      bad = files.find { |_, file| file.gap == UNREADABLE }&.first
      domains = files.filter_map { |name, file| [name.delete_prefix('domain /proc/domains/').delete_suffix('/status'), file] if name.start_with?('domain ') }.to_h
      Inspect.new(round: round, ended: ended, ps: parts['ps'], top: parts['top']&.then { |text| top(text) },
                  status: files.fetch('status', MISSING), apps: files.fetch('apps', MISSING),
                  dashboard: files.fetch('dashboard', MISSING), domains: domains.freeze,
                  unreadable: bad && "#{bad} #{quote(parts[bad])}")
    end

    def sections(output)
      output.b.split("\n").each_with_object({}) do |line, parts|
        if line.start_with?('soak: ')
          parts[line.delete_prefix('soak: ')] = +''
        elsif parts.any?
          parts[parts.keys.last] << line << "\n"
        end
      end
    end

    # A /proc status file: tab-separated name, value and reporter per line; or one
    # `[unsupported]` or `[error]` line, a gap; anything else a gap that is UNREADABLE.
    def status_file(text)
      return StatusFile.new(fields: {}.freeze, gap: text.strip) if ["[unsupported]\n", "[error]\n"].include?(text)

      lines = text.split("\n")
      rows = lines.map { |line| line.split("\t", -1) }
      return StatusFile.new(fields: {}.freeze, gap: UNREADABLE) if lines.empty? || rows.any? { |row| row.size != 3 || !/\A[a-z_]+\z/.match?(row[0]) }

      StatusFile.new(fields: rows.to_h { |name, value, _reporter| [name, value_of(value)] }.freeze, gap: nil)
    end

    # A file's figure of name: a gap whose reason names the file's own (`file [unsupported]`,
    # never a field's `[unsupported]`) when the file is a gap, and NOT_REPORTED when the
    # file holds no such line.
    def figure(file, name) = file.gap ? gap("file #{file.gap}") : file.fields.fetch(name) { gap(NOT_REPORTED) }

    def value_of(text)
      return gap(text) if GAP.match?(text)

      Figure.new(value: /\A-?[0-9]{1,30}\z/.match?(text) ? text.to_i : text, reason: nil, partial: nil, step: 1)
    end

    def gap(reason) = Figure.new(value: nil, reason: reason, partial: nil, step: 1)

    # top -b's display.
    def top(text)
      lines = text.split("\n")
      clock = lines.first&.match(/ ([0-9]{2}):([0-9]{2}):([0-9]{2})\z/)
      header = lines.index { |line| line.split.first == 'PID' }
      mem = lines.find { |line| line.start_with?('Mem') }
      Top.new(time: clock && ((clock[1].to_i * 3600) + (clock[2].to_i * 60) + clock[3].to_i),
              mem: !mem.nil?, free: mem ? free_memory(mem) : gap('no Mem line'),
              rows: header && lines.drop(header + 1).count { |line| !line.strip.empty? })
    end

    # Free memory from a Mem line, normalized to KiB: `1500M Free`, partial when the
    # line's label or the figure names its reporter, `- Free [why]` a gap.
    def free_memory(line)
      label = line[/\AMem \(([a-z ]{1,40})\):/, 1]
      found = line.match(/(?:\A|, |: )([0-9]{1,4})([KMGTPE]) Free(?: \(([a-z ]{1,40})\))?/)
      return gap(line[/- Free( \[[a-z ]{1,40}\])?/, 1]&.strip || line[/\AMem (\[[a-z ]{1,40}\])/, 1] || 'unreadable Mem line') unless found

      Figure.new(value: kib(found[1].to_i, found[2]), reason: nil, partial: found[3] || label, step: kib(1, found[2]))
    end

    # A count of top's units, each 1024 of the one before, in KiB.
    def kib(count, unit) = count * (1024**UNITS.index(unit))

    def failed(evidence) = Finding.new(status: :failed, evidence: evidence)
    def unknown(evidence) = Finding.new(status: :unknown, evidence: evidence)
    def passed(name) = Check.new(name: name, status: :passed, round: nil, at: nil, evidence: nil)

    # The check of a finding of one round or login.
    def check_of(name, where, finding)
      Check.new(name: name, status: finding.status, round: where.round, at: where.ended, evidence: escape(finding.evidence))
    end

    def quote(text) = text.to_s.byteslice(0, QUOTED_BYTES).dump
    def escape(text) = LineEscape.escape(text.to_s.byteslice(0, 4 * QUOTED_BYTES))
  end
end
