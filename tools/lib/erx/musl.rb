# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'open3'
require_relative 'build_memo'
require_relative 'error'
require_relative 'generated'
require_relative 'abi_emit_musl'

module Erx
  # erXos's musl, built out of its tree by its own Makefile for the erxos arch.
  # The arch's seam calls liberx's fiasco backend, whose objects the program links.
  class Musl
    ARCH = 'erxos'
    # musl's license notice, beside its source.
    NOTICE = 'musl/COPYRIGHT'
    CPU = 'aarch64'
    # What musl's configure would choose for this compiler, and the target a root task links for.
    CFLAGS = %w[--target=aarch64-none-elf -Os -pipe -fomit-frame-pointer -fno-unwind-tables
                -fno-asynchronous-unwind-tables -ffunction-sections -fdata-sections -frounding-math
                -fno-stack-protector -mno-outline-atomics -Wa,--noexecstack].freeze
    # What names a sysroot's header tree (merge_headers), before its digest.
    HEADERS_PREFIX = 'include-'
    # What the first tier leaves out, so that a program calling it fails to link
    # (docs/design-programs.md, "The POSIX-lite personality"); musl/ORIGIN.md lists the
    # sources removed for it.
    FIRST_TIER_ABSENT = %w[_Fork execl execle execlp execv execve execvp execvpe fexecve fork vfork].freeze
    # Where merge_headers copies a tree before naming it, outside HEADERS_PREFIX's names.
    HEADERS_STAGING = 'include.new'

    # The CPU's sources under source that trap to a kernel with no replacement under
    # the arch: a build holding one would reach the kernel past liberx.
    def self.unreplaced_traps(source)
      Dir[File.join(source, 'src/*', CPU, '*')].sort.select do |path|
        stem = File.basename(path, '.*')
        File.binread(path).match?(/\bsvc\b/n) && Dir[File.join(File.dirname(path), '..', ARCH, "#{stem}.*")].empty?
      end
    end

    # source is the tree musl's sources come from, which a test may seed with a fault
    # (Erx::NativeSeeds); the rest of the build comes from root.
    def initialize(root:, runner:, compiler:, source: root)
      raise Error, 'set ERX_CLANG to the installed LLVM clang' if compiler.to_s.empty?

      @root = File.expand_path(root)
      @source = File.expand_path(source)
      @runner = runner
      @compiler = compiler
    end

    # Builds lib/libc.a under directory and returns its path. Make decides what is stale.
    def build(directory:, jobs: 4)
      traps = Musl.unreplaced_traps(source)
      raise Error, "musl sources trap past liberx: #{traps.join(', ')}" unless traps.empty?

      make('lib/libc.a', directory: directory, jobs: jobs, name: 'musl-build', deadline: 900)
      File.join(directory, 'lib/libc.a')
    end

    # Writes under directory only the headers musl's build generates (its headers
    # target), which include_directories searches first: for a compile against musl's
    # headers that links no libc.a. Returns directory.
    def generate_headers(directory:)
      make('headers', directory: directory, jobs: 1, name: 'musl-headers', deadline: 60)
      directory
    end

    # In search order, for a program compiled with -nostdinc against this musl. The
    # headers generated from the ABI files come last, as arch/erxos/arch.mak searches
    # them when musl builds itself.
    def include_directories(directory:)
      [File.join(directory, 'obj/include'), File.join(source, 'arch', ARCH), File.join(source, 'arch', CPU),
       File.join(source, 'arch/generic'), File.join(source, 'include'),
       File.join(@root, Generated::OUTPUT, ABI::MuslEmitter::INCLUDE)]
    end

    # The headers of include_directories as one tree in sysroot, for a build that looks
    # for headers under one directory (OTP's configure, OpenSSL's target, libc++, LVGL):
    # the first directory searched wins, so it is copied last. make's dependency files
    # leave out system headers, so the tree is named by its content, include-<digest>:
    # a step keyed on the include path it compiles with follows a changed header through
    # the path. An existing tree of that name is kept, times included, only while its
    # content still matches the name, so a tree left half removed is never trusted.
    # Every other header tree of sysroot is removed, so Musl.headers finds this one.
    # One merge runs in a sysroot at a time. Returns the tree.
    def merge_headers(directory:, sysroot:)
      staging = File.join(sysroot, HEADERS_STAGING)
      FileUtils.rm_rf(staging)
      FileUtils.mkdir_p(staging)
      include_directories(directory: directory).reverse.each do |layer|
        Dir.glob('**/*.h', base: layer).each do |path|
          target = File.join(staging, path)
          FileUtils.mkdir_p(File.dirname(target))
          FileUtils.cp(File.join(layer, path), target)
        end
      end
      name = Musl.headers_name(staging)
      tree = File.join(sysroot, name)
      FileUtils.rm_rf(tree) unless File.directory?(tree) && Musl.headers_name(tree) == name
      File.directory?(tree) ? FileUtils.rm_rf(staging) : File.rename(staging, tree)
      (Dir.glob("#{HEADERS_PREFIX}*", base: sysroot) - [name]).each { |other| FileUtils.rm_rf(File.join(sysroot, other)) }
      tree
    end

    # The name merge_headers gives a header tree holding what directory holds.
    def self.headers_name(directory) = "#{HEADERS_PREFIX}#{BuildMemo.tree_digest(directory)[0, 16]}"

    # The one header tree merge_headers made in sysroot; raises unless there is exactly one.
    def self.headers(sysroot)
      trees = Dir.glob("#{HEADERS_PREFIX}*", base: sysroot)
      raise Error, "#{sysroot} holds #{trees.size} musl header trees, not one (Musl#merge_headers)" unless trees.size == 1

      File.join(sysroot, trees.first)
    end

    private

    def source = File.join(@source, 'musl')

    # Runs musl's Makefile for the erxos arch on target, building in directory.
    def make(target, directory:, jobs:, name:, deadline:)
      FileUtils.mkdir_p(directory)
      bin = File.dirname(@compiler)
      arguments = ['-f', File.join(source, 'Makefile'), "-j#{jobs}", "srcdir=#{source}", "ARCH=#{ARCH}", "CC=#{@compiler}",
                   "CFLAGS_AUTO=#{CFLAGS.join(' ')}", "AR=#{bin}/llvm-ar", "RANLIB=#{bin}/llvm-ranlib", "ERX_ROOT=#{@root}",
                   "ERX_GEN=#{File.join(@root, Generated::OUTPUT)}", "ERX_COMPILER_INCLUDE=#{compiler_include}", target]
      @runner.run(['gmake', *arguments], name: name, deadline: deadline, chdir: directory)
    end

    def compiler_include
      output, status = Open3.capture2(@compiler, '-print-resource-dir')
      raise Error, "#{@compiler} did not print its resource directory" unless status.success?

      File.join(output.strip, 'include')
    rescue SystemCallError => e
      raise Error, "#{@compiler} did not run: #{e.message}"
    end
  end
end
