# Where a system shows a service's state and takes its commands

A point-in-time research record, written 2026-12-05 on an Apple Silicon
Mac running macOS 27.0.1. It asks how Plan 9, Inferno, FreeBSD, QNX
Neutrino and macOS answer one question: where does a service's or a
driver's current state live, where do its commands go, and are the two
in one place? It is input to a design that makes erXos's `/svc` and
`/proc` consistent. It decides nothing and recommends nothing; it names
the trade-offs each answer would bring to erXos.

**Method and sources.** Every statement about another system cites a
file fetched over HTTPS on 2026-12-05 from the project's official
source at a pinned commit or page, kept under
`~/erxos-ref/sources/svc-survey-2026-12-05/`, its SHA-256 listed under
Sources at the end. Only permissive sources and official documentation
were read: Plan 9 (MIT), Inferno (MIT), FreeBSD (BSD), QNX's published
documentation, macOS manual pages with a BSD notice or none, and one
page of Apple's documentation archive. No GPL, LGPL, AGPL, APSL or CDDL
file is cited; no Linux, Fuchsia or Zircon source was read. macOS's
`ioreg(8)` carries an APSL notice; it was deleted from the reference
copy when the notice was seen, and nothing here rests on it. Haiku and
Redox were not surveyed. A statement no read source supports is marked
**unverified**.

## The question, in erXos today

erXos has two homes for what a user reads and writes about a running
thing:

* **`/proc`** is the inspector's tree, read-only, rendered in the
  reader's own runtime. A `status` file holds one attribute a line:
  name, value and reporter, tab-separated, every field escaped, and a
  value without an `ok` status printed as `[unknown]`, `[partial]`,
  `[unsupported]`, `[timeout 500]` or `[error]`
  ([design-live.md](design-live.md#the-proc-tree), "Content"). Each
  attribute has a type and a visibility in `abi/inspection.txt`
  (`visible any`, `all` or `owner`), so one path can show a session
  fewer fields than the machine-wide scope sees
  ([design-live.md](design-live.md#inspection), "Scopes"). The Wi-Fi and
  Bluetooth domains report their paths (`path wifi wifi` with
  `served_by wifi`, `path bt bt` with `served_by bt`,
  `abi/inspection.txt` lines 540-553), and the system domain reports
  the clock (`path clock time`) and the CPU clocks (`path cpu_clock
  cpufreq *name`, lines 537-539).
* **`/svc/NAME`** is a tree the service itself serves: `ctl` for one
  command a write, `status` "where the service has words of its own",
  and other files its design names
  ([design-app-trees.md](design-app-trees.md), opening section). The
  Wi-Fi domain serves only `ctl` at `/svc/wifi`
  ([design-wifi.md](design-wifi.md#control-and-inspection), "The tree");
  its state is at `/proc/wifi` ("What `/proc` shows"), where the
  networks, holds and verdicts are `visible all` and the chip and radio
  `visible any`. The Bluetooth domain's state is at `/proc/bt`, every
  path `visible all` ([design-bluetooth.md](design-bluetooth.md#inspection)).

So a user who writes `reconfigure` to `/svc/wifi/ctl` reads the result
at `/proc/wifi/status`. design-app-trees.md weighed the opposite case,
an app's status as typed records under `/proc/svc/NAME`, and turned it
down: the inspector would have to route a path into an app's runtime,
each app would have to declare kinds in erXos's schema, and an app's
words would live in two places with two gates ("Alternatives
considered", "The read and write split"). It keeps `/proc` for "what
the system observes" and puts "a service's own words" in the service's
tree ("What /proc keeps").

## Plan 9

Sources: Plan 9 from Bell Labs, `plan9foundation/plan9` at `ed1a9c2`:
`sys/man/3/ip`, `proc`, `ether`, `srv`, `sys/man/4/factotum`,
`sys/man/8/ndb`, `sys/src/9/ip/devip.c`, `sys/src/9/port/devproc.c`.

1. **Where state and commands live.** In one directory per thing, as
   sibling files. An IP connection is `/net/tcp/N/` with `ctl`, `data`,
   `local`, `remote`, `status`, `err` and `listen`; an interface is
   `/net/ipifc/N/` with `ctl` and `status` (ip(3), lines 10-40). Opening
   `clone` makes a new one and returns its `ctl`; "A connection is
   controlled by writing text strings to the associated `ctl` file"
   (ip(3), lines 540-563). `status` "contains protocol-dependent
   information to help debug network connections", `local` and `remote`
   hold the addresses, and after an error on `data` the `err` file
   "contains the reason for error" (lines 679-693). A process is
   `/proc/N/` with read-only `status` (twelve fixed-width fields), `ctl`
   for `stop`, `start`, `kill` and others, and `note` to post a note
   (proc(3), lines 119-139, 203-214, 258-272). The rule is the thing:
   everything about connection N is under N, with one file for each
   kind of access. The same holds for a user-level server: factotum
   serves `rpc`, `proto`, `confirm`, `needkey`, `log` and `ctl` in one
   directory, and its `ctl` is both ways: written to add keys and, "when
   read, it returns a list of keys" (factotum(4), lines 40-66). Ethernet
   puts `ctl`, `stats` and `ifstats` side by side (ether(3), lines
   9-16); `/net/cs` takes a query and returns its answer in one file
   (ndb(8), lines 226-251).
2. **Types, absence, failure.** Text only. Each file's format is fixed
   by its manual page: proc(3)'s `status` is twelve fields "each
   followed by a space", widths given (lines 121-139); ipifc `status`
   is nine whitespace-separated fields on its first line (ip(3), lines
   331-336). Nothing marks a value as unknown; a field is a number or a
   string the page defines. A failed command fails the `write` with an
   error string, set by the server: `error("bad specification")`,
   `error("short control request")` (devip.c, lines 311, 1135). A
   failure of the connection itself is kept as text in `err`.
3. **Who may read and who may command.** Per file, by the file's owner
   and mode. In devip.c `status`, `local` and `remote` are created
   `0444`, readable by all, while `ctl`, `data`, `err` and `listen`
   carry the connection's owner and mode (lines 78-104), whose default
   is `0660` (line 445); `clone` is `0666` and `stats` `0444` (lines
   116-120). For a process, `status`, `fd`, `ns` and `segment` are
   `0444` and `ctl`, `mem`, `note` and `regs` take the process's own
   mode (devproc.c, lines 78-96). There is no per-field rule: a field
   readers may not see goes in another file, as factotum hides a secret
   attribute by printing its name with `?` and leaves out any attribute
   whose name starts with `!` (factotum(4), lines 56-66, 240-245).
4. **How a user finds it.** By path (`cat /net/tcp/3/status`, `echo
   kill > /proc/N/ctl`); ps(1) reads the same files.
5. **Why split by file, not by place.** The pages give no rationale.
   The source shows that separate files let status be world-readable
   while control is owner-only, with no rule beyond file modes; that
   this was the reason is **unverified**. (`/srv` holds posted channels
   to services, not their state: srv(3).)

## Inferno

Sources: Inferno, `inferno-os/inferno-os` at `36616fe`: `man/3/ip`,
`man/3/prog`, `man/4/registry`.

1. Inferno keeps Plan 9's model for the IP stack and processes:
   `/prog/N/` has a read-only `status` of seven space-separated fields
   and a `ctl` taking `kill`, `killgrp`, `exceptions` and others, side
   by side (prog(3), lines 30-49, 110-140). It adds one distinct answer:
   **registry(4)**, a file server "that provides registration and
   location of services by their attributes where services come and
   go" (lines 22-26). It serves "a one-level directory containing a few
   control files and one file per registered service" (lines 43-44):
   `new` to register, `index` listing every service with its
   attribute/value pairs, `find` to filter by attributes, and `event`,
   whose read blocks until the registry changes (lines 63-130). A
   service's description lives in the registry, not in the service: the
   service writes its own attributes into its file, and by default the
   entry is removed when the service closes the file (lines 67-93).
2. Text, one or more quoted words a line (lines 45-61). An attribute a
   service did not write is absent. A registration whose name is taken
   fails the write (line 81).
3. "A service file created by `new` may be read by anyone, but may be
   written only by its owner" (lines 130-131).
4. By path, under the conventional mount point the page names (lines
   33-37), or with the `find` filter.
5. The registry separates *finding* a service, and its advertised
   attributes, from *talking to* it: the entry ends with the
   registration's file, so a listing never names a service that has
   gone. The registry holds what the service says about itself; it does
   not observe the service.

## FreeBSD

Sources: FreeBSD releng/15.1 at `3eb35a5`: `usr.sbin/service/service.8`,
`libexec/rc/rc.subr`, `sbin/sysctl/sysctl.8`, `sys/sys/sysctl.h`,
`sys/kern/kern_sysctl.c`, `sys/kern/subr_bus.c`, `sys/net80211/ieee80211_freebsd.c`,
`sbin/ifconfig/ifconfig.8`, `share/man/man4/procfs.4`,
`sbin/devd/devd.8`, `share/man/man4/devctl.4`.

1. **Where state and commands live.** Three mechanisms, each joining
   state and control in one place, split by kind of thing:
   * **A daemon** is reached through its rc.d script: `service NAME
     status` runs the script's `status` command, whose default prints
     "NAME is running as pid N." or "NAME is not running." and returns
     1 (rc.subr, lines 1465-1474), and `service NAME start`, `stop`,
     `restart` and the script's `extra_commands` act on it (rc.subr,
     line 1126; service(8), lines 166-168 for `status`). State and commands share one entry point, a
     command, not a path. What the daemon says beyond "running" is up
     to the script.
   * **Kernel and driver state** is a sysctl tree. A device gets
     `dev.DRIVER.UNIT` with read-only `%desc`, `%driver`, `%location`,
     `%pnpinfo` and `%parent` (subr_bus.c, lines 352-381), and the
     driver adds its own nodes beside them. A wireless interface gets
     `net.wlan.N` with a read-only `%parent` and read-write
     `driver_caps` and `debug` (ieee80211_freebsd.c, lines 286-297).
     Each node is read-only or read-write by its flags (`CTLFLAG_RD`,
     `CTLFLAG_WR`, `CTLFLAG_RW`, sysctl.h lines 81-83), so a tunable
     and its reading are one node.
   * **A network interface** is shown and changed by one command:
     ifconfig "displays the current configuration for a network
     interface when no optional parameters are supplied" (ifconfig(8),
     lines 405-412) and changes it when given some.
2. **Types, absence, failure.** sysctl values are "integers, strings,
   and opaque types"; `sysctl -t` prints a node's type, `-d` its
   description, and opaque values are shown as hex dumps or left to
   purpose-built programs such as ps(1) and netstat(1) (sysctl(8),
   lines 86, 166, 184-198). A node that does not exist is absent from
   the tree; how sysctl(8) words that is not in the page read
   (**unverified**). A write to a node without `CTLFLAG_WR` fails
   `EPERM` (kern_sysctl.c, lines 2357-2361). There is no "unknown" or
   "timed out" value; a handler returns a value or an error. rc.d
   `status` reports through its exit status and one line of text.
3. **Who may read and who may command.** For sysctl, reading needs no
   privilege beyond what a node's handler checks; writing needs
   `PRIV_SYSCTL_WRITE` unless the node is `CTLFLAG_ANYBODY`, a jail's
   root may write a `CTLFLAG_PRISON` node, and a `CTLFLAG_SECURE` node
   is refused above its securelevel (kern_sysctl.c, lines 2380-2400;
   sysctl.h, lines 85-87). In capability mode a node is read or written
   only if marked `CTLFLAG_CAPRD` or `CTLFLAG_CAPWR` (kern_sysctl.c,
   lines 2365-2377). Rules are per node, so per field. ifconfig shows
   any user the configuration; "Only the super-user may modify the
   configuration of a network interface" and "Only the super-user can
   initiate a scan" (ifconfig(8), lines 419, 2070). `service` runs the
   script as the caller, so stop and start need what the script needs.
4. **How a user finds it.** By command (`service -e`, `service -l`,
   `ifconfig`, `sysctl -a`, `sysctl dev.re.0`), each with its own
   syntax. Device events are a stream, not state: devctl(4) reports
   changes "in realtime" to one reader (lines 37-44, 70-75), and devd(8)
   relays them through `/var/run/devd.seqpacket.pipe` (lines 143-162).
5. **The procfs case.** FreeBSD's procfs puts a process's state and
   its `note` and `notepg` control files in one directory, as Plan 9
   does (procfs(4), lines 40-60, 163-170). It is deprecated: "Users are
   advised to use libprocstat(3) and kvm(3) instead" (procfs(4), lines
   16-22). The page states no reason. Why FreeBSD moved away from it is
   **unverified** by any source read here.

## QNX Neutrino

Sources: QNX SDP 8.0 documentation, pages dated 2026-11-05: Writing a
Resource Manager (overview, "Why write a resource manager?"),
`devctl()`, Programmer's Guide "Processes" (the `/proc` filesystem), `pidin`,
`slm`, `slmctl`.

1. **Where state and commands live.** In the one path a server
   registers. "A resource manager is a process that registers a
   pathname in the filesystem namespace. Other processes use that
   pathname to communicate with the resource manager" (Writing a
   Resource Manager, overview). Data goes through `read()` and
   `write()`, and "for control-type messages that don't fit into a
   read/write model, there's `devctl()`" ("Why write a resource
   manager?"). A `devctl()` command carries its direction in its code:
   `__DIOF` gets information from the device, `__DIOT` passes
   information to it, `__DIOTF` does both (`devctl()`, "Direction").
   So a state query and a command are both `devctl()` calls on the same
   open file. The process manager does the same for processes: with "a
   file descriptor to a particular process's `/proc/pid/ctl` file, you
   can get information about and control that process and its
   associated threads", the queries returning a `procfs_status`
   structure (Programmer's Guide, "Manipulating a process or thread").
   The service launcher slm takes "control and query commands" at one
   access point, `/dev/slm` by default (slm, `-n`; slmctl): `start`,
   `stop` and `restart` beside `active`, `dead`, `listall`, `needs`,
   `usedby` and the other queries (slmctl, "Control and query
   commands").
2. **Types, absence, failure.** `devctl()` passes binary structures
   whose types are the command's; the text a user sees comes from a
   utility (`pidin` formats `/proc`'s data with `printf`-like codes,
   pidin `-F`). Failure is an errno: `ENOTTY` "the device doesn't
   support the dcmd command", `EPERM` "the process doesn't have
   sufficient permission to carry out the requested command", `EIO`
   for a hardware error (`devctl()`, "Errors"). slm's query answers
   are component names and states such as `DEAD`, `STARTING`, `WAITING`
   (slmctl).
3. **Who may read and who may command.** The resource manager decides,
   per open and per command; `devctl()` reports a refusal as `EPERM`.
   Whether QNX offers a declarative per-command rule beyond the path's
   file permissions and procmgr abilities is not in the pages read
   (**unverified**).
4. **How a user finds it.** By path under `/dev` or `/proc` and by a
   utility for each (`pidin`, `slmctl`); POSIX utilities work where the
   server speaks `read` and `write` ("Why write a resource manager?":
   "the utilities can be used for communicating with the resource
   managers").
5. QNX does not split state from control by place. Its split is by
   *operation*: bytes through `read`/`write`, everything structured
   through `devctl()`, both on one path. The stated reason is to keep
   "the number of different interfaces that clients need to use to a
   minimum" ("Why write a resource manager?").

## macOS / Darwin

Sources: macOS 27.0.1's installed `launchctl(1)` and `sysctl(8)` (BSD
notice); Apple's archived "The I/O Registry" page
of *IOKit Fundamentals*.

1. **Where state and commands live.** Behind commands, per subsystem.
   A service's state is printed by `launchctl print SERVICE-TARGET`:
   "its current state, execution context, and last exit status"
   (launchctl(1), lines 261-267); its commands are other subcommands of
   the same tool: `kickstart`, `kill`, `enable`, `disable`, `bootstrap`,
   `bootout` (lines 90-260). Kernel tunables are sysctl, as on FreeBSD
   (sysctl(8), lines 50-51). Device state is the I/O Registry, "a
   dynamic database that describes a collection of 'live' objects"
   whose properties can be viewed from user space (The I/O Registry,
   first section). How a command reaches a driver is not on the page
   read (**unverified**).
2. **Types, absence, failure.** `launchctl print` output "is NOT API in
   any sense at all. Do NOT rely on the structure or information
   emitted for ANY reason" (lines 268-277); `blame` and `procinfo` are
   "only intended for debugging" (lines 252-260, 293-300). The I/O
   Registry's properties are typed key-value dictionaries, the same
   form as a driver's property list (The I/O Registry).
3. **Who may read and who may command.** Per domain: for the system
   domain, "Anyone may read or query the system domain, but root
   privileges are required to make modifications" (launchctl(1), lines
   34-37); some reads also need root (lines 300-310).
4. **How a user finds it.** By command and service target
   (`system/NAME`, `gui/UID/NAME`, lines 32-60); no path.
5. One command joins both; the split is read freely versus modify
   with privilege, at the domain, not at a field.

## Comparison

| System | State lives | Commands go | Same place? | Read vs. command rights | Types and absence | Found by |
| --- | --- | --- | --- | --- | --- | --- |
| Plan 9 | `status`, `local`, `stats` files in the thing's directory | `ctl` in the same directory | same directory, separate files | per file mode: status `0444`, ctl owner's mode | fixed text formats per page; no unknown marker; write error string | path |
| Inferno | as Plan 9; registry entry for advertised attributes | `ctl`; registry `new` | same directory; registry is a third place for "who offers what" | registry: read by anyone, write by owner | quoted words; absent attribute absent | path, `find` |
| FreeBSD daemon | `service NAME status` (run state + script's words) | `service NAME start/stop/...` | one command | the script's | exit status, a line of text | command |
| FreeBSD kernel/driver | sysctl node (`dev.*`, `net.wlan.*`) | same node, if writable | same node | per node: read open, write privileged unless `ANYBODY`; capability-mode flags | int, string, opaque; `-t`, `-d` | command, MIB name |
| FreeBSD interface | `ifconfig IF` | `ifconfig IF ARGS` | one command | read any user, modify root | text | command |
| QNX | server's path, `devctl` "from" commands | same path, `devctl` "to" commands; slm's `/dev/slm` | same path | the server's, per command, `EPERM` | binary structs; errno | path + utility |
| macOS | `launchctl print`, sysctl, I/O Registry | `launchctl` verbs, sysctl | one command per subsystem | read anyone, modify root, per domain | print output is not API; registry typed | command |

Two things are common to every system surveyed. None of them puts a
daemon's or driver's own state in a different tree from its controls:
where state and control are split, they are split into sibling files
of one directory (Plan 9, Inferno) or into two operations on one name
(QNX's `devctl` directions, sysctl's read and write, `ifconfig` with and
without arguments). And each keeps a separate, *system-observed*
record of a process apart from the service's own words: Plan 9's and
QNX's `/proc`, FreeBSD's `ps` over libprocstat, `launchctl print`'s
run state and last exit status, rc.d's "running as pid N".

## What each answer would mean for erXos

These are trade-offs, not a choice.

### By thing: `/svc/NAME` holds the service's state and its `ctl`

`/proc` becomes the machine (kernel, domains, processes, devices), and
Wi-Fi state moves next to `/svc/wifi/ctl`.

* *Matches* Plan 9's per-thing directory, sysctl's one node, QNX's one
  path and `ifconfig`'s one command: the result of a write is read
  beside it.
* *Costs* whatever of `/proc`'s record `/svc` does not carry: types,
  the `[timeout N]` and `[partial]` statuses, the reporter column,
  escaping in the reader's runtime, and per-attribute visibility. The
  `erx_svc` status line keeps escaping and `[unknown]` by omission but
  has no type, reporter or per-field visibility
  ([design-app-trees.md](design-app-trees.md#a-status-line)). Wi-Fi's
  `visible any` and `visible all` fields would become files with
  different grants, as in Plan 9 and factotum, or a facet per reader
  class.
* *Trust:* a `/svc` file is the service's word under its grant; a
  configured domain's `/proc` record passes the inspector's checks
  ("What the inspector believes", design-live.md). Moving the Wi-Fi and
  Bluetooth records drops that distinction unless `/svc` gains it.
* *Mechanism:* either the domain serves `/svc/NAME/status` as text, or
  the inspection path is shown inside the service's tree, the reverse
  of the mount design-app-trees.md rejected ("Service trees mounted
  under `/proc/svc/NAME/`").

### By verb: `/proc` reads, `/svc` acts

Today's shape, made uniform: all readable state is an inspection path,
and `/svc/NAME` holds `ctl` and other write paths.

* *Matches* no surveyed system for a service's own state; the nearest
  are the separate process records (`/proc`, `ps`, `launchctl print`),
  which hold the system's view of a process, not the service's state.
* *Keeps* one renderer, one escaper, types, honest statuses and
  per-field visibility for everything a user reads.
* *Costs* the confusion the user reported (two places and two names
  per service), schema kinds in `abi/inspection.txt` for every service
  with state, and for an app the routing design-app-trees.md found
  missing.

### Third models seen

* **Split by who reports** (rc.d's "running as pid N", Plan 9 and QNX
  `/proc` beside a service's own files, launchctl's run state): the
  system's record of the thing (running, pid, last exit, restarts)
  stays in the system's tree; what the service itself knows (joined
  network, radio, bonds) sits beside its `ctl`. This is close to what
  design-app-trees.md states for apps; Wi-Fi and Bluetooth sit on the
  `/proc` side today because their runtimes report through the
  inspector.
* **One name, two operations** (sysctl, QNX `devctl` directions,
  `ifconfig` with and without arguments): read and command the same
  name, rights per node. For erXos, a `ctl` whose read returns state,
  as factotum's does, which loses Plan 9's separate file modes; or
  writable attributes in the inspection schema, which makes `/proc`
  writable.
* **A registry of advertised attributes** (Inferno registry(4)): a
  service publishes its description to a third party, and the entry
  ends with the publisher. erXos's `/svc` listing already follows the
  capability registry; this would add attributes to the listing, not a
  home for state.

Open for a design either way: which of `/proc`'s promises a service's
state must keep; whether a field some sessions may not read is a file
with its own grant or a visibility rule; where a configured domain's
run record lives (`/proc/domains/ID` holds it today); and how much the
path matters when `ifconfig wlan0` and `service NAME status` hide it,
as every FreeBSD and macOS tool does.

## Sources

All files under `~/erxos-ref/sources/svc-survey-2026-12-05/`, fetched
2026-12-05. SHA-256 of each file used:

| File | Origin | SHA-256 |
| --- | --- | --- |
| `sys/man/3/ip` | plan9foundation/plan9 `ed1a9c21e329` | `d102ea206201dc7c9e499024f51ad30e70c70d2534020d809a13fab8ce4745cb` |
| `sys/man/3/proc` | same | `f6eec71ca299218bf687c7eab712aac3bc4d2c5f9928a95e65254e92b679a612` |
| `sys/man/3/ether` | same | `a6298fc48f7b389594a08d053c223c31b53ad5fa4e4887b4c01319a24ebfe8c4` |
| `sys/man/3/srv` | same | `938d816dbee54c7e1f4fbc7c33c0fae9e0521d9922d94124899f594c3a97d7a0` |
| `sys/man/4/factotum` | same | `09459a14c30c428f0447e85dd47e5ae133ac61e7a339fffd11b55ff280c1adc3` |
| `sys/man/8/ndb` | same | `1f5adc09fa5a8c54d060b310dcf9f4a661ea10475f85c8848563efa6c308e518` |
| `sys/src/9/port/devproc.c` | same | `1cb0f5534a3ba8405d3012bb454ea3d4f97a08c0c2b613dd57e9a2cf9fe07518` |
| `sys/src/9/ip/devip.c` | same | `801f8c4867f6465b2cefbd549ebeb9d277e23f713694b8d09903bfc6d20dcb8b` |
| `man/3/ip` | inferno-os/inferno-os `36616fe590c2` | `75cb60e3d00e25a8c3f43497283f53a84c48bfaba4c5b39edf8830e8b7546107` |
| `man/3/prog` | same | `702a8739170b802ef386e9a5824bc119bba65231c775ead8b9fe5a8a6004addf` |
| `man/4/registry` | same | `aa257e4903a9ffd9624f0fb2439c701684e46bf4494a6dac8eba0e2416026df5` |
| `usr.sbin/service/service.8` | freebsd/freebsd-src releng/15.1 `3eb35a58c777` | `2135a3079352a0af96c429ef3ffeb518c28b4107ee5d53ff94279d407787bd35` |
| `libexec/rc/rc.subr` | same | `f934e89957223f4816821a3ccf2e8f476d28d906358cdf06cfd6db65ab44cbb1` |
| `sbin/sysctl/sysctl.8` | same | `183571537bb9f30ba2929f7b5d8bee7884b2399f681a5d9dd55f8f137cb8ada6` |
| `sys/sys/sysctl.h` | same | `d8e174eb0465553611df915ab557df382d267ab0e6e4a293573ae17da68f1054` |
| `sys/kern/kern_sysctl.c` | same | `a516eefb8f7574983fc0b128571b554c7edef8c497b70b89a7471f7f46a675ec` |
| `share/man/man4/procfs.4` | same | `6798597fa32d27b4a7e104448752d4bd5aaf7201db0f4b594f075f2c6bc50884` |
| `sbin/devd/devd.8` | same | `370235415074a1749fa3cc9a4a14427ef2b4d4056b1f1e909e1573c2eaf39632` |
| `share/man/man4/devctl.4` | same | `e36eff8bd2370905c284f9148e88648973688a205c60fb44ddbcbdc749bdc40f` |
| `sbin/ifconfig/ifconfig.8` | same | `745effccdbede31d74eb7f617b92ea68439ca3e91f8d72dab402d6a594c1466e` |
| `sys/kern/subr_bus.c` | same | `28eec6fb2e779a906810d949a45637758fcde5394cef8c7067cc3bb67df596dd` |
| `sys/net80211/ieee80211_freebsd.c` | same | `1863bf5d81167ab5d65fbf72aded59a8cf9f090dbcbb0c582cbaa1a2aee3cd8e` |
| `com.qnx.doc.neutrino.resmgr/topic/overview.html` | qnx.com/developers/docs/8.0 | `6c1258d7c8e050f8e2ec87b0cf2030d94092018c37cfbb141af317f8c7ef0ef0` |
| `com.qnx.doc.neutrino.resmgr/topic/overview_WhyWrite.html` | same | `29134289f566727d2b32bfa8121aa0481c1c2dc14ea1dcea3c571799eb207b3c` |
| `com.qnx.doc.neutrino.lib_ref/topic/d/devctl.html` | same | `01b7ceef60a6e28dc470501ae3f84869b258227a68fe73b1e78fd6bc5a52b803` |
| `com.qnx.doc.neutrino.prog/topic/process_proc_filesystem.html` | same | `76378ddced63dc0f941aa8fb6a4b893f7bba1057f8eeab12db3dbcfa0874356d` |
| `com.qnx.doc.neutrino.utilities/topic/p/pidin.html` | same | `93656f710b6c4df8c51fac5efdb01207dee0e3052c9d347184d1e1d72eab3f6a` |
| `com.qnx.doc.neutrino.utilities/topic/s/slm.html` | same | `baa73fb1256da687b2de5bc361ab0f0470576d03caf7026b3e0c62e3aade019a` |
| `com.qnx.doc.neutrino.utilities/topic/s/slmctl.html` | same | `96b67b4253316f2f13fc94f7e33e4af44625521433c2712ec631ab421a497a15` |
| `launchctl.1` | macOS 27.0.1 (26A434), `/usr/share/man/man1` | `cf8752dd8eb8c3370c7d03b333430aa68a665c907c475ea407cb1b6542083ae2` |
| `sysctl.8` | same, `/usr/share/man/man8` | `8d78e06342d7cf032e8dd0982349aa8a6d443b27d8e1d1305fe9ae1f5be8b72f` |
| `IOKitFundamentals/TheRegistry/TheRegistry.html` | developer.apple.com/library/archive | `b0f710daf4c8c2b5e92554fa74cbdff4dcbad2b81ca0f96b3dd16e04530a8e4d` |

QNX pages are cited by page and section; the manual pages and sources
by line in the pinned file. erXos documents are cited at the tree this
record was committed on.
