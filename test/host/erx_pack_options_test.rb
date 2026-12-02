# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
load File.expand_path('../../tools/erx', __dir__)
require_relative '../../tools/lib/erx/production_image'
require_relative '../../tools/lib/erx/bt_domain'

# The pure half of `tools/erx pack`: its options (Erx::CLI.pack_options). An image's
# packages lie in its medium's system partition, so an --app packs the medium as
# --medium does, and the header probe card takes neither. The medium's kind is stated,
# never inferred: --medium and --app pack a development medium, --published the one the
# website offers.
class ErxPackOptionsTest < Minitest::Test
  KIND = Erx::ProductionImage::MediumKind

  def test_an_app_implies_the_medium
    options = Erx::CLI.pack_options(['--app', 'examples/dashboard'])
    assert_equal KIND.development, options.medium
    assert_equal [File.expand_path('examples/dashboard')], options.sources
  end

  def test_without_an_app_the_medium_is_asked_for
    assert_nil Erx::CLI.pack_options(['--enable', 'clock']).medium
    assert_nil Erx::CLI.pack_options([]).medium
    assert_equal KIND.development, Erx::CLI.pack_options(['--medium']).medium
  end

  # Only --published packs the published medium, and it takes no app, signer or --local
  # of its builder's.
  def test_the_published_medium_is_stated
    assert_equal KIND.published, Erx::CLI.pack_options(['--published']).medium
    assert_equal KIND.published, Erx::CLI.pack_options(['--medium', '--published']).medium
    [%w[--app examples/dashboard], %w[--enable clock], %w[--signer key.pub], %w[--local]].each do |builders|
      error = assert_raises(Erx::Error) { Erx::CLI.pack_options(['--published', *builders]) }
      assert_equal 'pack: --published packs the medium the website offers, which takes no app, signer or --local',
                   error.message
    end
    error = assert_raises(Erx::Error) { Erx::CLI.pack_options(['--probe', 'header', '--published']) }
    assert_equal 'pack: --probe packs a card of its own and takes no --medium or --published', error.message
  end

  def test_the_probe_takes_no_app
    error = assert_raises(Erx::Error) { Erx::CLI.pack_options(['--probe', 'header', '--app', 'examples/dashboard']) }
    assert_equal 'pack: --probe packs a card of its own and takes no app', error.message
  end
end

# The Pi 4's pairing card (--bondcheck; Erx::BtDomain.pairing_card_manifest) is a
# development card, so it implies the medium as an --app does; it is not the medium the
# website offers, and not a probe card.
class ErxPackBondcheckTest < Minitest::Test
  KIND = Erx::ProductionImage::MediumKind

  def test_the_pairing_card_is_a_development_card
    options = Erx::CLI.pack_options(%w[--bondcheck --platform raspi4b])
    assert_equal KIND.development, options.medium
    assert options.bondcheck
    refute Erx::CLI.pack_options(%w[--medium --platform raspi4b]).bondcheck
  end

  def test_the_pairing_card_is_neither_published_nor_a_probe
    [%w[--published], %w[--probe header]].each do |other|
      error = assert_raises(Erx::Error) { Erx::CLI.pack_options(['--bondcheck', *other, '--platform', 'raspi4b']) }
      assert_equal 'pack: --bondcheck packs the pairing card, a development card: no --published or --probe', error.message
    end
  end

  # What --bondcheck packs: the pairing card's manifest, which serves bondcheck, into a
  # directory of its own, never the development card's, which the website's build and a
  # plain netboot take; without it, pack_platform's defaults. Only the Pi 4 has a pairing
  # card, and another board is refused before Fiasco builds.
  def test_the_pairing_card_packs_its_manifest_apart_from_the_card
    pi = Erx::CLI.pack_options(%w[--bondcheck --platform raspi4b]).platform
    assert_equal({}, Erx::CLI.pairing_card(pi, bondcheck: false))
    card = Erx::CLI.pairing_card(pi, bondcheck: true)
    assert_equal 'build/production-image/raspi4b-pairing', card.fetch(:directory)
    refute_equal Erx::ProductionImage.packed_directory(pi), card.fetch(:directory)
    assert_includes card.fetch(:manifest_source), "  parameter services \"nus\"\n  parameter services \"bondcheck\"\n"
    virt = Erx::CLI.pack_options(%w[--bondcheck --platform qemu-virt]).platform
    error = assert_raises(Erx::Error) { Erx::CLI.pairing_card(virt, bondcheck: true) }
    assert_equal "pack: --bondcheck packs the Raspberry Pi 4's pairing card; qemu-virt has none", error.message
  end
end
