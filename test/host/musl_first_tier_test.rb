# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'English'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/musl'
require_relative '../../tools/lib/erx/native_root'

# The first tier's C library has no fork and no exec family, so a program that calls
# them fails to link rather than with ENOSYS at run time
# (docs/design-programs.md, "The POSIX-lite personality"), and the bench's C library
# probe, an llvm-nm listing of the libc.a a program links, finds fork and execve absent
# (docs/design-bench.md, "Calls a C library may lack").
class MuslFirstTierTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  LIBC = File.join(ROOT, Erx::NativeRoot::LIBC_SYSROOT, 'lib/libc.a')
  ABSENT = Erx::Musl::FIRST_TIER_ABSENT

  def test_the_runtimes_libc_defines_no_fork_or_exec
    skip "build the runtime first: #{LIBC} is missing" unless File.exist?(LIBC)
    assert_empty present(LIBC)
  end

  # Seeded fault: an archive that defines one of the calls is caught, by name, and a
  # call the first tier keeps is not. The archive is built here, so this case runs
  # without the runtime build.
  def test_a_libc_that_defines_fork_is_named
    Dir.mktmpdir do |directory|
      source = File.join(directory, 'seeded.c')
      File.write(source, "int fork(void) { return -1; }\nint getpid(void) { return 1; }\n")
      object = File.join(directory, 'seeded.o')
      assert system(compiler, '--target=aarch64-none-elf', '-c', source, '-o', object), 'the seed compiles'
      archive = File.join(directory, 'libc.a')
      assert system(tool('llvm-ar'), 'rc', archive, object), 'the seed makes an archive'
      assert_equal ['fork'], present(archive)
    end
  end

  private

  def compiler
    path = ENV.fetch('ERX_CLANG', '')
    skip 'set ERX_CLANG to the installed LLVM clang' if path.empty?
    path
  end

  def tool(name) = File.join(File.dirname(compiler), name)

  # The names of ABSENT that archive defines as external symbols, as the bench's probe asks.
  def present(archive)
    listing = IO.popen([tool('llvm-nm'), '--defined-only', '--extern-only', '--format=just-symbols', archive],
                       err: File::NULL, &:read)
    assert $CHILD_STATUS.success?, "llvm-nm lists #{archive}"
    ABSENT & listing.split
  end
end
