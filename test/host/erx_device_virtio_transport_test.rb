# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/sanitizer_environment'
require_relative '../fixtures/generated_tree'

# Virtio's negotiation over either transport (docs/design-virtio-pci.md, The transport seam
# in the NIF): an honest device of each transport and each refusal, against a model device,
# clean under the address and undefined sanitizers
# (test/fixtures/erx_device_virtio_transport_harness.c). Each seed removes one rule the core
# exists for and is shown to be caught.
class ErxDeviceVirtioTransportTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  NIFS = File.join(ROOT, 'otp/erts/emulator/nifs/erxos')
  HARNESS = File.join(ROOT, 'test/fixtures/erx_device_virtio_transport_harness.c')
  SOURCES = %w[erx_device_ledger.c erx_device_rules.c erx_device_sequencer.c erx_device_virtio_core.c
               erx_device_virtio_transport.c].map { |source| File.join(NIFS, source) }.freeze
  FLAGS = ['-std=c17', '-D_DARWIN_C_SOURCE', '-Wall', '-Wextra', '-Werror', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  DONE = 'erx_device_virtio_transport done'

  # The vector read-back dropped; the stop before the queues removed; the installs begun after
  # the first queue's checks; the doorbell's product
  # taken in 32 bits, whose wrap puts 0x8000 * 0x20000 at offset 0. Each with the rule of the
  # harness that catches it.
  SEEDS = {
    'VECTOR_UNCHECKED' => 'a vector that did not read back refuses the negotiation',
    'NO_PAUSE' => 'no queue address is written before the pause',
    'INSTALL_EARLY' => 'every queue is checked before any is installed',
    'PRODUCT_32' => 'a doorbell is queue_notify_off times the stride'
  }.freeze

  def test_negotiation
    output, status = run_harness
    assert status.success?, output
    assert_match(/^#{DONE}$/, output)
  end

  SEEDS.each do |seed, caught_by|
    define_method("test_seed_#{seed.downcase}") do
      output, status = run_harness("-DERX_VIRTIO_SEED_#{seed}")
      refute status.success?, "#{seed} went unnoticed:\n#{output}"
      assert_match(/^FAILED .*: #{Regexp.escape(caught_by)}$/, output)
    end
  end

  private

  def run_harness(*defines)
    Dir.mktmpdir('erx-device-virtio-transport-') do |directory|
      binary = File.join(directory, 'harness')
      output, status = Open3.capture2e(COMPILER, *FLAGS, *defines, *Erx::Generated.include_flags(root: ROOT),
                                       '-I', NIFS, '-I', ROOT, '-o', binary, HARNESS, *SOURCES)
      return [output, status] unless status.success?

      Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), binary, stdin_data: '')
    end
  end
end
