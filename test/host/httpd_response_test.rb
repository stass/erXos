# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of test/erlang/httpd_response_tests.erl against the tree's
# httpd_response, otp/lib/inets/src/http_server/httpd_response.erl, loaded over stock's.
class HttpdResponseTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  INETS = File.join(ROOT, 'otp/lib/inets')
  TESTS = File.join(ROOT, 'test/erlang/httpd_response_tests.erl')
  SOURCE = File.join(INETS, 'src/http_server/httpd_response.erl')
  DEADLINE = '300'

  def test_an_answer_with_a_body_is_one_send
    Dir.mktmpdir('erx-httpd-response') do |work|
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', File.join(INETS, 'src/http_server'),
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
    ErlangBuild.eunit_eval('httpd_response_tests',
                           before: 'code:purge(httpd_response), {module, httpd_response} = code:load_abs("httpd_response"), ')
  end
end
