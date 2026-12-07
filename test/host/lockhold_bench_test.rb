# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/lockhold_bench'
require_relative '../../tools/lib/erx/platform'

# The lockhold bench's pure parts (docs/design-bench.md, "7. `lockhold`: a runtime's locks
# beside another runtime"): its manifest gives the system principal the system share's
# rate, leaves out the network domain and moves storage to a smaller share; the created
# domains' request asks for the machine's CPUs, its runtime starting a scheduler on each; and the run
# line passes every declared cell and the profile's sizes.
class LockholdBenchTest < Minitest::Test
  Bench = Erx::LockholdBench
  ROOT = File.expand_path('../..', __dir__)
  DOMAIN = Erx::MediumBoot::Domain.new(runtime: 1, jit: 2, release: 3, release_files: 4)

  def manifest
    @manifest ||= Bench.manifest(Erx::SystemDomain.machine(Erx::Platform.development(ROOT)).platform, root: ROOT)
  end

  def test_the_system_principal_takes_the_system_shares_rate_and_the_system_domain_the_users_one
    share = Erx::Manifest::Edit.referenced(manifest, record: 'principal system', field: 'grant')
    assert_equal 'share users', share.header
    assert_equal [15, 31_000_000, 3100], %w[cpuset quota_ns capacity_mcpu].map { |field| share.decimal(field) }
    assert_equal [9_000_000, 900], %w[quota_ns capacity_mcpu].map { |field| Erx::Manifest::Edit.value(manifest, record: 'share system', field: field) }
  end

  def test_the_network_domain_is_left_out_and_storage_takes_the_configured_domains_share
    domains = Erx::Manifest::Frontend.read(manifest).records.fetch('domain').map(&:name)
    refute_includes domains, Bench::DROPPED
    assert_equal 'share eighth', Erx::Manifest::Edit.referenced(manifest, record: 'limits storage', field: 'grant').header
  end

  def test_a_created_domain_asks_for_the_machines_cpus_and_a_scheduler_on_each
    [[4, 15, 31_000_000], [1, 1, 10_000_000]].each do |cpus, cpuset, quota|
      spec = Bench.spec(manifest, DOMAIN, cpus: cpus)
      assert_includes spec, "cpuset=>#{cpuset},"
      assert_includes spec, "quota_ns=>#{quota},"
      # beam reads its own flags, -S not erlexec's +S, and halts on +S with its usage
      # text; the pool already gives a scheduler for each whole CPU of the rate.
      assert_includes spec, "args=>#{Erx::MediumBoot.binary_args(Erx::MediumBoot::UP_ARGS)},"
    end
  end

  def test_the_run_line_passes_every_declared_cell_and_the_landing_sizes
    steps = Bench.exchanges({ 'erx_bench_hist' => 'a' * 10, 'erx_lockhold_bench' => 'b' * 10 }, Bench.asked, spec: '#{}')
    line = steps.last.line
    assert line.start_with?('[io:put_chars([LhL,$\\n])||LhL<-erx_bench_hist:run([{erx_lockhold_bench,')
    assert_includes line, '{erx_lockhold_bench,#{warmup=>10,samples=>100,ops=>1000,'
    assert_includes line, ',spec=>#{},beam=>iolist_to_binary([Lh1x0]),'
    %w[idle spinner w6].product(%w[ets-counter own-counter]).each do |load, operation|
      assert_includes line, "\#{operation=><<\"#{operation}\">>,load=><<\"#{load}\">>}"
    end
  end

  # The guest cuts every wait to run_ms from its start, so whatever fails it prints its
  # cells inside the harness's deadline, with the margin left for what it does not bound.
  def test_the_run_line_gives_the_guest_the_harness_deadline_less_its_margin
    run = Bench.exchanges({ 'erx_bench_hist' => 'a', 'erx_lockhold_bench' => 'b' }, Bench.asked, spec: '#{}').last
    assert_equal Bench::RUN_SECONDS, run.seconds
    assert_predicate Bench::RUN_MARGIN_SECONDS, :positive?
    assert_includes run.line, ",run_ms=>#{(Bench::RUN_SECONDS - Bench::RUN_MARGIN_SECONDS) * 1000},"
  end

  # A 4-CPU run's guest lines (test/fixtures/lockhold_measured.serial): each cell's
  # median round and the operations a second there, every process's ops over it.
  def test_the_report_gives_each_measured_cell_its_median_and_rate
    report = Bench.report(fixture('lockhold_measured.serial'), context: { 'cpus' => 4 }, timed_out: false)
    assert report.fetch('complete')
    figures = report.fetch('cells').to_h do |cell|
      [[cell['operation'], cell['load']], cell.values_at('ops_per_second', 'median_us', 'max_us')]
    end
    assert_equal 6, figures.size
    assert_equal [4_825_213, 1658.0, 4122.2], figures.fetch(%w[ets-counter idle])
    assert_equal [41_793_571, 191.4, 235.8], figures.fetch(%w[own-counter w6])
  end

  # A run whose victim never came up: every cell failed, with its reason and no figures.
  def test_a_failed_cell_keeps_its_reason_and_has_no_figures
    report = Bench.report(fixture('lockhold_failed.serial'), context: { 'cpus' => 4 }, timed_out: false)
    refute report.fetch('complete')
    assert_equal 6, report.fetch('cells').size
    report.fetch('cells').each do |cell|
      assert_equal 'failed', cell['status']
      assert_match(/\Athe victim domain did not come up: /, cell['reason'])
      refute cell.key?('ops_per_second')
    end
  end

  def fixture(name) = File.binread(File.join(ROOT, 'test/fixtures', name))
end
