# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'dependencies'
require_relative 'error'
require_relative 'example_fetch'
require_relative 'fsimg'
require_relative 'host_os'
require_relative 'oracle'
require_relative 'output_directory'
require_relative 'project_files'
require_relative 'runner'
require_relative 'web_build'

module Erx
  # check-reproducible's second checkout: the checkout at another path, where the second
  # build of each half (FiascoReproducibility, ProductionImage#check_reproducible) runs, so
  # that a path of either checkout that reaches a product, from a build directory or a
  # source directory alike, differs between the two builds. The copy holds every file git
  # lists (ProjectFiles), each submodule's checkout, the checkout's .git, so git reports
  # the same revision and state in the copy (SourceRevision), and the inputs a fresh
  # checkout's setup puts under build/ (INPUTS). Nothing else of build/ is copied: every
  # build product is made afresh in the copy. A copied source takes the time of the copy,
  # so a product that records a source's time differs between the checkouts too.
  module CheckoutCopy
    # What setup and the example fetch put under build/ and the builds read without
    # making: the fetched sources and their downloads, the stock OTP oracles, fsimg, the
    # web client's packages and the examples' downloads. An input the checkout lacks is
    # left out, and the build that reads it fails in the copy as it would in the checkout.
    # The oracles' installed scripts name the checkout's own install, so both builds run
    # the one stock OTP: a path of the oracle's that reached an output would be the same
    # in both.
    INPUTS = [Dependencies::THIRD_PARTY, Dependencies::DOWNLOADS, Oracle::BUILD, Fsimg::OUTPUT, WebBuild::MODULES,
              ExampleFetch::WORKSPACE].freeze
    # A whole tree (a submodule's checkout, .git, an input) is cloned on macOS (APFS),
    # so a copy of the multi-gigabyte oracles costs no space until written; elsewhere it
    # is copied in full, since FreeBSD's cp has no clone option.
    CLONE = HostOs::MACOS ? %w[cp -c -R] : %w[cp -R]
    CLONE_DEADLINE = 1800

    module_function

    # Copies root into into, which must not exist yet, and returns into's real path.
    def make(root:, runner:, into:)
      raise Error, "the checkout's copy goes to a new directory, and #{into} exists" if File.exist?(into)

      FileUtils.mkdir_p(into)
      ProjectFiles.list(root: root, runner: runner).each do |relative|
        copy_listed(root: root, runner: runner, into: into, relative: relative)
      end
      ['.git', *INPUTS].each do |relative|
        clone(runner: runner, from: File.join(root, relative), to: File.join(into, relative)) if File.exist?(File.join(root, relative))
      end
      File.realpath(into)
    rescue SystemCallError => error
      raise Error, "cannot copy the checkout to #{into}: #{error.message}"
    end

    # One name git lists: a file or link copied with its mode, a submodule's checkout
    # (listed as its directory) cloned whole, and a tracked file the worktree has deleted
    # left out, as the checkout's own build does not read it either. The name's directory
    # is made under into by OutputDirectory, which refuses a link on the way, so a listed
    # file below a directory the worktree turned into a link is never written through it.
    def copy_listed(root:, runner:, into:, relative:)
      source = File.join(root, relative)
      target = File.join(into, relative)
      return unless File.symlink?(source) || File.exist?(source)

      OutputDirectory.prepare(root: into, path: File.dirname(target))
      if File.symlink?(source)
        File.symlink(File.readlink(source), target)
      elsif File.directory?(source)
        clone(runner: runner, from: source, to: target)
        anchor_gitdir(source: source, target: target)
      else
        FileUtils.copy_file(source, target)
      end
    end
    private_class_method :copy_listed

    # A nested checkout's .git file may name its repository relative to the checkout
    # (git writes a submodule's so), which does not resolve from the copy's other depth;
    # the copy's names it by its absolute path, the same repository the checkout's names.
    def anchor_gitdir(source:, target:)
      link = File.join(target, '.git')
      return unless File.file?(link) && !File.symlink?(link)

      gitdir = File.read(link)[/\Agitdir: (.+)\n?\z/, 1]
      File.write(link, "gitdir: #{File.expand_path(gitdir, source)}\n") if gitdir
    end
    private_class_method :anchor_gitdir

    def clone(runner:, from:, to:)
      FileUtils.mkdir_p(File.dirname(to))
      runner.run([*CLONE, from, to], name: 'checkout-copy-clone', deadline: CLONE_DEADLINE)
    end
    private_class_method :clone
  end
end
