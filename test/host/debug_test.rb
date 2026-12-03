# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require_relative '../../tools/lib/erx/debug'
require_relative '../../tools/fuzz/debug_anchor'
require_relative '../../tools/fuzz/debug_record'
require_relative '../../tools/fuzz/memory_image'

# tools/erx debug over crash records (docs/design-debugger.md, "The host's
# debugger"): each command a record serves prints the seeded values, a record
# serves trace from its tail with each gap counted, the commands that need
# what a record lacks are refused with the need named, and nothing a target
# holds reaches the terminal unescaped.
class DebugTest < Minitest::Test
  FUZZ = Erx::DebugRecordFuzz
  LEADER_PC = 0xffff_0000_0008_1234
  CPUS = [{ 'state' => 'stopped', 'pc' => 0xffff_0000_0008_2000, 'sp' => 0xffff_0000_0011_0000 },
          { 'state' => 'waiting', 'pc' => 0xffff_0000_0008_3000, 'sp' => 0xffff_0000_0012_0000, 'aux' => 0xffff_0000_00de_ad00 },
          { 'state' => 'leader', 'pc' => LEADER_PC, 'sp' => 0xffff_0000_0013_0000 },
          { 'state' => 'unanswered' }].freeze
  # CPU 0 lost two records between its indices 4 and 7; CPU 2's run ahead of CPU 0's in time.
  TRACE = [{ 'cpu' => 0, 'index' => 3, 'time_ns' => 100 }, { 'cpu' => 0, 'index' => 4, 'time_ns' => 300 },
           { 'cpu' => 0, 'index' => 7, 'time_ns' => 500, 'thread' => 0xabc, 'space' => 0xdef, 'arg' => [0x11, 0x22, 0] },
           { 'cpu' => 2, 'index' => 10, 'time_ns' => 200, 'event' => 'park', 'arg' => [5, 6_000, 0] },
           { 'cpu' => 2, 'index' => 11, 'time_ns' => 400 }].freeze

  def record(**fields)
    FUZZ.stop_record(**{ leader: 2, cpus: CPUS, trace: TRACE, frames: [LEADER_PC, 0xffff_0000_0008_0100],
                         text: "panic: seeded on cpu 2\nlog line\n" }.merge(fields))
  end

  # The lines tools/erx debug prints for target bytes, its status and what it said on
  # standard error. root is the tree whose build it looks for debug bundles in, none by default, and
  # the line saying there is none is left out unless none is true.
  def debug(bytes, *command, numeric: true, root: nil, none: false)
    Dir.mktmpdir('debug-test') do |directory|
      path = File.join(directory, 'target')
      File.binwrite(path, bytes)
      out = StringIO.new
      err = StringIO.new
      status = Erx::Debug.run([*(numeric ? ['-n'] : []), path, *command], out: out, err: err,
                                                                       root: root || directory)
      lines = out.string.lines.map(&:chomp).drop(1)
      [none ? lines : lines.grep_v(/\Asymbols: none: /), status, err.string]
    end
  end

  BUILD = 'BUILDID8'.unpack1('H*')
  # Two functions of a kernel's text, the second's name longer than the kernel symbol table keeps.
  LONG = "erx_debug_test_a_function_whose_name_is_longer_than_the_symbol_table_keeps_#{'x' * 20}".freeze
  SOURCE = "long first(long a) { return a * 3 + 1; }\nlong #{LONG}(long a) { return first(a) * 5 + a; }\n".freeze

  # A tree whose build holds the bundle of build, an object of SOURCE as the kernel's
  # image: its functions lie from address 0 in the order of SOURCE.
  def with_bundle(build: BUILD)
    compiler = ENV.fetch('ERX_CLANG', '')
    skip 'naming addresses needs ERX_CLANG and its LLVM tools' if compiler.empty?

    Dir.mktmpdir('debug-test-bundle') do |directory|
      source = File.join(directory, 'kernel.c')
      File.write(source, SOURCE)
      bundle = Erx::DebugBundle.directory(root: directory, build_id: build)
      FileUtils.mkdir_p(bundle)
      assert system(compiler, '--target=aarch64-none-elf', '-O1', '-ffreestanding', '-c', source, '-o', File.join(bundle, Erx::DebugBundle::KERNEL))
      yield directory
    end
  end

  def test_addresses_are_named_from_the_bundle_of_the_records_build
    with_bundle do |root|
      named = record(frames: [0x4, 0x10])
      lines, status, = debug(named, 'bt', numeric: false, root: root, none: true)
      assert_equal 0, status
      assert_match(/\A#0 0x0000000000000004 first\+0x4\z/, lines.first)
      assert_match(/\A#1 0x0000000000000010 #{LONG}\+0x4\z/, lines.last)
      cut, = debug(named, 'bt', root: root)
      assert_match(/\A#1 0x0000000000000010 #{LONG[0, 64]}\+0x4\z/, cut.last)
      registers, = debug(named, 'regs', root: root)
      assert_includes registers, 'pc 0x0000000000000004 first+0x4'
      assert_includes registers, 'gpr0 0x0000000000001000'
      report, = debug(named, 'report', numeric: false, root: root, none: true)
      assert_includes report, '#0 0x0000000000000004 first+0x4'
      refute(report.any? { |line| line.start_with?('symbols: none') })
    end
  end

  # Seeded fault: a lookup that takes the only bundle there is, whatever its build,
  # names these frames.
  def test_a_record_of_another_build_is_never_named
    with_bundle(build: '0123456789abcdef') do |root|
      lines, status, = debug(record(frames: [0x4]), 'bt', root: root, none: true)
      assert_equal 0, status
      assert_equal ["symbols: none: build #{BUILD} has no debug bundle in #{root}/build/debug; addresses are numbers", '#0 0x0000000000000004'],
                   lines
    end
  end

  # Each command that prints an address without the build's symbols says why
  # once, just before the first line that holds one, as the prompt, which
  # prints as it goes, does; a command that prints none says nothing.
  def test_without_a_bundle_each_command_that_prints_an_address_says_why_once_before_it
    Dir.mktmpdir('debug-test') do |directory|
      path = File.join(directory, 'target')
      File.binwrite(path, record(cpus: [{ 'state' => 'offline' }, *CPUS.drop(1)]))
      out = StringIO.new
      Erx::Debug.run(['-n', path, '-'], out: out, err: StringIO.new, root: directory,
                                        input: StringIO.new("show panic\ncpus\nbt\ntrace\nregs\n"))
      lines = out.string.lines.map(&:chomp)
      said = "symbols: none: build #{BUILD} has no debug bundle in #{directory}/build/debug; addresses are numbers"
      assert_equal 3, lines.count(said)
      assert_equal ['cause: panic', 'cpu 0 offline', said, 'cpu 1 waiting pc 0xffff000000083000 sp 0xffff000000120000 lock 0xffff000000dead00'],
                   lines.values_at(1, 5, 6, 7)
      lines.each_with_index.select { |line, _| line == said }.each { |_, index| assert_match(/ 0x\h{16}/, lines[index + 1]) }
    end
  end

  def test_show_panic_names_the_cause_message_build_and_leader
    lines, status, = debug(record, 'show', 'panic')
    assert_equal 0, status
    assert_equal ['cause: panic', 'message: panic: seeded on cpu 2', "build: #{'BUILDID8'.unpack1('H*')}", 'leader: cpu 2'], lines
  end

  def test_cpus_gives_each_entry_with_the_lock_of_a_waiting_cpu
    lines, = debug(record, 'cpus')
    assert_equal ['cpu 0 stopped pc 0xffff000000082000 sp 0xffff000000110000',
                  'cpu 1 waiting pc 0xffff000000083000 sp 0xffff000000120000 lock 0xffff000000dead00',
                  'cpu 2 leader pc 0xffff000000081234 sp 0xffff000000130000', 'cpu 3 unanswered'], lines
  end

  def test_regs_gives_the_leaders_registers_and_another_cpus_words
    lines, = debug(record, 'regs')
    assert_equal 'gpr0 0x0000000000001000', lines.first
    assert_includes lines, 'pc 0xffff000000081234'
    assert_equal 34, lines.size
    other, = debug(record, 'show', 'registers', '1')
    assert_equal ['pc 0xffff000000083000', 'sp 0xffff000000120000', 'fp 0x0000000000000000',
                  'return_address 0x0000000000000000', 'processor_state 0x0000000000000000', 'aux 0xffff000000dead00'].sort, other.sort
  end

  def test_bt_gives_the_leaders_frames_and_refuses_another_cpus
    lines, = debug(record, 'where')
    assert_equal ['#0 0xffff000000081234', '#1 0xffff000000080100'], lines
    _, status, err = debug(record, 'bt', '0')
    assert_equal 1, status
    assert_match(/needs its stack walked in memory/, err)
  end

  def test_trace_merges_by_time_and_counts_each_gap
    lines, = debug(record, 'trace')
    assert_equal ["trace: the record's tail; what lies before and after each CPU's records is unknown",
                  'cpu 0 tail index 3 to 7', 'cpu 2 tail index 10 to 11',
                  'cpu 0 index 3 time_ns 100 switch thread 0x0 space 0x0 next 0x0 next_space 0x0',
                  'cpu 2 index 10 time_ns 200 park thread 0x0 space 0x0 slot 0x5 deadline 0x1770',
                  'cpu 0 index 4 time_ns 300 switch thread 0x0 space 0x0 next 0x0 next_space 0x0',
                  'cpu 2 index 11 time_ns 400 switch thread 0x0 space 0x0 next 0x0 next_space 0x0',
                  'cpu 0 gap of 2 records after index 4, half written or overwritten while read',
                  'cpu 0 index 7 time_ns 500 switch thread 0xabc space 0xdef next 0x11 next_space 0x22'], lines
    last, = debug(record, 'trace', '1')
    assert_equal lines.first(3) + lines.last(2), last
  end

  def test_trace_says_when_the_rings_did_not_record
    none = record(trace: [], header: { 'flags' => Erx::CrashFrame::TRACE_NONE })
    assert_equal ['kernel trace rings did not record'], debug(none, 'trace').first
  end

  def test_report_warns_first_of_a_cpu_that_did_not_answer
    lines, status, = debug(record, numeric: false, none: true)
    assert_equal 0, status
    assert_match(/\Acpu 3 did not answer the stop and may still run/, lines.first)
    assert_match(/\Asymbols: none: build #{BUILD} has no debug bundle/, lines[lines.index { |line| line.start_with?('cpu 0 stopped') } - 1])
    assert_includes lines, 'cpu 1 waiting pc 0xffff000000083000 sp 0xffff000000120000 lock 0xffff000000dead00'
    assert_includes lines, '#1 0xffff000000080100'
    assert_includes lines, 'text: log line'
  end

  def test_a_frame_in_a_console_log_is_the_same_record
    framed = "boot banner\n#{Erx::CrashFrameFuzz.frame_of(record)}after\n"
    assert_equal debug(record, 'report').first, debug(framed, 'report').first
  end

  def test_log_gives_the_records_text
    assert_equal ['log line'], debug(record, 'show', 'msgbuf', '1').first
  end

  def test_commands_that_need_more_than_a_record_are_refused_by_need
    { %w[threads] => 'memory', %w[x 0x1000] => 'memory', %w[x/g 0x1000] => 'memory', %w[continue] => 'control', %w[now] => 'time',
      %w[reset] => 'a held board' }.each do |command, need|
      _, status, err = debug(record, *command)
      assert_equal 1, status, command.join(' ')
      assert_match(/needs #{need}/, err, command.join(' '))
    end
  end

  def test_arguments_out_of_their_bounds_are_refused
    [%w[regs 16], %w[regs 4], %w[regs 3], %w[trace 0], %w[trace 0x1ffffffffffffffff], %w[trace 1 2], %w[bogus],
     %w[regs -1], %w[x/z 0x1000], %w[x/ 0x1000], %w[x/bh 0x1000], %w[cpus/b]].each do |command|
      _, status, err = debug(record, *command)
      assert_equal 1, status, command.join(' ')
      refute_empty err, command.join(' ')
    end
  end

  def test_a_raw_record_must_end_where_its_length_says
    _, status, err = debug("#{record}x", 'report')
    assert_equal 1, status
    assert_match(/length/, err)
  end

  def image
    Erx::MemoryImageFuzz.core(segments: [Erx::MemoryImageFuzz::Segment.new(physical: 0x4000_0000, bytes: 'x' * 64)],
                              cpus: [Erx::MemoryImageFuzz.registers(0x1000), Erx::MemoryImageFuzz.registers(LEADER_PC)])
  end

  def test_a_memory_images_registers_come_from_its_register_notes
    lines, status, = debug(image, 'regs', '1')
    assert_equal 0, status
    assert_equal 34, lines.size
    assert_equal ["gpr0 0x#{format('%016x', LEADER_PC)}", "gpr30 0x#{format('%016x', LEADER_PC + 30)}",
                  "sp 0x#{format('%016x', LEADER_PC + 0x100)}", "pc 0x#{format('%016x', LEADER_PC + 0x200)}",
                  'state 0x00000000000003c5'], lines.values_at(0, 30, 31, 32, 33)
    _, status, err = debug(image, 'regs', '2')
    assert_equal 1, status
    assert_match(/cpu 2 has no register note in the image, which holds 2/, err)
    _, status, err = debug(image, 'regs')
    assert_equal 1, status
    assert_match(/needs a CPU named: without the image's anchor/, err)
  end

  def test_a_memory_image_refuses_what_needs_its_anchor
    [%w[report], %w[cpus], %w[bt 0], %w[x 0]].each do |command|
      _, status, err = debug(image, *command)
      assert_equal 1, status, command
      assert_match(/needs the image's anchor/, err, command)
    end
    _, status, err = debug(image, 'stop')
    assert_equal 1, status
    assert_match(/stop needs control: a memory image/, err)
  end

  def test_a_malformed_memory_image_is_refused_with_why
    _, status, err = debug("\x7fELF#{"\0" * 60}", 'report')
    assert_equal 1, status
    assert_match(/no valid memory image: .*class 0/, err)
  end

  ANCHOR = Erx::DebugAnchorFuzz
  NOT_STOPPED = "the machine did not stop itself: each CPU is shown from the target's own registers"

  # debug over a stop image in a tree that holds a bundle of BUILD, whose
  # kernel image names nothing.
  def anchored(bytes, *command, none: false)
    Dir.mktmpdir('debug-test-anchored') do |root|
      FileUtils.mkdir_p(Erx::DebugBundle.directory(root: root, build_id: BUILD))
      File.write(File.join(Erx::DebugBundle.directory(root: root, build_id: BUILD), Erx::DebugBundle::KERNEL), 'not an image')
      debug(bytes, *command, root: root, none: none)
    end
  end

  def test_a_stopped_images_commands_read_its_stop_slots_and_crash_buffer
    stopped, = ANCHOR.seeds.first
    report, status, = anchored(stopped, 'report')
    assert_equal 0, status
    assert_match(/\Acpu 3 did not answer the stop/, report.first)
    assert_equal ['cpu 1 waiting pc 0x0000000000001200 sp 0x0000000000001100 thread 0xffff000081010000 lock 0x0000000000dead00',
                  'cpu 2 leader pc 0x0000000000002200 sp 0x0000000000002100 thread 0xffff000081020000',
                  'cpu 3 unanswered pc 0x0000000000039200 sp 0x0000000000039100'], report.grep(/\Acpu \d (waiting|leader|unanswered) pc/)
    assert_includes report, 'leader: cpu 2'
    assert_equal ['cause: panic', 'message: panic: seeded on cpu 2', "build: #{BUILD}", 'leader: cpu 2'], anchored(stopped, 'show', 'panic').first
    assert_equal 'cpu 0 pc 0x0000000000009200 sp 0x0000000000009100', anchored(stopped, 'cpus').first.first
    assert_equal 4, anchored(stopped, 'cpus').first.size
    assert_equal ['gpr0 0x0000000000001000', 'pc 0x0000000000001200'], anchored(stopped, 'regs', '1').first.values_at(0, 32)
    assert_equal 'pc 0xffff000000081234', anchored(stopped, 'regs').first[32]
    assert_equal ['#0 0xffff000000081234'], anchored(stopped, 'bt').first
    assert_equal ['panic: seeded on cpu 2', 'log line'], anchored(stopped, 'log').first
    assert_equal 'cpu 2 index 1 time_ns 9 switch thread 0x0 space 0x0 next 0x0 next_space 0x0', anchored(stopped, 'trace').first.last
    assert_equal 'gpr0 0x0000000000009000', anchored(stopped, 'regs', '0').first.first
    _, status, err = anchored(stopped, 'regs', '4')
    assert_equal 1, status
    assert_match(/cpu 4 is not among the target's 4 CPUs/, err)
  end

  def test_an_image_that_did_not_stop_itself_shows_each_cpu_from_its_register_notes
    running, = ANCHOR.seeds[2]
    cpus = (0..3).map { |cpu| format('cpu %<cpu>d pc 0x%<pc>016x sp 0x%<sp>016x', cpu: cpu, pc: 0x9200 + (cpu * 0x10000), sp: 0x9100 + (cpu * 0x10000)) }
    assert_equal [NOT_STOPPED, "build: #{BUILD}", *cpus], anchored(running, 'report').first
    assert_equal [NOT_STOPPED, "build: #{BUILD}"], anchored(running, 'show', 'panic').first
    assert_equal [NOT_STOPPED, *cpus], anchored(running, 'cpus').first
    assert_equal [NOT_STOPPED, 'gpr0 0x0000000000019000'], anchored(running, 'regs', '1').first.first(2)
    { %w[regs] => 'regs needs a CPU named: the machine did not stop itself', %w[bt] => 'bt needs a CPU named',
      %w[bt 1] => 'published no stop slot with registers', %w[log] => 'log needs the crash record: the machine did not stop itself',
      %w[threads] => "the kernel's threads need the build's walkers and symbols" }.each do |command, said|
      _, status, err = anchored(running, *command)
      assert_equal 1, status, command.join(' ')
      assert_match(/#{said}/, err, command.join(' '))
    end
  end

  # Two anchors, an unsealed one, or one whose build has no bundle are each
  # refused by name, and so is a crash buffer that holds another stop's record.
  def test_an_image_needs_one_sealed_anchor_of_a_build_with_a_bundle_and_its_own_record
    { 1 => /cpus needs the image's anchor and what it names: 2 pages bear the anchor magic .*: p:0x0000000040002000; p:0x000000004000f000/,
      3 => /the page at p:0x0000000040002000 has a crc of zero/, 4 => /2 pages bear the anchor magic/ }.each do |seed, said|
      _, status, err = anchored(ANCHOR.seeds[seed].first, 'cpus')
      assert_equal 1, status
      assert_match(said, err)
    end
    _, status, err = debug(ANCHOR.seeds.first.first, 'cpus')
    assert_equal 1, status
    assert_match(/the first p:0x0000000040002000 names build #{BUILD}\z/, err.chomp)
    other = ANCHOR.stop_image(page: ANCHOR.anchor_page, slots: ANCHOR::SLOTS, record: ANCHOR.record(leader: 1))
    _, status, err = anchored(other, 'report')
    assert_equal 1, status
    assert_match(/report needs the crash record: the crash record's leader is cpu 1, not the anchor's 2/, err)
    assert_equal 0, anchored(other, 'cpus')[1]
    built = ANCHOR.stop_image(page: ANCHOR.anchor_page, slots: ANCHOR::SLOTS,
                              record: Erx::DebugRecordFuzz.seal(ANCHOR.record.sub('BUILDID8', 'BUILDID9')))
    assert_match(/the crash record names build 4255494c44494439, not the anchor's #{BUILD}/, anchored(built, 'log')[2])
    garbled = ANCHOR.stop_image(page: ANCHOR.anchor_page, slots: ANCHOR::SLOTS, record: ANCHOR.record.sub('panic: seeded', 'panic: Seeded'))
    assert_match(/log needs the crash record: the crash buffer holds no valid record: crc/, anchored(garbled, 'log')[2])
  end

  # The boot zeroes the crash buffer, so an image taken between a stop's claim
  # and its record shows none, never the record an earlier boot of the same
  # build and leader left there, which every check of the tool would pass.
  def test_a_stopped_image_whose_crash_buffer_the_boot_zeroed_shows_no_record
    cleared = ANCHOR.stop_image(page: ANCHOR.anchor_page, slots: ANCHOR::SLOTS, record: '')
    _, status, err = anchored(cleared, 'show', 'panic')
    assert_equal 1, status
    assert_match(/show panic needs the crash record: the crash buffer at p:0x\h{16} holds no record$/, err)
    assert_equal 0, anchored(cleared, 'cpus')[1]
  end

  # A stopped image whose tables map the kernel's KERNEL_PAGE and the root
  # task's SPACE_PAGE to DATA, through four levels of 4 KiB tables; the L3
  # entries after DATA's point at a hole in the anchor's map, at RAM the map
  # allows past the image's end, and at nothing. The map holds 64 pages,
  # the image 24. CPU 1's slot names the root task's space, its root word
  # carrying an ASID.
  KERNEL_PAGE = 0xffff_0000_4000_8000
  SPACE_PAGE = 0x0000_0080_4000_8000
  RAM = Erx::DebugAnchorFuzz::RAM
  AT = { kernel_l0: 0x1000, l1: 0x10000, l2: 0x11000, l3: 0x12000, data: 0x13000, space_l0: 0x14000 }.freeze
  # Both halves 48 bits with a 4 KiB granule, output 48 bits.
  TRANSLATION = (16 << 16) | (2 << 30) | (5 << 32) | 16

  def x_image(stop: 3)
    entry = ->(table, index, target) { [AT.fetch(table) + (index * 8), [target | 3].pack('Q<')] }
    data = "\x7fELF\x02\x01\x01".b.ljust(16, "\0") + [LEADER_PC].pack('Q<')
    writes = [entry.(:kernel_l0, 0, RAM + AT[:l1]), entry.(:space_l0, 1, RAM + AT[:l1]), entry.(:l1, 1, RAM + AT[:l2]),
              entry.(:l2, 0, RAM + AT[:l3]), entry.(:l3, 8, RAM + AT[:data]), entry.(:l3, 9, 0x9000_0000),
              entry.(:l3, 10, RAM + 0x30000), [AT[:data], data], [AT[:data] + 0xff8, [0x1122_3344_5566_7788].pack('Q<')]].to_h
    page = ANCHOR.anchor_page('ram' => [[RAM, 64 * 4096]], 'translation' => TRANSLATION, 'kernel_root' => RAM + AT[:kernel_l0],
                              'root_task_root' => RAM + AT[:space_l0], 'stop' => stop)
    slots = ANCHOR::SLOTS.merge(1 => ANCHOR::SLOTS[1].merge(root: (5 << 48) | (RAM + AT[:space_l0])))
    ANCHOR.stop_image(page: page, slots: slots, record: ANCHOR.record, writes: writes)
  end

  def test_x_reads_each_space_through_its_tables_and_the_map
    image = x_image
    { %W[x/b #{format('0x%x', KERNEL_PAGE)},16] => ['0xffff000040008000  7f 45 4c 46 02 01 01 00 00 00 00 00 00 00 00 00  |.ELF............|'],
      %w[x/l p:0x40013000,5] => ['p:0x0000000040013000  464c457f 00010102 00000000 00000000', 'p:0x0000000040013010  00081234'],
      %W[x/l root:#{format('0x%x', SPACE_PAGE)}] => ['root:0x0000008040008000  464c457f'],
      %w[x/h cpu1:0x8040008004,2] => ['cpu1:0x0000008040008004  0102 0001'],
      %w[x/b ffff00004000800e,4] => ['0xffff00004000800e  00 00                                            |..|',
                                     '0xffff000040008010  34 12                                            |4.|'],
      %w[x/g 0xffff000040008ff8,3] => ['0xffff000040008ff8  1122334455667788', '0xffff000040009000  not memory'],
      %w[x 0xffff00004000a000] => ['0xffff00004000a000  not here'],
      %w[x 0xffff00004000b000] => ['0xffff00004000b000  not mapped'],
      %w[x root:0x40008000] => ['root:0x0000000040008000  not mapped'],
      %w[x 0x0000008040008000] => ['0x0000008040008000  not mapped'] }.each do |command, lines|
      got, status, = anchored(image, *command)
      assert_equal [lines, 0], [got, status], command.join(' ')
    end
    # x/g asks the symbols for a name as it makes its first line, so the
    # reason there are none comes first; a line that reads nothing, and a
    # unit that shows no symbol, ask nothing.
    got, = anchored(image, 'x', '0xffff000040008010', none: true)
    assert_match(/\Asymbols: none: .*; addresses are numbers\z/, got.first)
    assert_equal '0xffff000040008010  ffff000000081234', got.last
    assert_equal ['0xffff00004000b000  not mapped'], anchored(image, 'x', '0xffff00004000b000', none: true).first
    assert_equal 1, anchored(image, 'x/l', '0xffff000040008010', none: true).first.size
  end

  def test_x_refuses_in_one_line_before_it_reads
    image = x_image
    { %w[x] => 'x: needs an address', %w[x q:0] => 'x: not an address: q:0', %w[x 0,0] => 'x: a count of zero reads nothing',
      %w[x/b 0,4097] => 'x: 4097 units of 1 bytes are more than hold_read_max, 4096 bytes',
      %w[x 0xfffffffffffffff8,2] => 'x: the range from 0xfffffffffffffff8 runs past the top of the address space',
      %w[x/h 1] => 'x: 0x0000000000000001 is not a multiple of 2 bytes', %w[x cpu64:0] => 'x: cpu64 is past the CPU limit 64', %w[x cpu01:0] => 'x: not an address: cpu01:0',
      %w[x cpu3:0] => 'x: cpu 3 published no stop slot with registers, so its space is unknown',
      %w[x/z 0] => 'unknown command: x/z' }.each do |command, said|
      got, status, err = anchored(image, *command)
      assert_equal [[], 1, "#{said}\n"], [got, status, err], command.join(' ')
    end
    _, status, err = anchored(x_image(stop: 0), 'x', 'cpu1:0')
    assert_equal [1, "x: cpu1 names the space a CPU stopped in, and the machine did not stop itself\n"], [status, err]
    assert_equal ['0xffff000040008000  464c457f'], anchored(x_image(stop: 0), 'x/l', '0xffff000040008000').first
    _, status, err = anchored(ANCHOR.stop_image(page: ANCHOR.anchor_page, slots: ANCHOR::SLOTS, record: ''), 'x', '0')
    assert_equal [1, "x: the translation word 0x0000000000000010 names no granule for the kernel half\n"], [status, err]
  end

  # A file that shrinks after its headers were checked is refused by the
  # command that reads past its end, through the target's one refusal.
  def test_an_image_that_shrinks_while_read_is_refused_by_the_command
    Dir.mktmpdir('debug-test') do |directory|
      path = File.join(directory, 'target')
      File.binwrite(path, ANCHOR.seeds.first.first)
      input = Object.new
      input.define_singleton_method(:each_line) do
        File.truncate(path, 4096)
        ["cpus\n"].each
      end
      err = StringIO.new
      assert_equal 1, Erx::Debug.run(['-n', path, '-'], out: StringIO.new, err: err, input: input, root: directory)
      assert_match(/\Acpus: the image ends before byte \d+: it changed while read/, err.string)
    end
  end

  # A frame whose text holds what a terminal would act on is refused, and the
  # refusal prints the frame's lines escaped.
  def test_hostile_text_reaches_the_terminal_escaped
    hostile = record(text: "\e]0;owned\a\u202e\xc2\x9b\xff\tend\n".b)
    out, status, = debug("x\n#{Erx::CrashFrameFuzz.frame_of(hostile)}", 'report')
    assert_equal 1, status
    refute_empty out
    out.each { |line| refute FUZZ.unsafe?(line) }
  end

  # The one writer escapes every line, the target's name among them.
  def test_a_target_name_reaches_the_terminal_escaped
    Dir.mktmpdir('debug-test') do |directory|
      path = File.join(directory, "rec\e]0;owned\a\u202e")
      File.binwrite(path, record)
      out = StringIO.new
      assert_equal 0, Erx::Debug.run(['-n', path, 'help'], out: out, err: StringIO.new)
      refute FUZZ.unsafe?(out.string.lines.first.chomp)
      assert_includes out.string.lines.first, '<U+202E>'
    end
  end

  def test_the_commands_read_from_standard_input_one_a_line
    Dir.mktmpdir('debug-test') do |directory|
      path = File.join(directory, 'target')
      File.binwrite(path, record)
      out = StringIO.new
      status = Erx::Debug.run(['-n', path, '-'], out: out, err: StringIO.new, input: StringIO.new("show panic\n\nbogus\nlog 1\n"))
      assert_equal 1, status
      assert_equal ['cause: panic', 'log line'], out.string.lines.map(&:chomp).values_at(1, -1)
    end
  end

  def test_a_fault_record_names_its_fault_and_an_unknown_event_its_number
    fault = { 'kind' => Erx::CrashFrame::CODEC.member('fault_kind', 'memory'), 'addr' => 0x40 }
    trace = [{ 'cpu' => 1, 'index' => 0, 'time_ns' => 7, 'event' => 0xdeadbeef, 'arg' => [1, 2, 3] }]
    lines, = debug(record(cause: :fault, frames: [], trace: trace, header: { 'fault' => Erx::CrashFrameFuzz::NO_FAULT.merge(fault) }))
    assert_includes lines, 'fault: kind memory cause 0x0 addr 0x40 pc 0x0 thread 0x0 space 0x0 status 0'
    assert_includes lines, 'cpu 1 index 0 time_ns 7 event 3735928559 thread 0x0 space 0x0 arg0 0x1 arg1 0x2 arg2 0x3'
  end

  def test_a_brief_record_refuses_what_it_does_not_carry
    brief = Erx::CrashFrameFuzz.brief_record
    assert_equal 0, debug(brief, 'show', 'panic')[1]
    { %w[regs] => 'needs CPUs', %w[trace] => 'brief form carries no trace tail', %w[cpus] => 'needs CPUs' }.each do |command, said|
      _, status, err = debug(brief, *command)
      assert_equal 1, status, command.join(' ')
      assert_match(/#{said}/, err, command.join(' '))
    end
  end

  # The kernel's threads in a stop image (docs/design-debugger.md, "A
  # thread's registers" and the `threads`, `thread ID` and `bt` rows): a
  # list laid out as Fiasco's (test/host/debug_walk_test.rb) in kernel
  # pages KERNEL_PAGE (the list object, a stray App_cpu_thread at +0x100)
  # and the three after it, a thread a page with its stack in the same
  # page: one running on CPU 2, one switched out, one never run. The
  # kernel's walker words record Thread_object and Kernel_thread but not
  # App_cpu_thread. CPU 1 stopped in user mode (its state's mode bits
  # zero), naming a thread the walk does not list.
  LIST = KERNEL_PAGE
  STRAY = KERNEL_PAGE + 0x100
  RUNNING = KERNEL_PAGE + 0x1000
  SWITCHED = KERNEL_PAGE + 0x2000
  FRESH = KERNEL_PAGE + 0x3000
  PAGES = { LIST => 0x13000, RUNNING => 0x15000, SWITCHED => 0x16000, FRESH => 0x17000 }.freeze
  KOBJECT = 536
  RUN_PC = 0xffff_0000_0008_5000
  WALKERS = <<~TEXT
    walk thread
    from symbol Kobject_dbg::_kobjects head 0
    step list Kobject_dbg._dli_next link 8 node 8
    base Thread
    only Thread_object size 672 Kobject_dbg 536 Context 0 Context_base 0
    only Kernel_thread size 672 Kobject_dbg 536 Context 0 Context_base 0
    only App_cpu_thread size 672 Kobject_dbg 536 Context 0 Context_base 0
    bound BOUND
    id Kobject_dbg._dbg_id 32 8 unsigned
    context Context._kernel_sp 72 8 pointer switch_stack stack 4096
    attr state kernel Context_base._state 8 8 unsigned flags Thread_state
    flag Thread_state 0x1 Thread_ready
    flag Thread_state 0x8 Thread_receive_wait
    end
  TEXT

  def node(object) = object + KOBJECT + 8

  # The words of the threads' memory by kernel address: the list in order
  # stray, running, switched out, never run; each object's class word, ID,
  # state and saved stack; the running thread's frame records under its
  # CPU's frame pointer (and a stale continuation at its saved stack), the
  # switched-out one's continuation and one record above it, the never-run
  # one's continuation and a zero frame pointer.
  def thread_words
    objects = [[STRAY, 0xc000, 9, 0, 0], [RUNNING, 0xa000, 5, 1, RUNNING + 0xd00], [SWITCHED, 0xb000, 6, 8, SWITCHED + 0xe00],
               [FRESH, 0xa000, 7, 1, FRESH + 0xf00]]
    links = [LIST, *objects.map { |object, *| node(object) }].then { |nodes| nodes.zip(nodes.rotate) }
    fields = objects.flat_map do |object, klass, id, state, saved|
      [[object + KOBJECT, klass], [object + KOBJECT + 32, id], [object + 8, state], [object + 72, saved]]
    end
    stacks = [[RUNNING + 0xd00, 0xdead], [RUNNING + 0xf00, RUNNING + 0xf40], [RUNNING + 0xf08, 0xffff_0000_0008_5100],
              [RUNNING + 0xf48, 0xffff_0000_0008_5200], [SWITCHED + 0xe00, 0xffff_0000_0008_6000], [SWITCHED + 0xe08, SWITCHED + 0xe40],
              [SWITCHED + 0xe48, 0xffff_0000_0008_6100], [FRESH + 0xf00, 0xffff_0000_0008_7000]]
    [*links, *fields, *stacks].to_h
  end

  # A stop image of the threads, words merged over thread_words; walkers
  # is the anchor's walker words field, record the crash record and stop
  # the anchor's stop word.
  def threads_image(words: {}, walkers: RAM + ANCHOR::AT[:walkers], record: ANCHOR.record, stop: 3)
    entry = ->(table, index, target) { [AT.fetch(table) + (index * 8), [target | 3].pack('Q<')] }
    tables = [entry.(:kernel_l0, 0, RAM + AT[:l1]), entry.(:l1, 1, RAM + AT[:l2]), entry.(:l2, 0, RAM + AT[:l3]),
              *PAGES.map { |page, at| entry.(:l3, (page >> 12) & 0x1ff, RAM + at) }]
    memory = thread_words.merge(words).map { |address, value| [PAGES.fetch(address & ~0xfff) + (address & 0xfff), [value].pack('Q<')] }
    page = ANCHOR.anchor_page('ram' => [[RAM, 64 * 4096]], 'translation' => TRANSLATION, 'kernel_root' => RAM + AT[:kernel_l0],
                              'walkers' => walkers, 'stop' => stop)
    gpr = Erx::MemoryImageFuzz.registers(0x2000).fetch('gpr').dup.tap { |words| words[29] = RUNNING + 0xf00 }
    running = Erx::MemoryImageFuzz.registers(0x2000).merge('gpr' => gpr, 'pc' => RUN_PC, 'sp' => RUNNING + 0xe00)
    slots = { 1 => ANCHOR::SLOTS[1].merge(regs: Erx::MemoryImageFuzz.registers(0x1000).merge('state' => 0)),
              2 => ANCHOR::SLOTS[2].merge(thread: RUNNING, regs: running), 3 => ANCHOR::SLOTS[3] }
    ANCHOR.stop_image(page: page, slots: slots, record: record,
                      writes: [*tables, *memory, [ANCHOR::AT[:walkers], [0xa000, 0xb000, 0].pack('Q<*')]].to_h)
  end

  # A crash record of CPU 2's stop holding frames.
  def leader_record(frames) = Erx::DebugRecordFuzz.stop_record(leader: 2, cpus: [{ 'state' => 'stopped' }], trace: [], text: "panic\n", frames: frames)

  # debug over bytes in a tree whose bundle of BUILD holds WALKERS (BOUND
  # replaced by bound, without its context line unless context) and a
  # kernel whose Kobject_dbg::_kobjects lies at LIST.
  def threads_debug(bytes, *command, bound: 16, context: true)
    compiler = ENV.fetch('ERX_CLANG', '')
    skip 'the threads need ERX_CLANG and ERX_LLD' if compiler.empty? || ENV.fetch('ERX_LLD', '').empty?

    Dir.mktmpdir('debug-test-threads') do |root|
      bundle = Erx::DebugBundle.directory(root: root, build_id: BUILD)
      FileUtils.mkdir_p(bundle)
      source = File.join(root, 'kernel.cpp')
      File.write(source, "struct Kobject_dbg { static unsigned long _kobjects[2]; };\nunsigned long Kobject_dbg::_kobjects[2] = {1, 1};\n")
      assert system(compiler, '--target=aarch64-none-elf', '-c', source, '-o', "#{source}.o")
      assert system(ENV.fetch('ERX_LLD'), "--section-start=.data=0x#{LIST.to_s(16)}", "#{source}.o", '-o',
                    File.join(bundle, Erx::DebugBundle::KERNEL), err: File::NULL)
      File.write(File.join(bundle, Erx::DebugWalkers::RESOLVED), WALKERS.sub('BOUND', bound.to_s).then { |text| context ? text : text.sub(/^context .*\n/, '') })
      debug(bytes, *command, root: root)
    end
  end

  def thread_line(id, address, where, state, pc) = format('thread %d 0x%016x %s state %s wait unsupported pc 0x%016x', id, address, where, state, pc)

  RUNNING_LINE = [5, RUNNING, 'running on cpu2', '0x0000000000000001 Thread_ready', RUN_PC].freeze
  SWITCHED_LINE = [6, SWITCHED, 'switched out', '0x0000000000000008 Thread_receive_wait', 0xffff_0000_0008_6000].freeze

  # Seeded faults: the running thread's pc taken from its saved stack;
  # the unrecorded class's line dropped.
  def test_threads_lists_each_thread_where_it_is_after_each_unrecorded_class
    lines, status, err = threads_debug(threads_image, 'threads')
    assert_equal 0, status, err
    assert_equal ['threads: App_cpu_thread not recorded: its threads are not listed', thread_line(*RUNNING_LINE), thread_line(*SWITCHED_LINE),
                  thread_line(7, FRESH, 'switched out', '0x0000000000000001 Thread_ready', 0xffff_0000_0008_7000)], lines
    cpus, = threads_debug(threads_image, 'cpus')
    assert_equal ['cpu 1 waiting pc 0x0000000000001200 sp 0x0000000000001100 thread 0xffff000081010000 lock 0x0000000000dead00',
                  format('cpu 2 leader pc 0x%016x sp 0x%016x thread 5 0x%016x', RUN_PC, RUNNING + 0xe00, RUNNING)], cpus.grep(/\Acpu [12] /)
  end

  def test_thread_gives_a_running_threads_registers_and_a_switched_out_ones_line
    running, status, err = threads_debug(threads_image, 'thread', '5')
    assert_equal 0, status, err
    assert_equal [thread_line(*RUNNING_LINE), 'registers of cpu 2:'], running.first(2)
    assert_equal [format('gpr29 0x%016x', RUNNING + 0xf00), format('pc 0x%016x', RUN_PC)], running.values_at(31, 34)
    assert_equal [thread_line(*SWITCHED_LINE)], threads_debug(threads_image, 'thread', '6').first
    _, status, err = threads_debug(threads_image, 'thread', '9')
    assert_equal 1, status
    assert_match(/thread: no thread the walk listed has ID 9\Z/, err)
  end

  # Under a record without frames, bt of the leader walks its stack.
  # Seeded fault: a CPU stopped in user mode walked as if in the kernel.
  def test_bt_walks_a_cpus_stack_or_a_threads_saved_one_and_refuses_user_mode
    bare = threads_image(record: leader_record([]))
    walked = [RUN_PC, 0xffff_0000_0008_5100, 0xffff_0000_0008_5200].each_with_index.map { |pc, index| format('#%d 0x%016x', index, pc) }
    [%w[bt], %w[bt 2], %w[bt thread 5]].each { |command| assert_equal walked, threads_debug(bare, *command).first, command.join(' ') }
    assert_equal ['#0 0xffff000000086000', '#1 0xffff000000086100'], threads_debug(threads_image, 'bt', 'thread', '6').first
    assert_equal ['#0 0xffff000000087000'], threads_debug(threads_image, 'bt', 'thread', '7').first
    _, status, err = threads_debug(threads_image, 'bt', '1')
    assert_equal 1, status
    assert_match(/bt: cpu1: stopped in user mode: its stack is in a user space the image does not describe\Z/, err)
  end

  # Seeded fault: the record's frames read past its zero return address.
  def test_bt_of_the_leader_gives_the_records_frames_to_the_first_zero
    image = threads_image(record: leader_record([LEADER_PC, 0, 0xffff_0000_0008_0100]))
    [%w[bt], %w[bt 2], %w[bt 0x2], %w[bt thread 5]].each do |command|
      assert_equal [format('#0 0x%016x', LEADER_PC)], threads_debug(image, *command).first, command.join(' ')
    end
  end

  # Without stop slots no thread is known to run: each is `unknown` with
  # its pc, and a saved context, perhaps stale, is not walked.
  def test_threads_of_a_machine_that_did_not_stop_itself_are_placed_nowhere
    lines, status, err = threads_debug(threads_image(stop: 0), 'threads')
    assert_equal 0, status, err
    assert_equal ['thread 5 0xffff000040009000 unknown state 0x0000000000000001 Thread_ready wait unsupported pc unknown',
                  'thread 6 0xffff00004000a000 unknown state 0x0000000000000008 Thread_receive_wait wait unsupported pc unknown'], lines[1, 2]
    _, status, err = threads_debug(threads_image(stop: 0), 'bt', 'thread', '6')
    assert_equal 1, status
    assert_match(/bt thread: the machine did not stop itself: where its threads run is unknown/, err)
  end

  # A saved stack outside the kernel's space: the line's pc is unknown and
  # the backtrace is x's line for the address; a walk with no context line
  # is refused.
  def test_what_cannot_be_read_is_unknown_and_a_walk_without_a_context_is_refused
    image = threads_image(words: { SWITCHED + 72 => 0xffff_0000_4100_0000 })
    lines, = threads_debug(image, 'threads')
    assert_equal 'thread 6 0xffff00004000a000 switched out state 0x0000000000000008 Thread_receive_wait wait unsupported pc unknown', lines[2]
    assert_equal ['0xffff000041000000  outside the stack'], threads_debug(image, 'bt', 'thread', '6').first
    _, status, err = threads_debug(threads_image, 'threads', context: false)
    assert_equal 1, status
    assert_match(/the walk of kind thread has no context line: no thread has a saved stack to show/, err)
  end

  # The walk's end after the rows it kept: a link back to a row read, a
  # list past its bound, a link out of the kernel's space.
  def test_a_walk_that_does_not_reach_its_sentinel_says_where_it_ended
    cyclic, = threads_debug(threads_image(words: { node(FRESH) => node(RUNNING) }), 'threads')
    assert_equal format('cyclic: 0x%016x', node(RUNNING)), cyclic.last
    truncated, = threads_debug(threads_image, 'threads', bound: 2)
    assert_equal [thread_line(*RUNNING_LINE), format('truncated: 0x%016x', node(SWITCHED))], truncated.drop(1)
    broken = threads_image(words: { node(RUNNING) => 0xffff_0000_4100_0008 })
    cut, = threads_debug(broken, 'threads')
    assert_equal [thread_line(*RUNNING_LINE), '0xffff000041000000  not mapped'], cut.drop(1)
    _, status, err = threads_debug(broken, 'bt', 'thread', '6')
    assert_equal 1, status
    assert_match(/no thread the walk listed has ID 6; the walk ended cut at 0xffff000041000000\Z/, err)
  end

  def test_threads_without_the_kernels_walker_words_are_refused
    _, status, err = threads_debug(threads_image(walkers: 0), 'threads')
    assert_equal 1, status
    assert_match(/the kernel's threads need its walker words, and the anchor names none/, err)
    cpus, status, = threads_debug(threads_image(walkers: 0), 'cpus')
    assert_equal 0, status
    assert_includes cpus, format('cpu 2 leader pc 0x%016x sp 0x%016x thread 0x%016x', RUN_PC, RUNNING + 0xe00, RUNNING)
  end

  def test_the_fuzz_targets_run_their_seeds
    FUZZ.seeds.each { |seed| FUZZ.exercise(seed) }
    ANCHOR.seeds.each { |seed| ANCHOR.exercise(*seed) }
  end
end
