# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require_relative 'app_boot'
require_relative 'session_domain'

module Erx
  # The kiosk suite's cells of fixture apps (qemu_suites/kiosk.rb): each packs its
  # fixture packages over an SDK the tree exports, sealed by the published package key
  # as ImageApps.packed seals the kiosk, and boots them on the production image as every
  # kiosk cell boots (AppBoot), at one CPU under HVF. Where the dashboard's cells
  # (tools/lib/erx/kiosk.rb) check what the kiosk shows, these check what a package's
  # declaration gives its session.
  #
  # The runtime cell (docs/design-packaging.md, "An app's runtime" and Verification) boots
  # two fixture packages of one Erlang application (test/fixtures/app_runtime), both
  # installed and not enabled: flavoremu, whose declaration leaves `runtime` out, and
  # flavorjit, which declares `runtime jit`, on a test image whose domain release adds RUNTIME_PROBE
  # (test/guest/programs/jitmem.c). The packer refuses `runtime` beside `program`, so each
  # session starts the probe itself with erx_prog_handler:start/1; the probe asks for a
  # JIT object, which the kernel refuses ERX_ERIGHTS because no program's space is a JIT
  # space, even under the jit session's (docs/design-programs.md, P10). Each session logs
  # the name of the package it mounted, `erlang:system_info(emu_flavor)` and the probe's
  # end, and each package's line must name its RuntimeApp's flavor and the refusal.
  # Root's Erlang shell starts the two in turn through the start tree's ctl
  # (RUNTIME_EXPRESSION), flavorjit first and flavoremu after its line, and reads what
  # each start took from the machine's free memory: the jit session must take less than
  # JIT_EXTRA_BOUND more than the emu session (check_runtime_cost).
  # Seeded, by hand in the tree, each a rebuilt image that must fail the cell
  # (Run#call with only: [RUNTIME] boots it alone): erx_dom_plan_app_session not putting the jit image
  # into the specification, after which flavorjit logs emu; and the program driver
  # creating the program's image space with ERX_SPACE_JIT
  # (otp/erts/emulator/sys/erxos/erx_program_drv.c, ERX_PROGRAM_IMAGE_CREATE), after
  # which the probe under flavorjit is given its JIT object and ends {exited,1}.
  #
  # The svc cell (docs/design-app-trees.md, Verification, "A package's declaration
  # reaches its session") boots two fixture packages of one Erlang application
  # (test/fixtures/app_svc), both enabled: svcecho, whose declaration says `serves svc`,
  # and svcnone, whose declaration does not. svcecho's session sets its tree's status and
  # takes its ctl (erx_svc); svcnone's runs no tree, and its first call says so. Each
  # logs one line, and once both have, root's session, which holds `start` and so
  # commands every app, types SVC_COMMANDS: it reads /svc/svcecho/status, writes a
  # command to its ctl, which the app answers and records, reads the status again and
  # lists /svc, which names svcecho and not svcnone. Seeded, by hand in the tree, a
  # rebuilt image that must fail the cell (Run#call with only: [SVC] boots it alone): the domain service's
  # tree/3 answering none for a row's session, after which no session provides a tree
  # and /svc/svcecho does not resolve.
  #
  # The band cell (docs/design-fiasco.md, "Verification", app session band), one at each
  # of BAND_CPUS, boots one fixture package (test/fixtures/app_band), spinner, installed and
  # not enabled, on the development medium. An app's session takes the app template, the
  # `limits session` record whose band is `interactive`, as root's session does, and its
  # plan (erx_dom_plan_app_session) puts it in the app band below. At root's Erlang
  # shell BAND_EXPRESSION counts the work one loop does in each of BAND_WINDOWS windows of
  # BAND_WINDOW_MS and keeps the most, alone; then starts one session of spinner through
  # the start tree's ctl, as `service spinner onestart` does, which binds a looping process
  # to every normal scheduler it has, waits for its line in the kernel log, and counts
  # again beside it. Both sessions' grants make the session share's run of one seat, so
  # every scheduler of both runs on CPU 0, and the work beside the app must be at least nine tenths
  # of the work alone (AppCells.check_band). Seeded, by hand in the tree, a rebuilt image that
  # must fail the cells (Run#call with only: [BAND] boots them alone): erx_dom_plan_app_session keeping the
  # template's band, after which each of the app's schedulers takes its quantum in turn
  # with root's, and the work falls to about half.
  #
  # The data cell (docs/design-packaging.md, PK4 and Verification, the two apps) boots two
  # fixture packages of one Erlang application (test/fixtures/app_data), both enabled and
  # each declaring `needs data`, which the development machine's apps row offers:
  # dataone and datatwo. Each session writes a file named after its package, holding that
  # name, at the root of /data, which the storage service roots at apps/NAME/SIGNER/,
  # sleeps so that the other's write has landed too, and logs what listing /data answered
  # (DATA_LINE), which must be its own file alone. Root's session, whose /data is the
  # volume's root, then types DATA_COMMANDS, which reads each file where its app's
  # directory lies, apps/NAME/image/ for a package of the image. Seeded, by hand in the tree, a
  # rebuilt image that must fail the cell (Run#call with only: [DATA] boots it alone): erx_storage_data's
  # apps rule rooted at the volume's root, after which each session lists the volume's
  # root, both files among it.
  module AppCells
    RUNTIME = '-runtime'
    # The runtime cell's fixture, one Erlang application, erx_flavor, under two
    # declarations; where each package holds its own name; and the JIT probe its test
    # image's domain release adds.
    RUNTIME_FIXTURE = 'test/fixtures/app_runtime'
    RUNTIME_PACKAGE = 'share/package'
    RUNTIME_PROBE = 'jitmem'
    RUNTIME_PROBE_SOURCE = 'test/guest/programs/jitmem.c'
    # A fixture package of the runtime cell: its name, its declaration in RUNTIME_FIXTURE
    # and the emu_flavor its session must run.
    RuntimeApp = Data.define(:name, :declaration, :flavor)
    RUNTIME_APPS = [RuntimeApp.new(name: 'flavoremu', declaration: 'emu.txt', flavor: 'emu'),
                    RuntimeApp.new(name: 'flavorjit', declaration: 'jit.txt', flavor: 'jit')].freeze
    # A session's line (erx_flavor): its package's name, its emu_flavor and the probe's end,
    # which is RUNTIME_REFUSED when the kernel refused the probe its JIT object.
    FLAVOR = /erx_flavor: ([^ \r\n]+) ([^ \r\n]+) ([^\r\n]+)\r?\n/n
    RUNTIME_REFUSED = '{exited,0}'
    # How long the harness waits for both sessions' lines: the svc and data cells' from
    # the command shell on; the runtime cell's are in once its answer is.
    RUNTIME_SECONDS = 120
    # The most, in bytes, the flavorjit session may take from the machine's free memory
    # beyond what the flavoremu session takes. BeamAsm holds the loaded code in its code
    # space, which starts with blocks of 2 and 4 MiB, where the interpreter keeps it in
    # ERTS's own memory, and the interpreter session adopts the shared-code image
    # (docs/design-shared-code.md), which the BeamAsm session cannot, so the extra is
    # BeamAsm's own, about 0.4 MB net of the code the interpreter would hold, plus the 5
    # to 7 MB the adoption saves (docs/design-packaging.md, "An app's runtime"). The
    # bound fails a first code block of 32 MiB or more, such as upstream's 64 MiB.
    JIT_EXTRA_BOUND = 16 << 20
    # Each start's polls of /proc/kernel/log for its session's line, RUNTIME_POLL_MS apart,
    # and the start tree's deadline for each command.
    RUNTIME_POLLS = 240
    RUNTIME_POLL_MS = 500
    RUNTIME_COMMAND_MS = 5000
    # Typed at root's Erlang shell, its whitespace collapsed to single spaces, so its
    # strings hold no other.
    # * Free() reads the machine's free memory through the inspector, as top does.
    # * Seen(Name, N) polls /proc/kernel/log for the session's line.
    # * Cost(Name) starts the package Name through the start tree's ctl, as `service
    #   NAME onestart` does, waits for its line, and answers the start's answer, whether
    #   the line came, and the free memory the start took.
    # flavorjit starts first, so what any first start pays once (the start service's
    # and the program driver's first use, the shell's first command) counts against
    # BeamAsm, as DlJitExtra's order did; the sessions stay up, so the second start is
    # measured beside the first. The echo of the line reaches the serial log, which
    # check_runtime scans for FLAVOR: the needle's "erx_flavor:" and " " are two
    # segments so that no text of the echo reads as a session's line.
    RUNTIME_EXPRESSION = <<~ERLANG.split.join(' ').concat("\r").freeze
      (fun() ->
         Free = fun() ->
                  {ok, \#{attrs := \#{memory_free := {_, {_, Bytes}}}}} = erx_inspector:inspect([]),
                  Bytes
                end,
         Seen = fun Poll(_Name, 0) -> false;
                    Poll(Name, N) ->
                      case file:read_file("/proc/kernel/log") of
                        {ok, Log} when is_binary(Log) ->
                          case binary:match(Log, <<"erx_flavor:", " ", Name/binary, " ">>) of
                            nomatch -> timer:sleep(#{RUNTIME_POLL_MS}), Poll(Name, N - 1);
                            _ -> true
                          end;
                        _ -> timer:sleep(#{RUNTIME_POLL_MS}), Poll(Name, N - 1)
                      end
                end,
         Cost = fun(Name) ->
                  Before = Free(),
                  Started = erx_svc_client:command(<<"start">>, <<"start ", Name/binary, "\\n">>, #{RUNTIME_COMMAND_MS}),
                  Logged = Started =:= ok andalso Seen(Name, #{RUNTIME_POLLS}),
                  {Started, Logged, Before - Free()}
                end,
         Jit = Cost(<<"#{RUNTIME_APPS.last.name}">>),
         Emu = Cost(<<"#{RUNTIME_APPS.first.name}">>),
         io:format("erx_runtime: ~0p ~0p~n", [Emu, Jit])
       end)().
    ERLANG
    # The answer: for each of RUNTIME_APPS in order, the start tree's answer (an atom or
    # {error,Posix}), whether the line came, and the bytes taken.
    RUNTIME_ANSWER = /erx_runtime: \{([a-z_{},]+),(true|false),(-?[0-9]+)\} \{([a-z_{},]+),(true|false),(-?[0-9]+)\}\r*\n\z/n
    # How long the answer may take: two starts, each up to RUNTIME_POLLS polls, and a
    # minute for the commands and the inspector's answers.
    RUNTIME_ANSWER_SECONDS = (2 * RUNTIME_POLLS * RUNTIME_POLL_MS / 1000) + 60
    SVC = '-svc'
    # The svc cell's fixture, one Erlang application, erx_svcecho, under two declarations,
    # each package's name at RUNTIME_PACKAGE as the runtime cell's are.
    SVC_FIXTURE = 'test/fixtures/app_svc'
    # A fixture package of the svc cell: its name, its declaration in SVC_FIXTURE and
    # whether its session serves its tree, which its line (SVC_LINE) says.
    SvcApp = Data.define(:name, :declaration, :serves)
    SVC_APPS = [SvcApp.new(name: 'svcecho', declaration: 'serves.txt', serves: true),
                SvcApp.new(name: 'svcnone', declaration: 'none.txt', serves: false)].freeze
    SVC_LINE = /erx_svcecho: ([^ \r\n]+) (serving|not_serving)\r?\n/n
    # What root's session types once both lines are in: the status before and after a
    # command, the listing of /svc, and a last line the typed echo of the command does not
    # match (SVC_ENDS).
    SVC_COMMANDS = "cat /svc/svcecho/status; echo hello > /svc/svcecho/ctl; cat /svc/svcecho/status; ls /svc; echo 'svc end'\r"
    SVC_ENDS = /^svc end\r*\n/n
    # The answer: the status as the app set it, then with the command it recorded.
    SVC_SHOWN = /state\tready\r*\n(?:[^\r\n]*\r*\n)*?state\tready\r*\nlast\thello\r*\n/n
    SVC_COMMANDED = /erx_svcecho: svcecho ctl hello\r?\n/n
    BAND = '-band'
    # One CPU: while the session share's run is one seat, a 4-CPU band cell measures what
    # the 1-CPU cell does and costs a boot per run. A 4-CPU band cell returns when the
    # session share's run spans CPUs.
    BAND_CPUS = [1].freeze
    BAND_FIXTURE = 'test/fixtures/app_band'
    # The band cells' fixture package: its name and its declaration in BAND_FIXTURE.
    BandApp = Data.define(:name, :declaration)
    BAND_APP = BandApp.new(name: 'spinner', declaration: 'spinner.txt')
    # Each window spans two hundred of the session share's 1000 us slices
    # (config/manifest/development.txt), so a stall of a few quanta in one window does not
    # decide the case, and the best of BAND_WINDOWS is kept.
    BAND_WINDOWS = 5
    BAND_WINDOW_MS = 200
    # The work beside the app is at least BAND_SHARE of the work alone.
    BAND_SHARE = Rational(9, 10)
    # How long the measurement may take: two counts, the session's start, and up to
    # BAND_POLLS polls 500 ms apart for its line.
    BAND_POLLS = 240
    BAND_SECONDS = 180
    # The wait before the count alone, for the session's own start-up work to settle.
    BAND_SETTLE_MS = 5000
    # Typed at root's Erlang shell, its whitespace collapsed to single spaces, so its
    # strings hold no other: Work() counts in each window and answers the most;
    # Wait(N) polls /proc/kernel/log for the spinner's line. The answer's line names the
    # start's answer, whether the line came, the two counts, and the stop's answer.
    BAND_EXPRESSION = <<~ERLANG.split.join(' ').concat("\r").freeze
      (fun() ->
         Count = fun Loop(End, N) ->
                   case erlang:monotonic_time(microsecond) < End of true -> Loop(End, N + 1); false -> N end
                 end,
         Work = fun() ->
                  lists:max([Count(erlang:monotonic_time(microsecond) + #{BAND_WINDOW_MS * 1000}, 0)
                             || _ <- lists:seq(1, #{BAND_WINDOWS})])
                end,
         Wait = fun Poll(0) -> false;
                    Poll(N) ->
                      case file:read_file("/proc/kernel/log") of
                        {ok, Log} when is_binary(Log) ->
                          case binary:match(Log, <<"erx_spinner: spinning">>) of
                            nomatch -> timer:sleep(500), Poll(N - 1);
                            _ -> true
                          end;
                        _ -> timer:sleep(500), Poll(N - 1)
                      end
                end,
         timer:sleep(#{BAND_SETTLE_MS}),
         Alone = Work(),
         Started = erx_svc_client:command(<<"start">>, <<"start #{BAND_APP.name}\\n">>, 5000),
         Spinning = Started =:= ok andalso Wait(#{BAND_POLLS}),
         timer:sleep(500),
         Beside = Work(),
         Stopped = erx_svc_client:command(<<"start">>, <<"stop #{BAND_APP.name}\\n">>, 5000),
         io:format("erx_band: ~0p ~0p ~b ~b ~0p~n", [Started, Spinning, Alone, Beside, Stopped])
       end)().
    ERLANG
    # The start tree's answer is an atom or {error,Posix}, so no capture holds a control byte.
    BAND_ANSWER = /erx_band: ([a-z_{},]+) (true|false) ([0-9]+) ([0-9]+) ([a-z_{},]+)\r*\n\z/n
    DATA = '-data'
    # The data cell's fixture, one Erlang application, erx_appdata, under two
    # declarations, each package's name at RUNTIME_PACKAGE as the runtime cell's are.
    DATA_FIXTURE = 'test/fixtures/app_data'
    # A fixture package of the data cell: its name and its declaration in DATA_FIXTURE.
    DataApp = Data.define(:name, :declaration)
    DATA_APPS = [DataApp.new(name: 'dataone', declaration: 'one.txt'),
                 DataApp.new(name: 'datatwo', declaration: 'two.txt')].freeze
    # A session's line (erx_appdata): its package's name and what listing /data answered.
    DATA_LINE = /erx_appdata: ([^ \r\n]+) ([^\r\n]+)\r?\n/n
    # What root's session types once both lines are in: each app's file read at
    # apps/NAME/image/NAME, then a last line, which the typed echo of the command does not
    # match.
    DATA_COMMANDS = "cat /data/apps/dataone/image/dataone /data/apps/datatwo/image/datatwo; echo 'data end'\r"
    DATA_ENDS = /^data end\r*\n/n
    # How long the harness waits for root's answer to the svc and data cells' commands.
    ANSWER_SECONDS = 60
    # How much longer than the production checkpoints allow the command shell waits, for
    # the longest check a cell runs there.
    SHELL_SECONDS = [RUNTIME_SECONDS, BAND_SECONDS].max
    module_function

    # A fixture package's app directory under work, for app (a RuntimeApp, an SvcApp, a BandApp or a DataApp) of
    # fixture: the fixture's lib/ copied, so the packer's ebin/ never lands in the source
    # tree, the app's declaration as app.txt, and its name at RUNTIME_PACKAGE.
    def fixture_app(app, fixture:, work:, root:)
      directory = FileUtils.mkdir_p(File.join(work, app.name)).first
      fixture = File.join(root, fixture)
      FileUtils.cp_r(File.join(fixture, 'lib'), directory)
      FileUtils.cp(File.join(fixture, app.declaration), File.join(directory, AppPack::DECLARATION))
      package = File.join(directory, RUNTIME_PACKAGE)
      FileUtils.mkdir_p(File.dirname(package))
      File.write(package, "#{app.name}\n")
      directory
    end

    # The svc cell's points from the command shell on, over the serial log at serial: at the
    # shell, one SVC_LINE for each of SVC_APPS saying whether it serves, then SVC_COMMANDS
    # typed; at SVC_ENDS, the answer after the command's last echo (check_svc_answer).
    def svc_points(shell, serial:)
      [shell.merge(verify: ->(_text) { check_svc_lines(serial: serial) }, type: SVC_COMMANDS).freeze,
       { name: 'svc-answer', pattern: SVC_ENDS, seconds: ANSWER_SECONDS,
         verify: ->(_line) { check_svc_answer(serial: serial) } }.freeze]
    end

    # The band cells' points from the shell's checkpoint on, root's session's command shell
    # (ProductionImage::Run::RELEASE_SHELL): erl typed there, BAND_EXPRESSION at its Erlang shell, and the answer
    # checked (check_band).
    def band_points(shell)
      [*SessionDomain.root_shell([shell], ProductionImage::Run::ERL_LINE),
       ProductionImage::Run::ERLANG_SHELL.merge(type: BAND_EXPRESSION).freeze,
       { name: 'band-answer', pattern: BAND_ANSWER, seconds: BAND_SECONDS, verify: ->(line) { check_band(line) } }.freeze]
    end

    # The band answer's line: the spinner's session started and spinning, the work
    # beside it at least BAND_SHARE of the work alone, and the spinner stopped.
    def check_band(line)
      started, spinning, alone, beside, stopped = line.match(BAND_ANSWER).captures
      raise Error, "the start tree answered #{started} to the spinner's start" unless started == 'ok'
      raise Error, "the spinner's session logged no line within #{BAND_POLLS} polls" unless spinning == 'true'
      raise Error, "the start tree answered #{stopped} to the spinner's stop" unless stopped == 'ok'
      raise Error, "root's work beside the spinning app is #{beside}, below #{BAND_SHARE} of #{alone} alone" unless
        Integer(alone).positive? && Integer(beside) >= BAND_SHARE * Integer(alone)
    end

    # Each of SVC_APPS logged its line within RUNTIME_SECONDS of the shell, serving exactly
    # when its declaration says `serves svc`.
    def check_svc_lines(serial:)
      log = DisplayDomain.await_log(serial, wait_seconds: RUNTIME_SECONDS) do |text|
        text.scan(SVC_LINE).map(&:first).uniq.size >= SVC_APPS.size
      end
      lines = log.scan(SVC_LINE).to_h
      SVC_APPS.each do |app|
        said = lines[app.name]
        raise Error, "#{app.name}'s session logged no erx_svcecho line; see #{serial}" unless said
        raise Error, "#{app.name}'s session logged #{said}, not #{app.serves ? 'serving' : 'not_serving'}; see #{serial}" unless
          (said == 'serving') == app.serves
      end
    end

    # The answer to SVC_COMMANDS in the serial log at serial, the text after the command's
    # last echo: the status before and after the command (SVC_SHOWN), then the listing of
    # /svc up to SVC_ENDS, whose names include svcecho and not svcnone, and the app's record
    # of the command (SVC_COMMANDED), which it logs after it answers, so it may reach the
    # serial after SVC_ENDS and is awaited for ANSWER_SECONDS.
    def check_svc_answer(serial:)
      log = File.binread(serial).b
      typed = SVC_COMMANDS.chomp("\r")
      echoed = log.rindex(typed)
      raise Error, "root's shell did not echo the svc commands; see #{serial}" unless echoed

      answer = log[(echoed + typed.bytesize)..]
      shown = answer.match(SVC_SHOWN)
      raise Error, "/svc/svcecho/status does not show the status and the command the app recorded; see #{serial}" unless shown

      listing = answer[shown.end(0)...answer.index(SVC_ENDS, shown.end(0)).to_i]
      names = listing.gsub(SVC_COMMANDED, '').split
      raise Error, "ls /svc does not list svcecho; see #{serial}" unless names.include?('svcecho')
      raise Error, "ls /svc lists svcnone, whose package does not declare serves svc; see #{serial}" if names.include?('svcnone')
      recorded = DisplayDomain.await_log(serial, wait_seconds: ANSWER_SECONDS) { |text| text[echoed..].match?(SVC_COMMANDED) }
      raise Error, "svcecho did not record the command hello; see #{serial}" unless recorded[echoed..].match?(SVC_COMMANDED)
    end

    # The data cell's points from the command shell on, over the serial log at serial: at
    # the shell, one DATA_LINE for each of DATA_APPS listing its own file alone, then
    # DATA_COMMANDS typed; at DATA_ENDS, each app's file as root reads it (check_data_answer).
    def data_points(shell, serial:)
      [shell.merge(verify: ->(_text) { check_data_lines(serial: serial) }, type: DATA_COMMANDS).freeze,
       { name: 'data-answer', pattern: DATA_ENDS, seconds: ANSWER_SECONDS,
         verify: ->(_line) { check_data_answer(serial: serial) } }.freeze]
    end

    # Each of DATA_APPS logged its line within RUNTIME_SECONDS of the shell, its listing
    # of /data its own file alone.
    def check_data_lines(serial:)
      log = DisplayDomain.await_log(serial, wait_seconds: RUNTIME_SECONDS) do |text|
        text.scan(DATA_LINE).map(&:first).uniq.size >= DATA_APPS.size
      end
      lines = log.scan(DATA_LINE).to_h
      DATA_APPS.each do |app|
        seen = lines[app.name]
        raise Error, "#{app.name}'s session logged no erx_appdata line; see #{serial}" unless seen
        raise Error, "#{app.name}'s session lists #{seen} at /data, not its own file alone; see #{serial}" unless
          seen == "{ok,[\"#{app.name}\"]}"
      end
    end

    # The answer to DATA_COMMANDS in the serial log at serial, the text after the
    # command's last echo up to DATA_ENDS: each of DATA_APPS's files, in order, each
    # holding its app's name, so each app's grant was rooted at apps/NAME/image/.
    def check_data_answer(serial:)
      log = File.binread(serial).b
      typed = DATA_COMMANDS.chomp("\r")
      echoed = log.rindex(typed)
      raise Error, "root's shell did not echo the data commands; see #{serial}" unless echoed

      answer = log[(echoed + typed.bytesize)..]
      ends = answer.index(DATA_ENDS)
      raise Error, "root's shell did not finish the data commands; see #{serial}" unless ends

      read = answer[0...ends].lines.map(&:strip).grep(/\A[a-z]+\z/)
      raise Error, "root read #{read.inspect} from the apps' directories, not #{DATA_APPS.map(&:name).inspect}; " \
                   "see #{serial}" unless read == DATA_APPS.map(&:name)
    end

    # The runtime cell's points from the shell's checkpoint on, root's session's command
    # shell: erl typed there, RUNTIME_EXPRESSION at its Erlang shell, and its answer and
    # the sessions' lines checked (check_runtime_cost, check_runtime).
    def runtime_points(shell, serial:)
      [*SessionDomain.root_shell([shell], ProductionImage::Run::ERL_LINE),
       ProductionImage::Run::ERLANG_SHELL.merge(type: RUNTIME_EXPRESSION).freeze,
       { name: 'runtime-answer', pattern: RUNTIME_ANSWER, seconds: RUNTIME_ANSWER_SECONDS,
         verify: lambda { |line|
           check_runtime_cost(line)
           check_runtime(serial: serial)
         } }.freeze]
    end

    # The runtime answer's line: both packages started and logged their lines, and the
    # jit session took less than JIT_EXTRA_BOUND more of the machine's free memory than
    # the emu session.
    def check_runtime_cost(line)
      captures = line.match(RUNTIME_ANSWER).captures
      costs = RUNTIME_APPS.zip(captures.each_slice(3)).map do |app, (started, logged, taken)|
        raise Error, "the start tree answered #{started} to #{app.name}'s start" unless started == 'ok'
        raise Error, "#{app.name}'s session logged no line within #{RUNTIME_POLLS} polls" unless logged == 'true'

        Integer(taken, 10)
      end
      emu, jit = costs
      raise Error, "the jit session took #{jit} bytes, #{jit - emu} more than the emu session's #{emu}, " \
                   "not less than #{JIT_EXTRA_BOUND}" unless jit - emu < JIT_EXTRA_BOUND
    end

    # The runtime cell's check, on the first whole erx_flavor lines in the serial log at
    # serial within RUNTIME_SECONDS: one line for each of RUNTIME_APPS, its
    # session running the app's flavor and its probe refused its JIT object.
    def check_runtime(serial:)
      log = DisplayDomain.await_log(serial, wait_seconds: RUNTIME_SECONDS) { |text| text.scan(FLAVOR).size >= RUNTIME_APPS.size }
      lines = log.scan(FLAVOR)
      names = lines.map(&:first)
      unless names.sort == RUNTIME_APPS.map(&:name).sort
        raise Error, "the fixture sessions logged lines for #{names.inspect}, not one for each of #{RUNTIME_APPS.map(&:name)}; see #{serial}"
      end

      RUNTIME_APPS.each do |app|
        _name, flavor, ended = lines.find { |line| line.first == app.name }
        raise Error, "#{app.name}'s session runs #{flavor}, not #{app.flavor}; see #{serial}" unless flavor == app.flavor
        raise Error, "the probe under #{app.name} ended #{ended}, not refused its JIT object #{RUNTIME_REFUSED}; see #{serial}" unless
          ended == RUNTIME_REFUSED
      end
    end

    class Run < AppBoot
      # Each cell's boot by the suffix of its name, in the order call boots them.
      BOOTS = { RUNTIME => :runtime_boot, SVC => :svc_boot, DATA => :data_boot, BAND => :band_boot }.freeze
      CELLS = BOOTS.keys.freeze

      def initialize(**options) = super(shell_seconds: SHELL_SECONDS, **options)

      # Exports the SDK, then boots each of only (by default every cell of CELLS) in turn
      # over it: { "hvf-1cpu-runtime" => 'passed', "hvf-1cpu-svc" => 'passed',
      # "hvf-1cpu-data" => 'passed', "hvf-1cpu-band" => 'passed' }, a cell that failed
      # 'failed' with its reason in notes. Each choice of only works in a directory of its
      # own, so a seeded cell (the module's comment) can boot alone beside a whole run.
      def call(jobs: 4, build: true, only: CELLS)
        unknown = only - CELLS
        raise Error, "no app cell #{unknown.join(', ')}" unless unknown.empty?

        fiasco = kernel(jobs: jobs, build: build)
        name = only == CELLS ? 'app-cells' : "app-cells-#{only.map { |suffix| suffix.delete_prefix('-') }.join('-')}"
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build', name))
        sdk = ImageApps.exported_sdk(FileUtils.mkdir_p(File.join(work, 'sdk')).first, root: @root, runner: @runner,
                                                                                       compiler: @compiler, linker: @linker)
        (CELLS & only).flat_map { |suffix| (suffix == BAND ? BAND_CPUS : [CPUS]).map { |cpus| [suffix, cpus] } }
                      .to_h do |suffix, cpus|
          cell = "hvf-#{cpus}cpu#{suffix}"
          [cell, status(cell) { send(BOOTS.fetch(suffix), cell, fiasco, work, sdk: sdk, cpus: cpus) }]
        end
      end

      private

      # The fixture packages apps of fixture, each made into an app directory under
      # work/CELL-apps (AppCells.fixture_app) and packed over sdk, sealed by the published
      # package key as ImageApps.packed seals the kiosk: the directory and the packages.
      def packed(cell, apps, fixture:, work:, sdk:)
        directory = FileUtils.mkdir_p(File.join(work, "#{cell}-apps")).first
        made = apps.map { |app| AppCells.fixture_app(app, fixture: fixture, work: directory, root: @root) }
        packages = ImageApps.gather(made, into: FileUtils.mkdir_p(File.join(directory, 'packages')).first, sdk: sdk,
                                          signer: PackageKey.published, runner: @runner, root: @root, compiler: @compiler)
        [directory, packages]
      end

      # The runtime cell's boot: RUNTIME_APPS packed, installed and not enabled, on a test
      # image whose domain release adds RUNTIME_PROBE (added_program), both started from
      # root's Erlang shell (AppCells.runtime_points).
      def runtime_boot(cell, fiasco, work, sdk:, cpus:)
        directory, packages = packed(cell, RUNTIME_APPS, fixture: RUNTIME_FIXTURE, work: work, sdk: sdk)
        kind = ProductionImage::MediumKind.test(test_programs: added_program(fiasco, directory, name: RUNTIME_PROBE,
                                                                                               source: RUNTIME_PROBE_SOURCE))
        boot(cell, packages, fiasco, work, kind: kind, cpus: cpus, enable: []) do |shell, serial, _socket, _directory|
          AppCells.runtime_points(shell, serial: serial)
        end
      end

      # The svc cell's boot: SVC_APPS packed, both enabled, on the development medium, and
      # the tree read and commanded from root's session (AppCells.svc_points).
      def svc_boot(cell, fiasco, work, sdk:, cpus:)
        _directory, packages = packed(cell, SVC_APPS, fixture: SVC_FIXTURE, work: work, sdk: sdk)
        boot(cell, packages, fiasco, work, cpus: cpus) { |shell, serial, _socket, _directory| AppCells.svc_points(shell, serial: serial) }
      end

      # The data cell's boot: DATA_APPS packed, both enabled (AppCells.data_points).
      def data_boot(cell, fiasco, work, sdk:, cpus:)
        _directory, packages = packed(cell, DATA_APPS, fixture: DATA_FIXTURE, work: work, sdk: sdk)
        boot(cell, packages, fiasco, work, cpus: cpus) { |shell, serial, _socket, _directory| AppCells.data_points(shell, serial: serial) }
      end

      # A band cell's boot at cpus CPUs: BAND_APP packed, installed and not enabled, on the
      # development medium, and root's work measured from its Erlang shell
      # (AppCells.band_points).
      def band_boot(cell, fiasco, work, sdk:, cpus:)
        _directory, packages = packed(cell, [BAND_APP], fixture: BAND_FIXTURE, work: work, sdk: sdk)
        boot(cell, packages, fiasco, work, cpus: cpus, enable: []) { |shell, *| AppCells.band_points(shell) }
      end
    end
  end
end
