# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'build_memo'
require_relative 'fiasco'
require_relative 'generated'
require_relative 'output_directory'
require_relative 'runner'

module Erx
  # That the Fiasco build's products are a function of their inputs alone, not of where
  # the checkout is or when it is built: check-reproducible's Fiasco half. The products
  # (Fiasco#products) are built in the checkout, then again from nothing in its copy at
  # another path (CheckoutCopy), and compared by SHA-256 (BuildMemo#digests). A path of
  # either checkout that reached a product, which the path maps of Fiasco#kernel_makeconf
  # and #user_makeconf exist to keep out, differs between them, and so does a time the
  # build writes, an archive member's among them. The copy generates its own build/gen.
  module FiascoReproducibility
    module_function

    # Builds platform's Fiasco products in root and in second_root, root's copy
    # (CheckoutCopy), and compares them. Returns the report it writes to
    # directory/fiasco.json, or raises naming each differing product.
    def check(root:, second_root:, platform:, directory:, compiler:, linker:, jobs: 4)
      root = File.realpath(root)
      runner = Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))
      first = Fiasco.new(root: root, runner: runner, compiler: compiler, linker: linker)
      first.build_for(platform, jobs: jobs)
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

      report.merge('report' => path).freeze
    end

    # fiasco's products for platform (Fiasco#products), relative to root, which
    # BuildMemo#digests reads: a header tree by every file below it, by content.
    def relative_products(fiasco, platform, root:) = fiasco.products(platform).map { it.delete_prefix("#{root}/") }
  end
end
