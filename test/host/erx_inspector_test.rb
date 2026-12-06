# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'fileutils'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the inspector on stock's emulator (ERX_ERL and ERX_ERLC, which
# make check supplies): erx_kernel_records' pure core (test/erlang/erx_kernel_records_tests.erl),
# the process records, scopes and renderers (test/erlang/erx_inspector_tests.erl), the start
# table's records (test/erlang/erx_app_records_tests.erl), the clock's record
# (test/erlang/erx_time_records_tests.erl), the runtime
# agent and the query worker
# (test/erlang/erx_inspect_agent_tests.erl, erx_inspect_worker_tests.erl), and the route of a
# service's path (test/erlang/erx_inspect_route_tests.erl, against erx_schema generated with
# ROUTE_PATHS, since abi/inspection.txt declares no svc path yet), against
# the applications compiled whole (ErlangBuild). erx_object_info and erx_clock_nif are compiled
# but their NIFs are never loaded: the cases reach the kernel only through the pure core.
class ErxInspectorTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The applications the suites exercise, compiled whole (ErlangBuild), and the suites.
  APPLICATIONS = %w[erx erx_shell].freeze
  TESTS = (%w[erx_kernel_records erx_inspector erx_app_records erx_time_records erx_inspect_agent
              erx_inspect_worker erx_inspect_facet erx_inspect_route].map { |name| "test/erlang/#{name}_tests.erl" } +
           ['test/erlang/erx_probe_records.erl']).freeze
  # The generated erx_schema, which the route suite replaces with one generated from
  # abi/ with ROUTE_PATHS added: two services under svc, radio, whose attributes runtime
  # reports, and probe, marked visible owner, whose attributes the service reports
  # (docs/design-service-namespace.md, "The schema's `svc` branch").
  Erx::Generated.ensure(root: ROOT)
  SCHEMA = File.join(Erx::Generated::OUTPUT, Erx::ABI::InspectionEmitter::ERLANG_PATH)
  ROUTE = 'erx_inspect_route_tests'
  ROUTE_PATHS = <<~TEXT.gsub(/^/, '  ')
    kind radio
      attr channel count reporters runtime visible any build all projections shell,host,proc,web
      attr peers count reporters runtime visible owner build all projections shell,host,proc,web
    kind probe
      attr level count reporters service visible any build all projections shell,host,proc,web
      attr secret count reporters service visible owner build all projections shell,host,proc,web
    path listing svc
    path radio svc radio
    path probe svc probe
      visible owner
  TEXT
  ERX = 'erlang/apps/erx'

  # Each fault replaces one passage of one source, and the case it names must fail.
  Fault = Data.define(:name, :file, :from, :to, :tests, :caught_by)
  AGENT = File.join(ERX, 'src/erx_inspect_agent.erl')
  WORKER = File.join(ERX, 'src/erx_inspect_worker.erl')
  INSPECTOR = File.join(ERX, 'src/erx_inspector.erl')
  QUERY = File.join(ERX, 'src/erx_inspect_query.erl')
  FACET = File.join(ERX, 'src/erx_inspect_facet.erl')
  APP_RECORDS = File.join(ERX, 'src/erx_app_records.erl')
  CLOCK_CORE = File.join(ERX, 'src/erx_clock_core.erl')
  # The logger's default handler is configured to write to standard error, so a report a case
  # provokes, such as a process's crash at its maximum heap size, cannot land inside EUnit's
  # line for that case, which names the case and ends with its verdict.
  LOGGER_TO_STDERR = '[{handler, default, logger_std_h, #{config => #{type => standard_error}}}]'
  # An EUnit run: whether it passed, EUnit's report alone (standard output), and the run's
  # whole text, both streams, for messages.
  EunitRun = Data.define(:passed, :report, :text)
  FAULTS = [
    Fault.new(name: 'a cold page with an offset shown as unset, and one without as boot', file: CLOCK_CORE,
              from: "state(\#{cold := true, offset := 0}, _Floor) -> unset;\nstate(\#{cold := true}, _Floor) -> boot;",
              to: "state(\#{cold := true, offset := 0}, _Floor) -> boot;\nstate(\#{cold := true}, _Floor) -> unset;",
              tests: 'erx_time_records_tests', caught_by: 'each_page_state_is_shown_test_'),
    Fault.new(name: 'the clock closed to scoped callers', file: INSPECTOR,
              from: "scoped_machine_path([time]) -> true;\n",
              to: '',
              tests: 'erx_time_records_tests', caught_by: 'any_scope_reads_the_record_test'),
    Fault.new(name: 'a down row shown with no reason', file: APP_RECORDS,
              from: 'state(enabled, down) -> {down, unknown};', to: 'state(enabled, down) -> {down, {ok, <<>>}};',
              tests: 'erx_app_records_tests', caught_by: 'a_down_rows_reason_is_unknown_test'),
    Fault.new(name: 'a refused row shown with no reason', file: APP_RECORDS,
              from: 'state({refused, Refusal}, _Run) -> {refused, {ok, refusal(Refusal)}};',
              to: 'state({refused, _Refusal}, _Run) -> _ = fun refusal/1, {refused, {ok, <<>>}};',
              tests: 'erx_app_records_tests', caught_by: 'each_state_is_shown_test_'),
    Fault.new(name: 'an agent that answers any origin', file: AGENT,
              from: 'handle({erx_origin, SystemId, {erx_inspect_ask, Alias, Query}}, Self, SystemId) when',
              to: 'handle({erx_origin, _Origin, {erx_inspect_ask, Alias, Query}}, Self, _SystemId) when',
              tests: 'erx_inspect_agent_tests', caught_by: 'answers_only_the_system_domain_test'),
    Fault.new(name: 'an agent that takes exactly [processes, Pid]', file: AGENT,
              from: 'reports([processes, {pid, Id, _Number, _Serial} | _], {Id, _Name}) -> true;',
              to: 'reports([processes, {pid, Id, _Number, _Serial}], {Id, _Name}) -> true;',
              tests: 'erx_inspect_agent_tests', caught_by: 'answers_paths_below_its_processes_test'),
    Fault.new(name: 'an agent that reports every served path', file: AGENT,
              from: 'reports(Path, {_Id, Name}) -> erx_schema:served_by(Path) =:= {ok, Name}.',
              to: 'reports(Path, {_Id, _Name}) -> erx_schema:served_by(Path) =/= none.',
              tests: 'erx_inspect_agent_tests', caught_by: 'reports_the_paths_its_domain_serves_test'),
    Fault.new(name: 'a served path asked of a domain the manifest does not configure', file: WORKER,
              from: '{Id, Agent, #{name := Named, configured := true}} <- View',
              to: '{Id, Agent, #{name := Named}} <- View',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_served_path_without_its_domain_is_unavailable_test'),
    Fault.new(name: 'a served path present on a machine that configures no domain of its name', file: WORKER,
              from: '        {{ok, Name}, Names} -> not lists:member(Name, Names)',
              to: '        {{ok, _Name}, _Names} -> false',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_served_path_the_manifest_does_not_configure_is_absent_test'),
    Fault.new(name: "a served listing's entries not scoped for the reader", file: WORKER,
              from: '    Seen = fun(Record) -> of_scoped(given(Record, Of), Of, Context) end,',
              to: '    Seen = fun(Record) -> given(Record, Of) end,',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_served_listings_entries_are_scoped_test'),
    Fault.new(name: 'a served path absent while the view is unknown', file: WORKER,
              from: 'configured(unavailable) -> unknown.',
              to: 'configured(unavailable) -> [].',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_served_path_is_listed_where_configured_or_unknown_test'),
    Fault.new(name: "a served listing's entries answered by the system domain's own core", file: WORKER,
              from: '        {{served, Name}, _Query} -> served_query(Query, Name, Context);',
              to: "        {{served, Name}, {inspect, _Path, _Options}} -> served_query(Query, Name, Context);\n" \
                  '        {{served, _Name}, {entries, _Path}} -> erx_inspector:entries(Path, Scope);',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_served_listings_entries_are_the_agents_test'),
    Fault.new(name: "a served listing's entries taken whatever their paths", file: WORKER,
              from: '    fun(Path) -> below(Listing, Path) end.',
              to: '    _ = fun below/2, fun(_Path) -> true end.',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_served_listings_entries_must_agree_with_the_listing_test'),
    Fault.new(name: 'a worker that asks every domain before it builds the page', file: WORKER,
              from: '{Listing, Page} = lists:foldl(fun(Other, Acc) -> gather(Other, Acc, Context) end, Start, Others),',
              to: '_ = fun gather/3, Asked = [{Domain, ask(Agent, Domain, {entries, [processes]}, Context)} || {Domain, Agent} <- Others, Agent =/= none], ' \
                  '{Listing, Page} = lists:foldl(fun({Domain, A}, Acc) -> merge(Domain, A, Acc, Context) end, Start, Asked),',
              tests: 'erx_inspect_worker_tests', caught_by: 'eight_domains_give_one_page'),
    Fault.new(name: 'a worker that takes its answer by a selective receive', file: WORKER,
              from: "            exit(normal);\n        _Dropped ->\n            case clock() >= Until of\n                true -> unalias(Alias), {timeout, Status};\n                false -> await_answer(Domain, Alias, Owner, Until, Status)\n            end\n",
              to: "            exit(normal)\n",
              tests: 'erx_inspect_worker_tests', caught_by: 'flood_leaves_the_answer_whole_test'),
    Fault.new(name: 'a worker with no deadline of its own', file: WORKER,
              from: "    case Until - clock() of\n        Left when Left =< 0 ->",
              to: "    case Until - clock() + 1000000 of\n        Left when Left =< 0 ->",
              tests: 'erx_inspect_worker_tests', caught_by: 'stalled_agents_answer_by_the_deadline_test'),
    Fault.new(name: 'a wait with no deadline', file: WORKER,
              from: 'after max(0, Until - clock()) ->', to: 'after infinity ->',
              tests: 'erx_inspect_worker_tests', caught_by: 'stalled_agents_answer_by_the_deadline_test'),
    Fault.new(name: 'a worker that checks only with validate_record/1', file: WORKER,
              from: '    case IsPath(Path) andalso Path =/= [] andalso Id =:= lists:last(Path) of' + "\n" + '        true -> validated(Record#{attrs := maps:map(fun runtime/2, Attrs)}, Domain);',
              to: '    case is_function(IsPath) andalso Id =/= Attrs of' + "\n" + '        true -> _ = fun runtime/2, validated(Record, Domain);',
              tests: 'erx_inspect_worker_tests', caught_by: 'an_answer_must_agree_with_its_question_test'),
    Fault.new(name: 'the byte cut removed', file: INSPECTOR,
              from: 'case Count < ?ERX_INSPECT_PAGE_MAX andalso Bytes + Size =< ?ERX_INSPECT_REPLY_MAX of',
              to: 'case Count < ?ERX_INSPECT_PAGE_MAX andalso Bytes + Size > 0 of',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_listing_is_cut_by_bytes_test'),
    Fault.new(name: 'the CPUs closed to a scoped caller', file: INSPECTOR,
              from: "scoped_machine_path([cpus]) -> true;\nscoped_machine_path([cpus, _Index]) -> true;\n", to: '',
              tests: 'erx_inspector_tests', caught_by: 'machine_paths_a_scope_reaches_test'),
    # A service's path (docs/design-service-namespace.md, "Verification and testing"):
    # covered whatever the grantee holds, owned by the machine, or a scope blind to
    # the services the view says the grantee holds.
    Fault.new(name: "a service's path covered whatever its grantee holds", file: INSPECTOR,
              from: '{service, _Name} = Owner -> answer(not Closed orelse covered(Scope, Owner), Owner);',
              to: '{service, _Name} = Owner -> answer(Closed orelse true, Owner);',
              tests: 'erx_inspector_tests', caught_by: 'a_services_path_is_covered_by_the_grantees_grants_test'),
    Fault.new(name: "a service's path owned by the machine", file: INSPECTOR,
              from: "owner([svc, Name | _]) when is_atom(Name) -> {service, Name};\n", to: '',
              tests: 'erx_inspector_tests', caught_by: 'a_services_path_is_covered_by_the_grantees_grants_test'),
    Fault.new(name: 'a scope blind to the services its grantee holds', file: WORKER,
              from: '++ [{service, Name} || Name <- Held]',
              to: '++ [{service, Name} || Name <- Held, Name =:= none]',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_principals_scope_covers_the_services_its_grantee_holds_test'),
    Fault.new(name: 'a domain path open to any scope', file: INSPECTOR,
              from: '{domain, _Domain} = Owner -> answer(covered(Scope, Owner), Owner);',
              to: '{domain, _Domain} = Owner -> answer(true, Owner);',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_session_reads_no_other_principals_domain_test'),
    Fault.new(name: 'a domains listing that lists the system domain to any scope', file: WORKER,
              from: '    Own = [Self || {ok, _Owner} <- [erx_inspector:declared_reachable(Path, erx_schema:resolve(Path), Scope)]],',
              to: '    Own = [Self || Path =/= Scope],',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_scoped_listing_holds_only_its_domains_test'),
    Fault.new(name: 'a domain record without the service\'s report', file: WORKER,
              from: '#{Key := Value} -> {service, {ok, Value}};',
              to: '#{Key := _Value} -> {service, unsupported};',
              tests: 'erx_inspect_worker_tests', caught_by: 'each_domain_attribute_has_its_status_test'),
    Fault.new(name: 'an admission path that takes a scope from the options', file: QUERY,
              from: 'map_size(maps:without([offset, limit], Options)) =:= 0 andalso',
              to: 'map_size(maps:without([offset, limit, scope], Options)) >= 0 andalso',
              tests: 'erx_inspect_facet_tests', caught_by: 'a_holder_cannot_widen_its_scope_test'),
    Fault.new(name: 'a scope fixed as a list at the mint', file: FACET,
              from: '    {ok, #{scope => Scope, worker => maps:get(worker, Grant, #{view => fun erx_inspector:view/1})}}.',
              to: '    Worker = maps:get(worker, Grant, #{view => fun erx_inspector:view/1}), ' \
                  '{ok, Fixed} = (maps:get(view, Worker))(Scope), ' \
                  '{ok, #{scope => [Id || {Id, _, _} <- Fixed], worker => Worker}}.',
              tests: 'erx_inspect_facet_tests', caught_by: 'a_principals_scope_follows_its_domains_test'),
    Fault.new(name: 'a facet that runs its requests in its own process', file: FACET,
              from: '{ok, Query} -> {forward, erx_inspect_worker:serve(self(), Scope, Options), Query, State};',
              to: '{ok, Query} -> {reply, erx_inspect_worker:call(Query, Scope, Options), State};',
              tests: 'erx_inspect_facet_tests', caught_by: 'a_stalled_agent_holds_up_no_other_query_test'),
    Fault.new(name: 'the bound on a path\'s length removed', file: QUERY,
              from: 'path([Segment | Rest], Count, Literals) when Count < ?ERX_INSPECT_PATH_MAX ->',
              to: 'path([Segment | Rest], Count, Literals) when is_integer(Count) ->',
              tests: 'erx_inspect_facet_tests', caught_by: 'decoder_refuses_everything_else_test'),
    Fault.new(name: 'a device name the table does not hold taken as a device', file: WORKER,
              from: "        [] -> nothing\n", to: "        [] -> named\n",
              tests: 'erx_inspect_worker_tests', caught_by: 'a_device_path_names_only_what_the_table_holds_test'),
    Fault.new(name: 'a usb tree below a device of any role', file: WORKER,
              from: 'role_child(_Role, [usb | _]) -> nothing;', to: 'role_child(_Role, [usb | _]) -> named;',
              tests: 'erx_inspect_worker_tests', caught_by: 'the_usb_literal_follows_the_device_role_test'),
    Fault.new(name: 'an unreadable device table read as no device', file: WORKER,
              from: "device_named({_Device, _Rest}, \#{table := unavailable}) ->\n    unknown;",
              to: "device_named({_Device, _Rest}, \#{table := unavailable}) ->\n    nothing;",
              tests: 'erx_inspect_worker_tests', caught_by: 'an_unreadable_device_table_fails_the_query_test'),
    Fault.new(name: 'a device checked before the scope check', file: WORKER,
              from: '{{ok, _Owner}, {ok, #{pattern := Pattern}}} -> device_segment(Pattern, Path);',
              to: '{_Reach, {ok, #{pattern := Pattern}}} -> device_segment(Pattern, Path);',
              tests: 'erx_inspect_worker_tests', caught_by: 'a_scoped_caller_reaches_no_device_path_test'),
    Fault.new(name: 'a path visible all open to a scoped caller', file: INSPECTOR,
              from: "        true -> error;\n        false -> reachable(Path, lists:member(owner, Visible), Scope)",
              to: "        true -> {ok, machine};\n        false -> reachable(Path, lists:member(owner, Visible), Scope)",
              tests: 'erx_inspect_worker_tests', caught_by: 'a_scoped_caller_reaches_no_device_path_test'),
    Fault.new(name: "a service's path asked of a domain named like the service", file: WORKER,
              from: '#{Service := Name} -> {served, Name}', to: '#{Service := _Name} -> {served, Service}',
              tests: ROUTE, caught_by: 'a_configured_servers_service_is_asked_of_its_agent_test'),
    Fault.new(name: 'a service no service row declares present', file: WORKER,
              from: '{{ok, Service}, _ServedBy} -> not maps:is_key(Service, Servers);',
              to: '{{ok, _Service}, _ServedBy} -> false;',
              tests: ROUTE, caught_by: 'a_service_no_row_declares_names_nothing_test'),
    Fault.new(name: "a service's record scoped as the machine's", file: WORKER,
              from: 'erx_inspector:scoped(Record, erx_inspector:owner(Path), Scope);',
              to: '_ = Path, erx_inspector:scoped(Record, machine, Scope);',
              tests: ROUTE, caught_by: 'a_services_owner_attributes_follow_its_grant_test'),
    Fault.new(name: "an agent that answers any service's path", file: AGENT,
              from: '{ok, Service} -> erx_serves:find(Service) =:= {ok, ?ERX_SERVICE_SVC};',
              to: '{ok, _Service} -> true;',
              tests: ROUTE, caught_by: 'an_agent_answers_only_the_services_it_declares_test')
  ].freeze

  def test_kernel_record_cases_pass_under_eunit
    eunit('erx_kernel_records_tests')
  end

  def test_inspector_cases_pass_under_eunit
    eunit('erx_inspector_tests')
  end

  def test_start_table_record_cases_pass_under_eunit
    eunit('erx_app_records_tests')
  end

  def test_clock_record_cases_pass_under_eunit
    eunit('erx_time_records_tests')
  end

  def test_runtime_agent_cases_pass_under_eunit
    eunit('erx_inspect_agent_tests')
  end

  def test_query_worker_cases_pass_under_eunit
    eunit('erx_inspect_worker_tests')
  end

  def test_inspect_facet_cases_pass_under_eunit
    eunit('erx_inspect_facet_tests')
  end

  def test_service_route_cases_pass_under_eunit
    eunit(ROUTE)
  end

  def test_the_cases_catch_each_seeded_fault
    FAULTS.each do |fault|
      source = File.read(File.join(ROOT, fault.file))
      assert_includes source, fault.from, fault.name
      run = eunit_run(fault.tests, replaced: { fault.file => source.sub(fault.from, fault.to) })
      refute run.passed, "#{fault.name} passed:\n#{run.text}"
      assert_match(/#{fault.caught_by}[^\n]*\*(failed|timed out)\*/, run.report, "#{fault.name}:\n#{run.text}")
    end
  end

  private

  def eunit(suite)
    run = eunit_run(suite)
    assert run.passed, run.text
    assert_match(ErlangBuild::EUNIT_SUMMARY, run.report)
  end

  # Compiles the applications and the suites, with replaced as ErlangBuild.compile takes it,
  # and runs Suite's cases (EunitRun); the route suite's against its own erx_schema.
  def eunit_run(suite, replaced: {})
    replaced = replaced.merge(SCHEMA => route_schema) if suite == ROUTE
    Dir.mktmpdir('erx-inspector-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      report, errors, status = Open3.capture3('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell',
                                              '-kernel', 'logger', LOGGER_TO_STDERR, '-pa', work,
                                              '-eval', ErlangBuild.eunit_eval(suite, keep_log: true),
                                              chdir: work, stdin_data: '')
      EunitRun.new(passed: ErlangBuild.eunit_passed?(report, status), report: report, text: "#{report}\n--- standard error ---\n#{errors}")
    end
  end

  # erx_schema generated from a copy of abi/ whose inspection.txt ends with ROUTE_PATHS.
  def route_schema
    @route_schema ||= Dir.mktmpdir('erx-route-schema') do |root|
      FileUtils.cp_r(File.join(ROOT, 'abi'), root)
      File.write(File.join(root, 'abi/inspection.txt'), ROUTE_PATHS, mode: 'a')
      schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: root))
      Erx::ABI::InspectionEmitter.erlang(schema.inspection, schema)
    end
  end
end
