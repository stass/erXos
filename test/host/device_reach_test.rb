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

  # The root's own devices come from the compatible strings its shims' headers define, each
  # named for the SVD peripheral whose generated accessors (ERX_<PERIPHERAL>_...) the shim
  # uses. The set is pinned here on purpose: it is what catches a device dropping out.
  def test_the_roots_devices_come_from_its_headers
    assert_equal [['brcm,bcm2711-gpio', 'bcm2711_gpio'], ['brcm,bcm2711-rng200', 'rng200'],
                  ['brcm,bcm2835-mbox', 'vc_mbox'], ['brcm,bcm2835-pm-wdt', 'pm_wdt']],
                 Erx::DeviceReach.root_devices(ROOT).sort
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, 'include/erx/core'))
      File.write(File.join(root, 'include/erx/core/rtc.h'), "#define ERX_PL031_COMPATIBLE\t\"test,rtc\"\n")
      assert_equal [%w[test,rtc pl031]], Erx::DeviceReach.root_devices(root)
      # Seeded fault: a define the pattern cannot read is refused, not skipped.
      File.write(File.join(root, 'include/erx/core/rtc.h'), "#define ERX_PL031_COMPATIBLE \"test,rtc\" /* rtc */\n")
      assert_raises(Erx::Error) { Erx::DeviceReach.root_devices(root) }
    end
  end
end
