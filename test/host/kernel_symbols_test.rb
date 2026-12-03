# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/debug_bundle'
require_relative '../../tools/lib/erx/fiasco'
require_relative '../../tools/lib/erx/fiasco_toolchain'
require_relative '../../tools/lib/erx/kernel_symbols'
require_relative '../../tools/lib/erx/runner'

# The kernel's functions by address (docs/design-debugger.md, "Symbols"):
# KernelSymbols.project over listings shaped as llvm-nm --print-size and
# llvm-cxxfilt print them, the debug bundle's taker and writer, and both over the
# kernel the tree's build linked.
class KernelSymbolsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def listing(*rows) = rows.map { |address, size, letter, name| format("%016x %016x %s %s\n", address, size, letter, name) }.join

  def test_functions_are_sorted_and_an_address_falls_in_one
    symbols = Erx::KernelSymbols.project(listing([0x2000, 0x10, 'T', 'second(int)'], [0x1000, 0x20, 't', 'first'],
                                                 [0x3000, 0x40, 'D', 'data'], [0x1800, 0, 'T', 'label']))
    assert_equal %w[first second(int)], symbols.functions.map(&:name)
    assert_equal 'first+0x0', symbols.name(0x1000)
    assert_equal 'first+0x1f', symbols.name(0x101f)
    assert_equal 'second(int)+0x8', symbols.name(0x2008)
    [0, 0xfff, 0x1020, 0x1800, 0x2010, 0x3000, (1 << 64) - 1].each { |address| assert_nil symbols.name(address), address.to_s(16) }
  end

  def test_aliases_of_one_range_are_one_function_named_by_a_strong_symbol
    symbols = Erx::KernelSymbols.project(listing([0x100, 8, 'W', 'memrchr'], [0x100, 8, 't', '__memrchr'],
                                                 [0x200, 8, 'T', 'Kobject::~Kobject()'], [0x200, 8, 'T', 'Kobject::~Kobject()'],
                                                 [0x300, 8, 'T', 'b'], [0x300, 8, 'T', 'a']))
    assert_equal ['__memrchr', 'Kobject::~Kobject()', 'a'], symbols.functions.map(&:name)
  end

  # Seeded fault: the overlap check removed accepts this listing.
  def test_two_functions_that_overlap_are_refused
    error = assert_raises(Erx::KernelSymbols::Refused) do
      Erx::KernelSymbols.project(listing([0x100, 0x20, 'T', 'outer'], [0x110, 0x8, 'T', 'inner']))
    end
    assert_match(/inner at 0x110 overlaps outer/, error.message)
  end

  # Seeded fault: the printable check removed accepts a name above 0x7f.
  def test_a_name_outside_printable_ascii_or_a_line_not_llvm_nms_is_refused
    ["operator\xc3\xa9", "tab\there"].each do |name|
      assert_raises(Erx::KernelSymbols::Refused) { Erx::KernelSymbols.project(listing([0x100, 8, 'T', name.b])) }
    end
    assert_raises(Erx::KernelSymbols::Refused) { Erx::KernelSymbols.project("not a listing\n") }
  end

  def test_the_cut_keeps_the_kernel_symbol_tables_bytes_of_a_name
    long = "N::#{'x' * 100}(int)"
    symbols = Erx::KernelSymbols.project(listing([0x100, 8, 'T', long]))
    assert_equal "#{long}+0x4", symbols.name(0x104)
    assert_equal "#{long[0, Erx::KernelSymbols::NAME_MAX]}+0x4", symbols.name(0x104, cut: true)
    assert_equal 64, Erx::KernelSymbols::NAME_MAX
  end

  # A kernel at root/fiasco, an ELF object whose .gnu_debuglink the toolchain wrote
  # for a debug image holding linked, and the debug image beside it holding beside.
  def with_kernel(linked: 'debug image', beside: linked)
    skip 'the bundle needs ERX_CLANG, ERX_LLD and their LLVM tools' if ENV.fetch('ERX_CLANG', '').empty?

    toolchain = Erx::FiascoToolchain.from_environment
    Dir.mktmpdir('kernel-symbols-test') do |root|
      kernel = File.join(root, 'fiasco')
      debug = Erx::Fiasco.debug_image(kernel)
      File.write(File.join(root, 'kernel.c'), "int f(void) { return 1; }\n")
      assert system(toolchain.compiler, '--target=aarch64-none-elf', '-c', File.join(root, 'kernel.c'), '-o', File.join(root, 'kernel.o'))
      File.write(debug, linked)
      assert system(toolchain.program('objcopy'), "--add-gnu-debuglink=#{debug}", File.join(root, 'kernel.o'), kernel)
      File.write(debug, beside)
      yield root, kernel, toolchain, Erx::Runner.new(owner_root: root, log_dir: File.join(root, 'logs'))
    end
  end

  # A walker file with no walks: its resolved file needs no debug information.
  def take(root, kernel, toolchain, runner)
    walkers = File.join(root, 'walkers.txt')
    File.write(walkers, "# no walks\n")
    Erx::DebugBundle.take(root: root, kernel: kernel, directory: File.join(root, 'build/image/kernel'), toolchain: toolchain, runner: runner, walkers: walkers)
  end

  def test_the_bundle_is_written_whole_under_its_build_identifier
    with_kernel do |root, kernel, toolchain, runner|
      taken = take(root, kernel, toolchain, runner)
      final = Erx::DebugBundle.write(root: root, build_id: '0123456789ABCDEF', taken: taken)
      assert_equal File.join(root, 'build/debug/0123456789abcdef'), final
      assert_equal 'debug image', File.read(Erx::DebugBundle.kernel(root: root, build_id: '0123456789abcdef'))
      assert_equal ['0123456789abcdef'], Dir.children(File.join(root, Erx::DebugBundle::DIRECTORY))
      error = assert_raises(Erx::Error) { Erx::DebugBundle.kernel(root: root, build_id: 'fedcba9876543210') }
      assert_match(/build fedcba9876543210 has no debug bundle in #{File.join(root, 'build/debug')}/, error.message)
      assert_raises(Erx::Error) { Erx::DebugBundle.write(root: root, build_id: '../escape0000000', taken: taken) }
      # A tool that fails is named in the reason.
      error = assert_raises(Erx::CommandError) { Erx::KernelSymbols.read(taken.debug, toolchain: toolchain, runner: runner) }
      assert_match(/\Allvm-nm \S+; log: /, error.message)
      File.delete(Erx::Fiasco.debug_image(kernel))
      assert_raises(Erx::Error) { take(root, kernel, toolchain, runner) }
    end
  end

  # A relinked kernel beside the debug image of an earlier link: refused before
  # anything is packed, so no bundle, and the refusal says why. Seeded fault:
  # the debuglink comparison skipped takes the pair.
  def test_a_debug_image_the_kernel_was_not_linked_with_gets_no_bundle
    with_kernel(linked: 'the image linked with the kernel', beside: "an earlier link's image") do |root, kernel, toolchain, runner|
      error = assert_raises(Erx::Error) { take(root, kernel, toolchain, runner) }
      assert_match(%r{/fiasco was linked with a debug image of CRC-32 0x\h{8}, not \S+/fiasco\.debug \(0x\h{8}\): its debug bundle would name addresses wrongly},
                   error.message)
      assert_raises(NameError) { Erx::DebugBundle::Taken }
    end
  end

  # The kernel the tree's build linked: its bundle names every function of its
  # text, and the cut name is a prefix of the full one.
  def test_the_built_kernels_bundle_names_its_functions
    kernel = File.join(Erx::Fiasco.kernel_directory(root: ROOT, kind: Erx::BuildKind::DEVELOPMENT), 'fiasco')
    skip 'the check needs ERX_CLANG and the kernel tools/erx build fiasco links' if
      ENV.fetch('ERX_CLANG', '').empty? || !File.file?(Erx::Fiasco.debug_image(kernel))

    toolchain = Erx::FiascoToolchain.from_environment
    Dir.mktmpdir('kernel-symbols-test') do |root|
      runner = Erx::Runner.new(owner_root: root, log_dir: File.join(root, 'logs'))
      Erx::DebugBundle.write(root: root, build_id: '00000000000000aa', taken: take(root, kernel, toolchain, runner))
      symbols = Erx::KernelSymbols.read(Erx::DebugBundle.kernel(root: root, build_id: '00000000000000aa'), toolchain: toolchain, runner: runner)
      assert_operator symbols.functions.size, :>, 1000
      panic = symbols.functions.find { |function| function.name == 'panic' }
      refute_nil panic
      assert_equal 'panic+0x4', symbols.name(panic.start + 4)
      named = symbols.functions.map { |function| [symbols.name(function.start + function.size - 1), symbols.name(function.start, cut: true)] }
      named.zip(symbols.functions).each do |(full, cut), function|
        assert_equal "#{function.name}+0x#{(function.size - 1).to_s(16)}", full
        assert full.start_with?(cut.delete_suffix('+0x0')), cut
      end
    end
  end
end
