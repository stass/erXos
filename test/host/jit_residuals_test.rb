# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/jit_residuals'
require_relative '../../tools/lib/erx/track'

# Property 21 of docs/design-system.md, erx check's half: a board's jit line cites an open
# security residual. Seeded violations: a line citing a closed item, an item without the
# tag and no item.
class JitResidualsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PLAN = <<~MD
    # Plan

    ## Milestone 1

    **Exit criteria.**

    * **boots.** It boots.
  MD

  def setup = @root = Dir.mktmpdir('jit-residuals')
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

  # An open residual, a closed residual and an open item with no tag, and a board part
  # whose one jit line cites item.
  def check(item)
    write('docs/plan.md', PLAN)
    item('open_residual', 'tag(name: :security_residual)')
    item('closed_residual', 'tag(name: :security_residual)', 'closed(as: :done, note: "fixed")')
    item('plain')
    write('config/manifest/board-development.txt', "# A board's part.\njit @domain.network #{item}\n")
    Erx::JitResiduals.check(model: Erx::Track.check(root: @root), root: @root)
  end

  def refusal(item) = assert_raises(Erx::Error) { check(item) }.message

  def test_a_line_citing_an_open_residual_passes
    assert check('open_residual')
  end

  def test_a_line_citing_a_closed_residual_is_refused
    assert_match(%r{board-development\.txt:2: the jit line for @domain\.network cites a closed tracker item, closed_residual},
                 refusal('closed_residual'))
  end

  def test_a_line_citing_an_item_without_the_tag_is_refused
    assert_match(/cites an item not tagged security_residual, plain/, refusal('plain'))
  end

  def test_a_line_citing_no_item_is_refused
    assert_match(/names no tracker item, absent/, refusal('absent'))
  end

  # The boards' own lines: each cites an open security residual, so the tree's erx check passes.
  def test_every_boards_line_cites_an_open_security_residual
    lines = Erx::JitResiduals.lines(ROOT)
    assert_equal %w[network storage network storage bt].sort, lines.map { _1.domain.delete_prefix('@domain.') }.sort
    assert Erx::JitResiduals.check(model: Erx::Track.check(root: ROOT), root: ROOT)
  end
end
