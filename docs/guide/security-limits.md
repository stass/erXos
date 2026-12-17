# Security limits of 0.2

0.2 is a development build: it prints `development build: trusted code
only` at boot and must run trusted code only. This page lists what a
user of 0.2 is exposed to even when the machine runs only trusted code,
in plain words, so you can decide where to put it. Each item names the
design section or `docs/track` item that records it. The release notes link
to this page, so there is one list, and to the
[downsides table](../design-fiasco.md#downsides-against-erxoss-kernel),
which is what Fiasco, the kernel 0.2 runs on, lacks against erXos's own
kernel. [What Fiasco lacks](fiasco-downsides.md) explains each row of
that table in plain words. This page repeats the rows its own items rest
on: FD12, FD15, FD25, FD29, FD31, FD33 and FD35, which that page counts among
the rows that still matter on a development build, and FD8, which it
counts as moot there but which makes the storage and network domains'
items below worse. The end of the page says why it leaves the other rows out.

Keep the machine off networks and out of radio range of people you do
not trust, keep the card with you, and do not run code you did not write
or read on it.

## The kernel and the hardware

* **A program can reach beyond its domain.** Fiasco and the root service
  do not yet enforce every limit and right the design gives a domain (the
  per-domain limits and the rights of each handle), and a development
  build carries grants a release build does not. Isolation holds against
  mistakes, not against a program that means to break out
  (tracker items [deferred guarantees](../track/fiasco/fiasco_phase_1b_deferred_guarantees.dl), [rights per handle](../track/fiasco/fiasco_backend_rights_per_handle.dl), [placement rights](../track/fiasco/fiasco_backend_placement_rights_request.dl), [a program's channel](../track/session/program_channel_on_fiasco.dl);
  [downsides table](../design-fiasco.md#downsides-against-erxoss-kernel)).
* **A domain's memory limit is not enforced.** The root service hands a
  domain pages until the machine has none left, whatever the `memory`
  of its limits says, so a program that keeps allocating, even by
  mistake, can use up all of the machine's memory, and other domains and
  the root service then fail. The domain's own usage is reported in
  `/proc` as unsupported, and a domain that asks the kernel interface for
  its own budget is answered with the whole pool's figure, which is every
  domain's usage, not its own
  (tracker items
  [budgets](../track/fiasco/first_release_build_on_fiasco_liberx_backend.dl),
  [the budget answer](../track/fiasco/fiasco_backend_erx_info_erx_info_budget.dl);
  [design](../design-fiasco.md#memory-and-budgets);
  [FD25: the walls are not enforced yet](fiasco-downsides.md#fd25-a-program-can-be-refused-while-its-session-has-memory-elsewhere)).
* **Fiasco is not watched for upstream security fixes.** 0.2 ships
  without the monthly review of the upstream project's changes, so a
  defect its maintainers fixed after the imported commit may still be
  there. The first release build starts the review
  ([tracker item](../track/fiasco/fiasco_0_2_without_upstream_security.dl);
  [design](../design-fiasco.md#upstream-security-fixes)).
* **Fiasco does not refuse a mapping that is writable and executable at
  once.** The patch that makes it refuse one follows 0.2, so the rule that
  no page is both rests on the root service's code alone
  ([tracker item](../track/fiasco/first_release_build_on_fiasco_kernel.dl);
  [design](../design-fiasco.md#the-releases-fiasco-build)).
* **No device of either platform is behind an IOMMU in 0.2.** A device that
  can write all of memory by itself puts the domain that drives it in the
  trusted base, so a flaw in the network, storage or USB domain, which
  parse packets, disk contents and USB input, reaches all memory. The
  evidence that the handover to the system is safe is also not yet
  recorded for the boards. A device the firmware left running can write
  memory until its driver resets it
  ([FD12](fiasco-downsides.md#fd12-a-driver-that-masters-dma-can-reach-all-memory);
  [DMA](../design-platforms.md#dma);
  tracker items [DMA evidence](../track/fiasco/dma_platform_evidence_smmuv3.dl), [bus masters the loader left](../track/drivers/platforms_bus_masters_loader_left.dl)).
* **A flood from the network can take CPU from other domains.** On
  Fiasco the network domain's CPU share and its limit on incoming
  traffic are records, not enforced, and no domain has a wall around it
  ([tracker item](../track/fiasco/fiasco_phase_1b_deferred_guarantees.dl);
  [FD15](fiasco-downsides.md#fd15-cpu-grants-are-not-enforced),
  [FD31](fiasco-downsides.md#fd31-a-client-can-make-a-server-spend-its-cpu)).
* **A hardware error can be blamed on the wrong domain, and some hangs
  last until the power is cycled.** An error a device raises while a
  domain is in the kernel, or from a write it posted earlier, is
  reported to whichever thread runs next, so it can end another domain's
  task. When a driver domain ends while its interrupt fires on another
  CPU, that CPU can stop taking interrupts and hang without a message.
  A trap inside Fiasco's own fatal-trap path, in the console's UART or
  in the mapping its reset uses, enters that path again until the kernel
  stack overflows, instead of resetting the machine.
  On the Raspberry Pi 4 the hardware watchdog is armed only once the
  root's watchdog thread runs, so a hang in the firmware or early in
  Fiasco's boot stays until you cycle the power
  (tracker items [a device's input and a fault's reach](../track/fiasco/fiasco_backend_device_input_fault_reach.dl), [late errors](../track/kernel/kernel_attributing_asynchronous_errors.dl), [nested traps](../track/fiasco/fiasco_release_kernel_fatal_trap.dl), [the watchdog](../track/fiasco/fiasco_backend_pi_4_hardware_watchdog.dl);
  [watchdog](../design-fiasco.md#the-watchdog);
  [FD29](fiasco-downsides.md#fd29-a-crash-leaves-little-behind-and-an-early-hang-does-not-reset)).
* **A misbehaving device can take the machine down.** Fiasco's interrupt,
  exception and asynchronous-error code is checked by what a program does,
  not by what a device does, so a device that misbehaves, or a driver that
  makes it misbehave, such as a storm of interrupts on one line, may hang
  or panic Fiasco and end the machine instead of only the driver's domain
  ([FD33](fiasco-downsides.md#fd33-a-misbehaving-device-can-take-the-machine-down);
  [tracker item](../track/drivers/hostile_suites_interrupt_storm_on_driver.dl)).
* **Idle CPUs sleep no deeper than a plain wait, and every CPU clock stands
  at its sustained level.** Fiasco reports no idle time and enters no deeper
  idle state, so a machine on a battery draws more power than it needs, and
  a program that states an energy allowance is refused. A board on mains
  power whose record states no cost for its levels, the Raspberry Pi 4
  among them, sees no difference
  ([FD35](fiasco-downsides.md#fd35-idle-cpus-sleep-no-deeper-than-a-plain-wait)).
* **On the Raspberry Pi 4, a kernel message can damage the console.**
  Fiasco writes its own messages to the same UART the console driver
  reads. A message written while the driver has paused input can hide
  that the UART's buffer overran, so a damaged line is read as whole,
  or can undo the driver's resume, so the console stops reading until
  output next polls the UART, or its pause, so input interrupts storm
  until the driver answers
  ([tracker item](../track/release/erx_uart_raspberry_pi_4_console.dl)).
* **The boot's random seeds may stay in memory after they are taken.**
  The seeds that the host key and other secrets are drawn from are taken
  at boot and then erased, but not at once. The root service erases its
  stack copy only after it has started its service thread. The boot
  loader zeroes the firmware tree's seeds, and writes the zeroes out to
  memory only when its data cache is on; with the cache off, a copy held
  in a cache line may outlive the start of the boot, which is unverified.
  So anything that can read that memory in that window may read the
  seeds. In the test harness, a test root that takes no seeds keeps its
  copy, and a boot from a dumped tree may replay a seed stored on disk,
  which would give two boots one seed and so predictable keys; that is
  unverified
  ([tracker item](../track/fiasco/fiasco_boot_seeds_what_take_leaves_open.dl)).
* **The console logs root in with no login**, and the host link's web
  front end hands root's console line to a browser
  ([design-live.md](../design-live.md#the-console)). Whoever reaches the
  console reaches root, and every view the browser opens reads the
  machine-wide paths of `/proc`, the kernel log among them
  ([tracker item](../track/web/web_view_scope_root_session_through_host.dl)). A person or
  application that never enrolled can be enrolled by whoever reaches a
  console line first
  ([tracker item](../track/session/login_at_display_enrolment_gap.dl)).

## SSH and login

* **The SSH host key is a plain file.** It is made at the first boot in
  `/data/ssh`. Anyone who can read the data partition can copy it and pose
  as the machine to your SSH clients. The vault, after 0.2, closes it
  ([design-ssh.md](../design-ssh.md#login-keys);
  [tracker item](../track/session/ssh_before_vault_stages_2_3_development.dl)).
* **SSH runs in root's own session, with root's authority.** OTP's SSH
  daemon, its transport and authentication included, is network-facing
  code that runs in root's session on port 2222, so a flaw in it that is
  reached before login is root's session. Root's session also holds a
  read-only grant of the card's login keys, which the daemon reads at
  boot to import them. A separate SSH domain on port 22 comes in 0.3 and
  removes both ([design-ssh.md](../design-ssh.md#stages), H8;
  [tracker item](../track/session/ssh_stage_2_root_session_grant_login.dl)).
* **SSH and `bleuart` let `root` in remotely.** On 0.2's published images
  a login over SSH, and a connection to `bleuart` where it is on, is a
  login as `root`, with root's whole session: the machine's control, code
  loading, the clock, the raw drives and the radios. From 0.3 no published
  image lets `root` in over the network or a radio: SSH and `bleuart` log
  in a principal `remote`, whose session holds none of those
  ([design-login.md](../design-login.md#who-comes-in-remotely),
  tracker items [remote logins](../track/session/login_remote_logins_0_3.dl), [bleuart](../track/bluetooth/bluetooth_root_shell_over_nordic_uart.dl)).
* **Root's session can write the login keys, and so can anyone who
  holds the card.** In 0.2 the login keys are root's, the lines of
  `/root/.ssh/authorized_keys` on the data partition, which the first boot
  imports from the card. Whatever runs in root's session can add a key
  there that lasts, and whoever can write the card can make themselves
  root. From 0.3 the keys are `remote`'s, the SSH domain reads the card's
  keys itself and the copy goes
  ([design-ssh.md](../design-ssh.md#login-keys-on-the-medium),
  H8). Until then the keys are only as sound as the storage domain that
  reads the card's file and serves them
  ([tracker item](../track/session/ssh_login_keys_on_medium.dl)).
* **The host key may be weak.** When a boot's random seed is short,
  fewer than 32 bytes from every source but the counter together, the
  host key made during that boot is as guessable as that seed, and stays
  so after every reboot. That happens, for example, in deterministic
  mode, under QEMU's `raspi4b` model, and on a board whose firmware gives
  fewer than 32 bytes of seed and whose RNG200 fails. The boot console then prints `erx: entropy: quality: low, ...`;
  look for it on the boot that makes the key. The SSH daemon neither
  records nor reports the seed a key was made on, so a later boot's
  banner says nothing about an existing key, and a banner that names its
  sources does not certify strong entropy
  ([design-ssh.md](../design-ssh.md#host-keys);
  [tracker item](../track/session/ssh_on_weak_seed.dl)).
* **0.2 has no reset count and no rescue configuration.** The design
  counts the machine's consecutive unordered ends, such as a fault of the
  system domain, and boots a rescue configuration once the count is past
  three: the console, a login, the storage and device domains, and no
  user domain and no network domain. Both wait for M12, so a 0.2 machine
  that faults at every boot stays in that loop. The design clears the
  count at any successful login on any line, a web login included, and
  when the first session that a start row keeps reports ready. That keeps
  a machine that boots well, a kiosk switched off at its power for
  example, out of rescue, but a login can succeed before the fault
  strikes, and the ready report can come before the session's
  applications have done any work. So a machine whose fault lets the
  network come up, or comes a little after every boot, can clear its own
  count each time, or be kept out of rescue by anyone who logs in over the
  web, and it stays on the network in its broken state instead of in
  rescue. In a development build the console logs `root` in early in
  every boot, so rescue would catch only a fault before that login. The
  rescue texts also promise more than a default release build gives: no
  principal may open the system shell there, so "the operator can inspect
  the crash record" holds only when the manifest names a system-shell
  principal
  ([design-system.md](../design-system.md#boot);
  [design-apps.md](../design-apps.md#keeping-a-session);
  tracker items
  [the system domain's count](../track/domains/system_domain_reset_count.dl),
  [a start row's count](../track/apps/apps_reset_count.dl)).
* **A flood of unauthenticated SSH connections can refuse others.** It
  fills the 64 connection slots for 120 seconds at a time. It refuses; it
  lets no one in ([tracker item](../track/session/ssh_unauthenticated_floods_otp_has_no.dl)).

## Data on the card

* **Root's session reaches the whole data partition.** A development
  build gives root's sessions all of `/data`, read and write, past the
  services that own parts of it. They can rewrite, truncate or forge the
  system log's store, kernel records included, so its attribution holds
  only for what no such session touched. They can put terminal controls
  into a stored log file that `cat /var/log/messages` then writes to your
  terminal. And they can add, change or remove an installed package under
  `/data/packages`
  ([log tracker item](../track/inspection/system_log_on_fiasco.dl); [stored log text](../track/inspection/erx_logfs_serves_store_bytes_as_stored.dl);
  [package tracker item](../track/apps/packages_on_fiasco_erlang_apps_erx.dl);
  [design-log.md](../design-log.md#the-store)).
* **An installed package's signature is not checked.** No Ed25519
  verifier runs on the machine yet, so the check only requires that the
  package header names a trusted key, and a key is public. Anyone who
  can write the data partition can make a package of their own accepted,
  and it shows signer `unchecked`
  ([tracker item](../track/apps/apps_file_check_under_signers_keys.dl);
  [design-packaging.md](../design-packaging.md#the-package)).
* **Removing an app does not remove its data, and no command does yet.**
  Removing a package keeps its app's directory on purpose, so that
  installing it again finds its data where it was. `service NAME purge`,
  which would remove the data too, does not exist yet (it answers
  `unknown_command`) and waits on the storage service's `remove_app`. The data of an app you removed
  stays on the data partition, and so in every copy of the card, until
  root's session deletes the app's directory under `/data/apps`
  ([design-packaging.md](../design-packaging.md#invariants), PK4;
  [tracker item](../track/apps/apps_app_directory.dl)).
* **An ordinary crash can write another domain's bytes into the system
  log.** The system domain does not filter the reports of its own
  processes, so the supervisor's report of a child that ended quotes
  the child's exit reason as it is, and a crash report can include the
  mailbox of a process marked sensitive. A process of the system domain
  that holds another domain's bytes keeps them out of its reports only
  through its own `format_status/1`. Other events pass whole too, among
  them events a legacy `error_logger` call raises. A few command-shell
  processes that hold your shell's data start outside the shell's
  evaluator path, so a crash of one can quote a variable's value, a
  program's environment or bytes passing through a pipe in its exit
  reason or crash report. The log is stored on `/data` (tracker items
  [reports](../track/inspection/logging_every_domain_but_system_domain.dl),
  [shell processes](../track/shell/shell_plain_spawns_that_hold_shell.dl)).
* **One heavy client, or one failure, can end the storage or file
  service, or reset the machine.** A client within its declared limits
  can make a shared file owner grow without bound, because the owner runs
  under no heap bound. Where it serves `/data` or `/tmp`, that ends the
  domain that serves it: its other clients see errors, `/tmp` restarts empty and `/data`
  loses the writes that were not yet durable. In the system domain
  (`/dev`, `/svc`, `/svc/start`, a console line) it resets the machine.
  And on 0.2, where a domain's memory limit is not enforced (see above),
  it can first use up the machine's memory. Any end of the volume process or
  of the block driver's device ends the whole storage domain, every
  partition's driver with it, and six in ten minutes hold it down
  ([files tracker item](../track/release/files_storage_serving_domain_memory.dl);
  [storage tracker item](../track/storage/storage_domain_volume_block_driver.dl)).
* **A crash dump of the storage domain can hold file contents.** When
  the volume fails, the domain halts and its crash dump goes to its crash
  area. No process of the domain is marked sensitive, so the dump can
  hold sectors of `/data`, whatever they contain
  ([tracker item](../track/storage/storage_domain_file_data_in_crash_dumps.dl)).
* **The storage domain can make machine code.** On both boards and in
  the website's image it runs the BeamAsm image, OTP's JIT, because that
  takes a small `dets` write and sync on `/data` from 55.6 to 48.2 ms
  on the Raspberry Pi 4, 13 percent less. The domain parses what the
  card or disk holds: its partition table, the FAT volume your login
  keys are read from and the data partition's F2FS image. On the Pi 4
  it also parses the WiFi chip's SDIO answers, which a chip whose
  firmware was taken over from the air controls. So a memory-safety bug
  in its native code that a crafted card or such a chip reaches finds
  the right to make code and run it there; on the interpreter image it
  could still run the domain's existing code against the domain's own
  authority, but could not add machine code, which makes it harder to
  exploit. Either way it reaches no more than the domain holds, which
  on 0.2 includes the disk's controller (the SD controller on the
  Pi 4), and that can write all of memory, as the IOMMU item above
  says. What still holds: no mapping the root service
  makes for a domain is writable and executable at once (the root's own
  window onto every page is), the JIT compiles only the Erlang modules
  the domain loads and never what it reads from the card, a system
  partition's blocks are checked against the image's hash tree before
  anything parses them, and the system domain and command domains run
  no JIT. On 0.2's Fiasco the difference between the images is small:
  any domain, on either image, can map memory it wrote as code, so such
  a bug can add machine code either way
  ([FD8](fiasco-downsides.md#fd8-any-domain-can-run-code-it-wrote);
  [tracker item](../track/liberx/security_residual_lets_every_liberx.dl)).
  The domain holds only its devices and the facets the manifest grants
  it ([design](../design-runtime.md#who-may-make-code);
  [tracker item](../track/storage/security_residual_storage_domain_makes_code.dl)).
* **Copying files to the card from a computer can break its boot
  record.** A computer that writes the `ERXOS` volume, for
  `authorized_keys` or its own metadata files, may put data beside the
  boot-selection record, and a card pulled mid-copy can tear the record.
  The card then does not boot until it is written again
  ([tracker item](../track/storage/storage_host_writing_beside_boot.dl);
  [design-storage.md](../design-storage.md#removable-media-fat)).
* **A directory swapped for a link during `rm -r` can send its deletes
  elsewhere.** A program's request from a directory it opened, as `rm -r`
  and `find -delete` make, finds that directory again by its name. If
  another program replaces the directory with a link while the walk runs,
  the later deletes follow the link into whatever directory it names that
  the walking program can write, and a directory renamed meanwhile is
  not followed to its new name.
  Do not move or replace directories in a tree while `rm -r` or `find
  -delete` runs in it
  ([design-file-requests.md](../design-file-requests.md);
  [tracker item](../track/files/programs_dir_open_resolves_by_name.dl)).

## Bluetooth

* **`bleuart` gives anyone in radio range root's shell.** On the Pi 4's
  development build with `bleuart` on, any client of Nordic's UART service
  gets the command shell with no pairing and no login. The link is not
  encrypted, so anyone in range can read what is typed and what the shell
  writes, and one client can hold the machine's only connection. It is off
  on the published card and on by default on a card you build yourself.
  `service bleuart stop` turns it off for the running boot, and
  `service bleuart disable` keeps it off at later boots
  ([design-bluetooth.md](../design-bluetooth.md#the-console)). From 0.3 the
  client gets a shell as `remote` instead of `root`, in a session of its own
  ([design-login.md](../design-login.md#risks-and-open-decisions), 5 and 6).
* **Bluetooth bond keys are plain files on the data partition.** Anyone
  with a copy of the card reads them, and a forgotten bond's keys can
  stay there until the next successful write
  (tracker items [the release store](../track/bluetooth/bluetooth_blocks_release_store.dl), [forgotten bonds](../track/bluetooth/bluetooth_forgotten_bond_keys_can_stay.dl), [late puts](../track/bluetooth/bluetooth_development_store_late_put.dl)).
* **The Pi 4's Bluetooth domain may make code.** It runs the BeamAsm
  image, so a memory-safety bug in its native code that a radio in range
  reaches finds the right to make code there, with no measured gain to
  pay for it. It moves to the interpreter image once the Bluetooth suite
  and a pairing pass on the Pi 4
  ([design](../design-runtime.md#who-may-make-code);
  [tracker item](../track/bluetooth/security_residual_bt_domain_makes_code.dl)).

## Wi-Fi

* **The Wi-Fi domain holds your networks' keys.** On the Pi 4 the key
  holder is a process of the Wi-Fi domain itself, so a break of the
  domain's frame parsers could read a network's password equivalents and
  enroll a network. The keys sit unsealed in a file of the domain's
  own tree on the data partition, readable by root's session and from a
  copy of the card. Root's `wlankey` derives a passphrase in the
  session, so the passphrase itself never enters the domain. A restart
  of the Wi-Fi domain can also forget a network's pending request never
  to fall back from WPA3 to WPA2, so an access point in radio range can
  then offer the weaker one
  ([design-wifi.md](../design-wifi.md#decisions);
  [tracker item](../track/network-stack/wifi_key_holder_before_release_placement.dl)).
* **With `sys:log` on, the chip process's debug log holds the network's
  keys.** The Wi-Fi chip process keeps the keys of each `set_keys`
  request in the clear while it loads them into the chip, and its crash
  report and the formatted part of `sys:get_status` show none of them.
  But once an operator turns on `sys:log` for that process,
  `sys:get_status` also returns OTP's own debug options unformatted, and
  that log holds the recent `set_keys` requests and states, key buffers
  included, and `sys:log(Process, print)` writes them to the terminal.
  The `sys` calls work only from inside the Wi-Fi domain
  ([design-wifi.md](../design-wifi.md#security);
  [tracker item](../track/network-stack/wifi_chip_process_keys_in_sys_debug_log.dl)). Leave `sys:log` off for that
  process.
* **No limit on SAE password guesses through the key holder.** A
  compromised Wi-Fi domain can test guesses of a network's SAE password
  through the key holder's `sae_commit` and `sae_key` without a rate
  limit ([design-wifi.md](../design-wifi.md#credentials);
  [tracker item](../track/network-stack/wifi_no_rate_limit_on_sae_guesses.dl)).
* **WPA3's arithmetic is not constant-time throughout.** A peer in radio
  range who can time the machine's answers over the air could learn
  something about a WPA3-SAE exchange
  ([design-wifi.md](../design-wifi.md#security);
  [tracker item](../track/network-stack/crypto_sae_key_sum_branches_on_password.dl)).
* **WPA3's arithmetic runs on a normal scheduler.** The crypto library's
  `sae_pt/3` and `sae_key/5` run as ordinary native calls, not on a
  dirty scheduler, so a call that runs long holds its scheduler and
  delays the other processes of the Wi-Fi domain's runtime on it. How
  long they take on the Raspberry Pi 4 is not measured, and the plan is
  to move them to the dirty CPU schedulers if a call passes 1 ms
  ([tracker item](../track/network-stack/crypto_sae_nifs_run_on_normal_scheduler.dl)).

## The network stack

* **The network domain can make machine code.** On both boards and in
  the website's image it runs the BeamAsm image, OTP's JIT, because that moves a TCP stream 14 to 16 percent
  faster on the Raspberry Pi 4 (36.1 against 31.7 MiB/s in, 32.9
  against 28.4 out). The domain parses every packet from the network,
  so a memory-safety bug in its native code that a packet reaches finds
  the right to make code and run it there; on the interpreter image it
  could still run the domain's existing code against the domain's own
  authority, but could not add machine code, which makes it harder to
  exploit. Either way it reaches no more than the domain holds, which on
  0.2 includes a network device that can write all of memory, as the
  IOMMU item above says. What
  still holds: no mapping the root service makes for a domain is
  writable and executable at once (the root's own window onto every
  page is), the JIT compiles only the Erlang modules the domain loads
  and never packet data, and the system domain and command domains run
  no JIT. On 0.2's Fiasco the difference between the images is small:
  any domain, on either image, can map memory it wrote as code, so such
  a bug can add machine code either way
  ([FD8](fiasco-downsides.md#fd8-any-domain-can-run-code-it-wrote);
  [tracker item](../track/liberx/security_residual_lets_every_liberx.dl)).
  The domain holds only the network device and the facets the manifest
  grants it
  ([design](../design-runtime.md#who-may-make-code);
  [tracker item](../track/network-stack/security_residual_network_domain_makes_code.dl)).
* **A datagram or echo socket keeps sending from an address the machine
  lost.** As in FreeBSD, the source address of a raw or datagram socket is
  checked against the machine's addresses once, when the socket is bound.
  A socket bound to an address that
  the machine later loses, as with a new DHCP lease or a removed address,
  keeps sending from it, and that address may by then belong to another
  host. An echo socket may also send it to a broadcast address. The
  exposure is to the network, which sees packets with a wrong source,
  and to the other host, whose address is used
  ([tracker item](../track/network-stack/network_stack_bound_sources.dl)).
* **A peer on one link can take another link's traffic by answering
  first.** When two interfaces' routes tie, the one published first
  wins. A rogue DHCP server that leases the machine an address inside
  another interface's subnet, or a router that advertises one IPv6
  prefix on two links, wins the tie if its route is published first,
  and keeps it after the other interface restarts, so traffic meant for
  the other link goes out on the rogue one
  ([design](../design-network-stack.md#addresses-and-routes);
  [tracker item](../track/network-stack/net_route_ties_first_published_order.dl)).

## The console and your terminal

* **A program's output reaches your terminal unchanged,** as on any UNIX
  system, so what it prints can change the terminal's state. It can
  switch on a keyboard mode in which `Ctrl-G` no longer arrives as the
  console's menu key, so you cannot reach the menu until you reset the
  terminal; a terminal that reports text a program chose, such as a
  window title, lets the program type at the console line; and output
  already sent to the line can still appear after `Ctrl-G` or `detach`,
  where it can draw a false prompt
  (tracker items [keyboard modes](../track/shell/console_line_keyboard_modes.dl), [terminal reports](../track/shell/console_line_terminal_reports.dl), [late output](../track/shell/console_line_after_it_comes_back.dl)).

## Host tools

* **The board walk does not check the board's SSH host key.** A
  development image makes a new key at every boot, so a host that
  answers at the board's address could falsify the readings the walk
  takes over SSH (temperature, throttling, the ARM clock) or answer
  `reboot` with success while the board stays up. Benchmark numbers
  come from the console log, and the SSH session forwards nothing
  ([tracker item](../track/release/board_walk_ssh_board_does_not_check_host.dl)).

## Pipes

* **A pipe can return records in the wrong order.** The reader merges the
  records of a pipe's writers by clock readings. On a board whose
  nanosecond clock comes from a slower counter, two readings can be
  equal, and the merge then reads the lower write end first, so a record
  written after another's publication can be read before it. The reader
  gets a wrong order as a right one
  ([design-pipes.md](../design-pipes.md#reading-and-merging);
  [tracker item](../track/shell/pipes_pi6_equal_clock_readings.dl)).

## Time

* **Network time is not authenticated.** The NTP server `ntpd` uses, or
  anyone on the path to it, can set the machine's clock, so a certificate
  that expired is accepted for as long as the clock is held back. The
  first sample of a boot may step the clock any distance; a sample that
  steers the clock exactly onto the build's date, or root setting it
  there, earns the next sample that freedom again, which the design
  allows only once per boot
  ([design-time.md](../design-time.md#security);
  tracker items
  [network time](../track/network-stack/network_time_unauthenticated_ntp_server.dl),
  [a step onto the floor](../track/runtime/clock_is_re_entered_by_step_onto_floor.dl)).
* **The clock is approximate until `ntpd` or root sets it.** It starts at
  the build's date at each boot, so a certificate that expired since the
  build is accepted until then
  ([design-time.md](../design-time.md#security);
  [tracker item](../track/runtime/clock_approximate_start_in_release_build.dl)).

## What a peer on the network or in radio range can do

These need no hostile program, only a peer: a device on your local
network for the first, any host the machine exchanges traffic with, or
that can reach a port it listens on, for the second, and a phone in radio
range for the last. Each refuses or degrades service, or leaks only what
the link already carried, except the last, which can hand one phone's
packets to another.

* A device on your local network can fill the machine's neighbour table
  and its IPv6 prefix list until reboot, send blind acknowledgements that
  the TCP stack does not rate-limit, and send a forged "packet too big"
  report that lowers a connection's segment size for good (tracker items
  [neighbour table](../track/network-stack/network_learnt_sender_takes_only_free.dl),
  [prefix list](../track/network-stack/network_on_link_sender_that_passes.dl),
  [blind acknowledgements](../track/network-stack/erx_net_tcp_input_out_window_segment.dl),
  ["packet too big"](../track/network-stack/erx_net_tcp_icmp_time_wait_inherited.dl)).
* A peer that sends fast, or reads fast from large answers, on a few
  connections, such as a fast server you download from, can take all the
  room your session's network grant has for growing buffers, which every
  program of the session shares, the SSH daemon included. Connections
  opened meanwhile, and any connection refused that growth once, keep
  their first, smaller windows and run slower for as long as they last.
  Closing the large transfers frees the room for new connections only, so
  reopen the slow ones. Nothing sums what all the grants may hold against
  the network domain's memory either, so peers that open connections to
  the services the machine listens on can, beside the machine's own
  connections, make the network domain hold more than its 36 MiB, out of
  the machine's free memory, since a domain's memory limit is not enforced
  (see above). When that memory runs out, the network domain or another
  domain fails, and the network domain's restart drops every connection
  (tracker items
  [buffer growth](../track/network-stack/network_autosized_buffers_hold_grant_room.dl),
  [the grants' sum](../track/network-stack/network_grant_limits_net_facet_row_are.dl)).
* Packets still queued when a Bluetooth phone disconnects can reach the
  next phone the radio gives the same link number
  ([tracker item](../track/bluetooth/bluetooth_acl_packets_on_line_at.dl)).

## Not listed

Every open security residual, as `tools/track --tag security_residual`
lists them, is either on this page or in one of these groups, each with
its reason for leaving it out and links to the items it leaves out.
`make check` refuses the page if an open residual is linked nowhere on
it, or if it links a tracker item that is closed
(`tools/lib/erx/security_limits.rb`):

* **They need hostile code on the machine: a hostile program, a domain
  already broken into, or system-domain code that misuses its own
  authority.** 0.2 runs trusted code only. A domain that parses network,
  radio or media input can still be broken into through a flaw in its
  parsers; what such a domain can then reach is bounded by the IOMMU
  item above, which already gives up all of memory, and these items only
  add what it could do more easily. Among them: the per-domain limits of
  the Fiasco backend (a domain's gates, `/tmp` directory opens, atoms
  from refused loads), forged process identifiers, references and
  message origins, group leaders, monitors and file-server answers
  across domains, the funnel's queues and the control records, a
  sender's binaries held by a receiver that stops reading, what a driver
  may open or write through the device interface, and the devices a
  driver's window reaches that the platform record does not list,
  device-window, pin-window and console takeovers by system-domain code,
  a grant's share of the network's sockets and of its unresolved
  neighbours, a socket bound over another domain's wildcard socket, a
  facet's request limits, a grantee that makes the network or storage
  domain restart its link, a client that floods or stalls a file,
  display, window or log service, a process that outlives
  its pixel range and draws into another client's, a web domain that
  floods its facet, an app that hears every phone's link events, CPU a
  runtime spends on other CPUs by posting wakes in a loop, timing and
  counting channels between programs (the kernel's lock releases, the
  machine's memory figure, its CPU count, a file server's version
  counter and share), a key copy left in freed memory, and the storage
  domain's windows and write authority.
  Tracker items:
  [blocks_release_gate_notice_liberx](../track/liberx/blocks_release_gate_notice_liberx.dl),
  [bluetooth_link_events_reach_every_app](../track/bluetooth/bluetooth_link_events_reach_every_app.dl),
  [code_service_atoms_from_loads](../track/domains/code_service_atoms_from_loads.dl),
  [console_lost_output_lines](../track/shell/console_lost_output_lines.dl),
  [device_nif_otp_erts_emulator_nifs_erxos_erx](../track/runtime/device_nif_otp_erts_emulator_nifs_erxos_erx.dl),
  [device_nif_otp_erts_emulator_nifs_erxos_erx_c](../track/runtime/device_nif_otp_erts_emulator_nifs_erxos_erx_c.dl),
  [device_nif_virtio_gpu_requests_on](../track/runtime/device_nif_virtio_gpu_requests_on.dl),
  [display_layout_work_in_erx_screen](../track/display/display_layout_work_in_erx_screen.dl),
  [domains_control_records_domain_that](../track/domains/domains_control_records_domain_that.dl),
  [domains_funnel_until_rt8_adds_queue](../track/domains/domains_funnel_until_rt8_adds_queue.dl),
  [domains_slice_pins_sender_binary](../track/domains/domains_slice_pins_sender_binary.dl),
  [facet_limits_in_create_spec](../track/liberx/facet_limits_in_create_spec.dl),
  [facet_replacement_own_link_ends_link_by](../track/release/facet_replacement_own_link_ends_link_by.dl),
  [fiasco_aarch64_spin_lock](../track/release/fiasco_aarch64_spin_lock.dl),
  [fiasco_backend_fiasco_vcpu_state_area](../track/fiasco/fiasco_backend_fiasco_vcpu_state_area.dl),
  [fiasco_backend_on_board_pin_window](../track/fiasco/fiasco_backend_on_board_pin_window.dl),
  [fiasco_backend_system_domain_device](../track/fiasco/fiasco_backend_system_domain_device.dl),
  [file_clients_alias_stays_active_until](../track/storage/file_clients_alias_stays_active_until.dl),
  [file_handler_tmp_dir_opens_erlang_label](../track/files/file_handler_tmp_dir_opens_erlang_label.dl),
  [files_domain_file_version_counter_as](../track/storage/files_domain_file_version_counter_as.dl),
  [files_flood_frames_at_tree_owner](../track/storage/files_flood_frames_at_tree_owner.dl),
  [forged_pids_erx_owner_1](../track/domains/forged_pids_erx_owner_1.dl),
  [funnel_down_is_matched_by_reference](../track/domains/funnel_down_is_matched_by_reference.dl),
  [grant_takes_keeper_answer_at_wait_erlang](../track/storage/grant_takes_keeper_answer_at_wait_erlang.dl),
  [host_link_web_facet_casts](../track/web/host_link_web_facet_casts.dl),
  [liberx_system_dom_boot_view_c_boot](../track/liberx/liberx_system_dom_boot_view_c_boot.dl),
  [namespace_facet_mount](../track/domains/namespace_facet_mount.dl),
  [network_erx_net_if_core_erx_lltable](../track/network-stack/network_erx_net_if_core_erx_lltable.dl),
  [network_portable_erx_bytes_siphash24_2](../track/network-stack/network_portable_erx_bytes_siphash24_2.dl),
  [network_sockets_socket_bound_specific](../track/network-stack/network_sockets_socket_bound_specific.dl),
  [pixel_area_zero_before_reuse](../track/display/pixel_area_zero_before_reuse.dl),
  [runtime_group_leaders_toward_another](../track/runtime/runtime_group_leaders_toward_another.dl),
  [runtime_local_decode_echoed_reference](../track/runtime/runtime_local_decode_echoed_reference.dl),
  [runtime_origins_reply_needs_no_check](../track/runtime/runtime_origins_reply_needs_no_check.dl),
  [runtime_reads_pid_creation_alone_while](../track/release/runtime_reads_pid_creation_alone_while.dl),
  [runtime_system_domain_safe_decode](../track/runtime/runtime_system_domain_safe_decode.dl),
  [scheduler_budgets_group_charge](../track/kernel/scheduler_budgets_group_charge.dl),
  [scheduler_track_k_m11](../track/kernel/scheduler_track_k_m11.dl),
  [serving_core_recency_channel](../track/files/serving_core_recency_channel.dl),
  [session_window_terminal_relay](../track/session/session_window_terminal_relay.dl),
  [shapes_g3_display_memdraw_display](../track/display/shapes_g3_display_memdraw_display.dl),
  [shell_console_who_may_take_console](../track/shell/shell_console_who_may_take_console.dl),
  [shell_relay_open_holder_by_construction](../track/shell/shell_relay_open_holder_by_construction.dl),
  [storage_domain_write_authority](../track/storage/storage_domain_write_authority.dl),
  [storage_window_served_another_domain](../track/storage/storage_window_served_another_domain.dl),
  [what_grantee_can_make_serving_domain](../track/release/what_grantee_can_make_serving_domain.dl).
* **They need a hostile or misbehaving device, or a disk or card someone
  crafted.** Your media and devices are yours: the FAT directory writer
  against a device that answers a sector differently twice, a Bluetooth
  controller that adds parameters to an event, an input device that
  breaks its queue again and again, a PCIe bridge the firmware set up,
  and the SD driver's cache option, which is off by default.
  Tracker items:
  [bluetooth_octets_past_hci_event](../track/bluetooth/bluetooth_octets_past_hci_event.dl),
  [erx_blk_sd_sd_cache_option_restart_cmd0](../track/release/erx_blk_sd_sd_cache_option_restart_cmd0.dl),
  [input_drivers_count_toward_display](../track/display/input_drivers_count_toward_display.dl),
  [pcie_bus_numbers_root_bus_bridge_walk](../track/release/pcie_bus_numbers_root_bus_bridge_walk.dl),
  [storage_fat_name_placed_from_sector_that](../track/release/storage_fat_name_placed_from_sector_that.dl).
* **They belong to erXos's own kernel, a release build or the SSH
  domain**, none of which 0.2 runs: the kernel's entropy registers and
  residue test and its device binding (Track K), the release manifest's
  refusal of a recording window, and the SSH domain's channel window.
  Tracker items:
  [entropy_generator_burn_on_kernel_objects](../track/runtime/entropy_generator_burn_on_kernel_objects.dl),
  [entropy_generator_registers_secrets_stay](../track/runtime/entropy_generator_registers_secrets_stay.dl),
  [kernel_design_data_model_docs_platforms](../track/kernel/kernel_design_data_model_docs_platforms.dl),
  [kernel_log_limit_is_per_space_ring_is](../track/inspection/kernel_log_limit_is_per_space_ring_is.dl),
  [ssh_channel_window_packet](../track/session/ssh_channel_window_packet.dl),
  [ssh_release_builds_record_volume](../track/session/ssh_release_builds_record_volume.dl).
* **They are checks, tests and tools of the build, not the running
  system.** Chokepoint and build-check rules that a macro or an unusual
  directive could slip past, manifest checks that our own manifests
  already pass, tests and fuzz corpora the design names that are not
  built, benchmark rules, the Bumble test environment, the license
  audit's linker inputs, and how host tools start `git`, which matters
  only for a hostile repository.
  Tracker items:
  [bench_linux_peer_runs_at_thread_default](../track/release/bench_linux_peer_runs_at_thread_default.dl),
  [bench_native_guest_cells_batch_as_fast](../track/release/bench_native_guest_cells_batch_as_fast.dl),
  [bench_statistic_is_trusted_tenth_lives](../track/release/bench_statistic_is_trusted_tenth_lives.dl),
  [bluetooth_bumble_environment_packages](../track/bluetooth/bluetooth_bumble_environment_packages.dl),
  [bluetooth_codecs_compared_with_bumble](../track/bluetooth/bluetooth_codecs_compared_with_bumble.dl),
  [bluetooth_what_makes_domain_bluetooth](../track/bluetooth/bluetooth_what_makes_domain_bluetooth.dl),
  [build_git_started_by_host_tooling](../track/build/build_git_started_by_host_tooling.dl),
  [build_license_audit_fiasco_links](../track/build/build_license_audit_fiasco_links.dl),
  [build_link_input_list](../track/build/build_link_input_list.dl),
  [c_half_it_catches_slip_not_evasion_tools](../track/liberx/c_half_it_catches_slip_not_evasion_tools.dl),
  [chip_process_sends_network_domain_have](../track/release/chip_process_sends_network_domain_have.dl),
  [crypto_is_built_whatever_libcrypto_while](../track/network-stack/crypto_is_built_whatever_libcrypto_while.dl),
  [device_nif_sd_driver_fifo_runs](../track/runtime/device_nif_sd_driver_fifo_runs.dl),
  [fiasco_backend_bodies_boundary](../track/fiasco/fiasco_backend_bodies_boundary.dl),
  [fiasco_backend_bodies_build_checks](../track/fiasco/fiasco_backend_bodies_build_checks.dl),
  [fiasco_backend_boot_inits_in_body](../track/fiasco/fiasco_backend_boot_inits_in_body.dl),
  [fiasco_kernel_upstream_fixes_taken_at](../track/fiasco/fiasco_kernel_upstream_fixes_taken_at.dl),
  [joins_literals_with_tools_lib_erx](../track/kernel/joins_literals_with_tools_lib_erx.dl),
  [lane_reader_chokepoint_in_pages_tools](../track/liberx/lane_reader_chokepoint_in_pages_tools.dl),
  [liberx_boot_page_node_name_is_checked](../track/liberx/liberx_boot_page_node_name_is_checked.dl),
  [liberx_fiasco_backend_erx_exception_kind](../track/fiasco/liberx_fiasco_backend_erx_exception_kind.dl),
  [liberx_wire_emitter](../track/fiasco/liberx_wire_emitter.dl),
  [manifest_abi_manifest_txt_erx_mf_domain](../track/domains/manifest_abi_manifest_txt_erx_mf_domain.dl),
  [manifest_check_line_grants](../track/domains/manifest_check_line_grants.dl),
  [manifest_check_property_8_pin_controller](../track/domains/manifest_check_property_8_pin_controller.dl),
  [manifest_check_rows_signer](../track/domains/manifest_check_rows_signer.dl),
  [manifest_check_who_may_hold_raw_input](../track/domains/manifest_check_who_may_hold_raw_input.dl),
  [namespace_raw_resolved_tables](../track/domains/namespace_raw_resolved_tables.dl),
  [pipe_core_exploration_covers_one_write](../track/shell/pipe_core_exploration_covers_one_write.dl),
  [pipe_shared_page_chokepoint_in_pages](../track/shell/pipe_shared_page_chokepoint_in_pages.dl),
  [raw_word_half_tools_lib_erx_chokepoint](../track/kernel/raw_word_half_tools_lib_erx_chokepoint.dl),
  [root_physical_records_whether_record_is](../track/domains/root_physical_records_whether_record_is.dl),
  [rule_names_tools_lib_erx_chokepoint](../track/kernel/rule_names_tools_lib_erx_chokepoint.dl),
  [usb_usb_domain_holdings](../track/storage/usb_usb_domain_holdings.dl),
  [wifi_fuzz_target_link_host_test_crypto](../track/network-stack/wifi_fuzz_target_link_host_test_crypto.dl),
  [wifi_overrides_stock_configured_makefile](../track/network-stack/wifi_overrides_stock_configured_makefile.dl).
* **They cost availability or accuracy but give no way in, or are not
  exposures of the running system.** Bugs such as a driver that does not
  start at a large cache granule, a session detached for good after its
  terminal restarts, the display domain's restart, which can fail for
  lack of memory until the next boot, the system's Erlang shell ending
  under heavy load when its terminal does not answer in time, a grant
  left failing after its root moves, a machine-stop record that
  names a lock nobody held, calls to another domain's server that wait
  forever because its reply arrives wrapped (the same item's other half,
  replies taken without a check of the domain they come from, needs a
  hostile domain), a listing of every domain's processes that comes back
  `partial` while another root session or browser view keeps listing
  them, and input typed or pasted into a session
  faster than it reads, which waits in the session's memory with no bound
  of its own, so only the machine's memory stops it (a domain's memory
  limit is not enforced, as above); Bluetooth protocol details that refuse or
  stall but expose nothing; design decisions awaiting confirmation; an
  error in a design document; features 0.2 does not have (the network
  carrier between machines, `tools/erx web --open`, the SSH domain in the
  demo image); and the web site's missing Content Security Policy.
  Tracker items:
  [bluetooth_att_server_smaller_gaps](../track/bluetooth/bluetooth_att_server_smaller_gaps.dl),
  [bluetooth_gatt_declarations_smaller_gaps](../track/bluetooth/bluetooth_gatt_declarations_smaller_gaps.dl),
  [bluetooth_reconnection_security_request](../track/bluetooth/bluetooth_reconnection_security_request.dl),
  [config_platforms_qemu_virt_json_erlang](../track/display/config_platforms_qemu_virt_json_erlang.dl),
  [console_restarted_relay](../track/shell/console_restarted_relay.dl),
  [design_decisions_made_on_user_behalf](../track/domains/design_decisions_made_on_user_behalf.dl),
  [device_nif_only_driver_accesses_go_otp](../track/runtime/device_nif_only_driver_accesses_go_otp.dl),
  [device_nif_otp_erts_emulator_nifs_erxos](../track/runtime/device_nif_otp_erts_emulator_nifs_erxos.dl),
  [docs_design_fiasco_md_device_records](../track/site/docs_design_fiasco_md_device_records.dl),
  [domain_service_display_domain_end_keeps](../track/domains/domain_service_display_domain_end_keeps.dl),
  [domain_service_erx_srv_build_7_start](../track/domains/domain_service_erx_srv_build_7_start.dl),
  [erx_console_terminal_0_domain_line_is](../track/shell/erx_console_terminal_0_domain_line_is.dl),
  [erx_fs_grant_client_grant_whose_is](../track/storage/erx_fs_grant_client_grant_whose_is.dl),
  [fault_address_rule_twice](../track/fiasco/fault_address_rule_twice.dl),
  [fiasco_backend_failed_start_after_ex](../track/fiasco/fiasco_backend_failed_start_after_ex.dl),
  [files_mark_on_tree_domain_serves_for](../track/apps/files_mark_on_tree_domain_serves_for.dl),
  [files_path_named_grant_moved_root](../track/storage/files_path_named_grant_moved_root.dl),
  [host_tool_front_end_tools_erx_web_open](../track/build/host_tool_front_end_tools_erx_web_open.dl),
  [include_erx_dom_h_erx_dom_devices_max](../track/domains/include_erx_dom_h_erx_dom_devices_max.dl),
  [inspect_service_runtime_agent_leg](../track/inspection/inspect_service_runtime_agent_leg.dl),
  [network_tcp_time_wait_configuration](../track/network-stack/network_tcp_time_wait_configuration.dl),
  [origins_from_other_machines](../track/storage/origins_from_other_machines.dl),
  [pass_whose_fails_spuriously_kern_arm_64](../track/fiasco/pass_whose_fails_spuriously_kern_arm_64.dl),
  [platforms_qemu_fw_cfg_device_virt](../track/drivers/platforms_qemu_fw_cfg_device_virt.dl),
  [runtime_origins_edit_16_wraps_every](../track/runtime/runtime_origins_edit_16_wraps_every.dl),
  [session_tty_input_each_is_checked_at_4](../track/session/session_tty_input_each_is_checked_at_4.dl),
  [ssh_browser_demo_manifest](../track/session/ssh_browser_demo_manifest.dl),
  [tests_system_domain_suite_4_cpu_cell](../track/build/tests_system_domain_suite_4_cpu_cell.dl),
  [website_page_has_no_content_security](../track/site/website_page_has_no_content_security.dl).
* **Fiasco's other downside rows.** [What Fiasco lacks](fiasco-downsides.md)
  sorts the rows into two groups: those a development build makes moot,
  because they need a hostile program or cannot be reached from a
  program at all, and those that still matter. Of the rows that still
  matter, this page repeats FD12, FD15, FD25, FD29, FD31, FD33 and FD35. The
  others cost speed, memory or availability, hide what you could see
  when something breaks, or make a trusted program behave differently;
  none lets anyone in or reads anything out.
* **They differ only once sessions have users other than root.** In 0.2
  every session is root's, so the kernel log that every holder of scope
  `all` reads, and `ping`'s root limits for every session, give no
  session more than root already has.
  Tracker items:
  [kernel_log_has_no_reader_gate_on_fiasco](../track/inspection/kernel_log_has_no_reader_gate_on_fiasco.dl),
  [shell_every_session_is_root_so_ping](../track/shell/shell_every_session_is_root_so_ping.dl).

`tools/track --tag security_residual` lists the open residuals, one
line each; `tools/track ID` prints one with its prose and links.
