# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "open3"

module Track
  # git, run with an argument vector in the directory given, never through
  # a shell. calls counts the processes started, which the tests bound.
  class Git
    attr_reader :calls

    def initialize(dir:)
      @dir = dir
      @calls = 0
    end

    # The repository's track.* settings, as a Hash from key to value.
    def config
      run("config", "-z", "--get-regexp", "^track\\.", allow: [1])
        .split("\0").to_h { _1.split("\n", 2).then { |key, value| [key, value.to_s] } }
    end

    # Every worktree, the main one first.
    def worktrees = World.worktrees(run("worktree", "list", "--porcelain", "-z"))

    def refs(trunk) =
      World.refs(run("for-each-ref", "--format=%(refname:lstrip=2) %(objectname) %(ahead-behind:refs/heads/#{trunk})",
                     "refs/heads"))

    # A file's text at the tip of the trunk.
    def show(trunk, path) = run("cat-file", "blob", "refs/heads/#{trunk}:#{path}")

    private

    # The command's output, or "" for an exit status in allow; any other
    # failure is a Refusal with git's first line of complaint.
    def run(*args, allow: [])
      @calls += 1
      out, err, status = Open3.capture3("git", *args, chdir: @dir, stdin_data: "")
      return out.force_encoding(Encoding::UTF_8) if status.success?
      return "" if allow.include?(status.exitstatus)

      raise Refusal, "git #{args.join(' ')}: #{err.lines.first&.chomp || "exit status #{status.exitstatus}"}"
    end
  end
end
