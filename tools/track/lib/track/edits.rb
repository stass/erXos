# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # The edits of one write: `add RELATION COLUMN=VALUE...` states a row and
  # `drop RELATION COLUMN=VALUE...` retracts every row matching the columns
  # given, edits joined by "+". They apply in order to a database, which
  # the caller then checks once.
  module Edits
    VERBS = %w[add drop].freeze
    NAME = /\A[a-z][a-z0-9_]*\z/

    # One edit; columns maps each column given to its text.
    Edit = Data.define(:verb, :relation, :columns) do
      def to_s = [verb, relation, *columns.map { |name, text| "#{name}=#{text}" }].join(" ")
    end

    module_function

    def parse(argv)
      argv.slice_before("+").map { _1.first == "+" ? _1.drop(1) : _1 }.map { edit(_1) }
    end

    # The database after the edits. now is the time a time column left out
    # takes; criteria.call gives the adapter's criteria by id, read only
    # when a row names one.
    def apply(database, edits, now:, criteria:)
      edits.reduce(database) do |db, edit|
        relation = store_relation(db.program, edit)
        values = edit.columns.to_h { |name, text| [name, value(relation, edit, name, text)] }
        edit.verb == "add" ? add(db, relation, edit, values, now:, criteria:) : drop(db, relation, edit, values)
      end
    end

    def edit(words)
      bad = words.find { !_1.dup.force_encoding(Encoding::UTF_8).valid_encoding? }
      raise UsageError, "#{bad.inspect}: a word of an edit is not valid UTF-8" if bad

      verb, relation, *pairs = words.map { _1.dup.force_encoding(Encoding::UTF_8) }
      usage(words.join(" "), "an edit is add or drop, a relation and COLUMN=VALUE pairs") unless VERBS.include?(verb)
      usage(words.join(" "), "a relation is a name") unless relation&.match?(NAME)
      columns = pairs.map { _1.split("=", 2) }
      columns.each { |name, text| usage(words.join(" "), "#{name} is not COLUMN=VALUE") unless name&.match?(NAME) && text }
      given = columns.map(&:first)
      usage(words.join(" "), "a column is given twice") unless given.uniq.size == given.size
      Edit.new(verb:, relation: relation.to_sym, columns: columns.to_h { [_1.to_sym, _2] })
    end

    def store_relation(program, edit)
      usage(edit, "#{edit.relation} is not a store relation") unless Rules::STORE.include?(edit.relation)
      program[edit.relation]
    end

    # A column's text read by the column's base type: a name for a symbol,
    # the text itself for a string, a UTC time for a time column.
    def value(relation, edit, name, text)
      column = relation.find_column(name) || usage(edit, "#{relation.name} has no column #{name}")
      case column.base
      when :symbol then text.match?(NAME) ? text.to_sym : usage(edit, "#{name} must be a name: #{text}")
      when :string then utf8(edit, name, text)
      else Times.column?(column) ? Times.parse(text) : usage(edit, "#{name} is not a time column")
      end
    end

    # A row naming a criterion takes the criterion's current digest as its
    # text, so it must name one the adapter gives.
    def add(db, relation, edit, values, now:, criteria:)
      criterion = values[:criterion]
      if criterion && relation.find_column(:text) && !criteria.call.key?(criterion)
        raise Refusal, "#{edit}: the adapter gives no criterion #{criterion}"
      end

      row_values = relation.columns.to_h do |column|
        [column.name, values.fetch(column.name) { default(column, edit, now:, text: -> { criteria.call[criterion]&.text }) }]
      end
      db.with(build(relation, edit, row_values))
    rescue Strata::RowError
      raise Refusal, "#{edit}: the row is already stated"
    end

    # A time column left out is the time of the write; a text column, the
    # digest of the criterion the row names.
    def default(column, edit, now:, text:)
      return now if Times.column?(column)

      (column.name == :text && text.call) || usage(edit, "#{column.name} is missing")
    end

    def drop(db, relation, edit, values)
      subject = relation.columns.first.name
      usage(edit, "a drop gives #{subject}, the row's subject") unless values.key?(subject)
      usage(edit, "a drop of held gives name, the holder it expects") if relation.name == :held && !values.key?(:name)
      rows = matching(db, relation, edit, values)
      raise Refusal, "#{edit}: matches nothing" if rows.empty?

      db.without(*rows)
    end

    def build(relation, edit, values)
      relation.row.new(**values)
    rescue Strata::ValueError => e
      usage(edit, e.message)
    end

    # Text from the command line as UTF-8, whatever encoding the process
    # gave it.
    def utf8(edit, name, text)
      value = text.dup.force_encoding(Encoding::UTF_8)
      value.valid_encoding? ? value : usage(edit, "#{name} is not valid UTF-8")
    end

    # The rows a drop names. A value Strata cannot hold, which an add would
    # refuse in build, is a usage error here too.
    def matching(db, relation, edit, values)
      db.rows(relation.name, **values).to_a
    rescue Strata::ValueError => e
      usage(edit, e.message)
    end

    def usage(edit, message) = raise(UsageError, "#{edit}: #{message}")

    private_class_method :edit, :store_relation, :value, :add, :default, :drop, :build, :utf8, :matching, :usage
  end
end
