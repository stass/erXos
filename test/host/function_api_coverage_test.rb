# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'set'
require_relative '../../tools/lib/erx/function_api_coverage'

# The build check that every call of the call table has a function-API case or an entry
# saying where it is tested (tools/lib/erx/function_api_coverage.rb): the tree passes, and
# each seeded violation fails with its own rule.
class FunctionApiCoverageTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  COVERAGE = Erx::FunctionApiCoverage
  CASES = 'test/guest/function_api/cases.c'
  TABLE = <<~MD
    # Fiasco

    ## The call table

    | erXos call | Consumer | Body | Result | Downside |
    | --- | --- | --- | --- | --- |
    | `erx_vm_reserve`, `_commit`, `erx_space_protect` | malloc | service | correct | none |
    | cache maintenance | BeamAsm | local | correct | none |
    | `erx_dma_*`, `erx_firmware_request(resource, index)` | none | none | `ERX_ENOTSUP` | FD12 |

    | Topic | Asked on |
    | --- | --- |
    | `erx_topic_not_a_call` | x |

    ## Next
    | `erx_not_a_call` | x | x | x | x |
  MD
  CALLING = "static bool\ncase_a(void)\n{\n\treturn (erx_vm_reserve() == 0 && erx_vm_commit() == 0 &&\n" \
            "\t    erx_space_protect() == 0);\n}\n"
  ELSEWHERE = "erx_dma_* docs/todo-liberx.md\nerx_firmware_request test/guest/firmware.c\n"

  def tree(cases: CALLING, elsewhere: ELSEWHERE, extra: {})
    { COVERAGE::TABLE => TABLE, CASES => cases, COVERAGE::ELSEWHERE => elsewhere,
      'test/guest/firmware.c' => "int f(void) { return (erx_firmware_request(0, 0)); }\n",
      'docs/todo-liberx.md' => "* [Low] `erx_dma_*`: no function.\n", **extra }
  end

  def found(files) = COVERAGE.violations(files).map(&:to_s)

  def test_the_tree_passes
    listed = IO.popen(['git', '-C', ROOT, 'ls-files', '-co', '--exclude-standard'], &:read).split("\n").to_set
    assert_empty found(COVERAGE.files(ROOT, listed))
  end

  # The table's names: a continuation, a wildcard and arguments, from its section's first
  # table only.
  def test_the_table_s_calls
    assert_equal %w[erx_vm_reserve erx_vm_commit erx_space_protect erx_dma_* erx_firmware_request],
                 COVERAGE.table_calls(TABLE)
    assert_empty found(tree)
  end

  # The check's seed: a case's call removed, with no entry for it.
  def test_a_call_with_no_case_and_no_entry_fails
    assert_equal ["function-API coverage: erx_vm_commit: no case calls it and #{COVERAGE::ELSEWHERE} does not list it"],
                 found(tree(cases: CALLING.sub('erx_vm_commit() == 0 &&', '')))
  end

  def test_a_call_in_a_comment_is_no_case
    assert_equal 1, found(tree(cases: CALLING.sub('erx_vm_commit() == 0 &&', '/* erx_vm_commit() */'))).size
  end

  # A call that nothing declares still needs its entry.
  def test_an_entry_removed_fails
    assert_equal ["function-API coverage: erx_dma_*: no case calls it and #{COVERAGE::ELSEWHERE} does not list it"],
                 found(tree(elsewhere: ELSEWHERE.lines.last))
  end

  def test_stale_entries_fail
    assert_match(/has no such call/, found(tree(elsewhere: "#{ELSEWHERE}erx_gone x\n")).first)
    assert_match(/a case calls it/, found(tree(elsewhere: "#{ELSEWHERE}erx_vm_reserve test/guest/firmware.c\n")).first)
    assert_match(/is not a project file/, found(tree(elsewhere: "erx_dma_* docs/todo-liberx.md\n" \
                                                               "erx_firmware_request test/missing.c\n")).first)
  end

  # A C file must call the name, outside comments; any other file must name it as a word.
  def test_an_entry_s_file_must_call_or_name_it
    mention = { 'test/guest/firmware.c' => "/* erx_firmware_request(0, 0) */\nerx_firmware_request_t x;\n" }
    assert_equal ["function-API coverage: #{COVERAGE::ELSEWHERE}: erx_firmware_request: test/guest/firmware.c " \
                  'does not call it'],
                 found(tree(extra: mention))
    assert_match(/does not name it/, found(tree(extra: { 'docs/todo-liberx.md' => "erx_dmax\n" })).first)
  end

  def test_a_malformed_or_repeated_entry_or_a_missing_table_is_refused
    assert_raises(Erx::Error) { found(tree(elsewhere: "erx_firmware_request\n")) }
    assert_raises(Erx::Error) { found(tree(elsewhere: "#{ELSEWHERE}erx_firmware_request a\n")) }
    assert_raises(Erx::Error) { found(tree.except(COVERAGE::TABLE)) }
  end
end
