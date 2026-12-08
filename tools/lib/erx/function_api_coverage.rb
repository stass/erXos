# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'set'
require_relative 'error'

module Erx
  # Every call of the call table (docs/design-fiasco.md, "The call table") has a
  # function-API case or an entry naming where it is tested, so a call the table gives an
  # answer to is never left untested by oversight (docs/plan.md, 0.2's criterion on the
  # function-API cases).
  #
  # The calls are the backticked erx_ names of the first column of the section's first
  # table, the table being the one source of which calls the backends offer. A name written
  # `_rest` replaces the last word of the last name written in full: `erx_vm_reserve`,
  # `_commit` is erx_vm_commit. A name ending in * stands for every call it begins.
  #
  # A case calls a name when one of the suite's case files (CASE_FILES) calls it outside
  # comments. ELSEWHERE, beside the cases, lists the calls tested elsewhere as lines of
  # `erx_name path`: a C file that calls it, or another file that names it as a word, a
  # test that drives it or the TODO file whose item records that nothing can yet. An entry
  # for a call a case calls, for a name the table lacks, or whose path does not call or
  # name the call is refused, so an entry cannot outlive what it points at. Like the other
  # text rules it reads names, so it catches a slip, not a call made through a pointer or
  # named in a string.
  module FunctionApiCoverage
    TABLE = 'docs/design-fiasco.md'
    TABLE_HEADING = '## The call table'
    SUITE = 'test/guest/function_api'
    CASE_FILES = "#{SUITE}/*cases.c".freeze
    ELSEWHERE = "#{SUITE}/covered_elsewhere.txt".freeze
    NAME = /`((?:erx)?_[a-z0-9_]+\*?)(?:\([^`]*\))?`/
    Violation = Data.define(:where, :rule) do
      def to_s = "function-API coverage: #{where}: #{rule}"
    end

    module_function

    # The files violations reads, as a map of path => bytes: the table, the case files,
    # ELSEWHERE and the listed files its entries name. listed is the project's set of paths.
    def files(root, listed)
      read = ->(path) { File.binread(File.join(root, path)) }
      own = listed.select { |path| [TABLE, ELSEWHERE].include?(path) || case_file?(path) }
      named = listed.include?(ELSEWHERE) ? elsewhere(read.call(ELSEWHERE)).values.select { |path| listed.include?(path) } : []
      (own + named).uniq.to_h { |path| [path, read.call(path)] }
    end

    def violations(files)
      table = files.fetch(TABLE) { raise Error, "function-API coverage: #{TABLE} is missing" }
      calls = table_calls(table)
      called = names_called(files.select { |path, _| case_file?(path) }.values)
      entries = elsewhere(files.fetch(ELSEWHERE, ''.b))
      [*missing(calls, called, entries), *stale(calls, called, entries, files)]
    end

    def case_file?(path) = File.fnmatch?(CASE_FILES, path, File::FNM_PATHNAME)

    # The table's calls, in order, each once.
    def table_calls(text)
      section = text.b.split(/^(?=## )/).find { |part| part.start_with?("#{TABLE_HEADING}\n") }
      raise Error, "#{TABLE} has no section #{TABLE_HEADING.delete_prefix('## ').inspect}" if section.nil?

      rows = section.lines.drop_while { |line| !line.start_with?('| ') }.take_while { |line| line.start_with?('| ') }
      rows.drop(2).flat_map { |row| row_calls(row.split(' | ', 2).first) }.uniq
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

    def uncommented(text) = text.b.gsub(%r{/\*.*?\*/}m, ' ').gsub(%r{//[^\n]*}, '')

    # name => path, from ELSEWHERE's lines; a blank line and a # comment carry nothing.
    def elsewhere(text)
      text.b.each_line.with_index(1).each_with_object({}) do |(line, number), entries|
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

    # Whether the file at path calls name, for C, or names it as a word, for anything else.
    def points_at?(name, path, text)
      return matches?(name, names_called([text])) if path.end_with?('.c', '.h')

      text.b.match?(/(?<![A-Za-z0-9_])#{Regexp.escape(name.chomp('*'))}#{name.end_with?('*') ? '' : '(?![A-Za-z0-9_])'}/)
    end

    def missing(calls, called, entries)
      calls.filter_map do |call|
        next if matches?(call, called) || entries.key?(call)

        Violation.new(where: call, rule: "no case calls it and #{ELSEWHERE} does not list it")
      end
    end

    def stale(calls, called, entries, files)
      entries.filter_map do |name, path|
        rule = if !calls.include?(name) then "#{TABLE}'s call table has no such call"
               elsif matches?(name, called) then 'a case calls it, so the entry is not needed'
               elsif !files.key?(path) then "#{path} is not a project file"
               elsif !points_at?(name, path, files.fetch(path)) then "#{path} does not #{path.end_with?('.c', '.h') ? 'call' : 'name'} it"
               end
        rule && Violation.new(where: "#{ELSEWHERE}: #{name}", rule: rule)
      end
    end
  end
end
