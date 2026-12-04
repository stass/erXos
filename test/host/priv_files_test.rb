# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/dependencies'
require_relative '../../tools/lib/erx/license_check'
require_relative '../../tools/lib/erx/manifest'
require_relative '../../tools/lib/erx/platform'
require_relative '../../tools/lib/erx/priv_files'

# A data file of an application's priv/ that a manifest names (PrivFiles): the Pi 4's
# Bluetooth patch, packed only for a domain row whose arguments name it, as the file the
# fetch step verified, with its license's text beside it. These tests build it against a
# stand-in file pinned by a fixture lock, never the real patch, whose fetch accepts its
# license.
class PrivFilesTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PATCH = "\x4c\xfc\x03abc\x4e\xfc\x00".b
  LICENSE_TEXT = "stand-in for the Cypress driver license\n"
  BT_ARGS = %w[-- -root / -eval ok=erx_bt_top:start_stack()].freeze
  # The WiFi domain's files by the key that names each: the source that pins it and its name.
  WIFI_FILES = { 'firmware' => %w[cypress-wifi-cyfmac43455-firmware cyfmac43455-sdio-standard.bin],
                 'nvram' => %w[cypress-wifi-brcmfmac43455-nvram brcmfmac43455-sdio.txt],
                 'clm' => %w[cypress-wifi-cyfmac43455-clm cyfmac43455-sdio.clm_blob] }.freeze
  WIFI_ARGS = ['-erx_wifi', *WIFI_FILES.flat_map { |key, (_, name)| [key, "'#{name}'"] }, '-eval', 'ok'].freeze
  WIFI_NAMED = [Erx::PrivFiles::Named.new(kind: Erx::PrivFiles::WIFI_FIRMWARE, name: 'cyfmac43455-sdio-standard.bin'),
                Erx::PrivFiles::Named.new(kind: Erx::PrivFiles::WIFI_CLM, name: 'cyfmac43455-sdio.clm_blob'),
                Erx::PrivFiles::Named.new(kind: Erx::PrivFiles::WIFI_NVRAM, name: 'brcmfmac43455-sdio.txt')].freeze

  def setup
    @root = File.realpath(Dir.mktmpdir('erx-priv-files-'))
    @cache = File.join(@root, 'cache')
    FileUtils.mkdir_p(@cache)
    @patch = pin('cypress-bt-bcm4345c0', 'BCM4345C0.hcd', PATCH, license: 'LicenseRef-Cypress-driver')
    @license = pin('cypress-bt-license', 'LICENCE.cypress', LICENSE_TEXT, license: 'LicenseRef-Cypress-driver')
    @wifi = WIFI_FILES.map { |key, (id, name)| pin(id, name, "stand-in #{key}\n".b, license: 'LicenseRef-Cypress-driver') }
    File.write(File.join(@root, 'deps.lock'), JSON.generate('version' => 1, 'sources' => [@patch, @license, *@wifi]))
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  # A file source of the fixture lock, its bytes put in the cache as fetch looks for them.
  def pin(id, filename, bytes, license:)
    sha = Digest::SHA256.hexdigest(bytes)
    File.binwrite(File.join(@cache, "#{id}-#{sha}#{File.extname(filename)}"), bytes)
    { 'id' => id, 'kind' => 'file', 'version' => '1', 'url' => "https://example.invalid/#{filename}", 'sha256' => sha,
      'filename' => filename, 'license' => license, 'status' => 'permanent' }
  end

  def dependencies = Erx::Dependencies.new(root: @root, runner: nil)

  def fetched
    dependencies.fetch(cache: @cache)
    dependencies
  end

  def bt_row(*words) = [*words, *BT_ARGS]

  def codec = Erx::ABI::Codec.new(Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT)))

  # A row naming the patch packs the fetched file itself, under the license and status
  # its pin records, with the license's pinned text as its notice.
  def test_a_row_naming_the_patch_places_the_fetched_file_with_its_license
    named = Erx::PrivFiles.named([%w[-- -eval ok], bt_row('-erx_bt', 'patch', "'BCM4345C0.hcd'", 'patch_manufacturer', '15')])
    assert_equal [Erx::PrivFiles::Named.new(kind: Erx::PrivFiles::BT_PATCH, name: 'BCM4345C0.hcd')], named
    placed = Erx::PrivFiles.place(named, dependencies: fetched).fetch(0)
    assert_equal 'erx_bt', placed.application
    assert_equal 'BCM4345C0.hcd', placed.name
    assert_equal File.join(@root, 'build/third_party/cypress-bt-bcm4345c0/BCM4345C0.hcd'), placed.path
    assert_equal PATCH, File.binread(placed.path)
    assert_equal 'LicenseRef-Cypress-driver', placed.license
    assert_equal 'permanent', placed.status
    assert_equal 'cypress-bt-bcm4345c0 BCM4345C0.hcd', placed.label
    assert_equal LICENSE_TEXT, File.read(placed.notice)
  end

# The patch as PrivFiles places it, under its label at its path in the tree, is the
# input LicenseCheck::BT_PATCH admits, in every build kind, so the image build
# (ProductionImage#priv_archive) registers what the table names.
def test_the_placed_patch_is_the_input_the_license_table_admits
  placed = Erx::PrivFiles.place(Erx::PrivFiles.named([bt_row('-erx_bt', 'patch', "'BCM4345C0.hcd'")]),
                                dependencies: fetched).fetch(0)
  Erx::BuildKind::ALL.each do |kind|
    assert Erx::LicenseCheck.exempt?(status: placed.status, label: placed.label, license: placed.license,
                                     path: placed.path.delete_prefix("#{@root}/"), build_kind: kind), kind
  end
end

# A manifest whose rows name no patch, as QEMU virt's, packs none.
  def test_rows_naming_no_patch_place_nothing
    assert_empty Erx::PrivFiles.named([bt_row, bt_row('-erx_bt', 'services', 'nus', '--')])
    assert_empty Erx::PrivFiles.place([], dependencies: dependencies)
  end

  # Seeded fault: erx_bt_patch joins the name onto code:priv_dir(erx_bt), so a name with
  # a directory part, an absolute one above all, would read outside priv; and init reads
  # the value as an Erlang term, so only a quoted atom names the file it packs. Each is
  # refused before anything is resolved.
  def test_a_patch_name_that_is_not_a_quoted_plain_file_name_is_refused
    ["'/etc/passwd'", "'../BCM4345C0.hcd'", "'priv/BCM4345C0.hcd'", "'.'", "'..'", "''", 'BCM4345C0.hcd',
     '"BCM4345C0.hcd"', "'BCM4345C0.hcd", "'a\\'b'"].each do |value|
      error = assert_raises(Erx::Error, value) { Erx::PrivFiles.named([bt_row('-erx_bt', 'patch', value)]) }
      assert_match(/not a quoted plain file name/, error.message, value)
    end
  end

  # A key with no value is refused rather than read as naming nothing.
  def test_a_patch_key_without_a_value_is_refused
    error = assert_raises(Erx::Error) { Erx::PrivFiles.named([bt_row('-erx_bt', 'patch')]) }
    assert_match(/-erx_bt patch has no value/, error.message)
  end

  # A name the lock pins no file for fails the build, so nothing packs a file the fetch
  # step did not verify under that name.
  def test_a_name_the_lock_does_not_pin_is_refused
    named = Erx::PrivFiles.named([bt_row('-erx_bt', 'patch', "'BCM4345C1.hcd'")])
    error = assert_raises(Erx::Error) { Erx::PrivFiles.place(named, dependencies: fetched) }
    assert_match(/names BCM4345C1\.hcd, but deps\.lock pins BCM4345C0\.hcd as cypress-bt-bcm4345c0/, error.message)
  end

  # A lock without the pin, and a pin not yet fetched, each fail with what to do, so a
  # build never falls back to an image without the patch.
  def test_an_unpinned_or_unfetched_patch_is_refused
    named = Erx::PrivFiles.named([bt_row('-erx_bt', 'patch', "'BCM4345C0.hcd'")])
    error = assert_raises(Erx::Error) { Erx::PrivFiles.place(named, dependencies: dependencies) }
    assert_match(/source cypress-bt-bcm4345c0 is not fetched; .*fetch --source cypress-bt-bcm4345c0 --source cypress-bt-license`, which fetches it with/, error.message)
    File.write(File.join(@root, 'deps.lock'), JSON.generate('version' => 1, 'sources' => [@license]))
    assert_raises(Erx::Error) { Erx::PrivFiles.place(named, dependencies: dependencies) }
  end

  # The WiFi domain's row names its three files in one -erx_wifi flag, as init reads
  # several pairs of one application; each is placed from its own pin, under its pin's
  # license, with the one license text as its notice, and is the input LicenseCheck admits.
  def test_the_wifi_row_places_its_three_files_each_admitted_by_the_license_table
    named = Erx::PrivFiles.named([WIFI_ARGS])
    assert_equal WIFI_NAMED, named
    placed = Erx::PrivFiles.place(named, dependencies: fetched)
    assert_equal %w[erx_wifi], placed.map(&:application).uniq
    placed.zip(named).each do |file, name|
      assert_equal File.join(@root, 'build/third_party', name.kind.source, name.name), file.path
      assert_equal "stand-in #{name.kind.key}\n", File.read(file.path)
      assert_equal "#{name.kind.source} #{name.name}", file.label
      assert_equal LICENSE_TEXT, File.read(file.notice)
      Erx::BuildKind::ALL.each do |kind|
        assert Erx::LicenseCheck.exempt?(status: file.status, label: file.label, license: file.license,
                                         path: file.path.delete_prefix("#{@root}/"), build_kind: kind), [name, kind].inspect
      end
    end
  end

  # Seeded fault: the minimal image, a file of the same directory that the pin does not
  # name, is refused rather than packed under the standard image's pin.
  def test_a_wifi_firmware_other_than_the_pinned_one_is_refused
    named = Erx::PrivFiles.named([['-erx_wifi', 'firmware', "'cyfmac43455-sdio-minimal.bin'"]])
    error = assert_raises(Erx::Error) { Erx::PrivFiles.place(named, dependencies: fetched) }
    assert_match(/-erx_wifi firmware names cyfmac43455-sdio-minimal\.bin, but deps\.lock pins cyfmac43455-sdio-standard\.bin/,
                 error.message)
  end

  # The boards' manifests: the Pi 4's Bluetooth row names its patch and manufacturer and
  # its WiFi row the chip's three files, and QEMU virt's names none, so its images and the
  # browser demo carry no Cypress file.
  def test_the_pi_4_manifest_names_the_patch_and_wifi_files_and_qemu_virt_none
    pi = Erx::Platform.load(root: ROOT, name: 'raspi4b').manifest_source(ROOT)
    named = Erx::PrivFiles.named(Erx::Manifest.domain_args(source: pi, codec: codec))
    assert_equal [Erx::PrivFiles::Named.new(kind: Erx::PrivFiles::BT_PATCH, name: 'BCM4345C0.hcd'), *WIFI_NAMED], named
    virt = Erx::Platform.development(ROOT).manifest_source(ROOT)
    assert_empty Erx::PrivFiles.named(Erx::Manifest.domain_args(source: virt, codec: codec))
  end
end
