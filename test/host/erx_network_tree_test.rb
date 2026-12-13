# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# The network domain's `network` tree, erx_network_tree (docs/design-network-stack.md,
# "Routes root adds", "The control path", "Tests"): its EUnit cases over the stack's
# tables and stand-in interfaces, then each with one seeded fault, which must fail the
# case named for it.
class ErxNetworkTreeTest < Minitest::Test
  include ErxNetEunit

  SOURCES = %w[erlang/apps/erx_files/src/erx_fs.erl erlang/apps/erx_files/src/erx_svc.erl
               erlang/apps/erx_net/erxos/erx_network_tree.erl].freeze

  FAULTS = {
    host_bits_kept: ['erx_network_tree', ['0 ?= Bits band ((1 bsl (32 - Len)) - 1),',
                                          '_ = Bits band ((1 bsl (32 - Len)) - 1),'],
                     /malformed_lines_are_einval/],
    leading_zero_read: ['erx_network_tree', ['First >= $1, First =< $9 ->', 'First >= $0, First =< $9 ->'],
                        /malformed_lines_are_einval/],
    asked_twice: ['erx_network_tree', ['{ok, Command} -> erx_svc:result(answer(run(Command)),',
                                       '{ok, Command} -> run(Command), erx_svc:result(answer(run(Command)),'],
                  /asks_the_gateways_interface_once/],
    any_errno_passed: ['erx_network_tree', ['answer(_Other) -> {error, eio}.', 'answer(Other) -> Other.'],
                       /an_unknown_answer_is_eio|no_tables_is_eio/]
  }.freeze

  def test_eunit_cases_pass
    assert_erx_net_eunit(:erx_network_tree_tests, sources: SOURCES)
  end

  FAULTS.each do |name, (mod, fault, failure)|
    define_method("test_seeded_fault_#{name}_fails") do
      output = refute_erx_net_eunit(:erx_network_tree_tests, sources: SOURCES, fault: { mod => fault })
      assert_match failure, output
    end
  end
end
