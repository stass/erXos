# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'

module Erx
  # The seeded faults of the Erlang fuzz targets. A fault is planted at a line the
  # source marks with a comment of its own on the line above it, which names the seed:
  #
  #     %% erx-seed: bt-link-over-share
  #     hand_over(Acc, #core{...} = Core) when Outstanding >= Share ->
  #
  # The seed replaces `from` by `to` in the marked line only, so an edit elsewhere in
  # the source, or elsewhere in that line, leaves the seed in place, and the marker
  # moves with the line when the code moves to another module. The marker shows
  # whoever edits the line that a seeded fault guards it. Planting refuses a seed whose
  # marker is in none of the target's sources or in more than one place, a marker
  # followed by another marker, and a `from` not in its marked line exactly once: a
  # seed that plants nothing would pass as caught.
  module FuzzSeed
    # name: the marker's name; fault: what the planted copy does wrong, in prose;
    # from, to: the text of the marked line replaced and its replacement; verdict:
    # what the fuzz run of the planted copy must print to count as caught, or a list
    # of such texts when the seed of the run decides which check meets the fault first.
    Seed = Data.define(:name, :fault, :from, :to, :verdict) do
      def initialize(name:, fault:, from:, to:, verdict:)
        texts = Array(verdict)
        raise Error, "seed #{name}: no verdict" if texts.empty?
        raise Error, "seed #{name}: a blank verdict counts every failure" if texts.any? { _1.strip.empty? }

        super
      end

      # Whether a failed run's output shows the fault caught.
      def caught?(output) = Array(verdict).any? { |text| output.include?(text) }
    end

    # One marker of a seed: the source, its lines, and the index of the marked line.
    Site = Data.define(:path, :lines, :index)

    MARKER = /\A[ \t]*%+[ \t]*erx-seed:[ \t]*([a-z0-9][a-z0-9-]*)[ \t]*\n/
    # A planted run that fails calling a module the closure did not compile has not
    # met its fault, though a broad verdict would count it as caught.
    NOT_COMPILED = /\bundef\b/
    private_constant :Site, :MARKER, :NOT_COMPILED

    module_function

    # The seeded-fault check of a fuzz target: the run of the sources as they are must
    # succeed and print passes, and each seed's planted run must fail with its verdict.
    # The block runs the target with planted ({ path => text }, empty for the clean
    # run) and returns [output, status]. A failed round may print raw bytes, so each
    # run's output is scrubbed of invalid UTF-8 before it is matched. Returns the
    # clean run's output; raises Erx::Error naming the first seed not caught.
    def prove(seeds:, sources:, passes:)
      run = ->(planted) { yield(planted).then { |output, status| [output.scrub, status] } }
      output, status = run.({})
      raise Error, "the clean fuzz run failed:\n#{output}" unless status.success? && output.match?(passes)

      seeds.each do |seed|
        planted, planted_status = run.(plant(seed, sources: sources))
        next if !planted_status.success? && seed.caught?(planted) && !planted.match?(NOT_COMPILED)

        raise Error, "seed #{seed.name} (#{seed.fault}) was not caught:\n#{planted}"
      end
      output
    end

    # The text of the one source of sources (paths) that holds seed's marker, with
    # the fault planted, as { path => text }.
    def plant(seed, sources:)
      sites = sources.flat_map { |path| sites(path: path, text: File.binread(path), name: seed.name) }
      raise Error, "seed #{seed.name}: no source of the target marks it with erx-seed" if sites.empty?
      raise Error, "seed #{seed.name}: marked more than once (#{sites.map(&:path).join(', ')})" if sites.size > 1

      site = sites.first
      line = site.lines.fetch(site.index)
      count = line.scan(seed.from).size
      unless count == 1
        raise Error, "seed #{seed.name}: its marked line in #{site.path} holds #{seed.from.inspect} #{count} times"
      end

      text = [*site.lines.take(site.index), line.sub(seed.from) { seed.to }, *site.lines.drop(site.index + 1)]
      { site.path => text.join }
    end

    # A Site for each marker of name in text.
    def sites(path:, text:, name:)
      lines = text.lines
      lines.each_index.filter_map do |index|
        marker = MARKER.match(lines.fetch(index))
        next unless marker && marker[1] == name
        raise Error, "seed #{name}: its marker in #{path} is the last line" if index + 1 == lines.size
        raise Error, "seed #{name}: its marker in #{path} marks another marker" if MARKER.match?(lines.fetch(index + 1))

        Site.new(path: path, lines: lines, index: index + 1)
      end
    end
    private_class_method :sites
  end
end
