# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # The text of a checked model: the tick, and one item shown whole. It
  # restates no rule: every row it prints is a relation track.dl derives.
  # An item's full line (id, status, title) prints once, at its first
  # appearance; later rows name it by id. Every line passes through the
  # line escaper.
  class View
    ID_COLUMN = 19
    TITLE_COLUMN = 49
    HOLDERS = %i[agent gate user].freeze

    # reasons maps a gate to why the adapter gave it no verdict.
    def initialize(model, reasons: {})
      @model = model
      @reasons = reasons
      @shown = {}
    end

    # The tick's sections, in order, each only when it has rows. The
    # sections are built in this order, which decides where an item's
    # full line appears first.
    def tick
      [["Issues", issues], ["On the user", on_user], ["Ready", ready], ["Gates", gates],
       ["To gate", to_gate], ["Promised", promised], ["Criteria", criteria], ["Broken", broken],
       ["Landed or gone", landed_or_gone], ["Agents", agents], ["Blocked", blocked],
       ["Deferred", deferred], ["Drift", drift]]
        .reject { |_, lines| lines.empty? }
        .map { |title, lines| text([title, *lines]) }.join
    end

    # One item, its facts, everything under it and everything that needs
    # it, closed ones included.
    def show(id)
      raise Refusal, "no item #{id}" unless model.find(:item, id:)

      needed_by = model.rows(:needs, on: id).map(&:item)
      text([*line(id, depth: 0), *facts_of(id), *tree(id, 1),
            *(needed_by.empty? ? [] : ["  needed by: #{needed_by.join(', ')}"])])
    end

    private

    attr_reader :model

    def text(lines) = lines.map { "#{Escape.line(_1)}\n" }.join

    def items(name, **pattern) = model.rows(name, **pattern).map(&:item)
    def holds?(name, **pattern) = model.rows(name, **pattern).any?
    def stale(id) = holds?(:stale, item: id) ? ", stale" : ""

    def status(id)
      parts = model.rows(:status, item: id).map do |row|
        next row.is.to_s if row.note.empty?

        HOLDERS.include?(row.is) ? "#{row.is} #{row.note}" : "#{row.is}: #{row.note}"
      end
      parts << "needs ideas" if holds?(:needs_ideas, item: id)
      parts.join(", ")
    end

    # The full line of an item: id, status and title in columns; a status
    # too long for its column puts the title on a line of its own.
    def line(id, depth: 1)
      @shown[id] = true
      left = "#{"#{'  ' * depth}#{id}".ljust(ID_COLUMN - 1)} #{status(id)}"
      title = model.fetch(:item, id:).title
      left.length < TITLE_COLUMN ? ["#{left.ljust(TITLE_COLUMN)}#{title}"] : [left, "#{' ' * TITLE_COLUMN}#{title}"]
    end

    # A row of a section about an item: "id: detail" when its line was
    # printed already, otherwise its line and the detail under it.
    def entry(id, detail)
      return ["  #{id}: #{detail}"] if @shown[id]

      [*line(id), "    #{detail}"]
    end

    def issues
      parents = model.rows(:under).map(&:of).uniq.select { holds?(:pending, item: _1) }
      parents.reject { holds?(:under, item: _1) }.sort.flat_map { issue(_1, 1) }
    end

    # An issue and what is under it: every pending item and every closed
    # idea, each on its line; closed work is one count for each state.
    def issue(id, depth)
      counted, listed = items(:under, of: id).sort.partition { closed_work?(_1) }
      counts = counted.map { model.fetch(:state, item: _1).is }.tally.map { |state, n| "#{n} #{state}" }
      [*line(id, depth:),
       *listed.flat_map { child(_1, depth + 1) },
       *(counts.empty? ? [] : ["#{'  ' * (depth + 1)}#{counts.join(', ')}"])]
    end

    def closed_work?(id) = holds?(:closed, item: id) && holds?(:nature, item: id, is: :work)

    # A pending child with items under it is an issue of its own.
    def child(id, depth) = holds?(:pending, item: id) && holds?(:under, of: id) ? issue(id, depth) : line(id, depth:)

    def on_user
      model.rows(:held, by: :user).flat_map do |hold|
        waiting = model.rows(:on_user, question: hold.item).map(&:item).uniq
        entry(hold.item, "since #{Times.show(hold.since)}#{"; waiting on it: #{waiting.join(', ')}" unless waiting.empty?}")
      end
    end

    def ready
      fresh, seen = items(:ready).partition { !@shown[_1] }
      named = seen.map { holds?(:untested, item: _1) ? "#{_1} (untested)" : _1.to_s }
      [*fresh.flat_map { line(_1) }, *(named.empty? ? [] : ["  #{named.join(', ')}"])]
    end

    def gates = model.rows(:gating).flat_map { entry(_1.item, "gate #{_1.gate}: #{_1.is}#{why(_1.gate)}#{stale(_1.item)}") }

    def why(gate) = @reasons.key?(gate) ? " (no verdict: #{@reasons[gate]})" : ""

    def to_gate = model.rows(:to_gate).flat_map { entry(_1.item, "branch #{_1.branch}") }

    def promised
      items(:promised).select { holds?(:pending, item: _1) }.flat_map do |id|
        due = model.find(:due, item: id)
        overdue = holds?(:overdue, item: id) ? ", overdue" : ""
        entry(id, due ? "due #{Times.show(due.at)}#{overdue}" : "no date")
      end
    end

    def criteria
      [*model.rows(:unheld).map { "  #{_1.criterion} (#{_1.milestone}) unheld: #{_1.at}" },
       *model.rows(:changed).map { "  #{_1.criterion} changed since its row was written" }]
    end

    def broken
      model.rows(:broken).flat_map do |row|
        entry(row.item, "needs #{row.on}, #{row.as}: #{model.fetch(:state, item: row.on).by}")
      end
    end

    def landed_or_gone
      [*model.rows(:landed).flat_map { entry(_1.item, "landed: #{_1.branch}") },
       *model.rows(:gone).flat_map { entry(_1.item, "gone: #{_1.branch}") }]
    end

    def agents
      model.rows(:held, by: :agent).flat_map { entry(_1.item, "since #{Times.show(_1.since)}#{stale(_1.item)}") }
    end

    # Each blocked item with what blocks it first: what it waits on that
    # can move now, and what it needs that broke; failing both, everything
    # it waits on.
    def blocked
      items(:blocked).uniq.flat_map do |id|
        first = [*model.rows(:waits_first, item: id).map(&:on), *model.rows(:broken, item: id).map(&:on)]
        first = model.rows(:waits, item: id).map(&:on) if first.empty?
        entry(id, first.uniq.sort.join(', '))
      end
    end

    def deferred = model.rows(:state, is: :deferred).flat_map { entry(_1.item, _1.by) }

    def drift
      [*model.rows(:stray).map { "  worktree #{_1.path} (#{_1.branch.empty? ? 'detached' : _1.branch}) is named by no pending item" },
       *model.rows(:unknown).map { "  #{_1.of} #{_1.name} is unknown" }]
    end

    def facts_of(id)
      [model.find(:test, item: id)&.then { "  test: #{_1.by}" },
       model.find(:branch, item: id)&.then { "  branch: #{_1.name}#{' (complete)' if holds?(:complete, item: id)}" },
       *model.rows(:needs, item: id).map { "  needs: #{_1.on} (#{status(_1.on)})" },
       *model.rows(:serves, item: id).map { "  serves: #{_1.criterion}" },
       model.find(:replaced, item: id)&.then { "  replaced by: #{_1.by}" },
       (holds?(:promised, item: id) ? "  promised#{model.find(:due, item: id)&.then { " by #{Times.show(_1.at)}" }}" : nil)]
        .compact
    end

    def tree(id, depth) = items(:under, of: id).sort.flat_map { [*line(_1, depth:), *tree(_1, depth + 1)] }
  end
end
