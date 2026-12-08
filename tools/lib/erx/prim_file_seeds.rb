# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'native_seeds'

module Erx
  # The seeded faults of test/integration/runtime_prim_file_test.rb: in prim_file's client
  # on a grant, erx_file_remote (design-files.md, "Open files and offsets"), and in /tmp's
  # tree (design-tmp.md, "Verification"). The test applies a seed's plants to a copy of
  # their source, compiles it into the seed's directory and loads it into the run its mode
  # names. `make check` counts every plant's anchor with the native seeds'
  # (Checks#check_native_seeds), so a source edit that moves away from a seed's text fails
  # at the landing gate, not first in the hosted run.
  module PrimFileSeeds
    Plant = NativeSeeds::Plant

    # A seed: its plants, all in one source, applied in order; mode, the run it is loaded
    # into; and caught, the lines of that run that must differ from the unseeded run's
    # (the halt that shows it, for the cold run). The modes: `seeded` runs the one client
    # case its caught line names; `tmp-seeded` runs the /tmp transcript; `tmp-held` runs
    # only the steps that check what an open file holds, for a leak that would fill /tmp
    # before the whole transcript got there; `cold` runs the code-from-/tmp case. A client
    # seed is loaded after boot (the client is preloaded); any other module is put first on
    # the code path.
    Seed = Data.define(:name, :plants, :mode, :caught) do
      def source = plants.first.file
    end

    CLIENT = 'otp/erts/preloaded/src/erx_file_remote.erl'
    CORE = 'erlang/apps/erx_files/src/erx_ramfs_core.erl'
    RAMFS = 'erlang/apps/erx_files/src/erx_ramfs.erl'

    def self.seed(name, mode, caught, plants) = Seed.new(name: name, plants: plants, mode: mode, caught: caught)

    # The client's offset rule: an append's offset from a getattr's size, which the
    # appends case catches as a byte of the other appender's before the offset; and the
    # offset left where it was on an error, which the write past the cap catches.
    OFFSET_SEEDS = [
      seed('append', 'seeded', ['appends'],
           [Plant[CLIENT, "offset_after(\#{append := true}, _Sent, Count, At) -> checked_offset(At + Count).\n",
                  "offset_after(\#{append := true} = File, _Sent, _Count, _At) -> size_of(File).\n"]]),
      seed('cap', 'seeded', ['past the cap'], [Plant[CLIENT, "                    Moved(Next),\n", '']])
    ].freeze

    TMP_SEEDS = [
      seed('tmp-setattr-node', 'tmp-seeded', ['tmp truncate 0444'],
           [Plant[CORE, "        {Ino, Access, _} = Handle,\n        {ok, Ino, N, {open, Access}}\n",
                  "        {Ino, _Access, _} = Handle,\n        {ok, Ino, N, node}\n"]]),
      seed('tmp-clunk-keeps-charge', 'tmp-held', ['tmpx held after close'],
           [Plant[CORE, "            {done, ok, charged(-freed_charge(Ino, N1, Tree), release(Ino, N1, Tree))};\n",
                  "            {done, ok, release(Ino, N1, Tree)};\n"]]),
      seed('tmp-inode-counter-in-state', 'tmp-seeded', ['tmpx inode above'],
           [Plant[RAMFS, "        {ok, Stamp} -> erx_ramfs_core:step(Request, Stamp, time_ns(), Tree);\n",
                  "        {ok, _} ->\n            Next = case get(counter) of undefined -> 1000000; C -> C + 1 end,\n" \
                  "            put(counter, Next),\n            erx_ramfs_core:step(Request, Next, time_ns(), Tree);\n"]]),
      seed('cold-unpreloaded-client-call', 'cold', ['halted'],
           [Plant[CLIENT, "read_file(Grant, Where) ->\n", "read_file(Grant, Where) ->\n    _ = base64:encode(<<>>),\n"],
            Plant[CLIENT, "list_dir(Grant, {target, Names}) ->\n",
                  "list_dir(Grant, {target, Names}) ->\n    _ = base64:encode(<<>>),\n"],
            Plant[CLIENT, "read_file_info(Grant, {target, Names}, Follow) ->\n",
                  "read_file_info(Grant, {target, Names}, Follow) ->\n    _ = base64:encode(<<>>),\n"]])
    ].freeze

    SEEDS = (OFFSET_SEEDS + TMP_SEEDS).freeze

    # Every plant by a name of its own for the anchor check: the seed's, and the plant's
    # place among the seed's past its first.
    PLANTS = SEEDS.flat_map do |seed|
      seed.plants.each_with_index.map { |plant, index| ["prim_file #{seed.name}#{" #{index + 1}" if index.positive?}", plant] }
    end.to_h.freeze
  end
end
