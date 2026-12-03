# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require_relative 'dashboard_screen'
require_relative 'dev_key'
require_relative 'display_domain'
require_relative 'image_apps'
require_relative 'medium_boot'
require_relative 'net_device'
require_relative 'quotes_fixture'
require_relative 'screen_reference'
require_relative 'source_revision'
require_relative 'usb_boot'

module Erx
  # The offline kiosk as an image package (docs/design-packaging.md, Verification): the
  # production image of the record's own machine (ProductionImage::Machine.development), with the board's own manifest, carries
  # examples/dashboard packed as the Raspberry Pi 4's card packs it
  # (ImageApps.packed_kiosk), enabled, so the package lies at apps/dashboard.app of the
  # slot's system partition and its `package` row binds its header's SHA-256. The harness
  # plays the firmware (MediumBoot.firmware_tree, the dump carrying the boot's virtio-gpu
  # and input devices) and boots the medium with a display under HVF. Once the command
  # shell is up:
  #
  # * the storage domain served the system tree (SERVED), the system admitted the
  #   package (ADMITTED), the app's session mounted /app (MOUNTED), and the dashboard
  #   logged the minute of the first screen it showed (SHOWN), at or past the build date,
  #   where the clock service started the clock, so the calendar it reads is the wall clock;
  # * the screen read through QMP equals the dashboard as the host's erx-lvgl draws it
  #   with every quote's first round failed for OFFLINE_REASON (DashboardScreen) at
  #   that minute or the next, since the guest's clock is not pinned and a minute may turn before the screen is read;
  # * /proc/apps/dashboard/status, which rc then prints, gives the row running with its
  #   session's domain and the ends its supervisor counts (APP_STATUS).
  #
  # The seeded fault, the altered cell, flips a bit of the package header's root_hash, the
  # root of the image's hash tree, and binds the package row to the altered header's
  # SHA-256, so admission takes it as the image's own and the build's file check
  # (AppPack.describe) never sees it; the session's /app mount then refuses the image
  # (UNVERIFIED), no /app is mounted and the dashboard shows nothing.
  #
  # The quotes cell (examples/dashboard/README.md, "The QEMU cell") boots the same package on a
  # test image whose trust store adds the root of an offline HTTPS fixture
  # (QuotesFixture, a test medium's roots: ProductionImage::MediumKind.test), with a network device on
  # restricted user networking whose one guest forward, for erx_quotes_table's address
  # and port 443, relays each connection to the fixture (QemuPlan::Relay). The fixture
  # answers sol's first request with a body too big for erx_quotes, then every pair
  # with its price, so the serial line shows `quotes: sol no_data -- too_big`, a bound
  # only httpc's erXos edit gives on the target, then every quote fresh at the
  # fixture's price. Seeded: a store that trusts another root than the fixture's
  # (Run#call's trusted false) must show every quote `no_data -- certificate`.
  #
  # The front cell (docs/design-display.md, Verification, "A front window") boots the same
  # package on a test image that adds FRONT_PROGRAM, a stand-in for Doom
  # (test/guest/programs/frontfill.c), to the domain release, under the development
  # manifest, whose display_root row grants root's session the display with front. Once
  # the dashboard is shown as in the first cell, the harness types FRONT_START at the
  # console's rc, which starts it narrowed to /bin and /tmp: the program opens
  # /dev/draw, so its handler opens it a window on root's front grant, which the
  # single policy shows over the dashboard, and it fills the window with a new color
  # every frame. Two screenshots FRONT_GAP_SECONDS apart must each differ
  # from the dashboard's frame before the program and from its next minute's, and from
  # each other. Then rc's `kill %1` ends the program, and the screen must again be the
  # dashboard's frame from before it or, if the minute turned meanwhile, the next
  # minute's: the offline dashboard draws the same frame throughout a minute. Seeded:
  # root's row without front (Run#call's front false), under which the program's window
  # is never shown, the screen stays the dashboard's and the cell fails.
  #
  # The keyboard cell (docs/design-usb.md, "QEMU suites") boots the kiosk's image with
  # qemu-xhci at the manifest's xhci slot and a usb-kbd on it, beside the display, the
  # usb-kbd bound to the display's console so that a key QMP sends to that console reaches
  # it and not the display's virtio keyboard (KEYBOARD_PLUGS, keyboard_sends). From the
  # system's Erlang shell, reached as the usb suite reaches it (UsbBoot.first_key), the
  # prelude (kiosk_line) finds, at the display domain, the dashboard's window process,
  # the erx_window whose label is the dashboard's, and arms a tracer, in a trace session
  # of its own, of what that process answers its client's reads. Then the usb suite's
  # first line waits at the USB domain until the keyboard is described and at the display
  # domain until its follower reads the usb_input tree, the harness types a, and the
  # second line (keyboard_typed_line) asks both tracers what they saw: the cell passes
  # only when every stage of KEYBOARD_STAGES holds, KEY_A's down and up routed to the
  # display from the USB domain's input tree and a read of the dashboard window's `kbd`,
  # which only the dashboard's UI reads, answered with the typed `a`. The dashboard draws
  # nothing for a key, so the screen cannot show it, and logging keys would put what a
  # user types on the console. Seeded, by hand in the tree, a rebuilt image that must
  # fail the cell: the boot keyboard report's decoder dropping every pressed key.
  #
  # The runtime cell (docs/design-packaging.md, "An app's runtime" and Verification) boots
  # two fixture packages of one Erlang application (test/fixtures/app_runtime), both
  # enabled: flavoremu, whose declaration leaves `runtime` out, and flavorjit, which
  # declares `runtime jit`, on a test image whose domain release adds RUNTIME_PROBE
  # (test/guest/programs/jitmem.c). The packer refuses `runtime` beside `program`, so each
  # session starts the probe itself with erx_prog_handler:start/1; the probe asks for a
  # JIT object, which the kernel refuses ERX_ERIGHTS because no program's space is a JIT
  # space, even under the jit session's (docs/design-programs.md, P10). Each session logs
  # the name of the package it mounted, `erlang:system_info(emu_flavor)` and the probe's
  # end, and each package's line must name its RuntimeApp's flavor and the refusal.
  # Seeded, by hand in the tree, each a rebuilt image that must fail the cell
  # (Run#runtime boots it alone): erx_dom_plan_app_session not putting the jit image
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
  # rebuilt image that must fail the cell (Run#svc boots it alone): the domain service's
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
  # again beside it. Both sessions' grants name the session share's one CPU, so every
  # scheduler of both runs on it, and the work beside the app must be at least nine tenths
  # of the work alone (Kiosk.check_band). Seeded, by hand in the tree, a rebuilt image that
  # must fail the cells (Run#band boots them alone): erx_dom_plan_app_session keeping the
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
  # rebuilt image that must fail the cell (Run#data boots it alone): erx_storage_data's
  # apps rule rooted at the volume's root, after which each session lists the volume's
  # root, both files among it.
  module Kiosk
    NAME = 'dashboard'
    SERVED = /erx_storage_system: serving the system tree/n
    ADMITTED = /packages: admitted dashboard\r?\n/n
    MOUNTED = /erx_app: mounted \/app/n
    # The CPUs of every kiosk cell.
    CPUS = 1
    # Each runtime's executor line: its space and its normal schedulers, which the effective
    # grant holds to the CPUs the cell has, whatever CPUs the domain's grant names
    # (docs/design-runtime.md, "CPUs and threads").
    EXECUTORS = /debug space ([0-9]+)(?: dropped [0-9]+)?: erx: erts: ([0-9]+) schedulers and/n
    SHOWN = /erx_dashboard: shown ([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2})\r?\n/n
    # The mount's refusal of an image whose first block does not match its root hash:
    # erx_verity answers eio for the reader's first read, which erx_erofs reports.
    UNVERIFIED = /erx_ns: image: erofs: blocks 0\+1 failed to read/n
    # How long the altered cell watches after the refusal for a mount or a screen.
    SETTLE_SECONDS = 15
    # Why each quote's first fetch fails in the kiosk boot, which has no network device,
    # so the dashboard shows that reason's words beside every quote: the connect finds no
    # route, which erx_quotes_http names connect ("cannot connect").
    OFFLINE_REASON = :connect
    ALTERED = '-altered'
    QUOTES = '-quotes'
    # The guest's virtual network, covering erx_quotes_table's address, which the guest
    # forward takes, and the port its URLs name.
    QUOTES_NETWORK = '104.16.0.0/16'
    QUOTES_ADDRESS = '104.16.14.28'
    QUOTES_PORT = 443
    # The fixture's answers: sol's first too big, every other its price.
    QUOTES_ANSWERS = { 'sol' => %i[too_big body] }.freeze
    QUOTES_TOO_BIG = 'quotes: sol no_data -- too_big'
    # The soak's answers (docs/design-platforms.md, "On QEMU"): btc's first five its price,
    # then 503 for the rest of the soak, so btc runs the failure path and its backoff while
    # eth and sol run the success path.
    SOAK_ANSWERS = { 'btc' => [*Array.new(5, :body), :unavailable] }.freeze
    # Each quote's last state at the soak's end, as SOAK_ANSWERS leave it, which the soak's
    # driver writes into its record for the judge's quotes check.
    SOAK_STATES = QuotesFixture.last_states(SOAK_ANSWERS)
    QUOTE_LINE = /quotes: [^\r\n]*/n
    # How long the harness waits after the command shell for every quote's lines: the
    # first round, sol's retry after its failure and the TLS handshakes of each.
    QUOTES_SECONDS = 240
    # The fixture's source, which writes the test root and so is its receipt's source.
    FIXTURE = 'tools/lib/erx/quotes_fixture.rb'
    # The minute Run#call draws before the boots, to build and compile the renderer.
    WARM_MINUTE = [[1970, 1, 1], [0, 0, 0]].freeze
    # How long the harness waits after the command shell for the dashboard's line, and
    # for the altered package's refusal.
    SHOWN_SECONDS = 120
    REFUSED_SECONDS = 60
    # Each of the host's drawings at the shell, warm (Run#call draws once before the
    # boots, so the first boot's minute is not spent compiling the renderer).
    DRAW_SECONDS = 60
    FRONT = '-front'
    # The front cell's program and its source, which rc at the console starts as job 1 and
    # kills by that number; the program's line once it has drawn its first frame, and the
    # console's echo of the kill, which rc runs as the line ends.
    FRONT_PROGRAM = 'frontfill'
    FRONT_SOURCE = 'test/guest/programs/frontfill.c'
    # Started within /bin and /tmp, so its namespace has no entry at or above /dev and its
    # first open of /dev/draw opens it a window (design-programs.md, the first open of
    # /dev/draw); root's session holds the device tree at /dev, which would take it.
    FRONT_START = "within /bin /tmp -- #{FRONT_PROGRAM} &\r".freeze
    FRONT_DRAWING = /frontfill: drawing\r?\n/n
    FRONT_KILL = "kill %1\r"
    FRONT_KILLED = /kill %1\r*\n/n
    # rc's line, typed once the first cell's dashboard is shown, that prints the
    # dashboard's row of the start table from /proc/apps (erx_app_records), one attribute
    # a line, its name, value and reporter tab-separated (erx_procfs_core). The harness
    # matches one line at a time, so the checkpoint is the answer's last line, `ends`
    # whatever its value (APP_STATUS_ENDS), and its verify checks the whole answer in the
    # serial log: the row running, its session's domain and the ends its supervisor
    # counts (APP_STATUS_SHOWN).
    APP_STATUS = "cat /proc/apps/#{NAME}/status\r".freeze
    APP_STATUS_ENDS = /^ends\t[^\t\r\n]*\t[^\t\r\n]+\r*\n/n
    APP_STATUS_SHOWN = /^state\trunning\t[^\t\r\n]+\r*\n(?:[^\r\n]*\r*\n)*?domain\t[0-9]+\t[^\t\r\n]+\r*\n
                        (?:[^\r\n]*\r*\n)*?ends\t[0-9]+\t[^\t\r\n]+\r*\n/xn
    APP_STATUS_SECONDS = 60
    # The root row whose front parameter the seeded front cell takes out.
    FRONT_GRANT = 'facet display_root'
    # How far apart the program's two screenshots are; how long the harness waits for the
    # program's line, for the screen to leave the dashboard, and after the kill for the
    # dashboard again.
    FRONT_GAP_SECONDS = 1
    FRONT_LINE_SECONDS = 60
    FRONT_WAIT_SECONDS = 30
    # The soak's leaking fixture (docs/design-platforms.md, "The soak's own tests"): a
    # seeded copy of the dashboard whose erx_quotes makes an ETS table for each answer it
    # reads and never deletes it, so the dashboard's domain's ets_tables climbs by about one
    # a quote's period.
    LEAK_SOURCE = 'lib/erx_dashboard/src/erx_quotes.erl'
    LEAK_ANCHOR = "    Wall = os:system_time(second),\n"
    LEAK_LINE = "    _ = ets:new(erx_soak_leak, []),\n"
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
    # How long the harness waits after the command shell for both sessions' lines.
    RUNTIME_SECONDS = 120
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
    KEYBOARD = '-keyboard'
    # The keyboard cell's one USB device, on qemu-xhci (QemuPlan::Pcie), bound to the
    # display's console.
    KEYBOARD_PLUGS = [QemuPlan::UsbDevice.new(model: 'usb-kbd', id: 'usbkbd0', port: '1', display: QemuPlan::DISPLAY_ID)].freeze
    # The stages the keyboard cell's answers must all show passed: the dashboard's window
    # found and its tracer armed, the keyboard described at the USB domain, the display's
    # follower reading the input tree, KEY_A's down and up routed to the display from it,
    # and the dashboard window's `kbd` read answered with the key.
    KEYBOARD_STAGES = %w[windowed described followed typed kiosk_typed].freeze
    # The record a read of a window's `kbd` takes for the typed a (erx_window's typed/2).
    KIOSK_RECORD = '{ok,<<$c,$a,0>>}'
    # The kbd records' kinds the tracer keeps, the most recent: the typed a takes three (k,
    # c, K).
    KIOSK_KINDS_KEPT = 16
    # How long the tracer, once asked, waits for KIOSK_RECORD, and how long the second line
    # waits for its answer, a little longer.
    KIOSK_ASK_MS = 10_000
    KIOSK_ANSWER_MS = KIOSK_ASK_MS + 5000
    # The body of the fun the prelude runs at the display domain. KiFind() is the
    # erx_window whose label is the dashboard's, looked for every 200 ms until
    # SHOWN_SECONDS have passed, or none. KiTr, registered ki_tracer, traces in a session of
    # its own what that process answers its client's reads (erx_fs_waits:answer/3). Of
    # those it keeps only what the cell judges: whether one was KIOSK_RECORD, and the kinds
    # (c, k or K) of the KIOSK_KINDS_KEPT most recent kbd records, never their runes, so
    # its answer shows no key a user types (typed_body's, beside it, still shows key
    # codes: docs/todo-usb.md). Asked by {ki_get,Pid}, it answers {ki_records,Seen,Kinds}
    # once it has seen KIOSK_RECORD, or at one deadline KIOSK_ASK_MS after the ask, and
    # ends its session. The arm answers, as text, whether the window was found and the
    # tracer armed, and the window.
    KIOSK_ARM = [
      "KiEnd=erlang:monotonic_time(millisecond)+#{SHOWN_SECONDS * 1000}",
      'KiFind=fun KiFi()->case [KiW||KiW<-processes(),case proc_lib:initial_call(KiW) of {erx_window,_,_}->true;_->false end,' \
      "(catch gen_server:call(KiW,{read,label,0,64},1000))=:={ok,<<\"#{NAME}\">>}] of [KiW1|_]->KiW1;" \
      '[]->case erlang:monotonic_time(millisecond)<KiEnd of true->timer:sleep(200),KiFi();false->none end end end',
      'KiWin=KiFind()', 'KiSelf=self()',
      'KiArm=fun()->KiTr=spawn(fun()->KiS=trace:session_create(ki_kiosk,self(),[]),' \
      'trace:function(KiS,{erx_fs_waits,answer,3},true,[global]),trace:process(KiS,KiWin,true,[call]),KiSelf!ki_armed,' \
      'KiDone=fun(KiP,KiSn,KiA)->trace:session_destroy(KiS),KiP!{ki_records,KiSn,lists:reverse(KiA)} end,' \
      '(fun KiL(true,KiA,{KiP,_})->KiDone(KiP,true,KiA);' \
      'KiL(KiSn,KiA,KiAsk)->receive ' \
      "{trace,_,call,{erx_fs_waits,answer,[_,{ok,<<KiK,_/binary>>}=KiR,_]}} when KiK=:=$c;KiK=:=$k;KiK=:=$K->" \
      "KiL(KiSn orelse KiR=:=#{KIOSK_RECORD},lists:sublist([[KiK]|KiA],#{KIOSK_KINDS_KEPT}),KiAsk);" \
      "{ki_get,KiP}->KiL(KiSn,KiA,{KiP,erlang:monotonic_time(millisecond)+#{KIOSK_ASK_MS}});" \
      '_->KiL(KiSn,KiA,KiAsk) ' \
      'after case KiAsk of none->infinity;{_,KiDl}->max(0,KiDl-erlang:monotonic_time(millisecond)) end->' \
      '{KiP,_}=KiAsk,KiDone(KiP,KiSn,KiA) end end)(false,[],none) end),' \
      'true=register(ki_tracer,KiTr),receive ki_armed->true after 5000->false end end',
      'KiArmed=is_pid(KiWin) andalso KiArm()',
      'KiText=iolist_to_binary(io_lib:format("~0kP",[{[{windowed,KiArmed}],KiWin},40]))',
      'binary:part(KiText,0,min(byte_size(KiText),1000))'
    ].join(',').freeze
    # How long the prelude may take: the window's search, then the arm.
    KIOSK_SECONDS = SHOWN_SECONDS + 20
    # The second line's wait at the shell: typed_body's wait for its tracer, then
    # KEYBOARD_TYPED's, and 15 s for the calls, so a failed line still prints its answer.
    KEYBOARD_TYPED_SECONDS = ((UsbBoot::TRACER_WAIT_MS + KIOSK_ANSWER_MS) / 1000) + 15
    # The body of the fun the second line runs at the display domain: whether the dashboard
    # window's tracer saw KIOSK_RECORD, and the kinds of the kbd records it kept, as text.
    KEYBOARD_TYPED = [
      'ki_tracer!{ki_get,self()}',
      "{KiSeen,KiKinds}=receive {ki_records,KiSn2,KiRe}->{KiSn2,KiRe} after #{KIOSK_ANSWER_MS}->{false,[]} end",
      'KiText=iolist_to_binary(io_lib:format("~0kP",[{[{kiosk_typed,KiSeen}],KiKinds},40]))',
      'binary:part(KiText,0,min(byte_size(KiText),1000))'
    ].join(',').freeze
    BAND = '-band'
    # One CPU: while the session share's cpuset is one CPU, a 4-CPU band cell measures what
    # the 1-CPU cell does and costs a boot per run. A 4-CPU band cell returns when the
    # session share spans CPUs.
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
    module_function

    # Plants the leak in the dashboard copy at app (ImageApps.packed's seed); raises when
    # erx_quotes no longer reads its answers where the seed expects.
    def leaking(app)
      path = File.join(app, LEAK_SOURCE)
      # A link would carry the seed out of the copy, into the file it names.
      raise Error, "#{LEAK_SOURCE} in the copy is not a regular file" unless File.lstat(path).file?

      source = File.read(path)
      raise Error, "#{LEAK_SOURCE} has no #{LEAK_ANCHOR.strip.inspect} line for the leak" unless source.scan(LEAK_ANCHOR).size == 1

      File.write(path, source.sub(LEAK_ANCHOR, LEAK_LINE + LEAK_ANCHOR))
    end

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
       { name: 'svc-answer', pattern: SVC_ENDS, seconds: APP_STATUS_SECONDS,
         verify: ->(_line) { check_svc_answer(serial: serial) } }.freeze]
    end

    # The band cells' points from the shell's checkpoint on: once root's session has taken
    # the console line from the system's command shell (ConsoleLines::SESSION_BANNER), erl
    # typed at its command shell, BAND_EXPRESSION at its Erlang shell, and the answer
    # checked (check_band).
    def band_points(shell)
      [shell,
       { name: 'session-shell', pattern: /\A#{Regexp.escape(ConsoleLines::SESSION_BANNER)}\r*\n\z/n, seconds: BAND_SECONDS,
         type: ProductionImage::Run::ERL_LINE }.freeze,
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
    # serial after SVC_ENDS and is awaited for APP_STATUS_SECONDS.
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
      recorded = DisplayDomain.await_log(serial, wait_seconds: APP_STATUS_SECONDS) { |text| text[echoed..].match?(SVC_COMMANDED) }
      raise Error, "svcecho did not record the command hello; see #{serial}" unless recorded[echoed..].match?(SVC_COMMANDED)
    end

    # The data cell's points from the command shell on, over the serial log at serial: at
    # the shell, one DATA_LINE for each of DATA_APPS listing its own file alone, then
    # DATA_COMMANDS typed; at DATA_ENDS, each app's file as root reads it (check_data_answer).
    def data_points(shell, serial:)
      [shell.merge(verify: ->(_text) { check_data_lines(serial: serial) }, type: DATA_COMMANDS).freeze,
       { name: 'data-answer', pattern: DATA_ENDS, seconds: APP_STATUS_SECONDS,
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

    # The runtime cell's check, on the first whole erx_flavor lines in the serial log at
    # serial within RUNTIME_SECONDS of the shell: one line for each of RUNTIME_APPS, its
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

    # The package at path with one bit of its header's root_hash flipped, written into
    # directory, as an ImageApps::Package whose sha256 is the altered header's.
    def altered(package, directory:)
      fields = AppPackage.codec.schema.types.fetch('erx_pkg_header').fields.to_h { |field| [field.name.to_s, field.offset] }
      bytes = File.binread(package.path).b
      header_length = bytes.byteslice(fields.fetch('header_length'), 4).unpack1('V')
      at = fields.fetch('root_hash')
      bytes.setbyte(at, bytes.getbyte(at) ^ 0x01)
      path = File.join(directory, File.basename(package.path))
      File.binwrite(path, bytes)
      ImageApps::Package.new(path: path, name: package.name, memory: package.memory, license: package.license, gatt: package.gatt,
                             sha256: Digest::SHA256.digest(bytes.byteslice(0, header_length)))
    end

    # The wall-clock minute the dashboard's SHOWN line names, last in log, and the count - 1
    # minutes after it, each as the [[year, month, day], [hour, minute, 0]] DashboardScreen
    # draws.
    def shown_minutes(log, count: 2)
      first = shown_time(log)
      Array.new(count) { |index| first + (60 * index) }.map { |time| [[time.year, time.month, time.day], [time.hour, time.min, 0]] }
    end

    # The name of the reference check_shown writes for the index-th minute shown_minutes names.
    def minute_name(index) = "#{NAME}-#{index}"

    # The wall-clock minute the dashboard's SHOWN line names, last in log, as a UTC Time.
    def shown_time(log)
      fields = log.scan(SHOWN).last
      raise Error, 'the dashboard logged no shown line' unless fields

      Time.utc(*fields.map { |field| Integer(field, 10) })
    end

    # Refuses a shown minute before the minute of build_date, the image's commit time: the
    # clock service starts a clock no device set at that date (docs/design-time.md, "The
    # approximate start"), so an earlier minute is a calendar that does not read the wall
    # clock.
    def check_build_date(log, build_date:)
      shown = shown_time(log)
      return if shown >= build_date - build_date.sec

      raise Error, "the dashboard showed #{shown.strftime('%F %R')}, before the build date " \
                   "#{build_date.strftime('%F %R')}"
    end

    # The checks of the package's boot once the dashboard logged SHOWN, against the serial
    # log at serial: its lines and its minute against build_date, then the screen against
    # the dashboard drawn at the shown minute or the next, since a minute may turn before
    # the screen is read, each written as a reference into directory with ahead more
    # minutes drawn after them, so a caller has the matched minute's successors too.
    # Answers the name of the reference the screen matched.
    def check_shown(serial:, socket:, directory:, draw:, build_date:, ahead: 0)
      log = DisplayDomain.await_log(serial, wait_seconds: SHOWN_SECONDS) { |text| text.match?(SHOWN) }
      { SERVED => 'the storage domain served no system tree', ADMITTED => 'the system did not admit the package',
        MOUNTED => "the app's session mounted no /app" }.each do |line, failure|
        raise Error, failure unless log.match?(line)
      end
      check_build_date(log, build_date: build_date)
      check_cpus(log, cpus: CPUS)
      names = shown_minutes(log, count: 2 + ahead).each_with_index.map do |minute, index|
        minute_name(index).tap { |name| ScreenReference.write(directory, name, draw.call(minute)) }
      end
      DisplayDomain.await_screen(socket: socket, references: directory, names: names.take(2))
    end

    # Every runtime the boot started, the storage domain's on share users among them, has no
    # more schedulers than the cell has CPUs; a log with fewer than two executor lines fails.
    def check_cpus(log, cpus:)
      executors = log.scan(EXECUTORS)
      raise Error, 'no runtime logged its executors' if executors.size < 2

      space, count = executors.find { |_space, schedulers| Integer(schedulers, 10) > cpus }
      raise Error, "space #{space} started #{count} schedulers on the cell's #{cpus} CPUs" if space
    end

    # The keyboard cell's prelude at the system's Erlang shell (the module's comment): the
    # arm's answer at the display domain, tagged usb_kiosk. A failed call answers its
    # failure, which shows no stage.
    def kiosk_line = [
      "KiArmed=try erpc:call(#{UsbBoot::DISPLAY_NODE},fun()->#{KIOSK_ARM} end,#{KIOSK_SECONDS * 1000}) " \
      'catch KiC:KiR->{KiC,KiR} end',
      'io:format("~0kp~n",[{usb_kiosk,KiArmed}])'
    ].join(',').concat(".\r").freeze

    # The keyboard cell's second line, typed once the key has been sent: what the display's
    # two tracers saw, tagged usb_typed.
    def keyboard_typed_line =
      UsbBoot.calls_line('usb_typed', [[UsbBoot::DISPLAY_NODE, UsbBoot.typed_body], [UsbBoot::DISPLAY_NODE, KEYBOARD_TYPED]])

    # Types the key as UsbBoot.type_key does, to the display's console, where the usb-kbd is
    # bound, through the QMP socket at socket.
    def keyboard_sends(socket) =
      UsbBoot.qmp(socket) { |client| UsbBoot::TYPED.each { |events| client.input_events(events, device: QemuPlan::DISPLAY_ID) } }

    # The keyboard cell's points from the command shell on: UsbBoot.first_key's, with
    # kiosk_line its prelude, the usb suite's first line for the one keyboard and
    # keyboard_typed_line, the key typed by keyboard_sends through the QMP socket at
    # socket. Every stage an answer shows passed goes through side, by its own name, and
    # each answer's text through note.
    def keyboard_points(shell, socket:, side:, note:)
      prelude = UsbBoot::Prelude.new(tag: 'usb_kiosk', line: kiosk_line, seconds: KIOSK_SECONDS)
      UsbBoot.first_key([shell], socket: socket, sides: KEYBOARD_STAGES.to_h { |stage| [stage, stage] }, side: side,
                                 note: note, next_line: '', prelude: prelude, sends: method(:keyboard_sends),
                                 first: UsbBoot.line(devices: KEYBOARD_PLUGS.size), typed: keyboard_typed_line,
                                 typed_seconds: KEYBOARD_TYPED_SECONDS)
    end

    # The points of a cell that checks its boot at the command shell alone: shell, the
    # production checkpoints' last, verified by the block.
    def at_shell(shell, &check) = [shell.merge(verify: ->(_text) { check.call }).freeze]

    # The first cell's points from the command shell on: the shell's, verified by the
    # block, which types APP_STATUS, and the row's answer, checked whole in the serial log
    # at serial.
    def shown_points(shell, serial:, &check)
      [shell.merge(verify: ->(_text) { check.call }, type: APP_STATUS).freeze,
       { name: 'app-status', pattern: APP_STATUS_ENDS, seconds: APP_STATUS_SECONDS,
         verify: ->(_line) { check_app_status(serial: serial) } }.freeze]
    end

    # The answer to APP_STATUS in the serial log at serial, the text after the command's
    # last echo, against APP_STATUS_SHOWN.
    def check_app_status(serial:)
      log = File.binread(serial).b
      answer = log[(log.rindex(APP_STATUS.chomp("\r")) || 0)..]
      return if answer.match?(APP_STATUS_SHOWN)

      raise Error, "/proc/apps/#{NAME}/status does not show the row running with its domain and ends; see #{serial}"
    end

    # The front cell's points from the command shell on, over the serial log at serial,
    # the QMP socket and the cell's directory. At the shell: the dashboard as check_shown
    # finds it, with the minute after the one it matched drawn, then FRONT_START typed. At
    # the program's first frame: its two screenshots (check_front) against the reference
    # the dashboard matched and its next minute's, then FRONT_KILL typed. At the kill's
    # echo: the screen is one of those two again, within FRONT_WAIT_SECONDS. dashboard,
    # those two references' names, is set by the first verify and read by the later two,
    # which the checkpoints run after it.
    def front_points(shell, serial:, socket:, directory:, draw:, build_date:)
      dashboard = nil
      shown = lambda do |_text|
        before = check_shown(serial: serial, socket: socket, directory: directory, draw: draw, build_date: build_date,
                             ahead: 1)
        index = Array.new(2) { |each| minute_name(each) }.index(before)
        dashboard = [before, minute_name(index + 1)]
      end
      drawing = ->(_text) { check_front(socket: socket, references: directory, dashboard: dashboard) }
      killed = lambda do |_text|
        DisplayDomain.await_screen(socket: socket, references: directory, names: dashboard, wait_seconds: FRONT_WAIT_SECONDS)
      end
      [shell.merge(verify: shown, type: FRONT_START).freeze,
       { name: 'front-drawing', pattern: FRONT_DRAWING, verify: drawing, type: FRONT_KILL,
         seconds: FRONT_LINE_SECONDS + FRONT_WAIT_SECONDS + FRONT_GAP_SECONDS }.freeze,
       { name: 'front-killed', pattern: FRONT_KILLED, verify: killed, seconds: FRONT_LINE_SECONDS + FRONT_WAIT_SECONDS }.freeze]
    end

    # The checks of the front program's screen through the QMP socket: a screenshot that
    # is none of the dashboard references in references, within FRONT_WAIT_SECONDS, and a
    # second one FRONT_GAP_SECONDS later that is none of them either and differs from the
    # first, so the program's window is shown and its frames reach the screen. Each
    # screenshot is kept in the socket's directory as front-0.ppm and front-1.ppm.
    def check_front(socket:, references:, dashboard:)
      wanted = dashboard.map { |name| ScreenReference.load(references, name) }
      shown = ->(image) { wanted.any? { |reference| ScreenReference.matches?(image, reference) } }
      client = Qmp.connect(socket)
      screen = ->(index) { client.screendump_image(File.join(File.dirname(socket), "front-#{index}.ppm")) }
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + FRONT_WAIT_SECONDS
      first = screen.call(0)
      while shown.call(first)
        raise Error, "the program's window was not shown: the screen stayed the dashboard's for #{FRONT_WAIT_SECONDS} s" if
          Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep DisplayDomain::POLL_SECONDS
        first = screen.call(0)
      end
      sleep FRONT_GAP_SECONDS
      second = screen.call(1)
      raise Error, "the screen was the dashboard's again #{FRONT_GAP_SECONDS} s after the program's frame" if shown.call(second)
      raise Error, "the program's screen did not change in #{FRONT_GAP_SECONDS} s (digest #{first.digest})" if
        second.digest == first.digest
    ensure
      client&.close
    end

    # The checks of the quotes cell's boot once the command shell is up: the serial log at
    # serial shows each of lines (QuotesFixture.fresh_lines and QUOTES_TOO_BIG) within
    # QUOTES_SECONDS; a failure names the lines missing and the last quotes lines seen.
    def check_quotes(serial:, lines:)
      log = DisplayDomain.await_log(serial, wait_seconds: QUOTES_SECONDS) { |text| lines.all? { |line| text.include?(line) } }
      missing = lines.reject { |line| log.include?(line) }
      return if missing.empty?

      raise Error, "the quotes showed no #{missing.join('; ')}; last: #{log.scan(QUOTE_LINE).last(6).join('; ')}"
    end

    # The checks of the altered package's boot: admitted by its row, refused at the mount,
    # and nothing of the app ran. An altered image mounted or shown is the failure the cell
    # exists for, a hash check that let a changed image through, and its message says so
    # whenever the log shows it, before any other.
    def check_altered(serial:)
      log = DisplayDomain.await_log(serial, wait_seconds: REFUSED_SECONDS) { |text| text.match?(UNVERIFIED) }
      if log.match?(UNVERIFIED)
        log = DisplayDomain.await_log(serial, wait_seconds: SETTLE_SECONDS) { |text| text.match?(MOUNTED) || text.match?(SHOWN) }
      end
      raise Error, "the altered image's hash check let it through: its session mounted /app" if log.match?(MOUNTED)
      raise Error, "the altered image's hash check let it through: it showed the dashboard" if log.match?(SHOWN)
      raise Error, 'the system did not admit the altered package by its row' unless log.match?(ADMITTED)
      raise Error, 'the altered image was not refused at its mount' unless log.match?(UNVERIFIED)
    end

    class Run
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), qemu: 'qemu-system-aarch64',
                     platform: Platform.development(root))
        @root = File.expand_path(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @qemu = qemu
        # The kiosk boots the board's own manifest, so its machine is the record's own.
        @machine = ProductionImage::Machine.development(platform)
        @manifest = platform.manifest_source(@root)
        @notes = []
      end

      # Why each failed cell failed.
      def notes = @notes.dup.freeze

      # Packs the package once (ImageApps.packed_kiosk), then an image of it and one of its
      # altered copy, and boots each at one CPU, the altered cell whatever the first found,
      # then the quotes cell, the keyboard cell, the front cell, the runtime cell, the svc cell, the
      # data cell and the band cell, whose packages are packed over the kiosk's SDK. Returns
      # { "hvf-1cpu" => 'passed', "hvf-1cpu-altered" => 'passed', "hvf-1cpu-quotes" => 'passed',
      # "hvf-1cpu-keyboard" => 'passed', "hvf-1cpu-front" => 'passed', "hvf-1cpu-runtime" => 'passed',
      # "hvf-1cpu-svc" => 'passed', "hvf-1cpu-data" => 'passed', "hvf-1cpu-band" => 'passed' }, a cell
      # that failed 'failed' with its reason in
      # notes. trusted false seeds the quotes cell: its store trusts another root; front
      # false seeds the front cell: root's display grant has no front.
      def call(jobs: 4, build: true, trusted: true, front: true)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/kiosk'))
        kiosk_directory, altered_directory = %w[kiosk altered].map { |name| FileUtils.mkdir_p(File.join(work, name)).first }
        kiosk = ImageApps.packed_kiosk(kiosk_directory, root: @root, runner: @runner, compiler: @compiler, linker: @linker)
        package = kiosk.package
        draw = drawing(app: kiosk.app, sdk: kiosk.sdk)
        draw.call(WARM_MINUTE)
        shown = { 'hvf-1cpu' => package, "hvf-1cpu#{ALTERED}" => Kiosk.altered(package, directory: altered_directory) }
                .to_h { |cell, packed| [cell, status(cell) { shown_boot(cell, packed, fiasco, work, draw: draw) }] }
        quotes, fronted, runtime, svc, keyboard, appdata = [QUOTES, FRONT, RUNTIME, SVC, KEYBOARD, DATA]
                                                           .map { |suffix| "hvf-1cpu#{suffix}" }
        shown.merge(quotes => status(quotes) { quotes_boot(quotes, package, fiasco, work, trusted: trusted) },
                    keyboard => status(keyboard) { keyboard_boot(keyboard, package, fiasco, work) },
                    fronted => status(fronted) { front_boot(fronted, package, fiasco, work, draw: draw, front: front) },
                    runtime => status(runtime) { runtime_boot(runtime, fiasco, work, sdk: kiosk.sdk) },
                    svc => status(svc) { svc_boot(svc, fiasco, work, sdk: kiosk.sdk) },
                    appdata => status(appdata) { data_boot(appdata, fiasco, work, sdk: kiosk.sdk) },
                    **band_cells(fiasco, work, sdk: kiosk.sdk))
      end

      # The band cells alone, in a work directory of their own over an SDK exported there,
      # as { "hvf-1cpu-band" => 'passed' }, a cell that
      # failed 'failed' with its reason in notes.
      def band(jobs: 4, build: true)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/kiosk-band'))
        sdk = ImageApps.exported_sdk(FileUtils.mkdir_p(File.join(work, 'sdk')).first, root: @root, runner: @runner,
                                                                                       compiler: @compiler, linker: @linker)
        band_cells(fiasco, work, sdk: sdk)
      end

      # The runtime cell alone, in a work directory of its own over an SDK it exports there,
      # as { "hvf-1cpu-runtime" => 'passed' } or 'failed' with its reason in notes: the boot
      # a seeded tree takes (the module's comment) without the kiosk's other cells.
      def runtime(jobs: 4, build: true)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/kiosk-runtime'))
        sdk = ImageApps.exported_sdk(FileUtils.mkdir_p(File.join(work, 'sdk')).first, root: @root, runner: @runner,
                                                                                       compiler: @compiler, linker: @linker)
        cell = "hvf-1cpu#{RUNTIME}"
        { cell => status(cell) { runtime_boot(cell, fiasco, work, sdk: sdk) } }
      end

      # The svc cell alone, in a work directory of its own over an SDK it exports there, as
      # { "hvf-1cpu-svc" => 'passed' } or 'failed' with its reason in notes: the boot a
      # seeded tree takes (the module's comment) without the kiosk's other cells.
      def svc(jobs: 4, build: true)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/kiosk-svc'))
        sdk = ImageApps.exported_sdk(FileUtils.mkdir_p(File.join(work, 'sdk')).first, root: @root, runner: @runner,
                                                                                       compiler: @compiler, linker: @linker)
        cell = "hvf-1cpu#{SVC}"
        { cell => status(cell) { svc_boot(cell, fiasco, work, sdk: sdk) } }
      end

      # The keyboard cell alone, as { "hvf-1cpu-keyboard" => 'passed' } or 'failed' with its
      # reason in notes: the boot a seeded tree takes (the module's comment) without the
      # kiosk's other cells.
      def keyboard(jobs: 4, build: true)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/kiosk-keyboard'))
        package = ImageApps.packed_kiosk(FileUtils.mkdir_p(File.join(work, 'kiosk')).first, root: @root, runner: @runner,
                                                                                           compiler: @compiler, linker: @linker).package
        cell = "hvf-1cpu#{KEYBOARD}"
        { cell => status(cell) { keyboard_boot(cell, package, fiasco, work) } }
      end

      # The data cell alone, in a work directory of its own over an SDK it exports there, as
      # { "hvf-1cpu-data" => 'passed' } or 'failed' with its reason in notes: the boot a
      # seeded tree takes (the module's comment) without the kiosk's other cells.
      def data(jobs: 4, build: true)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/kiosk-data'))
        sdk = ImageApps.exported_sdk(FileUtils.mkdir_p(File.join(work, 'sdk')).first, root: @root, runner: @runner,
                                                                                       compiler: @compiler, linker: @linker)
        cell = "hvf-1cpu#{DATA}"
        { cell => status(cell) { data_boot(cell, fiasco, work, sdk: sdk) } }
      end

      # The soak on QEMU (docs/design-platforms.md, "On QEMU"): the quotes cell's image with
      # the clone's development login key, booted on a fresh data medium with the SSH
      # forward beside the quotes relay, the fixture answering SOAK_ANSWERS. points is
      # given the command shell's checkpoint, the development login key, the host's port of
      # the SSH forward, the boot's slot image, its serial log's path, its QMP socket and each quote's
      # expected last state (SOAK_STATES), and answers the points from the shell on (Soak.qemu_points).
      # leak boots the leaking fixture (Kiosk.leaking) instead, in a work directory of its
      # own, so the two soaks can run side by side.
      def soak(jobs: 4, build: true, leak: false, &points)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        work = ProductionImage.clear_directory(root: @root, path: File.join(@root, leak ? 'build/kiosk-soak-leak' : 'build/kiosk-soak'))
        kiosk = ImageApps.packed_kiosk(FileUtils.mkdir_p(File.join(work, 'kiosk')).first, root: @root, runner: @runner,
                                       compiler: @compiler, linker: @linker, seed: leak ? Kiosk.method(:leaking) : nil)
        key = DevKey.ensure(directory: DevKey.directory(root: @root, runner: @runner), runner: @runner)
        forward = QemuPlan::Forward.new(host: NetDevice.free_tcp_port, guest: DevKey::PORT)
        quotes_boot("hvf-1cpu#{QUOTES}", kiosk.package, fiasco, work, answers: SOAK_ANSWERS, login_key: key.public_line,
                                                                      forward: forward) do |shell, serial, socket, directory|
          points.call(shell, key: key, port: forward.host, image: File.join(directory, 'slot.boot'), serial_log: serial,
                             socket: socket, quotes: SOAK_STATES)
        end
      end

      private

      # 'passed' once the cell's block returns; 'failed' when it raises, its reason noted.
      def status(cell)
        yield
        'passed'
      rescue Error => e
        @notes << "#{cell}: #{e.message}"
        'failed'
      end

      # The dashboard's boot: its screen and its minute against the build date, then its
      # row at /proc/apps, or for the altered cell its refusal.
      def shown_boot(cell, package, fiasco, work, draw:)
        build_date = self.build_date
        boot(cell, [package], fiasco, work) do |shell, serial, socket, directory|
          if cell.end_with?(ALTERED)
            Kiosk.at_shell(shell) { Kiosk.check_altered(serial: serial) }
          else
            Kiosk.shown_points(shell, serial: serial) do
              Kiosk.check_shown(serial: serial, socket: socket, directory: directory, draw: draw, build_date: build_date)
            end
          end
        end
      end

      # The image's commit time, which the dashboard's minute must not precede.
      def build_date
        revision = SourceRevision.read(root: @root, runner: @runner)
        raise Error, 'the kiosk cell needs a git checkout: its clock check reads the build date' unless revision

        revision.committed_at
      end

      # The keyboard cell's boot, with KEYBOARD_PLUGS on qemu-xhci, its points
      # Kiosk.keyboard_points; it fails unless every stage of KEYBOARD_STAGES passed.
      def keyboard_boot(cell, package, fiasco, work)
        seen = []
        boot(cell, [package], fiasco, work, usb: KEYBOARD_PLUGS) do |shell, _serial, socket, _directory|
          Kiosk.keyboard_points(shell, socket: socket, side: ->(stage) { seen << stage },
                                       note: ->(text) { @notes << "#{cell}: #{text}" })
        end
        missing = KEYBOARD_STAGES - seen
        raise Error, "the keyboard cell's stages #{missing.join(', ')} did not pass (each answer is in the notes)" unless missing.empty?
      end

      # The front cell's boot, its image adding FRONT_PROGRAM (added_program), its points
      # Kiosk.front_points; front false boots it under root's display grant without front.
      def front_boot(cell, package, fiasco, work, draw:, front:)
        build_date = self.build_date
        manifest = front ? @manifest : Manifest::Edit.without_parameter(@manifest, record: FRONT_GRANT, key: 'front')
        kind = ProductionImage::MediumKind.test(test_programs: added_program(fiasco, work, name: FRONT_PROGRAM, source: FRONT_SOURCE))
        boot(cell, [package], fiasco, work, manifest: manifest, kind: kind) do |shell, serial, socket, directory|
          Kiosk.front_points(shell, serial: serial, socket: socket, directory: directory, draw: draw, build_date: build_date)
        end
      end

      # The test program name, built from source with the program layer over musl's libc.a,
      # the one the runtime images link, at task.ld's fixed addresses, into
      # work/name, as a file of the domain release's bin/, as the display domain suite adds
      # its probe (DisplayDomain::Run#probe).
      def added_program(fiasco, work, name:, source:)
        Generated.ensure(root: @root)
        libc = NativeRuntime.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, fiasco: fiasco,
                                 platform: @machine.platform).build.libc
        native = NativeRoot.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, platform: @machine.platform,
                                fiasco: fiasco)
        program = native.build_task_receipted(name: name, sources: [*NativeRoot::PROGRAM, source], directory: File.join(work, name),
                                              archives: [libc, CompilerRt.archive(root: @root, runner: @runner, compiler: @compiler)])
        codec = ABI::Codec.new(ABI::Generator.plan(root: @root).schema)
        ProductionImage::Added.new(entries: [ProductionImage.program_entry(name, program, codec: codec)].freeze,
                                   inputs: program.fetch(:inputs), imports: {}.freeze)
      end

      # The runtime cell's boot: RUNTIME_APPS each made into an app directory
      # (Kiosk.fixture_app) and packed over sdk, sealed by the published package key as
      # ImageApps.packed seals the kiosk, both enabled, on a test image whose domain release
      # adds RUNTIME_PROBE (added_program), and both sessions' lines checked from the shell
      # on (Kiosk.check_runtime).
      def runtime_boot(cell, fiasco, work, sdk:)
        directory = FileUtils.mkdir_p(File.join(work, "#{cell}-apps")).first
        apps = RUNTIME_APPS.map { |app| Kiosk.fixture_app(app, fixture: RUNTIME_FIXTURE, work: directory, root: @root) }
        packages = ImageApps.gather(apps, into: FileUtils.mkdir_p(File.join(directory, 'packages')).first, sdk: sdk,
                                          signer: PackageKey.published, runner: @runner, root: @root, compiler: @compiler)
        kind = ProductionImage::MediumKind.test(test_programs: added_program(fiasco, directory, name: RUNTIME_PROBE,
                                                                                               source: RUNTIME_PROBE_SOURCE))
        boot(cell, packages, fiasco, work, kind: kind) do |shell, serial, _socket, _directory|
          Kiosk.at_shell(shell) { Kiosk.check_runtime(serial: serial) }
        end
      end

      # The svc cell's boot: SVC_APPS each made into an app directory (Kiosk.fixture_app)
      # and packed over sdk as the runtime cell's are, both enabled, on the development
      # medium, and the tree read and commanded from root's session (Kiosk.svc_points).
      def svc_boot(cell, fiasco, work, sdk:)
        directory = FileUtils.mkdir_p(File.join(work, "#{cell}-apps")).first
        apps = SVC_APPS.map { |app| Kiosk.fixture_app(app, fixture: SVC_FIXTURE, work: directory, root: @root) }
        packages = ImageApps.gather(apps, into: FileUtils.mkdir_p(File.join(directory, 'packages')).first, sdk: sdk,
                                          signer: PackageKey.published, runner: @runner, root: @root, compiler: @compiler)
        boot(cell, packages, fiasco, work) { |shell, serial, _socket, _directory| Kiosk.svc_points(shell, serial: serial) }
      end

      # The band cell, one boot at each of BAND_CPUS: BAND_APP made into an app directory
      # (Kiosk.fixture_app) and packed over sdk as the runtime cell's are, installed and not
      # enabled, on the development medium, and root's work measured from its Erlang shell
      # (Kiosk.band_points).
      def band_cells(fiasco, work, sdk:)
        BAND_CPUS.to_h do |cpus|
          cell = "hvf-#{cpus}cpu#{BAND}"
          [cell, status(cell) { band_boot(cell, fiasco, work, sdk: sdk, cpus: cpus) }]
        end
      end

      def band_boot(cell, fiasco, work, sdk:, cpus:)
        directory = FileUtils.mkdir_p(File.join(work, "#{cell}-apps")).first
        app = Kiosk.fixture_app(BAND_APP, fixture: BAND_FIXTURE, work: directory, root: @root)
        packages = ImageApps.gather([app], into: FileUtils.mkdir_p(File.join(directory, 'packages')).first, sdk: sdk,
                                           signer: PackageKey.published, runner: @runner, root: @root, compiler: @compiler)
        boot(cell, packages, fiasco, work, cpus: cpus, enable: []) { |shell, *| Kiosk.band_points(shell) }
      end

      # The data cell's boot: DATA_APPS packed over sdk, both enabled (Kiosk.data_points).
      def data_boot(cell, fiasco, work, sdk:)
        directory = FileUtils.mkdir_p(File.join(work, "#{cell}-apps")).first
        apps = DATA_APPS.map { |app| Kiosk.fixture_app(app, fixture: DATA_FIXTURE, work: directory, root: @root) }
        packages = ImageApps.gather(apps, into: FileUtils.mkdir_p(File.join(directory, 'packages')).first, sdk: sdk,
                                          signer: PackageKey.published, runner: @runner, root: @root, compiler: @compiler)
        boot(cell, packages, fiasco, work) { |shell, serial, _socket, _directory| Kiosk.data_points(shell, serial: serial) }
      end

      # The quotes cell's boot against the fixture answering answers, its root in the
      # image's store unless trusted is false, when the store takes another root in its
      # place; with login_key and the relay's forward when given (the soak's). The block
      # answers the points from the shell on, as boot's does, by default the quotes
      # cell's check of every quote's lines.
      def quotes_boot(cell, package, fiasco, work, trusted: true, answers: QUOTES_ANSWERS, login_key: nil, forward: nil, &points)
        roots = FileUtils.mkdir_p(File.join(work, "#{cell}-roots")).first
        context = QuotesFixture.chain(File.join(roots, 'fixture.pem'))
        QuotesFixture.chain(File.join(roots, 'other.pem')) unless trusted
        server = QuotesFixture::Server.new(context: context, answers: answers)
        points ||= lambda do |shell, serial, _socket, _directory|
          Kiosk.at_shell(shell) do
            Kiosk.check_quotes(serial: serial, lines: trusted ? [QUOTES_TOO_BIG, *QuotesFixture.fresh_lines] : QuotesFixture.refused_lines)
          end
        end
        begin
          relay = QemuPlan::Relay.new(network: QUOTES_NETWORK, address: QUOTES_ADDRESS, port: QUOTES_PORT, relay_port: server.start.port,
                                      forward: forward)
          root = TrustStore::TestRoot.new(path: File.join(roots, trusted ? 'fixture.pem' : 'other.pem'), source: File.join(@root, FIXTURE))
          kind = ProductionImage::MediumKind.test(test_roots: [root])
          boot(cell, [package], fiasco, work, kind: kind, nic: relay, login_key: login_key, &points)
        rescue Error => e
          raise Error, "#{e.message} (fixture requests: #{server.requests})"
        ensure
          server.stop
        end
      end

      # Boots packages, those enable names enabled (by default every one), on the image's
      # release medium at cpus CPUs under HVF, built from
      # manifest, with nic and root's login key login_key (DevKey::Pair#public_line) when given, as a medium of kind (ProductionImage::MediumKind):
      # the development medium, or a test medium whose trust store adds its roots or whose
      # domain release adds its programs. The block is given the command shell's
      # checkpoint, its wait raised for the longest cell's checks, with the serial log's
      # path, the QMP socket and the cell's directory, and answers the points from the
      # shell on. usb, when not empty, is the devices on a qemu-xhci at the manifest's xhci
      # slot (PcieDomain.xhci), which share the display's QMP socket.
      def boot(cell, packages, fiasco, work, manifest: @manifest, kind: ProductionImage::MediumKind.development, nic: nil,
               login_key: nil, usb: [], cpus: CPUS, enable: packages.map(&:name), &points)
        directory = OutputDirectory.prepare(root: @root, mode: 0o700, path: File.join(work, cell))
        production = ProductionImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, machine: @machine,
                                         fiasco: fiasco, login_key: login_key)
        apps = ImageApps.plan(packages, enable: enable, signers: [], local: false)
        built, written = production.build_medium(directory: File.join(directory, 'image'), manifest_source: manifest, apps: apps,
                                                 kind: kind)
        socket = File.join(directory, 'qmp.sock')
        display = QemuPlan::Display.new(qmp_socket: socket)
        slot = MediumBoot.slot(written, built: built, runner: @runner, qemu: @qemu, machine: @machine, cpus: cpus, directory: directory,
                                        display: display)
        pcie = unless usb.empty?
                 QemuPlan::Pcie.new(qmp_socket: socket, functions: { PcieDomain.xhci(@machine.platform).slot => 'qemu-xhci' },
                                    usb: usb)
               end
        Qemu.new(root: @root, runner: @runner, program: @qemu)
            .run(platform: @machine.platform, accel: 'hvf', cpus: cpus, image: slot.image, memory_mib: @machine.memory_mib,
                 directory: File.join(directory, 'boot'), display: display, pcie: pcie, dtb: slot.tree, disks: slot.disks, nic: nic,
                 checkpoints: checkpoints(built, slot.choice, manifest: manifest, cpus: cpus) { |shell| points.call(shell, File.join(directory, 'boot', 'serial.log'), socket, directory) })
      end

      # The production checkpoints of manifest, a test image's when built is one, with the
      # boot value's after the image's identity, and from the command shell on the points
      # the block answers for the shell's checkpoint, its wait raised for the longest cell's
      # checks there.
      def checkpoints(built, choice, manifest:, cpus:)
        points = ProductionImage::Run.checkpoints(built, root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: cpus,
                                                  manifest_source: manifest, memory_mib: @machine.memory_mib,
                                                  test_image: built.test_code)
        at = points.index { |point| point.fetch(:name) == 'image-identity' }
        raise Error, 'the production checkpoints name no image-identity' unless at
        raise Error, 'the production checkpoints do not end at the shell' unless points.last.fetch(:name) == 'release-shell'

        shell = points.last
        waits = [SHOWN_SECONDS + (DRAW_SECONDS * 3) + DisplayDomain::WAIT_SECONDS,
                 REFUSED_SECONDS + SETTLE_SECONDS, QUOTES_SECONDS, RUNTIME_SECONDS, BAND_SECONDS]
        [*points[0..at], MediumBoot.boot_value_checkpoint(choice), *points[(at + 1)...-1],
         *yield(shell.merge(seconds: shell.fetch(:seconds) + waits.max).freeze)]
      end

      # The dashboard at app as a function from a minute to the picture the host's
      # erx-lvgl draws of it over sdk, on the SDK's emulator (DashboardScreen).
      def drawing(app:, sdk:)
        ->(minute) { DashboardScreen.picture(minute, app: app, sdk: sdk, runner: @runner, reason: OFFLINE_REASON) }
      end
    end
  end
end
