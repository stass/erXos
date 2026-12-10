# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'English'
require 'minitest/autorun'
require_relative '../../tools/lib/erx/posix_bench'

# The bench's toybox links for erXos: compiled and linked as the bench's erXos image
# builds it (PosixBench.toybox), it calls nothing erXos's first-tier C library leaves out,
# such as fork and exec (docs/design-programs.md, toybox and "The POSIX-lite
# personality"). The first case compiles toybox's archive against musl's headers, which
# it generates itself, and finds none of those calls among the archive's undefined
# symbols, so it runs on every host. The second links the program against the runtime's
# sysroot and Fiasco's user libraries and boot cores as they stand, so it runs where both
# are built and is skipped elsewhere; a sysroot older than its musl is
# musl_first_tier_test's to catch. toybox's one other build, the Linux guest's
# (LinuxGuest), links against Linux's musl, which has fork and exec.
class BenchToyboxLinkTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # musl's header tree takes the numbers headers generated from the ABI files (build/gen).
  Erx::Generated.ensure(root: ROOT)
  LIBC = File.join(ROOT, Erx::NativeRoot::LIBC_SYSROOT, 'lib/libc.a')
  # Under build/, so CompileMemo keeps the objects of an unchanged source between runs.
  OUTPUT = File.join(ROOT, 'build/test/bench-toybox-link')

  def test_the_erxos_toybox_archive_calls_nothing_the_first_tier_leaves_out
    directory = File.join(OUTPUT, 'first-tier')
    musl = Erx::Musl.new(root: ROOT, runner: runner, compiler: compiler)
    built = musl.generate_headers(directory: File.join(directory, 'musl'))
    headers = musl.merge_headers(directory: built, sysroot: File.join(directory, 'sysroot'))
    native = Erx::NativeRoot.new(root: ROOT, runner: runner, compiler: compiler, linker: linker,
                                 platform: Erx::Platform.development(ROOT))
    archive = Erx::PosixBench.toybox_archive(root: ROOT, runner: runner, native: native, headers: headers,
                                             directory: directory)
    listing = IO.popen([File.join(File.dirname(compiler), 'llvm-nm'), '--undefined-only', '--format=just-symbols', archive],
                       &:read)
    assert $CHILD_STATUS.success?, "llvm-nm lists #{archive}: #{$CHILD_STATUS}"
    assert_empty Erx::Musl::FIRST_TIER_ABSENT & listing.split
  end

  def test_the_erxos_toybox_links_against_the_first_tier
    skip "build the runtime first: #{LIBC} is missing" unless File.file?(LIBC)
    fiasco = Erx::Fiasco.new(root: ROOT, compiler: compiler, linker: linker)
    outputs = [*Erx::NativeRoot::LIBRARIES.map { |name| fiasco.user_library(name) }, fiasco.boot_core_archive]
    built = outputs.all? { |path| File.file?(path) }
    skip 'build Fiasco first (make build)' unless built

    headers = Erx::Musl.headers(File.join(ROOT, Erx::NativeRoot::LIBC_SYSROOT))
    program, = begin
      Erx::PosixBench.toybox(root: ROOT, runner: runner, compiler: compiler, linker: linker,
                             platform: Erx::Platform.development(ROOT), fiasco: fiasco, libc: LIBC, headers: headers,
                             directory: OUTPUT)
    rescue Erx::CommandError => error
      flunk "the bench's toybox does not build for erXos; log: #{error.result.fetch('log')}"
    end
    assert File.file?(program.fetch(:program)), 'the link writes the program'
  end

  private

  def compiler = toolchain('ERX_CLANG')

  def linker = toolchain('ERX_LLD')

  def toolchain(variable)
    path = ENV.fetch(variable, '')
    skip "set #{variable}" if path.empty?
    path
  end

  def runner = @runner ||= Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
end
