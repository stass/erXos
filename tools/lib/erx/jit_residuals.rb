# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'manifest_frontend'

module Erx
  # Property 21 of docs/design-system.md, the tracker's half: every `jit` line of a
  # board's part of its development manifest cites an open tracker item tagged
  # security_residual. The manifest check derives which domains run BeamAsm from the
  # lines and holds each line to a configured domain, but the packer does not read the
  # tracker, so the cited item's state is checked here. The failure this prevents is a
  # domain that may make code with no published price: SecurityLimits holds the security
  # limits page to link every open residual, so each line's residual is on the page, and
  # the residual cannot be closed while a board still names its domain. That the item
  # is the residual about the domain its line names is a review obligation of every
  # change to a line, which no check proves.
  module JitResiduals
    # Every part of the boards' development manifests, the common part among them, since
    # the packer accepts a line in either (Platform#manifest_source).
    PARTS = 'config/manifest/*development.txt'
    TAG = :security_residual

    Line = Data.define(:place, :domain, :item)

    module_function

    # Checks the lines of every board's part under root against the tracker's model;
    # true, or Erx::Error with every problem, one line each.
    def check(model:, root:)
      problems = violations(lines: lines(root), items: model.rows(:item).map { _1.id.to_s },
                            open_ids: model.rows(:open).map { _1.item.to_s },
                            residuals: model.rows(:open_tagged, tag: TAG).map { _1.item.to_s })
      raise Error, "jit line problems:\n#{problems.join("\n")}" unless problems.empty?

      true
    end

    # The jit lines of the boards' parts under root, each with its file and line.
    def lines(root)
      Dir.glob(File.join(root, PARTS)).sort.flat_map do |path|
        relative = path.delete_prefix("#{root}/")
        Manifest::Frontend.records(File.binread(path), path: relative).select { _1.kind == 'jit' }.map do |record|
          domain, item = record.properties.fetch('targets').map(&:value)
          Line.new(place: "#{relative}:#{record.line.number}", domain: domain, item: item)
        end
      end
    end

    # The problems of lines, given every item's id, every open item's id and the open
    # security residuals' ids: each line whose item does not exist, is closed or is not
    # tagged security_residual.
    def violations(lines:, items:, open_ids:, residuals:)
      lines.filter_map do |line|
        reason = if !items.include?(line.item) then 'names no tracker item'
                 elsif !open_ids.include?(line.item) then 'cites a closed tracker item'
                 elsif !residuals.include?(line.item) then "cites an item not tagged #{TAG}"
                 end
        "#{line.place}: the jit line for #{line.domain} #{reason}, #{line.item}" if reason
      end
    end
  end
end
