# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/sanitizer_environment'
require_relative '../fixtures/generated_tree'

# erx-gate: sanitizers

# The fault gates' core on the host: the driver test/fixtures/gate_driver.c runs it
# exhaustively and under real threads, and each seed below must make it name what
# it broke.
class FiascoGateTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORES = %w[liberx/backend/core/gate.c liberx/backend/core/grow_table.c].freeze
  DRIVER = 'test/fixtures/gate_driver.c'

  # name => [original, replacement, mode, the driver's diagnostic]; each edits one place in gate.c.
  MUTANTS = {
    'post triggers nothing' => ["\tgate->tail = entry;\n\treturn (gate);\n", "\tgate->tail = entry;\n\treturn (NULL);\n",
                                'exhaustive', 'lost wake'],
    'bind triggers nothing' => ["return (thread != ERX_BACKEND_GATE_NO_THREAD && gate->head != NULL ? gate : NULL);",
                                'return (NULL);', 'exhaustive', 'lost wake'],
    'take leaves a record without triggering' => ["\t\t\t*again = gate;\n", "\t\t\t(void)gate;\n", 'exhaustive', 'lost wake'],
    'take ignores the binding' => ["gate->thread == thread && gate->head != NULL &&\n\t\t    (oldest",
                                   "gate->head != NULL &&\n\t\t    (oldest", 'exhaustive', 'a take'],
    'take keeps the newest' => ['gate->head->order < oldest->order', 'gate->head->order > oldest->order', 'protocol', 'a take'],
    'close keeps the queue' => ["\twhile (gate->head != NULL)\n\t\tgate_unlink(gate->head);\n", '', 'exhaustive', 'queued'],
    'deletion keeps the binding' => ["\t\tif (gate != NULL && gate->thread == thread)\n\t\t\tgate->thread = ERX_BACKEND_GATE_NO_THREAD;\n",
                                     "\t\t(void)gate;\n\t\t(void)thread;\n", 'exhaustive', 'binding'],
    'notice returned as a delivery' => ["\t\tcase ERX_BACKEND_GATE_GOT_NOTICE:\n",
                                        "\t\tcase ERX_BACKEND_GATE_GOT_NOTICE:\n\t\t\t*got = ERX_BACKEND_GATE_GOT_DELIVERY;\n\t\t\treturn (ERX_OK);\n",
                                        'protocol', 'no record returned'],
    'clock read after an empty take removed' => ["\t\tif (effects->clock_ns(context) >= deadline)\n\t\t\treturn (ERX_ETIMEDOUT);\n", '',
                                                'protocol', 'never ends'],
    'take before every receive' => ["\tfor (;;) {\n\t\tconst erx_backend_gate_got_t", "\tfor (;;) {\n\t\tif (effects->take(context, &status)) {\n\t\t\t*got = ERX_BACKEND_GATE_GOT_NOTICE;\n\t\t\treturn (ERX_OK);\n\t\t}\n\t\tconst erx_backend_gate_got_t",
                                    'protocol', 'counting'],
    'delivery ignores the generation' => ["\tif (atomic_load_explicit(&page[ERX_BACKEND_GATE_GENERATION_BASE + entry], memory_order_relaxed) != generation)\n\t\treturn (ERX_BACKEND_GATE_GOT_NOTHING);\n",
                                          '', 'delivery', 'a gone bind'],
    'a group bind keeps the old generation' => ["\tatomic_store_explicit(&page[ERX_BACKEND_GATE_GENERATION_BASE + entry], generation, memory_order_relaxed);\n",
                                                "\tif (generation != 0)\n\t\tatomic_store_explicit(&page[ERX_BACKEND_GATE_GENERATION_BASE + entry], generation, memory_order_relaxed);\n",
                                                'delivery', 'a gone bind'],
    'a message gate keeps the rights bits' => ["*label = (word & ~ERX_FIASCO_GATE_MARK) >> 2;", "*label = word & ~ERX_FIASCO_GATE_MARK;",
                                           'delivery', 'a message gate'],
    # The core's half of the wait's kind; native_space's gate_calls checks the stub's mapping.
    'a message read as a delivery' => ["\t\treturn (ERX_BACKEND_GATE_GOT_MESSAGE);\n", "\t\treturn (ERX_BACKEND_GATE_GOT_DELIVERY);\n",
                                     'delivery', 'a message gate']
  }.freeze

  def setup
    @directory = Dir.mktmpdir('erx-fiasco-gate-')
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    @sanitizer_flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer', '-fno-sanitize-recover=all']
  end

  def teardown = FileUtils.remove_entry(@directory)

  def compiler = ENV.fetch('ERX_CLANG', 'clang')

  def build(cores, name:, flags: @sanitizer_flags)
    output = File.join(@directory, name.tr(' ', '-'))
    log, status = Open3.capture2e(compiler, '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g', '-pthread',
                                  '-D_DARWIN_C_SOURCE', *flags, *Erx::Generated.include_flags(root: ROOT),
                                  '-I', File.join(ROOT, 'include'), '-I', ROOT, *cores,
                                  File.join(ROOT, DRIVER), '-o', output, stdin_data: '')
    assert status.success?, log
    output
  end

  def real_cores = CORES.map { |core| File.join(ROOT, core) }

  def test_every_mode_agrees
    driver = build(real_cores, name: 'driver')
    %w[exhaustive protocol race delivery].each do |mode|
      log, status = Open3.capture2e(driver, mode, stdin_data: '')
      assert status.success?, "#{mode}: #{log}"
      assert_match(/\A#{mode}: [1-9]/, log)
    end
  end

  def test_wait_and_post_race_under_thread_sanitizer
    driver = build(real_cores, name: 'driver-tsan', flags: %w[-fsanitize=thread -fno-omit-frame-pointer])
    log, status = Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: compiler), driver, 'race', stdin_data: '')
    assert status.success?, log
    assert_match(/\Arace: [1-9]/, log)
  end

  MUTANTS.each do |name, (original, replacement, mode, diagnostic)|
    define_method("test_seed_#{name.tr(' ', '_')}") do
      source = File.read(File.join(ROOT, CORES.first))
      assert_equal 1, source.scan(original).size, 'the seed no longer applies to exactly one place'
      seeded = File.join(@directory, File.basename(CORES.first))
      File.write(seeded, source.sub(original) { replacement })
      driver = build([seeded, File.join(ROOT, CORES.last)], name: "seed-#{name}", flags: [])
      log, status = Open3.capture2e(driver, mode, stdin_data: '')
      refute status.success?, "#{name}: the driver saw nothing: #{log}"
      assert_includes log, diagnostic
    end
  end
end
