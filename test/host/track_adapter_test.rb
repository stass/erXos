# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'

# erXos's adapter for the work tracker (docs/design-tracker.md, "erXos's
# adapter"), loaded as the core loads it: into a namespace of its own.
# Each case names the seeded fault that must make it fail.
class TrackAdapterTest < Minitest::Test
  ADAPTER = File.expand_path('../../tools/lib/erx/track_adapter.rb', __dir__)
  PLAN = File.expand_path('../../docs/plan.md', __dir__)
  SHA = 'a' * 40

  def setup
    namespace = Module.new
    Kernel.load(ADAPTER, namespace)
    @adapter = namespace.const_get(:TrackAdapter, false)
  end

  def criteria(text) = @adapter.criteria(->(path) { path == 'docs/plan.md' ? text : raise("no #{path}") })

  def refusal(text) = assert_raises(Erx::Error) { criteria(text) }.message

  # Fault: count lines from 0.
  def test_keyworded_items_are_criteria_of_their_milestone
    plan = <<~MD
      # Plan

      * **Exit criteria have keywords.** An opening rule, not a criterion.

      ## M1: Untracked

      **Exit criteria.**

      * A criterion with no keyword, in a milestone that has none.

      ## 0.2: The first release

      ```
      ## not a heading
      ```

      **Exit criteria.**

      * **alpha.** The first criterion,
        wrapped onto a second line.
        * a nested point.
      * **beta-2.** The second.

      After the list.

      ### Order of work: a part

      **Exit criteria, the part.** A lead-in
      that runs on:

      * **gamma.** The third.

      ## M5: Next
    MD
    assert_equal [['alpha', '0.2', 'docs/plan.md:19',
                   'The first criterion, wrapped onto a second line. * a nested point.'],
                  ['beta-2', '0.2', 'docs/plan.md:22', 'The second.'],
                  ['gamma', '0.2', 'docs/plan.md:31', 'The third.']], criteria(plan)
  end

  # Fault: read an item without a keyword as untracked.
  def test_a_tracked_milestone_item_without_a_keyword_is_refused
    plan = "## 0.2: Release\n\n**Exit criteria.**\n\n* **alpha.** One.\n* Two, with no keyword.\n" \
           "* **Beta.** Three, whose bold is no keyword.\n"
    message = refusal(plan)
    assert_match(%r{docs/plan\.md:6: a criterion of 0\.2 has no keyword}, message)
    assert_match(%r{docs/plan\.md:7: a criterion of 0\.2 has no keyword}, message)
    assert_equal 1, message.lines.size
  end

  # Fault: keep the last of the two.
  def test_a_keyword_used_twice_is_refused
    plan = "## 0.2: A\n\n**Exit criteria.**\n\n* **alpha.** One.\n\n## 0.3: B\n\n**Exit criteria.**\n\n" \
           "* **alpha.** Two.\n"
    assert_match(%r{keyword alpha is used twice: docs/plan\.md:5, docs/plan\.md:11}, refusal(plan))
  end

  # Fault: drop the stray check, so a criterion the reader did not see as
  # an item (here, after an unindented continuation line ends the list)
  # is silently left out.
  def test_a_keyword_outside_a_list_is_refused
    plan = "## 0.2: A\n\n**Exit criteria.**\n\n* **alpha.** One,\nlazily continued.\n* **beta.** Two.\n"
    assert_match(%r{docs/plan\.md:7: a keyword outside an exit-criteria list}, refusal(plan))
    tabbed = "## 0.2: A\n\n**Exit criteria.**\n\n* **alpha.** One,\n\tcontinued.\n* **beta.** Two.\n"
    assert_equal(['One, continued.', 'Two.'], criteria(tabbed).map(&:last))
  end

  # Faults: the three above.
  def test_the_checked_in_plan_reads
    rows = criteria(File.read(PLAN))
    release = rows.select { |_id, milestone, _at, _text| milestone == '0.2' }
    assert_operator release.size, :>=, 17
    wifi = rows.find { |id, *| id == 'wifi' }
    assert_equal '0.2', wifi[1]
    assert_match(/\A1b-I's part \(f\), Wi-Fi, passes its tests/, wifi[3])
  end

  def test_trunk_is_master = assert_equal('master', @adapter.trunk)

  # Fault: accept `check: passed` as a pass.
  def test_gate_verdicts
    Dir.mktmpdir do |gate|
      summary = File.join(gate, 'gate.out')
      verdict = lambda do |text|
        File.write(summary, text)
        @adapter.verdict(gate)
      end
      FileUtils.rm_f(summary)
      assert_equal [:missing, ''], @adapter.verdict(gate)
      assert_equal [:running, SHA], verdict.("commit: passed #{SHA}\nfetch: passed f.log\ncheck: passed c.log\n")
      assert_equal [:passed, SHA],
                   verdict.("commit: passed #{SHA}\ncheck: passed c.log\nqemu-shell: passed q.log\ngate: passed\n")
      assert_equal [:failed, SHA], verdict.("commit: passed #{SHA}\nqemu-shell: FAILED q.log\n")
      assert_equal [:failed, SHA], verdict.("commit: passed #{SHA}\ncheck: passed c.log\ngate: FAILED\n")
      assert_equal [:running, ''], verdict.("check: passed c.log\ngate: passed\n")
      assert_equal [:running, ''], verdict.("commit: #{SHA}\ngate: passed\n")
      assert_equal [:running, ''], verdict.("commit: passed #{SHA}\ncommit: passed #{'b' * 40}\ngate: passed\n")
      assert_equal [:running, ''], verdict.("check: passed c.log\ncommit: passed #{SHA}\ngate: passed\n")
    end
  end

  def test_a_gate_is_named_by_its_absolute_log_directory
    assert_raises(Erx::Error) { @adapter.verdict('gates/one') }
    Dir.mktmpdir do |gate|
      File.write(File.join(gate, 'elsewhere'), "commit: passed #{SHA}\ngate: passed\n")
      File.symlink(File.join(gate, 'elsewhere'), File.join(gate, 'gate.out'))
      assert_raises(Erx::Error) { @adapter.verdict(gate) }
    end
  end
end
