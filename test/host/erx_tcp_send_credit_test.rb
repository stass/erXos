# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# Runs the EUnit cases of send credit, both sides (test/erlang/erx_tcp_send_credit_tests.erl),
# and two seeded failures: a connection that returns credit only once its send buffer is
# empty, so a sender behind a slow reader waits for the whole buffer to drain; and a socket
# process that hands the connection a piece past its credit.
class ErxTcpSendCreditTest < Minitest::Test
  include ErxNetEunit

  AT_HALF = '(Short >= Hiwat div 2 orelse Idle)'
  WHEN_EMPTY = '(Idle andalso erx_tcp_sndbuf:size(Buf) =:= 0)'
  WITHIN_CREDIT = 'Len = min(min(?PIECE, Credit), byte_size(Rest)),'
  PAST_CREDIT = 'Len = min(?PIECE, byte_size(Rest)),'

  def test_send_credit_cases_pass_under_eunit
    assert_erx_net_eunit(:erx_tcp_send_credit_tests)
  end

  def test_credit_not_returned_is_caught
    output = refute_erx_net_eunit(:erx_tcp_send_credit_tests, fault: { 'erx_tcp' => [AT_HALF, WHEN_EMPTY] })
    assert_match(/grant_at_half_the_buffer/, output)
  end

  def test_a_piece_past_the_credit_is_caught
    output = refute_erx_net_eunit(:erx_tcp_send_credit_tests,
                                  fault: { 'erx_gen_tcp_core' => [WITHIN_CREDIT, PAST_CREDIT] })
    assert_match(/credit_exceeded/, output)
  end
end
