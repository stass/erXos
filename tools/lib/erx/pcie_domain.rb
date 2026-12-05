# frozen_string_literal: true

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause

require_relative 'error'
require_relative 'fiasco'
require_relative 'manifest_edit'
require_relative 'medium_boot'
require_relative 'net_device'
require_relative 'output_directory'
require_relative 'production_image'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'qmp'
require_relative 'runner'

module Erx
  # The PCIe domain's suite manifest on QEMU virt (docs/design-pcie.md, "Where the rows
  # live"): the development manifest, which holds the PCIe domain's rows, without its web
  # domain, which gives back the grant the test holder needs, its USB domain, whose xhci
  # unit the test holder holds instead, and its media domain, whose one drive, disk0 on that
  # unit, leaves with the USB domain, so it would boot serving no drive
  # (Manifest::Edit.without_domain); its block and network units are PCI functions
  # (manifest_source).
  #
  # The `pcie` QEMU suite (docs/design-pcie.md, "The `pcie` QEMU suite";
  # docs/design-virtio-pci.md, "The QEMU suites") boots that manifest from its medium on
  # MediumBoot's machine with a test holder added (manifest): MediumBoot's
  # configured ERTS domain erts, staying up as a node, holding the platform's xhci unit,
  # qemu-xhci at the slot of the ECAM bridge's bus 0 that unit names, which QEMU attaches (QemuPlan::Pcie),
  # and a pci facet. From the system's Erlang shell, as a person would type it, one line
  # (line) waits for the holder to be ready, prints the holder's usb device records, has the
  # holder open its function through its pci facet, prints the library's PCIe catalogue
  # with that open's answer, the network domain's lease and a file of the data volume
  # written and read back, and then measures the PCIe domain's memory at rest. The
  # harness reads QEMU's own view of the bus through QMP (Qmp#pci_functions) and checks
  # each case as a cell of its own (cells):
  #
  # * walk: the catalogue's functions, each's place, identity, state and placed memory BARs,
  #   equal QMP's functions with their memory regions as QEMU maps them once the holder's
  #   open has turned memory space on (check_walk). A placement off by a page writes a BAR
  #   the function rounds down to its size, so QMP's region differs, or the enumerator sees
  #   the write not take and the open fails; a walk that never reports leaves the catalogue
  #   unanswered; either fails the cell.
  # * hold: the holder, which the domain service starts only after it has answered the
  #   PCIe domain's report (docs/design-pcie.md, "The hold at boot"), finds exactly one usb
  #   function record, whose BAR 0's hardware size is that BAR's size in QMP (check_hold). With
  #   the hold removed the holder starts before the report, its give finds no layout, and
  #   it has no record.
  # * net: the network domain's DHCP interface, on virtio-net-pci, holds slirp's lease with
  #   its link up (check_net).
  # * block: the file written on the data volume, which the storage domain mounts from the
  #   medium on virtio-blk-pci, reads back (check_block).
  # * msi: in the storage and network domains, the block and network drivers' records, as
  #   erx_device_record:find/2 reads them for the drivers, route each function by MSI-X, its
  #   message the platform's MSI frame's doorbell with one of the frame's interrupt ids as data
  #   (docs/design-virtio-pci.md, "Interrupts"), and the block and net cases passed
  #   (check_msi). Neither driver drains its queues but on a delivery, so the mount's reads
  #   and the lease's frames are deliveries of that message; a route of intx or none,
  #   a message elsewhere, or a device that raises nothing fails the cell. The console is not
  #   attached (manifest_source).
  #
  # Neither the net nor the block case passes unless its function's queues and MSI-X deliveries work.
  #
  # Last, the PCIe domain is stopped (the suite's row has no restart) and the root's pool
  # pages in use with it up and once it has ended give its memory at rest, as MediumBoot's
  # Footprint measures a domain, which the run's notes report (memory_note).
  module PcieDomain
    # The domains the suite leaves out: the web domain, whose grant the test holder takes,
    # the USB domain, whose xhci unit the test holder holds instead, and the media domain,
    # whose one drive leaves with the USB domain, so it would boot serving no drive.
    LEFT_OUT = %w[web usb media].freeze
    PCIE = 'pcie'

    # The test holder: MediumBoot's configured row, staying up as a node (MediumBoot::UP_ARGS),
    # with no restart, on a share of 100 mcpu of its own (HOLDER_SHARE); the platform's xhci
    # unit, held by it; and its pci facet, whose figures are docs/design-pcie.md's ("The
    # rows and the facets' limits"): every operation, the widest request rounded up to
    # 1,024 bytes, one call in flight for its one function, and the share and heap of a
    # small message facet. The configured domains' grants together may come to at most
    # the system share's reserve, 2,325 mcpu (MediumBoot::EIGHTH_SHARE): storage and
    # network take 900 each, display 100 and the PCIe domain 50, which leaves 375 without
    # the web domain's 150, room for this 100.
    HOLDER = 'erts'
    HOLDER_NODE = "#{HOLDER}@erxos".freeze
    HOLDER_SHARE = MediumBoot::EIGHTH_SHARE.sub("share eighth\n", "share holder\n").sub('quota_ns 1250000', 'quota_ns 1000000')
                                           .sub('capacity_mcpu 125', 'capacity_mcpu 100').freeze
    HOLDER_ROW = (HOLDER_SHARE + MediumBoot::DOMAIN_ROW.delete_prefix(MediumBoot::EIGHTH_SHARE))
                 .sub('grant @share.eighth', 'grant @share.holder')
                 .sub(/^  args ".*"\n\z/, "  args \"#{MediumBoot::UP_ARGS.join(' ')}\"\n").freeze
    HOLDER_UNIT = "unit xhci\n  placement \"xhci\"\n  holder @domain.#{HOLDER}\n".freeze
    HOLDER_FACET = "facet pci\n  grantee @domain.#{HOLDER}\n  service @service.pci\n  operations open,master,reset\n" \
                   "  max_request 1024\n  in_flight 1\n  reductions 100000\n  period_ns 1000000000\n  max_heap_size 8192\n"
    # The function QEMU attaches, qemu-xhci, as the platform's xhci unit (HOLDER_UNIT) names
    # it: its slot on the ECAM bridge's bus 0, and its identity, which the unit's compatible
    # spells pciVVVV,DDDD (docs/design-pcie.md, "The catalogue and gives").
    Xhci = Data.define(:slot, :vendor, :device)
    XHCI_IDENTITY = /\Apci([0-9a-f]{4}),([0-9a-f]{4})\z/
    def self.xhci(platform)
      units = platform.record.fetch('units').select { |unit| unit.fetch('key') == 'xhci' }
      devices = units.flat_map { |unit| unit.fetch('devices') }
      identity = devices.size == 1 ? XHCI_IDENTITY.match(devices.first.fetch('compatible')) : nil
      unless identity && devices.first.values_at('bus', 'function') == [0, 0]
        raise Error, "the platform's xhci unit is not one function 0 of bus 0 with a pci identity"
      end

      Xhci.new(slot: Integer(devices.first.fetch('device')), vendor: identity[1].hex, device: identity[2].hex)
    end

    # The manifest's text for platform, a Platform of QEMU virt, from root's sources: without
    # LEFT_OUT, and with the block and network units each moved to its PCI unit
    # (PCI_UNITS), so the image gives the two devices as PCI functions and names no
    # virtio-mmio row for them (docs/design-virtio-pci.md, "The QEMU suites"). The harness
    # attaches each device where this manifest places it (QemuPlan.argv). The console is
    # left out: a line grant names its device by node path, which a PCI function has none
    # of, and the manifest check refuses a serial device no line grant names
    # (docs/todo-drivers.md, the pcie suite's unbuilt cases). The units move first, while
    # the usb domain's pci facet is there for each new holder's to be made like it
    # (Manifest::Edit.moved_unit).
    def self.manifest_source(root, platform:)
      units = platform.record.fetch('units')
      moved = PCI_UNITS.reduce(platform.manifest_source(root)) do |source, (unit, to)|
        Manifest::Edit.moved_unit(source, unit, to: to, units: units)
      end
      LEFT_OUT.reduce(moved) { |source, domain| Manifest::Edit.without_domain(source, domain, units: units) }
    end

    # The manifest's units of the block and network devices, each with the
    # platform record's unit of the same device as a PCI function, which manifest_source
    # moves it to (docs/design-virtio-pci.md, "Records and interfaces").
    PCI_UNITS = { 'block' => 'block-pci', 'net' => 'net-pci' }.freeze

    # The suite's manifest, from manifest_source's text: MediumBoot's medium manifest with
    # room for the holder alone (MediumBoot.manifest), the PCIe row without restarts, so
    # its stop at the end leaves it ended, and the holder's unit and facet.
    def self.manifest(source, row: HOLDER_ROW)
      held = MediumBoot.manifest(source, row: row, domains: 1)
      Manifest::Edit.set(held, { ["domain #{PCIE}", 'restarts'] => 0 }) + HOLDER_UNIT + HOLDER_FACET
    end

    # The wait for a domain at the Erlang shell, two expressions, the usb and Bluetooth
    # suites' too (UsbBoot, BtDomain).
    WAIT = [
      # PcFind(Node): the ready domains of Node in the domain service's state, or none while
      # the service is too busy to answer, so the waits poll on.
      'PcFind=fun(PcN)->try [PcD||#{node:=PcM,state:=ready}=PcD<-erx_domain_core:domains(' \
      'maps:get(core,sys:get_state(erx_domain_srv))),PcM=:=PcN] catch _:_->[] end end',
      # PcWait(Node, K): polls every 100 ms at most K times until Node has one ready domain.
      'PcWait=fun PcW(_,0)->timeout;PcW(PcN,PcK)->case PcFind(PcN) of [PcD]->PcD;_->timer:sleep(100),PcW(PcN,PcK-1) end end'
    ].freeze

    # The line typed at the Erlang shell for xhci, an Xhci, one expression per element. Every
    # variable starts with Pc, which nothing else the shell runs binds.
    def self.line(xhci) = [
      *WAIT,
      "PcHolder=PcWait(#{HOLDER_NODE},1200)",
      # PcAsk(Fun): Fun run at the holder's node, or the class and reason of its failure.
      "PcAsk=fun(PcF)->try erpc:call(#{HOLDER_NODE},PcF,10000) catch PcC:PcR->{PcC,PcR} end end",
      # The hold case: the holder's usb function records (docs/design-pcie.md, "The catalogue
      # and gives") as erx_device_record:find/2 reads them, for each peripheral a usb function
      # record names, each its role, peripheral and BAR 0's window size, that BAR's
      # hardware size; a refusal is printed as it is, so check_hold names it.
      'io:format("~0kp~n",[{pcie_hold,PcAsk(fun()->lists:append([case erx_device_record:find(usb,PcPe) of ' \
      '{ok,PcSs}->[{"usb",atom_to_list(PcPe),PcSz}||#{windows:=#{0:={object,_,_,PcSz}}}<-PcSs];PcE->[PcE] end||' \
      'PcPe<-lists:usort([list_to_atom(PcP)||["function","usb",PcP|_]<-erx_device_record:records()])]) end)}])',
      # The catalogue's records, and whether each bridge's report was answered.
      'PcCats=case erx_domain_lib:pci_bridges() of {ok,PcCs}->PcCs;PcCe->[PcCe] end',
      'PcRecs=[PcRec||#{layouts:=PcLs}<-PcCats,#{record:=PcRec}<-PcLs]',
      # The holder's open of each qemu-xhci function through its pci facet.
      'PcOpen=PcAsk(fun()->[gen_server:call(erx:cap(pci),{open,{PcOb,PcObu,PcOd,PcOf}},5000)||' \
      "\#{bridge:=PcOb,bus:=PcObu,device:=PcOd,function:=PcOf,vendor:=#{xhci.vendor},device_id:=#{xhci.device}}<-PcRecs] end)",
      # The walk case: each function's place, identity, state and placed memory BARs, each
      # BAR its index, address and size, in place order.
      'io:format("~0kp~n",[{pcie_walk,[is_integer(PcA)||#{answered:=PcA}<-PcCats],PcOpen,' \
      'lists:sort([{PcBu,PcDe,PcFu,PcVe,PcDi,PcSt,[{PcI,PcAd,1 bsl PcLg}||' \
      '{PcI,#{kind:=memory,flags:=PcFl,size_log2:=PcLg,address:=PcAd}}<-lists:zip(lists:seq(0,length(PcBa)-1),PcBa),' \
      'lists:member(placed,PcFl)]}||' \
      '#{bus:=PcBu,device:=PcDe,function:=PcFu,vendor:=PcVe,device_id:=PcDi,state:=PcSt,bars:=PcBa}<-PcRecs])}])',
      # The network case: the network domain's first DHCP interface with an IPv4 address,
      # its link and that address, polled every 100 ms until NET_POLL_SECONDS have passed.
      # The answer is reduced in the network domain: the system domain decodes no atom it
      # lacks, so an answer naming an interface (vtnet0) would come back as a foreign reason.
      "PcNetEnd=erlang:monotonic_time(millisecond)+#{NET_POLL_SECONDS * 1000}",
      'PcNetAsk=fun()->case erx_net:interfaces() of ' \
      '{ok,PcIs}->[{PcLk,PcAd4}||#{link:=PcLk,config:=dhcp,addrs:=PcAs}<-PcIs,#{addr:={_,_,_,_}=PcAd4}<-PcAs];' \
      '_->[] end end',
      'PcNet=fun PcNt()->case erlang:monotonic_time(millisecond)>PcNetEnd of true->timeout;false->' \
      'case catch erpc:call(network@erxos,PcNetAsk,1000) of ' \
      '[PcGot|_]->PcGot;_->timer:sleep(100),PcNt() end end end',
      'io:format("~0kp~n",[{pcie_net,PcNet()}])',
      # The block case: a file of the data volume, which the storage domain mounts from the
      # boot medium, written and read back.
      "io:format(\"~0kp~n\",[{pcie_block,file:write_file(\"#{BLOCK_FILE}\",<<\"#{BLOCK_BYTES}\">>),file:read_file(\"#{BLOCK_FILE}\")}])",
      # The msi case: PcMsi(Node,Role,Peripheral), each spec erx_device_record:find/2 reads at Node
      # for the driver's role and peripheral, as its MSI-X message's address and data, no_msix for a
      # spec of another route, or the reader's refusal or the call's failure as it came; printed
      # for the block driver in the storage domain and the network driver in the network domain.
      'PcMsi=fun(PcNd,PcRl,PcPe)->try erpc:call(PcNd,fun()->case erx_device_record:find(PcRl,PcPe) of ' \
      '{ok,PcSs}->[case PcS of #{msix:=#{address:=PcAd,data:=PcDa}}->{PcAd,PcDa};_->no_msix end||PcS<-PcSs];' \
      'PcRe->PcRe end end,10000) catch PcMc:PcMr->{PcMc,PcMr} end end',
      'io:format("~0kp~n",[{pcie_msi,PcMsi(storage@erxos,block,virtio_pci_blk),PcMsi(network@erxos,net,virtio_pci_net)}])',
      # The PCIe domain's memory at rest: the root's pool pages in use with it up, its stop,
      # the wait for its death, which the service records once the library has returned its
      # pages, and the pages in use then.
      "PcUsed=#{MediumBoot::Footprint.pool_used('PcU')}",
      'PcGone=fun PcG(_,0)->timeout;PcG(PcId,PcK)->case [PcX||#{id:=PcX}<-erx_domain_core:deaths(1,' \
      'maps:get(core,sys:get_state(erx_domain_srv))),PcX=:=PcId] of []->timer:sleep(100),PcG(PcId,PcK-1);_->ended end end',
      "io:format(\"~0kp~n\",[{pcie_memory,case PcFind(#{PCIE}@erxos) of [\#{id:=PcMid,pid:=PcMpid}]->PcUp=PcUsed()," \
      'exit(PcMpid,shutdown),{PcGone(PcMid,600),PcUp,PcUsed()};PcMo->{absent,PcMo} end}])'
    ].join(',').concat(".\r").freeze

    # The shell's prompt, which may precede an answer, and each answer's line.
    PROMPT = '(?:(?:\([a-z0-9_]+@[a-z0-9_.-]+\))?[0-9]+> )?'
    def self.answer(tag) = /\A#{PROMPT}\{#{tag},/n

    # How long the line may take to print the hold's answer: the holder's wait (1,200 polls
    # of 100 ms) and the boot of its domain.
    HOLD_SECONDS = 240
    WALK_SECONDS = 60
    NET_SECONDS = 90
    # The network case's poll ends this long after it starts, so that its last try, an
    # erpc call of at most 1 s and a sleep of 100 ms, prints its answer within NET_SECONDS.
    NET_POLL_SECONDS = NET_SECONDS - 15
    BLOCK_SECONDS = 60
    MSI_SECONDS = 30
    MEMORY_SECONDS = 120

    # The file the block case writes and reads back on the data volume, and its bytes.
    BLOCK_FILE = '/data/pcie_check'
    BLOCK_BYTES = 'virtio-pci'

    # The cells of each boot: its own, which passes once every answer came, and each case's.
    WALK_CELL = '-walk'
    HOLD_CELL = '-hold'
    NET_CELL = '-net'
    BLOCK_CELL = '-block'
    MSI_CELL = '-msi'
    SIDE_CELLS = [WALK_CELL, HOLD_CELL, NET_CELL, BLOCK_CELL, MSI_CELL].freeze
    def self.cells(boots) = boots.flat_map { |cell| [cell, *SIDE_CELLS.map { |side| "#{cell}#{side}" }] }

    module_function

    # The walk's answer line as it must read, from QMP's functions: the catalogue answered
    # for its one bridge, the open answered ok, and each function in place order with state
    # ready and each memory BAR as its index, address and size. A region QEMU maps nowhere
    # is written with address -1, which no placed BAR has. QMP's functions hold no
    # expansion ROM (Qmp::PciFunction), which the walk never sizes (docs/design-pcie.md,
    # "Sizing").
    def walk_answer(functions)
      layouts = functions.sort_by { |function| [function.bus, function.slot, function.function] }.map do |function|
        bars = function.regions.select { |region| region.type == :memory }.sort_by(&:bar)
                       .map { |region| "{#{region.bar},#{region.address || -1},#{region.size}}" }
        "{#{function.bus},#{function.slot},#{function.function},#{function.vendor},#{function.device},ready,[#{bars.join(',')}]}"
      end
      "{pcie_walk,[true],[ok],[#{layouts.join(',')}]}"
    end

    # The walk case: the answer line, its prompt removed, equals walk_answer of QMP's
    # functions, or Error naming both.
    def check_walk(text, functions:)
      line = text.b.sub(/\A#{PROMPT}/n, '').strip
      wanted = walk_answer(functions)
      raise Error, "the walk answered #{line.inspect}, QMP's functions give #{wanted.inspect}" unless line == wanted
    end

    # The hold case: the holder's records are one usb function record whose BAR 0's hardware
    # size is the size of BAR 0 of the one qemu-xhci function QMP lists, or Error naming them.
    HOLD_LINE = /\A\{pcie_hold,\[\{"usb","[a-z0-9_]*",([0-9]+)\}\]\}\z/n
    def check_hold(text, functions:, xhci:)
      line = text.b.sub(/\A#{PROMPT}/n, '').strip
      found = functions.select { |function| function.vendor == xhci.vendor && function.device == xhci.device }
      bar = found.size == 1 ? found.first.regions.find { |region| region.bar.zero? } : nil
      raise Error, "QMP lists #{found.size} qemu-xhci functions with BAR 0 #{bar.inspect}" unless bar

      size = HOLD_LINE.match(line)&.[](1)
      raise Error, "the holder's records are #{line.inspect}, not one usb record of #{bar.size} bytes" unless size && Integer(size, 10) == bar.size
    end

    # The network case: the network domain's interface over virtio-net-pci took slirp's
    # lease, QemuPlan's guest address, with its link up, so frames went both ways through
    # the function's queues and its MSI-X deliveries; or Error naming the answer.
    NET_LINE = /\A\{pcie_net,\{up,\{#{NetDevice::GUEST_IP.join(',')}\}\}\}\z/n
    def check_net(text)
      line = text.b.sub(/\A#{PROMPT}/n, '').strip
      raise Error, "the network domain answered #{line.inspect}, not slirp's lease with its link up" unless NET_LINE.match?(line)
    end

    # The block case: the file written on the data volume over virtio-blk-pci reads back
    # as written; or Error naming the answer.
    def check_block(text)
      line = text.b.sub(/\A#{PROMPT}/n, '').strip
      wanted = "{pcie_block,ok,{ok,<<\"#{BLOCK_BYTES}\">>}}"
      raise Error, "the data volume answered #{line.inspect}, not #{wanted.inspect}" unless line == wanted
    end

    # The msi case: the block driver's one record in the storage domain and the network
    # driver's in the network domain each carry an MSI-X route, whose message is QEMU virt's
    # frame's doorbell, its MSI_SETSPI_NS at the frame's base plus MSI_DOORBELL
    # (docs/design-pcie.md, "The MSI frame on Fiasco"; liberx/backend/fiasco/irq.c,
    # IRQ_MSI_DOORBELL), with one of the frame's interrupt ids as data, each a line of its
    # own; and the block and net cases passed (passed, by a case's suffix), since their
    # drivers drain only on a delivery. frame is the platform record's msi_frame; Error names
    # what disagrees.
    MSI_LINE = /\A\{pcie_msi,\[\{([0-9]+),([0-9]+)\}\],\[\{([0-9]+),([0-9]+)\}\]\}\z/n
    MSI_DOORBELL = 0x40
    def check_msi(text, frame:, passed:)
      line = text.b.sub(/\A#{PROMPT}/n, '').strip
      match = MSI_LINE.match(line)
      raise Error, "the drivers' records are #{line.inspect}, not one MSI-X route each for block and network" unless match

      doorbell = frame.fetch('base') + MSI_DOORBELL
      ids = frame.fetch('first')...(frame.fetch('first') + frame.fetch('count'))
      messages = match.captures.map { |word| Integer(word, 10) }.each_slice(2).to_a
      unless messages.all? { |address, data| address == doorbell && ids.cover?(data) } && messages.map(&:last).uniq.size == 2
        raise Error, "the drivers' messages #{messages.inspect} are not two lines of the frame #{frame.inspect}"
      end
      failed = [BLOCK_CELL, NET_CELL].reject { |suffix| passed.call(suffix) }
      raise Error, "routed by MSI-X, but the #{failed.map { |suffix| suffix.delete_prefix('-') }.join(' and ')} case failed" unless failed.empty?
    end

    # The memory line's figure as a note: the PCIe domain's pool pages at rest, or what came.
    MEMORY_LINE = /\A\{pcie_memory,\{ended,([0-9]+),([0-9]+)\}\}\z/n
    def memory_note(text)
      line = text.b.sub(/\A#{PROMPT}/n, '').strip
      match = MEMORY_LINE.match(line)
      return "the PCIe domain's memory was not measured: #{line.inspect}" unless match

      pages = Integer(match[1], 10) - Integer(match[2], 10)
      format("the PCIe domain's memory at rest: %<pages>d pool pages, %<mib>.1f MiB", pages: pages, mib: pages * 4096.0 / (1 << 20))
    end

    # The production checkpoints to the command shell, then the Erlang shell, xhci's line and
    # its three answers: the hold's, checked as the hold cell through side, the walk's,
    # checked as the walk cell, and the memory's, a note. Each case's check reads QMP's
    # functions through functions, a callable. points must end at the command shell.
    def checkpoints(points, xhci:, functions:, side:, passed:, frame:, note:)
      raise Error, 'the production checkpoints do not end at the shell' unless points.last.fetch(:name) == 'release-shell'

      [*points[0...-1], points.last.merge(type: ProductionImage::Run::ERL_LINE).freeze,
       ProductionImage::Run::ERLANG_SHELL.merge(type: PcieDomain.line(xhci)).freeze,
       { name: 'pcie-hold', pattern: answer('pcie_hold'), seconds: HOLD_SECONDS,
         verify: ->(text) { side.call(HOLD_CELL) { check_hold(text, functions: functions.call, xhci: xhci) } } }.freeze,
       { name: 'pcie-walk', pattern: answer('pcie_walk'), seconds: WALK_SECONDS,
         verify: ->(text) { side.call(WALK_CELL) { check_walk(text, functions: functions.call) } } }.freeze,
       { name: 'pcie-net', pattern: answer('pcie_net'), seconds: NET_SECONDS,
         verify: ->(text) { side.call(NET_CELL) { check_net(text) } } }.freeze,
       { name: 'pcie-block', pattern: answer('pcie_block'), seconds: BLOCK_SECONDS,
         verify: ->(text) { side.call(BLOCK_CELL) { check_block(text) } } }.freeze,
       { name: 'pcie-msi', pattern: answer('pcie_msi'), seconds: MSI_SECONDS,
         verify: ->(text) { side.call(MSI_CELL) { check_msi(text, frame: frame, passed: passed) } } }.freeze,
       { name: 'pcie-memory', pattern: answer('pcie_memory'), seconds: MEMORY_SECONDS,
         verify: ->(text) { note.call(memory_note(text)) } }.freeze].freeze
    end

    # Boots the image under HVF at each CPU count, where placement puts each cell. Returns
    # { "<accel>-<n>cpu" => 'passed', and each case's "<accel>-<n>cpu<side>" => 'passed' or
    # 'failed', its reason in notes }; a boot that does not reach every answer raises.
    class Run
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), qemu: 'qemu-system-aarch64',
                     platform: Platform.development(root))
        @root = File.expand_path(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @qemu = qemu
        @machine = MediumBoot.machine(platform)
        @xhci = PcieDomain.xhci(platform)
        @frame = platform.record.fetch('msi_frame')
        @manifest = PcieDomain.manifest(PcieDomain.manifest_source(@root, platform: platform))
        @notes = []
      end

      # Why each failed case failed, and the memory measured.
      def notes = @notes.dup.freeze

      # Packs the image once, then boots it at each CPU count.
      def call(cpus:, jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        directory = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/pcie/image'))
        built, written = ProductionImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, machine: @machine,
                                             fiasco: fiasco)
                                        .build_medium(directory: directory, machine: @machine, manifest_source: @manifest)
        booted = placement.each(accels: [QemuCells::LOCAL_ACCELERATOR], cpus: cpus) do |accel, count, remote|
          ["#{accel}-#{count}cpu", boot(accel, count, remote, built, written)]
        end
        booted.flat_map { |cell, sides| [[cell, 'passed'], *sides.map { |side, status| ["#{cell}#{side}", status] }] }.to_h
      end

      private

      # One boot from a fresh copy of the medium (MediumBoot.slot) to the command shell,
      # then the line's answers; returns each case's status, by its suffix. The medium is
      # the block function, the network function is on restricted slirp with no host
      # forward (QemuPlan::UserNet), since no case connects to the guest; the manifest
      # places both on their PCI units, and the plan reads it (QemuPlan.argv). The run's
      # directory is made afresh and owner-only, so the QMP socket QEMU creates in it is the
      # harness's alone.
      def boot(accel, count, remote, built, written)
        cell = "#{accel}-#{count}cpu"
        path = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/pcie', cell))
        boot = OutputDirectory.prepare(root: @root, path: path, mode: 0o700)
        slot = MediumBoot.slot(written, built: built, runner: @runner, qemu: @qemu, machine: @machine, cpus: count, directory: boot,
                                        manifest: @manifest)
        pcie = QemuPlan::Pcie.new(qmp_socket: File.join(boot, 'qmp.sock'), functions: { @xhci.slot => 'qemu-xhci' })
        sides = SIDE_CELLS.to_h { |side| [side, 'failed'] }
        side = lambda do |suffix, &check|
          check.call
          sides[suffix] = 'passed'
        rescue Error => e
          @notes << "#{cell}#{suffix}: #{e.message}"
        end
        functions = lambda do
          client = Qmp.connect(pcie.qmp_socket)
          client.pci_functions
        ensure
          client&.close
        end
        points = ProductionImage::Run.checkpoints(built, root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: count,
                                                         manifest_source: @manifest, memory_mib: @machine.memory_mib)
        Qemu.new(root: @root, runner: @runner, program: @qemu)
            .run(platform: @machine.platform, accel: accel, cpus: count, remote: remote, image: slot.image, dtb: slot.tree,
                 disks: slot.disks, memory_mib: @machine.memory_mib, directory: File.join(boot, 'boot'), pcie: pcie,
                 manifest: slot.manifest, nic: QemuPlan::UserNet.new(restricted: true),
                 checkpoints: PcieDomain.checkpoints(points, xhci: @xhci, functions: functions, side: side,
                                                     passed: ->(suffix) { sides[suffix] == 'passed' }, frame: @frame,
                                                     note: ->(text) { @notes << "#{cell}: #{text}" }))
        sides
      end
    end
  end
end
