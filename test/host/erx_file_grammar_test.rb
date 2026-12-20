# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/generated'
require_relative '../fixtures/erlang_build'

# The file record's term grammar: test/erlang/erx_file_grammar_tests.erl, the EUnit cases
# of the generated erx_file_grammar, run on stock's emulator (ERX_ERL and ERX_ERLC, which
# make check supplies) against the module the build generates and against ones generated
# from tables with a seeded fault, which must fail; and the table's refusals of malformed
# record declarations.
class ErxFileGrammarTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The generated module the cases run against is in build/gen.
  Erx::Generated.ensure(root: ROOT)
  GENERATED = 'otp/erts/preloaded/src/erx_file_grammar.erl'
  TABLE = 'abi/protocols/file.txt'
  NAME_KIND = 'text name max @name_max utf8 refuse nul slash empty dot dotdot'

  def test_grammar_cases_pass_under_eunit
    output, status = eunit(File.binread(File.join(ROOT, Erx::Generated::OUTPUT, GENERATED)))
    assert status.success?, output
  end

  # Seeded fault: the name bound removed from the table, so an over-long name decodes.
  def test_a_table_without_the_name_bound_fails_the_cases
    output, status = eunit(generated(NAME_KIND => NAME_KIND.sub('@name_max', '@prog_path_max')))
    refute status.success?, output
    assert_match(/name_test/, output)
  end

  # Seeded fault: a place's names admit "..", so a walk could climb out of its grant.
  # The table refuses such a name kind, and a module whose name check admits ".." fails
  # the cases.
  def test_names_that_admit_dotdot_are_refused
    error = assert_raises(Erx::Error) { validate(File.binread(table_path(ROOT)).sub(NAME_KIND, NAME_KIND.delete_suffix(' dotdot'))) }
    assert_match(/place is a union of cases ATOM INTEGER NAMES/, error.message)
    source = File.binread(File.join(ROOT, Erx::Generated::OUTPUT, GENERATED))
    admitting = source.sub(/(^is_name\(Value\) ->\n(?:.*\n)*?)        andalso Value =\/= <<"\.\.">>\n/, '\1')
    refute_equal source, admitting, 'the seed must remove the ".." test from is_name/1'
    output, status = eunit(admitting)
    refute status.success?, output
    assert_match(/dotdot_test/, output)
  end

  # Seeded fault: a time's now no longer pins its seconds to 0, so {5, now} decodes,
  # a time whose bytes the binary decoder refuses.
  def test_a_now_with_seconds_fails_the_cases
    source = File.binread(File.join(ROOT, Erx::Generated::OUTPUT, GENERATED))
    seeded = source.sub("(E2 =/= now orelse E1 =:= 0)", 'true')
    refute_equal source, seeded, 'the seed must remove the tuple check of now'
    output, status = eunit(seeded)
    refute status.success?, output
    assert_match(/forms_test/, output)
  end

  # Seeded faults: u64's check one bit short, which refuses 2^63 to 2^64 - 1, or one bit
  # long, which takes 2^64.
  def test_a_u64_check_of_the_wrong_width_fails_the_cases
    source = File.binread(File.join(ROOT, Erx::Generated::OUTPUT, GENERATED))
    %w[63 65].each do |bits|
      seeded = source.sub("andalso Value bsr 64 =:= 0.\n", "andalso Value bsr #{bits} =:= 0.\n")
      refute_equal source, seeded, "the seed must change is_u64/1's width to #{bits}"
      output, status = eunit(seeded)
      refute status.success?, output
      assert_match(/u64_test/, output)
    end
  end

  def test_malformed_record_declarations_are_refused
    {
      "  record odd 90\n    field name name" => /first field is of kind open or place/,
      "  record odd 90\n    field open open\n    field tag u32" => /cannot be named tag/,
      "  record odd 90\n    field open open\n    field e errno" => /cannot be of kind errno/,
      "  record odd 90\n    field open open\n    changes colour" => /changes one of bytes, size, names, attrs/,
      "  record odd 90\n    field open open\n    changes bytes\n    changes bytes" => /duplicate changes/,
      "  record odd 90\n    field open open\n    changes bytes when open" => /open is no boolean field above/,
      "  record odd 90\n    field place place\n    field access access\n    changes bytes when access is all" =>
        /access cannot hold all/,
      "  record odd 90\n    field open open\n    waits when wait\n    field wait boolean" => /wait is no boolean field above/,
      "  record odd 90\n    field open open\n    changes nothing\n    reply qid qid when open" => /open is no boolean field above/,
      "  record odd 90\n    cancels" => /one cancels record/,
      "  record odd 1\n    field open open\n    changes nothing" => /duplicate record number/,
      "  record odd\n    field open open\n    changes nothing" => /expected record NAME NUMBER/,
      "  status held -9" => /declares the statuses wait held walked elsewhere resend once each/,
      "  record ok 91\n    field open open" => /cannot be named ok/,
      "  record close 92\n    field open open\n    changes nothing" => /duplicate record/,
      "  record odd 90\n    field open open" => /changes WHAT... or changes nothing, not both/,
      "  record odd 90\n    field open open\n    changes nothing\n    changes bytes" => /not both/,
      "  record odd 90\n    field open open\n    changes nothing\n    check x.value le_nonempty open.value" =>
        /unknown record member/,
      "  record odd 90\n    field open open\n    colour" => /unknown record member/,
      "  message odd erx_file" => /expected message NAME ATOM FIELD/,
      "  message odd erx_file a a" => /duplicate message field/,
      "  message odd erx_file x_1 x1" => /duplicate message field/,
      "  message record erx_odd a b" => /duplicate message/,
      "  message odd erx_file a b" => /two messages of one atom and size/,
      "  message odd erx_origin a b" => /the runtime's envelope/,
      "  message odd erx_odd a b\n    colour" => /a message takes no members/,
      "  frame odd to erx_file u32" => /record protocol takes no errors, total, version, reader, frame or operation/
    }.each do |addition, message|
      error = assert_raises(Erx::Error) { validate("#{File.binread(table_path(ROOT))}#{addition}\n") }
      assert_match(message, error.message, addition)
    end
  end

  def test_kinds_outside_the_record_shape_are_refused
    {
      '  list names name max @file_names_max' => ['  list names name max @file_names_max ascending',
                                                    /list is ELEMENT max N/],
      '    case open 2 open names link owner' => ['    case open 2 open link owner', /place is a union of cases ATOM INTEGER NAMES/],
      '    case cwd 3 path link caller' => ['    case cwd 3 path caller', /or of cases marked caller ending in link/],
      '    case nofollow 2' => ['    case nofollow 2 caller', /link is a union of the bare cases follow and nofollow, in both forms/],
      '  union lock_type' => ["  union lock_type\n    case set 4 =a", /union case is ATOM \[KIND...\]/],
      'limit file_records u32 16' => ['limit file_slots u32 16', /undefined numeric reference @file_records/]
    }.each do |from, (to, message)|
      text = File.binread(table_path(ROOT))
      error = assert_raises(Erx::Error) { validate(text.sub(from, to)) }
      assert_match(message, error.message, to)
    end
  end

  # A kind word @NAME names a top-level flags type, as @NAME in a bound names a limit:
  # one that names a limit, or nothing, fails generation with its line.
  def test_a_kind_word_names_only_a_flags_type
    %w[@file_records @no_such_flags].each do |word|
      text = File.binread(table_path(ROOT)).sub("    field flags @file_open_flags\n", "    field flags #{word}\n")
      error = assert_raises(Erx::Error) { validate(text) }
      assert_match(/file\.txt:\d+: .*#{word} names no top-level flags type/, error.message)
    end
  end

  # Seeded fault: mkdir's name loses its owner mark, so the caller's form must hold it
  # too and the caller's mkdir without it is refused: the form cases fail.
  def test_a_member_whose_form_is_ignored_fails_the_cases
    output, status = eunit(generated("    field name name owner\n    field mode mode\n" => "    field name name\n    field mode mode\n"))
    refute status.success?, output
    assert_match(/forms_test|every_operation_decodes_test/, output)
  end

  private

  def table_path(root) = File.join(root, TABLE)

  # The module generated from a copy of abi/ whose record table has each edit applied.
  def generated(edits)
    with_table(edits.reduce(File.binread(table_path(ROOT))) { |text, (from, to)| text.sub(from, to) }) do |root|
      Erx::ABI::ProtocolEmitter.outputs(Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: root))).fetch(GENERATED)
    end
  end

  def validate(text)
    with_table(text) { |root| Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: root)) }
  end

  def with_table(text)
    Dir.mktmpdir('erx-file-table-') do |root|
      FileUtils.cp_r(File.join(ROOT, 'abi'), root)
      refute_equal File.binread(table_path(root)), text, 'the edit must change the table'
      File.binwrite(table_path(root), text)
      yield root
    end
  end

  def eunit(module_text)
    Dir.mktmpdir('erx-file-grammar-test') do |work|
      module_path = File.join(work, 'erx_file_grammar.erl')
      File.binwrite(module_path, module_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-Werror', '-o', work, module_path,
                                       File.join(ROOT, 'test/erlang/erx_file_grammar_tests.erl'), stdin_data: '')
      assert status.success?, output
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_file_grammar_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end
