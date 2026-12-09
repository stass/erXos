# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'ipaddr'
require 'socket'
require 'zlib'
require_relative 'bench_corpus'
require_relative 'error'

module Erx
  # The wire rows' Mac client, `tools/erx bench wire-peer ADDR` (docs/design-bench.md,
  # "Where they run, and how the Mac joins a boot"): the wire's far end of the board's
  # run (bench/erx_wire_bench.erl). It knows no plan: it connects to the board's stream
  # port, reads the one byte the board writes and does what it names, then connects again,
  # until the board writes E or its own deadline passes:
  #
  #   I     writes the stream pattern, half-closes, reads to the end
  #   O     reads to the end, at most the pattern's length, and answers its count and
  #         CRC-32, twelve bytes big-endian
  #   H, D  closes, runs wrk -t 4 -c 64 -d Ds against /body on the HTTP port, D at most
  #         120, then connects again
  #   E     ends, status 0
  #
  # So a board that misbehaves can make it write the pattern, read at most the pattern
  # and load the board's own address on the HTTP port for at most 120 s at a time, and
  # nothing else. Every wait is bounded: a connect within 30 s of the last act's end, a
  # read or write that moves no byte for 10 s, an act byte that does not come within
  # ACT_SECONDS, wrk past D and a margin; each fails the
  # client with an Erx::Error. wrk is a child started with an argument vector, its
  # output the client's, and is stopped with the client's process group when the walk
  # stops it.
  class WirePeer
    STREAM_PORT = 8780
    HTTP_PORT = 8781
    LOAD_MAX_SECONDS = 120
    CONNECT_SECONDS = 30
    IDLE_SECONDS = 10
    # The longest the board may take to write the next act's byte: a load that ended
    # early leaves the board waiting out its plan, at most 120 s, before it accepts again.
    ACT_SECONDS = LOAD_MAX_SECONDS + CONNECT_SECONDS
    WRK_MARGIN_SECONDS = 10
    RETRY_SECONDS = 0.2
    WRK = %w[-t 4 -c 64].freeze

    def initialize(address, wrk: 'wrk', out: $stdout, pattern_bytes: BenchCorpus::STREAM_BYTES,
                   stream_port: STREAM_PORT, http_port: HTTP_PORT, deadline_seconds: 3600)
      @address = IPAddr.new(address).tap { |ip| raise Error, "wire-peer: #{address} is not an IPv4 address" unless ip.ipv4? }.to_s
      @wrk = wrk
      @out = out
      @block = BenchCorpus.stream_block
      raise Error, 'wire-peer: the pattern is not whole blocks' unless (pattern_bytes % @block.bytesize).zero?

      @blocks = pattern_bytes / @block.bytesize
      @stream_port = stream_port
      @http_port = http_port
      @deadline = now + deadline_seconds
    rescue IPAddr::InvalidAddressError
      raise Error, "wire-peer: #{address} is not an IPv4 address"
    end

    # Does the board's acts until it writes E; raises Erx::Error on an act it refuses or a
    # bound that passes.
    def call
      loop do
        socket = connected
        begin
          act = read_exactly(socket, 1, idle: ACT_SECONDS)
          return 0 if act == 'E'

          load_seconds = act_done(act, socket)
        ensure
          socket.close unless socket.closed?
        end
        load(load_seconds) if load_seconds
      end
    rescue SystemCallError, IOError => e
      raise Error, "wire-peer: the connection to the board failed: #{e.class}"
    end

    private

    # The act's byte done on socket; the load's seconds for H, which runs once it is closed.
    def act_done(act, socket)
      case act
      when 'I' then sent(socket)
      when 'O' then answered(socket)
      when 'H' then seconds(read_exactly(socket, 1).ord)
      else raise Error, "wire-peer: the board wrote an unknown act byte #{act.unpack1('H2')}"
      end
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # A connection to the stream port, tried until CONNECT_SECONDS pass or the deadline.
    def connected
      until_at = [now + CONNECT_SECONDS, @deadline].min
      loop do
        return Socket.tcp(@address, @stream_port, connect_timeout: IDLE_SECONDS)
      rescue SystemCallError, IOError
        raise Error, "wire-peer: no connection to #{@address}:#{@stream_port} within #{CONNECT_SECONDS} s" if now >= until_at

        sleep(RETRY_SECONDS)
      end
    end

    def sent(socket)
      @blocks.times { write_all(socket, @block) }
      socket.close_write
      raise Error, 'wire-peer: the board sent bytes on an I connection' if read_some(socket, 1)

      nil
    end

    def answered(socket)
      limit = @blocks * @block.bytesize
      count = 0
      crc = 0
      while (data = read_some(socket, [limit - count + 1, 65_536].min))
        count += data.bytesize
        raise Error, 'wire-peer: the board sent more than the pattern' if count > limit

        crc = Zlib.crc32(data, crc)
      end
      write_all(socket, [count >> 32, count & 0xffff_ffff, crc].pack('NNN'))
      nil
    end

    def seconds(value)
      raise Error, "wire-peer: the board asked for a load of #{value} s, over #{LOAD_MAX_SECONDS}" if value > LOAD_MAX_SECONDS

      value
    end

    # wrk against /body for seconds, stopped if it outlives them by the margin; its
    # status is said, not raised: the board sees a load that stopped early.
    def load(seconds)
      argv = [@wrk, *WRK, '-d', "#{seconds}s", "http://#{@address}:#{@http_port}/body"]
      pid = Process.spawn(*argv, in: :close, out: @out, err: @out)
      status = waited(pid, now + seconds + WRK_MARGIN_SECONDS)
      @out.puts("wire-peer: wrk #{status ? "exited #{status.exitstatus.inspect}" : 'stopped at its deadline'}")
    rescue SystemCallError => e
      @out.puts("wire-peer: wrk could not be started: #{e.class}")
    end

    def waited(pid, until_at)
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        break if now >= until_at

        sleep(RETRY_SECONDS)
      end
      Process.kill('KILL', pid)
      Process.wait(pid)
      nil
    end

    # Exactly count bytes, each piece within idle seconds.
    def read_exactly(socket, count, idle: IDLE_SECONDS)
      data = +''.b
      while data.bytesize < count
        piece = read_some(socket, count - data.bytesize, idle: idle)
        raise Error, 'wire-peer: the board closed the connection early' if piece.nil?

        data << piece
      end
      data
    end

    # The next bytes, at most most, or nil at the stream's end; no byte for idle seconds fails.
    def read_some(socket, most = 65_536, idle: IDLE_SECONDS)
      raise Error, "wire-peer: no byte moved for #{idle} s" unless socket.wait_readable(idle)

      socket.read_nonblock(most, exception: false).then { |data| data == :wait_readable ? read_some(socket, most, idle: idle) : data }
    rescue Errno::ECONNRESET
      nil
    end

    def write_all(socket, bytes)
      offset = 0
      while offset < bytes.bytesize
        raise Error, "wire-peer: no byte moved for #{IDLE_SECONDS} s" unless socket.wait_writable(IDLE_SECONDS)

        written = socket.write_nonblock(bytes.byteslice(offset..), exception: false)
        offset += written unless written == :wait_writable
      end
    end
  end
end
