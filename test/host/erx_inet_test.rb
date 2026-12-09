# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'erx_net_eunit'

# Runs the EUnit cases of inet:getifaddrs/0's answer on erXos,
# test/erlang/erx_inet_tests.erl: erx_inet:ifaddrs/1 over the grant's interface records.
class ErxInetTest < Minitest::Test
  include ErxNetEunit

  def test_getifaddrs_answer_passes_under_eunit
    assert_erx_net_eunit(:erx_inet_tests)
  end
end
