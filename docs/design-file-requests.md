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
* **One owner for each tree**, and nothing between a domain's boundary
  and the owner: the core itself for `/tmp`, one Erlang process for
  every other tree, F2FS's volume among them. A grant is a row of the
  owner, not a process, and an open is a row, not a fid with a life of
  its own ([Trees](#trees)).
* **One crossing for each protection boundary.** A program's call is
  one kernel IPC call to its session. A file another domain owns is one
  record to that domain and one back ([Crossings](#crossings)).
* **A server keeps what it read.** F2FS keeps file data in its block
  cache, within a share of its own
  ([What a server keeps](#what-a-server-keeps)).
* **Diagnose, then build.** The steps are taken in this order: fewer
  hops, then a missing cache, then a new mechanism, then another
  language. Each further step is built only where the step before it,
  measured, misses a stated **budget** ([The budget](#the-budget),
  [The ladder](#the-ladder)).
* **9P2000.L is spoken at the machine's edges only**, by the bridge and
  its codec, which turn its bytes into records and back.
* **Authority does not move.** A program reaches only its session, a
  path is resolved over the caller's own table at every call, an open
  number is looked up in the caller's own table, a description keeps
  the rights it was opened through, and a record reaches a grant only
  from the domain the grant was made for ([Security](#security)).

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

**The board runs these paths about ten times slower than HVF.** Every
file row on the board is 10 to 14 times its HVF p50, while rows that
are only kernel and C are 6 to 8 times. No record measures `/data` on
the board, whose card was not attached in the session above. By the
HVF ratios a `stat` there is about 1.3 ms and a 4 KiB `read` about
2 ms, an inference, and more where the card reads slower than virtio.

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
lacks a cache, a third of it. Second, the path's cost is not yet the
cost of Erlang. Every figure above is the path the code has. What one
Erlang process costs on a short path is measured twice: the emptiest
request through the handler alone is 6.7 us, 2.9 us above the same
request answered in C on the same channel, and a 4 KiB read that the
handler answers itself, with the description and the grant out of the
way, is 8.8 us where the full path is 13.1
(`bench/2026-12-05-copy-blocks-why/`, "Hack b"). No record measures the
whole **lean Erlang path**: one process in each domain, a binary record
in place of the term exchange, and that process calling the tree or
the volume itself. [The ladder](#the-ladder) makes that measurement the
first step and compares every C part of this design with it.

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

A budget says what a call may cost, and a part of this design that
costs mechanism or C is built only where the cheaper form, measured,
is over it. The budgets are for a file whose names, attributes and
bytes are in memory at its owner, since a first touch costs what the
medium costs on any system.

| Call | The board | HVF | Linux on the board | Today on the board |
| --- | --- | --- | --- | --- |
| `stat`, `open`, `fstat`, `close`, a `read` or a `write` of 4 KiB, on a file the caller's session holds | 10 us | 1 us | 0.85 to 2.15 us | 168 to 403 us |
| the same on a file another domain holds | 30 us | 3 us | the same | not measured; 1.3 to 2 ms by inference |
| a `read` or a `write` of 64 KiB | Linux's row and 30 us; and 70 us for another domain's file | Linux's row and 3 us; and 7 us | 23.4 and 15.2 us | 268 and 287 us |

The figures are five times Linux's dearest small call for a file the
session holds and three times that for a file behind a second
boundary, and for 64 KiB the copies and crossings erXos adds. At them a
command that visits 1,000 files with a `stat`, an `open`, a `read` and
a `close` takes 40 ms on `/tmp` and 120 ms on `/data`, where it takes
1.2 s on `/tmp` today and 7 ms on Linux. The HVF column is the board's
tenth, the ratio the file rows show, and is what a gate checks; the
board's column is what the budget means. The figures themselves are an
[open decision](#open-decisions): a budget ten times larger is met with
less mechanism and no C beyond the session's, and the ladder says
where.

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

## What the code does today

A `pread` of a file in `/tmp`, from the caller to the bytes and back:

1. `liberx` writes a term in the external format, the request
   `{file, pread, Open, Offset, Count, DataSlot}` in a frame
   `{erx_prog, Version, Slot, Request}`, to the outbound lane and rings
   the session's doorbell
   (`liberx/program/channel.c`, `erx_prog_channel_request`;
   `abi/protocols/prog.txt`, the `file` cases). The thread then waits
   for its reply in its request slot.
2. The session's event table schedules the port's input task
   (`otp/erts/emulator/sys/erxos/erx_event.c`, `deliver`). The task
   copies the frame out of the lane, checks it with the funnel's
   channel mode, takes a credit and delivers
   `{erx_channel, Port, Frame}` to the handler
   (`erx_program_drv.c`, `input_run`, `record_check`,
   `frame_deliver`).
3. The handler steps its pure core, which finds the open in its
   `opens` map and sends the request to the open-file description's
   process (`erx_prog_handler_core`, `erx_file_description`).
4. The description sends `{read, Fid, Offset, Count}` through
   `erx_file_remote` to `/tmp`'s grant, to a fresh alias with a
   monitor. The grant decodes it, runs the tree's step and answers
   (`erx_fs_grant`, `erx_ramfs`, `erx_ramfs_core:step/4`).
5. The bytes return to the description and to the handler, which
   copies them into the data area's slot through the port and sends
   the reply, a term on the inbound lane (`erx_program:data_write/3`,
   `erx_program:send/2`).
6. The program's event executor reads the frame and wakes the
   requester, which decodes the term and copies the slot into the
   caller's buffer (`liberx/program/channel.c`,
   `erx_prog_channel_frame`).

A 4 KiB `pread` or `pwrite` is five Erlang messages, one monitor and
one alias made and dropped, two calls of the port and two or three
copies of the payload. A path call adds the resolution, in Erlang over
the program's narrowed table (`otp/erts/preloaded/src/erx_path.erl`,
`prim_file:erx_call_at/3`), and a fid made and ended around its one
request.

A file on `/data` takes the same steps to the description or the path
call's process. From there `erx_file_remote` sends each request as a
distribution message on the session's connection to the storage
domain, whose funnel hands it to the session's grant, an `erx_fs`
process. The grant decodes it and calls the volume's process for each
callback (`erlang/apps/erx_f2fs/src/erx_f2fs.erl`, `call/2`, a
`gen_server` call to `erx_f2fs_volume`), which runs F2FS's step over
its metadata cache and, for a file's data, asks the block window for
the device's blocks. The replies return the same way.

## The construction

A file request is a fixed **record**. The caller's domain has one
**file core**, which holds the caller's opens and its namespace table,
resolves its paths, and answers a record itself when the file is of a
tree the core holds. Every other tree has one **owner**, an Erlang
process, and the core hands the record to it and takes one reply.
Nothing else is on the path: no process for an open, none for a path
call, none for a grant, no term exchange and no fid.

```text
 program (a sub-space)      session (ERTS)                  storage domain (ERTS)
 +-----------------+ call  +-------------------------+      +----------------------+
 | read(fd,buf,n)  |------>| file thread:            |      | the tree's owner:    |
 | liberx: one     |<------|  wait, step, reply      |      |  F2FS's volume, one  |
 |  record         | reply |        |                |      |  Erlang process      |
 |                 |       | file core (one lock)    |      |   its grants: rows   |
 | a record that   |       |  callers: images and    | one  |   its clients' opens:|
 |  waits: its     |       |   the runtime's Erlang  |record|    rows              |
 |  reply comes in |       |  opens, descriptions,   |=====>|   the block cache,   |
 |  the request's  |       |  namespace tables,      |<=====|    metadata and data |
 |  reply cell     |       |  the resolver,          | one  |   transactions, the  |
 +-----------------+       |  /tmp's nodes and pages |reply |    allocator, the    |
    ^ data area:           +-------------------------+      |    device            |
    | 64 KiB slots and        ^ file:read_file/1, by        +----------------------+
    +-- reply cells,          | prim_file's NIF: a step
        mapped by both        Erlang processes of the session
```

`/tmp` is the left half alone: the session's core holds the tree, so
the step answers.

### The file record

A record holds an operation from a closed set, the operation's
arguments as plain fields (an offset, a count, flags, a mode) and the
file it is for, named one of three ways:

* by **an open**, a number the record's receiver gave its sender;
* by **a path**, in a program's record to its session and in an Erlang
  caller's call to its own core, which resolve it over the caller's
  table ([One resolver](#one-resolver));
* by **a place**, which is what an owner sees: the name of one of its
  trees, an open directory of the sender's or the root of the sender's
  grant on that tree, and at most 16 plain names walked from there.

A reply holds a status, which is 0, an errno or, to a program, `wait`;
one value (a count, an open number, an offset or the count of names
walked); and for attributes one fixed layout with a mask of the fields
the owner gave. A path's bytes and a write's bytes lie in the sender's
data slot, a read's bytes, a directory's entries and a link's text come
back in it, and a record holds no address.

A record makes nothing its sender must later drop. An operation on a
place walks the names and runs in one request of its owner; when the
walk stops at a link or short of its names, the operation has not run,
the reply says how many names were walked and what was met, and the
caller's resolver goes on from there. Only `open` makes anything, an
open, which `close` ends.

The operations are the file operations of POSIX's calls: `open`, which
also creates, `close`, `read` and `write` at an offset, `getattr` and
`setattr`, which carries a truncation, `readdir`, `mkdir`, `unlink`,
`rename`, `link`, `symlink`, `readlink`, `statfs`, `fsync`, the
extended attributes, `lock` and `getlock`, and `cancel` for a record
that waits. A read or a write at the description's offset is the
caller's core's, which keeps the offset
([Descriptions](#descriptions)), so an owner sees positioned reads and
writes only, and an `lseek` is the core's own but to the end, which is
a `getattr`.

The operations and the layouts are declared once, in
`abi/protocols/file.txt`, which takes the place of the `file` and
`local` cases of the program protocol and of the file protocol's term
profile; `abi/protocols/9p.txt` keeps what the codec at the edges
needs. Each operation is marked with what it touches: an open, a path,
a file's bytes, its size, its names. The generator derives the C
structures and their offsets, the C decoder with its bounds (the
operation, each slot against the caller's slots, a count against
65,536, a path's length against `prog_path_max` and its slot, a name's
against 255), the Erlang decoder and encoder an owner uses, as binary
patterns, and from the marks which operations each rule of this
document covers. So one declaration is the grammar on every side, and
no hand-written decoder reads a record.

A record is read once. From a program the kernel copies its words out
of the caller's UTCB into the file thread's, and a path is copied out
of the slot once, before anything looks at it, so a program cannot
change a path between its check and its use. A write's bytes are not
interpreted, so a program that rewrites its slot during the call
changes only what its own file receives.

### The file core

The file core, `erx_file_core`, is C17 with no kernel call, no global
state and no wait: it builds for the host and is tested and fuzzed
there. Every runtime has one, under one lock. It holds:

* **callers.** A caller is a program image of a session, or the
  runtime's own Erlang. For each image: its open table, its narrowed
  namespace table and working directory, its user and group, where the
  session maps its data area, the state of each of its 16 request
  slots, and its process's lock mark ([Record locks](#record-locks)).
  The port driver makes an image's entry with the image's channel and
  ends it at the image's exit record. The runtime's own Erlang is one
  caller with the domain's table, whose opens are NIF resources of the
  processes that hold them.
* **descriptions.** One for each open ([Descriptions](#descriptions)).
* **the trees the core holds**, their nodes, names and pages: `/tmp`
  ([Trees](#trees)).
* **records in flight.** One entry for each record handed to an owner
  and not yet answered ([Waiting](#waiting)).
* **the resolver**, one C17 function ([One resolver](#one-resolver)).

A node, an entry and a description are cut from pages, and a file's
chunk is one page. The core keeps a reserve of pages. A step that needs
more than the reserve holds returns `short` with the count and has
changed nothing; its caller takes the pages from the domain's private
memory outside the lock, hands them to the core and runs the step
again, and whole pages a step frees leave the same way. So a step never
calls the kernel and never stops half-way for want of memory.

`erx_file_step(core, caller, record, now)` decodes a record, runs it
and returns one of three answers:

| Answer | Meaning | What has changed |
| --- | --- | --- |
| a reply | the record is answered | what the operation changes |
| `wait` | the record goes to the file's owner ([Waiting](#waiting)) | the request slot, the turn of the description it uses, and the record's entry among the records in flight |
| `short` | the reserve lacks pages | nothing |

A step writes memory, makes no kernel call and sends no message. The
memory it writes is its own and the data areas of its images: a
record's bytes into its data slot and a reply into its reply cell.
Beside its answer it returns what its caller must do: the record to
carry to an owner, the doorbells to ring and the pages to fetch or
return. Its caller does these after the lock is let go. A wake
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
cap of [design-tmp.md](design-tmp.md#data-model). A program reaches it
by the step, and the runtime's Erlang by `prim_file`'s NIF, whose call
is a step. A domain that holds a grant on another domain's `/tmp`
reaches that domain's `erx_ramfs`, an owner process whose every
callback is a NIF call into the same core, so the tree has one home
and one lock for all three.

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

* **grants.** A grant is a row: the client domain, the tree's name, the
  node the grant is rooted at, and its rights, `ro`, `rw` or `rx`. The
  domain's policy makes the row when it gives the facet and removes it
  to take the grant back. A client names a grant as its namespace entry
  does, by the owner's pid and the tree's name, and the owner finds the
  row for the domain the record came from, so a pid and a name alone
  reach nothing (F1 of [design-files.md](design-files.md#invariants));
* **opens.** For each client domain the opens its core made: a number
  the owner gave, the node, the access mode and whether it appends. An
  open holds its node, as [design-f2fs.md](design-f2fs.md#the-interface)
  and [design-tmp.md](design-tmp.md#fids-and-nodes) say of a hold, and
  ends at its `close`, at its grant's end or at its client domain's
  end, which the owner learns from one monitor of the domain;
* **records it has not answered**, at most 16 for each client domain.
  One it cannot answer at once, a lock that must wait or a read of a
  terminal, stays there until the owner answers it or a `cancel` ends
  it.

`erx_fs` owns the three tables and the checks before a callback: the
generated decoder, the grant's row, a name that is empty, `.`, `..` or
holds `/` or NUL (F2), a write through a grant that takes none (F5),
and the open's access mode. A record that fails one is answered with
its errno and reaches no callback.

A **local provider** is a tree of the runtime's own that neither a
core nor an owner process holds: the release slice, which `prim_file`'s
NIF reads from the boot image's pages, and an EROFS image, which
`erx_erofs` reads in the calling process
([design-runtime.md](design-runtime.md#files)). The runtime's Erlang
reaches both as it does today. For a program's record the session's
`erx_fs` process over those providers is the owner. Whether the release
slice becomes a tree of the core is decided by how many of a program's
calls land on it, which [package 0](#order-of-work) counts.

### Crossings

A record crosses each protection boundary between its caller and its
owner once, and is carried by nothing that reads it.

| From | To | How the record crosses | How its reply returns |
| --- | --- | --- | --- |
| a program | its session's core | one kernel IPC call through the image's file gate ([The file gate and the file thread](#the-file-gate-and-the-file-thread)) | the call's reply; for a record that waits, the request's reply cell ([Waiting](#waiting)) |
| an Erlang process | its own runtime's core | one call of `prim_file`'s NIF, which is a step | the call's return; for a record that waits, one message to the process |
| a core | an owner in its own runtime | one message to the owner's process, sent by the port driver for a program's record and by the calling process for its own | the owner's call of `erx_file:reply/2`, a NIF call that is a step |
| a core | an owner in another domain | one message on the connection the two domains share, sent by the image's handler for a program's record and by the calling process for its own; the message is the record's bytes | one message back to the sender, which gives the bytes to its core in a NIF call that is a step |

The record an owner receives is the one the caller's core wrote: the
core has resolved the path to a place and the open number to the
owner's, set the offset from the description, and copied a write's
bytes behind the record. Whatever carries it adds nothing and decides
nothing, so the handler has no part in a file call but to send a
message on and bring one back, and holds no file state. For a
program's record the file thread triggers the image's port, as the
gate worker does for an exit record
([design-runtime.md](design-runtime.md#programs-as-ports)), and the
port's input task takes from the core the records to carry.

A record between two domains is an ordinary message of the connection:
it arrives as `{erx_origin, D, Record}`, the owner takes the envelope
off its own shape, and `D`, which the receiving runtime set, is the
domain whose grant and opens the record may name
([design-domains.md](design-domains.md#connections)). A read's bytes
travel in the reply and a write's in the record, at most 64 KiB, as a
binary. The crossing in which a core writes records into lanes of its
own and no process carries them is the next step of
[the ladder](#the-ladder), taken on this one's measurement.

No thread of a session ever waits for an owner. The step returns
`wait` and the file thread goes on; what an owner has not answered is
a record in flight and nothing more
([design-programs.md](design-programs.md#invariants), P3).

### The file gate and the file thread

A runtime that runs programs has one **file thread**, a worker that
waits in the kernel, steps the core and replies. In a session the port
driver makes one **file gate** for each image when it makes the
image's channel (`erx_gate_create`), binds it to the file thread with
the image's number as its label (`erx_gate_bind`), and passes it into
the image's space with the right to call and no other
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

The gate is the one way a record enters a core from a program. The
file thread never waits for anything but its next caller: a record the
step cannot answer gets the reply `wait`, and the thread goes on.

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
[watch list](todo-performance.md).

### Waiting

A record the step cannot answer is with its owner, and waits in the
core as an entry of the **records in flight**: the record's operation,
a **generation** that rises each time the entry is reused, the
references the record took (a count on its description), the owner it
went to, and its **destination**, an image's request slot and the
record's number, or the Erlang process that called. The entry's index
and generation are the record's **tag**, which the owner's reply
carries back. A core keeps at most 16 records in flight at one owner;
a seventeenth waits in the core for an entry.

To `liberx` the gate's reply is `wait`, and the thread waits for its
request slot's reply in a **closed** wait, as for every request in
flight: the file call's one send records the request as the thread's
obligation (`erx_op_hold`) before its gate call and lets go of it once
the reply is taken, so while the record waits no handler runs on the
thread, no `siglongjmp` leaves the call and an `exec` waits for it
([design-programs.md](design-programs.md#invariants), P6, P7 and P12).
A signal whose action ends the program ends it at once; a caught one
waits for the reply, so a file record is no more interruptible than a
Linux read of a regular file. The wait sleeps on the thread's wake
word with the value it read before checking its slot (P6), so a reply
that arrived before the gate's `wait` reached the thread is taken at
its first check.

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
call, whose number is one higher, so a cell that still holds the last
number is never taken for the next record's reply. Every write into an
image's data area is made inside a step under the lock, so the cells of
one slot are written in the order of their records, and the step that
ends an image's entry runs before the port driver unmaps the image's
data area, so no step writes into an area that is gone or given to
another image.

**A request slot's states.** The core keeps, for each of an image's 16
request slots, the sequence number of its last record and one of three
states. `liberx` raises the number for every record it sends on a
slot.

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
| an image, at its exit record | each of its entries loses its destination, and the core sends its owner a `cancel`; the image's entry ends | a reply that still comes is finished into the core alone: nothing is written into an image's area, and an open it made is closed again |
| an Erlang caller | the same, at the process's end, which the core learns from the resource's monitor | the same |
| an owner, its domain or the connection to it | every entry at that owner answers `EIO` and is freed, and every description on it answers `EIO` from then on | nothing reaches a freed entry |

A change an owner made stays made, and a record whose reply is lost
answers `EIO` and is never sent again. The one record that arrives
twice is a program's, sent again with the same number after a pause,
which the slot's states answer without running it.

### Descriptions

An `open` makes one **description**, a row of the caller's core. It is
the one home of an open file's state, for a file of any tree:

| Field | What it is |
| --- | --- |
| the file | a node of a tree this core holds, or an owner and the open number that owner gave |
| the offset | one for every open that shares the description |
| the status flags | `O_APPEND` and `O_NONBLOCK` |
| the access mode | fixed at the open, checked at every read and write |
| **the authority** | the rights (`ro`, `rw` or `rx`) of the namespace entry and the grant the open's path resolved through, and for a directory its place below that entry's root |
| the lock generation | its tree's, at the open, for a tree this core holds ([Record locks](#record-locks)) |
| the shares | the count of opens, in any caller, that name it |
| **the turn** | whether a waiting record is using the offset, and the count of waiting records that name the description |

The authority is fixed at the open and is not the access mode. An
`fchmod`, an `ftruncate`, a change of times or of an extended
attribute through a description needs `rw` in its authority, whatever
mode it was opened with, and answers `EROFS` otherwise. An `openat`
from a directory's description walks plain names below its place with
its authority, so a directory handed to a program whose own table is
narrower reaches what it reached for the program that opened it and
nothing above it
([design-files.md](design-files.md#narrowing-for-a-program)). A `dup`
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

### One resolver

Resolution has one implementation: a C17 pure function of the core,
with the contract of
[design-files.md](design-files.md#resolving-a-path), that takes a
table, a working directory, a path and where it stands and returns the
next action: a run of names to walk on an entry, a link to read, or the
place it reached. A namespace table is a value the core holds,
replaced whole at a mount, a bind or an unmount, and a program's
narrowed table is another such value, which its handler sets. An entry
names its provider: a tree of this core, or an owner's pid and a
tree's name.

The step runs the resolver over the calling image's table, and
`prim_file`'s NIF runs it over the domain's for an Erlang caller. An
action on a tree the core holds is performed in the step. An action on
an owner's tree becomes the record's place, and the record goes to the
owner; a reply that stopped at a link or short of its names goes back
into the resolver when it arrives. The session's facet registry is
read at each resolution, by the rule that keeps a program from a facet
of the `windows` interface
([design-files.md](design-files.md#narrowing-for-a-program)).
`erx_path`, the same contract in Erlang, stays in the tree as the
oracle the C function is tested against, and ships in no image.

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
138 under HVF and more on a card. A page a session maps shared is then
held twice, by the session's object and by the server's cache, within
the data share, whose clean blocks are the first to go.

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
itself is not known. [Package 0](#order-of-work) profiles the step, and
what it shows is fixed in F2FS, in Erlang, in
[design-f2fs.md](design-f2fs.md): a cheaper form, or a table of names
and attributes that the volume derives from what a step makes dirty, as
it derives a file's version
([design-f2fs.md](design-f2fs.md#the-interface)), so that no operation
lists what it invalidates.

### Record locks

A tree's locks stay in its lock table, `erx_fs_locks`, an Erlang
process beside the tree's owner
([design-files.md](design-files.md#locks)). `lock` and `getlock` go to
the owner as any record does, with the program's `ProcId`, and the
owner takes them to the table. One rule of the core keeps POSIX's
obligation that a process's locks on a file end at every close of a
descriptor of it.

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

While a session maps a file shared, the file's mapper holds its bytes
([design-files.md](design-files.md#shared-mappings)), and for the
session's programs the mapper is the file's owner: the core hands it
every record that names a description of the file, opens it or changes
its size, by the operation table's marks. The change of owner is one
step of the core, the mapper's claim, which takes effect when the
records in flight on the file have completed; the mapper's release,
after its last write-back, gives the file back in one step that
succeeds only when no record of the file waits. A mapper that ends
without releasing leaves the file with no owner for that session, and
its records answer `EIO` until the file's last open closes. Whether
erXos keeps this mechanism is an [open decision](#open-decisions).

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
[watch list](todo-performance.md) with the stamps that split it, and a
change to ERTS follows only from what they show.

## The ladder

The construction is the same at every rung: one record, one core for
each domain, one owner for each tree. What a rung changes is who
carries a record over a crossing and who answers it, and each rung
after the second is built only where the one before it, measured,
misses [the budget](#the-budget).

| Rung | What it removes | Where the code is | Built |
| --- | --- | --- | --- |
| 1. Fewer requests | a read request for each kilobyte of a stdio stream; a fid's life around a path call | `liberx`, musl, the file protocol | no decision: `st_blksize` with stdio's buffer, and the request by names ([Requests by names, and stdio's buffer](#requests-by-names-and-stdios-buffer)) |
| 2. The missing cache | a device read at every read call | Erlang, the storage domain | decided ([What a server keeps](#what-a-server-keeps)) |
| 3. One owner | at a server the grant's process, its fids and their owners' monitors, the term grammar and the calls from the grant to the volume; at an Erlang caller the walk and the clunk around each operation | Erlang, every domain | with [open decision](#open-decisions) 4: it removes hops and adds no mechanism |
| 4. The session's core | the handler's turn, the description's and the path call's processes, the term frames on the channel, the session's exchange with its own `/tmp` | C17 in the runtime, `liberx`, the Fiasco backend | decided, with the number it must beat (below) |
| 5. Record lanes | the process that carries a record between two domains, and the message each way | the domain library, the core | only if rung 4's `/data` rows are over the budget |
| 6. A core that answers at a server | the owner's process on a call whose answer is in memory | C17 in the serving runtime, and its owner's fills | only if rung 5's `/data` rows are over the budget, and the owner's process, not its own step, is what stands over |

**The lean Erlang path** is the comparison every C part answers to. It
is a throwaway change, not a design: the same call with one Erlang
process in each domain it passes, a binary record in place of the term
exchange, and that process calling the tree or the volume itself, with
no fid. It bounds from below what an Erlang path can cost on today's
transports, so a C part is justified by the row it beats and not by an
inference from the long path. Its record is
`bench-investigations/2026-12-06-lean-erlang/` of the history
repository, and [package 0](#order-of-work) is done when the record
holds the rows this section leaves empty.

**What the session's core must beat.** p50 under HVF, one CPU, the
hosts and builds of [The measurements](#the-measurements):

| Call on `/tmp` | The path today | One Erlang process | C on the channel | C through the gate, a target | The budget |
| --- | --- | --- | --- | --- | --- |
| the emptiest request, `probe` | 6.7 us | 6.7 us: the handler alone answers it | 3.8 us | 0.4 us | 1 us |
| `read`, 4 KiB | 13.1 us | 8.8 us, the handler answering itself | 4.0 us | 0.7 us | 1 us |
| `fstat` | 15.1 us | the lean record | 5.4 us | 0.5 us | 1 us |
| `stat` | 42.5 us | the lean record | 5.4 us | 0.8 us | 1 us |

One Erlang process on the channel costs 6.7 us before it does any
work, six times the budget, and what C costs on the same channel, 3.8
us, is the channel and the scheduler's leg, 1.95 us of it measured as
that leg, which only a thread that is no scheduler leaves
([The scheduler's leg](#the-schedulers-leg)). So the three decisions
taken stand on what is measured: the core, the resolver in C and the
call through a gate ([Decisions taken](#decisions-taken)). The gate's
own figure is a target until [package 4](#order-of-work)'s throwaway
step, an `fstat` of an open through the gate with the real decoder and
the open table, is measured. The core is built on only if that row is
under the budget and at most half the lean row; if it is not, the
decision is reopened with both numbers.

**A file of another domain, by rung.** A `stat` of a one-name path and
a 4 KiB `read` on `/data` under HVF. The first row is measured. Every
other is a sum of stamped legs and of the parts of
[What each call costs](#what-each-call-costs), an estimate until its
rung is measured.

| After | `stat` | `read`, 4 KiB | What is left |
| --- | --- | --- | --- |
| today | 170 us | 155 us | everything |
| rungs 1 and 2 | 110 to 130 us | about 110 us | the session's processes, 42 and 26 us; a frame and its reply, about 18; the grant and its calls to the volume; the volume's steps, 44 and 25 |
| rung 3 | about 110 us | about 75 us | the session's processes; the message each way; one process and the volume's steps at the server |
| rung 4 | about 70 us | about 55 us | the handler carrying the record; the message each way; the owner's process and steps |
| rung 5 | about 50 us | about 30 us | the owner's process, 3 to 5 us, and its steps, 44 and 25 |
| rung 5, with F2FS's steps at 5 us | about 11 us | about 11 us | the owner's process |
| rung 6 | 2.2 us | 2.1 us | three wakes and the copies |

By these estimates the budget of 3 us is met only at rung 6, and a
budget of 30 us at rung 5 once F2FS's own step is cheap, with no C at
a server. What separates the two is the owner's process on every call,
which the lean record measures and which today's figure, 3 to 5 us, is
only inferred from. The rows also say where the work is at each rung:
after rung 3 the volume's own steps are the largest part of a `stat`,
so F2FS's step is profiled in package 0 and not after rung 5.

**Rung 5, record lanes.** Beside its two lanes, a connection between a
domain and a file server it holds a grant at has two **record lanes**,
one in each direction, with a payload area of 16 slots of 64 KiB,
which the system domain makes with the connection and charges to its
budget, as it makes a display client's pixel area
([design-domains.md](design-domains.md#connections)). The caller's
core writes a record into the lane in the step and the file thread
rings the server's bell; the reply's bell is bound to the caller's
file thread, which finishes the record in a step. At the server the
lane's bell is the runtime's, and its event executor gives each record
to the owner's process as it gives a connection's message. A read's
bytes travel in the payload slot whose index is the record's entry.
Nothing else changes: the record, the tag, the owner's rows and every
rule of [Waiting](#waiting) are the same, with the lane in the place
of the message.

**Rung 6, a core that answers at a server.** The serving runtime's
core takes the lane's records on a file thread of its own, holds the
client's opens, and answers from memory what the owner has **filled**
into it: a node's attributes, a directory's names, a file's pages,
within a share. It hands the owner what it lacks and every change. The
owner stays the only writer of its tree and reports each change to the
core in one step before it answers, built from what its own step made
dirty, so the core holds only states the owner had, in the owner's
order, and needs no validity time. The owner places a hold for each
node the core has resident and the core releases it when it drops the
node. It adds C that reads other domains' records to the serving
domain, which decodes them in Erlang at every earlier rung. It has no
design beyond this paragraph, and gets one of its own if the
measurements call for it.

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
at a missing name or at a link, are the record's. On `/tmp` the
stamped shares put a fid's life at about 11 us of a `stat`'s exchange
under HVF; on `/data` a `stat` falls from three frames to one. Rung 3
replaces the term form with the record and keeps the cases.

**`st_blksize` is one request's largest payload**, 65,536, for a
regular file, and a stdio stream on a regular file takes a buffer of
that size, as FreeBSD's does
([design-programs.md](design-programs.md#descriptors-and-files),
"Request size"). A 768 KiB copy through stdio in parts of 4 KiB is 12
reads and 12 writes where it is 207 of each with a buffer of `BUFSIZ`
(`bench-investigations/2026-12-05-blksize/`).

## POSIX: what is kept, and what is weighed

A POSIX rule is kept where a program relies on it and it costs this
construction little. Each rule that could cost a hop or a concept is
weighed here against what relies on it. A rule that is given up is
refused with an error and never answered wrongly.

| Rule | What it costs here | What relies on it | Kept |
| --- | --- | --- | --- |
| One offset for every descriptor, thread and process that shares an open | a field of the description and its turn; no hop, since the offset is the caller's core's | a shell's `{ a; b; } > f`, every program started with its output redirected to a file, `make > log` | yes |
| `O_APPEND` places every write at the end, whoever else writes | nothing: the owner places the bytes inside its own step | every log a second process appends to | yes |
| A file unlinked while open stays readable | a hold on its node for each open, which each tree already has | temporary files made by `tmpfile`, an editor's swap file, a program replaced while it runs | yes |
| Exact `st_` fields | nothing: one fixed layout with a mask | `ls -l`, `make`'s comparison of times, `tar` | yes; the nanoseconds the Erlang `file` module drops stay dropped there |
| A read records `atime` | a change at the owner for every read, so no read could be answered from memory alone | mail readers that compare `atime` with `mtime`; `tmpwatch`-style cleaners | no, and no tree does today: every tree behaves as under `noatime` ([What a server keeps](#what-a-server-keeps)) |
| A process's record locks on a file end at every close of a descriptor of it | one mark for each process and one record for the close of a descriptor that leaves its open other references, about 2.5 us on the board by the targets | SQLite's default locking, `lockf`, mail spools; locks owned by the open, as `flock` gives, would need neither | yes: the cost is one record |
| A store through a shared mapping and a `read` through a descriptor see one file | the mapper, the session's table of mapped files, a change of owner for every record on a mapped file, and a copy of each mapped page | LMDB, SQLite with `mmap_size` set, Berkeley DB's regions | an [open decision](#open-decisions): the recommendation is to refuse a writable shared mapping of a file until a mapping can be of the file's own pages |
| A file call can be interrupted by a signal | an open wait for a record, and a cancelled request to account for | nothing for a regular file, where POSIX's systems do not interrupt either; a terminal's and a pipe's waits are open and are not file records ([design-programs.md](design-programs.md#signals-in-liberx)) | not for a file record |

## The path of each call

P is the program, S its session, F the storage domain. "Call" is a
kernel IPC call and its reply. "Cell" is a reply cell written, the
program's doorbell rung, its executor run and the requester woken.
"Message" is a record carried as one message of the connection.

| Call | On `/tmp` | On `/data`, rungs 3 and 4 |
| --- | --- | --- |
| `lseek` with `SEEK_SET` or `SEEK_CUR`; `close` | one call P to S; the step answers | the same, since the offset and the opens are S's; a `close` that ends its description sends F the open's `close` after the reply, and no program waits for it |
| `fstat`; `lseek` with `SEEK_END` | one call; the step answers | one call, answered `wait`; a message S to F; the volume's step; a message F to S; a cell |
| `stat`, `access`, `unlink`, `mkdir`, `rename` | one call; the resolver and the tree's step | the same five legs; S resolves to the place, F walks the names and runs the operation in one request |
| `open` | one call; the step makes the description | the five legs; F makes the open, S the description |
| `read`, 4 KiB or 64 KiB | one call; two copies: page to data slot, slot to buffer | the five legs; the bytes come from the block cache in the reply and are copied into the data slot and then the buffer |
| `write` | one call; two copies | the five legs; the volume writes the device before it answers, as [design-f2fs.md](design-f2fs.md#what-is-durable-when) says |

Erlang processes on the path of a program's call: none on `/tmp`; on
`/data` the handler, which carries the record and reads none of it,
and the volume. Today a `stat` on `/data` passes the handler, a
path call's process, the grant and the volume, in three exchanges.

## How each requirement follows

| Requirement | How it holds |
| --- | --- |
| One offset for every descriptor, thread and program that shares an open | an `open` makes one description in the caller's core; `dup` costs no request; a spawn, a fork and a passed descriptor add a share to the same description; steps run one at a time under the core's lock, and a record that waits holds the description's turn |
| `O_APPEND` | on a tree of the core the step that writes sets the offset to the node's size first; at an owner the open carries the flag, the owner places the bytes at the end inside its own step, and its reply names where they landed |
| Unlink while open | a node lives while a name or an open holds it, at the core and at every owner |
| `rename` | one step of a memory tree, or one record that its owner runs as one transaction |
| A request is answered once, and no answer reaches the wrong place | a waiting record is an entry with a generation; a reply is taken only for a live entry, from the owner it went to; an image's end detaches its records; a change made is never sent again ([Waiting](#waiting)) |
| Record locks end at every close | the process's lock mark, set before the owner is asked ([Record locks](#record-locks)) |
| Authority is checked at resolution | a path resolves over the caller's own table and working directory in the step; a table change takes effect at the next call |
| Rights of a handle are checked where it is used | an open number is looked up in the calling image's table; the access mode and the authority are fixed at the open; the owner checks the grant's rights and the open's mode again on every record |
| The session can take a file away | the handler closes any open through the core and ends an image's entry with its image; a deleted gate fails every later call |
| A hung owner hangs no one else | no thread and no process of the session waits for an owner: the step answers `wait` and the file thread goes on, and whatever carries a record sends it and returns (P3) |
| A call reaches only its image | one gate and one channel for each image; an `exec` gives the new image its own ([design-programs.md](design-programs.md#invariants), P11) |
| Text from a program is escaped at a sink | the core shows no text: a name is bytes of a tree |

## What each call costs

Each target is a sum of parts and is a target, not a prediction, until
its package is measured.

| Part | What it is | The board | HVF | Where the figure comes from |
| --- | --- | --- | --- | --- |
| T | one IPC call to a thread of another space and its reply, on the caller's CPU | 1.61 us | 0.25 us | the root service's null call, measured (`nullcall.root-cross-space`); the file gate's own call is measured by package 4 |
| D | a cell: the program's doorbell taken by its executor, and its wake of the requester | 3.45 us | 0.50 us | the sum of two measured rows, `wake.trigger-take` and `wake.wake-same-cpu` |
| B | a bell of a record lane rung and taken (rung 5) | 2.39 us | 0.33 us | `wake.trigger-take`, measured on a doorbell |
| S | `liberx` and one step on an open | 0.6 us | 0.15 us | estimated |
| P | a path: its copy and one lookup for each of three names | 1 us | 0.3 us | estimated |
| C4, C64 | one copy of 4 KiB; of 64 KiB | 1 us; 20 us | 0.1 us; 2 us | estimated: C64 from Linux's own 64 KiB rows, which make one copy |
| E | one Erlang process on a record's path: the message to it, its scheduling, its reply and its scheduler's wind-down | about 30 us | 3 to 5 us | inferred from one record: 2.9 us for the handler above the same request in C, and the 1.95 us leg; the lean record measures it |
| M | a record as a message to another domain and its reply back | not measured | 17.8 us | the frame and the reply of a 4 KiB `read` on `/data`, stamped; a record's own is measured after rung 3 |

A call on `/tmp` is T + S, with P for a path and two copies for a
payload. A call on another domain's file is T + S, the crossing, the
owner's E and its step, and D: at rung 4 the crossing is E + M, at
rung 5 two B.

**Raspberry Pi 4 at 1.5 GHz**, a file in `/tmp`. "Today" and "Linux"
are measured ([The measurements](#the-measurements)); every target is
an estimate from the parts.

| Call | Today | Target with the core | The budget | Linux |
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
[The ladder](#the-ladder); a write on `/data` costs the volume's step
and the device's write, which no record splits from the rest, so it
has no target, and package 0 measures it.

**A cold file.** The first touch of a file on a medium costs what its
file system and its medium cost, as on any system that reads a medium.
On the board's card that is the card's latency, which package 0
measures.

### Counting tests

Each stated cost has a test that counts and fails above the figure.
The rows through a gate are probes of the programs suite on QEMU; the
others run on the host.

| Operation | Counted | The figure |
| --- | --- | --- |
| `fstat`, `lseek`, a 4 KiB `read`, `close` of a file in `/tmp` | the program's kernel calls; the core's steps; Erlang messages in the session; copies of the bytes | 1; 1; 0; 2 for the read, 0 otherwise |
| `stat`, `unlink`, `open`, `mkdir`, a `rename` within `/tmp` | the same | 1; 1; 0; 0 |
| a 4 KiB `write` into new pages of a file in `/tmp`, with the core's reserve empty | the program's kernel calls; steps; `short` answers; fetches | 1; 2; 1; 1 |
| `stat` of a path of three names on a stand-in owner in another domain | messages each way between the domains; the owner's messages to any other process; opens made at the owner | 1 and 1; 0; 0 |
| `open`, a 4 KiB `read` and `close` on the same | messages each way for each; device requests for a second read of the same block | 1 and 1 each; 0 |
| a record that waits, from a program | the program's kernel calls: the gate call, the requester's sleep, the executor's wait and its wake of the requester; cells written; steps | 4; 1; 2 |
| `file:read_file_info/1` of a file in `/tmp` | NIF calls; messages | 1; 0 |
| an image that ends with 16 records in flight at a stand-in owner, 8 of them `open`s, which the owner then answers | writes into the image's data area after its exit step; `cancel`s sent; `close`s sent for the opens made; the core's free entries after the answers | 0; 16; 8; 16 |
| a 768 KiB file copied through stdio in parts of 4 KiB | read requests; write requests | 12; 12 |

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
([watch list](todo-performance.md)). A thread that faults while it
holds the lock ends its runtime, so nothing runs on over a half-made
step. An owner is one process and runs one record at a time.

| What happens | What follows | What the caller sees |
| --- | --- | --- |
| Two threads, or two programs, call on one description at once | the lock orders the steps; a waiting record holds the turn | each its own bytes; an offset advanced by both |
| A program ends inside a call | the step completes or never starts; the reply finds no caller and the file thread waits again; the exit record ends the image's entry, which drops its shares | nothing |
| A program ends with records in flight | each loses its destination and its owner is sent a `cancel`; a reply that still comes is finished into the core alone ([Waiting](#waiting)) | nothing |
| A pause ends a call the file thread had taken | the call made again finds the slot `kept` or waiting | one answer; the request ran once |
| An owner stops answering | the records in flight at it wait, within its 16 entries; the file thread and the handler go on; a signal whose action ends the program ends it | calls on other files are not delayed; a call on that owner waits, as on a disk that hangs |
| A grant is taken back while its owner has a record for it | the owner answers the record `EIO` and makes no open; a change already made stays made | `EIO` |
| An owner, its domain or the connection ends | the caller's core answers `EIO` for every record in flight there and every description on it | `EIO` |
| A tree's lock table ends | the tree's grants end, and with them every open made through them ([Record locks](#record-locks)) | `EIO` on those opens; a program opens again |
| The session's schedulers are busy | a record for an Erlang owner waits its turn; the file thread is no scheduler and runs when the kernel picks it | calls the core answers wait at most for the lock |
| `/tmp` reaches its cap | the step refuses whole | `ENOSPC` |
| A memory error in a core | the domain ends as on any fault of its runtime: a session with its programs, `/tmp` empty at its next start | other domains run on |

## Refusals and error results

| Condition | Answer |
| --- | --- |
| A record outside the layout: an unknown operation, a slot past the caller's slots, a count over 65,536, a path longer than `prog_path_max` or than its slot, a NUL inside a path | `EINVAL`, with nothing changed |
| A message at the gate that is not a record: another count of words, or any item | `EINVAL`, with nothing changed and nothing received ([Security](#security)) |
| A sequence number that is neither the slot's last nor its successor, or a new record on a slot whose record waits | `EINVAL` |
| An open number the caller does not hold | `EBADF` |
| A read through an open made write-only, a write through one made read-only | `EBADF` |
| A change through a description whose authority is not `rw`, or through an entry or a grant that takes no write | `EROFS` |
| An open when the image's table holds `prog_fds_max` opens | `EMFILE` |
| A write, a create or a truncation that would pass `/tmp`'s cap, or pages the domain cannot give | `ENOSPC`, nothing written |
| A path through more than 32 links | `ELOOP` |
| A `rename` or a `link` between two trees | `EXDEV` |
| A record on a tree the sending domain holds no grant on, or on an open that is not that domain's | `EACCES`; `EBADF` |
| A name in a place that is empty, `.`, `..` or holds `/` or NUL | `EINVAL` |
| A file whose owner, grant or connection ended | `EIO` |
| A reply whose tag names no live entry, an older generation, another owner's record or another operation, or that carries more bytes than asked | dropped and counted; nothing completes |
| A writable shared mapping of a file, if the [open decision](#open-decisions) is taken as recommended | `ENODEV` |
| A tree's own refusals | its errnos, as its design lists them |

## Security

**A program reaches a file only through its session.** F9 of
[design-files.md](design-files.md#invariants) stands: a program holds
its channel, its data area and its image's file gate, on which it can
only call, and nothing of any owner. The session's core resolves the
path, holds the description and writes the record an owner sees, so an
owner sees a domain and never a program.

**What a record can name.** From a program: an open number of the
calling image, a path resolved over that image's table, and a slot of
that image's data area. The image is the gate's label, which the
session set, so no field of a record selects whose table is used. At
an owner: a tree's name, an open of the sending domain and plain names
below the root of that domain's grant. The sending domain is the
envelope's, which the receiving runtime set, so no field selects whose
grant is used, and a pid and a tree's name learned by another domain
reach no row.

**What reads untrusted input, and in which language.** A session's
core, C, reads its programs' records and the replies of the owners it
sent records to, beside the port driver and the funnel's channel mode,
which read the same programs' frames in C there today. Every field is
bounded by the generated decoder before the step uses it, a path is
copied once before it is parsed, sizes and offsets are added with
checked arithmetic, and a reply is taken only for a live entry of the
owner it came from, with a count no larger than asked. An owner reads
other domains' records in Erlang, by the generated binary patterns, so
a server's domain gains no C that reads another domain's bytes: the
funnel, which reads every frame of a connection there today, reads one
binary. A server can answer wrong bytes for its own files, as it can
today; it cannot complete a record sent to another owner or one it has
answered.

**Revocation.** A program's authority is its image's entry and its
table. The handler closes any open through the core, a table change
takes effect at the next resolution, and an image's entry ends at its
exit record with its gate. A domain's authority at an owner is its
grant's row: when the row goes, the owner refuses the grant's opens
from that step, and the caller's core answers `EIO` for every
description on it. Nothing is mapped into a program from a tree, so
nothing remains to unmap.

**The Fiasco gate and its labels.** A program can make Fiasco's own
IPC calls without `liberx`, so the stub's refusals protect nothing and
the file thread is written for a hostile caller
([design-fiasco.md](design-fiasco.md#message-gates)).

* *Items.* Fiasco maps a message's typed items before the receiver's
  code sees the message. The file thread's every wait goes through
  the backend's one receive, `erx_fiasco_wait`
  (`liberx/backend/fiasco/receive.h`), which closes the receive window
  first, so the kernel maps no item, whatever the caller sends. The
  `fiasco-service-receive` chokepoint, which keeps that function
  `liberx`'s only wait, covers the file thread.
* *The message.* The file thread checks the tag before the record's
  decoder runs: exactly the record's count of words and no item.
  Anything else is answered `EINVAL`.
* *A send, and a caller that left.* A program can send without
  waiting for a reply, and a thread can be ended inside its call. The
  step runs for the image the gate names, which is what that image's
  own call would do. The reply is sent with a zero timeout, so the
  file thread never waits for a caller that is not there.
* *The label.* The root makes the gate with the image's index shifted
  left by two as its label, as it makes its own gates
  ([design-fiasco.md](design-fiasco.md#the-root-service)). Fiasco puts
  the rights of the sender's capability in a label's two low bits; the
  file thread masks them and reads the rest. An image's index is
  reused only after the image's exit record, by which the kernel has
  deleted every thread that could call through its gate, so a label
  never names a later image.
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
the cap; one gate, one image entry, its opens up to `prog_fds_max`,
and 16 request slots. A domain at an owner: 16 records in flight,
those its ended images left among them; opens up to the owner's pool
for a client; and the owner's time for one record at a time. A client
that reads many files makes the block cache drop other clients' clean
blocks, and costs them a device read, never a wrong answer. On Fiasco
the owner's CPU is not charged to the client (FD31).

**Fuzz targets**, each landing with its parser:

| Target | Input | Oracle |
| --- | --- | --- |
| the record decoder, C | a program's record | no read past the record or the slot |
| the record decoder, Erlang | a record's bytes from another domain | the C decoder's answer for the same bytes |
| the step | sequences of records from two images | `erx_ramfs_core` and the description's rules; no reply that names another image's state |
| the resolver | a table, a working directory and a path | the Erlang resolver's actions |
| the reply check | owners' replies to a core's records: tags of another owner's entries, duplicates, retired generations, other operations, oversized counts | every accepted reply is within its request and completes a record sent to that owner, once |
| an owner's tables | sequences of records from two client domains, with grants made and taken back and domains ending between them | a flat model of the tree; no open of one domain reaches another's; no record passes above a grant's root |
| the directory entries `liberx` reads from its slot | a slot's bytes | as today ([design-programs.md](design-programs.md#descriptors-and-files)) |
| raw IPC at a file gate, on Fiasco, in the system-call campaign ([design-fiasco.md](design-fiasco.md#contract)) | native calls and sends that bypass `liberx` | nothing is mapped into the session; the file thread answers the next caller |

**What leaks.** A reply is written to the caller's own cell, slot and
words. Attributes and bytes come only from nodes the caller's table
reaches. An owner answers a domain only from the nodes below its
grants' roots.

## What is added and what is removed

What a maintainer must understand to follow a file call, in the code
today and in this design.

**Today, eighteen things.**

1. The program protocol's `file` and `local` frames, as terms on the
   channel, with the funnel's checks of them and owed replies.
2. The handler's part in every file call: its opens, its steps, its
   copies through the port.
3. A process for each open-file description.
4. A process for a path call.
5. `erx_path`, and the namespace table as a persistent term.
6. `erx_file_remote`: a fresh alias and a monitor for each request,
   exchanges, pipelined requests, fids drawn by the client.
7. The file protocol as 9P2000.L terms inside the machine, with its
   profile, its grammar in the funnel and its deliberate differences.
8. Fids and their owners, with a monitor from a server to each owning
   process of another domain.
9. A grant process for each client of each tree, with its checks, its
   bounds and its heap.
10. Keepers for requests that wait.
11. The `erx_fs` behaviour, in its handle form and its own-tree form.
12. `/tmp` as a grant that its own domain speaks the protocol to.
13. The calls from a grant to its volume, one for each callback.
14. The data area and its slots.
15. The session's table of mapped files and their mappers.
16. Lock tables.
17. The codec and the bridge at the edges.
18. The block cache, which keeps metadata and drops data.

**In this design, ten.**

1. The file record: one grammar for every file request, generated.
2. The file core of a runtime: callers, descriptions, namespace
   tables, the trees it holds, records in flight; one step.
3. The resolver, one function.
4. Owners: one Erlang process for a tree, serving records through
   `erx_fs`, with its grants and its clients' opens as rows.
5. The file gate, the file thread and the reply cell.
6. A record as one message between two domains.
7. The data area and its slots.
8. Lock tables, with the process's lock mark.
9. The codec and the bridge at the edges.
10. The block cache, with a data share.

The mapper is an eleventh if it is kept. Rung 5 would add record lanes
and rung 6 a serving core with its fills.

What goes is every process and every exchange that stood between a
caller and a file's owner: items 1 to 4, 6 to 10, 12 and 13, with the
Erlang resolver and the Erlang tree as shipped code, both kept as the
oracles the C is tested against. What is new is the record, the core
and the gate. A file's state has one home, its owner, and an open
file's state one home, the description in its caller's core.

What a maintainer takes on is the core's C, about 4,000 lines by an
estimate scaled from the 1,287 lines of `erx_ramfs_core.erl` and the
542 of `erx_path.erl`. It is an estimate of size, and no claim of
simplicity rests on it.

## Tests

Each passing case is paired with a seeded fault that the case must
fail on.

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| Record decoders (host, and their fuzz targets) | every operation's record decodes the same in C and in Erlang and its reply encodes back; no input reads past the record or the slot | the count's bound against the slot removed: the fuzz target reports the overrun under AddressSanitizer |
| The step against the oracle (host, property) | random sequences of records give the replies and the tree that `erx_ramfs_core` and the description's rules give | an append that writes at the description's offset: the tree differs |
| One offset (host threads, under ThreadSanitizer) | two threads read one description of a 2,000-byte file one byte at a time; every byte is read once | the offset read outside the lock: a byte is read twice, and the sanitizer reports the race |
| One offset at an owner (host, a stand-in owner that answers in any order) | the same two threads on a file of another owner; every byte is read once | a read that takes no turn: a byte is read twice |
| A shared open (programs suite) | a child started with an inherited descriptor reads from where its parent stopped; `{ a; b; } > f` holds both outputs | the share made as a copy of the description: the child reads from 0 |
| A description keeps its authority (programs suite) | `fchmod` through a descriptor opened read-only succeeds through an `rw` bind and answers `EROFS` through an `ro` bind of the same file, also after a child inherits it | the check made against the access mode |
| A directory handed to a narrower program (programs suite) | a child whose table does not reach `/tmp/a` opens `b` with `openat` from an inherited descriptor of `/tmp/a`, and cannot reach `/tmp/c` from it | the walk made over the child's own table: `b` is not found; or `..` walked: `c` is read |
| Unlink while open (host, programs suite, on `/tmp` and on `/data`) | reads go on after the unlink; the space is freed at the last close | the node freed at the unlink: a use after free, or `ESTALE` |
| A close while a record waits (host, exhaustive over the orders of a waiting read, a close by another thread and the reply) | the open's number is free at once; the read completes with its bytes; the owner's open is closed once, after it | the description freed at the close: a use after free; or the open closed before the reply: `EBADF` |
| A step that does not answer changes nothing else (host, property) | for `short`, the core before and after is equal; for `wait`, equal but for the slot, the turn and the record's entry | a `read` that advances the offset before it waits |
| A call runs once (programs suite on Fiasco, and the slot's states exhaustively on the host) | a paused program's call is ended and made again before the file thread takes it, after the step and before the reply, and while the record waits; each time an appending `write` lands once and a `read` advances the offset once | the slot's check removed: two copies of the write |
| A reply is published once (host threads, under ThreadSanitizer) | a slot driven through records N and N+1, whose completions run on two threads with the first delayed: each requester takes its own reply and bytes | the cell written after the lock: N's reply lands over N+1's; or the sequence word stored before the reply: the sanitizer reports the race |
| A reply before `wait` (programs suite, a stand-in owner) | a record answered before the file thread's `wait` reaches the caller: the caller returns the reply, once | the requester sleeping before it checks its slot: it never wakes |
| A reply is held to its request (host, two stand-in owners) | a reply with more bytes than asked, for no record in flight, with another owner's tag, a duplicate, a retired generation or another operation completes nothing | the count taken from the reply: the core copies past the data slot under AddressSanitizer; or the owner not compared: another owner's reply completes the record |
| A record outlives its caller (host, a stand-in owner) | an image ends with a `read` and an `open` in flight, a new image takes its index, and then the owner answers: nothing is written into either image's area, the open made is closed once and every entry is free | the answer routed by the image's index: the new image's cell takes the old reply |
| No owner hangs the session (programs suite, a stand-in owner that stops answering) | with one program's read waiting, another program's calls on `/tmp` and on a second owner, and the shell, stay responsive; `SIGTERM` ends the first program | a carrier that waits for the reply: the second program stops |
| An owner's end (programs suite) | every record in flight at it answers `EIO`, and so does every later call on its files | the records left waiting: the program never returns |
| A grant is its domain's (host, two client domains at one owner) | a record that names a tree the sending domain holds no grant on, or another domain's open, is refused, and no walk passes above a grant's root | the row looked up by the tree's name alone: the read succeeds |
| An owner serves a record in one message (host, F2FS's volume as the owner) | a `stat` of a three-name path sends the volume one message and makes no open; a walk that stops at a link runs nothing | the operation run after a walk that stopped: the wrong file's attributes |
| The data share (host, F2FS's volume over a stand-in device) | a block read twice reaches the device once; a write over it is read back from the cache as written; a stream of data past the data share evicts no metadata | data admitted to the metadata share: a walk after the stream reads its directory again |
| Locks end at a close (programs suite; and host, exhaustive over a `lock`, its grant and a `close` by another thread) | closing any descriptor of a locked file releases the program's locks, a `dup`'s close included, in every order | the mark set when the lock is granted: one order leaves the lock held |
| Locks across `exec` (programs suite) | a program locks, execs with the descriptor kept, and a close in the new image releases the lock | the mark left with the old image's entry |
| The image is the gate's (native suite) | a program cannot read another image's open, whatever number it sends | the image taken from a field of the record |
| Raw calls at the gate (native suite on Fiasco) | a call with a typed item, with a wrong count of words, and a send gain nothing: the session's handle table is unchanged, the next caller is answered | the window left open at the file thread's wait: the item is mapped |
| A narrowed program (programs suite) | a path that climbs above its entry, or lies outside its table, is not found | the resolver climbing at an entry's root |
| One resolver (host, differential, and its fuzz target) | the C resolver returns the Erlang resolver's actions over the path corpus | a link count that never ends: the fuzz target reports the loop |
| Erlang behaves like stock OTP (the oracle suites) | OTP's `file_SUITE` and `prim_file_SUITE` give on the core what they give on stock OTP | a `read_file_info` whose reply leaves out `mtime`: the comparison with stock OTP differs |

The measurements are `tools/erx bench posix` under HVF at one CPU and
on the board, the rows of [What each call costs](#what-each-call-costs)
on `/tmp` and on `/data`, before and after each package, with what a
recorded number must state.

## Order of work

Each package is measurable alone by the `posix` rows named, and each
that adds C or a mechanism is preceded by a throwaway change that
measures what it is expected to remove.

0. **Measure.** The lean Erlang path on `/tmp` and on `/data`
   ([The ladder](#the-ladder)); the data share as a throwaway change;
   F2FS's step profiled for a lookup, a `getattr` and a 4 KiB read
   with every block in memory; the `posix` file rows on `/data` on the
   board, split by leg, and on Linux's own F2FS on the same card; a
   create, an unlink and a 4 KiB write on `/data` under HVF, with the
   volume's step and the device's write for each; and how many of a
   program's file calls in the programs and shell suites land on the
   release slice.
1. **Rung 1.** `st_blksize` with stdio's buffer, and the request by
   names.
2. **Rung 2, F2FS keeps the data it read.** The block cache's data
   kind and its share. Erlang, the storage domain alone. Expected
   under HVF: 45 us off a 4 KiB `read`'s 155, and more on the board's
   card.
3. **Rung 3, one owner.** The record's declaration and its generated
   Erlang; `erx_fs` with grants and opens as rows, first for F2FS's
   volume, then for every tree; `erx_file_remote` as the sender of one
   record and the taker of one reply; the grant processes, the term
   profile and the fid owners go. Erlang, every domain. Expected under
   HVF: the grant's 37 us and the two calls' 36 off a `stat` on
   `/data`. F2FS's step is fixed here if package 0's profile says what
   it spends.
4. **Rung 4, the session's core.** First the gate, the record's C
   layouts, the file thread, request slots and cells, with every
   record carried to the handler as its owner, and the throwaway
   `fstat` step measured against the lean row. Then the core's
   callers, descriptions and `/tmp`'s tree. Then the resolver in C and
   `prim_file` on the core. Expected: the `/tmp` targets.
5. **Rung 5, record lanes**, on package 4's `/data` rows.
6. **Rung 6, a core that answers at a server**, on package 5's rows
   and a design of its own.
7. **Later, each after its measurement:** the release slice as a tree
   of the core; a file thread for each CPU of the run; a read that
   makes one copy; a mapping of a file's own pages, coherent between
   sessions; and buffered writes in F2FS, with a design of their own
   in [design-f2fs.md](design-f2fs.md), if package 0's write rows show
   the device's write is most of a write.

Packages 1 to 3 are Erlang, `liberx` and musl, and need nothing of
packages 4 to 6. Package 4 rests on the three decisions taken and on
nothing of erXos's kernel: it changes the backend's gate row, the
root's making of a gate and the stubs of the calls, with no patch to
Fiasco. Packages 3 and 4 do not depend on each other. Which packages a
release 0.2 waits for is an [open decision](#open-decisions).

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
  lean Erlang path, and what it costs is being measured. Its part at a
  server is this design's. In a session the one record that measures
  it puts an Erlang process on the channel at 6.7 us under HVF before
  any work, against a budget of 1.
* **9P2000.L kept as the protocol inside the machine.** A 9P client or
  server from outside meets the machine at a bridge either way, since
  the term form is not 9P's bytes. Inside, the protocol's handles cost
  a walk and a clunk around every path call, its owners a monitor
  between domains for each process that holds a fid, and its terms a
  grammar checked on both sides.
* **A process for each grant**, as the code has. It gives each client a
  heap and a fault of its own, at one hop for every request and a
  second copy of the opens' state beside the tree's. The owner's rows
  bound what a client can hold by count, and a record that fails a
  check reaches no callback.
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
  is the fix the [watch list](todo-performance.md) names for the
  copies, with a mapping of a file's own pages.
* **A second resolver in C for programs only.** Two implementations of
  one decision.

## Decisions taken

1. **`/tmp`'s tree is in the file core**, with `erx_ramfs_core` kept
   as the test oracle ([design-tmp.md](design-tmp.md#where-tmp-runs)).
2. **Path resolution has one C17 implementation that Erlang calls**,
   with the namespace table held by the core
   ([design-files.md](design-files.md#resolving-a-path)).
3. **The Fiasco backend carries a message through a gate for a file
   thread**: `erx_ipc_call` and `erx_ipc_reply_wait`, for words only
   ([design-fiasco.md](design-fiasco.md#message-gates)).
4. **F2FS keeps the data it read**, in its block cache within a data
   share ([design-storage.md](design-storage.md#the-metadata-cache)).
   It reverses "metadata only" on the measured device read at every
   read call.
5. **No held callers, no gate between two domains, no program at a
   server, no buffered writes in this design and no F2FS in C**, each
   for the reason [Alternatives considered](#alternatives-considered)
   gives.

The first three stand on [The ladder](#the-ladder)'s table and are
checked again against the lean record. This design makes none of them
unnecessary.

## Open decisions

1. **The budget.** Recommended: 10 us on the board for a small call
   on a file the session holds and 30 us for one another domain holds
   ([The budget](#the-budget)). At those figures the estimates say
   the session's core is needed, which is decided, and that `/data`
   needs rungs 5 and 6: record lanes, and C that reads other domains'
   records in the storage domain. At ten times those figures, 100 and
   300 us, `/data` is met at rung 5 with F2FS's step made cheap and no
   C at a server; a `stat` on `/data` is then about 110 us on the
   board, 60 times Linux's, where rung 6's target is 13 us, 7.5 times.
   At that budget the two lean rows that are measured on `/tmp`, 6.7
   and 8.8 us under HVF, are inside the session's figure as well, so
   the session's core would rest on the three decisions taken and on
   the gain itself, and not on the budget. Every `/data` figure is an
   estimate until the lean record and package 3 are measured, so the
   budget is set first and rungs 5 and 6 are decided on those
   measurements.
2. **What release 0.2 waits for.** Recommended: packages 1 and 2,
   which are Erlang, small and take the two legs measured alone, a
   fid's life and the device read at every read; and package 3 if it
   is done in time. Package 4 follows the release: it is the largest
   gain on `/tmp`, 168 to 403 us a call on the board against targets
   of 2.5 to 5, and it is about 4,000 lines of C in every session, a
   new row of the Fiasco backend and the fuzz targets of
   [Security](#security).
3. **A writable shared mapping of a file.** Recommended: refuse it
   with `ENODEV` until a mapping can be of the file's own pages, the
   file-backed object of [todo-kernel.md](todo-kernel.md), and cut the
   mapper, the session's table of mapped files and the change of owner
   for a mapped file ([Mapped files](#mapped-files)). It saves three
   concepts and a copy of every mapped page, and no call's time. What
   relies on it: LMDB, SQLite with `mmap_size` set and Berkeley DB's
   regions; they see the error at `mmap` and fall back to `read` and
   `write` where they can. A private mapping and a read-only shared
   one are not affected. On Fiasco the mapper cannot write back
   either way: the call that reports the pages stored to,
   `erx_mem_dirty`, answers `ERX_ENOTSUP` there (FD9).
4. **The statements of [design-files.md](design-files.md) this design
   replaces**: "the file protocol is 9P2000.L, exactly" inside the
   machine, a process for each grant, and a fid's owner. Each is given
   up for the reason [The problem](#the-problem) measures, and the
   edges keep 9P2000.L.

## What changes in the owning documents

| Document | What changes |
| --- | --- |
| [design-files.md](design-files.md): the file protocol, fid owners, pipelined requests, operands by names, the codec | inside the machine a request is a record ([The file record](#the-file-record)); the 9P2000.L sections describe the bridge and its codec at the edges; fids, their owners and F10 go, and an open is a row of its owner |
| [design-files.md](design-files.md#serving-the-erx_fs-behaviour): serving, who a grant is for, bounds, waiting requests | an owner is one process for a tree; a grant, an open and a record in flight are its rows; F1 and F4 are stated on rows; a keeper is the owner answering later |
| [design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote), [design-files.md](design-files.md#native-clients-liberxs-file-client), [design-files.md](design-files.md#resolving-a-path) | both clients are callers of the runtime's core; `erx_file_remote` sends one record and takes one reply; the resolver is the core's |
| [design-programs.md](design-programs.md): the handler, the channel, the program protocol, descriptors and files, performance | the handler holds no file state and carries a record without reading it; the `file` and `local` cases leave the channel; a description is a row of the core |
| [design-tmp.md](design-tmp.md) | the tree is the core's; `erx_ramfs` is the owner process for a grant on it and calls the core; the grant's heap bound, T1 and T6 go |
| [design-f2fs.md](design-f2fs.md#the-interface), [design-f2fs.md](design-f2fs.md#one-process-owns-a-volume) | the volume is its tree's owner and serves records; `erx_f2fs`'s callback module and its call for each callback go |
| [design-storage.md](design-storage.md#the-metadata-cache), [design-drives.md](design-drives.md) | the data share, stated there with this design; the FAT volume as an owner |
| [design-runtime.md](design-runtime.md#files), [design-fiasco.md](design-fiasco.md#message-gates), [design-abi.md](design-abi.md#program-protocol) | the core, the file thread and the gate, stated there with this design; `abi/protocols/file.txt` and its generator |
| [design-domains.md](design-domains.md#connections), [design-system.md](design-system.md#the-domain-library) | nothing before rung 5; record lanes then |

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
  `bench-investigations/2026-12-05-blksize/`. The lean Erlang path's
  record is `bench-investigations/2026-12-06-lean-erlang/` and the
  data share's `bench-investigations/2026-12-06-f2fs-data-cache/`;
  neither is in that commit.
* FreeBSD, `lib/libc/stdio/makebuf.c` at commit
  `95719d8a895bf8170851e9844d9b4092b1d2b6fe` of `freebsd-src`,
  SHA-256
  `8fc755b778bcc603ab0a6f3057d7d0cf48dc98a7995b9aff277da02c856a7a25`,
  kept in `~/erxos-ref/sources/file-requests-2026-12-05/`.
* QNX SDP 8.0, System Architecture: "File descriptor namespace"
  (`proc_File_descriptor.html`, SHA-256
  `fb1955c314de1dcd2e096c0d6b2ef38d9a564795eccbcd7e8442e4c54ce0d3ed`)
  and "Open control blocks" (`proc_OCBs.html`, SHA-256
  `62bbf755c40b29e97f9ae5556f553869389cd2148cde90aec0274a76f760d09d`),
  from `www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.sys_arch/topic/`,
  kept in `~/erxos-ref/specs/papers/file-requests-2026-12-05/`.
