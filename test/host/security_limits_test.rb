# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/security_limits'

# The security limits page check (tools/lib/erx/security_limits.rb) on a
# fixture root: a short plan.md, a few tracker items and the page. Each
# seeded fault is one the check exists for: an open residual left off the
# page, and a link to an item that is closed.
class SecurityLimitsTest < Minitest::Test
  PLAN = <<~MD
    ## 0.2: The first release

    **Exit criteria.**

    * **boots.** It boots.
  MD

  def setup = @root = Dir.mktmpdir('security-limits')
  def teardown = FileUtils.remove_entry(@root)

  def write(relative, text)
    path = File.join(@root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def item(id, *facts)
    write("docs/track/area/#{id}.dl",
          "item(id: :#{id}, title: \"#{id}\", severity: :low) {\n#{facts.map { "  #{_1}.\n" }.join}}\n")
  end

  def link(id) = "[#{id}](../track/area/#{id}.dl)"

  # Two open residuals, one closed residual and an open item with no tag.
  def tracker
    write('docs/plan.md', PLAN)
    item('shown', 'tag(name: :security_residual)')
    item('left_out', 'tag(name: :security_residual)')
    item('gone', 'tag(name: :security_residual)', 'closed(as: :done, note: "fixed")')
    item('plain')
  end

  def check(page)
    tracker
    write(Erx::SecurityLimits::PAGE, page)
    Erx::SecurityLimits.check(model: Erx::Track.check(root: @root), root: @root)
  end

  def refusal(page) = assert_raises(Erx::Error) { check(page) }.message

  GOOD = "# Limits\n\n* **A limit** (%s).\n\n## Not listed\n\n* **Hostile code.** (%s).\n"

  def test_a_page_that_links_every_open_residual_passes
    assert check(format(GOOD, link('shown'), "#{link('left_out')}, #{link('plain')}"))
  end

  def test_an_open_residual_left_off_the_page_is_refused
    message = refusal(format(GOOD, link('shown'), link('plain')))
    assert_includes message, 'the open security residual left_out is not on the page'
    refute_includes message, 'shown'
  end

  def test_a_link_to_a_closed_item_is_refused_with_its_line
    message = refusal(format(GOOD, link('shown'), "#{link('left_out')}, #{link('gone')}"))
    assert_includes message, "#{Erx::SecurityLimits::PAGE}:7: links tracker item gone, which is not open"
  end

  def test_another_spelling_of_a_link_to_a_closed_item_is_refused
    other = '[gone](../../docs/track/area/gone.dl#x)'
    message = refusal(format(GOOD, link('shown'), "#{link('left_out')}, #{other}"))
    assert_includes message, "#{Erx::SecurityLimits::PAGE}:7: links tracker item gone, which is not open"
  end

  def test_a_mention_outside_a_link_is_refused
    message = refusal(format(GOOD, link('shown'), "#{link('left_out')}, [gone](\n../track/area/gone.dl)"))
    assert_includes message, "#{Erx::SecurityLimits::PAGE}:8: mentions a tracker item's file outside a link"
  end

  def test_a_missing_page_is_refused
    tracker
    model = Erx::Track.check(root: @root)
    message = assert_raises(Erx::Error) { Erx::SecurityLimits.check(model:, root: @root) }.message
    assert_includes message, Erx::SecurityLimits::PAGE
  end
end
