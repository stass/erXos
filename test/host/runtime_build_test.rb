# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/origin'
require_relative '../../tools/lib/erx/runtime'

# What `tools/erx build runtime` decides, with OTP's configure and make replaced
# by a runner that records them. Each case is a way an edit could fail to reach
# the runtime while the build still says it built.
class RuntimeBuildTest < Minitest::Test
  Runtime = Erx::Runtime
  ErlangApps = Erx::ErlangApps

  # Stands in for every subprocess: rsync copies with file times, as -a does, the
  # preloaded make compiles as make would (make_preloaded), the emulator's make
  # embeds what erts/ebin holds and leaves an executable, xref of the serving set
  # answers with serving_reached in its log, and each step's name is recorded.
  class RecordingRunner
    # The directories each application's make ran in, in order, those whose ../ebin
    # was missing when it ran, the preloaded sources the copy held when the
    # preloaded make ran, and the beams erts/ebin held when the emulator's make ran.
    attr_reader :steps, :relinked, :options, :directories, :missing_ebins, :argvs, :preloaded_sources, :embedded
    attr_accessor :fail_step, :link_leaves_nothing, :serving_reached

    def initialize(output, log_dir:)
      @output = output
      @log_dir = log_dir
      @steps = []
      @options = {}
      @directories = []
      @missing_ebins = []
      @argvs = {}
    end

    def run(argv, name:, **options)
      @steps << name
      @options[name] = options
      @argvs[name] = argv
      record_application(argv[argv.index('-C') + 1]) if argv.first == 'gmake' &&
                                                            !%w[runtime-emulator runtime-preloaded].include?(name)
      raise Erx::Error, "#{name} failed" if name == fail_step

      case name
      when 'runtime-copy', 'runtime-copy-generated' then FileUtils.cp_r("#{argv[-2]}.", argv[-1], preserve: true)
      when 'runtime-preloaded' then make_preloaded(options.fetch(:env).fetch('ERX_GEN'))
      when 'runtime-emulator' then make_emulator
      when 'serving-set' then serving_log
      end
    end

    private

    def record_application(directory)
      @directories << directory
      @missing_ebins << directory unless File.directory?(File.join(@output.root, File.dirname(directory), 'ebin'))
    end

    # As erl prints xref's answer: one line per module reached.
    def serving_log
      log = File.join(@log_dir, 'serving-set.log')
      FileUtils.mkdir_p(@log_dir)
      File.write(log, serving_reached.map { |name| "module #{name}\n" }.join)
      { 'log' => log }
    end

    # OTP's beam rule (make/otp.mk.in): a beam is compiled when it is missing or older
    # than its .erl, its one prerequisite, and holds its source and the generated
    # header the source includes, read where the build's ERX_GEN names it.
    def make_preloaded(generated)
      sources = File.join(@output.root, 'erts/preloaded/src')
      ebin = File.join(@output.root, 'erts/ebin')
      header = File.join(generated, HEADER)
      @preloaded_sources = Dir.glob('*.erl', base: sources).sort
      FileUtils.mkdir_p(ebin)
      @preloaded_sources.each do |source|
        erl = File.join(sources, source)
        beam = File.join(ebin, "#{File.basename(source, '.erl')}.beam")
        next if File.exist?(beam) && File.mtime(beam) >= File.mtime(erl)

        File.write(beam, File.read(erl) + (File.file?(header) ? File.read(header) : ''))
      end
    end

    # As the emulator's makefile behaves: it embeds the preloaded beams, beam.smp is
    # copied from beam.emu when beam.emu exists, and an empty .SECONDARY makes a missing
    # beam.emu no reason to link while beam.smp exists. So only with both gone does a
    # link happen.
    def make_emulator
      ebin = File.join(@output.root, 'erts/ebin')
      @embedded = Dir.glob('*.beam', base: ebin).sort.to_h { |beam| [beam, File.read(File.join(ebin, beam))] }
      primary = File.join(File.dirname(@output.beam), 'beam.smp')
      @relinked = !File.exist?(@output.beam) && !File.exist?(primary)
      return if link_leaves_nothing

      FileUtils.mkdir_p(File.dirname(@output.beam))
      File.write(@output.beam, '') if @relinked
      FileUtils.cp(@output.beam, primary) unless File.exist?(primary)
    end
  end

  # What the stand-in xref reaches and the serving module keeps.
  SERVING_LIST = %w[binary erx_fs erx_ramfs].freeze

  class FakeOracle
    def verify(_flavour) = {}
    def erl_path(_flavour) = '/nonexistent/bin/erl'
  end

  # Stands in for Erx::Generated: ensure makes build/gen hold exactly files, paths
  # relative to it, and a stamp naming stamp_code, and counts its calls.
  class FakeGenerated
    attr_accessor :files, :stamp_code
    attr_reader :calls

    def initialize
      @files = {}
      @stamp_code = 'one'
      @calls = 0
    end

    def ensure(root:)
      @calls += 1
      output = File.join(root, Erx::Generated::OUTPUT)
      FileUtils.rm_rf(output)
      files.merge(Erx::Generated::STAMP => stamp_code).each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(output, path)))
        File.write(File.join(output, path), text)
      end
    end
  end

  GRAMMAR = 'erts/preloaded/src/erx_9p_grammar.erl'
  # The generated header that preloaded modules such as prim_file include.
  HEADER = 'erlang/apps/erx/include/generated/erx_abi.hrl'
  # The checkout itself, whose emulator and preloaded makefiles one case reads.
  TREE = File.expand_path('../..', __dir__)

  def setup
    skip Erx::Runtime::HOST_RULE unless Erx::Runtime.host_supported?

    @root = File.realpath(Dir.mktmpdir('erx-runtime-build-'))
    @sdk = '/sdk/one'
    %w[configure erts/configure make/configure erts/emulator/Makefile.in erts/config.h.in erts/autoconf/config.sub
       otp_only.c OTP_VERSION].each { |path| write_otp(path, 'stock') }
    write_otp(Runtime::XCOMP_FILE, 'stock')
    # The table of BIFs the build reads to check the preloaded beams' calls (PreloadCalls).
    write_otp(Erx::PreloadCalls::BIF_TABLE, "bif erlang:halt/0\n")
    Runtime::LIBERX_SOURCES.each { |path| write_tree(path, 'stock') }
    # erXos's applications, test-only ones included, each with its resource file and no
    # modules: the build refuses a tree without them, and the recording runner compiles
    # nothing.
    [*ErlangApps::APPLICATIONS, *ErlangApps::TEST_ONLY].each do |application|
      write_tree(File.join(ErlangApps.source(application), 'src', "#{application}.app.src"),
                 "{application, #{application}, [{modules, []}]}.\n")
    end
    write_otp('erts/preloaded/src/preloaded.mk', "PRE_LOADED_ERL_MODULES = \\\n\tinit \\\n\terlang\n\n" \
                                              "PRE_LOADED_BEAM_MODULES = \\\n\tprim_eval\n")
    @generated = FakeGenerated.new
    @generated.files = { File.join('otp', GRAMMAR) => 'generated' }
    @output = Runtime.output(root: @root)
    @runner = RecordingRunner.new(@output, log_dir: File.join(@root, 'logs'))
    # What xref answers: the list, preloaded modules and the name of a fun call, which the
    # build leaves out.
    @runner.serving_reached = [*SERVING_LIST, 'erlang', 'prim_eval', Erx::ServingSet::FUN_CALL].shuffle(random: Random.new(1))
  end

  def teardown
    FileUtils.remove_entry(@root) if @root
  end

  def write_tree(path, text)
    full = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, text)
  end

  def write_otp(path, text) = write_tree(File.join('otp', path), text)

  def build
    @runner.steps.clear
    Runtime.new(root: @root, runner: @runner, oracle: FakeOracle.new, sdk_root: @sdk, generated: @generated).build
  end

  def check_current = Runtime.check_current(root: @root, generated: @generated)

  def configured? = @runner.steps.include?('runtime-configure')

  # The build reads xref's answer back from the step's log, as every step runs, and
  # derives the serving module from it: the source in the build tree lists the modules
  # reached, less the preloaded ones and the fun call, it is compiled into erx_files and
  # erx_files' application file lists it. The tree holds no copy of the list.
  def serving_modules
    File.read(Erx::ServingSet.source(otp: @output.root))[/^modules\(\) ->\n\s*\[([^\]]*)\]\./m, 1].split(',').map(&:strip)
  end

  def test_the_build_derives_the_serving_module_from_what_xref_reaches
    build
    assert_includes @runner.steps, 'serving-set'
    assert_equal Erx::Oracle::CLEAN_ERLANG_ENV, @runner.options.fetch('serving-set').fetch(:env)
    assert_includes @runner.steps, 'erlang-app-erx_ramfs_serving'
    assert_equal SERVING_LIST, serving_modules
    assert_includes @runner.argvs.fetch('erlang-app-erx_ramfs_serving'), Erx::ServingSet.source(otp: @output.root)
    listed = Erx::ErlangApps.modules_of(File.read(File.join(@output.root, 'lib/erx_files/ebin/erx_files.app')), label: 'erx_files.app')
    assert_equal ['erx_ramfs_serving'], listed
    refute_path_exists File.join(TREE, 'erlang/apps/erx_files/src/erx_ramfs_serving.erl')

    @runner.serving_reached += ['ets']
    build
    assert_equal [*SERVING_LIST, 'ets'].sort, serving_modules
  end

  # design-runtime.md keeps runtime_tools, so dbg is built with kernel, stdlib and
  # compiler; only its Erlang is, since its c_src holds drivers the design does not ship.
  def test_the_build_makes_runtime_tools_erlang_only
    build
    assert_includes @runner.steps, 'runtime-runtime_tools-src'
    assert_equal [*%w[kernel stdlib compiler runtime_tools asn1 crypto].map { |application| "lib/#{application}/src" },
                  'lib/public_key/asn1', 'lib/public_key/src', 'lib/ssh/src', 'lib/ssl/src', 'lib/inets/src'],
                 @runner.directories
  end

  # asn1 ships its run-time module alone (docs/design-crypto.md, "OTP's applications"):
  # its make is told to build none of the ASN.1 compiler's modules; crypto's is not.
  def test_the_build_makes_asn1_run_time_module_only
    build
    assert_includes @runner.argvs.fetch('runtime-asn1-src'), 'CT_MODULES='
    refute_includes @runner.argvs.fetch('runtime-crypto-src'), 'CT_MODULES='
  end

  # public_key's make generates the Erlang of its ASN.1 modules on the host, first in its
  # asn1 and then in its src, each told ERL_DETERMINISTIC=yes so that no directory reaches
  # a generated module (public_key_generation_test checks the bytes). A second build keeps
  # the beam of a module generated from a specification while the copy holds the Erlang
  # generated from it, and removes it once that Erlang is gone, as make would otherwise
  # find the beam current and generate neither the Erlang nor the headers beside it.
  def test_public_key_generates_its_asn1_modules_deterministically
    %w[DSS.asn1 OTP-PKIX.asn1 PKCS5v2-0.asn1].each { |name| write_otp("lib/public_key/asn1/#{name}", 'spec') }
    write_otp('lib/public_key/asn1/PKCS-FRAME.set.asn', "%% a set\n\nPKCS5v2-0.asn1\n")
    build
    %w[runtime-public_key-asn1 runtime-public_key-src].each do |step|
      assert_includes @runner.argvs.fetch(step), 'ERL_DETERMINISTIC=yes', step
    end
    application = File.join(@output.root, 'lib/public_key')
    FileUtils.mkdir_p(File.join(application, 'src'))
    %w[DSS PKCS-FRAME].each { |name| File.write(File.join(application, 'src', "#{name}.erl"), 'generated') }
    beams = %w[DSS.beam OTP-PKIX.beam PKCS-FRAME.beam stale.beam]
    beams.each { |beam| File.write(File.join(application, 'ebin', beam), 'beam') }
    build
    assert_equal %w[DSS.beam PKCS-FRAME.beam], Dir.glob('*.beam', base: File.join(application, 'ebin')).sort
  end

  # An application's make writes into ../ebin without creating it, and otp/ tracks none.
  def test_each_application_make_finds_its_ebin
    build
    assert_empty @runner.missing_ebins
  end

  # The emulator embeds the preloaded modules, so their own make compiles them before
  # the emulator's make runs, from a copy that already holds the generated grammar.
  def test_the_preloaded_modules_are_compiled_before_the_emulator_embeds_them
    build
    assert_equal ['gmake', '-j4', '-C', 'erts/preloaded/src', 'opt', "TARGET=#{Runtime::TARGET}"],
                 @runner.argvs.fetch('runtime-preloaded')
    assert_operator @runner.steps.index('runtime-preloaded'), :<, @runner.steps.index('runtime-emulator')
    assert_includes @runner.preloaded_sources, File.basename(GRAMMAR)
  end

  # Every beam the emulator embeds, and every module erts.app names, is one the
  # preloaded make compiles: the emulator's PRELOAD_BEAM and the preloaded
  # Makefile's APP_MODULES both expand preloaded.mk's one list, here evaluated by
  # make itself. EBIN is erts/ebin, so with erts/ebin kept out of the copy (the
  # next two cases) nothing else is embedded.
  def test_the_emulator_and_erts_app_expand_the_one_preload_list
    otp = File.join(TREE, 'otp')
    emulator = File.read(File.join(otp, 'erts/emulator/Makefile.in'))
    preloaded = File.read(File.join(otp, 'erts/preloaded/src/Makefile'))
    assert_equal '../../ebin', preloaded[/^EBIN=(.*)$/, 1]
    makefile = ["ERL_TOP=#{otp}", emulator[%r{^include \$\(ERL_TOP\)/erts/preloaded/src/preloaded\.mk\nPRELOAD_BEAM = .*$}],
                preloaded[/^empty=\ncomma= ,\nAPP_MODULES= .*$/],
                "show:\n\t@echo '$(PRELOAD_BEAM)'\n\t@echo '$(APP_MODULES)'\n"].join("\n")
    out, status = Open3.capture2('gmake', '-s', '-f', '-', 'show', stdin_data: makefile)
    assert status.success?, out
    beams, modules = out.lines.map(&:chomp)
    names = Erx::ServingSet.preloaded(root: TREE)
    assert_equal names.map { |name| "#{otp}/erts/ebin/#{name}.beam" }, beams.split
    assert_equal names.join(','), modules
  end

  # A preloaded beam's one make prerequisite is its .erl, so a change to a generated
  # header it includes, and to nothing else, must still reach the beam the emulator embeds.
  def test_a_change_to_a_generated_header_alone_reaches_the_embedded_beams
    write_otp('erts/preloaded/src/prim_file.erl', "-include(\"generated/erx_abi.hrl\").\n")
    @generated.files = @generated.files.merge(HEADER => "-define(ONE, 1).\n")
    build
    assert_includes @runner.embedded.fetch('prim_file.beam'), 'ONE'
    @generated.files = @generated.files.merge(HEADER => "-define(TWO, 2).\n")
    build
    assert_includes @runner.embedded.fetch('prim_file.beam'), 'TWO'
  end

  # The emulator's dependency files are computed again on every build because each
  # names preload.c, which names the preloaded beams the build compiles again, so a
  # header a source starts to include, generated or not, becomes its object's
  # prerequisite at the next build.
  def test_the_emulator_dependency_files_follow_the_preloaded_beams
    makefile = File.read(File.join(TREE, 'otp/erts/emulator/Makefile.in'))
    rules = makefile.scan(%r{^\$\(TTF_DIR\)/(\w+)\.depend\.mk: (.*)$})
    assert_operator rules.size, :>=, 9
    rules.each { |name, prerequisites| assert_includes prerequisites.split, '$(PRELOAD_SRC)', name }
    assert_match(/^\$\(PRELOAD_SRC\): \$\(PRELOAD_BEAM\) /, makefile)
    assert_match(%r{^-include \$\(TTF_DIR\)/depend\.mk$}, makefile, 'make remakes an included makefile first')
  end

  # erts/ebin holds only what this build's preloaded make wrote: no beam of a module
  # that has since left erts/preloaded/src, for whatever reads the directory.
  def test_erts_ebin_holds_no_beam_of_an_earlier_build
    write_otp('erts/preloaded/src/gone.erl', "-module(gone).\n")
    build
    assert_includes @runner.embedded.keys, 'gone.beam'
    FileUtils.rm_f(File.join(@root, 'otp/erts/preloaded/src/gone.erl'))
    build
    refute_includes @runner.embedded.keys, 'gone.beam'
  end

  # A beam in the copy could stay newer than its source, and make would keep it over a
  # source edit, embed it or ship it. So otp/ORIGIN.md lists every directory of the
  # build's beams and boot scripts among its exclusions, and make check's origin check
  # refuses any file under one.
  def test_the_origin_record_excludes_every_build_output_directory
    excluded = Erx::Origin.new(root: File.join(TREE, 'otp')).inventory.fetch('exclusions').map { |entry| entry.fetch('path') }
    assert_empty Runtime::BUILD_OUTPUTS - excluded
    assert_includes Runtime::BUILD_OUTPUTS, 'erts/ebin'
  end

  # The copy takes nothing from those directories either, so a stray file there, such as
  # the output of a make run inside otp/, never reaches the build.
  def test_the_copy_takes_nothing_from_a_build_output_directory
    build
    assert_equal Runtime::BUILD_OUTPUTS.map { |path| "--exclude=/#{path}/" },
                 @runner.argvs.fetch('runtime-copy').grep(/\A--exclude=/)
  end

  def test_a_second_build_of_the_same_tree_does_not_configure_again
    build
    assert configured?
    build
    refute configured?
  end

  # The makefile make runs is configure's output, so an edit to what configure reads
  # reaches the build only through configure.
  def test_every_template_of_configure_configures_again
    %w[erts/emulator/Makefile.in erts/config.h.in erts/autoconf/config.sub erts/configure OTP_VERSION].each do |path|
      build
      write_otp(path, "changed #{path}")
      build
      assert configured?, "#{path} changed and configure did not run"
    end
  end

  # OTP's makefiles ask for configure again when a template is newer than the makefile
  # configure made from it, and the copy carries otp/'s file times. A checkout that
  # writes a template again with the same bytes, as a rebase does, leaves the stamp
  # alone, so the configured copy stays, and its templates must stay older than what
  # configure wrote. A time ahead of the clock stands in for the checkout.
  def test_a_template_written_again_with_the_same_bytes_stays_older_than_configure
    later = Time.now + 3600
    FileUtils.touch(File.join(@root, 'otp/erts/config.h.in'), mtime: later)
    build
    assert configured?
    FileUtils.touch(File.join(@root, 'otp/erts/emulator/Makefile.in'), mtime: later)
    build
    refute configured?
    configured_at = File.mtime(File.join(@output.root, '.erx-configured'))
    %w[erts/config.h.in erts/emulator/Makefile.in].each do |path|
      assert_operator File.mtime(File.join(@output.root, path)), :<, configured_at, "make would ask to configure #{path} again"
    end
  end

  def test_the_cross_file_and_the_sdk_configure_again
    build
    write_otp(Runtime::XCOMP_FILE, 'changed')
    build
    assert configured?
    @sdk = '/sdk/two'
    build
    assert configured?
  end

  def test_a_source_edit_is_copied_without_configuring
    build
    write_otp('otp_only.c', 'changed')
    build
    refute configured?
    assert_equal 'changed', File.read(File.join(@output.root, 'otp_only.c'))
  end

  def test_a_file_that_left_otp_leaves_the_copy
    build
    FileUtils.rm(File.join(@root, 'otp/otp_only.c'))
    build
    refute_path_exists File.join(@output.root, 'otp_only.c')
  end

  # The archive reaches the link through LIBS, which is no make dependency.
  def test_each_build_relinks_so_liberx_reaches_the_executable
    build
    assert_path_exists @output.beam
    build
    assert_includes @runner.steps, 'runtime-emulator'
    assert @runner.relinked, 'the old executables would have satisfied make'
    assert_path_exists @output.beam
  end

  def test_a_link_that_leaves_no_executable_is_a_failed_build
    build
    @runner.link_leaves_nothing = true
    error = assert_raises(Erx::Error) { build }
    assert_match(/no #{Regexp.escape(@output.beam)}/, error.message)
    refute_path_exists Runtime.record_path(@output)
  end

  def test_a_copy_removed_by_hand_configures_again
    build
    FileUtils.rm_rf(@output.root)
    build
    assert configured?
  end

  def test_a_failed_configure_runs_again
    @runner.fail_step = 'runtime-configure'
    assert_raises(Erx::Error) { build }
    @runner.fail_step = nil
    build
    assert configured?
  end

  def test_the_record_says_whether_the_build_matches_the_tree
    assert_match(/not built/, assert_raises(Erx::Error) { check_current }.message)
    build
    check_current
    write_otp('otp_only.c', 'changed')
    assert_match(/stale/, assert_raises(Erx::Error) { check_current }.message)
    build
    check_current
    write_tree(Runtime::LIBERX_SOURCES.first, 'changed')
    assert_match(/stale/, assert_raises(Erx::Error) { check_current }.message)
  end

  # The generated tree's otp/ joins otp/'s copy, and the generated tree is
  # current before anything reads it.
  def test_the_generated_otp_files_join_the_copy
    build
    assert_operator @generated.calls, :>=, 1
    assert_equal 'generated', File.read(File.join(@output.root, GRAMMAR))
  end

  def test_a_file_that_left_the_generated_tree_leaves_the_copy
    build
    @generated.files = { File.join('otp', 'erts/preloaded/src/other.erl') => 'generated' }
    build
    refute_path_exists File.join(@output.root, GRAMMAR)
  end

  # OTP's makefiles and the cross file read the generated headers through ERX_GEN.
  def test_configure_and_make_see_the_generated_tree
    build
    %w[runtime-configure runtime-preloaded runtime-emulator runtime-kernel-src].each do |step|
      assert_equal File.join(@root, Erx::Generated::OUTPUT), @runner.options.fetch(step).fetch(:env).fetch('ERX_GEN'), step
    end
  end

  # A generator's input changing changes what ensure writes, which marks the build
  # stale; a stamp naming other generator code over the same files does not.
  def test_the_record_covers_the_generated_tree_but_not_its_stamp
    build
    @generated.stamp_code = 'two'
    check_current
    @generated.files = { File.join('otp', GRAMMAR) => 'regenerated' }
    assert_match(/stale/, assert_raises(Erx::Error) { check_current }.message)
  end

  def test_a_failed_build_leaves_no_record
    build
    @runner.fail_step = 'runtime-emulator'
    assert_raises(Erx::Error) { build }
    assert_match(/not built/, assert_raises(Erx::Error) { check_current }.message)
  end
end
