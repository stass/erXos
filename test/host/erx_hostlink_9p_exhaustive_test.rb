# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_hostlink_9p_exhaustive.erl, which enumerates every interleaving of a
# host and a grant around the host link's 9P bridge core over a small bound, on stock's
# emulator (ERX_ERL and ERX_ERLC, which make check supplies) with the generated codec and
# grammar from build/gen. The core as it is must pass; each seeded fault, a copy of the core
# with one rule broken, must fail with the property it breaks, which shows the enumeration
# reaches that property's failure (docs/design-live.md, "Files between the host and the
# machine").
class ErxHostlink9pExhaustiveTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The application holding the core, compiled whole (ErlangBuild), the generated grammar
  # (in build/gen, outside the applications) and the enumeration.
  APPLICATIONS = %w[erx erx_uart].freeze
  TESTS = %w[test/erlang/erx_hostlink_9p_exhaustive.erl].freeze
  CORE = 'erlang/apps/erx_uart/src/erx_hostlink_9p.erl'
  DEADLINE_SECONDS = '600'

  # Each fault: the property it must break, as the failures that report it, the text of the
  # core it replaces and the replacement.
  Fault = Data.define(:property, :text, :broken)
  FAULTS = {
    # (a) An answered flush stays in the table, so it is answered again.
    answered_twice: Fault.new(property: /tag_not_in_use/,
                              text: 'B1 = B#bridge{slots = maps:without([Tag || {_, Tag} <- Done], Slots)},',
                              broken: 'B1 = B,'),
    # (b) A flush is never answered, even once its request has been.
    never_answered: Fault.new(property: /unanswered/,
                              text: 'not pending(Target, Seq, Slots)]',
                              broken: 'false]'),
    # (c) Each flush takes a place before every earlier message, its request among them.
    out_of_order: Fault.new(property: /flush_out_of_order|flush_before_its_target/,
                            text: 'Slots#{Tag => #flush{target = Target, seq = Seq}}',
                            broken: 'Slots#{Tag => #flush{target = Target, seq = -Seq}}'),
    # (d) A message admitted with every tag of the bound in use takes one tag past it.
    past_the_tags_bound: Fault.new(property: /out_of_bounds/,
                                   text: 'Tags >= TagsMax -> {count(tags_full, B), []};',
                                   broken: 'Tags > TagsMax -> {count(tags_full, B), []};'),
    # (e) A version answered while the records of the session it ends are in flight.
    version_early: Fault.new(property: /version_before_its_records/,
                             text: 'slots = Slots, fids = Fids} = B) when map_size(Slots) =:= 0 ->',
                             broken: 'slots = Slots, fids = Fids} = B) when is_map(Slots) ->')
  }.freeze

  def test_every_interleaving_keeps_the_bridges_promises
    output, status = enumerate(File.binread(File.join(ROOT, CORE)))
    assert status.success?, output
    assert_equal 5, output.scan(/^exhaustive: .* traces, \d+ steps ok$/).size, output
  end

  FAULTS.each do |name, fault|
    define_method("test_the_enumeration_catches_#{name}") do
      source = File.binread(File.join(ROOT, CORE))
      assert_equal 1, source.scan(fault.text).size, "the anchor of #{name} is not unique"
      output, status = enumerate(source.sub(fault.text, fault.broken))
      refute status.success?, "a bridge with #{name} passed:\n#{output}"
      assert_match fault.property, output
    end
  end

  private

  def enumerate(core_text)
    Dir.mktmpdir('erx-hostlink-9p-exhaustive') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: { CORE => core_text })
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_hostlink_9p_exhaustive', 'run', '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end
