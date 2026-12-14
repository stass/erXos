# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'runner'
require_relative 'generated'
require 'fileutils'
require 'open3'
require 'tmpdir'

module Erx
  # The compile step of the Erlang fuzz targets: which sources a target compiles
  # (closure) and compiling them. A target calls erx_fuzz_warm:closure(?MODULE)
  # before its first round, so the module that defines it must be compiled beside
  # the target: a driver compiles through compile, which adds it, and never runs
  # erlc itself.
  module FuzzWarm
    SOURCE = File.expand_path('../../../test/erlang/erx_fuzz_warm.erl', __dir__)
    private_constant :SOURCE
    COMPILE_SECONDS = 120
    LOG_BYTES = 64 * 1024

    module_function

    # Compiles sources (paths) and the warm-up module into work, with each include
    # directory (a path or an array of paths) on erlc's include path, under
    # COMPILE_SECONDS. A failed or timed-out compile raises Erx::Error with the first
    # LOG_BYTES of erlc's output, read before the caller's work directory goes.
    def compile(work:, sources:, include: [])
      logs = File.join(work, 'logs')
      runner = Runner.new(owner_root: work, log_dir: logs)
      argv = [ENV.fetch('ERX_ERLC'), *Array(include).flat_map { |directory| ['-I', directory] },
              '-o', work, *sources, SOURCE]
      runner.run(argv, name: 'erlc', deadline: COMPILE_SECONDS, chdir: work)
    rescue CommandError => error
      raise Error, "erlc #{error.result.fetch('state')}:\n#{File.read(error.result.fetch('log'), LOG_BYTES)}"
    end

    # The sources a fuzz target compiles and the include path they compile with, both
    # derived rather than listed: the target's module, every module of erXos's tree a
    # compiled module calls (read from its compiled file, its imports and literal
    # funs, as erx_fuzz_warm:closure/1 reads them to load), and every module those
    # call in turn; not the warm-up module, which compile adds. A called module the
    # tree does not have (OTP's) is the emulator's. includes is every application's
    # include directory, in the tree and in build/gen, OTP's kernel headers, and the
    # directory of every source, so a planted copy compiled from elsewhere still finds
    # the headers beside its original.
    Closure = Data.define(:sources, :includes) do
      # Compiles the closure into work, each path of planted (Erx::FuzzSeed.plant's
      # result) from its planted text, written to work/planted.
      def compile(work:, planted: {})
        stray = planted.keys - self.sources
        raise Error, "planted sources outside the closure: #{stray.join(', ')}" unless stray.empty?

        sources = self.sources.map do |path|
          next path unless planted.key?(path)

          File.join(work, 'planted', File.basename(path)).tap do |copy|
            FileUtils.mkdir_p(File.dirname(copy))
            File.binwrite(copy, planted.fetch(path))
          end
        end
        FuzzWarm.compile(work: work, sources: sources, include: includes)
      end
    end

    # Where the tree's Erlang modules are: each application's sources and its erXos
    # layer (not erx_net's portable layer, which a standalone erx_net build takes),
    # the shared test modules, the test applications' sources, the preloaded modules
    # erXos adds to OTP (erx_*, which stock's emulator lacks; OTP's own preloaded
    # modules are the emulator's), and the generated sources under build/gen.
    SOURCE_GLOBS = %w[erlang/apps/*/src/**/*.erl erlang/apps/*/erxos/*.erl test/erlang/*.erl
                      test/erlang/apps/*/src/*.erl
                      otp/erts/preloaded/src/erx_*.erl].freeze
    # OTP's kernel headers (file.hrl), on the path of the preloaded modules as
    # otp/erts/preloaded/src/Makefile's KERNEL_INCLUDE puts them.
    KERNEL_INCLUDE = 'otp/lib/kernel/include'
    CALLEES_SECONDS = 60

    # target: the fuzz module's name; root: the tree, whose build/gen the caller has
    # made with Erx::Generated.ensure; stand_ins: paths relative to root that replace
    # the tree's module of the same name, as a host build of a NIF module does; extra:
    # names of the tree's modules the target reaches only by a call whose module is a
    # variable (a backend in a map, M:F(A)), which no compiled file names as a callee;
    # source_globs: globs relative to root of further sources the target's own module
    # names (the build's tools never name an example, so its driver does).
    def closure(target:, root:, stand_ins: [], extra: [], source_globs: [])
      root = File.expand_path(root)
      index = source_index(root, source_globs).merge(stand_ins.to_h { |path| [File.basename(path, '.erl'), File.join(root, path)] })
                                .except(File.basename(SOURCE, '.erl'))
      missing = [target, *extra].reject { |name| index.key?(name) }
      raise Error, "fuzz target #{target}: no module named #{missing.join(', ')} in the tree" unless missing.empty?

      includes = apps_includes(root)
      sources = Dir.mktmpdir('erx-fuzz-closure') do |work|
        follow(work: work, index: index, pending: [target, *extra].uniq, found: {}, includes: includes)
      end
      Closure.new(sources: sources.freeze, includes: with_directories(includes, sources).freeze)
    end

    # Compiles pending, then each module they call that the index has and that is not
    # found yet, until no new one is called. found maps module to source.
    def follow(work:, index:, pending:, found:, includes:)
      found = found.merge(pending.to_h { |name| [name, index.fetch(name)] })
      compile(work: work, sources: pending.map { |name| found.fetch(name) },
              include: with_directories(includes, found.values))
      called = callees(work, pending).select { |name| index.key?(name) && !found.key?(name) }
      return found.values if called.empty?

      follow(work: work, index: index, pending: called, found: found, includes: includes)
    end

    # includes and the directory of each of sources, for the headers beside a source.
    def with_directories(includes, sources) = (includes + sources.map { |path| File.dirname(path) }).uniq

    def callees(work, modules)
      output, status = Open3.capture2e('gtimeout', '-k', '10', CALLEES_SECONDS.to_s, ENV.fetch('ERX_ERL'), '-noshell',
                                       '-pa', work, '-run', 'erx_fuzz_warm', 'callees', *modules, '-s', 'init', 'stop',
                                       chdir: work, stdin_data: '')
      raise Error, "erx_fuzz_warm:callees failed:\n#{output[0, LOG_BYTES]}" unless status.success?

      output.lines.map(&:chomp).uniq
    end

    # Module name to source, over SOURCE_GLOBS, source_globs and build/gen; a name two
    # sources define is refused, since the closure could not tell which one a call means.
    def source_index(root, source_globs)
      generated = File.join(root, Generated::OUTPUT)
      paths = (SOURCE_GLOBS + source_globs).flat_map { |glob| Dir.glob(glob, base: root).map { File.join(root, _1) } } +
              Dir.glob('**/*.erl', base: generated).map { File.join(generated, _1) }
      by_name = paths.group_by { |path| File.basename(path, '.erl') }
      twice = by_name.select { |_name, defining| defining.size > 1 }
      raise Error, "modules defined twice: #{twice.values.flatten.join(', ')}" unless twice.empty?

      by_name.transform_values(&:first)
    end

    def apps_includes(root)
      [File.join(root, 'erlang/apps/*/include'), File.join(Generated.path('erlang/apps', root: root), '*/include')]
        .flat_map { |glob| Dir.glob(glob) }.sort + Dir.glob(File.join(root, KERNEL_INCLUDE))
    end
    private_class_method :follow, :with_directories, :callees, :source_index, :apps_includes
  end
end
