# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'device_kinds'
require_relative 'gatt_decl'
require_relative 'pack_root'
require_relative 'elf_plan'
require_relative 'pack_wire'
require_relative 'boot_file'
require_relative 'manifest'
require_relative 'manifest_context'
require_relative 'abi'
require_relative 'pack_tools'
require_relative 'toolchain_provenance'

module Erx
  # A fixed native-root recipe, the archive of the QEMU suites' boot images (BootImage)
  # and of the structural pack tests. This produces a structural wire fixture,
  # never boot admission. The executable, source closure and full archive receive
  # their real checks; the root's startup and policy obligations are not checked.
  module StructuralPack
    # The native_domain image carries both ERTS images and a release, and the boot_image
    # suite's large image a filler that carries it past the native root's place.
    BUDGET = 128 * 1_048_576
    module_function

    # The release image the development manifest names, as ReleaseMedium.image describes
    # a built one: two blocks at the slot's images start, and their one tree block after
    # them.
    def images
      { 'release' => { 'kind' => 'erofs_image', 'extents' => [{ 'slot_offset' => 0, 'length' => 8192 }],
                       'tree' => { 'offset' => 8192, 'length' => 4096, 'salt' => '5a' * 32, 'root_hash' => 'a5' * 32 } } }
    end

    # The platform the structural manifest is admitted for: one CPU and one UART.
    def platform
      { 'name' => 'fixture', 'cpuset' => 1, 'console' => '/uart@0', 'hostlink' => '',
        'ram' => [[0, 1 << 30]], 'fiasco_reserve' => 64 << 20,
        'units' => [{ 'key' => 'uart0', 'devices' => [
          { 'selector' => 'dt', 'role' => 'uart', 'path' => '/uart@0', 'bridge' => '',
            'compatible' => 'arm,pl011', 'bus' => 0, 'device' => 0, 'function' => 0,
            'dma' => 'none', 'flags' => 0, 'dma_memory' => 0, 'placement_key' => 'uart0',
            'base' => 0, 'size' => 4096, 'line' => 33, 'clock' => 24_000_000 }
        ] }] }
    end

    # The image row of each executable of archive_arguments' archive: one fixed rx
    # segment.
    def image(codec)
      { 'magic' => codec.constant('image_magic'), 'version' => codec.constant('image_version'),
        'abi_version' => codec.abi_version, 'flags' => codec.member('image_flags', 'fixed'),
        'span' => 4096, 'fixed_base' => 65536, 'entry' => 0, 'phdr_offset' => 0,
        'phnum' => 1, 'base_alignment' => 4096,
        'segments' => [{ 'file_offset' => 4096, 'mem_offset' => 0, 'file_size' => 64,
                         'mem_size' => 64, 'prot' => codec.member('prot', 'rx'), 'flags' => 0 }] }
    end

    # The arguments of a Manifest::Context over a structural archive of the domain
    # release, with a boot script for each of boots and one library file, then
    # runtimes/emu and runtimes/jit, then system/, the order the archive's sorted paths
    # take, with its artifacts named as ProductionImage.artifacts names them, and the
    # device kinds and GATT services of the tree at root. Each boot script names the
    # release's whole run and starts the client side of the display, which property 18
    # asks of every script a display's grant holder boots. No file of it is built: it is
    # what the manifest check reads of an archive, for a unit test, and for a harness's
    # edit that asks the check what a manifest holds before its image is built
    # (Manifest::Edit.rooted); the image's own pack then checks the real archive.
    def archive_arguments(codec, root:, boots:)
      system = codec.member('entry_flags', 'system')
      ordinary = codec.member('entry_kind', 'file')
      executable = codec.member('entry_kind', 'image')
      domains = [*boots.sort.map { |name| "bin/#{name}.boot" }, 'lib/kernel.beam'].map do |file|
        path = "domains/erxos/#{file}"
        { 'path' => path, 'kind' => ordinary, 'flags' => 0,
          'source' => { 'kind' => 'artifact', 'id' => path, 'sha256' => Digest::SHA256.hexdigest(path) } }
      end
      catalog = [
        *domains,
        { 'path' => 'runtimes/emu', 'kind' => executable, 'flags' => 0,
          'source' => { 'kind' => 'artifact', 'id' => 'domain-runtime', 'sha256' => 'd' * 64 }, 'image' => image(codec) },
        { 'path' => 'runtimes/jit', 'kind' => executable, 'flags' => 0,
          'source' => { 'kind' => 'artifact', 'id' => 'jit-runtime', 'sha256' => 'e' * 64 }, 'image' => image(codec) },
        { 'path' => 'system/NOTICES', 'kind' => ordinary, 'flags' => system,
          'source' => { 'kind' => 'generated', 'producer' => 'notices' } },
        { 'path' => 'system/manifest', 'kind' => ordinary, 'flags' => system,
          'source' => { 'kind' => 'generated', 'producer' => 'manifest' } },
        { 'path' => 'system/root', 'kind' => executable, 'flags' => system,
          'source' => { 'kind' => 'artifact', 'id' => 'root', 'sha256' => 'a' * 64 }, 'image' => image(codec) }
      ]
      paths = catalog.map { |row| row.fetch('path') }
      runs = boots.to_h do |name|
        [name, { 'kind' => 'release', 'entry' => 0, 'files' => domains.size, 'started' => DomainStartup::DISPLAY_CLIENT }]
      end
      entry = paths.index('system/root')
      { build_kind: 'development', platform: platform, root_entry: entry,
        artifacts: { 'root' => { 'kind' => 'executable', 'entry' => entry },
                     'emu' => { 'kind' => 'executable', 'entry' => paths.index('runtimes/emu') },
                     'jit' => { 'kind' => 'executable', 'entry' => paths.index('runtimes/jit') } }.merge(runs, images),
        catalog: catalog,
        provenance: [{ 'path' => 'fixture/root.c', 'sha256' => 'a' * 64, 'license' => 'BSD-2-Clause', 'evidence' => 'fixture',
                       'status' => 'permanent', 'notice' => "original\xffnotice".b }],
        device_kinds: DeviceKinds.context_rows(root), gatt_services: GattDecl.services(root: root, schema: codec.schema) }
    end

    # extra_files are further entries, { path:, snapshot: }, which the wire format
    # carries and the manifest's catalog binds like any other: file entries, or
    # image entries planned as the root's is when the file says image: true, or
    # program entries, planned and kept whole, when it says program: true.
    # first_stage is the path of the first stage the single boot file starts with.
    def build(root:, directory:, codec:, runner:, tools:, compiler:, linker:, external:, first_stage:, extra_files: [])
      directory = Erx::OutputDirectory.prepare(root: root, path: directory)
      raise Erx::Error, 'structural fixture build requires a clean directory' unless Dir.empty?(directory)
      native = PackRoot.build(root: root, directory: File.join(directory, 'native'),
                              codec: codec, runner: runner, compiler: compiler, linker: linker)
      planner = Erx::ElfPlanner.new(helper: tools.fetch('planner'), runner: runner, codec: codec)
      plan = planner.call(native.fetch('artifact'), budget: BUDGET)
      resolver = Erx::PackProvenance.new(root: root, catalog: native.fetch('catalog'), external: external, runner: runner)
      provenance = resolver.resolve(receipt: native.fetch('receipt'), artifact: native.fetch('artifact'),
                                    build_kind: 'development', notice_budget: BUDGET)
      writer = Erx::PackWire.new(codec: codec, hasher: Erx::PackHasher.new(helper: tools.fetch('hasher'), runner: runner))
      system = codec.member('entry_flags', 'system')
      ordinary = codec.member('entry_kind', 'file')
      rows = [
        { 'path' => 'system/NOTICES', 'kind' => ordinary, 'flags' => system,
          'source' => { 'kind' => 'generated', 'producer' => 'notices' } },
        { 'path' => codec.fixed_bytes('system_manifest_path'), 'kind' => ordinary, 'flags' => system,
          'source' => { 'kind' => 'generated', 'producer' => 'manifest' } },
        { 'path' => 'system/root', 'kind' => codec.member('entry_kind', 'image'), 'flags' => system,
          'source' => { 'kind' => 'artifact', 'id' => 'root',
                        'sha256' => Digest::SHA256.file(native.fetch('artifact')).hexdigest },
          'image' => writer.image_manifest(plan) }
      ]
      rows += extra_files.map { |file| extra_row(file, planner: planner, writer: writer, codec: codec) }
      rows = rows.sort_by { |row| row.fetch('path').b }
      root_entry = rows.index { |row| row.fetch('path') == 'system/root' }
      context = Erx::Manifest::Context.new(build_kind: 'development', platform: platform,
                                           catalog: rows.map { |row| row.reject { |key, _| %w[snapshot size plan].include?(key) } },
                                           root_entry: root_entry,
                                           artifacts: { 'root' => { 'kind' => 'executable', 'entry' => root_entry } }.merge(images),
                                           provenance: provenance, device_kinds: Erx::DeviceKinds.context_rows(root),
                                           gatt_services: Erx::GattDecl.services(root: root, schema: codec.schema))
      source = File.binread(File.join(root, 'test/fixtures/manifest_empty.txt'))
      structural = Erx::Manifest.admit(source: source, codec: codec, context: context)
      manifest_path = File.join(directory, 'manifest.bin')
      notices_path = File.join(directory, 'NOTICES')
      File.binwrite(manifest_path, structural.bytes)
      File.binwrite(notices_path, resolver.notices(provenance, budget: BUDGET))
      rows = rows.map do |row|
        if row.key?('snapshot')
          row
        elsif row.fetch('kind') == codec.member('entry_kind', 'image')
          row.merge('snapshot' => native.fetch('artifact'), 'size' => plan.fetch('output_size'), 'plan' => plan)
        else
          snapshot = row.fetch('source').fetch('producer') == 'manifest' ? manifest_path : notices_path
          row.merge('snapshot' => snapshot, 'size' => File.size(snapshot))
        end
      end
      output_path = File.join(directory, 'structural.erxpack')
      File.open(output_path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |output|
        writer.write(rows: rows, root_entry: root_entry, build_kind: 'development', output: output, budget: BUDGET)
        output.flush
        output.fsync
      end
      checked = tools.fetch('checker').run([output_path], runner: runner, name: 'check-structural-pack', deadline: 30)
      unless File.binread(checked.fetch('log')) == "ok #{rows.size}\n"
        raise Erx::Error, 'structural checker did not report the expected entry count'
      end
      first_stage_path = File.join(directory, 'first-stage')
      single_path = File.join(directory, 'structural.boot')
      stage = File.binread(first_stage)
      File.binwrite(first_stage_path, stage)
      # A test image's first stage has no receipt: what it boots is the copy taken here.
      Erx::BootFile.write(codec: codec, first_stage: first_stage_path, first_stage_sha256: Digest::SHA256.hexdigest(stage),
                          archive: output_path, output: single_path, output_root: root)
      report = { 'kind' => 'structural_test_fixture', 'path' => output_path, 'single_path' => single_path,
                 'single_sha256' => Digest::SHA256.file(single_path).hexdigest,
                 'sha256' => Digest::SHA256.file(output_path).hexdigest, 'size' => File.size(output_path),
                 'entries' => rows.size,
                 'manifest_sha256' => Digest::SHA256.hexdigest(structural.bytes),
                 'configuration_sha256' => Digest::SHA256.hexdigest(source),
                 'manifest' => structural.report }
      File.write(File.join(directory, 'fixture-result.json'), JSON.pretty_generate(report) + "\n")
      { 'report' => report.freeze, 'context' => context, 'manifest_source' => source.freeze,
        'native' => native, 'provenance' => provenance, 'rows' => rows.freeze }.freeze
    end

    def extra_row(file, planner:, writer:, codec:)
      snapshot = file.fetch(:snapshot)
      row = { 'path' => file.fetch(:path), 'kind' => codec.member('entry_kind', 'file'), 'flags' => 0, 'snapshot' => snapshot,
              'size' => File.size(snapshot),
              'source' => { 'kind' => 'artifact', 'id' => file.fetch(:path), 'sha256' => Digest::SHA256.file(snapshot).hexdigest } }
      if file.fetch(:program, false)
        ElfPlanner.task!(planner.call(snapshot, budget: BUDGET), codec: codec)
        return row.merge('kind' => codec.member('entry_kind', 'program'))
      end
      return row unless file.fetch(:image, false)

      # As Pack#image_manifest does, the JIT mark goes into the manifest only; the plan stays the planner's.
      plan = planner.call(snapshot, budget: BUDGET)
      jit = file.fetch(:jit, false) ? codec.member('image_flags', 'jit') : 0
      manifest = writer.image_manifest(plan.merge('flags' => plan.fetch('flags') | jit))
      row.merge('kind' => codec.member('entry_kind', 'image'), 'size' => plan.fetch('output_size'), 'plan' => plan,
                'image' => manifest)
    end
  end
end
