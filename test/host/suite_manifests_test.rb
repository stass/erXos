# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
%w[abi manifest platform apps bt_domain device_give display_domain medium_boot net_device network_domain pcie_domain
   posix_bench system_domain system_domain_regrant usb_boot xdomain_bench].each do |lib|
  require_relative "../../tools/lib/erx/#{lib}"
end
require_relative '../fixtures/manifest_context'

# Every manifest a QEMU suite or a board boots, built from the development manifests
# as the suite builds it, passes the manifest check here, so a quota a suite's edit
# leaves short of its count (property 20 of docs/design-system.md, "The manifest"), or
# any other refusal, fails on the host rather than at the suite's image build.
class SuiteManifestsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def setup
    @codec = Erx::ABI::Codec.new(Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT)))
    @virt = Erx::Platform.development(ROOT)
    @pi = Erx::Platform.load(root: ROOT, name: 'raspi4b')
  end

  # Each cell's name, the platform it boots on and its manifest.
  def cells
    virt = @virt.manifest_source(ROOT)
    pi = @pi.manifest_source(ROOT)
    site = @virt.site_manifest_source(ROOT)
    {
      'qemu-virt' => [@virt, virt],
      'raspi4b' => [@pi, pi],
      'raspi4b pairing card' => [@pi, Erx::BtDomain.pairing_card_manifest(pi)],
      'medium_boot' => [@virt, Erx::MediumBoot.manifest(site)],
      'medium_boot footprint' => [@virt, Erx::MediumBoot::Footprint.manifest(site, system_tmp: 8_388_608)],
      'system_domain' => [@virt, Erx::SystemDomain.manifest(site)],
      'system_domain regrant' => [@virt, Erx::SystemDomain::Regrant.manifest(site)],
      'xdomain_bench' => [@virt, Erx::XdomainBench.manifest(site)],
      'bt_domain echo' => [@virt, Erx::BtDomain.manifest(virt, platform: @virt)],
      'bt_domain app' => [@virt, Erx::BtDomain.app_manifest(virt, platform: @virt)],
      'bt_domain bleuart' => [@virt, Erx::BtDomain.bleuart_manifest(virt, platform: @virt, board: pi)],
      'bt_domain pair' => [@virt, Erx::BtDomain.pair_manifest(virt, platform: @virt, board: pi)],
      'display_domain' => [@virt, Erx::DisplayDomain.manifest(@virt.site_manifest_source(ROOT, keep: %w[display]))],
      'device_give' => [@virt, Erx::DeviceGive.manifest(site, units: @virt.record.fetch('units'))],
      'net_device' => [@virt, Erx::NetDevice.manifest(virt)],
      'network_domain' => [@virt, Erx::NetworkDomain.manifest(virt)],
      'pcie_domain' => [@virt, Erx::PcieDomain.manifest(Erx::PcieDomain.manifest_source(ROOT, platform: @virt))],
      'posix_bench' => [@virt, Erx::PosixBench.manifest(virt)],
      'usb_boot' => [@virt, Erx::UsbBoot.manifest(virt)],
      **Erx::Apps::START.keys.to_h { |boot| ["apps #{boot}", [@virt, Erx::Apps.manifest(virt, boot: boot)]] }
    }
  end

  def admit(platform, source)
    arguments = ManifestContextFixture.manifest_arguments(@codec, source).merge(platform: platform.record,
                                                                                build_kind: 'development')
    Erx::Manifest.admit(source: source, codec: @codec, context: Erx::Manifest::Context.new(**arguments),
                        planner: ManifestContextFixture.accepting_planner)
  end

  def test_every_suite_manifest_is_admitted
    refusals = cells.filter_map do |name, (platform, source)|
      admit(platform, source)
      nil
    rescue Erx::Manifest::Invalid => e
      "#{name}: #{e.message}"
    end
    assert_empty refusals
  end
end
