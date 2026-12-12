# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

# erx-gate: sanitizers

# The system-call fuzz campaign's generator (docs/design-fiasco.md, "The system-call fuzz
# campaign"): test/fixtures/sysfuzz_gen_driver.c runs each mode, and each planted fault
# below must make its mode name what it broke, so a generator that names a reserved slot,
# leaves a surface, an operation, a slot, a tag count or a register to chance, or cannot
# regenerate a call alone, fails here before any QEMU run.
class SysfuzzGenTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  GEN = 'test/guest/syscall_fuzz/gen.c'
  DRIVER = 'test/fixtures/sysfuzz_gen_driver.c'
  MODES = %w[draws replay limits reach].freeze

  # A fault planted in a copy of gen.c: the text it replaces, the mode that must catch it
  # and what that mode must say.
  Fault = Data.define(:original, :replacement, :mode, :diagnostic)

  FAULTS = {
    'a surface never drawn' => Fault.new(original: 'below(&state, ERX_SYSFUZZ_SURFACES)',
                                         replacement: 'below(&state, ERX_SYSFUZZ_SURFACES - 1)',
                                         mode: 'draws', diagnostic: 'an operation of surface self never drawn'),
    'the last operation never drawn' => Fault.new(original: 'below(&state, surface->ops)',
                                                  replacement: 'below(&state, surface->ops - 1 + (surface->ops == 1))',
                                                  mode: 'draws', diagnostic: 'an operation of surface any never drawn'),
    'the timeout always the first' => Fault.new(original: 'below(&state, limits->timeouts)', replacement: '0 * limits->timeouts',
                                                mode: 'draws', diagnostic: 'a timeout never drawn'),
    'only the first range drawn' => Fault.new(original: "for (size_t i = 0; i < surface->range_count; i++) {\n\t\tunreserved",
                                              replacement: "for (size_t i = 0; i < 1 && i < surface->range_count; i++) {\n\t\tunreserved",
                                              mode: 'draws', diagnostic: 'an empty slot never drawn'),
    'the word count held below its maximum' => Fault.new(original: 'below(&state, (uint64_t)limits->words_max + 1)',
                                                         replacement: 'below(&state, (uint64_t)limits->words_max)',
                                                         mode: 'draws', diagnostic: 'never drawn on the gate'),
    'the last register never written' => Fault.new(original: 'i < ERX_SYSFUZZ_MRS; i++)', replacement: 'i < ERX_SYSFUZZ_MRS - 1; i++)',
                                                   mode: 'draws', diagnostic: 'a register left unwritten'),
    'no edge values' => Fault.new(original: "\tcase 1:\n\t\treturn (edges", replacement: "\tcase 1:\n\t\treturn (1 + edges",
                                  mode: 'draws', diagnostic: 'never took an edge'),
    'the last reserved slot drawn' => Fault.new(original: 'hole_end = hole + reserved.count;',
                                                replacement: 'hole_end = hole + reserved.count - 1;',
                                                mode: 'draws', diagnostic: 'a call named a reserved slot'),
    'the stream ignores the index' => Fault.new(original: 'mix(thread + GOLDEN)) ^ index)', replacement: 'mix(thread + GOLDEN)) ^ (index & 0))',
                                                mode: 'replay', diagnostic: 'the stream ignores the index'),
    'limits without a timeout accepted' => Fault.new(original: 'limits->timeouts != 0 &&', replacement: '',
                                                     mode: 'limits', diagnostic: 'limits without a timeout passed'),
    'limits without a label accepted' => Fault.new(original: '&& limits->labels != 0', replacement: '',
                                                   mode: 'limits', diagnostic: 'limits without a label passed'),
    'the known label always the first' => Fault.new(original: 'below(&state, limits->labels)', replacement: '0 * limits->labels',
                                                    mode: 'draws', diagnostic: 'a known label, or any label, never drawn'),
    'the tag flags always clear' => Fault.new(original: 'below(&state, ERX_SYSFUZZ_TAG_FLAGS)', replacement: '0',
                                              mode: 'draws', diagnostic: "a value of the tag's flags never drawn"),
    'the verdict skips a surface' => Fault.new(original: 's < ERX_SYSFUZZ_SURFACES; s++)', replacement: 's + 1 < ERX_SYSFUZZ_SURFACES; s++)',
                                               mode: 'reach', diagnostic: 'an unreached operation 0 of surface self passed'),
    'reach counts surfaces, not operations' => Fault.new(original: 'reach->count[call->surface][call->op]++',
                                                         replacement: 'reach->count[call->surface][0]++',
                                                         mode: 'reach', diagnostic: 'a run that reached every operation failed')
  }.freeze

  def setup
    @directory = Dir.mktmpdir('erx-sysfuzz-gen-')
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    @sanitizer_flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer', '-fno-sanitize-recover=all']
  end

  def teardown = FileUtils.remove_entry(@directory)

  def compiler = ENV.fetch('ERX_CLANG', 'clang')

  def build(gen: File.join(ROOT, GEN), name: 'gen')
    output = File.join(@directory, name.tr(' ,', '--'))
    log, status = Open3.capture2e(compiler, '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
                                  *@sanitizer_flags, '-I', ROOT, gen, File.join(ROOT, DRIVER), '-o', output, stdin_data: '')
    assert status.success?, log
    output
  end

  def run_driver(driver, mode) = Open3.capture2e(driver, mode, stdin_data: '')

  def test_every_mode_passes
    driver = build
    MODES.each do |mode|
      output, status = run_driver(driver, mode)
      assert status.success?, "#{mode}: #{output}"
    end
  end

  def test_each_planted_fault_is_caught
    source = File.read(File.join(ROOT, GEN))
    FAULTS.each do |name, fault|
      assert_equal 1, source.scan(fault.original).length, "fault #{name}: its text is not in #{GEN} exactly once"
      planted = File.join(@directory, "#{name.tr(' ,', '--')}.c")
      File.write(planted, source.sub(fault.original, fault.replacement))
      output, status = run_driver(build(gen: planted, name: name), fault.mode)
      refute status.success?, "fault #{name}: #{fault.mode} passed"
      assert_includes output, fault.diagnostic, "fault #{name}"
    end
  end
end
