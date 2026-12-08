#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

# Sel4Bench.read_line, the reader of the seL4 guest's console lines, which are untrusted
# bytes from the guest or the board: every mutated line is nil or a Line, a result's
# numbers are the bounded integers its pattern allows, and an unreadable line is kept
# only escaped (LineEscape: valid UTF-8 with no C0 or C1 control) and of bounded length.

require 'optparse'
require_relative '../../tools/lib/erx/sel4_bench'
load File.expand_path('../../tools/erx', __dir__)

options = { seconds: 3, seed: 1 }
begin
  OptionParser.new do |flags|
    flags.on('--seconds N', Integer) { |value| options[:seconds] = value }
    flags.on('--seed N', Integer) { |value| options[:seed] = value }
  end.parse!(ARGV)
  unless ARGV.empty? && options.fetch(:seconds).between?(1, 60) && options.fetch(:seed).between?(0, (1 << 31) - 1)
    raise OptionParser::InvalidArgument, 'sel4 line fuzz budget or seed outside bounds'
  end

  seeds = ["sel4bench: yield 10000 calls 55395000 cycles\r", 'sel4bench: ppcall 10000 calls 93500000 cycles',
           'sel4bench: done', "LDR|INFO: \e[31mloader\e[0m"].map(&:b)
  random = Random.new(options.fetch(:seed))
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + options.fetch(:seconds)
  count = 0
  until Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    bytes = seeds.sample(random: random).dup
    case random.rand(3)
    when 0 then bytes = bytes.byteslice(0, random.rand(bytes.bytesize + 1))
    when 1 then random.rand(1..8).times { bytes.setbyte(random.rand(bytes.bytesize), random.rand(256)) }
    else bytes << (random.bytes(random.rand(1..300)))
    end
    line = Erx::Sel4Bench.read_line(bytes)
    case line
    in nil then nil
    in { kind: :result, calls: Integer => calls, total: Integer => total }
      raise "a result outside its pattern's bounds: #{line.inspect}" unless calls < 10**9 && total < 10**20
    in { kind: :unreadable, text: String => text }
      shown = text.dup.force_encoding(Encoding::UTF_8)
      raise "an unreadable line kept unescaped: #{text.inspect}" unless
        shown.valid_encoding? && !shown.match?(/[\u0000-\u001f\u007f-\u009f]/) && text.bytesize < 4096
    end
    count += 1
  end
  Erx::Terminal.puts("sel4 line: #{count} inputs, seed #{options.fetch(:seed)}")
rescue OptionParser::ParseError => error
  Erx::Terminal.puts(error.message)
  exit 2
end
