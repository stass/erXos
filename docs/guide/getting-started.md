# Getting started

Two ways to see erXos run, each from nothing to the console, the kiosk and
a login over SSH: on QEMU from a clean clone of the repository, and on a
Raspberry Pi 4 from the published card. Both are development builds: the
boot banner says `development build: trusted code only`, so run only code
you trust, and read the
[release notes](../../site/release-notes.html) and
[Security limits](security-limits.md) before you put either on a network.

The console is the machine's serial line. The kiosk is the dashboard app,
a clock beside a panel of market prices, which the published images start at boot and
show on the display. SSH reaches `rc`, the command shell, on port 2222,
not 22.

## On QEMU, from a clean clone

Apple Silicon macOS is the primary host. The steps build everything from
source, so the first run takes a long time.

1. **Install the tools.** [Host setup](../../README.md#host-setup) lists
   them: Ruby 3.4 or later, GNU make, GNU sed, GNU timeout (`gtimeout`), Perl, LLVM
   (clang, lld and the LLVM binary tools), Autoconf, Automake, Libtool,
   QEMU 11.1, Node.js, pnpm, xz and a JVM, all through Homebrew. The build
   finds Homebrew's LLVM by itself; [Host setup](../../README.md#host-setup)
   says how to name another one. macOS's own Ruby is too old, and Homebrew's
   is not on `PATH` until you put it there:

   ```sh
   export PATH=/opt/homebrew/opt/ruby/bin:/opt/homebrew/bin:$PATH
   ```

2. **Clone.**

   ```sh
   git clone --recurse-submodules https://github.com/stass/erXos.git erxos
   cd erxos
   ```

3. **Fetch the pinned sources.** Only this step downloads anything; every
   later step runs offline against the pinned hashes.

   ```sh
   make fetch
   tools/erx fetch --example doom
   ```

   The second command fetches the Doom example, which the published medium
   of step 5 carries and `make pack` refuses to build without. Neither needs
   Docker. If a download fails, the error names its log; run `make fetch`
   again once the server answers, and it keeps what it already verified.

4. **Set up the checkout.**

   ```sh
   tools/erx setup
   ```

   It builds the stock OTP oracles, the file-system image tool, the native
   runtime, Fiasco and a login key of your clone's own, and skips a step
   whose output is already there, so running it again is cheap. Each build
   has a log in `build/logs/`.

5. **Build the medium.**

   ```sh
   make pack PLATFORM=qemu-virt
   ```

   This writes `build/production-image/qemu-virt/medium.img`, the same
   system as the Pi's card packed for QEMU `virt`.

6. **Add your SSH key.** The medium carries no login key, so without this
   step no SSH login works. On macOS, attach the image, copy your public
   key (one `ssh-ed25519` line) onto its first FAT volume, labelled
   `ERXOS`, and detach it, with `diskN` the whole disk `hdiutil` prints on
   its first line (`/dev/diskN`, without an `sN` suffix):

   ```sh
   hdiutil attach -imagekey diskimage-class=CRawDiskImage build/production-image/qemu-virt/medium.img
   cp ~/.ssh/id_ed25519.pub /Volumes/ERXOS/authorized_keys
   diskutil eject /dev/diskN
   ```

   `hdiutil` warns that `attach` is deprecated; the warning is harmless.
   Do this before the first boot. The medium is booted from a copy, which
   `tools/erx boot` makes again whenever the medium changes, so a change
   later starts the guest from a fresh `/data` and a new SSH host key.

7. **Boot it.**

   ```sh
   tools/erx boot --medium build/production-image/qemu-virt/medium.img
   ```

   QEMU opens a window for the display, with the virtio keyboard and
   tablet, and puts the guest's serial console on your terminal. The
   console shows the banner and, within a minute, `rc: the command shell`
   and its `%` prompt. The window shows the kiosk soon after. Quit with
   Ctrl-A then X. `--print` prints the plain `qemu-system-aarch64` command
   instead of running it; the README's
   [Getting started](../../README.md#getting-started) says more about the
   boot's copy of the medium.

8. **Log in over SSH,** from another terminal on the host:

   ```sh
   ssh -p 2222 root@127.0.0.1
   ```

   You get `rc`. If ssh reports that the host key changed, the medium was
   packed or edited again since your last login; remove the old line with
   `ssh-keygen -R '[127.0.0.1]:2222'`.

At the prompt, try `date`, `ps`, `dmesg` and `erl`, as the README's
[What to try](../../README.md#getting-started) lists, and `doom` for the
example game (it needs the keyboard in QEMU's window).

To work on the code rather than look at the published system, the
[developer's guide](developing.md) starts from step 4. `tools/erx boot`
with no `--medium` boots the development image with the Erlang shell on
your terminal; it forwards no SSH port.

## On a Raspberry Pi 4, from the published card

You need a 4 GB Raspberry Pi 4 Model B, a microSD card of at least 1 GB,
a 3.3 V USB-serial adapter for the console, an Ethernet cable to a network
with a DHCP server and, for the kiosk, a screen on the HDMI0 port. The
[Raspberry Pi 4 guide](raspberry-pi-4.md#what-you-need) has the console
wiring.

1. **Update the bootloader, once,** unless the board's is dated 2022-12-01
   or later: [the steps](raspberry-pi-4.md#update-the-bootloader-once).

2. **Download the card** from the [website](https://stass.github.io/erXos/):
   `sdcard-DIGEST.img.xz` and its `sdcard-DIGEST.img.receipt.json`, the
   build record. Check it; the line printed starts with `DIGEST`, and the
   whole SHA-256 is the one in the record:

   ```sh
   xz -dc sdcard-DIGEST.img.xz | shasum -a 256
   ```

   To build the same card from a clone instead, follow steps 1 to 4 of the
   QEMU path, then `tools/erx fetch --example doom` and
   `make pack PLATFORM=raspi4b`, which writes `sdcard.img.xz` into
   `build/production-image/raspi4b/`.

3. **Write the card.** Everything on the card is erased: check the disk's
   size and name twice. On macOS, with `diskN` the card in `diskutil list`
   (marked `external, physical`):

   ```sh
   diskutil unmountDisk /dev/diskN
   xz -dc sdcard-DIGEST.img.xz | sudo dd of=/dev/rdiskN bs=4m
   diskutil eject /dev/diskN
   ```

   Raspberry Pi Imager writes the `.img.xz` as it is. The
   [guide](raspberry-pi-4.md#write-the-card) has FreeBSD's commands.

4. **Add your SSH key.** The published card carries no login key. Insert
   the card again, so macOS mounts its volume `ERXOS`, and copy one
   `ssh-ed25519` public key per line to a file named `authorized_keys` in
   its root:

   ```sh
   cp ~/.ssh/id_ed25519.pub /Volumes/ERXOS/authorized_keys
   diskutil eject /Volumes/ERXOS
   ```

   The first boot copies the file to `/root/.ssh/authorized_keys`, and from
   then on SSH reads only that copy: edit it to change the keys, or delete
   it to take the card's file again at the next boot.

5. **Boot it.** Wire the adapter and open the console at 115200 baud, for
   example `screen /dev/cu.usbserial-XXXX 115200`. Put the card in the Pi,
   connect the Ethernet cable and the screen, and power it. The console
   shows BL31's banner, the erXos banner with `development build: trusted
   code only` and, within about a minute, `rc: the command shell` and the
   `%` prompt. The screen shows the kiosk within about a minute of the
   banner. [First boot](raspberry-pi-4.md#first-boot) lists every line to
   expect and what each failure means.

6. **Find the board's address.** At the `%` prompt, `ifconfig genet0`
   prints an `inet A` line, where `A` is the address the DHCP server
   leased; your router lists it too. With no `inet` line, run it again
   after 30 seconds.

7. **Log in over SSH** from another machine on the network:

   ```sh
   ssh -p 2222 root@A
   ```

   You get `rc`. Try `date`, which `ntpd` sets once the board has a
   network, and `dmesg`.

When something fails, [the guide](raspberry-pi-4.md#when-something-fails)
says what to send with a report.
