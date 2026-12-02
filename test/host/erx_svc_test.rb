# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_svc_tests.erl, the EUnit cases of an app's own tree
# (docs/design-app-trees.md, "A status line", "Serving: `erx_svc`", "Commanding:
# `ctl`"): erx_svc_status's format and parser and erx_svc's process and callbacks, on
# stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies). Each seeded fault
# is a source the design's verification names, or one that removes a rule the tree
# keeps, and the case it breaks.
class ErxSvcTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_files].freeze
  TESTS = %w[test/erlang/erx_svc_tests.erl].freeze
  STATUS = 'erlang/apps/erx/src/erx_svc_status.erl'
  SVC = 'erlang/apps/erx_files/src/erx_svc.erl'

  # A seeded source: what the fault does, the file, the text it replaces, its
  # replacement, and the EUnit case it fails.
  Seed = Data.define(:fault, :file, :text, :replacement, :failing)
  SEEDS = [
    ['a parser that accepts a raw 0x1b in a value', STATUS,
     "\n                andalso element(1, erx_text:unescape_field(Escaped)) =:= ok", '',
     'lines_the_format_does_not_take_are_invalid_test'],
    ['a parser that takes a cut file for a whole one', STATUS,
     'lines(Whole) ++ [partial];', 'lines(Whole);',
     'a_cut_status_ends_partial_test'],
    ['a ctl write taken at any offset', SVC,
     'ctl_line(0, Bytes) when byte_size(Bytes)', 'ctl_line(_, Bytes) when byte_size(Bytes)',
     'a_ctl_write_is_one_line_at_offset_zero_test'],
    ["a handler's end that leaves its commands waiting", SVC,
     'maps:fold(fun(_Tag, #sent{wait = Wait}, Acc) -> answer(Wait, {error, eio}, Acc) end, Ended, Lost);',
     'Ended;',
     'a_handler_that_ends_fails_its_commands_eio'],
    ['a read of the file as it is at the read, not at the open', SVC,
     "read({bytes, Bytes}, Offset, Count, _Fs) ->\n",
     "read({bytes, _}, Offset, Count, Fs) ->\n    Bytes = element(4, row(<<\"status\">>, Fs)),\n",
     'an_open_reads_the_bytes_as_they_were_at_the_open']
  ].map { |fields| Seed.new(*fields) }.freeze

  def test_tree_cases_pass_under_eunit
    eunit({})
  end

  def test_each_seeded_source_fails_its_case
    SEEDS.each do |seed|
      source = File.read(File.join(ROOT, seed.file))
      assert_equal 1, source.scan(seed.text).size, seed.fault
      output = eunit({ seed.file => source.sub(seed.text) { seed.replacement } }, passes: false)
      assert_match(/#{seed.failing}[^\n]*\*failed\*/, output, seed.fault)
    end
  end

  private

  def eunit(replaced, passes: true)
    Dir.mktmpdir('erx-svc-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                                 '-eval', ErlangBuild.eunit_eval('erx_svc_tests'),
                                                 chdir: work, stdin_data: '')
      assert_equal passes, status.success?, output
      output
    end
  end
end
