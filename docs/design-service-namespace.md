# Services: state and commands at `/svc/NAME`

Everything a user reads or writes about a service is in one directory,
`/svc/NAME`: its state in `status` and the directories beside it, its
commands in `ctl`. `/proc` is the system's own account of the machine
and of what runs on it (the kernel, the CPUs, memory, domains,
processes, devices), and takes no commands. A device's files are under
`/dev`.

One question places anything: does `service` take its name? Then it is
at `/svc/NAME`. Is it a device? Then it is at `/dev/NAME`. Otherwise it
is the machine's, at `/proc`.

The design moves no mechanism and adds one rule. The state of a system
service stays a typed record of the inspection schema, collected by the
service, checked by the inspector, and rendered and escaped in the
reader's own runtime; only the place its file is shown changes, from
`/proc` to the service's directory. An app's `status` stays the app's
own words in the tree the app serves
([design-app-trees.md](design-app-trees.md)).

This is a document of its own, and not a part of design-app-trees.md,
because the rule belongs to none of the three designs it joins: the
inspector's records ([design-live.md](design-live.md#the-proc-tree)),
the trees services serve ([design-app-trees.md](design-app-trees.md))
and the namespace that places both
([design-files.md](design-files.md#namespaces)). Each of those keeps its
mechanism and cites this document for where a service's files lie. The
decision row of [design.md](design.md#decisions) states the rule.

## Context

### The problem

A user who writes `limit arm 600` to `/svc/cpufreq/ctl` reads what it
did at `/proc/cpufreq/arm/status`. One who writes `reconfigure` to
`/svc/wifi/ctl` reads the result at `/proc/wifi/status`. The Bluetooth
bonds are listed twice, as the file `/svc/bluetooth/bonds` and as the
records under `/proc/bt/bonds`, for two sets of readers. The start
table's commands go to `/svc/start/ctl` and its state is at
`/proc/apps`, under a name that is neither the service's nor the
tree's. The Bluetooth service is `bluetooth`
under `/svc` and `bt` under `/proc`. An app's state, by contrast, is
beside its commands, at `/svc/NAME/status`.

So where a service's state lies depends on who serves it, which a user
has no reason to know, and each new service adds a top-level name to
`/proc`.

### What other systems do

[research-service-namespace.md](research-service-namespace.md) surveys
Plan 9, Inferno, FreeBSD, QNX Neutrino and macOS from their sources and
manuals. Two findings hold for every one of them:

* **None puts a service's own state in a different tree from its
  commands.** Plan 9 and Inferno use sibling files of one directory
  (`/net/tcp/N/status` and `ctl`, `/proc/N/status` and `ctl`); FreeBSD's
  `sysctl` reads and writes one node, `ifconfig` shows and changes one
  interface, and `service NAME status` sits beside `service NAME stop`;
  QNX reads and commands one path through `devctl()`; macOS uses one
  command for both.
* **Each keeps the system's own record of a process apart from the
  service's words**: Plan 9's and QNX's `/proc`, FreeBSD's `ps` and
  rc.d's "running as pid N", `launchctl print`'s run state.

Plan 9 gives read access without the command right by file mode: an IP
connection's `status` is `0444` while its `ctl` carries the owner's
mode. A field some readers may not see goes in another file.

Principle 5 of [CLAUDE.md](../CLAUDE.md) already says which answer is
erXos's: "state is a file to read, control is a file to write, and a
service is a file tree its owner serves."

### What the design rests on

* **`/proc` is served in the reader's own runtime.** `erx_procfs`, an
  `erx_fs` server every runtime starts, renders each record the
  domain's inspect facet answers: one line an attribute, the name, the
  value and the reporter, each through the field escape, a value that
  is not `ok` as `[unknown]`, `[partial]`, `[unsupported]`,
  `[timeout 500]` or `[error]`
  ([design-live.md](design-live.md#the-proc-tree)). No byte a reporter
  chose reaches a terminal as a control, and nothing is fabricated (V2).
  So where a record's file appears is a choice of the reader's
  namespace, and costs the reporter nothing.
* **The inspect facet is the read gate.** Every session template holds
  one by default; its scope is fixed in the system domain when it is
  minted, and the schema's `visible` class of each attribute and path
  decides what a scope reads
  ([design-live.md](design-live.md#the-inspect-service)). The class
  `owner` already means "a facet whose scope covers the path's owner"
  ([design-abi.md](design-abi.md#inspection-schema)).
* **A tree's grant is the command gate.** A service's tree is a facet
  of the interface `svc`, held by the grantees of its manifest rows, or
  for an app by every session whose template holds `start`
  ([design-app-trees.md](design-app-trees.md#the-grant)).
* **The manifest names each service's server.** A `service` row names
  the service and the domain that serves it, and each domain is started
  with the rows of the services it serves (`erx_serves:declared/0`,
  [design-system.md](design-system.md#facets-a-configured-domain-serves)).
* **The namespace already joins two servers by fixed names.** At `/dev`
  and `/etc` of a program, the session's export answers its own fixed
  names and a grant answers every other: one entry on the export at
  each of its names, so the longest mount point decides, and a listing
  gives both
  ([design-files.md](design-files.md#narrowing-for-a-program), "Where
  the export and a grant meet"; `erx_prog_handler_core:joined/3`).

### What the code does today

* `abi/inspection.txt` declares the top-level paths `apps` and
  `apps *name` (the start table and its rows), `time`, `cpufreq` and `cpufreq *name`, `bt` with
  `connections` and `bonds` below it, and `wifi` with `scan` and
  `networks` (lines 534-554). `bt` and `wifi` carry `served_by`, the
  name of the configured domain whose runtime reports them.
* `erx_inspector:scoped_machine_path/1` lists by hand the machine paths
  a scoped facet reads: the machine, the CPUs, `[time]`, `[cpufreq]`
  and its clocks, `[wifi]` and its scan
  (`erlang/apps/erx/src/erx_inspector.erl`, lines 392-403).
* `erx_domain_core:inspect_scope/3` answers `all` or `{principal, P}`.
  The start table's tree in the scope of a session that holds `start`,
  which [design-live.md](design-live.md#the-inspect-service) describes,
  is not built ([todo-inspection.md](todo-inspection.md)).
* `erx_inspect_agent:reports/2` lets an agent answer a served path when
  `erx_schema:served_by/1` gives its own domain's name (line 156).
* `erx_facets:table/1` turns the `/svc` entry into one entry for each
  facet of interface `svc` the registry holds, at `/svc/NAME`, on the
  facet's grant (`otp/erts/preloaded/src/erx_facets.erl`, lines
  351-372).
* The Bluetooth tree serves `pair`, `bonds` and `ctl`
  (`erx_bt_fs_tree.erl`, line 56), and `erx_bt_records` collects the
  same bonds as records.
* The readers of the records call the inspector, not a file:
  `ifconfig` reads `[wifi]` and `[wifi, scan]` (`erx_cmd_ifconfig.erl`,
  lines 197 and 282), `ntpctl` `[apps, ntpd]` and `[time]`
  (`erx_cmd_ntpctl.erl`, lines 205-206), `service` `[apps]`
  (`erx_cmd_service.erl`, lines 103-119), and the web client its
  session's facet. The test harness reads files:
  `/proc/apps/NAME/status`, `/proc/time/status` and `/proc/cpufreq`
  (`tools/lib/erx/apps.rb`, `kiosk.rb`, `soak.rb`, `net_device.rb`,
  `session_domain.rb`).

## Requirements

* **SN-R1.** A user finds a service's state and its commands in one
  directory, `/svc/NAME`, whoever serves the service, and can tell from
  a name alone whether a thing is at `/svc`, `/dev` or `/proc`.
* **SN-R2.** A session reads a service's state without holding the
  right to command it, and holding the right to command a service
  gives no more of any other service or of the machine.
* **SN-R3.** A typed record keeps one source. `ifconfig`, `ntpctl`,
  `service`, the web client, the host tool and the test harness read
  the same record, under the same gate, wherever its file is shown.
* **SN-R4.** Every state file the system reports is escaped in the
  reader's runtime and shows unknown, partial, unsupported, timed-out
  and failed values as such. Moving a file weakens neither.
* **SN-R5.** A reader can tell the system's report from an app's own
  words.
* **SN-R6.** No reader sees more than it sees today, and no session
  holds a grant or a connection it does not hold today.
* **SN-R7.** Reading a service's state costs no more round trips than
  reading it at `/proc` does.

Outside this design: a drive's `status` and `ctl`, which stay under
`/media/diskN` ([design-app-trees.md](design-app-trees.md#requirements));
the device records at `/proc/devices`
([Open decisions](#open-decisions), 2); the grammar of any service's
commands; and which attributes a service reports, which is that
service's design.

## The construction

**The inspector's tree has one branch for services, `svc`, and the
file view shows that branch at `/svc` and the rest at `/proc`.** An
inspection path `[svc, NAME | Rest]` is the state of the service NAME:
reported by NAME's server, owned by NAME, and shown as files in NAME's
directory, where the files of NAME's tree are placed beside it.

```text
 the inspector's tree                        the files
 --------------------                        ---------
 []  cpus  domains  processes  budgets       /proc/...        the machine; no commands
 groups  devices  kernel  time  ...

 svc
   start                rows/NAME            /svc/start/status, rows/NAME/status
   cpufreq              clocks/CLOCK         /svc/cpufreq/status, clocks/CLOCK/status
   wifi                 scan/B  networks/S   /svc/wifi/status, scan/..., networks/...
   bluetooth            bonds/ID             /svc/bluetooth/status, bonds/ID/status,
                        connections/C          connections/C/status

 the trees services serve (interface svc)
   start, cpufreq, wifi: ctl                 /svc/NAME/ctl
   bluetooth: ctl, pair                      /svc/bluetooth/ctl, /svc/bluetooth/pair
   machine: ctl                              /svc/machine/ctl
   an app: status, ctl, its own files        /svc/APP/...
```

Each requirement follows from that one placement:

1. **One directory (SN-R1).** A record's place is its path: under `svc`
   it is in a service's directory, anywhere else under `/proc`. No
   design chooses where a service's state is shown, and a new service
   adds no name to `/proc`.
2. **Reading without commanding (SN-R2).** The state is read through
   the session's inspect facet, which every session holds; the commands
   are written through the service's grant, which its manifest rows
   give. `/svc/wifi/status` is there in every session and
   `/svc/wifi/ctl` only in root's, as a Plan 9 `status` is `0444`
   beside an owner's `ctl`.
3. **One source (SN-R3).** The record is still declared once in
   `abi/inspection.txt` and collected once. Commands read it through
   `erx_inspector`, as they do today, so they follow the path's new
   name and nothing else.
4. **Escaping and honest values (SN-R4).** The file is `/proc`'s file,
   written by the same renderer in the reader's runtime.
5. **Who says it (SN-R5).** Every line of a record carries its
   reporter. An app has no record: its `status` is a file of its own
   tree, under a name no system service has
   ([Whose words a file holds](#whose-words-a-file-holds)).
6. **Nothing widens (SN-R6).** A service owns its paths, and the
   existing class `owner` reads "whoever holds the service's tree".
   Each attribute keeps the readers it has.
7. **Cost (SN-R7).** The queries are those a `/proc` read makes
   ([Costs](#costs)).

### What is a service

A service is something `service NAME` names: a `service` row of the
interface `svc` in the system manifest (`start`, `machine`, `cpufreq`,
`wifi`, `bluetooth`), or an app. The schema's `svc` branch describes a
service when the system reports state about it, and names a service
only by the name of its manifest row; a source check refuses a name no
manifest in the tree declares as a service of interface `svc`.

What takes no command by file is not a service and stays at `/proc`:
the wall clock (`/proc/time`), the sensors, the installed packages, and
every object the kernel runs. `/proc` is read-only, so a command
always goes to a service: `reboot` writes `/svc/machine/ctl`, and the
machine it ends is described at `/proc/status`. `machine` reports
nothing of its own, so the schema does not describe it and its
directory holds its `ctl` alone.

### Who reports a service's state

A service's records are reported by its server, the domain its
manifest row names:

* where that is the system domain (`start`, `cpufreq`), the inspector
  calls the service's collector in its own runtime, and the attributes
  are marked `service`, or `kernel` where the kernel reports them;
* where it is a configured domain (`wifi`, `bluetooth`), the query
  worker asks the inspection agent of that domain's living incarnation,
  takes the answer by the checks of "What the inspector believes"
  ([design-live.md](design-live.md#the-runtime-agent)), and marks every
  attribute `runtime`.

The collector of the service NAME is the module `erx_NAME_records` of
its server's runtime. The route is derived, never declared: the domain
service's inspect view carries, for each service of interface `svc`,
its server, and a domain's agent answers a path `[svc, NAME | _]` only
when its own declaration (`erx_serves:declared/0`) says it serves NAME.
So no domain reports another service's state, and the schema names no
domain. A path under `svc` exists only on a machine whose manifest
declares the service; elsewhere it names nothing, `ls /svc` leaves it
out and a read answers `enoent`.

The rules for a path that a configured domain's runtime reports hold
as [design-live.md](design-live.md#the-proc-tree) states them: with no living
incarnation each attribute reads `{error, unavailable}`; with one that
has no agent, `unknown`; with an agent that misses its wait,
`{timeout, 500}`; and no answer of an earlier incarnation completes a
question asked after a restart.

### Who reads it

A path under `[svc, NAME]` is owned by the service NAME. A scope
**covers** a service when it is `all`, or when its grantee's session
template holds a facet row of NAME, read-only or read-write. The
domain service computes the services a template holds when it mints
the inspect facet, from the manifest's facet rows, beside the
principal: a scoped facet is `{principal, P, Services}`.

The schema's classes then mean, for a service's attribute or path,
what they mean for a domain's:

| Class | Read by |
| --- | --- |
| `any` | every inspect facet |
| `owner` | a facet whose scope covers the service: whoever holds its tree, and scope `all` |
| `all` | a facet of scope `all` |

A service's path that carries no `visible` mark is reached by every
facet, and the generator requires such a path, where its kind has
attributes, to hold at least one of class `any`, so no reader is shown
a record all of whose attributes are withheld. A path
marked `visible owner` or `visible all` answers `{error, scope}` to
every other caller, as a path that names nothing does.

This one rule replaces two lists. The start table needs no tree of its
own in a scope: its paths are `visible owner`, and a session that holds
`start` covers the service `start`. And no service's path is named in
`erx_inspector:scoped_machine_path/1`, which keeps the machine's own
rows alone.

### The directory `/svc/NAME`

Every domain's namespace has one entry at `/svc`. At each resolution
`erx_facets:table/1` turns it into plain entries, as it does today:

1. **The view.** One entry at `/svc`, on the grant of the domain's own
   `erx_procfs` rooted at the `svc` branch, read-only. Its directories
   list what the inspector's `literals` query answers for the caller,
   so a listing holds exactly the services, and under each exactly the
   records, that the caller's scope reaches on this machine.
2. **A described service's files.** For each facet of interface `svc`
   the registry holds under a name the schema describes, one entry at
   `/svc/NAME/FILE` for each file the schema declares for NAME, on the
   facet's grant and rooted at FILE, with the grant's rights and the
   `links none` mark. The schema declares the files a described
   service's tree serves beside its records (`files ctl`, `files ctl
   pair`); the generator gives `erx_facets` the list.
3. **Any other tree.** For each other facet of interface `svc`, an
   app's or `machine`'s, one entry at `/svc/NAME` on the facet's grant,
   the whole tree, as today.

The longest mount point decides, and a listing is its provider's
entries and then each mount point below the directory
([design-files.md](design-files.md#resolving-a-path)). So `ls
/svc/wifi` shows `scan` and `status` from the view, `networks` where
the scope reaches it, and `ctl` where the session holds the tree; and
`ls /svc` shows the services whose state the session reads, the trees
it holds and nothing else. A tree that ends takes its entries with it,
so `ctl` leaves the directory while `status` stays and says the
service is unavailable. This is the join of an export and a grant at
`/dev`, with the roles named by the schema: a tree's files are fixed
names, and the view is the directory.

The system domain holds no `svc` grant. It places its own trees with
`erx_ns:mount_own/2`, which places a described service's tree file by
file as a facet's is placed, so its shell reaches `/svc/start/ctl` and
`/svc/start/status` by the paths a session uses.

`/proc` is the same server's tree less the `svc` branch: `ls /proc`
lists no `svc`, and `/proc/svc` answers `enoent`. A record therefore
has one file, and the name `svc` appears once in the namespace.

### Whose words a file holds

| File | Who writes its bytes | Who vouches |
| --- | --- | --- |
| `/svc/NAME/status` and the directories of a service the schema describes | the reader's own runtime, from the record the inspector answered | the inspector: each value has a type and a bound, a status and a reporter, `service` for the system domain's services, `runtime` for a configured domain's |
| `/svc/NAME/ctl`, `pair` and the other files of a system service's tree | the service's server | the server alone; nothing in the tree is state, so a reader has nothing to believe |
| `/svc/APP/status`, `ctl` and an app's other files | the app | the app alone: its own words ([design-app-trees.md](design-app-trees.md#a-status-line)) |
| `/proc/...` | the reader's own runtime | the inspector, as above |

The two kinds of `status` cannot be confused by name. A name the
schema describes is a manifest service's, and no app is admitted
under a manifest service's name, nor may a session provide a tree
under one (AT9 of
[design-app-trees.md](design-app-trees.md#invariants)). So for a given
NAME, `status` is always the system's record or always the app's file.
`service -l` prints each name's kind. A record's line has three
fields, the third its reporter; an app's line has two. `service NAME
status` and `ntpctl` show an app's words only as lines
`erx_svc_status:parse/1` accepts, which holds no line of three fields,
so an app cannot dress a line as the system's in what those commands
print. `cat` of an app's file passes its bytes, as it passes any
file's ([design-app-trees.md](design-app-trees.md#decisions), 2).

A system service's tree serves no readable state. The Bluetooth
tree's `bonds` file is gone: the bonds are the records under
`/svc/bluetooth/bonds`, of class `owner`, read by the sessions that
hold the tree and by scope `all`: the readers of the tree's `bonds`
file and of the records at `/proc/bt/bonds`, taken together. So `cat` in an administrator's
session shows no byte of state that a radio-facing domain rendered.

## Where each thing lives

| Thing | Read | Command | Moves from |
| --- | --- | --- | --- |
| the start table | `/svc/start/status` (`[svc, start]`) | `/svc/start/ctl` | `/proc/apps` (`apps` in `abi/inspection.txt`) |
| a start row | `/svc/start/rows/NAME/status` | `service NAME ...`, through `/svc/start/ctl` | `/proc/apps/NAME` |
| a CPU clock | `/svc/cpufreq/clocks/CLOCK/status` | `/svc/cpufreq/ctl` | `/proc/cpufreq/CLOCK` |
| the WiFi chip, radio and join | `/svc/wifi/status` | `/svc/wifi/ctl` | `/proc/wifi` |
| a scanned BSS, a known network | `/svc/wifi/scan/BSSID/status`, `/svc/wifi/networks/SSID/status` | | under `/proc/wifi` |
| the Bluetooth controller | `/svc/bluetooth/status` | `/svc/bluetooth/ctl`, `pair` | `/proc/bt` |
| a Bluetooth connection | `/svc/bluetooth/connections/N/status` | | under `/proc/bt`, not collected |
| a bond | `/svc/bluetooth/bonds/ID/status` | `forget ID` to `ctl` | the file `/svc/bluetooth/bonds` and `/proc/bt/bonds/ID` |
| the machine's end | | `/svc/machine/ctl` | does not move |
| an app's own state | `/svc/APP/status`, the app's words | `/svc/APP/ctl` | does not move |
| a configured domain or a session | `/proc/domains/ID/status` | | does not move: the system's record of what runs |
| the machine, CPUs, budgets, groups, processes, the kernel log | `/proc/...` | | does not move |
| the wall clock, the sensors, the packages | `/proc/time`, `/proc/sensors`, `/proc/packages` | `date` and `ntpctl` through the `clock` facet | does not move: no tree, so not services |
| a device | `/dev/NAME/status`; the inspector's record at `/proc/devices/NAME` | `/dev/NAME/ctl` | does not move ([Open decisions](#open-decisions), 2) |
| a drive | `/media/diskN` | | does not move; outside this design |

The system's record of a service and the service's own state stay
apart, as in every surveyed system: `/svc/start/rows/ntpd/status` is
the start service's record of the row `ntpd`, and `/svc/ntpd/status`
is what ntpd says. `service ntpd status` prints the first and then the
second.

## What disappears

| With a service's state at `/proc`, a maintainer knows | With it in the service's directory |
| --- | --- |
| three homes, where a system service's state is in the first and its commands in the second, and an app's are both in the second | the same three homes; a record's place follows from its path |
| a top-level `/proc` name for each service with state (`svc`, `bt`, `wifi`, `cpufreq`), and its other name under `/svc` (`start`, `bluetooth`) | one name a service, the manifest row's |
| `/proc/svc` beside `/svc` | one `svc` |
| the mark `served_by DOMAIN`, `erx_schema:served_by/1`, the generator's three refusals for it and the source check of its names | a service's records are reported by its server, from the manifest's `service` row |
| the start table's own tree in an inspect scope | the class `owner`, for every service |
| the rows of `scoped_machine_path/1` for each service a session reads | none: a service's paths are reached by their marks |
| two lists of bonds, a file and a record, with two formats and two sets of readers | one record |
| "there is no `status` file: its state is at `/proc`", in each service's design | every service's state is in its directory |
| `service NAME status` printing a tree's own words for a system service where it has any | it prints the service's record |
| | the schema's `svc` branch, its `files` mark, and a described service's tree placed file by file |

Files deleted: the Bluetooth tree's `bonds`. Paths deleted from
`/proc`: `svc`, `bt`, `wifi`, `cpufreq`. Added: one mark of the
schema, and the placement of a described service's tree file by file
in `erx_facets:table/1`.

## Data model

### The schema's `svc` branch

`abi/inspection.txt` declares a service's records as paths under `svc`:

```text
  path listing svc
  path start_table svc start
    files ctl
    visible owner
  path listing svc start rows
  path app svc start rows *name
  path listing svc cpufreq
    files ctl
  path listing svc cpufreq clocks
  path cpu_clock svc cpufreq clocks *name
  path bt svc bluetooth
    files ctl pair
    visible owner
  path listing svc bluetooth connections
    visible all
  path bt_connection svc bluetooth connections *bt_connection_id
  path listing svc bluetooth bonds
  path bt_bond svc bluetooth bonds *bt_bond_id
  path wifi svc wifi
    files ctl
  path listing svc wifi scan
  path wifi_bss svc wifi scan *hw_address
  path listing svc wifi networks
    visible all
  path wifi_network svc wifi networks *wifi_ssid
```

The kinds and their attributes are as they are, with these changes: the
attributes of `start_table` and `app` take the class `owner`, which
names their readers where `all` and a scope's tree did; the attributes
of `bt_bond` take `owner`, and the kind gains the bond's address type,
which the `bonds` file carried; and every attribute of `bt` and
`bt_connection` keeps `all`. No other attribute's class changes, so a
session reads of `wifi` and `cpufreq` what it reads today.

One mark is added, `files NAME...`, on a path `[svc, NAME]` alone: the
files NAME's tree serves beside its records. The mark `served_by` is
removed. The generator, which
[design-abi.md](design-abi.md#inspection-schema) specifies, checks, each
with a sample that breaks only it:

* `[svc]` is a `listing` whose children are literal segments, the
  described services;
* a path below `[svc, NAME]` continues with a literal segment, so every
  name directly inside a service's directory is fixed by the schema;
* `files` appears only on `[svc, NAME]`, and none of its names is
  `status`, a literal child of the path, or repeated;
* a kind with an attribute `runtime` reports is declared only below a
  domain id, a process id, a device or a service's path, which is AT1's
  check ([design-app-trees.md](design-app-trees.md#invariants)) with
  "a service's path" where it said "a top-level path a configured
  domain serves";
* a service's path with no `visible` mark, whose kind has attributes,
  holds one of class `any`.

It generates `erx_schema:service/1`, a path's service or `none`, and
for `erx_facets` the table of described services and their files. A
source check refuses a described service that no manifest under
`config/manifest/` declares with `interface svc`.

A status line is `/proc`'s: name, value and reporter, separated by
tabs, each through `erx_text:escape_field/1`.

### The scope

`erx_domain_core:inspect_scope/4` takes the grantee's principal, the
manifest's system-shell principals, its development flag and the
services of interface `svc` that the manifest's facet rows grant the
grantee's template, and answers `all` or `{principal, P, Services}`.
`erx_inspector` gives a path `[svc, NAME | _]` the owner `{service,
NAME}` and covers it when the scope is `all` or `Services` holds NAME.
An app's tree, which the domain service grants by policy and no facet
row names, is in no scope: an app has no record to cover.

### Paths as text

A record's path is written the same everywhere:
`erx:i([svc, wifi])`, `erx inspect /svc/wifi` on the host, and
`cat /svc/wifi/status`. The web client's route for a service's record
is `/svc/SEG/...`, beside `/proc/SEG/...` for the rest
([design-web.md](design-web.md#urls)).

## Algorithms and behavior

### Reading state

`cat /svc/wifi/status` resolves on the view's entry. The view walks
`wifi` with one `literals` query of `[svc]`, takes `status` as the
record's file without a query, and at the open asks `inspect` of
`[svc, wifi]`, once; reads see that snapshot until the file is closed.
In the system domain the query worker finds the service's server in
the inspect view: for `wifi` it asks that domain's agent and waits
`inspect_agent_wait`, and for `start` it calls `erx_start_records` in
its own runtime. The scope's classes are applied before the record
leaves the system domain.

Commands do not read the file. `ifconfig` calls
`erx_inspector:inspect([svc, wifi])`, `ntpctl` and `service`
`[svc, start, rows, NAME]`, each one query, and print in FreeBSD's
form or through `erx_render`. A command never parses a record's file,
and `erx_svc_status:parse/1` is for an app's words alone.

### Commanding

Unchanged: a write to `/svc/NAME/ctl` is one command, answered by its
errno, through `erx_svc_client:command/3` for a system command
([design-app-trees.md](design-app-trees.md#reading-with-a-deadline)).
What the command did is read in the same directory. A service whose
write is answered when its effect is recorded shows that effect to a
read begun after the answer, since the collector asks the process that
answered the write; what the platform or the peer then does is state
that changes later, as each service's design says.

### `service`

`service NAME status` for a service the schema describes writes `NAME
is part of the system`, the serving domain's state where the session's
scope reaches that domain's record, and then the service's record, the
lines `/svc/NAME/status` holds, from one `inspect` of `[svc, NAME]`;
it prints nothing of the record where the scope reaches none of it.
For an app's row it writes the row's state from
`[svc, start, rows, NAME]` and then the app's words, as it does today.
`service -l` lists every name `/svc` holds for the session; a
described service is `system` where the schema says `service` or
`kernel` reports its state and `domain` where `runtime` does.

`service NAME CMD` for a described service whose tree the session does
not hold answers `service: NAME: CMD: permission denied`, with status
1, and writes nothing: the session reads the service, so it is not
true that it has no service of that name. `erx_svc_client` answers
`not_serving` for it, from the reader's own registry, as it does for
any tree the session does not hold.

### Listing

`ls /svc` makes one `literals` query, for the view's directory, and
adds the mount points below `/svc` from the domain's own table. `ls
/svc/NAME` for a described service makes one `literals` query and adds
the tree's files from the table; for any other tree it is one
directory read of the tree, as today. A failed `literals` query shows
every declared child, whose `status` says why, as under `/proc`.

## Costs

| Operation | Copies | Round trips across domains | Least possible |
| --- | --- | --- | --- |
| a command reads a record of a service the system domain serves (`service`, `ntpctl`) | the record, encoded once | 1: the session and the system domain | 1 |
| a command reads a record of a service a configured domain serves (`ifconfig`) | the record, encoded twice | 2: the session and the system domain, the system domain and the server | 1, with a grant and a connection from every reader to the server and the read gate in the server; the second trip buys one gate and a checked record |
| `cat /svc/NAME/status` | as above, and the rendered text | the above, and 1 `literals` query for the walk | the same as at `/proc` today |
| a write to `ctl` | the line | 1: the session and the server | 1 |
| resolving a path under `/svc` | none | 0 | 0 |
| `ls /svc` | the names | 1 `literals` query | 0, from the registry alone, which cannot know what the scope reads |

No record is collected twice for one read, and no session gains a
connection: the state travels on the connection to the system domain
that the inspect facet already uses.

## Concurrency and failure

The records and the tree are independent, and nothing orders them but
the service's own processes.

| Event | State files | `ctl` and tree files |
| --- | --- | --- |
| the server restarts | each attribute `[error]`, from `{error, unavailable}`, until the next incarnation's agent is ready; then `[unknown]` for what it has not learned | absent (`enoent`) until the next incarnation's grant is installed; an open descriptor answers `eio` |
| the server hangs | each attribute `[timeout 500]`; the read returns | a write waits to its caller's deadline and is reported as of unknown outcome |
| the session's inspect facet ends | `enoent` for every state file; open snapshots stay as read | unchanged |
| the session's grant of the tree ends | unchanged | absent |
| the system domain's service has not started | `{error, failed}` or `unknown`, as its collector answers | absent |
| a record is longer than 64 KiB, or a listing than a page | cut, with `[partial]` or `.partial` | |

A reader never waits on a service to read its state for longer than
the inspector's own bound, `inspect_query_max`, where a file the
service served would wait until `Ctrl-C`.

## Refusals

| Request | Answer |
| --- | --- |
| a state file of a service the scope does not reach, or the machine does not configure | `enoent` |
| `/svc/NAME/ctl` in a session that holds no tree of NAME | `enoent` |
| a write, create or remove on a state file or in a described service's directory | `erofs`, from the view's read-only entry |
| `/proc/svc`, `/proc/wifi`, `/proc/bt`, `/proc/cpufreq` | `enoent` |
| `service NAME CMD` where the session reads NAME and holds no tree of it | `service: NAME: CMD: permission denied`, status 1 |
| an agent's answer for a service its domain does not serve | dropped whole and counted; each attribute reads `{error, invalid}` |
| a schema with `files status`, a variable segment directly below a service, `files` below a service's own path, a `runtime` kind outside the paths that admit one, or a service's unmarked path whose kind has attributes and none of class `any` | the generator fails the build |
| a described service no manifest declares | the source check fails `make check` |
| a described service's tree that serves a file its `files` mark does not name | the file is unreachable, and the tree's own test fails |

## Security

* **The read gate is the inspect facet, alone.** A session reads a
  service's state through the scope minted for it in the system
  domain; holding a tree adds the class `owner` of that one service,
  by the manifest's own rows, and nothing of another service, of
  `/proc` or of any domain. No reader holds a grant at a
  radio-facing domain in order to read.
* **The command gate is the tree's grant, alone.** Nothing here gives
  a session a `ctl` it does not hold today. Seeing `/svc/NAME` shows
  that the session reads the service, not that it may command it.
* **No attribute widens.** Every class is the one the attribute has,
  except where a class names the same readers another way
  ([The schema's `svc` branch](#the-schemas-svc-branch)).
* **What a reader learns of the configuration.** A session sees in
  `ls /svc` the services whose state its scope reaches. A service
  whose every path is `visible owner` or `visible all`, as
  `bluetooth` is, shows nothing to a session outside those readers,
  so such a session cannot tell whether the machine has it.
* **Text.** State files are inspector output, escaped field by field
  in the reader's runtime after the record passed
  `erx_schema:validate_record/1` in the system domain. A taken-over
  WiFi or Bluetooth domain can report false values, each marked
  `runtime`, and cannot put a control character on a reader's
  terminal or a line under another attribute's name.
* **An app's words** are in the app's tree alone, under a name no
  system service has, and are never relayed through the system
  domain: the trusted base still reads no byte of an app's tree.
* **A server's reach.** A domain reports only the services its own
  declaration names, and the worker asks only the server the manifest
  names, so a domain cannot answer for another service.
* **Links and code.** A tree's files carry the `links none` mark and
  no `rx` as before; the view serves no link.

## Verification and testing

Each test is paired with the fault that proves the code ran. All but
the last two are host tests.

| What | Test | Seeded fault |
| --- | --- | --- |
| the schema's rules | the generator accepts the branch above and refuses each sample of [Data model](#the-schemas-svc-branch) | each sample breaks one rule; with that rule's check removed the sample is accepted and the test fails |
| a service's owner | a scoped facet whose template holds `start` reads `[svc, start]` and its rows; one that does not gets `{error, scope}`; neither reads an `all` attribute | `covered` ignoring the scope's services, under which the first read fails; an owner of `machine` for a service's path, under which a session reads the start table |
| the lists are gone | a scoped facet reads `[svc, cpufreq, clocks, arm]` and the `any` attributes of `[svc, wifi]` with no row for them in `scoped_machine_path/1` | a service's path treated as a machine path, under which both answer `{error, scope}` |
| the route | the worker asks the agent of the domain the view names as `wifi`'s server, and no other; with no living incarnation each attribute is `{error, unavailable}` | a route by a fixed domain name, under which a view that names another server is asked wrongly |
| the agent's bound | an agent answers `[svc, NAME]` only for a NAME its declaration serves | the bound removed, under which the agent answers and the worker's own check must drop it, tested apart |
| one file a record | the view rooted at `[]` lists no `svc` and answers `enoent` for it; rooted at `svc` it lists the services `literals` names and renders a record as `/proc` does | the exclusion removed, under which `/proc/svc` is listed |
| the directory | `erx_facets:table/1` with a `wifi` facet gives the view's entry and one at `/svc/wifi/ctl`, marked `nofollow`; without the facet, the view's entry alone; an app's facet, one entry at `/svc/APP`; the system domain's own mounts likewise | the tree mounted whole at `/svc/wifi`, under which `status` resolves to the tree and the test fails |
| declared files | each described service's tree lists exactly the files its `files` mark names | a file added to the tree's table and not to the mark |
| escaping | a record whose text holds an escape character, a tab and a newline reads at `/svc/NAME/status` as the field escape writes it | the escape left out of the renderer |
| honest values | at a service's path, one case for each status: `unknown`, `partial`, `unsupported`, `timeout` and `error` each print as such | a default filled in for a missing attribute |
| cost | a counting inspector: `cat /svc/NAME/status` makes one `literals` and one `inspect` query and the worker asks one agent once; a command's read makes one query | a second query in the view's open, which the count refuses |
| the bonds | a scoped holder of the Bluetooth tree reads `[svc, bluetooth, bonds]`; a session without it gets `{error, scope}`; the tree lists `ctl` and `pair` | `visible all` on the bonds, under which the holder's read fails |
| `service` | `service cpufreq status` prints the record's lines; `service wifi scan` without the tree answers `permission denied` and writes nothing | the record read from the file through `erx_svc_status:parse/1`, under which every line is `[invalid]` |
| end to end, on QEMU | in root's session, `limit arm 600` written to `/svc/cpufreq/ctl` shows as `cap` in `/svc/cpufreq/clocks/arm/status`; `ls /svc/start` shows `ctl`, `rows` and `status`; `/proc/svc` is `enoent` | covered by the host seeds |
| a second session, on QEMU | a session without the trees reads `/svc/cpufreq/clocks/arm/status`, finds no `/svc/cpufreq/ctl`, and finds no `/svc/start` | the start table's paths left unmarked, under which the session lists it |

The fuzz targets are the existing ones: `/proc` names, which the view
at `/svc` reads with the same code, and the inspect query decoder.

## Order of work

No step waits on a later one, and a path moves in the same step as
every reader and writer of it, the harness, the guide and README
among them. Nothing here blocks release 0.2, and WiFi keeps
`/proc/wifi` until its step. [todo-apps.md](todo-apps.md) tracks the
steps.

1. **The schema.** The `svc` branch, the `files` mark and the
   generator's rules, with `erx_schema:service/1`. The branch is
   empty, so nothing moves.
2. **The scope.** `inspect_scope/4` with the services a template
   holds, and the owner `{service, NAME}` in `erx_inspector`.
3. **The route.** The inspect view carries each service's server; the
   worker and the agent route a service's path by it. `served_by`
   stays for the paths that have not moved.
4. **The directory.** `erx_procfs`'s two roots, the `/svc` entry's
   expansion and `mount_own/2`'s placement.
5. **The start table.** `apps` becomes `svc start` and `svc start
   rows`, `files ctl`, the collector `erx_start_records`, and every
   reader: `service`, `ntpctl`, the find-and-act palette, the harness.
6. **The CPU clocks.** `cpufreq` becomes `svc cpufreq clocks`.
7. **Bluetooth.** `bt` becomes `svc bluetooth`; the tree's `bonds`
   file goes and its readers list the records.
8. **WiFi.** `wifi` becomes `svc wifi`. With the last path moved,
   `served_by`, its checks and the service rows of
   `scoped_machine_path/1` are deleted.
9. **`service`.** `status` prints a described service's record, and
   `-l` its kind.

## Alternatives considered

* **Leave the paths and let `service NAME status` print the record.**
  It keeps every property of `/proc` and costs nothing in the
  namespace. It also keeps the fault the survey found in no other
  system: the state a `ctl` changes is in another tree under another
  name, and each service still adds a name to `/proc`. Printing the
  record in `service` is part of this design; it does not replace
  placing the file.
* **The service serves `status` itself, as a file of its tree.** One
  server a directory, and nothing new in the namespace. But a session
  that does not hold the tree reads nothing, so `ifconfig wlan0` in an
  ordinary session needs either a read-only grant of the WiFi tree,
  and with it a connection from every session to the WiFi domain, or
  the inspection path kept beside the file, two views with two gates.
  The classes `any` and `all` of one record become two files or a
  facet for each class of reader. A hung server hangs the read, where
  the inspector answers `[timeout 500]`. And `cat` passes the bytes a
  radio-facing domain chose to an administrator's terminal. Rendering
  the file from the same record in the server answers only the
  question of one source.
* **An app's status through the inspector too**, as one generic kind
  of name and text pairs, so that every `status` is a record. The
  system domain would relay an app's text, which it reads none of
  today; the inspector would route a path to a session by its row; and
  an app whose tree has a `ctl` or files of its own keeps its grant
  and its connection anyway. It removes one parser and adds a route
  and a kind, for a file that is already beside its `ctl`.
* **A union directory**, Plan 9's answer: the view and the tree bound
  at one point and searched in order. The resolver would probe two
  servers for a name, a listing would merge two answers, and a tree
  could shadow a state file by serving its name.
  [design-files.md](design-files.md#requirements) keeps unions out;
  fixed names placed as entries need none.
* **The tree mounted whole, with the records' names placed over it.**
  The same join the other way round. The names of the records a caller
  reaches depend on its scope, which the reader's runtime does not
  hold, so a listing would show `networks` to a session that then
  reads `enoent`, or the runtime would keep a copy of its own scope. A
  tree's files depend on nothing but holding the tree.
* **A local server at `/svc` that relays `ctl` to the tree.** It makes
  the directory one server's, and breaks on a file that is held open,
  as the pairing window is: every read, write and flush would be
  relayed.
* **Keep `served_by` and add the place as a second mark.** Two marks
  that must agree: the domain that reports a service's state is the
  service's server by the meaning of the path, and the manifest
  already names it.
* **`/svc/NAME` only for commands, all state at `/proc`, with the
  names aligned** (`/proc/start`, `/proc/bluetooth`). It is today's
  rule made uniform, and it would move an app's `status` to `/proc`,
  which needs the routing and the kinds
  [design-app-trees.md](design-app-trees.md#alternatives-considered)
  turned down.
* **Clocks directly under the service**, `/svc/cpufreq/arm/status`.
  Shorter, but a clock's name is a manifest's, and one named `ctl`
  would lie under the tree's file; a literal directory keeps every
  name in a service's directory fixed by the schema.
* **The wall clock as a service**, `/svc/clock`. It takes no command
  by file, its state is the kernel's time page first, and no user
  types `service clock`. It moves when it gains a tree.

## Decisions

1. **A service's state is shown in its directory.** Records under
   `svc` appear at `/svc/NAME`, and `/proc` shows the rest.
2. **Records, not files, for a system service's state.** The schema,
   the inspector and the reader's renderer stay the one way the system
   reports state; an app's words stay in its tree.
3. **The view is the directory, and a tree's files are placed in
   it**, by names the schema declares.
4. **A service owns its paths**, and `owner` reads "holds the tree".
5. **The server reports.** `served_by` goes.
6. **The start table is the start service's state**, at `/svc/start`,
   so the name `svc` appears once.
7. **The bonds are one record.**
8. **`/proc/time` and `/svc/machine` stay.**

## Open decisions

1. **What the holder of a service's tree reads of it in a release
   build.** The design keeps every attribute's readers, so a
   release build's administrator, whose session has no scope `all`,
   opens pairing windows and reads the bonds but reads an empty
   `/svc/bluetooth/status`, and sets WiFi's networks but cannot list
   them. The class `owner` names exactly that reader. Changing an
   attribute from `all` to `owner` widens what a session reads, so it
   is a choice for each attribute. Recommended: `owner` for what an
   administrator needs to run the service (Bluetooth's bring-up
   state, versions and counters; WiFi's known networks, verdicts,
   `config` and `last_end`), and `all` kept for the hardware
   addresses. It can be decided with the release build and blocks
   nothing.
2. **Devices.** `/dev/NAME/status`, which the device service renders
   as text, and the record at `/proc/devices/NAME` state the same
   facts of a device from the same table
   ([design-system.md](design-system.md#devices)), the third overlap
   of the kind this design removes for services. The same placement
   would show the record at `/dev/NAME/status` and drop
   `/proc/devices`. Recommended: do it as a design of its own after
   the services have moved, since `/dev` is also a program's export
   and a window's tree; it is recorded in
   [todo-drivers.md](todo-drivers.md).

## CLAUDE.md wording

The homes rule of [CLAUDE.md](../CLAUDE.md), under "No new mechanism
without a design that names it", reads with this design:

> A domain reaches another only through a facet of a service
> `abi/services` declares, and a new need goes to one of three homes:
> state the system reports (the kernel, the system services, a
> configured domain, a runtime about its own processes) is an
> inspection path declared in `abi/inspection.txt`, shown at
> `/svc/NAME` where it is the state of the service NAME and at `/proc`
> where it is the machine's; what an app says about itself, bytes
> someone keeps, or a thing someone commands is a file tree its owner
> serves and the reader mounts, with a `status` file to read and a
> `ctl` file for one-shot control (a service's files are at
> `/svc/NAME`, beside its state; device trees stay under `/dev`;
> stored files stay where their meaning fits); a live conversation is
> a declared protocol with its own design.

It replaces the sentence that begins "A domain reaches another only
through a facet" and ends "a declared protocol with its own design."
Principle 5 needs no change: it already says that state is a file to
read, control a file to write, and a service a file tree.

## References

* [research-service-namespace.md](research-service-namespace.md), the
  survey and its sources.
* [CLAUDE.md](../CLAUDE.md), principle 5 and "No new mechanism without
  a design that names it".
* [design.md](design.md#decisions), the three homes.
* [design-live.md](design-live.md#the-proc-tree), the inspector, its
  scopes and its file view; [design-abi.md](design-abi.md#inspection-schema),
  the schema's grammar.
* [design-app-trees.md](design-app-trees.md), the interface `svc`, the
  grants and an app's tree.
* [design-files.md](design-files.md#namespaces), the namespace and its
  join by fixed names.
* [design-apps.md](design-apps.md#interfaces),
  [design-frequency.md](design-frequency.md#the-inspection-record),
  [design-wifi.md](design-wifi.md#control-and-inspection) and
  [design-bluetooth.md](design-bluetooth.md#inspection), the services
  whose state moves.
