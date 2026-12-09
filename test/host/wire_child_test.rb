# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'rbconfig'
require 'tmpdir'
require_relative '../../tools/lib/erx/wire_child'

# The walk's child (Erx::WireChild, docs/design-bench.md, "Their tests"): the destination
# rule admits only an address of the Mac's own subnet that is neither the Mac's nor the
# subnet's network or broadcast address, and stopping a started client's group leaves no
# client and no child of it, whether the client ends at SIGTERM or holds out for SIGKILL.
class WireChildTest < Minitest::Test
  LINK = { local: '192.168.7.2', netmask: '255.255.255.0' }.freeze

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

  private

  # A stand-in client that starts a child of its own (as the client starts wrk), writes
  # the child's pid and waits; its group stopped. Returns the client's end.
  def stopped(trap_term:)
    Dir.mktmpdir('erx-wire-child-test') do |dir|
      script = File.join(dir, 'client.rb')
      File.write(script, <<~RUBY)
        trap('TERM', 'IGNORE') if #{trap_term}
        child = Process.spawn('sleep', '300')
        File.write(File.join(__dir__, 'child'), child.to_s)
        sleep 300
      RUBY
      started = Erx::WireChild.start([RbConfig.ruby, script], log: File.join(dir, 'log'))
      child_file = File.join(dir, 'child')
      sleep 0.05 until File.size?(child_file)
      child = Integer(File.read(child_file))
      ended = Erx::WireChild.stop(started)
      refute alive?(started.pid), 'the client outlived its stop'
      sleep 0.05 while alive?(child) && !zombie?(child)
      refute alive?(child) && !zombie?(child), "the client's child outlived its group's stop"
      ended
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
  def zombie?(pid) = `ps -o stat= -p #{Integer(pid)}`.start_with?('Z')
  # --ssh takes any ssh destination; the destination rule connects to its host.
  def test_the_destination_rules_host_is_the_ssh_destinations_host
    %w[192.0.2.1 root@192.0.2.1 ssh://root@192.0.2.1:2222 ssh://192.0.2.1].each do |destination|
      assert_equal '192.0.2.1', Erx::WireChild.host(destination), destination
    end
    assert_equal 'pi', Erx::WireChild.host('root@pi')
  end

end
