# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require_relative 'build_memo'
require_relative 'fiasco'
require_relative 'generated'
require_relative 'output_directory'
require_relative 'project_files'
require_relative 'runner'

module Erx
  # That the Fiasco build's products are a function of their inputs alone, not of where
  # the checkout is or when it is built: check-reproducible's Fiasco half. The products
  # (Fiasco#products) are built in the checkout, then again from nothing in a copy of the
  # checkout at another path, and compared by SHA-256 (BuildMemo#digests). A path of either
  # checkout that reached a product, which the path maps of Fiasco#kernel_makeconf and
  # #user_makeconf exist to keep out, differs between them, and so does a time the build
  # writes, an archive member's among them. The copy holds every file git lists
  # (ProjectFiles) and generates its own build/gen; it is removed once the products agree.
  module FiascoReproducibility
    module_function

    # Builds platform's Fiasco products in root and in a copy under directory, an empty
    # directory of build/reproducible, and compares them. Returns the report it writes to
    # directory/fiasco.json, or raises naming each differing product.
    def check(root:, platform:, directory:, compiler:, linker:, jobs: 4)
      root = File.realpath(root)
      runner = Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))
      first = Fiasco.new(root: root, runner: runner, compiler: compiler, linker: linker)
      first.build_for(platform, jobs: jobs)
      second_root = copy_checkout(root: root, runner: runner, into: File.join(directory, 'checkout'))
      Generated.ensure(root: second_root)
      second = Fiasco.new(root: second_root, compiler: compiler, linker: linker)
      second.build_for(platform, jobs: jobs)
      first_digests = BuildMemo.new(root: root).digests(relative_products(first, platform, root: root))
      second_digests = BuildMemo.new(root: second_root).digests(relative_products(second, platform, root: second_root))
      differing = (first_digests.keys | second_digests.keys).sort.reject { first_digests[it] == second_digests[it] }
      report = { 'kind' => 'fiasco_reproducibility', 'byte_identical' => differing.empty?,
                 'first_root' => root, 'second_root' => second_root, 'differing' => differing,
                 'first' => first_digests, 'second' => second_digests }
      path = File.join(directory, 'fiasco.json')
      File.write(path, JSON.pretty_generate(report) + "\n")
      unless differing.empty?
        raise Error, "the Fiasco build differs between checkouts at two paths: #{differing.join(', ')}; #{path}"
      end

      FileUtils.remove_entry(second_root)
      report.merge('report' => path).freeze
    end

    # Copies every file git lists in root into into and returns into. A copy keeps its
    # file's mode but takes the time of the copy, so a product that records a source's
    # time differs between the checkouts. A nested repository, which git lists as its
    # directory (a submodule) or with a trailing slash, is left out, since the Fiasco
    # build reads none, and so is a tracked file the worktree has deleted, which the
    # first build does not read either.
    def copy_checkout(root:, runner:, into:)
      ProjectFiles.list(root: root, runner: runner).each do |relative|
        source = File.join(root, relative)
        target = File.join(into, relative)
        next unless File.symlink?(source) || File.file?(source)

        FileUtils.mkdir_p(File.dirname(target))
        if File.symlink?(source)
          File.symlink(File.readlink(source), target)
        else
          FileUtils.copy_file(source, target)
        end
      end
      File.realpath(into)
    rescue SystemCallError => error
      raise Error, "cannot copy the checkout to #{into}: #{error.message}"
    end

    # fiasco's products for platform (Fiasco#products), relative to root, which
    # BuildMemo#digests reads: a header tree by every file below it, by content.
    def relative_products(fiasco, platform, root:) = fiasco.products(platform).map { it.delete_prefix("#{root}/") }
  end
end
