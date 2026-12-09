# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'error'

module Erx
  # The bench's toybox (docs/design-bench.md, "Whole workloads"): the tree's toybox built
  # as one multicall program of the applets the posix benchmark's pipeline and untar rows
  # start, the same sources for every system. Its configuration and generated headers
  # come from toybox's own build machinery, run on the host behind this module: its
  # kconfig reader (scripts/kconfig.c) expands the applet list into a whole
  # configuration, and its make.sh with NOBUILD writes generated/ and stops before it
  # compiles. Each system's builder then compiles sources with its own compiler and C
  # library and with FLAGS, toybox's own.
  module BenchToybox
    # The applets the rows run; grep's file also gives egrep and fgrep, which nothing starts.
    APPLETS = %w[true find xargs grep wc tar rm].freeze
    # Where an image puts the program, which the rows start by this path: beside the
    # corpus, at /bench, on every system but erXos, whose session programs start programs
    # only from the release's /bin (docs/design-programs.md, "What a program can start").
    PATH = '/bench/toybox'
    ERXOS_PATH = '/bin/toybox'
    # erXos's build of the sources takes toybox's portability case for erXos
    # (lib/portability.h).
    ERXOS_FLAGS = %w[-D__erxos__].freeze
    # The program's license and its notice, which an image that links it attributes it by.
    LICENSE = '0BSD'
    NOTICES = %w[toybox/LICENSE].freeze
    # toybox's own compiler flags (toybox/configure and scripts/portability.sh for clang),
    # without -Werror: toybox is inherited code, whose warnings are its own.
    FLAGS = %w[-std=gnu11 -Wall -Wundef -Werror=implicit-function-declaration -Wno-char-subscripts -Wno-pointer-sign
               -funsigned-char -Os -ffunction-sections -fdata-sections -fno-asynchronous-unwind-tables
               -fno-strict-aliasing -Wno-string-plus-int -Wno-invalid-source-encoding
               -Wno-incompatible-pointer-types-discards-qualifiers].freeze
    # A generated tree: its root (the include directory) and the C files to compile, relative to it.
    Tree = Data.define(:root, :sources)

    module_function

    # toybox's applet list as a miniconfig its kconfig reader expands: the multicall
    # program and APPLETS, every other symbol off.
    def miniconfig = ['CONFIG_TOYBOX=y', *APPLETS.map { |applet| "CONFIG_#{applet.upcase}=y" }].join("\n") + "\n"

    # Copies the tree's toybox into directory/src and generates its headers there with
    # toybox's genconfig.sh and make.sh under bash, the host's cc building their helpers.
    # Answers the Tree the builders compile.
    def generate(root:, runner:, directory:)
      source = File.join(directory, 'src')
      FileUtils.rm_rf(source)
      FileUtils.mkdir_p(directory)
      FileUtils.cp_r(File.join(root, 'toybox'), source)
      config = File.join(directory, 'bench.miniconfig')
      File.write(config, miniconfig)
      # A clean environment: toybox's scripts take GENDIR, UNSTRIPPED, CFLAGS and more from
      # it, and make.sh removes UNSTRIPPED, so nothing of the developer's shell reaches them.
      environment = { 'PATH' => ENV.fetch('PATH'), 'KCONFIG_ALLCONFIG' => config, 'KCONFIG_CONFIG' => '.config',
                      'GENDIR' => 'generated', 'UNSTRIPPED' => 'generated/unstripped', 'NOBUILD' => '1',
                      'CC' => 'cc', 'HOSTCC' => 'cc' }
      runner.run(['bash', 'scripts/genconfig.sh', '-n'], name: 'bench-toybox-config', deadline: 120,
                                                          chdir: source, env: environment, clear_env: true)
      runner.run(['bash', 'scripts/make.sh'], name: 'bench-toybox-generate', deadline: 300,
                                              chdir: source, env: environment, clear_env: true)
      Tree.new(root: source, sources: sources(source))
    end

    # The program's flag naming where its image puts the toybox, path, a bare word as the corpus key is.
    def flags(path) = ["-DERX_PEER_TOYBOX=#{path}"].freeze

    # main.c, every file of lib/ (the link drops what no applet calls) and each applet's file.
    def sources(source)
      applets = APPLETS.map { |applet| Dir.glob(File.join(source, 'toys', '*', "#{applet}.c")).first }
      missing = APPLETS.zip(applets).select { |_, path| path.nil? }.map(&:first)
      raise Error, "bench toybox: no source for #{missing.join(', ')}" unless missing.empty?

      ['main.c', *Dir.glob(File.join(source, 'lib', '*.c')).sort, *applets].map do |path|
        path.delete_prefix("#{source}/")
      end
    end
  end
end
