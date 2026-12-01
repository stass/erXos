# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/generated_tree'

# erx-gate: sanitizers

# Where a thread runs (docs/design-runtime.md, "CPUs and threads", "Seats"), on the
# host: the driver holds kernel/core/seat.c to every seat of a four-CPU machine, and
# each seed below must make it name what it broke.
class SeatTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORE = 'kernel/core/seat.c'
  DRIVER = 'test/fixtures/seat_driver.c'

  # name => [original, replacement, the driver's diagnostic].
  MUTANTS = {
    # Without the modulo a slot past the run's length lands off the run: the dirty CPU
    # scheduler of a one-CPU run, slot 1, sits on the set's next CPU.
    'the modulo dropped' => [': slot % run->length);', ': slot);', 'not the seat'],
    # Every thread on CPU 0, as every thread ran before the root placed any.
    'every seat on CPU 0' => ["\t\treturn (cpu);\n", "\t\treturn (0);\n", 'outside allowed'],
    'the run not rounded up' => [' + (capacity_mcpu % MCPU_PER_CPU != 0)', '', 'the run']
  }.freeze

  def setup
    @directory = Dir.mktmpdir('erx-seat-')
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    @sanitizer_flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer', '-fno-sanitize-recover=all']
  end

  def teardown = FileUtils.remove_entry(@directory)

  def build(core, name:, flags: @sanitizer_flags)
    output = File.join(@directory, name.tr(' ', '-'))
    log, status = Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
                                  *flags, *Erx::Generated.include_flags(root: ROOT), '-I', File.join(ROOT, 'include'),
                                  core, File.join(ROOT, DRIVER), '-o', output, stdin_data: '')
    assert status.success?, log
    output
  end

  def test_every_seat_of_a_four_cpu_machine
    log, status = Open3.capture2e(build(File.join(ROOT, CORE), name: 'seat'), stdin_data: '')
    assert status.success?, log
    assert_match(/\Aseat: [1-9]\d* cases/, log)
  end

  MUTANTS.each do |name, (original, replacement, diagnostic)|
    define_method("test_mutant_#{name.tr(' ', '_')}") do
      source = File.read(File.join(ROOT, CORE))
      assert_includes source, original
      seeded = File.join(@directory, "#{name.tr(' ', '-')}.c")
      File.write(seeded, source.sub(original) { replacement })
      log, status = Open3.capture2e(build(seeded, name: "#{name} driver", flags: %w[-Wno-unused-parameter]), stdin_data: '')
      refute status.success?, "#{name}: the driver passed: #{log}"
      assert_includes log, diagnostic
    end
  end
end
