# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'

require_relative 'abi'
require_relative 'backend_core'
require_relative 'boot_image'
require_relative 'elf_plan'
require_relative 'error'
require_relative 'fiasco'
require_relative 'native_root'
require_relative 'pack_tools'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'runner'

module Erx
  # Memory objects mapped between the root and two tasks on native Fiasco, and fault
  # gates that take the tasks' records: the root
  # test/guest/native_space/guest.c and the tasks' program.c beside it. Each case says
  # one line, and the transcript must show each passed, in order.
  module NativeSpace
    MEMORY_MIB = 512
    PROGRAM_PATH = 'boot/native-space'
    # The same program as an image entry, whose read-only segments every task shares.
    IMAGE_PATH = 'boot/native-space-image'
    # The same program again with MARKER after its bytes, which the image's build then
    # changes in the packed archive, so the entry's file no longer matches its hash and
    # every map of it is refused (test/guest/native_space/guest.c, program_verdict).
    CORRUPT_PATH = 'boot/native-space-corrupt'
    MARKER = 'erx native-space corrupted entry'.b.freeze
    ROOT_SOURCES = [*NativeRoot::RUNTIME, *NativeRoot::VM, *NativeRoot::SERVICE, *NativeRoot::LAUNCH,
                    BackendCore::REFUSED, 'test/guest/native_space/guest.c'].freeze
    PROGRAM_SOURCES = [*NativeRoot::TASK, 'test/guest/native_space/program.c'].freeze
    CASES = %w[program_found writer_released between_tasks bounds revoke slice_revoke gate_refusals gate_queue windows_root gate_root_close gate_notice gate_empty
               gate_held gate_deadline gate_ends created space_refusals released stop_steps first_thread first_thread_entry budget_calls budget_destroy dispatcher_bound groups thread_binds passing time clock
               rights_shrink carve budget_held doorbells made gate_calls typed_items slices copy code_objects supply_bounds child_objects call_rights
               child_offset image_shared program_shared program_verdict].freeze
    # The image's domains/sample/ release, as test/guest/native_space/modes.h describes it.
    RELEASE_FILES = { 'domains/sample/alpha' => "alpha file\n",
                      "domains/sample/#{'long-name/' * 60}end" => "long file\n" }.freeze
    # The test hooks the cases read: the slot pool's free pairs (service.h).
    HOOKS = ['-DERX_FIASCO_TEST_HOOKS'].freeze
    # The service plans a task's program with no memory bound (service_task.c), so data_bytes does too.
    UNBOUNDED = (1 << 64) - 1
    CASE_LINE = /\Aerx: space: (?<name>[a-z_]+) (?<result>ok|FAILED)/n

    module_function

    def checkpoints
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB),
       *CASES.map { |name| case_point(name, seconds: name == 'program_found' ? 180 : 60) },
       { name: 'space-done', pattern: /\Aerx: space: done/n, seconds: 30 }.freeze].freeze
    end

    def case_point(name, seconds:)
      { name: "space-#{name}", pattern: /\Aerx: space: #{name} /n, seconds: seconds,
        verify: ->(text) { raise Error, "the space case reports #{text.inspect}" unless case_passed?(text, name) } }.freeze
    end

    def case_passed?(text, name)
      match = CASE_LINE.match(text)
      !match.nil? && match[:name] == name && match[:result] == 'ok'
    end

    # Builds the image and boots it at each accelerator and CPU count.
    class Run
      # source is the tree the C comes from, which a test may seed with a fault.
      def initialize(root:, source: root, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @source = File.expand_path(source)
        @platform = platform
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-space')
      end

      def call(accels:, cpus: [1, 4], jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        built = image(fiasco)
        placement.each(accels: accels, cpus: cpus) do |accel, count, remote|
          report = Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: accel, cpus: count, remote: remote, image: built.single, memory_mib: MEMORY_MIB,
                                                              checkpoints: NativeSpace.checkpoints, machine_end: true)
          ["#{accel}-#{count}cpu", { serial: File.expand_path(report.fetch('serial_log'), @root),
                                     seconds: report.fetch('elapsed_seconds') }.freeze]
        end
      end

      private

      def image(fiasco)
        native = NativeRoot.new(root: @root, source: @source, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                fiasco: fiasco)
        program = native.build_task(name: 'native-space', sources: PROGRAM_SOURCES, directory: File.join(@build, 'program'), flags: HOOKS)
        root_task = native.build(name: 'space-root', sources: ROOT_SOURCES, directory: File.join(@build, 'root'),
                                 flags: [*HOOKS, "-DERX_PROGRAM_DATA_BYTES=UINT64_C(#{data_bytes(program)})"])
        built = BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker)
                         .build(directory: File.join(@build, 'image'), stand_in_root: root_task,
                                programs: { PROGRAM_PATH => program, CORRUPT_PATH => marked(program) },
                                files: release_files(File.join(@build, 'release')), images: { IMAGE_PATH => program })
        built.tap { corrupt(built.single) }
      end

      # The file bytes of program's writable segments, as erx_elf_plan's host build
      # (Erx::ElfPlanner) plans them: what a map of its program or image entry copies
      # (test/guest/native_space/guest.c, image_shared and program_shared). The root
      # takes the figure from its build, as only listed callers read executable headers.
      def data_bytes(program)
        helper = PackTools.build(root: @root, owner_root: @root, directory: File.join(@build, 'tools'), runner: @runner,
                                 compiler: @compiler, tools: ['planner']).fetch('planner')
        codec = ABI::Codec.new(ABI::Generator.plan(root: @root).schema)
        writable = codec.member('prot', 'rw')
        ElfPlanner.new(helper: helper, runner: @runner, codec: codec).call(program, budget: UNBOUNDED)
                  .fetch('loads').select { |load| load.fetch('prot') == writable }.sum { |load| load.fetch('file_size') }
      end

      # A copy of program with MARKER after its last byte, past every segment.
      def marked(program)
        File.join(@build, 'program', 'native-space-marked').tap do |copy|
          File.binwrite(copy, File.binread(program) + MARKER)
        end
      end

      # Changes MARKER's first byte where the archive holds it, once, in the image QEMU boots.
      def corrupt(image)
        bytes = File.binread(image)
        at = bytes.index(MARKER)
        raise Error, "#{image} holds the corrupt entry's marker #{at ? 'more than once' : 'nowhere'}" if at.nil? || bytes.index(MARKER, at + 1)

        bytes.setbyte(at, bytes.getbyte(at) ^ 0xff)
        File.binwrite(image, bytes)
      end

      # Writes each file of RELEASE_FILES under directory, by its index in the table.
      def release_files(directory)
        FileUtils.mkdir_p(directory)
        RELEASE_FILES.each_with_index.to_h do |(archive_path, bytes), index|
          file = File.join(directory, index.to_s)
          File.binwrite(file, bytes)
          [archive_path, file]
        end
      end
    end
  end
end
