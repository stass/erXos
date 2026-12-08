# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'set'
require_relative 'error'

module Erx
  # Every call of the call table (docs/design-fiasco.md, "The call table") that liberx
  # declares has a function-API case or an entry naming where it is tested, so a call the
  # table gives an answer to is never left untested by oversight (docs/plan.md, 0.2's
  # criterion on the function-API cases).
  #
  # The calls are the backticked erx_ names of the table's first column, the table being
  # the one source of which calls the backends offer. A name written `_rest` continues the
  # last name written in full: `erx_vm_reserve`, `_commit` is erx_vm_commit. A name
  # ending in * stands for every call it begins. A call that neither a header under
  # include/ or liberx/ nor a call of ABI (from which the build generates the rest) declares
  # has no function to call, so its row needs no case.
  #
  # A case calls a name when one of the suite's case files (CASE_FILES) calls it outside
  # comments. ELSEWHERE, beside the cases, lists the calls tested elsewhere as lines of
  # `erx_name path`: the path is a project file that names the call, a test that drives it
  # or the TODO file whose item records that nothing does. An entry for a call a case
  # calls, for a name the table lacks, or whose path does not name the call is refused,
  # so the list cannot go stale. Like the other text rules it reads names, so it catches
  # a slip, not a call made through a pointer.
  module FunctionApiCoverage
    TABLE = 'docs/design-fiasco.md'
    TABLE_HEADING = '## The call table'
    SUITE = 'test/guest/function_api'
    CASE_FILES = "#{SUITE}/*cases.c".freeze
    ELSEWHERE = "#{SUITE}/covered_elsewhere.txt".freeze
    HEADERS = %w[include/**/*.h liberx/**/*.h].freeze
    ABI = 'abi/erx_abi.txt'
    NAME = /`((?:erx)?_[a-z0-9_]+\*?)(?:\([^`]*\))?`/
    Violation = Data.define(:where, :rule) do
      def to_s = "function-API coverage: #{where}: #{rule}"
    end

    module_function

    # The violations of a tree whose files are a map of path => text: the table, the case
    # files, ELSEWHERE, ABI and the headers, as the paths above select them, and the files
    # ELSEWHERE's entries name.
    def violations(files)
      calls = table_calls(files.fetch(TABLE))
      called = names_called(files.select { |path, _| File.fnmatch?(CASE_FILES, path) }.values)
      declared = names_called(files.select { |path, _| header?(path) }.values) +
                 files.fetch(ABI).scan(/^call ([a-z0-9_]+) /).flatten.map { |name| "erx_#{name}" }
      entries = elsewhere(files.fetch(ELSEWHERE, ''))
      [*missing(calls, called, declared, entries), *stale(calls, called, entries, files)]
    end

    # The files violations reads, among the project's listed paths.
    def covers?(path) = [TABLE, ELSEWHERE, ABI].include?(path) || File.fnmatch?(CASE_FILES, path) || header?(path)

    # The paths ELSEWHERE's entries name, which violations reads beside the files above.
    def entry_paths(text) = elsewhere(text).values

    def header?(path) = HEADERS.any? { |glob| File.fnmatch?(glob, path, File::FNM_PATHNAME) }

    # The table's calls, in order, each once.
    def table_calls(text)
      section = text.split(/^(?=## )/).find { |part| part.start_with?("#{TABLE_HEADING}\n") }
      raise Error, "#{TABLE} has no section #{TABLE_HEADING.delete_prefix('## ').inspect}" if section.nil?

      rows = section.lines.grep(/\A\| /).drop(2)
      rows.flat_map { |row| row_calls(row.split(' | ', 2).first) }.uniq
    end

    def row_calls(cell)
      full = nil
      cell.scan(NAME).flatten.map do |name|
        next full = name if name.start_with?('erx_')
        raise Error, "#{TABLE}: #{name} continues no call written in full" if full.nil?

        full.sub(/_[a-z0-9]+\z/, '') + name
      end
    end

    def names_called(texts)
      texts.flat_map { |text| uncommented(text).scan(/\b(erx_[a-z0-9_]+)\s*\(/) }.flatten.to_set
    end

    def uncommented(text) = text.gsub(%r{/\*.*?\*/}m, ' ').gsub(%r{//[^\n]*}, '')

    # name => path, from ELSEWHERE's lines; a blank line and a # comment carry nothing.
    def elsewhere(text)
      text.each_line.with_index(1).each_with_object({}) do |(line, number), entries|
        next if line.strip.empty? || line.start_with?('#')

        name, path, extra = line.split
        raise Error, "#{ELSEWHERE}:#{number}: not `erx_name path`" if path.nil? || !extra.nil?
        raise Error, "#{ELSEWHERE}:#{number}: #{name} is listed twice" if entries.key?(name)

        entries[name] = path
      end
    end

    def matches?(call, names)
      call.end_with?('*') ? names.any? { |name| name.start_with?(call.chomp('*')) } : names.include?(call)
    end

    def missing(calls, called, declared, entries)
      calls.filter_map do |call|
        next if !matches?(call, declared) || matches?(call, called) || entries.key?(call)

        Violation.new(where: call, rule: "liberx declares it, but no case calls it and #{ELSEWHERE} does not list it")
      end
    end

    def stale(calls, called, entries, files)
      entries.filter_map do |name, path|
        rule = if !calls.include?(name) then "#{TABLE}'s call table has no such call"
               elsif matches?(name, called) then 'a case calls it, so the entry is not needed'
               elsif !files.key?(path) then "#{path} is not a project file"
               elsif !files.fetch(path).include?(name.chomp('*')) then "#{path} does not name it"
               end
        rule && Violation.new(where: "#{ELSEWHERE}: #{name}", rule: rule)
      end
    end
  end
end
