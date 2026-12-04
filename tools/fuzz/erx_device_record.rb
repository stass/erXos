# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_device_record:find/3, framebuffers/1, system_image/1 and drives/2, the parses
# of the device, framebuffer, system_image and drive records that the boot information carries to init's arguments, compiled from source and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the
# module as it is, then each seeded copy of MUTANTS, which must fail: a physical record that
# reads its line as 64 bits wide shows the reference holds each field to its width, a
# given record that keeps a memory key of 0 bytes shows it holds a device of no DMA to
# having no memory object, and a reader that takes a shared line for a direct one shows it
# holds each record to its line's mark, and one that reads a hardware address as 64 bits
# wide shows it holds MAC to 48, one that reads a given record's INDEX as 64 bits wide that it
# holds INDEX to 32, and one that reads a null line handle as a line that it holds a device
# whose node raises no line to having none, and one that takes that null line marked shared that
# it refuses the mark. For framebuffers, a reader that takes a stride a byte short
# of a row, rows past the record's bytes, or r8g8b8 as 16 bits a pixel shows the reference
# holds a record to the geometry the tree's reader passed. For system_image, a reader that
# takes a root hash of any length, a salt of no bytes or of 33, any sixth word as the
# record_volume window's name, or the first of two records shows the reference holds the
# record to its one shape. For drives, a reader that takes any role word, makes an unknown one an
# atom, keeps a number named twice, takes mf_none as a number, or takes five usb records or two
# block shows the reference holds a domain to its whole set of drives or none.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxDeviceRecordFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_device_record_fuzz'
  DEADLINE_SECONDS = '120'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-line-as-64-bits-wide', fault: 'reading a line as 64 bits wide',
                            from: 'number(Line, 32)', to: 'number(Line, 64)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-keeping-a-memory-key-of-0-bytes', fault: 'keeping a memory key of 0 bytes',
                            from: 'with_memory(Spec, _Memory, 0) ->', to: 'with_memory(Spec, _Memory, 0) when false ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-shared-line-as-direct', fault: 'reading a shared line as direct',
                            from: 'marked(shared, Line) -> {shared, Line}.', to: 'marked(shared, Line) -> Line.',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-hardware-address-as-64-bits-wide', fault: 'reading a hardware address as 64 bits wide',
                            from: 'number(Mac, 48)', to: 'number(Mac, 64)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-given-index-as-64-bits-wide', fault: 'reading a given index as 64 bits wide',
                            from: 'number(Index, 32)', to: 'number(Index, 64)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-null-line-marked-shared', fault: 'taking a null line marked shared',
                            from: '?ERX_CAP_NULL, _, _]}, {{ok, _}, {ok, _}}, {ok, shared},', to: '-1, _, _]}, {{ok, _}, {ok, _}}, {ok, shared},',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-null-line-handle-as-a-line', fault: 'reading a null line handle as a line',
                            from: 'given_lines(_Sharing, ?ERX_CAP_NULL) ->', to: 'given_lines(_Sharing, ?ERX_CAP_NULL) when false ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-stride-short-of-a-row', fault: 'taking a stride short of a row',
                            from: 'R * 8 >= X * Bits', to: 'R * 8 + 8 >= X * Bits',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-rows-past-the-bytes', fault: 'taking rows past the bytes',
                            from: 'R * Y =< S', to: 'R * (Y - 1) =< S',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-r8g8b8-as-16-bits-a-pixel', fault: 'reading r8g8b8 as 16 bits a pixel',
                            from: '{ok, r8g8b8, 24}', to: '{ok, r8g8b8, 16}',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-path-a-byte-over-the-bound', fault: 'taking a path a byte over the bound',
                            from: 'length(Word) =< ?ERX_DEVICE_PATH_MAX', to: 'length(Word) =< ?ERX_DEVICE_PATH_MAX + 1',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-space-in-a-path', fault: 'taking a space in a path',
                            from: 'lists:member(C, ",._+-@/")', to: 'lists:member(C, ",._+-@/ ")',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-root-hash-of-any-length', fault: 'taking a root hash of any length',
                            from: 'hex(Root, ?ERX_VERITY_HASH_SIZE, ?ERX_VERITY_HASH_SIZE)', to: 'hex(Root, 1, 2 * ?ERX_VERITY_HASH_SIZE)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-salt-of-no-bytes', fault: 'taking a salt of no bytes',
                            from: 'hex(Salt, 1,', to: 'hex(Salt, 0,',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-salt-of-33-bytes', fault: 'taking a salt of 33 bytes',
                            from: '?ERX_VERITY_SALT_SIZE)', to: '?ERX_VERITY_SALT_SIZE + 1)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-any-sixth-word-as-the-record-volume', fault: 'reading any sixth word as the record_volume window',
                            from: 'Windows =:= ["record_volume"] ->', to: 'length(Windows) =:= 1 ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-the-first-of-two-system-image-records', fault: 'taking the first of two system_image records',
                            from: 'case [Words || ["system_image" | Words] <- Arguments] of', to: 'case lists:sublist([Words || ["system_image" | Words] <- Arguments], 1) of',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-placed-bar-of-8-bytes', fault: 'taking a placed BAR of 8 bytes',
                            from: 'S >= 4 andalso S =< ?ERX_PCIE_BAR_SIZE_LOG2_MAX', to: 'S >= 3 andalso S =< ?ERX_PCIE_BAR_SIZE_LOG2_MAX',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-function-number-as-8-bits-wide', fault: 'reading a function number as 8 bits wide',
                            from: 'at_most(Function, ?ERX_PCIE_FUNCTION_MAX)', to: 'number(Function, 8)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-function-record-with-a-null-line', fault: 'taking a function record with a null line marked shared',
                            from: 'function_lines(shared, ?ERX_CAP_NULL) ->', to: 'function_lines(shared, ?ERX_CAP_NULL) when false ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-an-msi-x-table-in-another-bar', fault: 'taking an MSI-X table in another BAR',
                            from: '#{Bar := {object, _, _, Size}}', to: '#{0 := {object, _, _, Size}}',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-an-msi-x-table-in-a-bar-the-record', fault: 'taking an MSI-X table in a BAR the record does not place',
                            from: 'case Windows of', to: 'case Windows#{Bar => {object, 0, 0, 1 bsl 32}} of',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-an-msi-x-table-of-no-entries', fault: 'taking an MSI-X table of no entries',
                            from: 'when Entries >= 1, Entries', to: 'when Entries >= 0, Entries',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-an-msi-x-table-that-ends-past-its-bar', fault: 'taking an MSI-X table that ends past its BAR',
                            from: 'Offset + Entries * ?ERX_PCIE_MSIX_ENTRY_SIZE =< Size', to: 'Offset < Size',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-any-drive-role-word', fault: 'taking any drive role word',
                            from: 'when RoleWord =:= "usb"; RoleWord =:= "block" ->', to: '->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-making-an-unknown-drive-role-word-an-atom', fault: 'making an unknown drive role word an atom',
                            from: 'drive_records([[_, _] | _], _Drives) ->', to: 'drive_records([[R, _] | _], _Drives) -> _ = list_to_atom(R),',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-keeping-a-drive-number-named-twice', fault: 'keeping a drive number named twice',
                            from: 'length(lists:usort(Numbers)) =:= length(Numbers)', to: 'true',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-mf-none-as-a-drive-number', fault: 'taking mf_none as a drive number',
                            from: 'at_most(Word, ?ERX_MF_NONE - 1)', to: 'at_most(Word, ?ERX_MF_NONE)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-five-usb-drives', fault: 'taking five usb drives',
                            from: 'Usb > ?ERX_USB_DRIVES_MAX ->', to: 'Usb > ?ERX_USB_DRIVES_MAX + 1 ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-two-block-drives', fault: 'taking two block drives',
                            from: 'Block > 1 ->', to: 'Block > 2 ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-region-in-a-bar-the-record-does', fault: 'taking a region in a BAR the record does not place',
                            from: 'when not is_map_key(Bar, Windows) ->', to: 'when false ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-a-stride-on-the-isr-region', fault: 'taking a stride on the ISR region',
                            from: 'when Stride =/= 0, Name =/= notify ->', to: 'when Stride =/= 0, Name =/= notify, Name =/= isr ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-taking-an-absent-region-with-a-nonzero-field', fault: 'taking an absent region with a nonzero field',
                            from: 'region(Name, {_Bar, _Offset, 0, _Stride}, _Windows, _Regions) ->', to: 'region(Name, {_Bar, _Offset, 0, _Stride}, _Windows, _Regions) when false ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'device-record-reading-a-region-offset-as-64-bits-wide', fault: 'reading a region offset as 64 bits wide',
                            from: 'lists:zip(Words, [8, 32, 32, 32])', to: 'lists:zip(Words, [8, 64, 32, 32])',
                            verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted, \d+ functions accepted, \d+ framebuffers accepted, \d+ system images accepted, \d+ drive sets accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_device_record:find/3, for device and function records, framebuffers/1, system_image/1 and drives/2 agree with their references, and its 34 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-device-record-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxDeviceRecordFuzz.run(seed: options.fetch(:seed))
end
