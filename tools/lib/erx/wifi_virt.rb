# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'error'
require_relative 'fiasco'
require_relative 'generated_abi'
require_relative 'manifest'
require_relative 'manifest_edit'
require_relative 'medium_boot'
require_relative 'net_device'
require_relative 'output_directory'
require_relative 'platform'
require_relative 'priv_files'
require_relative 'production_image'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'release_files'
require_relative 'runner'
require_relative 'session_domain'

module Erx
  # The `virt` test image of the WiFi domain over the fake chip (docs/design-wifi.md, "The
  # fake chip and its air"): the development manifest with the Pi 4's WiFi rows, read by
  # record from config/manifest/raspi4b-development.txt, their one source; the storage
  # domain's test boot script, which boots erx_wifi_fake_test, whose callback starts the
  # stand-in SDIO host registered as erx_sdio_host and the scripted air
  # (erx_wifi_fake_test_app); and synthetic firmware, NVRAM text and CLM blob under the
  # names the WiFi domain's row gives erx_wifi, packed in place of the chip's pinned files.
  # The network domain takes wlan0 once the WiFi domain's chip process offers it and runs
  # DHCP on it, as on the board.
  module WifiVirt
    BOARD = 'raspi4b'
    # The WiFi domain's records, by kind and name, in the order the Pi 4's manifest gives
    # them: its state and configuration trees and its SDIO service, which the storage domain
    # serves; its limits and its row; its medium, wlan0, which the network domain serves;
    # and its control tree and key holder's administration, which root's session holds.
    RECORDS = [%w[service wifi_state], %w[runtime_limits wifi], %w[share wifi], %w[limits wifi], %w[domain wifi],
               %w[service wifi_sdio], %w[facet wifi_sdio], %w[service wlan0], %w[facet wlan0], %w[service wifi_etc],
               %w[service wifi], %w[facet wifi_root], %w[service wpa_admin], %w[facet wpa_admin]].freeze
    # The storage domain's script with what the air needs loaded (ReleaseFiles's
    # SCRIPT_START_TYPES, 'storage') and the test application that plays the card.
    STORAGE_BOOT = ReleaseFiles.domain_boot('storage', applications: [*ReleaseFiles::RELEASE_SCRIPTS.fetch('storage'), 'crypto',
                                                                       'erx_wifi_client', 'erx_wifi', 'erx_net',
                                                                       'erx_wifi_fake_test'], test: true)
    # The synthetic files: a firmware whose first word is a reset vector, as the CR4
    # starts at, a CLM blob, both of patterned bytes within the chip's bounds, which the
    # fake chip reads back and never interprets, and an NVRAM text the chip process parses.
    FIRMWARE_BYTES = 70_000
    RESET_VECTOR = 0x100
    CLM_BYTES = 2676
    NVRAM = "# erXos test: the virt image's synthetic NVRAM\nboardflags=0x1\nmacaddr=b8:27:eb:00:00:01\n"

    module_function

    # The development manifest text source with the WiFi domain's records of board, the
    # Pi 4's manifest text, and room for its domain, root_memory grown by what they add
    # (Manifest::Edit.rooted).
    def manifest(source, board:)
      rows = Manifest::Frontend.records_text(named_records(board))
      Manifest::Edit.rooted(source, MediumBoot.grown(source + rows, domains: 1, configured: 1))
    end

    # The WiFi records of board, the Pi 4's manifest text; one it lacks is refused.
    def named_records(board)
      records = Manifest::Frontend.read(board).records
      RECORDS.map do |kind, name|
        records.fetch(kind, []).find { |record| record.name == name } ||
          raise(Error, "the Pi 4's development manifest has no #{kind} #{name}")
      end
    end

    # The synthetic files written into directory, by the names manifest's domain rows give
    # erx_wifi (PrivFiles), as build_test_image's priv_stand_ins.
    def stand_ins(manifest, directory:)
      FileUtils.mkdir_p(directory)
      PrivFiles.named(Manifest.domain_args(source: manifest)).to_h do |file|
        path = File.join(directory, file.name)
        File.binwrite(path, synthetic(file.kind))
        [file.name, path]
      end
    end

    def synthetic(kind)
      case kind
      when PrivFiles::WIFI_FIRMWARE then [RESET_VECTOR].pack('V') + (4...FIRMWARE_BYTES).map { |n| n % 251 }.pack('C*')
      when PrivFiles::WIFI_CLM then (1..CLM_BYTES).map { |n| n % 241 }.pack('C*')
      when PrivFiles::WIFI_NVRAM then NVRAM
      else raise Error, "the virt WiFi image has no synthetic #{kind.flag} #{kind.key}"
      end
    end
    private_class_method :synthetic

    # The test image of manifest in directory, under the tree root, by production, a ProductionImage, with the
    # synthetic files written beside it; returns the built image and its release medium,
    # whose data volume serves wifi_etc and wifi_state.
    def build(production, root:, manifest:, directory:)
      image = ProductionImage.clear_directory(root: root, path: File.join(directory, 'image'))
      nothing = ProductionImage::Added.new(entries: [].freeze, inputs: [].freeze, imports: {}.freeze)
      built = production.build_test_image(directory: image, added: nothing, domains: [STORAGE_BOOT], manifest_source: manifest,
                                          priv_stand_ins: stand_ins(manifest, directory: File.join(directory, 'priv')))
      { built: built, written: production.release_medium(built) }
    end

    CONF = '/etc/wifi/wpa_supplicant.conf'
    # Where the image and each boot's directory are built.
    DIRECTORY = 'build/wifi-virt'

    # The line typed at root's session's command shell: the configuration of one network,
    # written whole by echo, then `reconfigure` to the WiFi domain's control file and the
    # file read back.
    def conf_line(ssid, *block)
      lines = ['country=US', 'network={', "ssid=\"#{ssid}\"", *block, '}']
      writes = lines.each_with_index.map { |text, index| "echo '#{text}' #{index.zero? ? '>' : '>>'} #{CONF}" }
      "#{[*writes, 'echo reconfigure > /svc/wifi/ctl', "cat #{CONF}"].join('; ')}\r"
    end

    # The air's network (erx_wifi_air_net): its host and the one address it leases.
    AIR_HOST = '192.168.1.1'
    LEASE = '192.168.1.50'
    # The join, the scan before it and DHCP after it, from the shell's `reconfigure`.
    LEASE_SECONDS = 120
    # The UDP echo burst: BURST datagrams of BURST_BYTES to the air host's echo port, three
    # credits' worth of the lend's (wifi_ether_credit), so more frames than the credit are
    # in flight toward the chip. A send the stack answers enobufs, its driver's credit
    # spent, as FreeBSD's does, is tried again each millisecond, SEND_TRIES times at most;
    # a process beside the shell reads the echoes meanwhile, since the socket queues no
    # more than its own credit. The answer is the sends' outcomes and the echoes still
    # missing after a wait of 5 s for the next: {ok,0} when every datagram went and came
    # back, {stalled, N} for the first datagram that could not go, after which none is sent.
    BURST = 3 * ABI::Generated::CODEC.constant('wifi_ether_credit')
    BURST_BYTES = 1000
    SEND_TRIES = 5000
    BURST_LINE = 'Me = self(), {ok, U} = erx_gen_udp:open(0, [binary, {active, false}]), ' \
                 'R = fun R(0) -> 0; R(K) -> case erx_gen_udp:recv(U, 0, 5000) of {ok, _} -> R(K - 1); _ -> K end end, ' \
                 "spawn(fun() -> Me ! {left, R(#{BURST})} end), " \
                 "S = fun S(N, _) when N > #{BURST} -> ok; S(N, 0) -> {stalled, N}; S(N, T) -> " \
                 "case erx_gen_udp:send(U, {#{AIR_HOST.tr('.', ',')}}, 7, <<N:32, 0:#{(BURST_BYTES - 4) * 8}>>) of " \
                 "ok -> S(N + 1, #{SEND_TRIES}); {error, enobufs} -> timer:sleep(1), S(N, T - 1) end end, " \
                 "{S(1, #{SEND_TRIES}), receive {left, L} -> L end}.\r".freeze
    BURST_ANSWER = '{ok,0}'
    BURST_SECONDS = 60
    PING_LINE = "ping -c 3 #{AIR_HOST}\r".freeze
    IFCONFIG_LINE = "ifconfig wlan0\r"

    # The checkpoints of a join to ssid at bssid, after the production ones that end at
    # root's session's shell, where conf is typed: the file read back, the lease,
    # ifconfig's wlan0 with the lease and the join, three pings of the air's host, then, in
    # the Erlang shell, the burst, every datagram of which comes back.
    def join_checkpoints(points, conf:, ssid:, bssid:)
      [*SessionDomain.root_shell(points, conf),
       NetDevice.shell_point('conf-ssid', Regexp.escape("ssid=\"#{ssid}\"")),
       { name: 'lease', pattern: /dhcp: wlan0 bound to #{Regexp.escape(LEASE)}\r*\n\z/n, seconds: LEASE_SECONDS,
         type: IFCONFIG_LINE }.freeze,
       NetDevice.shell_point('ifconfig-wlan0', Regexp.escape('wlan0: flags=1008843<UP,BROADCAST,RUNNING,SIMPLEX,MULTICAST,LOWER_UP> metric 0 mtu 1500')),
       NetDevice.shell_point('ifconfig-inet', Regexp.escape("\tinet #{LEASE} netmask 0xffffff00 broadcast 192.168.1.255")),
       NetDevice.shell_point('ifconfig-ssid', Regexp.escape("\tssid #{ssid} channel 36 bssid #{bssid}")),
       NetDevice.shell_point('ifconfig-status', Regexp.escape("\tstatus: active"), type: PING_LINE),
       *(0..2).map do |seq|
         NetDevice.shell_point("ping-reply-#{seq}", "64 bytes from #{Regexp.escape(AIR_HOST)}: icmp_seq=#{seq} ttl=64 time=#{NetDevice::MS} ms")
       end,
       NetDevice.shell_point('ping-counts', Regexp.escape('3 packets transmitted, 3 packets received, 0.0% packet loss'),
                  type: ProductionImage::Run::ERL_LINE),
       ProductionImage::Run::ERLANG_SHELL.merge(type: BURST_LINE).freeze,
       NetDevice.erl_point('udp-burst', Regexp.escape(BURST_ANSWER), seconds: BURST_SECONDS)].freeze
    end

    # A join of the case: its network's SSID and BSSID in the air's scenario
    # (erx_wifi_fake_test_app), its configuration block, and what root's shell types
    # before the configuration: wpa_admin's secret for a protected network.
    Join = Data.define(:ssid, :bssid, :block, :before)
    PASSPHRASE = 'erxos test passphrase'
    JOINS = { 'open' => Join.new(ssid: 'erxos-open', bssid: '02:00:00:00:00:09', block: ['key_mgmt=NONE'], before: nil),
              'wpa2' => Join.new(ssid: 'erxos-wpa2', bssid: '02:00:00:00:00:0a', block: ['key_mgmt=WPA-PSK'],
                                 before: "echo '#{PASSPHRASE}' | wlankey set erxos-wpa2; ") }.freeze

    # Boots the image from a fresh copy of its release medium on QEMU virt under HVF at one
    # CPU once for each join; raises at the first step the guest misses.
    class Run
      CELLS = JOINS.keys.to_h { |name| ["#{QemuCells::LOCAL_ACCELERATOR}-1cpu-#{name}", name] }.freeze

      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''))
        @root = File.expand_path(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @platform = Platform.development(@root)
        board = Platform.load(root: @root, name: BOARD).manifest_source(@root)
        @manifest = WifiVirt.manifest(@platform.manifest_source(@root), board: board)
        @machine = MediumBoot.machine(@platform, manifests: [@manifest])
      end

      # Returns { cell => 'passed' } for each of cells (CELLS); check_qemu builds the
      # kernel first, so build is false there.
      def call(build: true, jobs: 4, cells: CELLS.keys)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        production = ProductionImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker,
                                         machine: @machine, fiasco: fiasco)
        image = WifiVirt.build(production, root: @root, manifest: @manifest, directory: File.join(@root, DIRECTORY))
        cells.to_h { |cell| [cell, boot(JOINS.fetch(CELLS.fetch(cell)), image.fetch(:built), image.fetch(:written))] }
      end

      private

      def boot(join, built, written)
        directory = OutputDirectory.prepare(root: @root, mode: 0o700,
                                            path: File.join(@root, DIRECTORY, "#{join.ssid}-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}"))
        medium = written.fresh(directory: directory)
        points = ProductionImage::Run.checkpoints(built, root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: 1,
                                                         manifest_source: @manifest, memory_mib: @machine.memory_mib, test_image: true)
        conf = "#{join.before}#{WifiVirt.conf_line(join.ssid, *join.block)}"
        checkpoints = WifiVirt.join_checkpoints(points, conf: conf, ssid: join.ssid, bssid: join.bssid)
        Qemu.new(root: @root, runner: @runner).run(platform: @platform, accel: QemuCells::LOCAL_ACCELERATOR, image: built.single,
                                                   memory_mib: @machine.memory_mib, disks: [QemuPlan::Disk.new(path: medium)],
                                                   checkpoints: checkpoints, directory: File.join(directory, 'boot'))
        'passed'
      ensure
        FileUtils.rm_f(medium) if medium
      end
    end
  end
end
