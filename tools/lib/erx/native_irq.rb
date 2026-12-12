# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'boot_image'
require_relative 'device_nif'
require_relative 'error'
require_relative 'fiasco'
require_relative 'native_root'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'runner'

module Erx
  # Interrupts through the readiness interface on QEMU (docs/design-fiasco.md,
  # "Interrupts and readiness", "Verification"): test/guest/native_irq sets up a device
  # line and software objects, parks an executor, and asks for each character the
  # harness types, whose label and byte come back on the same serial line. Last, a holder
  # task (test/guest/native_irq/program.c) binds the line the root passed it, and the
  # third character's label is the holder's.
  module NativeIrq
    MEMORY_MIB = 512
    PROGRAM_PATH = 'boot/native-irq-holder'
    PROGRAM_SOURCES = [*NativeRoot::TASK, 'test/guest/native_irq/program.c'].freeze
    # The device NIF's C below ERTS's glue, from its one list (erx_device.mk, read by device_nif.rb), with
    # AArch64's cache maintenance. It reads no C library header: mem.h's primitives come from
    # root_mem.c here. The architecture's file finds the NIF's headers as ERTS's build lets
    # it, by directory.
    DEVICE_NIF = DeviceNif.sources(root: File.expand_path('../../..', __dir__), arch: 'aarch64').freeze
    DEVICE_NIF_FLAGS = ['-I', DeviceNif::DIRECTORY].freeze
    SOURCES = [*NativeRoot::RUNTIME, *NativeRoot::VM, *NativeRoot::SERVICE, *NativeRoot::LAUNCH, *DEVICE_NIF,
               'test/guest/native_irq/guest.c'].freeze
    LABEL_UART = 0x55a0
    # test/guest/native_irq/holder.h's HOLDER_LABEL.
    LABEL_HOLDER = 0x55f5
    # What the harness types, one character per prompt.
    FIRST = 'a'
    SECOND = 'b'
    HOLDER = 'c'
    FAILED_LINE = /^erx: irq: .* FAILED/n
    # The doorbell flood case's threshold (docs/design-fiasco.md, "Verification", doorbell
    # flood): its work under the flood takes at most this many times its unloaded time.
    FLOOD_BOUND = 10
    FLOOD_LINE = /^erx: irq: doorbell flood: alone (?<alone>\d+) ns, flooded (?<flooded>\d+) ns, ratio (?<ratio>\d+\.\d+)/n
    # Accelerators that emulate the CPU. Their delivery path, an interrupt between CPUs, a
    # kernel entry and two switches, costs far more against the flood's work than a CPU's
    # does, so there the case's ratio is reported as measured and its threshold unsupported.
    EMULATED = %w[tcg].freeze
    # What became of a cell's doorbell flood: its ratio, the accelerator it ran under, and
    # whether the threshold was judged there. A cell whose flood went unjudged is partial.
    FloodVerdict = Data.define(:ratio, :accel, :judged) do
      def to_s
        measured = "doorbell flood ratio #{ratio} under #{accel}"
        judged ? "#{measured}, within #{FLOOD_BOUND} times" : "#{measured}, measured; its #{FLOOD_BOUND} times threshold unsupported there"
      end
    end

    module_function

    def uart_line(byte, who: 'uart', label: LABEL_UART)
      /\Aerx: irq: #{who} label byte 0x#{format('%016x', label)} 0x#{format('%016x', byte.ord)}\r?\n/n
    end

    def checkpoints
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB),
       point('irq-time-page', /\Aerx: irq: the time page agrees/n, 30),
       point('irq-uart-registers', /\Aerx: irq: sigma0 gave the UART/n, 30),
       point('irq-line-free', /\Aerx: irq: the UART's receive line is free/n, 30),
       point('irq-device-window', /\Aerx: irq: a window made again spends no device window/n, 60),
       point('irq-msi-lines', /\Aerx: irq: MSI lines come from the frame's lowest free one/n, 30),
       point('irq-object-space', /\Aerx: irq: the object space ends at slot 65535/n, 30),
       point('irq-parked-wake', /\Aerx: irq: a parked executor woke/n, 60),
       point('irq-before-park', /\Aerx: irq: a trigger before the park returned/n, 60),
       point('irq-repeated-delivery', /\Aerx: irq: repeated delivery: rings /n, 60),
       point('irq-once-and-order', /\Aerx: irq: each label once, oldest first/n, 60),
       point('irq-move-unbind', /\Aerx: irq: a bind moves, an unbind stops/n, 60),
       point('irq-timed-park', /\Aerx: irq: a timed park ended/n, 60),
       point('irq-rounds', /\Aerx: irq: rounds of ring and park/n, 120),
       point('irq-direct-doorbell', /\Aerx: irq: a ring and its wake made no request to the root/n, 60),
       point('irq-closed-handle', /\Aerx: irq: a closed handle rings nothing/n, 60),
       point('irq-destroyed-handle', /\Aerx: irq: a destroyed handle answers stale/n, 60),
       point('irq-prompt-first', /\Aerx: irq: type a character/n, 30, type: FIRST),
       point('irq-pending-masked', /\Aerx: irq: a pending line stayed masked until its first ack/n, 30),
       point('irq-first-character', uart_line(FIRST), 60),
       point('irq-prompt-second', /\Aerx: irq: type another/n, 30, type: SECOND),
       point('irq-second-character', uart_line(SECOND), 60),
       point('irq-holder-prompt', /\Aerx: irq: the holder waits for a character/n, 60, type: HOLDER),
       point('irq-holder-character', uart_line(HOLDER, who: 'holder', label: LABEL_HOLDER), 60),
       # The unloaded work, the ringers' start and the flooded work each end within the
       # guest's PATIENCE_NS, 30 seconds, so the guest's own deadline speaks first.
       point('irq-doorbell-flood', /\Aerx: irq: doorbell flood: /n, 120),
       point('irq-done', /\Aerx: irq: done/n, 30)].freeze
    end

    def point(name, pattern, seconds, **rest) = { name: name, pattern: pattern, seconds: seconds, **rest }.freeze

    # Raises on a failure the guest named, which a transcript's timeout would only imply, or on
    # a doorbell flood past its threshold. Returns the flood's FloodVerdict, or nil.
    def judge(serial, accel:)
      failed = FAILED_LINE.match(serial)
      raise Error, "the guest says #{failed[0].inspect}" if failed

      flood_verdict(serial, accel: accel)
    end

    # The doorbell flood's ratio against FLOOD_BOUND, judged under an accelerator that runs the
    # CPU, compared on the two times, and left unjudged under one that emulates it; nil when
    # the serial has no flood line, as on other than four CPUs, where the guest reports the
    # case unsupported.
    def flood_verdict(serial, accel:)
      flood = FLOOD_LINE.match(serial)
      return nil unless flood

      verdict = FloodVerdict.new(ratio: flood[:ratio], accel: accel, judged: !EMULATED.include?(accel))
      if verdict.judged && Integer(flood[:flooded], 10) > FLOOD_BOUND * Integer(flood[:alone], 10)
        raise Error, "doorbell flood: the work took more than #{FLOOD_BOUND} times its unloaded time (ratio #{verdict.ratio} under #{accel})"
      end

      verdict
    end

    class Run
      # source is the tree the root's C comes from, which a test may seed with a fault.
      def initialize(root:, source: root, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @platform = platform
        @source = File.expand_path(source)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-irq')
      end

      # Boots the image under each accelerator at each CPU count, with the kernel
      # as last built unless asked to rebuild. Any disagreement raises.
      def call(accels:, cpus: [1, 4], jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        built = image(fiasco)
        placement.each(accels: accels, cpus: cpus) do |accel, count, remote|
          ["#{accel}-#{count}cpu", boot(built, accel, count, remote).freeze]
        end
      end

      private

      def boot(built, accel, count, remote)
        directory = File.join(@root, 'build/qemu', "irq-#{accel}-#{count}cpu-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}")
        report = Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: accel, cpus: count, remote: remote, image: built.single, memory_mib: MEMORY_MIB,
                                                            checkpoints: NativeIrq.checkpoints, machine_end: true, directory: directory)
      rescue Error => e
        serial = File.join(directory, 'serial.log')
        NativeIrq.judge(File.binread(serial), accel: accel) if File.file?(serial)
        raise e
      else
        serial = report.fetch('serial_log')
        flood = NativeIrq.judge(File.binread(serial), accel: accel)
        { serial: serial, seconds: report.fetch('elapsed_seconds'), flood: flood }
      end

      def image(fiasco)
        native = NativeRoot.new(root: @root, source: @source, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                fiasco: fiasco)
        program = native.build_task(name: 'native-irq-holder', sources: PROGRAM_SOURCES, directory: File.join(@build, 'program'), flags: [])
        root_task = native.build(name: 'irq-root', sources: SOURCES, directory: File.join(@build, 'root'), flags: ['-DERX_FIASCO_TEST_HOOKS', *DEVICE_NIF_FLAGS])
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task, programs: { PROGRAM_PATH => program })
      end
    end
  end
end
