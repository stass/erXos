# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'fileutils'
require_relative '../fixtures/erlang_build'
require_relative '../fixtures/fat_volumes'
require_relative '../../tools/lib/erx/fsimg'

# Runs test/erlang/erx_media_volume_tests.erl, erx_media_tree_tests.erl and
# erx_media_volume_write_tests.erl, the EUnit cases of a medium's supervisor, reader and
# volume processes, of the media tree and of a volume's writes, against erx_media compiled
# from source on stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies), over
# the FAT16 and FAT32 volumes fsimg makes (FatVolumes), and seeds the faults
# docs/design-drives.md's host tests name for them, each in a run of the one case that
# must catch it.
class ErxMediaVolumeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # erx_files and erx_domain for the coordinator of the machine's end (erx_machine).
  APPLICATIONS = %w[erx erx_files erx_domain erx_fat erx_media].freeze
  MODULES = %w[erx_media_volume_tests erx_media_tree_tests erx_media_volume_write_tests].freeze
  # Helpers the suites call: erx_crash_run's fsck judge, erx_fault_plan for the window's
  # faults, fsimg's verify and its port, the EROFS reader's fixtures and their tree,
  # and the FAT checker's volume generator for a crafted volume.
  HELPERS = %w[erx_fat_alloc_tests erx_ram_window erx_crash_run erx_erofs_tests erx_fat_damage].freeze
  # The suites eunit runs.
  SUITES = MODULES.map { |name| "test/erlang/#{name}.erl" }.freeze
  # What the build compiles: the suites and the helpers they call.
  TESTS = (SUITES + HELPERS.map { |name| "test/erlang/#{name}.erl" } + ['test/erlang/apps/erx_wifi_fake_test/src/erx_fault_plan.erl']).freeze
  MEDIUM = 'erlang/apps/erx_media/src/erx_media_medium.erl'
  VOLUME = 'erlang/apps/erx_media/src/erx_media_volume.erl'
  PLAN = 'erlang/apps/erx_fat/src/erx_fat_plan.erl'
  DRIVE = 'erlang/apps/erx_media/src/erx_media_drive.erl'
  TREE = 'erlang/apps/erx_media/src/erx_media_tree.erl'
  FAT = 'erlang/apps/erx_fat/src/erx_fat.erl'
  FAT_DIR = 'erlang/apps/erx_fat/src/erx_fat_dir.erl'
  ALLOC = 'erlang/apps/erx_fat/src/erx_fat_alloc.erl'
  DURABILITY = 'erlang/apps/erx/src/erx_durability.erl'
  MACHINE = 'erlang/apps/erx_domain/src/erx_machine.erl'

  # caught_by is the failing line's case as eunit prints it; its leading name is the
  # test or generator function, the one case the fault's run runs.
  Fault = Data.define(:name, :path, :from, :to, :caught_by) do
    def catching_case = caught_by[/\A\w+/] || raise(ArgumentError, "#{name}: caught_by names no case")
  end

  # Each fault replaces one passage of a module; the case named in caught_by must fail.
  # The board's workload runs in its generator's one fun, which eunit names so.
  BOARD_CASE = 'the_boards_workload_leaves_no_lost_chain_test_/0-fun-0-'
  # The full batch's commits run in its generator's one fun, named so too.
  FULL_CASE = 'a_full_batch_commits_within_its_share_test_/0-fun-0-'
  # The 2,000-name listing runs in its generator's one fun.
  LISTING_CASE = 'a_directory_of_2000_long_names_is_listed_a_page_at_a_time_test_/0-fun-6-'
  FAULTS = [
    Fault.new(name: "a rewound listing that keeps its handle's end", path: TREE,
              from: "                {0, _} -> unknown;\n", to: '',
              caught_by: 'a_rewound_listing_sees_a_name_made_after_its_end_was_found_test'),
    Fault.new(name: "a listing's page cap removed", path: VOLUME,
              from: 'min(Max, ?ERX_MEDIA_LIST_ENTRIES)', to: 'Max',
              caught_by: LISTING_CASE),
    Fault.new(name: 'a heap word costed at four words, the young block alone', path: MEDIUM,
              from: 'heap_word => 4 * (1 + Phi) * Word', to: 'heap_word => 4 * Word',
              caught_by: FULL_CASE),
    Fault.new(name: "a batch's room of half the bound, not three eighths", path: VOLUME,
              from: 'erx_fat_alloc:room(Bound * 3 / 8, Costs)', to: 'erx_fat_alloc:room(Bound / 2, Costs)',
              caught_by: FULL_CASE),
    Fault.new(name: "a release that takes the whole room beside the batch's items", path: ALLOC,
              from: '    Budget = Bytes - Beside - (held(Alloc) - length(Waiting) * Chain),',
              to: '    Budget = Bytes + 0 * (Beside + Chain + length(Waiting)),',
              caught_by: FULL_CASE),
    Fault.new(name: "a write past a file's end that zeroes the gap itself", path: VOLUME,
              from: 'grown(Path, Target, Size, State) when Target > Size ->',
              to: 'grown(Path, Target, Size, State) when Target > Size + 16#7fffffff ->',
              caught_by: FULL_CASE),
    Fault.new(name: 'a sector image costed at its heap words alone', path: ALLOC,
              from: 'image => ceil(?SECTOR * Byte + Image * Word),', to: 'image => ceil(Image * Word),',
              caught_by: FULL_CASE),
    Fault.new(name: 'max_heap_size given media_volume_bytes as words unconverted', path: MEDIUM,
              from: '?ERX_MEDIA_VOLUME_BYTES div erlang:system_info(wordsize)', to: '?ERX_MEDIA_VOLUME_BYTES',
              caught_by: 'each_volume_runs_under_its_memory_bound_and_ends_alone_test'),
    Fault.new(name: 'a volume started as a permanent child', path: MEDIUM,
              from: 'start => {erx_media_volume, start_link, [Proxy, Volume]}, restart => temporary}',
              to: 'start => {erx_media_volume, start_link, [Proxy, Volume]}, restart => permanent}',
              caught_by: 'each_volume_runs_under_its_memory_bound_and_ends_alone_test'),
    Fault.new(name: "a volume's sectors read from the medium's start", path: VOLUME,
              from: '{ok, Lba} -> erx_media_medium:window(Proxy, {read, Lba, Count});',
              to: '{ok, _Lba} -> erx_media_medium:window(Proxy, {read, First, Count});',
              caught_by: 'each_volume_reads_at_its_own_place_test'),
    Fault.new(name: 'a failed flush taken as a medium that cannot flush', path: VOLUME,
              from: 'flushed({error, enotsup}, _Own) -> {ro, flush};',
              to: 'flushed({error, _}, _Own) -> {ro, flush};',
              caught_by: 'a_flush_decides_between_rw_ro_and_none_test'),
    Fault.new(name: 'a dirty flag cleared at mount with a finding behind it', path: VOLUME,
              from: 'behind_the_flag(_FindingOrRefusal) -> dirty.',
              to: 'behind_the_flag(_FindingOrRefusal) -> rw_once_clean.',
              caught_by: 'a_dirty_flag_with_a_lost_chain_behind_it_stays_read_only_test'),
    Fault.new(name: 'a dirty flag cleared on a volume the rule made read-only', path: VOLUME,
              from: 'flushed({error, enotsup}, _Own) -> {ro, flush};',
              to: 'flushed({error, enotsup}, Own) -> flushed(ok, Own);',
              caught_by: 'a_dirty_volume_read_only_for_another_reason_is_not_written_test'),
    Fault.new(name: 'the also condition removed', path: VOLUME,
              from: '{true, [Name | _]} -> {ro, {also, Name}};', to: '{true, [_Name | _]} -> flushed(Flush(), Own);',
              caught_by: 'the_rule_names_its_first_failing_condition_test'),
    Fault.new(name: 'a read-only mount not logged', path: VOLUME,
              from: 'log_mount(Volume, Outcome, erlang:monotonic_time(millisecond) - Started),',
              to: 'log_mount(Volume, Outcome#{mount := rw}, erlang:monotonic_time(millisecond) - Started),',
              caught_by: 'a_dirty_fat_volume_mounts_read_only_test'),
    Fault.new(name: "a read-only volume's status without its reason", path: TREE,
              from: 'Reason <- [erx_media_volume:ro_reason(Shown)], Reason =/= none]',
              to: 'Reason <- [erx_media_volume:ro_reason(Shown)], Reason =:= x]',
              caught_by: 'status_names_why_a_volume_is_read_only_test'),
    Fault.new(name: "the proxy's end leaving the medium's supervisor running", path: DRIVE,
              from: "    stop(Sup),\n    Held\#{table := Table", to: "    _ = Sup,\n    Held\#{table := Table",
              caught_by: 'the_drive_mounts_its_medium_at_the_ask_and_ends_it_with_its_proxy_test'),

    Fault.new(name: "status's values written without the field escape", path: TREE,
              from: 'erx_text:escape_field(iolist_to_binary(text(Value)))', to: 'iolist_to_binary(text(Value))',
              caught_by: 'status_escapes_what_the_medium_supplies_test'),
    Fault.new(name: 'the clean bit set in the FAT the server reads before its copies',
              path: 'erlang/apps/erx_fat/src/erx_fat_alloc.erl',
              from: '[{clean_mirrors, Mirrors}, {clean, Read}]', to: '[{clean, Read}, {clean_mirrors, Mirrors}]',
              caught_by: 'every_cut_of_a_removal_leaves_a_tree_that_reads_test_/0-fun-1- (fat16.img)'),
    Fault.new(name: "a failed volume's end not logged", path: VOLUME,
              from: 'logger:notice("erx_media: volume s~b ended: its commit failed: ~s", [Number, erx_report:reason_name(Why)]);',
              to: '_ = {Number, Why}, ok;',
              caught_by: 'a_commit_that_cannot_read_ends_the_volume_test'),
    Fault.new(name: 'a rename between two volumes taken as one within a volume', path: TREE,
              from: '_NewName, _Fs) when From =/= To ->', to: '_NewName, _Fs) when From =:= To ->',
              caught_by: 'exdev_is_decided_before_any_volume_is_asked_test'),
    Fault.new(name: "a qid path without its volume's mount number", path: VOLUME,
              from: '{(Mount bsl ?NODE_BITS) bor Next, State#{next := Next + 1}};',
              to: '{Next, State#{next := Next + 1}};',
              caught_by: 'two_mounts_are_distinct_test'),
    Fault.new(name: 'a request admitted after the finish', path: VOLUME,
              from: "answer_of(_Request, \#{finished := true} = State) ->\n    {{error, eio}, State};\n",
              to: '',
              caught_by: 'the_finish_answers_what_came_before_and_refuses_what_comes_after_test'),
    Fault.new(name: "an eject that leaves the medium's supervisor running", path: DRIVE,
              from: "    stop(Sup),\n    Held\#{table := Table", to: "    _ = Sup,\n    Held\#{table := Table",
              caught_by: 'eject_finishes_every_volume_then_ends_the_medium_test'),
    Fault.new(name: 'a waiting read admitted after the finish', path: VOLUME,
              from: "handle_info(?ERX_FS_WAIT({_Grant, Alias}, _Request), \#{finished := true} = State) ->\n" \
                    "    Alias ! ?ERX_FS_ANSWER(Alias, {error, eio}),\n    {noreply, State};\n",
              to: '',
              caught_by: 'the_finish_answers_what_came_before_and_refuses_what_comes_after_test'),
    Fault.new(name: "a step's flush dropped", path: PLAN,
              from: "            case Flush() of\n",
              to: "            case erlang:phash2(Flush) >= 0 andalso ok of\n",
              caught_by: 'round_trip_test_/0-fun-1- (fat16.img)'),
    Fault.new(name: "a batch written a sector a window request", path: VOLUME,
              from: 'answered(erx_fat_plan:sent(Writes, RunMax,', to: 'answered(erx_fat_plan:sent(Writes, 1 + 0 * RunMax,',
              caught_by: 'a_sequential_mib_reaches_the_window_in_runs_test_/0-fun-1- (fat16.img)'),
    Fault.new(name: 'the ownership check skipped at a writable mount', path: VOLUME,
              from: '{ok, ok} -> checked(Fat);',
              to: '{ok, ok} -> ok;',
              caught_by: 'a_crossed_chain_mounts_read_only_test'),
    Fault.new(name: "the ownership check's stack filled past its places", path: FAT,
              from: 'pushed(_Dir, _Parent, #{depth := Depth}) when Depth >= ?CHECK_PENDING_MAX ->',
              to: 'pushed(_Dir, _Parent, #{depth := Depth}) when Depth > ?CHECK_PENDING_MAX ->',
              caught_by: 'fat32_volumes_are_checked_within_the_memory_bound_test_/0-fun-2- (one past a full stack)'),
    # A FAT pass that lists each sector's entries and every sector's index over the whole FAT.
    Fault.new(name: "the ownership check's FAT pass building lists over the whole FAT", path: FAT,
              from: "fat_pass(Fat = #fat{clusters = Clusters}, Runs, Fun) ->\n    fat_pass(Fat, Runs, Fun, 2, Clusters + 2).",
              to: "fat_pass(Fat = #fat{read = Read, type = Type, fat_start = Start, clusters = Clusters}, Runs, Fun) ->\n" \
                  "    PerSector = ?SECTOR * 8 div Type,\n" \
                  "    lists:foreach(fun(Index) ->\n" \
                  "                          Values = [Entry band mask(Type) || <<Entry:Type/little>> <= " \
                  "run(Read, Start + Index, 1)],\n" \
                  "                          [Fun(Cluster, Value) || {Cluster, Value} <- " \
                  "lists:enumerate(Index * PerSector, Values),\n" \
                  "                                                  Cluster >= 2, Cluster < Clusters + 2]\n" \
                  "                  end, lists:seq(0, (Clusters + 1) div PerSector)),\n" \
                  '    fat_pass(Fat, Runs, Fun, Clusters + 2, Clusters + 2).',
              caught_by: 'fat32_volumes_are_checked_within_the_memory_bound_test_/0-fun-2- (8 GB)'),
    # A FAT pass that reads a sector a request: one round trip per FAT sector.
    Fault.new(name: "the ownership check's FAT pass reading a sector at a time", path: FAT,
              from: '    Count = min(Max, Last - Index + 1),',
              to: '    Count = min(Max, 1),',
              caught_by: 'the_fat_is_read_in_runs_test_/0-fun-4-'),
    # A directory walk that lists the sectors of its whole chain before it reads an entry.
    Fault.new(name: "a directory's chain listed whole before it is read", path: FAT,
              from: '    links_fold(Fat, data_cluster(Clusters, First), 1, Max, Fun, Acc, none).',
              to: "    {Listed, Total} = links_fold(Fat, data_cluster(Clusters, First), 1, Max,\n" \
                  "                                 fun(Sector, Entries, L) -> [{Sector, Entries} | L] end, [], none),\n" \
                  "    {lists:foldl(fun({Sector, Entries}, A) -> Fun(Sector, Entries, A) end, Acc, " \
                  "lists:reverse(Listed)), Total}.",
              caught_by: 'the_largest_directory_is_walked_within_the_memory_bound_test_/0-fun-8-'),
    Fault.new(name: 'the table counted in nodes, not holds', path: VOLUME,
              from: '    Holds = maps:fold(fun(_Path, {_Held, _Node, Holders}, Count) -> Count + map_size(Holders) end, 0, Nodes),',
              to: '    Holds = map_size(Nodes),',
              caught_by: 'a_grant_is_watched_only_while_it_holds_test_/0-fun-0-'),
    Fault.new(name: 'a grant watched past its last hold', path: VOLUME,
              from: '        #{Pid := Ref} when not Holding ->',
              to: '        #{Pid := Ref} when not Holding, false ->',
              caught_by: 'a_grant_is_watched_only_while_it_holds_test_/0-fun-0-'),
    Fault.new(name: "an open's hold kept as its caller's", path: VOLUME,
              from: 'new_hold() -> {self(), make_ref()}.',
              to: 'new_hold() -> self().',
              caught_by: 'an_opens_hold_is_its_handle_test'),
    Fault.new(name: "a dropped entry's holders still watched", path: VOLUME,
              from: '    lists:foldl(fun unwatched/2, State#{nodes := Rest}, maps:keys(Holders)).',
              to: '    _ = Holders, State#{nodes := Rest}.',
              caught_by: 'a_grant_is_watched_only_while_it_holds_test_/0-fun-0-'),
    Fault.new(name: "the table's share costed at a flat heap word", path: VOLUME,
              from: '    floor(Bound / 4 / (?HOLD_WORDS * Word)).',
              to: '    floor(Bound / 4 / (?HOLD_WORDS * Word)) * trunc(Word) div 8.',
              caught_by: 'the_table_holds_what_its_memory_share_holds_test_/0-fun-0-'),
    Fault.new(name: "a read's chain position not kept in the table", path: VOLUME,
              from: '{{ok, Bytes}, State#{nodes := Nodes#{Path := {Held, Reading, Holders}}}};',
              to: '{{ok, Bytes}, State};',
              caught_by: 'a_sequential_read_resumes_where_the_last_one_reached_test'),
    Fault.new(name: "a removed file's key kept", path: VOLUME,
              from: 'State#{places := maps:remove(Key, Places), nodes := Nodes#{Path := {removed, Node, Holders}}};',
              to: 'State#{places := Places, nodes := Nodes#{Path := {removed, Node, Holders}}};',
              caught_by: 'a_removed_files_place_leads_to_no_path_test'),
    Fault.new(name: "a removed file's chain released while fids name it", path: VOLUME,
              from: 'State#{places := maps:remove(Key, Places), nodes := Nodes#{Path := {removed, Node, Holders}}};',
              to: 'released(Node, State#{places := maps:remove(Key, Places), nodes := Nodes#{Path := {removed, Node, Holders}}});',
              caught_by: 'a_removed_file_lives_by_its_fids_test'),
    # The board's small files are removed by name with no fid on them: their chains are
    # released by this clause alone, so dropping it leaves 200 lost chains at the finish.
    Fault.new(name: "a removed file no fid names keeps its chain", path: VOLUME,
              from: "        \#{} ->\n            released(Node, State)\n",
              to: "        \#{} ->\n            State\n",
              caught_by: BOARD_CASE),
    Fault.new(name: 'a freezing checkpoint answered without the freeze', path: DURABILITY,
              from: "        freeze ->\n            Answer = Freeze(),",
              to: "        freeze ->\n            Answer = element(1, {ok, Freeze}),",
              caught_by: 'the_freezing_checkpoint_leaves_an_unsynced_change_on_the_medium_test'),
    Fault.new(name: "the ordered end's step 2 skipped", path: MACHINE,
              from: 'after freeze(Durability) end', to: 'after ok end',
              caught_by: 'the_ordered_end_freezes_the_media_before_the_stop_test'),
    Fault.new(name: 'the freeze leaves the mount counter open', path: DRIVE,
              from: "    ok = erx_media_volume:freeze_mounts(),\n", to: '',
              caught_by: 'nothing_mounts_after_the_freeze_test'),
    Fault.new(name: 'a raw process started after the freeze', path: DRIVE,
              from: '        true -> {error, erofs};', to: '        true -> new_raw(Held);',
              caught_by: 'no_raw_access_starts_after_the_freeze_test'),
    Fault.new(name: "an EROFS volume's block source handed the volume's placed read", path: VOLUME,
              from: 'blocks => erx_media_blocks:source(medium_read(Proxy), Volume, RunMax)}',
              to: 'blocks => erx_media_blocks:source(fun(First, Count) -> read_run(Proxy, Volume, First, Count) end, ' \
                  'Volume, RunMax)}',
              caught_by: 'an_erofs_stick_is_served_read_only_from_its_root_test'),
    Fault.new(name: "a drive's EROFS tree made without links", path: 'erlang/apps/erx_media/src/erx_media_erofs.erl',
              from: '-define(KINDS, [directory, regular, symlink]).', to: '-define(KINDS, [directory, regular]).',
              caught_by: 'an_erofs_stick_is_served_read_only_from_its_root_test'),
    Fault.new(name: "an EROFS listing that looks each entry's name up again", path: 'erlang/apps/erx_files/src/erx_erofs_tree.erl',
              from: '{ok, Entries} -> {ok, [entry(Entry, Tree) || Entry <- Entries]};',
              to: '{ok, Entries} -> {ok, [entry(Entry, Tree) || {Name, _, _} = Entry <- Entries, ' \
                  '{ok, _} <- [info({Dir, [Name]}, Tree)]]};',
              caught_by: 'an_erofs_listing_reads_its_directory_once_test'),
    # A setattr record names only the attributes it changes; a chmod names no size.
    Fault.new(name: "a FAT change that takes a size it was not given as 0", path: TREE,
              from: '{ok, maps:get(size, Changes, none), ', to: '{ok, maps:get(size, Changes, 0), ',
              caught_by: 'a_chmod_through_the_grant_changes_only_the_mode_test'),
    # A directory's path is its cluster's, which any entry may name.
    Fault.new(name: 'a held directory taken at any entry that names its cluster', path: VOLUME,
              from: '{named, Held, _} -> erx_fat:at(Held) =:= erx_fat:at(Found) orelse refuse(enoent);',
              to: '{named, _Held, _} -> true;',
              caught_by: 'two_entries_lead_to_no_held_directory_test'),
    # A cluster no hold keeps may be another file's data by now.
    Fault.new(name: 'a change in a directory no hold names', path: VOLUME,
              from: "        \#{Path := {named, Node, _}} -> Node;\n        \#{} -> refuse(enoent)\n",
              to: "        \#{Path := {named, Node, _}} -> Node;\n        \#{} -> erx_fat:directory({dir, Path band (1 bsl 40 - 1) - 1})\n",
              caught_by: 'a_directory_has_one_path_held_or_not_test')
  ].freeze

  def self.images
    @images ||= Dir.mktmpdir('erx-media-volume-images').tap do |directory|
      FatVolumes.write(directory, root: ROOT)
      Minitest.after_run { FileUtils.rm_rf(directory) }
    end
  end

  def test_the_cases_pass
    output, status = FatVolumes.with_second_opinion('erx_media_volume', root: ROOT) do |second|
      eunit({}, ErlangBuild.eunit_spec(SUITES), second: second)
    end
    assert status.success?, output
  end

  FAULTS.each_with_index do |fault, index|
    define_method(:"test_seeded_fault_#{index}_is_caught") do
      original = File.read(File.join(ROOT, fault.path))
      assert_equal 1, original.scan(fault.from).size, "#{fault.name}: passage not found once"
      output, status = eunit({ fault.path => original.sub(fault.from) { fault.to } },
                             ErlangBuild.eunit_spec(SUITES, fault.catching_case))
      refute status.success?, "#{fault.name}: the tests passed\n#{output}"
      assert_match(/#{Regexp.escape(fault.caught_by)}\.\.\.(?:(?!erx_media_\w+_tests: ).)*?\*failed\*/m,
                   output, fault.name)
    end
  end

  private

  # Compiles the applications with the replaced module texts, and TESTS, and runs spec
  # (ErlangBuild.eunit_spec's text): every case of SUITES in the clean run, the one case
  # that must catch the fault in a fault's run. second is Erx::FatSecondOpinion's
  # environment, or none.
  def eunit(replaced, spec, second: { 'ERX_FAT_KEEP' => nil })
    Dir.mktmpdir('erx-media-volume-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      env = { 'ERX_FAT_IMAGES' => self.class.images, 'ERX_EROFS_FIXTURES' => File.join(ROOT, 'test/fixtures/erofs'),
              'ERX_FSIMG' => Erx::Fsimg.locate(root: ROOT), **second }
      ErlangBuild.capture_eunit(env,
                                'gtimeout', '-k', '10', '900', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end
