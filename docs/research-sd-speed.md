# Research: faster SD on the Raspberry Pi 4 (EMMC2)

Date 2026-11-30, macOS, `dtc` 1.8.1. Clean room: no Linux, U-Boot or QEMU
source read. **PL** = SD Physical Layer Simplified Spec 9.10; **HC** = SD
Host Controller Simplified Spec 4.20; **F** = FreeBSD `release/15.1.0`;
**DT** = `src/bcm2711-rpi-4-b.dts` (decoded build dtb, its line numbers);
**RPi** = Raspberry Pi documentation at `fe7c6725`. erXos today: 25 MHz,
3.3 V only, no firmware access (`docs/design-storage.md` 986-1012).
The source copies named `src/...` below are kept outside the tree, in
the research scratch directory `research-sd-speed/src/`, pinned by the
hashes of [Sources](#sources); the FreeBSD files are the same files, by
hash, that [design-storage.md](design-storage.md#references) pins.

**Correction on re-checking PL Table 4-13 (p.86).** Bits 287:272 are
"Reserved for Busy Status of functions in group 1": no busy bit for High
Speed is defined, so item 1's "bit 273 = HS busy" does not hold. A busy
group 1 function shows only as a set (mode 1) that returns the current
function number (PL 4.3.10.4.1, p.86), which step 2's check already
catches.

**Correction on re-checking PL 4.13.1.8.2 (Table 4-62, p.144).** Class
10 promises at least 10 MB/s under its measurement conditions, not more
than 12.5 MB/s, so section 3's "the bus (12.5 MB/s) is below what any
C10 card writes" does not follow; which of bus and card limits a given
card is for measurement.

## 1. High Speed (SDR25 timing at 3.3 V, 50 MHz)

**Card side.** High Speed is function 1 of CMD6 group 1; at 3.3 V group 1
offers only functions 0 and 1 (PL Table 4-11 and text, p.81). CMD6 needs
SCR `SD_SPEC` >= 1.10 or CSD CCC bit 10, runs in transfer state, reads a
512-bit status block, timeout 100 ms; a status CRC error means
power-cycle (PL 4.3.10.1, p.78).

Sequence:

1. **Check**: CMD6 argument `0x00FFFFF1` (mode bit 31 = 0, group 1 = 1,
   others 0xF). Status bits 415:400 = group 1 support (bit 401 = HS;
   status byte 13 bit 1); bits 379:376 = the function the card *would*
   switch to (status byte 16 low nibble; 0xF = invalid); 511:496 = max
   current, 0 = error (PL 4.3.10.2, 4.3.10.4, pp.80-85). Bits 375:368 =
   data structure version; if 01h, busy bits 287:272 are valid
   (bit 273 = HS busy) and a busy function must not be set
   (PL 4.3.10.4.1-2, p.86).
2. **Set**: argument `0x80FFFFF1`. Success iff bits 379:376 read back 1; a
   busy function returns the current function, an invalid selection 0xF
   and nothing changes (PL 4.3.10.3, p.80).
3. **Timing**: the card switches within 8 clocks after the status end
   bit; the host may raise the clock at least 8 clocks after the
   transaction ends (PL 4.3.10.1, Figure 4-14). Interrupt latency alone
   exceeds that, so no explicit delay is needed (inference).
4. **Host**: then set Host Control 1 (0x28) bit 2 *High Speed Enable*
   (output on the rising edge, "up to 50MHz"; HC 2.2.11, p.60) and change
   the clock: stop SD clock, clear PLL enable, set divider, enable, wait
   Internal Clock Stable (HC 3.2.3, p.155). The host capability is
   Capabilities (0x40) bit 21 *High Speed Support* (HC 2.2.26, p.103).
   One card per bus (PL 4.3.11, p.89) holds on the Pi.

**FreeBSD.** If `scr.sda_vsn >= 1` and CCC bit 10, a mode-0 CMD6 with
`switch_res[13] & (1 << 1)` marks the card HS-capable at `SD_HS_MAX`
50 MHz (F `mmc.c` 1704-1714; `mmcreg.h` 516-529); the host is HS-capable
iff Capabilities bit 21 (F `sdhci.c` 974-975; `mmc.c` 1536-1537).
`mmc_set_timing` sends mode 1, accepts only `(switch_res[16] & 0xf) == 1`,
then sets host timing (`mmc.c` 717-741, 908-930); the HS bit follows the
timing (F `sdhci.c` 2852-2856); the clock rises only after success
(`mmc.c` 2240-2243). Busy bits are not read. EMMC2 has no quirks, so its
capabilities come from the hardware (F `bcm2835_sdhci.c` 129-135;
`sdhci.c` 885-894); the glue's own HS caps word (312-316) applies only
with `SDHCI_QUIRK_MISSING_CAPS`. **Whether EMMC2's Capabilities bit 21 is
set is not verified**: read 0x40/0x44 on the board.

**Failure.** FreeBSD prints "failed to set … timing" and `continue`s,
skipping the clock change: the card stays at default speed (`mmc.c`
2213-2218). A card that switches but then fails at 50 MHz has no fallback
in the FreeBSD code read. CMD6 mode 1 function 0, CMD0 or a power cycle
returns the card to default speed (PL 4.3.10.1). Suggested rule (not from
a source): verify the switch with one data read (ACMD13 or SCR) at
50 MHz; on error clear the HS bit, drop to 25 MHz, CMD6 function 0 (or
CMD0 and re-identify), and remember the card for this boot.

## 2. UHS-I (SDR50 100 MHz, DDR50 50 MHz DDR, SDR104 208 MHz)

**Voltage switch.** UHS-I needs 1.8 V signalling, which is negotiated
only during initialization: ACMD41 with HCS=1 and S18R=1 (bit 24),
repeated with the same argument until ready; if the ready response has
S18A=1, send CMD11 (PL 4.2.4.1, Figures 4-5/4-6, p.47). No CMD11 response means power-cycle (PL 4.2.4.4, p.48).
Card-side switch timing is blank in the simplified PL (4.2.4.2-3). The host procedure is HC 3.6.1 (pp.164-165):
CMD11 R1 → stop SD clock → DAT[3:0] must read 0000b → set Host Control 2
bit 3 *1.8V Signaling Enable* → **wait 5 ms** → if the controller cleared
the enable, fail → restart SD clock → **wait 1 ms** → DAT[3:0] must read
1111b. Any failure: **cut card power** and re-initialize with S18R=0
(HC 3.6.1 step 12). Then CMD6 group 3 (driver strength), group 4 (power
limit), group 1 (mode 2 SDR50, 3 SDR104, 4 DDR50) (PL Figure 4-6,
Table 4-11).

**Tuning.** CMD19 (tuning block) is needed in SDR104 and in SDR50 when the
host's Capabilities bit 45 *Use Tuning for SDR50* is set (HC 1.16, p.28;
PL 4.2.4.5, p.48: 40 CMD19 within 150 ms). The spec names no tuning for
DDR50; FreeBSD nevertheless tunes DDR50 when tuning methods exist (F
`sdhci.c` 1493-1495).

**Controller bits.** Capabilities high word: bit 32 SDR50, 33 SDR104,
34 DDR50, 45 Use Tuning for SDR50, 47:46 re-tuning modes, 43:40 re-tuning
timer (HC 2.2.26). Preset values at 0x60-0x6E, one per mode, selected by
1.8V enable, HS enable and UHS Mode Select (HC 2.2.32, Tables 2-43/2-44,
p.117). **EMMC2's actual high-word bits and preset values: not verified.**

**The Pi 4 board.** `emmc2` has `vqmmc-supply` 0x1f, `vmmc-supply` 0x20
and no `sd-uhs-*`, `cap-sd-highspeed` or `no-1-8-v` (DT 1571-1580). 0x1f
is `regulator-gpio` "vdd-sd-io", 1.8 V when the GPIO is high, 3.3 V when
low, settling 5000 us (DT 1847-1859); 0x20 is fixed 3.3 V "vcc-sd"
(DT 1861-1870). Both GPIOs are on the `raspberrypi,firmware-gpio`
expander, lines "VDD_SD_IO_SEL" (4) and "SD_PWR_ON" (6) (DT 1485-1490),
reached only through the firmware mailbox. So **the board can signal at
1.8 V and power-cycle the card, but only via the firmware**. Raspberry Pi
documents the Pi 4 running its own cards at **DDR50**
(RPi `accessories/sd-cards/about.adoc` 8, 32-35). The bootloader can
switch SD power off itself (RPi `eeprom-bootloader.adoc` 208-218,
`SD_OVERCURRENT_CHECK`), and by default uses "SD High Speed modes"
(`SD_QUIRKS` 0x1 limits to 12.5 MHz, 222-238); which mode and voltage it
leaves the card in is not documented (not verified).

**FreeBSD on BCM2711: no UHS-I.** `bcm2835_sdhci.c` provides no
`set_uhs_timing`, `switch_vccq`, `tune` or `retune` (DEVMETHODs 820-850),
so `sdhci_init_slot` strips every UHS mode and 1.8 V signalling
(F `sdhci.c` 1002-1012, 1018-1032, 1072-1084). Beyond that, F `mmc.c`
never sends S18R or CMD11 for SD, and `mmc_set_timing` accepts only
normal and HS for SD (908-920): FreeBSD 15.1 has no SD UHS-I on any host.
Its best on the Pi 4 is HS, 50 MHz, if the Capabilities bit is set.

## 3. A2, cache, command queue, and the real limit

A2 means >= 4000/2000 read/write IOPS and >= 10 MB/s sequential write
*with* command queue and cache enabled; with both disabled the card only
owes A1 (1500/500 IOPS) (PL 3.11 p.29; 4.16.1.2 p.175). A2 performance is
measured only at DDR50 40 MHz, SDR50/SDR104 80 MHz or UHS-II, "N/A" at
default and high speed, and the host must use that frequency or higher to
be assured it (PL Table 4-72, 4.16.2.1-3, p.176). So A2 does not require
UHS-I to *use* cache and CQ (card functions, not bus modes; their enabling,
PL 4.17/4.19, was not read here), but its promise holds only at UHS-I.
The cache makes data volatile until flushed (PL 3.12).

Sequential throughput is the minimum of bus and card. Class 10 is defined
at High Speed, U1/U3 and V30 only in UHS modes (PL Figure 4-46). At
default speed the bus (12.5 MB/s) is below what any C10 card writes, so
**the bus clock is the limit today**; from HS up the card's flash and
per-command overhead start to dominate (inference).

## 4. Throughput per mode, 4-bit bus

Bus ceilings (arithmetic from PL 4.3.11: 25 MB/s at 50 MHz SDR; less
command, CRC and gap overhead):

| Mode | Clock | Volts | Ceiling |
|---|---|---|---|
| Default (SDR12) | 25 MHz | 3.3 | 12.5 MB/s |
| High Speed (SDR25) | 50 MHz | 3.3 | 25 MB/s |
| DDR50 | 50 MHz DDR | 1.8 | 50 MB/s |
| SDR50 | 100 MHz | 1.8 | 50 MB/s |
| SDR104 | 208 MHz | 1.8 | 104 MB/s |

Published Pi 4 figure found: Raspberry Pi's own cards at DDR50 do 3,200
read / 1,200 write 4 KiB random IOPS (RPi `sd-cards/about.adoc` 32-35).
No citable published sequential MB/s for the Pi 4 was found (not
verified). The 37 s format moved at most ~460 MB at 12.5 MB/s (inference).

## 5. Risks and fallback

* **HS**: a 3.3 V change undone by CMD6 function 0 or CMD0. Low risk.
* **1.8 V** is undone only by a power cycle (PL 4.2.4.4; HC 3.6.1 step
  12). On the Pi 4 that needs the firmware GPIOs SD_PWR_ON and
  VDD_SD_IO_SEL, which PL2 keeps from every domain today; without them a
  failed switch, or a CMD11 with no response, leaves the card dead until
  reboot.
* Fallback order: SDR104/SDR50 (tuned) → DDR50 → HS → default, stepping
  down on a tuning failure or a CRC/timeout burst; a 1.8 V failure →
  power cycle → re-init with S18R=0 → HS.

**Recommendation (inference):** do HS first: it doubles the bus ceiling
and needs nothing outside the SD driver. DDR50, Raspberry Pi's choice for
the Pi 4, needs a design decision on firmware access to the two GPIOs and
a board read of Capabilities and presets.

## Unverified, for the board probe

EMMC2 Capabilities (bits 21, 32-34, 45-47) and presets 0x60-0x6E; the
mode and voltage the firmware leaves; per-mode MB/s on the Pi 4; the
rate of the DT clock `<cprman 0x33>` (DT 1575).

## Sources

| File (in the scratch directory `research-sd-speed/` unless noted) | Origin | SHA-256 |
|---|---|---|
| `src/dev_mmc_mmc.c` | FreeBSD `sys/dev/mmc/mmc.c`, release/15.1.0 | `b4a93cfcc403f2ded40f951ba175bfabe88d5a97a863cc6fc4a23a9ac5965468` |
| `src/dev_mmc_mmcreg.h` | FreeBSD `sys/dev/mmc/mmcreg.h`, release/15.1.0 | `1e782e73c04e8cd570a433b2cadc585237e5f8593c3b5a3c8fef92e57a2c7353` |
| `src/dev_sdhci_sdhci.c` | FreeBSD `sys/dev/sdhci/sdhci.c`, release/15.1.0 | `4551b7d7842dfb2ffcdc2a565686a6dad5d6aa74606abd9cdc647e98d29eb500` |
| `src/dev_sdhci_sdhci.h` | FreeBSD `sys/dev/sdhci/sdhci.h`, release/15.1.0 | `363ed505d9ec77603b1b0d46e689da80600e72ce5948d5b2efe70571059b2b78` |
| `src/arm_broadcom_bcm2835_bcm2835_sdhci.c` | FreeBSD `sys/arm/broadcom/bcm2835/bcm2835_sdhci.c`, release/15.1.0 | `28c9af6fa2f549dbfc5bd239b0edd592da2df83833e021f76ff599826d8de56f` |
| `src/bcm2711-rpi-4-b.dtb` | copy of erXos build `wt-pi-fast/build/production-image/raspi4b/boot/` | `83df9f847963438fd3b62e62c6d41175d3dda587154651a5e0abc574476b832b` |
| `src/bcm2711-rpi-4-b.dts` | `dtc -I dtb -O dts` of the above | `4eb1ee2667b8f901ecfc3b4e8221e6a9710a7cb911ba4078f42f051ced5ebbd9` |
| `src/pidoc_sd-cards_about.adoc` | raspberrypi/documentation `fe7c672593752469d928e89f8d87d99bb6bc0a25`, `documentation/asciidoc/accessories/sd-cards/about.adoc` | `858620bd6a002e463275da30ea7956c1040ad98495a17ece5b4021cc27792e50` |
| `src/pidoc_raspberry-pi_eeprom-bootloader.adoc` | same commit, `documentation/asciidoc/computers/raspberry-pi/eeprom-bootloader.adoc` | `bd90ae813d94989411ba06bb6501a02817fe36624daa6b2406c9508f1b8714bb` |
| `src/bcm2711-peripherals.pdf` | https://datasheets.raspberrypi.com/bcm2711/bcm2711-peripherals.pdf (documents no EMMC2 registers; only the interrupt line) | `d6e16ea089a1716e80621f99a26e130a2379f0a81d945dc22e4f80dc49dcdc78` |
| `~/Downloads/sdcard/Part1PhysicalLayerSimplifiedSpecificationVer9.10Fin_20231201.pdf` | SD Association, PL 9.10 (user's copy) | `ee86b20ec02b30797f14ceaf9f760feadb321de12cceb278b917aab7a65380e3` |
| `~/Downloads/sdcard/PartA2_SD Host_Controller_Simplified_Specification_Ver4.20.pdf` | SD Association, HC 4.20 (user's copy) | `e430d1d149696580274f876d1cc0624bc9b9dffc4e5a62cd76f1f658f3e6667d` |
