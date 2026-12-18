# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_suite'
require_relative '../../tools/lib/erx/function_api'
require_relative '../../tools/lib/erx/native_boot'
require_relative '../../tools/lib/erx/native_console_ring'
require_relative '../../tools/lib/erx/native_crash'
require_relative '../../tools/lib/erx/native_domain'
require_relative '../../tools/lib/erx/native_irq'
require_relative '../../tools/lib/erx/native_kernel_trap'
require_relative '../../tools/lib/erx/native_lock'
require_relative '../../tools/lib/erx/native_memory'
require_relative '../../tools/lib/erx/native_musl'
require_relative '../../tools/lib/erx/native_seeds'
require_relative '../../tools/lib/erx/native_semaphore_race'
require_relative '../../tools/lib/erx/native_space'
require_relative '../../tools/lib/erx/native_syscall_fuzz'
require_relative '../../tools/lib/erx/native_threads'
require_relative '../../tools/lib/erx/native_task'
require_relative '../../tools/lib/erx/native_watchdog'
require_relative '../fixtures/generated_tree'

# The threads, watchdog, task, interrupt, lock, space, domain, function-API, memory, crash,
# boot and musl suites' seeded failures (docs/design-fiasco.md, "Verification"): each seed breaks
# one thing in a copy of the sources, and the suite's run under HVF must say so,
# naming the case. A seed that makes no difference means its case does not run the code
# it claims to. The native bench guests' seeded builds
# (docs/design-bench.md, "Verification") boot here too, each of whose cells must show its
# fault. The seeds are Erx::NativeSeeds's, whose anchors `make check` checks. Each boots
# QEMU and those that lose a wake wait out the guest's patience, so `make check` excuses
# this file (STANDALONE_INTEGRATION_TESTS in tools/erx) and `make check-native-seeds` runs it.
# Needs ERX_CLANG, ERX_LLD and a built kernel; a missing tool is a failure, not a skip.
class NativeSeedsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # What the seeded suites compile, at the same paths as in the tree: the interrupt
  # root takes erx_device's C from ERTS's NIF directory, the musl root's CPU feature
  # code musl's aarch64 hwcap header, and every program the generated tree's sources
  # and headers.
  COPIED = %w[include kernel liberx test otp/erts/emulator/nifs/erxos build/gen musl/arch/aarch64/bits].freeze
  # The seeded fuzz campaign's budget. A gate send that writes past the root's message
  # registers is about one in 2,000 (an even word count of 62, a zero last register, two or
  # more items), and the campaign makes some 800 gate sends a second.
  FUZZ_SECONDS = 120

  def run_suite(source, seed)
    case seed.suite
    when :threads then Erx::NativeThreads::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :task then Erx::NativeTask::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :watchdog then Erx::NativeWatchdog::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :irq then Erx::NativeIrq::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :lock then Erx::NativeLock::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :space then Erx::NativeSpace::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :domain then Erx::NativeDomain::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :function_api then Erx::FunctionApi::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :memory then Erx::NativeMemory::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :crash then Erx::NativeCrash::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :boot then Erx::NativeBoot::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :musl then Erx::NativeMusl::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    end
  end

  # A seed of its own kind: a second kernel build holds its up open
  # while a down's timeout races it. Only this suite boots that kernel, which is why the
  # QEMU gate's roster leaves it to this target. It builds first: building the test kernel
  # on inputs newer than the last build deletes what the other seeds link against.
  def test_an_up_held_across_a_timed_down
    ran = Erx::NativeSemaphoreRace::Run.new(root: ROOT).call(accels: %w[hvf], cpus: [4], build: true)
    assert_equal %w[hvf-4cpu], ran.keys
  end

  # The lock's cases unseeded, the run its seeds are checked against: a waiter at the
  # ceiling takes a lock held at the base on its CPU, the counter the lock guards across
  # CPUs is exact, a cancelled down waits on, and no unlock leaves a credit behind.
  def test_the_backend_lock_cases_pass
    ran = Erx::NativeLock::Run.new(root: ROOT).call(accels: %w[hvf], cpus: [1], build: false)
    assert_equal %w[hvf-1cpu], ran.keys
  end

  # A seed of the kernel's own: the kill of a thread that never started stays pending
  # on the offline CPU it sits on, so no deletion of the unstarted case clears its
  # index's marker and the indices run out.
  def test_an_unstarted_threads_kill_left_on_no_cpu
    error = assert_raises(Erx::Error) do
      Erx::NativeThreads::Run.new(root: ROOT, kernel_seed: 'ERX_TEST_KILL_UNMIGRATED').call(accels: %w[hvf], cpus: [1], build: true)
    end
    assert_match(/unstarted_deleted FAILED/, error.message)
  end

  # A seed of the kernel's ready-queue placement: every wake queued at the front of its
  # level runs the wake order case's threads last in, first out.
  def test_every_wake_to_the_front
    error = assert_raises(Erx::Error) do
      Erx::NativeTask::Run.new(root: ROOT, kernel_seed: 'ERX_TEST_WAKE_TO_FRONT').call(accels: %w[hvf], cpus: [1], build: true)
    end
    assert_match(/wake_order FAILED/, error.message)
  end

  # A seed of the kernel's own (docs/design-fiasco.md, "Verification", FP state): a switch
  # that saves the FP state of the thread it leaves but restores none for the thread it
  # enters, so the second task of the FP state case reads the first's vector registers.
  def test_the_switch_skips_the_fp_restore
    error = assert_raises(Erx::Error) do
      Erx::NativeTask::Run.new(root: ROOT, kernel_seed: 'ERX_TEST_FP_RESTORE_SKIPPED').call(accels: %w[hvf], cpus: [1], build: true)
    end
    assert_match(/task: fp_state FAILED/, error.message)
  end

  # A seed of the kernel's own: a release-configuration kernel that loads from an
  # unmapped address in kernel mode must enter the machine stop, record the trap
  # in a brief record's fault field and end the machine through PSCI, which a
  # kernel that kills the faulting thread and returns never does.
  def test_a_kernel_trap_ends_a_release_kernel
    serial = File.binread(Erx::NativeKernelTrap::Run.new(root: ROOT).call(accel: 'hvf', build: true))
    Erx::NativeKernelTrap.judge(serial)
  end

  # A seed of the kernel's own: a release test kernel whose marked receive warns once,
  # which the root must log as a kernel record and nothing else may show, and then
  # overflows the ring and traps, whose stop must write the loss and its report once,
  # and no trap dump.
  def test_the_kernels_lines_reach_the_log
    serial = File.binread(Erx::NativeConsoleRing::Run.new(root: ROOT).call(build: true))
    assert_equal({ trap_dumps: 0, stops: 1 },
                 { trap_dumps: serial.scan('EXCEPTION:').size, stops: serial.scan('erx: kernel stop: kernel trap').size })
  end

  # A seed of the kernel's own (docs/design-fiasco.md, "Verification", the fuzz campaign's
  # row): a release test kernel with the bound removed from L4_snd_item_iter::next. The
  # campaign must reach the defect, which the kernel's line at its first write past a
  # receiver's message registers shows, so the case cannot pass without it, and must then
  # name a task whose void items the kernel wrote, as zeros, past the root's service
  # thread's message registers, which only the root's UTCB canary sees, and report no
  # failure of its own. The corpus's record of this seed, which every run replays first,
  # must find it again too.
  def test_the_fuzz_campaign_finds_the_send_item_bound_removed
    outcome = Erx::NativeSyscallFuzz::Run.new(root: ROOT, seeded: true).call(accel: 'hvf', seconds: FUZZ_SECONDS, build: true)
    assert_includes File.binread(outcome.serial), Erx::NativeSyscallFuzz::KERNEL_SEED_PASSED, 'no send passed the removed bound'
    assert_empty outcome.failures, 'the campaign failed on its own'
    changed = outcome.findings.grep(/\Around \d+: memory outside the domain changed in the root's service thread's UTCB; tasks /)
    refute_empty changed, "the campaign named no task that changed the root's UTCB: #{outcome.lines.join('; ')}"
    again = outcome.findings.grep(/\Acorpus send-items-past-the-bound\.txt seed \h{16}: round \d+: memory outside the domain changed in the root's service thread's UTCB; /)
    refute_empty again, "the corpus's record of the seed did not find it again: #{outcome.lines.join('; ')}"
  end

  # Each native bench guest's seeded build (Erx::NativeBench::GUESTS), booted as the
  # native landing boot is (BenchSuite::BOOTS); its seed's own lambda judges the cells. One
  # test method per seed, named for its benchmark and seed: test_the_wake_bench_seed_lost_wake
  # and so on.
  Erx::NativeBench::GUESTS.each do |benchmark, guest|
    guest.seeds.each do |seed|
      define_method("test_the_#{benchmark}_bench_seed_#{seed.name.tr(' ', '_')}") do
        boot = Erx::BenchSuite::BOOTS.fetch('native')
        cpus = boot.cpus
        seeded = Erx::NativeBench::Run.new(root: ROOT).call(benchmark, accel: boot.kind.delete_prefix('qemu-'), cpus: cpus,
                                                                       seed: seed)
        asked = Erx::NativeBench.asked(Erx::BenchSuite.benchmark(benchmark), cpus: cpus)
        assert seed.caught.call(Erx::NativeBench.cells(seeded, asked)), "the seeded #{seed.name} was not caught"
      end
    end
  end

  # A copy of the tree's sources in directory, with each plant's from replaced by its to in its
  # file, in order; `make check` has checked that the file holds each from text exactly once.
  def seed_tree(directory, *plants)
    COPIED.each do |entry|
      parent = File.join(directory, File.dirname(entry))
      FileUtils.mkdir_p(parent)
      FileUtils.cp_r(File.join(ROOT, entry), parent)
    end
    plants.each do |plant|
      path = File.join(directory, plant.file)
      File.write(path, File.read(path).sub(plant.from) { plant.to })
    end
  end

  Erx::NativeSeeds::SEEDS.each do |name, seed|
    define_method("test_#{name.tr(' ', '_')}") do
      Dir.mktmpdir('erx-native-seed-') do |directory|
        seed_tree(directory, *seed.plants)
        error = assert_raises(Erx::Error) { run_suite(directory, seed) }
        assert_match seed.expected, error.message
      end
    end
  end

  # The system-call fuzz campaign's memory check (docs/design-fiasco.md, "The system-call fuzz
  # campaign"): a write planted in the root's canary during a round, or in the neighbour's,
  # stands for the kernel writing memory outside the fuzz task, and must be the round's
  # finding, with no task's UTCB finding beside it on the unseeded kernel. One test method per
  # side: test_the_syscall_fuzz_memory_check_catches_a_write_in_the_root and _neighbour.
  Erx::NativeSeeds::SYSFUZZ_PLANTS.each do |side, plant|
    define_method("test_the_syscall_fuzz_memory_check_catches_a_write_in_the_#{side}") do
      Dir.mktmpdir('erx-native-seed-') do |directory|
        seed_tree(directory, plant)
        outcome = Erx::NativeSyscallFuzz::Run.new(root: ROOT, source: directory).call(accel: 'hvf', seconds: 2, build: false)
        changed = outcome.findings.grep(/\Around \d+: memory outside the domain changed in the /)
        assert_equal [1, 2], changed.map { |finding| finding[/\d+/].to_i }, outcome.lines.join("\n")
        assert(changed.all? { |finding| finding.include?("changed in the #{side};") }, outcome.lines.join("\n"))
        assert_empty outcome.findings.grep(/service thread's UTCB/), outcome.lines.join("\n")
      end
    end
  end
end
