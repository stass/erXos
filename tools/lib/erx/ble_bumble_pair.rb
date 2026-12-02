# frozen_string_literal: true

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause

require_relative 'ble_bumble_check'
require_relative 'bt_pair_peer'
require_relative 'error'
require_relative 'line_escape'

module Erx
  # The Bumble side of the pairing card's checklist (docs/design-bluetooth.md, "On the
  # board"): stage 4's pairing rows of "On QEMU against Bumble" run against the board,
  # pair_peer.py on the development host's USB controller (BtPairPeer), with the board's
  # console played by the operator, who types what the run asks at the board's console and
  # pastes back the lines the board prints. The rows are the QEMU cell's own checkpoints
  # (BtPairPeer::Cells): the display window, whose peer types the passkey `btpair display`
  # prints and reads bondcheck's three values, `bonded` among them, once the store keeps
  # the bond; the nodisplay window, whose Just Works bond reads `encrypted` alone; the
  # forget of the nodisplay bond while its peer holds its link, after which a stranger with
  # its address and a copier with the display peer's are refused; and, the Bluetooth domain
  # restarted, the display peer's reconnection with its kept key. The bond's name row is
  # judged by the bonds file the forget prints: the pairing card serves no handler that logs
  # what its links say, so the echo's half of that row is reported unsupported.
  #
  # The operator's lines are the board's text and untrusted: each is read as a peer's line
  # is (BtPairPeer::Reader, LINE_MAX octets, a deadline), matched against the checkpoint's
  # closed pattern, and never shown but escaped.
  module BleBumblePair
    # The peers' static random addresses on the board's air, apart from the QEMU cell's.
    ADDRESSES = { 'display' => 'F0:5E:12:B7:00:11', 'nodisplay' => 'F0:5E:12:B7:00:12' }.freeze
    LEVELS = { 'display' => 'authenticated', 'nodisplay' => 'unauthenticated' }.freeze
    MODES = { 'display' => :keyboard, 'nodisplay' => :none }.freeze
    # An operator's Enter, with nothing else on the line.
    ENTER = /\A\r?\n\z/n
    # How long the run waits for the operator's Enter at a step the operator paces.
    OPERATOR_SECONDS = 600
    # The Bluetooth domain's restart, the board's reboot at most, before the operator's Enter.
    RESTART_SECONDS = 900
    CLEAR = "echo forget all > #{BtPairPeer::Cells::CTL}"
    Cells = BtPairPeer::Cells
    # What the operator pastes at each of the window's checkpoints, by its pattern.
    PASTE = { Cells::WAITING_STEP => 'the `waiting` line',
              Cells::PASSKEY_STEP => 'the `passkey NNNNNN ADDRESS` line, within 30 s of the `waiting` line (the SMP timer)',
              Cells::OUTCOME_STEP => 'the `bonded ...` line, or the line that ended the window',
              Cells::FORGOT_STEP => 'the `forgot ...` line, within 60 s of the run asking for it' }.freeze
    BOND_NAME = BleBumbleCheck::Step.new(
      name: "bond's name, the echo's log", status: 'unsupported',
      detail: 'the pairing card runs no handler that logs its links; the bonds file listed the display bond before the restart'
    )

    module_function

    # The display and nodisplay rows, each peer's key store in directory.
    def rows(directory)
      ADDRESSES.map do |window, address|
        identity = BtPairPeer::Identity.new(address: address, address_type: 'random',
                                            keystore: File.join(directory, "#{window}.keys.json"))
        Cells::Row.new(name: window, mode: MODES.fetch(window), identity: identity, window: window,
                       level: LEVELS.fetch(window))
      end
    end

    # The copier's identity: the display row's address and an empty key store of its own.
    def copier(directory)
      BtPairPeer::Identity.new(address: ADDRESSES.fetch('display'), address_type: 'random',
                               keystore: File.join(directory, 'copier.keys.json'))
    end

    # The run's checkpoints, in order: the board's bonds cleared, so a run before leaves
    # nothing for this one's addresses to meet; the two windows (Cells.pairing); the forget
    # (Cells.forget); the restart and the display peer's reconnection (Cells.reconnect). A
    # checkpoint with `say` asks the operator for something other than a pasted line.
    def points(peers:, directory:, bonds:)
      rows = rows(directory)
      ready = [{ name: 'root-shell', pattern: ENTER, seconds: OPERATOR_SECONDS, type: CLEAR,
                 say: "press Enter here once root's prompt shows on the pairing card's console (the forget asked next " \
                      'ends every bond on the card, including a phone bond)' },
               { name: 'cleared', pattern: ENTER, seconds: OPERATOR_SECONDS,
                 say: 'press Enter here once the forget returned to the prompt' }].map(&:freeze)
      paired = Cells.pairing(ready, peers: peers, rows: rows, bonds: bonds)
      held, forgot = Cells.forget(paired.last, peers: peers, row: rows.last, kept: rows.first,
                                               copier: copier(directory), bonds: bonds)
      [*paired[0...-1], held, forgot,
       { name: 'restarted', pattern: ENTER, seconds: RESTART_SECONDS,
         say: 'restart the Bluetooth domain (reboot the board), then press Enter here once it advertises again',
         verify_seconds: Cells::RECONNECT_SECONDS,
         verify: Cells.reconnect(peers, name: 'reconnect', row: rows.first, bonds: bonds) }.freeze].freeze
    end

    # A checkpoint's step from what its run raised, nil when nothing did: a wait that
    # outlived its deadline (a peer's or the operator's) timed out, any other Error failed.
    def step(point, error)
      detail = error ? LineEscape.escape(error.message) : 'as the design says'
      status = case error
               when nil then 'passed'
               when BtPairPeer::Timeout then 'timed out'
               else 'failed'
               end
      BleBumbleCheck::Step.new(name: point.fetch(:name), status: status, detail: detail)
    end

    # What the operator is asked at point: the checkpoint's own words, or the line to paste.
    def ask(point)
      point.fetch(:say) do
        paste = PASTE.fetch(point.fetch(:pattern)) { raise Error, "no operator words for the checkpoint #{point.fetch(:name)}" }
        "paste #{paste} the board printed"
      end
    end

    # Runs points with the operator (Operator), each to its step; stops at the first that
    # does not pass, and after the last shows and adds the bond's name row's unsupported half.
    def run(points, operator:)
      points.each_with_object([]) do |point, steps|
        steps << checkpoint(point, operator)
        operator.show(steps.last)
        return steps unless steps.last.status == 'passed'
      end.push(BOND_NAME).tap { operator.show(BOND_NAME) }
    end

    def checkpoint(point, operator)
      operator.tell("#{point.fetch(:name)}: #{ask(point)}")
      line = operator.await(point.fetch(:pattern), seconds: point.fetch(:seconds))
      point[:verify]&.call(line)
      operator.tell("type at the board's console: #{point.fetch(:type).delete_suffix("\r")}") if point.key?(:type)
      step(point, nil)
    rescue Error => e
      step(point, e)
    end

    # The operator: lines from input, each a pasted board line or an Enter, bounded as a
    # peer's are; what the run asks and each step, escaped, on output.
    class Operator
      def initialize(input:, output:)
        @reader = BtPairPeer::Reader.new(input)
        @output = output
      end

      def tell(text) = @output.puts(LineEscape.escape(text))

      def show(step) = tell("#{step.status}: #{step.name}: #{step.detail}")

      # The first line that matches pattern within seconds; any other is passed over.
      def await(pattern, seconds:)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        loop do
          line = @reader.line(deadline: deadline)
          raise Error, 'the operator closed the input' unless line
          return line if pattern.match?(line.b)

          tell('not the line asked for; passed over')
        end
      end
    end
  end
end
