# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require_relative 'runner'
require_relative 'bounded_file'
require_relative 'book/html'

module Erx
  # Every `FDn` that CLAUDE.md, a document under docs/ or a file of docs/track (an
  # item's .dl or an area's README.md) cites names a row of
  # the downsides table in docs/design-fiasco.md, and no row number is used twice.
  # The rows are the lines `| FDn |` of that document's downsides section alone.
  #
  # The users' account of the table is docs/guide/fiasco-downsides.md: one section
  # per row, in plain language, under the heading of the group it belongs to. The
  # table stays the one list; the page holds only what the table does not say,
  # and a section's mark records the row's digest (what Fiasco does instead and what
  # it means) that its text was written against. A row that
  # has no section, a section with no row, or a row that changed since its section
  # was written fails the check, so the page never describes a row the table has
  # replaced. The release notes carry the same sections, rendered from the page
  # (release_notes_html), never copied.
  module FiascoDownsides
    TABLE_DOCUMENT = 'docs/design-fiasco.md'
    SECTION_HEADING = "## Downsides against erXos's kernel"
    ROW = /\A\| (FD\d+) \|/
    CITATION = /\bFD\d+\b/
    MAXIMUM_BYTES = 32 * 1024 * 1024

    GUIDE_DOCUMENT = 'docs/guide/fiasco-downsides.md'
    # The two headings the guide's rows sit under: a development build runs
    # trusted code only, so a row that needs untrusted code is moot there.
    MATTERS = 'What still matters on a development build'
    MOOT = 'What a development build makes moot'
    GROUPS = [MATTERS, MOOT].freeze
    COLUMNS = 6
    GUIDE_ROW = /\A### (FD\d+): (\S.*)\z/
    GUIDE_MARK = /\A<!-- row ([0-9a-f]{12}) -->\z/

    Mention = Data.define(:id, :line)
    GuideSection = Data.define(:id, :title, :paragraphs, :digest, :group, :line)

    module_function

    # The table rows of the document's downsides section, in document order.
    def rows(text) = table_lines(text).map { |id, number, _line| Mention.new(id: id, line: number) }

    # Each row's digest, by id: the first twelve hex digits of the SHA-256 of
    # the two cells that say what Fiasco does instead and what it means. The first row of an id counts; a repeat is reported apart.
    def digests(text)
      table_lines(text).each_with_object({}) do |(id, number, line), found|
        cells = line.chomp.delete_prefix('| ').delete_suffix(' |').split(' | ')
        unless cells.size == COLUMNS
          raise Error, "#{TABLE_DOCUMENT}:#{number}: #{id} has #{cells.size} columns, expected #{COLUMNS}"
        end

        found[id] ||= Digest::SHA256.hexdigest(cells.values_at(3, 4).join("\n"))[0, 12]
      end
    end

    # The citations in the text, in document order.
    def citations(text)
      text.each_line.with_index(1).flat_map do |line, number|
        line.scan(CITATION).map { |id| Mention.new(id: id, line: number) }
      end
    end

    # Diagnostics for a table text and the documents (path => text) that cite it; empty when sound.
    def violations(table_text:, documents:)
      table = rows(table_text)
      return ["#{TABLE_DOCUMENT}: no table rows under \"#{SECTION_HEADING}\""] if table.empty?

      by_id = table.group_by(&:id)
      repeated = by_id.values.flat_map do |same|
        same.drop(1).map { |row| "#{TABLE_DOCUMENT}:#{row.line}: #{row.id} repeats the row at line #{same.first.line}" }
      end
      dangling = documents.sort.flat_map do |path, text|
        citations(text).reject { |cited| by_id.key?(cited.id) }
                       .map { |cited| "#{path}:#{cited.line}: #{cited.id} has no row in #{TABLE_DOCUMENT}" }
      end
      repeated + dangling
    end

    # Diagnostics for the guide's account of the table; empty when every row has
    # its section, written against the row as it stands.
    def guide_violations(table_text:, guide_text:)
      current = digests(table_text)
      sections = guide_sections(guide_text).group_by(&:id)
      missing = (current.keys - sections.keys).map { |id| "#{GUIDE_DOCUMENT}: #{id} has no section" }
      unknown = sections.reject { |id, _| current.key?(id) }
                        .map { |id, found| "#{GUIDE_DOCUMENT}:#{found.first.line}: #{id} has no row in #{TABLE_DOCUMENT}" }
      repeated = sections.values.flat_map do |found|
        found.drop(1).map { |row| "#{GUIDE_DOCUMENT}:#{row.line}: #{row.id} repeats the section at line #{found.first.line}" }
      end
      stale = sections.filter_map do |id, found|
        next unless current.key?(id) && found.first.digest != current.fetch(id)

        "#{GUIDE_DOCUMENT}:#{found.first.line}: #{id}'s row changed since its section was written; " \
          "re-read the row, revise the section and set its mark to <!-- row #{current.fetch(id)} -->"
      end
      missing + unknown + repeated + stale
    end

    # The guide's sections, in document order. A section is a `### FDn: title`
    # heading under one of GROUPS' headings, its text and its mark, which ends
    # it; any other heading ends it too, and anything else is prose. Raises at
    # the first malformed section.
    def guide_sections(text)
      sections = []
      group = nil
      open_section = nil
      text.each_line.with_index(1) do |line, number|
        line = line.chomp
        heading = GUIDE_ROW.match(line)
        group = line.delete_prefix('## ') if line.start_with?('## ')
        if heading
          raise Error, "#{GUIDE_DOCUMENT}:#{number}: #{heading[1]} is under no group heading" unless GROUPS.include?(group)

          open_section = { id: heading[1], title: heading[2], group: group, line: number, body: [], digest: nil }
          sections << open_section
        elsif line.start_with?('#')
          open_section = nil
        elsif open_section && (mark = GUIDE_MARK.match(line))
          open_section[:digest] = mark[1]
          open_section = nil
        elsif open_section
          open_section[:body] << line
        end
      end
      sections.map { |section| guide_section(section) }
    end

    def guide_section(section)
      paragraphs = section.fetch(:body).join("\n").split(/\n{2,}/).map { |paragraph| paragraph.split.join(' ') }.reject(&:empty?)
      where = "#{GUIDE_DOCUMENT}:#{section.fetch(:line)}: #{section.fetch(:id)}"
      raise Error, "#{where} has no text" if paragraphs.empty?
      raise Error, "#{where} has no mark of the form <!-- row 0123456789ab -->" unless section.fetch(:digest)

      GuideSection.new(id: section.fetch(:id), title: section.fetch(:title), paragraphs: paragraphs, digest: section.fetch(:digest),
                   group: section.fetch(:group), line: section.fetch(:line))
    end
    private_class_method :guide_section

    # The guide's rows as the release notes' HTML, a list under each group's
    # heading, rows in the order of their numbers. Text is escaped, and
    # `code` spans become code elements; the page's other markup is text.
    def release_notes_html(guide_text)
      grouped = guide_sections(guide_text).group_by(&:group)
      Book::Html.join(GROUPS.map do |group|
        rows = grouped.fetch(group, []).sort_by { |row| row.id.delete_prefix('FD').to_i }
        [Book::Html.tag('h3', {}, group), Book::Html.tag('ul', {}, rows.map { |row| release_notes_item(row) })]
      end)
    end

    private_class_method :release_notes_html

    def release_notes_item(row)
      Book::Html.tag('li', {}, Book::Html.tag('strong', {}, "#{row.id}. #{row.title}."), ' ',
                     row.paragraphs.map { |paragraph| Book::Html.tag('p', {}, inline(paragraph)) })
    end
    private_class_method :release_notes_item

    def inline(paragraph)
      paragraph.split(/(`[^`]+`)/).map { |part| part.start_with?('`') ? Book::Html.tag('code', {}, part[1..-2]) : part }
    end
    private_class_method :inline

    # The release notes' section for root: the guide rendered, once the guide is
    # checked against the table. The site build calls it, so a stale guide
    # stops the build.
    def release_notes_section(root:)
      table_text, guide_text = [TABLE_DOCUMENT, GUIDE_DOCUMENT].map { |path| read_document(File.expand_path(root), path) }
      problems = guide_violations(table_text: table_text, guide_text: guide_text)
      raise Error, "Fiasco downsides guide problems:\n#{problems.join("\n")}" unless problems.empty?

      release_notes_html(guide_text)
    end

    def check(root:)
      root = File.expand_path(root)
      paths = %w[CLAUDE.md] + Dir.glob(%w[docs/*.md docs/track/**/*.dl docs/track/**/*.md], base: root).sort
      documents = paths.to_h { |path| [path, read(File.join(root, path))] }
      table_text = documents.fetch(TABLE_DOCUMENT) { raise Error, "#{TABLE_DOCUMENT} is missing" }
      guide_text = read_document(root, GUIDE_DOCUMENT)
      problems = violations(table_text: table_text, documents: documents) +
                 guide_violations(table_text: table_text, guide_text: guide_text)
      raise Error, "Fiasco downsides table problems:\n#{problems.join("\n")}" unless problems.empty?

      true
    end

    def read_document(root, path)
      raise Error, "#{path} is missing" unless File.file?(File.join(root, path))

      read(File.join(root, path))
    end
    private_class_method :read_document

    # The table's row lines with their ids and line numbers.
    def table_lines(text)
      in_section = false
      text.each_line.with_index(1).filter_map do |line, number|
        in_section = line.chomp == SECTION_HEADING if line.start_with?('## ')
        [line[ROW, 1], number, line] if in_section && line.match?(ROW)
      end
    end
    private_class_method :table_lines

    def read(path)
      text = BoundedFile.read(path, maximum: MAXIMUM_BYTES).dup.force_encoding(Encoding::UTF_8)
      raise Error, "document is not UTF-8: #{path}" unless text.valid_encoding?

      text
    end
    private_class_method :read
  end
end
