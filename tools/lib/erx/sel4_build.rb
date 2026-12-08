# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require_relative 'bounded_file'
require_relative 'error'
require_relative 'generated'
require_relative 'sel4_fetch'

module Erx
  # `tools/erx build sel4` (docs/design-bench.md, "seL4 Microkit's guest"): the guest's
  # two protection domains, bench/sel4's client and server, compiled on the host with
  # ERX_CLANG and ERX_LLD against the pinned Microkit SDK's libmicrokit for its board and
  # benchmark configuration, then packed with the SDK's own `microkit` tool, a native
  # binary of the hash-pinned archive that the fetch unpacked and checked, into the loader
  # image, for one board (BOARDS). The client reaches its registers through the hardware
  # generator's accessors (build/gen/include). QEMU's -kernel takes an ELF at the address
  # the image is linked for, so ld.lld wraps the raw image as one, unchanged; the Raspberry
  # Pi 4's firmware loads the raw image itself. Output: the raw loader.img, image.elf, and
  # record.json in the board's directory.
  module Sel4Build
    SOURCE = 'bench/sel4'
    # What the build reads from the tree: the record keeps each file's SHA-256, and a boot
    # refuses an image whose record names other bytes than the tree holds now.
    INPUTS = %w[client.c server.c virt.system rpi4b.system].freeze
    PROGRAMS = %w[client server].freeze
    CONFIG = 'benchmark'
    # A board the guest is built for: erXos's platform name, the SDK's board, the system
    # file, where the SDK's loader.elf for that board is linked (its entry point, which
    # llvm-readelf shows), and the output directory. The SDK's Raspberry Pi 4 board is
    # its 1 GiB one, the only one it carries; the kernel uses that first GiB.
    Board = Data.define(:platform, :sdk_board, :system, :load_address, :output)
    BOARDS = [
      Board.new(platform: 'virt', sdk_board: 'qemu_virt_aarch64', system: 'virt.system', load_address: 0x7000_0000,
                output: 'build/sel4-virt'),
      Board.new(platform: 'raspi4b', sdk_board: 'rpi4b_1gb', system: 'rpi4b.system', load_address: 0x1000_0000,
                output: 'build/sel4-raspi4b')
    ].to_h { |board| [board.platform, board] }.freeze
    CFLAGS = %w[-target aarch64-none-elf -nostdlib -ffreestanding -O2 -Wall -Werror -mstrict-align].freeze
    DEADLINE_SECONDS = 300

    module_function

    # The SHA-256 of each input as the tree holds it now.
    def inputs_sha256(root) = INPUTS.to_h { |name| [name, Digest::SHA256.file(File.join(root, SOURCE, name)).hexdigest] }

    # The board erXos's platform name names, or a refusal.
    def board(platform)
      BOARDS.fetch(platform) { raise Error, "seL4 Microkit's guest is built for #{BOARDS.keys.join(' and ')}, not #{platform}" }
    end

    # Builds the image for the board of platform under root; answers the output directory.
    # compiler and linker are absolute paths (tools/erx's host_environment).
    def build(root:, runner:, compiler:, linker:, platform: 'virt')
      target = board(platform)
      dependencies = Sel4Fetch.lock(root: root, runner: runner)
      pin = dependencies.sources.find { |source| source.fetch('id') == Sel4Fetch::SDK }
      sdk = dependencies.fetched_tree(Sel4Fetch::SDK)
      out = File.join(root, target.output)
      FileUtils.rm_rf(out)
      FileUtils.mkdir_p(out)
      board = File.join(sdk, 'board', target.sdk_board, CONFIG)
      Generated.ensure(root: root) do |generated|
        include = File.join(generated.output, 'include')
        PROGRAMS.each do |program|
          compile(program, root: root, runner: runner, board: board, include: include, out: out, compiler: compiler, linker: linker)
        end
      end
      run(runner, 'sel4-microkit', [File.join(sdk, 'bin', 'microkit'), File.join(root, SOURCE, target.system), '--search-path', out,
                                    '--board', target.sdk_board, '--config', CONFIG, '-o', File.join(out, 'loader.img'),
                                    '-r', File.join(out, 'report.txt')])
      address = "0x#{target.load_address.to_s(16)}"
      run(runner, 'sel4-wrap', [linker, '-m', 'aarch64elf', '-b', 'binary', 'loader.img', "--section-start=.data=#{address}",
                                '-e', address, '-o', 'image.elf'], chdir: out)
      record = { 'system' => 'sel4-microkit', 'platform' => target.platform, 'board' => target.sdk_board, 'config' => CONFIG,
                 'microkit_sdk' => pin.slice('version', 'url', 'sha256'), 'cflags' => CFLAGS, 'load_address' => target.load_address,
                 'inputs_sha256' => inputs_sha256(root), 'compiler' => version(runner, compiler),
                 'loader_sha256' => Digest::SHA256.file(File.join(out, 'loader.img')).hexdigest,
                 'image_sha256' => Digest::SHA256.file(File.join(out, 'image.elf')).hexdigest }
      File.write(File.join(out, 'record.json'), "#{JSON.pretty_generate(record)}\n")
      out
    end

    def compile(program, root:, runner:, board:, include:, out:, compiler:, linker:)
      object = File.join(out, "#{program}.o")
      run(runner, "sel4-cc-#{program}", [compiler, *CFLAGS, '-I', File.join(board, 'include'), '-I', include, '-c',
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
