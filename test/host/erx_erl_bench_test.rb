# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/bench_corpus'

# Runs test/erlang/erx_erl_bench_tests.erl, the EUnit cases of the Erlang workload rows'
# guest, against bench/erx_erl_bench.erl and erx_bench_hist compiled on stock's emulator
# (ERX_ERL and ERX_ERLC, which make check supplies), over the generator's own inputs:
# the source archive of erx_net, its digest list and the start .rel (Erx::BenchCorpus).
#
# Seeded (docs/design-bench.md, "Their tests"): an extraction into a directory the check
# does not read, a compile that skips every tenth module, every tenth insert's value made
# from the wrong counter and a probe that no longer looks for the table's parent each
# fail their case, which shows each check reads what the timed act did.
class ErxErlBenchTest < Minitest::Test
  GUEST = 'bench/erx_erl_bench.erl'
  TESTS = ['bench/erx_bench_hist.erl', GUEST, 'test/erlang/erx_erl_bench_tests.erl'].freeze
  EXTRACT = "erl_tar:extract(Archive, [{cwd, Out}]), \"erl_tar:extract failed\") end),\n        ok = members"
  COMPILE = '[compiled(Tree, Module, Options) || Module <- Modules]'
  VALUE = 'Record = {key(N), value(N)}'
  PROBE = 'filelib:is_dir(filename:dirname(Directory)) orelse'
  SEEDS = {
    'extraction elsewhere' => [EXTRACT, EXTRACT.sub('{cwd, Out}', '{cwd, Directory}'),
                               /archive_rows_test.*members differ from the dige/m],
    'every tenth module skipped' => [COMPILE, '[compiled(Tree, M, Options) || {I, M} <- lists:enumerate(Modules), I rem 10 =/= 0]',
                                     /archive_rows_test.*compile made beams, expect/m],
    'every tenth value wrong' => [VALUE, 'Record = {key(N), value(N + 1 - min(1, N rem 10))}',
                                  /kv_fsync_reopens_every_key_test.*kv-fsync keys that read anot/m],
    'probe dropped' => [PROBE, 'true orelse', /unsupported_parts_are_named_test.*scratch directory was not made/m]
  }.freeze

  def test_the_guest_cases_pass_under_eunit
    output, status = eunit
    assert status.success?, output
    assert_match(/All 7 tests passed/, output)
  end

  SEEDS.each do |name, (from, to, failure)|
    define_method("test_seeded_#{name.tr(' ', '_')}_fails") do
      source = File.read(File.join(ErlangBuild::ROOT, GUEST))
      assert_includes source, from
      output, status = eunit(replaced: { GUEST => source.sub(from, to) })
      refute status.success?, output
      assert_match(failure, output)
    end
  end

  private

  def eunit(replaced: {})
    Dir.mktmpdir('erx-erl-bench-test') do |work|
      inputs(File.join(work, 'inputs'))
      ErlangBuild.compile(work, applications: [], tests: TESTS, replaced: replaced, defines: ['TEST'])
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '900', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('[erx_erl_bench_tests]', keep_log: true),
                                chdir: work, stdin_data: '')
    end
  end

  # The generator's inputs, and a .rel naming an application no release holds.
  def inputs(directory)
    corpus = Erx::BenchCorpus
    tree = corpus.source_tree(ErlangBuild::ROOT)
    FileUtils.mkdir_p(File.join(directory, 'bad'))
    File.binwrite(File.join(directory, 'source.tar'), corpus.archive(tree))
    File.write(File.join(directory, 'source.digests'), corpus.digest_list(tree))
    rel = corpus.start_rel(ErlangBuild::ROOT)
    File.write(File.join(directory, "#{corpus::START_RELEASE}.rel"), rel)
    File.write(File.join(directory, 'bad', "#{corpus::START_RELEASE}.rel"), rel.sub(']}.', ', {erx_no_such_app, "1"}]}.'))
  end
end
