# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/checks'
require_relative '../../tools/lib/erx/service_names'

# The services the inspection schema describes against the system manifests
# (Erx::ServiceNames).
class ServiceNamesTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def manifests
    Dir.glob(Erx::ServiceNames::MANIFESTS, base: ROOT).sort.to_h { |path| [path, File.binread(File.join(ROOT, path))] }
  end

  # The tree's described services, and the services of interface svc its
  # manifests declare, each on one board at least.
  def test_the_tree_passes_and_declared_services_are_admitted
    described = Erx::ServiceNames.described(root: ROOT)
    assert_empty Erx::ServiceNames.violations(described: described, manifests: manifests)
    assert_empty Erx::ServiceNames.violations(described: %w[start wifi bluetooth], manifests: manifests)
  end

  # Seeded faults: a name no manifest declares, as a typo makes it, and a
  # service declared with another interface than svc.
  def test_a_service_no_manifest_declares_with_interface_svc_is_refused
    assert_equal ['service-names: abi/inspection.txt: svc wfi is no service a manifest of ' \
                  'config/manifest/*.txt declares with interface svc'],
                 Erx::ServiceNames.violations(described: %w[wfi], manifests: manifests).map(&:to_s)
    assert_equal %w[inspect], Erx::ServiceNames.violations(described: %w[inspect], manifests: manifests).map(&:name)
    renamed = manifests.transform_values { |text| text.gsub(/^service wifi$/, 'service wlan') }
    assert_equal %w[wifi], Erx::ServiceNames.violations(described: %w[wifi], manifests: renamed).map(&:name)
  end

  # The source check runs on the tree's listing and passes.
  def test_the_source_check_passes_on_the_tree
    checks = Erx::Checks.new(root: ROOT, runner: nil)
    checks.send(:check_service_names, [Erx::ServiceNames::SCHEMA, *manifests.keys])
  end
end
