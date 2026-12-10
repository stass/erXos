# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/sanitizer_environment'
require_relative '../fixtures/generated_tree'

# The erx_program port's core (otp/erts/emulator/sys/erxos/erx_program_core.c) through its
# host driver, test/fixtures/erx_program_core_driver.c, under the address and undefined
# sanitizers. The model below is written from docs/design-runtime.md's "Programs as ports"
# and the order erx_gate.h and erx_event.h give a port. Every spec the driver names is
# checked against its expected answer; a start failing at each step k undoes exactly steps
# 1..k-1, last first, whether or not the undos themselves fail; every input in every state
# of the end reachable from a started program agrees with the model; and the guarantees
# erx_program_core.h states hold over every sequence of up to five inputs; no run deletes
# what the session keeps of the program's channel before the program's budget; and the
# install passes each copy once, with the rights the design gives it. Seeded failures of
# the core must each fail their check.
class ErxProgramCoreTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORE = 'otp/erts/emulator/sys/erxos/erx_program_core.c'
  # What the core links: erx_etf, which its shape reader reads frames with, and its hash.
  ETF = %w[liberx/erx_etf.c kernel/crypto/blake3/blake3.c kernel/crypto/blake3/blake3_portable.c].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')

  # The driver prints erx_program_act_t's and erx_program_phase_t's names, so no numbering is copied here.

  # The start's steps in order: the lease of a window's buffer first, taken only when the spec
  # names one, so that its return is the last undo of every release; what the session keeps of
  # the program's channel, from its own
  # budget, first, so that a release deletes it only after the program's budget; the port's
  # IRQ object, the session's doorbell, with its sink and bind; the program's budget and
  # group; both labels' gate registrations before any space carries a label; then the
  # spaces, the buffer's map into the image before the image's own, the install, the
  # program's doorbell's bind, which takes its label from the install, and the thread,
  # stopped until RUN. The lease is taken first and the pipe hand-offs next, so their undos,
  # the port's hold on the program's holder entry and then the lease's return, are the last
  # of every release, and the hand-offs' copies and doorbells follow the program's own
  # (docs/design-pipes.md, "Hand-offs").
  # The image's file gate, from the session's budget, and its entry in the file core over the
  # mapped data area follow the area's map, so a release ends the image in the core, after
  # which the core writes nothing into the area, before the area's unmap, and destroys the gate
  # only after the program's budget, with every thread that could call it
  # (docs/design-file-requests.md, "The file gate and the file thread").
  STEPS = %i[lease_take hands_take channel_create channel_map bell_create data_create data_map
             file_gate_create file_image_start irq_create sink_register irq_bind budget_create group_create gate_register_anchor
             gate_register_image anchor_create image_create lease_map image_map install
             hands_install bell_bind hands_bind thread_create].freeze
  # What undoes each step that made something; a map into the image and an install die with
  # their space, the buffer's map among them, and nothing else needs undoing. The session's own
  # maps, of the channel and of the data area, are released by undos of their own.
  UNDO = { lease_take: :lease_return, hands_take: :hold_release, channel_create: :channel_destroy,
           channel_map: :channel_unmap, bell_create: :bell_destroy,
           data_create: :data_destroy, data_map: :data_unmap, file_gate_create: :file_gate_destroy,
           file_image_start: :file_image_end, irq_create: :irq_close,
           sink_register: :sink_unregister, irq_bind: :irq_unbind, budget_create: :budget_destroy, group_create: :group_close,
           gate_register_anchor: :gate_unregister_anchor, gate_register_image: :gate_unregister_image,
           anchor_create: :anchor_destroy, image_create: :image_close, bell_bind: :bell_unbind,
           thread_create: :thread_close }.freeze
  RELEASE = STEPS.reverse.filter_map { UNDO[_1] }.freeze
  # The undos that delete or unmap what the session made from its own budget for the program:
  # docs/design-programs.md ("The channel") deletes them only after the program's budget.
  SESSION_KEPT = %i[channel_destroy channel_unmap bell_destroy data_destroy data_unmap file_gate_destroy
                    file_image_end irq_close].freeze
  # The rights of each copy the install passes, by the names of docs/design-programs.md's tables.
  # The program writes its own side of the channel alone, and only maps the session's side,
  # its peer side, which the session writes.
  INSTALL_RIGHTS = { 'budget' => %w[alloc], 'group' => %w[attach signal], 'own_side' => %w[read write map],
                     'peer_side' => %w[read map], 'doorbell' => %w[trigger],
                     'data' => %w[read write map], 'file_gate' => %w[call] }.freeze

  # Each spec the driver names and the status constant erx_program_spec_check answers.
  SPECS = {
    'good' => :ok, 'one-byte' => :ok, 'empty' => :einval, 'absolute' => :einval,
    'trailing-slash' => :einval, 'empty-component' => :einval, 'dot' => :einval, 'dot-dot' => :einval,
    'dot-alone' => :einval, 'dot-dot-alone' => :einval, 'dot-prefix' => :ok, 'dots-name' => :ok,
    'control' => :einval, 'delete' => :einval, 'nul' => :einval, 'high-byte' => :ok, 'longest' => :ok,
    'too-long' => :einval, 'pid-0' => :erange, 'pid-1' => :erange, 'pid-negative' => :erange,
    'pid-max' => :ok, 'pid-past-max' => :erange, 'pid-int64-min' => :erange,
    'guarantee-equals-cap' => :ok, 'guarantee-above-cap' => :einval, 'cap-equals-pool' => :ok,
    'cap-above-pool' => :elimit, 'cap-max' => :elimit, 'slots-0' => :einval, 'slots-max' => :ok,
    'slots-past-max' => :einval, 'lease-max' => :ok, 'lease-pages-0' => :einval,
    'lease-pages-max' => :ok, 'lease-pages-past-max' => :einval, 'no-lease-with-pages' => :einval
  }.freeze

  # The end's state as the driver prints it: the phase, FAULTED's status, and six flags.
  State = Data.define(:phase, :status, :anchor_ended, :answered, :close_held, :ran, :writing, :room_owed)
  STARTED = State.new(phase: :running, status: 0, anchor_ended: false, answered: false, close_held: false,
                      ran: false, writing: false, room_owed: false)

  # The model of the end, given the driver's constants (k) and the fault table (signals).
  class EndModel
    def initialize(constants, signals)
      @k = constants
      @signals = signals
    end

    def call(state, input)
      return [state.with(answered: true, close_held: false), state.close_held ? [[:close_port, 0]] : []] if input == [:answered]
      return [input == [:close] ? state.with(close_held: false) : state, []] if state.phase == :released
      return owner(state, input) if %i[run send written].include?(input.first)
      # An ending program takes no frame more: none is written for it, and no room is owed.
      state = state.with(writing: false, room_owed: false) if %i[fault broken refused stop].include?(input.first)
      return broken(state) if %i[broken refused].include?(input.first)

      case [state.phase, *input]
      in [:ended, :image_exit, _] then [state, []]
      # The fault's status only for an image its anchor's stop ended; an earlier halt is its own.
      in [:faulted, :image_exit, n] then image_ended(state, [[:report, n == @k.fetch('exit_parent') ? state.status : n]])
      in [:running, :image_exit, n] then image_ended(state, [[:report, n]] + stop(state, anchor_status(n)))
      in [:ended, :anchor_exit, _] then release(state, port_open: true)
      in [_, :anchor_exit, _] then [state.with(anchor_ended: true), []]
      in [:running, :fault, kind] then [state.with(phase: :faulted, status: fault_status(kind)), stop(state, fault_status(kind))]
      in [_, :fault, _] then [state, []]
      in [:running, :stop, n] then [state.with(phase: :faulted, status: n), stop(state, n)]
      in [_, :stop, _] then [state, []]
      in [phase, :close | :lost => how]
        release(state, before: phase == :running ? stop(state, @k.fetch('killed')) : [], port_open: how == :lost)
      end
    end

    private

    # The owner's commands act only on a live program whose start's answer was read: one
    # thread start ever, and one frame at a time; a send while one is written is busy, and the
    # frame's written then owes the owner its room once.
    def owner(state, input)
      alive = state.answered && state.phase == :running && !state.anchor_ended
      case input
      in [:run] if alive && !state.ran then [state.with(ran: true), [[:thread_start, 0]]]
      in [:send] if alive && !state.writing then [state.with(writing: true), [[:write, 0]]]
      in [:send] if alive then [state.with(room_owed: true), [[:busy, 0]]]
      in [:written] if state.writing
        [state.with(writing: false, room_owed: false), state.room_owed ? [[:room, 0]] : []]
      else [state, []]
      end
    end

    # A broken channel, or a frame the driver refused, ends a running program as a fault with
    # SIGSYS's status does.
    def broken(state)
      return [state, []] unless state.phase == :running

      status = @k.fetch('exit_signal') + @k.fetch('sigsys')
      [state.with(phase: :faulted, status: status), stop(state, status)]
    end

    # A stop of the anchor, unless its exit record arrived.
    def stop(state, status) = state.anchor_ended ? [] : [[:stop_anchor, status]]

    def image_ended(state, actions)
      ended = state.with(phase: :ended, status: 0)
      state.anchor_ended ? release(ended, before: actions, port_open: true) : [ended, actions]
    end

    # The port's close comes with the release once the answer was read, else it is held.
    def release(state, port_open:, before: [])
      close = port_open && state.answered ? [[:close_port, 0]] : []
      [STARTED.with(phase: :released, answered: state.answered, close_held: port_open && !state.answered),
       before + RELEASE.map { [_1, 0] } + close]
    end

    # erx_space_stop refuses the kernel's own statuses, so an image that ended by one has its
    # anchor stopped as a close would.
    def anchor_status(n)
      kernel_own = %w[exit_parent exit_released exit_nothread].map { @k.fetch(_1) }
      kernel_own.include?(n) ? @k.fetch('killed') : n
    end

    def fault_status(kind)
      signal = @signals.fetch(kind)
      @k.fetch('exit_signal') + (signal.zero? ? @k.fetch('sigkill') : signal)
    end
  end

  def test_specs_are_checked
    assert_empty spec_differences(output), spec_differences(output).join("\n")
  end

  # docs/design-display.md, "The pixel area": the take is the start's first effect, so the
  # lease's return is the last undo of a failed start and the last of every release.
  def test_the_lease_is_returned_last
    takers = output[:starts].reject { |_name, (acts, _status)| acts.empty? }
    refute_empty takers
    takers.each do |name, (acts, _status)|
      assert_equal :lease_take, acts.first, "start #{name} does not take the lease first"
      assert_equal :lease_return, acts.last, "start #{name} does not return the lease last" if acts.include?(:lease_return)
    end
    assert_equal :lease_return, RELEASE.last
  end

  # The lease is taken first and the hand-offs next, so a release lets the port's hold go just
  # before it returns the lease, both after the anchor's destroy (docs/design-runtime.md,
  # "Programs as ports", step 1).
  def test_the_hands_are_taken_after_the_lease_and_let_go_before_its_return
    assert_equal %i[lease_take hands_take], STEPS.first(2)
    assert_equal %i[hold_release lease_return], RELEASE.last(2)
    every = output[:starts].map { |_name, (acts, _)| acts } + output[:ends].map { |_, (_, acts)| acts.map(&:first) }
    both = every.select { _1.include?(:hold_release) && _1.include?(:lease_return) }
    refute_empty both
    both.each { |acts| assert_equal acts.index(:hold_release) + 1, acts.index(:lease_return), acts.inspect }
  end

  def test_a_failed_step_undoes_exactly_the_steps_before_it
    assert_empty start_differences(output), start_differences(output).join("\n")
  end

  def test_every_end_transition_agrees_with_the_model
    assert_empty end_differences(output), end_differences(output).first(20).join("\n")
  end

  def test_the_guarantees_hold_over_input_sequences
    assert_empty broken_guarantees(output), broken_guarantees(output).first(20).join("\n")
  end

  def test_the_session_deletes_its_channel_only_after_the_programs_budget
    assert_empty order_violations(output), order_violations(output).first(20).join("\n")
  end

  def test_the_file_image_ends_before_its_data_area_is_unmapped
    assert_empty area_violations(output), area_violations(output).first(20).join("\n")
  end

  def test_each_side_of_the_channel_has_one_writer
    assert_empty side_differences(output), side_differences(output).join("\n")
  end

  def test_a_data_copy_stays_within_the_slot_it_names
    assert_empty data_differences(output), data_differences(output).first(20).join("\n")
  end

  def test_the_install_passes_each_copy_once_with_its_rights
    assert_empty install_differences(output), install_differences(output).join("\n")
  end

  def test_the_ports_hold_is_let_go_last_after_the_anchor
    assert_empty hold_violations(output), hold_violations(output).first(20).join("\n")
  end

  def test_a_hand_offs_copies_carry_no_more_than_a_pipes_copy
    assert_empty hand_differences(output), hand_differences(output).join("\n")
  end

  # The core's plan rows from the channel's to the budget's, which the first seed reorders.
  KEPT_ROWS = ['{ ERX_PROGRAM_CHANNEL_CREATE, ERX_PROGRAM_CHANNEL_DESTROY },',
               '{ ERX_PROGRAM_CHANNEL_MAP, ERX_PROGRAM_CHANNEL_UNMAP },',
               '{ ERX_PROGRAM_BELL_CREATE, ERX_PROGRAM_BELL_DESTROY },',
               '{ ERX_PROGRAM_DATA_CREATE, ERX_PROGRAM_DATA_DESTROY },',
               '{ ERX_PROGRAM_DATA_MAP, ERX_PROGRAM_DATA_UNMAP },',
               '{ ERX_PROGRAM_FILE_GATE_CREATE, ERX_PROGRAM_FILE_GATE_DESTROY },',
               '{ ERX_PROGRAM_FILE_IMAGE_START, ERX_PROGRAM_FILE_IMAGE_END },',
               '{ ERX_PROGRAM_IRQ_CREATE, ERX_PROGRAM_IRQ_CLOSE },',
               '{ ERX_PROGRAM_SINK_REGISTER, ERX_PROGRAM_SINK_UNREGISTER },',
               '{ ERX_PROGRAM_IRQ_BIND, ERX_PROGRAM_IRQ_UNBIND },',
               '{ ERX_PROGRAM_BUDGET_CREATE, ERX_PROGRAM_BUDGET_DESTROY },'].freeze

  # The core's plan rows from the hand-offs' take to the anchor's, which a seed reorders so the
  # port's hold is let go before the anchor is destroyed.
  HOLD_ROWS = ['{ ERX_PROGRAM_HANDS_TAKE, ERX_PROGRAM_HOLD_RELEASE },', *KEPT_ROWS,
               '{ ERX_PROGRAM_GROUP_CREATE, ERX_PROGRAM_GROUP_CLOSE },',
               '{ ERX_PROGRAM_GATE_REGISTER_ANCHOR, ERX_PROGRAM_GATE_UNREGISTER_ANCHOR },',
               '{ ERX_PROGRAM_GATE_REGISTER_IMAGE, ERX_PROGRAM_GATE_UNREGISTER_IMAGE },',
               '{ ERX_PROGRAM_ANCHOR_CREATE, ERX_PROGRAM_ANCHOR_DESTROY },'].freeze

  # A seeded failure of the core, the check that must catch it, and the edit that plants it.
  MUTANTS = {
    'a start past the programs quota is let through' =>
      [:start_differences, 'session->open > session->quota', 'session->open > session->quota + 1'],
    'the channel is made after the budget' =>
      [:order_violations, KEPT_ROWS.join("\n\t"), ([KEPT_ROWS.last] + KEPT_ROWS[0..-2]).join("\n\t")],
    "the channel's destroy is skipped" =>
      [:start_differences, '{ ERX_PROGRAM_CHANNEL_CREATE, ERX_PROGRAM_CHANNEL_DESTROY },',
       '{ ERX_PROGRAM_CHANNEL_CREATE, NO_UNDO },'],
    "the channel's two sides' rights are swapped" =>
      [:install_differences,
       "[ERX_PROGRAM_ARG_OWN_SIDE] = ERX_HR_READ | ERX_HR_WRITE | ERX_HR_MAP,\n\t[ERX_PROGRAM_ARG_PEER_SIDE] = ERX_HR_READ | ERX_HR_MAP,",
       "[ERX_PROGRAM_ARG_OWN_SIDE] = ERX_HR_READ | ERX_HR_MAP,\n\t[ERX_PROGRAM_ARG_PEER_SIDE] = ERX_HR_READ | ERX_HR_WRITE | ERX_HR_MAP,"],
    "the session maps the program's side writable" =>
      [:side_differences, '!= 0 ? ERX_PROT_R : ERX_PROT_RW', '!= 0 ? ERX_PROT_RW : ERX_PROT_R'],
    'the session maps an index that is not a side' =>
      [:side_differences, "\tdefault:\n\t\treturn (0);", "\tdefault:\n\t\treturn (index < ERX_PROGRAM_INSTALLS ? ERX_PROT_RW : 0);"],
    'a byte count past the slot, bounded by the data area alone' =>
      [:data_differences, 'count > ERX_PROG_DATA_SLOT_BYTES)', 'count > slots * ERX_PROG_DATA_SLOT_BYTES)'],
    'a byte count one past the slot, and past the data area in its last slot' =>
      [:data_differences, 'count > ERX_PROG_DATA_SLOT_BYTES)', 'count > ERX_PROG_DATA_SLOT_BYTES + 1)'],
    'a slot past the data area' =>
      [:data_differences, 'slot >= slots', 'slot > slots'],
    'the session maps the data area read-only' =>
      [:side_differences, "case ERX_PROGRAM_INSTALL_DATA:\n\t\treturn (ERX_PROT_RW);",
       "case ERX_PROGRAM_INSTALL_DATA:\n\t\treturn (ERX_PROT_R);"],
    "the file image starts before the data area's map, so it ends after the unmap" =>
      [:area_violations, "{ ERX_PROGRAM_DATA_MAP, ERX_PROGRAM_DATA_UNMAP },\n\t{ ERX_PROGRAM_FILE_GATE_CREATE, ERX_PROGRAM_FILE_GATE_DESTROY },\n\t{ ERX_PROGRAM_FILE_IMAGE_START, ERX_PROGRAM_FILE_IMAGE_END },",
       "{ ERX_PROGRAM_FILE_GATE_CREATE, ERX_PROGRAM_FILE_GATE_DESTROY },\n\t{ ERX_PROGRAM_FILE_IMAGE_START, ERX_PROGRAM_FILE_IMAGE_END },\n\t{ ERX_PROGRAM_DATA_MAP, ERX_PROGRAM_DATA_UNMAP },"],
    "the file image is never ended" =>
      [:area_violations, '{ ERX_PROGRAM_FILE_IMAGE_START, ERX_PROGRAM_FILE_IMAGE_END },', '{ ERX_PROGRAM_FILE_IMAGE_START, NO_UNDO },'],
    'the file gate is passed with more than the right to call' =>
      [:install_differences, '[ERX_PROGRAM_INSTALL_FILE_GATE] = ERX_HR_CALL,', '[ERX_PROGRAM_INSTALL_FILE_GATE] = ERX_HR_CALL | ERX_HR_DUP,'],
    'a slot starts at the area, over its cells' =>
      [:data_differences, '*offset = erx_file_area_slot_offset(slot);', '*offset = slot * ERX_PROG_DATA_SLOT_BYTES;'],
    "the data area's map is never undone" =>
      [:start_differences, '{ ERX_PROGRAM_DATA_MAP, ERX_PROGRAM_DATA_UNMAP },', '{ ERX_PROGRAM_DATA_MAP, NO_UNDO },'],
    'the install passes one copy fewer' =>
      [:install_differences, 'count - first < ERX_MSG_CAPS ? count - first :',
       'count - 1 - first < ERX_MSG_CAPS ? count - 1 - first :'],
    "the port's hold is let go before the anchor is destroyed" =>
      [:hold_violations, HOLD_ROWS.join("\n\t"), (HOLD_ROWS.drop(1) + HOLD_ROWS.first(1)).join("\n\t")],
    "a hand-off's copy keeps DUP" =>
      [:hand_differences, 'return (rights & HAND_RIGHTS);', 'return (rights & (HAND_RIGHTS | ERX_HR_DUP));'],
    'an undo is skipped' =>
      [:start_differences, '{ ERX_PROGRAM_GATE_REGISTER_IMAGE, ERX_PROGRAM_GATE_UNREGISTER_IMAGE },',
       '{ ERX_PROGRAM_GATE_REGISTER_IMAGE, NO_UNDO },'],
    'the lease is never returned' =>
      [:start_differences, '{ ERX_PROGRAM_LEASE_TAKE, ERX_PROGRAM_LEASE_RETURN },', '{ ERX_PROGRAM_LEASE_TAKE, NO_UNDO },'],
    "a lease's pages are not bounded" =>
      [:spec_differences, 'spec->lease_pages > ERX_PROG_MEM_BYTES / ERX_PAGE_SIZE', 'spec->lease_pages > UINT64_MAX - 1'],
    'two steps are swapped' =>
      [:start_differences,
       "{ ERX_PROGRAM_GATE_REGISTER_IMAGE, ERX_PROGRAM_GATE_UNREGISTER_IMAGE },\n\t{ ERX_PROGRAM_ANCHOR_CREATE, ERX_PROGRAM_ANCHOR_DESTROY },",
       "{ ERX_PROGRAM_ANCHOR_CREATE, ERX_PROGRAM_ANCHOR_DESTROY },\n\t{ ERX_PROGRAM_GATE_REGISTER_IMAGE, ERX_PROGRAM_GATE_UNREGISTER_IMAGE },"],
    "a fault's status is lost to the image's exit record" =>
      [:broken_guarantees, '? end->status : input.status', '? input.status : input.status'],
    "a fault's status overrides the image's own halt" =>
      [:broken_guarantees, 'input.status == ERX_EXIT_PARENT ? end->status : input.status', 'end->status'],
    'a released program still acts' =>
      [:end_differences, 'if (end->phase == ERX_PROGRAM_RELEASED) {', 'if (0) {'],
    'a run before the answer starts the thread' =>
      [:broken_guarantees, 'return (end->answered && end->phase', 'return ((end->answered || 1) && end->phase'],
    'a send while a frame is written writes again' =>
      [:broken_guarantees, 'if (end->writing) {', 'if (0) {'],
    'a busy send owes no room' =>
      [:broken_guarantees, "\t\t\tend->room_owed = true;\n", ''],
    'the room is never sent' =>
      [:broken_guarantees, 'return (put(actions, 0, ERX_PROGRAM_ROOM, 0));', 'return (0);'],
    'a refused frame ends the program with no status' =>
      [:end_differences, "\tcase ERX_PROGRAM_STOP:\n\t\treturn (input.status);", "\tcase ERX_PROGRAM_STOP:\n\tcase ERX_PROGRAM_REFUSED:\n\t\treturn (input.status);"],
    'a second run starts the first thread again' =>
      [:broken_guarantees, 'if (!alive(end) || end->ran)', 'if (!alive(end))'],
    "a broken channel ends the program with another signal's status" =>
      [:end_differences, 'return (ERX_EXIT_SIGNAL + ERX_SIGSYS);', 'return (ERX_EXIT_SIGNAL + ERX_SIGSEGV);'],
    'the port closes before the start answer is read' =>
      [:broken_guarantees, 'if (!closing && end->answered)', 'if (!closing)'],
    "the image's and the anchor's exits are swapped" =>
      [:end_differences, 'space == ERX_PROGRAM_SPACE_ANCHOR ?', 'space == ERX_PROGRAM_SPACE_IMAGE ?'],
    "the anchor's exit releases before the image's report" =>
      [:broken_guarantees, 'end->phase == ERX_PROGRAM_ENDED ? release(end, actions, 0, false) : 0',
       'release(end, actions, 0, false)']
  }.freeze

  def test_seeded_failures_are_caught
    source = File.read(File.join(ROOT, CORE))
    Dir.mktmpdir('erx-program-core-mutant-') do |directory|
      MUTANTS.each do |name, (check, original, replacement)|
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place of the core"
        path = File.join(directory, "#{name.tr(" '", '--')}.c")
        File.write(path, source.sub(original, replacement))
        refute_empty send(check, parse(run_driver(build(path)))), "seeded failure not caught: #{name}"
      end
    end
  end

  private

  def output = @output ||= parse(run_driver(build(File.join(ROOT, CORE))))

  def constant(name) = output[:constants].fetch(name)

  def start_differences(out)
    k = out[:constants]
    expected = { 'ok' => [STEPS, k.fetch('ok')], 'refused' => [[], k.fetch('erange')],
                 'first-call-fails' => [[], k.fetch('step_failure')], 'after-done' => [STEPS, k.fetch('ok')],
                 'quota-last' => [STEPS, k.fetch('ok')], 'past-quota' => [[], k.fetch('elimit')] }
    (1..STEPS.size).each do |step|
      run = [STEPS.first(step) + STEPS.first(step - 1).reverse.filter_map { UNDO[_1] }, k.fetch('step_failure')]
      expected["fail-#{step}"] = run
      expected["undo-fail-#{step}"] = run
    end
    differences = expected.reject { |name, run| out[:starts][name] == run }
    differences.map { |name, run| "start #{name}: got #{out[:starts][name].inspect}, want #{run.inspect}" } +
      (out[:starts].keys - expected.keys).map { "start #{_1}: not expected" }
  end

  # Every run of actions the core returned, a start's or an end's, that destroys the program's
  # budget and deletes or unmaps something the session kept before it.
  def order_violations(out)
    runs = out[:starts].map { |name, (acts, _)| ["start #{name}", acts] } +
           out[:ends].map { |(state, input), (_, acts)| ["end #{state.to_h} #{input.inspect}", acts.map(&:first)] }
    destroying = runs.select { |_, acts| acts.include?(:budget_destroy) }
    return ['no run destroys the budget'] if destroying.empty?

    destroying.filter_map do |name, acts|
      early = acts.take_while { _1 != :budget_destroy } & SESSION_KEPT
      "#{name}: #{early.inspect} before budget_destroy" unless early.empty?
    end
  end

  # Each spec's answer against SPECS, and every spec named once.
  def spec_differences(out)
    named = SPECS.keys.sort == out[:specs].keys.sort ? [] : ["specs named: #{out[:specs].keys.sort.inspect}"]
    named + SPECS.reject { |name, status| out[:specs][name] == constant(status.to_s) }
                 .map { |name, _| "spec #{name}: got #{out[:specs][name].inspect}" }
  end

  # The install's copies against INSTALL_RIGHTS, and its passes against a cover of every index once.
  def install_differences(out)
    k = out[:constants]
    want = INSTALL_RIGHTS.transform_values { |rights| rights.sum { k.fetch("hr_#{_1}") } }
    got = out[:installs].reject { |name, _| name == 'past' }
    shared = got.select { |_, rights| rights & (k.fetch('hr_dup') | k.fetch('hr_give') | k.fetch('hr_destroy')) != 0 }
    (got == want ? [] : ["installs: got #{got.inspect}, want #{want.inspect}"]) +
      shared.keys.map { "install #{_1}: carries DUP, GIVE or DESTROY" } +
      (out[:installs].fetch('past', nil) == 0 ? [] : ['an index past the last has rights']) +
      batch_differences(out[:batches], got.size, k.fetch('msg_caps'))
  end

  # Every run of actions in which the file image's start succeeded and that unmaps the data area
  # ends the image in the file core first, so the core never writes into an area the session no
  # longer maps. A failed start's steps before its failing one succeeded; every end's release
  # follows a whole start.
  def area_violations(out)
    starts = out[:starts].map do |name, (acts, _)|
      failed = name[/fail-(\d+)\z/, 1]&.to_i
      ["start #{name}", acts, (failed ? acts.first(failed - 1) : acts).include?(:file_image_start)]
    end
    ends = out[:ends].map { |(state, input), (_, acts)| ["end #{state.to_h} #{input.inspect}", acts.map(&:first), true] }
    unmapping = (starts + ends).select { |_, acts, started| started && acts.include?(:data_unmap) }
    return ['no run unmaps the data area'] if unmapping.empty?

    unmapping.filter_map do |name, acts, _|
      at = acts.index(:file_image_end)
      "#{name}: data_unmap with no file_image_end before it" if at.nil? || at > acts.index(:data_unmap)
    end
  end

  # Every run of the core that lets the port's hold go, a failed start's or a release, lets it
  # go after every undo but the lease's return, which comes last, and after the anchor's
  # destroy whenever the run destroys the anchor; and a run that destroys the anchor always
  # lets the hold go (docs/design-pipes.md, "A program's gone").
  def hold_violations(out)
    runs = out[:starts].map { |name, (acts, _)| ["start #{name}", acts] } +
           out[:ends].map { |(state, input), (_, acts)| ["end #{state.to_h} #{input.inspect}", acts.map(&:first)] }
    runs.flat_map { |name, acts| hold_problems(name, acts) }
  end

  def hold_problems(name, acts)
    at = acts.index(:hold_release)
    destroys = acts.index(:anchor_destroy)
    return destroys ? ["#{name}: destroys the anchor and keeps the port's hold"] : [] if at.nil?

    late = acts.drop(at + 1) & (UNDO.values - [:lease_return])
    [("#{name}: #{late.inspect} after hold_release" unless late.empty?),
     ("#{name}: hold_release before anchor_destroy" if destroys && destroys > at)].compact
  end

  # A hand-off's copy keeps only what a pipe's copy may carry, READ, WRITE, MAP and TRIGGER
  # (docs/design-pipes.md, "The rights of a copy"), and the passes of the largest hand-off cover
  # each of its copies once.
  def hand_differences(out)
    k = out[:constants]
    most = %w[read write map trigger].sum { k.fetch("hr_#{_1}") }
    wrong = out[:hand_rights].reject { |given, passed| passed == given & most }
    wrong.map { |given, passed| "hand rights #{given}: passed #{passed}, want #{given & most}" } +
      batch_differences(out[:hand_batches], k.fetch('hand_copies_max'), k.fetch('msg_caps'))
  end

  # The session maps the program's side read-only and its own read-write, so each side has
  # exactly one writer, the party whose copy carries WRITE; it maps the data area read-write,
  # since its handler copies a read's bytes into a slot and a write's out of one
  # (docs/design-programs.md, "Descriptors and files"); and it maps nothing else.
  def side_differences(out)
    k = out[:constants]
    want = out[:prots].keys.to_h { [_1, 0] }
                      .merge('own_side' => k.fetch('prot_r'), 'peer_side' => k.fetch('prot_rw'), 'data' => k.fetch('prot_rw'))
    writers = %w[own_side peer_side].reject do |side|
      (out[:installs].fetch(side) & k.fetch('hr_write') != 0) ^ (out[:prots].fetch(side) == k.fetch('prot_rw'))
    end
    (out[:prots] == want ? [] : ["session mappings: got #{out[:prots].inspect}, want #{want.inspect}"]) +
      writers.map { "side #{_1}: not exactly one writer" }
  end

  # Each copy the driver asked about, a slot and a count in a data area of some slots: admitted
  # exactly when the slot is one of the area's and the count at most a slot's bytes, at the
  # slot's first byte, so an admitted copy never leaves its slot or the area.
  def data_differences(out)
    slot_bytes = constant('data_slot_bytes')
    problems = out[:data].filter_map do |(slots, slot, count), (status, offset)|
      want = slot < slots && count <= slot_bytes ? [constant('ok'), constant('data_cells_bytes') + slot * slot_bytes] : [constant('einval'), 0]
      "data slots #{slots} slot #{slot} count #{count}: got #{[status, offset]}, want #{want}" unless [status, offset] == want
    end
    out[:data].empty? ? ['the driver asked about no data copy'] : problems
  end

  # Passes from 0, each where the last ended, must reach exactly count in steps of 1..caps.
  def batch_differences(batches, count, caps)
    first = 0
    first += batches.fetch(first) while first < count && batches.fetch(first).between?(1, caps)
    problems = first == count ? [] : ["passes from 0 stop at #{first}, not #{count}"]
    problems + (count..count + 1).filter_map { "a pass from #{_1} passes #{batches[_1]}" unless batches[_1] == 0 }
  end

  def end_differences(out)
    model = EndModel.new(out[:constants], out[:signals])
    out[:ends].filter_map do |(state, input), got|
      want = model.call(state, input)
      "end #{state.to_h} #{input.inspect}: got #{got.inspect}, want #{want.inspect}" unless got == want
    end
  end

  # Walks every sequence of up to five inputs from a started program through the driver's own
  # table and checks erx_program_core.h's guarantees on what each sequence asked for.
  def broken_guarantees(out)
    k = out[:constants]
    inputs = [[:image_exit, 0], [:image_exit, 42], [:image_exit, k.fetch('exit_parent')],
              [:anchor_exit, k.fetch('killed')], [:fault, 1], [:fault, 10], [:close], [:lost], [:answered],
              [:run], [:send], [:written], [:broken], [:refused], [:stop, 268]]
    (1..5).flat_map { inputs.repeated_permutation(_1).to_a }.filter_map do |sequence|
      problem = sequence_problem(out, sequence)
      "#{sequence.inspect}: #{problem}" if problem
    end
  end

  def sequence_problem(out, sequence)
    state = STARTED
    asked = sequence.map do |input|
      row = out[:ends][[state, input]] or return "no row for #{state.to_h} #{input.inspect}"
      state = row.first
      row.last
    end
    release_violation(sequence, asked, state) || port_violation(sequence, asked) || owner_violation(sequence, asked) ||
      report_violation(out, sequence, asked)
  end

  # The anchor's stop and the release: each at most once, the release whole, and nothing of
  # the program after it.
  def release_violation(sequence, asked, state)
    acts = asked.flatten(1).map(&:first)
    released_at = asked.index { |actions| actions.map(&:first).include?(:budget_destroy) }
    anchor_ended_at = sequence.index { _1.first == :anchor_exit }
    return 'more than one anchor stop' if acts.count(:stop_anchor) > 1
    return "an anchor stopped after its exit" if anchor_ended_at && asked.drop(anchor_ended_at).flatten(1).any? { _1.first == :stop_anchor }
    return 'released but no release' if state.phase == :released && released_at.nil?
    return nil unless released_at
    return 'a release is not whole or not once' if acts.each_cons(RELEASE.size).count(RELEASE) != 1

    after = asked[released_at].map(&:first).drop_while { _1 != RELEASE.last }.drop(1) +
            asked.drop(released_at + 1).flatten(1).map(&:first)
    'actions of the program after the release' unless after.all?(:close_port)
  end

  # The port's close: at most once, never at or after a close of the port, never before the
  # start's answer is read, and owed once the program released with the answer read.
  def port_violation(sequence, asked)
    closes = asked.each_index.select { |at| asked[at].any? { _1.first == :close_port } }
    answered_at = sequence.index([:answered])
    closed_at = sequence.index([:close])
    released_at = asked.index { |actions| actions.map(&:first).include?(:budget_destroy) }
    return 'more than one close of the port' if asked.flatten(1).count { _1.first == :close_port } > 1
    return 'the port closed before the answer was read' if closes.any? { answered_at.nil? || _1 < answered_at }
    return 'the port closed after it was closing' if closes.any? { closed_at && _1 >= closed_at }
    owed = released_at && sequence[released_at] != [:close] && answered_at && closed_at.nil?
    'the port was never closed' if owed && closes.empty?
  end

  # A thread start at most once, and a write only while none is open, each only after the
  # answer and before any release, close or loss.
  def owner_violation(sequence, asked)
    acts = asked.map { |actions| actions.map(&:first) }
    answered_at = sequence.index([:answered])
    over_at = acts.index { _1.include?(:budget_destroy) } || sequence.size
    starts = acts.each_index.select { acts[_1].include?(:thread_start) }
    writes = acts.each_index.select { acts[_1].include?(:write) }
    early = (starts + writes).any? { answered_at.nil? || _1 < answered_at || _1 >= over_at }
    open = writes.each_cons(2).any? { |a, b| sequence[a + 1...b].none? { %i[written broken].include?(_1.first) } }
    return 'more than one thread start' if starts.size > 1
    return 'a room without a busy since the last write' unless rooms_owed?(sequence, acts)
    return 'a start or a write before the answer or after the end' if early

    'a write while another is open' if open
  end

  # The inputs that end a running program.
  ENDING = %i[fault broken refused stop].freeze

  # Each room comes at a written, after a busy since the last write, and a busy whose frame is
  # written is answered by a room there, unless the program was ending by then: a fault, a broken
  # channel, a refused frame or a stop drops the room owed, since the program takes no frame more.
  def rooms_owed?(sequence, acts)
    owed = false
    acts.each_with_index.all? do |actions, at|
      fine = actions.include?(:room) ? owed && sequence[at] == [:written] : !(owed && actions.empty? && sequence[at] == [:written] && acts[0...at].rindex { _1.include?(:write) })
      owed = true if actions.include?(:busy)
      owed = false if actions.include?(:room) || ENDING.include?(sequence[at].first) || actions.include?(:budget_destroy)
      fine
    end
  end

  # The one report: from the image's exit record before any close or loss, with its status,
  # or the first fault's status for an image the fault's stop ended.
  def report_violation(out, sequence, asked)
    reports = asked.flatten(1).select { _1.first == :report }
    live = sequence.take_while { !%i[close lost].include?(_1.first) }
    image_at = live.index { _1.first == :image_exit }
    want = []
    if image_at
      fault = live.first(image_at).find { %i[fault broken refused stop].include?(_1.first) }
      status = live[image_at].last
      by_stop = fault && status == out[:constants].fetch('exit_parent')
      want = [[:report, by_stop ? fault_status(out, fault) : status]]
    end
    "reported #{reports.inspect}, want #{want.inspect}" unless reports == want
  end

  # A fault input's status: its kind's signal, SIGSYS's for a broken channel or a refused frame,
  # or a stop's own.
  def fault_status(out, (input, kind))
    k = out[:constants]
    return kind if input == :stop
    return k.fetch('exit_signal') + k.fetch(%q(sigsys)) if input == :refused
    signal = input == :broken ? k.fetch(%q(sigsys)) : out[:signals].fetch(kind)
    k.fetch('exit_signal') + (signal.zero? ? k.fetch('sigkill') : signal)
  end

  def build(source)
    @directory ||= Dir.mktmpdir('erx-program-core-')
    binary = File.join(@directory, File.basename(source, '.c'))
    log, status = Open3.capture2e(COMPILER, *FLAGS, *Erx::Generated.include_flags(root: ROOT),
                                  '-I', File.join(ROOT, 'include'),
                                  '-I', File.join(ROOT, 'otp/erts/emulator/sys/erxos'),
                                  *%w[kernel/crypto kernel/crypto/blake3].flat_map { ['-I', File.join(ROOT, _1)] },
                                  File.join(ROOT, 'test/fixtures/erx_program_core_driver.c'), source, *ETF.map { File.join(ROOT, _1) },
                                  '-o', binary, stdin_data: '')
    assert status.success?, log
    binary
  end

  # The driver's lines. Anything but a clean exit, a sanitizer's report included, is a broken run.
  def run_driver(binary)
    log, status = Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), binary, stdin_data: '')
    assert status.success?, log
    log.lines(chomp: true)
  end

  def parse(lines)
    out = { acts: {}, phases: {}, constants: {}, signals: {}, specs: {}, starts: {}, ends: {}, installs: {},
            prots: {}, data: {}, batches: {}, hand_batches: {}, hand_rights: {} }
    lines.each { parse_line(out, _1.split) }
    out
  end

  def parse_line(out, words)
    case words
    in ['const', name, value] then out[:constants][name] = Integer(value)
    in ['signal', kind, signal] then out[:signals][Integer(kind)] = Integer(signal)
    in ['spec', name, status] then out[:specs][name] = Integer(status)
    in ['install', _, name, rights] then out[:installs][name] = Integer(rights)
    in ['prot', _, name, prot] then out[:prots][name] = Integer(prot)
    in ['data', slots, slot, count, '=', status, offset]
      out[:data][[slots, slot, count].map { Integer(_1) }] = [Integer(status), Integer(offset)]
    in ['batch', first, count] then out[:batches][Integer(first)] = Integer(count)
    in ['handbatch', first, count] then out[:hand_batches][Integer(first)] = Integer(count)
    in ['handrights', given, passed] then out[:hand_rights][Integer(given)] = Integer(passed)
    in ['act', value, name] then out[:acts][Integer(value)] = name.to_sym
    in ['phase', value, name] then out[:phases][Integer(value)] = name.to_sym
    in ['start', name, *acts, '=', error] then out[:starts][name] = [acts.map { out[:acts].fetch(Integer(_1)) }, Integer(error)]
    in ['end', *row] then parse_end(out, *row.slice_when { |word, _| word == '=' }.map { _1 - ['='] })
    end
  end

  def parse_end(out, before, after)
    out[:ends][[state_of(out, before.first(8)), input_of(before.drop(8))]] =
      [state_of(out, after.first(8)), after.drop(8).map { action_of(out, _1) }]
  end

  def state_of(out, (phase, status, anchor_ended, answered, close_held, ran, writing, room_owed))
    State.new(phase: out[:phases].fetch(Integer(phase)), status: Integer(status),
              anchor_ended: anchor_ended == '1', answered: answered == '1', close_held: close_held == '1',
              ran: ran == '1', writing: writing == '1', room_owed: room_owed == '1')
  end

  def input_of(words) = [words.first.to_sym, *words.drop(1).map { Integer(_1) }]

  def action_of(out, word)
    act, status = word.split(':')
    [out[:acts].fetch(Integer(act)), Integer(status)]
  end

  def teardown
    FileUtils.rm_rf(@directory) if @directory
  end
end
