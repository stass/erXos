# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'boot_image'
require_relative 'error'
require_relative 'fiasco'
require_relative 'native_root'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'runner'

module Erx
  # The system's image end to end on QEMU (docs/design-fiasco.md, "Verification",
  # "Native boot"): bootstrap places the kernel, sigma0 and the native root task;
  # the kernel prints erXos's banner; the root task reports the record it took
  # from the handoff page; and the root task powers the machine off, so its last
  # line is erx: end off and QEMU exits by itself. A root that never asks fails at
  # that line's checkpoint, and one whose power-off the kernel ignores fails when the
  # watchdog's reset ends the machine instead, though QEMU exits either way. The
  # kernel's capability slot 10 is empty, so sigma0's calls that name its objects fail; the
  # root's line, which needs sigma0 serving the root's faults, shows that sigma0
  # ignores the failure (docs/design-debugger.md, "What changes for the backend").
  module NativeBoot
    MEMORY_MIB = 512

    # What the root's line must report for this archive.
    def self.root_line(built)
      /\Aerx: root task: build #{built.build_id} index #{built.index_hash} entries [0-9]+\r?\n\z/n
    end

    # The transcript of one boot of this archive, each checkpoint in its order.
    def self.checkpoints(built)
      line = root_line(built)
      root = { name: 'root-task', pattern: /\Aerx: root task/n, seconds: 30,
               verify: ->(text) { raise Error, "the root task reports #{text.inspect}, not this image" unless line.match?(text) } }.freeze
      off = { name: 'end-off', pattern: /\Aerx: end off\r?\n\z/n, seconds: 30 }.freeze
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB), root, off].freeze
    end

    # The machine's last end line, which only a power-off makes erx: end off.
    def self.check_end(serial)
      last = serial.scan(/^erx: end (?:off|reset)\r?$/n).last
      raise Error, "the machine ended by #{last.inspect}, not by a power-off" unless last&.start_with?('erx: end off')
    end

    class Run
      # source is the tree the root's C comes from, which a test may seed with a fault.
      def initialize(root:, source: root, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @source = File.expand_path(source)
        @platform = platform
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-boot')
      end

      # Rebuilds the kernel, so make decides what is stale, unless the caller has
      # just built it, then boots the image under each accelerator at each CPU
      # count. Returns each run's serial log and boot time; any disagreement raises.
      def call(accels:, cpus: [1, 4], jobs: 4, build: true, placement: QemuCells::HERE)
        Fiasco.new(root: @root, runner: @runner, compiler: @compiler).build(jobs: jobs) if build
        built = image
        points = NativeBoot.checkpoints(built)
        placement.each(accels: accels, cpus: cpus) do |accel, count, remote|
          report = Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: accel, cpus: count, remote: remote, image: built.single, memory_mib: MEMORY_MIB,
                                                              checkpoints: points, machine_end: true)
          NativeBoot.check_end(File.binread(report.fetch('serial_log')))
          ["#{accel}-#{count}cpu", { serial: report.fetch('serial_log'), seconds: report.fetch('elapsed_seconds') }.freeze]
        end
      end

      private

      def image
        root_task = NativeRoot.new(root: @root, source: @source, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform)
                              .build_no_program(directory: File.join(@build, 'root'))
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task)
      end
    end
  end
end
