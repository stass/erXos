#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Runs the Bumble side of the Bluetooth board checklist (docs/design-bluetooth.md,
# "On the board") against a board that advertises under --name: the peer,
# test/bt/board_peer.py in the tree's Bumble environment (Erx::Bumble), scans,
# connects, exchanges the MTU, discovers the table, reads, writes and subscribes
# to what each characteristic offers, sends a Pairing Request and disconnects,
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
# as an nRF52840 Dongle running Zephyr's hci_usb is named directly (not yet run
# against a dongle):
#
#   ruby tools/ble_bumble_check.rb --name erxos --hci usb:2FE3:000B --logs DIR
#
# Another host's environment has libusb1 only, which finds the system's libusb.
#
# --serves names the services the board serves, the names its manifest's ble rows
# give (the build's -erx_bt services; docs/design-bluetooth.md, "The Bluetooth
# domain"), which the expected table holds after GAP's and GATT's own. A board
# serves only the declarations its grants name, so the check has no default.

require 'fileutils'
require 'optparse'
require_relative 'lib/erx/runner'
require_relative 'lib/erx/abi'
require_relative 'lib/erx/bounded_file'
require_relative 'lib/erx/bumble'
require_relative 'lib/erx/gatt_decl'
require_relative 'lib/erx/ble_bumble_check'

ROOT = File.expand_path('..', __dir__)
PEER = File.join(ROOT, 'test/bt/board_peer.py')
USAGE = 'usage: ruby tools/ble_bumble_check.rb --name NAME --hci TRANSPORT --logs DIR ' \
        '--serves SERVICE,... [--deadline SECONDS]'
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
end.parse!

# Bumble formats the trace's path with str.format, so --logs takes no brace.
unless [options[:name], options[:hci]].all? { |value| value&.match?(/\A[[:print:]]{1,64}\z/) && value.ascii_only? } &&
       options[:serves] && options[:logs] && !options[:logs].match?(/[{}]/) && ARGV.empty?
  warn(USAGE)
  exit 2
end

def show(step)
  puts(Erx::Terminal.escape("#{step.status}: #{step.name}: #{step.detail}"))
end

# The peer's run, its results in results, as the Runner's state of it.
def run_peer(options, results)
  runner = Erx::Runner.new(owner_root: File.dirname(options[:logs]), log_dir: options[:logs])
  trace = "btsnoop:file:#{File.join(options[:logs], 'hci.btsnoop')}"
  Erx::Bumble.use(root: ROOT, runner: Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))) do |environment|
    runner.run(environment.argv(PEER, options[:hci], options[:name]), name: 'board-peer', deadline: options[:deadline],
                                                                      env: { 'BUMBLE_SNOOPER' => trace }, stdout: results)
    'succeeded'
  rescue Erx::CommandError => error
    error.result.fetch('state')
  end
end

begin
  schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT))
  services = Erx::BleBumbleCheck.served(Erx::GattDecl.services(root: ROOT, schema: schema), options[:serves])
  FileUtils.mkdir_p(options[:logs])
  results = File.join(options[:logs], 'results.jsonl')
  FileUtils.rm_f(results)
  state = run_peer(options, results)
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
