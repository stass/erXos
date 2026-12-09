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
  # A backend lock wanted at a band's ceiling while a thread at its base holds it on the
  # same CPU (docs/design-fiasco.md, "Locks", "Locks and priorities"): test/guest/native_lock
  # runs as the root and reports the case on one line, then ends the machine. The backend's
  # lock (liberx/backend/fiasco/lock.h) is a spinlock whose waiter yields, and Fiasco's yield
  # gives the CPU only to a thread of the yielder's own priority, so the case fails until the
  # lock is the design's word and semaphore (docs/todo-fiasco.md). It is therefore in no
  # QEMU suite: `make check-native-seeds` expects its failure (test/integration/native_seeds_test.rb),
  # so the fixed lock fails that test until the case moves into a suite.
  module NativeLock
    MEMORY_MIB = 512
    SOURCES = [*NativeRoot::RUNTIME, *NativeRoot::VM, *NativeRoot::SERVICE, 'test/guest/native_lock/guest.c'].freeze
    CASES = %w[ceiling_over_base].freeze
    # Past the guest's own patience of 60 seconds, so a stall reports its stage.
    CASE_SECONDS = 120

    module_function

    def checkpoints
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB),
       { name: 'lock-service-up', pattern: /\Aerx: lock: service up/n, seconds: 30 }.freeze,
       *CASES.map { |name| case_point(name) },
       { name: 'lock-done', pattern: /\Aerx: lock: done/n, seconds: 30 }.freeze].freeze
    end

    def case_point(name)
      { name: "lock-#{name}", pattern: /\Aerx: lock: #{name} /n, seconds: CASE_SECONDS,
        verify: ->(text) { raise Error, "the lock case reports #{text.inspect}" unless text.match?(/ ok\r?\n\z/n) } }.freeze
    end

    class Run
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @platform = platform
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-lock')
      end

      # Boots the image under each accelerator at each CPU count; every thread of the
      # case runs on CPU 0, so one CPU is enough. A failed case raises.
      def call(accels:, cpus: [1], jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        built = image(fiasco)
        placement.each(accels: accels, cpus: cpus) do |accel, count, remote|
          report = Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: accel, cpus: count, remote: remote, image: built.single, memory_mib: MEMORY_MIB,
                                                              checkpoints: NativeLock.checkpoints, machine_end: true)
          ["#{accel}-#{count}cpu", { serial: report.fetch('serial_log'), seconds: report.fetch('elapsed_seconds') }.freeze]
        end
      end

      private

      def image(fiasco)
        root_task = NativeRoot.new(root: @root, source: @root, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                   fiasco: fiasco)
                              .build(name: 'lock-root', sources: SOURCES, directory: File.join(@build, 'root'),
                                     flags: ['-DERX_FIASCO_TEST_HOOKS'])
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, kernel: nil)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task)
      end
    end
  end
end
