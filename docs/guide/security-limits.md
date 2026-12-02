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
  recorded for the boards
  ([FD12](../design-fiasco.md#downsides-against-erxoss-kernel);
  [TODO item](../todo-fiasco.md#security-residuals)).
* **The console logs root in with no login**, and the host link's web
  front end hands root's console line to a browser
  ([design-live.md](../design-live.md#the-console)). Whoever reaches the
  console reaches root.

## SSH and login

* **The SSH host key is a plain file.** It is made at the first boot in
  `/data/ssh`. Anyone who can read the data partition can copy it and pose
  as the machine to your SSH clients. The vault, after 0.2, closes it
  ([design-ssh.md](../design-ssh.md#login-keys);
  [TODO item](../todo-session.md#security-residuals)).
* **SSH runs in root's session.** OTP's SSH daemon, its transport and
  authentication included, runs with root's authority on port 2222, so a
  flaw in it that is reached before login is root's session. A separate
  SSH domain on port 22 comes in 0.3
  ([design-ssh.md](../design-ssh.md#stages)).
* **Root's session can write root's login keys, and so can anyone who
  holds the card.** Root's keys are the lines of
  `/root/.ssh/authorized_keys` on the data partition, which the first boot
  imports from the card. Whatever runs in root's session can add a key
  there that lasts, and whoever can write the card can make themselves
  root ([design-ssh.md](../design-ssh.md#roots-login-keys-on-the-medium),
  H8).
* **The host key may be weak.** When a boot's random seed is only a
  counter, as on a Raspberry Pi 4 whose firmware gives none, the host key
  made at the first boot is as guessable as that seed. The SSH daemon logs
  `host key made on a weak seed` when it happens
  ([design-ssh.md](../design-ssh.md#host-keys);
  [TODO item](../todo-session.md#security-residuals)).
* **A flood of unauthenticated SSH connections can refuse others.** It
  fills the 64 connection slots for 120 seconds at a time. It refuses; it
  lets no one in ([TODO item](../todo-session.md#security-residuals)).

## Bluetooth

* **`bleuart` gives anyone in radio range root's shell.** On the Pi 4's
  development build with `bleuart` on, any client of Nordic's UART service
  gets the command shell with no pairing and no login. The link is not
  encrypted, so anyone in range can read what is typed and what the shell
  writes, and one client can hold the machine's only connection. It is off
  on the published card and on by default on a card you build yourself.
  `service bleuart stop` turns it off for the running boot, and
  `service bleuart disable` keeps it off at later boots
  ([design-bluetooth.md](../design-bluetooth.md#the-console)).
* **Bluetooth bond keys are plain files on the data partition.** Anyone
  with a copy of the card reads them, and a forgotten bond's keys can
  stay there until the next successful write
  ([TODO item](../todo-bluetooth.md#security-residuals)).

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

The security residuals of `TODO.md` that need a hostile program in a
domain, a hostile peer domain, a hostile USB device or a crafted disk
image (the per-domain limits of the Fiasco backend, a driver's interrupt
storm, the storage domain's write authority, the USB domain's holdings)
are left out: 0.2 runs trusted code only and its media are yours, so a
user of 0.2 does not meet them. Those that belong to a release build or
to erXos's own kernel close with them. All are in the
[security residuals index](../../TODO.md#security-residuals).
