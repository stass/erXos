# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_suite'
require_relative '../../tools/lib/erx/native_console_ring'
require_relative '../../tools/lib/erx/native_irq'
require_relative '../../tools/lib/erx/native_kernel_trap'
require_relative '../../tools/lib/erx/native_semaphore_race'
require_relative '../../tools/lib/erx/native_syscall_fuzz'
require_relative '../../tools/lib/erx/native_threads'
require_relative '../../tools/lib/erx/native_task'
require_relative '../../tools/lib/erx/native_watchdog'
require_relative '../fixtures/generated_tree'

# The threads, watchdog, task and interrupt suites' seeded failures (docs/design-fiasco.md,
# "Verification"): each seed breaks one thing in a copy of the sources, and the suite's
# run under HVF must say so, naming the case. A seed that makes no difference means its
# case does not run the code it claims to. The native bench guests' seeded builds
# (docs/design-bench.md, "Verification") boot here too, each of whose cells must show its
# fault. Each boots QEMU and those that lose a wake wait out the guest's patience, so
# `make check` excuses this file (STANDALONE_INTEGRATION_TESTS in tools/erx) and
# `make check-native-seeds` runs it.
# Needs ERX_CLANG, ERX_LLD and a built kernel; a missing tool is a failure, not a skip.
class NativeSeedsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # What the seeded suites compile, at the same paths as in the tree: the interrupt
  # root takes erx_device's C from ERTS's NIF directory, and every program the
  # generated tree's sources and headers.
  COPIED = %w[include kernel liberx test otp/erts/emulator/nifs/erxos build/gen].freeze
  THREAD = 'liberx/backend/fiasco/thread.c'
  SERVICE = 'liberx/backend/fiasco/service.c'
  WATCHDOG = 'liberx/backend/fiasco/watchdog_thread.c'
  TASK = 'liberx/backend/fiasco/service_task.c'
  END_PATH = 'liberx/backend/fiasco/end.c'
  PARK = 'liberx/backend/core/park_table.c'
  IRQ = 'liberx/backend/fiasco/irq.c'
  DISPATCHER = 'liberx/backend/fiasco/park.c'
  IRQ_GUEST = 'test/guest/native_irq/guest.c'
  ACK_BODY = "\tif (status == ERX_OK && object->made)\n\t\t(void)l4_irq_unmask(irq_cap(object));\n"
  REAP_CALL = "\tif (erx_fiasco_service_call(ERX_FIASCO_CALL_THREAD_REAP, &request, sizeof(request), &reply) != ERX_OK)\n" \
              "\t\treaper_refused(\"erx: reaper: the service refused a deletion\\n\");\n"
  CLEAR = "\tif (record->clear_word != 0) {\n" \
          "\t\tatomic_store_explicit((_Atomic uint32_t *)(uintptr_t)record->clear_word, 0, memory_order_release);\n" \
          "\t\t(void)erx_umtx_wake(record->clear_word, 1);\n" \
          "\t}\n"
  # The seeded fuzz campaign's budget. A gate send that writes past the root's message
  # registers is about one in 2,000 (an even word count of 62, a zero last register, two or
  # more items), and the campaign makes some 800 gate sends a second.
  FUZZ_SECONDS = 120
  Seed = Data.define(:file, :from, :to, :suite, :cpus, :expected)
  SEEDS = {
    # The quantum case's seed (docs/design-bench.md, "Verification"): a thread takes no slice
    # from its domain's record, so its quantum is Fiasco's 10 ms default. Taking a sub-space
    # row's own record instead is refused by the chokepoint fiasco-domain-band-opaque.
    'the domain slice dropped' => Seed.new(file: SERVICE, from: "base, domain.slice_us);\n",
                                           to: "base, 0);\n", suite: :task, cpus: 1, expected: /quantum FAILED/),
    'the clear before the deletion' => Seed.new(file: THREAD, from: REAP_CALL + "\tif (record->release_size", to: "#{CLEAR}#{REAP_CALL}\tif (record->release_size",
                                                suite: :threads, cpus: 4, expected: /join_loop FAILED/),
    'the clear removed' => Seed.new(file: THREAD, from: CLEAR, to: '', suite: :threads, cpus: 1, expected: /join_loop FAILED/),
    'the range not released' => Seed.new(file: THREAD, from: "record->release_size = size;\n", to: "record->release_size = 0;\n\t(void)size;\n",
                                         suite: :threads, cpus: 1, expected: /detached_loop FAILED/),
    'the mask ignored' => Seed.new(file: SERVICE, from: "\tparam.affinity = l4_sched_cpu_set(0, 0, (l4_umword_t)1 << cpu);\n", to: "\t(void)cpu;\n",
                                   suite: :threads, cpus: 4, expected: /affinity_each_cpu FAILED/),
    'the epoch comparison removed' => Seed.new(file: PARK, from: "if (park->group_epoch != event->group_seen || park->slot_epoch[slot] != event->slot_seen)\n\t\t\treturn ((erx_backend_park_result_t){ .action = ERX_BACKEND_PARK_RETURN });\n", to: '',
                                               suite: :threads, cpus: 1, expected: /park_alone FAILED/),
    'the trampoline omits the thread pointer' => Seed.new(file: 'liberx/backend/fiasco/arch/aarch64/thread_start.S', from: "\tmsr\ttpidr_el0, x11\n", to: '',
                                                          suite: :threads, cpus: 1, expected: /tls_and_arg FAILED/),
    'the failed start deletes nothing' => Seed.new(file: SERVICE, from: "\tif (!service_thread_steps(task, index, ip)) {\n\t\terx_fiasco_thread_delete(task, index);\n", to: "\tif (!service_thread_steps(task, index, ip)) {\n",
                                                   suite: :threads, cpus: 1, expected: /failed_start FAILED/),
    'the watchdog never ends the machine' => Seed.new(file: WATCHDOG, from: "\t\tif (step.action == ERX_WATCHDOG_END)\n\t\t\terx_fiasco_end_watchdog(&step.end);\n", to: '',
                                                      suite: :watchdog, cpus: 1, expected: /UNCAUGHT/),
    'a missed pet powers off' => Seed.new(file: END_PATH, from: 'machine_end(ERX_FIASCO_END_PET);',
                                          to: 'machine_end(ERX_FIASCO_END_ASKED_OFF);', suite: :watchdog, cpus: 1, expected: /did not end by a reset/),
    'the read-write alias mapped read-execute' => Seed.new(file: 'liberx/backend/core/vm_table.c', from: 'addr + done, prot);', to: 'addr + done, ERX_PROT_RX);',
                                                           suite: :task, cpus: 1, expected: /service FAILED/),
    'the thread deletion skipped' => Seed.new(file: TASK, from: "\t\t\ttask_delete(erx_fiasco_task_thread_cap(task, index));\n", to: "\t\t\tcontinue;\n",
                                              suite: :task, cpus: 1, expected: /service FAILED/),
    # The create path's error exit closes the range table too, so the seed anchors on the teardown's pair.
    'the memory step skipped' => Seed.new(file: TASK, from: "\terx_fiasco_gate_task_gone(task);\n\terx_fiasco_vm_task_close(task);\n",
                                          to: "\terx_fiasco_gate_task_gone(task);\n",
                                          suite: :task, cpus: 1, expected: /service FAILED/),
    'the pets ignored' => Seed.new(file: WATCHDOG, from: "\t\tif (pet != last_pet) {", to: "\t\tif (false && pet != last_pet) {",
                                   suite: :watchdog, cpus: 1, expected: /exited before completing its transcript/),
    'the ack removed' => Seed.new(file: IRQ, from: ACK_BODY, to: '',
                                  suite: :irq, cpus: 1, expected: /a lost wake/),
    'the listed flag ignored' => Seed.new(file: PARK, from: 'if ((park->listed & (UINT64_C(1) << event->object)) == 0) {', to: '{',
                                          suite: :irq, cpus: 1, expected: /status page's ready disagrees/),
    'the interlock removed' => Seed.new(file: PARK, from: "if (park->group_epoch != event->group_seen || park->slot_epoch[slot] != event->slot_seen)\n\t\t\treturn ((erx_backend_park_result_t){ .action = ERX_BACKEND_PARK_RETURN });\n", to: '',
                                        suite: :irq, cpus: 1, expected: /a trigger before the park was lost/),
    'the dispatcher triggers nothing' => Seed.new(file: DISPATCHER, from: "\t\terx_fiasco_group_signal((uint32_t)record);\n", to: "\t\tcontinue;\n",
                                                  suite: :irq, cpus: 1, expected: /a lost wake/),
    'the hook before the park removed' => Seed.new(file: IRQ_GUEST, from: "\ttrigger_and_see(irq_soft);\n\tif (erx_park(group, slot,", to: "\tif (erx_park(group, slot,",
                                                   suite: :irq, cpus: 1, expected: /a trigger before the park was lost/),
    'a task binds into a group it does not home' => Seed.new(file: IRQ, from: "\tif (!irq_group_allowed(task, group) || (object->group", to: "\tif ((object->group",
                                                             suite: :irq, cpus: 1, expected: /the holder's status 30 FAILED/),
    'a bind opens a pending line' => Seed.new(file: IRQ, from: "\tif (object->opened)\n\t\t(void)l4_irq_unmask", to: "\tif (true)\n\t\t(void)l4_irq_unmask",
                                              suite: :irq, cpus: 1, expected: /a pending line delivered at its bind, before its first ack FAILED/),
    'a task makes an IRQ object' => Seed.new(file: IRQ, from: "\tif (task != ERX_FIASCO_TASK_ROOT && request->kind != ERX_IRQ_SOFT)\n", to: "\tif (task != ERX_FIASCO_TASK_ROOT && request->kind == ERX_IRQ_MSI)\n",
                                             suite: :task, cpus: 1, expected: /irq_refused FAILED/)
  }.freeze

  def run_suite(source, seed)
    case seed.suite
    when :threads then Erx::NativeThreads::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :task then Erx::NativeTask::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :watchdog then Erx::NativeWatchdog::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
    when :irq then Erx::NativeIrq::Run.new(root: ROOT, source: source).call(accels: %w[hvf], cpus: [seed.cpus], build: false)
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

  # A seed of the kernel's own: the kill of a thread that never started stays pending
  # on the offline CPU it sits on, so no deletion of the unstarted case clears its
  # index's marker and the indices run out.
  def test_an_unstarted_threads_kill_left_on_no_cpu
    error = assert_raises(Erx::Error) do
      Erx::NativeThreads::Run.new(root: ROOT, kernel_seed: 'ERX_TEST_KILL_UNMIGRATED').call(accels: %w[hvf], cpus: [1], build: true)
    end
    assert_match(/unstarted_deleted FAILED/, error.message)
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

  # A copy of the tree's sources in directory, with from replaced by to in file.
  def seed_tree(directory, file, from, to)
    COPIED.each do |entry|
      parent = File.join(directory, File.dirname(entry))
      FileUtils.mkdir_p(parent)
      FileUtils.cp_r(File.join(ROOT, entry), parent)
    end
    path = File.join(directory, file)
    text = File.read(path)
    assert_equal 1, text.scan(from).size, 'the seed no longer applies to exactly one place'
    File.write(path, text.sub(from) { to })
  end

  SEEDS.each do |name, seed|
    define_method("test_#{name.tr(' ', '_')}") do
      Dir.mktmpdir('erx-native-seed-') do |directory|
        seed_tree(directory, seed.file, seed.from, seed.to)
        error = assert_raises(Erx::Error) { run_suite(directory, seed) }
        assert_match seed.expected, error.message
      end
    end
  end

  # The system-call fuzz campaign's memory check (docs/design-fiasco.md, "The system-call fuzz
  # campaign"): a write planted in the root's canary during a round, or in the neighbour's,
  # stands for the kernel writing memory outside the fuzz task, and must be the round's
  # finding, with no task's UTCB finding beside it on the unseeded kernel. One test method per side: test_the_syscall_fuzz_memory_check_catches_a_write_in_the_root
  # and _neighbour.
  SYSFUZZ_PLANTS = {
    'root' => ['test/guest/syscall_fuzz/guest.c', "\troot_kept = sysfuzz_canary_kept(canary, key);\n",
               "\tcanary[SYSFUZZ_CANARY_WORDS - 1] ^= 1;\n\troot_kept = sysfuzz_canary_kept(canary, key);\n"],
    'neighbour' => ['test/guest/syscall_fuzz/program.c', "\tstatus = neighbour_calls();\n",
                    "\tstatus = neighbour_calls();\n\tcanary[0] ^= 1;\n"]
  }.freeze

  SYSFUZZ_PLANTS.each do |side, (file, from, to)|
    define_method("test_the_syscall_fuzz_memory_check_catches_a_write_in_the_#{side}") do
      Dir.mktmpdir('erx-native-seed-') do |directory|
        seed_tree(directory, file, from, to)
        outcome = Erx::NativeSyscallFuzz::Run.new(root: ROOT, source: directory).call(accel: 'hvf', seconds: 2, build: false)
        changed = outcome.findings.grep(/\Around \d+: memory outside the domain changed in the /)
        assert_equal [1, 2], changed.map { |finding| finding[/\d+/].to_i }, outcome.lines.join("\n")
        assert(changed.all? { |finding| finding.include?("changed in the #{side};") }, outcome.lines.join("\n"))
        assert_empty outcome.findings.grep(/service thread's UTCB/), outcome.lines.join("\n")
      end
    end
  end
end
