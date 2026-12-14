# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'
require_relative 'bench_measurement'
require_relative 'bench_record'
require_relative 'bench_system'
require_relative 'data_volume'
require_relative 'medium_image'
require_relative 'error'
require_relative 'etf'
require_relative 'json_input'
require_relative 'linux_guest'
require_relative 'native_bench'
require_relative 'newc_archive'
require_relative 'oracle'
require_relative 'oracle_container'
require_relative 'oracle_export'
require_relative 'output_directory'
require_relative 'platform'
require_relative 'qemu'
require_relative 'qemu_gate'
require_relative 'runner'
require_relative 'side_lock'
require_relative 'system_bench'
require_relative 'xdomain_bench'
require_relative 'erl_bench'
require_relative 'wire_bench'

module Erx
  # Linux's Erlang guest in the comparison under HVF (docs/design-bench.md, "Linux's
  # Erlang guest"): stock OTP 29.1.2, as the Linux oracle builds it and its install export
  # brings it out (docs/design-host-oracle.md, "The install export"), on the kernel of
  # Linux's guest, with an initramfs whose /init (bench/linux/erlang_init.c) starts epmd,
  # the echo node where the boot has one, and a client node that times the boot's cells. The bench modules are
  # the ones erXos's image runs, compiled by the stock oracle's erlc on the host.
  #
  # The export is the output of a container's workload, so it is read only after
  # OracleExport.verify has checked it against its inventory, each member's bytes are
  # checked against the inventory's hash as they are packed, and its paths reach the
  # initramfs only at the prefix the guest's loader and ERTS ask for, through
  # NewcArchive's checks of every path.
  module LinuxErlangGuest
    FLAVOUR = 'jit'
    VERSION = '29.1.2'
    # Where the oracle installed OTP, so nothing is relocated: install/ of the export.
    PREFIX = OracleExport::GUEST_ROOT.delete_prefix('/')
    # OTP's root directory in the export, ERTS's ROOTDIR, and the boot both nodes start
    # with (/init's -boot, from BOOT_NAME), whose code path is what the nodes load.
    ROOTDIR = 'install/lib/erlang'
    BOOT_NAME = 'no_dot_erlang'
    BOOT = "#{ROOTDIR}/bin/#{BOOT_NAME}.boot".freeze
    # What a boot says of the nodes' code: its release's version and the directories
    # below $ROOT its path instructions set, each as "/lib/kernel-11.0.4/ebin".
    BootScript = Data.define(:release, :code_path)
    # A directory of the boot's code path: $ROOT and plain names, none of them . or ..
    CODE_PATH = %r{\A\$ROOT((?:/[A-Za-z0-9_+-][A-Za-z0-9._+-]{0,254}){1,8})\z}n
    RELEASE = /\A[0-9][0-9.]{0,15}\z/n
    # The seeded fault of /init: the echo node runs with another cookie.
    SEED = '-DERX_INIT_SEED_ECHO_COOKIE'
    BEAMS = 'bench/ebin'
    # The client's term, a file of each run's initramfs that /init reads: the kernel's line
    # would carry it only as long as the firmware and the kernel keep the whole line.
    GUESTS = 'guests'
    # The longest client's term /init reads, in bytes; its -eval has room for it.
    TERM_MAX = 4096
    INIT = 'bench/linux/erlang_init.c'
    OUTPUT = 'build/linux-erlang-guest'
    HOSTS = "127.0.0.1\tlocalhost\n"
    ECHO = "{erx_xdomain_echo,'bench_echo@127.0.0.1'}"
    INSTALL_COMMAND = "tools/erx oracle install --flavour #{FLAVOUR} --docker-context NAME".freeze
    # /init's deadline for the client: two nodes' start and the cells' samples, with room.
    DEADLINE_SECONDS = 120
    # What each boot the guest runs needs beyond the xdomain boot's: its bench modules, the
    # export's applications the code path must add, the bench whose generator's inputs
    # (inputs(root)) lie under INPUTS, or nil, /init's deadline, whether the boot has a
    # data disk at /data, and its bench's own cells (asked, of a benchmark, on ERTS's
    # monotonic clock) and the client's argument for them (guests, of the cells and the
    # export's ERTS directory). The erl boot's client compiles with compiler and makes the
    # start boot script with sasl's systools; the wire boot's serves HTTP with inets'
    # httpd, and runs only on the board, the one place with a wired link to the Mac.
    Workload = Data.define(:modules, :applications, :inputs, :deadline, :data, :asked, :guests) do
      # The echo node evaluates erx_xdomain_bench:serve/1, so only a boot that carries it starts one.
      def echo? = modules.include?('erx_xdomain_bench')
    end
    INPUTS = 'bench/erl'
    # Linux's name for the board's wired interface, the GENET's, which the vendor's kernel
    # configures by DHCP before /init runs.
    INTERFACE = 'eth0'
    WORKLOADS = {
      XdomainBench::BOOT => Workload.new(modules: XdomainBench::MODULES, applications: [], inputs: nil,
                                         deadline: DEADLINE_SECONDS, data: false,
                                         asked: ->(benchmark) { XdomainBench.asked([benchmark]).with(clock: 'monotonic') },
                                         guests: ->(asked, _bindir) { XdomainBench.guests(asked, echo: ECHO) }),
      ErlBench::BOOT => Workload.new(modules: ErlBench::MODULES, applications: %w[compiler sasl], inputs: ErlBench,
                                     deadline: ErlBench::RUN_SECONDS, data: true,
                                     asked: ->(benchmark) { ErlBench.asked(benchmark, clock: 'monotonic') },
                                     guests: lambda { |asked, bindir|
                                       ErlBench.guests(asked, { tmp: '/tmp', data: '/data',
                                                                **ErlBench::INPUTS.transform_values { |name| "/#{INPUTS}/#{name}" },
                                                                erl: "#{bindir}/erlexec" })
                                     }),
      WireBench::BOOT => Workload.new(modules: WireBench::MODULES, applications: %w[inets], inputs: WireBench,
                                      deadline: WireBench::RUN_SECONDS, data: false,
                                      asked: ->(benchmark) { WireBench.asked(benchmark, clock: 'monotonic') },
                                      guests: lambda { |asked, _bindir|
                                        WireBench.board_guests(asked, guest_path: "/#{INPUTS}", interface: INTERFACE)
                                      })
    }.freeze
    # The data disk of the QEMU form, and of the board form the card's data partition: the
    # medium layout's fourth logical partition (docs/design-storage.md, "The boot medium's
    # table"), which Linux numbers from 5 in the medium's order of logical partitions
    # (MediumImage.data_logical), on the card the vendor's tree names mmc0.
    DISK = '/dev/vda'
    LINUX_FIRST_LOGICAL = 5
    BOARD_DISK = "/dev/mmcblk0p#{MediumImage.data_logical + LINUX_FIRST_LOGICAL}".freeze
    # The data disk (docs/design-bench.md, "Workloads: real work and the wire"): one raw
    # virtio disk, F2FS over the whole of it as erXos's format makes it (DataVolume.f2fs),
    # which Linux's own F2FS mounts read-write at /data, as the board form mounts the card's
    # data partition. The kernel builds its virtio-mmio transport, the disk's driver and
    # F2FS as modules, which /init loads from MODULE_DIRECTORY, each after the modules
    # modules.dep says it needs, from the lock's modloop of the same release as its kernel.
    DATA_MODULES = %w[virtio_mmio virtio_blk f2fs].freeze
    # A module's path in modules.dep: below kernel/, plain names, no . or .. parts.
    MODULE_PATH = %r{\Akernel(?:/[A-Za-z0-9_-]{1,64}){1,8}\.ko\z}n
    MODULE_DIRECTORY = 'lib/modules'
    MODLOOP = 'alpine-modloop-virt'
    KERNEL_CONFIG = 'alpine-kernel-config'
    DATA_DISK_SECTORS = 128 * 2048
    DATA_DISK_FORMAT = { version: 0x2468ace1, uuid: "\x5a".b * 16, time: 1_700_000_000 }.freeze
    # The identity line the client prints first (erx_bench_hist:main/1).
    IDENTITY = /\AERX_ORACLE /n
    SEEN = /\AERX_ORACLE ([0-9][0-9.]{0,15}) ([a-z]{1,8})\z/n
    # A 64-bit little-endian ELF file, its program headers' size, and the type of the one
    # that names the program's interpreter, the dynamic loader the kernel maps with it.
    ELF64_LE = "\x7fELF\x02\x01".b.freeze
    ELF_HEADER_BYTES = 64
    PROGRAM_HEADER_BYTES = 56
    PT_INTERP = 3
    INTERPRETER = %r{\A/[A-Za-z0-9._+/-]{1,254}\z}n
    # A verified install export: its directory, its inventory and the oracle's result.
    Export = Data.define(:directory, :inventory, :result)

    module_function

    # The newest install export of FLAVOUR whose workload completed with its mandatory
    # evidence, verified against its inventory; nil when there is none.
    def find_export(root:)
      complete = OracleContainer.results(root: root, flavour: FLAVOUR, operation: 'install').filter_map do |path|
        result = JsonInput.parse(File.binread(path, 1 << 20), max_bytes: 1 << 20, label: 'oracle result')
        [path, result] if result['state'] == 'completed' &&
                          result.dig('artifacts', 'mandatory_evidence') == 'complete'
      end
      path, result = complete.max_by { |candidate, _| File.mtime(candidate) }
      return nil if path.nil?

      directory = File.join(File.dirname(path), OracleContainer::WORKSPACE)
      Export.new(directory: directory, inventory: OracleExport.verify(destination: directory), result: result)
    end

    # The export's one ERTS bin directory, as the guest sees it.
    def bindir(inventory)
      directories = inventory.fetch('files').filter_map do |file|
        directory, name = OracleExport::INSTALL_PROGRAM_PATH.match(file.fetch('path'))&.captures
        directory if name == 'erlexec'
      end
      raise Error, "linux's Erlang guest: the export has no single ERTS directory" unless directories.one?

      "/#{PREFIX}/#{directories.first}"
    end

    # Where an export path lies in the guest: the tree at its installed prefix, and each
    # library at the path its loader listed.
    def guest_path(path)
      return "#{PREFIX}/#{path}" if path.start_with?('install/')
      return path.delete_prefix('libraries/') if path.start_with?('libraries/')

      raise Error, "linux's Erlang guest: the export holds #{path.inspect}, neither tree nor library"
    end

    def program?(path) = OracleExport::INSTALL_PROGRAMS.include?(OracleExport::INSTALL_PROGRAM_PATH.match(path)&.[](2))

    # The interpreter a program's PT_INTERP header names, or nil for a program without
    # one. Anything but one well-formed header inside the file refuses the program.
    def interpreter(data)
      refuse = ->(why) { raise Error, "linux's Erlang guest: a program #{why}" }
      refuse.call('is not a 64-bit little-endian ELF file') unless
        data.bytesize >= ELF_HEADER_BYTES && data.start_with?(ELF64_LE)
      table, size, count = data.unpack('Q<x14S<S<', offset: 32)
      refuse.call('has a malformed program header table') unless
        size == PROGRAM_HEADER_BYTES && table + (count * size) <= data.bytesize
      found = (0...count).map { |index| data.unpack('L<x4Q<x16Q<', offset: table + (index * size)) }
                         .select { |type, _, _| type == PT_INTERP }
      return nil if found.empty?

      refuse.call('names more than one interpreter') unless found.one?
      _, offset, length = found.first
      refuse.call('names its interpreter outside the file') unless offset + length <= data.bytesize
      name = data.byteslice(offset, length).delete_suffix("\0")
      refuse.call('names a malformed interpreter') unless INTERPRETER.match?(name)
      name
    end

    # The initramfs's entries: files, each export path and its bytes, at its guest path;
    # init; the bench modules' beams by name; /etc/hosts and the directories and devices
    # the kernel and ERTS need. Execute bits are derived, not recorded: /init, the five
    # programs of the export's ERTS directory, and the interpreter they name, which the
    # kernel executes with them, get them.
    def entries(files:, init:, beams:, inputs: {}, modules: {})
      programs = files.select { |path, _| program?(path) }
      interpreters = programs.filter_map { |_, data| interpreter(data)&.delete_prefix('/') }.uniq
      members = files.map { |path, data| [guest_path(path), data] }
      missing = interpreters - members.map(&:first)
      raise Error, "linux's Erlang guest: the export holds no #{missing.first}, which its programs name" unless
        missing.empty?

      runnable = programs.map { |path, _| guest_path(path) } + interpreters
      entries = members.map do |path, data|
        NewcArchive::Entry.file(path, data, mode: runnable.include?(path) ? 0o755 : 0o644)
      end
      entries += beams.map { |name, data| NewcArchive::Entry.file("#{BEAMS}/#{name}.beam", data, mode: 0o644) }
      entries += inputs.map { |name, data| NewcArchive::Entry.file("#{INPUTS}/#{name}", data, mode: 0o644) }
      entries += modules.map { |name, data| NewcArchive::Entry.file("#{MODULE_DIRECTORY}/#{name}", data, mode: 0o644) }
      entries += [NewcArchive::Entry.file('init', init, mode: 0o755), NewcArchive::Entry.file('etc/hosts', HOSTS.b, mode: 0o644),
                  NewcArchive::Entry.character('dev/console', major: 5, minor: 1),
                  NewcArchive::Entry.character('dev/null', major: 1, minor: 3), NewcArchive::Entry.directory('proc'),
                  NewcArchive::Entry.directory('sys'), NewcArchive::Entry.directory('tmp', mode: 0o1777)]
      parents = entries.flat_map { |entry| ancestors(entry.path) }.uniq - entries.map(&:path)
      (parents.map { |path| NewcArchive::Entry.directory(path) } + entries).sort_by(&:path)
    end

    # Each directory above path: "a/b/c" has "a" and "a/b".
    def ancestors(path)
      parts = path.split('/')
      (1...parts.size).map { |count| parts.first(count).join('/') }
    end

    # The refusal of a boot whose identity line is not VERSION in FLAVOUR, naming what was
    # seen as far as it has the line's shape; nil for the expected line.
    def identity_refusal(serial)
      found = serial.b.split(/\r?\n/n).grep(IDENTITY)
      return "the guest printed #{found.size} ERX_ORACLE lines" unless found.one?
      return nil if found.first == "ERX_ORACLE #{VERSION} #{FLAVOUR}".b

      seen = SEEN.match(found.first)
      seen ? "the guest's OTP is #{seen[1]} #{seen[2]}, not #{VERSION} #{FLAVOUR}" : 'the guest\'s ERX_ORACLE line is malformed'
    end

    # The client's one argument: the boot's guest modules and their arguments for asked.
    def guests(asked, boot:, bindir:) = WORKLOADS.fetch(boot).guests.call(asked, bindir)

    # What the boot asks of benchmark: its bench's cells, on ERTS's monotonic clock.
    def asked(benchmark, boot:) = WORKLOADS.fetch(boot).asked.call(benchmark)

    # The ERTS schedulers both nodes run at cpus CPUs (erl's +S), one per CPU,
    # passed so the record states what ran.
    def schedulers(cpus) = "#{cpus}:#{cpus}"

    # The kernel's command line: the console's and panic's words, and init's one argument.
    def command_line(cpus:) = "#{LinuxGuest::COMMAND_LINE} #{arguments(cpus: cpus)}"

    # What the kernel hands init from its command line: "--" and the nodes' scheduler count.
    def arguments(cpus:) = "-- #{cpus}"

    # Writes the initramfs of one run to path and answers path: the build's archive, initrd,
    # followed by an archive of the client's term, guests, at GUESTS, which the kernel
    # unpacks after the first into the same root.
    def run_initramfs(initrd, guests:, path:)
      raise Error, "linux's Erlang guest: the client's term is longer than #{TERM_MAX} bytes" if guests.bytesize > TERM_MAX

      term = NewcArchive.write([NewcArchive::Entry.file(GUESTS, guests.b, mode: 0o644)])
      File.open(path, 'wb') do |file|
        IO.copy_stream(initrd, file)
        file.write(term)
      end
      path
    end

    # The subject of a run whose initramfs is the build's with guests (run_initramfs): the
    # build's subject, with the archive the run booted and the term it carried.
    def run_subject(subject, initramfs:, guests:)
      subject.merge('initramfs_sha256' => Digest::SHA256.file(initramfs).hexdigest,
                    'initramfs_bytes' => File.size(initramfs), 'guests' => guests)
    end

    # The boots of the board form: those of erXos's typed Erlang runs (SystemBench::ERLANG).
    BOARD_BOOTS = SystemBench::ERLANG.values.map { |owner| owner::BOOT }.freeze

    # The boot of the board form that runs benchmark name, or nil: the one boot name's
    # cells land in, where that is a board boot: each typed Erlang run its own bench's,
    # and a benchmark erXos runs elsewhere (erl-start, in a started set) the board boot
    # its cells name.
    def board_boot(name)
      boots = BenchSuite.benchmark(name).landing.keys
      boots.first if boots.one? && BOARD_BOOTS.include?(boots.first)
    end

    # What the board form's boot of benchmark name asks.
    def board_asked(name)
      boot = board_boot(name) or raise Error, "linux's Erlang guest runs no #{name} on the board"
      asked(BenchSuite.benchmark(name), boot: boot)
    end

    # Builds the initramfs in directory from what the two nodes load of export (packed);
    # the rest of the tree, and the export's logs and evidence, stay out. seeded are
    # /init's seeded fault's flags. Answers the kernel, the initramfs and the subject facts
    # a record keeps. board builds the board form (LinuxBoard), whose kernel, the vendor's,
    # builds in what the data disk needs, so no module is packed and no disk written.
    def build(root:, runner:, export:, directory:, boot: XdomainBench::BOOT, seeded: [], board: false)
      raise Error, "linux's Erlang guest needs the oracle's install export: run `#{INSTALL_COMMAND}`" if export.nil?

      dependencies = LinuxGuest.lock(root: root, runner: runner)
      workload = WORKLOADS.fetch(boot)
      disk = workload.data && !board
      modules = disk ? kernel_modules(runner: runner, dependencies: dependencies, directory: directory) : {}
      flags = [*init_flags(workload, bindir: bindir(export.inventory), modules: modules.keys, board: board), *seeded]
      init = LinuxGuest.compile(root: root, usr: dependencies.fetched_tree(LinuxGuest::MUSL_DEV), output: directory,
                                runner: runner, source: INIT, flags: flags)
      beams = Oracle.new(root: root, runner: runner).with_runtime(FLAVOUR) do |oracle|
        compile_beams(root: root, runner: runner, erlc: oracle.fetch('erlc'), output: directory, modules: workload.modules)
      end
      listed = export.inventory.fetch('files')
      loaded = packed(listed, boot: member(export.directory, fetch_member(listed, BOOT)), applications: workload.applications)
      files = loaded.map { |file| [file.fetch('path'), member(export.directory, file)] }
      initrd = File.join(directory, 'initramfs.cpio')
      File.binwrite(initrd, NewcArchive.write(entries(files: files, init: File.binread(init), beams: beams,
                                                              inputs: workload.inputs&.inputs(root) || {},
                                                              modules: modules.transform_keys { |path| File.basename(path) })))
      { kernel: dependencies.fetched_file(LinuxGuest::KERNEL), initrd: initrd, bindir: bindir(export.inventory), deadline: workload.deadline,
        data: disk ? data_volume(root: root, runner: runner, directory: directory) : nil,
        subject: subject(dependencies: dependencies, export: export, packed: loaded, initrd: initrd, init: init,
                         beams: beams, modules: modules) }
    end

    # /init's compile-time configuration for workload: its deadline, where the export's
    # ERTS, its boot and the bench modules lie, whether it starts the echo node, the data
    # disk it mounts at /data, if any, and the kernel modules it loads, in order, before
    # mounting it (modules, paths as modules.dep names them; none for a boot without one,
    # and none on the board); board builds it for the board (ERX_INIT_BOARD).
    def init_flags(workload, bindir:, modules:, board: false)
      loaded = modules.map { |path| %("/#{MODULE_DIRECTORY}/#{File.basename(path)}") }
      ["-DERX_INIT_DEADLINE_S=#{workload.deadline}u", %(-DERX_INIT_ROOTDIR="/#{PREFIX}/#{ROOTDIR}"),
       %(-DERX_INIT_BINDIR="#{bindir}"), %(-DERX_INIT_BEAMS="/#{BEAMS}"), %(-DERX_INIT_GUESTS="/#{GUESTS}"), "-DERX_INIT_TERM_MAX=#{TERM_MAX}", %(-DERX_INIT_BOOT="#{BOOT_NAME}"),
       *(workload.echo? ? ['-DERX_INIT_ECHO'] : []), *(board ? ['-DERX_INIT_BOARD'] : []),
       *(workload.data ? [%(-DERX_INIT_DISK="#{board ? BOARD_DISK : DISK}")] : []),
       *(loaded.empty? ? [] : ["-DERX_INIT_MODULES=#{loaded.join(',')}"])]
    end

    # The modules to load for wanted, by name, in an order where each follows the modules
    # it depends on, as paths below the release's module directory, from the text of its
    # modules.dep ("path: dependency ...", each dependency's own line naming its own).
    def module_order(dependencies, wanted:)
      refuse = ->(why) { raise Error, "linux's Erlang guest: modules.dep #{why}" }
      table = dependencies.each_line.to_h do |line|
        path, *needs = line.chomp.split(/:?\s+|:\z/)
        [path, needs].flatten.each { |name| refuse.call('names a malformed module path') unless MODULE_PATH.match?(name) }
        [path, needs]
      end
      by_name = table.keys.group_by { |path| File.basename(path, '.ko') }
      visit = lambda do |path, order, through|
        refuse.call("lists no #{path}") unless table.key?(path)
        refuse.call("has a cycle through #{path}") if through.include?(path)
        return order if order.include?(path)

        table.fetch(path).reduce(order) { |done, need| visit.call(need, done, [*through, path]) } + [path]
      end
      order = wanted.reduce([]) do |done, name|
        found = by_name.fetch(name) { refuse.call("lists no #{name}.ko") }
        refuse.call("lists #{name}.ko more than once") unless found.one?
        visit.call(found.first, done, [])
      end
      names = order.map { |path| File.basename(path) }
      refuse.call('needs two modules of one name') unless names.uniq.size == names.size
      order
    end

    # Whether 7-Zip's 7z, which reads the modloop, is on the PATH.
    def seven_zip? = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, '7z')) }

    # The data disk's modules, path below the release's module directory to bytes, in
    # load order, extracted by 7-Zip from the lock's modloop, a squashfs image of the
    # kernel's release's modules (named after the lock's kernel config).
    def kernel_modules(runner:, dependencies:, directory:)
      release = File.basename(dependencies.fetched_file(KERNEL_CONFIG)).delete_prefix('config-')
      output = File.join(directory, 'modloop')
      extract = lambda do |paths|
        runner.run(['7z', 'x', '-y', "-o#{output}", dependencies.fetched_file(MODLOOP), *paths.map { |path| "modules/#{release}/#{path}" }],
                   name: 'linux-erlang-modules', deadline: 120)
        paths.to_h do |path|
          file = File.join(output, 'modules', release, path)
          raise Error, "linux's Erlang guest: the modloop holds no plain file #{path}" unless File.lstat(file).file?

          [path, File.binread(file)]
        rescue Errno::ENOENT
          raise Error, "linux's Erlang guest: the modloop holds no #{path}"
        end
      end
      order = module_order(extract.call(['modules.dep']).fetch('modules.dep'), wanted: DATA_MODULES)
      extract.call(order)
    end

    # The data disk's F2FS volume, DATA_DISK_SECTORS formatted as erXos formats it, its
    # format's work in directory; written afresh for each boot (write_data_disk).
    def data_volume(root:, runner:, directory:)
      work = File.join(directory, 'data-format').tap { |path| Dir.mkdir(path) }
      DataVolume.f2fs(root: root, runner: runner, directory: work, start: 0, sectors: DATA_DISK_SECTORS, **DATA_DISK_FORMAT)
    end

    # Writes volume as a raw disk image at path, which must not exist yet.
    def write_data_disk(volume, path)
      File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY) do |image|
        volume.pieces.each { |sector, bytes| image.pwrite(bytes, sector * MediumImage::SECTOR_BYTES) }
        image.truncate(DATA_DISK_SECTORS * MediumImage::SECTOR_BYTES)
      end
      path
    rescue StandardError
      FileUtils.rm_f(path)
      raise
    end

    # The export's members the two nodes load: the five programs of the ERTS directory,
    # the libraries the loader listed, the boot the nodes start with, the OTP_VERSION of
    # the boot's release, the identity line's source in a stock install, and every member of the code path the boot
    # sets. In interactive mode the code server adds each lib/*/ebin it finds to that
    # path, so an application left out is one the nodes cannot load. boot is the boot's
    # bytes; its directories select only inventory members, so they reach nothing the
    # export does not hold.
    def packed(files, boot:, applications: [])
      script = boot_script(boot)
      wanted = [BOOT, "#{ROOTDIR}/releases/#{script.release}/OTP_VERSION"]
      wanted.each { |path| fetch_member(files, path) }
      directories = script.code_path.map { |directory| "#{ROOTDIR}#{directory}/" }
      added = applications.map { |name| %r{\A#{ROOTDIR}/lib/#{name}-[0-9][0-9.]*/ebin/} }
      files.select do |file|
        path = file.fetch('path')
        wanted.include?(path) || program?(path) || path.start_with?('libraries/', *directories) ||
          added.any? { |pattern| pattern.match?(path) }
      end
    end

    # The BootScript of a boot, systools' {script, {Name, Release}, Instructions}.
    def boot_script(boot)
      refuse = ->(why) { raise Error, "linux's Erlang guest: the boot #{why}" }
      case Etf.decode(boot)
      in Etf::Tuple(elements: [Etf::Atom(name: 'script'), Etf::Tuple(elements: [_, Array => release]), Array => instructions])
        version = text(release)
        refuse.call('names a malformed release') unless RELEASE.match?(version)

        code_path = instructions.flat_map do |instruction|
          case instruction
          in Etf::Tuple(elements: [Etf::Atom(name: 'path'), Array => directories]) then directories
          else []
          end
        end
        below_root = code_path.map do |directory|
          found = CODE_PATH.match(text(directory))
          found ? found[1] : refuse.call('sets a path outside $ROOT')
        end
        BootScript.new(release: version, code_path: below_root)
      else refuse.call('is not a boot script')
      end
    end

    # An Erlang string of printable ASCII as Ruby text.
    def text(list)
      raise Error, "linux's Erlang guest: the boot holds a string that is not printable ASCII" unless
        list.is_a?(Array) && list.all? { |code| code.is_a?(Integer) && code.between?(0x20, 0x7e) }

      list.pack('C*')
    end

    # The inventory entry of path, which must be there.
    def fetch_member(files, path)
      files.find { |file| file.fetch('path') == path } ||
        raise(Error, "linux's Erlang guest: the export has no #{path}")
    end

    # Whether a boot of the seeded /init, whose echo node has another cookie, showed its
    # fault: the cross cell failed, the connection refused or unanswered, while the
    # same-node cell was measured, which shows the cross cell went to the other OS
    # process over distribution.
    def seed_caught?(cells)
      statuses = cells.to_h { |cell| [cell.operation, cell.status] }
      statuses['local-rtt'] == 'measured' && statuses['xdomain-pingpong'] == 'failed'
    end

    # The bytes of an export member, which must be those its inventory hashed.
    def member(directory, file)
      data = File.binread(File.join(directory, file.fetch('path')))
      raise Error, "linux's Erlang guest: #{file.fetch('path')} changed since its export" unless
        Digest::SHA256.hexdigest(data) == file.fetch('sha256')

      data
    end

    # What a record says the guest ran: the pinned kernel and its command line, the
    # initramfs, its size and /init, the OTP tree packed as its members' paths and hashes,
    # the image that built it, each library and each beam, and the kernel modules a boot
    # with a data disk loads.
    def subject(dependencies:, export:, packed:, initrd:, init:, beams:, modules:)
      tree, libraries = packed.partition { |file| file.fetch('path').start_with?('install/') }
      { 'kernel' => dependencies.sources.find { |source| source.fetch('id') == LinuxGuest::KERNEL }.slice('id', 'version', 'sha256'),
        'command_line' => LinuxGuest::COMMAND_LINE, 'initramfs_sha256' => Digest::SHA256.file(initrd).hexdigest,
        'initramfs_bytes' => File.size(initrd),
        'init_sha256' => Digest::SHA256.file(init).hexdigest,
        'otp' => "#{VERSION} #{FLAVOUR}",
        'otp_tree_sha256' => Digest::SHA256.hexdigest(JSON.generate(tree.map { |file| file.slice('path', 'sha256') })),
        'toolchain_image' => export.result.dig('image', 'manifest_sha256'),
        'libraries' => libraries.to_h { |file| [file.fetch('path'), file.fetch('sha256')] },
        'beams' => beams.transform_values { |data| Digest::SHA256.hexdigest(data) },
        **(modules.empty? ? {} : { 'kernel_modules' => modules.transform_values { |data| Digest::SHA256.hexdigest(data) } }) }
    end

    # The bench modules compiled by erlc, the stock oracle's erlc, as stock OTP loads
    # them; deterministic, so they hold no host path. The caller holds the oracle's
    # runtime (Oracle#with_runtime).
    def compile_beams(root:, runner:, erlc:, output:, modules:)
      directory = File.join(output, 'ebin').tap { |path| Dir.mkdir(path) }
      runner.run([erlc, '+warnings_as_errors', '+deterministic', '-o', directory,
                  *modules.map { |name| File.join(root, 'bench', "#{name}.erl") }],
                 name: 'linux-erlang-erlc', deadline: 120, clear_env: true, env: { 'PATH' => '/usr/bin:/bin' })
      modules.to_h { |name| [name, File.binread(File.join(directory, "#{name}.beam"))] }
    end

    # One boot of the guest at cpus CPUs for asked, its serial log in directory; answers
    # QEMU's report with the run's subject (run_subject). Its initramfs, the build's with
    # the client's term, guests, and a boot with a data disk's fresh disk are written
    # beside the build and removed after it.
    def boot(root:, runner:, built:, guests:, cpus:, accel:, directory:)
      run_path = File.join(File.dirname(built.fetch(:initrd)), File.basename(directory))
      initrd = "#{run_path}.cpio"
      disk = built[:data] && "#{run_path}-data.img"
      run_initramfs(built.fetch(:initrd), guests: guests, path: initrd)
      write_data_disk(built[:data], disk) if disk
      subject = run_subject(built.fetch(:subject), initramfs: initrd, guests: guests)
      checkpoints = [{ name: 'oracle-identity', pattern: IDENTITY, seconds: 60 },
                     { name: 'bench-done', pattern: /\Aerx: bench: done/n,
                       seconds: built.fetch(:deadline) + NativeBench::DEADLINE_MARGIN_SECONDS }]
      Qemu.new(root: root, runner: runner).run(
        platform: Platform.development(root), accel: accel, cpus: cpus, memory_mib: NativeBench::MEMORY_MIB,
        image: built.fetch(:kernel), initrd: initrd, hostlink: QemuPlan::NO_HOSTLINK,
        disks: disk ? [QemuPlan::Disk.new(path: disk)] : [],
        command_line: command_line(cpus: cpus), checkpoints: checkpoints, machine_end: true,
        directory: directory
      ).merge('subject' => subject)
    ensure
      FileUtils.rm_f([initrd, disk].compact)
    end
    private_class_method :ancestors, :subject, :compile_beams, :boot_script, :text

    # Linux's Erlang guest of the xdomain boot in a comparison session (BenchSystem): one
    # boot of the kernel and the initramfs, built once per session at its first boot in a
    # directory removed when the session ends, its lines judged as erXos's xdomain
    # guest's are, in clock monotonic. A boot whose identity line is not stock OTP 29.1.2
    # in FLAVOUR has every cell rejected.
    class Guest
      def initialize(root:, runner:, boot: XdomainBench::BOOT, seeded: [], export: nil)
        @boot = WORKLOADS.key?(boot) ? boot : raise(Error, "linux's Erlang guest runs no #{boot} boot")
        @root = File.expand_path(root)
        @runner = runner
        @seeded = seeded
        @export = export if export
      end

      def system = 'linux'
      def boot = @boot
      def accelerators = %w[hvf]
      def forms(cpus) = [1, cpus].uniq

      def refusal
        LinuxGuest::Guest.new(root: @root, runner: @runner).refusal ||
          (export ? nil : "linux's Erlang guest needs the oracle's install export: " \
                                                              "run `#{INSTALL_COMMAND}`") ||
          (WORKLOADS.fetch(@boot).data && !LinuxErlangGuest.seven_zip? ? "linux's Erlang guest's #{@boot} boot needs 7-Zip's 7z: `brew install p7zip`" : nil)
      end

      def call(benchmark, cells:, cpus:, accel:)
        asked = LinuxErlangGuest.asked(benchmark, boot: @boot)
        directory = File.join(@root, 'build/qemu', "linux-erlang-#{@boot}-#{accel}-#{cpus}cpu-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}")
        report = LinuxErlangGuest.boot(root: @root, runner: @runner, built: built, cpus: cpus, accel: accel,
                                       guests: LinuxErlangGuest.guests(asked, boot: @boot, bindir: built.fetch(:bindir)),
                                       directory: directory)
        # The kernel QEMU booted is the pinned one, as the record says.
        unless report.fetch('image_sha256') == built.fetch(:subject).fetch('kernel').fetch('sha256')
          raise Error, "#{built.fetch(:kernel)} is not the kernel Linux's lock pins: " \
                       "run `#{SideLock.fetch_command(LinuxGuest::LABEL)}`"
        end
        serial = report.fetch('serial_log')
        log = File.binread(serial)
        refusal = LinuxErlangGuest.identity_refusal(log)
        answer = BenchMeasurement.boot(NativeBench.guest_lines(log), asked)
        answer = answer.merge(clock: nil, cells: BenchMeasurement.rejected(asked, reason: refusal), refused: [refusal]) if refusal
        BenchSystem::Booted.new(
          clock: answer.fetch(:clock) || {}, cells: answer.fetch(:cells), refused: answer.fetch(:refused),
          environment: { 'memory_mib' => NativeBench::MEMORY_MIB, 'machine' => 'virt', 'qemu' => report['qemu_version'],
                         'erts_schedulers' => LinuxErlangGuest.schedulers(cpus) }.compact,
          subject: report.fetch('subject'), logs: [{ serial: BenchRecord.boot_log(serial) }], reused_from: report['reused_from'],
          # Stock OTP's schedulers as erl starts them; the guest binds none to a CPU.
          pinned: false
        )
      end

      private

      # The verified install export, found once: nil when there is none.
      def export = defined?(@export) ? @export : (@export = LinuxErlangGuest.find_export(root: @root))

      # The kernel and the initramfs, built at the first boot into a directory of the
      # session's own that it removes when the process ends.
      def built
        @built ||= begin
          parent = OutputDirectory.prepare(root: @root, path: File.join(@root, OUTPUT))
          directory = Dir.mktmpdir("build-#{Process.pid}-", parent)
          at_exit { FileUtils.rm_rf(directory) }
          LinuxErlangGuest.build(root: @root, runner: @runner, export: export, directory: directory, boot: @boot,
                                 seeded: @seeded)
        end
      end
    end

    # Linux's Erlang guest's boot of the bench suite (docs/design-bench.md, "The gates"):
    # one boot of benchmark's cells as boot (a BenchSuite::Boot), recorded as Linux's.
    # The seeded /init boots under test/integration/linux_guest_seed_test.rb (make
    # check-native-seeds). Without the install export, or Linux's fetched pins, it boots
    # nothing and answers why it did not run.
    class Landing
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     guest: Guest.new(root: root, runner: runner))
        @root = File.expand_path(root)
        @runner = runner
        @guest = guest
      end

      # The record, the run directory written (nil for a replayed boot) and the refused
      # lines' reasons; or { not_run: } with the reason it did not boot.
      def call(benchmark, boot:, history:)
        refusal = @guest.refusal
        return { not_run: refusal } if refusal

        host = BenchSystem.host(kind: boot.kind, root: @root, runner: @runner)
        recorded = BenchSystem.boot(@guest, benchmark, cells: nil, cpus: boot.cpus, host: host, started_by: 'landing',
                                                       load: QemuGate.method(:one_minute_load))
        written = (BenchRecord.write(recorded.record, history: history, erxos_root: @root, logs: recorded.logs) unless
                   recorded.record.run.replayed?)
        { record: recorded.record, written: written, refused: recorded.refused }
      end
    end
  end
end
