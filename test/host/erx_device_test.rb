# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/device_nif'
require_relative '../../tools/lib/erx/hardware'
require_relative '../../tools/lib/erx/sanitizer_environment'
require_relative '../fixtures/generated_tree'

# erx_device's core and effects (test/fixtures/erx_device_harness.c), over the PL011's table
# and over the table the generator makes of an invented peripheral with what the PL011 lacks,
# clean under the address and undefined sanitizers.
class ErxDeviceTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  NIFS = File.join(ROOT, 'otp/erts/emulator/nifs/erxos')
  SOURCES = [File.join(ROOT, 'test/fixtures/erx_device_harness.c'),
             *Erx::DeviceNif.sources(root: ROOT, arch: 'host').map { |path| File.join(ROOT, path) }].freeze
  FIXTURE = File.join(ROOT, 'test/fixtures/device_table_fixture.svd')
  FLAGS = ['-std=c17', '-D_DARWIN_C_SOURCE', '-Wall', '-Wextra', '-Werror', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')

  def test_the_pl011_table_and_the_records
    assert_match(/^erx_device pl011 done$/, run_harness)
  end

  def test_an_array_a_device_address_and_a_read_side_effect
    Dir.mktmpdir('erx-device-table-') do |tree|
      FileUtils.mkdir_p(File.join(tree, 'hw/svd'))
      FileUtils.cp(FIXTURE, File.join(tree, 'hw/svd/fixture.svd'))
      # erx_device.c names the virtio registers the NIF owns, so the tree has their source too.
      # Its PCI kinds' clusters sit at regions the ABI's PCIe function record names.
      FileUtils.cp(File.join(ROOT, 'hw/svd/virtio/virtio.svd'), File.join(tree, 'hw/svd/virtio.svd'))
      FileUtils.cp_r(File.join(ROOT, 'abi'), tree)
      Erx::Generated.generate_one('hardware', root: tree, output: File.join(tree, 'gen'))
      assert_match(/^erx_device fixture done$/, run_harness('-DERX_DEVICE_FIXTURE', '-I', File.join(tree, 'gen/include')))
    end
  end

  # The seeded fault of docs/design-shared-devices.md, "Verification": a bind check that
  # ignores the shared mark lets a driver bind a shared line directly, and the harness fails.
  SHARED_MARK = ["\tif (shared && binder == ERX_DEVICE_BINDER_DRIVER)\n",
                 "\tif (false && shared && binder == ERX_DEVICE_BINDER_DRIVER)\n"].freeze

  # The other seeded fault SD3 names: a line table keyed by record, where no open finds the
  # entry another record took, so the second record on a line asks the kernel again.
  PER_RECORD = ["\t\tif (find_line(spec, line, &entries[line]))\n\t\t\tcontinue;\n",
                "\t\tif (false && find_line(spec, line, &entries[line]))\n\t\t\tcontinue;\n"].freeze

  # The seeded fault of the command register (docs/design-storage.md, "Verification and
  # testing"): command/2 without its DMA check.
  NO_DMA_CHECK = ['!erx_device_command_allowed(cmdtm, &sdhci->fields[cmdtm->first_field + dma], word)',
                  'false'].freeze

  # xHCI's layout over a register file of the harness's own: every name where the controller
  # puts it, each layout the window cannot hold refused, and the fields the NIF owns kept.
  def test_the_xhci_layout_and_its_owned_fields
    assert_match(/^erx_device xhci done$/, run_harness('-DERX_DEVICE_XHCI'))
  end

# virtio-pci's clusters placed by a function's regions (docs/design-virtio-pci.md, 'Placing the
# clusters'): each register in its region's window at the region's offset, an absent region
# refused by name, a register past its region refused, and the MSI-X table kept apart in its own window.
def test_virtio_pci_clusters_placed_by_regions
  assert_match(/^erx_device virtio_pci done$/, run_harness('-DERX_DEVICE_VIRTIO_PCI'))
end

# Its seeded fault: the region length not checked, so a 10-byte device region binds the MTU past it.
NO_REGION_CHECK = ['if (known && region != NULL && (offset', 'if (known && region == NULL && (offset'].freeze

def test_a_layout_without_its_region_check_fails_the_harness
  assert_match(/FAILED .*ERX_DEVICE_REFUSAL_PAST_REGION/,
               seeded_failure(NO_REGION_CHECK, file: 'erx_device_core.c', flags: ['-DERX_DEVICE_VIRTIO_PCI']))
end

  # The seeded fault of the register model: the window check widened by a megabyte, so doorbells past the
  # window, where DBOFF puts them, resolve and the refusal fails.
  NO_WINDOW_CHECK = ['offset > size || bytes > size - offset', 'offset > size + 0x100000 || bytes > size + 0x100000 - offset'].freeze

  def test_a_layout_without_its_window_check_fails_the_harness
    assert_match(/FAILED .*RESOLVE_REFUSED/, seeded_failure(NO_WINDOW_CHECK, file: 'erx_device_core.c', flags: ['-DERX_DEVICE_XHCI']))
  end

  # The seeded fault of the overlap rule: a register array's span kept to its first element, so runtime
  # registers among the VL805's ports past the first, at RTSOFF 0x440, are not refused.
  FIRST_ELEMENT_SPAN = ["\t\t\tspans->span[spans->count - 1].end = offset + bytes;\n", "\t\t\t(void)spans;\n"].freeze

  def test_an_overlap_rule_that_spans_only_an_array_s_first_element_fails_the_harness
    assert_match(/FAILED .*erx_device_harness\.c:\d+: step\.op == ERX_DEVICE_RESOLVE_REFUSED && why->rule == ERX_DEVICE_REFUSAL_OVERLAP/,
                 seeded_failure(FIRST_ELEMENT_SPAN, file: 'erx_device_core.c', flags: ['-DERX_DEVICE_XHCI']))
  end

  def test_a_window_reaches_its_block_within_its_pages
    assert_match(/^erx_device reach done$/, run_harness('-DERX_DEVICE_REACH'))
  end

  # The seeded faults of a window's reach (docs/design-shared-devices.md, "Confinement by
  # name"): a device-tree window held to its range refuses the GPIO block beside it; one with
  # no page bound reaches past its pages; one held to its block shrinks ECAM's; and an open
  # that takes every BAR for a tree's range accepts a BAR shorter than the block.
  REACH_SEEDS = {
    range_only: ["\treturn (size > block ? size : block);\n", "\treturn (size);\n"],
    no_page_bound: [' || pages.size - pages.offset < block)', ')'],
    block_only: ["\treturn (size > block ? size : block);\n", "\treturn (block);\n"]
  }.freeze
  REACH_FAILURES = { range_only: /FAILED .*GPIO_BASE, GPIO_RANGE\) == GPIO_BLOCK/,
                     no_page_bound: /FAILED .*(0x80000|GPIO_BLOCK \+ 4, 4)\) == 0/,
                     block_only: /FAILED .*0x10000000u\) == 0x10000000u/ }.freeze
  BAR_AS_RANGE = ['erx_device_reach(peripheral, spec->windows_are_bars, spec->windows[spec->fixed].base',
                  'erx_device_reach(peripheral, false, spec->windows[spec->fixed].base'].freeze
  # A record held to its range when another opens beside it, inside its block.
  MEET_RANGE_ONLY = ['mine == record->fixed ? record->reach : a->size', 'a->size'].freeze

  def test_each_reach_seed_fails_the_harness
    REACH_SEEDS.each do |name, seed|
      assert_match(REACH_FAILURES.fetch(name),
                   seeded_failure(seed, file: 'erx_device_core.c', flags: ['-DERX_DEVICE_REACH']))
    end
    assert_match(/FAILED .*erx_device_open\(&bar,/, seeded_failure(BAR_AS_RANGE, flags: ['-DERX_DEVICE_REACH']))
    assert_match(/FAILED .*erx_device_open\(&beside,/, seeded_failure(MEET_RANGE_ONLY, flags: ['-DERX_DEVICE_REACH']))
  end

def test_the_ecam_configuration_space_and_its_bounds
  assert_match(/^erx_device ecam done$/, run_harness('-DERX_DEVICE_ECAM'))
end

# The seeded fault of the configuration view: the bound by a function's block removed, so an
# access at offset 4096 of one function reaches the next function's space and is not refused.
  NO_BLOCK_BOUND = ["offset >= space->size ||\n\t    width > space->size - offset)", "false)"].freeze
# The window's bound removed: a block past the window, a bus the window does not cover, is reached.
  NO_WINDOW_BOUND = ['index >= erx_device_space_blocks(space, size)', '((void)size, index >= space->count)'].freeze

  def test_a_configuration_access_without_its_block_bound_fails_the_harness
    assert_match(/FAILED .*0, 4096, 1, &at/, seeded_failure(NO_BLOCK_BOUND, file: 'erx_device_core.c', flags: ['-DERX_DEVICE_ECAM']))
  end

  def test_a_configuration_access_without_its_window_bound_fails_the_harness
    assert_match(/FAILED .*16u << 8, 0, 4, &at/, seeded_failure(NO_WINDOW_BOUND, file: 'erx_device_core.c', flags: ['-DERX_DEVICE_ECAM']))
  end

  def test_a_command_without_its_dma_check_fails_the_harness
    assert_match(/FAILED .*erx_device_command\(record, read_block \| dma\)/, seeded_failure(NO_DMA_CHECK))
  end

  def test_a_bind_check_that_ignores_the_shared_mark_fails_the_harness
    assert_match(/FAILED .*ERX_DEVICE_BIND_SHARED/, seeded_failure(SHARED_MARK))
  end

  def test_a_line_table_keyed_by_record_fails_the_harness
    assert_match(/FAILED .*check_shared_line|FAILED .*irq_created == made \+ 1/, seeded_failure(PER_RECORD))
  end

  private

  # The harness's output over `file` with `seed` applied; the run must fail.
  def seeded_failure(seed, file: 'erx_device.c', flags: [])
    Dir.mktmpdir('erx-device-seeded-') do |directory|
      source = File.read(File.join(NIFS, file))
      assert_includes source, seed.first
      seeded = File.join(directory, file)
      File.write(seeded, source.sub(*seed))
      output, status = build_and_run(SOURCES.map { |path| path.end_with?("/#{file}") ? seeded : path }, *flags)
      refute status.success?, output
      output
    end
  end

  public

  private

  def run_harness(*flags)
    output, status = build_and_run(SOURCES, *flags)
    assert status.success?, output
    output
  end

  # The harness built from `sources` and run; a build failure fails the test.
  def build_and_run(sources, *flags)
    Dir.mktmpdir('erx-device-harness-') do |directory|
      binary = File.join(directory, 'harness')
      output, status = Open3.capture2e(COMPILER, *FLAGS, *flags, *Erx::Generated.include_flags(root: ROOT), '-I', ROOT,
                                       '-I', File.join(ROOT, 'include'), '-I', NIFS,
                                       *sources, '-o', binary, stdin_data: '')
      assert status.success?, output
      Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), binary, stdin_data: '')
    end
  end
end
