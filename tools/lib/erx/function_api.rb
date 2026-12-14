# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'backend_core'
require_relative 'boot_image'
require_relative 'error'
require_relative 'hosted_sources'
require_relative 'fiasco'
require_relative 'native_root'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'runner'

module Erx
  # The function-API set that both backends pass (docs/design-fiasco.md, "The call
  # table"): test/guest/function_api compiled hosted, which test/host/hosted_function_api_test.rb
  # runs under each sanitizer, and for native Fiasco's root task, which Run boots here.
  module FunctionApi
    MEMORY_MIB = 512
    PREFIX = 'erx: function-api: '
    GUEST = HostedSources::GUEST
    # The harness of each backend: native Fiasco's root task and the hosted process.
    NATIVE = "#{GUEST}/guest.c"
    HOSTED = "#{GUEST}/hosted.c"
    # function_api_run (cases.c) runs shared_cases, then the device and the extra array its
    # harness hands it, then last_cases. case_names reads the two from the harness's call and
    # every array from its definition, so the C is the lists' one copy and a case added there
    # is awaited here and judged.
    RUN_CALL = /^\tfunction_api_run\((?<extra>\w+), \w+, (?<device>\w+),/
    # An array's lines as the case files write them: one `{ "name", function },` a line,
    # with comment lines between.
    ENTRY = /\A\t\{ "(?<case>[a-z0-9_]+)", \w+ \},\z/
    COMMENT = %r{\A\t/\*.*\*/\z}
    HOSTED_SOURCES = HostedSources::ALL
    NATIVE_SOURCES = [*NativeRoot::RUNTIME, *NativeRoot::VM, *NativeRoot::SERVICE, BackendCore::REFUSED,
                      'liberx/backend/fiasco/api_names.c', 'build/gen/liberx/generated/abi_reader.c', "#{GUEST}/cases.c", "#{GUEST}/guest.c", "#{GUEST}/irq_cases.c", "#{GUEST}/irq_fiasco_cases.c", "#{GUEST}/device_cases.c",
                      "#{GUEST}/handle_cases.c", "#{GUEST}/row_cases.c"].freeze
    # Each case's patience in the guest is 60 seconds: a stall fails its own line.
    CASE_SECONDS = 90
    # The join loop's deletions each wait for a grace period, which across CPUs under TCG takes far longer.
    LONG_CASES = { 'join_loop' => 300 }.freeze

    module_function

    # The names of the cases harness runs, in order, read from source's tree.
    def case_names(source, harness)
      files = Dir.glob(File.join(source, GUEST, '*.c')).sort.to_h { |path| [path.delete_prefix("#{source}/"), File.read(path)] }
      call = RUN_CALL.match(files.fetch(harness)) or raise Error, "#{harness}: no call of function_api_run"
      %w[shared_cases].push(call[:device], call[:extra], 'last_cases').flat_map { |array| array_names(files, array) }
    end

    # An array's names: the one file that defines it, then one `{ "name", function },` a
    # line, with comment lines between.
    def array_names(files, array)
      defined = files.filter_map do |file, text|
        body = text[/^(?:static )?const function_api_case_t #{array}\[\] = \{\n(.*?)^\};$/m, 1]
        [file, body] if body
      end
      raise Error, "#{GUEST}: #{defined.size} definitions of the case array #{array}" unless defined.size == 1

      file, body = defined.first
      body.lines(chomp: true).reject { |line| COMMENT.match?(line) }.map do |line|
        ENTRY.match(line)&.[](:case) or raise Error, "#{file}: #{array}: #{line.inspect} is no case entry"
      end
    end

    def hosted_lines(source)
      [*case_names(source, HOSTED).map { |name| "#{PREFIX}#{name} ok" }, "#{PREFIX}done"]
    end

    def checkpoints(source)
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB),
       { name: 'entropy-quality', pattern: /\Aerx: entropy: quality: low, from the counter alone/n, seconds: 30 }.freeze,
       { name: 'function-api-up', pattern: /\A#{Regexp.escape(PREFIX)}service up/n, seconds: 30 }.freeze,
       *case_names(source, NATIVE).map do |name|
         # A case line names its result, so a failed case fails here, naming the case.
         { name: "function-api-#{name}", pattern: /\A#{Regexp.escape(PREFIX)}#{name} (?<result>ok|FAILED)/n,
           seconds: LONG_CASES.fetch(name, CASE_SECONDS),
           verify: lambda do |text|
             result = /\A#{Regexp.escape(PREFIX)}#{name} (?<result>ok|FAILED)/n.match(text)[:result]
             raise Error, "the function-API case reports #{text.strip.inspect}" unless result == 'ok'
           end }.freeze
       end,
       { name: 'function-api-done', pattern: /\A#{Regexp.escape(PREFIX)}done/n, seconds: 30 }.freeze].freeze
    end

    class Run
      def initialize(root:, source: root, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @platform = platform
        @source = File.expand_path(source)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/function-api')
      end

      # Boots the image under each accelerator at each CPU count, with the kernel
      # as last built unless asked to rebuild. Any disagreement raises.
      def call(accels:, cpus: [1, 4], jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        built = image(fiasco)
        placement.each(accels: accels, cpus: cpus) do |accel, count, remote|
          report = Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: accel, cpus: count, remote: remote, image: built.single, memory_mib: MEMORY_MIB,
                                                              checkpoints: FunctionApi.checkpoints(@source), machine_end: true)
          ["#{accel}-#{count}cpu", { serial: report.fetch('serial_log'), seconds: report.fetch('elapsed_seconds') }.freeze]
        end
      end

      private

      def image(fiasco)
        root_task = NativeRoot.new(root: @root, source: @source, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                   fiasco: fiasco)
                              .build(name: 'function-api-root', sources: NATIVE_SOURCES, directory: File.join(@build, 'root'),
                                     flags: ['-DERX_FIASCO_TEST_HOOKS'])
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task)
      end
    end
  end
end
