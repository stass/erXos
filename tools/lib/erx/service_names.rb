# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'set'
require_relative 'abi'
require_relative 'manifest_frontend'

module Erx
  # The check that every service the inspection schema's svc branch describes
  # is one some system manifest declares with `interface svc`
  # (docs/design-service-namespace.md, "The schema's `svc` branch"). A
  # described service's paths exist only on a machine whose boot manifest
  # declares the service, so a name no manifest in the tree declares is a
  # directory no machine ever shows: a typo the runtime cannot report, since
  # there it reads only as absent. Every board need not declare the service;
  # one manifest that does is enough.
  module ServiceNames
    SCHEMA = 'abi/inspection.txt'
    MANIFESTS = 'config/manifest/*.txt'
    INTERFACE = 'svc'

    # A described service that no manifest declares with interface svc.
    Violation = Data.define(:name) do
      def to_s = "service-names: #{SCHEMA}: svc #{name} is no service a manifest of #{MANIFESTS} " \
                 "declares with interface #{INTERFACE}"
    end

    module_function

    # Whether a listed file is a system manifest the check reads.
    def manifest?(path) = File.fnmatch?(MANIFESTS, path, File::FNM_PATHNAME)

    # The violations of DESCRIBED, the schema's service names, against
    # MANIFESTS, each manifest's text by its path.
    def violations(described:, manifests:)
      declared = declared(manifests)
      described.uniq.sort.reject { |name| declared.include?(name) }.map { |name| Violation.new(name: name) }
    end

    # The services some manifest of MANIFESTS, each manifest's text by its path, declares
    # with interface svc: the trees a reader reaches at /svc/NAME.
    def declared(manifests)
      manifests.flat_map { |path, text| Manifest::Frontend.records(text, path: path) }
               .select { |record| record.kind == 'service' && interface(record) == INTERFACE }
               .to_set(&:name)
    end

    # The services the inspection schema of the ABI tree at ROOT describes.
    def described(root:)
      ABI::Model.validate(ABI::Sources.read(root: root)).inspection.paths.filter_map(&:service).uniq
    end

    def interface(record) = record.properties.fetch('interface', []).map(&:value).join(' ')
    private_class_method :interface
  end
end
