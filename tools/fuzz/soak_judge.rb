#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'optparse'
require_relative '../lib/erx/error'
require_relative '../lib/erx/line_escape'
require_relative '../lib/erx/soak_judge'

# The soak's judge, Erx::SoakJudge, over mutations of what a machine prints: an
# inspect login's output (ps, top, the /proc status files) and the console log. For
# every input the judge must answer without raising, give every check one of its
# three statuses, and quote nothing a terminal would act on: each check's evidence and
# each note is its own line escape.
module Erx
  module SoakJudgeFuzz
    MAX_INPUT = 4096
    INSPECT = <<~TEXT
      soak: ps
        PID TT STAT TIME COMMAND
       4.1.0 - S - rc
       4.2.0 - R - ps
      soak: top
      run queue: 0;  up 0+00:05:12    12:00:01
      Mem (root pool): 118M Total, 74M Free
        PID RES STATE TIME WCPU COMMAND
      10 1K run - - p0
      soak: status
      uptime\t1000\tkernel
      soak: apps
      boot_order\t[<<"net">>]\tservice
      soak: dashboard
      state\trunning\tservice
      domain\t5\tservice
      ends\t[partial]\tservice
      soak: domain /proc/domains/5/status
      name\tnet\tservice
      state\trunning\tservice
      ets_tables\t12\truntime
    TEXT
    CONSOLE = "erXos\r\nerx_syslog: start\r\nquotes: btc stale 1.0 {status,503}\r\nsoak: end\r\n" \
              "#{CrashFrame::BEGIN_MARKER} brief 8\nerx: end reset\r\n"
    # What the record expects of CONSOLE's one quote, as the driver writes it.
    QUOTES = SoakJudge.quotes_of('btc' => { 'state' => 'stale', 'reason' => '{status,503}' })
    STEERING = [0, 9, 10, 13, 27, 0x5b, 0x5d, 0x3a, 0x80, 0xc2, 0xff, '-'.ord, 'M'.ord, 'K'.ord].freeze

    module_function

    def mutate(bytes, random)
      result = bytes.b.dup
      random.rand(1..6).times do
        position = result.empty? ? 0 : random.rand(result.bytesize)
        case random.rand(4)
        when 0 then result.insert(position, STEERING.sample(random: random).chr)
        when 1 then result = result.byteslice(0, position) + result.byteslice((position + random.rand(1..16))..).to_s
        when 2 then result.setbyte(position, random.rand(256)) unless result.empty?
        else result.insert(position, result.byteslice(random.rand([result.bytesize, 1].max), random.rand(1..32)).to_s)
        end
      end
      result.byteslice(0, MAX_INPUT)
    end

    def exercise(output, console)
      logins = Array.new(3) do |index|
        SoakJudge::Login.new(round: index + 1, kind: 'inspect', state: :succeeded, exit: 0, ended: '2026-11-28T12:00:01Z',
                             output: output, readback: nil, error: nil, raw: nil)
      end
      logins << logins.first.with(state: :timed_out, output: nil, error: LineEscape.escape(output))
      report = SoakJudge.judge(SoakJudge::Record.new(quotes: QUOTES, logins: logins, whole: true, seed: nil, harness: nil), console: console)
      raise Error, "an answer of #{report.answer}" unless %i[passed failed incomplete].include?(report.answer)

      report.checks.each do |check|
        raise Error, "check #{check.name} has status #{check.status}" unless %i[passed failed unknown].include?(check.status)
        raise Error, "check #{check.name} quotes an unescaped byte" unless check.evidence.nil? || stable?(check.evidence)
      end
      raise Error, 'a note quotes an unescaped byte' unless report.notes.all? { |note| stable?(note) }
    end

    def stable?(text) = text.valid_encoding? && LineEscape.escape(text) == text

    def run(seconds:, seed:)
      random = Random.new(seed)
      exercise(INSPECT, CONSOLE)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 1
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        exercise(mutate(INSPECT, random), mutate(CONSOLE, random))
        count += 1
      end
      count
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seconds: 3, seed: 1 }
  OptionParser.new do |arguments|
    arguments.on('--seconds N', Integer) { |value| options[:seconds] = value }
    arguments.on('--seed N', Integer) { |value| options[:seed] = value }
  end.parse!(ARGV)
  raise OptionParser::InvalidArgument, 'budget of 1..60 seconds' unless options[:seconds].between?(1, 60)

  puts "soak judge: #{Erx::SoakJudgeFuzz.run(**options)} inputs"
end
