# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the WiFi chip process's bring-up through the chip's identity
# (test/erlang/erx_bwfm_tests.erl; docs/design-wifi.md, "The chip" and "Failure handling"):
# erx_bwfm_boot alone, then erx_bwfm over the SDIO host and the stand-in card playing a
# CYW43455, compiled from source on stock's emulator. Then each seeded fault is planted and
# must fail its case: the recovery's (an absent host paced, never given up on, its wait
# logged once; the attachment's end taken; an ended facet no absent peer) and the
# identity's (the bound, the 43456, the window).
class ErxBwfmTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_blk erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_tests.erl test/erlang/erx_sdio_standin.erl
             test/erlang/stand_in/erx_device.erl test/erlang/stand_in/erx_irq_line.erl].freeze
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  BWFM = 'erlang/apps/erx_wifi/src/erx_bwfm.erl'
  BOOT = 'erlang/apps/erx_wifi/src/erx_bwfm_boot.erl'
  SDIO = 'erlang/apps/erx_blk/src/erx_sdio.erl'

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
    Fault.new(name: 'the ready wait without its bound', source: BOOT,
              from: 'true -> {{fail, {ready, timeout}}, done};', to: 'true -> {{wait, ?ERX_WIFI_WAIT_POLL_MS}, Boot};',
              case_name: 'ready_wait_has_its_bound_test'),
    Fault.new(name: 'the 43456 accepted', source: BOOT,
              from: 'identify(?ERX_BWFM_CHIP_43455, Rev) when Rev =/= ?ERX_BWFM_CHIP_43456_REV ->',
              to: 'identify(?ERX_BWFM_CHIP_43455, Rev) ->',
              case_name: 'identity_and_answers_are_checked_test'),
    Fault.new(name: "the window's high byte from bits 23:16", source: BOOT,
              from: '(Address bsr 24) band 16#FF', to: '(Address bsr 16) band 16#FF',
              case_name: 'attach_reads_the_chip_id_test_')
  ].freeze

  def test_bring_up_passes_under_eunit
    Dir.mktmpdir('erx-bwfm-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: LOG)
      output, status = eunit(work, 'erx_bwfm_tests')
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
