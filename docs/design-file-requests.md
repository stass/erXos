# File requests: one record, one table, one owner

A file call is a request to whoever owns the file. This document designs
the path of that request for every file in the system, a program's call
and an Erlang process's alike: what the request is, what stands between
the caller and the file's owner, and what each call costs on QEMU under
HVF and on the Raspberry Pi 4. It owns the request path.
[design-files.md](design-files.md) owns the namespace, the meaning of
each file operation and the protocol at the machine's edges,
[design-programs.md](design-programs.md#descriptors-and-files) a
program's descriptors, [design-tmp.md](design-tmp.md) `/tmp`'s tree,
[design-f2fs.md](design-f2fs.md) F2FS,
[design-storage.md](design-storage.md#the-metadata-cache) the block
cache, [design-domains.md](design-domains.md#connections) connections
and [design-fiasco.md](design-fiasco.md) the kernel interface on Fiasco.
How other systems make these calls cheap is surveyed in
[research-fast-file-path.md](research-fast-file-path.md).

The path is designed from what a call needs, and not as a faster way
around the path the code has. Measured, a file call's time is not the
kernel's and not the file's work. It is a chain of Erlang processes for
each call, 9P2000.L exchanged as terms inside the machine, a fid made
and dropped around each path call, a session that speaks that protocol
to its own tree, payloads copied through the session's lanes, and a file
system that drops the data it read ([The problem](#the-problem)). None
of those is something a caller needs, so the design has none of them.

Decisions every reader of this document needs:

* **One record.** Every file request inside the machine is one fixed
  binary record with one fixed reply, generated from one declaration: a
  program's to its session, a domain's to a file's owner, and what an
  Erlang caller's call becomes. It names its file by an open or by
  names and makes nothing it must later drop
  ([The file record](#the-file-record)).
* **One table in each domain.** A runtime's **file core** holds its
  callers' opens and namespace tables and the trees the domain keeps in
  memory, and its **step** takes a record and never waits: it answers,
  or it hands the record to the file's owner
  ([The file core](#the-file-core)).
* **One owner for each tree**, and nothing between the serving
  domain's boundary and the owner: the core itself for `/tmp`, one
  Erlang process for every other tree, F2FS's volume among them. A
  grant is a row of the owner with a number its runtime gives once,
  not a process, and an open is a row, not a fid with a life of its
  own ([Trees](#trees)).
* **One crossing for each protection boundary.** A program's call is
  one kernel IPC call to its session. A file another domain owns is one
  record from the caller's core into a **record lane** to the core of
  the owner's runtime, and one reply back, with no Erlang process
  carrying either ([Crossings](#crossings)).
* **A server keeps what it read.** F2FS keeps file data in its block
  cache, within a share of its own
  ([What a server keeps](#what-a-server-keeps)).
* **Diagnose, then build.** The steps are taken in this order: fewer
  hops, then a missing cache, then a new mechanism, then another
  language. Each further step is built only where the step before it,
  measured, misses a stated **budget** or Linux's costs by far
  ([The budget](#the-budget), [The ladder](#the-ladder)). The first
  three steps are measured and
  land first, in Erlang. The Erlang path they leave stays far above
  Linux's costs, so the end state is decided: a C file core in every
  runtime, the session's answering its programs and the serving
  domain's answering from memory what the tree's owner fills into it,
  joined by record lanes. Erlang keeps policy, recovery and everything
  that decides what a medium holds.
* **9P2000.L is spoken at the machine's edges only**, by the bridge and
  its codec. The bridge keeps an edge's walked fids as opens of their
  nodes that carry no access, as FreeBSD's `O_PATH` descriptors do
  ([The bridge](#the-bridge)).
* **Authority does not move.** A program reaches only its session, a
  path is resolved over the caller's own table at every call, an open
  number is looked up in the caller's own table, a description keeps
  the rights it was opened through, a record reaches a grant only by
  the grant's number among the rows of the domain that sent it, and a
  record at a file gate is stepped only for the image incarnation the
  gate was made for ([Security](#security)).

## The problem

On a Raspberry Pi 4 a `stat` of a file in `/tmp` takes 379 us where
Linux on the same board takes 1.7 us, and a copy of 16 MiB takes 291 ms
where Linux takes 27 ms. A file on `/data` costs 2.5 to 16 times what
the same call costs on `/tmp`. A command that looks at a few hundred
files is visibly slow.

### The measurements

Every record below is in the history repository, `~/erxos-history`, at
commit `78e0a03`.

**The board, `/tmp`.** Raspberry Pi 4 (4 GB), its CPU clock fixed at
1.5 GHz (`force_turbo=1`), `tools/erx bench posix`, p50 of each row,
the files in `/tmp`, which is memory on both systems. erXos is master
`cd76e60da` on Fiasco, built with Homebrew clang 23.1.3 at the landing
profile, trace rings off, 4 CPUs, one boot
(`bench/pi4-4gb-2026-12-06-session/`). Linux is the vendor kernel
6.18.50-v8+ with the same program linked statically against Alpine's
musl 1.2.6, `performance` governor
(`bench/pi4-4gb-2026-12-05-session/`).

| Call | erXos | Linux | Ratio |
| --- | --- | --- | --- |
| `stat` | 379.2 us | 1.74 us | 218 |
| `open` | 402.9 us | 2.15 us | 188 |
| `close` | 213.3 us | 1.04 us | 206 |
| `fstat` | 180.1 us | 0.85 us | 211 |
| `read`, 4 KiB | 168.3 us | 2.00 us | 84 |
| `write`, 4 KiB | 173.0 us | 2.11 us | 82 |
| `read`, 64 KiB | 267.8 us | 23.4 us | 11.5 |
| `write`, 64 KiB | 286.8 us | 15.2 us | 18.8 |
| 16 MiB read in 64 KiB calls | 117.7 ms | 8.42 ms | 14.0 |
| 16 MiB written in 64 KiB calls | 117.7 ms | 11.23 ms | 10.5 |
| 16 MiB copied in 64 KiB calls | 291.3 ms | 27.0 ms | 10.8 |
| 1,000 files created and unlinked | 1,320 ms | no row | |
| a directory of 1,000 entries read | 24.58 ms | no row | |

**The kernel is not the cost.** p50, one CPU for both threads, on the
board (`bench/pi4-4gb-2026-12-05-session/`, erXos `d602ae50c`) and
under HVF (`bench/2026-12-04-doorbell/`, erXos `ec2c2a80a` with that
record's own change):

| Kernel operation | The board | HVF |
| --- | --- | --- |
| a call to the root service from another space, and its reply (`nullcall.root-cross-space`) | 1.61 us | 0.25 us |
| the same call from a thread on another CPU | 8.06 us | 17.3 us |
| a wake of a thread (`wake.wake-same-cpu`) | 1.06 us | 0.17 us |
| a doorbell rung until its group's executor takes it (`wake.trigger-take`) | 2.39 us | 0.33 us |

Linux's round trip over a pair of pipes between two processes on the
board is 12.3 us and its wake of a thread 15.7 us. L4Re's own call
between two tasks on that board is 1.06 us (a mean;
`bench/pi4-4gb-2026-12-05-l4re/`).

**Where a `stat` of `/tmp` spends its time.** QEMU 11.1.3 `virt` under
HVF, one CPU, on an Apple M3 Max (Mac15,9), Homebrew clang 23.1.3,
landing profile, `erx.trace=0`, master `f3ebe9d96`; 11,001 stats
stamped along their path, means
(`bench-investigations/2026-12-05-stat-cost/`). The legs sum to 45.1 us
with the stamps in place; the unstamped p50 is 41.8 us.

| Leg | us |
| --- | --- |
| the program's encode, the lane, the doorbell, the session's wake, the port's input task, the funnel, the decode, to the handler | 2.5 |
| the handler's step and the path call's process | 6.4 |
| the resolution of the path | 3.8 |
| one exchange with `/tmp`'s grant: `walk`, `getattr`, `clunk` | 20.6 |
| the answer to the handler, its step and the reply's encoding | 7.1 |
| the session's tail and park, the program's executor, the requester | 4.8 |

**The same requests answered in C.** A throwaway change in which the
port driver's input task answers a request itself, with no Erlang
process on the path, against the unchanged tree; same host, QEMU and
profile, master `bc6c9c44d`, p50 of 10,000
(`bench-investigations/2026-12-05-c-answer/`). `probe` is the
protocol's emptiest request, `kill(getpid(), 0)`.

| Request | Through Erlang | Answered in C |
| --- | --- | --- |
| `probe` | 6.7 us | 3.8 us |
| `pread`, 4 KiB | 12.6 us | 4.0 us |
| `fstat` | 15.1 us | 5.4 us |
| `stat` | 42.5 us | 5.4 us |

The change answers from a buffer made once, with no bounds check and no
lookup, so its figures are a lower bound on that transport and not the
cost of a checked answer. Two facts follow from it. In this record the
emptiest request through one Erlang process, the handler, costs 6.7 us,
2.9 us above the same request answered in C; that is one path measured
once, not a floor for every path through Erlang. And even with every
Erlang process gone a request on the
channel costs 3.8 us, whose largest leg, 1.95 us, comes after the reply
is written: the session's scheduler ends its port task, finds nothing
to run, prepares to sleep and parks, and only then does the kernel
return to the program ([The scheduler's leg](#the-schedulers-leg)). The
record's difference of 0.2 us between a 4 KiB `pread` and the `probe`
is within its variation between runs and measures no copy.

**A file on another domain's server.** The same host, QEMU and profile,
master `cd76e60da` with a throwaway change that stamps the path; the
development release medium as a virtio-blk disk, its 128 MiB data
partition formatted with F2FS at boot and served at `/data` by the
storage domain; p50 of 10,000, `/tmp` and `/data` in one boot
(`bench-investigations/2026-12-05-data-legs/`). This record's `/tmp`
rows stand above the stat-cost record's, and it does not explain the
difference.

| Call | `/tmp` | `/data` | `/data` over `/tmp` |
| --- | --- | --- | --- |
| `fstat` | 16.2 us | 67.0 us | 4.1 |
| `stat` | 49.0 us | 170.0 us | 3.5 |
| `open` | 43.0 us | 172.0 us | 4.0 |
| `close` | 21.2 us | 53.6 us | 2.5 |
| `read`, 4 KiB | 13.6 us | 155.3 us | 11.4 |
| `write`, 4 KiB | 18.2 us | 172.0 us | 9.5 |
| `read`, 64 KiB | 20.6 us | 337.3 us | 16.4 |
| `write`, 64 KiB | 71.0 us | 434.6 us | 6.1 |
| 16 MiB read in 64 KiB calls | 8.5 ms | 101.7 ms | 12.0 |
| 16 MiB copied in 64 KiB calls | 40.1 ms | 510.6 ms | 12.7 |

The legs of a `stat` and of a 4 KiB `read` on `/data`, stamped means in
us; a stamped `stat` is 191.3 and a stamped `read` 138.0:

| Leg | `stat` | `read`, 4 KiB |
| --- | --- | --- |
| the session: the program's way in, the handler, a process, the resolution, the client, the answer and the reply | 41.6 | 25.6 |
| the connection, out and back | 32.3 | 17.8 |
| the storage domain | 117.5 | 94.6 |
| of it, the volume's own step | 44.1 | 24.9 |
| of it, the device read | 0 | 45.6 |
| of it, the call from the grant to the volume's process and back | 35.9 | 18.4 |
| of it, the grant: decode, fids, reply checks, sends, and the time between frames | 37.5 | 5.7 |

A `stat` is three frames to the grant (`walk`, `getattr`, `clunk`) and
two calls from the grant to the volume. A 4 KiB `read` reads the device
on every call, because F2FS keeps a file's data only until its cache's
next trim (`erx_blk_cache`: a kind is "metadata, kept past a trim, or
step, kept only until the next trim, as a file's data is"). The read's
bytes are copied four times: from the device into the window's binary,
into the storage domain's lane, out of the lane in the session, and
into the program's data area.

Four facts follow.

1. On `/data` the connection is not the largest cost: 17 % of a `stat`
   and 13 % of a `read`. The storage domain is: 61 % and 69 %, all of
   it Erlang for the `stat`, and Erlang and the device read for the
   `read`.
2. A device read on every call is a third of a `read`.
3. The call from the grant to the volume costs 18 us each time it is
   made.
4. The session's part, which is what a core in the session replaces,
   is under a quarter of a call on `/data`. A design that speeds up
   only the session leaves `/data` at three quarters of its cost.

**The board runs these paths 6 to 14 times slower than HVF, by kind.**
Every file row on the board, each an Erlang path today, is 10 to 14
times its HVF p50, while rows that are only kernel and C are 6 to 8
times. Neither ratio is a conversion: a figure for the board is a
board measurement, and a figure scaled from HVF is labelled an
inference. No record measures `/data` on the board, whose card was not
attached in the session above. By the Erlang ratio a `stat` there is
about 1.3 ms and a 4 KiB `read` about 2 ms, an inference, and more
where the card reads slower than virtio.

### What the time is spent on

The records separate five causes. Each is named with where it is seen
alone, so that none is fixed by a change aimed at another.

| Cause | Where it is seen alone | Measured under HVF |
| --- | --- | --- |
| **Processes on the path.** A call passes the handler, a path call's or a description's process, and at a server the grant and the volume | `/tmp`, a tree in memory with nothing to cache; and a `stat` on `/data`, which reads no block from the device | all of a `/tmp` call but its work: of a `stat`'s 45.1 us the grant's three steps are 14.1, and the tree's own lookup and attributes a part of those. Of a `/data` `stat`'s 191.3 us, 147 are the session, the connection, the grant and the two calls from the grant to the volume |
| **The term exchange and a fid's life.** Each request is a term to a fresh alias with a monitor, and a path call walks into a fid and clunks it | the stamped shares of a `stat`'s exchange | the `walk` 7.4 us and the `clunk` 3.7 us around a `getattr` of 3.0, and about 9 for the client's aliases, monitor, sends and reply checks; between two domains a frame out and its reply back are 17.8 us for a `read` |
| **The session speaks the protocol to its own tree** | `/tmp`: the grant is in the caller's own domain | the whole 20.6 us exchange of a `/tmp` `stat` |
| **No data cache at the server** | a 4 KiB `read` on `/data`, which reads the device at every call | 45.6 us of 138.0 |
| **The file system's own step with every block in memory** | the volume's step in a `/data` `stat` and `read` | 44.1 us for a `stat`'s walk of one name and its `getattr`; 24.9 us for a 4 KiB `read` beside its device read |

Two things follow. First, most of the time is the path and not a
missing cache: a `/tmp` call has nothing to cache, and a `/data` `stat`
is 77 % path with every block it needs in memory. Only a `/data` read
lacks a cache, a third of it. Second, the path's cost is not the cost
of Erlang: every figure above is the path the code has, and the next
section measures how much of it Erlang without the extra processes
keeps.

### What the first steps measured

Three throwaway changes take the first three steps of
[the ladder](#the-ladder) and are measured apart and together. Same
host, QEMU and profile as above, 1 CPU, p50 of 10,000 calls; erXos
master `318133a24` with the changes for the lean path and the data
cache, and master `284e0ee2a` against branch `files-by-names` for the
request by names (history repository, commits `cc417b5` and
`7bafdc2`: `bench-investigations/2026-12-06-lean-erlang/`,
`2026-12-06-f2fs-data-cache/` and `2026-12-06-by-names/`).

* **The request by names** ([Requests by names, and stdio's
  buffer](#requests-by-names-and-stdios-buffer)) makes a path call
  one request with no fid. Measured alone, a `stat` falls from 42.1 to
  36.8 us on `/tmp` and from 160.6 to 130.0 us on `/data`; `open`,
  `close`, `fstat` and the data rows do not move. One boot each, so
  about 1 us is noise.
* **The lean Erlang path** (A) has the session's handler answer
  `stat`, `fstat` and `pread` itself: it matches the path against the
  program's table and sends one small tuple to the process that holds
  the data, `/tmp`'s grant in the session or F2FS's volume process in
  the storage domain, which steps its tree and answers. No path call's
  process, no description's, no grant's on `/data`, no 9P2000.L
  exchange, no fid. `open` and `close` are untouched.
* **The data cache** (B) is one line: a data block enters F2FS's block
  cache as the kind that is kept past a trim, within the cache's one
  4 MiB share, least recently used first.

| Row | Base | A | C answer | B | A and B |
| --- | --- | --- | --- | --- | --- |
| `/tmp` `stat` | 42.5 us | 12.5 us | 5.4 us | does not move | |
| `/tmp` `fstat` | 15.3 us | 9.9 us | 5.4 us | does not move | |
| `/tmp` `read`, 4 KiB | 13.2 us | 9.3 us | 4.0 us | does not move | |
| `/data` `stat` | 153 us | 74 us | | 153 us | 72 us |
| `/data` `fstat` | 61 us | 39 us | | 61 us | 38 us |
| `/data` `read`, 4 KiB, of a block read before | 110 us | 89 us | | 62 to 66 us | 39 us |
| `/data` `read`, 64 KiB, of blocks read before | 257 us | 257 us | | 101 to 106 us | 79 us |
| `/data` `read`, 4 KiB, of a block never read | 149 us | 145 us | | 166 us | 127 us |

The C answer column is the earlier record's
(`2026-12-05-c-answer/`), on master `bc6c9c44d`. A `/data` 4 KiB read
moved by 26 us between two boots of one tree, with and without A,
which is the device read's time, so each comparison is within one
pair of boots.

What the records establish, and what they do not:

1. **On `/tmp` the extra processes are most of a call, and Erlang
   removes them.** A takes 30 us off a `stat`, 5.4 off an `fstat` and
   3.9 off a 4 KiB `read`. A changes several things at once (the
   processes, the term exchange, the fid, and who answers), so it
   credits none of them alone. The request by names credits the fid's
   life alone with 5.3 us of a `/tmp` `stat` and 30.6 of a `/data`
   one, below the 10 to 13 and 40 to 60 us this design estimated from
   the stamps. The rest of A's gain, the processes and the term
   exchange together, is an inference by difference across two
   records, about 25 us of a `/tmp` `stat`, until rung 3 is measured
   on top of rung 1.
2. **Lean Erlang's `fstat` costs 9.1 us** (a stamped mean): 5.8 us the
   transport from the program to the handler and back, 1.6 us the hop
   to the grant's process that holds the tree, 1.2 us the reply's
   encoding and send, 0.5 us the handler's matching. Against C's
   3.8 us for the emptiest request on the same channel, about 2 us of
   the transport is the Erlang side of the port: the driver's message
   to the handler, its scheduling, and the call back into the port.
   The tuple A sends is not where the time is: the reply's encoding is
   1.2 us. So the binary record of this design is justified by one
   grammar for C and Erlang, and no gain in time is claimed for it.
3. **The missing cache is a device read at every read.** B takes 44
   to 74 us off a 4 KiB read of a block read before and 155 us off a
   64 KiB read, and moves no metadata row, whose blocks were already
   kept. It makes a read of a block never read before 17 us dearer
   (149 to 166): the cache's insert, ordering and eviction of a block
   on every miss.
4. **The two causes add.** A warm 4 KiB `/data` read of 110 us is
   about 47 us of device read (B), 21 to 24 us of Erlang processes in
   the session and the grant (A), and 39 us neither removes: 7 us the
   transport from the program to the session, about 30 us the round
   trip from the session to the volume's process in the storage domain
   with the volume's step, and 1 to 2 us the reply. Those 30 us are
   not split into the connection, the volume's process and its step;
   [package 0](plan.md#order-of-work-file-requests) splits them.

The lean path is a prototype and not rung 3: its handler answers,
which no design has it do, and it leaves `open` and `close` on the old
path. It measures what an Erlang path with one process in each domain
costs on today's transports, which is what every C part of this design
answers to ([The ladder](#the-ladder)).

### The least a call needs

A file call needs one entry into whatever protects the file from the
caller, the lookup, and one copy of its bytes. Linux pays a system call
and a copy between its page cache and the caller. erXos's programs are
protected from their session by a space, so for a file the session
holds the least is one call to a thread of the session and one copy:
for the call, 0.25 us under HVF and 1.61 us on the board, if it costs
what the root service's null call, the nearest call measured, costs.
A file another domain holds is behind a second protection boundary, so
its least is two crossings, each a call or a pair of wakes.

### The budget

A budget says what a call may cost on the board, and a part of this
design that costs mechanism or C is built only where the cheaper form,
measured, is over it. A call's cost is of three kinds, and only the
first has a budget:

| Kind | Calls | Goal on the board, p50 | Linux on the board | Today on the board |
| --- | --- | --- | --- | --- |
| **Resident latency**, a file the caller's session holds | `stat`, `open`, `fstat`, `close`, and a `read` or a `write` of 4 KiB, of a file in `/tmp` | 10 us | 0.85 to 2.15 us | 168 to 403 us |
| the same, 64 KiB | a `read` or a `write` of 64 KiB in `/tmp` | Linux's row and 30 us | 23.4 and 15.2 us | 268 and 287 us |
| **Resident latency**, a file another domain holds | `stat`, `open`, `fstat`, `close`, and a `read` of 4 KiB, of a file whose names, attributes and blocks are in memory at its owner | 30 us | 0.85 to 2.15 us | not measured; 1.3 to 2 ms by inference |
| **Changes that wait for a device** | a write, a create, an unlink, a rename and an `fsync` on F2FS | none: the volume answers after the device's write ([design-f2fs.md](design-f2fs.md#what-is-durable-when)), and a resident file does not remove that | | not measured |
| **The owner's own time** | the CPU an owner spends on each record, whoever waits for it | none: reported beside each latency row | | not measured |

The goals are about five times Linux's dearest small call for a file
the session holds and about fourteen times for a file behind a second
boundary.
At them a command that visits 1,000 files with a `stat`, an `open`, a
`read` and a `close` takes 40 ms on `/tmp` and 120 ms on `/data`, where
it takes 1.2 s on `/tmp` today and 7 ms on Linux. A change that waits
for the device is reported split into the volume's step and the
device's write, and a decision about it, such as buffered writes,
belongs to F2FS ([Alternatives considered](#alternatives-considered)).

The goals are provisional, for the resident calls the table names, and
are the board's: no HVF figure is derived from them. A goal is no gate
on a release and no reason for C by itself; the C cores are decided on
the measured distance of the Erlang path from Linux's costs
([The ladder](#the-ladder)), and the goals say how far each step has
come. HVF runs measure the steps during development; a conclusion
drawn from HVF holds only where it holds under both ratios between the
board and HVF that the records show, 10 to 14 for Erlang paths and 6 to
8 for kernel and C, and a claim that the board meets a goal is a board
measurement. Durable writes, tails (the
p99 beside every p50) and calls that contend for one owner or one lock
are measured and reported apart, with no goal.

### What other systems do

[research-fast-file-path.md](research-fast-file-path.md) has the
survey. Three of its points shape this design.

* **The open file's state lives at one place.** In QNX an `open`
  returns a descriptor "which is used to direct all further I/O
  requests to that resource manager", and the open control block
  "is contained within the resource manager", where "the filesystem
  keeps the current seek point"; descriptors made by `dup` and those
  a child inherits "refer to the same OCB" (QNX SDP 8.0, System
  Architecture, "File descriptor namespace" and "Open control
  blocks"; [References](#references)).
* **A file system in user mode is fast where a cache stands in front
  of it.** FreeBSD's `fusefs` keeps each file's attributes and names
  in the kernel with a validity the file system's server sets, and its
  data in the buffer cache, write-through by default or written back
  later (`vfs.fusefs.data_cache_mode`), so a `stat` within the
  validity "costs no message at all" (section 2.6 of the survey). Its
  cache needs timeouts and pushed invalidations because the server can
  change a file behind it. The survey also places a stored file's data
  cache at its server: "data caching there is the file system's page
  cache, which is in the system's server, not in the program" (section
  3.3).
* **A stream's buffer is the file's block size.** FreeBSD's stdio
  sizes a stream's buffer from `st_blksize` at its first read or write
  (`lib/libc/stdio/makebuf.c`, `__swhatbuf` and `__smakebuf`), so a
  pass over a file costs one read per block, not one per kilobyte.

## The construction

A file request is a fixed **record**. The caller's domain has one
**file core**, which holds the caller's opens and its namespace table,
resolves its paths, and answers a record itself when the file is of a
tree the core holds or for what a tree's owner has filled into it.
Every other tree has one **owner**, an Erlang process of some runtime;
a record for it goes to that runtime's core, over a record lane when
the runtime is another domain's, and the core answers it from what the
owner filled or hands it to the owner and takes one reply. The owner
is the one writer of its tree and of everything it fills into its
core. Nothing else is on the path: no process for an open, none for a
path call, none for a grant, none carrying a record between domains,
no term exchange and no fid.

```text
 program (a sub-space)      session (ERTS)                  storage domain (ERTS)
 +-----------------+ call  +-------------------------+      +-------------------------+
 | read(fd,buf,n)  |------>| file thread:            |      | file thread:            |
 | liberx: one     |<------|  wait, step, reply      |      |  take records, step,    |
 |  record         | reply |        |                |      |  write replies          |
 |                 |       | file core (one lock)    |record|        |                |
 | a record that   |       |  callers: images and    | lane | file core (one lock)    |
 |  waits: its     |       |   the runtime's Erlang  |=====>|  clients' grants, opens |
 |  reply comes in |       |  opens, descriptions,   |<=====|  and records; what the  |
 |  the request's  |       |  namespace tables,      |record|  owner filled: nodes,   |
 |  reply cell     |       |  the resolver,          | lane |  names, pages           |
 +-----------------+       |  /tmp's nodes and pages |      |    | a miss, a change   |
    ^ data area:           +-------------------------+      |    v   ^ fills, reports |
    | 64 KiB slots and        ^ file:read_file/1, by        | the tree's owner, F2FS's|
    +-- reply cells,          | prim_file's NIF: a step     |  volume: one Erlang     |
        mapped by both        Erlang processes of the       |  process; the block     |
                              session                       |  cache; the medium      |
                                                            +-------------------------+
```

`/tmp` is the left half alone: the session's core holds the tree, so
the step answers.

### The file record

A record holds an operation from a closed set, the operation's
arguments as plain fields (an offset, a count, flags, a mode) and the
file it is for, named one of three ways:

* by **an open**, a number the record's receiver gave its sender;
* by **a path**, in a record's **caller's form**, which a program
  writes, and an Erlang caller when it names a path: where the path
  starts, the caller's working directory or an open of its table, and
  the path's text. The core resolves it over the caller's table
  ([One resolver](#one-resolver)). A path with no text
  names where it starts, as FreeBSD's `AT_EMPTY_PATH` does (`namei` in
  `sys/kern/vfs_lookup.c` of FreeBSD 15.1, lines 712-721, answers
  `ENOENT` for an empty path unless the call asked for it), so a call
  on an open, an `fstat` or an `fchmod`, is a path with no text from
  that open, and `liberx` answers `ENOENT` itself for an empty path
  the program gave without `AT_EMPTY_PATH`;
* by **a place**, in a record's **owner's form**, which an owner
  reads: where a walk starts, either the root of one of the sending
  domain's grants, named by the grant's number, or an open of the
  sending domain's, and at most 16 plain names walked from there.

A path and a place each say whether a link at their end is followed
([The record's binary form](#the-records-binary-form)).

A path names the file itself; a record in the owner's form that makes,
removes or renames a name names the directory by its place and the
name apart, in its `name` and `to_name` fields, which the core takes
off the end of the caller's path as FreeBSD's `namei` takes the last
name of a lookup that creates or deletes. This difference and the few
others between the two forms are marked in `abi/protocols/file.txt`
([The record's binary form](#the-records-binary-form)).

A reply holds a status and the fields its record's reply lines
declare. The status is 0, an errno, or one of three statuses that are
not errors: `wait`, from a core to a program whose record went to its
owner; `held`, from an owner to the record's sender
([Admission](#admission)); and `walked`, from an owner to a record
whose walk stopped short, below. Attributes are one fixed layout with
a mask of the fields the owner gave. A record holds no address: the
fields whose size varies, a path, a place's names, a name, a link's
text, a write's bytes, and in a reply a read's bytes, a directory's
entries and the qids, lie in the record's slot, the 64 KiB that
travels with it ([The record's binary form](#the-records-binary-form)).

**A walk that stops short** answers `walked` with the place field it
stopped in, the count of names it walked, what it met there, `link`
or an errno, and the qids of the names walked and, at a link, the
link's. A walk answers `walked` with an errno only past its first
name, and at its first name it answers the errno alone, which is what 9P2000.L's
`Rwalk` needs: a walk whose first name fails is an error, and one that
fails later answers the qids of the names it walked (`walk(5)` of Plan
9, lines 96-109). The core's resolver goes on from a link and answers
a caller the errno of any other stop.

**The extended attributes' size.** `getxattr` and `listxattr` answer,
beside at most `count` bytes of the value or the list, its whole size.
A record with a count of 0 asks for the size alone, as FreeBSD's
`extattr_get_file` and `extattr_list_file` with no buffer answer the
size and with one consume it as `read` does
(`lib/libsys/extattr_get_file.2` of FreeBSD 15.1.0, lines 100-122), and
9P2000.L's `xattrwalk` takes its size from the same record.

**A reply that reaches or makes a node carries the qid the tree
answered for it.** A qid is 9P2000.L's: a type, a version and a path,
13 bytes packed as `abi/protocols/9p.txt` packs one, and the owner
already has it from the tree's `walk`, `make` and `getattr`
([design-files.md](design-files.md#identity-and-version)). So no
caller asks the owner again for what the owner held a moment before:

* every `open` replies `{ok, Open, Qids}`: the qid of each node its
  walk reached, in order, so the last is the opened node's, or, for an
  open with no names, the qid of the node it starts at;
* a record whose walk stops short of its names, as below, replies with
  the same list: the qid of each name it walked and, when it stopped
  at a link, the link's last;
* `mkdir` and `symlink` reply `{ok, Qid}`, the made node's, and a
  `mkdir` with `hold` `{ok, Open, Qid}`, as below;
* `getattr`'s attributes carry the node's qid in place of its inode
  number, whose value is the qid's path, and its `data_version`, with
  that field's bit in the mask when the tree gave it.

In the binary form the qids of an `open` and of a stopped walk are a
list, and lie in the slot, 13 bytes each and at most 16; a `mkdir`'s
and a `symlink`'s qid, and `getattr`'s, are fixed fields of the reply.
An `open` on a path, which may cross links and several owners,
answers one qid, the opened node's; an `open` on a place answers its
list. The bridge, which names places, needs the list for its replies
([The bridge](#the-bridge)); every other caller takes what it needs, a
program's `stat` its inode number from the qid's path.

A record makes nothing its sender must later drop. An operation on a
place walks the names and runs in one request of its owner; when the
walk stops at a link or short of its names, the operation has not run,
the reply says how many names were walked and what was met, with their
qids, and the caller's resolver goes on from there. Only `open`, and a
`mkdir` with `hold`, make anything, an open, which `close` ends.

**A `mkdir` with `hold` answers an open of the directory it made.** Its
reply is `{ok, Open, Qid}`: an open with no access of the made
directory, held as any open with no access is (below), and the
directory's qid. The owner makes the directory and its open in one
request, or neither: a grant whose opens are spent refuses the `mkdir`
`EMFILE` before it makes anything, and when the tree's `hold` of the node
its `make` has just answered fails, the owner unlinks that node again
before it answers the failure. So a caller
that needs the directory walks its name no second time, no process can
remove the name and make another under it between the two, and no
directory is made that its caller cannot hold. The window system's
client needs that: a window lives while an open of its directory holds
it, so a window made with no open would outlive its client
([design-display.md](design-display.md#the-window-tree)). It costs one
record, which makes the directory and its open; a `mkdir` and an `open`
of its name would be two. A caller that does not want the open would
close it, one more record and one more round, so a `mkdir` holds only
when its record says `hold`: the window system's client is the one
caller that does, and a program's `mkdir`, the bridge's `Tmkdir` and an
Erlang caller's `file:make_dir/1` send `mkdir` without it and get
`{ok, Qid}`. The open counts against the grant's opens, and the sender
keeps it as its caller's and closes it at the caller's end as it does
an `open`'s, as [Crossings](#crossings) states.

An `open` takes an access mode: read, write, both, or **none**. An open
with no access holds its node and nothing else, as FreeBSD's `O_PATH`
descriptor does (`open(2)` of FreeBSD 15.1.0: such a descriptor serves
`fstat` and the `*at` calls, and `read` and the calls that work on the
file are not allowed): the owner calls its tree's `hold` in place of
`open`, which takes the node's hold and does nothing else
([Trees](#trees)), so the open has none of an ordinary open's effects,
and a read, a write or a `readdir` through it answers `EBADF`. It
serves `getattr`, `setattr` by node, `readlink`, the extended
attributes, a place's start, an `open` with no names, which opens the
node it holds with an access mode, as FreeBSD's `openat` with an empty
path and `O_EMPTY_PATH` does, and the two records below that act on
the name it was walked to. The bridge, the Erlang client's walk of a
path longer than one record carries, and the window system's client,
through a `mkdir` with `hold`, are its users ([The bridge](#the-bridge),
[design-display.md](design-display.md#the-window-tree)); a program is
not offered it.

**An open with no access whose place does not follow its last link,
and whose last name is a link, opens the link itself**, as FreeBSD's
`open` with `O_PATH` and `O_NOFOLLOW` does: `O_NOFOLLOW` takes
`FOLLOW` off the lookup (`open2nameif` in `sys/kern/vfs_vnops.c`,
lines 211-212, FreeBSD 15.1.0), and `vn_open_vnode` opens a link only
with `O_PATH` and answers `EMLINK` otherwise (lines 444-446). A link
met before the last name still stops the walk, since a walk never
follows a link. The open holds the link as it holds any node: a
`readlink` from it answers its text, and a `getattr` whose place does
not follow its attributes and its qid, whose type marks a link, and
`remove` and `rename_open` act on it. An `open` with an access mode
whose place does not follow answers `EMLINK` at a link, whether its
last name or, with no names, its start, as `vn_open_vnode` answers an
open of a link without `O_PATH`, so nothing opens a link's node for
reading or writing. FreeBSD answers `EMLINK` where POSIX says `ELOOP`,
to tell a refused last link from a walk through too many links
(`open.2` of FreeBSD 15.1.0, its STANDARDS section); erXos follows
FreeBSD, as
[design-files.md](design-files.md#compatibility-and-migration) does
for `O_NOFOLLOW`. So a 9P2000.L walk to a link, which the bridge
sends with places that do not follow, makes a fid that names the link,
as the protocol's clients expect, and `readlink` on that fid reads it.

The operations are the file operations of POSIX's calls: `open`, which
also creates, `close`, `read` and `write` at an offset, `getattr` and
`setattr`, which carries a truncation, `readdir`, `mkdir`, `unlink`,
`rename`, `link`, `symlink`, `readlink`, `statfs`, `fsync`, the
extended attributes, `lock` and `getlock`; the two records from an
open with no access that 9P2000.L's fids need; and `cancel`, which
acts on a lock that waits for its holder and on a read or a write a
tree's keeper holds ([Trees](#trees)), and on nothing else. From
another domain the sender cancels only a record on a wait entry
([Admission](#admission)), so a cancel names a tag of that pool,
and from the owner's own domain it names the caller's reference
([Crossings](#crossings)). The
owner hands the cancel to the record's keeper, the lock table for a
lock, which answers the record at once with `EINTR` if nothing of it
has begun, or with what it did if it had begun or had already taken
what it answers with ([design-files.md](design-files.md#flush)). That
answer is the record's own reply, and it alone frees the record's
entry. A cancel of any other record, one answered or being answered
within its owner's step, does nothing. A cancel takes no entry and
has no reply of its own.

* **`remove`** names an open with no access and nothing else. It
  unlinks the node the open holds by the name the open was walked to
  and ends the open, as 9P2000.L's `remove` does for a fid.
* **`rename_open`** names an open with no access, a place and a new
  name, its fields `open`, `to` and `to_name`, the last two as
  `rename`'s destination is named, and it changes names. It moves the node the
  open holds from the name the open was walked to into the place's
  directory under the new name, as 9P2000.L's `rename` does for a fid,
  and keeps the open, which records its new directory and name.

Each acts only while the name the open was walked to, in the directory
it was walked in, still names the open's node, and answers `ENOENT`
otherwise with nothing changed, so it never removes or moves another
file. The tree makes that check and the change in one callback
([design-files.md](design-files.md#serving-the-erx_fs-behaviour)), so
no other change to the tree comes between them. The open does not hold
its directory: a directory removed since the walk names nothing, and
a directory's node that a tree has reused for another directory does
not name the open's node under the walked name, so both answer `ENOENT`
and neither reaches another file. Each answers `EBADF` from an open with an access
mode, which has no walked name to act on. From an open with no access
made at a grant's root, which was walked by no name, `remove` answers
`EBUSY`, as FreeBSD's `unlink` and `rmdir` answer for the root of a
mounted file system (`kern_funlinkat_ex` and `kern_frmdirat` in
`sys/kern/vfs_syscalls.c` of FreeBSD 15.1, [References](#references)),
and `rename_open` answers `EXDEV`, as a `rename` of a top answers
([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)). `rename_open`
is a record of its own, as `remove` is beside `unlink`, so each record
names its file one way: `rename` by a place and a name, `rename_open`
by an open.

A read, a write or a `readdir` at the description's offset is the
caller's core's, which keeps the offset
([Descriptions](#descriptions)), so an owner sees positioned reads and
writes only. A caller's record asks for the description's offset with
the offset `here`, as FreeBSD's `read` hands `dofileread` the offset
-1 where `pread` hands it its own (`sys/kern/sys_generic.c` of
FreeBSD 15.1.0, lines 290 and 335). Five records are a caller's
alone, since the core answers each from its own state: `seek`, an
`lseek` of a description, which goes to the owner only for the end, as
a `getattr`; `chdir`, which resolves a path to the caller's working
directory and answers its text; `access`, which the core answers
from the entry's rights and the file's attributes; and `getfl` and
`setfl`, which read and set a description's status flags
([The record's binary form](#the-records-binary-form)).

The operations and the layouts are declared once, in
`abi/protocols/file.txt`, which takes the place of the `file` and
`local` cases of the program protocol and of 9P2000.L's term profile
inside the machine; `abi/protocols/9p.txt` keeps what the codec at the edges
needs. Each operation is marked with what it may change, `changes`
with `bytes`, `size`, `names` or `attrs`, each optionally under a
condition on a field, or `changes nothing`, and from these marks the
generator derives `writes/1`, the records a read-only grant refuses;
a lock that may wait is marked `waits`, from which it derives
`pool/1`, and a read or a write a keeper may hold `holds`
([Admission](#admission)). The generator derives a record's binary
form in both its forms, its C structures, offsets and sizes, the C
decoder with its bounds and the writers, and the Erlang codec
([The record's binary form](#the-records-binary-form)). So one
declaration is the grammar on every side, and no hand-written decoder
reads a record. While records travel between Erlang processes as
terms, at rung 3 of [the ladder](#the-ladder), the same declaration
is emitted as a term grammar of the records of either form,
`erx_file_grammar`, by `tools/lib/erx/abi_emit_record_grammar.rb`: an
owner decodes each request with it in the owner's form, and the
sender holds each reply to its entry as a core does ([Waiting](#waiting)). Rung 3's second change
puts the binary form in the messages in place of the terms, so no
second grammar is ever written. It also declares the
protocol's one bound on records between domains, `file_records`, 16:
the records one domain may have in flight at another on its work
entries, and the locks it may have waiting there on its wait entries,
which the client's two pools, the owner's rows and a record lane's
ring all take from it ([Admission](#admission)).

### The record's binary form

A record travels as bytes wherever no Erlang term can carry it: from
a program to its session's core through the file gate, from a core to
an owner of another domain through a record lane, and, from rung 3's
second change on, in the messages that carry records between domains.
One construction serves them all.

**How others carry names beside a fixed message.** FreeBSD copies a
system call's path into a kernel buffer once, with `copyinstr` into a
buffer of the `namei` zone (`sys/kern/vfs_lookup.c` of FreeBSD 15.1,
lines 466-473), and every later step reads that copy. FreeBSD's FUSE
client sends a fixed structure followed by names, each ended by a NUL,
as a symlink's name and its target follow each other
(`sys/fs/fuse/fuse_vnops.c`, lines 2512-2517), so its reader finds
where a name ends by scanning for it. FIDL lays a message out as one
fixed primary object followed by out-of-line objects in traversal
order, each aligned to 8 bytes; a string or a vector holds its count
in place and its bytes out of line; a writer fills every padding byte
with zeros and a reader refuses one that is not; and a union's ordinal
0 is invalid (FIDL's wire format, [References](#references)).
9P2000.L packs a text as its length and its bytes and a list as its
count and its elements, in field order (`abi/protocols/9p.txt`, lines
45-50). An L4 message is the caller's message registers, at most 63
words, 504 bytes, on Fiasco and in erXos's kernel interface
(`abi/erx_abi.txt`, `msg_words` and `utcb_bytes_max`, lines 79 and
88), which the kernel copies from the caller's UTCB into the
receiver's; a path of 4,096 bytes and 16 names of 255 do not fit, and
bulk bytes go through memory both sides map, as a program's data area
is. erXos takes FIDL's and 9P2000.L's order, the fixed part first and
the varying parts after it in field order, FIDL's zero padding and
invalid zero, and FreeBSD's one copy.

**A record is a head and a tail.** The **head** is a fixed structure
for each operation. Its first word is the operation's number, a
`u16`, and the record's version, a `u16` (below); then come every field
whose size is fixed, in declaration order, and for each field whose
size varies, a text or a list, the count of its bytes. The **tail** is
the bytes of the varying fields, in the same order, one after another
from the first byte of the record's **slot**. The slot is the 64 KiB
that travels with the record: a program's data slot, the payload slot
of a record lane's entry, or the binary beside a record in a message.
A reply is a head and a tail too, its tail in the same slot. So every
field has its place by one rule, a fixed size in the head and a
varying size in the slot: a place's names, a path, a `name`, a
`to_name`, a link's `target`, an `xattr_name`, a write's bytes and a
reply's qids, data and entries all lie in the slot, and a head holds no
address and no position in the slot.

**A record's bytes are its head and the bytes its sizes cover**: the
head, exactly its operation's size, and the first bytes of the slot,
exactly the sum of the head's sizes. What lies in the slot past them
is no part of the record, and no reader reads it. A binary that
carries a record or a reply in a message holds exactly those bytes,
and one with a byte more or less is refused.

Each value has one encoding. Where a field's bytes lie follows from
the sizes before it, so a writer has nothing to choose and two writers
of one record write the same bytes; decoding a record's bytes and
encoding the result gives those bytes back, as every generated codec
of the ABI does ([design-abi.md](design-abi.md#layouts-in-erlang)), and
the C decoder can be compared with the Erlang one byte for byte. A set
of flags decodes to the list of its names in the order of their bits;
encoding takes the names in any order, so it is bytes, not terms, that
make the round trip whole. Spans of the slot, an offset and a length
for each field, would let one record be written many ways, admit
fields that overlap and bytes that belong to none, and give every
field two numbers to check. The sizes sit in the head rather than
before each field in the tail, so every field's size is read from a
copy no other party writes (below), and the tail's total is checked
against the slot before a byte of it is read; only a list's elements
carry their own lengths in the tail, each read once.

| A kind of `file.txt` | In the head | In the tail |
| --- | --- | --- |
| an integer, `u8` to `u64` or `i64` | in place, at its width | nothing |
| a boolean | a `u8`, 0 or 1 | nothing |
| a union of atoms, as `access` | a `u8`, the case's number | nothing |
| a set of flags, a `flags` type the ABI declares, named `@NAME`, as `@file_open_flags` | a mask at the type's base width, with the bit its declaration gives each flag | nothing |
| a union with fields, as a place | a `u8`, the case's number, then the case's fields as a structure | its case's varying fields |
| a tuple, as a time or a qid | a structure of its members | packed as 9P2000.L packs it where a list holds it, a qid in 13 bytes |
| a map | a structure of its fields in order; a map with optional fields starts with a `u32` mask, a bit for each | nothing |
| a text | a `u32`, the count of its bytes | its bytes |
| a list | a `u32`, the count of its bytes in the tail | its elements, each packed as 9P2000.L packs it: a text as a `u16` length and its bytes, a tuple's members in order |
| a reply field `when FIELD` | in place, zero when the field is false | nothing |

**Where each byte lies.** Every field sits at an offset that is a
multiple of its alignment, little-endian. An integer's alignment is
its width. A structure's, a tuple's and a map's is that of its widest
member, and a union's that of the widest field of any of its cases;
each one's size is rounded up to a multiple of its alignment, as C
rounds a structure's. A union's case fields start at the union's
alignment after the case's number, so every case starts at the same
offset, and the union is as large as its largest case. A head is
padded to a multiple of 8 bytes, a message word. These are the
alignment rules of every layout C reads
([design-abi.md](design-abi.md#packed-layouts)); the generator derives
every offset and size from them, and the source writes none.

**Every byte is written.** The generated writer writes every byte of
the head and of the tail it sends: each field's value, and zero in
every byte that holds none, which is padding, the room a smaller case
leaves, an absent optional field, a member of the other form (below)
and an attribute the owner does not give. Every reader checks each
such byte. So no byte carries what the writer's memory held before,
and a record has one encoding.

Each record, each union case, each flag and each optional field
carries its number in `file.txt`, written literally as the ABI writes
every assignment
([design-abi.md](design-abi.md#numeric-assignment-and-versions)) and
given in declaration order when first declared: operations and union
cases from 1, so a head of zeros is no record, as FIDL's ordinal 0 is
invalid, and flags and optional fields from bit 0. A union holds one of
its cases and a set of flags any of its flags; they are different
kinds, numbered apart.

**Sets of flags are the ABI's.** The ABI source is one namespace:
`abi/erx_abi.txt` includes every protocol file, and a top-level
`flags` declaration of any of them is a type of the whole ABI, as a
`limit` is a constant of it. `p9_getattr_mask` is such a type, which
`abi/protocols/9p.txt` holds beside the protocol `erx_9p` rather than
inside it, so no kind is taken from another protocol. A record
protocol's kind word may be `@NAME`, naming a top-level `flags` type,
as `@NAME` in a bound names a limit: its term is a list of distinct
flag names, its head a mask at the type's base width, and generation
fails on a name that is no `flags` type. Every set of flags a record
has is such a type: `@p9_getattr_mask` for `attr`'s `valid`, and
`file_open_flags`, `file_status_flags` and `file_access_mode`, which
`file.txt` declares at its top level, before `protocol erx_file`. So
the protocol has no flags kind of its own, no bit is written twice,
and every bit's C name is the one the ABI header already gives each
top-level `flags` type, which `liberx`'s writer takes. The generator's
part is small: the protocol validator receives the top-level `flags`
types with the limits it receives today, and resolves a kind word
`@NAME` among them.

**Attributes.** `attr`'s `valid` is of the kind `@p9_getattr_mask`,
whose bits `abi/protocols/9p.txt` declares as 9P2000.L numbers them,
so it holds no other bit. Every field of `attr` but `qid` and
`blksize`, which every tree gives, is under the bit of its name, and a
field whose bit is clear is zero. The bridge hands `valid` to
`Rgetattr` as it is.

**Two forms of one record.** A record names its file by a path in its
**caller's form** and by a place in its **owner's form**, and the two
forms differ in that and in the few other members `file.txt` marks: a
member marked `caller` is in the caller's form alone, one marked
`owner` in the owner's form alone, and an unmarked member in both. The
two forms have one layout, every member of either in its place, so a
member a form does not have is absent and its bytes are zero, as an
absent optional field's are. Which form a party writes follows from
where it stands:

* a program writes the caller's form alone, through the file gate, and
  the step's decoder refuses a member, a case, a value or a record of
  the owner's form with `EINVAL`;
* an owner reads the owner's form alone, and its decoder refuses the
  caller's;
* an Erlang caller of the core's own domain hands its record to the
  core through `prim_file`'s NIF, in the domain's own memory, and
  writes either form: a path, which the core resolves, or a place from
  one of its own descriptions or one of its domain's grants, which the
  core runs itself for a tree it holds and otherwise sends to that
  file's owner, with the description replaced by the owner's open it
  holds. The bridge and the Erlang client's walk of a
  long path name places so ([The bridge](#the-bridge)): they are the
  domain's own code, and what narrows a program's table does not
  narrow its domain.

**A member a record does not hold is absent from its term and zero in
its bytes.** One rule covers every kind of absence: a reply field
whose `when` field is false, a map's optional field that is not set,
and a member of the other form. As an Erlang term, a record is
`{Operation, Tag, Field...}` and a reply `{ok, Field...}` with only
the members it holds, in their order; in bytes every member of either
form keeps its place and an absent one is zeros. So a `mkdir` in the
caller's form is `{mkdir, Tag, Place, Mode, Hold}` and in the owner's
`{mkdir, Tag, Place, Name, Mode, Hold}`, a `lock` in the caller's form
has no `owner`, and an owner answers a `getattr` `{ok, Attr}` while
the core answers its caller `{ok, Attr, Dev}`. A term's shape follows
from its form, which every reader knows from where it stands (above),
so no term carries a zero that means nothing, and the grammar has no
rule for absence that the `when` fields do not already have. Keeping
every member, with a zero standing for the absent ones, would give the
record one shape at the price of a second representation of absence,
a value its readers must know to ignore.

A term's `Tag` is the tag its carrier held ("A record's bytes hold no tag", below):
in the owner's form `{Pool, Entry, Generation}` from another domain or
a reference from the owner's own, and in the caller's form always a
reference, the one the core makes for the waiting slot of a record it
hands its session's Erlang, so the term grammar refuses a caller's
record that carries a pool's entry. A named value, `here` or `now`, is
its name as an atom in a term and its number in bytes, as a union's
case is an atom in a term and a number in bytes: a read at the
description's offset is `{read, Tag, Open, here, Count}`. A named
value stands for the whole tuple that holds it, so the tuple's other
members are 0: a time set to the core's clock is `{0, now}`, and the
term grammar refuses `{Sec, now}` with any other `Sec`, as the binary
decoder refuses its bytes.

An `open` whose place is a path answers one qid, the opened node's,
since its path may cross links and owners; an `open` on a place
answers the place's list ([The file record](#the-file-record)).

| Member | Form | Why |
| --- | --- | --- |
| the place cases `grant` and `open`, each with its names | owner | a walk from a grant's root or an open, without the caller's table, is what an owner runs; a program reaches files only through its table, so one that sent a grant's number or names from an open would pass its narrowing ([Descriptions](#descriptions)) |
| the place cases `cwd` and `at`, each with a path's text, `at` from an open of the caller's table | caller | a caller names paths, and the core resolves them |
| every field of the kind `name`: `mkdir`'s, `unlink`'s, `link`'s and `symlink`'s `name`, `rename`'s `name` and `to_name`, and `rename_open`'s `to_name` | owner | the core takes the last name off a caller's path |
| the request field `owner` of `lock` and `getlock` | owner | the core writes it: the `ProcId` of the process whose image the gate's label names, or the owner an Erlang caller of its domain names, so no program speaks for another's locks ([Record locks](#record-locks)); the reply's `owner` is in both |
| `getattr`'s reply field `dev` | caller | the number the namespace gives the file's tree, which stands for `st_dev` ([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)); the core writes it from the namespace entry the call went through, or for a description from the entry its authority names, and no owner knows it |
| the value `here`, all ones, of the kind `io_offset` | caller | a read, a write or a `readdir` at the description's offset; `io_offset` is the kind of those three offsets alone, so no size, range or entry takes `here` |
| the value `now`, all ones, of the kind `set_nsec` | caller | a time set to the core's clock, as FreeBSD's `UTIME_NOW` is a value of `tv_nsec` (`sys/sys/stat.h` of FreeBSD 15.1.0, line 359); `set_nsec` is the kind of `set_attr`'s nanoseconds alone, a time whose nanoseconds are `now` has seconds 0, and the core writes its clock into both before the record goes to an owner |
| the records `seek`, `chdir`, `access`, `getfl` and `setfl` | caller | the core answers each from its own descriptions, working directories and entries, asking an owner at most for a file's attributes (below) |

**Every place says whether its last link is followed.** Each case of
`place` ends with a `link` field, `follow` or `nofollow`, in both
forms. An owner's walk whose last name is a link answers `walked` at
it, running nothing, when the place follows, and hands the operation
the link itself when it does not; a place with no names whose start is
a link, an open with no access that holds one, answers `ELOOP` when
the place follows and hands the operation the link when it does not.
So what [design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)
requires of an owner, that nothing runs at a last link the operation
follows, is a field of every record and needs no list of the
operations that follow: a `chmod` reaches the link's target and an
`lchmod` the link. A program's path carries its own `link`, which
`liberx` writes `nofollow` for `O_NOFOLLOW`, for `AT_SYMLINK_NOFOLLOW`
and for the calls that act on a link, `lstat`, `readlink` and `lchmod`
among them, and `follow` otherwise. The core gives the owner's place
that ends at the path's last name the path's `link`, and `follow` to
every other place it sends, one that ends short of the last name and a
directory's that a record makes, removes or renames a name in; the
bridge writes `nofollow`, as a 9P2000.L walk never follows a link.

**The caller's own records** are answered by the core:

| Record | Fields, in order | Reply fields, in order | What the core does |
| --- | --- | --- | --- |
| `seek` | `open`; `offset`, an `i64`; `whence`, a union of `bof`, `cur` and `eof`, the names Erlang's `file:position/2` gives `SEEK_SET`, `SEEK_CUR` and `SEEK_END`, since `end` is a word Erlang reserves | `offset`, of the kind `offset` | moves the description's offset as `lseek` does, asking the owner for the file's size with a `getattr` only for `eof` |
| `chdir` | `place` | `path`, a text of at most `prog_path_max` bytes | resolves the place to a directory, makes it the caller's working directory and answers its text, which `getcwd` reads |
| `access` | `place`; `mode`, of the kind `@file_access_mode`, the flags `read`, `write` and `exec`, none asking whether the file exists | none | answers from the rights of the entry the place lay on and the file's attributes, as `faccessat` does |
| `getfl` | `open` | `access`; `flags`, of the kind `@file_status_flags`, the flags `append` and `nonblock` | answers the description's access mode and status flags, for `fcntl`'s `F_GETFL` |
| `setfl` | `open`; `flags`, of the kind `@file_status_flags` | none | sets the description's status flags, for `F_SETFL`, so every open that shares the description sees them ([Descriptions](#descriptions)) |

**A program's call.** A file call is one message through the gate:
its first word is the **call word**, and the head's words follow. The
call word holds the slot's sequence number, a `u32` at byte 0, the
request slot, a `u8` at byte 4, and three zero bytes. The image is the
gate's label, never a field. A message of any other count of words
than one more than its operation's head has is refused. The receive
closes its window before every wait, so the kernel maps nothing a
message's typed items name, and the step reads only the words the
receive counted: an item is no input it reads
([design-fiasco.md](design-fiasco.md#message-gates)). A cancel is the
call word of the record it cancels and a head of the operation
`cancel` alone. The step acts on it only while that slot waits with
that number ([Waiting](#waiting)), and the gate answers every cancel
it decodes the status 0 alone, whether it acted or not: what the
cancel did is in its record's own reply, which reaches the slot's cell
as every reply does.

A record names one slot, its request slot: request slot i is data
slot i and reply cell i. The step checks it against the slots the
image's data area has, 1 to 16 (`abi/protocols/prog.txt`), and no
field names another. The gate's reply is the reply's head; a record
that waits is answered the status `wait` alone, and its reply later
goes into the slot's cell, the head at the cell's start, its tail in
the data slot, and the sequence word in the cell's last 8 bytes. The
cells are one page for the 16 slots, so a cell is 256 bytes and a
reply head at most 248.

An Erlang caller's record is written by `prim_file`'s NIF into the
core's own memory and stepped there, in either form, as above. It
crosses no protection boundary and has no call word: its destination
is the calling process.

**An owner's record** is a head and a tail with its tag beside them,
held by whatever carries the record: a message holds the tag as the
term it holds at rung 3, `{Pool, Entry, Generation}` from another
domain or a reference from the owner's own, and on a record lane it is
the record's position and the generation in the position's sequence
word ([Crossings](#crossings), "A position is an entry"). A cancel is
a head of `cancel` beside the tag of the record it cancels, and on a
record lane the odd sequence word of the record's own position.

**A reply's head** is a status word, an `i32` and four zero bytes, and
a body the status selects:

| Status | Its value | Answered by | The body |
| --- | --- | --- | --- |
| `ok` | 0 | a core or an owner | the record's reply fields, in the order of its reply lines |
| an errno | its number in `abi/errno.txt`, above 0 | a core or an owner | none |
| `wait` | -1 | a core, to a program at the gate | none |
| `held` | -2 | an owner, to the record's sender | none |
| `walked` | -3 | an owner, to a record that holds a place | the place field the walk stopped in, a `u8` counting the record's place fields from 0; the count of names walked, a `u8`; what it met, an `i32` that is 0 at a link and the errno otherwise; and the qids' bytes, with the qids in the tail |
| `elsewhere` | -4 | a core, to a program's open at the gate whose path ends at an entry of the kind `handler`, and to nothing else: never to another path call, a call on an open, an Erlang caller or an owner's record | the name the open reached, a `u8`, `tty` or `draw`: the call changed nothing else, and the program sends the open of `tty`, or `window`, to its handler ([The handler's places](#the-handlers-places)) |

The four statuses that are not errors are numbered below 0 in
`file.txt`, so no errno takes one. A program sees `ok`, an errno,
`wait` or, to an open, `elsewhere`: the step finishes `walked` and
`held` itself. The cell's room
and the message's 63 words bound the heads, and generation fails on an
operation whose record head with its call word passes `msg_words`, or
whose reply head passes the cell's 248 bytes.

**A record is read once.** The head of a program's record arrives in
the file thread's own UTCB, where the kernel copied it, and no program
writes there; the decoder reads each of its fields once, into the
decoded record the step works on. Whatever another party can write,
a program's data slot or a record lane's slot, the decoder reads in
place through one cursor that copies as it reads,
with relaxed atomic loads, the user-mode form of the kernel's rule
that what a domain can write is read once for each decision; no
reader copies a slot whole before the decoder reads it:

* a record lane's position, its head and its sequence word, which the
  other domain can write as it can the payload slot, is copied into
  the core's memory before a byte of it is decoded, and each sequence
  word is read once for each decision;
* it checks the sum of the head's sizes against the slot, with checked
  arithmetic, before it reads a byte of the tail; a reply in a whole
  slot, as a record lane's, needs no such check, since every reply's
  tail fits a slot by its fields' bounds and the copy room, a fact the
  build checks (`ERX_FILE_REPLY_TAIL_MAX`);
* it copies each field it interprets, a path, a place's names, a name,
  a link's target, an attribute's name, into the core's buffer in one
  pass, and checks the copy, never the slot again; a list element's
  length is read once, checked against what is left of its field, and
  its bytes copied;
* a field that nothing interprets, a write's bytes or an attribute's
  value, it does not read at all: the step copies it once from the slot
  to where it goes, so a program that rewrites its slot during the call
  changes only what its own file receives.

**What the decoder refuses**, with `EINVAL` and nothing changed: a
count of words that is not its operation's, or a binary of more or
fewer bytes than its record; a version other than its own; an
operation, a union case, a flag or a named value that its form does
not have; a byte that holds no value, as above, that is not zero; a
boolean other than 0 or 1; an integer past its kind's bound, a count
past 65,536, a mode past `0xfff`, an offset past `off_max`,
nanoseconds past 999,999,999, each but for the named value its kind
has in the form that has it; a time whose nanoseconds are `now` and
whose seconds are not 0; a sum of tail sizes past the slot, a field
past its bound, a list whose elements do not fill its bytes exactly or
number more than its bound, more than 16 names in a place; a path
longer than `prog_path_max` or holding a NUL; and a name that is
empty, `.`, `..`, holds `/` or NUL, or is not UTF-8 where its kind
says so. An owner's reply that the core reads is held to the same
rules and to its record's `check` lines, and is dropped and counted
otherwise ([Waiting](#waiting)).

**The record's version** is the leading 16 bits of the SHA-256 of the
canonical text of `file.txt`'s protocol, every record, case, flag,
field, kind, mark, named value and status with its number, each
top-level `flags` type a kind names with its bits, the value of each
limit a kind takes a bound from, and the number of each errno of
`abi/errno.txt` a reply may carry, derived as a reader's version is
([design-abi.md](design-abi.md#numeric-assignment-and-versions)). Every
decoder of a record checks the version in its head, so a record
written against other layouts, from a program built with another
`liberx`, which `ERX_ABI_VERSION`, a number written by hand, does not
tell apart, or from a runtime of another build, is refused on every
carrier alike rather than misread, but for the one chance in 65,536
that two texts' leading bits agree. No carrier exchanges a version of
its own. A reply holds none: it answers a record whose version its
writer took.

**What is generated** from `file.txt`, by the record generator:

* in C, each operation's head and reply head, one layout for both
  forms, the call word and the cell, as structures with their sizes,
  in a header of the build tree; the decoders of a record's caller's
  form, of its owner's form and of an owner's reply, each over a slot
  it reads through its cursor; and the writers, `liberx`'s of the
  caller's form and the core's of a reply and of the owner's form;
* in Erlang, `erx_file_record`, the codec of both forms and their
  replies: `decode(Form, Tag, Bytes)` gives the record as the term
  `file.txt` declares for that form, `decode_reply(Form, Record,
  Bytes)` its reply, and `encode/2` and `encode_reply/3` are their
  inverses. It is the C decoder's oracle from its first day, the
  session's Erlang reads with it the records the core hands it while
  that Erlang owns every file, in package 4's first step, and rung 3's
  second change sends it between domains;
* `erx_file_grammar`, a record and its reply as terms, of the form its
  caller names: `decode(Form, Record)` and `decode_reply(Form, Record,
  Reply)`. It refuses a term of the other form, an operation, a case
  or a named value its form lacks, and a term holding a member its
  form lacks, since its shape is then not the form's. An owner calls
  it with `owner`, as at rung 3; `writes/1`, `changes/1` and `pool/1`
  take an owner's record, since only an owner's grants and pools use
  them.

**Bytes and terms are checked once each.** `erx_file_record` refuses
only what cannot become a term or is not the one encoding: a length
or a version not its own, a number of no operation, case or flag, a
byte that holds no value and is not zero, a boolean byte other than 0
or 1, sizes past the slot and a list whose elements do not fill its
bytes. Every other rule of [What the decoder refuses](#the-records-binary-form),
a bound, a name, a named value in the wrong form, a `check` line, it
leaves to `erx_file_grammar`, which it calls with the form on each
term it builds. So Erlang has one implementation of each rule a term
can break, the grammar an owner already runs, and the C decoder, which
must check all of them on bytes, is compared with the two together.

**A record's bytes hold no tag**: its carrier holds it, so
`erx_file_record` reads none and invents none, and puts in the term
the `Tag` its caller passes. That is the tag the carrier held beside
the bytes: the term a message holds at rung 3, `{Pool, Entry,
Generation}` from another domain or a reference from the owner's own;
and for a record the core hands its session's Erlang in package 4's
first step, a reference the core makes for the waiting slot, as every
caller of an owner's own domain tags its record, so that Erlang
serves it as any owner serves a record of its own domain. A test that
decodes bytes passes a reference of its own.

**What `file.txt` declares for it**, each described in the file's own
grammar comment beside its declarations:

* a number on every `record`, every union `case` and every
  `optional` field; the marks `caller` and `owner` on a record, a
  field, a case or a named value; a named value of an integer kind,
  `value NAME NUMBER`; `status NAME NUMBER` for `wait`, `held` and
  `walked`; the integer width `i64`; the kind word `@NAME` of a
  top-level `flags` type; and, at the file's top level, declared as
  `abi/protocols/9p.txt` declares `p9_getattr_mask`, a `bit NAME N`
  for each flag, the types `file_open_flags`, `file_status_flags` and
  `file_access_mode`;
* the place's cases `grant`, `open`, `cwd` and `at`, each ending with
  a `link`, and no open flag `nofollow`;
* the kinds `io_offset`, an offset or `here`, for `read`'s, `write`'s
  and `readdir`'s offset, and `set_nsec`, nanoseconds or `now`, in the
  tuple `set_time` of `set_attr`'s `atime` and `mtime`;
* `attr`'s `valid` of the kind `@p9_getattr_mask`, and `getattr`'s
  reply `dev`, a `u64`;
* the request field `owner` of `lock` and `getlock` marked `owner`;
* the caller's own records above;
* `readdir`'s entries as 9P2000.L packs a directory entry, a `qid`, an
  `offset`, a `u8` type and an `entry_name`, whose 24 fixed bytes the
  generator derives from the tuple rather than reading them from
  `p9_dirent_fixed`, so the bridge hands the entries to `Rreaddir` and
  `liberx`'s reader (`liberx/program/dirent.c`) reads them as they
  are; an entry's offset is of the kind `offset`, as FreeBSD's `d_off`
  is an `off_t` (`sys/sys/dirent.h` of FreeBSD 15.1.0, line 65), so a
  tree's cookie is a position and `here` is none;
* a `size` before `getxattr`'s value and `listxattr`'s names, a `u64`
  that the value's and the list's bytes never pass; and `listxattr`'s
  names packed as FreeBSD's `extattr_list_file` packs them, each
  name's length in one byte and then the name without a NUL
  (`lib/libsys/extattr_get_file.2` of FreeBSD 15.1.0, lines 96-100),
  which the core hands a program as it hands a read's bytes and the
  bridge turns into 9P2000.L's list.

**What it costs.** The head crosses the protection boundary once, in
the kernel's copy of the message words: for a `stat` of a three-name
path 5 words in and 22 out, for an `open` 7 in and 2 out with one qid
in the slot, for a 4 KiB `read` 4 in and 2 out, the counts the rules
above give. On Fiasco each side's stub copies those words once more,
between the native message registers and the public UTCB
([design-fiasco.md](design-fiasco.md#message-gates)), a copy erXos's
kernel does not make, and the decoder reads the head once into the
decoded record. A path is copied twice, by `liberx` into the slot and
by the core out of it, where FreeBSD copies it once: the second copy
is the price of a session that cannot read the program's memory, and
is the length of a path, tens of bytes. A read's bytes are copied
twice, as [The path of each call](#the-path-of-each-call) says.
Nothing is decoded twice: the step decodes a record once, writes a
record for an owner once, and the owner decodes it once. The counting
row "the record's own copies" of [Counting tests](#counting-tests)
checks the copies of the head and of the path and the reads of the
tail.

### The file core

The file core, `erx_file_core`, is C17 with no kernel call, no global
state and no wait: it builds for the host and is tested and fuzzed
there. Every runtime has one, under one lock. It holds:

* **callers.** A caller is a program image of a session, or the
  runtime's own Erlang. For each image: its open table, its narrowed
  namespace table and working directory, its user and group, where the
  session maps its data area, the state of each of its 16 request
  slots with the slot's room for its record's checked copies and its
  two cancel cells ([The serving core](#the-serving-core), "A record
  keeps what was checked; its bytes stay in its slot"), its process's
  lock mark ([Record locks](#record-locks)), and
  its refusal count: the calls an entry of its table refused, for
  `write` or `exec` or for a name no entry covers, which the resolver
  knows and an `errno` alone does not tell
  ([design-authority-ux.md](design-authority-ux.md#the-hint)).
  The port driver makes an image's entry with the image's channel and
  ends it at the image's exit record, where it hands the refusal count
  to the program's handler. The runtime's own Erlang is one
  caller with the domain's table, whose opens are NIF resources of the
  processes that hold them. At a server, each client domain's record
  lane is a caller too, whose table is the grant rows of that domain
  ([The serving core](#the-serving-core), "Grants and opens are rows
  of the core").
* **descriptions.** One for each open ([Descriptions](#descriptions)).
* **the trees the core holds**, their nodes, names and pages: `/tmp`
  ([Trees](#trees)).
* **what each owner it serves has filled**, at a server: node rows,
  complete names and page records
  ([The serving core](#the-serving-core), "Where filled values
  live").
* **records in flight.** One entry for each record handed to an owner
  and not yet answered ([Waiting](#waiting)).
* **the resolver**, one C17 function ([One resolver](#one-resolver)).

A node, an entry and a description are cut from pages, and a file's
chunk is one page ([design-tmp.md](design-tmp.md#the-trees-memory)).
A served owner's names and page records are cells of the same size cut
from the same reserve, each holder keeping cells of its own.
The core keeps a reserve of pages. A step that needs more than the
reserve holds returns `short` with the count and has changed nothing;
its caller takes the pages from the domain's private memory outside the
lock, hands them to the core and runs the step again. Whole pages a
step frees go into the reserve, and the reserve keeps at most its
**keep**, 18 pages: the most a step over `/tmp` can take, the 17
chunks a write of 64 KiB touches when it starts inside a page and one
page of their index cells. A reply's fills can take more, at most a
share's worth of cells, 204 pages for 2,000 names and 40 pages; such a
step answers `short` like any other, and what its pages leave past the
keep goes back at its end. Before the step returns it takes every page past the keep
out of the reserve and lists them, and its caller gives them back to
the domain after the lock is let go. So a step never calls the kernel
and never stops half-way for want of memory, a file made and removed
again and again takes no page from the domain after its first, and
the core holds at most the keep in pages it does not use.
The tree's own step lists no pages: what lies past the keep is a count
the reserve knows, and the core's step, the only caller of the tree's,
is the one place that empties it.

**Pages, cells and ordered lookups are one module each.** Two liberx
modules serve every holder of the core, `/tmp`'s tree, each owner
the core serves and its directories' places, so neither keeps a copy of the other's allocator or
balanced tree. The reserve's module is the file core's, named apart
from the kernel budget core's reserve (`erx_reserve_t` in
`include/erx/budget.h`), which is another thing:

| Module | What it is | Its interface | Who owns what |
| --- | --- | --- | --- |
| `erx_file_reserve` | the reserve and the cells cut from it | `erx_file_reserve_t`, the free pages linked through their first word, their count and the keep, made empty with its keep by `erx_file_reserve_init(r, keep)`; `erx_file_reserve_covers(r, pages, &lack)`; `erx_file_reserve_take(r)`, a page the step's count made sure of; `erx_file_reserve_give(r, page)`; `erx_file_reserve_spare(r)`, every page past the keep, zeroed, as one list linked through each page's first word, which `erx_file_reserve_next(&list)` reads a page at a time, clearing its link word so the page leaves wholly zero. `erx_cells_t`, a holder's cells of one size: its free cells, the pages it cut and how many fit a page, made empty by `erx_cells_init(c, size)`; `erx_cells_pages(c, n)`, the pages `n` more cells need; `erx_cells_take(c, r)`, cutting a reserve page when `c` has no free cell; `erx_cells_free(c, cell)`; `erx_cells_end(c, r)`, every page `c` cut back to the reserve | the core owns its one reserve: `erx_file_give` fills it and the one exit of every step empties it into the effects' spare pages ("A step's effects are its return value"); each holder owns its own cell sets, `/tmp`'s tree its 384-byte and 64-byte sets and each owner its one 384-byte set, and ends them at its own end; each holder counts its own charges, `/tmp` against its cap and an owner against its share, and the module counts none |
| `erx_avl` | an AVL tree with parent links, walked by loops | the link, `erx_avl_link(root, parent, slot, n)` after its holder's descent found the slot, `erx_avl_unlink(root, n)`, `erx_avl_first` and `erx_avl_next`, and `erx_name_cmp`, the one order of names as bytes, shorter first on a common prefix | the module holds no state; each tree's root is its holder's: `/tmp`'s nodes by number, a directory's entries by name and by sequence, a file's chunks and the opens by handle; an owner's node rows by qid path, and a node row's names by name and its pages by index ("Where filled values live") |

So the core has one reserve and one keep, a page that `/tmp` frees can
be cut into an owner's cells and the other way round without a trip
through the domain, and the tree's step takes the core's reserve as an
argument instead of keeping one of its own. Against a serving core
with its own copies the model a maintainer keeps is smaller: one
reserve, one kind of cell set and one balanced tree instead of two of
each, and one place, the core's exit, that gives spare pages back
instead of two whose keeps would have to agree.

`erx_file_step(core, caller, record, now)` decodes a record, runs it
and returns one of three answers:

| Answer | Meaning | What has changed |
| --- | --- | --- |
| a reply | the record is answered | what the operation changes |
| `wait` | the record goes to the file's owner ([Waiting](#waiting)) | the request slot, the turn of the description it uses, and the record's entry among the records in flight |
| `short` | the reserve lacks pages, as many as the effects' `lack` | nothing |

A step writes memory, makes no kernel call and sends no message. The
memory it writes is its own and the data areas of its images: a
record's bytes into its data slot and a reply into its reply cell.
Beside its answer it returns what its caller must do, its effects:
whether to trigger the core's port, which follows from the core's
queue rather than from a mark the step sets, the doorbells to ring and
the pages to fetch or return ([The serving core](#the-serving-core),
"A step's effects are its return value"). Its caller does these after
the lock is let go. A wake
announces only what the step already wrote, so one that comes late or
twice makes its receiver look again and find it. A step finishes within
a bound set by the record: a copy of at most 64 KiB, a lookup that is
logarithmic in a directory's entries for each of a path's names, and
the three steps [design-tmp.md](design-tmp.md#concurrency) lists that
grow with what is stored (a truncation, a rename of a directory, the
freeing of a node). Every decision of the step is the core's own
state, so two steps never need their order arranged by a caller: the
lock orders them.

### Trees

A tree is a set of nodes with one owner, and nothing stands between a
domain's boundary and the owner.

| Owner | Trees | A record on the tree |
| --- | --- | --- |
| **the core** | a tree kept whole in memory: `/tmp` | the step answers it |
| **an Erlang process of the domain** | everything else: F2FS's volume for `/data`, a FAT volume, a live tree such as `/proc`, `/dev` or `/svc/NAME`, a terminal, a session's export, the bridge to a 9P server outside | the owner takes the record as one message and answers once |

`/tmp` is a memory tree in its runtime's core, with the charges and the
cap of [design-tmp.md](design-tmp.md#data-model). The core is laid out
at the runtime's start, in every runtime and in hosted mode too, not
at its first image's start. A runtime that may start programs, one
that holds a sub-space group, lays out `session_file_images` images
and twice as many owner rows for them; every runtime lays out one
image more for its Erlang ("What the rooms cost", in
[The serving core](#the-serving-core)). A program reaches the tree by the step,
and the runtime's Erlang through a `core` provider kind of
`prim_file`, beside `release` and `remote`, whose NIFs step the core's
tree by names while `erx_path` resolves the Erlang caller's path; each
NIF call is a step. A domain that holds a grant on another domain's `/tmp`
reaches that domain's `erx_ramfs`, an owner process whose every
callback is a NIF call into the same core, so the tree has one home
and one lock for all three. Every call into the tree is a step of the
core, so the tree's step has one caller, which drains the reserve past
its keep ([The file core](#the-file-core)).

**An owner is one process, and it is where a tree's state already
lives.** F2FS's volume is its tree's owner
([design-f2fs.md](design-f2fs.md#one-process-owns-a-volume)): a record
reaches the process that holds the volume's state, which runs the
record's walk and its operation as steps of its own with no other
process between. A tree written as a callback module, a live tree
among them, has one process running `erx_fs`
([design-files.md](design-files.md#serving-the-erx_fs-behaviour)),
which turns a record into the module's callbacks. A tree that wants a
process for each client starts one for each grant, and is then a tree
for each grant.

An owner's state has three tables beside the tree, all rows and no
processes:

* **grants.** A grant is a row: a **grant number**, the client domain,
  the node the grant is rooted at, and its rights, `ro`, `rw` or `rx`.
  The number comes from one counter of the runtime, a 64-bit count
  that starts at 1 and rises by one at each draw for the runtime's
  life: while the rows are the owner's, the owner draws it from
  `erlang:unique_integer([positive, monotonic])`
  (`beam/erl_bif_unique.c`, `get_raw_unique_monotonic_integer`), and
  once they are rows of the serving core, which holds every owner's
  grants, the core draws it from its own counter when the owner makes
  the row ([The serving core](#the-serving-core)). So a
  number names one grant among the grants of every owner of the
  runtime, a restarted owner draws new ones, and a restarted domain is
  a new domain id with new connections
  ([design-domains.md](design-domains.md#invariants), D1), so no
  number outlives the lanes it was used on. A record therefore names
  its grant by the number alone, and the serving core, which holds the
  grant rows of every owner of its runtime, finds the row and with it
  the owner ([The serving core](#the-serving-core)). The server's
  policy makes the row when
  the system domain introduces the client, as it makes a grant's
  process today ([design-files.md](design-files.md#who-a-grant-is-for)),
  and removes it to take the grant back; a grant made again is a new
  row with a new number. The client's namespace entry names the owner's
  pid and the grant's number, and the owner finds the row by the number
  among the rows of the domain the record came from. So one domain can
  hold several grants on one tree with different roots and rights (the
  `data`, `packages` and `home` services all grant on F2FS's one tree,
  and root's session holds both `/data` and its home at `/root`), and
  each record reaches the root and the rights of the grant it names; a
  number learned by another domain reaches no row (F1 of
  [design-files.md](design-files.md#invariants));
* **opens.** For each client domain the opens its core made: a number
  the owner gave, the node, the handle its tree answered, the grant the
  open was made through, the access mode and whether it appends, and
  for an open with no access the directory and the name it was walked
  to. An open holds its node through its handle (below), and ends
  at its `close`, at the end of its grant, and of no other, or at its
  client domain's end, which the owner learns from `monitor_node/2`, a
  watch of the connection that sends nothing to the other domain
  ([design-domains.md](design-domains.md#flow-control)). An open an
  Erlang process made ends also at that process's end: its domain's
  sender closes it, and for an open from the owner's own domain, which
  passes no sender, the owner closes it by its own watch of the
  process ([Crossings](#crossings)). **An open outlives the records a
  keeper holds on it** (below), so a record is answered with what was
  done and a keeper never acts on an ended open. The owner counts each grant's opens, and
  an `open` past a grant's 4,096 is answered `EMFILE`, the
  bound of [design-files.md](design-files.md#bounds)'s pool of fids,
  which the opens replace;
* **records**, at most `file_records` for each other domain on its
  work entries and as many on its wait entries, each from its arrival
  until the connection has taken its reply. The owner answers a record
  on a work entry within its own work, a keeper's work on a medium
  among it; a record that waits for another party, a lock that must
  wait for its holder or a read or a write a keeper holds until an
  event, came on a wait entry and stays until its keeper answers it,
  which a `cancel` makes it do at once if nothing of it has begun
  ([Admission](#admission)). The limits are the client
  domain's own pools, so a record from erXos's runtime never meets
  them. A record that does, from a sender that breaks the protocol, is
  answered `EAGAIN` at once, takes no row and is counted; its reply is
  sent once, and if the connection refuses it the loss is counted too.
  A record from the owner's own domain counts against neither limit
  and takes no row, except a lock that waits or a read or a write a
  keeper holds, which the owner keeps by its tag until its keeper
  answers it
  ([Crossings](#crossings)). The one bound on them is the pending
  tree's: the owner holds the records that come while its tree is
  pending until the tree is ready, and since its own domain has no
  sender to bound them, own-domain records are refused (`EAGAIN`,
  counted) only while the tree is pending, past `file_records`.

These tables are the owner's in Erlang while records reach it as
messages, at rung 3 of [the ladder](#the-ladder). Once records arrive
over record lanes they are rows of the owner's runtime's core, with the
same fields, bounds and ends, and three things move with them: the
owner writes and takes back a grant row by a call into the core, the
core numbers each grant's opens as rows of that grant's own table of
4,096, and the core learns a client domain's end from its
lane's end rather than the owner from `monitor_node/2`
([The serving core](#the-serving-core), "Grants and opens are rows of
the core").

**A grant taken by name.** A process that opens a tree by its facet's
name, not through a namespace entry, takes the grant's owner, number
and rights from its domain's registry with `erx_facets:file_grant/2`
([design-system.md](design-system.md#facets-a-configured-domain-serves),
"The registry"), and the owner checks the number against the sending
domain's rows as for any record. The handle is read-only for every
tree but one: `rw` is given only for an `rw` grant of the `windows`
interface, which `erx_win` needs to make and draw windows
([design-display.md](design-display.md#erlang-clients)), and `EACCES`
answers it for any other grant. So no writable route to a file tree
goes around the namespace, whose entries a resolution narrows to the
lesser of the entry's and the grant's rights.

**A hold belongs to the open that took it.** A node that has lost its
last name lives while something holds it, so an unlinked file stays
readable while it is open. One owner calls the tree for every grant,
so the tree cannot tell grants apart by who calls it, and a hold kept
by caller would let one grant's cleanup release a node another grant's
open still reads. So the hold an open relies on is its **handle**:

* `open` and `make` answer a handle for an open with an access mode,
  and `hold` answers one for an open with no access, which takes the
  hold and does nothing else: no permission check and none of an
  open's effects. Every tree serves `hold`, a required callback of
  [the behaviour](design-files.md#serving-the-erx_fs-behaviour) whose
  absence fails the build, so no open of any tree holds its node by
  anything but its handle, and the owner has no path for a tree
  without one;
* a handle is a value the tree answers once and never again while it
  runs, and the tree keeps the node while any of its handles is live;
* only `clunk` of that handle lets its hold go, and the owner calls
  `clunk` in one place, where an open's row ends, removing the row in
  the same step.

So an open's hold is taken at its open and let go at its end, and
nothing else lets it go: a grant's end ends that grant's open rows, each
of which clunks its own handle, and a `clunk` repeated or made after its
open ended names no live handle and releases nothing. No count is kept
for anyone, so no release can be one too many. The contract is
[design-files.md](design-files.md#serving-the-erx_fs-behaviour)'s, and
F2FS ([design-f2fs.md](design-f2fs.md#the-interface)), the FAT volume
([design-storage.md](design-storage.md#read-write-storage)) and `/tmp`
([design-tmp.md](design-tmp.md#fids-and-nodes)) keep it.

`/tmp`'s tree keeps it by its stamps. Its handle is the stamp of the
step that made the open, a value of the domain's file version counter,
the core's one counter, from which it also draws grant numbers,
which never comes twice, as a node's inode number is the stamp of the
step that made the node; the tree keeps one **open record** under each
handle, naming the node, the access and whether it appends, and a
node's count of opens is the number of records that name it. A read, a
write, a listing or a `setattr` names only the handle and takes the
access from the record. `clunk` frees the record, and a handle that
names no record answers `EBADF` to a read or a write and changes
nothing at a `clunk`. So the tree holds the rule itself, whoever its
callers are: a description of the core, an Erlang process's open
through `prim_file`'s NIF, and a row of `erx_ramfs`. Each of the last
two holds its handle in a NIF resource whose destructor clunks it, so
an open of a process that ends, `erx_ramfs` included, is let go when
ERTS frees the process's resources, and a destructor that runs after
the open's own `clunk` finds no record.

A walk's hold lasts one record. A tree holds each node its `walk` or
`make` answers for the caller, so a record's walk and its operation see
the nodes as the walk answered them, and the owner forgets every node
the record's step walked or made when the step ends. Between two
records the owner holds no node by walk, so a `forget` releases only a
walk of the record that is ending, never what an open relies on. The
directory an open with no access was walked in is not held: `remove`
and `rename_open` check the walked name in one callback
([The file record](#the-file-record)), so each open keeps exactly one
hold. That callback walks the name from the directory's node, so a
tree names a directory by an identity that outlives its holds: a
node's identity and its holding are separate, and every tree's
directory node stays a name while the directory exists, the media
volume's by its first cluster
([design-drives.md](design-drives.md#identity)). `hold` is the one tree call an open with no access makes, in the
step of its walk; for a tree kept in a process of its own it is one
message each way, which a bridge's `walk` pays and no program's call
does.

In `/tmp`'s tree a walk's hold has one holder. A record of a program
or of the runtime's Erlang walks its names and runs its operation in
one step of the core, under one hold of the lock, so nothing runs
between the walk and the operation and the step holds nothing by
walk: it looks its names up. Only `erx_ramfs`'s records span steps,
one callback each, and `erx_ramfs` is one process that runs one record
at a time. So the tree's one **walked** mark on a node is the hold of
`erx_ramfs`'s current record: a lookup sets no mark, the `walk`
callback sets it, and the `forget`s at the record's end clear every
mark. When `erx_ramfs` starts, it clears every mark left on the tree,
which can only be those of the process it replaces, and frees each
node then held by nothing; that pass grows with the nodes and runs
only at an owner's start.

**An open outlives the records a keeper holds on it.** A read or a
write its tree hands to a keeper ([Admission](#admission)) may have
begun when its open ends: a write's bytes sent to a medium or handed
to a driver land whatever the open does next. So every end of an open
settles the records held on it before the open goes, by the rule a
9P2000.L `clunk` already follows
([design-files.md](design-files.md#serving-the-erx_fs-behaviour),
"Waiting requests", rule 5):

1. At the open's `close`, at its grant's end, at the end of the process
   that made it and at its client domain's end, the owner flushes the
   keeper of each read and write held on the open. From then the open
   takes no record: one that names it answers `EIO`, as every open
   number the serving core does not have does
   ([The serving core](#the-serving-core), check 3).
2. The keeper answers each as it answers any flush: `EINTR` at once if
   nothing of it has begun, and otherwise what its effect did, when the
   effect ends. That answer is the record's reply, sent to its caller as
   any reply is; for a caller or a domain that has ended the owner drops
   it.
3. When the last of them is answered, the owner clunks the open's
   handle and ends its row, and only then answers a `close`.

So a write that lands is answered as landed, a record is answered once,
by its keeper, and a keeper never acts on an open that has ended. A
held read of a stream that had not begun takes nothing from its keeper,
no key and no line, so no byte is taken for a caller that has gone.
`EIO` answers a held record only when something fails: its keeper's
end, the owner's, or the connection's. It then means what a disk's
`EIO` means, that what the write did is not known. A close, a grant's
end and a cancel are not failures and never answer `EIO`.

A `close` that waits holds its work entry only for effects already
begun, which its keepers' deadlines bound (rule 4 of "Waiting
requests"): a window request through the media domain's proxy, 40 s
([design-drives.md](design-drives.md#time-and-memory)), a present
until its device takes the frame. A wait for an event that has not
begun is answered `EINTR` at once, so no close waits for one. The one
effect without a deadline is a write the Bluetooth line has handed its
driver, which lasts until the line's next reset, and a close of that
line's file waits as long: the residual rule 4 records.

If the owner itself ends, every open it made ends with it, and the
tree, which watches each process from its first hold to its last, lets
go every hold that process took: its walks and its handles alike.

**An owner never waits for a client.** At rung 3 it is spawned with
`{async_dist, false}` and sends every reply to another domain with
`erlang:send/3` and `[nosuspend, notify]`, the rule of
[design-domains.md](design-domains.md#flow-control) for a process that
must never suspend. A reply the connection refuses stays in its
record's row, and every later reply to that domain queues behind it;
at `{erx_lane_ready, Node}` the owner sends them again, in order. It
makes no link or monitor towards another domain. So a client that
stops reading its replies holds its own rows, `file_records` on each
pool, and their replies, at most 2 MiB in the owner's heap, and the owner goes on serving every
other client.

`erx_fs` owns the three tables, the sends and the checks before a
callback: the generated decoder, the grant's row, a name that is empty,
`.`, `..` or holds `/` or NUL (F2), a write through a grant that takes
none (F5), and the open's access mode. A record that fails one is
answered with its errno and reaches no callback. One owner serves
every client of its tree, so a fault of the owner answers `EIO` to
every client's records and opens on the tree, where a grant's process
ended one client's; the tree's supervisor starts it again, as it
starts the volume today.

A **local provider** is a tree of the runtime's own that no owner
process holds: the release slice, which `prim_file`'s NIF reads from
the boot image's pages, and an EROFS image, which `erx_erofs` reads in
the calling process
([design-runtime.md](design-runtime.md#files)). The runtime's Erlang
reaches both so. For a program the release slice is a fixed tree of
the session's core, read through the same pure functions as the NIF's
([Fixed trees](#fixed-trees)), and an EROFS image is a tree of the
session's export, the `erx_fs` owner whose `erx_erofs` reads it: a
general image is read from a block source, not from mapped pages, and
programs reach one seldom, so its reader stays Erlang.

### Crossings

A record crosses each protection boundary between its caller and its
owner once, and is carried by nothing that reads it.

| From | To | How the record crosses | How its reply returns |
| --- | --- | --- | --- |
| a program | its session's core | one kernel IPC call through the image's file gate ([The file gate and the file thread](#the-file-gate-and-the-file-thread)) | the call's reply; for a record that waits, the request's reply cell ([Waiting](#waiting)) |
| an Erlang process | its own runtime's core | one call of `prim_file`'s NIF, which is a step | the call's return; for a record that waits, one message to the process |
| a core | an owner in its own runtime | one message to the owner's process, sent by the core's port for a record from a program or a lane and by the calling process for its own | the owner's call of `erx_file:reply/2`, a NIF call that is a step |
| a core | the core of another domain | the step writes the record into the record lane the two cores share, and the file thread rings the other's bell | the other core's step writes the reply into the reply lane and rings this core's bell; this core's file thread finishes it in a step |

The record an owner receives is the one the caller's core wrote: the
core has resolved the path to a place and the open number to the
owner's, set the offset from the description, and copied a write's
bytes behind the record. Whatever carries it adds nothing and decides
nothing, and a program's handler has no part in a file call. A core
hands a record to an owner of its runtime through its one port, which
the file thread triggers as the gate worker triggers an image's port
for an exit record
([design-runtime.md](design-runtime.md#programs-as-ports)); the port's
input task takes from the core's hand-on queue the records to hand on,
with the end records queued among them, and is the one sender of
both ([The serving core](#the-serving-core), "The port hands on what
the core queues").

**Record lanes.** Beside its two lanes, a connection between a domain
and a file server it holds a grant at has two record lanes, one in
each direction, each an array of twice `file_records` **positions**,
one for each work entry and one for each wait entry
([Admission](#admission)), with a payload area of twice
`file_records` slots of 64 KiB, one for each position, 2 MiB, which
the system domain makes with the connection and charges to its
reader's child for the connection, as it charges a pixel area to its reader's
([design-domains.md](design-domains.md#connections)). A wait entry
has a slot as a work entry has, since a read a keeper holds answers
bytes and a write it holds carries them, while a lock and its reply
leave theirs unused. Each core is the one writer of its outbound
lane, its positions and its slots, and reads the other only through
the generated decoder. Nothing a lane holds is a capability, and the
two cores share nothing else.

**A position is an entry, not a place in a queue.** Records finish out
of order and a client has at most one record on an entry at a time,
so a lane has no head or tail index: position i of the client's lane
carries the record on entry i, position i of the server's lane its
reply, and slot i of each lane their bytes. Positions 0 to
`file_records` - 1 are the work entries and the rest the wait entries,
so a record's pool is its position. A position is a head and a
**sequence word** in its last 8 bytes, the shape of a reply cell
([The record's binary form](#the-records-binary-form)); the generator
derives its size from `file.txt`, the larger of an owner's-form
record head and a reply head with the word, rounded up to a power of
two. The word is the entry's **generation** times two, plus one once
the record is cancelled, and each side writes it last, with release
order, then rings the other's bell, which only tells it to look:

| Step | Its writer | What it writes, the word last | What the reader does |
| --- | --- | --- | --- |
| send | the client's core, on an entry its pool gave the record | the tail and bytes into slot i, the head into position i, then the word 2g, g one above the entry's last generation | the serving core, idle at i, at a word whose generation is above the last it took there, copies the head once, decodes the copy and takes the record as (i, g) |
| cancel | the client's core, for a record it no longer wants: one on a wait entry, or any at its caller's end | the word 2g + 1 and nothing else | the serving core, holding (i, g), at the word 2g + 1 hands the owner a `cancel` once; idle at i, at the odd word of a record it has not taken, it takes the record and its cancel together |
| reply | the serving core, at its owner's answer or end | the reply's bytes into its slot i, the reply head into its position i, then the word 2g | the client's core takes it only for its entry i in flight at generation g, copies and checks it once, finishes the record and frees the entry; any other word is dropped and counted |

So **a lane's tag is the position and its generation**, the word's
upper 63 bits, and a lane holds no other tag. **No slot is freed by a
message.** A client sends on entry i again only after it has taken the
reply to the last record there, so a newer generation at i is the
client's word that both slots i are free. The serving core **admits**
a record at i only while it is idle there, which it is again once it
has written the reply to the record it took; while it holds (i, g) it
still looks at word i, since a held read or a waiting lock ends by its
cancel, and acts on one value only, 2g + 1, once, and on nothing else
the word may hold. It writes a reply into its own position i at once,
since nothing the client still needs can be there. A reply never waits
for room and a lane is never full: a record past its pool waits in its
own core for an entry ([Admission](#admission)). A client that breaks
that order, sending on an entry before it took the reply, loses that
reply and nothing else, since the late reply carries an older
generation.

**Reading a word.** Each side writes its word with a release store
after everything the word publishes. A look loads the word once, with
an acquire load that pairs with that store, before it copies anything
of the position or its slot; then the core's one lane reader copies
the head once into private memory, and after the head's check the
decoder reads the slot in place, as it reads a program's
([A record is read once](#the-records-binary-form)): it copies each
field it interprets once and copies no other byte, and the take copies
the bytes nothing checks once, the same way, into the message that
hands the record on ([The serving core](#the-serving-core), "A record
keeps what was checked; its bytes stay in its slot"). Every copy out
of the peer's lane uses relaxed atomic loads, as a connection's lane
is read ([design-domains.md](design-domains.md#the-funnel), step 1). A
peer that rewrites a position or a slot meanwhile changes only what is
copied, which the decoder then checks, and never makes the copy
undefined behaviour. Each decision acts on the word it loaded.

**A generation never wraps.** A client's core draws an entry's next
generation as one above its last, and retires an entry whose last
generation is 2^63 - 1 once that record's reply is taken: it never
sends on the entry again, and the pool has one entry fewer for the
connection's life. At one record a nanosecond on one entry that is
292 years, so retirement is the rule that makes a wrap impossible,
not a case a connection meets. Both sides of a position are one small
state machine, the client's free, sent, cancelled and retired and the
serving core's idle, taken and replied, whose test explores every
interleaving of the two, from generation 2^63 - 3 to the last, with a
peer that writes any value to any word at any time ([Tests](#tests)).

So no thread and no process of either domain waits for the other. The
step returns `wait` and the file thread goes on, and what an owner
has not answered is a record in flight and nothing more
([design-programs.md](design-programs.md#invariants), P3). A reply
comes back into the core that sent its record, which outlives every
caller, so a reply to a record whose caller has ended is still
finished there ([Waiting](#waiting)).

**Records as messages.** While records reach a server as messages, at
rungs 3 and 4, three messages carry them. Each is declared once, in
the `erx_file` protocol of `abi/protocols/file.txt`, and every process
that sends or takes one builds and matches it only through the macro
generated from that line into `erx_abi.hrl`:

| Message | Sent by | To | What it carries |
| --- | --- | --- | --- |
| `{erx_file, From, Record}` | the domain's sender, or a caller of the owner's own domain | the owner | a record, and `From`, the process its reply goes to |
| `{erx_file_reply, Tag, Reply}` | the owner | `From` | the reply to the record tagged `Tag` |
| `{erx_file_answer, Ref, Reply}` | the sender | the caller | the reply to the record the caller handed the sender under `Ref` (`erx_file_sender:send/2`) |

A record between two domains is an ordinary message of the connection:
it arrives as `{erx_origin, D, {erx_file, From, Record}}`, the owner
takes the envelope off its own shape, and `D`, which the receiving
runtime set, is the domain whose grants and opens the record may name
([design-domains.md](design-domains.md#connections)). The owner
takes a record only if `From` is of `D`, the domain its creation
names (`erx_dist:owner/1`), and answers one whose `From` is of another
domain to no one, so no reply reaches another domain's sender
([design-files.md](design-files.md#invariants), F1). It replies to
`From` with `[nosuspend, notify]` ([Trees](#trees)), and the reply
arrives at the sender as
`{erx_origin, D, {erx_file_reply, Tag, Reply}}`, `D` now being the
owner's domain. The sender takes the envelope off, takes the reply
only for a record of its own that it sent to `D` under that tag
([Refusals and error results](#refusals-and-error-results)), and hands
the caller `{erx_file_answer, Ref, Reply}`.

**The sender.** A domain that sends records to another then has one
**sender**, an Erlang process through which every such record goes,
and nothing else of the domain sends one: a program's handler, a
bridge and an Erlang process that calls on another domain's file hand
it their records at rung 3, and the session's core hands it every
record for another domain at rung 4. The sender keeps the domain's
pools ([Admission](#admission)), sends each record with itself as the
reply's destination, and at the reply frees the record's entry and
passes the reply to its caller. A caller's end detaches its records as
an image's end does in a core ([Waiting](#waiting)): the sender sends
the owner of each of the caller's records on a wait entry, the only
records an owner holds waiting, a `cancel`,
sends again none of its records that an owner answers `held`, and
closes again an open whose reply finds its caller gone.

**The sender does not restart.** `erx_file_sender` is a pure core
under a thin process, a module of the `erx` application as `erx_ns`
is, registered locally, and a permanent child of `kernel_sup`, started
ahead of `kernel_safe_sup`, before anything in the runtime can call on
another domain's file.
`kernel_sup` is `one_for_all` with an intensity of 0
(`otp/lib/kernel/src/kernel.erl`, `init([])`), so the sender's end
ends the runtime. A restarted sender would start with empty pools and
no record of its callers' opens while owners still hold rows for the
records the old one sent: the domain's count would no longer match
the owners' rows, and the old callers' opens would stay at their
owners until each grant ends. The sender's state is the domain's half
of a count the owners keep the other half of, and the recovery that
already exists for state no restart can rebuild is the domain's end,
after which every owner drops the domain's rows and opens
([Trees](#trees)). So a caller holds no monitor of the sender for a
record it hands it (`erx_file_remote:put_record/2`): the sender's end
ends the caller with the runtime, and a monitor would only add a
monitor and a demonitor to every record that crosses. At an orderly
stop of the runtime `kernel_sup` ends the sender before the children
started ahead of it; a record one of them sends then waits for that
child's own shutdown, whose answer would have been `EIO`.

**A caller's cancel at the sender.** A caller that no longer wants a
record's answer, the bridge at a `flush` and the draw connection at a
flush of a program's read it relayed, hands the sender a cancel of
the record it sent under `Ref` (`erx_file_sender:cancel/1`). The sender
acts by where the record is. On a wait entry, it sends the owner a
`cancel` naming the record's tag, once. On a work entry, or waiting in
the sender for one, it sends nothing, since the owner answers such a
record within its own work, and marks the record cancelled: if the
owner answers it `held`, the sender answers the caller `EINTR` in
place of sending it again, and frees the work entry. Waiting in the
sender for a wait entry, the record is answered `EINTR` at once and
never sent. So a cancelled record is answered once, by its owner or by
the sender, and the caller's flush waits for no event.

**The sender closes an ended caller's opens.** For each Erlang caller
it also keeps the opens the caller holds at other domains, from the
records that pass through it: an `open`'s reply, or a `mkdir`'s with
`hold`, adds one, and the
caller's `close` takes it away. At the caller's end it sends a `close`
for each, a record like any other on a work entry, so no open of an
ended process stays at an owner until its grant or its domain ends. It
learns of that end from one local monitor of the caller, held while
the caller has records in flight or opens, and a handler tells it of
its program's end. An open at an owner of the caller's own domain
passes no sender, and that owner closes it by its own local monitor
(below). Once the session's core holds the opens, at rung 4,
they are descriptions, and the end of the caller's resource closes
them ([Waiting](#waiting)).

**A caller of the owner's own domain** passes no sender and takes no
entry of any pool ([Admission](#admission)). It sends
`{erx_file, self(), Record}` to the owner itself, with a reference it
makes (`make_ref()`) as the record's tag, and receives
`{erx_file_reply, Tag, Reply}` with no envelope, since a message
between two processes of one runtime carries none; it takes the reply
by matching its own reference, so no other message in its mailbox is
taken for it. The owner tells the two kinds of record apart by the
envelope alone: every message from another domain arrives in
`{erx_origin, D, ...}` and no local one does, so a record without the
envelope is from the owner's own domain, and no other domain can send
one. A reference is unique among every reference its runtime makes,
so two callers never meet on a tag. The owner counts these records
against no limit and keeps one only while a keeper holds it, a lock
that waits or a read or a write, by its tag; its
reply is a local send, which never suspends and is never refused, so
no reply to the owner's own domain waits in a row. A `cancel` of such
a record, the bridge's at a `flush`, goes to the owner the same way,
naming the record's tag.

**An open such a caller makes is the domain's**, as another domain's
open is that domain's: any process of the domain may use it or close
it, since the processes of one domain are not kept apart from each
other and an open for each process would buy nothing. The owner keeps
with each such open the process that made it, and holds one local
monitor of a process of its own domain while that process has an open
it made, a record a keeper holds or a waiting lock there, whichever
process closes the open; a record a keeper holds counts, so a reader
that holds no open of its own, reading through another process's open,
is watched too. At the process's end the owner ends the opens it
made and no other, each as [Trees](#trees) ends an open, flushes the
keeper of each record of it a keeper holds, a waiting lock's included,
and drops their answers, since no one takes them. A keeper flushed
before it began a record takes nothing for it, so the next line of a
terminal or a pairing's passkey stays for the domain's next reader. What bounds these records is the caller,
which is the domain's own trusted code: an Erlang process's file call
waits for its reply, a program has at most its 16 request slots, and
the bridge keeps its edge's bounds ([The bridge](#the-bridge)). From
rung 4 a record for an owner of its own runtime is a record of the
core, tagged with the core's entry, and the core's count bounds those
records ([Waiting](#waiting)).

**Cancels at rung 3.** Rung 3 runs on Fiasco, where a program has no
signal handler, since `sigaction` refuses one
(`liberx/program/signal.h`), and no `exec`, so no program sends a
cancel. Rung 3 serves no record lock: a lock's wait must end at a
caught signal and at an `exec` ([Waiting](#waiting)), so locks are
built once Fiasco has both
([plan.md](plan.md#order-of-work-file-requests)). Until then a lock
call is refused: `fcntl`'s `F_GETLK`, `F_SETLK` and `F_SETLKW`, and so
`lockf` (`musl/src/misc/lockf.c`), answer `EINVAL`, as every command
`erx_prog_fd_fcntl` does not serve does (`liberx/program/fd.h`), and
an owner answers a `lock` or `getlock` record `ENOTSUP`
(`erlang/apps/erx_files/src/erx_fs_owner.erl`, `run/3`'s last
clause). Rung 3's cancels are the
sender's, for the records on wait entries of a caller that ended; the
bridge's, at every `flush` ([The bridge](#the-bridge)); and the draw
connection's, at a flush of a program's `kbd` or `mouse` read it
relayed to the display
([design-display.md](design-display.md#the-draw-connection)).

The sender runs with the process flag `async_dist` set, under which no
send, link or monitor towards a busy domain suspends it:
`erts_dsig_prepare` marks such a process's signals to pass the busy
state (`beam/dist.c:3467`), and `erts_dsig_send` suspends only a
sender that does not (`:3880`). Its frames go onto the connection's
queue past the busy limit, and the domain's pools bound them: a
server that stops reading holds at most `file_records` records of the
domain on work entries and as many on wait entries, 2 MiB with their
bytes, and one `cancel` for each of the latter, in the client domain's
memory. The sender goes on taking records for every
other domain, and no handler, bridge or caller sends to the
connection, so a handler goes on with its program's calls on `/tmp`,
its signals and its exit. Nothing is refused, so nothing is sent again
and the records keep their order. The sender learns of an owner's end
by one monitor of the owner, made with its first record there and kept
until the owner ends, which the flag keeps from suspending too; so a
record at an owner already monitored crosses alone, and its reply comes
back alone, with no monitor signal in the caller's wait. The monitors
held are one for each live owner pid the domain's records have named:
with the namespace's grants, one for each live tree the domain has sent
to, as an owner is a tree's and lives as long as the tree. Each counts
256 bytes of the owner's runtime's `peer_held` for the connection, 4 MiB,
or 64 KiB, room for 256 links and monitors, where the owner is the
system domain's ([design-domains.md](design-domains.md#the-peer)). Past
it, that runtime answers the monitor with a `DOWN` at once, after the
record it follows has reached the owner, and the sender answers that
owner's records `eio` as at its end: such a record may have run, and the
owner keeps its row and any open it made until its grant or the
client's connection ends. The hop through the sender costs a
message each way inside the domain, 1.6 us each by the lean path's
stamps ([The ladder](#the-ladder)), on records that cost 39 to 72 us
at rung 3; record lanes remove the sender with the hop.

The two directions differ for a reason. A domain bounds what it queues
towards a server by its one count, so the flag is enough; an owner
answers what its clients send, and a client that stops reading could
make it queue without end, so only a refusal, and the row that keeps
the refused reply, bounds an owner's replies.

### Admission

**Two pools for each pair of domains.** A record for another domain
takes an entry from one of two pools its domain has at that domain,
each of `file_records` entries, whichever of its callers made the
records and whichever owners there take them: **work entries**, for
records an owner answers within its own work, and **wait entries**,
for records whose answer waits on another party: a `lock` that asks to
wait, as `fcntl`'s `F_SETLKW` and `lockf`'s `F_LOCK` do, and a read or
a write a tree's keeper holds until an event, as a stream file's read
waits for bytes a device or a person has not sent yet
([design-files.md](design-files.md#serving-the-erx_fs-behaviour),
"Waiting requests"). A lock's wait flag decides its pool, so a lock
that asks to wait takes a wait entry even when it will be granted at
once, since nothing before the lock table knows. A read or a write
goes on a work entry, and only its tree learns where its answer comes
from. **A tree's callback says which of three it is**:

| The callback answers | When | The owner |
| --- | --- | --- |
| its result | the tree answers in the callback | replies |
| `{work, Keeper, Request}` | another process of the tree answers it from its own work on a medium, every wait of which has a deadline: a medium's volume process, its raw process | hands it to the keeper on the entry it came on, whichever pool that is |
| `{wait, Keeper, Request}` | the keeper answers when an event comes that no deadline bounds: a key, a line, a record from a peer, a driver taking bytes | hands it to the keeper if it came on a wait entry, and answers it `held` if it came on a work entry |

Neither answer has begun anything (rule 3 of "Waiting requests"), and
a keeper keeps both in one `erx_fs_waits` set and answers, flushes and
ends them by the same rules; only where the record may wait differs.
A `held` record gives the keeper nothing, and the sender, at that
reply, frees the work entry and sends the same record again on a wait
entry, where the tree's answer is handed to the keeper, or is the
record's reply at once if the bytes came meanwhile. So the pool
follows from what the tree does, with no mark on a file or an open to
keep in step with it.

What the two keeper answers cost from another domain:

| Record | Round trips between the domains | A write's bytes carried | Entries held |
| --- | --- | --- | --- |
| `work`: a read or a write of a medium | 1 | once | its work entry, until its keeper's answer |
| `wait`: a read of a stream | 2: the record, `held`, the record again, its reply | twice | its work entry for one round trip, then a wait entry until the event |

Both add one local hop in the serving domain, the owner's message to
the keeper and the keeper's answer, H each way
([What each call costs](#what-each-call-costs)), the price of a slow
medium delaying only the records on it. The second round trip is paid
only where the record then waits for an event, whose time it does not
compare with. A medium's read or write never pays it and never takes
a wait entry: it is admitted as a stored file's read is, and leaves
the wait entries to what waits for an event. Every record
for another domain passes one point in its domain before it is sent, and that point alone
keeps both pools: the domain's sender while records travel as
messages, at rungs 3 and 4 ([Crossings](#crossings)), and the core
once they travel on record lanes, where the core's entries for that
domain are the pools and the lane has a position for each. A
record's tag names its entry, so the owner reads from the record which
pool it came on. A record for an owner of its own domain takes no
entry: at rung 3 its caller sends it directly, tagged with a reference
of its own ([Crossings](#crossings)), and from rung 4 the core's count
of records at each owner of its runtime bounds it ([Waiting](#waiting)). A record takes its entry when it is sent and gives it
back only at its reply, or at its owner's, the owner's domain's or the
connection's end. A `cancel` takes no entry and frees none, so a
cancelled record keeps its entry until its owner answers it, which its
keeper does at once for a record of which nothing has begun, a waiting
lock always ([design-files.md](design-files.md#locks)). A record
that finds every work entry taken waits at that point, in the order it
came, and is sent when a reply frees one; so does a held record sent
again that finds every wait entry taken. So no sender has a count of
its own, no record from erXos's runtime is refused for a pool, and
none is dropped.

**No work entry waits for another party.** An owner answers a record
on a work entry within its own work: a read of a stored file, a
`stat`, an unlock, a lock that does not ask to wait, a read or a write
a keeper does as its own work on a medium, a read or a write its tree
would hold until an event, answered `held`, and a `close`, after the
effects already begun of the records held on its open
([Trees](#trees)), each end once the owner, its keepers and its medium
have done their part, and a medium is a part of the owner's work,
never another party, because every wait on it has a deadline. The records that can
wait for another party never hold a work entry, so a domain's work
entries at a server always come back, whatever its programs wait for
there. Sixteen programs waiting for a lock that a seventeenth holds
leave the domain's reads and `stat`s free to go, and the holder's
unlock, which is what ends their wait, finds a work entry as any
record does; sixteen reads of keyboards held at a display leave every
window's draw writes free to go.

**An owner that stops answering ends.** A domain's work entries at a
server are shared by every owner there, so a slow owner delays the
domain's records for the server's other owners once it holds them all.
What bounds that is the recovery the owners already have, not a
mechanism of this design. The owners of a serving domain are that
domain's own trusted code, and every wait an owner makes on a device
or a peer has a deadline
([design-recovery.md](design-recovery.md#requirements), "Every wait
ends"): F2FS and FAT wait for each block request at most 40 s, and a
request past it ends the volume
([design-f2fs.md](design-f2fs.md#processes-and-ownership)); a keeper
that answers `work`, a medium's volume or raw process, waits for each
request through the window proxy at most 40 s, and a request past it
ends that process ([design-drives.md](design-drives.md#time-and-memory)),
whose end answers `EIO` to every record it held; `/tmp`
waits for nothing. An owner's end answers `EIO` for every record in
flight at it and frees their entries ([Waiting](#waiting)), and its
supervisor starts it again. So a hung medium holds a domain's work
entries at its server for at most its owner's or its keeper's deadline, and every other
server's records go on meanwhile. An owner that stops answering while
it waits for nothing, a loop in its own code, is a bug of its domain,
and nothing in this design bounds it, as nothing bounds the same loop
in any other process of that domain. Pools for each owner would keep
the other owners going in that case, but a record lane's positions
are the pair of domains' pools, a position for each entry
([design-domains.md](design-domains.md#record-lanes)), and the number
of owners in a domain is not fixed, so the ring would need positions
for owners that come and go: a mechanism bought for a bug.

**What stays bounded is the records that wait for another party.** A
domain has at most `file_records` of them at one other domain, locks
and held reads and writes together, and, from rung 4, as many at one
owner of its own runtime; at rung 3 its records at an owner of its own
domain are bounded by their callers, as all its records there are
([Crossings](#crossings)). A held read or write past them waits in its
domain for a wait entry, holding no work entry, and is sent when an
answer frees one; a wait entry is freed by the event the record waited
for, a cancel, its open's close or its caller's end. That is a limit a
caller can meet. A window keeps one read of `kbd` and one of `mouse`
held at its display
([design-display.md](design-display.md#the-draw-connection)), so a
session has the input of eight windows at one display held at once;
a ninth window's reads wait in the session until another window's
read is answered, and its keys and pointer records queue at the
display meanwhile, within the window's bound on its queue. Eight
windows' input for each session at each display is the bound this
design accepts: a grant's `windows` quota is 1 unless its row states
more (`abi/services/windows.txt`, `windows_default`), and every app is
a session of its own, so no consumer named today has nine windows with
input at one display. When one does, the display answers a session's
input for all its windows on one read of one file, so a session holds
two reads at a display however many windows it has, which removes the
bound where a larger wait pool for the display would only move it.
Waiting is the one
answer a blocking read can take that tells no lie, since it has no
error for a full pool; its cost is that a read past the pool waits on
the held ones, so where a held read's bytes come only after such a
read is answered, both wait until a cancel, a close or a caller's end
breaks the chain, where a POSIX system lets every read wait.

A lock has an error for this. A lock that asks to wait and finds every
wait entry taken does not wait for one: it takes a work entry with its
wait flag, and the lock table answers it in the step that takes it,
granted if it conflicts with nothing and `ENOLCK` if it must wait,
the error FreeBSD gives for a lock request past a system's limit
(`lib/libsys/fcntl.2`, `ENOLCK`). Waiting in the client for a wait
entry would deadlock where no POSIX system does: the program that
holds the lock sixteen others wait for may itself ask for a second
lock before it unlocks the first.

The owner's limits are the same number: it keeps at most
`file_records` rows for each other domain on work entries and as many
on wait entries ([Trees](#trees)), and none for its own domain. Only a
sender that breaks the protocol passes one, and is answered `EAGAIN`
([Refusals and error results](#refusals-and-error-results)).

**`file_records` is the one bound on records.** A grant has no bound
on records of its own, and no facet narrows the pools. The quantities
a tree service's facet takes in `abi/services`, `max_request`,
`in_flight`, `reductions`, `period_ns` and `max_heap_size`
(`abi/services/files.txt`), bounded a grant's process and its 9P2000.L
messages, and go with them. What stays is `files_max_frame_min`, the
least frame a domain that takes records accepts, since a read's reply
or a write's record carries up to 64 KiB in one frame. Two bounds of a
grant that are not records stay too: its opens, at most 4,096
([Trees](#trees)), and its share of 256 held locks in the lock table
([Record locks](#record-locks)), which are state a lock table keeps,
not records in flight. The bridge keeps its own bounds for its edge
([The bridge](#the-bridge)).

### The file gate and the file thread

A runtime that runs programs or holds record lanes has one **file
thread**, a worker that waits in the kernel, steps the core and
replies; its waits also take the bells of its record lanes. Its
runtime binds each such bell to the file thread itself
([design-domains.md](design-domains.md#record-lanes)), so a ring
reaches the thread's wait as a caller does: a delivery to a thread
joins its queue of senders and its open wait takes it
([design-kernel.md](design-kernel.md#irq-objects), "Delivery"),
where a delivery to the runtime's group would wake an executor,
which never steps the core, and leave a quiet server's records
unanswered. On Fiasco the file thread runs at its band's base, and a
bell that another domain rings is bound to no thread above the base,
so a server of the driver band, as the storage domain is, binds its
record bells to its file thread and no ring reaches the urgent level
([design-fiasco.md](design-fiasco.md#urgency), "What reaches the
urgent level"). In a session the port
driver makes one **file gate** for each image when it makes the
image's channel (`erx_gate_create`), binds it to the file thread with
the image's **incarnation** as its label (`erx_gate_bind`), and passes
it into the image's space with the right to call and no other
(`erx_cap_pass`); the startup message names it. A file call is one
`erx_ipc_call` by the calling thread: the record's words go in the
message, the file thread takes them with the gate's label
(`erx_ipc_wait`), steps the core under the label's image and answers
with `erx_ipc_reply_wait`, the one kernel call that both replies and
waits for the next caller. These are the calls of
[design-kernel.md](design-kernel.md#ipc-gates) as written: a gate
bound to a worker, one gate for each client so the label is the
client, a reply before the next receive, and a caller that is a
worker, as every thread of a program that makes a file call is. The
message has no item and neither side reserves a slot for one, so no
capability passes
([design-kernel.md](design-kernel.md#passing-capabilities)).

**Who binds to the file thread.** The file thread reads its own
handle with `erx_thread_self` once, before its first wait, and
publishes it to its runtime under the handshake of its start, as the
gate worker reports its bind. The handle stays private to the file
thread's module, which offers a gate's bind with an image's label and
a record bell's bind with a lane's, never the handle itself, so that
module alone keeps the two sets of labels apart. The handle is the
thread's borrowed own-task handle, which another thread of the space
may use for a bind; it has no generation
([design-fiasco.md](design-fiasco.md#thread-creation), "Thread
handles"), so it is kept only because the file thread lives as long
as its runtime and never ends while the handle could name another
thread. Every label a bind gives is below `gate_label_end`, the
widest a gate's label is on every kernel (`abi/erx_abi.txt`), which
the Fiasco bind holds to its own `fiasco_gate_label_end`.

The gate is the one way a record enters a core from a program. The
file thread never waits for anything but its next caller: a record the
step cannot answer gets the reply `wait`, and the thread goes on.

**A runtime that runs no programs**, as the storage and media domains
are, has its file thread all the same, made in the same place: ERTS's
erXos layer starts it when the runtime starts, before any connection
is up, so it already waits in the kernel when the first
`connection_up` binds a record bell to it, and there it takes only
bells, since no image has a gate. Its file core is laid out at the
first image's start or the first bell's bind, so a runtime that holds
neither never spends the core's bytes. It sits at seat 0 of the
run and, on Fiasco, at its band's base, as in a session. **Hosted
mode** has no record lanes: it runs one runtime, whose owners its core
reaches through its port, and it refuses gates; two cores over one
lane are a host test of their own, in one process over shared memory
([Tests](#tests)).

**An image's incarnation.** The core's caller table, which holds
images and, at a server, client domains' record lanes alike
([The serving core](#the-serving-core)), gives an image an
entry, an index and a **generation** that rises each time the index is
given out, and the pair is the gate's label. A lane's bell is bound
with its entry's pair in the same way, so a label names one caller,
an image or a lane, never both. The step takes a record
only when the label's index holds a live entry of the label's
generation, under the core's lock, and answers `EINVAL` otherwise,
with nothing run. So a record the file thread received from an image,
and stepped only after that image ended and a new one took its index,
reaches neither image, and an image's exit needs no ordering against
the file thread's receive. An index
whose generation reaches the largest the label holds is retired and
never given out again, as a capability slot retires before its
generation wraps; the label's width is a limit of `abi/erx_abi.txt`
([design-fiasco.md](design-fiasco.md#message-gates)). A session's core
holds at most `session_file_images` images at once, one pool that its
live programs and those that ended with records in flight share, which
the generator derives as twice `programs_quota` (`abi/erx_abi.txt`),
64; a start past them finds no index and is refused with `ENOMEM`.

The file thread is a worker, so it sits at seat 0 of its runtime's run
([design-runtime.md](design-runtime.md#cpus-and-threads)). On Fiasco a
program's threads, workers too, take their seats in the same run,
their domain's (`liberx/backend/fiasco/service.c`,
`service_sched_param`), so a call and its reply stay on one CPU unless
the calling thread set its affinity. A session runs at the base level
or the app level and its programs at the app level, and on Fiasco a
thread that leaves a wait takes its CPU at once from a thread of its
own priority or a lower one
([design-fiasco.md](design-fiasco.md#bands)), so the file thread runs
as soon as it is called. A call from a thread on another CPU costs a
wake across CPUs each way, 8.1 us on the board, and is on the
[watch list](track/performance).

### Waiting

A record the step cannot answer is with its owner, and waits in the
core as an entry of the **records in flight**: the record's operation,
a **generation** that rises each time the entry is reused, the
references the record took (a count on its description), the owner it
went to, and its **destination**, an image's request slot and the
record's number, the Erlang process that called, or, at a server, a
client domain's record lane with the record's position and generation
there. Records from all three are entries of the one table. The entry's index
and generation are the record's **tag**, which the owner's reply
carries back. A core keeps, at one other domain and at each owner of
its own runtime, at most `file_records` records on work entries and
as many on wait entries, the locks that wait and the reads and writes
its owners answered `held`, which on record lanes are its domain's
pools ([Admission](#admission)); a further record waits in the core
for a work entry, a further held record for a wait entry, and a
further lock that asks to wait takes a work entry and is answered at
once. At an owner of its own runtime a record moves to a wait entry as
it does at another domain: the owner answers it `held` and the core
hands it on again.

To `liberx` the gate's reply is `wait`, and the thread waits for its
request slot's reply in a **closed** wait, as for every request in
flight: the file call's one send records the request as the thread's
obligation (`erx_op_hold`) before its gate call and lets go of it once
the reply is taken, so while the record waits no handler runs on the
thread, no `siglongjmp` leaves the call and an `exec` waits for it
([design-programs.md](design-programs.md#invariants), P6, P7 and P12).
The wait sleeps on the thread's wake word with the value it read
before checking its slot (P6), so a reply that arrived before the
gate's `wait` reached the thread is taken at its first check. A signal
whose action ends the program ends it at once; a caught one waits for
the reply, so a file record is no more interruptible than a Linux read
of a regular file, with one exception, FreeBSD's: a caught signal ends
a lock's wait, as FreeBSD's `fcntl` ends an `F_SETLKW`
(`sys/kern/kern_lockf.c` sleeps with `PCATCH`), so a program can time
a lock out with `alarm`.

**Cancelling a waiting lock.** The thread that waits for the lock
cancels it itself, from its own wait, by the path every signal already
takes to a waiting thread: whoever raises a signal, the event executor
for a report or `SIGALRM`, another thread by `pthread_kill`, bumps the
waiting thread's wake word and wakes it
([design-programs.md](design-programs.md#signals-in-liberx), "Waking a
thread"), and the wait's loop, which checks the thread's pending
signals at every wake, finds it. So no raiser knows of locks, and the
one gate call is made by a worker, the only kind of thread the kernel
lets call ([design-kernel.md](design-kernel.md#ipc-gates),
"Executors"). At a wake that finds a caught signal pending that the
thread does not block, while its record is a lock on a wait entry and
no cancel has been sent for it, the file call's send, still the gate's
one caller, sends the core a `cancel` naming the request slot and the
record's number, and the thread goes on waiting. The cancel takes no
slot of its own, and the step answers it in the gate's reply, the
status 0 alone whatever it found: it acts
only on a slot waiting with that number, and queues for the owner a
`cancel` naming the record's tag, behind the record, as it does at a
caller's end ([The serving core](#the-serving-core), "A `cancel` goes
behind its record"); a slot
already `kept` with that number, a lock granted while the cancel was
on its way, is left as it is. The lock table answers the tag's waiting
lock at once with `EINTR`, since a waiting lock has begun nothing, and
that answer, a reply like any other, frees the wait entry and reaches
the slot's cell; an owner that has granted the lock already finds no
waiting row for the tag and does nothing, and its grant reaches the
cell instead. The thread's wait stays closed until one of the two
replies, so no wait is abandoned (P12). A grant is returned as a
grant, whenever the signal came. At `EINTR` the call has no request in
flight, so its wait is now an open one, of the first row of
[design-programs.md](design-programs.md#signals-in-liberx)'s
"Interrupted calls": the thread's pending handlers run there, and the
call answers `EINTR` if one of them was installed without
`SA_RESTART`, and otherwise sends the lock again, as FreeBSD's `fcntl`
restarts an `F_SETLKW` after a handler with `SA_RESTART`
(`lib/libsys/fcntl.2`, BUGS). A stop signal under its default action is not caught and sends
no cancel, so the lock's wait goes on through a stop, as POSIX asks.
A program that times a lock out with `alarm` therefore installs its
handler with `sigaction` and without `SA_RESTART`, as on FreeBSD; musl's
`signal` sets `SA_RESTART` (`musl/src/signal/signal.c`).

**An `exec` cancels a waiting lock** by the same path. Its quiesce
waits for every closed region under way to end
([design-programs.md](design-programs.md#exec), step 2), and a lock's
wait would end only at a grant that may never come. So at the
quiesce's start `liberx` bumps each other worker's wake word and wakes
it, as a raiser of a signal does, and a worker whose closed wait is a
lock on a wait entry sends its `cancel` as at a caught signal. At the
`EINTR` its region ends, and it waits at the region's entry in an open
wait, holding nothing, as every worker that would enter a region does
during a quiesce. If the `exec` goes ahead, the old image ends there;
if it is refused, the worker is unparked and sends the lock again.
FreeBSD's `execve` does the same: it single-threads the process with
`SINGLE_BOUNDARY` (`sys/kern/kern_exec.c`), which aborts each other
thread's interruptible sleep with `ERESTART` (`sys/kern/kern_thread.c`,
`weed_inhib`), and a lock's sleep is one.

**The reply cell.** A program's data area has, before its slots, one
page of **reply cells**, one for each request slot. A cell holds a
reply record and, last, a **sequence word**. A cell cannot be full and
has no order to keep, so a record's reply is never owed and never
waits for room in a lane. The session alone decides from its own
record of a slot; it never reads a cell, which the program can write.

**Publishing a reply.** One step completes a waiting record, under the
core's lock, and writes everything the program will read: a read's
bytes into the data slot, the reply record into the cell, and then,
with a release store, the record's number into the cell's sequence
word; the slot becomes `kept` in the same step. The step's caller then
rings the program's doorbell, the channel's
([design-programs.md](design-programs.md#the-channel)). `liberx` marks
a slot waiting, with the number it sends, before its gate call. The
program's event executor, at the doorbell, looks at the cells as it
looks at both lanes: for each slot marked waiting it loads the cell's
sequence word with an acquire load, and a word equal to the slot's
number marks it answered and wakes its requester. The requester copies
its reply and its bytes out, and only then frees the slot for the next
call, whose number is one past the cell's, so a cell that still holds
the last number is never taken for the next record's reply. A gate
call that fails without an answer leaves its record's fate unknown, so
its slot is never freed again in that image, and no later record on
it can take that record's reply. Every write into an
image's data area is made inside a step under the lock, so the cells of
one slot are written in the order of their records, and the step that
ends an image's entry runs before the port driver unmaps the image's
data area, so no step writes into an area that is gone or given to
another image. The port driver unmaps it only when the input task
takes the image's end from the hand-on queue, behind every record the
image queued, so nothing the input task takes reads an area that is
gone ([The serving core](#the-serving-core), "A caller's area outlives
its queued records because its end is queued behind them").

**A request slot's states.** The core keeps, for each of an image's 16
request slots, the sequence number of its last record and one of three
states. `liberx` keeps no count of its own: a record's number is one
past the number its slot's reply cell holds, the last record the core
answered there, since only a record the core takes moves the slot's
number and a refused one changes nothing. So the two sides' numbers
cannot part, whatever a refusal or a cancelled call left. A new
image's area is new memory, whose cells hold 0, so its first record on
each slot is number 1, as its fresh entry expects, and a `fork`'s
child, whose image is new, starts where its entry does.

| State | A record with the same number | A record with the next number | The owner's reply |
| --- | --- | --- | --- |
| `kept`: answered, the reply kept | the kept reply; nothing runs | it runs; the kept reply is dropped | cannot happen |
| waiting | `wait`; nothing runs | `EINVAL`; a slot has one request | the reply is written to the cell and kept; the slot is `kept` |
| no record yet | cannot happen | it runs | cannot happen |

A record with any other number is `EINVAL`. Only equality with the
last number and its successor is compared, modulo 2^32, so a counter
that wraps changes nothing. So a call runs once. The case that needs
it is a call the kernel ends before its reply: on Fiasco a pause of the
program's space ends a blocked call with a cancel status, and
`liberx`'s stub makes the call again after the resume
([design-fiasco.md](design-fiasco.md), "The pause"). If the file thread
had taken the first call, the second finds the slot `kept` or waiting
and runs nothing, so a `write` at the description's offset lands once
and a `read` advances it once.

**A waiting record ends once**, at its owner's reply or at its owner's
end, and each of the other ends only detaches it.

| What ends | In that step | Later |
| --- | --- | --- |
| the record, at its owner's reply | the core looks the tag up among the records in flight and takes the reply only for a live entry of that generation, from the owner the record went to, for that operation, with a count no larger than asked; it finishes the record (an offset advanced, a turn passed on, an open's description made), publishes the reply and frees the entry | a reply that fails the lookup is dropped and counted |
| an image, at its exit record | each of its entries loses its destination, and for each that has no `cancel` yet the core queues for its owner a `cancel` behind the record, which takes no entry and has no reply of its own, while a record its owner answers `held` later is not handed on again; the image's entry ends, and the core queues the image's end behind all of them, at whose take the port driver unmaps the image's data area | the reply still comes into the core, by the reply lane or the owner's `erx_file:reply/2`, never to the ended caller, and is finished there alone: nothing is written into an image's area, an open it made is closed again, and the entry is freed |
| an Erlang caller | the same, at the process's end, which the core learns from the resource's monitor | the same |
| a client domain's record lane, at a server | the same, at the connection's end, which the runtime hands its core in a step at `connection_down` before it unbinds the lane's bell, and the runtime lets the lane go when the input task takes the lane's end ([design-domains.md](design-domains.md#connections)); and every open of that domain ends, as at its grant's end ([The serving core](#the-serving-core), "Grants and opens are rows of the core") | the same: nothing is written into a lane that has ended |
| an owner, its domain or the connection to it | every entry at that owner answers `EIO` and is freed, and every description on it answers `EIO` from then on | nothing reaches a freed entry |
| an owner row of a session's core, at its process's end, however it ends | the same step: each record of it not yet answered, queued, in the process's mailbox or held, answers `EIO` into its live image's cell, that image's doorbell rung, or, its image ended, is finished, and the ended image's index comes free with its last; each later record for that owner, on its tree or on a description of its opens, is answered `EIO` by the step and never queued | nothing reaches the ended process; a reply that comes is dropped |

A change an owner made stays made, and a record whose reply is lost
answers `EIO` and is never sent again. The one record that arrives
twice is a program's, sent again with the same number after a pause,
which the slot's states answer without running it.

### Descriptions

An `open` makes one **description**, a row of the caller's core. It is
the one home of an open file's state, for a file of any tree:

| Field | What it is |
| --- | --- |
| the file | a node of a tree this core holds, by the handle of the open record the tree keeps for it, or an owner open, by the owner that made it and the 64-bit number that owner gave it in its answer |
| the offset | one for every open that shares the description |
| the status flags | `O_APPEND` and `O_NONBLOCK` |
| the access mode | fixed at the open, checked at every read and write |
| **the authority** | the rights (`ro`, `rw` or `rx`) of the namespace entry the open's path resolved through, narrowed as the entry is, and for a directory its place below that entry's root |
| the lock generation | its tree's, at the open, for a tree this core holds ([Record locks](#record-locks)) |
| the shares | the count of opens, in any caller, that name it |
| **the turn** | whether a waiting record is using the offset, and the count of waiting records that name the description |

The authority is fixed at the open and is not the access mode. An
`fchmod`, an `ftruncate`, a change of times or of an extended
attribute through a description needs `rw` in its authority, whatever
mode it was opened with, and answers `EROFS` otherwise. A path from a
directory's description, `openat`'s descriptor, starts at that
directory and resolves over the own table of the program that names
it, never over the table the directory was opened through. A directory
handed to a program whose table is narrower therefore reaches only
what the receiver's table reaches. Resolving over the opener's table
would make a passed descriptor a second source of authority beside the
receiver's table: a starter, or any program that hands a descriptor
on, could widen what the receiver reaches past the grants its table
names, and the table would no longer be the one place that says what a
program can reach
([design-files.md](design-files.md#narrowing-for-a-program), F9).
Because the place is a path, a path from the descriptor follows the
name, not the directory: once the directory is renamed, `openat` from
it resolves its old path, which answers `ENOENT` or reaches whatever
now has that name. POSIX keeps the directory; the departure is weighed
in [POSIX: what is kept, and what is
weighed](#posix-what-is-kept-and-what-is-weighed). A `dup`
costs no request. A spawn, a fork and a passed descriptor add a share
to the same description, so one offset serves them all and the
authority travels with it.

Offsets live with the caller's core. A read or a write at the
description's offset becomes a positioned record with the offset the
description holds, and the reply's count advances it. An open made for
appending carries the flag to its owner, which places the bytes at the
file's end inside its own step and answers where they landed, and the
description takes its offset from that. A record that uses the offset
and must wait takes the description's **turn** in the step that
answers `wait`: while the turn is taken, every later record that uses
the offset waits behind it in the order it arrived, and the turn
passes on when the record completes. A positioned read or write takes
no turn. A description lives while a share or a waiting record names
it, so a `close` sent while another thread's record waits removes the
open at once and frees nothing the waiting record uses; the
description ends, and its owner's open is closed, when the last
waiting record completes.

**A directory's place costs its own length.** The place a directory's
description holds is text, the absolute names its path reached, and
the core keeps it in a chain of cells of 128 bytes, 120 of them text,
from one cell set of its own, cut from the core's reserve when a
directory is opened and given back to the set when the description
ends ([Pages, cells and ordered lookups are one module
each](#the-file-core)). A session so holds memory for the places its
programs hold at once, each at its own length rounded up to a cell: 31
cells a page, so 64 directories of places under 120 bytes take three
pages. A row of `ERX_PATH_MAX` beside each of the 2,144 descriptions
would be 8.4 MiB of every session, whatever its programs opened, since
erXos commits a runtime's memory when it is mapped
([design-bench.md](design-bench.md), the `mmap` row). The set keeps
the pages it cut until the core ends, so what a session pays is its
peak, at most one cell chain of `ERX_PATH_MAX` for each description.
An open of a directory whose cells need a page the reserve does not
hold answers short before it opens anything, as every step that takes
pages does. A path from the place gathers the text once, into one
buffer of the core, for its resolution.

An image names a description only through its **open table**, the
rows of which each name one description and carry the image's
incarnation. An image's open is numbered as a grant's open is: the
row's index in the low 32 bits and its generation, which never starts
again, in the high 32, so a closed number names no later open and
another image's number names nothing.

**The table's rows.** A session's core has `session_file_opens` rows
and as many descriptions, which the generator derives as twice
`prog_fds_max` and a reserve of three for each program of the programs
quota, `session_file_reserve`: 2,144 rows, 96 of them the reserve. A
program's image holds at most `prog_fds_max` rows, as many as it has
descriptors, and an open or a share that would take one more answers
`EMFILE`. The programs together hold at most the table less the
reserve, in rows and in the descriptions their requests made, and an
open or a share past that answers `ENFILE`, whichever program asks.
The session's own Erlang has no limit of its own: it holds whatever
the programs leave, the reserve at least, and a full table answers it
`ENFILE` too. The reserve keeps room for the Erlang's own opens: the
three standard descriptors of each program, which `rc` opens through
it for a redirection, so a program that fills the pool never makes
the session's own opens fail. The shares of those opens into a new
program's image are that program's rows, counted in the programs'
pool like any other, so a start while the programs hold the whole
pool is refused with `ENFILE`, and the starter sees the reason.
Two programs can fill the pool between them, which is the point of a
pool: a program may hold up to its full limit while the others are
small. This is FreeBSD's split
([kern_descrip.c](https://cgit.freebsd.org/src/tree/sys/kern/kern_descrip.c?h=release/15.1.0),
`fdalloc` and `_falloc_noinstall`): `EMFILE` at the per-process limit,
`getmaxfd`'s smaller of `RLIMIT_NOFILE` and `kern.maxfilesperproc`, and
`ENFILE` at the system's pool, `kern.maxfiles`, from which a process
without `PRIV_MAXFILES` is held back by a twentieth. The Erlang is that
privileged holder. Three things differ. FreeBSD counts the privileged
holder's files in the users' share and erXos counts only the
programs', so the Erlang's opens never lower the programs' count,
though an Erlang that holds rows past its reserve leaves the programs
fewer free rows than their pool. FreeBSD's pool counts open files,
which are descriptions, while erXos's counts rows as well, so a share
into a program at the pool, a descriptor passed or a start's, answers
`ENFILE` where FreeBSD's `dup` and `fork` never do: what it gains is
that the Erlang's reserve is a count of rows, the one thing a program
could otherwise spend through shares that make no description; what
it breaks is a program that passes a descriptor while the programs
hold the whole pool, which gets an errno POSIX does not list for that
call. And a refused request answers `ENFILE` before `EMFILE` when both
apply, in FreeBSD's order. A description is the only row
that names its file: an owner open is named by one description, made
when the owner's answer makes the open, and there is no second table
of opens beside the owners' own. An owner open's description holds
the owner and the owner's own number, never a row of the caller's
grant tables: a grant's open table is a serving core's row, made only
on a live lane, and a session's core has none. Its authority comes
from the namespace entry, narrowed. A share is an open of the
table, so a description's shares are the opens that name it. When the
last share goes, by a `close` or its image's end, the description
ends with it: a node's open record is clunked, which frees a node
already unlinked, and for an owner open the core queues a `close` of
the owner's number to that owner, which the hand-on gives it only
while it lives. A description refused once the owner's answer made
its open, for a write through an entry that is not `rw`, an image
that ended, the programs' pool or a full open table, queues that close the same way. A record on an owner's
tree goes to the owner the description names: over the record lane to
the core of another domain's owner, or through the core's port to an
owner of its own runtime, never to a program's handler, so a
description shared with a child outlives its parent's handler. The
owner numbers its own opens, and the description keeps that number; a
reply finds its record by the record's tag ([Waiting](#waiting)).
Once that owner has ended, so has its open, and
every record on the description but its `close` answers `EIO`, as an
open the server ended does. An open the handler makes on a place it
serves is the handler's, and no record on it reaches the core
([The handler's places](#the-handlers-places)). `fstat` and every other
record on a node of a tree the core holds is answered from the tree in
the step, the core encoding `getattr`'s reply head from the tree's
attributes, with `dev` from the description's entry and the user and
group `/tmp` gives every node, 0, the domain's one user, whatever
image asks ([design-tmp.md](design-tmp.md#operations)); on an
owner open it goes to the open's owner with the open's number, and
the description keeps no attribute of its file.

### One resolver

Resolution has one implementation: a C17 pure function of the core,
with the contract of
[design-files.md](design-files.md#resolving-a-path), that takes a
table, a working directory, a path and where it stands and returns the
next action: a run of names to walk on an entry, a link to read, the
place it reached, the empty root, or that no entry places the name,
which is `ENOENT`. A namespace table is a value the core holds,
replaced whole at a mount, a bind or an unmount, and every table the
core holds is the whole namespace of its caller: the domain's, and for
each program its **whole table**, its narrowed table joined with the
session's own names, which its handler makes and sets
([The handler's places](#the-handlers-places)). An entry names its
provider: a tree of this core, an owner's pid and the number of a
grant the owner made for this domain, or a row of the session's facet
map, below. A program's narrowed entry keeps its starter's provider
and adds a narrower root and rights of its own, so two entries on one
provider still differ where they should.

**An entry's provider crosses as one kind.** The table an image's start
carries gives each entry its provider's kind, a value of
`abi/erx_abi.txt`'s `file_provider_kind`, from which the build
generates the C enumeration and the Erlang macros alike, so the kind
has one name on both sides:

* `tmp`, `release` and `bin`, the three trees of this core, whose
  actions the step performs: `/tmp`, the provider `prim_file` names
  `core`, the release slice, which it names `release`, and the
  session's commands at `/bin` ([Fixed trees](#fixed-trees)). The
  kind names the tree, so an entry needs no field of its own for it,
  and a tree's files' `dev` follows from it;
* `grant`, an owner's grant by its pid and number, whose records the
  core hands to the owner;
* `row`, a row of the facet map by its key, the provider itself: a
  facet's, `{facet, Name}`, the `/svc` directory's, `{facets, svc}`,
  and one for each tree of the session's export, on which the join puts
  the export's names
  ([design-files.md](design-files.md#narrowing-for-a-program));
* `ended`, an entry whose provider has gone, which the step answers
  `EIO` itself, as `prim_file` answers it;
* `handler`, one of the two names whose opens a program's handler
  makes, `/dev/tty` and `/dev/draw`
  ([The handler's places](#the-handlers-places)).

`erx_program:provider_kind/1` is the one place an Erlang provider
becomes a kind: one clause for each provider a program's whole table
holds, `core` as `tmp`, `release` as `release` and `bin` as `bin`, `{grant, _, _}` as
`grant`, `{facet, _}`, `{facets, svc}` and an entry on an export tree
as `row`, `ended` as `ended` and `handler` as `handler`, and none for
anything else, so a provider `prim_file` gains fails the start with a
`function_clause` until it is given a kind, and never crosses as
another. `{own, ...}` has none: only the system domain mounts a tree
it serves itself (`erx_ns:mount_own/2`), and the system domain starts
no program. An EROFS image is no provider of a program's table: the
narrowing puts a program's entry on it on the session's export, an
owner of the session's runtime whose `erx_erofs` reads the image, so
it crosses as the `row` of that image's export tree
([design-files.md](design-files.md#narrowing-for-a-program)).

An image's table is set at its start: the start call carries it with
the image's working directory, user and group, so no live image is
ever without one. A table is an immutable value, shared by a fork and
kept alive while a resolution in flight holds it; the core counts its
holds and hands it back to its maker at the last. One call replaces an
image's table whole, for the one later change, a program's window,
which stands the window's `/dev` in
([design-files.md](design-files.md#narrowing-for-a-program)): a
resolution already in flight keeps the table it holds. `chdir` changes
the image's working directory, not its table.

**A table's bounds.** A narrowed table holds at most
`ERX_NS_MOUNTS_MAX`, 64, entries, as every table does
([design-files.md](design-files.md#namespaces)), and the join adds at
most `ns_join_max`, 9, a count fixed by the join's rule: the export's
four names at `/dev` or its one `dev`, its two names at `/etc`, `/bin`
and the handler's two names
([The handler's places](#the-handlers-places)). A program's whole
table therefore holds at most the two together, 73, the bound
`abi/erx_abi.txt` derives from the two limits and the core is built
for, so every narrowing the shell can make starts. A start or a
replace whose table is over the bound, or whose count disagrees with
its entries, is refused whole, `EINVAL` with nothing made, and no
table is ever cut short. A table is memory of the session's runtime,
charged to the session's budget as the runtime's own memory is.

What a table cannot hold is the session's live state: which grant
serves a facet now, with what rights and of which interface, which
facets of the `svc` interface `/svc` lists, and which grants the
session's export serves now. So the core holds a second value beside
the tables, the session's **facet map**, which `erx_facets` makes from
the registry and the session's Erlang replaces whole when a facet
comes or goes or an export tree starts, held as a table is. Its rows
are the plain entries `erx_facets:table/1` makes of each symbolic
provider at that moment, each a grant with its rights, its point below
the row and the two marks its interface gives, `windows` and
`links none`: one entry for the row of each facet the registry holds,
or none when that facet's grant serves no tree; one for each export
tree's; and for the
`/svc` row the view's entry on the session's `erx_procfs` and one for
each tree or described file of a facet of the `svc` interface
([design-service-namespace.md](design-service-namespace.md#the-directory-svcname)).
The map has at most one row for each name the registry holds, one for
each export tree and one for `/svc`, so it is bounded by the registry,
and the `/svc` row by the `svc` facets and the files the schema
declares for each.

**A row is found by its key, never by a number.** A row's key is its
provider, `{facet, Name}`, `{facets, svc}` or an export tree's, as
`erx_facets:row_key/1` writes it in the external term format; the
handler writes a `row` entry's key into the table with that function
and `erx_facets` writes each row's with it, so a key has one encoding
on both sides, and its bytes are table memory, charged as the table
is. The map is sorted by key, and the core finds a row by comparing
keys as bytes, a binary search of the map for each `row` entry a
resolution reads, and never interprets one. A key needs no assignment, so the map and the tables are made
apart, in any order, and no replacement of the map can move, reuse or
retire what a table holds: a table that outlives any number of
replacements still names the provider it named, and reaches whatever
the registry holds for it at the next resolution. A key the map holds
no row for is a provider the registry or the export holds nothing for,
a facet not installed yet or lost or an export tree unmounted, and the
entry is `ended`, as `erx_facets`
answers it; so a facet the registry does not hold needs no row, and the
bound above holds.

**One rule reads a row.** At each resolution, an entry of the kind
`row` stands for what its row places beneath the entry's root, as a
program's narrowing narrows an entry
([design-files.md](design-files.md#narrowing-for-a-program)): at the
entry's point, the row's deepest entry whose point leads to the root,
its own root moved down by the rest, which is the entry a resolution of
the root within the row reaches; below it, each row entry whose point
lies below the root, that much below the entry's point; no other.
So two of a row's entries never stand at one point: an entry narrowed
to an app's `/svc/NAME` stands for the app's tree, never also for the
view's directory above it, and one narrowed to a described service's
`/svc/NAME` stands for the view there with the service's files below
it. Each takes the lower of its rights and the entry's, bit by bit.
The entries a row stands for then take their places among the table's
own as any entry does: the longest mount point decides
([design-files.md](design-files.md#resolving-a-path)), and a row's
entry that would stand at exactly the point of another entry of the
table is left out, that entry being the one there, as
`erx_facets:table/1` leaves the `/svc` expansion at a point its table
holds. So an entry at `/` takes nothing from a row, a mount at
`/svc/NAME` stands for that name in place of the row's entry there,
and a row's entry below another entry's point wins below it, as a
deeper mount does. A row whose entries place nothing at or below the
root, or a key the map holds no row for, makes the entry `ended`. A
row's entry marked `links none` follows no link
([design-files.md](design-files.md#resolving-a-path)), the mark read
from the row at each resolution, never from the table; and a program's
resolution leaves out a row's entry marked `windows`, as if its table
had no entry there
([design-files.md](design-files.md#narrowing-for-a-program)). These are
the rules of `erx_facets:table/1` and `program_table/1`, which stay in
the tree as their oracle, and the gate's step, `place`, `open` and
`table` all read the image's table through this one rule. So a facet
installed after a program starts, a facet replaced under its name, a
change of the `svc` facets `/svc` lists and a mount over one of them
reach every program at its next resolution, with no table replaced.
The join itself reads nothing live: which of the export's names stand
where, and whether a program has `/bin`, follow from its narrowed table
alone, so the handler makes them once, into the whole table
([The handler's places](#the-handlers-places)).

The step runs the resolver over the calling image's table, and
`prim_file`'s NIF runs it over the domain's for an Erlang caller. An
action on a tree the core holds is performed in the step. An action on
an owner's tree becomes the record's place, and the record goes to the
owner; a reply that stopped at a link or short of its names goes back
into the resolver when it arrives. The empty root is answered in the
step, as [design-files.md](design-files.md#resolving-a-path) makes it,
and a name no entry places answers `ENOENT`. A program's open whose
path ends at one of the handler's names is answered `elsewhere` with
that name, and nothing else of the resolution leaves the step.

**One rights function.** What an entry's rights and a file's mode allow
a caller, `read`, `write` and `exec`, is one C17 pure function of the
core, the contract of
[design-authority-ux.md](design-authority-ux.md#the-rights-function).
The step answers `access`, and the image check of a map request
([design-programs.md](design-programs.md#file-objects)), with
it, and `erx_file_remote:allows/3` is that function called through
`prim_file`'s NIF, so `access` with `X_OK`, the long listing's `x` and a
start read one implementation whichever side asks.
`erx_path`, the same contract in Erlang, stays in the tree as the
oracle the C function is tested against, and ships in no image.

### Fixed trees

Two trees of the core never change while the core holds them, so the
core serves them with none of the state a tree that changes needs: no
node rows, no holds, no fills from an owner, no change reports. A
write, a create, a `remove`, a `rename` or a `link` into one, a
`chmod`, a `chown`, a `utimens` and a `truncate` answer `EROFS`, as
they do through a read-only entry.

* **The release slice** is the table every runtime builds from the
  boot image's index at its start, over the release's pages, which the
  runtime maps read-only
  ([design-runtime.md](design-runtime.md#files)). The core reads it
  through the pure functions of `include/erx/release_fs.h`, the ones
  `prim_file`'s NIF uses for the runtime's Erlang: a walk, a lookup, a
  file's inode and a directory's listing. A file's attributes, its
  type, mode, inode and size, come from one more pure function there,
  `erx_release_fs_attr`, which both callers use, so the modes the
  release reports, 0444 for a file, 0555 for a program entry and for a
  directory, have one source. A description of a release file holds
  its index in the table, and a `read` copies from the mapped page into
  the gate's slot. A file is opened only once it has passed the
  release's check, the runtime's one table of checked flags
  ([design-runtime.md](design-runtime.md#files)): a step that meets an
  unchecked file changes nothing and answers short with the file's
  index, the file thread runs `erx_release_check` outside the core's
  lock, sets the flag and runs the step again, and a file the check
  refuses answers `EIO` with the check's diagnostic; so the first open
  of each file in a runtime stalls its session's file thread for the
  file's hash, once. A release directory's description holds its place,
  as a `/tmp` directory's does, and its listing is the table's names
  below it with the mount points merged, as every listing of the core
  is ([design-programs.md](design-programs.md#descriptors-and-files)).
* **The session's commands** stand at a program's `/bin`, joined there
  as [design-files.md](design-files.md#narrowing-for-a-program)
  states: one sorted list, which the session sets in its core once, as
  it starts, merging the names of its Erlang commands,
  `erx_shell_namespace:commands/1`, with the program entries of the
  release slice's `bin`, a command first where both hold a name, as the
  shell resolves it
  ([design-programs.md](design-programs.md#what-a-program-can-start)).
  The core keeps the list for the session's life and never merges
  again: a lookup is one search of it and a listing reads it in order.
  A file of it has mode 0555, so `access` with `X_OK` finds it as
  `posix_spawnp` searches, and a directory 0555 ([decision
  23](#decisions-taken)): a release program's file reads as the
  same program reads in the release slice, and an Erlang command's file
  has no bytes, size 0. A spawn's or an exec's path that resolves into it
  names a command or a release program, which the handler starts by
  its name ([The handler's places](#the-handlers-places)).

A fixed tree's files have their own `dev`, one for each tree, which
follows from the entry's kind, so the start's table carries none for
it, and no owner's tree takes it, and an
inode the tree gives: the release's from `erx_release_fs_inode`, and
`/bin`'s from a name's position in its list, which is fixed for the
session's life. An open of a fixed tree is a description of the core
like any other: it counts against the program's `prog_fds_max` and the
programs' pool, passes to a child as a share, and a `MAP_SHARED` of it
maps the object read-only, since the file cannot change ([Mapped
files](#mapped-files)). A `read` copies from the mapped page into the
gate's slot, and a `getdents` writes the names into the slot, which
`liberx` copies into the caller's buffer, two copies each.

**A fixed tree's file in the code cache.** The session keeps a file
object of a file by its identity and version
([design-programs.md](design-programs.md#file-objects)), which for a
grant's file are the server's domain, the grant's tree, the qid path's
numbering, the qid path and the `data_version`. A fixed tree's file has
none of these: its bytes are a file of the boot image, which nothing
changes while the session runs. Its key is the release file it reads,
`{release, Inode}` with the inode `erx_release_fs_inode` gives, and
the use, with no version, since none can change: a release program
reached at `/bin/NAME` and the same program reached through the
release slice have one key and share one object, and two release files
never share one. A key of a grant's file and one of the release are of
two shapes, so neither ever matches the other. An Erlang command's
file of `/bin` has no bytes and no release inode, so no object is made
of it. The image check is made on every request whichever key it has
([The handler's places](#the-handlers-places), "What the session
resolves for a program").

### The handler's places

A program's handler makes opens of two names, and serves nothing else:
an open of `/dev/tty`, which it makes into a terminal's description at
the relay ([design-programs.md](design-programs.md#the-terminal)), and
an open of `/dev/draw` that would otherwise reach the session's shared
`/dev` or a facet the session mounts at exactly `/dev`, at which it
gives the program a window
([design-files.md](design-files.md#a-programs-window)). Each is an
entry of the kind `handler` in the program's whole table, at exactly
that name ([decision 22](#decisions-taken)), and the step sees it
only for an open whose path ends there: every other call, every other
path through the name and every listing resolves as if the table had no
entry there, as the `windows` rule leaves a display's facet out
([One resolver](#one-resolver)). So the file at `/dev/tty` is the
export's, whose `stat`, `access`, `chmod` and listing the export
answers as an owner, and a `stat` of `/dev/draw` before a window
answers `ENOENT`, as the shared `/dev` holds no `draw`. Every other
place a program reaches the core resolves and answers.

**One table, made once.** At a program's start its handler makes the
program's whole table with `erx_prog_handler_core:joined/3`, from the
narrowed table alone: the export's `/dev` at `/dev` where the narrowed
table has no entry there, and one entry on the export at each of the
export's names below a grant at `/dev` or `/etc`; the session's
commands at `/bin` where the narrowed table has an entry at its root
and none at exactly `/bin`; an entry `handler` at `/dev/tty` where the
export's `tty` stands at that name; and one at `/dev/draw` where the
entry the table places `/dev` on is the export's `dev` or a facet the
session mounts at exactly `/dev`, the two places at which an open of
`draw` gives a window
([design-programs.md](design-programs.md#the-handler), "A window at
the first open of `/dev/draw`"). Any other entry at `/dev`, a windowed
parent's own `/dev`, a grant mounted there by its handle or the release
slice narrowed to `/dev`, takes `draw` as it takes every name the
export does not serve, so its table has no `handler` entry there. The
start carries the table to the core, and a window replaces it once with
`joined/3` over the window's `/dev`, which places `/dev` on the
window's tree and so leaves no `handler` entry at `/dev/draw`. Nothing
else makes or changes a program's table: the join reads nothing live,
since every facet's grant and every export tree's are read from the
facet map at resolution ([One resolver](#one-resolver)). The handler
keeps the narrowed table, from which a child's is narrowed, and
resolves no path itself: every resolution of a program's path, the
program's own calls and those the session makes for it, runs the
core's resolver over the program's one whole table. So no second table
exists for a call to be answered by, and a name the core answers
`ENOENT` is one the program's namespace does not hold.

**Gate first, and the gate's resolution is the only one.** Every path
call goes through the gate, and every call on a core open. The core
resolves a path call over the image's whole table and answers it in
the step: on a tree of the core by its action, on a grant by the record
it hands to the owner, on an `ended` entry `EIO`, at the empty root as
[design-files.md](design-files.md#resolving-a-path) makes it, and
`ENOENT` for a name no entry places. Only an open whose path ends at an
entry `handler` is answered `elsewhere`, with the name it reached,
`tty` or `draw`: the core has changed nothing and writes nothing else
back. The resolution that reached the name is the call's one
resolution, with its one count of 32 links, one `TRAILINGSLASH`, one
set of operation flags and one table, and the contract of
[design-files.md](design-files.md#resolving-a-path) holds for it whole;
what crosses to the handler is its result, a name of a closed set, and
the handler resolves nothing. A link another thread changes, or a
working directory another thread moves, after the step has answered
changes nothing of the call. `liberx` then sends on the channel:

* for `tty`, the open by that name with the call's flags, which the
  handler makes into a terminal's description, a handler open;
* for `draw`, the request `window`, which the handler answers `ok` once
  the program has a window, the one it opens then or one it already
  had, or with the refusal it decides before opening anything
  ([design-programs.md](design-programs.md#the-handler)), and on `ok`
  `liberx` opens `/dev/draw` through the gate with the call's flags,
  where the table now places `/dev` on the window's tree: an ordinary
  open of the tree's `draw`, a description of the program's image on
  the export's grant for that tree, read and write as the tree's `draw`
  opens. It opens that name, never the call's path again, which another
  thread may have changed since the step answered: the step's answer
  was the name, and the name is what the program asked to open. `liberx`
  repeats an open once: a second `elsewhere` for the same call, which
  only a fault of the table can give, answers `EIO`.

The handler makes an open of `tty` only where the table it set holds an
entry `handler` there, and answers `window` only where it holds one at
`/dev/draw` or the program already has its window, which a second
thread's `window` racing the first finds; it answers any other
`EINVAL`, so a program that skips the gate and names `tty` on the
channel reaches only what its gate would. The handler is no owner of the core, so the core hands it no
record, and a window's `draw` is the export's file, so a program holds
one kind of descriptor for it, whichever open made it.

**What follows from it.**

* A link to a handler's name needs no rule of its own. With `/tmp/l` a
  link to `/dev/tty`, an open of `/tmp/l` reads the link, reaches the
  entry and answers `elsewhere` with `tty`; a `stat` of `/tmp/l`
  answers the export's `tty`.
* Only an open reaches the handler, so `chdir`, `rename`, `link`,
  `symlink`, `mkdir` and every other path call at a handler's name are
  the export's, which answers as its tree does: `ENOTDIR` for a
  `chdir` to `/dev/tty`, `EEXIST` for a new name there. The channel
  carries no path call but the open of `tty` and `window`.
* A name the core cannot place is missing. The table is the program's
  whole namespace, so `ENOENT` from the step is the answer, and the
  empty root, `/` with the names of its mount points in a program
  narrowed away from `/`, is a read-only directory the step lists.
* A `rename` or a `link` is decided in the step from where its two
  paths resolved, each path's own lookup first, as FreeBSD's
  `kern_renameat` looks both paths up before the file system compares
  their mounts and `kern_linkat` looks the new name up before it
  compares them (`sys/kern/vfs_syscalls.c` of FreeBSD 15.1, lines
  1742-1764 and 3800-3830), and its lookup answers `EROFS` for the
  last name of a `CREATE`, a `DELETE` or a `RENAME` on a read-only
  mount (`sys/kern/vfs_lookup.c`, lines 1373-1376 and 1481-1484): a name the call
  removes or makes through an entry that takes no write answers
  `EROFS`, a `rename`'s two names and a `link`'s new one; then two
  paths on other trees, or through entries of other rights, answer
  `EXDEV`; two on one tree through entries of the same rights are
  performed. So `rename` from an `rw` entry to a read-only one on the
  same tree answers `EROFS`, as `prim_file` answers it, and `link` from
  a read-only entry to an `rw` one answers `EXDEV`
  ([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)).
* The handler opens no directory, since its names are files, so every
  path call starts at `/`, at the working directory or at a directory
  open of the core, and takes the gate.

**Which calls take the gate.**

| The call | The way |
| --- | --- |
| A path call: `open`, `stat`, `lstat`, `access`, `mkdir`, `unlink`, `rmdir`, `rename`, `link`, `symlink`, `readlink`, `chmod`, `chown`, `utimens`, `truncate`, `chdir` and the `at` forms of each | the gate; an open answered `elsewhere`, the open of `tty` or `window` on the channel |
| A call on an open of the core, a window's `draw` among them: `read`, `write`, `readv`, `writev`, `pread`, `pwrite`, `getdents`, `lseek`, `fstat`, `fsync`, `ftruncate`, `fchmod`, `fchown`, `futimens`, `fchdir`, `fcntl`'s `F_GETFL` and `F_SETFL`, and `close` | the gate, answered in the step |
| A call on an open of the handler, a terminal's | the channel; nothing on it goes through the gate |
| A terminal's `ioctl`, a spawn, an exec, a signal, an exit and every other request of the program protocol | the channel, unchanged |

**What the session resolves for a program.** Three things the session
does for a program name a path in the program's namespace: a spawn's
or an exec's image, the file a map request maps
([design-programs.md](design-programs.md#file-objects)), and the rows
`ns` shows. Each goes through the core, over the program's whole
table, so none reads a table of its own:

* The handler resolves a spawn's or an exec's path with the image's
  port control `place`, which answers the place the path reaches from
  the image's working directory, or from the directory open the request
  names, under the same rule as the step. A name of the session's
  commands is a command or a release program, which it starts by its
  name; any other place is a file, which the filler opens.
* The filler opens through the image's port with the control `open`,
  naming the place `place` answered: the entry by its mount point and
  the names below its root. The core finds the entry at that mount
  point in the image's current table and takes its rights and `dev`
  from there, never from Erlang, looks the names up from the entry's
  root with no link followed, and opens the file for reading as an open
  of the session's Erlang, a descriptor of `prim_file`'s `core`
  provider. For code it first makes the image check with the rights
  function's `exec` ([One resolver](#one-resolver)): the file is
  regular, and the entry and the file's mode allow it. The filler opens
  so on every request, whatever the code cache holds, so narrowing, the
  image's sealing and the execute bit hold on a cache hit as on a miss.
* `ns` renders a program's rows from the control `table`, which
  answers the image's whole table as the step resolves it, through the
  one rule of the facet map: a facet's entry with its grant's lesser
  rights, a lost facet's `ended`, `/svc`'s entries as its row places
  them, a display's left out
  ([design-authority-ux.md](design-authority-ux.md#one-function-for-each-surface)).

**The `open` control is the start's own answer.** `place` and `open`
are two steps, and a program, another thread of it or another program
may change the namespace's files between them. The `open` control's
answer is authoritative: it opens what the place names when it runs,
under the entry's rights then, so the image check is made on the file
the start takes. A name removed since `place` answers `ENOENT`, a name
made a link since answers `EMLINK`, as FreeBSD answers an `O_NOFOLLOW`
open of a link (`vn_open_vnode`, FreeBSD 15.1's
`sys/kern/vfs_vnops.c`), and a name whose file was replaced starts the
new file if it passes the check, each the start's own error or image,
none counted as a fault. A window's replace changes
only the entry at exactly `/dev` and the entry `handler` at
`/dev/draw`, neither of which a start's path takes, and the `open`
control names its entry by mount point rather than by position, so it
finds the same entry, with the same rights, in either table.

**One number space for each way.** A file object of `liberx` names its
open by its **way** and a number: a core open, the 64-bit number of
the image's open table, its index in the low half and its generation
in the high ([Descriptions](#descriptions)), which only the gate
carries; or a handler open, the 16-bit number the handler gave, which
only the channel carries. The way is fixed by the side that answered
the open, and every call on the object goes its way, so no number is
ever read in the other side's space: the gate never carries a
handler's number and the core's open table answers only its own.
`dup` and `FD_CLOEXEC` stay `liberx`'s own, and a `close` that sends a
record sends it the object's way
([design-programs.md](design-programs.md#descriptors-and-files)).

Where the program protocol carries a core open, in the startup
message, in a spawn's, an exec's or a fork's request and in a `{dir,
Open}` start, it is `{core, Index, Generation}`, and the startup
message's `core` descriptor adds the description's access to it; the
row and the generation are two `u32`s, never one `u64`, since the
protocol's profile takes every `u64` for a capability
([design-abi.md](design-abi.md#program-protocol)). It is an
identifier, not a capability: it names an open only in the table of
the image the core looks it up for, which the port or the gate the
request arrived on selects and no field of the request names, and a
number that image's table does not hold answers `EBADF`. Knowing
another image's number reaches nothing.

**The working directory has one keeper, the core.** An image's
working directory is plain names in its row of the core
([One resolver](#one-resolver)). `chdir` goes as any path call,
through the gate, where the step resolves it and sets the working
directory when it lands on a directory; a `chdir` to one of the
handler's names reaches the export's file, which answers `ENOTDIR`,
and the handler answers `ENOTDIR` to `fchdir` of a terminal's open.
No control sets or reads the working directory: the step alone writes
it, and `place` reads it inside the core. `fchdir` of a core open goes
through the gate, where the step sets the working directory to the
place the directory's description holds. Every answer to a `chdir` or
an `fchdir` carries the new working directory as absolute text.
`liberx` makes both calls under its one `chdir` lock and writes the
text `getcwd` answers from that answer under the same lock, so
`getcwd` names the directory the core keeps. `liberx` names that text
in a spawn's or an exec's request, so the next image's start carries
its starter's working directory.

**A core open passes to a child as a share in the core.** A spawn, an
exec and a fork name each core open they hand on as `{core, Index,
Generation}`, and the handler passes those numbers into the next
image's start. The start's step looks each up in the starter's open
table, the starter being the image whose channel the request came on,
adds a share of its description to the new image's table and answers
the new numbers, each with its description's access and never more,
which the startup message carries in its `core` descriptors
([design-programs.md](design-programs.md#the-startup-message)). A
share refused refuses the start with its own error: `EBADF` for a
number the starter does not hold, `ENFILE` past the programs' pool and
`EMFILE` past the new image's opens. A share's receiver is always a
program's image: the core refuses one into the session's Erlang, which
would take a row outside the pool. The handler names
the starter by the label it reads from the starter's own port, never
by a field of the request. A spawn's own opens, `posix_spawn_file_actions_addopen`'s, are
opened through the gate first, as any open is. The session's Erlang
starts a program the same way, sharing opens of its own image, the
descriptors of `prim_file`'s `core` provider, so `rc`'s `>/tmp/out`
hands the program a share of the shell's description. A handler's
open passes to a child as a handler open, by its 16-bit number. So a
starter hands on only what it holds, and a description outlives each
image that holds it: an `exec` stops only the old image, whose end
lets go of that image's shares alone, and the children it started live
on ([design-programs.md](design-programs.md#invariants), P9).

**What it costs.** A call that lands on a tree of the core costs what
the counting rows give it, the release slice and `/bin` as `/tmp`: one
kernel call, one step, no Erlang message, which is T + S, with P for a
path ([What each call costs](#what-each-call-costs)); one that lands on
a `grant` entry adds its record's hand-on to the owner and the owner's
reply ([Waiting](#waiting)). A `read` of a release file makes two
copies, from the mapped page into the gate's slot and from the slot
into the caller's buffer, against the one copy the least needs, which
a read that makes one copy would reach
([plan.md](plan.md#order-of-work-file-requests)). On the channel the
same calls cost a handler's round trip each, 9.7 us for an `lseek` to
28 us for an `open` under HVF (the record `bench/2026-12-18-untar-profile` of erxos-history), and `posix.pipeline`'s `grep`, about
eight calls on each file of `/bench/tree`, is 30 times Linux's on the
board by the board record `bench/2026-12-18-posix-1x20` of
erxos-history; with the release slice in the core its calls take no
round trip, and its cost a file under HVF falls from 154 us to about
20 us, an estimate from `/tmp`'s figures that the counting rows bound
and the benchmark measures. Only an open of the handler's two names
pays more than a call of the core: one gate call answered `elsewhere`,
its step under 1.4 us by estimate (`file_tmp_elsewhere_leg` in
[track/performance](track/performance)), and the channel request; the
open that gives a window makes one more gate call, the open itself,
once in a program's life. The handler resolves nothing, so no port
control is made for any of them. The counting rows below fail above
these figures.

| Operation | Conditions | Counted | The figure |
| --- | --- | --- | --- |
| `stat` and `open` of a path of three names in the release slice, from `/` | | the program's gate calls; the core's steps; channel requests; Erlang messages in the session; the handler's port controls | 1; 1, 2 at a file's first open in the runtime; 0; 0; 0 |
| `fstat`, `lseek`, a 4 KiB `read`, `getdents` and `close` of an open of the release slice | | gate calls; channel requests; copies of the bytes | 1 each; 0; 2 for the read and for `getdents`, 0 otherwise |
| `grep` over `/bench/tree`, as `posix.pipeline` runs it | | channel requests; Erlang messages in the session | 0; 0 |
| `stat` and `access` with `X_OK` of `/bin/NAME`, and `getdents` of `/bin` | | gate calls; channel requests | 1 each; 0 |
| `stat` and `getdents` of `/`, and `stat` of `/x`, in a program narrowed to `/tmp` | the empty root | gate calls; channel requests; the answers | 1 each; 0; the root, its two names `dev`, which the join adds, and `tmp`, `ENOENT` |
| `stat` of a path below a facet's mount that the session has lost | | gate calls; channel requests; the answer | 1; 0; `EIO` |
| `open` of `/dev/tty`, and of `/tmp/l`, a link to it; `stat` of each | | gate calls; channel requests; port controls | 1; 1; 0 for each open; 1; 0; 0 for each `stat` |
| `open` of `/dev/draw` in a program with no window, then a second `open` of it | the display grants the window | gate calls; channel requests; port controls | 2 and 1; 1 and 0; 0 |
| `getdents` of `/bin` twice, and `stat` of `/bin/NAME` | after the session's start | merges of the commands list | 0 |
| a spawn of `/bin/NAME`, and an exec of `/rel/bin/NAME`, the release slice bound at `/rel` on an `rx` entry | the code cache holding the program's object from an earlier `PROT_EXEC` map of it (a spawn of `/bin/NAME` makes none) | port controls; opens the filler makes; channel requests; objects filled | 1 and 2; 0 and 1; 1 each; 0 |
| `ns` of a program | | port controls; resolutions in Erlang | 1; 0 |

**Tests of the boundary.**

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| One table (programs suite) | `stat("/bin/ls")`, `open("/dev/null", O_RDWR)` and `getdents` of `/` and of `/dev` answer as `joined/3`'s table makes them, with no channel request | the handler sets the narrowed table in the core in place of the whole table: `stat("/bin/ls")` answers `ENOENT` |
| The step's rules are `erx_facets`'s (Erlang, over the core's host build) | for generated narrowed tables, registries and paths, the step's answer over the whole table and the facet map `erx_facets` makes agrees with `erx_path`'s over `erx_facets:program_table/1` of the same table and registry, and the domain's with `erx_facets:table/1`'s: a display's facet, a lost facet, a facet granted read-only under an `rw` mount, a facet installed after the start, one replaced under its name by another interface's, `/svc` with a described service and an app's tree, programs narrowed to each one's `/svc/NAME`, a table with an entry at `/` beside `/svc`, `/dev` and a facet's mount, a mount below `/svc` at a facet's name and an entry marked `links none` among them | seeded apart: the step reads a row when the table is set, not at each resolution: a display installed after the start is reached; the step keeps a row's entry at another entry's point: the mount below `/svc` loses its name to the facet; the step leaves out a row's entry below any other entry's point: under the entry at `/`, `ls /svc` lists nothing and the facet's mount reaches `/`'s tree; the narrowing takes the row's shallowest covering entry: the program narrowed to the app's `/svc/NAME` lists the view's records in place of the app's tree; the step takes `links none` from the table: a link in a service tree reached through `/svc` is followed |
| A row by its key (host, the core with a program driver's controls) | a program's table names facets `b` and `d`; the map is replaced by one that adds `a` and `c` and drops `d`, then by one that holds `d` again on another grant: after the first, `b`'s mount reaches `b`'s grant and `d`'s answers `EIO`; after the second, `d`'s reaches the new grant, with the table never replaced | the core finds a row by its position in the map: after the first replacement `b`'s mount reaches `a`'s grant |
| Names no entry places (programs suite) | in a program narrowed to `/tmp`, `stat("/")` answers a read-only directory, `getdents` of `/` lists `dev` and `tmp`, and `stat("/x")` answers `ENOENT`, none on the channel | the step answers the empty root `ENOENT`: `stat("/")` answers `ENOENT` |
| The release slice in the core (programs suite) | `find /bench/tree` and `grep` over it print what the same commands print on the host's copy of the tree, with no channel request | the release tree's listing ends one name early: `find`'s output lacks a file |
| One mode for a release file (host, the core and `prim_file`'s NIF over one table) | `stat` of a file, a program entry and a directory answers 0444, 0555 and 0555 from both | the core sets its own mode for a program entry: the two disagree |
| `/bin`'s precedence and its modes (programs suite) | with a command and a release program of one name, `getdents` of `/bin` lists it once, `access("/bin/NAME", X_OK)` succeeds, and a spawn of `/bin/NAME` starts the command | the merge puts the release program first: the spawn runs the program |
| Narrowing on a fixed tree (programs suite) | a program narrowed to `/bench` read-only reads `/bench/tree/f`, and a `PROT_EXEC` mapping of a release program through that entry answers `EACCES`; through an `rx` entry it maps | the step takes a release file's rights from the tree, not the entry: the read-only entry's mapping succeeds |
| The image check on a cache hit (programs suite) | after a program maps a release program for code through an `rx` entry, a second program narrowed read-only to the same place is refused `EACCES` for the same file | the filler skips the `open` control when the cache holds the object: the second mapping succeeds |
| One rights function (host) | AU1's property test of `erx_file_remote:allows/3` runs through the NIF on the C function; `access` with `X_OK` in the step answers as it does | the C function drops the owner's `r` bit from `exec`: a file of mode 0011 passes `X_OK` |
| A handler's name through a link (programs suite) | with `/tmp/l` a link to `/dev/tty`, `open("/tmp/l", O_RDWR)` opens the terminal; `stat("/tmp/l")`, `symlink("x", "/dev/tty")` and `rename("/tmp/a", "/dev/tty")` answer the export's `tty`, `EEXIST` and `EXDEV`, with no channel request | seeded apart: the step answers an entry `handler` `ENOENT`: the open fails; the step sees an entry `handler` for every call: the `stat` goes on the channel |
| The gate's answer is final (programs suite) | one thread opens `/tmp/l` in a loop while another makes `/tmp/l` a link to `/dev/tty` and then to `/tmp/f`, in turn: each open opens the terminal or `/tmp/f`, none fails | `liberx` sends the program's path on the channel in place of the name the step answered: the handler answers `EINVAL` |
| A window's `draw` is its tree's (programs suite, a stand-in display) | a program with no window opens `/dev/draw` twice from two threads at once: one window, and two core opens whose `fstat` and `write` take the gate and no channel request; its child, spawned keeping `/dev`, opens `/dev/draw` on the same window with no channel request; a program whose `/dev` is a grant mounted by its handle opens that grant's `draw` and gets no window | seeded apart: `joined/3` puts the entry `handler` at `/dev/draw` under every `/dev`: the program on the mounted grant gets a window; the handler answers `window` `EINVAL` once its table holds no entry there: the second thread's open fails |
| The window's open is of `/dev/draw` (programs suite, a stand-in display that holds its answer to a window until the test lets it go) | with `/tmp/l` a link to `/dev/draw`, a program with no window opens `/tmp/l`; while the stand-in holds the window, another thread makes `/tmp/l` a link to `/tmp/f`; the open returns a descriptor whose `fstat` is the window tree's `draw` | `liberx` opens the call's path again after `ok`: the open returns `/tmp/f` |
| A start's open is its own answer (programs suite) | in a home the manifest marks `exec`, one thread spawns `/h/a` in a loop while another renames `/h/b` over `/h/a` and makes `/h/b` again: each spawn starts `a`'s program or `b`'s, none fails | the handler answers `EIO` when the file the `open` control opened is not the one `place` answered: spawns fail |
| One count of links (programs suite) | a chain of 32 links alternating between `/tmp` and `/data`, starting at `/tmp/l0`, ends at a file: `open("/tmp/l0", O_RDONLY)` reads it; a chain of 33 answers `ELOOP` | the resolver starts its count again at each reply from an owner: the chain of 33 opens |
| A trailing `/` from a link's text (programs suite) | with `/tmp/l` a link to `/data/f/` and `/data/f` a file, `stat("/tmp/l")` answers `ENOTDIR`; with `/tmp/k` a link to `/data/d/` and `/data/d` a directory, `stat("/tmp/k")` answers the directory | the resolver lets the last link's text set no `TRAILINGSLASH`: `stat("/tmp/l")` answers the file |
| `EXDEV` from where the paths resolved (programs suite) | `rename("/tmp/a", "/data/b")` answers `EXDEV`; with `/data/back` a link to `/tmp/d`, `rename("/tmp/a", "/data/back/b")` moves it to `/tmp/d/b`; with `/ro` a read-only bind of `/tmp`, `rename("/tmp/a", "/ro/b")` answers `EROFS` and `link("/ro/a", "/tmp/c")` `EXDEV` | seeded apart: the step answers `EXDEV` when one path passes a grant's link: the rename through `/data/back` answers `EXDEV`; the step compares the entries before each path's write check: the rename into `/ro` answers `EXDEV` |
| An entry by its mount point (host, the core with a program driver's controls) | a table whose `/tmp` entry is last is replaced by one where `/dev` has moved behind it; an `open` control for `/tmp` opens with `/tmp`'s rights both before and after | the control names its entry by position: after the replace it finds `/dev`'s entry and the open is refused |
| One keeper of the working directory (programs suite) | `chdir("/data/d")`, then `open("f", O_CREAT)` makes `/data/d/f`; `chdir("/tmp/e")`, then `open("g", O_CREAT)` makes `/tmp/e/g`; `fchdir` of a core directory open on `/tmp/i`, then `open("j", O_CREAT)`; `chdir("/dev/tty")` answers `ENOTDIR`; `getcwd` answers each directory in turn | the step answers `chdir` without setting the working directory: `f` is made in the old directory |
| A description outlives the image that opened it (programs suite) | a program opens `/tmp/f` read-write, writes `abc`, spawns a child with that open as its standard output and execs a program that holds no descriptor of `/tmp/f`; the new image writes one byte to a pipe the child waits on, the child writes `xyz` and exits, the new image waits for it, and `/tmp/f` holds `abcxyz` | the old image's end lets go of every description its table names, whatever their shares: the child's write answers `EBADF` and `/tmp/f` holds `abc` |
| A share is looked up in the starter's table (programs suite) | the spawn of the test above | the start looks a share up in the new image's table: the spawn fails with `EBADF` |
| The ways never cross (programs suite) | a program holds a core open and a handler open whose numbers agree in their low 16 bits, and `fstat` of each answers its own file | `liberx` sends the handler's number through the gate: the core answers `EBADF` |
| A provider crosses as its kind (Erlang, `erx_program`'s start text) | a whole table with an entry of each provider crosses `tmp` for `/tmp`, `release` for the release slice, `bin` for `/bin`, `grant` for a grant, `row` for a facet, for `/svc` and for an export tree, `ended` for an ended entry and `handler` for the handler's two names; `{own, ...}` and an entry of any other shape fail the start with `function_clause` | a catch-all clause: the unknown shape crosses as `handler` |
| A table's bound (host, the core with a program driver's controls) | `joined/3` over a narrowed table of 64 entries with grants at `/dev` and `/etc` and an entry at `/` makes 73 entries, and the start takes them; a table of 74, and one whose count is one more than its entries, are refused `EINVAL` with nothing made | the core's bound is `ERX_NS_MOUNTS_MAX`: the start of 73 is refused |
| A fixed tree's key (programs suite) | a `PROT_EXEC` map of `/bin/NAME`, a release program, fills one object, since a spawn of it maps its image from the boot image and makes none ([design-programs.md](design-programs.md#what-a-program-can-start)); after it, a `PROT_EXEC` map of `/rel/bin/NAME`, the release slice bound at `/rel` on an `rx` entry, fills no object, and one of `/rel/bin/OTHER` fills one | a file of `/bin` keyed by `/bin`'s inode: the map of `/rel/bin/NAME` fills a second object |
| `ns` shows the core's table (shell) | `ns` of a program shows a facet granted read-only under an entry that asked `rw` as `ro`, a lost facet as `ended`, and `/bin` and `/dev` as the join placed them | `ns` renders the handler's narrowed table: `/bin` is missing |

### What a server keeps

**F2FS keeps the data it read.** A file's data blocks stay in the
volume's block cache, `erx_blk_cache`, as a kind of their own, within
a **data share** beside the metadata share, least recently used first
([design-storage.md](design-storage.md#the-metadata-cache)). The cache
is exact by the rule it already has: an entry is what the medium holds
at its address, a write the volume was answered replaces the entry at
each address it covers and a discard removes it, and the volume alone
writes its medium. So a block that was read is not read again until
its share needs the room, and a write that covers a block in part
takes the block's old bytes from the cache. The measurement it answers
is one device read at every `read` call, 45.6 us of a 4 KiB `read`'s
138 under HVF and more on a card. Measured as a throwaway change with
one share for both kinds, keeping the data takes 44 to 74 us off a
4 KiB read of a block read before and 155 us off a 64 KiB one, and
adds 17 us to a read of a block never read, the cache's insert,
ordering and eviction on every miss
([What the first steps measured](#what-the-first-steps-measured)).
That cost falls on a stream that reads a file once; it is on the
[watch list](track/performance) with the profile that splits it.

**A read changes nothing.** No tree of erXos records a read: a read
and a listing leave `atime` as it is, as under `noatime`, on `/tmp`
([design-tmp.md](design-tmp.md#operations)) and on F2FS, which sets it
only at a file's making and at a `setattr`. So a read is answered from
what is in memory with nothing to write, at any owner.

**F2FS's own step is measured before anything is built for it.** With
every block in memory a `stat`'s walk of one name and its `getattr`
take 44.1 us in the volume's steps and a 4 KiB `read` 24.9 us. A step
reads decoded blocks out of the cache's tables and answers from them
anew at every call; the volume keeps no table of names or of
attributes across calls, by a rule of the block cache: "no index
across blocks, such as a name cache or a directory index, is kept,
since one would need invalidating by operation"
([design-storage.md](design-storage.md#the-metadata-cache)). Whether
those 22 us a step are the tables' copies, the decoding or the lookup
itself is not known. [Package 0](plan.md#order-of-work-file-requests) profiles the step, and
what it shows is fixed in F2FS, in Erlang, in
[design-f2fs.md](design-f2fs.md): a cheaper form, or a table of names
and attributes that the volume derives from what a step makes dirty, as
it derives a file's version
([design-f2fs.md](design-f2fs.md#the-interface)), so that no operation
lists what it invalidates.

### Record locks

Record locks are a package of their own, 3b, which lands whole: the
lock table, `fcntl`'s `F_GETLK`, `F_SETLK` and `F_SETLKW` and `lockf`
in `liberx`, and the cancel of a waiting lock at a caught signal and
at an `exec`. It is built once Fiasco has signal handlers and `exec`,
since a lock whose wait neither can end is a lock a program cannot
give up; until then a lock call is refused with `EINVAL`
([Crossings](#crossings), "Cancels at rung 3").

A tree's locks stay in its lock table, `erx_fs_locks`, an Erlang
process beside the tree's owner
([design-files.md](design-files.md#locks)). `lock` and `getlock` go to
the owner as any record does, with the program's `ProcId` in their
`owner` field, which the core writes from the gate's label and a
program's record cannot hold
([The record's binary form](#the-records-binary-form)), and the
owner takes them to the table; a lock that asks to wait travels on a
wait entry, so its wait holds up no other record
([Admission](#admission)). The table keeps each grant's share of at
most 256 held locks, as [design-files.md](design-files.md#locks)
states it; the share's 64 held requests give way to the client
domain's wait entries. One rule of the core keeps POSIX's
obligation that a process's locks on a file end at every close of a
descriptor of it.

A lock is never refused for the kind of open it is asked on. A `lock` or
`getlock` on a description whose open the core made goes to the owner
like any record the core cannot answer, and the owner makes its own open
for that description, an owner open with a handle of its own
([The serving core](#the-serving-core), "Two kinds of open"). The lock lives on that owner
open, so its close, which goes to the owner, ends the lock as at any
owner open, and a lock never outlives the open it was taken on while
other core opens keep the node's row. The lock rows of package 3b state
how the description's row changes kind.

An image's entry has one **lock mark**, its process's. The core sets it
in the step that sends the process's first `lock` record, before the
owner or the table sees the request, and nothing clears it. `liberx`
sends the `close` of a descriptor that leaves its open other
references for every such descriptor, and the core answers it at once
for a process without the mark. For a process with the mark the core
sends the file's owner an unlock of the whole file for that `ProcId`
with the close. The order of the steps under the core's lock is the
order of the calls, so no close slips between a lock's request and the
routing of closes. The mark is the process's: an `exec` carries it to
the next image's entry, and a fork's child starts without it, as it
holds no lock.

A lock table's end ends every open made under it, since the table
alone records which client holds which lock
([design-files.md](design-files.md#locks)). At an owner process the
tree's grant rows go, every open made through them ends, and the
callers' cores answer `EIO` for those descriptions. `/tmp`'s opens pass
no grant, so the tree carries the rule itself: it has a **lock
generation**, which its lock table raises through the core when it
starts, before it takes a request; a description holds the generation
of its open, and a record on a description of an older one answers
`EIO`.

### Mapped files

**A mapping of a file is always of a sealed object.** `mmap` of a file
maps the file's sealed data object, which holds the file's bytes as
they were when it was filled
([design-programs.md](design-programs.md#file-objects)), and never the
bytes the file's owner holds. So no mapping is a second path to a file
that can change, and nothing on the request path knows that a file is
mapped: a record of a mapped file goes to the file's owner as any other
does. Four rules follow from it:

* `MAP_PRIVATE` of any file maps a copy-on-write child of the object,
  writable, or the object itself when the mapping is read-only. It shows
  the file as it was when the object was filled, as POSIX leaves
  unspecified.
* `MAP_SHARED` of a file of a local provider, the release slice or an
  EROFS image, maps the object read-only. Such a file cannot change and
  cannot be opened for writing, so its object is the file: a shared and
  a private read-only mapping of it are the same mapping, and
  `PROT_WRITE` answers `EACCES`, as for every open without write.
* `MAP_SHARED` of any other file, one of `/tmp` or of an owner's tree,
  answers `ENODEV`, whatever protection it asks for and whatever rights
  the caller's grant carries. Such a file can change through another
  open, so its sealed object would be a copy where POSIX promises the
  file. Whether a file can change follows from where it resolves, its
  entry's own provider, which the core already holds, and not from the
  caller's rights.
* Every shared mapping's capability is made without `WRITE`, so
  `mprotect` to `PROT_WRITE` on a shared mapping of a file answers
  `EACCES`.

**What still maps shared.** Memory that is no file maps shared as
[design-programs.md](design-programs.md) gives it: anonymous shared
memory (`MAP_SHARED|MAP_ANON`), one memory object that a forked child
shares with its parent ([design-programs.md](design-programs.md#fork)),
and a window's buffer, the `mem` descriptor that LVGL and `uiprobe` map
([design-programs.md](design-programs.md#the-startup-message)). A
named shared memory object (`shm_open`, `memfd_create`) is no part of
the design; one designed later is a memory object, not a file that can
change, and maps shared on the same terms.

**The trade-off** (principle 5). What it gains is everything a shared
mapping of a changing file needs inside a session: a **mapper**, a
process for each such file that fills a memory object from the file,
serves every read, write and size change of the file while it lives and
writes back the pages programs store to; the session's table of open
files, which finds a file's mapper; the routing of every record on a
mapped file to its mapper, with the change of owner that routing needs;
a copy of every mapped page into the session's object; the session's
mapping quota; and the write-back of stored pages, which Fiasco cannot
support anyway, since the call that reports the pages stored to,
`erx_mem_dirty`, answers `ERX_ENOTSUP` there (FD9). That is one process
kind and one coordination rule fewer on a file call's path
([Owners and coordination rules](#owners-and-coordination-rules)),
and no call's time, since only a mapped file's records would reach a
mapper. `erx_mem_dirty` and `erx_mem_grow` lose their one consumer
([docs/track/kernel](track/kernel)).

What it breaks is every program that maps a file of `/tmp` or of an
owner's tree with `MAP_SHARED`, which sees `ENODEV` at `mmap`. Nothing
in the tree maps such a file: LVGL and `uiprobe` map a window's buffer,
asmjit maps anonymous memory, and the rest are test fixtures.

**musl maps privately.** musl reads time zones, locales and message
catalogs through one function, `__map_file`
(`musl/src/time/__map_file.c`), which upstream maps read-only with
`MAP_SHARED`. Unchanged, it would fail on every file outside the
release slice and EROFS images, and musl takes a file it cannot map
for an absent one: a `TZ` that names a valid zone under `/data` would
give UTC with no error (`musl/src/time/__tz.c`, `do_tzset`), and a
locale's or a domain's messages their untranslated text
(`musl/src/locale/locale_map.c`, `musl/src/locale/dcngettext.c`),
wrong answers that look right. So erXos's musl maps there with
`MAP_PRIVATE`, a change of one flag, in [package 1](plan.md#order-of-work-file-requests).
Its callers only read the bytes, and those that unmap them do so with
`munmap`, which a private mapping takes as a shared one does, so the
file's sealed
object, the snapshot a private mapping shows, is all they need. It
costs nothing for a file of a local provider, whose object is the
mapping either way, and for any other file one fill of a data object,
a read of the file's bytes into memory charged to the program, a few
KiB for a time zone. A file replaced after the mapping is seen only
when musl maps it again, the same with either flag: a time zone's at
the next `tzset` that finds `TZ` changed (`musl/src/time/__tz.c`,
`do_tzset`), a catalog's at the next `catopen`. A locale musl has
loaded is never mapped again: it keeps each locale by name for the
program's life and reuses it at every later change to that name
(`musl/src/locale/locale_map.c:63`), and keeps each message domain's
catalog as loaded (`musl/src/locale/dcngettext.c:157`), so a replaced
locale or translation file reaches only a program started after it.
musl's one other shared
mapping of a file, `sem_open`'s of a file under `/dev/shm` for
writing, is of no file any design serves and is refused with an error
by the refusal of a writable shared mapping; the dynamic linker maps
privately already (`musl/ldso/dynlink.c`, `map_library`).

Among programs that could be ported,
SQLite with `mmap_size` set, LMDB and Berkeley DB's regions map files
shared, and SQLite's write-ahead log maps its `-shm` index shared for
writing; which of them fall back to `read` and `write`, or to memory of
their own, when `mmap` fails is unverified. Shared pages of a changing file come back as a design of
their own, the file-backed object of [docs/track/kernel](track/kernel),
when a program needs them.

### The bridge

A 9P2000.L client or server outside the machine meets it at a
**bridge**, one Erlang process for each edge session, with the codec
of [design-files.md](design-files.md#the-codec). A 9P2000.L fid names
a file the client walked to, opened or not, and goes on naming that
file across a rename or an unlink. Inside the machine the bridge is an
ordinary caller of its runtime's core in one direction and an ordinary
owner in the other, and keeps nothing a record does not already give.

**Serving erXos's trees to an edge**, as the host link's bridge does.
The bridge keeps a table from the edge's fids to descriptions of its
runtime's core, at most 256, and one from the edge's tags to the calls
waiting on them. Each message is one record of the core, or none:

| Message | Record, and what the bridge keeps |
| --- | --- |
| `attach` | an open with no access at the root of the grant the attach's tree names among the bridge's domain's; the fid names it |
| `walk` | an open with no access whose place is the fid's open and the names, none for a clone; its reply's qids are `Rwalk`'s, and the new fid names the open only when every name was walked; a walk whose last name is a link makes a fid that names the link, and one stopped at a link before its last name answers the qids up to the link's and makes no fid |
| `lopen` | an `open` with the access mode, with no names from the fid's open with no access, which is then closed; the fid names the new open |
| `lcreate` | an `open` that creates, at the fid's open and the name; the fid names the new open |
| `read`, `write`, `readdir`, `getattr`, `setattr`, `fsync`, `readlink`, `statfs`, the extended attributes, `lock`, `getlock` | the record on the fid's open |
| `mkdir`, `symlink`, `link`, `renameat`, `unlinkat` | the record at the directory fid's open and the name |
| `rename`, `remove` | `rename_open` from the fid's open to the directory fid's open and the new name, or `remove` of the fid's open: each acts on the name the open was walked to, in the directory it was walked in, only while that name still names the open's node, and answers `ENOENT` otherwise, so it never moves or removes another file ([The file record](#the-file-record)); after a `rename` the fid names the same open, which records its new name |
| `clunk` | `close` of the fid's open, after the fid's waiting calls have ended |
| `flush` | `cancel` of the tag's record, whatever it is: a waiting lock, or a read or a write a keeper holds, is answered at once if nothing of it has begun and otherwise with what it did, and a record its owner answers within its own step is not touched; `Rflush` goes once that record has ended, after its own reply |
| `version`, and the edge's end | every record in flight cancelled and every fid's open closed; then `Rversion`, or the bridge's end |

The bridge keeps for its edge the bounds and orders that
[design-files.md](design-files.md#bounds) gives a grant: at most 64
requests in flight, a `flush`, a `clunk` and a `remove` admitted
beyond them within 128 tags, a later `flush` of one request held and
answered in order, and a fid's number kept until its `clunk` or
`remove` is answered. A `remove` is admitted as a `clunk` is because
it also clunks its fid, so an edge that has 64 requests in flight can
still give fids back. A request beyond 64 that is none of the three
answers `EMFILE`, and a message that would take a 129th tag is
discarded and counted. Its descriptions are NIF
resources of its own process, so its end closes every open it made, as
an Erlang caller's end does ([Waiting](#waiting)), and a reply reaches
only the bridge whose record it answers, which sends it only on its own
edge. A walked fid therefore holds its node, as a fid does today, and
an operation on it after a rename or an unlink acts on that node and
never on what its path now names. Every qid a 9P2000.L reply needs
comes in its record's reply: `Rattach`'s, `Rlopen`'s and `Rlcreate`'s
are the last of the open's list, `Rwalk`'s the list, `Rmkdir`'s and
`Rsymlink`'s the made node's, and `Rgetattr`'s the attributes' own,
with `data_version` ([The file record](#the-file-record)), so a
message stays one record.

At rung 3, before the session's core, the bridge cuts over with the
records inside the machine: its table maps each edge fid to an owner's
open that it made through its domain's sender, the records of the
table above go through the sender as any Erlang caller's do, and at
the bridge's end the sender closes every open it holds and cancels its
records on wait entries ([Crossings](#crossings)). At rung 4 the same table maps
to descriptions of the core, and nothing else of the bridge changes.

**Serving an outside 9P2000.L server to erXos's clients**, as the
host-tree domain's bridge does. The bridge is the tree's owner: it
takes records, keeps grants, opens and records as rows as every owner
does, and holds a fid of its own on the outside server for each open
row. A record on a place is, on the edge, a walk to a new fid, the
operation and that fid's `clunk`. These fids are the edge protocol's
and never a record's.

### The scheduler's leg

No change to ERTS is part of this design. A request answered in C
inside a port's input task still costs 3.8 us under HVF, and its
largest leg, 1.95 us, comes after the reply is written: the end of the
port task, the scheduler's pass to an empty run queue, and
`scheduler_wait` (the sleepers list under its lock, the next timeout
and a clock read, thread progress leaving its active state, the flag
changes, then `erx_park`, a kernel call, and the kernel's switch).
There is no spin in it: the busy-wait counts are 0 on erXos. The
requester on the same CPU waits for all of it, because it runs only
once the scheduler has parked.

What would shorten it is an order, not a faster step: write the reply,
let the requester run, and wind down afterwards. The file thread has
exactly that order: its reply and its wait are one kernel call, and it
has nothing to wind down. So a record the core answers leaves the leg.
The leg stays for every record an Erlang owner answers and for
everything else the channel carries. It is on the
[watch list](track/performance) with the stamps that split it, and a
change to ERTS follows only from what they show.

## The ladder

The end state is decided: one record, one C core in every runtime,
record lanes between cores, and one owner for each tree, which fills
what its core may answer from memory. The ladder is the order of work
toward it. Each rung removes a measured cost, lands alone and is
measured again before the next, and the measurements below are the
evidence for each.

| Rung | What it removes | Where the code is | The evidence |
| --- | --- | --- | --- |
| 1. Fewer requests | a fid's life around a path call; a read request for each kilobyte of a stdio stream | the file protocol, `liberx`, musl | measured: the request by names takes 5.3 us off a `/tmp` `stat` and 30.6 us off a `/data` one; `st_blksize` with stdio's buffer makes a 768 KiB copy 12 reads where `BUFSIZ` takes 207 |
| 2. The missing cache | a device read at every read call | Erlang, the storage domain | measured as a throwaway change: 44 to 74 us off a warm 4 KiB `/data` read and 155 us off a 64 KiB one, 17 us added to a read of a block never read |
| 3. One owner | at a server the grant's process, its fids and their owners' monitors, 9P2000.L's term grammar inside the machine and the calls from the grant to the volume | Erlang, every domain | estimated from the lean prototype, which removed these and the session's path call's and description's processes together and also moved who answers: 30 us off a `/tmp` `stat`, 80 us off a `/data` one. Rung 3 keeps the session's two processes until rung 4, so it is expected to take most of the 80 us off a `/data` `stat` and less of the 30 off a `/tmp` one: the lean path kept `/tmp`'s grant in the session, so its processes there were the path call's and the description's, and the about 25 us the records credit to the processes and the term exchange together is not split between them ([What the first steps measured](#what-the-first-steps-measured)). Each is measured when rung 3 lands |
| 4. The session's core | in the session the path call's and the description's processes, the handler's turn, the Erlang side of the port, the term frames on the channel, the scheduler's leg, for every call on a file the session holds | C17 in the runtime, `liberx`, the Fiasco backend | the lean path's 9.3 to 12.5 us under HVF against 4.0 to 5.4 answered in C on the channel and about 0.5 estimated through a gate |
| 5. Record lanes | the Erlang process and the two messages that carry a record between domains | the domain library, the core | needed by rung 6 (below) |
| 6. The serving core | the owner's process on every call whose answer is in memory at the server | C17 in the serving runtime, and its owner's fills | after rungs 2 and 3, about 30 us under HVF is still the round trip from the session to the volume's process with its step |

**Why C at both ends.** The lean Erlang path, the cheapest Erlang path
measured, costs 12.5 us for a `/tmp` `stat` under HVF. On the board
that is about 125 us at the ratio the board's Erlang paths show, an
inference, against about 55 us for the same request answered in C on
today's channel at the same ratio (32 to 43 us at the ratio of kernel
and C rows) and 1.7 us on Linux, measured. File operations are the
calls programs make most, so the design takes C where the measured
Erlang path cannot come near Linux's costs: at the session for every
call, and at the server for every call whose answer is in memory. What
stays in Erlang is what decides: grants and policy, recovery, and
every step that decides what a medium holds, F2FS's lookups on a miss,
its allocation and its transactions among them.

**Why the serving core needs record lanes.** A record that arrives as
a message of the connection is decoded by the funnel into an Erlang
process's queue, and a reply sent from C would have to enter the
connection's ordered queue of frames, which only ERTS's distribution
writes. So a core can answer another domain without an Erlang process
only if the records come to it on a ring of its own. Rung 5 is
therefore part of rung 6, and is built with it.

**What each rung must beat.** p50 under HVF, 1 CPU, from the records
of [What the first steps measured](#what-the-first-steps-measured);
the gate's figures are estimates from the root's null call until
[package 4](plan.md#order-of-work-file-requests)'s probe, an `fstat` of an open through
the gate with the real decoder and the open table, measures them on
QEMU and on the board.

| Call on `/tmp` | The path today, measured | The lean path, measured | C on the channel, measured | C through the gate, estimated | The goal on the board |
| --- | --- | --- | --- | --- | --- |
| the emptiest request, `probe` | 6.7 us | no row | 3.8 us | 0.4 us | 10 us |
| `read`, 4 KiB | 13.2 us | 9.3 us | 4.0 us | 0.7 us | 10 us |
| `fstat` | 15.3 us | 9.9 us | 5.4 us | 0.5 us | 10 us |
| `stat` | 42.5 us | 12.5 us | 5.4 us | 0.8 us | 10 us |

The lean `fstat` is 9.1 us by its stamps: 5.8 the transport, 1.6 the
hop to the tree's process, 1.2 the reply's encoding, 0.5 the
matching. With the tree in the answering process the record estimates
about 7.5 us; what is left against C, 2 to 3 us, is the port's message
into an Erlang process and back and the frame's encoding. The C answer
on the channel is still over the goal on the board by the same
ratios, so the session's core answers through a gate and not in the
channel's port task.

| A file of another domain, under HVF | `stat` | `read`, 4 KiB, of a block read before | What is left |
| --- | --- | --- | --- |
| today | 153 us, measured | 110 us, measured | everything |
| after rungs 2 and 3, as the cache and the lean prototype | 72 us, measured | 39 us, measured | 7 us the transport from the program to the session; the round trip to the volume's process with its step, about 61 us for a `stat`'s two walks and `getattr` and 30 us for a read; 1 to 2 us the reply |
| after rung 4 | about 65 us, estimated | about 33 us, estimated | the round trip to the volume with its step |
| after rungs 5 and 6, an answer in memory | about 2 us, estimated | about 2 us, estimated | the session's call, a bell each way, the two cores' steps and a cell: T + 2B + 2S + D |

The rows after rung 4 are estimates from the parts of
[What each call costs](#what-each-call-costs); each rung is measured
when it lands, and the next estimate is restated from that
measurement.

### The serving core

At a server the core of the owner's runtime takes records from its
record lanes on its file thread, and answers from memory what the
owner has filled into it. Each state has one writer:

| State | Its one writer | Who reads it |
| --- | --- | --- |
| the grant rows of every client | the owner, as the server's policy grants and takes back, by `erx_file:grant/5` and `erx_file:revoke/2` | the core, at every record |
| the clients' opens and records | the core | the core; the owner sees each record handed to it, with the owner's own values of the grant or open it names |
| a node's values: its attributes, a directory's names, a file's pages | the owner, by **fills** and **change reports** | the core |
| the **node rows** that keep those values, each with the **row's open**, the one open of the node the owner made for the core | the core, which makes a node row only at a fill and ends it by closing the row's open | the core; the owner keeps each row's open as an open of its tree |
| the tree on the medium and the block cache | the owner | the owner |

A record the core cannot answer from what is resident, and every
change, lock, `fsync`, and open the core does not make itself (below),
goes to the owner through the core's port as
`{erx_file, Tag, Record, Words}`: `Tag` the record's entry among the
records in flight, which the owner hands back with its answer;
`Record` the record in the owner's form as `erx_file_grammar` decodes
it; and `Words`, for each place the record names in the record's
order, the owner's own value kept in the row that place reached, a
grant's or an open's, with a core open's row's open (below) for a
core open. The owner runs it as
a step of its own and answers with `erx_file:reply/2`. In the same
call the owner hands the core its step's change report and may fill
what the step read, and the core installs the fills, then applies the
report, then publishes the reply. So a change is in the core before
its reply leaves, and a value the step read before its change, as a
mutation reads a node's old attributes and a partial write the old
bytes it merges, leaves with its node in the same call: the drops
come last, so no fill restores what its own reply's report removes,
whenever the owner read it. Across replies the order is the owner's:
each owner runs one record at a time and hands the core each answer
as it finishes it
([design-f2fs.md](design-f2fs.md#one-process-owns-a-volume),
[design-drives.md](design-drives.md#volumes)), so a later reply's fills
were read after every earlier reply's change, and the core holds only
states the owner had, in the owner's order. A read the core answers
while a change is with the owner sees the state before it, as a read
concurrent with a write may; a read after the change's reply sees it.
So the core needs no validity time and no message from the owner
outside a reply. FreeBSD's FUSE client,
the nearest split of a cache between a fast path and an owner, keeps
names and attributes for a time the server sets and takes the
server's invalidations as messages of their own, whose order against
the replies it cannot check
(`sys/fs/fuse/fuse_internal.c:427-470` at FreeBSD commit 95719d8,
`~/erxos-ref/sources/fast-file-path-2026-12-05`); a report inside the
reply has no such race.

**Grants and opens are rows of the core.** The core's checks compare
numbers, and the owner calls its tree with terms. So each grant and
open row of the core keeps the numbers its checks compare and, beside
them, one **owner word**, a 64-bit value the core never reads, which
stands for the owner's own values of that row: a grant's tree state
and root node, an owner open's node, handle and the entry it was
walked by, a row's open's handle. The core hands a row's word to the
owner with every record that reaches the row, as `Words` above, the
record's one grant's first and then each open's, and hands it back
once, at the row's end, so the owner keeps no table of grants or opens
beside its tree.

**A word holds what its row keeps for its life.** A message carries a
copy of the word, so a value a step changes cannot live in it: a later
record, handed on before the step's reply, would carry the value from
before. So a grant's word holds its tree's handle and its root, which
no callback replaces: at a server a tree's grant value is `{ok, Fs}`
or `{shared, Grant}`, both fixed by `erx_fs`'s contract
([design-files.md](design-files.md#serving-the-erx_fs-behaviour)), and
`erx_ramfs`'s own tree, whose every callback is a NIF call into its
runtime's core, is a reference to the core's tree that no callback
replaces ([Trees](#trees)); the state of a shared tree is the owner's
own. An open's word holds its node and its handle, fixed, and the
entry it was walked by, which one record moves: `rename_open`. Its
answer carries the open's new word, and the core puts it in the old
one's place in the step that publishes the reply and hands the old one
back `free` ("A word comes back once", below): nothing is clunked,
since the open keeps its handle. A `rename_open` whose open is no
longer live at its reply, because the open ended while the record was
with the owner, changes no row: its new word comes back `free`, and
the old one stays in the row for the open's end record, which clunks
the handle the two words share, once. The open's entry is gone with
the open, so no record reads the new one. The
entry is read only by `remove` and `rename_open`, and one of them on
the open handed on before that step carries the old entry
and runs after the move, so the tree's check finds that the old name
no longer names the open's node and answers `ENOENT` with nothing
changed ([The file record](#the-file-record)): it acts on no other
file, as a record sent while a change is with the owner may see the
state before it or fail. A record sent after the reply carries the new
entry. In the runtime a word is the address
of the owner's term copied once into an environment of its own
(`enif_alloc_env` and `enif_make_copy`,
`erts/emulator/beam/erl_nif_api_funcs.h`); the core's edge copies the
term into each message that hands the word over and frees it when the
core hands the word back, by the one rule of "A word comes back once"
(below), so each term has one copy and is let go once, as a handle is
clunked once. The host builds of the core take
whatever value a stand-in owner gives.

The owner reaches these rows by four NIF calls, each one step under
the core's lock. `Owner` is the owner's row in the core, a resource of
its process ("An owner's end", below).

| Call | What the step does | What it answers |
| --- | --- | --- |
| `erx_file:grant(Owner, Domain, Rights, Root, Word)` | makes a grant row on the live record lane of the client domain `Domain` ("A client domain's lane is a caller of the core", below), with its own table of 4,096 open rows ("The core numbers opens", below), the rights `ro`, `rw` or `rx` as the owner's policy and its tree's callbacks narrowed them (F5), the root's qid `Root`, and the grant's word; the number is drawn from the core's counter ([Trees](#trees)) | `{ok, Number}`, which the server's policy puts in the client's namespace entry; `{error, enotconn}` when `Domain` has no live record lane at this runtime, never connected or already ended, and nothing is made; `{error, enfile}` when every grant row of the core is taken, which only the server's own grants do: an ended grant's row is held only until its opens' end records are answered, and no longer than its owner's life ("An owner's end", below) |
| `erx_file:revoke(Owner, Number)` | makes the grant row **ending**: no record finds it from then (`EACCES`); each core open made through it ends at once, and each owner open made through it becomes ending, its `close` sent; the grant's word comes back when its last open has ended ("Every row ends once", below) | `ok`; `{error, eacces}` for a number that names no live grant of that owner |
| `erx_file:reply(Tag, Answer)` | above; an answer that makes an owner open carries its word, and a `rename_open`'s answer the open's new word; `Answer` carries the step's offer, its fills and its report ("A reply's offer in C", below) | the `clunk` words the step hands back, which the owner clunks in the same step: a row's open whose fill it did not take (below); the step's `free` words, a `rename_open`'s, the edge frees without showing them ("A word comes back once", below) |
| `erx_file:release(Owner)` | "Idle rows give way to a client's hold", below | the row's open it let go, or none |

**Every row ends once, and its word comes back once.** A row that
carries a word, a grant, an owner open or a node row, ends in two
moves. At the event that ends it, it becomes **ending** (a node row's
ending is called closing, below): no record finds it from then, and
every later event that would end it finds it ending and does nothing.
Its word then comes back to the owner once nothing in the core rests on
the row, by one path, the **end record**: a `close` the core sends of
its own, naming the row and carrying its word, which reaches the owner
behind every record handed to it before. The owner lets go of what the
word names in that step, clunking a handle or forgetting a root, and
its answer ends the row. The end record is how the word is handed back,
as `clunk`, so the row keeps no word once it is taken, and the edge
frees its copy once it has copied it into the `close`. An open rests
on nothing in the core, so its end record goes in the step that makes
it ending; the records a keeper holds on it are the owner's to settle
before it answers the close ([Trees](#trees)). A grant rests on its
opens, the rows of its own open table ("The core numbers opens",
below), so its end record goes in the step in which an ending grant's
table has no row in use: at once when it has no open, and otherwise in
the step that ends its last one, the answer to that open's `close`, or
the refusal of a record that had taken a row for an open.
A record that named the grant was handed on before the end record and
has run its step when the owner reaches it, so no walk from the root
comes after the root is let go. A node row rests on its core opens and
on the records on its row's open that are with the owner, which it
counts, and its end record goes in the step that ends the last of
them: at once when it has none, and otherwise at the close of its last
core open or the answer to its last such record. So no record on a
row's open is with the owner when the row's close is queued, whoever
sent that record.

| Row | The event that makes it ending | Its word comes back in |
| --- | --- | --- |
| a grant | `revoke/2`; the end of the lane it was made on | its end record, when its open table has no row in use |
| an owner open | the client's `close`; its grant becoming ending; its client domain's lane's end; a `remove` its owner answers `ok`, at that reply | its end record, sent in that step; the client's `close` is its end record |
| an owner open being made | its answer, when its grant or its client domain's lane ended while the record was with the owner: the open is made ending | its end record, sent in that step |
| a node row | its values emptied, or the share closing it | its end record, a `close` of its row's open, one for each row, once no core open and no record on its row's open with the owner rests on it |
| a node row | `release/1`, which ends it in its own step with no closing | `release/1`'s answer, `clunk`, clunked before the owner calls its core again |
| a fill's offered row | the fill not taken | `reply/2`'s answer, `clunk`, clunked in that step |
| a filled page | its drop: the share's eviction, or its node row's values emptied by a change report, a closing, `release/1` or the owner's end | `free`, off the hand-on queue, by `erx_file_next` ("Where filled values live", below) |
| a page offered and not taken | the fill not taken | `reply/2`'s answer, `free` |
| every row of an owner | the owner's end | `free`, to the edge alone, for each row whose word has not yet come back ("An owner's end", below) |

A successful `remove` ends its open by this path too: the owner unlinks
the name and leaves the handle to the end record, which the core sends
in the step that publishes the remove's reply. So a `remove` that
crosses its grant's end, whose open was already ending with its close
in the owner's queue, finds it ending at its reply and sends nothing
more, and the handle is clunked once. Nothing else ends a row.

**A word comes back once, with what to do with it.** Every word the
core gives up leaves it as a **handed-back word**: the word and its
kind, which the core sets because only it knows why the word left.

* **`clunk`**: the owner lets go of what the word names, clunking a
  handle or forgetting a root. The word reaches the owner in an end
  record's `close`, or in the answer of the owner's own call,
  `reply/2`'s or `release/1`'s.
* **`free`**: nothing at the owner rests on the word, and the owner
  never sees it: a `rename_open`'s replaced word, which shares its
  handle with the word the row keeps, every word of an owner that
  has ended, whose handles ended with it, and a filled page's, which
  keeps the block cache's bytes alive and names nothing the owner
  holds.

The edge acts on the kind alone: it copies a `clunk` word into what it
hands the owner and then frees its copy, and frees a `free` word at
once. It frees a copy at no other time and keeps no list of words. A
row whose word has been handed back keeps none, so no later event can
hand that word back again: an ending open whose end record the owner
already has holds no word when its owner ends, and a `rename_open`
answered after that end record left finds no live row and hands back
its own new word. So every copy the edge makes is freed exactly once,
and the core is the one place that decides it. In the core's C the
kinds are a closed enumeration in the one type that carries every word
out, and the calls that give words up, `erx_file_next`, which takes
the hand-on queue in its order, and `erx_file_serve_reply` and the
core's half of `release/1`, write only that type.

**A word handed in is answered where it was handed in.** A word
reaches the core only as an `erx_file_given_t`: the word the edge
copied and, beside it, the core's answer, an `erx_file_back_t` that is
none while the core keeps the word and otherwise the word that leaves
through that place and its kind. `reply/2` hands the core one for the
answer's word and one inside its offer for each row's open and each
page ("A reply's offer in C", below), and the step answers each in its
own place: none for a word it keeps; `clunk` for a row's open not
taken; `free` for a page not taken; a `rename_open`'s place
answers the word it displaced, `free`, or its own new word, `free`,
when the open had ended; and the answer's word of a reply the core
drops, one its record does not hold or no record waits for, answers
`clunk`: the open that answer made is the owner's, and no row took it,
so the owner closes it; a dropped `rename_open`'s new word answers
`free`, since it shares the handle the open's row still keeps. So the words a call hands back are never more
than the words it was handed, need no array of their own and no bound,
and the edge walks the form it built and acts on each answer by its
kind; `reply/2` gives its owner the list of the `clunk` ones.
`release/1`, the one call handed no word that hands one back, writes it
into an `erx_file_back_t` its caller passes. Every other word leaves
off the hand-on queue. So a word leaves the core by one of two paths,
set by who must act on it: the calling owner, in its own step, or the
port. Words cannot take the queue in place of the first path: the
port's input task runs apart from the owner, and an owner must clunk a
row's open the core did not take before it calls its core again, so
that its set and the core's rows agree at every call.

**The port hands on what the core queues.** Everything the core gives
its runtime goes through one **hand-on queue** in the core, in the
order the steps queued it: each record from a program or a lane that
goes to an owner, each `cancel` of one, each end record, an ended
owner's words, each owner's list of dropped pages ("Where filled
values live", below) and each caller's end. One
function links an entry onto it. The trigger is the port's own IRQ object, which the gate
worker already triggers for an exit record
([design-runtime.md](design-runtime.md#programs-as-ports)); it wakes
an executor, which runs the port's input task, and the input task is
the queue's one taker. It calls `erx_file_next` until the queue is
empty, sends each record, each `cancel` and each end record to its
owner as one message, and frees each `free` word. So one sender, the
port, hands every owner everything the core gives it, and Erlang's
order between one sender and one receiver puts an end record behind
every record queued before it and a `cancel` behind its record.
Nothing queued waits for a client's next record, and nothing a client
does delays it.

The input task sends everything it takes through one primitive,
`enif_send(NULL, ...)`, since the words it sends are terms of an
environment of its own. Erlang keeps the order of two signals only
when they share a sender: a receiver's incoming queue is split into
buffers, and the buffer a signal enters is picked by hashing its
`from` (`erl_proc_sig_queue.c`, lines 10342 to 10347 of OTP 29.1.2),
and `enif_send` with no environment sends as `from` the atom
`undefined` (`erl_nif.c`, line 1002). So every message the input task
sends to one owner enters the same buffer, in the order sent. A port
is never in its run queue twice, nor queued while it runs: scheduling
a task sets its in-run-queue flag only when neither that flag nor the
executing flag is set (`erl_port_task.c`, lines 1504 to 1510), so two
runs of its input task never overlap, and the sends of one run come
before those of the next. A second sender, a second primitive, or a
send from the file thread would each break that order, which is why
the file thread only triggers the port and never sends: a `cancel`
never overtakes its record, and an end record never overtakes a record
queued before it.

**The core's port is one port of the program driver.** In a session
the core's port is a dedicated port of the program driver, opened
with `init` as its owner when the core is laid out at the first
image's start, and kept as long as the runtime; it takes no command,
and its IRQ object is the one the file thread triggers. An image's
own port is never a sender, since two senders would break the order
above. A record and its `cancel` name the owner row they go to, the
one the record's place or its description names, and the port hands
them to that row's process, an owner of a tree of this runtime; a
program's handler is no owner, and the port hands it nothing
([The handler's places](#the-handlers-places)). At an image's end its port hands the
core's port the session's mapping of the image's data area and the
area's memory object, and the core's port lets both go when it takes
the image's end, behind every record the image queued, so nothing it
takes reads an area that is gone.

**The owner answers by the record's tag.** An owner of the runtime
answers each record with `erx_file:reply/2`, a NIF call that steps
the core under its lock and needs no port, so a reply is taken whether
or not the image still runs: the core publishes it and rings the
image's doorbell while the image is live, or finishes the detached
record with nothing written and frees the ended image's index with its
last such record. The doorbell is rung under the core's lock, which
the image's end also takes before its port destroys the doorbell, so
no reply rings a bell that is gone. The tag's generation keeps a
stale or repeated reply from reaching a later record.

**A session's owners are processes of its runtime.** Each owner row
of a session's core is one process, the owner of a tree of the
runtime, made when the first table that names one of its grants
reaches the core, at an image's start or a table's replace, so every
record for that tree goes to the process its row names. Only that
process answers them: the reply's owner is the process that calls
`erx_file:reply/2`, and any other process's reply is dropped. The
core's port monitors each owner row's process before anything reaches
it, since a step that makes a row triggers the port, whose input task
watches every row it does not watch yet before it takes from the
queue, and again after the port closes and opens, since its monitors
close with it. At the monitor's report the row ends, by the one
owner's end of the "Waiting" table, whatever ended the process: a
record queued at its image's end, one unread in its mailbox and one
it held when it crashed or was killed are answered alike, so no record
outlives the process it was handed to and no ended image's index
stays taken.

**A step's effects are its return value.** Every public call of the
core returns one value, its **effects**, of fixed size: `ok`, whether
the call did what it names; `ring`, the label whose doorbell to ring;
`lack`, nonzero when the step answers `short`, the pages the reserve
lacks, and the step has changed nothing; `spare`, the pages past the
keep, one list linked through each page's first word, which the caller
gives back to the domain; and `port`, whether to trigger the port. It
carries no word: a word handed back to the caller is answered where it
was handed in ("A word handed in is answered where it was handed in",
above). No step sets the trigger. One function, the single
exit of every public call, builds the effects and answers the trigger
when the queue holds something and the port has not been told since
the input task last found the queue empty; it then marks the port
told, and `erx_file_next` clears that mark when it finds the queue
empty. A step that queues behind entries the port was already told of
answers no trigger, since the input task takes everything up to an
empty queue before the mark clears, so the port is triggered once each
time the queue fills from empty, however many steps queue meanwhile.
So the trigger follows from the queue and cannot be forgotten by a
step, and it is part of the return type and cannot be dropped by a
caller: no list of steps that queue exists to be kept. A trigger that
comes late or twice makes the input task find the queue empty, as for
any wake. Every caller acts on the effects after the lock is let go,
as on the doorbells and pages ([The file core](#the-file-core)): the
file thread, the edges of `reply/2`, `revoke/2` and `release/1`, the
owner's monitor at its end, and the runtime's step at a client's
`connection_down`, which queues the end records of that lane's opens
and grants.

**A record keeps what was checked; its bytes stay in its slot.** A
record that queues outlives the step that took it, so what it points
at must too, and it points at two kinds of thing. What the step
checked must not change after the check: the head, which its entry
among the records in flight holds, and the fields the decoder copied
and checked (names, a path, a target, every field
`abi/protocols/file.txt` marks copied). Those copies live in a
**room** of the record's request slot or lane position, in the core.
What nothing checks, a write's bytes and an extended attribute's
value, the owner takes as it is, so it stays where its caller wrote it,
in the data slot of the image or the payload slot of the lane, and
`erx_file_next` copies it from there once, at the take, into the
input task's message, at the place the step's checked spans name. The
decoder copies each field it checks from the slot once, and the take
copies the unchecked bytes once, both with relaxed atomic loads, the
image's data slot as the lane's payload slot
([Crossings](#crossings), "Reading a word"), so a caller that rewrites
its slot meanwhile changes only the bytes of its own record that
nothing checks, which it could have written in the first place. The
step decodes every record after it has read the slot's state and
number, so a record the slot refuses never reaches the room, and no
caller hands the core a buffer for a record.

**A caller's area outlives its queued records because its end is
queued behind them.** A slot or position carries one record at a
time, and its caller sends the next only after taking the last one's
reply, so neither the room nor the slot is written again by the core
or the caller's next record until the owner has had the record and
answered it. Only the caller's end could take the slot away, and the
end is queued too: the step that ends an image, at its exit record,
or a lane, at `connection_down`, links the **caller's end** onto the
hand-on queue behind every record the caller queued and every
`cancel` of its end ("A `cancel` goes behind its record", below), and
no record of the caller is queued after it, since a step finds no live
caller under an ended label. The input task hands the caller's end to
the runtime, which only then lets the caller's memory go: the port
driver unmaps the image's data area, and the runtime lets a client's
lane go ([Waiting](#waiting)). By the queue's order every record of the
caller has been taken, its bytes copied into a message, before its
area goes, so no count of a caller's queued records exists to be kept.
The caller's index is given out again only once its end has been
taken and every record in flight from it is finished, so neither a
room nor a caller row is reused while the queue still links it. A
record whose caller ended while it was queued is handed on as every
detached record is, and its reply is finished with nothing written. A
record answered in its step, a `/tmp` read or write, takes nothing from
the room but its decoded fields, and its bytes go straight between the
data slot and the tree.

**What the rooms cost.** A room is `ERX_FILE_RECORD_COPY_MAX` bytes,
which the generator derives as the most any record's checked copies
take, a union counting its largest case: 8,734 bytes, a `rename`'s two
places of 16 names and its two names. The core lays the rooms out with
itself, one for each request slot of each image and each position of
each lane: 136.5 KiB of address space an image and 273 KiB a lane, of
which a room is written only as far as its record's copies reach, so a
record of short names touches one page. On Fiasco a memory object
is not supplied page by page as it is first written
([design-fiasco.md](design-fiasco.md#downsides-against-erxoss-kernel),
FD9), so the core's whole block is memory from its allocation, and
only a runtime that may start programs lays out their images. Its
core, `session_file_images` programs' images and its Erlang's, is
10,225,128 bytes, about 9.8 MiB of a session's 36 MiB budget
(`erx_file_core_size` of `erx_file_session_shape`, which
`test/fixtures/file_core_driver.c`'s `session` mode prints); the rooms
are about 8.7 MiB of it. An image holds a room for each slot a data area may
have, `prog_data_slots_max`, not for the slots its own area has, since
`erx_program:start/1` may give a program any count up to that bound and
the core's places are fixed at its layout. A write handed to an owner is
copied once, from its slot into the message, the least that hands it
to another party's memory. A room that kept a write's bytes as well
would add a data slot to every room, 64 KiB, so 2 MiB an image and
4 MiB a lane, twice a lane's own 2 MiB of payload slots, and would copy
every such write twice; a pool of rooms smaller than an image's slots
would need a record that finds none to wait or be refused, and rooms
cut from the core's reserve would add a `short` answer to every record
handed to an owner.

**A `cancel` goes behind its record.** A `cancel` must reach the owner
after the record it names, or the owner, holding no waiting lock for
the tag, ignores it and the lock waits on. The port is the one sender,
so the `cancel` is queued like everything else, and each request slot
and lane position has two **cancel cells** for it: a link, the record's
tag and nothing else. Every `cancel` is queued the same way, whether
its record is still on the queue or already with its owner: the step
links a free cell of the record's slot, naming the record's tag, and
the queue's order puts it after the record. A cell is free again when
`erx_file_next` takes it, and two always suffice: a slot's second
`cancel` while its first is still queued is for a newer record, sent
only after the older one's reply, which the owner gave after the port
handed it the older record; and a third needs the second record
handed on, which the queue's order does only after it has taken the
first cell. `erx_file_next` sends a cell's `cancel` only if its tag
still names a record in flight; one whose record was answered
meanwhile is freed with nothing sent.

**A caller's end cancels every record it has in flight.** At an
image's exit record and at a lane's `connection_down`, the step that
ends the caller queues a `cancel` behind each of its records in flight
that has none yet, whether the record is still on the queue or already
with its owner, and then the caller's end behind them all. The owner
acts on a `cancel` only for a record it holds waiting, a lock that waits
for its holder or a read or a write a tree's keeper holds, and drops the
rest; so the rule needs no list of which records wait, which for an
image the core could not know, since an owner of its own runtime takes
records from no pools. A record has at most one `cancel`, so the end
finds a free cell by the argument above: the slot's other cell holds at
most an older record's. It costs at most 16 `cancel`s at an image's end
and 32 at a lane's, against the least, one for each record the owner
holds waiting. The cells are 16 bytes
each, 32 bytes a slot: 512 bytes an image and 1 KiB a lane. Reusing the
record's own entry as the `cancel`'s place on the queue would cost
more: an entry answered while its `cancel` is still queued could not be
freed, so the table of records in flight would need room for two
entries a slot, 432 bytes more for each. Taking a still-queued record
off the queue at its `cancel` would need a second link on every row the
queue links, and would still leave the `cancel` of a record the port
has taken but not yet sent to be queued.

The core has no wake of its own for this. The file thread takes no
queue: it steps records from gates and lanes, which only it can take,
since a lane's bell and an image's gate are bound to it, and it never
waits for anything but its next caller. What the core queues needs
only an executor to run the port's input task, and the port's object
already brings one. A record the runtime's own Erlang sends for itself
is sent by the calling process, and none of those names a row whose end
record could overtake it: end records name lanes' grants and opens,
and node rows, and a node row's close goes only when no record on its
row's open is with the owner ("Every row ends once", above).

**The core numbers opens, in a table of each grant's own.** Every
grant row of the core has its own **open table** of 4,096 rows, laid
out with the core, and an open is a row of the table of the grant it
was made through. Its number is 64 bits, `open` of
`abi/protocols/file.txt`: in its low 32 the row's index, the grant
row's index times 4,096 plus the row's place in its table, which fits
since a core is laid out with at most 2^16 grant rows, and in its
high 32 the row's generation, as a tag's is. So a number names its
grant as well as its open, and a grant's count of opens is the rows
of its table in use, which nothing else keeps. A record that would
make an owner open, an `open` or a `mkdir` with `hold`, takes a row of
its grant's table before the core hands it on, and a grant whose 4,096
rows are all taken answers `EMFILE` at the core. The bounds follow
from the tables with no count beside them: at most 4,096 opens through
one grant, the figure of [Trees](#trees) and of
[design-files.md](design-files.md#bounds)'s pool of fids; at most
4,096 for each grant a client domain holds at that server; and at most
4,096 for each grant row the server's core is laid out with. Another
grant of the same domain has a table of its own, so a client meets
`EMFILE` only for the grant it opens through, and no domain's opens
take room from another's.

**No number is given twice.** A row's next generation is one above its
last, and no generation starts again: not when the grant row is made
for a later grant, nor when a lane comes up, so a closed number names
no later open of any grant for the core's life, and an open number of
a revoked grant names nothing in the grant made on its row after it. A
table gives out its free rows in turn, the longest free first, so its
rows' generations rise together, and a row whose open had generation
2^32 - 1 is retired when that open ends: its index is never given out
again, as a lane's entry and a caller's index retire
([Crossings](#crossings),
[The file gate and the file thread](#the-file-gate-and-the-file-thread)).
So a table's first row retires only after 2^44 opens through its grant
row, 4,096 times 2^32, about 200 days of a million opens a second
without pause, and a table that has retired rows holds that many fewer
opens: an open past them answers `EMFILE`, never a number given
before. A 32-bit number could not say this: any split of it runs out
after 2^32 opens, about 70 minutes at that rate. A grant row's own
generation, which only its end record's tag carries, follows the same
rule: one above its last at each grant made on it, and a grant row
whose grant had generation 2^32 - 1 is retired when that grant's row
is freed, so no end record's tag is given twice either, and a core
whose grant rows have all retired answers `enfile`.

**What the tables cost.** An open row is 48 bytes: its generation and
state, the qid, the access mode, append and walked mark its owner's
answer set, its word, and one link, which holds it in its table's free
rows or in the hand-on queue. A grant row's table is then
192 KiB of address space, and a server's tables 192 KiB for each grant
row of its shape, laid out once when the core starts. The core writes a
table's row only when an open first reaches it, since a table gives out
the rows it has never written first, the longest free; so where the
core's block is memory a page of which is given only when first
written, a table costs a page for each 85 opens made through its grant
row, and reaches its 192 KiB only once 4,096 have been made. An end record carries
no record, only its row's words, so its room is its row: the hand-on
queue links rows, grant rows, open rows and node rows alike, beside
records' entries, the slots' cancel cells and the callers' rows, whose
link carries a caller's end, each through its one link, and an end
record's tag names its row as a record's tag names its entry among the
records in flight, a tag's entry past those entries naming a row, the
grant rows' first, then the open rows' in their tables' order, then
the node rows'. A **queue id** names anything the queue links: the
tags' space, then the cancel cells, then the callers, then the
descriptions, then the owners. Each kind's count is written once, and
the core lays out where each kind's ids begin from those counts when it
is made; one function encodes a kind and its index into a queue id, one
decodes a queue id back into them, and every other site of the core
names the kind, switching over all of them, so the layout of the space
is written once. The tags' space fits a tag's 32-bit entry for every shape:
at most 2^21 records in flight (2^16 callers of at most 32 positions
or 16 slots each), 2^16 grant rows, their 2^28 open rows and 2^20
node rows, below 2^29 in all; with two cancel cells a record, the 2^16
callers, the 2^24 descriptions and the 2^16 owners, the whole space
stays below 2^29. Each bound is a fact of the constants, checked once when the core is
built, and no shape is refused for it at a core's start. No
row takes a record's room of its own, so the records in flight are the
lanes' positions and the images' slots, and taking room for an end
record never fails.

At the owner's answer the core fills the row in: the qid its answer
carries, an `open`'s last qid, which for an open with no names is the
qid of the node it starts at ([The file record](#the-file-record)),
and a `mkdir`'s made node's; the access mode and append from the
record; whether an open with no access was walked to by a name; and
the word. It writes the row's number into the reply. An `ok` answer to
an `open` that carries no qid breaks its record's form and is dropped
and counted, as a reply that disagrees with its word is. At a refusal
the core frees the row. An answer that comes after its grant or its
client domain's lane ended makes the open ending at once: a client
that lives is answered `EIO`, with no number, and the open's end
record carries its word to the owner in that step, as every owner
open's word comes back. A core open (below) takes its row in the
core's own step.

**A client domain's lane is a caller of the core.** At a server each
client domain's record lane is one caller of its runtime's core, as an
image is in a session ([The file core](#the-file-core)). Images and
lanes are entries of one **caller table**, whose index and generation
make a caller's label ("An image's incarnation", in
[The file gate and the file thread](#the-file-gate-and-the-file-thread)):
an image's gate and a lane's bell are bound to the file thread with
their caller's label, so a label the file thread's wait takes, and a
label a step answers as the caller to ring, names one caller of one
kind, and no image and lane share one. The lane's domain is the
connection's peer, which the system domain named and no field of a
record sets. Two domains have one connection, so a domain has at most
one live lane at a core, and the core refuses a second lane for a
domain whose lane is live. The lane's table is the grant rows made on
it, and its positions are its slots.

**A grant is made on a live lane.** `erx_file:grant/5` finds the live
lane of the domain it names, and the grant row names that lane; a
domain with no live lane, one never connected or one whose connection
has ended, is answered `{error, enotconn}` and nothing is made. So
every grant row has a lane whose end will end it, and its word comes
back: a grant made after its client's lane ended, which no end would
ever reach, cannot be made. The system domain introduces a client to a
server before it asks the server's mint for the client's grant, and the
server's runtime binds the lane in its core before it answers the
`connection_up`, so a mint finds its client's lane, and meets
`enotconn` only for a client whose connection ended before the grant;
the policy answers that mint as it answers one for any client that
ended.

At `connection_down`
the runtime ends the caller in a step before it unbinds the lane's
bell, and lets the lane go only when the input task takes the lane's
end from the hand-on queue
([design-domains.md](design-domains.md#connections)), and the lane's
end is an image's end ([Waiting](#waiting)): each record in flight
from it loses its destination, the owner gets a `cancel` for each that
has none yet, and a reply that comes later is finished with nothing
written; and each grant row made on the lane becomes ending in that
step, as at `revoke/2`, so its core opens end at once, its owner opens
by their end records, and the grant's own end record reaches the owner
when its last open has ended ("Every row ends once", above). The owner
learns a client's end from those end records, so it watches no domain
and keeps no list of them.

**What the core compares.** A record from a lane reaches an owner, or
is answered by the core, only after these checks, each on a row the
core wrote and on the record as the generated decoder copied it; a
record that fails one is answered its errno at the core and reaches no
owner:

1. the sending domain is the lane's peer, never a field of the record;
2. a grant place's number names a live grant row made on the lane,
   and that row gives the owner; a number another domain learned, or
   one taken back, answers `EACCES`;
3. an open place's number names a live row, by its index and
   generation, of the table of a grant made on the lane; the open's
   grant is the one its number names. Any other number names no open
   the lane has, whether its open is ending, closed, ended with its
   owner, of another lane's grant or never given, and the record is
   answered `EIO`, except a `close` naming it in its first place, which
   the core answers `ok` with nothing done. The two answers follow from
   who sends the number: a client's core answers `EBADF` itself for a
   descriptor its table does not hold and sends no number after its own
   `close` ([Descriptions](#descriptions)), so a number the serving
   core does not have is one the server ended, by `revoke/2` or by the
   owner's end, and the program is answered what a failed server
   answers, `EIO`, while its `close` succeeds, as `close(2)` does on a
   revoked descriptor (`lib/libsys/revoke.2:49-56` of FreeBSD 15.1.0,
   `~/erxos-ref/sources/freebsd-15.1.0-deadfs`). FreeBSD's dead vnode
   answers `EBADF` or `ENXIO` by operation (`dead_vnops.c:50-83`, same
   directory); erXos answers one `EIO`, the answer the design already
   gives every record of a failed owner, and what it costs a program
   is only the errno it reports. So the core keeps no row for an open
   it has ended, and nothing a client holds keeps a row
   ("An owner's end", below);
4. a record has one grant, which its first place gives, or its `open`
   field: a grant place by its number, an open place by its number's
   grant. Every place, the first and each later one, passes check 2 or
   3 first, so a later place whose number names no live grant of the
   lane answers `EACCES` and no live open of the lane `EIO`, as a
   first place does. A later place, `rename`'s and `link`'s `to` and
   `rename_open`'s, that passes them must then be that grant, or an
   open in that grant's table; one of another grant answers `EXDEV`,
   as a rename between two trees does. The step then
   hands the owner one grant, whose word leads `Words`, and checks 5
   and 7 read that grant's rights and table. There is no second grant
   for a step to pick or for a later check to forget, as the rung-3
   owner refuses such a record `EXDEV` before it runs
   (`subject/4` in `erx_fs_owner.erl`). A caller's core never sends
   one: its resolver ends each path at one namespace entry, one grant,
   and answers two paths on two grants `EXDEV` itself, without asking
   either server
   ([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote));
5. a record that the `changes` lines of `abi/protocols/file.txt` mark
   as changing something, through a grant that is not `rw`, answers
   `EROFS` (F5); the C core reads the mark from a generated table of
   those lines, each a head field, its test (always, any bit of a
   mask, or one of a set of values) and the values, and
   `erx_file_grammar:writes/1` is generated from the same lines;
6. an operation on an open, against the open's access mode and kind,
   by the owner's rules at rung 3: `read` and `readdir` need read
   access and `readdir` a directory (`ENOTDIR`), `write` needs write
   access, `fsync` any access, a lock its kind's access, and `remove`
   and `rename_open` an open with no access walked to by a name
   (`EBUSY` and `EXDEV` for one walked to by none), each otherwise
   `EBADF`; and an `open` with no access that creates or truncates
   answers `EINVAL`;
7. an `open` or a `mkdir` with `hold` against its grant's open
   table, `EMFILE` when its 4,096 rows are taken;
8. every name, by the decoder: none empty, `.` or `..`, or holding `/`
   or NUL (F2).

No check compares the grant's root, because nothing a record holds can
move a walk off it: a walk from a grant place starts at the grant's
own root, the owner's from the root node in the grant's word and the
core's from the node row whose qid path is the grant row's `Root`, and
no name climbs (check 8). A walk from an open place starts at the
open's node in the same way, and that open was made under its grant's
root. These are the checks the owner makes in Erlang at rung 3, moved
into C, where they have one copy, the core's; what that costs is
[Security](#security)'s trade-off.

**What the owner keeps.** At rung 6 `erx_fs_owner` keeps its tree and
the tree's callbacks, the walk and the holds within one record, the
set of nodes whose row's open it handed the core (below), and, by the
record's tag, the wait of each record it handed a keeper, with the
keeper's monitor, which only a process can hold. Its grant, open and
record tables, its rows for each domain, its sends with `nosuspend`
and their resending at `{erx_lane_ready, Node}`, its `monitor_node/2`
watches and the checks above go: they are the core's.

**Fills are values and change reports are drops.**

* **A fill** is a node's attributes, in the generated layout of
  `getattr`'s reply, which the core answers by copying them, its qid
  among them, with the accesses for which the owner's own rules would
  open the node with no effect but a hold, at most none and read on
  F2FS, FAT and EROFS; a directory's names; or a page of a file, 4 KiB at a
  page-aligned offset below the size its attributes give, the block
  cache's own bytes held by reference, so a page is in memory once.
  Names and pages are kept only under their node's attributes.
* **A directory's names are absent or complete.** Complete names are
  every name of the directory in one state, each with the identity of
  the node it leads to, its qid's path and type, and never a version.
  The owner fills them only from one record whose steps read every
  entry of the directory, so no change came between the first entry
  and the last, and only for a directory its own rules let a walk pass
  through; names read page by page over several records are never
  complete. A name that complete names lack answers `ENOENT` at the
  core, the one negative answer it gives, and a directory whose names
  are absent, its attributes resident or not, sends its lookups to the
  owner. FreeBSD's name cache keeps a negative entry for each name
  looked up and missed, which every file system must purge by its own
  calls ([research-fs-caching.md](research-fs-caching.md#freebsd),
  `vfs_cache.c:116-126`); a complete directory needs none. Names
  compare as bytes, so a tree whose names compare otherwise fills
  none: FAT takes a name with the same bytes first and otherwise the
  first whose uppercase form is equal (`erx_fat_name.erl:97-120`), and
  every FAT lookup goes to its owner. An owner states at its start, in
  its shape beside its share and price, whether its tree fills names,
  as its tree's kind decides, and the core refuses every fill that
  carries names from an owner that states it fills none, so no row of
  such a tree is complete and no name of it answers `ENOENT` at the
  core, whatever its fill path does.
* **Every qid the core answers is read from its node's own row.** A
  walk's qids and a `getattr`'s come from the attributes of the node
  they name, so a write to a file, which changes its version and not
  its parent's names, leaves with the file's row values, and the next
  walk to it, through any directory and any hard link that names it,
  goes to the owner for the qid the core no longer holds; nothing
  tracks which directories name which node. The core answers no
  `readdir`, whose entries carry their children's qids and the tree's
  own positions: every `readdir` goes to the owner, and a listing
  costs what it costs without the core.
* **A change report** is the set of nodes whose attributes, names or
  bytes the step changed, or the whole tree, when a step changes every
  node's version (F2FS at its bound on kept versions). The core
  empties each named row of its values, attributes, names and pages
  together, and the next record that needs them goes to the owner,
  which may fill them again. A report that names a node too many costs
  a fill; one that misses a node would answer a stale state as right,
  so each tree derives its report from the changes its step makes to
  its own state, where it also decides its files' versions, never
  from a list kept for each operation and never from the blocks
  it writes, which may wait for a checkpoint or a batch's commit (the
  table below). A step that moves blocks and changes no value, a
  checkpoint, the cleaner, an `fsync` record, reports nothing.

**Two kinds of open.** An open a client makes at a server is one of
two kinds, fixed when it is made, and what divides them is whether
making it or ending it at the owner would do anything:

* A **core open** is made by the core itself, in its record's step and
  under the core's lock, of a node it holds a live row of (below): for
  reading, reached through complete names the core holds or through no
  name, or with no access, reached through no name; within both what
  the row's open allows and what the attributes' fill names, after the
  checks of the node's type the record's `open` makes. An open with no
  access walked to by a name is an owner open, since `remove` and
  `rename_open` act on the entry it was walked by, which only an owner
  open's word keeps. A core open has no handle at the owner: a
  record on it that the core cannot answer goes to the owner on the
  row's open, and its `close` ends at the core. The one record that
  turns a core open into an owner open is a lock
  ([Record locks](#record-locks)).
* An **owner open** is every other open. The owner makes it, as at
  rung 3, by its tree's `open`, `make` or `hold`, with a handle of its
  own, which the core keeps in the open's row. A record on it that the
  core cannot answer goes to the owner on that handle, and its `close`
  goes to the owner, which settles it and clunks the handle as at any
  close ([Trees](#trees)). Every open of a tree that fills nothing is
  one, and so is every open that writes, creates or truncates.

So the core makes only an open whose owner open would have done
nothing but hold the node and whose close would have done nothing but
let that hold go, since a fill names an access only where the owner's
rules open the node so, and the row's open already holds the node.
Every effect a tree puts at an open or at a close stays with the
owner, one open and one handle at a time, as without the core: a
medium's raw file counts each writing open and returns its volumes only
after the last writer's close
([design-drives.md](design-drives.md#raw-sectors)), a create makes its
file, a truncating open truncates, and each owner open keeps its node
until its own handle's `clunk`. Nothing the core does ends an owner
open's handle, and a core open holds nothing at the owner that its
row's open does not. The core decides no permission of a tree's: what
an open may be made with, and which directories a walk passes through,
are what the owner filled.

What an open costs the owner follows. A program's `open`, read and
`close` of a file on `/data` cost F2FS's volume nothing when the core
holds complete every directory's names on the path, the file's row
and the pages read. FAT fills no names, so its walks reach the volume
and an open by a path is an owner open, one step of the volume for
the open and one for its close; a FAT core open is only one made with
no names from an open the client already holds, as the bridge's
`lopen` of a walked fid is. On either tree a read the core answers
from resident pages costs the owner nothing, whichever kind its open
is.

**A node row holds its node by the row's open.** The core keeps what
an owner filled in one node row for each node, keyed by the node's
qid path within its tree. With the fill that makes a row the owner
hands the core the **row's open**, an open of the node it makes for
the core as for a client: for reading, by the tree's `open`, where the
node is a regular file and the fill names reading, and with no access,
by its `hold`, otherwise. The owner keeps the set of nodes whose row's
open it has handed the core and not yet seen closed, and fills a node
of that set without a new open. `erx_file:reply/2` answers, in the
owner's own step, the row's opens the core did not take (below), which
the owner clunks in that step and leaves out of its set; so after
every reply the owner's set is the core's rows, closing ones among
them. A node row lasts while it holds values or core opens, or a
record on its row's open is with the owner, or, emptied, until a
refill it let its values go for is taken ("The owner's share") or
eviction or `release/1` ends it as an idle row. At its
end the core closes the row's open, in an end record of the row's own,
whose room is the row as a grant's and an open's is, so a step that
ends thousands of rows needs no room beside them; it reaches the owner behind every record handed to it
before; the row stays, **closing**, until the owner answers that
record. A closing row has no values and no core opens and takes
neither: a fill of its node, which the owner sent before it saw the
close and so without an open, is dropped, and a record that would read
the row goes to the owner. A reply after the close's answer makes a
new row, with a new open.

So every node a client reaches at a server is held at the owner by a
handle made for that purpose: an owner open's by its own, a core
open's by its row's open, and a row with a core open on it never ends,
whatever empties its values. An owner open that crosses the close of
its node's row, one the owner makes and answers while that close still
waits in its queue, needs nothing of the row: it holds its node by its
own handle, and a fill in its answer meets the closing row and is
dropped. A core open is made only by the core's own step from a live
row, so none rests on a row's open the core has closed. Every identity
the core answers is then one its owner keeps: an F2FS node's nid and
generation, and a FAT file's path, which the server's table keeps
while a hold names the file
([design-storage.md](design-storage.md#read-write-storage)). A file is
freed, and a FAT entry's path given up, only once no handle names it,
so no row names a freed file and no report needs to name one. An owner
fills nothing of a node no name reaches, an F2FS orphan or a FAT
removed file, so such a node's row lives only while its core opens do,
and its freeing starts at the last close of any handle that names it,
its row's open's or an owner open's, as without the core. EROFS's open
keeps nothing at the server and its `clunk` does nothing, so its
row's open costs it nothing. A filled page is a reference the core
holds, so its bytes stay valid while the core keeps it, whatever the
block cache does: in the runtime its word is the owner's binary copied
once into an environment of its own, as an owner word is, beside the
address of its bytes, and the word comes back `free` when the page is
dropped ("Where filled values live", below).

**The owner's share.** The owner sets at its start the bytes its fills
may take, its share, and the bytes it keeps for each row's open, the
open's price: FAT's 4,523, a hold's dearest cost in the server's table
([design-storage.md](design-storage.md#read-write-storage)), F2FS's
what its volume's test measures for an open, EROFS's none. A node row
counts its open's price, 384 bytes for the row and for each name and
each page record it holds, and 4 KiB for each page's bytes, from the
reply that makes it until its memory is gone: a row until the owner
answers its close, so a closing row still counts its open's price and
its own 384, and a page until `erx_file_next` takes its word, so a
dropped page counts its 4 KiB and its record's 384 until its cell is
freed and its word let go ("Where filled values live", below). Charge
and memory leave together, so what the share counts is what the
owner's fills hold, at every moment.

A fill is taken only when it fits in what the share has free. One that
does not, but would fit in the whole share, makes room for a later
fill, planned whole before anything goes: the core first counts what
dropping every page and closing every idle row would give back, those
rows with no core open and no record on their row's open with the
owner, and when that would still leave no room for the fill, it drops
nothing. Otherwise it drops the least recently used pages, then, when
no page is left, closes the least recently used idle rows, until what
is neither dropped nor closing leaves room for it. The fill itself is
not taken, since what it freed still counts until the port has taken the
dropped words and the owner has answered the closes; when it would
have made a row, the reply answers that row's open as not taken. A
fill is the owner's offer and no part of an answer, so a fill not
taken leaves its reply as it was and costs a later record a trip to
the owner, whose fill then finds the room. A refill of a live row
first lets the row's old values go, as a change report empties a row: its names
at once, and its pages dropped, each counting until the port takes its
word. Only then is the refill reckoned, so it is never refused for the
names it replaces and evicts nothing for the pages it replaces, and when
those pages still leave no room for it, it is not taken: the row stays,
emptied, and its next fill after the port has taken their words finds
the room, while its reads go to the owner as any miss does. So the core's rows, closing
ones and dropped pages among them, never take more than the share; a
stream of reads past the share has some of its fills not taken, each
costing one later read a trip to the owner and never a wrong answer;
and eviction drops pages and never a node in use. Only a fill makes a
row; an open never does, since a
core open is made on a row the share already holds and an open that
finds none is an owner open, so no row is kept past the share. A
client's opens are rows of its grant's own open table, bounded by its
grant's 4,096 as at rung 3, not by the share. The share is the tree's,
not a client's: one client's reads can evict what another's use, which
costs the other a fill and never a wrong answer. The block cache counts
only its own entries: when it trims a block that a filled page still
refers to, the bytes stay in memory, counted in the core's share and
no longer in the cache's, so each share bounds what it holds and what
a tree keeps for its fills and its blocks is bounded by the sum of its
shares ([design-storage.md](design-storage.md#the-metadata-cache)).
Each tree's share is fixed: 4 MiB for the data partition's F2FS, 1 MiB for
`system`'s EROFS and 256 KiB for each drive's volume, at most 2 MiB for
the media domain's eight, with no borrowing between them. They are
starting values that the measurements of F2FS under fills revisit.

**Where filled values live.** A node row is a row of the core's **node
table**, laid out with the core beside the grant rows and their open
tables and built as they are: a generation, a state and one link, so
its end record is named by a tag past the open rows' and queued
through the row's own room, and the row state machine that ends grants
and opens ends it too, with live and closing among its states. A row
is at most 384 bytes: its node's qid path and its owner, the
attributes in the generated layout of `getattr`'s reply, its counts of
core opens and of records on its row's open that are with the owner,
its links in its owner's list of rows by use, its link in its owner's
tree of rows by path, and the roots of its trees of names and of
pages. The table has 2^20 rows of address space. It
gives out the row it freed last first, and a row it has never written
only when no row it has written is free. Every row in use counts at
least its 384 in its owner's share until it is free, an ended owner's
row until its word is taken, so the rows the table has written are at
most the most it has had in use at once, which is at most the sum of
its owners' shares over 384, whatever the turnover: its pages follow
the shares, not the rows made over the core's life. An open table
spreads its generations by giving out its longest free row first,
because a client holds its numbers; a node row's generation names
only its end record to its own owner, so reusing the row freed last
costs nothing but one retired row for each 2^32 rows made on one
index. A fill that would make a row when none is free is not taken.
The node row cannot be a cell: its end record's tag and the queue name
it by index, as they name every row. Everything else names a node row
by its index and generation, as a client names an open: a fill, a core
open and a page record keep both, and every call of the node table
reaches its row through one lookup that takes the pair and finds no
row when the generation is not the row's own. So a holder that outlived
its row, which release/1 or the owner's end can free in another step,
finds nothing rather than the row given out next. What varies in size
takes cells of the core's one reserve
([The file core](#the-file-core)): each name of a complete directory
is a 384-byte cell with the name inline and its node's qid path and
type, as `/tmp`'s directory entry is, and each filled page takes a
cell, its **page record** (below). Each owner keeps a cell set of its
own, cut from pages of the core's reserve as `/tmp`'s tree cuts its
own, so one allocator, `erx_file_reserve`, serves
both, every holder counts only what it holds, `/tmp` against its cap
and an owner against its share, and nothing keeps a second count. A
cell one kind frees is taken by the next of any kind, so the pages cut
for an owner's cells are at most its share times 4,096 / 3,840 and one
page, the bound of [design-tmp.md](design-tmp.md#the-trees-memory), and
they go back to the domain once the last word of its end is taken.

Every lookup the core makes in what an owner filled is logarithmic,
through the one balanced tree ([The file core](#the-file-core), "Pages,
cells and ordered lookups are one module each"): an owner finds its
node row of a qid path in a tree of its own rows by path, live and
closing ones, which a row joins when it is made and leaves when it is
freed; a node row finds a name in the tree of its complete names by
`erx_name_cmp`, the order `/tmp`'s entries use; and it finds a page in
the tree of its pages by index. The link of each is in its row or its
cell, so a lookup takes no memory, and a walk of a path's names costs
two lookups a name, the name in its directory's row and the row of the
node the name leads to.

**A reply's offer in C.** An owner's `reply/2` hands the core, beside
its answer, its **offer**: the fills its step read and its change
report. The edge of `reply/2` reads the offer's terms once, each by
the NIF interface's checked calls, a list's length taken before its
elements, and builds the offer's C form in memory it allocates outside
the lock; a term of the wrong shape answers `badarg` before any word
is copied, so nothing is taken and nothing comes back. Only then does
it copy each word into an environment of its own, take the lock and
call the step, so the core reads only the C form, which nothing but
the calling thread writes, and the bytes it references, the owner's
binaries, which are immutable while the call runs. In Erlang the offer
is the second and third elements of `Answer`, `{Reply, Fills, Report}`:
each fill `{Path, Open, Access, Attr, Names, Pages}`, with `Open` the
row's open's term or `none`, `Access` `none` or `read`, `Attr` the
binary `erx_file_grammar` encodes for `attr`, `Names` `none` or the
directory's complete names as a list of `{Name, Path, Type}`, and
`Pages` a list of
`{Index, Binary}`; and `Report` `whole` or a list of qid paths. The C
form, in `include/erx/file_core.h`:

| Part | Its fields |
| --- | --- |
| the offer, `erx_file_offer_t` | its fills in the reply's order, as a count and an array of `erx_file_fill_t`, and its report |
| a fill, `erx_file_fill_t` | the node's qid path; the row's open, an `erx_file_given_t` whose word is 0 when the owner's set already holds the node; the access the row's open has, none or read; the node's attributes, an `erx_file_attr_t`, the type the generator names for `protocols/file.txt`'s `attr`, which the edge decodes from the binary `erx_file_grammar` encoded, by the decoder the reply's own `getattr` answer uses; whether its names are complete, and if so their count and an array of names; and its pages' count and an array of pages |
| a name | its bytes, referenced in the owner's binary, and their length; and the qid path and type of the node it leads to |
| a page | its index in the file; its 4 KiB, the block cache's binary, which the edge checks is 4,096 bytes; and its word, an `erx_file_given_t`, the binary copied into an environment of its own |
| a report, `erx_file_report_t` | whole, for every node of the owner's tree; or a count and an array of qid paths |

The step checks the offer whole before it takes any of it, in the pass
that counts its cells. A fill is **well formed** when its attributes' qid
has the fill's path, since attributes kept under another node's path
would answer that node's `getattr` wrongly, its access is
read only for a regular file, its names only for a directory and with
every length from 1 to 255 bytes and in strictly increasing
`erx_name_cmp` order, so no two are equal, and its pages only for a
regular file, at strictly increasing indexes each below the page count
of the size its attributes give. A fill that is not well formed is not
taken, as one past the share is not, and its words come back in their
places; the reply and the report are taken as if it were absent. A report is taken after the reply's fills and before the reply is published, and also with a reply the core drops, since the owner's state changed all the same. So a
fill is checked once, by one function, before it changes anything, and
an owner's mistake in one costs a later record a trip to the owner,
never a wrong answer or a memory error. A report has no form to break:
its paths are numbers, and a path the owner holds no row of empties
nothing. The core copies each taken name once, into its cell, and no
page's bytes.

A reply's fills meet the reserve as a write does. Before it decodes
the reply's answer or holds it to its record, `erx_file_serve_reply`
counts the cells the offer's fills could take together, in the pass
that checks the offer whole, a cell for each name and each page, as if
no fill met a row or a page already held. It adds the well-formed
fills in the reply's order, and a fill that would carry the sum past
the share is left out of the count and is not taken, so the sum is at
most a share's worth of cells, and no fill the step may take needs a
cell the count left out. When the reserve lacks the pages for the sum,
the owner's cell set's `erx_cells_pages`, the step answers `short`,
the count in its effects' `lack`, and has changed nothing, every
place of its words still answering none; the edge of `reply/2` takes
the pages from the domain outside the lock, hands them to the core by
`erx_file_give` and runs the step again under the same hold of the
lock, so no other step takes them between. Pages past the keep go back
to the domain from the effects' `spare`, as after any step.

A page leaves the core by one function, through which every path
that empties a page passes: the share's eviction, and the emptying of
its row's values by a change report, a closing, `release/1` and the
owner's end. A page record keeps its index in its file, the address of
its bytes, its word, the name of its node row, its link in that row's
tree of pages and its two links in its owner's list of pages by use.
The function unlinks the record from its row's tree and from the list
by use and links it, through the list's next link, onto its owner's
**list of dropped pages**; the page still counts in the share. That
list is one entry of the hand-on queue ("The port hands on what the
core queues", above), named by the owner's index past the callers'
ids, as a row is named by its own: a page record is a cell, which no
queue id can name, and an owner is a row of a table, which one can.
The function links the owner onto the queue when its list goes from
empty to one page, and never again while the list holds one, so a
report that drops thousands of pages queues one entry and needs no
room beyond the records it drops. `erx_file_next`, finding the owner's
entry at the queue's head, takes one page off its list, takes the
page's 4 KiB and its record's 384 out of the share, frees the cell and
returns the word as `free`, as it returns an ended owner's word, and
leaves the owner's entry at the head until its list is empty; the
input task frees the word before it takes the next entry, so the block
cache's bytes go. No owner sees these words. A page the core holds is
then in exactly one place, its node's pages or its owner's list of
dropped pages, so its word comes back once, and what an owner's fills
hold is at most its share. An owner whose list is queued is not given
out again: like a caller, its row ends only once the port has taken
its last word, the last dropped page among them, and its cell pages
then go back to the reserve.

On FAT the owner takes a row's open before the core says whether it
takes the fill, so within one step the server's table holds that
step's offers beside the core's rows, and the owner clunks the ones
not taken before the step ends; an offer whose hold the table refuses
with `enfile` is a fill the owner does not make. Between steps the
core's rows take at most 57 of the server's 115 holds at a share of
256 KiB, closing rows among them. The table's other holds are its
clients', counted hold by hold, not node by node: each owner open's
handle, a second open of a node already held among them, and each
walk's hold for the record that walks.

**Idle rows give way to a client's hold.** When a hold that a
client's record needs, a walk's or an owner open's, finds the owner's
table full, the owner asks its core, by `erx_file:release/1`, a NIF
call that is a step like `erx_file:reply/2`, to let one idle row go.
The core decides which, under its lock: the least recently used idle
row, one that has no core open and no record on its row's open handed
to the owner and not yet answered, by the rule by which a fill past
the share closes a row; so a row in use, and a read in flight on a
row's open, are never let go. It ends that
row in its own step, with no closing: the row loses its values, its
pages going to the hand-on queue, the call's answer hands the
row's open back to the owner as `clunk`, and the row is free. A row
the share ends instead goes through closing, because its `close`
record waits in the owner's queue and the row must count in the share
until the owner has let the open go; a released row's open is let go
in the step that asked for it, since the owner clunks it before it
calls its core again, so at every call into the core the owner's set
and the core's rows agree and there is nothing for a later reply to
end. The owner leaves the node out of its set and makes the hold
again. Nothing reaches the released row afterwards: it had no core
open and no record with the owner, a later record that needs the node
goes to the owner by its grant, and a fill of the node is taken only
with a new open, as for any node the core holds no row of, since a
fill with no open makes no row. When the core has no idle
row the call answers none, and the hold answers `enfile`. A refused
offer asks nothing, since the cache does not evict itself to grow. So
a client meets `enfile` only when the table holds nothing but clients'
holds and rows in use: the share bounds how much of the table idle
rows take, and they give it back as clients need it. This costs one
NIF call into the owner's own core for each hold that finds the table
full, and nothing while the table has room; it adds no record and no
domain crossing. FAT's server is the owner whose table is bounded in
holds; an owner whose table never fills never makes the call.

**An owner's end.** An owner's row in its runtime's core is a resource
of the owner's process, whose monitor fires at the owner's end, as an
Erlang caller's does ([Waiting](#waiting)). The core then answers
`EIO` to every record in flight at that owner, each into the lane it
came on or to its caller in the runtime, empties and ends every node
row of the owner's tree, whose opens ended with the owner, and ends
every grant row of the owner and every open of their tables, core
opens and owner opens alike, in that step. A record that later names
one of those grants answers `EACCES` (check 2), and one that names one
of those opens finds no open and answers `EIO`, its `close` `ok`
(check 3), so the core keeps nothing for a client that never closes
them, and no row outlives its owner but for the moment its word takes
to reach the edge, below. In the step that ends the
owner the core drops the owner's records and end records still queued, and queues
in their place, behind the end records already queued for other
owners, the word of every row of the owner that still holds one, each
as `free` ("A word comes back once", above), in the room each row
keeps for its end record; a row whose end record the owner already
took holds no word and queues nothing. The edge takes them as it takes
end records and frees each, so an ended owner's words come back by the
same path and the same count as every other word, and no owner is
asked to take them. A row of the ended owner goes once its word is
taken, and at once if it holds none; a grant row goes once its table
has no row in use and its own word is taken, all as the port's
input task takes the hand-on queue, which nothing a client does
delays. The step
answers, as every step answers the doorbells to ring, the label of
each lane into which it wrote an `EIO`, each once, and its caller rings
those bells after the lock is let go. No core arms a deadline of its own.
An owner's waits on its medium carry the deadlines, 40 s for F2FS's
and FAT's block requests and for a keeper's request through the window
proxy, and a request past one ends the owner
([Admission](#admission)); a client's core learns of that end from the
`EIO` replies on its lane.

**Each tree.** The serving core takes every tree's records from its
lanes and checks them against the grant and open rows; fills are what
make it answer one itself.

| Tree | Its owner | What it fills | Its change report |
| --- | --- | --- | --- |
| F2FS, on `/data` and on a drive | the volume's process | attributes, the complete names of a directory one record read whole, pages | the files whose inode, node or dentry block values the step changes, read off the volume state as the step makes them dirty, the collector that also decides their versions; the whole tree when the step changes every file's version ([design-f2fs.md](design-f2fs.md#fills-and-change-reports)) |
| FAT, on a drive | the FAT server's volume process | attributes and pages; no names, since FAT's compare folded | the files whose version the step draws, which it draws at every write, truncate and setattr whether or not the file's entry comes out different, a named or a removed file's alike; the files and directories whose node in the server's table the step changes; and the directories whose entries the step changes in its batch; all before any commit writes them ([design-drives.md](design-drives.md#fills-and-change-reports)) |
| EROFS, `system` and a drive's | the volume's process | attributes, complete names, pages; its row's open keeps nothing at the server | none: nothing changes it |
| the media tree and a medium's raw tree | the media tree's process, the medium's raw process | nothing, so every open of them is an owner open: their names change with a medium's arrival and end, which no record makes, and a raw read or write is a keeper's work on the medium | none |
| a keeper's stream files, a display's `kbd` and `mouse` among them | the keeper | nothing, so every open of them is an owner open: its reads wait for events | none |

What moves out of Erlang at a server is the decoding of other domains'
records, the checks of a grant and an open, and the answer to a
`getattr`, a lookup and a read of what is resident. What the owner
keeps is every decision: what to fill, every change, F2FS's on-disk
format, its allocation, its transactions and its recovery.

### Requests by names, and stdio's buffer

Rung 1 needs none of the construction, and both halves are part of
their owning documents.

**A request that names its node by names.** In the file protocol's
term form a request may name its node by a fid and a list of names
instead of a fid made for it, so a `stat`, an `unlink`, a `mkdir`, a
`rename`, a `chmod` or a `readlink` by path is one request that makes
no fid, no owner's monitor and no clunk
([design-files.md](design-files.md#operands-by-names)). It is the term
protocol's form of a record's place, and its cases, a walk that stops
at a missing name or at a link, are the record's. Measured, a `stat`
falls from 42.1 to 36.8 us on `/tmp` and from 160.6 to 130.0 us on
`/data` under HVF, from three frames to one there
(`bench-investigations/2026-12-06-by-names/`). Rung 3 replaces the
term form with the record and keeps the cases.

**`st_blksize` is one request's largest payload**, 65,536, for a
regular file, and a stdio stream on a regular file takes a buffer of
that size, as FreeBSD's does
([design-programs.md](design-programs.md#descriptors-and-files),
"Request size"). A 768 KiB copy through stdio in parts of 4 KiB is 12
reads and 12 writes where it is 207 of each with a buffer of `BUFSIZ`
(`bench-investigations/2026-12-05-blksize/`).

## POSIX: what is kept, and what is weighed

erXos keeps a POSIX behavior where it costs little, and a behavior that
costs real speed or simplicity may be given up, with a clear error or a
documented difference and never a silent wrong answer (principle 5 of
the working agreement). Each rule that could cost this construction a
hop or a concept is weighed here; a rule given up states what it
gains, what it breaks and for whom.

| Rule | What it costs here | What relies on it | Kept, or the trade-off |
| --- | --- | --- | --- |
| One offset for every descriptor, thread and process that shares an open | a field of the description and its turn; no hop, since the offset is the caller's core's | a shell's `{ a; b; } > f`, every program started with its output redirected to a file, `make > log` | kept |
| `O_APPEND` places every write at the end, whoever else writes | nothing: the owner places the bytes inside its own step | every log a second process appends to | kept |
| A file unlinked while open stays readable | a hold on its node for each open, which each tree already has | temporary files made by `tmpfile`, an editor's swap file, a program replaced while it runs | kept |
| Exact `st_` fields | nothing: one fixed layout with a mask | `ls -l`, `make`'s comparison of times, `tar` | kept; the nanoseconds the Erlang `file` module drops stay dropped there |
| A process's record locks on a file end at every close of a descriptor of it | one mark for each process, and one record for the close of a descriptor that leaves its open other references, about 2.5 us on the board, an estimate | SQLite's default locking, `lockf`, mail spools; locks owned by the open, as `flock` gives, would need neither | kept: the cost is one record |
| A read records `atime` | a change at the owner for every read, so no read could be answered from memory alone | mail readers that compare `atime` with `mtime`; `tmpwatch`-style cleaners | given up, as no tree records it today: every read is answered from memory with nothing to write; such programs see `atime` set only at a file's making and at a `setattr`, as under `noatime` ([What a server keeps](#what-a-server-keeps)) |
| A store through a shared mapping, or a later write through a descriptor, and a `read` or a shared mapping of the same file see one file | the mapper, the session's table of open files, a change of owner for every record on a mapped file, a copy of each mapped page, and the write-back of stored pages | LMDB, SQLite with `mmap_size` set, Berkeley DB's regions, and any program that maps a file shared to read it; nothing in the tree | given up: `MAP_SHARED` of a file that can change answers `ENODEV`, whatever its protection. It gains the mapper, its table, the routing of a mapped file's records, the copies and the write-back, which Fiasco cannot support anyway, and breaks every program that maps such a file shared; a file that cannot change still maps shared ([Mapped files](#mapped-files)) |
| A file call can be interrupted by a signal | an open wait for a record, and a cancelled request to account for | nothing for a regular file's reads and writes, where POSIX's systems do not interrupt either; a blocking lock, which FreeBSD's `fcntl` ends with `EINTR` at a caught signal whose handler was installed without `SA_RESTART`, and restarts after one with it (`lib/libsys/fcntl.2`; `sys/kern/kern_lockf.c` sleeps with `PCATCH`), so a program can time a lock out with `alarm`; a terminal's and a pipe's waits are open and are not file records ([design-programs.md](design-programs.md#signals-in-liberx)) | kept for a blocking lock, as FreeBSD does: a caught signal wakes the waiting thread, which cancels the lock's wait, which has begun nothing, and the call answers `EINTR` or, after a handler with `SA_RESTART`, asks for the lock again ([Waiting](#waiting)); given up for every other file record: no record to cancel and no partial result, so a program that expects `EINTR` from a regular file's `read` never gets it |
| A path from a directory's descriptor (`openat`, `fstatat`, `fchdir`, every `*at` call) starts at that directory even after it is renamed | a second resolver, which starts at a node, asks its owner for each `..` and finds which entry of the receiver's table holds the node to apply that table's narrowing, beside the one that resolves text over the table | programs that hold a directory open while another process renames it or a directory above it: FreeBSD's `fts`-based walkers (`rm -r`, `find`, `du`), and an extractor that uses `*at` calls to stay inside a tree another process changes | given up: a directory's description holds the absolute path its open reached ([Descriptions](#descriptions)). It gains one resolver, from text over the caller's own table, so a passed directory reaches only what its receiver's table reaches. It breaks such a program when a directory it holds is renamed meanwhile: a path from the descriptor answers `ENOENT`, or reaches what now has the old name, as the path itself would. That answer is not marked wrong, and it weakens a guard: `fts` checks that an `fstat` of the descriptor still names the directory it walked before it `fchdir`s, but `fstat` answers the directory opened while `fchdir` and every `*at` call follow the path, so a process that can rename in a tree another program walks can steer that walker's unlinks to another directory within the walker's own table, never past it. A program whose tree no other process renames sees no difference |
| A blocking lock waits however many other locks wait | a wait entry for each waiting lock, at the client and at the owner, beside the work entries ([Admission](#admission)) | many processes queued on one lock file, as parallel jobs that serialize on it are | kept up to `file_records` (16) waiting locks of one domain at another; past them a blocking lock that must wait answers `ENOLCK`, FreeBSD's error for a lock request past a system's limit, where FreeBSD would let it wait; a lock that need not wait is granted as usual |

## The path of each call

P is the program, S its session, F the storage domain. "Call" is a
kernel IPC call and its reply. "Cell" is a reply cell written, the
program's doorbell rung, its executor run and the requester woken.
"Lane" is a record written into a record lane and its bell rung, and
the same for its reply. In the end state:

| Call | On `/tmp` | On `/data` |
| --- | --- | --- |
| `lseek` with `SEEK_SET` or `SEEK_CUR`; `close` | one call P to S; the step answers | the same, since the offset and the opens are S's; a `close` that ends its description sends F the open's `close` after the reply, and no program waits for it; F ends a core open's close itself and hands an owner open's to the volume |
| `fstat`; `lseek` with `SEEK_END` | one call; the step answers | one call, answered `wait`; a lane S to F; F's step answers from what the volume filled; a lane F to S; a cell |
| `stat`, `access` | one call; the resolver and the tree's step | the same five legs; S resolves to the place, F walks the complete names it holds and answers from the last node's row; a directory without complete names, or a node without its row's attributes, goes to the volume, a sixth leg |
| `unlink`, `mkdir`, `rename` | one call; the resolver and the tree's step | the five legs and the volume's step, which runs the change and reports it to F's core before the reply |
| `open` | one call; the step makes the description | for reading through complete names F holds, or with no access through no name, of a node F holds a live row of whose row's open allows it: the five legs, F makes a core open, S the description; any other, one that writes, creates or truncates among them: the volume's step too, a sixth leg, which makes an owner open with its own handle |
| `read`, 4 KiB or 64 KiB | one call; two copies: page to data slot, slot to buffer | the five legs; F copies the resident page into the lane's payload slot, S into the data slot, `liberx` into the buffer |
| `write` | one call; two copies | the five legs and the volume's step, which writes the device before it answers, as [design-f2fs.md](design-f2fs.md#what-is-durable-when) says |

Erlang processes on the path of a program's call: none on `/tmp`, and
none on `/data` for an answer in memory; the volume for a miss and a
change. Today a `stat` on `/data` passes the handler, a path call's
process, the grant and the volume, in three exchanges.

## How each requirement follows

| Requirement | How it holds |
| --- | --- |
| One offset for every descriptor, thread and program that shares an open | an `open` makes one description in the caller's core; `dup` costs no request; a spawn, a fork and a passed descriptor add a share to the same description; steps run one at a time under the core's lock, and a record that waits holds the description's turn |
| `O_APPEND` | on a tree of the core the step that writes sets the offset to the node's size first; at an owner the open carries the flag, the owner places the bytes at the end inside its own step, and its reply names where they landed |
| Unlink while open | a node lives while a name or an open holds it, at the core and at every owner; at a server an owner open holds it by its own handle and a core open by its row's open, which outlives every core open on it ([The serving core](#the-serving-core)) |
| `rename` | one step of a memory tree, or one record that its owner runs as one transaction |
| A request is answered once, and no answer reaches the wrong place | a waiting record is an entry with a generation; a reply is taken only for a live entry, from the owner it went to; an image's end detaches its records, and their replies still reach the core, which outlives every caller; a change made is never sent again ([Waiting](#waiting)) |
| A request is answered with what it did | a record a keeper holds is answered by its keeper alone, and an open's end waits for those answers before the open goes, so a write that lands is never answered as failed; `EIO` answers only a failure, whose outcome it leaves unknown ([Trees](#trees)) |
| Record locks end at every close | the process's lock mark, set before the owner is asked ([Record locks](#record-locks)) |
| Authority is checked at resolution | a path resolves over the caller's own table and working directory in the step; a table change takes effect at the next call |
| Each grant keeps its own root and rights | a namespace entry names its grant by number; the owner finds the row by that number among the sending domain's rows, an open records the grant it was made through, and a grant's end ends its opens and no other grant's ([Trees](#trees)) |
| Rights of a handle are checked where it is used | an open number is looked up in the calling image's table; the access mode and the authority are fixed at the open; the owner checks the grant's rights and the open's mode again on every record |
| The session can take a file away | the handler closes any open through the core and ends an image's entry with its image; a deleted gate fails every later call |
| A hung owner hangs no one else, and a stopped reader stops no owner | no thread and no process of the session waits for an owner: the step answers `wait` and the file thread goes on; a full lane leaves a record in its core's entry or a reply in its row, bounded by 16 records at each domain; at rung 3 an owner replies with `[nosuspend, notify]` (P3) |
| A waiting lock or a held read holds up no other call | a lock that asks to wait takes a wait entry, never a work entry, and an owner hands a keeper a record that waits for an event only on a wait entry, answering one on a work entry `held`, while a keeper's work on a medium, bounded by its deadlines, stays on its work entry, so it answers every record on a work entry within its own work and a domain's work entries at a server always come back; records that wait for another party are bounded by `file_records` at each domain, past which a lock that must wait answers `ENOLCK` and a held read waits in its domain for a wait entry ([Admission](#admission)) |
| A call reaches only its image | one gate and one channel for each image, the gate's label the image's incarnation, which a later image never shares; an `exec` gives the new image its own ([design-programs.md](design-programs.md#invariants), P11) |
| A walked fid at an edge names its file, not its path | the bridge's fid is an open with no access, which holds its node ([The bridge](#the-bridge)) |
| Text from a program is escaped at a sink | the core shows no text: a name is bytes of a tree |

## What each call costs

Each target is a sum of parts and is an estimate until its package is
measured; the last column says which parts are measured. Board figures
of kernel parts are board measurements; no part is scaled from HVF.

| Part | What it is | The board | HVF | Where the figure comes from |
| --- | --- | --- | --- | --- |
| T | one IPC call to a thread of another space and its reply, on the caller's CPU | 1.61 us | 0.25 us | measured: the root service's null call (`nullcall.root-cross-space`); the file gate's own call is measured by package 4 |
| D | a cell: the program's doorbell taken by its executor, and its wake of the requester | 3.45 us | 0.50 us | measured: the sum of two rows, `wake.trigger-take` and `wake.wake-same-cpu` |
| S | `liberx` and one step on an open | 0.6 us | 0.15 us | estimated |
| P | a path: its copy and one lookup for each of three names | 1 us | 0.3 us | estimated |
| C4, C64 | one copy of 4 KiB; of 64 KiB | 1 us; 20 us | 0.1 us; 2 us | estimated: C64 from Linux's own 64 KiB rows, which make one copy |
| B | a record lane's bell rung and taken by the other core's file thread | 2.39 us | 0.33 us | measured: `wake.trigger-take`, on a doorbell |
| H | one local hop: a message to an Erlang process of the same runtime and its answer | not measured | 1.6 us | measured: the lean record's hop from the handler to the tree's process |
| R | the round trip from a session to an Erlang owner in another domain, with the owner's step, every block in memory, at rung 3 | not measured | about 30 us for a read or an `fstat`, 61 us for a `stat`'s walk of one name and its `getattr` | measured as a whole, A and B together; not split into the connection, the owner's process and the step |

A call on `/tmp` is T + S, with P for a path and two copies for a
payload. A call on another domain's file answered in memory is T + S,
a bell each way (2B), the serving core's S and a copy for a payload,
and D; a miss or a change adds H and the owner's step. At rung 3 it
is today's session path and R.

**The owner's own time** is reported beside each latency row: the CPU
the owner spends on a record whoever waits for it, which a stamp of
the owner's step gives, and which a faster crossing does not change.

**Raspberry Pi 4 at 1.5 GHz**, a file in `/tmp`. "Today" and "Linux"
are measured ([The measurements](#the-measurements)); every target is
an estimate from the parts, two of which are measured on the board,
and the core's claim to meet a goal is a board measurement of
[package 4](plan.md#order-of-work-file-requests).

| Call | Today | Target with the core | The goal | Linux |
| --- | --- | --- | --- | --- |
| `fstat` | 180.1 us | 2.5 us | 10 us | 0.85 us |
| `stat` | 379.2 us | 3.5 us | 10 us | 1.74 us |
| `open` | 402.9 us | 4.0 us | 10 us | 2.15 us |
| `close` | 213.3 us | 2.5 us | 10 us | 1.04 us |
| `read`, 4 KiB | 168.3 us | 4.5 us | 10 us | 2.00 us |
| `write`, 4 KiB | 173.0 us | 5.0 us | 10 us | 2.11 us |
| `read`, 64 KiB | 267.8 us | 45 us | 53 us | 23.4 us |
| `write`, 64 KiB | 286.8 us | 37 us | 45 us | 15.2 us |
| 16 MiB read in 64 KiB calls | 117.7 ms | 14 ms | 16 ms | 8.42 ms |
| 16 MiB copied in 64 KiB calls | 291.3 ms | 40 ms | 42 ms | 27.0 ms |
| 1,000 files created and unlinked | 1,320 ms | 11 ms | 30 ms | no row |

The 64 KiB and 16 MiB targets are Linux's row plus the second copy and
the call. What stands above Linux on `/tmp` is that copy and, on the
small calls, `liberx` and the step. The `/data` figures by rung are in
[The ladder](#the-ladder). A write, a create or an unlink on `/data`
waits for the device and has no goal ([The budget](#the-budget));
package 0 reports each split into the volume's step and the device's
write.

**A cold file.** The first touch of a file on a medium costs what its
file system and its medium cost, as on any system that reads a medium,
and with the data cache 17 us more under HVF for keeping the block. On
the board's card that is the card's latency, which package 0 measures.

### Counting tests

Each stated cost has a test that counts and fails above the figure.
Counts are of both sides, the caller's and the owner's, through the
end of the operation's cleanup: a deferred `close` and a reply the
connection refused are counted until the owner's row is gone. Each row
states its conditions: one caller and no other step contending, and
the core's reserve holding at least the pages the operation needs
unless the row says otherwise. The rows through a gate are probes of
the programs suite on QEMU; the others run on the host.

| Operation | Conditions | Counted | The figure |
| --- | --- | --- | --- |
| `fstat`, `lseek`, a 4 KiB `read`, `close` of a file in `/tmp` | | the program's kernel calls; the core's steps; Erlang messages in the session; copies of the bytes; `short` answers | 1; 1; 0; 2 for the read, 0 otherwise; 0 |
| `stat`, `open`, `mkdir`, a `rename` within `/tmp`, and an `unlink` of an empty file | | the same | 1; 1; 0; 0; 0 |
| a 4 KiB `write` into new pages of a file in `/tmp` | the core's reserve empty | the program's kernel calls; steps; `short` answers; page fetches | 1; 2; 1; 1 |
| an `unlink` of the last name of a closed 64 KiB file in `/tmp` | the reserve full | steps; pages returned to the domain, after the step | 1; 16 |
| `stat` of a path of three names on another domain's tree whose names and attributes its owner filled | | records each way through the lanes; Erlang messages in either domain; opens made; rows left after the reply | 1 and 1; 0; 0; 0 |
| `open` for reading, a 4 KiB `read` and `close` of a file of another domain's F2FS tree whose directories' complete names, attributes and page its owner filled | | records each way through the lanes for each; records handed to the owner; opens the owner makes; the owner's opens of the file after the `close` | 1 and 1; 0; 0; 1, the row's open, until its row ends |
| the same at rung 3, on a stand-in owner | after a first record at that owner | frames each way between the domains, monitor signals among them; messages each way inside the client domain, through its sender; the owner's messages to any other process; opens made; the owner's rows after the reply | 1 and 1; 1 and 1; 0; 0; 0 |
| `open` for reading by a path, a 4 KiB `read` and `close` of a file of another domain's FAT tree whose attributes and page its owner filled | | records handed to the owner for the `open`, the `read` and the `close`; opens the owner makes; the server's holds of the file after the `close` | 1, 0 and 1; 1, an owner open with its own handle; 1, the row's open, until its row ends |
| a `mkdir` with `hold`, as the window system's client makes a window | a grant's owner over a stand-in tree, then the same grant with its opens spent | records handed to the owner for the directory and its open; opens made; directories made once the opens are spent | 1; 1; 0 |
| a `write` of 4 KiB on another domain's file, then a `read` of it from a second client | | records handed to the owner; change reports in the owner's reply; the second client's answer | 1; 1; the bytes written |
| `open`, a 4 KiB `read` and `close` on the same | | messages each way for each, the deferred `close` among them; copies of the read's bytes on both sides; the owner's rows and opens after the `close`'s reply | 1 and 1 each; 4: the cached block goes into the reply uncopied, then into the connection's lane, out of it, into the data slot, into the caller's buffer; 0 and 0 |
| a second 4 KiB `read` of the same block on F2FS's volume over a stand-in device | the block read before | device reads; cache inserts | 0; 0 |
| a 4 KiB `read` of a block never read | the data share full | device reads; cache inserts; evictions | 1; 1; 1 |
| a record that waits, from a program | | the program's kernel calls: the gate call, the requester's sleep, the executor's wait and its wake of the requester; cells written; steps | 4; 1; 2 |
| `file:read_file_info/1` of a file in `/tmp` | | NIF calls; messages | 1; 0 |
| an Erlang caller's `file:read_file_info/1` on another domain's file | | NIF calls; Erlang messages; records each way | 1; 1, the result to the caller; 1 and 1 |
| a program's `open` and an Erlang caller's `file:open/2` of a file one name below a stand-in owner's grant, own or of another domain | | records each way; the tree's walks; its getattrs | 1 and 1; 1; 0: the `eisdir` check reads the type from the last qid of the open's reply |
| an image that ends with 16 records in flight at a stand-in owner on work entries, 8 of them `open`s, and 4 locks waiting on wait entries, which the owner then answers | | writes into the image's data area after its exit step; `cancel`s sent, and those the owner acts on; `close`s sent for the opens made; the core's free entries of both pools, and the owner's rows and opens, after the answers | 0; 20, and 4; 8; 32, 0 and 0 |
| a client domain that stops reading, with 16 records answered at a stand-in owner | a second client sends 100 `stat`s | the owner's rows for the first client; the owner's time suspended; the second client's answers | 16; 0; 100 |
| a `read` of another domain's stream file at rung 3, held until a record comes, then answered | a stand-in keeper | messages each way between the domains; the tree's `read` callbacks; work and wait entries held while the read waits | 2 and 2: the record, `held`, the record again and its reply; 2; 0 and 1 |
| a 64 KiB `read` and a 64 KiB `write` of another domain's raw medium file, `/media/raw/diskN/data`, at rung 3 | the media domain's raw process over a stand-in window | for each, messages each way between the domains; copies of the write's bytes into the connection; the owner's messages to the keeper and the keeper's answers; work and wait entries held while it runs | 1 and 1; 1; 1 and 1; 1 and 0 |
| a `walk` of three names, a `mkdir` and a `getattr` through the bridge at rung 3 | a stand-in owner | records for each 9P2000.L message; `getattr` records sent for qids | 1 each; 0 |
| a 768 KiB file copied through stdio in parts of 4 KiB | | read requests; write requests | 12; 12 |
| the record's own copies: a program's `stat` and `open` of a three-name path in `/tmp`, and a 4 KiB `write` | `liberx`'s record writer and the step over a slot whose reads are counted, on the host | copies of the head; copies of the path; bytes of the slot the decoder reads; copies of the write's bytes out of the slot | 2 on Fiasco, the stub's into the public UTCB and the decoder's into the decoded record; 2, `liberx`'s into the slot and the core's out of it; the path's length; 1 |

## Concurrency and failure

A core has one lock, held for one step: a mutex of the runtime's own C
library, in the runtime's private memory, with no order among its
waiters and no inheritance of priority. The file thread and the NIF's
callers take it. None holds it across a wait, and the core calls
nothing that takes another lock, so it is last in every order. A
step's bound is the lock's hold time, but no bound on the wait for the
lock is promised: a scheduler that runs a NIF step holds the lock for
that step, and the three steps that grow with what is stored hold it
for their whole work. Contended calls, a truncation and a deep rename
are measured before any figure for them is stated
([watch list](track/performance)). A thread that faults while it
holds the lock ends its runtime, so nothing runs on over a half-made
step. An owner is one process and runs one record at a time.

| What happens | What follows | What the caller sees |
| --- | --- | --- |
| Two threads, or two programs, call on one description at once | the lock orders the steps; a waiting record holds the turn | each its own bytes; an offset advanced by both |
| A program ends inside a call | the step completes or never starts; the reply finds no caller and the file thread waits again; the exit record ends the image's entry, which drops its shares | nothing |
| The file thread has taken an image's record and has not stepped it when the image ends and a new image takes its index | the step finds the label's generation ended and runs nothing | nothing, in either image |
| A program ends with records in flight | each loses its destination, and the owner of each waiting lock is sent a `cancel`; the reply still reaches the core and is finished there alone ([Waiting](#waiting)) | nothing |
| An Erlang process that holds opens ends, at rung 3 | the sender, which monitors it while it has opens or records in flight, sends a `close` for each open at another domain and a `cancel` for each of its records on a wait entry; an owner of its own domain, which watches it while it has an open it made, a record a keeper holds or a waiting lock there, closes the opens it made, and no other process's, and flushes the keepers of its held records ([Crossings](#crossings)) | nothing; no owner keeps an open of it, and the other processes of its domain keep the opens they made |
| Many processes of the owner's own domain call it at once, at rung 3 | each tags its record with a reference of its own and takes no entry, so no two meet on a tag and none waits for another's entry ([Crossings](#crossings)) | each its own reply, none `EAGAIN` |
| A pause ends a call the file thread had taken | the call made again finds the slot `kept` or waiting | one answer; the request ran once |
| An owner stops answering | the records in flight at it wait, within the core's two pools for its domain, until its wait's deadline ends it, 40 s for F2FS and FAT; its end answers them `EIO` and frees their entries, and its supervisor starts it again ([Admission](#admission)); the file threads and the handler go on; a signal whose action ends the program ends it | a call on that owner waits, as on a disk that hangs, then answers `EIO`; once the owner holds every work entry of the domain at its server, the domain's calls on that server's other owners wait too, until its end; calls on every other server are not delayed |
| A server's core stops reading its record lane | the records for it stay in the caller's core, within its two pools for that domain; the file thread serves every other caller and lane | calls on that domain's files wait; no other call does |
| A server stops reading its connection, at rungs 3 and 4 | the domain's one sender runs with `async_dist`, so it is never suspended: at most `file_records` records of the domain wait on the connection's queue, and every further one for that server waits in the sender ([Crossings](#crossings)) | calls on that server's files wait; the program's other calls, its signals and its exit, and every other program, go on |
| `file_records` locks of a domain wait at one other domain | they hold the domain's wait entries there and no work entry; every other record goes on; a further lock that asks to wait takes a work entry and is granted at once or answered `ENOLCK` ([Admission](#admission)) | the waiting programs wait until their grants, a signal that ends them, or their owner's end; every other call goes on |
| A read reaches a stream file on a work entry | its tree answers `wait`; the owner gives the keeper nothing and answers `held`; the sender frees the work entry and sends the record again on a wait entry ([Admission](#admission)) | the read waits for its bytes, as on any stream |
| A read or a write reaches a medium's file | its tree answers `work`; the owner hands it to the volume or raw process on its work entry, which that process's answer frees ([Admission](#admission)) | the bytes, or what the medium did, as on any disk |
| `file_records` reads and locks of a domain wait at one other domain, eight windows' input at a display among them | they hold the domain's wait entries there and no work entry; every other record goes on; a further read its owner answers `held` waits in the sender for a wait entry | draw writes, `stat`s and reads of stored files go on; a ninth window's input waits until another window's read is answered, a flush or a close |
| A caller flushes a read a keeper holds | the sender sends the owner a `cancel`; the owner hands it to the keeper, which answers the read `EINTR` at once, or with the record it had already taken; that reply frees the wait entry. A read cancelled before it is held is answered `EINTR` by the sender when its owner answers it `held` | the read's reply, then the flush's |
| A process closes an open on which a keeper holds a read or a write, or ends | the owner flushes the keeper and takes no more records on the open; the keeper answers each held record, `EINTR` if nothing of it had begun and otherwise what it did; the owner sends each answer, or drops it for an ended caller, then clunks the open's handle and answers the close ([Trees](#trees)) | each held record's true result before the close's reply: a write that landed answers its count; nothing taken from the keeper for an ended caller |
| A client domain stops reading its replies | each reply is written into its position at once and stays there, unread, and the client's entries stay in flight, at most its own 16 on each pool, so it sends no more than they allow; at rung 3 the owner's sends to it are refused and the replies stay in the owner's rows, at most 2 MiB; every other client is served | the other clients see nothing |
| A grant is taken back while its owner has a record for it | at rung 3 the owner answers a record it has not run `EIO` and makes no open; at rung 6 a record the core handed on before `erx_file:revoke/2` runs as admitted, and an open its answer makes is ending at once: the core answers it `EIO`, with no number, and the open's end record carries its word for the owner to clunk; the grant's root and handle stay with the owner until the grant's end record, which the core sends when the grant's last open has ended, behind every record that named the grant ([The serving core](#the-serving-core), "Every row ends once"); at both, the grant's opens end, each after its held records are answered as at a close, and no other grant's, and a change already made stays made | `EIO` on that grant's files; a held record's true result |
| A server's core ends a node row while the owner is running an open of the node | the row's `close` waits in the owner's queue behind the open; the open is an owner open with its own handle, and a fill in its answer, sent without an open since the owner has not yet seen the close, meets the closing row and is dropped; the close then lets the row's open go and no other ([The serving core](#the-serving-core)) | the open, as without the core |
| A reply's fill does not fit in what the share has free | the fill is not taken; a refill of a live row has first let the row's old values go; it drops pages and closes idle rows until the share would hold it once their words are taken and their closes answered, and a row's open that came with it is answered as not taken and clunked by the owner in the same step; a fill larger than the share, or one that dropping every page and closing every idle row would still leave no room for, drops nothing | the reply, unchanged; a later read of that data goes to the owner |
| An owner, its domain or the connection ends | the caller's core answers `EIO` for every record in flight there and every description on it | `EIO` |
| An owner faults | every client's records and opens on the tree answer `EIO`, where a grant's process ended one client's; its supervisor starts it again, a new pid, which a client reaches through a grant made again, as after a server's restart | `EIO`; a program opens again |
| The sender faults, at rungs 3 and 4 | `kernel_sup` ends the runtime, since a restarted sender's pools would not match the owners' rows ([Crossings](#crossings), "The sender does not restart"); every owner drops the domain's rows and opens at its end | the domain's end |
| A tree's lock table ends | the tree's grants end, and with them every open made through them ([Record locks](#record-locks)) | `EIO` on those opens; a program opens again |
| The session's schedulers are busy | a record for an Erlang owner waits its turn; the file thread is no scheduler and runs when the kernel picks it | calls the core answers wait at most for the lock |
| `/tmp` reaches its cap | the step refuses whole | `ENOSPC` |
| A memory error in a core | the domain ends as on any fault of its runtime: a session with its programs, `/tmp` empty at its next start; a server with the files it serves, its clients' calls answering `EIO` | other domains run on |

## Refusals and error results

| Condition | Answer |
| --- | --- |
| A record outside the layout: an unknown operation, a slot past the caller's slots, a count over 65,536, a path longer than `prog_path_max` or than its slot, a NUL inside a path, a member of the other form (a grant, names from an open, a `name` or a lock's `owner` in a program's record, a path in an owner's), `here` or `now` in a field of another kind, a version other than the core's, a padding byte that is not zero, or any other refusal of [The record's binary form](#the-records-binary-form) | `EINVAL`, with nothing changed |
| A message at the gate that is not a record: another count of words, or any item | `EINVAL`, with nothing changed and nothing received ([Security](#security)) |
| A record whose gate label names an image entry that has ended, or another generation of its index | `EINVAL`, with nothing run |
| A sequence number that is neither the slot's last nor its successor, or a new record on a slot whose record waits | `EINVAL` |
| An open number the caller does not hold | `EBADF` |
| A read through an open made write-only, a write through one made read-only, and a read, a write or a `readdir` through an open with no access | `EBADF` |
| A change through a description whose authority is not `rw`, or through an entry or a grant that takes no write | `EROFS` |
| An open or a share when a program's image holds `prog_fds_max` opens | `EMFILE` |
| An open or a share when the programs hold the table less the Erlang's reserve, in rows or descriptions, or the table is full | `ENFILE` |
| An `open` at an owner whose grant already holds 4,096 opens of the sending domain | `EMFILE` ([Trees](#trees)) |
| A write, a create or a truncation that would pass `/tmp`'s cap, or pages the domain cannot give | `ENOSPC`, nothing written |
| A path through more than 32 links | `ELOOP` |
| A `rename`, a `rename_open` or a `link` between two trees, or between two grants of one tree | `EXDEV`; at a server, a later place that is a live grant or open of the sending domain's lane but of another grant than the record's one ([The serving core](#the-serving-core), "What the core compares") |
| A `remove` or a `rename_open` whose walked name no longer names the open's node | `ENOENT`, nothing changed |
| A `remove` or a `rename_open` from an open with an access mode | `EBADF` |
| A `remove`; a `rename_open`, from an open with no access made at a grant's root | `EBUSY`; `EXDEV` |
| An `open` with an access mode whose place does not follow, at a link: its last name, or with no names an open with no access that holds a link | `EMLINK` ([The file record](#the-file-record)) |
| A record that names, in any of its places, a grant number the sending domain's lane holds no live row for, or an open that is not a live open of that lane | `EACCES`; `EIO`, and a `close` of such an open `ok` with nothing done ([The serving core](#the-serving-core), check 3) |
| `erx_file:grant/5` for a domain with no live record lane at the runtime, or when every grant row of the core is taken | `{error, enotconn}`; `{error, enfile}`; nothing is made |
| A record from another domain that already has `file_records` records at the owner on the record's pool, work entries or wait entries | `EAGAIN` at once, with no row, and counted; erXos's runtime never sends it, and a record from the owner's own domain is never refused for a count ([Admission](#admission)) |
| A record handed to the sender for an owner of the sender's own domain | `EINVAL` at once, in `erx_file_answer`; nothing is sent, since that owner's reply would carry no envelope ([Crossings](#crossings)) |
| A lock that asks to wait, arrives on a work entry because the domain's wait entries there are all taken, and must wait | `ENOLCK` at once ([Admission](#admission)) |
| A read or a write on a work entry whose tree answers `wait` | `held`, to the sender alone, with nothing begun; the sender sends it again on a wait entry ([Admission](#admission)) |
| A `cancel` of a record that is neither a waiting lock nor held by a keeper | nothing; the record is answered as it would have been |
| A name in a place that is empty, `.`, `..` or holds `/` or NUL | `EINVAL` |
| A file whose owner, grant or connection ended | `EIO` |
| A read or a write a keeper holds when its open ends | its keeper's answer to the flush: `EINTR` if nothing of it had begun, otherwise what it did; before the close's reply ([Trees](#trees)) |
| A record that names an open whose end is settling its held records | `EIO` ([Trees](#trees)) |
| A reply whose tag names no live entry, an older generation, another owner's record or another operation, or that carries more bytes than asked | dropped and counted; nothing completes |
| A shared mapping of a file of `/tmp` or of an owner's tree, whatever its protection | `ENODEV` |
| A shared mapping with `PROT_WRITE` of a file of a local provider; `mprotect` to `PROT_WRITE` on a shared mapping of a file | `EACCES`; `EACCES` |
| A program's open whose path ends at an entry of the kind `handler` | `elsewhere` with the name it reached, `tty` or `draw`, nothing changed; every other call at that name, and every path through it, resolves as if the table had no entry there ([The handler's places](#the-handlers-places)) |
| A second `elsewhere` for one open, after its `window` | `EIO`, from `liberx` |
| A start or a replace whose table holds more than `ERX_NS_MOUNTS_MAX` and `ns_join_max` together, or whose count disagrees with its entries | `EINVAL`, nothing made ([One resolver](#one-resolver)) |
| The `open` control for a mount point whose entry in the image's table is of the kind `handler` or `ended`, or for a file the image check refuses; the `place` control for a directory open the image's table does not hold; an open of `tty` on the channel where the table the handler set holds no entry `handler` there, and `window` where it holds none at `/dev/draw` and the program has no window | `EINVAL` or `EIO`, `EACCES`; `EBADF`; `EINVAL`; nothing changed |
| An image's start that shares an open number the starter's table does not hold, or more opens than the new image's table holds | `EBADF`; `EMFILE`; the start refused and nothing made |
| A tree's own refusals | its errnos, as its design lists them |

Each count of refusals and dropped replies, an owner's, a core's and
the sender's, is part of its module's state, changed by its pure step
and read by that module's `info/1`. No row of `abi/inspection.txt`
shows them: only a sender that breaks the protocol moves them, which
erXos's runtime never does, and the row comes with the first view that
reads them.

## Security

**A program reaches a file only through its session.** F9 of
[design-files.md](design-files.md#invariants) stands: a program holds
its channel, its data area and its image's file gate, on which it can
only call, and nothing of any owner. The session's core resolves the
path, holds the description and writes the record an owner sees, so an
owner sees a domain and never a program.

**What a record can name.** From a program: an open number of the
calling image, a path resolved over that image's table, and a slot of
that image's data area. The image is the gate's label, its index and
generation, which the session set, so no field of a record selects
whose table is used and no record reaches a later image. At an owner:
a grant of the sending domain, by its number, an open of that domain,
and plain names below the grant's root. The sending domain is the
envelope's, which the receiving runtime set, so no field selects whose
grant is used, a grant number learned by another domain reaches no
row, and one domain's several grants on one tree keep their own roots
and rights. A record lane joins two domains' cores and nothing else,
so a reply goes back on the lane its record came on. A grant's number
is one its owner's runtime gives once, among the grants of all its
owners, so on a lane that carries records for every owner of a
runtime the number alone selects one owner's grant, and two owners
never both answer to one number ([Trees](#trees)).

**What reads untrusted input, and in which language.** A session's
core, C, reads its programs' records and the replies of the owners it
sent records to, beside the port driver and the funnel's channel mode,
which read the same programs' frames in C there today. Every field is
bounded by the generated decoder before the step uses it, every field
the step interprets is copied out of the slot once before it is
checked ([The record's binary form](#the-records-binary-form)), sizes
and offsets are added with checked arithmetic, and a reply is taken only for a live entry sent on
the lane it came back on, to the owner it names, with a count no
larger than asked. A serving domain's core, C, reads other domains'
records from its record lanes in the same way, by the same generated
decoder, and checks every record against the sender's grant and open
rows before it answers or hands it on, so a server's domain gains C
that reads another domain's bytes, with its fuzz targets below. Owners
of one domain are one authority: a domain can make one of its owners
answer for another, and can answer wrong bytes for its own files, as
it can today; it cannot complete a record sent to another domain or
one already answered. At rung 3 an owner reads other domains' records
in Erlang by the generated binary patterns, and a bridge reads an
edge's messages in Erlang with the codec.

**The serving core's trade-off.** Release 0.2 builds the serving core
and its record lanes for every tree ([Decisions taken](#decisions-taken),
decision 7), and so departs from the storage design's rule that a
parsing bug in a file system crashes a supervised process instead of
corrupting memory ([design-storage.md](design-storage.md)). 0.2 is a
development build that runs trusted code only, so until the security
closure what this risks is a bug of erXos's own code, not an attack.

* **What it gains.** A call on another domain's file whose answer is
  in memory is answered without an Erlang process at either end: a
  `/data` `stat` from about 65 us to about 2 us under HVF, and a
  resident 4 KiB `read` from about 33 to about 2, estimates
  ([The ladder](#the-ladder)); every other call between domains loses
  the sender's hop and its messages.
* **What it breaks, and for whom.** Every runtime that serves files
  gains C17 that reads memory another domain writes, a lane's
  positions and payload slots, and checks each record against its
  grant and open before it answers or hands it on, which its owners do
  in Erlang without it, where a fault ends what its supervisor ends;
  what that C compares is listed whole in
  [The serving core](#the-serving-core), "What the core compares". A memory error
  in that C ends the whole serving runtime: in the storage domain
  that is `/data` and every tree that domain serves, whose clients'
  opens answer `EIO` and whose F2FS recovers at the restart, as a
  failed request of `/data`'s volume already ends the domain
  ([design-recovery.md](design-recovery.md#requirements)); in the
  media domain it is every drive's volumes, where without the core a
  writer's failure ends its own medium's volumes and no other drive's
  ([design-drives.md](design-drives.md#failure-handling)). A memory
  error can also damage the runtime's memory before the runtime ends,
  and nothing bounds what a client reads or what a volume writes in
  that time: the `EIO` and the restart are the outcome of a fault the
  runtime stops at, not a promise for every memory error. A fault in the order of fills and change reports
  would answer a stale state as right, the one kind of failure this
  design never defers. The root's placement code grows by each
  connection's record lanes and bells, and on Fiasco a client's
  records spend the server's file thread without a charge to the
  client (FD31 of
  [design-fiasco.md](design-fiasco.md#downsides-against-erxoss-kernel)).
  Every user of `/data` and of a drive is exposed, through every
  program and service that reads a file there.
* **What bounds it.** Four requirements, each landing with the code it
  covers, with its test in [Tests](#tests):
  1. a lane is read once and bounds-checked: each sequence word is
     loaded once for each decision, with acquire order and before
     anything it publishes is copied, a position's head is copied by
     the one lane reader before a byte of it is decoded, every field the step interprets is
     copied out of its slot once, and every size and offset is checked
     with checked arithmetic against its slot
     ([The record's binary form](#the-records-binary-form));
  2. each lane parser has a fuzz target of its own, the serving core's
     reader of a client's lane and the client core's reader of a
     server's lane (below);
  3. fills and change reports have an exhaustive model test: every
     interleaving of a client's reads with an owner's changes, fills,
     reports and drops over a small tree, against the owner's answers;
  4. the wider fault scope is a published downside of 0.2, in its
     release notes with this paragraph's gains and losses
     ([plan.md](plan.md)).

  The host builds of the core run under AddressSanitizer and
  UndefinedBehaviorSanitizer at the milestone gate, as every C parser
  of untrusted input does.

**Revocation.** A program's authority is its image's entry and its
table. The handler closes any open through the core, a table change
takes effect at the next resolution, and an image's entry ends at its
exit record with its gate. A domain's authority at an owner is its
grants' rows: when a row goes, the owner refuses that grant's opens
from that step and no other grant's, and the caller's core answers
`EIO` for every description on it. Nothing is mapped into a program
from a tree, so nothing remains to unmap.

**The Fiasco gate and its labels.** A program can make Fiasco's own
IPC calls without `liberx`, so the stub's refusals protect nothing and
the file thread is written for a hostile caller
([design-fiasco.md](design-fiasco.md#message-gates)).

* *Items.* Upstream Fiasco maps a message's typed items before the
  receiver's code sees the message. The file thread's every wait goes through
  the backend's one receive, `erx_fiasco_wait`
  (`liberx/backend/fiasco/receive.h`), which closes the receive window
  first, and the kernel refuses every item a domain sends
  ([design-fiasco.md](design-fiasco.md#the-releases-fiasco-build),
  "Typed items come only from sigma0"), so the kernel maps no item,
  whatever the caller sends. The
  `fiasco-service-receive` chokepoint, which keeps that function
  `liberx`'s only wait, covers the file thread.
* *The message.* The file thread checks the count of words the
  receive returns before the record's decoder runs: exactly the
  record's count, and anything else is answered `EINVAL`. Nothing
  checks for an item: the receive does not report one, an item maps nothing
  through the closed window, and the step reads only the words the
  receive counted, so an item is no input of the step.
* *A send, and a caller that left.* A program can send without
  waiting for a reply, and a thread can be ended inside its call. The
  step runs for the image the gate names, which is what that image's
  own call would do. The reply is sent with a zero timeout, so the
  file thread never waits for a caller that is not there.
* *The label.* The root makes the gate with the image's incarnation,
  its index and generation, shifted left by two as its label, as it
  makes its own gates
  ([design-fiasco.md](design-fiasco.md#the-root-service)). Fiasco puts
  the rights of the sender's capability in a label's two low bits; the
  file thread masks them and reads the rest. A record already copied
  into the file thread's UTCB when its image ends carries the ended
  generation, which the step refuses, so no label names a later image
  however the file thread's receive and the image's exit interleave
  ([The file gate and the file thread](#the-file-gate-and-the-file-thread)).
* *The wait.* The file thread waits in Fiasco's own receive for its
  gates' callers. A gate that carries
  messages is not one that queues fault records, whose thread sleeps
  on a semaphore the root posts, and the backend's call table says how
  it tells the two
  ([design-fiasco.md](design-fiasco.md#the-call-table)).

On Fiasco the gate narrows downside FD3
([design-fiasco.md](design-fiasco.md#downsides-against-erxoss-kernel))
from "gates carry fault and exit records only" to "and a session's
file records, as words", and capabilities still move only by
`erx_cap_pass`.

**What a caller can spend.** A program: one step at a time for each of
its threads, each bounded, on the session's CPU; pages of `/tmp` up to
the cap; one gate, one image entry, its opens up to `prog_fds_max` within the programs' pool,
and 16 request slots. A domain at an owner: 16 records, those its ended
images left and those whose replies it has not read among them, and
their replies, in the lane's payload slots that client's records
already hold; 4,096 opens for each of its grants
([Trees](#trees)), and grant rows only as the server's policy grants
them, none of which outlives its revoke, its lane or its owner
([The serving core](#the-serving-core), "An owner's end"); 16 waiting locks and held reads and writes, with
their replies in the lane's other 16 payload slots, and held locks up to each grant's
share of 256 ([Record locks](#record-locks)); and the owner's time for one record at a
time. An edge at a bridge: 256 fids and 64 requests in flight. A client
that reads many files makes the block cache drop other clients' clean
blocks, and costs them a device read, never a wrong answer. A ring of
a record lane's bell runs the server's file thread once for each
delivery taken, at the server's base level, as a ring of a lane's bell
runs its group's dispatcher. On Fiasco the owner's CPU and the file
thread's are not charged to the client (FD31).

**Fuzz targets**, each landing with its parser:

| Target | Input | Oracle |
| --- | --- | --- |
| the record decoders, C | a record's caller's form, its owner's form and an owner's reply, each with its slot | no read past the head, its sizes or the slot; no byte of the slot read twice |
| the record codec, Erlang, `erx_file_record` | the same bytes | the C decoder's answer for the same bytes |
| a client's record lane, at the serving core | a client's positions, sequence words and payload slots, changed between and during looks | no read outside the positions or the payload area; no word read twice for one decision; no record of one client completes or reads another's |
| a server's record lane, at the client's core | a server's positions, sequence words and payload slots, with replies of retired generations, of entries not in flight and of oversized counts | no read outside the positions or the payload area; a reply completes only its own entry in flight, once |
| the serving core's step | records from three clients through their lanes, with fills, change reports and drops of resident nodes between them | the owner's answer for the same state; no answer above a grant's root or beyond its rights; no answer from a state the owner never had |
| the step | sequences of records from two images, with images ending and indexes given out again between them | `erx_ramfs_core` and the description's rules; no reply that names another image's state; no record stepped under a label whose generation ended |
| the resolver | a table up to its bound, with entries of every kind, a facet map with rows of every form and without rows some keys name, a working directory and a path | the Erlang resolver's actions over `erx_facets`'s tables of the same values |
| the reply check | owners' replies to a core's records: tags of another owner's entries, duplicates, retired generations, other operations, oversized counts | every accepted reply is within its request and completes a record sent to that owner, once |
| an owner's tables | sequences of records from three client domains, one holding two grants on the tree with different roots and rights, with grants made, taken back and made again, numbers sent by the wrong domain, replies refused by a connection, and domains ending between them | a flat model of the tree and its grants; no open of one domain reaches another's; no record passes above its grant's root or beyond its grant's rights; a grant's end ends its own opens only |
| the bridge's fids and tags | an edge's 9P2000.L messages: `walk`, clones, `lopen`, `lcreate`, I/O, `rename`, `remove`, `clunk`, `flush`, `version` and the edge's end, with renames and unlinks of walked files between them, over a stand-in owner | a model of 9P2000.L's fid and tag rules; every walked fid names its file, not its path; no reply after its `Rflush`; nothing held after `version` or the edge's end |
| the directory entries `liberx` reads from its slot | a slot's bytes | as today ([design-programs.md](design-programs.md#descriptors-and-files)) |
| raw IPC at a file gate, on Fiasco, in the system-call campaign ([design-fiasco.md](design-fiasco.md#contract)) | native calls and sends that bypass `liberx` | nothing is mapped into the session; the file thread answers the next caller |

**What leaks.** A reply is written to the caller's own cell, slot and
words. Attributes and bytes come only from nodes the caller's table
reaches. An owner answers a domain only from the nodes below its
grants' roots.

## Owners and coordination rules

What a maintainer must understand to follow a file call: the
**owners** of state, each with what it holds and how long it lives,
and the **coordination rules**, each one obligation that joins more
than one party and that a change must keep.

**Owners of state.**

| State | Its owner, and its life |
| --- | --- |
| a program's opens and narrowed table | the core's image entry, from the image's channel to its exit record |
| a program's working directory | the core's image entry, set by the step alone; `liberx` keeps the text `getcwd` answers, from its own `chdir`'s answer |
| an open file's offset and flags | a description, a row of the core, while a share or a waiting record names it |
| the handle of a path call | none: the record names a place |
| a request on its way | an entry of the core's records in flight, until its reply or its owner's end; for a program also a request slot's state and its reply cell |
| a request that waits at a server | the owner's record row, until the connection takes its reply |
| a client's handles at a server | the owner's open rows, each until its `close`, its grant's end or its domain's end |
| a client's authority at a server | the owner's grant row, by a number its runtime gives once, the grant's life |
| the namespace table | a value the core holds |
| `/tmp`'s tree | the core |
| records past a pool's entries | the caller's core, until an entry frees; a reply never waits, since its position is its record's |
| what a server answers from memory | the serving core, written by the owner alone through fills and change reports |
| pages for the core's steps | the core's reserve, refilled outside the lock after a `short` answer |
| an image's identity at its file gate | the gate's label, the image's index and generation |
| an edge's fids and tags | the bridge, mapping them to descriptions of its core, opens with no access among them, the edge session's life |
| a mapped file's bytes | none: a mapping is of the file's sealed object, and only a file that cannot change maps shared |
| the locks of a tree | its lock table, and each process's lock mark in the core |
| a tree's data | the owner; the block cache for metadata and data |

The processes on a file call's path are the owner, a lock table and
the bridge, three kinds, where a shared mapping of a changing file
would add the mapper as a fourth, and none on a call answered from
memory. None of them lives for one request or one open, and no alias
or monitor is made for a request.

**Coordination rules.**

| Rule | How it is kept |
| --- | --- |
| A program's call runs once, though the kernel may end it and it is made again | the core's slot states |
| A reply reaches the program without waiting for room | the reply cell, written by one step and published by a release store of its sequence word |
| A reply reaches only its request | the tag's generation, and the client's checks of its reply on the tag |
| A request that waits ends once | the entry ends at its reply or its owner's end; any other end detaches it |
| A handle ends once, at its close or its holder's end | an open row ends at its `close`, its grant's end or its domain's end, which `monitor_node/2` reports at rung 3 and its lane's end at rung 6 |
| An unlinked file lives while an open needs it, and one client's cleanup never frees another's | an open's handle, which only its `clunk` lets go, and a walk's hold for one record ([Trees](#trees)); at a server an owner open's own handle, or for a core open, which makes nothing at the owner but a hold, its node row's open ([The serving core](#the-serving-core)) |
| One request at a time uses a shared offset | the description's turn |
| A path call reaches the side that serves its place | the core's step, over the program's one whole table, for every call but an open of the handler's two names, which it answers `elsewhere` with the name, the result of the call's one resolution; the handler resolves nothing; an open is carried only the way of the side that made it ([The handler's places](#the-handlers-places)) |
| A description outlives a close while a request uses it | the description lives while a waiting record names it, and its owner's open is closed after |
| A clunk or a `remove` waits for its fid's requests, and flushes answer in order | at the bridge, for its edge |
| Both sides read one grammar | one generated record grammar |
| Authority follows the sending domain | a grant row found by its number among the sending domain's rows; numbers that its runtime gives once, across all its owners |
| Locks end at every close of a descriptor ([design-files.md](design-files.md#locks)) | the lock mark, and `/tmp`'s lock generation |
| A walked file stays named across a rename or an unlink | an open with no access, and the check of the walked name before a `remove` or a `rename_open` from it |
| A step never stops half-way for want of memory | the reserve and the `short` retry |
| A record reaches only the image its gate was made for | the label's generation, checked in the step |
| A sender never waits for a stopped peer | two pools of `file_records` entries for each pair of domains, one for work and one for records that wait for another party, kept by the one point every record for another domain passes; a full lane holds a record in its core's entry or a reply in its row |
| A server answers from memory only states its owner had | the owner writes every fill and change report, and a change's report enters the core in the call that publishes its reply |

A shared mapping of a changing file would add one rule, the mapper's
routing, as the core's change of owner for every record on a mapped
file. Each rule is a field of a row and a rule of the step, never an
obligation a process keeps by its mailbox and its life.

So each state has one home: an open file's state in one row of its
caller's core, a tree's grants, opens and records in its one owner. No
process lives for one request or one open, no term grammar runs inside
the machine and no server monitors into its clients' domains. The
coordination a maintainer must keep lives in the cores and the owner,
and a C thread that answers at a gate is where most of its rules come
from; what it buys is the time the ladder measures. The Erlang
resolver and the Erlang tree stay in the source tree as the oracles
the C is tested against, and ship in no image.

What a maintainer takes on is the core's C, about 4,000 lines by an
estimate scaled from the 1,287 lines of `erx_ramfs_core.erl` and the
542 of `erx_path.erl`, and for a server its fills, change reports,
grant and open rows and record lanes, about 1,500 lines more, an
estimate from the size of those parts alone. These are estimates of
size, and no claim of simplicity rests on them.

## Tests

Each passing case is paired with a seeded fault that the case must
fail on. The cases that take a record lock, wait for one or cancel a
waiting one land with record locks
([plan.md](plan.md#order-of-work-file-requests)).

The cases of grants and opens check those rows wherever they are kept.
At rung 3 they run on `erx_fs_owner` ("Grants are their domain's", the
two cases of "A grant's opens are bounded" and the fuzz target "an
owner's tables", in `test/erlang/erx_fs_owner_tests.erl` and
`tools/fuzz/erx_fs_owner.rb`). With the serving core they run on the
core on the host, with stand-in owners and records arriving on lanes:
the same passing cases, and the same seeded faults planted in the
core's C. The Erlang cases go with the owner's copies of the rows, in
the same change, and the owner's other cases, its tree's callbacks and
its keepers, stay.

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| Record decoders (host, differential, and their fuzz targets, for a record's caller's form, its owner's form and an owner's reply) | the same bytes, from the fuzzer and from `erx_file_record`'s encoding of random records and replies of every operation in each form, each also changed in one byte, one size, one case number or one bit, are taken or refused alike by the C decoder and by `erx_file_record`, and the fields of a record both take are equal; every record and reply either takes encodes back to exactly its bytes, the head and the tail its sizes cover; a binary with a byte past its record is refused; no input reads past its head, its sizes or its slot | the bound of a name's length removed: the fuzz target reports the overrun under AddressSanitizer, and the C decoder takes a record Erlang refuses; or a padding byte left unchecked in C, or a member of the other form left unchecked: the same |
| Record terms of each form (host, `erx_file_grammar`) | a `mkdir` without its `name` and a `lock` without its `owner` are taken in the caller's form and refused in the owner's, and with them the reverse; an owner's `getattr` reply `{ok, Attr}` is taken in the owner's form and `{ok, Attr, Dev}` in the caller's, each refused in the other; a place of the case `cwd`, an offset `here` and a `seek` are refused in the owner's form, and an owner sent any of them answers `einval` before any callback | the form ignored for a marked member, so both shapes are taken in either form: the refusals fail |
| A flags kind of the ABI (host, the ABI generator and `erx_file_record`) | `attr`'s `valid`, of the kind `@p9_getattr_mask`, decodes from its mask to its names in the order of their bits and encodes back to the same bytes; a kind word `@NAME` naming a limit, or nothing, fails generation with its line | `@NAME` resolved among every top-level name rather than the `flags` types: the limit's kind generates and the case fails |
| A tail is read once (host, the decoder over a slot whose reads are counted byte by byte) | for the largest record of every operation, each byte of the tail is read at most once, and a write's bytes not at all | a name's length read again when its bytes are copied: a byte read twice |
| A program names only paths (host, the step over a stand-in owner) | a program's record whose place is a grant's number, or an open with names, or that holds a `name` or a lock's `owner`, answers `EINVAL` and reaches no owner; its `stat` of a path the narrowed table does not reach answers `ENOENT`; an Erlang caller's `open` with no access from a grant's root, as the bridge's `attach` sends it, reaches the owner and answers the place's qids | the place cases decoded alike for both forms: the program's record walks the grant's tree past its table |
| A lock speaks for its process (host, the step over a stand-in owner, with package 3b) | a program's `lock` whose `owner` holds another process's `ProcId` answers `EINVAL`, and one whose `owner` is zero reaches the owner with the `ProcId` the gate's label names | the decoder takes the program's `owner` and the core keeps it: the stand-in sees the other process's `ProcId` |
| A last link the record follows (host, an owner over a tree with a link, and the step) | a `setattr` whose place follows and ends at a link answers `walked` at it and leaves the link and its target as they were, and the step's resolver then changes the target; one whose place does not follow changes the link | the owner ignores the place's `link`: the link's mode changes on a `chmod` |
| `here` and `now` stay where they belong (host, the step) | a program's `read` at `here` reads at the description's offset; a `setattr` whose size is all ones, a lock whose start is, and an owner's form holding either value answer `EINVAL`; a time of `now` reaches the owner as the core's clock | `here` admitted by the kind `offset`: the `setattr` reaches the owner |
| `st_dev` (host, the step over two stand-in owners) | a `stat` of a file in each of two trees whose qids' paths are equal answers two `dev`s, and two paths into one tree answer one | `dev` taken from the owner's reply: both `stat`s answer 0 |
| A program of other layouts (host, the step) | a call whose head holds another version answers `EINVAL` and runs nothing, and an owner's decoder refuses a record of another version the same way | the version unchecked: the record runs |
| An extended attribute's size (host, an owner over `erx_ramfs`) | a `getxattr` with a count of 0 answers the value's size and no bytes, and one with a count below the value's size answers that many bytes and the whole size | the size taken from the bytes answered: the first answers 0 |
| The step against the oracle (host, property) | random sequences of records give the replies and the tree that `erx_ramfs_core` and the description's rules give | an append that writes at the description's offset: the tree differs |
| A handle is answered once (host, `/tmp`'s tree) | two opens of one file, the first clunked twice: the second still reads, and the node is freed only at the second's clunk after an unlink | an open's handle made of its node's inode number, with a count of opens on the node: the second clunk ends the other open, whose read answers `EBADF` |
| A walk's hold has one holder (host, the core with `erx_ramfs` over a stand-in client domain) | between `erx_ramfs`'s walk of `/tmp/a` and its `getattr`, a program's step walks to `a`, opens it, unlinks it and closes it: the `getattr` answers the node with `nlink` 0, and the node is freed at the record's end | the core's step setting and clearing the walked mark as it walks: the `getattr` answers `ENOENT` |
| The reserve keeps its keep (host, the core over `/tmp`'s tree, property) | after every step of the oracle's random sequences the reserve holds at most 18 pages, and the pages the core took from the domain less those it gave back equal the pages the tree holds | the core's step not taking the pages past the keep: an unlink of a 64 KiB file leaves 34 in the reserve |
| The tree's memory per cap (host, `/tmp`'s tree) | with a cap of 4 MiB, hard links with names of 48 bytes and then of 11, symbolic links with texts of 257, 65 and 1 byte, each made until the cap refuses and then removed, and last one file written until the cap refuses: the pages the tree holds are at most the bound of [design-tmp.md](design-tmp.md#the-trees-memory) | a freed cell left out of the free cells, so each kind cuts pages of its own: the pages pass the bound |
| One offset (host threads, under ThreadSanitizer) | two threads read one description of a 2,000-byte file one byte at a time; every byte is read once | the offset read outside the lock: a byte is read twice, and the sanitizer reports the race |
| One offset at an owner (host, a stand-in owner that answers in any order) | the same two threads on a file of another owner; every byte is read once | a read that takes no turn: a byte is read twice |
| A shared open (programs suite) | a child started with an inherited descriptor reads from where its parent stopped; `{ a; b; } > f` holds both outputs | the share made as a copy of the description: the child reads from 0 |
| A description keeps its authority (programs suite) | `fchmod` through a descriptor opened read-only succeeds through an `rw` bind and answers `EROFS` through an `ro` bind of the same file, also after a child inherits it | the check made against the access mode |
| A directory handed to a narrower program (programs suite) | a child whose table does not reach `/tmp/a` holds an inherited descriptor of `/tmp/a`, and `openat` of `b` from it is `ENOENT`; a child whose table reaches `/tmp/a` opens `b` from the same descriptor | the path resolved over the opener's table: the first child reads `b` |
| Unlink while open (host, programs suite, on `/tmp` and on `/data`) | reads go on after the unlink; the space is freed at the last close | the node freed at the unlink: a use after free, or `ESTALE` |
| A hold belongs to its open (host, property, one owner over F2FS's volume and the FAT volume on stand-in devices and over `erx_ramfs`) | two grants of two domains open one file, one with an access mode and one with none, and it is unlinked; random sequences of records through either grant, walks of other files among them, closes, a repeated `clunk` of an ended handle, and either grant taken back, leave the file readable through the other grant's open until that open ends, and freed at its end | holds kept by the calling process: once the first grant is taken back, or once a walk through it is forgotten at its step's end, the second grant's read answers `ESTALE` on F2FS and `ENOENT` on FAT |
| A close while a record waits (host, exhaustive over the orders of a waiting read, a close by another thread and the reply) | the open's number is free at once; the read completes with its bytes; the owner's open is closed once, after it | the description freed at the close: a use after free; or the open closed before the reply: `EBADF` |
| A step that does not answer changes nothing else (host, property) | for `short`, the core before and after is equal; for `wait`, equal but for the slot, the turn and the record's entry | a `read` that advances the offset before it waits |
| A call runs once (programs suite on Fiasco, and the slot's states exhaustively on the host) | a paused program's call is ended and made again before the file thread takes it, after the step and before the reply, and while the record waits; each time an appending `write` lands once and a `read` advances the offset once | the slot's check removed: two copies of the write |
| A reply is published once (host threads, under ThreadSanitizer) | a slot driven through records N and N+1, whose completions run on two threads with the first delayed: each requester takes its own reply and bytes | the cell written after the lock: N's reply lands over N+1's; or the sequence word stored before the reply: the sanitizer reports the race |
| A reply before `wait` (programs suite, a stand-in owner) | a record answered before the file thread's `wait` reaches the caller: the caller returns the reply, once | the requester sleeping before it checks its slot: it never wakes |
| A reply is held to its request (host, two stand-in owners) | a reply with more bytes than asked, for no record in flight, with another owner's tag, a duplicate, a retired generation or another operation completes nothing | the count taken from the reply: the core copies past the data slot under AddressSanitizer; or the owner not compared: another owner's reply completes the record |
| A record outlives its caller (host, a stand-in owner in another domain, and one in the caller's own) | an image ends with a `read` and an `open` in flight, a new image takes its index, and then the owner answers; an Erlang process ends with an `open` in flight; and an Erlang process ends with no record in flight, holding an open at each of the two owners: nothing is written into either image's area, each open made is closed once, every entry is free and neither owner holds a row or an open | the answer routed by the image's index: the new image's cell takes the old reply; or the reply delivered to the calling process alone: the owner's open stays; or the sender's monitor dropped with the caller's last record in flight, or the own-domain owner's monitor removed: the held open stays at that owner |
| A grant's opens are bounded (host, an owner) | 4,096 opens through one grant succeed and the next answers `EMFILE`, while another grant of the same domain on the tree still opens; after a `close` the grant opens once more | the count kept for the domain rather than the grant: the second grant's open answers `EMFILE`; or the count not lowered at a `close`: the open after it answers `EMFILE` |
| The serving core holds only its owner's states (host, property, F2FS's volume over a stand-in device as the owner) | reads answered by the core interleaved with writes, truncations, renames and unlinks through the owner: every answer equals the owner's for a state between the record's arrival and its answer, and a read after a change's reply sees the change | the change report applied after the reply is published: a read after a write's reply returns the old bytes |
| F2FS's report is its changes (host, the volume over a stand-in device as the owner, no checkpoint between the steps) | a create, a `mkdir`, a link, an unlink, an `rmdir`, a rename over an existing name, a setattr of the mode, of the times and of the size, a write and a truncate, each after a `stat` of every node it touches: after its reply the core's answer for each equals the volume's; a checkpoint, a cleaner pass and an `fsync` record report nothing | seeded apart: the report taken from the node blocks the step's plan writes, so after an unlink's reply the core still answers the name; the report taken from the files whose version the step draws, so after a `chmod`'s reply the core answers the old mode |
| FAT's report is its changes (host, the FAT volume over a stand-in device as the owner) | an open file unlinked and then written, truncated and given new times, and a named file written while its directory's sector is still in the batch: after each reply an `fstat` through the core answers the volume's size and times; a named file read through the core, then overwritten in place by as many bytes within one two-second FAT time, so its first cluster, size and time come out as they were: the next read through the core answers the new bytes | seeded apart: the report taken from the directories whose entries the batch changes alone, so the unlinked file's `fstat` answers its old size; the report taken at the batch's commit, so the named file's `stat` answers its old size until the commit; the report taken from the table's nodes whose fields the step changes, so the overwritten file's read answers its old bytes |
| A core open rests on its row's open (host, the serving core with F2FS's volume and the FAT volume over stand-in devices as owners) | an F2FS file made resident by a `stat` through complete names, opened for reading by two clients, read from what is resident and closed: records handed to the volume 0, opens it makes 0; opened again and unlinked by a third client, it stays readable through the core, a page never filled is read at the volume on the row's open, and the file is freed at the core's close of that open after the last close; a FAT file resident between two walks answers one path; a fill that crosses the core's close of a row's open is not installed, and after every reply the volume's set of the core's rows equals the core's rows, closing ones among them | seeded apart: the row's open made by `hold` for a file the fill names readable, so the read of the page never filled answers `EBADF`; emptying a row's values closes its open while a core open is on it, so a read after the unlink answers `estale`; a fill that crossed the close installed, so the FAT file's row keeps a path the table gave up, a write's report misses it and its `stat` answers the old size |
| An owner open keeps its handle (host, the serving core with the FAT volume and a medium's raw tree over stand-in devices as owners) | two writing opens and a reading open of `/media/raw/diskN/data` through the core: the volumes come back at the second writer's close, while the reader is still open; a FAT file the core holds a row of, opened for writing through the volume while the core closes the row, so the open's answer crosses the close: the open writes, reads and closes on its own handle, and the file leaves the server's table only at that handle's `clunk` | seeded apart: one handle for each node, as one hold of each node would be, a second open answered from the first's handle and only the node's last close sent on, so the volumes come back only at the reader's close; the crossing open taken into its closing row as a core open, so after the row's close its `fstat` answers `ENOENT` |
| The share bounds the core's rows at the owner (host, the serving core over the FAT volume on a stand-in device as the owner) | at a share of four rows, one client walks and `stat`s twenty files while another holds core opens on three: after every reply the server's table holds at most four of the core's opens, closing rows among them; every record is answered as without the core; a fill the core does not take leaves its reply as it was, and its row's open is clunked in the same step | seeded apart: a closing row not counted in the share, so fills that cross the closes leave the core with more than four at the server; a row's open the core did not take left unclunked, so the table holds more of the core's opens than the core has rows |
| Idle rows give way to a client's hold (host, the serving core over the FAT volume on a stand-in device as the owner, its table cut to a few holds more than a share of six rows) | one client `stat`s six files, so the core holds six rows; a second client holds a core open on one of them; a third client's core open reads another, its block request held at the stand-in device, and a second thread of that client closes the open while the read waits; a fourth client opens files by path until one answers `enfile`: every open before it succeeds, the four idle rows go least recently used first, each released row's open is clunked exactly once, before the owner's next call into its core, and the released row is free in the step that released it, so a fill of a released node in the same step's reply, with a new open, makes a new row, the row with the core open and the row with the read in flight stay, the owner answers the held read on its row's open once the device answers, and the open that answers `enfile` finds the table holding only the mount's root, those two rows and the fourth client's holds | seeded apart: the owner answers `enfile` without asking the core, so an open answers `enfile` while idle rows hold the table; the core's choice ignores records in flight on a row's open, so the row with the held read is let go and the read answers `EBADF`; the core also sends a released row a `close` record, so the owner sees a close for a handle it has clunked and the test counts two clunks of it; the released row left closing: the fill of the released node in that step's reply meets it and is dropped, and the test finds no row for the node |
| A reply's fills meet the reserve (host, the serving core with a stand-in owner) | with the reserve empty, a reply that fills a directory of 2,000 names and 40 pages answers `short` with the count of pages its cells need and changes nothing, the record still in flight; given those pages, the same reply is answered as with a full reserve, every name found at the core and a name the directory lacks answered `ENOENT`; a fill larger than the share asks for no pages and is not taken; a reply of ten fills each of half the share asks for at most a share's worth of cells and takes only the fills its count holds; pages past the keep go back at the step's end, and the pages cut for the owner's cells stay within its share times 4,096 / 3,840 and one page | seeded apart: the count taken after the names are installed: the `short` leaves half the directory resident and marked complete, and a lookup of a name of the other half answers `ENOENT`; or each fill checked against the share alone: the ten fills ask for five shares' worth of pages |
| A fill is checked whole before it is taken (host, the serving core with a stand-in edge that counts the words it copies and the answers it gets) | one reply with a `rename_open`'s new word and four fills: one well formed and within the share, one past the share, one whose names repeat a name, one with a page at the index its size ends at; the first is taken and its names and page answered at the core, the other three are not taken and the reply is published as without them; every place of a word is answered once, the kept ones none, the rows' opens not taken `clunk`, the pages not taken `free` and the `rename_open`'s place the word it displaced, `free`; the edge's copies less its frees are the words the core keeps | seeded apart: the names' order not checked: the repeated name is installed and a lookup of it answers the second name's qid; or the page index checked against the page count plus one: a read past the end answers the filled page's bytes; or a not-taken row's open answered `free`: the stand-in owner's set holds a node the core has no row of, and the next fill of it comes without an open and is not taken |
| Dropped pages leave by their owner's list (host, the serving core with a stand-in edge and two owners) | a report of the whole tree that drops 10,000 pages of one owner while the other owner's end record and a client's record are queued behind it: the dropping owner is linked onto the queue once, `erx_file_next` hands back each page's word once as `free`, the share counting each page until its word is taken, and then hands on the other owner's end record and the record in their order; a page dropped while its owner's list is queued joins the list without a second entry; the owner's end with a list queued frees its row and its cell pages only once the list is empty | seeded apart: the owner linked onto the queue at every drop: the queue's links form a loop and `erx_file_next` never finds it empty; or the owner's entry taken off the head with its first page: the other 9,999 words never come back and the share stays full; or an ended owner's row freed with its list queued: the next owner given that index hands its pages back against the wrong share |
| One reserve for `/tmp` and the owners (host, the two modules with `/tmp`'s tree and an owner's cell set over one reserve) | the tree fills its cap with names, an owner fills its share with names and pages, both end; every cell page each cut is back in the reserve, the pages past the keep come out of one `erx_file_reserve_spare` zeroed, and the tree then writes to its cap again taking from the domain only the pages the owner's cells did not return; the tree's own tests, its differential test against the Erlang oracle and "The tree's memory per cap", run unchanged over the module | seeded apart: an owner's end that keeps its cell pages: the tree's second fill takes them from the domain again and the core holds more than the keep in idle pages; or a spare page left unzeroed: a page handed back to the domain still holds a filled name's bytes |
| A dropped page counts until its word is taken (host, the serving core with a stand-in owner and a stand-in edge whose input task runs only when told) | at a share of eight pages, a stream of reads over forty files fills past the share while the input task is held: the bytes of every page the core holds, its node's or queued, never pass the share, and a fill that finds no free room is not taken and drops pages; once the input task takes the queue the next fill is taken; every page's bytes are let go exactly once | the drop function taking the page's 4 KiB out of the share at its drop: with the input task held, the pages the core holds pass the share |
| A refill lets its old values go first (host, the serving core with a stand-in owner) | a held directory whose names fill its owner's share takes a refill of as many other names at once; a file whose pages fill the share has its refill not taken, its old pages still counted, and its next fill after the port has taken their words taken, the charge the share at each step | the refill reckoned before its old values go: the directory's refill is refused; and a fill reckoned without what is leaving: the file's refill is taken and the charge passes the share |
| The node table follows the shares (host, the serving core with a stand-in owner at a share of four rows) | 100,000 rows made and closed one after another, with a core open held on two of them throughout: the node table's rows ever written stay at most the most in use at once, six | the table giving out its never-written rows first, as an open table does: its written rows climb past 1,000 |
| Whatever queues triggers the port (host, the serving core with a stand-in edge that counts the port's triggers and runs the input task only at a trigger) | an end record queued by each path, `reply/2`, `revoke/2`, `release/1`, the owner's end and a client's `connection_down`, a record a lane hands on, a record a program hands on and a `cancel` of each: each reaches the stand-in owner, or is freed, with no record sent after it, and a thousand steps that queue while the input task is held answer one trigger; a node row whose values a change report empties while a read on its row's open is with the owner keeps its close until that read is answered, and the close reaches the owner after it | the effects' trigger answered from the step's own record of having queued rather than from the queue: the `connection_down` step, which links its end records by its own loop, answers none and the grants' end records never reach the owner; the told mark cleared at each take rather than at an empty queue: the thousand steps answer a thousand triggers; or a node row closing at the report while the read is with the owner: the close reaches the stand-in before the read, which then names a clunked handle |
| A `cancel` never overtakes its record (host, the serving core and the session core with a stand-in edge whose input task runs only when told, and a stand-in owner whose lock table answers a waiting lock `EINTR` at its `cancel` and ignores a `cancel` for a tag it does not hold) | a lock on a wait entry cancelled while its record is still queued, and again after the port has taken it but before the stand-in sent it; a slot whose first `cancel` is still queued when the owner grants the lock, the program sends its next lock and cancels it: each waiting lock is answered `EINTR`, the stale `cancel` is freed with nothing sent, and no cell is linked twice; a queued write whose image ended before the take reaches the owner whole, copied from its data slot at the take, and its reply is finished with nothing written; an image that ends with 16 records in flight, 4 of them locks the owner holds waiting and 12 still queued, gets 16 `cancel`s, each behind its record, of which the owner acts on 4, and then its end, which the stand-in port driver takes last and only then unmaps the image's data area | the `cancel` sent at its step rather than queued: the second case's stand-in sees the `cancel` first and the lock waits for ever; one cancel cell a slot: the third case links a busy cell and the queue loses the record behind it; the image's end linked at the queue's head rather than its tail, or the stand-in driver unmapping the area at the exit record: the ended image's write reads an area that is gone and the host test faults under ASan; the end's `cancel`s only for records the core marks waiting: an image's records carry no such mark, so the 4 locks wait for ever |
| Node rows are named by index and generation (host, the serving core with a stand-in owner) | a fill's holder of a node row that `release/1` let go, and the row given out next to another node, calls the node table with its old pair: the call finds no row and changes nothing | the lookup comparing the index alone: the stale holder empties the new row's values |
| A record lane (host, two cores over shared memory in one process, and the two fuzz targets of its readers; and under ThreadSanitizer) | `file_records` records in flight on each pool, replies out of order, a cancel of a held read and of a waiting lock, a client that stops reading: every record is answered once, the cancelled ones `EINTR` by their keeper and the lock table, the server serves a second client meanwhile, and the two cores' copies race on no byte | seeded apart: the serving core admits a record at a position before it has replied to the one it took there, so the first record's reply is lost and its entry never comes back; the serving core looks at no word of a position it holds, so the cancelled read never ends; the reader copies a head with plain loads, which ThreadSanitizer reports |
| A position, exhaustively (host, model) | both sides of one position, the client's free, sent, cancelled and retired and the serving core's idle, taken and replied, from generation 2^63 - 3 to the last, every interleaving of their steps, a cancel before and after the take and a reply before the cancel among them, with a peer that writes any value to any word at any time, stale and future generations among them: no reply completes an entry it was not written for, no record is taken twice, a cancel reaches the owner at most once, a held record ends at its cancel, an entry at the last generation is retired and never sent on, and an honest pair always ends with the entry free or retired | seeded apart: the client's core takes a reply without comparing its generation, so a reply to an earlier generation completes the later record; the serving core acts on a cancel of a generation it does not hold, so a cancel reaches the owner for a record it never took; the next generation drawn past the last, so a wrapped word completes an old record |
| Fills and change reports, exhaustively (host, model, a stand-in owner over a tree of two directories, three files and a hard link from one directory to a file of the other) | every interleaving of a client's `stat`, lookup, open, read and close through the core with the owner's partial-page writes, creates, unlinks, renames, setattrs and truncations, each reply with its report and its fills, fills the step read before its change among them, the core's evictions at a share of a few pages and rows, its
releases of idle rows to a hold that finds a table of a few holds
full, and opens through the owner whose answers cross the close of their node's row: every answer the core gives equals the owner's for a state the owner had between the record's arrival and its answer, a name that complete names lack is missing at the owner, every qid the core answers is the node's current one through either link, the owner's set of the core's rows equals the core's rows, and every open's node is held at the owner, by its own handle or by its row's open, until the open closes | seeded apart: an open through the owner taken into its node's row, so after a crossing close the model's owner frees an unlinked file an open still reads; the report applied before the fills, so after a partial write's reply the page answers the old bytes; names that keep each child's qid version, so a walk after a write through the other link answers the old version; a directory whose attributes alone are resident taken as having complete names, so a name that exists answers `ENOENT`; a report that leaves out the directory a create writes, so after the create's reply the core answers the new name `ENOENT` |
| A record bell wakes the file thread (native suite, a serving domain whose schedulers are parked with nothing to run) | a client's `stat` through the record lane is answered, and the server's executors stay parked | the bell bound to the runtime's group: the delivery wakes an executor that finds nothing to run, and the `stat` is never answered |
| A record held between the receive and the step (host, the file thread's loop over a stand-in wait) | the loop receives an image's record and is held; the image exits and a new image takes the index; the loop resumes: the step runs nothing and neither image's table, slots or cells change | the label without its generation: the record runs in the new image's table |
| No owner hangs the session (programs suite, a stand-in server that stops answering and then stops reading its record lane) | with one program's read waiting at it, another program's calls on `/tmp` and on a second server, and the shell, stay responsive; `SIGTERM` ends the first program | the file thread waiting for room in the full lane: the second program's call on the second server stops |
| No stopped server holds the sender (programs suite, at rung 3 and again at rung 4, a stand-in server that stops reading its connection) | with one program's reads waiting at it and the connection's queue past its busy limit, the same program's calls on `/tmp`, another program's calls on a second server, and the shell, stay responsive; `SIGTERM` ends the first program; at most `file_records` of the domain's records are queued | the sender run without `async_dist`: the sender is suspended and the second program's call on the second server stops |
| One count of work entries for a domain (host, at rung 3 over stand-in connections, and again with two cores over a record lane; a stand-in owner that holds every read until told) | two handlers and an Erlang caller of one client domain each send 16 reads to the one owner, which then answers them one at a time, and one handler's program ends while its requests wait: the owner never holds more than `file_records` of the domain's records, the rest wait in the client domain, the ended program's requests are cancelled and their entries freed only at the owner's answers, and every other record is answered once, none `EAGAIN` | a count kept by each sender: the owner holds 16 and answers the next `EAGAIN`; or an entry freed at its `cancel`: the owner meets a record past its limit while the cancelled ones hold their rows and answers it `EAGAIN` |
| A waiting lock holds up nothing (programs suite on `/data`; and host, at rung 3 over stand-in connections and again with two cores over a record lane) | in one client domain a program holds a write lock on a file and 16 programs ask for it with `F_SETLKW`; then a further program `stat`s and reads a file of the same server, the holder asks with `F_SETLKW` for a lock on a second file that no one holds, and an eighteenth program asks for the held lock with `F_SETLKW`: the `stat` and the read answer within the test's deadline, the holder's second lock is granted, the eighteenth answers `ENOLCK`, and at the holder's unlock one waiter is granted; once every waiter has its lock and lets it go, a further `F_SETLKW` that must wait waits again | a lock that asks to wait taking a work entry: the `stat` has no answer at the deadline, and the test fails there rather than hanging; or a lock past the wait entries made to wait in the client for one: the holder's second lock has no answer at the deadline |
| A held read holds up nothing (host, at rung 3 over stand-in connections, and again with two cores over a record lane; a stand-in keeper that holds every read of its stream file until told) | one client domain sends 16 reads of the stream file, which are answered `held`, sent again on wait entries and held; then a `stat`, a write and a read of a stored file of the same server answer within the test's deadline; a seventeenth read of the stream waits in the client, holding no work entry, and is sent when the keeper answers one of the 16 | the owner handing a keeper a record on a work entry: the `stat` has no answer at the deadline; or a held record sent again on a work entry: the same; or the seventeenth refused: it answers `EAGAIN` |
| A medium's read or write is its owner's work (host, at rung 3 over stand-in connections, the media raw tree and a volume's tree over a stand-in window) | with the client domain's 16 wait entries at the media domain held by waiting locks, a raw read, a raw write and a read of a volume's file are each answered in one round trip, on a work entry | the raw tree answering `wait`: each answers `held` and then waits for a wait entry, so none is answered at the test's deadline; or the owner answering `held` for `work`: the same |
| A close settles held records (host, an owner and a stand-in keeper that holds every read until told and marks every write begun and answers it when told, for another domain and for the owner's own; again with the media raw tree over a stand-in window whose writes the test releases) | a read and a write held on one open, then the open's `close`, then a record on the open: the read answers `EINTR` at once, the record on the open `EIO`, and once the write is released it answers its count, then the tree's `clunk` runs and the close is answered; the window holds the write's bytes | the owner answering its held records `EIO` at the close: the write answers `EIO` while the window holds its bytes; or the handle clunked at the close: the keeper's write meets an ended open; or the close answered before its held records: their answers come after the close's reply |
| A record past the owner's limit (host, a stand-in client domain that breaks the count) | the owner holding `file_records` of the domain's records answers one more `EAGAIN` at once and makes no row for it; the other domain's records go on | the record dropped: the stand-in client never gets its answer |
| Callers of the owner's own domain (host, at rung 3, a stand-in tree that holds every read until told) | twenty processes of the owner's domain each send a read at once, without the envelope; a second process reads and then closes an open a first one made; and a third, holding an open, a waiting lock and a read a keeper holds on another process's open, ends: every read is answered once, none `EAGAIN`, each reply reaches the process that sent it as a bare `erx_file_reply` with its own reference, the second process's use and close of the first's open are answered, the third's open is closed, its lock's wait ended and its held read's keeper flushed and its answer dropped, and the opens the other processes made stay | own-domain records keyed into the domain's pools: the seventeenth read answers `EAGAIN`; or the local monitor dropped: the ended process's open stays at the owner; or a caller watched only while it has opens: the third's held read stays and the keeper's next answer reaches the domain's next reader; or a caller's end ending every open of its domain: the first process's open answers `EBADF` |
| An owner's end (programs suite; and host, two stand-in owners in one serving domain, the first holding 16 reads of one client domain unanswered until it ends) | every record in flight at it answers `EIO`, and so does every later call on its files; the client domain's read for the second owner, which waits for a work entry while the first holds all 16, is sent at the first owner's end and answered | the records left waiting: the program never returns; or the entries kept at the end: the second owner's read has no answer at the test's deadline |
| No row outlives its owner (host, the serving core laid out with two grant rows, one client lane and a stand-in owner started again 1,000 times; at each start it grants the client one grant, through which the client opens a file and never closes it) | each start's `grant/5` answers `ok`; after each end the old open's records answer `EIO`, its `close` `ok`, and none reaches an owner; every word of each ended owner comes back once, `free`; after the last end and the edge's taking of its words the core holds no row but the client's lane | the opens of an ended owner kept until their client closes them: the third start's `grant/5` answers `enfile` |
| An owner's end rings what it wrote (host, the serving core with three client lanes, the owner holding a record of two of them) | the step answers the labels of those two lanes, each once, and not the third's | the labels left out: the two lanes' `EIO` replies are written and no bell rings, and their clients wait to the test's deadline |
| Grants are their domain's, each with its own root and rights (host, three client domains at one owner, one holding two grants on the tree, rooted at its top read-write and at a subdirectory read-only) | a record through the narrower grant reaches nothing above its root and writes nothing; taking that grant back ends its opens and leaves the other grant's; the grant made again has a new number and the old number answers `EACCES`; the same numbers sent by another domain answer `EACCES` | the row looked up by domain and tree: the narrower grant's record reads above its root and writes; or a number reused: the old namespace entry reaches the new grant |
| Two owners in one runtime (host, the serving core with two stand-in owners that each grant one client domain, then the first restarting) | the two grants' numbers differ; a record with each number reaches its own owner's root and rights; after the restart the first owner's old numbers answer `EACCES`, its new grants have new numbers, and the second owner's grants are unchanged | the number drawn from a counter of each owner: both owners issue 1, and a record for the second owner's grant reaches the first owner's root |
| An owner word comes back once, with its kind (host, the serving core with a stand-in edge that counts the words it gives and gets back, and a stand-in owner that clunks only what it is shown) | over every row of the table of "Every row ends once": grants made and taken back with owner opens on them, a client's lane ending with grants and opens, records in flight when a grant or a client's lane ends, an open answered after its grant's end, a successful `remove`, a `remove` with the owner when its grant is taken back, a `rename_open` answered while its open lives and one answered after its open's end record left, a fill not taken, a `release/1`, node rows ended by a report of the whole tree, filled pages dropped by the share's eviction, by a change report, by a closing, by `release/1` and by the owner's end, pages offered and not taken, and the owner's end with end records queued and taken, every word given comes back exactly once, none while its row or page lives, every page word as `free`, each `clunk` word is clunked once and no `free` word is, and the core then holds no row; and over every state and event of the row state machine, whose state alone says whether a row holds its word and is queued, the word arrives only when an open is made, leaves only off the queue or with its client's close, every state a row reaches can go, and after its owner's end a row goes by its word's taking and its table's emptying alone, so a word kept after its end record left and a second end record for a row already ending cannot be written | an owner open already ending at its client's lane's end sent a second `close` when its grant is taken back: its word comes back twice; or an open answered after its grant's end freed with no end record: a word never comes back; or a `rename_open`'s replaced word handed back as `clunk`: the open's handle is clunked while it lives and the next `read` through it fails; or the owner's end queuing nothing: its rows' words never come back; or the lane's end leaving the domain's grants live: their words never come back; or a change report emptying a row's pages without the one drop function: their words never come back and the block cache's bytes stay; or the end records of a lane's grants queued at `connection_down` by a path other than the one queue function, so the port is not triggered: on a quiet server the grants' words never come back |
| A grant's state outlives its users (host, the serving core with a stand-in owner whose tree holds a read on a keeper and counts the walks from each grant's root) | a grant taken back while a keeper holds a read on one of its owner opens and a `getattr` through the grant waits in the owner's queue: the `getattr` runs from the root, the held read is answered, and the grant's end record reaches the owner only after that open's `close` is answered; the same when the client's lane ends | `revoke/2` sending the grant's end record at once: the end record runs before the open's `close` is answered, so the stand-in sees its root let go while that open lives; or the end records taken off a queue of their own beside the records to hand on, by a second taker that runs first: the `getattr` walks from a root the owner has let go |
| A record names one grant (host, the serving core with one client domain holding two grants on one tree, and a stand-in owner) | a `rename`, a `link` and a `rename_open` whose second place is the other grant's root or an open made through it answer `EXDEV` and reach no owner; with both places in one grant they reach the owner with one grant's word | the later places looked up in the domain's table rather than the first place's grant: the cross-grant `rename` reaches the owner, with the first grant's rights over the second grant's subtree |
| An open's walked entry moves with `rename_open` (host, the serving core with a stand-in owner) | a `rename_open`, then a `remove` sent after its reply, removes the file by its new name; a `remove` sent before the reply answers `ENOENT` and removes nothing, and no other file named as the old name is touched | the answer's new word dropped: the `remove` after the reply carries the old entry and answers `ENOENT` |
| An open's number names no later open (host, the serving core with one grant's open table, each row's generation started at 2^32 - 3) | opens and closes through the table reach each row's last generation, 2^32 - 1, the rows taken in turn; when such an open is closed its row is retired, the next open takes another index, and every closed number, the last among them, answers `EIO` and reaches no owner; a grant revoked and made again on the same grant row for the same lane: every number of the first grant answers `EIO` and reaches no owner; a grant row whose generation started at 2^32 - 3, granted and revoked until its grant of generation 2^32 - 1 ends: the row is retired and the next `grant/5` takes another | the retirement dropped: the row's generation wraps to 0 and a number closed 2^32 opens before names the new open; or the generations started again when the grant row is made again: a number of the revoked grant names an open of the new one; or the grant row's retirement dropped: the row is given again with generation 0 and its end record's tag is one given before |
| A grant's opens are its own table (host, the serving core with one client domain holding two grants, and a stand-in owner) | 4,096 opens through one grant are made and the next answers `EMFILE` at the core, while the other grant still makes 4,096; after a `close` the full grant opens once more | one table for the lane shared by its grants: the second grant's open answers `EMFILE` before its 4,096 |
| A grant needs a live lane (host, the serving core with a stand-in owner, and the serving core's fuzz target, whose sequences make grants before a lane comes up and after it ends) | `grant/5` for a domain whose lane is not up, and for one whose lane has ended, answers `enotconn` and makes no row; after a lane comes up for the domain the grant is made, and the lane's end brings its end record; every word comes back | the lane check removed: the grant made after the lane's end never sends its end record, and its word never comes back |
| A later place passes its own check first (host, the serving core with one client domain holding two grants, and a stand-in owner) | a `rename` whose `to` is a closed open of the record's grant answers `EIO`, one whose `to` is a revoked grant's number `EACCES`, and one whose `to` is a live open of the other grant `EXDEV`; none reaches the owner | a later place looked up only among the first grant's rows: the closed open answers `EXDEV` |
| One label space (host, a core with images and lanes) | the first image and the first lane, each the first entry of its kind in the caller table, have different labels, a lane's step refuses an image's label and an image's step a lane's, and a reply's ring names the caller its record came from | images and lanes in two tables: the first image and the first lane share a label, and a lane's reply rings the image |
| An open keeps the qid of what it opened (host, the serving core with a stand-in owner) | an `open` of a file by two names through a directory, then a `readdir` through it, answers `ENOTDIR` at the core; an `open` with no names of a directory, then a `readdir`, reaches the owner; a `mkdir` with `hold` keeps the made directory's qid; an `ok` answer to an `open` with no qid is dropped and counted | the first qid of the reply's list kept: the `readdir` through the file's open reaches the owner |
| A writable handle only on a window tree (host, `erx_facets` over a registry holding an `rw` grant of the `windows` interface, an `ro` one, and an `rw` grant of `files`) | `file_grant(Name, rw)` answers `{Owner, No, rw}` for the `rw` windows grant, and `eacces` for the `ro` windows grant and for the `rw` files grant; `ro` and `rx` answer as before | `rw` given for any `rw` grant: the files grant's handle writes outside every namespace entry |
| A stopped reader stops no owner (host, two client domains at one owner over stand-in connections, the first of which refuses every send) | the second client's 100 `stat`s are answered while the first holds 16 answered records; once the first connection takes sends, its 16 replies arrive once each, in order, and the owner holds no row | the owner's plain send: the owner suspends and the second client's `stat` never returns |
| An owner serves a record in one message (host, F2FS's volume as the owner) | a `stat` of a three-name path sends the volume one message and makes no open; a walk that stops at a link runs nothing | the operation run after a walk that stopped: the wrong file's attributes |
| The data share (host, F2FS's volume over a stand-in device) | a block read twice reaches the device once; a write over it is read back from the cache as written; a stream of data past the data share evicts no metadata | data admitted to the metadata share: a walk after the stream reads its directory again |
| A signal ends a lock's wait (programs suite; and host, over a stand-in lock table) | a program waits with `F_SETLKW` on a lock another holds, with a handler for `SIGALRM` installed by `sigaction` without `SA_RESTART` and an `alarm` set: the call answers `EINTR`, the handler runs, and the domain's wait entry is free afterwards, so 16 further programs' `F_SETLKW` each wait on a wait entry and none answers `ENOLCK`; the same with the signal sent by `pthread_kill` from another thread of the program; with the handler installed with `SA_RESTART`, the handler runs and the call goes on waiting and answers the grant at the holder's unlock | no `cancel` sent at the signal: the call has no answer at the test's deadline; the cancel sent only by the event executor: the `pthread_kill` case has no answer at the deadline; or the wait entry kept after the `EINTR`: the sixteenth further lock answers `ENOLCK` |
| A grant meets a cancel (host, the core and a stand-in lock table, exhaustive over the orders of the cancel's step at the core, the cancel's arrival at the owner, the grant and the grant's reply at the core) | in every order the call answers once: `EINTR` where the cancel reached the waiting lock first, the grant otherwise; a grant that arrives while the cancel is on its way to the core or to the owner is returned as a grant and leaves the slot `kept`; the wait entry is freed once, and the core drops no reply | the call answering `EINTR` once it has sent a cancel: in the orders where the grant comes first, the call answers `EINTR` while the lock table holds the lock for it; or the lock table answering a cancel whose tag has no waiting row: a second reply for the tag reaches the core, which drops and counts it |
| Locks end at a close (programs suite; and host, exhaustive over a `lock`, its grant and a `close` by another thread) | closing any descriptor of a locked file releases the program's locks, a `dup`'s close included, in every order | the mark set when the lock is granted: one order leaves the lock held |
| Locks across `exec` (programs suite) | a program locks, execs with the descriptor kept, and a close in the new image releases the lock | the mark left with the old image's entry |
| An `exec` cancels a waiting lock (programs suite) | one thread of a program waits with `F_SETLKW` on a lock another program holds, and a second thread `exec`s: the `exec` completes while the lock is still held, and the domain's wait entry is free afterwards; with an `exec` of a file that is not executable, the `exec` is refused and the first thread goes on waiting and answers the grant at the holder's unlock | no wake at the quiesce's start: the `exec` has no answer at the test's deadline; or the refused `exec` leaving the worker without its lock sent again: the first thread answers `EINTR` |
| The image is the gate's (native suite) | a program cannot read another image's open, whatever number it sends | the image taken from a field of the record |
| Raw calls at the gate (native suite on Fiasco) | a call with a typed item, with a wrong count of words, and a send gain nothing: the session's handle table is unchanged, the next caller is answered | a kernel without the sigma0 check of [design-fiasco.md](design-fiasco.md#the-releases-fiasco-build) and the window left open at the file thread's wait: the item is mapped |
| A narrowed program (programs suite) | a path that climbs above its entry, or lies outside its table, is not found | the resolver climbing at an entry's root |
| One resolver (host, differential, and its fuzz target) | the C resolver returns the Erlang resolver's actions over the path corpus | a link count that never ends: the fuzz target reports the loop |
| Erlang behaves like stock OTP (the oracle suites) | OTP's `file_SUITE` and `prim_file_SUITE` give on the core what they give on stock OTP | a `read_file_info` whose reply leaves out `mtime`: the comparison with stock OTP differs |
| The bridge's fids (host, property over a stand-in owner, against a model of 9P2000.L's fid and tag rules) | random sequences of `walk`, clones, `lopen`, `lcreate`, I/O, `rename`, `remove`, `clunk`, `flush`, `version` and the edge's end, with renames and unlinks of walked files between them, give the model's replies; a walk, a rename of the walked file, then a `getattr` on the fid answers the file's attributes; a `rename` of a fid then a `remove` of it removes the file under its new name; nothing is held after `version` or the edge's end | a walked fid kept as its path and walked again at its next use: after the rename the `getattr` answers `ENOENT`; or a `remove` or a `rename_open` by the walked name without its check: after a rename and a new file under the old name, the new file is removed or moved; or a `rename_open` that leaves its open's name as it was: the `remove` after it answers `ENOENT` |
| Qids in replies (host, an owner over a stand-in tree whose qids differ in type, version and path, and the bridge over it against the model) | an `open` with three names answers the three nodes' qids in order and one with no names its start node's; a walk stopped at a missing third name answers two qids, and one stopped at a link second of three answers the first name's qid and the link's; `mkdir` and `symlink` answer the made node's qid; `getattr` answers the node's qid, the inode number its path, and `data_version` with its bit; the bridge's `Rattach`, `Rwalk`, `Rlopen`, `Rlcreate`, `Rmkdir`, `Rsymlink` and `Rgetattr` carry the tree's qids, each from one record | the walk's list built from the start node's qid at every step: `Rwalk`'s qids differ from the tree's; or `attr` dropping the qid as the inode number: `Rgetattr`'s qid has no type or version |
| A walk to a link (host, the bridge over an owner over `erx_ramfs`) | a `walk` whose last name is a symbolic link makes a fid; `readlink` on it answers the link's target, `getattr` a qid whose type marks a link, and `remove` of it removes the link and not its target; `lopen` on it answers `EMLINK`; a walk through the link to a name beyond it answers the qids up to the link's and makes no fid | an open with no access that stops at a final link as an open with an access mode does: the `walk` makes no fid and the `readlink` has none to read |
| A full edge gives fids back (host, the bridge over a stand-in owner that holds every read until told) | with 64 reads in flight, a `remove` and a `clunk` of two other fids and a `flush` of one read are each answered, and a 65th `read` answers `EMFILE` | the `remove` not admitted beyond the 64: it answers `EMFILE` and its fid stays held |
| A flush (host, a stand-in owner that answers late, and a stand-in keeper of a stream file) | a flushed `read` of a stored file gets its `Rflush` after the read's own reply, never before; a flushed read the keeper holds is answered `EINTR` at once, and then `Rflush`, and the wait entry it held is free after that reply and not before; a flush of a held read whose record the keeper had taken first answers the record, then `Rflush`; a flushed waiting lock gets its `Rflush` after the lock's `EINTR`; a flush that reaches a read while its owner answers it `held` gets `EINTR` from the sender and the read is not sent again; a later request with the same tag gets its own reply | `Rflush` sent at the `flush`: the old read's reply reaches the reused tag; or a cancel that acts only on a waiting lock: the held read's `Rflush` has no answer at the test's deadline; or the entry freed at the cancel: the owner meets a record past its limit and answers it `EAGAIN`; or the sender's cancel mark dropped: the read sent again is held and its `Rflush` has no answer at the deadline |
| Shared mappings (programs suite) | `mmap` with `MAP_SHARED` of a `/tmp` file opened `O_RDWR` answers `ENODEV` with `PROT_READ` alone and with `PROT_WRITE`; a shared mapping of a file of the release slice reads its bytes, and `mprotect` to `PROT_WRITE` on it answers `EACCES`; a private mapping of a `/tmp` file is a copy as today, writable, and the file is unchanged after a store through it | the refusal keyed on `PROT_WRITE` rather than on the entry's provider: the read-only `/tmp` mapping is made; the shared mapping's capability made with `WRITE`: `mprotect` succeeds |
| musl reads its files from any tree (programs suite) | with `TZ` naming a zone of non-zero offset whose file lies under `/data`, and again under `/tmp`, `localtime` gives that zone's offset and name; a message catalog under `/tmp` gives its string through `catopen` and `catgets`, and a translation under `/tmp` through `dcgettext` | `__map_file` with `MAP_SHARED`: `localtime` answers UTC and the translation its untranslated text |

The measurements are `tools/erx bench posix` under HVF at one CPU and
on the board, the rows of [What each call costs](#what-each-call-costs)
on `/tmp` and on `/data`, before and after each package, with what a
recorded number must state.

## Alternatives considered

* **The path the code has, made faster piece by piece**: a cache of
  answers in the session, fewer messages in each exchange, a core
  beside the handler for the files a session holds, lanes beside the
  term protocol for the rest. Each piece is faster and the system
  holds both paths, the fast one for some files and the old one for
  the rest. This design has one path.
* **A cache of answers in the program or the session.** It makes a
  repeated question free and leaves the first asking, every write and
  every copy at today's cost. It also needs a way to learn of every
  change by every other holder, and an answer to who may see a cached
  answer after a narrowing.
* **The whole path in Erlang**, one process in each domain. It is the
  lean Erlang path, measured as a prototype: 9.3 to 12.5 us under HVF
  for the small `/tmp` calls, over the board's goal by any ratio the
  records show ([The ladder](#the-ladder)). Its part at a server is
  this design's.
* **9P2000.L kept as the protocol inside the machine.** A 9P client or
  server from outside meets the machine at a bridge either way, since
  the term form is not 9P's bytes. Inside, the protocol's handles cost
  a walk and a clunk around every path call, its owners a monitor
  between domains for each process that holds a fid, and its terms a
  grammar checked on both sides.
* **A process for each grant**, as the code has. It gives each client a
  heap and a fault of its own, and absorbs a stopped reader's wait, at
  one hop for every request and a second copy of the opens' state
  beside the tree's. The owner's rows bound what a client can hold by
  count, a record that fails a check reaches no callback, and the
  owner's refused sends keep a stopped reader's replies in its own
  rows. What a shared owner gives up is a fault of one client's own:
  a fault of the owner answers `EIO` to all of them.
* **A grant named by its tree's name.** A domain holds several grants
  on one tree with different roots and rights, and the name cannot
  tell them apart, so the owner would have to pick one row. The
  grant's number costs one integer in a namespace entry.
* **A carrier process between domains**, one Erlang process in each
  runtime that sends records to other domains as messages and takes
  their replies. It reaches other domains without record lanes, but it
  must never suspend and must outlive every caller, and it is an
  Erlang process on every call between domains; a record lane gives
  both properties by construction and has none.
* **An answer at the server from the Erlang owner alone**, with no
  serving core. It is rung 3's path, about 30 us under HVF for the
  round trip with every block in memory, and every call between
  domains pays it.
* **The program calling the file's owner itself for the calls on an
  open**, as a QNX client sends its I/O to the resource manager. It
  would take the session's crossing off a call on another domain's
  file, about 8 us on the board by estimate. It needs a gate and an
  area for each program at each server, which only the system domain
  can make; the description and its offset at the server, with a
  message to the server in every spawn that hands an open on; a round
  trip to the server before the session takes a file away; and F9 and
  the rule that no gate joins two domains given up as written.
* **A file thread that keeps its caller until a record completes**,
  Fiasco's explicit reply capabilities. A waiting record would need no
  cell, at a saving of about 2.6 us on the board by estimate. The
  kernel interface gives a thread one caller
  ([design-kernel.md](design-kernel.md#ipc-gates)), and the cell does
  the same work with what exists.
* **A ring from the program to the session**, as Genode's packet
  stream and io_uring have. A POSIX call is one request whose caller
  waits, so a ring costs a wake each way: it is the channel, whose
  round trip is the 3.8 us measured.
* **Buffered writes.** A write answered before its blocks reach the
  device takes the device's write off every write call. It changes
  what F2FS promises about a cut and the order a rename over a name
  relies on ([design-f2fs.md](design-f2fs.md#what-is-durable-when)),
  so it is F2FS's question, asked when package 0 has split a write's
  cost.
* **F2FS's lookup, allocation and transactions in C.** It would put
  the code that decides what the medium holds, and that recovers it
  after a cut, in the language where an error is a memory error. F2FS's
  step is profiled and fixed in Erlang first.
* **The program reading a tree's pages itself**, as a dataspace or a
  direct-access mapping allows. It would make a read cost no call. It
  is the fix the [watch list](track/performance) names for the
  copies, with a mapping of a file's own pages.
* **A count of holds for each caller at the tree**, so that one owner
  calling for every grant takes a node once per walk and per open and
  lets it go once per `forget` and `clunk`. It is right only while
  every path of the owner pairs each hold with exactly one release; one
  release too many on one grant's path, a cleanup that forgets a node
  it did not walk or clunks a handle twice, takes the hold another
  grant's open relies on, and the tree cannot tell whose it was. It
  also keeps the owner's count, for each grant, of the nodes its opens
  name, to decide what to forget. A hold that is its open's handle
  makes that release impossible to write and needs neither count
  ([Trees](#trees)).
* **One hold of each node at a server's core, standing for every open
  of it**, the owner's answer to an open folded into the node row's
  hold and only the node's last close sent on. It loses what a tree
  does at each open and each close: a raw file's count of writing
  opens, whose barrier a remaining reader would then hold back, and an
  open's access, since a hold with no access serves no read. An open
  the owner answered while the row's close waited in its queue would
  rest on a hold already let go. Telling the opens that have no effect
  at the owner from the others, and keeping a handle for each of the
  others, removes all three ([The serving core](#the-serving-core),
  "Two kinds of open"). Sending every open and close to the owner
  removes them too, at a step of the owner for each, which an open for
  reading of a resident F2FS file does not need.
* **A second resolver in C for programs only.** Two implementations of
  one decision.
* **A session's mapper for read-only shared mappings of a file that can
  change.** A process of the session would hold the file's bytes in a
  memory object and own the file for the session's programs while it is
  mapped, so a mapping would see the writes made through the session's
  descriptors. It costs a process kind, a table of open files and a
  change of owner for every record on a mapped file, for programs the
  tree does not have ([Mapped files](#mapped-files)).
* **A `getattr` record for each qid the bridge needs.** Up to 17
  records for one walk, on a pool of 16, for values the owner had and
  dropped, and with a change to the tree possible between the walk and
  each `getattr` ([The file record](#the-file-record)).
* **A stream mark on a file's open**, which the tree would answer at
  `open` and by which the sender would put every read and write of the
  open on a wait entry. It saves the round trip a held record costs,
  but adds an answer to the tree's `open` that must agree with what its
  `read` does, and a tree whose read waits on an open it did not mark
  would hold a work entry again ([Admission](#admission)). Marking a
  medium's files so would also put every disk read and write on a wait
  entry, among the locks that wait, though none of them waits for an
  event.
* **A held record withdrawn before it is answered `EIO` at its open's
  end.** A keeper cannot take back a write it has sent to a medium, so
  a begun write would still need its answer waited for: the close's
  wait stays, and a second rule is added beside it.
* **A held read's work entry kept, and the limit stated.** A domain's
  draw writes to a display would wait for a key once eight windows'
  reads are held there.
* **Every file call through the gate while `/tmp` alone is the core's,
  the sender carrying the core's records to owners until package 5.** It would
  make every open the core's at once, but it needs what package 5
  then throws away: the core's port handing records to
  `erx_file_sender` as messages and the sender answering by
  `erx_file:reply/2`, a destination of the sender that is neither a
  process nor monitored, and a way for C to name an owner of another
  domain, whose pid is no immediate term a C word can hold, so either
  a term environment kept for each owner row or a numbering of owners
  that the sender keeps beside its pools. The sender would decode each
  record into its terms and encode each reply back with the generated
  codec, which costs about 3.8 us a pair on the host, and the
  handler's equivalent check and encoding measured 9.0 us
  (`fstat_gate_legs`). Local owners would need the binary record and
  `erx_file:reply/2` before package 5 gives them both, and the
  handler's own names, `/dev/tty` and a program's first `/dev/draw`,
  a route back to it from the core ([decision 22](#decisions-taken)).
* **Every record off `/tmp` handed to the program's handler through
  the core's port**, as package 4's first step hands the handler
  every record. It keeps one way for every call, but a call carried so
  costs about 10 us more than the same call on the channel, 26.6 us
  against 16.1 us for an `fstat` under HVF (`fstat_gate_legs`,
  `file_core_port_hand_on_leg`), the numbers of the core's open table
  and of the handler's would share the gate, and a description shared
  with a child would be reached through the parent's handler.
* **`elsewhere` carrying the core's resolution to the handler**, the
  path rebuilt absolute past the links the core read, so that the
  handler resumes where the core stopped. A path loses what the
  resolution had gathered: the links already counted against the 32,
  a `TRAILINGSLASH` that a link's text set, the operation's flags and,
  for a `rename` or a `link`, the other path; carrying all of it would
  make a second form of resolution state that two resolvers must read
  alike, and a two-path call with one path on each side would still
  have no one place to decide `EXDEV`. What crosses instead is the
  resolution's result, a name of a closed set, which needs none of that
  state, since only an open ends at a handler's name.
* **The handler resolving the call again**, from its path, with the
  control `place`. The two resolutions share a table but not the files
  the path passes: a link changed, or a working directory moved by
  another thread, between them gives the second another place, and the
  call would answer for a namespace the program never saw. Carrying the
  name needs no second resolution and no control.
* **Path calls left on the channel**, the core
  making only `/tmp`'s opens and the gate carrying only calls on them.
  It needs no `elsewhere` and splits no call, and keeps the gate's
  measured gain on calls on an open, but every path call on `/tmp`,
  a `stat` or an `open` among them, would keep the channel's cost,
  which is the cost the gate exists to remove.
* **The release slice behind the handler**, its places of the kind
  `handler` and the handler's path call's and description's processes
  kept for them. Every call on `/bin` and on the image's files, which
  `find`, `grep` and every program start read, would pay the gate's
  step and then a handler's round trip, 10 to 29 us under HVF and
  about 250 us on the board, and the handler would keep a second
  table, joined with the session's names, that the core's answers
  could never be checked against: `ENOENT` from the core would be a
  wrong answer wherever the two differed.
* **The release slice as a tree of the session's export**, an Erlang
  owner of the session's runtime reached through the core's port. It
  keeps the release's reader in one Erlang place, but every call on it
  adds a hop to an Erlang process and its reply, where the slice is
  already mapped in the runtime and read by a C pure core the NIF
  uses.
* **The join of `/dev`, `/etc` and `/bin` made in the step at each
  resolution**, from the narrowed table and the facet map, with
  `joined/3` kept as its test oracle. The join's shape follows from the
  narrowed table alone and only the export's grant is live, so a join
  in the step is a second implementation of a rule Erlang already
  makes once; reading the export's grant from the facet map gives the
  live part with no join in C.
* **A row named by a number the session's Erlang assigns.** A number is
  a position or an allocation, and a table outlives many replacements
  of the map, so each number would need a rule that keeps it on its
  provider: given when a table first names the provider, kept while
  any held table names it, never reused, with the map made before any
  table naming a new number and holding rows for providers the
  registry does not hold. The provider as the key needs none of these,
  for a binary search over a map bounded by the registry.
* **`prim_file`'s release provider moved onto the core's tree.** It
  would leave one reader of the release in each runtime, but the
  runtime's Erlang reads the slice from its boot's first read on, and
  the NIF's steps already share every decision with the core through
  `release_fs.h`; the two differ only in the effects each caller makes,
  and no program's call depends on which reads the session's Erlang
  takes.

## Decisions taken

1. **Every runtime has one C17 file core**: the session's answers its
   programs' and its Erlang's calls, and a serving domain's answers
   other domains' records from what the tree's owner fills into it.
   Records between domains travel core to core over record lanes. The
   measured Erlang path, 12.5 us for a `/tmp` `stat` under HVF, about
   125 us on the board by inference against 1.7 us on Linux, is the
   reason ([The ladder](#the-ladder)). Its cost: about 4,000 lines of C
   in every runtime and 1,500 more for a server, by estimate; the
   decoding of other domains' records, the checks of grants and opens,
   and resident answers move out of Erlang at a server; and it adds the
   fuzz targets of [Security](#security) for the record lanes and the
   serving core's step, and the chokepoints that only a core's lane
   reader reads a record lane, only its file thread writes one, and
   only the owner's fills and change reports write what a core holds
   for the owner's tree. Erlang keeps policy, recovery, and every step
   that decides what a medium holds.
2. **`/tmp`'s tree is in the file core**, with `erx_ramfs_core` kept
   as the test oracle ([design-tmp.md](design-tmp.md#where-tmp-runs)).
3. **Path resolution has one C17 implementation that Erlang calls**,
   with the namespace table held by the core
   ([design-files.md](design-files.md#resolving-a-path)).
4. **The Fiasco backend carries a message through a gate for a file
   thread**: `erx_ipc_call` and `erx_ipc_reply_wait`, for words only
   ([design-fiasco.md](design-fiasco.md#message-gates)).
5. **F2FS keeps the data it read**, in its block cache within a data
   share ([design-storage.md](design-storage.md#the-metadata-cache)).
   It reverses "metadata only" on the measured device read at every
   read call.
6. **The budget is a provisional goal**: 10 us on the board for a
   resident call on a file the session holds and 30 us for one another
   domain holds, as [The budget](#the-budget) defines them. It is no
   gate on a release. Durable writes, tails and contended calls are
   measured and reported apart.
7. **Release 0.2 waits for packages 1 and 2**, the request by names and
   F2FS's data cache, **package 3**, one Erlang owner for each tree,
   without record locks, if it is complete, **package 4**, the
   session's file core in C with its file gate, **and package 5**, the
   serving cores and their record lanes, for every tree: F2FS on
   `/data` and on drives, FAT, EROFS and the media trees, because a
   file call's speed is 0.2's first priority. 0.2 publishes the
   serving core's wider fault scope as a downside, with the
   mitigations its Security section requires: lanes read once and
   bounds-checked, a fuzz target for each lane's reader, and an
   exhaustive model test of fills and change reports
   ([The serving core's trade-off](#security)). Record locks, package
   3b, follow 0.2.
8. **Inside the machine 9P2000.L, a process for each grant and a fid's
   owner are replaced** by the record, the owner's rows and opens;
   9P2000.L stays at the edges. Each grant keeps its own authority by
   its number, a node lives while an open holds it, an edge keeps
   9P2000.L's fid semantics through the bridge's opens with no access,
   and a fault of a tree's one owner answers `EIO` to every client of
   the tree, where a grant's process ended one client's.
9. **A file is mapped shared only when it cannot change.** `MAP_SHARED`
   of a file of `/tmp` or of an owner's tree answers `ENODEV`, whatever
   protection it asks for; a file of a local provider maps shared as its
   sealed object, read-only, and no shared mapping of a file can be made
   writable by `mprotect`. The mapper, the session's table of open files
   and the routing of a mapped file's records go, and musl's
   `__map_file` maps privately, so a time zone, a locale or a catalog
   is read from any tree rather than taken for absent
   ([Mapped files](#mapped-files)).
10. **No held callers, no gate between two domains, no program at a
   server, no buffered writes in this design and no F2FS on-disk logic
   in C**, each for the reason
   [Alternatives considered](#alternatives-considered) gives.
11. **A record that waits for another party never holds a work
   entry.** A lock that asks to wait takes a wait entry; a read or a
   write its tree holds until an event, `{wait, Keeper, Request}`, is
   answered `held` on a work entry and sent again on a wait entry; a
   read or a write a keeper does as its own work on a medium,
   `{work, Keeper, Request}`, stays on its work entry; a `cancel`
   reaches every record a keeper holds, and its keeper answers it at
   once if nothing of it has begun ([Admission](#admission)). Its
   cost: one more round trip for each record held until an event, and
   a record lane's payload area of 2 MiB in place of 1, a slot for
   each wait entry.
12. **A reply that reaches or makes a node carries the tree's qid**,
   so the bridge maps each 9P2000.L message to one record
   ([The file record](#the-file-record)); an open with no access whose
   last name is a link opens the link, as FreeBSD's `O_PATH` with
   `O_NOFOLLOW` does; and `erx_facets:file_grant/2` gives `rw` only for
   an `rw` grant of the `windows` interface ([Trees](#trees)).
13. **An open outlives the records a keeper holds on it.** Every end
   of an open flushes the keepers of its held records, and ends the
   open, and answers a `close`, only once each is answered by its
   keeper, so a held write is answered with what it did and `EIO`
   means only a failure ([Trees](#trees)).
14. **Record locks are package 3b**, built once Fiasco has signal
   handlers and `exec`: the lock table `erx_fs_locks`, `fcntl`'s
   `F_GETLK`, `F_SETLK` and `F_SETLKW` and `lockf` in `liberx`, and
   the cancel of a waiting lock at a caught signal and at an `exec`.
   Package 3 ships without locks, and a lock call is refused
   ([Crossings](#crossings), [Record locks](#record-locks),
   [plan.md](plan.md#order-of-work-file-requests)).
15. **The sender does not restart on its own.** `erx_file_sender` is a
   permanent child of `kernel_sup`, so its end ends the runtime: a
   restarted sender would start with empty pools while owners hold
   rows for the records the old one sent ([Crossings](#crossings)).
16. **The refusal counts have no inspection row** until a reader of
   them exists; they stay in each module's `info/1`
   ([Refusals and error results](#refusals-and-error-results)).
17. **On Fiasco a doorbell another task holds may be bound to a thread
   at the base of the driver or root band, and that thread cannot raise
   its urgency**, so a record lane's bell binds to its reader's file
   thread and no ring reaches the urgent level
   ([design-fiasco.md](design-fiasco.md#urgency), "What reaches the
   urgent level", and FD31).
18. **Eight windows' input for each session at each display is the
   bound**, until a consumer needs more ([Admission](#admission)).
19. **The bridge admits a `remove` beyond its 64 requests in flight**,
   as it admits a `clunk` and a `flush`, within 128 tags, because a
   9P2000.L `remove` also clunks its fid ([The bridge](#the-bridge)).
20. **An extended attribute's value is at most what its record's slot
   leaves**, beside the path or the place's names and the attribute's
   name, at least 61,169 bytes whoever sends it, and a longer value
   answers `E2BIG`. A `setxattr` carries its path or place, its name
   and its value in one slot of 64 KiB
   ([The record's binary form](#the-records-binary-form)); the other
   fields take at most 4,351 bytes from a program, a path of
   `prog_path_max` and a name of 255, and 4,367 from the bridge, 16
   names of 255 with their lengths and the name. Every writer of a
   `setxattr` record refuses a longer value with `E2BIG` before it
   writes a byte of it: `liberx`, `prim_file`'s NIF, and the bridge at
   an `xattrcreate` whose size passes it; the decoder refuses a tail
   past the slot `EINVAL`, as it does for every record. What it gains: the
   record has one slot like every other, a call that sets an
   attribute takes one of the program's 16 slots, and no record has a
   rule of its own. What it breaks: a value that 9P2000.L's `p9_xattr_max` admits at
   the edge, up to 65,536 bytes, is refused when it and the record's
   other fields pass 64 KiB, which a value of 61,170 bytes or more can,
   for a program and for a 9P2000.L client through the bridge. The
   second data slot it was weighed against kept 65,536 at the cost of two slots for every
   such call and a rule no other record has.
21. **A program's table in the core is its whole namespace, and the
   release slice and `/bin` are trees of the core.** The handler makes
   the whole table once with `joined/3` and keeps none to resolve by;
   the core answers every call but an open of the handler's two
   names, `ENOENT` and the empty root included
   ([The handler's places](#the-handlers-places),
   [Fixed trees](#fixed-trees)). The reason is
   `posix.pipeline`, 30 times Linux on the board, whose `grep` and
   `find` read the release slice through the handler. What it gains:
   one table and one resolver for every call, no handler round trip
   outside `/dev/tty` and `/dev/draw`, and the handler's path call's
   and description's processes gone. What it costs: the release tree
   and the commands' merge in the core, the rights function in C, and
   the controls `place`, `open` and `table` reaching a program's table
   for a start, the filler and `ns`. EROFS images stay with the export's Erlang reader.

22. **The handler's two names reach it as entries the step sees only
   for an open.** An entry of the kind `handler` at `/dev/tty`, and at
   `/dev/draw` only where an open of it gives a window, ends an open
   whose path ends there with `elsewhere` and the name; the handler
   resolves nothing. `liberx` sends the `tty` open by name, a handler
   open, and for `draw` the request `window`, after whose `ok` it opens
   `/dev/draw` through the gate, on the window's tree
   ([The handler's places](#the-handlers-places)). It adds no
   authority, since the handler makes those opens under F3 of
   [design-files.md](design-files.md#invariants), and it keeps the
   trigger of [design-programs.md](design-programs.md#the-handler) a
   fact of the table that `joined/3` decides once. What it gains: one
   resolution and one kind of descriptor for each call, every `draw`
   descriptor a core open of the window's tree, the first included, and
   a channel with no path request but those two. What it costs: the
   window's open takes one gate call more, once in a program's life.
   Weighed against it: the handler answering the first open of
   `/dev/draw` with a relayed open of its own, which gives one file two
   kinds of descriptor, and the export passing those opens to the
   handler, which needs the export to know each record's image and adds
   a second route from an owner to a handler.
23. **Every file of `/bin` has mode 0555, and its directory 0555**, so
   the one rights function gives `access("/bin/grep", X_OK)` and
   `posix_spawnp`'s search the answer
   [design-programs.md](design-programs.md#what-a-program-can-start)
   states ([Fixed trees](#fixed-trees)). A release program's file reads
   its image, as the same program reads in the release slice, and an
   Erlang command's file has no bytes. What it adds: a program may read,
   and through `/bin`'s `rx` entry map as code, a release program it may
   already start, code of the boot image that no program can write (P10
   of [design-programs.md](design-programs.md#invariants)). It is sound
   because every map for code goes through the `open` control's image
   check on every request, whatever the code cache holds, and an object
   is always a sealed copy. What it breaks: `cat /bin/ls` of an Erlang
   command prints nothing. Weighed against it: mode 0111 with a case of
   the rights function of its own for `/bin`, which adds policy to the
   one rights function and isolates no write, since no program can write
   `/bin` either way.

## What changes in the owning documents

| Document | What changes |
| --- | --- |
| [design.md](design.md#decisions) | its decisions on the file protocol, file servers and shared mappings state this design's: a record inside the machine and 9P2000.L at the edges, one owner for each tree, a C core in every runtime with record lanes between them, and a shared mapping only of a file that cannot change |
| [design-files.md](design-files.md): the file protocol, fid owners, pipelined requests, operands by names, the codec, the bridge | inside the machine a request is a record ([The file record](#the-file-record)); the 9P2000.L sections describe the bridge and its codec at the edges; fids, their owners, pipelined requests and F10 go, and an open is a row; the bridge maps an edge's fids to descriptions of its core, and at rung 3 to owner opens it makes through its domain's sender, a walked fid to an open with no access, and keeps the bounds and orders of a grant for its edge ([The bridge](#the-bridge)) |
| [design-files.md](design-files.md#serving-the-erx_fs-behaviour): serving, who a grant is for, bounds, waiting requests, shared mappings | an owner is one process for a tree; a grant, an open and a record are rows, a grant by a number the owner never reuses, in the owner at rung 3 and in its runtime's core once records arrive over lanes, the grant rows written by the owner alone; F1 and F4 are stated on rows; a keeper is the owner answering later; a lock that must wait, and a read or a write a keeper holds, is held on one of its client domain's wait entries, at most `file_records` for each client domain, in place of a grant's 64 held requests, and past them a lock that must wait answers `enolck` and a held read waits in its domain, while the share of 256 locks stays; a flush of a held read reaches its keeper as a `cancel`, and a close answers the reads held on its open `eio`; `file_records` is the one bound on records, so a grant's `in_flight` and `msize` and a tree service's facet quantities go, but for `files_max_frame_min`; a grant's opens are at most 4,096, past which an `open` answers `emfile`, in place of the pool of fids ([Admission](#admission)); `MAP_SHARED` of a file that can change answers `ENODEV`, and the mapper, its object, its write-back and the session's table of open files go, with F7 and F8 restated ([Mapped files](#mapped-files)) |
| [design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote), [design-files.md](design-files.md#native-clients-liberxs-file-client), [design-files.md](design-files.md#resolving-a-path) | both clients are callers of the runtime's core; a namespace entry names an owner's pid and a grant's number; the resolver is the core's |
| [design-programs.md](design-programs.md): the handler, the channel, the program protocol, descriptors and files, file objects, performance | the handler has no part in a file call but the two opens it makes; the `file` and `local` path cases leave the channel, which keeps an open of `tty` by name and the request `window` ([The handler's places](#the-handlers-places)); a description is a row of the core; `MAP_SHARED` of a file that can change answers `ENODEV`, no shared mapping of a file is made with `WRITE`, and the mapper, the mapping open and the mapping quota go, with P14 restated; "Interrupted calls" gains a blocking lock, `F_SETLKW` and `lockf`'s `F_LOCK`: `EINTR` after a handler without `SA_RESTART`, restarted after one with it, its wait woken as every wait is and its cancel sent by the waiting thread; an `exec`'s quiesce wakes every other worker at its start, so a lock's wait is cancelled and the worker waits at the region's entry ([Waiting](#waiting)); the startup message, a spawn's, an exec's and a fork's request and a `{dir, Open}` start name a core open as `{core, Index, Generation}`, the startup message adding its access, an identifier and no capability, beside a handler's 16-bit open ([The handler's places](#the-handlers-places)) |
| [design-files.md](design-files.md#narrowing-for-a-program), [design-authority-ux.md](design-authority-ux.md#one-function-for-each-surface), [design-programs.md](design-programs.md#file-objects), [design-app-model.md](design-app-model.md#invariants) | a program's whole table, the narrowed table joined once by the handler, is the one table the core resolves by, at most `ERX_NS_MOUNTS_MAX` and `ns_join_max` entries, every symbolic provider a `row` of the facet map, found by its key and read at each resolution, and the handler resolves nothing; its two names are entries the step sees only for an open, `/dev/draw`'s only where an open of it gives a window; the release slice and the session's commands at `/bin` are fixed trees of the core, and the export serves `/dev`, `/etc` and EROFS images; `ns` renders a program's rows from the core's `table` control; the rights function is the core's C function, which `erx_file_remote:allows/3` calls; the filler opens through the `open` control, with the image check in the step, so AM2, F6 and the start's resolve step name the core's check, not the handler's ([The handler's places](#the-handlers-places), [Fixed trees](#fixed-trees)) |
| [design-tmp.md](design-tmp.md) | the tree is the core's; `erx_ramfs` is the owner process for a grant on it and calls the core; T1 and T6 go; T3's holds are an open's handle, let go only by its `clunk`, and a walk's for one record ([Trees](#trees)) |
| [design-f2fs.md](design-f2fs.md#the-interface), [design-f2fs.md](design-f2fs.md#one-process-owns-a-volume) | the volume is its tree's owner and serves records, and fills its runtime's core and reports each change to it; `erx_f2fs`'s callback module and its call for each callback go |
| [design-storage.md](design-storage.md#the-metadata-cache), [design-drives.md](design-drives.md) | the data share, stated there with this design; a block the cache trims while a filled page refers to it counted in the core's share alone; each tree's fill share in the open decision on shares; the FAT volume as an owner, its fills and its change reports, the core's row of a FAT node as one open of the server's table and every other open the volume's own, with its handle, EROFS's fills, and the media and raw trees filling nothing |
| [design-runtime.md](design-runtime.md#files), [design-fiasco.md](design-fiasco.md#message-gates), [design-abi.md](design-abi.md#program-protocol) | the core and the file thread in every runtime, and the gate, stated there with this design; a file gate's label is the image's index and generation; `abi/protocols/file.txt` and its generator, a record protocol's kind word `@NAME` of a top-level `flags` type ([Sets of flags are the ABI's](#the-records-binary-form)), and the record's binary form, which takes the place of the program protocol's `file` and `local` cases ([The record's binary form](#the-records-binary-form)); on Fiasco a doorbell another domain rings is bound to no thread above the base, so a record lane's bell binds to its reader's file thread ([design-fiasco.md](design-fiasco.md#urgency)) |
| [design-domains.md](design-domains.md#record-lanes), [design-system.md](design-system.md#the-domain-library) | a connection between a domain and a file server it holds a grant at has two record lanes beside its two lanes, made and charged with it, each a ring of 32 records, 16 for work entries and 16 for wait entries, with a payload slot of 64 KiB for each, and each with a bell its reader binds to its file thread; a process whose sends to another domain are bounded by what it has in flight runs with `async_dist` ([design-domains.md](design-domains.md#flow-control)) |
| [design-system.md](design-system.md) property 16, `abi/services/files.txt` | a tree service's facet takes no quantities, so property 16 keeps the floor of `files_max_frame_min` on each receiver's `max_frame` and loses its clause on the facet's `max_request` ([Admission](#admission)) |
| [design-system.md](design-system.md#facets-a-configured-domain-serves), "The registry" | `erx_facets:file_grant/2` gives `rw` only for an `rw` grant of the `windows` interface and answers `eacces` otherwise; `ro` and `rx` are as before ([Trees](#trees)) |
| [design-display.md](design-display.md#the-draw-connection), [design-display.md](design-display.md#erlang-clients) | a window's held `kbd` and `mouse` reads take two of its session's wait entries at the display and no work entry, so a session holds the input of eight windows at once; a flush of a relayed read is a `cancel`; `erx_win:open/2` takes its `rw` handle from `erx_facets:file_grant/2` |

The owning documents state this design where their own decisions are:
their leads, F9 and P1, the block cache, the thread table and the gate
on Fiasco. For the request path this document is the owner: where a
section of [design-files.md](design-files.md),
[design-programs.md](design-programs.md) or
[design-tmp.md](design-tmp.md) describes the term exchange, a grant's
process or the handler's file steps, the table above says what takes
its place.

## References

* [research-fast-file-path.md](research-fast-file-path.md): the
  survey of other systems.
* [design-programs.md](design-programs.md),
  [design-files.md](design-files.md), [design-tmp.md](design-tmp.md),
  [design-f2fs.md](design-f2fs.md),
  [design-storage.md](design-storage.md#the-metadata-cache),
  [design-domains.md](design-domains.md#connections),
  [design-runtime.md](design-runtime.md),
  [design-kernel.md](design-kernel.md#ipc-gates),
  [design-fiasco.md](design-fiasco.md) and
  [design-bench.md](design-bench.md): the documents this design rests
  on.
* Measurement records, in the history repository `~/erxos-history` at
  commit `78e0a03`: `bench/pi4-4gb-2026-12-06-session/`,
  `bench/pi4-4gb-2026-12-05-session/`,
  `bench/pi4-4gb-2026-12-05-l4re/`, `bench/2026-12-04-doorbell/`,
  `bench/2026-12-05-posix-rows/`, `bench/2026-12-05-copy-blocks-why/`,
  `bench-investigations/2026-12-05-stat-cost/` with its `hacks/` and
  `fixes/`, `bench-investigations/2026-12-05-c-answer/`,
  `bench-investigations/2026-12-05-data-legs/` and
  `bench-investigations/2026-12-05-blksize/`; at commit `cc417b5`,
  `bench-investigations/2026-12-06-by-names/`; and at commit
  `7bafdc2`, `bench-investigations/2026-12-06-lean-erlang/` and
  `bench-investigations/2026-12-06-f2fs-data-cache/`.
* FreeBSD 15.1.0, the manual page `open(2)`, SHA-256
  `765da71f81879a7ddc1d74078aedf7ac43c4aee43d108f2ce6f565572a70e8c2`,
  kept in `~/erxos-ref/sources/freebsd-15.1.0-open/`: `O_PATH` and
  `O_EMPTY_PATH`, and `EMLINK` for `O_NOFOLLOW` at a link where POSIX
  says `ELOOP` (lines 663-669 and 845-856); and `sys/kern/vfs_vnops.c`,
  SHA-256
  `32591bf0386a9b9176889c64e28a11759238e0f71c87620dd15c52f6d246f931`,
  kept beside it: `open2nameif` takes `FOLLOW` off for `O_NOFOLLOW`
  (lines 211-212), and `vn_open_vnode` opens a link only with `O_PATH`
  and answers `EMLINK` otherwise (lines 444-446).
* FreeBSD 15.1, `sys/kern/vfs_syscalls.c`, SHA-256
  `3d9650e62f9da3d066ab6f5217c3a77562d66ab84854670e148c3aa852241a29`,
  kept in `~/erxos-ref/sources/freebsd-15.1-vfs/`: `kern_funlinkat_ex`
  and `kern_frmdirat` answer `EBUSY` for the root of a mounted file
  system.
* FreeBSD 15.1.0, the manual page `fcntl(2)` (`lib/libsys/fcntl.2`,
  SHA-256
  `d67fe0176f85d04795dd86aa1ce045bad1f92ea50417078110ec7d3d19c97475`):
  `ENOLCK`, `EINTR`, and BUGS, that `F_SETLKW` restarts after a handler
  with `SA_RESTART` and waits on through a stop; and
  `sys/kern/kern_lockf.c` (SHA-256
  `3653c598b6c755b9729fd393e499c6a130ec79462bb905449d484951e4b4b122`),
  whose `lf_setlock` sleeps with `PCATCH`; both kept in
  `~/erxos-ref/sources/freebsd-15.1.0-lockf/`.
* FreeBSD 15.1.0, tag `release/15.1.0` of `freebsd-src`:
  `sys/kern/kern_exec.c` (SHA-256
  `ef3a72ae76a0872127f54645d5678f6ef3666f3825fc8dfa6d2b1c69dd326832`),
  whose `execve` single-threads with `SINGLE_BOUNDARY`, and
  `sys/kern/kern_thread.c` (SHA-256
  `cfa3931afd15561c3b100c77673be823443e2d7ad7830a70cd1bcedfd7eb7c39`),
  whose `weed_inhib` aborts an interruptible sleep with `ERESTART`;
  both kept in `~/erxos-ref/sources/freebsd-15.1.0-exec-single/`.
* FreeBSD, `lib/libc/stdio/makebuf.c` at commit
  `95719d8a895bf8170851e9844d9b4092b1d2b6fe` of `freebsd-src`,
  SHA-256
  `8fc755b778bcc603ab0a6f3057d7d0cf48dc98a7995b9aff277da02c856a7a25`,
  kept in `~/erxos-ref/sources/file-requests-2026-12-05/`.
* The record's binary form: FreeBSD 15.1, `sys/kern/vfs_lookup.c`,
  SHA-256
  `d1e4ccd344058b5fe02f3d54b8c219848a6390d69b9a1bb4c4d6da899b354546`,
  kept in `~/erxos-ref/sources/freebsd-15.1-vfs/` beside
  `vfs_syscalls.c`, whose lines 128-129 turn `AT_EMPTY_PATH` into
  `EMPTYPATH`; FreeBSD 15.1.0, tag `release/15.1.0`:
  `sys/kern/sys_generic.c` (SHA-256
  `f9ad58b274cb2a7f67e46f4fec0a638b1db0cb5b3b1a4404d9b7e62eb3d7e5b8`),
  `sys/sys/stat.h` (SHA-256
  `c820822b30813cd3d21a3a3dda9d290c9f212f9ceccae7e4b12fa5ba3c38d96b`),
  `sys/sys/dirent.h` (SHA-256
  `19fed2e1f5136919f522f553e6a07888f59a0c8a3994131a8f9c6de94c293bba`)
  and the manual page `extattr_get_file(2)`
  (`lib/libsys/extattr_get_file.2`, SHA-256
  `c0d93244380bea679c857f48be32a8043b470d1fffd05906ecc03312a6610da6`),
  kept in `~/erxos-ref/sources/freebsd-15.1.0-file-record/`; FreeBSD
  `sys/fs/fuse/fuse_vnops.c` at commit
  `95719d8a895bf8170851e9844d9b4092b1d2b6fe`, SHA-256
  `0fe9e01d13a6911814f003947e20242b001789d270bfe16a2d4ca12d288f0533`,
  and Plan 9's `walk(5)` at commit
  `ed1a9c21e3297d7497a48053d33683375c75fbb4` of `plan9foundation/plan9`,
  SHA-256
  `2ca4afd21073ce39d112a487c69709ee84906a4f6313c85a13081be8a1847af5`,
  both kept in `~/erxos-ref/sources/fast-file-path-2026-12-05/`; and
  FIDL's wire format, `fuchsia.dev/fuchsia-src/reference/fidl/language/wire-format`,
  fetched 2026-12-09, the page last updated 2026-05-11, SHA-256
  `9e3066cab52b0a88d1532b5635a24bd1745fc0de6a1eda3875448440f36b8b10`,
  kept in `~/erxos-ref/sources/fidl-wire-format-2026-12-09/`: a
  message's primary object and out-of-line objects in traversal order,
  8-byte alignment, zero padding a reader checks, and a union's
  ordinal 0 invalid.
* QNX SDP 8.0, System Architecture: "File descriptor namespace"
  (`proc_File_descriptor.html`, SHA-256
  `fb1955c314de1dcd2e096c0d6b2ef38d9a564795eccbcd7e8442e4c54ce0d3ed`)
  and "Open control blocks" (`proc_OCBs.html`, SHA-256
  `62bbf755c40b29e97f9ae5556f553869389cd2148cde90aec0274a76f760d09d`),
  from `www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.sys_arch/topic/`,
  kept in `~/erxos-ref/specs/papers/file-requests-2026-12-05/`.
