# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "fileutils"
require "strata"
require "track"

module Track
  # One facts file of an area, as the tracker read it before an area was a
  # directory (README.md, "The facts"), split into the files it is now:
  # AREA/ID.dl for each item, holding the item's block and the comments
  # above it; AREA/README.md for the file's leading comment; and AREA.dl
  # for any facts of no item, kept where they were. A branch that appended
  # an item to an area's file runs it on that file after rebasing.
  #
  # plan is the pure part: the files a text splits into, decided whole
  # before anything is written. apply writes them, refusing the whole
  # split when a file it would write exists with other text, so a split
  # run twice, or over items already split, writes nothing new.
  module Split
    # What one area's text splits into: the README.md text or nil, each
    # item's [id, text], and the text of the facts of no item or nil.
    Plan = Data.define(:readme, :items, :rest)

    # A line that is a comment, or only blanks.
    COMMENT = /\A\s*#/
    BLANK = /\A\s*\z/

    module_function

    # The command: track-split FILE..., each FILE an area's facts file, a
    # .dl file of the facts directory (track/parser.dl), split beside it
    # (track/parser/). Returns the exit status: 0, 1 on a refusal, 2 on a
    # usage error.
    def main(arguments, root:, err:, facts: Track::FACTS)
      return usage(err) if arguments.empty? || arguments.any? { _1.start_with?("-") || !_1.end_with?(".dl") }

      arguments.each do |relative|
        refuse(relative, "is no area's file, #{facts}/AREA.dl") unless File.dirname(relative) == facts && !File.basename(relative).start_with?(".")
        apply(root, relative, plan(Track.read(root, relative), name: relative))
      end
      0
    rescue Track::Error => e
      e.message.each_line(chomp: true) { err.puts(Track.escape(_1)) }
      1
    end

    # The files text splits into. Each statement's lines run from the
    # comments above it, up to the next statement's; the comments above
    # the first are its own only when no blank line parts them from it,
    # and the lines before that are the file's leading comment. Two
    # statements on one line, one of them an item's, are refused, as is
    # an id stated twice. The facts of no item keep their lines as they
    # were, items taken out from between them.
    def plan(text, name:)
      lines = text.lines
      statements = Strata.parse(text, role: :facts, name:)
      starts = statements.map { _1.at.line - 1 }
      notyped = statements.find { item?(_1) && !id(_1).is_a?(Symbol) }
      refuse(name, "line #{notyped.at.line}: an item's id is not a symbol") if notyped
      refuse(name, "an item shares a line with another statement") if
        statements.each_cons(2).any? { |a, b| (id(a) || id(b)) && !alone?(lines, b) }
      firsts = starts.each_with_index.map { |start, index| attached(lines, start, after: index.zero? ? 0 : starts[index - 1] + 1, first: index.zero?) }
      chunks = firsts.zip([*firsts.drop(1), lines.size]).map { |from, to| lines[from...to] }
      items = statements.zip(chunks).filter_map { |statement, chunk| [id(statement), trimmed(chunk)] if id(statement) }
      twice = items.map(&:first).tally.find { _2 > 1 }
      refuse(name, "item #{twice.first} is stated twice") if twice
      rest = statements.zip(chunks).reject { id(_1.first) }.flat_map(&:last)
      Plan.new(readme: readme(lines[0...firsts.fetch(0, lines.size)]), items:, rest: rest.empty? ? nil : trimmed(rest))
    rescue Strata::Error => e
      raise Track::Error, e.message
    end

    # Where a statement's lines begin: after the code before it, over
    # blank lines and comments; for the first statement, over the
    # comments right above it only.
    def attached(lines, start, after:, first:)
      takes = first ? ->(line) { line.match?(COMMENT) } : ->(line) { line.match?(COMMENT) || line.match?(BLANK) }
      from = start
      from -= 1 while from > after && takes.call(lines[from - 1])
      from += 1 while from < start && lines[from].match?(BLANK)
      from
    end
    private_class_method :attached

    # Whether nothing but blanks precedes the statement on its line, so
    # the statement before it ends on an earlier line.
    def alone?(lines, statement) = lines[statement.at.line - 1][0, statement.at.column - 1].strip.empty?
    private_class_method :alone?

    def item?(statement) = (statement.is_a?(Strata::Syntax::Block) ? statement.head : statement.atom).relation == :item
    private_class_method :item?

    # The id of an item's statement, a block or a lone fact, else nil.
    def id(statement)
      atom = statement.is_a?(Strata::Syntax::Block) ? statement.head : statement.atom
      atom.relation == :item && atom.args.find { _1.column == :id }&.value&.value
    end
    private_class_method :id

    def trimmed(lines) = lines.reverse.drop_while { _1.match?(BLANK) }.reverse.join.then { _1.end_with?("\n") ? _1 : "#{_1}\n" }
    private_class_method :trimmed

    # The leading comment as Markdown, each line less its "# ".
    def readme(lines)
      text = lines.map { _1.sub(/\A\s*# ?/, "").sub(/\A\s+\z/, "\n") }.join.strip
      text.empty? ? nil : "#{text}\n"
    end
    private_class_method :readme

    # Writes the plan beside the area's file and removes the file, or
    # replaces it with one holding only the facts of no item, written
    # beside it under a dot name (which track skips) and renamed over it,
    # so the write never goes through the old file's inode.
    # The ids are symbols, so each item's path stays in the area. The area
    # must be a directory, not a link, and each file is created without
    # following a link; one that exists already (lstat sees a link too) is
    # read as a project file and must hold the same text.
    def apply(root, relative, plan)
      area = relative.delete_suffix(".dl")
      writes = [*plan.items.map { |id, text| ["#{area}/#{id}.dl", text] }, *(plan.readme && [["#{area}/README.md", plan.readme]])]
      directory = File.join(root, area)
      Dir.mkdir(directory) unless File.exist?(directory) || File.symlink?(directory)
      refuse(area, "is not a directory of the project") unless File.lstat(directory).directory?
      fresh = writes.reject { |path, text| present?(root, path) && (Track.read(root, path) == text || refuse(path, "exists with other text; merge it by hand")) }
      fresh.each do |path, text|
        File.open(File.join(root, path), File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW) { _1.write(text) }
      end
      return File.delete(File.join(root, relative)) unless plan.rest

      kept = File.join(root, File.dirname(relative), ".#{File.basename(relative)}.split")
      File.open(kept, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW) { _1.write(plan.rest) }
      File.rename(kept, File.join(root, relative))
    rescue SystemCallError => e
      refuse(relative, "#{e.message}; what it wrote before that stays")
    end

    def present?(root, path) = File.exist?(File.join(root, path)) || File.symlink?(File.join(root, path))
    private_class_method :present?
    private_class_method :apply

    def refuse(name, why) = raise(Track::Error, "track-split: #{Track.escape(name)}: #{why}")
    private_class_method :refuse

    def usage(err)
      err.puts("usage: track-split AREA.dl...")
      2
    end
    private_class_method :usage
  end
end
