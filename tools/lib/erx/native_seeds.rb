# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  # The native suites' seeded faults (docs/design-fiasco.md, "Verification"), which
  # test/integration/native_seeds_test.rb plants in a copy of the sources and boots under
  # QEMU, and the anchor check `make check` runs on them (Checks).
  #
  # A plant replaces its from text, which must occur exactly once in its file, by its to
  # text. A plant whose from text the source no longer holds plants nothing, so its QEMU
  # run, hours later at the milestone gate, proves nothing about its case; the anchor
  # check refuses such a plant at the landing gate instead, without QEMU.
  module NativeSeeds
    Plant = Data.define(:file, :from, :to)
    # Plants, applied in order, whose suite's run, on cpus CPUs under HVF, must fail naming
    # expected. A check built in layers, each of which refuses alone, takes a plant for each.
    Seed = Data.define(:plants, :suite, :cpus, :expected)

    THREAD = 'liberx/backend/fiasco/thread.c'
    SERVICE = 'liberx/backend/fiasco/service.c'
    STUBS = 'liberx/backend/fiasco/service_stubs.c'
    WATCHDOG = 'liberx/backend/fiasco/watchdog_thread.c'
    TASK = 'liberx/backend/fiasco/service_task.c'
    END_PATH = 'liberx/backend/fiasco/end.c'
    PARK = 'liberx/backend/core/park_table.c'
    IRQ = 'liberx/backend/fiasco/irq.c'
    FAULT_GATE = 'liberx/backend/fiasco/fault_gate.c'
    DISPATCHER = 'liberx/backend/fiasco/park.c'
    WIRE = 'build/gen/liberx/backend/fiasco/generated/wire.c'
    IRQ_GUEST = 'test/guest/native_irq/guest.c'
    LOCK = 'liberx/backend/fiasco/lock.h'
    BAND = 'liberx/backend/fiasco/band.c'
    POOL = 'liberx/backend/fiasco/page_pool.c'
    VM_TABLE = 'liberx/backend/core/vm_table.c'
    POOL_CHECK = "\tif (plan.pages_needed > effects->free_pages())\n\t\treturn (ERX_ENOMEM);\n"
    LOCK_DOWN = "\t(void)erx_fiasco_semaphore_down(lock->semaphore, ERX_FIASCO_UMTX_FOREVER);\n"
    REAP_CALL = "\tif (erx_fiasco_service_call(ERX_FIASCO_CALL_THREAD_REAP, &request, sizeof(request), &reply) != ERX_OK)\n" \
                "\t\treaper_refused(\"erx: reaper: the service refused a deletion\\n\");\n"
    CLEAR = "\tif (record->clear_word != 0) {\n" \
            "\t\tatomic_store_explicit((_Atomic uint32_t *)(uintptr_t)record->clear_word, 0, memory_order_release);\n" \
            "\t\t(void)erx_umtx_wake(record->clear_word, 1);\n" \
            "\t}\n"
    EPOCHS = "if (park->group_epoch != event->group_seen || park->slot_epoch[slot] != event->slot_seen)\n" \
             "\t\t\treturn ((erx_backend_park_result_t){ .action = ERX_BACKEND_PARK_RETURN });\n"

    def self.seed(*plants, suite:, cpus:, expected:) = Seed.new(plants: plants, suite: suite, cpus: cpus, expected: expected)
    private_class_method :seed

    # Rows of docs/design-fiasco.md, "Verification", whose seed a host test plants instead,
    # with no QEMU run: the libc-test canary's (a test not passed or not run, which
    # Erx::LibcTest.canary_problems refuses, test/host/libc_test_test.rb), the service
    # decoder's (the word-count check removed, 'word count unchecked' in
    # test/host/fiasco_umtx_test.rb) and the function-API set's (a refusal changed in the
    # hosted backend, 'a line is created' and 'an MSI is created' in
    # test/host/hosted_function_api_test.rb).
    SEEDS = {
      # The quantum case's seed (docs/design-bench.md, "Verification"): a thread takes no slice
      # from its domain's record, so its quantum is Fiasco's 10 ms default. Taking a sub-space
      # row's own record instead is refused by the chokepoint fiasco-domain-band-opaque.
      'the domain slice dropped' => seed(Plant[SERVICE, "base, domain.slice_us);\n", "base, 0);\n"],
                                         suite: :task, cpus: 1, expected: /quantum FAILED/),
      # The CPU ceiling's seed (docs/design-fiasco.md, "Verification", CPU ceiling): a thread
      # that set a mask takes that mask's lowest CPU, not narrowed to its domain's set, so the
      # spinner moved by a raw mask of every CPU lands on CPU 0, the echo's.
      'the narrowing skipped' =>
        seed(Plant[SERVICE, "\tconst uint32_t cpu = erx_seat_cpu(&domain.run, row->seat[index], mask != 0 ? mask : domain.run.cpuset);\n",
                   "\tconst uint32_t cpu = row->affinity[index] != 0 ? (uint32_t)__builtin_ctzll(row->affinity[index]) :\n" \
                   "\t    erx_seat_cpu(&domain.run, row->seat[index], domain.run.cpuset);\n\t(void)mask;\n"],
             suite: :task, cpus: 4, expected: /cpu_ceiling FAILED/),
      'the clear before the deletion' => seed(Plant[THREAD, "#{REAP_CALL}\tif (record->release_size", "#{CLEAR}#{REAP_CALL}\tif (record->release_size"],
                                              suite: :threads, cpus: 4, expected: /join_loop FAILED/),
      'the clear removed' => seed(Plant[THREAD, CLEAR, ''], suite: :threads, cpus: 1, expected: /join_loop FAILED/),
      'the range not released' => seed(Plant[THREAD, "record->release_size = size;\n", "record->release_size = 0;\n\t(void)size;\n"],
                                       suite: :threads, cpus: 1, expected: /detached_loop FAILED/),
      'the mask ignored' => seed(Plant[SERVICE, "\tparam.affinity = l4_sched_cpu_set(0, 0, (l4_umword_t)1 << cpu);\n", "\t(void)cpu;\n"],
                                 suite: :threads, cpus: 4, expected: /affinity_each_cpu FAILED/),
      'the epoch comparison removed' => seed(Plant[PARK, EPOCHS, ''], suite: :threads, cpus: 1, expected: /park_alone FAILED/),
      'the trampoline omits the thread pointer' => seed(Plant['liberx/backend/fiasco/arch/aarch64/thread_start.S', "\tmsr\ttpidr_el0, x11\n", ''],
                                                        suite: :threads, cpus: 1, expected: /tls_and_arg FAILED/),
      'the failed start deletes nothing' => seed(Plant[SERVICE, "\tif (!service_thread_steps(task, index, ip)) {\n\t\terx_fiasco_thread_delete(task, index);\n",
                                                 "\tif (!service_thread_steps(task, index, ip)) {\n"],
                                                 suite: :threads, cpus: 1, expected: /failed_start FAILED/),
      'the watchdog never ends the machine' => seed(Plant[WATCHDOG, "\t\tif (step.action == ERX_WATCHDOG_END)\n\t\t\terx_fiasco_end_watchdog(&step.end);\n", ''],
                                                    suite: :watchdog, cpus: 1, expected: /UNCAUGHT/),
      'a missed pet powers off' => seed(Plant[END_PATH, 'machine_end(ERX_FIASCO_END_PET, end->cause);', 'machine_end(ERX_FIASCO_END_ASKED_OFF, end->cause);'],
                                        suite: :watchdog, cpus: 1, expected: /did not end by a reset/),
      'the read-write alias mapped read-execute' => seed(Plant[VM_TABLE, 'addr + done, prot) != 0', 'addr + done, ERX_PROT_RX) != 0'],
                                                         suite: :task, cpus: 1, expected: /service FAILED/),
      # The first half of the teardown's step 1: the task's threads, which the second half's
      # deletion of their semaphores and gate would otherwise find still running. The first case
      # that ends a task, "yield", finds the leak.
      'the thread deletion skipped' => seed(Plant[TASK, "\t\t\tcaps[count++] = erx_fiasco_task_thread_cap(task, index);\n\terx_fiasco_caps_delete(caps, count);\n",
                                            "\t\t\tcontinue;\n\terx_fiasco_caps_delete(caps, count);\n"],
                                            suite: :task, cpus: 1, expected: /yield FAILED/),
      # The create path's error exit closes the range table too, so the seed anchors on the
      # teardown's step 3, after the task object's deletion: the table's record pages stay
      # out of the pool.
      'the memory step skipped' => seed(Plant[TASK, "\ttask_delete(erx_fiasco_task_cap(task));\n\terx_fiasco_vm_task_close(task);\n",
                                        "\ttask_delete(erx_fiasco_task_cap(task));\n"],
                                        suite: :task, cpus: 1, expected: /yield FAILED/),
      'the pets ignored' => seed(Plant[WATCHDOG, "\t\tif (pet != last_pet) {", "\t\tif (false && pet != last_pet) {"],
                                 suite: :watchdog, cpus: 1, expected: /exited before completing its transcript, at checkpoint watchdog-pets\z/),
      # The ack is the holder's own unmask (docs/design-fiasco.md, "Handles"); this one keeps the
      # closed copy's refusal, which the capability's validity answers in the unmask's place,
      # and unmasks nothing. The line stays masked after its first delivery, so the next
      # character's wait is the first case to find the lost wake.
      'the ack removed' => seed(Plant[STUBS, '!l4_msgtag_has_error(l4_irq_unmask(slot))', 'l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, slot)) > 0'],
                                suite: :irq, cpus: 1, expected: /a lost wake/),
      # Within the list's bound, so the repeated delivery case's ten thousand fires overrun
      # nothing: its take returns the object up to a full message's worth of times. The
      # case runs before the once-and-order case, whose status page check sees the same fault.
      'the listed flag ignored' => seed(Plant[PARK, 'if ((park->listed & (UINT64_C(1) << event->object)) == 0) {',
                                              'if (park->ready_count < ERX_BACKEND_PARK_OBJECTS_MAX) {'],
                                        suite: :irq, cpus: 1, expected: /repeated delivery: the take returned the object more than once FAILED/),
      'the interlock removed' => seed(Plant[PARK, EPOCHS, ''], suite: :irq, cpus: 1, expected: /a trigger before the park was lost/),
      # The doorbell flood's seed (docs/design-fiasco.md, "Verification", doorbell flood): a
      # dispatcher, once named, moves to its band's ceiling, so the flood's deliveries preempt
      # the base-level work on its CPU, where the case moves it, and its quantum, run out, no
      # longer puts it behind the work. The guest's deadline or the harness's threshold names it.
      'the dispatcher started at its band\'s ceiling' =>
        seed(Plant[SERVICE, "\tl4_sched_param_t param = l4_sched_param(erx_fiasco_band_levels(row->bands.band).base, domain.slice_us);\n",
                   "\tl4_sched_param_t param = l4_sched_param(row->dispatcher == index + 1 ? erx_fiasco_band_levels(row->bands.band).ceiling :\n" \
                   "\t    erx_fiasco_band_levels(row->bands.band).base, domain.slice_us);\n"],
             suite: :irq, cpus: 4,
             expected: /doorbell flood: the work (took more than \d+ times its unloaded time|did not finish before the case's deadline)/),
      'the dispatcher triggers nothing' => seed(Plant[DISPATCHER, "\t\terx_fiasco_group_signal((uint32_t)record);\n", "\t\tcontinue;\n"],
                                                suite: :irq, cpus: 1, expected: /a lost wake/),
      'the hook before the park removed' => seed(Plant[IRQ_GUEST, "\ttrigger_and_see(irq_soft);\n\tif (erx_park(group, slot,", "\tif (erx_park(group, slot,"],
                                                 suite: :irq, cpus: 1, expected: /a trigger before the park was lost/),
      'a task binds into a group it does not home' => seed(Plant[IRQ, "\tif (!irq_group_allowed(task, to.group))\n\t\treturn (ERX_ETYPE);\n", ''],
                                                           suite: :irq, cpus: 1, expected: /the holder's status 32 FAILED/),
      # The make unmasks the line it binds, so a level line pending at the bind delivers
      # before the holder's first ack.
      'a bind opens a pending line' => seed(Plant[IRQ, "\tobject->made = true;\n\treturn (ERX_OK);\n",
                                            "\tobject->made = true;\n\t(void)l4_irq_unmask(irq_cap(object));\n\treturn (ERX_OK);\n"],
                                            suite: :irq, cpus: 1, expected: /a pending line delivered at its bind, before its first ack FAILED/),
      'a task makes an IRQ object' => seed(Plant[IRQ, "\tif (!erx_fiasco_caller_root(caller) && request->kind != ERX_IRQ_SOFT)\n",
                                           "\tif (!erx_fiasco_caller_root(caller) && request->kind == ERX_IRQ_MSI)\n"],
                                           suite: :task, cpus: 1, expected: /irq_refused FAILED/),
      # The lock's seeds (docs/design-fiasco.md, "Verification", the rows "blocking lock" and
      # "A backend lock across CPUs"). A waiter that spins on the word in place of its down never
      # lets a base-level holder on its CPU run again, so the watcher's window ends.
      'a lock waiter spinning' => seed(Plant[LOCK, LOCK_DOWN, "\twhile (atomic_load_explicit(&lock->count, memory_order_acquire) != 1)\n\t\tcontinue;\n"],
                                       suite: :lock, cpus: 1, expected: /ceiling_over_base FAILED/),
      # An unlock that ups whatever the word was leaves a credit after an uncontended cycle.
      'a lock up left unmatched' => seed(Plant[LOCK, "memory_order_release) != 1)\n", "memory_order_release) >= 1)\n"],
                                         suite: :lock, cpus: 1, expected: /ceiling_over_base FAILED/),
      # A waiter whose cancelled down is not retried goes on without the lock.
      'a cancelled lock down not retried' => seed(Plant[LOCK, LOCK_DOWN,
                                                        "\t(void)l4_semaphore_down((l4_cap_idx_t)lock->semaphore, L4_IPC_NEVER);\n"],
                                                  suite: :lock, cpus: 1, expected: /cancelled_down FAILED/),
      # The native_space rows of docs/design-fiasco.md, "Verification": each seed is its row's, and
      # the case its expected names is the first to fail on it, its row's own unless a note says why.
      "a mapping never released" =>
        seed(Plant["liberx/backend/fiasco/object.c",
                   "\trecord->mappings--;\n",
                   ""],
             suite: :space, cpus: 1, expected: /space: between_tasks FAILED/),
      # Every holder's mapping survives the destroy, so no holder faults.
      "the revoke step removed" =>
        seed(Plant["liberx/backend/fiasco/vm.c",
                   "\tif (!by_records) {\n\t\tfor (uint64_t offset = 0; offset < object->size; offset += ERX_PAGE_SIZE) {\n",
                   "\tif (!by_records && object->size == 0) {\n\t\tfor (uint64_t offset = 0; offset < object->size; offset += ERX_PAGE_SIZE) {\n"],
             suite: :space, cpus: 1, expected: /space: revoke FAILED/),
      "a passed handle keeps its destroy right" =>
        seed(Plant["liberx/backend/fiasco/object.c",
                   "type == ERX_K_GATE ? mask & ERX_HR_CALL : mask & ~ERX_HR_DESTROY,",
                   "type == ERX_K_GATE ? mask & ERX_HR_CALL : mask,"],
             suite: :space, cpus: 1, expected: /space: passing FAILED/),
      "the creator's bind refused" =>
        seed(Plant[IRQ,
                   "\treturn (task == ERX_FIASCO_TASK_ROOT || erx_fiasco_task(task)->group == group + 1 ||\n\t    erx_fiasco_object_at(group)->creator == task);\n",
                   "\treturn (task == ERX_FIASCO_TASK_ROOT || erx_fiasco_task(task)->group == group + 1);\n"],
             suite: :space, cpus: 1, expected: /space: made FAILED/),
      # Every record waits out its deadline; revoke's first fault record is the first such wait.
      "a post that triggers nothing" =>
        seed(Plant["liberx/backend/core/gate.c",
                   "\tgate->tail = entry;\n\treturn (gate);\n",
                   "\tgate->tail = entry;\n\treturn (NULL);\n"],
             suite: :space, cpus: 1, expected: /space: revoke FAILED/),
      # revoke takes three records posted while the root sleeps outside its wait: the first coalesced take.
      "the take's trigger removed" =>
        seed(Plant["liberx/backend/fiasco/fault_gate.c",
                   "\tgate_trigger(again);\n",
                   "\t(void)again;\n"],
             suite: :space, cpus: 1, expected: /space: revoke FAILED/),
      # The rows "Empty notices" and "A shortened deadline": gate_empty's doorbell, taken as a notice,
      # is never returned, the first case it fails; gate_deadline's fired step would sleep out 13 s and
      # dispatcher_bound's doorbell wait fail the same way.
      "a stub that takes every delivery as a notice" =>
        seed(Plant[STUBS,
                   "\tgot = erx_backend_gate_delivery(erx_fiasco_labels(), label, wait->label);\n",
                   "\tgot = erx_backend_gate_delivery(erx_fiasco_labels(), label, wait->label);\n\tif (got == ERX_BACKEND_GATE_GOT_DELIVERY)\n\t\tgot = ERX_BACKEND_GATE_GOT_NOTICE;\n"],
             suite: :space, cpus: 1, expected: /space: gate_empty FAILED/),
      "an empty take answered as a record" =>
        seed(Plant["liberx/backend/fiasco/fault_gate.c",
                   "\tgate_trigger(again);\n\tif (*taken != 0) {\n",
                   "\tgate_trigger(again);\n\t*taken = 1;\n\tif (*taken != 0) {\n"],
             suite: :space, cpus: 1, expected: /space: gate_notice FAILED/),
      # The row "Empty notices": with a notice queued at every empty take, the wait never ends,
      # and gate_empty's checkpoint deadline ends the run.
      "the clock read after an empty take removed" =>
        seed(Plant["liberx/backend/core/gate.c",
                   "\t\tif (effects->clock_ns(context) >= deadline)\n\t\t\treturn (ERX_ETIMEDOUT);\n",
                   ""],
             suite: :space, cpus: 1, expected: /space-gate_empty/),
      # The row "Empty notices", its doorbell: a delivery that comes after an empty take is
      # dropped, so with a notice queued at every empty take, gate_empty's doorbell is returned
      # by neither its wait nor the next one, which sleeps out WAIT_NS.
      "a delivery after an empty take dropped" =>
        seed(Plant["liberx/backend/core/gate.c",
                   "\tint status = ERX_OK;\n\n\tfor (;;) {\n",
                   "\tint status = ERX_OK;\n\tbool seed_emptied = false;\n\n\tfor (;;) {\n"],
             Plant["liberx/backend/core/gate.c",
                   "\t\tcase ERX_BACKEND_GATE_GOT_DELIVERY:\n\t\tcase ERX_BACKEND_GATE_GOT_MESSAGE:\n\t\t\t*got = got_now;\n",
                   "\t\tcase ERX_BACKEND_GATE_GOT_DELIVERY:\n\t\tcase ERX_BACKEND_GATE_GOT_MESSAGE:\n" \
                   "\t\t\tif (seed_emptied && got_now == ERX_BACKEND_GATE_GOT_DELIVERY)\n\t\t\t\tbreak;\n\t\t\t*got = got_now;\n"],
             Plant["liberx/backend/core/gate.c",
                   "\t\t\tif (status != ERX_OK)\n\t\t\t\treturn (status);\n\t\t\tbreak;\n",
                   "\t\t\tif (status != ERX_OK)\n\t\t\t\treturn (status);\n\t\t\tseed_emptied = true;\n\t\t\tbreak;\n"],
             suite: :space, cpus: 1, expected: /space: gate_empty FAILED/),
      # The row "Withdrawal and ends", its rebind and its thread's exit: a bind that triggers
      # nothing leaves the records queued, so gate_ends's second thread's wait, after the rebind,
      # and the first thread's, after the second thread's exit, each time out.
      "a bind that triggers nothing" =>
        seed(Plant[FAULT_GATE,
                   "\tgate_trigger(erx_backend_gate_bind(bound, id));\n",
                   "\t(void)erx_backend_gate_bind(bound, id);\n"],
             suite: :space, cpus: 1, expected: /space: gate_ends FAILED/),
      # The row "The semaphore untouched": the gate's thread is the root's, so its umtx semaphore is
      # the root thread's; gate_notice's semaphore step waits in a umtx wait while its task faults.
      "a post that also ups the thread's semaphore" =>
        seed(Plant["liberx/backend/fiasco/fault_gate.c",
                   "\t\t(void)l4_irq_trigger((l4_cap_idx_t)gate_notice_cap(gate->index));\n",
                   "\t\t(void)l4_irq_trigger((l4_cap_idx_t)gate_notice_cap(gate->index));\n" \
                   "\tif (gate != NULL && gate->thread != ERX_BACKEND_GATE_NO_THREAD)\n" \
                   "\t\terx_fiasco_test_semaphore_up(erx_fiasco_task_semaphore_cap(\n" \
                   "\t\t    (uint32_t)((gate->thread - 1) / ERX_FIASCO_TASK_THREADS), (uint32_t)((gate->thread - 1) % ERX_FIASCO_TASK_THREADS)));\n"],
             suite: :space, cpus: 1, expected: /space: gate_notice FAILED/),
      "the deferred bind dropped" =>
        seed(Plant[IRQ,
                   "\t\tif (irq_try_make(object) != ERX_OK)\n\t\t\tirq_unbind(object);\n",
                   ""],
             suite: :space, cpus: 1, expected: /space: doorbells FAILED/),
      # The leaf sweep removed: the carved budgets' records outlive the destroy, which budget_calls counts.
      "the carved budgets left at a destroy" =>
        seed(Plant["liberx/backend/fiasco/budget.c",
                   "\twhile (budget_sweep(index, BUDGET_SWEEP_LEAVES))\n\t\tcontinue;\n",
                   ""],
             suite: :space, cpus: 1, expected: /space: budget_calls FAILED/),
      "the sealed flag not read at the map" =>
        seed(Plant["liberx/backend/fiasco/vm_rules.c",
                   "\t\treturn (object.sealed ? ERX_OK : ERX_EBUSY);\n",
                   "\t\t(void)object.sealed;\n\t\treturn (ERX_OK);\n"],
             suite: :space, cpus: 1, expected: /space: code_objects FAILED/),
      "the physical right left out of the lookup" =>
        seed(Plant["liberx/backend/core/handles.c",
                   "\tif (!rights_hold(entry->rights, alternative->rights))\n",
                   "\tif (!rights_hold(entry->rights, alternative->rights & ~(uint32_t)ERX_HR_PHYS))\n"],
             suite: :space, cpus: 1, expected: /space: call_rights FAILED/),
      "the writable segment shared" =>
        seed(Plant[TASK,
                   "\t\tconst bool shared = file.kind == ERX_ENTRY_IMAGE ? load->segment.prot != ERX_PROT_RW :\n",
                   "\t\tconst bool shared = file.kind == ERX_ENTRY_IMAGE ? true :\n"],
             suite: :space, cpus: 1, expected: /space: image_shared FAILED/),
      "release offsets from the archive's start" =>
        seed(Plant["liberx/backend/fiasco/slice.c",
                   "\treply->second = entry.data_off - base.data_off;\n",
                   "\treply->second = entry.data_off;\n"],
             suite: :space, cpus: 1, expected: /space: slices FAILED/),
      # A slice's write is refused twice, each refusing alone: by the map body's check of the
      # handle's rights, since a slice's rights (abi/kernel.txt's image_slice, generated into
      # erx/abi.h) hold no WRITE, and by vm_rules.c's slice rule. The seed mints slices with
      # WRITE rather than dropping the map's check, which passing's read-only handle would fail
      # first, and with the rule gone too slices' writable map is no longer ERX_ERIGHTS.
      "a slice mapped with write" =>
        seed(Plant['build/gen/include/erx/abi.h', "\t\t[ERX_KIND_IMAGE_SLICE] = ERX_HR_CHILD |\n",
                   "\t\t[ERX_KIND_IMAGE_SLICE] = ERX_HR_WRITE | ERX_HR_CHILD |\n"],
             Plant["liberx/backend/fiasco/vm_rules.c", "\t\treturn (prot == ERX_PROT_R ? ERX_OK : ERX_ERIGHTS);\n",
                   "\t\treturn (ERX_OK);\n"],
             suite: :space, cpus: 1, expected: /space: slices FAILED/),
      # The wrapped source offset reads outside the object and stops the root at the copy case.
      "the copy's end without checked arithmetic" =>
        seed(Plant["liberx/backend/fiasco/vm.c",
                   "\t    __builtin_add_overflow(src_offset, len, &src_end) || src_end > src->size)\n",
                   "\t    (src_end = src_offset + len) > src->size)\n"],
             suite: :space, cpus: 1, expected: /QEMU checkpoint timed out: space-copy\b/),
      # The destroyed check is two layers, each of which refuses alone: the reap frees every entry
      # whose object went before the next request, the destroyer's own included, and the lookup's
      # object step refuses an entry whose record is not the object it was made for
      # (docs/design-fiasco.md, "The one lookup"). revoke, the first case to use a handle of an
      # object its creator destroyed, fails first, before copy runs.
      "the destroyed check removed" =>
        seed(Plant["liberx/backend/fiasco/object.c", "\tif (erx_backend_object_free(&object_records, index))\n\t\tobject_reap = true;\n",
                   "\t(void)erx_backend_object_free(&object_records, index);\n"],
             Plant["liberx/backend/core/handles.c", "\tif (entry == NULL || !entry_live(objects, entry))\n", "\tif (entry == NULL)\n"],
             suite: :space, cpus: 1, expected: /space: revoke FAILED/),
      "a live group's destroy allowed" =>
        seed(Plant["liberx/backend/fiasco/object.c",
                   "\tif (record->type == ERX_K_GROUP && erx_fiasco_group_home_has_threads(index))\n\t\treturn (ERX_ENOTSUP);\n",
                   ""],
             suite: :space, cpus: 1, expected: /space: groups FAILED/),
      # The walk stops the top first and each child after it, so the top's teardown goes first.
      "a parent stopped before its children" =>
        seed(Plant[TASK,
                   "\tuint32_t at = task;\n\n\tfor (;;) {\n" \
                   "\t\tconst uint32_t child = task_live_child(at);\n\n\t\tif (child != 0) {\n\t\t\tat = child;\n\t\t\tcontinue;\n\t\t}\n" \
                   "\t\ttask_stop(at, stopper, at == task ? status : ERX_EXIT_PARENT);\n",
                   "\tuint32_t at = task;\n\n\ttask_stop(task, stopper, status);\n\tfor (;;) {\n" \
                   "\t\tconst uint32_t child = task_live_child(at);\n\n\t\tif (child != 0) {\n\t\t\tat = child;\n\t\t\tcontinue;\n\t\t}\n" \
                   "\t\tif (at != task)\n\t\t\ttask_stop(at, stopper, ERX_EXIT_PARENT);\n"],
             suite: :space, cpus: 1, expected: /space: created FAILED/),
      # The release rows of docs/design-fiasco.md, "Verification", "The release's cases", in
      # the native_space, native_irq and function_api suites: each seed makes its suite fail, naming
      # the case its expected names.
      "the map not asking for WRITE" =>
        seed(Plant["liberx/backend/fiasco/vm_rules.c",
                   "\tcase ERX_PROT_RW:\n\t\treturn (ERX_HR_MAP | ERX_HR_READ | ERX_HR_WRITE);\n",
                   "\tcase ERX_PROT_RW:\n\t\treturn (ERX_HR_MAP | ERX_HR_READ);\n"],
             suite: :space, cpus: 1, expected: /space: passing FAILED/),
      # first_thread_entry's masked pass, before rights_shrink, is the first copy whose mask names a
      # right its source lacks; the guest's transcript shows rights_shrink failing after it.
      "a copy recording the mask alone" =>
        seed(Plant["liberx/backend/core/handles.c",
                   "\t*rights = source->rights & mask;\n",
                   "\t*rights = mask;\n"],
             suite: :space, cpus: 1, expected: /space: first_thread_entry FAILED/),
      "a pass ignoring its mask" =>
        seed(Plant["liberx/backend/fiasco/object.c",
                   "type == ERX_K_GATE ? mask & ERX_HR_CALL : mask & ~ERX_HR_DESTROY,",
                   "type == ERX_K_GATE ? mask & ERX_HR_CALL : ~ERX_HR_DESTROY,"],
             suite: :irq, cpus: 1, expected: /the holder's status 80 FAILED/),
      # The trigger-only doorbell row: a bind is a request admission refuses on the entry's
      # rights, so native_irq's holder, which holds the root's doorbell to ring it, detaches it
      # through its own slot, which sees the right Fiasco's capability carries. The root's own
      # placements keep theirs, as the seed is a task's capability; the object space probe
      # copies the root's and would fail first.
      "a trigger-only doorbell placed with the special right" =>
        seed(Plant['liberx/backend/fiasco/charge.c',
                   "\treturn (place(task, cap, L4_CAP_FPAGE_RO, slot));\n",
                   "\treturn (place(task, cap, task == ERX_FIASCO_TASK_ROOT ? L4_CAP_FPAGE_RO : L4_CAP_FPAGE_RWS, slot));\n"],
             suite: :irq, cpus: 1, expected: /the holder's status 35 FAILED/),
      "a destroyed object never reaped" =>
        seed(Plant["liberx/backend/fiasco/object.c",
                   "\tif (erx_backend_object_free(&object_records, index))\n\t\tobject_reap = true;\n",
                   "\t(void)erx_backend_object_free(&object_records, index);\n"],
             suite: :irq, cpus: 1, expected: /a destroyed doorbell's entries stayed taken FAILED/),
      "the trigger stub sending a request" =>
        seed(Plant[STUBS,
                   "\treturn (l4_is_valid_cap(slot) && !l4_msgtag_has_error(l4_irq_trigger(slot)) ? ERX_OK : ERX_ESTALE);\n",
                   "\tconst erx_fiasco_irq_request_t request = { .caller = erx_fiasco_thread_self()->index, .irq.raw = ERX_CAP_NULL };\n" \
                   "\terx_fiasco_reply_t reply;\n\n" \
                   "\t(void)erx_fiasco_service_call(ERX_FIASCO_CALL_IRQ_UNBIND, &request, sizeof(request), &reply);\n" \
                   "\treturn (l4_is_valid_cap(slot) && !l4_msgtag_has_error(l4_irq_trigger(slot)) ? ERX_OK : ERX_ESTALE);\n"],
             suite: :irq, cpus: 1, expected: /a ring or its wake made a request to the root FAILED/),
      # entry_close serves a close and the reap alike, so this also removes the destroyed
      # handle row's second seed, which native_irq's run of it does not show.
      "a close or reap keeping the entry's generation" =>
        seed(Plant["liberx/backend/core/handles.c",
                   "\tentry->generation++;\n\tentry_append(handles, number);\n",
                   "\tentry_append(handles, number);\n"],
             suite: :function_api, cpus: 1, expected: /function-api: stale_handle FAILED/),
      # The release rows of native_domain. The warm case's first sub-space is the own budget
      # case's, through ERX_CAP_SELF first, so warm is the first case to fail.
      "the own budget carrying SPACES" =>
        seed(Plant["liberx/backend/core/handles.c",
                   "\t\t    ERX_KIND_FIASCO_OWN_BUDGET);\n",
                   "\t\t    ERX_KIND_FIASCO_OWN_BUDGET) | ERX_HR_SPACES;\n"],
             suite: :domain, cpus: 1, expected: /domain: warm FAILED/),
      # gate_call's argument needs CALL (abi/erx_abi.txt), generated into its field's alternative.
      "gate_call's CALL right dropped" =>
        seed(Plant[WIRE,
                   "static const erx_backend_admit_alternative_t wire_gate_call_gate[] = {\n\t{ .type = ERX_K_GATE, .rights = ERX_HR_CALL },\n",
                   "static const erx_backend_admit_alternative_t wire_gate_call_gate[] = {\n\t{ .type = ERX_K_GATE, .rights = 0 },\n"],
             suite: :space, cpus: 1, expected: /space: gate_refusals FAILED/),
      # The child of gate_calls calls through a gate whose thread has ended (MODE_CALLER).
      "gate_call's answer for a gate whose thread has ended dropped" =>
        seed(Plant[FAULT_GATE,
                   "\tif (message_gate && erx_backend_gate_at(&gates, index)->thread == ERX_BACKEND_GATE_NO_THREAD)\n" \
                   "\t\treturn (ERX_EDEAD);\n",
                   "\t(void)message_gate;\n"],
             suite: :space, cpus: 1, expected: /space: gate_calls FAILED/),
      # The row "A trigger before the receive": a post that triggers nothing while the stub's hold
      # keeps the gate's thread outside its receive, as a wake that reached only a thread already
      # in its receive would. gate_held's released wait sleeps to its deadline with the record queued.
      "the post's trigger dropped while the thread is held" =>
        seed(Plant[FAULT_GATE,
                   "#include \"liberx/backend/fiasco/vm_records_impl.h\"\n",
                   "#include \"liberx/backend/fiasco/vm_records_impl.h\"\n\nextern _Atomic(void (*)(void)) erx_fiasco_test_hold;\n"],
             Plant[FAULT_GATE,
                   "\telse\n\t\tgate_trigger(erx_backend_gate_post(&gates, gate, entry, &record, space->label));\n",
                   "\telse if (atomic_load(&erx_fiasco_test_hold) == NULL)\n" \
                   "\t\tgate_trigger(erx_backend_gate_post(&gates, gate, entry, &record, space->label));\n" \
                   "\telse\n\t\t(void)erx_backend_gate_post(&gates, gate, entry, &record, space->label);\n"],
             suite: :space, cpus: 1, expected: /space: gate_held FAILED/),
      # The row "A shortened deadline": every receive of a wait takes the first receive's relative
      # timeout, so gate_deadline's paced wait, whose last notice comes 30 ms in, ends about 80 ms in.
      "the first receive's relative timeout reused after an empty take" =>
        seed(Plant[STUBS,
                   "static erx_backend_gate_got_t\nstub_wait_receive(void *context, uint64_t deadline)\n",
                   "static uint64_t seed_relative;\n\nstatic erx_backend_gate_got_t\nstub_wait_receive(void *context, uint64_t deadline)\n"],
             Plant[STUBS,
                   "\t\t    l4_timeout(L4_IPC_TIMEOUT_NEVER, stub_timeout(deadline)));\n",
                   "\t\t    l4_timeout(L4_IPC_TIMEOUT_NEVER, stub_timeout(deadline == ERX_WAIT_FOREVER ? deadline :\n" \
                   "\t\t    erx_fiasco_clock_ns() + seed_relative)));\n"],
             Plant[STUBS,
                   "\tconst int status = erx_backend_gate_wait(&stub_wait_effects, wait, wait_by, &got);\n",
                   "\tconst int status = (seed_relative = wait_by - erx_fiasco_clock_ns(),\n" \
                   "\t    erx_backend_gate_wait(&stub_wait_effects, wait, wait_by, &got));\n"],
             suite: :space, cpus: 1, expected: /space: gate_deadline FAILED/),
      # The CALL test of the one placement removed: the server's copy of its gate without CALL
      # holds the IPC gate, and its call through it reaches its own thread and ends at the deadline
      # instead of the root's ERX_ERIGHTS (program.c, gate_uncallable).
      "the placement's CALL test removed" =>
        seed(Plant[FAULT_GATE,
                   "\tif ((rights & ERX_HR_CALL) == 0 || !message->made)\n",
                   "\t(void)rights;\n\tif (!message->made)\n"],
             suite: :space, cpus: 1, expected: /space: gate_calls FAILED/),
      # The caller rule is a row of the wire (abi/erx_abi.txt, domain_space_create's caller
      # root), generated into the plan the dispatch reads, which is where it is dropped.
      "the root-only check dropped" =>
        seed(Plant[WIRE,
                   "\t.caller = ERX_BACKEND_CALLER_ROOT, .count = 3, .fields = wire_domain_space_create_fields\n",
                   "\t.caller = ERX_BACKEND_CALLER_ANY, .count = 3, .fields = wire_domain_space_create_fields\n"],
             suite: :domain, cpus: 1, expected: /domain: space_refused FAILED/),
      # The release case "the wall clock": WRITE is a row of the wire (abi/erx_abi.txt,
      # time_set_offset's time_page and mem_copy's dst), generated into the field's alternative
      # the admission reads, which is where each is dropped. The task's set through the time
      # page's handle without WRITE, or its copy into the page, then succeeds.
      "WRITE dropped from time_set_offset's row" =>
        seed(Plant[WIRE,
                   "static const erx_backend_admit_alternative_t wire_time_set_offset_time_page[] = {\n" \
                   "\t{ .type = ERX_K_MEMORY, .rights = ERX_HR_WRITE },\n",
                   "static const erx_backend_admit_alternative_t wire_time_set_offset_time_page[] = {\n" \
                   "\t{ .type = ERX_K_MEMORY, .rights = 0 },\n"],
             suite: :space, cpus: 1, expected: /space: clock FAILED/),
      "WRITE dropped from mem_copy's dst row" =>
        seed(Plant[WIRE,
                   "static const erx_backend_admit_alternative_t wire_mem_copy_dst[] = {\n" \
                   "\t{ .type = ERX_K_MEMORY, .rights = ERX_HR_WRITE },\n",
                   "static const erx_backend_admit_alternative_t wire_mem_copy_dst[] = {\n" \
                   "\t{ .type = ERX_K_MEMORY, .rights = 0 },\n"],
             suite: :space, cpus: 1, expected: /space: clock FAILED/),
      # The band case's seed (docs/design-fiasco.md, "Verification", band): the app band's
      # levels are the base level's, so the launched task's spinners take their turns beside
      # the root's work at its own level, which then does about a fifth of the work it does
      # alone.
      'the app band at the base level' =>
        seed(Plant[BAND, "[ERX_BAND_APP] = { .base = LEVEL_APP, .ceiling = LEVEL_APP },",
                   "[ERX_BAND_APP] = { .base = LEVEL_BASE, .ceiling = LEVEL_BASE },"],
             suite: :task, cpus: 1, expected: /task: band FAILED/),
      # A task's write's seed (the same, "A task's write"): the test-task mark not checked, so
      # a task the launcher did not make writes to the serial log.
      'the test-task mark not checked' =>
        seed(Plant[SERVICE, "\tif (!erx_fiasco_task(task)->test_task)\n\t\treturn (ERX_ENOTSUP);\n", ''],
             suite: :task, cpus: 1, expected: /task: write_refused FAILED/),
      # Task fault's seed (the same, "Task fault"): a task's fault ends the machine, so QEMU
      # exits at write_rx, the first case that faults a task, before that case reports.
      'the task fault ending the machine' =>
        seed(Plant[TASK, "\terx_fiasco_task_crash_write(fault);\n\ttask_stop_tree(task, task, ERX_FIASCO_TASK_STATUS_FAULT);\n",
                   "\terx_fiasco_end(ERX_FIASCO_END_FAULT, fault);\n"],
             suite: :task, cpus: 1, expected: /exited before completing its transcript, at checkpoint task-write_rx\z/),
      # Memory's seed (the same, "Memory"): the pool hands out a page without zeroing it, so a
      # decommitted page committed again reads its old contents.
      'the pool page not zeroed' =>
        seed(Plant[POOL, "\tbzero((void *)page, ERX_PAGE_SIZE);\n\treturn (page);\n", "\treturn (page);\n"],
             suite: :memory, cpus: 1, expected: /memory: decommit_recommit_reads_zeros FAILED/),
      # Its other seeds. The wrong window page: a fresh map maps the window page beside the
      # one it took, a page the root may not hold, so the first case's touch of its pages either
      # reads a neighbour's contents or faults and ends the machine in that case.
      'the wrong window page' =>
        seed(Plant[VM_TABLE, "\tif (effects->map(table->label, window, addr, steps.map) != 0) {\n",
                   "\tif (effects->map(table->label, window ^ ERX_PAGE_SIZE, addr, steps.map) != 0) {\n"],
             suite: :memory, cpus: 1,
             expected: /memory: decommit_recommit_reads_zeros FAILED|at checkpoint memory-decommit_recommit_reads_zeros\z/),
      # A protect from no access takes a fresh page in place of the one the page keeps, so
      # the page given read-write again reads zeros.
      'a protect that takes a fresh page' =>
        seed(Plant[VM_TABLE, "\tif (before == ERX_BACKEND_PAGE_UNCOMMITTED)\n\t\treturn (VM_FRESH_COMMITTED);\n",
                   "\tif (before == ERX_BACKEND_PAGE_UNCOMMITTED || before == ERX_BACKEND_PAGE_NONE)\n\t\treturn (VM_FRESH_COMMITTED);\n"],
             suite: :memory, cpus: 1, expected: /memory: no_access_and_back_keeps_contents FAILED/),
      # The pool check removed: the protect the pool cannot cover takes every page the pool
      # holds, maps nothing for its last page, and is not refused.
      'the pool check removed' =>
        seed(Plant[VM_TABLE, POOL_CHECK, ''],
             suite: :memory, cpus: 1, expected: /memory: refused_protect_changes_nothing FAILED/),
      # Protection's refused protect (the same, "Protection"): the plan applied page by page,
      # each page taking its pool page as it goes and a refusal keeping the pages before it,
      # so the protect is refused but leaves the pool empty.
      'the plan applied page by page' =>
        seed(Plant[VM_TABLE, POOL_CHECK, ''],
             Plant[VM_TABLE, "\tif (fresh == VM_FRESH_COMMITTED)\n\t\twindow = effects->take(addr);\n",
                   "\tif (fresh == VM_FRESH_COMMITTED)\n\t\twindow = effects->take(addr);\n\tif (window == 0)\n\t\treturn (false);\n"],
             Plant[VM_TABLE, "\t\t\t(void)pages_walk(table, effects, start, refused, target, page_unmap_fresh);\n",
                   "\t\t\t(void)page_unmap_fresh;\n"],
             suite: :memory, cpus: 1, expected: /memory: refused_protect_changes_nothing FAILED/),
      # The end path's seed (the same, "End path"): the root's fault ends the machine with no
      # crash frame written, so the first faulting case's frame is not valid.
      "the root fault's frame write removed" =>
        seed(Plant[END_PATH, "\t\terx_crash_frame_write(end_record, ERX_CRASH_END_FAULT);\n", ''],
             suite: :crash, cpus: 1, expected: /decommitted: crash frame: absent/),
      # Protection's seed (the same, "Protection"): a protect from read-write to read
      # unmaps no write right, so write_dropped's second write succeeds.
      'the drop step skipped' =>
        seed(Plant[VM_TABLE, "\t\t[ERX_BACKEND_PAGE_R] = { .drop = VM_RIGHT_W, .after = ERX_BACKEND_PAGE_R },\n", "\t\t[ERX_BACKEND_PAGE_R] = { .after = ERX_BACKEND_PAGE_R },\n"],
             suite: :task, cpus: 1, expected: /task: write_dropped FAILED/),
      # Its second seed: giving an uncommitted page read access commits nothing, so
      # every_protection_change's read of that page faults and ends the machine.
      'commit on access change removed' =>
        seed(Plant[VM_TABLE, "\t\t[ERX_BACKEND_PAGE_R] = { .take = true, .map = ERX_PROT_R, .after = ERX_BACKEND_PAGE_R },\n",
                   "\t\t[ERX_BACKEND_PAGE_R] = { .after = ERX_BACKEND_PAGE_UNCOMMITTED },\n"],
             suite: :memory, cpus: 1, expected: /exited before completing its transcript, at checkpoint memory-every_protection_change\z/),
      # Native boot's seed (the same, "Native boot"): the root never powers off, so
      # erx: end off never follows the root's line; the watchdog's later reset would
      # end QEMU as the clean run's power-off does.
      'the shutdown removed' =>
        seed(Plant['liberx/backend/fiasco/root_no_program.c', "\t(void)erx_machine_end(0, ERX_END_OFF);\n",
                   "\terx_fiasco_sleep_forever();\n"],
             suite: :boot, cpus: 1, expected: /checkpoint timed out: end-off/),
      # musl's seed (the same, "musl"): a protect to the protection a page already has
      # unmaps it and maps it again, as a protect that commits first would, so the
      # thread running on that page in mprotect_same_runs faults and ends the machine.
      'a protect to its own protection unmapping the page' =>
        seed(Plant[VM_TABLE, "\t\t[ERX_BACKEND_PAGE_RX] = { .after = ERX_BACKEND_PAGE_RX },\n",
                   "\t\t[ERX_BACKEND_PAGE_RX] = { .drop = VM_RIGHTS_ALL, .map = ERX_PROT_RX, .after = ERX_BACKEND_PAGE_RX },\n"],
             suite: :musl, cpus: 4, expected: /exited before completing its transcript, at checkpoint musl-mprotect_same_runs\z/),
      # Its other seeds. FUTEX_REQUEUE restored, as upstream's unlock_requeue does it: the
      # umtx has no requeue, so the next waiter on a condition variable is never woken, and a
      # broadcast stalls.
      'FUTEX_REQUEUE restored' =>
        seed(Plant['musl/src/thread/pthread_cond_timedwait.c', "\t\tunlock_next(&node.prev->barrier);\n",
                   "\t\ta_store(&node.prev->barrier, 0);\n" \
                   "\t\t__syscall(SYS_futex, &node.prev->barrier, FUTEX_REQUEUE|FUTEX_PRIVATE, 0, 1, &m->_m_lock) != -ENOSYS\n" \
                   "\t\t\t|| __syscall(SYS_futex, &node.prev->barrier, FUTEX_REQUEUE, 0, 1, &m->_m_lock);\n"],
             suite: :musl, cpus: 1, expected: /QEMU checkpoint timed out: musl-cond_broadcast\b/),
      # A detached thread's __unmapself releases no range, so the pool's count stays down.
      '__unmapself not releasing' =>
        seed(Plant['musl/src/thread/erxos/__unmapself.c', "\terx_thread_exit_release((uint64_t)(uintptr_t)base, size);\n",
                   "\t(void)size;\n\terx_thread_exit_release((uint64_t)(uintptr_t)base, 0);\n"],
             suite: :musl, cpus: 1, expected: /musl: detached_loop failed/)
    }.freeze

    # The system-call fuzz campaign's memory check's plants (docs/design-fiasco.md, "The
    # system-call fuzz campaign"), one per side: a write in the root's canary, and in the neighbour's.
    SYSFUZZ_PLANTS = {
      'root' => Plant.new(file: 'test/guest/syscall_fuzz/guest.c', from: "\troot_kept = sysfuzz_canary_kept(canary, key);\n",
                          to: "\tcanary[SYSFUZZ_CANARY_WORDS - 1] ^= 1;\n\troot_kept = sysfuzz_canary_kept(canary, key);\n"),
      'neighbour' => Plant.new(file: 'test/guest/syscall_fuzz/program.c', from: "\tstatus = neighbour_calls();\n",
                               to: "\tstatus = neighbour_calls();\n\tcanary[0] ^= 1;\n")
    }.freeze

    # Every plant by the name its test method takes, a seed's plants past its first by their place.
    PLANTS = SEEDS.flat_map do |name, seed|
      seed.plants.each_with_index.map { |plant, index| ["#{name}#{" #{index + 1}" if index.positive?}", plant] }
    end.to_h.merge(SYSFUZZ_PLANTS.transform_keys { |side| "the syscall fuzz memory check catches a write in the #{side}" }).freeze

    module_function

    def files(plants = PLANTS) = plants.values.map(&:file).uniq

    # One line for each of plants whose from text its file, in files (a map from root-relative
    # path to contents), does not hold exactly once, or whose file files lacks.
    def violations(files, plants: PLANTS)
      plants.filter_map do |name, plant|
        next "native seed #{name}: #{plant.file} is missing" unless files.key?(plant.file)

        count = files.fetch(plant.file).scan(plant.from).size
        "native seed #{name}: #{plant.file} holds its from text #{count} times, not once" unless count == 1
      end
    end
  end
end
