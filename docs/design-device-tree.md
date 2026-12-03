# The firmware's device tree in the root task

The boot firmware hands the kernel a device tree, and on the Raspberry
Pi 4 it edits that tree before it does: it rewrites the SD controller's
DMA range according to the SoC's revision, it reports the RAM it leaves
to the operating system, and it may add the Ethernet controller's
hardware address and a node for the framebuffer it set up. A record
written at build time cannot hold a value only the firmware knows. This
document says how the system domain's `liberx`, the root task, receives
the tree the firmware handed over, how one bounded reader reads it, and
how the values it reads reach the device records the root writes
([design-fiasco.md](design-fiasco.md#device-records)), on Fiasco
Fiasco and on erXos's kernel alike.

Decisions every reader needs:

* **The manifest holds what the build proves; the live tree, the one the
  firmware handed over at this boot, supplies the rest.** A device's manifest row says which device it is, where its
  registers and line are, who holds it and how much DMA memory it gets,
  and for the firmware's framebuffer the window it must lie in,
  because the manifest check reasons about those. How the device sees
  memory, whether it is cache-coherent, its hardware address and the
  framebuffer's geometry are facts the firmware owns. They are read at
  boot from the tree the firmware handed over and go straight into the
  device's records; no build-time record carries a copy of them, so no
  boot ever compares a copy with the tree.
* **One reader, built from one source.** `erx_dt`
  (`kernel/core/dt.c`), a pure C17 function over the tree's bytes, built
  for the host, reads the tree in the root task on both kernels, and its
  DMA walk is the one erXos's kernel allocates DMA memory by.
  It walks the tree through `libfdt` with every check on, recurses
  nowhere and allocates nothing, and has a fuzz target.
* **The tree reaches the root as a copy at a known place.** On
  Fiasco, `bootstrap` packs a copy of the tree into pages of its own,
  which `sigma0` pages to the root, and the boot handoff record names
  their range. On erXos's kernel, the root holds a read-only object of
  the tree at a well-known slot. `liberx`'s `erx_boot_tree` returns the
  tree's bytes, read-only, on both, so nothing above it knows which
  kernel runs.
* **The seeds are in one place once read.** `/chosen`'s `rng-seed` and
  `kaslr-seed` are secret: whoever reads them zeroes them in the tree
  it read them from, and no other tree keeps them ([On
  Fiasco](#on-fiasco), [On erXos's kernel](#on-erxoss-kernel)).
* **An absent value withholds exactly what is made from it.** A value the
  tree lacks, or that fails its check, is absent, never guessed. A device
  whose DMA range is absent gets no DMA memory; a network device whose
  hardware address is absent gets none in its record, and its driver
  falls back as FreeBSD's does; a framebuffer row whose node is absent
  gets no record. Each absence prints one line naming the device and the
  reason. A tree that fails the reader's acceptance stops the boot, as it
  stops erXos's kernel.

## Context

**What the firmware edits.** Linux 6.18's tree for the BCM2711, which
the build fetches (`deps.lock`, `linux-dts`, SHA-256
`9106a4605da9e31ff17659d958782b815f9591ab308d03b0ee21aad6c7dced4b`),
puts the SD controller, EMMC2, on a bus of its own whose `dma-ranges`
map bus address `0xC0000000` to the first GiB of RAM; the comment above
it says the firmware rewrites that property according to the SoC's
revision when the tree defines the `emmc2bus` alias
(`bcm2711.dtsi:411-424`), which the board's tree does
(`bcm2711-rpi.dtsi:14`). The value the firmware writes for each revision
is unverified here. The board's Ethernet node has no address property
(`bcm2711-rpi-4-b.dts:198-202`), and the board's tree defines the
`ethernet0` alias (`bcm2711-rpi.dtsi:15`); whether the firmware adds
`local-mac-address` through that alias is unverified. No tree under
Linux 6.18's `arch/arm/boot/dts/broadcom/` has a `simple-framebuffer`
node, so a framebuffer node can come only from the firmware, and whether
it adds one is unverified. Raspberry Pi's legacy video options for
`config.txt` name several framebuffer options, and the card's `config.txt`
sets four of them. `framebuffer_depth=32` asks for 32 bits per pixel
instead of the default 16; at 32 the source says it "may need to be used
in conjunction with" `framebuffer_ignore_alpha=1`, which disables the
alpha channel (`legacy_config_txt/video.adoc:1696-1722`).
`max_framebuffers=1` allows one framebuffer, where the Raspberry Pi 4
default is 2, "as it has two HDMI ports"; a framebuffer is made only for
a display the firmware detects (`:1749-1755`), so the root sees at most
one `simple-framebuffer` node. `disable_overscan=1` turns off the
firmware's default overscan, 48 pixels on each edge for an HD CEA mode
(`:1648-1652`), which the framebuffer's size leaves out (`:1684-1690`):
without it a 1920x1080 screen gets a 1824x984 framebuffer inside a black
border, and with it the framebuffer fills the screen. Whether those options still apply to the
pinned firmware, which format name it writes for 32 bits (the root drives
`x8r8g8b8` if the alpha byte is unused and the order is RGB, and the
other 32-bit names the binding lists as well), which display gets the one
framebuffer when only HDMI1 has a screen, and whether 32 bits fit the
`gpu_mem` window are unverified; the board pass settles them. The cut-down
firmware, which only `gpu_mem=16` selects,
limits the early framebuffer to 1080p at 16 bits
(`config_txt/boot.adoc:12`); the boot partition ships no cut-down
firmware files and sets a larger `gpu_mem`
([design-platforms.md](design-platforms.md#raspberry-pi-4-model-b)).
The firmware also rewrites the memory node
([design-platforms.md](design-platforms.md#bring-up-under-qemu)).

**The bindings.** A `simple-framebuffer` node is a child of `/chosen`
named `framebuffer@<address>`, with `reg`, `width`, `height`, `stride`
in bytes and `format`, one of eleven names (Linux 6.18's
`Documentation/devicetree/bindings/display/simple-framebuffer.yaml:18-20,
68-118`); a `memory-region` property, if present, overrides `reg`
(`:71-74`). FreeBSD's GENET driver takes the hardware address from the
node's `mac-address`, then `local-mac-address`, then `address`; failing
those, from the controller's address registers when the receive buffer
is out of reset; failing that, it generates one (FreeBSD `975e3605ebb1`,
`sys/arm64/broadcom/genet/if_genet.c:353-354, 446-485`, SHA-256
`fbf5c90dd089fa759e04dd0c72f97e688bfc97e2855d65011cf42d4511cfd459`).
The Devicetree Specification v0.4 defines `dma-coherent` and
`dma-noncoherent` as properties of a device, each meaningful on an
architecture whose default is the other (sections 2.3.10 and 2.3.11,
p. 17), and `dma-ranges` as a bus's map from its own addresses to its
parent's (section 2.3.9, p. 16); it does not say what a bus without
`dma-ranges` means.

**QEMU `virt`.** QEMU 11.1.3's `virt-11.1` machine, dumped with
`dumpdtb=` on 2026-11-12 on the primary host, writes a tree whose header
declares 1 MiB (`totalsize` `0x100000`) and whose header, structure and
strings end at byte 7,847, marks 35 nodes `dma-coherent`, each of its 32
virtio-mmio transports among them, and puts 32 bytes of `rng-seed` in
`/chosen`.

**How Fiasco's boot hands over the tree.** `bootstrap` holds the tree
(`fiasco/bootstrap/server/src/erx_image.cc:400-401`, refusing a boot
without one) and copies `/chosen`'s `bootargs`, the node `stdout-path`
names and the boot pair into the boot handoff record (`:458-461`;
`abi/kernel.txt:736-752`), which the root reads from a page `sigma0`
pages to it read-only (`erx_image.cc:293-299`). Upstream `bootstrap`
also reserves the tree's bytes as a root region with no access sub-type
(`dt.cc:264-287`) and writes its address into the kernel information
page's `dt_addr` (`platform_dt-arm.h:67-70`, called from
`platform/arm_virt.cc:53` and `platform/arm_gen.cc:53`). `sigma0` answers
a page fault in a root region only with the rights its sub-type grants
(`l4re-core/sigma0/server/src/init_mem.cc:71-80`, `memmap.cc:158-180`,
`mem_man.cc:266-277`), so the root can reach those bytes only through
`sigma0`'s RAM request, which maps them writable and executable
(`memmap.cc:124-128`). The root reads the tree from the copy whose range the
handoff names (`liberx/backend/fiasco/root_open.c`, `erx_boot_tree`).

The tree carries two copies of `libfdt`, each file under
`GPL-2.0-or-later OR BSD-2-Clause` (`fiasco/libfdt/ORIGIN.md`;
[design.md](design.md#dependencies) records it as permanent, under
BSD-2-Clause). The copy `bootstrap` builds,
`fiasco/libfdt/lib/contrib`, keeps every check
(`libfdt_internal.h:84-85`, `FDT_ASSUME_MASK` 0) and includes
`fdt_check.c`, whose `fdt_check_full` walks the whole structure once,
with a loop and a depth counter. The Fiasco kernel's copy,
`fiasco/kernel/src/lib/libfdt`, defaults to `ASSUME_VALID_DTB |
ASSUME_VALID_INPUT` (`libfdt_internal.h:82-83`), under which, its own
comment says, malicious or truncated trees may make it behave badly or
crash (`:116-129`).

**What erXos's kernel already reads.** Its early pass reads `/memory`,
`/reserved-memory` and `/chosen`, and its full pass the devices it
drives and every other device node's registers and lines, which become
the root resource's entries
([design-kernel.md](design-kernel.md#boot), steps 2 and 5);
`erx_dma_ranges` gives a device's DMA ranges as a pure function of the
tree ([design-kernel.md](design-kernel.md#dma-and-the-iommu)); and the
device service reads the root resource's entries through
`erx_object_info` ([design-system.md](design-system.md#devices)). No
route gives the root a property the kernel does not put in an entry: a
hardware address or a framebuffer's geometry.

## The construction: facts the firmware owns are read where it left them

The root reads the tree once, at boot, before it makes any device object.
For each manifest device row it asks the reader for the facts that row
needs, and the reader answers each fact with a value or with an absence
and its reason. The answers join the row's entry in the device catalogue
([design-system.md](design-system.md#devices)), and every record and
object made for the device
afterwards is computed from that entry. Nothing else reads the tree, and
nothing reads a fact anywhere but in the entry.

Three pieces make it:

1. **The copy** (below, [How the tree reaches the root](#how-the-tree-reaches-the-root)):
   page-aligned, packed, written only by the seeds' take, its range
   validated with the rest of
   the boot handoff.
2. **The reader** ([The reader](#the-reader)): accepts the tree whole, then
   answers per device: the DMA facts, the hardware address, and, for a
   framebuffer row, the framebuffer's facts.
3. **The records** ([Facts into records](#facts-into-records)): the
   `given` record's coherence and memory, its hardware address, and the
   framebuffer record, each made only from present facts.

**What disappears.** Each problem below is a case the construction cannot
reach, not one it handles:

| Problem | Why it cannot happen |
| --- | --- |
| a range written at build time is wrong on a board of another revision | no build-time record holds a range; the range is the tree's, read on the board that boots |
| the record and the tree disagree | there is one copy of each fact, the tree's |
| the board and QEMU's `raspi4b` model see memory differently | each boots its own tree, so each record describes the machine it runs on |
| erXos's kernel allocates DMA memory from one range and the root records another | both compute the range with `erx_dma_ranges` over the same bytes |
| a missing value is filled with a default | absence is a result of its own, and only present values make records |
| a string from the tree reaches the console | the lines name the manifest's path and fixed words and numbers; a format name is taken from the reader's own table |

## How the tree reaches the root

### On Fiasco

`erx_image_load` makes the copy after the load plan is made and before
anything it places moves, then writes the handoff page (`erx_image.cc`,
step 4 of [Boot handoff](design-fiasco.md#boot-handoff)):

1. take the room the load plan chose for it: the tree's `totalsize` in
   whole pages, clear of every place the plan gives and of the archive
   where the loader left it;
2. copy the tree there with `libfdt`'s `fdt_open_into`, delete `/chosen`'s
   `linux,initrd-start` and `linux,initrd-end`, which name where the
   loader left the two-file form's archive and so, once the archive
   moves, an image or free RAM, and shrink it with `fdt_pack`, so the
   copy holds the memory reservation block, the structure and the
   strings and no free space: a few pages on QEMU `virt`, whose own tree
   declares 1 MiB;
3. reserve the copy's whole pages as a root region named `.erxtree` with
   the read-write sub-type, and clean them to memory;
4. zero `/chosen`'s `rng-seed` and `kaslr-seed` in place in the
   firmware's own tree, each property keeping its length so the tree
   still parses for whoever reads it after `bootstrap`, and clean them
   to memory (`erase_seeds`), so the copy holds the seeds' one remaining
   bytes;
5. write the copy's start and length into the handoff record.

A failure of any step, or a packed tree longer than
`ERX_BOOT_TREE_MAX`, refuses the boot with
`erXos image: device tree: <reason>`, as every refusal of the load plan
does. `ERX_BOOT_TREE_MAX` is 1 MiB, a limit of `abi/kernel.txt`, many
times the packed tree of either platform.

The handoff record carries the copy as two fields, `tree_start` and
`tree_size`, each a `u64` ([`abi/kernel.txt`](../abi/kernel.txt));
`erx_boot_handoff_accept` refuses, with the reason `tree_range`, a start
that is not page-aligned, a length of 0 or above `ERX_BOOT_TREE_MAX`, or a
range whose end overflows. The view it returns carries the range. In its
step 2 the root touches the copy's pages through page faults while
`sigma0` is still its pager, which maps them read-write by their
sub-type. The root's one write to them is the seeds' take: in its step 4
`erx_dt_seeds_take` copies `/chosen`'s seeds out for the generator and
zeroes their values in the copy, so once the generator holds them, and
the root has erased its own record of them, their bytes are in no tree
and no record. Nothing else reaches either tree: the root never maps the
firmware's (below), and no call gives a domain the copy's pages.

The kernel information page's `dt_addr` and the `.dtb` region are not
used: they would give the root the firmware's own bytes, at an alignment
the firmware chose, mapped writable through the RAM request, with a
length only the tree's own header gives.

### On erXos's kernel

The kernel already keeps the tree's pages out of its allocator, rounded
outward ([design-kernel.md](design-kernel.md#boot), step 4). At the root
task's start it makes a read-only memory object over those pages and
installs it at the root slot `device_tree`, of a kind of its own with the
rights `read`, `map` and `inspect` and neither `dup` nor `give`, so the
tree stays in the trusted base; the machine page gives the tree's offset
in the object's first page and its length, `tree_offset` and
`tree_size`. The object is charged to no budget, since its pages were
never the allocator's. Before it makes the object, the kernel overwrites
`/chosen`'s `rng-seed` and `kaslr-seed` in place with zeros, so the bytes
that seeded its generator are in no space.

### The seam

`erx_boot_tree(&bytes, &size)` in `liberx`'s backend interface returns
the tree's bytes, read-only. The Fiasco backend returns the handoff
view's range; erXos's kernel's backend maps the `device_tree` object and
returns the range the machine page names; the hosted backend returns
`ERX_ENOTSUP`, since a hosted runtime has no devices and its entry adds no
device record ([design-fiasco.md](design-fiasco.md#device-records)).
Everything above the seam, the reader, the catalogue and the records, is
the same code on every backend.

## The reader

`erx_dt` lives in `kernel/core/dt.c`, with its view and facts in
`include/erx/core/dt.h`. It is a pure function over bytes: it reads no
global state, allocates nothing, recurses nowhere, and builds for the
host, where its tests and fuzz target run. It reaches the tree only
through `libfdt` from `fiasco/libfdt/lib/contrib`, compiled with
`-DFDT_ASSUME_MASK=0`, so no copy's default decides which checks run.
erXos's kernel links the same file, and its `erx_dma_ranges` is the
reader's DMA walk. On Fiasco the root task links it in user mode and
the kernel's core archive leaves it out (`CoreArchive::ROOT_TASK_SOURCES`),
since Fiasco reads no tree of erXos's and links its own `libfdt`. Besides
`fdt.c`, `fdt_ro.c`, `fdt_check.c` and `fdt_addresses.c`, the reader links
`fdt_rw.c` and `fdt_wip.c` only because `fdt_addresses.c` holds a writer;
it writes nothing. Outside Fiasco's own `fiasco/` tree, only
`kernel/core/dt.c` and erXos's kernel's `kernel/platform/fdt.c` include
`libfdt.h`; a build check fails on any other includer.

**Acceptance.** `erx_dt_accept(bytes, size, &tree)` returns `NULL` and a
view, or a fixed reason:

* `structure`: `size` is shorter than the version 17 header, 40 bytes,
  or `fdt_check_full(bytes, size)` fails. The length test comes first
  because `fdt_check_header` reads the strings block's size, which a
  version 2 header lacks, whatever the version (`fdt.c:139-142`).
  `fdt_check_full` is the first call, and the only one that sees bytes
  not yet accepted: it refuses a
  `size` shorter than the oldest header before reading the header's
  version, one shorter than that version's header before reading the
  rest, and a `totalsize` above `size` before walking the structure
  (`fdt_check.c:24-32`), so no field of an unchecked header is read past
  the buffer or taken as its length. `fdt_check_header`, which takes no
  length (`fdt.c:89`), is never called on its own;
  `kernel/core/dt.c` refuses to build without `FDT_ASSUME_MASK` 0;
* `depth`: a node lies deeper than `ERX_DT_DEPTH_MAX`, 16 levels, found
  in one pass of `fdt_next_node`;
* `memory`: the memory nodes give more than `ERX_DT_MEMORY_MAX`, 16,
  ranges, or a range whose end overflows.

The view holds the bytes, their length and the memory ranges, taken from
every child of the root whose `device_type` is `memory` and whose `status`
is absent or `okay`, its `reg` read with the root's cell counts, which
must be 1 or 2, in whole entries; an entry of length 0 adds no
range, since a board's tree leaves the memory node as zeros for the
firmware to fill. Each later call takes the
view, so no call reads a tree that was not accepted.

**Cells and addresses.** A `reg` entry is read with the cell counts of
its node's parent; a `dma-ranges` entry's bus address and length with
those of the node that holds it and its parent address with its parent's
address count (Devicetree Specification v0.4, sections 2.3.5 and 2.3.9,
pp. 14 and 16). Counts come from `fdt_address_cells` and
`fdt_size_cells`, whose defaults are 2 and 1 (`fdt_addresses.c:34-55`),
as the specification's are.
A count other than 1 or 2, read for a non-empty `dma-ranges`, gives the
DMA facts the status `cells`, and read for a framebuffer's `reg`, the
framebuffer `malformed`, so every address and length read fits 64 bits,
and every sum is checked for overflow. A PCI host bridge's `dma-ranges`
is the one exception: its child addresses take three cells, whose
meaning the specification leaves to the PCI bus binding (section 2.4.4,
p. 22), and the reader takes them as FreeBSD takes a host bridge's
`ranges`, the first cell carrying the space code at bits 24 and 25 and
the other two the 64-bit PCI address (`pci_host_generic_fdt.c:66-68`,
`:179-230`), skipping an entry of I/O space
([design-pcie.md](design-pcie.md#dma)). Three cells are accepted only
at the level the row names as a PCIe function's host bridge (The DMA
facts, below), and elsewhere give `cells`, so every address read still
fits 64 bits. The Raspberry Pi 4's PCIe bridge is such a node, and its
one entry maps PCI address 0 to physical 0 for 3 GiB
([design-usb.md](design-usb.md#the-bcm2711-bridge)).

**Walking up.** A walk from a node to the root takes the node's path from
the root in one pass of `fdt_next_node` from the tree's start, keeping the
node at each depth in an array of `ERX_DT_DEPTH_MAX + 1` entries, so a
node's ancestors cost one pass and not one pass of `fdt_parent_offset`
(`fdt_ro.c:625-681`) each. At each level the
walk carries at most `ERX_DT_WINDOWS_MAX`, 16, windows, and a level whose
translation would leave more gives the status `ranges`: 1,024 child
entries that all map onto one parent range, under a level that splits
that range 1,024 ways, would otherwise make a million windows from two
thousand entries. A level's work is then at most the windows carried
times its entries, and no path through the reader is longer than the
tree's length times `ERX_DT_DEPTH_MAX` and `ERX_DT_WINDOWS_MAX`; the
input's depth drives no recursion.

**The DMA facts.** `erx_dt_device(tree, path, row, dma_limit, &facts)` finds the
device's node and its bus; `row` says whether the path names a device's
own node or a PCIe function's host bridge. For a device-tree row the node is the one at
the row's path and the bus is that node's parent. A PCIe function has
no node of its own; its host bridge's node stands as its node for the
coherence marks and is itself its bus, so the walk's first level is the
host bridge's own `dma-ranges`, as
[design-kernel.md](design-kernel.md#dma-and-the-iommu) has it. It fills:

* `coherent`: set when the node itself has `dma-coherent`; the
  specification defines the mark for a device, with an empty value
  (section 2.3.10, p. 17), and on AArch64 a device without it is not
  coherent. A mark with a value is `malformed`. A node with both marks,
  or a node above it with a mark the node does not carry itself, gives
  the status `coherence`, since no reading of a mark on a bus is the
  specification's; a mark above that repeats the node's own changes the
  answer under no reading, and QEMU `virt` 11.1 marks its root
  `dma-coherent` above every device that carries the mark itself
  ([design-device-dma.md](design-device-dma.md#device-addresses-and-reach));
* the DMA range, `cpu`, `bus` and `last`, the device's translation, by
  the walk of `erx_dma_ranges`
  ([design-kernel.md](design-kernel.md#dma-and-the-iommu)). The walk
  starts with one window, every bus address mapped to the same CPU
  address, and goes from the bus up to the root: each non-empty
  `dma-ranges` translates the windows, and the parts no entry covers
  drop out; an empty one passes them; a level without the property
  passes them only when no level above it has a non-empty one and is
  `malformed` otherwise. The root has no parent to map into, so a
  non-empty `dma-ranges` on the root is `malformed`. For a PCIe function
  each window is then cut at its row's `dma_limit`, a CPU address,
  exclusive, which the caller passes, 0 for none and for a device-tree
  row: a window whose CPU addresses all lie at or above it drops out,
  and one that crosses it ends at the CPU address below it, its device
  addresses following at the window's offset, so a bridge that
  translates keeps its offset ([design-pcie.md](design-pcie.md#dma)),
  and a window above the limit never makes the range ambiguous. Then each window over
  which no memory range of the view lies drops out, and the windows left
  are kept whole, not cut to RAM. A walk with no non-empty level leaves
  the one window, `0`, `0` and `2^64 - 1`. The range is present only
  when exactly one window remains. Which RAM inside it holds DMA memory
  is decided where the memory is made
  ([Facts into records](#facts-into-records)), not here.

Its status is `ok`, `no_node`, `coherence` (as above), `cells` (a cell
count other than 1 or 2), `malformed` (an entry not a whole number of
cells, a coherence mark with a value, an overflow, a level without
`dma-ranges` below a non-empty one) or `ranges` (more than
`ERX_DT_WINDOWS_MAX` windows at a level, or no window, or more than one,
that RAM backs). A row naming the root as a device's node has no bus and
is `malformed`; a path that is not absolute, or names no node, is
`no_node`. Any status but `ok` makes both DMA facts absent, so a
device never has a range without its coherence.

**A PCI host bridge.** For a host bridge's row the reader also takes the
bridge's `ranges`, whose child addresses take the same three cells as
its `dma-ranges`, an entry of I/O space skipped; its `bus-range`; and its
`interrupt-map`. `erx_dt_bridge(tree, path, &bridge)` fills the three
facts of the tree in the bridge's record, `erx_pcie_bridge` of
`abi/formats/pcie.txt`, its buses, its windows and its inbound windows;
the record's row, flags and places are the manifest's and the platform
record's.

* **Windows.** Each `ranges` entry is the PCI bus binding's three child
  cells (phys.hi, then the 64-bit PCI address), the parent's address in
  the parent's `#address-cells` (1 or 2) and the size in the bridge's
  `#size-cells` (1 or 2), as FreeBSD reads it
  (`pci_host_generic_fdt.c:179-230`); other cell counts in a bridge with
  `ranges` give `cells`.
  An entry of I/O space is skipped, since no consumer places an I/O BAR
  ([design-pcie.md](design-pcie.md#the-consumers)), and so is one of
  size 0. Space code 3 sets the window's 64-bit flag and phys.hi's `p`
  bit its prefetchable flag (PCI bus binding, section 2.2.1.1). An entry
  of configuration space, one whose PCI or parent range wraps past
  `2^64 - 1`, a `ranges` not a whole number of entries, and an empty
  one, which maps nothing a three-cell address can name, are
  `malformed`. The parent's range is translated to CPU addresses through
  each bus's `ranges` up to the root, as a register range is
  ([Facts into records](#facts-into-records)), and must come out whole,
  in one piece and over none of the tree's RAM, or the bridge is
  `malformed`: the give maps a function's registers only inside its
  bridge's windows ([design-pcie.md](design-pcie.md#the-catalogue-and-gives)),
  so a window over RAM would hand out RAM. A window that meets an
  earlier one in PCI or in CPU space is `malformed` too, so a BAR's PCI
  range translates to one CPU range. More than `pcie_windows_max`
  windows give `ranges`. A bridge without `ranges` has no windows.
* **Inbound windows.** Each `dma-ranges` entry of the bridge, read as
  the DMA facts read it (the three child cells, an entry of I/O space
  skipped), its parent range translated to CPU addresses through the
  levels above by the same walk as the DMA facts, but with no RAM
  filter, since a bridge's inbound windows may reach device registers,
  as the Raspberry Pi 5's `pcie2` reaches its MSI receiver
  ([design-pcie.md](design-pcie.md#the-msi-frame-on-fiasco)). An entry
  that does not come out whole and in one piece, or that meets an
  earlier one in PCI space, is `malformed`; more than `pcie_windows_max`
  give `ranges`. A bridge without `dma-ranges` has no inbound windows,
  and maps every bus address to the same CPU address. A PCIe function's
  DMA range is the window of these that RAM backs, cut at its
  `dma_limit`, which the DMA facts' walk computes over the same bytes.
* **Buses.** `bus-range` is two cells, the first bus and the last, each
  at most 255 and the first not above the last (PCI bus binding, section
  3.1.2); anything else is `malformed`. A bridge without it spans buses
  0 to 255, as FreeBSD's host takes them (`pci_host_generic_fdt.c:136-138`).

Any status but `ok` leaves the buses and both kinds of window zero, so a record never
carries part of a bridge's facts; a path that names no node is
`no_node`, and the root, which has no parent, is `malformed`. The reader cannot tell an ECAM bridge's
configuration window from another bridge's registers, so a `bus-range`
wider than the ECAM `reg` holds is left to the ECAM driver's bound by
its window ([design-pcie.md](design-pcie.md#the-bridge-seam)).

`erx_dt_intx` matches each `interrupt-map` entry under the bridge's
`interrupt-map-mask`, which for the BCM2711 keeps only the pin, so a closed bus's place
takes the line the map routes for its position's pin. A place's unit
interrupt specifier is the PCI bus binding's: its bus, device and
function in the first address cell, the other two zero, and its pin,
INTA 1 to INTD 4, in the bridge's one interrupt cell (PCI bus binding,
sections 2.2.1.1 and 4.1.1; Devicetree Specification v0.4, section
2.4.4, pp. 21-22); the first entry that matches decides. An entry's
parent unit address takes its interrupt parent's `#address-cells`, 0
when it has none, as FreeBSD reads it (`ofw_bus_subr.c:428-430`). The
map's entries must all name one interrupt parent, so every entry has
one length and the walk stays linear, and that parent must be an
interrupt controller whose binding the architecture layer reads, named
by its compatible string, so no other controller's specifier is read as
a line of the machine's.
The matched entry's specifier is read by the controller's binding, which
the architecture layer holds (`kernel/arch/<arch>/dt_interrupt.c`, the
one function `erx_dt_interrupt_line`): it gives the line, an interrupt
id, only for a level-triggered line, since an INTx line is
level-sensitive ([design-arch-aarch64.md](design-arch-aarch64.md#interrupt-controller)
for AArch64's). A map with no entry for the place's pin gives no line,
as does a bridge without a map, and an entry of any other parent or kind
is refused, never read as a line. They are the
windows, bus span and lines of the bridge's record that the device
service hands the PCIe domain ([design-pcie.md](design-pcie.md#records),
[design-pcie.md](design-pcie.md#the-closed-bus)), and the image suites
check the line a closed bridge's platform record gives each place
against the map in the platform's tree
([design-abi.md](design-abi.md#devices-and-partition-windows)).

**What the reader cannot check.** The reader checks the tree's encoding
and that what it reads fits together; it cannot check that the hardware
does what the tree says. A well-formed tree that states a wrong
translation aims the device outside its memory, and a wrong
`dma-coherent` suppresses maintenance the device needs. The tree is the
firmware's, which every machine trusts as its own
([design.md](design.md#residual-risks), "Closed firmware, and verified
boot only where secure boot is on"), so such a tree is the firmware's
fault, as a wrong memory node would be, and is believed. What the
reader promises is narrower: no tree, however malformed, makes it read
outside the bytes, loop without bound, or produce a fact it did not
check, and a tree it can see is wrong withholds the facts made from it.

**The hardware address.** In the same call, the first of `mac-address`,
`local-mac-address` and `address`, in FreeBSD's order, that holds exactly
six bytes, not all zero and with the group bit of the first byte clear,
gives the address. A property that fails those tests is passed over, so a
placeholder of zeros counts as absent. Its status is `ok` or `none`.

**The framebuffer.** `erx_dt_framebuffer(tree, path, compatible, window,
&fb)` looks among the children of the row's path, `/chosen`, for nodes whose
`compatible` list holds the row's compatible string,
`simple-framebuffer`, and whose `status` is absent or `okay`. Exactly one
must match: none gives `none`, two or more `ambiguous`. The one node must
have one `reg` entry, `width`, `height` and `stride` of one cell each and
nonzero, and a `format` that is one of the binding's eleven names, which
the reader maps to its own table of names and bits per pixel. It checks
that `stride` is at least `width` times the pixel's bytes and that
`stride` times `height` fits in the `reg` length. Then it checks
authority: the `reg` range, rounded out to whole pages, since whole
pages are what the root maps, must lie inside the row's **window**, the
`base` and `size` of the manifest row, and outside every memory range of
the view, since the firmware keeps the framebuffer out of the RAM it
reports ([design-fiasco.md](design-fiasco.md#the-raspberry-pi-4)); a
range that fails is `outside`. Being outside RAM alone would admit a
register window the manifest does not list, firmware memory, or a
device the kernel keeps; the window is a range the build has checked,
so the tree chooses where in it the framebuffer lies and never which
memory the display domain can write. A node with `memory-region` is `unsupported`; any
other failure is `malformed`. On `ok` it returns the base, the length of
`reg`, the width, height, stride and the format's index in its table;
on `outside` it returns the base and length too, for the line.

**A device the root reads itself.** `erx_dt_registers(tree, path,
compatible, window)` confirms a row the root maps without a driver, the
Raspberry Pi 4's RNG200: the node at the row's path must be enabled,
hold the row's compatible string, and have as its first `reg` entry, read
with its parent's cell counts and translated through each bus's `ranges`
to the root, exactly the row's window. A node that is absent, disabled or
of another compatible string gives `none`; a range that is empty, wraps,
is not translated whole and in one piece, or meets the view's RAM gives
`malformed`; any other range gives `other`. The reader returns no
address: the window is the row's, so the tree can withhold the read but
never move it onto another device's page, as the framebuffer's window
bounds where the tree may place the framebuffer. What a confirmed row's
code then reaches is its peripheral's address block placed at the row's
base, which the build proves lies within the row's pages and meets no
other row's range
([design-shared-devices.md](design-shared-devices.md#pages-inside-a-domain)):
a tree that states a shorter range than the block, as the Raspberry Pi
4's GPIO node does, neither shortens nor widens it.

**The seeds.** `erx_dt_seeds_take(tree, &seeds)` copies
`/chosen`'s `rng-seed` and `kaslr-seed`, each up to 1024 bytes, one
BLAKE3 chunk, so it mixes as one part; a longer one gives its first 1024.
It zeroes every byte of each property's value in the tree's own bytes,
which must be writable, keeping its length, so the tree still accepts
and the seeds are in the caller's record alone; a read-only tree faults
rather than keep them. A property that
is missing, empty or all zeros is absent, as a take leaves it. The bytes
are secret, and whoever takes them erases
them. The boot seed's one sequence, `erx_rng_seed` in
`kernel/core/rng_seed.c`, keys a generator from the counter and mixes each
present seed in on its own, in that order; Fiasco's root seeds through
it in its step 6, and erXos's kernel will
([design-kernel.md](design-kernel.md#interrupts-time-and-entropy)).

Every answer is a value of the facts structure, never a pointer into the
tree, so nothing downstream holds the tree's bytes.

## Facts into records

**When.** The root reads the tree in its step 4, after it has read the
system manifest and before it builds the pool
([Boot handoff](design-fiasco.md#boot-handoff)): it accepts the tree,
then asks the reader for each manifest device row's facts and stores them
in the row's catalogue entry. A refused tree stops the boot with its
reason, as the other failures of steps 1 to 6 do. On erXos's kernel the
root-task entry does the same before the device service starts.

**What each row asks.** A row with DMA memory asks for the DMA facts; a
row of the `network` role also for the hardware address; a row of the
`framebuffer` role, a value `mf_device_role` gains, for the framebuffer's
facts. Other rows ask nothing, and their records take every value from
the row.

The decision of what a row's entry yields, which objects to make and
which record to write from its facts, the pool's range and the row, is a
pure function in `liberx/backend/core/`, beside `erx_boot_device_window`,
so its host tests reach every absence without a boot.

**The `given` record.** Its `COHERENT` is the entry's `coherent` when the
entry admits DMA memory, and 0 for a row that gets none, so no record calls
a device coherent that has no range to use; and it
gains a number, `MAC`, the hardware address as a 48-bit decimal, 0
when absent or when the row asks for none:
`-erx_record given ROLE PERIPHERAL PATH WINDOW_H OFFSET SIZE LINE_H MARK MEM_H
MEM_SIZE CLOCK COHERENT MAC INDEX`, PATH the row's device-tree path
([design-fiasco.md](design-fiasco.md#device-records)). `erx_device_record:find/3` reads it, refusing a `MAC`
above `2^48 - 1`, and returns it as `mac => Address` for a nonzero value;
the record sizes of `include/erx/boot_words.h` grow by its longest form.
The device's contiguous object is made only when the entry's DMA range is
present, and only if its pages lie inside that range; the object records
`bus - cpu` for `erx_mem_dma_addr`
([design-device-dma.md](design-device-dma.md#device-addresses-and-reach)).
Without a range, or with the pool outside it, the record has `MEM_H` and
`MEM_SIZE` 0: the SD controller's driver then moves blocks by programmed
I/O, and the GENET driver, which can move packets only by DMA, refuses to
start, with a line naming its record.

**The hardware address in the driver.** A GENET driver whose record has
an address uses it; one without follows FreeBSD's order from the
controller's registers on, which is the driver's design, not the root's:
the root never reads a device's registers.

**The framebuffer record.** A `framebuffer` row names `/chosen` as its
path and `simple-framebuffer` as its compatible string, with no DMA and
no line; its `base` and `size` are the window the framebuffer must lie
in, page-aligned, from the checked platform record as every row's are,
and the manifest check refuses a framebuffer window that overlaps
another row's register window. On the Pi 4 the window is the memory the
firmware keeps for the VideoCore out of the RAM it reports; where that
lies is unverified, and the board pass's `outside` line, which prints
where the firmware put the framebuffer, settles it. An empty window
admits no framebuffer. When its facts are present, the
root makes a physical memory object over the framebuffer's pages and,
for the row's holder, the record
`-erx_record framebuffer WINDOW_H OFFSET SIZE WIDTH HEIGHT STRIDE FORMAT`, where
`OFFSET` places the framebuffer in its first page and `FORMAT` is the
format's name from the reader's table.
The record's form and the display driver that reads it belong to
[design-display.md](design-display.md); this design fixes only the values
it carries and where they come from.

**The lines.** For each row that asked, the root prints one line through
its console writer: `erx: device tree: PATH: coherent C range CPU BUS
LAST` or `dma absent REASON`, `mac present` or `mac absent`, and
`framebuffer WIDTHxHEIGHT STRIDE FORMAT`, `framebuffer absent outside
BASE SIZE` or `framebuffer absent REASON`, with addresses in hexadecimal
and the rest in decimal.
For `dma absent ranges` the line goes on with what the DMA walk ended
with: `limit L` (the row's `dma_limit`, or `none`), then `windows N` and
up to four `window CPU BUS LAST VERDICT`, each window as the tree's
`dma-ranges` gave it before the limit's cut, `VERDICT` being `kept`,
`above_limit` or `no_ram`, and `more M` for the windows not shown; or
`windows over` for a walk that would carry more than it holds. A board
whose firmware writes windows no reader keeps then shows them in one
boot.
`PATH` is the manifest's, the numbers are the root's, and the reasons and
the format's name come from fixed tables, so no byte of the tree reaches
the console and the lines need no escaping. A board pass reads the
firmware's edits from them.

## Concurrency and failure

The reader runs once, on the root's first thread, before any other
thread exists ([Boot handoff](design-fiasco.md#boot-handoff), "The
root's first steps, in order"). The entries it fills are not written
again, and the copy's pages are never unmapped and written only by the
seeds' take, on that first thread before any other starts, so later
readers on other threads read values that no longer change.

| Event | Detected by | Result | Seen as |
| --- | --- | --- | --- |
| the packed tree does not fit, or a copy step fails | `bootstrap` | the boot stops | `erXos image: device tree: <reason>` |
| the handoff's tree range is malformed | `erx_boot_handoff_accept` | the boot stops | the reason `tree_range` |
| the tree fails acceptance | `erx_dt_accept` | the boot stops | its reason on the console |
| a DMA device's facts are absent (no node, a coherence mark on a bus or both marks, a cell count other than 1 or 2, a malformed range, too many windows, or not exactly one window that RAM backs), or the pool lies outside its range | the root | the device gets no DMA memory | one line naming the device and the reason |
| a network device's address is absent | the root | its record has `MAC` 0 | `mac absent` |
| a framebuffer node is absent, ambiguous, malformed or unsupported | the root | no framebuffer record | `framebuffer absent REASON` |
| a framebuffer's pages leave its row's window or meet the RAM the tree reports | the root | no framebuffer record | `framebuffer absent outside BASE SIZE` |
| no tree on the hosted backend | `erx_boot_tree` | `ERX_ENOTSUP`; no records are made | nothing |

## Verification

Each test is paired with the seeded fault that shows the code under test
ran.

* **The platforms' trees.** Host tests of the reader over the tree QEMU
  `virt` writes for each suite machine and over the Pi 4's card tree and
  the model's tree (`tools/lib/erx/board_tree.rb`), with each device's
  expected coherence, range and address pinned in the test, and
  fixtures for every status the reader names (coherence marks on a bus
  or both on a node, `dma-coherent = <0>`, a missing `dma-ranges` level,
  two memory ranges with no non-empty level, a PCI host bridge's
  three-cell `dma-ranges`, a level split 1,024 ways, a host bridge's
  three-cell `ranges` with a memory and an I/O entry, an `interrupt-map`
  with and without an entry for a place's pin, a PCIe function's range
  cut at its `dma_limit` on an identity window, a translated one (the Pi
  4 card's, PCI `0x4_0000_0000` at CPU 0) and one whose CPU addresses
  start above 0, a host bridge's windows, inbound windows and
  buses in every state `erx_dt_bridge` names, and a bridge with the Pi
  5's `pcie2` windows of [F1.2](research-bcm2712-pcie-mip.md#f12-inbound-windows-many-bars-plus-a-ubus-remap),
  whose three inbound windows, the MSI receiver's page among them, all
  reach its record while its functions' DMA range is the RAM one). The card's tree
  leaves the memory node as zeros, so every DMA device there reads
  `ranges` until the firmware fills it. A test fails on any manifest DMA
  device whose facts are absent in its platform's tree, so a board tree
  the reader refuses fails at build time. Seeds: coherence taken from the
  nearest marked ancestor; the marks tested for presence only; the
  translation through the level above the first non-empty one dropped;
  the windows cut to RAM; a PCIe function's walk started above its host
  bridge; the map's pin match dropped, so a closed place takes the first
  entry's line; the level test of the controller's binding removed, so an
  edge-triggered line is taken; the space code read without its mask, so
  a non-relocatable I/O entry is taken; the I/O entry not skipped; three
  cells taken above the host bridge; the windows' bound removed, which
  overruns the walk's array under ASan;
  the cut at the DMA limit removed, made one address high, compared
  with bus addresses, or keeping a window that starts at the limit; the wrap check on a bridge window's
  parent range removed, so a window past `2^64 - 1` is taken; the
  `bus-range` bound removed, so a last bus of 256 reads as 0; the RAM
  filter applied to inbound windows, so `pcie2`'s record loses the MSI
  receiver's window.
* **The firmware's edits**, over fixtures made from the card's tree (a
  different `emmc2bus` range, `local-mac-address`, a zero placeholder
  beside a valid `mac-address`, framebuffer nodes in each state). Seeds:
  the RAM filter removed; the group-bit test removed; the stride test
  removed.
* **The `/chosen` seeds**, over fixtures of present, oversized, zero and
  zero-prefixed seeds. Seeds: the all-zero test turned round; the zero
  test run over the whole property instead of the bytes given.
* **The fuzz target**, `tools/fuzz/dt_fuzz.c`, landing with the reader:
  arbitrary bytes into `erx_dt_accept`, and an accepted view into
  `erx_dt_device` with and without a DMA limit, `erx_dt_bridge`, the
  `interrupt-map` read, `erx_dt_framebuffer`, `erx_dt_registers` and
  `erx_dt_seeds_take`, taken twice so the second finds no seed, under ASan and UBSan, with the platforms' trees, the
  fixtures and a truncated and a nested tree as its corpus, each in a
  buffer of exactly its length. Seeds: `fdt_check_header` called before
  `fdt_check_full`; the header's `totalsize` passed to `fdt_check_full`
  instead of `size`; the reader built with the Fiasco kernel copy's
  assumption mask.
* **The handoff.** `boot_handoff_fuzz.c` covers `tree_start` and `tree_size`; a
  host test refuses an unaligned start, a zero length and an overflowing
  end with `tree_range`. Seed: the alignment test removed.
* **The chokepoint.** The build check of `libfdt.h`'s includers. Seed: a
  third includer in `liberx`.
* **The records' decision**, host tests of the root's pure device step
  over a pool inside and outside its range and an absent address. Seed:
  the inside test removed.
* **The framebuffer's and the register row's authority**, reader tests
  over nodes inside, crossing and outside their row's window, over RAM,
  at another path or naming another page. Seeds: the window test made
  over the unrounded `reg` range; the window test removed; the base
  comparison removed.
* **The live tree on QEMU.** The `net_device` suite boots the stock tree,
  where the network device's line and record say coherent, and a seeded
  tree with `dma-coherent` removed from the network transport and the
  root, where both say not coherent, so its queues do cache maintenance
  in user mode, and traffic passes in both. Seed: a root that takes
  coherence from the manifest row.
* **On the board.** Every Pi 4 board pass records the lines, which settle
  what this design leaves unverified: EMMC2's range on the board's
  revision, whether the firmware supplies GENET's address, and whether it
  adds a framebuffer node; then ADMA2 reads and writes of the card, each
  block checked
  ([design-device-dma.md](design-device-dma.md#verification)), and GENET's
  traffic with the address the record gives.

## Performance

The reader makes one acceptance pass and, per asking row, a walk of at
most 16 levels, each a loop over the tree; the Pi 4's card tree is
39,650 bytes. The copy costs a few pages and one pass over the tree in
`bootstrap`. Neither is on a path that runs after boot, and no number is
claimed for either.

## Alternatives considered

* **Keep a build-time copy of each fact and check it at boot.** The
  manifest would carry coherence and the range, and the root would refuse
  a device whose tree disagrees. The firmware's rewrite of EMMC2's range
  is such a disagreement by design, so the check would refuse DMA on
  exactly the boards whose range the build could not know, and on every
  other device the copy would only repeat the tree. Reading the tree
  alone removes the copy and the comparison.
* **Map the firmware's own tree through `dt_addr`.** Rejected above: an
  alignment the firmware chooses, a writable mapping, and a Fiasco
  structure read above the handoff.
* **Have `bootstrap` extract the values into the handoff record.** It
  would put a second reader in `bootstrap`, which erXos's kernel does not
  have, and the record would grow with each value a driver needs.
* **Extend the root resource's entries on erXos's kernel** with coherence
  and range. It covers DMA, but a hardware address and a framebuffer are
  not the kernel's to interpret, so the root would need the tree anyway;
  one tree object serves all three.
* **Ask the firmware's mailbox** for the framebuffer and the address. The
  mailbox stays out of every driver's reach
  ([design-platforms.md](design-platforms.md#alternatives-considered),
  "Driving more of the boards' firmware").

## Open decisions

1. **No framebuffer node on the board.** If the firmware adds none, the
   display has no framebuffer record. Recommendation: settle it on the
   first board pass before designing anything further, and if the node
   is absent, bring the question back with what the pass showed; a static
   row from the mode `config.txt` asks for would be a guess at where the
   firmware put the framebuffer and how it laid it out.
2. **The tree object on erXos's kernel**, a new root slot and two machine
   page fields, against extending the root resource's entries.
   Recommendation: the object, for the reason under Alternatives.
3. **The host link's `erx.hostlink=1`.** The word exists because the
   root on Fiasco cannot see whether the machine has the host link's UART
   ([design-fiasco.md](design-fiasco.md#the-command-line)); with the tree
   in hand it can, as erXos's kernel does. Recommendation: give the host
   link's record exactly when the tree has an enabled node at the
   manifest's `hostlink` path, and delete the word and the harness's
   pairing of it with the second serial port.
4. **No manifest copy of coherence and the DMA range.** The manifest's
   device record carries neither: no coherent flag bit and no
   `dma_cpu`, `dma_bus` and `dma_last`
   ([design-abi.md](design-abi.md#devices-and-partition-windows)), and
   the build checks the facts only through the reader's host tests over
   each platform's tree. The alternative keeps the three fields and flag
   bit 1 in the record, filled from the platform record and checked at
   build time against the platform's tree as `base`, `size` and `line`
   are, and the root then gives DMA memory only where the live tree
   agrees with the row. Recommendation: no copy, for the reason under
   Alternatives: on EMMC2 the firmware's rewrite would make the copy
   disagree by design. Choosing the copy changes only the device
   record's table and its DMA paragraph in design-abi.md, the platform
   record that fills them, and one comparison in the root's pure device
   step; the reader and every record made from its facts stay as they
   are.

## References

* Linux 6.18 (`deps.lock`, `linux-dts`): `arch/arm/boot/dts/broadcom/bcm2711.dtsi`,
  `bcm2711-rpi.dtsi`, `bcm2711-rpi-4-b.dts`; and, from the same release
  tarball, the binding `Documentation/devicetree/bindings/display/simple-framebuffer.yaml`
  (SHA-256 `26362c2194b7fe49df96c22d0e7d786c280fc4aa8bbafafff4f468c20468a9db`).
* Devicetree Specification, release v0.4
  (`https://github.com/devicetree-org/devicetree-specification/releases/download/v0.4/devicetree-specification-v0.4.pdf`,
  SHA-256 `c141dd78af0971fffed19433f84af5beab6aa058cfff2e33076805cef9f92e02`),
  sections 2.3.5, 2.3.8 to 2.3.11 and 2.4.
* PCI Bus Binding to IEEE Std 1275-1994, revision 2.1
  (`https://www.devicetree.org/open-firmware/bindings/pci/pci2_1.pdf`,
  SHA-256 `62b4dadfcc1d41f54a40ec3b56af0226c6c8fa928000873bb7e375f60a83f019`),
  sections 2.2.1.1 and 4.1.1.
* FreeBSD `releng/15.1` at `95719d8a895bf8170851e9844d9b4092b1d2b6fe`:
  `sys/dev/pci/pci_host_generic_fdt.c`
  (SHA-256 `054d4c979103b417cbe5d427aa45fb05ffd62757e2ca280fe18bc9fbe2333994`),
  and `sys/dev/ofw/ofw_bus_subr.c`
  (SHA-256 `093d74b60477e1ae638cff560e61144bb8976cb0e2671b308c9c29d10585f59f`).
* Raspberry Pi documentation, commit `c6a64966af13`
  (`https://github.com/raspberrypi/documentation`), under
  `documentation/asciidoc/computers/`: `legacy_config_txt/video.adoc`
  (SHA-256 `6174e1a01aa2a36728d83176be554e457625280f287860d4fd8ba57f4e466191`)
  and `config_txt/boot.adoc`
  (SHA-256 `d4be7bf9a1e29c09c4592176d04cd8bc4ff146d8f38fe03108e738fa5aa1fee3`).
* FreeBSD `975e3605ebb1`, `sys/arm64/broadcom/genet/if_genet.c`.
* `libfdt` `5756062b` (`fiasco/libfdt`, `fiasco/kernel/src/lib/libfdt`).
* L4Re `bootstrap` and `sigma0`, as imported under `fiasco/`.
* QEMU 11.1.3's `virt-11.1` tree, written by `-machine virt-11.1,dumpdtb=`.
