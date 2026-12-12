# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of test/erlang/httpd_util_tests.erl against the tree's
# httpd_util, otp/lib/inets/src/http_server/httpd_util.erl, compiled with TEST (which exports
# rfc1123_date_at/1) and loaded over stock's.
class HttpdUtilTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  INETS = File.join(ROOT, 'otp/lib/inets')
  TESTS = File.join(ROOT, 'test/erlang/httpd_util_tests.erl')
  SOURCE = File.join(INETS, 'src/http_server/httpd_util.erl')
  DEADLINE = '300'

  def test_the_date_is_stocks_for_its_second
    Dir.mktmpdir('erx-httpd-util') do |work|
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-DTEST', '-I', File.join(INETS, 'src/http_server'),
                                       '-I', File.join(INETS, 'src/inets_app'), '-I', File.join(INETS, 'include'),
                                       '-o', work, SOURCE, TESTS, stdin_data: '')
      assert status.success?, output
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE, ENV.fetch('ERX_ERL'), '-noshell',
                                                 '-pa', work, '-eval', eval_text, chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end

  private

  def eval_text
    ErlangBuild.eunit_eval('httpd_util_tests',
                           before: 'code:purge(httpd_util), {module, httpd_util} = code:load_abs("httpd_util"), ')
  end
end
