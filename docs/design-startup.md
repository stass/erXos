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
  own applications are doing, so no start holds back a grant it waits
  for from another domain.
* **No protocol step waits on a device.** A start returns without its
  device; a files mint answers without its mount; a grant exists before
  its root. Every protocol deadline (the boot timeout, the mint core's
  10 s, a facet call's 5 s) then measures messages between processes,
  never a disk or a link.
* **A request for what is not there yet waits where it is served.**
  Inside a file tree, a grant whose root is pending admits its frames as
  every grant does and runs them once the tree's outcome comes
  ([The pending root](#the-pending-root)); across domains, the registry
  wait holds a process until a configured grant is installed
  ([design-system.md](design-system.md#waiting-for-a-grant)).
* **A wait at use ends at the device's deadline or the caller's.** A file
  request has no deadline of its own: the block stack's call deadlines
  bound it from below, and a caller with a shorter deadline leaves
  without cancelling the mount every caller shares
  ([Waiting at use](#waiting-at-use)).

## The problem

A domain's start fuses three things that have different owners:
processes having started, the domain holding its authority, and its
devices and file systems being usable. Each fusion fails against a
device or a slow party:

1. **Authority after the applications that need it.** Init reports
   ready only after the boot script has started every application
   (`otp/erts/preloaded/src/init.erl:1240-1243`), and the domain's
   system-domain facets come in the answer to that report
   ([design-domains.md](design-domains.md#domain-lifecycle)). An
   application cannot use, while it starts, a facet the manifest fixed
   before the domain was built, so the PCIe, USB and Bluetooth domains
   start their real work from an `-eval` that runs after the answer
   (`config/manifest/development.txt:500`,
   `config/manifest/qemu-virt-development.txt:505`,
   `config/manifest/raspi4b-development.txt:379`, `:608`). A driver
   that needs a facet in its bring-up must otherwise wait for it, and a
   start that waits on such a driver waits on the domain's own ready
   report: the boot waits on itself.
2. **A mint that answers only after its mount.** `erx_fs_mint` runs its
   tree's mount before it takes a mint request (`erx_fs_mint.erl:52-57`),
   and the mint core gives introduction, mint and installation 10 s
   together, after which the grant is `failed` and nothing retries it
   until either domain restarts
   ([design-system.md](design-system.md#facets-a-configured-domain-serves),
   "One operation per grant" and "Failure"). Any mount longer than that,
   a first boot's format on a slow medium, leaves `/data` missing for
   the whole run.
3. **A boot on without authority.** When the answer is late, init logs
   and goes on after 5 s (`init.erl:1302-1312`), so a slow system domain
   makes a domain run without authority it was granted.

The systems erXos learns from keep these apart, as the two reviews
behind this design record them (neither re-read their sources for it,
so each is unverified here): L4Re's loader hands a program its initial
capabilities before the program runs, and a call on a channel blocks
until its server serves; Genode's parent holds a session request until
the service is announced; FreeBSD attaches a driver with its resources,
defers interrupt-driven bring-up to hooks after attach, and has
`mountroot` wait for the root device rather than fail.

One measurement bears on the design: a Raspberry Pi 4 first boot
formatted a 60,316 MiB data partition in 37.4 s at 8 KiB SD requests,
and its storage domain reported ready at about 54 s against the 60 s
boot timeout, so a slower card would be stopped mid-format at every
boot; under this design the format meets no deadline, which the medium
boot's QEMU suite checks by formatting under a boot timeout shorter
than its format ([Tests](#tests)).

## What the code does today

A domain's facets come in the answer to its connection agent's report,
and `kernel`'s start waits for them, so every application after
`kernel` starts holding them. The PCIe enumerator, the USB controllers
and the Bluetooth stack start from `-eval`. A files mint answers at
once with a pending root ([The pending root](#the-pending-root)). The
storage domain starts the data volume as its tree's pending owner, then
its data mints, each of which adds its grants as rows in the volume,
and then the volume's mount in a process of its own, whose start returns
before it asks for the data window; the mount mounts the volume,
formatting it on a first boot, and hands the volume its state, which
roots every row ([design-f2fs.md](design-f2fs.md#the-layout-and-the-mount)), and the
`system` and `login_keys` mints ask for their windows in their
preparers, after their starts. The Bluetooth
store waits for its grant and reads in its `init/1`
(`erx_bt_store.erl:206-220`), and the window process asks the store in
its own (`erx_bt_fs.erl:93-96`).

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
start may wait for a configured grant from another domain: the grant
arrives once its server is ready, and the manifest's boot order refuses
a cycle of configured grants between domains
([design-system.md](design-system.md)). A start that waits on its own
domain's readiness is another matter ([Starts and
devices](#starts-and-devices)). The facets answer still reaches the
grantee before any installation, since the domain service sends it
before it tells the mint core of the report.

### The pending root

A files mint answers a mint request at once, with a grant whose root is
**pending**: the grant exists, is exported to its grantee and installed
in the grantee's registry, and admits frames before its tree is
mounted.

* **The mint.** `erx_fs_mint:start_link(Service, Tree, Module)` names
  itself the service's mint, acknowledges its start, starts the
  supervisor of its grants and takes mint requests at once. `Tree` is the
  tree's name, which the server knows before the mount as it knows the
  module that serves it: a module that serves one tree under a name of
  its own states the name once, as `tree_name/0`, which its `root`
  answers (`erx_f2fs`, `erx_bt_fs_tree`, `erx_media_tree`,
  `erx_media_raw_tree`), and the caller of a mint over a module that
  serves trees of several names passes the name it gives that module.
  The tree's **outcome** reaches the mint as one
  message, `erx_fs_mint:outcome(Mint, Outcome)`, from the tree's
  **preparer**, a process of the mint's own domain that the tree's design
  names; a bare message comes only from the mint's own domain, since
  every message from another domain arrives in its envelope. The outcome
  is `{ok, Args}`, the arguments `Module` serves the tree from, or
  `none`, the tree having nothing to serve on this boot. The mint sends
  it to every grant it started before, which its supervisor lists, and
  to each later grant as it starts it, so every grant comes by its root
  the same way, before or after the outcome. A second outcome is a defect
  of the preparer and ends the mint.
* **The preparer.** `erx_fs_mint:start_link(Service, Tree, Module, Mount)`
  is the same mint with a preparer of one step: a process linked to the
  mint runs `Mount` and sends its answer as the outcome, so a `Mount`
  that fails ends the mint, every grant and the domain, which restarts
  paced ([design-recovery.md](design-recovery.md#restarts-are-paced)).
  That process stays, linked to the mint, after the outcome, so a
  process `Mount` starts linked to itself, the `login_keys` tree's
  holder, lives and ends with the mint. A
  preparer that lives on after its outcome, a volume's holder or a
  window process, is a sibling the mint shares one life with through
  their supervisors, not through a link the mint keeps: its end ends the
  domain, and with it the mint and every grant.
* **The grant.** A grant a mint starts answers its start with its pid and
  `Tree` before its root is known. Pending changes what the grant runs,
  never what it admits: every frame passes the one decoding funnel and
  the one table of live aliases with its bounds, as at a serving grant
  ([design-files.md](design-files.md#version-and-attach), "A mint's grant
  runs nothing until its root is admitted"). So a malformed or oversized
  frame is kept no more than there, a frame on a live alias is dropped
  and counted, a request past `in_flight` is refused `emfile`, and a
  flush, a clunk or a `remove` is admitted beside the requests in flight
  as the bounds say. Each admitted request but a flush is then held, in
  arrival order, as a request waiting for an event of which nothing has
  begun, the event being its root; so a flush of a held request cancels
  it, answered `{error, eintr}`, by the rule every waiting request
  follows ([design-files.md](design-files.md#flush)). Admission comes
  before retention, so every held request is one the heap reserve
  (`erx_fs:reserve_words/2`) already counts at the frame size the funnel
  admits. Its monitor of the connection it ends with comes first, as for
  every grant, and the connection's `'DOWN'` ends the grant.
* **Admission.** At `{ok, Args}` the grant starts its tree's state from
  `Args` and admits the root by the one check every grant's root passes:
  the root names `Tree`, the comparison an `attach` makes against the
  fixed name, and its qid is a directory. Then it runs its held requests,
  in order, through the step that runs every request, before it takes
  another frame. A root the check refuses ends the grant with one log
  line in the server's domain, naming the tree, the grantee's domain id
  and the reason; so does a subtree the grant's row states that the
  tree's module refuses to root for the grantee (`subtree/3`), which a
  pending grant learns only at the outcome, where a grant over a tree
  in hand is refused at its start. At `none` the grant ends with no line of its own; the
  mint logged the outcome once.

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

Every files mint's tree, its preparer and its outcome:

| Tree | Its preparer | `none` when |
| --- | --- | --- |
| the data volume's trees (`data`, `packages`, `home`, `bt_state`, `ssh_state`) | the volume's mount, started after the volume and the mints under `erx_storage_data`'s `one_for_all`: after its start it asks the block service for the data window, mounts the volume, formatting it on a first boot, makes each tree's directory the volume lacks, and hands the volume, the tree's one owner, its state, which roots every grant row the mints added | the block service answers `none` for the data window: no device, or a medium it refused for good, a verdict reached with every device step of its admission answering ([Waiting at use](#waiting-at-use)); an error of the window, such as a device that did not answer within its deadline (`no_answer`) or a verdict after a failed device step, is a failed mount, which ends the mount and with it the domain, whose restart is paced ([Waiting at use](#waiting-at-use), [design-storage.md](design-storage.md#read-write-storage)) |
| `system` | `Mount`: asks for the `system` window and mounts the image | the window ask answers `none` (no `system` window, no device or a medium refused for good), the boot value is `unknown`, or the record or image is refused; an error of the window, a verdict after a failed device step among them, ends the preparer and with it the domain ([Waiting at use](#waiting-at-use)) |
| `login_keys` | `Mount`: asks for the `record_volume` window and starts the tree's holder over it, linked to the preparer, so it ends with the mint, and reading root's keys only when they are first asked for ([design-ssh.md](design-ssh.md#roots-login-keys-on-the-medium)) | the window ask answers `none` (no `record_volume` window, no device or a medium refused for good); an error of the window, a verdict after a failed device step among them, ends the preparer and with it the domain ([Waiting at use](#waiting-at-use)) |
| `usb_input` | `Mount`: reads the streams from the places once they have all started ([design-usb.md](design-usb.md)) | never |
| `bluetooth` | the window process `erx_bt_fs`, which sends `{ok, self()}` to the registered `erx_bt_tree_mint` from its start and asks the store for its state only after it ([design-bluetooth.md](design-bluetooth.md#the-bluetooth-domain)) | never |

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
No read is cancelled and none is sent twice. The timer and the answer
are two messages to one process, which takes whichever comes first and
cancels or ignores the other, so a late timer never replaces a table
the file has made. A first boot formats the volume and finds no file,
so its rows run at their defaults whichever way the bound falls.

### Starts and devices

**No start waits on a device.** Every child start of a domain returns
without asking its device anything; what waits on a device, a driver's
bring-up, a file system's mount, a tree's outcome, a link's first carrier,
runs after its start has returned
([design-recovery.md](design-recovery.md#restarts-are-paced)).

Authority first removes the cycles through a domain's own authority: a
start no longer waits for a facet that comes only after its domain's
ready report. It does not remove every cycle. A start that waits on a
service whose answer waits on the starting domain's own ready report
still waits on itself. The PCIe domain is the case in the tree: the
device service answers `pci_bus`'s `report` only once the system domain
holds the PCIe domain's `pcie` grant, whose server must be ready, so a
`report` from inside the enumerator's start would wait on the ready
report that waits on that start
([design-pcie.md](design-pcie.md#processes)). The enumerator walks
after its start, and that is a correctness requirement there, held by
the PCIe domain's start test below. Elsewhere the rule is pacing: a
start that waits on a device makes the domain's ready report wait for
the device, turns a silent device into a boot timeout and a domain
restart in place of a driver's paced bring-up, and holds every request
on the domain's trees behind it. So the rule keeps a domain's ready, its
boot timeout and its restart pacing measuring its software, never its
hardware.

One test per device domain holds it: the domain's top supervisor starts
on the host over a stand-in of each of its devices, and of each service
it would wait on, that never answers, and its start returns within a
second with every mint provided ([Tests](#tests)). Where a start still
reads its device, the network links' transports (`erx_virtio_net`,
`erx_genet`) and the SD card driver, the domain's test lands with the
move of that read after the start, [todo-drivers.md](todo-drivers.md)'s
bring-up item.

### Waiting at use

The model has requests wait at use within their caller's deadline. For
a file request that has two owners, neither of them the file protocol,
which puts no deadline on a request: a call on a disk has none, and
stock OTP's `file` has none
([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)).

* **The device's deadlines bound every wait from below.** Every block
  request a mount or a volume sends is answered within `erx_blk`'s call
  timeout, `blk_call_timeout_ms`, 30 s, `eio` for a device that did not
  answer, and the block service answers a window ask within a deadline
  it derives from that timeout
  ([design-storage.md](design-storage.md#data-model)). The block
  service alone reads why it serves no window, so the window ask answers
  in two kinds: `none` when this boot has no such window, a role it does
  not serve, no device, or a verdict on the medium itself reached with
  every device step of its admission answering (a capacity too small
  for the layout, a table that differs from it, a mix a cut left),
  which never changes at this boot, as a device that can never work
  stays final ([design-recovery.md](design-recovery.md#the-ladder));
  and `{error, Reason}` for a device that failed, such as one that did
  not answer within its deadline (`no_answer`) or a record read that
  failed, which a restart may cure. A verdict reached after a device
  step of the admission failed (the fresh sector's read, a block 0's,
  a write or the flush of the table's rewrite) is that failure's and
  answers an error too, so the restart's admission reads again and its
  rewrite mends a mix the failure left or kept unmended
  ([design-storage.md](design-storage.md#the-first-boot), "The table's rewrite"). A reason the service does not know as a verdict is a device
  failure, so a new kind of refusal retries rather than leaving a tree
  absent. The preparer takes `none` as no tree. A mount whose read or
  write fails, and a window ask that answers an error, end the preparer, and so the domain, whose grants' end
  answers every held and waiting request `eio`
  ([design-f2fs.md](design-f2fs.md#failure-handling)); the domain then
  restarts paced. So a silent device answers a held request `eio` within
  those deadlines and the queue ahead of it, and a slow device that
  still answers, a first boot's format on a slow card, runs to its end.
  virtio-blk has no deadline of its own on the device
  ([design-recovery.md](design-recovery.md#where-design-and-code-disagree)):
  `erx_blk`'s call timeout still answers its callers, and what the
  missing deadline costs is the device's reset in place of the domain's
  restart, a residual of that document, not a caller held for ever.
* **A caller with a shorter deadline leaves.** A caller whose own
  deadline is shorter than the device's gives a request up by ending the
  process that waits, the one way to abandon a file request: its reply
  goes to an alias that ended with it, and the grant clunks its fids at
  its `'DOWN'` ([design-files.md](design-files.md#fid-owners)). That
  cancels nothing shared: no request owns a mount, its preparer does,
  so the mount goes on and the next caller finds it further along. A held
  request of a caller that left keeps its slot of the grant's
  `in_flight` until the outcome and then runs, as a request in flight of
  an ended process runs at a serving grant; past the bound, a further
  request is refused `emfile` at once, an error and not a wait. What a
  caller that leaves reports is its own: the Bluetooth store's `get`,
  ended at `bt_store_timeout_ms`, is `store_unavailable`
  ([design-bluetooth.md](design-bluetooth.md#bonds-and-the-store)). The
  start table's first read is the one caller that goes on without
  leaving: it starts its rows at their defaults at 10 s and keeps the
  read, whose answer it still wants ([The first read of
  `start.conf`](#the-first-read-of-startconf)).

A caller with no deadline of its own, a shell's `cat /data/x` or a
program's `read`, waits as on a disk: until its reply, the device's
deadline, or the operator's interrupt, which ends it.

## Concurrency and failure

| Event | What happens | Bound |
| --- | --- | --- |
| the agent report is refused (another domain's envelope, a second report, an agent the incarnation does not own) | logged and counted by the domain pid; the domain gets no facets answer, starts no application after `kernel` and is stopped at its boot timeout | the boot timeout |
| the system domain is slow to answer | the domain's runtime waits; nothing in it starts after `kernel` | the boot timeout |
| the domain ends between its agent report and its ready report | every operation whose pair names it is cancelled, as at any end; its create answers its end's error | none needed |
| the domain reaches `reachable` and never reports ready | it keeps the boot timer it was created with, is stopped at it, and its grants' operations are cancelled | the boot timeout |
| the machine's end has begun at the agent report | the domain is stopped and served nothing | the stop |
| a ready report comes before the agent report | dropped and counted; the domain is stopped at its boot timeout | the boot timeout |
| a mint request comes before the outcome | answered at once with a pending grant | the mint core's 10 s, which measures messages alone |
| the outcome comes while a grant is being started, or as one ends | the mint takes one message at a time: a grant started before the outcome is in its supervisor's list when the mint sends it, one started after gets it at its start, and one that has ended gets nothing | none needed |
| the grantee's connection ends while the root is pending | the grant ends | none needed |
| more requests come than `in_flight` before admission | each past the bound is refused `emfile`; flushes, clunks and `remove`s are admitted beside them as at a serving grant | `in_flight` |
| a flush of a held request | the request is answered `{error, eintr}`, then the flush | none needed |
| a walk's owner ends while the walk is held | the walk runs at admission and its fid is clunked at the owner's `'DOWN'`, which comes at once | none needed |
| a preparer or `Mount` fails | the mint, every grant and the domain end; the next incarnation's grants serve | the domain's paced restart |
| the outcome is `none` | every grant ends; the mint lives, logs once and answers each later request with a grant that ends at once | none needed |
| the root fails its check after the outcome | that grant ends with one log line; other grants of the tree serve | none needed |
| the mount waits on a device that never answers | every held request waits with it, and leaves with a caller that leaves | the block stack's call deadline, then the domain's end ([Waiting at use](#waiting-at-use)) |

The agent and the domain service never wait on each other: the report and
the answer are messages, and `await_facets/0` is a call inside the domain.
The mint never waits on its tree: the outcome is one message from the
preparer.

## Refusals and error results

| Where | Result | Means |
| --- | --- | --- |
| the domain pid, an agent report | refused, logged, counted in its `dropped` | not the first, not in the domain's own envelope, or naming a pid the incarnation does not own |
| the domain pid, a ready report | dropped and counted | no agent report taken yet, or a second ready report |
| `erx_connections:await_facets/0` | `ok` | the answer is installed, or none will come: the system domain, or a runtime that is no node |
| a pending grant, a request past `in_flight` | `emfile` | the bound every request past it meets |
| a pending grant, a held request flushed | `{error, eintr}` | the request did nothing |
| a pending grant, a clunk or `remove` of a fid no held request names | `ebadf` | no fid exists before admission |
| a client of a grant that ended pending | `eio` | the server ended before answering, as for any server |

## What is added and what is removed

| Added | Where it lives |
| --- | --- |
| the agent report, `{erx_agent, Agent}`, and the facets answer at it | [design-domains.md](design-domains.md#domain-lifecycle) |
| the domain's `reachable` state between `running` and `ready` | [design-system.md](design-system.md#facets-a-configured-domain-serves) |
| `erx_connections:await_facets/0`, called by `kernel`'s start | [design-runtime.md](design-runtime.md#the-edits-outside-syserxos), edit 41 |
| a grant's pending root, a state of its core | [design-files.md](design-files.md#version-and-attach) |
| a mint's outcome, `{ok, Args}` or `none`, sent by the tree's preparer (`erx_fs_mint:outcome/2`), and the tree's name as an argument of a files mint | [The pending root](#the-pending-root) |
| the 10 s bound on the first read of `start.conf` | [design-apps.md](design-apps.md#failure-handling-diagnostics-and-debuggability) |
| the silent-device start test, one per device domain | [Tests](#tests) |

| Removed | Was |
| --- | --- |
| facets delivered in the answer to the ready report, and the name "ready answer" | `erx_domain_srv:grant_facets/4` at `serve/4`; the ready report's `connections` key |
| init's wait for the answer and its boot on without facets | `init.erl:1302-1312` |
| the second phase of three domains | the `-eval` of `erx_pcie_sup:start_enumerator/0`, `erx_usb:start_controllers/0` and `erx_bt_top:start_stack/0` |
| a files mint's mount before its first answer, and the mint core's deadline enclosing a mount | `erx_fs_mint.erl:52-57` |
| the Bluetooth tree's rendezvous inside the mint, and the mint's link to the window process | `erx_bt_fs:mounted/0` |
| the storage domain's conditional mints, and a window ask whose failure silently leaves `/data` out | `erx_storage_data.erl:120-166` |
| the `system` tree served as `none`, whose walks answer `eio` | `erx_erofs_tree`'s `{none, Name}` root (`erx_erofs_tree.erl:117`) |
| the Bluetooth store's read and the window process's ask inside their starts | `erx_bt_store.erl:206-220`, `erx_bt_fs.erl:93-96` |

Kept unchanged: pairs and incarnations, the mint core's `failed` state and
its 10 s deadline, the settlement wait, the registry wait for configured
grants, the hold at boot for rows with a `pci` device, the boot timeout,
every recovery ladder, the file protocol's admission, bounds and flush
rules, `login_keys`' holder, whose lazy read keeps a boot whose session
has its home copy from reading the volume at all, and a session's
`-eval`, which starts `erx_session` beside `erx_app`, whose app record
follows the session's ready report by design
([design-packaging.md](design-packaging.md#an-apps-session)). With
authority first, a session's `erx_session` could start from the
session's boot script; that move is the session's own change
([todo-domains.md](todo-domains.md)).

Measured by what a maintainer must keep in mind: the system loses one
delivery moment of authority, three second phases, two waits with
timeouts of their own, a special tree and two conditional starts, and a
rendezvous inside the mint; it gains one message, one domain state, one
call, one state of a grant's core and one message to a mint. The rule
that no start waits on a device stays, a correctness rule where a start
would wait on its own domain's readiness and pacing elsewhere.

## Tests

Each passing case beside the seeded fault that must fail it. Host tests
first; each fails against the tree it replaces.

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| `erx_domain_tests` (`erx_domain_pid`) | the first agent report in the domain's envelope naming an owned agent is passed on and kept; a second, one naming a pid of the previous incarnation's creation, and one in another domain's envelope are refused and counted | the creation check removed: the previous incarnation's agent is kept |
| same | a ready report before the agent report is dropped and counted; after it, it is passed on | the ready report taken with no agent: the service hears ready from a domain it never answered |
| `erx_connections_tests` | a domain's agent sends its report once its system connection's entry is up, and `await_facets/0` answers only after the answer is installed, granted names first; in the system domain it answers at once | `await_facets/0` answered at the report: the caller reads no facet |
| hosted runtime, `test/integration` | an application after `kernel` finds a facet of the answer at its start; with the domain pid's stand-in silent, no application after `kernel` starts and no ready report is sent | a 5 s timer on the wait: the applications start without facets |
| `erx_domain_tests` | the facets answer and the creator's `connection_up` are sent at the agent report, before the ready report; a domain that reached `reachable` and never reports ready is stopped at its original boot timeout and its grants' operations are cancelled | the answer sent at the ready report: a test application waiting in its start for a system facet holds the domain to its boot timeout |
| `erx_domain_mints_tests`, exhaustive over event orders | a configured grant is installed in a reachable grantee that has not reported ready, once its server is ready; the grantee's end cancels | grantee eligibility at the ready report: a grantee whose start waits for its grant never gets it |
| `erx_fs_core_model_tests`, the grant core's exhaustive model from a pending root | over every order of requests, flushes, clunks, the outcome `{ok, Args}` or `none`, the client's end and a walk owner's end, every request the funnel admits is answered once and in the order a serving grant would answer it, and no callback runs before admission | the pending root as a separate queue in front of the funnel: a flush held behind its request runs the request after the client was told it did nothing |
| `erx_fs_tests` | a pending grant answers its start with its pid and tree; a pipelined walk from `NOFID`, open, read and clunk sent before the outcome are answered in order after it | requests run before admission: the walk is answered from no root |
| same, the full window | with `in_flight` 4 and four held reads, a fifth read is refused `emfile`, and a flush of each held read, sent past the bound, answers that read `{error, eintr}` and then itself; nothing runs at admission | the pending bound counting every frame: the flushes are refused `emfile` |
| same, a live alias | a frame on the alias of a held request is dropped and counted, and the held request is answered once after admission | the held queue keeping its own aliases: the second frame answers the first request's alias |
| same, the funnel | a malformed frame, one past the 9P grammar's largest message (a write of more than 65,536 bytes of data, past the 65,560-byte maximum) and one in another domain's envelope sent while pending are refused or dropped as at a serving grant and nothing of them is held: the count of held requests and the grant's heap do not change | holding before the funnel: the oversized frame is kept and counted as held |
| same, owners | a walk whose owner ends while the walk is held runs at admission and its fid is clunked at the owner's `'DOWN'`, leaving no fid and no monitor | the owner left unmonitored when the walk runs from the hold: the fid outlives its owner |
| same | the connection's `'DOWN'` while the root is pending ends the grant, and every held request's client answers `eio` | the pending state without the `'DOWN'` clause: the grant outlives its connection |
| same | an outcome whose root names another tree, or a non-directory, ends the grant with one log line, and the held request's client answers `eio` | the tree comparison dropped: the grant serves another tree's root |
| `erx_fs_mint_tests` | a mint request is answered while no outcome has come, and its grant serves once the preparer sends `{ok, Args}`; with `start_link/4`, a held `Mount` behaves the same | the mint waiting for the outcome before it takes requests: no answer within the test's deadline |
| same, exhaustive over orders | the outcome placed before, between and after two mint requests and a grant's end: every live grant gets the outcome exactly once, and an ended one none | the outcome sent only to the grants the supervisor lists when it comes, not kept for later ones: a grant minted after it stays pending |
| same | `none` ends every grant, the mint stays up and answers a later request with a grant that ends at once; a crashing `Mount` ends the mint and every grant; a second outcome ends the mint | the mint ending at `none`: the domain would restart for good on a machine without the window |
| same, a caller that leaves | a caller of another domain that sends four requests and waits for none, whose four held requests fill a window of four, which refuses a fifth `emfile`, leaves the mount running; at admission every held request runs and frees its slot, and a second caller's attach is answered from the mounted tree | the hold running only its first request at admission: the window stays taken and the held requests after the first are never answered |
| `erx_storage_sup_tests`, the storage domain's silent-device start | the supervisor's start returns within a second with the block stand-in silent, every declared mint provided; the system domain's data grant is installed before the volume mounts, and a read through it answers once it does | the data window asked for in the volume holder's start: the start does not return |
| same, a silent device | with the block stand-in silent and `erx_blk`'s call timeout shortened, a read held on a data grant answers `eio` once the mount's first read times out, and the supervisor ends | a failed window ask taken as no window: the supervisor stays up and `/data` is absent for the run |
| `erx_blk_service_tests`, the window ask's two kinds | a medium too small for the layout answers every window ask `none`, as a role the service does not serve does; a device that does not answer admission's first ask answers every window ask `{error, no_answer}`; a mixed table refused after the fresh sector, a block 0 or a rewrite write failed answers an error, and the service started again mends it | a device that failed answered `none`: a tree is absent for the run; a verdict on the medium answered as an error: the storage domain restarts for ever; a refusal after a failed device step answered `none`: a mix stays until reboot |
| `erx_bt_top_tests`, the Bluetooth domain's silent-device start | with the line's stand-in silent and the `bt_state` grant never installed, the top supervisor's start returns within a second, the stack started from the boot script, `erx_bt_tree_mint` holding the outcome, and the store answers `known/0` with `{unknown, start}` once `bt_store_timeout_ms` has passed | the store's wait and first read in its `init/1`: the start does not return within the second |
| same | a grant of the control tree, minted before `erx_bt_fs` starts, serves once it has, and the window process's end ends the domain's supervisors and so the grant | `erx_bt_fs` sending its pid to the mint's mailbox as a bare tuple: the grant stays pending |
| `erx_usb_tests`, the USB domain's silent-device start | the top supervisor's start returns within a second over a silent controller stand-in, the controllers started from the boot script, the input tree's grants served from the streams | an `-eval`-only start left in place: the controllers are not running when the start returns |
| `erx_pcie_sup_tests`, the PCIe domain's start | with a `pci_bus` stand-in that answers `report` only once the test declares the domain ready, the top supervisor's start returns within a second and the enumerator's `report` is answered after the declaration | `report` called from the enumerator's start: the start does not return, the cycle through the domain's own ready report |
| `erx_starter_tests` | with the data grant's mount held, the rows start at their published defaults 10 s after the namespace answer, and the held read's answer then makes the table from the file, stopping a row it disables; with the answer first, a timer that fires after it changes nothing | no bound on the first read: no row starts while the mount is held; the timer not cancelled: the late timer replaces the file's table with the defaults |
| QEMU `pcie` suite | the block, network and console cells boot with each device a virtio-pci function, `/data` mounted and the network up | the network driver started before the agent report's answer is installed: the bring-up finds no `pci` facet |
| QEMU first-boot cell, the `medium_boot` suite | under a boot timeout shorter than the format, the medium's writes throttled, a first boot's listing of `/data` in the system domain, sent once the storage domain runs and while it formats, waits for the format and lists the volume | the mint's answer held until the mount: on a held format the operation fails at the mint core's deadline and the listing answers `eio`; the data window asked for in the holder's start: the storage domain is stopped at the boot timeout at every boot and the listing never lists the volume |

## Order of work

Each step lands with its suites passing.

1. **The pending root and the mint's outcome**, before the virtio-pci
   functions' work lands: the files core (`erx_fs_grant`, `erx_fs`,
   `erx_fs_grants`, `erx_fs_mint`) and every caller of `erx_fs_mint` in
   the same commit, the storage domain's three trees, Bluetooth's
   control tree (`erx_bt_fs` sends its outcome; `mounted/0` goes) and
   USB's input tree (`start_link/4`), so every intermediate commit
   boots; the storage domain's holder and window-ask rule; the start
   table's bound. Tests first.
2. **The agent report, in one commit** of the runtime (`init`, `kernel`,
   `erx_connections`, `erx_dist`'s insertion notice), the domain
   service (`erx_domain_pid`, `erx_domain_srv`, `erx_domain_mints`) and
   every reader of a domain's state and its connections' state, which
   learns `reachable`: the ready report stops naming the agent, init
   stops waiting, and the mint core takes grantees at their agent
   report. Nothing outside the tree speaks the old protocol, so no step
   carries both ([design.md](design.md#compatibility)). The
   `native_domain` suite's lane party, whose domains already log an
   unanswered ready report ([todo-liberx.md](todo-liberx.md)), learns
   the agent's report and its answer in the same commit, since an
   unanswered domain now stops at its boot timeout instead of booting
   on. The network domain then drives a virtio-pci function with no
   change of its own; the `pcie` suite's block, network and console
   cells are the gate.
3. **The deletions, one domain per commit**, each on its own suite:
   a driver's registry wait for `pci`, wherever the virtio-pci work
   carries one, the PCIe domain's `-eval`, the USB domain's, and the
   Bluetooth domain's, whose commit also moves the store's read and the
   window process's ask after their starts.
4. **After 0.2,** the network links' and the SD card's bring-up after
   their start, each with its domain's silent-device test, as
   [todo-drivers.md](todo-drivers.md)'s item describes.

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
  first request runs.
* **A queue of held frames in front of the grant's funnel.** It would
  need its own bound, its own alias check and its own flush rule, each a
  copy of the funnel's, and a flush queued behind its request would run
  work the client was told was cancelled. Holding admitted requests as
  waiting ones reuses all three.
* **A mount run inside the mint, or a link from the mint to its
  preparer.** A rendezvous inside the mint makes the outcome's sender
  find the mount's process, and a link from a short-lived mount process
  promises a lifetime nobody keeps; one message to the mint, and
  supervision for lifetime, serve every tree alike.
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

None. The question that was open, whether a mount or a file request
gets a deadline of its own, is settled: **neither does.** `erx_blk`'s
call timeout, `blk_call_timeout_ms`, 30 s, bounds every block request a
mount sends and answers a silent device's caller `eio`
(`erx_blk.erl:42,135`), and a window answers `eio` for a device process
that is gone or did not answer within it (`erx_blk_window.erl:156-158`,
`287-294`); a failed read or a failed window ask ends the preparer and
the domain, whose grants' end answers every held request `eio`
([Waiting at use](#waiting-at-use)). A fixed mount deadline would
either cut a healthy first-boot format on a slow medium or be minutes
long, and a deadline on every file request would turn a slow medium
into errors that no disk and no stock OTP `file` call gives. A caller
with a shorter deadline of its own leaves by ending the process that
waits. virtio-blk's missing deadline on the device costs the device's
reset, a row of
[design-recovery.md](design-recovery.md#where-design-and-code-disagree),
not an answer to its callers.

## References

* The two reviews behind this design and the question that started them,
  outside the tree: `startup-fable.md`, `startup-astra.md` and
  `startup-review-prompt.md`, of 2026-12-01.
* `otp/erts/preloaded/src/init.erl:1240-1312`, `otp/lib/kernel/src/kernel.erl:46-56`, `:186-197`.
* `erlang/apps/erx/src/erx_connections.erl:146-188`, `:434-457`; `erlang/apps/erx/src/erx_dist.erl:235-245`.
* `erlang/apps/erx_domain/src/erx_domain_pid.erl:193-259`; `erlang/apps/erx_domain/src/erx_domain_srv.erl:1230-1306`.
* `erlang/apps/erx_files/src/erx_fs_mint.erl`, `erx_fs.erl:273-321`.
* `erlang/apps/erx_storage/src/erx_storage_data.erl:100-166`.
* `erlang/apps/erx_bt/src/erx_bt_fs.erl:67-96`, `erx_bt_store.erl:206-220`.
* `erlang/apps/erx_blk/src/erx_blk.erl:42`, `:134-182`; `erx_blk_window.erl:195`, `:342-351`; `erx_blk_service.erl:103-120`, `:138-153`, `:246-250`.
