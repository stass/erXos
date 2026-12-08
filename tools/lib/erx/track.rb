# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'doc_links'
require_relative 'error'
require_relative 'line_escape'
require_relative '../../strata/lib/strata'

module Erx
  # The work tracker (docs/design-tracker.md): the facts in docs/track/*.dl,
  # the rules in track.dl beside this file, and plan.md's exit-criteria
  # keywords as the criterion rows. It reads only regular files of the tree,
  # follows no link, and knows nothing of git.
  #
  # One failure path: a refusal of the tree's files or of plan.md, every
  # Strata error and the check's findings all leave as Erx::Error, whose
  # message is one line per refusal or finding. Text from a file name or
  # an argument is escaped where it enters a message, so no line of a
  # message is forged by it.
  module Track
    RULES = 'tools/lib/erx/track.dl'
    PLAN = 'docs/plan.md'
    FACTS = 'docs/track'
    USAGE = 'usage: tools/track [ID | --tag NAME]'
    # A plan.md line that opens a criterion, and the bold keyword it may
    # open with: plan.md's rule "Exit criteria have keywords".
    CRITERION = /\A\* /
    KEYWORD = /\A\* \*\*([a-z][a-z0-9-]*)\.\*\*/
    LEAD_IN = '**Exit criteria.**'

    # A see target: names, one or more, separated by slashes, then an
    # optional anchor.
    SEE = %r{\A(?<path>[\w.-]+(?:/[\w.-]+)*)(?:#(?<anchor>[\w-]+))?\z}

    Criterion = Data.define(:id, :milestone, :line)

    module_function

    # The model of the tree's facts when they hold, else Erx::Error: the
    # findings of the rules, or, when the rules hold, the see targets that
    # reach no file or section.
    def check(root:)
      program = Strata.program(files: [file(root, RULES)], statements: criteria(read(root, PLAN)).map { statement(_1) })
      model = Strata.database(program, files: facts(root)).check!
      links = see_violations(root, model)
      raise Error, links.join("\n") unless links.empty?

      model
    rescue Strata::Rejected => e
      raise Error, e.findings.join("\n")
    rescue Strata::Error => e
      raise Error, e.message
    end

    # The command: prints the views, one item's, or the open items with one
    # tag, and returns the exit status, 2 for a usage error. Every line
    # printed passes through the line escape.
    def main(arguments, root:, out:, err:)
      # No item id begins with a hyphen, so such an argument is an option, and --tag is the one offered.
      view = case arguments
             in [] then ->(model) { views(model) }
             in ['--tag', name] then ->(model) { tagged(model, name) }
             in [name] unless name.start_with?('-') then ->(model) { item(model, name) }
             else return usage(err)
             end
      view.call(check(root:)).each { out.puts(LineEscape.escape(_1)) }
      0
    rescue Error => e
      e.message.each_line(chomp: true) { err.puts(LineEscape.escape(_1)) }
      1
    end

    def usage(err)
      err.puts(USAGE)
      2
    end
    private_class_method :usage

    # plan.md's criteria, in one pass over its lines. Three things change
    # as it goes: the milestone, named by the last `## ` heading; whether
    # the lead-in was just seen, which only blank lines may follow before
    # its list; and the list being read, which runs through criteria,
    # their indented continuations and blank lines, and ends at any other
    # line. A list is tracked when one of its criteria opens with a
    # keyword, and then all must.
    def criteria(text)
      milestone = nil
      lead_in = false
      list = nil
      lists = []
      text.each_line.with_index(1) do |line, number|
        if line.start_with?('## ')
          milestone = line.delete_prefix('## ').split(':', 2).first.to_s.strip
          lead_in = false
          list = nil
        elsif line.start_with?(LEAD_IN)
          lead_in = true
          list = nil
        elsif line.match?(CRITERION) && (lead_in || list)
          if list.nil?
            list = []
            lists << list
          end
          lead_in = false
          list << Criterion.new(id: line[KEYWORD, 1], milestone:, line: number)
        elsif !line.strip.empty? && !line.match?(/\A[ \t]/)
          lead_in = false
          list = nil
        end
      end
      lists.select { |criteria| criteria.any?(&:id) }.flat_map { |criteria| keyed(criteria) }
    end

    def keyed(list)
      missing = list.find { _1.id.nil? }
      raise Error, "#{PLAN}:#{missing.line}: an exit criterion without a keyword in a list that has them" if missing
      raise Error, "#{PLAN}:#{list.first.line}: exit criteria under no milestone heading" if list.first.milestone.nil?

      list
    end
    private_class_method :keyed

    def statement(criterion)
      args = { id: criterion.id, milestone: criterion.milestone }.map do |column, value|
        Strata::Syntax::Arg.new(column:, value: Strata::Syntax::Const.new(value:, base: nil, at: nil), at: nil)
      end
      Strata::Syntax::Fact.new(atom: Strata::Syntax::Atom.new(relation: :criterion, args:, at: nil), at: nil)
    end
    private_class_method :statement

    # Each see target, parsed once by SEE (one that is not of its form is
    # refused here), then checked by the document-link checker as a link
    # held as data: the path a regular file of the tree, the anchor one of
    # its Markdown headings' anchors. A path that is no regular file is left
    # out of the listing, so the checker reports it.
    def see_violations(root, model)
      targets = model.rows(:see).map do |see|
        form = SEE.match(see.target) or raise Error, "track: item #{see.item} sees #{LineEscape.escape(see.target)}, " \
                                                     'which is no path[#anchor]'
        ["track item #{see.item}", form[:path], form[:anchor]]
      end
      listed = targets.map { _1[1] }.uniq.select { regular?(root, _1) }
      documents = listed.select { DocLinks.document?(_1) }.to_h { [_1, read(root, _1)] }
      DocLinks.target_violations(targets, documents:, listed:)
    end
    private_class_method :see_violations

    def facts(root)
      directory = file(root, FACTS, directory: true)
      Dir.children(directory).select { _1.end_with?('.dl') }.sort.map { file(root, "#{FACTS}/#{_1}") }
    end
    private_class_method :facts

    def read(root, relative)
      text = File.read(file(root, relative), encoding: Encoding::UTF_8)
      raise Error, "#{LineEscape.escape(relative)}: not valid UTF-8" unless text.valid_encoding?

      text
    end
    private_class_method :read

    # The path of a regular file (or directory) of the tree, else Erx::Error.
    def file(root, relative, directory: false)
      raise Error, not_a_file(relative) unless regular?(root, relative, directory:)

      File.join(root, relative)
    end
    private_class_method :file

    # Whether a relative path names a regular file (or directory) of the
    # tree: each component is an entry of its parent spelled exactly so,
    # which no empty, "." or ".." component is, so the path stays below the
    # root and a file system that ignores case answers as one that does not;
    # and lstat shows each to be a directory and the last a regular file.
    # lstat reports a link as a link, so a link is refused where Strata's
    # reader, which opens a path with File.open, would follow it.
    def regular?(root, relative, directory: false)
      parts = relative.split('/', -1)
      return false if parts.empty?

      parts.each_index.all? do |index|
        next false unless Dir.children(File.join(root, *parts[0...index])).include?(parts[index])

        stat = File.lstat(File.join(root, *parts[0..index]))
        index == parts.size - 1 && !directory ? stat.file? : stat.directory?
      end
    rescue SystemCallError
      false
    end
    private_class_method :regular?

    def not_a_file(relative) = "track: #{LineEscape.escape(relative)} is not a regular file of the tree"
    private_class_method :not_a_file

    # The views, each a heading and one line per item.
    def views(model)
      questions = model.rows(:on_user).to_h { [_1.item, _1.question] }
      [
        'on the user:', *sorted(model, questions.keys).flat_map { [item_line(_1), "    #{questions.fetch(_1.id)}"] },
        'ready:', *item_lines(model, model.rows(:ready).map(&:item)),
        *model.rows(:holds_up).group_by(&:milestone).sort.flat_map do |milestone, rows|
          ["holds up #{milestone}:", *item_lines(model, rows.map(&:item))]
        end,
        'unserved criteria:', *model.rows(:unserved).map { "  #{_1.criterion} #{_1.milestone}" },
        'out of ideas:', *item_lines(model, model.rows(:out_of_ideas).map(&:item))
      ]
    end
    private_class_method :views

    # The open items with one tag, under the tag as a heading. The name is
    # matched as text, as an item's is, so a name outside the closed set is
    # simply no tag.
    def tagged(model, name)
      tag = model.rows(:tag_name).find { _1.name.to_s == name }
      raise Error, "track: no tag #{LineEscape.escape(name)}" unless tag

      ["#{tag.name}:", *item_lines(model, model.rows(:open_tagged, tag: tag.name).map(&:item))]
    end
    private_class_method :tagged

    # The items of some ids, by severity rank and then id.
    def sorted(model, ids)
      items = model.rows(:item).to_h { [_1.id, _1] }
      rank = model.rows(:severity).to_h { [_1.name, _1.rank] }
      ids.uniq.map { items.fetch(_1) }.sort_by { [rank.fetch(_1.severity), _1.id] }
    end
    private_class_method :sorted

    def item_lines(model, ids) = sorted(model, ids).map { item_line(_1) }
    private_class_method :item_lines

    def item_line(item) = "  #{item.id} #{item.severity} #{item.title}"
    private_class_method :item_line

    # One item's lines. The name is matched as text, so a name that is no
    # Strata symbol is simply no item.
    def item(model, name)
      found = model.rows(:item).find { _1.id.to_s == name }
      raise Error, "track: no item #{LineEscape.escape(name)}" unless found

      id = found.id
      [
        "#{found.id} #{found.severity} #{found.title}",
        "state: #{state(model, id)}",
        *model.rows(:body, item: id).flat_map { |body| body.text.split("\n").map { _1.empty? ? '' : "  #{_1}" } },
        *model.rows(:tag, item: id).map { "tag: #{_1.name}" },
        *model.rows(:see, item: id).map { "see: #{_1.target}" },
        *model.rows(:serves, item: id).map { "serves: #{_1.criterion}" },
        *model.rows(:needs, item: id).map { "needs: #{_1.on} (#{state(model, _1.on)})" },
        *model.rows(:needs, on: id).map { "needed by: #{_1.item}" },
        *model.rows(:asks, item: id).map { "asks: #{_1.question}" },
        *model.rows(:idea, item: id).flat_map do |idea|
          ["idea #{idea.name} #{idea.verdict}: #{idea.claim}", "  evidence: #{idea.evidence}"]
        end
      ]
    end
    private_class_method :item

    def state(model, id)
      closed = model.rows(:closed, item: id).first
      closed ? "closed #{closed.as}: #{closed.note}" : 'open'
    end
    private_class_method :state
  end
end
