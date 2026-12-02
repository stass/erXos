# frozen_string_literal: true

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause

require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require_relative '../../tools/lib/erx/ble_bumble_pair'

# The pairing card's rows against the board (Erx::BleBumblePair) with the operator's
# lines scripted and stand-in peers: the checkpoints' order, a whole run, the seeded
# fault of a Just Works bond recorded as authenticated, timeouts, and the board's text
# shown only escaped.
class BleBumblePairTest < Minitest::Test
  Pair = Erx::BleBumblePair
  Peer = Erx::BtPairPeer
  DISPLAY = Pair::ADDRESSES.fetch('display')
  NODISPLAY = Pair::ADDRESSES.fetch('nodisplay')
  ID = '0123456789abcdef0123456789abcdef'
  DIRECTORY = '/run/logs'

  # A stand-in peer: every event it is asked for comes, at the level its identity's bond
  # has (levels, by address) or `none` for a peer that never encrypts.
  class Session
    attr_reader :said

    def initialize(mode:, level:)
      @mode = mode
      @level = level
      @said = []
    end

    def say(word) = @said << word

    def await(kind, seconds:)
      raise ArgumentError, 'no deadline' unless seconds.positive?

      word = { ready: nil, passed: nil, disconnected: '19' }.fetch(kind) { %i[stranger copier].include?(@mode) ? 'none' : @level }
      Peer::Event.new(kind: kind, word: word)
    end

    def finish(seconds:) = say(:end)
  end

  class Peers
    attr_reader :started, :sessions

    def initialize(levels, reconnect: {})
      @levels = levels
      @reconnect = reconnect
      @started = []
      @sessions = {}
    end

    def start(name, mode:, identity:, subscribe: false, flags: [])
      raise ArgumentError, 'the board runs no subscription or flag' if subscribe || flags.any?

      @started << [name, mode, identity.address]
      @sessions[name] = Session.new(mode: mode, level: (mode == :reconnect && @reconnect[identity.address]) ||
                                                       @levels.fetch(identity.address))
    end

    def fetch(name) = @sessions.fetch(name)
  end

  LEVELS = { DISPLAY => 'authenticated', NODISPLAY => 'unauthenticated' }.freeze

  def board_lines(nodisplay_level: 'unauthenticated')
    ["\n", "\n", "waiting\n", "passkey 004246 #{DISPLAY}\n", "bonded #{ID} #{DISPLAY} random authenticated\n",
     "waiting\n", "bonded #{ID.reverse} #{NODISPLAY} random #{nodisplay_level}\n",
     "forgot #{ID} #{DISPLAY} random authenticated\n", "\n"]
  end

  # Runs the points with lines as the operator's input, closed after them.
  def run_with(lines, peers:)
    output = StringIO.new
    steps = IO.pipe do |input, writer|
      writer.write(lines.join)
      writer.close
      points = Pair.points(peers: peers, directory: DIRECTORY, bonds: Peer::Cells::Bonds.new)
      Pair.run(points, operator: Pair::Operator.new(input: input, output: output))
    end
    [steps, output.string]
  end

  def test_the_checkpoints_follow_the_checklist
    points = Pair.points(peers: Peers.new(LEVELS), directory: DIRECTORY, bonds: Peer::Cells::Bonds.new)
    assert_equal %w[root-shell cleared display-waiting display-passkey display-bonded nodisplay-waiting
                    nodisplay-bonded forgot restarted], points.map { |point| point.fetch(:name) }
    typed = points.select { |point| point.key?(:type) }.to_h { |point| [point.fetch(:name), point.fetch(:type)] }
    rows = Pair.rows(DIRECTORY)
    assert_equal({ 'root-shell' => 'echo forget all > /svc/bluetooth/ctl', 'cleared' => "btpair display\r",
                   'display-bonded' => "btpair nodisplay\r", 'nodisplay-bonded' => Peer::Cells.forget_line(rows.last) },
                 typed)
    assert_equal %w[/run/logs/display.keys.json /run/logs/nodisplay.keys.json], rows.map { |row| row.identity.keystore }
  end

  def test_a_run_with_the_board_s_lines_passes_every_row
    peers = Peers.new(LEVELS)
    steps, shown = run_with(board_lines, peers: peers)
    assert_equal [*Array.new(9, 'passed'), 'unsupported'], steps.map(&:status), shown
    assert_equal [['display', :keyboard, DISPLAY], ['nodisplay', :none, NODISPLAY], ['forgotten', :reconnect, NODISPLAY],
                  ['stranger', :stranger, NODISPLAY], ['copier', :copier, DISPLAY], ['reconnect', :reconnect, DISPLAY]],
                 peers.started
    assert_equal [:pair, [:passkey, '004246'], :read, :end], peers.fetch('display').said
    assert_includes shown, "type at the board's console: btpair display\n"
    assert_equal 0, Erx::BleBumbleCheck.exit_status(steps)
  end

  # The bond's name row counts toward the exit status, so the run shows it like every other row.
  def test_the_bond_s_name_row_is_shown_with_the_others
    steps, shown = run_with(board_lines, peers: Peers.new(LEVELS))
    row = steps.last
    assert_equal Pair::BOND_NAME, row
    assert_equal 1, shown.lines.count { |line| line == "#{row.status}: #{row.name}: #{row.detail}\n" }, shown
  end

  # The seeded fault of the nodisplay row: the Just Works key recorded as authenticated.
  def test_a_just_works_bond_at_authenticated_fails_its_window_and_stops_the_run
    steps, = run_with(board_lines(nodisplay_level: 'authenticated'), peers: Peers.new(LEVELS))
    assert_equal ['nodisplay-bonded', 'failed'], [steps.last.name, steps.last.status]
    assert_match(/bonded at authenticated, not unauthenticated/, steps.last.detail)
    assert_equal 1, Erx::BleBumbleCheck.exit_status(steps)
  end

  # The seeded fault of the reconnection row: the board's LTK reply sends another bond's
  # key, so the display peer's link encrypts at the nodisplay bond's level.
  def test_a_reconnection_under_another_bond_s_key_fails
    steps, = run_with(board_lines, peers: Peers.new(LEVELS, reconnect: { DISPLAY => 'unauthenticated' }))
    assert_equal ['restarted', 'failed'], [steps.last.name, steps.last.status]
    assert_match(/encrypted at unauthenticated, not authenticated/, steps.last.detail)
  end

  # A wait that outlives its deadline is timed out, the peer's or the operator's; the
  # board's escape sequences are passed over and never shown raw.
  def test_waits_time_out_and_the_board_s_text_is_shown_escaped
    assert_equal 'timed out', Pair.step({ name: 'x' }, Peer::Timeout.new('the peer said nothing')).status
    assert_equal 'failed', Pair.step({ name: 'x' }, Erx::Error.new('bad')).status
    output = StringIO.new
    IO.pipe do |input, writer|
      writer.write("\e]0;owned\a\n")
      steps = Pair.run([{ name: 'slow', pattern: Pair::ENTER, seconds: 0.3, say: 'press Enter' }],
                       operator: Pair::Operator.new(input: input, output: output))
      assert_equal [['slow', 'timed out']], steps.map { |step| [step.name, step.status] }
    end
    refute_includes output.string, "\e"
    assert_includes output.string, 'passed over'
    # A window line the board ended with reaches the step's detail, escaped.
    output = StringIO.new
    IO.pipe do |input, writer|
      writer.write("failed \e]0;owned\a\n")
      point = Pair.points(peers: Peers.new(LEVELS), directory: DIRECTORY, bonds: Peer::Cells::Bonds.new)[2]
      steps = Pair.run([point], operator: Pair::Operator.new(input: input, output: output))
      assert_equal 'failed', steps.last.status
      refute_includes steps.last.detail, "\e"
    end
    refute_includes output.string, "\e"
  end

  def test_the_board_s_peer_takes_the_usb_controller_and_the_board_s_name
    identity = Pair.rows(DIRECTORY).first.identity
    environment = Struct.new(:python) { def argv(*words) = ['python', *words] }.new('python')
    argv = Peer.argv(environment, root: '/tree', transport: 'usb:2FE3:000B', name: 'erxos', mode: :keyboard,
                                  identity: identity, subscribe: false, timeout_program: 'gtimeout')
    assert_equal ['--name=erxos', 'usb:2FE3:000B'], argv.last(2)
    assert_includes argv, '--io'
  end
end
