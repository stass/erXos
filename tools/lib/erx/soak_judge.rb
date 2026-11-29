# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'time'
require_relative 'block_device'
require_relative 'crash_frame'
require_relative 'error'
require_relative 'line_escape'

module Erx
  # The soak's judge (docs/design-platforms.md, "The soak"): one pure function from a
  # soak's record, the logins the driver ran and what they printed, and the machine's
  # console log to a report, every check passed, failed or unknown and the soak's answer
  # passed, failed or incomplete. Nothing here runs a command or reads a clock, so a kept
  # record is judged again by a corrected judge and every decision is tested over records
  # a test makes.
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
    # A median moves by at most this many units, KiB for free memory, between quarters
    # of a stationary series.
    ALLOWANCE = 1
    CLOCK_SECONDS = 60
    TOP_ROWS = 18
    QUOTED_BYTES = 200
    # Each quote's expected last state at the end, per target: on QEMU the fixture
    # answers btc with 503 after its first answers (docs/design-platforms.md, "On QEMU").
    QUOTE_STATES = {
      'qemu' => { 'btc' => %w[stale {status,503}], 'eth' => ['fresh', nil], 'spx' => ['fresh', nil] },
      'board' => { 'btc' => ['fresh', nil], 'eth' => ['fresh', nil], 'spx' => ['fresh', nil] }
    }.freeze
    LOGINS = %w[setup inspect write read].freeze
    STATES = %w[succeeded failed timed_out host_error].freeze
    UNITS = 'KMGTPE'
    RESET = /erx: end reset\r?$/n
    NOT_REPORTED = '[not reported]'
    # A value /proc prints for a figure with no number (erx_render:value/1).
    GAP = /\A\[(?:partial|unknown|unsupported|error|timeout [0-9]{1,20})\]\z/

    # A check's outcome: its name, :passed, :failed or :unknown, and for a failure or an
    # unknown the round, the host's time and the evidence, already escaped.
    Check = Data.define(:name, :status, :round, :at, :evidence)
    # A figure: a number, or a gap (value nil) with the reason the machine printed.
    Figure = Data.define(:value, :reason, :partial)
    # One inspect's readings: its round and host time, and each part's reading, or nil for
    # a part the output lacked; unreadable names the first part that is not what it
    # should be.
    Inspect = Data.define(:round, :at, :ps, :top, :status, :apps, :dashboard, :domains, :unreadable)
    Report = Data.define(:answer, :checks, :notes)

    module_function

    # The report for record, a Hash of the record directory's parsed files ('record',
    # 'logins', 'end'), and console, the console log's bytes or nil.
    def judge(record, console:)
      meta = record.fetch('record')
      logins = record.fetch('logins')
      inspects = logins.select { |login| login['login'] == 'inspect' && login['state'] == 'succeeded' }
                       .map { |login| read_inspect(login) }
      checks = [login_check(logins), *round_checks(inspects), data_check(logins),
                quotes_check(console, target: meta.fetch('target')), growth_check(inspects)]
      notes = [*attribution(console, logins), *partial_notes(inspects), *unreported_notes(inspects)]
      Report.new(answer: answer(checks, record), checks: checks.freeze, notes: notes.freeze)
    end

    # The report as text, one line per check and note and the answer last.
    def text(report)
      lines = report.checks.map do |check|
        where = check.round ? " (round #{check.round} at #{check.at})" : ''
        "check #{check.name}: #{check.status}#{where}#{check.evidence ? ": #{check.evidence}" : ''}"
      end
      [*lines, *report.notes.map { |note| "note: #{note}" }, "answer: #{report.answer}"].join("\n") << "\n"
    end

    # The answer: failed when a check failed, passed only when every check passed and the
    # driver ran every round and the closing round, and otherwise incomplete.
    def answer(checks, record)
      return :failed if checks.any? { |check| check.status == :failed }

      finish = record['end']
      whole = finish.is_a?(Hash) && finish['closing'] == true && finish['stop'].nil?
      whole && checks.all? { |check| check.status == :passed } ? :passed : :incomplete
    end

    # The parsed record of a record directory's file texts, refusing any file that does
    # not parse with its name and line.
    def parse(files)
      record = json_object(files.fetch('record.json'), name: 'record.json')
      raise Refused, "record.json: target is not one of #{QUOTE_STATES.keys.join(', ')}" unless QUOTE_STATES.key?(record['target'])
      logins = files.fetch('logins.jsonl').each_line.with_index(1).map do |line, number|
        login_row(json_object(line, name: "logins.jsonl line #{number}"), name: "logins.jsonl line #{number}")
      end
      finish = files['end.json'] && json_object(files['end.json'], name: 'end.json')
      { 'record' => record, 'logins' => logins.freeze, 'end' => finish }.freeze
    end

    def json_object(text, name:)
      value = JSON.parse(text)
      raise Refused, "#{name}: not a JSON object" unless value.is_a?(Hash)

      value
    rescue JSON::ParserError => e
      raise Refused, "#{name}: #{e.message.lines.first.to_s.strip}"
    end

    def login_row(row, name:)
      fields = { 'round' => Integer, 'login' => String, 'state' => String, 'ended' => String }
      fields.each { |key, type| raise Refused, "#{name}: #{key} is not a #{type}" unless row[key].is_a?(type) }
      raise Refused, "#{name}: login #{row['login'].dump} is not one of #{LOGINS.join(', ')}" unless LOGINS.include?(row['login'])
      raise Refused, "#{name}: state #{row['state'].dump} is not one of #{STATES.join(', ')}" unless STATES.include?(row['state'])

      raise Refused, "#{name}: output is not a String" unless row['output'].nil? || row['output'].is_a?(String)
      raise Refused, "#{name}: readback is not an object" unless row['readback'].nil? || row['readback'].is_a?(Hash)
      Time.iso8601(row['ended'])
      row
    rescue ArgumentError
      raise Refused, "#{name}: ended is not an ISO 8601 time"
    end

    # login: every login was admitted and ended in time with status 0; one the host's own
    # tools failed decides nothing about the machine.
    def login_check(logins)
      failed = logins.find { |login| %w[failed timed_out].include?(login['state']) }
      return fail_check('login', failed, "#{failed['login']} #{failed['state']} (exit #{failed['exit'].inspect}): #{failed['error']}") if failed
      return Check.new(name: 'login', status: :unknown, round: nil, at: nil, evidence: 'no login ran') if logins.empty?

      host = logins.find { |login| login['state'] == 'host_error' }
      return unknown_check('login', host, "the host's tools failed: #{host['error']}") if host

      passed('login')
    end

    # The checks every inspect answers, each over the rounds in order: the first failure
    # decides, and otherwise any round that could not tell makes the check unknown.
    def round_checks(inspects)
      first = inspects.first
      previous = previous_rounds(inspects)
      checks = {
        'readable' => inspects.map { |round| round.unreadable && [:failed, round, "unreadable #{round.unreadable}"] },
        'ps' => inspects.map { |round| ps_finding(round) },
        'top' => inspects.map { |round| top_finding(round) },
        'clock' => inspects.map { |round| clock_finding(round) },
        'kiosk' => inspects.map { |round| kiosk_finding(round) },
        'domains' => inspects.map { |round| domains_finding(round, first: first) },
        'reset' => inspects.zip(previous).map { |round, before| reset_finding(round, before) }
      }
      checks.map do |name, findings|
        next Check.new(name: name, status: :unknown, round: nil, at: nil, evidence: 'no inspect ran') if inspects.empty?

        found = findings.compact
        decided = found.find { |status, _, _| status == :failed } || found.find { |status, _, _| status == :unknown }
        decided ? Check.new(name: name, status: decided[0], round: decided[1].round, at: decided[1].at, evidence: escape(decided[2])) : passed(name)
      end
    end

    # Each round's round before, against which its uptime is compared.
    def previous_rounds(inspects) = [nil, *inspects]

    def ps_finding(round)
      return [:unknown, round, 'no ps output'] unless round.ps

      commands = round.ps.lines.drop(1).map { |line| line.split[4] }
      missing = %w[rc ps].reject { |name| commands.include?(name) }
      missing.empty? ? nil : [:failed, round, "ps lists no #{missing.join(' and no ')}"]
    end

    def top_finding(round)
      top = round.top
      return [:unknown, round, 'no top output'] unless top
      return [:failed, round, 'top printed no Mem line'] unless top[:mem]
      return [:failed, round, "top printed #{top[:rows]} process rows, more than #{TOP_ROWS}"] if top[:rows] > TOP_ROWS

      nil
    end

    # The machine's time of day against the host's at the login's end, counted around
    # midnight, so 23:59:50 and 00:00:20 are 30 s apart.
    def clock_finding(round)
      shown = round.top && round.top[:time]
      return [:unknown, round, 'top printed no time of day'] unless shown

      host = Time.iso8601(round.at).utc
      distance = (shown - ((host.hour * 3600) + (host.min * 60) + host.sec)) % 86_400
      apart = [distance, 86_400 - distance].min
      apart > CLOCK_SECONDS ? [:failed, round, "the machine read #{clock_text(shown)}, #{apart} s from the host's #{host.strftime('%H:%M:%S')}"] : nil
    end

    def clock_text(seconds) = format('%02d:%02d:%02d', seconds / 3600, seconds / 60 % 60, seconds % 60)

    def kiosk_finding(round)
      record = round.dashboard
      return [:unknown, round, "the dashboard's record is #{record ? record[:status] : 'missing'}"] unless record.is_a?(Hash) && record[:fields]

      state = record[:fields]['state']
      ends = number(record[:fields]['ends'])
      return [:unknown, round, "the dashboard's state is a gap: #{state&.reason}"] if state.nil? || state.value.nil?
      return [:failed, round, "the dashboard's state is #{state.value}"] unless state.value == 'running'
      return [:unknown, round, "the dashboard's ends is a gap: #{record[:fields]['ends']&.reason}"] if ends.nil?
      return [:failed, round, "the dashboard's ends is #{ends}"] if ends.positive?

      nil
    end

    # Each configured domain, by boot_order's names, has exactly one running domain, under
    # the id it had in the first round.
    def domains_finding(round, first:)
      names = boot_order(round)
      return [:unknown, round, 'no readable boot_order'] unless names
      return [:unknown, round, 'a domain record is a gap'] if round.domains.any? { |_id, record| record[:fields].nil? }

      running = round.domains.select { |_id, record| record[:fields]['state']&.value == 'running' }
                     .group_by { |_id, record| record[:fields]['name']&.value }.transform_values { |rows| rows.map(&:first) }
      names.each do |name|
        ids = running.fetch(name, [])
        return [:failed, round, "#{name} has #{ids.size} running domains"] unless ids.size == 1

        was = first && first.domains.find { |_id, record| record[:fields] && record[:fields]['name']&.value == name }&.first
        return [:failed, round, "#{name} runs as domain #{ids.first}, not #{was.inspect} as in the first round"] unless was == ids.first
      end
      nil
    end

    # boot_order as /proc prints a list of names, [<<"a">>,<<"b">>], or nil.
    def boot_order(round)
      value = round.apps.is_a?(Hash) && round.apps[:fields] && round.apps[:fields]['boot_order']&.value
      return nil unless value.is_a?(String) && /\A\[(?:<<"[a-z0-9_]+">>(?:,<<"[a-z0-9_]+">>)*)?\]\z/.match?(value)

      value.scan(/<<"([a-z0-9_]+)">>/).flatten
    end

    # The machine booted between two rounds when its uptime went down: compared with the
    # round before, not the first, so a late reset shows.
    def reset_finding(round, before)
      now = uptime(round)
      return [:unknown, round, 'no uptime'] if now.nil?
      return nil if before.nil?

      was = uptime(before)
      return nil if was.nil?

      now < was ? [:failed, round, "uptime #{now} ns is below the previous round's #{was} ns"] : nil
    end

    def uptime(round) = round.status.is_a?(Hash) && round.status[:fields] ? number(round.status[:fields]['uptime']) : nil

    # /data: each read-back returned exactly payload M, judged by its digest against the
    # payload made again from its number.
    def data_check(logins)
      reads = logins.select { |login| login['login'] == 'read' && login['state'] == 'succeeded' }
      return Check.new(name: 'data', status: :unknown, round: nil, at: nil, evidence: 'no read-back ran') if reads.empty?

      wrong = reads.find { |login| login.dig('readback', 'sha256') != digest(payload(login['round'] - 1)) }
      return passed('data') unless wrong

      back = wrong['readback'] || {}
      fail_check('data', wrong, "file #{wrong['round'] - 1} returned #{back['size'].inspect} bytes, differing from its payload at offset #{back['first_difference'].inspect}")
    end

    # Payload N, the 256 KiB the write login of round N types: the block suite's
    # power-cut files' rule.
    def payload(number) = BlockDevice.data_content(number, bytes: 256 * 1024)

    # The digest of a file's every byte.
    def digest(bytes) = Digest::SHA256.hexdigest(bytes)

    # The read-back's evidence: what the record keeps of bytes instead of the bytes.
    def readback(bytes, number:)
      expected = payload(number)
      return { 'size' => bytes.bytesize, 'sha256' => digest(bytes), 'first_difference' => nil } if bytes == expected

      offset = (0...[bytes.bytesize, expected.bytesize].min).find { |index| bytes.getbyte(index) != expected.getbyte(index) }
      offset ||= bytes.bytesize == expected.bytesize ? nil : [bytes.bytesize, expected.bytesize].min
      { 'size' => bytes.bytesize, 'sha256' => digest(bytes), 'first_difference' => offset }
    end

    # quotes: within the console's one whole span, from the last `erx_syslog: start` to the
    # `soak: end` mark, each quote's last line is in its target's expected state.
    def quotes_check(console, target:)
      return Check.new(name: 'quotes', status: :unknown, round: nil, at: nil, evidence: 'no console log') unless console

      lines = console_lines(console)
      start = lines.rindex { |line| line.include?('erx_syslog: start') }
      return quotes_unknown('the console has no erx_syslog: start line') unless start

      finish = (start...lines.size).find { |index| lines[index] == 'soak: end' }
      return quotes_unknown('the console has no soak: end mark after the log service started') unless finish

      span = lines[(start + 1)...finish]
      loss = span.find { |line| line.include?('erx_syslog:') }
      return quotes_unknown("the console span has a log service line: #{loss}") if loss

      last = {}
      span.each do |line|
        index = line.index('quotes: ')
        next unless index

        words = line[(index + 8)..].split(' ')
        return quotes_unknown("a quotes line does not parse: #{line}") unless words.size == 4

        last[words[0]] = words
      end
      QUOTE_STATES.fetch(target).each do |name, (state, reason)|
        seen = last[name]
        next if seen && seen[1] == state && (reason.nil? || seen[3] == reason)

        return Check.new(name: 'quotes', status: :failed, round: nil, at: nil,
                         evidence: escape(seen ? "quotes: #{seen.join(' ')}, not #{[state, *reason].join(' ')}" : "no quotes line for #{name}"))
      end
      passed('quotes')
    end

    def quotes_unknown(evidence) = Check.new(name: 'quotes', status: :unknown, round: nil, at: nil, evidence: escape(evidence))

    # The console's lines without their line ends, each bounded, as binary text.
    def console_lines(console) = console.b.split("\n").map { |line| line.delete_suffix("\r") }

    # growth: no followed series moves one way between the second quarter and the last.
    def growth_check(inspects)
      if inspects.size < MIN_ROUNDS
        return Check.new(name: 'growth', status: :unknown, round: nil, at: nil,
                         evidence: "#{inspects.size} rounds, fewer than the #{MIN_ROUNDS} the rule needs")
      end

      verdicts = series(inspects).map { |name, figures| [name, *grown(figures, memory: name == 'memory_free')] }
      failed = verdicts.find { |_, verdict, _| verdict == :failed }
      return Check.new(name: 'growth', status: :failed, round: nil, at: nil, evidence: escape("#{failed[0]}: #{failed[2]}")) if failed

      unjudged = verdicts.find { |name, verdict, _| verdict == :unknown || (name == 'memory_free' && verdict == :not_reported) }
      return Check.new(name: 'growth', status: :unknown, round: nil, at: nil, evidence: escape("#{unjudged[0]}: #{unjudged[2]}")) if unjudged

      passed('growth')
    end

    # The series by name: free memory, and each count of each configured domain and of
    # the dashboard's domain, a figure per round (a gap when the round lacks it).
    def series(inspects)
      names = inspects.flat_map { |round| boot_order(round) || [] }.uniq
      followed = names.map { |name| [name, ->(round) { domain_record(round, name) }] }
      followed << ['dashboard', ->(round) { dashboard_domain(round) }]
      counts = followed.flat_map do |name, find|
        COUNTS.map { |count| ["#{name}.#{count}", inspects.map { |round| figure_of(find.call(round), count) }] }
      end
      [['memory_free', inspects.map { |round| round.top ? round.top[:free] : gap('no top output') }], *counts]
    end

    def domain_record(round, name)
      round.domains.find { |_id, record| record[:fields] && record[:fields]['name']&.value == name }&.last
    end

    def dashboard_domain(round)
      id = round.dashboard.is_a?(Hash) && round.dashboard[:fields] && round.dashboard[:fields]['domain']&.value
      id && round.domains[id.to_s]
    end

    def figure_of(record, name)
      return gap('the record is missing') unless record
      return gap(record[:status]) unless record[:fields]

      figure = record[:fields].fetch(name) { gap(NOT_REPORTED) }
      figure.value.nil? || figure.value.is_a?(Integer) ? figure : gap('a count that is not a number')
    end

    # :passed, :failed, :unknown or :not_reported, with the evidence, for one series.
    def grown(figures, memory:)
      # Not reported only when no round's record holds the figure at all; a series that
      # is a gap for any other reason in every round, or whose record is missing, is unknown.
      if figures.none?(&:value)
        return figures.all? { |figure| figure.reason == NOT_REPORTED } ? [:not_reported, 'no number in any round'] : [:unknown, 'no number in any round']
      end

      second, last = quarters(figures)
      short = [second, last].any? { |quarter| quarter.count(&:value) * 2 < quarter.size }
      return [:unknown, 'too few numbers in its second or last quarter'] if short

      before = median(second.filter_map(&:value))
      after = median(last.filter_map(&:value))
      moved = memory ? before - after : after - before
      moved > ALLOWANCE ? [:failed, "median #{before} in the second quarter, #{after} in the last"] : [:passed, nil]
    end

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

      series(inspects).select { |name, figures| name != 'memory_free' && figures.none?(&:value) }.map { |name, _| "#{name} is not reported" }
    end

    def partial_notes(inspects)
      partial = inspects.any? { |round| round.top&.dig(:free)&.partial }
      partial ? ["memory_free is partial, reporter #{inspects.filter_map { |round| round.top&.dig(:free)&.partial }.first}"] : []
    end

    # What the console says of a failure: from the soak's boot to the next boot line.
    def attribution(console, logins)
      return [] unless console && logins.any? { |login| %w[failed timed_out].include?(login['state']) }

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
      return 'a fault of the root task: a crash record of a fault' if cause && cause != CrashFrame::CAUSE[:watchdog]
      return 'a requested end: erx: end reset or erx: end off with no crash record' if frame.status == :absent && /erx: end (?:reset|off)\r?$/n.match?(text)
      return 'a reset nobody logged: a boot line with nothing before it' if next_boot

      'a hang nothing reset: no boot line after the soak\'s'
    end

    # One inspect login's readings, its output split at its `soak: SECTION` lines.
    def read_inspect(login)
      output = Base64.strict_decode64(login.fetch('output', ''))
      sections = sections(output)
      domains = sections.filter_map { |name, text| [name.delete_prefix('domain /proc/domains/'), status_file(text)] if name.start_with?('domain ') }.to_h
      parts = %w[status apps dashboard].to_h { |name| [name.to_sym, status_file(sections[name])] }
      bad = parts.find { |_, part| part == :unreadable }&.first || domains.find { |_, part| part == :unreadable }&.first&.then { |id| "domain /proc/domains/#{id}" }
      Inspect.new(round: login['round'], at: login['ended'], ps: sections['ps'], top: sections['top']&.then { |text| top(text) },
                  **parts.transform_values { |part| part == :unreadable ? nil : part },
                  domains: domains.reject { |_, part| part == :unreadable }.freeze, unreadable: bad && "#{bad} #{quote(sections[bad.to_s])}")
    rescue ArgumentError
      Inspect.new(round: login['round'], at: login['ended'], ps: nil, top: nil, status: nil, apps: nil, dashboard: nil,
                  domains: {}.freeze, unreadable: 'output that is not base64')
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
    # `[unsupported]` or `[error]` line; or :unreadable. nil for a missing part.
    def status_file(text)
      return nil if text.nil?
      return { status: text.strip } if ["[unsupported]\n", "[error]\n"].include?(text)

      lines = text.split("\n")
      rows = lines.map { |line| line.split("\t", -1) }
      return :unreadable if lines.empty? || rows.any? { |row| row.size != 3 || !/\A[a-z_]+\z/.match?(row[0]) }

      { fields: rows.to_h { |name, value, _reporter| [name, value_of(value)] }.freeze }
    end

    def value_of(text)
      return gap(text) if GAP.match?(text)

      Figure.new(value: /\A-?[0-9]{1,30}\z/.match?(text) ? text.to_i : text, reason: nil, partial: nil)
    end

    def number(figure) = figure&.value.is_a?(Integer) ? figure.value : nil

    def gap(reason) = Figure.new(value: nil, reason: reason, partial: nil)

    # top -b's display: the time of day of its first line, its Mem line's free memory in
    # KiB, and its count of process rows.
    def top(text)
      lines = text.split("\n")
      clock = lines.first&.match(/ ([0-9]{2}):([0-9]{2}):([0-9]{2})\z/)
      header = lines.index { |line| line.split.first == 'PID' }
      mem = lines.find { |line| line.start_with?('Mem') }
      { time: clock && ((clock[1].to_i * 3600) + (clock[2].to_i * 60) + clock[3].to_i),
        mem: !mem.nil?, free: mem ? free_memory(mem) : gap('no Mem line'),
        rows: header ? lines.drop(header + 1).count { |line| !line.strip.empty? } : 0 }
    end

    # Free memory from a Mem line, normalized to KiB: `1500M Free`, partial when the
    # line's label or the figure names its reporter, `- Free [why]` a gap.
    def free_memory(line)
      label = line[/\AMem \(([a-z ]{1,40})\):/, 1]
      found = line.match(/(?:\A|, |: )([0-9]{1,4})([KMGTPE]) Free(?: \(([a-z ]{1,40})\))?/)
      return gap(line[/- Free( \[[a-z ]{1,40}\])?/, 1]&.strip || line[/\AMem (\[[a-z ]{1,40}\])/, 1] || 'unreadable Mem line') unless found

      Figure.new(value: kib(found[1].to_i, found[2]), reason: nil, partial: found[3] || label)
    end

    # A count of top's units, each 1024 of the one before, in KiB.
    def kib(count, unit) = count * (1024**UNITS.index(unit))

    def passed(name) = Check.new(name: name, status: :passed, round: nil, at: nil, evidence: nil)
    def fail_check(name, login, evidence) = Check.new(name: name, status: :failed, round: login['round'], at: login['ended'], evidence: escape(evidence))
    def unknown_check(name, login, evidence) = Check.new(name: name, status: :unknown, round: login['round'], at: login['ended'], evidence: escape(evidence))
    def quote(text) = text.to_s.byteslice(0, QUOTED_BYTES).dump
    def escape(text) = LineEscape.escape(text.to_s.byteslice(0, 4 * QUOTED_BYTES))
  end
end
