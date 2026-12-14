# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the WiFi chip process's bring-up and its bus over the fake chip
# (test/erlang/erx_bwfm_tests.erl; docs/design-wifi.md, "The chip" and "Failure handling"):
# erx_bwfm_boot driven over the SDIO host and the stand-in card playing a CYW43455 chip,
# then erx_bwfm over the same, and erx_bwfm_bus, the bus's pure core, over a model chip
# (test/erlang/erx_bwfm_bus_tests.erl) and erx_bwfm_lend, the lending's
# (test/erlang/erx_bwfm_lend_tests.erl), compiled from source on stock's emulator. Then each seeded fault is planted and
# must fail its case: the recovery's (an absent host paced, never given up on, its wait
# logged once; the attachment's end taken; an ended facet no absent peer) and the
# bring-up's (a wait without its bound, a reset timeout ignored, KSO without its rewrite,
# the HT clock not awaited, the size check removed, the read-back skipped, the window advanced a
# block short, the 43456 accepted, the window's high byte, the pull-ups left on, the clock
# kept after the reload, the download without ALP, HT asked for over the download's clock,
# save-and-restore below PMU revision 17, the revision without its mask, the PMU's
# capabilities read without the common core's PMU bit), and the running firmware's (the
# control deadline removed, the 32-frame cap of a notice removed, the firmware's text logged
# past its first NUL), and the bus core's (two requests on the wire at once, a reply to a held request taken, requests without their bound or newest first, `more` and `rearm`
# both sent, the window ignored, a deadline matched by its name alone, a refused frame keeping
# the read-ahead, a version mismatch logged at every ready bit), and the data path's (frames
# kept or forwarded with the port closed, EAPOL routed to the network domain or taken from
# it, a blocked ethertype carried by wlan0, a link's credit never returned or never spent,
# frames past the credit taken, a frame and a request overtaking each other, a closed
# port's frames left at the bus), and the leave as the stack stops (exits not trapped, its
# deadline removed, its lists run with run/3 or from the chip process itself, a leave
# for every end, its indications sent to a station that has ended, the station's own
# disassociation behind a request not awaited; test/erlang/erx_bwfm_leave_tests.erl).
class ErxBwfmTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_net_client erx_blk erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_tests.erl test/erlang/erx_bwfm_lend_tests.erl test/erlang/erx_bwfm_bus_tests.erl
                 test/erlang/erx_bwfm_seam_tests.erl test/erlang/erx_bwfm_leave_tests.erl test/erlang/erx_bwfm_bss_tests.erl
                 test/erlang/erx_sdio_standin.erl test/erlang/apps/erx_wifi_fake_test/src/erx_sdio_fake_card.erl
                 test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake.erl
                 test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake_bytes.erl test/erlang/erx_bwfm_fake_tests.erl
                 test/erlang/apps/erx_wifi_fake_test/src/erx_fault_plan.erl test/erlang/stand_in/erx_device.erl
                 test/erlang/stand_in/erx_irq_line.erl].freeze
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  BWFM = 'erlang/apps/erx_wifi/src/erx_bwfm.erl'
  LEND = 'erlang/apps/erx_wifi/src/erx_bwfm_lend.erl'
  BUS = 'erlang/apps/erx_wifi/src/erx_bwfm_bus.erl'
  BOOT = 'erlang/apps/erx_wifi/src/erx_bwfm_boot.erl'
  TALK = 'erlang/apps/erx_wifi/src/erx_bwfm_talk.erl'
  MLME = 'erlang/apps/erx_wifi/src/erx_bwfm_mlme.erl'
  BSS = 'erlang/apps/erx_wifi/src/erx_bwfm_bss.erl'
  STA = 'erlang/apps/erx_wifi/src/erx_wifi_sta.erl'
  SDIO = 'erlang/apps/erx_blk/src/erx_sdio.erl'
  SDPCM = 'erlang/apps/erx_wifi/src/erx_bwfm_sdpcm.erl'
  BCDC = 'erlang/apps/erx_wifi/src/erx_bwfm_bcdc.erl'

  # Each fault: the module, the text replaced, its replacement, and the one case that must
  # fail with it.
  Fault = Data.define(:name, :source, :from, :to, :case_name)
  FAULTS = [
    Fault.new(name: "a set_keys's keys shown in the status", source: BWFM,
              from: 'erx_report:status(Status, #{state => fun summary/1,',
              to: 'erx_report:status(Status, #{state => keep,',
              case_name: 'the_status_shows_no_key_test_'),
    Fault.new(name: 'an absent firmware ending the application', source: BWFM,
              from: 'none -> act(erx_bwfm_boot:start(none), Up);',
              to: 'none -> act({{fail, {files, firmware, unset}}, done}, Up);',
              case_name: 'no_firmware_identifies_the_chip_and_stays_up_test_'),
    Fault.new(name: 'a state read past its bound taken', source: BOOT,
              from: '    case {past(Now, Deadline), reached(Until, Values)} of',
              to: '    case {past(Now, Deadline) andalso reached(Until, Values) =:= false, reached(Until, Values)} of',
              case_name: 'a_state_read_past_its_bound_fails_the_wait_test'),
    Fault.new(name: 'a reply read past its deadline taken', source: BUS,
              from: '{{{reply, _Answer}, _Next}, {Name, _Asked, Due}} when Now > Due ->',
              to: '{{{reply, _Answer}, _Next}, {Name, _Asked, Due}} when Now > Due, false ->',
              case_name: 'a_reply_read_past_its_deadline_ends_the_process_test'),
    Fault.new(name: 'a glom counted as one frame', source: BUS,
              from: 'counted(length(Subframes),',
              to: 'counted(1,',
              case_name: 'a_glom_flood_counts_each_subframe_test'),
    Fault.new(name: "the firmware's halt only counted", source: BUS,
              from: 'host_word(Word, _Bus) when Word band ?ERX_BWFM_TO_HOST_FIRMWARE_HALT =/= 0 ->',
              to: 'host_word(Word, _Bus) when Word band ?ERX_BWFM_TO_HOST_FIRMWARE_HALT =/= 0, false ->',
              case_name: 'a_firmware_halt_ends_the_process_test'),
    Fault.new(name: 'the offer without its deadline', source: BWFM,
              from: '{[{asked, Asked, erlang:start_timer(Ms, self(), lend)} | Inputs]',
              to: '{[{asked, Asked, make_ref()} | Inputs]',
              case_name: 'an_unanswered_offer_is_given_up_and_made_again_test_'),
    Fault.new(name: 'the re-offer pause removed', source: LEND,
              from: '{[{pause, Ms}], L#lend{stage = {pausing, none}', to: '{[{pause, 1}], L#lend{stage = {pausing, none}',
              case_name: 'an_absent_peer_is_offered_again_after_the_pause_test_'),
    Fault.new(name: "a pause's timer matched by its stage alone", source: LEND,
              from: 'next({timeout, Timer}, #lend{stage = {pausing, Timer}, offer = Offer',
              to: 'next({timeout, _Timer}, #lend{stage = {pausing, _}, offer = Offer',
              case_name: 'an_absent_peer_is_offered_again_after_the_pause_test_'),
    Fault.new(name: 'every wait logged', source: LEND,
              from: 'Waiting#lend{logged = true}}', to: 'Waiting#lend{logged = false}}',
              case_name: 'an_absent_peer_is_offered_again_after_the_pause_test_'),
    Fault.new(name: 'an answer of no shape not counted', source: LEND,
              from: 'count(offer_malformed, 1, L)', to: 'L',
              case_name: 'a_malformed_answer_is_counted_test'),
    Fault.new(name: 'badarg taken for an absent peer', source: LEND,
              from: 'answered({error, badarg}, L) ->', to: 'answered({error, never}, L) ->',
              case_name: 'badarg_ends_the_chip_process_test'),
    Fault.new(name: 'the re-offer sending link down first', source: LEND,
              from: '{[{link, Driver, Ref, link_state(Port)}, {monitor, Driver}',
              to: '{[{link, Driver, Ref, down}, {monitor, Driver}',
              case_name: 'a_link_learns_the_ports_state_first_test'),
    Fault.new(name: "the driver's frames kept with the port closed", source: LEND,
              from: '{[{credit, Driver, Ref, Units}], count(ether_port_closed', to: '{[], count(ether_port_closed',
              case_name: 'the_drivers_messages_are_counted_test'),
    Fault.new(name: "the chip's frames forwarded while the port is closed", source: LEND,
              from: 'received(Frames, #lend{port = closed} = L) ->', to: 'received(Frames, #lend{port = never} = L) ->',
              case_name: 'frames_pass_both_ways_only_while_the_port_is_open_test_'),
    Fault.new(name: 'EAPOL routed to the network domain', source: BUS,
              from: '{ok, <<_Destination:6/binary, Source:6/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, Body/binary>>} ->',
              to: '{ok, <<_Destination:6/binary, Source:6/binary, 0:16, Body/binary>>} ->',
              case_name: 'frames_pass_both_ways_only_while_the_port_is_open_test_'),
    Fault.new(name: "a link's transmit credit never returned", source: BUS,
              from: '[{sent, Ref, length(Sent)} ||', to: '[{sent, Ref, length(Sent)} || false,',
              case_name: 'a_links_frames_go_in_lists_and_return_their_credit_test'),
    Fault.new(name: "the station's frame reordered after a control request", source: BUS,
              from: 'tx = queue:in({control, Frame}, Bus#bus.tx)', to: 'tx = queue:in_r({control, Frame}, Bus#bus.tx)',
              case_name: 'a_frame_goes_before_a_later_request_test'),
    Fault.new(name: 'a frame overtaking a request made before it', source: BUS,
              from: 'false -> Bus#bus{tx = queue:in({Owner, Frame}, Tx)}', to: 'false -> Bus#bus{tx = queue:in_r({Owner, Frame}, Tx)}',
              case_name: 'a_request_goes_before_a_later_frame_test'),
    Fault.new(name: "the station's waiting frames unbounded", source: BUS,
              from: "<- queue:to_list(Tx)]) >= ?ERX_WIFI_IND_CREDIT;", to: "<- queue:to_list(Tx)]) >= 1 bsl 32;",
              case_name: 'the_stations_waiting_frames_are_bounded_test'),
    Fault.new(name: "a connection's end leaving its frames at the bus", source: MLME,
              from: '{[{forget, Ref}], (withdraw(Ref, Mlme))#mlme{conn = none}}.',
              to: '{[], (withdraw(Ref, Mlme))#mlme{conn = none}}.',
              case_name: 'a_frame_waiting_past_its_connections_end_never_leaves_test_'),
    Fault.new(name: "a closed port's frames left at the bus", source: LEND,
              from: '[{forget, Ref} || Port =:= closed]', to: '[{forget, Ref} || Port =:= never]',
              case_name: 'closing_the_port_forgets_the_links_frames_at_the_bus_test'),
    Fault.new(name: "EAPOL carried by wlan0's allow-list", source: LEND,
              from: 'Type =:= ?ERX_WIFI_ETHERTYPE_IPV6;',
              to: 'Type =:= ?ERX_WIFI_ETHERTYPE_IPV6 orelse Type =:= ?ERX_WIFI_ETHERTYPE_EAPOL;',
              case_name: 'wlan0_carries_only_ipv4_arp_and_ipv6_test'),
    Fault.new(name: "the station's EAPOL frame never sent", source: BWFM,
              from: '{Requests ++ [{transmit, {station, Ref}, [Frame]}], State};', to: '_ = {Ref, Frame}, {Requests, State};',
              case_name: 'the_connections_eapol_passes_both_ways_test_'),
    Fault.new(name: 'an EAPOL frame before the confirmation dropped, not held', source: MLME,
              from: '{[], Mlme#mlme{conn = Conn#conn{held = Frame}}};', to: '_ = {Conn, Frame}, {[], Mlme};',
              case_name: 'the_connections_eapol_passes_both_ways_test_'),
    Fault.new(name: "a received EAPOL frame's source lost", source: BUS,
              from: '[{eapol, Source, Body} | Taken]', to: '[{eapol, _Destination, Body} | Taken]',
              case_name: 'the_connections_eapol_passes_both_ways_test_'),
    Fault.new(name: "the driver's credit never spent", source: LEND,
              from: 'Checked#lend{toward = Toward - length(Sent)}',
              to: 'Checked',
              case_name: 'a_flood_from_the_air_stays_within_the_drivers_credit_test_'),
    Fault.new(name: 'frames past the credit taken', source: LEND,
              from: 'Units when Units > Granted - Queued ->', to: 'Units when Units > ?ERX_ETHER_CREDIT_MAX ->',
              case_name: 'the_drivers_messages_are_counted_test'),
    Fault.new(name: 'an absent host given up on', source: BWFM,
              from: '{error, Absent} when Absent =:= failed; Absent =:= busy ->',
              to: "{error, failed} ->\n            {stop, {shutdown, failed}, State};\n" \
                  '        {error, Absent} when Absent =:= never ->',
              case_name: 'absent_host_is_paced_test_'),
    Fault.new(name: 'the wait logged at every pause', source: BWFM,
              from: "waiting_logged(_Absent, #state{waiting_logged = true} = State) ->\n    State;\n",
              to: '', case_name: 'absent_host_is_paced_test_'),
    Fault.new(name: 'an ended facet taken for an absent peer', source: SDIO,
              from: '    case gen_server:call(Facet, attach, ?ATTACH_MS) of',
              to: '    case try gen_server:call(Facet, attach, ?ATTACH_MS) catch exit:_ -> {error, failed} end of',
              case_name: 'ended_facet_ends_the_chip_process_test_'),
    Fault.new(name: 'an absent host asked again without the pause', source: BWFM,
              from: 'erlang:send_after(Ms, self(), attach)', to: 'erlang:send_after(0 * Ms, self(), attach)',
              case_name: 'absent_host_is_paced_test_'),
    Fault.new(name: "the attachment's end not taken", source: BWFM,
              from: '#state{attached = #{monitor := MRef}} = State) ->',
              to: '#state{attached = #{monitor := MRef, never := _}} = State) ->',
              case_name: 'host_restart_ends_the_chip_process_and_it_attaches_afresh_test_'),
    Fault.new(name: 'a wait the boot core runs without its bound', source: BOOT,
              from: "past(Now, Deadline) ->\n    Now > Deadline.", to: "past(_Now, _Deadline) ->\n    false.",
              case_name: 'waits_test_'),
    Fault.new(name: 'a poll timer past its bound taken', source: BOOT,
              from: "    case past(Now, Deadline) of\n        true -> fail({wait, Name});",
              to: "    case past(Now, Deadline) andalso Name =:= none of\n        true -> fail({wait, Name});",
              case_name: 'a_state_read_past_its_bound_fails_the_wait_test'),
    Fault.new(name: 'a wait ended a poll period short of its bound', source: BOOT,
              from: 'Sleep = max(1, min(?ERX_WIFI_WAIT_POLL_MS, Deadline - Now)),',
              to: 'Sleep = ?ERX_WIFI_WAIT_POLL_MS,',
              case_name: 'a_wait_polls_at_its_bound_test'),
    Fault.new(name: "a core's reset timeout ignored, as both drivers do", source: BOOT,
              from: '        true -> fail({wait, Name});',
              to: "        true when Name =:= core_reset -> advance(Boot);\n" \
                  '        true -> fail({wait, Name});',
              case_name: 'waits_test_'),
    Fault.new(name: 'KSO without its rewrite at each poll', source: BOOT,
              from: 'poll = [Write, {read, 1, ?ERX_BWFM_F1_SLEEP}]', to: 'poll = [{read, 1, ?ERX_BWFM_F1_SLEEP}]',
              case_name: 'waits_test_'),
    Fault.new(name: 'the HT clock not awaited', source: BOOT,
              from: 'until = {all, ?ERX_BWFM_CLOCK_HT_AVAILABLE}}', to: 'until = {all, 0}}',
              case_name: 'waits_test_'),
    Fault.new(name: 'firmware written past the RAM: the size check removed', source: BOOT,
              from: "    Placed + byte_size(Image) =< Ram orelse throw(too_large),\n", to: '',
              case_name: 'files_fit_and_read_back_test'),
    Fault.new(name: 'the read-back compare skipped', source: BOOT,
              from: 'iolist_to_binary(Read) =:= iolist_to_binary([Chunk || {_Address, Chunk} <- Pieces]) orelse',
              to: 'true orelse',
              case_name: 'files_fit_and_read_back_test'),
    Fault.new(name: 'the window advanced a block short', source: BOOT,
              from: '[{Address, Chunk} | windows(Address + Length, Rest)].',
              to: '[{Address, Chunk} | windows(Address + Length - ?BLOCK, Rest)].',
              case_name: 'bring_up_runs_to_function_2_ready_test'),
    Fault.new(name: 'the 43456 accepted', source: BOOT,
              from: 'Id =:= ?ERX_BWFM_CHIP_43455 andalso Rev =/= ?ERX_BWFM_CHIP_43456_REV orelse',
              to: 'Id =:= ?ERX_BWFM_CHIP_43455 orelse',
              case_name: 'identity_and_answers_are_checked_test'),
    Fault.new(name: "the window's high byte from bits 23:16", source: BOOT,
              from: '(Base bsr 24) band 16#FF', to: '(Base bsr 16) band 16#FF',
              case_name: 'attach_reads_the_chip_id_test_'),
    Fault.new(name: 'the pull-ups left on', source: BOOT,
              from: "?ERX_BWFM_CLOCK_FORCE_ALP},\n            {write, 1, ?ERX_BWFM_F1_PULLUP, 0}\n",
              to: "?ERX_BWFM_CLOCK_FORCE_ALP}\n",
              case_name: 'clock_and_pull_up_steps_test'),
    Fault.new(name: 'the clock kept after the reload', source: BOOT,
              from: "\n           ++ [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, 0}]};", to: '};',
              case_name: 'clock_and_pull_up_steps_test'),
    Fault.new(name: 'the download without ALP asked for', source: BOOT,
              from: 'card_reset, files, download_clock,', to: 'card_reset, files,',
              case_name: 'clock_and_pull_up_steps_test'),
    Fault.new(name: "HT asked for over the download's clock", source: BOOT,
              from: '[{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, 0}, {write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_HT_REQUEST}',
              to: '[{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_HT_REQUEST}',
              case_name: 'clock_and_pull_up_steps_test'),
    Fault.new(name: 'save-and-restore below PMU revision 17', source: BOOT,
              from: 'when Revision >= ?ERX_BWFM_PMU_SR_REVISION ->', to: 'when Revision >= 0 ->',
              case_name: 'save_restore_needs_pmu_revision_17_test'),
    Fault.new(name: "the PMU's revision without its mask", source: BOOT,
              from: '{[], Facts#{pmu_revision => PmuCapabilities band ?ERX_BWFM_PMU_REVISION_MASK}};',
              to: '{[], Facts#{pmu_revision => PmuCapabilities}};',
              case_name: 'save_restore_needs_pmu_revision_17_test'),
    Fault.new(name: "the PMU's capabilities read without the common core's PMU bit", source: BOOT,
              from: 'when Capabilities band ?ERX_BWFM_CHIP_PMU =/= 0 ->', to: 'when Capabilities >= 0 ->',
              case_name: 'save_restore_needs_pmu_revision_17_test'),
    Fault.new(name: 'the window one frame wider than the chip granted', source: SDPCM,
              from: 'min(open(Window), ?ERX_BWFM_LIST_FRAMES)', to: 'min(open(Window) + 1, ?ERX_BWFM_LIST_FRAMES)',
              case_name: 'window_is_honoured_and_can_stall_test'),
    Fault.new(name: 'a reply taken whatever its id', source: BCDC,
              from: "{Waited, _, _} when Waited =/= Id -> throw({drop, bcdc_id});\n        ", to: '',
              case_name: 'reply_of_another_id_is_dropped_test'),
    Fault.new(name: 'the control deadline removed', source: BWFM,
              from: 'erlang:start_timer(?ERX_BWFM_CONTROL_MS, self(), {control, Asked})', to: 'Asked',
              case_name: 'control_reply_missing_ends_the_chip_process_test_'),
    Fault.new(name: 'the 32-frame cap of a notice removed', source: BUS,
              from: "frames(#bus{pass = #pass{left = 0}} = Bus) ->\n    finish(more, Bus);\n", to: '',
              case_name: 'a_flood_is_read_32_frames_a_pass_test'),
    Fault.new(name: "the firmware's text logged past its first NUL", source: TALK,
              from: '{ok, Text} -> binary:part(Text, 0, min(byte_size(Text), Bytes));',
              to: '{ok, _Text} -> Value;',
              case_name: 'firmware_version_reaches_the_log_as_one_record_test_'),
    Fault.new(name: 'two requests on the wire at once', source: BUS,
              from: '{none, {{value, {Kind, Name, Buffer}}, Behind}} ->',
              to: '{_, {{value, {Kind, Name, Buffer}}, Behind}} ->',
              case_name: 'every_sequence_of_four_inputs_keeps_the_invariants_test_'),
    Fault.new(name: '`more` and `rearm` both sent', source: BUS,
              from: '{[Trigger | Send] ++ Received ++ Asked, done, Asking}',
              to: '{[Trigger, rearm | Send] ++ Received ++ Asked, done, Asking}',
              case_name: 'every_sequence_of_four_inputs_keeps_the_invariants_test_'),
    Fault.new(name: 'a deadline matched by its name alone', source: BUS,
              from: '{Name, Asked, _Due} -> throw({stop, {control_timeout, Name}});',
              to: '{Name, _, _Due} -> throw({stop, {control_timeout, Name}});',
              case_name: 'an_earlier_deadline_is_ignored_test'),
    Fault.new(name: 'a refused frame keeping the read-ahead', source: BUS,
              from: 'counted(count(Reason, Bus#bus{window = Window, ahead = 0}));',
              to: 'counted(count(Reason, Bus#bus{window = Window}));',
              case_name: 'a_refused_frame_ends_the_read_ahead_test'),
    Fault.new(name: 'a version mismatch logged at every ready bit', source: BUS,
              from: 'First = Mismatch andalso erx_wifi_counts:count(version_mismatch, Bus#bus.counts) =:= 0,',
              to: 'First = Mismatch,',
              case_name: 'a_version_mismatch_is_logged_once_and_counted_each_time_test'),
    Fault.new(name: 'a reply to a request still held taken', source: BUS,
              from: '        true -> count(bcdc_unsolicited, Bus);', to: '        true -> reply(Bytes, Bus);',
              case_name: 'a_reply_to_a_held_request_is_unsolicited_test'),
    Fault.new(name: 'a second request queued for the conversation', source: BWFM,
              from: '    case Waiting ++ Requests of', to: '    case Waiting ++ Requests ++ Requests of',
              case_name: 'conversation_sends_each_request_once_test_'),
    Fault.new(name: "the conversation's request handed to the core inside its effects", source: BWFM,
              from: '{ask, Kind, Name, Buffer} -> {Requests ++ [{request, Kind, Name, Buffer}], State};',
              to: '{ask, Kind, Name, Buffer} -> {Requests, step({request, Kind, Name, Buffer}, State)};',
              case_name: 'conversation_runs_to_the_description_test_'),
    Fault.new(name: 'a setting both drivers pass over ending the bring-up', source: TALK,
              from: '-define(PASSED_OVER, [txbf, ap,', to: '-define(PASSED_OVER, [ap,',
              case_name: 'a_setting_both_drivers_pass_over_is_logged_test_'),
    Fault.new(name: 'a refused setting passed over', source: TALK,
              from: 'lists:member(Name, ?PASSED_OVER) orelse throw({control, Name, Status}),',
              to: 'true orelse throw({control, Name, Status}),',
              case_name: 'a_setting_refused_ends_the_bring_up_test_'),
    Fault.new(name: "the NVRAM's shared address offered", source: TALK,
              from: '[<<0:48>>, ?BROADCOM_DEFAULT, Nvram]', to: '[<<0:48>>, ?BROADCOM_DEFAULT]',
              case_name: 'a_shared_address_is_replaced_and_sae_ext_extends_the_mask_test_'),
    Fault.new(name: 'a group address offered', source: TALK,
              from: 'binary:first(Mac) band 1 =:= 0', to: 'binary:first(Mac) band 0 =:= 0',
              case_name: 'a_shared_address_is_replaced_and_sae_ext_extends_the_mask_test_'),
    Fault.new(name: 'every CLM chunk flagged as the beginning', source: TALK,
              from: 'case Sent of 0 -> ?ERX_BWFM_DLOAD_BEGIN; _ -> 0 end', to: '?ERX_BWFM_DLOAD_BEGIN',
              case_name: 'conversation_runs_to_the_description_test_'),
    Fault.new(name: 'the last CLM chunk not flagged as the end', source: TALK,
              from: 'case Rest of <<>> -> ?ERX_BWFM_DLOAD_END; _ -> 0 end', to: '0',
              case_name: 'conversation_runs_to_the_description_test_'),
    Fault.new(name: 'a refused CLM chunk ending without its status read', source: TALK,
              from: "    ask(get, clmload_status, <<0:32>>, [], Talk#talk{doing = {clm_refused, Chunk, Status}});",
              to: "    throw({clmload, Chunk, Status, unread});",
              case_name: 'a_refused_clm_chunk_reads_its_status_and_ends_test_'),
    Fault.new(name: "function 2's read past a block not split", source: BUS,
              from: "f2_read(Length) when Length > ?ERX_BWFM_F2_BLOCK, Length rem ?ERX_BWFM_F2_BLOCK =/= 0 ->",
              to: "f2_read(Length) when Length < 0 ->",
              case_name: 'a_long_cap_is_logged_as_one_record_test_'),
    Fault.new(name: 'G9: one window a list', source: BOOT,
              from: 'pairs([First, Second | Rest]) -> [[First, Second] | pairs(Rest)];',
              to: 'pairs([First, Second | Rest]) -> [[First], [Second] | pairs(Rest)];',
              case_name: 'files_take_their_lists_test_'),
    Fault.new(name: 'G9: each window written twice', source: BOOT,
              from: '{list, backplane([{write, Address, Chunk} || {Address, Chunk} <- Pieces])};',
              to: '{list, backplane([{write, Address, Chunk} || {Address, Chunk} <- Pieces ++ Pieces])};',
              case_name: 'files_cross_once_each_way_test_'),
    Fault.new(name: 'G9: the image copied before it is split', source: BOOT,
              from: '<<Body:Whole/binary, Tail/binary>> = Firmware,',
              to: '<<Body:Whole/binary, Tail/binary>> = binary:copy(Firmware),',
              case_name: 'files_are_written_from_their_binaries_test_'),
    Fault.new(name: 'G9: `cap` read twice', source: TALK,
              from: 'ask(get, mfp, <<0:32>>,', to: 'ask(get, cap, <<0:(?ERX_BWFM_CAP_BYTES * 8)>>,',
              case_name: 'conversation_sends_each_request_once_test_'),
    Fault.new(name: 'G9: the firmware file read again', source: BWFM,
              from: "        {ok, Firmware} ?= priv_file(firmware),\n",
              to: "        {ok, _} ?= priv_file(firmware),\n        {ok, Firmware} ?= priv_file(firmware),\n",
              case_name: 'files_are_read_once_each_test_'),
    Fault.new(name: 'requests sent newest first', source: BUS,
              from: 'queue:in({Kind, Name, Buffer}, Waiting)', to: 'queue:in_r({Kind, Name, Buffer}, Waiting)',
              case_name: 'requests_wait_in_order_test'),
    Fault.new(name: 'an io type of the other form decoded as the known one', source: TALK,
              from: '        ?ERX_BWFM_IO_TYPE_D11AC -> setting(', to: '        _IoType -> setting(',
              case_name: 'a_scan_form_not_decoded_ends_the_bring_up_test_'),
    Fault.new(name: 'a refused dwell time passed over', source: TALK,
              from: '-define(PASSED_OVER, [txbf, ap, arp_ol, arpoe, ndoe]).',
              to: '-define(PASSED_OVER, [txbf, ap, arp_ol, arpoe, ndoe, scan_passive_time]).',
              case_name: 'a_refused_dwell_time_ends_the_bring_up_test_'),
    Fault.new(name: "the scan's deadline never handed to the seam", source: BWFM,
              from: "info({timeout, _Timer, deadline}, #state{phase = running, talk = none} = State) ->\n    seam(deadline, State);",
              to: "info({timeout, _Timer, deadline}, #state{phase = running, talk = none} = State) ->\n    {noreply, State};",
              case_name: 'a_scan_never_ended_times_out_with_its_results_test_'),
    Fault.new(name: "the scan's deadline timer never armed", source: BWFM,
              from: '    _ = Timer(max(0, Due - Clock()), deadline),',
              to: '    _ = {Timer, Due, Clock},',
              case_name: 'a_scan_never_ended_times_out_with_its_results_test_'),
    Fault.new(name: 'the credit ignored', source: MLME,
              from: '#mlme{credit = Credit, scan = #scan{ref = Ref}} = Mlme}) when Credit > 0 ->',
              to: '#mlme{credit = Credit, scan = #scan{ref = Ref}} = Mlme}) when Credit > -1000000 ->',
              case_name: 'a_flood_passes_within_the_credit_test_'),
    Fault.new(name: 'the escan sent again at the timeout', source: MLME,
              from: 'false -> ask(abort, set, escan, escan(?ABORT_ID, [?ERX_BWFM_CHANSPEC_ABORT], []), Mlme)',
              to: 'false -> ask(abort, set, escan, escan(Id, [], []), Mlme)',
              case_name: 'the_scan_costs_what_the_design_states_test_'),
    Fault.new(name: 'the elements kept as parts of the frame', source: BSS,
              from: '    Elements = binary:copy(elements(Record, IeOffset, IeLength)),',
              to: '    Elements = elements(Record, IeOffset, IeLength),',
              case_name: 'the_scan_costs_what_the_design_states_test_'),
    Fault.new(name: 'a refused request of the seam ending the chip process', source: BWFM,
              from: "effect({reply, _Name, Answer}, {Requests, #state{talk = none} = State}) ->\n    seam_step({reply, Answer}, Requests, State);",
              to: "effect({reply, _Name, {error, S}}, {_Requests, #state{talk = none}}) ->\n    throw({stop, {control, seam, S}});\neffect({reply, _Name, Answer}, {Requests, #state{talk = none} = State}) ->\n    seam_step({reply, Answer}, Requests, State);",
              case_name: 'a_refused_country_leaves_the_radio_down_test_'),
    Fault.new(name: 'the window ignored', source: SDPCM,
              from: '    min(open(Window), ?ERX_BWFM_LIST_FRAMES).',
              to: '    ?ERX_BWFM_LIST_FRAMES.',
              case_name: 'every_sequence_of_four_inputs_keeps_the_invariants_test_'),
    Fault.new(name: 'the chip process not sensitive', source: BWFM,
              from: '    process_flag(sensitive, true),', to: '',
              case_name: 'the_chip_process_is_sensitive_test_'),
    Fault.new(name: "the chip process's `more` not sent", source: BWFM,
              from: "effect(more, {Requests, State}) ->\n    self() ! more,", to: "effect(more, {Requests, State}) ->",
              case_name: 'event_flood_is_read_a_list_at_a_time_and_counted_test_'),
    Fault.new(name: 'the chip process not trapping exits', source: BWFM,
              from: "    process_flag(trap_exit, true),\n", to: '',
              case_name: 'a_supervisors_stop_leaves_the_network_test_'),
    Fault.new(name: "the leave's deadline removed", source: BWFM,
              from: '    Remaining = Deadline - now_ms(),', to: '    Remaining = infinity,',
              case_name: 'a_leave_never_answered_ends_at_its_deadline_test_'),
    Fault.new(name: "the leave's lists run with run/3", source: BWFM,
              from: 'sdio_run(Attachment, Ref, Steps, Deadline) -> erx_sdio:run(Attachment, Ref, Steps, Deadline).',
              to: 'sdio_run(Attachment, Ref, Steps, _Deadline) -> erx_sdio:run(Attachment, Ref, Steps).',
              case_name: 'a_stalled_proxy_ends_the_leave_at_its_deadline_test_'),
    Fault.new(name: 'run/4 calling the proxy from its caller with the time left', source: SDIO,
              from: '    {Runner, Monitor} = spawn_monitor(?MODULE, ran, [Attachment, Ref, Steps]),',
              to: "    Answer = gen_server:call(Attachment, {run, Ref, Steps}, max(0, Deadline - erlang:monotonic_time(millisecond))),\n" \
                  '    {Runner, Monitor} = spawn_monitor(fun() -> exit({ran, Answer}) end),',
              case_name: 'the_leaves_lists_leave_from_a_process_of_their_own_test_'),
    Fault.new(name: 'a leave for every end', source: BWFM,
              from: 'terminate(shutdown, #state{phase = running, talk = none} = State) ->',
              to: 'terminate(_Why, #state{phase = running, talk = none} = State) ->',
              case_name: 'an_end_of_its_own_sends_no_leave_test_'),
    Fault.new(name: "the leave's indications sent to the station", source: BWFM,
              from: 'leave(State#state{station = self(), deadline', to: 'leave(State#state{deadline',
              case_name: 'a_leave_outlives_the_station_test_'),
    Fault.new(name: "a disassociation waiting behind a request not counted as the leave's", source: MLME,
              from: '    Asked =:= disassoc orelse lists:keymember(disassoc, 1, Waiting).', to: '    Asked =:= disassoc.',
              case_name: 'a_leave_the_station_asked_goes_out_test_')
  ].freeze

  def test_bring_up_passes_under_eunit
    Dir.mktmpdir('erx-bwfm-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: LOG)
      output, status = eunit(work, '[erx_bwfm_tests, erx_bwfm_lend_tests, erx_bwfm_bus_tests, erx_bwfm_fake_tests, ' \
                                   'erx_bwfm_seam_tests, erx_bwfm_leave_tests]')
      assert ErlangBuild.eunit_passed?(output, status), output
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-bwfm-fault') do |work|
        ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS,
                                  replaced: LOG.merge(fault.source => text.sub(fault.from, fault.to)))
        output, status = eunit(work, fault.case_name)
        refute status.success?, "#{fault.name} passed #{fault.case_name}:\n#{output}"
      end
    end
  end

  private

  def eunit(work, cases)
    spec = cases.match?(/_test_?\z/) ? ErlangBuild.eunit_spec(TESTS, cases) : cases
    ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                              '-eval', ErlangBuild.eunit_eval(spec),
                              chdir: work, stdin_data: '')
  end
end
