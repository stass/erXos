# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative '../../tools/lib/erx/board_record'
require_relative '../../tools/lib/erx/wire_bench'

# The wire rows' refusals (docs/design-bench.md, "Refusals and error results"): `bench
# wire` off the board, and on it without wrk on the Mac's path, before anything is built;
# and the wrk the walk finds, named by its SHA-256.
class WireBenchTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_wrk_is_found_on_the_path_with_its_sha256_and_refused_when_absent
    Dir.mktmpdir('erx-wrk') do |directory|
      empty = File.join(directory, 'empty').tap { |path| Dir.mkdir(path) }
      error = assert_raises(Erx::Error) { Erx::WireBench.wrk("#{empty}#{File::PATH_SEPARATOR}") }
      assert_equal "bench: #{Erx::WireBench::NO_WRK}", error.message
      wrk = File.join(directory, 'wrk').tap { |path| File.write(path, "#!/bin/sh\n") }
      assert_raises(Erx::Error) { Erx::WireBench.wrk(directory) }
      File.chmod(0o755, wrk)
      assert_equal Erx::WireBench::Wrk.new(path: File.realpath(wrk), sha256: Digest::SHA256.file(wrk).hexdigest),
                   Erx::WireBench.wrk([empty, directory].join(File::PATH_SEPARATOR))
    end
  end

  def test_bench_wire_off_the_board_is_refused
    output, status = erx({}, 'bench', 'wire')
    refute status.success?
    assert_includes output, Erx::WireBench::OFF_BOARD
  end

  def test_bench_wire_on_the_board_without_wrk_is_refused_before_anything_is_built
    Dir.mktmpdir('erx-no-wrk') do |directory|
      output, status = erx({ 'PATH' => directory }, 'bench', 'wire', '--env', Erx::BoardRecord::ERXOS, '--console', '/dev/null',
                           '--ssh', '192.0.2.1', '--key', File.join(directory, 'key.pem'))
      refute status.success?
      assert_includes output, Erx::WireBench::NO_WRK
    end
  end

  private

  def erx(env, *arguments) = Open3.capture2e(env, RbConfig.ruby, File.join(ROOT, 'tools/erx'), *arguments, stdin_data: '')
end
