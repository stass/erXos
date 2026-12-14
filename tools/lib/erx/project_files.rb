# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'bounded_file'
require_relative 'git_environment'
require_relative 'runner'

module Erx
  # The checkout's files as git lists them: tracked files and untracked ones
  # git does not ignore, relative to the checkout's top, each nested
  # repository (a submodule) once with a trailing slash. What the source
  # check reads (Checks) and what the Fiasco reproducibility check copies to a
  # second path (FiascoReproducibility).
  module ProjectFiles
    LISTING_BYTES = 64 * 1024 * 1024
    LISTING_DEADLINE = 120
    LISTED_NAME = /\A[^\x00-\x1f\x7f]+\z/

    module_function

    # The sorted names under root, a checkout's top, listed by git through
    # runner. --git-dir and --work-tree name the checkout and no GIT_ variable
    # of the caller's environment reaches git, so the repository, work tree
    # and index are the checkout's own; the user's and system git config and
    # the user's excludes file still apply. ls-files runs no hook, filter or
    # pager; the one configured program it would start is core.fsmonitor,
    # which -c turns off.
    def list(root:, runner:)
      root = File.expand_path(root)
      git = File.join(root, '.git')
      unless File.directory?(git) || File.file?(git)
        raise Error, "the project's files are listed with git, and #{root} is not the top of a git checkout"
      end

      result = begin
        runner.run(['git', '-c', 'core.fsmonitor=false', "--git-dir=#{git}", "--work-tree=#{root}",
                    'ls-files', '--cached', '--others', '--exclude-standard', '-z'],
                   name: 'list-own-sources', deadline: LISTING_DEADLINE, chdir: root,
                   env: GitEnvironment.isolated, output_limit: LISTING_BYTES)
      rescue CommandError => error
        raise Error, "git could not list the project's files; log: #{error.result.fetch('log')}"
      end
      listed_names(BoundedFile.read(result.fetch('log'), maximum: LISTING_BYTES), log: result.fetch('log'))
    end

    # Decides what the log of `git ls-files -z` says: the sorted, distinct
    # names it lists, or a refusal. git ends each name with NUL and shares the
    # log with its warnings, which end in a newline. Every name must be valid
    # UTF-8 with no C0 control or DEL character, and the log must end in NUL,
    # so no git warning (an unreadable directory it skipped, for one) passes
    # as names; a tracked name holding such a character is refused with it.
    # Unmerged entries repeat a name, once per stage.
    def listed_names(bytes, log:)
      raise Error, "git listed no project files; log: #{log}" if bytes.empty?
      names = bytes.split("\0").map { |name| name.force_encoding(Encoding::UTF_8) }
      unless bytes.end_with?("\0") && names.all? { |name| name.valid_encoding? && LISTED_NAME.match?(name) }
        raise Error, "git reported a problem while listing sources, or listed a name that is not " \
                     "printable UTF-8; log: #{log}"
      end
      names.uniq.sort.freeze
    end
  end
end
