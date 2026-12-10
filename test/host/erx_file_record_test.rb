# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/generated'
require_relative '../fixtures/erlang_build'

# The record's binary form in Erlang (docs/design-file-requests.md#the-records-binary-form):
# test/erlang/erx_file_record_tests.erl, the EUnit cases of the generated erx_file_record
# beside erx_file_grammar, run on stock's emulator (ERX_ERL and ERX_ERLC). Each seeded
# fault of the codec must fail the case named beside it.
class ErxFileRecordTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  SOURCE = 'otp/erts/preloaded/src'
  CODEC = File.join(ROOT, Erx::Generated::OUTPUT, SOURCE, 'erx_file_record.erl')
  GRAMMAR = File.join(ROOT, Erx::Generated::OUTPUT, SOURCE, 'erx_file_grammar.erl')

  def test_codec_cases_pass_under_eunit
    output, status = eunit(File.binread(CODEC))
    assert status.success?, output
  end

  # A seeded fault of the generated codec, the case that must catch it, and the edit. The
  # codec encodes every term it builds and compares the bytes, so that comparison alone
  # refuses a version, a length, a padding byte or a member of the other form not its own.
  MUTANTS = {
    'the one encoding left unchecked, so a padding byte passes' =>
      ['refusals_test', 'encode(Form, Record) =:= Bytes orelse throw(einval)', 'true'],
    'the grammar left uncalled, so a named value of the other form passes' =>
      ['other_form_test', 'erx_file_grammar:decode(Form, Record)', '{ok, Record}']
  }.freeze

  MUTANTS.each do |name, (test, from, to)|
    define_method("test_seeded_fault_#{name.tr(' ,', '__')}") do
      text = File.binread(CODEC)
      assert_equal 1, text.scan(from).size, "#{name}: the edit must hit exactly one place"
      output, status = eunit(text.sub(from, to))
      refute status.success?, "seeded fault not caught: #{name}"
      assert_match(/#{test}/, output, "seeded fault not caught by #{test}: #{name}")
    end
  end

  private

  def eunit(codec_text)
    Dir.mktmpdir('erx-file-record-test') do |work|
      File.binwrite(File.join(work, 'erx_file_record.erl'), codec_text)
      sources = [File.join(work, 'erx_file_record.erl'), GRAMMAR,
                 File.join(ROOT, 'test/erlang/erx_file_grammar_tests.erl'),
                 File.join(ROOT, 'test/erlang/erx_file_record_tests.erl')]
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-Werror', '-o', work, *sources, stdin_data: '')
      assert status.success?, output
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_file_record_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end
