# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# Runs the EUnit cases of receive-buffer autosizing (test/erlang/erx_tcp_autorcvbuf_tests.erl):
# the rule's exact bounds, the module against a model of FreeBSD's tcp_autorcvbuf, the
# grant's answers through the step and the grant's `buffers` limit, with seeded faults that
# let growth run past sb_max_adj, ignore the grant's refusal, move the fill bound or never
# start a new period.
class ErxTcpAutorcvbufTest < Minitest::Test
  include ErxNetEunit

  # Each fault: the module, its exact text, the faulty text, and the case that must fail.
  SEEDED = {
    # uipc_sockbuf.c:659: growth stops at the last size sbreserve grants.
    growth_never_stops: ['erx_tcp_autorcvbuf', '{Grows, Bytes =< ?SB_MAX_ADJ}', '{Grows, Bytes =< ?AUTORCVBUF_MAX}',
                         'stops_at_the_largest_buffer'],
    # tcp_input.c:1934-1937: a refused reservation turns autosizing off.
    refusal_ignored: ['erx_tcp_autorcvbuf', "refused(Tcb) ->\n    Tcb#tcb{rcv_auto = off}.",
                      "refused(Tcb) ->\n    Tcb.", 'model_agrees'],
    refusal_not_dispatched: ['erx_tcp', '{erx_tcp_autorcvbuf:refused(Tcb), []}', '{Tcb, []}',
                             'grant_limit_bounds_growth_across_connections'],
    # tcp_input.c:1474: strictly more than 3/8 of the buffer.
    fill_bound_off_by_one: ['erx_tcp_autorcvbuf', 'Count > Hiwat div 2 div 4 * 3',
                            'Count >= Hiwat div 2 div 4 * 3', 'grows_past_three_eighths'],
    # tcp_input.c:1480-1482: a decision starts the next period afresh.
    period_never_restarts: ['erx_tcp_autorcvbuf',
                            "{true, true} -> {Tcb#tcb{rcv_auto = #period{}}, [{reserve_buffer, rcv, Bytes}]};",
                            "{true, true} -> {Tcb, [{reserve_buffer, rcv, Bytes}]};", 'model_agrees']
  }.freeze

  def test_autorcvbuf_cases_pass_under_eunit
    assert_erx_net_eunit(:erx_tcp_autorcvbuf_tests)
  end

  SEEDED.each do |name, (mod, exact, faulty, failing)|
    define_method("test_seeded_#{name}_is_caught") do
      output = refute_erx_net_eunit(:erx_tcp_autorcvbuf_tests, fault: { mod => [exact, faulty] })
      assert_match(/#{failing}/, output)
    end
  end
end
