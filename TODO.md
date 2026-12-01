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

* [Medium] device NIF, `erx_device:post_frame/4,5` (`otp/erts/emulator/nifs/erxos/erx_device_nif.c`, `erx_device.c`): built on the split ring only, and checked on the host only by the core's counting harness (`test/fixtures/erx_device_dma_harness.c`, "post frames", whose fill is the harness's own); the NIF's walk of a frame's terms, its delayed finish and its cut are checked end to end only by the network QEMU suite's TCP transfer. The design's byte-for-byte check of a frame against `erx_net_frame:finish/1` and `cut/1` (docs/design-runtime.md, the per-byte table's `post_frame/5` row) is not built. GENET's register ring refuses a frame piece (`badarg`), so its transmit burst (32 frames as 32 status stores and one producer index write, docs/design-device-dma.md, Verification, "One doorbell per publication") is not built, and `erx_genet:transmit/2` posts a frame a call through `erx_net_driver:transmit_each/3` with `finish` `none`.
* [Medium] virtio-net, `transmit/2`'s prefix accounting (`erlang/apps/erx_net/erxos/erx_virtio_net.erl`, `plan/2`, `taken/4`): no host test pins how many frames a burst takes and which drops it names when drops sit between posts, the post answers fewer or `full`; the module needs the generated headers, so a host EUnit test of `taken/4` needs a build step for it.
* [Low] device NIF, a post of many after its first request (`otp/erts/emulator/nifs/erxos/erx_device.c`, `split_ring_post_many`): only the core's bug verdict breaks the ring, so a refusal added to `erx_split_ring_post` later would leave decided chains held and unpublished on a ring that is not broken; and every request is checked twice, once in the first pass and again inside `erx_split_ring_post`. A decide step that takes checked pieces and cannot refuse them would make both hold by construction.
* [Runtime](docs/todo-runtime.md#major-initiatives): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  1 item (1 Medium).
* [erXos's kernel](docs/todo-kernel.md#major-initiatives): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  1 item (1 High).
* [Fiasco](docs/todo-fiasco.md#major-initiatives): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  39 items (22 High, 16 Medium, 1 Low).
* [liberx and the ABI](docs/todo-liberx.md#major-initiatives): liberx and its program layer, the ABI and its generators, the domain library.
  6 items (3 Medium, 3 Low).
* [Network](docs/todo-network.md#major-initiatives): the network stack (`erx_net`), WiFi and HTTPS clients.
  1 item (1 High).
* [Shell and programs](docs/todo-shell.md#major-initiatives): the command shell (rc), programs, the console line and the terminal.
  1 item (1 High).
* [Apps and the start service](docs/todo-apps.md#major-initiatives): applications and packages, the demo apps.
  20 items (6 High, 11 Medium, 3 Low).
* [Storage](docs/todo-storage.md#major-initiatives): storage: file systems, the storage domain, file clients, the object store, the image tree.
  1 item (1 High).
* [Display and desktop](docs/todo-display.md#major-initiatives): the display stack, the window system, the desktop and LVGL in apps.
  1 item (1 Medium).
* [Inspection and logging](docs/todo-inspection.md#major-initiatives): the inspector, /proc, logging and the live tree.
  1 item (1 Low).
* [Build, tooling and tests](docs/todo-build.md#major-initiatives): the build, the host tools, the test harnesses and the gates.
  12 items (2 High, 10 Medium).

## Stopgap replacements

* [Runtime](docs/todo-runtime.md#stopgap-replacements): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  52 items (24 Medium, 28 Low).
* [erXos's kernel](docs/todo-kernel.md#stopgap-replacements): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  14 items (1 High, 12 Medium, 1 Low).
* [Fiasco](docs/todo-fiasco.md#stopgap-replacements): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  56 items (1 High, 21 Medium, 34 Low).
* [liberx and the ABI](docs/todo-liberx.md#stopgap-replacements): liberx and its program layer, the ABI and its generators, the domain library.
  22 items (11 Medium, 11 Low).
* [Domains and the system manifest](docs/todo-domains.md#stopgap-replacements): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  18 items (15 Medium, 3 Low).
* [Network](docs/todo-network.md#stopgap-replacements): the network stack (`erx_net`), WiFi and HTTPS clients.
  2 items (2 Medium).
* [Drivers and platforms](docs/todo-drivers.md#stopgap-replacements): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, the platforms and boards.
  54 items (3 High, 30 Medium, 21 Low).
* [Shell and programs](docs/todo-shell.md#stopgap-replacements): the command shell (rc), programs, the console line and the terminal.
  4 items (1 Medium, 3 Low).
* [Apps and the start service](docs/todo-apps.md#stopgap-replacements): applications and packages, the demo apps.
  15 items (1 High, 7 Medium, 7 Low).
* [Storage](docs/todo-storage.md#stopgap-replacements): storage: file systems, the storage domain, file clients, the object store, the image tree.
  6 items (2 Medium, 4 Low).
* [Display and desktop](docs/todo-display.md#stopgap-replacements): the display stack, the window system, the desktop and LVGL in apps.
  48 items (1 High, 23 Medium, 24 Low).
* [Inspection and logging](docs/todo-inspection.md#stopgap-replacements): the inspector, /proc, logging and the live tree.
  3 items (2 Medium, 1 Low).
* [Web client and host link](docs/todo-web.md#stopgap-replacements): the web client and the host tool's web server.
  21 items (9 Medium, 12 Low).
* [Build, tooling and tests](docs/todo-build.md#stopgap-replacements): the build, the host tools, the test harnesses and the gates.
  46 items (24 Medium, 22 Low).

## Bugs by subsystem

* [Runtime](docs/todo-runtime.md#bugs-by-subsystem): ERTS and OTP, musl and the C library seam, the device NIF, time, tracing, crypto and the runtime build.
  196 items (2 High, 93 Medium, 101 Low).
* [erXos's kernel](docs/todo-kernel.md#bugs-by-subsystem): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  56 items (1 Critical, 1 High, 43 Medium, 11 Low).
* [Fiasco](docs/todo-fiasco.md#bugs-by-subsystem): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  69 items (1 High, 34 Medium, 34 Low).
* [liberx and the ABI](docs/todo-liberx.md#bugs-by-subsystem): liberx and its program layer, the ABI and its generators, the domain library.
  99 items (1 High, 42 Medium, 56 Low).
* [Domains and the system manifest](docs/todo-domains.md#bugs-by-subsystem): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  64 items (1 High, 35 Medium, 28 Low).
* [Network](docs/todo-network.md#bugs-by-subsystem): the network stack (`erx_net`), WiFi and HTTPS clients.
  63 items (2 High, 28 Medium, 33 Low).
* [USB](docs/todo-usb.md#bugs-by-subsystem): the USB stack and its class drivers.
  39 items (16 Medium, 23 Low).
* [Bluetooth](docs/todo-bluetooth.md#bugs-by-subsystem): the Bluetooth host and controller, GATT and the security manager.
  20 items (8 Medium, 12 Low).
* [Drivers and platforms](docs/todo-drivers.md#bugs-by-subsystem): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, the CPU's clock, the platforms and boards.
  66 items (2 High, 36 Medium, 28 Low).
* [Shell and programs](docs/todo-shell.md#bugs-by-subsystem): the command shell (rc), programs, the console line and the terminal.
  100 items (48 Medium, 52 Low).
* [Sessions and SSH](docs/todo-session.md#bugs-by-subsystem): sessions, SSH, the vault and login.
  71 items (1 High, 43 Medium, 27 Low).
* [Apps and the start service](docs/todo-apps.md#bugs-by-subsystem): applications and packages, the demo apps.
  15 items (1 High, 8 Medium, 6 Low).
* [Storage](docs/todo-storage.md#bugs-by-subsystem): storage: file systems, the storage domain, file clients, the object store, the image tree.
  79 items (6 High, 43 Medium, 30 Low).
* [Display and desktop](docs/todo-display.md#bugs-by-subsystem): the display stack, the window system, the desktop and LVGL in apps.
  22 items (9 Medium, 13 Low).
* [Inspection and logging](docs/todo-inspection.md#bugs-by-subsystem): the inspector, /proc, logging and the live tree.
  55 items (29 Medium, 26 Low).
* [Web client and host link](docs/todo-web.md#bugs-by-subsystem): the web client and the host tool's web server.
  3 items (3 Medium).
* [Website and book](docs/todo-site.md#bugs-by-subsystem): the website, the book and the user guide.
  21 items (5 Medium, 16 Low).
* [Build, tooling and tests](docs/todo-build.md#bugs-by-subsystem): the build, the host tools, the test harnesses and the gates.
  161 items (71 Medium, 90 Low).

## Security residuals

* [Medium] erx_blk_sd_probe, the board probe's controller steps (development setting
  only): no host test shows that `probe_controller/1` sets the start's clock and counter
  again after a step raises; the catch path and the restore run outside a `try`, so
  a raise there ends `init/1`; and the restore asks `divider(Base, Base div D)`, which
  picks a larger divisor than the start's where the base clock is not a multiple of it
  (not on the Pi 4's 100 MHz). The probe's deliberate timeout (CMD13 as a read) is not
  yet in docs/design-storage.md's list of plan builders.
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
  13 items (1 High, 9 Medium, 3 Low).
* [erXos's kernel](docs/todo-kernel.md#security-residuals): erXos's own kernel (Phase 2, Track K): the C17 cores, the chokepoint checks, the scheduler and the kernel ABI generator.
  5 items (4 Medium, 1 Low).
* [Fiasco](docs/todo-fiasco.md#security-residuals): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  19 items (3 High, 7 Medium, 9 Low).
* [liberx and the ABI](docs/todo-liberx.md#security-residuals): liberx and its program layer, the ABI and its generators, the domain library.
  5 items (2 Medium, 3 Low).
* [Domains and the system manifest](docs/todo-domains.md#security-residuals): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  17 items (12 Medium, 5 Low).
* [Network](docs/todo-network.md#security-residuals): the network stack (`erx_net`), WiFi and HTTPS clients.
  13 items (9 Medium, 4 Low).
* [Bluetooth](docs/todo-bluetooth.md#security-residuals): the Bluetooth host and controller, GATT and the security manager.
  13 items (1 High, 4 Medium, 8 Low).
* [Drivers and platforms](docs/todo-drivers.md#security-residuals): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, the platforms and boards.
  3 items (2 Medium, 1 Low).
* [Shell and programs](docs/todo-shell.md#security-residuals): the command shell (rc), programs, the console line and the terminal.
  12 items (1 High, 6 Medium, 5 Low).
* [Sessions and SSH](docs/todo-session.md#security-residuals): sessions, SSH, the vault and login.
  9 items (5 Medium, 4 Low).
* [Apps and the start service](docs/todo-apps.md#security-residuals): applications and packages, the demo apps.
  4 items (1 High, 3 Medium).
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

## Planned features

* [Medium] An app's runtime (docs/design-packaging.md, "An app's runtime"): the declaration's
  `runtime`, the header kind `erlang_jit`, the apps row's derived `jit_runtime`, admission, the
  registry and `erx_dom_plan_app_session` are built and host-tested. Still to build: the QEMU
  cell of two fixture apps printing `erlang:system_info(emu_flavor)`, whose `jit` app starts a
  program that asks for a JIT object and is refused `ERX_ERIGHTS` (P10), seeded with the plan
  ignoring the runtime and with the program driver creating the image space with
  `ERX_SPACE_JIT`; an example app declaring `runtime jit`; a `runtime jit` session on a budget
  too small for its code, whose load fails and whose start row restarts with no JIT memory kept;
  and `tools/erx bench app-start`'s `runtime jit` package.
  `tools/fuzz/dom_core_fuzz.c` never reaches `erx_dom_plan_app_session`.
* [Medium] Deterministic mode's interpreter rule (docs/design-runtime.md, "BeamAsm"): no
  substitution of the interpreter image under `erx.det=1` exists in `liberx/`,
  `erlang/apps/` or ERTS's erxos layer, and it is no one-line change: the domain
  planner (`liberx/system/dom_core.c`) sets `spec->runtime` in four constructors (configured,
  partial boot, session, app session) and decides `ERX_SPACE_JIT` from that image alone in
  `dom_check_files`; it never sees `ERX_BOOT_DET`, which only `erx_dom_lib_t.system_flags`
  holds; and a configured row naming `@artifact.jit` carries no interpreter entry to swap
  in, so the view needs the image's `emu` entry (as the apps row carries `jit_runtime`) and
  the plan the flag. Once built, a `runtime jit` session and a BeamAsm configured domain
  under `erx.det=1` answer `emu`, with a plain space and the interpreter's shared-code
  decision.
* [High] Soak (tools/lib/erx/soak.rb, tools/lib/erx/soak_judge.rb, docs/design-platforms.md "The
  soak"): the judge, the record, the rounds, `tools/erx soak judge` and `tools/erx soak qemu` exist,
  and the 20-minute QEMU soak (120 rounds, HVF, 1 CPU) passes. Still to build: `tools/erx soak board`, which
  waits on what the design's RECEIPT names (the published card's build record, with the card
  image's SHA-256 given and checked, is the candidate) and on reaching an address other than
  127.0.0.1 (`DevKey.ssh_argv`), and writes every quote fresh into its record; the QEMU
  soak's two screenshots. The inspect reads `/proc/apps` while docs/design-app-trees.md names
  `/proc/svc`. Open in the driver and judge, each Low:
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
  7 items (2 High, 4 Medium, 1 Low).
* [Fiasco](docs/todo-fiasco.md#planned-features): Fiasco, the release kernel, and `liberx`'s Fiasco backend: 0.2's work, the patches, the boot and the build.
  9 items (4 Medium, 5 Low).
* [liberx and the ABI](docs/todo-liberx.md#planned-features): liberx and its program layer, the ABI and its generators, the domain library.
  12 items (10 Medium, 2 Low).
* [Domains and the system manifest](docs/todo-domains.md#planned-features): the domain service, domains, the code service, facets, the system manifest and its checks, the funnel.
  14 items (6 Medium, 8 Low).
* [Network](docs/todo-network.md#planned-features): the network stack (`erx_net`), WiFi and HTTPS clients.
  21 items (9 Medium, 12 Low).
* [USB](docs/todo-usb.md#planned-features): the USB stack and its class drivers.
  13 items (7 Medium, 6 Low).
* [Bluetooth](docs/todo-bluetooth.md#planned-features): the Bluetooth host and controller, GATT and the security manager.
  18 items (3 High, 13 Medium, 2 Low).
* [Drivers and platforms](docs/todo-drivers.md#planned-features): drivers and the device layer: PCIe, DMA, the device tree, GENET, SD, UART, pin control, the CPU's clock, the platforms and boards.
  48 items (26 Medium, 22 Low).
* [Shell and programs](docs/todo-shell.md#planned-features): the command shell (rc), programs, the console line and the terminal.
  16 items (4 Medium, 12 Low).
* [Sessions and SSH](docs/todo-session.md#planned-features): sessions, SSH, the vault and login.
  26 items (11 Medium, 15 Low).
* [Apps and the start service](docs/todo-apps.md#planned-features): applications and packages, the demo apps.
  17 items (1 High, 11 Medium, 5 Low).
* [Storage](docs/todo-storage.md#planned-features): storage: file systems, the storage domain, file clients, the object store, the image tree.
  42 items (1 High, 19 Medium, 22 Low).
* [Display and desktop](docs/todo-display.md#planned-features): the display stack, the window system, the desktop and LVGL in apps.
  19 items (8 Medium, 11 Low).
* [Inspection and logging](docs/todo-inspection.md#planned-features): the inspector, /proc, logging and the live tree.
  7 items (1 High, 6 Low).
* [Website and book](docs/todo-site.md#planned-features): the website, the book and the user guide.
  19 items (8 Medium, 11 Low).
* [Build, tooling and tests](docs/todo-build.md#planned-features): the build, the host tools, the test harnesses and the gates.
  11 items (7 Medium, 4 Low).

## Other category documents

* [docs/todo-performance.md](docs/todo-performance.md): the performance watch list.
* [docs/todo-simplification.md](docs/todo-simplification.md): simplification candidates.
* [docs/todo-system-partition.md](docs/todo-system-partition.md): the system partition and the `system` tree.
