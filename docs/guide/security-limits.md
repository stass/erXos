# Security limits of 0.2

0.2 is a development build: it prints `development build: trusted code
only` at boot and must run trusted code only. This page lists what a
user of 0.2 is exposed to even when the machine runs only trusted code,
in plain words, so you can decide where to put it. Each item names the
design section or `TODO.md` item that records it. The release notes link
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
  ([TODO items](../todo-fiasco.md#security-residuals);
  [downsides table](../design-fiasco.md#downsides-against-erxoss-kernel)).
* **Fiasco is not watched for upstream security fixes.** 0.2 ships
  without the monthly review of the upstream project's changes, so a
  defect its maintainers fixed after the imported commit may still be
  there. The first release build starts the review
  ([TODO item](../todo-fiasco.md#security-residuals);
  [design](../design-fiasco.md#upstream-security-fixes)).
* **Fiasco does not refuse a mapping that is writable and executable at
  once.** The patch that makes it refuse one follows 0.2, so the rule that
  no page is both rests on the root service's code alone
  ([TODO item](../todo-fiasco.md#major-initiatives);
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
  [TODO items](../todo-fiasco.md#security-residuals)).
* **A flood from the network can take CPU from other domains.** On
  Fiasco the network domain's CPU share and its limit on incoming
  traffic are records, not enforced, and no domain has a wall around it
  ([TODO item](../todo-fiasco.md#security-residuals);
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
  ([TODO item](../todo-fiasco.md#security-residuals);
  [watchdog](../design-fiasco.md#the-watchdog)).
* **A misbehaving device can take the machine down.** Fiasco's interrupt,
  exception and asynchronous-error code is checked by what a program does,
  not by what a device does, so a device that misbehaves, or a driver that
  makes it misbehave, such as a storm of interrupts on one line, may hang
  or panic Fiasco and end the machine instead of only the driver's domain
  ([FD33](../design-fiasco.md#downsides-against-erxoss-kernel);
  [TODO item](../todo-drivers.md#security-residuals)).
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
  ([TODO item](../../TODO.md#security-residuals)).
* **The console logs root in with no login**, and the host link's web
  front end hands root's console line to a browser
  ([design-live.md](../design-live.md#the-console)). Whoever reaches the
  console reaches root, and every view the browser opens reads the
  machine-wide paths of `/proc`, the kernel log among them
  ([TODO item](../todo-web.md#security-residuals)). A person or
  application that never enrolled can be enrolled by whoever reaches a
  console line first
  ([TODO item](../todo-session.md#security-residuals)).

## SSH and login

* **The SSH host key is a plain file.** It is made at the first boot in
  `/data/ssh`. Anyone who can read the data partition can copy it and pose
  as the machine to your SSH clients. The vault, after 0.2, closes it
  ([design-ssh.md](../design-ssh.md#login-keys);
  [TODO item](../todo-session.md#security-residuals)).
* **SSH runs in root's own session, with root's authority.** OTP's SSH
  daemon, its transport and authentication included, is network-facing
  code that runs in root's session on port 2222, so a flaw in it that is
  reached before login is root's session. Root's session also holds a
  read-only grant of the card's login keys, which the daemon reads at
  boot to import them. A separate SSH domain on port 22 comes in 0.3 and
  removes both ([design-ssh.md](../design-ssh.md#stages), H8;
  [TODO items](../todo-session.md#security-residuals)).
* **SSH and `bleuart` let `root` in remotely.** On 0.2's published images
  a login over SSH, and a connection to `bleuart` where it is on, is a
  login as `root`, with root's whole session: the machine's control, code
  loading, the clock, the raw drives and the radios. From 0.3 no published
  image lets `root` in over the network or a radio: SSH and `bleuart` log
  in a principal `remote`, whose session holds none of those
  ([design-login.md](../design-login.md#who-comes-in-remotely),
  [TODO item](../todo-session.md#planned-features)).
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
  [TODO item](../todo-session.md#security-residuals)).
* **A flood of unauthenticated SSH connections can refuse others.** It
  fills the 64 connection slots for 120 seconds at a time. It refuses; it
  lets no one in ([TODO item](../todo-session.md#security-residuals)).

## Data on the card

* **Root's session reaches the whole data partition.** A development
  build gives root's sessions all of `/data`, read and write, past the
  services that own parts of it. They can rewrite, truncate or forge the
  system log's store, kernel records included, so its attribution holds
  only for what no such session touched. They can put terminal controls
  into a stored log file that `cat /var/log/messages` then writes to your
  terminal. And they can add, change or remove an installed package under
  `/data/packages`
  ([log TODO item](../todo-inspection.md#security-residuals);
  [package TODO item](../todo-apps.md#security-residuals);
  [design-log.md](../design-log.md#the-store)).
* **An installed package's signature is not checked.** No Ed25519
  verifier runs on the machine yet, so the check only requires that the
  package header names a trusted key, and a key is public. Anyone who
  can write the data partition can make a package of their own accepted,
  and it shows signer `unchecked`
  ([TODO item](../todo-apps.md#security-residuals);
  [design-packaging.md](../design-packaging.md#the-package)).
* **A crash dump of the storage domain can hold file contents.** When
  the volume fails, the domain halts and its crash dump goes to its crash
  area. No process of the domain is marked sensitive, so the dump can
  hold sectors of `/data`, whatever they contain
  ([TODO item](../todo-storage.md#security-residuals)).
* **Copying files to the card from a computer can break its boot
  record.** A computer that writes the `ERXOS` volume, for
  `authorized_keys` or its own metadata files, may put data beside the
  boot-selection record, and a card pulled mid-copy can tear the record.
  The card then does not boot until it is written again
  ([TODO item](../todo-storage.md#security-residuals);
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
  ([TODO item](../todo-bluetooth.md#security-residuals)).

## Wi-Fi

* **The Wi-Fi domain holds your networks' keys.** On the Pi 4 the key
  holder is a process of the Wi-Fi domain itself, so a break of the
  domain's frame parsers could read a network's password equivalents and
  enroll a network. The keys sit unsealed in a file of the domain's
  own tree on the data partition, readable by root's session and from a
  copy of the card. Root's `wlankey` derives a passphrase in the
  session, so the passphrase itself never enters the domain
  ([design-wifi.md](../design-wifi.md#decisions);
  [TODO item](../todo-network.md#security-residuals)).
* **WPA3's arithmetic is not constant-time throughout.** A peer in radio
  range who can time the machine's answers over the air could learn
  something about a WPA3-SAE exchange
  ([design-wifi.md](../design-wifi.md#security);
  [TODO item](../todo-network.md#security-residuals)).

## The console and your terminal

* **A program's output reaches your terminal unchanged,** as on any UNIX
  system, so what it prints can change the terminal's state. It can
  switch on a keyboard mode in which `Ctrl-G` no longer arrives as the
  console's menu key, so you cannot reach the menu until you reset the
  terminal; a terminal that reports text a program chose, such as a
  window title, lets the program type at the console line; and output
  already sent to the line can still appear after `Ctrl-G` or `detach`,
  where it can draw a false prompt
  ([TODO items](../todo-shell.md#security-residuals)).

## Host tools

* **The board walk does not check the board's SSH host key.** A
  development image makes a new key at every boot, so a host that
  answers at the board's address could falsify the readings the walk
  takes over SSH (temperature, throttling, the ARM clock) or answer
  `reboot` with success while the board stays up. Benchmark numbers
  come from the console log, and the SSH session forwards nothing
  ([TODO item](../../TODO.md#security-residuals)).

## Time

* **Network time is not authenticated.** The NTP server `ntpd` uses, or
  anyone on the path to it, can set the machine's clock, so a certificate
  that expired is accepted for as long as the clock is held back
  ([design-time.md](../design-time.md#security);
  [TODO item](../todo-network.md#security-residuals)).
* **The clock is approximate until `ntpd` or root sets it.** It starts at
  the build's date at each boot, so a certificate that expired since the
  build is accepted until then
  ([design-time.md](../design-time.md#security)).

## What anyone on your network or in radio range can do

These need no hostile program, only a peer on the same link. Each is
recorded in its subsystem's security residuals
([network](../todo-network.md#security-residuals),
[Bluetooth](../todo-bluetooth.md#security-residuals)) and refuses or
degrades service, or leaks only what the link already carried.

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
  [the domain residuals](../todo-domains.md#security-residuals).

`tools/track --tag security_residual` lists the open residuals, one
line each; `tools/track ID` prints one with its prose and links.
