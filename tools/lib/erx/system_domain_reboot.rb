# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'production_image'

module Erx
  module SystemDomain
    # The reboot boot of the system_domain suite (docs/design-system.md, "Stopping the
    # domains"): a reboot asks every domain outside the manifest's kept set to stop before
    # the freeze, and the coordinator waits at most 4 s for them. It boots the service-kill
    # image, whose configured domains erts, network and peer are outside the kept set and
    # storage is in it. Typed at the system's Erlang shell, HOLD waits until the four are
    # ready and makes peer ignore its stop: a child of peer's kernel_sup that traps exits,
    # never ends and has no shutdown deadline, so peer's init:stop/0 never finishes.
    # REQUEST then asks erx_machine for the reboot. The coordinator logs the request; the
    # domain service logs erts's and network's ends by their own stop, {halt,0}, and
    # storage's not at all; within the 4 s wait the coordinator logs that the stop is not
    # confirmed for peer alone; then the freeze and init's stop reset the machine, which
    # -no-reboot turns into QEMU's exit.
    #
    # The line naming peer is today's outcome, while the domain library's fault thread
    # does not keep the stop's 3 s deadline (docs/track/liberx.dl, the ordered end). Once
    # it does, the library stops peer at that deadline and the coordinator logs the stop
    # as confirmed, with peer counted at the deadline; UNCONFIRMED then becomes that line.
    module Reboot
      # Every variable carries the prefix Rb. RbUp polls the domain service every 100 ms,
      # at most 600 times, until its four configured domains are ready.
      HOLD = 'RbUp=fun RbU(0)->false;RbU(RbK)->RbS=[RbX||#{state:=RbX}<-erx_domain_core:domains(' \
             'maps:get(core,sys:get_state(erx_domain_srv)))],' \
             'case length(RbS)=:=4 andalso lists:all(fun(RbX)->RbX=:=ready end,RbS) of ' \
             'true->true;false->timer:sleep(100),RbU(RbK-1) end end,RbReady=RbUp(600),' \
             'RbHeld=erpc:call(peer@erxos,fun()->supervisor:start_child(kernel_sup,#{id=>rb_hold,' \
             'start=>{erlang,apply,[fun()->{ok,spawn_link(fun()->process_flag(trap_exit,true),' \
             'receive rb_never->ok end end)} end,[]]},shutdown=>infinity}) end,10000),' \
             '{held,RbReady,element(1,RbHeld)}.'
      HELD_ANSWER = '{held,true,ok}'
      HELD_START = /\A#{ProductionImage::Run::SHELL_PROMPT}\{held,/n
      REQUEST = 'erx_machine:request(reset,<<"root">>).'
      # erx_machine's line for the accepted request (erx_machine:decide/3).
      ACCEPTED = 'rebooted by root'
      # erx_machine's lines for the stop of the domains (erx_machine:stopped/2 and
      # stop_line/1) and for a begin the domain service did not answer (began/1).
      STOP_LINE = /(the domains stopped|stop of the domains|the domain service did not answer)[^\r\n]*/n
      UNCONFIRMED = "stop of the domains not confirmed: #{DOMAINS.fetch('peer')}".freeze
      # The domains outside the kept set that stop when asked, by name and id.
      STOPPING = { 'erts' => DOMAINS.fetch('erts'), 'network' => NETWORK_ID }.freeze
      # The longest the stop's line may follow the accepted one, in seconds between the two
      # records' own times: erx_machine's ?STOP_TIMEOUT, 4 s, and the domain service's
      # begin, which answers in well under its 1 s timeout.
      STOP_WAIT = 4.5
      # The shortest: the stop's 3 s deadline, before which the coordinator gives up on no
      # domain still running.
      STOP_FLOOR = 3.0
      # The same bound on the host's clock, from the accepted line's checkpoint to the
      # stop's, with room for the console and the host's reading of it.
      STOP_SECONDS = STOP_WAIT.ceil + 2
      # A log record's head (Transcript::LOG_LINE_END), wherever its line lands: the
      # console writes a record whole even after a shell prompt.
      RECORD_TIME = /([0-9]+\.[0-9]{6}) [a-z]+ domain [0-9]+ principal /n
      # The line the end path writes as it resets the machine (erx_machine_end).
      RESET = 'erx: end reset'

      module_function

      # The production checkpoints to the system's Erlang shell (ProductionImage::Run.system_shell),
      # HOLD's answer, REQUEST typed on it, the accepted request's line and, within
      # STOP_SECONDS of it, the stop's line naming peer alone. points must end at root's
      # session's command shell and type nothing there.
      def checkpoints(points)
        held = /\A#{ProductionImage::Run::SHELL_PROMPT}#{Regexp.escape(HELD_ANSWER)}\r*\n\z/n
        stopped = lambda do |text|
          raise Error, "the stop of the domains gave #{text.inspect}" unless text[STOP_LINE] == UNCONFIRMED
        end
        [*ProductionImage::Run.system_shell(points),
         ProductionImage::Run::ERLANG_SHELL.merge(type: "#{HOLD}\r").freeze,
         { name: 'held', pattern: HELD_START, seconds: 120, type: "#{REQUEST}\r",
           verify: ->(text) { raise Error, "peer's hold gave #{text.inspect}" unless held.match?(text) } }.freeze,
         { name: 'reboot-accepted', pattern: /#{Regexp.escape(ACCEPTED)}/n, seconds: 60 }.freeze,
         { name: 'domains-stopped', pattern: STOP_LINE, seconds: STOP_SECONDS, verify: stopped }.freeze].freeze
      end

      # Holds the boot's serial log to the stop of the domains: between the accepted
      # request's line and the stop's line, the domain service logged each of STOPPING
      # ending by its own stop and neither peer's end nor storage's, which is kept; the
      # stop's line came between STOP_FLOOR and STOP_WAIT after the accepted one, by the
      # records' own times; and the machine then ended with a reset. Raises on the first
      # disagreement.
      def judge(serial)
        gap = record_time(serial, UNCONFIRMED) - record_time(serial, ACCEPTED)
        before, _, after = serial.partition(ACCEPTED).last.partition(UNCONFIRMED)
        ended = ->(name, id) { before.include?("configured domain #{name} (domain #{id}) ended") }
        STOPPING.each do |name, id|
          raise Error, "#{name} did not end by its stop before the stop's line" unless
            before.include?("configured domain #{name} (domain #{id}) ended, {halt,0}")
        end
        raise Error, 'peer, which ignores its stop, was logged as ended' if ended.call('peer', DOMAINS.fetch('peer'))
        raise Error, 'storage, which is kept, was logged as ended' if ended.call('storage', STORAGE_ID)
        raise Error, "the stop's line came #{gap.round(3)} s after the request" unless gap.between?(STOP_FLOOR, STOP_WAIT)
        raise Error, 'the machine did not end with a reset after the stop' unless after.include?(RESET)
      end

      # The time of the log record whose line holds text, or an error.
      def record_time(serial, text)
        time = serial.each_line.find { |line| line.include?(text) }&.slice(RECORD_TIME, 1)
        raise Error, "the serial log has no record with #{text.inspect}" unless time

        Float(time)
      end
    end
  end
end
