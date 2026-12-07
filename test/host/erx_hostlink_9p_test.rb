# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_hostlink_9p_tests.erl, the EUnit cases of the host link's 9P bridge
# (erx_hostlink_9p's core and erx_hostlink_files over the owner core erx_fs_owner on the
# stand-in tree erx_fs_owner_test_tree, and erx_build's reading of the manifest's
# development flag), compiled from source on stock's emulator (ERX_ERL and ERX_ERLC,
# which make check supplies) with the generated grammars from build/gen; and the seeded
# faults of docs/design-file-requests.md's Tests that the cases must catch.
class ErxHostlink9pTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_files erx_uart].freeze
  TESTS = %w[test/erlang/erx_fs_owner_test_tree.erl test/erlang/stand_in/erx_dist.erl
             test/erlang/erx_hostlink_9p_tests.erl].freeze

  Fault = Data.define(:name, :file, :from, :to, :caught_by)
  FAULTS = [
    # "A flush": Rflush sent at the flush, before the flushed request's reply.
    Fault.new(name: 'rflush_at_the_flush', file: 'erlang/apps/erx_uart/src/erx_hostlink_9p.erl',
              from: 'not pending(Target, Seq, Slots)]', to: 'true]',
              caught_by: 'a_flushed_read_is_answered_before_its_rflush_test'),
    # "The bridge's fids": a rename_open that leaves its open's name as it was.
    Fault.new(name: 'rename_open_keeps_the_old_name', file: 'erlang/apps/erx_files/src/erx_fs_owner.erl',
              from: '{{reply, ok}, renamed(N, Open, {ToDir, ToName}, S1)}', to: '{{reply, ok}, S1}',
              caught_by: 'a_rename_then_a_remove_of_a_fid_acts_on_its_new_name_test')
  ].freeze

  def test_the_bridge_passes_under_eunit
    output, status = eunit
    assert status.success?, output
  end

  FAULTS.each do |fault|
    define_method(:"test_seeded_#{fault.name}_is_caught") do
      source = File.read(File.join(ROOT, fault.file))
      assert_equal 1, source.scan(fault.from).size, "#{fault.file} has no single seed site"
      output, status = eunit(fault.file => source.sub(fault.from, fault.to))
      refute status.success?, output
      assert_match(/#{fault.caught_by}\.\.\.\*failed\*/, output)
    end
  end

  private

  def eunit(seeded = {})
    Dir.mktmpdir('erx-hostlink-9p-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: seeded)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_hostlink_9p_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end
