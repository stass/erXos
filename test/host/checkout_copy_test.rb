# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/checkout_copy'
require_relative '../../tools/lib/erx/git_environment'

class CheckoutCopyTest < Minitest::Test
  # The second checkout holds what the first build reads from the first: every file git
  # lists, with its mode and links, a nested checkout whole, .git and build/'s inputs,
  # and nothing else git ignores or the worktree deleted.
  def test_the_copy_holds_the_listed_files_git_and_the_inputs
    Dir.mktmpdir('erx-checkout-copy-') do |work|
      root = File.join(work, 'tree')
      write(root, '.gitignore', "/build/\n")
      write(root, 'fiasco/tool', "#!/bin/sh\n")
      File.chmod(0o755, File.join(root, 'fiasco/tool'))
      write(root, 'fiasco/deleted', "gone\n")
      File.symlink('tool', File.join(root, 'fiasco/link'))
      git(root, 'init', '-q')
      write(root, 'nested/file.c', "int nested;\n")
      git(File.join(root, 'nested'), 'init', '-q')
      git(root, 'add', '.gitignore', 'fiasco')
      write(root, 'fiasco/tool', "#!/bin/sh\nedited\n")
      write(root, 'untracked.c', "int value;\n")
      write(root, 'build/ignored', "built\n")
      write(root, "#{Erx::Oracle::BUILD}/jit/build.json", "{}\n")
      write(root, "#{Erx::Dependencies::THIRD_PARTY}/source/file.c", "int fetched;\n")
      File.delete(File.join(root, 'fiasco/deleted'))
      runner = Erx::Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))

      copy = Erx::CheckoutCopy.make(root: root, runner: runner, into: File.join(root, 'build/copy'))

      refute_equal File.realpath(root), copy
      files = Dir.glob('**/*', File::FNM_DOTMATCH, base: copy).reject { File.directory?(File.join(copy, it)) }
      assert_equal ['.gitignore', 'build/oracle/jit/build.json', 'build/third_party/source/file.c', 'fiasco/link',
                    'fiasco/tool', 'nested/file.c', 'untracked.c'],
                   files.reject { it.start_with?('.git/', 'nested/.git/') }.sort
      assert File.directory?(File.join(copy, '.git/objects')), 'the copy carries the checkout\'s .git'
      assert File.directory?(File.join(copy, 'nested/.git/objects')), 'a nested checkout is copied whole'
      assert_equal "#!/bin/sh\nedited\n", File.read(File.join(copy, 'fiasco/tool'))
      assert File.executable?(File.join(copy, 'fiasco/tool'))
      assert_equal 'tool', File.readlink(File.join(copy, 'fiasco/link'))
      assert_raises(Erx::Error) { Erx::CheckoutCopy.make(root: root, runner: runner, into: copy) }
    end
  end

# A nested checkout whose .git file names its repository relatively is copied naming
  # the same repository absolutely, so git still finds it from the copy.
  def test_a_relative_gitdir_of_a_nested_checkout_is_anchored
    Dir.mktmpdir('erx-checkout-copy-') do |work|
      root = File.join(work, 'tree')
      write(root, '.gitignore', "/build/\n/modules/\n")
      git(root, 'init', '-q')
      write(root, 'nested/file.c', "int nested;\n")
      git(File.join(root, 'nested'), 'init', '-q')
      FileUtils.mkdir_p(File.join(root, 'modules'))
      File.rename(File.join(root, 'nested/.git'), File.join(root, 'modules/nested'))
      write(root, 'nested/.git', "gitdir: ../modules/nested\n")
      runner = Erx::Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))

      copy = Erx::CheckoutCopy.make(root: root, runner: runner, into: File.join(root, 'build/copy'))

      assert_equal "gitdir: #{File.join(root, 'modules/nested')}\n", File.read(File.join(copy, 'nested/.git'))
    end
  end

  # A tracked directory the worktree replaced by a link is refused, never written through.
  def test_a_listed_file_below_a_link_is_not_written_through_it
    Dir.mktmpdir('erx-checkout-copy-') do |work|
      root = File.join(work, 'tree')
      outside = File.join(work, 'outside')
      write(root, '.gitignore', "/build/\n")
      write(root, 'a/x', "tracked\n")
      git(root, 'init', '-q')
      git(root, 'add', '.')
      write(outside, 'x', "precious\n")
      FileUtils.rm_rf(File.join(root, 'a'))
      File.symlink(outside, File.join(root, 'a'))
      runner = Erx::Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))

      assert_raises(Erx::Error) { Erx::CheckoutCopy.make(root: root, runner: runner, into: File.join(root, 'build/copy')) }
      assert_equal "precious\n", File.read(File.join(outside, 'x'))
    end
  end

  private

  def write(root, relative, text)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def git(root, *arguments)
    system(Erx::GitEnvironment.isolated, 'git', '-C', root, *arguments, exception: true)
  end
end
