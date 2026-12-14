# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'manifest_args'

module Erx
  # Third-party data files an application reads from its own priv/ directory, which an
  # image carries only when its manifest names them (docs/design-bluetooth.md, "The
  # bring-up"; docs/design-wifi.md, "The chip"; docs/design.md, "Licenses and notices").
  # Each kind of file is a row of
  # TABLE: the application, the application key of a domain row's arguments whose value
  # names the file (`-erx_bt patch 'BCM4345C0.hcd'`), the deps.lock file source that pins
  # it and the one that pins its license's text. The file packed is the one the fetch step
  # verified, unmodified; its license and status are its pin's, and its license's text
  # goes into the image's NOTICES. LicenseCheck::TABLE decides whether a build takes that
  # license.
  module PrivFiles
    Kind = Data.define(:application, :key, :source, :license_source) do
      def flag = "-#{application}"
    end

    # A file a domain row names: its kind and its name in the application's priv/.
    Named = Data.define(:kind, :name)

    # A named file resolved against the fetched sources: where the fetch step published it
    # (path) and its license's text (notice), with the license and status its pin records
    # and the label the pack attributes it under.
    Placed = Data.define(:application, :name, :path, :license, :status, :label, :notice)

    # The Pi 4's Bluetooth controller patch, which erx_bt_patch reads from
    # code:priv_dir(erx_bt) (docs/design-bluetooth.md, "The Pi 4's patch and its license").
    BT_PATCH = Kind.new(application: 'erx_bt', key: 'patch', source: 'cypress-bt-bcm4345c0',
                        license_source: 'cypress-bt-license')
    # The Pi 4's WiFi firmware, CLM blob and NVRAM text, which erx_bwfm reads from
    # code:priv_dir(erx_wifi) under its firmware, clm and nvram parameters
    # (docs/design-wifi.md, "The chip", "The files"); the Bluetooth patch's license text
    # covers them too.
    WIFI_FIRMWARE = Kind.new(application: 'erx_wifi', key: 'firmware', source: 'cypress-wifi-cyfmac43455-firmware',
                             license_source: 'cypress-bt-license')
    WIFI_CLM = Kind.new(application: 'erx_wifi', key: 'clm', source: 'cypress-wifi-cyfmac43455-clm',
                        license_source: 'cypress-bt-license')
    WIFI_NVRAM = Kind.new(application: 'erx_wifi', key: 'nvram', source: 'cypress-wifi-brcmfmac43455-nvram',
                          license_source: 'cypress-bt-license')
    TABLE = [BT_PATCH, WIFI_FIRMWARE, WIFI_CLM, WIFI_NVRAM].freeze

    # The value init gives the application: an Erlang quoted atom of a plain file name,
    # with no directory part, so that joined onto the priv directory it names a file in it.
    QUOTED_NAME = /\A'([A-Za-z0-9][A-Za-z0-9_.-]*)'\z/

    module_function

    # The files rows_args names, each row's arguments a word list (Manifest.domain_args),
    # once each, in TABLE's order.
    def named(rows_args)
      TABLE.flat_map do |kind|
        rows_args.flat_map { |args| Manifest.application_values(args, flag: kind.flag, key: kind.key) }
                 .map { |value| Named.new(kind: kind, name: file_name(value, kind: kind)) }
      end.uniq
    end

    # Each of files, as named returns them, as dependencies fetched it. A name other than its pin's file name, a
    # kind whose source the lock does not pin, and a pin not fetched are refused, the
    # last with the command that fetches it, so no build packs a file the fetch step did
    # not verify or leaves out one its manifest names.
    def place(files, dependencies:)
      files.map do |file|
        kind = file.kind
        source = dependencies.pinned(kind.source)
        unless source.fetch('filename') == file.name
          raise Error, "#{kind.flag} #{kind.key} names #{file.name}, but deps.lock pins " \
                       "#{source.fetch('filename')} as #{kind.source}"
        end
        Placed.new(application: kind.application, name: file.name, path: fetched(dependencies, kind.source, kind: kind),
                   license: source.fetch('license'), status: source.fetch('status'), label: "#{kind.source} #{file.name}",
                   notice: fetched(dependencies, kind.license_source, kind: kind))
      end
    end

    # files split in two by stand_ins, a map from a file's name to a test image's own file
    # (ProductionImage#build_test_image). The first list places each stood-in file at its
    # stand-in's path, erXos's own under the tree's license (LICENSE); the second is the
    # rest, as named returned them, for place. A stand-in for a name no row gives is
    # refused, so a harness never believes it replaced a file the image packs from its pin.
    def stood_in(files, stand_ins)
      unused = stand_ins.keys - files.map(&:name)
      raise Error, "a priv stand-in names #{unused.join(', ')}, which no domain row names" unless unused.empty?

      replaced, pinned = files.partition { |file| stand_ins.key?(file.name) }
      placed = replaced.map do |file|
        Placed.new(application: file.kind.application, name: file.name, path: stand_ins.fetch(file.name),
                   license: 'BSD-2-Clause', status: nil, label: "test stand-in #{file.name}", notice: 'LICENSE')
      end
      [placed, pinned]
    end

    # The fetched file of source id; the refusal of one not fetched names the command that
    # fetches it with its license's text, which the kind's license source pins.
    def fetched(dependencies, id, kind:)
      dependencies.fetched_file(id)
    rescue Error => e
      raise Error, "#{kind.flag} #{kind.key} needs #{id}: #{e.message.sub(/; run .*\z/m, '')}; run " \
                   "`ruby tools/erx fetch --source #{kind.source} --source #{kind.license_source}`, which fetches " \
                   "it with its license's text"
    end
    private_class_method :fetched

    def file_name(value, kind:)
      QUOTED_NAME.match(value)&.[](1) ||
        raise(Error, "#{kind.flag} #{kind.key} #{value} is not a quoted plain file name, 'NAME': " \
                     "#{kind.application} reads it from its priv directory")
    end
    private_class_method :file_name
  end
end
