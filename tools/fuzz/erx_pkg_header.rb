# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'
require_relative 'package_seeds'

# The fuzz target of erx_pkg_header, the package decoder (test/erlang/erx_pkg_header_fuzz.erl):
# well-formed package files written through the ABI codec (Erx::PackageSeeds), Erlang and
# native, over images of 1, 3 and 129 blocks, and mutations of them, decode without a
# crash, and every file accepted has the shape the decoder promises. Compiled from source
# with every module it calls (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL
# and ERX_ERLC, the oracle's). It runs the decoder as it is, then each seeded fault planted
# at its erx-seed marker, which the target must fail with the failure named for it: that
# shows the mutations reach each check and the properties read what they claim.
module ErxPkgHeaderFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_pkg_header_fuzz'
  # erx_verity_tree is a preloaded module, outside the closure's source index.
  STAND_INS = %w[otp/erts/preloaded/src/erx_verity_tree.erl].freeze
  DEADLINE_SECONDS = '300'
  # Image sizes and the tree each takes: 128 hashes to a block.
  IMAGES = { 1 => 0, 3 => 1, 129 => 3 }.freeze

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'pkg-header-tree-length', fault: "a decoder that takes the header's tree length as written",
                            from: 'check(TreeBlocks =:= WantTree,', to: 'check(is_integer(WantTree),',
                            verdict: 'fuzz failure: tree'),
    Erx::FuzzSeed::Seed.new(name: 'pkg-header-file-length', fault: 'a decoder whose file may run on past the tree',
                            from: 'check(Length =:= End,', to: 'check(Length >= End,', verdict: 'fuzz failure: length'),
    Erx::FuzzSeed::Seed.new(name: 'pkg-header-padding', fault: 'a decoder that skips the padding',
                            from: 'check(Padding =:= <<0:(byte_size(Padding) * 8)>>,', to: 'check(is_binary(Padding),',
                            verdict: 'fuzz failure: padding'),
    Erx::FuzzSeed::Seed.new(name: 'pkg-header-image-boundary',
                            fault: "a decoder that does not bound the image's boundary by the bytes read",
                            from: 'check(ImageOffset =< byte_size(Bytes), {header, short}),', to: '',
                            verdict: 'fuzz failure: crash'),
    Erx::FuzzSeed::Seed.new(name: 'pkg-header-bytes-read',
                            fault: 'a decoder that takes the bytes read for as many as the file has',
                            from: 'check(byte_size(Read) >= Want, {header, short}),', to: '',
                            verdict: 'fuzz failure: crash')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ inputs ok, [1-9]\d* accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_pkg_header decodes its seeds and every mutation cleanly, and each of #{SEEDS.size} seeded faults fails"
  end

  def samples
    [Erx::PackageSeeds::ERLANG, Erx::PackageSeeds::JIT, Erx::PackageSeeds::NATIVE].product(IMAGES.to_a).map do |declaration, (image, tree)|
      Erx::PackageSeeds.sample("#{declaration.name}_#{image}", declaration: declaration,
                                                             image_blocks: image, tree_blocks: tree)
    end
  end

  # In a directory of its own, which also takes the crash dump of a failed run and the
  # package files the target reads.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-pkg-header-fuzz') do |work|
      seeds = samples.map do |sample|
        File.binwrite(File.join(work, "#{sample.name}.bin"), sample.prefix)
        "{\"#{sample.name}.bin\", #{sample.length}}.\n"
      end
      File.write(File.join(work, 'seeds.term'), seeds.join)
      closure.compile(work: work, planted: planted)
      Open3.capture2e({ 'ERX_PKG_SEEDS' => work }, 'gtimeout', '-k', '10', DEADLINE_SECONDS,
                      ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-run', TARGET, 'run', seed.to_s,
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxPkgHeaderFuzz.run(seed: options.fetch(:seed))
end
