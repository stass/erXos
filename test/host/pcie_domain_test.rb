# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'socket'
require 'tmpdir'
require_relative '../../tools/lib/erx/pcie_domain'
require_relative '../../tools/lib/erx/manifest'
require_relative '../fixtures/manifest_context'

# The pcie suite's harness (tools/lib/erx/pcie_domain.rb): QEMU's plan with PCIe functions
# and QMP, the QMP reader's query-pci against a scripted peer, and each case's check of the
# guest's answer against QMP's functions.
class PcieDomainTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PLATFORM = Erx::Platform.development(ROOT)
  PCIE = Erx::QemuPlan::Pcie
  # QEMU 11.1.3's query-pci of QEMU virt with qemu-xhci at slot 2, once its BAR 0 is
  # decoding at 0x10000000: the host bridge's function, then the xHCI controller's.
  QUERY_PCI = [{ 'bus' => 0, 'devices' => [
    { 'bus' => 0, 'slot' => 0, 'function' => 0, 'irq_pin' => 0, 'qdev_id' => '', 'regions' => [],
      'id' => { 'device' => 8, 'vendor' => 6966, 'subsystem' => 4352, 'subsystem-vendor' => 6900 } },
    { 'bus' => 0, 'slot' => 2, 'function' => 0, 'irq_pin' => 1, 'irq' => 0, 'qdev_id' => '',
      'id' => { 'device' => 13, 'vendor' => 6966, 'subsystem' => 4352, 'subsystem-vendor' => 6900 },
      'regions' => [{ 'bar' => 0, 'type' => 'memory', 'address' => 0x1000_0000, 'size' => 16_384,
                      'prefetch' => false, 'mem_type_64' => true }] }
  ] }].freeze
  WALK = '{pcie_walk,[true],[ok],[{0,0,0,6966,8,ready,[]},{0,2,0,6966,13,ready,[{0,268435456,16384}]}]}'

  def setup
    @directory = Dir.mktmpdir('erx-pcie-')
    File.chmod(0o700, @directory)
    @socket = File.join(@directory, 'q.sock')
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def plan(**options) = Erx::QemuPlan.argv(platform: PLATFORM, accel: 'hvf', image: 'image', serial: 'serial', **options)

  # The plan attaches each function at its slot of the host bridge's bus, with QMP.
  def test_pcie_functions_are_attached_at_their_slots_with_qmp
    argv = plan(pcie: PCIE.new(qmp_socket: @socket, functions: { 2 => 'qemu-xhci' }))
    assert_equal plan, argv - ['-device', 'qemu-xhci,addr=02.0,id=pcie2', '-qmp', "unix:#{@socket},server=on,wait=off"]
    assert_includes argv.each_cons(2).to_a, ['-device', 'qemu-xhci,addr=02.0,id=pcie2']
  end

  def devices(argv) = argv.each_cons(2).select { |flag, _| flag == '-device' }.map(&:last)

  def virtio(**options) = plan(disks: [Erx::QemuPlan::Disk.new(path: '/m')], nic: Erx::QemuPlan::UserNet.new(restricted: true), **options)

  # The image's manifest gives each virtio device its place, and the plan attaches it
  # there (docs/design-virtio-pci.md, "The QEMU suites"): the suite's manifest moves the
  # block and network units to the record's PCI units, so the two are non-transitional
  # virtio-pci functions at those units' slots and neither is on a virtio-mmio transport.
  # Without a manifest, or for a unit it leaves in place, the device is on its
  # virtio-mmio transport; the record's line-pci unit places a console at its slot.
  def test_the_suite_s_manifest_places_block_and_net_at_the_record_s_pci_slots
    argv = virtio(manifest: Erx::PcieDomain.manifest_source(ROOT, platform: PLATFORM))
    assert_equal ['virtio-blk-pci-non-transitional,drive=disk0,addr=03.0', 'virtio-net-pci-non-transitional,netdev=nic_user,addr=04.0'],
                 devices(argv)
    refute(argv.any? { |argument| argument.include?('virtio-mmio') })
    assert_match(/\Avirtio-blk-device,drive=disk0,bus=virtio-mmio-bus\.[0-9]+\z/, devices(virtio).first)
    block_only = Erx::Manifest::Edit.moved_unit(PLATFORM.manifest_source(ROOT), 'block', to: 'block-pci', units: PLATFORM.record.fetch('units'))
    placed = devices(virtio(manifest: block_only))
    assert_equal 'virtio-blk-pci-non-transitional,drive=disk0,addr=03.0', placed.first
    assert_match(/\Avirtio-net-device,netdev=nic_user,bus=virtio-mmio-bus\.[0-9]+\z/, placed[1])
    line_only = Erx::Manifest::Edit.with_unit(PLATFORM.manifest_source(ROOT), 'line', holder: 'system', units: PLATFORM.record.fetch('units'))
    line_only = Erx::Manifest::Edit.moved_unit(line_only, 'line', to: 'line-pci', units: PLATFORM.record.fetch('units'))
    assert_equal ['virtio-serial-pci-non-transitional,id=line_serial,addr=05.0', 'virtconsole,chardev=line,bus=line_serial.0,nr=0'],
                 devices(plan(manifest: line_only, line: Erx::QemuPlan::Line.new))
  end

  # The manifest check accepts the suite's manifest, over the fixture's archive with a
  # planner that places nothing: storage and network, which hold the block and network
  # functions, each hold a pci facet (docs/design-pcie.md, "The manifest").
  def test_the_manifest_check_accepts_the_suite_s_manifest
    codec = Erx::ABI::Codec.new(Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT)))
    source = Erx::PcieDomain.manifest_source(ROOT, platform: PLATFORM)
    context = Erx::Manifest::Context.new(**ManifestContextFixture.manifest_arguments(codec, source).merge(platform: PLATFORM.record))
    assert Erx::Manifest.admit(source: source, codec: codec, context: context, planner: ManifestContextFixture.accepting_planner)
  end

  # A PCI place is the record's slot, which addr= gives as QEMU reads it, hexadecimal
  # slot.function (QEMU 11.1.3 puts addr=10 at slot 16): a slot moved to 16 in the record
  # is addr=10.0. Refused: a function other than 0, a second disk for the one function,
  # and a slot that a PCIe function of the plan also takes.
  def test_a_pci_place_is_the_record_s_slot_in_hex_and_is_taken_once
    manifest = Erx::PcieDomain.manifest_source(ROOT, platform: PLATFORM)
    record = JSON.parse(JSON.generate(PLATFORM.record))
    block = record.fetch('units').find { |unit| unit.fetch('key') == 'block-pci' }.fetch('devices').first
    block['device'] = 16
    placed = Erx::QemuPlan.argv(platform: Erx::Platform.new(name: PLATFORM.name, record: record), accel: 'hvf', image: 'image',
                                serial: 'serial', manifest: manifest, disks: [Erx::QemuPlan::Disk.new(path: '/m')])
    assert_includes placed, 'virtio-blk-pci-non-transitional,drive=disk0,addr=10.0'
    block['function'] = 1
    error = assert_raises(Erx::Error) do
      Erx::QemuPlan.argv(platform: Erx::Platform.new(name: PLATFORM.name, record: record), accel: 'hvf', image: 'image',
                         serial: 'serial', manifest: manifest, disks: [Erx::QemuPlan::Disk.new(path: '/m')])
    end
    assert_match(/block-pci unit's device is not function 0 of a slot of bus 0/, error.message)
    error = assert_raises(Erx::Error) do
      virtio(manifest: manifest, disks: [Erx::QemuPlan::Disk.new(path: '/m'), Erx::QemuPlan::Disk.new(path: '/n')])
    end
    assert_match(/one disk on PCI/, error.message)
    error = assert_raises(Erx::Error) { virtio(manifest: manifest, pcie: PCIE.new(qmp_socket: @socket, functions: { 3 => 'qemu-xhci' })) }
    assert_match(/share slot 3 /, error.message)
  end

  def test_a_slot_or_device_outside_the_allowed_and_a_display_on_another_socket_are_refused
    [{ 0 => 'qemu-xhci' }, { 32 => 'qemu-xhci' }, { 2 => 'qemu-xhci,romfile=/etc/passwd' }, {}].each do |functions|
      assert_raises(Erx::Error) { PCIE.new(qmp_socket: @socket, functions: functions) }
    end
    assert_raises(Erx::Error) { PCIE.new(qmp_socket: "#{@socket},x", functions: { 2 => 'qemu-xhci' }) }
    pcie = PCIE.new(qmp_socket: @socket, functions: { 2 => 'qemu-xhci' })
    error = assert_raises(Erx::Error) { plan(pcie: pcie, display: Erx::QemuPlan::Display.new(qmp_socket: "#{@socket}2")) }
    assert_match(/one QMP socket/, error.message)
    assert_raises(Erx::Error) { plan(pcie: pcie, display: Erx::QemuPlan::Display.window) }
    error = assert_raises(Erx::Error) { plan(pcie: pcie, display: @socket) }
    assert_match(/QemuPlan::Display/, error.message)
  end

  # A display beside the functions, as the kiosk's USB keyboard cell boots, shares their
  # one QMP socket: QEMU is given it once.
  def test_a_display_beside_the_functions_shares_their_qmp_socket
    pcie = PCIE.new(qmp_socket: @socket, functions: { 2 => 'qemu-xhci' }, usb: ['usb-kbd'])
    argv = plan(pcie: pcie, display: Erx::QemuPlan::Display.new(qmp_socket: @socket))
    assert_equal 1, argv.count('-qmp')
    assert_includes argv.each_cons(2).to_a, ['-device', 'qemu-xhci,addr=02.0,id=pcie2']
    assert(argv.any? { |word| word.start_with?('virtio-gpu-device,') })
  end

  # A scripted QMP peer that greets, takes the capabilities command, and answers the next
  # command with answer.
  def serve(answer)
    server = UNIXServer.new(@socket)
    thread = Thread.new do
      connection = server.accept
      connection.write(%({"QMP": {"version": {}, "capabilities": []}}\n))
      request = JSON.parse(connection.gets)
      connection.write(%({"return": {}, "id": #{request['id']}}\n))
      request = JSON.parse(connection.gets)
      connection.write(%({"return": #{JSON.generate(answer)}, "id": #{request['id']}}\n))
      connection.close
    end
    yield Erx::Qmp.connect(@socket, timeout: 2)
  ensure
    thread&.join(5)
    server&.close
    File.unlink(@socket) if File.socket?(@socket)
  end

  def test_query_pci_reads_each_function_and_an_unmapped_region_as_no_address
    unmapped = JSON.parse(JSON.generate(QUERY_PCI))
    unmapped[0]['devices'][1]['regions'][0]['address'] = -1
    functions = serve(unmapped) { |client| client.pci_functions }
    assert_equal [[0, 0, 0, 6966, 8], [0, 2, 0, 6966, 13]], functions.map { |f| [f.bus, f.slot, f.function, f.vendor, f.device] }
    assert_equal [Erx::Qmp::PciRegion.new(bar: 0, type: :memory, address: nil, size: 16_384)], functions[1].regions
  end

  def test_a_malformed_query_pci_answer_is_a_protocol_error
    bad_device = JSON.parse(JSON.generate(QUERY_PCI)).tap { |answer| answer[0]['devices'][1]['slot'] = 32 }
    bad_region = JSON.parse(JSON.generate(QUERY_PCI)).tap { |answer| answer[0]['devices'][1]['regions'][0]['type'] = 'rom' }
    [{ 'not' => 'a list' }, [{ 'bus' => 0 }], bad_device, bad_region].each do |answer|
      assert_raises(Erx::Qmp::ProtocolError) { serve(answer) { |client| client.pci_functions } }
    end
  end

  def functions = serve(QUERY_PCI) { |client| client.pci_functions }

  def test_the_walk_case_passes_on_qmp_s_functions_and_fails_on_a_bar_a_page_off
    qmp = functions
    assert_equal WALK, Erx::PcieDomain.walk_answer(qmp)
    Erx::PcieDomain.check_walk("(system@erxos)3> #{WALK}\r\n", functions: qmp)
    off = WALK.sub('268435456', (0x1000_0000 + 4096).to_s)
    error = assert_raises(Erx::Error) { Erx::PcieDomain.check_walk("#{off}\r\n", functions: qmp) }
    assert_match(/QMP's functions give/, error.message)
    assert_raises(Erx::Error) { Erx::PcieDomain.check_walk(WALK.sub('[ok]', '[{error,unavailable}]'), functions: qmp) }
  end

  # virtio-net-pci answers query-pci with its option ROM as region 6, a memory region that
  # is no BAR and that the walk never sizes or reports (docs/design-pcie.md, "Sizing").
  def test_qmp_s_functions_and_the_walk_answer_leave_out_the_expansion_rom
    with_rom = JSON.parse(JSON.generate(QUERY_PCI)).tap do |answer|
      answer[0]['devices'] << {
        'bus' => 0, 'slot' => 4, 'function' => 0, 'irq_pin' => 1, 'irq' => 0, 'qdev_id' => '',
        'id' => { 'device' => 4161, 'vendor' => 6900, 'subsystem' => 1, 'subsystem-vendor' => 6900 },
        'regions' => [{ 'bar' => 1, 'type' => 'memory', 'address' => 0x1001_4000, 'size' => 4096 },
                      { 'bar' => 4, 'type' => 'memory', 'address' => 0x1001_0000, 'size' => 16_384 },
                      { 'bar' => 6, 'type' => 'memory', 'address' => -1, 'size' => 262_144 }]
      }
    end
    functions = serve(with_rom) { |client| client.pci_functions }
    assert_equal [1, 4], functions.last.regions.map(&:bar)
    assert_equal '{pcie_walk,[true],[ok],[{0,0,0,6966,8,ready,[]},{0,2,0,6966,13,ready,[{0,268435456,16384}]},' \
                 '{0,4,0,6900,4161,ready,[{1,268517376,4096},{4,268500992,16384}]}]}',
                 Erx::PcieDomain.walk_answer(functions)
  end

  def test_the_hold_case_wants_one_usb_record_of_bar_0_s_size
    qmp = functions
    xhci = Erx::PcieDomain.xhci(PLATFORM)
    Erx::PcieDomain.check_hold('4> {pcie_hold,[{"usb","xhci",16384}]}', functions: qmp, xhci: xhci)
    ['{pcie_hold,[]}', '{pcie_hold,[{"usb","xhci",4096}]}', '{pcie_hold,{error,{erpc,noconnection}}}',
     '{pcie_hold,[{"usb","xhci",16384},{"usb","xhci",16384}]}'].each do |line|
      assert_raises(Erx::Error) { Erx::PcieDomain.check_hold(line, functions: qmp, xhci: xhci) }
    end
  end

  # A record of another route, no record, a message to another address than the frame's
  # doorbell, an id outside the frame, one id for two lines or a driver case that failed each
  # fail the msi case.
  def test_the_msi_case_wants_each_driver_routed_by_msix_to_the_frame_and_its_case_passed
    frame = PLATFORM.record.fetch('msi_frame')
    first = frame.fetch('first')
    doorbell = frame.fetch('base') + 0x40
    answer = ->(net) { "{pcie_msi,[{#{doorbell},#{first}}],#{net}}" }
    passed = ->(_suffix) { true }
    Erx::PcieDomain.check_msi("(system@erxos)6> #{answer.call("[{#{doorbell},#{first + 1}}]")}\r\n", frame: frame,
                                                                                                    passed: passed)
    ['[no_msix]', '[]', "[{#{doorbell},#{first}}]", "[{#{doorbell},#{first + frame.fetch('count')}}]",
     "[{#{frame.fetch('base')},#{first + 1}}]", '{error,{erpc,noconnection}}'].each do |net|
      assert_raises(Erx::Error) { Erx::PcieDomain.check_msi(answer.call(net), frame: frame, passed: passed) }
    end
    error = assert_raises(Erx::Error) do
      Erx::PcieDomain.check_msi(answer.call("[{#{doorbell},#{first + 1}}]"), frame: frame, passed: ->(suffix) { suffix != '-block' })
    end
    assert_match(/the block case failed/, error.message)
  end

  def test_the_memory_note_names_the_pages_at_rest_or_what_came
    assert_equal "the PCIe domain's memory at rest: 4608 pool pages, 18.0 MiB",
                 Erx::PcieDomain.memory_note('5> {pcie_memory,{ended,20000,15392}}')
    assert_match(/not measured/, Erx::PcieDomain.memory_note('{pcie_memory,{timeout,20000,19000}}'))
  end
end
