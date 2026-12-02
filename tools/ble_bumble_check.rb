#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Runs the Bumble side of the Bluetooth board checklist (docs/design-bluetooth.md,
# "On the board") against a board that advertises under --name: the peer,
# test/bt/board_peer.py in the tree's Bumble environment (Erx::Bumble), scans,
# connects, exchanges the MTU, discovers the table, reads, writes and subscribes
# to what each characteristic offers (a read above the level open, which abi/gatt
# declares, answers Insufficient Authentication on a link with no key), sends a Pairing Request and disconnects,
# over the HCI controller --hci names. Each step prints passed, failed,
# unsupported or timed out, as the peer saw it, never a guess; the table and the
# advertised UUIDs are judged here against abi/gatt (Erx::BleBumbleCheck). Logs
# go in --logs: the peer's results (results.jsonl), its log with Bumble's, and
# the HCI trace (hci.btsnoop, btsnoop format). Exits 0 when no step failed or
# timed out.
#
#   ruby tools/ble_bumble_check.rb --name erxos --hci tcp-client:127.0.0.1:9001 --logs DIR
#
# On macOS on Apple Silicon the tree's Bumble environment carries Bumble's USB
# transport (libusb1 and the libusb of libusb-package), so a USB controller such
# as an nRF52840 Dongle running Zephyr's hci_usb is named directly:
#
#   ruby tools/ble_bumble_check.rb --name erxos --hci usb:2FE3:000B --logs DIR
#
# Another host's environment has libusb1 only, which finds the system's libusb.
#
# --serves names the services the board serves, the names its manifest's ble rows
# give (the build's -erx_bt services; docs/design-bluetooth.md, "The Bluetooth
# domain"), which the expected table holds after GAP's and GATT's own. A board
# serves only the declarations its grants name, so the check has no default.
#
# --pair runs the pairing card's rows instead (Erx::BleBumblePair): test/bt/peer/pair_peer.py
# pairs inside the `btpair` windows the operator types at the board's console, as the run
# asks, reads bondcheck's values, forgets a bond and reconnects after a restart. The
# operator answers on standard input, pasting each line the board printed that the run
# asks for, or pressing Enter. --hci is then the USB controller, usb:VID:PID, and each
# peer's log, events and key store go in --logs.
#
#   ruby tools/ble_bumble_check.rb --pair --name erxos --hci usb:2FE3:000B --logs DIR

require 'fileutils'
require 'json'
require 'optparse'
require_relative 'lib/erx/runner'
require_relative 'lib/erx/abi'
require_relative 'lib/erx/bounded_file'
require_relative 'lib/erx/bumble'
require_relative 'lib/erx/gatt_decl'
require_relative 'lib/erx/ble_bumble_check'
require_relative 'lib/erx/ble_bumble_pair'
require_relative 'lib/erx/bt_pair_peer'

ROOT = File.expand_path('..', __dir__)
PEER = File.join(ROOT, 'test/bt/board_peer.py')
USAGE = 'usage: ruby tools/ble_bumble_check.rb --name NAME --hci TRANSPORT --logs DIR ' \
        '--serves SERVICE,... [--deadline SECONDS]' \
        "\n       ruby tools/ble_bumble_check.rb --pair --name NAME --hci usb:VID:PID --logs DIR"
# The peer's waits for a table like the declared one (a scan, a connection, a
# pairing's 30 s timer and a few 10 s requests at most); a larger table may need
# more, and a peer killed at its deadline reports failed.
DEFAULT_DEADLINE = 240
MAX_RESULT_BYTES = 1 << 20

options = { deadline: DEFAULT_DEADLINE }
OptionParser.new do |parser|
  parser.banner = USAGE
  parser.on('--name NAME') { |value| options[:name] = value }
  parser.on('--hci TRANSPORT') { |value| options[:hci] = value }
  parser.on('--logs DIR') { |value| options[:logs] = File.expand_path(value) }
  parser.on('--serves LIST', Array) { |value| options[:serves] = value }
  parser.on('--deadline SECONDS', Integer) { |value| options[:deadline] = value }
  parser.on('--pair') { options[:pair] = true }
end.parse!

# Bumble formats the trace's path with str.format, so --logs takes no brace.
unless [options[:name], options[:hci]].all? { |value| value&.match?(/\A[[:print:]]{1,64}\z/) && value.ascii_only? } &&
       (options[:pair] ? options[:hci].match?(/\Ausb:\h{4}:\h{4}\z/) && !options[:serves] : options[:serves]) &&
       options[:logs] && !options[:logs].match?(/[{}]/) && ARGV.empty?
  warn(USAGE)
  exit 2
end

def show(step)
  puts(Erx::Terminal.escape("#{step.status}: #{step.name}: #{step.detail}"))
end

# The peer's run, its results in results, as the Runner's state of it. levels is each
# readable characteristic's declared level, which the peer's reads expect.
def run_peer(options, results, levels)
  runner = Erx::Runner.new(owner_root: File.dirname(options[:logs]), log_dir: options[:logs])
  trace = "btsnoop:file:#{File.join(options[:logs], 'hci.btsnoop')}"
  Erx::Bumble.use(root: ROOT, runner: Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))) do |environment|
    runner.run(environment.argv(PEER, options[:hci], options[:name], JSON.generate(levels)), name: 'board-peer', deadline: options[:deadline],
                                                                      env: { 'BUMBLE_SNOOPER' => trace }, stdout: results)
    'succeeded'
  rescue Erx::CommandError => error
    error.result.fetch('state')
  end
end

# The pairing card's rows (Erx::BleBumblePair), each peer a pair_peer.py on the USB
# controller under the board's name, its key store emptied first: the run's first step
# clears the board's bonds, so no key a run before kept can match.
def run_pair(options)
  FileUtils.mkdir_p(options[:logs])
  Erx::BleBumblePair::ADDRESSES.each_key { |window| FileUtils.rm_f(File.join(options[:logs], "#{window}.keys.json")) }
  FileUtils.rm_f(File.join(options[:logs], 'copier.keys.json'))
  runner = Erx::Runner.new(owner_root: File.dirname(options[:logs]), log_dir: options[:logs])
  Erx::Bumble.use(root: ROOT, runner: Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))) do |environment|
    spawner = lambda do |name, mode:, identity:, subscribe:, flags:|
      argv = Erx::BtPairPeer.argv(environment, root: ROOT, transport: options[:hci], name: options[:name], mode: mode,
                                               identity: identity, subscribe: subscribe, flags: flags,
                                               timeout_program: runner.timeout_program)
      Erx::BtPairPeer::Session.spawn(argv, directory: options[:logs], stem: name)
    end
    Erx::BtPairPeer::Peers.serve(spawner) do |peers|
      points = Erx::BleBumblePair.points(peers: peers, directory: options[:logs], bonds: Erx::BtPairPeer::Cells::Bonds.new)
      Erx::BleBumblePair.run(points, operator: Erx::BleBumblePair::Operator.new(input: $stdin, output: $stdout))
    end
  end
end

if options[:pair]
  begin
    steps = run_pair(options)
    puts(Erx::Terminal.escape("logs: #{options[:logs]}"))
    exit Erx::BleBumbleCheck.exit_status(steps)
  rescue Erx::Error => error
    warn(Erx::Terminal.escape(error.message))
    exit 2
  end
end

begin
  schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT))
  services = Erx::BleBumbleCheck.served(Erx::GattDecl.services(root: ROOT, schema: schema), options[:serves])
  FileUtils.mkdir_p(options[:logs])
  results = File.join(options[:logs], 'results.jsonl')
  FileUtils.rm_f(results)
  state = run_peer(options, results, Erx::BleBumbleCheck.read_levels(services))
  report = Erx::BleBumbleCheck.read_report(File.file?(results) ? Erx::BoundedFile.read(results, maximum: MAX_RESULT_BYTES) : '')
  steps = Erx::BleBumbleCheck.steps(report, run_state: state,
                                            expected: Erx::BleBumbleCheck.expected_table(services, schema: schema),
                                            advertise: Erx::BleBumbleCheck.advertised_uuids(services))
  steps.each { |step| show(step) }
  puts(Erx::Terminal.escape("logs: #{options[:logs]}"))
  exit Erx::BleBumbleCheck.exit_status(steps)
rescue Erx::Error => error
  warn(Erx::Terminal.escape(error.message))
  exit 2
end
