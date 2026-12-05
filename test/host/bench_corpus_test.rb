# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_corpus'
require_relative '../../tools/lib/erx/peer_bench'

# The corpus of the posix benchmark's workloads (docs/design-bench.md, "Whole workloads"):
# the same seed gives the same tree, the tree has the shape the program is told, the count
# the program checks pipeline's wc against is the tree's, and the host's own tar extracts
# the archive to the tree's bytes, so untar's check compares like with like.
class BenchCorpusTest < Minitest::Test
  def tree = (@tree ||= Erx::BenchCorpus.tree)

  def test_the_tree_is_a_function_of_its_seed
    assert_equal tree, Erx::BenchCorpus.tree
    refute_equal tree, Erx::BenchCorpus.tree(seed: Erx::BenchCorpus::SEED + 1)
  end

  def test_the_tree_has_the_shape_the_program_is_told
    assert_equal Erx::BenchCorpus::DIRS * Erx::BenchCorpus::FILES, tree.size
    assert_equal Erx::BenchCorpus::DIRS, tree.map { |entry| File.dirname(entry.path) }.uniq.size
    assert_equal 'd49/f19', tree.last.path
    matches = Erx::BenchCorpus.matches(tree)
    assert_includes 1...tree.size, matches
    assert_includes Erx::PeerBench.flags(accel: 'hvf', benchmark: 'posix'), "-DERX_PEER_CORPUS_MATCHES=#{matches}"
  end

  def test_the_hosts_tar_extracts_the_tree
    Dir.mktmpdir do |dir|
      archive = File.join(dir, 'tree.tar')
      out = File.join(dir, 'out')
      Dir.mkdir(out)
      File.binwrite(archive, Erx::BenchCorpus.archive(tree))
      assert system('tar', 'xf', archive, '-C', out, exception: true)
      tree.each { |entry| assert_equal entry.bytes, File.binread(File.join(out, entry.path)), entry.path }
      assert_equal tree.size, Dir.glob('*/*', base: out).size
    end
  end
end
