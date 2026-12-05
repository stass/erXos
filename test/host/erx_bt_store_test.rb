# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_bt_store_tests.erl, the cases of the Bluetooth store: erx_bt_state's
# layout, erx_bt_state_file and erx_bt_store against a scripted backend, compiled from
# source on stock's emulator (ERX_ERL and ERX_ERLC) with erx_bytes's host stand-in. Then
# each seeded fault of docs/design-bluetooth.md, "Host tests of the cores", and of the
# store's own checks, applied to a copy of its module, must fail the case named for it,
# which alone is run, not the whole module.
class ErxBtStoreTest < Minitest::Test
  APPLICATIONS = %w[erx_bt].freeze
  TESTS = %w[test/erlang/erx_bt_store_tests.erl].freeze
  HOST_BYTES = { 'erlang/apps/erx/src/erx_bytes.erl' => 'test/erlang/host_bytes/erx_bytes.erl' }.freeze
  DEADLINE_SECONDS = '300'
  STATE = 'erlang/apps/erx_bt/src/erx_bt_state.erl'
  STORE = 'erlang/apps/erx_bt/src/erx_bt_store.erl'
  # Where the cases' waiter sends a link's request to the store.
  WAITER_SEND = 'Store ! {erx_bt_link, Link, Request}'
  STATE_FILE = 'erlang/apps/erx_bt/src/erx_bt_state_file.erl'
  PRIVATE_FILE = 'erlang/apps/erx/src/erx_private_file.erl'

  # A catching case that is a fun a generator lists, not a case itself, with the generator that runs it.
  GENERATED_CASES = %w[forget_all_over_an_unreadable_slot forget_all_over_an_unreadable_file]
                    .to_h { |name| [name, 'forget_all_over_an_unreadable_newest_test_'] }.freeze

  Seed = Data.define(:fault, :module_path, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'the bond count read without its bound',
             module_path: STATE,
             anchor: 'Count =< ?ERX_BT_BONDS_MAX orelse refuse({too_many_bonds, Count}),',
             replacement: '',
             catching_case: 'state_refuses_oversized_count_test'),
    Seed.new(fault: 'unavailable read as none, so a pairing overwrites the stored bonds',
             module_path: STORE,
             anchor: '        _Unavailable -> {unnamed, unavailable()}',
             replacement: '        _Unavailable -> {{named, 0}, {ok, none}}',
             catching_case: 'start_unreadable_refuses_changes_until_forget_all_test_'),
    Seed.new(fault: 'the pre-put state kept after an unconfirmed put, so the failed pairing\'s bond is lost',
             module_path: STORE,
             anchor: 'unconfirmed(Reason, Store) -> Store#store{known = {unknown, put}, reason = Reason}.',
             replacement: 'unconfirmed(_Reason, Store) -> Store.',
             catching_case: 'unconfirmed_put_reads_before_the_next_change_test'),
    Seed.new(fault: 'the backend called with no deadline',
             module_path: STORE,
             anchor: 'after max(0, Deadline - erlang:monotonic_time(millisecond)) ->',
             replacement: 'after infinity ->',
             catching_case: 'backend_that_never_answers_test_'),
    Seed.new(fault: "the store taking a link's pid only at keep",
             module_path: STORE,
             anchor: '{reply, resolved(Bond), watch(Link, Id, Store)}',
             replacement: '{reply, resolved(Bond), Store}',
             catching_case: 'forget_ends_the_links_of_that_bond_test'),
    Seed.new(fault: "bonds sorted as whole records, so by address before id",
             module_path: STORE,
             anchor: '[record(Bond) || Bond <- lists:sort(fun(#{id := A}, #{id := B}) -> A =< B end, Bonds)]',
             replacement: 'lists:sort([record(Bond) || Bond <- Bonds])',
             catching_case: 'bonds_are_records_in_the_order_of_their_ids_test'),
    Seed.new(fault: 'resolve answering the bond with its IRK',
             module_path: STORE,
             anchor: '{reply, resolved(Bond), watch(Link, Id, Store)}',
             replacement: '{reply, Bond, watch(Link, Id, Store)}',
             catching_case: 'resolve_answers_one_bond_without_any_irk_test'),
    Seed.new(fault: 'an all-zero IRK resolving the addresses made with it',
             module_path: STORE,
             anchor: 'Irk =/= <<0:128>> andalso crypto:hash_equals',
             replacement: 'true andalso crypto:hash_equals',
             catching_case: 'resolve_answers_one_bond_without_any_irk_test'),
    Seed.new(fault: 'the raw state shown in the status',
             module_path: STORE,
             anchor: 'store_facts(#store{} = Store) -> facts(Store);',
             replacement: 'store_facts(#store{} = Store) -> Store;',
             catching_case: 'no_key_in_status_or_crash_test'),
    Seed.new(fault: 'a keep refused without telling the window',
             module_path: STORE,
             anchor: "{erx_bt_fs, node()} ! {outcome, Link, Tag, Outcome},",
             replacement: "element(1, Answer) =:= ok andalso ({erx_bt_fs, node()} ! {outcome, Link, Tag, Outcome}),",
             catching_case: 'explored_store_table_test_'),
    Seed.new(fault: 'forget all refused while the start left the store unknown',
             module_path: STORE,
             anchor: "call({forget, all}, _From, Store) ->\n    case forget_all(Store) of",
             replacement: "call({forget, all}, _From, Store) ->\n    case case Store#store.known of " \
                          "{read, _} -> forget_all(Store); _ -> {{error, eio}, Store} end of",
             catching_case: 'explored_store_table_test_'),
    Seed.new(fault: 'a failed forget all after the start leaving the store to read the old bonds under a new address',
             module_path: STORE,
             anchor: '{error, _} when Known =:= {unknown, start} -> {{error, eio}, Store};',
             replacement: '',
             catching_case: 'failed_forget_all_after_an_unread_start_changes_nothing_test'),
    Seed.new(fault: 'resolve refused while a put is unconfirmed, so kept bonds stop working on a trial boot',
             module_path: STORE,
             anchor: 'call({resolve, Address}, {Link, _}, #store{bonds = Bonds} = Store) ->',
             replacement: 'call({resolve, Address}, {Link, _}, #store{known = {read, _}, bonds = Bonds} = Store) ->',
             catching_case: 'kept_bonds_resolve_after_an_unconfirmed_put_test'),
    Seed.new(fault: 'the development file read at its lowest generation, so a late put wins',
             module_path: STATE_FILE,
             anchor: 'newest(filename:join(Dir, name(lists:max(Kept))), Highest)',
             replacement: 'newest(filename:join(Dir, name(lists:min(Kept))), Highest)',
             catching_case: 'state_file_test'),
    Seed.new(fault: "the development file's create not exclusive, so a second put of one generation replaces the first's file",
             module_path: PRIVATE_FILE,
             anchor: 'file:open(Temporary, [write, exclusive, binary])',
             replacement: 'file:open(Temporary, [write, binary])',
             catching_case: 'state_file_second_put_of_a_generation_is_stale_test'),
    Seed.new(fault: 'the fake slot ignoring the generation named, so the late put brings the forgotten bond back',
             module_path: TESTS.first,
             anchor: '            Named = Put =:= Generation,',
             replacement: '            Named = is_integer(Put),',
             catching_case: 'late_put_never_brings_back_a_forgotten_bond_test_'),
    Seed.new(fault: 'the store naming one above the generation it read, so the slot refuses every put',
             module_path: STORE,
             anchor: 'backend(fun() -> Put(Generation, Blob) end, deadline(Store))',
             replacement: 'backend(fun() -> Put(Generation + 1, Blob) end, deadline(Store))',
             catching_case: 'start_reading_none_makes_the_address_test'),
    Seed.new(fault: "stale taken as confirmed, so the domain's bonds are not the store's",
             module_path: STORE,
             anchor: '        {error, stale} -> {error, store_stale};',
             replacement: '        {error, stale} -> {ok, Generation};',
             catching_case: 'stale_put_fails_the_change_and_reads_before_the_next_test'),
    Seed.new(fault: 'a .new name not counted, so a put may still land above the generation read',
             module_path: STATE_FILE,
             anchor: 'Highest = lists:max([0 | [N || {_, N} <- Named]]),',
             replacement: 'Highest = lists:max([0 | [N || {state, N} <- Named]]),',
             catching_case: 'state_file_test'),
    Seed.new(fault: 'the lower generations deleted before the install, so a deletion may reach the medium before the rename',
             module_path: STATE_FILE,
             anchor: "        ok ?= erx_private_file:install(filename:join(Dir, name(Next)), ?NEW_SUFFIX, Blob),\n" \
                     "        delete_below(Dir, Next),\n",
             replacement: "        ok ?= delete_below(Dir, Next),\n" \
                          "        erx_private_file:install(filename:join(Dir, name(Next)), ?NEW_SUFFIX, Blob),\n",
             catching_case: 'state_file_syncs_directory_after_rename_test'),
    Seed.new(fault: 'the directory not synced after the rename, so a deletion may reach the medium before it',
             module_path: PRIVATE_FILE,
             anchor: "                unsynced(synced_dir(Dir));",
             replacement: "                ok;",
             catching_case: 'state_file_syncs_directory_after_rename_test'),
    Seed.new(fault: 'a put past the highest generation a name carries written, so it answers ok with a file no listing reads',
             module_path: STATE_FILE,
             anchor: '        {state, Next} -> put_named(Dir, Next, Blob);',
             replacement: '        _ -> put_named(Dir, Next, Blob);',
             catching_case: 'state_file_refuses_a_generation_past_its_names_test'),
    Seed.new(fault: 'a failed put\'s .new file left behind',
             module_path: PRIVATE_FILE,
             anchor: '                _ = file:delete(Temporary),',
             replacement: '',
             catching_case: 'state_file_step_failing_under_the_store_test'),
    Seed.new(fault: 'the file not narrowed to 0600, so the umask decides who reads the keys',
             module_path: PRIVATE_FILE,
             anchor: '                  ok ?= kept_modes(file:change_mode(Temporary, 8#600)),',
             replacement: '',
             catching_case: 'state_file_modes_test'),
    Seed.new(fault: 'forget all put without reading, naming a generation the start never learned',
             module_path: STORE,
             anchor: "    case read(Store) of\n        {unnamed, _Unavailable} ->\n            {{error, eio}, Store};\n" \
                     "        {{named, Generation}, _DecodedOrNot} ->",
             replacement: "    case {{named, 0}, unread} of\n        {unnamed, _Unavailable} ->\n            {{error, eio}, Store};\n" \
                          "        {{named, Generation}, _DecodedOrNot} ->",
             catching_case: 'start_unreadable_refuses_changes_until_forget_all_test_'),
    Seed.new(fault: "a stored bond's random identity read without the static form",
             module_path: STATE,
             anchor: 'error -> refuse(identity)',
             replacement: 'error -> {random, Octets}',
             catching_case: 'state_refuses_malformed_fields_test'),
    Seed.new(fault: "erXos's stored address read without the static form",
             module_path: STATE,
             anchor: 'erx_smp_crypto:static_random(Address) orelse refuse(address),',
             replacement: '',
             catching_case: 'state_refuses_malformed_fields_test'),
    Seed.new(fault: "the decoder's check for a shared id dropped",
             module_path: STATE,
             anchor: '    distinct([Id || #{id := Id} <- Bonds]) orelse refuse(duplicate_id),',
             replacement: '',
             catching_case: 'state_refuses_a_shared_id_test'),
    Seed.new(fault: "the id taken from the count of bonds kept, so the bond after a lost state gets the first bond's id",
             module_path: STORE,
             anchor: '    <<_:128>> = Drawn = Draw(),',
             replacement: '    <<_:128>> = Drawn = <<(length(Bonds) + 1):128>>,',
             catching_case: 'bond_id_owes_nothing_to_a_lost_state_test'),
    Seed.new(fault: 'the id computed from the address, so the second pairing of one address gets the first id',
             module_path: STORE,
             anchor: 'admit(Bond#{id => fresh_id(Draw, Bonds)}, Bonds)',
             replacement: 'admit(Bond#{id => binary:encode_hex(<<0:80, (element(2, Identity))/binary>>, lowercase)}, Bonds)',
             catching_case: 'bond_id_is_drawn_at_keep_test'),
    Seed.new(fault: 'the redraw dropped, so two kept bonds share an id, which the next encode refuses',
             module_path: STORE,
             anchor: '        true -> fresh_id(Draw, Bonds);',
             replacement: '        true -> Id;',
             catching_case: 'bond_id_drawn_again_on_a_clash_test'),
    Seed.new(fault: 'the bonds compared by their octets alone, so the second identity of one address fails already_bonded',
             module_path: STORE,
             anchor: '    case lists:any(fun(#{identity := Kept}) -> Kept =:= Identity end, Bonds) of',
             replacement: '    case lists:any(fun(#{identity := {_, Kept}}) -> Kept =:= element(2, Identity) end, Bonds) of',
             catching_case: 'two_identities_of_one_address_test'),
    Seed.new(fault: 'a grant root that cannot be listed read as a store without bonds',
             module_path: STATE_FILE,
             anchor: "        {error, _} ->\n            {error, unavailable}\n    end.",
             replacement: "        {error, _} ->\n            {ok, 0, none}\n    end.",
             catching_case: 'state_file_test'),
    Seed.new(fault: 'a put that makes the grant root it should find',
             module_path: PRIVATE_FILE,
             anchor: "narrowed(Dir) ->\n",
             replacement: "narrowed(Dir) ->\n    _ = file:make_dir(Dir),\n",
             catching_case: 'state_file_test'),
    Seed.new(fault: 'an I/O error on the newest file read as an empty blob, so a transient failure reads as corruption',
             module_path: STATE_FILE,
             anchor: "        {error, _} -> {error, unavailable, Highest}\n    end.",
             replacement: "        {error, _} -> {ok, Highest, <<>>}\n    end.",
             catching_case: 'state_file_test'),
    Seed.new(fault: 'a newest file that cannot be read answered without its generation, so forget all fails while it fails',
             module_path: STATE_FILE,
             anchor: "        {error, _} -> {error, unavailable, Highest}\n    end.",
             replacement: "        {error, _} -> {error, unavailable}\n    end.",
             catching_case: 'forget_all_over_an_unreadable_file'),
    Seed.new(fault: 'the generation an unavailable get names dropped by the store, so forget all answers eio',
             module_path: STORE,
             anchor: '        {error, unavailable, Generation} -> {{named, Generation}, unavailable()};',
             replacement: '        {error, unavailable, _Generation} -> {unnamed, unavailable()};',
             catching_case: 'forget_all_over_an_unreadable_slot'),
    Seed.new(fault: 'an unavailable get that names a generation read as an empty state, so a change replaces a blob never read',
             module_path: STORE,
             anchor: '        {error, unavailable, Generation} -> {{named, Generation}, unavailable()};',
             replacement: '        {error, unavailable, Generation} -> {{named, Generation}, {ok, none}};',
             catching_case: 'explored_store_table_test_'),
    Seed.new(fault: 'the start reads without waiting for its grant, so a grant installed late leaves it unknown',
             module_path: STORE,
             anchor: '_InstalledOrNot = erx_facets:await(Facet, none, {abs, Deadline}),',
             replacement: '_InstalledOrNot = Facet,',
             catching_case: 'start_waits_for_the_grant_test'),
    Seed.new(fault: 'an installation answer dropped, so a re-grant waits for the next pause',
             module_path: STORE,
             anchor: "{reply, ok} ->\n            installed(Store#store{changed = none, retry = cancelled(Retry), pause = erx_ladder:reset_pause(Pause)});",
             replacement: "{reply, ok} ->\n            {noreply, Store#store{changed = none, retry = Retry, pause = Pause}};",
             catching_case: 'unavailable_start_reads_at_an_installation_test'),
    Seed.new(fault: 'the pause never doubled, its next wait not kept',
             module_path: STORE,
             anchor: 'retry = erlang:start_timer(Wait, self(), recover), pause = Next}).',
             replacement: 'retry = erlang:start_timer(Wait, self(), recover), pause = Pause}).',
             catching_case: 'installed_but_stalled_reads_retry_paced_test_'),
    Seed.new(fault: 'an installation that keeps the doubled pause',
             module_path: STORE,
             anchor: 'retry = cancelled(Retry), pause = erx_ladder:reset_pause(Pause)});',
             replacement: 'retry = cancelled(Retry), pause = Pause});',
             catching_case: 'an_installation_starts_the_pause_again_test_'),
    Seed.new(fault: 'a start whose blob does not decode recovering, so it reads past corruption',
             module_path: STORE,
             anchor: '{_, {error, store_unreadable}} -> Store#store{reason = store_unreadable}',
             replacement: '{_, {error, store_unreadable}} -> unanswered(Installed, Store#store{reason = store_unreadable})',
             catching_case: 'corrupt_start_never_reads_again_test'),
    Seed.new(fault: 'the recovery read after a confirmed forget all, which ends the store',
             module_path: STORE,
             anchor: 'recover(#store{known = {unknown, start}} = Store) ->',
             replacement: 'recover(#store{} = Store) ->',
             catching_case: 'forget_all_during_recovery_test'),
    Seed.new(fault: 'a read that names a generation taken as an answer, so the recovery restarts the domain at every read',
             module_path: STORE,
             anchor: "        {_, {error, store_unavailable}} ->\n            {noreply, unanswered(Installed, Store)};",
             replacement: "        {unnamed, {error, store_unavailable}} ->\n            {noreply, unanswered(Installed, Store)};",
             catching_case: 'newest_unread_recovery_reads_on_test_'),
    Seed.new(fault: 'an ended grant read on the pace, so a machine without the tree warns at every pause',
             module_path: STORE,
             anchor: '{noreply, Store#store{grant = {ended, Grant}, retry = cancelled(Retry)}};',
             replacement: '{noreply, Store#store{grant = {ended, Grant}, retry = Retry}};',
             catching_case: 'ended_grant_reads_only_at_its_successor_test'),
    Seed.new(fault: 'a replaced grant left monitored, so its end stops the store',
             module_path: STORE,
             anchor: 'unfollow({Pid, Monitor}) when is_pid(Pid) -> erlang:demonitor(Monitor, [flush]).',
             replacement: 'unfollow({Pid, _Monitor}) when is_pid(Pid) -> true.',
             catching_case: 'a_replaced_grant_ending_is_no_fault_test')
  ].freeze

  def test_store_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      source = File.binread(File.join(ErlangBuild::ROOT, seed.module_path))
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ seed.module_path => source.sub(seed.anchor) { seed.replacement } },
                                 ErlangBuild.eunit_spec(TESTS, GENERATED_CASES.fetch(seed.catching_case, seed.catching_case)))
      refute status.success?, "#{seed.fault}: the cases passed"
      assert_match(/#{Regexp.escape(seed.catching_case)}[^\n]*?\.\.\.(?:(?!erx_bt_store_tests: ).)*?\*(?:failed|timed out)\*/m,
                   output, seed.fault)
    end
  end

  # A reason outside abi/formats/bluetooth.txt's bt_pair_reason, written where the store
  # refuses a bond, ends the store at failure/1, before the store answers the link or
  # tells the window. The store reports only the class of what it raised, keeping its
  # terms and stack out of every report, so the case sees the store end `raised error` on
  # the keep that the unmodified store answers `bonds_full`. The cases' waiter pauses
  # after it sends a request, so the store has ended before the waiter waits: the reason
  # still reaches it, because the waiter watches the store before it asks.
  def test_a_stray_reason_fails_at_its_producer
    anchor = '{error, failure(bonds_full)}'
    source = File.binread(File.join(ErlangBuild::ROOT, STORE))
    tests = File.binread(File.join(ErlangBuild::ROOT, TESTS.first))
    assert_equal 1, source.scan(anchor).size, 'stray reason anchor is not unique'
    assert_equal 1, tests.scan(WAITER_SEND).size, 'waiter anchor is not unique'
    output, status = run_cases({ STORE => source.sub(anchor) { anchor.sub('bonds_full', 'bonds_ful') },
                                 TESTS.first => tests.sub(WAITER_SEND) { "#{WAITER_SEND},\n    timer:sleep(500)" } },
                               ErlangBuild.eunit_spec(TESTS, 'keep_refuses_a_kept_identity_and_a_ninth_bond_test'))
    refute status.success?, 'a stray reason passed'
    assert_match(/keep_refuses_a_kept_identity_and_a_ninth_bond_test[^\n]*\*failed\*(?:(?!erx_bt_store_tests: ).)*?store_down,\s*{shutdown,\s*{raised,\s*error,/m, output)
  end

  private

  # The modules, erx_bytes's stand-in and the replaced ones in place of the application's
  # own, then the cases.
  def run_cases(replaced, spec)
    stand_ins = HOST_BYTES.transform_values { |path| File.binread(File.join(ErlangBuild::ROOT, path)) }
    Dir.mktmpdir('erx-bt-store-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: stand_ins.merge(replaced))
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end
