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

  # The seeded failures of the ranking (docs/design-network-stack.md, "Routes root adds",
  # Tests), each failing the case named.
  RANKING_FAULTS = {
    # A ranking without the subnet tier: a lease's route outranks an address's subnet.
    without_the_subnet_tier: [
      :erx_net_route_tests, 'erx_net_route',
      ['rank(Stamp, #{source := connected, metric := Metric}) -> {0, Metric, Stamp};',
       'rank(Stamp, #{source := connected, metric := Metric}) -> {2, Metric, Stamp};'],
      /ranking_over_every_pair_of_states/
    ],
    # A ranking without the manual tier: a lease of a lower metric or an earlier stamp wins.
    without_the_manual_tier: [
      :erx_net_route_tests, 'erx_net_route',
      ['rank(Stamp, #{source := manual, metric := Metric}) -> {1, Metric, Stamp};',
       'rank(Stamp, #{source := manual, metric := Metric}) -> {2, Metric, Stamp};'],
      /ranking_over_every_pair_of_states/
    ],
    # A ranking that ignores the stamp: a tie goes to whichever row the bucket holds first.
    without_the_stamp: [
      :erx_net_route_tests, 'erx_net_route',
      ['rank(Stamp, #{metric := Metric}) -> {2, Metric, Stamp}.',
       'rank(_Stamp, #{metric := Metric}) -> {2, Metric, 0}.'],
      /ranking_over_every_pair_of_states/
    ],
    # erx_net's add without its check of an address's subnet prefix.
    add_without_the_subnet_prefix_check: [
      :erx_net_tables_tests, 'erx_net',
      ['{{ok, #{source := connected}}, _} -> {error, eexist};', '{{ok, #{source := nothing}}, _} -> {error, eexist};'],
      /add_route_asks_the_gateways_interface/
    ],
    # A choice of interface by the least specific address.
    the_least_specific_address: [
      :erx_net_tables_tests, 'erx_net_frame',
      ['[{-Plen, subnet_stamp(Subnet, Plen, Ifname, Routes), Ifname}',
       '[{Plen, subnet_stamp(Subnet, Plen, Ifname, Routes), Ifname}'],
      /the_gateways_interface_is_the_most_specific_address/
    ],
    # A route row that keeps its moment when its source changes: a lease's early classless
    # route hands its moment to the subnet's connected row.
    a_moment_kept_across_sources: [
      :erx_net_tables_tests, 'erx_net_tables',
      ['[{_, _, Since, #{source := Source}}] -> Since;',
       '[{_, _, Since, _}] when is_atom(Source) -> Since;'],
      /an_early_classless_route_hands_no_moment_to_the_subnet/
    ],
    # A manual key that includes the interface: two interfaces both claim one prefix.
    a_manual_key_with_the_interface: [
      :erx_net_tables_tests, 'erx_net_tables',
      ['ets:insert_new(?ROUTES, {manual_key(Row), Pid,', 'ets:insert_new(?ROUTES, {{Pid, manual_key(Row)}, Pid,'],
      /a_manual_default_wins_over_both_leases/
    ]
  }.freeze

  RANKING_FAULTS.each do |name, (tests, mod, fault, failing)|
    define_method("test_seeded_fault_fails_a_ranking_#{name}") do
      output = refute_erx_net_eunit(tests, fault: { mod => fault })
      assert_match(failing, output)
    end
  end

  # The seeded failures of route get (docs/design-network-stack.md, "Routes root adds",
  # Tests), each failing the case named.
  ROUTE_GET_FAULTS = {
    # An answer from the table's lookup alone: a stack address gets its subnet route, not
    # its host route on the loopback interface.
    from_the_lookup: [
      'case erx_net_frame:way(Dst, none, #{}, Snap) of',
      'case case erx_net_route:lookup(Dst, erx_net_frame:routes(Snap)) of {ok, R} -> {ok, #{route => R}}; ' \
      'none -> {error, enetunreach} end of',
      /route_get_unreachable_and_stack_address.*route_get_agrees_with_the_path|route_get_agrees_with_the_path.*route_get_unreachable_and_stack_address/m
    ],
    # An answer that asks the interfaces, as one built through interfaces/0 does.
    asking_the_interfaces: [
      '{ok, D} -> on_configuration(fun(Snap) -> route_on(D, Snap) end);',
      '{ok, D} -> _ = [P ! {admin, status} || {_, P} <- erx_net_tables:interfaces()], ' \
      'on_configuration(fun(Snap) -> route_on(D, Snap) end);',
      /route_get_answers_the_route_the_way_takes/
    ]
  }.freeze

  ROUTE_GET_FAULTS.each do |name, (from, to, failing)|
    define_method("test_seeded_fault_fails_route_get_#{name}") do
      output = refute_erx_net_eunit(:erx_net_tables_tests, fault: { 'erx_net' => [from, to] })
      assert_match(failing, output)
    end
  end

  # A route row that takes a fresh moment each time it is published moves behind the
  # other interface's at every renewal.
  def test_republished_route_losing_its_place_is_caught
    fault = ['[{_, _, Since, #{source := Source}}] -> Since;',
             '[{_, _, _, #{source := Source}}] -> erlang:unique_integer([monotonic]);']
    output = refute_erx_net_eunit(:erx_net_tables_tests, fault: { 'erx_net_tables' => fault })
    assert_match(/first_default_route_carries_the_traffic/, output)
  end
end
