# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'digest'
require 'tmpdir'
require_relative '../../tools/lib/erx/fiasco_inputs'
require_relative '../../tools/lib/erx/generated'

class FiascoInputsTest < Minitest::Test
  # A generated tree of a header and a source the roots name, made from the
  # file abi/erx_abi.txt as the real ABI files are, so a change to that file
  # alone changes build/gen.
  TRAP_GENERATOR = Erx::Generated::Generator.new(
    name: 'trap', code: {},
    plan: lambda do |root|
      bytes = File.binread(File.join(root, 'abi/erx_abi.txt'))
      # One file in each directory root of build/gen, and the file root there.
      files = Erx::CoreArchive::READ_DIRECTORIES.grep(%r{\A#{Erx::Generated::OUTPUT}/})
                                                .to_h { |dir| ["#{dir.delete_prefix("#{Erx::Generated::OUTPUT}/")}/fixture.h", "/* #{bytes} */\n"] }
      files['liberx/generated/abi_reader.c'] = "/* #{bytes} */\n"
      files['include/erx/core/abi_trap.h'] = "#define ERX_TRAP #{bytes}"
      Erx::GenerationPlan.new(files: files,
                              reads: { 'abi/erx_abi.txt' => Digest::SHA256.hexdigest(bytes) })
    end
  ).freeze

  def test_linked_build_ancestor_is_refused_before_creating_any_directory
    Dir.mktmpdir do |temporary|
      project = File.join(temporary, 'project')
      outside = File.join(temporary, 'outside')
      FileUtils.mkdir_p([project, outside])
      File.symlink(outside, File.join(project, 'build'))
      assert_raises(Erx::Error) { Erx::FiascoInputs.new(root: project).prepare }
      refute File.exist?(File.join(outside, 'fiasco'))
    end
  end

  def test_added_empty_directories_invalidate_the_snapshot
    with_inputs do |_root, _source, inputs, _record|
      FileUtils.mkdir_p(File.join(inputs.part('kernel'), 'unexpected-empty-directory'))
      assert_raises(Erx::Error) { inputs.verify }
    end
  end

  def test_linked_configuration_parent_is_not_a_source_root
    Dir.mktmpdir do |temporary|
      project = File.join(temporary, 'project')
      outside = File.join(temporary, 'outside')
      FileUtils.mkdir_p([File.join(project, 'fiasco'), File.join(outside, 'fiasco')])
      File.write(File.join(outside, 'fiasco/private-config'), 'outside data')
      File.symlink(outside, File.join(project, 'config'))
      error = assert_raises(Erx::Error) { Erx::FiascoInputs.new(root: project).prepare }
      assert_includes error.message, 'missing or linked Fiasco input: config/fiasco'
      refute File.exist?(File.join(project, 'build/fiasco/inputs'))
    end
  end

  def with_inputs
    Dir.mktmpdir('erx-inputs-') do |temporary|
      root = File.realpath(temporary)
      FileUtils.mkdir_p(File.join(root, 'fiasco/kernel/src'))
      FileUtils.mkdir_p(File.join(root, 'config/fiasco'))
      source = File.join(root, 'fiasco/kernel/src/banner.cpp')
      File.write(source, "// Modified by erXos\nint banner;\n")
      File.write(File.join(root, 'config/fiasco/kernel.defconfig'), 'CONFIG_ARM=y')
      # build/gen is the generated tree's, made by TRAP_GENERATOR.
      Erx::CoreArchive::READ_DIRECTORIES.grep_v(%r{\A#{Erx::Generated::OUTPUT}(/|\z)})
                                        .each { |directory| FileUtils.mkdir_p(File.join(root, directory)) }
      Erx::FiascoInputs::ERXOS_FILES.grep_v(%r{\A#{Erx::Generated::OUTPUT}/}).each do |file|
        FileUtils.mkdir_p(File.dirname(File.join(root, file)))
        File.write(File.join(root, file), "/* #{File.basename(file)} */\n")
      end
      FileUtils.mkdir_p([File.join(root, 'include/erx/core'), File.join(root, 'abi')])
      File.write(File.join(root, 'kernel/core/watchdog.c'), "int watchdog;\n")
      File.write(File.join(root, 'liberx/elf_plan.c'), "int erx_elf_plan;\n")
      File.write(File.join(root, 'liberx/image_plan.c'), "int erx_image_plan;\n")
      File.write(File.join(root, 'liberx/erx_funnel.c'), "int erx_funnel;\n")
      File.write(File.join(root, 'include/erx/core/watchdog.h'), "extern int watchdog;\n")
      File.write(File.join(root, 'abi/erx_abi.txt'), "1\n")
      # The tools' entry brings the generated tree up to date before any build.
      Erx::Generated.ensure(root: root, generators: [TRAP_GENERATOR])
      inputs = Erx::FiascoInputs.new(root: root, generators: [TRAP_GENERATOR])
      record = inputs.prepare
      yield root, source, inputs, record
    end
  end

  def test_current_is_the_rule_setup_and_the_packer_share
    with_inputs do |root, source, inputs, _record|
      assert Erx::FiascoInputs.current?(root: root, generators: [TRAP_GENERATOR])
      File.write(source, "// changed\nint banner;\n")
      refute Erx::FiascoInputs.current?(root: root, generators: [TRAP_GENERATOR])
      assert_raises(Erx::Error) { inputs.verify }
    end
  end

  # build/gen is a build input, so a change only to the file it is generated
  # from makes the recorded inputs stale even though no captured file changed
  # yet: verify brings the generated tree up to date first, for every caller.
  def test_a_change_to_a_generator_input_alone_makes_the_record_stale
    with_inputs do |root, _source, inputs, _record|
      File.write(File.join(root, 'abi/erx_abi.txt'), "2\n")
      refute Erx::FiascoInputs.current?(root: root, generators: [TRAP_GENERATOR])
      assert_raises(Erx::Error) { inputs.verify }
    end
  end

  def test_current_is_false_before_any_capture
    Dir.mktmpdir do |root|
      refute Erx::FiascoInputs.current?(root: File.realpath(root))
    end
  end

  def test_capture_is_read_only_and_records_the_bytes_that_were_copied
    with_inputs do |_root, source, inputs, record|
      captured = File.join(inputs.part('kernel'), 'src/banner.cpp')
      assert_equal File.binread(source), File.binread(captured)
      assert_equal 0, File.stat(captured).mode & 0o222
      assert_equal record, inputs.verify
      assert_equal record, inputs.prepare
    end
  end

  def test_verified_observations_read_only_the_captured_snapshot
    with_inputs do |root, source, inputs, _record|
      inputs.verify
      captured = File.join(inputs.part('kernel'), 'src/banner.cpp')
      bytes = inputs.read(captured)
      assert bytes.frozen?
      assert_equal Digest::SHA256.hexdigest(bytes), inputs.verified_hash(captured)
      assert_equal bytes.bytesize, inputs.observations.fetch('entries').fetch(captured).fetch('size')
      assert_raises(Erx::Error) { inputs.read(source) }
      assert_raises(Erx::Error) { inputs.authorize(File.join(root, 'unregistered')) }
    end
  end

  def test_repository_edit_keeps_old_capture_and_invalidates_the_record
    with_inputs do |_root, source, inputs, _record|
      captured = File.join(inputs.part('kernel'), 'src/banner.cpp')
      original = File.binread(captured)
      File.write(source, "// Modified by erXos\nint changed_banner;\n")
      assert_equal original, File.binread(captured)
      assert_raises(Erx::Error) { inputs.verify }
    end
  end

  def test_tampered_capture_is_rejected_instead_of_silently_recaptured
    with_inputs do |_root, _source, inputs, _record|
      captured = File.join(inputs.part('kernel'), 'src/banner.cpp')
      File.chmod(0o644, captured)
      File.write(captured, 'changed private source')
      assert_raises(Erx::Error) { inputs.verify }
      assert_raises(Erx::Error) { inputs.prepare }
    end
  end

  def test_a_later_build_captures_a_new_identity_for_repository_changes
    with_inputs do |_root, source, inputs, record|
      File.write(source, "// Modified by erXos\nint changed_banner;\n")
      changed = inputs.prepare
      refute_equal record.fetch('sha256'), changed.fetch('sha256')
      assert_equal changed, inputs.verify
    end
  end
  # The cores and their headers are the kernel's inputs alone: editing one
  # discards the kernel build's outputs and keeps the user build's.
  # The cores compile against the generated tree, so its headers are kernel inputs.
  def test_a_changed_generated_header_invalidates_the_kernel_build_alone
    with_inputs do |root, _source, inputs, record|
      File.write(File.join(root, 'abi/erx_abi.txt'), "2\n")
      Erx::Generated.ensure(root: root, generators: [TRAP_GENERATOR])
      changed = inputs.prepare
      refute_equal inputs.component_id(record, component: 'kernel'), inputs.component_id(changed, component: 'kernel')
      assert_equal inputs.component_id(record, component: 'users'), inputs.component_id(changed, component: 'users')
      assert_equal "#define ERX_TRAP 2\n", File.read(inputs.path('build/gen/include/erx/core/abi_trap.h'))
    end
  end

  def test_a_changed_core_header_invalidates_the_kernel_build_alone
    with_inputs do |root, _source, inputs, record|
      File.write(File.join(root, 'include/erx/core/watchdog.h'), "extern long watchdog;\n")
      changed = inputs.prepare
      refute_equal inputs.component_id(record, component: 'kernel'), inputs.component_id(changed, component: 'kernel')
      assert_equal inputs.component_id(record, component: 'users'), inputs.component_id(changed, component: 'users')
      assert_equal "extern long watchdog;\n", File.read(inputs.path('include/erx/core/watchdog.h'))
    end
  end

  def test_a_changed_core_invalidates_the_kernel_build
    with_inputs do |root, _source, inputs, record|
      File.write(File.join(root, 'kernel/core/watchdog.c'), "int watchdog = 1;\n")
      refute_equal inputs.component_id(record, component: 'kernel'), inputs.component_id(inputs.prepare, component: 'kernel')
    end
  end

  # The record holds what the cores' compiles read (CoreArchive), so an include
  # directory or source added to the recipe is captured with it, and a flag that
  # searched a directory outside the record would make the build read a file that
  # no record names.
  def test_the_record_follows_what_the_core_archive_reads
    captured = lambda do |path|
      Erx::FiascoInputs::ERXOS_ROOTS.any? { |root| path == root || path.start_with?(root + '/') }
    end
    archive = Erx::CoreArchive
    includes = archive::INCLUDE_DIRECTORIES.flat_map { |directory| ['-I', directory] }
    # Every other flag names no path, so no other argument makes the compile read one.
    assert_equal ['--no-default-config', *archive::TARGET_FLAGS, '-ffunction-sections', *includes], archive::FLAGS
    assert_equal %w[-mstrict-align], archive::BOOT_FLAGS
    [*archive::INCLUDE_DIRECTORIES, *archive::SOURCE_DIRECTORIES, *archive::BOOT_SOURCES].each do |path|
      assert captured.call(path), path
    end
    with_inputs do |root, _source, inputs, _record|
      outside = File.join(root, 'kernel/arch/aarch64/exception.c')
      File.write(outside, "int outside;\n")
      File.write(File.join(root, 'kernel/crypto/digest.h'), "int digest;\n")
      inputs.prepare
      refute File.exist?(File.join(inputs.tree, 'kernel/arch/aarch64/exception.c'))
      assert_equal "int digest;\n", File.read(inputs.path('kernel/crypto/digest.h'))
    end
  end

  # Provenance reads an imported file's ORIGIN.md beside it in the copy, so a
  # lone file root beside one would be attributed to erXos.
  def test_a_lone_input_beside_an_origin_record_is_refused
    with_inputs do |root, _source, inputs, _record|
      File.write(File.join(root, 'liberx/ORIGIN.md'), "# imported\n")
      error = assert_raises(Erx::Error) { inputs.prepare }
      assert_includes error.message, 'ORIGIN.md'
    end
  end

  # Of liberx the build reads only the sources the cores' archive compiles,
  # so instrumenting another of its files, capturing, and reverting the file
  # (git checkout) leaves the capture valid, and the private copy cannot
  # hold, nor the build read, a file the record does not name.
  def test_a_liberx_file_the_cores_do_not_compile_is_no_build_input
    with_inputs do |root, _source, inputs, _record|
      funnel = File.join(root, 'liberx/erx_funnel.c')
      File.write(funnel, "int erx_funnel; /* instrumentation */\n")
      record = inputs.prepare
      File.write(funnel, "int erx_funnel;\n")
      File.write(File.join(root, 'liberx/erx_new.c'), "int erx_new;\n")
      assert_equal record, inputs.verify
      refute File.exist?(File.join(inputs.tree, 'liberx/erx_funnel.c'))
      assert_equal "int erx_elf_plan;\n", File.read(inputs.path('liberx/elf_plan.c'))
    end
  end

  def test_a_changed_liberx_source_the_cores_compile_still_refuses
    with_inputs do |root, _source, inputs, record|
      File.write(File.join(root, 'liberx/image_plan.c'), "int erx_image_plan = 1;\n")
      error = assert_raises(Erx::Error) { inputs.verify }
      assert_includes error.message, 'differ from the recorded build inputs'
      changed = inputs.prepare
      refute_equal record.fetch('sha256'), changed.fetch('sha256')
      # make relinks bootstrap after the boot archive changes, so no build is discarded.
      %w[kernel users].each { |name| assert_equal inputs.component_id(record, component: name), inputs.component_id(changed, component: name) }
    end
  end

  def test_a_missing_liberx_source_is_refused
    with_inputs do |root, _source, inputs, _record|
      File.delete(File.join(root, 'liberx/elf_plan.c'))
      error = assert_raises(Erx::Error) { inputs.prepare }
      assert_includes error.message, 'liberx/elf_plan.c'
    end
  end
end
