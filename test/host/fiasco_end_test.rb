# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/generated_tree'
require_relative '../../tools/lib/erx/crash_frame'

# How each end of the machine ends it, on the host (docs/design-fiasco.md, "The end
# path"): the driver holds every cause to its end, and each seed below must make it
# name the end it broke. liberx/backend/fiasco/end_how.c is the core.
class FiascoEndTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORE = 'liberx/backend/fiasco/end_how.c'
  DRIVER = 'test/fixtures/fiasco_end_driver.c'
  # Each seed moves one cause's case label to another cause's group: name => [the cause,
  # the cause whose group it joins, the driver's diagnostic]. The first four make an end nobody
  # ordered power off; the last two make a requested power-off, or a release's refusal of a
  # short seed, reset.
  MUTANTS = {
    'a missed pet powers off' => ['PET', 'ASKED_OFF', 'a missed pet ends off, not reset'],
    'a root fault powers off' => ['FAULT', 'ASKED_OFF', 'a root fault ends off, not reset'],
    'the root stop powers off' => ['STOP', 'ASKED_OFF', "the root's stop ends off, not reset"],
    'a refusal powers off' => ['REFUSED', 'ASKED_OFF', 'a refusal ends off, not reset'],
    'a requested power-off resets' => ['ASKED_OFF', 'PET', 'a requested power-off ends reset, not off'],
    'a short seed resets' => ['UNSEEDED', 'PET', "a release's short seed ends reset, not off"]
  }.freeze

  def self.label(cause) = "\tcase ERX_FIASCO_END_#{cause}:\n"

  def setup
    @directory = Dir.mktmpdir('erx-fiasco-end-')
  end

  def teardown = FileUtils.remove_entry(@directory)

  def build(core, name:)
    output = File.join(@directory, name.tr(' ', '-'))
    log, status = Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
                                  *Erx::Generated.include_flags(root: ROOT),
                                  '-I', File.join(ROOT, 'include'), '-I', ROOT, core, File.join(ROOT, DRIVER), '-o', output,
                                  stdin_data: '')
    assert status.success?, log
    output
  end

  def test_each_cause_ends_the_machine_as_the_design_says
    log, status = Open3.capture2e(build(File.join(ROOT, CORE), name: 'end'), stdin_data: '')
    assert status.success?, log
    assert_equal "end: 10 cases\n", log
  end

  # The end path's invariant (docs/design-fiasco.md, "The end path"): on a trial boot no end
  # nobody ordered turns the machine off, so a trial that fails falls back to the committed
  # slot. The seeded fault ends a trial's short seed off.
  def test_no_end_nobody_ordered_turns_a_trial_off
    seeded = mutant('boot_value == ERX_BOOT_VALUE_TRIAL && cause', 'boot_value == ERX_BOOT_VALUE_NORMAL && cause',
                    source: File.join(ROOT, CORE))
    log, status = Open3.capture2e(build(seeded, name: 'trial off'), stdin_data: '')
    refute status.success?, log
    assert_includes log, "a release's short seed on a trial boot ends off, not reset"
    assert_includes log, "cause #{Integer(File.read(File.join(ROOT, 'liberx/backend/fiasco/end_how.h')).scan(/^\tERX_FIASCO_END_\w+/).size)} on a trial boot ends off"
  end

  # The end path ends by the boot value of the handoff the root read (root_handoff.c), so a
  # musl or bench root's trial boot resets as the product root's does. The seeded fault
  # records an unknown value instead.
  def test_the_end_reads_the_handoffs_boot_value
    assert_equal "the end's boot value: trial", record_lines(File.join(ROOT, RECORD_CORE)).last
    seeded = mutant('erx_fiasco_end_boot(handoff->development, handoff->boot.value)',
                    'erx_fiasco_end_boot(handoff->development, ERX_BOOT_VALUE_UNKNOWN)', source: File.join(ROOT, HANDOFF))
    assert_equal "the end's boot value: other",
                 record_lines(File.join(ROOT, RECORD_CORE), sources: [seeded, *(RECORD_SOURCES - [HANDOFF])]).last
  end

  # The core with the cause's label moved to the group of joins' label.
  def self.seeded(source, cause:, joins:)
    moved, kept = [cause, joins].map { |of| label(of) }
    raise "the core has no #{moved.strip} or #{kept.strip}" unless source.include?(moved) && source.include?(kept)

    source.sub(moved, '').sub(kept) { kept + moved }
  end

  MUTANTS.each do |name, (cause, joins, diagnostic)|
    define_method("test_mutant_#{name.tr(' -', '__')}") do
      seeded = File.join(@directory, "#{name.tr(' ', '-')}.c")
      File.write(seeded, FiascoEndTest.seeded(File.read(File.join(ROOT, CORE)), cause: cause, joins: joins))
      log, status = Open3.capture2e(build(seeded, name: "#{name} driver"), stdin_data: '')
      refute status.success?, "#{name}: the driver passed: #{log}"
      assert_includes log, diagnostic
    end
  end

  # The root's crash records (liberx/backend/fiasco/end_record.c): the boot image decides
  # the form, whatever the input names. Only a development image's root writes the full
  # form and the kernel's trace tail; a release image's, or one whose handoff the root has
  # not read, writes the brief form with nothing else (docs/design-debugger.md, "The
  # record's trace tail", "Who sees it").
  RECORD_CORE = 'liberx/backend/fiasco/end_record.c'
  RECORD_DRIVER = 'test/fixtures/fiasco_end_record_driver.c'
  HANDOFF = 'liberx/backend/fiasco/root_handoff.c'
  RECORD_SOURCES = %W[#{HANDOFF} kernel/core/boot_args.c kernel/core/watchdog.c kernel/core/crash.c
                      kernel/core/log.c kernel/core/trace_ring.c test/fixtures/l4_stub/sigma0_stub.c].freeze
  # Stand-ins for Fiasco's headers and sigma0, for the handoff code's one sigma0 call.
  L4_STUB = 'test/fixtures/l4_stub'

  def build_record_driver(core, sources:)
    output = File.join(@directory, 'end-record')
    log, status = Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
                                  '-I', File.join(ROOT, L4_STUB), *Erx::Generated.include_flags(root: ROOT),
                                  '-I', File.join(ROOT, 'include'), '-I', ROOT,
                                  core, *sources.map { |file| File.expand_path(file, ROOT) }, File.join(ROOT, RECORD_DRIVER),
                                  '-o', output, stdin_data: '')
    assert status.success?, log
    output
  end

  def record_lines(core, sources: RECORD_SOURCES)
    log, status = Open3.capture2e(build_record_driver(core, sources: sources), stdin_data: '')
    assert status.success?, log
    log.lines(chomp: true)
  end

  def test_only_a_development_image_writes_the_full_form_and_the_trace_tail
    brief = Erx::CrashFrame::BRIEF_SIZE
    lines = record_lines(File.join(ROOT, RECORD_CORE))
    none = Erx::CrashFrame::TRACE_NONE
    assert_equal ["before the handoff: brief #{brief} trace 0 flags #{none}", "a release image: brief #{brief} trace 0 flags #{none}"],
                 lines.first(2)
    assert_match(/\Aa development image: full \d+ trace 12 flags 0\z/, lines.fetch(2))
    assert_match(/\Aa task's fault: full \d+ trace 0 flags 0\z/, lines.fetch(3))
    assert_equal "a release image with erx.trace=1: brief #{brief} trace 0 flags 0", lines.fetch(5)
    assert_equal 8, lines.size
  end

  # A root reads its handoff through erx_fiasco_root_handoff, the product root, the musl
  # test root and the native bench root alike, so the image's form is decided there: a
  # development root that serves nothing still writes the full form and the trace tail. The
  # seeded fault takes the form's decision out of the handoff, and that root writes brief.
  def test_a_root_that_only_reads_its_handoff_writes_the_images_form
    assert_match(/\Aa root that only reads its handoff: full \d+ trace 12 flags 0\z/,
                 record_lines(File.join(ROOT, RECORD_CORE)).fetch(6))
    seeded = mutant("\t\terx_fiasco_end_boot(handoff->development, handoff->boot.value);\n", '', source: File.join(ROOT, HANDOFF))
    assert_match(/\Aa root that only reads its handoff: brief \d+ trace 0 flags 0\z/,
                 record_lines(File.join(ROOT, RECORD_CORE), sources: [seeded, *(RECORD_SOURCES - [HANDOFF])]).fetch(6),
                 'the seeded fault, no form from the handoff, survived')
  end

  # The root decides from its handoff's line whether the kernel's rings record, as the kernel
  # does, as it reads its handoff (liberx/backend/fiasco/root_handoff.c); the decision reaches
  # every record as the header's trace_none bit, and the record then carries no tail. Each
  # seeded fault, the root dropping the bit, ignoring the decision or claiming the rings
  # recorded before it decided, fails here.
  def test_a_boot_whose_rings_did_not_record_says_so_in_the_roots_record
    none = Erx::CrashFrame::TRACE_NONE
    assert_match(/\Arings that did not record: full \d+ trace 0 flags #{none}\z/,
                 record_lines(File.join(ROOT, RECORD_CORE)).fetch(4))
    {
      'input.trace_none = atomic_load_explicit(&end_trace_none, memory_order_acquire);' =>
        ['input.trace_none = false;', 4],
      'atomic_store_explicit(&end_trace_none, !on, memory_order_release);' =>
        ['(void)on; atomic_store_explicit(&end_trace_none, false, memory_order_release);', 1],
      'static atomic_bool end_trace_none = true;' => ['static atomic_bool end_trace_none = false;', 0]
    }.each do |from, (to, line)|
      assert_match(/ flags 0\z/, record_lines(mutant(from, to)).fetch(line), "the seeded fault #{to} survived")
    end
  end

  def mutant(from, to, source: File.join(ROOT, RECORD_CORE))
    text = File.read(source)
    assert_equal 1, text.scan(from).size
    File.join(@directory, "#{File.basename(source, '.c')}_mutant_#{text.index(from)}.c").tap { |path| File.write(path, text.sub(from, to)) }
  end
end
