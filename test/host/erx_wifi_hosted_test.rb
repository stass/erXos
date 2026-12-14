# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../fixtures/sae_crypto'

# Runs the WiFi domain end to end in hosted mode (test/erlang/erx_wifi_hosted_tests.erl;
# docs/design-wifi.md, "Verification", "The fake chip and its air"): erx_wifi_sup's
# station and chip process over the fake chip, the configuration from a stand-in
# `wifi_etc`, the test as the network domain's driver, compiled from source on stock's
# emulator, with the tree's crypto, whose SAE functions the key holder's stand-in calls.
# Then each scenario's seeded fault is planted, and the scenario must fail.
class ErxWifiHostedTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_net_client erx_net erx_blk erx_wifi_client erx_wifi].freeze
  TESTS = %w[test/erlang/erx_wifi_hosted_tests.erl test/erlang/erx_bwfm_tests.erl test/erlang/erx_bwfm_bss_tests.erl
             test/erlang/erx_sdio_standin.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_sdio_fake_card.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake_bytes.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_fault_plan.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_wifi_air.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_wifi_air_net.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_sae_peer.erl
             test/erlang/stand_in/erx_device.erl
             test/erlang/stand_in/erx_irq_line.erl].freeze
  # The stand-ins stock's emulator needs: erx_log's, and erx_bytes's in Erlang for the
  # network stack's codecs the air's network (erx_wifi_air_net) builds its answers with.
  STAND_INS = { 'erlang/apps/erx/src/erx_log.erl' => 'test/fixtures/erx_log_standin.erl',
                'erlang/apps/erx/src/erx_bytes.erl' => 'test/erlang/host_bytes/erx_bytes.erl' }
              .transform_values { |path| File.read(File.join(ROOT, path)) }.freeze
  STATION = 'erlang/apps/erx_wifi/src/erx_wifi_station.erl'
  STA = 'erlang/apps/erx_wifi/src/erx_wifi_sta.erl'
  LEND = 'erlang/apps/erx_wifi/src/erx_bwfm_lend.erl'
  MLME = 'erlang/apps/erx_wifi/src/erx_bwfm_mlme.erl'
  REPORT = 'erlang/apps/erx/src/erx_report.erl'
  SUP = 'erlang/apps/erx_wifi/src/erx_wifi_sup.erl'
  JOIN = 'erlang/apps/erx_wifi/src/erx_wifi_join.erl'
  CHOOSE = 'erlang/apps/erx_wifi/src/erx_wifi_choose.erl'
  SLOTS = 'Item <- Offered, slot_key(Slot, Slots) =/= Key]'
  AIR_NET = 'the_air_answers_dhcp_arp_ping_and_udp_echo_test_'
  MESSAGE_4 = 'message_4_dropped_is_sent_again_and_each_key_installed_once_test_'
  FLOOD = 'a_stalled_holder_under_a_flood_keeps_the_station_bounded_and_joins_test_'

  # The tree's crypto, built once for every case of the run and removed at its end.
  def self.crypto_ebin
    @crypto_ebin ||= begin
      directory = Dir.mktmpdir('erx-wifi-hosted-crypto')
      Minitest.after_run { FileUtils.rm_rf(directory) }
      SaeCrypto.build(File.join(directory, 'crypto'))
    end
  end

  Fault = Data.define(:name, :source, :from, :to, :case_name)
  FAULTS = [
    Fault.new(name: 'the configuration read to its limit, not one byte past it', source: STATION,
              from: 'try read_upto(File, ?ERX_WIFI_CONF_MAX + 1, [])', to: 'try read_upto(File, ?ERX_WIFI_CONF_MAX, [])',
              case_name: 'the_configuration_is_read_from_wifi_etc_test_'),
    Fault.new(name: 'a scan write answered without a scan', source: STA,
              from: 'true -> scan(State, [From], Ctx);', to: 'true -> _ = Ctx, {State, replies([From], ok)};',
              case_name: 'the_country_starts_the_radio_and_a_scan_finds_the_air_test_'),
    Fault.new(name: "the chip's frames forwarded while the port is closed", source: LEND,
              from: 'received(Frames, #lend{port = closed} = L) ->', to: 'received(Frames, #lend{port = never} = L) ->',
              case_name: 'an_open_join_opens_the_port_to_frames_both_ways_test_'),
    Fault.new(name: 'IPv4 not carried', source: LEND,
              from: 'Type =:= ?ERX_WIFI_ETHERTYPE_IPV4 orelse ', to: '',
              case_name: AIR_NET),
    Fault.new(name: 'ARP not carried', source: LEND,
              from: 'Type =:= ?ERX_WIFI_ETHERTYPE_ARP orelse ', to: '', case_name: AIR_NET),
    Fault.new(name: "the access point's deauthentication and the link's loss not ending the connection", source: MLME,
              from: 'when Kind =:= deauth; Kind =:= deauth_ind; Kind =:= disassoc_ind; Kind =:= link, not Link ->',
              to: 'when Kind =:= deauth; Kind =:= disassoc_ind ->',
              case_name: 'the_access_points_deauth_ends_the_link_and_the_station_rejoins_test_'),
    Fault.new(name: "the first start's configuration kept, the file not taken again at a restart", source: STATION,
              from: '{noreply, step({conf, start, Conf()}, Station)}.',
              to: 'Read = persistent_term:get(erx_wifi_seed_conf, Conf()), ' \
                  'persistent_term:put(erx_wifi_seed_conf, Read), {noreply, step({conf, start, Read}, Station)}.',
              case_name: 'a_restarted_domain_reads_the_configuration_again_and_rejoins_test_'),
    Fault.new(name: 'the report filter left out: OTP reports pass whole', source: REPORT,
              from: 'from_otp(#{domain := [otp | _]}) -> true;', to: 'from_otp(#{domain := [otp | _]}) -> false;',
              case_name: 'an_exception_in_the_event_path_restarts_the_domain_without_state_in_its_report_test_'),
    Fault.new(name: "the report filter left out, a parser's exception during a handshake", source: REPORT,
              from: 'from_otp(#{domain := [otp | _]}) -> true;', to: 'from_otp(#{domain := [otp | _]}) -> false;',
              case_name: 'a_parsers_exception_during_a_handshake_restarts_the_domain_without_state_in_its_report_test_'),
    Fault.new(name: 'the supervisor restarting a child, not ending the domain', source: SUP,
              from: 'intensity => 0', to: 'intensity => 1',
              case_name: 'an_exception_in_the_event_path_restarts_the_domain_without_state_in_its_report_test_'),
    Fault.new(name: 'every accepted message 3 installing', source: JOIN,
              from: SLOTS, to: 'Item <- Offered, slot_key(Slot, Slots) =/= Key orelse true]', case_name: MESSAGE_4),
    Fault.new(name: 'a slot filled only at the confirmation', source: JOIN, from: SLOTS,
              to: 'Item <- Offered, slot_key(Slot, maps:filter(fun(_, #{confirmed := C}) -> C end, Slots)) =/= Key]',
              case_name: MESSAGE_4),
    Fault.new(name: 'the `secret` class never assigned', source: JOIN,
              from: 'unopened_class(#{proof := tested}, _Reason) -> secret;',
              to: 'unopened_class(#{proof := tested}, _Reason) -> bss;',
              case_name: 'a_wrong_passphrase_is_secret_failed_after_the_third_join_test_'),
    Fault.new(name: 'a choice that ignores the memory', source: CHOOSE,
              from: 'case erx_wifi_memory:held(Memory, {Bssid, Ssid}, Now) of',
              to: '_ = Memory, case erx_wifi_memory:held(erx_wifi_memory:new(), {Bssid, Ssid}, Now) of',
              case_name: 'the_weaker_twin_is_joined_when_the_stronger_refuses_test_'),
    Fault.new(name: 'unavailable names read as an empty list', source: 'erlang/apps/erx_wifi/src/erx_wifi_keys.erl',
              from: 'listed({error, unavailable}) -> unavailable;', to: 'listed({error, unavailable}) -> {ok, #{}};',
              case_name: 'an_open_impostor_is_refused_while_the_holder_is_unavailable_test_'),
    Fault.new(name: 'SAE silence classed `bss`', source: 'erlang/apps/erx_wifi/src/erx_sae.erl',
              from: "    case tested(Sae) of\n        true -> secret;", to: "    case tested(Sae) of\n        true -> bss;",
              case_name: 'a_silent_sae_impostor_is_secret_failed_after_the_third_exchange_test_'),
    Fault.new(name: 'a memory that counts only ends before the port', source: STA,
              from: 'case Opened =/= none andalso Now - Opened >= ?ERX_WIFI_SHORT_LINK_MS of',
              to: 'case Opened =/= none of',
              case_name: 'a_wpa3_link_deauthenticated_3_s_after_the_port_opens_is_held_as_short_test_'),
    Fault.new(name: 'a chip process that ignores the credit', source: MLME,
              from: 'phase = pending}} = Mlme) when Credit > 0 ->',
              to: 'phase = pending}} = Mlme) when Credit > -1000000 ->', case_name: FLOOD),
    Fault.new(name: 'an unbounded BSS table', source: STA,
              from: '#{} when map_size(Found) < ?ERX_WIFI_BSS_MAX ->', to: '#{} when map_size(Found) >= 0 ->',
              case_name: FLOOD),
    Fault.new(name: 'no scan deadline', source: MLME,
              from: '{Asked ++ [{deadline, Due}], Scanning};', to: '{Asked, Scanning};', case_name: FLOOD),
    Fault.new(name: 'a chip process that does not trap exits, so its terminate/2 never runs',
              source: 'erlang/apps/erx_wifi/src/erx_bwfm.erl', from: "    process_flag(trap_exit, true),\n", to: '',
              case_name: 'a_supervisors_stop_leaves_a_protected_network_test_'),
    Fault.new(name: 'a fallback to PSK after a failed SAE', source: CHOOSE,
              from: '        {Kind, Until} -> {held, Kind, Until}',
              to: "        {bss, _Until} when Akm =:= sae -> {candidate, psk, Pmf};\n        {Kind, Until} -> {held, Kind, Until}",
              case_name: 'an_sae_impostor_brings_no_psk_join_on_a_block_that_allows_both_test_'),
    Fault.new(name: 'a mark the choice does not read', source: CHOOSE,
              from: 'sae_only => Marked orelse Mark =/= none}',
              to: 'sae_only => (Marked orelse Mark =/= none) andalso false}',
              case_name: 'a_transition_disable_mark_refuses_a_psk_impostor_across_a_restart_test_'),
    Fault.new(name: "a join's Transition Disable indication never made the station's mark", source: STA,
              from: 'marks := lists:usort(Disabled ++ Marks)}', to: 'marks := Marks}',
              case_name: 'a_transition_disable_mark_the_holder_cannot_take_is_kept_by_the_station_test_'),
    Fault.new(name: 'a mark applied only once kept', source: CHOOSE,
              from: 'sae_only => Marked orelse Mark =/= none}',
              to: 'sae_only => Marked orelse Mark =:= kept}',
              case_name: 'a_transition_disable_mark_refuses_a_psk_impostor_across_a_restart_test_')
  ].freeze

  def test_the_domain_runs_end_to_end
    Dir.mktmpdir('erx-wifi-hosted') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: STAND_INS)
      output, status = eunit(work, 'erx_wifi_hosted_tests')
      assert ErlangBuild.eunit_passed?(output, status), output
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-wifi-hosted-fault') do |work|
        ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS,
                                  replaced: STAND_INS.merge(fault.source => text.sub(fault.from, fault.to)))
        output, status = eunit(work, fault.case_name)
        refute status.success?, "#{fault.name} passed #{fault.case_name}:\n#{output}"
      end
    end
  end

  private

  def eunit(work, cases)
    spec = cases.match?(/_test_?\z/) ? ErlangBuild.eunit_spec(TESTS, cases) : "[#{cases}]"
    ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', self.class.crypto_ebin, '-pa', work,
                              '-eval', ErlangBuild.eunit_eval(spec),
                              chdir: work, stdin_data: '')
  end
end
