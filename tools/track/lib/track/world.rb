# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # The facts read fresh at every run, never written to the store: the
  # adapter's exit criteria, git's branches and worktrees, the verdicts of
  # gate holds and the clock. RELATIONS names the relations of track.dl
  # these fill; every other editable relation is a store relation.
  module World
    RELATIONS = %i[milestone criterion ref worktree verdict clock].freeze
    STALE_HOURS = 6

    # An exit criterion; text is the digest of its words (Adapter.digest).
    Criterion = Data.define(:id, :milestone, :at, :text)
    Ref = Data.define(:name, :tip, :ahead)
    # A worktree; branch is "" for a detached one.
    Worktree = Data.define(:path, :branch)
    Verdict = Data.define(:gate, :state, :commit)
    # What one run read. worktrees are the linked ones; now is a time
    # integer (Times).
    Facts = Data.define(:criteria, :refs, :worktrees, :verdicts, :now)

    module_function

    # The world's rows for the program, each stated once.
    def rows(program, facts)
      row = ->(name, values) { program[name].row.new(**values) }
      [*facts.criteria.map { row.(:criterion, _1.to_h) },
       *facts.criteria.map(&:milestone).uniq.map { row.(:milestone, { id: _1 }) },
       *facts.refs.map { row.(:ref, _1.to_h) },
       *facts.worktrees.map { row.(:worktree, _1.to_h) },
       *facts.verdicts.map { row.(:verdict, _1.to_h) },
       row.(:clock, { now: facts.now, stale_before: Times.before(facts.now, hours: STALE_HOURS) })].uniq
    end

    # The branches of `git for-each-ref` with the format
    # "%(refname:lstrip=2) %(objectname) %(ahead-behind:TRUNK)".
    def refs(text)
      text.each_line(chomp: true).reject(&:empty?).map do |line|
        case line.split(" ")
        in [name, tip, /\A\d+\z/ => ahead, /\A\d+\z/]
          Ref.new(name: printable(name), tip:, ahead: ahead.to_i)
        else
          raise Refusal, "git for-each-ref: unexpected line #{line}"
        end
      end
    end

    # Every worktree of `git worktree list --porcelain -z`, the main one
    # first: records of NUL-terminated attribute lines, each record ended
    # by an empty one.
    def worktrees(text)
      text.split("\0").slice_after(&:empty?).map { _1.reject(&:empty?) }.reject(&:empty?).map do |record|
        path = record.find { _1.start_with?("worktree ") }&.delete_prefix("worktree ")
        raise Refusal, "git worktree list: a record without its path" unless path

        branch = record.find { _1.start_with?("branch refs/heads/") }&.delete_prefix("branch refs/heads/") || ""
        Worktree.new(path:, branch: printable(branch))
      end
    end

    # Text from git as a Strata string: invalid UTF-8 and controls become
    # "?", which only a path or name git allows could hold.
    def printable(text) = text.dup.force_encoding(Encoding::UTF_8).scrub("?").gsub(/[\u0000-\u001F\u007F]/, "?")
  end
end
