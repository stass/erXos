# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/fiasco_reproducibility'
require_relative '../../tools/lib/erx/git_environment'

class FiascoReproducibilityTest < Minitest::Test
  # The second checkout holds what the first build reads from the first: every file git
  # lists, with its mode and links, and nothing git ignores or the worktree deleted.
  def test_the_copy_holds_the_listed_files_of_the_worktree
    Dir.mktmpdir('erx-fiasco-repro-') do |work|
      root = File.join(work, 'tree')
      write(root, '.gitignore', "/build/\n")
      write(root, 'fiasco/tool', "#!/bin/sh\n")
      File.chmod(0o755, File.join(root, 'fiasco/tool'))
      write(root, 'fiasco/deleted', "gone\n")
      File.symlink('tool', File.join(root, 'fiasco/link'))
      git(root, 'init', '-q')
      git(root, 'add', '.')
      write(root, 'fiasco/tool', "#!/bin/sh\nedited\n")
      write(root, 'untracked.c', "int value;\n")
      write(root, 'build/ignored', "built\n")
      File.delete(File.join(root, 'fiasco/deleted'))
      runner = Erx::Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))

      copy = Erx::FiascoReproducibility.copy_checkout(root: root, runner: runner, into: File.join(root, 'build/copy'))

      assert_equal %w[.gitignore fiasco/link fiasco/tool untracked.c],
                   Dir.glob('**/*', File::FNM_DOTMATCH, base: copy).reject { File.directory?(File.join(copy, it)) }.sort
      assert_equal "#!/bin/sh\nedited\n", File.read(File.join(copy, 'fiasco/tool'))
      assert File.executable?(File.join(copy, 'fiasco/tool'))
      assert_equal 'tool', File.readlink(File.join(copy, 'fiasco/link'))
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
