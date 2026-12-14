# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../fixtures/erlang_build'
require_relative '../fixtures/fat_volumes'
require_relative '../../tools/lib/erx/fsimg'

# Runs test/erlang/erx_media_recovery_tests.erl, the EUnit cases of the media domain's
# rungs of docs/design-recovery.md over the block window stand-in's faults, against
# erx_media compiled from source on stock's emulator (ERX_ERL and ERX_ERLC, which make
# check supplies), over the FAT16 and FAT32 volumes fsimg makes (FatVolumes), and
# seeds the fault each rung's test exists for.
class ErxMediaRecoveryTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_fat erx_media].freeze
  MODULES = %w[erx_media_recovery_tests].freeze
  # The volume suite's fixtures, its helper, the window stand-in with its fault plan, and
  # the tree suite's grant of the media tree.
  HELPERS = %w[erx_media_volume_tests erx_fat_alloc_tests erx_ram_window erx_media_tree_tests
               erx_media_volume_write_tests].freeze
  TESTS = [*(MODULES + HELPERS).map { |name| "test/erlang/#{name}.erl" }, 'test/erlang/apps/erx_wifi_fake_test/src/erx_fault_plan.erl'].freeze
  MEDIUM = 'erlang/apps/erx_media/src/erx_media_medium.erl'
  DRIVE = 'erlang/apps/erx_media/src/erx_media_drive.erl'
  WINDOW = 'test/erlang/erx_ram_window.erl'

  Fault = Data.define(:name, :path, :from, :to, :caught_by)

  # Each fault replaces one passage of a module; the case named in caught_by must fail.
  FAULTS = [
    Fault.new(name: "the volume's window call with no deadline of its own", path: MEDIUM,
              from: 'gen_server:call(Proxy, Request, ?WINDOW_TIMEOUT)', to: 'gen_server:call(Proxy, Request, infinity)',
              caught_by: 'dropped_request'),
    Fault.new(name: 'the volumes kept across the end of an unclean window', path: DRIVE,
              from: "    stop(Sup),\n    Held\#{table := Table", to: "    _ = Sup,\n    Held\#{table := Table",
              caught_by: 'unclean_break'),
    Fault.new(name: "the volumes not monitored as the medium's writers", path: DRIVE,
              from: 'writers := maps:from_list([{Pid, monitor(process, Pid)} || {_N, _V, Pid} <- volumes(Held)])',
              to: 'writers := maps:from_list([])',
              caught_by: 'a_volume_s_crash_ends_its_medium_and_the_next_walk_mounts_it_afresh_test_/0-fun-1-'),
    Fault.new(name: 'the ask after a discard removed', path: DRIVE,
              from: '{admitted, Kept} -> asked(State#{asks := Kept});',
              to: '{admitted, _Kept} -> {reply, {error, no_medium}, State};',
              caught_by: 'a_volume_s_crash_ends_its_medium_and_the_next_walk_mounts_it_afresh_test_/0-fun-1-'),
    Fault.new(name: "the pace's refusal removed", path: DRIVE,
              from: '{refused, _Until} -> {reply, {error, eio}, State}',
              to: '{refused, _Until} -> asked(State)',
              caught_by: 'the_ask_after_a_discard_is_paced_and_status_still_reads_test_/0-fun-8-'),
    Fault.new(name: "an unclean window's end handing back its volatile part", path: WINDOW,
              from: '#{medium := Medium, durable := Durable} = S,', to: '#{medium := Medium, written := Durable} = S,',
              caught_by: 'unclean_break')
  ].freeze

  def self.images
    @images ||= Dir.mktmpdir('erx-media-recovery-images').tap do |directory|
      FatVolumes.write(directory, root: ROOT)
      Minitest.after_run { FileUtils.rm_rf(directory) }
    end
  end

  def test_the_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  FAULTS.each_with_index do |fault, index|
    define_method(:"test_seeded_fault_#{index}_is_caught") do
      original = File.read(File.join(ROOT, fault.path))
      assert_equal 1, original.scan(fault.from).size, "#{fault.name}: passage not found once"
      output, status = eunit({ fault.path => original.sub(fault.from) { fault.to } })
      refute status.success?, "#{fault.name}: the tests passed\n#{output}"
      assert_match(/#{Regexp.escape(fault.caught_by)}\.\.\.(?:(?!erx_media_\w+_tests: ).)*?\*(?:failed|timed out)\*/m,
                   output, fault.name)
    end
  end

  private

  # Compiles the applications with the replaced module texts, and the suite, and runs it.
  def eunit(replaced)
    Dir.mktmpdir('erx-media-recovery-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit({ 'ERX_FAT_IMAGES' => self.class.images, 'ERX_FSIMG' => Erx::Fsimg.locate(root: ROOT) },
                                'gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval("[#{MODULES.join(', ')}]"),
                                chdir: work, stdin_data: '')
    end
  end
end
