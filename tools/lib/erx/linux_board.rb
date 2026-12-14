# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative 'bench_record'
require_relative 'bl31'
require_relative 'board_record'
require_relative 'board_run'
require_relative 'boot_partition'
require_relative 'build_kind'
require_relative 'dependencies'
require_relative 'error'
require_relative 'linux_erlang_guest'
require_relative 'linux_guest'
require_relative 'netboot'
require_relative 'output_directory'
require_relative 'peer_bench'

module Erx
  # Linux's bench set for the Raspberry Pi 4 (docs/design-bench.md, "Linux on the same
  # board"): the vendor's stock kernel, its device tree and an initramfs of Linux's guest
  # (LinuxGuest, its /init built for the board), laid out as a boot set the board walk
  # (BoardRun) queues and walks as it does erXos's, and whose log BoardRecord reads.
  #
  # The set is the boot partition erXos's bench sets are (BootPartition), with the same
  # pinned firmware, the same BL31 and the same config.txt, written for no overlay since
  # the vendor's tree carries none of erXos's, plus one line that loads the initramfs.
  # Its kernel, device tree and the kernel's license come from Linux's own lock
  # (bench/linux/deps.lock), pinned at the firmware's commit; its cmdline.txt holds the
  # kernel's console and the program's arguments after "--", to which the netboot entry
  # appends the boot name /init takes off again. Its build record names Linux under
  # inputs, which is what makes BoardRecord record the set as Linux's.
  #
  # A benchmark whose cells land in a boot of erXos's typed Erlang runs (SystemBench::ERLANG)
  # runs in the board form of Linux's
  # Erlang guest instead (LinuxErlangGuest, docs/design-bench.md, "Workloads: real work and
  # the wire"): its initramfs and /init built for the board, the client's term a file of
  # the initramfs, and a line that also asks the kernel for the wired interface's address
  # by DHCP.
  module LinuxBoard
    ENVIRONMENT = BenchRecord::Environment.new(kind: 'pi4', model: nil, cpus: BoardRecord::CPUS, system: 'linux',
                                               details: {}).name
    KERNEL = 'rpi-kernel8'
    TREE = 'rpi-kernel8-dtb'
    LICENSE = 'rpi-kernel8-license'
    INITRAMFS = 'initramfs.cpio'
    # Where the firmware loads the initramfs: 256 MiB, above the kernel the firmware
    # decompresses at kernel_address and the device tree at device_tree_address, 128 MiB. The firmware's own
    # placement, followkernel, puts it just after the device tree, which BL31 opens out in
    # place to Bl31::DTB_WINDOW to add its PSCI nodes, overwriting the archive's start.
    INITRAMFS_ADDRESS = 0x1000_0000
    # Where the sets are laid out.
    OUTPUT = 'build/linux-board'
    # The board runs natively; its run deadline is PeerBench's under 'native'.
    ACCEL = 'native'
    # The mini UART the firmware's enable_uart sets up, which the vendor's tree names
    # ttyS0; quiet, so the kernel's device messages do not land inside the program's BENCH
    # lines, as they did while USB and the card were probed; the performance governor, so
    # the CPUs hold the configured frequency (docs/design-bench.md, "Other systems on the
    # same Raspberry Pi 4"); and an immediate restart on a panic, so a failed boot returns
    # the board to the queue's next entry.
    COMMAND_LINE = 'console=ttyS0,115200 quiet cpufreq.default_governor=performance panic=-1'
    # The kernel's own address configuration on its wired interface, which the vendor's
    # kernel builds in (its IP-Config and DHCP/BOOTP messages), with the GENET's driver.
    DHCP = 'ip=dhcp'
    # What a set's guest is: its initramfs, the facts its record keeps, its kernel command
    # line and the seconds its /init waits for the run.
    Guest = Data.define(:initramfs, :subject, :command_line, :deadline_seconds)

    module_function

    # Whether Linux on the board runs benchmark name: erx_peer_bench has its counterpart
    # in a boot Linux's guest runs (LinuxGuest::BOOTS), or it is an Erlang run the board
    # form of Linux's Erlang guest runs.
    def runs?(name) = erlang?(name) || LinuxGuest::BOOTS.include?(PeerBench::BOOTS[name])

    def erlang?(name) = !LinuxErlangGuest.board_boot(name).nil?

    # The kernel command line of a run of benchmark name on the board's CPUs: the
    # program's arguments, or for an Erlang run the address by DHCP and the nodes'
    # scheduler count, the client's term being a file of its initramfs.
    def command_line(name)
      run = if erlang?(name) then [DHCP, LinuxErlangGuest.arguments(cpus: BoardRecord::CPUS)]
            else ['--', *PeerBench.arguments(name, cpus: BoardRecord::CPUS)]
            end
      [COMMAND_LINE, "maxcpus=#{BoardRecord::CPUS}", *run].join(' ')
    end

    # The set's layout, each name to its source path or BootPartition::Text; linux maps
    # the lock's ids to their fetched paths, firmware each firmware file's name to its
    # path. Pure.
    def plan(platform:, command_line:, linux:, initramfs:, bl31:, bl31_license:, firmware:)
      own = { BootPartition::KERNEL => linux.fetch(KERNEL), BootPartition::ARMSTUB => bl31,
              BootPartition::ARMSTUB_LICENSE => bl31_license,
              BootPartition::CONFIG => config(platform),
              BootPartition::CMDLINE => BootPartition::Text.new(command_line),
              File.basename(linux.fetch(TREE)) => linux.fetch(TREE),
              File.basename(linux.fetch(LICENSE)) => linux.fetch(LICENSE), INITRAMFS => initramfs }
      clash = own.keys & firmware.keys
      raise Error, "linux board: the firmware's #{clash.join(', ')} would replace a file of the set" unless clash.empty?

      own.merge(firmware)
    end

    # config.txt: erXos's bench sets' own for platform, for no overlay, and the firmware's
    # initramfs line, which loads INITRAMFS at INITRAMFS_ADDRESS and names it in the tree.
    def config(platform)
      BootPartition::ConfigPlan.new(platform: platform, overlays: [], build_kind: BuildKind::DEVELOPMENT,
                                    initramfs: BootPartition::Initramfs.new(file: INITRAMFS, address: INITRAMFS_ADDRESS))
    end

    # Lays the set of a run of benchmark name out into directory, an empty directory under
    # root, with its build record (BootPartition.write_set), which states what its
    # config.txt sets as erXos's sets' do: Linux's lock fetched, the
    # initramfs built, BL31 built and the firmware as deps.lock pins it. Answers the walk's
    # subject of it (BoardRun::Subject): no banner names Linux's boot, and the walk waits
    # for its end as long as /init waits for the program. An Erlang run needs the oracle's
    # install export, as the guest under QEMU does.
    def lay_out(root:, runner:, platform:, name:, directory:, compiler:, linker:, revision:)
      raise Error, "linux board: Linux's guest runs no counterpart of #{name}" unless runs?(name)
      lock = LinuxGuest.lock(root: root, runner: runner)
      with_guest(root: root, runner: runner, name: name) do |guest|
        pinned = BootPartition::FIRMWARE.map { |id| Dependencies.new(root: root, runner: runner).archive_for(id) }
        plan = plan(platform: platform, command_line: guest.command_line, initramfs: guest.initramfs,
                    linux: [KERNEL, TREE, LICENSE].to_h { |id| [id, lock.fetched_file(id)] },
                    firmware: pinned.to_h { |source, path| [source.fetch('filename'), path] },
                    bl31: Bl31.ensure(root: root, runner: runner, compiler: compiler, linker: linker),
                    bl31_license: Bl31.license(root: root, runner: runner))
        linux = guest.subject.merge('kernel' => LinuxGuest.pin_of(lock, KERNEL), 'tree' => LinuxGuest.pin_of(lock, TREE),
                                    'command_line' => guest.command_line)
        record = { 'source' => (revision && { 'commit' => revision.commit, 'dirty' => revision.dirty }),
                   'inputs' => { 'platform' => platform.name, 'firmware' => pinned.map(&:first),
                                 'bl31' => Bl31.record(root: root, compiler: compiler, linker: linker),
                                 'linux' => linux } }
        written = BootPartition.write_set(root: root, directory: directory, plan: plan, record: record)
        BoardRun::Subject.new(set: Netboot.boot_set(File.dirname(written.record), record: BootPartition::SET_RECORD),
                              record: written.record, identity: nil, deadline_seconds: guest.deadline_seconds, root_flags: nil)
      end
    end

    # Yields the Guest of a run of benchmark name and answers what the block does: Linux's
    # guest for a C run, or the Erlang guest's board form for an Erlang run, built in a
    # work directory removed once the block, which lays its initramfs into the set, is done.
    def with_guest(root:, runner:, name:)
      return yield c_guest(root: root, runner: runner, name: name) unless erlang?(name)

      Dir.mktmpdir("board-#{name}-", OutputDirectory.prepare(root: root, path: File.join(root, LinuxErlangGuest::OUTPUT))) do |work|
        yield erlang_guest(root: root, runner: runner, name: name, directory: work)
      end
    end

    # The Guest of Linux's guest for a C run of benchmark name.
    def c_guest(root:, runner:, name:)
      built = LinuxGuest.build(root: root, runner: runner, accel: ACCEL, benchmark: name, board: true)
      Guest.new(initramfs: built.fetch(:initrd), subject: built.fetch(:subject), command_line: command_line(name),
                deadline_seconds: LinuxGuest.deadline_seconds(ACCEL, benchmark: name))
    end

    # The Guest of the Erlang guest's board form for an Erlang run of benchmark name, built
    # in directory, which the set's layout no longer needs once it is written: the build's
    # initramfs with the client's term, whose facts the record keeps (run_subject).
    def erlang_guest(root:, runner:, name:, directory:)
      export = LinuxErlangGuest.find_export(root: root) or
        raise Error, "linux board: #{name} needs the oracle's install export: run `#{LinuxErlangGuest::INSTALL_COMMAND}`"
      boot = LinuxErlangGuest.board_boot(name)
      built = LinuxErlangGuest.build(root: root, runner: runner, export: export, directory: directory, boot: boot, board: true)
      guests = LinuxErlangGuest.guests(LinuxErlangGuest.board_asked(name), boot: boot, bindir: built.fetch(:bindir))
      initramfs = LinuxErlangGuest.run_initramfs(built.fetch(:initrd), guests: guests, path: File.join(directory, "run-#{INITRAMFS}"))
      Guest.new(initramfs: initramfs, subject: LinuxErlangGuest.run_subject(built.fetch(:subject), initramfs: initramfs, guests: guests),
                command_line: command_line(name),
                deadline_seconds: built.fetch(:deadline))
    end
  end
end
