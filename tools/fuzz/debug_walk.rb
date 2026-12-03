#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'optparse'
require_relative '../lib/erx/debug'
require_relative '../lib/erx/debug_walk'

# The walk over a stopped kernel's memory (tools/lib/erx/debug_walk.rb):
# a list walk and a frame walk over memory the target wrote, which may be
# anything. Each input is pages of memory with holes, each page zero,
# random bytes, or a list a builder lays out (objects of thread classes and
# of none, linked through a node part inside them, back to a sentinel), and
# then some words of it overwritten at random: a link sent elsewhere, into
# a hole, at an object already linked. For every input: the walk returns
# an end of the closed set and raises nothing; it keeps at most its bound
# of rows and makes a bounded number of reads; a clean list gives its
# objects of thread classes, in order, ending at the sentinel; the frame
# walk returns at most FRAMES_MAX addresses, each frame record above the
# last and inside the stack.
module Erx
  module DebugWalkFuzz
    K = DebugWalk
    BASE = 0xffff_0000_4000_0000
    PAGE = 4096
    PAGES = 16
    OBJECT = 0x200
    BOUND = 24
    WALK = DebugWalkers.read(<<~TEXT).fetch('thread')
      walk thread
      from symbol List::head head 16
      step list Debug.link link 8 node 8
      base Thread
      only Worker size 256 Debug 136 Context 0
      only Idle size 256 Debug 136 Context 0
      bound #{BOUND}
      id Debug.id 24 8 unsigned
      context Context.sp 40 8 pointer switch_stack stack 4096
      attr state kernel Context.state 8 4 unsigned bits 3 5 flags State
      end
    TEXT
    CLASSES = { 0x1111 => 'Worker', 0x2222 => 'Idle' }.freeze
    ENDS = %i[end cyclic truncated cut].freeze
    # A row reads its class word and its link, a kept row its three fields.
    READS_MAX = 1 + ((BOUND + 1) * 5)

    # Pages of memory, a hole where a page is absent; counts its reads.
    class Memory
      attr_reader :reads

      def initialize(pages)
        @pages = pages
        @reads = 0
      end

      def read(address, length)
        @reads += 1
        offset = address - BASE
        page = offset.div(PAGE)
        raise ArchTranslate::Unread, 'not mapped' unless offset >= 0 && @pages[page] && page == (offset + length - 1).div(PAGE)

        @pages[page].byteslice(offset % PAGE, length)
      end

      def put(address, value)
        offset = address - BASE
        @pages[offset.div(PAGE)]&.[]=(offset % PAGE, 8, [value].pack('Q<'))
      end
    end

    module_function

    # A list of objects at OBJECT strides from the second page, the sentinel
    # in the first; returns the memory and the clean answer as [object, id] pairs.
    def build(random)
      pages = Array.new(PAGES) { |page| page < 4 || random.rand(4).positive? ? "\0".b * PAGE : nil }
      memory = Memory.new(pages)
      slots = (PAGE / OBJECT...(4 * PAGE / OBJECT)).to_a.sample(random.rand(BOUND - 4), random: random)
      objects = slots.map { |slot| [BASE + (slot * OBJECT), [*CLASSES.keys, 0x3333].sample(random: random), random.rand(1 << 32)] }
      nodes = objects.map { |object, _, _| object + 136 + 8 }
      sentinel = BASE + 16
      [sentinel, *nodes].zip([*nodes, sentinel]).each { |node, following| memory.put(node, following) }
      objects.each do |object, word, id|
        memory.put(object + 136, word)
        memory.put(object + 136 + 24, id)
      end
      [memory, objects.filter_map { |object, word, id| [object, id] if CLASSES.key?(word) }]
    end

    def corrupt(memory, random)
      random.rand(4).times do
        place = BASE + (random.rand(4 * PAGE) & ~7)
        target = [BASE + random.rand(PAGES * PAGE), place, random.rand(2**64), BASE + 16 + 8].sample(random: random)
        memory.put(place, target)
      end
      random.rand(3).times { memory.put(BASE + random.rand(PAGES * PAGE), random.rand(2**64)) }
    end

    def check(random)
      memory, clean = build(random)
      dirty = random.rand(2).positive?
      corrupt(memory, random) if dirty
      read = memory.method(:read)
      result = K.rows(WALK, start: BASE, read: read, classes: CLASSES)
      raise 'an end outside the closed set' unless ENDS.include?(result.end.kind)
      raise 'more rows than the bound' if result.rows.size > BOUND
      raise "#{memory.reads} reads, above #{READS_MAX}" if memory.reads > READS_MAX
      raise 'a clean list walked wrong' if !dirty && (result.end.kind != :end || result.rows.map { |row| [row.address, row.id] } != clean)

      stack = (BASE + PAGE)...(BASE + (2 * PAGE))
      frames = K.frames(pc: 0, fp: BASE + random.rand(3 * PAGE), read: read, stack: stack)
      switched = K.switched(WALK.context, saved: BASE + random.rand(3 * PAGE), read: read, stack: stack)
      raise 'a backtrace past its bound' if [frames, switched].any? { |each| each.pcs.size > K::FRAMES_MAX }
      raise 'a zero return address kept as a frame' if [frames, switched].any? { |each| each.pcs.drop(1).include?(0) }
      raise 'an end outside the closed set' unless [frames, switched].all? { |each| ENDS.include?(each.end.kind) }

      # The commands over the same memory: the threads' lines are no more
      # than the walk's rows and its end, each one line, and every listed
      # thread's backtrace is bounded.
      words = WALK.only.keys.map { |name| CLASSES.key(name) }
      threads = DebugThreads.new(walk: WALK, start: BASE, words: words, cpus: [], read: read, names: Debug::Names.new(cut: false) { raise Error, 'none' })
      lines = threads.threads
      raise 'more thread lines than rows and an end' if lines.size > result.rows.size + 1
      raise 'a thread line of more than one line' if lines.any? { |line| line.include?("\n") }
      result.rows.map(&:id).grep(Integer).uniq.each do |id|
        raise 'a thread backtrace past its bound' if threads.thread_backtrace(id).size > K::FRAMES_MAX + 1
      end
    end

    def run(seconds:, seed:)
      random = Random.new(seed)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 0
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        check(random)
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

  puts "walks: #{Erx::DebugWalkFuzz.run(**options)} inputs"
end
