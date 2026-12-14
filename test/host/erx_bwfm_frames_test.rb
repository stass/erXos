# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the chip's frame cores (test/erlang/erx_bwfm_sdpcm_tests.erl,
# erx_bwfm_bcdc_tests.erl and erx_bwfm_event_tests.erl; docs/design-wifi.md, "The chip"
# and "Verification"), compiled from source on stock's emulator. Then each seeded fault is
# planted and must fail its case: a length past the read accepted, a length taken without
# its complement, a channel-byte bit no range names ignored, the transmit sequence not
# wrapped, the window's top bit ignored, a frame's kind taken from its ethertype, a glom
# subframe of channel control taken, a header-first frame checked against the 12 bytes
# read, a reply of another request's id taken, an event's data length past the frame
# accepted, an event's OUI unchecked, an unknown event number crashing, and the firmware's
# interface name carried in an event record, where a log line could show it.
class ErxBwfmFramesTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_sdpcm_tests.erl test/erlang/erx_bwfm_bcdc_tests.erl
             test/erlang/erx_bwfm_event_tests.erl test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake_bytes.erl].freeze
  SDPCM = 'erlang/apps/erx_wifi/src/erx_bwfm_sdpcm.erl'
  BCDC = 'erlang/apps/erx_wifi/src/erx_bwfm_bcdc.erl'
  EVENT = 'erlang/apps/erx_wifi/src/erx_bwfm_event.erl'

  # Each fault: the module, the text replaced, its replacement, and the one case that must
  # fail with it.
  Fault = Data.define(:name, :source, :from, :to, :case_name)
  FAULTS = [
    Fault.new(name: 'a length past the read accepted', source: SDPCM,
              from: 'Length =< byte_size(Bytes) orelse throw({drop, sdpcm_over_read}),',
              to: 'true orelse throw({drop, sdpcm_over_read}),',
              case_name: 'over_declared_read_ahead_is_refused_test'),
    Fault.new(name: 'a length without its complement', source: SDPCM,
              from: "        {ok, \#{length := Length, check := Check}} when Length bxor Check =/= 16#FFFF -> " \
                    "throw({drop, sdpcm_checksum});\n",
              to: '', case_name: 'length_is_checked_against_its_complement_test'),
    Fault.new(name: 'an unknown flag bit accepted', source: SDPCM,
              from: "sw(Sw) ->\n    case erx_abi_layout:decode(bwfm_sdpcm_sw, Sw) of",
              to: "sw(<<S, C, R/binary>>) ->\n    case erx_abi_layout:decode(bwfm_sdpcm_sw, <<S, (C band 16#8F), R/binary>>) of",
              case_name: 'channel_byte_bits_no_range_names_are_refused_test'),
    Fault.new(name: 'a sequence wrap mishandled', source: SDPCM,
              from: 'next = (Sequence + 1) band 16#FF', to: 'next = Sequence + 1',
              case_name: 'sequence_wraps_and_the_window_follows_it_test'),
    Fault.new(name: "a credit that ignores the window's top bit", source: SDPCM,
              from: "        Open when Open band 16#80 =/= 0 -> 0;\n", to: '',
              case_name: 'window_whose_top_bit_is_set_is_closed_test'),
    Fault.new(name: "a frame's kind taken from its ethertype", source: SDPCM,
              from: 'Channel = data_or_event(Number),',
              to: 'Channel = case Frame of <<_:(Offset + 16)/binary, 16#886c:16, _/binary>> -> event; ' \
                  '_ -> data_or_event(Number) end,',
              case_name: 'event_shaped_frame_on_the_data_channel_is_data_test'),
    Fault.new(name: 'a glom subframe of channel control taken', source: SDPCM,
              from: 'when Channel =:= data; Channel =:= event -> {ok, Frame};',
              to: 'when Channel =/= glom -> {ok, Frame};',
              case_name: 'glom_subframes_of_control_or_glom_are_dropped_test'),
Fault.new(name: "a glom's subframes unbounded", source: SDPCM,
          from: 'byte_size(Descriptor) =< 2 * ?ERX_BWFM_LIST_FRAMES ->',
          to: 'true ->',
          case_name: 'glom_names_at_most_a_passs_frames_test'),
    Fault.new(name: 'a header-first frame checked against the 12 bytes read', source: SDPCM,
              from: 'Length -> {ok, round_up(Length, 4) - ?HEADERS}',
              to: 'Length when Length =< ?HEADERS -> {ok, round_up(Length, 4) - ?HEADERS}',
              case_name: 'header_first_reads_a_1500_byte_frame_test'),
    Fault.new(name: "a reply of another request's id taken", source: BCDC,
              from: '{Waited, _, _} when Waited =/= Id -> throw({drop, bcdc_id});',
              to: '{Waited, _, _} when Waited =/= Id, false -> throw({drop, bcdc_id});',
              case_name: 'reply_is_matched_by_its_id_test'),
    Fault.new(name: 'an event data length past the frame accepted', source: EVENT,
              from: 'Length =< byte_size(Rest) orelse throw({drop, event_length}),',
              to: 'true orelse throw({drop, event_length}),',
              case_name: 'data_length_past_the_frame_is_refused_test'),
    Fault.new(name: "an event's OUI unchecked", source: EVENT,
              from: 'Oui =:= <<?ERX_BWFM_OUI:24>> orelse throw({drop, event_oui}),',
              to: 'true orelse throw({drop, event_oui}),',
              case_name: 'oui_is_checked_test'),
    Fault.new(name: 'an unknown event number crashing', source: EVENT,
              from: 'kind(_Number) -> throw({drop, event_unknown}).',
              to: 'kind(Number) -> error({unknown, Number}).',
              case_name: 'unknown_event_number_is_counted_test'),
    Fault.new(name: "the firmware's interface name in an event record", source: EVENT,
              from: 'address => Address,',
              to: 'address => Address, name => binary_part(Header, 54, 16),',
              case_name: 'record_carries_no_firmware_text_test')
  ].freeze

  def test_frame_cores_pass_under_eunit
    Dir.mktmpdir('erx-bwfm-frames') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)
      output, status = eunit(work, ErlangBuild.eunit_spec(TESTS))
      assert ErlangBuild.eunit_passed?(output, status), output
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-bwfm-frames-fault') do |work|
        ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS,
                                  replaced: { fault.source => text.sub(fault.from, fault.to) })
        output, status = eunit(work, ErlangBuild.eunit_spec(TESTS, fault.case_name))
        refute status.success?, "#{fault.name} passed #{fault.case_name}:\n#{output}"
      end
    end
  end

  private

  def eunit(work, spec)
    ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                              '-eval', ErlangBuild.eunit_eval(spec), chdir: work, stdin_data: '')
  end
end
