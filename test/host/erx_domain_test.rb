# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the domain service (docs/design-system.md, "System
# services"), compiled with warnings as errors on stock's emulator (ERX_ERL
# and ERX_ERLC, which make check supplies): test/erlang/erx_domain_tests.erl
# for erx_ident, erx_domain_core and erx_domain_srv over a stand-in for the
# domain library's NIF module, and test/erlang/erx_domain_links_tests.erl,
# the exhaustive exploration of the connection protocol's core,
# test/erlang/erx_domain_mints_tests.erl, the exhaustive exploration of the
# core that mints facets configured domains serve,
# test/erlang/erx_domain_mints_srv_tests.erl for the service applying that core, and
# test/erlang/erx_facet_tests.erl for the facet behaviour, erx_facet, which the
# service mints facets of, and test/erlang/erx_devices_tests.erl for erx_devices,
# the catalogue presented unchanged, test/erlang/erx_driver_ctl_tests.erl for
# erx_driver_ctl, the driver-control facet, and erx_blk_sup behind it, and
# test/erlang/erx_devfs_tests.erl for /dev, erx_devfs and erx_devfs_core, with the
# erx_fs behaviour and the schema's and text's modules they call. Each fault of
# FAULTS replaces one passage of one of these sources (/dev's tree, the inspect facet's scope
# or the domain service's funnel for a domain's facets), and the one case it names, run alone,
# must fail.
class ErxDomainTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATION = 'erlang/apps/erx_domain/src'
  # The applications are compiled whole (ErlangBuild): the domain service, the facet and
  # inspection modules of erx, the driver supervisor of erx_blk, and the erx_fs behaviour and
  # the grants of erx_files that /dev's tree and a test files service use.
  APPLICATIONS = %w[erx erx_files erx_blk erx_domain].freeze
  # erx_ns_prim_stub stands in for prim_file under the system domain's /data mount.
  TESTS = %w[
    test/erlang/erx_ns_prim_stub.erl
    test/erlang/erx_devfs_tests.erl
    test/erlang/erx_fs_test_tree.erl
    test/erlang/erx_driver_ctl_tests.erl
    test/erlang/erx_facet_tests.erl
    test/erlang/stand_in/erx_dist.erl
    test/erlang/erx_domain_fake_lib.erl
    test/erlang/erx_domain_tests.erl
    test/erlang/erx_domain_links_tests.erl
    test/erlang/erx_domain_mints_tests.erl
    test/erlang/erx_domain_mints_srv_tests.erl
    test/erlang/erx_devices_tests.erl
    test/erlang/erx_devices_pci_core_tests.erl
    test/erlang/erx_devices_pci_tests.erl
  ].freeze

  # The storage domain's row in the development manifest, whose restart intensity the
  # case storage_restart_intensity_test_ applies: every run hands it in, as Erlang text
  # eunit_eval runs first.
  STORAGE_ROW = File.read(File.join(ROOT, 'config/manifest/development.txt'))[/^domain storage\n(?:  .*\n)*/]
  STORAGE_INTENSITY = %w[restarts restart_period_s].map { |key| Integer(STORAGE_ROW[/^  #{key} (\d+)$/, 1]) }
  BEFORE = "persistent_term:put({erx_domain_tests, storage_intensity}, {#{STORAGE_INTENSITY.join(', ')}}), "

  def test_domain_service_cases_pass_under_eunit
    assert_eunit_passes('erx_domain_tests', deadline: 120)
  end

  def test_facet_behaviour_cases_pass_under_eunit
    assert_eunit_passes('erx_facet_tests', deadline: 60)
  end

  def test_connection_protocol_core_passes_under_eunit
    assert_eunit_passes('erx_domain_links_tests', deadline: 300)
  end

  def test_facet_mint_core_passes_under_eunit
    assert_eunit_passes('erx_domain_mints_tests', deadline: 120)
  end

  def test_domain_service_applies_the_mint_core_under_eunit
    assert_eunit_passes('erx_domain_mints_srv_tests', deadline: 60)
  end

  def test_driver_control_facet_passes_under_eunit
    assert_eunit_passes('erx_driver_ctl_tests', deadline: 60)
  end

  def test_device_catalogue_presentation_passes_under_eunit
    assert_eunit_passes('erx_devices_tests', deadline: 60)
  end

  def test_device_service_pci_decisions_pass_under_eunit
    assert_eunit_passes('erx_devices_pci_core_tests', deadline: 60)
  end

  def test_device_service_pci_process_passes_under_eunit
    assert_eunit_passes('erx_devices_pci_tests', deadline: 60)
  end

  def test_dev_tree_passes_under_eunit
    assert_eunit_passes('erx_devfs_tests', deadline: 60)
  end

  # Each fault replaces one passage of one source of the service, and the case it names (a
  # *_test function or *_test_ generator, defined once in the test modules) must fail.
  Fault = Data.define(:name, :file, :from, :to, :caught_by)
  SERVICE = File.join(APPLICATION, 'erx_domain_srv.erl')
  MINTS = File.join(APPLICATION, 'erx_domain_mints.erl')
  FAULTS = [
    # The read-only tree's own refusal of ctl, the seeded fault of P5b: without it the
    # tree walks to ctl, so a session holding only the read-only tree could reset a driver.
    Fault.new(name: 'a read-only tree that accepts ctl', file: File.join(APPLICATION, 'erx_devfs.erl'),
              from: %q{walk({device, Index}, <<"ctl">>, #{rights := rw}) ->},
              to: %q{walk({device, Index}, <<"ctl">>, _Fs) ->},
              caught_by: 'the_read_only_tree_has_no_ctl_test'),
    # The inspect facet's scope (docs/design-live.md, "The inspect service"): a development
    # build that gives every principal's session the whole machine.
    Fault.new(name: 'scope all for every principal of a development build',
              file: File.join(APPLICATION, 'erx_domain_core.erl'),
              from: 'Development andalso lists:member(Principal, Roots)',
              to: 'Development andalso is_list(Roots)',
              caught_by: 'inspect_scope_test'),
    # The inspection agent's owner (docs/design-live.md, "The runtime agent"): a check of
    # the creation alone keeps a pid of another domain's node that carries this domain's id.
    Fault.new(name: 'an inspection agent checked by its creation alone',
              file: File.join(APPLICATION, 'erx_domain_pid.erl'),
              from: 'is_pid(Name) andalso node(Name) =:= Node andalso erx_dist:owner(Name) =:= Id',
              to: 'is_pid(Name) andalso is_atom(Node) andalso erx_dist:owner(Name) =:= Id',
              caught_by: 'inspect_agent_of_another_incarnation_test'),
    # The connection agent's owner (docs/design-startup.md, "The agent report"): without
    # the creation check the previous incarnation's agent is kept and answered.
    Fault.new(name: 'an agent checked by its node alone',
              file: File.join(APPLICATION, 'erx_domain_pid.erl'),
              from: 'is_pid(Name) andalso node(Name) =:= Node andalso erx_dist:owner(Name) =:= Id',
              to: 'is_pid(Name) andalso node(Name) =:= Node andalso is_integer(Id)',
              caught_by: 'agent_report_of_another_incarnation_test'),
    # A ready report taken with no agent: the service hears ready from a domain it never
    # answered.
    Fault.new(name: 'a ready report taken before the agent report',
              file: File.join(APPLICATION, 'erx_domain_pid.erl'),
              from: '  when is_pid(Agent), is_map(Report) ->',
              to: '  when is_atom(Agent) orelse is_pid(Agent), is_map(Report) ->',
              caught_by: 'agent_report_of_another_incarnation_test'),
    # The funnel's gates (docs/design.md, the facet table's chokepoint row): a funnel that
    # hands a name of the table on as the starter's own facet hands the starter's recorded
    # facets on unattenuated; and without the node check a stopgap name stands in front of
    # another node's process.
    Fault.new(name: "a funnel that hands on the starter's recorded facets", file: SERVICE,
              from: "attenuated(_Name, _Grant) ->\n    false.",
              to: "attenuated(_Name, Grant) ->\n    {true, Grant}.",
              caught_by: 'funnel_test_'),
    Fault.new(name: 'a funnel that takes a process of another node for a stopgap name', file: SERVICE,
              from: 'node(Pid) =:= node() andalso {true, {Pid, Limits}}',
              to: 'is_pid(Pid) andalso {true, {Pid, Limits}}',
              caught_by: 'stopgap_names_test_'),
    # A session's template grant of a service the system domain serves, which the
    # service skips: the session finds no inspect facet in its ready answer.
    Fault.new(name: 'a template grant of a system service that the service skips', file: SERVICE,
              from: '<- held_rows(Domain)]);',
              to: '<- held_rows(Domain), false]);',
              caught_by: 'session_inspect_test'),
    # The grant check of a system domain's service (R3): a ready answer that takes every
    # grantee's grants, so a session whose template holds no start grant gets one.
    Fault.new(name: "a ready answer that ignores whose grant a system service's grant is", file: SERVICE,
              from: '<- Rows, T =:= Template].',
              to: '<- Rows, T >= 0, Template >= 0].',
              caught_by: 'session_without_files_grant_test'),
    # A tree grant of a system domain's service bound to another domain than its
    # grantee: the owner exports itself to that domain for the row, not to the session.
    Fault.new(name: 'a tree grant bound to another client', file: SERVICE,
              from: 'Binding = #{client => Id, ends_with => DomainPid, exports => Exports},',
              to: 'Binding = #{client => Id + 1, ends_with => DomainPid, exports => Exports},',
              caught_by: 'session_files_grant_test'),
    # The session mark (docs/design-system.md, "Facets a configured domain serves"): a
    # server's end that drops the grants' marks, so its new incarnation's re-mint of the
    # display's session's grant carries none.
    # Every grant has one record and one lifecycle (docs/design-service-namespace.md,
    # "Who reads it"): a grant of the system domain's service the answer installed and
    # the core never recorded covers nothing; one the core delivers by an operation, as
    # it does a configured domain's, sends the system domain a mint it never answers.
    # Only a service of the interface svc is at /svc (docs/design-service-namespace.md,
    # "Who reads it"): coverage by name alone would let a grant of another interface
    # cover the svc service of its name.
    Fault.new(name: 'coverage by name across interfaces', file: MINTS,
              from: 'maps:get({Server, Service}, Interfaces, none) =:= ?ERX_SERVICE_SVC]).',
              to: 'is_map(Interfaces) andalso Server =/= none]).',
              caught_by: 'a_grant_of_another_interface_covers_nothing_test'),
    Fault.new(name: "the system domain's grants left unrecorded", file: MINTS,
              from: 'set_grant({Grantee, Name}, {installed, Pair, Facet}, Acc) end,',
              to: 'set_grant({Grantee, Name}, idle, Acc) end,',
              caught_by: 'system_domains_grants_are_recorded_from_the_answer_test'),
    Fault.new(name: "a system domain's grant delivered by an operation", file: MINTS,
              from: 'start(Key, {?ERX_SYSTEM_DOMAIN_ID, _GranteeId}, Cancel, State) ->',
              to: 'start(Key, {?ERX_SYSTEM_DOMAIN_ID, _GranteeId, _Never}, Cancel, State) ->',
              caught_by: 'system_domains_grants_are_recorded_from_the_answer_test'),
    Fault.new(name: "a system domain's grant installed for a grantee incarnation no longer current", file: MINTS,
              from: 'case grantee_id(Grantee, State) of',
              to: 'case Id of',
              caught_by: 'explore_system_served_row_test_'),
    Fault.new(name: 'a re-mint that drops the session mark', file: MINTS,
              from: %q{reconcile(State#{rows := Rows#{Row => {Id, ended}}})},
              to: %q{reconcile(State#{rows := Rows#{Row => {Id, ended}},
                                      grants := maps:map(fun(_, E) -> E#{mark := false} end, maps:get(grants, State))})},
              caught_by: 'session_mark_test'),
    # A facet's interface number comes from the manifest, never from a server's reply or
    # a facet's name (docs/design-files.md, "Narrowing for a program"): an installation
    # that carries the files interface whatever its grant's service would put a display's
    # facet into a domain's programs' tables; a ready answer that gives every facet the
    # files interface would do the same for a display the system domain serves.
    Fault.new(name: 'an installation that carries the files interface for every service', file: MINTS,
              from: "        \#{service := drive} -> ?ERX_SERVICE_DRIVE;\n" \
                    "        \#{server := {app, _Name}} -> ?ERX_SERVICE_SVC;\n" \
                    "        %% erx-seed: domain-mints-interface\n" \
                    '        #{server := Server, service := Service} -> maps:get({Server, Service}, Interfaces)',
              to: '        #{service := _} when is_map(Interfaces) -> ?ERX_SERVICE_FILES',
              caught_by: 'an_install_carries_its_service_rows_interface_test'),
    Fault.new(name: 'a ready answer that gives every facet the files interface', file: SERVICE,
              from: "facet_interface(console, _State) -> ?ERX_SERVICE_CONSOLE;\n" \
                    "facet_interface(code_objects, _State) -> ?ERX_SERVICE_CODE_OBJECTS;\n" \
                    'facet_interface(Name, #{interfaces := Interfaces}) -> map_get({system, Name}, Interfaces).',
              to: 'facet_interface(_Name, #{interfaces := _}) -> ?ERX_SERVICE_FILES.',
              caught_by: 'served_test'),
    # A facet that drops a forward whose service ended without replying leaves the
    # grantee waiting out its own timeout, where an inspect worker OTP killed at its heap
    # limit must answer {error, failed}.
    Fault.new(name: 'a facet that drops a forward whose service ended',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: 'loop(replied(Monitor, {error, failed}, State));',
              to: 'loop(State#{forwards := maps:remove(Monitor, Forwards)});',
              caught_by: 'a_forwards_service_that_ends_answers_failed_test'),
    # A timed-out start answered before its facet has ended: the line's next mint could
    # start a facet beside the old one (docs/design-system.md, "A session's lines", L4).
    Fault.new(name: 'a timed-out facet start answered before its end',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: "receive {'DOWN', Monitor, process, Pid, _Reason} -> ok end,",
              to: 'ok,',
              caught_by: 'a_timed_out_start_has_ended_before_it_answers_test_'),
    # A facet that ends only with processes outlives its grantee's connection, a port, so
    # each grantee restart leaves an old facet and its grant behind.
    Fault.new(name: 'a facet that ignores the end of a port it ends with',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: %q{{'DOWN', Monitor, _Type, _End, Reason} when is_map_key(Monitor, EndsWith)},
              to: %q{{'DOWN', Monitor, process, _End, Reason} when is_map_key(Monitor, EndsWith)},
              caught_by: 'ends_with_a_connection_port_test'),
    # A facet that ends with the reason whole (docs/design-domains.md, "A facet's end
    # carries no terms"): a service's reason, which can hold what one grantee sent it,
    # reaches every grantee's monitor.
    Fault.new(name: 'a facet ending with a term',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: 'exit(erx_report:reason_name(Reason)).', to: 'exit(Reason).',
              caught_by: 'ends_with_its_grant_test'),
    # The check of a call from another domain that erx_facet and erx_session_line share
    # (erx:call_from/3): one that does not compare its reply alias's domain lets the
    # grantee have the facet's reply go to a third domain.
    Fault.new(name: "a call check that does not compare the reply alias's domain",
              file: 'erlang/apps/erx/src/erx.erl',
              from: 'Owner(Caller) =:= D andalso Owner(Alias) =:= D;', to: 'Owner(Caller) =:= D;',
              caught_by: 'admits_only_its_grantee_test'),
    # A request past the limit in flight answered as a malformed one: the grantee cannot
    # tell a full facet, which a retry may pass, from a request it must not repeat.
    Fault.new(name: 'a request past the limit in flight refused as badarg',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: 'refuse(From, busy, State);', to: 'refuse(From, badarg, State);',
              caught_by: 'limits_its_forwards_test'),
    # A grant's operations (docs/design-time.md, "On Fiasco"): a facet that admits an
    # operation its grant does not list lets a holder of one operation call every other.
    Fault.new(name: 'a facet that admits an operation its grant does not list',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: '                false -> eperm', to: '                false -> ok',
              caught_by: 'admits_only_its_grants_operations_test'),
    # A crash of the callback that ends the facet with its reason whole: a reason that
    # holds one caller's request, a passphrase, would reach every monitor of the facet.
    Fault.new(name: 'a facet ending with its callback crash whole',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: "                     Crash\n", to: "                     exit(Crash)\n",
              caught_by: 'a_callback_crash_ends_the_facet_with_an_atom_test'),
    # A grant listing operations to a callback that cannot check them would admit them all.
    Fault.new(name: 'a facet started for operations no callback checks',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: '{false, [_ | _]} -> {error, unchecked_operations}', to: '{false, [_ | _]} -> {ok, all}',
              caught_by: 'a_grant_s_operations_need_a_checking_callback_test'),
    # A grant of no operations to a callback that checks them would start a facet that
    # refuses every request eperm, as an `operations none` row did to a callback with
    # operation/1.
    Fault.new(name: 'a facet started with no operations for a checking callback',
              file: 'erlang/apps/erx/src/erx_facet.erl',
              from: '{true, []} -> {error, no_operations};', to: '{true, []} -> {ok, []};',
              caught_by: 'a_grant_s_operations_need_a_checking_callback_test'),
    # A system-served grant that loses its row's operations reaches the facet granting none
    # it can check, so a callback without operation/1 starts and admits every operation.
    Fault.new(name: 'a served grant that drops its operations', file: SERVICE,
              from: 'Limits#{operations => maps:get(operations, Limits, [])}', to: 'maps:remove(operations, Limits)',
              caught_by: 'served_test'),
    # The system domain's namespace (docs/design-system.md, "A session takes the console"):
    # a wait answered before its files grant settles lets the start table read rc.conf
    # before the system domain's data grant is installed.
    Fault.new(name: "a wait for the system domain's namespace answered at once", file: MINTS,
              from: 'ok_or_wait(in_place(system, Starting, State));', to: 'ok_or_wait(is_map(State));',
              caught_by: 'system_namespace_test_'),
    # The settlement wait (docs/design-system.md, "Waiting for a grant"): settled/3 behind
    # the one list. A grant query matched by its service alone answers a wait for one
    # incarnation with a predecessor's facet; a list answered whole at any evaluation
    # when any query settles answers the grant's asker before its installation; and an end's step evaluated
    # after the ended row's successor starts leaves a server's asker waiting through the
    # successor's boot.
    Fault.new(name: 'a settled grant query matched by its service alone', file: MINTS,
              from: '#{Key := #{state := {installed, {Id, _}, Facet}}} ->',
              to: '#{Key := #{state := {installed, _Pair, Facet}}} ->',
              caught_by: 'settled_answers_each_query_as_its_decision_test'),
    Fault.new(name: 'every settlement asker answered when any query settles', file: SERVICE,
              from: 'lists:partition(fun({_Asker, Answer}) -> Answer =:= wait end, Answers)',
              to: 'lists:partition(fun(_) -> lists:all(fun({_, A}) -> A =:= wait end, Answers) end, Answers)',
              caught_by: 'settling_test_'),
    Fault.new(name: "an end's step evaluated after its successor starts", file: SERVICE,
              from: "Told = unprovide(Origin, Id, perform(Actions, State\#{core := Ended, links := Unlinked})),\n" \
                    "            _ = retire(Lib, Id),\n" \
                    "            release(restart(Origin, Id, Life, Info, Where, waiter_ended(Id, Life, Info, Told)))",
              to: "Told = perform(Actions, State\#{core := Ended, links := Unlinked}),\n" \
                  "            _ = retire(Lib, Id),\n" \
                  "            release(unprovide(Origin, Id, restart(Origin, Id, Life, Info, Where, waiter_ended(Id, Life, Info, Told))))",
              caught_by: 'server_settled_test_'),
    # One incarnation's grant (docs/design-pcie.md, "Facets"), the pure decision of
    # erx_domain_mints:system_grant/4: one matched by the service alone answers a wait for
    # one incarnation with another's installed facet; and without the idle case the wait
    # for an incarnation that provides no pcie is never answered.
    Fault.new(name: 'a grant wait matched by its service alone', file: MINTS,
              from: '#{Key := #{state := {installed, {Id, _}, Facet}}} ->',
              to: '#{Key := #{state := {installed, _Pair, Facet}}} ->',
              caught_by: 'await_grant_test_'),
    Fault.new(name: 'a grant wait without its idle case', file: MINTS,
              from: 'idle_grant(ready, _Starting) -> {error, unprovided};', to: 'idle_grant(ready, _Starting) -> wait;',
              caught_by: 'await_grant_test_'),
    # A wait for an id the core never heard, past its server row's newest incarnation,
    # answered wait once the row is not starting: nothing comes for it, and its asker's
    # entry stays in the settlement list for as long as the boot lasts.
    Fault.new(name: 'a grant wait for no incarnation that waits on', file: MINTS,
              from: 'idle_grant(unheard, false) -> {error, ended}.',
              to: 'idle_grant(unheard, false) -> wait.',
              caught_by: 'a_grant_query_for_no_incarnation_of_its_row_is_answered_test'),
    # The answer to `report` (docs/design-pcie.md, "Facets"): a lowering that keeps every
    # function with a layout, blind to the library's confirmed and latest state, leaves
    # each function of a report the intake refused whole at its setting.
    Fault.new(name: 'a lowering blind to the intake', file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: '#{record := Record, confirmed := true, state := ready} <- Layouts},',
              to: '#{record := Record} <- Layouts},',
              caught_by: 'a_report_refused_whole_lowers_every_function_of_its_bridge_test'),
    # A holder's end (docs/design-pcie.md, "The catalogue and gives"): one that sends its
    # lowering without writing it to the library leaves the library saying the function
    # still decodes or masters for a holder that is gone.
    Fault.new(name: "a holder's end blind to the library", file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: '[{mode, Index, off} || {Index, _, _} <- Lowered] ++', to: '[] ++',
              caught_by: 'a_holders_end_lowers_its_rows_in_the_library_then_sends_test'),
    # The PCIe process (docs/design-pcie.md, "Concurrency"): one that forgets a row once a
    # read no longer shows its holder, which the library clears at the end before it
    # reports it, sends no lowering, so the function goes on mastering for no holder.
    Fault.new(name: "a holder's rows forgotten before its end", file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: 'end, Held,', to: 'end, maps:with([], Held),',
              caught_by: 'a_holders_end_after_the_library_cleared_its_row_is_still_sent_test'),
    # One that answers a report before it writes answered leaves a restart blind to an
    # incarnation it answered.
    Fault.new(name: 'a report answered before answered is written', file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: '%% Written before it is sent, so a restart never misses an answered incarnation.',
              to: 'gen_server:reply(From, {ok, erx_devices_pci_core:settings(Devices)}),',
              caught_by: 'the_answered_incarnation_is_written_before_the_answer_test'),
    # One that restarts blind to answered sends no holder's lowering while the answered
    # incarnation lives.
    Fault.new(name: 'a restart blind to answered', file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: 'resume(erx_devices_pci_core:resume(catalogues(Lib), Devices), Released)',
              to: 'resume(between, Released)',
              caught_by: 'a_restart_while_the_answered_incarnation_lives_keeps_lowering_test'),
    # One that passes the enumerator's answer on unread hands a term of the PCIe domain's
    # to a holder.
    Fault.new(name: "an enumerator's answer passed on", file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: 'pcie_answered(Then, interface(Answer), State)', to: 'pcie_answered(Then, Answer, State)',
              caught_by: 'an_enumerator_answer_outside_the_interface_is_not_passed_on_test'),
    # The PCIe domain's pcie grant admits one call in flight (docs/design-pcie.md,
    # "Facets"): a call sent while another is in flight is refused busy, and that
    # holder's driver fails its bring-up.
    Fault.new(name: 'a pcie call sent while another is in flight', file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: "Rest]} = State) when map_size(Calls) =:= 0 ->\n    ReqId = gen_server:send_request(Facet, Call),\n" \
                    "    Timer = erlang:start_timer(?PCIE_DEADLINE, self(), {pcie_deadline, ReqId}),\n" \
                    '    State#{calls := #{ReqId => {Then, Timer, Id}}, queued := Rest};',
              to: "Rest]} = State) ->\n    ReqId = gen_server:send_request(Facet, Call),\n" \
                  "    Timer = erlang:start_timer(?PCIE_DEADLINE, self(), {pcie_deadline, ReqId}),\n" \
                  '    State#{calls := Calls#{ReqId => {Then, Timer, Id}}, queued := Rest};',
              caught_by: 'two_holders_opens_handled_at_the_report_are_sent_one_at_a_time_test'),
    # A call past its deadline still counts against that in_flight until the enumerator
    # answers it: one freed at the deadline lets the next go out to be refused busy.
    Fault.new(name: 'a call freed at its deadline', file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: 'Kept = State#{calls := Calls#{ReqId := {abandoned, Timer, Id}}},',
              to: 'Kept = completed(ReqId, State#{calls := Calls#{ReqId := {abandoned, Timer, Id}}}),',
              caught_by: 'a_call_past_its_deadline_keeps_the_next_behind_it_test_'),
    # Firmware requests (docs/design-system.md, "Firmware requests"): one for a bridge the
    # library does not hold reaches the kernel call; one the process makes itself stops it
    # answering every other call for up to the request's 1 s; and a worker that is not
    # linked dies alone, leaving every later request queued for no one.
    Fault.new(name: 'a firmware request for a bridge not held', file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: 'false -> {Queue, [{reply, From, {error, not_held}}]};',
              to: 'false -> queued(Request, Queue);',
              caught_by: 'a_firmware_request_for_a_bridge_not_held_is_refused_test'),
    Fault.new(name: 'a firmware request made in the process', file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: "act({firmware, Request}, \#{worker := Worker} = State) ->\n    ok = erx_firmware_worker:request(Worker, Request),",
              to: "act({firmware, {_, {Device, Asked}} = Request}, \#{worker := Worker, lib := Lib} = State) ->\n" \
                  '    self() ! {firmware_answered, Worker, Request, Lib:firmware(Device, Asked)},',
              caught_by: 'a_firmware_request_waits_in_the_worker_and_the_process_answers_meanwhile_test'),
    Fault.new(name: 'a firmware worker not linked', file: File.join(APPLICATION, 'erx_firmware_worker.erl'),
              from: 'spawn_link(fun() -> loop(Service, Lib) end).',
              to: 'spawn(fun() -> loop(Service, Lib) end).',
              caught_by: 'the_workers_end_ends_the_process_test'),
    # One that hands the worker a request while another is in it puts two in the kernel.
    Fault.new(name: 'a firmware request handed to a busy worker', file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: 'queued(Request, Queue) -> {Queue ++ [Request], []}.',
              to: 'queued(Request, Queue) -> {Queue ++ [Request], [{firmware, Request}]}.',
              caught_by: 'the_worker_is_handed_the_next_request_only_after_the_last_answer_test'),
    # The in-flight rule (docs/design-fiasco.md, "The firmware request"): a report taken
    # while a request is in flight meets a bridge whose timed-out notification is not yet
    # marked firmware_lost; one parked and never taken again at the answer waits for ever.
    Fault.new(name: 'a report taken while a firmware request is in flight',
              file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: 'report_waits([_InFlight | _]) -> true;', to: 'report_waits([_InFlight | _]) -> false;',
              caught_by: 'a_report_waits_for_the_firmware_request_in_flight_test'),
    Fault.new(name: 'parked calls not taken again at the firmware answer',
              file: File.join(APPLICATION, 'erx_devices_pci.erl'),
              from: '{noreply, lists:foldl(fun report_or_park/2, Answered, Parked)};',
              to: '{noreply, Answered#{parked := Parked}};',
              caught_by: 'a_report_waits_for_the_firmware_request_in_flight_test'),
    # The rows held at boot (docs/design-system.md, "Waiting for a grant", "The rows held
    # at boot"): a held row started with the boot's free rows starts its pci holder before
    # its function's state is settled; a release that releases nothing, and a fallback
    # never armed, each leave the held row waiting on a release that never comes.
    Fault.new(name: 'a held row started at boot', file: SERVICE,
              from: '{BootHeld, Free} = lists:partition(fun(#{row := Row}) -> lists:member(Row, Held) end, Ordered),',
              to: '{BootHeld, Free} = {[Entry || #{row := Row} = Entry <- Ordered, lists:member(Row, Held)], Ordered},',
              caught_by: 'hold_released_by_release_held_test_'),
    Fault.new(name: 'a release that releases nothing', file: SERVICE,
              from: "handle_cast(release_held, State) ->\n    {noreply, release_held(State)};",
              to: "handle_cast(release_held, State) ->\n    {noreply, State};",
              caught_by: 'hold_released_by_release_held_test_'),
    Fault.new(name: 'a fallback never armed', file: SERVICE,
              from: '        _Settled -> State#{fallback := armed(Ms)}',
              to: '        _Settled -> State#{fallback := {until_settled, Query, Ms}}',
              caught_by: 'hold_fallback_after_the_pcie_rows_refused_start_test_'),
    # A held row that does not count as starting settles the display it serves as if
    # nothing would ever serve it, so the start table starts a row naming it at once.
    Fault.new(name: 'a held row that is not starting', file: SERVICE,
              from: "?IS_UNREADY(Life)]\n        ++ [Row || \#{row := Row} <- Held],",
              to: "?IS_UNREADY(Life)]\n        -- [Row || \#{row := Row} <- Held],",
              caught_by: 'hold_released_by_release_held_test_'),
    # The facets answer left to the ready report (docs/design-startup.md, "The agent
    # report"): a domain whose start waits for a facet never reports ready, so it is
    # held to its boot timeout with nothing to start from.
    Fault.new(name: 'the facets answer not sent at the agent report', file: SERVICE,
              from: '    Installed = grant_facets(Id, served(Origin, Domain, State), granted(Origin, Domain, State), State),',
              to: '    Installed = #{}, _ = fun() -> grant_facets(Id, served(Origin, Domain, State), granted(Origin, Domain, State), State) end,',
              caught_by: 'service_test_'),
    # Grantee eligibility at the ready report (docs/design-startup.md, "A grantee from
    # its agent report"): a grantee whose start waits for its grant never gets it.
    Fault.new(name: 'a configured grantee taken only once ready', file: MINTS,
              from: "        \#{Row := {Id, reachable, _}} -> Id;\n        \#{} -> none\n    end.",
              to: "        \#{Row := {_Id, reachable, _}} -> none;\n        \#{} -> none\n    end.",
              caught_by: 'explore_row_grantee_test_'),
    # The device service's release: dropped at a PCIe row's forwarded end, a PCIe row
    # that ends before it reports holds the rows until the fallback; made at every
    # restart, the held rows start with no report taken and are given nothing.
    Fault.new(name: "the release dropped at a PCIe row's end", file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: "    [release_held || lists:member(Row, pcie_rows(Devices))];",
              to: "    [release_held || lists:member(Row, pcie_rows(Devices)), false];",
              caught_by: 'a_pcie_rows_end_releases_and_another_rows_does_not_test'),
    Fault.new(name: 'a restart releasing at once', file: File.join(APPLICATION, 'erx_devices_pci_core.erl'),
              from: "    [release_held || lists:any(fun(\#{answered := D}) -> is_integer(D) end, Catalogues)].",
              to: "    [release_held || Catalogues =:= Catalogues].",
              caught_by: 'a_restart_releases_at_its_start_only_once_a_report_was_answered_test'),
    # A refused start held again (docs/design-recovery.md, "A domain is paced too"): a start
    # the library refuses that is only logged leaves its row down for good.
    Fault.new(name: 'a refused start not held again', file: SERVICE,
              from: '                    again(Entry, built, fun(Level, Then) ->',
              to: '                    (fun(_, _, _, Refused) -> Refused end)(Entry, built, fun(Level, Then) ->',
              caught_by: 'refused_held_start_held_again_test_'),
    # The ordered end (docs/design-system.md, "Shutting down"): a core that takes an
    # agent report once the end has begun gives a domain started just before it its
    # facets, so a media domain restarted before halt mounts and takes writes the end
    # loses; one that takes a ready report then makes a stopping domain's providers serve.
    Fault.new(name: 'an agent report taken once the end has begun',
              file: File.join(APPLICATION, 'erx_domain_core.erl'),
              from: 'reachable(Id, #{ending := true} = State) ->',
              to: 'reachable(Id, #{ending := never} = State) ->',
              caught_by: 'a_report_once_ending_ends_the_domain_test_'),
    Fault.new(name: 'a ready report taken once the end has begun',
              file: File.join(APPLICATION, 'erx_domain_core.erl'),
              from: 'ready(_Id, _Inspect, #{ending := true} = State) ->',
              to: 'ready(_Id, _Inspect, #{ending := never} = State) ->',
              caught_by: 'a_report_once_ending_stops_the_domain_test'),
    # Who stops a domain during the end (docs/design-system.md, "Stopping the domains"):
    # a boot timeout that stops a domain whose agent reported once the end has begun
    # cuts its applications' stop short and is counted as the library's deadline stop.
    Fault.new(name: 'a boot timeout that stops an asked domain',
              file: File.join(APPLICATION, 'erx_domain_core.erl'),
              from: '    not (is_map_key(Id, Domains) andalso reported(map_get(Id, Domains)));',
              to: '    is_map_key(Id, Domains) orelse true;',
              caught_by: 'end_stop_test_'),
    # Only a session the service says serves a name provides its tree
    # (docs/design-app-trees.md, "Providing"): a core that takes any session's svc mint,
    # or one that takes a name the manifest gives an svc service, makes a provider the
    # declaration did not.
    Fault.new(name: 'any session provides svc', file: MINTS,
              from: "provided_tree(Id, _Trees, {ok, _Mint}, _State) ->\n    {[{not_serving, {session, Id}}], none}.",
              to: "provided_tree(_Id, _Trees, {ok, Mint}, _State) ->\n    {[], {<<\"dash\">>, Mint}}.",
              caught_by: 'a_tree_only_its_serving_session_provides_test'),
    Fault.new(name: 'a provider named like a manifest svc service', file: MINTS,
              from: 'case lists:member(Name, Reserved) of',
              to: 'case lists:member(Name, Reserved -- Reserved) of',
              caught_by: 'a_tree_only_its_serving_session_provides_test'),
    # A provider that also commands serves its own tree, so a grant of it would be a
    # second connection to itself (docs/design-app-trees.md, "The grant"); and a
    # keeper's start of a row the service takes as a login's leaves the row's session no provider.
    Fault.new(name: 'a commander granted the tree it provides', file: MINTS,
              from: 'Name := {Provider, _Mint} <- Next, Provider =/= S]',
              to: 'Name := {_Provider, _Mint} <- Next]',
              caught_by: 'a_provider_that_commands_holds_no_grant_of_its_own_tree_test'),
    # The exhaustive model of app trees (explore_app_trees_test_) catches each of the
    # tree's own faults: a provider granted its own tree, the grant of it a commander
    # held from its agent report kept once its ready report makes it the provider, a
    # provider kept after its session ends, and an older provider kept over the newer one.
    Fault.new(name: 'the model: a provider granted its own tree', file: MINTS,
              from: 'Name := {Provider, _Mint} <- Next, Provider =/= S]',
              to: 'Name := {_Provider, _Mint} <- Next]',
              caught_by: 'explore_app_trees_test_'),
    Fault.new(name: "the model: a commander's grant of the tree it comes to provide kept", file: MINTS,
              from: "        \#{Key := \#{state := Grant}} -> {cancel(Grant), State\#{grants := maps:remove(Key, Grants)}};",
              to: "        \#{Key := \#{state := _Grant}} -> {[], State};",
              caught_by: 'explore_app_trees_test_'),
    # A session is a grantee from its agent report (docs/design-startup.md, "A grantee
    # from its agent report"): one taken only once ready leaves its grant idle with a
    # full pair, which the model's honest_progress finds.
    Fault.new(name: 'the model: a session taken as a grantee only once ready', file: MINTS,
              from: "grantee_id({session, Id}, \#{sessions := Sessions}) ->\n    case sets:is_element(Id, Sessions) of",
              to: "grantee_id({session, Id}, \#{sessions := Sessions, lines := Lines}) ->\n" \
                  "    case sets:is_element(Id, Sessions) andalso is_map_key(Id, Lines) of",
              caught_by: 'explore_two_sessions_test_'),
    Fault.new(name: 'the model: a provider kept after its end', file: MINTS,
              from: 'providers := maps:filter(fun(_Name, {Of, _}) -> Of =/= Id end, Providers)}),',
              to: 'providers := Providers}),',
              caught_by: 'explore_app_trees_test_'),
    Fault.new(name: 'the model: the older provider kept', file: MINTS,
              from: '{Superseded, Providers#{Name => {Id, Mint}}}',
              to: '{Superseded, maps:merge(#{Name => {Id, Mint}}, Providers)}',
              caught_by: 'explore_app_trees_test_'),
    Fault.new(name: "a row's start taken as a login's",
              file: File.join(APPLICATION, 'erx_domain_srv.erl'),
              from: 'answer_create(start_session(Principal, Start, row, State), From);',
              to: 'answer_create(start_session(Principal, Start, login, State), From);',
              caught_by: 'session_app_tree_test'),
    # The CPU frequency service's keeper (docs/design-frequency.md, "Bounds"): one
    # restarted as an ordinary child hands the next service an empty table, with no
    # cap that was held in it.
    Fault.new(name: 'the keeper restarted as an ordinary child',
              file: File.join(APPLICATION, 'erx_cpufreq.erl'),
              from: 'restart => temporary, significant => true, shutdown => 5000, type => worker,',
              to: 'restart => permanent, shutdown => 5000, type => worker,',
              caught_by: 'cpufreq_keeper_end_shuts_the_supervisor_down_test'),
    # The restart intensity not applied (docs/design-recovery.md, "A domain is paced
    # too"): an end past the intensity is restarted at once, as any other.
    Fault.new(name: 'the restart intensity not applied', file: SERVICE,
              from: "        {now, Next} ->\n            Log(notice, \"restarting it\"),",
              to: "        {When, Next} when When =:= now; element(1, When) =:= at ->\n" \
                  "            Log(notice, \"restarting it\"),",
              caught_by: 'storage_restart_intensity_test_'),
    # A request that names its runtime could put a requested domain on BeamAsm
    # (docs/design-system.md, property 21).
    Fault.new(name: 'a request that takes a runtime key', file: SERVICE,
              from: '-define(REQUEST_KEYS, [release,', to: '-define(REQUEST_KEYS, [runtime, release,',
              caught_by: 'funnel_test_')
  ].freeze
  
  def test_the_cases_catch_each_seeded_fault
    FAULTS.each do |fault|
      source = File.read(File.join(ROOT, fault.file))
      assert_includes source, fault.from, fault.name
      spec = ErlangBuild.eunit_spec(TESTS, fault.caught_by)
      output = eunit_output(spec, deadline: 120, replaced: { fault.file => source.sub(fault.from, fault.to) })
      refute output.fetch(:passed), "#{fault.name} passed:\n#{output.fetch(:text)}"
      # The run holds only the named case (a generator's inner funs report under their own
      # names), so a case that failed or timed out is the one the fault must fail; an erl
      # that died before running any case leaves neither mark.
      assert_match(/\*(failed|timed out)\*/, output.fetch(:text), fault.name)
    end
  end

  private

  def assert_eunit_passes(mod, deadline:)
    output = eunit_output(mod, deadline: deadline)
    assert output.fetch(:passed), output.fetch(:text)
  end

  # Compiles the applications and tests, with any source replaced, and runs spec (what
  # eunit:test/2 takes: a test module, or the one case ErlangBuild.eunit_spec names): whether
  # it passed, and the run's text.
  def eunit_output(spec, deadline:, replaced: {})
    Dir.mktmpdir('erx-domain-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', deadline.to_s, ENV.fetch('ERX_ERL'), '-noshell',
                                                 '-pa', work, '-eval',
                                                 ErlangBuild.eunit_eval(spec, before: BEFORE),
                                                 chdir: work, stdin_data: '')
      { passed: status.success?, text: output }
    end
  end
end
