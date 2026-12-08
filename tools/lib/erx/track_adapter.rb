# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'

# erXos's adapter for the work tracker's core, tools/track
# (docs/design-tracker.md, "erXos's adapter"). The core loads this file into
# a namespace of its own and calls the three methods below; it depends on
# neither the core nor Strata, and starts no process.
#
# * trunk: master.
# * criteria(show): the exit criteria of plan.md on master that carry
#   keywords, the syntax plan.md states under "Exit criteria have keywords".
# * verdict(gate): the gate summary, gate.out, in the gate's log directory,
#   which is the gate hold's name; the summary's form is the gate script's.
#
# A failure is an Erx::Error with one line of message, which the core shows
# naming this file: a refusal of the run for criteria, the gate's unknown
# verdict for verdict.
module TrackAdapter
  PLAN = 'docs/plan.md'
  SUMMARY = 'gate.out'
  SUMMARY_BYTES = 1 << 20
  # The summary's first line: the commit the gate tested, after its rebase.
  COMMIT = /\Acommit: passed (\h{40})\z/
  # A step that failed, the final verdict included.
  FAILED = /\A\S+: FAILED(?: |\z)/


  module_function

  def trunk = 'master'

  # [keyword, milestone, location, text] for each keyworded criterion.
  # Refuses, in one line naming every line at fault: a criterion without a
  # keyword in a milestone that has keywords, a keyword used twice, and a
  # keyword line that opens no criterion (one the reader did not see as an
  # item of an exit-criteria list, which would otherwise drop silently).
  def criteria(show)
    plan = PlanReader.new(show.call(PLAN))
    keyed = plan.items.select(&:keyword)
    tracked = keyed.map(&:milestone).uniq
    unkeyed = plan.items.reject(&:keyword).select { tracked.include?(_1.milestone) }
    strays = plan.keywords.values.flatten - keyed.map(&:number)
    problems = unkeyed.map { "#{PLAN}:#{_1.number}: a criterion of #{_1.milestone} has no keyword" } +
               plan.keywords.select { _2.size > 1 }.map do |keyword, numbers|
                 "keyword #{keyword} is used twice: #{numbers.map { "#{PLAN}:#{_1}" }.join(', ')}"
               end +
               strays.map { "#{PLAN}:#{_1}: a keyword outside an exit-criteria list" }
    raise Erx::Error, problems.join('; ') unless problems.empty?

    keyed.map { [_1.keyword, _1.milestone, "#{PLAN}:#{_1.number}", _1.text] }
  end

  # [state, commit]: :failed when a step failed, :passed when the summary
  # opens with its one commit line and closes with "gate: passed",
  # :running for any other summary, and :missing without one.
  def verdict(gate)
    raise Erx::Error, "gate #{gate}: a gate is named by its log directory's absolute path" unless gate.start_with?('/')

    lines = summary(File.join(gate, SUMMARY))
    return [:missing, ''] unless lines

    commit = gated_commit(lines)
    return [:failed, commit] if lines.any? { FAILED.match?(_1) }
    return [:passed, commit] if !commit.empty? && lines.last == 'gate: passed'

    [:running, commit]
  end

  # The commit a summary certifies: its first line's, when that is its one
  # commit line and well formed; "" otherwise, so such a summary never
  # passes.
  def gated_commit(lines)
    return '' unless lines.count { _1.start_with?('commit:') } == 1

    lines.first[COMMIT, 1] || ''
  end

  # The summary's non-blank lines, from at most SUMMARY_BYTES of it; nil
  # when there is none. The file itself must not be a symbolic link, and a
  # pipe is refused rather than waited on.
  def summary(path)
    File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
      raise Erx::Error, "#{path} is not a regular file" unless file.stat.file?

      text = file.read(SUMMARY_BYTES + 1).to_s
      raise Erx::Error, "#{path} is longer than #{SUMMARY_BYTES} bytes" if text.bytesize > SUMMARY_BYTES

      text.force_encoding(Encoding::UTF_8).scrub('?').lines(chomp: true).reject { _1.strip.empty? }
    end
  rescue Errno::ENOENT
    nil
  # O_NOFOLLOW on a symbolic link fails with ELOOP on Linux and macOS and with
  # EMLINK on FreeBSD (open(2)).
  rescue Errno::ELOOP, Errno::EMLINK
    raise Erx::Error, "#{path} is a symbolic link"
  end
  private_class_method :gated_commit, :summary

  # Reads the exit-criteria lists of plan.md. A milestone is a "##"
  # section, its id the heading up to the first colon; a "###" section
  # belongs to the "##" above it. An exit-criteria list is the list that
  # follows a paragraph opening with a bold "Exit criteria" lead-in; each
  # of its top-level items is a criterion, its text the first line after
  # the keyword and the lines indented under it. Fenced blocks are skipped
  # whole.
  class PlanReader
    # A top-level list item that opens with its keyword.
    KEYWORD_ITEM = /\A\* \*\*([a-z][a-z0-9-]*)\.\*\*(?: (.*))?\z/
    LEAD_IN = /\A\*\*Exit criteria\b/
    FENCE = /\A(?:```|~~~)/
    INDENTED = /\A[ \t]/

    Item = Data.define(:milestone, :number, :keyword, :text)

    # items: every criterion, keyed or not; keywords: each keyword and the
    # lines it opens an item on, wherever they are in the plan.
    attr_reader :items, :keywords

    def initialize(text)
      @items = []
      @keywords = Hash.new { |hash, key| hash[key] = [] }
      @milestone = nil
      @state = :prose
      self.class.lines(text).each { |number, line| read(number, line) }
      @items.freeze
      @keywords.default_proc = nil
      @keywords.freeze
      freeze
    end

    # [number, line] for every line outside a fenced block.
    def self.lines(text)
      fenced = false
      text.each_line(chomp: true).with_index(1).filter_map do |line, number|
        fenced = !fenced if FENCE.match?(line)
        [number, line] unless fenced || FENCE.match?(line)
      end
    end

    # The state after a line, and what the line does to the items: :open
    # a new one, :extend the last, or nil. The states are :prose, :lead_in
    # (in the lead-in's paragraph), :awaiting (after it, before its list)
    # and :list.
    def self.transition(state, line, in_milestone:)
      blank = line.strip.empty?
      case state
      in :lead_in | :awaiting | :list if line.start_with?('* ') then [:list, :open]
      in :list if !blank && INDENTED.match?(line) then [:list, :extend]
      in :list | :awaiting if blank then [state, nil]
      in :lead_in if blank then [:awaiting, nil]
      in :lead_in then [:lead_in, nil]
      else [in_milestone && LEAD_IN.match?(line) ? :lead_in : :prose, nil]
      end
    end

    private

    # One line: a heading starts a section; any other line moves the state
    # machine and opens or extends an item as it says.
    def read(number, line)
      keyword, rest = KEYWORD_ITEM.match(line)&.captures
      @keywords[keyword] << number if keyword
      if (heading = line[/\A## (.*)\z/, 1])
        @milestone = heading.split(':', 2).first.to_s.strip
        @state = :prose
      elsif line.start_with?('###')
        @state = :prose
      else
        @state, action = self.class.transition(@state, line, in_milestone: !@milestone.nil?)
        case action
        in :open
          @items << Item.new(milestone: @milestone, number: number, keyword: keyword,
                             text: keyword ? rest.to_s.strip : line.delete_prefix('* ').strip)
        in :extend
          last = @items.pop
          @items << last.with(text: "#{last.text} #{line.strip}".strip)
        in nil
        end
      end
    end
  end
end
