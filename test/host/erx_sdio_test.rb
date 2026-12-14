# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the SDIO host's pure parts (docs/design-wifi.md, "The SDIO host in
# the storage domain"): the card's bring-up and its parsers (test/erlang/erx_sdio_card_tests.erl,
# exhaustive over the machine) and erx_blk_write's SDIO table
# (test/erlang/erx_blk_write_sdio_tests.erl), compiled from source on stock's emulator, so they
# need no hosted build. Then each seeded fault is planted and must fail its cases.
class ErxSdioTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_blk].freeze
  TESTS = %w[test/erlang/erx_sdio_card_tests.erl test/erlang/erx_blk_write_sdio_tests.erl
             test/erlang/erx_sdio_host_tests.erl test/erlang/erx_sdio_tests.erl
             test/erlang/erx_sdio_standin.erl test/erlang/stand_in/erx_device.erl test/erlang/stand_in/erx_irq_line.erl
             test/erlang/erx_sdio_fake_host_tests.erl test/erlang/apps/erx_wifi_fake_test/src/erx_sdio_fake_card.erl
             test/erlang/apps/erx_wifi_fake_test/src/erx_sdio_fake_host.erl].freeze
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  CARD = 'erlang/apps/erx_blk/src/erx_sdio_card.erl'
  WRITE = 'erlang/apps/erx_blk/src/erx_blk_write.erl'
  HOST = 'erlang/apps/erx_blk/src/erx_blk_sd_host.erl'
  REGS = 'erlang/apps/erx_blk/src/erx_blk_sd_regs.erl'
  SDHCI = 'erlang/apps/erx_blk/src/erx_blk_sdhci.erl'
  SDIO_HOST = 'erlang/apps/erx_blk/src/erx_sdio_host.erl'
  SDIO_SUP = 'erlang/apps/erx_blk/src/erx_sdio_sup.erl'
  SDIO = 'erlang/apps/erx_blk/src/erx_sdio.erl'
  SDIO_PROXY = 'erlang/apps/erx_blk/src/erx_sdio_proxy.erl'

  # Each fault: the module, the text replaced, its replacement, the cases that catch it (a
  # module, or the one case of the SDIO tests that guards it, run alone),
  # and how they end: a failed case, or, for a deadline the fault takes away, a case that
  # outlives its EUnit timeout and is cancelled.
  Fault = Data.define(:name, :source, :from, :to, :cases, :ends) do
    def initialize(ends: :failed, **fields) = super
  end
  ENDS = { failed: /Failed: [1-9]/, cancelled: /tests were cancelled/ }.freeze
  # erx_blk_sdhci:power/1's writes, and the same writes with bus power first.
  POWER_STEPS = "    Level = erx_blk_sd_regs:write_field(Cleared, control0, card_det, 1),\n" \
                "    Inserted = erx_blk_sd_regs:write_field(Level, control0, force_card, 1),\n" \
                "    Voltage = erx_blk_sd_regs:write_field(Inserted, control0, voltage, ?ERX_HW_SDHCI_CONTROL0_VOLTAGE_V330),\n" \
                "    On = erx_blk_sd_regs:write_field(Voltage, control0, power_on, 1),\n"
  POWER_BEFORE_DETECT = "    Voltage = erx_blk_sd_regs:write_field(Cleared, control0, voltage, ?ERX_HW_SDHCI_CONTROL0_VOLTAGE_V330),\n" \
                        "    Powered = erx_blk_sd_regs:write_field(Voltage, control0, power_on, 1),\n" \
                        "    Level = erx_blk_sd_regs:write_field(Powered, control0, card_det, 1),\n" \
                        "    On = erx_blk_sd_regs:write_field(Level, control0, force_card, 1),\n"
  FAULTS = [
    Fault.new(name: "an attach answer's fields unchecked", source: SDIO,
              from: 'when map_size(Attached) =:= 4, is_reference(Ref),',
              to: 'when is_map(Attached),',
              cases: 'attach_answer_is_checked_whole_test'),
    Fault.new(name: "an attach's refusal passed whatever it holds", source: SDIO,
              from: 'refusal(_Other) -> false.', to: 'refusal(_Other) -> true.',
              cases: 'attach_answer_is_checked_whole_test'),
    # CMD5 polled without a bound: a card that never reports ready would hold the host forever.
    Fault.new(name: 'CMD5 polled without a bound', source: CARD,
              from: '{ok, #{ready := false}} when Tries < ?READY_TRIES ->',
              to: '{ok, #{ready := false}} when Tries >= 0 ->',
              cases: 'erx_sdio_card_tests'),
    # The card's OCR passed whole: a card offering voltages below 3.2 V would be asked for them.
    Fault.new(name: 'CMD5 window not narrowed to 3.3 V', source: CARD,
              from: '{false, _, Window} -> ready(S#sdio{ocr = Window, functions = Functions})',
              to: '{false, _, _Window} -> ready(S#sdio{ocr = Ocr, functions = Functions})',
              cases: 'erx_sdio_card_tests'),
    # A combination card admitted.
    Fault.new(name: 'memory present admitted', source: CARD,
              from: '{true, _, _} -> fail(S, memory_present);', to: '',
              cases: 'erx_sdio_card_tests'),
    # The R5 error flags ignored: a card's refusal would read as a data byte.
    Fault.new(name: 'R5 flags ignored', source: CARD,
              from: 'case [Name || {Bit, Name} <- ?R5_FLAGS, W band Bit =/= 0] of',
              to: 'case [Name || {Bit, Name} <- ?R5_FLAGS, W band Bit =/= 0, false] of',
              cases: 'erx_sdio_card_tests'),
    # The bus width written without keeping the register's other bits.
    Fault.new(name: 'bus interface register overwritten', source: CARD,
              from: 'Written = (Bus band bnot ?BUS_WIDTH_MASK) bor bus_bits(Width) bor ?CD_DISABLE,',
              to: 'Written = bus_bits(Width) bor ?CD_DISABLE,',
              cases: 'erx_sdio_card_tests'),
    # CD Disable left as the card holds it: the first CMD53 would run with DAT3's pull-up on.
    Fault.new(name: 'CD Disable not set', source: CARD,
              from: 'bor bus_bits(Width) bor ?CD_DISABLE,', to: 'bor bus_bits(Width),',
              cases: 'erx_sdio_card_tests'),
    # A count of zero in block mode, the transfer only an abort ends.
    Fault.new(name: 'block mode admits 512 blocks', source: WRITE,
              from: '-define(SDIO_BLOCKS_MAX, ?ERX_SDIO_CMD53_ARGUMENT_ARGUMENT_COUNT_MAX).',
              to: '-define(SDIO_BLOCKS_MAX, (?ERX_SDIO_CMD53_ARGUMENT_ARGUMENT_COUNT_MAX + 1)).',
              cases: 'erx_blk_write_sdio_tests'),
    # CMD53 with Auto CMD12, which an I/O card does not take.
    Fault.new(name: 'CMD53 with Auto CMD12', source: WRITE,
              from: 'sd_build(Index, Arg, sd_response_class(Response), Blocks, no_stop)',
              to: 'sd_build(Index, Arg, sd_response_class(Response), Blocks, auto_cmd12)',
              cases: 'erx_blk_write_sdio_tests'),
    # The handle's kind taken from the caller instead of the record's role: a caller could
    # issue SD commands through an SDIO record's handle.
    Fault.new(name: 'the kind taken from the caller', source: REGS,
              from: '{ok, Kind} ?= kind_of(Record),',
              to: '{ok, Kind} ?= {ok, maps:get(kind, Record, sd)},',
              cases: 'erx_blk_write_sdio_tests'),
    # An SDIO plan issued on an SD record.
    Fault.new(name: 'SDIO plan on an SD record', source: WRITE,
              from: "        sdio -> issue(Regs, Command);\n        _Other -> {error, {sdio_refused, kind}}",
              to: "        _Any -> issue(Regs, Command)",
              cases: 'erx_blk_write_sdio_tests'),
    # An SD plan issued on an SDIO record.
    Fault.new(name: 'SD plan on an SDIO record', source: WRITE,
              from: "        sd -> issue(Regs, Command);\n        _Other -> {error, {sd_refused, kind}}",
              to: "        _Any -> issue(Regs, Command)",
              cases: 'erx_blk_write_sdio_tests'),
    # The table's CMD5 guard widened to the whole OCR and S18R: a caller could ask for 1.8 V.
    Fault.new(name: 'CMD5 guard admits S18R', source: WRITE,
              from: '-define(SDIO_OCR_3V3, 16#00300000).', to: '-define(SDIO_OCR_3V3, 16#01FFFFF0).',
              cases: 'erx_blk_write_sdio_tests'),
    # A block-mode CMD53's wait one buffer event short: the last block left unread.
    Fault.new(name: 'multi-block wait one block short', source: HOST,
              from: 'lists:duplicate(Count, buffer_read_ready) ++ [transfer_complete];',
              to: 'lists:duplicate(Count - 1, buffer_read_ready) ++ [transfer_complete];',
              cases: 'erx_blk_write_sdio_tests'),
    # A read block taken in whole words only, its last partial word not read: a block of 6
    # bytes would leave its last 2 in the data port, ahead of the next block's.
    Fault.new(name: 'read block without its partial word', source: SDHCI,
              from: '(Size + 3) div 4', to: 'Size div 4',
              cases: 'erx_blk_write_sdio_tests'),
    # Bus power before the card-detect test bits: a controller whose card-detect input
    # shows no card clears bus power, and the attach stops at {power, off}.
    Fault.new(name: 'bus power before the card-detect test bits', source: SDHCI,
              from: POWER_STEPS, to: POWER_BEFORE_DETECT,
              cases: 'attach_without_the_card_detect_input_test'),
    # The base clock taken from the record alone, not as EMMC2's start finds it: a record
    # with no clock stops the attach before CMD5 whatever `capabilities` says.
    Fault.new(name: 'base clock from the record alone', source: SDIO_HOST,
              from: '{ok, Base} ?= erx_step:step(base_clock, logged_base_clock(Reset, Clock)),',
              to: '{ok, Base} ?= {ok, #{hz => Clock, version => 2}},',
              cases: 'base_clock_from_capabilities_test'),
    Fault.new(name: 'signal enable written', source: SDHCI,
              from: 'mask(erx_blk_sd_regs:write(Regs, irpt_en, 0), false).',
              to: 'mask(erx_blk_sd_regs:write(Regs, irpt_en, erx_blk_sd_host:enable_mask()), false).',
              cases: 'attach_brings_the_card_up_test'),
    Fault.new(name: 'polled wait without its deadline', source: SDHCI,
              from: 'case now_ms() < Deadline andalso word(Regs, Delivery, Deadline) of',
              to: 'case true andalso word(Regs, Delivery, Deadline) of',
              cases: 'silent_card_meets_the_command_deadline_test_', ends: :cancelled),
    Fault.new(name: 'command deadline of a minute', source: SDIO_HOST,
              from: '-define(STEP_MS, 1000).', to: '-define(STEP_MS, 60000).',
              cases: 'silent_card_meets_the_command_deadline_test_', ends: :cancelled),
    Fault.new(name: 'attach without the reset for all', source: SDIO_HOST,
              from: '{ok, Reset} ?= erx_step:step(reset_all, erx_blk_sdhci:reset(Regs, reset_all)),', to: '{ok, Reset} ?= {ok, Regs},',
              cases: 'attach_brings_the_card_up_test'),
    Fault.new(name: 'device error leaves the attachment running', source: SDIO_HOST,
              from: 'S#state{regs = erx_blk_sdhci:mask(Regs, false), client = C#client{broken = true, armed = false}};',
              to: 'S#state{regs = Regs, client = C};',
              cases: 'device_error_needs_attach_test'),
    Fault.new(name: 'stale reference runs', source: SDIO_HOST,
              from: 'handle_call({run, Ref, Steps}, _From, #state{client = #client{ref = Ref, functions = Functions,',
              to: 'handle_call({run, _Ref, Steps}, _From, #state{client = #client{functions = Functions,',
              cases: 'device_error_needs_attach_test'),
    Fault.new(name: 'client end not taken', source: SDIO_HOST,
              from: "#state{client = #client{monitor = MRef}} = S) ->\n    {noreply, detach(S)};",
              to: "#state{client = #client{monitor = MRef}} = S) ->\n    {noreply, S};",
              cases: 'busy_and_client_end_test'),
    Fault.new(name: 'card interrupt left in the status enable at its notice', source: SDIO_HOST,
              from: 'S#state{regs = erx_blk_sdhci:mask(Regs, false), client = C#client{armed = false}};',
              to: 'S#state{regs = Regs, client = C#client{armed = false}};',
              cases: 'card_interrupt_test_'),
    Fault.new(name: 'a poll not tied to its attachment', source: SDIO_HOST,
              from: 'handle_info({poll, Ref}, #state{regs = Regs, client = #client{ref = Ref} = C} = S) ->',
              to: 'handle_info({poll, _Ref}, #state{regs = Regs, client = C} = S) ->',
              cases: 'client_end_masks_the_card_interrupt_test'),
    # The host's hold removed: a defect met at every attach would restart it at once, and
    # the supervisor would end at its intensity.
    Fault.new(name: 'host lives no hold', source: SDIO_HOST,
              from: 'erx_driver_hold:wait(Started, ?HOLD_MS).', to: 'ok = erx_driver_hold:wait(Started, 1).',
              cases: 'host_restarts_are_paced_test_'),
    # A fixed intensity in place of the one the hold derives: the supervisor gives up.
    Fault.new(name: 'supervisor gives up at 3', source: SDIO_SUP,
              from: 'intensity => erx_driver_hold:starts_within(Period, ?ERX_SDIO_HOST_HOLD_MS),',
              to: 'intensity => 3 + 0 * erx_driver_hold:starts_within(Period, ?ERX_SDIO_HOST_HOLD_MS),',
              cases: 'host_restarts_are_paced_test_'),
    # A host start's failure returned: erx_blk_sup, and with it the storage domain, fails.
    Fault.new(name: 'host start failure returned', source: SDIO_SUP,
              from: 'Failed -> log("the SDIO host is not started: ~0p", [Failed]), ignore',
              to: 'Failed -> Failed',
              cases: 'start_failure_is_ignore_test'),
    # The polled wait sleeps after every empty poll: each short command pays a 1 ms sleep.
    Fault.new(name: 'polled wait without its spin', source: SDHCI,
              from: 'ok = back_off(now_us() - Since < SpinUs, PollMs, Deadline),',
              to: 'ok = back_off(now_us() - Since < 0 * SpinUs, PollMs, Deadline),',
              cases: 'spin_decides_between_polling_at_once_and_sleeping_test'),
    # A byte-mode CMD53 longer than the function's block size.
    Fault.new(name: 'byte mode past the block size', source: WRITE,
              from: '                          Len =< Size ->',
              to: '                          Len =< 2 * Size ->',
              cases: 'sdio_mode_test'),
    # Block mode past the wire's 511 blocks: a list the check admits would stop at the table.
    Fault.new(name: 'mode past 511 blocks', source: WRITE,
              from: 'Len div Size =< ?SDIO_BLOCKS_MAX ->',
              to: 'Len div Size =< ?SDIO_BLOCKS_MAX + 1 ->',
              cases: 'sdio_mode_agrees_with_the_table_test'),
    # CCCR 12h, Enable Master Power Control, added to what a client writes: a client could
    # raise the card's power past what the board supplies.
    Fault.new(name: 'CCCR 12h writable', source: SDIO,
              from: 'client_owned(16#04) -> ok;',
              to: 'client_owned(Addr) when Addr =:= 16#04; Addr =:= 16#12 -> ok;',
              cases: 'function_zero_writes_test'),
    # A CMD53 write of function 0 admitted: a client could write the FBRs, block sizes
    # included, in one command.
    Fault.new(name: 'function-0 CMD53 write admitted', source: SDIO,
              from: "reaches({write, 0, _Addr, _Bytes, _Incr}) ->\n    {error, register};",
              to: "reaches({write, 0, _Addr, _Bytes, _Incr}) ->\n    ok;",
              cases: 'function_zero_writes_test'),
    # The host's pid handed out as the attachment: its 'DOWN' would carry the host's state
    # and the grantee could fill its mailbox.
    Fault.new(name: "the host's pid handed out", source: SDIO_PROXY,
              from: 'gen:reply(From, {ok, Attached#{attachment => self()}}),',
              to: 'gen:reply(From, {ok, Attached#{attachment => maps:get(host, Waiting)}}),',
              cases: 'host_end_reaches_an_idle_client_with_a_fixed_reason_test_'),
    # The proxy ending with the host's reason: a client's 'DOWN' would carry the host's state.
    Fault.new(name: "the proxy exits with the host's reason", source: SDIO_PROXY,
              from: "ended_by({'DOWN', HostMonitor, process, _Host, _Reason}, \#{host_monitor := HostMonitor} = State) ->\n    ended(State);",
              to: "ended_by({'DOWN', HostMonitor, process, _Host, Reason}, \#{host_monitor := HostMonitor}) ->\n    exit(Reason);",
              cases: 'host_end_reaches_an_idle_client_with_a_fixed_reason_test_'),
    # The client taken from the call rather than from the message: the proxy, not the
    # grantee's process, would hear the notices.
    Fault.new(name: 'the client taken from the caller', source: SDIO_HOST,
              from: 'handle_call({attach, Pid}, {Holder, _Tag}, #state{regs = Regs, platform_clock = Clock} = S) when is_pid(Pid) ->',
              to: 'handle_call({attach, _Named}, {Holder, _Tag} = {Pid, _}, #state{regs = Regs, platform_clock = Clock} = S) ->',
              cases: 'named_client_test'),
    # The block size step unbounded by the controller's largest block.
    Fault.new(name: 'block size past the controller', source: SDIO,
              from: 'sized({block_size, _Fn, Size}, Largest) ->',
              to: 'sized({block_size, _Fn, Size}, _Largest) -> Largest = 2048,',
              cases: 'refused_list_runs_nothing_test'),
    # A 2.00 controller given the 10-bit divider: it ignores DIVIDER_HI and the card meets a
    # clock several times the 400 kHz it is identified at.
    Fault.new(name: 'a 2.00 controller given the 10-bit divider', source: HOST,
              from: 'divisors(Version) when Version >= ?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_V300 -> ?DIVISORS_10BIT;',
              to: 'divisors(Version) when Version >= 0 -> ?DIVISORS_10BIT;',
              cases: 'divider_follows_the_version_test_'),
    # A 3.00 controller given the 8-bit divider: its identification clock falls far short.
    Fault.new(name: 'a 3.00 controller given the 8-bit divider', source: HOST,
              from: 'divisors(Version) when Version >= ?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_V300 -> ?DIVISORS_10BIT;',
              to: 'divisors(Version) when Version > ?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_V300 -> ?DIVISORS_10BIT;',
              cases: 'divider_follows_the_version_test_'),
    # The data's CRC reported as the command's: a board line would point at the wrong phase.
    Fault.new(name: 'the command and data CRCs folded', source: SDIO_HOST,
              from: '        [Crc | _] -> Crc', to: '        [_ | _] -> command_crc',
              cases: 'crc_is_named_apart_test'),
    # A stopped attach that names no command, or no card clock.
    Fault.new(name: 'the stopped command unnamed', source: SDIO_HOST,
              from: 'card(Next, Base, Action, Stepped, Issuing);',
              to: 'card(Next, Base, Action, Stepped, none);',
              cases: 'crc_is_named_apart_test'),
    Fault.new(name: 'the card clock unnamed', source: SDIO_HOST,
              from: 'hz_text(Hz) -> integer_to_list(Hz) ++ " Hz".', to: 'hz_text(_Hz) -> "unset".',
              cases: 'crc_is_named_apart_test'),
    # The CMD line conflict read as the command's CRC error: a board line would send the
    # search to the clock or the card instead of the pins and the chip's power.
    Fault.new(name: 'the CMD line conflict read as a CRC error', source: SDIO_HOST,
              from: '        _ when Conflict -> cmd_conflict;', to: '        _ when Conflict -> command_crc;',
              cases: 'cmd_line_conflict_is_named_test'),
    # A stop line that names the failure but drops the controller's error bits as raised.
    Fault.new(name: 'the raised error names dropped', source: SDIO_HOST,
              from: '{{device, detail(Reason)}, io_lib:format(" (controller: ~0p)", [Reason])};',
              to: '{{device, detail(Reason)}, ""};',
              cases: 'cmd_line_conflict_is_named_test')
  ].freeze

  def test_sdio_cores_pass_under_eunit
    Dir.mktmpdir('erx-sdio-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: LOG)
      %w[erx_sdio_card_tests erx_blk_write_sdio_tests erx_sdio_host_tests erx_sdio_tests].each do |cases|
        output, status = eunit(work, cases)
        assert ErlangBuild.eunit_passed?(output, status), output
      end
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-sdio-fault') do |work|
        ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS,
                                  replaced: LOG.merge(fault.source => text.sub(fault.from, fault.to)))
        output, status = eunit(work, fault.cases)
        refute status.success?, "#{fault.name} passed #{fault.cases}:\n#{output}"
        assert_match(ENDS.fetch(fault.ends), output, "#{fault.name} did not end #{fault.ends}")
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
