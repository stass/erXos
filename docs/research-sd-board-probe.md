# The Raspberry Pi 4's SD controller on the board: the probe's first run

A point-in-time record of one run of the board probe that
[design-storage.md](design-storage.md#the-board-probe) describes, its
read-only part. It records what the controller and the card reported; it
decides nothing. A result that contradicts the design is listed at the end
for the design to take up.

## The run

* **Date:** 2026-11-30 (the board's clock was unset and read 2026-12-01 UTC).
* **Host:** Apple Silicon Mac, macOS 27.0; the board's console through a
  Glasgow UART at 115,200 baud; the board netbooted over HTTP from the Mac.
* **Board:** Raspberry Pi 4 Model B Rev 1.2, 4 GB, board revision `c03112`
  (from the bootloader's and the tree's lines).
* **Firmware:** `start4.elf` build `a86983925695a7e63166327d7c002d64040ed31d`,
  Sep 14 2026, as the firmware prints it; boot mode HTTP (`07`), boot order
  `f17`; the bootloader printed `uSD voltage 3.3V` before the HTTP boot.
* **How the board got here:** the previous system ran from the card; it was
  rebooted with `reboot` on the console, with no power cut, and the board's
  bootloader then loaded the probe build over HTTP. So "the state the
  firmware leaves" below is the state after an HTTP boot that followed a
  reboot without a power cut. A boot from the card, and one after a power
  cut, were not run.
* **Card:** an SDXC card of 124,735,488 sectors (59.48 GiB), high capacity,
  holding an erXos card whose first boot has grown `/data` to its end.
* **Build:** branch `sd-probe` at commit `56901c27e`, a development build of
  `tools/erx pack --platform raspi4b --medium`, with the storage domain's
  start arguments in `config/manifest/development.txt` given
  `-erx_blk sd_probe true` for this build only (not committed).
* **Code:** `erlang/apps/erx_blk/src/erx_blk_sd_probe.erl`, which reads the
  SD record's registers before the driver's start writes any, and again
  after the start, then reads the card through `erx_blk` 60 s later. It
  makes no write request and no register write of its own.
* **Raw log:** `~/erxos-history/sd-board-probe-2026-11-30/console-boot.log`
  (the console from the reboot on); the probe's lines are records 27 to 59
  of the system log in it.

Register fields below are decoded by the field definitions of
`hw/svd/sdhci/sdhci.svd`. The high capabilities word at `0x44` has no fields
in the SVD; its decoding below is from the SD Host Controller Simplified
Specification's layout as remembered, not read in this task, and is marked
unverified.

## What the controller reports

| Register | As the firmware left it | After the driver's start |
|---|---|---|
| `slotisr_ver` (`0xFC`) | `0x10020000` | the same |
| `capabilities` (`0x40`) | `0x45EE6432` | the same |
| `capabilities1` (`0x44`) | `0x0000A525` | the same |
| `present` (`0x24`) | `0x1FFF0000` | the same |
| `control0` (`0x28`) | `0x00800000` | `0x00000FC2` |
| `control1` (`0x2C`) | `0x00000000` | `0x000E0207` |
| `control2` (`0x3C`) | `0x00000000` | `0x00000000` |
| `interrupt` (`0x30`) | `0x00000000` | `0x00000000` |
| `irpt_mask`, `irpt_en` | `0x00000000` | `0x77FF0033` |
| `blksizecnt` (`0x04`) | `0x00000000` | `0x00000200` |

* **Version:** specification version field 2 (SD Host Controller 3.00),
  vendor version 16 (`0x10`).
* **Capabilities, low word:** base clock 100 MHz; timeout clock field 50
  with the unit bit clear, which the specification reads as **50 kHz**;
  maximum block length field 2 (2,048 bytes); 8-bit bus 1; **ADMA2 1**;
  high speed 1; SDMA 1; suspend and resume 1; 3.3 V 1, 3.0 V 0, 1.8 V 1;
  **64-bit system bus 0**; asynchronous interrupt 0; slot type 1 (embedded).
* **Capabilities, high word** (unverified decoding): `0xA525` sets bits 0
  (SDR50), 2 (DDR50), 5 (driver type C), 8 and 10 (a re-tuning timer field
  of 5), 13 (tuning for SDR50) and 15 (re-tuning mode); SDR104 (bit 1) is
  clear and the clock multiplier (bits 16 to 23) is 0.
* **Present state, both times:** card present, card stable and card-detect
  pin level all 1, write-protect level 1, DAT[3:0] all high, CMD high, no
  command or data inhibit. Whether these bits follow removal and insertion
  was not tested: that needs the card taken out by hand.
* **As the firmware left it:** bus power off (`POWER_ON` 0, voltage 0); the
  internal and card clocks off, divider 0, timeout field 0; host control 1
  clear, so `HISPD` 0 and 1-bit bus; host control 2 clear, so 1.8 V
  signalling off (`S18_ENABLE` 0) and no UHS mode; no interrupt enabled or
  pending. `control0` bit 23 is set, a bit no field of the SVD names.
* **After the driver's start:** 4-bit bus, the card-detect test bits, power
  on at 3.3 V (voltage 7); internal clock enabled and stable, card clock on,
  divider 2, so 100 MHz / (2 x 2) = 25 MHz; timeout field 14 (`0xE`); the
  driver's interrupt set enabled.
* **The data timeout `0xE` gives:** 2^27 periods of a 50 kHz clock, which is
  2,684 s by the word. The clock does not run at 50 kHz: see the second run
  below.

## What the card reports

* The start identified the card at 25 MHz on a 4-bit bus and logged its cache
  `flushed`: the start found Cache Enable set after its CMD0, flushed the
  cache and turned it off, the cache option being off. The system the board
  ran before the reboot, from the card, logs its cache `on` (its build turns
  the option on), and it logged `on` again when the board went back to the
  card after the run. So Cache Enable, set by the system before, outlived a
  reboot without a power cut, the HTTP boot and the start's CMD0. The
  register set as the firmware left it, before any CMD0, was not read.
* **Free range at the card's end:** none. The grown end the table module
  derives for this capacity is 124,735,488, the capacity itself (a multiple
  of 2,048 sectors), so `/data` ends at the card's last sector and no sector
  lies outside every partition at the end. The probe therefore ran none of
  the steps that write.
* **Timed read:** 8,192 sectors from sector 0, in requests of 1,024 sectors,
  in 583,285 us, 7,022 KiB/s, at 25 MHz with programmed I/O, 60 s after the
  start. The bus moves 12.5 MB/s at most at this clock, so the read used
  about 57 % of it. This does not settle the base clock: a card clock of
  50 MHz would also allow it. The timed slow read at 400 kHz that the design
  names would.

## From the firmware's tree

* The root printed the controller's DMA range from the tree it was handed:
  `/emmc2bus/mmc@7e340000: coherent 0 range 0x0 0xc0000000 0x3fffffff`.
* The firmware's clock rates (mailbox clock 12 and the core clock) and the
  expander lines were not read: the probe runs in the storage domain, which
  holds no firmware mailbox.

## Not run

| Step of the design | Why |
|---|---|
| 25 MHz with and without the 6 us spacing, verifying written blocks | writes; no free range |
| a restart in the middle of a write | writes; no free range |
| one unit's erase timed | writes; no free range |
| the Performance Enhancement register set before CMD0 | not built: after a reboot without a power cut the card is still selected at the previous system's address and bus width, which the start does not know, so reading it before CMD0 needs a deselect, a new address and a width agreed outside the driver's plans |
| CMD8 with an unsupported supply, command inhibit before and after the CMD reset | needs commands outside the driver's plans, not built |
| the Maximum Current Capabilities word (`0x48`) | not in the SVD |
| card detect following removal and insertion | needs the card moved by hand |
| anything else answering inside EMMC2's 4 KiB page | the record's window is 256 bytes |
| high speed: the CMD6 check status, the 50 MHz divider, blocks at 50 MHz | not built |
| the firmware's clock rates and expander calls | the storage domain holds no mailbox |

## The second run: the deliberate data timeout and the slow read

* **Date:** 2026-11-30, the same board, card and host as the first run, two
  netboots in a row, each after `reboot` on the console with no power cut,
  then a third reboot that fell through to the card (the HTTP server
  stopped), whose start logged the card's cache `on` again.
* **Builds:** branch `sd-probe` at `09789ba84` (run 2a) and `8ba36c584`
  (run 2b), each `tools/erx pack --platform raspi4b --medium` with
  `-erx_blk sd_probe true` added to the storage domain's start arguments
  for that build only (not committed).
* **Raw logs:** `~/erxos-history/sd-board-probe-2026-11-30-timeout/`,
  `console-run1.log` (2a) and `console-run2.log` (2b).
* **Sources read:** SD Host Controller Simplified Specification 4.20
  (SHA-256 `e430d1d149696580274f876d1cc0624bc9b9dffc4e5a62cd76f1f658f3e6667d`) and Physical Layer Simplified Specification
  9.10 (SHA-256 `ee86b20ec02b30797f14ceaf9f760feadb321de12cceb278b917aab7a65380e3`), the copies in `~/Downloads/sdcard`.
* **Method, and why it cannot write the card.** At the end of the start,
  before any request, the device process sets the data timeout counter
  (Host Controller 2.2.16, p.73: counter C gives 2^(13 + C) periods of the
  timeout clock) and issues CMD13, SEND_STATUS, with Data Present Select
  set and the direction read, one 512-byte block
  (`erx_blk_write:sd_probe_timeout_plan/1`). CMD13 is an addressed command
  with no data (Physical Layer 4.7.4, p.103), so the card answers its
  status and sends no block; the controller waits for one and raises Data
  Timeout Error, its fourth condition, a read data timeout (Host Controller
  2.2.19, p.84). The direction is read (2.2.5, p.42), so the controller
  never drives the data lines, and no command that writes is issued. After
  each, the data line is reset (3.10.1, p.184) and a plain CMD13 asks the
  card's status. The slow read is 32 CMD17 reads of sectors 0 to 31 at the
  400 kHz identification clock (divisor 250 of the base clock) and again
  at 25 MHz (divisor 4), on the 4-bit bus the start set, not the 1-bit bus
  the design names, which would need an ACMD6 outside the plans; the
  difference of the two times is 32 x 1,138 clocks x (250 - 4) / base.
  Then the start's clock, and with it the counter `0xE`, is set again.
* **Run 2a:** with a 1 s wait, no data timeout came at counters 0, 1 or 2
  (each wait ended at its 1 s deadline, 1,000,948 to 1,001,432 us); the
  status after each was R1 `0x900`, the transfer state, ready for data.
* **Run 2b:** with a 20 s wait:

  | Counter | Periods | Data timeout after | Timeout clock it implies |
  |---|---|---|---|
  | 0 | 2^13 | 8,192,063 us | 999.99 Hz |
  | 1 | 2^14 | 16,383,778 us | 1,000.0 Hz |

  The difference of the two, 8,191,715 us for 2^13 periods, gives
  1,000.04 Hz with the fixed time of the issue and the interrupt removed.
  The status after each was R1 `0x900` again, and the driver then served
  the boot as usual (the first run's timed read and free-range lines
  repeated). **The timeout clock runs at 1 kHz, 50 times slower than the
  capabilities word's 50 kHz**, and `0xE` gives 2^27 ms, about 134,218 s
  (37 hours). The 1 kHz is measured at a 25 MHz card clock only.
* **Slow read:** 32 blocks took 101,703 us at divisor 250 and 12,177 us at
  divisor 4 (2a), and 101,658 us and 12,358 us (2b), reading the same
  bytes at both clocks each time; the base clock they imply is
  100,064,070 Hz and 100,317,312 Hz. The clocks the model leaves out (the
  response delay, the card's access) make that figure a little low if
  anything, so **the base clock is 100 MHz**, as the capabilities word says.

## The third run: the timeout clock at the identification clock

* **Date:** 2026-11-30, the same board, card and host, one netboot after
  `reboot` on the console with no power cut, then a second `reboot` with
  the HTTP server stopped, which fell through to the card (its start
  logged the card's cache `on`).
* **Build:** branch `sd-timeout` at `0760d82a6`, `tools/erx pack
  --platform raspi4b --medium` with `-erx_blk sd_probe true` added to the
  storage domain's start arguments for that build only (not committed).
* **Raw log:** `~/erxos-history/sd-board-probe-2026-11-30-timeout-400khz/console.log`
  (records 52 and 53 of the system log are the two timeouts).
* **Method:** as the second run's, at counter 0 only: one deliberate data
  timeout at the start's 25 MHz card clock (divisor 4), then the clock
  set to the 400 kHz identification clock (divisor 250) and one more
  there, before the slow read.

  | Card clock | Counter | Data timeout after | Timeout clock it implies |
  |---|---|---|---|
  | 25 MHz | 0 | 8,191,572 us | 1,000 Hz |
  | 400 kHz | 0 | 8,191,847 us | 1,000 Hz |

  The status after each was R1 `0x900`. The slow read repeated the
  second run's, 101,690 us at divisor 250 and 12,167 us at divisor 4, a
  base clock of 100,067,424 Hz.
* **Result:** the timeout clock does not follow the card clock: it runs
  at 1 kHz at a card clock 62.5 times slower, within 275 us of the time
  at 25 MHz, which the slower command and response at 400 kHz account
  for. With the second run's two counters, the timeout clock of this
  board's EMMC2 is a fixed 1 kHz, 1/100,000 of the 100 MHz base clock.

## Against design-storage.md

* "The data model", the controller bounding each busy period, and "The
  board probe": the interval `0xE` gives "must exceed 500 ms and lie well
  below 18 s". By the capabilities word's timeout clock, 50 kHz, it is
  2,684 s, so as the controller reports itself the counter bounds no busy
  period before the 18 s answer bound. Either the field misstates the clock
  (a deliberate data timeout settles it) or the driver needs a smaller
  counter value; the design should name which, once timed.
* "What this rests on" for high speed: the firmware left `HISPD` clear, as
  the design needs, after this HTTP boot without a power cut.
* 1.8 V signalling at hand-over: off, as the design's start requires.
* ADMA2: the controller offers it, with 32-bit addressing only (64-bit 0),
  and the tree gives a DMA range of the first GiB at bus address
  `0xc0000000`. The two other questions of the open ADMA2 decision, whether
  the controller fetches the table at the address write and how it reports
  a length mismatch, need a trial this run did not make.

* From the second run, "The data model" (~466-480), the start sequence's
  step 3 and "The board probe" (~1881): the timeout clock runs at 1 kHz,
  not the 50 kHz the capabilities word names, so `0xE` gives 2^27 ms, about
  37 hours, and the controller bounds no busy period the driver meets.
  The design's statement that the capabilities word makes the counter
  right does not hold on this board, and its check of `0xE` against
  500 ms and 18 s fails high. At 1 kHz the counter's smallest value, `0x0`,
  gives 8.19 s, and each step doubles it (16.4 s, 32.8 s): `0x0` is the
  only value above the 1 s cache flush bound and below 18 s, and there is
  no value between 1 s and 8 s. The fix this record suggests, for the
  design to decide: the platform record's SD entry carries the measured
  timeout clock (1 kHz), as the design already lets it carry `clock` for
  the base clock, and the driver sets the smallest counter whose
  interval exceeds the longest busy it may meet (1 s), which is `0x0` on
  this board. Whether the rate follows the card clock was not measured
  (both deliberate timeouts ran at 25 MHz); one timed timeout at 400 kHz
  would settle it before the fact goes into the record.
* From the third run: the 1 kHz is the same at a 400 kHz card clock, so
  it does not follow the card clock, and the fix the second run suggests
  holds at every card clock the driver sets.
* "The controller's clock" and the base clock: the timed slow read gives
  100 MHz, as the capabilities word says, so the platform record needs no
  `clock` for the SD unit.
