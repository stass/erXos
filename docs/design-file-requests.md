# File requests: a file call answered from memory, at every file server

A native program's file call is a request to its session
([design-programs.md](design-programs.md#descriptors-and-files),
[design-files.md](design-files.md#native-clients-liberxs-file-client)).
This document designs what that request is, who answers it and from
what, for every file server: the trees a session serves itself, such as
`/tmp`, and the trees another domain serves, such as `/data` on F2FS.
The aim is that a `stat`, an `open`, a `read`, a `write` or a `close` of
a file whose names, attributes and bytes are in memory costs a few
protected calls and wakes and the copies of its bytes, with no Erlang
process on its path, at whichever server holds the file. It states what
each common call costs today, the least it could cost and a target, on
QEMU under HVF and on the Raspberry Pi 4, and it keeps POSIX's behaviour
and the authority rules of the two documents above, which own
descriptors, the file protocol and the namespace. `/tmp`'s tree is
[design-tmp.md](design-tmp.md)'s, F2FS is
[design-f2fs.md](design-f2fs.md)'s, connections are
[design-domains.md](design-domains.md#connections)'s and the kernel
interface on Fiasco is [design-fiasco.md](design-fiasco.md)'s. How other
systems make these calls cheap is surveyed in
[research-fast-file-path.md](research-fast-file-path.md).

Three parts of the design are [decided](#decisions-taken) and are
stated in their owning documents: `/tmp`'s tree in a C file core, one
C17 path resolver that Erlang calls, and a message through a gate on
Fiasco for a session's file thread. Seven are
[open decisions](#open-decisions); until each is taken the owning
document stands as written, and
[What changes in the owning documents](#what-changes-in-the-owning-documents)
lists the edits each brings.

Decisions every reader of this document needs:

* **A file call is one fixed record, sent one way.** The calling thread
  makes one kernel IPC call through its image's **file gate** to its
  session's **file thread**. The request and its reply are fixed binary
  layouts; the `file` and `local` cases leave the program protocol's
  term grammar ([The file record](#the-file-record),
  [The file gate and the file thread](#the-file-gate-and-the-file-thread)).
* **A file core answers it from memory.** Every runtime that runs
  programs or serves a tree has one **file core**, C17, whose **step**
  takes a record and never waits. It answers at once from what it
  holds, or the record **waits**: **held** by the core until what it
  lacks arrives, or **asked** of Erlang
  ([The file core](#the-file-core), [Waiting](#waiting)).
* **One architecture, three kinds of tree.** A **memory tree** is held
  whole by its core: `/tmp`. A **stored tree** has an Erlang file
  system behind its core, its **keeper**, which fills the core with the
  names, attributes and pages it reads and makes every change itself:
  F2FS, FAT, EROFS. A **live tree** is Erlang's alone, and every record
  on it is asked. `/tmp` is the case in which nothing is behind the
  core ([Trees](#trees)).
* **A program reaches only its session.** For a file another domain
  serves, the session's core passes the record to that domain's core
  over **record lanes** of the connection the two domains share, and a
  server sees a session, never a program
  ([Between two cores](#between-two-cores)).
* **The file systems stay Erlang.** What is C is the one core in front
  of all of them. F2FS's transactions, its allocator, its checkpoints
  and its recovery are not moved
  ([A stored tree and its file system](#a-stored-tree-and-its-file-system)).
* **No copy away from the owner.** A name, an attribute or a page is
  kept in memory only in the core of the domain that serves its tree,
  which every change to the tree passes. So nothing is invalidated
  across domains, and no program or session holds an answer of its own.
* **A waiting record ends once.** It is an entry of the table of what
  it waits for, not of the image or lane that sent it. Its keeper's
  answer or its keeper's end ends it; an image's end only detaches it,
  and a change a server made is never sent again
  ([How a waiting record ends](#how-a-waiting-record-ends)).
* **Authority does not move.** A path is resolved over the program's
  own table at every call, an open number is looked up in the calling
  image's own table, a description keeps the rights it was opened
  through, and the image is named by the gate the call came through,
  never by the record ([Security](#security)).

## The problem

On a Raspberry Pi 4 a `stat` of a file in `/tmp` takes 379 us where
Linux on the same board takes 1.7 us, and a copy of 16 MiB takes 291 ms
where Linux takes 27 ms. A file on `/data` costs 2.5 to 16 times what
the same call costs on `/tmp`. A command that looks at a few hundred
files is visibly slow.

### The measurements

Every record below is in the history repository, `~/erxos-history`, at
commit `4a3ea6d`.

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
By the same inference, at ten times HVF, one hop through an Erlang
process is about 30 us on the board, fifteen times a whole Linux
`read`. So a call that is to
land near Linux's has no Erlang process on its path, in the session or
at the server.

### The least a call needs

A file call needs one entry into whatever protects the file from the
caller, the lookup, and one copy of its bytes. Linux pays a system call
and a copy between its page cache and the caller. erXos's programs are
protected from their session by a space, so for a file the session
holds the least is one call to a thread of the session and one copy:
for the call, 0.25 us under HVF and 1.61 us on the board, if it costs
what the root service's null call, the nearest call measured, costs.
A file another
domain holds is behind a second protection boundary, so its least is
two crossings, each a call or a pair of wakes.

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

Two smaller facts cost programs requests they need not make. `fstat`
reports `st_blksize` 0 (`liberx/program/file.h`: "the protocol carries
neither"), and musl gives every stream a buffer of `BUFSIZ`, 1,024
bytes (`musl/include/stdio.h`, `musl/src/stdio/__fdopen.c`), so a pass
over a 16 MiB file with `getc` or `getline` is 16,384 read requests.

## The construction

A program's file request is a fixed **record**, sent by one kernel IPC
call to the session's **file thread**. The thread **steps** the
session's **file core**, which answers at once from what it holds or
lets the record **wait**. A core holds its runtime's programs' opens on
one side and the trees its domain serves on the other. For a tree
another domain serves, the session's core passes the record to that
domain's core over the **record lanes** of their connection. A core
that serves a stored tree is filled by the Erlang file system behind
it.

```text
 program (a sub-space)      session (ERTS)                 storage domain (ERTS)
 +-----------------+ call  +------------------------+     +------------------------+
 | read(fd,buf,n)  |------>| file thread:           |     | file thread:           |
 | liberx: one     |<------|  wait, step, reply     |     |  take a bell, step,    |
 |  record         | reply |       |                |     |  answer in the lane    |
 |                 |       | file core (one lock)   |     | file core (one lock)   |
 | on `wait`: the  |       |  program side: images, |     |  tree side: /data's    |
 |  reply comes in |       |   opens, descriptions, | rec |   names, attributes,   |
 |  the request's  |       |   the resolver         |lanes|   pages; the session's |
 |  reply cell     |       |  tree side: /tmp's     |<===>|   fids                 |
 +-----------------+       |   nodes and pages      |bells| ^ fills, settles       |
    ^ data area:           |       |                |     | v needs, applies       |
    | 64 KiB slots and     | asked: the handler,    |     | F2FS volume (Erlang):  |
    +-- reply cells,       |  live trees, locks,    |     |  transactions, the     |
        mapped by both     |  mappers (Erlang)      |     |  allocator, the device |
                           +------------------------+     +------------------------+
```

`/tmp` is the left half alone: the session's core holds both sides, so
the description names a node and the step answers.

### The file record

A request record holds an operation from a closed set, the caller's
request slot and a sequence number, and the operation's arguments as
plain fields: an open number, an offset, a count, flags, a mode, a
data slot and the lengths of at most two paths. A path's bytes and a
write's bytes lie in the caller's data slot, as a write's bytes do
today; a record holds no address. A reply record holds a status, which
is 0, an errno or `wait`, one value (a count, an open number or an
offset), and for `getattr` and `stat` the attributes as one fixed
layout with a mask of the fields the server gave, where the term
grammar has a map of fourteen optional keys. A read's bytes, a
directory's entries and a link's text come back in the data slot.

The operations are a program's file operations. They are the ones the
program protocol has as `file` and `local` cases (`lopen`, `lcreate`,
`read`, `write`, `pread`, `pwrite`, `getattr`, `clunk`, `close`,
`readdir`, `mkdir`, `unlinkat`, `renameat`, `stat`, `access`, `chmod`,
`truncate`, `fsync`, `ftruncate`, `fchmod` and `seek`) and the ones
[design-files.md](design-files.md#native-clients-liberxs-file-client)
gives a program that the grammar does not carry yet: links, `statfs`,
extended attributes, the times, the working directory, and `lock` and
`getlock` for record locks. The records replace those cases, and the
term grammar keeps every other request of a program.

The two layouts are fixed binary layouts of `abi/erx_abi.txt`. The
operation set stays where the program protocol declares its file
operations, `abi/protocols/prog.txt`, each operation marked with what
it touches: an open, a path, a file's bytes, its size, its names. The
generator derives the C structures and their offsets, the decoder with
its bounds (the operation, each slot against the program's slots, a
count against 65,536, a path's length against `prog_path_max` and the
slot), the builder of the request term the handler takes for an asked
record, the encoder of the reply the handler gives, and, from the
marks, which operations a rule below covers. So one declaration is the
grammar on both sides, and no hand-written decoder reads a record.

A record is read once. The kernel copies its words out of the caller's
UTCB into the file thread's. A path is copied out of the slot once,
before anything looks at it, and resolved from the copy, so a program
cannot change a path between its check and its use. A write's bytes
are not interpreted, so a program that rewrites its slot during the
call changes only what its own file receives.

### The file core

The file core, `erx_file_core`, is C17 with no kernel call, no global
state and no wait: it builds for the host and is tested and fuzzed
there. A runtime that runs programs or serves a tree has one, under
one lock. It has two sides, and a runtime uses the sides it needs.

**The program side** holds what a session keeps for its programs:

* **images.** For each program image: its open table, from open
  numbers to descriptions; its narrowed namespace table and working
  directory; its user and group; where the session maps its data area
  and how many slots it has; the state of each of its 16 request
  slots; and its process's lock mark
  ([Record locks](#record-locks)). The port driver makes an image's
  entry when it makes the image's channel and ends it at the image's
  exit record, so an entry lives exactly as long as its image.
* **descriptions.** POSIX's open-file descriptions and QNX's open
  control blocks ([Descriptions](#descriptions)).
* **files.** One entry for each file the session's programs hold open,
  keyed by the server's domain, the tree and the file's qid path, as
  [design-files.md](design-files.md#shared-mappings)'s file table is:
  its count of opens, and whether a mapper holds it
  ([Mapped files](#mapped-files)).
* **the resolver.** [Resolving a path](design-files.md#resolving-a-path)
  as one C17 function over a table, a working directory and a path
  ([One resolver](#one-resolver)).

**The tree side** holds the trees the runtime's domain serves:

* **trees.** For each tree its nodes: a node's kind, its attributes,
  its entries or its pages or its link text, and the count of what
  holds it ([Trees](#trees)).
* **fids.** For each grant another domain holds on one of the trees,
  the fids that domain's core drew: each a node, an access mode and an
  append flag ([Between two cores](#between-two-cores)).

A node, an entry, a description and a fid are cut from pages, and a
file's chunk is one page. The core keeps a reserve of pages. A step
that needs more than the reserve holds returns `short` with the count
and has changed nothing; its caller takes the pages from the domain's
private memory outside the lock, hands them to the core and runs the
step again, and whole pages a step frees leave by the caller the same
way. So a step never calls the kernel and never stops half-way for
want of memory.

A step takes a record from a client, an image for a program's record
and a client domain's lane for a server record, with the time as an
argument. `erx_file_step(core, client, record, now)` decodes the
record, runs it and returns one of three answers:

| Answer | Meaning | What has changed |
| --- | --- | --- |
| a reply | the record is answered | what the operation changes |
| `wait` | the record is held or asked ([Waiting](#waiting)) | the request slot, the turn of the description it uses, and the record's entry in the table of what it waits for |
| `short` | the reserve lacks pages | nothing |

A step writes memory and makes no kernel call and sends no message.
The memory it writes is its own, its record lanes, and the data areas
of its images: a record's bytes into its data slot and a reply into
its reply cell. Beside its answer it returns what its caller must do:
the doorbells and bells to ring, the ports to trigger, the needs and
releases to send a keeper, and the pages to fetch or return. Its
caller does these after the lock is let go. A wake announces only what
the step already wrote, so one that comes late or twice makes its
receiver look again and find it; a message to a keeper carries what
the step decided, so one that comes late is still right. A step
finishes within a bound set by the record: a copy of at most 64 KiB, a
lookup that is logarithmic in a directory's entries for each of a
path's names, and the three steps
[design-tmp.md](design-tmp.md#concurrency) lists that grow with what
is stored (a truncation, a rename of a directory, the freeing of a
node). Every decision of the step is the core's own state, so two
steps never need each other's order arranged by a caller: the lock
orders them.

### The file gate and the file thread

A runtime with a file core has one **file thread**, a worker that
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
file thread never waits for anything but its next caller and the bells
bound to it: a record it cannot answer at once gets the reply `wait`,
and the thread goes on.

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

A record the step cannot answer at once waits in its request slot. It
waits one of two ways: **held**, for something the core will be given,
or **asked**, of Erlang, which serves it.

| | Held | Asked |
| --- | --- | --- |
| What the record needs | something the core lacks that will arrive: the answer of the core that serves the file, or a name, an attribute, a page or a change from the file system behind the tree | something that is Erlang's: a file of a live tree, a terminal, a socket, a record lock, a file a mapper holds |
| Who keeps it | the core: an entry of a lane's table of records in flight, or of a tree's table of the records its keeper has ([How a waiting record ends](#how-a-waiting-record-ends)) | the image's handler; the core keeps the slot |
| How it reaches its keeper | the step writes it into the server's record lane, or names its need to the file system ([A stored tree and its file system](#a-stored-tree-and-its-file-system)) | the file thread triggers the image's port, as the gate worker does for an exit record ([design-runtime.md](design-runtime.md#programs-as-ports)); the port's input task takes the image's asked records from the core, builds each request term by generated code and gives it to the handler |
| Who completes it | the step that takes the lane's reply, or the keeper's fill or settle | the handler, through the port driver, whose call is a step |
| How long it may wait | as long as a medium takes; it carries no deadline, as a request to a file server carries none ([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)) | as long as the event takes |

To `liberx` both are one thing. The gate's reply is `wait`, and the
thread waits for its request slot's reply in a **closed** wait, as for
every request in flight: the file call's one send records the request
as the thread's obligation (`erx_op_hold`) before its gate call and
lets go of it once the reply is taken, so while the record waits no
handler runs on the thread, no `siglongjmp` leaves the call and an
`exec` waits for it ([design-programs.md](design-programs.md#invariants),
P6, P7 and P12; "Interrupted calls" in
[Signals in liberx](design-programs.md#signals-in-liberx)). A signal
whose action ends the program ends it at once; a caught one waits for
the reply, so a file record is no more interruptible than a Linux read
of a regular file. The wait sleeps on the thread's wake word with the
value it read before checking its slot (P6), so a reply that arrived
before the gate's `wait` reached the thread is taken at its first
check.

**The reply cell.** A program's data area has, before its slots, one
page of **reply cells**, one for each request slot. A cell holds a
reply record and, last, a **sequence word**. A cell cannot be full and
has no order to keep, so a record's reply is never owed and never
waits for room in a lane. The inbound lane carries no file reply. The
session alone decides from its own record of a slot; it never reads a
cell, which the program can write.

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
number marks it answered and wakes its requester. The acquire makes the
reply and the bytes written before the word visible to the executor and
the requester. The requester copies its reply and its bytes out, and
only then frees the slot for the next call, whose number is one higher,
so a cell that still holds the last number is never taken for the next
record's reply. Three facts make a late or repeated event harmless:

* every write into an image's data area is made inside a step under the
  lock, so the cells of one slot are written in the order of their
  records, and no write is left to a caller that could run after a
  later record's;
* the step that ends an image's entry runs before the port driver
  unmaps the image's data area from the session, so no step writes into
  an area that is gone or given to another image
  ([How a waiting record ends](#how-a-waiting-record-ends));
* a doorbell carries nothing: one rung late or twice makes the executor
  look again and find what the steps wrote.

**A request slot's states.** The core keeps, for each of an image's 16
request slots ([design-programs.md](design-programs.md#the-channel):
"16 requests in flight, one per reply slot"), the sequence number of
its last record and one of three states. `liberx` raises the number
for every file record it sends on a slot.

| State | A record with the same number | A record with the next number | The keeper completes |
| --- | --- | --- | --- |
| `kept`: answered, the reply kept | the kept reply; nothing runs | it runs; the kept reply is dropped | cannot happen |
| `held` or `asked`: waiting | `wait`; nothing runs | `EINVAL`; a slot has one request | the reply is written to the cell and kept; the slot is `kept` |
| no record yet | cannot happen | it runs | cannot happen |

A record with any other number is `EINVAL`. Only equality with the
last number and its successor is compared, modulo 2^32, so a counter
that wraps changes nothing. A waiting record's data slot stays the
request's until `liberx` has taken its reply: a read's bytes are
written into it before the cell, and a record sent again with the same
number is answered from the kept reply without the slot being written
again.

So a call runs once. The case that needs it is a call the kernel ends
before its reply: on Fiasco a pause of the program's space ends a
blocked call with a cancel status, and `liberx`'s stub makes the call
again after the resume ([design-fiasco.md](design-fiasco.md), "The
pause"). If the file thread had taken the first call, the second finds
the slot `kept` or waiting and runs nothing, so a `write` at the
description's offset lands once and a `read` advances it once.

### Descriptions

An `open` makes one **description**, held in the program side of the
session's core. It is the one home of an open file's state, for a file
of any tree a core holds or reaches:

| Field | What it is |
| --- | --- |
| the file | a node of a tree this core holds, or a fid at the core that serves the file, with the file's entry in the session's file table |
| the offset | one for every open that shares the description |
| the status flags | `O_APPEND` and `O_NONBLOCK` |
| the access mode | fixed at the open, checked at every read and write |
| **the authority** | the rights (`ro`, `rw` or `rx`) of the namespace entry and the grant the open's path resolved through, and for a directory its place below that entry's root |
| the lock generation | its tree's, at the open, for a tree this core holds ([Record locks](#record-locks)) |
| the shares | the count of opens, in any image, that name it |
| **the turn** | whether a waiting record is using the offset, and the count of waiting records that name the description |

The authority is fixed at the open and is not the access mode. An
`fchmod`, an `ftruncate`, a change of times or of an extended
attribute through a description needs `rw` in its authority, whatever
mode it was opened with, and answers `EROFS` otherwise, as
`erx_file_remote`'s `set_open` answers through a grant that takes no
write. An `openat` from a directory's description walks plain names
below its node with its authority, so a directory handed to a program
whose own table is narrower reaches what it reached for the program
that opened it and nothing above it
([design-files.md](design-files.md#narrowing-for-a-program)). A `dup`
costs no request. A spawn, a fork and a passed descriptor add a share
to the same description, so the authority travels with it and is
never copied or recomputed.

A record that reads or moves the offset and must wait takes the
description's **turn** in the step that answers `wait`. While the turn
is taken, every later record that uses the offset waits behind it in
the order it arrived, and the turn passes on when the record
completes. A positioned read or write takes no turn. A waiting record
counts on its description, and a description lives while a share or a
waiting record names it. So a `close` sent while another thread's
record waits removes the open at once and frees nothing the waiting
record uses; the description, and with it the node or the fid, ends
when the last waiting record completes.

A description of a terminal, a socket, or a file of a live tree is a
process of the session, as it is today
([design-programs.md](design-programs.md#descriptors-and-files)), and
the image's open table marks its number `asked`. The core gives out
every open number, so a number names one thing. `erx_file_description`
owns which home a description has; it is fixed at the open and no
pass, spawn or fork moves it.

### Trees

A tree is a set of nodes with one server. The core serves three kinds,
and they differ only in what stands behind the nodes.

| Kind | What the core holds | Behind it | A step that lacks something |
| --- | --- | --- | --- |
| **memory** | every name, attribute and page; it is the only copy | nothing | never happens |
| **stored** | the names, attributes and pages its file system has filled or its clients have written, within the tree's share of memory | an Erlang file system on a medium only it writes: F2FS, FAT, EROFS | the record is held and the file system fills or applies |
| **live** | nothing | an `erx_fs` module whose files change without a request: `/proc`, `/dev`, `/svc/NAME`, a session's export, a 9P bridge | every record is asked |

The read side of a step is one implementation for a memory tree and a
stored tree: a lookup of a name in a directory's entries, the
attributes of a node, a copy out of a node's pages, a listing. The
change side differs. A memory tree's changes are the core's own, with
the charges and the cap of [design-tmp.md](design-tmp.md#data-model).
A stored tree's changes are its file system's
([A stored tree and its file system](#a-stored-tree-and-its-file-system)).

`/tmp` is a memory tree in its session's core. With the tree there it
has one owner for programs and for Erlang:

* **Programs** reach it through the step.
* **The runtime's own Erlang** reaches it as it reaches the release
  slice: `prim_file` resolves the path and calls the NIF, one call
  for an operation, with an open file held as a description of the
  core. `/tmp` is a local provider of its own domain, and no request
  to it is a message.
* **Other domains** that hold a grant on the tree are served by the
  grant, `erx_fs_grant` with `erx_ramfs` as its callback module
  ([design-files.md](design-files.md#serving-the-erx_fs-behaviour)),
  whose callbacks call the same core. A fid of the grant holds its
  node as a description does.

`erx_ramfs_core`, the tree's pure Erlang step, stays in the tree as
the oracle the core is tested against, and ships in no image.

A stored tree is in the core of the domain that serves it, the storage
domain for `/data`. A session that serves a stored tree itself, as a
runtime reads its own release slice and the EROFS images it mounts
([design-files.md](design-files.md#namespaces)), holds that tree in
its own core, a later package ([Order of work](#order-of-work)).

### Between two cores

A session's core reaches a tree another domain serves through the
connection the two domains share. Beside its two lanes, a connection
between a file server and a client of it has two **record lanes**, one
in each direction, with a **payload area** of 16 slots of 64 KiB,
which the system domain makes with the connection and charges to its
budget, as it makes a display client's pixel area
([design-domains.md](design-domains.md#connections)). A record lane
has every lane's layout and wake handshake. Its bell is bound to the
consuming runtime's file thread, by that runtime, so a record wakes
the file thread and no scheduler.

A record lane carries **server records**: requests of the file
protocol as fixed layouts, the third encoding of the operations
`abi/protocols/9p.txt` declares, beside the terms inside the machine
and 9P2000.L's bytes at the edges
([design-files.md](design-files.md#the-file-protocol)), generated from
that file for the operations it marks. A server record names what a
term request names:

* **the grant**, by its pid's numbers. The server's core finds the
  grant among those its Erlang registered for the lane's client
  domain and no other, so holding a path is holding a pid here as on
  the connection (F1 of
  [design-files.md](design-files.md#invariants));
* **a fid** of that grant, drawn by the client's core from a range of
  the client domain's fid numbers that its Erlang never draws from,
  or the grant's root;
* **names**, at most 16 plain ones, walked from the fid as
  [Operands by names](design-files.md#operands-by-names) walks them;
* the operation's own fields;
* a **tag**: the index and generation of the record's entry in the
  session's table of records in flight on that lane, whose index is
  also the record's payload slot for a read's or a write's bytes
  ([How a waiting record ends](#how-a-waiting-record-ends)).

The session's core builds a server record from a program's record in
the step: the resolver gives the entry, whose grant and root names
start the walk, or the description gives the fid and its offset. The
step takes an entry of the lane's table, writes the record into the
lane and answers the program `wait`: the record is held. The file
thread rings the server's bell if the lane's handshake asks for it.
The server's file thread takes the bell; a step copies each record
out of the lane once, runs it on the core's tree side with the
grant's rights, and writes the reply, which carries the record's tag
and operation, into the other lane. The session's file thread takes
that bell, and a step finishes each record in its own core (an open's
description, a read's bytes copied from the payload slot into the
program's data slot, the offset advanced by the count the server gave,
the turn passed on), publishes its reply in its reply cell and frees
the lane's entry.

The session's core also sends records of its own, whose entries have
no destination: the `clunk` of a fid whose description has ended. A
`close` on a file of another domain is so answered at once, and the
clunk follows it on the lane.

Offsets live with the client, as in 9P2000.L: a server record's read
and write name their offset, a fid opened for appending writes at the
file's end whatever offset it is sent, and a write's reply carries the
offset its bytes landed at
([design-files.md](design-files.md#open-files-and-offsets)). The
description's turn orders the records that share an offset. So an
`lseek` with `SEEK_SET` or `SEEK_CUR` is answered by the session's
step on any tree; only `SEEK_END`, which needs the file's size, is
sent to the server.

The server answers a record at once when its tree side holds what the
record needs. When it does not, the record is held at the server too,
until the file system has filled or applied what it names, and the
server's reply comes then. A lane holds at most 16 records in flight,
one for each entry of its table; a session's seventeenth waits in the
session's core for an entry, a program's within its image's request
slots and a clunk with the fid it ends.

No thread of a session ever waits for a server. The step writes into
the lane and the file thread goes on, and what a server has not
answered is a held record and nothing more.

The runtime's own Erlang keeps `erx_file_remote` and the term protocol
for a file of another domain. Moving it onto the core's lanes, which
would leave the term protocol to live trees, is a later package.

### A stored tree and its file system

A stored tree's core is a cache with one rule that makes it exact:
**every change to the tree is its file system's, and the file system
reports each change to the core in one step before it answers whoever
asked for it.** A program's record arrives at the core by a lane, and a
change it asks for goes from the core to the file system. An Erlang
client's request arrives at the tree's grant, whose callbacks call the
file system as they do today. The file system writes its medium alone
([design-f2fs.md](design-f2fs.md#one-process-owns-a-volume)). So a
name, an attribute or a page the core holds is the tree's own, and the
core needs no validity time and no invalidation, where FreeBSD's
`fusefs` needs both.

The file system is the tree's **keeper**, as a waiting request of the
file protocol has a keeper that answers it once
([design-files.md](design-files.md#serving-the-erx_fs-behaviour),
"Waiting requests"): one Erlang process, for F2FS the volume's
process. The core and the keeper speak through a NIF, `erx_file_tree`,
and two messages: the core's needs, below, and its releases of the
holds the keeper places for it.

| The core lacks | It holds the record and sends the keeper | The keeper answers by |
| --- | --- | --- |
| a directory's entry for a name, or a page of its listing | `{erx_file_need, Tree, Entry, {names, Node, Name or Cookie}}` | `fill_names`, with the entries it read or that the name is absent |
| a node's attributes | `{.., {attributes, Node}}` | `fill_node` |
| pages of a file | `{.., {pages, Node, First, Count}}` | `fill_pages`, each page copied once from the bytes the device read into |
| a change: a write, a create, an unlink, a rename, a link, a `setattr`, a truncation, an `fsync` | `{.., {apply, Record}}` | making the change in its own transaction, then one `settle` that carries what changed and the record's reply |

`Entry` names the record's entry in the tree's table of records its
keeper has, by index and generation
([How a waiting record ends](#how-a-waiting-record-ends)). After a fill
the file thread steps the held record again; it answers or names its
next need. A `settle` completes it. A keeper that fills nothing makes
every record an `apply`, which is one message to the process that owns
the volume and no other Erlang on the path: no grant process, no fid
monitor, no call and reply between two processes of the server.

**One order.** The keeper is the only writer of what the core holds
for its tree, and it writes from its one process, one NIF call at a
time, each call one step under the core's lock. A fill is made from
the keeper's state at the moment of the call. A settle carries the
whole of one transaction's change, the names it removed and added, the
nodes' new attributes and the range of pages a write overwrote or a
truncation removed, which the step drops, with the record's reply if
a record asked for the change. The keeper reads the device for a fill within
its handling of the need and takes no other message before its call,
as F2FS's volume already waits for its window's answers inside a
request (`erx_f2fs_volume.erl`, `read_blocks`). So:

* what the core holds is always a state the keeper had, taken in the
  keeper's order, and no fill can carry a state older than a settle
  the core already took, so none has to be rejected;
* a file's size is the keeper's, as its last fill or settle reported
  it, and the core never sets one;
* a rename changes both names in the one step that takes its settle,
  so every record sees the old name or the new and never neither;
* an append, a truncation and a fill of one file meet only in the
  keeper's process, which orders them, and the core sees each whole.

The core's own only change to a stored tree is a drop, of pages and of
nodes nothing holds, which the next need fills again.

**What the keeper holds for the core.** The core is one holder of the
file system's holds ([design-f2fs.md](design-f2fs.md#the-interface),
"Holds"), as a grant is: every node resident in the core is held, once,
from the fill or settle that made it resident until the step that drops
it. A fill or a settle returns the nodes it made resident, and the
keeper places a hold for each before it takes another message; since
only the keeper's own process frees an inode, by reap steps between its
messages, no node the core has made resident can be freed before its
hold is placed. A step
that drops nodes returns them, and its caller sends the keeper one
`{erx_file_release, Tree, Nodes}`, which releases a hold for each.
Holds are counted, so a release that reaches the keeper after a later
fill of the same node takes only its own. The core drops a node only
when no fid, description or waiting record holds it, and then either
when its share needs the room or at once when no name reaches it, its
link count as the keeper last reported it being 0. So a file unlinked
while open stays an orphan inode at the volume while the core holds it:
its pages can be dropped and filled again from the orphan, each
checkpoint lists it among the orphans, and the volume frees it by its
reap after the release that follows the last close, as after a grant's
last hold.

**What is resident.** A node is resident with its attributes. A
directory holds the entries filled so far, an entry for a name known
to be absent among them, and a mark once its whole listing is filled,
after which a name it lacks is absent without a question. A file holds
the pages filled. The tree has a **share**, a byte bound its server
sets from its own budget. When the share is full the core drops pages,
and nodes nothing holds, least recently used first; nothing the core
holds for a stored tree is dirty, so a drop loses nothing. `/tmp` is
the same structure with no keeper, every directory marked whole,
nothing dropped and the cap as its bound.

**Why a file's data is kept at its server.**
[design-storage.md](design-storage.md#the-metadata-cache) keeps
metadata only, for two reasons: a data cache at the server "would save
a device read but not the round trip between domains", and it "would
hold a second copy of every page a client maps". The measurements
answer the first: of a 4 KiB `read`'s 138 us on `/data` under HVF the
device read is 45.6 and the connection 17.8, and the record lanes would
take the round trip to about 1 us, an estimate
([What each call costs](#what-each-call-costs)). The second stands for
a file a session maps shared, whose bytes the mapper's object and the
server's pages
then both hold. That copy is bounded by the tree's share, whose clean
pages are the first dropped, and it ends when the server's pages are
themselves what a session maps: the file-backed object with clean
pages that can be dropped, which
[design-storage.md](design-storage.md#the-metadata-cache) names as the
place for a data cache of files larger than memory
([Order of work](#order-of-work), the later work). So this design
reverses that choice, and the reversal is
[open decision 2](#open-decisions).

**Writes go through.** Every write is an `apply`: the keeper writes
the device and settles, and the settle drops the resident pages the
write overwrote, so the next read fills them again from the keeper. A
write is answered after its blocks are written, as every write is
today ([design-f2fs.md](design-f2fs.md#what-is-durable-when)), its
`ENOSPC` is the volume's own, and nothing the core holds is dirty.
Answering a write from the core before its blocks reach the device
would need one order between fills, applies, the core's own changes
to a page and to a size, and write-back, with a rule for which change
a write-back's completion clears. This design does not take that
step ([open decision 3](#open-decisions)).

With pages in the core, F2FS's block cache holds metadata alone: the
`step` kind for a file's data, kept only until the next trim, goes
([design-storage.md](design-storage.md#the-metadata-cache)).

### How a waiting record ends

A record that waits has been admitted, and it ends exactly once: at
its keeper's answer, or at its keeper's end. It is an entry of the
table of what it waits for, not of the image or the lane that sent it:

* a record held for a server is an entry of the session's **table of
  records in flight** on that lane, 16 entries for each record lane,
  one for each payload slot;
* a record held for a fill or an apply is an entry of the tree's
  **table of records its keeper has**, at a server, and at a session
  for a stored tree of its own;
* an asked record is its request slot in the image's entry, which the
  handler completes.

An entry holds the record's operation; a **generation**, which rises
each time the entry is reused; the references the record took, a
count on its description or its fid and through them on a node; and
its **destination**: the image's request slot and the record's
number, or at a server the client's lane and the record's tag.

**Each answer is looked up where only its keeper reaches.** A server's
reply is matched only against the table of the lane it arrived on,
by the tag's index and generation and by its operation. A reply that
names a free entry, an older generation or another operation, or that
carries more bytes than asked or more names than walked, is dropped
and counted, and the record it named, if any, answers `EIO`. So a
server can answer wrongly for its own files, as it can today, and
cannot complete a record sent to another server, one it was not sent,
or one it has answered. A keeper's fill or settle names an entry of
its own tree's table. A handler completes through the image's port,
which closes with the image.

**What ends an owner or a keeper**, each in one step:

| What ends | In that step | Later |
| --- | --- | --- |
| an image, at its exit record | each of its held records loses its destination; each asked record's slot goes, and its count on its description with it; a record still waiting for a lane's entry goes unsent; the image's entry ends | a held record's answer is finished into the core alone; the handler's answer finds no slot |
| a grant, at its server | its fids take no new record; a record held for it keeps its entry; at the session, the descriptions on it answer `EIO` to every later record | the step that takes a held record's fill answers it `EIO` and makes nothing; an apply the keeper has taken is settled with its change made, and its record answers `EIO` and makes no fid |
| a connection, or the server's domain | at the session, every entry of the lane's table answers `EIO`, and the lane and its table end; at the server, each record held for that lane loses its destination | nothing reaches an ended lane; at the server a record waiting for a fill ends at the fill without running, and the keeper settles each `apply` it has with its change made, and nothing is sent |
| a keeper | nothing more: its tree's server ends with it, as a volume's end ends its domain today | each session sees a connection's end |

**Finished into the core alone.** A held record that lost its
destination is finished as any other when its answer comes: an offset
advances, a turn passes on, a payload slot is freed, and its counts
are let go. Nothing is written into an image's area, and what the
record made for its image alone, the description of an `open`, has no
share and ends at once, its fid clunked as any description's last
holder clunks it.

**Nothing uncertain is sent again.** A change a server made stays made,
and a record whose answer is lost answers `EIO` and is never repeated.
The one record that arrives twice is a program's, sent again with the
same number after a pause, which [Waiting](#waiting) answers without
running it again.

**Bounds.** Records that ended images leave behind keep their lane's
entries until their answers, so a session has at most 16 records at a
server however many of its images end, and a record that never reached
a lane is dropped, since nothing ran for it. A keeper's table holds at
most 16 records for each client lane, with those of ended lanes until
the keeper answers each, once. An asked record is its handler's, within
the handler's own bounds, as today.

**No write after the end.** Every write into an image's data area is a
step's, under the core's lock ([Waiting](#waiting)), and the step that
ends an image's entry runs before the port driver unmaps the area from
the session, so no late answer writes into memory that is gone or that
another image now uses.

### One resolver

A path call is answered in the step only if the step can resolve the
path, and a second resolver for programs beside `erx_path` would be
two implementations of one decision. So the resolver is one C17 pure
function with `erx_path`'s contract: given a table, a working
directory, a path and where it stands, it returns the next action, a
run of names to walk on an entry, a link to read, or the place it
reached. A namespace table is a value the core holds, replaced whole
at a mount, a bind or an unmount, and a program's narrowed table is
another such value, set by its handler. An entry names its provider: a
tree of this core, a grant at a server the core reaches by a record
lane, or a grant only Erlang reaches.

The step runs the resolver over the calling image's table. An action
on a tree this core holds is performed in the step. An action on a
grant at another core becomes a server record, a walk with the
operation, and the record is held; a walk's reply that stopped at a
link or short of its names goes back into the resolver when the reply
arrives, as `erx_file_remote` hands it back today. An action on a
grant only Erlang reaches makes the record asked. The session's
facet registry is read at each resolution, by the rule that keeps a
program from a facet of the `windows` interface
([design-files.md](design-files.md#narrowing-for-a-program)): an entry
on a facet is Erlang's, so its record is asked.

Erlang calls the same function through `prim_file`'s NIF and performs
each action against a server as `erx_file_remote` does today
([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)).
`erx_path`, the pure Erlang resolver, stays in the tree as the oracle
the C function is tested against, and ships in no image.

### Mapped files

While a session maps a file shared, the file's mapper holds its bytes
([design-files.md](design-files.md#shared-mappings)). The file's entry
in the session's file table has three states, changed only by the
mapper through the core, and at every moment each record on the file
has exactly one server.

| State | Set by | A record on the file |
| --- | --- | --- |
| `plain` | the start; the mapper's release | the core serves it |
| `claimed` | the mapper's claim, in one step | asked, and queued at the mapper, which serves nothing yet; the records held before the claim complete as they were sent |
| `mapped` | the core, when the last record held before the claim has completed; it tells the mapper | asked; the mapper serves it from the object |

The rule covers, by the operation table's marks and not by a list
here, every record that names a description of the file, every open
of it, and every record by path that changes its size. So an `fstat`
answers the size the mapper holds, an `fsync` reaches the mapper,
which writes back and syncs, and every `clunk` and `close` reaches it
at the points [design-files.md](design-files.md#invariants) F8 names.
The mapper reads and writes the file through a description of its own,
which the rule exempts, and reads and sets a program's description's
offset through the core, within that description's turn.

The mapper releases the file after its last write-back, in one step
that succeeds only when no asked record of the file waits; otherwise
it serves what waits and tries again. A mapper that ends without
releasing leaves the entry `mapped` with no server: the handler
answers every record on the file `EIO` until the file's last open
closes, as a write-back that fails answers.

### Record locks

A tree's locks stay in its lock table, `erx_fs_locks`, an Erlang
process at the tree's server
([design-files.md](design-files.md#locks)). `lock` and `getlock` are
asked, and the handler takes them to the table with the program's
`ProcId`, as it does today. Two rules of the core keep the table's two
obligations, each by construction.

**Every close reaches the handler once a lock was asked for.** An
image's entry has one **lock mark**, its process's. The core sets it
in the step that answers `wait` for the process's first `lock` record,
before the handler or the table sees the request, and nothing clears
it. From that step on every `clunk` and `close` of that process is
asked, and the handler releases the process's locks on the file and
closes the open through the core, in one turn, as it does for a close
today ([design-programs.md](design-programs.md#descriptors-and-files)).
No window lies between a lock's grant and the routing of closes,
because the routing begins before the table is asked, and the order of
the steps under the core's lock is the order of the calls: a close
that ran before the `lock`'s step closed an open no lock was held
through. `liberx` keeps no mark of its own. It sends the `close` of a
descriptor that leaves its open other references for every such
descriptor, and the core answers it at once for a process without the
mark, 2.5 us on the board by the targets below. The mark is the
process's: an `exec` carries it to the next image's entry, and a
fork's child starts without it, as it holds no lock.

At a server whose core holds fids the same rule holds one level down.
A `lock` reaches the fid's grant as a request of the term protocol;
the grant reads the fid's access mode from the core and marks the fid,
in one call, before it asks the table. The `clunk` of a marked fid is
held and handed to its grant, which settles the fid's held lock
requests and tells the table to drop the locks the fid took, as at any
clunk, and then ends the fid.

**A table's end ends every open made under it.**
[design-files.md](design-files.md#locks) has "a lock table's end ends
every grant that uses it", since the table alone records which client
holds which lock. A program's open of a tree in its session's core
passes no grant, so the tree carries the rule itself. A tree has a
**lock generation**, which its lock table raises through the core when
it starts, before it takes a request, and a description holds the
generation of its tree at its open. A record on a description of an
older generation answers `EIO`, and its `clunk` frees it and asks
nothing. So when a table ends, every open that could carry a lock the
new table does not record has ended before the new table answers, for
a program as for a grant's client. A table at another domain's server
ends that server's grants, as today, and the session's core answers
`EIO` for every fid of an ended grant.

### The scheduler's leg

No change to ERTS is part of this design. The 1.95 us after the reply
is written is not one step that a patch removes. Read from
`erl_process.c`, it is the end of the port task, the scheduler's pass
to an empty run queue, and `scheduler_wait`: the sleepers list under
its lock, the next timeout and a clock read, thread progress leaving
its active state, the flag changes, then `erx_park`, a kernel call,
and the kernel's switch. There is no spin in it: the busy-wait counts
are 0 on erXos (`erts_sched_set_busy_wait_threshold`). No stamp splits
the leg. Whichever part holds the time, the requester on the same CPU
waits for all of it, because it runs only once the scheduler has
parked.

What would shorten it is an order, not a faster step: write the reply,
let the requester run, and wind down afterwards. The file thread has
exactly that order: its reply and its wait are one kernel call, and it
has nothing to wind down. So a record a core answers or holds leaves
the leg, at the session and at the server. The leg stays for what
Erlang serves: asked records, a keeper's fills and applies, spawns,
signals and terminal calls. It is on the
[watch list](todo-performance.md) with the stamps that split it (at
the port task's return, at `scheduler_wait`'s entry, before
`erx_park`, and at the park's entry to the kernel), and a change to
ERTS follows only from what they show.

### Requests by names, and stdio's buffer

Two changes need none of the above and no decision, and are part of
the owning documents.

**A request that names its node by names.** In the file protocol a
request may name its node by a fid and a list of names instead of a
fid made for it, so a `stat`, an `unlink`, a `mkdir`, a `rename`, a
`chmod` or a `readlink` by path is one request that makes no fid, no
owner's monitor and no clunk
([design-files.md](design-files.md#operands-by-names)). It serves
every client of every server: the Erlang clients, the handler's path
calls for as long as they go through a grant, and every asked record
by path. On `/tmp` the stamped shares put a fid's life, the `walk` and
the `clunk`, at about 11 us of a `stat`'s exchange with the grant
under HVF (`hacks/` of the stat-cost record). On `/data` a `stat`
falls from three frames to one and from two calls of the volume to
one: the time between frames (15 us), one call from the grant to the
volume (18 us) and part of the grant's bookkeeping and of the
connection's 32 us go. Both savings are estimates from stamped legs,
and each is measured by a throwaway change before it is built.

**`st_blksize` is one request's largest payload**, 65,536, for every
regular file and directory, and `liberx` fills it in from that
constant, since it is a fact of the program's file protocol and not of
a server. A stdio stream on a regular file takes a buffer of that size
at its first read or write, as FreeBSD's does; a stream on a terminal,
a pipe or a socket keeps `BUFSIZ`, and `setvbuf` overrides either. A
pass over a 16 MiB file with `getc` is then 256 read requests and not
16,384
([design-programs.md](design-programs.md#descriptors-and-files)).

## The path of each call

P is the program, S its session, F the storage domain. "Call" is a
kernel IPC call and its reply. "Bell" is a record lane's bell rung and
taken by a file thread. "Cell" is a reply cell written, the program's
doorbell rung, its executor run and the requester woken.

| Call | On `/tmp` | On `/data`, everything it needs resident | On `/data`, something lacking |
| --- | --- | --- | --- |
| `lseek` with `SEEK_SET` or `SEEK_CUR`; `close` | one call P to S; the step answers | the same: S's step answers, since the offset and the opens are S's; a `close` that ends its description sends the fid's clunk to F after the reply, and no program waits for it | cannot lack |
| `fstat`; `lseek` with `SEEK_END` | one call P to S; the step answers | one call (answered `wait`); a bell S to F; F's step; a bell F to S; a cell | cannot lack: a node with a fid is resident |
| `stat`, `access` | one call; the resolver and the lookup in the step | the same five legs; S resolves to the entry, F walks the names | F holds the record and sends its keeper a need; one Erlang process runs at F, none at S; then as resident |
| `open` | one call; the step makes the description | the five legs; F makes the fid, S the description | as `stat`; an open that creates is an `apply` |
| `read`, 4 KiB or 64 KiB | one call; two copies: page to data slot, slot to buffer | the five legs; three copies: page to payload slot, payload slot to data slot, slot to buffer | F's keeper reads the device and fills the pages, one more copy; then as resident |
| `write` | one call; two copies | an `apply`: the five legs and one Erlang process at F, the volume's, which writes the device; three copies: buffer to data slot, data slot to payload slot, payload slot to the keeper's binary | the same: a write needs nothing resident |
| a file created; a name unlinked or renamed | one call each | an `apply`: the five legs and one Erlang process at F, the volume's, which runs F2FS's transaction | the same, after the fills its walk needs |
| 16 MiB copied in 64 KiB calls | 512 calls; four copies of each 64 KiB | 256 reads of the five legs and 256 writes, each an `apply`; six copies of each 64 KiB | the first pass reads the device once for each run of blocks |

Erlang processes on the path of a call answered from memory: none, at
either domain. On a call that lacks something or changes the tree, a
write among them: one, the keeper, at the server.

## How each requirement follows

| Requirement | How it holds |
| --- | --- |
| One offset for every descriptor, thread and program that shares an open | an `open` makes one description in the session's core; `dup` costs no request; a spawn, a fork and a passed descriptor add a share to the same description; steps run one at a time under the core's lock, and a record that waits holds the description's turn, so two reads through one description get different bytes and the offset advances by both counts |
| `O_APPEND` | on a tree of the session's core the step that writes sets the offset to the node's size first, inside the same step as the write; at another core the fid carries the append flag, the server's step places the bytes at the end inside its own step, and its reply names where they landed, from which the description sets its offset |
| Unlink while open | a node lives while a name, a description or a fid holds it; its pages and its charge go when the last holder does; at a stored tree the core holds the file system's hold on every node it has resident, from the fill or settle that made it resident to the release after its drop, so the inode stays an orphan, readable, until the core lets go of it ([A stored tree and its file system](#a-stored-tree-and-its-file-system)) |
| `rename` | one step of a memory tree, or one `apply` that the file system runs as one transaction and reports to the core in one settle, one step, so every observer sees the old name or the new and never neither |
| A stored tree's core never answers a state the file system has left | the file system alone changes the tree, from one process, and reports each change in one step before it answers; it makes each fill from its state at the call, so the core takes the file system's states in its order |
| A request is answered once, and no answer reaches the wrong place | every waiting record is an entry of the table of what it waits for, with a generation; an answer is looked up only in its keeper's table; an image's end detaches its records and nothing is written to it after; a change made is never sent again ([How a waiting record ends](#how-a-waiting-record-ends)) |
| Record locks end at every close | the process's lock mark, set before the table is asked, makes every `clunk` and `close` of that process asked; `liberx` sends the `close` of a descriptor that leaves its open other references, for this rule ([Record locks](#record-locks)) |
| A shared mapping stays coherent with descriptors | the file's entry is `claimed` or `mapped`, and every record that names a description of the file, opens it or changes its size is asked and served by the mapper, with the transition in one step ([Mapped files](#mapped-files); [design-programs.md](design-programs.md#invariants), P14) |
| Authority is checked at resolution | a path call resolves over the calling image's own table and working directory in the step; a table change takes effect at the next call |
| Rights of a handle are checked where it is used | an open number is looked up in the calling image's table; the access mode and the authority are fixed at the open and checked at every use; the server checks the grant's rights and the fid's mode again on every server record |
| The session can take a file away | the handler closes any open through the core and ends an image's entry with its image; a deleted gate fails every later call |
| A hung server hangs no one else | no thread of the session waits for a server: the step writes to a lane and the file thread goes on; a record the server has not answered is held, within its lane's 16 entries; the file thread waits only for its callers and its bells |
| A frame or a call reaches only its image | one gate and one channel for each image; an `exec` gives the new image its own and deletes the old ([design-programs.md](design-programs.md#invariants), P11) |
| Text from a program is escaped at a sink | the core shows no text: a name is bytes of a tree, and whatever logs a program's file error goes through that sink's escaper as before |

## What each call costs

Each target is a sum of parts and is a target, not a prediction, until
its package is measured. The parts:

| Part | What it is | The board | HVF | Where the figure comes from |
| --- | --- | --- | --- | --- |
| T | one IPC call to a thread of another space and its reply, on the caller's CPU | 1.61 us | 0.25 us | the root service's null call, measured (`nullcall.root-cross-space`); the file gate's own call is not measured, and package 3 measures it |
| B | a bell rung and taken | 2.39 us | 0.33 us | a doorbell its group's executor takes, measured (`wake.trigger-take`); a bell bound to a worker thread is not measured and is taken as no more |
| D | a cell: the program's doorbell taken by its executor, and its wake of the requester | 3.45 us | 0.50 us | not measured as one path: the sum of two measured rows, `wake.trigger-take` and `wake.wake-same-cpu` |
| S | `liberx` and one step on an open: the descriptor's lookup, the record, the open table, the node | 0.6 us | 0.15 us | estimated |
| P | a path: its copy and one lookup for each of three names | 1 us | 0.3 us | estimated |
| C4, C64 | one copy of 4 KiB; of 64 KiB between two warm buffers | 1 us; 20 us | 0.1 us; 2 us | estimated: C64 from Linux's own 64 KiB rows, which make one copy |
| E | one Erlang process at a server: the message to it, its scheduling, its call back into the core, and its scheduler's wind-down | about 30 us | 3 to 5 us | estimated from one record: the 2.9 us a request through the handler cost there above the same request in C, and the 1.95 us leg; the board's figure is inferred at ten times HVF |

A call on `/tmp` is T + S, with P for a path and two copies for a
payload. A call on `/data` with everything resident is T + S, B, the
server's step, B, the session's finish and D: an estimated 11.3 us on
the board and 1.8 us under HVF before any path or payload, of which
the three wakes, 2B + D, are 8.2 us (2 x 2.39 + 3.45) and 1.2 us.
Those wakes are composed from rows measured on other paths; neither
the bells bound to file threads nor the reply cell's path has been
measured, and package 6's throwaway change and package 3's throwaway
step measure them. A call that lacks something adds E and what the
keeper does, and a write on `/data` is always such a call.

"Today" is p50. On the board it is the record of
[The measurements](#the-measurements) for `/tmp`, and `/data` is not
measured there. Under HVF both are the `/data` record's one boot;
"1,000 files created and unlinked" is
`bench/2026-12-05-posix-rows/` (erXos `4b90e65b7`), and Linux under
HVF is that record's Alpine guest, its stock `virt` kernel and a
static musl program, on the same host. Linux's rows are a file in
memory on every line: the records hold no Linux row on a storage file
system, and that row, on Linux's own F2FS on the same card, is part of
[package 0](#order-of-work). The `/data` targets are for a file whose
names, attributes and pages are resident in the server's core, which
packages 7 and 8 bring; after package 6 alone a call adds E and the
volume's step, as that package's expected figures say. A write on
`/data` is an `apply`, whose cost is the volume's step and the
device's write, which no record splits from the rest, so its rows and
the copy's are not estimated; packages 0 and 6 measure them. In the two tables every
figure under "today" and under "Linux" is measured. Every target is an
estimate, a sum of the parts above: T and B are rows measured on
nearby paths, D the sum of two such rows, the rest estimates, and no
target's own path has been measured.

**Raspberry Pi 4 at 1.5 GHz.**

| Call | `/tmp` today | `/tmp` target | `/data` target | Linux | `/tmp` target over Linux | `/data` target over Linux |
| --- | --- | --- | --- | --- | --- | --- |
| `fstat` | 180.1 us | 2.5 us | 11 us | 0.85 us | 2.9 | 13 |
| `stat` | 379.2 us | 3.5 us | 13 us | 1.74 us | 2.0 | 7.5 |
| `open` | 402.9 us | 4.0 us | 13.5 us | 2.15 us | 1.9 | 6.3 |
| `close` | 213.3 us | 2.5 us | 2.5 us | 1.04 us | 2.4 | 2.4 |
| `read`, 4 KiB | 168.3 us | 4.5 us | 14 us | 2.00 us | 2.3 | 7.0 |
| `write`, 4 KiB | 173.0 us | 5.0 us | not estimated | 2.11 us | 2.4 | |
| `read`, 64 KiB | 267.8 us | 45 us | 75 us | 23.4 us | 1.9 | 3.2 |
| `write`, 64 KiB | 286.8 us | 37 us | not estimated | 15.2 us | 2.4 | |
| 16 MiB read in 64 KiB calls | 117.7 ms | 14 ms | 22 ms | 8.42 ms | 1.7 | 2.6 |
| 16 MiB written in 64 KiB calls | 117.7 ms | 17 ms | not estimated | 11.23 ms | 1.5 | |
| 16 MiB copied in 64 KiB calls | 291.3 ms | 40 ms | not estimated | 27.0 ms | 1.5 | |
| 1,000 files created and unlinked | 1,320 ms | 11 ms | not estimated | no row | | |
| a directory of 1,000 entries read | 24.58 ms | 0.1 ms | 0.15 ms | no row | | |

**QEMU `virt` under HVF, one CPU, Apple M3 Max, QEMU 11.1.3.**

| Call | `/tmp` today | `/tmp` target | `/data` today | `/data` target | Linux |
| --- | --- | --- | --- | --- | --- |
| `fstat` | 16.2 us | 0.5 us | 67.0 us | 1.8 us | 0.125 us |
| `stat` | 49.0 us | 0.8 us | 170.0 us | 2.2 us | 0.25 us |
| `open` | 43.0 us | 1.0 us | 172.0 us | 2.4 us | 0.29 us |
| `close` | 21.2 us | 0.5 us | 53.6 us | 0.5 us | 0.17 us |
| `read`, 4 KiB | 13.6 us | 0.7 us | 155.3 us | 2.1 us | 0.21 us |
| `write`, 4 KiB | 18.2 us | 0.8 us | 172.0 us | not estimated | 0.29 us |
| `read`, 64 KiB | 20.6 us | 4.0 us | 337.3 us | 8 us | 1.79 us |
| `write`, 64 KiB | 71.0 us | 4.5 us | 434.6 us | not estimated | 2.29 us |
| 16 MiB read in 64 KiB calls | 8.5 ms | 1.3 ms | 101.7 ms | 2.2 ms | 0.61 ms |
| 16 MiB copied in 64 KiB calls | 40.1 ms | 4 ms | 510.6 ms | not estimated | 2.43 ms |
| 1,000 files created and unlinked | 139.3 ms | 2.5 ms | not measured | not estimated | 1.56 ms |

The 64 KiB and 16 MiB targets are Linux's row plus the copies and the
legs erXos adds: one more copy on `/tmp`, two more on `/data`. "1,000
files created and unlinked" is an `open` that creates, a `close` and
an `unlink` for each file. On `/data` two of the three are an `apply`,
each the five legs, E and F2FS's own step for a create or an unlink,
which no record times; a lookup's step is 22 us under HVF. So the row
is not estimated, and it is the row that decides whether F2FS's step
needs work of its own ([Open decisions](#open-decisions), 6).

So on the board the common calls on `/tmp` have targets of 1.5 to 3
times Linux, where they are 10 to 218 times today. On `/data` the
targets of the calls that read are 2.4 to 13 times Linux for a file in
memory. What stands above Linux on `/tmp` is the second copy and, on
the small calls, `liberx` and the step. On `/data` it is the three
wakes, an estimated 8.2 us of an 11 us call, and two more copies.
Three later steps would each take part of those wakes off, by
estimates composed from measured rows, each at a price in mechanism or
authority, and are [open decisions](#open-decisions) 4 and 5:

| Step | Takes off each resident call on `/data`, on the board, by estimate | Its price |
| --- | --- | --- |
| the file thread keeps its caller and replies when the record completes | D less a reply: about 2.6 us | the kernel interface gains held callers, which it excludes today |
| one call between the two file threads in place of two bells | 2 B less T: 3.2 us | a gate that two domains share, which no connection has today, and a session thread that waits for a server |
| the program calls the server itself for the calls on an open | the three wakes and the session's steps: about 8 us, and one copy | a gate and an area for each program at each server, made by the system domain; the open-file description and its offset at the server; a message to the server in a spawn that hands an open on; F9 and the rule that no gate joins two domains ([Security](#security)) |

**A cold file.** The first touch of a file on a stored tree costs what
its file system and its medium cost: E, the file system's step and the
device's reads, as on any system that reads a medium. On the board's
card that is the card's latency, which
[package 0](#order-of-work) measures.

### Counting tests

Each stated cost has a test that counts and fails above the figure.
The counts cover both sides of a call through its completion and its
cleanup: the program's kernel calls, which `liberx` counts and the
test program reads; the core's steps, its `short` answers and the
pages its caller fetched; the lock's acquisitions; the port driver's
frames each way; bells and doorbells rung; Erlang messages in each
runtime; copies of the bytes; the keeper's messages, calls, holds and
releases; and a stand-in server's or a stand-in device's requests. The
rows through a gate are probes of the programs suite on QEMU; the
others run on the host.

Each row has two figures: with the core's reserve holding what the
operation needs, and with it **empty**, no free page and no free room
in the core's pages. A step that answers `short` is followed by one
fetch and one more step, so an empty reserve adds exactly one step,
one `short` and one fetch at each core that has to make something. A
held record's entry takes the room its finish needs when the record is
sent, so a finish never answers `short`. A stand-in server or keeper
holds each answer until the requester sleeps, so the program's kernel
calls on a waiting record are exactly four: the gate call, the
requester's sleep, the executor's wait that takes the doorbell, and
its wake of the requester.

| Operation | Counted | Reserve holding enough | Reserve empty |
| --- | --- | --- | --- |
| `fstat`, `lseek`, a 4 KiB `read`, `close` of a file in `/tmp` | the program's kernel calls; steps; `short`; fetches; Erlang messages; copies | 1; 1; 0; 0; 0; 2 for the read, 0 otherwise | the same: none takes a page |
| a 4 KiB `write` into new pages of a file in `/tmp` | the same | 1; 1; 0; 0; 0; 2 | 1; 2; 1; 1; 0; 2 |
| `stat`, `unlink` of a path within `/tmp` | the same | 1; 1; 0; 0; 0; 0 | the same |
| `open`, `mkdir`, a create, a `rename` into another directory, within `/tmp` | the same | 1; 1; 0; 0; 0; 0 | 1; 2; 1; 1; 0; 0 |
| `fstat`, `stat` or a 4 KiB `read` on a stand-in stored tree at a second core, everything resident | the program's kernel calls; bells each way; doorbells; steps at the session; steps at the server; Erlang messages in either runtime; copies | 4; 1 and 1; 1; 2; 1; 0; 3 for the read, 0 otherwise | the same: none takes a page |
| `open` on the same, resident | the same, and fetches at each core | 4; 1 and 1; 1; 2; 1; 0; 0; 0 and 0 | 4; 1 and 1; 1; 3; 2; 0; 0; 1 and 1 |
| `lseek` with `SEEK_SET` or `SEEK_CUR`, and `close`, on the same | the program's kernel calls; steps at the session; bells each way; steps at the server | 1; 1; 0 and 0; 0; and after a `close` that ends its description, its clunk: 1 more step at the session, 1 and 1 bells, 1 step at the server, no program woken | the same |
| a 4 KiB `read` of a page that is not resident | the keeper's messages; the keeper's calls into the core; device requests; steps at the server; copies of the bytes | 1; 1; 1; 2; the device's transfer into the window's buffer and 4: buffer to page, page to payload slot, payload slot to data slot, data slot to the caller's buffer | 1; 2; 1; 3, of them one `short`, and 1 fetch; the same copies |
| the same read again | device requests; the keeper's messages; copies | 0; 0; 3 | the same |
| an `open` that creates a new file on a stand-in stored tree, its `close`, and an `unlink` of it | the keeper's messages; settles; holds the keeper placed; releases sent to it; Erlang messages at the session | 2; 2; 1; 1; 0 | the same, with one `short` and one fetch at the server for the new node and the fid |
| an image that ends with 16 records held at a stand-in server, 8 of them `open`s, which the server then answers | writes into the image's data area after its exit step; clunks sent; the lane's free entries after the answers | 0; 8; 16 | the same |
| an asked record | gate calls; port triggers; cells; steps (the record's, the port's take, the completion's); of them, steps before the completion that changed anything but the slot and the turn | 1; 1; 1; 3; 0 | the same |
| `stat` of a path on a stand-in server reached by terms | requests; fids made | 1; 0 | the same |
| a 1 MiB file read with `getc` | read requests | 17 | the same |
| 16 MiB read in 64 KiB calls from `/tmp` | records; copies of each payload | 257; 2 | the same |

## Concurrency and failure

A core has one lock, held for one step: a mutex of the runtime's own C
library, in the runtime's private memory, with no order among its
waiters and no inheritance of priority. The file thread and the NIF's
callers take it: the runtime's Erlang through `prim_file`, the handler
when it completes or closes, a keeper when it fills or settles. None holds it
across a wait, and the core calls nothing that takes another lock, so
it is last in every order. A step's bound is the lock's hold time, but
no bound on the wait for the lock is promised: a scheduler that runs a
NIF step holds the lock for that step, so a file call can wait behind
Erlang's steps, and the three steps that grow with what is stored hold
it for their whole work. Contended calls, a truncation and a deep
rename are measured before any figure for them is stated
([watch list](todo-performance.md)). A thread that faults while it
holds the lock ends its runtime, as any fault of a runtime's thread
does, so nothing runs on over a half-made step.

| What happens | What stops | What follows | What the caller sees |
| --- | --- | --- | --- |
| Two threads, or two programs, call on one description at once | nothing | the lock orders the steps; a waiting record holds the turn | each its own bytes; an offset advanced by both |
| Many callers at a gate | each waits for the steps ahead of it | the kernel queues callers at the file thread | a delay of bounded steps and of the lock |
| A program ends inside a call | the program | the step completes or never starts; the reply finds no caller (`ERX_ENOCALLER`) and the file thread waits again; at the exit record the driver ends the image's entry, which drops its shares, and a description, then a node or a fid, with no holder ends | nothing |
| A program ends with records waiting | the program | in the step that ends the image's entry each held record loses its destination and keeps its lane's entry, each asked record's slot goes, and records that reached no lane are dropped; each held record is finished into the core alone at its answer, and an `open`'s fid is clunked ([How a waiting record ends](#how-a-waiting-record-ends)) | nothing |
| A pause ends a call the file thread had taken | nothing | the call made again finds the slot `kept` or waiting | one answer; the request ran once |
| A program sends without waiting for a reply, or its caller's thread is ended before the reply | nothing | the step runs for the image the gate names; the reply finds no caller | nothing |
| A record is Erlang's | nothing | the step answers `wait`, the file thread triggers the port, the handler serves it | the handler's answer, in the cell |
| A server stops answering | the records held for its files, and their callers | the session's file thread goes on; the held records stay within their lane's 16 entries; a signal whose action ends the program ends it, and a caught signal waits for the reply, since the wait is closed | calls on other files are not delayed; a call on that server waits, as on a disk that hangs |
| A grant ends while its server holds a record for it | that grant's fids | a held record waiting for a fill answers `EIO` at its next step; an `apply` the keeper has taken keeps its change, and its record answers `EIO` and makes no fid; nothing is sent again | `EIO`; a change already made stays made |
| A server's domain ends, or the connection goes down | that server's trees | the session's runtime learns of it as of any connection's end and tells its core, which, in one step, answers `EIO` for every entry of the lane's table and every fid of its grants and ends the lane, so no later reply reaches it | `EIO` |
| A keeper ends | its tree's server, as a volume's end ends its domain today | as the line above | `EIO` |
| A tree's lock table ends | every open of that tree made under it | the tree's lock generation rises with the new table | `EIO` on those opens; a program opens again |
| The session's schedulers are busy | asked records wait their turn | the file thread is not a scheduler and runs when the kernel picks it | calls a core answers wait at most for the lock |
| The handler ends | its program, as today | the port closes; the image's entry ends | the program ends |
| `/tmp` reaches its cap | nothing | the step refuses whole | `ENOSPC` |
| A stored tree's share is full | nothing | the core drops pages and nodes nothing holds, all of them clean, and releases the dropped nodes' holds | a later read of a dropped page fills it again |
| The session cannot make an image's gate, its budget being spent | the start | the program does not start, as when its channel cannot be made | the starter's error |
| A memory error in a core | that core's runtime | the domain ends as on any fault of its runtime: a session with its programs, `/tmp` empty at its next start; a storage domain with its trees, which mount again from their last checkpoint | other domains run on |

A program's file work is its session's CPU time for the session's
step, as the handler's is today, and the server's for the server's
step: on erXos's kernel each file thread serves on its own group's
grant ([design-kernel.md](design-kernel.md#ipc-gates)), and on Fiasco
it runs in its domain's band.

## Refusals and error results

| Condition | Answer |
| --- | --- |
| A record outside the layout: an unknown operation, a slot past the program's slots, a count over 65,536, a path longer than `prog_path_max` or than its slot, a NUL inside a path | `EINVAL`, with nothing changed |
| A message that is not a record: another count of words, or any item | `EINVAL`, with nothing changed and nothing received ([Security](#security)) |
| A sequence number that is neither the slot's last nor its successor, or a new record on a slot whose record waits | `EINVAL` |
| An open number the calling image does not hold | `EBADF` |
| A read through an open made write-only, a write through one made read-only | `EBADF` |
| A change through a description whose authority is not `rw` | `EROFS` |
| An open when the image's table holds `prog_fds_max` opens | `EMFILE` |
| A write, a create or a truncation that would pass a memory tree's cap, or pages the domain cannot give | `ENOSPC`, nothing written |
| A write that would pass the space a stored tree's volume offers | `ENOSPC`, from the write's `apply` |
| A path through more than 32 links | `ELOOP` |
| A change through an entry that takes no write | `EROFS` |
| A `rename` or a `link` between two trees | `EXDEV`, as between two file systems |
| A tree's own refusals | its errnos, as its design lists them |
| A record on an open made under a lock table that has ended | `EIO` |
| A file whose server's domain ended, or whose grant ended | `EIO` |
| A server record outside its layout, on a grant the lane's domain does not hold, or on a fid the grant does not hold | `EINVAL`, `EIO` or `EBADF` in the lane's reply, as the term protocol answers them; nothing changed |
| A server's reply whose tag names no entry in flight on the lane it arrived on, an older generation or another operation, or that carries more bytes than its request asked for or more names than its walk sent | dropped and counted; a record it named answers `EIO` |
| A server record whose tag names an entry the server still holds for that lane, or an index past 15 | dropped and counted at the server; nothing changed |
| A call through a gate whose image has ended | the kernel's stale-capability status; `liberx` sees it only while its own space ends |
| A record that waits | `wait`, which is not an error and reaches no caller of `liberx` |

## Security

**A program reaches a file only through its session.** F9 of
[design-files.md](design-files.md#invariants) stands: a program holds
its channel, its data area and its image's file gate, on which it can
only call, and nothing of any server. The session's core resolves the
path, holds the description and passes the record on, so a server sees
a session and never a program, as it does today.

The alternative is [open decision 5](#open-decisions): a program that
sends its calls on an open, a read, a write, an `fstat`, straight to
the server that holds the file, as a QNX client sends its I/O to the
resource manager that holds its open control block, while its session
still resolves its paths and makes its opens. The server would then
hold no program's namespace, since paths stay in the session. What it
would change:

* **Setup through the system domain.** A gate and a transfer area
  would join one program and one server. A session cannot make them,
  since it can bind nothing to another domain's thread and hand nothing
  to another domain, and a server cannot install anything in a program.
  So the system domain would make and install a pair for each program
  at each server it uses, at the program's first open there, and
  delete it at the program's end: a request to the most trusted domain
  on each program's first open at each server, whose cost no record
  measures.
* **Opens installed at the server.** The server would hold, for each
  program, the opens its session made for it, each a fid with its
  access mode and its authority, and check every call against them.
  The session's open record could name the program's gate at the
  server, so installing an open costs no message of its own.
* **The offset at the server.** A description shared by `dup`, a spawn,
  a fork or a passed descriptor has one offset, so the description
  would move to the server, as QNX's open control block lives in its
  resource manager, and a spawn or a fork that hands an open on would
  tell the server that the child's gate may use it before the child
  runs: a message to another domain inside such a spawn.
* **Revocation at the server.** The handler closing an open, the close
  that ends a lock and a mapper's claim of a file would each first need
  the server to stop the program's own calls on that open: a round trip
  to another domain before the session's step completes, where in this
  design the session's core alone decides (the lock mark, the mapped
  file's states).
* **Statements that change.** F9 of
  [design-files.md](design-files.md#invariants), and
  [design-domains.md](design-domains.md#connections)'s "between
  domains no gate is shared", would change as written. P1 of
  [design-programs.md](design-programs.md#invariants), that a program
  reaches only what its starter handed it, can still hold, on another
  argument: the program's gate at a server reaches only the opens its
  session installed there, each made over the program's own table.

What it would save on each resident call on an open on `/data`, on the
board: the three wakes and the session's steps, about 8 us, and one
copy, an estimate composed from measured rows
([What each call costs](#what-each-call-costs)).

**What a record can name.** An open number of the calling image, a
path resolved over that image's table, and a slot of that image's data
area. The image is the gate's label, which the session set, so no
field of a record selects whose table is used. A server record can
name a grant of the lane's own domain, a fid of that grant and plain
names below it; the server's core finds the grant among those its
Erlang registered for that lane's client and refuses a name that is
empty, `.` or `..` or holds `/` or NUL, as the term grammar does (F2).

**What a core trusts.** Nothing a program sends and nothing another
domain's core sends. Every field is bounded by the generated decoder
before the step uses it, a record is copied out of its lane once, a
path is copied once before it is parsed, and sizes and offsets are
added with checked arithmetic. A session's core holds a server's reply
to its request: it looks the reply up only in the table of the lane it
arrived on, by the tag's index and generation and by the operation,
and accepts a count no larger than it asked for and no more qids than
names ([How a waiting record ends](#how-a-waiting-record-ends)). A
server can answer wrong bytes for its own files, as it can today; it
cannot complete a record sent to another server, a record it was not
sent, or one it has answered.

**Revocation.** A program's authority is its image's entry and its
table. The handler closes any open through the core; a table change
takes effect at the next resolution; an image's entry ends at its exit
record and its gate is deleted with it. Between two cores the
authority is the grant: when a grant ends, at its server's word or
with its connection, the server's core refuses its fids from the step
that ends it, a record already held for it answers `EIO` at its next
step or its keeper's settle, and the session's core answers `EIO` for
every description on it. A change the keeper made before the end stays
made and is not sent again. Nothing is mapped into a program from a
tree, so nothing remains to unmap.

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
  never names a later image. The backend draws a gate's label and a
  bound bell's from ranges that do not meet, so a label the file
  thread receives names one gate or one lane.
* *The wait.* The file thread waits in Fiasco's own receive for its
  gates' callers and the IRQ objects bound to it. A gate that carries
  messages is not one that queues fault records, whose thread sleeps
  on a semaphore the root posts, and the backend's call table says how
  it tells the two
  ([design-fiasco.md](design-fiasco.md#the-call-table)).

On Fiasco the gate narrows downside FD3
([design-fiasco.md](design-fiasco.md#downsides-against-erxoss-kernel))
from "gates carry fault and exit records only" to "and a session's
file records, as words", and capabilities still move only by
`erx_cap_pass`.

**What a program or a session can spend.** A program: one step at a
time for each of its threads, each bounded, on the session's CPU;
pages of `/tmp` up to the cap; one gate, one image entry, its opens up
to `prog_fds_max`, and 16 request slots. A session at a server: 16
records in flight on its lane, those its ended images left among them,
each one bounded step; fids up to its
grant's pool; pages within the tree's share, which is the server's own
and which every client of the tree shares. A client that reads many
files makes the server drop other clients' clean pages, and costs them
a device read, never a wrong answer. A flooding client fills its own
lane and waits in its own runtime, as F4 says of a connection. The
server's file thread takes its lanes in turn, one record from each, so
one client's flood delays another's record by one step for each
client. On Fiasco the server's CPU is not charged to the client (FD31).

**What joins each domain's trusted base.** The core is C that reads
requests of untrusted callers: in a session, beside the port driver
and the funnel's channel mode, which read the same programs' frames in
C there today; in a storage domain, where every request is decoded in
Erlang today. A memory error in a session's core has the session's
authority and no more. One in a storage domain's core has that
domain's: the trees it serves and its devices. That is the price of
the second part of [open decision 2](#open-decisions), and it is what
the Erlang file systems are kept out of: F2FS's transactions, allocator and recovery
stay Erlang, and the C in front of them holds names, attributes and
pages and decides nothing about the medium. The core is held to the
rules of every C parser of untrusted input: generated decoders, no
recursion on input, host builds under the sanitizers, and the fuzz
targets below.

**Fuzz targets**, each landing with its parser:

| Target | Input | Oracle |
| --- | --- | --- |
| the record decoder | a program's record | no read past the record or the slot; the term it builds is in the handler's grammar |
| the step, program side | sequences of records from two images | `erx_ramfs_core` and the description's rules; no reply that names another image's state |
| the resolver | a table, a working directory and a path | the Erlang resolver's actions |
| the server record decoder and the lane reader | a lane's bytes | no read past the record, the lane or a payload slot |
| the step, tree side | sequences of server records from two client domains, with fills, settles, drops and the ends of grants and lanes between them | a flat model of the tree; no fid of one grant reaches another's node; every entry ends once |
| the reply check | a server's replies to a session's records on two lanes: tags valid on the other lane, duplicates, retired generations, other operations, oversized counts | every accepted reply is within its request and completes a record sent on its own lane, once |
| the directory entries `liberx` reads from its slot | a slot's bytes | as today ([design-programs.md](design-programs.md#descriptors-and-files)) |
| raw IPC at a file gate, on Fiasco, in the system-call campaign ([design-fiasco.md](design-fiasco.md#contract)) | native calls and sends that bypass `liberx`: typed items, wrong counts of words, forged fields, sends with no reply awaited | nothing is mapped into the session; the file thread answers the next caller |

**What leaks.** A reply is written to the caller's own cell, slot and
words. Attributes and bytes come only from nodes the caller's table
reaches, by the same resolution as today. A server's core answers a
session only from the nodes below its grants' roots.

## What is added and what is removed

Counted against master, as concepts a maintainer must hold. The design
does not make the system smaller: most of what it takes off a call's
path stays in the system for the files no core holds, those of live
trees, terminals and sockets, and for the runtimes' own Erlang
clients. Its case is the speed of the common calls for a bounded set
of new owners, and the lists below say which is which.

**Added.**

1. The file record: one binary grammar for a program's file requests
   and replies, with the generated builder of the request term an
   asked record becomes.
2. The file core: a program side (images, descriptions, the file
   table, the resolver) and a tree side (trees, fids), one step with
   three answers.
3. The file gate and the file thread.
4. The reply cell, its publication and `wait`, with a request slot's
   three states.
5. Record lanes on a file connection, the server record, and the
   tables of waiting records with their generations.
6. The keeper's needs, fills and settles, and the holds the keeper
   places for the core.
7. A request by names in the file protocol.
8. A second home for a description: the core for a file of a memory
   or a stored tree, a process for a terminal, a socket or a file of a
   live tree. `erx_file_description` owns the choice, so no caller sees
   which it has.

**Removed from the system.**

1. The `file` and `local` frames on the channel, the funnel's checks
   of them, and file replies on the inbound lane, owed ones among them.
   The handler still takes the same request terms for an asked record,
   built by generated code, and still answers attributes as the
   fourteen-key map, which the generated encoder packs.
2. `liberx`'s own mark of a lock taken.
3. The grant on `/tmp`'s path within its own domain, and the grant's
   heap as the bound on `/tmp`'s memory.
4. The Erlang tree and the Erlang resolver as shipped code; both stay
   as the oracles the C is tested against.
5. The namespace table as a persistent term, and the scan of every
   process at a mount.
6. A fid's life around a path call, on every server.

**Taken off the path of a file a core holds, and kept for the rest.**

* The handler's turn, the open-file description's process, the path
  call's process and the handler's copies through the port: kept for
  terminals, sockets and live trees.
* `erx_file_remote`'s conversation with its aliases and monitors, the
  frames on the connection, the grant's decode and fid bookkeeping, and
  the call from the grant to the volume: kept for every Erlang client
  and every live tree.
* The scheduler's leg and both doorbells: kept for asked records and
  everything else the channel carries.
* The session's file table: it moves from Erlang into the core.

**Before**, a file call's correctness is spread over the parties that
each hold part of it: `liberx`'s encoder, the funnel, the handler's
core, the description's process, the client, the connection, the
grant, and the tree or the volume. The offset is in the description's
process, the fids in its table and the grant's, the bytes in the
grant's process or on the device, and each hop has its own alias,
monitor and failure.

**After**, for a file of a memory or a stored tree there are two
places, each a core with one rule for its callers: a step answers, or
the record waits, and a waiting record has changed nothing but its
slot, its turn and its entry where it waits. A file's state has one
home, the core of the domain that serves it, with one writer, its file
system, at a stored tree; an open file's state has one home, the
session's description. What stays Erlang is what Erlang does well and
what is not on a hot path: the file systems, the lock tables, the
mappers, the live trees, the terminals and the sockets.

What a maintainer takes on is the core's C. An estimate scaled from the
1,287 lines of `erx_ramfs_core.erl` and the 542 of `erx_path.erl` puts
it at 6,000 to 7,000 lines: about 2,500 for the program side with its
resolver, 1,800 for the tree side's nodes and the memory tree's
changes and the holds of a stored tree's nodes, 1,200 for a stored
tree's fills and share, which only the third part of
[open decision 2](#open-decisions) brings, and 700 for lanes, slots
and the tables of waiting records. It is an estimate
of size, and no claim of simplicity rests on it.

## Tests

Each passing case is paired with a seeded fault that the case must
fail on.

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| Record decoder (host, and its fuzz target) | every operation's record decodes to the term the handler takes and its reply encodes back; no input reads past the record or the slot | the count's bound against the slot removed: the fuzz target reports the overrun under AddressSanitizer |
| The step against the oracle (host, property) | random sequences of records give the replies and the tree that `erx_ramfs_core` and the description's rules give | an append that writes at the description's offset: the tree differs |
| One offset (host threads, under ThreadSanitizer) | two threads read one description of a 2,000-byte file one byte at a time; every byte is read once | the offset read outside the lock: a byte is read twice, and the sanitizer reports the race |
| One offset on a stored tree (host, two cores, a stand-in keeper) | the same two threads on a file at a second core, with fills that arrive in any order; every byte is read once | a read that takes no turn: a byte is read twice |
| A shared open (programs suite) | a child started with an inherited descriptor reads from where its parent stopped | the share made as a copy of the description: the child reads from 0 |
| A description keeps its authority (programs suite) | `fchmod` through a descriptor opened read-only succeeds through an `rw` bind and answers `EROFS` through an `ro` bind of the same file; the same after the descriptor is inherited by a child | the check made against the access mode: the first refuses, or the second succeeds |
| A directory handed to a narrower program (programs suite) | a child whose table does not reach `/data/a` opens `b` with `openat` from an inherited descriptor of `/data/a`, and cannot reach `/data/c` from it | the walk made over the child's own table: `b` is not found; or a `..` walked at the server: `c` is read |
| Unlink while open (host, programs suite) | reads go on after the unlink; the tree's charge falls at the last close | the node freed at the unlink: a use after free under AddressSanitizer |
| A close while a record waits (host, exhaustive over the orders of a held read, a close by another thread and the reply) | the open's number is free at once; the read completes with its bytes; the fid is clunked once, after it | the description freed at the close: a use after free; or the fid clunked before the reply: `EBADF` |
| A step that does not answer changes nothing else (host, property) | for `short`, the core before and after is equal; for `wait`, equal but for the slot, the description's turn and the record's entry | a `read` that advances the offset before it waits; a write that takes its first pages before it finds the reserve short |
| A call runs once (programs suite on Fiasco, and the slot's states exhaustively on the host) | a paused program's call is ended and made again at each of three points: before the file thread takes it, after the step and before the reply, and while the record waits. Each time an appending `write` lands once, and a `read` at the description's offset advances it once and returns the bytes of its first run | the slot's check removed: two copies of the write; or the kept reply answered after the data slot was written again: the read's bytes differ |
| A sequence number that wraps (host) | a slot driven through 2^32 calls by a counter started near the top answers each once | the comparison made as "greater than the last": the call after the wrap is refused |
| Mapped files (host, exhaustive over claim, release, records, closes and completions, to depth 8, with F7's model) | every record has one server; a record held before the claim completes before the mapper serves; a descriptor read after a store through a mapping returns the store; an `fsync` and the last `close` reach the mapper | the claim taking effect at once with a write held: the object lacks the write's bytes; an `fstat` answered by the core while `mapped`: the old size |
| Locks end at a close (programs suite) | closing any descriptor of a locked file releases the program's locks, a `dup`'s close included | the mark set when the lock is granted: a close made between the request and the grant leaves the lock held |
| A lock and a close at once (host, exhaustive over a `lock`, the table's grant and a `close` by another thread) | in every order the lock is released or never granted | the mark set after the handler is told: one order leaves it held |
| A lock table's end (programs suite) | after the table of `/tmp` is killed, every open of `/tmp` made before answers `EIO`, and a program that held a lock opens and locks again | the generation not raised: the program reads on under a lock the new table grants another |
| Locks across `exec` (programs suite) | a program locks, execs with the descriptor kept, and a close in the new image releases the lock | the mark left with the old image's entry: the close is answered by the core and the lock stays held |
| A fid's locks end at its clunk (host, two cores, a stand-in lock table) | a session that clunks a fid it locked through, with no unlock sent, leaves the table no lock of that fid | the fid left unmarked: the lock outlives the fid |
| The image is the gate's (native suite) | a program cannot read another image's open, whatever number it sends | the image taken from a field of the record: the read succeeds |
| Raw calls at the gate (native suite on Fiasco) | a program that calls with a typed item, with a wrong count of words, and with a send gains nothing: the session's handle table is unchanged, the next caller is answered | the window left open at the file thread's wait: the item is mapped; the tag unchecked: the decoder reads words that were not sent |
| A narrowed program (programs suite) | a path that climbs above its entry, or lies outside its table, is not found | the resolver climbing at an entry's root: the file is read |
| One resolver (host, differential, and its fuzz target) | the C resolver returns the Erlang resolver's actions over the path corpus | a link count that never ends: the fuzz target reports the loop |
| A grant is its domain's (host, two client domains at one core) | a server record that names another domain's grant, or a fid of another grant, is refused | the grant looked up among all the server's grants: the read succeeds |
| A reply is held to its request (host, two lanes) | a server's reply with more bytes than asked, for no record in flight, with a tag valid on the other lane, a duplicate, a retired generation or another operation, is dropped and counted and completes nothing | the count taken from the reply: the session copies past the data slot under AddressSanitizer; or one table for every lane: the other lane's tag completes a record |
| A stored tree is exact (host, property, a stand-in file system as keeper) | after any interleaving of records, term requests, needs, fills, settles and drops, appends, truncations, renames and the keeper's checkpoints among them, every answer equals the stand-in file system's own at the step that gives it | a change through the grant that the keeper does not report: a stale name; a fill made before an apply and given after its settle: a read returns bytes the file no longer holds; a rename's settle taken as two steps: a `stat` between them finds neither name |
| Unlink while open on a stored tree (host, F2FS's volume as the keeper of a core; programs suite on `/data`) | a file opened through the core is unlinked, its pages are all dropped, a checkpoint runs, and reads return its bytes; after the last close the volume reaps the orphan, and a mount after a cut before that close frees it | the fill that places no hold: the volume reaps the inode at the unlink, and the read after the drop answers `EIO`; or no release at the drop: the orphan is never reaped |
| A record outlives its image (host, two cores, a stand-in server) | an image ends with a held `read`, a held `open` and an asked `lock`, a new image takes its index, and then the server answers: nothing is written into either image's area, the `open`'s fid is clunked once, the description's offset advanced once, and every lane entry is free | the answer routed by the image's index and not by the entry's destination: the new image's cell takes the old reply; or the generation not raised at reuse: a late answer completes a later record |
| A grant ends during an apply (host, a stand-in keeper) | the grant ends while the keeper creates a file for it: the file stays made, the record answers `EIO` and makes no fid, and nothing is sent again | the record sent again after its `EIO`: the create runs twice |
| A reply is published once (host threads, under ThreadSanitizer) | a slot driven through records N and N+1, whose completions run on two threads with the first delayed: each requester takes its own reply and its own bytes | the cell written by the step's caller after the lock: N's reply lands over N+1's, whose requester never wakes; or the sequence word stored before the reply: the sanitizer reports the race |
| A reply before `wait` (programs suite, a stand-in handler) | an asked record completed before the file thread's `wait` reaches the caller, and a pause that ends the call as the file thread replies `wait`: each time the caller returns the reply, once | the requester sleeping before it checks its slot: it never wakes, and the test's deadline fails it |
| A signal while a record waits (programs suite) | a `SIGALRM` handler that calls `siglongjmp`, raised while a `read` is held at a stalled stand-in server, runs only after the reply; the read returns its bytes and the offset advanced once | the wait declared open: the handler leaves the call, and the offset advances with no read returned |
| No server hangs the session (programs suite, a stand-in server that stops answering its lane) | with one program's read held, another program's calls on `/tmp` and on a second server, and the shell, stay responsive; `SIGTERM` under its default action ends the first program | a file thread that waits for the lane's reply: the second program stops |
| A server's end (programs suite) | every record held on the connection answers `EIO`, and so does every later call on its files | the held records left held: the program never returns |
| A refused record | `EINVAL` and nothing changed | the operation's bound removed from the decoder: the fuzz target reports an index past the table |
| A request by names (host, stand-in grant) | a `stat` is one request and the grant's fid count is unchanged; a walk that stops runs nothing | the operation run after a walk that stopped: the wrong file's attributes |
| Stdio's buffer (programs suite) | `getc` over 1 MiB makes 17 read requests; a terminal's stream keeps `BUFSIZ` | the buffer left at `BUFSIZ`: 1,025 requests |

The measurements are `tools/erx bench posix` under HVF at one CPU and
on the board, the rows of [What each call costs](#what-each-call-costs)
on `/tmp` and on `/data`, before and after each package, with what a
recorded number must state.

## Order of work

Each package is measurable alone by the `posix` rows named. The order
follows the measurements: the first packages take the largest measured
legs with the least change, and each C package is preceded by a
throwaway change that measures what it is expected to remove. The
expected savings below are estimates from stamped legs until their
package is measured. The engine every core shares comes first, the
record, the gate, the cell, the waiting tables and the lanes
(packages 3 to 6); a stored tree's cache in the core comes after it
and only on its measurement (packages 7 and 8).

0. **Measure.** The `posix` file rows on `/data` on the board, with
   the card attached, split by leg as under HVF; the same rows on
   Linux's own F2FS on the same card; and a create, an unlink and a
   4 KiB write on `/data` under HVF, with the volume's step and the
   device's write for each.
1. **The two cheap changes.** The request by names, measured first as
   a throwaway `getattr` on `/tmp` and on `/data`; and `st_blksize`
   with stdio's buffer. Erlang, the `9p` profile, `liberx` and musl.
   Expected under HVF: 10 to 13 us off a `stat`'s 49 on `/tmp`, and 40
   to 60 us off its 170 on `/data`.
2. **F2FS keeps the data it read** (open decision 2, its first part).
   File data stays in the volume's block cache as a kind of its own,
   within a share of its own, least recently used first, in place of
   leaving at the next trim; and the call from the grant to the volume
   is measured as a plain message in a throwaway change. Erlang, the
   storage domain alone. Expected under HVF: 45 us off a 4 KiB
   `read`'s 155, and more on the board's card. If package 7 is built,
   the data's home moves to the core's pages, and the block cache's
   data kind goes with it.
3. **The gate, the record and the reply cell.** The Fiasco backend's
   gate row, the file thread, the record's layouts and generator,
   request slots, cells and their publication, the closed wait in
   `liberx`, with every record asked. Before the rest is written, a
   throwaway step answers `fstat` of an open with the real decoder,
   the open table and its bounds, and the row is measured under HVF
   and on the board against T + S.
4. **The program side with `/tmp`'s tree.** Descriptions, the file
   table, the memory tree; path calls are asked. Expected: the `/tmp`
   targets for every call on an open.
5. **The resolver in C.** The namespace table in the core; path calls
   on `/tmp` answered in the step. Expected: the `/tmp` targets for
   `stat`, `open`, a create and an unlink.
6. **Record lanes and the tree side at the storage domain**, with the
   tables of waiting records and a keeper that fills nothing, so every
   record is one message to the volume's process and the core holds a
   node, with the volume's hold on it, only while a fid holds it (open
   decisions 1 and 2, its second part). Measured first by a throwaway
   change that carries one operation, which also measures the bells
   and the cell. Expected
   under HVF: a `stat` on `/data` at about 50 us, the volume's steps
   of 44, one message to its process and the legs, where it is 170; a
   4 KiB `read` at about 30 us after package 2, the volume's step of
   25 and the same, where it is 155.
7. **Pages in the core** (open decision 2, its third part, taken on
   package 6's measurement): fills for reads, the share, and every
   write an `apply`. Expected: the `/data` read
   targets.
8. **Names and attributes in the core**, on the same decision.
   Expected: the `/data` targets for `fstat`, `stat` and `open`.
9. **Later, each after its measurement:** the release slice and EROFS
   images as stored trees of the runtime that mounts them; FAT; the
   runtime's own Erlang on the core's lanes; a file thread for each
   CPU of the run; the faster transports of open decision 4; a read
   that makes one copy; a mapping of a file's own pages, coherent
   between sessions; and, if open decision 3 is reopened by package
   6's write rows, buffered writes in F2FS with a design of their own.

Package 1 needs no decision, changes Erlang, `liberx` and musl only,
and fits release 0.2 as it is. Package 2 is Erlang in the storage
domain alone and reverses one stated choice, the block cache's
"metadata only", so it waits for the first part of open decision 2 and
fits 0.2 once that is taken. Packages 3 to 5 rest on the three
decisions taken and on nothing of erXos's kernel: 3 changes the
backend's gate row, the root's making of a gate and the stubs of the
calls, with no patch to Fiasco, and 4 and 5 run on that. Package 6
changes the domain library's connection and the backend's bind of a
bell to a thread, again with no patch to Fiasco, and needs open
decisions 1 and the second part of 2. Packages 7 and 8 change F2FS's
cache and add its holds for the core; they do not change what F2FS
promises about a cut, since every write is still written before it is
answered. Which of 3 to 8 a release 0.2 waits for is
[open decision 7](#open-decisions).

## Alternatives considered

* **A cache of answers in the program or the session.** It makes a
  repeated question free and leaves the first asking, every write and
  every copy at today's cost. It also needs what a cache away from
  its owner needs: a way to learn of every change by every other
  holder, an answer to who may see a cached answer after a narrowing,
  and offsets and closes that stay correct when the answer comes from
  somewhere the open is not. The core of the domain that serves a
  tree needs none of that, because every change passes it.
* **Speeding up only the session.** A core in the session with files
  of other domains left to the handler, the description's process and
  the connection. On `/data` the session is 22 % of a `stat` and 19 %
  of a `read`, so the call stays at three quarters of its cost and at
  hundreds of times Linux on the board.
* **Erlang only, with fewer hops.** The handler answering a data call
  itself takes a 4 KiB read on `/tmp` from 13.1 to 8.8 us under HVF
  (`bench/2026-12-05-copy-blocks-why/`), and in the one record that
  compares the two no request through the handler cost less than the
  `probe`'s 6.7 us: by the board's ratio to HVF, an inference, 50 to
  120 us for each call there, 25 to 60 times Linux. Packages 1 and 2
  are the part of this alternative worth having whatever else is
  built.
* **A stored tree's cache in Erlang, in the volume's process.** Every
  hit then costs E, about 30 us on the board by inference, before the
  lookup: 15 times a Linux `read` for a page that is in memory. Package
  6 measures what E is on that path, and the third part of
  [open decision 2](#open-decisions) is taken on it.
* **F2FS's lookup, allocation and transactions in C.** It would take
  E off the calls that change names. It would also put the code that
  decides what the medium holds, and that recovers it after a cut, in
  the language where an error is a memory error, and it would make
  the Erlang F2FS a second implementation. The core holds no decision
  about the medium, so the hot calls do not need it;
  [open decision 6](#open-decisions) keeps it for a measurement.
* **The Erlang tree kept, with a copy in C that it updates.** Every
  name and byte of `/tmp` would have two homes that must change
  together, and a program's write would still take the Erlang path.
* **The program calling the server itself for the calls on an open**,
  as a QNX client sends its I/O to the resource manager, with paths
  and opens left to the session. [Security](#security) says what it
  changes and what it saves; it is
  [open decision 5](#open-decisions).
* **Buffered writes in the core.** A write answered from the core's
  pages before its blocks reach the device takes the device's write
  off every write call. It needs one order between the keeper's fills
  and applies, the core's own changes to a page and to a size, and
  write-back, with a rule for which change a write-back's completion
  clears, and a change to what F2FS promises about a cut. Every write
  is an `apply` here; [open decision 3](#open-decisions) keeps the
  question for package 6's write rows.
* **A session thread that calls the server and waits.** One call in
  place of two bells, with no held record. A server that stops
  answering then stops the thread and every program's file calls with
  it, unless each server has a thread of its own in every session and
  each image a gate at each of them.
* **A reply kept until the record completes**, Fiasco's explicit reply
  capabilities. The program's thread would stay in its one call and a
  held record would need no cell. The kernel interface excludes it
  ("no erXos server defers a reply past its next receive",
  [design-kernel.md](design-kernel.md#ipc-gates)), and the cell does
  the same work with what exists;
  [open decision 4](#open-decisions) keeps it for a measurement.
* **A ring from the program to the session**, as Genode's packet
  stream and io_uring have. A ring pays when requests are batched or
  the server runs on another CPU. A POSIX call is one request whose
  caller waits, so a ring costs a wake each way: it is the channel,
  whose round trip is the 3.8 us measured. A call through a gate is
  the same hand-over in one kernel call each way. Between two cores,
  where neither may wait for the other, the lanes are a ring, and
  several programs' records share its wakes.
* **The program reading a tree's pages itself**, as a dataspace or a
  direct-access mapping allows. It would make a read cost no call, and
  it gives a narrowed program the pages of files its table does not
  reach unless every file is an object of its own. It is the fix the
  [watch list](todo-performance.md) names for the copies, to be
  weighed after the gate is measured.
* **A file server in a space of its own inside the session.** It would
  keep a memory error of the core away from the session's authority,
  at the cost of one more space for each session and a call between
  spaces for everything Erlang decides. It is the shape to return to
  if the core's C proves hard to keep correct.
* **A second resolver in C for programs only.** Two implementations of
  one decision.

## Decisions taken

Three decisions are taken, and the owning documents state them.

1. **`/tmp`'s tree is in the file core**, with `erx_ramfs_core` kept
   as the test oracle
   ([design-tmp.md](design-tmp.md#where-tmp-runs)).
2. **Path resolution has one C17 implementation that Erlang calls**,
   with the namespace table held by the core
   ([design-files.md](design-files.md#resolving-a-path)).
3. **The Fiasco backend carries a message through a gate for a file
   thread**: `erx_ipc_call` and `erx_ipc_reply_wait`, for words only
   ([design-fiasco.md](design-fiasco.md#message-gates)).

This design rests on the third more than a design with a second way in
would: the gate is the one way a record enters a core, and no form in
which the port's input task steps the core for a record frame on the
channel exists. Nothing of the decision changes, and a backend that
refused the two calls could run no program's file call.

## Open decisions

Seven decisions change what other documents have decided or what a
release holds. The design above is written with each taken as
recommended, and with the third part of decision 2 taken, which its
recommendation leaves to package 6's measurement.

1. **Whether a connection to a file server carries records between two
   file cores.** [design-domains.md](design-domains.md#connections)
   says a connection is two lanes and, for a display's client, a pixel
   area. This design adds, for a file server's client, two record
   lanes, a payload area of 1 MiB and two bells, each bound by its
   consumer to its file thread, which needs `BIND` passed to the
   consumer with its own bell. On Fiasco the root binds a doorbell
   another task holds to a thread only outside the root and driver
   bands ([design-fiasco.md](design-fiasco.md#urgency), "What reaches
   the urgent level"), so a file server in the driver band needs that
   rule to admit a file thread, which stays at its band's base level.
   What refusing costs, measured under HVF: every record on a file of
   another domain goes through both runtimes' Erlang, and of a
   `stat`'s 191 us on `/data` the session's 42 and the connection's 32
   stay, with the grant's 37 at the server; on the board that is about
   1 ms a call by inference. Recommendation: yes.
2. **Whether a file server keeps a stored tree's data in memory, and
   whether a C core in its domain reads other domains' records and
   holds the tree.** Three parts, each taken on its own, in this order:
   1. *File data in F2FS's block cache* (package 2).
      [design-storage.md](design-storage.md#the-metadata-cache) keeps
      metadata only
      ([Why a file's data is kept at its server](#a-stored-tree-and-its-file-system)).
      What refusing costs, measured under HVF: a device read on every
      read call, 45.6 us of a 4 KiB `read`'s 138. Recommendation: yes,
      now.
   2. *A C core at the storage domain that reads other domains'
      records* (package 6, with decision 1), with a keeper that fills
      nothing, so the core holds fids and the waiting records and
      every record is one message to the volume's process. The storage
      domain decodes every request in Erlang today, so this puts C that
      reads untrusted records into its trusted base
      ([Security](#security)). What refusing costs, measured under HVF:
      the grant's 37 us and the call from the grant to the volume, 18
      us, stay on a `stat` on `/data`. Recommendation: yes, after its
      throwaway measurement.
   3. *The core's pages, names and attributes* (packages 7 and 8). What
      keeping the tree's resident state in the volume's process instead
      costs: one process at the server on every call on a file in
      memory, E, estimated at 3 to 5 us under HVF and about 30 us on
      the board from one record in which the handler cost 2.9 us above
      the same answer in C. What taking it costs: about 1,200 lines of C
      by estimate, and the one-order rule for fills of
      [A stored tree and its file system](#a-stored-tree-and-its-file-system).
      Recommendation: decide after package 6 is measured, on the share
      of a resident call that the volume's process and its step still
      take; if F2FS's own step is most of it, decision 6's measurement
      comes first.
3. **Whether F2FS answers a write before its blocks reach the
   device.** Not proposed: every write is an `apply`, written before
   it is answered, as
   [design-f2fs.md](design-f2fs.md#what-is-durable-when) says ("a
   write's data blocks are written and answered before the state that
   maps them is adopted"). Answering from the core's pages would need
   one order between the keeper's fills and applies, the core's own
   changes to a page and to a size, and write-back, with a rule for
   which change a write-back's completion clears, a reservation of
   room so that `ENOSPC` reaches the write that meets it, and the
   power-cut harness's cases for a rename over a name. What refusing
   costs: a device write on every write call, 172 us for 4 KiB on
   `/data` under HVF against 18 us on `/tmp`, measured today, of which
   no record splits the device's share. Recommendation: measure a
   write's legs in packages 0 and 6; if the device's write is most of
   a write after package 6, give buffered writes a design of their own
   with that order.
4. **Whether to take the faster transports now.** A file thread that
   keeps its caller until a record completes would take about 2.6 us
   off each resident call on `/data` on the board and changes the
   kernel interface, which gives a thread one caller. One call between
   the two file threads in place of two bells would take 3.2 us off
   and makes a gate that two domains share. Both figures are estimates
   composed from rows measured on other paths, and no record measures
   the bells or the cell they replace. Recommendation: neither now.
   Build the lanes and the cell, measure package 6, and decide each on
   its measured share of what is left.
5. **Whether a program calls a file server itself for the calls on an
   open.** Paths and opens would stay in the session, so a server
   would hold no program's namespace. It would take about 8 us and one
   copy off each resident call on an open on `/data` on the board, an
   estimate composed from measured rows. Its price
   ([Security](#security)): a gate and an area for each program at each
   server, which only the system domain can make, at each program's
   first open there; the open-file description and its offset at the
   server, with a message to the server in a spawn that hands an open
   on; a round trip to the server before the session takes a file
   away, ends a lock or lets a mapper claim a file; and F9 and the rule
   that no gate joins two domains as written, while P1's guarantee
   holds on a new argument. Recommendation: not now. Decide after
   package 6 is measured, against decision 4's transports, which take
   part of the same wakes off for less.
6. **Whether any of F2FS moves to C.** Not proposed. After package 6 a
   create, an unlink and a rename on `/data` cost the legs, one
   process and F2FS's own step, which no record times; a lookup's
   step is 22 us under HVF, about 220 us on the board by inference.
   Recommendation: measure that row in package 0 and again after
   package 6, set a budget for it then, and look first at what the
   step decodes on every call.
7. **Which packages release 0.2 waits for.** Recommendation: 1, which
   needs nothing else, and 2 once the first part of decision 2 is
   taken, which together take the largest measured legs on `/data`
   with Erlang alone; and 3 to 5, which make `/tmp` and every
   program's first steps fast and rest on decisions already taken.
   Package 6 follows if decision 1 and the second part of decision 2
   are taken in time. Packages 7 and 8 follow the release, on the
   third part of decision 2, which waits for package 6's measurement.

## What changes in the owning documents

The three decisions taken are stated where they live:
[design-tmp.md](design-tmp.md#where-tmp-runs) (the tree's home),
[design-files.md](design-files.md#resolving-a-path) and its F9 (the
resolver, and the gate as a program's way to its session),
[design-programs.md](design-programs.md#invariants) P1 and
[Descriptors and files](design-programs.md#descriptors-and-files)
(the gate, the record and the close a program sends),
[design-runtime.md](design-runtime.md#cpus-and-threads) (the file
thread) and
[design-fiasco.md](design-fiasco.md#message-gates)
(the gate on Fiasco, FD3 and the call table). Each cites this document
for the construction, and the sections of
[design-tmp.md](design-tmp.md), [design-programs.md](design-programs.md)
and [design-files.md](design-files.md) that describe the path through
the handler and the grant say which form they describe. The record's
layouts and the profile's marks enter
[design-abi.md](design-abi.md#program-protocol) with their generator.
Once an open decision is taken, these are the edits it brings; none is
made before.

| Decision | Document | What changes |
| --- | --- | --- |
| 1 | [design-domains.md](design-domains.md#connections) | a connection to a file server has two record lanes, a payload area and two bells bound to file threads; a consumer holds `BIND` on its own record bell |
| 1 | [design-files.md](design-files.md#invariants) | F1 and F2 are checked by the server's core for a server record as the funnel and the grant check them for a term; F4's bounds name records in flight on a lane; F10 names a core's fid, which ends at its clunk, its grant's end or its connection's; a description of a file of a stored tree is a record of the session's core |
| 1 | [design-system.md](design-system.md#the-domain-library) | the domain library makes and installs the record lanes with the connection |
| 1 | [design-fiasco.md](design-fiasco.md#urgency) | a bind of a doorbell another task holds to a file thread, which stays at its band's base level, in every band |
| 1, 2 (second part) | [design-runtime.md](design-runtime.md#cpus-and-threads) | a runtime that serves a stored tree has a file thread |
| 2 (first part) | [design-storage.md](design-storage.md#the-metadata-cache) | "Metadata only" goes: a file's data is kept at its server, as a kind of the block cache with a share of its own |
| 2 (second part) | [design-f2fs.md](design-f2fs.md#one-process-owns-a-volume) | the volume's process is its tree's keeper: it takes the core's `apply`s and settles each change in one step before it answers; a grant's change is settled too |
| 2 (second part) | [design-f2fs.md](design-f2fs.md#the-interface) | the core is one holder of the volume's holds, with one hold for each node it has resident, placed at the settle or fill that made it resident and released after its drop |
| 2 (third part) | [design-files.md](design-files.md#serving-the-erx_fs-behaviour) | a stored tree's resident state is its file system's, filled and settled by it alone; the keeper's needs and fills |
| 2 (third part) | [design-f2fs.md](design-f2fs.md#one-process-owns-a-volume) | a read's blocks are filled into the core |
| 2 (third part) | [design-storage.md](design-storage.md#the-metadata-cache) | a file's data moves to the core's pages within the tree's share, and the block cache holds metadata alone again |
| 4 | [design-kernel.md](design-kernel.md#ipc-gates), [design-domains.md](design-domains.md#connections) | held callers; or a gate two domains share |
| 5 | [design-files.md](design-files.md#invariants), [design-programs.md](design-programs.md#invariants), [design-domains.md](design-domains.md#connections), [design-system.md](design-system.md#invariants) | F9, P1, "no capability passes between two domains" and A1 |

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
  commit `4a3ea6d`: `bench/pi4-4gb-2026-12-06-session/`,
  `bench/pi4-4gb-2026-12-05-session/`,
  `bench/pi4-4gb-2026-12-05-l4re/`, `bench/2026-12-04-doorbell/`,
  `bench/2026-12-05-posix-rows/`, `bench/2026-12-05-copy-blocks-why/`,
  `bench-investigations/2026-12-05-stat-cost/` with its `hacks/` and
  `fixes/`, `bench-investigations/2026-12-05-c-answer/` and
  `bench-investigations/2026-12-05-data-legs/`.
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
