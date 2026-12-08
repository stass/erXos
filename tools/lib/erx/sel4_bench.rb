# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require_relative 'bench_record'
require_relative 'bench_system'
require_relative 'error'
require_relative 'json_input'
require_relative 'l4re_bench'
require_relative 'line_escape'
require_relative 'qemu'
require_relative 'sel4_build'

module Erx
  # seL4 Microkit's guest (docs/design-bench.md, "seL4 Microkit's guest"): bench/sel4's
  # client and server as two Microkit protection domains over the SDK's prebuilt seL4,
  # built on the host (Sel4Build), booted as image.elf through the shared QEMU plan under
  # TCG at the hypervisor's level on one CPU. Nothing of seL4 runs on the host. The
  # client prints one line per timed loop; import reads them into one mean cell in cycles
  # per asked cell, as L4Re's importer (Ipcbench) does for ipcbench.
  module Sel4Bench
    SYSTEM = 'sel4-microkit'
    CALLS = 10_000
    # The longest line read; a longer line of the client's is unreadable.
    MAX_LINE = 128
    COUNTER_LIMIT = 2**64
    PREFIX = 'sel4bench: '.b.freeze
    RESULT = /\A(?<row>yield|ppcall)[ ](?<calls>\d{1,9})[ ]calls[ ](?<total>\d{1,20})[ ]cycles\z/n
    DONE = { name: 'sel4bench-done', pattern: /sel4bench: done/n, seconds: 300 }.freeze
    # The row of the client's that each nullcall operation is set beside.
    ROWS = { 'kernel' => 'yield', 'root-cross-space' => 'ppcall' }.freeze
    # What the guest cannot run, in each cell's reason (BenchRecord::REASON).
    SAME_SPACE = 'a Microkit protection domain is one thread, so no IPC stays in one space'
    ONE_CPU = 'the guest runs on one CPU'
    # The kernel is built for 2 GiB of RAM (the Microkit manual, "QEMU virt (AArch64)").
    MEMORY_MIB = 2048
    # The SDK's kernel for QEMU virt drives a GICv2 (CONFIG_ARM_GIC_V3_SUPPORT is off in its
    # benchmark configuration's gen_config.h), not the GICv3 erXos's boots use.
    GIC_VERSION = 2

    # One line of the client's: a :result (its row, calls and total) or an :unreadable
    # line, kept escaped for the refusal that names it.
    Line = Data.define(:kind, :row, :calls, :total, :text)

    # What the build left in directory: image.elf (QEMU's), loader.img (the raw image a
    # board's firmware loads) and record.json, which names the image and the tree's inputs
    # by their SHA-256.
    Build = Data.define(:directory) do
      def image = File.join(directory, 'image.elf')
      def loader = File.join(directory, 'loader.img')
      def record_path = File.join(directory, 'record.json')
      def built? = File.file?(image) && File.file?(record_path)

      def record
        value = JsonInput.parse(File.binread(record_path, (1 << 20) + 1), max_bytes: 1 << 20, label: record_path)
        raise Error, "#{record_path} is not a JSON object of printable ASCII" unless
          BenchRecord.plain_hash?(value) && L4ReBench.printable?(value)
        raise Error, "#{record_path} was not written for #{image}: run `tools/erx build sel4`" unless
          value['image_sha256'] == Digest::SHA256.file(image).hexdigest

        value
      end
    end

    module_function

    # The line of the client's that text is, or nil for a line of anything else (the loader's, QEMU's).
    def read_line(text)
      line = text.b.delete_suffix("\r")
      return nil unless line.start_with?(PREFIX)

      body = line.delete_prefix(PREFIX)
      return nil if body == 'done'

      result = RESULT.match(body) if line.bytesize <= MAX_LINE
      return Line.new(kind: :result, row: result[:row], calls: Integer(result[:calls], 10), total: Integer(result[:total], 10), text: nil) if result

      shown = LineEscape.escape(line.byteslice(0, MAX_LINE))
      shown = "#{shown}... (#{line.bytesize} bytes)" if line.bytesize > MAX_LINE
      Line.new(kind: :unreadable, row: nil, calls: nil, total: nil, text: shown)
    end

    # The cells of benchmark asked (BenchSuite::LandingCell values), each judged from lines,
    # and the refusal of each line the reader could not read.
    def import(lines, benchmark:, cells:)
      read = lines.filter_map { |text| read_line(text) }
      { cells: cells.map { |asked| judge(asked, benchmark: benchmark, lines: read) },
        refused: read.select { |line| line.kind == :unreadable }.map { |line| "sel4bench line #{line.text}" } }
    end

    # One asked cell: unsupported where the guest cannot run it; rejected when the client
    # printed an unreadable line, more than one result for its row, or a result that is
    # not CALLS calls with a positive 64-bit total; not run when no line reports it; else
    # measured, its mean the total over the calls, truncated.
    def judge(asked, benchmark:, lines:)
      row = ROWS[asked.operation] if benchmark == 'nullcall'
      return cell(asked, benchmark, 'unsupported', SAME_SPACE) if benchmark == 'nullcall' && asked.operation == 'root-same-space'
      return cell(asked, benchmark, 'not_run', "the guest has no row for #{asked.operation}") unless row
      return cell(asked, benchmark, 'unsupported', ONE_CPU) if asked.placement == 'other-cpu'

      results = lines.select { |line| line.kind == :result && line.row == row }
      if lines.any? { |line| line.kind == :unreadable }
        cell(asked, benchmark, 'rejected', 'the client printed a line it does not print')
      elsif results.size > 1
        cell(asked, benchmark, 'rejected', "the client printed more than one #{row} result")
      elsif results.empty?
        cell(asked, benchmark, 'not_run', "no line of the client reports #{row}")
      elsif results.first.calls != CALLS || !results.first.total.between?(1, COUNTER_LIMIT - 1)
        cell(asked, benchmark, 'rejected', "the #{row} result is not #{CALLS} calls and a positive total")
      else
        total = results.first.total
        cell(asked, benchmark, 'measured', nil, { 'count' => CALLS, 'total' => total, 'mean' => total / CALLS })
      end
    end

    def cell(asked, benchmark, status, reason, detail = {})
      BenchRecord::Cell.new(
        benchmark: benchmark, operation: asked.operation, form: 'mean', profile: nil, counts: nil,
        status: status, reason: reason, detail: detail,
        conditions: BenchRecord::Conditions.new(load: asked.load, placement: asked.placement,
                                                parameters: asked.parameters, clock: 'cycles', batch: 1)
      )
    end
    private_class_method :judge, :cell

    # seL4 Microkit's guest for the native boot (BenchSystem): one boot of image.elf on one
    # CPU under TCG, with no command line and no host link. Its cells are means in cycles,
    # so its record has no clock group.
    class Guest
      def initialize(root:, qemu:, platform:)
        @root = File.expand_path(root)
        @build = Build.new(directory: File.join(@root, Sel4Build.board('virt').output))
        @qemu = qemu
        @platform = platform
      end

      def system = SYSTEM
      def boot = 'native'
      # HVF boots neither the SDK's loader nor its kernel (docs/design-bench.md).
      def accelerators = %w[tcg]
      def forms(_cpus) = [1]

      def refusal
        return nil if @build.built?

        "#{SYSTEM}'s guest needs #{@build.image} and its record: run `tools/erx build sel4`"
      end

      def call(benchmark, cells:, cpus:, accel:)
        raise Error, "#{SYSTEM} boots on one CPU, not #{cpus}" unless cpus == 1

        subject = @build.record
        raise Error, "#{@build.record_path} was built from other inputs than #{Sel4Build::SOURCE} holds: run `tools/erx build sel4`" unless
          subject['inputs_sha256'] == Sel4Build.inputs_sha256(@root)

        report = @qemu.run(platform: @platform, accel: accel, cpus: 1, image: @build.image, memory_mib: MEMORY_MIB,
                           checkpoints: [DONE], hostlink: QemuPlan::NO_HOSTLINK, virtualization: true, gic_version: GIC_VERSION,
                           directory: File.join(@root, 'build/qemu', "sel4-bench-#{accel}-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}"))
        # The image QEMU booted is the one the record names, even if it was rebuilt meanwhile.
        raise Error, "#{@build.image} changed during its boot; its record does not describe the boot" unless
          report.fetch('image_sha256') == subject.fetch('image_sha256')

        serial = report.fetch('serial_log')
        answer = Sel4Bench.import(File.binread(serial).split(/\r?\n/n), benchmark: benchmark.name, cells: cells)
        BenchSystem::Booted.new(
          clock: nil, cells: answer.fetch(:cells), refused: answer.fetch(:refused),
          environment: { 'memory_mib' => MEMORY_MIB, 'machine' => 'virt', 'virtualization' => true, 'gic_version' => GIC_VERSION,
                         'qemu' => report['qemu_version'] }.compact,
          subject: subject, logs: [{ serial: BenchRecord.boot_log(serial) }], reused_from: report['reused_from'],
          # The client and server pin nothing; the kernel runs on one CPU.
          pinned: false
        )
      end
    end
  end
end
