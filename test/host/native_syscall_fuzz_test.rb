# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/native_syscall_fuzz'

# The campaign runner's reader of the stand-in root's lines (tools/lib/erx/native_syscall_fuzz.rb)
# and its judgement: a clean run with each task's calls per thread, a neighbour that stopped
# answering, memory outside the domain that changed in a round or, in the root's service
# thread's UTCB, in a task, a thread that made no call, an
# operation no input reached, and lines out of the guest's grammar or order, each refused
# or judged by name; and the corpus of findings every run replays first, none skipped.
class NativeSyscallFuzzTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SEED = 0x5eed
  THREADS = 2
  DRAW = '00000000000d4a3e'
  NAMES = Erx::NativeSyscallFuzz.surfaces(ROOT)
  OPS = { 'any' => 2, 'irq' => 5, 'semaphore' => 2, 'gate' => 2, 'empty' => 2, 'wait' => 4, 'self' => 11 }.freeze

  # Two tasks a round: thread 0 makes 10 calls in each, thread 1 7, or none when idle; a
  # replay's threads start again from 0 each round; utcb maps a task's number to what the
  # root found of its service thread's UTCB.
  def tasks(round, idle: false, replay: false, utcb: {})
    [[round * 2 - 1, 'stop'], [round * 2, 'fault']].map do |number, ended|
      made = replay ? 1 - number % 2 : number - 1
      ["erx: sysfuzz: task #{number} starts #{made * 10} #{idle ? 0 : made * 7}\r\n",
       "erx: sysfuzz: task #{number} ended #{ended} calls #{made * 10}+10 #{idle ? '0+0' : "#{made * 7}+7"} " \
       "utcb #{utcb.fetch(number, 'ok')}\r\n"].join
    end
  end

  def round(number, neighbour: 'ok 0', memory: 'root ok neighbour ok')
    "erx: sysfuzz: round #{number} neighbour #{neighbour} memory #{memory}\r\n"
  end

  def serial(rounds: 2, zero: nil, neighbour: {}, memory: {}, idle: false, replay: false, utcb: {},
             tail: "erx: sysfuzz: verdict complete\r\nerx: sysfuzz: done\r\n")
    reach = OPS.flat_map do |surface, ops|
      (0...ops).map { |op| "erx: sysfuzz: reach #{surface} #{op} #{[surface, op] == zero ? 0 : op + 1}\r\n" }
    end
    ["boot lines\r\n", "erx: sysfuzz: seed #{format('%016x', SEED)} rounds #{rounds} threads #{THREADS} draw #{DRAW}#{' replay' if replay}\r\n",
     *(1..rounds).flat_map do |number|
       [*tasks(number, idle: idle, replay: replay, utcb: utcb), round(number, neighbour: neighbour.fetch(number, 'ok 0'),
                                                                     memory: memory.fetch(number, 'root ok neighbour ok'))]
     end,
     "#3 1.5 info space 7: a fuzz task's log record\r\n", *reach, tail].join
  end

  def judge(text, rounds: 2, threads: THREADS, ended: nil, replayed: nil)
    Erx::NativeSyscallFuzz.judge(text, rounds: rounds, threads: threads, names: NAMES, seed: SEED, draw: DRAW, cell: 'hvf-1cpu',
                                       path: 'serial.log', ended: ended, replayed: replayed)
  end

  def test_surfaces_come_from_the_generator
    assert_equal OPS.keys, NAMES
  end

  def test_a_clean_run_names_each_tasks_calls
    outcome = judge(serial)

    assert_predicate outcome, :clean?
    assert_equal [1, 2], outcome.report.rounds.map(&:number)
    assert_equal [[3, :stop], [4, :fault]], outcome.report.rounds.last.tasks.map { |task| [task.number, task.ended] }
    assert_equal [[20, 10], [14, 7]], outcome.report.rounds.last.tasks.first.calls
    assert_equal 28, outcome.report.reach.size
    assert(outcome.lines.any? { |line| line.start_with?('reach self') })
  end

  def test_a_neighbour_that_stopped_answering_is_a_finding_with_its_tasks
    outcome = judge(serial(neighbour: { 2 => 'FAILED timeout' }, memory: { 2 => 'root ok neighbour unknown' }))

    assert_equal ['round 2: the neighbour timeout; tasks 3 to 4'], outcome.findings
    assert(outcome.lines.any? { |line| line.start_with?("FINDING hvf-1cpu seed #{format('%016x', SEED)}: round 2") })
  end

  def test_memory_outside_the_domain_that_changed_is_a_finding_with_its_tasks
    outcome = judge(serial(memory: { 1 => 'root CHANGED neighbour ok', 2 => 'root ok neighbour CHANGED' }))

    assert_equal ['round 1: memory outside the domain changed in the root; tasks 1 to 2',
                  'round 2: memory outside the domain changed in the neighbour; tasks 3 to 4'], outcome.findings
  end

  # The seeded kernel's finding (the send item bound removed): zeros past the service
  # thread's message registers, named by the task whose calls wrote them, whose record
  # holds that task's calls alone.
  def test_a_changed_utcb_is_a_finding_of_its_task_alone
    outcome = judge(serial(utcb: { 3 => 'CHANGED' }))

    assert_equal ["round 2: memory outside the domain changed in the root's service thread's UTCB; tasks 3 to 3"],
                 outcome.findings
    assert_equal [[[20, 10]], [[14, 7]]], outcome.records.fetch(0).calls
  end

  # A task after the last round line, as when the kernel stops mid-round, is named with
  # the round it ran in.
  def test_a_changed_utcb_after_the_last_round_line_is_a_finding
    task = "erx: sysfuzz: task 3 starts 20 14\r\nerx: sysfuzz: task 3 ended stop calls 20+10 14+7 utcb CHANGED\r\n"
    text = serial(rounds: 1, tail: '').sub(/^erx: sysfuzz: reach .*/m) { task }
    outcome = judge(text, rounds: 2, ended: 'QEMU checkpoint timed out: sysfuzz-round-2')

    assert_includes outcome.findings,
                    "round 2: memory outside the domain changed in the root's service thread's UTCB; tasks 3 to 3"
  end

  def test_a_thread_that_made_no_call_fails_the_run
    outcome = judge(serial(idle: true))

    assert_empty outcome.findings
    assert_equal ['thread 1 made no call'], outcome.failures
  end

  def test_the_threads_asked_are_the_threads_run
    assert_includes judge(serial, threads: 4).failures, 'the seed line says 2 threads, not 4'
  end

  def test_a_run_of_another_draw_fails_and_keeps_no_record
    outcome = judge(serial(neighbour: { 2 => 'FAILED 11' }).sub("draw #{DRAW}", 'draw 00000000000d4a3f'))

    assert_includes outcome.failures, "the seed line says draw 00000000000d4a3f, not the tree's #{DRAW}"
    assert_empty outcome.records
  end

  def test_an_operation_no_input_reached_fails_the_run
    outcome = judge(serial(zero: ['self', 4], tail: "erx: sysfuzz: verdict missing self 4\r\nerx: sysfuzz: done\r\n"))

    assert_empty outcome.findings
    assert_includes outcome.failures, 'no input reached self 4'
  end

  def test_a_missed_line_is_a_finding_and_the_short_run_a_failure
    outcome = judge(serial(rounds: 1, tail: ''), rounds: 3, ended: 'QEMU checkpoint timed out: sysfuzz-round-2')

    assert_includes outcome.findings, 'hang or end: QEMU checkpoint timed out: sysfuzz-round-2; no tasks'
    assert_includes outcome.failures, '1 rounds, not 3'
    assert_includes outcome.failures, 'no done line'
  end

  def test_the_root_stopping_is_read
    outcome = judge("erx: sysfuzz: stopped: no program\r\n", ended: 'QEMU checkpoint timed out: sysfuzz-seed')

    assert_includes outcome.failures, 'the root stopped: no program'
    assert_empty outcome.findings
  end

  ROUND_3 = "erx: sysfuzz: round 3 neighbour ok 0 memory root ok neighbour ok\r\n"
  REFUSED = {
    'a round out of order' => ->(text) { text.sub('round 2 ', 'round 3 ') },
    'a task out of order' => ->(text) { text.sub('task 2 ', 'task 3 ') },
    'an ended line with no starts line' => ->(text) { text.sub(/erx: sysfuzz: task 2 starts [^\n]*\n/n, '') },
    'a task that ends another' => ->(text) { text.sub('task 2 ended', 'task 3 ended') },
    'a task that starts a thread past its last call' => ->(text) { text.sub('task 2 starts 10 7', 'task 2 starts 10 8') },
    'a round while a task runs' => ->(text) { text.sub(/erx: sysfuzz: task 2 ended [^\n]*\n/n, '') },
    'a starts line of a thread too few' => ->(text) { text.sub('task 2 starts 10 7', 'task 2 starts 10') },
    'a task with a thread too few' => ->(text) { text.sub('calls 10+10 7+7 ', 'calls 10+10 ') },
    'a task with a thread too many' => ->(text) { text.sub('calls 10+10 7+7 ', 'calls 10+10 7+7 0+0 ') },
    'a gap in a thread\'s calls' => ->(text) { text.sub('calls 10+10 7+7', 'calls 11+10 7+7') },
    'a refused task with calls' => ->(text) { text.sub('task 2 ended fault', 'task 2 ended refused') },
    'an answering neighbour of unknown memory' => ->(text) { text.sub('round 1 neighbour ok 0 memory root ok neighbour ok', 'round 1 neighbour ok 0 memory root ok neighbour unknown') },
    'a task of no ending' => ->(text) { text.sub('ended fault', 'ended crash') },
    'a task after the reach lines' => ->(text) { text.sub('erx: sysfuzz: verdict', "erx: sysfuzz: task 5 starts 40 28\r\nerx: sysfuzz: verdict") },
    'threads past two digits' => ->(text) { text.sub('threads 2', 'threads 100') },
    'no threads' => ->(text) { text.sub('threads 2', 'threads 0') },
    'a task of no utcb' => ->(text) { text.sub('calls 10+10 7+7 utcb ok', 'calls 10+10 7+7') },
    'a task of unknown utcb' => ->(text) { text.sub('7+7 utcb ok', '7+7 utcb unknown') },
    'a round of no memory' => ->(text) { text.sub(' memory root ok neighbour ok', '') },
    'a count past 64 bits' => ->(text) { text.sub('reach irq 0 1', 'reach irq 0 18446744073709551616') },
    'a call past 64 bits' => ->(text) { text.sub('calls 0+10', 'calls 18446744073709551616+10') },
    'an unknown surface' => ->(text) { text.sub('reach irq 0', 'reach irk 0') },
    'an operation past the table' => ->(text) { text.sub('reach irq 0', 'reach irq 64') },
    'an operation twice' => ->(text) { text.sub('reach irq 1', 'reach irq 0') },
    'a line after done' => ->(text) { "#{text}#{ROUND_3}" },
    'a round after the reach lines' => ->(text) { text.sub('erx: sysfuzz: verdict', "#{ROUND_3}erx: sysfuzz: verdict") },
    'a line of no form' => ->(text) { text.sub('erx: sysfuzz: done', 'erx: sysfuzz: dune') },
    'a leading zero' => ->(text) { text.sub('task 4', 'task 04') },
    'no seed line first' => ->(text) { text.sub(/erx: sysfuzz: seed [^\n]*\n/n, '') }
  }.freeze

  def test_lines_out_of_the_grammar_are_refused
    REFUSED.each do |name, mutate|
      text = mutate.call(serial)
      refute_equal serial, text, "#{name}: the mutation changed nothing"
      error = assert_raises(Erx::NativeSyscallFuzz::ReportError, name) { Erx::NativeSyscallFuzz.parse(text, names: NAMES) }
      outcome = judge(text)
      assert_includes outcome.failures, "the guest's lines: #{error.message}", name
    end
  end

  def test_budget_buys_rounds_of_the_guest_s_length
    assert_equal 60, Erx::NativeSyscallFuzz.rounds_for(ROOT, seconds: 60)
    assert_raises(Erx::Error) { Erx::NativeSyscallFuzz.rounds_for(ROOT, seconds: 0) }
    assert_equal 'erx.arg=0000000000005eed erx.arg=60 erx.arg=4', Erx::NativeSyscallFuzz.command_line(SEED, 60, 4)
  end
  Fuzz = Erx::NativeSyscallFuzz

  def test_a_hang_mid_task_names_the_running_task_and_records_its_calls
    text = [*serial(rounds: 1, tail: '').lines.grep_v(/sysfuzz: reach/), "erx: sysfuzz: task 3 starts 20 14\r\n"].join
    outcome = judge(text, ended: 'QEMU checkpoint timed out: sysfuzz-round-2')

    assert_includes outcome.findings, 'hang or end: QEMU checkpoint timed out: sysfuzz-round-2; tasks 3 to 3'
    assert_equal "hang or end; tasks 3 to 3", outcome.records.last.found
    assert_equal outcome.records.last, Fuzz::Record.parse(outcome.records.last.text)
    assert_equal [[[20, Fuzz::UNENDED_CALLS]], [[14, Fuzz::UNENDED_CALLS]]], outcome.records.last.calls
  end

  def test_a_round_finding_records_each_thread_s_calls_in_the_round
    outcome = judge(serial(neighbour: { 2 => 'FAILED 11' }))
    record = outcome.records.fetch(0)

    assert_equal [[[20, 20]], [[14, 14]]], record.calls
    assert_equal 'round 2: the neighbour 11; tasks 3 to 4', record.found
    assert_equal record, Fuzz::Record.parse(record.text)
    assert_equal 'the neighbour 11', Fuzz.finding_kind(record.found)
    assert_equal "erx.arg=0000000000005eed erx.arg=3 erx.arg=2 erx.arg=20+20 erx.arg=14+14",
                 Fuzz.command_line(SEED, 3, 2, record: record)
  end

  # A replay's task lines count calls of the replayed lists, which the record maps back to indices.
  def test_a_replay_s_finding_records_the_replayed_calls
    replayed = Fuzz::Record.new(seed: SEED, draw: DRAW, threads: 2, calls: [[[100, 5], [200, 20]], [[7, 14]]], found: 'the neighbour 11')
    outcome = judge(serial(replay: true, neighbour: { 1 => 'FAILED 11' }), replayed: replayed)

    assert_empty outcome.failures
    assert_equal [[[100, 5], [200, 15]], [[7, 14]]], outcome.records.fetch(0).calls
    assert_includes judge(serial(replay: true)).failures, 'the seed line says replay true, not false'
    assert_empty judge(serial(replay: true), threads: 3, replayed: replayed).records
  end

  def test_runs_take_and_drop_keep_the_order
    runs = [[0, 10], [20, 5]]

    assert_equal [[8, 2], [20, 2]], Fuzz::Runs.take(runs, 8, 4)
    assert_equal [[0, 8], [22, 3]], Fuzz::Runs.drop(runs, 8, 4)
    assert_equal [[0, 15]], Fuzz::Runs.normal([[0, 10], [10, 5], [30, 0]])
  end

  RECORD = "sysfuzz finding\nseed 0000000000005eed\ndraw 00000000000d4a3e\nfound the neighbour 11\nthread 0 1+2,5+1\nthread 1 0+0\n"

  def test_a_record_out_of_its_grammar_is_refused
    assert_equal [[[1, 2], [5, 1]], []], Fuzz::Record.parse(RECORD).calls
    ['thread 1 0+0' => 'thread 2 0+0', 'thread 0 1+2,5+1' => 'thread 0 1+2,', 'seed 0' => 'seed x',
     'found ' => "found \e", "thread 1 0+0\n" => "thread 1 0+0\nthread 0 0+0\n"].first.each do |old, new|
      assert_raises(Fuzz::ReportError, new) { Fuzz::Record.parse(RECORD.sub(old, new)) }
    end
  end

  # A stand-in for the replay: the finding needs thread 0's call 3 and thread 1's call 57, in that order.
  def test_the_minimizer_drops_every_call_the_finding_does_not_need
    record = Fuzz::Record.new(seed: SEED, draw: DRAW, threads: 3, calls: [[[0, 40]], [[50, 30]], [[0, 9]]], found: 'the neighbour 11')
    needs = lambda do |candidate|
      indices = candidate.calls.map { |runs| runs.flat_map { |first, count| (first...first + count).to_a } }
      indices.fetch(0).include?(3) && (indices[1] || []).include?(57)
    end
    steps = 0
    minimal = Fuzz::Minimizer.new(reproduces: ->(candidate) { steps += 1; needs.call(candidate) }).call(record)

    assert_equal [[[3, 1]], [[57, 1]]], minimal.calls
    assert_equal 2, minimal.threads
    assert_operator steps, :<, 80
  end

  # A recorded finding reproduces when a replay finds what it found, whatever the round and
  # tasks: a kernel stop and a hang each only themselves.
  def test_a_replay_reproduces_only_what_the_record_found
    record = judge(serial(neighbour: { 2 => 'FAILED 11' })).records.fetch(0)
    replay = ->(neighbour) { judge(serial(replay: true, neighbour: neighbour), replayed: record) }

    assert Fuzz.reproduces(record, replay.call({ 1 => 'FAILED 11' }))
    refute Fuzz.reproduces(record, replay.call({ 1 => 'FAILED 12' }))
    refute Fuzz.reproduces(record, replay.call({}))
    hang = record.with(found: 'hang or end; tasks 3 to 3')
    stopped = replay.call({}).with(findings: ['kernel stop: frame; tasks 1 to 2'])
    refute Fuzz.reproduces(hang, stopped)
    assert Fuzz.reproduces(hang, stopped.with(findings: ['hang or end: QEMU checkpoint timed out: sysfuzz-round-1; tasks 1 to 1']))
    # A boot that never printed the record's seed line replayed nothing, whatever it found.
    unstarted = judge('', ended: 'CPU count must be between 1 and 8', replayed: record)
    refute Fuzz.reproduces(hang, unstarted)
    refute Fuzz.reproduces(record, judge(serial(neighbour: { 1 => 'FAILED 11' }), replayed: record))
    refute Fuzz.reproduces(record.with(seed: SEED + 1), replay.call({ 1 => 'FAILED 11' }))
  end

  # The minimizer's entry on a recorded finding: the replay stand-in finds the neighbour's
  # failure only while thread 1's call 20 is among the record's calls.
  def test_minimize_shrinks_a_recorded_finding_to_the_calls_that_reproduce_it
    record = judge(serial(neighbour: { 2 => 'FAILED 11' })).records.fetch(0)
    replays = 0
    replay = lambda do |candidate|
      replays += 1
      found = candidate.calls.fetch(1).any? { |first, count| (first...first + count).cover?(20) }
      judge(serial(replay: true, neighbour: found ? { 1 => 'FAILED 11' } : {}), replayed: candidate)
    end
    minimal = Fuzz.minimize(record, replay: replay)

    assert_equal [[], [[20, 1]]], minimal.calls
    assert_equal record.found, minimal.found
    assert_operator replays, :<, 40
    error = assert_raises(Erx::Error) { Fuzz.minimize(record, replay: ->(candidate) { judge(serial(replay: true), replayed: candidate) }) }
    assert_includes error.message, 'does not reproduce'
  end

  CORPUS_RECORD = "sysfuzz finding\nseed 0000000000005eed\ndraw 00000000000d4a3e\nfound round 2: the neighbour 12; tasks 3 to 4\nthread 0 0+100,103+5\nthread 1 0+0\n"

  # A tree whose corpus holds files, each name mapped to its text, beside the guest's share.h.
  def with_corpus(files)
    Dir.mktmpdir do |root|
      directory = File.join(root, Fuzz::CORPUS)
      FileUtils.mkdir_p(directory)
      FileUtils.cp(File.join(ROOT, Fuzz::GUEST, 'share.h'), File.join(root, Fuzz::GUEST))
      files.each { |name, text| File.write(File.join(directory, name), text) }
      yield root
    end
  end

  def outcome_of(findings: [], failures: [])
    Fuzz::Outcome.new(seed: SEED, cell: 'hvf-1cpu', serial: 'serial.log', findings: findings, failures: failures, report: nil, records: [])
  end

  # Every record replays, in name order, before the fuzzing; a replay's finding and failure
  # are the run's, named by the record's file. Seeded fault: a campaign that skips an entry.
  def test_every_corpus_record_replays_before_the_fuzzing
    files = %w[b-two.txt a-one.txt c-three.txt].to_h { |name| [name, CORPUS_RECORD.sub('seed 0000000000005eed', "seed #{format('%016x', name.size)}")] }
    with_corpus(files) do |root|
      order = []
      replay = lambda do |name, record|
        order << [name, record.seed]
        name == 'b-two.txt' ? outcome_of(findings: ['round 1: the neighbour 12; tasks 1 to 1'], failures: ['no done line']) : outcome_of
      end
      outcome = Fuzz.campaign(root, replay: replay, fuzz: -> { order << :fuzz; outcome_of(findings: ['round 3: the neighbour 11; tasks 5 to 6']) })

      assert_equal [['a-one.txt', 9], ['b-two.txt', 9], ['c-three.txt', 11], :fuzz], order
      assert_equal ['corpus b-two.txt seed 0000000000005eed: round 1: the neighbour 12; tasks 1 to 1', 'round 3: the neighbour 11; tasks 5 to 6'],
                   outcome.findings
      assert_equal ['corpus b-two.txt seed 0000000000005eed: no done line'], outcome.failures
    end
  end

  # A file the corpus does not name as a record, or a record out of its grammar, stops the
  # run: skipping it would leave a finding unreplayed with the run reported clean.
  def test_a_corpus_entry_of_another_name_or_out_of_grammar_is_refused
    nine = CORPUS_RECORD + (2..8).map { |thread| "thread #{thread} 0+0\n" }.join
    { 'finding.rec' => CORPUS_RECORD, 'Upper.txt' => CORPUS_RECORD, 'bad.txt' => CORPUS_RECORD.sub('thread 1 ', 'thread 2 '),
      'nine.txt' => nine }.each do |name, text|
      with_corpus('a.txt' => CORPUS_RECORD, name => text) do |root|
        error = assert_raises(Erx::Error) { Fuzz.campaign(root, replay: ->(*) { flunk 'replayed' }, fuzz: -> { flunk 'fuzzed' }) }
        assert_includes error.message, name
      end
    end
    Dir.mktmpdir { |root| assert_raises(Erx::Error) { Fuzz.corpus(root) } }
    with_corpus({}) do |root|
      Dir.mkdir(File.join(root, Fuzz::CORPUS, 'dir.txt'))
      assert_includes assert_raises(Erx::Error) { Fuzz.corpus(root) }.message, 'dir.txt'
    end
  end

  # A record names the draw that made its calls (the hash of the generator's and the
  # limits' sources), and a replay under another draw would make other calls, so it is
  # refused before any boot with how to re-record the record; an edit of the program
  # outside the limits, such as the neighbour's seeded write, keeps the draw. Seeded
  # fault: a replay that does not compare the draws (the runner stand-in fails on first use).
  def test_a_replay_of_a_record_another_draw_made_is_refused
    record = Fuzz::Record.parse(CORPUS_RECORD.sub(DRAW, Fuzz.draw(ROOT)))
    Dir.mktmpdir do |source|
      guest = File.join(source, Fuzz::GUEST)
      FileUtils.mkdir_p(File.dirname(guest))
      FileUtils.cp_r(File.join(ROOT, Fuzz::GUEST), File.dirname(guest))
      File.write(File.join(guest, 'program.c'), "#{File.read(File.join(guest, 'program.c'))}\n/* outside the limits */\n")
      assert_equal Fuzz.draw(ROOT), Fuzz.draw(source), 'an edit outside the limits changed the draw'
      File.write(File.join(guest, 'gen.c'), "#{File.read(File.join(guest, 'gen.c'))}\n/* a changed generator */\n")
      run = Fuzz::Run.new(root: source, runner: Object.new, platform: Object.new)
      error = assert_raises(Erx::Error) { run.replay(record, accel: 'hvf', rounds: 1, build: false) }
      assert_includes error.message, 're-record'
    end
  end

  # The committed corpus reads whole, and each record names threads the guest can run and
  # the tree's draw, so every run replays it rather than refusing it.
  def test_the_committed_corpus_reads
    corpus = Fuzz.corpus(ROOT)

    refute_empty corpus
    corpus.each do |name, record|
      assert_includes 1..Fuzz.threads_max(ROOT), record.threads, name
      assert_equal Fuzz.draw(ROOT), record.draw, "#{name} was drawn by another draw: re-record it"
    end
  end
end
