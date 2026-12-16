# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# The data partition's layout, erx_storage_data (docs/design-f2fs.md, "The layout and the mount"), over
# erXos's F2FS on a RAM window: its EUnit cases on stock's emulator (ERX_ERL and ERX_ERLC),
# then each seeded fault, running only the case that guards it, which must fail.
class ErxStorageDataTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  LAYOUT = 'erlang/apps/erx_storage/src/erx_storage_data.erl'
  F2FS = 'erlang/apps/erx_f2fs/src/erx_f2fs.erl'
  FORMAT = 'erlang/apps/erx_f2fs/src/erx_f2fs_format.erl'
  VOLUME = 'erlang/apps/erx_f2fs/src/erx_f2fs_volume.erl'
  GRANTS = 'erlang/apps/erx_files/src/erx_fs_grants.erl'
  REQUEST = 'erlang/apps/erx_f2fs/src/erx_f2fs_request.erl'
  CASES = 'test/erlang/erx_storage_data_tests.erl'
  TABLE = 'erlang/apps/erx_blk/src/erx_blk_table.erl'
  SERVICE = 'erlang/apps/erx_blk/src/erx_blk_service.erl'
  # erx_f2fs_volume_tests starts the volumes, and needs the modules its helpers call.
  # The cuts case draws its crash states from erx_crash_states.
  TESTS = [*%w[test/erlang/erx_f2fs_calls.erl test/erlang/erx_f2fs_codec_tests.erl test/erlang/erx_f2fs_corpus.erl
               test/erlang/erx_f2fs_cached.erl test/erlang/erx_f2fs_mount_tests.erl test/erlang/erx_f2fs_core_tests.erl
               test/erlang/erx_f2fs_listing.erl test/erlang/erx_f2fs_volume_tests.erl
               test/erlang/erx_crash_states.erl test/erlang/erx_blk_table_tests.erl
               test/erlang/erx_blk_service_tests.erl], CASES].freeze
  LOCK = File.join(ROOT, 'deps.lock')
  # The partition process, which the cuts booted through it start, logs through erx_log,
  # whose NIF stock's emulator cannot load.
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  # A fresh window's first boot in the mount step: format, mount, clear.
  FIRST_MOUNT = "    ok = formatted(Window),\n    Volume = volume(started(Window, read_write)),\n" \
                "    ok = cleared(erx_blk_window:clear_fresh(Window)),\n"

  # Each fault replaces one passage of a module; the case named in caught_by, run alone,
  # must fail.
  Seed = Data.define(:fault, :source, :anchor, :replacement, :caught_by)

  SEEDS = [
    Seed.new(fault: "the home rule answering the volume's root", source: LAYOUT,
             anchor: '        {ok, {Home, _Options}} -> {ok, {make, Home}};',
             replacement: '        {ok, {_Home, _Options}} -> {ok, {make, <<"/">>}};',
             caught_by: 'a_home_reaches_only_its_own_test'),
    Seed.new(fault: "the home rule answering the volume's root, so a second user reaches the first's home",
             source: LAYOUT,
             anchor: '        {ok, {Home, _Options}} -> {ok, {make, Home}};',
             replacement: '        {ok, {_Home, _Options}} -> {ok, {make, <<"/">>}};',
             caught_by: 'a_home_grant_never_leaves_its_root_test'),
    Seed.new(fault: 'a name holding a slash walked as one name', source: REQUEST,
             anchor: 'case binary:match(Name, [<<"/">>, <<0>>]) of',
             replacement: 'case binary:match(Name, [<<0>>]) of',
             caught_by: 'a_home_grant_never_leaves_its_root_test'),
    Seed.new(fault: "the apps rule answering the volume's root", source: LAYOUT,
             anchor: '        true -> {ok, {make, <<"/apps/", Name/binary, "/", Signer/binary>>}};',
             replacement: '        true -> {ok, {make, <<"/">>}};',
             caught_by: 'two_apps_reach_only_their_own_test'),
    Seed.new(fault: "a rooted grant keeping its tree's rules", source: GRANTS,
             anchor: '{ok, Root} -> {ok, {Root, #{}}};',
             replacement: '{ok, Root} -> {ok, {Root, Rules}};',
             caught_by: 'a_tree_reaches_only_its_own_test'),
    Seed.new(fault: "a grant's root path not walked", source: F2FS,
             anchor: 'names(Root) -> binary:split(Root, <<"/">>, [global, trim_all]).',
             replacement: 'names(_Root) -> [].',
             caught_by: 'a_state_tree_reaches_only_its_own_test'),
    Seed.new(fault: 'a failed window ask taken as no window, so /data is absent for the run', source: LAYOUT,
             anchor: "mounted(_Volume, {error, Reason}) ->\n    exit({data_mount, Reason}).",
             replacement: "mounted(Volume, {error, _Reason}) ->\n    erx_fs:outcome(Volume, none).",
             caught_by: 'a_failed_window_ask_ends_the_data_supervisor_test_'),
    Seed.new(fault: 'a mount step that formats on any failed mount', source: LAYOUT,
             anchor: 'recovery(_Role, _Mode, _Recovery) -> none.',
             replacement: 'recovery(_Role, _Mode, _Recovery) -> format.',
             caught_by: 'a_partition_without_a_volume_is_refused_and_written_nothing_test'),
    Seed.new(fault: 'the recovery option ignored on a failed mount', source: LAYOUT,
             anchor: 'recovery(data, read_write, format) -> format;',
             replacement: 'recovery(data, read_write, format) -> none;',
             caught_by: 'a_data_partition_that_fails_its_mount_is_formatted_under_the_option_test'),
    Seed.new(fault: 'the recovery option reaching the vault', source: LAYOUT,
             anchor: 'recovery(data, read_write, format) -> format;',
             replacement: 'recovery(_Role, read_write, format) -> format;',
             caught_by: 'the_option_formats_only_the_data_window_read_write_test'),
    Seed.new(fault: 'the recovery option reaching a trial boot', source: LAYOUT,
             anchor: 'recovery(data, read_write, format) -> format;',
             replacement: 'recovery(data, _Mode, format) -> format;',
             caught_by: 'the_option_formats_only_the_data_window_read_write_test'),
    Seed.new(fault: 'the recovery option formatting a volume that mounts', source: LAYOUT,
             anchor: '    case {started(Window, Mode), Recovery} of',
             replacement: '    case {case Recovery of format -> {error, seeded}; none -> started(Window, Mode) end, Recovery} of',
             caught_by: 'a_volume_that_mounts_is_not_formatted_under_the_option_test'),
    Seed.new(fault: "the recovery's warning after its first write", source: LAYOUT,
             anchor: '            logger:warning("storage: data partition does not mount',
             replacement: '            ok = formatted(Window), logger:warning("storage: data partition does not mount',
             caught_by: 'a_data_partition_that_fails_its_mount_is_formatted_under_the_option_test'),
    Seed.new(fault: 'the recovery clearing the fresh flag', source: LAYOUT,
             anchor: "            volume(started(Window, Mode));\n",
             replacement: "            Recovered = volume(started(Window, Mode)), _ = erx_blk_window:clear_fresh(Window), Recovered;\n",
             caught_by: 'a_data_partition_that_fails_its_mount_is_formatted_under_the_option_test'),
    Seed.new(fault: 'the make step left out after a format', source: LAYOUT,
             anchor: '                 read_write -> make_layout(?FS, Volume);',
             replacement: '                 read_write when Fresh -> ok; read_write -> make_layout(?FS, Volume);',
             caught_by: 'a_fresh_partition_is_formatted_mounted_and_laid_out_once_test'),
    # The clear seeds move the step's one clear, as a second clear would fail on the flag
    # the first cleared and end the step before the case's check is reached.
    Seed.new(fault: 'the flag cleared before the mount', source: LAYOUT,
             anchor: FIRST_MOUNT,
             replacement: "    ok = formatted(Window),\n    ok = erx_blk_window:clear_fresh(Window),\n" \
                          "    Volume = volume(started(Window, read_write)),\n",
             caught_by: 'a_fresh_partition_is_formatted_mounted_and_laid_out_once_test'),
    Seed.new(fault: 'the clear issued before the format', source: LAYOUT,
             anchor: FIRST_MOUNT,
             replacement: "    ok = erx_blk_window:clear_fresh(Window),\n    ok = formatted(Window),\n" \
                          "    Volume = volume(started(Window, read_write)),\n",
             caught_by: 'cuts_in_the_first_boot_end_in_a_whole_volume_test_'),
    # The format's plan written block by block, each phase ended by a flush, but with
    # the clear between the last phase's write, the superblock's first copy, and its flush.
    Seed.new(fault: "the clear issued between the format's last write and its flush", source: LAYOUT,
             anchor: FIRST_MOUNT,
             replacement: <<~'ERLANG',
               {ok, #{sectors := Sectors}} = erx_blk_window:info(Window),
               {ok, Phases} = erx_f2fs_format:plan(#{start => ?ERX_MEDIUM_DATA_START, sectors => Sectors},
                                                   #{version => 1, uuid => <<0:128>>, time => 0}),
               [begin
                    [ok = erx_blk_window:write(Window, Block * 8, Bytes) || {Block, Bytes} <- Phase],
                    ok = case Phase =:= lists:last(Phases) of
                             true -> erx_blk_window:clear_fresh(Window);
                             false -> ok
                         end,
                    ok = erx_blk_window:flush(Window)
                end || Phase <- Phases],
               Volume = volume(started(Window, read_write)),
             ERLANG
             caught_by: 'cuts_in_the_first_boot_end_in_a_whole_volume_test_'),
    Seed.new(fault: 'the volume handed its state as soon as it mounts, before the clear', source: LAYOUT,
             anchor: FIRST_MOUNT,
             replacement: "    ok = formatted(Window),\n    Volume = volume(started(Window, read_write)),\n" \
                          "    ok = erx_f2fs_volume:hand(whereis(?NAME), Volume),\n" \
                          "    ok = cleared(erx_blk_window:clear_fresh(Window)),\n",
             caught_by: 'no_request_is_answered_before_the_clear_test'),
    Seed.new(fault: 'a mount tried first on a fresh window', source: LAYOUT,
             anchor: '                     {true, read_write} -> first_mount(Window, Sectors);',
             replacement: '                     {true, read_write} -> case started(Window, read_write) of ' \
                          '{ok, Tried} -> Tried; _ -> first_mount(Window, Sectors) end;',
             caught_by: 'a_fresh_window_is_formatted_whatever_it_holds_test'),
    Seed.new(fault: 'a trial boot mounting read-write', source: LAYOUT,
             anchor: '        {ok, {trial, _Slot}} -> read_only;', replacement: '        {ok, {trial, _Slot}} -> read_write;',
             caught_by: 'a_trial_boot_mounts_read_only_test'),
    Seed.new(fault: 'boot words the parser refuses mounting read-write', source: LAYOUT,
             anchor: '        {error, bad_boot} -> read_only', replacement: '        {error, bad_boot} -> read_write',
             caught_by: 'a_trial_boot_mounts_read_only_test'),
    Seed.new(fault: 'a trial formatting a fresh partition', source: LAYOUT,
             anchor: '                 {true, read_only} -> refused(erofs);',
             replacement: '                 {true, read_only} -> first_mount(Window, Sectors);',
             caught_by: 'a_trial_boot_mounts_read_only_test'),
    Seed.new(fault: 'a failed clear taken as done, so the volume is handed its state', source: LAYOUT,
             anchor: "cleared({error, Reason}) ->\n    refused(Reason).",
             replacement: "cleared({error, _Reason}) ->\n    ok.",
             caught_by: 'a_failed_clear_ends_the_volume_test'),
    Seed.new(fault: 'the recovery formatting a volume whose reads failed', source: LAYOUT,
             anchor: '        {{error, {refused, eintegrity}}, format} ->', replacement: '        {{error, _}, format} ->',
             caught_by: 'a_mount_that_fails_its_reads_is_not_formatted_under_the_option_test'),
    Seed.new(fault: "the recovery formatting on any eintegrity, not the mount reader's alone", source: LAYOUT,
             anchor: '        {{error, {refused, eintegrity}}, format} ->',
             replacement: '        {{error, Reason}, format} when Reason =:= eintegrity; Reason =:= {refused, eintegrity} ->',
             caught_by: 'an_orphan_whose_freeing_fails_a_check_is_not_formatted_under_the_option_test'),
    Seed.new(fault: "the recovery formatting on a mount checkpoint's eintegrity", source: LAYOUT,
             anchor: '        {{error, {refused, eintegrity}}, format} ->',
             replacement: '        {{error, Reason}, format} when Reason =:= eintegrity; Reason =:= {refused, eintegrity} ->',
             caught_by: 'a_check_the_mount_checkpoint_fails_is_not_formatted_under_the_option_test'),
    Seed.new(fault: "a writer's rule classified as a failed check", source: VOLUME,
             anchor: "errno({sit, summary}) -> eio;", replacement: "errno({sit, summary}) -> eintegrity;",
             caught_by: 'a_writer_rule_the_mount_checkpoint_breaks_is_not_formatted_under_the_option_test'),
    Seed.new(fault: "a window shorter than its volume taken for a failed check", source: VOLUME,
             anchor: "errno({partition, short}) -> eio;", replacement: "errno({partition, short}) -> eintegrity;",
             caught_by: 'a_window_shorter_than_its_volume_is_not_formatted_under_the_option_test'),
    Seed.new(fault: "the format's phases written without their flushes", source: F2FS,
             anchor: "        none ->\n            case erx_blk_window:flush(Window) of",
             replacement: "        none ->\n            case ok of",
             caught_by: 'a_fresh_partition_is_formatted_mounted_and_laid_out_once_test'),
    Seed.new(fault: 'the format asking no admission, so a partition past the allowance is formatted and never mounts',
             source: F2FS,
             anchor: "            case erx_f2fs_format:admitted(Geometry, Allowance) of\n",
             replacement: "            case begin _ = Allowance, ok end of\n",
             caught_by: 'a_fresh_partition_past_the_allowance_is_refused_unwritten_test'),
    Seed.new(fault: 'the largest partition the format names one segment past what the mount admits', source: FORMAT,
             anchor: 'boundary(_Admits, Low, High) when High =:= Low + 1 -> Low;',
             replacement: 'boundary(_Admits, Low, High) when High =:= Low + 1 -> High;',
             caught_by: 'the_allowance_boundary_is_the_mounts_test_'),
    Seed.new(fault: "the data window asked for in the volume's start", source: LAYOUT,
             anchor: "    proc_lib:init_ack(Parent, {ok, self()}),\n    mounted(whereis(?NAME), erx_blk_service:window(data)).\n",
             replacement: "    Window = erx_blk_service:window(data),\n    proc_lib:init_ack(Parent, {ok, self()}),\n" \
                          "    mounted(whereis(?NAME), Window).\n",
             caught_by: 'the_data_start_waits_on_no_device_test'),
    Seed.new(fault: 'any volume end answering the freeze ok, a failed write claimed durable', source: LAYOUT,
             anchor: "        _ -> erx_f2fs_volume:checkpoint(Volume, \#{freeze => true})\n",
             replacement: "        _ -> case erx_f2fs_volume:checkpoint(Volume, \#{freeze => true}) of\n" \
                          "                 {error, eio} -> ok;\n                 Answer -> Answer\n             end\n",
             caught_by: 'a_freeze_of_an_ended_volume_with_a_window_answers_eio_test'),
    # The cuts booted through the partition process and the mount step together.
    Seed.new(fault: 'a partition fresh on its flag alone, which formats the volume a cut of the clear left',
             source: TABLE,
             anchor: '    [Role || Role <- Flags, maps:get(Role, Blocks, none) =:= Stamp].',
             replacement: '    [Role || Role <- Flags, is_map(Blocks), is_binary(Stamp)].',
             caught_by: 'every_cut_of_the_clear_boots_to_the_volume_made_test_'),
    Seed.new(fault: "the data window's clear dropping the vault's flag too", source: SERVICE,
             anchor: '    Left = Flags -- [Role],',
             replacement: '    Left = Flags -- [Role | Flags],',
             caught_by: 'every_cut_of_the_rewrite_boots_to_a_volume_at_the_grown_end_test_')
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  SEEDS.each_with_index do |seed, index|
    define_method(:"test_seeded_fault_#{index}_fails_its_case") do
      text = File.read(File.join(ROOT, seed.source))
      assert_equal 1, text.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      output, status = eunit({ seed.source => text.sub(seed.anchor, seed.replacement) }, only: seed.caught_by)
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_match(/#{Regexp.escape(seed.caught_by)}.*?(\*failed\*|unexpected termination)/m, output, seed.fault)
    end
  end

  private

  # Runs the layout's cases, or only the one named only, with the given sources replaced;
  # the output and status, under a 120 s deadline.
  # The volume is always compiled again with TEST, whose test hook lets a case answer the
  # mount checkpoint's plan; replaced may seed it.
  def eunit(replaced, only: nil)
    Dir.mktmpdir('erx-storage-data-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_files erx_blk erx_f2fs erx_storage], tests: TESTS,
                                replaced: { VOLUME => File.read(File.join(ROOT, VOLUME)) }.merge(LOG, replaced),
                                defines: %w[TEST])
      ErlangBuild.capture_eunit({ 'ERX_DEPS_LOCK' => LOCK }, 'gtimeout', '-k', '10', '120',
                                ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(ErlangBuild.eunit_spec([CASES], only)),
                                chdir: work, stdin_data: '')
    end
  end
end
