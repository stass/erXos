# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/platform'
require_relative '../../tools/lib/erx/production_image'
require_relative '../../tools/lib/erx/qemu'

# The platform record as every tool that builds or boots an image takes it (Erx::Platform):
# its RAM numbers, the refusal of a record that lacks one, and what is derived from them.
class PlatformTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  VIRT = Erx::Platform.development(ROOT)
  # A tree with QEMU virt's memory node, as dtc prints it.
  MEMORY_TREE = <<~DTS
    /dts-v1/;

    / {
    \tmemory@40000000 {
    \t\treg = <0x00 0x40000000 0x00 0x10000000>;
    \t\tdevice_type = "memory";
    \t};
    };
  DTS

  def record(**changes) = VIRT.record.merge(changes.transform_keys(&:to_s))

  def test_the_development_record_states_virts_ram
    assert_equal 'qemu-virt', VIRT.name
    assert_equal 0x4000_0000, VIRT.ram_first
    assert_equal [1024, 62 << 20], [VIRT.memory_mib, VIRT.record.fetch('fiasco_reserve')]
    assert_equal 'config/manifest/qemu-virt-development.txt', VIRT.manifest_path
    assert File.file?(File.join(ROOT, VIRT.manifest_path))
    assert_equal %w[web display usb pcie media], VIRT.record.fetch('site_leaves_out')
  end

  # Each board's development manifest is the common part followed by the board's own; the
  # board's part is no manifest alone, and the reader takes the two together (it refuses
  # a record written in both, so no board repeats a common record).
  def test_a_boards_manifest_is_the_common_part_then_its_own
    common = File.binread(File.join(ROOT, Erx::Platform::COMMON_MANIFEST_PATH))
    %w[qemu-virt raspi4b].each do |board|
      platform = Erx::Platform.load(root: ROOT, name: board)
      part = File.binread(File.join(ROOT, platform.manifest_path))
      assert_equal common + part, platform.manifest_source(ROOT), board
      assert_raises(Erx::Error, board) { Erx::Manifest::Frontend.read(part) }
      assert_equal board, Erx::Manifest::Frontend.read(platform.manifest_source(ROOT)).machine.properties.fetch('platform').first.value
    end
  end

  # The site manifest is the development manifest without its apps row and with the
  # domains site_leaves_out names taken out, in order, and keep keeps one of them in; it
  # keeps nothing the site does not leave out.
  def test_the_site_manifest_is_made_from_the_development_manifest
    assert_match(/^apps$/, VIRT.manifest_source(ROOT))
    development = Erx::Manifest::Edit.without_apps(VIRT.manifest_source(ROOT))
    without = ->(source, domain) { Erx::Manifest::Edit.without_domain(source, domain, units: VIRT.board.units) }
    assert_equal %w[web display usb pcie media].reduce(development, &without), VIRT.site_manifest_source(ROOT)
    assert_equal %w[web usb pcie media].reduce(development, &without), VIRT.site_manifest_source(ROOT, keep: %w[display])
    assert_raises(Erx::Error) { VIRT.site_manifest_source(ROOT, keep: %w[storage]) }
    site = VIRT.site_manifest_source(ROOT)
    ['domain storage', 'domain network', 'unit block', 'unit net', 'facet data', 'facet net'].each do |header|
      assert_match(/^#{header}$/, site, 'the site keeps every record of the domains it does not leave out')
    end
  end

  # Only a board the website boots has a site manifest; another board's is refused by
  # name, never replaced with its development manifest; a site_leaves_out that is not a
  # list of domain names is refused when the record is loaded.
# A bench set's arm_freq is the sustained level of the CPU clock the firmware's arm clock
# sets (docs/design-frequency.md, "CPU clocks and levels"): 1500 MHz on the Pi 4, and the
# lower level on a record whose sustained level is the lower one, so the clock is never
# taken from the highest level; virt has none.
def test_a_bench_clock_is_the_arm_clock_s_sustained_level
  pi = Erx::Platform.load(root: ROOT, name: 'raspi4b')
  assert_equal 1_500_000_000, pi.arm_clock_hz
  lower = pi.record.merge('cpu_clocks' => pi.record.fetch('cpu_clocks').map { |clock| clock.merge('sustained' => 600) })
  assert_equal 600_000_000, Erx::Platform.new(name: 'raspi4b', record: lower).arm_clock_hz
  assert_nil VIRT.arm_clock_hz
end

  def test_a_board_without_a_site_manifest_is_refused_on_use
    without = Erx::Platform.new(name: 'qemu-virt', record: VIRT.record.reject { |key, _value| key == 'site_leaves_out' })
    error = assert_raises(Erx::Error) { without.site_manifest_source(ROOT) }
    assert_equal "the qemu-virt board's record config/platforms/qemu-virt.json has no site_leaves_out, " \
                 'so no website image or medium boot', error.message
    [nil, 'web', ['Web'], [1], [], %w[web web]].each do |leaves_out|
      assert_raises(Erx::Error, leaves_out.inspect) { Erx::Platform.new(name: 'qemu-virt', record: record(site_leaves_out: leaves_out)) }
    end
  end

  def test_a_record_without_a_ram_number_is_refused_by_name
    %w[ram fiasco_reserve].each do |field|
      without = VIRT.record.reject { |key, _value| key == field }
      error = assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: without) }
      assert_match(/\Aconfig\/platforms\/qemu-virt.json: no #{field}\b/, error.message)
    end
  end

  # Fiasco keeps 6% of RAM, at most 3328 MiB, rounded up to its 2 MiB superpage: on
  # virt's 768 MiB 46.08 MiB rounds up to 48, on its record's 1024 MiB 61.44 to 62, on 948 MiB, the first of the 4 GB Pi 4's ranges, 56.88 to 58,
  # on 2 GiB 122.88 to 124, and past about 55 GiB the cap holds.
  def test_fiasco_keeps_six_per_cent_of_ram_on_superpages
    { 112 => 8, 256 => 16, 512 => 32, 640 => 40, 704 => 44, 768 => 48, 896 => 54, 948 => 58, 1024 => 62, 2048 => 124, 65_536 => 3328 }.each do |ram_mib, reserve_mib|
      assert_equal reserve_mib << 20, Erx::Platform.fiasco_reserve(ram_mib << 20), "#{ram_mib} MiB"
    end
  end

  # A record whose fiasco_reserve is not Fiasco's rule on its RAM is refused, by name.
  def test_a_reserve_other_than_fiascos_rule_is_refused
    [60, 64].each do |mib|
      error = assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: record(fiasco_reserve: mib << 20)) }
      assert_equal "config/platforms/qemu-virt.json: fiasco_reserve must be Fiasco's kernel memory on its RAM, 62 MiB",
                   error.message
    end
  end

  # The record's RAM is the ranges the firmware's memory node lists: QEMU virt's one, the
  # 4 GB Pi 4's two, below the VideoCore's memory and below the peripherals. RAM's first
  # address and size follow from them, and Fiasco's reserve from the size.
  def test_ram_is_the_records_ranges_and_its_first_address_and_size_follow
    assert_equal [[0x4000_0000, 1024 << 20]], VIRT.ram_ranges
    assert_equal [0x4000_0000, 1024 << 20], [VIRT.ram_first, VIRT.ram_bytes]
    pi = Erx::Platform.load(root: ROOT, name: 'raspi4b')
    assert_equal [[0, 0x3b40_0000], [0x4000_0000, 0xbc00_0000]], pi.ram_ranges
    assert_equal [0, 3956 << 20, 238 << 20], [pi.ram_first, pi.ram_bytes, pi.record.fetch('fiasco_reserve')]
    assert_equal [[0, 0x3b40_0000], [0x4000_0000, 0x4000_0000]], pi.ram_ranges_below(2 << 30)
    assert_equal [[0, 0x3b40_0000]], pi.ram_ranges_below(1 << 30)
  end

  # A record that states RAM's first address or size itself is refused: both follow from
  # ram, so a record cannot say them twice and disagree.
  def test_a_record_that_states_a_derived_ram_number_is_refused
    %w[ram_first ram_bytes].each do |key|
      error = assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: record(key => 0x4000_0000)) }
      assert_equal "config/platforms/qemu-virt.json: unknown key #{key.inspect}", error.message
    end
  end

  def test_ram_ranges_that_are_not_whole_mib_sorted_and_apart_are_refused
    [{ ram: [[0x4000_1000, 768 << 20]] }, { ram: [[-(1 << 20), 768 << 20]] }, { ram: [['1073741824', 768 << 20]] },
     { ram: [[0x4000_0000, 0]] }, { ram: [] }, { ram: 'all' }, { ram: [[0x4000_0000]] },
     { ram: [[0x4000_0000, 512 << 20], [0x5000_0000, 256 << 20]] },
     { ram: [[0x8000_0000, 256 << 20], [0x4000_0000, 512 << 20]] },
     { fiasco_reserve: 4096 }].each do |change|
      assert_raises(Erx::Error, change.inspect) { Erx::Platform.new(name: 'qemu-virt', record: record(**change)) }
    end
  end

  # root_withheld is in bytes, not MiB: QEMU virt's is 1.875 MiB. A record without one, or
  # with one that is not a positive number of bytes, is refused.
  def test_root_withheld_is_a_positive_number_of_bytes
    assert_equal 1_966_080, VIRT.root_withheld
    without = VIRT.record.reject { |key, _value| key == 'root_withheld' }
    assert_equal 'config/platforms/qemu-virt.json: no root_withheld',
                 assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: without) }.message
    [0, -4096, '1966080', 1.875].each do |withheld|
      assert_raises(Erx::Error, withheld.inspect) { Erx::Platform.new(name: 'qemu-virt', record: record(root_withheld: withheld)) }
    end
  end

  def test_a_record_of_another_name_or_without_units_is_refused
    assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: record(name: 'raspi4b')) }
    assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: record(units: {})) }
    assert_raises(Erx::Error) { Erx::Platform.load(root: ROOT, name: '../platforms/qemu-virt') }
    Dir.mktmpdir { |root| assert_match(/no platform record/, assert_raises(Erx::Error) { Erx::Platform.load(root: root, name: 'qemu-virt') }.message) }
  end

  # A unit's device that is no record, or whose DMA memory is no whole number of bytes, is
  # refused as the record loads, so no reader of the units (Manifest::Edit's DMA sums
  # among them) meets one.
  def test_a_device_row_that_is_no_record_or_has_no_whole_dma_memory_is_refused
    unit = VIRT.record.fetch('units').first
    ['pci', unit.fetch('devices').first.merge('dma_memory' => -1)].each do |device|
      units = [unit.merge('devices' => [device]), *VIRT.record.fetch('units').drop(1)]
      error = assert_raises(Erx::Error) { Erx::Platform.new(name: 'qemu-virt', record: record(units: units)) }
      assert_match(/invalid checked device row|dma_memory is not a whole number of bytes/, error.message)
    end
  end

  # The root's place counts from the record's ram_first: a board with RAM at 0, as the
  # Raspberry Pi 4's, places the development root 64 MiB from 0.
  def test_the_roots_place_counts_from_the_records_ram
    assert_equal 0x4000_0000 + (64 << 20), Erx::ProductionImage::Machine.development(VIRT).root_address
    low = Erx::Platform.new(name: 'qemu-virt', record: record(ram: [[0, 1024 << 20]]))
    assert_equal 64 << 20, Erx::ProductionImage::Machine.development(low).root_address
    assert_equal Erx::NativeRoot.development_place(low), Erx::ProductionImage::Machine.development(low).root_address
  end

  def test_a_machine_is_on_a_platform
    assert_raises(Erx::Error) { Erx::ProductionImage::Machine.development(VIRT).with(platform: VIRT.record) }
  end

  def test_qemu_takes_the_machine_line_from_the_platform
    assert_equal 'virt-11.1,gic-version=3', Erx::QemuPlan.machine_line(VIRT, accel: 'hvf', deterministic: false)
    assert_equal 'virt-11.1,gic-version=3,msi=gicv2m,dtb-randomness=off',
                 Erx::QemuPlan.machine_line(VIRT, accel: 'tcg', deterministic: true)
    other = Data.define(:name).new(name: 'qemu-virt')
    assert_raises(Erx::Error) { Erx::QemuPlan.machine_line(other, accel: 'tcg', deterministic: false) }
  end

  def test_a_board_qemu_has_no_machine_for_is_refused
    board = Erx::Platform.new(name: 'no-such-board', record: record(name: 'no-such-board'))
    assert_match(/no machine for platform no-such-board/,
                 assert_raises(Erx::Error) { Erx::QemuPlan.machine_line(board, accel: 'tcg', deterministic: false) }.message)
  end

  # The seeded fault the device tree check exists for: a record whose RAM base is not the
  # tree's is refused, as is a tree with no memory node to hold it to.
  def test_a_ram_base_the_tree_does_not_give_is_named
    assert_empty Erx::ProductionImage.device_path_problems(record(units: []), MEMORY_TREE)
    assert_equal ["ram_first 0 differs from the tree's RAM base 0x40000000"],
                 Erx::ProductionImage.device_path_problems(record(ram: [[0, 768 << 20]], units: []), MEMORY_TREE)
    assert_equal ['the device tree has no memory node with a readable reg'],
                 Erx::ProductionImage.device_path_problems(record(units: []), MEMORY_TREE.sub('memory@40000000', 'ram@40000000'))
  end
  # A machine with less RAM than its record's has the ranges cut from the top; one with
  # more grows the last range only where QEMU's -m sets the RAM, so a Pi 4 machine never
  # reaches the peripherals at 0xFC000000.
  def test_a_machine_cuts_its_records_ram_and_grows_it_only_under_dash_m
    pi = Erx::Platform.load(root: ROOT, name: 'raspi4b')
    machine = ->(platform, mib) { Erx::ProductionImage::Machine.development(platform).with(memory_mib: mib) }
    assert_equal [[0, 0x3b40_0000], [0x4000_0000, 52 << 20]], machine.(pi, 1000).ram_ranges
    assert_equal [[0, 512 << 20]], machine.(pi, 512).ram_ranges
    assert_equal pi.ram_ranges, machine.(pi, pi.memory_mib).ram_ranges
    assert_match(/raspi4b's RAM is its record's 3956 MiB, not 4096/,
                 assert_raises(Erx::Error) { machine.(pi, 4096).ram_ranges }.message)
    grown = VIRT.memory_mib + 128
    assert_equal [[0x4000_0000, grown << 20]], machine.(VIRT, grown).ram_ranges
    assert_raises(Erx::Error) { Erx::RamRanges.grown(VIRT.ram_ranges, 512 << 20) }
    assert_raises(Erx::Error) { Erx::RamRanges.cut(VIRT.ram_ranges, 1280 << 20) }
  end

  # The rules check an image against the record's board alone, a 4 GB Pi 4 with Fiasco's
  # reserve on all of its RAM: a root_memory a 1 GB board could not hold passes, and the
  # check and the archive rule refuse one past what the 4 GB board leaves. A smaller board
  # is refused at boot, by the root (root_memory_fits in liberx/backend/fiasco/root.c).
  def test_root_startup_checks_the_records_board_alone
    pi = Erx::Platform.load(root: ROOT, name: 'raspi4b')
    check = ->(mib) { Erx::Manifest::RootStartup.check(loadable: 0, baseline: 0, root_memory: mib << 20, platform: pi.board) }
    check.(3718)
    assert_match(/on 3956.00 MiB of RAM/, assert_raises(Erx::Manifest::Invalid) { check.(3719) }.message)
    archive = ->(mib) do
      Erx::Manifest::RootStartup.check_archive(archive_bytes: 16 << 20, root_memory: mib << 20, dma_memory: 0,
                                               loaded_bytes: 0, **Erx::Manifest::RootStartup.archive_machine(pi.board))
    end
    room = archive.(2048).archive_max_bytes + (2048 << 20) - (16 << 20)
    archive.(room >> 20)
    assert_match(/exceed the/, assert_raises(Erx::Manifest::Invalid) { archive.((room >> 20) + 1) }.message)
  end

  # A QEMU model's RAM is what it has of the record's: the raspi4b model's 2 GiB holds the
  # first range and the first GiB of the second; virt's -m holds all of the record's.
  def test_a_models_memory_is_what_it_has_of_the_records_ram
    assert_equal 948 + 1024, Erx::QemuPlan.memory_of(Erx::Platform.load(root: ROOT, name: 'raspi4b'))
    assert_equal 1024, Erx::QemuPlan.memory_of(VIRT)
  end
end
