# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require_relative 'build_kind'
require_relative 'device_kinds'
require_relative 'gatt_decl'
require_relative 'manifest_frontend'
require_relative 'platform_record'

module Erx
  module Manifest
    # A deep, frozen copy of the build's context, string keys in sorted order, so nothing
    # the build changes after making the context changes what was checked.
    module Snapshot
      module_function

      def copy(value, depth: 0)
        raise Invalid.new('context nesting exceeds 64', field: 'context.input') if depth > 64
        case value
        when Hash
          unless value.keys.all? { |key| key.is_a?(String) }
            raise Invalid.new('context keys must be strings', field: 'context.input')
          end
          value.sort_by { |key, _item| key.b }.to_h do |key, item|
            [key.dup.freeze, copy(item, depth: depth + 1)]
          end.freeze
        when Array
          value.map { |item| copy(item, depth: depth + 1) }.freeze
        when String
          value.dup.freeze
        when Integer, TrueClass, FalseClass, NilClass
          value
        when GattDecl::Service, GattDecl::Characteristic, GattDecl::Uuid
          value.class.new(**value.to_h.transform_values { |item| copy(item, depth: depth + 1) })
        else
          raise Invalid.new('context contains an unsupported value', field: 'context.input')
        end
      end
    end

    # Context is supplied by the build's checked artifact/platform boundaries,
    # never read from configuration text. Its platform is the record read once
    # (PlatformRecord.read), so a record that breaks one of its own rules is refused here,
    # before any manifest is checked against it, and the check takes its values. Its catalog includes the
    # reserved manifest and NOTICES rows before any numeric entry index is assigned. Its
    # device_kinds are the rows of erx/device_kinds.h's two tables, each a hash of role,
    # compatible, role_word, peripheral and clocked (DeviceKinds.context_rows). Its
    # development_key is the public half of the builder's development package key, or
    # nil: never a manifest row, so no board source can name it, and the check accepts it
    # only in a development build (docs/design-packaging.md, "The SDK"). Its gatt_services
    # are the services abi/gatt declares (GattDecl.services), whose names a ble
    # grant's services are drawn from (check_ble_grants).
    class Context
      attr_reader :build_kind, :platform, :catalog, :root_entry, :artifacts,
                  :provenance, :device_kinds, :gatt_services, :development_key

      def initialize(build_kind:, platform:, catalog:, root_entry:, artifacts:,
                     provenance:, device_kinds:, gatt_services:, development_key: nil)
        build_kind = BuildKind.fetch(build_kind)
        unless platform.is_a?(Hash) && catalog.is_a?(Array) && artifacts.is_a?(Hash) &&
               provenance.is_a?(Array) && root_entry.is_a?(Integer) && root_entry.between?(0, catalog.size - 1) &&
               device_kinds.is_a?(Array) && !device_kinds.empty? && device_kinds.all? { |kind| device_kind?(kind) } &&
               gatt_services.is_a?(Array) && gatt_services.all?(GattDecl::Service) &&
               artifacts.values.all? { |artifact| started_recorded?(artifact) }
          raise Invalid.new('incomplete checked context', field: 'context.input')
        end
        unless development_key.nil? || (development_key.is_a?(String) && BuildKind.development?(build_kind))
          raise Invalid.new('only a development build trusts a development package key', field: 'context.development_key')
        end
        notices = provenance.map do |record|
          unless record.is_a?(Hash)
            raise Invalid.new('invalid provenance record', field: 'context.provenance')
          end
          normalized = record.reject { |key, _value| key == 'notice' }
          if record.key?('notice')
            notice = record.fetch('notice')
            unless notice.is_a?(String)
              raise Invalid.new('notice must be bytes', field: 'context.provenance')
            end
            normalized = normalized.merge('notice_sha256' => Digest::SHA256.hexdigest(notice))
          end
          normalized
        end
        @build_kind = build_kind
        @catalog = Snapshot.copy(catalog)
        @root_entry = root_entry
        @artifacts = Snapshot.copy(artifacts)
        @provenance = Snapshot.copy(notices)
        @device_kinds = Snapshot.copy(device_kinds)
        @platform = PlatformRecord.read(Snapshot.copy(platform), device_kinds: @device_kinds)
        @gatt_services = Snapshot.copy(gatt_services)
        @development_key = development_key&.b&.freeze
        validate_catalog_shape
        freeze
      end

      private

      # A kind row's fields, DeviceKinds::Kind's members by name (DeviceKinds.context_rows).
      DEVICE_KIND_FIELDS = DeviceKinds::Kind.members.map(&:to_s).sort.freeze

      def device_kind?(kind)
        kind.is_a?(Hash) && kind.keys.sort == DEVICE_KIND_FIELDS && [true, false].include?(kind['clocked']) &&
          kind.values_at('compatible', 'peripheral', 'role', 'role_word').all?(String)
      end

      # Whether an artifact that is a domain release's boot script records the
      # applications the script starts (ReleaseFiles.domain_artifacts), which property 18
      # reads; an artifact of another kind records none.
      def started_recorded?(artifact)
        !(artifact.is_a?(Hash) && artifact['kind'] == 'release') ||
          (artifact['started'].is_a?(Array) && artifact['started'].all?(String))
      end

      def validate_catalog_shape
        previous = nil
        @catalog.each do |row|
          unless row.is_a?(Hash) && (row.keys - %w[path kind flags source image]).empty? &&
                 row['path'].is_a?(String) && row['kind'].is_a?(Integer) &&
                 row['flags'].is_a?(Integer) && row['source'].is_a?(Hash)
            raise Invalid.new('invalid catalog row', field: 'context.catalog')
          end
          path = row.fetch('path').b
          if previous && previous >= path
            raise Invalid.new('catalog paths must ascend strictly', field: 'context.catalog')
          end
          previous = path
          source = row.fetch('source')
          case source['kind']
          when 'artifact'
            unless source.keys.sort == %w[id kind sha256] && source['id'].is_a?(String) &&
                   source['sha256'].is_a?(String) && source['sha256'].match?(/\A[0-9a-f]{64}\z/)
              raise Invalid.new('invalid artifact identity', field: 'context.catalog.source')
            end
          when 'generated'
            unless source.keys.sort == %w[kind producer] && %w[manifest notices].include?(source['producer'])
              raise Invalid.new('unknown generated artifact', field: 'context.catalog.source')
            end
          when 'directory'
            unless source.keys == %w[kind]
              raise Invalid.new('invalid empty directory', field: 'context.catalog.source')
            end
          else
            raise Invalid.new('unknown catalog origin', field: 'context.catalog.source')
          end
        end
      end
    end
  end
end
