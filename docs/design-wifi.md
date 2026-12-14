# WiFi

The Raspberry Pi 4's WiFi chip, a Cypress CYW43455, joins open,
WPA2-PSK and WPA3-SAE networks as a station, and the network stack
carries `wlan0` over it as it carries `genet0` over the board's
Ethernet. The chip is a FullMAC chip on the SoC's legacy SD controller:
its firmware runs the 802.11 MAC, and the host loads that firmware,
speaks the chip's control protocol, runs the key handshakes and moves
Ethernet frames. To its users the system behaves as FreeBSD does:
`ifconfig wlan0 scan`, `wpa_supplicant.conf` and DHCP on `wlan0`.

Decisions every reader needs:

* **WiFi is a domain that turns an SDIO card into an Ethernet medium.**
  The **WiFi domain**, `wifi`, holds the chip, its firmware, scanning,
  joining and the supplicant. It reaches the card through a facet of the
  storage domain and lends the network domain one thing, an Ethernet
  medium with a link state
  ([WiFi is a domain that makes a medium](#wifi-is-a-domain-that-makes-a-medium)).
* **The storage domain drives the legacy controller and serves its
  card**, since the controller shares its interrupt line with EMMC2
  ([design-shared-devices.md](design-shared-devices.md#the-unit-rule)).
  A small SDIO host there brings the card up and runs lists of SDIO
  transactions for one client through the `sdio` interface; it
  understands nothing about the chip. It holds the controller's signal
  enables at zero and polls it, so line 126 stays EMMC2's alone
  ([The SDIO host](#the-sdio-host-in-the-storage-domain)).
* **The link is up exactly while the station's port is open**, so the
  stack never sees an unauthenticated network, and the network domain
  never calls `crypto` ([The `ether` interface](#the-ether-interface-and-wlan0)).
* **The station is three pure parts**: a choice, a join machine whose
  legal transitions are one table, and a failure memory that can only
  postpone a candidate the choice admitted ([The station](#the-station)).
* **The host runs the handshakes and installs each key once.** The
  host never turns the firmware's supplicant on; the station
  installs only a key that differs from its slot's, so no retransmitted
  or replayed message reinstalls a key ([The supplicant](#the-supplicant)).
* **No password equivalent enters the domain that parses the air.** A
  network's PMK and SAE password element stay with a **key holder**, a
  purpose of the vault that answers the secret steps of each join and
  never gives out the secret, as Plan 9's factotum does; only the
  administrator's session enrolls a network, and its `wlankey` command
  keeps the passphrase at its tty. Development builds run the holder
  inside the WiFi domain over a file, a residual that blocks release
  ([Credentials](#credentials); [Decisions](#decisions), 1).
* **Only a positive statement permits an open network**: a missing,
  forgotten or unanswered secret never does.
* **The chip process is the only thing that knows the chip**: nothing
  above it names a firmware variable
  ([The seam to the station](#the-seam-to-the-station)).
* **The firmware files ship unmodified** in the WiFi application's
  release on the Pi's image, under Cypress's license, fetched at a
  pinned commit.
* **Board facts held only in GPL sources are unknowns** the design
  depends on as little as it can; a card that does not answer is
  reported and the WiFi domain stops
  ([Facts this design does not have](#facts-this-design-does-not-have)).
* **Nothing transmits before a country is configured**
  ([The country](#the-country)).

## Context

### What a FullMAC chip leaves to the host

The CYW43455's firmware does the 802.11 work: scanning, authentication,
association, CCMP with installed keys, management-frame protection and
power save. OpenBSD's `bwfm(4)` shows the host's whole job, ISC-licensed,
in `bwfm.c` (3,269 lines) and `if_bwfm_sdio.c` (1,528 lines), and
FreeBSD's copy of `brcmfmac`, also ISC, gives the chip's particulars.
In the order it happens:

1. **SDIO bring-up.** Block sizes 64 for function 1 and 512 for function
   2 (`if_bwfm_sdio.c:282-283`; brcmfmac `bcmsdh.c:44-45, 903-929`, no
   other size for this chip); function 1 on; the PLL forced off and the
   ALP clock awaited, then forced, and the SDIO pull-ups turned off; the
   chip's identity read through the backplane
   window; the cores enumerated; the SDIO core kept awake on core revision 12 and later;
   a card reset made to reset the WLAN backplane too, and the clock
   released (`if_bwfm_sdio.c:255-345, 1034-1039`). Chip `0x4345` is the 43455 at every
   revision but 9, which is the 43456 (`if_bwfm_sdio.c:377-381`;
   brcmfmac `sdio.c:651-652`). Its RAM starts at `0x198000` (brcmfmac
   `chip.c:713-715`).
2. **Firmware.** With the ALP clock asked for again, the image into the
   chip's RAM, the NVRAM text, converted, at its top, both read back and
   compared (`if_bwfm_sdio.c:420-429, 499-548`; `bwfm.c:3009` onward for
   the converter); the ARM core started and the clock released; then the CLM blob, the per-country channel and
   power tables, through the `clmload` variable in chunks (`bwfm.c:269,
   3090-3135`; brcmfmac `common.c:149-208`).
3. **The chip's settings on this part.** Function 2's watermark is 8:
   OpenBSD writes 8 for every chip (`if_bwfm_sdio.c:450`), and brcmfmac
   writes its default, 8, for every SDIO device id it has no case for
   (`sdio.c:43, 4350-4352`). brcmfmac's one case that could be this
   chip, device id 43455, writes `0x60` words instead, with the
   watermark enable and a message-busy control of `0x50`
   (`sdio.c:54-57, 4322-4334`); the 4345 id, which a 43455 may also
   report, has no case (fact 29), and which of the two the Pi's chip
   reports in its CIS is F18. No drive-strength table
   covers chip `0x4345`, so nothing is written (brcmfmac `sdio.c:3790-3830`,
   its default case; OpenBSD leaves a `TODO`); brcmfmac's 6 mA default
   only selects a row of that table (`sdio.c:4042-4046`). Save-and-restore is
   used when the PMU is of revision 17 or later and its chip-control
   register 3 has bit 2 set (brcmfmac `chip.c:1418-1420, 1426-1442`,
   `sdio.c:3436-3492`; `bwfm.c:1389`; `if_bwfm_sdio.c:452-461`).
4. **SDPCM framing.** Every frame on function 2 carries a 4-byte
   hardware header, a length and its complement, and an 8-byte software
   header: sequence number, channel (control, event, data, glom), next
   length, data offset, flow control and the highest sequence number the
   firmware accepts (`if_bwfm_sdio.h:151-176`). The window between the
   host's sequence and that maximum is the transmit credit
   (`if_bwfm_sdio.c:1077-1093, 1249`); glom packs several received frames
   into one transfer (`if_bwfm_sdio.c:1294-1410`).
5. **BCDC control.** A request is a 16-byte header, command, length,
   flags with get or set, interface and request id, and status, then a
   payload; named variables are a NUL-terminated name and a value; data
   frames carry a 4-byte BCDC header (`bwfmreg.h:314-342`).
6. **Events.** Ethernet frames of ethertype `0x886c` with Broadcom's OUI
   carry an event message in big-endian fields: type, status, reason,
   auth type, data length, address (`bwfmreg.h:754-783`; `bwfm.c:2367-2374`).
   The event numbers below 139 are OpenBSD's (`bwfmreg.h:659-731`); the
   Cypress firmware numbers its external-authentication and
   management-transmit events 187 to 190 (brcmfmac `cyw/core.c:17-21`),
   which need the extended event mask (`cyw/core.c:79-99`).
7. **Data.** Everything else is an Ethernet frame; ethertype `0x888e`
   is EAPOL, for the handshake (`bwfm.c:2375-2407`).
8. **Keys.** The host joins with `wpa_auth`, `wsec`, `auth`, `mfp` and
   its RSN element in `wpaie` (`bwfm.c:1985-2060`) and installs keys with
   `wsec_key` (`bwfm.c:2834-2937`). OpenBSD turns the firmware's
   supplicant off: it "can handle the WPA handshake for us, but we
   honestly want to do this ourselves" (`bwfm.c:565-569`). erXos makes no
   supplicant setting ([The chip](#the-chip), "Settings").

No 802.11 frame parsing, rate control, software CCMP, MLME or regulatory
database is the host's: the CLM blob holds the rules and the host names
the country.

**What the firmware offers for SAE.** brcmfmac knows two forms. A chip of
Cypress's vendor class does SAE on the host through external
authentication: the firmware raises an event asking for it, the host
sends and receives SAE authentication frames through the `mgmt_frame`
variable and an event, and reports the outcome with `auth_status`
(`cyw/core.c:101-196, 239-325`; `cyw/fwil_types.h:39-84`). A chip of
Broadcom's class does SAE in the firmware from a password
(`wcc/core.c:16-20`). brcmfmac files the 43455 under Broadcom's class
(`bcmsdh.c:994`), so it gives no evidence that this chip's firmware
offers external authentication. Raspberry Pi OS loads brcmfmac with
`feature_disable=0x282000` (`rpi-brcmfmac.conf`), which by brcmfmac's
feature list is bit 13, the firmware supplicant, bit 19, the firmware's
SAE, and bit 21, OBSS dumps (`feature.h:36-62`, applied at
`feature.c:349-353`). The firmware names what it offers in its `cap`
string, `sae_ext` for external SAE (`feature.c:45-47, 228-252`), and the
chip process reads it at bring-up ([The chip](#the-chip)).

### The board

* **The WiFi host is the legacy SD controller** at `0xfe300000`, the
  board tree's `non-removable` SDIO host with `mmc-pwrseq =
  <&wifi_pwrseq>` ([design-platforms.md](design-platforms.md#raspberry-pi-4-model-b)).
  The BCM2711's alternative-function table offers GPIO 34 to 39 one SD
  function, `SD1_*` in ALT3 (*BCM2711 ARM Peripherals*, 5.3, p.77), so
  no other controller reaches the chip's pins. SDHOST, whose line 56 is
  its own (6.2, p.86), appears there only as `SD0_*` on GPIO 22 to 27.
* **It shares interrupt line 126 with EMMC2** (6.2, p.86, source 62,
  "EMMC & EMMC2"), so the two are one unit, `sd`, given whole to the storage
  domain
  ([design-shared-devices.md](design-shared-devices.md#the-unit-rule)).
  The two controllers' registers lie on different pages; only the line
  joins them.
* **It is an SDHCI with quirks and no ADMA.** OpenBSD replaces its
  capabilities with 3.3 V, high speed and a 1,024-byte block, accesses it
  in 32-bit words and never sets the high-speed enable bit
  (`sdhc_fdt.c:252-261`), and with the capabilities replaced finds no
  ADMA2 (`sdhc.c:274-278`). FreeBSD gives it the same quirks, data
  timeout in SD clocks, a broken timeout value, no high-speed bit and
  missing capabilities, and moves data with the SoC's DMA controller on
  DREQ 11 (`bcm2835_sdhci.c:119-142`). FreeBSD's driver serves it and
  EMMC2 with the same accessors, so the 32-bit access and the 6 us
  write spacing that the facts record gives for EMMC2 apply to it
  ([research-sdhci-bcm2711.md](research-sdhci-bcm2711.md), "Register
  access: width and spacing").
* **No DMA from the chip.** An SDIO card cannot write host memory; the
  host reads every byte through the controller's data port. The firmware
  is hostile input, bounded by the host's parsers alone.
* **The chip's power is the firmware's.** Its enable, `WL_REG_ON`, is
  line 1 of the firmware's GPIO expander, not a SoC pin
  ([research-wifi-pi4.md](research-wifi-pi4.md), fact 1), and no domain
  reaches the expander (PL2), so the chip runs only if the firmware
  leaves it on, as the Pi 4's does. That, and the pins' state at
  handover, are board facts:
  [Facts this design does not have](#facts-this-design-does-not-have),
  F1 and F2.

### What erXos stands on

The design builds on rules other documents own: a unit goes whole to
one domain, its sub-devices reaching others only through a file tree or
a facet, and a shared line has one owner
([design-shared-devices.md](design-shared-devices.md#the-unit-rule),
[lines inside a domain](design-shared-devices.md#lines-inside-a-domain));
`erx_blk_write` is the one issuer of controller commands, U4
([design-storage.md](design-storage.md#the-sd-host-controller)); an
interface's driver is `erx_net_driver` over a transport, with credits
on every queue
([design-network-stack.md](design-network-stack.md#the-driver)); no
module of the network stack calls `crypto`
([design-crypto.md](design-crypto.md#domains-that-call-no-openssl));
no key enters a domain that uses it, which holds a key facet of the
vault instead ([design-system.md](design-system.md#the-vault)); and a
new need is an inspection path, a file tree with a `ctl` file or a
declared protocol ([design.md](design.md#decisions)).

### What FreeBSD users expect

`ifconfig wlan0 scan` starts a scan when run as root, waits for it, and
lists the results in columns `SSID/MESH ID`, `BSSID`, `CHAN`, `RATE`,
`S:N`, `INT` and `CAPS`, followed by the information elements
(`sbin/ifconfig/ifieee80211.c:4011-4066, 4068-4123`); for any other user
it lists what the last scan found. An SSID with any byte outside `0x20`
to `0x7e` is printed whole as `0x` and hex (`copy_essid`,
`ifieee80211.c:3671-3702`). `ifconfig wlan0 ssid NAME`,
`ifconfig wlan0 country CC` and `ifconfig wlan0 list scan` are commands
of the same file (`:608, 2524, 4924-4933`), and the interface's status
lines are `ieee80211_status` (`:5164`). Keys come from
`wpa_supplicant.conf`, read by wpa_supplicant.

## Requirements

The targets, smallest useful first, each with its consumer:

| # | Target | Consumer |
| --- | --- | --- |
| W0 | **The SDIO card up**: the legacy controller in SDIO mode, the card identified and selected, function 1 on, the chip's identity and revision read; the boot log names `CYW43455 rev N` | every later step; proves power, pins and the shared line |
| W1 | **Firmware running**: firmware, NVRAM and CLM loaded and verified, function 2 ready, `ver`, `cap` and `cur_etheraddr` answered, events on; `wlan0` offered to the network domain, link down | W2 onward; the `/svc/wifi` view of the chip |
| W2 | **Scan**: a country set through `ctl`'s `country CC` or `ifconfig wlan0 country CC` and the radio up ([The country](#the-country)); a scan, its results decoded into a BSS list at `/svc/wifi` with each BSS's verdict, `ifconfig wlan0 scan` printing FreeBSD's columns; the lifecycle of [Scanning and the lifecycle](#scanning-and-the-lifecycle) up to the pick, which nothing yet joins; of `ctl`'s commands `scan` and `country`, the others answering `enotsup` | choosing a network; W3; a front end that lists networks |
| W3 | **An open network**: the configuration file, read by `erx_wpa_conf` with its fuzz target `fuzz_wpa_conf` from the `wifi_etc` grant, so a country survives a WiFi domain restart; the rest of `ctl`'s commands; the choice and the join machine for an open network, link up, DHCPv4, ping, UDP and TCP as on GENET | a Pi without a cable; the stack's suites on a second medium |
| W4 | **WPA2-PSK** (AKM 2, and AKM 6 where offered) with CCMP: the key holder and the `wlankey` command, the 4-way and group handshakes on the host, keys installed, group rekeying, the failure memory | most networks |
| W5 | **WPA3-SAE** (AKM 8) with hash-to-element on group 19, then the same 4-way handshake, with management-frame protection and the Transition Disable mark | WPA3-only and transition networks |

Beyond the targets: the design keeps the network stack free of WiFi, the
network domain free of `crypto`, the unit rule unchanged, the storage
domain's data and its line safe from anything the WiFi card or its
client does, the networks' secrets off the data partition, every
password equivalent out of the domain that parses what the air sends,
every passphrase out of every domain but the session that typed it, and
the right to enroll a network with the administrator alone, so that a
break of the parsers cannot add a network that outlives it.

What each behaviour rests on is in [Lineage](#lineage): the survey of
other stations (`~/erxos-history/docs-archive/research-wifi-designs.md` at history commit `e38149b`,
"the survey" below) and the facts record of iwd
([research-wifi-iwd.md](research-wifi-iwd.md), cited below as iwd fact N).

Out of scope, each a later design with its own consumer: roaming
between access points while joined ([The station](#the-station) says
where it goes, and what a board that does not move gets without it),
host-AP mode, 802.1X and EAP, power-save tuning, SAE's
hunting-and-pecking and other groups, PMKSA caching, Bluetooth on the
same chip, and SoftMAC chips, where net80211's MLME and a regulatory
table come back.

## The construction

### WiFi is a domain that makes a medium

```text
 storage domain          WiFi domain (wifi)                 network domain
 --------------          ------------------                 --------------
 erx_irq_line (126)      erx_bwfm          the chip         erx_net_ether
  |- erx_blk_sd EMMC2    erx_wifi_station  choice, join,    over erx_net_driver,
                                           memory           interface wlan0,
 erx_sdio_host legacy    erx_wifi_fs       ctl tree         erx_dhcp4
  polled, never  <- sdio -+                +---- ether --->
  on the line   attach,   |                | offer, frames,
                run,      |                | credits, link
                notices   +-- wpa_key --> key holder <-- wpa_admin -- root's session
                              names,      (vault,        set, forget  (wlankey)
                              mark,       purpose)
                              sae_commit,
                              sae_key, ptk
```

The WiFi domain is a configured service domain of the Pi's manifest. It
holds a facet of the storage domain's `sdio` service, through which it
alone talks to the card, a facet of the network domain's `ether`
service, through which it lends `wlan0`, and the station's facet of the
key holder, `wpa_key` ([Credentials](#credentials)). It holds no device,
no unit, no register, no network's secret and no right to give or
forget one: that is the administrator's facet, `wpa_admin`, which the
manifest grants to root's session.

Each requirement then follows:

* **The unit rule stands as written.** The legacy controller's page and
  line never leave the storage domain; the card's function crosses by a
  declared interface, the home the rule already names.
* **One issuer of commands stands.** The SDIO host issues every command
  through `erx_blk_write`, which gains an SDIO table; the build check of
  U4 is unchanged ([Commands](#commands-go-through-erx_blk_write)).
* **The shared line stays storage's.** The SDIO host never sets a bit of
  the legacy controller's signal enable, so the controller never raises
  line 126 and the SDIO host is no member of its owner
  ([Transactions and the card interrupt are polled](#transactions-and-the-card-interrupt-are-polled)).
* **The network stack gains a transport, not WiFi.** It sees frames, a
  hardware address, an MTU and a link state. It parses no firmware
  format, holds no key and calls no `crypto`, so the crypto design's
  rule for the network domain holds without exception.
* **Hostile parsing has one home, and no password lives there.** Every
  byte from the chip and from the air through it is parsed in the WiFi
  domain, whose authority is the card, the medium and a key facet that
  computes with the networks' secrets, never returns one and cannot add
  one. A break of its parsers yields the keys of the association in
  progress and the use of the facet while the break lasts, not a
  password equivalent of any saved network and not a network of its own
  choosing that outlives it ([Security](#security)).
* **Ingress is bounded where it enters.** The chip process passes the
  station at most a credit of the indications the air or the firmware
  can repeat, and drops the rest; every other indication answers one
  request of the station's. So a flooding firmware or radio costs
  dropped frames, never the station's memory or its progress
  ([The seam](#the-seam-to-the-station)).
* **The port is the link.** The station opens the port when its keys are
  in, and the link the network domain sees is that port. DHCP starts on
  the link's `up`, as for every interface
  ([design-network-stack.md](design-network-stack.md#the-driver)).
* **Each domain's failure ends only its conversation.** A restart of the
  WiFi domain ends its offer and its attachment; the storage domain's
  data and the network domain's other interfaces carry on.

### What disappears

No interrupt line or register page crosses a domain, so no line hint,
cross-domain acknowledgement or deadline per firing is needed. Because
the legacy controller never signals the line, no round of EMMC2's line
waits on a WiFi transfer, and no quiescing is owed when the SDIO host
ends: its end leaves the signal enable as it always is, zero. No WiFi
control protocol reaches into the network domain: scanning, joining and
keys never reach the network domain, so no key handover, port-authorization
message or EAPOL forwarding crosses into it. No firmware file enters
the network or storage domain. The supplicant needs no driver interface
of its own: it is a part of the station, beside the chip process, in one
domain.

Because the key holder owns each network's entry, the WiFi domain keeps
no credential store: it decodes no stored blob, tracks no state of a
store it may have failed to read, and needs no rule for a change that
was published or not. Because a secret goes from the administrator's
session to the holder, the WiFi domain relays no passphrase and needs no
rule for dropping one. Because the choice is a function and the join a
machine of its own, no state of the join depends on a scan table or a
configuration, and the rule that an event acts only where it applies is
one table instead of a rule per event.

## The SDIO host in the storage domain

### The legacy controller's record

A device-kinds row matches the legacy controller and makes its record
`sdio sdhci`, the same CMSIS-SVD peripheral as EMMC2's record
(`hw/svd/sdhci/sdhci.svd`), with no DMA memory: the host moves data by
programmed I/O only. The record carries the controller's quirks as data,
so one controller core serves both controllers: 32-bit access only, the
write spacing, the capabilities replaced (3.3 V, a 1,024-byte block, and
no ADMA, as OpenBSD replaces them), and the high-speed enable never set.
The base clock is found the one way EMMC2's is
([design-storage.md](design-storage.md#the-sd-host-controller), "The
controller's clock"), by the function both processes call: the
base-clock field of `capabilities`, read after each attach's reset for
all, or, where the field is zero, the platform record's `clock` for the
unit's entry; with neither, the attach is refused. FreeBSD marks this
controller's capabilities missing and asks the firmware for the rate
(`bcm2835_sdhci.c:119-126`), and the board shows the field zero (F4), so
the rate comes from the record's `clock`, which reaches the device
process only for a kind whose device-kinds row is marked clocked: the
legacy controller's row is, and the firmware gives the rate. No driver
reaches the firmware (PL2), so the Pi 4's platform record names the
controller in a clock row of its firmware requests, the firmware's EMMC
clock, and the root's start asks the firmware for that clock's configured
rate once, before any device is given, and writes the answer into the
record's `clock`
([design-board-sensors.md](design-board-sensors.md#device-clocks)). An
answer the root refuses, or none, leaves the record's `clock` 0, and the
root's line names why, so the attach is refused (`no_base_clock`), never
run at a guessed rate. Each attach logs the clock it found, with the
controller's specification version, the low byte of its Host Controller
Version register (Host Controller 2.3.16, p.138), which picks the
divider's mode as for EMMC2
([design-storage.md](design-storage.md#the-sd-host-controller), "The
controller's clock"). A 2.00 controller's 8-bit divider reaches at
least the base clock over 256, 976 kHz from 250 MHz, and identification
runs at 100 to 400 kHz (Physical Layer 4.2, p.41, and 4.3, p.50; a
low-speed SDIO card takes only 0 to 400 kHz, SDIO 2.1, p.14, and the
host learns the card's speed only from CCCR `08h` after identification),
so such an attach is refused at the identification clock rather than
run out of specification. An attach that stops logs the step it stopped
at, a command by its index, its failure and the card clock it chose. The
record marks the line shared, as EMMC2's does.

Linux's driver for this controller adds no quirk to these
([research-wifi-pi4.md](research-wifi-pi4.md), facts 16 to 23, "fact N"
below). It accesses whole 32-bit words (fact 16); it substitutes the same
capabilities, 3.3 V, high speed and a 1,024-byte block, with no 1.8 V
mode (fact 20); it never sets the high-speed enable, counts the data
timeout in card clocks and uses no preset values (fact 19); and the slot
has no regulator, so its signalling stays at 3.3 V (fact 22). Against a
write lost when two land within two card clocks, it writes the block size
and count as one word and then the transfer mode with the command as one
word (fact 17), which is the order and width in which `sd_issue/2` of
`erx_blk_write` already writes `blksizecnt` and then `cmdtm`. Its spacing
differs: four card clocks after each write, only at or below 400 kHz
(fact 18). The controller record's spacing, 6 us after every non-data write at every
clock, covers the two-clock window of fact 17 at the slowest clock the
host runs, 400 kHz, and is kept.

### One controller core

`erx_blk_sd_host`, EMMC2's controller core, holds two kinds of
decision, and the SDIO host takes only the first:

* **The controller's machinery**, which knows SDHCI and no card: the
  decode of the `interrupt` word into a closed set of events, the
  divider, the inhibit and signalling checks, and one command's wait,
  `command/1` and `command_step/2`, whose command track ends at command
  complete and whose data track waits for the buffer event of each
  block and then transfer complete (`erx_blk_sd_host.erl:296-315`). The
  register access goes through `erx_blk_sd_regs:spaced/2` as EMMC2's
  does, and the quirks come from the record.
* **SD memory's command policy**, the request transfer of `new/1` and
  `step/2`: an R1 checked at command complete, Auto CMD12's R1 at
  transfer complete, and CMD13 after every write
  (`erx_blk_sd_host.erl:436-459`). None of it applies to an I/O card,
  whose CMD52 and CMD53 answer R5 and whose counted CMD53 needs no stop
  command (SDIO 5.3.1, p.39), so the SDIO host never runs it.

The one change is to the wait: its data track, which names one block
(`{read | write, Size, 1}`), takes a count of blocks, from 1 to 511, so a
block-mode CMD53 is one command's wait with that many buffer events
before transfer complete; EMMC2's identification commands keep their
count of 1. The R5 is read at command complete as R1 is and parsed by
`erx_sdio_card`. No second SDHCI model exists, and SD memory's policy
stays where it is.

### Commands go through `erx_blk_write`

`erx_blk_write` gains an SDIO table beside its SD table: CMD5
(`IO_SEND_OP_COND`, R4), CMD3 (R6), CMD7 (R1b), CMD52 (`IO_RW_DIRECT`,
R5) and CMD53 (`IO_RW_EXTENDED`, R5). The argument fields are the SDIO
Simplified Specification's ("SDIO" below, Part E1 version 3.00): for
CMD52 the write flag, function, read-after-write flag, 17-bit address
and data byte (5.1, p.35); for CMD53 the write flag, function, block
mode, op code (fixed or incrementing address), 17-bit address and a
9-bit count (5.3, p.38), as OpenBSD's `sdmmc_ioreg.h:23-50` has them. A
count of zero means 512 bytes in byte mode and an infinite transfer,
ended only by an abort, in block mode (Table 5-3, p.39); the builders
never make the second, so every CMD53 the host issues ends by itself. Its builders,
`sdio_plan/1`, make an opaque `sdio_plan()`, and `sdio_issue/2` issues
one on a device whose record is of kind `sdio` and refuses any other, as
`sd_issue/2` refuses an `sdio` record. So neither table's commands reach
the other's card, and the build check of U4 needs no new site: the SDIO
host calls `erx_blk_write` and names `erx_device:command/2` nowhere. No
SDIO command writes a medium, so none passes the trial check; on a trial
boot WiFi works as on any other.

### Bringing the card up

An attach ([The `sdio` interface](#the-sdio-interface)) runs the
bring-up from the controller's reset for all, so every client meets the
same card: the card's I/O reset by a CMD52 write of the RES bit, bit 3
of the CCCR's register `06h`, since CMD0 does not reset an I/O card
(SDIO 4.4, p.30); CMD5 with no voltage to read the I/O OCR, the number
of functions and the memory-present bit; CMD5 with the 3.3 V window
until the card reports ready, with S18R, the request to switch to
1.8 V, always clear, so the card's signalling never leaves 3.3 V, which
the platform could not undo (3.2-3.3, p.23-24); CMD3 for its address,
whose status an I/O-only card gives in bits 15-13 alone (4.3, Table 4-4,
p.29); CMD7 to select it; the card capability register `08h`, which
shows a full-speed card or a low-speed card with or without 4-bit
support (`LSC` bit 6, `4BLS` bit 7, Table 6-2, p.47); the bus-interface
control register `07h` read and written back with its width set to the
4-bit bus unless the card is a low-speed card without 4-bit support
(4.5, p.30; Table 6-1, p.43), and with CD Disable set, which disconnects
the card-detect pull-up on DAT[3] and must be set before any CMD53
(Table 6-2, p.45-46); and the card clock at 25 MHz for a full-speed
card, while a low-speed card, whose clock range ends at 400 kHz (2.1,
p.14), stays at the identification clock. The order of the steps is
OpenBSD's (`sdmmc_io.c:73-132, 673-686, 688, 873-884`); CD Disable and
the write of `07h` for a 1-bit card are the specification's. Every
command before the last step runs at the 400 kHz identification clock,
Linux's initial rate on this controller (fact 15). Linux's core issues
the same I/O reset first and then CMD0 and CMD8 (fact 31); the host
does not, since CMD0 does not reset an I/O card and the slot holds no
memory. The bring-up drives no power line and waits for none: it takes
the chip as out of reset since before the kernel started (F2), so
Linux's 10 ms before and after power-up (fact 5) have long passed. The pure
part, `erx_sdio_card`, is the bring-up as a state machine and the
parsers of R4, R5 and R6. A card that answers no CMD5 is
`{error, no_card}`; OpenBSD treats the same silence as no SDIO card
(`sdmmc_io.c:88-92`). A memory-present or a combination card is refused:
the slot holds an I/O card. High speed at 50 MHz is a later step, after
the measurement of [Performance](#performance).

### Transactions and the card interrupt are polled

The host never lets the legacy controller signal: at every attach,
after the controller's reset for all, it writes the signal enable,
`irpt_en`, as zero, and no action of its core writes any other value
there. A set bit of `interrupt` raises the line only where `irpt_en`
has it (`hw/svd/sdhci/sdhci.svd`, `IRPT_EN`; Host Controller 2.2.22-2.2.23,
p.90-93), so the controller never raises line 126, and the host does not
join the line's owner. The line keeps one member, EMMC2's device
process, exactly as it has without WiFi.

**One poll.** The status enable, `irpt_mask`, admits the events the
command wait takes and the card interrupt; status bits set without a
signal, which is what a poll reads. A poll is EMMC2's delivery
(`erx_blk_sdhci:service/2`) without the line's answer: it reads
`interrupt` once, writes that snapshot's one-to-clear bits back
(`erx_blk_sd_host:ack_mask/0`), and only then hands the snapshot to the
command wait, when a command is in flight, and performs the wait's
actions. So no later poll reads a command complete or a buffer event a
second time, which the wait would take as a second event and fail the
command on, and an event the actions cause, the next block's buffer
event once a block is moved, is set after the write-back and is not
cleared unseen. The card interrupt is not among the bits written back:
it is read-only and follows the card's level (the doc of `ack_mask/0`),
so the same snapshot's card-interrupt bit goes to the card-interrupt
rule below, whatever else the snapshot carries.

**Transactions.** The host runs a client's transaction list by polling
through each command and each block. Every command, a CMD53 with all its
blocks, has one deadline: the SD driver's 1 s from its issue
(`erx_blk_sd`'s `STEP_MS`, the deadline it gives `erx_blk_sdhci:issue/4`),
which is also the most an SDIO register access may take (SDIO 6.2, p.40).

**The card interrupt.** An SDIO interrupt is level-sensitive: a function
holds it until the host removes its cause, and it reaches the bus only
while the function's enable and the card's master enable in register
`04h` are set (SDIO 6.3, p.40). In the 4-bit mode it shares DAT[1], and
the controller samples it only in the interrupt period (8.1.2, p.59).
While a client is attached and has rearmed, the host reads `interrupt`
every `sdio_poll_ms`, 1 ms, between lists, by the same poll, and when
any poll finds the card-interrupt bit it clears the bit from
`irpt_mask`, so the status no longer follows the card's level, and tells
its client once. The client removes the cause with an access to its
function's own registers, as the specification requires (8.1.7, p.60),
and its `rearm` step sets the bit in `irpt_mask` again. OpenBSD's host
masks the card interrupt in the same place at a firing and sets it again
at the acknowledgement (`sdhc.c:1386-1389, 803-821`); polling moves only
who looks, not the masking rule. A client that never rearms loses only
its own notices. The asynchronous interrupt of version 3.00 is not in
the simplified edition (8.2, p.60), so its enable, register `16h`, stays
clear.

Every property the shared line needs follows from `irpt_en` being zero,
and none needs a rule of its own:

* **No WiFi transfer delays storage's line.** A round of line 126 waits
  only for EMMC2's process, however slowly the card answers a CMD53.
* **Nothing is owed at the host's end.** A host that crashes, or whose
  supervisor gives up, leaves `irpt_en` zero, so no level it leaves
  behind reaches the line, and no surviving process has to quiesce the
  controller. The card may keep DAT[1] asserted; that reaches only the
  controller's status, which nobody reads until the next attach resets
  it.
* **The cost is latency.** A frame the chip announces waits at most one
  poll period, plus the list in progress, before the host looks; the
  measurement of [Performance](#performance) settles the period, and an
  interrupt-driven host is kept in reserve
  ([Alternatives considered](#alternatives-considered)).

### Supervision

The SDIO host, `erx_sdio_host`, is the one child of `erx_sdio_sup`,
itself a `temporary` child of `erx_blk_sup`, started after the block
driver. A card or controller error is a transaction's result, never the
host's end, so a misbehaving card ends nothing. A fault of the host
itself, a bug, restarts it, and the restarted host resets the
controller at its first attach. The host is a driver and lives at
least its hold, `sdio_host_hold_ms` (1 s), once its start has returned,
whatever ends it but its supervisor's stop: a host that ends sooner
waits out the rest in `terminate/2` (`erx_driver_hold`,
[design-recovery.md](design-recovery.md#restarts-are-paced)). So a
defect met at every attach restarts the host at most once per hold, for
as long as the storage domain runs, and each restart is logged as any
process's crash is, at most once per hold. `erx_sdio_sup` counts
restarts over `sdio_restart_window_s` (60) and takes its intensity
from the hold (`erx_driver_hold:starts_within/2`), so holds alone never
exhaust it. A supervisor that ends anyway has met a defect rather than
the card, a host whose own start fails on a restart, and since it is
temporary its end ends nothing else in the storage domain; WiFi then
stays down until the storage domain's next start. A start of
`erx_sdio_sup` that fails, its host's included, is one log line and
`ignore`, so `erx_blk_sup`, and with it `/data`, starts without WiFi.
No end leaves anything on the line, since the host never enabled a
signal. The driver-control facet's unit `block` keeps naming the block
driver.

## The `sdio` interface

`abi/services/sdio.txt` declares the interface, citing this section. The
manifest's service row `wifi_sdio` names the storage domain as its
server, and one facet row grants it to the WiFi domain. One module,
`erx_sdio`, is both sides: the client's calls and the host's decoder of
requests, as `erx_driver_ctl` is for driver control. The facet takes
`attach` alone; `run` goes to the attachment's proxy its answer names
([The host's end](#the-sdio-interface)).

| Operation | Request | Answer |
| --- | --- | --- |
| `attach` | none | `{ok, #{ref := Ref, attachment := Attachment, monitor := Monitor, functions := 1..7, ocr := Ocr}}`: the card is reset, identified and selected, and the caller is its one client, `Ref` naming this attachment, `Attachment` its proxy in the storage domain, which takes its runs and whose end is the attachment's end, and `Monitor` the caller's monitor of it, which `erx_sdio:attach/1` sets before it returns; `{error, no_card}`; `{error, busy}` while another client is attached; `{error, {device, Detail}}`; `{error, failed}` while no host is registered or when the host ends before it answers, `{error, eperm}` or `{error, badarg}` from the facet; any other answer is `{error, malformed}` |
| `run` | `{Ref, Steps}`, to `Attachment` | `{ok, Results}`, one result per step; or `{error, {Index, Reason}, Results}`, the steps before `Index` done and their results, nothing after it run; `{error, stale}` when `Ref` is not the living attachment's; `{error, busy}` past the grant's `in_flight` lists unanswered; `{error, failed}` when the attachment ends before it answers |

The client runs a list with `erx_sdio:run/3`, which waits as long as
the host's commands may take, or with `erx_sdio:run/4`, which also
takes an absolute deadline in monotonic milliseconds and answers
`{error, timeout}` once it passes. `run/4` makes the call from a
short-lived process of its own, waits for that process's answer until
the deadline and then kills it, so neither a send the connection holds
back nor a slow command holds the caller past the deadline, as the
system domain sends each checkpoint of its freeze
([design-system.md](design-system.md#shutting-down)). A list cut off so
may still run at the host; only the chip process's leave as the stack
stops uses `run/4`, and it ends straight after
([Leaving as the stack stops](#leaving-as-the-stack-stops)).

The steps, each one command on the card but the last two:

| Step | Command | Result |
| --- | --- | --- |
| `{read, Fn, Addr}` | CMD52 read | the byte |
| `{write, Fn, Addr, Byte}` | CMD52 write | `ok` |
| `{read, Fn, Addr, Len, incr \| fixed}` | CMD53 read | a binary of `Len` bytes |
| `{write, Fn, Addr, Bytes, incr \| fixed}` | CMD53 write | `ok` |
| `{block_size, Fn, Size}` | two CMD52 writes of the function's block-size register | `ok` |
| `rearm` | none: the card interrupt's bit set in `irpt_mask` | `ok` |

The host checks a list whole before it runs any step: at most
`sdio_steps_max` (64) steps and `sdio_bytes_max` (65,536) bytes of data
in all; `Fn` within the functions the card reported; `Addr` below
`2^17` (SDIO 6.1, p.39; 5.1, p.35). A CMD53's length must fit three
limits, each checked on its own:

* **the wire's**: byte mode carries 1 to 512 bytes (5.3.1, p.39), block
  mode 1 to 511 blocks, since a count of zero would be the infinite
  transfer (Table 5-3, p.39);
* **the function's**: block mode carries a multiple of the block size the
  host last programmed for that function with `block_size`, and byte
  mode no more than that size; a function with no programmed size takes
  byte mode alone, within the wire's 512 bytes;
* **the controller's**: a block size no larger than the record's largest
  block, 1,024 bytes for the legacy controller.

So a length is carried in byte mode when it is at most both 512 and the
function's block size, otherwise in block mode when it is a multiple of
the block size in 1 to 511 blocks, and is refused when it is neither.
One pure function of the SDIO table, `erx_blk_write:sdio_mode/2`, makes
that decision, with the wire's limits, for both the request decoder's
whole-list check and the host's run, and the table builds exactly what
it admits; the check also builds each command the list issues, so a list
the check admits never stops at a step's mode or at the table. The client pads as OpenBSD pads a frame
longer than 512 bytes to a multiple of 512 (`if_bwfm_sdio.c:1121`).
Linux's core draws the same lines, byte mode within 512 bytes, the
controller's largest block and the function's largest block from its
CIS, which the programmed size stays within, and block mode in at most
511 blocks, and lists no Broadcom or Cypress chip among the cards
whose byte mode is limited further (facts 24 to 26). A
`block_size` step takes 1 to the smaller of 2,048 (4.8, p.31) and the
controller's largest block. The host reads no CIS, so a function's
`TPLFE_MAX_BLK_SIZE`, the largest block and byte count it supports
(16.7.4), is the client's to respect; the 43455's sizes, 64 and 512, are
brcmfmac's (`bcmsdh.c:44-45`). And a client writes function 0 by CMD52
alone, and only the CCCR registers it owns: the function enables
`02h`, the interrupt enables `04h` and the vendor area `F0h` to `FFh`,
where the chip's card-control and wake registers lie (Table 6-1, p.43;
Table 6-2, pp.44-52). Function 0's writes are an allow-list: the host
refuses every other one, so a register nobody named stays out of a
client's reach until the design names it. Among them:

* the rest of the CCCR, whether the host's state depends on it (the I/O
  abort `06h`, the bus interface control `07h`, function 0's block size
  `10h` to `11h`, bus speed select `13h`), it sets the card's power
  (Enable Master Power Control at `12h`, which lets the card draw more
  than 720 mW, p.50), or it is read-only (ready `03h`, p.44);
* every FBR byte (Tables 6-3 and 6-4, pp.53-55): a function's I/O block
  size at `n10h` to `n11h` is written only by `block_size`, since the
  host programs the controller's block size from it and the
  specification forbids writing it with a block-mode CMD53 (6.13, p.56);
* every CMD53 write of function 0, which no client needs.

Every function's own registers are the client's, and every read is
free. A refused list runs nothing.

A step's errors are the controller's, `{device, timeout | command_crc |
data_crc | cmd_conflict | inhibit | {status, Bits}}`, a CRC error named as the
command's or the data's, and the command timeout and command CRC
errors together as `cmd_conflict`, the controller's CMD line conflict:
it drove the line high and found it low (Host Controller 2.2.19, p.84,
Table 2-26, p.85); and the card's, `{card, Flags}` with the R5 response's
error flags, `COM_CRC_ERROR`, `ILLEGAL_COMMAND`, `ERROR`,
`FUNCTION_NUMBER` and `OUT_OF_RANGE` (Table 5-1, p.36-37), named. A
device error leaves the controller in a state only a reset clears, so
the host runs nothing more until the next `attach`, which resets the
controller and the card: until then every `run` answers
`{error, {0, needs_attach}, []}`. This is the storage driver's rule of
one recovery path, a full start, rather than resets of the command and
data lines in place
([design-storage.md](design-storage.md#the-sd-host-controller), "Failure").

**Interrupt notices.** While a client is attached, the host sends it
`{erx_sdio, Ref, interrupt}` once for each poll that found the card
interrupt set, `Ref` being the attachment's, and sends nothing more
until a `rearm` step has run.

**The attachment and its reference.** The host makes `Ref` with
`make_ref/0` at each successful `attach` and returns it in the answer,
so the client learns it from the one call that creates it. Every `run`
names it and every notice carries it. The host answers a `run` whose
`Ref` is not the living attachment's `{error, stale}` and runs nothing;
the client takes a notice whose `Ref` is not the one its own `attach`
returned as nothing. The host monitors its client. The client's end, its
domain's end included, ends the attachment: the host masks the card
interrupt, forgets `Ref`, and takes the next `attach`, which resets the
card and makes a new reference, so a restarted client never meets a card
half-configured by its predecessor and nothing addressed to the old
attachment acts on the new one. The facet row's `in_flight` is 2, which
the attachment's proxy keeps: a
client may send its next list while one runs, and the host runs lists one
after the other in arrival order, never interleaving their steps.

**The host's end.** The answer to `attach` names the attachment's proxy,
`erx_sdio_proxy`, a process of the storage domain that the facet starts
for that `attach` under the grant's limits, as a drive's facet starts a
window proxy
([design-drives.md](design-drives.md#how-the-grant-reaches-the-media-domain)),
and `erx_sdio:attach/1` monitors it in the caller before it returns, so
no client is without the monitor
([design-recovery.md](design-recovery.md#who-holds-what)). The proxy
lives exactly as long as the attachment: the host holds the attachment
for the proxy, under a monitor, and the proxy ends when the host ends, a
restart by `erx_sdio_sup` included, since the host that replaces it
knows no `Ref`; when the client ends; when the facet ends; and when the
client's next `attach` replaces the attachment, which the host tells it.
Each of those ends carries the one reason `detached`, and an end past
the proxy's heap `killed`, as a facet's end carries no term of
the service's ([design-domains.md](design-domains.md#facets)), so the
`'DOWN'` the client sees holds neither the host's state nor any client's
steps, whichever domains hold the grant. The proxy takes the
attachment's runs through the facet's admission path and passes only
`run` on, to the host it attached to; it is the one process of the
storage domain the grantee can message for its attachment, so a stray
message lands there and is dropped, and the host's mailbox holds no
more of a client's than `in_flight` lists. A list takes no more hops
than through the facet: one round trip between the domains and one
within the storage domain. The client takes the `'DOWN'` as its
attachment's end, so the chip process ends and the WiFi domain restarts
and attaches afresh. A `run` in flight when the attachment ends answers
`{error, failed}`, beside the `'DOWN'`. From then until the successor
registers, the facet answers `attach` `{error, failed}` too: then the
client has no attachment, so the answer is an absent peer, which it
waits out with `erx_ladder`'s pause before it asks again:
`wifi_attach_pause_ms`, 1 s, the least time between two hosts' starts,
doubled up to `wifi_attach_pause_max_ms`, 30 s. So is an attach
answered `{error, busy}` while the previous incarnation's attachment is
still ending. A facet not yet installed, at the WiFi domain's start or
after the storage domain's restart, is waited for in the registry
([design-system.md](design-system.md#waiting-for-a-grant)), and a facet
that has ended fails the call, which ends the chip process, so the
domain's restart is granted a new one.

## The WiFi domain

A configured service domain, `wifi`, of the Raspberry Pi's manifests, an
interpreter domain like the storage domain, so it holds no right to make
code ([design-runtime.md](design-runtime.md#who-may-make-code)), running the
`erx_wifi` application. Its facets:

* `wifi_sdio` of the storage domain;
* `wlan0`, an `ether` facet of the network domain;
* `wifi_etc`, a read-only grant of the data partition's `wifi_etc` tree,
  a service directory of the data partition's storage service that holds
  the WiFi configuration and nothing else, as the `etc` tree holds the
  machine's settings ([design-storage.md](design-storage.md#interfaces)),
  mounted at `/etc` in the WiFi domain's own namespace, so the station
  reads FreeBSD's path, `/etc/wpa_supplicant.conf`;
* `wpa_key`, the station's facet of the key holder
  ([Credentials](#credentials)); or in a development build a files
  service of its own that the storage domain roots at the data volume's
  `wifi/` directory and grants to the WiFi domain alone, as it serves
  SSH's `ssh_state` ([design-ssh.md](design-ssh.md#host-keys)), where
  the development key holder keeps its file.

It serves one file tree, `wifi`, to root's session. It holds no device.
The `wifi_etc` tree is granted to the WiFi configuration's
administrators, the session templates its service row names in lines
of their own, `grant @session.system rw` in the Pi's manifests, whose
root session holds the `wifi` tree, and mounted
there at `/etc/wifi`, so an administrator edits
`/etc/wifi/wpa_supplicant.conf`. Its administrators are named, not
derived from the holders of the `wifi` tree (decision D5 of
[design-grants.md](design-grants.md#decisions)): the build proves what
the lines say, and a board that grants `wifi_etc` to a template that
does not hold `wifi` is not refused. The tree is its own,
beside the machine's `etc` tree: the WiFi domain reads none of the
machine's other settings, and no grant but these two reaches the WiFi
configuration but the whole-volume `data` grant of the system domain,
and of root's session in a development build. The WiFi domain can
write neither its configuration nor
the holder's entries, since `wpa_key` has no operation that adds or
replaces a secret, so nothing it parses can add a network that outlives
its restart. The tree is the data volume's `wifi_etc/`, beside the
development holder's `wifi/`. Its service row holds every grant of it,
as [design-grants.md](design-grants.md#the-relation-stated-at-the-service)
shows: `grant @domain.wifi ro at /etc` and the administrators' lines,
so no other grant names it.

```text
erx_wifi_top  (one_for_all, intensity 0: restarts nothing)
 |- erx_wifi_tree_mint  the mint of the wifi tree, from the boot script
 |- erx_wifi_sup        (one_for_all, intensity 0), from the row's -eval
 |   |- erx_wifi_station    the station: the choice, the join machine with
 |   |                      the supplicant and SAE, the memory, the port,
 |   |                      what /svc/wifi shows; first, so the chip process
 |   |                      finds it
 |   |- erx_bwfm            the chip process: the card through wifi_sdio,
 |   |                      SDPCM and BCDC, events, data frames, the medium
 |   |- erx_wifi_keys_dev   development builds only: the key holder,
 |                          serving wpa_admin to root's session
 |- erx_wifi_fs         the wifi tree's file service: ctl's waiting
                        writes, handed to the station; the tree's preparer
```

The domain's boot script starts `erx_wifi`, permanent, before init's
ready report, and its top supervisor starts only the mint of the
`wifi` tree, which must name itself before that report
([design-system.md](design-system.md#facets-a-configured-domain-serves),
"Providers"), as the Bluetooth domain starts its control tree's
([design-bluetooth.md](design-bluetooth.md#the-bluetooth-domain)). The
row's `-eval`, `ok=erx_wifi_top:start_stack()`, runs once init holds
the domain's facets and starts the rest. It first waits in the registry
([design-system.md](design-system.md#waiting-for-a-grant)) for
`wifi_etc` and `wifi_state`, the development holder's: the storage
domain's grants, which reach the WiFi domain once that domain is ready,
whenever that is, while a path under a mount of a facet the registry
does not hold answers `eio`. The wait has no deadline and logs a line
for each grant not held at once, as an absent peer's wait never gives
up ([design-recovery.md](design-recovery.md#wifi)), so the holder and
the station start only once both are held, and neither reads a place
no grant serves. Then it mounts them and starts the holder, then the
station and the chip process, which finds `wifi_sdio` installed or
waits for it, and the file service last, after
the station it hands the tree's commands to; its start sends the mint
the tree's outcome. Neither supervisor restarts anything: the end of
any of their processes ends
the domain, and the domain service starts it again within its row's
restarts, which loads the firmware afresh. That is the one recovery, as
the storage domain's is
([design-storage.md](design-storage.md#the-sd-host-controller)): the
chip's state, the station's and the medium's are one conversation, and
rebuilding them together leaves no partial restart to reason about. A
restart loses the scan table and the failure memory, which are caches,
and nothing else: the configuration is a file and the networks' entries
are the key holder's. A country set through `ctl` lives only in the
station, so a restart loses it as well: only a `country=` line of the
file survives one, and until the file is read (W3) the radio comes back
down with `no_country` until the country is set again.

## The chip

`erx_bwfm` is the one process that talks to the card, named after
OpenBSD's driver; its decisions are pure cores, each built and tested on
the host:

| Core | Decides |
| --- | --- |
| `erx_bwfm_boot` | the bring-up as a state machine whose actions are `sdio` step lists: block sizes, function 1, the chip's identity, cores and windows, KSO, the card-control reset, firmware and NVRAM writes and their read-back, the core start, function 2, watermark and interrupts, save-and-restore |
| `erx_bwfm_talk` | the firmware's conversation from `ver` to the chip's description, one request at a time: the address, the CLM chunks, `clmver`, `cap` and `mfp`, the escan's version and the chanspecs' form, and the settings, with the refusals it passes over ("The address", "The CLM blob" and "Settings" below) |
| `erx_bwfm_chip` | the chip's enumeration ROM into its cores, each with its id, revision, base and wrapper, and the ARM core's bank registers into the RAM's size, as `bwfm_chip_dmp_erom_scan` and `bwfm_chip_tcm_ramsize` (`bwfm.c:1128-1242, 1533-1557`) |
| `erx_bwfm_nvram` | the NVRAM text to the chip's form and its `macaddr`, as `bwfm_nvram_convert` (`bwfm.c:3009-3087`), within the bounds of "The NVRAM" below |
| `erx_bwfm_bus` | the bus and control of the running firmware as a state machine whose inputs are a notice, a list's answers, a control request and a deadline, and whose actions are `sdio` step lists, the next trigger, a deadline, a reply and the process's end ("The bus" and "Control" below); it holds the window, the read-ahead, the request in flight and the drop counts |
| `erx_bwfm_sdpcm` | the hardware and software headers both ways, the transmit credit, read-ahead and glom |
| `erx_bwfm_bcdc` | control requests and replies, matched by request id, and the data header |
| `erx_bwfm_event` | an event frame into a closed set of event records |
| `erx_bwfm_bss` | an escan result's BSS records: each field from one source, the SSID from the record's fixed part and the channel from its chanspec; of the elements, walked by `erx_wifi_elements`, RSN and RSNXE parsed for the choice and the rest kept as bytes |
| `erx_bwfm_mlme` | the station's requests into control requests and frames, and event records into indications for the connection in flight, or a drop ([The seam](#the-seam-to-the-station)) |

**Bring-up.** At its start the process attaches through `wifi_sdio` and
runs `erx_bwfm_boot` to a running firmware, in OpenBSD's order
([What a FullMAC chip leaves to the host](#what-a-fullmac-chip-leaves-to-the-host),
steps 1 to 3): block sizes 64 and 512, function 1 on and ready, the
PLL forced off and the ALP clock awaited (`if_bwfm_sdio.c:294-297`;
`bwfm.c:892`), ALP forced and the SDIO pull-ups turned off
(`if_bwfm_sdio.c:1034-1039`; brcmfmac `sdio.c:3880-3885`), the chip's id
and revision through the backplane window
(`if_bwfm_sdio.c:768-781, 912-950`), the cores read
from the chip's enumeration ROM (below), the ARM core halted, the 802.11
core disabled and the ARM core's RAM's size read from its banks
(`bwfm.c:957, 964-966`), the PMU's revision from its capabilities where
the common core reports a PMU (`bwfm.c:980-985`; brcmfmac
`chip.c:1104-1110`), KSO on the SDIO core from revision 12, the
card-control reset bit and the PMU's resource reload, then the clock
released (`if_bwfm_sdio.c:312-334`; brcmfmac `sdio.c:4526`), with no
write for OpenBSD's disable of function 2 between them, since function 1's
is the one bit I/O Enable holds (`if_bwfm_sdio.c:332`), the ALP clock
asked for again and awaited for the download (`if_bwfm_sdio.c:420-421,
506, 604-609`; brcmfmac `sdio.c:3393, 4233`), firmware written at
`0x198000` and NVRAM at the top of RAM and both read back and compared,
the core started at the firmware's first word, its reset vector
(`if_bwfm_sdio.c:545, 1045`), the clock released (`if_bwfm_sdio.c:548,
645`; brcmfmac `sdio.c:3421`) and the HT clock awaited, the
host's protocol version written to the SDIO core's mailbox data word
(`if_bwfm_sdio.c:438-442`; fact 29), function 2 enabled and its ready
bit awaited, the host interrupt mask, a watermark of 8 with neither
brcmfmac's watermark enable nor its message-busy control, as OpenBSD
writes it ([Context](#what-a-fullmac-chip-leaves-to-the-host), step 3),
the card's
interrupt enables for functions 1 and 2 and the master enable (SDIO
Table 6-1), and save-and-restore where the chip reports it. The process
accepts chip ID `0x4345` only when its revision is not 9, which is the
43456 (`if_bwfm_sdio.c:377-381`), and refuses every other chip, since
the image carries only the 43455's files. The boot log names the chip and
revision, which is W0's line. Then the reads of `ver` and
`cur_etheraddr`, the CLM blob in chunks, and the reads of `clmver`,
`cap` and `mfp` (brcmfmac `common.c:298, 378, 401`; `feature.c:228-252,
332`), which make the chip's description
([The seam](#the-seam-to-the-station)): the log records it, one line
each for the firmware's version, the CLM's version, `cap` and the
address, and the station shows it at `/svc/wifi`, which is W1's line.

**The ROM and the RAM.** The cores are found as both drivers find them,
by walking the chip's enumeration ROM from the pointer in the common
core's register `0xfc` (`bwfmreg.h:34`; `bwfm.c:1128-1242`; brcmfmac
`chip.c:905-962`), so no core's address is written into erXos. The
chip process reads the ROM as one block, from its pointer to the end
of the 4 KiB page that holds it (`bwfm_erom_bytes`, 4,096), in one list,
so the read never passes the ROM's page, nor the 32 KiB backplane
window that holds the page, past whose end an access would reach
function 1's own registers; and `erx_bwfm_chip` decodes it with a
cursor that every descriptor advances: a component without its second
descriptor, an address descriptor that runs past the block, or a block
with no end-of-table descriptor is refused, and so is a ROM that names
no common core, no SDIO device core or no ARM CR4. Neither driver bounds
the walk (it reads until the end-of-table descriptor); the bound is
erXos's, since the ROM is chip input, and the board's ROM length is
logged with W1's lines. The RAM's size is the sum of the CR4's banks,
each `(bsz + 1)` blocks of 8 KiB, or 1 KiB where the bank says so, over
the bank counts of its capability register (`bwfm.c:1533-1557`;
`bwfmreg.h:86-94`). Its fields bound it, at most 30 banks of 1 MiB, so
the top of RAM, `0x198000` plus the size, stays inside 32 bits with no
check of its own. The PMU's registers, which the resource reload and
the save-and-restore check reach, are the common core's, or the PMU
core's where the common core is of revision 35 or later and its
extended capabilities set the AOB bit (`bwfm.c:1027-1040`;
`bwfmreg.h:31-32`); what keeps every write inside the RAM the chip claims
is the size check of "The files" below.

**The firmware's ready signal is function 2's ready bit, then its first
answer.** Neither driver waits for anything else: OpenBSD enables
function 2 after it starts the core and polls the function's ready bit
for up to 5 s (`if_bwfm_sdio.c:443`; `sdmmc_io.c:246-248`), brcmfmac for
up to 3 s (fact 29), and each then sends its first control request at
once (`bwfm.c:256-264`; brcmfmac `common.c:298`). So the chip process
waits for the ready bit within `wifi_ready_bound_ms` (below), then sends
`ver` under the control deadline of 2.5 s ("Control", below); a
firmware that never starts runs out one of the
two, and either ends the chip process with the wait named in the log.
That is the WiFi stack's one rung, `domain_restart`, which the domain
service paces by its row's restarts
([design-recovery.md](design-recovery.md#wifi)). The host mailbox's data
word is read and acknowledged on each notice whose status raises it, as
both drivers do (`if_bwfm_sdio.c:722-731`; brcmfmac `sdio.c:1108-1167`);
its ready bits are counted, the protocol version beside them compared
with the host's and a mismatch logged, as brcmfmac logs one, and nothing
waits for them.

Nothing reads the shared structure at the top of the chip's RAM. At its
ready bits both drivers take from it only the address of the firmware's
console, OpenBSD for a reader compiled only under `BWFM_DEBUG`
(`if_bwfm_sdio.c:63, 650-676, 742-743`) and brcmfmac only under `DEBUG`
(`sdio.c:1095-1106`); brcmfmac reads it otherwise only after a failure,
for the firmware's trap record (`sdio.c:3120-3128`). No part of this
design consumes the console or the trap record: a failure ends the
domain and the firmware is loaded afresh, so neither reader, nor the
parser of chip input each would need, is built.

**Waits.** Every wait of the bring-up is one row of one table, and the
chip process runs every row the same way. A row names the list that
makes the change, the register the wait reads, the state that ends it,
whether each poll writes the change again first, and its bound. The
list that makes the change ends with a read of the register, unless the
row says the first read waits for the first poll; while the state is
not reached, the process reads again every 10 ms (`wifi_wait_poll_ms`),
a timer between `run` lists and never a step, so the SDIO host holds no
list open while the chip settles; the last timer is cut to what is left
of the bound, so the last poll reads at the bound and a wait never ends
a poll period early. A wait that passes its bound, counted
from the answer of the list that made the change, ends the chip process
with `{wait, Name}` in its log line. That is the WiFi stack's one rung,
`domain_restart`, which reloads the firmware
([design-recovery.md](design-recovery.md#wifi);
[Failure handling](#failure-handling)). No wait has a second outcome.

| Wait | The change | Each poll | Ends when | Bound | Evidence |
| --- | --- | --- | --- | --- | --- |
| `f1_ready` | function 1's enable | reads `03h` | function 1's bit is set | 3 s, `wifi_ready_bound_ms` | facts 28, 29 |
| `alp` | the ALP request and the PLL forced off, written to function 1's chip-clock register | reads that register | ALP or HT reads available | 1 s, `wifi_clock_bound_ms` | `if_bwfm_sdio.c:1008-1032`; brcmfmac `sdio.c:311-312, 3851-3878` |
| `core_reset` | a core's agent reset written, when its first read shows the core out of reset | reads the agent's reset control | it reads exactly the reset value | 20 ms, `wifi_core_reset_bound_ms` | `bwfm.c:1068-1091`; brcmfmac `chip.c:359-375` |
| `core_release` | the agent's reset cleared | writes the clear again, then reads | the reset bit reads clear | 20 ms, `wifi_core_reset_bound_ms` | `bwfm.c:1108-1118`; brcmfmac `chip.c:459-467` |
| `kso` | KSO set on the SDIO core, from revision 12; first read at the first poll | writes KSO again, then reads | keep-on and device-on read set | 1 s, `wifi_clock_bound_ms` | fact 30 |
| `download_alp` | the ALP request alone, before the download, after the clock was released | reads the chip-clock register | ALP reads available | 1 s, `wifi_clock_bound_ms` | `if_bwfm_sdio.c:420-421, 506, 604-631`; `if_bwfm_sdio.h:64-66`; brcmfmac `sdio.c:3393, 4233` |
| `ht` | the HT clock requested | reads the chip-clock register | HT reads available | 1 s, `wifi_clock_bound_ms` | fact 30 |
| `f2_ready` | function 2's enable, after the core starts | reads `03h` | function 2's bit is set | 3 s, `wifi_ready_bound_ms` | `if_bwfm_sdio.c:443`; fact 29 |

The names and bounds are rows of `abi/formats/wifi.txt`, from which the
generator makes the table `erx_bwfm_boot` runs and the test cases of
[Verification](#verification) run one by one, so a wait added to the
bring-up is a row, with its bound and its test, or it is not a wait.
`core_reset` and `core_release` are the two halves of every core
reset of the sequence, OpenBSD's `bwfm_chip_ai_disable` and
`bwfm_chip_ai_reset` (`bwfm.c:1062-1125`): the CR4 halted and the
802.11 core disabled once, before KSO and the card-control reset
(`bwfm.c:957, 1288-1307`), and the CR4 started (`bwfm.c:1275-1285`).
`bwfm.c` halts the cores a second time only after a bus's reset hook
(`bwfm.c:959-962`; brcmfmac `chip.c:1043-1048`), and neither driver's
SDIO bus has one (`if_bwfm_sdio.c:186`; brcmfmac `sdio.c:3941-3946`).

The bounds are Linux's and OpenBSD's choices, not the vendor's. Both
waits on a function's ready bit take 3 s, the bound brcmfmac gives
function 2 (fact 29), since the host reads no CIS and Linux's core
waits up to 1 s for a card without the CIS value (fact 28). ALP takes
brcmfmac's 1 s, `PMU_MAX_TRANSITION_DLY`, where its comment expects up
to 15 ms (`sdio.c:3859-3860`) and OpenBSD reads the register 1,000
times back to back; the download's ALP takes the same, where OpenBSD
reads up to 5,000 times 1 ms apart (`if_bwfm_sdio.c:625-631`). A core's reset and release take 20 ms, two polls:
OpenBSD reads the reset back up to 300 times after 20 us and writes
the release up to 50 times 60 us apart, about 3 ms, and brcmfmac does
the same, its spin bounded by 300 (whose unit, in a macro the copy
read does not hold, is *unverified*) and its writes 40 to 60 us
apart; the microsecond delays are not steps, since each command of the list takes about 15 us
([Performance](#performance)) and a state not reached at the list's
read is read again at the next poll. KSO takes brcmfmac's 1 s after its
first 2 ms, which the first poll covers; brcmfmac rewrites and reads
KSO every 50 us where the chip process does so every 10 ms, which can
delay a wake by one poll period.

Neither driver stops at a core that misses its reset or release: each
prints `timeout on core reset` and goes on (`bwfm.c:1089-1090,
1117-1118`; brcmfmac breaks out of its loop, `chip.c:463-465`). The chip
process ends there instead, since a second outcome would be a second
kind of wait, and a CR4 still running while its RAM is written, or one
never released, gives no firmware that could start. Both drivers also
refuse at once a first read of the chip-clock register whose request
bits differ from those written (`if_bwfm_sdio.c:1016-1020`; brcmfmac
`sdio.c:3863-3867`); the chip process has no such check, since `alp`
then runs out with the same rung one second later, on a chip broken
either way.

**The files.** Firmware, NVRAM and CLM blob are data files of
`erx_wifi`'s `priv` directory, placed there by the packer as it places
the Bluetooth patch in `erx_bt`'s
([design-bluetooth.md](design-bluetooth.md#the-bring-up)): the WiFi
domain's row names each, `-erx_wifi firmware 'cyfmac43455-sdio-standard.bin'
nvram 'brcmfmac43455-sdio.txt' clm 'cyfmac43455-sdio.clm_blob'`, the
packer takes only the file its `deps.lock` pin fetched and verified,
under that name, with no directory part, and the chip process reads
each with `file:read_file/1` from `code:priv_dir(erx_wifi)` at
bring-up. The pins are firmware-nonfree's at `b1833f18`
([Sources](#sources)), under Cypress's driver license,
`LicenseRef-Cypress-driver`: `copyright` puts every
`debian/added-firmware/*/*43455*` file under `binary-redist-Cypress`
(lines 597-599), whose stanza (from line 2139) is word for word the
text of the Bluetooth patch's `LICENCE.cypress`, so that pin,
`cypress-bt-license`, is the files' notice too
([design-bluetooth.md](design-bluetooth.md#the-bring-up)). The license
is recorded with the pinned files and accepted automatically, as
FreeBSD's ports accept a vendor firmware's license
(`net/wifi-firmware-kmod/Makefile.inc` line 20, `LICENSE_PERMS` with
`auto-accept`), a handling rule erXos adopts: its tokens let the files
and the packages that carry them be mirrored, and not sold. A row that
names no firmware, as an image without the WiFi domain's files has, is
a defined state, not a failure: the bring-up stops once the chip is
identified, after W0's line `CYW43455 rev N`, the station reports the
radio `down` with the reason `no_firmware` at `/svc/wifi`, and the chip
process holds the attachment without restarting; a row that names the
files brings the chip up as below. Nothing checks a
file's hash at run time: the fetch step verified it and the system
partition's root hash covers it, so a second hash would re-check
erXos's own output.
The standard image, not the minimal one, which drops roaming, radar
detection and antenna diversity to serve more clients as an access point
(firmware-nonfree's `cypress/README.txt`). The process checks that the
firmware and the converted NVRAM together fit the RAM the chip reported
before it writes anything, so every write and read-back lies inside it.

**The NVRAM.** `erx_bwfm_nvram:convert/1` takes the file's bytes and
answers `{ok, Image, Mac}`, `Mac` being the text's `macaddr` as six
bytes or `none`, or `{error, {nvram, Reason}}`, on which the chip
process ends with the reason in its log line, as on every bring-up
failure. The text is a third-party file: its pinned hash fixes which
bytes arrive, not that they parse, so the converter checks what it
reads, and a board that pins another file meets the same checks.

* **Input.** At most `bwfm_nvram_bytes`, 16,384 bytes, eight times the
  pinned file's 2,074; a longer text is refused as `too_large` before
  anything is converted.
* **Conversion**, as OpenBSD's (`bwfm.c:3025-3043, 3068-3080`):
  carriage returns dropped; a line whose first remaining byte is `#`
  dropped, and so is a line with nothing left; every other line ended
  by a NUL in place of its newline; then one to four NULs to the next
  multiple of 4; then the length token, the converted text's length in 4-byte
  words in the low 16 bits and their complement in the high 16,
  little-endian. Every other byte passes as it is, for the firmware to
  read.
* **Output.** At most the input's length plus 8 bytes, the padding and
  the token, so at most 16,392 bytes, 4,098 words. The generator of
  `abi/formats/bwfm.txt` refuses a `bwfm_nvram_bytes` whose output
  could pass 65,535 words, so the 16-bit count never wraps: OpenBSD masks
  it (`bwfm.c:3075`) and would write a wrong count silently, and the RAM
  check of "The files" does not catch that, since a wrapped count still
  fits.
* **`macaddr`.** The variable, a line as the firmware reads it between
  NULs, so that a NUL inside a line starts one, whose bytes before its
  first `=` are `macaddr` must give six fields of two hexadecimal digits joined by
  `:`, and nothing more. Any other value, or a second such line, is
  refused as `macaddr`: the address check below compares the chip's
  answer with this value, and a value the converter could not read
  would let the address every Pi shares pass as the board's own. A text
  with no such line gives `none`.

**Loading.** The firmware goes to RAM through the 32 KiB backplane
window (`if_bwfm_sdio.h:74-76`; `if_bwfm_sdio.c:912-945`): a window's
part is the window's address, three CMD52 writes, then CMD53s of 64-byte
blocks, two to a full window since one carries at most 511 blocks, and
a byte-mode CMD53 for a tail shorter than a block, padded to 4 bytes as
OpenBSD pads it. A list carries two windows, 65,536 bytes, which is
`sdio_bytes_max`, in at most a dozen steps, and its read-back is a list
of the same shape whose answers the process compares with the bytes it
sent; the NVRAM, about 2 KiB, is one list each way. The
image and NVRAM bytes cross between the domains twice, once each way,
which is the least the read-back both drivers make costs
(`if_bwfm_sdio.c:499-545`); within the WiFi domain the lists are
sub-binaries of the file's one binary, so nothing is copied to build
them ([Performance](#performance)).

**The CLM blob.** The blob goes to the firmware as `clmload` requests of
at most 1,400 bytes each, the first flagged as the beginning and the
last as the end, each with handler version 1 and a zero CRC
(`bwfm.c:3090-3132`; brcmfmac `common.c:130-187`). The CLM is loaded
when the firmware has answered every request with status 0, as
OpenBSD takes a chunk's answer (`bwfm.c:3116-3121`); `clmver`, read
next, is logged as the version the firmware then runs. A refused chunk
ends the bring-up: the process reads `clmload_status` once and logs it
with the chunk's number, as brcmfmac reads it only after a refusal
(`common.c:176-185`), then ends, so the domain restarts and loads
afresh. Neither driver reads the status after a load the firmware
accepted, and the chip process does not either.

**The address.** `wlan0`'s hardware address is what the firmware
answers to `cur_etheraddr`, as both drivers read it (`bwfm.c:261-264`;
brcmfmac `common.c:296-301`), when that answer could be this board's
own: unicast, not zero, not Broadcom's default `00:90:4c:c5:12:38`,
which brcmfmac replaces (`common.c:258, 303-311`), and not the NVRAM
text's `macaddr`, which the pinned file gives every Pi alike
(`brcmfmac43455-sdio.txt` line 9, `b8:27:eb:74:f2:6c`). Any other answer,
and a refusal, is replaced; both drivers end on a refusal (`bwfm.c:261-264`;
`common.c:298-302`), but a refused read leaves the interface no address of
the board's own, which is the case the random address exists for: the chip process makes a random address from
`erx_bytes:entropy/1`, as the Bluetooth domain makes its own
([design-bluetooth.md](design-bluetooth.md#the-identity-address)),
unicast and locally administered (the first byte's two low bits `10`;
IEEE 802's text for those bits is *unverified* here), sets it with
`cur_etheraddr` before `up`, as OpenBSD sets the address in `bwfm_init`
(`bwfm.c:458-459`) and brcmfmac its random one (`common.c:309`). That
address lasts until the domain's next start. Which of the two the Pi's
chip gives is F17. OpenBSD's other source, the tree's
`local-mac-address` appended to the NVRAM (`bwfm.c:3052-3064`), has
none here: the board's WiFi node carries no such property (fact 9).

The address keeps its source, `chip` or `random`, as brcmfmac marks
its replacement random (`common.c:306-307`): the log line and the
chip's description at `/svc/wifi` give both, so a reader can tell a
device's address from one erXos made. Each promises only what its
source can:

* **A chip address** is the firmware's claim. Nothing checks it
  beyond the four conditions above, since the firmware holds the radio
  and could send under any address in any case
  ([Security](#security)); it is unique only as far as the chip's maker
  programmed it, and it is the same on every network, every start.
* **A random address** has 46 random bits. Two machines share one
  only by chance, with a probability of about `n^2 / 2^47` for `n` of
  them on one network, and the chip process does not detect it. It changes at each start
  of the WiFi domain and stays the same on every network joined until
  then, so networks seen during one run can link the machine's visits:
  it gives no separate identity per network.

**The bus.** On each interrupt notice the process runs one list: the
SDIO core's interrupt status read and cleared, the mailbox read when
it says so, then the frames of function 2, and `rearm` last once
function 2 has nothing more. The status is cleared before any frame is read, so a frame
that arrives after the clear raises the next notice rather than being
lost behind it. A card whose interrupt is still asserted at the rearm
brings the next notice at the next poll, and a list that stops at 32
frames, each subframe of a glom one of them, sends the process a message for the next list in place of the
rearm, behind the messages already in its mailbox, so one trigger at a
time leads to the next list and a firmware that always has
another frame cannot keep the process from its mailbox, where the
station's requests and the network domain's frames wait. A frame is read one of two ways, as
OpenBSD reads it (`if_bwfm_sdio.c:1213-1263`):

* **header first**, when the next length is unknown: a read of the
  12-byte headers; `erx_bwfm_sdpcm` checks the length against its
  complement, at least the headers' 12 bytes and at most the frame
  bound, OpenBSD's 64 KiB buffer (`if_bwfm_sdio.c:266`), and then the
  process reads the rest of the declared length, rounded up to 4 bytes
  as OpenBSD rounds it (`:1257-1263`), in a second list;
* **read-ahead**, when the previous frame's software header gave the
  next length: one read of that many bytes, whose header must declare
  no more than was read (`:1243-1247`).

Then the whole frame is checked before any field is used: a data offset
inside the frame, a length of at most 2,048 bytes for a data or event
frame, brcmfmac's `MAX_RX_DATASZ` (`sdio.c:304, 1419-1425`), and for a
glom a descriptor of whole 16-bit lengths whose sum fits the transfer,
naming at most `bwfm_list_frames` subframes, a list's frames, since each
subframe counts against the list's 32 and a glom is routed whole,
each subframe with headers of its own that pass the same checks and
whose channel is data or event, never control or glom
(`if_bwfm_sdio.c:1294-1410`; brcmfmac `sdio.c:1427-1437`). A frame that
fails a check is dropped and counted by its reason, named `sdpcm_` first, and a header that
fails ends the read-ahead, so the next read starts from a header again.
The software header of every accepted frame or superframe, not a glom
subframe's, updates the firmware's maximum sequence number, and one that
fails a check leaves it as it was, because a malformed frame must not move
the window; OpenBSD takes the maximum before its data-offset and channel
checks (`if_bwfm_sdio.c:1249`). Transmission takes at most the
window between it and the next sequence number, at most 32 frames a list
(`if_bwfm_sdio.c:1077-1093`).

The process answers `erx_bwfm:counts/1` with every drop count of the
bus, the medium and the seam's core, and the mailbox's ready bits counted, within the
caller's wait, the source of the chip's counts at `/svc/wifi`. The halt bit is the
firmware's trap, after which it answers nothing: it ends the process as
`firmware_halt`, the ladder's first rung, so the WiFi domain restarts and
reloads the firmware.

**The channel is the frame's kind.** `erx_bwfm_sdpcm` returns each frame,
and each glom subframe by its own software header, tagged with its
SDPCM channel: `{control, Bytes}`, `{event, Bytes}` or `{data, Bytes}`,
and the process routes by the tag alone. A control frame is a BCDC reply;
an event frame goes to `erx_bwfm_event` and nowhere else; a data frame
is an Ethernet frame and is never parsed as an event. This is
brcmfmac's split, which hands the event channel to its event handler and
the data channel to the network stack with event handling off, a glom's
subframes each by their own channel (`sdio.c:2047-2053, 1714-1718`;
`core.c:502-540`); OpenBSD's driver hands both channels to one receive
path (`if_bwfm_sdio.c:1278-1279, 1401-1402`), where an Ethernet frame
from the air that carries the event ethertype would be read as an event.
Under the split, nothing a radio peer sends becomes a firmware event:
what the air sends arrives on the data channel.

**Control.** Requests come only through the chip process, which hands
them to `erx_bwfm_bus` in order, only once the bus has carried out its
last input's effects, and keeps them in one queue. Each caller makes its
next request only once its last is answered, so the queue holds at most
one request a caller and needs no bound of its own. One BCDC
request is on the wire at a time, the queue's oldest, with a request id
the reply must carry, and a reply of a length the request did not allow
is refused; the next goes when it is answered. A control frame that
arrives while the request's frame still waits for SDPCM's window answers
nothing sent, and is dropped as unsolicited. A reply missing for 2.5 s,
brcmfmac's wait (`sdio.c:40`), counted from when its request becomes the
one in flight, ends the process, and so does its reply read after the
2.5 s: the core holds the request's absolute deadline and the time each
input is handed over, so a receive list slowed by the card cannot
stretch the deadline past its timer. Callers are `erx_bwfm_mlme`, for
the station's requests, and the
process's own bring-up; a variable's name and value are built by the
caller from the generated layouts and never parsed back but by those
layouts. The bring-up's conversation hands the bus to `erx_bwfm_mlme`
when it ends in the chip's description, before the station can ask
anything, so the two callers never overlap and each reply goes to the
caller whose request is in flight. A refused request ends the process
only where the bring-up's own requests and `up` end it ("Settings", [The
country](#the-country)); a refused `country` or `escan` is answered to
the station ([The seam](#the-seam-to-the-station)).

**Events.** An event-channel frame is an Ethernet frame behind its BCDC
header, which `erx_bwfm_event` takes only with ethertype `0x886c`,
Broadcom's OUI, the event user subtype and an event message whose data
length fits the frame (`bwfmreg.h:754-783`; `bwfm.c:2367-2374`; brcmfmac
`fweh.h:365-390`), and only for an event number the station sets in the
firmware's mask: OpenBSD's eight for a station (`bwfm.c:492-500`) but `eapol` (25),
since the station takes EAPOL from the data channel, whether or not the event also
comes (F25, UNVERIFIED), and `if` (54), which names
nothing the station acts on;
brcmfmac's `set_ssid` (0), `deauth_ind` (6) and `disassoc_ind` (12),
which OpenBSD's station mask lacks and which carry a join's outcome
and an access point's leaving (`fweh.h:26-38`; `cfg80211.c:6270-6340`);
and, with `sae_ext`,
events 187 to 190 (below). Anything else on the event channel is dropped and
counted by its reason, tagged with the layer that refused it, as every
drop of the chip's cores is, so a count names `bcdc`'s short header
apart from `event`'s; a number outside the mask is counted as `unknown`
and never acted on. A record holds the event's kind, status, reason,
address and data, and no text field: the firmware's interface name is
padding in the layout, never read. The data is the firmware's bytes, an
escan result's SSIDs among them, and reaches a log or `/svc/wifi` only
through that sink's escaping. Its record goes to
`erx_bwfm_mlme`, which makes an indication of it for the station only
when it concerns the connection in flight
([The seam](#the-seam-to-the-station)).

**Data.** A data-channel frame is an Ethernet frame behind its BCDC
header for interface 0, `wlan0`; one for another interface is dropped, counted as
`bcdc_interface`, and one shorter than an Ethernet header as `ether_short`.
Ethertype `0x888e` is EAPOL and goes to the station as an
`eapol` indication, within the station's credit
([The seam](#the-seam-to-the-station)); any other
frame, `0x886c` included, goes to the medium's client while the port is
open, within the credit the client granted in its answer, and is dropped,
counted as `port_closed`, while it is not, and as `ether_no_credit` while it is
open and no credit is left. Frames
from the medium's client go to the chip only while the port is open,
and are dropped, counted as `ether_port_closed`, with their credit returned, while it is not;
as the port closes or the link ends, the bus drops the link's frames still waiting for the
chip the same way, so none reaches it with the port closed. `wlan0` carries IPv4
(`0x0800`), ARP (`0x0806`) and IPv6 (`0x86dd`) alone, an allow-list applied both ways
at the seam: a frame of any other ethertype, EAPOL's and RSN pre-authentication's
(`0x88c7`) among them, one behind an 802.1Q, 802.1ad or `0x9100` tag, whatever it
tags, and a length-field frame, whatever its LLC/SNAP header names, is dropped, counted
as `ether_type`, the medium's client's with its credit returned and the chip's without
spending the client's credit, and one from the client shorter than an Ethernet header as
`ether_short`, its credit returned. So EAPOL travels only on the station's own path. The
medium's drops are named `ether_` first, beside `ether_port_closed` a message of an ended link
as `ether_stale`, one of no shape as `ether_malformed`, and frames past the credit, the grant
less the client's frames still waiting for the chip, or credit returned past what the process
has sent the client, as `ether_over_credit`. The process
grants the medium's client `wifi_ether_credit`, 64 frames, in its offer
([The `ether` interface](#the-ether-interface-and-wlan0)): two lists of
the bus's 32 frames, so the next list's frames are waiting while one
runs, and the 64 frames the network driver hands a transport at once
([design-network-stack.md](design-network-stack.md#the-driver),
"Transmitting"). Frames beyond SDPCM's window wait in the process within
that credit, about 97 KiB at the MTU.
The station's frames, EAPOL ones, go to the chip from `wlan0`'s address in the order the station
sent them, before any control request the station sent after them
([Concurrency](#concurrency-and-ordering)). Each belongs to its connection,
named by the connection's reference: the connection's end, however it ends,
drops those still waiting for SDPCM's window, counted `stale`, so none reaches
the chip after it, toward the old BSS or during the next join. At most
`wifi_ind_credit` of them wait, since the station answers an indication with at
most one frame; one past them, which only a window the firmware holds shut while
the air repeats message 1 lets pile up, is dropped and counted `eapol_queue_full`.

**The scan's forms.** After `cap` and `mfp` the conversation reads the
two answers an escan's layout depends on, as OpenBSD reads them
(`bwfm.c:256-278`): the `scan_ver` variable, the version of the escan
request's parameters, 0 or 2 (`bwfm.c:2258-2262`; brcmfmac
`fwil_types.h:50-54`), and the io type that `BWFM_C_GET_VERSION`
(`bwfmreg.h:247`) answers, which says whether chanspecs are in the
802.11n or the 802.11ac encoding (`bwfm.c:1864, 1905`). A refused
`scan_ver` reads as version 0, as OpenBSD reads a firmware without the
variable (`bwfm.c:277-278`). The chip
process decodes the forms the pinned firmware, 7.45.286, answers and no
other: an answer of another form ends the bring-up as
`{unsupported, Name, Value}`, naming the variable or command and what it
answered, so a second firmware is a change to the cores that names its
forms, never a record read in the wrong layout. A refused io-type read
ends the bring-up as `{control, io_type, Status}`, as OpenBSD's attach
fails on it (`bwfm.c:256-259`). A BSS record carries a version of its
own, seen only in a scan's results: a record of another version than
the pinned firmware's is dropped and counted as `bss_version`, never
decoded. `erx_bwfm_bss` refuses an escan result whole, by the name of
the check it fails, `bss_version` among them, and the chip process
counts the refusal by that name with `bss_` before it (`bss_chanspec`;
`bss_version` and its like as they are, the elements' refusals as
`bss_elements_rsn_version` and the like), a closed set of names
that carries none of the firmware's values. The pinned firmware sends
one record a partial event and none in the success event (F19), and
`erx_bwfm_bss` takes those forms only: a `bss_count` of 0 or 1, and an
event of more records, a form the firmware is not seen to send, is
refused as `bss_count`; so a refusal drops the one BSS that failed. The
control channel of a 160 MHz chanspec is read by the order of the 40
and 80 MHz ones (`bwfm.c:1940-1981`), which no source read states for
160 MHz and the probe did not see: an open fact, whose cost if wrong is
a wrong channel shown for such a BSS. The pinned firmware refuses `scan_ver` and answers the io
type 2, so the chip process sends version 0's escan parameters, reads
802.11ac chanspecs and takes BSS records of version 109 (F19 of
[Facts](#facts-this-design-does-not-have)).

**Settings.** Before the station's first command the process sets what
OpenBSD's `bwfm_init` sets (`bwfm.c:435-578`): the event mask, the
power-save mode, the join preference, `mpc`, `txbf`, infrastructure
mode, no access point, the scan's dwell times, 40 ms a channel, 40 ms a
channel while unassociated and 120 ms a passive channel
(`BWFM_C_SET_SCAN_CHANNEL_TIME`, `BWFM_C_SET_SCAN_UNASSOC_TIME` and
`BWFM_C_SET_SCAN_PASSIVE_TIME`, `bwfmreg.h:302-309`; `bwfmvar.h:63-65`;
`bwfm.c:523-537`), the offloads asked off (`arp_ol`, `arpoe`, `ndoe`);
and `roam_off` 1, so the firmware never roams on
its own and the station chooses every BSS, as Raspberry Pi OS asks of
brcmfmac with `roamoff=1` (`rpi-brcmfmac.conf`; brcmfmac
`cfg80211.c:7095`). When `cap` names `sae_ext`, the mask is set through
`event_msgs_ext` and includes events 187 to 190 (`cyw/core.c:17-21,
79-99`). The one setting of `bwfm_init` it holds back is `up`
(`bwfm.c:554`): the process issues `country` and then `up` only when the
station hands it a country ([The country](#the-country)), and until then
the chip runs its firmware and answers control with its interface down,
and the station sends it no scan or join. Whether the firmware takes
`country` while down is F10 of [Facts](#facts-this-design-does-not-have).

Two settings of `bwfm_init` it does not make: `toe` 0 and `sup_wpa` 0
(`bwfm.c:562, 569`). The Pi 4's firmware, 7.45.286, answers both with
-23, unsupported, and the bring-up would end on the first of them
(`{control, toe, -23}` in `console-boot1-wifi-w0.log` and then
`{control, sup_wpa, -23}` in `console-all.log`, on the Pi 4,
`~/erxos-history/board/2026-12-04-wifi-w1/`, commit `f1e3057`); brcmfmac, in
FreeBSD's ISC copy, makes neither setting: it never sets `toe` (it only reads
`toe_ol`, `core.c:619`) and sets `sup_wpa` only to 1, for its firmware
supplicant (`cfg80211.c:2561-2567`). Whether the supplicant runs in the
host or in the firmware is settled by the station package, which runs
it in the host ([The supplicant](#the-supplicant)); the bring-up never
turns the firmware's supplicant on, and whether a firmware that has one
starts with it off is unverified
([Alternatives considered](#alternatives-considered), "The firmware's
supplicant").

The settings go one at a time, each once the last is answered. A
refusal of a setting whose refusal both drivers pass over is logged and
the next setting made: `txbf` (`bwfm.c:553`; brcmfmac
`common.c:467-468`), `ap` 0 (`bwfm.c:556`; `cfg80211.c:5566-5568`) and
the offloads `arp_ol`, `arpoe` and `ndoe` (`bwfm.c:559-561`; `core.c:113-134`).
Any other refusal ends the bring-up as `{control, Name, Status}`: the
three dwell times, which OpenBSD ends on (`bwfm.c:523-537`); the
event mask, the power-save mode, `mpc` and `infra`, which one driver or
both end on (`bwfm.c:469-551`; `common.c:420-460`;
`cfg80211.c:1479-1484, 7982-7984`); the join preference, which OpenBSD
ends on and brcmfmac logs (`common.c:106-108`); and `roam_off`, which only
brcmfmac sets, and ends on (`cfg80211.c:7095-7099`). A setting erXos
makes is passed over only where both drivers make it and pass over its
refusal.

### The seam to the station

The station asks the chip process for what 802.11 calls the MAC
sublayer's management requests, and hears its confirmations and
indications; `erx_wifi_mlme` owns the records of both, and
`erx_bwfm_mlme` is the translation. Fuchsia's layer for FullMAC chips is
the same translation, from standard requests to a vendor's calls
(`wlan/lib/mlme/README.md`). The names are the standard's, with
authentication and association folded into one `connect`, since the
firmware does both:

| Request | The standard's primitive | What `erx_bwfm` does |
| --- | --- | --- |
| `{start, Country}` | none: the radio's start | `country`, then `up` ([The country](#the-country)) |
| `{scan, Ref, Spec}` | MLME-SCAN.request | an escan with a sync id it keeps for `Ref`; `Spec` names the SSIDs to probe for, those of blocks with `scan_ssid` or, in a scan's second pass, the network an `ssid` command names ([Scanning and the lifecycle](#scanning-and-the-lifecycle)): with none the scan is passive, as OpenBSD's is unless it looks for one network (`bwfm.c:2162-2173`), so the station sends no probe that a block or a command did not ask for; a `Spec` of more than `wifi_networks_max` (16) SSIDs is answered `aborted` at once, with no escan, and counted as `scan_ssids`, so no escan outgrows a control frame |
| `{connect, Ref, Bss, AKM, PMF, Elements}` | MLME-JOIN, -AUTHENTICATE and -ASSOCIATE.request | of `Elements`, the station's RSN element and RSNXE, the RSN element in `wpaie`, then `wpa_auth`, `wsec`, `auth`, `mfp`, in OpenBSD's order and both drivers' place for `wpaie` (`bwfm.c:2005, 2030-2040`; `cfg80211.c:2491, 2520-2539`); of the rest only vendor-specific elements, which is all brcmfmac hands the firmware as the association request's elements (`cfg80211.c:2494, 4908`; F14), so a PSK join sends none and the RSNXE waits for W5's SAE join; an open join sets `wpaie` empty, as brcmfmac does for every connect without an RSN element (`cfg80211.c:2470-2491`), so no element of an earlier join lingers, and the four to zero; then `join` with the BSS's address and channel, a 20 MHz chanspec of its control channel, so the firmware's join scan does not sweep the band (`bwfm.c:1985-2060`), with brcmfmac's dwell times for a join given its channel, 320 ms active, 400 ms passive and a probe each 20 ms (`cfg80211.c:105-107, 2616-2635`; F28), so an open join is six control requests; a refused setting or `join` fails the connect, with no fallback to `BWFM_C_SET_SSID` such as both drivers keep (`bwfm.c:2053-2063`; `cfg80211.c:2644, 2668`) |
| `{auth_frame, Ref, Frame}` | an Authentication frame of MLME-AUTHENTICATE, sent by the host | `mgmt_frame`, with a packet id it keeps |
| `{auth_result, Ref, ok \| failed}` | the host's verdict on external authentication | `auth_status` |
| `{eapol, Ref, Frame}` | MLME-EAPOL.request | a data frame of ethertype `0x888e` |
| `{set_keys, Ref, Id, Keys}` | MLME-SETKEYS.request | one `wsec_key` per key, AES-CCM for every slot, each with its receive counter, the low 48 bits split into `rxiv_hi` and `rxiv_lo` with `iv_initialized` set (`cfg80211.c:2919-2934, 2958-2966`); the pairwise key with the access point's address and each group key without one, so the pairwise key and GTK key id 0 are two keys in the chip, as brcmfmac tells them apart (`cfg80211.c:2898-2917`) |
| `{delete_keys, Ref}` | MLME-DELETEKEYS.request | a `wsec_key` of zero length with the primary flag per index of an installed key, the pairwise key and GTK id 0 sharing index 0 (`bwfm.c:2928-2938`; `cfg80211.c:2852-2857`) |
| `{disconnect, Ref, Reason}` | MLME-DEAUTHENTICATE.request | `BWFM_C_DISASSOC` (`bwfmreg.h:275`; `bwfm.c:2965`) with the reason's number and the BSS's address, as brcmfmac's disconnect sends them (`cfg80211.c:2701-2704`), where OpenBSD sends none; the connection is then forgotten, so the station's own leaving raises no `disconnected` (F23) |
| `{port, Ref, open \| closed}` | the 802.1X controlled port | the gate on data frames, and `wlan0`'s link |
| `{credit, N}` | none: flow control | returns `N` units of the station's credit (below) |

| Indication | The standard's primitive | From |
| --- | --- | --- |
| `{chip, Chip}` | none: the device's description, sent once, before any other indication | the bring-up's reads: chip id and revision, the firmware's and the CLM's version strings, `cap`'s words, whether `mfp` answered, and `wlan0`'s address ([The chip](#the-chip), "The address") |
| `started`, `{start_refused, Status}` | | `country` and `up` answered; or `country` refused, the interface left down ([The country](#the-country)) |
| `{scan_result, Ref, Bss}`, `{scan_end, Ref, ok \| aborted \| timeout}` | MLME-SCAN.confirm | escan result events carrying the kept sync id: status 8, partial, carries records, possibly none; 0, success, ends the scan `ok`; 4, abort, ends it `aborted` (`bwfmreg.h:736-751`), where OpenBSD, which ends a scan only on success, ignores an abort while scanning (`bwfm.c:2616-2633`); any other status is counted by its name and the scan goes on, since a status erXos does not know is no evidence of an end; an escan the firmware refuses ends `aborted` at once; `timeout` is the chip process's own (below) |
| `{connect_confirm, Ref, {ok, Sent} \| {failed, Status}}` | MLME-ASSOCIATE.confirm | `set_ssid` from the BSS's address with status success confirms `{ok, Sent}`, as brcmfmac takes it as link up for a host supplicant (`cfg80211.c:6270-6298`); while the connect is pending, `set_ssid` with any other status, from any address, or `link` with status `no_networks` fails it (`cfg80211.c:6317-6340`); `auth` and `assoc` failures before it are counted, each logged with the event's status and reason, the BSS's address and the join's channel, and never confirm; the latest of them names the failure's cause in place of the ending event's status: `no_answer` for the firmware's timeout, status 2, and `refused_temporarily` for status 1 with 802.11's status 30, an association rejected temporarily (`ieee802_11_defs.h:158`), in the reason, which is what the board shows there (F22; no source read says the reason carries the access point's status code); any other names none. For a protected network `Sent` is the elements the firmware put in its association request, read from `assoc_info` and `assoc_req_ies` before the confirmation, as brcmfmac reads them (`cfg80211.c:6494-6531`); an open network's join reads neither, and its `Sent` is `not_requested`, so a reader tells "not asked" from "asked, nothing sent"; a refused read fails the connect with its status, and replies that fail `erx_bwfm_rsn`'s checks fail it `malformed`, the check counted by its name |
| `{auth_request, Ref}` | the request for external authentication | the firmware's external-authentication request event, for the BSS's address |
| `{auth_frame, Ref, Frame}`, `{auth_tx, Ref, ok \| failed}` | MLME-AUTHENTICATE's frames | the received-frame event from that BSS; the transmit status of the kept packet id |
| `{eapol, Ref, Frame}` | MLME-EAPOL.indication | a data frame of ethertype `0x888e` from the BSS |
| `{set_keys_confirm, Ref, Id, ok \| refused}` | MLME-SETKEYS.confirm | the `wsec_key` replies of request `Id` |
| `{disconnected, Ref, By, Reason}` | MLME-DEAUTHENTICATE and -DISASSOCIATE.indication | for the joined BSS's address, brcmfmac's link-down set (`cfg80211.c:6300-6315`): `deauth`, `deauth_ind`, `disassoc_ind`, and `link` without the event flags' link bit, `0x01` (`fweh.h:113`); OpenBSD's `disassoc`, which stays in the mask, is not one of them and ends nothing; `By` is `ap` for the two `_ind` events, which the access point's frames raise, else `firmware` (F28) |

**The chip's description.** Once its firmware runs, and before it
offers `wlan0`, the chip process sends the station `{chip, Chip}`,
whose fields are the bring-up's reads, each a value the station never
parses: the version strings as the bytes the firmware sent, cut at
their first NUL, which reach `/svc/wifi` and the log only through each
sink's escaping function ([Untrusted input](#untrusted-input)), `cap` as
its list of words, `mfp` as a boolean. The station keeps it in its view,
where the choice reads `sae_ext` and `mfp`
([Choosing a network](#choosing-a-network)), and reports it at `/svc/wifi`
([Control and inspection](#control-and-inspection)), so the station is
the one reporter of `wifi` from the first running firmware on: before a
country is configured it reports the chip and the radio `down` with the
reason `no_country`, and no state of a join. A WiFi domain restart
sends the description again with the reloaded firmware's answers.

**One connection, and what tags an event.** The chip process keeps one
connection for the seam: the reference of the station's last `connect`
and that BSS's address. `erx_bwfm_mlme` turns an event record into an
indication with that reference only when the record concerns that
connection, by the address, sync id or packet id the table names, and
otherwise drops it, counted as `unexpected_event`. With the channel
split above, an indication the station acts on was sent by the
firmware, on the event channel, about the station's own request; the
station's rule is then the reference and its table
([Joining](#joining)). Each layer counts its own drops: `erx_bwfm_event`
a frame that does not decode, by its `event_` reason; `erx_bwfm_mlme` an
event of no request or connection it holds as `unexpected_event`, an EAPOL
frame of no connection or from another address as `unexpected_eapol`, and a
request under a reference that is not the connection's as `stale`; the
join an indication under a reference not its join's as `stale`, and an
EAPOL-Key frame that does not decode as `malformed`.

Sync ids, packet ids and install ids are fresh for each request, so
what they tag is exactly that request's. A BSS's address is not: the
firmware's events name no join, so a late event of an earlier
connection to the same BSS, a link down or an outcome, reaches the
connection that replaced it. The seam narrows what such an event can
do. Each request takes at most one confirmation and each connection at
most one `disconnected`, after which the chip process forgets the
connection; so a late event can only end the new join early, which the
memory takes as `bss` and the next choice recovers, or, for an open
network, open the port a moment before the firmware's own outcome,
which ends the join if the association fails. It can never install a
key or open a protected network's port: keys follow only from
EAPOL-Key frames under the new join's MIC, and that port only from
their confirmed installation.

**An early EAPOL frame.** The chip process never sends the station an
`eapol` of a connection before that connection's `connect_confirm`. A
protected join reads `assoc_info` and `assoc_req_ies` after `set_ssid`
and before it confirms, so the access point's message 1 can arrive in
between whatever order the firmware keeps (F12). The chip process
holds the newest EAPOL frame from the connection's BSS that arrives
before the confirmation, an older one giving way to it, and sends it
right after the confirmation. The held frame belongs to the pending
connection and ends with it, however the connection ends, so it never
follows another connection's confirmation. The join
machine is unchanged, and an open network has no EAPOL.

**Credit.** Three indications are the air's or the firmware's to
repeat: `scan_result`, `eapol` and a received `auth_frame`. The station
grants the chip process `wifi_ind_credit`, 32 of them, when the chip
process first describes itself,
and after each step that took any returns as many with `{credit, N}`;
the chip process spends one per such indication and drops one that
finds none, counted as `ind_dropped_scan_result`, `ind_dropped_eapol` or
`ind_dropped_auth_frame`; units returned past the
grant are dropped, counted as `over_credit`, so it never holds more
than `wifi_ind_credit`. Dropping the newest is
the policy for each because each has a retry of its own: an access
point sends its EAPOL-Key and SAE frames again, and a scan that lost
results lists fewer BSSs until the next. Every other indication answers
one request of the station's, at most once, so those are as many as the
requests in flight, a handful. While the station waits up to `wifi_holder_call_ms`, 2 s, for
the key holder ([Concurrency](#concurrency-and-ordering)), at most 32
repeatable indications and that handful wait in its mailbox, whatever
the firmware or the air sends.

**A scan always ends.** The chip process answers every scan with one
`scan_end`: the firmware's, or its own `timeout` `wifi_scan_ms` (10 s)
after the station asked for the scan, erXos's bound, to be tuned on the
board; an input handed over at or after that time finds the scan timed
out, so a result queued ahead of the timer cannot stretch it. At
its own timeout it first asks the firmware to abort the scan, as both
drivers stop one: with an escan whose one channel is the chanspec
`0xffff` (`bwfm.c:2265-2288`; brcmfmac `cfg80211.c:1174-1181`), and a
sync id it keeps for nothing, so the abort's echo is dropped as
`unexpected_event`; then it forgets the
scan's sync id, so a later result is dropped the same way. A scan
whose escan still waits behind the chip process's earlier requests has
nothing to abort, and its escan is withdrawn instead. A firmware
that never ends a scan costs one scan, not the radio.

The counts' keys are a closed set, so a firmware that sends arbitrary
statuses cannot grow them without bound: an
event's status is counted by its name in `bwfmreg.h:736-752`
(`escan_status_no_networks`), a number not named there as
`escan_status_other`,
and a refused escan or abort by its request alone (`escan_refused`),
since no source erXos reads names a control reply's statuses.
Every count of the chip process and of the station's scan is kept by one
module, erx_wifi_counts, which counts only a member of
`abi/inspection.txt`'s `wifi_count_reason`; that type takes the status
names as `escan_status_@bwfm_event_status`, so each name
`abi/formats/bwfm.txt` gives a status is a declared reason.

Sync ids are the escan's 16 bits (`bwfmreg.h:565`). The chip process
takes them in turn, skipping 0, which is the abort's and never a
scan's, so an id comes back only after 65,535 later scans, long after
the `wifi_scan_ms` within which a result of its scan can be taken.

Nothing above the seam names a firmware variable, command or event
number: only `erx_bwfm` and its cores name what `abi/formats/bwfm.txt`
declares, every name of which is under its prefix `bwfm`, and no other
module but the supervisor calls one of them, which build checks hold. A second chip, or a SoftMAC chip with an MLME of the host's,
replaces the chip process and nothing else. The seam is these few
requests and no table of optional driver operations: wpa_supplicant's
driver interface has 193 (`driver.h:3543`), drawn around every driver's
features, and erXos has one chip.

### Leaving as the stack stops

An access point that still holds the station's protected association
refuses or ignores a new one until it has checked the old one
([Failure memory](#failure-memory), F22). The station's `leave` ends
that association: on the Raspberry Pi 4, under `ieee80211w=1`, two
boots after `echo leave > /svc/wifi/ctl` and `reboot` had their lease
at 23.1 s, and two after a plain `reboot` failed their first join and
had it at 44.5 s and 62.0 s (`~/erxos-history/board/2026-12-07-wifi-boot/`,
history commit `2bb906d`). So **the chip process leaves the network
whenever its supervisor stops it**, sending the request `leave` sends,
and the machine's ordered end, which asks the WiFi domain to stop
([design-system.md](design-system.md#stopping-the-domains)), makes
every reboot whose leave completes within its deadline a reboot after
a leave.

The chip process traps exits, and its child specification in
`erx_wifi_sup` gives it 1 s to stop. Its `terminate/2`, for the reason
`shutdown` alone, which its supervisor gives, and while `erx_bwfm_mlme`
holds a connection, hands that core the station's own request for it,
`{disconnect, Ref, auth_leave}`, which becomes `BWFM_C_DISASSOC` with
reason 3 and the BSS's address ([The seam](#the-seam-to-the-station)),
and runs the bus core's actions itself until the request's reply or
`wifi_leave_ms` (500 ms) from `terminate/2`'s start, whichever comes
first; then it ends. A request already in flight goes first and the
deadline counts from the start. **Every wait of the leave is bounded by
that one absolute deadline**: it waits for an interrupt notice or a
timer with what remains of it, and runs each step list with
`erx_sdio:run/4`, which takes the deadline
([The `sdio` interface](#the-sdio-interface)), where the loop's
`run/3` waits on the host's command times. So neither a firmware slow
to answer, a host whose command waits on the card, nor a connection to
the storage domain that holds back the list's send can keep
`terminate/2` past 500 ms: each costs the leave, never the stop, and
once `terminate/2` has begun the supervisor's 1 s is never what ends
it. A bus list already running under `run/3` when the stop arrives
delays the start of `terminate/2` by that list's own command times. It sends nothing else: no
`down` and no key deletion, since the machine's end or the domain's
restart follows, and the next start loads the firmware afresh. Reason 3
is 802.11's "sending station is leaving" (`IEEE80211_REASON_AUTH_LEAVE`,
`sys/net80211/ieee80211.h:1969` at FreeBSD 15.1.0), the reason the
station's `leave` sends (`erx_wifi_join`'s `leave_reason/1`) and the one
the boots above show the access point accepts. FreeBSD's net80211, which
builds its own frames, sends a disassociation with reason 8 when a
station leaves from its run state (`ieee80211_sta.c:252-256`); the
firmware chooses the frame here, and the reason is the one measured.

What follows from it:

* **Every stop the supervisors carry out leaves.** The domain's stop
  stops `erx_wifi_top`, which stops `erx_wifi_sup`, which stops its
  children in the reverse of their start order, so the chip process
  leaves while the station still holds the association's keys. A
  failure of the station or of the file service ends the stack the same
  way, `one_for_all` with intensity 0 stopping every other child with
  `shutdown`, so the restarted domain finds the access point free.
* **The chip process's own end does not.** It ends itself with an
  error or `{shutdown, Why}` when its bus, its card or its firmware
  failed, and a request to them then waits on what failed; the access
  point keeps its hold, and the failure memory's 2 s first rung paces
  the next join. An exit signal from another linked process ends it
  with that reason, as it did before it trapped exits, so trapping
  changes no end but its supervisor's stop.
* **The storage domain still serves `sdio`** when the ordered end asks
  the WiFi domain to stop, since the storage domain is in the end's
  kept set. When the storage domain itself ends, the attachment ends
  first and the chip process ends with it, not by its supervisor's
  stop, so it sends nothing.

## The station

`erx_wifi_station` is one process around one pure function,
`erx_wifi_sta:step(State, Event, Ctx) -> {State, Actions}`. The process
performs the actions, owns the timers, and gives every step the time,
a fresh reference for a request it may make and 32 fresh random bytes
in `Ctx`; the function reads nothing else.
It is made of three parts, each a pure module with one job, and a thin
lifecycle around them:

| Part | Interface | Decides | Keeps |
| --- | --- | --- | --- |
| the choice, `erx_wifi_choose` | `choose(View) -> #{verdicts := [{Bss, Verdict}], pick := Candidate \| none}` | which BSS to join, and for every other BSS seen why not | nothing |
| the join machine, `erx_wifi_join` | `step(Join, Event, Ctx) -> {Join, Actions}` | one join, from the request to an open port: SAE, the handshakes, rekeys, the port, and how the join ended | the association's state |
| the failure memory, `erx_wifi_memory` | `fail/3`, `ok/2`, `held/3` | which BSS and which secret failed lately, and until when each is held | a bounded map |
| the lifecycle, in `erx_wifi_sta` | the step above | whether the radio is up, when to scan, when to ask the choice, and the `ctl` commands | the configuration, the names, the marks it has learned, the scan table, `want` |

The split is Fuchsia's, which keeps policy, the connection states and
the roam monitor apart (the survey, "Fuchsia"), without its components
and protocols: here the parts are functions of one process, so they
share no interface but their arguments.

Events are a closed set: the chip process's indications
([The seam](#the-seam-to-the-station)), the key holder's answers
([Credentials](#credentials)), the configuration read, a `ctl` command
and a deadline. Actions are a closed set too: a request to the chip
process, a request to the key holder, a report for `/svc/wifi` and a log
line.

### Choosing a network

The choice is a function of one value, the **view**: the
configuration's network blocks, the **names**, the **marks** the
station has learned, the last scan's BSS table, the memory, `want`,
what the chip can do (`sae_ext` in `cap`, and whether it answers
`mfp`) and the time. It returns a verdict for every BSS in the table
and at most one pick. The verdicts are what `/svc/wifi` shows
([Control and inspection](#control-and-inspection)), so what a front
end reads and what the station acts on are one value.

**The names** are the key holder's last answer, and one of two values,
never a third: `unavailable`, when the holder has not answered, or
`{ok, Entries}`, which SSIDs it has which secrets for and which it has
marked SAE-only ([Credentials](#credentials)). Only the second says
that an SSID has no secret. **The marks** are the SSIDs whose access
point has disabled its transition in this run of the station
([The 4-way handshake](#the-4-way-handshake)); an SSID is SAE-only when
the names or the marks say so.

**A network is known** when a block names its SSID or the names list a
secret for it. A network with a secret and no block has the default
block: every value a block may leave out
([Configuration](#configuration-credentials-and-control)). So one
`wlankey set` makes a network joinable, which is what a front end needs
to offer a network from the scan list, and one passphrase serves a
network's WPA2 and WPA3 access points alike, as one iwd profile does
(iwd facts 13 and 31). `want` narrows the known networks: `any`, every
one; `{only, SSID}`, that one; `{open, SSID}`, the open network of that
SSID alone, whatever a block or the names say of it; `none`, no network.

**Open is a statement, never an absence.** An open BSS is admitted for
exactly two reasons: a block whose `key_mgmt` is `NONE`, or `want`
`{open, SSID}`, which only `ctl`'s `ssid NAME open` sets
([Control and inspection](#control-and-inspection)). Nothing else
admits one: not an SSID that no block and no secret names, not a secret
forgotten, not the names `unavailable`. So no state of the key holder,
and no change to the entries, turns a protected network into an open
one; an impostor that advertises a saved SSID without protection is
refused `not_open` whatever the holder answers.

**Admission.** For each BSS of a wanted network, `admit/4` decides the
protection of management frames and the AKM, or refuses the BSS, from
the block, the SSID's names and marks, the BSS's RSN element and RSNXE,
and the chip. A block is open or protected, never both
([Configuration](#configuration-credentials-and-control)): an open
block, or `want` `{open, SSID}`, takes an open BSS alone and refuses a
protected one `akm_unsupported`; every other wanted network takes a
protected BSS alone and refuses an open one `not_open`. For a protected
BSS, PMF comes first:

| Block's `ieee80211w` | The BSS's RSN capabilities | The firmware answers `mfp` | PMF |
| --- | --- | --- | --- |
| 2 | MFPC set | yes | required |
| 2 | MFPC set | no | the BSS refused |
| 2 | MFPC clear | any | the BSS refused |
| 1 | MFPR set | yes | required |
| 1 | MFPR set | no | the BSS refused |
| 1 | MFPC set, MFPR clear | yes | capable |
| 1 | MFPC set, MFPR clear | no | none |
| 1 | MFPC clear | any | none |
| 0 | MFPR set | any | the BSS refused |
| 0 | MFPR clear | any | none |

The refusals by the BSS's capabilities are wpa_supplicant's, a BSS
without MFPC under a block that requires PMF and a BSS that requires it
under a block that disables it (`events.c:787-802`); a firmware that
does not answer `mfp` protects no management frame, so PMF that the
block or the BSS requires refuses the BSS there. Then the AKM: of the
AKMs the block allows, the BSS offers and the station supports, those
whose own secret the names list, a PSK for PSK and PSK-SHA256 and an
SAE secret for SAE, and, for SAE, only with `sae_ext` in `cap`,
hash-to-element in the RSNXE and PMF not `none`; and for an SSID that
is SAE-only, never PSK or PSK-SHA256. Of those the station takes SAE,
then PSK-SHA256, then PSK, the order of wpa_supplicant's selection
(`wpa_supplicant.c:2140-2169`); none left refuses the BSS, with the
refusal of the rule that removed the last AKM, but where SAE's own
secret is listed and SAE fell to `no_sae_ext`, `no_h2e` or the PMF
rule, with that rule's refusal, not `no_secret`: on an access point
that also offers PSK, a passphrase would not bring SAE, so the refusal
names what SAE lacks. With the
names `unavailable` no secret is listed, so every protected BSS is
refused `keys_unavailable`, but for the BSS of a join: its join's own
secret, the one its AKM uses, stands for its SSID's entry, so the
join stays `joined` while every other rule still decides it, and a
port already open is kept until its next rekey asks the holder
([Failure handling](#failure-handling)).

Every verdict is one of a closed set:

| Verdict | Meaning |
| --- | --- |
| `joined` | the BSS of the open port |
| `{candidate, AKM, PMF}` | admitted and not held |
| `{held, bss \| secret_failed, Until}` | admitted, and postponed by the memory until `Until` |
| `unknown` | the names are `{ok, _}`, and no block and no secret names its SSID |
| `{refused, Reason}` | `not_wanted`, `no_secret`, `keys_unavailable`, `sae_only`, `no_sae_ext`, `no_h2e`, `pmf_required`, `pmf_unavailable`, `akm_unsupported`, `cipher_unsupported` or `not_open` |

`no_secret` and `unknown` are what a front end offers a passphrase
for; wpa_supplicant asks for a missing secret through a prompt in its
control protocol (`README:719-745`) and iwd through an agent (iwd fact
11), and neither is needed when the reason is state someone reads.
`keys_unavailable` is the verdict of every protected BSS, and of every
BSS whose SSID no block names, while the names are `unavailable`: the
station cannot then tell a network it has no secret for from one whose
secret it cannot reach, so it says neither.

**The pick** is the candidate of the highest `priority`, then the
strongest signal, then the lowest address. A held BSS is never the pick.

**Failure never changes admission.** `admit/4` takes no memory, so what
is admitted, and with which AKM and PMF, is the same after any history
of failures: the memory only turns a candidate into a held one. An SAE
exchange or a handshake that fails ends the join, and the next choice
decides by the same table, so the station never tries PSK on a BSS
because SAE failed there. A block that allows SAE alone never joins
with PSK, and one that requires PMF never joins without it. A block
that allows both accepts a downgrade: an attacker in range that
advertises the SSID with PSK alone is a candidate, and although it
cannot complete the 4-way handshake without the PMK, the station's
message 2 carries a MIC under a KCK that follows from the PMK, the two
nonces and the two addresses ([The 4-way handshake](#the-4-way-handshake)),
against which the attacker tests guesses of the passphrase offline;
where the SAE password is the same passphrase, a right guess gives it
too. That exposure is the price of allowing PSK, as it is under
wpa_supplicant. Two things end it: a block of `key_mgmt=SAE` alone, and
the network's own word that its transition is over, the Transition
Disable indication, after which the SSID is marked SAE-only for good
([The 4-way handshake](#the-4-way-handshake)).

### Joining

`erx_wifi_join` takes one candidate to an open port and keeps it open
until the link ends. It holds the supplicant's state
([The supplicant](#the-supplicant)) and SAE's
([SAE](#sae-and-protected-management-frames)); its cores are pure
functions it calls.

| State | Meaning |
| --- | --- |
| `idle` | no join |
| `joining` | the connect request is issued; its confirmation, or the request for external authentication, is awaited |
| `sae` | the SAE exchange runs: committed, then confirmed |
| `keys` | associated; the 4-way handshake runs, then the keys go to the chip |
| `open` | every negotiated key is installed and confirmed, and the port is open |
| `rekey` | the port stays open under the installed keys while a 4-way handshake for a new PTK runs |

Every join has a reference the lifecycle makes, and every indication of
the chip process and every answer of the key holder carries the
reference of the join it belongs to. An event with another reference is
dropped and counted as `stale`. Then one table, `erx_wifi_join:table/0`,
says where each kind of event applies and which states may follow:

| Event | `idle` | `joining` | `sae` | `keys` | `open` | `rekey` |
| --- | --- | --- | --- | --- | --- | --- |
| `join`, the lifecycle's pick | `joining` | | | | | |
| `leave`, the lifecycle's | | `idle` | `idle` | `idle` | `idle` | `idle` |
| `connect_confirm` | | `keys`, `open`, `idle` | `keys`, `idle` | | | |
| `auth_request` | | `sae`, `idle` | | | | |
| `auth_frame`, a received SAE frame | | | `sae`, `idle` | | | |
| `auth_tx`, a sent frame's status | | | `sae` | | | |
| `key`, the key holder's answer | | | `sae`, `idle` | `keys`, `idle` | | `rekey`, `idle` |
| `eapol`, a received EAPOL-Key frame | | | | `keys`, `idle` | `open`, `rekey`, `idle` | `rekey`, `idle` |
| `set_keys_confirm` | | | | `keys`, `open`, `idle` | `open`, `idle` | `rekey`, `open`, `idle` |
| `disconnected` | | `idle` | `idle` | `idle` | `idle` | `idle` |
| `deadline` | | `idle` | `sae`, `idle` | `idle` | | `open` |

An empty cell is an event that does not apply: `step/3` drops it,
counts it as `unexpected_event` and changes nothing. A filled cell names
a handler and the only states it may leave the machine in; `step/3`
looks the cell up before it calls the handler and checks the handler's
state against it after, and a state outside the cell ends the station,
which is a bug the exhaustive test finds first
([Verification](#verification)). The dispatch and the test read the same
term, so the table is the one statement of the machine's edges, as
Fuchsia's `statemachine!` list is for its client states
(`state/mod.rs:138-150`). It is an Erlang term because Erlang alone
reads it; a second reader in another language would move it to `abi/`.

What the cells do:

* **`join`** issues `connect` for the candidate's BSS with its AKM, PMF
  and, for a protected network, the station's RSN element and, for an
  SAE join, its RSNXE with the hash-to-element bit; and keeps the RSN
  element and RSNXE the scan reported for the BSS, for the checks of
  the 4-way handshake.
* **`connect_confirm`** that succeeds opens the port at once for an
  open network and otherwise moves to `keys`, keeping `Sent`, the
  elements the association request carried, the one source of the
  elements message 2 repeats. The firmware builds that request and may
  change the element it was given (the Pi 4's sets the PTKSA replay
  counter, bits 2-3 of the RSN capabilities). What it may change is an
  allow-list of one entry: the PTKSA and GTKSA replay counters, which
  size counters the firmware keeps and change no key or cipher. One
  whose RSN element differs from the station's in any other byte, a
  cipher, an AKM, MFPC or MFPR, a PMKID, a group management cipher or
  another capability bit, or that has none, ends the join, and the
  station logs both elements. For
  an SAE join it is taken only from `sae` with the exchange accepted, and one that
  arrives in `joining` ends the join, since no key exists. One that
  fails ends the join.
* **`auth_request`** starts SAE for an SAE join and ends any other.
* **The key holder's answers** arrive where they were asked for: the
  commit and the exchange's KCK in `sae`, a PTK in `keys` or `rekey`.
  The process performs a request to the key holder by calling it and
  hands the answer to the step before any other event
  ([Concurrency](#concurrency-and-ordering)), so the machine never
  sees another event between a request and its answer. An answer of
  `unavailable` ends the join.
* **`eapol`** in `open` is a group message 1, which installs and stays
  in `open`, or a message 1, which starts a rekey and moves to `rekey`
  ([The 4-way handshake](#the-4-way-handshake)).
* **`set_keys_confirm`** confirms the install it names; when every
  negotiated key is then confirmed in its slot it opens the port from
  `keys` and ends a rekey from `rekey`; one that is refused ends the
  join.
* **`disconnected`**, the firmware's link down or the access point's
  deauthentication or disassociation, ends the join in every state.
* **`deadline`** ends the join in `joining` and `keys`; in `sae` it is
  the exchange's own, which sends a frame again or ends, and once the
  exchange is accepted it is the connect's, which ends the join; one that comes
  before its time is dropped, counted as `early_deadline`, and takes no
  edge, as a handler takes none for any event it refuses. In `rekey` it
  drops the pending PTK and returns to
  `open` under the keys still installed: a message 1 has no MIC, so a
  forged one may start a rekey, and must not end the association. A
  genuine rekey that stalls is the access point's to end, which it does
  by deauthenticating.

**The port.** It opens when every negotiated key is installed and
confirmed ([The 4-way handshake](#the-4-way-handshake)), or at
confirmation for an open network; it is open in `open` and `rekey`, and
closes when the join ends, whatever ended it. The chip process reports
it to the medium's client as the link
([The `ether` interface](#the-ether-interface-and-wlan0)).

**What the states exclude.** A scan runs only in `idle` and `open`
([Scanning and the lifecycle](#scanning-and-the-lifecycle)), so no scan
takes the radio while any handshake runs, the first or a rekey; and
every state in which a handshake waits on the access point, `joining`,
`sae`, `keys` and `rekey`, has a deadline cell, so no wait is without
an end.

**Deadlines.** The connect's answer within 10 s; SAE's exchange within
5 s, each frame sent again after 1 s at most twice; the 4-way
handshake's first message within 10 s of association and each later one
within 5 s, for a rekey as for the first. These are erXos's values, to
be tuned on the board; nothing depends on their exact size.

**How a join ends.** A join that ends closes the port, issues
`disconnect` unless the chip reported the disconnection, deletes every
installed key, empties the key slots, the pending PTK and the
watermark, and returns to `idle` with one action for the lifecycle,
`{ended, Class, Reason}`. The class is all the memory reads:

| Class | When |
| --- | --- |
| `secret` | the station sent a value against which a guess of the secret can be tested offline, and the join ended before the peer proved that it knows the secret: for PSK and PSK-SHA256, message 2 was sent and no message 3 verified, wpa_supplicant's test for a likely wrong key (`events.c:5092-5114`); for SAE, the station's confirm was sent and no peer confirm verified, whether the peer's confirm failed, the peer answered with a failure status, the exchange's deadline passed or the link ended. Also an SAE commit the peer answers with status 123, an unknown password identifier (`ieee802_11_defs.h:231`) |
| `no_answer` | a connect that failed `no_answer` ([The seam](#the-seam-to-the-station)): an access point that did not answer the authentication or association, as one that still holds a protected association with the station from before the station restarted may, until its SA Query of the old association times out, and as the Pi 4's firmware reports for some joins |
| `transient` | a connect that failed `refused_temporarily`: an access point that refused the association for now, as one that still holds a protected association with the station does: it answers status 30 until its SA Query of the old association times out, and wpa_supplicant waits out the comeback time it gives rather than count a failure (`sme.c:4918-4931`) |
| `bss` | every other end before the port opened, and a port that closed within `wifi_short_link` (10 s) of opening, as an access point that steers a station to another band does |
| `none` | `leave`; an end the key holder's `unavailable` caused; a port that closed later than `wifi_short_link` |

So the `secret` class counts exactly the exchanges that gave someone a
test of the secret, whoever ended them: an impostor that answers the
station's SAE commit, receives its confirm and then stays silent has
tested one guess, and that exchange counts against the SSID as one a
wrong password ends does. What the class records is a suspicion, not a
proof: a lost frame ends an exchange the same way, and the verdict says
`secret_failed`, never "wrong password". How a wrong PSK shows on this
firmware, a deadline or a deauthentication, is F11 of
[Facts](#facts-this-design-does-not-have); both are the `secret` class.

### Failure memory

`erx_wifi_memory` is one bounded map from a key to a count and a time:

| Key | Counted by | Held | Forgotten |
| --- | --- | --- | --- |
| `{bss, BSSID}` | a join of that BSS ended `bss`, `no_answer`, `transient` or `secret` | from the first: 10 s, doubling with each consecutive failure to 300 s; the record's run, its first three failures while each ended `no_answer`, 2 s each and no rung, so the ladder starts from 10 s after it; a first failure that ended `transient` 2 s | when the BSS's port has stayed open `wifi_short_link`; an hour after its hold ended; at `reconfigure` and `ssid` |
| `{secret, SSID}` | a join of that SSID ended `secret` | from the third consecutive one: 300 s, doubling to an hour | when a port of the SSID has stayed open `wifi_short_link`; at `names`, `reconfigure` and `ssid` |

A held BSS, and every BSS of an SSID whose secret is held, is not a
candidate until the hold ends; the verdict says which and until when.
Holds are compared with the time at each choice, so the memory has no
timer of its own, as iwd's blocklist has none (iwd fact 20). It holds at
most 32 BSS records, dropping, of the others, the one whose hold ends first, and one
record per SSID with a secret. A restart of the domain empties it.

What the memory is for:

* **An access point that fails does not block the others.** Every
  station surveyed remembers failures per BSS (the survey, idea 2).
  After a failed join the lifecycle scans at once, the failed BSS is
  held, and another BSS of the SSID, or the next network, is the pick.
* **A failing secret is not tried without end.** With a passphrase
  that has changed, every join fails the same way; and every exchange
  of the `secret` class gave whoever answered it one test of a guess
  of the password, an impostor that went silent included
  ([Joining](#joining)). After three such ends the SSID's secret is
  held, the verdict of its BSSs is `{held, secret_failed, Until}`,
  which a front end shows as "authentication failed: the password may
  be wrong", and attempts fall to one an hour. A new secret ends the
  hold at once: `wlankey` writes `names` once the holder has it
  ([Credentials](#credentials)).
* **The hold ends without an administrator.** Android disables a
  network after a wrong password until the user acts (the survey,
  "Android"). An impostor within range can make any join fail, so a
  hold that only a person could end would turn a few minutes of radio
  interference into an outage of an unattended board; a hold with a
  ceiling ends an hour after the interference does
  ([Decisions](#decisions), 2).
* **The memory paces retries.** A network whose only access point
  fails is tried again when its hold ends, at 10 s and then less often,
  so no other backoff follows a failed join.
* **An access point that asks for a moment gets one.** A station that
  restarted without leaving, after a power loss, a failure of the chip
  process or a reboot whose leave missed its deadline ([Leaving as the
  stack stops](#leaving-as-the-stack-stops)), finds an access point that still holds its protected
  association: under PMF it refuses the new association for now,
  802.11's status 30, or does not answer, until its SA Query of the old
  association times out. A refusal, a `transient` end, is held 2 s
  rather than 10 s when it is the record's first failure, and takes
  the ladder's first rung. The station does not read the comeback time
  the refusal carries: whether the firmware hands it over, in the
  association response's elements (event 88), is unverified (F22).
  Silence, a `no_answer` end, is held 2 s up to three times while the
  record has failed in no other way, the record's run, and the run
  takes no rung: an access point that does not answer once in a few
  attempts, as the Pi 4's firmware reports, is tried again at once;
  2 s and three are erXos's values, to tune on the board. Every other failure
  of the BSS takes the ladder's rung for its count less the run, so
  the fourth silence holds it 10 s and an access point that keeps
  refusing or keeping silent is paced as any other. A failure of
  another class ends the run for the record's life, so what an
  impostor sends buys at most three early attempts for each BSS
  record, which a record's forgetting or eviction ("at most 32") gives
  back. None of them widens the guesses: a join that sent a value
  testing one ends `secret` whatever ended it, and the
  `{secret, SSID}` record, which no other class touches, bounds them.

The security level is no input of the memory and the memory none of
`admit/4`, so no failure, forged or real, moves a join to a weaker AKM.
OpenBSD's single score, which adds a bonus for an access point that
never failed to bonuses for RSN and privacy
(`ieee80211_node.c:448-551`), is the coupling this keeps apart.

### Scanning and the lifecycle

The lifecycle's own state is small: the radio, `down` or `up`, and
while it is down its reason; the scan in flight, if any, with the `ctl`
writes waiting for it; `want`; the names; the marks; and the credit it
owes the chip process.

* **The radio is down** until the chip process has been handed a
  country and reports the firmware's interface up
  ([The country](#the-country)): with the reason `no_country` before a
  country is set, `starting` from `{start, Country}` to its answer, and
  `country_refused` after `{start_refused, Status}`. While it is down
  the station takes the configuration and the `ctl` commands that need
  no radio, and sends no scan or connect.
* **A scan runs only while the join machine is `idle` or `open`.** One
  scan is in flight at a time, and a `scan` command that finds one
  waits for it with the others. During a join the command fails with
  `ebusy`: the radio is the join's, the reduced form of iwd's queue of
  radio work in which a connect goes before every scan (iwd fact 6).
  Whether the firmware scans while associated is F13 of
  [Facts](#facts-this-design-does-not-have).
* **The station scans when a choice is due:** when the radio comes up;
  when a join ends; after `names`, `ssid` and `reconfigure`; when the
  earliest hold of an admitted BSS ends; and otherwise, while `idle`
  with `want` not `none`, every `wifi_scan_min` (1 s) doubling to
  `wifi_scan_max` (60 s) for as long as no scan yields a pick.
* **A scan probes only for what was asked for.** A probe request
  carries an SSID on the air, so it names only a network the station
  was told to look for. A scan's first pass probes for the SSIDs of the
  blocks with `scan_ssid=1`, and is passive when there are none. When
  an `ssid` command names a network whose block is the command's own
  (`ssid NAME open` always, `ssid NAME` when no block of the file names
  `NAME`), and the first pass neither probed for it nor found a BSS
  that names it, a second pass probes for that SSID alone: a hidden
  network, whose beacon carries an empty SSID, answers it. So the
  station never probes for a network a passive pass sees, sends the
  name the user typed only when it must, and a block of the file probes
  as its `scan_ssid` says. The second pass merges into what the first
  found, its writers wait for it, and the scan ends at its end; a scan
  has at most two passes, so the backoff paces the probes with the
  scans, and none starts once a join has the radio. A BSS that names
  the network, refused or not, is the network found: while one access
  point of a network beacons its name, its hidden ones are not probed
  for.
* **The names are read before every choice**, by the holder's `names`,
  so an entry the administrator gave or forgot takes effect at the next
  choice whether or not `names` was written to `ctl`; the command only
  makes it take effect at once.
* **A scan that ends**, by the firmware's end, an abort or the chip
  process's `timeout`, replaces the BSS table with what it found, once.
  The firmware reports a BSS once for each beacon or probe response it
  hears, and every report spends a unit of credit; the station merges
  them as they come, keeping for each BSSID the whole record of its
  strongest report, an equal signal keeping the record it has, with the
  SSID another report named where the kept record's is a hidden
  network's, empty or all zero bytes, as FreeBSD's net80211 lets a
  report fill an empty SSID (`ieee80211_scan_sta.c:275-277`), and never
  more than `wifi_bss_max` (64) BSSIDs: a new BSSID, with 64 kept, takes
  the place of the weakest when it is stronger and is dropped otherwise,
  and `bss_dropped` counts each BSSID evicted or dropped. So the air
  cannot grow the scan's working set past 64 records, whatever it sends
  in `wifi_scan_ms`, and at the end the table holds the strongest 64.
  With the
  machine `idle` the lifecycle then asks the choice and joins its pick
  with a fresh reference; with the machine `open` it replaces the
  verdicts and changes nothing else.
* **A join's end** goes to the memory by its class, and a port that has
  stayed open `wifi_short_link` clears the records of its BSS and SSID.
* **`want`** is `any` at the start and after `reconfigure` and `ssid -`;
  `ssid NAME` makes it `{only, NAME}` and `ssid NAME open` makes it
  `{open, NAME}`; `leave` makes it `none`, which keeps the station out
  of every network until one of the others, as iwd's disconnect turns
  its automatic joining off (iwd fact 27).
* **A join the view no longer admits is left.** After every change of
  the view, of `want`, the configuration, the names or the marks, the
  lifecycle asks `admit/4` again for the joined BSS, and leaves it when
  the answer is no longer the join's AKM and PMF: a forgotten secret, a
  narrowed `want`, a block that no longer allows the AKM, or a mark that
  forbids PSK.
* **A Transition Disable indication** the join reports, as
  `{transition_disable, SSID}`, enters the marks at once and is sent to
  the holder as `mark` ([Credentials](#credentials)).

**A board that does not move needs no roaming.** When the access point
in use fades or fails, the link ends, the station scans, and the choice
takes the best BSS in range, another access point of the same network
first if the memory holds the old one. That costs a scan and a join,
seconds, which a kiosk or a desk tolerates. While a port is open the
station looks for nothing better, and the firmware's own roaming is off
(`roam_off`, [The chip](#the-chip)), so one part alone ever chooses a
BSS; FreeBSD's `roaming` switch between two choosers, which the
supplicant must set and restore (`driver_bsd.c:1409-1412, 1757`), has no
counterpart.

**Where roaming goes.** A later design adds a fourth pure part, a roam
function of the link's signal and the scan table that emits one event,
`{roam, Candidate}`, and one state of the join machine that executes
it, as Fuchsia's roam monitor stands apart from its `Roaming` state
(`stationary_monitor.rs`; `state/mod.rs:119, 146`). It decides first
whether the link is sufficient, so that scans, which interrupt traffic
on one radio, stay rare (the survey, idea 9), and it can take iwd's
practice whole: neighbour reports fetched at association, a signal
threshold with hysteresis, the access point's transition requests as
hints, and fast transition (iwd facts 21 to 24). Nothing here changes
for it but one row and one column of the table.

## The supplicant

The supplicant is a part of the join machine: its cores are pure
functions the machine's step calls, and its state is the join's.

**Keys from secrets.** A network's long-term keys are made and kept by
the key holder ([Credentials](#credentials)), never by the supplicant.
For PSK the PMK is PBKDF2-HMAC-SHA1 of the passphrase, salted with the
SSID, 4,096 iterations, 32 bytes, or the 64 hexadecimal digits of a raw
PSK; for SAE, PT ([SAE](#sae-and-protected-management-frames)). The
PMK, and the two hashed values PT is made of, are computed once, in the
administrator's session by `wlankey`, when the network's secret is
given ([Credentials](#credentials)); the holder makes PT and keeps
both, and the passphrase reaches no other domain and is kept nowhere.
For SAE the PMK comes from the exchange and
stays with the holder too. The supplicant asks the holder for each PTK,
naming the SSID, the AKM, the two addresses and the two nonces, as
9front's supplicant asks factotum (`wpa.c:474-520`), and holds the
answer: the PTK's KCK, KEK and TK.

**One table per AKM.** Everything that differs between the supported
AKMs is a row of one table in `abi/formats/ieee80211.txt`, generated into
Erlang:

| AKM | Suite | PTK derivation | EAPOL-Key MIC | Key descriptor version | Source |
| --- | --- | --- | --- | --- | --- |
| 2 | PSK | PRF-SHA1 | HMAC-SHA1, first 16 bytes | 2 | OpenBSD `ieee80211_crypto.c:326-450, 474-526` |
| 6 | PSK-SHA256 | KDF-SHA256 | AES-128-CMAC | 3 | the same; `wpa_common.c:375-409, 507-660` |
| 8 | SAE | KDF-SHA256 | AES-128-CMAC | 0 | `wpa_common.c:405-409` |

Pairwise and group ciphers are CCMP-128 alone; a network that offers only
TKIP is not a candidate. The group management cipher for PMF is
BIP-CMAC-128. The KCK, KEK and TK are 16 bytes each for every row.

`erx_wpa_key` decodes an EAPOL-Key frame and its key data's elements,
and builds the station's messages; `erx_wpa_kdf` computes and checks
the MIC, comparing with `crypto:hash_equals/2`, and unwraps the key
data with AES key wrap under the KEK, written over single AES-128-ECB
blocks of `crypto:crypto_one_time/4`, refusing data whose integrity
value does not unwrap. Its PMK and PTK derivations are the key
holder's arithmetic ([Credentials](#credentials)), which the join
machine never calls. The station follows OpenBSD's supplicant side
(`ieee80211_pae_input.c:188-280, 362-690, 815-980`).

### The key slots

For each association the join machine keeps three things, all emptied
when the association ends:

* **the replay watermark**, the replay counter of the last EAPOL-Key
  frame it accepted under a valid MIC, or none. Every handshake message
  must carry a counter above it (`:210-211, 384-385, 835-838`), and only
  an accepted message 3 and an accepted group message 1 raise it
  (`:526-527, 967`). Message 1 carries no MIC, so it never raises it: a
  forged message 1 with a large counter cannot shut out the access
  point's own later frames;
* **the pending PTK**, the ANonce, the SNonce and the PTK the key holder
  derived from them at the last accepted message 1 (`:255-265`), under
  which message 3's MIC is checked; a new message 1 replaces it;
* **the key slots**, for each slot the key the chip was last asked to
  hold, the id of the install that asked for it, and whether that
  install is confirmed, or none: the pairwise slot, the GTK slots of
  key ids 0 to 3, which the Key ID field's two bits name
  (`rsn_supp/wpa.c:1692`), and the IGTK slots of key ids 4 and 5. The
  pairwise slot and GTK slot 0 are two slots, as the chip holds two
  keys for them ([The seam](#the-seam-to-the-station)).

**A key is installed once.** An accepted message yields the keys it
carries, and the machine's `set_keys` request holds exactly those of
them that differ from their slot's key, confirmed or not; a key equal
to its slot's yields nothing. Each request carries an install id, a
count kept by the join, and each slot it fills records that id as
unconfirmed. A `set_keys_confirm` names its install id and confirms
only the slots that still record it: a slot that a later install has
filled again waits for that install's confirmation, so a delayed
confirmation of an earlier install never confirms a later key. Each install carries the key's receive
counter, the GTK's from the frame's Key RSC and the IGTK's packet number
from its KDE, as OpenBSD carries them (`:605, 642`), written into
`wsec_key`'s receive IV with its initialized flag, as brcmfmac writes a
key's sequence (`cfg80211.c:2919-2934`); the pairwise key starts from
zero. So:

* a retransmitted message 3, which the access point sends with a higher
  counter (`ap/wpa_auth.c:2215`) and the pending PTK's nonces, yields
  the PTK already in the pairwise slot and installs nothing, whether or
  not the chip has answered the first request;
* a retransmitted group message yields the GTK and IGTK already in
  their slots and installs nothing;
* a replayed message, one an attacker recorded and sends again, carries
  a counter no higher than the watermark, which the accepted original
  raised, and is refused before any key is read (WF8); so a key that a
  newer one has replaced in its slot, which only a replay could bring
  back, is never installed again;
* a rekey still installs: a new message 1 draws a new SNonce, so the PTK
  it leads to differs from the slot's, and a new GTK differs from its
  slot's.

The slot rule covers the key a slot holds now, and the watermark every
key a slot held before it, so no key's transmit packet number or
receive counter in the chip is reset by a message an attacker without
the keys can send, which is what a key reinstallation attack needs.

OpenBSD keeps the same property with two guards, a flag that a new PTK is
expected for the pairwise key (`:538-579`) and a comparison with the
installed key for each group key (`ieee80211_must_update_group_key`,
`:345-356`, used at `:598, 637, 895, 929`), and iwd with a rule against
reinstalling an identical group key (iwd fact 41); here one rule covers
every slot, and the slots mirror the chip because nothing else changes
the chip's keys: when the association ends the machine issues
`delete_keys` before emptying the slots, and a restart of the WiFi
domain reloads the firmware, which starts with none.

### The 4-way handshake

* **Message 1** is taken in `keys`, `open` and `rekey`, since an access
  point may rekey with a new message 1 (`:201-208`), with a counter
  above the watermark; in `open` it starts a rekey and moves the
  machine to `rekey`. The machine takes its SNonce from the step's
  random bytes and asks the key holder for the PTK. The answer sets the
  pending PTK, and the machine answers message 2 with the RSN element
  and the RSNXE of `Sent`, as the association request carried them
  (`rsn_supp/wpa.c:1107-1110`): the access point compares both with the
  association request's and deauthenticates on a difference
  (`ap/wpa_auth.c:4085-4099`). The station asks for an RSNXE, the
  hash-to-element bit, in an SAE join's `connect` and none for PSK; but
  brcmfmac hands the firmware only the RSN element through `wpaie` and
  vendor-specific elements through the association request's list
  (`cfg80211.c:2491-2495, 4908`), so whether the firmware sends the
  RSNXE is its own (F14 of [Facts](#facts-this-design-does-not-have)),
  and message 2 repeats what was sent, never what was asked. The
  watermark does not move.
* **Message 3** is taken in `keys` and `rekey` only with a pending PTK;
  a counter above the watermark; the pending ANonce (`:395-398`); a
  valid MIC under the pending PTK's KCK (`:403-409`); encrypted key data
  that unwraps under its KEK; an RSN element equal byte for byte to the
  one the scan reported for the BSS, else the station deauthenticates
  with "RSN element different" (`:494-502`), and an RSNXE equal to the
  scan's too; the Install bit (`:487-492`); a GTK KDE of the group
  cipher's length (`:586-593`); and, when PMF is negotiated, an IGTK
  KDE of 28 bytes and key id 4 or 5 (`:624-635`), since a port opened
  without it would leave the protection of broadcast management frames
  off on a network that requires it. The machine then raises the
  watermark to the message's counter, sends message 4, and asks for
  what differs from the slots: pairwise, GTK, IGTK, in OpenBSD's order
  (`:535, 569-657`). A retransmitted message 3, in `keys`, `rekey` or
  `open` once the install is confirmed, is answered with message 4
  again and installs nothing.
* **The port opens**, and a rekey ends, once every negotiated key, the
  PTK, the GTK and, under PMF, the IGTK, is in its slot and confirmed by
  the chip; a refused install deauthenticates, as OpenBSD's does
  (`:569-578, 609-618, 646-657`).
* **Transition Disable.** Message 3's key data may carry the Wi-Fi
  Alliance's Transition Disable KDE, one byte of bits
  (`wpa_common.h:155, 468-471`; `wpa_common.c:3919-3921`), which an
  access point sends once its network has stopped serving WPA2
  (`ap/wpa_auth.c:3660-3663`). When the join's AKM is SAE and bit 0 is
  set, the machine, having accepted the message, reports
  `{transition_disable, SSID}` to the lifecycle, which applies it to
  admission at once and sends it to the holder
  ([The SAE-only mark](#the-sae-only-mark)). wpa_supplicant removes
  WPA2 from the profile on the same condition (`wpas_glue.c:1342-1349`),
  and iwd keeps the indication in the network's profile (iwd fact 33).
  The indication is authenticated by the message's MIC under a PMK that
  only SAE produced, and it can only narrow what the choice admits. The
  other bits concern modes erXos does not have and are ignored.

### The group key handshake

Group message 1 has a rule of its own, OpenBSD's (`:829-890`), and none
of message 3's checks that belong to the 4-way handshake: it is taken
only in `open` and `rekey`, where the pairwise key is installed; with a
counter above the watermark; with a valid MIC under the installed PTK's
KCK; with the Encrypted bit set and key data that unwraps under the
installed KEK; and with a GTK KDE of the group cipher's length, and,
under PMF, an IGTK KDE of 28 bytes and key id 4 or 5 when one is
present (`:895-950`). It carries no ANonce and the access point sends no
RSN element in it, so the station compares neither. The machine raises
the watermark to its counter (`:967`), asks for what differs from the
slots, and answers group message 2; the port stays open, and the
machine stays in its state.

### What a failed check costs

A frame that fails a check is dropped and counted by its check, and
changes nothing. An accepted message 1, which no MIC protects, changes
only the pending PTK: a forged one can spoil the handshake in progress,
which the access point's retransmission of message 1 or the deadline
recovers, and can install nothing; in `open` it starts a rekey that its
deadline ends, back in `open` under the same keys. A deauthentication
follows only the checks the source deauthenticates on: a different RSN
element, an unusable cipher, a key of the wrong length or a refused
install.

## SAE and protected management frames

**The form.** SAE runs on the host through the firmware's external
authentication, the form of brcmfmac's Cypress-class chips
([Context](#what-a-fullmac-chip-leaves-to-the-host)), and only when the
firmware's `cap` names `sae_ext`. W1 probes the pinned firmware for it,
and W5 then probes the exchange itself and PMF on the board, since
brcmfmac files the 43455 under Broadcom's class and gives no evidence
either way (F8). Without `sae_ext` a BSS that only SAE could join is
refused with the reason `no_sae_ext` at `/svc/wifi`, and WPA3 is reported
unsupported. The remedy then is another Cypress firmware build for the
43455 that offers `sae_ext`, under a license the image may carry; the
firmware's own SAE from a password (`wcc/core.c:16-20`) is not used,
since it hands the password to the firmware and hides the exchange from
the host's checks.

**The exchange.** For a candidate whose AKM is SAE the machine issues
`connect` with SAE, which the chip process turns into `wpa_auth` set to
SAE, `auth` 3, `wsec` AES and `mfp` set (below) (brcmfmac
`cfg80211.c:2027-2032, 2066-2068, 2289-2295`). The firmware raises the
external-authentication request with the peer's address and SSID
(`cyw/core.c:239-272`). The machine sends its commit and then its
confirm as authentication frames, which travel through the `mgmt_frame`
variable, each with a packet id whose transmit-status event the chip
process awaits (`cyw/core.c:101-196, 326-352`): event 189 with status
success is an acknowledged frame, and any other status, or event 190,
the off-channel dwell's end, a failed one, as brcmfmac takes them
(`cyw/core.c:341-348`). The machine takes the peer's frames
from the received-frame event (`cyw/core.c:274-325`), whose data is a
receive header and the whole 802.11 frame, of which only the body
reaches the station, and reports the
outcome, which the chip process writes to `auth_status`, success 4 or
failure 3 (`cyw/fwil_types.h:39-59`). The layouts of the four events'
data and of both variables are rows of `abi/formats/bwfm.txt`; an
event whose data is shorter than its structure, or a request whose
SSID length is past 32, is dropped and counted by `erx_bwfm_event`.
brcmfmac instead cuts such a length to 32 (`cyw/core.c:261`); erXos
drops it, since a request that names a malformed SSID names no join the
station asked for. The external-authentication request is indicated
once per connection, as every indication that is not repeatable
answers one request at most once ([Credit](#the-seam-to-the-station)),
and the verdict is never withdrawn with its connection: like brcmfmac
and wpa_supplicant, the station's failed verdict reaches the firmware
before its disassociation. The firmware then associates and
the 4-way handshake runs with AKM 8's row and the exchange's PMK, which
the key holder kept.

**Who computes what.** The exchange has a public half and a secret
half, and the line between them is the line between the WiFi domain and
the key holder; PT, which comes before both, begins where the password
is typed:

| Step | In the join machine, by `erx_sae` | In the key holder |
| --- | --- | --- |
| PT, from the SSID, the password and an optional identifier | | once, when the secret is given: `wlankey` makes two hashed values by HKDF over HMAC-SHA256 in the administrator's session ([Credentials](#credentials)), and the holder's `set` makes PT of them with `sae_pt/3`, which reduces each modulo the prime, maps it by the simplified SWU map and adds the two points (`sae_derive_pt_ecc`, `sae.c:874-1052`; `sswu`, `:635-832`), and keeps it with the entry |
| the commit | asks with the SSID and both addresses; builds the frame from the scalar and element, with status 126, hash-to-element (`ieee802_11_defs.h:233`), and the password identifier when the name has one | the value from both addresses; `rand` and `mask`, 32 random bytes each; `sae_commit/5`, which returns PWE, that value times PT (`sae_derive_pwe_from_pt_ecc`, `:1158`), the scalar `(rand + mask) mod r` and the element, the negation of `mask x PWE` (`:1298-1384`); keeps `rand`, PWE and its own scalar as the SSID's exchange, and answers the scalar and element |
| the peer's commit | parsed and checked (`sae_parse_commit`, `:2203-2313`): group 19, a scalar from 2 to `r - 1`, an element of two coordinates below the prime, and neither equal to the station's own; a Rejected Groups element (`ieee802_11_defs.h:531`; `sae_parse_rejected_groups`, `:2141-2172`) of an even length of at most 254 bytes, which ends the exchange, class `bss`, when it names group 19, the station's only group, as wpa_supplicant ends one whose list names a group it has enabled (`sme.c:2674-2706, 2970-2974`); an anti-clogging token request (status 76) sends the commit again with the token (`ieee802_11_defs.h:199`; `:1846`) | |
| the keys | asks with the peer's scalar and element and the peer's Rejected Groups list, empty when its commit carried none; takes the KCK | `sae_key/5`: K's x-coordinate, `rand x (peer scalar x PWE + peer element)`, or `infinity`; KCK and PMK by the KDF over HMAC-SHA256 (`sae_derive_keys`, `:1539-1680`), its keyseed salted, under hash-to-element, with the two parties' Rejected Groups lists in the order of their addresses, or with zeros when both are empty (`:1579-1610`); the station's own list is always empty, since it offers group 19 alone and moves to no other, so the salt is the peer's list or zeros; answers the KCK, keeps the PMK in place of the exchange's values, and answers `bad_element` for a point off the curve or a K at infinity, changing nothing |
| the confirms | built and checked with HMAC-SHA256 under the KCK, compared with `crypto:hash_equals/2` (`sae_cn_confirm`, `:2314-2375`; `sae_check_confirm`, `:2439` onward) | |
| each PTK | asks, with AKM 8 | from the PMK it kept |

`erx_sae`, a pure core, follows wpa_supplicant 2.12's `sae.c` for group
19 (P-256) and hash-to-element alone. No value from which the password
could be tested leaves the holder but the commit, which the protocol
sends on the air, and the KCK, which authenticates one exchange. Every
operation on a secret value, the password's hashed values in `wlankey`,
PT, PWE, `rand`, `mask` and K in the holder, is either HMAC or one of
the three functions of
[OTP's `crypto`: SAE's arithmetic](#otps-crypto-saes-arithmetic); no
secret ever becomes an Erlang integer.

`sae_commit/5` answers `retry` when `rand` or `mask` is outside 2 to
`r - 1` or the scalar is below 2, and the holder draws both again, as
`dragonfly_generate_scalar` draws until `1 < rand, mask < r` and the
scalar exceeds 1 (`dragonfly.c:185-218`, called from
`sae_derive_commit`, `sae.c:1344-1362`); like it, the holder gives up
at the hundredth draw, which only a broken generator reaches, and
answers `unavailable`. Whether the peer's element lies on the curve is
decided once, by `sae_key/5`'s curve check; `erx_sae`
takes the holder's `bad_element` as the same drop as a failed parse,
counted as `bad_element`, and the exchange goes on to the peer's
genuine commit.

Its states are wpa_supplicant's: nothing, committed, confirmed, accepted
(`sae.h:113-115`), with two while the holder works: committing while it
makes the commit, and keying while it makes the KCK of the peer's
commit. A commit the checks pass moves committed to keying; the KCK
moves keying to confirmed, with the confirm sent; and `bad_element`
returns keying to committed, as it was before that commit. While
keying, any other commit is dropped, counted as `sae_unexpected`, so
the station confirms only over the commit whose KCK it asked for, whatever order the events arrive in; a
refusal still ends the exchange, and nothing is sent again, since the
peer's commit answered the station's. The three functions are constant-time
([OTP's `crypto`](#otps-crypto-saes-arithmetic)). A network that offers SAE without
hash-to-element in its RSNXE (bit 5, `ieee802_11_defs.h:632`) is not an
SAE candidate: hunting-and-pecking derives its element per exchange, in
answer to the peer, and is out of scope.

**Protected management frames.** The `connect` request carries the PMF
of [Choosing a network](#choosing-a-network)'s table, which refuses a
BSS where PMF that either side requires cannot be had, and the chip
process sets `mfp` from it, as brcmfmac sets it from the same two inputs
(`cfg80211.c:2270-2295`); whether the firmware answers the `mfp`
variable at all (`feature.c:332`) is one of the table's inputs. An SAE
join always negotiates PMF. The IGTK from the handshake is installed
with `wsec_key` under its key id, with the firmware's AES-CCM algorithm
code, which brcmfmac also gives an AES-CMAC key
(`cfg80211.c:2958-2961`), and its packet number as the receive IV; the
firmware protects and checks management frames with the installed keys.

## Configuration, credentials and control

**`wpa_supplicant.conf`.** The station reads `/etc/wpa_supplicant.conf`,
FreeBSD's file at FreeBSD's path in the WiFi domain's own namespace,
which is the `wifi_etc` tree ([The WiFi domain](#the-wifi-domain)), at
its start and at `reconfigure`; an administrator edits it as
`/etc/wifi/wpa_supplicant.conf`. `erx_wpa_conf` parses a subset of
wpa_supplicant's format:

* global `country=CC`; `ctrl_interface`, `ctrl_interface_group` and
  `update_config`, which configure wpa_supplicant's own control socket
  and are taken and ignored;
* `network={ ... }` blocks with `ssid` (a quoted string of printable
  ASCII other than `"` and `\`, or hexadecimal, 1 to 32 bytes; no escape
  is read, so no file means one SSID here and another to wpa_supplicant),
  `scan_ssid`, `key_mgmt` (`NONE`, `WPA-PSK`,
  `WPA-PSK-SHA256` and `SAE`, a space-separated list), `ieee80211w` (0,
  1 or 2) and `priority`; a block whose `key_mgmt` allows `SAE` with
  `ieee80211w=0` is refused, since SAE never joins without PMF, and so
  is one whose `key_mgmt` names `NONE` beside another AKM, since a
  block is open or protected and an open AKM beside a protected one
  would let an impostor without protection be admitted
  ([Choosing a network](#choosing-a-network)), and one that names
  `NONE` with `ieee80211w` 1 or 2, protection no open network gives.

**The default block.** A key a block leaves out has the default block's
value: `key_mgmt=WPA-PSK WPA-PSK-SHA256 SAE`, `ieee80211w=1`,
`priority=0` and `scan_ssid=0`, except that an open block's
`ieee80211w` is 0, as `want` `{open, SSID}`'s block has. A network
known only by its secret has
that block. wpa_supplicant's own defaults are `WPA-PSK WPA-EAP` and no
PMF (`wpa_supplicant.conf:1107, 1109-1110`); under those a network
given a passphrase and nothing else could never join a WPA3 access
point, so erXos's defaults admit the strongest AKM the secret serves
and protect management frames wherever the access point can. A block
that states `key_mgmt` or `ieee80211w` means what it means to
wpa_supplicant ([Decisions](#decisions), 3).

The file holds no secret. `psk`, `sae_password` and `sae_password_id`
are refused with the reason `{config, Line, secret_in_file}`, and the log
line says that a network's secret is given with `wlankey`
([Credentials](#credentials)). Any other key, a value outside its range
or a malformed line refuses the whole file with its line number and key
(`syntax` for a line without one, `too_large` past the limit below),
at `/svc/wifi` and in the log, and the station keeps the configuration it
had, none at its start: a key the station does not understand may
narrow what a block allows, so reading past it would read the file
wrongly. The file is at most 64 KiB, of which the station reads at
most one byte more, and holds at most `wifi_networks_max` (16)
blocks: the next block's `network={` line is refused as
`too_many_networks`, so neither the choice nor `/svc/wifi` holds more. A
block's checks that join two keys, such as `key_mgmt` with
`ieee80211w`, refuse at its `}`, and a comment is a whole line: a
comment after a value, which wpa_supplicant.conf(5) allows, is part of
the value and refuses it. The file states policy, which
network is preferred and what each may use; which networks have a
secret is the key holder's fact, so no network's existence is written
in two places that could disagree: a block without a secret is an open
network or the verdict `no_secret`, and a secret without a block has
the default block.

### Credentials

**The key holder** owns one entry for each network that has been given
a secret: the SSID; the PMK, when the secret is a passphrase or a raw
PSK; PT with its password identifier, at most 64 bytes, when it is a
passphrase or an SAE password; and the SAE-only mark, `none`, `kept` or
`pending`. It holds at most `wifi_networks_max` (16) entries. The PMK
and PT are derived values, so the passphrase is kept nowhere; each is
still the password's equivalent for its SSID, which is why neither ever
leaves the holder.

**Two facets.** The holder serves two interfaces, declared in
`abi/services` and the same wherever the holder runs, each to its own
grantee:

* `wpa_key`, the station's, which the manifest grants to the WiFi
  domain and the station reaches through one module, `erx_wifi_keys`:
  the operations a join needs, the names, and the one change that only
  narrows, `mark`;
* `wpa_admin`, the administrator's, which the manifest grants to root's
  session template and to no configured domain: the two operations
  that add, replace and remove a secret, which the session's `wlankey`
  command calls.

So the right to enroll a network follows from the facet a domain holds:
the WiFi domain holds none that adds a secret, and nothing it parses
can give the holder a network of an attacker's choosing, forget the
administrator's, or loosen a mark.

| Facet | Operation | Request | Answer |
| --- | --- | --- | --- |
| `wpa_key` | `names` | none | `{ok, Entries}`: for each entry its SSID, whether it has a PSK, whether it has an SAE secret and that secret's identifier, and its mark; never a key |
| `wpa_key` | `mark` | an SSID | `{ok, Entries}`: the entry is SAE-only, its mark `kept` once written and `pending` until then ([The SAE-only mark](#the-sae-only-mark)); `{error, no_entry}` |
| `wpa_key` | `sae_commit` | an SSID, the station's address and the BSS's | `{ok, Scalar, Element}`; `{error, no_secret}` |
| `wpa_key` | `sae_key` | an SSID, the peer's scalar and element, and the peer's Rejected Groups list | `{ok, KCK}`; `{error, bad_element}`; `{error, no_commit}` when the SSID's exchange is not the one in progress |
| `wpa_key` | `ptk` | an SSID, an AKM, the two addresses and the two nonces | `{ok, #{kck, kek, tk}}`; `{error, no_secret}`; `{error, sae_only}` for PSK or PSK-SHA256 on a marked entry, `pending` or `kept`; `{error, no_pmk}` for SAE when the SSID's exchange has left none |
| `wpa_admin` | `set` | an SSID; a PMK of 32 bytes, or none; for SAE, the password's two hashed values of 48 bytes each and its identifier, or none; not both none | `ok` once the entry is kept; `{error, full}` at 16 entries. The holder makes PT from the two hashed values with `sae_pt/3`; the entry's secrets are replaced and its mark kept |
| `wpa_admin` | `forget` | an SSID | `ok`: the entry and its mark are gone |

Every operation may answer `{error, unavailable}`. Every request is of
fixed shape: an SSID of 1 to 32 bytes, addresses of 6, nonces and
scalars of 32, an element of 64, a PMK of 32, hashed values of 48, an
identifier of at most 64 bytes, a Rejected Groups list of an even
length of at most 254, one of three AKMs; every value of the right
length is a valid one, so the holder checks the lengths, refuses
anything else, an operation of the other facet included, with
`{error, badarg}`, and parses nothing.

**Giving a secret.** `wlankey` is a command of root's session, as
`sshkeys` is a command of every session that reaches the vault through
the session's credentials facet
([design-ssh.md](design-ssh.md#login-keys)):

* `wlankey set SSID` asks at its tty, with echo off, for a passphrase
  of 8 to 63 printable ASCII characters, which serves WPA2 and WPA3
  alike, or 64 hexadecimal digits, a raw PSK, which serves WPA2 alone;
* `wlankey set -s [-i ID] SSID` asks for that and then for an SAE
  password of 1 to 128 bytes with the identifier `ID`, which WPA3 then
  uses in place of the passphrase; an empty first answer gives the
  network an SAE password alone;
* `wlankey forget SSID` removes the network's entry.

An SSID is written as `ifconfig` takes one, text or `0x` and
hexadecimal. For `set` the command derives, in the session, the PMK, by
PBKDF2-HMAC-SHA1 of the passphrase salted with the SSID, 4,096
iterations, or the raw PSK itself; and, from the SAE password or, with
none, from the passphrase, wpa_supplicant's rule
(`wpa_supplicant.conf:1174-1178`), the two hashed values of
`sae_derive_pt_ecc` (`sae.c:874-1052`), by HKDF over HMAC-SHA256 of the
SSID, the password and the identifier. It sends those to the holder's
`set` and drops the passphrase; no passphrase leaves the session that
typed it, whatever holder answers. When the holder has answered, the
command writes `names` to `/svc/wifi/ctl`, so the station reads the
entries at once, ends the SSID's secret hold and leaves a join that a
forgotten entry no longer admits
([Control and inspection](#control-and-inspection)); without that
write, the change takes effect at the station's next choice. Errors
print as the command's own: `full`, `unavailable`, a secret of the
wrong form.

The secret is kept before any access point has proved it right; iwd
writes a passphrase to its profile only after the handshake succeeds
(iwd fact 11), which needs a secret held in waiting. Here a wrong one
shows as `secret_failed` ([Failure memory](#failure-memory)), and the
next `wlankey set` replaces it. Only a session that holds `wpa_admin`
gives or removes a secret, root's by the default manifests, as only
root edits FreeBSD's `/etc/wpa_supplicant.conf`.

**One exchange.** Beside the entries the holder keeps one SAE exchange:
the SSID, and either `rand`, PWE and its own scalar from
the last `sae_commit`, or, after `sae_key`, the PMK that exchange
agreed. A new `sae_commit` replaces it, and a `set` or `forget` of its SSID ends it. `ptk` for SAE derives from that
PMK; `ptk` for PSK and PSK-SHA256 from the entry's. So the conversation
of one join is factotum's with 9front's supplicant, the addresses and
nonces in and the PTK out (`wpa.c:474-520`), extended by SAE's two
secret steps ([SAE](#sae-and-protected-management-frames)).

#### The SAE-only mark

An authenticated Transition Disable indication narrows admission at
once and stays narrowed whatever happens to its record:

* **At once, in the station.** The lifecycle adds the SSID to its marks
  in the step that takes the join's `{transition_disable, SSID}`, so
  the next choice, and the check that leaves a join the view no longer
  admits, read it before the holder has answered or even been asked.
* **At once, in the holder.** The station sends `mark`; the holder
  records the mark in its memory before it writes anything, so from
  then on its `ptk` refuses PSK for the SSID and its `names` carry the
  mark, and then publishes it, answering `kept` once the write is
  published and `pending` while it is not: on a trial boot, where every
  change to the vault's file is refused, or when the store fails. The
  holder writes a pending mark again at every later `mark` and every
  later change it publishes.
* **Asked again until kept.** The station sends `mark` again before
  each choice for every SSID of its marks whose name is not `kept`,
  and at each later indication, which an access point sends in every
  handshake. While the holder answers `unavailable` the station's own
  mark holds. The station drops its own mark once the names show it
  `kept`, the holder's to keep from then on, or no longer list the
  SSID: an administrator's `forget`, after which a secret set again is
  not marked again until the network's next indication.
* **Across restarts.** A restart of the WiFi domain loses the station's
  marks, not the holder's: the names it reads before its first choice carry every
  mark the holder recorded, `pending` ones included. A restart of the
  holder, or of the machine, keeps the `kept` ones.

So a mark is lost only when the holder's memory ends while the mark is
`pending`, or when the WiFi domain ends before the holder has recorded
it at all. Neither is silent: the station logs `mark pending` at a
`pending` answer and `mark not recorded` at an `unavailable` one, with
the SSID, and `wifi
networks` shows each mark's state. Until the network's next SAE
handshake marks it again, the SSID is as the administrator configured
it; an administrator who wants the restriction whatever happens writes
`key_mgmt=SAE` in its block. Only `forget`, an administrator's
operation, removes a mark, and `set` keeps it.

#### Where the holder runs

**The holder's parts.** `erx_wpa_holder` is its pure core: the entries,
the marks, the exchange and the order of its steps, over an arithmetic
module that makes and uses each secret as a handle the core never looks
into. `erx_wpa_arith` is that arithmetic in Erlang over OTP's `crypto`:
the PTK by `erx_wpa_kdf`, and PT, the commit and the key by the three
functions of [OTP's `crypto`](#otps-crypto-saes-arithmetic). The core
takes each commit's random bytes as an input, which the holder's
process draws from `crypto:strong_rand_bytes/1`, so a test gives it the
values a recording used. On the administrator's side, `erx_wpa_secret`
is `wlankey`'s pure derivation: the PMK by `crypto:pbkdf2_hmac/5`
(`otp/lib/crypto/src/crypto.erl:1028`) and the two hashed values by
HKDF.

The seam is the same wherever the holder is; the placements differ in
what a break of the WiFi domain reaches. The release placement is (a);
(c) and (b) are the alternatives it was chosen over
([Decisions](#decisions), 1):

| Placement | A break of the WiFi domain's parsers yields | What it costs |
| --- | --- | --- |
| **(a) the vault**, a purpose `{wpa, "wifi"}` with its two facets | the keys of the association in progress, and the use of `wpa_key` while the break lasts | the vault learns one more protocol's arithmetic, and takes two values the air chose, the peer's scalar and element, and the peer's Rejected Groups list as checked fixed-length inputs |
| **(c) a key domain of WiFi's own**, `wifikeys`, that holds the entries in a state slot and serves both facets | the same | a domain, two declared interfaces served from it and its manifest rows, for a second key agent beside the vault; the entries are Erlang terms there, where the vault keeps keys in resources |
| **(b) the WiFi domain**, over a state slot or, in a development build, a file | every network's PMK and PT; and, since the domain then writes the store itself, the power to enroll a network of its own | nothing beyond the slot |

(b) keeps neither of this design's two guarantees for a break of the
parsers, no password equivalent and no enrollment, so it is not a
release placement: it is the development build's stopgap below. Under
(a), the passphrase stays in the administrator's session, the WiFi
domain holds `wpa_key` alone, and the station's code is the same as
under (b). (a) is the vault's own rule, that no key enters a domain that uses it
([design-system.md](design-system.md#the-vault)), applied to WiFi: the
chip needs the session's keys, the TK, GTK and IGTK, in clear, but
never the PMK or PT, so those are a key facet's material and not a
state slot's. In the vault's terms:

* **Grant.** The WiFi domain's manifest row holds `wpa_key` of the
  purpose `{wpa, "wifi"}`, as the SSH domain's holds its host key
  facet, and root's session template holds `wpa_admin` of the same
  purpose; the system domain stands in front of the vault with both,
  and each acts for its grantee alone.
* **Exact inputs.** The seven operations above and their fixed shapes
  are the purpose's protocol. The facets compute only what the purpose
  names, so neither is a general oracle for HMAC or for the curve.
* **Keys never become terms.** The entries' PMKs and PTs and the
  exchange's values live in the vault's NIF resources, as its other
  keys do, behind an arithmetic module of the vault's whose handles are
  those resources and which binds the same C functions. A `set`'s PMK
  and hashed values arrive as terms of the session's request, as a
  passphrase does at a login, and become resources before the request
  is answered. What leaves is what the protocol gives the station: the
  commit, the exchange's KCK and each PTK, to the grantee alone, as a
  `token` facet's secret leaves.
* **Where the entries live.** A section of the machine's file, sealed
  as a state section is, under a key that HKDF-SHA-256 derives from the
  machine's master key with a label naming the purpose
  ([design-system.md](design-system.md#state-slots)). `set` and
  `forget` answer once the publication's checkpoint has answered, and
  on a trial boot they answer `unavailable`; `mark` answers as
  [The SAE-only mark](#the-sae-only-mark) says.
* **What the vault logs.** Each `set`, `forget` and `mark`, with the
  grantee, as it logs a token's release; no join is logged.

**A development build, before the release placement,** runs the
holder as `erx_wifi_keys_dev`, a process of the WiFi domain that serves
`wpa_admin` to root's session from there: the same core over
`erx_wpa_arith`, with the entries in a file, `keys`, in the WiFi
domain's own tree on the data volume, `wifi/`, one generated layout of
`abi/formats/wpa_keys.txt`, replaced whole by write, sync and rename,
as the SSH domain keeps its host key before the vault
([design-ssh.md](design-ssh.md#host-keys)). The file is decoded with
every length checked and has a fuzz target; one that does not decode
makes every operation answer `unavailable`, with a log line. Nothing is
sealed and nothing is contained: a session that holds the data
partition's tree, or a copy of the medium, reads every network's PMK
and PT, and so does a break of the WiFi domain, which can also write
the file and so enroll a network; the station still reaches the holder
only through `erx_wifi_keys`, which has no `set`, and no passphrase
enters the domain, since `wlankey` derives in the session. That is a
security residual that blocks release ([docs/track](track)), and the
release manifest check refuses a `wifi` row without `wpa_key` or with
`wpa_admin`. The release holder's arithmetic lands differentially
against `erx_wpa_arith` over the vectors of
[Verification](#verification), as every replacement of a stopgap does.

**The names.** The station keeps the holder's last answer and gives it
to the choice. It asks `names` before each choice and at `ctl`'s
`names`, and takes the entries every `mark` answers. A start, through the
radio coming up, and a `reconfigure` each lead to a choice, which reads them, so
neither needs a read of its own. While the holder answers `unavailable` the names are
`unavailable`, never an empty list, so every protected network and
every SSID that no block names reads `keys_unavailable`, and no open
network is admitted but by a statement
([Choosing a network](#choosing-a-network)); open networks of a block
join meanwhile.

### The country

The station scans and joins only once a country is configured, from
`country=CC` or from `ctl`'s `country CC`, which holds until the next
configuration. A country is two letters `A` to `Z`, as brcmfmac takes
only an ISO 3166 code (`cfg80211.c:8441-8446`); anything else fails the
`ctl` write with `einval` and never reaches the chip process. The
station hands the country to the chip process as `{start, Country}`,
which sets it with the `country` variable (`cfg80211.c:8462`) and
only then issues `up`. The variable is brcmfmac's
`brcmf_fil_country_le` (`fwil_types.h:758-768`), 12 bytes: the code in
a 4-byte `country_abbrev`, a little-endian 32-bit `rev`, and the code
again in a 4-byte `ccode`, each code NUL-padded
(`BRCMF_COUNTRY_BUF_SZ`, `fwil_types.h:146`). erXos sets
`{CC, 0, CC}`, the ISO code with revision 0, which is what brcmfmac sets
for chip `0x4345` when no table of the board's maps the code
(`cfg80211.c:8123-8166`). It sets without reading first: brcmfmac reads
the variable only to skip a code already set (`cfg80211.c:8146-8150,
8452`), and each WiFi domain start begins from freshly loaded firmware.

The `ctl` write is answered when the chip process answers the start,
so no write reports a country the firmware did not take: `started`
answers it `ok` and brings the radio up; `{start_refused, Status}`, a
`country` the firmware refuses, as one its CLM blob lacks, answers it
`einval`, leaves the country unset and the radio down with the reason
`country_refused`, and the chip's interface down. A refused `up` ends
the chip process as `{control, up, Status}`, as every setting of
`bwfm_init` but those both drivers pass over does ([The chip](#the-chip),
"Settings"). A write that comes before the chip has described itself
waits for the description at most `wifi_describe_ms`, 3 s, within the
`svc_wait_max` that `ifconfig wlan0 country` waits
([design-app-trees.md](design-app-trees.md#reading-with-a-deadline)),
and then fails with `etimedout`, the radio back to `no_country`: no
country reached the chip process, so the refusal is definite, and the
next write starts afresh. While a start is in flight or the radio is up, `country CC`
fails with `ebusy`: whether the firmware keeps its country when it
refuses a new one while up is not verified (F20), so a new country
takes effect at the next WiFi domain start; a changed `country=` that
`reconfigure` reads while the radio is up is kept for that start too. With none configured the
radio stays down with the
reason `no_country` at `/svc/wifi`, the chip's interface stays down, and
`ctl`'s `scan` fails with `enxio`, as FreeBSD's net80211 answers a
scan request while no interface of the radio runs
(`ieee80211_ioctl.c:2641-2644`); `ssid` is taken whatever the radio's
state, as net80211 stores a desired SSID
(`ieee80211_ioctl.c:2782-2794`), and acts when the radio comes up. The firmware's behaviour
with no country set is not verified for the pinned firmware: its
`country` reads `US` then, but whether it transmits under it is not
known (F10); until it is, nothing transmits without a country.

### Control and inspection

**The tree.** The WiFi domain serves `wifi`, an `erx_fs` tree of the interface `svc` with one
file, `ctl`, granted to root's session by the facet row `wifi_root`,
read-write, and found at `/svc/wifi/ctl`, in the service's directory
beside its state
([design-service-namespace.md](design-service-namespace.md#the-directory-svcname)). A write is one command of at
most `svc_ctl_max` bytes, 4,096, words separated by spaces or tabs,
with no other control byte than one trailing newline. A write waits
for the station's answer as a waiting request of `erx_wifi_fs`
([design-files.md](design-files.md#serving-the-erx_fs-behaviour),
"Waiting requests"), begun as it is handed to the station, so a flush is
answered with the station's answer. A `scan` write lasts at most the scan's
deadline past its start, 10 s, and a `country` write until the chip
process answers the start, which follows the chip's description; the
station's end ends the file service with it, and so the domain:

| Command | Does | Answers |
| --- | --- | --- |
| `scan` | starts a scan, or waits for the one in flight | when the scan ends |
| `ssid NAME` | `want` becomes that network alone, as a block or a secret knows it; its holds are cleared; with no block of that name, a scan that misses it probes for it ([Scanning and the lifecycle](#scanning-and-the-lifecycle)) | at once |
| `ssid NAME open` | `want` becomes the open network `NAME` alone: an open BSS of that SSID is admitted whatever a block or the names say, and nothing else; its holds are cleared; a scan that misses it probes for it | at once |
| `ssid -` | `want` becomes every known network, FreeBSD's way to clear the SSID (`ifconfig.8:2116-2123`) | at once |
| `leave` | `want` becomes none; the station leaves its network | at once |
| `country CC` | sets the country and starts the radio ([The country](#the-country)) | when the chip process has started the radio or refused the country |
| `names` | reads the names again: every secret hold ends, a join the new names no longer admit is left, and an idle station scans and chooses; `wlankey` writes it after each change | when the holder has answered; a holder that answers `unavailable` fails it with `eagain`, since the holder's absence passes as it starts or unlocks, and one that misses its deadline, `wifi_holder_call_ms`, with `etimedout`; a failed `names` changes nothing |
| `reconfigure` | reads the configuration again, clears the memory, leaves and chooses afresh, the choice reading the names | when the file is read; a file the station refuses, or cannot read, fails it with `einval` and changes nothing |

A malformed command fails the write with `einval`, and a command of the
table the build does not serve with `enotsup`. The `ssid` commands are
taken in any state of the radio and act when it comes up. `eio` is
left for an outcome the writer cannot know
([design-app-trees.md](design-app-trees.md#reading-with-a-deadline)),
which no command of the table answers. No command carries a
secret, and none changes the holder's entries: those are `wpa_admin`'s
([Credentials](#credentials)).

**What `/svc/wifi` shows.** The service's state is in its own
directory, beside `ctl`: `/svc/wifi/status`, `/svc/wifi/scan` and
`/svc/wifi/networks`, which every session's own runtime shows from
the inspector, whether or not the session holds the tree
([design-service-namespace.md](design-service-namespace.md)). The
station reports three inspection paths, declared in
`abi/inspection.txt` under the service's name as `svc wifi`, `svc
wifi scan` and `svc wifi networks`, written here without the `svc`,
with the tree's one file as `files ctl`. The domain's runtime
reports them through
`erx_wifi_records`, its collector, from the station's view and the chip
process's counts, as the Bluetooth domain reports `bluetooth`
([design-live.md](design-live.md#the-proc-tree), "A service's
path"); each source is asked within a third of
`inspect_agent_wait`. Each attribute has its readers:

| Path | Every session reads (`visible any`) | The holder of the tree and the machine-wide scope read (`visible owner`) | Only the machine-wide scope reads (`visible all`) |
| --- | --- | --- | --- |
| `wifi` | the chip (id, revision, firmware and CLM versions, `cap`, `mfp`, country), the radio and why it is down (`no_firmware`, `no_country`, `starting` or `country_refused`), the join machine's state, `want`, and the joined BSS with its SSID, BSSID, channel, AKM, PMF and signal: what `ifconfig wlan0` shows any FreeBSD user | `config`, the refusal of the configuration's last read as its line and key (`line 12 key_mgmt`) or the read's failure (`read eacces`), left out once a read was taken; the reason of the last join's end, the counters by reason, `bss_dropped` among them, and the chip process's counts, `ind_dropped_scan_result` among them, `erx_bwfm:counts/1`'s, each by its reason, a member of `abi/inspection.txt`'s `wifi_count_reason` (`sdpcm_checksum`, a firmware status as `escan_status_no_networks`); the producers count only through that type's generated guard, so the list holds at most one count a member; and `keeper`, the chip process, which names the incarnation the counts count since | `wlan0`'s hardware address and its source, `chip` or `random` |
| `wifi scan` | a listing, one record for each BSS of the table keyed by its address, `hw_address`, as `bluetooth connections` lists its records ([design-bluetooth.md](design-bluetooth.md#inspection)): its SSID, text of at most 32 bytes; its channel, signal and noise in dBm, beacon interval, capability bits and rates; and its elements, the element bytes as the access point sent them, at most what one BSS record of `bwfm_bss_info_max` (2,048 bytes) holds: what `ifconfig wlan0 list scan` lists to any user, and anyone in range of the radio sees | each BSS's verdict ([Choosing a network](#choosing-a-network)) | nothing |
| `wifi networks` | nothing | one record for each known network: its SSID, whether a block, a secret or both make it known, which secrets the holder has for it and never the secret, the SAE-only mark and its state, its priority, and how long its secret stays held | nothing |

Nothing stands in for a value the station does not have
([design-live.md](design-live.md#inspection-records), "A value, a
status, or no attribute"): an attribute with no value to give is left
out of the record, never shown as a default or a status. While no
country is set the record has no country and the radio is `down`
with the reason `no_country`; an up radio has no reason; while the
station joins no BSS the joined BSS's six attributes are left out;
`last_end` is left out before any join has ended, `config` once a read
of the configuration was taken, and a network's priority when no
block names it and its hold when no secret of it is held. A failed observation keeps its
status: before the chip's description has come each of the chip's
attributes is `unknown`, and a source that misses its wait gives
`{timeout, Wait}` and one not running `unknown`, for its own
attributes alone.

What tells which networks the machine has secrets for and how its
joins have failed, the verdicts, the saved networks and their holds,
the reasons and the counts, and the configuration's last refusal, is
of the class `owner`: the session that holds `wifi`, root's, which
enrolls networks and must see why a join failed, reads it, and so
does the machine-wide scope; a session that does not hold the tree
does not
([design-service-namespace.md](design-service-namespace.md#who-reads-it)).
Nor does `/svc/wifi` show a session
the hardware address, an identifier of the device that follows the
machine across networks, as it shows no session the Bluetooth addresses
([design-bluetooth.md](design-bluetooth.md#inspection)). `ifconfig`
shows it to every holder of `net`, as FreeBSD's `ifconfig` shows any
user an interface's address: it reads it from the network stack, whose
interface list gives it to every holder of `net`
([design-network-stack.md](design-network-stack.md#the-grant)), and only
the record at `/svc/wifi/status` limits it to the machine-wide scope, which keeps it from
sessions without `net` and no more.
The machine-wide scope is the
system shell's and, in a development build, root's session's
([design-live.md](design-live.md#inspection), "Scopes"); a
scoped facet whose grantee holds the tree gets every attribute but
`wlan0`'s address and its source, and one whose grantee does not gets
the public attributes of `wifi` and `wifi scan` and `{error, scope}`
for `wifi networks`. A front end in a development
build lists `wifi scan`, and for a BSS whose verdict is `unknown`,
`no_secret` or a `secret_failed` hold asks for the passphrase and runs
`wlankey set`. In a release build, where no session has the
machine-wide scope, a front end in root's session does the same, since
root's session holds the tree, and reads the outcome from the join
machine's state and why a join failed from `last_end` and the counts;
`wlan0`'s hardware address is read at the system shell, as every
machine-wide fact of a release build is.
Every SSID and every firmware string is text from the air or the chip
and reaches a sink only through that sink's escaping function.

**`ifconfig`.** `ifconfig wlan0 scan` writes `scan` to `ctl` when the
session can write it, as FreeBSD starts a scan only for root
(`ifieee80211.c:4093-4097`), waiting for its answer through
`erx_svc_client:command/3` for `wifi_scan_answer_ms`, the station's
bound for answering a scan: the key holder's call it may be in, then
`wifi_scan_ms` until the chip process ends the scan; and reporting a write still
unanswered then as `outcome unknown` with status 1, as `country` does;
then it prints `wifi scan` in FreeBSD's columns
(`:4011-4066`), writing an SSID as `copy_essid` does, whole as `0x` and
hexadecimal when any byte is outside `0x20` to `0x7e`, cut to the
column with `...` (`:3671-3702`);
a `scan` refused as `ebusy` prints the last results, as for a session
that cannot write. It reads `wifi scan` through `erx_inspector`, as
`ntpctl`, `service` and `top` read theirs, so it sees what `/svc/wifi` shows
its session and no more. The columns are those of `list_scan`'s two
format strings (`:4025-4057`): `SSID/MESH ID` 32 wide, `BSSID`,
`CHAN`, `RATE` as the highest rate, its basic-rate bit masked off,
halved, in Mbit/s (`getmaxrate`, `:2604-2614`), ` S:N` as the signal and
the noise in dBm, the values FreeBSD's `(rssi/2)+noise` and `noise`
come to (`:4055`), `INT` the beacon interval, and `CAPS` the capability
bits as `getcaps`' letters, `E`, `I`, `c`, `C`, `P`, `S`, `B`, `A`, `s`,
`R` and `D` (`:2617-2646`); then the elements as `printies` prints them
without `-v` (`:3875-3964`, called at `:4059-4060`), and nothing for an
element it prints only with `-v`; every text an element carries, such
as the device and model names `printwpsie` prints (`:3419`),
reaches the terminal only through the console line's escaping
function, since FreeBSD prints those raw. One pure module, `erx_wifi_elements`,
walks the element bytes for both `erx_bwfm_bss` and `ifconfig`, with
the ids of `abi/formats/ieee80211.txt`, so the two never disagree on
where an element ends. `ifconfig wlan0 list scan` prints without scanning;
`ifconfig wlan0 ssid NAME`, `ifconfig wlan0 ssid -` and `ifconfig wlan0
country CC` write their commands, and `ifconfig wlan0 ssid NAME
authmode open` writes `ssid NAME open`, with FreeBSD's `authmode`
parameter (`ifconfig.8:1219-1230`; `ifieee80211.c:859-878`). A NAME
the `ctl` line cannot carry as one word, one with a space or a tab, is
refused before any write, and so is one beginning `0x`, which FreeBSD
reads as hexadecimal bytes (`get_string`, `:5950-5962`) and the line
does not take. `ifconfig wlan0` adds FreeBSD's status lines
(`ieee80211_status`, `:5164`) for the fields `wifi` shows the session,
leaving out those it does not: the `ssid` line names the joined BSS's
SSID, or while none is joined the one `want` names, as FreeBSD names
the desired SSID before it associates
(`ieee80211_ioctl.c:793-804`), written as `print_string` writes it in
the C locale (`:6006-6035`), with the channel's number and the BSSID
while one is joined.

## The `ether` interface and `wlan0`

`abi/services/ether.txt` declares the interface, citing this section: a
domain that drives a network medium lends it to the network domain. The
network domain serves it, one service row per interface it lends, named
after the interface, `wlan0`, and granted to the domain that has the
medium. So the name, and the right to offer it, are the manifest's.

| Operation | Request | Answer |
| --- | --- | --- |
| `offer` | `#{lladdr := <<_:48>>, mtu := 1280..1500, credit := 1..256}` | `{ok, #{driver := pid(), ref := Ref, credit := pos_integer()}}`; `{error, busy}` while another domain's link of this name lives; `{error, badarg}`; `{error, failed}` when the link does not start |

An offer starts the interface's link, a `temporary` child of
`erx_net_interfaces`: `erx_net_driver` over the transport `erx_net_ether`,
whose medium is the offering process, then `erx_net_if` and
`erx_dhcp4`: a lent link takes its address by DHCP, the default every
interface of the network domain takes.

The manifest's service row is the one source of the fact that `wlan0`
exists and is lent. The network domain's runtime starts one mint of
this interface for each `ether` service the domain's declaration names
among the names it can lend, `wlan0`,
(`erx_serves:declared/0`; [design-system.md](design-system.md#facets-a-configured-domain-serves),
"The declaration"), named after the service, as the storage domain
starts the mint of `wifi_sdio`, so the domain makes no atom from its
arguments: `erx_net_erxos:children/1`, after the
interfaces supervisor and before the domain's ready report
([design-network-stack.md](design-network-stack.md#two-places-four-seams)).
A lent name is never an entry of the stack's `interfaces` key, so no
link of it starts at boot and the driver-control facet's units, which
name the domain's own devices, never see it. Until an offer the
interface is absent: `ifconfig` lists no `wlan0`, as FreeBSD's lists
none before the interface is created, and the network domain holds
only the mint and, once the domain service has asked for it, the facet.

The facet row of `wlan0`, granted to the `wifi` domain, says operations
`none`, as the interface declares, `in_flight` 1, one offer at a time,
and `max_heap_size` 131,072 words, 1 MiB on a 64-bit runtime: room for
two credits of `wifi_ether_credit` frames at 1,514 bytes, 193,792 bytes,
the lender's frames queued toward the driver and the driver's own
toward the lender, at the binary heap's growth of up to 2.16 times what
is live, beside its least size, 46,422 words, which a collection counts
whatever is live (`erx_media_medium:memory_costs/0`), about 99,000
words, rounded up to a power of two. The link's driver runs with it, counting the
binaries it holds, and monitors the facet and ends with it
([design-domains.md](design-domains.md#facets), "Processes
a facet starts"), so a lender that sends past its credit ends its own
link, the driver killed at the limit, and nothing else of the network
domain.

The facet makes `Ref` with
`make_ref/0` for the link it starts and hands it to the new driver,
and its answer carries `Ref` with the driver's pid, so the offering
process learns both from the call that made them, and the driver knows
the offering process as the facet request's sender. Every message of
the link carries `Ref`; each side
drops and counts, as `stale`, a message whose `Ref` is not that of the
link it is part of, so nothing sent to a link that ended acts on the
offer that replaced it. The offering process and the driver then
exchange plain messages between introduced processes, monitoring each
other:

* `{erx_ether, Ref, frames, [Frame]}` both ways, each within the credit
  the receiver granted, one unit per frame;
* `{erx_ether, Ref, credit, N}` both ways, returning units as the
  receiver passes frames on: the driver as it hands a batch to the
  interface, the chip process as frames leave for the chip;
* `{erx_ether, Ref, link, up | down}` from the offering process, only the
  latest state, which the driver holds as its transport's link.

The credits cross as messages, as the network stack's rule requires
between domains
([design-network-stack.md](design-network-stack.md#credited-queues)).
The driver grants the lender the credit the lender offered, so the
answer's `credit` is the offer's. A frames message holding more frames
than that credit is dropped whole as `over_credit`; the units of a
message within it return at once, since the driver hands its batch on in
the step that reads it; and a credit message returning more units than
the driver has sent and not had back is dropped as `over_credit`, so
the driver never holds more of the lender's credit than it granted;
the receiving check bounds one message, and the driver's heap limit
what a lender that ignores its credit queues across messages. A frames message
holds at most `ether_credit_max` entries, the bound the decoder checks
before it walks the list. Both sides read the link's messages with one
decoder, `erx_ether_message`, the module that owns their shape, so they
agree on which message is `stale`, one the sender sends under another
reference, and which `malformed`, a `link` message from the driver
among them. A message in another domain's envelope is
dropped as `stranger`, and one of no message's shape as `malformed`;
the network domain's admission path, `erx_net_admit`, takes the
envelope off the lender's messages and the mint's requests, as it does
for the `net` service ([design-network-stack.md](design-network-stack.md#build-checks)).
The transport's row in the stack's driver table: `link` `ethernet`,
`lladdr` and `mtu` from the offer, `state` from the link messages,
`down` until the first, `tx_limit` the credit the offering process
granted, `finish` `none`, since nothing beyond the frame layer finishes
a checksum. The driver drops a frame longer than the MTU and the
Ethernet header as `too_long` and one that is not a binary as
`malformed`, as for every medium.

The offering process's end ends the link: the driver's transport answers
`{stop, far_end}` and the link supervisor, temporary, is not started
again; a later offer starts it anew. The facet's end ends it the same
way, `{stop, facet}`; the driver's kill at its heap limit ends it at
once, without the driver's hold. An offer through the facet whose link
holds the name, the lender's domain's own, ends that link and starts its
own in its place, so a link whose lender gave up on it, its answer
arriving past the lender's deadline, never holds the name, and nothing
waits for it to end; an offer through another domain's facet while the
link lives is answered `busy`.
The driver's end, the network
domain's end included, ends the medium's client: the chip process keeps
its association and offers again once the network domain's facet
answers. An absent network domain is an absent peer, so the chip
process waits between offers by `erx_ladder`'s pause, the one its
attach takes, `wifi_attach_pause_ms` doubled up to
`wifi_attach_pause_max_ms`, and starts the pause afresh once an offer
makes a link ([design-recovery.md](design-recovery.md#the-ladder), "Waiting
on an absent peer is a pause"). The chip process never waits in the
call: it arms its own deadline, `wifi_offer_ms`, then sends the offer,
5 s, since a link starts without waiting on any device, so a facet
that lives but stops answering never holds the process that is also
the medium. An offer unanswered by then is given up, its late answer
never delivered, and made again after the pause, as one refused
`busy` or `failed`, one whose facet ended, one answered in no shape of
the interface's, which the chip process counts, or a facet not yet
installed, which it waits for silently; the first of any other run of
waits is logged with its reason. One refused `badarg` is the chip
process's own fault and ends it. The answer comes from another domain
and is checked once, on the lender's side: a driver on the facet's
node, so never a process of the lender's own domain, a reference, and
the credit offered, or a refusal of the table's set; anything else is
an answer of no shape. The lender's side of the
interface, the offer and the driver's messages taken out of their
envelope by the link's reference, is `erx_ether_lender`, in the
`erxos/` of the client application every domain boots, so the WiFi
domain lends its medium without loading the network stack. The chip
process's lending is a pure core, `erx_bwfm_lend`, whose timers are matched by their
references, around the effects the chip process carries out; it counts
what it drops of the driver's messages as the driver counts the
lender's: one per frame of a frames message it reads, past the credit
or not, and one per other message it drops. Every message the chip
process sends the network domain, the offer, the link's state and the
credit it returns, is sent `nosuspend`, so a network domain that stops
reading its lane never suspends the process that is also the medium: an
offer the lane refuses, busy or not connected, is refused at once with
nothing sent and waited out as an absent peer, the offer made again after
the pause, and a refused link or credit message ends the link as the driver's end
does, the offer made again after the pause.

The chip process offers once its firmware runs: `wlan0`'s address
([The chip](#the-chip), "The address"), an MTU of 1,500 and a credit of
`wifi_ether_credit`. The link message is the port: the chip process
holds the station's port as one value, and every link it offers learns
that value in its first message after the offer's answer and again at
each change, so a link's state is the port's from its first message on,
whichever offer made it. After the first offer that is `link down`,
which holds until the station opens its port; after an offer that
follows the network domain's restart with the association kept, it is
`link up` at once, and frames pass on the new link without the station
joining again. The network domain's `network_ctl` names
no lent link: the unit `net` stays the link of its own network device
([design-network-stack.md](design-network-stack.md#the-process-tree)).

## OTP's `crypto`: SAE's arithmetic

SAE computes on P-256 with secrets: a map of the password's hashed values
onto the curve, a secret point times a public value, sums of secret
scalars, a secret scalar times a point, and the sum of a secret point
and the peer's. OTP's `crypto` exports no point arithmetic: its NIF
multiplies the generator only, inside key generation and ECDH
(`c_src/ec.c:491, 894`). Done in Erlang, the sums and the map would run
on Erlang integers, in time that depends on the secret. So the boundary
is drawn around every secret-dependent step: `otp/lib/crypto` takes one
edit: three functions in `crypto.erl`, each one step of SAE whole,
taking and returning binaries, and their NIF in `c_src/ec.c`. The NIF
binds the arithmetic in `c_src/sae.c`, which knows no Erlang term and
is built and tested on the host by itself:

```erlang
-spec sae_pt(Curve, U1, U2) -> PT
          when Curve :: secp256r1, U1 :: binary(), U2 :: binary(),
               PT :: binary().
-spec sae_commit(Curve, PT, Val, Rand, Mask) -> {PWE, Scalar, Element} | retry
          when Curve :: secp256r1, PT :: binary(), Val :: binary(),
               Rand :: binary(), Mask :: binary(),
               PWE :: binary(), Scalar :: binary(), Element :: binary().
-spec sae_key(Curve, PWE, Rand, PeerScalar, PeerElement) -> K | infinity
          when Curve :: secp256r1, PWE :: binary(), Rand :: binary(),
               PeerScalar :: binary(), PeerElement :: binary(),
               K :: binary().
```

* `sae_pt` reduces each 48-byte hashed value modulo the prime, maps each
  by the simplified SWU map, and returns the sum of the two points;
* `sae_commit` returns PWE, `Val x PT`, the scalar `(Rand + Mask) mod r`
  and the element, the negation of `Mask x PWE`; or `retry`, computing
  nothing past the check, when `Rand` or `Mask` is outside 2 to `r - 1`
  or the scalar is below 2, so the range decisions on the two secrets
  are made in the NIF, never on Erlang integers;
* `sae_key` returns K's x-coordinate, `Rand x (PeerScalar x PWE +
  PeerElement)`, or `infinity`.

A point is SEC1's uncompressed form, `<<4, X:32/binary, Y:32/binary>>`;
a scalar is 32 bytes big-endian, from 2 to the group's order less one,
except `Val`, from 1, as its derivation from the two addresses gives;
`sae_commit`'s `Rand` and `Mask` are any 32 bytes.
A point is refused unless both coordinates are below the prime and
satisfy the curve's equation, so no operation runs on an invalid point;
a point not of that form, a scalar out of range, a hashed value of
another length, two hashed values whose images cancel, and any curve but
`secp256r1` raise `badarg`. A NIF's exception carries the NIF's
arguments in its stack trace, and every argument but the curve may be a
secret, so each function raises its NIF's exception again with no
arguments: its trace names the function by its arity alone.

The arithmetic is constant-time by construction. `sae.c` computes over
the field and point routines of OpenSSL's P-256 method, which the
tree's OpenSSL writes in assembly for each architecture that has the
method and declares in no header (`ecp_nistz256.c:85-130, 250-256`):
Montgomery multiplication, squaring, addition, subtraction and negation
modulo the prime, and Jacobian point addition and doubling, each taking
the same instructions and touching the same memory whatever the values.
On them it builds inversion, the square test and the square root as
exponentiations by public exponents, the SWU map with masked selects for
its three choices, a Montgomery ladder over all 256 bits of a scalar,
and the scalar sum and range checks on limbs. No code of `sae.c`
branches on a value or indexes memory by one; each step branches once,
on its answer, which the caller sees anyway. The point addition
branches once below it, doubling when its two inputs are the same
finite point (`ecp_nistz256-armv8.pl`, `.Ladd_double`): the ladder's
two points always differ by the base, PT's sum meets the case only when
the two images are equal, and K's sum only for a peer element equal to
the peer's scalar times PWE, a timing difference that depends on a
password guess (the first residual of [Security](#security)).
`sae.c` calls no BIGNUM or
`EC_POINT` routine and no allocator, so it leaves no copy of a secret in
freed memory: every value it derives lives on the stack, in the frames
of the step, its helpers and OpenSSL's routines, and in registers. Each
public function runs its step as a call the compiler may not inline, so
the step's frame is gone when it returns and the public function's own
holds nothing of it; the step clears its working struct, the public
function then clears the stack below it, well past the deepest of the
step's frames, and on return the compiler clears every register a
callee may leave changed but the one the status returns in (clang's
and GCC's `zero_call_used_regs`). The host test holds these
properties: `sae.c`'s object file calls only the listed routines;
built with the compiler's edge-coverage hooks, it takes the same edges in the same order for requests that
differ only in secret values, a check at the compiler's intermediate
level that does not see a select the back end turns into a branch, nor
OpenSSL's assembly; and, built at the test's and the target's
optimization levels, a step leaves no register non-zero and no 8-byte
piece of a secret it read or derived on the stack below its caller,
both recorded by an assembly probe the moment the step returns, before
any other code runs.
The method's assembly is built for AArch64 and x86-64, the
architectures erXos and its development hosts run; a libcrypto without
it cannot link `sae.c`.
Groups 20 and 21 add their
curves to `Curve`, over constant-time routines of their own, when SAE
needs them. Nothing else of `crypto` changes,
and nothing in the network domain calls it.

Only the key holder's arithmetic calls the three functions
([Credentials](#credentials)), never the station. `erx_wpa_arith`
calls them as they are, in a development build and on the host; the
vault's arithmetic binds the same C functions over its key resources,
so that there PT, PWE and `rand` are never terms.

## Invariants

| Invariant | Mechanism | A violation | Check |
| --- | --- | --- | --- |
| **WF1.** The legacy controller's page and line stay in the storage domain | the unit rule and the manifest check; the card reaches another domain only through `sdio` | a manifest that gives the legacy controller to another domain | the boot view's refusal of a split unit, unchanged ([design-shared-devices.md](design-shared-devices.md#the-unit-rule)) |
| **WF2.** Only `erx_blk_write` issues a command to either SD controller, and no SDIO command writes a medium | the SDIO table in `erx_blk_write`; `sdio_issue/2` and `sd_issue/2` each refuse the other kind's record | a second issuing module; an SD command on the legacy record; a CMD53 on EMMC2 | U4's build check, unchanged; host tests of both refusals |
| **WF3.** A client never writes a register the host's state depends on, and never issues a CMD53 the wire, the function or the controller cannot carry | `erx_sdio:check/2` refuses the list whole, checking the three limits apart; function 0's writes are an allow-list, CMD52 of `02h`, `04h` and `F0h` to `FFh` alone | a function-0 write outside the allow-list, by CMD52 or CMD53; a byte-mode CMD53 of more than 512 bytes | `erx_sdio:check/2`'s property test over random lists and the unit test over every function-0 address, seeded below |
| **WF4.** No data frame passes between the chip and the network domain while the port is closed, and `wlan0`'s link is up exactly while it is open | the chip process gates both directions on the station's `port` request; the link message is the port; the table lets the join machine reach `open` from `keys` only by `set_keys_confirm`, or from `joining` by `connect_confirm` for an open network, and `rekey` only from `open` | a frame forwarded before the keys are in | the exhaustive join test and the fake chip's port test |
| **WF5.** No PMK or PT, and no passphrase ever, is held by the WiFi domain: the key holder keeps the first two and answers only a commit, an exchange's KCK and a PTK, and the passphrase stays in the administrator's session. The PTK's KCK and KEK and SAE's KCK leave the WiFi domain nowhere; the installed keys reach the chip through the storage domain; and no report or dump of the WiFi domain carries a term its processes held | `wpa_key`'s five operations return no entry's key; `wpa_admin` takes a PMK and hashed values, never a passphrase, and the WiFi domain holds no `wpa_admin`; `ether` carries frames, credits and a link state; the report filter `erx_report` rewrites every report of OTP's domain to names, classes and arities; the holders are `sensitive` ([Where the secrets live](#security)) | an operation that returns a PMK; a station that derives a PTK itself; a passphrase in a request to the holder; a KCK in a termination report; a station's stack in a crash dump | the interfaces' schemas carry no entry key and no passphrase; a build check that only `erx_wpa_arith` calls a PTK derivation or `crypto`'s SAE functions and only `erx_wpa_holder` calls it, that only `erx_wpa_secret` calls `crypto:pbkdf2_hmac/5`, and the unchanged check that the network stack calls no `crypto`; the diagnostics test below. A development build's holder is inside the WiFi domain, the residual of [Security](#security) |
| **WF6.** Every byte from the chip, the air, the configuration or `ctl` is parsed once, by a bounds-checked core with a fuzz target, before any decision | the cores of [The chip](#the-chip), [The supplicant](#the-supplicant), `erx_sae`, `erx_wpa_conf` and `erx_wifi_fs` | a field read from an unchecked binary | the fuzz targets of [Untrusted input](#untrusted-input) |
| **WF7.** Every attachment starts from a reset card, and nothing of an ended attachment acts on the next | `attach` runs the bring-up from the controller's reset for all and the card's I/O reset, and makes a fresh `Ref` that every `run` and notice carries | a client that meets the previous client's chip state; a list of the old attachment run on the new | the host test that a second attach after a client's death resets and refuses the old `Ref`, with the fake card |
| **WF8.** No key is installed from a message whose replay counter, MIC, nonce, key data or RSN element check failed, and only a message authenticated by its MIC raises the replay watermark | the handshakes' checks are the only path to a `set_keys` request; the watermark moves only in the accepting steps of message 3 and group message 1 | an install after a failed check; a watermark raised by message 1 | the exhaustive join test with forged and replayed messages |
| **WF9.** No message an attacker without the keys can send reinstalls a key, so no key's packet numbers are reset | a `set_keys` request holds only keys that differ from their slot's, confirmed or not, which covers the key a slot holds now; a message no newer than the watermark is refused before its keys are read (WF8), which covers every key a slot held before; the slots are emptied only with the chip's keys | a retransmitted message 3 or group message that installs again; a replayed message that brings back a key a rekey replaced | the exhaustive join test with retransmissions and with a replay after a rekey, seeded below |
| **WF10.** Only the firmware's event channel makes an event | `erx_bwfm_sdpcm` tags every frame and glom subframe with its SDPCM channel; only `{event, _}` reaches `erx_bwfm_event` | a data frame of ethertype `0x886c` decoded as an event | the SDPCM core's host test with event-shaped frames on the data channel, seeded below |
| **WF11.** The legacy controller never raises the shared line | the SDIO host's core writes `irpt_en` only as zero | a set bit in `irpt_en` | the host test over the core's register actions, seeded below |
| **WF12.** The join machine makes only the transitions of its table, and takes an event only with its join's reference; an event the chip process tagged by a BSS's address alone can at most end a join early or, for an open network, open its port before the firmware's outcome | `step/3` looks the cell up before the handler and checks the state after it; a reference check comes first; the chip process gives each request at most one confirmation and each connection at most one `disconnected` ([The seam](#the-seam-to-the-station)) | a handler that reaches a state its cell does not list; an event of an ended join acted on; a late event of an earlier connection that installs a key | the exhaustive join test, which reaches every listed edge and no other, and the `erx_bwfm_mlme` test, seeded below |
| **WF13.** A failure never changes what is admitted, or with which AKM and PMF | `admit/4` takes no memory; the memory only turns a candidate into a held one | PSK tried where SAE failed; a held BSS admitted with another AKM | the choice's property test over views with and without memory, seeded below |
| **WF14.** An SSID whose access point disabled its transition never joins with PSK or PSK-SHA256 again until an administrator forgets it, from the step that accepted the indication | the lifecycle adds the mark to its view in that step; the holder records it in memory before it writes it and refuses PSK `ptk` from then on; the station asks again until the mark is `kept`; only `wpa_admin`'s `forget` removes it, and `set` keeps it | a PSK join after a Transition Disable indication, before or after the holder's write, or after a restart of the WiFi domain | the choice's property test, the lifecycle scenario with a holder that answers `pending` and `unavailable`, and the holder core's test, seeded below |
| **WF15.** Nothing above the seam to the chip names the firmware | the station speaks `erx_wifi_mlme`'s records; only `erx_bwfm` and its cores include the firmware's generated layouts, and nothing else calls them | a `wsec_key` built in the join machine | the build check, with a test that a planted call fails it |
| **WF16.** No open BSS is admitted but by a statement that the network is open | `admit/4` admits an open BSS only under a block whose `key_mgmt` is `NONE` or under `want` `{open, SSID}`; the names are `unavailable` or `{ok, _}`, never empty for unavailable; a block is open or protected, never both | an impostor without protection joined under a saved SSID while the holder does not answer, after a `forget`, or under `ssid NAME` | the choice's property test, seeded below |
| **WF17.** Only a session that holds `wpa_admin` adds, replaces or removes a network's secret | `wpa_key` has no such operation, and the release manifest check refuses `wpa_admin` granted to a configured domain and a `wifi` row without `wpa_key` | the station enrolling a network; `wpa_admin` in the WiFi domain's row | the interface's schema; the manifest check with a seeded manifest |
| **WF18.** What the chip and the air send cannot grow the station's queue or table, or stop its scanning | the station's credit bounds `eapol`, `auth_frame` and `scan_result` indications; every other indication answers one request at most once; the BSS table holds at most `wifi_bss_max` records; the chip process ends every scan within `wifi_scan_ms`, 10 s | the station's mailbox growing while it waits for the holder; a scan without end that keeps the station from joining | the flood scenario with a stalled holder, seeded below |

## Concurrency and ordering

* **One owner per conversation.** The SDIO host owns the card's bus, the
  chip process the chip, the station the network state, the key holder
  the entries, each driver in the network domain its link. No two
  processes share state; they exchange messages.
* **The host serializes the card.** Lists run one at a time in arrival
  order, a list's steps back to back. EMMC2's process and the SDIO host
  run concurrently on separate controllers and share nothing at run
  time: the line is EMMC2's alone (WF11), so neither waits on the other.
* **The chip process orders what it sends.** Frames and requests from
  the station reach the bus in the order the station issued them, and
  the bus keeps data frames and requests' frames in one queue, so neither
  overtakes the other on the way to function 2; so
  message 4 is written to function 2 before the `wsec_key` request that
  follows it on the control channel, as brcmfmac waits for its pending
  EAPOL frames to reach the bus before it sends a key
  (`cfg80211.c:607`). Whether the firmware transmits a
  frame queued before a key request with the old key is the firmware's;
  W4's board test settles it ([Facts](#facts-this-design-does-not-have)).
* **A key request is answered before the next event.** The station
  performs a request to the key holder as a call, with a deadline of
  `wifi_holder_call_ms`, 2 s, and gives the answer, or `timeout` at
  the deadline, to the step before it takes anything else from its
  mailbox. So the join
  machine has no state that waits for the holder, and the exhaustive
  test explores no interleaving of a request with another event. The
  join machine takes `timeout` as `unavailable`; `ctl`'s `names`
  answers it with `etimedout` and `unavailable` with `eagain`. The
  chip's indications queue meanwhile, within the station's credit
  ([The seam](#the-seam-to-the-station)); the handshake's deadlines are
  longer than the call's.
* **One join, one exchange.** The station runs one join at a time and
  the holder keeps one exchange, replaced by the next `sae_commit`, so
  nothing of an ended join's exchange serves another.
* **Credits bound every queue.** The chip process sends the network
  domain frames only within the driver's credit and takes them only
  within its own; SDPCM's window bounds what it writes to the chip; the
  station's frames and requests wait in the chip process's mailbox, at
  most the handful the join machine has in flight; the station's credit
  bounds the indications the air or the firmware can repeat, and each
  other indication answers one request at most once; the chip process
  reads at most 32 frames a notice. A frame or indication that finds no
  credit is dropped and counted.
* **Timers belong to the station and the chip process**, as deadlines
  in their state, checked at each event; the cores take the time as an
  input and answer `next_deadline/1` ([design.md](design.md#drivers-and-dma),
  "Deadlines in state"), and the memory's holds are compared with it,
  never timed.

## Failure handling

| What fails | What notices | What survives | Recovery |
| --- | --- | --- | --- |
| No card answers CMD5: power, pins or a missing chip | `attach` answers `no_card` | everything else | the WiFi domain logs one line naming the unknown facts and ends; the domain service's restart intensity paces the retries, then holds each next start until it is due |
| A command times out or the card reports an error | the step's result | the attachment, until the client acts | the chip process ends, so the WiFi domain restarts and attaches afresh |
| A CMD53 runs slowly, up to its one deadline, 1 s from its issue | the SDIO host's poll | EMMC2 and its line, which never wait on the SDIO host | none needed; a deadline is a device error |
| The firmware fails its read-back, a bring-up wait runs out, the ROM or a file does not fit, the firmware refuses a CLM chunk, it does not start or stops answering control, or it raises its halt bit | `erx_bwfm_boot` and `erx_bwfm_chip`; the wait's bound, function 2's ready bit within 3 s first; a 2.5 s control deadline | the storage and network domains | the WiFi domain restarts, reloading the firmware |
| A frame from the chip fails a check | the core | everything | the frame is dropped and counted; a bad header ends the read-ahead |
| The firmware or the air floods EAPOL, SAE frames or scan results, or the station is held in a call to the holder | the chip process's credit; the BSS table's bound | the station, its queue at most the credit and a handful, and its join, which the access point's retransmissions complete | the excess is dropped and counted as `ind_dropped_scan_result` and `bss_dropped`; nothing waits on it |
| The firmware never ends a scan | the chip process's 10 s deadline | the radio | `scan_end` with `timeout` and the results found; the next choice runs |
| A handshake or SAE message fails a check | the core | the association, until its deadline | dropped and counted; a deadline or a deauthenticating check ends the join |
| A join ends before its port has stayed open `wifi_short_link` | the join machine, with the end's class | the other access points and networks | the memory holds the BSS, and after three ends of the `secret` class the SSID's secret; the station scans at once and joins the next candidate ([Failure memory](#failure-memory)) |
| A network's secret is wrong, or an impostor tests guesses of it | three joins ending in the `secret` class | every other network | the SSID's verdict is `{held, secret_failed, Until}`; one attempt when the hold ends, at most one an hour; a new secret, with `wlankey`'s `names`, ends the hold |
| A key install is refused | `set_keys_confirm` | the WiFi domain | the join ends: the station deauthenticates and deletes what it installed |
| The key holder answers `unavailable`, or not within `wifi_holder_call_ms` | the station | the configuration, open networks of a block, the station's marks, and a port already open, until its next rekey asks for a PTK | a join that needed the answer ends with the class `none`; the names the station reads before a choice are `unavailable`, so every protected network and every SSID no block names reads `keys_unavailable` and no open BSS is admitted but by a statement; the station asks `names` again before each choice; a `names` written to `ctl` keeps the names, holds and join it had and answers `eagain`, or `etimedout` at the deadline; `wlankey` reports `unavailable` |
| The holder cannot publish a change: a trial boot, or a store that fails | the publication's answer | the change in the holder's memory, for a mark | `set` and `forget` answer `unavailable`; a mark is recorded and answered `pending`, enforced, and written at the next change the holder publishes ([The SAE-only mark](#the-sae-only-mark)); a write renamed into place whose directory sync failed is taken, as the file now holds it, and `set` and `forget` answer `eio`, outcome unknown, its marks left `pending` |
| The holder restarts, the vault | the facet's answers | the entries and the `kept` marks, which are its file | the exchange in progress is lost with it: the join ends, and the next join starts a new one; a `pending` mark is lost, which the station logged as pending when it learned it |
| The SDIO host faults | `erx_sdio_sup`; the client's monitor of its attachment's proxy | EMMC2, `/data` and line 126, on which the host never signalled | restarted at most once per `sdio_host_hold_ms`, for as long as the storage domain runs; the attachment and its proxy end with it, so the chip process ends and the WiFi domain restarts, its `attach` answered `failed` until the next host registers, which it waits out with `erx_ladder`'s pause; a supervisor ended by a defect, a host whose start fails, leaves WiFi down until the storage domain's next start |
| The storage domain restarts | the attachment's monitor | the network domain | the WiFi domain ends with its attachment, and its restart waits for the storage domain's facet, as at boot |
| The WiFi domain restarts | the offer's monitor in the network domain | `genet0` and every connection on it; the networks' entries | `wlan0`'s link ends; the new chip process offers again once its firmware runs, and the station joins with an empty memory |
| The firmware does not answer the leave as the stack stops, or the SDIO host or the connection to the storage domain holds back one of its lists | `wifi_leave_ms`, 500 ms from `terminate/2`'s start | nothing of the stack, which is stopping | the chip process ends without the answer, `erx_sdio:run/4` killing the call it made; the access point keeps its hold and the next join is paced by the failure memory |
| The network domain restarts | the chip process's monitor of the driver | the association | the chip process offers again after `erx_ladder`'s pause until the network domain answers, with a new `Ref`, and sends the new link the port's state, `up` while the association's port is open |

Each failure ends at most the conversation it is part of, and the
recovery is a restart that exists already, the WiFi domain's, the
storage domain's or a link's, or the next choice.

## Refusals and error results

| Result | When |
| --- | --- |
| `sdio` `{error, no_card}` | no answer to CMD5, or a card with memory present |
| `sdio` `{error, busy}` | an attach while another client's attachment lives |
| `sdio` `{error, stale}` | a `run` whose `Ref` is not the living attachment's |
| `sdio` `{error, {I, {refused, steps}}, []}` | step `I` is the 65th: more than `sdio_steps_max` steps |
| `sdio` `{error, {I, {refused, bytes}}, []}` | step `I` takes the list's CMD53 data past `sdio_bytes_max`, 65,536 bytes |
| `sdio` `{error, {I, {refused, malformed}}, []}` | step `I` is no step's term, or names a function above 7, an address of 2^17 or more, a byte outside 0 to 255 or a mode other than `incr` and `fixed` |
| `sdio` `{error, {I, {refused, function}}, []}` | step `I` names a function the card lacks |
| `sdio` `{error, {I, {refused, length}}, []}` | step `I`'s CMD53 length fits neither byte mode, at most 512 bytes and the function's block size, nor block mode, a multiple of the function's block size within 511 blocks |
| `sdio` `{error, {I, {refused, block_size}}, []}` | step `I` sets a block size outside 1 to the smaller of 2,048 and the controller's largest block |
| `sdio` `{error, {I, {refused, register}}, []}` | step `I` writes function 0 other than by a CMD52 of `02h`, `04h` or `F0h` to `FFh` |
| `sdio` `{error, {I, {device, D}}, Results}`, `{error, {I, {card, Flags}}, Results}` | the controller's or the card's error at step `I` |
| `sdio` `{error, failed}` | no host is registered at `attach`, or the host or the attachment ended before it answered |
| `sdio` `{error, {0, needs_attach}, []}` | a list after a device error, before the next attach |
| the chip process's end at bring-up, named in its log line | `{wait, Name}` for a row of the waits' table ("Waits") past its bound; `{control_timeout, Name}`; `readback` for a firmware or NVRAM that reads back otherwise; `{nvram, too_large \| macaddr}` for an NVRAM text `erx_bwfm_nvram` refuses; `too_large` for files that do not fit the RAM; `{erom, Reason}` for a ROM `erx_bwfm_chip` refuses; `{firmware, short}` for a firmware without its first word, the reset vector; `{files, Name, Reason}` for a file the process cannot read; `{clmload, Chunk, Status, Read}` for a refused CLM chunk, with what `clmload_status` read; `{chip, Id, Rev}` for a chip that is not the 43455; `{control, Name, Status}` for a refused request the bring-up does not pass over, `up` among them; `{unsupported, Name, Value}` for an escan version or io type the chip process does not decode |
| `ether` `{error, busy}` | a second offer of a name whose link lives |
| `ether` `{error, badarg}` | an address that is not unicast or is zero ([The chip](#the-chip), "The address"), an MTU outside 1,280 to 1,500, a credit outside 1 to 256 |
| the key holder's `{error, full}` | a `set` for a new SSID at 16 entries |
| the key holder's `{error, no_secret \| sae_only \| no_pmk \| no_commit \| no_entry \| bad_element}` | an operation whose entry, mark or exchange does not allow it ([Credentials](#credentials)) |
| the key holder's `{error, unavailable}` | the holder not answering, a `set` or `forget` it cannot publish (a trial boot's change), a development file that cannot be read or replaced, or a random generator that gave no usable SAE values in a hundred draws |
| the key holder's `pending` mark | a `mark` it recorded and could not yet publish ([The SAE-only mark](#the-sae-only-mark)) |
| the key holder's refusal of a request | a field of the wrong length, a Rejected Groups list of an odd length, an AKM that is not one of the three, a `set` with neither secret; the facet ends the request with `badarg` |
| `wlankey`'s refusals | a passphrase outside 8 to 63 printable ASCII characters and not 64 hexadecimal digits, an SAE password outside 1 to 128 bytes, an identifier over 64 bytes, an SSID outside 1 to 32 bytes; and the holder's `full` and `unavailable`, printed with the SSID |
| `ctl` `einval` | a command that is not one of [the tree's](#control-and-inspection), `ssid` and `country` without a valid argument, a country other than two letters `A` to `Z`; and `country` when the firmware refuses it |
| `ctl` `enxio` | `scan` while the radio is down; `country` while it is down for `no_firmware`, which no country changes, and a `country` waiting for its start when the chip process reports no firmware |
| `ctl` `eagain` | `names` when the key holder answers `unavailable`, an absence that passes as the holder starts or unlocks; the names, holds and join stay as they were |
| `ctl` `ebusy` | `scan` while a join or a rekey is in progress; `country` while a start is in flight or the radio is up |
| `ctl` `etimedout` | `country` written before the chip has described itself, when it does not within `wifi_describe_ms`; `names` when the key holder does not answer within `wifi_holder_call_ms` |
| `ctl` `enotsup` | a command of [the tree's](#control-and-inspection) the build does not serve |
| a BSS's verdict at `/svc/wifi` | `unknown`, `{held, bss \| secret_failed, Until}`, and the refusals `not_wanted`, `no_secret`, `keys_unavailable`, `sae_only`, `no_sae_ext`, `no_h2e`, `pmf_required`, `pmf_unavailable`, `akm_unsupported`, `cipher_unsupported` and `not_open` |
| the station's reasons at `/svc/wifi` | `no_firmware`, `no_country`, `starting`, `country_refused`, `config {Line, Key}`, `config {Line, secret_in_file}`, `keys_unavailable`, and the last join's end: `connect {Status}`, `connect_timeout`, `sae {Status}`, `sae_confirm`, `sae_timeout`, `sae_rejected_group`, `connect_rsne`, `handshake {Check}`, `handshake_timeout`, `install_refused`, `disconnected {By, Reason}`, `short_link` |

A step that breaks more than one rule names the first in the check's
order: its shape, its CMD53 length, its block size, the ranges of the
commands it issues, its function, then the register it writes.

## Untrusted input

Every byte from the chip, the air through the chip, the configuration
file and the `ctl` commands is untrusted, and so is every request the
key holder takes from the WiFi domain or a session. Each parser is a
pure core with
checked lengths and offsets and lands with its fuzz target, built for
the host:

| Parser | Input | Fuzz target |
| --- | --- | --- |
| `erx_sdio_card` | R4, R5 and R6 responses | `fuzz_sdio_card` |
| `erx_sdio` | a request list, at the host | `fuzz_sdio_request` |
| `erx_bwfm_chip` | the enumeration ROM's block and the ARM core's capability and bank words | `fuzz_bwfm_chip` |
| `erx_bwfm_nvram` | the NVRAM text, a pinned third-party file | `fuzz_bwfm_nvram` |
| `erx_bwfm_sdpcm` | function 2's headers, read-ahead and glom | `fuzz_bwfm_sdpcm` |
| `erx_bwfm_bcdc` | control replies, the string and word-list answers of `ver`, `clmver` and `cap` among them, and data headers | `fuzz_bwfm_bcdc` |
| `erx_bwfm_event` | event frames, their data included | `fuzz_bwfm_event` |
| `erx_bwfm_bss` | escan results: the results header and each BSS record | `fuzz_bwfm_bss` |
| `erx_bwfm_rsn` | the answers to `assoc_info` and `assoc_req_ies`: the request's length and its elements | `fuzz_bwfm_rsn` |
| `erx_wifi_elements` | every information element, of a BSS record and of what `ifconfig` reads from `/svc/wifi` | `fuzz_wifi_elements` |
| `erx_wpa_key` | EAPOL-Key frames and key data elements | `fuzz_wpa_key` |
| `erx_sae` | SAE commit and confirm bodies | `fuzz_sae` |
| `crypto`'s `sae.c`, under `sae_pt/3`, `sae_commit/5` and `sae_key/5` | the arguments the NIF passes it unread: hashed values, scalars and points, the peer's commit among them | `crypto_sae` |
| `erx_wpa_conf` | `wpa_supplicant.conf` | `fuzz_wpa_conf` |
| `erx_wifi_fs` | `ctl` commands | `fuzz_wifi_ctl` |
| `erx_wpa_holder` | the requests of `wpa_key` and `wpa_admin`, at the holder; a development build's `keys` file | `fuzz_wpa_holder` |
| `erx_ether_message` | the `ether` messages, at the driver and at the lender | `fuzz_ether` |

Every layout they read is declared once: `abi/formats/sdio.txt` (the
CMD52 and CMD53 fields, R4 and R5, the CCCR and FBR offsets and which
a client writes), `abi/formats/bwfm.txt` (function 1's registers, the
SDIO core's and the backplane's registers the bring-up reads and writes,
the enumeration ROM's descriptors and `bwfm_erom_bytes`, `bwfm_nvram_bytes`, the CR4's
capability and bank fields, the `clmload` header and its flags, SDPCM's
headers, BCDC's, the
event message, the BSS record and the escan results' header, the escan, country, join
and key structures, the event statuses, the scan's dwell-time commands, the
management-frame and authentication-status structures, the event
numbers, and the chip's deadlines), `abi/formats/wifi.txt` (the chip
process's waits and pauses and `wifi_ether_credit`; the scan's
deadline `wifi_scan_ms`, 10,000; the lifecycle's `wifi_scan_min`, 1,000,
and `wifi_scan_max`, 60,000; `wifi_bss_max`, 64; `wifi_ind_credit`,
32, the bound on a scan's SSIDs being `wifi_networks_max`; the station's bound for answering
a `scan`, `wifi_scan_answer_ms`, 12,000; the key holder's call deadline,
`wifi_holder_call_ms`, 2,000; and the leave's deadline as the
stack stops, `wifi_leave_ms`, 500),
`abi/formats/ieee80211.txt` (element ids, RSN and RSNXE
fields, suite selectors, the AKM table, EAPOL-Key frames and KDEs, the
Transition Disable KDE and its bits, status and reason codes, SAE's
elements) and `abi/formats/wpa_keys.txt` (the development holder's
file). The generators produce the Erlang records and binary patterns,
and their fuzz seeds.

An SSID, a firmware version string and a `cap` string are text from an
untrusted source: they reach `/svc/wifi`, the log and the console only
through each sink's escaping function, and `ifconfig` writes an SSID
FreeBSD's way, as hexadecimal unless every byte is printable ASCII.

## Security

**Authority.** The WiFi domain holds the card's I/O through one facet,
the right to lend one named link, a read-only view of its own
configuration tree, the station's facet of the key holder, and its own
tree. It holds no device, register, line or DMA memory, no grant of the
network but its medium, and no facet that gives or forgets a secret. It
reaches no other file of the data partition and can write neither its
own configuration nor the holder's entries. The storage domain's SDIO
host parses only fixed-size responses and status words, refuses any
write to the registers its own state depends on, so its client cannot
desynchronize the bus, and never enables the controller's signal, so
its client cannot reach the shared line. The network domain sees frames
within credits and checks their sizes as for every medium.

**What a break of the WiFi domain gives.** Whoever breaks its parsers
from the air has what a radio attacker near the board already has, the
medium; the card's registers, which a hostile firmware already has; the
keys of the association in progress; and `wpa_key`, for as long as the
break lasts. With the facet it joins the saved networks as the station
would. It does not leave with a PMK or a PT, but it can leave with
PTKs: for a PSK network a PTK, with the nonces and addresses it was
asked for, is an offline test of the passphrase, as an eavesdropper's
recording of a WPA2 handshake is, so a break can test guesses of a PSK
network's passphrase at its own speed, after it has ended and wherever
it has taken them. A strong passphrase stays unknown; a weak one does
not, under PSK, as under every WPA2 station. For SAE the facet answers
no such test: the KCK of an exchange depends on `rand`, which the
holder keeps, so each SAE exchange the break drives tests one guess, as
each exchange on the air does. A restart of the domain, which reloads
the firmware, ends the use of the facet. The break cannot give the
holder a network, replace a secret or forget one: `wpa_key` has no
operation for it, so nothing of the break's choosing outlives it. It
can mark a network SAE-only, which costs availability on a network
that still serves WPA2 until an administrator forgets and gives the
secret again, and no passphrase passes through it, since `wlankey`
derives in the administrator's session. A key facet is an oracle for
its purpose's protocol role, as the vault's SSH and TLS facets are
([design-system.md](design-system.md#security)); what the purpose adds
to the vault is its arithmetic and three checked values of
the air's choosing, the peer's scalar, element and Rejected Groups
list, inside the boundary of every principal's keys.

**Where the secrets live.** A passphrase is typed into root's session
and stays there: `wlankey` derives the PMK and the two hashed values in
the session and sends those, through the system domain's facet, to the
holder, which makes PT and keeps the entry. From then on a secret
leaves the holder only as the protocol's values: a commit, an
exchange's KCK, a PTK. The keys the station installs, the TK, the GTK
and the IGTK, go to the chip as the bytes of `wsec_key`'s CMD53 writes,
so the storage domain's SDIO host has them in its messages and memory
while a list carries them, and the firmware keeps them. The system
domain and the vault are inside every machine secret's boundary
already, and the storage domain inside the data partition's. Within
the WiFi domain:

| Secret | Held by | Dropped |
| --- | --- | --- |
| SAE's KCK | the join's exchange | once the peer's confirm is checked |
| the pending PTK and the installed PTK, GTK and IGTK | the key slots | when the join ends, with the chip's keys |
| the TK, GTK and IGTK as `wsec_key` bytes | the chip process, until the request's list has run | when the list has run |

No passphrase, PMK, PT, `rand`, `mask`, PWE or K is in the table: the
passphrase is the session's, the others the holder's. A development
build's holder is a process of the WiFi domain, which then holds all
but the passphrase; that is the residual below. In the session, the
passphrase is held by `wlankey` from the tty's read until its request
is sent.

Dropping is not erasing. Erlang has no way to clear a term: a dropped
binary's bytes stay in the domain's memory until the collector or the
allocator reuses it, as for every term of the SSH domain
([design-ssh.md](design-ssh.md#edits-to-otps-ssh)). So the table bounds
how long a secret is reachable from the domain's processes, not how
long its bytes stay in memory.

**What diagnostics carry.** Two rules keep secrets out of what the
domain reports, each by construction rather than by a list of secret
fields:

* **Reports carry no term.** Every process of the WiFi domain is a
  `proc_lib` process, as OTP's behaviours are, so every report its end
  makes is a logger event of OTP's domain. The domain takes the
  report filter, `erx_report`, at boot
  ([design-log.md](design-log.md#reports-carry-no-term)), which rewrites
  every event of OTP's domain to names, classes and arities and drops
  every other term. So no report carries a term a process held,
  whichever process held it and whatever raised.
  The station's `/svc/wifi` paths and its own log lines are built from named
  fields, none of them a secret. `sys:get_status/1` returns a process's
  state whole, but only to a caller in the WiFi domain: from another
  domain every `sys` call times out
  ([design-domains.md](design-domains.md#operations-on-another-process)).
* **Dumps omit the holders.** The station, the chip process and a
  development build's key holder each set
  `process_flag(sensitive, true)` at their start, so a crash dump of the
  domain leaves out their stacks, messages and dictionaries, through
  which every term they hold is reached
  (`otp/erts/preloaded/src/erlang.erl:8285-8305`;
  `otp/erts/emulator/beam/erl_process_dump.c:233`, which skips such a
  process's section whole), and no trace reaches them. The domain keeps
  its crash area and its fault records as every configured domain does;
  it does not take `ERX_DOM_SECRET`, which is the vault's alone and comes
  with the sealing page
  ([design-system.md](design-system.md#the-domain-library), the
  record's `flags`). A fault record's registers may hold bytes of a key
  in use at the fault. A development build's full crash record of the
  system domain may hold a `set`'s PMK or hashed values in transit, as
  it may hold a passphrase typed at a login
  ([design-system.md](design-system.md#risks-and-open-questions)).
  `wlankey`, a session's command, sets the same flag for the moment it
  holds the passphrase.

**The firmware** is a non-free binary run by the chip, hostile input like
any device's: it reaches the host only through the parsers above, and an
SDIO card has no path to host memory. The host's bounds checks keep a
hostile firmware from corrupting the host; they cannot make it encrypt,
decrypt or check frames correctly. A firmware holding the installed keys
can disclose or forge traffic under them, and CCMP and BIP are only as
sound as the firmware that runs them.

**Residuals,** each recorded in [docs/track](track):

* **SAE's key sum branches on a password guess.** OpenSSL's P-256 point
  addition doubles instead when its two inputs are the same finite
  point (`ecp_nistz256-armv8.pl`, `.Ladd_double`), a branch that takes
  different time. `sae_key/5` adds the peer's element to the peer's
  scalar times PWE, so a peer that sends as its element its scalar
  times a guessed password's PWE makes the sum take the branch exactly
  when the guess is right, and can tell from the time. It learns
  nothing more than the protocol tells it: the other side sends its
  confirm once it has the peer's commit, and a peer that knows the
  guessed PWE checks that confirm offline, one guess per exchange
  either way. Low: it is the one place `sae.c`'s arithmetic is not
  constant-time, and an addition with no exceptional case, a complete
  formula over the field routines `sae.c` already calls, closes it.
* **The development key holder contains and seals nothing.** Before the
  release placement, the holder is a process of the WiFi domain and
  the PMKs and PTs sit unsealed in its `keys` file on the data
  partition: a break of the WiFi domain, a session that holds the data
  partition's tree and a copy of the medium each read them, and a break
  of the WiFi domain can write the file, so enroll a network, and lose
  a `pending` mark with the domain's restart. No passphrase enters the
  domain even so. The release placement closes it; it blocks release,
  and the release manifest check refuses a `wifi` row without `wpa_key`
  or with `wpa_admin`.
* **Regulatory.** The chip enforces the CLM blob's rules for the country
  it is given; a wrong country is a legal question, not a crash.

## Facts this design does not have

These facts live only in GPL sources (the board's device tree and
Linux's SDIO and controller drivers) or only on the board. The GPL ones
are settled by the clean-room facts record
[research-wifi-pi4.md](research-wifi-pi4.md), written by a separate
agent from Linux v7.3.4 and cited here by fact number; the design's
other values come from FreeBSD, OpenBSD, brcmfmac's ISC sources and the
published specifications ([Sources](#sources)). The board probe settles
the rest. The design depends on one board fact, that the firmware leaves
`WL_REG_ON` on (F2), and adds no mechanism for it; it works whichever
way the others fall. W0 fails safely, with `no_card` and a log line
naming this list, when one is against it.

| Fact | Where it lies | What the design does with it |
| --- | --- | --- |
| **F1.** Whether GPIO 34 to 39 are in ALT3 when the firmware starts the kernel | settled by the board: they are inputs, GPFSEL3 reading `0x00000fc0` (fields 12 to 29 zero) at every boot of four runs ([research-bluetooth-pi4.md](research-bluetooth-pi4.md#2026-11-23-the-firmware-leaves-uart0s-flow-control-pins-unset)); the tree gives the slot GPIO 34 to 39 in ALT3, the clock on 34 with no pull and 35 to 39 pulled up, and says nothing of their state at handover (fact 33) | so the slot's pins are set as UART0's are: on-board rows of the board's pin table, with the pulls the tree states, which the system domain's pin driver sets at its start, before the WiFi domain exists ([design-pinctrl.md](design-pinctrl.md#at-start)). The root's boot write, the implementation that driver replaces, sets their functions and those pulls; with the functions alone the card already came up at 4 bits on the board (`~/erxos-scratch/logs-w0/step6f/console.log`:277, 336), and with the pulls written and read back as well it comes up the same: `on-board pins set: 10 rows`, `card up, 4-bit bus at 20833374 Hz`, `CYW43455 rev 6`, while USB (`disk0`), Bluetooth over UART0, whose rows keep their pulls, and the CPU clock (`arm: 1500`) come up as before (`~/erxos-scratch/logs-w0/step6j/board/console.txt`:292, 351, 352, 329, 362, 304; console.log SHA-256 b56ea80f19f759c9...). A `gpio=` line is suspect for them: the firmware leaves UART0's GPIO 30 and 31 inputs whatever such a line asks ([research-bluetooth-pi4.md](research-bluetooth-pi4.md#2026-11-23-the-firmware-leaves-uart0s-flow-control-pins-unset)) |
| **F2.** `WL_REG_ON`: its line, polarity, power sequence and state at handover | the facts record for all but the state (facts 1 to 5): a line of the firmware's GPIO expander, not a SoC pin, and active-low, so the chip runs while the line is high. The state at handover is not in the tree (fact 7); settled by the board: high. With nothing in erXos touching the expander, the chip answers CMD5, the card comes up and the chip names itself, `CYW43455 rev 6`, on the 2026-12-03 run (`~/erxos-scratch/logs-w0/step6f/console.log`:336-337) | No domain reaches the expander (PL2), so nothing in erXos powers the chip: the design depends on the firmware leaving `WL_REG_ON` high at handover, as it does. Were it low, the chip would answer no CMD5 and W0 would fail with `no_card`; the design adds no access to the firmware's mailbox or the expander, implicit or otherwise; how the chip gets power returns to the architecture as a decision of its own, taken before anything is built for it |
| **F3.** A host-wake out-of-band interrupt line | settled by the facts record: there is none (facts 9 and 10) | none is used: the SDIO host polls the card's in-band interrupt |
| **F4.** The legacy controller's base clock | the board shows the base-clock field of `capabilities` zero after the reset for all (the SDIO host's base-clock line), as FreeBSD and Linux treating the controller's capabilities as missing implies (fact 20); the tree names the clock manager's EMMC clock with no rate, which the firmware sets, and Linux takes the rate from its clock framework (facts 21 and 34); the firmware names that clock EMMC, id 1, and gives its configured rate to `get_clock_rate`, `0x00030002`, and its measured rate, which falls while the firmware throttles, to `0x00030047` (the firmware wiki's "Mailbox property interface", lines 235-255, 298-310 and 363-375) | as EMMC2's, through the one function: the field, read and logged at each attach, gives none, so the rate is the platform record's `clock` for the unit's entry, which the `brcm,bcm2835-sdhci` row of the device kinds, marked clocked, carries, and which the root writes at boot from the firmware's answer to the controller's clock row ([design-board-sensors.md](design-board-sensors.md#device-clocks)); with no clock the SDIO host refuses to attach (`no_base_clock`). The root asks the configured rate, as FreeBSD does (`bcm2835_sdhci.c:244`): a measured base taken while the firmware throttles under-reports the rate and lets the divider overclock the card once the clock is restored, and the choice assumes throttling only lowers the clock below its configured rate (unverified for EMMC); Linux reads the clock manager's registers instead, which are undocumented (the clean-room record `sources-gpl-facts/linux-pi-sdhci-clock-v6.19.14/FACTS.md`, facts 1, 6, 12 and 18). The Pi 4's firmware answers id 1 with 250,000,000 Hz configured and 250,000,496 Hz measured (firmware of 2026-09-14, `a8698392`): from the configured base the 25 MHz rule divides by 10, to 25,000,000 Hz, where from the measured one it would divide by 12, to 20,833,374 Hz. The board confirms the configured base: the SDIO host logs the record's clock as 250,000,000 Hz and then `card up, 4-bit bus at 25000000 Hz` (`~/erxos-history/board/2026-12-04-wifi-w1/console-boot1-wifi-w0.log`, lines 338-339, commit `f1e3057`). Unverified is whether `config.txt` or an over-temperature or under-voltage change of the feeding PLL moves the clock after the root asks, once per boot; a refused or zero answer leaves no clock and the attach refused |
| **F5.** The bus width and maximum clock the tree gives the slot | settled by the facts record: 4 bits, limited by the controller's base clock (facts 12 to 15) | 4 bits at 25 MHz, which every full-speed SDIO card supports, after identification at 400 kHz; 50 MHz waits for [Performance](#performance) |
| **F6.** Quirks of Linux's driver for this controller, beyond FreeBSD's and OpenBSD's | settled by the facts record: none beyond them (facts 16 to 23) | [The legacy controller's record](#the-legacy-controllers-record) carries them; the spacing stays 6 us after every non-data write |
| **F7.** Byte-mode CMD53 limits and delays after function enable | settled by the facts record (facts 24 to 30) | byte mode within 512 bytes and the function's block size, as [The `sdio` interface](#the-sdio-interface) has it; the chip process's waits and their bounds ([The chip](#the-chip), "Waits") |
| **F8.** Whether the Pi's firmware build offers `sae_ext` and the events 187 to 190, and `mfp`, and whether its external authentication and PMF work | the offer settled by the board: the pinned 7.45.286 build's `cap` names `sae_ext` and `mfp`, and `mfp` is answered; the events 187 to 190 are not shown by `cap`, and the exchange and PMF wait for W5, on the board. Whether `auth` 3 with `wpa_auth` SAE (0x40000) raises event 187 is UNVERIFIED and needs a WPA3 network, as is whether the transmit-status events 189 and 190 echo the nonzero packet id the host chose in `mgmt_frame`, since brcmfmac always sends and matches 0 (`cyw/core.c:126, 158, 338`); a firmware that answers another id leaves every frame without its `auth_tx`, and SAE then rests on its own deadlines and retransmissions: against an open BSS the firmware raises `pmkid_cache` (21) and `prune` (23) reason 8 and fails `set_ssid` within 56 ms, with no 187 (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)) | without them SAE networks are not candidates and WPA3 is reported unsupported; another licensed Cypress build is looked for before anything else ([SAE](#sae-and-protected-management-frames)) |
| **F9.** Whether the firmware sends message 4 before applying a key requested after it | W4 on the board | the chip process keeps the order; if the firmware does not, the station waits for message 4's transmission before installing, a change to the station alone |
| **F10.** What the firmware does with no country set, which country its CLM blob then applies, and whether `country` set while its interface is down takes effect | the board: with the pinned firmware and CLM blob the variable reads `{"US", 0, "US"}` before any set, a `country` set while the interface is down answers status 0, and the code reads back after `up` as it was set; a get answers the whole 20-byte buffer it was asked with, the value at its start (`~/erxos-history/board/2026-12-04-wifi-w2-probe/` (README and `console-probe-boot.log`, history commit `b62acc0`)); a set while down takes effect: with `JP` set while down the scans heard no BSS on channel 153, where seven had answered under `US`, while those on 36, 100 and 116 stayed (`~/erxos-history/pi4/2026-12-04-wifi-scan/`, `scan-table-US.txt` and `scan-table-JP.txt`, history commit `87b13c0`) | nothing transmits until a country is configured; the order is `country`, then `up`, with no scan or join before the country, and a refused `country` is followed by `down` before `{start_refused, Status}`, so the interface is down again when the station hears it |
| **F11.** How a wrong PSK shows on this firmware: no message 3 until the deadline, or a deauthentication, and with which reason | W4 on the board, under the test access point's `wpa2-wrong` profile | both end the join in `keys` after message 2, the `secret` class either way ([Joining](#joining)); the reason at `/svc/wifi` is whichever the board shows |
| **F12.** Whether a message 1 can reach the host before the event that confirms the association | Seen under Linux's driver on this firmware: message 1 reached wpa_supplicant 10 to 85 ms before the association event in all six PSK and H2E joins of the 2026-12-08 recordings (`~/erxos-history/pi4/2026-12-08-wifi-reference/`, `sequences.txt`), and iwd and Fuchsia each keep one early EAPOL frame for this order (iwd fact 41; `state/mod.rs:124-126`). UNVERIFIED on erXos's own path: needs WPA2 (W4 on the board) | nothing turns on it: a protected join's reads of `assoc_info` and `assoc_req_ies` before the confirmation let a message 1 arrive first whatever the firmware's order, so the chip process holds the newest early frame and sends it right after the confirmation ([The seam](#the-seam-to-the-station), "An early EAPOL frame"); the board records the order and the access point's interval between retransmissions of message 1 |
| **F13.** Whether the firmware scans while associated | settled by the board: an escan while associated with an open network is answered status 0, its partial events (status 8) carry results and its end event (status 0) the sync id, as when unassociated (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)) | a scan runs while the port is open; if the firmware refuses one, `scan` fails with `ebusy` there as it does during a join |
| **F14.** Whether the firmware puts an RSNXE in its association request, given one in the association request's element list or of its own | W5 on the board, from `connect_confirm`'s `Sent` under the `wpa3` profile; brcmfmac hands the firmware the RSN element through `wpaie` and only vendor-specific elements through that list (`cfg80211.c:2491-2495, 4908`) | message 2 repeats `Sent`, so the station agrees with the access point either way; if the firmware sends none, an SAE join's association request carries no RSNXE, and whether the access point then accepts hash-to-element is part of W5's probe |
| **F15.** Whether the legacy controller's card-detect input shows the soldered-on chip | not in the tree: the slot is non-removable with no card-detect line (fact 8), and Linux drives the controller with its card detection marked broken (fact 19) | nothing depends on it: the attach sets the card-detect test bits before bus power, as EMMC2's start does ([design-storage.md](design-storage.md#the-sd-host-controller), step 3), so the controller keeps bus power, which it clears when it sees no card (SD Host Controller 4.20, 2.2.12, p.63), whichever way the input reads; on the board the attach brings the card up so, the input itself unread (`~/erxos-scratch/logs-w0/step6f/console.log`:336) |
| **F16.** The legacy controller's Host Controller version | settled by the board: the specification code of its Host Controller Version register reads 2, version 3.00 (Host Controller 2.3.16, p.138), on every attach of the 2026-12-03 run (the SDIO host's base-clock line, `~/erxos-scratch/logs-w0/step6d/console.txt`:352, 368, 382) | the divider takes the 10-bit mode, as for EMMC2: 249,987,312 Hz to 400 kHz by 626 gives 399,340 Hz, the identification clock the same run's stop line names (:353) |
| **F17.** Whether `cur_etheraddr` answers an address of the board's own or the NVRAM text's `macaddr`, which is the same on every Pi | settled by the board: the board's own, the Pi's Ethernet address with its last octet one higher, not the NVRAM text's, so `wlan0`'s address is the chip's and stable across starts; neither the tree nor the firmware's wiki says, and the board's WiFi node carries no address (fact 9). The firmware's board MAC address, tag `0x00010003` of its mailbox (the firmware wiki's "Mailbox property interface", lines 80-87), is the board's own address, which no domain but the root reaches | an answer that could be the board's own is `wlan0`'s address, marked `chip`; the NVRAM's, Broadcom's default, zero or a group address is replaced by a random one at each start of the domain, marked `random` ([The chip](#the-chip), "The address"), so no two Pis use the address they all share, and two random addresses meet only by chance. A stable address in that case is [open](#open-decisions) |
| **F18.** Which SDIO device id the chip's CIS reports, 4345 or 43455's | the board; the facts record names the ids and not their values (its open questions), and the host reads no CIS | nothing: the watermark is 8 under either id, the value both drivers write for a chip without brcmfmac's 43455 case ([Context](#what-a-fullmac-chip-leaves-to-the-host), step 3). brcmfmac's `0x60` with the message-busy control is a tuning of the receive path for that one id, and waits for [Performance](#performance)'s measurements |
| **F19.** The escan's forms on the pinned firmware: what `scan_ver` answers, the io type `BWFM_C_GET_VERSION` answers, the `version` of each BSS record (`bwfmreg.h:346-376`), and whether the escan's end events carry the results header with its sync id | settled by the board for all but the abort: `scan_ver` is refused, status -23, so the escan's parameters are version 0's, 72 bytes, which the firmware takes; the io type is 2, 802.11ac, whose chanspecs the records carry (among them `0x1001`, channel 1 at 20 MHz in 2.4 GHz, and `0xe02a`, `0xe06a` and `0xe19b`, 80 MHz blocks of 5 GHz centred on 42, 106 and 155); each partial event, status 8, carries the results header (`buflen` the event's data length, `version` 109, the sync id, `bss_count` 1) and one BSS record of version 109 whose length is the rest of the data; the success event, status 0, carries the header alone, with the sync id and `bss_count` 0. Two records had `ctl_ch` 0 (`~/erxos-history/board/2026-12-04-wifi-w2-probe/` (README and `console-probe-boot.log`, history commit `b62acc0`)). No abort was seen | the chip process decodes these forms and ends the bring-up on any other ([The chip](#the-chip), "The scan's forms"); a BSS record of a version other than 109 is dropped as `bss_version`; the channel comes from the chanspec, never `ctl_ch`; an end event ends only the scan whose sync id it carries; an abort event without the kept sync id is dropped as `unexpected_event`, and the scan then ends at its `timeout`, which costs that scan and no more |
| **F20.** Whether the firmware, refusing a `country` while its interface is up, keeps the country it had | W3 on the board | `country CC` fails with `ebusy` while the radio is up ([The country](#the-country)), so a refused change never leaves the radio on a country nobody knows; a change while up, if one is ever needed, is a radio restart: down, `country`, up |
| **F21.** Whether the pinned firmware takes `join` with extended parameters | settled by the board: `join` answers status 0 both in the 72-byte form with every scan time -1 and in brcmfmac's 70-byte form with 16 probes and 320/400 ms dwell, and the firmware joins on it; the open network's settings `wpaie` (empty), `wpa_auth` 0, `wsec` 0, `auth` 0 and `mfp` 0 each answer status 0 in that order (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)) | `join` only: a refusal fails the connect, and there is no `BWFM_C_SET_SSID` fallback, so a firmware that refuses `join` reopens that choice rather than taking a path no test reaches |
| **F22.** The events of an open join and of a failed one (an SSID absent, a BSSID that refuses): their order, statuses, reasons and flags | settled by the board for an open network: a join that succeeds raises `auth` (3) status 0, the association response's elements (event 88), `assoc` (7) status 0, `link` (16) with flags 0x0001, two action frames from the AP (59, 75), event 1 (JOIN) status 0, and `set_ssid` (0) status 0 last, with the BSS's address and the SSID as data; the request's elements (event 87) come just before the successful `auth`. A BSS that does not answer authentication gives `auth` status 2 (timeout) about 0.8 s after `join`, then `set_ssid` status 1 whose address is zero or stale bytes; a join by SSID alone instead tries another BSS of the SSID after such a timeout and can still succeed. A BSSID no BSS has: `set_ssid` status 3 (no networks) after 79 ms, no `auth`. A protected BSS that still holds the station's association from before a restart without leaving: `auth` status 2, or `auth` status 1 with reason 30, then `set_ssid` status 1 (`~/erxos-history/board/2026-12-07-wifi-boot/`, boots 4 and 5); whether event 88 then carries the refusal's comeback time is unverified. An absent SSID: `set_ssid` status 3 after 2.8 s. No `reason` was non-zero and no flag but `link`'s was set. A BSSID the AP's MAC filter refuses was not tried (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)) | `set_ssid` success confirms and its failure, or `link` with `no_networks`, fails ([The seam](#the-seam-to-the-station)); the board shows the order before the chip process encodes it |
| **F23.** The events an access point's deauthentication, its power-off and the station's own `BWFM_C_DISASSOC` raise, and the address each carries | settled by the board for the station's own: `BWFM_C_DISASSOC` with an empty buffer answers status 0 and raises `disassoc` (11) status 0 reason 8 and `link` (16) without the link flag, reason 2, each with the BSS's address, before or after the answer (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)); the AP's deauthentication and power-off are UNVERIFIED (not tried: the probe had no access to the AP) | the four ending events of the seam; whether the station's own disassociation raises one decides only that `leave` neither waits for it nor counts it twice |
| **F24.** The data channel's BCDC header on receive (flags, priority, data offset) and what transmit needs | settled by the board: every received frame's header is `20 00 00 00`, flags 0x20 (version 2, no checksum bits), priority 0, interface 0, data offset 0, the Ethernet frame right behind it (ethertypes 0x0800 and 0x0806 seen); transmit needs `erx_bwfm_bcdc:data_header/1` in an SDPCM data-channel frame and nothing else: a DHCPDISCOVER sent so drew an OFFER and the REQUEST an ACK (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)) | the data path reads frames behind `erx_bwfm_bcdc`'s header; the board shows what transmit needs and the first DHCP exchange passing |
| **F25.** Whether EAPOL arrives as data of ethertype `0x888e`, as event 25, or both, with `sup_wpa` refused | UNVERIFIED: needs WPA2 (W4 on the board; the open-network probe has no EAPOL) | the seam's `eapol` indication is the data frame, and the station's mask leaves event 25 out; a board probe that sets every mask bit, as the W3 probe did, shows whether it also comes |
| **F27.** The forms of a WPA2 join's settings, keys and association reads on the pinned firmware, each UNVERIFIED until the board shows it: (a) that the security variables take effect set in OpenBSD's order, `wpaie`, `wpa_auth`, `wsec`, `auth`, `mfp`, where brcmfmac sets `auth` before `wsec` and `wpa_auth` twice, around `mfp` (`cfg80211.c:2520-2539, 2295-2299`); (b) that `iv_initialized` with a zero counter is taken for the pairwise key, for which brcmfmac sets the flag only when given a six-byte counter (`cfg80211.c:2919-2934`); (c) that a zero-length key at index 0 with the primary flag deletes the pairwise key and GTK id 0, or which of them; (d) that `assoc_req_ies` answers the request's elements alone, without its fixed fields, and `assoc_info`'s `req_len` counts those bytes, as brcmfmac hands them on as elements (`cfg80211.c:6514-6531`); (e) that each `wsec_key` is answered once, status 0 when the key is taken; (f) that an empty `wpaie` clears the element an earlier join set, which OpenBSD never sends (`bwfm.c:1995-2005`); (g) for W5, that the IGTK at index 4 or 5 under AES-CCM with the primary flag, as brcmfmac installs it (`cfg80211.c:2958-2962`), protects management frames | (d) settled by the board, against its statement: `assoc_req_ies` answers the request's elements alone, from the SSID element on, but `assoc_info`'s `req_len` counts the request's four bytes of fixed fields too (130 and 114 beside event 87's 126 and 110 bytes of elements; `resp_len` likewise counts the response's six, 200 and 199 beside event 88's 194 and 193), so the request's elements are `req_len` - 4 bytes of the answer; (a) holds for an open join, whose five variables in that order each answer status 0 before a join that succeeds (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)); the rest UNVERIFIED: needs WPA2 (W4 on the board), (g) W5 | `erx_bwfm_rsn` encodes each as stated, and (d) as the board settled it: the request's elements are `req_len` less `bwfm_assoc_req_fixed`, 4, bytes of `assoc_req_ies`, so its trailing bytes are never read as elements; a `connect` whose association reads fail its checks fails, and a `wsec_key` refused answers its install `refused`; a form the board contradicts is a change to `erx_bwfm_rsn` alone |
| **F28.** The forms of a join's request and end on the pinned firmware, each UNVERIFIED until the board shows it: (a) that `join` takes the whole 72 bytes of its extended parameters, as OpenBSD sends them (`bwfm.c:2053`), where brcmfmac stops after the one chanspec, at 70 (`cfg80211.c:2591-2594`); (b) that brcmfmac's dwell times for a join given its channel, 320 ms active, 400 ms passive and 16 probes, suit the pinned firmware, where OpenBSD, giving no channel, leaves them to the firmware (`bwfm.c:2048-2052`); (c) that a 20 MHz chanspec of the control channel finds a BSS of 40 or 80 MHz, where brcmfmac gives the chanspec of the BSS's whole width; (d) that `deauth_ind` and `disassoc_ind` are the access point's and `deauth` and `link` the firmware's, the `By` of `disconnected`; (e) that `BWFM_C_DISASSOC` takes brcmfmac's scb_val, the reason and the BSS's address (`cfg80211.c:2701-2704`), where OpenBSD sends nothing (`bwfm.c:2965`); (f) that `assoc_info` and `assoc_req_ies` each answer within a read of `bwfm_assoc_info_max` bytes, as brcmfmac reads them (`cfg80211.c:6494-6531`) | W3 on the board, (f) W4 | `erx_bwfm_mlme` encodes each as stated; a form the board contradicts is a change to `erx_bwfm_mlme` and bwfm.txt alone |
| **F26.** Join time, from `join` to the confirmation, and the DHCP lease's time, against the 10 s connect deadline | settled by the board for an open network: 281 ms from `join` with the BSS's address and channel to `set_ssid` success, 2.8 s and 3.5 s by SSID alone; DHCPDISCOVER to ACK 35 to 138 ms (`~/erxos-history/pi4/2026-12-05-wifi-w3-probe/` (README and `run1`-`run3`, history commit `6bf17ff`)) | `wifi_connect_ms` stays 10 s unless the board shows a join near it |
| **F29.** The data channel's BCDC header as the pinned firmware writes it on a received frame (version 2 in its flags, the priority, a data offset of zero words) and the header a transmitted frame needs (version 2, priority 0, no checksum flags, interface 0, as OpenBSD writes it, `if_bwfm_sdio.c:1178-1182`), and whether the first DHCP frame of an open join passes, each UNVERIFIED until the board shows it | W3 on the board (probe B5) | `erx_bwfm_bcdc:data/1` honours any data offset that fits the frame and refuses one past it as `bcdc_data_offset`; a header the firmware refuses for transmit changes only `data_header/1` |

Drive strength, block sizes and save-and-restore are settled by
brcmfmac's ISC sources, and function 2's watermark by the value both
drivers share ([Context](#what-a-fullmac-chip-leaves-to-the-host)).

## Performance

**A data frame.** A received frame is copied once into the WiFi domain,
in the storage domain's answer to the list that read it; `erx_bwfm_bus`
takes it behind its SDPCM and BCDC headers as a sub-binary of that
answer, with one exception: a frame read in two steps, its header first
or past a block and not a whole number of them, is joined into one
binary, one copy in the WiFi domain. The pass's frames for the network
domain go in one `frames` message, its one copy into that domain, and
an EAPOL frame goes to the station in its own message, a reference
within the domain. A sent frame is copied once into the WiFi domain, in
the driver's message; its BCDC header is an iolist beside it, and
`erx_bwfm_sdpcm` builds the one binary the SDIO write step takes,
headers, frame and padding, a copy in the WiFi domain; the list carries
it to the storage domain, its one copy out, and the pass's frames go in
one list. Each link's frames return their credit in one message a list.
The least for a received frame is one copy fewer if the chip process
ran in the network domain ([Alternatives considered](#alternatives-considered)); for a sent
frame, the SDPCM copy moves to the storage domain if the `sdio` steps
took iodata, which saves nothing. The counting tests: a forwarded frame
references the bytes of the list that read it (`binary:referenced_byte_size`),
one `frames` message a pass, one write list a batch of up to 32 frames.

Every byte to and from the chip passes the legacy controller's data port
as 32-bit register accesses in the storage domain, on a 4-bit bus at
25 MHz, at most 12.5 MB/s on the wire. Every non-data register write is
spaced by 6 us, two to a command, so a short command costs about 15 us
before its data. A command's wait polls again at once while less than
`sdio_spin_us` (100 us) has passed since the issue or the last poll
that moved it, which covers a short command and a 512-byte block's
41 us on the wire with room, and every `sdio_poll_ms` past that: a short
command that the card answers within the spin costs no sleep, and one
poll once the card has answered, which a counting test of
`erx_sdio_host` checks over the stand-in card. A received frame waits up to one poll period,
`sdio_poll_ms` (1 ms), before the host sees the card interrupt, then
costs, beyond its bytes, six list round trips between the storage and
WiFi domains for an isolated frame read header first: the interrupt
status, its clear, the header, the rest of the frame, the empty header
that ends the reads and the rearm, which a counting test of
`erx_bwfm_bus` checks; a frame in the last one's read-ahead costs one
read in place of the header and the rest, and the status, its clear, the
empty header and the rearm are shared by every frame of a list; and one
message to the network domain; a sent frame costs one message from the network domain and a
list. The poll costs the storage domain one register read a millisecond
while a client is attached.

**Loading the firmware** ([The chip](#the-chip), "Loading") reads each
file once from the system partition into one binary, and sends each
byte of the image and the NVRAM to the storage domain once and takes
it back once for the read-back, the least a read-back costs. In lists,
an image of `S` bytes takes `ceil(S / 65,536)` writes and as many
read-backs, the NVRAM one of each, and the CLM blob of `C` bytes
`ceil(C / 1,400)` control requests: for the files of
[Sources](#sources), an image of about 616 KB and a blob of 2,676
bytes, 10 and 10 lists, 2 for the NVRAM and 2 requests. A list's steps
are a dozen at most: five commands for each 32 KiB window, three of
them the window's address, and a tail. The bytes that cross are the
image, its tail padded to 4 bytes, and the converted NVRAM,
whose length is a multiple of 4 already, each once each way:
`2 x (4 x ceil(S / 4) + N)` for an NVRAM image of `N` bytes. Within the
WiFi domain every CMD53 write's data of more than 64 bytes is a part of
the file's one binary or of the converted NVRAM's, never a copy; the
image's padded tail, the one binary built for the load, is at most 64
bytes, and so is every part the emulator copies into the process's heap
instead of referencing.

The rest of the bring-up is small and fixed. Its lists, over a chip
that reaches every awaited state at its first read, are one wherever
the next step needs an answer, about 22 by the order of "Bring-up":
function 1, one; the clock and the identity, two; the ROM, one; the
CR4's halt and the 802.11 core's disable, five; the banks, two; the
PMU's revision, one; the card-control reset and KSO with its one poll,
three; the ALP clock for the download, one; the core's start, three; HT, function 2 and the interrupts, three. The budget is
32 lists. A wait costs one list more for each poll that does not yet
find its state. Its control requests, outside `clmload`, are one for
each variable and command it names and none twice: the seven reads of
`ver`, `cur_etheraddr`, `clmver`, `cap`, `mfp`, `scan_ver` and the io
type, the address's set where it is replaced, and the 14 of
"Settings", 22 at most.

A counting test of `erx_bwfm` over the fake chip, whose waits each end
at their first read, loads synthetic files of 616,233, 2,048 and 2,676
bytes and fails on any of: more than `2 x ceil(S / 65,536) + 2` lists
for the files, or 32 for the rest; more than `ceil(C / 1,400)` `clmload`
requests, any other request sent twice, or more than 22 of them; RAM
bytes written or read by the fake other than
`2 x (4 x ceil(S / 4) + N)`; a CMD53 write's data of more than 64 bytes that
is not a sub-binary of the file's or the NVRAM image's binary, as
`binary:referenced_byte_size/1` tells; and calls of `file:read_file/1`
by the chip process's own reader of `priv` other than three, which
call-count tracing counts.
Seeded, each failing its own count: lists of one window each, which
double the file lists; each window written twice, which doubles the
bytes; the image copied into a new binary before
it is split; `cap` read twice; the firmware file read again for its
read-back.

A scan costs little beside the air time its dwell times set. The
radio's start, `{start, Country}`, is two control requests, `country`
and `up`; a scan is one, `escan`, and one more, the abort, only when
the chip process's own timeout ends it; each BSS record the firmware
reports is one `scan_result` indication, and nothing is sent twice.
`erx_bwfm_bss` copies each record's element bytes once, out of the
event frame, so the station's table holds no reference into a frame of
up to 2 KiB; the station replaces its table once a scan, at its end;
and a read of `/svc/wifi`'s `wifi scan` is one `entries` call to the
station. A counting test of `erx_bwfm` and the station over the fake
chip, whose air reports each of N BSSs twice, N small enough that the
credit never runs out, fails on more than two requests for the start,
one for a scan the firmware ends and two for one it never ends, a
number of `scan_result` indications other than 2N, a kept element
binary whose
`binary:referenced_byte_size/1` is not its `byte_size/1`, or more than
one table replacement a scan. Seeded, each failing its own count: the
escan sent again at the timeout; the elements kept as sub-binaries of
the frame; the table replaced at every result.

[docs/track/performance](track/performance) holds the item and its
measurement: firmware load time, TCP throughput both ways and UDP
request-reply latency through an access point to a FreeBSD peer, and CPU
per megabyte in each of the three domains, with GENET's numbers on the
same board as the baseline, and the storage domain's CPU while WiFi is
idle; and two costs of the station's own: the time from a lost link
to an open port, which a scan of every channel dominates and a scan of
the channels last joined would shorten, and the throughput on an
access point of two bands joined by signal alone. The fixes on the
table for the bus, in the order they are cheap: a poll
period tuned to the measurement, brcmfmac's 43455 watermark of `0x60`
with its message-busy control (F18), high speed at 50 MHz, glom on transmit, a C bulk copy of the
data port, the SoC's DMA controller on DREQ 11 as FreeBSD uses it
(`bcm2835_sdhci.c:126`), and the chip process inside the network domain
([Alternatives considered](#alternatives-considered)).

## Verification

Every parser has its fuzz target ([Untrusted input](#untrusted-input)).
Each test below names what it holds and the seeded fault that proves the
code under test ran.

**Host cores.**

* **`erx_sdio:check/2`**, a property test over random lists: every
  accepted list stays within the card's functions, addresses below 2^17
  and the CMD53 limits of the wire, the function, the controller and the
  list, and writes function 0 only by a CMD52 of a register the client
  owns; a unit test checks the same over every address below 2^17.
  Seeded: `12h` added to the client's registers (a write of Enable
  Master Power Control passes; the property test and the unit test); a
  function-0 CMD53 write admitted (the unit test); byte mode bounded by
  the block size alone (a 768-byte CMD53 under a 1,024-byte block
  passes; the unit test).
* **The controller core's command wait**: a 3-block CMD53 completes
  after three buffer events and transfer complete, in either order of
  command complete, and EMMC2's identification commands keep their
  one-block tests. Seeded: a wait that ends its data track at the first
  block.
* **The SDIO host's core**, over generated sequences of attaches, lists,
  polls and rearms and against a fake controller whose one-to-clear bits
  stay set until written back and that raises the next block's buffer
  event as a block is moved: `irpt_en` is written only as zero (WF11);
  a card interrupt yields exactly one notice until the next `rearm`; a
  `run` with a previous attachment's `Ref` is refused (WF7); each event of
  a many-times-polled CMD53 is taken once, and a snapshot with transfer
  complete and the card interrupt together does both. Seeded: an attach
  that sets the card interrupt in `irpt_en`; a host that ignores `Ref`; a
  poll that never writes back (a second command complete); a poll that
  writes back after the wait's actions (the CMD53 misses its deadline).
  Over the stand-in card, a host that meets a defect four times in a
  row restarts each time no sooner than its hold, and its supervisor
  lives on; a host that cannot start leaves `erx_sdio_sup`'s start
  `ignore`; and the counting test of [Performance](#performance): ten
  short commands answered at once take ten polls and no sleep, and ten
  answered at their second poll no sleep. The attach answer names the
  attachment's proxy, never the host, and a client that monitors it
  hears a host restart while idle and armed with the proxy's one
  reason, not the host's; a message of the grantee's other than a run
  stays in the proxy; a host restart ends every proxy, and a client's
  end and its next attach each end its proxy; the host binds the client
  its attach names, not the process that made the call, which holds the
  attachment; a crash report holds none of a list's
  bytes. Seeded: the hold removed; a fixed intensity of 3; a host's
  start failure returned; the wait's spin removed; the host's pid
  handed out as the attachment; the proxy ending with the host's
  reason; the client taken from the call.
* **`erx_blk_write`'s SDIO table**: every command word has the fields of
  SDIO 5.1 and 5.3, checked against OpenBSD's encoding
  (`sdmmc_ioreg.h:27-50`); `sdio_issue/2` refuses an SD record and
  `sd_issue/2` an SDIO one. Seeded: the block-mode bit cleared; a block
  count of 0 encoded.
* **`erx_sdio_card`**: a recorded identification to the selected 4-bit
  card, and `no_card` at a silent CMD5. Seeded: S18R set in the second
  CMD5.
* **`erx_bwfm_sdpcm`**: headers, credit and glom against built frames and
  board recordings, the credit across sequence wraparound, a header-first
  read of a 1,500-byte frame accepted and an over-declared read-ahead
  refused, and an event-shaped Ethernet frame on the data channel or in a
  glom read as `{data, _}` (WF10). Seeded: a credit that ignores the
  window's top bit (`if_bwfm_sdio.c:1079-1080`); a length check against
  the 12 bytes of a header-first read; a frame's kind taken from its
  ethertype.
* **`erx_bwfm_bus`**, over a model chip that answers the reads it asks
  for: every sequence of four inputs from notices, requests,
  deadlines, a reply, another id's reply, an event, a
  data frame, a glom, a bad header, a closed and an opened window, a
  mailbox word, a read-ahead pair and a frame refused after its header,
  and random longer ones, keep a
  read and an end each last by their type, one trigger and at most 32
  frames a pass, one request on the wire and the rest queued in order, a
  request taken only while no pass reads, a reply while the request is held dropped
  as unsolicited, every control frame
  inside the last grant, and a deadline that ends the process only for
  the request in flight; a request held until a frame opens the window;
  a flood read 32 frames a pass; an earlier request's deadline ignored;
  a refused frame ending the read-ahead; a version mismatch logged once
  and counted each time. Seeded: two requests in flight at once; `more`
  and `rearm` both sent; the window ignored; a deadline matched by its
  name alone; a second request queued for the conversation; the
  conversation's request handed to the bus from inside its effects.
* **`erx_bwfm_event`**: event frames built byte by byte, big-endian, each
  station event to its kind, every refusal by its reason, and
  random interface names, escape and control bytes included, never in a
  record. Seeded: the OUI unchecked; a data length past the frame
  accepted; an unknown event number raising; the interface name carried
  in a record.
* **`erx_bwfm_bss` and `erx_wifi_elements`**: escan results built byte
  by byte from the generated layouts: the results header's `buflen`
  checked against the event's data and `bss_count` against the records
  that fit, as OpenBSD checks them (`bwfm.c:2644-2665`), at most one;
  the one record's `length`, at least the fixed part and at most what
  remains and `bwfm_bss_info_max`; `ie_offset` and `ie_length` inside the record; an
  SSID length of at most 32; `nrates` at most its 16-byte array; the
  signal read signed; the channel from the chanspec in the form the
  probe recorded (F19); `security` from the privacy bit and the RSN
  element; RSN elements cut short, with suite counts past their element
  or a version other than 1, refused as `malformed` without a crash;
  the element bytes copied out of the frame. Seeded: a record length
  below the fixed part accepted; an element range past
  the record taken; `bss_count` trusted over `buflen`; an AKM count read
  past its element; a batched event of two records accepted; the signal read unsigned; an SSID of 33 bytes
  accepted; `nrates` of 17 read; privacy without RSN read as open; a
  record of another version decoded.
  `fuzz_bwfm_bss` and `fuzz_wifi_elements` run at a fixed seed.
* **`erx_bwfm_nvram`**: a synthetic NVRAM text, with comments, carriage
  returns, blank lines, a last line without a newline and a `macaddr`
  line, against a golden computed by hand once, since a test carries
  none of Cypress's files; its `macaddr` is the one the address check
  compares. A text of `bwfm_nvram_bytes` converts with its token's count
  and complement whole; one byte more is refused as `too_large`; a
  `macaddr` of five fields, one with a non-hexadecimal digit, one with a
  byte after the sixth field, and a second `macaddr` line are each
  refused as `macaddr`; a text without one answers `none`. Seeded:
  comment lines kept; the length token's complement dropped; the input
  bound removed (the longer text converts); a `macaddr` read as its
  first six fields of a longer value; the last of two `macaddr` lines
  taken.
* **`erx_bwfm_chip`**: a ROM built from the generated descriptors,
  with cores before and after components of no ports, gives the cores
  and their bases; a ROM with no end inside `bwfm_erom_bytes`, a lone
  component descriptor and a ROM missing the CR4 are refused; bank words
  give the RAM size, 1 KiB banks included. Seeded: a walk that stops at
  the block's end without the end descriptor and answers the cores so
  far; the 1 KiB flag ignored.
* **The bring-up over the fake chip**, `erx_bwfm` and `erx_bwfm_boot`
  with the fake's fault plan, each case checking the rung, the log line
  and the domain's clients as [design-recovery.md](design-recovery.md#the-rule)
  asks: a control reply that never comes runs out its 2.5 s and ends
  the chip process with `{control_timeout, Name}`; a read-back that
  differs once ends it before the core starts; a refused `clmload` chunk
  ends it after one `clmload_status` read; a size past the RAM is
  refused before any write; `gone` mid-load ends it and the domain; the
  address of the chip's answer is offered, marked `chip`, and an answer
  that is a group address, zero, Broadcom's default or the NVRAM's
  `macaddr` is replaced by a locally administered unicast address set
  before `up`, marked `random` in the log line and at `/svc/wifi`;
  `{chip, _}` reaches the
  station before any other indication, and the station's `wifi` shows
  the chip and `no_country`; control characters in `ver` reach the log
  and `/svc/wifi` escaped; the counting test of [Performance](#performance).
  The settings asked are exactly the list of "Settings", in its order,
  so a chip refusing `toe` and `sup_wpa`, as the Pi 4's firmware does,
  still reaches the description. A refused `txbf` is logged and the
  conversation goes on; a refused `mpc` ends it with its status; a
  refused `cur_etheraddr` is replaced. `scan_ver` and the io type are
  read once each; a form the chip process does not decode ends it with
  `{unsupported, Name, Value}`, a refused `scan_ver` reads as 0, and a
  refused dwell time ends it with its status.
  Seeded: an io type of the other form decoded as the known one; a
  refused dwell time passed over; the control deadline removed; the read-back compare skipped;
  the size check after the first write; the shared address offered; a
  group address offered; the escaping skipped; a setting both drivers
  pass over ending the bring-up; any refused setting passed over; `toe`
  set again; every
  CLM chunk flagged as the beginning; the last not flagged as the end; a
  refused chunk ending without its status read; function 2's read past a
  block not split.
* **The waits**, one case for each row of the waits' table
  ([The chip](#the-chip), "Waits"), run from the generated table so a
  row added has its case: the fake chip never reaches the row's state,
  and the case passes when the chip process ends with `{wait, Name}`
  within the row's bound and one poll period of the change, the log line
  names the wait, the domain service counts one restart of the row, the
  next start loads the firmware afresh and offers `wlan0` again, and no
  list was sent after the wait ran out. A second case per row reaches
  the state at the last poll its bound allows, at most the third (the
  second for a core's reset and release, whose 20 ms are two polls),
  and the bring-up goes on. Seeded: one
  row's bound removed (its case meets the test's own deadline); a wait
  that logs and goes on as both drivers do at a core's reset (the
  bring-up continues and no restart is counted); `kso` without its
  rewrite at each poll (the fake chip, which wakes only on a write after
  the first poll, never wakes).
* **The offer**, each side against a test process that plays the other
  domain. The chip process over the fake chip offers `wlan0` once its
  firmware runs, and its first message under the answer's `Ref` is
  `link down`. With the port open, the stand-in driver ends; the chip
  process keeps the association, offers again after its pause, and its
  first message under the new answer's `Ref` is `link up`; frames then
  pass both ways under the new `Ref`, and one sent under the old `Ref`
  is dropped and counted as `stale`. On the network side, a driver over
  `erx_net_ether` holds `down` until the lender's first link message
  and then the latest, sends no more frames than the lender's credit,
  and stops with `far_end` at the lender's end; `erx_ether` answers a
  second offer of a living link `busy`, and a group address or an MTU
  outside 1,280 to 1,500 `badarg`. Seeded: `link down` sent after every
  offer (the second link never comes up); the driver's state taken as
  `up` from the offer.
* **`erx_bwfm_mlme`**, over sequences of requests and events: an event
  becomes an indication only for the current connection; one
  confirmation per request; nothing of a connection after its
  `disconnected`, a late link-down of an earlier connection to the same
  BSS becoming the new one's single `disconnected`; every scan ends, by
  its end event or by `timeout` at 10 s; repeatable indications pass only
  within the credit; `{start, C}` answered `started`, or
  `{start_refused, Status}` when `country` is refused; a passive escan
  when `Spec` names no SSID; a refused escan ending `aborted` at once; a
  status other than success, partial and abort counted and the scan
  going on; at the timeout one abort with the reserved sync id, its echo
  dropped, then `timeout`; a late result after the timeout dropped; a
  second scan's results never reaching the first's `Ref`; sync ids
  wrapping past 65,535 without taking 0; no credit before the station
  grants it; a `Spec` of more than `wifi_networks_max` SSIDs answered
  `aborted` with no escan; a connect confirmed only by `set_ssid`
  success from its BSS, and failed while pending by `set_ssid` of
  another status from any address or by `link` with `no_networks`;
  `auth` and `assoc` failures counted and logged, never confirming;
  `disconnected` from `deauth`, `deauth_ind`, `disassoc_ind` and a
  `link` without the link bit, and from neither `disassoc` nor a `link`
  with it; an early `eapol` held, the newest kept, and sent right after
  the confirmation; an open join's `Sent` `not_requested` with no
  `assoc_info` read; `join` carrying the BSS's channel. Seeded: a
  second confirmation; `assoc` success confirming; the link bit
  ignored; an early `eapol` sent before its confirmation;
  a connection kept after `disconnected`; no scan deadline; credit
  ignored; the sync id kept after the timeout; the abort sent with the
  scan's own sync id; an unknown status ending the scan; a second
  `scan_end`; a `Spec` of any number of SSIDs taken.
* **The seam over the fake chip**, `erx_bwfm` with its air: the
  station's country starting the radio and a `scan` write answered at
  the scan's end with the air's BSSs, the table replaced once a scan; a
  refused country answered `einval`, the radio down and the chip
  process running on; a scan the firmware never ends answered
  `timeout` with its results once the chip process's clock, which the
  test runs ahead, reaches `wifi_scan_ms`, the timer armed `wifi_scan_ms`
  ahead, after one abort under sync
  id 0; a flood of 1,000 records passing the credit's 32, the rest
  counted; a refused escan result counted under `bss`; the card gone in
  a scan ending the process; and the counting test of
  [Performance](#performance). Seeded: the deadline never handed to the
  core; its timer never armed; the table replaced at every result; the credit ignored; the escan sent again at the timeout; the
  elements kept as parts of the frame; a refused request of the seam ending the
  process.
* **`erx_wpa_kdf`**: PRF-SHA1, the PSK, KDF-SHA256 and the MICs against
  IEEE 802.11-2020 Annex J's vectors as wpa_supplicant's tests carry
  them, AES key unwrap against RFC 3394's.
  Seeded: the PTK's address order reversed.
* **`erx_sae` and the holder's SAE steps**: PT and PWE against Annex
  J.10's vectors (`common_module_tests.c:254-259, 400-497`), the two
  hashed values computed by `erx_wpa_secret` and PT by the holder; a full
  exchange between two instances with holder cores of their own, with
  and without a Rejected Groups list; a recorded hostapd exchange (the differential
  test below, whose SAE commit is pending); a scalar of 1 from the entropy
  seam replaced by a valid pair; an off-curve peer element answered
  `bad_element`, dropped and counted while the exchange goes on; a
  Rejected Groups list naming group 19 ends the exchange as `bss`.
  Seeded: the element not negated; `sae_key/5`'s `badarg` escaping the
  holder core; the keyseed salted with zeros whatever the list; a list
  check that ignores group 19.
* **`erx_wpa_holder`**, over `erx_wpa_arith`: `set`, `ptk`,
  `sae_commit`, `sae_key`, `mark`, `names` and `forget` answer as
  [Credentials](#credentials) states, the mark `pending` when the store
  refuses the write and `kept` when it takes it, kept by a later `set`
  and cleared by `forget` (WF14); a seventeenth SSID is `full`; a wrong
  length, an odd Rejected Groups list or a `set` with no secret is
  refused; over every sequence of both facets' operations up to a bound,
  no answer but `ptk`'s and `sae_key`'s carries a byte of a marked PMK,
  PT or `rand` (WF5); a development file of 16 entries round-trips, and a
  truncated or overrunning one makes every operation `unavailable`.
  Seeded: a `set` that clears the mark; a `ptk` that ignores it; a mark
  recorded only once written; `names` returning the entry; a file decoder
  that trusts an entry's length.
* **`erx_wifi_join`, exhaustively.** The join is a protocol state
  machine: every sequence of its events up to a bound is explored, with
  the holder's answers, forged, replayed and retransmitted EAPOL and SAE
  messages (a wrong MIC, a stale replay counter, another RSN element, a
  wrong nonce, message 1 with a large counter, message 3 again with a
  higher counter, a group message replayed after a rekey replaced its
  GTK, a GTK of key id 0), genuine rekeys, installs confirmed late or out of order, events that
  do not apply, the holder's `unavailable` and an SAE peer silent after
  the station's confirm. The properties: every transition taken is in
  `table/0` and every edge of `table/0` is taken (WF12); no `set_keys`
  after a failed check, no watermark raised by message 1 (WF8); no key
  installed that equals its slot's or that a slot held before (WF9); a
  slot confirmed only by its last install's confirmation; after a
  handshake the pairwise slot holds the TK and GTK slot `N` key id `N`,
  0 included; a genuine rekey installs its new key, and one its deadline
  ends returns to `open` with the keys unchanged; the port open only with every key
  confirmed (WF4); no scan and a pending deadline wherever a handshake
  waits; no PTK or PMK derived by the machine (WF5); message 2's RSN
  element and RSNXE equal `Sent`'s, whose capabilities set bits the
  station's do not; an association request whose element differs from
  the station's outside the replay counters ending the join;
  genuine messages complete a handshake
  whatever forged message 1s came first, once the access point
  retransmits its message 1; `{transition_disable, SSID}`
  exactly for an accepted message 3 of an SAE join with bit 0 set; every
  end carries its table's class; every path returns to `idle` within its
  deadline. Seeded, each found by the exploration: message 3 accepted
  without the RSN element comparison; every accepted message 3
  installing; a slot filled only at the chip's confirmation; a
  confirmation that confirms every slot; the watermark raised at message
  1; group messages taken without the watermark; GTK key id 0 indexed as
  the pairwise slot; group message 1 checked by message 3's rule;
  `eapol` in `open` removed from the table; `rekey`'s `deadline` cell
  removed; message 2 built from the elements asked for, not `Sent`; an
  allowed capability bits widened to Extended Key ID; the
  port opened at message 3; the indication reported on a PSK join; SAE
  silence classed `bss`.
* **The choice**, a property test over generated views (every block's
  `key_mgmt` and `ieee80211w`, the BSS's AKMs, MFPC, MFPR and
  hash-to-element bit, `sae_ext` and `mfp`, the names `unavailable` or
  listing secrets and marks, every `want`, memories of holds): the AKM
  chosen is allowed by the block, offered by the BSS and has its own
  secret; required PMF is never `none`, nor SAE's; an SAE-only block,
  name or mark never yields PSK (WF14); an open BSS is a candidate only
  under `NONE` or `{open, SSID}` (WF16); with the names `unavailable` no
  protected BSS is a candidate; the pick is an unheld candidate that none
  outranks; the memory changes a verdict only where a candidate is held
  (WF13). Seeded: `ieee80211w` 2 read as 1; a candidate test by any
  secret instead of the AKM's; an `admit` that drops SAE for a held BSS;
  a pick before the holds; `unavailable` names read as an empty list (an
  open impostor picked); the station's marks left out of the view.
* **`erx_wifi_memory` and the lifecycle**, as scenarios over
  `erx_wifi_sta` with a scripted time: the second choice joined while the
  first is held; three `secret` ends hold the SSID's secret until the
  hold ends or `names` shows a new secret; a port that closes after 3 s
  counts against its BSS and one after a minute does not; `leave` holds
  until `ssid -`; `scan` during a join or rekey answers `ebusy`; with the
  holder `unavailable`, open networks of a block join and protected ones
  read `keys_unavailable`; a `forget` leaves the joined network; a
  Transition Disable mark refuses a PSK impostor through `pending`,
  `unavailable` and a WiFi domain restart, asked again until `kept`.
  The scan's cases: no scan before a country, and `scan` answering
  `enxio`; `country` answered once the chip process answers, the radio
  `starting` meanwhile, then `up` and the first scan; a `country` before
  the chip's description answering `etimedout` at `wifi_describe_ms`, the
  radio back to `no_country`; a refused country
  answering `einval` with the radio down for `country_refused`; `country`
  while starting or up answering `ebusy`; a second `scan` waiting for
  the one in flight, both answered at its end; a `timeout` end replacing
  the table with what was found; a BSS reported twice kept once, as its
  stronger report, an equal one keeping the first, and the name a
  probe's answer gave kept over a stronger hidden beacon; a hidden
  network `ssid NAME open` names probed for after a passive pass
  misses it, and joined; a visible one joined with no probe sent; a
  block with `scan_ssid=0` never probed for, under `any` or `ssid NAME`;
  1,000 BSSs leaving
  the strongest 64, never more than 64 kept while the scan runs, and
  `bss_dropped` counting the rest; the backoff
  doubling from 1 s to 60 s while no scan yields a pick and starting
  again when the radio comes up; credit returned after every step that
  took any; with the names `unavailable`, every protected BSS
  `keys_unavailable` (WF16). Seeded: an unbounded table; the working
  set bounded only at the scan's end; the weakest
  report kept; a duplicate counted as `bss_dropped`; the command's
  network probed for whether or not a pass found it; a block of the
  file probed for as the command's network; a hidden beacon's empty
  SSID kept over a probe's answer; a scan sent before
  `started`; the backoff not doubling; the credit never returned (the
  chip's flood stops the scans); a hold at the first `secret` end; a
  `names` that keeps the hold; a held BSS joined when nothing else is in range; the mark added
  only on `kept`; a join kept that the view no longer admits.
* **Diagnostics with marked secrets.** The station, the chip process over
  the fake chip, `erx_wifi_fs`, the development holder and `wlankey` run
  with `erx_report` and a logger handler that keeps every event, under a
  marker passphrase and SAE password and marker entropy, from which the
  test computes every derived secret it searches for. After giving and
  forgetting a secret, joining, sending each holder an unhandled message
  carrying a mark, ending each with an exception that carries the marks
  and halting with a crash dump: no marked value, as bytes or as Erlang prints it, is in any
  event or the dump, the passphrase in no message a WiFi domain process receives, and
  no marked PMK, PT, `rand` or `mask` in the station's or chip process's
  state. Seeded: the filter left out; the station without `sensitive`; a
  `names` answer with the PMK; a `wlankey` that sends the passphrase.
* **Inspection's readers**: a facet of scope `all` reads every attribute
  of the three paths; a principal-scoped facet whose grantee holds the
  tree reads the public ones, each BSS's verdict, `wifi networks`,
  `config`, `last_end`, the counts and `keeper`, and not `wlan0`'s
  address; one
  whose grantee does not hold it reads only the public ones and gets
  `{error, scope}` for `wifi networks`; `wifi scan` is an empty
  listing before the first scan and one record a BSS after it, and a
  reader that does not hold the tree sees each BSS without its verdict; an SSID and element
  bytes with control, escape and bidirectional characters reach the
  console and `/svc/wifi` escaped; a clean join's record has the radio's
  reason, `last_end` and `config` left out and no `[error]` line, and
  the country left out while none is set; a station that misses its wait gives `{timeout, W}`.
  Seeded: the verdict declared `visible any`; the verdict declared
  `visible all`, which the holder's read catches; `counts` declared
  `all`, likewise; `address` declared `owner`; an SSID unescaped; the country shown as a default while
  unset; an up radio's reason shown as a status.
* **`erx_wifi_fs`**, over the tree with a stand-in station: `scan`
  answered at the scan's end; `country CC` answered when the station
  answers; `einval` for a malformed line and for a country other than
  two letters `A` to `Z`; `enxio` for `scan` while the radio is down;
  `enotsup` for a command the build does not serve; `ssid` taken while
  the radio is down; `names` answered `eagain` when the holder is
  unavailable and `etimedout` at its deadline, the holds unchanged; a
  writer's request ended with the domain. Seeded: a failed `names`
  ending the holds; a scan answered at once; a lower-case
  or three-letter country taken; a line over the interface's bound
  reaching the station. `fuzz_wifi_ctl` runs at a fixed seed.
* **`ifconfig`'s WiFi lines**: golden lines built from `list_scan`'s
  format strings (`ifieee80211.c:4025-4057`) for synthetic BSSs: a
  hidden SSID, a 32-byte SSID, an SSID with a control byte printed whole
  as `0x` and hexadecimal, a 2.4 GHz and a 5 GHz channel, each
  capability letter, the elements as `printies` prints them without
  `-v`; a session without the `wifi` tree lists without scanning; a
  radio down for `no_country` prints its reason; a WPS element whose
  device name holds escape bytes written as its tag alone, since without
  `-v` no element's text is written. Seeded: an SSID printed raw; a WPS
  element's body written after its tag; `scan` written for a session without the tree; a column
  wider than its format. A station that never answers `scan` is an outcome unknown with
  status 1 once the write's deadline, `wifi_scan_answer_ms`, runs out; seeded: the write
  without a deadline; a deadline past `svc_command_max`.
* **`erx_wpa_conf`**: the subset parsed, left-out keys read from the
  default block, every refusal with its line, `psk` refused as
  `secret_in_file`, SAE with `ieee80211w=0` and `NONE` beside another AKM
  refused. Seeded: an unknown key ignored; `psk` taken; a left-out
  `ieee80211w` read as 0; `NONE` beside another AKM taken.
* **The build and manifest checks** (WF5, WF15, WF17) as
  [Invariants](#invariants) states them. Seeded: a `wsec_key` built in
  the join machine and a PTK derived there, each failing the build; a
  manifest granting `wpa_admin` to the `wifi` domain, failing the
  manifest check.
* **The crypto edit**: `c_src/sae.c` on the host, under the sanitizers,
  and the three functions through the NIF: `sae_pt/3` against RFC 9380
  J.1.1's P-256 vectors (u[0], u[1] and their sum) and a model on
  integers; `sae_pt/3` and `sae_commit/5` against Annex J.10;
  two parties' `sae_key/5` agree on K; the scalar equals
  `(Rand + Mask) mod r` computed independently; `retry` for a scalar of 0
  or 1 and for `Rand` 1 or `r`; `badarg` for off-curve points,
  out-of-range scalars and wrong-length hashed values, with no argument
  in its stack trace; the same edges of `sae.c` for requests that differ
  only in secret values, no call outside the P-256 routines, and no
  secret left on the stack below the caller nor in a register, at
  the test's and the target's optimization levels.
  Seeded: the curve check skipped; the element not negated; the scalar's
  check against 2 removed; y's sign taken by a branch; the stack
  cleared for 16 bytes only; one vector register left uncleared.

**Differential against independent implementations.** hostapd 2.12.1
and wpa_supplicant 2.12.1, Alpine edge's builds run unmodified over
`mac80211_hwsim` in a QEMU guest, give recordings with a known
passphrase (`~/erxos-history/wifi/2026-12-08-hwsim-reference/`: its
`README.md` gives the versions, its `sha256.txt` the files). The
recordings are of the Linux access point and station; FreeBSD's
`wtap(4)` is not used, since hostapd's BSD driver sends and receives no
management frame (`driver_bsd.c:1752-1790`) and SAE could not run
there ([Decisions](#decisions), 4).

* **The fixture** is one ASCII file per run, `test/wifi/oracle/NAME.txt`,
  one fact per line, `KEY VALUE...`, hex lowercase without spaces, in the
  order the facts happened. `test/wifi/oracle/generate.rb` cuts it from
  the station's `-dd -K` logs, which hold every fact in order: both
  sides' EAPOL PDUs as the state machine saw and sent them, both sides'
  SAE frames, the nonce, the derived keys and the installs; the captures
  are not read. It is never edited by hand, and
  `test/host/erx_wifi_oracle_test.rb` regenerates it and requires the same
  bytes where the recording is at hand. It is committed because its input
  lives outside the tree and does not depend on erXos's spec. Lines:
  * `param NAME VALUE`: `ssid`, `passphrase`, `ap` and `sta` addresses,
    `akm` (`psk` or `sae`), `pmf` (0, 1 or 2, as the station's RSN
    capabilities give it), the station's `rsn` and `rsnxe` and the access
    point's `ap_rsn` and `ap_rsnxe` (`none` when absent), and for SAE
    `sae_pwe` (`h2e` or `hnp`) and `group` 19;
  * `join N`: a join of the run;
  * `inject snonce HEX`: the station nonce erXos is given through its
    entropy seam, from `WPA: Renewed SNonce`;
  * `frame N DIR eapol HEX`: an EAPOL PDU from the 802.1X version byte
    (what the supplicant's state machine sees, encrypted or not on the
    air), and `frame N DIR auth HEX`: an authentication frame's body from
    its algorithm number; `DIR` is `ap>sta` or `sta>ap`. erXos is fed
    the frames of the other side and must produce each of its own side
    exactly;
  * `expect NAME HEX`: a derived value, one per line, a value logged twice
    written once: `pmk`, `ptk.kck`, `ptk.kek`, `ptk.tk`, `gtk IDX`,
    `igtk IDX`, and for SAE `u1` and `u2` (H2E's two hashed values of 48
    bytes), `pt`, `pwe`, `k`, `keyseed`, `kck`, `pmkid`;
  * `expect install KIND COUNT` (`ptk`, `gtk IDX`, `igtk IDX`) and
    `expect indication NAME VALUE COUNT`: how often a key is installed
    and an indication reported over the run;
  * `pending NAME REASON`: a comparison the recording cannot support;
    the test reports it as pending, never as passed.

  Group-handshake frames and repeated message 4s are CCMP-protected on
  the air, so their `frame` lines carry the plaintext EAPOL-Key bodies
  from the two programs' `-dd -K` logs.
* **Compared byte for byte:**
  * *the whole WPA2 path*, from the injected SNonce: PMK from the
    passphrase and SSID, PTK (KCK, KEK, TK), message 2 with its MIC and
    RSN element, message 4, and the GTK unwrapped from message 3;
  * *for SAE*, from the password and the two addresses, H2E's hashed
    values, PT and PWE, PT and PWE also through `crypto`'s NIF
    (`test/host/crypto_sae_test.rb`); then from the recorded `k` and the
    two commits' scalars, keyseed, KCK and PMK; both confirm frames,
    from KCK, the send-confirm counter and the four commit values; then
    message 2 and message 4 of the 4-way handshake from that PMK. The
    station offers hash-to-element only (W5), so the `hnp` run is not
    played and compares only keyseed, KCK and PMK. The hashed values
    are `erx_wpa_secret`'s and the KCK and PMK the holder's KDF in
    `erx_wpa_arith`; PT and PWE, which the host's OTP cannot compute
    without the NIF, and keyseed, which no answer carries, are held to
    `test/erlang/apps/erx_wifi_fake_test/src/erx_sae_peer.erl`, the tests' SAE model, and reported
    as such. No erXos code uses the PMKID, which is not
    compared;
  * *the repeated message 3*: erXos answers each copy with a message 4
    that echoes its replay counter, and installs the TK once;
  * *the group rekeys*: each group handshake's message 2 and the new
    GTK, installed once per rekey, with the key index alternating;
  * *the Transition Disable indication*: the KDE `dd 05 50 6f 9a 20 01`
    in message 3 is reported once, as `transition_disable 01`.
* **The gap.** 2.12.1 never logs SAE's `rand` or `mask`, and the stock
  builds have no testing hooks to set them, so erXos's own SAE commit
  (`scalar = (rand + mask) mod r`, `element = -mask * PWE`) cannot be
  compared byte for byte. The SAE fixtures carry `pending sae_commit
  rand and mask not logged` and the commit is held only to Annex J.10's
  vectors, as in the crypto edit's tests above. Closing it needs a hostap
  build with `CONFIG_TESTING_OPTIONS`, whose `sae_commit_override` sets
  the whole commit; whether to carry one is the project owner's decision
  and this test does not promise it.
* **How the retransmitted message 3 was made.** The stock builds lack
  `RESEND_M3` and `ext_eapol_frame_io`. The station runs with
  `driver_param control_port=0`, so its EAPOL frames leave through an
  `AF_PACKET` socket and the netdev queue, and a `tc` filter on its
  egress redirects the first message 4 to `lo` (a plain drop fails the
  send and the station deauthenticates). hostapd then sends message 3
  three times. Because the station has installed the TK by then, its
  later message 4s go out CCMP-protected and the access point, which has
  no PTK yet, drops them: the AP side of that run never completes, and
  the fixture holds the station's side only (one install, one message 4
  per message 3).

The test prints each comparison as passed, held to the model, pending (the
fixture's `pending` lines), a known difference with where it is recorded,
or failed; a known count that no longer differs fails it. SAE's own commit
frame is compared only in its header, since its scalar and element are the
recording's. The known
differences are the station's RSN element in SAE's message 2, which
differs from wpa_supplicant's only as
"The RSN element difference" below states and so in
the MIC, the Transition Disable indication while the join reports none,
and hunting-and-pecking. Seeded: one byte of the access point's nonce
changed; the KCK and KEK swapped; a second TK install on the repeated
message 3; a group rekey installing its GTK twice. The Transition
Disable KDE dropped is seeded once the join reports the indication.

The test below does not replace this one: this one alone holds message
2's MIC, message 4 and SAE's confirm to an independent implementation
byte for byte.

**Real access point: order and element contents.** A second test, apart
from the one above, takes recordings of an unmodified wpa_supplicant
2.11 joining a real WPA2/WPA3 access point (a mixed network) on the Pi
4, under Linux's brcmfmac and the same Cypress firmware erXos loads
(`~/erxos-history/pi4/2026-12-08-wifi-reference/`: its `README.md` gives
the versions, its `SHA256SUMS` the files). The access point's passphrase
is private, so no key, MIC or SAE confirm of the recording can be
reproduced past message 2 and the station's SAE confirm. The test checks
what needs no key: the order of frames and the contents of the station's
elements and of the public fields of its frames.

* **The fixture** is a small text table per join, cut from the
  recording's redacted logs by a Ruby tool, never the raw log, in
  `test/fixtures/wifi-real-ap/`: `wpa2` (one WPA-PSK join) and `sae-h2e`
  (one SAE join with `sae_pwe=2`). A header gives the BSSID, the
  station's address, the channel, the access point's RSN element and
  RSNXE as the supplicant read them, and the station's RSN element and
  RSNXE as the supplicant sent them (`station_rsne`, `station_rsnxe`).
  Then one row per event in recorded order: time in milliseconds from
  the connect request, direction (`ap` or `sta`), kind and the kind's
  public fields. Kinds: `connect`; `external_auth`; `sae_commit` and
  `sae_confirm` (transaction, status; a commit also its group, and the
  access point's its scalar and element, which are on the air);
  `assoc_event`; `eapol_key` (message 1 to 4, descriptor type, key
  information, key length, replay counter, key data length, and nonce
  and MIC each only as `present` or `zero`). The access point's frames
  are these `ap` rows, and the scripted air replays them. The times keep
  the recorded order and are never compared as times.
* **The mapping from Linux's events to erXos's indications** is a claim
  the test rests on:

  | wpa_supplicant's log | erXos |
  | --- | --- |
  | `NL80211_CMD_CONNECT` | `{connect, Ref, Bss, AKM, PMF, Elements}` |
  | `NL80211_CMD_EXTERNAL_AUTH`, action 0 | `{auth_request, Ref}` |
  | `send_mlme`, an Authentication frame | `{auth_frame, Ref, Frame}` request |
  | an RX frame event, an Authentication frame | `{auth_frame, Ref, Frame}` indication |
  | `External auth status: 0` | `{auth_result, Ref, ok}` |
  | the association (connect) event | `{connect_confirm, Ref, {ok, Sent}}` |
  | `WPA: RX EAPOL-Key`, `WPA: TX EAPOL-Key` | `{eapol, Ref, Frame}`, indication and request |

  The evidence is the recording: this firmware reports external
  authentication and leaves SAE and the 4-way handshake to the host
  under Linux (`got/iw-phy.txt` lists neither `SAE_OFFLOAD` nor
  `4WAY_HANDSHAKE_STA_PSK`; `got/*.log` shows the host sending the
  Authentication and EAPOL frames), as the chip's own events and
  requests do for erXos ([The seam](#the-seam-to-the-station)). The
  claim does not cover time: the order is the order of arrival at
  wpa_supplicant, after Linux's queueing, and wpa_supplicant itself holds
  an early message 1 and replays it after the association event. It is
  *unverified* on erXos's own path until W4's board run records the same
  order there.
* **What it compares.** The test runs the whole station (join machine,
  supplicant and SAE core) against the fake chip and the scripted air,
  the air playing the fixture's `ap` rows, and requires:
  * the RSN element and RSNXE in `connect` equal to the fixture's
    station elements byte for byte, except for the difference below,
    and message 2's key data carrying the `Sent` elements byte for byte;
  * message 2's public fields equal to the recording's: descriptor type,
    key information (0x010a for WPA-PSK, descriptor version 2; version 0
    for SAE), replay counter equal to message 1's, nonce and MIC `present`;
  * the SAE commit's group, 19, and status, 126 (hash-to-element), and
    the confirm's transaction and status 0. The station never sends status
    0, hunting-and-pecking, which is out of scope: the recording of
    `sae_pwe=0` shows what wpa_supplicant sends then, and is not
    replayed;
  * frame order: for SAE, `auth_request`, the station's commit, the
    access point's, the confirms, `auth_result`, `connect_confirm`, then
    messages 1 to 4; for WPA-PSK, `connect_confirm`, then messages 1 to 4.
    The recording's message 1 precedes the `assoc_event` row in all six
    PSK and H2E joins; the air plays it first, and the station answers it
    once, after the confirmation (F12).
* **Where it stops.** Past message 2 and the station's confirm the
  scripted air supplies the frames (above): the access point's confirm,
  message 3 with a valid MIC and wrapped key data, and the group key,
  built by the test's authenticator from a test passphrase. The
  recording gives that part its order and message 3's public fields
  (key information 0x13ca for WPA-PSK, 0x13c8 for SAE), which the
  authenticator's frames are checked against, not bytes of the recording.
* **A fixture holds only public fields**, and a check proves it: a Ruby
  tool reads the lab's private passphrase file, named by its argument,
  forms the passphrase, its hex, and its PBKDF2 PMK in hex plain, with
  spaces and with colons, searches every file of the fixture directory
  for each, and prints only how many files it checked and how many
  matched, never a form or a line. Without the file it reports a skip,
  and exits non-zero when told the file is required, so a skip is not
  read as a pass. Seeded: the check, run on a throwaway passphrase and
  fixture (never the private file), must report a fixture that holds
  that passphrase's PMK in one row; and the test's own seeds are the SAE
  commit's status changed to 0, the RSNXE left out of an SAE `connect`,
  a message 1 answered before the confirmation, and one byte of the
  station's RSN element changed.

**The RSN element difference.** The station sends the 20 bytes of
`erx_ieee80211_rsn_station` (`abi/formats/ieee80211.txt:303`): version,
one CCMP-128 group suite, one CCMP-128 pairwise suite, one AKM and the
capabilities, nothing after. wpa_supplicant 2.11 sends 26 bytes, the same
suites and AKM, then capabilities 0x008c (WPA-PSK, PMF capable) where
the station's are 0x0080, a PMKID count of 0 and BIP-CMAC-128 as the
group management cipher suite. The capabilities differ in the PTKSA
replay-counter field (bits 2 and 3: one counter against sixteen), which
the design already lets the firmware change in message 3's element
([The 4-way handshake](#the-4-way-handshake)). The design cites no clause
of IEEE 802.11-2020 for the RSN element's optional trailing fields, so
whether the shorter form is correct there is *unverified*, and this
design keeps it as a **documented difference**: it gains six bytes and
no field the station does not use, and it risks an access point that
reads an absent group management cipher suite as something other than
the default when PMF is on, which the board's PMF joins (F14's run) show.
Reading the clause settles it first. The fixture holds both forms; the
test requires the station's to differ from wpa_supplicant's only in the
PTKSA bits, the PMKID count and the group management cipher suite, so any
other difference fails it.

**The fake chip and its air.** An Erlang process that plays the card
behind the `sdio` interface (CCCR, backplane, firmware read-back, SDPCM,
BCDC, events and frames, from synthetic firmware, NVRAM and CLM bytes)
runs the whole WiFi domain in hosted mode and on QEMU `virt`, whose
storage domain offers the fake through the same interface: in the test
image only, it runs a stand-in host registered as `erx_sdio_host`, the
name the facet looks up at each attach, which checks each list with
the real `check/2` and `commands/2` and answers it from the card
model hosted mode runs over, while the mint and the proxy stay the
real ones and the real host never starts, `virt` having no `sdio`
record. A join runs
end to end against the air, whose access point answers DHCP, ping and
UDP echo itself, with no bridge to a peer, and the port test sends a
frame both ways before and after the keys. Seeded: data frames
forwarded while the port is closed. On `virt`, root's session joins
each network as an administrator does, writing
`/etc/wifi/wpa_supplicant.conf`, giving the WPA2 network its secret
with `wlankey set` and writing `reconfigure` to the `ctl` file; the
network domain takes the air's lease on `wlan0`, `ping` reaches the
air's host, and the Erlang shell sends a UDP echo burst of three
credits' worth of datagrams, more than `wifi_ether_credit` in flight
toward the chip, trying a send again on `enobufs`, and every echo
comes back. Seeded: the lend's credit for frames sent to the chip
never returned, which stalls the burst; and the port's opening once a
WPA2 join's keys are confirmed dropped, which the WPA2 join alone
catches, at its lease. W3 rests on the hosted cases and
the board, where the network stack's UDP and TCP suites run over
`wlan0` by hand; the `virt` image, which guards an open and a WPA2
join at once, comes with W4 at the latest and before stage (f) of
[plan.md](plan.md) exits. Until a join the link stays down and the chip's
cases, the offer and the bring-up's every bound included, need nothing
of a guest, so they run in hosted mode alone, as the `sdio` interface's
cases run over the stand-in card. Hosted mode is an erXos build,
erXos's ERTS and services on `liberx`'s hosted backend
([design.md](design.md)'s hosted mode), so it compiles `erx_net`'s
`erxos/` as an image does, `erx_ether` and `erx_net_ether` included,
and no case needs a host build of them on stock OTP. It runs one domain
at a time: each case runs the WiFi domain's processes or the network
domain's link, and a test process plays the other domain, the storage
domain's through the fake chip and the network domain's or the
lender's through the offer's messages, sent in the
`{erx_origin, D, Msg}` envelope its receiver takes them in. So none of
these cases waits for the hosted backend's form with a process per
domain ([plan.md](plan.md#track-h-hosted-mode)); the two domains meet
first on `virt`, by W4.

Behind it stands a scripted air, the form iwd's tests take (iwd fact
58): a scenario is data, access points with SSID, address, channel,
signal, security and passphrase, rules that drop, delay and weaken
their frames, and the fake key holder's delays and answers. A small
authenticator built from the supplicant's own cores plays each access
point, so the scenarios test the station's behaviour, not the wire
format, which the vectors, recordings and board hold to independent
implementations. Each runs in hosted mode in well under a second:

| Scenario | Passes when | Seeded fault it fails on |
| --- | --- | --- |
| WPA2, message 4 dropped, the retransmitted message 3 arriving before and after the chip confirms the install | message 4 is sent again each time, each key installed once, the port opens | every accepted message 3 installing; a slot filled only at the confirmation |
| WPA2, the access point's passphrase differs | `secret_failed` after the third join; `wlankey set` with the right one joins at once | the `secret` class never assigned |
| WPA3, an impostor silent after the station's confirm, at a new address each time | `secret_failed` after the third exchange | SAE silence classed `bss` |
| two access points of one SSID, the stronger refusing association | the weaker joined at the second choice | a choice that ignores the memory |
| transition network, Transition Disable with the holder `pending`, a PSK-only impostor, a WiFi domain restart | an SAE join; the mark `pending`; the impostor `sae_only` before and after the restart | a mark the choice does not read; a mark applied only once kept |
| transition network, Transition Disable with the holder answering the mark `unavailable`, a PSK-only impostor | an SAE join; the impostor `sae_only` at the next choice, by the station's own mark | a join's indication that never makes the station's mark |
| an impostor that fails every SAE exchange | no PSK join follows on a block that allows both | a fallback to PSK after a failed SAE |
| a saved network known only by its secret, the holder `unavailable`, an open impostor under `ssid NAME` | the impostor refused, no open join | unavailable names read as an empty list |
| WPA3, deauthentication 3 s after each port opens | the BSS held as a short link | a memory that counts only ends before the port |
| the holder stalled within its deadline, `wifi_holder_call_ms`, while the chip floods EAPOL-Key and SAE frames, events and 1,000 BSSs a scan, then a scan that never ends | the mailbox within the credit and requests in flight, the BSS table within 64, drops counted, the scan ended at its deadline, the handshake completing once the holder answers, at the first attempt | a chip process that ignores the credit; an unbounded BSS table; no scan deadline |
| the parsers ended by an exception during a handshake | the domain restarts and joins again, nothing marked in a report | the report filter left out |
| joined under WPA2 and under WPA3 with PMF, the stack stopped by its supervisor | the air sees one `BWFM_C_DISASSOC` with reason 3 and the BSS's address before the chip process ends, within 500 ms | a chip process that does not trap exits, so its `terminate/2` never runs |
| joined, the stack stopped while the fake chip never answers the leave | the chip process ends 500 ms after its `terminate/2` began, before its supervisor's 1 s | the leave's deadline removed, so the supervisor kills the process at 1 s |
| joined, the stack stopped while a stand-in SDIO proxy takes the leave's list and never answers, and again while the proxy answers each list only after 1 s, as a command waiting on the card would | the chip process ends 500 ms after its `terminate/2` began, before its supervisor's 1 s, and `erx_sdio:run/4` answers `{error, timeout}` | a leave that runs its lists with `run/3`, so the supervisor kills the process at 1 s |
| joined, the stack stopped while the storage domain's runtime has stopped reading its lane from the WiFi domain, so the leave's send is held back | the chip process ends 500 ms after its `terminate/2` began | a `run/4` that calls the proxy from the caller with the remaining time as the call's timeout, so the held-back send holds the chip process until its supervisor's 1 s |
| joined, the station ended by an exception | the leave is sent before the domain ends, and the restarted domain joins at its first attempt | a leave sent only for the domain's stop, not for the supervisor's stop after a sibling's failure |
| joined, the chip process ended by a missing control reply | no leave is sent | a `terminate/2` that leaves for every reason, which then waits on the failed bus |

**The test access point.** hostapd 2.12, unmodified, on a Linux host
with an access-point radio, started by the Ruby harness with one of a
fixed set of generated profiles: `open`, `wpa2`, `wpa2-rekey` (a group
rekey every 30 s), `wpa2-wrong`, `wpa3`, `transition`, `transition-td`
(Transition Disable, bit 0) and `twin` (two BSSs of one SSID, one
refusing the board). The authenticator's fields for the rekey period and
the indication are `wpa_group_rekey` and `transition_disable`
(`ap/ap_config.h:392, 810`); their configuration keys are *unverified*
until the profiles are written. Under `wpa3` the harness also injects,
from a monitor interface, an unprotected deauthentication and
disassociation with the access point's address and a replayed protected
broadcast disassociation, and asks hostapd for a protected
deauthentication; the injecting tool is *unverified* until the host is
chosen. Fuchsia drives an access point from its tests the same way
(`wlan/tests/README.md`). The FreeBSD x86-64 test host, the data peer of
[Performance](#performance), serves `open` and the WPA2 profiles
([Decisions](#decisions), 4).

**The board,** by hand, as the Pi's checklist, each step naming its
profile: W0's and W1's log lines; no scan before a country
(`no_country` at `/svc/wifi`); a scan listing the test access point with
  its verdict; DHCP, ping and TCP under `open`, across a
rekey under `wpa2-rekey`, and under `wpa3`, a ping under `open` reaching
`google.com` over `wlan0`, since an access point may drop ICMP echo
to itself on an open network, as the lab's does; `secret_failed` and recovery
under `wpa2-wrong`; the mark under `transition-td`; the accepting BSS
under `twin`; under `wpa3`, the link surviving the unprotected and
replayed frames and rejoining after the protected deauthentication,
which shows whether the firmware checks management frames as
[SAE](#sae-and-protected-management-frames) assumes; the RSNXE sent
(F14); the WiFi domain killed under load and rejoining while `genet0`
carries on; a 64 MiB write to `/data` and a TCP transfer over `wlan0`
together, no storage request near its deadline; the storage domain's
power-cut checklist with WiFi under load; a plain `reboot` while joined
to a network with `ieee80211w=1`, twice, each next boot joining at its
first attempt with its lease near the 23 s that a `leave` before
`reboot` gives; the 2026-12-07 boots, whose `reboot` stopped no domain,
are this step's failing run. QEMU has no WiFi device for
any machine.

## Interfaces

* `abi/services/sdio.txt`: the `sdio` interface; `abi/services/ether.txt`:
  the `ether` interface.
* `abi/services/wpa_key.txt` and `abi/services/wpa_admin.txt`: the key
  holder's two interfaces, the station's five operations and the
  administrator's two, served by the vault's purpose
  `{wpa, Service}` with its two facets ([Credentials](#credentials)).
* `abi/formats/sdio.txt`, `abi/formats/bwfm.txt`, `abi/formats/wifi.txt`,
  `abi/formats/ieee80211.txt`, `abi/formats/wpa_keys.txt`: the layouts
  and tables above.
* `erx_wifi_client`, a library application that starts no process, as
  `erx_bt_client` is: its `erx_wifi_elements` is the one walker of
  information elements, which `erx_bwfm_bss` and `ifconfig` share
  ([Control and inspection](#control-and-inspection), "`ifconfig`").
  `erx_wifi` depends on it, and the shell requires it, so every release
  that ships the shell, the system release's included, takes it and
  reads elements without the WiFi stack: `ifconfig` is one command for
  every interface, never refused whole for a library only its WiFi
  operands call.
* `abi/inspection.txt`: the paths `svc wifi`, `svc wifi scan` and
  `svc wifi networks`, the service's `files ctl`, with each attribute's readers
  ([Control and inspection](#control-and-inspection)).
* The `wifi` tree's `ctl` file and its commands; `ifconfig`'s `scan`,
  `list scan`, `ssid`, `authmode open` and `country` for `wlan0`; the
  session command `wlankey`.
* The device-kinds row `sdio sdhci` for the legacy controller.
* The Pi's manifests: the `wifi` domain, the services `wifi_sdio`,
  `wlan0`, `wifi` and `wifi_etc`, their grant lines, `wpa_key` granted to
  the `wifi` domain and `wpa_admin` to root's session template; in a development
  manifest, the WiFi domain's grant of its own tree, `wifi/`, and
  `wpa_admin` served by the WiFi domain, which the release manifest
  check refuses.
* The data partition's storage service: the `wifi_etc` tree, a service
  directory of its own.
* The network domain's configuration: `wlan0` with transport `ether`.
* `otp/lib/crypto`: `crypto:sae_pt/3`, `crypto:sae_commit/5`,
  `crypto:sae_key/5`.
* Erlang: `erx_sdio`, `erx_sdio_card`, `erx_sdio_host` and
  `erx_sdio_sup` in `erx_blk`; `erx_wifi` with `erx_bwfm` and its cores,
  `erx_bwfm_chip` among them,
  `erx_wifi_mlme`, `erx_wifi_station`, `erx_wifi_sta`,
  `erx_wifi_choose`, `erx_wifi_join`, `erx_wifi_memory`, `erx_wpa_key`,
  `erx_wpa_kdf`, `erx_sae`, `erx_wpa_conf`, `erx_wifi_keys`,
  `erx_wpa_holder`, `erx_wpa_arith`, `erx_wifi_keys_dev` and `erx_wifi_fs`,
  over the report filter `erx_report` the domain takes at boot; `erx_wpa_secret` and the `wlankey` command;
  `erx_ether` and `erx_net_ether` in `erx_net`'s `erxos/`, beside the
  other transports of erXos's own devices, and `erx_ether_lender` and
  `erx_ether_message` in `erx_net_client`'s `erxos/`, since only erXos's
  domains lend a medium; erXos's builds, its images and hosted mode, compile them
  ([Verification](#verification), "The fake chip and its air")
  ([design-network-stack.md](design-network-stack.md#two-places-four-seams)).
* Host tooling: the test access point's profiles and the harness
  command that starts hostapd with one.
* The dependency table: the Cypress CYW43455 firmware, NVRAM and CLM
  files; wpa_supplicant and hostapd 2.12, the differential oracle and
  the test access point.

## Alternatives considered

**The whole WiFi driver in the storage domain (S).** One crossing per
frame and no `sdio` interface. But a firmware hang or a parser fault of
the chip would end the storage domain, which remounts `/data` and stops
serving the boot medium; the storage domain would parse hostile air
input; and the supplicant's keys and `crypto` would live beside the
data partition. It mixes two subsystems in the domain whose failures
cost the most.

**The legacy controller in another domain, its firings forwarded (T).**
The storage domain's line owner would forward a hint to the WiFi domain
and wait for its answer before acknowledging the line. That changes the
unit rule ("never the registers or the line"), puts the legacy
controller's page in a second domain, and makes EMMC2's interrupts wait
on another domain's answer, so a stalled WiFi domain stalls storage: the
cross-domain acknowledgement the shared-devices design rejected.

**The legacy controller in another domain, polled (P).** The design's
host already holds the controller's signal enable at zero, so the
controller could be polled from the WiFi domain itself, saving the
`sdio` crossing per list. But its page would leave the storage domain,
which the unit rule refuses for a device on a shared line, so the rule
and the device NIF would change to exclude a device whose interrupt
output its record holds off, as the rule excludes PCIe functions, and
EMMC2 would depend on another domain keeping that hold. Kept in reserve
if measurement shows the crossings matter.

**The card interrupt on the shared line.** The SDIO host as the line's
second member, enabling the card interrupt's signal, as OpenBSD's host
does (`sdhc.c:803-812`). It saves the poll's latency and its wakeups.
But every round of storage's line would then wait for the SDIO host's
answer, so the host would owe the line a bounded answer while a CMD53
may run until its 1 s deadline, servicing line notices between its
polls of a transfer; and a host that ended with the signal enabled and
the card's level asserted would hold the line for EMMC2's process to
find empty at every firing, so a surviving process of the storage
domain would have to own quiescing a controller it does not drive
([design-shared-devices.md](design-shared-devices.md#failure-handling)).
Holding the signal at zero removes both obligations. Taken only if the
measured poll latency matters, with both obligations designed then.

**The chip process in the network domain (A).** One crossing per frame
fewer. The network domain would parse the firmware's formats, load the
firmware, and need a WiFi control protocol towards the supplicant's
domain for scans, joins, EAPOL frames, key installation and the port:
a second WiFi-specific interface, crossing exactly where the design has
none. It is the last fix on the performance list, taken only if the
measurement says so.

**The firmware's supplicant.** `sup_wpa 1` with the PMK handed over
(`BWFM_C_SET_WSEC_PMK`, `bwfmreg.h:312`; brcmfmac `cfg80211.c:1775-1800,
2561-2585`) would make W4 nearly free, and the firmware's own SAE from a
password (`wcc/core.c:16-20`) W5. But the supplicant runs in Erlang, the
firmware's behaviour under it is undocumented, it hides every check from
the host's tests, the firmware's SAE takes the password itself, and
Raspberry Pi OS turns both off.

**wpa_supplicant itself as C.** BSD-3 allows it, but it brings a large C
program with its own event loop and driver layer into a domain, against
principle 1 and porting by redesign.

**SAE's arithmetic in Erlang, or two generic point functions.** With no
OTP edit, or with only a point multiplication and an addition exported,
the scalar sums, the negation and the SWU map would run on Erlang
integers with secret values, in time that depends on them, and the peer
can time the per-exchange steps. Three functions, each a whole step,
keep every secret in the NIF and put the remaining constant-time work in
one place.

**Passphrases in `wpa_supplicant.conf`, as on FreeBSD.** Familiar, but
the machine's network secrets would sit on the data partition, readable
by every session that holds its tree, against the vault's rule that
secrets live on the vault's partition alone
([design-system.md](design-system.md#the-vault)).

**The networks' keys in a state slot, read whole by the WiFi domain.**
The vault would stay free of WiFi's arithmetic and store one opaque
blob, as it stores Bluetooth's bonds
([design-system.md](design-system.md#state-slots)). A state slot is for
a secret that must leave the vault at every use, as a bond's key must
reach the controller. The PMK and PT never have to: the chip takes the
session's keys alone. Read whole, they would sit beside every parser of
the air, and a break there would take every saved network's password
equivalent, the office's with the cafe's; and the WiFi domain would
decode the blob, track whether it had read it, and reason about a
replacement that may or may not have been published.

**Secrets given through the WiFi domain's `ctl`.** One command beside
the others, and the station would learn of every change at once. But
the passphrase would pass through the domain that parses the air, where
dropping a term does not erase it, and the facet that carries it to the
holder would be the WiFi domain's, so a break of the parsers could give
the holder a network of its own choosing that outlives the break. The
administrator's facet removes both, at the cost of the `names` command
or a wait for the next choice.

**The passphrase to the holder, which derives the keys.** The holder
would take one value and do PBKDF2 itself, and under the vault's
purpose the passphrase would stay out of the WiFi domain too. But in a development
build, where the holder is a process of the WiFi domain, it would enter
it, and every placement would have to take a passphrase and check its
form. Deriving in `wlankey` keeps the passphrase in the one session
that typed it whatever the placement, and leaves the holder fixed-length
inputs of which every value is valid.

**A notice from the holder when its entries change.** The station would
learn of a `set` or `forget` without the `names` command. But a key
facet answers requests and sends nothing of its own; a notice would be
a new kind of message from the vault. Reading the names before every
choice makes a change take effect within one choice, and `names` makes
it immediate.

**A boundary before reusing a BSS's address.** The chip process could
wait, after a connection ends, for the firmware's own word that it has
finished with the BSS before connecting to it again, so that no late
event of the old connection reached the new one. But the firmware's
events name no join, and which event, if any, ends a connection in
every case, and in what order it arrives relative to control replies,
is in no source this design read. The seam instead bounds what a late
event can do ([The seam](#the-seam-to-the-station)), which costs at
most a join ended early and a BSS held 10 s.

**A prompt for a missing secret.** wpa_supplicant asks its front ends
with a request in its control protocol and iwd calls a registered
agent. Either is a live conversation with a protocol of its own; the
verdicts at `/svc/wifi` give a front end the same knowledge as state it
reads, and `wlankey` takes the answer.

**One file per network, as iwd keeps them.** An iwd profile is whole in
one small file because it holds the secret (iwd facts 29 and 31).
erXos's files hold none, so a per-network file would hold three
optional lines beside a secret kept elsewhere; one FreeBSD file of
blocks says the same, and a network needs no file at all once it has a
secret. iwd's use of a file's time as the time of the last join orders
networks by recency, which `priority` replaces here.

**A join list in the kernel, and `join` as the configuration
(OpenBSD).** erXos's kernel holds no protocol, and OpenBSD's persistent
form is a file of commands with the passphrase in it
(`hostname.if.5:76-82`). Where UNIX systems differ erXos follows
FreeBSD, whose form is `wpa_supplicant.conf`; `ifconfig wlan0 ssid NAME`
is the one-shot override, as OpenBSD's `nwid` is. Its empty `join`,
which joins any open network (OpenBSD's `ifconfig.8:1031-1037`), hands traffic to
whoever advertises one: erXos joins an open network only by a block or
by `ssid NAME`.

**A score for each BSS.** iwd ranks by an estimate of the data rate
scaled by band, load and signal-to-noise (iwd fact 17), Android by
estimated throughput, OpenBSD by one sum of bonuses. Their inputs, the
rates of both ends and the access point's load, are not in the
station's scan records, and no consumer on a Pi needs them; `priority`,
then signal, with the memory, covers the common case. A dual-band
access point chosen by signal alone may be joined on its slower band;
[docs/track/performance](track/performance) holds that measurement.

**A quick scan of the channels last used (iwd fact 14).** It shortens
a rejoin, and needs the channels kept across a restart, which is state
the station does not otherwise keep. The measurement of the time from a
lost link to an open port decides ([Performance](#performance)).

**The transition table in `abi/`, generated.** A table read by Erlang
alone needs no generator: the dispatch and the test read one term. A
generated table would add a grammar and an emitter for one reader.

**The configuration in the machine's `etc` tree.** FreeBSD's path in
the administrator's namespace too, but the WiFi domain's grant would be
the whole of `etc`, since a grant roots at a directory, and the
machine's other settings would reach a domain that parses the air.

**The firmware's default country.** Joining at once on a board with no
country configured, under the `US` the firmware's `country` reads
before any is set, whose effect on what it transmits is not verified
(F10). Requiring a country costs one
configuration line and keeps the chip from transmitting under rules
nobody chose.

**The firmware on the boot partition**, beside the VideoCore's files.
The WiFi domain would then need a run-time read grant of a slot's
partition, which only the slot writer holds; in the WiFi
application's release the files are read as any application's `priv`
files.

**SDHOST for the card.** Its line is its own, which would make the
legacy controller's sharing irrelevant, but no SD function but `SD1_*`
reaches GPIO 34 to 39 (*BCM2711 ARM Peripherals*, 5.3, p.77).

## Lineage

Which idea came from which system, and what erXos does differently.
The evidence is the survey
(`~/erxos-history/docs-archive/research-wifi-designs.md` at history commit `e38149b`)
and the facts record of iwd ([research-wifi-iwd.md](research-wifi-iwd.md)),
the only window this design has onto iwd.

| Idea | From | What erXos does, and why it differs |
| --- | --- | --- |
| The supplicant asks an agent for the PTK and never holds the PMK | 9front's `aux/wpa` and factotum (`wpa.c:474-520`) | the key holder, a purpose of the vault, which is itself made after factotum (decision 1). It also does SAE's two secret steps, which 9front lacks, and keeps the PMK an exchange agrees, so the WiFi domain holds no PMK of any kind |
| The host runs the handshakes, not the firmware's supplicant | OpenBSD's `bwfm` (`bwfm.c:565-569`) | the same, in Erlang, in a domain instead of the kernel; the firmware's supplicant is never turned on rather than turned off, since the Pi 4's firmware refuses `sup_wpa` ([The chip](#the-chip), "Settings") |
| One program holds the whole station, with no supplicant beside it and no protocol between them | iwd (fact 1); OpenBSD's net80211 | the station is one process whose parts are pure functions, where iwd's are modules around one event loop and callbacks (fact 8) |
| Policy apart from the connection's state machine, and roaming apart from both | Fuchsia's policy component, SME and roam monitor | three functions and one process, where Fuchsia has four components and the protocols between them |
| The legal transitions written once, and nothing else legal | Fuchsia's `statemachine!` (`state/mod.rs:138-150`) | one Erlang term that the dispatch looks up and the exhaustive test covers edge by edge. Fuchsia's fails at compile time; this fails in the landing gate's test, and lists events as well as states |
| The driver seam named after the standard's management requests | Fuchsia's FullMAC translation layer | ten requests and their indications, where wpa_supplicant's driver table has 193 operations |
| A network is its SSID and security class; one profile serves its WPA2 and WPA3 access points | iwd (facts 13, 31, 34); wpa_supplicant's use of `psk` as the SAE password | one entry and one passphrase per SSID; the AKM is chosen per BSS. erXos keeps `key_mgmt` in a block for the administrator who wants to narrow it |
| Failures remembered per access point | wpa_supplicant's ignore list (`bssid_ignore.c:78-99`), FreeBSD, OpenBSD, Fuchsia, Android, iwd (fact 20) | a hold that doubles to 300 s and is compared with the clock, without timers, as iwd's is. iwd's reaches 24 h and wpa_supplicant's 30 min; an unattended board cannot wait that long for an access point that has recovered. The memory is no input of admission, where OpenBSD and Fuchsia fold failures into one score with security |
| A short link counts as a failure | Fuchsia's penalty for a recent short connection (`scoring_functions.rs:13-69`) | one rule, a port that closes within 10 s |
| A failing secret is not retried without end | Android, which disables the network until the user acts; wpa_supplicant's disable for 10 to 300 s (`wpa_supplicant.c:9597-9625`); its test for a likely wrong key (`events.c:5092-5114`) | a hold from the third failure that doubles to an hour and ends with a new secret; never a hold only a person can end |
| The network's own word ends its transition mode | the Transition Disable indication, as wpa_supplicant (`wpas_glue.c:1342-1349`) and iwd (fact 33) honour it | a mark the station applies in the step that accepts the indication and the holder records before it writes, so no failure to write it restores PSK; only bit 0, on an SAE join. With a block of `key_mgmt=SAE` it gives Fuchsia's rule that a WPA3 entry never joins WPA2 (`config_manager.rs:561-582`) |
| Why a network was not joined is state to read, so a front end can ask for the secret | wpa_supplicant's `CTRL-REQ` and iwd's agents, by contrast | a verdict per BSS at `/svc/wifi`; no prompt, no agent and no protocol |
| The port is a state of the layer, and the link follows it | 9front's `blocked` node (`wifi.c:730-745`); iwd's dormant link (fact 28) | the port is `wlan0`'s link in another domain, so the stack cannot send before the keys are in |
| A scan never collides with a join | iwd's queue of radio work (fact 6) | one rule: a scan runs only while the join machine is `idle` or `open` |
| Pure protocol cores fed canned frames; the whole station against simulated air with frame rules; an access point the tests drive | iwd's unit tests and its tests on a simulated radio (facts 57 to 59); Fuchsia's testbed (`wlan/tests/README.md`) | the join machine explored over every sequence; scenarios behind the fake chip; hostapd, by recordings and with generated profiles on the board, as the independent access point |

What iwd says of itself is taken as a warning too. It is bound to one
kernel's interfaces through every layer (fact 60), where erXos keeps
the chip behind one seam. Its documents have drifted from its code
(fact 61), where the table, the verdicts and the AKM rows here are each
one term or one generated fact that the code reads. Its crypto blocks
its event loop while a passphrase is stretched (fact 47), where the
holder derives in another domain. Its secrets are in clear on disk
unless an experimental option is on (facts 31 and 63), and its drivers'
faults are handled by lists of names someone must maintain (fact 55),
which one chip behind one process does not need.

What was weighed and left out, with its reason, is in
[Alternatives considered](#alternatives-considered): a prompt protocol,
a file per network, OpenBSD's join list and its "join any", scores from
estimated throughput, a quick scan of remembered channels and a
generated transition table. Left out where they would have gone: a
generic driver table ([The seam](#the-seam-to-the-station)), stacked
policy services ([The station](#the-station)), FreeBSD's switch between
two choosers of a BSS
([Scanning and the lifecycle](#scanning-and-the-lifecycle)), Fuchsia's
per-network histories and hidden-network probabilities
(`network_config.rs:24-58`), which a block's `scan_ssid` states as a
fact, and software CCMP, which a FullMAC chip does itself.

## Decisions

What lies only in GPL sources, the Pi 4's device tree and Linux's SDIO
and controller drivers, reaches this design only through the clean-room
facts record [research-wifi-pi4.md](research-wifi-pi4.md), and iwd only
through [research-wifi-iwd.md](research-wifi-iwd.md); each was written
by a separate agent who wrote no part of the design, and the design
cites them by fact number. Every other value comes from FreeBSD,
OpenBSD, brcmfmac's ISC sources as FreeBSD carries them,
wpa_supplicant, 9front, Fuchsia's BSD-licensed files and the published
specifications, each cited by file and line or section in
[Sources](#sources); no design or code agent reads the GPL or LGPL
sources. What neither settles is a board fact, left to the board probe
([Facts this design does not have](#facts-this-design-does-not-have)).

Four choices shape the rest, each with its reasons and the alternatives
it was chosen over:

1. **In a release build the key holder is a purpose of the vault,
   `{wpa, Service}`.** The mechanism is the vault's existing one, key
   facets with exact inputs, as written in
   [Credentials](#credentials); the entries live in the vault's
   resources, never as terms. The vault gains the PTK and SAE
   arithmetic over its key resources, an entries section, and three
   fixed-length inputs the air chose. The reason is the vault's own
   rule, that no key enters a domain that uses it
   ([design-system.md](design-system.md#the-vault)): the state slot
   that keeps Bluetooth's bonds
   ([design-system.md](design-system.md#state-slots)) is for a secret
   that must leave the vault at every use, because the controller needs
   the bond's key, which is true of the session's keys and not of the
   PMK or PT. Under this placement the passphrase stays in the
   administrator's session, the WiFi domain holds `wpa_key` alone and
   `wpa_admin` goes to the administrator's session, so no break of the
   parsers yields a password equivalent or enrolls a network.
   * *Rejected: a key domain of WiFi's own,* `wifikeys`, over a state
     slot. It gives the same containment with the vault unchanged, and
     it would keep SAE's new arithmetic and the values the air chooses
     outside the boundary of every principal's keys. It costs one more
     domain, two interfaces served from it, a second key agent beside
     the vault, and entries that are Erlang terms in that domain; the
     vault, a larger trusted component, is taken instead because it
     adds no domain and no second agent.
   * *Development builds only: a file of the WiFi domain's own tree,
     with the holder a process of the WiFi domain.* It is not a release option: the WiFi
     domain would hold every PMK and PT and write the store itself, so
     a break of its parsers could read the password equivalents and
     enroll a network. It is the development build's stopgap, a
     residual that blocks release
     ([Where the holder runs](#where-the-holder-runs)).

   The station's code is the same under all three: W4 and W5 are built
   on the development holder behind the same two interfaces, and only
   the release backend, the vault's edit and the manifest's rows
   differ.
2. **A failing secret is held for a time that doubles to a ceiling of
   one hour,** ended at once by a new secret, as written in
   [Failure memory](#failure-memory). At most 24 attempts a day are
   made with a wrong secret, an impostor's silent exchanges counted
   among them; an outage ends within an hour of the interference. The
   exchanges that exposed a test of the secret are the ones counted,
   which the `secret` class does ([Joining](#joining)). The exact
   ceiling is a policy, not a protocol requirement.
   * *Rejected: hold until the secret changes,* as Android does. It
     makes the fewest attempts, but anyone in range who impersonates
     the access point three times stops the board's WiFi until an
     administrator acts, which lets an impostor disable an unattended
     board indefinitely.
3. **A key a block leaves out has erXos's default block's value:**
   `key_mgmt=WPA-PSK WPA-PSK-SHA256 SAE` and `ieee80211w=1`. A
   passphrase alone joins WPA2 and WPA3, and a block written for
   wpa_supplicant without those keys negotiates PMF and SAE where the
   access point offers them, which wpa_supplicant would not. The
   difference from FreeBSD is toward the stronger join of the same
   network, and it is what lets one `wlankey set` make a network
   joinable. Three things go with it: PSK's exposure to offline
   guessing is stated ([Choosing a network](#choosing-a-network);
   [Security](#security)); SAE-only policy stays expressible, by
   `key_mgmt=SAE` in a block or a Transition Disable mark; and no open
   network is inferred from a missing name, which WF16 holds.
   * *Rejected: wpa_supplicant's defaults,* `WPA-PSK` and no PMF.
     Blocks would mean exactly what they mean on FreeBSD, but WPA3
     would then need a block that says so, and a front end would have
     to write one.
4. **The WPA3 test access point is a Linux host running hostapd, with
   a radio that can serve as an access point.** hostapd's widest
   hardware support, every profile, SAE's recordings for the
   differential test and a monitor interface for the injected frames
   are there; it is one more host to keep. The FreeBSD x86-64 test
   host stays the data peer of [Performance](#performance) and serves
   the `open` profile and the WPA2 ones, over a radio or `wtap` if it
   serves ([Verification](#verification)). W0 to W3 need no access
   point.
   * *Rejected: FreeBSD alone.* hostapd 2.12's BSD driver has no
     operation that sends or receives management frames, so
     unmodified hostapd on FreeBSD cannot run SAE
     (`driver_bsd.c:1752-1790`), and `wpa3`, `transition` and
     `transition-td` need another host whatever radio FreeBSD drives;
     W5 cannot be tested on FreeBSD's driver at all.
   * *Not a test access point: a commodity router set by hand.* It
     costs nothing to buy or keep, but the group rekey period,
     Transition Disable and the refusing twin are then whatever the
     router offers. It may stand in for early bring-up, and the steps
     that need `wpa2-rekey`, `transition-td`, `twin` and the injected
     frames wait for the Linux host.

## Open decisions

1. **A stable `wlan0` address, if the board needs one.** Only if F17
   shows the chip answering an address that cannot be its own (the
   NVRAM's shared one, Broadcom's default, zero or a group address;
   [The chip](#the-chip), "The address") does the chip process make a
   random address, new at each start of the domain, so each restart
   takes a new DHCP lease. A stable address needs a
   board-unique source the WiFi domain does not hold: the firmware's
   board MAC address (mailbox tag `0x00010003`), with the locally
   administered bit set, carried from the root to the WiFi domain, or an
   address kept in the WiFi domain's own files. Either is a path the
   design does not have. Recommendation: settle F17 first; if the shared
   address shows, keep the random address until a user meets the lease
   churn, and then bring the path to the architecture as its own
   question.

## Sources

Read as data on 2026-11-14, and `driver_bsd.c` and `sme.c` of wpa_supplicant 2.12 on 2026-11-15; nothing was built or run. Each file with its
SHA-256.

**OpenBSD 8.0**, `sys.tar.gz` from `https://cdn.openbsd.org/pub/OpenBSD/8.0/`
(`964b1aed7839b86f4e010a0fdd03dcd409e6f569e69fe85f95e5fceb740c2aaf`), ISC:

| File | SHA-256 |
| --- | --- |
| `sys/dev/ic/bwfm.c` | `dffc156382e4d5fbe640faa53a785e38b2dc645f03bb1628e315173ab0ada142` |
| `sys/dev/ic/bwfmreg.h` | `6ac1513bd71baee17eb001b1c741cbaa441cf918d34816b4e0afbc37a82ad637` |
| `sys/dev/sdmmc/if_bwfm_sdio.c` | `134c93f19500ea0c4f6353160457eef4d7ce4ac2758a59fce92f6af0abc1fb21` |
| `sys/dev/sdmmc/if_bwfm_sdio.h` | `0b80829bf35b75815075280b3e28869ece674818b51c3ed4bdf3f8aa3912738e` |
| `sys/dev/sdmmc/sdmmc_io.c` | `bcd96f55a072291da80e04492ab9f381fd089b0113bfd59bf44a2974075991c5` |
| `sys/dev/sdmmc/sdmmc_ioreg.h` | `d574711afcf3ed3faeb575158461104fb1b29866168f1d706e9b1fca6e97bb49` |
| `sys/dev/sdmmc/sdhc.c` | `6676952662d42558f01f6e94899233a323b24a928000033741357834366e4f08` |
| `sys/dev/fdt/sdhc_fdt.c` | `1885343fc852458ad1643e0c438d8ca13278b3cd1b605e80d111ad6f07aa00c7` |
| `sys/net80211/ieee80211_pae_input.c` | `c5f57f3946d8fbf5c6466e77e97322e50d839a3504db7414f6dc9a0c455585ee` |
| `sys/net80211/ieee80211_crypto.c` | `0f9c541ab0fbcdbeb5000ca8b64432191fc876770a39d389e8d4a07b00cf3627` |
| `sys/net80211/ieee80211_node.c` | `6842049c5483eba99bf64d6f3898ec60e8c762e9906acbee556ddb5ffcb79af2` |

**FreeBSD releng/15.1**, commit `95719d8a895bf8170851e9844d9b4092b1d2b6fe`,
from `https://raw.githubusercontent.com/freebsd/freebsd-src/`. The
`brcmfmac` files are FreeBSD's copy in
`sys/contrib/dev/broadcom/brcm80211/brcmfmac/`, each headed
`SPDX-License-Identifier: ISC`, checked before it was read; Linux's tree
was not read.

| File | SHA-256 |
| --- | --- |
| `sys/arm/broadcom/bcm2835/bcm2835_sdhci.c` | `28c9af6fa2f549dbfc5bd239b0edd592da2df83833e021f76ff599826d8de56f` |
| `sbin/ifconfig/ifieee80211.c` | `2365247694a5fce50962a24cc05d3c3db25b64a2526b3d67924b84002dea8261` |
| `sys/net80211/ieee80211_ioctl.c` | `6de2c2d714b01a491373005baa8ae9ef81d56e80f08af44f173cae315f4f2c66` |
| `brcmfmac/bcmsdh.c` | `cec9e1a48113b009562d55348e69bfc55bd97caf1baa49fea237ec323988d8d3` |
| `brcmfmac/cfg80211.c` | `bc08b5b8ca4afef281a53a43610afdf7903ad11106dccd19202afce9c69974bd` |
| `brcmfmac/chip.c` | `38a2c3e657bdae2467f6077381fbe7171ea0b7fa9bd88a2e10d9a1225c39efbc` |
| `brcmfmac/core.c` | `6be9e2f7ca8bab0b2e747c20d22efed99f1b0b93adb6c304257c2a12e073973e` |
| `brcmfmac/common.c` | `a9d04f5f739c6b04502c5846a2c3602a4b543f66e5240e80f02b619a047bdcd3` |
| `brcmfmac/feature.c` | `6afeeeab48e2907b8f9b2f7cb6c9999fdf25c565b09847a1e6d9385d80b59b8d` |
| `brcmfmac/feature.h` | `809332a24eb3135eab24a17c9e54057284b5f5809148dcbe940bc13c157ca719` |
| `brcmfmac/fweh.h` | `d36dbcf93b7aa789d1988463915880c20405d8fa09733e021b69675d7bb7ca2c` |
| `brcmfmac/fwil_types.h` | `fa2f1b88f6b33c92a39a86bf4cfda9f368cf025347e03cf4614de9d7be46456d` |
| `brcmfmac/of.c` | `0e80aada2e487c7402aa610a3509a1d16976841250919220e592c7add2303bc4` |
| `brcmfmac/sdio.c` | `74491e8fa7326dacc9049821ed74bec2ac55338443793735e5c3bf8f3f0963ab` |
| `brcmfmac/cyw/core.c` | `46c89a25abefa2adc3445fd1408dd7643bf992f74783b3bc821fa32a29f6b107` |
| `brcmfmac/cyw/fwil_types.h` | `e700b02a130f543f12a238928f84ec9b70b238750ca15d3dfb7570b73bf4973c` |
| `brcmfmac/wcc/core.c` | `a9ce6bb39905dcbf13e4276adc7563c8e20a57768070646abcab48f6c2199885` |

**FreeBSD release/15.1.0**, from
`https://raw.githubusercontent.com/freebsd/freebsd-src/release/15.1.0/`,
read 2026-12-07 for the reason a leaving station sends ([Leaving as the
stack stops](#leaving-as-the-stack-stops)):

| File | SHA-256 |
| --- | --- |
| `sys/net80211/ieee80211.h` | `d0ed96adf7d3e5afcc4debe25c57286db4dd54381b7589549ffecf3a2d325c99` |
| `sys/net80211/ieee80211_sta.c` | `9df0ac3ff4015239e478b593a0e3a45ddee834c24888ceb513285a7e5d28ea91` |
| `sys/net80211/ieee80211_proto.c` | `ef1f4ac0ea1d2f189c3dcb7137a75daf0aabd9b784560d7bac3d75b18f1df704` |

**wpa_supplicant 2.12**, `https://w1.fi/releases/wpa_supplicant-2.12.tar.gz`
(`08e23937e16d0155e55cab2b51f51fbe10d80a1aa91c4e15442645059b737ef6`),
BSD-3-Clause:

| File | SHA-256 |
| --- | --- |
| `src/common/sae.c` | `1659342bbfd2ed5b0fa496cbe1feb67bbd1fff5bcd7c313724bbb140a90d8bb8` |
| `src/common/sae.h` | `11a600cf2e26ab6068ae494a3a81453f083d766f5915338902df047bc4251392` |
| `src/common/dragonfly.c` | `e6bc9cc23f21836069941cb80b9ff3d3b93ac192e3af4abcf041b8b40b425eb2` |
| `src/common/wpa_common.c` | `215b2e978ef630124f0b04cde551137b26bc29d625a58c2e63582474af81d48a` |
| `src/common/ieee802_11_defs.h` | `cfb1b7760c209b3b2d2fe60faebb2034a0e7e19574bc3f8a0f7a726eb38629ab` |
| `src/common/common_module_tests.c` | `e3879a57df7f7406bdd0c95586657a9067661b06f19889f8c03198e2694bde8c` |
| `wpa_supplicant/wpa_supplicant.c` | `38711194c4e60c05244e863cecff6acd13351a871eac46411662ef3291025364` |
| `wpa_supplicant/events.c` | `18ced492b8a1057b2ccdbf9893e5fc47e73ec161875eb4ae6bb3d5ffdc2b5596` |
| `wpa_supplicant/config_ssid.h` | `34b01fa370d19eba854d3a9764493fed32bd4ac6a84e548a130cf0f8b84c6ed5` |
| `wpa_supplicant/wpa_supplicant.conf` | `6c808ca084ea5bf511e52c437c92670b917fc4c0a82c45e3de8d9551999fe1e8` |
| `wpa_supplicant/wpas_glue.c` | `1070867e9c9037903e2bb08821b2d345ad643dc59d1c9b17ca0e882465947c17` |
| `wpa_supplicant/bssid_ignore.c` | `b4383848a9420d3a82cd71ffabcc8eceb52a49a3cd111c6e1fdd0000e7b30b19` |
| `src/common/wpa_common.h` | `7ec1e0df859452b19f01019d0e0456e79c50bc0a08d3b7b785c033d5f0e16ac6` |
| `src/rsn_supp/wpa.c` | `60275d6bf6babcbdfb30d3469a088acc6b6cb8fe545dbfe102fce3ea03b2ae0d` |
| `src/ap/wpa_auth.c` | `f746f072008236133a9f07dd9c98c6bb99cb49a3417fb7f415d6bbc4e4b89e54` |
| `src/ap/ap_config.h` | `3fee20f622194d6ff88e4af02ef368ab6c7ec3b1cf166fd58ec7601792b7a166` |
| `src/drivers/driver.h` | `109413f73450e8d4dbe6d70a1270c29717056a014b3986d948ca41b183554cf1` |
| `src/drivers/driver_bsd.c` | `c15a94def111e98075814b44a0f379973fa24a679b5cffed070138037fd8f8bd` |
| `wpa_supplicant/sme.c` | `5a01a850c08d7ce637644c33e165c5ebb38fb71567b2779ba51e8947e7c4afc8` |

**Other stations,** read as data on 2026-11-15. The survey,
`~/erxos-history/docs-archive/research-wifi-designs.md` at history commit `e38149b`, lists every file
read from wpa_supplicant, OpenBSD, FreeBSD, 9front, Fuchsia, Zephyr and
the vendors' documents with its SHA-256, and this design cites those
files as the survey does. Two it cites for a construction of its own:
9front's `sys/src/cmd/aux/wpa.c`
(`358c5c7167c7db4a1d5124bd350066837631a4864bf2c7098d449a047d82a269`, MIT,
commit `303bbdba4fc9bc9dc178aa3104e6e0d162c93055`), the conversation
with factotum, and Fuchsia's
`src/connectivity/wlan/lib/sme/src/client/state/mod.rs`
(`3c46ff9e81af2c66f540d91a790b45ce3c09671a69d2f01d42bce15b3ee493c6`,
BSD-style, commit `0f3b770945f24131db76f7e3920011b03efcee4e`), the
declared transitions. FreeBSD's `sbin/ifconfig/ifconfig.8`
(`745effccdbede31d74eb7f617b92ea68439ca3e91f8d72dab402d6a594c1466e`)
gives `ssid -`. iwd is cited only through the facts record
[research-wifi-iwd.md](research-wifi-iwd.md), written from iwd 3.12 by
a separate agent; no iwd file was read for this design.

**SD Specifications Part E1, SDIO Simplified Specification version
3.00**, 2018-07-25, SD Card Association
(`9e4ec3d5a003a27c1eb5721cb12e1827c022ebb989c686e3f10c989fb27adf74`),
cited as "SDIO" by section and printed page; read as a reference and not
copied.

**Raspberry Pi firmware-nonfree**, branch `trixie` at commit
`b1833f18a816cf8fd73ca86e27f9eecea11bf991` (2026-11-23, "Update 43455
(Pi 5, 4B, 3B+) firmware to 7.45.286"), from
`https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/`, the
files the fetch step pins (`deps.lock`'s
`cypress-wifi-cyfmac43455-firmware`, `cypress-wifi-cyfmac43455-clm` and
`cypress-wifi-brcmfmac43455-nvram`) and those the design reads:

| File in `debian/` | SHA-256 |
| --- | --- |
| `added-firmware/cypress/cyfmac43455-sdio-standard.bin` | `eaff8d2b6d2501bb5c477ba343900c7487af915898eac13bc91b33b1285dadce` |
| `added-firmware/cypress/cyfmac43455-sdio.clm_blob` | `9823842cae9fb9a5dd1e5fb31f595516ec7deee341354bef30bb3026eee29cc1` |
| `added-firmware/brcm/brcmfmac43455-sdio.txt` | `ca709be81a78bdb6932936374f39943acbd7af07fae6151011127599a3ce9e3d` |
| `added-firmware/cypress/README.txt` | `d0d4baf89f30ffa4eb4b7af2a27818a6e1cb6e70bd1d82ffe854b0c6cc50f02f` |
| `copyright` (the Cypress license, l.2139 onward) | `07082fd0bb65e32c73af39a2292dd6c83f169be7427d338ba1fe34f9b86c0e30` |
| `rpi-brcmfmac.conf` | `2b47d6bb8dbe491be5e7f9b9b2862d12eb82eab6628319a239b1a127d1c22499` |

**FreeBSD ports**, `freebsd/freebsd-ports` at commit
`1d778b26492de5de0143c4555e8de86ce2cdadfb`:
`net/wifi-firmware-kmod/Makefile.inc`
(`922a7e7427783b1062cb344daaa71ccfc47055c7c395ee38d8860ed23b96fcbe`),
line 20, how a vendor firmware's license is accepted.

***BCM2711 ARM Peripherals***, build 2022-01-18
(`d6e16ea089a1716e80621f99a26e130a2379f0a81d945dc22e4f80dc49dcdc78`):
sections 4.2.1.3, 5.3 and 6.2.

**The Raspberry Pi firmware's wiki**, `raspberrypi/firmware.wiki` at
commit `c9e615a74d377a7e94ac2140336d1352941ef9a2`,
`Mailbox-property-interface.md`
(`1197d7f52ae2ce6b731bb1ea8e1fce93df4395983629994069e71d498160dd8b`),
read on 2026-12-03: the board MAC address tag (lines 80-87) and the
clocks (lines 235-255, 363-375).

The OpenBSD 8.0 files above were read again on 2026-12-03 from the same
`sys.tar.gz`, whose SHA-256 and whose files' SHA-256 match the tables,
for the bring-up's ROM, RAM, mailbox and CLM lines; a copy of OpenBSD's
`src` at a later commit, `928113c8`, has other line numbers and is not
what this design cites. On 2026-12-04 the tarball was fetched again,
its SHA-256 matching, and the design's citations into
`ieee80211_node.c`, `ieee80211_crypto.c` and `ieee80211_pae_input.c`
were checked against it; brcmfmac's `fweh.h` was fetched again from
FreeBSD's commit above, its SHA-256 matching the table, for the event
numbers and the flags' link bit.

**In the tree:** OpenSSL 3.5.9's `crypto/ec/ec_curve.c`,
`crypto/ec/ecp_nistz256.c` and `crypto/ec/asm/ecp_nistz256-armv8.pl`, and OTP 29.1.2's `lib/crypto`, each recorded
in its `ORIGIN.md`; the facts records
[research-sdhci-bcm2711.md](research-sdhci-bcm2711.md) and
[research-wifi-pi4.md](research-wifi-pi4.md), the second written from
Linux v7.3.4 on 2026-11-15, whose sources and their SHA-256 it lists.
