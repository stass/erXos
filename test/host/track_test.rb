# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require_relative '../../tools/lib/erx/track'

# What erXos adds to the work tracker (docs/design-tracker.md, "Tests"), on
# fixture roots: a short plan.md and a few docs/track/AREA/ID.dl. The core,
# the vendored strata-track (tools/strata-track), carries its own rules,
# placement check and views, tested upstream; these cases test erXos's
# extension (the plan reader, the five tag names, see and its link check,
# improves)
# and that tools/track runs the core over docs/track with erXos's line
# escape.
class TrackTest < Minitest::Test
  PLAN = <<~MD
    # Plan

    * **stray.** a bold list item outside an exit-criteria list

    ## 0.1: The preview

    **Exit criteria.**

    * The preview boots.

    ## 0.2: The first release

    **Exit criteria.**

    * **wifi.** Wi-Fi passes its tests,
      over two lines.
    * **doom.** Doom starts.

    After the list.

    * **later.** a list item after the list ended
  MD
  TAGS = %w[major_initiative stopgap_replacement bug security_residual planned_feature].freeze

  def setup = @root = Dir.mktmpdir('track')
  def teardown = FileUtils.remove_entry(@root)

  def write(relative, text)
    path = File.join(@root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  # A root with plan.md and facts, {"AREA/ID.dl" => text}; the facts
  # directory is made afresh, so one test can check several sets.
  def root_with(facts, plan: PLAN)
    write('docs/plan.md', plan)
    FileUtils.rm_rf(File.join(@root, 'docs/track'))
    FileUtils.mkdir_p(File.join(@root, 'docs/track'))
    facts.each { |name, text| write("docs/track/#{name}", text) }
    @root
  end

  def refusal(facts, **options)
    assert_raises(Erx::Error) { Erx::Track.check(root: root_with(facts, **options)) }.message
  end

  def item(id, body = '', severity: :medium, title: id) =
    "item(id: :#{id}, title: \"#{title}\", severity: :#{severity}) {\n#{body}}\n"

  # One item in its own file of area a.
  def one(id, body = '', **options) = { "a/#{id}.dl" => item(id, body, **options) }

  def run_command(arguments, facts)
    out = StringIO.new
    err = StringIO.new
    status = Erx::Track.main(arguments, root: root_with(facts), out:, err:)
    [status, out.string, err.string]
  end

  # The core loads Strata by name; it must get the tree's copy.
  def test_the_core_runs_on_the_vendored_strata
    tree = File.expand_path('../../tools/strata/lib', __dir__)
    assert_equal tree, File.dirname(Strata.method(:program).source_location.first)
  end

  def test_plan_reader_takes_keyed_lists_only
    criteria = Erx::Track.criteria(PLAN)
    assert_equal [%w[wifi 0.2], %w[doom 0.2]], criteria.map { [_1.id, _1.milestone] }
  end

  # The criteria enter as statements of the program: an item serves one,
  # a misspelled one dangles, and no facts file may state one.
  def test_criteria_come_from_the_plan_only
    model = Erx::Track.check(root: root_with(one(:a, "  serves(criterion: \"wifi\").\n")))
    assert_equal [%w[doom 0.2], %w[wifi 0.2]], model.rows(:criterion).map { [_1.id, _1.milestone] }.sort
    assert_equal ['doom'], model.rows(:unserved).map(&:criterion)
    assert_match(%r{docs/track/a/a\.dl:2:\d+: .*criterion is not in its domain},
                 refusal(one(:a, "  serves(criterion: \"wfi\").\n")))
    forged = { 'x.dl' => "criterion(id: \"x\", milestone: \"0.2\").\n" }
    assert_match(/a facts source may not state criterion/, refusal(forged))
    # With no keyed list the rules would state no criterion, and a facts
    # file could; so such a plan is refused.
    assert_equal 'docs/plan.md: no exit-criteria list with keywords', refusal(forged, plan: "# Plan\n")
  end

  # An item that improves a criterion relates to it without holding up its
  # milestone: only serves holds up, so a criterion only improved is
  # unserved. Seeded fault: a rule that lets improves hold up, which the
  # same assertions must refuse.
  def test_improves_holds_nothing_up
    facts = { 'a/join.dl' => item(:join, "  serves(criterion: \"doom\").\n"),
              'a/tuning.dl' => item(:tuning, "  improves(criterion: \"wifi\").\n  improves(criterion: \"doom\").\n") }
    blockers = lambda do |model|
      [model.rows(:holds_up).map { _1.item.to_s }.sort, model.rows(:unserved).map(&:criterion)]
    end
    assert_equal [['join'], ['wifi']], blockers.call(Erx::Track.check(root: root_with(facts)))
    assert_includes run_command(['tuning'], facts)[1], "improves: doom\nimproves: wifi\n"
    assert_match(/criterion is not in its domain/, refusal(one(:a, "  improves(criterion: \"wfi\").\n")))
    leak = "holds_up(item:, milestone:) if open(item:), improves(item:, criterion: c), criterion(id: c, milestone:).\n" \
           "served(criterion:) if improves(item:, criterion:), open(item:).\n"
    seeded = ::Track::Extension.new(rules: Erx::Track::RULES + leak, statements: Erx::Track.method(:statements))
    refute_equal [['join'], ['wifi']],
                 blockers.call(::Track.check(root: root_with(facts), facts: 'docs/track', extension: seeded))
  end

  def test_a_criterion_without_its_keyword_is_refused
    plan = PLAN.sub('* **doom.** Doom starts.', '* Doom starts.')
    assert_equal 'docs/plan.md:17: an exit criterion without a keyword in a list that has them', refusal({}, plan:)
    plan = "* **x.** a\n\n**Exit criteria.**\n\n* **wifi.** b\n"
    assert_equal 'docs/plan.md:5: exit criteria under no milestone heading', refusal({}, plan:)
  end

  def test_a_plan_that_is_not_utf8_is_refused
    assert_equal 'track: docs/plan.md is not valid UTF-8', refusal({}, plan: "## 0.2\n\xff\n".b)
  end

  # Each of the five tag names is accepted, and nothing else is: the tag
  # column ranges over the names the extension states. Seeded fault: a
  # name left out of the extension's rules, which must refuse its tag.
  def test_the_five_tag_names
    facts = TAGS.to_h { |tag| ["a/#{tag}.dl", item(tag, "  tag(name: :#{tag}).\n")] }
    assert_equal TAGS.sort, Erx::Track.check(root: root_with(facts)).rows(:tag).map { _1.name.to_s }.sort
    assert_match(/name is not in its domain/, refusal(one(:a, "  tag(name: :securty_residual).\n")))
    assert_includes Erx::Track::RULES, 'tag_name(name: :planned_feature).'
    seeded = ::Track::Extension.new(rules: Erx::Track::RULES.sub('tag_name(name: :planned_feature).', ''),
                                    statements: Erx::Track.method(:statements))
    assert_raises(::Track::Error) { ::Track.check(root: root_with(facts), facts: 'docs/track', extension: seeded) }
  end

  # The tag view lists the open items with the tag only, by severity and
  # then id, for docs/guide/security-limits.md to be checked against.
  def test_tag_view
    facts = { 'a/open_one.dl' => item(:open_one, "  tag(name: :security_residual).\n", severity: :high),
              'a/plain.dl' => item(:plain),
              'a/low_a.dl' => item(:low_a, "  tag(name: :security_residual).\n", severity: :low),
              'b/fixed.dl' => item(:fixed, "  tag(name: :security_residual).\n  closed(as: :done, note: \"c\").\n") }
    assert_equal [0, "security_residual:\n  open_one high open_one\n  low_a low low_a\n", ''],
                 run_command(%w[--tag security_residual], facts)
    assert_equal [0, "planned_feature:\n", ''], run_command(%w[--tag planned_feature], facts)
    assert_equal [1, '', "track: no tag secret\n"], run_command(%w[--tag secret], facts)
  end

  # tools/track prints the short view by default and every item with
  # --all, over items each in its own file; an item prints its see rows.
  def test_views_short_and_all
    write('docs/design-storage.md', "# Storage\n")
    facts = { 'a/top.dl' => item(:top, severity: :high), 'a/minor.dl' => item(:minor, severity: :low),
              'b/seen.dl' => item(:seen, "  see(target: \"docs/design-storage.md\").\n", severity: :low) }
    status, short, = run_command([], facts)
    assert_equal 0, status
    assert_includes short, "ready: 0 critical, 1 high, 0 medium, 2 low\n  top high top\n  and 2 of lower severity"
    _, all, = run_command(['--all'], facts)
    assert_includes all, "  top high top\n  minor low minor\n  seen low seen\n"
    assert_includes run_command(['seen'], facts)[1], "see: docs/design-storage.md\n"
  end

  # An item's rows belong in its own file, AREA/ID.dl.
  def test_an_item_outside_its_own_file_is_refused
    assert_match(/states no item b/, refusal({ 'a/b.dl' => item(:a) }))
  end

  # Every printed line passes through erXos's line escape, not the core's:
  # U+0378, unassigned, is one only the line escape writes as a token.
  def test_printed_lines_pass_the_line_escape
    status, out, = run_command(['--all'], one(:a, title: "one\\ntwo \u0378"))
    assert_equal 0, status
    assert_includes out, "  a medium one<U+000A>two <U+0378>\n"
    _, _, err = run_command(["x\ty"], one(:a))
    assert_equal "track: no item x<U+0009>y\n", err
  end

  def test_a_finding_prints_no_view_and_check_raises_erx_error
    status, out, err = run_command([], one(:a, "  needs(on: :a).\n"))
    assert_equal [1, ''], [status, out]
    assert_match(/needs_cycle/, err)
    assert_match(/needs_cycle/, refusal(one(:a, "  needs(on: :a).\n")))
    assert_equal 2, run_command(%w[--help], {}).first
  end

  # A see target is a path to a regular file of the tree, with an anchor
  # only into a Markdown document, checked by DocLinks.
  # Seeded fault, planted by hand: the targets never handed to DocLinks.
  DOC = "# Storage\n\n## The metadata cache\n\nText.\n"
  # Interpolated where an anchor follows, so check-sources reads no link here.
  STORE = "docs/design-storage.md"

  def see(target) = one(:a, "  see(target: \"#{target}\").\n")

  def test_a_see_path_must_be_a_regular_file_of_the_tree
    write('docs/design-storage.md', DOC)
    assert_equal ['docs/design-storage.md'], Erx::Track.check(root: root_with(see('docs/design-storage.md'))).rows(:see).map(&:target)
    outside = Dir.mktmpdir('outside')
    File.write(File.join(outside, 'x.md'), DOC)
    File.symlink(File.join(outside, 'x.md'), File.join(@root, 'docs/linked.md'))
    File.symlink(outside, File.join(@root, 'docs/out'))
    # Missing, a bare name of a docs/ file, a link out, a path out, a path
    # through a linked directory, a directory, and a name of another case.
    ['docs/gone.md', 'design-storage.md', 'docs/linked.md', "../#{File.basename(outside)}/x.md", 'docs/out/x.md',
     'docs', 'DOCS/design-storage.md'].each do |target|
      assert_match(/\Atrack: .* is not a regular file of the project \(see of a\)\z/, refusal(see(target)), target)
    end
  ensure
    FileUtils.remove_entry(outside) if outside
  end

  # A target not of the form path[#anchor] is refused before any file is
  # looked at: empty, only an anchor, absolute, or holding a line feed that
  # would forge a line of the diagnostics.
  def test_a_see_target_must_be_a_path_and_an_anchor
    ['', '#x', '/etc/passwd', "docs/a.md\\ndocument links: forged", 'a b.md'].each do |target|
      assert_match(/\Atrack: item a sees .*, which is no path\[#anchor\]\z/, refusal(see(target)), target)
    end
  end

  # Seeded fault, planted by hand: the anchor cut off before the check.
  def test_a_see_anchor_must_name_a_heading
    write('docs/design-storage.md', DOC)
    write('tools/notes.txt', "## The metadata cache\n")
    assert_equal 1, Erx::Track.check(root: root_with(see("#{STORE}#the-metadata-cache"))).rows(:see).size
    assert_equal "document links: track item a: links to #{STORE}#the-metadata-cash, which is no heading's anchor",
                 refusal(see("#{STORE}#the-metadata-cash"))
    assert_equal 'document links: track item a: links to tools/notes.txt#the-metadata-cache, ' \
                 'and tools/notes.txt is not a document of the tree',
                 refusal(see('tools/notes.txt#the-metadata-cache'))
  end
end
