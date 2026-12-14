# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/wifi_virt'

# The virt WiFi test image's parts (tools/lib/erx/wifi_virt.rb): its manifest carries the
# Pi 4's WiFi records as that manifest states them, its storage script is a test script
# that loads the stacks the air calls and starts none, and its synthetic files stand in for
# exactly the names the WiFi row gives.
class WifiVirtTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PLATFORM = Erx::Platform.development(ROOT)
  BOARD = Erx::Platform.load(root: ROOT, name: Erx::WifiVirt::BOARD).manifest_source(ROOT)
  MANIFEST = Erx::WifiVirt.manifest(PLATFORM.manifest_source(ROOT), board: BOARD)

  def test_the_manifest_carries_the_boards_wifi_records_unchanged
    records = Erx::Manifest::Frontend.read(MANIFEST).records
    board = Erx::Manifest::Frontend.read(BOARD).records
    Erx::WifiVirt::RECORDS.each do |kind, name|
      shape = ->(found) { found.find { |record| record.name == name }.then { |record| [record.properties, record.parameters] } }
      assert_equal shape.call(board.fetch(kind)), shape.call(records.fetch(kind)), "#{kind} #{name}"
    end
  end

  def test_a_missing_record_is_refused
    error = assert_raises(Erx::Error) { Erx::WifiVirt.named_records(PLATFORM.manifest_source(ROOT)) }
    assert_match(/has no service wifi_state/, error.message)
  end

  def test_the_storage_script_is_a_test_script_that_starts_no_stack
    boot = Erx::WifiVirt::STORAGE_BOOT
    assert boot.test
    assert_includes boot.applications, 'erx_wifi_fake_test'
    error = assert_raises(Erx::Error) { Erx::ProductionImage.check_test_scripts([boot], test_code: false) }
    assert_match(/only a test image carries a test domain boot script: storage/, error.message)
    %w[crypto erx_wifi_client erx_wifi erx_net].each do |application|
      refute Erx::ReleaseFiles.started?(application, script: 'storage'), application
    end
    assert Erx::ReleaseFiles.started?('erx_wifi_fake_test', script: 'storage')
  end

  def test_the_synthetic_files_stand_in_for_the_rows_names
    Dir.mktmpdir do |directory|
      stand_ins = Erx::WifiVirt.stand_ins(MANIFEST, directory: directory)
      assert_equal %w[brcmfmac43455-sdio.txt cyfmac43455-sdio-standard.bin cyfmac43455-sdio.clm_blob], stand_ins.keys.sort
      firmware = File.binread(stand_ins.fetch('cyfmac43455-sdio-standard.bin'))
      assert_equal [Erx::WifiVirt::FIRMWARE_BYTES, Erx::WifiVirt::RESET_VECTOR], [firmware.bytesize, firmware.unpack1('V')]
      named = Erx::PrivFiles.named(Erx::Manifest.domain_args(source: MANIFEST))
      placed, pinned = Erx::PrivFiles.stood_in(named, stand_ins)
      assert_empty pinned
      assert_equal stand_ins, placed.to_h { |file| [file.name, file.path] }
      error = assert_raises(Erx::Error) { Erx::PrivFiles.stood_in(named, stand_ins.merge('other.bin' => directory)) }
      assert_match(/a priv stand-in names other\.bin, which no domain row names/, error.message)
    end
  end
end
