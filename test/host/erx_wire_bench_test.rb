# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/bench_corpus'

# Runs test/erlang/erx_wire_bench_tests.erl, the EUnit cases of the wire rows' server,
# against bench/erx_wire_bench.erl and erx_bench_hist compiled on stock's emulator
# (ERX_ERL and ERX_ERLC), over the generator's own inputs (Erx::BenchCorpus): the
# pattern's block, an 8 MiB pattern's length and CRC-32, and the body and its digest.
#
# Seeded (docs/design-bench.md, "Their tests"): a server that flips one byte of the
# pattern, an admission that lets every peer in, httpd answers other than 200 left
# uncounted, a plan taken as ended whatever the load did, and an httpd cell's scheduler
# count dropped each fail their case.
class ErxWireBenchTest < Minitest::Test
  GUEST = 'bench/erx_wire_bench.erl'
  TESTS = ['bench/erx_bench_hist.erl', GUEST, 'test/erlang/erx_wire_bench_tests.erl'].freeze
  PATTERN_BYTES = 8 * 1_048_576
  SEND = '[ok = sent(gen_tcp:send(Socket, Block)) || _ <- lists:seq(1, Bytes div ?CHUNK)]'
  FLIPPED = '[ok = sent(gen_tcp:send(Socket, case N of 1 -> <<(binary:first(Block) bxor 1), ' \
            '(binary:part(Block, 1, ?CHUNK - 1))/binary>>; _ -> Block end)) || N <- lists:seq(1, Bytes div ?CHUNK)]'
  ADMISSION = 'on_link(Peer, Address, Mask) -> masked(Peer, Mask) =:= masked(Address, Mask).'
  OTHER = '[{plan, _, _, _}] -> _ = ets:update_counter(?TABLE, other, 1, {other, 0}), ok;'
  ENDED = 'Ended = ets:member(?TABLE, ended),'
  ONLINE = %q{try online(maps:get('schedulers-online', Parameters, all), fun}
  SEEDS = {
    'one byte flipped' => [SEND, FLIPPED, /streams_are_measured_test.*stream-out crc32 /m],
    'every peer admitted' => [ADMISSION, 'on_link(Peer, Address, Mask) -> is_list(masked(Peer, Mask)) andalso is_list(masked(Address, Mask)).', /a_peer_off_the_link_is_refused_test/m],
    'other answers uncounted' => [OTHER, '[{plan, _, _, _}] -> ok;', /answers_other_than_200_fail_httpd_test/m],
    'plan always ended' => [ENDED, 'Ended = ets:member(?TABLE, start),', /a_load_that_stops_early_is_partial_test/m],
    'scheduler count dropped' => [ONLINE, %q{try online(maps:get('schedulers-online', maps:remove('schedulers-online', Parameters), all), fun}, /httpd_serves_at_its_cells_schedulers_test/m]
  }.freeze

  def test_the_server_cases_pass_under_eunit
    output, status = eunit
    assert status.success?, output
    assert_match(/All 10 tests passed/, output)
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
    Dir.mktmpdir('erx-wire-bench-test') do |work|
      inputs(File.join(work, 'inputs'))
      ErlangBuild.compile(work, applications: [], tests: TESTS, replaced: replaced, defines: ['TEST'])
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '600', ENV.fetch('ERX_ERL'), '-noshell', '+S', '4:4', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('[erx_wire_bench_tests]', keep_log: true),
                                chdir: work, stdin_data: '')
    end
  end

  def inputs(directory)
    corpus = Erx::BenchCorpus
    block = corpus.stream_block
    body = corpus.body
    FileUtils.mkdir_p(directory)
    File.binwrite(File.join(directory, 'block'), block)
    File.binwrite(File.join(directory, 'body'), body)
    File.write(File.join(directory, 'wire.config'),
               "{pattern_bytes, #{PATTERN_BYTES}}.\n{pattern_crc, #{corpus.stream_crc(block, bytes: PATTERN_BYTES)}}.\n" \
               "{body_md5, <<\"#{Digest::MD5.hexdigest(body)}\">>}.\n")
  end
end
