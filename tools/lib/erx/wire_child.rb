# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'ipaddr'
require 'socket'
require_relative 'error'

module Erx
  # The walk's half of the wire rows (docs/design-bench.md, "Where they run, and how the
  # Mac joins a boot", "What reaches the wire run"): the destination rule, which lets the
  # Mac client start only against an address on the Mac's own link to the board, and the
  # client as a child of the walk in a process group of its own, with wrk as its child in
  # the same group, so stopping the group at the boot's end leaves no stream, connection
  # or wrk behind.
  module WireChild
    STOP_SECONDS = 10
    POLL_SECONDS = 0.1
    # Why the walk did not start a boot's client: the destination rule refused the READY
    # line's address, or the client could not be spawned.
    OFF_LINK = 'address off the link'
    UNSTARTED = 'the client could not start'
    # A client's end, a fact of its boot: `exited N` or `stopped` (stop), or `not started`
    # with one of the reasons above (Client#start).
    UNSTARTED_ENDS = [OFF_LINK, UNSTARTED].to_h { |reason| [reason, "not started, #{reason}"] }.freeze
    ENDS = /\A(?:exited [0-9]{1,3}|stopped|#{UNSTARTED_ENDS.values.map { |text| Regexp.escape(text) }.join('|')})\z/
    # A started client: its pid, which is also its group's id.
    Started = Data.define(:pid)

    module_function

    # nil when the walk may start the client against address, else the boot's reason. The
    # link is derived, never declared: the local address a UDP socket connected to the
    # walk's ssh host takes, and that address's netmask.
    def refusal(address, ssh_host:)
      local = local_address(host(ssh_host))
      netmask = netmask_of(local) or return OFF_LINK
      allowed?(address, local: local, netmask: netmask) ? nil : OFF_LINK
    rescue SystemCallError, SocketError
      OFF_LINK
    end

    # Whether text is a client's end (ENDS).
    def end?(text) = text.is_a?(String) && ENDS.match?(text)

    # The host of an ssh destination, [ssh://][user@]host[:port] as --ssh takes it: the
    # host a socket can connect to. A name ssh's own configuration maps elsewhere is not
    # followed.
    def host(destination) = destination.to_s.delete_prefix('ssh://').sub(/\A[^@]*@/, '').sub(/:[0-9]+\z/, '')

    # Whether address lies in local's subnet and is neither local itself nor the subnet's
    # network or broadcast address.
    def allowed?(address, local:, netmask:)
      ip = IPAddr.new(address)
      subnet = IPAddr.new(local).mask(netmask)
      ip.ipv4? && subnet.include?(ip) && ![IPAddr.new(local), subnet, subnet | ~IPAddr.new(netmask)].include?(ip)
    rescue IPAddr::Error
      false
    end

    # The client started as argv's child in a group of its own, standard input closed and
    # its output, wrk's included, in log.
    # argv has a program and its arguments, so Process.spawn never hands it to a shell.
    def start(argv, log:)
      raise Error, 'wire child: an argument vector has a program and its arguments' unless argv.size > 1

      Started.new(pid: Process.spawn(*argv, pgroup: true, in: :close, out: log, err: log))
    end

    # The group sent SIGTERM, SIGKILL STOP_SECONDS later, and the client reaped: the
    # client's end, `exited N` or `stopped`.
    # The group takes SIGKILL however the wait ends, a signal to the walk during it
    # included, and a client already reaped is stopped.
    def stop(started)
      signal_group('TERM', started.pid)
      status = reaped(started.pid, Process.clock_gettime(Process::CLOCK_MONOTONIC) + STOP_SECONDS)
      signal_group('KILL', started.pid)
      status ||= Process.wait2(started.pid).last
      status.exited? ? "exited #{status.exitstatus}" : 'stopped'
    rescue Errno::ECHILD
      'stopped'
    ensure
      signal_group('KILL', started.pid)
    end

    def reaped(pid, until_at)
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= until_at

        sleep(POLL_SECONDS)
      end
    end

    # A group whose members have all gone takes no signal.
    def signal_group(signal, pgid)
      Process.kill(signal, -pgid)
    rescue Errno::ESRCH
      nil
    end

    def local_address(host)
      UDPSocket.open { |socket| socket.connect(host, 22).then { socket.local_address.ip_address } }
    end

    def netmask_of(local)
      Socket.getifaddrs.find { |ifaddr| ifaddr.addr&.ipv4? && ifaddr.addr.ip_address == local }&.netmask&.ip_address
    end

    private_class_method :reaped, :signal_group, :local_address, :netmask_of

    # The walk's Mac client (BoardRun's peer): argv, `tools/erx bench wire-peer`, started
    # with --wrk naming the wrk the walk found (WireBench::Wrk), whose SHA-256 the run's
    # record holds, and a READY line's address once the destination rule allows it, its
    # output in LOG in the walk's directory, and stopped at the boot's end.
    class Client
      LOG = 'wire-peer.log'

      def initialize(argv:, ssh_host:, wrk:)
        @argv = argv
        @ssh_host = ssh_host
        @wrk = wrk
      end

      def wrk_sha256 = @wrk.sha256

      # The Started client, or its end when it was not started: `not started, REASON`.
      def start(address, directory:)
        refused = WireChild.refusal(address, ssh_host: @ssh_host)
        return UNSTARTED_ENDS.fetch(refused) if refused

        WireChild.start([*@argv, '--wrk', @wrk.path, address],
                        log: [File.join(directory, LOG), File::WRONLY | File::CREAT | File::APPEND, 0o644])
      rescue SystemCallError
        UNSTARTED_ENDS.fetch(UNSTARTED)
      end

      def stop(started) = WireChild.stop(started)
    end
  end
end
