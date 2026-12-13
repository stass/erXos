# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# Counts a connection's garbage collections on a keep-alive exchange
# (test/erlang/erx_tcp_conn_heap_tests.erl, docs/design-network-stack.md, "The
# connection's heap"), and seeds the fault the count exists for: a connection spawned
# without its heap floor.
class ErxTcpConnHeapTest < Minitest::Test
  include ErxNetEunit

  def test_keep_alive_collections_pass_under_eunit
    assert_erx_net_eunit(:erx_tcp_conn_heap_tests)
  end

  def test_a_connection_without_its_floor_collects_too_often
    output = refute_erx_net_eunit(:erx_tcp_conn_heap_tests,
                                  fault: { 'erx_tcp_conn' => ['-define(HEAP_FLOOR, 6772).',
                                                              '-define(HEAP_FLOOR, 233).'] })
    assert_match(/\{(accepted|connected),\s*[0-9.]+\}/, output)
  end
end
