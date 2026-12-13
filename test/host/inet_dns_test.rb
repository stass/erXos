# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of test/erlang/inet_dns_tests.erl against the tree's inet_dns and
# inet_res, otp/lib/kernel/src, loaded over the kernel's, so the run is -nostick.
class InetDnsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  KERNEL = File.join(ROOT, 'otp/lib/kernel')
  TESTS = File.join(ROOT, 'test/erlang/inet_dns_tests.erl')
  SOURCES = %w[inet_dns inet_res].map { |name| File.join(KERNEL, "src/#{name}.erl") }.freeze
  DEADLINE = '300'

  def test_the_trees_resolver_cases_pass_under_eunit
    Dir.mktmpdir('erx-inet-dns') do |work|
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', File.join(KERNEL, 'src'),
                                       '-I', File.join(KERNEL, 'include'), '-o', work, *SOURCES, TESTS, stdin_data: '')
      assert status.success?, output
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE, ENV.fetch('ERX_ERL'), '-noshell',
                                                 '-nostick', '-pa', work, '-eval', eval_text, chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end

  private

  def eval_text
    ErlangBuild.eunit_eval('inet_dns_tests', before: SOURCES.map { |source| load_text(File.basename(source, '.erl')) }.join)
  end

  def load_text(name) = "code:purge(#{name}), {module, #{name}} = code:load_abs(\"#{name}\"), "
end
