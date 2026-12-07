# The unkernel demo: Linux and FreeBSD in an app's session

The unkernel demo runs a Linux kernel and a FreeBSD kernel, each
compiled to WebAssembly, inside erXos apps. erlang_wasm runs a kernel's
module as Erlang code, and unkernel_beam is the host that gives the
kernel its console, its timers and its task switches. Both kernels
speak the same host interface, so one host runs either. The demo is an
example under the dependency status `example`
([design.md](design.md#dependencies)): none of its source enters
erXos's tree, its kernels are GPL binaries with their source offered,
and it reaches only the development images its builder makes for QEMU
`virt` and the Raspberry Pi 4, never an image the website offers.

What a person types on a development image that carries the demo:

```text
service unkernel-linux start                    Linux boots in an app of its own
service unkernel-freebsd start                  FreeBSD boots beside it, in another
service unkernel-linux input linux uname -a     type a line at Linux's console
cat /svc/unkernel-linux/linux.console           the last 64 KiB Linux printed
service unkernel-linux snapshot linux           save the running machine to the app's /data
service unkernel-linux halt linux               stop it
service unkernel-linux restore linux            a new machine from the file, where the old one was
service unkernel-linux restart                  a new session; `restore linux` works there too
service unkernel start                          both kernels in one app, one Erlang node
```

The central construction is that **a kernel is a row of data and a
package is a choice of rows**. One app, `unkernel_app`, boots the
machines its start flags name among the kernels its package carries,
and knows nothing of Linux or FreeBSD beyond a table: each row names a
module, its compiled code, its initrd, its command line and its guest
memory. The two kernels share one host contract, so what differs
between them is data; snapshots work wherever the kernel exports the
resume entry, and a kernel that does not is refused by that fact, not
by a FreeBSD case. Three packages written from one source by one table make
the two layouts: `unkernel-linux` and `unkernel-freebsd` carry one
kernel each and run as two domains, the default; `unkernel` carries
both and runs them in one node. The app's code is the same in all
three.

The app model is [design-app-model.md](design-app-model.md); packages,
the `apps` row and the examples are
[design-packaging.md](design-packaging.md); an app's tree at
`/svc/NAME` is [design-app-trees.md](design-app-trees.md); the
start table and `service` are [design-apps.md](design-apps.md).

## Context

### What the demo is for

The demo runs the latest erlang_wasm; it is a separate app in a
repository of its own, as Doom is; it runs the FreeBSD unkernel
(github.com/stass/freebsd-unkernel and
github.com/stass/freebsd-src-wasm) beside the Linux one; it shows the
suspend and resume that unkernel_beam gained; and it runs Linux and
FreeBSD at the same time. One repository holds both kernels,
github.com/stass/erxos-unkernel, checked out as the submodule
`examples/unkernel/unkernel`, as Doom's fork is `examples/doom/doom`,
with both kernels pinned in its `deps.lock`; it reaches development
QEMU and Raspberry Pi images only. Two machines run by default as two
app instances, two domains with a memory wall each, and two machines in
one app is a second case the tests cover.

### Upstream as pinned

Every upstream fact below was read at these versions, which are the
pins the design starts from:

| Component | Version | Read where |
| --- | --- | --- |
| unkernel_beam (Apache-2.0) | `1273f1de8b4ad5f8eded6a71bccfb4e1ab3d668e`, 2026-12-01, "Run several machines in one node" merged | codeload tarball, SHA-256 `d947ed95...0034f3` |
| erlang_wasm (Apache-2.0) | 0.17.0, hex.pm, 2026-12-01 | hex tarball, SHA-256 `57c272ce...7088a`, equal to hex's checksum |
| erlang_h1, h2 (Apache-2.0 at 0.11.1 and 0.18.3; the pinned 0.14.0 and 0.19.1 unread) | 0.14.0, 0.19.1, as unkernel_beam's `rebar.lock:2-3` pins them | |
| Linux unkernel kernel module (GPL-2.0) | npm `unkernel` 0.3.0-261130-3ef745b, unkernel_beam's `Makefile:4` | not fetched for this design |
| FreeBSD unkernel kernel and initrd (GPL as distributed) | built from freebsd-src-wasm `80cb91a1` and freebsd-unkernel `a1c0ca70` | the compiled module's import and export sections; the repository's BSD-2-Clause `PLAN.md`, `docs/build.md` and scripts |

No GPL source was read for this design and none is read to build it:
not the Linux unkernel, not kwemu (its user-mode emulator, linked into
both kernels), not freebsd-src-wasm's `sys/wasm`, which that project
declares GPL as a whole (freebsd-unkernel `PLAN.md`, section 6). Facts
about the FreeBSD kernel's host interface come from its module's
import section, freebsd-unkernel's BSD-licensed documents and unkernel_beam.

**unkernel_beam at its pin** already holds most of what the demo needs:

* A node runs as many machines as its memory holds, each a `uk_vm`
  process; a task finds its machine's instance in `persistent_term`
  under the machine's pid, and nothing is registered locally
  (`src/uk_vm.erl:23-25`, `:174`, `:325`). Three compiled machines in
  one node used about 3.1 GB on an M5 Pro (`README.md:159-162`).
* `unkernel_beam:snapshot(Vm, File)` saves a running machine and
  `boot(#{restore => File})` starts a new one from the file. The kernel
  parks every task with its state in guest memory and calls the host
  import `wasm_snapshot_point`; the host writes the non-free pages,
  compressed, after the magic `UKSNAP1\n`; a restore writes them into a
  fresh instance of the same kernel and enters at the export `kw_resume`
  (`src/uk_snapshot.erl:5-53`, `src/uk_vm.erl:323-334`). A kernel
  without `kw_resume` is refused with `kernel_cannot_resume`
  (`snapshot_refusal/1`, `src/uk_vm.erl:727-732`). A restore refuses a
  file from another kernel build (`another_kernel`, `:778`). The base
  system's file is 3.3 MB (`docs/snapshots.md:23-26`).
* Boot options include `module`, a kernel other than the default
  `priv/unkernel.wasm` (`:223-224`), `cmdline`, appended to the module's
  own (`:240-241`), `memory_mib`, 128 without a distro (`:769-776`),
  and disks (`src/uk_block.erl`).
* The console keeps the last MiB of output and hands it, then the live
  output, to any subscriber as `{unkernel_output, Vm, Bytes}`; input is
  `write/2` (`src/uk_console.erl:1-20`).

Three things stop it running the FreeBSD kernel as it runs Linux's:

* `banner/7` reads the exported global `linux_banner` with a hard match
  (`src/uk_vm.erl:868-869`, called at `:305`); FreeBSD's module has no
  such export, so the machine's start crashes before `_start`.
* The initrd comes only from the module's `unkernel.initrd` custom
  section (`:239`); FreeBSD's module has none, and its JavaScript host
  passes the initrd as a file (freebsd-unkernel `scripts/kboot.sh:42-43`).
* The compiled code is preloaded only for the default module path
  (`Path =:= Default`, `:225-232`), so a kernel given by `module` boots
  interpreted.

**erlang_wasm 0.17.0.** Units built by 0.16.0 stay valid in 0.17.0
(`CHANGELOG.md:11-12`); units from 0.14.0, which the earlier lab trial
used, do not load (`:124-127`, `:316-318`). A unit holds one module's
compiled functions as BEAM code, built for one runtime: its header
records the emulator flavour, the OTP release and the
`system_architecture` string of the node that built it, and a node
whose own differ answers `{miss, architecture}` and runs the module
interpreted (`src/wasm_jit.erl:1518-1527`, `:1590-1601`). A unit takes
one of 16 code slots; `wasm:precompile/2` builds for the module's home
slot, while `wasm_jit:precompile/3` takes a slot, and erlang_wasm's own
`scripts/wasm-units.escript` gives each module of one run a free slot,
"so two declared modules never collide" (`:65-71`, `:121-123`). Nothing
in the generated code reads the emulator flavour or the architecture:
both appear only as keys (`src/wasm_jit.erl`, `src/wasm_code_cache.erl:208-209`).

**The FreeBSD kernel module.** It imports 28 functions and one memory:
12 WASI preview 1 calls and 16 of unkernel's own, every one present
with the same signature in the Linux module that unkernel_beam boots,
and exports `_start`, `ret_from_fork`, `wasm_host_irqs`, `__heap_base`
and its function table; it has no `kw_resume`, `linux_banner` or
`_end`, imports no `wasm_snapshot_point` and no `random_get`, and its
memory import declares no maximum, which unkernel_beam's fixed-size
memory satisfies. It is uniprocessor, and sizes its RAM from the memory
it is given (freebsd-unkernel `PLAN.md:101`). Built on a second development host, the
lowered module is 27,773,857 bytes, of which about 23.0 MB is DWARF;
the web build strips it to about 4 MB (`docs/build.md:124-125`). The
single-user initrd `rootfs/root.tar`, a tarfs of the kwbox multi-call
binary, is 21,547,520 bytes. Snapshots are a later phase of that
project, phase 5 of its plan. Its tests boot with 512 MiB to 2 GiB of
guest RAM; the least it boots with is unmeasured.

### Evidence from the lab trial

A lab trial of 2026-11-29 and 2026-11-30 ran the Linux kernel 0.2.0 on
erlang_wasm 0.13.0 and 0.14.0 under erXos, with edits that never land
(below). Its figures are measurements of that setup, not of this
design, and the QEMU cells replace them:

| Run | Time to the shell prompt | Peak `erlang:memory(total)` |
| --- | --- | --- |
| QEMU `virt`, HVF, an app domain, 1 CPU, interpreted | 124.3 s | 1,973 MiB |
| QEMU `virt`, HVF, an app domain, 4 CPUs, interpreted | 118.2 s | 1,895 MiB |
| Raspberry Pi 4, an app domain, BeamAsm, no unit | 1,453 s | 1,833 MiB |
| Raspberry Pi 4, root's session, BeamAsm, with a unit | 70.5 to 71.9 s | 1,775 MiB |
| Raspberry Pi 4, root's session, BeamAsm, no unit | 496.5 s | |
| macOS host, erlang_wasm 0.14.0, with a unit / without | 4.8 s / 32.9 s | |

Upstream states about 1 GB of node memory per machine with compiled
code and 1.3 GB without, after its task heaps shrank
(`docs/getting-started.md:103-106`). Building the 260-function Linux
unit on the macOS host took 113.5 s and 9.0 GB of peak resident memory.
The app-domain runs on the Pi are slower than root's session mostly
because every read of a package is uncached
([todo-storage.md](todo-storage.md), the package reads item).

### What erXos does today

* `examples/` holds `dashboard`, `doom` and `echo`; nothing of the
  unkernel. `tools/erx fetch --example NAME` clones a submodule marked
  `update = none` and fetches the file, tar and zip downloads its
  `deps.lock` pins into `build/examples/NAME`
  (`tools/lib/erx/example_fetch.rb`).
* An app's memory comes from the `apps` row's one budget: 123 MiB on
  QEMU `virt` (`config/manifest/qemu-virt-development.txt`, the `apps`
  row) and 2880 MiB on the Raspberry Pi 4, whose `max` is 4
  (`config/manifest/raspi4b-development.txt`, the `apps` row). The `users`
  pool that sizes an app's slice from the machine is designed
  ([design-app-model.md](design-app-model.md#memory), step 9 of its
  order of work) and not built.
* Every app runs the interpreter image (`DomainStartup::APP_TEMPLATE`,
  `tools/lib/erx/domain_startup.rb:24-25`); the declaration has no
  field that chooses a runtime.
* The manifest check refuses a files service in the `apps` row until
  the storage service roots a grant at `tree apps`
  (`tools/lib/erx/manifest.rb:2125-2126`), so no app holds `/data`.
* An app's own tree, `erx_svc` and the declaration's `serves` field
  are designed ([design-app-trees.md](design-app-trees.md)) and not
  built ([todo-apps.md](todo-apps.md)).
* App sessions take the `limits session` record's CPU grant, the
  `session` share, whose CPU set is every CPU of the board and whose
  rate, 9 ms in every 10 ms (900 mcpu), makes a run of one seat at
  CPU 0
  (`config/manifest/development.txt:38-51`, `:148-163`).
* Every Raspberry Pi 4 image uses 1 GB of RAM (`TOTAL_MEM_MIB`,
  `tools/lib/erx/boot_partition.rb:111-115`).
* A package whose license is not permissive enters only a local test
  image, as `package-local`, which never leaves its builder's host
  ([design-packaging.md](design-packaging.md#adding-an-app-to-an-image)).

The lab trial's edits are none of this design. Each is replaced:

| Lab edit | What takes its place |
| --- | --- |
| the app template's runtime switched to BeamAsm | the runtime question, [OD2](#open-decisions) |
| a session's `/tmp` raised to 64 MiB for the kernel and unit files | nothing: the kernels are read from `/app`, snapshots go to `/data` |
| `limits session` granted `@share.users` | layout A needs one scheduler per domain, which the `session` share gives |
| the `apps` row's memory and `root_memory` raised by hand | the declaration's `memory`, carved from `users` ([OD4](#open-decisions)) |
| the Pi's RAM above 1 GiB in its platform record and builders | [OD6](#open-decisions) |
| the card builder's `own_apps?` change | run-time install on a builder's own card |
| the unit's header rewritten for the target | the unit built for the target runtime ([Compiled code](#compiled-code)) |
| files over SSH into `/tmp` and an `erl` typed at root's shell | a package |

## Requirements

* **UK-R1.** The demo runs on erlang_wasm's latest release with which
  unkernel_beam boots both kernels, 0.17.0 at the pin, else 0.16.0, and
  that version is pinned in one place.
* **UK-R2.** The demo lives in its own repository, a submodule of
  erXos's tree as Doom's fork is, under the status `example`; no line
  of its source enters erXos's tree, and no gate builds it.
* **UK-R3.** The FreeBSD unkernel boots to a shell as the Linux one
  does, from the same repository and the same app.
* **UK-R4.** A running Linux machine is saved to a file in the app's
  own storage and resumed in a new machine, in the same session and in
  a session started after the first one ended.
* **UK-R5.** Linux and FreeBSD run at the same time: by default as two
  apps, each its own domain and memory wall; and as two machines in one
  app's node.
* **UK-R6.** Images that carry the demo are its builder's local
  development images for QEMU and the builder's own Raspberry Pi 4;
  none is distributed.
* **UK-R7.** No board manifest is edited for the demo: what it needs
  is declared in its packages and checked as every app's needs are.
* **UK-R8.** Every byte of compiled code the app loads was built for
  the runtime that loads it, and no tool's output is patched after the
  fact.

## Overview

```text
 github.com/stass/erxos-unkernel            erXos tree                       the machine
 (fork of unkernel_beam)
 ------------------------------            ----------                       -----------
 src/        unkernel_beam, with           examples/unkernel/unkernel       unkernel-linux's session
             three host changes            (gitlink only), ORIGIN.md          unkernel_app
 erxos/      the app: unkernel_app,              |                              uk_vm: linux
             kernels.txt, packages.txt,          | tools/erx fetch               /app: kernel, unit
             Makefile                            |   --example unkernel          /data/linux.uksnap
 priv/freebsd.hot                                v                             /svc/unkernel-linux
 deps.lock   erlang_wasm, h1, h2,          build/examples/unkernel/        unkernel-freebsd's session
             Linux module, FreeBSD         build/third_party/ID              uk_vm: freebsd
             module and initrd                   |                             /svc/unkernel-freebsd
                                                 | make in erxos/ (host OTP)
                                                 |   units for both kernels, one run
                                                 v
                                           three app directories
                                                 | tools/erx pack --app DIR --local
                                                 v
                                           local development image
```

A kernel's life: `service unkernel-linux start` starts the app's
session, as the start table starts any app. `unkernel_app` reads its
start flags, `linux`, and boots a machine of the kernel row `linux`:
unkernel_beam reads the module from `/app`, preloads its compiled code,
makes a fixed guest memory of 128 MiB and enters `_start`. The app
subscribes to the console, keeps the last 64 KiB in
`/svc/unkernel-linux/linux.console`, and reports the machine in the
tree's `status`. `service unkernel-linux input linux uname -a` writes
the line `input linux uname -a` to the tree's `ctl`, and the app types
`uname -a` and a newline at the console. `snapshot linux` writes
`/data/linux.uksnap.new`, renames it over `/data/linux.uksnap`, and the
machine runs on. `halt linux` stops it; `restore linux` boots a new
machine from the file.

## The repository

### A fork of unkernel_beam

github.com/stass/erxos-unkernel is erXos's fork of
github.com/benoitc/unkernel_beam: upstream's history, then erXos's
commits, as erxos-doom is doomgeneric's. Upstream's tree is the host;
erXos's commits hold:

* the three host changes of [The host's changes](#the-hosts-changes),
  each a commit of its own, written to be offered upstream;
* `erxos/`, the app: `unkernel_app`'s sources, the kernel table, the
  package table and the `Makefile` that assembles the app directories;
* `priv/freebsd.hot`, the FreeBSD kernel's list of hot functions;
* `deps.lock`, in the form of erXos's, pinning every download;
* `README.md`, which names each binary's source for the source offer.

A fork, and not a pinned download with patches, because the host
changes are code that must be reviewed, tested and rebased as code; a
patch step applied to a download is the workaround the fork avoids. The
fork's own code stays Apache-2.0; its `erxos/` code carries erXos's
BSD-2-Clause notice. None of it is GPL: the kernels are downloads, never
files of the repository.

Upstream's `rebar.config`, `rebar.lock` and `Makefile`, which fetch
the kernel with `npm pack`, are upstream's development files and no
step of the demo's build reads them; `deps.lock` is the one pin. When
`deps.lock` moves, the same commit moves `rebar.config` to the same
releases, so `rebar3` on a host builds what the demo runs.

### Pins

`deps.lock` pins, each with its URL, SHA-256, license and status:

| Id | Kind | What | Where from |
| --- | --- | --- | --- |
| `erlang_wasm` | tar | 0.17.0 | `https://repo.hex.pm/tarballs/erlang_wasm-0.17.0.tar` |
| `erlang_h1` | tar | 0.14.0 | hex.pm, as above |
| `h2` | tar | 0.19.1 | hex.pm, as above |
| `unkernel-linux` | tar | 0.3.0-261130-3ef745b, the module and the hot list upstream's `Makefile:4` and `priv/unkernel.hot` name | the npm registry's tarball of that version |
| `unkernel-freebsd` | file | the stripped kernel module | the FreeBSD project's published release ([OD5](#open-decisions)) |
| `unkernel-freebsd-root` | file | `root.tar`, the single-user initrd | the same release |

The fetch takes only file, tar and zip downloads, verifies each against
its SHA-256 before publishing it under
`build/examples/unkernel/build/third_party/ID`, and runs nothing of it
(`tools/lib/erx/example_fetch.rb`); it needs no change. A hex tarball
holds a nested `contents.tar.gz`, which the app's `Makefile` unpacks.

The Linux module's pin follows unkernel_beam's: the hot list in
upstream's `priv/` is for that kernel, so the two move together when the
fork is rebased. The FreeBSD release names, in a build record beside its
files, the freebsd-src-wasm, freebsd-unkernel and pithings/unkernel
commits it was built from and its toolchain; the README copies those
commits, which are what the source offer names.

**Moving a pin.** erlang_wasm: change its three `deps.lock` rows, run
the host tests, then the QEMU suite; the units rebuild themselves,
since erlang_wasm's version is one of their inputs. unkernel_beam:
rebase erXos's commits onto upstream's new head and move the Linux row
to the kernel upstream names. FreeBSD: a new release's rows and a new
`priv/freebsd.hot`, measured as [Hot lists](#hot-lists-and-slots) says.
Each move lands in erXos as a new gitlink.

## The kernels

`erxos/kernels.txt` is the kernel table, one row a kernel:

| Kernel | Module | Initrd | Command line | Guest memory | Resumes |
| --- | --- | --- | --- | --- | --- |
| `linux` | the Linux unkernel's `unkernel.wasm`, about 11 MB with its initramfs (0.2.0's; 0.3.0's unmeasured) | the module's own section | the module's own | 128 MiB | yes: it exports `kw_resume` |
| `freebsd` | the FreeBSD unkernel's stripped `kernel.wasm`, about 4.8 MB | `root.tar`, 21.5 MB | what the release's build record states for its single-user boot | 512 MiB, the least its own tests use | no |

The last column is not written in the table: it is the module's own
export, which unkernel_beam reads. Guest memory is the least each
kernel is known to boot with; the FreeBSD floor is measured by the
QEMU cells and the row moves down if a smaller size boots.

Both kernels boot their base systems, which need no disk: Linux's
busybox from its initramfs, FreeBSD's kwbox from its tarfs initrd. The
same shell commands answer on both, so every test runs the same lines
on each. FreeBSD's single-user init first asks for a shell (`Enter full
pathname of shell or RETURN for /bin/sh:`) and drops what is typed
before it asks, so a test, or a person, types `input freebsd /bin/sh`
once the question is on the console.

### The host's changes

Each change turns a Linux assumption of the host into data, so the
FreeBSD row needs no case of its own:

1. **The banner is optional.** `banner/7` reads `linux_banner` only
   when the module exports it, and otherwise names the module's file
   and size. The rest of the banner, the memory, initrd size, command
   line and whether the code is compiled, stays as it is.
2. **`initrd`, a boot option.** A path whose bytes the host serves as
   the WASI file `initrd` when the module carries no `unkernel.initrd`
   section, read once at boot into the binary `uk_vm` already holds. It
   joins `?MACHINE_KEYS`, so a snapshot records it and a restore checks
   it as it checks `cmdline`.
3. **Compiled code for any module.** The preload takes `Path ++ ".unit"`
   for whatever module the machine boots, not only the default path.

That the FreeBSD kernel reads its initrd through the same WASI file
`initrd` that unkernel_beam serves is inferred from strings in its
binary (`wasi_initrd_open`, `wasm_initrd_read`), not read in its
source; the FreeBSD host test settles it. So does the form of its
command line, which unkernel_beam passes as `argv[1]` after `vmlinux`.

## Compiled code

### Built on the host, for the target

A unit is built on the image builder's host, by the `make` that writes
the app directories, with the host's stock OTP 29.1.2, the release the
packer already compiles every package with. It is never built on the
device: the build peaked at 9.0 GB on the host, more than any app's
wall on either board. The BEAM in a unit is BEAM like any
package's `ebin`, which the host's compiler makes and erXos's runtime
loads; only the unit's header ties it to a runtime, by the emulator
flavour, the OTP release and the architecture string of the node that
built it.

So erlang_wasm gains one option: a unit is built **for** a named
runtime, its emulator flavour and its `system_architecture` string,
when the OTP release is the building node's own. The option belongs in
erlang_wasm, which owns the claim that a unit's code depends on the
release alone; a step that rewrote the header after the build would be
patching a tool's output, which no erXos build does (UK-R8). How it
reaches a pinned release is [OD3](#open-decisions). The runtime's
string is a fact of erXos's ERTS build, which the SDK states in its
`SDK.txt` beside the OTP release, derived when `tools/erx sdk export`
writes it; the app's `Makefile` reads it there.

Until a release of erlang_wasm has that option, the units are not
built for erXos and both kernels run interpreted there; the status file
says so, and the QEMU cells' "compiled" checks stay pending. Nothing
else waits for it.

Units are a pure function of their inputs: the module's bytes, its hot
list, erlang_wasm's version, the OTP release and the target runtime.
`make` rebuilds one only when an input changes, so repacking costs no
unit build.

### Hot lists and slots

A unit compiles the functions a hot list names. Linux's is upstream's
`priv/unkernel.hot`, 329 functions for kernel 0.3.0
(`README.md:147-148`). FreeBSD's, `priv/freebsd.hot`, is measured on the
host: a script of the fork boots the pinned FreeBSD module interpreted
with the compiled tier on, runs the boot to the prompt and the test
lines, and takes the union of `wasm_jit:executed/1` over the machine's
task processes, as erlang_wasm advises for a guest whose calls never
return (`src/wasm_jit.erl`, `executed/1`). Its first line is the
module's SHA-256, and the unit build refuses a list whose hash is not
the pinned module's: a stale list compiles the wrong functions, and the
kernel would run slowly while its banner says compiled.

Both kernels' units are built in one run of erlang_wasm's
`scripts/wasm-units.escript`, from the app's `.app` file declaring both
modules under `wasm_modules`, so the script gives the second a free
slot when the first holds its home slot. In layout B both units live in
one node, and neither falls back to the interpreter with
`{miss, slot_busy}`; in layout A each node holds one. The same unit
files go into every package.

## The packages

### Two layouts from one source

An app runs one session at a time: its principal's `domains` quota is 1
([design-packaging.md](design-packaging.md#the-apps-row)). Two
instances are therefore two apps, each its own name, principal,
session, memory wall, `/data` and tree. `erxos/packages.txt` is the
package table:

| Package | Kernels it carries | Start flags | Memory | Layout |
| --- | --- | --- | --- | --- |
| `unkernel-linux` | `linux` | `linux` | 2 GiB | A |
| `unkernel-freebsd` | `freebsd` | `freebsd` | 2.5 GiB | A |
| `unkernel` | `linux`, `freebsd` | `linux freebsd` | 4 GiB | B |

The memory figures are starting points from the trial's peaks; each is
set from the QEMU cells' measured peak of the domain's budget use, plus
a quarter, rounded up to 256 MiB. The names are
[OD1](#open-decisions).

The `Makefile` writes one app directory per row: `app.txt` from the
row, `lib/` with `wasm`, `h1`, `h2`, `unkernel_beam` and `unkernel_app`
sources, and the row's kernels, initrds, hot lists and units under
`lib/unkernel_app/priv/`. Its `app.txt` for `unkernel-linux` reads:

```text
app unkernel-linux
  needs data
  memory 2147483648
  flags "linux"
  serves svc
  license "Apache-2.0 AND BSD-2-Clause AND GPL-2.0-only AND GPL-2.0-or-later"
  applications unkernel_app
```

The license line is the conjunction of the licenses `deps.lock` gives
the downloads the package carries and of the fork's own, written by the
`Makefile` from those rows rather than by hand, so a pin that changes a
license changes the package's. The written directories are what
`erx-app pack` takes from any third party: an `app.txt` and `lib/`,
with no `Makefile` of their own
([design-packaging.md](design-packaging.md#building-and-packing)).

The packages build without the optional file NIF of erlang_wasm
(`WASM_NIF=off`, `CHANGELOG.md:44-47`): the packer compiles each
application's `src` and nothing else. That every path the demo uses
works without it is unverified, and the host tests, which run the same
build, settle it.

### What a package holds

| File | `unkernel-linux` | `unkernel-freebsd` |
| --- | --- | --- |
| BEAM of `wasm`, `h1`, `h2`, `unkernel_beam`, `unkernel_app` | a few MB | the same |
| kernel module | about 11 MB | about 4.8 MB |
| unit | about 11 MB for 260 functions with 0.14.0; 329 functions unmeasured | unmeasured |
| initrd | in the module | 21.5 MB |

All well under the 1 GiB package bound (`pkg_bytes_max`,
`abi/formats/package.txt:14`). A stripped FreeBSD module saves 23 MB of
DWARF in every package and in every boot's read of it
([OD5](#open-decisions)).

### Into an image

The demo enters a local development image as its builder's packages:

```text
tools/erx fetch --example unkernel
make -C examples/unkernel/unkernel/erxos
tools/erx pack --app examples/unkernel/unkernel/erxos/out/unkernel-linux --local
tools/erx pack --app examples/unkernel/unkernel/erxos/out/unkernel-freebsd --local
```

The `Makefile` finds the downloads where the fetch publishes them, or
at `UK_DOWNLOADS`, and the host's stock OTP 29.1.2 where the SDK names
it, and writes the three directories under `out/`; it is the one step
that builds units. `--local` registers each package as `package-local`,
which only a development build accepts, and marks the image local; it
never leaves its builder's host, and no row of `LicenseCheck::TABLE` is
needed. On a builder's own Raspberry Pi 4 card the packages are
installed at run time, `cp unkernel-linux.app /apps/`, signed with a
key the card trusts through its medium's `package_keys`
([design-app-model.md](design-app-model.md#who-may-install)).

No manifest row names the demo: not an `apps` row edited for it, not an
`app NAME` row, not a development-only offer. What it needs follows
from its declaration and from what the development manifests already
offer every app ([What the app takes](#what-the-app-takes-from-erxos)).

## The app

### Machines

`unkernel_app` is one OTP application of four modules:

* `uk_app_ctl`, a pure reader of a `ctl` line;
* `uk_app_table`, the machine table as a pure state machine: from a
  table and an event (a command, a machine's start, end or failure, a
  snapshot's result) to the next table and a list of effects;
* `uk_app_machines`, the process that owns the table, applies its
  effects through unkernel_beam and `erx_svc`, and monitors every
  machine;
* `uk_app_console`, one process per machine, subscribed to its
  console.

A machine is named by its kernel, so one machine per kernel runs in an
app, its console file is `KERNEL.console`, and its snapshot is
`/data/KERNEL.uksnap`. Names, files and kernels are one to one: no
name grammar, no lookup from a snapshot to its kernel, no path in a
command.

A machine is in one of these states:

| State | Means |
| --- | --- |
| `booting` | `unkernel_beam:boot/1` was called and has not answered |
| `running` | the machine runs |
| `saving` | a snapshot is being written; the machine runs on |
| `stopping` | `halt` stopped the machine and it has not ended yet; a `boot` or `restore` of its kernel is refused with `ebusy` until it has, so one machine of a kernel runs at a time |
| `halted` | the kernel exited, with its code, or `halt` stopped it and it ended |
| `failed` | the machine's process ended without the kernel's exit, with its reason |

At its start the app sets `schedulers_online` to the schedulers its
runtime has, since a session has been seen starting with one online
of four (cause unverified), then boots a machine for each kernel its
start flags name, in the order named.

### The tree

The app declares `serves svc`, and `erx_svc` serves its tree at
`/svc/NAME` ([design-app-trees.md](design-app-trees.md#the-tree)):

| File | Read | Write |
| --- | --- | --- |
| `status` | one attribute a line, `NAME <tab> VALUE` in the field escape: `schedulers_online`, `memory_total` (the node's `erlang:memory(total)`), and for each kernel it carries `KERNEL` (its state, a halted machine's exit code, a failed one's reason), `KERNEL_code` (`compiled` or `interpreted`), `KERNEL_memory_mib` and `KERNEL_snapshot` (the snapshot file's size, absent with no file) | refused, `eacces` |
| `ctl` | empty | one command a write |
| `KERNEL.console` | the last 64 KiB the machine's console printed, as it printed it | refused, `eacces` |

A console file is a tail, not a stream: each read gives the bytes held
when it is answered, so a person or a test that types a line and reads
the file again sees the answer. `uk_app_console` keeps the tail and
hands it to `erx_svc:set_file/2` at most once every 250 ms, and only
when output came since. A live terminal per machine is
[OD7](#open-decisions).

The commands, one line each, as `service NAME CMD ARG ...` writes them
([design-app-trees.md](design-app-trees.md#what-the-commands-show)).
None is one of rc.subr's words, which `service` keeps for itself:

| Command | Effect |
| --- | --- |
| `boot KERNEL` | boot a machine of the kernel |
| `halt KERNEL` | stop the machine at once (`unkernel_beam:stop/1`), killing it if it has not stopped in 30 s; refused with `ebusy` while a snapshot is being written, whose answer is then the file's fate |
| `snapshot KERNEL` | save the running machine to `/data/KERNEL.uksnap`; it runs on |
| `restore KERNEL` | boot a machine of the kernel from `/data/KERNEL.uksnap` |
| `input KERNEL TEXT` | type TEXT and a newline at the machine's console |
| `interrupt KERNEL` | type Ctrl-C at the machine's console |

`uk_app_ctl` matches the first word against the six verbs and the
second against the kernels the package carries, and takes the rest of
the line as bytes for `input`; it parses nothing else. A write is
answered once its effect is done: a snapshot's after the file is
renamed, which can take seconds. The table takes the next line
meanwhile, so `input freebsd ...` is not held behind a snapshot of
`linux`.

### Start flags

The declaration's `flags` are the kernels booted at the start, which
`/etc/start.conf` may change for one machine
([design-apps.md](design-apps.md#start-flags)):
`unkernel_flags="linux"` boots only Linux in the `unkernel` package. A
word that names no kernel the package carries is logged and skipped.
Flags carry no authority.

## What the app takes from erXos

| Need | How it is met | Where it is designed | Built |
| --- | --- | --- | --- |
| memory beyond 64 MiB | the declaration's `memory`, carved from `users` when the session starts; refused `no_memory` when `users` cannot hold it | [design-app-model.md](design-app-model.md#memory) | no: step 9 of its order of work ([OD4](#open-decisions)) |
| a place for snapshots | `needs data`: `/data`, the app's own directory, `noexec` | [design-packaging.md](design-packaging.md#where-an-apps-files-lie) | yes |
| a tree with `status`, `ctl` and files | `serves svc` | [design-app-trees.md](design-app-trees.md) | no ([todo-apps.md](todo-apps.md)) |
| `service NAME CMD` | writes `CMD ...` to the app's `ctl` | [design-app-trees.md](design-app-trees.md#what-the-commands-show) | no: it lands with the first app whose tree has a `ctl`, which this is |
| BeamAsm | none today | [OD2](#open-decisions) | no |
| schedulers | layout A: one per domain, which any session has; layout B: two or more online in one node | the `limits session` record's share | yes |
| the Pi's RAM | 4 GB in use | [OD6](#open-decisions) | no |
| installing at run time (the Pi) | `cp NAME.app /apps/` | [design-packaging.md](design-packaging.md#installing-updating-and-removing) | no: track A's part 3, after 0.2 |

No need is granted per app. The development manifests offer `data` in
their `apps` row, as they offer every service an app can safely hold
([design-app-model.md](design-app-model.md#what-an-app-holds)); the
demo asks for nothing else of the row. It holds no `net`: unkernel_beam
starts no network unless asked (`net => false`, `src/uk_vm.erl:774`),
and the demo never asks. It holds no `display` until
[OD7](#open-decisions) gives it a window.

## Suspend and resume

`snapshot linux` calls `unkernel_beam:snapshot(Vm,
"/data/linux.uksnap.new")`, then renames the file over
`/data/linux.uksnap`. A rename over a name commits only after the new
file's data, so a cut never leaves the name on a short file
([design-f2fs.md](design-f2fs.md#what-is-durable-when)): a crash or a
failed write leaves the previous snapshot whole, and a half-written
`.new` file is replaced by the next snapshot. The machine runs on.

`restore linux`, with no `linux` machine in the table, boots one with
`#{module => LinuxPath, restore => "/data/linux.uksnap"}`. unkernel_beam
takes the machine's options from the file, refuses one from another
kernel build or with a corrupt field, writes the saved pages into a
fresh instance and enters at `kw_resume`; the kernel reseeds its
randomness (`docs/snapshots.md:60-62`). Programs, files in the guest's
tmpfs and the guest's clock carry on from the save.

That gives the three cases the request names:

* **a new instance in the same session**: `snapshot`, `halt`, `restore`;
* **across a session**: `snapshot`, then `service unkernel-linux
  restart`, then `restore` in the new session, whose `/data` is the same
  directory;
* **across a reboot**: the same with a reboot between, on the
  Raspberry Pi's checklist.

`snapshot freebsd` is refused with `enotsup`: unkernel_beam answers
`kernel_cannot_resume` for a module without `kw_resume`, which the
FreeBSD kernel gains with its project's snapshot phase. When a FreeBSD
release exports it, the same commands work with no change here.

## Two kernels at once

**Layout A, the default.** `unkernel-linux` and `unkernel-freebsd` run
as two sessions: two domains, two ERTS nodes, two memory walls carved
from `users`. A machine keeps at most one core busy
(`docs/getting-started.md:103`), so each node needs one scheduler. One
app's end, or its node's exhaustion of its wall, ends only that app.
Each node loads only its own kernel's unit.

**Layout B.** `unkernel` runs both machines in one node, as
unkernel_beam supports at its pin. One wall holds both; the unit slots
differ by construction ([Hot lists](#hot-lists-and-slots)); the two
machines run in parallel only with two schedulers online, and an
exhaustion of the wall ends both. The node pays once for ERTS,
erlang_wasm and the app.

**Sizes.** Upstream's figure is about 1 GB of node memory per compiled
machine at 128 MiB of guest memory; the trial measured 1.8 to 2.0 GiB
on erXos with erlang_wasm 0.14.0. FreeBSD adds its larger guest memory,
512 MiB, and its initrd twice, once in the host's binary and once in
the guest's memory disk. So both kernels need about 2.5 to 4.5 GiB
together, an estimate the QEMU cells replace with measurements:

| Machine | `users` | Fits |
| --- | --- | --- |
| QEMU `virt`, 8 GiB, 4 CPUs, HVF | about 7 GiB | both layouts, and a restart's second wall beside the ended one |
| Raspberry Pi 4, 4 GB, all of it in use | about 3.2 GiB: 4 GB less the GPU's 76 MiB, Fiasco's reserve (238 MiB in the trial's record) and the system's sum (about 500 MiB), an estimate | one kernel at a time for certain; both only if the measured walls total under `users` |

A start that `users` cannot hold is refused with `no_memory`, and
`/svc/start` says so ([design-app-model.md](design-app-model.md#slices)).

**CPU.** App sessions take the `session` share. On the development
manifests its CPU set is every CPU of the board, so ERTS's
`logical_processors` counts them all and a program's
`sched_setaffinity` may pin a thread to any of them
([design-runtime.md](design-runtime.md#cpus-and-threads)); its rate,
9 ms in every 10 ms (900 mcpu), makes a run of one seat, so each
session's ERTS starts one scheduler, at CPU 0. In layout A both nodes
therefore run on CPU 0 and each machine runs at about half speed
while the other is busy; layout B on that share has one scheduler for both. Neither is
wrong, only slow, and the status file shows `schedulers_online`.

## Costs

| Operation | What it takes | The least it could take |
| --- | --- | --- |
| boot a machine | one read of the module from `/app`, parsed once by `wasm:compile`; one read of its unit, loaded once per node and shared by every machine of that kernel in it; FreeBSD's initrd read once into one binary, which the guest copies into its memory disk | the same, but for the read path below |
| read a package's bytes | through `erx_verity`, one 4 KiB cross-domain read per data block and per hash block, uncached: about 344 reads per MiB ([todo-storage.md](todo-storage.md)), so about 7,600 for Linux's module and unit and about 10,000 for FreeBSD's three files | one read per contiguous span; the package-read cache of that item |
| build a unit | on the build host, once per input set: 113.5 s and 9.0 GB of peak resident memory for 260 functions with 0.14.0; unmeasured for 0.17.0 | once per input set |
| snapshot | one pass over the guest's non-free pages, compressed; one file of about 3.3 MB written to `/data` and one rename | the same |
| restore | one read of the file, one decompression, one write of the saved pages into the fresh memory and zeroes over the gaps below `_end` | the same |
| console output | one message per output chunk to each subscriber; at most one copy of the 64 KiB tail to `erx_svc` each 250 ms | the same |
| guest memory | one fixed array of `memory_mib`, allocated at boot | the same |

The demo's own cost, the console tail, has a counting test (H9). The
package reads are `erx_verity`'s, and their counting test belongs to the
package-read cache's fix; the QEMU cells record the reads per boot for
[todo-performance.md](todo-performance.md), with two more costs that
nothing measures yet: how long loading a unit stalls other code loading
in an erXos node, upstream's "few seconds" on a laptop
(`docs/compiled-tier.md:246-247`), and the floor of FreeBSD's guest
memory.

## Concurrency and failure

* Each machine is a `uk_vm` process and its task processes, one of
  which runs wasm at a time. Machines of one node run in parallel up to
  its schedulers online.
* `uk_app_machines` owns the table and monitors every machine;
  `unkernel_beam` tells it `{unkernel_exit, Vm, Code, Reason}` when a
  kernel stops. A command runs in a process of its own when it waits
  (a boot, a snapshot, a restore), whose result is an event of the
  table, so no command waits behind another kernel's.
* A kernel's exit, a `poweroff` in the guest or a panic, puts its
  machine in `halted` with the code; the console file keeps its last
  output; nothing boots it again until a command does.
* A machine process that ends without the kernel's exit, a host bug,
  puts the machine in `failed` with its reason, in the field escape. The
  other machine runs on.
* A node that exhausts its wall ends: its session ends, and the start
  table's keeper starts the next within the row's intensity, as for any
  app. Its machines are lost, its snapshots kept.
* A snapshot waits until every task parks, retrying every 100 ms up to
  60 s (`src/uk_vm.erl:49-50`). `halt` during a snapshot ends the
  machine, and the snapshot fails; the previous file stands.
* `erx_svc`'s end ends the session, as a mint's end ends its domain
  ([design-app-trees.md](design-app-trees.md#serving-erx_svc)).
* A failure the storage domain gives a snapshot's write or rename is
  the command's answer; the previous file stands either way.

## Refusals

Each refusal is an errno of the file protocol, the answer to the `ctl`
write; its reason goes to the session's log.

| Command | Refused when | Errno |
| --- | --- | --- |
| any | a first word that is no verb, a missing kernel, `input` with no text | `einval` |
| any | a kernel the package does not carry | `enoent` |
| `boot`, `restore` | the kernel's machine is in the table and not `halted` or `failed` | `eexist` |
| `halt`, `snapshot`, `input`, `interrupt` | no running machine of the kernel | `enxio` |
| `snapshot` | the kernel cannot resume | `enotsup` |
| `snapshot` | a snapshot of it is in progress | `ebusy` |
| `snapshot` | the tasks did not park within 60 s | `eagain` |
| `snapshot` | `/data` is full, or another failure of the write or rename | that failure's errno |
| `restore` | no file | `enoent` |
| `restore` | a file of another kernel build, a corrupt one, or one whose machine options differ | `einval` |

A boot that would take the node past its wall is not refused: the
node's memory has no ceiling below the wall to judge it against, and
the session's end is the recovery that exists. The packages' `memory`
is sized for the machines their flags boot.

## Security and licenses

* **Clean room.** No design or implementation agent reads GPL source
  for the demo. The host changes are to Apache-2.0 code; the FreeBSD
  kernel's interface is known from its import section, freebsd-unkernel's
  BSD-licensed documents and the tests.
* **Containment.** A guest is a wasm instance whose every memory access
  erlang_wasm bounds-checks, in an app's session that holds `/app`,
  `/data` and its tree. Whatever a guest does, or a bug of erlang_wasm
  or unkernel_beam does, reaches those grants and no more: the app
  model's isolation of apps holds for it with no rule of its own
  ([design-packaging.md](design-packaging.md#invariants), PK1, PK4).
* **Snapshot files** decide what a restored machine believes
  (`src/uk_snapshot.erl:17-21`). They lie in the app's own `/data`,
  which only the app writes; `uk_snapshot` checks every field it reads.
  A forged file can do no more than the app that restores it.
* **Units are code.** Loading one runs it (`docs/compiled-tier.md:240-241`).
  They are built on the image builder's host from pinned inputs and
  sealed in the package by its hash tree, as its BEAM files are.
* **The `ctl`.** Its writers are the sessions that may command the
  start table ([design-app-trees.md](design-app-trees.md#security)).
  The reader compares two words with closed sets and takes the rest as
  bytes, so it has no structure to fuzz; `input`'s bytes reach the
  guest's console as typed text.
* **Console files** hold the guest's bytes unchanged, terminal escapes
  included, and `cat` writes them unchanged, as it writes any file
  another principal wrote
  ([design-app-trees.md](design-app-trees.md#what-the-commands-show)).
  `status` values are in the field escape.
* **BeamAsm**, if [OD2](#open-decisions) gives it to an app, makes JIT
  objects in the app's own space only, under the rule that the right to
  make code follows from the image.
* **Licenses.** The packages enter local images only, as
  `package-local`; a builder's Raspberry Pi card takes them by a
  run-time install. Nothing distributes them. The README names, for
  each GPL binary, the source it was built from, so that an image
  carrying it can offer that source when one is ever named for
  distribution.

## Verification and testing

### Host tests in the fork

`erx-app test` runs them on the host under stock OTP 29.1.2, against
the downloads `deps.lock` pins. A boot test passes when the shell
prints `UK-42` after the typed line `echo UK-$((6*7))`: the console
echoes the typed text, so only the shell's arithmetic prints `42`.

| Test | Passes when | Seeded failure that must fail it |
| --- | --- | --- |
| H1 `uk_app_ctl` | each verb with each kernel reads as its command; each refusal of [Refusals](#refusals) that the reader decides answers its errno | a reader that takes a kernel by prefix, so `lin` is read as `linux` |
| H2 `uk_app_table`, every state with every command and every event | each pair gives the table and effects listed in the test's table | a table that lets `restore` replace a running machine |
| H3 Linux boots | `UK-42` within the deadline, through the app's `input` path | `input` without its newline: the line is never run |
| H4 FreeBSD boots | `UK-42` from the kwbox shell | the `initrd` option reverted: no root file system |
| H5 FreeBSD's banner | the machine starts with no `linux_banner` export | the hard match restored: the start crashes |
| H6 snapshot and restore | a file written in the guest before `snapshot` reads back after `halt` and `restore` | a restore that boots afresh and ignores the file |
| H7 FreeBSD snapshot | `snapshot freebsd` answers `enotsup`, no file appears, and the machine still prints `UK-42` | `kernel_cannot_resume` mapped to `ok` |
| H8 both in one node | each kernel prints `UK-42`, each banner says compiled, and the two units' slots differ | both units built for one slot: the second boots interpreted |
| H9 console tail | 1,000 output chunks within 250 ms cause at most two `set_file` calls | a refresh on every chunk |
| H10 the unit's runtime | a unit built for erXos's runtime misses on the host with `{miss, architecture}` | the build without the runtime option: the unit loads on the host |

H10 waits for erlang_wasm's option ([OD3](#open-decisions)); until then
it is pending. The host tests with units run them built for the host's
own runtime.

### The QEMU suite

`unkernel` is a suite of `tools/lib/erx/qemu_suites/` that the gate
runs only when it is named on the command line. Its declaration says
it is an example's suite; a run that does not name it lists it as not
requested, which fails nothing, as a pending suite fails nothing
([QemuGate](../tools/lib/erx/qemu_gate.rb)). No landing or milestone
gate names it, since no gate fetches an example. Its file and its
runner are entries of `ExampleLists::EXEMPT` citing this section.

Each cell builds a local development image with the packages it
needs, boots QEMU `virt` with 8 GiB and 4 CPUs under HVF, types at
root's shell on the serial console and reads the tree:

| Cell | Passes when | Seeded failure that must fail it |
| --- | --- | --- |
| Q1 two apps | `unkernel-linux` and `unkernel-freebsd` started; each prints `UK-42` in its console file; each status says `compiled`; after `service unkernel-freebsd stop`, Linux still prints `UK-42` | packages packed without units: the status says `interpreted` |
| Q2 a new instance | a file written in the guest survives `snapshot`, `halt` and `restore` | `restore` mapped to `boot` |
| Q3 across a session | the same with `service unkernel-linux restart` between the snapshot and the restore | the snapshot written under the session's `/tmp`, which ends with it |
| Q4 FreeBSD refuses | `service unkernel-freebsd snapshot freebsd` exits with status 1 and the `enotsup` message; no file in its `/data` | the refusal answered `ok` |
| Q5 one app, both kernels | `unkernel` prints `UK-42` from both machines; both `compiled` | as Q1 |

Every cell records, for each app, its peak budget use as `/proc`
reports it, the times to `UK-42`, `schedulers_online` and the package
reads per boot; the packages' `memory` is set from those peaks. The
`compiled` checks are pending until the units can be built for erXos.

### The Raspberry Pi 4

A manual checklist, run on a 4 GB board with its RAM in use
([OD6](#open-decisions)) and a builder's own development card that
trusts the builder's package key: copy `unkernel-linux.app` and
`unkernel-freebsd.app` into `/apps`; start both; each prints `UK-42`;
`snapshot linux`, reboot the board, `service unkernel-linux start`
with no flags (`unkernel_linux_flags=""`), `restore linux`, and the
file written before the snapshot is there; then `unkernel.app` alone,
with both kernels. Record the ARM clock, the times to `UK-42`, each
app's peak and whether both layouts fit `users`.

## Relation to 0.2

Nothing of 0.2 depends on the demo: no 0.2 image carries it, no 0.2
gate runs its suite. Of what it stands on, `tree apps`, the app's
`/data`, is in 0.2; installing at run time follows 0.2 (track A's
part 3); app trees, the `users` pool, a runtime choice for apps and
the Pi's full RAM are not in [plan.md](plan.md).

### Order of work

Each step is one change with its tests. Steps 1 to 4 need nothing of
erXos and run now.

1. **The fork and its pins.** The repository, the three host changes,
   `deps.lock` with
   erlang_wasm 0.17.0, the FreeBSD hot list, the units for the host's
   runtime, and H3 to H8. If H3 to H8 fail on 0.17.0 and pass on
   0.16.0, the pin is 0.16.0 until a later release passes.
2. **The measurement behind [OD2](#open-decisions)**: Linux to `UK-42`
   with units on the host's interpreter and on its BeamAsm build.
3. **erlang_wasm's runtime option**, offered upstream, and H10; the
   SDK's `SDK.txt` states the runtime's `system_architecture` and
   emulator flavours, a line of the SDK table of
   [design-packaging.md](design-packaging.md#the-sdk).
4. **`unkernel_app`**, with H1, H2 and H9.
5. **What erXos owes the app**: `tree apps`, app trees with `service
   NAME CMD`, the `users` pool and [OD2](#open-decisions)'s outcome,
   each in its own design's order.
6. **In erXos**: the submodule `examples/unkernel/unkernel` with an
   `ORIGIN.md` beside it, the example flag of the QEMU gate, the suite
   and its `EXEMPT` entries; Q1 to Q5.
7. **The Pi**: [OD6](#open-decisions), installing at run time, the
   checklist.

Outside this design, for later: Linux's distributions (Alpine, Debian)
and FreeBSD's multi-user `minimal.uzip`, which need block devices backed
by files in `/data`, unkernel_beam's `uk_block` holding raw files that
the app domain's file layer must serve, and FreeBSD's `kwblk` speaking
the same protocol, all unverified; the guests' network; host directories
shared over 9p; `exec` over vsock, which needs kwtty in each guest.

## Open decisions

* **OD1. The packages' names.** An app runs one session at a time, so
  two instances are two packages. Recommended: `unkernel-linux` and
  `unkernel-freebsd` for layout A and `unkernel` for layout B, built
  from one source by one table. The alternative, letting one
  package run two sessions, changes the app model's one-session rule
  for an example's sake.
* **OD2. BeamAsm for an app.** Every app runs the interpreter image.
  The trial ran the compiled kernel on BeamAsm only; whether units on
  the interpreter are close enough is unmeasured. Recommended: measure
  first (step 2); if BeamAsm brings Linux to `UK-42` in at most half
  the interpreter's time, a declaration field `runtime jit`, admitted
  only on an image that carries the BeamAsm runtime, with
  design-packaging.md changed to say so; otherwise the interpreter and
  no change. Making every app BeamAsm is the other way, at the cost of
  slower app starts on one CPU.
* **OD3. Building a unit for another runtime.** erlang_wasm ties a
  unit to the building node's architecture string. Recommended: offer
  upstream an option naming the target runtime, and pin the first
  release that has it; until then the kernels run interpreted on erXos.
  The alternatives are a fork of erlang_wasm pinned by commit, a second
  fork to keep, or building units inside an erXos guest at pack time,
  which needs a guest of more than 9 GB.
* **OD4. Memory before the `users` pool.** The demo's walls of 2 to
  4 GiB need the pool. Recommended: wait for step 9 of
  design-app-model.md's order of work; steps 1 to 4 above proceed
  meanwhile. The alternative, a test machine that grows the `apps`
  row's budget by its added RAM, is mechanism the pool deletes.
* **OD5. The FreeBSD release.** The fetch needs the FreeBSD kernel and
  initrd at pinned URLs. Recommended: the FreeBSD project publishes
  each build as a release with the module stripped of DWARF, the
  initrd, the single-user command line, and a build record naming the
  freebsd-src-wasm, freebsd-unkernel and pithings/unkernel commits and
  the toolchain; the unkernel commit is not pinned by that repository
  today.
* **OD6. The Raspberry Pi 4's RAM and app places.** Every Pi image uses
  1 GB, too little for one machine, and the Pi's `apps` row holds one
  app, the kiosk's place. Recommended: a platform design for the
  board's full RAM, keeping device memory in the first GiB where the
  card controller's DMA reaches
  ([design-device-dma.md](design-device-dma.md)); and `max` on the Pi
  sized for the apps a card trusting `package_keys` installs. The demo's
  Pi checklist waits for both.
* **OD7. A live console.** The console files are tails, enough for the
  tests and for typing a line at a time. Recommended: when the session
  holds a display, a terminal window per machine, through a public SDK
  entry that runs the display's terminal over a byte stream rather than
  a tty; later, after the tree. The other way, a streaming file in
  `erx_svc` with a `cu`-like command, adds mechanism to every app tree.

## References

* unkernel_beam, `1273f1de8b4ad5f8eded6a71bccfb4e1ab3d668e`:
  `src/uk_vm.erl`, `src/uk_host.erl`, `src/uk_snapshot.erl`,
  `src/uk_console.erl`, `src/uk_block.erl`, `README.md`,
  `docs/snapshots.md`, `docs/getting-started.md`, `Makefile`,
  `rebar.lock`.
* erlang_wasm 0.17.0: `CHANGELOG.md`, `src/wasm_jit.erl`,
  `src/wasm_unit_file.erl`, `src/wasm_code_cache.erl`,
  `scripts/wasm-units.escript`, `docs/compiled-tier.md`,
  `docs/snapshots.md`.
* freebsd-unkernel, `a1c0ca706302227ab8b14ef53f73dde407221bea`
  (BSD-2-Clause documents and scripts only): `README.md`, `PLAN.md`,
  `docs/build.md`, `scripts/kboot.sh`; the import and export sections of
  `kernel-main.wasm`, SHA-256 `f3ee14dc...c305`.
* [design-packaging.md](design-packaging.md),
  [design-app-model.md](design-app-model.md),
  [design-app-trees.md](design-app-trees.md),
  [design-apps.md](design-apps.md),
  [design-runtime.md](design-runtime.md#beamasm),
  [design.md](design.md#dependencies).
