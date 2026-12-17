# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'display_domain'
require_relative 'image_apps'
require_relative 'medium_boot'

module Erx
  # The boot every cell of the kiosk suite takes (tools/lib/erx/kiosk.rb, the kiosk's
  # cells; tools/lib/erx/app_cells.rb, the fixture apps' cells): packages on the
  # production image of the record's own machine (ProductionImage::Machine.development),
  # built from the board's own manifest, booted from its release medium with a display
  # under HVF, the harness playing the firmware (MediumBoot.slot). A subclass is one
  # suite part's runner; it answers each cell 'passed' or 'failed' (status), a failure's
  # reason in notes, and gives each boot the points from the command shell on.
  class AppBoot
    # The CPUs of a cell, unless the cell names others.
    CPUS = 1
    # Where a fixture package holds its own name, which its app reads to say whose session it is.
    PACKAGE = 'share/package'

    # The points of a cell that checks its boot at the command shell alone: shell, the
    # production checkpoints' last, verified by the block.
    def self.at_shell(shell, &check) = [shell.merge(verify: ->(_text) { check.call }).freeze]

    # shell_seconds is how much longer than the production checkpoints allow the command
    # shell's checkpoint waits, for the longest check a subclass's cells run there.
    def initialize(root:, shell_seconds:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                   compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), qemu: 'qemu-system-aarch64',
                   platform: Platform.development(root))
      @root = File.expand_path(root)
      @shell_seconds = shell_seconds
      @runner = runner
      @compiler = compiler
      @linker = linker
      @qemu = qemu
      # The cells boot the board's own manifest, so their machine is the record's own.
      @machine = ProductionImage::Machine.development(platform)
      @manifest = platform.manifest_source(@root)
      @notes = []
    end

    # Why each failed cell failed.
    def notes = @notes.dup.freeze

    private

    # 'passed' once the cell's block returns; 'failed' when it raises, its reason noted.
    def status(cell)
      yield
      'passed'
    rescue Error => e
      @notes << "#{cell}: #{e.message}"
      'failed'
    end

    # Packs the fixture packages apps (each answering name and declaration) of fixture
    # over sdk, sealed by the published package key as ImageApps.packed seals the kiosk,
    # and answers the directory and the packages. Each package's app directory is made
    # under work/CELL-apps (fixture_app) and holds its name at PACKAGE and files, a map
    # from a path in the app to its text.
    def packed(cell, apps, fixture:, work:, sdk:, files: {})
      directory = FileUtils.mkdir_p(File.join(work, "#{cell}-apps")).first
      made = apps.map { |app| fixture_app(app, fixture: fixture, work: directory, files: { PACKAGE => "#{app.name}\n" }.merge(files)) }
      packages = ImageApps.gather(made, into: FileUtils.mkdir_p(File.join(directory, 'packages')).first, sdk: sdk,
                                        signer: PackageKey.published, runner: @runner, root: @root, compiler: @compiler)
      [directory, packages]
    end

    # A fixture package's app directory under work for app of fixture: the fixture's lib/
    # copied, so the packer's ebin/ never lands in the source tree, the app's declaration
    # as app.txt, and files written at their paths in it.
    def fixture_app(app, fixture:, work:, files:)
      directory = FileUtils.mkdir_p(File.join(work, app.name)).first
      fixture = File.join(@root, fixture)
      FileUtils.cp_r(File.join(fixture, 'lib'), directory)
      FileUtils.cp(File.join(fixture, app.declaration), File.join(directory, AppPack::DECLARATION))
      files.each do |name, text|
        path = File.join(directory, name)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, text)
      end
      directory
    end

    # The kernel, built first when build is true.
    def kernel(jobs:, build:)
      Fiasco.new(root: @root, runner: @runner, compiler: @compiler).tap { |fiasco| fiasco.build(jobs: jobs) if build }
    end

    # The test program name, built from source with the program layer over musl's libc.a,
    # the one the runtime images link, at task.ld's fixed addresses, into
    # work/name, as a file of the domain release's bin/, as the display domain suite adds
    # its probe (DisplayDomain::Run#probe).
    def added_program(fiasco, work, name:, source:)
      Generated.ensure(root: @root)
      libc = NativeRuntime.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, fiasco: fiasco,
                               platform: @machine.platform).build.libc
      native = NativeRoot.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, platform: @machine.platform,
                              fiasco: fiasco)
      program = native.build_task_receipted(name: name, sources: [*NativeRoot::PROGRAM, source], directory: File.join(work, name),
                                            archives: [libc, CompilerRt.archive(root: @root, runner: @runner, compiler: @compiler)])
      codec = ABI::Codec.new(ABI::Generator.plan(root: @root).schema)
      ProductionImage::Added.new(entries: [ProductionImage.program_entry(name, program, codec: codec)].freeze,
                                 inputs: program.fetch(:inputs), imports: {}.freeze)
    end

    # Boots packages, those enable names enabled (by default every one), on the image's
    # release medium at cpus CPUs under HVF, built from
    # manifest, with nic and root's login key login_key (DevKey::Pair#public_line) when given, as a medium of kind (ProductionImage::MediumKind):
    # the development medium, or a test medium whose trust store adds its roots or whose
    # domain release adds its programs. The block is given the command shell's
    # checkpoint, its wait raised for the longest cell's checks, with the serial log's
    # path, the QMP socket and the cell's directory, and answers the points from the
    # shell on. usb, when not empty, is the devices on a qemu-xhci at the manifest's xhci
    # slot (PcieDomain.xhci), which share the display's QMP socket. command_line, when
    # given, is kernel words the boot's QEMU appends after the host link's (QemuPlan.kernel_line).
    def boot(cell, packages, fiasco, work, manifest: @manifest, kind: ProductionImage::MediumKind.development, nic: nil,
             login_key: nil, usb: [], cpus: CPUS, enable: packages.map(&:name), command_line: nil, &points)
      directory = OutputDirectory.prepare(root: @root, mode: 0o700, path: File.join(work, cell))
      production = ProductionImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, machine: @machine,
                                       fiasco: fiasco, login_key: login_key)
      apps = ImageApps.plan(packages, enable: enable, signers: [], local: false)
      built, written = production.build_medium(directory: File.join(directory, 'image'), manifest_source: manifest, apps: apps,
                                               kind: kind)
      socket = File.join(directory, 'qmp.sock')
      display = QemuPlan::Display.new(qmp_socket: socket)
      slot = MediumBoot.slot(written, built: built, runner: @runner, qemu: @qemu, machine: @machine, cpus: cpus, directory: directory,
                                      display: display)
      pcie = unless usb.empty?
               QemuPlan::Pcie.new(qmp_socket: socket, functions: { PcieDomain.xhci(@machine.platform).slot => 'qemu-xhci' },
                                  usb: usb)
             end
      Qemu.new(root: @root, runner: @runner, program: @qemu)
          .run(platform: @machine.platform, accel: 'hvf', cpus: cpus, image: slot.image, memory_mib: @machine.memory_mib,
               directory: File.join(directory, 'boot'), display: display, pcie: pcie, dtb: slot.tree, disks: slot.disks, nic: nic,
               command_line: command_line,
               checkpoints: checkpoints(built, slot.choice, manifest: manifest, cpus: cpus) { |shell| points.call(shell, File.join(directory, 'boot', 'serial.log'), socket, directory) })
    end

    # The production checkpoints of manifest, a test image's when built is one, with the
    # boot value's after the image's identity, and from the command shell on the points
    # the block answers for the shell's checkpoint, its wait raised by shell_seconds for
    # the longest cell's checks there.
    def checkpoints(built, choice, manifest:, cpus:)
      points = ProductionImage::Run.checkpoints(built, root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: cpus,
                                                manifest_source: manifest, memory_mib: @machine.memory_mib,
                                                test_image: built.test_code)
      at = points.index { |point| point.fetch(:name) == 'image-identity' }
      raise Error, 'the production checkpoints name no image-identity' unless at
      raise Error, 'the production checkpoints do not end at the shell' unless points.last.fetch(:name) == 'release-shell'

      shell = points.last
      [*points[0..at], MediumBoot.boot_value_checkpoint(choice), *points[(at + 1)...-1],
       *yield(shell.merge(seconds: shell.fetch(:seconds) + @shell_seconds).freeze)]
    end
  end
end
