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

  def criteria(show)
    plan = PlanReader.new(show.call(PLAN))
    items = plan.items
    tracked = items.select(&:keyword).map(&:milestone).uniq
    problems = items.reject(&:keyword).select { tracked.include?(_1.milestone) }.map do |item|
      "#{PLAN}:#{item.number}: a criterion of #{item.milestone} has no keyword"
    end
    problems += plan.keywords.select { _2.size > 1 }.map do |keyword, numbers|
      "keyword #{keyword} is used twice: #{numbers.map { "#{PLAN}:#{_1}" }.join(', ')}"
    end
    raise Erx::Error, problems.join('; ') unless problems.empty?

    items.select(&:keyword).map { [_1.keyword, _1.milestone, "#{PLAN}:#{_1.number}", _1.text] }
  end

  # [state, commit]: :failed when a step failed, :passed when the summary
  # opens with its one commit line and closes with "gate: passed",
  # :running for any other summary, and :missing without one. A pass is
  # for the commit named, so a summary without exactly one well-formed
  # commit line never passes.
  def verdict(gate)
    raise Erx::Error, "gate #{gate}: a gate is named by its log directory's absolute path" unless gate.start_with?('/')

    lines = summary(File.join(gate, SUMMARY))
    return [:missing, ''] unless lines

    commit = lines.count { _1.start_with?('commit:') } == 1 ? lines.first.to_s[COMMIT, 1].to_s : ''
    return [:failed, commit] if lines.any? { FAILED.match?(_1) }
    return [:passed, commit] if !commit.empty? && lines.last == 'gate: passed'

    [:running, commit]
  end

  # The summary's non-blank lines, from at most SUMMARY_BYTES of it, read
  # without following a symbolic link or waiting on a pipe; nil when there
  # is none.
  def summary(path)
    File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
      raise Erx::Error, "#{path} is not a regular file" unless file.stat.file?

      text = file.read(SUMMARY_BYTES + 1).to_s
      raise Erx::Error, "#{path} is longer than #{SUMMARY_BYTES} bytes" if text.bytesize > SUMMARY_BYTES

      text.force_encoding(Encoding::UTF_8).scrub('?').lines(chomp: true).reject { _1.strip.empty? }
    end
  rescue Errno::ENOENT
    nil
  rescue Errno::ELOOP
    raise Erx::Error, "#{path} is a symbolic link"
  end

  # Reads the exit-criteria lists of plan.md. A milestone is a "##"
  # section, its id the heading up to the first colon; a "###" section
  # belongs to the "##" above it. An exit-criteria list is the list that
  # follows a paragraph opening with a bold "Exit criteria" lead-in, and
  # each of its top-level items is a criterion: its first line, the
  # keyword with its text, and the lines indented under it. Fenced blocks
  # are skipped whole.
  class PlanReader
    # A top-level list item that opens with its keyword.
    KEYWORD_ITEM = /\A\* \*\*([a-z][a-z0-9-]*)\.\*\*(?: (.*))?\z/
    LEAD_IN = /\A\*\*Exit criteria\b/
    FENCE = /\A(?:```|~~~)/

    Item = Data.define(:milestone, :number, :keyword, :text)

    # items: every criterion, keyed or not; keywords: each keyword and the
    # lines its items open on, wherever they are in the plan.
    attr_reader :items, :keywords

    def initialize(text)
      @items = []
      @milestone = nil
      @state = :prose
      @keywords = Hash.new { |hash, key| hash[key] = [] }
      self.class.lines(text).each do |number, line|
        @keywords[Regexp.last_match(1)] << number if KEYWORD_ITEM.match(line)
        read(number, line)
      end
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

    private

    def read(number, line)
      case line
      in /\A## (.*)\z/ then (@milestone = Regexp.last_match(1).split(':', 2).first.strip) && (@state = :prose)
      in /\A###+ / then @state = :prose
      else @state = next_state(number, line)
      end
    end

    # The state after the line: :prose, :lead_in (in the lead-in's
    # paragraph), :awaiting (after it, before its list) or :list.
    def next_state(number, line)
      blank = line.strip.empty?
      case @state
      in :lead_in | :awaiting | :list if line.start_with?('* ') then start(number, line)
      in :list if !blank && line.start_with?(' ') then continue(line)
      in :list | :awaiting if blank then @state
      in :lead_in if blank then :awaiting
      in :lead_in then :lead_in
      else @milestone && LEAD_IN.match?(line) ? :lead_in : :prose
      end
    end

    def start(number, line)
      keyword, text = KEYWORD_ITEM.match(line)&.captures
      @items << Item.new(milestone: @milestone, number: number, keyword: keyword,
                         text: keyword ? text.to_s.strip : line.delete_prefix('* ').strip)
      :list
    end

    def continue(line)
      last = @items.pop
      @items << last.with(text: "#{last.text} #{line.strip}".strip)
      :list
    end
  end
end
