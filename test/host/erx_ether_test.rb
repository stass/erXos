# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# The `ether` interface's network side (docs/design-wifi.md, "The `ether` interface and
# `wlan0`"): erx_ether's offer check, decoder and facet, and the transport erx_net_ether
# under a driver and a stack (test/erlang/erx_ether_tests.erl), with the test process
# playing the lending domain. Each seeded fault must fail its case.
class ErxEtherTest < Minitest::Test
  include ErxNetEunit

  ETHER = 'erlang/apps/erx_net/erxos/erx_ether.erl'
  TRANSPORT = 'erlang/apps/erx_net/erxos/erx_net_ether.erl'
  ADMIT = 'erlang/apps/erx_net/src/erx_net_admit.erl'
  RUNTIME = 'erlang/apps/erx_net/erxos/erx_net_erxos.erl'
  LENDER = 'erlang/apps/erx_net_client/erxos/erx_ether_lender.erl'
  # erx_net_erxos for the mints its children start from the domain's declaration
  # (erx_serves), each mint reading the system domain's id (erx_kernel_records).
  SOURCES = ['erlang/apps/erx/src/erx.erl', 'erlang/apps/erx/src/erx_facet.erl',
             'erlang/apps/erx/src/erx_serves.erl', 'erlang/apps/erx/src/erx_kernel_records.erl',
             ETHER, TRANSPORT, RUNTIME].freeze
  EXTRA = %w[stand_in/erx_dist].freeze

  # Each fault: the module's source, the text replaced and its replacement, and the case
  # that fails on it.
  FAULTS = {
    # A message of another link taken as this one's: a frame sent to a link that ended would
    # act on the offer that replaced it.
    stale_ref_accepted: [TRANSPORT, '{lent, Lent} -> lender_message(erx_ether_message:decode(Lent, Ref, Mtu, lender), T);',
                         '{lent, Lent} -> lender_message(erx_ether_message:decode(setelement(2, Lent, Ref), Ref, Mtu, lender), T);',
                         /a_stale_message_is_dropped_and_counted/],
    # Another domain's message taken as the lender's: any domain could feed the link.
    stranger_taken: [ADMIT, "lent(Lender, {erx_origin, D, Message}) when D =:= Lender ->",
                     "lent(Lender, {erx_origin, D, Message}) when is_integer(D), is_integer(Lender) ->",
                     /transport_drops_a_message_of_another_link_or_domain/],
    # A credit return past what is outstanding, taken: the driver would hold more of the
    # lender's credit than it granted.
    credit_return_unbounded: [TRANSPORT, 'when Free + N =< Credit ->', 'when Free + N =< Credit + 1 ->',
                              /transmits_stay_within_the_lenders_credit/],
    # A frames message past the credit the driver granted, taken: the driver's mailbox is
    # no longer bounded by its credit.
    past_the_credit_taken: [TRANSPORT, 'Units when Units > Credit ->', 'Units when Units > Credit + 1 ->',
                            /a_frames_message_past_the_credit_is_dropped_whole/],
    # Frames sent past the lender's credit.
    lenders_credit_ignored: [TRANSPORT, 'one(_Frame, #ether{tx_free = 0} = T) ->',
                             'one(_Frame, #ether{tx_free = -1} = T) ->',
                             /transmits_stay_within_the_lenders_credit/],
    # The link supervisor restarted after its medium ended: the name stays taken, and the
    # next offer is answered busy.
    link_restarted: [ETHER, 'restart => temporary,', 'restart => permanent,',
                     /an_offer_starts_a_temporary_link_and_its_end_frees_the_name/],
    # The driver's state taken as up from the offer, before the lender says so.
    up_from_the_offer: [TRANSPORT, 'state => down, tx_limit => Credit,', 'state => up, tx_limit => Credit,',
                        /transport_is_down_until_the_lenders_first_link_message/],
    # The link a lender gave up kept: its late answer leaves the name held, and every later
    # offer of the lender is busy.
    old_link_kept: [ETHER, '_ = supervisor:terminate_child(erx_net_interfaces, Name),', '_ = Name,',
                    /the_lenders_next_offer_replaces_its_late_link/],
    # A driver of another node than the facet's taken: the network domain could have the
    # lender message a process of its own domain without an envelope.
    driver_node_unchecked: [LENDER, 'is_pid(Driver), node(Driver) =:= Node,', 'is_pid(Driver), is_atom(Node),',
                            /the_lender_takes_only_a_driver_of_the_facets_node/],
    # A group address admitted.
    group_address: [ETHER, 'Group band 1 =:= 0,', 'Group band 0 =:= 0,',
                    /offer_admits_exactly_the_interfaces_ranges/],
    # The MTU's upper bound dropped.
    mtu_unbounded: [ETHER, 'Mtu =< ?ERX_ETHER_MTU_MAX,', 'Mtu > 0,', /offer_admits_exactly_the_interfaces_ranges/],
    # The credit's upper bound dropped: a frames message's bound would be the lender's.
    credit_unbounded: [ETHER, 'Credit =< ?ERX_ETHER_CREDIT_MAX ->', 'Credit > 0 ->',
                       /offer_admits_exactly_the_interfaces_ranges/],
    # The all-zero address admitted.
    zero_address: [ETHER, 'Lladdr =/= <<0:48>>,', 'Lladdr =/= <<1:48>>,', /offer_admits_exactly_the_interfaces_ranges/],
    # A mint request of another service taken as this interface's.
    other_service_minted: [ADMIT, "{erx_origin, D, {erx_facet_mint, Tag, Service, Grantee, Principal, Limits}})\n  when",
                           "{erx_origin, D, {erx_facet_mint, Tag, Named, Grantee, Principal, Limits}})\n  when is_atom(Named), is_atom(Service),",
                           /the_mint_takes_its_own_services_requests/],
    # The driver's heap limit not enforced: a lender that ignores its credit queues without
    # bound in the network domain.
    heap_limit_dropped: [TRANSPORT, 'kill => true, error_logger => false,', 'kill => false, error_logger => false,',
                         /a_lender_past_its_credit_is_killed_at_the_heap_limit/],
    # The binaries the driver holds left out of its heap limit: frames, shared binaries,
    # queue past it.
    binaries_uncounted: [TRANSPORT, 'include_shared_binaries => true', 'include_shared_binaries => false',
                         /a_lender_past_its_credit_is_killed_at_the_heap_limit/],
    # The facet not monitored: the driver outlives the grant that started it.
    facet_monitor_dropped: [TRANSPORT, "    _ = erlang:monitor(process, Facet),\n", '',
                            /the_facets_end_stops_the_driver/],
    # The lent interfaces among the stack's own: network_ctl's unit `net` names no link
    # beside a declared wlan0.
    lent_in_interfaces: [RUNTIME, 'units(Interfaces)]}}', 'units(Interfaces ++ [#{name => N} || N <- lent()])]}}',
                         /the_units_never_see_a_lent_interface/],
    # A mint for a service of another interface: the domain would serve a name the
    # manifest lends it under no ether row.
    other_interface_lent: [RUNTIME, 'lists:member({atom_to_binary(Name), ?ERX_SERVICE_ETHER}, erx_serves:declared())',
                           'lists:keymember(atom_to_binary(Name), 1, erx_serves:declared())',
                           /a_declared_ether_service_starts_its_mint/]
  }.freeze

  def test_ether_passes_under_eunit
    assert_erx_net_eunit(:erx_ether_tests, extra: EXTRA, sources: SOURCES)
  end

  FAULTS.each do |name, (source, from, to, caught)|
    define_method("test_seeded_fault_#{name}_fails") do
      text = File.read(File.join(ROOT, source))
      assert_equal 1, text.scan(from).size, "#{source} no longer holds #{from.inspect} once"
      module_name = File.basename(source, '.erl')
      output = refute_erx_net_eunit(:erx_ether_tests, fault: { module_name => [from, to] },
                                                      extra: EXTRA, sources: SOURCES)
      assert_match caught, output
    end
  end
end
