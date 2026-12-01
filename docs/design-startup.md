# Domain start: authority before applications, devices at use

This document is the one model of how a domain comes up and gets its
authority, and of how what waits on a device stays out of every protocol
step. Each fact it relies on lives in the document that owns it: the
messages in [design-domains.md](design-domains.md#domain-lifecycle), the
grants and their states in
[design-system.md](design-system.md#facets-a-configured-domain-serves), a
grant's root in [design-files.md](design-files.md#version-and-attach), the
pacing of starts in
[design-recovery.md](design-recovery.md#restarts-are-paced); this document
says why they fit together and how that is tested.

Decisions every reader needs:

* **Authority first.** What the manifest fixes reaches a domain before
  its first application after `kernel` starts. Device capabilities come
  at the build. The system domain's facets and the
  names of the domain's configured grants come in the **facets answer**,
  which the domain service sends at the **agent report**: the connection
  agent names itself to its domain pid as soon as its system connection
  is up, and `kernel`'s start returns only once the agent has installed
  the answer ([The agent report](#the-agent-report)).
* **A domain is a grantee from its agent report.** A configured grant
  reaches its grantee once its server is ready, whatever the grantee's
  own applications are doing, so no start can hold back the grant it
  waits for.
* **No protocol step waits on a device.** A start returns without its
  device; a files mint answers without its mount; a grant exists before
  its root. Every protocol deadline (the boot timeout, the mint core's
  10 s, a facet call's 5 s) then measures messages between processes,
  never a disk or a link.
* **A request for what is not there yet waits where it is served.**
  Inside a file tree, a grant whose root is pending holds its frames
  until the mount answers ([The pending root](#the-pending-root)); across
  domains, the registry wait holds a process until a configured grant is
  installed ([design-system.md](design-system.md#waiting-for-a-grant)).
  The one waiter that must not wait long, the start table's first read of
  `start.conf`, has its own bound ([The first read of
  `start.conf`](#the-first-read-of-startconf)).

## The problem

A domain's start fused three things that have different owners:
processes having started, the domain holding its authority, and its
devices and file systems being usable. Every failure below is one of
those fusions meeting a device.

1. **Authority arrived after the applications that needed it.** Init
   reports ready only after the boot script has started every application
   (`otp/erts/preloaded/src/init.erl:1240-1243`), and the domain's
   system-domain facets come in the answer to that report
   ([design-domains.md](design-domains.md#domain-lifecycle)). So an
   application could not use, while it started, a facet the manifest had
   fixed before the domain was built. Device capabilities never met this,
   because the build installs them, which is why virtio-mmio drivers
   never did.
2. **Three domains carry a hand-made second phase around it.** The PCIe,
   USB and Bluetooth domains each start a mint from the boot script and
   their real work from an `-eval` that runs after the answer
   (`config/manifest/development.txt:500`,
   `config/manifest/qemu-virt-development.txt:505`,
   `config/manifest/raspi4b-development.txt:379`, `:608`), and
   [design-pcie.md](design-pcie.md#processes) gives "each must be up at a
   different moment of the boot" as the reason for its two processes.
3. **The virtio-pci branch added two more idioms.** A driver of a PCIe
   function needs the domain's `pci` facet in its bring-up, so `erx_pci`
   waits for it in the registry for a time derived from the block call
   timeout (`GRANT_WAIT_MS`, 15 s, `erx_pci.erl:29-35` on branch
   `virtio-pci-6`), and a rule over every child start was written to keep
   a start from waiting on a device that waits on that grant, because the
   storage domain's start deadlocked: its data volume's start asked the
   block service for the window, which waited on the block driver's
   bring-up, which waited on `pci`, which waited on the answer to the
   ready report, which waited on the storage domain's start (commit
   `7a4623d73`).
4. **A mint answered only after its mount.** `erx_fs_mint` runs its tree's
   mount before it takes a mint request (`erx_fs_mint.erl:52-57`), and the
   mint core gives introduction, mint and installation 10 s together, after
   which the grant is `failed` and nothing retries it until either domain
   restarts ([design-system.md](design-system.md#facets-a-configured-domain-serves),
   "One operation per grant" and "Failure"). With the data volume's mount
   moved after the storage domain's start, a first boot's format on a slow
   medium could leave `/data` missing for the whole run. On master the same
   fault is latent: the volume mounts, and on a first boot formats, inside
   `erx_storage_data`'s start (`erx_storage_data.erl:120-138`), under the
   boot timeout.
5. **Init booted on without its facets.** When the answer is late, init
   logs and goes on after 5 s (`init.erl:1302-1312`), so a slow system
   domain made a domain run without authority it was granted.

The two patches proposed on the way, retrying a failed pair and per-row
mint deadlines, keep the fusion and loosen a contract around it. Neither
is taken ([Alternatives considered](#alternatives-considered)).

The systems erXos learns from keep these apart, as the two reviews that
led to this design record them (neither re-read their sources for it, so
each is unverified here): L4Re's loader hands a program its initial
capabilities before the program runs, and a call on a channel blocks
until its server serves; Genode's parent holds a session request until
the service is announced; FreeBSD attaches a driver with its resources,
defers interrupt-driven bring-up to hooks after attach, and has
`mountroot` wait for the root device rather than fail.

No measurement bears on the design. The one figure the problem rests on,
about 7 s to format a 32 GiB data partition on the Raspberry Pi 4, is
computed and was never measured; under this design it meets no
deadline.

## What the code does today

* **Master.** A domain's applications start before its ready report and
  hold no system-domain facet while they start; init waits up to 5 s for
  the answer and then boots on. The PCIe enumerator, the USB controllers
  and the Bluetooth stack start from `-eval`. `erx_fs_mint` mounts before
  answering. The storage domain mounts and formats `/data` in its start,
  starts a data mint only when the volume is present, and starts no
  `system` mint without a `system` window; a refused `system` image
  is served as a `none` tree whose every walk answers `eio`
  ([design-storage.md](design-storage.md#the-system-tree)).
* **Branch `virtio-pci-6`** (`7a4623d73`, not landed): drivers bring their
  device up after their start; `erx_pci` waits for `pci` through the
  registry wait; the data volume mounts in a holder after the start, a data
  tree over no volume is served by a grant of `erx_f2fs` that answers `eio`,
  `login_keys`' holder asks for its window itself and answers `eio`
  without one, and
  `design-recovery.md` states "no start waits on a device" as the rule that
  prevents the deadlock above.
* **Branch `virtio-pci-7`** (parked): the network links' start does not
  wait on the device, with its own review findings open.

## The construction

A domain's start has three moments, each with one owner.

| Moment | What arrives | Owner | Bounded by |
| --- | --- | --- | --- |
| the build | device capabilities, the boot information, the system connection | the domain library | the build's plan |
| the agent report | the facets answer: the system domain's facets and the configured grants' names; connection-control records; the domain as a grantee of configured grants | the domain service, through the domain pid | the domain's boot timeout |
| the ready report | the domain's providers, its inspection agent, the create's answer | the domain service | the domain's boot timeout |

Everything a start needs from the system domain is in the first two;
nothing a start needs depends on the third. What a start does not need,
a device, a mounted volume, another domain's grant, it does not wait for:
the process that needs it waits at use.

### The agent report

The connection agent, `erx_connections`, starts inside `kernel`, when
`net_kernel` asks `erx_dist` to accept. It opens the domain's system
connection from the boot page and hands it to `net_kernel`; once
`erx_dist`'s owner has brought the system domain's entry up, which the
owner tells the agent as it tells it of every introduced connection, the
agent sends its domain pid `{erx_agent, self()}`, whose encoding exports
the agent to the system domain with `send` (edit 8 of
[design-runtime.md](design-runtime.md#the-edits-outside-syserxos)).

The domain pid authenticates the report as it authenticates the code
server's: it takes it only in its own domain's envelope,
`{erx_origin, Id, Msg}`, which the system domain's peer writes from the
lane it read; only the first; and only when the agent is a pid the
reporting incarnation owns, its node the domain's node and its creation
the domain's id (`erx_domain_pid:is_owned/2`). It passes the report on as
`{domain_agent, Ref, Id, Agent}` and keeps the agent. A report that fails
a check is refused, logged and counted, and the domain then gets no
answer.

The domain service, at the report, and in this order:

1. moves the domain's record from `running` to `reachable`; once the
   machine's end has begun, it stops the domain instead and serves it
   nothing, as it stops a domain whose ready report comes then;
2. sends the **facets answer**, `{erx_facets, Facets, Granted}`: the
   facets the domain's spec names and the system domain's services its
   row or template is granted, each minted for this incarnation, and the
   names and interfaces of the configured grants the manifest gives it
   ([design-system.md](design-system.md#facets-a-configured-domain-serves));
3. sends the connection-control records the domain's connections need,
   its creator's `connection_up` first;
4. tells the mint core that the domain is a grantee, so every configured
   grant to it whose server is ready starts its operation.

The agent installs the answer in the facet registry, granted names first,
as it installs every answer. `kernel`'s start, once `kernel_sup` has
started, calls `erx_connections:await_facets/0`, which the agent answers
once it has installed the answer, and at once in the system domain and in
a runtime that is no node, which get no answer. So every application of
the boot script after `kernel`, and every `-eval`, `-s` and `-run`, starts
holding the domain's facets, and none of `kernel`'s own children needs
one. The code server's start load, which a supervised domain waits for in
`kernel_sup`, travels beside the answer and depends on nothing in it.

The ready report keeps what only started applications can give: the
mints the domain's services provide, which make it a server of configured
grants, and its inspection agent. It does not name the connection
agent, and init waits for nothing after it.

**A missing answer fails the boot.** The runtime keeps no timer on the
answer. A domain whose answer does not come, because its report was
refused, its system domain is slow, or anything else, starts no
application after `kernel`, never reports ready, and is stopped at its
boot timeout and restarted, paced as every configured domain is
([design-system.md](design-system.md#boot), "Boot failure"). The boot
timeout, which the domain service keeps outside the domain, is the one
bound; a domain never runs without the authority its manifest gives it.

### A grantee from its agent report

A configured grant's **pair** is the current ready incarnation of its
server, when that incarnation provides the grant's service, and the
current reachable incarnation of its grantee
([design-system.md](design-system.md#facets-a-configured-domain-serves),
"One operation per grant"). The server must be ready, since its mints are
named by applications that have started; the grantee need only be
reachable, since an installation needs only its agent. So a grantee's
applications may wait in their start for a configured grant without
deadlocking the boot: the grant arrives whenever its server is ready. The
facets answer still reaches the grantee before any installation, since the
domain service sends it before it tells the mint core of the report.

### The pending root

A files mint answers a mint request at once, with a grant whose root is
**pending**: the grant exists, is exported to its grantee and installed in
the grantee's registry, and takes frames before its tree is mounted.

* **The mint.** `erx_fs_mint:start_link(Service, Tree, Module, Mount)`
  names itself the service's mint, acknowledges its start, starts the
  supervisor of its grants and runs `Mount` once, in a process linked to
  it. `Tree` is the tree's name, which the server knows before the mount
  as it knows the module that serves it. The mount's **outcome** is
  `{ok, Args}`, the arguments `Module` serves the tree from, or `none`,
  the tree having nothing to serve on this boot: no window of its name, or
  a record or image refused. A mount that fails ends, and its link ends the
  mint, every grant and the domain, which restarts paced
  ([design-recovery.md](design-recovery.md#restarts-are-paced)). The mint
  sends the outcome to every grant it started while the mount ran, which
  its supervisor lists, and to each later grant as it starts it, so every
  grant comes by its root the same way, before or after the mount.
* **The grant.** A grant a mint starts answers its start with its pid and
  `Tree` before its root is known. Until the outcome comes it takes each
  frame and holds it, in arrival order, within its `in_flight` bound: a
  frame past the bound, of any kind, is refused as a request past the
  bound is, with `emfile`
  ([design-files.md](design-files.md#bounds)). Held frames are among the
  requests in flight that `erx_fs:reserve_words/2` already counts, so the
  heap bound covers them and the grant grows no further than when it
  serves. Its monitor of the connection it ends with comes first, as for
  every grant, and the pending wait takes that monitor's `'DOWN'`, which
  ends the grant.
* **Admission.** At `{ok, Args}` the grant starts its tree's state from
  `Args` and admits the root by the one check every grant's root passes:
  the root names `Tree`, the comparison an `attach` makes against the
  fixed name, and its qid is a directory. Then it takes the held frames,
  in order, through its one frame path, as if they had just arrived. A
  root the check refuses ends the grant with one log line in the server's
  domain, naming the tree, the grantee's domain id and the reason. At
  `none` the grant ends with no line of its own; the mint logged the
  outcome once.

A grant that ends answers nothing more: each client's request in flight
answers `eio` through the client's monitor on the grant, as at any
server's end ([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)).
The mint core keeps such a grant `installed`, as it keeps a grant that its
heap bound ended, and the grantee finds a dead facet, which it treats as
the service unavailable, until either incarnation of the pair changes.

Grants that are not a mint's, a domain's own and the trees the system
domain serves, are started over a tree in hand and admit their root at
their start; one check, at the one moment each kind of grant
first holds a root.

The storage domain's trees differ only in their mounts and outcomes:

| Tree | Its mount | `none` when |
| --- | --- | --- |
| the data volume's trees (`data`, `packages`, `home`, `bt_state`, `ssh_state`) | the volume's holder, after its start, asks the block service for the data window, mounts the volume, formatting it on a first boot, makes each tree's directory the volume lacks, and answers each data mint | the block service names no data window |
| `system` | the mint asks for the `system` window and mounts the image | no `system` window, the boot value is `unknown`, or the record or image is refused |
| `login_keys` | the mint asks for the `record_volume` window and starts the tree's holder over it, which reads root's keys only when they are first asked for ([design-ssh.md](design-ssh.md#roots-login-keys-on-the-medium)) | no `record_volume` window |

The Bluetooth domain's `bluetooth` tree and the USB domain's `usb_input`
tree are mints of the same module, whose mounts wait for processes of
their own domains; they answer at once too.

### The first read of `start.conf`

The start table reads `start.conf` once the system domain's namespace is
in place ([design-system.md](design-system.md#a-session-takes-the-console)).
With pending roots the system domain's `data` grant is installed as soon
as the storage domain is ready, so the namespace is in place early and the
read itself waits for the mount. The start service gives that first read
10 s, the mint core's deadline, which is what a grant's whole operation
is given: if the read has not answered by then, it makes the table from the
rows' published defaults, exactly as at a read that failed, and goes on
waiting for the same read. Its answer then makes the table from the file,
or from no file, starting the rows the file enables and stopping the rows
it disables; a read that fails starts the backoff of rereads that already
follows a failure ([design-apps.md](design-apps.md#failure-handling-diagnostics-and-debuggability)).
No read is cancelled and none is sent twice. A first boot formats the
volume and finds no file, so its rows run at their defaults whichever way
the bound falls.

### Starts and devices

**No start waits on a device.** Every child start of a domain returns
without asking its device anything; what waits on a device, a driver's
bring-up, a file system's mount, a tree's outcome, a link's first carrier,
runs after its start has returned
([design-recovery.md](design-recovery.md#restarts-are-paced)). This is a
pacing rule, not a deadlock rule. With every authority a start needs
delivered at the agent report, a start that waits on a device cannot
deadlock the boot. It costs what pacing protects: the domain's ready
report waits for the device, a silent device becomes a boot timeout and a
domain restart in place of a driver's paced bring-up, and every request on
the domain's trees waits behind it. So the rule keeps a domain's ready,
its boot timeout and its restart pacing measuring its software, never its
hardware.

One test per device domain holds it: the domain's top supervisor starts on
the host over a stand-in of each of its devices that never answers, and
its start returns within a second with every mint provided
([Tests](#tests)). Where a start still reads its device, the network
links' transports (`erx_virtio_net`, `erx_genet`) and the SD card driver,
the domain's test lands with the move of that read after the start,
[todo-drivers.md](todo-drivers.md)'s bring-up item.

## Concurrency and failure

| Event | What happens | Bound |
| --- | --- | --- |
| the agent report is refused (another domain's envelope, a second report, an agent the incarnation does not own) | logged and counted by the domain pid; the domain gets no facets answer, starts no application after `kernel` and is stopped at its boot timeout | the boot timeout |
| the system domain is slow to answer | the domain's runtime waits; nothing in it starts after `kernel` | the boot timeout |
| the domain ends between its agent report and its ready report | every operation whose pair names it is cancelled, as at any end; its create answers its end's error | none needed |
| the machine's end has begun at the agent report | the domain is stopped and served nothing | the stop |
| a ready report comes before the agent report | dropped and counted; the domain is stopped at its boot timeout | the boot timeout |
| a mint request comes while the mount runs | answered at once with a pending grant | the mint core's 10 s, which measures messages alone |
| the grantee's connection ends while the root is pending | the grant ends | none needed |
| more frames come than `in_flight` before admission | each past the bound is refused `emfile` | `in_flight` |
| the mount fails | the mint, every grant and the domain end; the next incarnation's grants serve | the domain's paced restart |
| the mount answers `none` | every grant ends; the mint lives, logs once and answers each later request with a grant that ends at once | none needed |
| the root fails its check after the mount | that grant ends with one log line; other grants of the tree serve | none needed |
| the mount waits on a device that never answers | every held request waits with it | the block stack's own request deadline: virtio-blk has none, an existing row of [design-recovery.md](design-recovery.md#storage) |

The agent and the domain service never wait on each other: the report and
the answer are messages, and `await_facets/0` is a call inside the domain.
The mint never waits on its mount: the mount runs in its own process and
the outcome is one message.

## Refusals and error results

| Where | Result | Means |
| --- | --- | --- |
| the domain pid, an agent report | refused, logged, counted in its `dropped` | not the first, not in the domain's own envelope, or naming a pid the incarnation does not own |
| the domain pid, a ready report | dropped and counted | no agent report taken yet, or a second ready report |
| `erx_connections:await_facets/0` | `ok` | the answer is installed, or none will come: the system domain, or a runtime that is no node |
| a pending grant, a frame past `in_flight` | `emfile` | the bound every request past it meets |
| a client of a grant that ended pending | `eio` | the server ended before answering, as for any server |

## What is added and what is removed

| Added | Where it lives |
| --- | --- |
| the agent report, `{erx_agent, Agent}`, and the facets answer at it | [design-domains.md](design-domains.md#domain-lifecycle) |
| the domain's `reachable` state between `running` and `ready` | [design-system.md](design-system.md#facets-a-configured-domain-serves) |
| `erx_connections:await_facets/0`, called by `kernel`'s start | [design-runtime.md](design-runtime.md#the-edits-outside-syserxos), edit 41 |
| a grant's pending root and a mint's outcome, `{ok, Args}` or `none` | [design-files.md](design-files.md#version-and-attach) |
| the tree's name as an argument of a files mint | [design-files.md](design-files.md#version-and-attach) |
| the 10 s bound on the first read of `start.conf` | [design-apps.md](design-apps.md#failure-handling-diagnostics-and-debuggability) |
| the silent-device start test, one per device domain | [Tests](#tests) |

| Removed | Was |
| --- | --- |
| facets delivered in the answer to the ready report, and the name "ready answer" | `erx_domain_srv:grant_facets/4` at `serve/4`; the ready report's `connections` key |
| init's wait for the answer and its boot on without facets | `init.erl:1302-1312` |
| the second phase of three domains | the `-eval` of `erx_pcie_sup:start_enumerator/0`, `erx_usb:start_controllers/0` and `erx_bt_top:start_stack/0`, and design-pcie's "a different moment of the boot" |
| `erx_pci`'s registry wait, its derived 15 s and `no_facet` | branch `virtio-pci-6` |
| a files mint's mount before its first answer, and the mint core's deadline enclosing a mount | `erx_fs_mint.erl:52-57`; design-system's storage mint that "holds a mint request ... until the mount is done" |
| the storage domain's conditional mints: a data mint only over a mounted volume, no `system` mint without a window | `erx_storage_data.erl:157-166` on master |
| three trees that answered before their device: `erx_f2fs` over no volume, the `system` tree mounted as `none` (`erx_erofs_tree`'s `{none, Name}` root), `login_keys`' holder answering `eio` for a window it lacks | branch `virtio-pci-6`; master's `erx_erofs_tree.erl:117` |
| "no start waits on a device" as the rule that prevents a deadlock | branch `virtio-pci-6`, design-recovery |
| the drivers todo item on the data grants against the mint core's deadline | branch `virtio-pci-6`, `docs/todo-drivers.md` |

Kept unchanged: pairs and incarnations, the mint core's `failed` state and
its 10 s deadline, the settlement wait, the registry wait for configured
grants, the hold at boot for rows with a `pci` device, the boot timeout,
every recovery ladder, `login_keys`' holder, whose lazy read keeps a boot
whose session has its home copy from reading the volume at all, and a
session's `-eval`, which starts `erx_session` beside `erx_app`, whose app
record follows the session's ready report by design
([design-packaging.md](design-packaging.md#an-apps-session)). With
authority first, a session's `erx_session` could start from the
session's boot script; that move is the session's own change
([todo-domains.md](todo-domains.md)).

Measured by what a maintainer must keep in mind: the system loses one
delivery moment of authority, three second phases, two waits with
timeouts of their own, three special trees and two conditional starts,
and the obligation on every child's author to know which starts deadlock;
it gains one message, one domain state, one call and one state of a grant.

## Tests

Each passing case beside the seeded fault that must fail it. Host tests
first; each fails against the tree it replaces.

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| `erx_domain_pid_tests` | the first agent report in the domain's envelope naming an owned agent is passed on and kept; a second, one naming a pid of the previous incarnation's creation, and one in another domain's envelope are refused and counted | the creation check removed: the previous incarnation's agent is kept |
| same | a ready report before the agent report is dropped and counted; after it, it is passed on | the ready report taken with no agent: the service hears ready from a domain it never answered |
| `erx_connections_tests` | a domain's agent sends its report once its system connection's entry is up, and `await_facets/0` answers only after the answer is installed, granted names first; in the system domain it answers at once | `await_facets/0` answered at the report: the caller reads no facet |
| hosted runtime, `test/integration` | an application after `kernel` finds a facet of the answer at its start; with the domain pid's stand-in silent, no application after `kernel` starts and no ready report is sent | a 5 s timer on the wait: the applications start without facets |
| `erx_domain_tests` | the facets answer and the creator's `connection_up` are sent at the agent report, before the ready report; a domain stopped at its boot timeout after its agent report has its grants' operations cancelled | the answer sent at the ready report: a test application waiting in its start for a system facet holds the domain to its boot timeout |
| `erx_domain_mints_tests`, exhaustive over event orders | a configured grant is installed in a reachable grantee that has not reported ready, once its server is ready; no installation precedes the facets answer; the grantee's end cancels | grantee eligibility at the ready report: a grantee whose start waits for its grant never gets it |
| `erx_fs_tests` | a pending grant answers its start with its pid and tree; a pipelined walk from `NOFID`, open, read and clunk sent before the outcome are answered in order after it | frames taken before admission: the walk is answered from no root |
| same | with `in_flight` 4, the fifth held frame is refused `emfile` and the first four are answered after admission | no bound on held frames: all five are held |
| same | the connection's `'DOWN'` while the root is pending ends the grant | the pending wait without the `'DOWN'` clause: the grant outlives its connection |
| same | an outcome whose root names another tree, or a non-directory, ends the grant with one log line, and the held request's client answers `eio` | the tree comparison dropped: the grant serves another tree's root |
| `erx_fs_mint_tests` | a mint request is answered while a stand-in mount is held, and its grant serves once the mount answers | the mount run before taking requests: no answer within the test's deadline |
| same | `none` ends every grant, the mint stays up and answers a later request with a grant that ends at once; a crashing mount ends the mint and every grant | the mint ending at `none`: the domain would restart for good on a machine without the window |
| `erx_storage_sup_tests`, the storage domain's silent-device start | the supervisor's start returns within a second with the block stand-in silent, every declared mint provided; the system domain's data grant is installed before the volume mounts, and a read through it answers once it does | the data window asked for in the volume holder's start: the start does not return |
| the same silent-device start for the PCIe, USB and Bluetooth domains | the top supervisor's start returns within a second over silent stand-ins, the enumerator, controllers and stack started from the boot script | an `-eval`-only start left in place: the stack is not running when the start returns |
| `erx_starter_tests` | with the data grant's mount held, the rows start at their published defaults 10 s after the namespace answer, and the held read's answer then makes the table from the file, stopping a row it disables | no bound on the first read: no row starts while the mount is held |
| QEMU `pcie` suite | the block, network and console cells boot with each device a virtio-pci function, `/data` mounted and the network up | the network driver started before the agent report's answer is installed: the bring-up finds no `pci` facet |
| QEMU first-boot cell | a first boot's `ls /data` at root's first prompt waits for the format and lists the volume | the mint's answer held until the mount: on a held format the operation fails at the mint core's deadline and `ls /data` answers `eio` |

## Order of work

Each step lands with its suites passing.

1. **The pending root, on branch `virtio-pci-6`, before it lands.** The
   files core (`erx_fs`, `erx_fs_grants`, `erx_fs_mint`), the storage
   domain's three trees on it, and the start table's bound. This removes
   the exposure `7a4623d73` created, a first-boot format under the mint
   core's 10 s, rather than measuring it. Tests first.
2. **The agent report, in one commit** of the runtime (`init`, `kernel`,
   `erx_connections`, `erx_dist`'s insertion notice) and the domain
   service (`erx_domain_pid`, `erx_domain_srv`, `erx_domain_mints`): the
   ready report stops naming the agent, init stops waiting, and the mint
   core takes grantees at their agent report. Nothing outside the tree
   speaks the old protocol, so no step carries both
   ([design.md](design.md#compatibility)). The `native_domain` suite's
   lane party, whose domains already log an unanswered ready report
   ([todo-liberx.md](todo-liberx.md)), learns the agent's report and its
   answer in the same commit, since an unanswered domain now stops at its
   boot timeout instead of booting on. The network domain then drives
   a virtio-pci function with no change of its own; the `pcie` suite's
   block, network and console cells are the gate.
3. **The deletions, one domain per commit**, each on its own suite:
   `erx_pci`'s wait, the PCIe domain's `-eval`, the USB domain's, the
   Bluetooth domain's.
4. **After 0.2,** the network links' and the SD card's bring-up after
   their start, each with its domain's silent-device test, as
   [todo-drivers.md](todo-drivers.md)'s item and the parked network branch
   describe.

## Alternatives considered

* **Services announced after ready**, Genode's order. It also ends the
  `/data` problem, but adds a per-service state to the mint core and the
  settlement rules in the trusted base, and leaves `/data` answering `eio`
  at the first prompt of a slow boot, against
  [design-system.md](design-system.md#a-session-takes-the-console).
* **Retrying a failed pair, or a persistent binding the mint core keeps
  ensuring.** It turns a slow mount into repeated mints that the core must
  deduplicate and bound, in the trusted base, for a failure the pending
  root removes: no mint waits on a mount, so no deadline measures one.
* **Admitting the root before the grant exists**, so every usable grant
  has a checked root. It keeps the mint answer behind the mount, which is
  the problem; the pending root keeps the same check, made before the
  first frame is served.
* **A per-row mint deadline** sized for the slowest format. A number per
  medium that is wrong for the next medium.
* **A timer on the facets answer in the runtime.** A second bound beside
  the boot timeout, and the old choice between booting without authority
  and failing early; the boot timeout already stops a domain that never
  reports ready.
* **Moving the tree's name out of every `root` callback**, so a name is
  stated once by whoever starts a tree. It changes about twenty servers for
  the one consumer, the mint, that needs the name before the mount; the
  comparison at admission is the one `attach` already makes.
* **Mounting lazily, at the first request.** It moves `/data`'s
  preparation into its first consumer's path without removing any wait.

## Open decisions

* **Whether a mount gets a deadline of its own.** A mount that waits on a
  device that never answers holds every request on its trees for as long,
  and on virtio-blk, which has no request deadline, that is for ever,
  where a grant that fails at the mint core's deadline answers `eio`
  at once. A fixed mount deadline either cuts a healthy first-boot format on
  a slow medium or is minutes long. **Recommendation:** no mount deadline;
  the block stacks' request deadlines bound it, as they bound every later
  request, and virtio-blk's missing one is already a row of
  [design-recovery.md](design-recovery.md#where-design-and-code-disagree)
  to close.

## References

* The two reviews behind this design and the question that started them,
  outside the tree: `startup-fable.md`, `startup-astra.md` and
  `startup-review-prompt.md`, of 2026-12-01.
* `otp/erts/preloaded/src/init.erl:1240-1312`, `otp/lib/kernel/src/kernel.erl:46-56`, `:186-197`.
* `erlang/apps/erx/src/erx_connections.erl:146-188`, `:434-457`; `erlang/apps/erx/src/erx_dist.erl:235-245`.
* `erlang/apps/erx_domain/src/erx_domain_pid.erl:193-259`; `erlang/apps/erx_domain/src/erx_domain_srv.erl:1230-1306`.
* `erlang/apps/erx_files/src/erx_fs_mint.erl`, `erx_fs.erl:290-321`.
* `erlang/apps/erx_storage/src/erx_storage_data.erl:100-166`.
