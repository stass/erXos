# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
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

    ## Next
    | `erx_not_a_call` | x | x | x | x |
  MD
  HEADER = "int erx_vm_reserve(void);\nint erx_vm_commit(void);\nint erx_space_protect(void);\n" \
           "int erx_firmware_request(void);\n/* erx_dma_map(void) is a comment */\n"
  CALLING = "static bool\ncase_a(void)\n{\n\treturn (erx_vm_reserve() == 0 && erx_vm_commit() == 0 &&\n" \
            "\t    erx_space_protect() == 0);\n}\n"

  def tree(cases: CALLING, elsewhere: "erx_firmware_request test/guest/firmware.c\n", extra: {})
    { COVERAGE::TABLE => TABLE, COVERAGE::ABI => "call debug_log 1\n", 'liberx/backend/api.h' => HEADER,
      CASES => cases, COVERAGE::ELSEWHERE => elsewhere,
      'test/guest/firmware.c' => "erx_firmware_request(0, 0);\n", **extra }
  end

  def found(files) = COVERAGE.violations(files).map(&:to_s)

  def test_the_tree_passes
    listed = IO.popen(['git', '-C', ROOT, 'ls-files', '-co', '--exclude-standard'], &:read).split("\n")
    paths = listed.select { |path| COVERAGE.covers?(path) }
    paths += COVERAGE.entry_paths(File.read(File.join(ROOT, COVERAGE::ELSEWHERE))) & listed
    assert_empty found(paths.uniq.to_h { |path| [path, File.binread(File.join(ROOT, path))] })
  end

  # The table's names: a continuation, a wildcard and arguments, from its own section only.
  def test_the_table_s_calls
    assert_equal %w[erx_vm_reserve erx_vm_commit erx_space_protect erx_dma_* erx_firmware_request],
                 COVERAGE.table_calls(TABLE)
    assert_empty found(tree)
  end

  # The check's seed: a case's call removed, with no entry for it.
  def test_a_call_with_no_case_and_no_entry_fails
    assert_equal ['function-API coverage: erx_vm_commit: liberx declares it, but no case calls it and ' \
                  "#{COVERAGE::ELSEWHERE} does not list it"],
                 found(tree(cases: CALLING.sub('erx_vm_commit() == 0 &&', '')))
  end

  def test_a_call_in_a_comment_is_no_case
    assert_equal 1, found(tree(cases: CALLING.sub('erx_vm_commit() == 0 &&', '/* erx_vm_commit() */'))).size
  end

  # A call of the ABI is declared though no header in the tree is; a wildcard that no
  # header declares needs nothing.
  def test_an_abi_call_needs_a_case
    table = TABLE.sub('| cache maintenance |', '| `erx_debug_log` |')
    assert_equal 1, found(tree.merge(COVERAGE::TABLE => table)).size
    assert_empty found(tree(cases: "#{CALLING}int f(void) { return (erx_debug_log(0)); }\n").merge(COVERAGE::TABLE => table))
  end

  def test_stale_entries_fail
    assert_match(/has no such call/, found(tree(elsewhere: "erx_firmware_request test/guest/firmware.c\nerx_gone x\n")).first)
    assert_match(/a case calls it/, found(tree(elsewhere: "erx_firmware_request test/guest/firmware.c\n" \
                                                          "erx_vm_reserve test/guest/firmware.c\n")).first)
    assert_match(/is not a project file/, found(tree(elsewhere: "erx_firmware_request test/missing.c\n")).first)
    assert_match(/does not name it/, found(tree(extra: { 'test/guest/firmware.c' => "nothing\n" })).first)
  end

  def test_a_malformed_or_repeated_entry_is_refused
    assert_raises(Erx::Error) { found(tree(elsewhere: "erx_firmware_request\n")) }
    assert_raises(Erx::Error) { found(tree(elsewhere: "erx_firmware_request a\nerx_firmware_request a\n")) }
  end
end
