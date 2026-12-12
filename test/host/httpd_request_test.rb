# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of test/erlang/httpd_request_tests.erl: the tree's httpd_request
# and http_request, loaded over stock's, against stock's own source of both, shipped in
# the install ERX_ERL runs from, compiled as httpd_request_stock and http_request_stock.
# The tree's uri_string and httpd_util are loaded too, so both run on the tree's
# normalization.
class HttpdRequestTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  INETS = File.join(ROOT, 'otp/lib/inets')
  TESTS = File.join(ROOT, 'test/erlang/httpd_request_tests.erl')
  TREE = %w[src/http_lib/http_request.erl src/http_server/httpd_request.erl].freeze
  NORMALIZERS = [File.join(ROOT, 'otp/lib/stdlib/src/uri_string.erl'),
                 File.join(INETS, 'src/http_server/httpd_util.erl')].freeze
  DEADLINE = '300'

  def test_requests_parse_as_stock_but_cheaper
    Dir.mktmpdir('erx-httpd-request') do |work|
      stock = stock_copies(work)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), *includes, '-o', work,
                                       *TREE.map { |path| File.join(INETS, path) }, *NORMALIZERS, *stock, TESTS,
                                       stdin_data: '')
      assert status.success?, output
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE, ENV.fetch('ERX_ERL'), '-noshell',
                                                 '-pa', work, '-eval', eval_text, chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end

  private

  def includes = ['-I', File.join(INETS, 'src/http_server'), '-I', File.join(INETS, 'src/http_lib'),
                  '-I', File.join(INETS, 'src/inets_app'), '-I', File.join(INETS, 'include')]

  # Stock's two modules under their _stock names, each calling the other's stock copy.
  def stock_copies(work)
    inets = Dir.glob(File.join(File.dirname(ENV.fetch('ERX_ERL')), '../lib/erlang/lib/inets-*')).fetch(0)
    TREE.map do |path|
      name = File.basename(path, '.erl')
      text = File.read(File.join(inets, path))
                 .sub("-module(#{name}).", "-module(#{name}_stock).")
                 .gsub('http_request:', 'http_request_stock:')
      File.join(work, "#{name}_stock.erl").tap { |copy| File.write(copy, text) }
    end
  end

  def eval_text
    load = [*TREE, *NORMALIZERS].map { |path| File.basename(path, '.erl') }.map do |name|
      "code:unstick_mod(#{name}), code:purge(#{name}), {module, #{name}} = code:load_abs(\"#{name}\"), "
    end.join
    ErlangBuild.eunit_eval('httpd_request_tests', before: load)
  end
end
