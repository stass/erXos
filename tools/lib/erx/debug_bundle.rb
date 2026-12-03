# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'error'
require_relative 'output_directory'

module Erx
  # The debug bundle (docs/design-debugger.md, "The bundle"): what the build
  # knows about one build of the system, written by the image build into the
  # build tree under the boot image's build identifier, so the host's debugger
  # takes the identifier a crash record carries and finds the bundle of that
  # build and of no other. A bundle is the directory build/debug/BUILD_ID,
  # holding the kernel's image with its debug information as kernel.debug.
  module DebugBundle
    DIRECTORY = 'build/debug'
    KERNEL = 'kernel.debug'
    # A build identifier as Built#build_id and the debugger print it.
    BUILD_ID = /\A\h{16}\z/

    module_function

    # The bundle directory of build_id in the tree at root.
    def directory(root:, build_id:)
      raise Error, "build identifier #{build_id.inspect} is not 16 hexadecimal digits" unless BUILD_ID.match?(build_id)

      File.join(File.expand_path(root), DIRECTORY, build_id.downcase)
    end

    # Writes the bundle of the boot image whose build identifier is build_id:
    # kernel_debug, the packed kernel's image with its debug information. The
    # bundle appears whole or not at all, and replaces one an earlier build of
    # the same identifier wrote; when two builds of it write at once, either
    # one's stands, since the same identifier is the same image.
    def write(root:, build_id:, kernel_debug:)
      raise Error, "#{kernel_debug}: the kernel's image with debug information is not built" unless File.file?(kernel_debug)

      final = directory(root: root, build_id: build_id)
      staging = "#{final}.#{Process.pid}.new"
      OutputDirectory.fresh(root: root, path: staging)
      FileUtils.cp(kernel_debug, File.join(staging, KERNEL))
      FileUtils.rm_rf(final)
      begin
        File.rename(staging, final)
      rescue Errno::EEXIST, Errno::ENOTEMPTY
        FileUtils.rm_rf(staging)
      end
      final
    end

    # The kernel's image with debug information of build_id's bundle under
    # bundles; raises naming why there is none.
    def kernel(bundles:, build_id:)
      path = File.join(bundles, build_id, KERNEL)
      raise Error, "build #{build_id} has no debug bundle in #{bundles}" unless File.file?(path)

      path
    end
  end
end
