#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'optparse'
require_relative '../../tools/lib/erx/native_syscall_fuzz'
require_relative '../../tools/lib/erx/runner'

# The system-call fuzz campaign's reader of its root's lines (Erx::NativeSyscallFuzz.parse
# and .judge) over mutated serial logs, as a guest could print them, a fuzz run's and a
# replay's, and its reader of finding records (Record.parse) over mutated records: each
# input either raises Erx::Error and nothing else from a reader, and judge answers an
# Outcome whatever the input. Whether the answers are right is
# test/host/native_syscall_fuzz_test.rb's.
module Erx
  module NativeSyscallFuzzFuzz
    ROOT = File.expand_path('../..', __dir__)
    SEED = 0x5eed
    SAMPLE = ["erx: sysfuzz: seed #{format('%016x', SEED)} rounds 2 threads 2 draw 00000000000d4a3e\r\n",
              "erx: sysfuzz: task 1 starts 0 0\r\n",
              "erx: sysfuzz: task 1 ended stop calls 0+100 0+90 utcb ok\r\n",
              "erx: sysfuzz: task 2 starts 100 90\r\n",
              "erx: sysfuzz: task 2 ended fault calls 100+3 90+0 utcb CHANGED\r\n",
              "erx: sysfuzz: round 1 neighbour ok 0 memory root ok neighbour ok\r\n",
              "erx: sysfuzz: task 3 starts 103 90\r\n",
              "erx: sysfuzz: task 3 ended refused calls 103+0 90+0 utcb ok\r\n",
              "erx: sysfuzz: round 2 neighbour FAILED 12 memory root CHANGED neighbour unknown\r\n",
              "erx: sysfuzz: task 4 starts 103 90\r\n",
              "erx: sysfuzz: reach irq 0 5\r\n", "erx: sysfuzz: reach self 10 0\r\n",
              "erx: sysfuzz: verdict missing self 10\r\n", "erx: sysfuzz: done\r\n"].join.b.freeze
    # Bytes the mutations insert: the grammar's own, so mutants stay near it.
    TOKENS = ['erx: sysfuzz: ', 'round ', 'task ', ' ended ', ' calls ', '+', ' 1+1', ' memory root ', ' utcb ', 'ok', 'CHANGED', 'unknown',
              'reach ', ' neighbour ', 'FAILED ', 'ok 0', 'verdict ', 'done', 'stopped: ', ' threads ', ' draw ', ' starts ', ' replay',
              'thread 0 ', ',', 'found ', 'sysfuzz finding', "\n",
              "\r\n", "\n", '18446744073709551616', '0', ' 64 ', 'self', 'seed '].map(&:b).freeze

    RECORD = "sysfuzz finding\nseed 0000000000005eed\ndraw 00000000000d4a3e\nfound round 2: the neighbour 12; tasks 3 to 4\nthread 0 0+100,103+5\nthread 1 0+0\n".b.freeze
    REPLAYED = NativeSyscallFuzz::Record.parse(RECORD)

    module_function

    def mutate(random, sample = SAMPLE)
      bytes = sample.dup
      random.rand(1..6).times do
        at = random.rand(bytes.bytesize + 1)
        case random.rand(4)
        when 0 then bytes = bytes.byteslice(0, at) + TOKENS.sample(random: random) + bytes.byteslice(at..)
        when 1 then bytes = bytes.byteslice(0, at) + bytes.byteslice((at + random.rand(1..20))..).to_s
        when 2 then bytes.setbyte(at, random.rand(256)) if at < bytes.bytesize
        else bytes = bytes.byteslice(0, at)
        end
      end
      bytes
    end

    def run(seconds:, seed:)
      names = NativeSyscallFuzz.surfaces(ROOT)
      random = Random.new(seed)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 0
      until Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        bytes = mutate(random)
        begin
          NativeSyscallFuzz.parse(bytes, names: names)
        rescue Error
          # A typed refusal is the reader's answer to a line out of its grammar.
        end
        replay = random.rand(2).zero?
        bytes = bytes.sub('draw 00000000000d4a3e', 'draw 00000000000d4a3e replay') if replay
        outcome = NativeSyscallFuzz.judge(bytes, rounds: 2, threads: 2, names: names, seed: SEED, draw: '00000000000d4a3e', cell: 'fuzz',
                                                 path: 'serial.log',
                                                 replayed: replay ? REPLAYED : nil)
        raise "judge answered #{outcome.class}" unless outcome.is_a?(NativeSyscallFuzz::Outcome)

        begin
          NativeSyscallFuzz::Record.parse(mutate(random, RECORD))
        rescue Error
          # A typed refusal is the record reader's answer to text out of its grammar.
        end

        count += 1
      end
      count
    end
  end
end

options = { seconds: 3, seed: 1 }
begin
  OptionParser.new do |flags|
    flags.on('--seconds N', Integer) { |value| options[:seconds] = value }
    flags.on('--seed N', Integer) { |value| options[:seed] = value }
  end.parse!(ARGV)
  unless ARGV.empty? && options.fetch(:seconds).between?(1, 3600) && options.fetch(:seed).between?(0, (1 << 31) - 1)
    raise OptionParser::InvalidArgument, 'syscall fuzz reader budget or seed outside bounds'
  end

  count = Erx::NativeSyscallFuzzFuzz.run(seconds: options.fetch(:seconds), seed: options.fetch(:seed))
  Erx::Terminal.puts("syscall fuzz reader: #{count} inputs, seed #{options.fetch(:seed)}")
rescue OptionParser::ParseError => error
  Erx::Terminal.puts(error.message)
  exit 2
end
