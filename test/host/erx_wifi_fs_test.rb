# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# The wifi tree, erx_wifi_fs and erx_wifi_fs_tree (docs/design-wifi.md, "Control and
# inspection" and "Verification"): their EUnit cases over a real grant and a stand-in
# station on stock's emulator (ERX_ERL and ERX_ERLC), then the cases against a tree with
# one seeded fault each, the faults the design's Verification names, which must fail the
# case named for it.
class ErxWifiFsTest < Minitest::Test
  FS = 'erlang/apps/erx_wifi/src/erx_wifi_fs.erl'
  TREE = 'erlang/apps/erx_wifi/src/erx_wifi_fs_tree.erl'
  SVC = 'erlang/apps/erx_files/src/erx_svc.erl'
  TESTS = %w[test/erlang/erx_wifi_fs_tests.erl].freeze
  ROOT = File.expand_path('../..', __dir__)

  # A fault: the file it edits, the anchor and its replacement, and the failure it must
  # cause.
  Seed = Data.define(:fault, :file, :anchor, :replacement, :failure)

  # A case's name in EUnit's verbose report, marked failed on the same line.
  def self.failed(name) = /#{name}[^\n]*\*failed\*/

  SEEDS = [
    Seed.new(fault: 'a scan answered at once', file: TREE,
             anchor: '{ok, Command} -> {wait, Fs, {ctl, Command, byte_size(Bytes), Offset}};',
             replacement: '{ok, _Command} -> {ok, byte_size(Bytes), Offset};',
             failure: failed('a_scan_is_answered_at_the_scans_end')),
    Seed.new(fault: 'a lower-case country taken', file: FS,
             anchor: 'A =< $Z, B >= $A, B =< $Z ->', replacement: 'A =< $z, B >= $A, B =< $z ->',
             failure: failed('malformed_lines_never_reach_the_station')),
    Seed.new(fault: 'a three-letter country taken', file: FS,
             anchor: '[<<"country">>, <<A, B>> = Country]', replacement: '[<<"country">>, <<A, B, _/binary>> = Country]',
             failure: failed('malformed_lines_never_reach_the_station')),
    Seed.new(fault: 'an ssid of 33 bytes taken', file: FS,
             anchor: 'when byte_size(Name) =< ?ERX_IEEE80211_SSID_MAX,',
             replacement: 'when byte_size(Name) =< ?ERX_IEEE80211_SSID_MAX + 1,',
             failure: failed('malformed_ssid_lines_never_reach_the_station')),
    Seed.new(fault: 'a line over svc_ctl_max reaching the station', file: SVC,
             anchor: 'ctl_line(0, Bytes) when byte_size(Bytes) =< ?ERX_SVC_CTL_MAX ->',
             replacement: 'ctl_line(0, Bytes) when byte_size(Bytes) =< 2 * ?ERX_SVC_CTL_MAX ->',
             failure: failed('a_line_over_svc_ctl_max_never_reaches_the_station'))
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      text = File.read(File.join(ROOT, seed.file))
      assert_equal 1, text.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      output, status = eunit({ seed.file => text.sub(seed.anchor, seed.replacement) })
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_match seed.failure, output, seed.fault
    end
  end

  private

  # Runs the EUnit cases against erx, erx_files and erx_wifi with the given sources
  # replaced; the output and status.
  def eunit(replaced)
    modules = TESTS.map { |path| File.basename(path, '.erl') }.join(', ')
    Dir.mktmpdir('erx-wifi-fs-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_files erx_wifi], tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '600', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval("[#{modules}]"),
                                chdir: work, stdin_data: '')
    end
  end
end
