# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require_relative 'bench_corpus'
require_relative 'bench_measurement'
require_relative 'bench_suite'
require_relative 'erl_bench'
require_relative 'error'
require_relative 'native_bench'
require_relative 'wire_peer'

module Erx
  # The wire rows' typed run on the board (docs/design-bench.md, "Workloads: real work and
  # the wire"): what the run asks, the one erx_wire_bench guest the image's plan gives it,
  # and the inputs the image carries. The board's run leads and the Mac client
  # (WirePeer, started by the walk through WireChild) follows.
  module WireBench
    BENCHMARK = 'wire'
    BOOT = 'wire'
    MODULES = %w[erx_bench_hist erx_wire_bench].freeze
    # The streams' sizes, the Erlang rows' own (ErlBench::WORKLOAD); httpd keeps the rate
    # profile's windows.
    WORKLOAD = ErlBench::WORKLOAD
    # The board's wired interface, the GENET's first unit (docs/design-network-stack.md).
    INTERFACE = 'genet0'
    INPUTS = { block: 'wire.block', body: 'wire.body' }.freeze
    INPUT_SOURCES = ['tools/lib/erx/bench_corpus.rb'].freeze
    # The run's deadline on the board: two streams of the pattern, 21 acts each, at 20 MB/s
    # are about 560 s; the httpd plan and the acts' connection waits add little to that.
    RUN_SECONDS = 1800
    # The refusals of `tools/erx bench wire` (docs/design-bench.md, "Refusals and error results").
    OFF_BOARD = 'wire runs on the board only: it needs the Mac on the wired link'
    NO_WRK = 'wire needs wrk on this Mac: brew install wrk'

    # The wrk the walk found on the Mac and its SHA-256, which names its build exactly.
    Wrk = Data.define(:path, :sha256)

    module_function

    # wrk in the directories of search, a PATH, by its real path, so the file hashed is
    # the file every boot runs even if a package manager moves the link; or Error with NO_WRK.
    def wrk(search)
      found = search.to_s.split(File::PATH_SEPARATOR).map { |directory| File.join(directory, 'wrk') }
                    .find { |path| File.file?(path) && File.executable?(path) }
      raise Error, "bench: #{NO_WRK}" unless found

      real = File.realpath(found)
      Wrk.new(path: real, sha256: Digest::SHA256.file(real).hexdigest)
    end

    # Each operation's sizes: WORKLOAD for the streams, the landing profile for httpd.
    def profiles(benchmark)
      NativeBench.profiles(benchmark).to_h { |name, profile| [name, profile.name == 'rate' ? profile : WORKLOAD] }
    end

    # What a boot of benchmark asks: its wire cells at their sizes, on clock.
    def asked(benchmark, clock:)
      wanted = BenchMeasurement::Wanted.new(benchmark: benchmark, cells: benchmark.landing.fetch(BOOT), profiles: profiles(benchmark))
      BenchMeasurement::Asked.new(benchmarks: [wanted], clock: clock, pairs: [])
    end

    # The generator's inputs, file name to bytes: the pattern's block and the body.
    def inputs(_root = nil) = { INPUTS.fetch(:block) => BenchCorpus.stream_block, INPUTS.fetch(:body) => BenchCorpus.body }.freeze

    # The guest list the image's plan gives the run, as Erlang text: one erx_wire_bench
    # guest for every cell, since one run opens the listeners and prints the READY line
    # once, with the streams' sizes, httpd's windows, the two ports, root's session's /tmp,
    # the inputs under guest_path and their expected values, and the wired interface,
    # erXos's unless the system names its own.
    def board_guests(asked, guest_path:, interface: INTERFACE)
      wanted = asked.benchmarks.fetch(0)
      stream = wanted.profiles.fetch('stream-in')
      httpd = wanted.cells.find { |cell| cell.operation == 'httpd' } or raise Error, 'wire bench: the run asks no httpd cell'
      block, body = inputs.values_at(INPUTS.fetch(:block), INPUTS.fetch(:body))
      guest = ErlBench.guest('erx_wire_bench', benchmark: wanted.benchmark.name, warmup: stream.warmup, samples: stream.samples,
                                               windows: wanted.profiles.fetch('httpd').samples,
                                               window_ms: httpd.parameters.fetch('window-ms'), cells: ErlBench.cells_text(wanted.cells),
                                               stream_port: WirePeer::STREAM_PORT, http_port: WirePeer::HTTP_PORT, tmp: '/tmp',
                                               block: "#{guest_path}/#{INPUTS.fetch(:block)}", pattern_bytes: BenchCorpus::STREAM_BYTES,
                                               pattern_crc: BenchCorpus.stream_crc(block), body: "#{guest_path}/#{INPUTS.fetch(:body)}",
                                               body_md5: Digest::MD5.hexdigest(body),
                                               interface: ErlBench::Text.new(text: "atom_to_list('#{interface}')"))
      "[#{guest}]"
    end
  end
end
