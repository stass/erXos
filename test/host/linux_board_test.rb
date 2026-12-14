# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/linux_board'
require_relative '../../tools/lib/erx/linux_erlang_guest'
require_relative '../../tools/lib/erx/platform'
require_relative '../../tools/lib/erx/runner'

# Linux on the Raspberry Pi 4 (docs/design-bench.md, "Linux on the same board"): the set's
# layout beside erXos's, and the board's /init, which builds on the host for the board.
# The record of a Linux walk is BoardRecord's, tested with it.
class LinuxBoardTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PI = Erx::Platform.load(root: ROOT, name: 'raspi4b')
  LINUX = { Erx::LinuxBoard::KERNEL => '/k/kernel8.img', Erx::LinuxBoard::TREE => '/k/bcm2711-rpi-4-b.dtb',
            Erx::LinuxBoard::LICENSE => '/k/COPYING.linux' }.freeze
  FIRMWARE = { 'start4.elf' => '/f/start4.elf', 'fixup4.dat' => '/f/fixup4.dat' }.freeze

  def plan(firmware: FIRMWARE)
    Erx::LinuxBoard.plan(platform: PI, command_line: Erx::LinuxBoard.command_line('posix'), linux: LINUX, initramfs: '/b/initramfs.cpio',
                         bl31: '/b/bl31.bin', bl31_license: '/b/license.rst', firmware: firmware)
  end

  def test_the_set_is_erxoss_partition_with_linuxs_kernel_tree_and_initramfs
    laid = plan
    assert_equal '/k/kernel8.img', laid.fetch('kernel8.img')
    assert_equal '/k/bcm2711-rpi-4-b.dtb', laid.fetch('bcm2711-rpi-4-b.dtb')
    assert_equal '/b/initramfs.cpio', laid.fetch('initramfs.cpio')
    assert_equal '/b/bl31.bin', laid.fetch('bl31.bin')
    assert_equal '/f/start4.elf', laid.fetch('start4.elf')
    # write_set writes config.txt with a bench set's settings.
    card = Erx::BootPartition.card_settings(PI, bench: true)
    config = laid.fetch('config.txt').text(card)
    erxos = Erx::BootPartition.config_txt(PI, overlays: [], build_kind: Erx::BuildKind::DEVELOPMENT, card: card)
    assert config.start_with?(erxos), "config.txt is not erXos's bench sets' own"
    assert config.end_with?("initramfs initramfs.cpio 0x10000000\n")
    refute_match(/^dtoverlay=/, config)
    # Linux boots with erXos's clock and memory, the whole 4 GB board (docs/design-bench.md).
    assert_match(/^arm_freq=1500\nforce_turbo=1\n.*^total_mem=4096$/m, config)
    assert_equal 'console=ttyS0,115200 quiet cpufreq.default_governor=performance panic=-1 maxcpus=4 -- posix 4', laid.fetch('cmdline.txt').bytes
    laid.each_key { |name| assert_match Erx::BootPartition::NAME, name }
  end

  def test_linux_on_the_board_runs_only_what_linuxs_guest_runs
    assert Erx::LinuxBoard.runs?('posix')
    assert Erx::LinuxBoard.runs?('wake')
    refute Erx::LinuxBoard.runs?('xdomain')
    # A benchmark whose cells land in a board boot of Linux's Erlang guest runs there.
    assert Erx::LinuxBoard.runs?('erl')
    assert Erx::LinuxBoard.runs?('wire')
    assert Erx::LinuxBoard.runs?('erl-start')
    refute Erx::LinuxBoard.runs?('blk')
  end

  # An Erlang run's line also asks the kernel for the wired address by DHCP and hands
  # /init the nodes' scheduler count; the client's term is a file of the initramfs.
  def test_an_erlang_runs_line_asks_for_the_wired_address_and_carries_no_term
    %w[erl wire].each do |name|
      assert_equal 'console=ttyS0,115200 quiet cpufreq.default_governor=performance panic=-1 maxcpus=4 ip=dhcp -- 4',
                   Erx::LinuxBoard.command_line(name)
    end
  end

  def test_firmware_that_would_replace_a_file_of_the_set_is_refused
    error = assert_raises(Erx::Error) { plan(firmware: FIRMWARE.merge('config.txt' => '/f/config.txt')) }
    assert_match(/config\.txt would replace/, error.message)
  end

  # The board's /init (bench/linux/init.c with ERX_INIT_BOARD), and the guest's beside it,
  # build and link for Linux with erXos's compiler, as LinuxBoard.lay_out builds them;
  # skipped where the compiler or Linux's C library is not at hand.
  def test_the_boards_init_builds_for_linux
    skip 'set ERX_CLANG and ERX_LLD' unless ENV['ERX_CLANG'] && ENV['ERX_LLD']
    Dir.mktmpdir('erx-linux-board-') do |directory|
      runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
      usr = begin
        Erx::LinuxGuest.lock(root: ROOT, runner: runner).fetched_tree(Erx::LinuxGuest::MUSL_DEV)
      rescue Erx::Error => e
        skip e.message
      end
      [['-DERX_INIT_BOARD'], []].each do |mode|
        output = File.join(directory, mode.empty? ? 'guest' : 'board')
        Dir.mkdir(output)
        program = Erx::LinuxGuest.compile(root: ROOT, usr: usr, output: output, runner: runner, source: Erx::LinuxGuest::INIT,
                                          flags: ['-DERX_INIT_DEADLINE_S=60u', *mode, '-Werror'])
        assert File.size(program).positive?
      end
      # The Erlang guest's /init of each boot, for the board and for QEMU: the board's erl
      # boot mounts the card's data partition and loads no module, QEMU's loads one.
      %w[xdomain erl wire].product([true, false]).each do |boot, board|
        output = File.join(directory, "erlang-#{boot}-#{board}")
        Dir.mkdir(output)
        flags = Erx::LinuxErlangGuest.init_flags(Erx::LinuxErlangGuest::WORKLOADS.fetch(boot), bindir: '/otp/bin',
                                                                                             modules: board ? [] : ['kernel/a.ko'], board: board)
        program = Erx::LinuxGuest.compile(root: ROOT, usr: usr, output: output, runner: runner, source: Erx::LinuxErlangGuest::INIT,
                                          flags: [*flags, '-Werror'])
        assert File.size(program).positive?
      end
    end
  end
end
