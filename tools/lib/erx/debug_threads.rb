# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'debug_walk'
require_relative 'debug_walkers'
require_relative 'debug_x'
require_relative 'error'
require_relative 'generated_abi_inspection'

module Erx
  # The kernel's threads in a stopped machine's memory
  # (docs/design-debugger.md, "A thread's registers", the `threads`,
  # `thread ID` and `bt` rows of "The prompt"): the walk of kind thread
  # over the kernel's own list, each row placed running on the CPU whose
  # stop slot names it or switched out, and a backtrace by frame pointers
  # from a CPU's registers or from a thread's saved context.
  #
  # Memory is untrusted: every byte comes through read, the kernel space's
  # checked read, the walk is bounded and ends in a word of a closed set,
  # and a field that cannot be read prints `KEY unknown`, never a number.
  # The lines are the caller's to print through the line escape.
  class DebugThreads
    class Refused < Error; end

    # The schema's attributes of the thread kind, in schema order.
    KEYS = ABI::Generated::Inspection::KINDS.fetch('thread').map { |attribute| attribute.fetch(:key) }.freeze

    # One CPU's stop as the backtrace reads it: its number, the thread word
    # its slot names, its program counter, frame pointer and stack pointer,
    # and whether it stopped in user mode.
    Cpu = Data.define(:number, :thread, :pc, :fp, :sp, :user)

    # walk is the resolved thread walk (DebugWalkers::Resolved), start the
    # address of its symbol in the kernel's space, words the kernel's
    # walker words in walk's only order, cpus the Cpu of each slot with
    # registers (nil on a machine that did not stop itself), read the kernel
    # space's checked read and names the
    # Debug::Names addresses are printed with.
    def initialize(walk:, start:, words:, cpus:, read:, names:)
      raise Refused, 'the walk of kind thread has no context line: no thread has a saved stack to show' if walk.context.nil?

      @walk = walk
      @read = read
      @names = names
      @cpus = cpus
      classes = walk.only.keys.zip(words)
      @unrecorded = classes.select { |_, word| word.zero? }.map(&:first)
      @result = DebugWalk.rows(walk, start: start, read: read, classes: classes.reject { |_, word| word.zero? }.to_h(&:reverse))
      listed = @result.rows.to_h { |row| [row.address, row] }
      @running = (cpus || []).filter_map { |cpu| [cpu.thread, cpu] if listed.key?(cpu.thread) }.to_h
    end

    # The thread a CPU's slot names: `thread ID ADDRESS` when the walk lists
    # it, else the word bare.
    def label(word)
      row = @result.rows.find { |each| each.address == word }
      row ? "thread #{id(row)} #{hexadecimal(word)}" : "thread #{hexadecimal(word)}"
    end

    # Every thread, a line each, after a line for each class whose word
    # the kernel has not recorded, and then how the walk ended.
    def threads
      [*@unrecorded.map { |name| "threads: #{name} not recorded: its threads are not listed" },
       *@result.rows.map { |row| line(row) }, *ended(@result.end)]
    end

    # One thread's line, and a running thread's registers, its CPU's.
    def thread(word)
      row = row_of(word)
      cpu = @running[row.address]
      [line(row), *(yield(cpu.number) if cpu)]
    end

    # The CPU the thread of ID word runs on, or nil.
    def running(word) = @running[row_of(word).address]

    # The backtrace of a switched-out thread of ID word, from its saved
    # context; refused on a machine that did not stop itself, where a
    # thread may run and its saved context be stale.
    def thread_backtrace(word)
      row = row_of(word)
      raise Refused, 'the machine did not stop itself: where its threads run is unknown, and a saved context may be stale' if @cpus.nil?
      return [DebugX.unread(space: nil, address: row.context.address, why: row.context.why)] if row.context.is_a?(DebugWalk::Unknown)

      frame_lines(DebugWalk.switched(@walk.context, saved: row.context, read: @read, stack: DebugWalk.block(row.address, @walk.context.stack)))
    end

    # The backtrace of a CPU stopped in the kernel: from its program
    # counter and frame pointer, each record above its stack pointer and
    # inside the block that holds it. One stopped in user mode is refused:
    # its stack lies in a user space no walker gives the extent of, and a
    # walk there would be a guess, never a backtrace.
    def cpu_backtrace(cpu)
      raise Refused, "cpu#{cpu.number}: stopped in user mode: its stack is in a user space the image does not describe" if cpu.user

      stack = cpu.sp...DebugWalk.block(cpu.sp, @walk.context.stack).end
      frame_lines(DebugWalk.frames(pc: cpu.pc, fp: cpu.fp, read: @read, stack: stack))
    end

    private

    def row_of(word)
      found = @result.rows.find { |row| row.id == word }
      return found if found

      refuse = "no thread the walk listed has ID #{word}"
      raise Refused, @result.end.kind == :end ? refuse : "#{refuse}; the walk ended #{@result.end.kind} at #{hexadecimal(@result.end.address)}"
    end

    # thread ID ADDRESS WHERE, each attribute in schema order, and the
    # program counter: the CPU's for a running thread, else the saved one.
    def line(row)
      cpu = @running[row.address]
      head = ['thread', id(row), hexadecimal(row.address), where(cpu), *KEYS.flat_map { |key| attribute(row, key) }]
      pc = cpu ? cpu.pc : (saved_pc(row) unless @cpus.nil?)
      pc.nil? ? [*head, 'pc', 'unknown'].join(' ') : @names.line(head, [['pc', pc]])
    end

    # Where a thread is: on the CPU whose slot names it, else switched out;
    # unknown without stop slots.
    def where(cpu)
      return "running on cpu#{cpu.number}" if cpu

      @cpus.nil? ? 'unknown' : 'switched out'
    end

    def id(row) = row.id.is_a?(DebugWalk::Unknown) ? 'unknown' : row.id.to_s

    # KEY and its value: a flags word in hexadecimal at its size and the
    # names of its set bits, a bit with no name as its value; unknown
    # where it cannot be read; unsupported where no walker line reads it.
    def attribute(row, key)
      declared = @walk.attributes.find { |each| each.key == key }
      return [key, 'unsupported'] if declared.nil?

      value = row.attributes.fetch(key)
      return [key, 'unknown'] if value.is_a?(DebugWalk::Unknown)

      bits = (0...(8 * declared.field.size)).map { |bit| 1 << bit }.select { |bit| (value & bit).positive? }
      names = bits.flat_map { |bit| declared.flags.select { |flag, _| flag == bit }.map(&:last).then { |found| found.empty? ? [format('0x%x', bit)] : found } }
      [key, format('0x%0*x', 2 * declared.field.size, value), *names]
    end

    # The continuation at a switched-out thread's saved stack, or nil.
    def saved_pc(row)
      return nil if row.context.is_a?(DebugWalk::Unknown)

      @read.call(row.context, DebugWalk::WORD).unpack1('Q<')
    rescue ArchTranslate::Unread
      nil
    end

    def frame_lines(frames)
      [*frames.pcs.each_with_index.map { |pc, index| @names.line([], [["##{index}", pc]]) }, *ended(frames.end)]
    end

    # How a walk ended: nothing at its end; else where, and a cut's why as
    # x prints an address it cannot read.
    def ended(stop)
      case stop.kind
      when :end then []
      when :cyclic, :truncated then ["#{stop.kind}: #{hexadecimal(stop.address)}"]
      else [DebugX.unread(space: nil, address: stop.address, why: stop.why)]
      end
    end

    def hexadecimal(value) = format('0x%016x', value)
  end
end
