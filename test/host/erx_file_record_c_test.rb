# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'
require_relative '../fixtures/erlang_build'

# The C decoder of the file record (liberx/erx_file_record.c) against erx_file_record and
# erx_file_grammar together (docs/design-file-requests.md, "Tests", the row "Record decoders"): every case
# erx_file_record_tests:cases/1 writes, each record of both forms changed by one bit at
# every byte and records no form allows, is taken or refused alike, a record both take has
# equal fields, and the record the C writer writes back from it is exactly its bytes; the
# driver runs under the address and undefined sanitizers with a slot that ends where the
# bytes end. Its replies are taken and refused alike too: an errno, wait, held, a sample of
# each record's own reply and stopped walks of each place at every count, each changed by
# one bit at every byte (erx_file_record_tests:reply_cases/1). Each seeded fault of the
# decoder must make the run disagree or fail.
class ErxFileRecordCTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  GEN = File.join(ROOT, Erx::Generated::OUTPUT)
  DECODER = 'liberx/erx_file_record.c'
  SOURCES = ['liberx/erx_utf8.c', 'test/fixtures/file_record_driver.c'].freeze
  ERLANG = %w[otp/erts/preloaded/src/erx_file_record.erl otp/erts/preloaded/src/erx_file_grammar.erl].freeze
  TESTS = %w[test/erlang/erx_file_grammar_tests.erl test/erlang/erx_file_record_tests.erl].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g', '-fsanitize=address,undefined',
           '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')

  # Records, and replies to records: a case's line is its input words, then what Erlang
  # answers; the driver reads the words and prints its own answer.
  KINDS = { records: { words: 2, function: 'cases' }, replies: { words: 3, function: 'reply_cases' } }.freeze

  def test_c_and_erlang_take_and_refuse_alike = assert_alike(:records)
  def test_c_and_erlang_take_and_refuse_replies_alike = assert_alike(:replies)

  def assert_alike(kind)
    cases = self.class.cases(kind)
    output, status = run_driver(File.binread(File.join(ROOT, DECODER)), cases, kind)
    assert status.success?, output
    expected = self.class.expected(cases, kind)
    got = output.lines.map(&:chomp)
    assert_equal expected.size, got.size, output.lines.last(5).join
    differences = expected.zip(got, cases.lines).reject { |want, have, _| want == have }
    assert_empty differences.first(5), "#{differences.size} of #{expected.size} cases differ"
    assert expected.count('error').between?(1, expected.size - 1), "the cases take some #{kind} and refuse some"
  end

  # A seeded fault of the decoder and the edit that plants it.
  MUTANTS = {
    'the sum of the tail sizes left unchecked against the slot' =>
      ['return (r->tail.len <= slot_len && tail_pass(&r->tail, slot,',
       'return (tail_pass(&r->tail, slot,'],
    'a padding byte left unchecked' =>
      ['if (!w->covered[i] && w->head[i] != 0)', 'if (false && w->head[i] != 0)'],
    'the version left unchecked' =>
      ['|| take(&w, 2, 2) != ERX_FILE_RECORD_VERSION)', '|| (take(&w, 2, 2), false))'],
    "a name's bound removed" =>
      ['if (size > len - *at || size > n->value ||', 'if (size > len - *at ||'],
    'a member of the other form read in each' =>
      ['return (mark == ERX_FILE_BOTH || mark == form);', 'return ((void)form, mark <= ERX_FILE_OWNER);']
  }.freeze

  # The reply decoder's seeded faults, run over the reply cases.
  REPLY_MUTANTS = {
    "a walked stop at a nofollow place's last name taken" =>
      ['(!stop->last_follows || link == ERX_FILE_LINK_FOLLOW ||', '(true ||'],
    "a reply's tail sizes left unchecked against the slot" =>
      ['return (out->tail.len <= slot_len && tail_pass(&out->tail, slot,',
       'return (tail_pass(&out->tail, slot,'],
    "a check line's bound left unread" =>
      ['if (measure(r->head, &r->tail, request, c->request_measure) <', 'if (false &&']
  }.freeze

  { records: MUTANTS, replies: REPLY_MUTANTS }.each do |kind, mutants|
    mutants.each do |name, (from, to)|
      define_method("test_seeded_fault_#{name.tr(" ,'", '___')}") do
        text = File.binread(File.join(ROOT, DECODER))
        assert_equal 1, text.scan(from).size, "#{name}: the edit must hit exactly one place"
        cases = self.class.cases(kind)
        output, status = run_driver(text.sub(from, to), cases, kind)
        refute status.success? && output.lines.map(&:chomp) == self.class.expected(cases, kind),
               "seeded fault not caught: #{name}"
      end
    end
  end

  def self.expected(cases, kind) = cases.lines.map { |line| line.split(' ', KINDS.fetch(kind).fetch(:words) + 1).last.chomp }

  # The cases of each kind, written once by Erlang for every test of the class.
  def self.cases(kind)
    @cases ||= {}
    @cases[kind] ||= Dir.mktmpdir('erx-file-record-cases') do |work|
      sources = (ERLANG.map { |path| File.join(GEN, path) } + TESTS.map { |path| File.join(ROOT, path) })
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-Werror', '-o', work, *sources, stdin_data: '')
      raise output unless status.success?

      file = File.join(work, 'cases.txt')
      output, status = Open3.capture2e('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                       '-eval', "erx_file_record_tests:#{KINDS.fetch(kind).fetch(:function)}(\"#{file}\"), halt().",
                                       stdin_data: '')
      raise output unless status.success?

      File.binread(file).freeze
    end
  end

  private

  def run_driver(decoder_text, cases, kind)
    Dir.mktmpdir('erx-file-record-c') do |work|
      decoder = File.join(work, 'erx_file_record.c')
      File.binwrite(decoder, decoder_text)
      driver = File.join(work, 'driver')
      output, status = Open3.capture2e(COMPILER, *FLAGS, *Erx::Generated.include_flags(root: ROOT),
                                       '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'liberx'), '-o', driver, decoder,
                                       File.join(GEN, 'liberx/generated/file_record.c'),
                                       *SOURCES.map { |path| File.join(ROOT, path) }, stdin_data: '')
      return [output, status] unless status.success?

      words = KINDS.fetch(kind).fetch(:words)
      Open3.capture2e(Erx::SanitizerEnvironment.call(compiler: COMPILER), 'gtimeout', '-k', '10', '300', driver, kind.to_s,
                      stdin_data: cases.lines.map { |line| line.split(' ', words + 1).first(words).join(' ') + "\n" }.join)
    end
  end
end
