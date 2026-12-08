# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require_relative '../../tools/lib/erx/track'

# The work tracker (docs/design-tracker.md, "Tests") on fixture roots: a
# short plan.md, a few docs/track/*.dl and the tree's rules, so the plan
# reader, the file checks and the glob run as they do on the tree. One
# case per declared constraint and refusal; the seeded fault removes the
# recursive rule needs_cycle rests on and must make the cycle pass.
class TrackTest < Minitest::Test
  RULES = File.expand_path('../../tools/lib/erx/track.dl', __dir__)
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

  def setup = @root = Dir.mktmpdir('track')
  def teardown = FileUtils.remove_entry(@root)

  def write(relative, text)
    path = File.join(@root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def root_with(facts, plan: PLAN, rules: File.read(RULES))
    write('docs/plan.md', plan)
    write('tools/lib/erx/track.dl', rules)
    FileUtils.mkdir_p(File.join(@root, 'docs/track'))
    facts.each { |name, text| write("docs/track/#{name}", text) }
    @root
  end

  def refusal(facts, **options)
    assert_raises(Erx::Error) { Erx::Track.check(root: root_with(facts, **options)) }.message
  end

  def item(id, body = '', severity: :medium) = "item(id: :#{id}, title: \"#{id}\", severity: :#{severity}) {\n#{body}}\n"

  def run_command(arguments, facts)
    out = StringIO.new
    err = StringIO.new
    status = Erx::Track.main(arguments, root: root_with(facts), out:, err:)
    [status, out.string, err.string]
  end

  def test_plan_reader_takes_keyed_lists_only
    criteria = Erx::Track.criteria(PLAN)
    assert_equal [%w[wifi 0.2], %w[doom 0.2]], criteria.map { [_1.id, _1.milestone] }
  end

  def test_a_criterion_without_its_keyword_is_refused
    plan = PLAN.sub('* **doom.** Doom starts.', '* Doom starts.')
    assert_equal 'docs/plan.md:17: an exit criterion without a keyword in a list that has them',
                 refusal({ 'a.dl' => '' }, plan:)
  end

  def test_a_facts_file_cannot_state_a_criterion
    assert_match(/a facts source may not state criterion/, refusal({ 'a.dl' => "criterion(id: \"x\", milestone: \"0.2\").\n" }))
  end

  def test_unknown_criterion_is_dangling
    assert_match(%r{docs/track/wifi\.dl:2:\d+: .*criterion is not in its domain},
                 refusal({ 'wifi.dl' => item(:a, "  serves(criterion: \"wfi\").\n") }))
  end

  def test_unknown_needed_item_is_dangling
    assert_match(/on is not in its domain/, refusal({ 'a.dl' => item(:a, "  needs(on: :b).\n") }))
  end

  def test_value_outside_a_closed_set_is_dangling
    assert_match(/severity is not in its domain/, refusal({ 'a.dl' => item(:a, severity: :urgent) }))
  end

  def test_one_id_in_two_files_is_a_duplicate
    message = refusal({ 'a.dl' => item(:a), 'b.dl' => item(:a, severity: :low) })
    assert_match(/item holds 2 rows for id: :a/, message)
  end

  def test_two_questions_are_a_duplicate
    assert_match(/asks holds 2 rows/, refusal({ 'a.dl' => item(:a, "  asks(question: \"x\").\n  asks(question: \"y\").\n") }))
  end

  def test_two_ideas_of_one_name_are_a_duplicate
    idea = ->(verdict) { "  idea(name: :h1, claim: \"c\", verdict: :#{verdict}, evidence: \"e\").\n" }
    assert_match(/idea holds 2 rows/, refusal({ 'a.dl' => item(:a, idea.(:refuted) + idea.(:untested)) }))
  end

  def test_needs_cycle
    facts = CYCLE
    assert_match(/constraint needs_cycle holds/, refusal(facts))
  end

  # The seeded faults in the rules: each deletes one rule from a copy of
  # track.dl, and the facts that the rule's case refuses or lists then pass
  # or vanish.
  CYCLE = { 'a.dl' => "item(id: :a, title: \"a\", severity: :low) {\n  needs(on: :b).\n}\n" \
                      "item(id: :b, title: \"b\", severity: :low) {\n  needs(on: :c).\n}\n" \
                      "item(id: :c, title: \"c\", severity: :low) {\n  needs(on: :a).\n}\n" }.freeze
  SEEDS = {
    /^after\(item:, on:\) if after\(.*\n/ => [CYCLE, nil, nil],
    /^gone\(item:\) if closed\(item:, as: :dropped\)\.\n/ =>
      [{ 'a.dl' => "item(id: :a, title: \"a\", severity: :low) {\n  needs(on: :old).\n}\n" \
                   "item(id: :old, title: \"old\", severity: :low) {\n  closed(as: :dropped, note: \"why\").\n}\n" },
       nil, nil],
    /^hopeful\(item:\) if idea\(item:, verdict: :untested\)\.\n/ =>
      [{ 'a.dl' => "item(id: :a, title: \"a\", severity: :low) {\n" \
                   "  idea(name: :h1, claim: \"c\", verdict: :untested, evidence: \"e\").\n}\n" },
       :out_of_ideas, [:a]],
    /^holds_up\(item: on, milestone:\) if .*\n/ =>
      [{ 'a.dl' => "item(id: :a, title: \"a\", severity: :low) {\n  serves(criterion: \"wifi\").\n  needs(on: :b).\n}\n" \
                   "item(id: :b, title: \"b\", severity: :low).\n" },
       :holds_up, [:a]],
    /open\(item:\), (?=tag\(item:, name: tag\))/ =>
      [{ 'a.dl' => "item(id: :a, title: \"a\", severity: :low) {\n  tag(name: :bug).\n  closed(as: :done, note: \"c\").\n}\n" },
       :open_tagged, [:a]]
  }.freeze

  def test_seeded_faults_in_the_rules
    SEEDS.each do |rule, (facts, relation, expected)|
      rules = File.read(RULES).sub(rule, '')
      refute_equal File.read(RULES), rules, rule.source
      FileUtils.rm_rf(File.join(@root, 'docs/track'))
      model = Erx::Track.check(root: root_with(facts, rules:))
      assert_equal expected, model.rows(relation).map(&:item), rule.source if relation
    end
  end

  def test_needs_gone_and_a_done_dependency
    dropped = item(:old, "  closed(as: :dropped, note: \"why\").\n")
    assert_match(/constraint needs_gone holds/, refusal({ 'a.dl' => item(:a, "  needs(on: :old).\n") + dropped }))
    done = item(:old, "  closed(as: :done, note: \"commit\").\n")
    model = Erx::Track.check(root: root_with({ 'a.dl' => item(:a, "  needs(on: :old).\n") + done }))
    assert_equal [:a], model.rows(:ready).map(&:item)
  end

  def test_views
    facts = { 'a.dl' => item(:ready_one) + item(:blocked, "  needs(on: :base).\n  serves(criterion: \"wifi\").\n") +
                        item(:base, "  asks(question: \"q\").\n") }
    model = Erx::Track.check(root: root_with(facts))
    assert_equal [:ready_one], model.rows(:ready).map(&:item)
    assert_equal %i[base blocked], model.rows(:holds_up, milestone: '0.2').map(&:item).sort
    assert_equal ['doom'], model.rows(:unserved).map(&:criterion)
  end

  # A tag outside the closed set is refused. Seeded fault: the tag columns
  # typed symbol, so a misspelled tag passes.
  def test_an_unknown_tag_is_dangling
    facts = { 'a.dl' => item(:a, "  tag(name: :securty_residual).\n") }
    assert_match(/name is not in its domain/, refusal(facts))
    rules = File.read(RULES).gsub(': tag_name)', ': symbol)')
    refute_equal File.read(RULES), rules
    Erx::Track.check(root: root_with(facts, rules:))
  end

  # The tag view lists the open items with the tag only, by severity and
  # then id, for docs/guide/security-limits.md to be checked against; an
  # item prints its tags.
  def test_tag_view
    facts = { 'a.dl' => item(:open_one, "  tag(name: :security_residual).\n", severity: :high) +
                        item(:plain) + item(:bug_one, "  tag(name: :bug).\n") +
                        item(:low_b, "  tag(name: :security_residual).\n", severity: :low) +
                        item(:low_a, "  tag(name: :security_residual).\n", severity: :low) +
                        item(:fixed, "  tag(name: :security_residual).\n  closed(as: :done, note: \"c\").\n") }
    assert_equal [0, "security_residual:\n  open_one high open_one\n  low_a low low_a\n  low_b low low_b\n", ''],
                 run_command(%w[--tag security_residual], facts)
    assert_equal [0, "planned_feature:\n", ''], run_command(%w[--tag planned_feature], facts)
    assert_equal [1, '', "track: no tag secret\n"], run_command(%w[--tag secret], facts)
    assert_equal "open_one high open_one\nstate: open\ntag: security_residual\n", run_command(['open_one'], facts)[1]
  end

  def test_out_of_ideas
    idea = ->(name, verdict) { "  idea(name: :#{name}, claim: \"c\", verdict: :#{verdict}, evidence: \"e\").\n" }
    facts = { 'a.dl' => item(:stuck, idea.(:h1, :refuted) + idea.(:h2, :inconclusive)) +
                        item(:hopeful, idea.(:h1, :refuted) + idea.(:h2, :untested)) }
    assert_equal [:stuck], Erx::Track.check(root: root_with(facts)).rows(:out_of_ideas).map(&:item)
  end

  def test_a_linked_facts_file_is_refused
    outside = Dir.mktmpdir('outside')
    File.write(File.join(outside, 'x.dl'), item(:a))
    root_with({})
    File.symlink(File.join(outside, 'x.dl'), File.join(@root, 'docs/track/x.dl'))
    assert_equal 'track: docs/track/x.dl is not a regular file of the tree',
                 assert_raises(Erx::Error) { Erx::Track.check(root: @root) }.message
  ensure
    FileUtils.remove_entry(outside)
  end

  def test_a_linked_directory_and_bad_utf8_are_refused
    outside = Dir.mktmpdir('outside')
    root_with({})
    FileUtils.rm_r(File.join(@root, 'docs/track'))
    File.symlink(outside, File.join(@root, 'docs/track'))
    assert_equal 'track: docs/track is not a regular file of the tree',
                 assert_raises(Erx::Error) { Erx::Track.check(root: @root) }.message
    assert_equal 'docs/plan.md: not valid UTF-8', refusal({}, plan: "## 0.2\n\xff\n".b)
  ensure
    FileUtils.remove_entry(outside)
  end

  def test_printed_fields_are_escaped
    status, out, = run_command([], { 'a.dl' => "item(id: :a, title: \"one\\ntwo\\rthree\", severity: :low).\n" })
    assert_equal 0, status
    assert_includes out, "  a low one<U+000A>two<U+000D>three\n"
    _, _, err = run_command(["x\ty"], { 'a.dl' => item(:a) })
    assert_equal "track: no item x<U+0009>y\n", err
  end

  # A see target is a repo-relative path to a regular file of the tree,
  # with an anchor only into a Markdown document, checked by DocLinks.
  # Seeded fault, planted by hand: the targets never handed to DocLinks.
  DOC = "# Storage\n\n## The metadata cache\n\nText.\n"
  # Interpolated where an anchor follows, so check-sources reads no link here.
  STORE = "docs/design-storage.md"

  def test_a_see_path_must_be_a_regular_file_of_the_tree
    write('docs/design-storage.md', DOC)
    model = Erx::Track.check(root: root_with({ 'a.dl' => item(:a, "  see(target: \"docs/design-storage.md\").\n") }))
    assert_equal ['docs/design-storage.md'], model.rows(:see).map(&:target)
    outside = Dir.mktmpdir('outside')
    File.write(File.join(outside, 'x.md'), DOC)
    File.symlink(File.join(outside, 'x.md'), File.join(@root, 'docs/linked.md'))
    File.symlink(outside, File.join(@root, 'docs/out'))
    # Missing, a bare name of a docs/ file, a link out, a path out, a path
    # through a linked directory, a directory, and a name of another case.
    ['docs/gone.md', 'design-storage.md', 'docs/linked.md', "../#{File.basename(outside)}/x.md", 'docs/out/x.md',
     'docs', 'DOCS/design-storage.md'].each do |target|
      FileUtils.rm_rf(File.join(@root, 'docs/track'))
      assert_equal "document links: track item a: names #{target}, which is not a file of the tree",
                   refusal({ 'a.dl' => item(:a, "  see(target: \"#{target}\").\n") }), target
    end
  ensure
    FileUtils.remove_entry(outside) if outside
  end

  # A target not of the form path[#anchor] is refused before any file is
  # looked at: empty, only an anchor, absolute, or holding a line feed that
  # would forge a line of the diagnostics.
  def test_a_see_target_must_be_a_path_and_an_anchor
    ['', '#x', '/etc/passwd', "docs/a.md\\ndocument links: forged", 'a b.md'].each do |target|
      FileUtils.rm_rf(File.join(@root, 'docs/track'))
      message = refusal({ 'a.dl' => item(:a, "  see(target: \"#{target}\").\n") })
      assert_match(/\Atrack: item a sees .*, which is no path\[#anchor\]\z/, message, target)
    end
  end

  # Seeded fault, planted by hand: the anchor cut off before the check.
  def test_a_see_anchor_must_name_a_heading
    write('docs/design-storage.md', DOC)
    write('tools/notes.txt', "## The metadata cache\n")
    good = item(:a, "  see(target: \"#{STORE}#the-metadata-cache\").\n")
    assert_equal 1, Erx::Track.check(root: root_with({ 'a.dl' => good })).rows(:see).size
    FileUtils.rm_rf(File.join(@root, 'docs/track'))
    assert_equal "document links: track item a: links to #{STORE}#the-metadata-cash, which is no heading's anchor",
                 refusal({ 'a.dl' => item(:a, "  see(target: \"#{STORE}#the-metadata-cash\").\n") })
    FileUtils.rm_rf(File.join(@root, 'docs/track'))
    assert_equal 'document links: track item a: links to tools/notes.txt#the-metadata-cache, ' \
                 'and tools/notes.txt is not a document of the tree',
                 refusal({ 'a.dl' => item(:a, "  see(target: \"tools/notes.txt#the-metadata-cache\").\n") })
  end

  # A body is a text block: raw, its closing line's indentation removed.
  BODY = <<~DL
    item(id: :a, title: "a", severity: :low) {
      body(text: """
        The `make_ref` hack saves "15-17 us" per call; see C:\\erx.

        * a list item
        """).
    }
  DL

  def test_a_text_block_body_round_trips
    text = "The `make_ref` hack saves \"15-17 us\" per call; see C:\\erx.\n\n* a list item"
    model = Erx::Track.check(root: root_with({ 'a.dl' => BODY }))
    assert_equal [text], model.rows(:body).map(&:text)
    FileUtils.rm_rf(File.join(@root, 'docs/track'))
    again = Erx::Track.check(root: root_with({ 'a.dl' => item(:a) + Strata.dump(model.rows(:body)) }))
    assert_equal [text], again.rows(:body).map(&:text)
  end

  # Seeded fault, planted by hand: the body printed as one line, so its
  # line feeds become tokens and its lines run together.
  def test_body_lines_are_escaped_one_by_one
    body = "item(id: :a, title: \"a\", severity: :low) {\n  body(text: \"\"\"\n    one\ttab\r\n\n    two \u202e\n    \"\"\").\n}\n"
    status, out, = run_command(['a'], { 'a.dl' => body })
    assert_equal 0, status
    assert_equal ['a low a', 'state: open', '  one<U+0009>tab', '', '  two <U+202E>'], out.lines(chomp: true)
  end

  # An argument that is not UTF-8 is no item, escaped, not a crash.
  def test_an_argument_that_is_not_utf8_is_no_item
    assert_equal [1, '', "track: no item <0xFF>\n"], run_command(["\xff"], {})
  end

  def test_a_finding_prints_no_view
    status, out, err = run_command([], { 'a.dl' => item(:a, "  needs(on: :a).\n") })
    assert_equal [1, ''], [status, out]
    assert_match(/needs_cycle/, err)
    usage = [2, '', "usage: tools/track [ID | --tag NAME]\n"]
    [%w[a b], %w[--help], %w[--tag], %w[--tag a b], %w[-x y], ["-\xff"]].each { assert_equal usage, run_command(_1, {}) }
  end
end
