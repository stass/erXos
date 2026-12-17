# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# F2FS's volume state and checkpoint plan, erx_f2fs_core's state, erx_f2fs_sit and erx_f2fs_plan
# (docs/design-f2fs.md, "The volume state", "The SIT in memory", "Checkpoints" and "Read-write
# mounts: the mount checkpoint"): their EUnit cases on stock's emulator (ERX_ERL and ERX_ERLC) over the fresh
# volumes and the corpus images the fetch step put under build/third_party, then the same
# cases against a tree with one seeded fault each, which must fail the case named for it.
class ErxF2fsPlanTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORE = 'erlang/apps/erx_f2fs/src/erx_f2fs_core.erl'
  PLAN = 'erlang/apps/erx_f2fs/src/erx_f2fs_plan.erl'
  REQUEST = 'erlang/apps/erx_f2fs/src/erx_f2fs_request.erl'
  MOUNT = 'erlang/apps/erx_f2fs/src/erx_f2fs_mount.erl'
  SIT = 'erlang/apps/erx_f2fs/src/erx_f2fs_sit.erl'
  TESTS = %w[test/erlang/erx_f2fs_plan_tests.erl test/erlang/erx_f2fs_sit_tests.erl test/erlang/erx_f2fs_cached.erl
             test/erlang/erx_f2fs_corpus.erl].freeze
  CORPUS = File.join(ROOT, 'build/third_party')
  LOCK = File.join(ROOT, 'deps.lock')
  FAILED = /failed/

  Seed = Data.define(:fault, :file, :anchor, :replacement, :case_name)

  SEEDS = [
    Seed.new(fault: 'the NAT lookup encoding a dirty node', file: CORE,
             anchor: "node_form(\#{dirty := Dirty}, Nid, Ino, _Blocks) when is_map_key(Nid, Dirty) ->\n" \
                     "    Value = maps:get(Nid, Dirty),\n" \
                     "    require(node_ino(Value) =:= Ino, {nat, owner}),\n" \
                     "    value_form(Value);\n",
             replacement: "node_form(\#{dirty := Dirty, superblock := Super}, Nid, Ino, _Blocks) when is_map_key(Nid, Dirty) ->\n" \
                          "    Value = maps:get(Nid, Dirty),\n" \
                          "    require(node_ino(Value) =:= Ino, {nat, owner}),\n" \
                          "    _ = value_form(Value),\n" \
                          "    ok(erx_f2fs_codec:node(Super, encode_node(Super, Value)));\n",
             case_name: 'a_dirty_node_is_read_as_its_value_test'),
    Seed.new(fault: "the dirty node's allocation reading the epoch", file: PLAN,
             anchor: "    Next = lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(State1)),\n",
             replacement: "    Next = lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(State1)),\n" \
                          "    _ = erx_f2fs_core:epoch(State1),\n",
             case_name: 'a_checkpoint_reads_the_epoch_once_test_'),
    Seed.new(fault: 'a section added to the free set before its commit', file: CORE,
             anchor: "        true -> valid_bit(State, Address, 0, none);\n",
             replacement: '        true -> #state{volume = #{superblock := #{main_blkaddr := M, segs_per_sec := SS}}} = ' \
                          "S1 = valid_bit(State, Address, 0, none),\n" \
                          '                S1#state{free = ordsets:add_element((Address - M) div ' \
                          "?BLOCKS_PER_SEG div SS, S1#state.free)};\n",
             case_name: 'a_dirty_dentry_block_goes_to_the_warm_data_log_test'),
    Seed.new(fault: "the checkpoint's last block written before its tables' flush", file: PLAN,
             anchor: '        {ok, [Phase1, [{Last, Copy}]], ',
             replacement: '        {ok, [lists:keysort(1, [{Last, Copy} | Phase1])], ',
             case_name: 'set_node_keeps_every_count_a_node_is_in_test_'),
    Seed.new(fault: "set_node's free of an inode leaving its nid pending without the retirement test", file: CORE,
             anchor: 'freed_nid(State, Ino, Ino, Blocks) ->',
             replacement: 'freed_nid(State, Ino, Ino, Blocks) when Ino < 0 ->',
             case_name: 'an_inode_freed_through_set_node_retires_its_nid_test'),
    Seed.new(fault: 'a step no life could serve spent while any nid is retired', file: CORE,
             anchor: '        Held when Held + Retired >= Need -> spent;',
             replacement: '        _Held when Retired > 0 -> spent;',
             case_name: 'a_step_no_life_could_serve_answers_enospc_test'),
    Seed.new(fault: 'set_node not counting i_blocks', file: CORE,
             anchor: '                    _ -> count(State2, Ino, Delta, Counts)',
             replacement: '                    _ -> count(State2, none, Delta, Counts)',
             case_name: 'set_node_keeps_every_count_a_node_is_in_test_'),
    Seed.new(fault: 'a mount reading only the first segment of the section', file: CORE,
             anchor: 'end, Main + Sec * S * ?BLOCKS_PER_SEG, lists:seq(Sec * S, Sec * S + S - 1)).',
             replacement: 'end, Main + Sec * S * ?BLOCKS_PER_SEG, [Sec * S]).',
             case_name: 'a_log_resumes_past_the_durable_blocks_of_its_whole_section_test'),
    Seed.new(fault: 'a log resuming in a segment of another type without entering it', file: CORE,
             anchor: '                #{type := Type} when NextSegno =:= Segno -> put_log(State, Type, Next);',
             replacement: '                #{} when NextSegno =:= Segno -> put_log(State, Type, Next);',
             case_name: 'a_log_resumed_in_a_segment_of_another_type_gives_it_its_own_test_'),
    Seed.new(fault: "an old block's valid bit cleared without its summary's confirmation", file: CORE,
             anchor: '                Cleared = case not real(Old) orelse confirms(State, Old, Owner, Index, Blocks) of',
             replacement: '                Cleared = case not real(Old) orelse is_boolean(confirms(State, Old, Owner, Index, Blocks)) of',
             case_name: 'set_slot_clears_only_what_the_summary_confirms_test_'),
    Seed.new(fault: 'a write admitted one block past the space the volume offers', file: CORE,
             anchor: '    case After > max(Before, erx_f2fs_mount:offered(Volume)) of',
             replacement: '    case After > max(Before, erx_f2fs_mount:offered(Volume)) + 1 of',
             case_name: 'a_write_stays_within_the_space_the_volume_offers_test_'),
    Seed.new(fault: 'a volume past its space refused a rewrite', file: CORE,
             anchor: '    case After > max(Before, erx_f2fs_mount:offered(Volume)) of',
             replacement: '    case After > max(Before - Before, erx_f2fs_mount:offered(Volume)) of',
             case_name: 'a_write_stays_within_the_space_the_volume_offers_test_'),
    Seed.new(fault: "an epoch's charge one block short", file: CORE,
             anchor: '#{nodes => map_size(Nodes), file_blocks => map_size(FileBlocks), chain => Chain}.',
             replacement: '#{nodes => max(0, map_size(Nodes) - 1), file_blocks => map_size(FileBlocks), chain => Chain}.',
             case_name: 'need_is_what_a_checkpoint_and_a_mount_after_its_cut_take_test_'),
    Seed.new(fault: "an epoch's charge leaving out its dentry blocks", file: CORE,
             anchor: '#{nodes => map_size(Nodes), file_blocks => map_size(FileBlocks), chain => Chain}.',
             replacement: '#{nodes => map_size(Nodes), file_blocks => 0 * map_size(FileBlocks), chain => Chain}.',
             case_name: 'the_charge_stays_within_a_segment_and_bounds_the_walk_test'),
    Seed.new(fault: 'a step classified as a cleaning step', file: CORE,
             anchor: 'margin(step) -> ?CLEANING_SECTIONS;',
             replacement: 'margin(step) -> 0;',
             case_name: 'the_room_rule_leaves_need_and_two_more_for_a_step_test'),
    Seed.new(fault: 'need leaving out the mount after a cut', file: PLAN,
             anchor: '    min(Free + 1, max(Running, Mount)).',
             replacement: '    min(Free + 1, max(Running, 0 * Mount)).',
             case_name: 'need_is_what_a_checkpoint_and_a_mount_after_its_cut_take_test_'),
    Seed.new(fault: "the chain's bound taken as the charge's, the record node's share dropped", file: PLAN,
             anchor: 'recorded_nodes() -> erx_f2fs_core:charge_bound() div record_charge(1, false).',
             replacement: 'recorded_nodes() -> erx_f2fs_core:charge_bound().',
             case_name: 'the_chain_bound_is_the_most_one_node_records_an_epoch_takes_test'),
    Seed.new(fault: "the walk's bound one past the charge's", file: MOUNT,
             anchor: 'walk_blocks() -> erx_f2fs_core:charge_bound().',
             replacement: 'walk_blocks() -> erx_f2fs_core:charge_bound() + 1.',
             case_name: 'the_charge_stays_within_a_segment_and_bounds_the_walk_test'),
    Seed.new(fault: "a read-write volume's statfs counting the last checkpoint's blocks", file: REQUEST,
             anchor: 'true -> {erx_f2fs_mount:offered(Volume), maps:get(counts, Volume)};',
             replacement: 'true -> {erx_f2fs_mount:offered(Volume), Header};',
             case_name: 'set_slot_clears_only_what_the_summary_confirms_test_'),
    Seed.new(fault: 'a truncate stopping one slot short when the last held address ends in zero bytes', file: CORE,
             anchor: 'Used = max(From, (byte_size(Words) - Trailing + 3) div 4),',
             replacement: 'Used = max(From, (byte_size(Words) - Trailing) div 4),',
             case_name: 'a_truncate_visits_only_the_held_slots_past_the_cut_test'),
    Seed.new(fault: 'a slot given NULL_ADDR keeping its dirty block', file: CORE,
             anchor: '    State#state{blocks = maps:remove(Slot, FileBlocks)};',
             replacement: '    State#state{blocks = FileBlocks};',
             case_name: 'null_addr_in_a_slot_drops_its_dirty_block_test'),
    Seed.new(fault: 'UMOUNT set on an ordinary checkpoint', file: PLAN,
             anchor: '                               ordinary -> 0;',
             replacement: '                               ordinary -> ?ERX_F2FS_CP_UMOUNT;',
             case_name: 'an_unmount_checkpoint_carries_umount_and_the_node_summaries_test_'),
    Seed.new(fault: "the bound of 2^32 epochs a mount admits removed", file: CORE,
             anchor: '  when (Version - Mounted) band (1 bsl 64 - 1) >= 1 bsl 32 ->',
             replacement: '  when (Version - Mounted) band (1 bsl 64 - 1) >= 1 bsl 64 ->',
             case_name: 'a_mounts_life_is_spent_at_2_to_the_32_epochs_test'),
    Seed.new(fault: "a life's epochs counted from the mounted version, not the one after it", file: CORE,
             anchor: '    (Version - Mounted - 1) band 16#ffffffff.',
             replacement: '    (Version - Mounted) band 16#ffffffff.',
             case_name: 'a_freed_generation_the_last_epoch_gives_retires_its_nid_test'),
    Seed.new(fault: "a retired nid below the scan's cursor left pending for the commit", file: CORE,
             anchor: "retired(#state{nid_cursor = Cursor, retired = Count} = State, Ino) when Ino < Cursor ->\n    State#state{retired = Count + 1};",
             replacement: "retired(#state{nid_cursor = Cursor, retired = Count, pending = Pending} = State, Ino) when Ino < Cursor ->\n    State#state{retired = Count + 1, pending = gb_sets:add(Ino, Pending)};",
             case_name: 'a_freed_generation_the_last_epoch_gives_retires_its_nid_test'),
    Seed.new(fault: 'a file of several links takes a record', file: PLAN,
             anchor: '    Record = Regular andalso not Inline andalso Links =:= 1 andalso',
             replacement: '    Record = Regular andalso not Inline andalso Links >= 1 andalso',
             case_name: 'each_route_the_design_sends_to_a_checkpoint_takes_one_test_'),
    Seed.new(fault: 'the record decision\'s rename fact ignored', file: CORE,
             anchor: '    State4 = noted(inserted(State3, NewDir, NewName, Ino, Type, Time, Blocks), Ino, names_changed),',
             replacement: '    State4 = inserted(State3, NewDir, NewName, Ino, Type, Time, Blocks),',
             case_name: 'each_fact_is_kept_where_its_change_is_made_test_'),
    Seed.new(fault: 'a node a record wrote left dirty', file: CORE,
             anchor: 'noted(State#state{nodes = maps:without(Nids, Nodes),',
             replacement: 'noted(State#state{nodes = maps:without(Nids -- Nids, Nodes),',
             case_name: 'a_record_writes_the_commit_block_over_its_pre_image_and_leaves_the_file_clean_test'),
    Seed.new(fault: "an SIT entry's update copying the whole table", file: SIT,
             anchor: "     setelement(Chunk, Chunks, setelement(Segno rem ?CHUNK + 1, element(Chunk, Chunks), Entry))}.\n",
             replacement: "     element(3, from_list(tuple_to_list(setelement(Segno + 1, list_to_tuple(to_list(Sit)), Entry))))}.\n",
             case_name: 'a_valid_bit_change_copies_a_chunk_of_the_sit_not_the_table_test_'),
    Seed.new(fault: "the room rule's need allocating the epoch's blocks one by one", file: PLAN,
             anchor: "    Running = erx_f2fs_core:taken(State, ?WARM_DATA, Files) + " \
                     "erx_f2fs_core:taken(State, ?WARM_NODE, Nodes),\n",
             replacement: "    {ok, _, WithDentries} = erx_f2fs_core:allocate(State, ?WARM_DATA, Files),\n" \
                          "    {ok, _, Placed} = erx_f2fs_core:allocate(WithDentries, ?WARM_NODE, Nodes),\n" \
                          "    Running = Free - erx_f2fs_core:free_count(Placed),\n",
             case_name: 'room_check_counts_the_epoch_and_allocates_no_block_test_'),
    Seed.new(fault: 'a drain ordered by owner nid, not by file', file: CORE,
             anchor: '    Ordered = [{{Ino, node_offset(Node), Index, Nid}, {Slot,',
             replacement: '    Ordered = [{{Nid, Index}, {Slot,',
             case_name: 'a_drain_writes_dirty_file_blocks_in_file_order_test'),
    Seed.new(fault: 'a drained block left dirty', file: CORE,
             anchor: '                Placed#state{blocks = maps:remove({Owner, Index}, FileBlocks)}',
             replacement: '                Placed#state{blocks = FileBlocks}',
             case_name: 'a_drain_writes_dirty_file_blocks_in_file_order_test'),
    Seed.new(fault: "every drained block given the dentry block's kind", file: PLAN,
             anchor: '     maps:from_list([{Address, Kind} || {Address, Kind, _Value} <- Placed]), State}.',
             replacement: '     maps:from_list([{Address, dentry} || {Address, _Kind, _Value} <- Placed]), State}.',
             case_name: 'a_checkpoint_writes_dirty_data_in_its_first_phase_test'),
    Seed.new(fault: "a record's data blocks written in its second phase", file: PLAN,
             anchor: "                true -> {ok, [lists:keysort(1, [{Commit, pre_image(CommitBlock)} | Runs ++ DnodeWrites]),\n" \
                     '                              [{Commit, CommitBlock}]], Kinds, Recorded1};',
             replacement: "                true -> {ok, [lists:keysort(1, [{Commit, pre_image(CommitBlock)} | DnodeWrites]),\n" \
                          '                              lists:keysort(1, [{Commit, CommitBlock} | Runs])], Kinds, Recorded1};',
             case_name: 'a_record_carries_its_files_dirty_data_in_its_first_phase_test'),
    Seed.new(fault: "an fsync's blocks leaving out the data its record drains", file: CORE,
             anchor: '                  blocks => Valid + Allocated + Drained,',
             replacement: '                  blocks => Valid + Allocated,',
             case_name: 'a_record_carries_its_files_dirty_data_in_its_first_phase_test'),
    Seed.new(fault: "a read taking a written slot's address before its dirty value", file: CORE,
             anchor: '        #{Key := Value} -> dirty_form(Kind, Value);',
             replacement: '        #{Key := Value} when element(3, Slot) =:= ?ERX_F2FS_NEW_ADDR -> dirty_form(Kind, Value);',
             case_name: 'a_read_answers_dirty_blocks_before_their_addresses_test'),
    Seed.new(fault: 'a new node made holding its words as a list beside its block', file: CORE,
             anchor: 'put_node(State1, Nid, {Kind, <<0:(Width * 32)>>, Footer})',
             replacement: 'put_node(State1, Nid, {Kind, <<0:(Width * 32)>>, Footer#{words => lists:duplicate(Width, 0)}})',
             case_name: 'the_dirty_states_counted_bytes_bound_its_memory_test'),
    Seed.new(fault: "the dirty state's share leaving out its NAT entries", file: CORE,
             anchor: 'nat_entries => map_size(Nat),',
             replacement: 'nat_entries => 0 * map_size(Nat),',
             case_name: 'the_dirty_states_share_counts_nat_entries_and_summaries_test'),
    Seed.new(fault: "the dirty state's share leaving out the unpublished summaries", file: CORE,
             anchor: 'summaries => map_size(maps:without(LogSegments, Summaries))}.',
             replacement: 'summaries => 0 * map_size(maps:without(LogSegments, Summaries))}.',
             case_name: 'the_dirty_states_share_counts_nat_entries_and_summaries_test'),
    Seed.new(fault: "an epoch's charge leaving out its data blocks", file: CORE,
             anchor: '#{nodes => map_size(Nodes), file_blocks => map_size(FileBlocks), chain => Chain}.',
             replacement: '#{nodes => map_size(Nodes), file_blocks => map_size(maps:filter(fun(_, {Kind, _}) -> Kind =/= data end, FileBlocks)), ' \
                          'chain => Chain}.',
             case_name: 'the_charge_stays_within_a_segment_and_bounds_the_walk_test'),
    Seed.new(fault: "a record's room checked before its nodes take their section", file: PLAN,
             anchor: 'case erx_f2fs_core:room(Recorded1, step) of',
             replacement: 'case erx_f2fs_core:room(Drained, step) of',
             case_name: 'a_record_crossing_both_logs_section_ends_takes_two_sections_test'),
    Seed.new(fault: "the room rule's need counting the dentry blocks alone", file: PLAN,
             anchor: 'taken(State, ?WARM_DATA, Files)',
             replacement: 'taken(State, ?WARM_DATA, length(erx_f2fs_core:file_blocks(State, all)) - ' \
                          'length(erx_f2fs_core:file_blocks(State, data)))',
             case_name: 'need_counts_what_the_allocator_and_the_mount_take_test_'),
    Seed.new(fault: "a file's blocks drained in its owners' nid order", file: CORE,
             anchor: '    Ordered = [{{Ino, node_offset(Node), Index, Nid}, {Slot,',
             replacement: '    Ordered = [{{Ino, Nid, Index}, {Slot,',
             case_name: 'a_drain_follows_file_order_through_a_files_node_tree_test'),
    Seed.new(fault: 'a drain joining each block onto its run', file: PLAN,
             anchor: '{[{First, join([Value || {_Address, _Kind, Value} <- Run])}',
             replacement: '{[{First, << <<(join([Value]))/binary>> || {_Address, _Kind, Value} <- Run >>}',
             case_name: 'a_drain_joins_each_run_once_test'),
    Seed.new(fault: "a freed node's dirty file blocks kept", file: CORE,
             anchor: 'blocks = maps:filter(fun({Owner, _}, _) -> Owner =/= Nid end, FileBlocks)}.',
             replacement: 'blocks = FileBlocks}.',
             case_name: 'a_truncate_drops_the_dirty_blocks_it_cuts_off_test'),
    Seed.new(fault: "a cleared slot's dirty file block kept", file: CORE,
             anchor: '    State#state{blocks = maps:remove(Slot, FileBlocks)};',
             replacement: '    State#state{blocks = FileBlocks};',
             case_name: 'a_truncate_drops_the_dirty_blocks_it_cuts_off_test'),
    # The write's step leaving a clean direct node that holds an address clean, the block
    # held beside it, so only the drain's set_slot/5 would make the node dirty.
    Seed.new(fault: 'the node holding a slot made dirty at the drain instead of at the write', file: CORE,
             anchor: '    put_block(State, {Owner, Index}, {Kind, Bytes}).',
             replacement: '    case value_slot(maps:get(Owner, State#state.nodes), Index) =/= ?ERX_F2FS_NULL_ADDR ' \
                          "andalso Owner =/= Ino andalso not is_map_key(Owner, State0#state.nodes) of\n" \
                          "        true -> #state{blocks = Held} = State0, State0#state{blocks = Held\#{{Owner, Index} => {Kind, Bytes}}};\n" \
                          "        false -> put_block(State, {Owner, Index}, {Kind, Bytes})\n" \
                          '    end.',
             case_name: 'an_overwrite_under_a_clean_direct_node_dirties_it_in_its_step_test'),
    Seed.new(fault: "a hole's slot left NULL_ADDR under its dirty block", file: CORE,
             anchor: "            ?ERX_F2FS_NULL_ADDR ->\n" \
                     "                moved(State0, Owner, Index, {?ERX_F2FS_NULL_ADDR, ?ERX_F2FS_NULL_ADDR},\n" \
                     "                      {?ERX_F2FS_NEW_ADDR, none});\n",
             replacement: "            ?ERX_F2FS_NULL_ADDR ->\n                State0;\n",
             case_name: 'a_put_block_over_a_hole_gives_its_slot_new_addr_test'),
    Seed.new(fault: "a commit's candidates leaving out the sections the last commit withheld", file: CORE,
             anchor: '    Candidates = ordsets:union(Withheld, lists:usort([Segno div S || Segno <- erx_f2fs_sit:changed(Sit)])),',
             replacement: '    Candidates = lists:usort([Segno div S || Segno <- erx_f2fs_sit:changed(Sit)]), _ = Withheld,',
             case_name: 'the_free_set_and_count_are_the_recount_after_every_commit_test_'),
    Seed.new(fault: "a commit's candidates leaving out the lowest section the epoch changed", file: CORE,
             anchor: '    Candidates = ordsets:union(Withheld, lists:usort([Segno div S || Segno <- erx_f2fs_sit:changed(Sit)])),',
             replacement: '    Candidates = ordsets:union(Withheld, case lists:usort([Segno div S || Segno <- erx_f2fs_sit:changed(Sit)]) of ' \
                          '[] -> []; [_ | Secs] -> Secs end),',
             case_name: 'the_free_set_and_count_are_the_recount_after_every_commit_test_'),
    Seed.new(fault: "the SIT's count of empty entries not updated by a put", file: SIT,
             anchor: '    {Empty + no_valid_block(Valid) - no_valid_block(Was),',
             replacement: '    {Empty + 0 * (no_valid_block(Valid) - no_valid_block(Was)),',
             case_name: 'the_free_set_and_count_are_the_recount_after_every_commit_test_'),
    Seed.new(fault: 'a put that empties its segment leaving the segment unrecorded', file: SIT,
             anchor: '     ordsets:add_element(Segno, Changed),',
             replacement: '     case Valid of 0 -> Changed; _ -> ordsets:add_element(Segno, Changed) end,',
             case_name: 'the_free_set_and_count_are_the_recount_after_every_commit_test_'),
    Seed.new(fault: 'a put that leaves valid blocks in its segment leaving the segment unrecorded', file: SIT,
             anchor: '     ordsets:add_element(Segno, Changed),',
             replacement: '     case Valid of 0 -> ordsets:add_element(Segno, Changed); _ -> Changed end,',
             case_name: 'the_free_set_and_count_are_the_recount_after_every_commit_test_')
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      text = File.read(File.join(ROOT, seed.file))
      assert_equal 1, text.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      output, status = eunit({ seed.file => text.sub(seed.anchor) { seed.replacement } }, only: seed.case_name)
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_match FAILED, output, seed.fault
    end
  end

  private

  # Runs the EUnit cases against erx and erx_f2fs with the given sources replaced; the
  # output and status.
  def eunit(replaced, only: nil)
    Dir.mktmpdir('erx-f2fs-plan-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_blk erx_f2fs], tests: TESTS, replaced: replaced)
      spec = ErlangBuild.eunit_spec(TESTS, only)
      ErlangBuild.capture_eunit({ 'ERX_F2FS_CORPUS' => CORPUS, 'ERX_DEPS_LOCK' => LOCK }, 'gtimeout', '-k', '10', '900',
                                ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end
