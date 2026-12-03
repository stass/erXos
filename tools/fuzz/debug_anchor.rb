#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'fileutils'
require 'optparse'
require 'stringio'
require 'tmpdir'
require_relative '../lib/erx/debug'
require_relative '../lib/erx/debug_anchor'
require_relative 'debug_record'
require_relative 'memory_image'

# The anchor reader, the anchor search and tools/erx debug over stop images
# (docs/design-debugger.md, "The anchor", "Finding the anchor", "Stop
# slots"). Each input is a stop image built from random parts: an anchor of
# any stop word and readable-RAM map, sealed or with its crc zero or wrong,
# maybe mutated after sealing, maybe copied to a second page as a forgery;
# stop slots of random states; a crash buffer holding a random record or
# bytes. For each: read and search raise nothing but DebugAnchor::Refused;
# read accepts a page exactly when the model of its fields says it is
# valid, and then gives the fields it was built with; search accepts exactly
# when one page of the image is a valid anchor, and gives that page; and
# every line the tool prints is escaped text.
module Erx
  module DebugAnchorFuzz
    CODEC = ABI::Generated::CODEC
    ANCHOR = DebugAnchor
    PAGE = ANCHOR::PAGE
    BUILD = 'BUILDID8'.unpack1('H*')
    # The stop image's RAM: one segment of 24 pages, the anchor's page, the
    # slots' array, the walker words and the crash buffer at these offsets,
    # and the page a forgery is copied to.
    RAM = 0x4000_0000
    RAM_PAGES = 24
    AT = { anchor: 0x2000, slots: 0x4000, walkers: 0x9800, record: 0xa000, forgery: 0xf000 }.freeze
    COMMANDS = ['report', 'show panic', 'cpus', 'regs', 'regs 0', 'regs 3', 'bt', 'bt 1', 'log', 'trace 2', 'x 0', 'x/b p:0x40002000,64', 'x cpu2:0'].freeze

    module_function

    # An anchor page of fields merged over a stopped machine's at RAM; sealed
    # with its CRC unless fields give its crc.
    def anchor_page(fields = {})
      ram = fields.fetch('ram', [[RAM, RAM_PAGES * PAGE]])
      values = { 'magic' => ANCHOR::MAGIC, 'version' => ANCHOR::VERSION, 'crc' => 0, 'build_id' => [BUILD].pack('H*'),
                 'image_virtual' => 0xffff_0000_4000_0000, 'image_physical' => RAM, 'kernel_root' => RAM + 0x1000,
                 'root_task_root' => 0, 'translation' => 0x10, 'slots' => RAM + AT.fetch(:slots),
                 'record' => RAM + AT.fetch(:record), 'walkers' => RAM + AT.fetch(:walkers), 'stop' => 3 }.merge(fields.except('ram', 'crc'))
      values['ram'] = { 'nranges' => ram.size,
                        'range' => Array.new(ANCHOR::RANGES_MAX) { |index| range_fields(ram[index]) } }
      page = CODEC.encode_layout('erx_debug_anchor', values).dup
      page[ANCHOR::CRC_AT, 4] = [fields.fetch('crc') { model_crc(page) }].pack('L<')
      page
    end

    def range_fields(range) = { 'base' => range&.first || 0, 'length' => range&.last || 0 }

    # The stop slot array: slots maps a CPU to its state's name, its aux word,
    # the thread it was running, its registers (erx_regs values) and its space's
    # root; every other slot is unpublished.
    def slots_bytes(slots)
      empty = { 'state' => 0, 'aux' => 0, 'thread' => 0, 'regs' => stop_regs(MemoryImageFuzz.registers(0)) }
      (0...ANCHOR::CPU_LIMIT).map do |cpu|
        slot = slots[cpu]
        fields = slot ? { 'state' => CODEC.member('stop_cpu_state', slot.fetch(:state)), 'aux' => slot.fetch(:aux, 0),
                          'thread' => slot.fetch(:thread, 0),
                          'regs' => stop_regs(slot.fetch(:regs, MemoryImageFuzz.registers(0)), root: slot.fetch(:root, 0)) } : empty
        CODEC.encode_layout('erx_machine_stop_slot', fields)
      end.join.b
    end

    def stop_regs(regs, root: 0) = { 'regs' => regs, 'space_root' => root, 'cause' => 0, 'addr' => 0 }

    # A memory image of the RAM segment holding page at the anchor's place,
    # the slots, the crash buffer's bytes and, when given, a forgery's page;
    # notes are register notes in CPU order, and writes maps an offset in
    # RAM to bytes written there last.
    def stop_image(page:, slots:, record:, notes: [], forgery: nil, writes: {})
      ram = "\0".b * (RAM_PAGES * PAGE)
      { anchor: page, slots: slots_bytes(slots), record: record.byteslice(0, AT.fetch(:forgery) - AT.fetch(:record)),
        forgery: forgery }.compact.each { |part, bytes| ram[AT.fetch(part), bytes.bytesize] = bytes }
      writes.each { |at, bytes| ram[at, bytes.bytesize] = bytes }
      MemoryImageFuzz.core(segments: [MemoryImageFuzz::Segment.new(physical: RAM, bytes: ram)], cpus: notes)
    end

    # The leader's record for the seeded stop: CPU 2 leads.
    def record(leader: 2)
      DebugRecordFuzz.stop_record(leader: leader, cpus: [{ 'state' => 'stopped', 'pc' => 0x10 }],
                                  trace: [{ 'cpu' => 2, 'index' => 1, 'time_ns' => 9 }], frames: [0xffff_0000_0008_1234],
                                  text: "panic: seeded on cpu #{leader}\nlog line\n")
    end

    # A stopped machine's slots: CPU 1 waits for a lock, CPU 2 leads, CPU 3 did not answer.
    SLOTS = { 1 => { state: 'waiting', aux: 0xdead00, thread: 0xffff_0000_8101_0000, regs: MemoryImageFuzz.registers(0x1000) },
              2 => { state: 'leader', thread: 0xffff_0000_8102_0000, regs: MemoryImageFuzz.registers(0x2000) },
              3 => { state: 'unanswered' } }.freeze

    # The seeds, each a stop image and its pages as sample gives them: a
    # machine that stopped itself, the same with its anchor copied to a second
    # page, one that did not stop itself, an anchor the kernel has not sealed,
    # and that beside a sealed forgery.
    def seeds
      fields = { 'ram' => [[RAM, RAM_PAGES * PAGE]], 'version' => ANCHOR::VERSION }
      anchor = [anchor_page(fields), fields]
      running = [anchor_page(fields.merge('stop' => 0)), fields]
      unsealed = [anchor_page(fields.merge('crc' => 0)), fields]
      notes = Array.new(4) { |cpu| MemoryImageFuzz.registers(0x9000 + (cpu * 0x10000)) }
      [[stop_image(page: anchor.first, slots: SLOTS, record: record, notes: notes), { anchor: anchor }],
       [stop_image(page: anchor.first, slots: SLOTS, record: record, forgery: anchor.first), { anchor: anchor, forgery: anchor }],
       [stop_image(page: running.first, slots: {}, record: '', notes: notes), { anchor: running }],
       [stop_image(page: unsealed.first, slots: SLOTS, record: record), { anchor: unsealed }],
       [stop_image(page: unsealed.first, slots: SLOTS, record: record, forgery: anchor.first), { anchor: unsealed, forgery: anchor }]]
    end

    # A random page and the fields it was built from.
    def random_page(random)
      word = -> { random.rand(2**64) }
      count = random.rand(8).zero? ? ANCHOR::RANGES_MAX + 1 : random.rand(0..ANCHOR::RANGES_MAX)
      ram = Array.new(count) { [random.rand(0..2**20) * PAGE, random.rand(8).zero? ? 0 : random.rand(1..4) * PAGE] }
      ram = ram.each_with_object([]) { |range, list| list << [(list.last&.sum || 0) + range.first, range.last] } unless random.rand(4).zero?
      fields = { 'stop' => random.rand(4).zero? ? random.rand(2**32) : random.rand(0..ANCHOR::CPU_LIMIT),
                 'version' => random.rand(8).zero? ? random.rand(2**32) : ANCHOR::VERSION, 'kernel_root' => word.call, 'ram' => ram }
      crc = [nil, nil, nil, nil, nil, 0, random.rand(2**32)].sample(random: random)
      page = anchor_page(crc ? fields.merge('crc' => crc) : fields)
      page.setbyte(random.rand(PAGE), random.rand(256)) if random.rand(6).zero?
      [page, fields]
    end

    # The anchor's CRC as the design states it, written apart from the
    # reader's: CRC-32C of the page with its crc and stop words zero.
    def model_crc(page)
      zeroed = page.b.dup
      [ANCHOR::CRC_AT, ANCHOR::STOP_AT].each { |at| zeroed[at, 4] = "\0" * 4 }
      CrashFrame.crc32c(zeroed)
    end

    def stop_of(page) = page.byteslice(ANCHOR::STOP_AT, 4).unpack1('L<')

    # Whether read must accept page, built from fields and maybe mutated after:
    # the model of the anchor's rules. A mutation of any byte but the stop
    # word's breaks the CRC, so the stop word is read from the page.
    def valid?(page, fields)
      crc = page.byteslice(ANCHOR::CRC_AT, 4).unpack1('L<')
      ram = fields.fetch('ram')
      page.start_with?(ANCHOR::MAGIC) && crc != 0 && crc == model_crc(page) && fields.fetch('version') == ANCHOR::VERSION &&
        stop_of(page) <= ANCHOR::CPU_LIMIT && ram.size <= ANCHOR::RANGES_MAX &&
        ram.all? { |_, length| length.positive? } && ram.each_cons(2).all? { |(base, length), (after, _)| base + length < after }
    end

    # read of a page accepts it exactly when the model does, and then gives
    # the fields it was built with; anything but a refusal raised is a
    # broken promise.
    def check_read(page, fields)
      anchor = begin
        ANCHOR.read(page, address: RAM)
      rescue ANCHOR::Refused
        nil
      end
      model = valid?(page, fields)
      raise Error, "read #{anchor ? 'accepted' : 'refused'} a page the model #{model ? 'accepts' : 'refuses'}" if anchor.nil? == model
      return if anchor.nil?
      return if anchor.stop == stop_of(page) && anchor.build_id == BUILD && anchor.ram.map { |range| [range.base, range.length] } == fields.fetch('ram')

      raise Error, 'read accepted a page and gave other fields than it was built with'
    end

    # search over an image whose anchor page and forgery (each a page and its
    # fields, or nil) are given: a page that bears the magic and names BUILD
    # is a candidate, valid or not, and only a lone valid candidate is taken.
    def check_search(bytes, pages)
      image = MemoryImage.open(MemoryImage::Bytes.new(bytes))
      candidates = pages.select { |_, (page, _)| page&.start_with?(ANCHOR::MAGIC) && page.byteslice(ANCHOR::BUILD_AT, 8) == [BUILD].pack('H*') }
      valid = candidates.size == 1 ? candidates.select { |_, (page, fields)| valid?(page, fields) }.keys : []
      found = begin
        ANCHOR.search(image, addresses: image.pages(PAGE), bundle: ->(build) { build == BUILD })
      rescue ANCHOR::Refused
        nil
      end
      raise Error, "search gave an anchor where #{candidates.size} pages are candidates" if found && valid.size != 1
      raise Error, 'search refused the one anchor of the image' if found.nil? && valid.size == 1
      raise Error, 'search gave another page than the anchor' if found && found.address != RAM + AT.fetch(valid.first)
    end

    # Runs every command over bytes as a target with BUILD's bundle in the
    # tree; raises when a line is not escaped or anything but a refusal ends one.
    def check_tool(bytes)
      Dir.mktmpdir('debug-anchor-fuzz') do |directory|
        FileUtils.mkdir_p(DebugBundle.directory(root: directory, build_id: BUILD))
        File.write(File.join(DebugBundle.directory(root: directory, build_id: BUILD), DebugBundle::KERNEL), 'not an image')
        path = File.join(directory, 'image')
        File.binwrite(path, bytes)
        COMMANDS.each do |command|
          out = StringIO.new
          err = StringIO.new
          Debug.run(['-n', path, *command.split], out: out, err: err, root: directory)
          [out.string, err.string].each do |text|
            raise Error, "#{command}: unescaped output #{text.inspect}" if DebugRecordFuzz.unsafe?(text.b.force_encoding(Encoding::UTF_8).delete("\n"))
          end
        end
      end
    end

    # A random stop image: its bytes, and its anchor's and forgery's pages and fields.
    def sample(random)
      anchor = random_page(random)
      check_read(*anchor)
      forgery = random.rand(4).zero? ? [anchor, random_page(random)].sample(random: random) : nil
      slots = (0...ANCHOR::CPU_LIMIT).to_a.sample(random.rand(0..5), random: random).to_h do |cpu|
        [cpu, { state: CrashFrame::STATES.values.sample(random: random), aux: random.rand(2**64),
                regs: MemoryImageFuzz.registers(random.rand(2**40)) }]
      end
      buffer = random.rand(3).zero? ? random.bytes(random.rand(0..200)) : DebugRecordFuzz.random_record(random)
      notes = Array.new(random.rand(0..3)) { MemoryImageFuzz.registers(random.rand(2**40)) }
      [stop_image(page: anchor.first, slots: slots, record: buffer, notes: notes, forgery: forgery&.first),
       { anchor: anchor, forgery: forgery }]
    end

    def exercise(bytes, pages)
      check_search(bytes, pages)
      check_tool(bytes)
    end

    def run(seconds:, seed:)
      random = Random.new(seed)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 0
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        exercise(*sample(random))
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

  Erx::DebugAnchorFuzz.seeds.each { |seed| Erx::DebugAnchorFuzz.exercise(*seed) }
  puts "debug anchors: #{Erx::DebugAnchorFuzz.run(**options)} inputs"
end
