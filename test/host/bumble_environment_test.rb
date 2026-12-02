# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require_relative '../../tools/lib/erx/runner'
require_relative '../../tools/lib/erx/bumble'

# The Bumble environment (tools/lib/erx/bumble.rb) carries what Bumble's USB
# transport imports, so tools/ble_bumble_check.rb can open a dongle named
# usb:VID:PID itself: libusb1, libusb-package with the libusb it bundles, and
# the importlib_resources that libusb-package imports. Without any of them
# Bumble's load_libusb falls back to a system libusb, or to none, silently.
# The test builds the environment offline from the fetched wheels and opens no
# device.
class BumbleEnvironmentTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  DEADLINE = '120'
  # What the transport needs, by the deps.lock ids tools/lib/erx/bumble.rb installs.
  USB_IDS = %w[bumble-libusb1 bumble-libusb-package bumble-importlib-resources].freeze
  # Imports Bumble's USB transport and loads the libusb that libusb-package bundles,
  # as the transport does before it creates a context, and prints where it is.
  PROGRAM = <<~PYTHON
    import libusb_package, usb1
    from bumble.transport import usb
    usb.load_libusb()
    print(libusb_package.get_library_path())
    version = usb1.getVersion()
    print("%d.%d.%d" % (version.major, version.minor, version.micro))
  PYTHON

  def test_the_lock_pins_the_transports_packages_by_hash
    pins = JSON.parse(File.read(File.join(ROOT, 'deps.lock'))).fetch('sources').to_h { |source| [source.fetch('id'), source] }
    USB_IDS.each do |id|
      assert_includes Erx::Bumble::WHEEL_IDS, id
      assert_match(/\A[0-9a-f]{64}\z/, pins.fetch(id).fetch('sha256'), id)
    end
  end

  def test_bumbles_usb_transport_loads_the_bundled_libusb
    runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
    Erx::Bumble.use(root: ROOT, runner: runner) do |environment|
      output, errors, status = Open3.capture3('gtimeout', '-k', '10', DEADLINE, *environment.argv('-c', PROGRAM),
                                              stdin_data: '')
      assert status.success?, errors
      library, version = output.lines(chomp: true)
      assert_includes library, File.join(ROOT, 'build/bumble/venv'), 'libusb comes from the environment, not the system'
      assert_match(/\A\d+\.\d+\.\d+\z/, version.to_s)
    end
  end
end
