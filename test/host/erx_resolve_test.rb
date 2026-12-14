# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/pack_fuzz'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'

# The C resolver (liberx/erx_resolve.c, docs/design-file-requests.md, "One resolver")
# against erx_path, the same contract in Erlang, which stays in the tree as its oracle:
# test/erlang/erx_resolve_diff.erl resolves random cases with erx_path and writes down its
# every walk, link read and action, and test/fixtures/resolve_driver.c, under the address
# and undefined sanitizers, replays each case through the C resolver with erx_path's
# replies, which must make the same requests and actions. The worst path of
# docs/track/performance's erx_path item is one more case, whose walk count the test
# prints. The fuzz target, tools/fuzz/resolve_fuzz.c, must report the loop of a resolver
# whose link count never ends, and the differential must catch a resolver that ignores
# the nofollow mark or lets .. climb above a place's root.
class ErxResolveTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  RESOLVER = File.join(ROOT, 'liberx/erx_resolve.c')
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  ERLANG = %w[otp/erts/preloaded/src/erx_path.erl test/erlang/erx_path_tree.erl
              test/erlang/erx_path_model.erl test/erlang/erx_path_fuzz.erl
              test/erlang/erx_resolve_diff.erl].map { |path| File.join(ROOT, path) }.freeze
  INCLUDE = File.join(ROOT, 'build/gen/erlang/apps/erx/include')

  # A seeded fault, the edit that plants it, and how it must be caught.
  MUTANTS = {
    'the link bound removed' =>
      ['if (r->links == ERX_RESOLVE_LINKS_MAX)', 'if (r->links == UINT32_MAX)', :fuzz_loop],
    'the nofollow mark ignored' =>
      ['if (r->table->entries[r->entry].nofollow)', 'if (false)', :differential],
    '.. climbs above "/"' =>
      ['if (dots == 2 && r->place_n > 0)', 'if (dots == 2)', :differential]
  }.freeze

  def test_c_resolver_makes_erx_paths_requests_and_actions
    Dir.mktmpdir('erx-resolve-') do |work|
      cases, expected = erlang_cases(work, 'write', '1')
      mismatch = differ(driver(work, RESOLVER), cases, expected)
      assert_nil mismatch, mismatch
    end
  end

  def test_worst_path_walks_as_many_names_as_erx_path
    Dir.mktmpdir('erx-resolve-') do |work|
      cases, expected = erlang_cases(work, 'measure')
      mismatch = differ(driver(work, RESOLVER), cases, expected)
      assert_nil mismatch, mismatch
      counts = walk_counts(File.read(expected))
      assert_operator counts[:names], :>, 1_000_000, 'the worst path no longer retraces every run'
      puts "worst path: #{counts[:walks]} walks of #{counts[:names]} names and #{counts[:links]} link reads, " \
           'erx_path and the C resolver alike'
    end
  end

  # Every seed passes the fuzz target's checks, a reply to a resolution that ended among them.
  def test_fuzz_seeds_pass
    Dir.mktmpdir('erx-resolve-fuzz-') do |work|
      output, status = run_fuzz(work, RESOLVER, Erx::PackFuzz.targets.find { |t| t.kind == 'resolve' }.seeds.keys)
      assert status.success?, output
    end
  end

  def test_seeded_faults_are_caught
    source = File.read(RESOLVER)
    Dir.mktmpdir('erx-resolve-mutant-') do |work|
      cases, expected = erlang_cases(work, 'write', '1')
      MUTANTS.each do |name, (original, replacement, catcher)|
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        mutant = File.join(work, "#{name.delete('^a-z')}.c")
        File.write(mutant, source.sub(original, replacement))
        caught = case catcher
                 when :differential then !differ(driver(work, mutant), cases, expected).nil?
                 when :fuzz_loop then fuzz_reports_loop(work, mutant)
                 end
        assert caught, "seeded fault not caught: #{name}"
      end
    end
  end

  private

  # Compiles erx_path and the oracle's modules, then writes erx_resolve_diff's cases and
  # erx_path's trace of them; their paths.
  def erlang_cases(work, mode, *args)
    beams = File.join(work, 'beams')
    Dir.mkdir(beams) unless Dir.exist?(beams)
    output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-Werror', '-I', INCLUDE, '-o', beams, *ERLANG,
                                     stdin_data: '')
    assert status.success?, output
    cases = File.join(work, "#{mode}.cases")
    expected = File.join(work, "#{mode}.expected")
    output, status = Open3.capture2e('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', beams,
                                     '-run', 'erx_resolve_diff', mode, *args, cases, expected,
                                     '-s', 'init', 'stop', stdin_data: '')
    assert status.success? && File.exist?(expected), output
    [cases, expected]
  end

  # Builds the driver over resolver, a path to erx_resolve.c or a seeded copy.
  def driver(work, resolver)
    program = File.join(work, "driver-#{File.basename(resolver, '.c')}")
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'),
                                     '-I', File.join(ROOT, 'build/gen/include'),
                                     File.join(ROOT, 'test/fixtures/resolve_driver.c'), resolver,
                                     File.join(ROOT, 'liberx/erx_utf8.c'), '-o', program, stdin_data: '')
    assert status.success?, output
    program
  end

  # The first case whose C trace differs from erx_path's, or nil.
  def differ(program, cases, expected)
    output, errors, status = Open3.capture3(Erx::SanitizerEnvironment.call(compiler: COMPILER), 'gtimeout', '-k',
                                            '10', '300', program, stdin_data: File.binread(cases))
    return "driver failed: #{errors}" unless status.success?

    got = blocks(output)
    want = blocks(File.read(expected))
    return "#{got.size} cases replayed, #{want.size} expected" unless got.size == want.size

    index = want.zip(got).index { |w, g| w != g }
    index && "case #{index + 1}:\ninput:\n#{blocks(File.read(cases))[index].join}\n" \
             "erx_path:\n#{want[index].join}\nC:\n#{got[index].join}"
  end

  def blocks(text) = text.lines.slice_before(/^case /).to_a

  # The names walked, by the runs' walks and the operation's, and the links read.
  def walk_counts(trace)
    walks = trace.lines.grep(/^(walk|target|parent) /)
    { walks: walks.size, names: walks.sum { |line| line.split.drop(2).count { |word| word != '|' } },
      links: trace.lines.grep(/^link /).size }
  end

  # True when the fuzz target, built over resolver, reports a loop on its loop seed.
  def fuzz_reports_loop(work, resolver)
    output, status = run_fuzz(work, resolver, ['loop'])
    !status.success? && output.include?('resolve_fuzz: loop: too many links read')
  end

  # Builds the fuzz target over resolver and runs it once over the named seeds.
  def run_fuzz(work, resolver, names)
    target = Erx::PackFuzz.targets.find { |candidate| candidate.kind == 'resolve' }
    program = File.join(work, "fuzz-#{File.basename(resolver, '.c')}")
    command = Erx::PackFuzz.compile_command(target, root: ROOT, compiler: COMPILER, program: program)
    output, status = Open3.capture2e(*command.map { |arg| arg == RESOLVER ? resolver : arg }, stdin_data: '')
    assert status.success?, output
    seeds = names.map do |name|
      File.join(work, "seed-#{name}").tap { |path| File.binwrite(path, target.seeds.fetch(name)) }
    end
    Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), program, *seeds, stdin_data: '', chdir: work)
  end
end
