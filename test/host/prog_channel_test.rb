# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'

# The channel's send, the only writer of a program's outbound lane (liberx/program/channel.h),
# through test/fixtures/prog_channel_driver.c, which plays the session and the backend: a frame
# is written whole; a send without room for its whole frame writes nothing and waits until the
# executor's announcement of room brings enough; a sender still waiting when another leaves is woken to
# publish its need again; two senders' frames never interleave; a frame larger than
# the ring streams through it under the lane's open record, which keeps every other sender,
# the executor's no-wait send among them, from the lane until its close wakes them, and a
# frame past ERX_PROG_FRAME_MAX is refused with ERX_ERANGE; the send's decision holds its
# properties over every input. A kill is a request on a reply slot that waits for its
# reply, which only its own slot's reply ends, and a kill of signal 0 a probe on one; a kill with
# no target in the request table is answered without one; with every worker slot held a
# request waits for a free one; a reply's frame stays with its slot while its requester's callback
# runs. A wait4 sleeps while its child runs and returns its status once its exit is recorded,
# sending {waited} on a worker slot; with SIGCHLD ignored the executor reaps ended children
# itself on its own slot, one reap at a time. Every case runs under the address and undefined sanitizers,
# and the threaded cases under the thread sanitizer too (docs/design-programs.md, "The
# channel" and "The program protocol"). Each seeded fault must fail its case.
class ProgChannelTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  CHANNEL = 'liberx/program/channel.c'
  WAIT = 'liberx/program/wait.c'
  SOURCES = %w[liberx/erx_lane.c liberx/program/wake.c liberx/program/inbound.c liberx/program/signal.c
               liberx/program/child.c
               liberx/erx_profile.c liberx/erx_etf.c kernel/crypto/blake3/blake3.c kernel/crypto/blake3/blake3_portable.c
               build/gen/liberx/generated/prog_profile.c build/gen/liberx/generated/abi_reader.c
               test/fixtures/prog_channel_driver.c].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g', '-pthread'].freeze
  SANITIZERS = {
    address: ['-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'],
    thread: ['-fsanitize=thread']
  }.freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  CASES = %w[whole first wait cut waiters two large defer executor step kill probe local slots keep childwait
             reap spawned].freeze
  THREADED = %w[wait cut waiters two large defer executor kill probe slots keep childwait spawned].freeze

  # A seeded fault, the case that catches it, and the edit that plants it.
  MUTANTS = {
    'a frame that fits the ring streams' => [CHANNEL, 'cut', 'item.whole = len <= ERX_PROG_WHOLE_MAX;',
                                             'item.whole = false;'],
    'a woken send does not look at the room again' =>
      [CHANNEL, 'wait', 'const bool more = seen.put == 0 || seen.put == ERX_LANE_PUT_SHORT;',
       'const bool more = seen.put == 0;'],
    'a sender that leaves does not wake those still waiting' =>
      [CHANNEL, 'waiters', "\terx_prog_waitq_wake(&room_waiters);\n\t(void)pthread_mutex_unlock(&lock);\n\t/* The session",
       "\t(void)pthread_mutex_unlock(&lock);\n\t/* The session"],
    'the whole bound forgets the record header' =>
      [CHANNEL, 'large', 'item.whole = len <= ERX_PROG_WHOLE_MAX;',
       'item.whole = len <= ERX_PROGRAM_LANE;'],
    'a stream sets no mark' => [CHANNEL, 'defer', 'streaming = seen.owner = true;', 'seen.owner = true;'],
    'a stream that closes wakes none of the senders it kept' =>
      [CHANNEL, 'defer', "\t\t\terx_prog_waitq_wake(&close_waiters);\n", ''],
    'a stream that closes does not wake the executor' =>
      [CHANNEL, 'executor', "\tif (executor != ERX_NO_EXECUTOR_SLOT)\n\t\t(void)erx_executor_wake(executor);\n",
       "\t(void)executor;\n"],
    'a requester returns before its reply' => [CHANNEL, 'kill', "\t\treply_wait(slot);\n", "\t\t(void)reply_wait;\n"],
    'a reply is read on a slot its request did not take' =>
      [CHANNEL, 'kill', "read = erx_prog_inbound_read(&slots,", "slots.busy[0] = slots.busy[1] = ERX_PROG_REQUEST_KILL;\n\tread = erx_prog_inbound_read(&slots,"],
    'a reply frame is overwritten while its requester holds it' =>
      [CHANNEL, 'keep', "\t\tspare = slot_frame[got->slot];\n\t\tslot_frame[got->slot] = kept;\n", "\t\t(void)kept;\n"],
    "a spawn's reply reaches its spawner before its child enters the table" =>
      [CHANNEL, 'spawned', "\t\tread = erx_prog_child_started(got->u.reply.u.spawn.u.ok.process_id);\n", "\t\tread = true;\n"],
    'a wait does not sleep while its child runs' =>
      [WAIT, 'childwait', "ERX_PROG_WAIT_SLEEP &&\n\t    !nohang", "ERX_PROG_WAIT_SLEEP &&\n\t    nohang"],
    'a reap goes before the last one is answered' =>
      [WAIT, 'reap', "\t\tif (!erx_prog_channel_executor_answered())\n\t\t\treturn;\n", "\t\t(void)erx_prog_channel_executor_answered();\n"],
    'a reaped child is left to the waits' =>
      [WAIT, 'reap', 'const bool reap = reaps_itself();', 'const bool reap = reaps_itself() && false;']
  }.freeze

  def test_each_case_under_the_address_and_undefined_sanitizers
    with_driver({}, :address) do |driver|
      CASES.each { |name| assert_equal "ok #{name}", run_case(driver, name), name }
    end
  end

  def test_threaded_cases_under_the_thread_sanitizer
    with_driver({}, :thread) do |driver|
      THREADED.each { |name| assert_equal "ok #{name}", run_case(driver, name), name }
    end
  end

  def test_seeded_faults_are_caught
    Dir.mktmpdir('erx-prog-channel-mutant-') do |directory|
      MUTANTS.each do |name, (file, kase, original, replacement)|
        source = File.read(File.join(ROOT, file))
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        path = File.join(directory, "#{name.tr(' ', '-')}.c")
        File.write(path, source.sub(original, replacement))
        with_driver({ file => path }, :address) do |driver|
          refute_equal "ok #{kase}", run_case(driver, kase), "seeded fault not caught: #{name}"
        end
      end
    end
  end

  private

  # The driver built from the layer's sources, each file of mutated replaced by its mutant.
  def with_driver(mutated, sanitizer)
    Dir.mktmpdir('erx-prog-channel-') do |directory|
      binary = File.join(directory, 'driver')
      includes = ['-I', ROOT, '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'build/gen/include'),
                  '-I', File.join(ROOT, 'kernel/crypto')]
      sources = [CHANNEL, WAIT, *SOURCES].map { |path| mutated.fetch(path) { File.join(ROOT, path) } }
      output, status = Open3.capture2e(COMPILER, *FLAGS, *SANITIZERS.fetch(sanitizer), *includes,
                                       *sources, '-o', binary)
      assert status.success?, "compiling the driver failed:\n#{output}"
      yield binary
    end
  end

  # The case's last line: "ok NAME", or what the driver or a sanitizer said instead.
  def run_case(driver, name)
    output, = Open3.capture2e({ 'TSAN_OPTIONS' => 'halt_on_error=1', 'ASAN_OPTIONS' => 'detect_leaks=0' },
                              driver, name, stdin_data: '')
    lines = output.lines.map(&:chomp)
    lines.last == "ok #{name}" && lines.size == 1 ? lines.last : output
  end
end
