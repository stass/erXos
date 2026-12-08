# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # The store: a directory outside every worktree holding facts.dl, the
  # store relations' rows, and lock, which writers hold. The directory must
  # exist; it is resolved to its real path and refused when it lies within
  # a worktree. Each file is opened without following a symbolic link and
  # refused unless it is a regular file. update is the one way to change
  # the store: under the lock it reads facts.dl and replaces it whole by
  # renaming a new file over it, so a reader sees the old store or the new
  # one, and a writer killed at any point leaves one of them.
  class Store
    FACTS = "facts.dl"
    LOCK = "lock"
    NEW = "facts.dl.new"
    NO_STORE = "no tracker store: set git config track.store to an existing directory"
    OPEN_FLAGS = File::NOFOLLOW | File::NONBLOCK
    MODE = 0o600

    attr_reader :dir

    # The store at path, given every worktree's path.
    def initialize(path, worktrees:)
      raise Refusal, NO_STORE unless path.is_a?(String) && path.start_with?("/")

      @dir = real(path)
      raise Refusal, NO_STORE unless @dir && File.directory?(@dir)

      inside = worktrees.filter_map { real(_1) }.find { within?(@dir, _1) }
      raise Refusal, "tracker store #{@dir} is inside worktree #{inside}" if inside

      freeze
    end

    def facts_path = File.join(dir, FACTS)

    # The store's text; an absent facts.dl is an empty store.
    def read
      open_regular(FACTS, File::RDONLY, &:read)
    rescue Errno::ENOENT
      ""
    end

    # Holding the lock exclusively, waiting for it: the block's text, given
    # the store's, becomes the store's.
    def update
      open_regular(LOCK, File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        replace(yield(read))
      end
    end

    private

    # Only the rename changes facts.dl; a facts.dl.new a killed writer
    # left is removed first.
    def replace(text)
      fresh = File.join(dir, NEW)
      remove(fresh)
      File.open(fresh, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, MODE) do |file|
        fill(file, text)
        file.fsync
      end
      File.rename(fresh, facts_path)
      File.open(dir, File::RDONLY, &:fsync)
    end

    def fill(file, text) = file.write(text)

    def remove(path)
      File.unlink(path)
    rescue Errno::ENOENT
      nil
    end

    def real(path)
      File.realpath(path)
    rescue SystemCallError
      nil
    end

    def within?(path, root) = path == root || path.start_with?(root.end_with?("/") ? root : "#{root}/")

    def open_regular(name, flags)
      path = File.join(dir, name)
      file = begin
        File.open(path, flags | OPEN_FLAGS, MODE)
      rescue Errno::ELOOP, Errno::EMLINK
        raise Refusal, "#{path} is a symbolic link, not a regular file"
      rescue Errno::EISDIR
        raise Refusal, "#{path} is a directory, not a regular file"
      end
      begin
        type = file.stat.ftype
        raise Refusal, "#{path} is a #{type}, not a regular file" unless type == "file"

        yield file
      ensure
        file.close
      end
    end
  end
end
