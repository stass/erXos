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

  # Each cell's name, the machine it boots on, which the suite's own runner takes from
  # the same function (the production image's, or the suite module's machine), and its
  # manifest.
  def cells
    virt = @virt.manifest_source(ROOT)
    pi = @pi.manifest_source(ROOT)
    site = @virt.site_manifest_source(ROOT)
    production = Erx::ProductionImage::Machine.development(@virt)
    board = Erx::ProductionImage::Machine.development(@pi)
    medium = Erx::MediumBoot.machine(@virt)
    system = Erx::SystemDomain.machine(@virt)
    bt = Erx::BtDomain.machine(@virt, source: virt, board: pi)
    apps = Erx::Apps.machine(@virt, virt)
    {
      'qemu-virt' => [production, virt],
      'raspi4b' => [board, pi],
      'raspi4b pairing card' => [board, Erx::BtDomain.pairing_card_manifest(pi)],
      'medium_boot' => [medium, Erx::MediumBoot.manifest(site)],
      'medium_boot footprint' => [medium, Erx::MediumBoot::Footprint.manifest(site, system_tmp: 8_388_608)],
      'system_domain' => [system, Erx::SystemDomain.manifest(site)],
      'system_domain regrant' => [system, Erx::SystemDomain::Regrant.manifest(site)],
      'xdomain_bench' => [Erx::XdomainBench.machine(@virt), Erx::XdomainBench.manifest(site)],
      'bt_domain echo' => [bt, Erx::BtDomain.manifest(virt, platform: @virt)],
      'bt_domain app' => [bt, Erx::BtDomain.app_manifest(virt, platform: @virt)],
      'bt_domain bleuart' => [bt, Erx::BtDomain.bleuart_manifest(virt, platform: @virt, board: pi)],
      'bt_domain pair' => [bt, Erx::BtDomain.pair_manifest(virt, platform: @virt, board: pi)],
      'display_domain' => [Erx::DisplayDomain.machine(@virt),
                           Erx::DisplayDomain.manifest(@virt.site_manifest_source(ROOT, keep: %w[display]))],
      'device_give' => [Erx::DeviceGive.machine(@virt), Erx::DeviceGive.manifest(site, units: @virt.board.units)],
      'net_device' => [Erx::NetDevice.machine(@virt, virt), Erx::NetDevice.manifest(virt)],
      'network_domain' => [Erx::NetworkDomain.machine(@virt), Erx::NetworkDomain.manifest(virt)],
      'pcie_domain' => [Erx::PcieDomain.machine(@virt),
                        Erx::PcieDomain.manifest(Erx::PcieDomain.manifest_source(ROOT, platform: @virt))],
      'posix_bench' => [Erx::PosixBench.machine(@virt), Erx::PosixBench.manifest(virt)],
      'posix_bench raspi4b' => [Erx::PosixBench.machine(@pi), Erx::PosixBench.manifest(pi)],
      'usb_boot' => [Erx::UsbBoot.machine(@virt), Erx::UsbBoot.manifest(virt)],
      **Erx::Apps::START.keys.to_h { |boot| ["apps #{boot}", [apps, Erx::Apps.manifest(virt, boot: boot)]] }
    }
  end

  def admit(machine, source)
    arguments = ManifestContextFixture.manifest_arguments(@codec, source).merge(platform: machine.record,
                                                                                build_kind: 'development')
    Erx::Manifest.admit(source: source, codec: @codec, context: Erx::Manifest::Context.new(**arguments),
                        planner: ManifestContextFixture.accepting_planner)
  end

  def test_every_suite_manifest_is_admitted
    refusals = cells.filter_map do |name, (machine, source)|
      admit(machine, source)
      nil
    rescue Erx::Manifest::Invalid => e
      "#{name}: #{e.message}"
    end
    assert_empty refusals
  end
end
