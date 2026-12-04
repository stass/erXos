# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/device_reach'
require_relative '../../tools/lib/erx/platform'

# Judges the build's proof of what a device reaches (docs/design-shared-devices.md, "Pages
# inside a domain"), tools/lib/erx/device_reach.rb: each platform row's peripheral block,
# placed at the row's base, lies within the pages of the row's range and meets no other
# row's range. The board's records pass, the Pi 4's GPIO controller among them, whose tree
# states 0xb4 bytes of a 0xf4-byte block; a block widened onto a sibling and one past its
# row's pages are refused.
class DeviceReachTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def raspi4b = JSON.parse(File.read(File.join(ROOT, 'config/platforms/raspi4b.json')))

  def test_every_board_record_passes
    %w[qemu-virt raspi4b].each { |name| Erx::Platform.load(root: ROOT, name: name) }
    assert_equal [], Erx::DeviceReach.errors(raspi4b, blocks: Erx::DeviceReach.blocks(root: ROOT))
  end

  def test_the_gpio_controllers_block_is_the_svds
    blocks = Erx::DeviceReach.blocks(root: ROOT)
    assert_equal 0xf4, blocks.fetch('brcm,bcm2711-gpio')
    assert_equal 0x40, blocks.fetch('brcm,bcm2835-aux-uart')
  end

  # Seeded fault: the mini UART's block widened by one register block, onto SPI1 at +0x40.
  def test_a_block_onto_a_sibling_is_refused
    blocks = Erx::DeviceReach.blocks(root: ROOT).merge('brcm,bcm2835-aux-uart' => 0x80)
    errors = Erx::DeviceReach.errors(raspi4b, blocks: blocks)
    assert_equal 1, errors.size, errors.inspect
    assert_match(%r{/soc/serial@7e215040.*meets /soc/spi@7e215080}, errors.first)
  end

  # A row whose base is no address (as a hand-edited or damaged record may have) is left to
  # the reader of the record's rows: the proof neither places a block at it nor measures
  # another block against it, and raises no TypeError.
  def test_a_row_without_an_address_is_left_out
    record = raspi4b
    gpio = record.fetch('units').find { |unit| unit['key'] == 'gpio' }.fetch('devices').first
    gpio['base'] = [gpio['base']]
    assert_equal [], Erx::DeviceReach.errors(record, blocks: Erx::DeviceReach.blocks(root: ROOT))
  end

  # A row whose block would run onto the next page, which the row's range does not cover
  # (and onto UART0 there).
  def test_a_block_past_its_rows_pages_is_refused
    record = raspi4b
    gpio = record.fetch('units').find { |unit| unit['key'] == 'gpio' }.fetch('devices').first
    gpio['base'] = 0xfe200f80
    gpio['size'] = 0x40
    errors = Erx::DeviceReach.errors(record, blocks: Erx::DeviceReach.blocks(root: ROOT))
    assert(errors.any? { |error| error.match?(%r{/soc/gpio@7e200000.*past the pages}) }, errors.inspect)
  end

  # The root's own devices are the rows of erx_root_devices, the third table of
  # include/erx/device_kinds.h, pinned here on purpose: it is what catches a device dropping out.
  def test_the_roots_devices_are_its_table
    assert_equal [%w[brcm,bcm2711-gpio bcm2711_gpio], %w[brcm,bcm2835-pm-wdt pm_wdt],
                  %w[brcm,bcm2835-mbox vc_mbox], %w[brcm,bcm2711-rng200 rng200]],
                 Erx::DeviceKinds.root_devices(ROOT).map { |device| [device.compatible, device.peripheral] }
  end

  # The proof knows a root device's block by its row of erx_root_devices alone: the RNG200's
  # block, run past its row's pages, is refused, and a compatible string a seam header defines
  # for a device the root never reaches names no block. Seeded faults: the RNG200's row
  # dropped from the table is refused, as its name has a row no more; dropped with its name,
  # the same platform row goes unrefused.
  def test_a_root_device_is_proven_by_its_table_row
    record = raspi4b
    rng = record.fetch('units').find { |unit| unit['key'] == 'rng' }.fetch('devices').first
    rng['base'] = 0xfe104ff8
    rng['size'] = 0x8
    with_tree do |blocks|
      refute blocks.key?('test,rtc')
      errors = Erx::DeviceReach.errors(record, blocks: blocks)
      assert(errors.any? { |error| error.match?(%r{/soc/rng@7e104000.*past the pages}) }, errors.inspect)
    end
    error = assert_raises(Erx::Error) { with_tree(dropping: ['"brcm,bcm2711-rng200"']) { flunk } }
    assert_match(/not one row per root device name/, error.message)
    with_tree(dropping: ['"brcm,bcm2711-rng200"', 'ERX_ROOT_DEVICE_RNG,']) do |blocks|
      assert_equal [], Erx::DeviceReach.errors(record, blocks: blocks)
    end
  end

  private

  # Yields DeviceReach.blocks of a copy of the proof's inputs (the ABI, the SVD files and the
  # headers DeviceKinds reads), with the one line holding each string of dropping removed
  # from erx/device_kinds.h, and a seam header defining the compatible string of a device the
  # root never reaches.
  def with_tree(dropping: [])
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, 'hw'))
      FileUtils.mkdir_p(File.join(root, 'include/erx/core'))
      FileUtils.cp_r(File.join(ROOT, 'abi'), root)
      FileUtils.cp_r(File.join(ROOT, 'hw/svd'), File.join(root, 'hw'))
      FileUtils.cp(File.join(ROOT, 'include/erx/boot_words.h'), File.join(root, 'include/erx'))
      lines = File.readlines(File.join(ROOT, 'include/erx/device_kinds.h'))
      kept = lines.reject { |line| dropping.any? { |text| line.include?(text) } }
      assert_equal dropping.size, lines.size - kept.size
      File.write(File.join(root, 'include/erx/device_kinds.h'), kept.join)
      File.write(File.join(root, 'include/erx/core/rtc.h'), "#define ERX_PL031_COMPATIBLE\t\"test,rtc\"\n")
      yield Erx::DeviceReach.blocks(root: root)
    end
  end
end
