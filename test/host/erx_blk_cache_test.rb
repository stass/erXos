# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_blk_cache_tests.erl, the EUnit cases of the metadata cache
# (docs/design-storage.md, "The metadata cache"), against erx_blk compiled from source on
# stock's emulator, then plants each fault the design names and checks that its case fails.
class ErxBlkCacheTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CACHE = 'erlang/apps/erx_blk/src/erx_blk_cache.erl'
  TESTS = %w[test/erlang/erx_blk_cache_tests.erl].freeze

  Seed = Data.define(:fault, :anchor, :replacement, :failure)

  SEEDS = [
    Seed.new(fault: 'a write that leaves the entry it covers in place',
             anchor: "    enter(Cache, Address, own(Bytes), entry_segment(Cache, Kind), \#{}).",
             replacement: '    case ets:member(Cache#cache.entries, Address) of true -> ok; ' \
                          "false -> enter(Cache, Address, own(Bytes), entry_segment(Cache, Kind), \#{}) end.",
             failure: /model_run_test[^\n]*failed/),
    Seed.new(fault: 'a written block entering with the form held before it',
             anchor: "    enter(Cache, Address, own(Bytes), entry_segment(Cache, Kind), \#{}).",
             replacement: '    Old = case ets:lookup(Cache#cache.entries, Address) of ' \
                          "[{entry, _, _, _, _, F, _}] -> F; [] -> \#{} end, " \
                          'enter(Cache, Address, own(Bytes), entry_segment(Cache, Kind), Old).',
             failure: /model_run_test[^\n]*failed/),
    Seed.new(fault: "an eviction that leaves the block's bytes counted",
             anchor: "            ets:delete(Order, {Segment, Tick}),\n            count(Cache, Segment, -byte_size(Bytes), -Weight),",
             replacement: "            ets:delete(Order, {Segment, Tick}),\n            _ = {Segment, Bytes, Weight},",
             failure: /model_run_test[^\n]*failed/),
    Seed.new(fault: 'a read block decoded before it is copied out of its run',
             anchor: '            Form = decode(Cache, Kind, Own),',
             replacement: '            Form = decode(Cache, Kind, Bytes),',
             failure: /admitted_block_keeps_no_run_alive_test[^\n]*failed/),
    Seed.new(fault: 'a single least-recently-used order',
             anchor: "    move(Cache, Entry, {Class, protected}),\n    demote(Cache, Class);",
             replacement: "    move(Cache, Entry, {Class, probation}),\n    demote(Cache, Class);",
             failure: /walk_passes_through_probation_test[^\n]*failed/),
    Seed.new(fault: "protected held to three quarters of the share in block bytes alone",
             anchor: '{counter, {Class, protected}}, ?COUNTER_WEIGHT) > maps:get(Class, Shares)',
             replacement: '{counter, {Class, protected}}, ?COUNTER_BYTES) > maps:get(Class, Shares)',
             failure: /large_forms_leave_probation_room_test[^\n]*failed/),
    Seed.new(fault: 'a data block held in the metadata share',
             anchor: "    {Class, _Decoder} = maps:get(Kind, Kinds),\n    {Class, probation}.",
             replacement: "    {_Class, _Decoder} = maps:get(Kind, Kinds),\n    {metadata, probation}.",
             failure: /data_stream_keeps_its_share_and_evicts_no_metadata_test[^\n]*failed/),
    Seed.new(fault: 'a trim that leaves the data share unbounded',
             anchor: "    evict(Cache, data),\n",
             replacement: '',
             failure: /data_stream_keeps_its_share_and_evicts_no_metadata_test[^\n]*failed/),
    Seed.new(fault: 'a written data block that leaves the bytes held before it',
             anchor: "    enter(Cache, Address, own(Bytes), entry_segment(Cache, Kind), \#{}).",
             replacement: "    case entry_segment(Cache, Kind) of {data, _} -> ok; S -> enter(Cache, Address, own(Bytes), S, \#{}) end.",
             failure: /data_block_is_kept_and_replaced_by_a_write_test[^\n]*failed/),
    Seed.new(fault: 'a hit that reads the entry again to move it',
             anchor: "reuse(Cache, #entry{segment = {_, protected} = Protected} = Entry) ->\n    move(",
             replacement: "reuse(Cache, #entry{segment = {_, protected} = Protected} = Entry) ->\n    " \
                          "ets:lookup(Cache#cache.entries, Entry#entry.address),\n    move(",
             failure: /hit_cost_test[^\n]*failed/),
    Seed.new(fault: 'a hit in protected that moves an entry moved since the last trim',
             anchor: "touch(_Cache, #entry{segment = step}) ->\n    ok;\n",
             replacement: "touch(_Cache, #entry{segment = step}) ->\n    ok;\n" \
                          "touch(Cache, #entry{segment = {_, protected}} = Entry) ->\n    reuse(Cache, Entry);\n",
             failure: [/hit_cost_test[^\n]*failed/, /protected_is_ordered_by_first_hit_test[^\n]*failed/]),
    Seed.new(fault: 'a move within a segment that writes the boxed segment again',
             anchor: '            ets:update_element(Entries, Address, {#entry.tick, Tick});',
             replacement: '            ets:update_element(Entries, Address, [{#entry.segment, To}, {#entry.tick, Tick}]);',
             failure: /hit_copies_no_entry_test[^\n]*failed/),
    Seed.new(fault: 'a counter change the next trim does not see',
             anchor: "    ets:update_element(Order, mark, {?MARK_CHANGED, true}),\n",
             replacement: '',
             failure: /unchanged_trim_cost_test[^\n]*failed/),
    Seed.new(fault: 'a trim after no change that writes the mark',
             anchor: "        false ->\n            ok;\n        true ->\n            drop_segment(",
             replacement: "        false ->\n            ets:insert(Order, {mark, tick(), false}),\n            ok;\n" \
                          "        true ->\n            drop_segment(",
             failure: /unchanged_trim_cost_test[^\n]*failed/),
    Seed.new(fault: 'the tables made public',
             anchor: '-define(ACCESS, private).',
             replacement: '-define(ACCESS, public).',
             failure: /other_process_is_refused_test[^\n]*failed/)
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    text = File.read(File.join(ROOT, CACHE))
    SEEDS.each do |seed|
      assert_equal 1, text.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      output, status = eunit({ CACHE => text.sub(seed.anchor, seed.replacement) })
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      Array(seed.failure).each { |failure| assert_match failure, output, seed.fault }
    end
  end

  private

  # Runs the EUnit cases against erx and erx_blk with the given sources replaced; the
  # output and status.
  def eunit(replaced)
    Dir.mktmpdir('erx-blk-cache-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_blk], tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_blk_cache_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end
