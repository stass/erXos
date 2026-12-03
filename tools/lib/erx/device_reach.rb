# frozen_string_literal: true

require_relative 'device_kinds'
require_relative 'error'
require_relative 'generated_abi'
require_relative 'hardware'

module Erx
  # What a device reaches (docs/design-shared-devices.md, "Pages inside a domain"): its
  # peripheral's address block, as the SVD states it, placed at its platform row's base. The
  # tree confirms only the row's base and range (docs/design-device-tree.md, "Facts into
  # records"), so as a platform record loads this proves, for every device-tree row whose
  # peripheral it knows, that the block lies within the pages of the row's range and meets
  # no other row's range. A tree that states a range shorter than the block, as the Pi 4's
  # GPIO node states 0xb4 bytes of a 0xf4-byte block, then neither hides a register nor lets a
  # block reach a neighbour, and what a domain is given, the pages of the row's range, never
  # grows with the block.
  module DeviceReach
    PAGE_SIZE = ABI::Generated::CODEC.constant('page_size')
    # The devices the root reaches itself, which no device kind lists: each header that
    # defines the compatible string the root confirms, the define, and the peripheral whose
    # generated accessors the root's shim uses.
    ROOT_DEVICES = [
      %w[include/erx/core/bcm2711_pins.h ERX_BCM2711_PINS_COMPATIBLE bcm2711_gpio],
      %w[include/erx/core/pm_wdt.h ERX_PM_WDT_COMPATIBLE pm_wdt],
      %w[include/erx/core/rng200.h ERX_RNG200_COMPATIBLE rng200],
      %w[include/erx/core/vc_mailbox.h ERX_VC_MAILBOX_COMPATIBLE vc_mbox]
    ].freeze
    # The tree whose tables the running tools read, as DeviceKinds reads its header.
    CODE_ROOT = File.expand_path('../../..', __dir__)

    module_function

    # Refuses record, a platform record whose units Platform has seen to be a list, when a
    # row's block runs past its range's pages or meets another row's range.
    def check(record, root: CODE_ROOT)
      found = errors(record, blocks: known_blocks(root))
      raise Error, found.join('; ') unless found.empty?
    end

    # Each compatible string a peripheral is known for, to its block's bytes: the device
    # kinds' and the UART kinds' rows (erx/device_kinds.h) and the root's own devices. A
    # compatible string of several peripherals, as virtio,mmio is, takes the longest block.
    def blocks(root:)
      sizes = Hardware.devices(root: root).to_h { |device| [device.name.downcase, device.size] }
      named = DeviceKinds.context_rows(root).map { |kind| kind.values_at('compatible', 'peripheral') } +
              ROOT_DEVICES.map { |header, define, peripheral| [root_compatible(root, header, define), peripheral] }
      named.each_with_object({}) do |(compatible, peripheral), table|
        size = sizes.fetch(peripheral) { raise Error, "no SVD peripheral #{peripheral} for #{compatible}" }
        table[compatible] = [table.fetch(compatible, 0), size].max
      end.freeze
    end

    # The refusals for record's device-tree rows, given blocks (see blocks), in row order.
    def errors(record, blocks:)
      rows = record.fetch('units').flat_map { |unit| unit.fetch('devices') }
                   .select { |row| row['selector'] == 'dt' && row['size'].is_a?(Integer) && row['size'].positive? }
      rows.flat_map do |row|
        block = blocks[row['compatible']]
        next [] if block.nil?

        reach = row['base']...(row['base'] + block)
        named = "#{row['path']}: its block of #{hex(block)} bytes at #{hex(row['base'])}"
        past = reach.end > page_end(row) ? ["#{named} runs past the pages of its range of #{hex(row['size'])} bytes"] : []
        past + rows.reject { |other| other['path'] == row['path'] }
                   .select { |other| reach.begin < other['base'] + other['size'] && other['base'] < reach.end }
                   .map { |other| "#{named} meets #{other['path']}" }
      end
    end

    # blocks for root, parsed once per tool run: every platform record that loads reads the
    # same SVD files, and tests load records many times.
    def known_blocks(root) = (@known_blocks ||= {})[File.expand_path(root)] ||= blocks(root: root)

    def page_end(row) = (row['base'] + row['size'] + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE

    def hex(value) = format('%#x', value)

    def root_compatible(root, header, define)
      text = File.read(File.join(root, header))
      text[/^#define #{define}\s+"([^"]+)"$/, 1] or raise Error, "#{header} defines no #{define}"
    end
  end
end
