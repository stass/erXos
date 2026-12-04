# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'

module Erx
  # The seeded faults of the fuzz targets. A fault is planted at a line the source
  # marks with a comment of its own on the line above it, which names the seed:
  #
  #     %% erx-seed: bt-link-over-share
  #     hand_over(Acc, #core{...} = Core) when Outstanding >= Share ->
  #
  # (/* erx-seed: NAME */ in C). The seed replaces `from` by `to` in the marked line
  # only, so an edit elsewhere in the source, or elsewhere in that line, leaves the
  # seed in place, and the marker moves with the line when the code moves to another
  # module. The marker shows whoever edits the line that a seeded fault guards it.
  # Planting refuses a seed whose marker is in none of the target's sources or in
  # more than one place, and one whose `from` is not in its marked line exactly once:
  # a seed that plants nothing would pass as caught.
  module FuzzSeed
    # name: the marker's name; fault: what the planted copy does wrong, in prose;
    # from, to: the text of the marked line replaced and its replacement; verdict:
    # what the fuzz run of the planted copy must print to count as caught, or a list
    # of such texts when the seed of the run decides which check meets the fault first.
    Seed = Data.define(:name, :fault, :from, :to, :verdict) do
      # Whether a failed run's output shows the fault caught.
      def caught?(output) = Array(verdict).any? { |text| output.include?(text) }
    end

    MARKER = %r{\A[ \t]*(?:%+|/\*|//)[ \t]*erx-seed:[ \t]*([a-z0-9][a-z0-9-]*)[ \t]*(?:\*/)?[ \t]*\n}
    private_constant :MARKER

    module_function

    # The text of the one source of sources (paths) that holds seed's marker, with
    # the fault planted, as { path => text }.
    def plant(seed, sources:)
      sites = sources.flat_map { |path| sites(path, File.binread(path), seed.name) }
      raise Error, "seed #{seed.name}: no source of the target marks it with erx-seed" if sites.empty?
      raise Error, "seed #{seed.name}: marked more than once (#{sites.map(&:first).join(', ')})" if sites.size > 1

      path, lines, index = sites.first
      line = lines.fetch(index)
      unless line.scan(seed.from).size == 1
        raise Error, "seed #{seed.name}: its marked line in #{path} holds #{seed.from.inspect} " \
                     "#{line.scan(seed.from).size} times, not once"
      end

      { path => [*lines.take(index), line.sub(seed.from) { seed.to }, *lines.drop(index + 1)].join }
    end

    # [path, lines, index of the marked line] for each marker of name in text.
    def sites(path, text, name)
      lines = text.lines
      lines.each_index.filter_map do |index|
        marker = MARKER.match(lines.fetch(index))
        next unless marker && marker[1] == name
        raise Error, "seed #{name}: its marker in #{path} is the last line" if index + 1 == lines.size

        [path, lines, index + 1]
      end
    end
    private_class_method :sites
  end
end
