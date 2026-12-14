# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/pack_fuzz'
require_relative '../../tools/lib/erx/sanitizer_environment'
require_relative '../fixtures/generated_tree'

# The crypto_sae fuzz target (tools/fuzz/crypto_sae_fuzz.c), built with the gate's own
# command: a short run from its seeds is clean, and each seeded fault of sae.c fails it
# on the seeds alone: the size check on a point removed, so an empty point's first byte
# is read, and the range check on a scalar cut to a loose upper bound, so a peer scalar of 0
# is taken.
class CryptoSaeFuzzTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SAE = File.join(ROOT, 'otp/lib/crypto/c_src/sae.c')
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  Seed = Data.define(:fault, :anchor, :replacement, :failure)
  SEEDS = [
    Seed.new(fault: "the size check on the peer's element removed",
             anchor: " ||\n\t    peer_scalar.size != SAE_SCALAR_BYTES || peer_element.size != SAE_POINT_BYTES)",
             replacement: " ||\n\t    peer_scalar.size != SAE_SCALAR_BYTES)", failure: /ERROR: AddressSanitizer/),
    Seed.new(fault: 'the range check on a scalar losing its floor', anchor: ' & ~sae_less_mask(out, &floor)',
             replacement: ' & ~(sae_less_mask(out, &floor) & 0)', failure: /deadly signal/)
  ].freeze

  def setup
    @target = Erx::PackFuzz.targets.find { |target| target.kind == 'crypto_sae' } or flunk('no crypto_sae target')
  end

  def test_a_short_run_from_the_seeds_is_clean
    Dir.mktmpdir('erx-crypto-sae-fuzz') do |directory|
      output, status = fuzz(directory, SAE, runs: 20_000)
      assert status.success?, output
    end
  end

  def test_each_seeded_fault_fails_on_the_seeds
    pristine = File.read(SAE)
    SEEDS.each do |seed|
      assert_equal 1, pristine.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      Dir.mktmpdir('erx-crypto-sae-fuzz') do |directory|
        seeded = File.join(directory, 'sae.c')
        File.write(seeded, pristine.sub(seed.anchor) { seed.replacement })
        output, status = fuzz(directory, seeded, runs: 0)
        refute status.success?, "#{seed.fault} passed:\n#{output}"
        assert_match seed.failure, output, seed.fault
      end
    end
  end

  private

  # Builds the fuzz program with sae standing in for the target's sae.c and runs it
  # over the seeds, then for runs more inputs; the output and status.
  def fuzz(directory, sae, runs:)
    corpus = File.join(directory, 'corpus')
    FileUtils.mkdir_p(corpus)
    @target.seeds.each { |name, bytes| File.binwrite(File.join(corpus, name), bytes) }
    program = File.join(directory, 'fuzz')
    runner = Erx::Runner.new(owner_root: directory, log_dir: File.join(directory, 'logs'))
    objects = Erx::PackFuzz.p256_objects(@target, root: ROOT, compiler: COMPILER, program: program, runner: runner)
    command = Erx::PackFuzz.compile_command(@target, root: ROOT, compiler: COMPILER, program: program, objects: objects)
    assert_includes command, SAE, 'the gate no longer builds the sae.c this test substitutes'
    output, status = Open3.capture2e(*command.map { |argument| argument == SAE ? sae : argument }, stdin_data: '')
    assert status.success?, output
    Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), program, "-runs=#{runs}", '-max_len=1024',
                    corpus, stdin_data: '', chdir: directory)
  end
end
