# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'etc'
require 'fileutils'
require_relative 'error'
require_relative 'runner'
require_relative 'bounded_file'
require_relative 'generated'
require_relative 'glyphs'
require_relative 'native_root'
require_relative 'submodule'
require_relative 'submodules'

module Erx
  # erx-lvgl (docs/design-display.md, "The widget server"): LVGL from the git
  # submodule display/lvgl/lvgl (display/lvgl/ORIGIN.md), the generated ui.txt
  # reader and writer, and display/lvgl/erx_lvgl.c. Build makes it for the
  # host with display/lvgl/Makefile, into build/host/lvgl/VARIANT; the
  # sanitized variant, under ASan and UBSan, is the one the tests run. Program
  # makes it for the target. GNU make keeps the objects, so a rebuild compiles
  # only what changed. Nothing of the submodule runs: the build compiles its C
  # and nothing else.
  module Lvgl
    SUBMODULE = Submodules::TREE.built_in.fetch('lvgl').path
    MAKEFILE = 'display/lvgl/Makefile'
    DEADLINE = 1800
    STATUS_BYTES = 65_536
    HOST_FLAGS = '-g -O1'
    SANITIZE = '-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer'
    # Clones the submodule from a copy the checkout already holds (init_local): the main
    # checkout's, in a worktree.
    INIT_COMMAND = 'tools/erx setup'.freeze
    # What supplies the copy init_local clones from, in a checkout that has none.
    FETCH_COMMAND = "tools/erx fetch (or git submodule update --init #{SUBMODULE}) in the main checkout".freeze
    # The flags after S in the submodule field of a porcelain v2 entry.
    DRIFT_NOTES = { 'C' => 'is not at the commit the index records', 'M' => 'has changes to tracked files',
                    'U' => 'has untracked files' }.freeze

    module_function

    def checked_out?(root) = File.file?(File.join(root, SUBMODULE, 'lvgl.h'))

    # Clones the submodule at the commit the superproject records, with no
    # history when its URL is remote (git ignores --depth for a local path),
    # when it is not checked out yet; `git fetch --unshallow` in it brings
    # the history for patch work. A checkout that is there is left as
    # it is, so a patch being developed in it is never moved. `tools/erx
    # fetch` runs it: the one step that reaches the network for LVGL (Submodule.checkout).
    # Returns the line that says which of the two it did.
    def init(root:, runner:)
      return "LVGL: #{SUBMODULE} is already checked out; left as it is" if checked_out?(root)
      Submodule.checkout(root: root, runner: runner, path: SUBMODULE, name: 'lvgl-submodule-init')
      "LVGL: cloned #{SUBMODULE} at the commit its gitlink records"
    end

    # The same clone from the main checkout's copy of the submodule, with no network
    # (`tools/erx setup`, for a fresh worktree). The copy is what `tools/erx fetch`
    # cloned once in the main checkout; without it this refuses and names FETCH_COMMAND.
    # The clone's origin is then set back to the URL .gitmodules gives, so a later
    # `git submodule update` of a bumped commit fetches upstream, not from the copy.
    def init_local(root:, runner:)
      return "LVGL: #{SUBMODULE} is already checked out; left as it is" if checked_out?(root)
      store = Submodule.module_store(root: root, path: SUBMODULE)
      raise Error, "no local copy of #{SUBMODULE} to clone from; run #{FETCH_COMMAND}" unless store
      Submodule.checkout(root: root, runner: runner, path: SUBMODULE, name: 'lvgl-submodule-init', url: store)
      Submodule.git(root: File.join(root, SUBMODULE), runner: runner, path: SUBMODULE, name: 'lvgl-submodule-origin',
                    arguments: ['remote', 'set-url', 'origin', Submodules::TREE.built_in.fetch('lvgl').url])
      "LVGL: cloned #{SUBMODULE} from #{store}"
    end

    # LVGL's tree for the build. A missing checkout is the one refusal. A
    # checkout that differs from what the superproject's HEAD records, or
    # that git cannot report on, is built with a warning, since a checkout
    # moved to a patch of the fork is how a patch is developed.
    def source_tree(root:, runner:)
      raise Error, "LVGL is not checked out at #{SUBMODULE}; run `#{INIT_COMMAND}`" unless checked_out?(root)
      notes = begin
        drift(status(root: root, runner: runner))
      rescue Error => error
        ["cannot be checked: #{error.message}"]
      end
      notes.each { |note| Terminal.puts("warning: #{SUBMODULE} #{note}") }
      File.join(root, SUBMODULE)
    end

    # Decides what `git status --porcelain=v2` says of the submodule. Its
    # entry, `1 XY S<c><m><u> mH mI mW hH hI path`, is absent when the
    # checkout and the index match HEAD. XY other than `..` is a change
    # staged or unstaged (a staged gitlink bump among them), hH and hI differ
    # when the index records another commit than HEAD, and c, m and u name
    # what differs in the checkout. An unmerged entry (`u`) is a conflict.
    def drift(porcelain)
      porcelain.each_line(chomp: true).flat_map do |line|
        kind, xy, sub, *rest = line.split(' ')
        next [] unless rest.last == SUBMODULE
        next ['has an unresolved merge conflict'] if kind == 'u'
        next [] unless %w[1 2].include?(kind) && sub&.start_with?('S')

        head, index = rest[3], rest[4]
        notes = DRIFT_NOTES.filter_map { |flag, note| note if sub.include?(flag) }
        notes.unshift('is staged at another commit than HEAD records') if head != index
        notes.empty? && xy != '..' ? ["differs from HEAD (#{xy})"] : notes
      end
    end

    # The submodule is never ignored and its untracked files are always
    # shown, whatever the user's configuration says; --no-optional-locks
    # keeps git from rewriting an index under the output limit.
    def status(root:, runner:)
      result = git(root: root, runner: runner, name: 'lvgl-submodule-status',
                   arguments: ['--no-optional-locks', 'status', '--porcelain=v2', '--ignore-submodules=none',
                               '--untracked-files=normal', '--', SUBMODULE],
                   output_limit: STATUS_BYTES)
      BoundedFile.read(result.fetch('log'), maximum: STATUS_BYTES)
    end

    # git on the superproject the root names, for LVGL's submodule (Submodule.git).
    def git(**arguments) = Submodule.git(path: SUBMODULE, **arguments)
    private_class_method :status, :git

    # Builds the variant and returns the program's path.
    class Build
      def initialize(root:, runner:, sanitized: true, jobs: Etc.nprocessors)
        @root = File.expand_path(root)
        @runner = runner
        @sanitized = sanitized
        @jobs = jobs
      end

      def call
        tree = Lvgl.source_tree(root: @root, runner: @runner)
        Generated.ensure(root: @root)
        Glyphs.ensure(root: @root, runner: @runner)
        @runner.run(['gmake', "-j#{@jobs}", '-f', File.join(@root, MAKEFILE), "LVGL=#{tree}",
                     "GEN=#{File.join(@root, Generated::OUTPUT)}", "GLYPHS=#{File.join(@root, Glyphs::OUTPUT)}", "OUT=#{output}",
                     "CC=#{ENV.fetch('ERX_CLANG', 'clang')}", "FLAGS=#{HOST_FLAGS}", "SANITIZE=#{@sanitized ? SANITIZE : ''}"],
                    name: "lvgl-#{@sanitized ? 'sanitized' : 'plain'}", deadline: DEADLINE, chdir: @root)
        File.join(output, 'erx-lvgl')
      end

      # LVGL compiled into an archive, which call builds beside the program.
      def library = File.join(output, 'liblvgl.a')

      private

      def output = File.join(@root, 'build/host/lvgl', @sanitized ? 'sanitized' : 'plain')
    end

    # erx-lvgl for the target, a native program of the session that runs it
    # (docs/design-programs.md, "Starting a program"). display/lvgl/Makefile compiles
    # LVGL into liblvgl.a with library_flags, the code generation of every task's C
    # (NativeRoot::CODE_FLAGS) and musl's headers, in a directory named by those flags, so
    # a change of them compiles LVGL again; the header tree is named by its content
    # (NativeRoot.libc_headers), so a changed header changes the flags too. NativeRoot
    # then compiles erx_lvgl.c (with its view of LVGL, NativeRoot::LVGL_FLAGS) and the
    # generated ui.txt reader and writer with the program flags, and links them, with the program's entry and liberx's
    # program layer, over liblvgl.a and the caller's archives at task.ld's addresses.
    # call returns NativeRoot#build_task_receipted's program, receipt and inputs, and the
    # archive: a release's packer attributes liblvgl.a whole, under LICENSE with NOTICES
    # (ProductionImage::Archive), and takes the rest as it does for any program.
    class Program
      NAME = 'erx-lvgl'
      SOURCES = %w[display/lvgl/erx_lvgl.c build/gen/display/generated/erx_ui_wire.c].freeze
      LIBRARY = 'build/lvgl/target'
      # What liblvgl.a holds under lv_conf.h: LVGL's own code, under MIT (LICENCE.txt),
      # and the theme's role fonts, the glyph step's erx_lvgl_font_ROLE.c (Glyphs::LvglFont),
      # glyph data derived from Inter under the SIL OFL 1.1: Inter's LICENSE.txt, the
      # theme's font directory's (abi/theme.txt, display/fonts/inter/ORIGIN.md), holds the
      # license and opens with Inter's copyright line (Glyphs.font_notice). lv_conf.h turns off
      # LVGL's built-in Montserrat 14 in both its forms (LV_FONT_MONTSERRAT_14 and
      # LV_FONT_MONTSERRAT_14_ALIGNED), so no glyph of Montserrat or Font Awesome is a
      # member. LVGL's src/misc/lv_math.c holds Gaetan Renaudeau's cubic-bezier code under
      # MIT, whose notice is in that file alone, so the file is a notice. Every other
      # third-party library COPYRIGHTS.md lists is behind an LV_USE_ option that lv_conf.h
      # or the defaults leave at 0, and TLSF and printf behind LV_STDLIB_BUILTIN, which
      # lv_conf.h replaces with the C library's; FrogFS (MPL-2.0), whose decomp_raw.c no
      # option guards, the Makefile leaves out. These are the archive members that define
      # a symbol (llvm-nm --defined-only). A change to lv_conf.h that turns one of them on
      # changes this expression too (docs/track).
      LICENSE = 'MIT AND OFL-1.1'
      # The expression's OFL-1.1 covers font data alone (the role fonts above), which the
      # release check accepts for this archive only (LicenseExpression::FONT_DATA_ONLY).
      # OFL-1.1 on any other member makes this false.
      FONT_DATA = true
      NOTICES = [*%w[LICENCE.txt src/misc/lv_math.c].map { |notice| File.join(SUBMODULE, notice) },
                 'display/fonts/inter/LICENSE.txt'].freeze

      # LVGL's own compile flags, as one make word: the task code generation and musl's
      # headers, which hold what LVGL's LV_STDLIB_CLIB includes, with _BSD_SOURCE, since
      # -std=c17 hides the POSIX functions among them (strnlen), as NativeRoot's libc
      # sources have it.
      def self.library_flags(root) = [*NativeRoot::CODE_FLAGS, '-isystem', File.join(root, NativeRoot.libc_headers(root)), '-D_BSD_SOURCE'].join(' ')

      # Where LVGL compiled with flags is kept: a directory of LIBRARY named by their hash.
      # make_library keeps only the current flags' directory.
      def self.library_directory(root, flags) = File.join(root, LIBRARY, Digest::SHA256.hexdigest(flags)[0, 16])

      # archives are the libraries the program links over besides LVGL: musl's libc.a
      # and the compiler's runtime. generated makes build/gen, which holds the ui.txt
      # reader: Generated, or a test's stand-in; glyphs makes build/glyphs, which holds
      # the theme's fonts: Glyphs, or a test's stand-in.
      def initialize(root:, runner:, native:, compiler:, archives:, directory:, jobs: Etc.nprocessors, generated: Generated,
                     glyphs: Glyphs)
        @root = File.expand_path(root)
        @runner = runner
        @native = native
        @compiler = compiler
        @archives = archives
        @directory = directory
        @jobs = jobs
        @generated = generated
        @glyphs = glyphs
      end

      def call
        archive = make_library
        @native.build_task_receipted(name: NAME, sources: [*NativeRoot::PROGRAM, *SOURCES], directory: @directory,
                                     archives: [archive, *@archives])
               .merge(archive: archive).freeze
      end

      private

      # Runs display/lvgl/Makefile for liblvgl.a alone and returns its path.
      def make_library
        tree = Lvgl.source_tree(root: @root, runner: @runner)
        @generated.ensure(root: @root)
        @glyphs.ensure(root: @root, runner: @runner)
        flags = self.class.library_flags(@root)
        output = self.class.library_directory(@root, flags)
        archive = File.join(output, 'liblvgl.a')
        Dir.glob('*', base: File.dirname(output)).reject { |name| name == File.basename(output) }
           .each { |name| FileUtils.rm_rf(File.join(File.dirname(output), name)) }
        @runner.run(['gmake', "-j#{@jobs}", '-f', File.join(@root, MAKEFILE), "LVGL=#{tree}",
                     "GEN=#{File.join(@root, Generated::OUTPUT)}", "GLYPHS=#{File.join(@root, Glyphs::OUTPUT)}",
                     "OUT=#{output}", "CC=#{@compiler}",
                     "AR=#{File.join(File.dirname(@compiler), 'llvm-ar')}", "FLAGS=#{flags}", 'SANITIZE=', archive],
                    name: 'lvgl-target', deadline: DEADLINE, chdir: @root)
        archive
      end
    end
  end
end
