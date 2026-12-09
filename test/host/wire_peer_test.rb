# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'socket'
require 'stringio'
require 'tmpdir'
require 'zlib'
require_relative '../../tools/lib/erx/wire_peer'

# The wire rows' Mac client (Erx::WirePeer, docs/design-bench.md, "Their tests") against
# a stand-in board on the host's loopback that writes each act's byte and checks what
# the client did: I's pattern, O's answer, H's wrk run with its argument vector, and E's
# end. A stand-in that asks for a load over 120 s, or writes an unknown byte, is refused.
class WirePeerTest < Minitest::Test
  PATTERN_BYTES = 1_048_576

  def setup
    @server = TCPServer.new('127.0.0.1', 0)
    @dir = Dir.mktmpdir('erx-wire-peer-test')
    @wrk = File.join(@dir, 'wrk')
    File.write(@wrk, "#!/usr/bin/env ruby\nFile.write(File.join(__dir__, 'argv'), ARGV.join(' '))\n")
    FileUtils.chmod(0o755, @wrk)
  end

  def teardown
    @server.close
    FileUtils.rm_rf(@dir)
  end

  def test_each_act_is_done_and_e_ends_the_client
    block = Erx::BenchCorpus.stream_block
    pattern = block * (PATTERN_BYTES / block.bytesize)
    board = Thread.new do
      received = act('I') { |socket| socket.read }
      answer = act('O') do |socket|
        socket.write(pattern)
        socket.close_write
        socket.read(12)
      end
      act("H\x01".b) { |_socket| nil }
      act('E') { |_socket| nil }
      [received, answer]
    end
    assert_equal 0, peer.call
    received, answer = board.value
    assert_equal pattern, received
    assert_equal [0, PATTERN_BYTES, Zlib.crc32(pattern)], answer.unpack('NNN')
    assert_equal "-t 4 -c 64 -d 1s http://127.0.0.1:#{Erx::WirePeer::HTTP_PORT}/body", File.read(File.join(@dir, 'argv'))
  end

  def test_a_load_over_120_seconds_is_refused
    board = Thread.new { act("H\xc8".b) { |_socket| nil } }
    error = assert_raises(Erx::Error) { peer.call }
    assert_match(/a load of 200 s, over 120/, error.message)
    board.join
    refute File.exist?(File.join(@dir, 'argv'))
  end

  def test_an_unknown_act_byte_is_refused
    board = Thread.new { act('X') { |_socket| nil } }
    error = assert_raises(Erx::Error) { peer.call }
    assert_match(/unknown act byte 58/, error.message)
    board.join
  end

  private

  def peer
    Erx::WirePeer.new('127.0.0.1', wrk: @wrk, out: File.open(File.join(@dir, 'out'), 'w'), pattern_bytes: PATTERN_BYTES,
                                   stream_port: @server.addr[1])
  end

  # One act: a connection accepted, the act's bytes written, then the stand-in's own part.
  def act(bytes)
    socket = @server.accept
    socket.write(bytes)
    yield(socket)
  ensure
    socket&.close
  end
end
