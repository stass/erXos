# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'doc_links'
require_relative 'error'
require_relative 'line_escape'

# The tracker's core loads Strata by name. The tree's copy goes first on the
# load path, so the core runs on it, the one require_relative loads elsewhere,
# and never on an installed gem of that name.
strata = File.expand_path('../../strata/lib', __dir__)
$LOAD_PATH.unshift(strata) unless $LOAD_PATH.include?(strata)
require_relative '../../strata-track/lib/track'

module Erx
  # erXos's extension of the work tracker (docs/design-tracker.md). The
  # core is the vendored strata-track, the top-level ::Track
  # (tools/strata-track): it reads the facts, one file per item under
  # docs/track/AREA/ID.dl, checks where each row is stated, runs the rules
  # in tools/strata-track/track.dl and prints the views. erXos adds four
  # things: plan.md's exit-criteria keywords as the criterion rows, the
  # five tag names, see, an item's link to a document, which the
  # document-link checker checks, and improves, an item's relation to a
  # criterion that holds nothing up.
  #
  # One failure path: a refusal of this extension raises ::Track::Error,
  # which the core reports as its own; check gives every refusal and
  # finding as Erx::Error, one line each.
  module Track
    FACTS = 'docs/track'
    PLAN = 'docs/plan.md'
    # A plan.md line that opens a criterion, and the bold keyword it may
    # open with: plan.md's rule "Exit criteria have keywords".
    CRITERION = /\A\* /
    KEYWORD = /\A\* \*\*([a-z][a-z0-9-]*)\.\*\*/
    LEAD_IN = '**Exit criteria.**'

    # A see target: names, one or more, separated by slashes, then an
    # optional anchor.
    SEE = %r{\A(?<path>[\w.-]+(?:/[\w.-]+)*)(?:#(?<anchor>[\w-]+))?\z}

    # The tag names, see and improves, added to the core's rules.
    RULES = <<~DL
      # The kinds of open work: major initiatives, stopgap replacements,
      # bugs, security residuals and planned features. An item carries any
      # number of them, none included: a bug may also be a security
      # residual. A security residual is a weakness a release fixes or
      # publishes as a downside; it stays open while the weakness exists,
      # published or not, and is closed only when fixed or dropped. Its
      # open items, open_tagged with security_residual, are what a release's
      # list of security limits answers for (docs/guide/security-limits.md).
      tag_name(name: :major_initiative). tag_name(name: :stopgap_replacement).
      tag_name(name: :bug).              tag_name(name: :security_residual).
      tag_name(name: :planned_feature).

      # The documents an item points to.
      relation see(item: item, target: string).

      # Work that betters an exit criterion its words already let be met
      # (attributing a gain, optional tuning, tidying working code): it
      # relates the item to the criterion, and no rule reads it, so it
      # holds no milestone up and serves no criterion.
      relation improves(item: item, criterion: criterion).
    DL

    Criterion = Data.define(:id, :milestone, :line)

    # One see row parsed: its item, its target as written, and the target's
    # path and anchor, both nil when the target is not of SEE form.
    Seen = Data.define(:item, :target, :path, :anchor)

    module_function

    # The model of the tree's facts when they hold, else Erx::Error.
    def check(root:)
      ::Track.check(root:, facts: FACTS, extension: EXTENSION)
    rescue ::Track::Error => e
      raise Error, e.message
    end

    # The command, tools/track: the core's, over docs/track with this
    # extension, every printed line passed through erXos's line escape.
    def main(arguments, root:, out:, err:) =
      ::Track.main(arguments, root:, out:, err:, facts: FACTS, extension: EXTENSION, escape: LineEscape.method(:escape))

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
          lists << (list = []) if list.nil?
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
      raise ::Track::Error, "#{PLAN}:#{missing.line}: an exit criterion without a keyword in a list that has them" if missing
      raise ::Track::Error, "#{PLAN}:#{list.first.line}: exit criteria under no milestone heading" if list.first.milestone.nil?

      list
    end
    private_class_method :keyed

    # The criterion rows, stated beside the rules, so no facts file can
    # state one. Strata fixes a relation to the rules only when they state
    # a row of it, so a plan with no keyed list is refused: with no row, a
    # facts file could state a criterion.
    def statements(root)
      found = criteria(::Track.read(root, PLAN))
      raise ::Track::Error, "#{PLAN}: no exit-criteria list with keywords" if found.empty?

      found.map { ::Track.fact(:criterion, id: _1.id, milestone: _1.milestone) }
    end

    # The see findings, one line each: a target not of SEE form; a path the
    # core does not read as a regular file of the tree, with its reason;
    # and, from the document-link checker, an anchor that names no heading
    # of the Markdown document at the path, or an anchor into a file that
    # is no document. Each path is read once, however many items see it,
    # whole, as the core reads a file: regular, one link, valid UTF-8.
    def see_findings(model, root)
      seen = model.rows(:see).map do |see|
        form = SEE.match(see.target)
        Seen.new(item: see.item, target: see.target, path: form&.[](:path), anchor: form&.[](:anchor))
      end
      malformed, formed = seen.partition { _1.path.nil? }
      texts = {}
      refused = formed.group_by(&:path).flat_map do |path, sees|
        texts[path] = ::Track.read(root, path)
        []
      rescue ::Track::Error => e
        sees.map { "#{e.message} (see of #{_1.item})" }
      end
      links = formed.select { texts.key?(_1.path) }.map { ["track item #{_1.item}", _1.path, _1.anchor] }
      documents = texts.select { |path, _| DocLinks.document?(path) }
      malformed.map { "track: item #{_1.item} sees #{_1.target}, which is no path[#anchor]" } + refused +
        DocLinks.target_violations(links, documents:, listed: texts.keys).map(&:to_s)
    end

    EXTENSION = ::Track::Extension.new(rules: RULES, statements: method(:statements), findings: method(:see_findings))
  end
end
