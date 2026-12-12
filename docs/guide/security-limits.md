# Security limits of 0.2

0.2 is a development build: it prints `development build: trusted code
only` at boot and must run trusted code only. This page lists what a
user of 0.2 is exposed to even when the machine runs only trusted code,
in plain words, so you can decide where to put it. Each item names the
design section or `docs/track` item that records it. The release notes link
to this page, so there is one list, and to the
[downsides table](../design-fiasco.md#downsides-against-erxoss-kernel),
which is what Fiasco, the kernel 0.2 runs on, lacks against erXos's own
kernel.

Keep the machine off networks and out of radio range of people you do
not trust, keep the card with you, and do not run code you did not write
or read on it.

## The kernel and the hardware

* **A program can reach beyond its domain.** Fiasco and the root service
  do not yet enforce every limit and right the design gives a domain (the
  per-domain limits and the rights of each handle), and a development
  build carries grants a release build does not. Isolation holds against
  mistakes, not against a program that means to break out
  ([TODO items](../track/fiasco.dl);
  [downsides table](../design-fiasco.md#downsides-against-erxoss-kernel)).
* **A domain's memory limit is not enforced.** The root service hands a
  domain pages until the machine has none left, whatever the `memory`
  of its limits says, so a program that keeps allocating, even by
  mistake, can use up all of the machine's memory, and other domains and
  the root service then fail. The domain's own usage is reported as
  unsupported; only the system domain's figure for the whole pool counts
  it
  ([TODO item](../track/fiasco.dl);
  [design](../design-fiasco.md#memory-and-budgets)).
* **Fiasco is not watched for upstream security fixes.** 0.2 ships
  without the monthly review of the upstream project's changes, so a
  defect its maintainers fixed after the imported commit may still be
  there. The first release build starts the review
  ([TODO item](../track/fiasco.dl);
  [design](../design-fiasco.md#upstream-security-fixes)).
* **Fiasco does not refuse a mapping that is writable and executable at
  once.** The patch that makes it refuse one follows 0.2, so the rule that
  no page is both rests on the root service's code alone
  ([TODO item](../track/fiasco.dl);
  [design](../design-fiasco.md#the-releases-fiasco-build)).
* **No device of either platform is behind an IOMMU in 0.2.** A device that
  can write all of memory by itself puts the domain that drives it in the
  trusted base, so a flaw in the network, storage or USB domain, which
  parse packets, disk contents and USB input, reaches all memory. The
  evidence that the handover to the system is safe is also not yet
  recorded for the boards. A device the firmware left running can write
  memory until its driver resets it
  ([FD12](../design-fiasco.md#downsides-against-erxoss-kernel);
  [DMA](../design-platforms.md#dma);
  [TODO items](../track/fiasco.dl)).
* **A flood from the network can take CPU from other domains.** On
  Fiasco the network domain's CPU share and its limit on incoming
  traffic are records, not enforced, and no domain has a wall around it
  ([TODO item](../track/fiasco.dl);
  [downsides table](../design-fiasco.md#downsides-against-erxoss-kernel)).
* **A hardware error can be blamed on the wrong domain, and some hangs
  last until the power is cycled.** An error a device raises while a
  domain is in the kernel, or from a write it posted earlier, is
  reported to whichever thread runs next, so it can end another domain's
  task. When a driver domain ends while its interrupt fires on another
  CPU, that CPU can stop taking interrupts and hang without a message.
  On the Raspberry Pi 4 the hardware watchdog is armed only once the
  root's watchdog thread runs, so a hang in the firmware or early in
  Fiasco's boot stays until you cycle the power
  ([TODO item](../track/fiasco.dl);
  [watchdog](../design-fiasco.md#the-watchdog)).
* **A misbehaving device can take the machine down.** Fiasco's interrupt,
  exception and asynchronous-error code is checked by what a program does,
  not by what a device does, so a device that misbehaves, or a driver that
  makes it misbehave, such as a storm of interrupts on one line, may hang
  or panic Fiasco and end the machine instead of only the driver's domain
  ([FD33](../design-fiasco.md#downsides-against-erxoss-kernel);
  [TODO item](../track/drivers.dl)).
* **Idle CPUs sleep no deeper than a plain wait, and every CPU clock stands
  at its sustained level.** Fiasco reports no idle time and enters no deeper
  idle state, so a machine on a battery draws more power than it needs, and
  a program that states an energy allowance is refused. A board on mains
  power whose record states no cost for its levels, the Raspberry Pi 4
  among them, sees no difference
  ([FD35](../design-fiasco.md#downsides-against-erxoss-kernel)).
* **On the Raspberry Pi 4, a kernel message can damage the console.**
  Fiasco writes its own messages to the same UART the console driver
  reads. A message written while the driver has paused input can hide
  that the UART's buffer overran, so a damaged line is read as whole,
  or can undo the pause or the resume, so the console stops reading
  until output next polls the UART
  ([TODO item](../track)).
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
  ([TODO item](../track/fiasco.dl)).
* **The console logs root in with no login**, and the host link's web
  front end hands root's console line to a browser
  ([design-live.md](../design-live.md#the-console)). Whoever reaches the
  console reaches root, and every view the browser opens reads the
  machine-wide paths of `/proc`, the kernel log among them
  ([TODO item](../track/web.dl)). A person or
  application that never enrolled can be enrolled by whoever reaches a
  console line first
  ([TODO item](../track/session.dl)).

## SSH and login

* **The SSH host key is a plain file.** It is made at the first boot in
  `/data/ssh`. Anyone who can read the data partition can copy it and pose
  as the machine to your SSH clients. The vault, after 0.2, closes it
  ([design-ssh.md](../design-ssh.md#login-keys);
  [TODO item](../track/session.dl)).
* **SSH runs in root's own session, with root's authority.** OTP's SSH
  daemon, its transport and authentication included, is network-facing
  code that runs in root's session on port 2222, so a flaw in it that is
  reached before login is root's session. Root's session also holds a
  read-only grant of the card's login keys, which the daemon reads at
  boot to import them. A separate SSH domain on port 22 comes in 0.3 and
  removes both ([design-ssh.md](../design-ssh.md#stages), H8;
  [TODO items](../track/session.dl)).
* **SSH and `bleuart` let `root` in remotely.** On 0.2's published images
  a login over SSH, and a connection to `bleuart` where it is on, is a
  login as `root`, with root's whole session: the machine's control, code
  loading, the clock, the raw drives and the radios. From 0.3 no published
  image lets `root` in over the network or a radio: SSH and `bleuart` log
  in a principal `remote`, whose session holds none of those
  ([design-login.md](../design-login.md#who-comes-in-remotely),
  [TODO item](../track/session.dl)).
* **Root's session can write the login keys, and so can anyone who
  holds the card.** In 0.2 the login keys are root's, the lines of
  `/root/.ssh/authorized_keys` on the data partition, which the first boot
  imports from the card. Whatever runs in root's session can add a key
  there that lasts, and whoever can write the card can make themselves
  root. From 0.3 the keys are `remote`'s, the SSH domain reads the card's
  keys itself and the copy goes
  ([design-ssh.md](../design-ssh.md#login-keys-on-the-medium),
  H8). Until then the keys are only as sound as the storage domain that
  reads the card's file and serves them.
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
  [TODO item](../track/session.dl)).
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
  [system domain item](../track/domains.dl);
  [apps item](../track/apps.dl)).
* **A flood of unauthenticated SSH connections can refuse others.** It
  fills the 64 connection slots for 120 seconds at a time. It refuses; it
  lets no one in ([TODO item](../track/session.dl)).

## Data on the card

* **Root's session reaches the whole data partition.** A development
  build gives root's sessions all of `/data`, read and write, past the
  services that own parts of it. They can rewrite, truncate or forge the
  system log's store, kernel records included, so its attribution holds
  only for what no such session touched. They can put terminal controls
  into a stored log file that `cat /var/log/messages` then writes to your
  terminal. And they can add, change or remove an installed package under
  `/data/packages`
  ([log TODO item](../track/inspection.dl);
  [package TODO item](../track/apps.dl);
  [design-log.md](../design-log.md#the-store)).
* **An installed package's signature is not checked.** No Ed25519
  verifier runs on the machine yet, so the check only requires that the
  package header names a trusted key, and a key is public. Anyone who
  can write the data partition can make a package of their own accepted,
  and it shows signer `unchecked`
  ([TODO item](../track/apps.dl);
  [design-packaging.md](../design-packaging.md#the-package)).
* **Removing an app does not remove its data, and no command does yet.**
  Removing a package keeps its app's directory on purpose, so that
  installing it again finds its data where it was, and `service NAME
  purge` is meant to remove the data as well. It removes nothing until
  the storage service offers `remove_app`. The data of an app you removed
  stays on the data partition, and so in every copy of the card, until
  root's session deletes the app's directory under `/data/apps`
  ([design-packaging.md](../design-packaging.md#invariants), PK4;
  [TODO item](../track/apps.dl)).
* **An ordinary crash can write another domain's bytes into the system
  log.** The system domain does not filter the reports of its own
  processes, so the supervisor's report of a child that ended quotes
  the child's exit reason as it is, and a crash report can include the
  mailbox of a process marked sensitive. A process of the system domain
  that holds another domain's bytes keeps them out of its reports only
  through its own `format_status/1`. Other events pass whole too, among
  them events a legacy `error_logger` call raises. The log is stored on
  `/data` ([TODO item](../track/inspection.dl)).
* **One heavy client, or one failure, can end the storage or file
  service.** A client within its declared limits can end a shared file
  owner's domain, because the owner runs under no heap bound, and then
  its other clients see errors, `/tmp` restarts empty and `/data` loses
  the writes that were not yet durable. Any end of the volume process or
  of the block driver's device ends the whole storage domain, every
  partition's driver with it, and six in ten minutes hold it down
  ([files TODO item](../track/release.dl);
  [storage TODO item](../track/storage.dl)).
* **A crash dump of the storage domain can hold file contents.** When
  the volume fails, the domain halts and its crash dump goes to its crash
  area. No process of the domain is marked sensitive, so the dump can
  hold sectors of `/data`, whatever they contain
  ([TODO item](../track/storage.dl)).
* **Copying files to the card from a computer can break its boot
  record.** A computer that writes the `ERXOS` volume, for
  `authorized_keys` or its own metadata files, may put data beside the
  boot-selection record, and a card pulled mid-copy can tear the record.
  The card then does not boot until it is written again
  ([TODO item](../track/storage.dl);
  [design-storage.md](../design-storage.md#removable-media-fat)).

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
  ([TODO item](../track/bluetooth.dl)).

## Wi-Fi

* **The Wi-Fi domain holds your networks' keys.** On the Pi 4 the key
  holder is a process of the Wi-Fi domain itself, so a break of the
  domain's frame parsers could read a network's password equivalents and
  enroll a network. The keys sit unsealed in a file of the domain's
  own tree on the data partition, readable by root's session and from a
  copy of the card. Root's `wlankey` derives a passphrase in the
  session, so the passphrase itself never enters the domain
  ([design-wifi.md](../design-wifi.md#decisions);
  [TODO item](../track/network-stack.dl)).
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
  [TODO item](../track/network-stack.dl)). Leave `sys:log` off for that
  process.
* **No limit on SAE password guesses through the key holder.** A
  compromised Wi-Fi domain can test guesses of a network's SAE password
  through the key holder's `sae_commit` and `sae_key` without a rate
  limit ([design-wifi.md](../design-wifi.md#credentials)).
* **WPA3's arithmetic is not constant-time throughout.** A peer in radio
  range who can time the machine's answers over the air could learn
  something about a WPA3-SAE exchange
  ([design-wifi.md](../design-wifi.md#security);
  [TODO item](../track/network-stack.dl)).
* **WPA3's arithmetic runs on a normal scheduler.** The crypto library's
  `sae_pt/3` and `sae_key/5` run as ordinary native calls, not on a
  dirty scheduler, so a call that runs long holds its scheduler and
  delays the other processes of the Wi-Fi domain's runtime on it. How
  long they take on the Raspberry Pi 4 is not measured, and the plan is
  to move them to the dirty CPU schedulers if a call passes 1 ms
  ([TODO item](../track/network-stack.dl)).

## The network stack

* **The network domain can make machine code.** On both boards and in
  the website's image it runs the BeamAsm image, OTP's JIT, because that moves a TCP stream 14 to 16 percent
  faster on the Raspberry Pi 4 (36.1 against 31.7 MiB/s in, 32.9
  against 28.4 out). The domain parses every packet from the network,
  so a memory-safety bug in its native code that a packet reaches finds
  the right to make code and run it there; on the interpreter image it
  could still run the domain's existing code against the domain's own
  authority, but could not add machine code, which makes it harder to
  exploit. Either way it reaches no more than the domain holds. What
  still holds:
  no page is writable and executable at once, the JIT compiles only the
  Erlang modules the domain loads and never packet data, and the system
  domain and command domains still make no code. On 0.2's Fiasco the
  JIT only makes such a bug easier to exploit, since there any domain
  can run code it wrote
  ([FD8](fiasco-downsides.md#fd8-any-domain-can-run-code-it-wrote)).
  The domain holds only the network device and the facets the manifest
  grants it
  ([design](../design-runtime.md#who-may-make-code);
  [TODO item](../track/network-stack.dl)).
* **A datagram or echo socket keeps sending from an address the machine
  lost.** As in FreeBSD, the source address of a raw or datagram socket is
  checked against the machine's addresses once, when the socket is bound.
  A socket bound to an address that
  the machine later loses, as with a new DHCP lease or a removed address,
  keeps sending from it, and that address may by then belong to another
  host. An echo socket may also send it to a broadcast address. The
  exposure is to the network, which sees packets with a wrong source,
  and to the other host, whose address is used
  ([TODO item](../track/network-stack.dl)).

## The console and your terminal

* **A program's output reaches your terminal unchanged,** as on any UNIX
  system, so what it prints can change the terminal's state. It can
  switch on a keyboard mode in which `Ctrl-G` no longer arrives as the
  console's menu key, so you cannot reach the menu until you reset the
  terminal; a terminal that reports text a program chose, such as a
  window title, lets the program type at the console line; and output
  already sent to the line can still appear after `Ctrl-G` or `detach`,
  where it can draw a false prompt
  ([TODO items](../track/shell.dl)).

## Host tools

* **The board walk does not check the board's SSH host key.** A
  development image makes a new key at every boot, so a host that
  answers at the board's address could falsify the readings the walk
  takes over SSH (temperature, throttling, the ARM clock) or answer
  `reboot` with success while the board stays up. Benchmark numbers
  come from the console log, and the SSH session forwards nothing
  ([TODO item](../track)).

## Pipes

* **A pipe can return records in the wrong order.** The reader merges the
  records of a pipe's writers by clock readings. On a board whose
  nanosecond clock comes from a slower counter, two readings can be
  equal, and the merge then reads the lower write end first, so a record
  written after another's publication can be read before it. The reader
  gets a wrong order as a right one
  ([design-pipes.md](../design-pipes.md#reading-and-merging);
  [TODO item](../track/shell.dl)).

## Time

* **Network time is not authenticated.** The NTP server `ntpd` uses, or
  anyone on the path to it, can set the machine's clock, so a certificate
  that expired is accepted for as long as the clock is held back
  ([design-time.md](../design-time.md#security);
  [TODO item](../track/network-stack.dl)).
* **The clock is approximate until `ntpd` or root sets it.** It starts at
  the build's date at each boot, so a certificate that expired since the
  build is accepted until then
  ([design-time.md](../design-time.md#security)).

## What anyone on your network or in radio range can do

These need no hostile program, only a peer on the same link. Each is
recorded in its subsystem's security residuals
([network](../track/network-stack.dl),
[Bluetooth](../track/bluetooth.dl)) and refuses or
degrades service, or leaks only what the link already carried, except
the first, which redirects traffic.

* **A DHCP server on your network can steer your traffic to another
  network.**
  On a machine with two network interfaces, a DHCP server on the one that
  came up first can teach a classless route (option 121) for the other
  interface's own subnet. Routes of equal prefix and metric rank by the
  order they were installed, so the taught route wins over the other
  interface's own connected route, and that LAN's traffic goes to the
  server's router, which can read or change it. An IPv6 router
  advertisement may do the same; whether it can has not been checked.
  Ranking an interface's own route ahead of the routes a lease or
  advertisement taught would close this
  ([TODO item](../track/network-stack.dl)).
* A device on your local network can fill the machine's neighbour table
  and its IPv6 prefix list until reboot, send blind acknowledgements that
  the TCP stack does not rate-limit, and send a forged "packet too big"
  report that lowers a connection's segment size for good.
* Packets still queued when a Bluetooth phone disconnects can reach the
  next phone the radio gives the same link number.

## Not listed

Every open security residual, as `tools/track --tag security_residual`
lists them, is either on this page or in one of these classes, which a user of 0.2
does not meet:

* **They need a hostile program or a hostile peer domain.** 0.2 runs
  trusted code only. These are the per-domain limits of the Fiasco
  backend and the rights of each handle, forged process identifiers and
  message origins, group leaders and file-server answers across domains,
  the funnel's queues, a driver's interrupt storm, device-window and
  pin-window opens by system-domain code, the limits of a grant (sockets,
  buffers, TIME-WAIT), a socket bound over another domain's wildcard
  socket, an app that hears every phone's link events, a web domain that
  floods its facet, and the storage domain's windows and write
  authority.
* **They need a hostile device, a crafted disk image or a hostile peer
  on a link we do not offer.** Your media are yours: the FAT, F2FS and
  USB parsers, a device that answers a sector differently twice, a PCIe
  bridge the firmware set up, and the SD driver's cache option and board
  probe, which are off by default or only a development setting.
* **They close with a release build, the SSH domain or erXos's own
  kernel.** The per-domain limits and the release manifest's checks
  (clause 9 among them), the release stores for Bluetooth bonds, the
  release clock decision, the package signature verifier, the SSH
  domain and the vault of 0.3 and later, and every residual of erXos's
  own kernel (Track K).
* **They are not exposures of the running system.** Design decisions
  awaiting confirmation, checks and tests of the build tools, the web
  site's missing Content Security Policy, and the display domain's
  restart after a fault, which can fail for lack of memory until the
  next boot: a bug that costs availability, not a way in, tracked in
  [the domain residuals](../track/domains.dl).

`tools/track --tag security_residual` lists the open residuals, one
line each; `tools/track ID` prints one with its prose and links.
