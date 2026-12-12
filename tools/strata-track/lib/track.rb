# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "strata"

# The work tracker (README.md): items stated as Strata facts in a
# project's .dl files, the rules in track.dl beside this library's
# directory, and the views those rules derive. It reads only regular
# files inside the project and follows no link; it knows nothing of git.
#
# One failure path: a refusal of a project file, an extension's refusal,
# every Strata error and every finding leave check as Track::Error, whose
# message is one line per refusal or finding. Text from a file name or an
# argument is escaped where it enters a message, so it cannot forge a
# line of one, and main escapes every line it prints.
module Track
  class Error < StandardError; end

  RULES = File.expand_path("../track.dl", __dir__)
  FACTS = "track"
  USAGE = "usage: track [--all | ID | --tag NAME]"

  # What a project adds to the tracker (README.md, "The extension
  # point"): rules, a String of Strata rules text such as a relation's
  # declaration; statements, called with the project root, giving Strata
  # statements (built with Track.fact) that enter the program beside the
  # rules, so no facts file may state their relations; and findings,
  # called with the checked model and the root, giving one line per
  # finding of the project's own checks. A refusal in either callable is
  # raised as Track::Error.
  Extension = Data.define(:rules, :statements, :findings) do
    def initialize(rules: "", statements: ->(_root) { [] }, findings: ->(_model, _root) { [] }) = super
  end
  NONE = Extension.new

  # Format characters, separators, fillers and variation selectors, with
  # every control: what can drive a terminal or hide text from a reader.
  UNSAFE = /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\u034F\u115F\u1160\u3164\uFFA0\uFE00-\uFE0F\u{E0100}-\u{E01EF}]/

  # The relations the item view prints by name; every other relation a
  # facts file may state with an item column prints in the generic form.
  SHOWN = %i[body closed needs serves asks idea tag].freeze

  # The short views list items of this severity rank or more severe,
  # critical and high; the others they count.
  LISTED_RANK = 2

  module_function

  # The model of the project's facts when they hold, each item in the
  # file named after it, else Track::Error.
  def check(root:, facts: FACTS, extension: NONE)
    program = Strata.program(files: [RULES], text: [extension.rules], name: "(extension)",
                             statements: extension.statements.call(root))
    files = sources(root, facts)
    database = Strata.database(program, text: files.map(&:text), name: files.map(&:name))
    placed = misplaced(database, files)
    raise Error, placed.join("\n") unless placed.empty?

    model = database.check!
    found = extension.findings.call(model, root)
    raise Error, found.map { escape(_1) }.join("\n") unless found.empty?

    model
  rescue Strata::Rejected => e
    raise Error, e.findings.join("\n")
  rescue Strata::Error => e
    raise Error, e.message
  end

  # The command: prints the views, one item's lines, or the open items
  # with one tag, and returns the exit status: 0, 1 on a refusal or
  # finding, 2 on a usage error. Every line it prints passes through
  # escape, by default Track.escape; a project whose terminal output has
  # an escaping function of its own passes that one.
  def main(arguments, root:, out:, err:, facts: FACTS, extension: NONE, escape: method(:escape))
    # No item id begins with a hyphen, so such an argument is an option.
    view = case arguments
           in [] then ->(model) { views(model, all: false) }
           in ["--all"] then ->(model) { views(model, all: true) }
           in ["--tag", name] then ->(model) { tagged(model, name) }
           in [name] unless name.start_with?("-") then ->(model) { item(model, name) }
           else return usage(err)
           end
    view.call(check(root:, facts:, extension:)).each { out.puts(escape.call(_1)) }
    0
  rescue Error => e
    e.message.each_line(chomp: true) { err.puts(escape.call(_1)) }
    1
  end

  # The text of a regular file of the project, relative names its path
  # below root. Each component must be an entry of its parent spelled
  # exactly so, which no empty, "." or ".." component is, so the path
  # stays inside the project and a file system that ignores case answers
  # as one that does not; and each is checked with lstat, so a link
  # anywhere on the path is refused.
  def read(root, relative) = opened(root, relative, checked(root, relative, directory: false))

  # The file read as read does, given the lstat of the path. It is opened
  # without following a link, and must be the file lstat saw, so a
  # directory swapped for a link after the check is refused too; NONBLOCK
  # keeps a special file swapped in from blocking the open.
  def opened(root, relative, seen)
    text = File.open(File.join(root, relative), File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
      stat = file.stat
      raise Error, not_a_file(relative) unless stat.file? && stat.nlink == 1 && [stat.dev, stat.ino] == [seen.dev, seen.ino]

      file.read.force_encoding(Encoding::UTF_8)
    end
    raise Error, "track: #{escape(relative)} is not valid UTF-8" unless text.valid_encoding?

    text
  rescue SystemCallError
    raise Error, not_a_file(relative)
  end
  private_class_method :opened

  # The Strata statement that states one row: Track.fact(:criterion, id: "beta", milestone: "1.0").
  def fact(relation, **columns)
    args = columns.map do |column, value|
      Strata::Syntax::Arg.new(column:, value: Strata::Syntax::Const.new(value:, base: nil, at: nil), at: nil)
    end
    Strata::Syntax::Fact.new(atom: Strata::Syntax::Atom.new(relation:, args:, at: nil), at: nil)
  end

  # Text as one printable line: every unsafe character becomes <U+XXXX>,
  # every byte of invalid UTF-8 <0xXX>.
  def escape(text)
    String.new(text, encoding: Encoding::UTF_8)
          .scrub { |bytes| bytes.unpack("C*").map { format("<0x%02X>", _1) }.join }
          .gsub(UNSAFE) { format("<U+%04X>", _1.ord) }
  end

  def usage(err)
    err.puts(USAGE)
    2
  end
  private_class_method :usage

  # A facts file read: its name as messages print it, its text, and the
  # item it holds, the file's name less .dl, or nil for a file of the
  # facts directory itself, which holds facts of no item.
  Source = Data.define(:name, :text, :item)

  # The facts files, in name order: each .dl file of the facts directory,
  # and each .dl file of each of its directories, the areas, one file an
  # item. Any other regular file, such as an area's README.md, is not a
  # facts file; an entry that is no regular file or directory, or a
  # directory inside an area, is refused, not skipped, so no facts go
  # unread. A name that starts with a dot, such as an editor's lock
  # file, is no entry.
  def sources(root, facts)
    checked(root, facts, directory: true)
    entries(root, facts, areas: true).flat_map do |relative, stat|
      next [[relative, stat, nil]] unless stat.directory?

      entries(root, relative, areas: false).map { |file, seen| [file, seen, File.basename(file, ".dl")] }
    end.map { |relative, seen, item| Source.new(name: escape(relative), text: opened(root, relative, seen), item:) }
  end
  private_class_method :sources

  # The .dl entries of a directory of the project, and with areas its
  # directories, as [relative path, lstat] pairs in name order.
  def entries(root, directory, areas:)
    Dir.children(File.join(root, directory)).reject { _1.start_with?(".") }.sort.filter_map do |name|
      relative = "#{directory}/#{name}"
      stat = File.lstat(File.join(root, relative))
      raise Error, not_a_file(relative) unless stat.file? || (areas && stat.directory?)

      [relative, stat] if name.end_with?(".dl") || stat.directory?
    end
  rescue SystemCallError
    raise Error, not_a_file(directory, directory: true)
  end
  private_class_method :entries

  # The placement check: each row stated where it does not belong, one
  # line each. Every row of an item (the item itself, or a row whose item
  # column names it) must be stated in that item's file, and every row of
  # an item's file must be that item's, so the file named after an item
  # holds the item and nothing else; and an item's file that states no
  # item. A misplaced row names the file it belongs in: the item's own
  # file where one states it, else AREA/ID.dl. The rules cannot see
  # which file a row came from, so check runs this over the database
  # before them.
  def misplaced(database, files)
    owners = database.program.relations.transform_values { _1.column_names.index(_1.name == :item ? :id : :item) }
    first = database.program.sources.size
    stated = database.stated.filter_map { |row| [row, files.fetch(row.at.source - first)] if row.at.source >= first }
    homes = stated.filter_map { |row, file| file if row.relation == :item && row.values.fetch(owners.fetch(:item)).to_s == file.item }
    home = homes.to_h { [_1.item, _1.name] }
    rows = stated.filter_map do |row, file|
      index = owners.fetch(row.relation)
      owner = index && row.values.fetch(index).to_s
      next if owner == file.item

      place = "#{file.name}:#{row.at.line}"
      next "#{place}: item #{escape(owner)}'s #{row.relation} row belongs in its own file, #{home.fetch(owner) { "AREA/#{escape(owner)}.dl" }}" if owner

      "#{place}: #{row.relation} is of no item, so its row belongs in a .dl file of the facts directory itself"
    end
    rows + (files.select(&:item) - homes).map { "#{_1.name}: states no item #{escape(_1.item)}" }
  end

  def checked(root, relative, directory:)
    parts = relative.split("/", -1)
    raise Error, not_a_file(relative, directory:) if parts.empty? || parts.any? { ["", ".", ".."].include?(_1) }

    parts.each_index.map do |index|
      raise Error, not_a_file(relative, directory:) unless Dir.children(File.join(root, *parts[0...index])).include?(parts[index])

      stat = File.lstat(File.join(root, *parts[0..index]))
      file = index == parts.size - 1 && !directory
      raise Error, not_a_file(relative, directory:) unless file ? stat.file? : stat.directory?

      stat
    end.last
  rescue SystemCallError
    raise Error, not_a_file(relative, directory:)
  end
  private_class_method :checked

  def not_a_file(relative, directory: false) =
    "track: #{escape(relative)} is not a #{directory ? 'directory' : 'regular file'} of the project"
  private_class_method :not_a_file

  # The views: the open and the closed items counted by severity, then
  # each view as a heading that counts its items by severity and one line
  # per item, by severity rank and then id. Short, as track prints them,
  # a view lists only its critical and high items and says how many it
  # leaves out; with all, as track --all prints them, every item. The
  # questions on the user are always listed whole.
  def views(model, all:)
    items = model.rows(:item).to_h { [_1.id, _1] }
    rank = model.rows(:severity).to_h { [_1.name, _1.rank] }
    sorted = ->(ids) { ids.uniq.map { items.fetch(_1) }.sort_by { [rank.fetch(_1.severity), _1.id] } }
    counted = lambda do |ids|
      tally = sorted.call(ids).map(&:severity).tally
      rank.keys.sort_by { rank.fetch(_1) }.map { "#{tally.fetch(_1, 0)} #{_1}" }.join(", ")
    end
    view = lambda do |heading, ids|
      listed = sorted.call(ids)
      shown = all ? listed : listed.select { rank.fetch(_1.severity) <= LISTED_RANK }
      left = listed.size - shown.size
      ["#{heading}: #{counted.call(ids)}", *shown.map { item_line(_1) },
       *("  and #{left} of lower severity: track --all lists them" if left.positive?)]
    end
    questions = model.rows(:on_user).to_h { [_1.item, _1.question] }
    open = model.rows(:open).map(&:item)
    [
      "open: #{counted.call(open)}",
      "closed: #{counted.call(items.keys - open)}",
      "on the user: #{questions.size}", *sorted.call(questions.keys).flat_map { [item_line(_1), "    #{questions.fetch(_1.id)}"] },
      *view.call("ready", model.rows(:ready).map(&:item)),
      *model.rows(:holds_up).group_by(&:milestone).sort.flat_map { |milestone, rows| view.call("holds up #{milestone}", rows.map(&:item)) },
      "unserved criteria:", *model.rows(:unserved).map { "  #{_1.criterion} #{_1.milestone}" },
      *view.call("out of ideas", model.rows(:out_of_ideas).map(&:item))
    ]
  end
  private_class_method :views

  def item_line(item) = "  #{item.id} #{item.severity} #{item.title}"
  private_class_method :item_line

  # The open items with one tag, under the tag as a heading. The name is
  # matched as text, as an item's is, so a name outside the project's set
  # is simply no tag.
  def tagged(model, name)
    tag = model.rows(:tag_name).find { _1.name.to_s == name }
    raise Error, "track: no tag #{escape(name)}" unless tag

    items = model.rows(:item).to_h { [_1.id, _1] }
    rank = model.rows(:severity).to_h { [_1.name, _1.rank] }
    tagged = model.rows(:open_tagged, tag: tag.name).map { items.fetch(_1.item) }
    ["#{tag.name}:", *tagged.sort_by { [rank.fetch(_1.severity), _1.id] }.map { item_line(_1) }]
  end
  private_class_method :tagged

  # One item's lines, its body last, a line of output for each of its
  # lines. The name is matched as text, so a name that is no Strata
  # symbol is simply no item.
  def item(model, name)
    found = model.rows(:item).find { _1.id.to_s == name }
    raise Error, "track: no item #{escape(name)}" unless found

    id = found.id
    [
      "#{id} #{found.severity} #{found.title}",
      "state: #{state(model, id)}",
      *model.rows(:serves, item: id).map { "serves: #{_1.criterion}" },
      *model.rows(:needs, item: id).map { "needs: #{_1.on} (#{state(model, _1.on)})" },
      *model.rows(:needs, on: id).map { "needed by: #{_1.item}" },
      *model.rows(:asks, item: id).map { "asks: #{_1.question}" },
      *model.rows(:tag, item: id).map { "tag: #{_1.name}" },
      *model.rows(:idea, item: id).flat_map do |idea|
        ["idea #{idea.name} #{idea.verdict}: #{idea.claim}", "  evidence: #{idea.evidence}"]
      end,
      *extended(model, id),
      *model.rows(:body, item: id).flat_map { |body| ["", *body.text.split("\n").map { _1.empty? ? "" : "  #{_1}" }] }
    ]
  end
  private_class_method :item

  # The item's rows of the relations an extension declares for facts
  # files to state: "see: docs/parser.md", the item column left out.
  def extended(model, id)
    stated = model.program.fixed_relations
    model.program.relations.values
         .select { _1.by_name.key?(:item) && !SHOWN.include?(_1.name) && !stated.key?(_1.name) }
         .sort_by(&:name)
         .flat_map { |relation| model.rows(relation.name, item: id).map { "#{relation.name}: #{_1.to_h.except(:item).values.join(' ')}" } }
  end
  private_class_method :extended

  def state(model, id)
    closed = model.rows(:closed, item: id).first
    closed ? "closed #{closed.as}: #{closed.note}" : "open"
  end
  private_class_method :state
end
