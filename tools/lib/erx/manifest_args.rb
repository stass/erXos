# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'domain_startup'
require_relative 'manifest_frontend'

module Erx
  # What the build reads from a manifest source before the check (the releases its rows
  # name, their argument words) and the words it derives into a domain's arguments.
  module Manifest
    # The artifact names the source's domain rows and session templates give as
    # releases, and the app template's (DomainStartup::APP_TEMPLATE) when the source has
    # an apps row, from which the check derives it, sorted and once each, read before any check so a build can make what
    # they name. A reference of another form names nothing here; the check refuses it
    # (Check#artifact).
    def self.release_names(source:)
      records = Frontend.parse(source).records
      records.values_at('domain', 'session').compact.flatten.filter_map { |record| release_reference(record) }
             .then { |names| records.key?('apps') ? [*names, DomainStartup::APP_TEMPLATE.release] : names }.uniq.sort
    end

    # Each domain row's arguments as words, as the row's args field writes them (Check#words).
    def self.domain_args(source:)
      records = Frontend.parse(source).records
      records.fetch('domain', []).map do |record|
        tokens = record.properties.fetch('args', [])
        tokens.size == 1 && tokens.first.quoted ? tokens.first.value.split(' ') : tokens.map(&:value)
      end
    end

    # The `Key Value` pairs of every `flag Key Value ...` in args, as written: a flag's
    # values run to the next word that begins with a dash, and application_controller
    # takes them in pairs, so a key left without a value is a pair of one.
    def self.application_pairs(args, flag)
      args.each_index.select { |at| args.fetch(at) == flag }.flat_map do |at|
        args.drop(at + 1).take_while { |word| !word.start_with?('-') }.each_slice(2).to_a
      end
    end

    # The values args gives key of the application flag names; a key without one is refused.
    def self.application_values(args, flag:, key:)
      application_pairs(args, flag).select { |pair| pair.first == key }.map do |pair|
        pair.fetch(1) { raise Error, "#{flag} #{key} has no value" }
      end
    end

    # The <name> of a row's `release @artifact.<name>`, nil for a release of another form.
    def self.release_reference(record)
      word(record, 'release')&.then { |value| value.delete_prefix('@artifact.') if value.start_with?('@artifact.') }
    end

    # A record's field when it is one unquoted token, nil when it is anything else.
    def self.word(record, field)
      tokens = record.properties.fetch(field, [])
      tokens.first.value if tokens.size == 1 && !tokens.first.quoted
    end
    private_class_method :release_reference, :word

    # A key the build derives into a row's init arguments, which no row's own words may
    # name: an init flag, or an application key of the application flag names
    # (Check#refuse_derived_keys).
    DerivedKey = Data.define(:flag, :application_key) do
      # The key's words, the derived values follow.
      def words = [flag, *application_key]
    end
    # The declaration of the services a domain serves, an init flag (docs/design-system.md,
    # "The declaration"), and the Bluetooth domain's served GATT set, an application key of
    # erx_bt (Check#bt_services, docs/design-bluetooth.md, "The Bluetooth domain").
    SERVES_KEY = DerivedKey.new(flag: '-erx_serves', application_key: nil)
    BT_SERVICES_KEY = DerivedKey.new(flag: '-erx_bt', application_key: 'services')
    DERIVED_KEYS = [SERVES_KEY, BT_SERVICES_KEY].freeze

    # A derived key's words: the key, its values, then its own --, so no plain word that
    # follows (the head of a row's init arguments, a record) continues it.
    def self.derived_key(key, values) = [*key.words, *values, '--']

    # A word list split at its first --: the emulator's flags and init's arguments, all
    # the emulator's where it has none.
    def self.split_init(args) = args.index('--').then { |at| at ? [args[0...at], args[at + 1..]] : [args, []] }

    # The system domain's packed arguments as words: the machine's system_args, args, with
    # its declaration, pairs of each service's name and interface, first among init's,
    # after their first -- or, where they have none, after them all with a -- of its own,
    # so no word of system_args, the records or an erx.arg extends or hides it. A
    # system_args with no -- holds only emulator flags, so the words the root adds after
    # it are init's either way. Check#system_args packs them, and the boot transcript's
    # checkpoint counts them (ProductionImage::Run.checkpoints).
    def self.system_words(args, pairs)
      emulator, init = split_init(args)
      [*emulator, '--', *derived_key(SERVES_KEY, pairs.flatten), *init]
    end
  end
end
