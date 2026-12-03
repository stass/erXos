# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require 'zlib'
require_relative 'bounded_file'
require_relative 'debug_walkers'
require_relative 'error'
require_relative 'fiasco'
require_relative 'output_directory'

module Erx
  # The debug bundle (docs/design-debugger.md, "The bundle"): what the build
  # knows about one build of the system, written by the image build into the
  # build tree under the boot image's build identifier, so the host's debugger
  # takes the identifier a crash record carries and finds the bundle of that
  # build and of no other. A bundle is the directory build/debug/BUILD_ID,
  # holding the kernel's image with its debug information as kernel.debug and
  # the kernel's walkers resolved over it as walkers.txt (DebugWalkers), the
  # bundle's one type file.
  # That image is the one linked with the packed kernel: both are copied
  # together when the build takes the kernel to pack (take), which refuses a
  # pair whose kernel's .gnu_debuglink, the CRC-32 the link writes of its debug
  # image, is not that image's.
  module DebugBundle
    DIRECTORY = 'build/debug'
    KERNEL = 'kernel.debug'
    # A build identifier as Built#build_id and the debugger print it.
    BUILD_ID = /\A\h{16}\z/
    # A .gnu_debuglink section: a file name, its padding and a CRC.
    DEBUGLINK_BYTES_MAX = 4096

    module_function

    # The bundle directory of build_id in the tree at root.
    def directory(root:, build_id:)
      raise Error, "build identifier #{build_id.inspect} is not 16 hexadecimal digits" unless BUILD_ID.match?(build_id)

      File.join(File.expand_path(root), DIRECTORY, build_id.downcase)
    end

    # A kernel and the image with debug information it was linked with, as the
    # build took them for its pack; only take makes one.
    Taken = Data.define(:kernel, :debug, :walkers)
    private_constant :Taken

    # Copies kernel and its image with debug information (Fiasco.debug_image) into
    # directory, made afresh under root: the kernel the build packs and the image its
    # bundle holds. Refuses, before anything is packed, a pair whose kernel's
    # .gnu_debuglink, read with the toolchain's llvm-objcopy as a subprocess of
    # runner, does not hold the CRC-32 of that image. The walker file at walkers
    # is resolved over that image beside it, or refused at its line.
    def take(root:, kernel:, directory:, toolchain:, runner:, walkers: File.join(root, DebugWalkers::SOURCE))
      debug = Fiasco.debug_image(kernel)
      raise Error, "#{debug}: the kernel's image with debug information is not built" unless File.file?(debug)

      OutputDirectory.fresh(root: root, path: directory)
      taken = Taken.new(kernel: File.join(directory, File.basename(kernel)), debug: File.join(directory, KERNEL),
                        walkers: File.join(directory, DebugWalkers::RESOLVED))
      FileUtils.cp(kernel, taken.kernel)
      FileUtils.cp(debug, taken.debug)
      linked = debuglink_crc(taken.kernel, toolchain: toolchain, runner: runner)
      copied = Zlib.crc32(File.binread(taken.debug))
      if linked == copied
        DebugWalkers.write(root: root, source: walkers, debug: taken.debug, output: taken.walkers, toolchain: toolchain, runner: runner)
        return taken
      end

      raise Error, format('%<kernel>s was linked with a debug image of CRC-32 0x%<linked>08x, not %<debug>s (0x%<copied>08x): ' \
                          'its debug bundle would name addresses wrongly', kernel: kernel, linked: linked, debug: debug, copied: copied)
    end

    # Writes the bundle of the boot image whose build identifier is build_id from
    # taken. The bundle appears whole or not at all, and replaces one an earlier
    # build of the same identifier wrote; when two builds of it write at once,
    # either one's stands, since the same identifier is the same image.
    def write(root:, build_id:, taken:)
      final = directory(root: root, build_id: build_id)
      staging = "#{final}.#{Process.pid}.new"
      OutputDirectory.fresh(root: root, path: staging)
      FileUtils.cp(taken.debug, File.join(staging, KERNEL))
      FileUtils.cp(taken.walkers, File.join(staging, DebugWalkers::RESOLVED))
      FileUtils.rm_rf(final)
      begin
        File.rename(staging, final)
      rescue Errno::EEXIST, Errno::ENOTEMPTY
        FileUtils.rm_rf(staging)
      end
      final
    end

    # The kernel's image with debug information of build_id's bundle in the tree at
    # root; raises naming why there is none.
    def kernel(root:, build_id:)
      unless present?(root: root, build_id: build_id)
        raise Error, "build #{build_id} has no debug bundle in #{File.join(File.expand_path(root), DIRECTORY)}"
      end

      File.join(directory(root: root, build_id: build_id), KERNEL)
    end

    # Whether the tree at root holds build_id's bundle.
    def present?(root:, build_id:) = File.file?(File.join(directory(root: root, build_id: build_id), KERNEL))

    # The CRC-32 an ELF image's .gnu_debuglink section holds: the debug image's
    # name and its NUL, padded to four bytes, then the CRC, little-endian as the
    # kernel's ELF class is.
    def debuglink_crc(image, toolchain:, runner:)
      Dir.mktmpdir('erx-debuglink-') do |scratch|
        section = File.join(scratch, 'debuglink')
        runner.run([toolchain.program('objcopy'), "--dump-section=.gnu_debuglink=#{section}", image, File.join(scratch, 'copy')],
                   name: 'debug-bundle-debuglink', deadline: 60)
        bytes = BoundedFile.read(section, maximum: DEBUGLINK_BYTES_MAX)
        named = bytes.index("\0")
        padded = named && ((named + 4) & ~3)
        raise Error, "#{image}: its .gnu_debuglink is not a name, padding and a CRC-32" unless padded && bytes.bytesize == padded + 4

        bytes.byteslice(padded, 4).unpack1('V')
      end
    end
    private_class_method :debuglink_crc
  end
end
