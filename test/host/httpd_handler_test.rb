# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of test/erlang/httpd_handler_tests.erl: httpd on stock's request
# handler and httpd_socket, then on the tree's, otp/lib/inets/src/http_server/
# httpd_request_handler.erl and httpd_socket.erl, compiled into tree/ off the code path, once with its own N and once with N = 2, so the
# passive notice comes every second delivery.
class HttpdHandlerTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  INETS = File.join(ROOT, 'otp/lib/inets')
  TESTS = File.join(ROOT, 'test/erlang/httpd_handler_tests.erl')
  SOURCES = %w[httpd_request_handler httpd_socket].map { |m| File.join(INETS, "src/http_server/#{m}.erl") }
  DEADLINE = '300'

  def test_answers_as_stock_at_its_own_n = answers_as_stock

  def test_answers_as_stock_at_n_two = answers_as_stock(active_n: 2)

  private

  def answers_as_stock(active_n: nil)
    Dir.mktmpdir('erx-httpd-handler') do |work|
      tree = File.join(work, 'tree').tap { |dir| Dir.mkdir(dir) }
      define = active_n ? ["-DHTTPD_ACTIVE_N=#{active_n}"] : []
      compile(*define, '-o', tree, *SOURCES)
      compile('-o', work, TESTS)
      env = active_n ? { 'HTTPD_ACTIVE_N' => active_n.to_s } : {}
      output, status = ErlangBuild.capture_eunit(env, 'gtimeout', '-k', '10', DEADLINE, ENV.fetch('ERX_ERL'), '-noshell',
                                                 '-pa', work, '-eval', ErlangBuild.eunit_eval('httpd_handler_tests'),
                                                 chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end

  def compile(*arguments)
    output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', File.join(INETS, 'src/http_server'),
                                     '-I', File.join(INETS, 'src/http_lib'), '-I', File.join(INETS, 'src/inets_app'),
                                     '-I', File.join(INETS, 'include'), *arguments, stdin_data: '')
    assert status.success?, output
  end
end
