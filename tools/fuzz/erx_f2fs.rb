# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_f2fs_codec, F2FS's codec (test/erlang/erx_f2fs_fuzz.erl,
# docs/design-f2fs.md, "Reading the medium"): every reader over mutations of the
# codec tests' fixtures and of the corpus images' superblocks and checkpoint packs,
# the checksums mostly fixed up, fail every malformed block with an error naming the
# rule, never a crash; a mutated read-write volume carried through its state and a
# checkpoint plan (erx_f2fs_core, erx_f2fs_plan) commits over no block the old checkpoint
# keeps, and the medium mounts the new one.
# The corpus images are decoded from the files the fetch step put in build/third_party
# (or ERX_F2FS_CORPUS) and checked against their deps.lock pins, so the target fails,
# naming the image, until every corpus source is fetched. Compiled
# from source with every module it calls (Erx::FuzzWarm.closure), erx_abi_packed among them, which the
# ABI generator writes into build/gen, and
# run on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the codec as it
# is, then each seeded fault the design names for these readers planted at its erx-seed
# marker, which the target must fail with the failure named for it.
module ErxF2fsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_f2fs_fuzz'
  # The fetched corpus, or ERX_F2FS_CORPUS's directory when a worktree has none of its own.
  CORPUS = ENV.fetch('ERX_F2FS_CORPUS', File.join(ROOT, 'build/third_party'))
  LOCK = File.join(ROOT, 'deps.lock')
  # Each run, inside tools/erx check-fuzz's 900 s for the target: the codec's own runs
  # every case, and a seeded fault's ends at its first failure.
  DEADLINE_SECONDS = '280'

  # A verdict is the failure the target reports for the fault, or a list of what it may report
  # when which case meets the fault first is the seed's draw. Two seeds on one marker are two
  # faults of one line.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'f2fs-area-boundary',
                            fault: 'the area-boundary rule of [F 14] dropped',
                            from: 'check_areas(Super),',
                            to: '',
                            verdict: 'fuzz failure: areas'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-bitmap-room',
                            fault: "the checkpoint header bitmaps' room check removed",
                            from: 'require(SitBytes + NatBytes =< HeaderRoom, bitmap_room),',
                            to: 'ok,',
                            verdict: 'fuzz failure: crash'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-nat-journal-count',
                            fault: "the NAT journal's count bound off by one",
                            from: 'require(Count =< ?ERX_F2FS_NAT_JOURNAL_ENTRIES, entry_count),',
                            to: 'require(Count =< ?ERX_F2FS_NAT_JOURNAL_ENTRIES + 1, entry_count),',
                            verdict: 'fuzz failure: size'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-sit-valid-count',
                            fault: "the SIT count's comparison with the map's set bits dropped",
                            from: 'require(Valid =:= set_bits(Map), valid_map),',
                            to: '',
                            verdict: 'fuzz failure: valid_map'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-dir-depth',
                            fault: "a directory's hash depth read past 63",
                            from: 'Inode#{i_current_depth := min(Depth, ?ERX_F2FS_DIR_HASH_DEPTH_MAX)};',
                            to: 'Inode#{i_current_depth := Depth};',
                            verdict: 'fuzz failure: current_depth'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-extra-isize-align',
                            fault: "i_extra_isize's multiple-of-4 rule dropped",
                            from: 'require(Size rem ?ERX_F2FS_EXTRA_ISIZE_ALIGN =:= 0 andalso',
                            to: 'require(true andalso',
                            verdict: 'fuzz failure: extra_isize'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-name-run',
                            fault: "a long name's run allowed past the last slot",
                            from: 'require(Run =< 1 + bit_size(Bits), name_run),',
                            to: 'ok,',
                            verdict: 'fuzz failure: crash'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-nat-main-area',
                            fault: "a NAT entry's node allowed outside the main area",
                            from: 'require(block_kind(Volume, Address) =:= node, {nat, block_addr}),',
                            to: 'ok,',
                            verdict: 'fuzz failure: partition'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-slot-log-segment',
                            fault: "a slot's data address allowed in a node log's segment",
                            from: 'block_kind(Volume, Address) =:= data,',
                            to: 'block_kind(Volume, Address) =/= none,',
                            verdict: 'fuzz failure: kind'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-slot-address',
                            fault: "a slot's data address check dropped",
                            from: 'require(Address =:= ?ERX_F2FS_NULL_ADDR orelse Address =:= ?ERX_F2FS_NEW_ADDR ' \
                                  'orelse',
                            to: 'require(true orelse',
                            verdict: ['fuzz failure: kind', 'fuzz failure: crash: {walk,']),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-dentry-slots',
                            fault: "a dentry area's slot count running past its block",
                            from: '8 * Bytes div (8 * (?ERX_F2FS_DIR_ENTRY_SIZE + ?ERX_F2FS_NAME_SLOT_SIZE) + 1).',
                            to: '8 * Bytes div (8 * (?ERX_F2FS_DIR_ENTRY_SIZE + ?ERX_F2FS_NAME_SLOT_SIZE) + 1) + 1.',
                            verdict: 'fuzz failure: crash'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-summary-entry-type',
                            fault: "a summary block's entry_type written as 0",
                            from: 'entry_type => Type, check_sum => 0}).',
                            to: 'entry_type => 0 * Type, check_sum => 0}).',
                            verdict: 'fuzz failure: round_trip'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-summary-owner',
                            fault: "a slot's summary owner check dropped",
                            from: 'require(names(maps:get(Segno, Summaries), Offset, Nid, Index), {data, owner})',
                            to: 'require(is_tuple(maps:get(Segno, Summaries)) orelse Offset + Nid + Index < 0, ' \
                                '{data, owner})',
                            verdict: 'fuzz failure: owner'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-summary-rebuild-end',
                            fault: "the summary rebuild's entries running past its segment's last block",
                            from: 'end || I <- lists:seq(0, ?BLOCKS_PER_SEG - 1)])',
                            to: 'end || I <- lists:seq(0, ?BLOCKS_PER_SEG)])',
                            verdict: 'fuzz failure: crash'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-checkpoint-copy',
                            fault: "the checkpoint's copy written over the superblock",
                            from: '{ok, [Phase1, [{Last, Copy}]],',
                            to: '{ok, [Phase1, [{0 * Last, Copy}]], ',
                            verdict: 'fuzz failure: plan'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-replay-mark',
                            fault: 'replay ignoring the fsync mark, so a torn record is kept',
                            from: '                         At =< maps:get(Ino, Last, 0)].',
                            to: '                         true].',
                            verdict: 'fuzz failure: chain'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-log-resume',
                            fault: 'a log resuming in a segment of another type without entering it',
                            from: '#{type := Type} when NextSegno =:= Segno -> put_log(State, Type, Next);',
                            to: '#{} when NextSegno =:= Segno -> put_log(State, Type, Next);',
                            verdict: 'fuzz failure: remount'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-checkpoint-copy',
                            fault: "the checkpoint's copy written blank, so the mount falls back to the old pack",
                            from: '{ok, [Phase1, [{Last, Copy}]],',
                            to: '{ok, [Phase1, [{Last, binary:copy(<<0>>, byte_size(Copy))}]], ',
                            verdict: 'fuzz failure: remount'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-node-write-before',
                            fault: "a dirty node written over the block before its allocation, the walk's end",
                            from: 'NodeWrites = [{Address, erx_f2fs_core:encode_node(Super, completed(',
                            to: 'NodeWrites = [{Address - 1, erx_f2fs_core:encode_node(Super, completed(',
                            verdict: 'fuzz failure: plan'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-nat-block-current',
                            fault: 'a NAT block written over its current copy',
                            from: ', 1 - erx_f2fs_codec:bit(Bitmap, Index), Index),',
                            to: ', erx_f2fs_codec:bit(Bitmap, Index), Index),',
                            verdict: 'fuzz failure: plan'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-node-write-before',
                            fault: 'a dirty node written two blocks before its allocation, over a block the SIT ' \
                                   'holds valid',
                            from: 'NodeWrites = [{Address, erx_f2fs_core:encode_node(Super, completed(',
                            to: 'NodeWrites = [{Address - 2, erx_f2fs_core:encode_node(Super, completed(',
                            verdict: 'fuzz failure: plan'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-sit-block-current',
                            fault: 'a SIT block written over its current copy',
                            from: ', 1 - erx_f2fs_codec:bit(Bitmap, Index), Index),',
                            to: ', erx_f2fs_codec:bit(Bitmap, Index), Index),',
                            verdict: 'fuzz failure: plan'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-checkpoint-live-pack',
                            fault: 'the checkpoint written over its live pack',
                            from: 'NewPack = other_pack(Super, Pack),',
                            to: 'NewPack = Pack,',
                            verdict: 'fuzz failure: plan'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-node-nat-entry',
                            fault: "a dirty node's NAT entry left at its old block",
                            from: '{{Nid, Address, Next}, result(erx_f2fs_core:set_node(State1, Nid, Ino, Address, ' \
                                  'Blocks))}.',
                            to: '{{Nid, Address, Next}, State1}.',
                            verdict: 'fuzz failure: remount')
  ].freeze

  module_function

  def run(seed:, cases:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ cases ok$/) do |planted|
      fuzz(closure, planted, seed: seed, cases: cases)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_f2fs_codec, erx_f2fs_mount, erx_f2fs_core and erx_f2fs_plan fail every mutated record, volume, " \
         "file and commit cleanly over #{cases} cases, and each of #{SEEDS.size} seeded faults fails"
  end

  # In a directory of its own, which also takes the crash dump of a failed run.
  def fuzz(closure, planted, seed:, cases:)
    Dir.mktmpdir('erx-f2fs-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, cases.to_s, CORPUS, LOCK, chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1, cases: 200_000 }
  OptionParser.new do |flags|
    flags.on('--seed N', Integer) { |value| options[:seed] = value }
    flags.on('--cases N', Integer) { |value| options[:cases] = value }
  end.parse!
  ErxF2fsFuzz.run(**options)
end
