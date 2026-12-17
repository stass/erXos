# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/data_volume'
require_relative '../../tools/lib/erx/runner'

# F2FS's format, erx_f2fs_format (docs/design-f2fs.md, "Formatting a volume" and "Unit and
# property tests"): its EUnit cases on stock's emulator (ERX_ERL and ERX_ERLC), then the
# same cases against a format with one seeded fault each, which must fail the case named
# for it: the property case over the geometries alone, the cost case for a format
# that writes, requests or flushes more than its layout needs, or an SD host whose request
# limit is not the one the case counts at, or the memory case for a format that builds
# a phase's requests before it writes them.
class ErxF2fsFormatTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  FORMAT = 'erlang/apps/erx_f2fs/src/erx_f2fs_format.erl'
  SD_HOST = 'erlang/apps/erx_blk/src/erx_blk_sd_host.erl'
  TESTS = %w[test/erlang/erx_f2fs_cached.erl test/erlang/erx_f2fs_format_tests.erl].freeze
  CASE = 'each_plan_writes_a_valid_volume_inside_its_partition_test_'
  VALID = /failed/
  COST = 'the_formats_cost_test_'
  HELD = 'the_format_holds_its_plan_and_one_request_test_'
  WRITER = 'erlang/apps/erx_f2fs/src/erx_f2fs.erl'

  # A fault planted in file, which must fail test with output matching failure.
  Seed = Data.define(:fault, :file, :test, :anchor, :replacement, :failure) do
    def initialize(fault:, anchor:, replacement:, failure:, file: FORMAT, test: CASE) = super
  end

  SEEDS = [
    Seed.new(fault: "segment 0 on a segment boundary of the partition, not of the medium",
             anchor: '    ceil_to(First + ?SUPER_BLOCKS, ?BLOCKS_PER_SEG) - First.',
             replacement: '    ceil_to(?SUPER_BLOCKS, ?BLOCKS_PER_SEG) + 0 * First.',
             failure: VALID),
    Seed.new(fault: "the admission of the fresh volume's tables alone, so a volume that fills or a cut's chain passes it",
             anchor: 'fits(Layout, Allowance) -> worst_of(Layout) =< Allowance.',
             replacement: 'fits(Layout, Allowance) -> erx_f2fs_mount:admit_replay(#{superblock => ' \
                          'superblock(Layout, <<0:128>>), mode => read_write, checkpoint => header(Layout), ' \
                          'chain => []}, Allowance, 0) =:= ok.',
             test: 'the_format_admits_a_geometry_exactly_when_its_worst_fits_test_', failure: /failed|Failed/),
    Seed.new(fault: 'two logs sharing a section',
             anchor: 'log_segment(Type) -> Type.',
             replacement: 'log_segment(Type) -> Type div 2.',
             failure: VALID),
    Seed.new(fault: "the SIT's count missing the root's dentry block",
             anchor: "                ?WARM_DATA -> 1;\n",
             replacement: '',
             failure: VALID),
    Seed.new(fault: 'zeros, not the partition stamp, over the superblock blocks',
             anchor: '        {ok, [[{0, Stamp}, {1, Stamp}],',
             replacement: '        {ok, [[{0, Zero}, {1, Zero}],',
             failure: VALID),
    Seed.new(fault: "the superblock's first copy written before its second",
             anchor: "              [{1, SuperBlock}],\n              [{0, SuperBlock}]]}",
             replacement: "              [{0, SuperBlock}],\n              [{1, SuperBlock}]]}",
             failure: VALID),
    Seed.new(fault: 'both superblock copies written before one flush',
             anchor: "              [{1, SuperBlock}],\n              [{0, SuperBlock}]]}",
             replacement: "              [{1, SuperBlock}, {0, SuperBlock}]]}",
             failure: VALID),
    Seed.new(fault: "the NAT written as the copy its zero version bits do not select",
             anchor: '        [{erx_f2fs_codec:table_block(nat, Super, 0, Index),',
             replacement: '        [{erx_f2fs_codec:table_block(nat, Super, 1, Index),',
             failure: VALID),
    Seed.new(fault: "the NAT's second copy zeroed as well as its first", test: COST,
             anchor: "         || Index <- lists:seq(0, erx_f2fs_codec:copy_blocks(Nat) - 1)].\n",
             replacement: "         || Index <- lists:seq(0, erx_f2fs_codec:copy_blocks(Nat) - 1)] ++\n" \
                          "        [{erx_f2fs_codec:table_block(nat, Super, 1, Index), Zero}\n" \
                          "         || Index <- lists:seq(0, erx_f2fs_codec:copy_blocks(Nat) - 1)].\n",
             failure: /\{expected,#\{main => 3/),
    Seed.new(fault: 'one block a request', file: WRITER, test: COST,
             anchor: 'Next =:= First + Count, Count < Max ->',
             replacement: 'Next =:= First + Count, Count < 1 ->',
             failure: /\{expected,247\}/),
    Seed.new(fault: 'an SD host limit of 16 sectors', file: SD_HOST, test: COST,
             anchor: 'max_sectors(Memory) -> largest_fitting(Memory, 0).',
             replacement: 'max_sectors(Memory) -> min(16, largest_fitting(Memory, 0)).',
             failure: /\{expected,247\}/),
    Seed.new(fault: 'a flush after every request', file: WRITER, test: COST,
             anchor: '                ok -> runs_written(Rest, Window, Max);',
             replacement: '                ok -> erx_blk_window:flush(Window), runs_written(Rest, Window, Max);',
             failure: /\{expected,4\}/),
    Seed.new(fault: "a phase's runs all built before its first write", file: WRITER, test: HELD,
             anchor: "    case runs_written(lists:keysort(1, Phase), Window, Max) of\n",
             replacement: "    Runs = (fun All(Blocks) -> case run(Blocks, Max) of none -> []; " \
                          "{First, Bytes, More} -> [{First, Bytes} | All(More)] end end)(lists:keysort(1, Phase)),\n" \
                          "    case runs_written(Runs, Window, Max) of\n",
             failure: /Bytes > Plan/)
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      text = File.read(File.join(ROOT, seed.file))
      assert_equal 1, text.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      output, status = eunit({ seed.file => text.sub(seed.anchor) { seed.replacement } }, only: seed.test)
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_match seed.failure, output, seed.fault
    end
  end

  # DataVolume's hook runs the plan on the host and places it: a medium made from its
  # pieces holds every block as the plan's last phase leaves it, the superblock's magic
  # 1024 bytes into the data partition, and nothing outside the partition.
  def test_data_volume_places_the_plan_in_the_data_partition
    Dir.mktmpdir('erx-f2fs-volume-test') do |directory|
      start = Erx::MediumImage.constant('data_start')
      volume = Erx::DataVolume.f2fs(root: ROOT, runner: runner(directory), directory: directory, start: start,
                                    sectors: Erx::MediumImage::PACKED_DATA_SECTORS, version: 0x2468ace1,
                                    uuid: "\x5a".b * 16, time: 1_700_000_000)
      assert_equal 4, volume.phases.size
      medium = Erx::MediumImage.create(directory: directory, name: 'medium.img', pieces: volume.pieces,
                                       data_sectors: Erx::MediumImage::PACKED_DATA_SECTORS)
      File.open(medium, 'rb') do |image|
        final = volume.phases.flatten(1).to_h
        final.each { |address, block| assert_equal block, image.pread(4096, (start * 512) + (address * 4096)), "block #{address}" }
        assert_equal [0xf2f52010], image.pread(4, (start * 512) + 1024).unpack('V')
      end
    end
  end

  def test_data_volume_reports_what_the_format_refuses
    Dir.mktmpdir('erx-f2fs-volume-test') do |directory|
      error = assert_raises(Erx::Error) do
        Erx::DataVolume.f2fs(root: ROOT, runner: runner(directory), directory: directory, start: 8, sectors: 4096,
                             version: 1, uuid: ("\x00".b * 16), time: 0)
      end
      assert_match(/refuses: \{geometry,too_small\}/, error.message)
    end
  end

  private

  def runner(directory) = Erx::Runner.new(owner_root: directory, log_dir: File.join(directory, 'logs'))

  # Runs the EUnit cases against erx and erx_f2fs with the given sources replaced; the
  # output and status.
  def eunit(replaced, only: nil)
    Dir.mktmpdir('erx-f2fs-format-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_blk erx_f2fs], tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '600', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval(ErlangBuild.eunit_spec(TESTS, only)),
                                chdir: work, stdin_data: '')
    end
  end
end
