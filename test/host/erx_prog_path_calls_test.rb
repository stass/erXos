# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_prog_path_calls_tests.erl, the cases of a native program's path
# calls (docs/design-programs.md, "Descriptors and files"), on stock's emulator (ERX_ERL
# and ERX_ERLC, which make check supplies). Stock's prim_file is preloaded and cannot be
# replaced under a running emulator, so erXos's is compiled as erx_prim_file_under_test,
# and erx_file_description, whose path call runs it, calls it by that name; erx_file_remote
# draws its fids from ErlangBuild's stand-in. The seeded fault resolves a program's
# paths over the runtime's own table, where the cases CAUGHT_BY names must fail.
class ErxProgPathCallsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PRIM_FILE = 'otp/erts/preloaded/src/prim_file.erl'
  DESCRIPTION = 'erlang/apps/erx/src/erx_file_description.erl'
  UNDER_TEST = 'erx_prim_file_under_test'
  TESTS = %w[test/erlang/stand_in/erx_dist.erl test/erlang/erx_prog_path_calls_tests.erl].freeze
  INCLUDES = %w[otp/lib/kernel/src otp/lib/kernel/include build/gen/erlang/apps/erx/include]
             .flat_map { |dir| ['-I', File.join(ROOT, dir)] }.freeze
  # Stock prim_file's own catch expressions, which OTP's preloaded build compiles.
  INHERITED_FLAGS = %w[+nowarn_deprecated_catch].freeze
  RUN_DEADLINE = 300
  # The one resolver of a program's paths, erx_resolver/2, which every path call takes,
  # and the fault that resolves them over the runtime's own table instead: the link case,
  # an operation's, and the rename case must each fail.
  RESOLVER = 'fun(Text, Op, Flags) -> erx_resolve_from(Text, Op, Flags, Table, Cwd) end.'
  OVER_THE_RUNTIMES = 'fun(Text, Op, Flags) -> _ = Table, erx_resolve_from(Text, Op, Flags, erx_table(), Cwd) end.'
  CAUGHT_BY = %w[absolute_link_resolves_over_the_programs_table_test rename_across_two_grants_is_exdev_test].freeze
  # The X_OK rule's entry half (erx_file_remote:runs/2), and the fault that drops it, so a
  # file with an execute bit runs through any entry: access(2) must catch it.
  RUNS = '    Rights =:= rx andalso executable(Mode).'
  RUNS_ANYWHERE = '    _ = Rights, executable(Mode).'
  LISTING = 'erlang/apps/erx/src/erx_prog_listing.erl'
  # The listing of a directory read whole, the release's or an image's, and of a mount
  # point's qid, each with a seeded fault the image case must catch: a page that skips
  # the entry after its offset, a page whose offsets run one ahead, and a mount entry
  # whose qid path is 0, as when the table held no qid for it.
  LISTING_FAULTS = {
    'a skipped entry' => [LISTING, 'taken(Offset + 1, Count, Size,', 'taken(Offset + 2, Count, Size,'],
    'a wrong next offset' => [LISTING, '[{Qid, I, Type, Name} || I <- taken(', '[{Qid, I + 1, Type, Name} || I <- taken('],
    'a mount qid of 0' => [DESCRIPTION, '{Name, {?ERX_P9_QTDIR, 0, stat_inode(', '{Name, {?ERX_P9_QTDIR, 0, 0 * stat_inode(']
  }.freeze
  IMAGE_CASE = 'an_image_directory_lists_as_its_reader_does_test'

  def test_the_cases_pass
    output, status = eunit(File.read(File.join(ROOT, PRIM_FILE)))
    assert status.success?, output
  end

  def test_a_path_resolved_over_the_runtimes_table_is_caught
    source = File.read(File.join(ROOT, PRIM_FILE))
    assert_equal 1, source.scan(RESOLVER).size, 'the resolver not found once'
    output, status = eunit(source.sub(RESOLVER) { OVER_THE_RUNTIMES })
    refute status.success?, "the cases passed\n#{output}"
    # Each case must fail on an assertion, a wrong answer, not on a crash.
    CAUGHT_BY.each { |name| assert_match(/#{Regexp.escape(name)}[^\n]*\*failed\*\n(?:(?!\*failed\*).)*?\*\*error:\{assert/m, output, name) }
  end

  # The core-only run's mark on every other entry (erx_core_call_at/3), and the fault that
  # keeps an entry's provider, so a path call on a grant runs in the handler's process.
  CORE_ONLY = 'erx_core_only(Entry) -> Entry#{provider := elsewhere}.'
  ANY_ENTRY = 'erx_core_only(Entry) -> Entry.'
  CORE_ONLY_CASE = 'a_path_call_off_the_core_is_elsewhere_test'

  def test_a_path_call_off_the_core_run_by_the_core_is_caught
    source = File.read(File.join(ROOT, PRIM_FILE))
    assert_equal 1, source.scan(CORE_ONLY).size, 'the core-only mark not found once'
    output, status = eunit(source.sub(CORE_ONLY) { ANY_ENTRY })
    refute status.success?, "the cases passed\n#{output}"
    assert_match(/#{CORE_ONLY_CASE}[^\n]*\*failed\*\n(?:(?!\*failed\*).)*?\*\*error:\{assert/m, output)
  end

  def test_x_ok_through_an_entry_without_rx_is_caught
    remote = File.read(File.join(ROOT, ErlangBuild::FILE_REMOTE))
    assert_equal 1, remote.scan(RUNS).size, 'the X_OK rule not found once'
    output, status = eunit(File.read(File.join(ROOT, PRIM_FILE)), ErlangBuild::FILE_REMOTE => remote.sub(RUNS) { RUNS_ANYWHERE })
    refute status.success?, "the cases passed\n#{output}"
    assert_match(/access_answers_as_freebsd_test[^\n]*\*failed\*\n(?:(?!\*failed\*).)*?\*\*error:\{assert/m, output)
  end

  LISTING_FAULTS.each do |fault, (path, sound, seeded)|
    define_method("test_#{fault.tr(' ', '_')}_is_caught") do
      text = File.read(File.join(ROOT, path))
      assert_equal 1, text.scan(sound).size, "#{fault}: the sound text not found once"
      output, status = eunit(File.read(File.join(ROOT, PRIM_FILE)), path => text.sub(sound) { seeded })
      refute status.success?, "#{fault}: the cases passed\n#{output}"
      assert_match(/#{IMAGE_CASE}[^\n]*\*failed\*\n(?:(?!\*failed\*).)*?\*\*error:\{assert/m, output, fault)
    end
  end

  private

  # Runs the cases with erXos's prim_file as prim_file, and Seeded, a module's path to
  # the text compiled in its place; the 9P client's text takes the stand-in fid.
  def eunit(prim_file, seeded = {})
    Dir.mktmpdir('erx-prog-path-calls-test') do |work|
      remote = seeded.fetch(ErlangBuild::FILE_REMOTE) { File.read(File.join(ROOT, ErlangBuild::FILE_REMOTE)) }
      description = seeded.fetch(DESCRIPTION) { File.read(File.join(ROOT, DESCRIPTION)) }.gsub('prim_file:', "#{UNDER_TEST}:")
      ErlangBuild.compile(work, applications: %w[erx erx_files], tests: TESTS,
                                replaced: seeded.merge(ErlangBuild::FILE_REMOTE => remote,
                                                       DESCRIPTION => description),
                                includes: %w[otp/lib/kernel/include])
      compile_under_test(work, prim_file)
      ErlangBuild.capture_eunit({ 'ERX_EROFS_FIXTURES' => File.join(ROOT, 'test/fixtures/erofs') },
                                'gtimeout', '-k', '10', RUN_DEADLINE.to_s, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_prog_path_calls_tests'), chdir: work, stdin_data: '')
    end
  end

  # erXos's prim_file, as text, compiled into work under the module name UNDER_TEST.
  def compile_under_test(work, text)
    source = File.join(work, "#{UNDER_TEST}.erl")
    File.write(source, text.sub('-module(prim_file).', "-module(#{UNDER_TEST})."))
    output, status = Open3.capture2e('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERLC'), *ErlangBuild::PRELOADED_FLAGS, *INHERITED_FLAGS,
                                     *INCLUDES, '-o', work, source, chdir: ROOT, stdin_data: '')
    raise ErlangBuild::Error, "erlc failed (#{status}):\n#{output}" unless status.success?
  end
end
