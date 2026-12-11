# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'generated_abi'
require_relative 'json_input'
require_relative 'manifest_frontend'
require_relative 'pin_table'
require_relative 'ram_ranges'

module Erx
  # A platform record (config/platforms/NAME.json) read once into the values its readers
  # take: Platform when it loads a board's record, and Manifest::Context for the record a
  # build checks a manifest against, a board's or a ProductionImage::Machine's. Every rule
  # the record must keep on its own is checked here, whole, before any reader sees it, so a
  # reader takes these values and never re-reads or re-checks the record: its units with
  # each device row as the device table holds it (Reader#device), its PCIe bridges, its
  # framebuffer windows, its firmware requests and CPU clocks spelled out as rows, and its
  # pin table (PinTable). What the manifest must
  # keep against the record (which units it places, what a placed device may be on this
  # build) is the manifest check's (Manifest::Check). A broken rule is refused at the
  # first one, as Manifest::Invalid naming the record's field; a record without the RAM and
  # fiasco_reserve root startup is checked against, or with a root_withheld that is not a
  # positive number of bytes, is Manifest::Unsupported (Manifest::RootStartup).
  #
  # record is the record as given. ram_ranges are its RAM's (RamRanges); fiasco_reserve
  # is a positive number of bytes below them; root_withheld is a positive number of
  # bytes, nil where the record states none. msi_frame is erx_mf_msi_frame's fields, all
  # 0 for a record with none. units are Unit values, in the record's order; firmware is
  # the firmware requests' rows, each a name, a device path, a tag of fw_tag by name and
  # vc_row_words argument words; cpu_clocks are CpuClock values; pins is the checked pin
  # table, nil for a record without one.
  PlatformRecord = Data.define(:record, :name, :cpuset, :console, :hostlink, :msi_frame, :ram_ranges, :fiasco_reserve,
                               :root_withheld, :units, :firmware, :cpu_clocks, :pins)
  class PlatformRecord
    # A unit of the record: its key and its device rows, each as the device table holds it.
    Unit = Data.define(:key, :devices)
    # A CPU clock (docs/design-frequency.md): its name, the CPUs it covers, its firmware
    # clock by name and by fw_cpu_clock's number, its ascending levels in megahertz, its
    # sustained level, and its firmware rows, one set_clock_rate per level, in the order
    # of the levels, each named after the clock and the level, with no device.
    CpuClock = Data.define(:name, :cpus, :firmware_clock, :control, :levels, :sustained, :rows)

    # What a framebuffer row names (docs/design-device-tree.md, "The framebuffer record"):
    # the node whose children the root searches, and the compatible string the one child
    # it takes must carry.
    FRAMEBUFFER_PATH = '/chosen'
    FRAMEBUFFER_COMPATIBLE = 'simple-framebuffer'
    # A device-tree node path as erx_boot_node_path_valid (include/erx/core/boot_handoff.h)
    # has it: '/' and the characters the specification allows in names.
    NODE_PATH = %r{\A/[A-Za-z0-9,._+@/-]*\z}
    MHZ = 1_000_000

    # The record read with device_kinds, the rows of erx/device_kinds.h's two tables
    # (DeviceKinds.context_rows), which say which devices' rows carry a clock.
    def self.read(record, device_kinds:) = Reader.new(record, device_kinds).read

    # Where board name's record lies under the tree, and the record as its file holds it,
    # unread: Platform.load reads it, and a manifest's context reads what it is given.
    def self.path(name) = "config/platforms/#{name}.json"

    def self.file(root:, name:)
      raise Error, "a platform name is lower-case letters, digits and dashes, not #{name.inspect}" unless
        name.is_a?(String) && name.match?(/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/)

      JsonInput.parse(File.binread(File.join(root, path(name))), max_bytes: 65_536, label: "platform record #{path(name)}")
    rescue Errno::ENOENT
      raise Error, "no platform record #{path(name)}"
    end

    def ram_bytes = RamRanges.bytes(ram_ranges)
    def devices = units.flat_map(&:devices)
    # The unit of key, nil for none.
    def unit(key) = units.find { |unit| unit.key == key }
    # The device row at node path, nil for none.
    def device(path) = devices.find { |device| device['path'] == path }

    # The one pass over a record; its methods raise at the first broken rule.
    class Reader
      CODEC = ABI::Generated::CODEC
      FIRMWARE_REQUEST_FIELDS = %w[arguments device name tag].freeze
      FIRMWARE_POWER_FIELDS = %w[device off_ms on_ms power_line].freeze
      FIRMWARE_CLOCK_FIELDS = %w[device firmware_clock].freeze
      FIRMWARE_FIELD = 'context.platform.firmware_requests'
      CPU_CLOCK_FIELD = 'context.platform.cpu_clocks'
      CPU_CLOCK_KEYS = %w[cpus firmware_clock levels name sustained].freeze
      CPU_CLOCK_REQUIRED = (CPU_CLOCK_KEYS - %w[cpus]).freeze
      PLACE_FIELDS = %w[bus device function pin].freeze
      DEVICES_FIELD = 'context.platform.devices'

      def initialize(record, device_kinds)
        @record = record
        @device_kinds = device_kinds
      end

      def read
        table = pin_table
        ram_ranges = ram
        cpuset = self.cpuset
        units = self.units(ram_ranges)
        firmware = firmware_requests(units.flat_map(&:devices))
        PlatformRecord.new(record: @record, name: @record['name'], cpuset: cpuset, console: @record['console'],
                           hostlink: @record.fetch('hostlink', ''), msi_frame: msi_frame, ram_ranges: ram_ranges,
                           fiasco_reserve: fiasco_reserve(RamRanges.bytes(ram_ranges)), root_withheld: root_withheld,
                           units: units, firmware: firmware, cpu_clocks: cpu_clocks(cpuset, firmware), pins: pins(table, units))
      end

      private

      def invalid(message, field)
        raise Manifest::Invalid.new(message, field: field)
      end

      def member(type, name) = CODEC.member(type, name)
      def constant(name) = CODEC.constant(name)
      def device_role(name) = member('mf_device_role', name)
      def device_tree?(device) = device.fetch('selector') == member('mf_selector', 'dt')

      # The root startup rule's figures (Manifest::RootStartup): without them no rule can
      # be stated, so nothing passes.
      def ram
        RamRanges.read(@record['ram'])
      rescue Error => e
        raise Manifest::Unsupported.new('the platform record states no RAM size and fiasco_reserve to check root startup ' \
                                        "against: #{e.message}", field: 'root_startup')
      end

      def fiasco_reserve(ram_bytes)
        reserve = @record['fiasco_reserve']
        return reserve if reserve.is_a?(Integer) && reserve.positive? && reserve < ram_bytes

        raise Manifest::Unsupported.new('the platform record states no RAM size and fiasco_reserve to check root startup against',
                                        field: 'root_startup')
      end

      def root_withheld
        withheld = @record['root_withheld']
        return withheld if withheld.nil? || (withheld.is_a?(Integer) && withheld.positive?)

        raise Manifest::Unsupported.new('the platform record states no root_withheld to check the archive against',
                                        field: 'root_startup')
      end

      def cpuset
        cpus = @record['cpuset']
        return cpus if cpus.is_a?(Integer) && cpus.between?(1, (1 << 64) - 1)

        invalid('checked platform requires a nonempty CPU set', 'context.platform.cpuset')
      end

      # The platform's MSI frame, or none (abi/manifest.txt, erx_mf_msi_frame). Its lines
      # lie below msi_frame_lines_max.
      def msi_frame
        frame = @record['msi_frame']
        return { 'base' => 0, 'first' => 0, 'count' => 0 }.freeze if frame.nil?

        maximum = constant('msi_frame_lines_max')
        fields = frame.is_a?(Hash) && frame.keys.sort == %w[base count first] ? frame.slice('base', 'first', 'count') : {}
        base, first, count = fields.values_at('base', 'first', 'count')
        return fields.freeze if [base, first, count].all?(Integer) && base.between?(1, (1 << 64) - 1) &&
                                !first.negative? && count.positive? && first + count <= maximum

        invalid("the platform's msi_frame needs a base, and lines from first to first + count at most #{maximum}",
                'context.platform.msi_frame')
      end

      # The unit roster: distinct keys, each with devices, every row read as the device
      # table holds it (device), a PCIe function's completed by its bridge (behind_bridge),
      # one bridge to a path, and every framebuffer window checked against the rest.
      def units(ram_ranges)
        units = @record['units']
        invalid('checked platform needs a unit roster', 'context.platform.units') unless units.is_a?(Array)
        units.each do |unit|
          invalid('invalid checked platform unit', 'context.platform.units') unless
            unit.is_a?(Hash) && unit['key'].is_a?(String) && unit['devices'].is_a?(Array)
          invalid('platform unit has no devices', 'context.platform.units') if unit.fetch('devices').empty?
        end
        invalid('invalid checked platform unit', 'context.platform.units') unless units.map { |unit| unit['key'] }.uniq.size == units.size
        rows = units.to_h { |unit| [unit.fetch('key'), unit.fetch('devices').map { |device| device(device) }] }
        bridges = rows.values.flatten.select { |device| pcie_bridge?(device) }.group_by { |device| device.fetch('path') }
                      .transform_values do |rows|
          invalid("the platform record lists two PCIe bridges at #{rows.first.fetch('path')}", DEVICES_FIELD) if rows.size > 1
          rows.first
        end
        check_framebuffer_windows(rows.values.flatten, ram_ranges)
        rows.map do |key, devices|
          Unit.new(key: key, devices: devices.map { |device| completed(behind_bridge(device, bridges)).freeze }.freeze)
        end.freeze
      end

      # A row's clock and power line times, which name its kind and the record's firmware
      # requests.
      def completed(device)
        device.merge('clock' => device_clock(device)).tap do |row|
          row['power_off_ms'], row['power_on_ms'] = device_power(device)
        end
      end

      # A record's device row as the device table holds it: its selector, role and DMA kind
      # as the codec's numbers, each flags field as its number whether the record writes it
      # so or as a list of its bits' names, flags, DMA memory and DMA limit defaulted to 0, a
      # closed bridge's places checked (bridge_places), and a device-tree row's window and
      # line checked integers (device_window).
      def device(device)
        invalid('invalid checked device row', DEVICES_FIELD) unless
          device.is_a?(Hash) && %w[selector role dma].all? { |field| device.key?(field) }
        normalized = device.dup
        { 'selector' => 'mf_selector', 'role' => 'mf_device_role', 'dma' => 'mf_dma' }.each do |field, type|
          normalized[field] = member(type, normalized.fetch(field)) if normalized[field].is_a?(String)
        end
        CODEC.flags_fields('erx_mf_device').each do |field, type|
          normalized[field] = CODEC.flag_value(type, normalized.fetch(field)) if normalized[field].is_a?(Array)
        end
        normalized['flags'] = normalized.fetch('flags', 0)
        coded = ['selector', 'role', 'dma', *CODEC.flags_fields('erx_mf_device').keys]
        invalid('invalid checked device row', DEVICES_FIELD) unless coded.all? { |field| normalized.fetch(field, 0).is_a?(Integer) } &&
                                                                 (!normalized.key?('placement_key') || normalized['placement_key'].is_a?(String))
        normalized['dma_memory'] = normalized.fetch('dma_memory', 0)
        invalid("#{normalized['path'].inspect}'s dma_memory is not a whole number of bytes", DEVICES_FIELD) unless
          normalized['dma_memory'].is_a?(Integer) && !normalized['dma_memory'].negative?
        normalized['dma_limit'] = bridge_dma_limit(normalized)
        normalized['places'] = bridge_places(normalized)
        normalized.merge(device_window(normalized))
      end

      def pcie_bridge?(device) = device_tree?(device) && device.fetch('role') == device_role('configuration')
      def closed?(device) = (device.fetch('flags') & member('mf_device_flags', 'closed')) != 0

      # A PCIe bridge's DMA limit (docs/design-pcie.md, "DMA"): a CPU address, exclusive,
      # 0 for none, which only a bridge's row states; each function behind the bridge takes
      # it (behind_bridge).
      def bridge_dma_limit(device)
        limit = device.fetch('dma_limit', 0)
        invalid('a DMA limit is an unsigned 64-bit CPU address', DEVICES_FIELD) unless
          limit.is_a?(Integer) && limit.between?(0, (1 << 64) - 1)
        invalid('only a PCIe bridge row states a DMA limit', DEVICES_FIELD) unless limit.zero? || pcie_bridge?(device)
        limit
      end

      # A closed bridge's listed places (docs/design-pcie.md, "The closed bus"), each spelled
      # in erx_pcie_place's fields: only a PCIe bridge row marked closed lists them, one to
      # pcie_closed_max of them, none twice, each below its root port (bus 1 up), a device
      # and function within the PCI ranges, and a pin INTA (1) to INTD (4). That they lie
      # within the bridge's bus range is the tree's fact, which the boot reads.
      def bridge_places(device)
        places = device.fetch('places', [])
        invalid('a closed bridge lists its places, and only a closed PCIe bridge', DEVICES_FIELD) unless
          places.is_a?(Array) && (closed?(device) ? pcie_bridge?(device) && places.size.between?(1, constant('pcie_closed_max')) : places.empty?)
        places.each do |place|
          unless place.is_a?(Hash) && place.keys.sort == PLACE_FIELDS && place.values.all?(Integer) &&
                 place.fetch('bus').between?(1, 255) && place.fetch('device').between?(0, constant('pcie_device_max')) &&
                 place.fetch('function').between?(0, constant('pcie_function_max')) &&
                 place.fetch('pin').between?(1, constant('pcie_pin_max'))
            invalid("a closed bridge's place is not a bus from 1, a device, a function and a pin from 1 to 4", DEVICES_FIELD)
          end
        end
        positions = places.map { |place| place.values_at('bus', 'device', 'function') }
        invalid('a closed bridge lists a place twice', DEVICES_FIELD) unless positions.uniq.size == positions.size
        places
      end

      # A PCIe function's row as its bridge, a PCIe bridge row of the record at its bridge
      # path, completes it (docs/design-pcie.md, "DMA" and "The closed bus"): it takes the
      # bridge's DMA limit, and behind a closed bridge it lies at one of the bridge's listed
      # places and names that place's line, the interrupt id the bridge's interrupt-map
      # routes for its pin, while elsewhere it names no line. Every other row, and a function
      # whose bridge the record lacks, which the manifest check refuses once it is placed, is
      # unchanged.
      def behind_bridge(device, bridges)
        bridge = bridges[device['bridge']]
        return device if device.fetch('selector') != member('mf_selector', 'pci') || bridge.nil?

        position = device.values_at('bus', 'device', 'function')
        if closed?(bridge)
          invalid("a PCIe function behind the closed bridge #{bridge.fetch('path')} is at none of its listed places", 'devices.place') unless
            bridge.fetch('places').any? { |place| place.values_at('bus', 'device', 'function') == position }
          invalid("a PCIe function at a closed bridge's place names its place's line", DEVICES_FIELD) if device.fetch('line').zero?
        elsif !device.fetch('line').zero?
          invalid("a PCIe function names a line only at a closed bridge's place", DEVICES_FIELD)
        end
        device.merge('dma_limit' => bridge.fetch('dma_limit'))
      end

      # A device-tree device's register window and interrupt line, which the record must
      # carry (docs/design-abi.md, "Devices and partition windows"); a PCIe function's window
      # comes from configuration space and is zero here, and its line is checked against its
      # bridge (behind_bridge).
      def device_window(device)
        fields = %w[base size line]
        unless device_tree?(device)
          invalid('a PCIe function carries a window', DEVICES_FIELD) if %w[base size].any? { |field| device.fetch(field, 0) != 0 }
          line = device.fetch('line', 0)
          invalid('a PCIe function names its line as an integer', DEVICES_FIELD) unless line.is_a?(Integer)
          return { 'base' => 0, 'size' => 0, 'line' => line }
        end

        missing = fields.reject { |field| device[field].is_a?(Integer) }
        invalid("device-tree device lacks #{missing.join(', ')}", DEVICES_FIELD) unless missing.empty?
        invalid('device-tree device has an empty window', DEVICES_FIELD) if device.fetch('size').zero?
        # Line 0 is no line (docs/design-abi.md, "Devices and partition windows"), so only a
        # row no driver binds a line for carries it: of the ordinary role, which no device
        # kind has, a framebuffer's, or a PCIe bridge's whose node raises none of its own, as
        # QEMU virt's ECAM node does not; a bridge that raises lines, as the BCM2711's, carries
        # its first, which joins its unit (docs/design-platforms.md, "PCIe bridges").
        no_line = %w[ordinary framebuffer configuration].map { |role| device_role(role) }
        if device.fetch('line').zero? && !no_line.include?(device.fetch('role'))
          invalid('a driven device-tree device names no interrupt line', DEVICES_FIELD)
        end
        unless device_path?(device['path'])
          invalid("device-tree device's path is not a node path of at most #{constant('device_path_max')} bytes", DEVICES_FIELD)
        end
        device.slice(*fields)
      end

      # A device-tree row's path, which its device record carries as PATH, the device's name
      # to its driver (docs/design-fiasco.md, "Device records"): a node path of at most the
      # ABI's device_path_max bytes, as erx_boot_device_path_valid accepts it.
      def device_path?(path) = path.is_a?(String) && path.match?(NODE_PATH) && path.bytesize <= constant('device_path_max')

      # A framebuffer row's shape (docs/design-device-tree.md, "The framebuffer record"): a
      # device-tree row at FRAMEBUFFER_PATH for FRAMEBUFFER_COMPATIBLE's node, with no DMA, no
      # line and no flags, whose base and size are its window, whole pages, since the root maps
      # the framebuffer by the page and the tree chooses where in the window it lies.
      def check_framebuffer(device)
        unless device_tree?(device) && device['path'] == FRAMEBUFFER_PATH && device['compatible'] == FRAMEBUFFER_COMPATIBLE
          invalid("a framebuffer row names #{FRAMEBUFFER_PATH} and #{FRAMEBUFFER_COMPATIBLE}", DEVICES_FIELD)
        end
        unless device.fetch('dma') == member('mf_dma', 'none') && device.fetch('line').zero? && device.fetch('flags').zero?
          invalid('a framebuffer row has no DMA, line or flags', DEVICES_FIELD)
        end
        page = constant('page_size')
        return if (device.fetch('base') % page).zero? && (device.fetch('size') % page).zero?

        invalid('a framebuffer window is whole pages', DEVICES_FIELD)
      end

      # Property 1 for a framebuffer's window: the root maps for the window's holder whatever
      # pages of it the firmware's tree names, so a window that meets another device-tree
      # device's register window of the record, placed or not, would let the tree hand that
      # holder another device's registers, and one that meets the record's RAM would let it
      # hand over memory the root allocates. Every framebuffer row of the record is checked,
      # placed or not, so a wrong window fails before a manifest places it. Windows are
      # half-open ranges, [base, limit).
      def check_framebuffer_windows(devices, ram_ranges)
        framebuffer = device_role('framebuffer')
        devices.select { |device| device.fetch('role') == framebuffer }.each do |row|
          check_framebuffer(row)
          base = row.fetch('base')
          limit = base + row.fetch('size')
          invalid('a framebuffer window meets the platform\'s RAM', 'devices.base') if RamRanges.meets?(ram_ranges, base, limit)
          devices.each do |device|
            next if device.fetch('role') == framebuffer || !device_tree?(device)
            next unless device.fetch('base') < limit && base < device.fetch('base') + device.fetch('size')

            invalid("a framebuffer window meets #{device['path']}'s registers", 'devices.base')
          end
        end
      end

      # The frequency in hertz of the clock a device's driver divides rates from, the first
      # entry of its device-tree node's `clocks` (docs/design-abi.md, "Devices and partition
      # windows"). Whether a driver reads one is a fact of its device's kind, the clocked
      # column of erx/device_kinds.h, and only the board knows the rate, so a row of a clocked
      # kind carries a positive integer, or 0 beside the clock row that asks the firmware for
      # it, and every other row's is 0, absent or written so. The codec holds the value to the
      # row's 32 bits.
      def device_clock(device)
        clock = device.fetch('clock', 0)
        named = "#{device['compatible']} device #{device['path'].inspect}"
        if clocked?(device) && request_of(device, 'firmware_clock')
          invalid("#{named} carries a clock beside the clock row that asks the firmware for it", DEVICES_FIELD) unless clock == 0
        elsif clocked?(device)
          invalid("#{named} lacks its clock in hertz or a clock row", DEVICES_FIELD) unless clock.is_a?(Integer) && clock.positive?
        else
          invalid("#{named} carries a clock, which no driver of its kind reads", DEVICES_FIELD) unless clock == 0
        end
        clock
      end

      # A device row's power line times (docs/design-bluetooth.md, "The power line"): the off
      # and on milliseconds of the power row naming the device, 0 and 0 for a device no power
      # row names. firmware_requests checks the row and refuses a time that is not positive;
      # erx_mf_device's u16 fields bound it, so the codec refuses a time they cannot hold.
      def device_power(device)
        row = request_of(device, 'power_line')
        row ? row.values_at('off_ms', 'on_ms') : [0, 0]
      end

      # The record's firmware request with key that names device, nil for none.
      def request_of(device, key)
        Array(@record.fetch('firmware_requests', [])).find do |request|
          request.is_a?(Hash) && request.key?(key) && request['device'] == device['path']
        end
      end

      # Whether device, a read row, is of a kind whose row carries a clock: a kind of its
      # role and compatible string, as the root and the domain library match them.
      def clocked?(device)
        @device_kinds.any? do |kind|
          kind.fetch('clocked') && kind.fetch('compatible') == device['compatible'] &&
            device_role(kind.fetch('role')) == device['role']
        end
      end

      # The record's firmware requests (docs/design-abi.md, "Devices and partition windows";
      # docs/design-bluetooth.md, "The power line"), in the record's order. A request row is
      # a unique name, the node path of a device of the record, a tag of vc_property.txt's
      # closed set fw_tag and its arguments, as many words as the tag's request: a
      # notify_xhci_reset row names a PCIe bridge, and its one word is one place's address,
      # bus << 20 | device << 15 | function << 12; a set_gpio_state row is refused, since that
      # tag's rows come only from a power row. A power row names a UART device of the record,
      # which no other row names, a power line of the closed set fw_power_line and its off
      # and on times in milliseconds, which the line service waits; it becomes the device's
      # rows, one per phase of the closed set fw_power_phase at the phase's value, each
      # set_gpio_state with the line's pin and its state in that phase, named after the line
      # (bt_power gives bt_off and bt_on). A clock row names a device of the record of a
      # clocked kind, which no other row names, and a firmware clock of the closed set
      # fw_device_clock; it becomes the device's one row, get_clock_rate with the clock's id,
      # named after the clock (emmc gives emmc_clock), which the root's start sends
      # (docs/design-board-sensors.md, "Device clocks"). Every row carries vc_row_words
      # argument words, 0 past the tag's request. The manifest check packs a device's rows
      # when it places the device, so a row's index among its device's rows is the record's.
      def firmware_requests(devices)
        rows = @record.fetch('firmware_requests', [])
        invalid('the platform\'s firmware_requests is not a list', FIRMWARE_FIELD) unless rows.is_a?(Array)
        roster = devices.to_h { |device| [device['path'], device] }
        expanded = rows.flat_map { |row| firmware_rows(row, roster) }
        named = rows.map { |row| row.fetch('device') }
        rows.select { |row| row.key?('power_line') || row.key?('firmware_clock') }.each do |row|
          invalid("the power or clock row's device #{row.fetch('device')} is named by another firmware request", FIRMWARE_FIELD) unless
            named.count(row.fetch('device')) == 1
        end
        names = expanded.map { |row| row.fetch('name') }
        invalid('two firmware requests share a name', FIRMWARE_FIELD) unless names.uniq.size == names.size
        expanded.map(&:freeze).freeze
      end

      # One record row's rows, each a name, a device path, a tag and vc_row_words argument words.
      def firmware_rows(row, roster)
        invalid('a firmware request is not an object', FIRMWARE_FIELD) unless row.is_a?(Hash)
        case row.keys.sort
        when FIRMWARE_REQUEST_FIELDS then [firmware_request_row(row, roster)]
        when FIRMWARE_POWER_FIELDS then firmware_power_rows(row, roster)
        when FIRMWARE_CLOCK_FIELDS then [firmware_clock_row(row, roster)]
        else invalid("a firmware request is neither a request row (#{FIRMWARE_REQUEST_FIELDS.join(', ')}), " \
                     "a power row (#{FIRMWARE_POWER_FIELDS.join(', ')}) nor a clock row (#{FIRMWARE_CLOCK_FIELDS.join(', ')})", FIRMWARE_FIELD)
        end
      end

      def firmware_request_row(row, roster)
        name, path, tag, arguments = row.values_at('name', 'device', 'tag', 'arguments')
        unless name.is_a?(String) && name.match?(Manifest::Frontend::IDENTIFIER) && arguments.is_a?(Array) &&
               firmware_record_row?(tag, roster[path], arguments)
          invalid('a firmware request is not a name, a tag of fw_tag a record row may name (notify_xhci_reset), ' \
                  "the PCIe bridge of the platform's roster it notifies and the address of one of the bridge's places", FIRMWARE_FIELD)
        end
        { 'name' => name, 'device' => path, 'tag' => tag, 'arguments' => firmware_words(tag, arguments) }
      end

      # Whether a record row may send tag to device with arguments: only notify_xhci_reset, to
      # a PCIe bridge, for one of its places. set_gpio_state's rows come only from a power row,
      # and any other word is no tag of fw_tag.
      def firmware_record_row?(tag, device, arguments)
        case tag
        when 'notify_xhci_reset'
          !device.nil? && pcie_bridge?(device) && arguments.size == firmware_request_words(tag) &&
            place_addresses(device).include?(arguments.first)
        else false
        end
      end

      # A clock row's one row: a device of a clocked kind asks for its firmware clock's configured
      # rate, so the root writes it into the device's record (device_clock refuses a rate beside it).
      def firmware_clock_row(row, roster)
        clock, path = row.values_at('firmware_clock', 'device')
        clocks = CODEC.schema.types.fetch('fw_device_clock').members
        device = roster[path]
        unless clocks.key?(clock) && device && device_tree?(device) && clocked?(device)
          invalid("a clock row is not a firmware clock of fw_device_clock (#{clocks.keys.join(', ')}) " \
                  "and a device of the platform's roster whose kind is clocked", FIRMWARE_FIELD)
        end
        { 'name' => "#{clock}_clock", 'device' => path, 'tag' => 'get_clock_rate',
          'arguments' => firmware_words('get_clock_rate', [clocks.fetch(clock)]) }
      end

      # A power line's two rows. Its pin word is never 0, so a buffer the firmware left
      # untouched, which keeps the pin, is never read as performed (erx_vc_answer).
      def firmware_power_rows(row, roster)
        line, path, off_ms, on_ms = row.values_at('power_line', 'device', 'off_ms', 'on_ms')
        lines = CODEC.schema.types.fetch('fw_power_line').members
        device = roster[path]
        unless lines.key?(line) && device && device_tree?(device) && device.fetch('role') == device_role('uart') &&
               [off_ms, on_ms].all? { |ms| ms.is_a?(Integer) && ms.positive? }
          invalid("a power row is not a power line of fw_power_line (#{lines.keys.join(', ')}), " \
                  "a UART of the platform's roster and positive off and on times in milliseconds", FIRMWARE_FIELD)
        end
        pin = constant("vc_#{line}_pin")
        invalid("the power line #{line} has pin word 0, which an untouched buffer would read as performed", FIRMWARE_FIELD) if pin.zero?
        stem = line.delete_suffix('_power')
        phases = CODEC.schema.types.fetch('fw_power_phase').members.sort_by { |_phase, value| value }
        unless phases.each_with_index.all? { |(_phase, value), index| value == index }
          invalid("fw_power_phase's values are not 0 and up, so a phase's row cannot sit at its value", FIRMWARE_FIELD)
        end
        phases.map do |state, _value|
          { 'name' => "#{stem}_#{state}", 'device' => path, 'tag' => 'set_gpio_state',
            'arguments' => firmware_words('set_gpio_state', [pin, constant("vc_#{line}_#{state}")]) }
        end
      end

      # The words of a tag's request (abi/formats/vc_property.txt).
      def firmware_request_words(tag) = constant("vc_#{tag}_request") / 4

      # A row's argument words as the manifest record carries them, vc_row_words of them, 0 past
      # the tag's request; a tag whose request is longer than a row carries is refused.
      def firmware_words(tag, arguments)
        row_words = constant('vc_row_words')
        invalid("the tag #{tag} has a longer request than a firmware request row carries", FIRMWARE_FIELD) if
          firmware_request_words(tag) > row_words
        Array.new(row_words) { |at| arguments.fetch(at, 0) }
      end

      # The addresses NOTIFY_XHCI_RESET names for a bridge's listed places.
      def place_addresses(bridge)
        bridge.fetch('places').map { |place| (place.fetch('bus') << 20) | (place.fetch('device') << 15) | (place.fetch('function') << 12) }
      end

      # The record's CPU clocks (docs/design-frequency.md, "CPU clocks and levels"), in the
      # record's order: each a name, the firmware clock of the closed set fw_cpu_clock that
      # sets it, its levels in megahertz, its sustained level and, optionally, cpus, a mask
      # of the CPUs it covers, the platform's cpuset when absent; each a CpuClock whose rows
      # are named apart from every firmware request's. Each refusal names what it prevents.
      def cpu_clocks(cpuset, firmware)
        clocks = @record.fetch('cpu_clocks', [])
        invalid('the platform\'s cpu_clocks is not a list', CPU_CLOCK_FIELD) unless clocks.is_a?(Array)
        checked = clocks.each_with_object([]) { |clock, out| out << cpu_clock(clock, cpuset, out) }
        names = (firmware + checked.flat_map(&:rows)).map { |row| row.fetch('name') }
        invalid('a CPU clock\'s level row shares a name with another firmware request', CPU_CLOCK_FIELD) unless names.uniq.size == names.size
        checked.freeze
      end

      # One clock, checked against the clocks before it.
      def cpu_clock(clock, cpuset, before)
        invalid("a CPU clock is not an object of #{CPU_CLOCK_REQUIRED.join(', ')} and optionally cpus", CPU_CLOCK_FIELD) unless
          clock.is_a?(Hash) && (clock.keys - CPU_CLOCK_KEYS).empty? && (CPU_CLOCK_REQUIRED - clock.keys).empty?
        name, control, levels, sustained = clock.values_at('name', 'firmware_clock', 'levels', 'sustained')
        cpus = clock.fetch('cpus', cpuset)
        controls = CODEC.schema.types.fetch('fw_cpu_clock').members
        invalid('a CPU clock\'s name is not an identifier', CPU_CLOCK_FIELD) unless name.is_a?(String) && name.match?(Manifest::Frontend::IDENTIFIER)
        invalid("two CPU clocks are named #{name}", CPU_CLOCK_FIELD) if before.any? { |other| other.name == name }
        # "Lowest" and "highest" are the list's ends, and the service orders levels by it.
        unless levels.is_a?(Array) && !levels.empty? && levels.all? { |level| level.is_a?(Integer) && level.positive? } &&
               levels.each_cons(2).all? { |lower, higher| lower < higher }
          invalid("the CPU clock #{name}'s levels are not an ascending list of distinct positive levels", CPU_CLOCK_FIELD)
        end
        # The service's floor names a level.
        invalid("the CPU clock #{name}'s sustained level is not one of its levels", CPU_CLOCK_FIELD) unless levels.include?(sustained)
        # Only a clock that no device divides is ever set.
        invalid("the CPU clock #{name}'s firmware_clock is not a clock of fw_cpu_clock (#{controls.keys.join(', ')})", CPU_CLOCK_FIELD) unless
          controls.key?(control)
        # The request's rate is one word of hertz.
        invalid("the CPU clock #{name}'s level #{levels.last} is past one word of hertz", CPU_CLOCK_FIELD) if levels.last * MHZ > 0xffff_ffff
        # One level in force for each CPU.
        unless cpus.is_a?(Integer) && cpus.positive? && (cpus & ~cpuset).zero? && before.none? { |other| (other.cpus & cpus).nonzero? }
          invalid("the CPU clock #{name}'s CPUs are not a nonempty part of the platform's cpuset that no other clock covers", CPU_CLOCK_FIELD)
        end
        id = controls.fetch(control)
        rows = levels.map do |level|
          { 'name' => "#{name}_#{level}", 'device' => nil, 'tag' => 'set_clock_rate',
            'arguments' => firmware_words('set_clock_rate', [id, level * MHZ, constant('vc_set_clock_rate_skip_turbo')]) }.freeze
        end
        CpuClock.new(name: name, cpus: cpus, firmware_clock: control, control: id, levels: levels.freeze, sustained: sustained,
                     rows: rows.freeze)
      end

      # The record's pin table (PinTable), read before anything else of the record, as its
      # own reader refuses it.
      def pin_table
        PinTable.read(@record)
      rescue Error => e
        raise Error, "pins: #{e.message}"
      end

      # table, whose every controller entry's devices are device-tree rows of the record,
      # since the manifest check finds a controller's register page by its row.
      def pins(table, units)
        devices = units.flat_map(&:devices)
        table&.controllers&.each do |entry|
          entry.devices.each do |path|
            row = devices.find { |device| device['path'] == path } ||
                  invalid("pin controller #{path} is no device of the checked platform", 'context.platform.pins')
            invalid("pin controller #{path.inspect} is no device-tree row", 'context.platform.pins') unless device_tree?(row)
          end
        end
        table
      end
    end
    private_constant :Reader
  end
end
