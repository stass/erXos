# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    # Outside the Fiasco backend, which alone speaks Fiasco's interface.
    ERXOS_C_OUTSIDE_FIASCO_BACKEND = Chokepoints::Scope.new(own: true, extra: [GLUE], except: [FIASCO_BACKEND])
    TRAP_OPCODE, TRAP_IMMEDIATE = ABI::Generated::SCHEMA.architecture.fetch(:trap).map(&:to_s)
    # The rest of a C designator chain after its first member, up to its =.
    DESIGNATOR_REST = /[ \t]*(?:\.[A-Za-z_]\w*|\[[^\]\n]*\])*[ \t]*=(?!=)/
    # A trap instruction, or a directive that places raw instruction words
    # or pulls in assembler text the check does not read. A directive is
    # matched wherever the view shows it, since assembler text also comes
    # from stringified macro arguments and from headers an assembly file
    # includes, except in the two C shapes that cannot be one: a member
    # access (s.word, f().word, a[0].word) and a designator (.word = 1,
    # .word.x = 1, .word[0] = 1). A trap mnemonic likewise counts in any
    # literal except one returned whole, return ("svc");, which is no asm
    # template: the generated ABI header's name tables return each enum
    # member's name so, and mf_serves has the member svc. Any other
    # misreading reports too much, never too little.
    TRAP = Regexp.union(
      /(?!(?<=return \(")(?:svc|hvc|smc)"\);)\b(?:svc|hvc|smc)\b(?:[ \t]+#?[0-9A-Fa-fx]+)?/i,
      /(?<![A-Za-z0-9_)\]])\.(?:inst|word|long|[248]?byte|hword|quad|include|incbin)\b(?!#{DESIGNATOR_REST})/i
    )
    ERX_TRAP = /\A#{Regexp.escape(TRAP_OPCODE)}[ \t]+##{Regexp.escape(TRAP_IMMEDIATE)}\z/

    # The Fiasco backend's private headers (docs/design-fiasco.md, "Handles"), each with the
    # modules that include it: those that own records, and for vm_device_impl.h the device shims. object_impl.h and budget_impl.h share their
    # names with kernel private headers, so those two count only by their whole tree path.
    FIASCO_PRIVATE_OWNERS = {
      'liberx/backend/fiasco/budget_impl.h' => %w[budget.c object.c],
      'liberx/backend/fiasco/fault_gate_impl.h' => %w[fault_gate.c object.c service.c service_task.c],
      'liberx/backend/fiasco/group_impl.h' => %w[group.c irq.c object.c service.c service_task.c],
      'liberx/backend/fiasco/object_impl.h' => %w[budget.c fault_gate.c group.c irq.c object.c service.c service_task.c
                                                  slice.c time_page.c vm.c],
      'liberx/backend/fiasco/slice_impl.h' => %w[service_task.c slice.c],
      'liberx/backend/fiasco/thread_impl.h' => %w[charge.c park.c service.c service_task.c thread.c
                                                  ../../../test/guest/native_task/program.c],
      'liberx/backend/fiasco/time_impl.h' => %w[service_task.c time_page.c],
      'liberx/backend/fiasco/vm_impl.h' => %w[irq.c object.c service.c service_task.c slice.c time_page.c vm.c],
      # The root pool's take and give, whose give takes back any page it is handed: the modules that
      # keep the service's own tables.
      'liberx/backend/fiasco/vm_records_impl.h' => %w[budget.c fault_gate.c object.c service_task.c vm.c],
      # Any physical page into the root: vm.c and the device shims the root runs itself.
      'liberx/backend/fiasco/vm_device_impl.h' => %w[bcm2711_pins.c pm_wdt.c rng200.c vc_mbox.c vm.c
                                                     ../../../test/fixtures/fiasco_bcm2711_pins_driver.c],
      'liberx/backend/fiasco/generated/wire_impl.h' => %w[object.c generated/wire.c],
      'liberx/backend/fiasco/generated/wire_admitted.h' => %w[object_impl.h generated/wire.c],
      # The root's own boot and threads read the task rows, and so do the guests that run as
      # the root and check them (docs/design-fiasco.md, "Handles").
      'liberx/backend/fiasco/service_task_impl.h' =>
        [*%w[budget.c charge.c fault_gate.c group.c irq.c object.c root.c root_open.c runtime_entry.c service.c service_task.c
             slice.c time_page.c trace.c vm.c watchdog_thread.c],
         *%w[native_bench/guest.c native_bench/vm.c native_domain/guest.c native_domain/library.c native_irq/guest.c
             native_libc_test/guest.c native_space/guest.c native_task/guest.c].map { |guest| "../../../test/guest/#{guest}" }]
    }.to_h do |header, owners|
      # Each owner is named from the backend's directory; a site matches its tree path.
      [header, owners.map { |owner| File.expand_path(owner, '/liberx/backend/fiasco').delete_prefix('/') }.freeze]
    end.freeze
    FIASCO_PRIVATE_HEADERS = Dir.glob('liberx/backend/fiasco/**/*_impl.h', base: REPOSITORY)
                                .union(FIASCO_PRIVATE_OWNERS.keys).sort.freeze
    (FIASCO_PRIVATE_HEADERS - FIASCO_PRIVATE_OWNERS.keys).then do |unowned|
      raise Error, "chokepoint rules: #{unowned.join(', ')} has no owners in FIASCO_PRIVATE_OWNERS" unless unowned.empty?
    end

    # Any include of a backend private header (fiasco_private_include).
    FIASCO_PRIVATE_INCLUDE = Regexp.union(FIASCO_PRIVATE_HEADERS.map { |header| fiasco_private_include(header) })

    # The request effects each owner module defines (a definition opens a line with its
    # name), which it alone of the owners may name: derived from the definitions, so an
    # effect of one owner never matches another's permit by its name's shape.
    FIASCO_BODY_EFFECTS = Dir.glob('liberx/backend/fiasco/*.c', base: REPOSITORY)
                             .reject { |path| File.basename(path).start_with?('body_') }
                             .to_h do |path|
                               [File.basename(path), File.read(File.join(REPOSITORY, path))
                                                         .scan(/^(erx_fiasco_\w+_body)\(/).flatten]
                             end
                             .reject { |_, effects| effects.empty? }
                             .transform_values { |effects| /\A(?:#{effects.join('|')})\z/ }.freeze
    # The request effects each backend header declares (a declaration opens a line with its
    # type), which that header alone of the headers may name: no header calls one.
    FIASCO_EFFECT_DECLARATIONS = Dir.glob('liberx/backend/fiasco/*.h', base: REPOSITORY)
                                    .to_h do |path|
                                      [path, File.read(File.join(REPOSITORY, path))
                                                 .scan(/^\w[\w \t*]*?\b(erx_fiasco_\w+_body)\(/).flatten]
                                    end
                                    .reject { |_, effects| effects.empty? }
                                    .transform_values { |effects| /\A(?:#{effects.join('|')})\z/ }.freeze

    # The headers a body file may include (docs/design-fiasco.md, "Handles"): standard ones,
    # erXos's public ones the cores need, the dispatch's types, the lookup's, the owners'
    # effects and the cores those bring. None declares a call that takes a raw handle, which
    # in the root would name the root's own table (include/erx/dom_lib.h does); a header not
    # listed here is refused until it is.
    FIASCO_BODY_STANDARD_HEADERS = %w[stdatomic.h stdbool.h stddef.h stdint.h].freeze
    FIASCO_BODY_PUBLIC_HEADERS = %w[abi.h cdefs.h core/abi_boot.h core/abi_crash.h core/boot_handoff.h core/boot_pair.h
                                    core/boot_range.h core/crash.h core/dt.h core/rng.h core/rng200.h core/rng_seed.h
                                    core/watchdog.h watchdog.h].map { |header| "erx/#{header}" }.freeze
    FIASCO_BODY_HEADERS = %w[
      core/entropy_line.h core/grow_table.h core/handles.h core/vm_table.h
      fiasco/budget.h fiasco/end.h fiasco/end_how.h fiasco/entropy.h fiasco/fault_gate.h fiasco/generated/wire.h
      fiasco/group.h fiasco/object.h fiasco/service_effects.h fiasco/service_task.h fiasco/slice.h fiasco/time_page.h
      fiasco/vm.h
    ].map { |header| "liberx/backend/#{header}" }.freeze
    # An include a body file, or a header it reaches, may not hold: any but a listed header,
    # the standard ones in angle brackets, the others quoted. The match takes the include's
    # operand, so the refusal names it; INCLUDE ends in \s*, so the lookahead looks past any
    # space it gives back.
    FIASCO_BODY_INCLUDE_REFUSED = [Regexp.union(FIASCO_BODY_STANDARD_HEADERS),
                                   Regexp.union(FIASCO_BODY_PUBLIC_HEADERS + FIASCO_BODY_HEADERS)].then do |standard, quoted|
      %r{#{INCLUDE}(?!\s*(?:<(?:#{standard.source})>|"(?:#{quoted.source})"))\s*\S.*}
    end

    # The body files and every header they reach through a quoted include (fiasco_body_reach).
    FIASCO_BODY_REACH = fiasco_body_reach
    # The thin bodies' entry points each body file defines (a definition opens a line with its
    # name), which that file alone of the body files may name.
    FIASCO_BODY_ENTRIES = Dir.glob('liberx/backend/fiasco/body_*.c', base: REPOSITORY).sort
                             .to_h do |path|
                               [path, File.read(File.join(REPOSITORY, path)).scan(/^(erx_fiasco_body_\w+)\(/).flatten]
                             end
                             .reject { |_, entries| entries.empty? }
                             .transform_values { |entries| /\A(?:#{entries.join('|')})\z/ }.freeze

    # What keeps Fiasco's interface behind its backend and the glue, with the
    # Fiasco backend's own pending rules: the seam every core and domain sits above.
    declare_group(
      # The liberx files of the backends and their cores that the object leg
      # has not read yet.
      unchecked_objects: %w[
        liberx/backend/erx/arch/aarch64/generated/calls.c
        liberx/backend/core/mem.h
        liberx/backend/core/refused.c
        liberx/backend/core/object_info.c
        liberx/backend/core/object_info.h
        liberx/backend/core/device_check.h
        liberx/backend/core/line_gather.c
        liberx/backend/core/line_gather.h
        liberx/backend/core/entropy_line.c
        liberx/backend/core/entropy_line.h
        liberx/backend/api.h
        liberx/backend/fiasco/api_names.c
        liberx/backend/hosted/arch/aarch64/switch_stack.S
        liberx/backend/hosted/arch/x86_64/switch_stack.S
        liberx/backend/hosted/group.c
        liberx/backend/hosted/internal.h
        liberx/backend/hosted/object_info.c
        liberx/backend/hosted/refused.c
        liberx/backend/hosted/thread.c
        liberx/backend/hosted/vm.c
        liberx/backend/hosted/wait.c
        liberx/backend/fiasco/arch/aarch64/cache.c
        liberx/backend/fiasco/arch/aarch64/clock.c
        liberx/backend/fiasco/arch/aarch64/exception.c
        liberx/backend/fiasco/arch/aarch64/generated/trap.c
        liberx/backend/fiasco/arch/aarch64/root_start.S
        liberx/backend/fiasco/arch/aarch64/task_start.S
        liberx/backend/fiasco/arch/aarch64/thread_start.S
        liberx/backend/fiasco/bcm2711_pins.c
        liberx/backend/fiasco/bcm2711_pins.h
        liberx/backend/fiasco/body_budget.c
        liberx/backend/fiasco/body_entropy.c
        liberx/backend/fiasco/body_gate.c
        liberx/backend/fiasco/body_group.c
        liberx/backend/fiasco/body_handle.c
        liberx/backend/fiasco/body_image.c
        liberx/backend/fiasco/body_irq.c
        liberx/backend/fiasco/body_log.c
        liberx/backend/fiasco/body_memory.c
        liberx/backend/fiasco/body_space.c
        liberx/backend/fiasco/body_thread.c
        liberx/backend/fiasco/body_time.c
        liberx/backend/fiasco/body_vm.c
        liberx/backend/fiasco/cache.h
        liberx/backend/fiasco/charge.c
        liberx/backend/fiasco/charge.h
        liberx/backend/fiasco/charge_verdict.c
        liberx/backend/fiasco/charge_verdict.h
        liberx/backend/fiasco/console.c
        liberx/backend/fiasco/console.h
        liberx/backend/fiasco/console_warn.c
        liberx/backend/fiasco/end.c
        liberx/backend/fiasco/end.h
        liberx/backend/fiasco/end_how.c
        liberx/backend/fiasco/end_how.h
        liberx/backend/fiasco/end_record.c
        liberx/backend/fiasco/end_record.h
        liberx/backend/fiasco/entropy.c
        liberx/backend/fiasco/entropy.h
        liberx/backend/fiasco/exception.h
        liberx/backend/fiasco/generated/calls.c
        liberx/backend/fiasco/generated/calls.h
        liberx/backend/fiasco/generated/wire.c
        liberx/backend/fiasco/generated/wire.h
        liberx/backend/fiasco/generated/wire_admitted.h
        liberx/backend/fiasco/generated/wire_impl.h
        liberx/backend/fiasco/group.c
        liberx/backend/fiasco/group.h
        liberx/backend/fiasco/group_impl.h
        liberx/backend/fiasco/irq.c
        liberx/backend/fiasco/launcher.c
        liberx/backend/fiasco/launcher.h
        liberx/backend/fiasco/lock.h
        liberx/backend/fiasco/log.c
        liberx/backend/fiasco/log.h
        liberx/backend/fiasco/msi_lines.c
        liberx/backend/fiasco/msi_lines.h
        liberx/backend/fiasco/page_pool.c
        liberx/backend/fiasco/page_pool.h
        liberx/backend/fiasco/park.c
        liberx/backend/fiasco/park.h
        liberx/backend/fiasco/park_report.c
        liberx/backend/fiasco/pm_wdt.c
        liberx/backend/fiasco/pm_wdt.h
        liberx/backend/fiasco/vc_mbox.c
        liberx/backend/fiasco/vc_mbox.h
        liberx/backend/core/group_report.h
        liberx/backend/core/park_table.c
        liberx/backend/core/park_table.h
        liberx/backend/core/trace_ring.c
        liberx/backend/core/trace_ring.h
        liberx/backend/fiasco/trace.c
        liberx/backend/fiasco/trace.h
        liberx/backend/fiasco/trace_stub.c
        liberx/backend/fiasco/trace_window.c
        liberx/backend/fiasco/trace_window.h
        liberx/backend/hosted/trace.c
        liberx/backend/fiasco/libc_root.c
        liberx/backend/fiasco/libc_start.c
        liberx/backend/fiasco/libc_root_start.c
        liberx/backend/fiasco/libc_root_write.c
        liberx/libc_spawn.h
        liberx/backend/fiasco/libc_start.h
        liberx/backend/fiasco/libc_task.c
        liberx/backend/fiasco/program_task.c
        liberx/backend/fiasco/domain_entry.c
        liberx/backend/fiasco/output_line.c
        liberx/backend/fiasco/output_line.h
        liberx/backend/fiasco/release_task.c
        liberx/backend/fiasco/rng200.c
        liberx/backend/fiasco/rng200.h
        liberx/backend/fiasco/root.c
        liberx/backend/fiasco/root_no_program.c
        liberx/backend/fiasco/runtime_entry.c
        liberx/backend/fiasco/runtime_entry.h
        liberx/backend/fiasco/runtime_main.c
        liberx/backend/fiasco/root.ld
        liberx/backend/fiasco/root_open.c
        liberx/backend/fiasco/root_open.h
        liberx/backend/fiasco/root_handoff.c
        liberx/backend/fiasco/root_handoff.h
        liberx/backend/fiasco/root_mem.c
        liberx/backend/fiasco/root_mem.h
        liberx/backend/fiasco/root_layout.h
        liberx/backend/fiasco/service.c
        liberx/backend/fiasco/service.h
        liberx/backend/fiasco/service_effects.h
        liberx/backend/fiasco/receive.h
        liberx/backend/fiasco/service_receive.c
        liberx/backend/fiasco/service_receive.h
        liberx/backend/fiasco/service_task.c
        liberx/backend/fiasco/service_task.h
        liberx/backend/fiasco/service_task_impl.h
        liberx/backend/fiasco/service_stubs.c
        liberx/backend/fiasco/service_wire.c
        liberx/backend/fiasco/service_wire.h
        liberx/backend/fiasco/reply_slots.c
        liberx/backend/fiasco/reply_slots.h
        liberx/backend/fiasco/slice.c
        liberx/backend/fiasco/slice.h
        liberx/backend/fiasco/slice_impl.h
        liberx/backend/fiasco/task.ld
        liberx/backend/fiasco/task_refused.c
        liberx/backend/fiasco/task_start.c
        liberx/backend/fiasco/task_start.h
        liberx/backend/fiasco/thread.c
        liberx/backend/fiasco/thread.h
        liberx/backend/fiasco/thread_impl.h
        liberx/backend/fiasco/time.c
        liberx/backend/fiasco/time.h
        liberx/backend/fiasco/time_impl.h
        liberx/backend/fiasco/time_page.c
        liberx/backend/fiasco/time_page.h
        liberx/backend/fiasco/time_table.c
        liberx/backend/fiasco/time_table.h
        liberx/backend/fiasco/thread_claim.c
        liberx/backend/fiasco/thread_claim.h
        liberx/backend/fiasco/thread_offsets.h
        liberx/backend/fiasco/umtx.c
        liberx/backend/fiasco/umtx.h
        liberx/backend/fiasco/umtx_table.c
        liberx/backend/fiasco/umtx_table.h
        liberx/backend/fiasco/verdict.c
        liberx/backend/fiasco/verdict.h
        liberx/backend/fiasco/watchdog_thread.c
        liberx/backend/fiasco/watchdog_thread.h
        liberx/backend/fiasco/vm.c
        liberx/backend/fiasco/vm.h
        liberx/backend/fiasco/vm_device_impl.h
        liberx/backend/fiasco/vm_impl.h
        liberx/backend/fiasco/vm_records_impl.h
        liberx/backend/fiasco/vm_rules.c
        liberx/backend/fiasco/vm_rules.h
        liberx/backend/fiasco/object.c
        liberx/backend/fiasco/object.h
        liberx/backend/fiasco/object_impl.h
        liberx/backend/core/vm_table.c
        liberx/backend/core/vm_table.h
        liberx/backend/core/grow_table.c
        liberx/backend/core/grow_table.h
        liberx/backend/core/handles.c
        liberx/backend/core/handles.h
        liberx/backend/core/slot_pool.c
        liberx/backend/core/slot_pool.h
        liberx/backend/core/gate.c
        liberx/backend/core/gate.h
        liberx/backend/fiasco/fault_gate.c
        liberx/backend/fiasco/fault_gate.h
        liberx/backend/fiasco/fault_gate_impl.h
        liberx/backend/fiasco/budget.c
        liberx/backend/fiasco/budget.h
        liberx/backend/fiasco/budget_impl.h
        liberx/backend/fiasco/band.c
        liberx/backend/fiasco/band.h
        liberx/backend/core/boot_info.c
        liberx/backend/core/boot_info.h
        liberx/backend/core/cpu_features.h
        liberx/backend/core/arch/aarch64/cpu_features.c
        liberx/backend/core/boot_manifest.c
        liberx/backend/core/manifest_dma.h
        liberx/backend/core/boot_manifest.h
        liberx/backend/hosted/start.c
        liberx/backend/runtime_entry.h
        liberx/pthread_executor.h
        liberx/backend/hosted/generated/calls.c
        liberx/backend/hosted/generated/calls.h
        liberx/elf_plan.c
        liberx/generated/abi_reader.c
        liberx/generated/calls.h
      ],
      rules: [
        Chokepoints::IncludeForm.new(
          name: 'include-form',
          rule: 'every include in erXos C names a header by a plain path, so no computed include or included ' \
                'non-header carries text past the other rules; a CBMC harness also names its core, and the ' \
                "peer bench the guests' bench sources",
          design: "#{KERNEL}#chokepoint-checks",
          scope: ERXOS_C,
          # A CBMC harness includes the core it checks, to reach its static
          # helpers; CBMC alone builds it, and the gate's include path finds
          # the core in kernel/core (docs/design-verification.md).
          sites: [Chokepoints::Site.new(glob: 'test/cbmc/*.c', permits: /\A\s*"[a-z][a-z0-9_]*\.c"\s*\z/),
                  # The peer bench is the one file another system's compiler is given, so it
                  # includes the guests' line, histogram, clock, sweep and window sources, which
                  # these rules read where they are (docs/design-bench.md, "Other systems on the
                  # same Raspberry Pi 4").
                  Chokepoints::Site.new(glob: 'bench/peer/erx_peer_bench.c',
                                        permits: %r{\A\s*"test/guest/bench/bench_[a-z]+\.c"\s*\z})],
          seed: { 'kernel/core/seeded.c' => "#define HIDDEN <l4/sys/ipc.h>\n#include HIDDEN\n",
                  'test/cbmc/seeded.c' => "#include \"../../kernel/core/cap.c\"\n" }
        ),
        Chokepoints::Forbidden.new(
          name: 'fiasco-headers-in-backend',
          rule: "only liberx's fiasco backend includes an l4sys header",
          design: "#{KERNEL}#chokepoint-checks",
          scope: ERXOS_C_OUTSIDE_FIASCO_BACKEND,
          pattern: %r{[<"]l4/[\w/.]*|l4sys|l4re}i,
          # The host's stand-ins for the few Fiasco names the backend's handoff code uses, which
          # let fiasco_end_test build that code; they declare those names and call nothing.
          # The system-call fuzz campaign's program and the task probe's raw request speak Fiasco's IPC
          # themselves, since what they test is the root service's decoder against requests no
          # liberx call makes (test/guest/syscall_fuzz); they run in a domain's task, not in the root's.
          # The slot probe of the native domain guest asks a capability slot what it holds with raw
          # IPC, since what it tests is that a domain holds no task, thread, factory or scheduler
          # capability, which no liberx call can ask (docs/design-fiasco.md, "The release's cases");
          # it names exactly the headers, symbols and protocols below and runs in the root's guest
          # and in the domain's program.
          # The native space suite's raw gate calls send a message gate a call with a typed item,
          # a call with a wrong count of words and a send, which no liberx call makes, and ask
          # whether one of the root's own slots holds a capability (docs/design-file-requests.md,
          # "Tests", the row "Raw calls at the gate"); the suite's one raw-IPC file names exactly
          # the headers, symbols and map item below.
          # The native interrupt suite's holder asks Fiasco to detach a doorbell it holds, which
          # only the special right allows and no liberx call reaches (docs/design-fiasco.md,
          # "The release's cases", trigger-only doorbell); its one raw file names exactly the
          # headers and symbols below.
          sites: [Chokepoints::Site.new(glob: 'test/fixtures/l4_stub/**/*'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/call.h'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/ops.h'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/limits.h', permits: %r{\A<l4/sys/consts\.h\z}),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/slot_probe.h',
                                        permits: %r{\A<l4/sys/(?:consts|err|ipc|types|utcb)\.h\z}),
                  Chokepoints::Site.new(glob: 'test/guest/native_space/raw_gate.h',
                                        permits: %r{\A<l4/sys/(?:ipc|task|utcb)\.h\z}),
                  Chokepoints::Site.new(glob: 'test/guest/native_irq/raw_irq.h',
                                        permits: %r{\A<l4/sys/(?:err|irq)\.h\z})],
          seed: { 'liberx/seeded.c' => "#include <l4/sys/ipc.h>\n", 'kernel/core/seeded.c' => "#include <l4/re/env.h>\n" }
        ),
        # Names the backend's headers outside it, so a plain include of a
        # backend header cannot carry its Fiasco calls past the rules above.
        Chokepoints::Forbidden.new(
          name: 'fiasco-backend-headers-private',
          rule: "only liberx's fiasco backend includes the backend's headers",
          design: "#{KERNEL}#chokepoint-checks",
          scope: ERXOS_C_OUTSIDE_FIASCO_BACKEND,
          pattern: %r{backend/fiasco/}i,
          # The debug-log, memory, thread and crash probes as the root task are this
          # backend's own tests, and the host drivers and the wire's fuzz target test
          # its pure cores.
          # musl's seam is this backend's first client, until a neutral liberx header stands in front of it.
          sites: [Chokepoints::Site.new(glob: 'musl/src/internal/erxos/syscall.c'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/*'),
                  Chokepoints::Site.new(glob: 'musl/src/thread/erxos/clone.c'),
                  Chokepoints::Site.new(glob: 'test/fixtures/trace_window_driver.c'),
                  Chokepoints::Site.new(glob: 'test/guest/debug_log_probe/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/device_cases.c'),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/handle_cases.c'),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/irq_fiasco_cases.c'),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/row_cases.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_memory/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_threads/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_crash/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_watchdog/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_semaphore_race/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_lock/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_irq/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_irq/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/wake.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/nullcall.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/sched.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/vm.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/vm_task.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/wake_task.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/connect.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/nullcall_time.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/cycles.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_libc_test/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_space/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_space/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/library.c'),
                  # The peer bench's erXos build reads the counter through erx_fiasco_counter, the
                  # one read a linked program may make (docs/design-bench.md, "The program's clock
                  # and placement").
                  Chokepoints::Site.new(glob: 'bench/peer/erx_peer_bench.c'),
                  Chokepoints::Site.new(glob: 'test/fixtures/boot_info_driver.c'),
                  # The handle table's driver checks that no Fiasco thread handle (service_wire.h)
                  # names an entry of the table, and no entry reads as one.
                  Chokepoints::Site.new(glob: 'test/fixtures/handles_driver.c'),
                  Chokepoints::Site.new(glob: 'test/fixtures/fiasco_*_driver.c'),
                  Chokepoints::Site.new(glob: 'tools/fuzz/boot_args_fuzz.c'),
                  Chokepoints::Site.new(glob: 'tools/fuzz/service_wire_fuzz.c')],
          seed: { 'kernel/core/seeded.c' => "#include \"liberx/backend/fiasco/generated/calls.h\"\n" }
        ),
        Chokepoints::Forbidden.new(
          name: 'fiasco-symbols-in-backend',
          rule: "no erXos source outside liberx's fiasco backend references an l4_ symbol",
          design: "#{KERNEL}#chokepoint-checks",
          scope: ERXOS_C_OUTSIDE_FIASCO_BACKEND,
          pattern: /\bl4(?:re|util)?_[A-Za-z0-9_]*/,
          # The host's stand-ins for the few Fiasco names the backend's handoff code uses, which
          # let fiasco_end_test build that code; they declare those names and call nothing.
          sites: [Chokepoints::Site.new(glob: 'test/fixtures/l4_stub/**/*'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/call.h'),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/program.c'),
                  # The slot probe (see fiasco-headers-in-backend) and the two places that hold a
                  # slot's capability index for it.
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/slot_probe.h',
                                        permits: /\Al4_(?:cap_idx_t|umword_t|utcb(?:_t|_mr_u|_br_u)?|msgtag(?:_t|_label)?|ipc_call|ipc_error)\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/guest.c', permits: /\Al4_cap_idx_t\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/program.c', permits: /\Al4_cap_idx_t\z/),
                  # The native space suite's raw gate calls (see fiasco-headers-in-backend).
                  Chokepoints::Site.new(glob: 'test/guest/native_space/raw_gate.h',
                                        permits: /\Al4_(?:cap_idx_t|addr_t|umword_t|uint32_t|utcb(?:_t|_mr_u|_br_u)?|msg_regs_t|buf_regs_t|
                                                     msgtag(?:_t|_label|_words|_items)?|ipc_call|ipc_send|ipc_wait|ipc_error|
                                                     timeout(?:_from_us)?|task_cap_valid|map_(?:obj_)?control|(?:obj_)?fpage)\z/x),
                  # The native interrupt suite's raw detach (see fiasco-headers-in-backend).
                  Chokepoints::Site.new(glob: 'test/guest/native_irq/raw_irq.h', permits: /\Al4_(?:cap_idx_t|error|irq_detach)\z/)],
          seed: { 'kernel/core/seeded.c' => "void f(void) { l4_ipc_call(0, 0, 0, 0); }\n",
                  'liberx/seeded.c' => "void f(void) { l4re_env(); }\n" }
        ),
        # Bytes on this console reach the operator's terminal. Text attributed
        # to a source (a log record, a name) reaches it through the line
        # escape or the log's ASCII class; a program's own output goes out unchanged, as on Unix.
        Chokepoints::Forbidden.new(
          name: 'fiasco-console-sink',
          rule: "only liberx's fiasco console writes to the kernel's log object, and only the root task's report, " \
                "the entropy banner line, the root's device-tree lines, the end path's crash frame and refusals, a task's reaper's refusal, " \
                "the memory, thread, crash, watchdog and interrupt transcripts, the debug log and the standard output of " \
                "a test task, through the service, call it; the root's own standard output and the group's report are debug log records",
          design: "#{FIASCO}#the-console",
          scope: ERXOS_C,
          pattern: /\b(?:l4_vcon_write(?:_u)?|erx_fiasco_console_write)\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/console.[ch]'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/root.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/runtime_entry.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/root_no_program.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/end.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/task_start.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/entropy.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/service.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_memory/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_threads/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_crash/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_watchdog/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_semaphore_race/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_lock/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_irq/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_bench/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_libc_test/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_space/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/guest.c', permits: /\Aerx_fiasco_console_write\z/),
                  # The host test's stand-in for the console, which entropy.c calls; it prints to
                  # the test and is never built for the target.
                  Chokepoints::Site.new(glob: 'test/fixtures/fiasco_entropy_driver.c', permits: /\Aerx_fiasco_console_write\z/)],
          seed: { 'liberx/backend/fiasco/seeded.c' => "void f(void) { l4_vcon_write(0, \"x\", 1); }\n",
                  'liberx/backend/fiasco/root.c' => "void f(void) { l4_vcon_write(0, \"x\", 1); }\n",
                  'liberx/backend/fiasco/libc_root_write.c' => "void f(void) { erx_fiasco_console_write(\"x\", 1); }\n",
                  'liberx/backend/fiasco/park_report.c' => "void f(void) { erx_fiasco_console_write(\"x\", 1); }\n" }
        ),
        # The machine's end is static in end.c, behind erx_fiasco_end and its closed set of
        # causes; a second caller of the platform control, in any of its forms, would end the
        # machine with no cause
        # and no last line.
        Chokepoints::Forbidden.new(
          name: 'fiasco-machine-end',
          rule: 'only the end path, liberx/backend/fiasco/end.c, turns the machine off or resets it, so every end names ' \
                'its cause and writes its last line; the stop core and the kernel glue only decode its request',
          design: "#{FIASCO}#the-end-path",
          scope: ERXOS_C,
          pattern: /\bl4_platform_ctl_\w+|\bERX_FIASCO_PFC_SHUTDOWN\w*/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/end.c'),
                  # The shutdown's words and their decoding (kernel/core/machine_stop.c), with its
                  # host test's driver and fuzz target, which never end a machine.
                  Chokepoints::Site.new(glob: 'include/erx/core/machine_stop.h'),
                  Chokepoints::Site.new(glob: 'kernel/core/machine_stop.c'),
                  # The generated ABI headers define the words (the fiasco_pfc_shutdown rows of
                  # abi/erx_abi.txt, their one source) and send nothing: they may hold the words,
                  # never a platform control call.
                  Chokepoints::Site.new(glob: 'include/erx/abi.h', permits: /\AERX_FIASCO_PFC_SHUTDOWN\w*\z/),
                  Chokepoints::Site.new(glob: 'include/erx/core/abi_stop.h', permits: /\AERX_FIASCO_PFC_SHUTDOWN\w*\z/),
                  # The kernel's side, which decodes the request through the core and never sends one.
                  Chokepoints::Site.new(glob: 'fiasco/kernel/src/erx/erx_machine_stop.cpp'),
                  Chokepoints::Site.new(glob: 'test/fixtures/machine_stop_driver.c'),
                  Chokepoints::Site.new(glob: 'tools/fuzz/root_end_fuzz.c')],
          seed: { 'liberx/backend/fiasco/service.c' => "void f(void) { l4_platform_ctl_system_shutdown(0, 1); }\n",
                  'liberx/backend/fiasco/root.c' => "void f(void) { mr->mr[1] = ERX_FIASCO_PFC_SHUTDOWN_RECORD; }\n",
                  'test/guest/native_crash/guest.c' => "void f(void) { l4_platform_ctl_system_shutdown_u(0, 0, 0); }\n" }
        ),
        # The range table and the pool take no lock, because the service alone runs a
        # body once it is up, and the first thread only before that.
        Chokepoints::Forbidden.new(
          name: 'fiasco-vm-body-callers',
          rule: "only the root service, and the thread table's setup before the service runs, call the vm bodies",
          design: "#{FIASCO}#the-root-service",
          scope: ERXOS_C,
          pattern: /\berx_fiasco_vm_body\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/vm.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/vm_impl.h'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/service.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/service_task.c')],
          seed: { 'liberx/backend/fiasco/seeded.c' => "void f(void) { erx_fiasco_vm_body(0, 0, 0, 0, 0); }\n" }
        ),
        # A thread's CPU set, seat and quantum are its domain's: only a domain row holds them,
        # as bytes in the row's domain_record member, and erx_fiasco_task_domain reads them
        # through a row's domain, so no code reads a sub-space's own row for them. Reading a
        # field of the bytes does not build; every copy or cast of them out of a row names
        # the member, which is what this check refuses.
        Chokepoints::Forbidden.new(
          name: 'fiasco-domain-band-opaque',
          rule: "only the task table, liberx/backend/fiasco/service_task.c and service_task_impl.h, names a task " \
                "row's domain_record member, so every read of a domain record goes through a row's domain",
          design: "#{FIASCO}#threads-bands-and-stops",
          scope: ERXOS_C,
          pattern: /\bdomain_record\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/service_task.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/service_task_impl.h')],
          seed: { 'liberx/backend/fiasco/service.c' =>
                    "\tbcopy(&erx_fiasco_task(task)->domain_record, &domain, sizeof(domain));\n" }
        ),
        # Fiasco maps a request's map items into the receiver's window before the root's decoder
        # sees the message, and the root's own creates and sigma0 calls leave that window armed, so
        # a request could replace what the root holds in a slot. liberx's one wait is
        # erx_fiasco_wait in receive.h, which closes the window before any form of wait, so the
        # service's and the IRQ dispatcher's waits close it by construction. The rule is an allow-list of the
        # l4_ipc_* and l4_irq_* names that cannot wait for a message from any sender (a call's
        # reply comes from its callee alone, which is a kernel object, sigma0 or the root's own
        # gate, never a task; a send, a reply, a sleep, a trigger, an unmask and a detach receive
        # nothing), so a name it does not list, a receive among them, is refused until reviewed.
        # The other sites run in a domain's own task, so no window of theirs holds one of the
        # root's slots: console_warn.c's one l4_ipc receives from no capability and returns at
        # once, the fuzz program's raw operations are what the campaign sends the root, and the
        # native space suite's raw wait is its task's own, for the typed item it sends itself.
        Chokepoints::Forbidden.new(
          name: 'fiasco-service-receive',
          rule: "only receive.h's erx_fiasco_wait, and the programs that run in a domain's own task, wait for a message " \
                "from any sender, so no receive of the root leaves a map item a window to land in",
          design: "#{FIASCO}#the-root-service",
          scope: Chokepoints::Scope.new(own: true, extra: ['otp/erts/emulator/nifs/erxos/**/*',
                                                           'otp/erts/emulator/sys/erxos/**/*']),
          pattern: /\bl4_(?:ipc(?!_(?:call|send|reply|sleep|error)\b)|irq_(?!(?:trigger|unmask|detach)\b))\w*/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/receive.h',
                                        permits: /\Al4_ipc_(?:wait|wait_ext|reply_and_wait|reply_and_wait_ext)\z/),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/console_warn.c', permits: /\Al4_ipc\z/),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/program.c'),
                  Chokepoints::Site.new(glob: 'test/guest/syscall_fuzz/call.h'),
                  Chokepoints::Site.new(glob: 'test/guest/native_space/raw_gate.h', permits: /\Al4_ipc_wait\z/)],
          seed: { 'liberx/backend/fiasco/service.c' => "void f(void) { l4_ipc_reply_and_wait_ext(0, 0, 0, 0, 0); }\n",
                  'liberx/backend/fiasco/thread.c' => "void f(void) { l4_ipc_wait(0, 0, 0); }\n",
                  'liberx/backend/fiasco/park.c' => "void f(void) { l4_ipc_receive(0, 0, 0); }\n",
                  'liberx/backend/fiasco/service_receive.c' => "void f(void) { l4_ipc_wait_ext(0, 0, 0, 0); }\n",
                  'liberx/backend/fiasco/receive.h' => "void f(void) { l4_ipc_receive(0, 0, 0); }\n",
                  'liberx/backend/fiasco/console_warn.c' => "void f(void) { l4_ipc_wait(0, 0, 0); }\n",
                  'liberx/backend/fiasco/irq.c' => "void f(void) { l4_irq_receive(0, 0); }\n",
                  'liberx/backend/fiasco/umtx.c' => "void f(void) { l4_ipc(0, 0, 0, 0, 0, 0, 0); }\n",
                  'otp/erts/emulator/nifs/erxos/seeded.c' => "void f(void) { l4_ipc_open_wait(0); }\n" }
        ),
        # A domain spends kernel memory at will, so a refusal of it is an answer, not a defect:
        # the one module that answers each as ERX_ENOMEM, its call then undone, and ends the
        # machine on any other error, is the only route to a call that charges a task's quota.
        # The pattern also takes the calls' opcodes, the task's and the factory's protocols
        # and the map item's builders, since a map item in any IPC charges its receiver, and
        # sigma0's I/O-memory map, whose map items charge the root. The
        # probes that read Fiasco's own answer make theirs in charge.c behind the test hooks;
        # the other sites are the native task program's request that carries a map item,
        # which the root's receive refuses, and the native space suite's raw gate call with a
        # map item, which the server's closed window refuses.
        Chokepoints::Forbidden.new(
          name: 'fiasco-charge',
          rule: "only liberx's Fiasco backend's charge.c makes a Fiasco call that charges a task's quota: " \
                'l4_task_map, every l4_factory_create form, l4_task_add_ku_mem and l4sigma0_map_iomem',
          design: "#{FIASCO}#the-chokepoint",
          scope: ERXOS_C,
          pattern: /\bl4_(?:task_map|factory_create|task_add_ku_mem|map_(?:obj_)?control)\w*|\bl4sigma0_map_iomem\b|\bL4_(?:TASK_MAP_OP|TASK_ADD_KU_MEM_OP|PROTO_FACTORY|PROTO_TASK|ITEM_MAP)\b|\bL4_MAP_ITEM_\w+/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/charge.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/program.c',
                                        permits: /\A(?:l4_map_obj_control|L4_MAP_ITEM_MAP)\z/),
                  Chokepoints::Site.new(glob: 'test/guest/native_space/raw_gate.h',
                                        permits: /\A(?:l4_map_(?:obj_)?control|L4_MAP_ITEM_(?:MAP|GRANT)|L4_ITEM_MAP)\z/),
                  # The slot probe's refused requests, whose protocol labels it sends.
                  Chokepoints::Site.new(glob: 'test/guest/native_domain/slot_probe.h',
                                        permits: /\AL4_PROTO_(?:TASK|FACTORY)\z/)],
          seed: { 'liberx/backend/fiasco/service.c' => "int f(void) { return l4_error(l4_task_map(t, L4_BASE_TASK_CAP, p, c)); }\n",
                  'liberx/backend/fiasco/irq.c' => "int f(void) { return l4_error(l4_factory_create_irq(L4_BASE_FACTORY_CAP, c)); }\n",
                  'liberx/backend/fiasco/vm.c' => "int f(void) { return l4_error(l4_task_add_ku_mem(L4_BASE_TASK_CAP, &a)); }\n",
                  'liberx/backend/fiasco/service_stubs.c' =>
                    "int f(void) { return l4_error(l4_factory_create_thread(L4_BASE_FACTORY_CAP, c)); }\n",
                  'liberx/seeded.c' => "int f(void) { return l4_ipc_call(c, u, l4_msgtag(L4_PROTO_FACTORY, 3, 0, 0), t).raw; }\n",
                  'liberx/backend/fiasco/thread.c' => "void f(l4_msg_regs_t *m) { m->mr[1] = l4_map_obj_control(c, L4_MAP_ITEM_MAP); }\n",
                  'liberx/backend/fiasco/runtime_entry.c' => "int f(void) { return l4sigma0_map_iomem(L4_BASE_PAGER_CAP, b, w, s, 0); }\n" }
        ),
        # A slice is revoked by its mapping records (#{FIASCO}, "The range table"), which is
        # complete only while every map of a page into a task writes one: only the range table's
        # map effect in vm.c, reached from erx_backend_vm_map_object, maps a page.
        Chokepoints::Forbidden.new(
          name: 'fiasco-page-map',
          rule: "only liberx's Fiasco backend's vm.c maps a page into a task, through erx_fiasco_charge_map, " \
                'so every page mapping has its record',
          design: "#{FIASCO}#the-range-table",
          scope: ERXOS_C,
          pattern: /\berx_fiasco_charge_map\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/vm.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/charge.[ch]')],
          seed: { 'liberx/backend/fiasco/object.c' => "int f(void) { return erx_fiasco_charge_map(t, w, 4, a); }\n" }
        ),
        # A device's memory is made once, inside the range erx_boot_dma_range builds from its
        # catalogue entry's facts, by the root's device step (runtime_entry.c, device_memory) or
        # the domain library's give (dom_apply.c, apply_give_step). The pool holds only the
        # devices' declared total, and the identity create gives a device with a bus offset its
        # CPU addresses, so no other code makes contiguous memory by either create. The backends
        # define both, the identity create over the ranged one; the test guests exercise them.
        Chokepoints::Forbidden.new(
          name: 'contiguous-create-callers',
          rule: "only the root's device step and the domain library's give make a device's contiguous memory, " \
                'inside the range erx_boot_dma_range builds',
          design: "#{FIASCO}#the-pool",
          scope: Chokepoints::Scope.new(own: true, extra: [GLUE, 'otp/erts/emulator/nifs/erxos/**/*',
                                                           'otp/erts/emulator/sys/erxos/**/*']),
          pattern: /\berx_mem_create_contiguous(?:_in)?\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/api.h'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/service_stubs.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/hosted/vm.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/runtime_entry.c',
                                        permits: /\Aerx_mem_create_contiguous_in\z/),
                  Chokepoints::Site.new(glob: 'liberx/system/dom_apply.c', permits: /\Aerx_mem_create_contiguous_in\z/),
                  Chokepoints::Site.new(glob: 'test/guest/function_api/*.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_irq/guest.c'),
                  Chokepoints::Site.new(glob: 'test/guest/native_task/program.c'),
                  # native_space's call_rights case passes a task a contiguous object with PHYS and without,
                  # for erx_mem_dma_addr.
                  Chokepoints::Site.new(glob: 'test/guest/native_space/guest.c', permits: /\Aerx_mem_create_contiguous\z/),
                  # The device NIF's harness, whose stand-in for the backend defines the create.
                  Chokepoints::Site.new(glob: 'test/fixtures/erx_device_harness.c')],
          seed: { 'liberx/system/dom_lib.c' => "void f(void) { erx_mem_create_contiguous(0, 0, 4096, 0, &m); }\n",
                  'liberx/backend/fiasco/runtime_entry.c' =>
                    "void f(void) { erx_mem_create_contiguous(0, 0, 4096, 0, &m); }\n",
                  'liberx/backend/fiasco/root.c' => "void f(void) { erx_mem_create_contiguous_in(0, 4096, &r, &m); }\n",
                  'otp/erts/emulator/nifs/erxos/erx_device.c' =>
                    "void f(void) { erx_mem_create_contiguous_in(0, 4096, &r, &m); }\n" }
        ),
        # An entry with rights of its own making comes only from a create, which records its
        # type's set (object.c's object_make, behind erx_fiasco_object_create, _carve and _root_make);
        # every entry made from another goes
        # through the one copy (handles.c, erx_backend_handle_copy), which keeps only the
        # source's rights within the mask. Another caller of the add could make an entry with
        # rights its source lacks. The rule is by file, so object.c's other functions are held
        # to it by review.
        Chokepoints::Forbidden.new(
          name: 'handle-add-callers',
          rule: "only the Fiasco backend's create and the handle table's one copy add a handle entry, so an entry " \
                "made from another holds no right its source's lacks",
          design: "#{FIASCO}#rights",
          scope: ERXOS_C,
          pattern: /\berx_backend_handle_add\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/core/handles.[ch]'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/object.c'),
                  Chokepoints::Site.new(glob: 'test/fixtures/handles_driver.c')],
          seed: { 'liberx/backend/fiasco/irq.c' => "void f(void) { erx_backend_handle_add(&o, h, 0, ~0u, &v); }\n",
                  'liberx/backend/fiasco/object_seeded.c' => "int (*add)() = erx_backend_handle_add;\n" }
        ),
        # Admission is the one way from a request's capability field to a record
        # (docs/design-fiasco.md, "Handles"): the generated dispatch admits every request by
        # its own row's plan, and object.c's pass admits each map item. Another caller could
        # admit by a plan of its own making and hand a body a record its row never named.
        # object.c's test hook of a task's refused count admits a space by a fixed plan.
        Chokepoints::Forbidden.new(
          name: 'fiasco-admit-callers',
          rule: "only the generated dispatch and object.c (its pass and its test hook of a task's refused count) admit " \
                "a request's capability fields",
          design: "#{FIASCO}#handles",
          scope: ERXOS_C,
          pattern: /\berx_fiasco_object_admit\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/object.[ch]'),
                  Chokepoints::Site.new(glob: 'liberx/backend/fiasco/generated/wire.c')],
          seed: { 'liberx/backend/fiasco/body_budget.c' => "void f(void){ erx_fiasco_object_admit(0,0,0,0); }\n",
                  'liberx/backend/fiasco/slice.c' => "int (*admit)() = erx_fiasco_object_admit;\n" }
        ),
        # A body reaches a record only through an admitted argument (docs/design-fiasco.md,
        # "Handles"): the operations on a record's or a task's index, and the complete argument
        # types, are in the backend's private headers, which only the modules that own records
        # include, and the generated ones only object.c, object_impl.h and the dispatch. A body
        # file that included one could act on an index no request named. vm_device_impl.h maps
        # any physical page into the root, so only vm.c and the root's device shims include it.
        Chokepoints::Forbidden.new(
          name: 'fiasco-private-headers',
          rule: "only each of the Fiasco backend's private headers' owners include it (*_impl.h and the " \
                "generated wire_admitted.h), never a body file",
          design: "#{FIASCO}#handles",
          scope: Chokepoints::Scope.new(own: true, except: ['kernel/**/*']),
          pattern: FIASCO_PRIVATE_INCLUDE,
          sites: FIASCO_PRIVATE_OWNERS.flat_map { |header, owners| owners.map { |owner| [owner, header] } }
                                      .group_by(&:first)
                                      .map do |owner, pairs|
                   Chokepoints::Site.new(glob: owner,
                                         permits: Regexp.union(pairs.map { |_, header| fiasco_private_include(header) }))
                 end,
          seed: { 'liberx/backend/fiasco/body_budget.c' => "#include \"liberx/backend/fiasco/budget_impl.h\"\n",
                  'liberx/backend/fiasco/body_vm.c' => "#include \"vm_impl.h\"\n",
                  'liberx/backend/fiasco/body_memory.c' => "#include \"liberx/backend/fiasco/generated/wire_impl.h\"\n",
                  'liberx/backend/fiasco/slice.c' => "#include \"liberx/backend/fiasco/generated/wire_impl.h\"\n",
                  'liberx/backend/fiasco/service_task.c' => "#include \"liberx/backend/fiasco/vm_device_impl.h\"\n" }
        ),
        # No function a body can call takes a raw handle (docs/design-fiasco.md, "Handles"): the
        # task-side calls take one, and in the root it names the root's own table, so a body that
        # called one would act for its caller on an object no admission checked. A body file and
        # every tree header it reaches include only standard headers, erXos's public ones and
        # the listed liberx headers, none of which declares such a call.
        Chokepoints::Forbidden.new(
          name: 'fiasco-body-includes',
          rule: 'a Fiasco body file, and every header it reaches, includes only the headers ' \
                'FIASCO_BODY_STANDARD_HEADERS, FIASCO_BODY_PUBLIC_HEADERS and FIASCO_BODY_HEADERS list',
          design: "#{FIASCO}#handles",
          scope: Chokepoints::Scope.new(own: false, extra: FIASCO_BODY_REACH),
          pattern: FIASCO_BODY_INCLUDE_REFUSED,
          sites: [],
          seed: { 'liberx/backend/fiasco/body_handle.c' => "#include \"liberx/backend/fiasco/service.h\"\n",
                  'liberx/backend/fiasco/body_vm.c' => "#include \"thread.h\"\n",
                  'liberx/backend/fiasco/body_time.c' => "#include <liberx/backend/api.h>\n",
                  'liberx/backend/fiasco/body_space.c' => "#include \"erx/dom_lib.h\"\n",
                  'liberx/backend/fiasco/body_gate.c' => "#include <budget_impl.h>\n",
                  'liberx/backend/fiasco/budget.h' => "#include \"liberx/backend/api.h\"\n",
                  'liberx/backend/fiasco/generated/wire.h' => "#include \"liberx/backend/fiasco/service.h\"\n" }
        ),
        # The thin bodies' entry points (erx_fiasco_body_<call>, which the generated wire.h
        # declares) take a request's admitted arguments and run its effect; called from
        # anywhere but the dispatch, they would run it with arguments admitted for another
        # call, or none. Only the generated dispatch, wire.c, calls one, and wire.h declares
        # them; a body file names only its own, which it defines.
        Chokepoints::Forbidden.new(
          name: 'fiasco-body-entry-callers',
          rule: 'only the generated dispatch calls a body entry point (erx_fiasco_body_<call>); ' \
                'a body file names only its own',
          design: "#{FIASCO}#handles",
          scope: ERXOS_C,
          pattern: /\berx_fiasco_body_\w+/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/generated/wire.[ch]'),
                  *FIASCO_BODY_ENTRIES.map { |body, entries| Chokepoints::Site.new(glob: body, permits: entries) }],
          seed: { 'liberx/backend/fiasco/service.c' =>
                    "static const void *const f[] = {\nerx_fiasco_body_mem_seal,\n};\n",
                  'liberx/backend/fiasco/body_vm.c' =>
                    "void\nf(void)\n{\n\t(void)erx_fiasco_body_mem_seal(0, 0, 0, 0);\n}\n" }
        ),
        # A request's effects run only from its body file, which the dispatch calls with the
        # arguments admission gave; an owner's module calling another module's effect would run
        # it with arguments no admission checked for that call. Each owner may call its own.
        # erx_fiasco_vm_body, the range effect on a task's index, has its own rule.
        Chokepoints::Forbidden.new(
          name: 'fiasco-body-effect-callers',
          rule: "only the body files call a request's effects (erx_fiasco_*_body), each owner only its own",
          design: "#{FIASCO}#handles",
          scope: ERXOS_C,
          pattern: /\berx_fiasco_(?!vm_body\b)\w+_body\b/,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/fiasco/body_*.c'),
                  *FIASCO_EFFECT_DECLARATIONS.map do |header, effects|
                    Chokepoints::Site.new(glob: header, permits: effects)
                  end,
                  *FIASCO_BODY_EFFECTS.map do |owner, effects|
                    Chokepoints::Site.new(glob: "liberx/backend/fiasco/#{owner}", permits: effects)
                  end],
          seed: { 'liberx/backend/fiasco/service_task.c' => "void f(void) { (void)erx_fiasco_task_write_body(0, 0); }\n",
                  'liberx/backend/fiasco/runtime_entry.c' =>
                    "void f(void) { (void)erx_fiasco_gate_take_body(0, 0, 0); }\n",
                  'liberx/backend/fiasco/budget.h' =>
                    "static inline int f(void) { return (erx_fiasco_task_stop_body(0, 0, 0)); }\n" }
        ),
        # ERX_CAP_SELF as a budget is the Fiasco backend's reserved value for the caller's own
        # budget (docs/track/fiasco, "budget arguments"); erXos's kernel has none. Every
        # creator above the backend passes its boot information's budget, so the kernel port
        # changes one value; the backend's own creators and musl's thread seam run before
        # the system page exists. Test guests are the backend's own tests. The rule reads a
        # line at a time, so a call split before its budget argument gets past it.
        Chokepoints::Forbidden.new(
          name: 'fiasco-self-budget',
          rule: "only liberx's backends, musl's thread seam and the backend's tests pass ERX_CAP_SELF as a budget",
          design: "#{FIASCO}#handles",
          scope: Chokepoints::Scope.new(own: true, extra: [GLUE, 'otp/erts/emulator/nifs/erxos/**/*',
                                                           'otp/erts/emulator/sys/erxos/**/*']),
          pattern: Regexp.union(
            /\berx_(?:thread_create|irq_create|mem_create(?:_physical|_contiguous(?:_in)?|_paged)?|space_create(?:_domain)?|
               group_create|image_slice|gate_create|budget_create)\s*\(\s*ERX_CAP_SELF\b/x,
            /\berx_mem_child\s*\([^,()]*,\s*ERX_CAP_SELF\b/
          ),
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/**/*'),
                  Chokepoints::Site.new(glob: 'musl/src/thread/erxos/clone.c'),
                  Chokepoints::Site.new(glob: 'test/**/*')],
          seed: { 'liberx/system/dom_apply.c' => "void f(void) { erx_mem_create(ERX_CAP_SELF, 4096, 0, &m); }\n",
                  'otp/erts/emulator/nifs/erxos/erx_device.c' => "void f(void) { erx_mem_child(p, ERX_CAP_SELF, 0, 4096, &c); }\n" }
        ),
        Chokepoints::Forbidden.new(
          name: 'one-erx-trap',
          rule: "kernel calls only through liberx: the ABI's trap only in liberx's erx and fiasco backends, " \
                'and no other trap or raw instruction word in erXos C',
          design: "#{FIASCO}#verification",
          scope: ERXOS_C,
          pattern: TRAP,
          sites: [Chokepoints::Site.new(glob: 'liberx/backend/erx/arch/aarch64/**/*', permits: ERX_TRAP),
                  Chokepoints::Site.new(glob: FIASCO_BACKEND, permits: ERX_TRAP),
                  # The stack proof's host fixtures plant raw instruction
                  # words its extractor must refuse; no build links them.
                  Chokepoints::Site.new(glob: 'test/fixtures/stack_graph/*.c', permits: /\A\.inst\z/)],
          seed: { 'kernel/core/seeded.c' => "void f(void) { __asm__ volatile(\"sv\\\nc #0\"); }\n",
                  'kernel/core/escaped.c' => "void f(void) { __asm__ volatile(\"mov x0, #1\\n\\tsvc #0\"); }\n",
                  'kernel/core/joined.c' => "void f(void) { __asm__ volatile(\"s\" \"vc #0\"); }\n",
                  'kernel/core/word.c' => "void f(void) { __asm__ volatile(\".word 0xd4000001\"); }\n",
                  'kernel/core/word.S' => "\t.word 0xd4000001\n",
                  'kernel/core/named.h' => "#define ERX_TRAP_MNEMONIC \"svc\"\n",
                  'liberx/backend/erx/arch/aarch64/seeded.c' => "void g(void) { __asm__ volatile(\"svc #0\"); }\n" }
        ),
        Chokepoints::Forbidden.new(
          name: 'seam-only-from-glue',
          rule: "the glue alone of Fiasco's sources includes erXos's headers",
          design: "#{FIASCO}#interfaces",
          scope: Chokepoints::Scope.new(own: false, extra: ['fiasco/kernel/**/*'], except: [GLUE]),
          pattern: %r{#{INCLUDE}[<"]erx/}i,
          seed: { 'fiasco/kernel/src/kern/seeded.cpp' => "#include \"erx/core/watchdog.h\"\n" }
        ),
        Chokepoints::Pending.new(
          name: 'vector-route', rule: 'every user-mode vector entry is one direct branch to one of the three ' \
                                      'erXos stubs, and erx_user_sync_entry classifies first (B1)',
          design: "#{FIASCO}#verification",
          awaits: ['fiasco/kernel/src/erx/entry.cpp', 'tools/check_vectors.rb'],
          reason: 'reads the vector table and the stubs in the kernel disassembly'
        ),
        Chokepoints::Elsewhere.new(
          name: 'glue-imports', rule: "a glue object's undefined symbols are all listed for its file in " \
                                      'fiasco/erx_glue_imports.txt',
          design: "#{FIASCO}#interfaces", check: 'GlueImports, on every kernel build',
          test: 'test/host/glue_imports_test.rb'
        ),
        Chokepoints::Pending.new(
          name: 'raw-allocator-sites', rule: "the linked kernel's call sites of the raw page allocator are the " \
                                             'funnel and the listed boot-time functions (B9)',
          design: "#{FIASCO}#verification",
          awaits: ['fiasco/erx_boot_allocators.txt', 'fiasco/kernel/src/erx/budget.cpp'],
          reason: "reads the linked kernel's call graph"
        ),
        # A thread's class is fixed at creation, so what a runtime can make an executor of
        # is decided in two places: the one call that makes one, and the one option that asks.
        Chokepoints::Forbidden.new(
          name: 'executor-create-caller',
          rule: "only ethr_thr_create and liberx's program layer, for its event executor, call " \
                'erx_pthread_create_executor',
          design: 'docs/design-runtime.md#threads-and-synchronisation',
          scope: Chokepoints::Scope.new(own: true, extra: ['otp/**/*'], except: ['otp/erts/emulator/asmjit/**/*']),
          pattern: /\berx_pthread_create_executor\b/,
          sites: [Chokepoints::Site.new(glob: 'musl/src/thread/erxos/pthread_create_executor.c'), Chokepoints::Site.new(glob: 'otp/erts/lib_src/pthread/ethread.c'),
                  Chokepoints::Site.new(glob: 'liberx/pthread_executor.h'),
                  Chokepoints::Site.new(glob: 'liberx/program/program.c'),
                  Chokepoints::Site.new(glob: 'liberx/backend/hosted/thread.c'),
                  Chokepoints::Site.new(glob: 'test/fixtures/hosted_executor_driver.c'),
                  # A link stub that aborts if called: exec_release_test links program.c, which
                  # names the call, and runs none of it.
                  Chokepoints::Site.new(glob: 'test/fixtures/exec_release_stubs.c')],
          seed: { 'otp/erts/emulator/beam/seeded.c' => "void f(void) { erx_pthread_create_executor(0, 0, 0, 0); }\n" }
        ),
        Chokepoints::Forbidden.new(
          name: 'executor-option-setter',
          rule: "only erl_process.c, in erts_start_schedulers, sets ethr_thr_opts's executor by name",
          design: 'docs/design-runtime.md#threads-and-synchronisation',
          scope: Chokepoints::Scope.new(own: false, extra: ['otp/**/*'], except: ['otp/erts/emulator/asmjit/**/*']),
          pattern: /(?:\.|->)executor\s*=(?!=)/,
          sites: [Chokepoints::Site.new(glob: 'otp/erts/emulator/beam/erl_process.c')],
          seed: { 'otp/erts/emulator/beam/seeded.c' => "void f(ethr_thr_opts *o) { o->executor = 1; }\n" }
        ),
        Chokepoints::Pending.new(
          name: 'pmem-converter-sites', rule: 'Mem_layout::pmem_to_phys, Mem_layout::phys_to_pmem and ' \
                                              "Kmem::kdir->virt_to_phys are called only from their listed callers",
          design: "#{FIASCO}#risks",
          awaits: ['fiasco/kernel/src/erx/thread.cpp'],
          reason: "reads the linked kernel's call graph; the callers are inherited Fiasco's"
        )
      ]
    )
  end
end
