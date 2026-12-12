# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../../tools/lib/erx/fiasco_downsides'

class FiascoDownsidesTest < Minitest::Test
  TABLE = <<~MARKDOWN
    ## Downsides against erXos's kernel

    | Row | Weakens | Kernel | Fiasco | Means | Closed by |
    | --- | --- | --- | --- | --- | --- |
    | FD1 | none | a | b | c | d |
    | FD2 | SH1, P2 | a | b | c | d |
  MARKDOWN

  # The guide's account of TABLE, its marks the digests of the rows as they stand.
  def guide(marks: Erx::FiascoDownsides.digests(TABLE), omit: [])
    sections = { 'FD1' => Erx::FiascoDownsides::MATTERS, 'FD2' => Erx::FiascoDownsides::MOOT }.except(*omit)
    sections.group_by { |_, group| group }.map do |group, rows|
      body = rows.map { |id, _| "### #{id}: Title of #{id}\n\nWhat `#{id}` means.\n\n<!-- row #{marks.fetch(id)} -->\n" }
      "## #{group}\n\n#{body.join("\n")}"
    end.join("\n")
  end

  def setup
    @root = Dir.mktmpdir('erx-fiasco-downsides-')
    FileUtils.mkdir_p(File.join(@root, 'docs/track'))
    write('docs/design-fiasco.md', TABLE)
    write('CLAUDE.md', "No FD citation here.\n")
    write('docs/track/kernel/README.md', "Closes FD1 and FD2.\n")
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, guide)
  end

  def teardown
    FileUtils.remove_entry(@root) if passed?
  end

  def test_cited_rows_that_exist_pass
    write('docs/design-kernel.md', "See FD2.\n")
    assert Erx::FiascoDownsides.check(root: @root)
  end

  def test_citation_with_no_row_names_file_and_line
    write('docs/design-kernel.md', "fine\nsee FD3 for this\n")
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'docs/design-kernel.md:2: FD3 has no row in docs/design-fiasco.md'
  end

  def test_citation_in_claude_md_and_a_track_item_is_checked
    write('CLAUDE.md', "a\nb\nFD9\n")
    write('docs/track/kernel/fd_item.dl', "FD8\n")
    write('docs/track/kernel/README.md', "a\nFD7\n")
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'CLAUDE.md:3: FD9'
    assert_includes error.message, 'docs/track/kernel/fd_item.dl:1: FD8'
    assert_includes error.message, 'docs/track/kernel/README.md:2: FD7'
  end

  def test_duplicate_row_names_file_and_line
    write('docs/design-fiasco.md', "#{TABLE}| FD1 | none | a | b | c | d |\n")
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'docs/design-fiasco.md:7: FD1 repeats the row at line 5'
  end

  def test_missing_table_document_is_refused
    FileUtils.rm(File.join(@root, 'docs/design-fiasco.md'))
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'docs/design-fiasco.md is missing'
  end

  def test_table_with_no_rows_is_refused
  write('docs/design-fiasco.md', "no table\n")
  error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
  assert_includes error.message, 'docs/design-fiasco.md: no table rows'
end

def test_row_outside_the_downsides_section_is_not_a_row
  write('docs/design-fiasco.md', "#{TABLE}\n## Another table\n\n| FD3 | none | a | b | c | d |\n")
  write('docs/design-kernel.md', "see FD3\n")
  error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
  assert_includes error.message, 'docs/design-kernel.md:1: FD3 has no row'
  end

  def test_row_with_no_guide_section_is_refused
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, guide(omit: ['FD2']))
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'docs/guide/fiasco-downsides.md: FD2 has no section'
  end

  def test_guide_section_with_no_row_is_refused
    write('docs/design-fiasco.md', TABLE.sub(/^\| FD2 .*\n/, ''))
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_match(/fiasco-downsides\.md:\d+: FD2 has no row in docs\/design-fiasco\.md/, error.message)
  end

  def test_changed_row_makes_its_section_stale
    write('docs/design-fiasco.md', TABLE.sub('| FD1 | none | a | b | c | d |', '| FD1 | none | a | b | changed | d |'))
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_match(/FD1's row changed since its section was written.*<!-- row [0-9a-f]{12} -->/, error.message)
  end

  def test_change_to_a_column_the_page_does_not_describe_leaves_it_current
    write('docs/design-fiasco.md', TABLE.sub('| FD1 | none | a |', '| FD1 | K1 | other |'))
    assert Erx::FiascoDownsides.check(root: @root)
  end

  def test_section_under_no_group_heading_is_refused
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, "## Elsewhere\n\n### FD1: Title\n\ntext\n\n<!-- row 0123456789ab -->\n")
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'FD1 is under no group heading'
  end

  def test_prose_after_a_mark_or_a_heading_is_not_part_of_the_section
    text = "#{guide}\nA closing note.\n\n## Notes\n\nMore prose.\n\n### Other\n\nText.\n"
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, text)
    paragraphs = Erx::FiascoDownsides.guide_sections(text).flat_map(&:paragraphs)
    assert_equal ['What `FD1` means.', 'What `FD2` means.'], paragraphs
    assert Erx::FiascoDownsides.check(root: @root)
  end

  def test_section_without_mark_is_refused
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, "## #{Erx::FiascoDownsides::MOOT}\n\n### FD1: Title\n\ntext\n")
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.check(root: @root) }
    assert_includes error.message, 'FD1 has no mark'
  end

  def test_release_notes_carry_every_row_under_its_group_with_code_spans_and_escaping
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, guide.sub('What `FD1` means.', 'What `FD1` means <b>& more.'))
    html = Erx::FiascoDownsides.release_notes_section(root: @root).to_s
    assert_includes html, '<h3>What still matters on a development build</h3><ul><li><strong>FD1. Title of FD1.</strong>'
    assert_includes html, '<h3>What a development build makes moot</h3><ul><li><strong>FD2. Title of FD2.</strong>'
    assert_includes html, '<p>What <code>FD1</code> means &lt;b&gt;&amp; more.</p>'
  end

  def test_release_notes_of_a_guide_missing_a_row_are_refused
    write(Erx::FiascoDownsides::GUIDE_DOCUMENT, guide(omit: ['FD1']))
    error = assert_raises(Erx::Error) { Erx::FiascoDownsides.release_notes_section(root: @root) }
    assert_includes error.message, 'FD1 has no section'
  end

  def test_the_trees_guide_matches_the_trees_table
    tree = File.expand_path('../..', __dir__)
    assert Erx::FiascoDownsides.check(root: tree)
    table = Erx::FiascoDownsides.digests(File.read(File.join(tree, Erx::FiascoDownsides::TABLE_DOCUMENT)))
    html = Erx::FiascoDownsides.release_notes_section(root: tree).to_s
    assert_equal table.keys.sort, html.scan(/<strong>(FD\d+)\./).flatten.sort, 'the release notes carry every row of the table'
  end

  private

  def write(relative, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, relative)))
    File.write(File.join(@root, relative), text)
  end
end
