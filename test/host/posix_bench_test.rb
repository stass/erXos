# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/posix_bench'

# erXos's posix guest (docs/design-bench.md, "How erXos runs the program"): the image's
# manifest edit and machine, the line root's session types, and the forms and profiles
# the guest boots in. The boot itself is the bench session's.
class PosixBenchTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  MIB = 1 << 20

  def setup
    @platform = Erx::Platform.development(ROOT)
    @source = @platform.manifest_source(ROOT)
  end

  def value(text, record, field) = Erx::Manifest::Edit.value(text, record: record, field: field)

  # Root's session's /tmp cap is 64 MiB, and the memory that backs it grows by twice that at
  # each level that admits it; the QEMU machine gains that RAM. Root's session alone
  # takes it: its template reads its own copies of the session limits, and the session
  # limits every other template reads are unchanged.
  def test_manifest_raises_the_session_tmp_cap_and_the_memory_behind_it
    edited = Erx::PosixBench.manifest(@source)
    assert_equal 'root_session', Erx::Manifest::Edit.referenced(edited, record: 'session system', field: 'limits').name
    assert_equal 'root_session', Erx::Manifest::Edit.referenced(edited, record: 'limits root_session', field: 'runtime_limits').name
    assert_equal 64 * MIB, value(edited, 'runtime_limits root_session', 'tmp')
    assert_equal value(@source, 'runtime_limits session', 'tmp'), value(edited, 'runtime_limits session', 'tmp')
    assert_equal value(@source, 'limits session', 'memory'), value(edited, 'limits session', 'memory')
    assert_equal value(@source, 'limits session', 'memory') + (128 * MIB), value(edited, 'limits root_session', 'memory')
    # root_memory grows by what the session's growth adds to what it holds, so the apps
    # row's remainder stays the board's. Both are taken on the machine the image boots on.
    machine = Erx::PosixBench.machine(@platform)
    left = ->(text) { value(text, 'machine', 'root_memory') - Erx::Manifest::Edit.send(:root_memory, text, platform: machine.record).held }
    assert_equal left.call(@source), left.call(edited)
    # The system principal's ceiling, the system domain's runtime limits, admits that cap.
    assert_equal 64 * MIB, value(edited, 'runtime_limits system', 'tmp')
    assert_equal @platform.memory_mib + 128, machine.memory_mib
  end

# Root's session's node, where the walk types a typed run's Erlang line, has the
# typed set's guests under /test/bench in its code path, as the system domain's start
# words give the system domain's; every other session keeps its arguments.
def test_root_sessions_node_has_the_guests_in_its_code_path
  args = ->(text) { Erx::Manifest::Frontend.read(text).records.fetch("session").find { |r| r.name == "system" }.string("args") }
  assert_equal "#{args.call(@source)} -pa /test/bench", args.call(Erx::PosixBench.manifest(@source))
end

  # A board's RAM is its hardware's: the typed set built for the Raspberry Pi 4 boots on
  # the platform's own RAM, which ends where the firmware's framebuffer window starts, so
  # the session's larger /tmp comes out of the room that RAM has, and the manifest's check
  # that no framebuffer window meets RAM holds.
  def test_a_board_machine_keeps_the_platform_ram
    board = Erx::Platform.load(root: ROOT, name: 'raspi4b')
    machine = Erx::PosixBench.machine(board)
    assert_equal board.memory_mib, machine.memory_mib
    devices = board.record.fetch('units').flat_map { |unit| unit.fetch('devices') }
    framebuffer = devices.find { |device| device.fetch('role') == 'framebuffer' }
    refute_nil framebuffer, 'the raspi4b record has a framebuffer window'
    refute Erx::RamRanges.meets?(machine.ram_ranges, framebuffer.fetch('base'), framebuffer.fetch('base') + framebuffer.fetch('size')),
           'the framebuffer window meets no RAM the machine has'
  end

  # The command names the program, its benchmark and the boot's CPU count, and ends in
  # the carriage return a terminal's Enter sends; the session's shell types it.
  def test_session_shell_types_the_program_with_the_boot_cpu_count
    assert_equal "erx_peer_bench posix 4\r", Erx::PosixBench.command('posix', 4)
    points = Erx::PosixBench.checkpoints([Erx::ProductionImage::Run::RELEASE_SHELL], benchmark: 'posix', cpus: 1, accel: 'hvf')
    shell = points.find { |point| point[:name] == 'release-shell' }
    assert_equal "erx_peer_bench posix 1\r", shell.fetch(:type)
    assert_equal %w[release-shell bench-timing bench-done], points.map { |point| point[:name] }
    assert_match points.last.fetch(:pattern), "erx: bench: done\r\n"
  end

  # The done line is due within the run's deadline under the boot's accelerator and the
  # margin, so a TCG boot is given the longer deadline its program was built with.
  def test_the_done_line_is_due_within_the_accelerators_deadline
    %w[hvf tcg].each do |accel|
      done = Erx::PosixBench.checkpoints([Erx::ProductionImage::Run::RELEASE_SHELL], benchmark: 'posix', cpus: 4, accel: accel).last
      assert_equal Erx::PeerBench.run_deadline(accel, benchmark: 'posix') + Erx::NativeBench::DEADLINE_MARGIN_SECONDS, done.fetch(:seconds)
    end
  end

  # A line the program writes through root's session reaches the serial log ending
  # "\r\r\n"; the reader takes it without either carriage return, as the boot showed.
  def test_reader_drops_every_carriage_return_before_a_newline
    serial = "erx_peer_bench posix 1\r\r\nBENCH {}\r\r\nCLOCK {}\r\nWINDOW {}\n"
    assert_equal ['BENCH {}', 'CLOCK {}', 'WINDOW {}'], Erx::NativeBench.guest_lines(serial)
  end

  def test_flags_build_the_erxos_branch_with_the_peer_flags_and_a_seed
    flags = Erx::PosixBench.flags(accel: 'tcg', benchmark: 'posix', seeded: ['-DERX_PEER_SEED_NO_PROBE'])
    # A copy starts from the release's /bin, where rc finds the program, not Linux's /.
    assert_equal ['-DERX_PEER_ERXOS', '-DERX_PEER_SELF="/bin/erx_peer_bench"'], flags.first(2)
    assert_equal '-DERX_PEER_SEED_NO_PROBE', flags.last
    # The bench's toybox is started from the release's /bin too, where its image puts it.
    assert_equal Erx::PeerBench.flags(accel: 'tcg', benchmark: 'posix', toybox: '/bin/toybox'), flags[2...-1]
    assert_includes flags, '-DERX_PEER_TOYBOX=/bin/toybox'
    refute_includes flags, '-DERX_PEER_TOYBOX=/bench/toybox'
  end

  # The corpus is at /bench in the domain release, as in Linux's initramfs: every tree
  # file and the archive, with the generator's bytes, each a read-only file entry whose
  # receipt names the generator as its source.
  def test_the_corpus_entries_hold_the_tree_and_archive_under_bench
    codec = Erx::ABI::Codec.new(Erx::ABI::Generator.plan(root: ROOT).schema)
    Dir.mktmpdir('posix-corpus-', File.join(ROOT, 'build')) do |directory|
      entries = Erx::PosixBench.corpus_entries(root: ROOT, directory: directory, codec: codec)
      tree = Erx::BenchCorpus.tree
      assert_equal tree.size + 1, entries.size
      assert_equal "domains/erxos/bench/tree/#{tree.first.path}", entries.first.fetch('path')
      assert_equal 'domains/erxos/bench/tree.tar', entries.last.fetch('path')
      assert_equal tree.first.bytes, File.binread(entries.first.fetch('artifact'))
      assert_equal Erx::BenchCorpus.archive(tree), File.binread(entries.last.fetch('artifact'))
      assert(entries.all? { |entry| entry.fetch('kind') == codec.member('entry_kind', 'file') })
      receipt = JSON.parse(File.read(entries.first.fetch('receipt')))
      assert_equal ['tools/lib/erx/bench_corpus.rb'], receipt.fetch('sources').map { |source| source.fetch('path') }
    end
  end

  def test_guest_boots_one_cpu_and_the_boot_count
    guest = Erx::PosixBench::Guest.new(root: ROOT, runner: nil)
    assert_equal %w[erxos posix], [guest.system, guest.boot]
    assert_equal [1, 4], guest.forms(Erx::BenchSuite::BOOTS.fetch('posix').cpus)
    assert_equal [1], guest.forms(1)
    assert_nil guest.refusal
  end

  # Runs the block with PosixBench's functions named in replacements replaced, restoring them after.
  def replacing(**replacements)
    originals = replacements.to_h { |name, _| [name, Erx::PosixBench.method(name)] }
    replacements.each { |name, replacement| Erx::PosixBench.define_singleton_method(name, &replacement) }
    yield
  ensure
    originals.each { |name, original| Erx::PosixBench.define_singleton_method(name, original) }
  end

  # The posix guest boots with every benchmark boot's words, the kernel's trace rings off,
  # after the accelerator's own line, or with the caller's (bench --kernel-words) in their
  # place, and its record keeps the line.
  def test_guest_boots_with_the_rings_off_unless_asked_and_its_record_keeps_the_line
    benchmark = Erx::BenchSuite.benchmark('posix')
    tcg = Erx::ProductionImage::Run::COMMAND_LINES.fetch('tcg')
    Dir.mktmpdir('erx-posix-bench-') do |directory|
      serial = File.join(directory, 'serial.log').tap { |path| File.write(path, '') }
      built = { flags: [], compiler: 'clang', program_sha256: '0' * 64, toybox_sha256: '1' * 64, machine: Struct.new(:memory_mib).new(512) }
      [[[], 'hvf', 'erx.trace=0'], [[], 'tcg', "#{tcg} erx.trace=0"], [['erx.trace=1'], 'hvf', 'erx.trace=1']].each do |words, accel, line|
        lines = []
        boot = lambda do |command_line:, **|
          lines << command_line
          { 'serial_log' => serial, 'image_sha256' => '1' * 64, 'qemu_version' => 'QEMU 0', 'reused_from' => nil }
        end
        guest = Erx::PosixBench::Guest.new(root: ROOT, runner: nil, kernel_words: words)
        booted = replacing(build: ->(**) { built }, boot: boot) { guest.call(benchmark, cells: [], cpus: 1, accel: accel) }
        assert_equal [line], lines
        assert_equal line, booted.environment.fetch('command_line')
      end
    end
  end
end
