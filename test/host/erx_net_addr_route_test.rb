# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# Runs the EUnit cases of the network stack's addresses and routes:
# erx_net_addr and erx_net_route (test/erlang/erx_net_route_tests.erl),
# erx_in6_src (erx_in6_src_tests.erl) and erx_nd6_rtr (erx_nd6_rtr_tests.erl).
class ErxNetAddrRouteTest < Minitest::Test
  include ErxNetEunit

  def test_route_lookup_and_address_checks_pass_under_eunit
    assert_erx_net_eunit(:erx_net_route_tests)
  end

  def test_route_rows_rank_by_install_order_under_eunit
    assert_erx_net_eunit(:erx_net_tables_tests)
  end

  def test_source_selection_passes_under_eunit
    assert_erx_net_eunit(:erx_in6_src_tests)
  end

  def test_router_advertisements_pass_under_eunit
    assert_erx_net_eunit(:erx_nd6_rtr_tests)
  end

  # A bucket that puts its newest key first gives a tie to the route installed last.
  def test_ties_ranked_newest_first_are_caught
    fault = ['maps:get(Prefix, Bucket, []) ++ [Key]', '[Key | maps:get(Prefix, Bucket, [])]']
    output = refute_erx_net_eunit(:erx_net_route_tests, fault: { 'erx_net_route' => fault })
    assert_match(/equal_routes_rank_by_install_order/, output)
  end

  # A route row that takes a fresh moment each time it is published moves behind the
  # other interface's at every renewal.
  def test_republished_route_losing_its_place_is_caught
    fault = ['[{_, _, Since, _}] -> Since;', '[{_, _, _, _}] -> erlang:unique_integer([monotonic]);']
    output = refute_erx_net_eunit(:erx_net_tables_tests, fault: { 'erx_net_tables' => fault })
    assert_match(/first_default_route_carries_the_traffic/, output)
  end
end
