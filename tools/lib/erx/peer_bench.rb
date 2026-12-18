# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'bench_corpus'
require_relative 'bench_measurement'
require_relative 'bench_suite'
require_relative 'bench_toybox'
require_relative 'native_bench'

module Erx
  # bench/peer/erx_peer_bench.c, the POSIX counterparts of the native bench guest's cells
  # that FreeBSD and Linux compile with their own compiler (docs/design-bench.md, "Other
  # systems on the same Raspberry Pi 4"): the flags its build
  # takes from the one source of each value, and what one of its runs asks, so its lines go
  # through BenchMeasurement.boot as a native boot's do.
  module PeerBench
    # A run of one of these times the benchmark's cells of the boot named.
    BOOTS = { 'nullcall' => 'native', 'vm' => 'native', 'wake' => 'native', 'sched' => 'native',
              'xdomain' => 'xdomain', 'posix' => 'posix', 'rate' => 'posix' }.freeze
    # The boots whose runs calibrate CPU 0 against the last on more than one CPU, when
    # their threads are pinned.
    CALIBRATED = %w[native posix].freeze
    # The benchmarks whose runs bind no thread to a CPU on any system: an xdomain run's,
    # and a rate run's, whose copies the system places (docs/design-bench.md, "The construction: a rate cell").
    UNPINNED = %w[xdomain rate].freeze
    # The program's one C file, which every system's build compiles.
    SOURCE = 'bench/peer/erx_peer_bench.c'
    # A run ends by SIGALRM this long after it starts under HVF or on a board, plus the
    # plans of its rate cells, so a stalled side ends it (docs/design-bench.md, "The
    # program's deadline", "Its boots and its deadline"): the bound of its sample-counted
    # cells and of every run's setup.
    RUN_DEADLINE_SECONDS = 300
    # How many times RUN_DEADLINE_SECONDS a run is given under each accelerator: TCG
    # translates every instruction, so a run that takes most of the base deadline under
    # HVF takes about three times as long under TCG. 'native' is a board, where erXos's
    # posix run reaches its applet cells about 124 s in, and of their 22 acts each (probe,
    # warm-up, samples) pipeline's take an estimated 20 s inside the bench and untar's 8.4 s
    # plus 0.8 s of undo as measured at rc, unmeasured inside the bench: about 770 s, so
    # 900 s, a trial budget rather than a proven bound, which every board run is given
    # (docs/design-bench.md, "The program's deadline").
    DEADLINE_FACTORS = { 'native' => 3, 'hvf' => 1, 'tcg' => 3 }.freeze

    module_function

    # Whether a run of benchmark name binds its threads to CPUs, given pinned (false for a
    # posix run told "unpinned"): every run but an xdomain or rate run's pins.
    def pins?(name, pinned: true)
      BOOTS.fetch(name) { raise Error, "bench: #{name} has no peer counterpart" }
      !UNPINNED.include?(name) && pinned
    end

    # The seconds a run of benchmark under accel (a key of DEADLINE_FACTORS) is given
    # before its alarm: RUN_DEADLINE_SECONDS and its rate cells' plans at the landing sizes
    # the program is built with, times the accelerator's factor.
    def run_deadline(accel, benchmark:)
      factor = DEADLINE_FACTORS.fetch(accel) { raise Error, "bench: no run deadline under #{accel}" }
      (RUN_DEADLINE_SECONDS + rate_plans_seconds(benchmark)) * factor
    end

    # The seconds the plans of benchmark's rate cells take, each a warm-up and its windows
    # of its window-ms, rounded up to the second.
    def rate_plans_seconds(benchmark)
      rate = NativeBench::LANDING_PROFILES.fetch('rate')
      declared = BenchSuite.benchmark(benchmark)
      ms = declared.landing.values.flatten.select { |cell| declared.operations.fetch(cell.operation).profile == 'rate' }
                   .sum { |cell| rate.warmup + (rate.samples * cell.parameters.fetch('window-ms')) }
      (ms + 999) / 1000
    end

    # The -D flags of the source's build for runs of benchmark under accel: the landing
    # profiles' sizes, the operations' own and the xdomain cells' parameters, as their
    # declarations give them, the run's deadline, the shape of the corpus the posix
    # workloads read, and where the image puts the bench's toybox, toybox.
    def flags(accel:, benchmark:, toybox: BenchToybox::PATH)
      bytes, encoded = xdomain_parameters.values_at('bytes', 'encoded')
      [*NativeBench.profile_flags, *own_size_flags, "-DERX_PEER_XDOMAIN_BYTES=#{bytes}u",
       "-DERX_PEER_XDOMAIN_ENCODED=#{encoded}u",
       "-DERX_PEER_RUN_DEADLINE_S=#{run_deadline(accel, benchmark: benchmark)}u", *BenchCorpus.flags,
       *BenchToybox.flags(toybox)].freeze
    end

    # The program's arguments for a run of benchmark name on cpus CPUs: a posix run is given
    # the count, which on erXos the program cannot ask the system for (docs/design-bench.md,
    # "The program's clock and placement"); a native-set or xdomain run asks. A posix run
    # on a system whose placement call is refused (pinned false, Genode's) is also told
    # "unpinned": it pins nothing and reports every cell that times a peer thread
    # unsupported, on the same CPU or across CPUs. A rate run binds no copy, so it is never told.
    def arguments(name, cpus:, pinned: true)
      return [name, cpus.to_s, *(pinned || UNPINNED.include?(name) ? [] : ['unpinned'])] if BOOTS.fetch(name) == 'posix'
      raise Error, "bench: only a posix run is ever unpinned, not #{name}" unless pinned

      [name]
    end

    # What a run of benchmark name on a machine of cpus CPUs, reading clock, asks: the
    # benchmark's cells in its boot, and the pair a native-set or posix run calibrates,
    # CPU 0 and the last, on more than one CPU when its threads are pinned.
    def asked(name, cpus:, clock:, pinned: true)
      boot = BOOTS.fetch(name) { raise Error, "bench: #{name} has no peer counterpart" }
      pairs = CALIBRATED.include?(boot) && cpus > 1 && pins?(name, pinned: pinned) ? [[0, cpus - 1]] : []
      BenchMeasurement::Asked.new(benchmarks: [NativeBench.wanted(BenchSuite.benchmark(name), boot: boot)],
                                  clock: clock, pairs: pairs,
                                  arguments: arguments(name, cpus: cpus, pinned: pinned))
    end

    # The first line of compiler's own report of its version: how every system's record
    # names the compiler that built the program, so the records compare.
    def compiler_version(runner, compiler)
      raise Error, 'bench: set ERX_CLANG to the LLVM clang that builds erx_peer_bench' if compiler.to_s.empty?

      log = runner.run([compiler, '--version'], name: 'peer-bench-cc-version', deadline: 30).fetch('log')
      File.binread(log, 4096).lines.first.to_s.strip
    end

    def xdomain_parameters
      cells = BenchSuite.benchmark('xdomain').landing.fetch('xdomain').map(&:parameters).uniq
      raise Error, 'bench: the xdomain cells disagree on their parameters' unless cells.one?

      cells.first
    end

    # The own sizes of each operation of the program's benchmarks that declares them, named
    # after the operation (pipeline's as ERX_PEER_PIPELINE_WARMUP and _SAMPLES), which its
    # cell names (OWN_SIZES), and the most samples any of them takes, which the program's
    # sample buffer holds.
    def own_size_flags
      sized = BOOTS.keys.flat_map { |name| BenchSuite.benchmark(name).operations.values }.select(&:sizes).uniq
      flags = sized.flat_map do |operation|
        macro = "ERX_PEER_#{operation.name.upcase.tr('-', '_')}"
        ["-D#{macro}_WARMUP=#{operation.sizes.warmup}u", "-D#{macro}_SAMPLES=#{operation.sizes.samples}u"]
      end
      [*flags, "-DERX_PEER_OWN_SAMPLES_MOST=#{sized.map { |operation| operation.sizes.samples }.max || 0}u"]
    end

    private_class_method :xdomain_parameters, :rate_plans_seconds, :own_size_flags
  end
end
