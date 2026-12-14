# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_suite'
require_relative '../../tools/lib/erx/build_path'
require_relative '../../tools/lib/erx/linux_erlang_guest'

# Linux's Erlang guest (docs/design-bench.md, "Linux's Erlang guest"): where the oracle's
# install export lands in the initramfs and which members may run, the interpreter its
# programs name, and the host's refusal
# of a boot whose identity line is not stock OTP 29.1.2 in the expected flavour.
class LinuxErlangGuestTest < Minitest::Test
  ERTS = 'install/lib/erlang/erts-17.1.1/bin'
  LOADER = '/lib/ld-linux-aarch64.so.1'

  # A 64-bit little-endian ELF file whose one program header is a PT_INTERP naming name.
  def elf(name, type: 3, offset: 120)
    path = "#{name}\0".b
    header = "\x7fELF\x02\x01".b.ljust(32, "\0") + [64].pack('Q<') + ("\0" * 14) + [56, 1].pack('S<S<') + ("\0" * 6)
    header + [type, 0, offset, 0, 0, path.bytesize, path.bytesize, 1].pack('L<L<Q<Q<Q<Q<Q<Q<') + path
  end

  def export_files(loader: LOADER)
    Erx::OracleExport::INSTALL_PROGRAMS.map { |program| ["#{ERTS}/#{program}", elf(loader)] } +
      ["#{ERTS}/escript", 'install/lib/erlang/lib/kernel-11.0/ebin/kernel.app', "libraries#{LOADER}",
       'libraries/usr/lib/aarch64-linux-gnu/libcrypto.so.3'].map { |path| [path, path.b] }
  end

  def archived(files)
    Erx::LinuxErlangGuest.entries(files: files, init: 'init'.b, beams: { 'erx_bench_hist' => 'beam'.b }).to_h do |entry|
      [entry.path, entry]
    end
  end

  # The tree keeps its installed prefix, each library its loader's path, and only /init,
  # the five programs of the ERTS directory and the interpreter they name may run.
  def test_the_tree_keeps_its_prefix_and_only_init_the_programs_and_their_interpreter_run
    entries = archived(export_files)
    runnable = entries.values.select { |entry| entry.type == :file && entry.mode.anybits?(0o111) }.map(&:path)
    assert_equal ['init', LOADER.delete_prefix('/'),
                  *Erx::OracleExport::INSTALL_PROGRAMS.map { |program| "tmp/erx-oracle/#{ERTS}/#{program}" }].sort,
                 runnable.sort
    assert_equal 'install/lib/erlang/lib/kernel-11.0/ebin/kernel.app'.b,
                 entries.fetch('tmp/erx-oracle/install/lib/erlang/lib/kernel-11.0/ebin/kernel.app').data
    assert entries.key?('lib/ld-linux-aarch64.so.1')
    assert entries.key?('usr/lib/aarch64-linux-gnu/libcrypto.so.3')
    assert_equal "127.0.0.1\tlocalhost\n", entries.fetch('etc/hosts').data
    assert entries.key?('bench/ebin/erx_bench_hist.beam')
    assert_equal :character, entries.fetch('dev/console').type
    assert_equal :character, entries.fetch('dev/null').type
    assert(%w[proc sys tmp usr usr/lib].all? { |path| entries.fetch(path).type == :directory })
    # The archive's own checks hold: each directory precedes what it holds.
    refute_empty Erx::NewcArchive.write(Erx::LinuxErlangGuest.entries(files: export_files, init: 'i'.b, beams: {}))
  end

  # An export member outside the tree and the libraries, or one whose name escapes the
  # root, never reaches the archive.
  def test_an_export_path_outside_its_roots_is_refused
    assert_raises(Erx::Error) { archived([['evidence/result.json', ''.b]]) }
    assert_raises(Erx::Error) { archived([['libraries/../etc/passwd', ''.b]]) }
  end

  # The interpreter the programs name must arrive with them, and a program whose program
  # headers do not name one interpreter inside the file, in its shape, is refused.
  def test_the_programs_interpreter_is_read_from_their_headers_and_must_be_packed
    assert_match(/holds no lib\/ld-musl-aarch64\.so\.1/,
                 assert_raises(Erx::Error) { archived(export_files(loader: '/lib/ld-musl-aarch64.so.1')) }.message)
    guest = Erx::LinuxErlangGuest
    assert_equal LOADER, guest.interpreter(elf(LOADER))
    assert_nil guest.interpreter(elf(LOADER, type: 1))
    two = elf(LOADER).tap { |data| data[56, 2] = [2].pack('S<') }
    [elf(LOADER)[0, 63], 'MZ'.b.ljust(200, "\0"), two, elf(LOADER, offset: 1 << 40), elf('lib/relative'),
     elf("/lib/\e]0;x")].each do |data|
      assert_raises(Erx::Error) { guest.interpreter(data) }
    end
  end

  def test_the_bindir_is_the_exports_one_erts_directory
    inventory = { 'files' => export_files.map { |path, _| { 'path' => path } } }
    assert_equal "/tmp/erx-oracle/#{ERTS}", Erx::LinuxErlangGuest.bindir(inventory)
    inventory['files'] << { 'path' => 'install/lib/erlang/erts-17.2/bin/erlexec' }
    assert_raises(Erx::Error) { Erx::LinuxErlangGuest.bindir(inventory) }
    # A directory whose name is not erts-VERSION never reaches the launcher's build.
    inventory = { 'files' => [{ 'path' => 'install/lib/erlang/erts-1"x/bin/erlexec' }] }
    assert_raises(Erx::Error) { Erx::LinuxErlangGuest.bindir(inventory) }
  end

  def test_only_stock_29_1_2_in_the_expected_flavour_is_accepted
    assert_nil Erx::LinuxErlangGuest.identity_refusal("boot\r\nERX_ORACLE 29.1.2 jit\r\nBENCH x\r\n")
    assert_equal "the guest's OTP is 28.0.1 jit, not 29.1.2 jit",
                 Erx::LinuxErlangGuest.identity_refusal("ERX_ORACLE 28.0.1 jit\n")
    assert_equal "the guest's OTP is 29.1.2 emu, not 29.1.2 jit",
                 Erx::LinuxErlangGuest.identity_refusal("ERX_ORACLE 29.1.2 emu\n")
    assert_equal 'the guest printed 0 ERX_ORACLE lines', Erx::LinuxErlangGuest.identity_refusal("BENCH x\n")
    assert_equal 'the guest printed 2 ERX_ORACLE lines',
                 Erx::LinuxErlangGuest.identity_refusal("ERX_ORACLE 29.1.2 jit\nERX_ORACLE 29.1.2 jit\n")
    # Guest text that is not the line's shape is never repeated.
    assert_equal "the guest's ERX_ORACLE line is malformed",
                 Erx::LinuxErlangGuest.identity_refusal("ERX_ORACLE 29.1.2 jit\e]0;x\a\n")
  end

  # A start boot as systools writes it: release vsn, and one {path, Dirs} instruction.
  def boot(dirs, vsn: '29')
    etf = Erx::Etf
    atom = ->(name) { etf::Atom.new(name: name) }
    tuple = ->(*elements) { etf::Tuple.new(elements: elements) }
    etf.encode(tuple.call(atom.call('script'), tuple.call('Erlang/OTP'.bytes, vsn.bytes),
                          [tuple.call(atom.call('progress'), atom.call('preloaded')),
                           tuple.call(atom.call('path'), dirs.map(&:bytes))]))
  end

  def inventory(paths) = paths.map { |path| { 'path' => path } }

  # Only what the two nodes load is packed: the ERTS directory's five programs, the start
  # boot, its release's OTP_VERSION, the code path the boot sets and the libraries; the
  # other programs, the applications the boot does not name and the sources stay out.
  def test_only_the_boot_its_code_path_and_the_programs_are_packed
    root = 'install/lib/erlang'
    kept = [*Erx::OracleExport::INSTALL_PROGRAMS.map { |program| "#{ERTS}/#{program}" }, "#{root}/bin/no_dot_erlang.boot",
            "#{root}/releases/29/OTP_VERSION", "#{root}/lib/kernel-11.0.4/ebin/kernel.app",
            "#{root}/lib/stdlib-8.1.1/ebin/lists.beam", "libraries#{LOADER}"]
    left = ["#{ERTS}/escript", "#{root}/bin/start.boot", "#{root}/releases/29/start.script",
            "#{root}/lib/kernel-11.0.4/src/code.erl", "#{root}/lib/kernel-11.0.4/include/file.hrl",
            "#{root}/lib/crypto-6.0/ebin/crypto.beam", "#{root}/lib/kernel-11.0.40/ebin/x.beam",
            "#{root}/usr/include/erl_nif.h"]
    start = boot(['$ROOT/lib/kernel-11.0.4/ebin', '$ROOT/lib/stdlib-8.1.1/ebin'])
    packed = Erx::LinuxErlangGuest.packed(inventory(kept + left), boot: start).map { |file| file.fetch('path') }
    assert_equal kept.sort, packed.sort
    compiler = ["#{root}/lib/compiler-9.0.2/ebin/compile.beam", "#{root}/lib/sasl-4.3/ebin/systools.beam"]
    with = Erx::LinuxErlangGuest.packed(inventory(kept + left + compiler + ["#{root}/lib/compiler-9.0.2/src/compile.erl"]),
                                        boot: start, applications: %w[compiler sasl]).map { |file| file.fetch('path') }
    assert_equal (kept + compiler).sort, with.sort
  end

  # A boot the export lacks, or one that names what the tree cannot hold, refuses the build.
  def test_a_boot_that_cannot_be_packed_is_refused
    guest = Erx::LinuxErlangGuest
    files = inventory(['install/lib/erlang/bin/no_dot_erlang.boot', 'install/lib/erlang/releases/29/OTP_VERSION'])
    assert_match(/OTP_VERSION/, assert_raises(Erx::Error) { guest.packed(files, boot: boot([], vsn: '30')) }.message)
    assert_match(/no_dot_erlang\.boot/, assert_raises(Erx::Error) { guest.packed(files.drop(1), boot: boot([])) }.message)
    ['/usr/lib/erlang/ebin', '$ROOT/../x', '$ROOT/lib/./x', "$ROOT/lib/\e]0;x"].each do |dir|
      assert_raises(Erx::Error) { guest.packed(files, boot: boot([dir])) }
    end
    [boot(['$ROOT/lib']).dup.tap { |data| data[1] = "\x00" }, Erx::Etf.encode(Erx::Etf::Atom.new(name: 'script'))].each do |data|
      assert_raises(Erx::Error) { guest.packed(files, boot: data) }
    end
  end

  # The seeded /init gives the echo node another cookie: the fault is caught only when the
  # cross cell failed while the same-node cell was measured.
  def test_the_seeded_boot_is_caught_only_by_a_failed_cross_cell_beside_a_measured_local_one
    cell = Struct.new(:operation, :status)
    caught = lambda do |local, cross|
      Erx::LinuxErlangGuest.seed_caught?([cell.new('local-rtt', local), cell.new('xdomain-pingpong', cross)])
    end
    assert caught.call('measured', 'failed')
    refute caught.call('measured', 'measured')
    refute caught.call('failed', 'failed')
    refute caught.call('measured', 'timed_out')
    refute Erx::LinuxErlangGuest.seed_caught?([cell.new('local-rtt', 'measured')])
  end

  # Without the install export the landing reports its cell not run, naming the command
  # that makes the export, and boots nothing.
  def test_the_landing_without_an_export_is_not_run
    refusing = Struct.new(:refused) do
      def refusal = refused
      def call(*) = raise('booted without an export')
    end.new("linux's Erlang guest needs the oracle's install export: run `x`")
    landing = Erx::LinuxErlangGuest::Landing.new(root: '/nonexistent', runner: nil, guest: refusing)
    assert_equal({ not_run: refusing.refused },
                 landing.call(Erx::BenchSuite.benchmark('xdomain'), boot: Erx::BenchSuite::LINUX_ERLANG,
                                                                    history: '/nonexistent'))
  end

  # The xdomain boot's client measures both nodes, the echo node named on the loopback.
  def test_the_xdomain_boots_argument_names_the_echo_node
    benchmark = Erx::BenchSuite.benchmark('xdomain')
    asked = Erx::LinuxErlangGuest.asked(benchmark, boot: 'xdomain')
    guests = Erx::LinuxErlangGuest.guests(asked, boot: 'xdomain', bindir: '/otp/bin')
    assert_match(/\A\[\{erx_xdomain_bench,.*echo=>\{erx_xdomain_echo,'bench_echo@127\.0\.0\.1'\}/, guests)
    assert_equal 'monotonic', asked.clock
  end

  # The client's term travels in the initramfs, as a file /init reads, so the kernel's line,
  # which the board's firmware or kernel cut short, carries only the nodes' scheduler count.
  def test_the_term_is_a_file_of_the_runs_initramfs_and_not_on_the_line
    assert_equal "#{Erx::LinuxGuest::COMMAND_LINE} -- 4", Erx::LinuxErlangGuest.command_line(cpus: 4)
    assert_includes Erx::LinuxErlangGuest.init_flags(Erx::LinuxErlangGuest::WORKLOADS.fetch('erl'), bindir: '/b', modules: []),
                    %(-DERX_INIT_GUESTS="/#{Erx::LinuxErlangGuest::GUESTS}")
    Dir.mktmpdir('erx-linux-term-') do |directory|
      built = File.join(directory, 'initramfs.cpio')
      File.binwrite(built, Erx::NewcArchive.write([Erx::NewcArchive::Entry.file('init', 'i'.b, mode: 0o755)]))
      term = %([{erx_bench_start,#{'x' * 2000},"a b"}])
      run = Erx::LinuxErlangGuest.run_initramfs(built, guests: term, path: File.join(directory, 'run.cpio'))
      # The build's archive, then one of the term alone, which the kernel unpacks after it.
      appended = Erx::NewcArchive.write([Erx::NewcArchive::Entry.file(Erx::LinuxErlangGuest::GUESTS, term.b, mode: 0o644)])
      assert_equal File.binread(built) + appended, File.binread(run)
      # The record states the archive the run booted and the term it carried.
      subject = Erx::LinuxErlangGuest.run_subject({ 'initramfs_sha256' => 'build' }, initramfs: run, guests: term)
      assert_equal [Digest::SHA256.file(run).hexdigest, File.size(run), term], subject.values_at('initramfs_sha256', 'initramfs_bytes', 'guests')
      # A term longer than /init reads is refused when the archive is made, not after a boot.
      long = 'x' * (Erx::LinuxErlangGuest::TERM_MAX + 1)
      assert_raises(Erx::Error) { Erx::LinuxErlangGuest.run_initramfs(built, guests: long, path: run) }
    end
  end

  # The erl boot's client names erlexec as the stock node's erl and the inputs under bench/erl.
  def test_the_erl_boots_argument_names_erlexec_and_the_inputs
    asked = Erx::LinuxErlangGuest.asked(Erx::BenchSuite.benchmark('erl-start'), boot: 'erl')
    guests = Erx::LinuxErlangGuest.guests(asked, boot: 'erl', bindir: '/otp/bin')
    assert_includes guests, "erl=>atom_to_binary('/otp/bin/erlexec')"
    assert_includes guests, "rel=>atom_to_binary('/bench/erl/erx_bench_start.rel')"
  end

  # Only the xdomain boot carries the echo node's module, so only its /init starts the node.
  def test_only_the_xdomain_boot_starts_the_echo_node
    flags = ->(boot) { Erx::LinuxErlangGuest.init_flags(Erx::LinuxErlangGuest::WORKLOADS.fetch(boot), bindir: '/otp/bin', modules: []) }
    assert_includes flags.call('xdomain'), '-DERX_INIT_ECHO'
    refute_includes flags.call('erl'), '-DERX_INIT_ECHO'
  end

  # The erl boot loads the data disk's modules, each after the ones it depends on, and mounts
  # the disk at /data; the xdomain boot has no disk.
  DEPENDENCIES = <<~DEP
    kernel/fs/f2fs/f2fs.ko: kernel/lib/lz4/lz4hc_compress.ko kernel/lib/lz4/lz4_compress.ko
    kernel/lib/lz4/lz4hc_compress.ko:
    kernel/lib/lz4/lz4_compress.ko:
    kernel/drivers/virtio/virtio_mmio.ko:
    kernel/drivers/block/virtio_blk.ko:
    kernel/fs/ext4/ext4.ko: kernel/fs/jbd2/jbd2.ko
  DEP

  def test_the_erl_boot_loads_its_disks_modules_in_dependency_order_and_mounts_data
    order = Erx::LinuxErlangGuest.module_order(DEPENDENCIES, wanted: Erx::LinuxErlangGuest::DATA_MODULES)
    assert_equal %w[kernel/drivers/virtio/virtio_mmio.ko kernel/drivers/block/virtio_blk.ko kernel/lib/lz4/lz4hc_compress.ko
                    kernel/lib/lz4/lz4_compress.ko kernel/fs/f2fs/f2fs.ko], order
    erl = Erx::LinuxErlangGuest.init_flags(Erx::LinuxErlangGuest::WORKLOADS.fetch('erl'), bindir: '/otp/bin', modules: order)
    assert_includes erl, '-DERX_INIT_MODULES="/lib/modules/virtio_mmio.ko","/lib/modules/virtio_blk.ko",' \
                         '"/lib/modules/lz4hc_compress.ko","/lib/modules/lz4_compress.ko","/lib/modules/f2fs.ko"'
    assert_includes erl, '-DERX_INIT_DISK="/dev/vda"'
    xdomain = Erx::LinuxErlangGuest.init_flags(Erx::LinuxErlangGuest::WORKLOADS.fetch('xdomain'), bindir: '/otp/bin', modules: [])
    assert_empty xdomain.grep(/ERX_INIT_(MODULES|DISK)/)
    error = assert_raises(Erx::Error) { Erx::LinuxErlangGuest.module_order("kernel/fs/f2fs/f2fs.ko: kernel/lib/lz4/lz4_compress.ko\n", wanted: %w[f2fs]) }
    assert_match(/lz4_compress/, error.message)
    ["kernel/../../etc/passwd.ko:\n", "kernel/a\"b.ko:\n", "kernel/a/f2fs.ko: kernel/b/f2fs.ko\nkernel/b/f2fs.ko: kernel/a/f2fs.ko\n",
     "kernel/a/f2fs.ko:\nkernel/b/f2fs.ko:\n"].each do |dependencies|
      assert_raises(Erx::Error) { Erx::LinuxErlangGuest.module_order(dependencies, wanted: %w[f2fs]) }
    end
  end
end

# The guest's board form (docs/design-bench.md, "Workloads: real work and the wire"): the
# Erlang runs erXos types on the board, Linux's /init built for the board, the card's data
# partition in the erl boot alone, and the wire boot's server on Linux's wired interface.
class LinuxErlangGuestBoardTest < Minitest::Test
  Guest = Erx::LinuxErlangGuest

  def flags(boot, board:) = Guest.init_flags(Guest::WORKLOADS.fetch(boot), bindir: '/otp/bin', modules: [], board: board)

  def test_a_benchmark_runs_in_the_board_boot_its_cells_land_in_on_the_monotonic_clock
    assert_equal({ 'erl' => 'erl', 'erl-start' => 'erl', 'wire' => 'wire' },
                 %w[erl erl-start wire xdomain posix blk wake].to_h { |name| [name, Guest.board_boot(name)] }.compact)
    asked = Guest.board_asked('wire')
    assert_equal ['monotonic', %w[stream-in stream-out httpd httpd]], [asked.clock, asked.benchmarks.fetch(0).cells.map(&:operation)]
    assert_equal 'monotonic', Guest.board_asked('erl').clock
  end

  # erl-start, which erXos runs in a system set, runs on Linux in the board form's erl boot,
  # the boot its cells land in: its node at one scheduler, started by the stock erlexec
  # from the start .rel under bench/erl, and only its own cell.
  def test_the_board_form_runs_erl_start_in_its_erl_boot
    asked = Guest.board_asked('erl-start')
    assert_equal [['erl-start'], %w[node]], [asked.benchmarks.map { |wanted| wanted.benchmark.name },
                                            asked.benchmarks.fetch(0).cells.map(&:operation)]
    guests = Guest.guests(asked, boot: Guest.board_boot('erl-start'), bindir: '/otp/bin')
    assert_includes guests, "erl=>atom_to_binary('/otp/bin/erlexec')"
    assert_includes guests, "rel=>atom_to_binary('/bench/erl/erx_bench_start.rel')"
    assert_includes guests, 'schedulers=>1'
  end

  # The vendor's kernel builds the card's driver and F2FS in, so the board's erl boot loads
  # no module and mounts the card's data partition, the medium's fourth logical, which
  # Linux numbers 8; its wire boot mounts nothing.
  def test_the_boards_init_mounts_the_cards_data_partition_in_the_erl_boot_alone
    erl = flags('erl', board: true)
    assert_includes erl, '-DERX_INIT_BOARD'
    assert_includes erl, '-DERX_INIT_DISK="/dev/mmcblk0p8"'
    assert_empty erl.grep(/ERX_INIT_MODULES/)
    wire = flags('wire', board: true)
    assert_includes wire, '-DERX_INIT_BOARD'
    assert_empty wire.grep(/ERX_INIT_(DISK|MODULES|ECHO)/)
    assert_empty flags('erl', board: false).grep(/ERX_INIT_BOARD/)
  end

  # The wire boot's server binds Linux's wired interface, finds its inputs under bench/erl
  # and runs with inets on the nodes' code path.
  def test_the_wire_boots_argument_names_linuxs_interface_and_the_inputs
    guests = Guest.guests(Guest.board_asked('wire'), boot: 'wire', bindir: '/otp/bin')
    assert_includes guests, "interface=>atom_to_list('eth0')"
    assert_includes guests, "block=>atom_to_binary('/bench/erl/wire.block')"
    assert_includes guests, "body=>atom_to_binary('/bench/erl/wire.body')"
    assert_includes Guest::WORKLOADS.fetch('wire').applications, 'inets'
    assert_equal Erx::WireBench.inputs.keys, Guest::WORKLOADS.fetch('wire').inputs.inputs(nil).keys
  end

  # httpd runs at the node's own schedulers, Linux's four, and again at one online, as
  # erl-start's node runs, so erXos's session's figure has a like-for-like Linux one; the
  # count reaches the server only as the cell's parameter.
  def test_the_wire_boot_runs_httpd_at_the_nodes_schedulers_and_at_one
    asked = Guest.board_asked('wire')
    httpd = asked.benchmarks.fetch(0).cells.select { |cell| cell.operation == 'httpd' }
    assert_equal [nil, 1], httpd.map { |cell| cell.parameters['schedulers-online'] }
    guests = Guest.guests(asked, boot: 'wire', bindir: '/otp/bin')
    assert_equal 1, guests.scan("'schedulers-online'=>1").size
  end

  # Each board boot's term is within the longest /init reads.
  def test_each_board_boots_term_fits_what_init_reads
    %w[erl erl-start wire].each do |name|
      term = Guest.guests(Guest.board_asked(name), boot: Guest.board_boot(name), bindir: '/install/lib/erlang/erts-17.1.2/bin')
      assert_operator term.bytesize, :<=, Guest::TERM_MAX, name
    end
  end
end

# The bench modules the guest packs are compiled by the stock oracle's erlc as plain bytes
# of their source, without the host's path, so the board's set, which refuses a file
# holding the build's path (BootPartition), takes them.
class LinuxErlangGuestBeamsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  # Compiled by ERX_ERLC, the stock oracle's erlc, which make check's host-test runner
  # hands its tests while it holds the oracle's runtime.
  def test_the_packed_beams_hold_no_build_path
    Dir.mktmpdir('erx-linux-beams-', File.join(ROOT, 'build')) do |directory|
      runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
      beams = Erx::LinuxErlangGuest.send(:compile_beams, root: ROOT, runner: runner, erlc: ENV.fetch('ERX_ERLC'),
                                                         output: directory, modules: Erx::WireBench::MODULES)
      beams.each { |name, data| assert_nil Erx::BuildPath.find_in(data, root: ROOT), name }
    end
  end
end
