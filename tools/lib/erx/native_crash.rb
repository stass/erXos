# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'boot_image'
require_relative 'crash_frame'
require_relative 'error'
require_relative 'fiasco'
require_relative 'native_root'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'root_fault'
require_relative 'runner'

module Erx
  # A root thread's fault, and the root's halt, on QEMU (docs/design-fiasco.md, "Faults,
  # and the fault of the root task", "The end path"): test/guest/native_crash touches
  # what it must not, or stops its own space, one case per image. A run that ended the
  # machine proves little alone, so the crash frame in its log is read back and held
  # to what the guest said it would do: a read of a decommitted page, a write to a
  # read-only page, a read from another thread than the first, a trap, and a stop with
  # the halt case's status. The kernel must then take the root's end with its record,
  # naming the record's cause, and reset. A page with too many rights makes the touch
  # succeed, and then the guest's next line fails the run.
  module NativeCrash
    MEMORY_MIB = 512
    SOURCES = [*NativeRoot::RUNTIME, *NativeRoot::VM, *NativeRoot::SERVICE, 'test/guest/native_crash/guest.c'].freeze
    MEMORY = RootFault::MEMORY
    UNDEFINED = RootFault::UNDEFINED
    EXIT = CrashFrame::CODEC.member('fault_kind', 'exit')
    HALT = CrashFrame::CODEC.member('crash_cause', 'halt')
    # The status the guest's halt case stops the root with, its ERX_CRASH_HALT_STATUS.
    HALT_STATUS = 7
    # A case's kind is the fault kind its record carries; the halt case's, exit, makes
    # its record's cause halt rather than fault.
    Case = Data.define(:name, :number, :kind, :write) do
      def cause = kind == EXIT ? 'halt' : 'fault'
    end
    CASES = [
      Case.new(name: 'decommitted', number: 1, kind: MEMORY, write: false),
      Case.new(name: 'read_only_write', number: 2, kind: MEMORY, write: true),
      Case.new(name: 'other_thread', number: 3, kind: MEMORY, write: false),
      Case.new(name: 'trap', number: 4, kind: UNDEFINED, write: false),
      Case.new(name: 'halt', number: 5, kind: EXIT, write: false)
    ].freeze
    ADDRESS_LINE = /^erx: crash: address (?<address>[0-9a-f]{16})\r?$/n
    UNCAUGHT_LINE = /^erx: crash: (UNCAUGHT|[a-z -]+ FAILED)/n
    # The kernel's line for the root's end through its record (kern/erx_machine_stop.cpp).
    KERNEL_END_LINE = /^erx: kernel stop: the root task's end: (?<cause>[a-z]+), its record at 0x\h+\r?$/n

    module_function

    def checkpoints
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB),
       { name: 'crash-address', pattern: /\Aerx: crash: address /n, seconds: 30 }.freeze].freeze
    end

    # Holds one run's log to its case. Raises on the first disagreement.
    # The root's image lies above RAM's first address, ram_first, wherever root.ld places
    # it, so a fault in the root's code has a pc at or above it.
    def judge(serial, kase, ram_first:)
      uncaught = UNCAUGHT_LINE.match(serial)
      raise Error, "#{kase.name}: the guest says #{uncaught[0]}" if uncaught

      said = ADDRESS_LINE.match(serial) || raise(Error, "#{kase.name}: no address line")
      result = CrashFrame.read(serial)
      raise Error, "#{kase.name}: #{CrashFrame.report(result).join(' / ')}" unless result.status == :valid

      record = result.record
      disagreements = kase.kind == EXIT ? halt_disagreements(record) : fault_disagreements(record, kase, said, ram_first)
      raise Error, "#{kase.name}: the record's #{disagreements.join(', ')} disagree: #{record}" unless disagreements.empty?
      ended = KERNEL_END_LINE.match(serial)
      raise Error, "#{kase.name}: the kernel did not take the root's end with its record" unless ended
      raise Error, "#{kase.name}: the kernel's stop names cause #{ended[:cause]}, not #{kase.cause}" unless ended[:cause] == kase.cause
      raise Error, "#{kase.name}: the machine did not end by a reset" unless CrashFrame::RESET_LINE.match?(serial)

      record.fetch('fault')
    end

    def fault_disagreements(record, kase, said, ram_first)
      disagreements = RootFault.disagreements(record, kind: kase.kind, address: said[:address].to_i(16), write: kase.write)
      record.fetch('fault').fetch('pc') >= ram_first ? disagreements : [*disagreements, 'pc']
    end

    # The root's own stop writes a record of cause halt whose fault is its exit, with
    # the status it stopped with.
    def halt_disagreements(record)
      fault = record.fetch('fault')
      { 'cause' => record.fetch('cause') == HALT, 'kind' => fault.fetch('kind') == EXIT,
        'status' => fault.fetch('status') == HALT_STATUS }.reject { |_name, agrees| agrees }.keys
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
        @build = File.join(@root, 'build/native-crash')
      end

      # Boots each case under each accelerator at each CPU count, with the kernel as
      # last built unless asked to rebuild. Any disagreement raises.
      def call(accels:, cpus: [1, 4], jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        images = CASES.to_h { |kase| [kase, image(fiasco, kase)] }
        placement.each(accels: accels, cpus: cpus) do |accel, count, remote|
          faults = CASES.to_h { |kase| [kase.name, one(accel, count, remote, kase, images.fetch(kase))] }
          ["#{accel}-#{count}cpu", faults.freeze]
        end
      end

      private

      def one(accel, count, remote, kase, built)
        report = Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: accel, cpus: count, remote: remote, image: built.single, memory_mib: MEMORY_MIB,
                                                            checkpoints: NativeCrash.checkpoints, machine_end: true)
        NativeCrash.judge(File.binread(File.expand_path(report.fetch('serial_log'), @root)), kase, ram_first: @platform.ram_first)
      end

      def image(fiasco, kase)
        directory = File.join(@build, kase.name)
        root_task = NativeRoot.new(root: @root, source: @source, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                   fiasco: fiasco)
                              .build(name: 'crash-root', sources: SOURCES, directory: File.join(directory, 'root'),
                                     flags: ["-DERX_CRASH_CASE=#{kase.number}", "-DERX_CRASH_HALT_STATUS=#{HALT_STATUS}"])
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker)
                 .build(directory: File.join(directory, 'image'), stand_in_root: root_task)
      end
    end
  end
end
