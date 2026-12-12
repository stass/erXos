# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'native_seeds'

module Erx
  # The seeded faults of test/integration/runtime_prim_file_test.rb, in prim_file's client
  # on a grant, erx_file_remote (design-files.md, "Open files and offsets"). /tmp is the
  # file core's tree, whose seeded faults are test/host/erx_tmp_tree_test.rb's. The test
  # applies a seed's plants to a copy of their source, compiles it into the seed's
  # directory and loads it into the run its mode names. `make check` counts every plant's anchor with the native seeds'
  # (Checks#check_native_seeds), so a source edit that moves away from a seed's text fails
  # at the landing gate, not first in the hosted run.
  module PrimFileSeeds
    Plant = NativeSeeds::Plant

    # A seed: its plants, all in one source, applied in order; and caught, the lines of the
    # `seeded` run, which runs the one client case its caught line names, that must differ
    # from the unseeded run's. A client seed is loaded after boot (the client is preloaded).
    Seed = Data.define(:name, :plants, :caught) do
      def source = plants.first.file
    end

    CLIENT = 'otp/erts/preloaded/src/erx_file_remote.erl'

    def self.seed(name, caught, plants) = Seed.new(name: name, plants: plants, caught: caught)

    # The client's offset rule: an append's offset from a getattr's size, which the
    # appends case catches as a byte of the other appender's before the offset; and the
    # offset left where it was on an error, which the write past the cap catches.
    SEEDS = [
      seed('append', ['appends'],
           [Plant[CLIENT, "offset_after(\#{append := true}, _Sent, Count, At) -> checked_offset(At + Count).\n",
                  "offset_after(\#{append := true} = File, _Sent, _Count, _At) -> size_of(File).\n"]]),
      seed('cap', ['past the cap'], [Plant[CLIENT, "                    Moved(Next),\n", '']])
    ].freeze

    # Every plant by a name of its own for the anchor check: the seed's, and the plant's
    # place among the seed's past its first.
    PLANTS = SEEDS.flat_map do |seed|
      seed.plants.each_with_index.map { |plant, index| ["prim_file #{seed.name}#{" #{index + 1}" if index.positive?}", plant] }
    end.to_h.freeze
  end
end
