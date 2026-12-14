# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'error'
require_relative 'manifest'
require_relative 'manifest_edit'
require_relative 'medium_boot'
require_relative 'platform'
require_relative 'priv_files'
require_relative 'production_image'
require_relative 'release_files'

module Erx
  # The `virt` test image of the WiFi domain over the fake chip (docs/design-wifi.md, "The
  # fake chip and its air"): the development manifest with the Pi 4's WiFi rows, read by
  # record from config/manifest/raspi4b-development.txt, their one source; the storage
  # domain's test boot script, which boots erx_wifi_fake_test, whose callback starts the
  # stand-in SDIO host registered as erx_sdio_host and the scripted air
  # (erx_wifi_fake_test_app); and synthetic firmware, NVRAM text and CLM blob under the
  # names the WiFi domain's row gives erx_wifi, packed in place of the chip's pinned files.
  # The network domain takes wlan0 once the WiFi domain's chip process offers it and runs
  # DHCP on it, as on the board.
  module WifiVirt
    BOARD = 'raspi4b'
    # The WiFi domain's records, by kind and name, in the order the Pi 4's manifest gives
    # them: its state and configuration trees and its SDIO service, which the storage domain
    # serves; its limits and its row; its medium, wlan0, which the network domain serves;
    # and its control tree and key holder's administration, which root's session holds.
    RECORDS = [%w[service wifi_state], %w[runtime_limits wifi], %w[share wifi], %w[limits wifi], %w[domain wifi],
               %w[service wifi_sdio], %w[facet wifi_sdio], %w[service wlan0], %w[facet wlan0], %w[service wifi_etc],
               %w[service wifi], %w[facet wifi_root], %w[service wpa_admin], %w[facet wpa_admin]].freeze
    # The storage domain's script with what the air needs loaded (ReleaseFiles's
    # SCRIPT_START_TYPES, 'storage') and the test application that plays the card.
    STORAGE_BOOT = ReleaseFiles.domain_boot('storage', applications: [*ReleaseFiles::RELEASE_SCRIPTS.fetch('storage'), 'crypto',
                                                                       'erx_wifi_client', 'erx_wifi', 'erx_net',
                                                                       'erx_wifi_fake_test'], test: true)
    # The synthetic files: a firmware whose first word is a reset vector, as the CR4
    # starts at, a CLM blob, both of patterned bytes within the chip's bounds, which the
    # fake chip reads back and never interprets, and an NVRAM text the chip process parses.
    FIRMWARE_BYTES = 70_000
    RESET_VECTOR = 0x100
    CLM_BYTES = 2676
    NVRAM = "# erXos test: the virt image's synthetic NVRAM\nboardflags=0x1\nmacaddr=b8:27:eb:00:00:01\n"

    module_function

    # The development manifest text source with the WiFi domain's records of board, the
    # Pi 4's manifest text, and room for its domain, root_memory grown by what they add
    # (Manifest::Edit.rooted).
    def manifest(source, board:)
      rows = Manifest::Frontend.records_text(named_records(board))
      Manifest::Edit.rooted(source, MediumBoot.grown(source + rows, domains: 1, configured: 1))
    end

    # The WiFi records of board, the Pi 4's manifest text; one it lacks is refused.
    def named_records(board)
      records = Manifest::Frontend.read(board).records
      RECORDS.map do |kind, name|
        records.fetch(kind, []).find { |record| record.name == name } ||
          raise(Error, "the Pi 4's development manifest has no #{kind} #{name}")
      end
    end

    # The synthetic files written into directory, by the names manifest's domain rows give
    # erx_wifi (PrivFiles), as build_test_image's priv_stand_ins.
    def stand_ins(manifest, directory:)
      FileUtils.mkdir_p(directory)
      PrivFiles.named(Manifest.domain_args(source: manifest)).to_h do |file|
        path = File.join(directory, file.name)
        File.binwrite(path, synthetic(file.kind))
        [file.name, path]
      end
    end

    def synthetic(kind)
      case kind
      when PrivFiles::WIFI_FIRMWARE then [RESET_VECTOR].pack('V') + (4...FIRMWARE_BYTES).map { |n| n % 251 }.pack('C*')
      when PrivFiles::WIFI_CLM then (1..CLM_BYTES).map { |n| n % 241 }.pack('C*')
      when PrivFiles::WIFI_NVRAM then NVRAM
      else raise Error, "the virt WiFi image has no synthetic #{kind.flag} #{kind.key}"
      end
    end
    private_class_method :synthetic

    # The test image of manifest in directory, under the tree root, by production, a ProductionImage, with the
    # synthetic files written beside it; returns the built image and its release medium,
    # whose data volume serves wifi_etc and wifi_state.
    def build(production, root:, manifest:, directory:)
      image = ProductionImage.clear_directory(root: root, path: File.join(directory, 'image'))
      nothing = ProductionImage::Added.new(entries: [].freeze, inputs: [].freeze, imports: {}.freeze)
      built = production.build_test_image(directory: image, added: nothing, domains: [STORAGE_BOOT], manifest_source: manifest,
                                          priv_stand_ins: stand_ins(manifest, directory: File.join(directory, 'priv')))
      { built: built, written: production.release_medium(built) }
    end
  end
end
