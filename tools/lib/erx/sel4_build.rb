# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require_relative 'bounded_file'
require_relative 'error'
require_relative 'sel4_fetch'

module Erx
  # `tools/erx build sel4` (docs/design-bench.md, "seL4 Microkit's guest"): the guest's
  # two protection domains, bench/sel4's client and server, compiled on the host with
  # ERX_CLANG and ERX_LLD against the pinned Microkit SDK's libmicrokit for its board and
  # benchmark configuration, then packed with the SDK's own `microkit` tool, a native
  # binary of the hash-pinned archive that the fetch unpacked and checked, into the loader image. QEMU's -kernel takes an
  # ELF at the address the image is linked for, so ld.lld wraps the raw image as one,
  # unchanged. Output: image.elf, the raw loader.img and record.json in build/sel4-virt.
  module Sel4Build
    SOURCE = 'bench/sel4'
    # What the build reads from the tree: the record keeps each file's SHA-256, and a boot
    # refuses an image whose record names other bytes than the tree holds now.
    INPUTS = %w[client.c server.c virt.system].freeze
    PROGRAMS = %w[client server].freeze
    CONFIG = 'benchmark'
    # The SDK's board, and where its loader is linked (QEMU virt, at the hypervisor's
    # level; the Microkit manual's section "QEMU virt (AArch64)" loads it there).
    BOARD = 'qemu_virt_aarch64'
    LOAD_ADDRESS = 0x7000_0000
    OUTPUT = 'build/sel4-virt'
    CFLAGS = %w[-target aarch64-none-elf -nostdlib -ffreestanding -O2 -Wall -Werror -mstrict-align].freeze
    DEADLINE_SECONDS = 300

    module_function

    # The SHA-256 of each input as the tree holds it now.
    def inputs_sha256(root) = INPUTS.to_h { |name| [name, Digest::SHA256.file(File.join(root, SOURCE, name)).hexdigest] }

    # Builds the image under root; answers the output directory.
    # compiler and linker are absolute paths (tools/erx's host_environment).
    def build(root:, runner:, compiler:, linker:)

      dependencies = Sel4Fetch.lock(root: root, runner: runner)
      pin = dependencies.sources.find { |source| source.fetch('id') == Sel4Fetch::SDK }
      sdk = dependencies.fetched_tree(Sel4Fetch::SDK)
      out = File.join(root, OUTPUT)
      FileUtils.rm_rf(out)
      FileUtils.mkdir_p(out)
      board = File.join(sdk, 'board', BOARD, CONFIG)
      PROGRAMS.each { |program| compile(program, root: root, runner: runner, board: board, out: out, compiler: compiler, linker: linker) }
      run(runner, 'sel4-microkit', [File.join(sdk, 'bin', 'microkit'), File.join(root, SOURCE, 'virt.system'), '--search-path', out,
                                    '--board', BOARD, '--config', CONFIG, '-o', File.join(out, 'loader.img'), '-r', File.join(out, 'report.txt')])
      run(runner, 'sel4-wrap', [linker, '-m', 'aarch64elf', '-b', 'binary', 'loader.img', "--section-start=.data=0x#{LOAD_ADDRESS.to_s(16)}",
                                '-e', "0x#{LOAD_ADDRESS.to_s(16)}", '-o', 'image.elf'], chdir: out)
      record = { 'system' => 'sel4-microkit', 'board' => BOARD, 'config' => CONFIG,
                 'microkit_sdk' => pin.slice('version', 'url', 'sha256'), 'cflags' => CFLAGS, 'load_address' => LOAD_ADDRESS,
                 'inputs_sha256' => inputs_sha256(root), 'compiler' => version(runner, compiler),
                 'loader_sha256' => Digest::SHA256.file(File.join(out, 'loader.img')).hexdigest,
                 'image_sha256' => Digest::SHA256.file(File.join(out, 'image.elf')).hexdigest }
      File.write(File.join(out, 'record.json'), "#{JSON.pretty_generate(record)}\n")
      out
    end

    def compile(program, root:, runner:, board:, out:, compiler:, linker:)
      object = File.join(out, "#{program}.o")
      run(runner, "sel4-cc-#{program}", [compiler, *CFLAGS, '-I', File.join(board, 'include'), '-c',
                                         File.join(root, SOURCE, "#{program}.c"), '-o', object])
      run(runner, "sel4-ld-#{program}", [linker, '-L', File.join(board, 'lib'), object, '-lmicrokit', '-Tmicrokit.ld',
                                         '-o', File.join(out, "#{program}.elf")])
    end

    def version(runner, compiler)
      log = runner.run([compiler, '--version'], name: 'sel4-cc-version', deadline: 30).fetch('log')
      BoundedFile.read(log, maximum: 4096).lines.first.to_s.strip
    end

    def run(runner, name, argv, chdir: Dir.pwd) = runner.run(argv, name: name, deadline: DEADLINE_SECONDS, chdir: chdir)
    private_class_method :compile, :version, :run
  end
end
