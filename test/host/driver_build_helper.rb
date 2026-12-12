# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'etc'
require 'fileutils'
require 'minitest'
require 'monitor'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/sanitizer_environment'

# The builds of a host test's C driver under one set of compiler flags: every source compiles once per run into
# one temporary directory, removed when the run ends, and a driver links from those objects, so a seeded fault
# compiles again only the one file it edits. A test keeps what it computes once per run (its objects, its
# drivers) with once, which the first thread to ask fills while the others wait, and runs its compiles and its
# seeded faults JOBS at a time with DriverBuild.in_parallel.
class DriverBuild
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  JOBS = Etc.nprocessors

  def initialize(name:, root:, flags:, includes:)
    @work = Dir.mktmpdir("erx-#{name}-")
    Minitest.after_run { FileUtils.remove_entry(@work) }
    @root = root
    @flags = flags
    @includes = includes.flat_map { |dir| ['-I', dir] }
    @once = {}
    @lock = Monitor.new
  end

  # The block's value for key, computed the first time it is asked for. The lock is reentrant, so one value's block
  # may ask for another.
  def once(key) = @lock.synchronize { @once.fetch(key) { @once[key] = yield } }

  # Writes text to a file of this run's directory and returns its path.
  def write(name, text) = File.join(@work, name).tap { |path| File.write(path, text) }

  # Compiles one source into this run's directory, its object named by its path in the tree or in this run's
  # directory, so that two files of one basename cannot meet: the object, the compiler's output and its status.
  def compile(source)
    name = source.delete_prefix("#{@work}/").delete_prefix("#{@root}/").tr('/', '-')
    object = File.join(@work, "#{name}.o")
    output, status = Open3.capture2e(COMPILER, *@flags, *@includes, '-c', source, '-o', object, stdin_data: '')
    [object, output, status]
  end

  # Links the objects into a program of this run's directory: the program, the linker's output and its status.
  def link(objects, name)
    program = File.join(@work, name)
    output, status = Open3.capture2e(COMPILER, *@flags, *objects, '-o', program, stdin_data: '')
    [program, output, status]
  end

  # Runs one mode of a driver under the sanitizers' environment and a deadline: its output and its status.
  def run(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    Open3.capture2e(env, 'gtimeout', '-k', '10', '300', program, mode, stdin_data: '')
  end

  # The block's result for each item, in the items' order, computed JOBS at a time.
  def self.in_parallel(items)
    queue = Queue.new
    items.each_with_index { |item, index| queue << [item, index] }
    queue.close
    workers = Array.new([JOBS, items.size].min) do
      Thread.new do
        done = []
        while (job = queue.pop)
          done << [job.last, yield(job.first)]
        end
        done
      end
    end
    workers.flat_map(&:value).sort_by(&:first).map(&:last)
  end
end
