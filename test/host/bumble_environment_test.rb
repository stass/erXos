# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require_relative '../../tools/lib/erx/runner'
require_relative '../../tools/lib/erx/dependencies'
require_relative '../../tools/lib/erx/bumble'

# The Bumble environment (tools/lib/erx/bumble.rb) carries what Bumble's USB
# transport imports, so tools/ble_bumble_check.rb can open a dongle named
# usb:VID:PID itself. Bumble's load_libusb loads the libusb that libusb-package
# bundles, and falls back to a system libusb, silently, when libusb-package or
# its importlib_resources cannot be imported. The test builds the environment
# offline from the fetched wheels and opens no device.
class BumbleEnvironmentTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  DEADLINE = '120'
  PACKAGE_ID = 'bumble-libusb-package'
  # Imports Bumble's USB transport and loads the libusb it prefers, as the transport
  # does before it creates a context, and prints that library's version.
  PROGRAM = <<~PYTHON
    import usb1
    from bumble.transport import usb
    usb.load_libusb()
    version = usb1.getVersion()
    print("%d.%d.%d" % (version.major, version.minor, version.micro))
  PYTHON

  # The version of libusb the pinned libusb-package wheel bundles is the first three
  # numbers of its own (libusb-package 1.0.26.4 bundles libusb 1.0.26). A system libusb,
  # which the transport loads when it cannot import libusb-package, reports another.
  def test_bumbles_usb_transport_loads_the_bundled_libusb
    pin = Erx::Dependencies.new(root: ROOT, runner: nil).sources.find { |source| source.fetch('id') == PACKAGE_ID }
    skip "#{PACKAGE_ID} is pinned for another host" unless pin

    runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
    Erx::Bumble.use(root: ROOT, runner: runner) do |environment|
      output, errors, status = Open3.capture3('gtimeout', '-k', '10', DEADLINE, *environment.argv('-c', PROGRAM),
                                              stdin_data: '')
      assert status.success?, errors
      assert_equal [pin.fetch('version').split('.').first(3).join('.')], output.lines(chomp: true)
    end
  end
end
