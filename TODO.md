# TODO

Open work outside the roadmap in [docs/plan.md](docs/plan.md). Each item has
a `[Severity]` tag and a component pointer. When an item is closed, delete
it; git history is the record of completed work.

This file is the index. The items live in one `docs/todo-<subsystem>.md` per
subsystem, so that branches working on different subsystems never share a
file. Each of those files keeps the five categories below as its own
headings, so a security residual stays visibly a security residual. An item
goes to the document of the subsystem its component pointer names.

## Major initiatives

* [Medium] grants (`tools/lib/erx/manifest.rb`, `erlang/apps/erx_domain/`, `erlang/apps/erx/src/erx_ns.erl`): the code states who holds a service in six forms (facet rows, `WELL_KNOWN`'s derived rows and grantee kinds, the apps row's `services` and `gatt`, the packed apps fields, `code_objects_row/0`, `erx_ns:place/1`); every app reads every package (the app template's `rx` rows of `installed/` and the whole `system` tree, `manifest.rb:621-631`); each limits record's `connections` quota is written by hand and checked against the build's count; files rows restate their interface's quantities, two of which (`reductions`, `period_ns`) bind no grant; and a system-domain tree service's grants end for good when its supervisor ends (`erx_domain_srv.erl:1499-1500`). docs/design-grants.md replaces them with `grant` and `offer` lines of each service's row, one record per grant, and an app's grant of its own package file. Planned in docs/plan.md, "Grant work", after package 3 of docs/design-file-requests.md; the design documents that still say "facet row" for a grant are brought to the lines by its step 4.
* [Medium] device NIF, `erx_device:post_frame/4,5` (`otp/erts/emulator/nifs/erxos/erx_device_nif.c`, `erx_device.c`): built on the split ring only, and checked on the host only by the core's counting harness (`test/fixtures/erx_device_dma_harness.c`, "post frames", whose fill is the harness's own); the NIF's walk of a frame's terms, its delayed finish and its cut are checked end to end only by the network QEMU suite's TCP transfer. The design's byte-for-byte check of a frame against `erx_net_frame:finish/1` and `cut/1` (docs/design-runtime.md, the per-byte table's `post_frame/5` row) is not built. GENET's register ring refuses a frame piece (`badarg`), so its transmit burst (32 frames as 32 status stores and one producer index write, docs/design-device-dma.md, Verification, "One doorbell per publication") is not built, and `erx_genet:transmit/2` posts a frame a call through `erx_net_driver:transmit_each/3` with `finish` `none`.
* [Medium] virtio-net, `transmit/2`'s prefix accounting (`erlang/apps/erx_net/erxos/erx_virtio_net.erl`, `plan/2`, `taken/4`): no host test pins how many frames a burst takes and which drops it names when drops sit between posts, the post answers fewer or `full`; the module needs the generated headers, so a host EUnit test of `taken/4` needs a build step for it.
* [Low] device NIF, a post of many after its first request (`otp/erts/emulator/nifs/erxos/erx_device.c`, `split_ring_post_many`): only the core's bug verdict breaks the ring, so a refusal added to `erx_split_ring_post` later would leave decided chains held and unpublished on a ring that is not broken; and every request is checked twice, once in the first pass and again inside `erx_split_ring_post`. A decide step that takes checked pieces and cannot refuse them would make both hold by construction.
* [Runtime](docs/todo-runtime.md#major-initiatives): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  1 item (1 Medium).
* [erXos's kernel](docs/todo-kernel.md#major-initiatives): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  1 item (1 High).
* [Fiasco](docs/todo-fiasco.md#major-initiatives): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  35 items (14 High, 17 Medium, 4 Low).
* [liberx and the ABI](docs/todo-liberx.md#major-initiatives): liberx and its program layer, the ABI and its generators, the domain library.
  8 items (4 Medium, 4 Low).
* [Network](docs/todo-network.md#major-initiatives): the network stack (`erx_net`), WiFi and HTTPS clients.
  1 item (1 High).
* [Shell and programs](docs/todo-shell.md#major-initiatives): the command shell (rc), programs, the console line and the terminal.
  2 items (2 High).
* [Apps and the start service](docs/todo-apps.md#major-initiatives): applications and packages, the demo apps.
  23 items (6 High, 12 Medium, 5 Low).
* [Storage](docs/todo-storage.md#major-initiatives): storage: file systems, the storage domain, file clients, the object store, the image tree.
  10 items (2 High, 8 Low).
* [Display and desktop](docs/todo-display.md#major-initiatives): the display stack, the window system, the desktop and LVGL in apps.
  1 item (1 Medium).
* [Inspection and logging](docs/todo-inspection.md#major-initiatives): the inspector, /proc, logging and the live tree.
  1 item (1 Low).
* [Build, tooling and tests](docs/todo-build.md#major-initiatives): the build, the host tools, the test harnesses and the gates.
  42 items (2 High, 28 Medium, 12 Low).

## Stopgap replacements

* [Runtime](docs/todo-runtime.md#stopgap-replacements): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  52 items (24 Medium, 28 Low).
* [erXos's kernel](docs/todo-kernel.md#stopgap-replacements): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  14 items (1 High, 12 Medium, 1 Low).
* [Fiasco](docs/todo-fiasco.md#stopgap-replacements): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  54 items (1 High, 21 Medium, 32 Low).
* [liberx and the ABI](docs/todo-liberx.md#stopgap-replacements): liberx and its program layer, the ABI and its generators, the domain library.
  21 items (10 Medium, 11 Low).
* [Domains and the system manifest](docs/todo-domains.md#stopgap-replacements): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  20 items (15 Medium, 5 Low).
* [Network](docs/todo-network.md#stopgap-replacements): the network stack (`erx_net`), WiFi and HTTPS clients.
  2 items (2 Medium).
* [Drivers and platforms](docs/todo-drivers.md#stopgap-replacements): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, the platforms and boards.
  49 items (29 Medium, 20 Low).
* [Shell and programs](docs/todo-shell.md#stopgap-replacements): the command shell (rc), programs, the console line and the terminal.
  4 items (1 Medium, 3 Low).
* [Apps and the start service](docs/todo-apps.md#stopgap-replacements): applications and packages, the demo apps.
  17 items (1 High, 7 Medium, 9 Low).
* [Storage](docs/todo-storage.md#stopgap-replacements): storage: file systems, the storage domain, file clients, the object store, the image tree.
  6 items (2 Medium, 4 Low).
* [Display and desktop](docs/todo-display.md#stopgap-replacements): the display stack, the window system, the desktop and LVGL in apps.
  49 items (1 High, 23 Medium, 25 Low).
* [Inspection and logging](docs/todo-inspection.md#stopgap-replacements): the inspector, /proc, logging and the live tree.
  3 items (2 Medium, 1 Low).
* [Web client and host link](docs/todo-web.md#stopgap-replacements): the web client and the host tool's web server.
  21 items (9 Medium, 12 Low).
* [Build, tooling and tests](docs/todo-build.md#stopgap-replacements): the build, the host tools, the test harnesses and the gates.
  47 items (24 Medium, 23 Low).

## Bugs by subsystem

* [High] Fetch, the 9front pin (deps.lock, id `9front`): its URL,
  `https://github.com/9front/9front/archive/2859ae04...tar.gz`, answers 404, and so does
  `https://github.com/9front/9front` itself, so `make fetch` on a clean clone stops at
  `9front: curl failed` and the getting-started steps cannot be followed without another
  checkout's `build/downloads`. The pin needs a live official source for the same commit and
  SHA-256 (libmemdraw and libdraw come from it).
* [Low] LLVM lookup (tools/lib/erx/fiasco.rb, tools/erx): `tools/erx setup` falls back to
  Homebrew's `opt/llvm/bin/clang` and `bin/ld.lld` when `ERX_CLANG` and `ERX_LLD` are unset,
  but `make pack` stops with `set ERX_CLANG to an installed LLVM clang`. One lookup, used by
  every command, would make the two agree.
* [Low] `ps` in `rc` (erlang/apps/erx_shell/src/erx_cmd_ps.erl): the COMMAND column of the
  console's group process prints its whole start term, a map of internal funs
  (`{group,{erx_shell,server,[{erx_shell_runner,#{... #Fun<erx_console.5...>}}]}}`), on one
  line far wider than the terminal; it should print a short name as for the other processes.

* [Low] CPU frequency host test, a seeded fault that passes under load
  (`test/host/erx_cpufreq_test.rb`, seed "the settled controls taken from the request: a set at
  every reading", caught by `clamp_is_settled_test` in `test/erlang/erx_cpufreq_tests.erl`): the
  seeded fault passed once in a full host run on a loaded host and was caught on a rerun. The case
  times its readings with a 100 ms sleep, the likely cause, not yet confirmed; it should wait on an
  event rather than a time.
* [Medium] erx_blk, the SD board probe (docs/design-storage.md, "The board probe"): the
  probe's code left the driver, and its steps the Pi 4's run did not take
  (docs/research-sd-board-probe.md) and the Pi 5's probe have no home. Their commands and
  writes must go through erx_blk_write's plan builders and the one write path; where the
  probe's code lives and what turns it on is a design question.
* [Medium] prim_file's rename of a top (otp/erts/preloaded/src/prim_file.erl, `erx_rename`):
  a rename whose source or destination is the top of a mount or a bind answers `ebusy`,
  the source's before its destination is resolved. docs/design-files.md, "Errors.",
  step 3, answers `exdev` once both paths are resolved: FreeBSD 15.1's
  `kern_renameat` has no `EBUSY`, which is `rmdir`'s and `unlink`'s. The cases
  'ns rename mount top' and 'ns rename bind top' of
  test/integration/runtime_prim_file_test.rb and the root case of
  test/integration/prim_file_compare.erl change with it.
* [Medium] File sender (erlang/apps/erx/src/erx_file_sender_core.erl, `held_again`, `admit`,
  `owner_done`): a record answered `held` that finds no free wait entry is queued in its
  peer's held queue without counting toward its owner, so when that was the owner's last
  record the sender stops monitoring it; if the owner then ends, the queued record is not
  answered `eio` until a wait entry frees or its caller cancels or ends. Counting queued
  held records in the owner's busy count, with a case where the domain's wait entries are
  all taken and the owner ends, closes it.
* [Medium] A shared tree takes its messages by exclusion (erlang/apps/erx_files/src/erx_fs.erl,
  `received/2`, `tree_message/2`): every bare message the owner does not recognise reaches the
  tree's handle_info/2, so a new owner message or a tree monitor colliding with the owner's
  goes to the wrong one. Tagged tree monitors and timers, and only tagged messages handed to
  the tree, make it hold by construction.
* [Medium] Design text behind the F2FS owner (docs/design-f2fs.md, "Processes and ownership" and
  the interface; docs/design-startup.md's data start; the book chapters citing them): they
  still describe the volume's holder process and the order mints, then holder; the order is
  the volume, the mints, then the mount (erx_storage_data:init/1), and each callback is a step
  of the volume on the shared tree.
* [Low] Shared-owner loose ends (erlang/apps/erx_files/src/erx_fs.erl, erx_fs_owner.erl): the
  `shared` field is both a word count and a flag and the base becomes `{ok, shared}`; grant/5's
  spec omits `{shared, _}`; a malformed root answer leaves its walk hold unreleased; the volume
  owner is not started `sensitive`; a `clean` a make_layout step asks for in the mount process is
  lost until the volume's next step.
* [Medium] F2FS owner tests still missing (test/erlang/erx_f2fs_volume_tests.erl): F2FS's
  counting rows of docs/design-file-requests.md over a stand-in device, beyond the
  one-message stat; and, on the media volume, a hold whose process ends and a refused
  hold (erx_media_volume:hold/2).
* [Medium] Media table holds per open (erlang/apps/erx_media/src/erx_media_volume.erl,
  `hold/2`): an open costs the table one hold, its walk's, which passes to the open,
  so a grant opening a single file again and again takes a hold per open, up to its
  `OPENS_MAX` (4096) opens, and when the table's size is below that it refuses every
  other grant's walks on that drive `enfile` until it closes. Bound a grant's holds
  on one table below the table's size, or charge repeated opens of one node by one
  grant once, and state it in docs/design-drives.md and docs/design-storage.md.
* [Low] /tmp walk hold (erlang/apps/erx_files/src/erx_ramfs_core.erl, the `walked` set and
  `forget/2`): every open holds its node by its own handle, so no record may rely on a
  walk's hold within its step; seed its removal and either find the case it guards or delete
  the walked set and `forget`. A hold also draws a version stamp through `step/2` that it never
  spends, and test/erlang/erx_fs_owner_test_tree.erl acts as a tree without declaring the
  behaviour, so the build does not check that it has `hold/2`.
* [Medium] Media volume keeper (erlang/apps/erx_media/src/erx_media_volume.erl, `handle_info` of
  `ERX_FS_WAIT`): the volume runs its kept reads and writes in mailbox order and ignores a flush, so
  an open's end waits for every request queued ahead of the flush, each up to its 40 s window
  deadline, not only for one begun, and a request not begun is never answered `eintr`
  (docs/design-file-requests.md, Trees). Keeping them in an `erx_fs_waits` set and running them
  one at a time from the volume's own queue, as erx_media_raw does, closes it.
* [Low] File owner (erlang/apps/erx_files/src/erx_fs_owner.erl): the state of an ending open is
  spread over five marks (`grant.ended`, `open.ending`, `domain.gone`, a row's `from = none`, an
  ended domain's `{ended, Key}` rows, which rewrites `waits` too). Keeping an ended domain's
  held rows in one table by alias would remove the rekeying.
* [Low] Bench sets on the Pi 4 (tools/lib/erx/l4re_board.rb, linux_board.rb): the card pins the device tree at
  128 MiB (`device_tree_address`), and only erXos's image build checks that its bootable file ends below it
  (`ProductionImage::Machine#check_single_file`). L4Re's `bootstrap.raw` and Linux's `kernel8.img` (whose
  header's `image_size`, BSS included, is the bound) are a few MiB and about 10 MiB, unchecked; a larger one
  would load over the tree or clear it. One check where every set's bootable is laid out would make it hold for all.
* [Low] Fiasco backend affinity (liberx/backend/fiasco/service.c,
  `erx_fiasco_thread_set_affinity_body`): no test sends a mask naming an online CPU outside
  the caller's domain's set. function_api's `case_affinity_refused` refuses only CPU 63,
  past every CPU, which a check against the online CPUs alone also refuses. A case in a
  test domain whose share is narrower than the board pins the domain-set contract of
  docs/design-runtime.md, "Affinity".
* [Medium] Platform records (tools/lib/erx/device_reach.rb, manifest.rb): a device row's
  shape is checked in two places that differ. `DeviceReach` skips a row whose base or size
  is not an address and compares the selector as the string `dt`, while
  `Manifest#device_window` refuses a non-Integer base but takes a negative one (the codec
  then refuses it) and accepts the selector as the codec's number, so a row written
  `"selector": 1` is placed but never proven, and `header_probe.rb` formats an unchecked
  base. One row reader that both call, normalizing the selector and checking base, size
  and line as u64 address ranges, removes both copies.
* [Medium] check-fuzz's Erlang drivers (tools/fuzz/erx_*.rb): the ones listed in
  tools/fuzz/unconverted.txt, each with its reason, do not plant their seeded faults at
  `%% erx-seed:` markers through `Erx::FuzzWarm.closure`. Two reasons are work: the
  drivers of codecs and validators generated from abi/ (a seed in generated text has
  no marker line in the tree, so the marker would have to come from the generator), and
  net_codec and net_input, whose erx_net sources and fetched msantos/pkt oracle the
  closure's source index does not cover. The C, Node and TypeScript targets compile no
  Erlang and stay as they are. `FuzzWarm.compile` stays public while the generated-target
  drivers call it. test/host/fuzz_seeds_test.rb refuses a new Erlang driver that is
  neither converted nor listed.
* [Low] rc.conf bound (erlang/apps/erx_starter/src/erx_start_table.erl): the
  rc_conf fuzz seeds guard ?ERX_START_RC_CONF_MAX at parse_rc_conf and at set's input
  and result, and erx_start_table_test.rb's seeded fault guards read_answered's; no
  test guards rc_conf_limit/0, the byte cap erx_starter_rc:read_file reads rc.conf
  with (erx_starter_rc.erl:113). A cap raised past the bound passes every test, since
  the table still refuses the longer text, so what is lost is only the read's memory
  bound. A seeded fault in erx_start_table_test.rb that raises it, caught by a test
  that the reader stops at the bound plus one byte, would guard it.
* [Low] erx-virtio-input-core fuzz (tools/fuzz/erx_virtio_input_core.rb): the wheel
  fault is caught as `out_of_bounds` or as `disagrees_with_reference`, by seed, since the
  target checks bounds each step and the reference only at the stream's end, so its seed
  takes both verdicts. Comparing each step's records with the reference's step would
  give it one and delete `in_bounds/1`.
* [Medium] erx_facet mint requests: the shape `{erx_origin, System, {erx_facet_mint, Tag,
  Service, Grantee, Principal, Limits}}` is parsed in seven places (erx_net_admit:mint/3,
  erx_driver_ctl, erx_winfs, erx_blk_drive, erx_sdio, erx_ble_facet, erx_session_line).
  One `erx_facet:mint_request/3`, in the module that owns the mint protocol, takes it;
  each mint keeps only its own checks (net's `counts` and port ranges).
* [Runtime](docs/todo-runtime.md#bugs-by-subsystem): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  199 items (2 High, 95 Medium, 102 Low).
* [erXos's kernel](docs/todo-kernel.md#bugs-by-subsystem): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  56 items (1 Critical, 1 High, 43 Medium, 11 Low).
* [Fiasco](docs/todo-fiasco.md#bugs-by-subsystem): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  74 items (1 High, 34 Medium, 39 Low).
* [liberx and the ABI](docs/todo-liberx.md#bugs-by-subsystem): liberx and its program layer, the ABI and its generators, the domain library.
  103 items (46 Medium, 57 Low).
* [Domains and the system manifest](docs/todo-domains.md#bugs-by-subsystem): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  67 items (1 High, 36 Medium, 30 Low).
* [Network](docs/todo-network.md#bugs-by-subsystem): the network stack (`erx_net`), WiFi and HTTPS clients.
  64 items (2 High, 29 Medium, 33 Low).
* [USB](docs/todo-usb.md#bugs-by-subsystem): the USB stack and its class drivers.
  42 items (16 Medium, 26 Low).
* [Bluetooth](docs/todo-bluetooth.md#bugs-by-subsystem): the Bluetooth host and controller, GATT and the security manager.
  22 items (7 Medium, 15 Low).
* [Drivers and platforms](docs/todo-drivers.md#bugs-by-subsystem): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, the CPU's clock, the platforms and boards.
  74 items (1 High, 38 Medium, 35 Low).
* [Shell and programs](docs/todo-shell.md#bugs-by-subsystem): the command shell (rc), programs, the console line and the terminal.
  101 items (49 Medium, 52 Low).
* [Sessions and SSH](docs/todo-session.md#bugs-by-subsystem): sessions, SSH, the vault and login.
  72 items (1 High, 43 Medium, 28 Low).
* [Apps and the start service](docs/todo-apps.md#bugs-by-subsystem): applications and packages, the demo apps.
  16 items (1 High, 8 Medium, 7 Low).
* [Storage](docs/todo-storage.md#bugs-by-subsystem): storage: file systems, the storage domain, file clients, the object store, the image tree.
  85 items (5 High, 45 Medium, 35 Low).
* [Display and desktop](docs/todo-display.md#bugs-by-subsystem): the display stack, the window system, the desktop and LVGL in apps.
  23 items (9 Medium, 14 Low).
* [Inspection and logging](docs/todo-inspection.md#bugs-by-subsystem): the inspector, /proc, logging and the live tree.
  56 items (30 Medium, 26 Low).
* [Web client and host link](docs/todo-web.md#bugs-by-subsystem): the web client and the host tool's web server.
  3 items (3 Medium).
* [Website and book](docs/todo-site.md#bugs-by-subsystem): the website, the book and the user guide.
  21 items (5 Medium, 16 Low).
* [Build, tooling and tests](docs/todo-build.md#bugs-by-subsystem): the build, the host tools, the test harnesses and the gates.
  163 items (73 Medium, 90 Low).

## Security residuals

* [High] files and storage, the serving domain's memory: one client at its declared limits can end a
  shared file owner's domain (`erlang/apps/erx_files/src/erx_fs.erl`, `erx_fs_owner.erl`; design-files.md,
  "Bounds"; design-tmp.md, "What a grant may hold"). Blocks a release. The owner serves every client of its
  tree and runs under no heap bound, since a `max_heap_size` kill is decided on a collection's projected
  allocation, garbage and the heap it copies into included, which no fixed multiple of the live words bounds
  (a full grant of 4,096 opens killed /tmp's owner at 3 times its live words; 12.2 times was reproduced on
  OTP 28; `otp/erts/emulator/beam/erl_gc.c`, `minor_collection` and `major_collection`), and the kill would
  end the service for every client. Containment is the grants' counts (4,096 opens, `file_records` rows on
  each pool) and the domain's budget, a wall: passing the budget ends the serving domain alone, its clients
  see `eio`, /tmp restarts empty and /data loses what was not yet durable. Only an owner with exactly one
  client, one grant for another domain (`erx_fs:start_link/4` with an integer `client`), runs under a heap
  bound, `erx_fs:grant_heap/0` words, whose kill ends that client's grant alone: the display domain's window
  trees (`erx_winfs`) and the system domain's `/svc/machine` grants to sessions (`erx_machine_fs`). Every
  shared owner runs unbounded: in the system domain `/dev` (`erx_devfs`, its own mount and its grants),
  `/svc` (`erx_svc`), `/svc/start` (`erx_starter_fs`), `/svc/machine`'s own grant (`erx_machine_fs`) and each
  console line (`erx_line_fs`, under `erx_line`), where passing the budget resets the machine; in the storage
  domain the F2FS volume (`erx_f2fs_volume`); a files mint's tree (`erx_fs_mint`); and in each domain that
  runs them its `/tmp` (`erx_ramfs_sup`), `/proc` (`erx_procfs`)
  and the session export (`erx_session_export`). Closing it takes all of:
  * an allocation allowance enforced in ERTS at allocation, collection workspace included, which reclaims
    garbage within the allowance before it refuses, so a client's spending is bounded where it is made and
    not by every request path's arithmetic;
  * server admission sized from the grants admitted: a grant is admitted only while its figure
    (`erx_fs_owner:grant_words/1`, about 219,000 words with worst-case terms) and its share of collection
    workspace fit beside the server's other memory, and the grants one client domain may hold at an owner
    are bounded;
  * bounds on what a grant holds that no count covers: a directory handle that holds a whole listing (the
    system tree's, `erx_storage_system.erl`), `readdir`'s answers retained as Erlang terms, and nodes whose
    size grows with depth (`erx_procfs`'s `{dir, Path}`); and on the owner's mailbox (todo-storage.md, "a
    flood of frames at a tree's owner"), which a hostile domain fills by bypassing its sender;
  * the storage domain's budget derived from its grants: `limits storage` is 38 MiB, about 37.8 MiB of it
    used at rest with both cache shares full (todo-storage.md, "the cache shares' room"), while the
    collection of one full grant peaked at about 1.35 million words (10.8 MiB) and the F2FS volume's heap at
    about 1.2 million words, 1.9 million with the binaries it held (2,000 files of 4 KiB in 20 directories
    through one grant, 128 MiB and 4 GiB volumes, stock OTP 29.1.2's JIT emulator on an Apple Silicon host);
    the epoch's dirty nodes and the grants' holds in the volume's `holds` map have no cap of their own.
  Candidates beside these: a lower `OPENS_MAX`, or the C file core, which holds rows with no collection
  copies. Measured on the host only, not on QEMU.

* [Medium] runtime, `erx_dist:owner/1` reads a pid's creation alone (`otp/erts/emulator/sys/erxos/erx_exports.c`),
  while ERTS routes a send by the node name alone, so a domain can name as a reply's target a pid with its own
  id under a third domain's node name: a file owner admits it as the sender's (`erx_fs_owner:record/4`, F1),
  and each reply then travels on the owner's connection to the third domain, whose funnel drops it as a dead
  target. No process of the third domain takes it, but the forger loads that lane, can hold up the third
  domain's own replies, and lands bytes of its choosing in the third domain's lane pages. Fix the class: have
  `owner/1` answer a name's creation only when it equals that of the connection its node name reaches (the
  comparison `erts_dist_other_run` makes for links and monitors), or have the funnel admit a payload name with
  the lane's creation only under the lane's node name; `erx_domain_pid:is_owned/2` checks both today.

* [Medium] What a grantee can make the serving domain spend through the WiFi domain's
  two facets: the lent link's driver (erlang/apps/erx_net/erxos/erx_net_ether.erl) and the
  SDIO host's proxy (erlang/apps/erx_blk/src/erx_sdio_proxy.erl) run under their facet
  row's heap limit and end with the facet, but neither charges the facet's reduction
  account or pauses on it (docs/design-domains.md, "Processes a facet starts"): the
  driver takes a lender's messages, an over-credit one of 256 entries included, and the
  proxy forwards runs bounded only by their count in flight, so a grantee's continuous
  valid traffic costs the network or storage domain unpaced CPU. And a kill at the
  driver's heap limit cannot be trapped, so it skips the driver's one-second hold, and a
  lender that floods, is killed and offers again, or offers again over its own link,
  churns the link (its supervisor, interface, DHCP client and a supervisor report each
  round) at a rate it chooses, since a temporary link counts against no intensity. Fix:
  charge the account in the driver's event step and in the proxy's forward, and have the
  `wlan0` facet answer `busy` until the last link it started is `?HOLD_MS` old, a
  replacement of the lender's own link included, with a test of each.
* [Low] The `wlan0` facet's replacement of its own link (erx_ether, `start_interface`)
  ends the link by its name, after start_child found the name held by that link's pid:
  if the link ends in between and another grantee's facet starts its link under the
  name, the replacement ends that domain's link. Reachable only when the manifest grants
  one lent name to two domains. Fix: start every link of one interface through its mint,
  so the check and the replacement are one step.
* [Low] The chip process's `nosuspend` sends to the network domain (erx_ether_lender:
  offer/2, link/3, credit/3) have no host test of a refused send: no lane on the host
  fills. Fix: a test over a peer node whose distribution buffer is held full, showing an
  offer given up at its deadline and a refused link message ending the link.
* [Low] erx_blk_sd, the SD cache option and a restart's CMD0: with `-erx_blk sd_cache
  true`, a runtime flush that runs past `blk_answer_ms` fails and the storage domain
  restarts, and the restarted start's CMD0 reaches a card whose flush may still run
  (docs/design-storage.md, *The cache option*). If CMD0 clears Cache Enable, the cache was
  turned off mid-flush, and the start, which reads only Cache Enable, drives the card; no
  source read says whether such a card later writes stale cached data. Settled by the
  board probe of CMD0's effect on the cache; if a cut-off flush leaves Flush Cache set, the
  start refuses a card that reads it set.

* **[Low] pcie, the bus numbers of a root-bus bridge the walk does not number** (`erx_pcie_walk`).
  Every type-1 header on the root bus the walk does not number, whatever its outcome, is
  quieted, so it forwards no memory, I/O or DMA, but keeps the secondary and subordinate
  bus numbers firmware left it. If a bridge forwards configuration accesses by those numbers whatever
  its command register (unverified: no PCI-to-PCI bridge specification was read), a bus
  firmware gave it that the walk then gives a numbered root port is claimed by both, and the
  walk below that root port may read a function behind the quieted bridge as its own.
  Closing the bus range with the quieting write of every root-bus type-1 header the walk
  does not number would remove it.
* **[Low] storage, a FAT name placed from a sector that reads differently twice** (`erx_fat_dir:place/5`). A placement scans the directory once and then builds the sectors it writes from a second read of each, so a device that answers a sector differently between the two can put a live long-name entry before a short-only name, which then lists under that long name, while the create answers the node of the name it asked for. No data is lost and the node names the entry written. Fixed by keeping the scanned bytes of the sectors the run lands in and building their images from them.
* [High] erx_uart, the Raspberry Pi 4's console: Fiasco's polled write to the mini UART
  (`fiasco/kernel/src/lib/uart/uart_16550.cc`, `write`) reads `LSR`, clearing the overrun bit
  before `erx_mini_uart` sees it, and saves and restores `IER` around the write. Since the
  driver pauses a full store by writing `IER` 0 and resumes by enabling it
  (docs/design-live.md, "One input message outstanding per console driver"), a write on another CPU
  can hide a FIFO overrun during a pause (a damaged line then runs whole), undo a resume (the
  console stops reading until output polls `LSR`) or undo a pause (a delivery storm on the
  shared auxiliary line until the answer). Fix by ownership: Fiasco stops writing the console
  UART once its driver attaches, or its 16550 write leaves `IER` and `LSR` alone on this board.
  The PL011's write touches neither `IMSC` nor its overrun (`uart_pl011.cc`, `write`), but
  that a PL011 marks an overrun with `OE` on silicon is unverified.

Every other risk the design accepts is stated in its
[threat model](docs/design.md#threat-model) and in each subsystem
document's "residual risks accepted" paragraph.

* [Runtime](docs/todo-runtime.md#security-residuals): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  15 items (1 High, 11 Medium, 3 Low).
* [erXos's kernel](docs/todo-kernel.md#security-residuals): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  7 items (5 Medium, 2 Low).
* [Fiasco](docs/todo-fiasco.md#security-residuals): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  18 items (2 High, 7 Medium, 9 Low).
* [liberx and the ABI](docs/todo-liberx.md#security-residuals): liberx and its program layer, the ABI and its generators, the domain library.
  5 items (2 Medium, 3 Low).
* [Domains and the system manifest](docs/todo-domains.md#security-residuals): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  18 items (14 Medium, 4 Low).
* [Network](docs/todo-network.md#security-residuals): the network stack (`erx_net`), WiFi and HTTPS clients.
  13 items (9 Medium, 4 Low).
* [Bluetooth](docs/todo-bluetooth.md#security-residuals): the Bluetooth host and controller, GATT and the security manager.
  12 items (1 High, 3 Medium, 8 Low).
* [Drivers and platforms](docs/todo-drivers.md#security-residuals): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, the platforms and boards.
  3 items (2 Medium, 1 Low).
* [Shell and programs](docs/todo-shell.md#security-residuals): the command shell (rc), programs, the console line and the terminal.
  12 items (1 High, 6 Medium, 5 Low).
* [Sessions and SSH](docs/todo-session.md#security-residuals): sessions, SSH, the vault and login.
  10 items (6 Medium, 4 Low).
* [Apps and the start service](docs/todo-apps.md#security-residuals): applications and packages, the demo apps.
  5 items (1 High, 4 Medium).
* [Storage](docs/todo-storage.md#security-residuals): storage: file systems, the storage domain, file clients, the object store, the image tree.
  13 items (8 Medium, 5 Low).
* [Display and desktop](docs/todo-display.md#security-residuals): the display stack, the window system, the desktop and LVGL in apps.
  5 items (4 Medium, 1 Low).
* [Inspection and logging](docs/todo-inspection.md#security-residuals): the inspector, /proc, logging and the live tree.
  6 items (5 Medium, 1 Low).
* [Web client and host link](docs/todo-web.md#security-residuals): the web client and the host tool's web server.
  2 items (2 Medium).
* [Website and book](docs/todo-site.md#security-residuals): the website, the book and the user guide.
  2 items (1 Medium, 1 Low).
* [Build, tooling and tests](docs/todo-build.md#security-residuals): the build, the host tools, the test harnesses and the gates.
  5 items (3 Medium, 2 Low).
* [Low] Fiasco, AArch64 spin lock: every kernel spin-lock release ends with `SEV`
  (docs/design-fiasco.md, "The spin lock's event"), and Fiasco leaves user-mode `WFE`
  untrapped, so a user thread looping on `WFE` and the counter can count the kernel's lock
  releases on every CPU, including those made for other domains: a coarse side channel, beside
  the covert one user-mode `SEV` already gives. Trapping user-mode `WFE`, or erXos's kernel,
  closes it.
* [Low] board walk: ssh to the board does not check its host key
  (`tools/lib/erx/board_run.rb`): a development image makes a new key at every boot, so a host
  that answers at the board's address could falsify the sensor readings the walk takes over ssh
  (temperature, throttle, the ARM clock that feeds the cycle-counter check), or answer `reboot`
  with success while the board stays up, which stalls the walk. Benchmark numbers come from the
  console log, and the ssh forwards nothing. Boards run development builds only. A per-boot
  known-hosts entry made from the image's key closes it.
* [Low] bench: the Linux peer's `wake.park-deadline` (`bench/peer/erx_peer_bench.c`,
  `clock_nanosleep` to an absolute deadline) runs at the thread's default timer slack, which
  prctl(2) documents as 50 us (not checked on the board), though the kernel table's row
  compares the systems' timer resolution (docs/design-bench.md); `posix.nanosleep` keeps the
  default on purpose. Setting `PR_SET_TIMERSLACK` to 1 ns for that cell alone and rerunning
  the Linux kernel table on the board closes it.
* [Medium] bench: the native guest's `vm` cells (`test/guest/native_bench/vm_task.c`
  `cell_time`) batch as `erx_peer_bench`'s fast cells do but report no `total`, so a `vm`
  cell whose median is under ten ticks loses its ratio (docs/design-bench.md, "Short
  operations") with no mean shown in its place; keep the total in `vm_run_t` as `nullcall`
  does. The Erlang guests' batched cells report none either.
* [Low] bench: "a statistic is trusted to a tenth" lives in three places
  (`BenchSideBySide::RESOLVED_TICKS`, `BenchRecord.uncertainty_bounded?`, the C guests'
  uncertainty rule), and the coarse-median rule counts ticks, not the `CLOCK` line's
  increments, as `erx_bench_batch_for` does (the "batching rule in increments" item of
  docs/design-bench.md); one constant and increments for both close it.

## Planned features

* [Medium] The `posix` benchmark's process and workload rows (docs/design-bench.md,
  "Processes", "Whole workloads"; `bench/peer/erx_peer_bench.c`): the cells are built, but
  toybox is not in the tree (docs/design.md's tree lists `toybox/`), so no image holds its
  applets and `spawn-wait` of `true`, `pipeline` and `untar` are `unsupported` everywhere.
  Still to build: toybox's import; Linux's initramfs and erXos's `posix` image gaining the
  applets and `BenchCorpus`'s tree and archive at `/bench`, each image builder passing
  `ERX_PEER_TOYBOX` and the corpus paths so one source states what the image holds; the seeded
  `spawn-main` fault of the design's test table; and one Genode build, whose C library's
  `posix_spawn`, `waitpid`, `opendir` and `mkdir` the file now uses, unverified.
* [Medium] An app's runtime (docs/design-packaging.md, "An app's runtime"): the declaration's
  `runtime`, the header kind `erlang_jit`, the apps row's derived `jit_runtime`, admission, the
  registry and `erx_dom_plan_app_session` are built and host-tested, and the kiosk suite's
  runtime cell boots a fixture app of each runtime. Still to build: an example app declaring
  `runtime jit`; a `runtime jit` session on a budget too small for its code, whose load fails
  and whose start row restarts with no JIT memory kept; and `tools/erx bench app-start`'s
  `runtime jit` package.
  `tools/fuzz/dom_core_fuzz.c` never reaches `erx_dom_plan_app_session`.
* [Medium] Deterministic mode's interpreter rule (docs/design-runtime.md, "BeamAsm"): no
  substitution of the interpreter image under `erx.det=1` exists in `liberx/`,
  `erlang/apps/` or ERTS's erxos layer. Its place is the planner's one funnel,
  `dom_check_files` (`liberx/system/dom_core.c`), which every constructor reaches and which
  decides `ERX_SPACE_JIT` from the image alone; but the planning functions take no system
  flags (only `erx_dom_plan_boot_flags`, after planning, does), and a configured row or a
  request naming the BeamAsm image carries no interpreter entry to swap in. So the view
  needs the image's `emu` entry (as the apps row carries `jit_runtime`) and the plan the
  flag. Once built, every domain but the system domain under `erx.det=1` answers `emu`,
  with a plain space and the interpreter's shared-code decision.
* [High] Soak (tools/lib/erx/soak.rb, tools/lib/erx/soak_judge.rb, docs/design-platforms.md "The
  soak"): the judge, the record, the rounds, `tools/erx soak judge`, `tools/erx soak qemu` with its
  two screenshots and `tools/erx soak board` exist, and the QEMU soak (four hours, 1,441 rounds, HVF,
  1 CPU) passes with its two screenshots kept (erxos-history b51bec8, soak-qemu-2026-12-04). Still to do,
  for 0.3: the board's soak on the 4 GB Pi 4 from the published card. The inspect reads `/proc/apps`, which the system serves until
  the services item of docs/todo-apps.md moves it to `/svc/start`, where docs/design-service-namespace.md places it. Open in the driver and judge, each Low:
  a boot that fails before its first round still uses up the record's name; ssh's stderr from
  the machine can read as the host's failure, and the admission wait blames the machine for a
  host error; attribution reads the first boot's lines while the quotes check reads the last
  span; a `soak: end` mark split by an interleaved log line is missed (quotes unknown); the
  console log is read whole; the login-key allowance covers all of kiosk.rb, not the soak's
  boot alone; a set-time command rc cannot find counts as the machine's failure; a login's
  Runner log and report stay in build/logs when Runner raises a plain Error or the soak is
  interrupted; the address redaction over-matches `::` runs and times, keeps three octets of
  an IPv4-mapped address, and leaves a tree root outside `$HOME`; the leak flag is a boolean
  each layer derives its facts from, where one seed value would do; the fuzz target never sets
  a seed or reaches the growth rule (120 inspects per input); `iso8601?` takes a login's `ended`
  with surrounding whitespace, which a report then prints unescaped (only the driver writes it).
* [Runtime](docs/todo-runtime.md#planned-features): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  15 items (8 Medium, 7 Low).
* [erXos's kernel](docs/todo-kernel.md#planned-features): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  8 items (2 High, 5 Medium, 1 Low).
* [Fiasco](docs/todo-fiasco.md#planned-features): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  10 items (4 Medium, 6 Low).
* [liberx and the ABI](docs/todo-liberx.md#planned-features): liberx and its program layer, the ABI and its generators, the domain library.
  13 items (11 Medium, 2 Low).
* [Domains and the system manifest](docs/todo-domains.md#planned-features): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  20 items (7 Medium, 13 Low).
* [Network](docs/todo-network.md#planned-features): the network stack (`erx_net`), WiFi and HTTPS clients.
  22 items (8 Medium, 14 Low).
* [USB](docs/todo-usb.md#planned-features): the USB stack and its class drivers.
  14 items (8 Medium, 6 Low).
* [Bluetooth](docs/todo-bluetooth.md#planned-features): the Bluetooth host and controller, GATT and the security manager.
  31 items (2 High, 20 Medium, 9 Low).
* [Drivers and platforms](docs/todo-drivers.md#planned-features): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, pin control, the CPU's clock, the platforms and boards.
  51 items (29 Medium, 22 Low).
* [Shell and programs](docs/todo-shell.md#planned-features): the command shell (rc), programs, the console line and the terminal.
  33 items (1 High, 15 Medium, 17 Low).
* [Sessions and SSH](docs/todo-session.md#planned-features): sessions, SSH, the vault and login.
  38 items (11 Medium, 27 Low).
* [Apps and the start service](docs/todo-apps.md#planned-features): applications and packages, the demo apps.
  17 items (1 High, 11 Medium, 5 Low).
* [Storage](docs/todo-storage.md#planned-features): storage: file systems, the storage domain, file clients, the object store, the image tree.
  42 items (1 High, 19 Medium, 22 Low).
* [Display and desktop](docs/todo-display.md#planned-features): the display stack, the window system, the desktop and LVGL in apps.
  19 items (8 Medium, 11 Low).
* [Inspection and logging](docs/todo-inspection.md#planned-features): the inspector, /proc, logging and the live tree.
  9 items (1 High, 8 Low).
* [Website and book](docs/todo-site.md#planned-features): the website, the book and the user guide.
  19 items (9 Medium, 10 Low).
* [Build, tooling and tests](docs/todo-build.md#planned-features): the build, the host tools, the test harnesses and the gates.
  11 items (7 Medium, 4 Low).
* [Medium] bench, the Pi 4's HTTP boot stager (scripts outside the tree, `pi4_http_stage.rb` and `pi4_http_serve.rb`;
  [design-bench.md](docs/design-bench.md#the-network-boot-the-stager-drives)): the stager reads the signing key with
  no check but its size and renames `boot.img` and then `boot.sig` into the served directory, so a download between
  the two renames gets one build's signature and the other's image; the server resolves its directory once, at its
  start, and serves every regular file in it whose name fits its grammar. `Netboot`'s HTTP form and `tools/erx
  netboot serve` replace both.
* [Medium] bench, `blk` on the board (`tools/erx` `bench_blk`, `tools/lib/erx/blk_bench.rb`, `bench_guest.rb`;
  [design-bench.md](docs/design-bench.md#the-construction-the-image-starts-the-benchmark-and-writes-its-lines-whole)):
  `bench blk --env` boots only QEMU, prints the lines a person pastes at the board's system Erlang shell and judges a
  saved log, and a load's answer (the loaded module's MD5) is matched by its shape only (`BEAM_DIGEST`), so a digit
  lost on a real serial line loads another module, or runs other arguments, and nothing says so. The design's typed
  set, whose image starts the benchmark and writes its lines whole, replaces it.
* [Medium] bench, `posix` on the board (`PosixBench`, `BoardWalk`, `BoardRun`;
  [design-bench.md](docs/design-bench.md#the-construction-the-walk-types-one-line-and-the-run-says-what-it-was-given)):
  the board run admits only a benchmark with a native bench guest or a Linux counterpart (`tools/erx`, `bench NAME
  --env`), so a program row has no board run; the design's typed entry, whose walk types one line and checks the
  `CLOCK` line's arguments, is not built for it.
* [Low] bench, `BoardRun#ended` (`tools/lib/erx/board_run.rb`): `walk.json` is written only as the walk ends, so a
  walk killed part way leaves no record and `BoardRecord.import` refuses a typed set's log without it.
* [Medium] bench, `rate` cells (`rate_cells`, `bench/peer/erx_peer_bench.c`): only `pipe-self` and the three
  `copy-blocks` shapes have acts, and every other row's cells are reported `unsupported`.
* [Medium] bench, the `erl` benchmark ([design-bench.md](docs/design-bench.md)): designed and not built; no
  `bench/erx_erl_bench.erl` exists.
* [Low] bench, the cycle probe on the Pi 4 (`bench_cycles_probe`, `test/guest/native_bench/cycles.c`;
  `CONFIG_PERF_CNT_USER` in `config/fiasco/kernel.defconfig`): whether the firmware's levels above the kernel leave
  the user-mode cycle-counter read untrapped on the board is unverified; one board boot of a bench image settles it.

## Other category documents

* [docs/todo-performance.md](docs/todo-performance.md): the performance watch list.
* [docs/todo-simplification.md](docs/todo-simplification.md): simplification candidates.
* [docs/todo-system-partition.md](docs/todo-system-partition.md): the system partition and the `system` tree.
