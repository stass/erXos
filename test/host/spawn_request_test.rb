# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'

# A spawn's request and answer (liberx/program/spawn_request.c) through
# test/fixtures/spawn_request_driver.c, under the address and undefined sanitizers: a
# planned spawn's {spawn, Path, Start} passes the protocol's generated check of a request
# frame and reads back as planned; argv of ARG_MAX bytes as the planner counts them, a string's
# bytes, NUL and pointer, is sized without a buffer and fits a frame, and one string more is
# E2BIG; the addopens are made in order
# against the working directory of their moment, one a later action replaced let go of at
# once, and an open that fails lets go of every open before it; the reply's {ok, Pid} is
# the child's pid and {error, Errno} the errno (docs/design-programs.md, "Starting a
# program"). Each seeded fault must fail its case.
class SpawnRequestTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  REQUEST = 'liberx/program/spawn_request.c'
  PLAN_H = 'liberx/program/spawn_plan.h'
  SOURCES = [REQUEST, 'liberx/program/spawn_plan.c', 'liberx/erx_lane.c', 'liberx/erx_profile.c',
             'liberx/erx_etf.c', 'kernel/crypto/blake3/blake3.c', 'kernel/crypto/blake3/blake3_portable.c',
             'build/gen/liberx/generated/prog_profile.c', 'build/gen/liberx/generated/abi_reader.c',
             'test/fixtures/spawn_request_driver.c'].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g', '-pthread',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  CASES = %w[encode bound opens undo answer core].freeze
  ABORTED = Signal.list.fetch('ABRT')

  # A seeded fault, the case that catches it, and the edit that plants it.
  MUTANTS = {
    'a pipe end is named by its pipe alone' =>
      [REQUEST, 'encode', "\terx_etf_put_tuple(w, 2);\n\terx_etf_put_integer(w, end->pipe);\n\terx_etf_put_integer(w, end->end);\n",
       "\terx_etf_put_integer(w, end->pipe);\n"],
    'signals go out by number, not by name' =>
      [REQUEST, 'encode', "\tqsort(names, count, sizeof(names[0]), name_order);\n",
       "\tqsort(names, 0, sizeof(names[0]), name_order);\n"],
    'a string counts no pointer against ARG_MAX' =>
      [PLAN_H, 'bound', '((len) + 1 + sizeof(char *))', '((len) + 1)'],
    'the sizing writes past nothing but counts short' =>
      ['liberx/erx_etf.c', 'bound', "\tw->len += n;\n\treturn (p);", "\tw->len += w->buf == NULL ? 0 : n;\n\treturn (p);"],
    'an open no descriptor names is kept' =>
      [REQUEST, 'opens', "\t\twalk->opener->close(walk->opener->arg, open);\n\t\treturn (0);\n", "\t\treturn (0);\n"],
    'a failed open leaves the opens before it' =>
      [REQUEST, 'undo', "!= 0)\n\t\terx_spawn_opens_close(opener, opens);\n", "!= 0)\n\t\t(void)opener;\n"],
    'a core open goes as its row alone' =>
      [REQUEST, 'core', "\t\terx_etf_put_integer(w, (int64_t)(file->open >> 32));\n", "\t\terx_etf_put_integer(w, 1);\n"],
    'an error reply reads as a spawn' =>
      [REQUEST, 'answer', "\t\treturn (reply->u.error.errnum);\n", "\t\treturn (0);\n"]
  }.freeze

  def test_cases
    with_driver({}) do |driver|
      CASES.each do |name|
        output, status = run_driver(driver, name)
        assert status.success?, "#{name}: #{output}"
        assert_equal "ok #{name}\n", output
      end
    end
  end

  def test_seeded_faults_are_caught
    MUTANTS.each do |name, (file, kase, original, replacement)|
      source = File.read(File.join(ROOT, file))
      assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
      with_driver({ file => source.sub(original, replacement) }) do |driver|
        output, status = run_driver(driver, kase)
        assert_equal ABORTED, status.termsig, "seeded fault not caught by #{kase}: #{name}\n#{output}"
      end
    end
  end

  private

  # Builds the driver from SOURCES, each file named in replaced taking the text it maps to;
  # a replaced header is found first through the directory that holds it.
  def with_driver(replaced)
    Dir.mktmpdir('erx-spawn-request-') do |directory|
      replaced.each do |file, text|
        path = file.end_with?('.h') ? File.join(directory, file) : File.join(directory, File.basename(file))
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, text)
      end
      sources = SOURCES.map { |source| replaced.key?(source) ? File.join(directory, File.basename(source)) : File.join(ROOT, source) }
      binary = File.join(directory, 'driver')
      includes = ['-I', directory, '-I', ROOT, '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'build/gen/include'),
                  '-I', File.join(ROOT, 'kernel/crypto')]
      output, status = Open3.capture2e(COMPILER, *FLAGS, *includes, *sources, '-o', binary, stdin_data: '')
      assert status.success?, "compiling the driver failed:\n#{output}"
      yield binary
    end
  end

  def run_driver(driver, *arguments)
    Open3.capture2e({ 'ASAN_OPTIONS' => 'detect_leaks=0' }, 'gtimeout', '-k', '10', '300', driver, *arguments,
                    stdin_data: '')
  end
end
