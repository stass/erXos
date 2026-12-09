# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'rbconfig'
require 'tmpdir'
require_relative '../../tools/lib/erx/wire_bench'
require_relative '../../tools/lib/erx/wire_child'

# The walk's child (Erx::WireChild, docs/design-bench.md, "Their tests"): the destination
# rule admits only an address of the Mac's own subnet that is neither the Mac's nor the
# subnet's network or broadcast address, and stopping a started client's group leaves no
# client and no child of it, whether the client ends at SIGTERM or holds out for SIGKILL.
class WireChildTest < Minitest::Test
  LINK = { local: '192.168.7.2', netmask: '255.255.255.0' }.freeze
  WAIT_SECONDS = 15

  def test_the_destination_rule
    assert Erx::WireChild.allowed?('192.168.7.40', **LINK)
    refute Erx::WireChild.allowed?('192.168.8.40', **LINK), 'off the subnet'
    refute Erx::WireChild.allowed?('192.168.7.2', **LINK), "the Mac's own address"
    refute Erx::WireChild.allowed?('192.168.7.0', **LINK), "the subnet's network address"
    refute Erx::WireChild.allowed?('192.168.7.255', **LINK), "the subnet's broadcast address"
    refute Erx::WireChild.allowed?('not an address', **LINK)
  end

  def test_a_client_that_ends_at_sigterm_leaves_no_child
    assert_equal 'stopped', stopped(trap_term: false)
  end

  def test_a_client_that_ignores_sigterm_is_killed_with_its_child
    assert_equal 'stopped', stopped(trap_term: true)
  end

  # --ssh takes any ssh destination; the destination rule connects to its host.
  def test_the_destination_rules_host_is_the_ssh_destinations_host
    %w[192.0.2.1 root@192.0.2.1 ssh://root@192.0.2.1:2222 ssh://192.0.2.1].each do |destination|
      assert_equal '192.0.2.1', Erx::WireChild.host(destination), destination
    end
    assert_equal 'pi', Erx::WireChild.host('root@pi')
  end

  # The client runs the wrk whose SHA-256 the walk took, by its path, and a client that
  # cannot be started is a reason, not a crash of the walk.
  def test_the_client_runs_the_wrk_the_walk_found_and_a_client_that_cannot_start_is_a_reason
    Dir.mktmpdir('erx-wire-client-test') do |dir|
      script = File.join(dir, 'client.rb')
      File.write(script, "File.write(File.join(__dir__, 'argv'), ARGV.join(' '))\n")
      wrk = Erx::WireBench::Wrk.new(path: '/opt/wrk/bin/wrk', sha256: 'ab' * 32)
      client = Erx::WireChild::Client.new(argv: [RbConfig.ruby, script], ssh_host: '127.0.0.1', wrk: wrk)
      assert_equal 'ab' * 32, client.wrk_sha256
      started = client.start('127.0.0.2', directory: dir)
      Process.wait(started.pid)
      assert_equal '--wrk /opt/wrk/bin/wrk 127.0.0.2', File.read(File.join(dir, 'argv'))
      missing = Erx::WireChild::Client.new(argv: [File.join(dir, 'no-such-client'), 'wire-peer'], ssh_host: '127.0.0.1', wrk: wrk)
      assert_equal 'not started, the client could not start', missing.start('127.0.0.2', directory: dir)
    end
  end
  # A client that ended before the boot's end is a zombie leading a group with no live
  # member, which macOS signals with EPERM, not ESRCH: the group is already gone.
  def test_a_client_that_ended_on_its_own_is_its_exit
    Dir.mktmpdir('erx-wire-child-test') do |dir|
      started = Erx::WireChild.start([RbConfig.ruby, '-e', 'exit!(3)'], log: File.join(dir, 'log'))
      wait_until('the client to exit') { zombie?(started.pid) }
      assert_equal 'exited 3', Erx::WireChild.stop(started)
    end
  end

  # A client that ended on its own but left a child in its group that holds out against
  # SIGTERM: the group still has a live member, and the stop kills it.
  def test_a_child_left_by_a_client_that_ended_is_killed
    Dir.mktmpdir('erx-wire-child-test') do |dir|
      script = File.join(dir, 'client.rb')
      File.write(script, <<~RUBY)
        # The child writes its pid once it ignores SIGTERM, and the client ends after that.
        ready = File.join(__dir__, 'child')
        Process.spawn(RbConfig.ruby, '-e', "trap('TERM', 'IGNORE'); File.write(ARGV[0], Process.pid.to_s); sleep 3600", ready)
        sleep 0.01 until File.size?(ready)
        exit!(0)
      RUBY
      started = Erx::WireChild.start([RbConfig.ruby, script], log: File.join(dir, 'log'))
      child_file = File.join(dir, 'child')
      wait_until('the client to start its child and exit') { File.size?(child_file) && zombie?(started.pid) }
      child = Integer(File.read(child_file))
      assert_equal 'exited 0', Erx::WireChild.stop(started)
      wait_until("the ended client's child to end with its group's stop") { gone?(child) }
    ensure
      kill_left(child)
    end
  end

  private

  # A stand-in client that starts a child of its own (as the client starts wrk), writes
  # the child's pid and waits; its group stopped. Returns the client's end.
  def stopped(trap_term:)
    Dir.mktmpdir('erx-wire-child-test') do |dir|
      script = File.join(dir, 'client.rb')
      File.write(script, <<~RUBY)
        trap('TERM', 'IGNORE') if #{trap_term}
        child = Process.spawn('sleep', '3600')
        File.write(File.join(__dir__, 'child'), child.to_s)
        sleep 3600
      RUBY
      started = Erx::WireChild.start([RbConfig.ruby, script], log: File.join(dir, 'log'))
      child_file = File.join(dir, 'child')
      wait_until('the client to start its child') { File.size?(child_file) }
      child = Integer(File.read(child_file))
      ended = Erx::WireChild.stop(started)
      refute alive?(started.pid), 'the client outlived its stop'
      wait_until("the client's child to end with its group's stop") { gone?(child) }
      ended
    ensure
      kill_left(child)
    end
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  # A grandchild killed with the group is reaped by init, not by this process; until then
  # it may linger as a zombie, which holds no connection.
  def zombie?(pid) = IO.popen(['ps', '-o', 'stat=', '-p', Integer(pid).to_s], &:read).start_with?('Z')
  
  def gone?(pid) = !alive?(pid) || zombie?(pid)
  
  # A wait the test fails at after WAIT_SECONDS, so a group the stop left alive fails
  # the test instead of outliving it: each stand-in sleeps far longer than this.
  def wait_until(what)
    stop_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WAIT_SECONDS
    until yield
      flunk("timed out waiting for #{what}") if Process.clock_gettime(Process::CLOCK_MONOTONIC) > stop_at
      sleep 0.05
    end
  end
  
  # A stand-in's child a failed test left behind.
  def kill_left(pid)
    Process.kill('KILL', pid) if pid
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end
end
