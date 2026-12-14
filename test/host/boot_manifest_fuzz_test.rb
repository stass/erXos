# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/pack_fuzz'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'

# The boot manifest fuzz target (tools/fuzz/boot_manifest_fuzz.c), built with the
# gate's own command, passes over its generated seeds: every manifest the reader
# accepts goes on into a boot page built from the system share as an entry takes it,
# through erx_grant_effective, so the page's rate never divides by a period the
# manifest did not give in range.
class BootManifestFuzzTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')

  def test_the_seeds_pass
    target = Erx::PackFuzz.targets.find { |candidate| candidate.kind == 'boot_manifest' }
    refute_nil target, 'boot_manifest fuzz target is not declared'
    Dir.mktmpdir('erx-boot-manifest-fuzz-') do |directory|
      corpus = File.join(directory, 'corpus')
      Dir.mkdir(corpus)
      target.seeds.each { |name, bytes| File.binwrite(File.join(corpus, name), bytes) }
      program = File.join(directory, 'fuzz')
      output, status = Open3.capture2e(*Erx::PackFuzz.compile_command(target, root: ROOT, compiler: COMPILER,
                                                                             program: program), stdin_data: '')
      assert status.success?, output
      output, status = Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), program, '-runs=0',
                                       corpus, stdin_data: '', chdir: directory)
      assert status.success?, output
    end
  end
end
