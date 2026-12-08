# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/strata/lib/strata'

# Strata, imported at tools/strata/ (tools/strata/ORIGIN.md), loads from the
# tree and runs a small program: a relation, a rule over it (with the derived
# relation's declaration) and a constraint.
# The seeded fault is a fact that breaks the constraint, and it must be the
# one finding the check reports.
class StrataVendoredTest < Minitest::Test
  PROGRAM = <<~DL
    relation edge(from: symbol, to: symbol).
    relation reach(from: symbol, to: symbol).
    reach(from: a, to: b) if edge(from: a, to: b).
    forbid self_edge if edge(from: a, to: a).
  DL
  EDGES = "edge(from: :a, to: :b).\nedge(from: :b, to: :c).\n"

  def database(facts) = Strata.program(text: PROGRAM).database(text: facts)

  def test_loads_from_the_tree
    tree = File.expand_path('../../tools/strata/lib', __dir__)
    assert_equal tree, File.dirname(Strata.method(:program).source_location.first)
  end

  def test_rule_derives_and_constraint_holds
    model = database(EDGES).check!
    assert_equal [%i[a b], %i[b c]], model.rows(:reach).map { [_1.from, _1.to] }
  end

  def test_seeded_fault_breaks_the_constraint
    findings = database("#{EDGES}edge(from: :c, to: :c).\n").check.findings
    assert_pattern { findings => [Strata::Violation[label: :self_edge, bindings: { a: :c }]] }
  end
end
