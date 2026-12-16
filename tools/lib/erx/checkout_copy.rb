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
    # making: the fetched sources, the stock OTP oracles, fsimg, the web client's
    # packages and the examples' downloads. An input the checkout lacks is left out, and
    # the build that reads it fails in the copy as it would in the checkout.
    INPUTS = [Dependencies::THIRD_PARTY, Oracle::BUILD, Fsimg::OUTPUT, WebBuild::MODULES, ExampleFetch::WORKSPACE].freeze
    # A whole tree (a submodule's checkout, .git, an input) is cloned where the file
    # system can, so a copy of the multi-gigabyte oracles costs no space until written.
    CLONE = HostOs::MACOS ? %w[cp -c -R] : %w[cp -R --reflink=auto]
    CLONE_DEADLINE = 1800

    module_function

    # Copies root into into, which must not exist yet, and returns into's real path.
    def make(root:, runner:, into:)
      raise Error, "the checkout's copy goes to a new directory, and #{into} exists" if File.exist?(into)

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
    # left out, as the checkout's own build does not read it either.
    def copy_listed(root:, runner:, into:, relative:)
      source = File.join(root, relative)
      target = File.join(into, relative)
      return unless File.symlink?(source) || File.exist?(source)

      FileUtils.mkdir_p(File.dirname(target))
      if File.symlink?(source)
        File.symlink(File.readlink(source), target)
      elsif File.directory?(source)
        clone(runner: runner, from: source, to: target)
      else
        FileUtils.copy_file(source, target)
      end
    end
    private_class_method :copy_listed

    def clone(runner:, from:, to:)
      FileUtils.mkdir_p(File.dirname(to))
      runner.run([*CLONE, from, to], name: 'checkout-copy-clone', deadline: CLONE_DEADLINE)
    end
    private_class_method :clone
  end
end
