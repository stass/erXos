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
  SOURCES = ['erlang/apps/erx/src/erx_facet.erl', ETHER, TRANSPORT].freeze
  EXTRA = %w[stand_in/erx_dist].freeze

  # Each fault: the module's source, the text replaced and its replacement, and the case
  # that fails on it.
  FAULTS = {
    # A message of another link taken as this one's: a frame sent to a link that ended would
    # act on the offer that replaced it.
    stale_ref_accepted: [TRANSPORT, "ref = Ref, mtu = Mtu} = T) ->\n    lent(erx_ether:decode(Message, Ref, Mtu), T);",
                         "mtu = Mtu} = T) ->\n    lent(erx_ether:decode(Message, element(2, Message), Mtu), T);",
                         /a_stale_message_is_dropped_and_counted/],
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
    # A group address admitted.
    group_address: [ETHER, 'Group band 1 =:= 0,', 'Group band 0 =:= 0,',
                    /offer_admits_exactly_the_interfaces_ranges/],
    # The MTU's upper bound dropped.
    mtu_unbounded: [ETHER, 'Mtu =< ?ERX_ETHER_MTU_MAX,', 'Mtu > 0,', /offer_admits_exactly_the_interfaces_ranges/]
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
