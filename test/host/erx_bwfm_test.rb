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
# (test/erlang/erx_bwfm_bus_tests.erl), compiled from source on stock's emulator. Then each seeded fault is planted and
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
# the read-ahead, a version mismatch logged at every ready bit).
class ErxBwfmTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_blk erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_tests.erl test/erlang/erx_bwfm_bus_tests.erl test/erlang/erx_bwfm_chip_tests.erl
                 test/erlang/erx_sdio_standin.erl test/erlang/erx_bwfm_fake.erl test/erlang/erx_bwfm_fake_tests.erl
                 test/erlang/erx_fault_plan.erl test/erlang/stand_in/erx_device.erl test/erlang/stand_in/erx_irq_line.erl].freeze
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  BWFM = 'erlang/apps/erx_wifi/src/erx_bwfm.erl'
  BUS = 'erlang/apps/erx_wifi/src/erx_bwfm_bus.erl'
  BOOT = 'erlang/apps/erx_wifi/src/erx_bwfm_boot.erl'
  SDIO = 'erlang/apps/erx_blk/src/erx_sdio.erl'
  SDPCM = 'erlang/apps/erx_wifi/src/erx_bwfm_sdpcm.erl'
  BCDC = 'erlang/apps/erx_wifi/src/erx_bwfm_bcdc.erl'

  # Each fault: the module, the text replaced, its replacement, and the one case that must
  # fail with it.
  Fault = Data.define(:name, :source, :from, :to, :case_name)
  FAULTS = [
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
              from: "        false when Now >= Deadline -> fail({wait, Name});\n", to: '',
              case_name: 'waits_test_'),
    Fault.new(name: "a core's reset timeout ignored, as both drivers do", source: BOOT,
              from: '        false when Now >= Deadline -> fail({wait, Name});',
              to: "        false when Now >= Deadline, Name =:= core_reset -> advance(Boot);\n" \
              '        false when Now >= Deadline -> fail({wait, Name});',
              case_name: 'waits_test_'),
    Fault.new(name: 'KSO without its rewrite at each poll', source: BOOT,
              from: 'poll = [Write, {read, 1, ?ERX_BWFM_F1_SLEEP}]', to: 'poll = [{read, 1, ?ERX_BWFM_F1_SLEEP}]',
              case_name: 'waits_test_'),
    Fault.new(name: 'the HT clock not awaited', source: BOOT,
              from: 'until = {all, ?ERX_BWFM_CLOCK_HT_AVAILABLE}}', to: 'until = {all, 0}}',
              case_name: 'waits_test_'),
    Fault.new(name: 'firmware written past the RAM: the size check removed', source: BOOT,
              from: "    byte_size(Padded) + byte_size(Image) =< Ram orelse throw(too_large),\n", to: '',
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
              from: "{Waited, _, _} when Waited =/= Id -> throw({drop, {bcdc, id}});\n        ", to: '',
              case_name: 'reply_of_another_id_is_dropped_test'),
    Fault.new(name: 'the control deadline removed', source: BWFM,
              from: 'erlang:start_timer(?ERX_BWFM_CONTROL_MS, self(), {control, Asked})', to: 'Asked',
              case_name: 'control_reply_missing_ends_the_chip_process_test_'),
    Fault.new(name: 'the 32-frame cap of a notice removed', source: BUS,
              from: "frames(#bus{pass = #pass{left = 0}} = Bus) ->\n    finish(more, Bus);\n", to: '',
              case_name: 'event_flood_is_read_a_list_at_a_time_and_counted_test_'),
    Fault.new(name: "the firmware's text logged past its first NUL", source: BWFM,
              from: '{ok, Text} -> text_line(<<"firmware ver ">>, Text);',
              to: '{ok, _Text} -> text_line(<<"firmware ver ">>, Value);',
              case_name: 'firmware_version_reaches_the_log_as_one_record_test_'),
    Fault.new(name: 'two requests on the wire at once', source: BUS,
              from: '{none, {{value, {Kind, Name, Buffer}}, Behind}} ->',
              to: '{_, {{value, {Kind, Name, Buffer}}, Behind}} ->',
              case_name: 'every_sequence_of_four_inputs_keeps_the_invariants_test_'),
    Fault.new(name: '`more` and `rearm` both sent', source: BUS,
              from: '{[Trigger | Send] ++ Reply ++ Asked, done, Asking}',
              to: '{[Trigger, rearm | Send] ++ Reply ++ Asked, done, Asking}',
              case_name: 'every_sequence_of_four_inputs_keeps_the_invariants_test_'),
Fault.new(name: 'a deadline matched by its name alone', source: BUS,
          from: '{Name, Asked} -> throw({stop, {control_timeout, Name}});',
          to: '{Name, _} -> throw({stop, {control_timeout, Name}});',
          case_name: 'an_earlier_deadline_is_ignored_test'),
Fault.new(name: 'a refused frame keeping the read-ahead', source: BUS,
          from: 'counted(count(Reason, Bus#bus{window = Window, ahead = 0}));',
          to: 'counted(count(Reason, Bus#bus{window = Window}));',
          case_name: 'a_refused_frame_ends_the_read_ahead_test'),
Fault.new(name: 'a version mismatch logged at every ready bit', source: BUS,
          from: 'First = Mismatch andalso not maps:is_key(version_mismatch, Bus#bus.counts),',
          to: 'First = Mismatch,',
          case_name: 'a_version_mismatch_is_logged_once_and_counted_each_time_test'),
    Fault.new(name: 'a reply to a request still held taken', source: BUS,
              from: "route({control, _Bytes}, #bus{held = Held} = Bus) when Held =/= none ->\n    count({bcdc, unsolicited}, Bus);\n", to: '',
              case_name: 'a_reply_to_a_held_request_is_unsolicited_test'),
    Fault.new(name: 'requests queued without their bound', source: BUS,
              from: 'case outstanding(Bus) < ?ERX_BWFM_CONTROL_REQUESTS of', to: 'case true of',
              case_name: 'a_request_past_the_bound_ends_the_process_test'),
    Fault.new(name: 'requests sent newest first', source: BUS,
              from: 'queue:in({Kind, Name, Buffer}, Waiting)', to: 'queue:in_r({Kind, Name, Buffer}, Waiting)',
              case_name: 'requests_wait_in_order_test'),
    Fault.new(name: 'the window ignored', source: SDPCM,
              from: "    case open(Window) of\n        0 ->\n            no_credit;",
              to: "    case open(Window) + 1 of\n        0 ->\n            no_credit;",
              case_name: 'every_sequence_of_four_inputs_keeps_the_invariants_test_')
  ].freeze

  def test_bring_up_passes_under_eunit
    Dir.mktmpdir('erx-bwfm-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: LOG)
      output, status = eunit(work, '[erx_bwfm_tests, erx_bwfm_bus_tests, erx_bwfm_fake_tests]')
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
