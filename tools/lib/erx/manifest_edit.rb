# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi'
require_relative 'error'
require_relative 'manifest'
require_relative 'platform_record'
require_relative 'structural_pack'
require_relative 'manifest_args'

module Erx
  module Manifest
    # How a harness changes a manifest: a number of a named record read, grown or set, the
    # record a reference names read (referenced), a reference pointed elsewhere, a named record copied under another
    # name (copy), named records taken out (without), a facet's parameter
    # taken out (without_parameter) or added (with_parameter), root_memory grown by what an edit adds to the principals' memory (rooted), the session templates taken out (without_sessions), the apps row taken out with the room it took
    # (without_apps), or a configured domain taken out with the records only it uses
    # (without_domain). Each reads the text with the manifest's own
    # reader (Frontend.read), changes the records it read, and writes them with its one
    # printer (Frontend.render), so an edit reaches a field only through its record and
    # the result is a manifest the reader takes, but its comments are gone. A record is
    # named by its first line, "machine", "principal system" or "limits display"; one
    # that is not there, a field it does not have, or a value of another form than the
    # edit's is refused, and so is a removal that leaves a record naming one it took, so
    # an edit is never silently lost. The one exception: set states a field the record
    # leaves out where its kind may leave it out.
    module Edit
      module_function

      # text with each [record, field] of growth grown by its number; a negative number
      # shrinks it.
      def grow(text, growth) = Frontend.render(grown(Frontend.read(text), growth))

      # text with each [record, field] of values set to its number. A field the record
      # leaves out is stated only where its kind may leave it out (Frontend::OPTIONAL), as
      # the website's machine states its boot timeout (InteractiveBoot).
      def set(text, values)
        Frontend.render(changed(Frontend.read(text), values) do |record, field, given|
          settable!(record, field)
          given
        end)
      end

      # text with the quoted args of the record named record followed by words, as the
      # typed set adds its guests' directory to root's session's code path.
      def with_args(text, record:, words:)
        source = Frontend.read(text)
        found = named(source, record)
        token = ABI::Token.new(value: [found.string('args'), *words].join(' ').freeze, quoted: true).freeze
        Frontend.render(replaced(source, found, with_field(found, 'args', token)))
      end

      # The number of field in the record named record.
      def value(text, record:, field:) = named(Frontend.read(text), record).decimal(field)

      # after, an edit of before, followed by rows as written, with root_memory before's
      # grown by what the edit and rows add to what root_memory holds before the apps
      # row, as the packer derives it (root_memory's held): the principals' memory with
      # the record lanes and whole pages the packer adds, and the devices' memory; a
      # negative sum shrinks it. So a harness that adds a principal, a domain, a
      # connection, a device or room in a quota, or changes the limits they take, never
      # states their memory, and the apps row's remainder stays what before's was, or
      # grows to the apps row's floor where the edit raises it (a template's limits
      # grown), root_memory then the least the check admits (root_memory's least). Each
      # of before and after + rows is a manifest the check admits but for a short
      # root_memory.
      def rooted(before, after, rows: '')
        grown = root_memory(after + rows)
        root = value(before, record: 'machine', field: 'root_memory') + grown.held - root_memory(before).held
        set(after, { %w[machine root_memory] => [root, grown.least].max }) + rows
      end

      # text's figures of property 4 by the packer's own check (Manifest.root_memory):
      # what its root_memory holds before the apps row and the least root_memory the
      # check admits, admitted for platform, a machine's record, or else the record of
      # the platform text's machine record names, over a structural archive of the
      # releases text names (StructuralPack.archive_arguments): no figure the check
      # derives memory from is the archive's, and the image's own pack checks the real
      # archive. The check refuses a root_memory beyond the RAM it is given, so a manifest
      # grown for a machine larger than its platform's record (PosixBench.machine) is
      # taken on that machine's record.
      def root_memory(text, platform: nil)
        with_check_context(text, platform: platform) { |codec, context| Manifest.root_memory(source: text, codec: codec, context: context) }
      end

      def with_check_context(text, platform: nil)
        root = File.expand_path('../../..', __dir__)
        codec = ABI::Codec.new(ABI::Generator.plan(root: root).schema)
        platform ||= PlatformRecord.file(root: root, name: Frontend.read(text).machine.string('platform'))
        arguments = StructuralPack.archive_arguments(codec, root: root, boots: Manifest.release_names(source: text))
        yield codec, Context.new(**arguments, platform: platform)
      end

      # The record that field of the record named record refers to, such as the share
      # that "principal system"'s grant names.
      def referenced(text, record:, field:)
        source = Frontend.read(text)
        defined_by(source.records.values.flatten, named(source, record).reference(field))
      end

      # text with field of the record named record, which must be the one reference
      # from, made the reference to: an edit of a row that no longer reads from is
      # refused rather than applied to whatever it reads now.
      def repoint(text, record:, field:, from:, to:)
        source = Frontend.read(text)
        found = named(source, record)
        raise Error, "the manifest's #{record} #{field} is #{found.reference(field)}, not #{from}" unless
          found.reference(field) == from

        token = ABI::Token.new(value: to.dup.freeze, quoted: false).freeze
        Frontend.render(replaced(source, found, with_field(found, field, token)))
      end

      # text with the named record named record copied as one of the same kind called
      # name, which no record of that kind is yet: what repoint then points one row at, so
      # an edit of the copy changes that row alone and every other row that names the
      # record keeps reading it. The machine, a directive and a name the reader would not
      # read back as that record's are refused.
      def copy(text, record:, name:)
        source = Frontend.read(text)
        found = named(source, record)
        raise Error, "the manifest's #{found.header} record has no name to copy it under another" if
          found.equal?(source.machine) || found.name.nil?

        siblings = source.records.fetch(found.kind)
        raise Error, "the manifest already has a #{found.kind} #{name} record" if siblings.any? { |each| each.name == name }

        copied = Record.new(**found.to_h, name: name.dup.freeze).freeze
        records = source.records.merge(found.kind => [*siblings, copied].freeze).freeze
        Frontend.render(Source.new(**source.to_h, records: records).freeze).tap do |rendered|
          named(Frontend.read(rendered), "#{found.kind} #{name}")
        rescue Error
          raise Error, "#{name.inspect} is no name a #{found.kind} record can take"
        end
      end

      # text without the records records names, each by its first line ("domain network",
      # "unit net"); nothing else changes, so what they took of a budget stays counted.
      def without(text, records)
        source = Frontend.read(text)
        Frontend.render(removed(source, records.map { |name| named(source, name) }))
      end

      # text with the parameter key of the facet named record taken out, which the facet
      # must set, so an edit of a row that no longer sets it is refused rather than lost.
      def without_parameter(text, record:, key:)
        source = Frontend.read(text)
        found = named(source, record)
        kept = found.parameters.reject { |name, _value| name.value == key }
        raise Error, "the manifest's #{record} sets no parameter #{key}" if kept.size == found.parameters.size

        Frontend.render(replaced(source, found, Record.new(**found.to_h, parameters: kept.freeze).freeze))
      end

      # text with the facet named record setting parameter key to the quoted value too,
      # after the parameters it sets, as a ble grant names one more service; one it sets
      # already is refused, so a second edit of the same row is not silently a no-op.
      def with_parameter(text, record:, key:, value:)
        source = Frontend.read(text)
        found = named(source, record)
        raise Error, "the manifest's #{record} sets parameter #{key} #{value.inspect} already" if
          found.parameters.any? { |tokens| tokens.map(&:value) == [key, value] }

        tokens = [ABI::Token.new(value: key.dup.freeze, quoted: false).freeze,
                  ABI::Token.new(value: value.dup.freeze, quoted: true).freeze].freeze
        Frontend.render(replaced(source, found, Record.new(**found.to_h, parameters: [*found.parameters, tokens].freeze).freeze))
      end

      # text with no session template: every session record, every facet granted to one,
      # which would name a template no longer there, and every start row, which starts
      # its principal's template (a start record and a session template both name their
      # principal by the record's name).
      def without_sessions(text)
        source = Frontend.read(text)
        sessions = source.records.fetch('session', [])
        facets = source.records.fetch('facet', []).select do |facet|
          sessions.any? { |session| facet.reference('grantee') == reference_of(session) }
        end
        starts = source.records.fetch('start', []).select { |start| sessions.any? { |session| session.name == start.name } }
        Frontend.render(removed(source, sessions + facets + starts))
      end

      # text without the configured domain called name, as if it had never been written in.
      #
      # Taken out: the domain's record; the units and windows it holds, and every drive
      # window that lies on a device of a unit it holds, another domain's too; the services it
      # serves, each with its display record and the facets that grant it, to the system
      # domain, to root's template or to another configured domain; every facet that grants
      # it a service, whether the system domain or another domain serves it; its jit line;
      # and its limits, then the share and runtime limits they name, each unless a record
      # left in still names it (limits first, so limits another domain keeps keep their
      # share too). A window takes no budget, so it gives back no room.
      #
      # Given back, where the manifest reckons the room: the machine loses the domain's
      # limits' memory and outer budget, which its principal's derived memory held, and its units'
      # DMA memory from root_memory (each a device's dma_memory in units, the platform
      # record's units, which the domain library charges to the system's budget) and one
      # domain from max_domains. A configured domain takes no place in its principal's
      # domains quota, and the connections it made leave room in the quotas that held
      # them, which the build's count (property 20) admits, as it derives max_connections.
      #
      # Refused: a domain that is not there; one whose service another principal's
      # template is granted; a removal that
      # leaves a record naming a record it took out (an introduction, a start row on its
      # display); and a unit placed on no unit of units.
      def without_domain(text, name, units:)
        source = Frontend.read(text)
        all = source.records.values.flatten
        domain = defined_by(all, "@domain.#{name}")
        limits = defined_by(all, domain.reference('limits'))
        held = all.select { |record| %w[unit window service].include?(record.kind) && names?(record, reference_of(domain)) }
        on_units = windows_on(all, held.select { |record| record.kind == 'unit' }, units)
                   .select { |window| window.reference('role') == 'drive' }
        services = held.select { |record| record.kind == 'service' }
        facets = all.select { |record| record.kind == 'facet' && services.any? { |service| names?(record, reference_of(service)) } }
        displays = all.select { |record| record.kind == 'display' && services.any? { |service| service.name == record.name } }
        peers = facets.select { |facet| facet.reference('grantee').start_with?('@domain.') }
        foreign = (facets - peers).find { |facet| !%w[system @session.system].include?(facet.reference('grantee')) }
        raise Error, "domain #{name}'s service is granted by facet #{foreign.name}, not to the system domain or root" if foreign

        held_facets = all.select { |record| record.kind == 'facet' && record.reference('grantee') == reference_of(domain) }

        definitions = [limits, defined_by(all, limits.reference('grant')), defined_by(all, limits.reference('runtime_limits'))]
        remaining = removed(source, with_unused_definitions([source.machine, *all], [domain, *held, *on_units, *facets, *held_facets, *displays].uniq, definitions))

        budget = %w[memory outer].sum { |field| limits.decimal(field) }
        dma = held.select { |record| record.kind == 'unit' }.sum { |unit| unit_dma(unit, units) }
        changes = { %w[machine root_memory] => -(budget + dma),
                    %w[machine max_domains] => -1 }
        Frontend.render(grown(remaining, changes))
      end

      # text with the platform unit key of units placed on holder and root_memory grown by
      # the unit's DMA memory, as the manifest check counts it: the inverse of what
      # without_domain does for each unit it takes out. Refused: a key units has no unit of.
      def with_unit(text, key, holder:, units:)
        record = "unit #{key}\n  placement \"#{key}\"\n  holder #{holder}\n"
        unit = Frontend.records(record, path: 'with_unit').first
        grow(text, { %w[machine root_memory] => unit_dma(unit, units) }) + record
      end

      # text with the manifest's unit named unit placed on the platform unit key to of
      # units instead of its own, every window and image on the old unit's device naming
      # to's device instead, and root_memory grown by the difference of their DMA memory:
      # the same holder driving the same kind of device at another place, as an image whose
      # manifest gives a device as a PCI function where another's gives its virtio-mmio
      # transport (docs/design-virtio-pci.md, "Virtio-mmio beside it"). A configured
      # domain moved onto a PCI function from a device that is none holds one pci device
      # more, and so its pci facet (with_pci_device). Refused: a unit the manifest has no
      # record of, a key units has no unit of, and a platform unit of other than one device.
      def moved_unit(text, unit, to:, units:)
        source = Frontend.read(text)
        record = named(source, "unit #{unit}")
        target = units.find { |row| row.key == to } or raise Error, "the platform has no unit #{to.inspect}"
        origin = platform_unit(record, units)
        from, onto = [origin, target].map(&method(:device_names))
        raise Error, "the manifest's unit #{unit} moves only from one device to one device" unless [from, onto].all?(&:one?)

        quoted = ->(value) { ABI::Token.new(value: value.dup.freeze, quoted: true).freeze }
        placed = replaced(source, record, with_field(record, 'placement', quoted.call(to)))
        on_device = placed.records.values.flatten.select do |each|
          %w[window image].include?(each.kind) && each.string('device') == from.first
        end
        moved = on_device.reduce(placed) { |current, each| replaced(current, each, with_field(each, 'device', quoted.call(onto.first))) }
        growth = platform_dma(target) - unit_dma(record, units)
        holder = record.reference('holder')
        moves_onto_pci = holder.start_with?('@domain.') && pci_function?(target) && !pci_function?(origin)
        resized = grown(moved, { %w[machine root_memory] => growth })
        Frontend.render(moves_onto_pci ? with_pci_device(resized, holder) : resized)
      end

      # source with the configured domain holder holding one pci device more, which the
      # manifest check pairs with a pci facet (check_pcie_parties) whose in_flight is the
      # number of pci devices its grantee holds (docs/design-pcie.md, "The manifest"):
      # holder's pci facet with in_flight grown by one. A holder without one takes a copy
      # of the manifest's first pci facet, granted to holder with in_flight 1 and the same
      # facet name, which drivers look up (erx_pci). Its source alias is the holder's name
      # and pci, as development.txt names a second facet of one name (facet data_session,
      # name "data"). Refused: a manifest with no pci facet to copy.
      def with_pci_device(source, holder)
        all = source.records.values.flatten
        service = all.find { |each| each.kind == 'service' && each.reference('interface') == 'pci' } or
          raise Error, 'the manifest has no service of interface pci'
        facets = all.select { |each| each.kind == 'facet' && each.reference('service') == reference_of(service) }
        held = facets.find { |facet| facet.reference('grantee') == holder }
        return grown(source, { [held.header, 'in_flight'] => 1 }) if held

        template = facets.first or raise Error, "the manifest has no pci facet to give #{holder} one like it"
        token = ->(value, quoted) { ABI::Token.new(value: value.dup.freeze, quoted: quoted).freeze }
        name = template.properties.key?('name') ? template.string('name') : template.name
        properties = template.properties.merge('grantee' => [token.call(holder, false)].freeze,
                                               'in_flight' => [token.call('1', false)].freeze,
                                               'name' => [token.call(name, true)].freeze).freeze
        facet = Record.new(**template.to_h, name: "#{holder.delete_prefix('@domain.')}_pci", properties: properties).freeze
        Source.new(**source.to_h, records: source.records.merge('facet' => [*source.records.fetch('facet'), facet].freeze).freeze).freeze
      end

      # Whether platform_unit, a unit of the platform's record, is a PCI function.
      def pci_function?(platform_unit) = platform_unit.devices.all? { |device| pci?(device) }

      # Whether device, a row of a platform unit, is a PCIe function.
      def pci?(device) = device.fetch('selector') == ABI::Generated::CODEC.member('mf_selector', 'pci')

      # text without its apps row, as if it had never been written in, or text itself when
      # it has none (docs/design-packaging.md, "The apps row"). Given back: its max apps
      # from max_domains, each app a principal with a domains quota of one, and from
      # root_memory the least the packer holds for the row (Check#apps_floor), as the
      # app template's limits session record states it: APPS_HELD sessions' memory and
      # outer budget and one ended's outer budget. The packer adds the record lanes to an
      # outer budget, so this gives back no more than the row's remainder, and what the
      # remainder held beyond it stays in root_memory unpromised.
      # The row must state max: what it takes is reckoned from the number written. What
      # the row's services took of their servers stays: a server's limits are shared
      # records, and a site that leaves the server out gives its room back with it.
      def without_apps(text)
        source = Frontend.read(text)
        apps = source.records.fetch('apps', []).first
        return text unless apps

        max = apps.decimal('max')
        memory, outer = %w[memory outer].map { |field| named(source, 'limits session').decimal(field) }
        held = (Manifest::Check::APPS_HELD * (memory + outer)) + outer
        changes = { %w[machine root_memory] => -held, %w[machine max_domains] => -max }
        Frontend.render(grown(removed(source, [apps]), changes))
      end

      # text with its apps row offering service beside the services it offers and gatt as
      # the GATT services apps may handle. A row that offers service already is refused.
      def offering(text, service:, gatt:)
        source = Frontend.read(text)
        apps = named(source, 'apps')
        services = apps.properties.fetch('services', []).map(&:value)
        raise Error, "the manifest's apps row offers #{service} already" if services.include?(service)

        words = ->(names) { names.map { |name| ABI::Token.new(value: name.dup.freeze, quoted: false).freeze }.freeze }
        properties = apps.properties.merge('services' => words.call([*services, service]), 'gatt' => words.call(gatt)).freeze
        offered = replaced(source, apps, Record.new(**apps.to_h, properties: properties).freeze)
        Frontend.render(offered)
      end

      # source with each [record, field] of growth grown by its number.
      def grown(source, growth) = changed(source, growth) { |record, field, added| record.decimal(field) + added }

      # source with each [record, field] of changes replaced by what the block returns for
      # the record, the field and the change's number, changed in order.
      def changed(source, changes)
        changes.reduce(source) do |current, ((name, field), change)|
          record = named(current, name)
          result = yield record, field, change
          raise Error, "the manifest's #{name} #{field} would be #{result}" unless result.is_a?(Integer) && !result.negative?

          token = ABI::Token.new(value: result.to_s.freeze, quoted: false).freeze
          replaced(current, record, with_field(record, field, token))
        end
      end

      # Refuses to set field of record unless the record holds a number there or leaves it
      # out where its kind may (Frontend::OPTIONAL). A stated field's form is the manifest
      # check's to judge, as every other field's is.
      def settable!(record, field)
        return if !record.properties.key?(field) && Frontend::OPTIONAL.fetch(record.kind, []).include?(field)

        record.decimal(field) # raises unless the record holds one decimal number there
      end

      # record with field holding token alone.
      def with_field(record, field, token)
        Record.new(**record.to_h, properties: record.properties.merge(field => [token].freeze).freeze).freeze
      end

      # source with record, which it holds, replaced by replacement in its place.
      def replaced(source, record, replacement)
        return Source.new(**source.to_h, machine: replacement).freeze if record.equal?(source.machine)

        records = source.records.merge(record.kind => source.records.fetch(record.kind).map do |each|
          each.equal?(record) ? replacement : each
        end.freeze)
        Source.new(**source.to_h, records: records.freeze).freeze
      end

      # source without gone, records it holds, and the jit lines that name a domain among
      # them, refused when a record left in names one of
      # them. The machine names records too (system_share, native_limits, ...), and is
      # never taken.
      def removed(source, named_gone)
        raise Error, "the manifest's machine record cannot be taken out" if named_gone.any? { |record| record.equal?(source.machine) }

        # A jit line is part of the domain it names (docs/design-system.md, property 21), so
        # it leaves with its domain, whichever edit takes the domain out.
        jit = source.records.fetch('jit', []).select { |line| named_gone.any? { |each| names?(line, reference_of(each)) } }
        gone = [*named_gone, *jit]
        kept = source.records.values.flatten.reject { |record| gone.any? { |each| each.equal?(record) } }
        [source.machine, *kept].each do |record|
          taken = gone.find { |each| names?(record, reference_of(each)) }
          raise Error, "the manifest's #{record.header} names a record the edit takes out, #{reference_of(taken)}" if taken
        end
        Source.new(version: source.version, machine: source.machine,
                   records: kept.group_by(&:kind).transform_values(&:freeze).freeze).freeze
      end

      # The record of source whose first line is name ("machine", "principal system").
      def named(source, name)
        kind, alias_name = name.split(' ', 2)
        found = kind == 'machine' && alias_name.nil? ? source.machine : source.records.fetch(kind, []).find { |record| record.name == alias_name }
        found or raise Error, "the manifest has no #{name} record"
      end

      # The one record reference (@kind.name) names among records.
      def defined_by(records, reference)
        records.find { |record| reference_of(record) == reference } or
          raise Error, "the manifest has no record #{reference.inspect}"
      end

      # removed with each of definitions that no record outside removed still names.
      def with_unused_definitions(records, removed, definitions)
        definitions.reduce(removed) do |gone, definition|
          others = records.reject { |record| (gone + [definition]).any? { |each| each.equal?(record) } }
          others.any? { |record| names?(record, reference_of(definition)) } ? gone : gone + [definition]
        end
      end

      # How a record names this one in a field: @kind.name.
      def reference_of(record) = "@#{record.kind}.#{record.name}"

      # Whether one of record's unquoted tokens, a field's, a directive's or a facet
      # parameter's, is reference.
      def names?(record, reference)
        [*record.properties.values, *record.parameters].flatten.any? { |token| !token.quoted && token.value == reference }
      end

      # The DMA memory of the platform unit unit is placed on, in bytes.
      def unit_dma(unit, units) = platform_dma(platform_unit(unit, units))

      # The DMA memory of the devices of platform_unit, a PlatformRecord::Unit.
      def platform_dma(platform_unit) = platform_unit.devices.sum { |device| device.fetch('dma_memory') }

      # The unit of units, the platform's, that the manifest's unit is placed on.
      # Refused: a placement units has no unit of.
      def platform_unit(unit, units)
        key = unit.string('placement')
        units.find { |row| row.key == key } or
          raise Error, "the manifest's unit #{unit.name} is placed on #{key.inspect}, which the platform has no unit of"
      end

      # The windows of records that lie on a device of one of the units taken.
      def windows_on(records, taken, units)
        names = taken.flat_map { |unit| device_names(platform_unit(unit, units)) }
        records.select { |record| record.kind == 'window' && names.include?(record.string('device')) }
      end

      # The names windows give the devices of platform_unit (Manifest.device_name).
      # Refused: a device that is neither a device-tree node nor a whole PCIe place.
      def device_names(platform_unit)
        platform_unit.devices.map do |device|
          Manifest.device_name(device, pci: pci?(device)) or
            raise Error, "the platform unit #{platform_unit.key} has a device with no name a window can give"
        end
      end
      private_class_method :changed, :with_field, :replaced, :removed, :named, :defined_by, :with_unused_definitions,
                           :reference_of, :names?, :unit_dma, :platform_dma, :platform_unit, :windows_on, :pci?,
                           :device_names, :with_pci_device, :pci_function?, :root_memory,
                           :with_check_context
    end
  end
end
