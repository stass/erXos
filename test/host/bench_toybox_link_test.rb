# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/posix_bench'

# The bench's toybox links for erXos: compiled and linked as the bench's erXos image
# builds it (PosixBench.toybox), it calls nothing erXos's first-tier C library leaves out,
# such as fork and exec (docs/design-programs.md, toybox and "The POSIX-lite
# personality"). The link reads the runtime's sysroot and Fiasco's user libraries and boot
# cores as they stand, so the case runs where both are built and is skipped elsewhere; a
# sysroot older than its musl is musl_first_tier_test's to catch. toybox's one other build, the
# Linux guest's (LinuxGuest), links against Linux's musl, which has fork and exec.
class BenchToyboxLinkTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  LIBC = File.join(ROOT, Erx::NativeRoot::LIBC_SYSROOT, 'lib/libc.a')
  # Under build/, so CompileMemo keeps the objects of an unchanged source between runs.
  OUTPUT = File.join(ROOT, 'build/test/bench-toybox-link')

  def test_the_erxos_toybox_links_against_the_first_tier
    compiler = ENV.fetch('ERX_CLANG', '')
    linker = ENV.fetch('ERX_LLD', '')
    skip 'set ERX_CLANG and ERX_LLD' if compiler.empty? || linker.empty?
    skip "build the runtime first: #{LIBC} is missing" unless File.file?(LIBC)
    fiasco = Erx::Fiasco.new(root: ROOT, compiler: compiler, linker: linker)
    outputs = [*Erx::NativeRoot::LIBRARIES.map { |name| fiasco.user_library(name) }, fiasco.boot_core_archive]
    built = outputs.all? { |path| File.file?(path) }
    skip 'build Fiasco first (make build)' unless built

    runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
    program, = begin
      Erx::PosixBench.toybox(root: ROOT, runner: runner, compiler: compiler, linker: linker,
                             platform: Erx::Platform.development(ROOT), fiasco: fiasco, libc: LIBC, directory: OUTPUT)
    rescue Erx::CommandError => error
      flunk "the bench's toybox does not build for erXos; log: #{error.result.fetch('log')}"
    end
    assert File.file?(program.fetch(:program)), 'the link writes the program'
  end
end
