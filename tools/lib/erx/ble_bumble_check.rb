# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'json_input'
require_relative 'gatt_decl'

module Erx
  # The verdicts of the Bluetooth board check through Bumble
  # (tools/ble_bumble_check.rb): what the peer, test/bt/board_peer.py, reported,
  # read and checked whole, and the two steps judged here rather than in the peer,
  # because they compare against the declarations: the discovered table against
  # the table erx_gatt_db:build/1 lays out (docs/design-bluetooth.md, "The
  # attribute table"), and the advertised UUIDs against the table's services that
  # say advertise ("Advertising").
  #
  # The peer's lines carry radio input formatted by the peer (hexadecimal values,
  # UUIDs), but are still untrusted text here: they are checked for shape, and a
  # caller prints them only through Erx::Terminal.escape.
  module BleBumbleCheck
    class ResultError < Error; end

    STATUSES = ['passed', 'failed', 'unsupported', 'timed out'].freeze
    # The statuses after which the check exits non-zero.
    FAILING = ['failed', 'timed out'].freeze
    MAX_LINE_BYTES = 65_536
    MAX_LINES = 1024
    MAX_TEXT_BYTES = 512
    # The steps a finished run reports, each once.
    REQUIRED_STEPS = ['scan', 'connect', 'exchange MTU', 'discover', 'pairing request', 'disconnect'].freeze

    Step = Data.define(:name, :status, :detail)
    # A service or characteristic of a table, discovered or expected, with UUIDs
    # spelled as abi/gatt spells them.
    TableService = Data.define(:uuid, :characteristics)
    TableCharacteristic = Data.define(:uuid, :properties, :descriptors)
    # What the peer reported: its steps in order, the advertised UUIDs and the
    # table (each nil when not reached), and whether it finished.
    Report = Data.define(:steps, :advertised, :table, :done)

    module_function

    # The peer's standard output, a JSON object a line, as a Report, or a
    # ResultError naming the first line that is not one of the peer's shapes.
    def read_report(text)
      lines = text.each_line(chomp: true).to_a
      raise ResultError, "the peer printed more than #{MAX_LINES} lines" if lines.size > MAX_LINES

      lines.each_with_index.reduce(Report.new(steps: [], advertised: nil, table: nil, done: false)) do |report, (line, index)|
        raise ResultError, "line #{index + 1} follows the done line" if report.done

        take(report, JsonInput.parse(line, max_bytes: MAX_LINE_BYTES, label: "peer line #{index + 1}"), where: index + 1)
      end
    end

    # The steps to show, in order: the peer's, with the table's and the
    # advertising's verdicts after discovery, then a failed step for each thing
    # the run did not deliver. run_state is the Runner's state of the peer's run.
    def steps(report, run_state:, expected:, advertise:)
      judged = report.steps.flat_map do |step|
        next [step] unless step.name == 'discover'

        [step, *(report.table && table_step(report.table, expected)),
         *(report.advertised && advertised_step(report.advertised, advertise))]
      end
      judged + undelivered(report, run_state)
    end

    # A run that stopped before its done line is one failed step. A finished
    # run must have reported each of REQUIRED_STEPS once, and both facts, and
    # have ended succeeded; each that it did not is a failed step.
    def undelivered(report, run_state)
      unless report.done
        return [failed('peer', "stopped after #{report.steps.last&.name || 'its start'}; its run #{run_state}")]
      end

      REQUIRED_STEPS.reject { |name| report.steps.count { |step| step.name == name } == 1 }
                    .map { |name| failed(name, 'not reported once by a finished run') } +
        [*(report.table ? [] : [failed('table as declared', 'the run reported no table')]),
         *(report.advertised ? [] : [failed('advertised services', 'the run reported no advertised UUIDs')]),
         *(run_state == 'succeeded' ? [] : [failed('peer', "its run #{run_state}")])]
    end
    private_class_method :undelivered

    def failed(name, detail) = Step.new(name: name, status: 'failed', detail: detail)
    private_class_method :failed

    def exit_status(steps) = steps.any? { |step| FAILING.include?(step.status) } ? 1 : 0

    # The declared services (GattDecl::Service) a board serves, by the names its
    # manifest's ble rows give: a board serves only the declarations its grants name.
    def served(declared, names)
      names.map do |name|
        declared.find { |service| service.name == name } or raise Error, "abi/gatt declares no service #{name}"
      end
    end

    # The table the board lays out, given its served services (GattDecl::Service,
    # in the order of their names), and the UUIDs of those that say advertise, from
    # the ABI's gatt_uuid and gatt_property enums. It restates the layout the design gives
    # ("The attribute table") as an oracle independent of erx_gatt_db, not a copy of its code.
    def expected_table(served, schema:)
      uuid = enum(schema, 'gatt_uuid').transform_values { |value| format('%04x', value) }
      property = enum(schema, 'gatt_property')
      fixed = [TableService.new(uuid: uuid.fetch('gap_service'), characteristics: [
                 TableCharacteristic.new(uuid: uuid.fetch('device_name'), properties: property.fetch('read'), descriptors: []),
                 TableCharacteristic.new(uuid: uuid.fetch('appearance'), properties: property.fetch('read'), descriptors: [])
               ]),
               TableService.new(uuid: uuid.fetch('gatt_service'), characteristics: [
                 TableCharacteristic.new(uuid: uuid.fetch('service_changed'), properties: property.fetch('indicate'),
                                         descriptors: [uuid.fetch('client_configuration')])
               ])]
      declared = served.sort_by(&:name).map do |service|
        TableService.new(uuid: spelling(service.uuid), characteristics: service.characteristics.map do |characteristic|
          subscribable = characteristic.access.key?('notify') || characteristic.access.key?('indicate')
          TableCharacteristic.new(uuid: spelling(characteristic.uuid),
                                  properties: characteristic.access.keys.sum { |access| property.fetch(access) },
                                  descriptors: subscribable ? [uuid.fetch('client_configuration')] : [])
        end)
      end
      fixed + declared
    end

    def advertised_uuids(served) = served.select(&:advertise).map { |service| spelling(service.uuid) }

    # The level each served characteristic with a read declares, by the peer's label for
    # it (the service's UUID, a slash, the characteristic's): the one source of what the
    # peer expects a read on a link with no key to answer. A characteristic of the table
    # that abi/gatt does not declare (GAP's, GATT's) has no entry, and reads open.
    def read_levels(served)
      served.flat_map do |service|
        service.characteristics.filter_map do |characteristic|
          [label(service, characteristic), characteristic.access.fetch('read')] if characteristic.access.key?('read')
        end
      end.to_h
    end

    # The peer's label of a characteristic: its service's UUID, a slash, its own.
    def label(service, characteristic) = "#{spelling(service.uuid)}/#{spelling(characteristic.uuid)}"

    # A GattDecl::Uuid as abi/gatt and the peer spell it.
    def spelling(uuid)
      return format('%04x', uuid.value) if uuid.bits == 16

      format('%032x', uuid.value).unpack('a8a4a4a4a12').join('-')
    end

    def table_step(table, expected)
      return Step.new(name: 'table as declared', status: 'passed', detail: "#{table.size} services") if table == expected

      Step.new(name: 'table as declared', status: 'failed', detail: difference(*first_difference(table, expected)))
    end

    # The board advertises exactly the UUIDs of the served services that say advertise.
    def advertised_step(advertised, advertise)
      held = advertised.sort == advertise.sort
      detail = "advertises #{list(advertised)}; the served services that say advertise are #{list(advertise)}"
      Step.new(name: 'advertised services', status: held ? 'passed' : 'failed', detail: detail)
    end

    # The first pair of the two lists, padded with nil to the longer, that differ.
    def first_difference(found, wanted)
      Array.new([found.size, wanted.size].max) { |index| [found[index], wanted[index]] }.find { |pair| pair.first != pair.last }
    end
    private_class_method :first_difference

    def difference(found, wanted)
      unless found && wanted && found.uuid == wanted.uuid
        return "service #{found&.uuid || '(none)'} where the declarations lay out #{wanted&.uuid || '(none)'}"
      end

      have, want = first_difference(found.characteristics, wanted.characteristics)
      "service #{found.uuid}: characteristic #{describe(have)} where the declarations have #{describe(want)}"
    end
    private_class_method :difference

    def describe(characteristic)
      return '(none)' unless characteristic

      format('%s, properties 0x%02x, descriptors %s', characteristic.uuid, characteristic.properties,
             list(characteristic.descriptors))
    end
    private_class_method :describe

    def list(uuids) = uuids.empty? ? 'none' : uuids.join(' ')
    private_class_method :list

    def enum(schema, name) = schema.types.fetch(name).members.to_h
    private_class_method :enum

    def take(report, line, where:)
      case fields(line)
      in { step: String => name, status: String => status, detail: String => detail, **nil }
        raise ResultError, "line #{where}: unknown status" unless STATUSES.include?(status)

        report.with(steps: report.steps + [Step.new(name: text(name, where), status: status, detail: text(detail, where))])
      in { fact: 'advertised', uuids: Array => uuids, **nil }
        raise ResultError, "line #{where} repeats the advertised fact" if report.advertised

        report.with(advertised: uuids.map { |uuid| text(uuid, where) })
      in { fact: 'table', services: Array => services, **nil }
        raise ResultError, "line #{where} repeats the table" if report.table

        report.with(table: services.map { |service| table_service(service, where) })
      in { done: true, **nil }
        report.with(done: true)
      else
        raise ResultError, "line #{where} is not a step, a fact or the done line"
      end
    end
    private_class_method :take

    def table_service(service, where)
      case fields(service)
      in { uuid: String => uuid, characteristics: Array => characteristics, **nil }
        TableService.new(uuid: text(uuid, where), characteristics: characteristics.map do |characteristic|
          case fields(characteristic)
          in { uuid: String => id, properties: Integer => properties, descriptors: Array => descriptors, **nil }
            TableCharacteristic.new(uuid: text(id, where), properties: properties,
                                    descriptors: descriptors.map { |descriptor| text(descriptor, where) })
          else
            raise ResultError, "line #{where}: a characteristic of the table is malformed"
          end
        end)
      else
        raise ResultError, "line #{where}: a service of the table is malformed"
      end
    end
    private_class_method :table_service

    def text(value, where)
      return value if value.is_a?(String) && value.bytesize <= MAX_TEXT_BYTES

      raise ResultError, "line #{where}: a string is not text of at most #{MAX_TEXT_BYTES} bytes"
    end
    private_class_method :text

    # A JSON object with its keys as symbols, for a hash pattern; anything else
    # as it is, which no pattern matches.
    def fields(value) = value.is_a?(Hash) ? value.transform_keys(&:to_sym) : value
    private_class_method :fields
  end
end
