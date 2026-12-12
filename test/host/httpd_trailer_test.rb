# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of test/erlang/httpd_trailer_tests.erl against the tree's
# http_chunk, otp/lib/inets/src/http_lib/http_chunk.erl, loaded over stock's.
class HttpdTrailerTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  INETS = File.join(ROOT, 'otp/lib/inets')
  TESTS = File.join(ROOT, 'test/erlang/httpd_trailer_tests.erl')
  SOURCE = File.join(INETS, 'src/http_lib/http_chunk.erl')
  DEADLINE = '300'

  def test_a_trailer_sets_no_header_field_inets_interprets
    Dir.mktmpdir('erx-httpd-trailer') do |work|
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', File.join(INETS, 'src/http_lib'),
                                       '-I', File.join(INETS, 'include'), '-o', work, SOURCE, TESTS,
                                       stdin_data: '')
      assert status.success?, output
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE, ENV.fetch('ERX_ERL'), '-noshell',
                                                 '-pa', work, '-eval', eval_text, chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end

  private

  def eval_text
    ErlangBuild.eunit_eval('httpd_trailer_tests',
                           before: 'code:purge(http_chunk), {module, http_chunk} = code:load_abs("http_chunk"), ')
  end
end
