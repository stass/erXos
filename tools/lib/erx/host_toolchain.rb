# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'host_os'
require_relative 'host_path'
require_relative 'runner'

module Erx
  # The one place that says where the host's LLVM clang and ld.lld are. Every
  # build, test gate and setup step takes them from ERX_CLANG and ERX_LLD; a
  # variable the caller left unset is found here, from the first of these
  # installations that has the tools: Homebrew's, under the prefix
  # HOMEBREW_PREFIX or `brew --prefix` names; the newest FreeBSD port under
  # the ports prefix; or, off macOS, clang and ld.lld on PATH. A chosen
  # ERX_CLANG with no ERX_LLD takes the ld.lld beside it, else on PATH, first.
  # macOS's own clang is Apple's, which will not do (README.md).
  #
  # find gives the variables the caller left unset; resolve gives both, for a command that
  # cannot build without them. Both raise Error naming where they looked.
  class HostToolchain
    CLANG = 'ERX_CLANG'
    LLD = 'ERX_LLD'
    VARIABLES = [CLANG, LLD].freeze

    # Where Homebrew installs the LLVM tools under prefix: /opt/homebrew on
    # Apple Silicon, /usr/local on Intel macOS. clang comes from the
    # keg-only llvm formula, ld.lld from lld, which Homebrew links.
    def self.defaults(prefix) = { CLANG => File.join(prefix, 'opt/llvm/bin/clang'), LLD => File.join(prefix, 'bin/ld.lld') }

    # FreeBSD's ports install each LLVM release as prefix/llvmNN; the newest
    # one with both clang and ld.lld, or nil when there is none.
    def self.ports(prefix)
      return nil unless File.directory?(prefix)

      names = Dir.children(prefix).select { |name| /\Allvm[0-9]+\z/.match?(name) }
      names.sort_by { |name| -Integer(name.delete_prefix('llvm'), 10) }
           .map { |name| in_directory(File.join(prefix, name, 'bin')) }
           .find { |tools| complete?(tools) }
    end

    def self.in_directory(bin) = { CLANG => File.join(bin, 'clang'), LLD => File.join(bin, 'ld.lld') }

    # Whether path is an executable file, not a directory or something absent.
    def self.tool?(path) = File.file?(path) && File.executable?(path)

    def self.complete?(tools) = tools.values.all? { |path| tool?(path) }

    # Fills each of ERX_CLANG and ERX_LLD that env (the process's ENV) leaves unset, by the
    # lookup find makes, and leaves both alone when it finds none: a command that needs them
    # asks again strictly (resolve) and says what is missing, and one that does not runs on.
    def self.export(root:, env: ENV, ports_prefix: '/usr/local')
      runner = Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))
      env.update(new(env: env.to_h, runner: runner, ports_prefix: ports_prefix).find)
    rescue Error, SystemCallError
      nil
    end

    # ports_prefix is where FreeBSD's ports install (LOCALBASE).
    def initialize(env:, runner:, ports_prefix: '/usr/local')
      @env = env
      @runner = runner
      @ports_prefix = ports_prefix
    end

    # Both variables as a build uses them: what the caller set, else what is
    # found. Raises Error naming where it looked when one is neither.
    def resolve
      @env.slice(*VARIABLES).reject { |_name, value| value.empty? }.merge(find)
    end

    # The variables the caller left unset, each with what was found for it;
    # empty when the caller set both. Raises Error when one is not found.
    def find
      unset = VARIABLES.select { |name| @env.fetch(name, '').empty? }
      return {} if unset.empty?

      prefix, bad_prefix = homebrew_prefix_or_error
      candidates = [beside_clang, prefix && self.class.defaults(prefix), self.class.ports(@ports_prefix),
                    (on_path unless HostOs::MACOS)]
      found = candidates.compact.find { |tools| tools.slice(*unset).values.all? { |path| self.class.tool?(path) } }
      return found.slice(*unset) if found

      raise bad_prefix if bad_prefix

      homebrew = prefix ? "not installed at #{self.class.defaults(prefix).values.join(', ')}" :
                          'no Homebrew prefix in HOMEBREW_PREFIX or from `brew --prefix`'
      raise Error, "set #{unset.join(' and ')} to the installed LLVM clang and ld.lld (see README.md): " \
                   "#{homebrew}; no FreeBSD llvm port under #{@ports_prefix}#{HostOs::MACOS ? '' : '; none on PATH'}"
    end

    private

    # A chosen absolute ERX_CLANG with ERX_LLD unset: the linker beside it, else on
    # PATH, as every build has found it (HostPath.find_linker). It names only ERX_LLD,
    # so find uses it only when that is the one variable left to find.
    def beside_clang
      compiler = @env.fetch(CLANG, '')
      return nil unless File.absolute_path?(compiler)

      linker = HostPath.find_linker('ld.lld', compiler: compiler, path: @env.fetch('PATH', ''))
      linker && { LLD => linker }
    end

    # clang and ld.lld from the first absolute directory of PATH that has both, so the two
    # come from one installation; nil when none does. A relative entry would name another
    # directory once a build changes into its own, so it is passed over.
    def on_path
      HostPath.directories(@env.fetch('PATH', '')).map { |directory| self.class.in_directory(directory) }
              .find { |tools| self.class.complete?(tools) }
    end

    # A prefix that names no directory does not end the search while another installation
    # has the tools; it is the answer only when none does.
    def homebrew_prefix_or_error
      [homebrew_prefix, nil]
    rescue Error => error
      [nil, error]
    end

    # HOMEBREW_PREFIX when set, else what `brew --prefix` prints; nil when
    # brew is not installed or fails. Either answer must be one existing
    # directory's absolute path, or it is an error naming where it came from.
    def homebrew_prefix
      named = @env.fetch('HOMEBREW_PREFIX', '')
      return checked_prefix(named, source: 'HOMEBREW_PREFIX') unless named.empty?

      begin
        result = @runner.run(%w[brew --prefix], name: 'setup-brew-prefix', deadline: 60)
      rescue CommandError
        return nil
      end
      checked_prefix(File.read(result.fetch('log'), 4096).to_s.chomp, source: '`brew --prefix`')
    end

    def checked_prefix(prefix, source:)
      return prefix if prefix.match?(%r{\A/[^[:cntrl:]]*\z}) && File.directory?(prefix)

      raise Error, "#{source} does not name a Homebrew prefix directory"
    end
  end
end
