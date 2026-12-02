# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'fileutils'
require_relative '../fixtures/crypto_fixture'
require_relative '../fixtures/generated_tree'

# Judges the root's seed at boot on Fiasco (docs/design-fiasco.md, "The call table", the
# erx_entropy_read row; docs/design-platforms.md, "Entropy sources") through
# test/fixtures/fiasco_entropy_driver.c, which runs liberx/backend/fiasco/entropy.c under
# the rule its caller passes (erx_entropy_rule): the root reads the board's generator
# whenever /chosen's seeds hold fewer than 32 bytes together; a release whose seeds, the
# board's included, hold fewer than 32 bytes prints the entropy line and the refusal and
# ends the machine off, as does a rule nobody set, except on a trial boot, which it ends by
# reset so that the committed slot boots; a development image, a test root's
# included, prints the line and goes on. Each seeded fault must change an answer.
class FiascoEntropyTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  DRIVER = 'test/fixtures/fiasco_entropy_driver.c'
  ENTROPY = 'liberx/backend/fiasco/entropy.c'
  LINE = 'liberx/backend/core/entropy_line.c'
  SOURCES = [ENTROPY, LINE, 'liberx/backend/fiasco/end_how.c', 'kernel/core/rng200.c', *CryptoFixture::SOURCES].freeze

  COUNTER = 'console erx: entropy: quality: low, from the counter alone'
  TIMED_OUT = "#{COUNTER}, since the RNG200 gave too few words within 100 ms".freeze
  REFUSED = 'console erx: entropy: refused: a release does not run without a seed'
  KASLR = 'console erx: entropy: from /chosen/kaslr-seed (8 bytes) and the counter'

  # name => [requests, answers], each run by a driver of its own, as each is one boot.
  BOOTS = {
    'a development build on the counter alone' => [['rule development', 'init 0 0 none'], [COUNTER, 'goes on']],
    'a release on the counter alone' => [['rule release', 'init 0 0 none'], [COUNTER, REFUSED, 'end off']],
    'a release whose board timed out' => [['rule release', 'init 0 0 timed_out'], [TIMED_OUT, REFUSED, 'end off']],
    'a release seeded by the board alone' =>
      [['rule release', 'init 0 0 read'], ['console erx: entropy: from the RNG200 (32 bytes) and the counter', 'goes on']],
    'a release with QEMU\'s seeds' =>
      [['rule release', 'init 32 8 none'],
       ['console erx: entropy: from /chosen/rng-seed (32 bytes), /chosen/kaslr-seed (8 bytes) and the counter', 'goes on']],
    'a release one byte short' =>
      [['rule release', 'init 31 0 none'], ['console erx: entropy: from /chosen/rng-seed (31 bytes) and the counter', REFUSED,
                                               'end off']],
    'a release with 32 bytes from /chosen together' =>
      [['rule release', 'init 24 8 none'],
       ['console erx: entropy: from /chosen/rng-seed (24 bytes), /chosen/kaslr-seed (8 bytes) and the counter', 'goes on']],
    'a release with a short /chosen seed and the board\'s' =>
      [['rule release', 'init 0 8 read'],
       ['console erx: entropy: from /chosen/kaslr-seed (8 bytes), the RNG200 (32 bytes) and the counter', 'goes on']],
    'a release with a short /chosen seed and a board that timed out' =>
      [['rule release', 'init 0 8 timed_out'], [KASLR, REFUSED, 'end off']],
    'a development build with a short /chosen seed and a board that could not be read' =>
      [['rule development', 'init 0 8 unreadable'], [KASLR, 'goes on']],
    'a test root' => [['rule development', 'init null'], [COUNTER, 'goes on']],
    'a rule nobody set' => [['rule none', 'init 0 8 none'], [KASLR, REFUSED, 'end off']],
    'a release whose board repeated its words' =>
      [['rule release', 'init 0 0 repeated'], ["#{COUNTER}, since the RNG200's words repeated", REFUSED, 'end off']],
    'a release\'s trial boot on the counter alone' => [['rule trial', 'init 0 0 none'], [COUNTER, REFUSED, 'end reset']],
    'a release\'s trial boot with a seed' =>
      [['rule trial', 'init 0 0 read'], ['console erx: entropy: from the RNG200 (32 bytes) and the counter', 'goes on']],
    'a release boot of unknown value on the counter alone' =>
      [['rule unknown', 'init 0 0 none'], [COUNTER, REFUSED, 'end off']],
    'a release image\'s root seeded from nothing' => [['rule release', 'init null'], [COUNTER, REFUSED, 'end off']]
  }.freeze

  # The board is read whenever /chosen's seeds hold fewer than 32 bytes together.
  WANTED = {
    'wanted 0 0' => 'wanted yes', 'wanted 0 8' => 'wanted yes', 'wanted 31 0' => 'wanted yes',
    'wanted 24 8' => 'wanted no', 'wanted 32 0' => 'wanted no', 'wanted 0 1024' => 'wanted no'
  }.freeze

  # name => [source, original, replacement]; each must change an answer of BOOTS or WANTED.
  MUTANTS = {
    'the stuck-output check skipped' =>
      [ENTROPY, "\tif (board == ERX_BOARD_READ && erx_rng200_repeated(&seeds->board_read))\n\t\tboard = ERX_BOARD_REPEATED;\n\telse ", "\t"],
    'the refusal skipped' => [ENTROPY, "\t\terx_fiasco_end(rule == ERX_ENTROPY_REFUSED_RESET ? ERX_FIASCO_END_REFUSED : ERX_FIASCO_END_UNSEEDED, NULL);\n", ''],
    'a rule nobody set goes on' => [ENTROPY, 'rule != ERX_ENTROPY_GOES_ON &&', 'rule == ERX_ENTROPY_REFUSED_OFF &&'],
    'a trial ends off' => [ENTROPY, 'ERX_ENTROPY_REFUSED_RESET ? ERX_FIASCO_END_REFUSED', 'ERX_ENTROPY_REFUSED_RESET ? ERX_FIASCO_END_UNSEEDED'],
    'a trial taken for a committed boot' => [LINE, 'boot_value == ERX_BOOT_VALUE_TRIAL ?', 'boot_value == ERX_BOOT_VALUE_UNKNOWN ?'],
    'a release taken for a development image' =>
      [LINE, "\tif (development)\n", "\tif (!development)\n"],
    'the release minimum one byte high' => [LINE, 'board_bytes < ERX_ENTROPY_SEED_MIN', 'board_bytes <= ERX_ENTROPY_SEED_MIN'],
    'the board read only when /chosen holds no seed' =>
      [LINE, 'seed_bytes(chosen->length) < ERX_ENTROPY_SEED_MIN', 'seed_bytes(chosen->length) == 0'],
    'the board\'s words not counted' => [LINE, 'board == ERX_BOARD_READ ? ERX_RNG200_SEED_BYTES : 0', '((void)board, 0)']
  }.freeze

  def setup
    @directory = Dir.mktmpdir('erx-fiasco-entropy-')
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    @flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer', '-fno-sanitize-recover=all']
  end

  def teardown = FileUtils.remove_entry(@directory)

  def test_each_boot_goes_on_or_ends_as_the_design_says
    program = build
    BOOTS.each { |name, (requests, answers)| assert_equal answers, ask(program, requests), name }
  end

  def test_the_board_is_read_whenever_chosen_is_short
    assert_equal WANTED.values, ask(build, WANTED.keys)
  end

  def test_seeded_faults_are_caught
    expected = answers
    MUTANTS.each do |name, (source, original, replacement)|
      text = File.read(File.join(ROOT, source))
      assert_equal 1, text.scan(original).size, "#{name}: the seed must edit one place"
      mutant = File.join(@directory, "#{name.tr(" '/", '---')}-#{File.basename(source)}")
      File.write(mutant, text.sub(original, replacement))
      program = build(sources: SOURCES.map { |file| file == source ? mutant : File.join(ROOT, file) }, name: name)
      refute_equal expected, answers(program), "the seeded fault, #{name}, survived"
    end
  end

  private

  def answers(program = build) = [*BOOTS.values.map { |requests, _| ask(program, requests) }, ask(program, WANTED.keys)]

  def build(sources: SOURCES.map { |file| File.join(ROOT, file) }, name: 'driver')
    output = File.join(@directory, name.tr(" '/", '---'))
    log, status = Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
                                  *@flags, *Erx::Generated.include_flags(root: ROOT),
                                  '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'kernel/crypto'), '-I', ROOT,
                                  *sources, File.join(ROOT, DRIVER), '-o', output, stdin_data: '')
    assert status.success?, log
    output
  end

  def ask(program, requests)
    output, status = Open3.capture2e(program, stdin_data: requests.map { |request| "#{request}\n" }.join)
    assert status.success?, output
    output.lines.map(&:chomp)
  end
end
