# Services: state and commands at `/svc/NAME`

Everything a user reads or writes about a service is in one directory,
`/svc/NAME`: its state in `status` and the directories beside it, its
commands in `ctl`. `/proc` is the system's own account of the machine
and of what runs on it (the kernel, the CPUs, memory, domains,
processes, devices), and takes no commands. A device's files are under
`/dev`.

One question places a file: whose is it? A service's state and
commands are in the service's directory, `/svc/NAME`; a device's files
are at `/dev/NAME`; and the machine's, with the system's record of
everything that runs on it, are at `/proc`. A service is a tree of the
interface `svc`: a manifest service's or an app's
([What is a service](#what-is-a-service)). `service NAME` takes more
names than these, and the others need no directory of their own: a
start row is a record of the start service, at
`/svc/start/rows/NAME`, and its app has a directory only while a
session of it serves a tree; a configured domain is a record of the
machine, at `/proc/domains/ID`
([`service`](#service)).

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
  ([design-app-trees.md](design-app-trees.md#the-grant)). The domain
  service keeps a grant record for each grant it makes, keyed by the
  grantee and the name the facet is installed under, and the record is
  `installed` while the grantee holds the facet
  ([design-system.md](design-system.md#facets-a-configured-domain-serves),
  "One operation per grant").
* **A tree's name says whose it is.** The domain service installs a
  manifest service's facet under the `service` row's name, an atom, and
  an app's under `{svc, Name}`, a pair, and no other code sets either
  (AT2 of [design-app-trees.md](design-app-trees.md#invariants),
  [The name](design-app-trees.md#the-name)).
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
* `erx_domain_core:inspect_scope/4` answers `all` or `{principal, P,
  D}`, and the query worker resolves it at each query to P's domains
  and `{service, NAME}` for each grant record of D in the state
  `installed`; no path under `svc` is declared yet, so the coverage
  reaches nothing until the paths move.
* `erx_inspect_agent:reports/2` lets an agent answer a served path when
  `erx_schema:served_by/1` gives its own domain's name, and a path
  `[svc, NAME | _]` when its declaration serves NAME as `svc`; the
  domain service's inspect view names each `svc` service's server, by
  which the query worker routes such a path, and no such path is
  declared yet.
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
* **SN-R6.** No reader sees more than the grants it holds give it, and
  no session holds a grant or a connection it does not hold today, with
  one exception this design names: a holder of the Bluetooth tree that
  lists the bonds does so through an inspect facet
  ([The bonds](#the-bonds)).
* **SN-R7.** Reading a service's state costs no more inspector queries
  and round trips than reading the same record at `/proc` does, and
  collects the record once.

Outside this design: a drive's `status` and `ctl`, which stay under
`/media/diskN` ([design-app-trees.md](design-app-trees.md#requirements));
the device records at `/proc/devices`
([Decisions](#decisions), 11); the grammar of any service's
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
   tree, which its installed name marks as an app's whatever the name
   spells ([Whose words a file holds](#whose-words-a-file-holds)).
6. **Nothing widens (SN-R6).** A service owns its paths, and the
   existing class `owner` reads "whoever holds the service's tree now",
   from the grants the session was given, not those it could have been
   ([Who reads it](#who-reads-it)). What running a service needs is of
   that class and the hardware addresses stay `all`
   ([The schema's `svc` branch](#the-schemas-svc-branch)); the one
   grant that changes is a bonds reader's `inspect`
   ([The bonds](#the-bonds)).
7. **Cost (SN-R7).** The queries are those a `/proc` read makes, and
   the view reuses what a walk has already learned
   ([Costs](#costs)).

### What is a service

A service is a tree of the interface `svc`: a manifest service, a
`service` row of that interface in the system manifest (`start`,
`machine`, `cpufreq`, `wifi`, `bluetooth`), or an app whose session
serves a tree. Which of the two a tree is follows from the name its
facet is installed under, an atom for a manifest service and
`{svc, Name}` for an app, never from its text: no rule of this design
compares a tree's name with a list.

The schema's `svc` branch describes a manifest service when the system
reports state about it, under the name of its manifest row; a source
check refuses a name no manifest in the tree declares as a service of
interface `svc`. A described service's path exists on a machine only
where the running manifest declares the service, so the view's `/svc`
holds only the running manifest's services, whatever other boards
declare.

So an app may carry the name of a service this machine does not have.
Admission reserves the names of the running manifest alone
([design-packaging.md](design-packaging.md#admission), AT9), and an
app named `bluetooth` is admitted on a board with no Bluetooth. Its
tree is `{svc, <<"bluetooth">>}`, placed whole at `/svc/bluetooth`; the
view has no `bluetooth`, since the manifest declares none; its
`status` is the app's own words; and `service -l` gives it as an app.
Reserving every name the schema describes would instead forbid such a
name on every board for a service only some boards have, and would
still leave the classification to a comparison of text that the
installed name makes unnecessary.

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
**covers** a service when it is `all`, or when its grantee holds the
service's tree now: the domain service's grant record of NAME for that
grantee is `installed`, read-only or read-write. A scoped facet is
`{principal, P, D}`, D its grantee's domain, fixed at the mint, and the
inspector resolves at each query both the principal's domains and the
services D holds, from the domain service's records, as it already
resolves the domains ([design-live.md](design-live.md#the-inspect-service)).
No set of services is computed at the mint or kept in the scope.

Coverage is therefore the session's own authority, not what its
template could have been given:

* **A grant never given covers nothing.** The domain service makes a
  grant record only for a grant the session receives. An app receives
  the rows its admission kept, the board's offer intersected with the
  app's request, less the machine's deny
  ([design-app-model.md](design-app-model.md#what-an-app-holds),
  [design-packaging.md](design-packaging.md#an-apps-session)). So an
  app whose board offers `bluetooth` and which requests only `inspect`,
  or one whose machine denies it `bluetooth`, has no record of
  `bluetooth` and reads none of the service's `owner` paths and
  attributes, while an app that holds the tree reads them, as any
  holder does.
* **A grant that ends takes its reads with it.** A manifest service's
  tree is a facet of its server's incarnation (AT3 of
  [design-app-trees.md](design-app-trees.md#invariants)). Nothing
  uninstalls a facet, and no operation takes a tree from a living
  session: its grant ends when that incarnation ends or the grantee
  does, and either end takes the record out of `installed`
  ([design-system.md](design-system.md#facets-a-configured-domain-serves),
  "One operation per grant"). From the first query after the domain
  service has seen the end, the service's `owner` paths answer
  `{error, scope}` and its `owner` attributes are withheld; a snapshot already open stays as it was
  read, as one does when an inspect facet is revoked. When the
  server's next incarnation installs the grant again, the reads return
  with `ctl`. A facet that exits on its own while both sides live, a
  fault of its server, takes `ctl` with it at once and leaves the
  record `installed` until that incarnation ends, so the reads it
  covered last as long and never past the incarnation that granted
  them.

The schema's classes then mean, for a service's attribute or path,
what they mean for a domain's:

| Class | Read by |
| --- | --- |
| `any` | every inspect facet |
| `owner` | a facet whose scope covers the service: whoever holds its tree, and scope `all` |
| `all` | a facet of scope `all` |

A service's path that carries no `visible` mark is reached by every
facet, and the generator requires such a path, where its kind has
attributes, to hold at least one of class `any` in every build, so no
reader is shown
a record all of whose attributes are withheld. A path
marked `visible owner` or `visible all` answers `{error, scope}` to
every other caller, as a path that names nothing does.

This one rule replaces two lists. The start table needs no tree of its
own in a scope: its paths are `visible owner`, and a session that holds
the `start` tree covers the service `start`. And no service's path is
named in `erx_inspector:scoped_machine_path/1`, which keeps the
machine's own rows alone.

### The directory `/svc/NAME`

Every domain's namespace has one entry at `/svc`. At each resolution
`erx_facets:table/1` turns it into plain entries, as it does today:

1. **The view.** One entry at `/svc`, on the grant of the domain's own
   `erx_procfs` rooted at the `svc` branch, read-only. Its directories
   list what the inspector's `literals` query answers for the caller,
   so a listing holds exactly the services, and under each exactly the
   records, that the caller's scope reaches on this machine.
2. **A described service's files.** For each facet of interface `svc`
   the registry holds under an atom, a manifest service's, that the
   schema describes, one entry at `/svc/NAME/FILE` for each file the
   schema declares for NAME, on the facet's grant and rooted at FILE,
   with the grant's rights and the `links none` mark. The schema
   declares the files a described service's tree serves beside its
   records (`files ctl`, `files ctl pair`), and the generator gives
   that one list to both sides: `erx_facets` places the entries from
   it, and the service's tree lists and walks exactly those names
   (`erx_schema:files/1`), so no second list exists to drift from the
   mark.
3. **Any other tree.** For each other facet of interface `svc`, one
   entry at `/svc/NAME` on the facet's grant, the whole tree, as
   today: an app's, installed under `{svc, Name}` whatever its name
   spells, and a manifest service's that the schema does not describe,
   `machine`'s.

The longest mount point decides, and a listing is its provider's
entries and then each mount point below the directory
([design-files.md](design-files.md#resolving-a-path)). So `ls
/svc/wifi` shows `scan` and `status` from the view, `networks` where
the scope reaches it, and `ctl` where the session holds the tree; and
`ls /svc` shows the services whose state the session reads, the trees
it holds and nothing else. A tree that ends takes its entries with it,
so `ctl` leaves the directory while `status` stays and says the
service is unavailable; what the session read only as the tree's
holder, the service's `owner` paths and attributes, leaves with `ctl`
([Who reads it](#who-reads-it)). This is the join of an export and a grant at
`/dev`, with the roles named by the schema: a tree's files are fixed
names, and the view is the directory.

The system domain holds no `svc` grant. It places its own trees with
`erx_ns:mount_own/2`, from the services its declaration names
(`erx_serves:declared/0`, the manifest's rows), so the same rule holds:
a described service's tree file by file as a facet's is placed, and
its shell reaches `/svc/start/ctl` and `/svc/start/status` by the paths
a session uses.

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

The two kinds of `status` cannot be confused. Which one a directory
holds follows from the tree's installed name, not from what the name
spells: a manifest service's tree, an atom, is placed beside the view's
records, and an app's, `{svc, Name}`, is placed whole and holds its
own `status`. The view names a service only where the running
manifest declares it, and no session provides a tree under the name of
a service of the running manifest (AT9 of
[design-app-trees.md](design-app-trees.md#invariants)). So on a given
machine, NAME's `status` is always the system's record or always the
app's file, and an app named after a service of another board is an
app here ([What is a service](#what-is-a-service)).
`service -l` prints each name's kind. A record's line has three
fields, the third its reporter; an app's line has two. `service NAME
status` and `ntpctl` show an app's words only as lines
`erx_svc_status:parse/1` accepts, which holds no line of three fields,
so an app cannot dress a line as the system's in what those commands
print. `cat` of an app's file passes its bytes, as it passes any
file's ([design-app-trees.md](design-app-trees.md#decisions), 2).

A system service's tree serves no readable state. So `cat` in an
administrator's session shows no byte of state that a radio-facing
domain rendered.

### The bonds

The Bluetooth tree serves no `bonds` file: the bonds are the records
under `/svc/bluetooth/bonds`, of class `owner`, read by the sessions
that hold the tree and by scope `all`, the readers of the tree's
`bonds` file and of the records at `/proc/bt/bonds` taken together.
`erx_bt_pair:bonds/0`, which `btpair` and a pairing app call, lists
them through `erx_inspector`, so a reader of the bonds holds an
inspect facet beside the tree, and in a domain that holds none it
answers `{error, no_facet}`
([design-bluetooth.md](design-bluetooth.md#the-client)).

That is a change of grant for one kind of reader, which this design
makes rather than keep a second list of bonds in the tree. Every
default manifest grants `inspect` to every session template, so root's
and an administrator's sessions, which `btpair` runs in, already hold
it. A template or a package that holds the tree in order to list the
bonds names `inspect` beside it: a start row's template by a facet
row, an app by `needs bluetooth inspect`. An app's `inspect` reaches
its own domains, what the schema shows every facet, and the `owner`
state of the services whose trees it holds, never `all`
([design-packaging.md](design-packaging.md#the-builds-check)). An app
that only opens pairing windows needs no `inspect`, since a window's
`bonded` line names the bond it made.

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
| a device | `/dev/NAME/status`; the inspector's record at `/proc/devices/NAME` | `/dev/NAME/ctl` | does not move ([Decisions](#decisions), 11) |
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
| the start table's own tree in an inspect scope, fixed when the facet is minted | the class `owner`, for every service, read at each query from the grants the session holds |
| the rows of `scoped_machine_path/1` for each service a session reads | none: a service's paths are reached by their marks |
| two lists of bonds, a file and a record, with two formats and two sets of readers | one record |
| "there is no `status` file: its state is at `/proc`", in each service's design | every service's state is in its directory |
| `service NAME status` printing a tree's own words for a system service where it has any | it prints the service's record |
| | the schema's `svc` branch, its `files` mark, which is also the tree's own listing, and a described service's tree placed file by file |

Files deleted: the Bluetooth tree's `bonds`. Paths deleted from
`/proc`: `svc`, `bt`, `wifi`, `cpufreq`. Added: one mark of the
schema, the placement of a described service's tree file by file in
`erx_facets:table/1`, and in `erx_procfs` the reuse of what a walk
learned ([Reading state](#reading-state)), which `/proc` shares.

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
    visible owner
  path wifi_network svc wifi networks *wifi_ssid
```

The kinds and their attributes are as they are, with these changes: the
attributes of `start_table` and `app` take the class `owner`, which
names their readers where `all` and a scope's tree did; the attributes
of `bt_bond` take `owner`, and the kind gains the bond's address type,
which the `bonds` file carried; every attribute of `bt` but its two
hardware addresses, `address` and `identity`, takes `owner`: the
bring-up state, the manufacturer, the versions and the patch, the
counters and the `keeper` that names the incarnation they count
since; the known networks, every attribute of `wifi_network`, under
`svc wifi networks`, which is `visible owner`, and each BSS's
`verdict` take `owner`; and so do `wifi`'s `config`, `last_end`,
`counts` and `keeper`, WiFi's counterpart of Bluetooth's state and
counters, which tell why a join failed, `keeper` because it names the
incarnation of the chip process and the station that the counts count
since, as Bluetooth's does. So the session that commands a service
reads what running it needs, in a release build too, where no session
has scope `all`: an administrator who opens pairing windows reads
`/svc/bluetooth/status`, and one who enrolls networks lists them,
sees each BSS's verdict and reads why a join failed. The hardware
addresses, which follow the machine across networks, stay `all`:
`bt`'s two, `bt_connection`'s `peer` and `identity`, and `wifi`'s
`address` and its source. Every other attribute keeps its class:
`bt_connection`'s, under a listing that stays `visible all`, and
`cpufreq`'s, so a session that holds neither tree reads of `wifi` and
`cpufreq` what it reads today.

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
* a service's path that no `visible` mark of its own or of a prefix
  closes (`visible any` closes nothing), whose kind has attributes,
  holds one of class `any` that every build reports;
* no path has a literal segment `status`, the name of a record's
  file, and no path under `svc` carries `served_by`.

It generates `erx_schema:service/1`, a path's service or `none`, and
`erx_schema:files/1`, a described service's files, the one list of
them: `erx_facets` places an entry for each, and the service's tree
(`erx_starter_fs`, `erx_bt_fs_tree`, `erx_wifi_fs_tree` and the clocks' tree) lists and walks those
names and no other, so a file the tree serves and the mark omits, or
the reverse, cannot be written as a listing that disagrees; a name the
mark adds and the tree's module does not serve answers the tree's own
`enoent`, which that tree's tests reach. A source check refuses a
described service that no manifest under `config/manifest/` declares
with `interface svc`.

A status line is `/proc`'s: name, value and reporter, separated by
tabs, each through `erx_text:escape_field/1`.

### The scope

`erx_domain_core:inspect_scope/4` takes the grantee's principal, the
manifest's system-shell principals, its development flag and the
grantee's domain id, and answers `all` or `{principal, P, D}`.
`erx_inspector` gives a path `[svc, NAME | _]` the owner `{service,
NAME}` and covers it when the scope is `all`, or when the domain
service's view, read at the query, holds D's grant record of NAME in
the state `installed`, of a service row of the interface `svc`: a
grant of another interface covers nothing, whatever its name. The lookup is one more key in the records the
query already reads for the principal's domains, in the system
domain, so it adds no round trip. An app's tree, installed under
`{svc, Name}`, is in no scope: an app has no record to cover.

Every grant has such a record, in the domain service's mint core
(`erx_domain_mints`), whoever serves it, so coverage has one source.
The record and its lifecycle are the same for every grant: kept from
its row, `installed` on the pair of its server's and its grantee's
incarnations, and idle once either ends. Only the delivery differs. A
grant of a configured domain's service is delivered by the core's own
operation. A grant of a service the system domain serves, `start` or
`machine`, is delivered by the facets answer to the grantee's agent
report, which mints and installs it, and the core then records it
`installed` for that incarnation of the grantee; the core starts no
operation for it. The system domain is the server's incarnation, and
it ends only with the machine. A reader that must tell the two
deliveries apart, as the facets answer's list of grants still to come
does, reads the record's server.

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

A deeper path asks no more, by three rules of the view, which is
`/proc`'s server and so applies them at `/proc` too
([design-live.md](design-live.md#the-proc-tree), "Snapshots"):

* **A literal directory below a service's path asks nothing** when it
  carries no `visible` mark of its own. The scope is the only fact that
  decides whether a service's literal child exists, and the walk to its
  parent has just shown that the scope reaches the parent, which is
  all the child's visibility asks. So `rows`, `clocks`, `scan` and
  `bonds` cost no query; `networks` and `connections`, marked `visible
  all`, cost the `literals` query of their parent. Such a walk reads no
  record, and every record still passes the scope at its own query, so
  a walk that skips a query reveals only a name the schema fixes.
* **A walk's record is the open's.** The walk to a variable child,
  `ntpd` in `/svc/start/rows/ntpd`, learns that the child names
  something only by collecting its record. The grant keeps that
  answer of its latest such walk, rendered as the child's `status`, in
  one of its 256 snapshots, and the open of that `status` takes it
  without asking again; any other open asks as before, a later walk
  replaces it, and with no snapshot free the walk keeps nothing. `cat`
  walks and opens in two consecutive requests, so it collects the
  record once. The snapshot is the record as of the walk.
* **The build is asked once.** A `status` file is rendered for the
  machine's build, which the kernel's record of the machine gives and
  which does not change while the machine runs. Each grant asks it the
  first time it renders a `status` and keeps it once the answer is `ok`.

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

Which names `service` takes, how it resolves them, what `service -l`
lists and what `service NAME status` prints are defined once, in
[design-app-trees.md](design-app-trees.md#what-the-commands-show).
`service` takes three kinds of name, and only the first is a
directory of this design: a manifest service, which the session reads
or holds at `/svc/NAME`; a start row, a record of the start service at
`/svc/start/rows/NAME`, whose app has a directory only while a session
of it serves a tree; and a configured domain, a record of the machine
at `/proc/domains/ID`. What this design adds to `service`: a manifest
service whose state the session reads is a name it resolves whether or
not the session holds the tree, by the `[svc]` listing, which names
only the running manifest's services; `status` prints its record, the
lines `/svc/NAME/status` holds, from one `inspect` of `[svc, NAME]`;
and a verb the session cannot write is refused as below.

`service NAME CMD` for a described service whose tree the session does
not hold answers `service: NAME: CMD: permission denied`, with status
1, and writes nothing: the session reads the service, so it is not
true that it has no service of that name. `erx_svc_client` answers
`not_serving` for it, from the reader's own registry, as it does for
any tree the session does not hold.

### Listing

`ls /svc` makes one `literals` query, for the view's directory, and
adds the mount points below `/svc` from the domain's own table. `ls
/svc/NAME` for a described service makes two `literals` queries, one
of `[svc]` for the walk to NAME and one of `[svc, NAME]` for the
listing, and adds the tree's files from the table; for any other tree
it is one walk and one directory read of the tree, as today. A failed
`literals` query shows every declared child, whose `status` says why,
as under `/proc`.

## Costs

The view is a server in the reader's own runtime, so its walk, open,
reads and clunk are local requests that cross no domain; what crosses
is each inspector query, one round trip between the session and the
system domain, and for a configured domain's service one more between
the system domain and the server's agent. A native program, such as a
toybox applet, adds one round trip on its channel for each request, as
for any file. A tree's file is reached across the domain that serves
it, one round trip a request.

| Operation | Requests | Inspector queries | Further round trips | Copies | Least possible |
| --- | --- | --- | --- | --- | --- |
| `cat /svc/NAME/status` | walk, `lopen`, read to the end, clunk, all local | 2: `literals` of `[svc]` at the walk, `inspect` of `[svc, NAME]` at the open; the build at the grant's first render only | 1, the agent, for a configured domain's service | the record encoded once in the system domain (twice for a configured domain's), rendered once, and the bytes each read asks | 1 query that finds and collects the path at once |
| `cat /svc/start/rows/NAME/status`, `/svc/cpufreq/clocks/CLOCK/status`, `/svc/bluetooth/bonds/ID/status` | as above | 2: `literals` of `[svc]` for the service, nothing for the literal directory, `inspect` of the row at the walk, which the open shows | as above | as above | 1 |
| for comparison, a record at `/proc`, `/proc/domains/ID/status` | as above | 2: `literals` of `[]`, `inspect` of the domain at the walk, which the open shows | none | as above | 1 |
| a command reads a record (`service`, `ntpctl`, `ifconfig`) | none | 1 `inspect` | 1, the agent, for a configured domain's service | the record, encoded once or twice | 1 |
| a write to `/svc/NAME/ctl` | 4 at the tree's server: walk, `lopen`, write, clunk, the same whether the tree is placed whole or file by file | none | the requests, each 1 round trip unless the client sends the walk, the `lopen` and the write together ([design-files.md](design-files.md#pipelined-requests)) | the line | 1 |
| resolving a path under `/svc` | none: the domain's own table | none | 0 | none | 0 |
| `ls /svc` | walk, `lopen`, readdir, clunk, all local | 1: `literals` of `[svc]` | 0 | the names | 0, from the registry alone, which cannot know what the scope reads |
| `ls /svc/NAME`, a described service | as above | 2: `literals` of `[svc]` and of `[svc, NAME]` | 0 | the names | 1 |

So reading a service's state asks what reading it at `/proc` asks,
whatever the depth, and collects each record once. No session gains a
connection: the state travels on the connection to the system domain
that the inspect facet already uses. The second query of a `cat`, where one
would do, is the walk's `literals`, which reads only the schema, the
scope and the services the manifest declares, and collects nothing.

## Concurrency and failure

The records and the tree are independent, and nothing orders them but
the service's own processes.

| Event | State files | `ctl` and tree files |
| --- | --- | --- |
| the server restarts | each attribute `[error]`, from `{error, unavailable}`, until the next incarnation's agent is ready; then `[unknown]` for what it has not learned | absent (`enoent`) until the next incarnation's grant is installed; an open descriptor answers `eio` |
| the server hangs | each attribute `[timeout 500]`; the read returns | a write waits to its caller's deadline and is reported as of unknown outcome |
| the session's inspect facet ends | `enoent` for every state file; open snapshots stay as read | unchanged |
| the session's grant of the tree ends, with the server's incarnation or the session | the `owner` paths `enoent` and the `owner` attributes withheld from the next query; the rest unchanged; open snapshots stay as read | absent |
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
| a walk in a described service's tree to a name its `files` mark does not give | `enoent`, from the tree, which lists and walks only the mark's names |

## Security

* **The read gate is the inspect facet, alone.** A session reads a
  service's state through the scope minted for it in the system
  domain; holding a tree adds the class `owner` of that one service,
  while the grant the session was given is installed, and nothing of
  another service, of `/proc` or of any domain. A grant offered and not
  given, denied or ended covers nothing. No reader holds a grant at a
  radio-facing domain in order to read.
* **The command gate is the tree's grant, alone.** Nothing here gives
  a session a `ctl` it does not hold today. Seeing `/svc/NAME` shows
  that the session reads the service, not that it may command it.
* **What a holder reads.** A class moves only from `all` to `owner`,
  and only for what running the service needs: Bluetooth's controller
  state, versions, counters and `keeper`, and WiFi's known networks,
  verdicts, `config`, `last_end`, `counts` and `keeper`. No attribute becomes `any`, and the hardware addresses stay
  `all`, so a session that holds a tree learns no identifier of the
  machine or of a peer that it did not read before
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
* **A name proves nothing.** Whether a tree is a manifest service's
  or an app's is the form of the name the domain service installed it
  under, never its text, so an app that takes the name of a service
  this machine lacks is placed, listed and shown as an app.
* **An app's words** are in the app's tree alone, under a name no
  service of the running manifest has, and are never relayed through
  the system domain: the trusted base still reads no byte of an app's
  tree.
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
| a service's owner | over a domain service's view: a scoped facet whose grantee's record of `start` is `installed` reads `[svc, start]` and its rows; one with no record gets `{error, scope}`; neither reads an `all` attribute | `covered` ignoring the grantee's records, under which the first read fails; an owner of `machine` for a service's path, under which a session reads the start table |
| coverage follows the grants given | over a domain service's view and an app's session plan: the app whose board offers `bluetooth` and which requests only `inspect` gets `{error, scope}` for `[svc, bluetooth, bonds]` (unrequested); the app whose machine denies it `bluetooth` gets the same (denied); a session whose record of `bluetooth` is `installed` reads the bonds, and after the record leaves `installed`, as the server's incarnation ends, its next query gets `{error, scope}` (revoked) | coverage from the template's facet rows, under which the unrequested and denied cases read the bonds; coverage computed once at the mint, under which the revoked case reads them |
| the lists are gone | a scoped facet reads `[svc, cpufreq, clocks, arm]` and the `any` attributes of `[svc, wifi]` with no row for them in `scoped_machine_path/1` | a service's path treated as a machine path, under which both answer `{error, scope}` |
| the route | the worker asks the agent of the domain the view names as `wifi`'s server, and no other; with no living incarnation each attribute is `{error, unavailable}` | a route by a fixed domain name, under which a view that names another server is asked wrongly |
| the agent's bound | an agent answers `[svc, NAME]` only for a NAME its declaration serves | the bound removed, under which the agent answers and the worker's own check must drop it, tested apart |
| one file a record | the view rooted at `[]` lists no `svc` and answers `enoent` for it; rooted at `svc` it lists the services `literals` names and renders a record as `/proc` does | the exclusion removed, under which `/proc/svc` is listed |
| the directory | `erx_facets:table/1` with a `wifi` facet gives the view's entry and one at `/svc/wifi/ctl`, marked `nofollow`; without the facet, the view's entry alone; an app's facet, one entry at `/svc/APP`; the system domain's own mounts likewise | the tree mounted whole at `/svc/wifi`, under which `status` resolves to the tree and the test fails |
| an app named after an absent service | on a manifest with no `bluetooth`, an app's facet `{svc, <<"bluetooth">>}` gives one entry at `/svc/bluetooth`, the whole tree; the view lists no `bluetooth`; `cat /svc/bluetooth/status` reads the app's file; `service -l` gives `bluetooth` as `app` | placement by the name's text against the schema's table, under which the tree is placed file by file and `status` answers `enoent` |
| one list of files | each described service's tree lists exactly `erx_schema:files/1` of its name, and a walk to any other name is `enoent` | the tree's listing taken from a list of its own with one name more, under which the listing shows that name and the test fails |
| escaping | a record whose text holds an escape character, a tab and a newline reads at `/svc/NAME/status` as the field escape writes it | the escape left out of the renderer |
| honest values | at a service's path, one case for each status: `unknown`, `partial`, `unsupported`, `timeout` and `error` each print as such | a default filled in for a missing attribute |
| cost | a counting inspector and a counting tree server, the grant's build already kept: `cat /svc/wifi/status` makes 1 `literals` and 1 `inspect` and the worker asks the agent once; `cat /svc/start/rows/ntpd/status` and `cat /svc/cpufreq/clocks/arm/status` each make 1 `literals` and 1 `inspect`; the grant's first render makes 1 more, for the build, and its second none; `ls /svc` makes 1 `literals` and `ls /svc/wifi` 2; a command's read makes 1 `inspect`; `echo limit arm 600 > /svc/cpufreq/ctl` makes no query and 4 requests at the tree | an open that asks again what its walk took (2 `inspect`s); a walk that asks `literals` for `rows` or `clocks` (2 `literals`); the build asked at every open (a query on the second open) |
| the bonds | a scoped holder of the Bluetooth tree reads `[svc, bluetooth, bonds]`; a session without it gets `{error, scope}`; the tree lists `ctl` and `pair`; `erx_bt_pair:bonds/0` lists the records in a domain with an inspect facet and answers `{error, no_facet}` in one without | `visible all` on the bonds, under which the holder's read fails; `bonds/0` reading a file of the tree, under which the second case answers a file error |
| what a holder reads | a scoped facet whose grantee holds `bluetooth` reads `state`, `hci_version` and `failed_pairings` of `[svc, bluetooth]` and not `address` or `identity`; one whose grantee holds `wifi` lists `[svc, wifi, networks]` and reads each BSS's `verdict` and `wifi`'s `config`, `last_end` and `counts`, and not `wifi`'s `address`; a facet whose grantee holds neither gets `{error, scope}` for both paths and no verdict | `state` left `all`, under which the holder's read is withheld; `address` made `owner`, under which the holder reads it; `svc wifi networks` left `visible all`, under which the holder's listing answers `{error, scope}`; `wifi`'s `counts` left `all`, under which the holder's read is withheld |
| `service` | `service cpufreq status` prints the record's lines; `service wifi scan` without the tree answers `permission denied` and writes nothing; `service -l` lists a stopped row and a configured domain of `boot_order`, neither of which has a directory at `/svc` | the record read from the file through `erx_svc_status:parse/1`, under which every line is `[invalid]`; `-l` built from `/svc`'s listing alone, under which the stopped row and the domain are missing |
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

1. **The schema.** The `files` mark and the generator's rules of the
   `svc` branch, with `erx_schema:service/1`, `erx_schema:files/1` and
   the source check of the described names. The schema declares no
   `svc` path yet, so nothing moves.
2. **The scope.** `inspect_scope/4` with the grantee's id, the owner
   `{service, NAME}` in `erx_inspector`, and coverage from the
   grantee's installed grant records, read at each query.
3. **The route.** The inspect view carries each service's server; the
   worker and the agent route a service's path by it. `served_by`
   stays for the paths that have not moved.
4. **The directory.** The listing `svc` declared, `erx_procfs`'s two
   roots, so `/proc` never lists it, and its three rules of
   [Reading state](#reading-state), the `/svc` entry's expansion by
   installed name and `mount_own/2`'s placement, with
   `erx_schema:files/1` the one list of a tree's files.
5. **The start table.** `apps` becomes `svc start` and `svc start
   rows`, `files ctl`, the collector `erx_start_records`, and every
   reader: `service`, `ntpctl`, the find-and-act palette, the harness.
6. **The CPU clocks.** `cpufreq` becomes `svc cpufreq clocks`.
7. **Bluetooth.** `bt` becomes `svc bluetooth`, its controller's
   attributes but the addresses of the class `owner`; the tree's `bonds`
   file goes, `erx_bt_pair:bonds/0` lists the records, and a template
   or package that lists them names `inspect` beside `bluetooth`.
8. **WiFi.** `wifi` becomes `svc wifi`, its known networks, verdicts,
   `config`, `last_end`, `counts` and `keeper` of the class `owner`. With the last path moved,
   `served_by`, its checks and the service rows of
   `scoped_machine_path/1` are deleted.
9. **`service`.** `status` prints a described service's record, and
   `-l` lists as [design-app-trees.md](design-app-trees.md#what-the-commands-show)
   defines it.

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
* **Coverage from the template's facet rows, computed at the mint.**
  It reads one table, but an app holds only what its admission kept,
  less the machine's deny, so the template's offer would let an app
  read the `owner` state of a service it never asked for or was
  denied, and a set fixed at the mint would outlive the grant it was
  computed from. The grant records are the session's authority as it
  stands, and the inspector already reads them at each query.
* **Reserve every name the schema describes at admission.** It closes
  the collision by a second list of names that must follow the schema,
  forbids a name on every board for a service only some boards have,
  and leaves placement and `service` comparing text with a table. The
  installed name already says whose a tree is.
* **Keep the bonds file for the holder of the tree**, so that listing
  the bonds needs no `inspect`. It keeps two lists of the same bonds
  in two formats with two sets of readers, and a tree that serves
  state, whose bytes a radio-facing domain chose, to an
  administrator's `cat`. The one reader it serves, a pairing app
  without `inspect`, can ask for `inspect`.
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
   it**, by names the schema declares, which are also the tree's own
   listing.
4. **A service owns its paths**, and `owner` reads "holds the tree
   now": the grantee's installed grant record, read at each query.
5. **A tree's installed name says whose it is**, an atom a manifest
   service's and `{svc, Name}` an app's; no name is reserved beyond
   the running manifest's.
6. **The server reports.** `served_by` goes.
7. **The start table is the start service's state**, at `/svc/start`,
   so the name `svc` appears once.
8. **The bonds are one record**, read through `inspect`, which a
   reader of the bonds holds beside the tree.
9. **`/proc/time` and `/svc/machine` stay.**
10. **The holder of a service's tree reads what running it needs**, in
    every build: the class `owner` for Bluetooth's controller state,
    versions, counters and `keeper`, and for WiFi's known networks,
    each BSS's verdict, the configuration's last refusal, the last
    join's end, the counts and `keeper`; the hardware addresses stay `all`, read in a
    release build only at the system shell
    ([The schema's `svc` branch](#the-schemas-svc-branch)).
11. **Devices stay where they are.** `/dev/NAME/status`, which the
    device service renders as text, and the record at
    `/proc/devices/NAME` state the same facts of a device from the
    same table ([design-system.md](design-system.md#devices)). Showing
    the record at `/dev/NAME/status` and dropping `/proc/devices` is a
    design of its own, since `/dev` is also a program's export and a
    window's tree; it is recorded in
    [todo-drivers.md](todo-drivers.md).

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
