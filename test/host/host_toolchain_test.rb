# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../../tools/lib/erx/host_toolchain'
require_relative '../../tools/lib/erx/setup'

load File.expand_path('../../tools/erx', __dir__) unless defined?(Erx::CLI)

class HostToolchainTest < Minitest::Test
  # Answers `brew --prefix` with prefix, and records each command it is asked to run.
  class BrewRunner
    attr_reader :commands

    def initialize(directory, prefix)
      @log = File.join(directory, 'brew-prefix.log')
      @prefix = prefix
      @commands = []
    end

    def run(argv, **_options)
      @commands << argv
      raise Erx::CommandError, { 'argv' => argv, 'state' => 'failed', 'log' => @log } unless @prefix

      File.write(@log, "#{@prefix}\n")
      { 'log' => @log }
    end
  end

  # The toolchain found from env alone: no ports prefix, and PATH only when env names one.
  def toolchain_env(env, runner, ports_prefix: File.join(Dir.tmpdir, 'erx-no-ports'))
    Erx::HostToolchain.new(env: env, runner: runner, ports_prefix: ports_prefix).find
  end

  def homebrew_tree(directory)
    %w[opt/llvm/bin/clang bin/ld.lld].each do |tool|
      path = File.join(directory, tool)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\n")
      File.chmod(0o755, path)
    end
    directory
  end

  def test_toolchain_defaults_follow_the_homebrew_prefix
    assert_equal({ 'ERX_CLANG' => '/opt/homebrew/opt/llvm/bin/clang', 'ERX_LLD' => '/opt/homebrew/bin/ld.lld' },
                 Erx::HostToolchain.defaults('/opt/homebrew'))
    assert_equal({ 'ERX_CLANG' => '/usr/local/opt/llvm/bin/clang', 'ERX_LLD' => '/usr/local/bin/ld.lld' },
                 Erx::HostToolchain.defaults('/usr/local'))
  end

  def test_toolchain_comes_from_homebrew_prefix_without_asking_brew
    Dir.mktmpdir('erx-brew-') do |directory|
      prefix = homebrew_tree(File.join(directory, 'prefix'))
      runner = BrewRunner.new(directory, '/elsewhere')
      assert_equal Erx::HostToolchain.defaults(prefix), toolchain_env({ 'HOMEBREW_PREFIX' => prefix }, runner)
      assert_empty runner.commands
    end
  end

  def test_toolchain_asks_brew_for_its_prefix_when_the_environment_does_not_say
    Dir.mktmpdir('erx-brew-') do |directory|
      prefix = homebrew_tree(File.join(directory, 'prefix'))
      runner = BrewRunner.new(directory, prefix)
      assert_equal Erx::HostToolchain.defaults(prefix), toolchain_env({}, runner)
      assert_equal [%w[brew --prefix]], runner.commands
    end
  end

  def test_chosen_tools_are_kept_and_only_the_unset_one_is_filled_in
    Dir.mktmpdir('erx-brew-') do |directory|
      prefix = homebrew_tree(File.join(directory, 'prefix'))
      runner = BrewRunner.new(directory, prefix)
      assert_empty toolchain_env({ 'ERX_CLANG' => '/my/clang', 'ERX_LLD' => '/my/ld.lld' }, runner)
      assert_empty runner.commands
      assert_equal({ 'ERX_LLD' => File.join(prefix, 'bin/ld.lld') },
                   toolchain_env({ 'ERX_CLANG' => '/my/clang', 'HOMEBREW_PREFIX' => prefix }, runner))
    end
  end

  def llvm_bin(directory)
    FileUtils.mkdir_p(directory)
    %w[clang ld.lld].each do |tool|
      File.write(File.join(directory, tool), "#!/bin/sh\n")
      File.chmod(0o755, File.join(directory, tool))
    end
    directory
  end

  # Without Homebrew, the newest FreeBSD port that has both tools is taken.
  def test_toolchain_comes_from_the_newest_complete_freebsd_port
    Dir.mktmpdir('erx-ports-') do |ports|
      llvm_bin(File.join(ports, 'llvm9/bin'))
      newest = llvm_bin(File.join(ports, 'llvm23/bin'))
      FileUtils.mkdir_p(File.join(ports, 'llvm24/bin'))
      FileUtils.mkdir_p(File.join(ports, 'llvm-devel/bin'))
      found = toolchain_env({}, BrewRunner.new(ports, nil), ports_prefix: ports)
      assert_equal({ 'ERX_CLANG' => File.join(newest, 'clang'), 'ERX_LLD' => File.join(newest, 'ld.lld') }, found)
    end
  end

  # Off macOS, clang and ld.lld on PATH are the last resort; on macOS PATH's clang is Apple's.
  def test_toolchain_comes_from_path_only_off_macos
    Dir.mktmpdir('erx-path-') do |directory|
      bin = llvm_bin(File.join(directory, 'bin'))
      env = { 'PATH' => "#{File.join(directory, 'empty')}:#{bin}" }
      if Erx::HostOs::MACOS
        assert_raises(Erx::Error) { toolchain_env(env, BrewRunner.new(directory, nil)) }
      else
        assert_equal({ 'ERX_CLANG' => File.join(bin, 'clang'), 'ERX_LLD' => File.join(bin, 'ld.lld') },
                     toolchain_env(env, BrewRunner.new(directory, nil)))
      end
    end
  end

  def test_a_missing_toolchain_is_reported_not_passed_over
    Dir.mktmpdir('erx-brew-') do |directory|
      error = assert_raises(Erx::Error) { toolchain_env({ 'HOMEBREW_PREFIX' => directory }, BrewRunner.new(directory, nil)) }
      assert_match(%r{set ERX_CLANG and ERX_LLD.*#{Regexp.escape(directory)}/opt/llvm/bin/clang}, error.message)
      error = assert_raises(Erx::Error) { toolchain_env({}, BrewRunner.new(directory, nil)) }
      assert_match(/set ERX_CLANG and ERX_LLD.*no Homebrew/, error.message)
    end
  end

  def test_a_prefix_that_is_not_one_absolute_directory_is_refused
    Dir.mktmpdir('erx-brew-') do |directory|
      ['relative/prefix', File.join(directory, 'absent')].each do |prefix|
        error = assert_raises(Erx::Error) { toolchain_env({ 'HOMEBREW_PREFIX' => prefix }, BrewRunner.new(directory, nil)) }
        assert_match(/HOMEBREW_PREFIX does not name/, error.message)
      end
      runner = BrewRunner.new(directory, "#{directory}\nWarning: something")
      error = assert_raises(Erx::Error) { toolchain_env({}, runner) }
      assert_match(/brew --prefix. does not name/, error.message)
    end
  end

  # A runner that records what it is asked to run and fails every command.
  class RecordingRunner
    attr_reader :argvs

    def initialize = @argvs = []

    def run(argv, **_options)
      @argvs << argv
      raise Erx::CommandError, { 'argv' => argv, 'state' => 'failed', 'log' => '/dev/null' }
    end
  end

  def with_environment(values)
    saved = ENV.to_h.slice(*values.keys)
    values.each { |name, value| value ? ENV[name] = value : ENV.delete(name) }
    yield
  ensure
    values.each_key { |name| saved.key?(name) ? ENV[name] = saved.fetch(name) : ENV.delete(name) }
  end

  def test_a_chosen_tool_wins_and_the_other_is_found
    Dir.mktmpdir('erx-brew-') do |directory|
      prefix = homebrew_tree(File.join(directory, 'prefix'))
      env = { 'ERX_CLANG' => '/my/clang', 'HOMEBREW_PREFIX' => prefix }
      resolved = Erx::HostToolchain.new(env: env, runner: BrewRunner.new(directory, nil)).resolve
      assert_equal({ 'ERX_CLANG' => '/my/clang', 'ERX_LLD' => File.join(prefix, 'bin/ld.lld') }, resolved)
    end
  end

  # The linker beside a chosen clang, as every build found it before it was looked up here.
  def test_a_chosen_clang_takes_the_linker_beside_it
    Dir.mktmpdir('erx-beside-') do |directory|
      bin = llvm_bin(File.join(directory, 'bin'))
      env = { 'ERX_CLANG' => File.join(bin, 'clang'), 'HOMEBREW_PREFIX' => directory }
      assert_equal({ 'ERX_LLD' => File.join(bin, 'ld.lld') }, Erx::HostToolchain.new(env: env, runner: BrewRunner.new(directory, nil)).find)
    end
  end

  # What a build needs (host_environment, behind `make pack`) comes from the lookup setup runs,
  # not from ERX_CLANG alone: with it unset, the compiler it checks is the one setup found.
  def test_a_build_lookup_with_no_erx_clang_finds_what_setup_found
    Dir.mktmpdir('erx-brew-') do |directory|
      prefix = homebrew_tree(File.join(directory, 'prefix'))
      env = { 'HOMEBREW_PREFIX' => prefix }
      runner = BrewRunner.new(directory, nil)
      setup = Erx::Setup.new(root: File.expand_path('../..', __dir__), runner: runner, env: env,
                             ports_prefix: File.join(directory, 'no-ports')).send(:host_toolchain).find
      assert_equal setup, Erx::HostToolchain.new(env: env, runner: runner).resolve

      recorder = RecordingRunner.new
      with_environment('ERX_CLANG' => nil, 'ERX_LLD' => nil, 'HOMEBREW_PREFIX' => prefix) do
        assert_raises(Erx::CommandError) { Erx::CLI.send(:host_environment, runner: recorder, ports_prefix: directory) }
      end
      assert_equal [File.realpath(setup.fetch('ERX_CLANG')), '-print-resource-dir'], recorder.argvs.first
    end
  end

  def test_no_toolchain_is_reported_by_a_build_lookup
    Dir.mktmpdir('erx-brew-') do |directory|
      with_environment('ERX_CLANG' => nil, 'ERX_LLD' => nil, 'HOMEBREW_PREFIX' => directory, 'PATH' => directory) do
        error = assert_raises(Erx::Error) { Erx::CLI.send(:host_environment, runner: BrewRunner.new(directory, nil), ports_prefix: directory) }
        assert_match(/set ERX_CLANG and ERX_LLD/, error.message)
      end
    end
  end

  # Every other command reads the two variables from the environment, so the entry fills them in.
  def test_the_entry_exports_what_it_finds_and_leaves_a_chosen_tool_alone
    Dir.mktmpdir('erx-brew-') do |directory|
      prefix = homebrew_tree(File.join(directory, 'prefix'))
      with_environment('ERX_CLANG' => nil, 'ERX_LLD' => nil, 'HOMEBREW_PREFIX' => prefix) do
        Erx::CLI.export_toolchain(ports_prefix: directory)
        assert_equal Erx::HostToolchain.defaults(prefix), ENV.to_h.slice(*Erx::HostToolchain::VARIABLES)
      end
      with_environment('ERX_CLANG' => '/my/clang', 'ERX_LLD' => '/my/ld.lld', 'HOMEBREW_PREFIX' => prefix) do
        Erx::CLI.export_toolchain(ports_prefix: directory)
        assert_equal({ 'ERX_CLANG' => '/my/clang', 'ERX_LLD' => '/my/ld.lld' }, ENV.to_h.slice(*Erx::HostToolchain::VARIABLES))
      end
    end
  end

  # A bad Homebrew prefix does not hide a toolchain that is there, and is the answer when none is.
  def test_a_bad_homebrew_prefix_gives_way_to_a_found_toolchain
    Dir.mktmpdir('erx-ports-') do |ports|
      llvm_bin(File.join(ports, 'llvm23/bin'))
      env = { 'HOMEBREW_PREFIX' => File.join(ports, 'absent') }
      found = Erx::HostToolchain.new(env: env, runner: BrewRunner.new(ports, nil), ports_prefix: ports).find
      assert_equal File.join(ports, 'llvm23/bin/clang'), found.fetch('ERX_CLANG')
    end
  end

  def test_a_relative_clang_is_not_searched_for_a_linker_in_the_current_directory
    Dir.mktmpdir('erx-rel-') do |directory|
      llvm_bin(directory)
      Dir.chdir(directory) do
        env = { 'ERX_CLANG' => 'clang', 'HOMEBREW_PREFIX' => directory, 'PATH' => '' }
        assert_raises(Erx::Error) { Erx::HostToolchain.new(env: env, runner: BrewRunner.new(directory, nil), ports_prefix: directory).find }
      end
    end
  end

  def test_the_entry_runs_on_when_no_toolchain_is_found
    Dir.mktmpdir('erx-brew-') do |directory|
      with_environment('ERX_CLANG' => nil, 'ERX_LLD' => nil, 'HOMEBREW_PREFIX' => directory, 'PATH' => directory) do
        Erx::CLI.export_toolchain(ports_prefix: directory)
        assert_nil ENV.fetch('ERX_CLANG', nil)
      end
    end
  end
end
