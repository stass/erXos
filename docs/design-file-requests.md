# File requests: a program's file call as one cheap request

A native program's file call is a request to its session
([design-programs.md](design-programs.md#descriptors-and-files),
[design-files.md](design-files.md#native-clients-liberxs-file-client)).
This document designs what that request is and who answers it, so that
a `stat`, an `open`, a `read`, a `write` or a `close` of a file the
session itself holds costs about one protected call and the copies of
its bytes, at the first touch of a file as at the thousandth. It states
what each common call costs today, the least it could cost and a
target, on QEMU under HVF and on the Raspberry Pi 4, and it keeps
POSIX's behaviour and the authority rules of the two documents above,
which own descriptors, the file protocol and the namespace. `/tmp`'s
tree is [design-tmp.md](design-tmp.md)'s, and the kernel interface on
Fiasco is [design-fiasco.md](design-fiasco.md)'s. How other systems
make these calls cheap is surveyed in
[research-fast-file-path.md](research-fast-file-path.md).

The design is a document of its own because it crosses those four and
because three of its parts change what they have decided. Those three
are [open decisions](#open-decisions); until each is taken the owning
document stands as written, and
[What changes in the owning documents](#what-changes-in-the-owning-documents)
lists the edits each brings. Two parts wait for no decision and are
part of the owning documents: a file request that names its node by
names instead of a fid
([design-files.md](design-files.md#operands-by-names)), and
`st_blksize` with a stdio buffer of that size
([design-programs.md](design-programs.md#descriptors-and-files)).

Decisions every reader of this document needs:

* **A file call is one fixed record.** The request and its reply are
  fixed binary layouts declared in `abi/erx_abi.txt`; the `file` and
  `local` cases leave the program protocol's term grammar
  ([The file record](#the-file-record)).
* **The session's file core answers it.** A C17 functional core in the
  session's runtime holds each program's open table, the open-file
  descriptions of the files it holds, `/tmp`'s tree and the path
  resolver. One **step** takes a record and returns its reply; it never
  waits ([The file core](#the-file-core)).
* **What can wait, or is Erlang's, is asked.** A step that cannot
  answer returns `ask` with one of four reasons and changes nothing;
  the handler then serves the record as it serves a file request today
  ([Asking](#asking)).
* **One step, two ways in.** By the **file gate**, the calling thread
  makes one kernel IPC call to the session's file thread, which steps
  the core and replies. By the **channel**, the port driver's input
  task steps the core for a record frame. Without the gate, which on
  Fiasco is the third open decision, the channel is the only way in
  and nothing else differs ([The two ways in](#the-two-ways-in)).
* **No cache, so no first time.** Nothing is copied to be answered
  from later and nothing is invalidated: an answer comes from the one
  place the file's names, attributes and bytes are kept, so a file
  costs the same the first time it is touched as afterwards.
* **Authority does not move.** A path is resolved over the program's
  own table at every call, an open number is looked up in the calling
  image's own table, and the image is named by the gate the call came
  through or the channel the frame came on, never by the record
  ([Security](#security)).
* **Files of another domain's server keep their path** through the
  handler, an open-file description's process and the session's
  connection, since such a server can make a request wait. They gain
  the request by names, and their cost on the board is not yet
  measured ([Order of work](#order-of-work)).

## The problem

On a Raspberry Pi 4 a `stat` of a file in `/tmp` takes 427 us where
Linux on the same board takes 1.7 us, and a copy of 16 MiB takes 291 ms
where Linux takes 27 ms. A command that looks at a few hundred files is
visibly slow.

### The measurements

**The board.** Raspberry Pi 4 (4 GB), ARM clock fixed at 1.5 GHz
(`force_turbo=1`), `tools/erx bench posix`, p50 of each row, the files
in `/tmp`, which is memory on both systems. erXos is master `f3ebe9d96`
on Fiasco, built with Homebrew clang 23.1.3 at the landing profile,
trace rings off; Linux is the vendor kernel 6.18.50-v8+ with the same
program linked statically against Alpine's musl 1.2.6, `performance`
governor. The record is `board/2026-12-05-posix-rows/` of the history
repository, `~/erxos-history` at commit `2da080a`, as are all the
records below.

| Call | erXos | Linux | Ratio |
| --- | --- | --- | --- |
| `stat` | 426.6 us | 1.74 us | 245 |
| `open` | 384.0 us | 2.15 us | 179 |
| `close` | 208.6 us | 1.04 us | 201 |
| `fstat` | 184.9 us | 0.85 us | 217 |
| `read`, 4 KiB | 168.3 us | 2.00 us | 84 |
| `write`, 4 KiB | 173.0 us | 2.11 us | 82 |
| `read`, 64 KiB | 256.0 us | 23.4 us | 10.9 |
| `write`, 64 KiB | 277.3 us | 15.2 us | 18.2 |
| 16 MiB read in 64 KiB calls | 114.1 ms | 8.42 ms | 13.6 |
| 16 MiB written in 64 KiB calls | 116.5 ms | 11.23 ms | 10.4 |
| 16 MiB copied in 64 KiB calls | 291.3 ms | 27.0 ms | 10.8 |

The kernel is not the cost. On the same board a kernel call that does
nothing takes 185 ns against Linux's 611 ns, a wake of a thread on the
same CPU 1.06 us against 15.7 us, and a call to the root service from
another space, answered on the caller's CPU, 1.61 us
(`bench/pi4-4gb-2026-12-05-session/`, erXos `d602ae50c`). L4Re's own
call between two tasks on that board is 1.06 us (a mean;
`bench/pi4-4gb-2026-12-05-l4re/`).

**Where a `stat` spends its time.** QEMU 11.1.3 `virt` under HVF, one
CPU, on an Apple M3 Max (Mac15,9), Homebrew clang 23.1.3, landing
profile, `erx.trace=0`, master `f3ebe9d96`; 11,001 stats stamped along
their path, means (`bench-investigations/2026-12-05-stat-cost/`). The
legs sum to 45.1 us with the stamps in place; the unstamped p50 is
41.8 us.

| Leg | us |
| --- | --- |
| the program's encode, the lane, the doorbell, the session's wake, the port's input task, the funnel, the decode, to the handler | 2.5 |
| the handler's step and the path call's process | 6.4 |
| the resolution of the path | 3.8 |
| one exchange with `/tmp`'s grant: `walk`, `getattr`, `clunk` | 20.6 |
| the answer to the handler, its step and the reply's encoding | 7.1 |
| the session's tail and park, the program's executor, the requester | 4.8 |

Inside the grant exchange the `walk` and the `clunk`, the life of a fid
made for one call, cost about 11 us against the `getattr`'s 3 (stamped
shares; `hacks/` of the same record). Master also keeps one path
call's process for each handler and encodes a reply once, which takes a
`stat` from 45.0 to 41.1 us (`fixes/`, on base `dc6926952`). The
board runs the same path about ten times slower: every file row is 10
to 14 times its HVF p50, while rows that are only kernel and C are 6 to
8 times.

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

Three facts follow from it.

1. The work is small. The answer, the doorbell and both copies of
   4 KiB are about 1 us together; a 4 KiB `pread` costs 0.2 us more
   than the `probe`.
2. The cost is the way through the session's runtime. Even with every
   Erlang process gone, a request costs 3.8 us, and its largest leg,
   1.95 us, comes after the reply is written: the session's scheduler
   ends its port task, finds nothing to run, prepares to sleep and
   parks, and only then does the kernel return to the program
   ([The scheduler's leg](#the-schedulers-leg)).
3. A term costs more than the request it carries. `fstat` is 1.6 us
   above the `probe` because the program checks, decodes and converts
   a map of fourteen keys.

The record infers the board's figures at seven times HVF's: about 27 us
for the `probe` and 38 us for `fstat` and `stat` answered in C. That
is an inference, not a board measurement, and it is still 13 to 45
times Linux.

### The least a call needs

A file call needs one entry into whatever protects the file from the
caller, the lookup, and one copy of its bytes. Linux pays a system call
and a copy between its page cache and the caller. erXos's programs are
protected from their session by a space, so the least is one call to a
thread of the session and one copy: 0.25 us for the call under HVF
(`nullcall.root-cross-space` on the service's CPU,
`bench/2026-12-04-doorbell/`) and 1.61 us on the board, against the
3.8 us and the inferred 27 us of the channel's round trip.

### What other systems do

[research-fast-file-path.md](research-fast-file-path.md) has the
survey. Two of its points shape this design.

* **The open file's state lives at the server.** In QNX an `open`
  returns a descriptor "which is used to direct all further I/O
  requests to that resource manager", and the open control block
  "is contained within the resource manager", where "the filesystem
  keeps the current seek point"; descriptors made by `dup` and those
  a child inherits "refer to the same OCB" (QNX SDP 8.0, System
  Architecture, "File descriptor namespace" and "Open control
  blocks"; [References](#references)). The research record marks the
  first as unverified; the pages cited here state it.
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
copies of the payload, 12.1 and 12.7 us stamped under HVF, of which
the transport is 6.0, the handler's steps and its copy 2.0 and the
description and the grant 4.1 to 4.8
(`bench/2026-12-05-copy-blocks-why/`, master `dfac094ba`). A path call
adds the resolution, in Erlang over the program's narrowed table
(`otp/erts/preloaded/src/erx_path.erl`, `prim_file:erx_call_at/3`),
and a fid made and ended around its one request.

Two smaller facts cost programs requests they need not make. `fstat`
reports `st_blksize` 0 (`liberx/program/file.h`: "the protocol carries
neither"), and musl gives every stream a buffer of `BUFSIZ`, 1,024
bytes (`musl/include/stdio.h`, `musl/src/stdio/__fdopen.c`), so a pass
over a 16 MiB file with `getc` or `getline` is 16,384 read requests.

## The construction

A program's file request is a fixed **record**. The session's **file
core** holds what the request is about and answers it in one **step**
that never waits. The step is reached two ways, by a kernel IPC call
from the calling thread and by the channel, and a record the core
cannot answer is **asked** of the handler, which serves it as it does
today.

```text
  program (a sub-space of the session)        session (ERTS, user mode)
  +--------------------------+   IPC call    +---------------------------------+
  | read(fd, buf, n)         |-------------->| file thread: wait, step, reply   |
  |  liberx: descriptor ->   |<--------------|        |                         |
  |  open number; one record |    reply      |        v                         |
  |                          |               | file core (C17, one lock)        |
  |  on `ask`: the same      |   channel     |  images: open tables, cwd, table |
  |  record on the channel   |-------------->|  descriptions: node, offset,     |
  |                          |  (a frame)    |    flags, shares                 |
  +--------------------------+               |  trees: /tmp's nodes and pages   |
        ^        data area: 64 KiB slots,    |  resolver                        |
        +------- mapped by both ------------>|        ^                         |
                                             | port input task: step; an asked  |
                                             | record goes to the handler       |
                                             | Erlang: prim_file's NIF, the     |
                                             | grant for other domains          |
                                             +---------------------------------+
```

### The file record

A request record holds an operation from a closed set, the caller's
request slot and a sequence number, and the operation's arguments as
plain fields: an open number, an offset, a count, flags, a mode, a
data slot and the lengths of at most two paths. A path's bytes and a
write's bytes lie in the caller's data slot, as a write's bytes do
today; a record holds no address. A reply record holds a status, which
is 0, an errno or `ask` with its reason, one value (a count, an open
number or an offset), and for `getattr` and `stat` the attributes as
one fixed layout with a mask of the fields the server gave, where the
term grammar has a map of fourteen optional keys. A read's bytes, a
directory's entries and a link's text come back in the data slot.

The operations are a program's file operations. They are the ones the
program protocol has as `file` and `local` cases (`lopen`, `lcreate`,
`read`, `write`, `pread`, `pwrite`, `getattr`, `clunk`, `readdir`,
`mkdir`, `unlinkat`, `renameat`, `stat`, `access`, `chmod`, `truncate`,
`fsync`, `ftruncate`, `fchmod` and `seek`) and the ones
[design-files.md](design-files.md#native-clients-liberxs-file-client)
gives a program that the grammar does not carry yet: links, `statfs`,
extended attributes, the times, the working directory, and `close`,
`lock` and `getlock` for record locks. The records replace those
cases, and the term grammar keeps every other request of a program.

Both layouts and the operation set are declared in `abi/erx_abi.txt`
with the other fixed layouts. The generator derives the C structures
and their offsets, the decoder with its bounds (the operation, each
slot against the program's slots, a count against 65,536, a path's
length against `prog_path_max` and the slot), the builder of the
request term the handler's core takes for an asked record, and the
encoder of the reply the handler gives. So one declaration is the
grammar on both ways in and on both sides, and no hand-written decoder
reads a record.

A record is read once. At the gate the kernel copies its words out of
the caller's UTCB into the file thread's; on the channel the input
task copies it out of the lane, as it copies every frame. A path is
copied out of the slot once, before anything looks at it, and resolved
from the copy, so a program cannot change a path between its check and
its use. A write's bytes are not interpreted, so a program that
rewrites its slot during the call changes only what its own file
receives.

### The file core

The file core, `erx_file_core`, is C17 with no kernel call, no global
state and no wait: it builds for the host and is tested and fuzzed
there. A runtime has one, under one lock. It holds:

* **images.** For each program image: its open table, from open
  numbers to descriptions or to the mark `asked`; its narrowed
  namespace table and working directory; its user and group; where
  the session maps its data area and how many slots it has; one bit,
  `unlock`, set once the program has taken a record lock; and for
  each request slot the last sequence number run and its reply. The
  port driver makes an image's entry when it makes the image's channel
  and ends it when the port closes, so an image's entry lives exactly
  as long as its channel.
* **descriptions.** An open-file description of a file the core holds:
  the node, the offset, the status flags, the access mode and a count
  of the opens that share it. This is POSIX's open-file description
  and QNX's open control block, kept where the file is.
* **trees.** The nodes of the trees this runtime holds: for `/tmp`,
  each node's kind, attributes, entries or pages or link text, and the
  count of what holds it, with the charges and the cap of
  [design-tmp.md](design-tmp.md#data-model). A chunk is one page, and
  nodes, entries and descriptions are cut from pages too. The core
  keeps a reserve of pages. A step that needs more than the reserve
  holds returns `short` with the count and has changed nothing; its
  caller takes the pages from the domain's private memory outside the
  lock, hands them to the core and runs the step again, and whole
  pages a step frees leave by the caller the same way. So a step never
  calls the kernel and never stops half-way for want of memory, and
  the cap bounds the pages.
* **the resolver.** [Resolving a path](design-files.md#resolving-a-path)
  as one C17 function over a table, a working directory and a path
  ([One resolver](#one-resolver)).

`erx_file_step(core, image, record, now)` decodes the record, runs it
and returns the reply, or `ask`, or `short`. It reads and changes only
the core and the
image's data slot, takes the time as an argument, and finishes within
a bound set by the record: a copy of at most 64 KiB, a lookup that is
logarithmic in a directory's entries for each of a path's names, and
the three steps [design-tmp.md](design-tmp.md#concurrency) lists that
grow with what is stored (a truncation, a rename of a directory, the
freeing of a node). Every decision of the step is the core's own
state, so two steps never need each other's order arranged by a
caller: the lock orders them.

### Asking

A step that cannot answer returns `ask` and has changed nothing. The
reasons are a closed set:

| Reason | When | Who answers |
| --- | --- | --- |
| `outside` | the open is marked `asked`, or the path leaves the trees the core holds | the handler, through the open-file description's process or the path call's process, as today |
| `mapped` | the record reads or changes the bytes, the size or the offset of a file the session has mapped shared | the file's mapper, through the handler ([design-files.md](design-files.md#shared-mappings)) |
| `lock` | the record is `lock`, `getlock` or the `close` that exists for the lock rule | the handler and the tree's lock table ([design-files.md](design-files.md#locks)) |
| `unlock` | the record is a `clunk` and the image's `unlock` bit is set | the handler, which releases the program's locks on the file and closes the open through the core, in that one turn |

The marks that make a step ask are set only by the session's Erlang:
the mapper marks a node while it holds the file's object, and the
handler sets `unlock` when the lock table grants the program a lock.
No record of a program sets or clears one.

The handler serves an asked record as it serves a file request today,
and reaches the core for what the core holds: it reserves and frees
the number of an open it holds itself, shares an open with another
image at a spawn or a fork, closes an open, sets a program's table and
working directory, and reads and sets a description's offset for the
mapper. An open the handler holds is still an entry of the image's one
open table, marked `asked`, so the core gives out every open number
and a number names one thing.

### The two ways in

**The file gate.** The session's runtime has one **file thread**, a
worker that does nothing but wait at the session's file gates, step
the core and reply. The port driver makes one gate for each image when
it makes the image's channel (`erx_gate_create`), binds it to the file
thread with the image's number as its label (`erx_gate_bind`), and
passes it into the image's space with the right to call and no other
(`erx_cap_pass`). A file call is then one `erx_ipc_call` by the
calling thread: the record's words go in the message, the file thread
takes them with the gate's label (`erx_ipc_wait`), steps the core
under the label's image and answers with `erx_ipc_reply_wait`, the one
kernel call that both replies and waits for the next caller. These are
the calls of [design-kernel.md](design-kernel.md#ipc-gates) as
written: a gate bound to a worker, one gate for each client so the
label is the client, and a caller that is a worker, as every thread of
a program that makes a file call is. The message has no item and
neither side reserves a slot for one, so no capability passes
([design-kernel.md](design-kernel.md#passing-capabilities)).

The file thread is a worker, so it sits at seat 0 of the session's
run ([design-runtime.md](design-runtime.md#cpus-and-threads)). On
Fiasco a program's threads, workers too, take their seats in the same
run, their domain's (`liberx/backend/fiasco/service.c`,
`service_sched_param`), so a call and its reply stay on one CPU unless
the calling thread set its affinity. A session runs at the base level
or the app level and its programs at the app level, and on Fiasco a
thread that leaves a wait takes its CPU at once from a thread of its
own priority or a lower one
([design-fiasco.md](design-fiasco.md#bands)), so the file thread runs
as soon as it is called. A call from a thread on another CPU costs a
wake across CPUs each way, 8.1 us on the board
(`nullcall.root-cross-space` from another CPU), and is on the
[watch list](todo-performance.md).

**The channel.** A record is also a frame of the channel, told from a
term by its first byte. The port driver's input task copies it out of
the lane and steps the core with the port's image. An answer goes on
the inbound lane as a reply record, with the doorbell the lane asks
for, and no Erlang process runs. An asked record is delivered to the
handler as the request term its core takes today, built from the
checked record, with the reason; the handler's reply is encoded as a
reply record. A record frame takes its request slot and a credit as
every request does
([design-programs.md](design-programs.md#the-channel)).

**Which way a call takes.** `liberx` calls its image's gate, which its
startup message names. When the gate answers `ask`, `liberx` sends the
same record on the channel and waits in its request slot as for any
request. It skips the gate for a record that can only be asked: one on
an open the channel's reply gave it, and the lock operations. That
saves a call and decides nothing: both ways reach the same step with
the image the session named, so a record sent the other way gets the
same answer.

On Fiasco the gate is [the third open decision](#open-decisions):
until it is taken the backend refuses `erx_ipc_call` and
`erx_ipc_reply_wait` (`liberx/backend/core/refused.c`). Without the
gate a runtime has no file thread, a startup message names no gate,
and `liberx` sends every record on the channel. Nothing else of this
design differs, and [the order of work](#order-of-work) builds it that
way: the core is answered on the channel first and the gate comes
last.

**A call runs once.** A record carries its request slot and a
sequence number that `liberx` raises for every call on the slot. A
step that answers keeps the number and the reply in the image's entry
for that slot; a step that asks keeps nothing. A record whose number
is the slot's last is answered with the kept reply and runs nothing.
The channel delivers a frame once, so this matters at the gate: on
Fiasco a pause of the program's space ends a blocked call with a
cancel status, and `liberx`'s stub makes the call again after the
resume ([design-fiasco.md](design-fiasco.md), "The pause"). If the
file thread had taken the first call, the second is answered from the
kept reply, so a `write` at the description's offset lands once and a
`read` advances it once.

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
let the requester run, and wind down afterwards. On Fiasco a session's
scheduler at the base level keeps its CPU from a program at the app
level until it blocks ([design-fiasco.md](design-fiasco.md#bands)), so
it cannot let the requester run first without a kernel call that hands
the CPU to a thread of another space, which the kernel interface does
not have. The file gate has exactly that order: the file thread's
reply and its wait are one kernel call, and it has nothing to wind
down. So file calls leave the leg, and the leg stays for the frames
that remain on the channel: asked records, spawns, signals and
terminal calls. It is on the
[watch list](todo-performance.md) with the stamps that split it (at
the port task's return, at `scheduler_wait`'s entry, before
`erx_park`, and at the park's entry to the kernel), and a change to
ERTS follows only from what they show.

### The trees the core holds

The core holds the trees its runtime serves from memory it owns. The
first is `/tmp`'s. The release slice, which `prim_file`'s NIF already
reads in C ([design-files.md](design-files.md#namespaces)), is the
second, a later package ([Order of work](#order-of-work)). The set is
closed: a tree whose request can wait for a device or for another
domain is never in the core, because a step never waits.

With the tree in the core, `/tmp` has one owner for programs and for
Erlang:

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

`erx_ramfs_core`, the tree's pure Erlang step, stays in the tree as the
oracle the core is tested against, and ships in no image.

### One resolver

A path call is answered in the step only if the step can resolve the
path, and a second resolver for programs beside `erx_path` would be
two implementations of one decision. So the resolver is one C17 pure
function with `erx_path`'s contract: given a table, a working
directory, a path and where it stands, it returns the next action, a
run of names to walk on an entry, a link to read, or the place it
reached. The core runs it to the end when every action lies in a tree
it holds, and returns `ask` with `outside` when one does not. Erlang
calls the same function through `prim_file`'s NIF and performs each
action against a server as `erx_file_remote` does today
([design-files.md](design-files.md#erlang-clients-prim_file-and-erx_file_remote)).
A namespace table is then a value the core holds, replaced whole at a
mount, a bind or an unmount, and a program's narrowed table is another
such value, set by its handler.

### How each requirement follows

| Requirement | How it holds |
| --- | --- |
| One offset for every descriptor, thread and program that shares an open | an `open` makes one description in the core; `dup` costs no request; a spawn, a fork and a passed descriptor add a share to the same description; steps run one at a time under the core's lock, so two reads through one description get different bytes and the offset advances by both counts |
| `O_APPEND` | the step that writes sets the offset to the node's size first, inside the same step as the write |
| Unlink while open | a node lives while a name, a description or a grant's fid holds it; its pages and its charge go when the last holder does |
| `rename` | one step, so every observer sees the old name or the new and never neither |
| Record locks end at a close | once a program has taken a lock its `unlock` bit is set, every `clunk` of its opens asks, and the handler releases the locks and closes the open in one turn; the `close` of a descriptor that leaves its open other references is sent only for this rule and always asks |
| A shared mapping stays coherent with descriptors | while the session maps a file shared its node is marked; every record that reads or changes the file's bytes, size or an offset on it asks, and the mapper, which takes one such request at a time, reads and sets the description's offset through the core ([design-programs.md](design-programs.md#invariants), P14) |
| Authority is checked at resolution | a path call resolves over the calling image's own table and working directory in the step; a table change takes effect at the next call |
| Rights of a handle are checked where it is used | an open number is looked up in the calling image's table; the access mode is fixed at the open and checked at every read and write |
| The session can take a file away | the handler closes any open through the core and ends an image's entry with its channel; a deleted gate fails every later call |
| A hung server hangs no one else | the core holds no tree that can wait; a record for such a file is asked, and the handler waits on no server ([design-programs.md](design-programs.md#invariants), P3); the file thread waits only at its gates, and its one other kernel call is for pages |
| A frame or a call reaches only its image | one gate and one channel for each image; an `exec` gives the new image its own and deletes the old ([design-programs.md](design-programs.md#invariants), P11) |
| Text from a program is escaped at a sink | the core shows no text: a name is bytes of a tree, and whatever logs a program's file error goes through that sink's escaper as before |

### Requests by names, and stdio's buffer

Two changes need none of the above and no decision.

**A request that names its node by names.** In the file protocol a
request may name its node by a fid and a list of names instead of a
fid made for it, so a `stat`, an `unlink`, a `mkdir`, a `rename`, a
`chmod` or a `readlink` by path is one request that makes no fid, no
owner's monitor and no clunk
([design-files.md](design-files.md#operands-by-names)). It serves
every client of every server: the Erlang clients, the handler's path
calls on files of other domains, and a program's path calls for as
long as they go through a grant. The stamped shares put a fid's life
at about 11 us of a `stat`'s 25 us exchange under HVF; the saving is
estimated at 10 to 13 us of a `stat`'s 41 and is measured by a
throwaway change before it is built.

**`st_blksize` is one request's largest payload**, 65,536, for every
regular file and directory, and `liberx` fills it in from that
constant, since it is a fact of the program's file protocol and not of
a server. A stdio stream on a regular file takes a buffer of that size
at its first read or write, as FreeBSD's does; a stream on a terminal,
a pipe or a socket keeps `BUFSIZ`, and `setvbuf` overrides either. A
pass over a 16 MiB file with `getc` is then 256 read requests and not
16,384
([design-programs.md](design-programs.md#descriptors-and-files)).

## What each call costs

The targets are for a file in `/tmp` with all three decisions taken
and the call made through the gate. Each is a sum of parts, and a
target, not a forecast, until its package is measured:

* **T, the call.** One IPC call to a thread of another space and its
  reply on the caller's CPU: 0.25 us under HVF and 1.61 us on the
  board, both measured as the root service's null call from another
  space.
* **S, `liberx` and the step.** The descriptor's lookup, the record,
  the open table and the node: estimated at 0.15 us under HVF and
  0.6 us on the board for a call on an open. A path adds its copy and
  one lookup for each name: estimated at 0.3 us and 1 us more for
  three names.
* **C, the copies.** A read copies the tree's pages into the slot and
  the slot into the caller's buffer, and a write the other way: two
  copies where the least is one. Two copies of 4 KiB are 0.2 us under
  HVF (measured in the C-answer record) and are estimated at 2 us on
  the board. For 64 KiB the second copy, between two warm buffers, is
  estimated at 2 us under HVF and 20 us on the board, from Linux's
  own 64 KiB rows, which make one copy.

"Today" is p50. Under HVF it is the tree with the two fixes
(`bench-investigations/2026-12-05-stat-cost/fixes/`, branch tip
`77dd3d1df` on base `dc6926952`) for `stat`, `fstat`, `open`, `close`
and the reads, and `bench/2026-12-05-posix-rows/` (erXos `4b90e65b7`)
for the writes, the 16 MiB rows and `create-unlink`; Linux under HVF
is that record's Alpine guest, its stock `virt` kernel and a static
musl program, on the same host. On the board both are the record of
[The measurements](#the-measurements). "Least" is T for each call the
row makes plus one copy of its bytes, the copy taken from Linux's row
less its `fstat`; it leaves out the lookup, which is small on both
systems.

**QEMU `virt` under HVF, one CPU, Apple M3 Max, QEMU 11.1.3.**

| Call | Today | Target | Linux | Target over Linux | Least |
| --- | --- | --- | --- | --- | --- |
| `fstat` | 14.6 us | 0.5 us | 0.125 us | 4.0 | 0.25 us |
| `stat` | 41.1 us | 0.8 us | 0.25 us | 3.2 | 0.25 us |
| `open` | 39.1 us | 1.0 us | 0.29 us | 3.4 | 0.25 us |
| `close` | 19.9 us | 0.5 us | 0.17 us | 3.0 | 0.25 us |
| `read`, 4 KiB | 12.4 us | 0.7 us | 0.21 us | 3.4 | 0.35 us |
| `write`, 4 KiB | 13.0 us | 0.8 us | 0.29 us | 2.7 | 0.4 us |
| `read`, 64 KiB | 19.2 us | 4.0 us | 1.79 us | 2.2 | 1.9 us |
| `write`, 64 KiB | 20.6 us | 4.5 us | 2.29 us | 2.0 | 2.4 us |
| 16 MiB read in 64 KiB calls | 10.07 ms | 1.3 ms | 0.61 ms | 2.1 | 0.65 ms |
| 16 MiB copied in 64 KiB calls | 27.65 ms | 4 ms | 2.43 ms | 1.6 | 2.5 ms |
| a new small file visited | 112.5 us | 3.0 us | 0.92 us | 3.3 | 1.1 us |
| 1,000 files created and unlinked | 139.3 ms | 2.5 ms | 1.56 ms | 1.6 | 0.75 ms |

**Raspberry Pi 4 at 1.5 GHz.**

| Call | Today | Target | Linux | Target over Linux | Least |
| --- | --- | --- | --- | --- | --- |
| `fstat` | 184.9 us | 2.5 us | 0.85 us | 2.9 | 1.6 us |
| `stat` | 426.6 us | 3.5 us | 1.74 us | 2.0 | 1.6 us |
| `open` | 384.0 us | 4.0 us | 2.15 us | 1.9 | 1.6 us |
| `close` | 208.6 us | 2.5 us | 1.04 us | 2.4 | 1.6 us |
| `read`, 4 KiB | 168.3 us | 4.5 us | 2.00 us | 2.3 | 2.8 us |
| `write`, 4 KiB | 173.0 us | 5.0 us | 2.11 us | 2.4 | 2.9 us |
| `read`, 64 KiB | 256.0 us | 45 us | 23.4 us | 1.9 | 24 us |
| `write`, 64 KiB | 277.3 us | 37 us | 15.2 us | 2.4 | 16 us |
| 16 MiB read in 64 KiB calls | 114.1 ms | 14 ms | 8.42 ms | 1.7 | 8.6 ms |
| 16 MiB written in 64 KiB calls | 116.5 ms | 17 ms | 11.23 ms | 1.5 | 11.4 ms |
| 16 MiB copied in 64 KiB calls | 291.3 ms | 40 ms | 27.0 ms | 1.5 | 27.4 ms |
| a new small file visited | 1,188 us | 15 us | 6.9 us | 2.2 | 7.6 us |

The row "a new small file visited" is a `stat`, an `open`, a `read` of
4 KiB and a `close` of a file the program has not touched since it was
made. erXos has no cache to warm, so the row is the sum of its four
calls, today and at the target. Linux's figure is the sum of its four
rows, which its name cache and page cache answer; they hold a file in
memory from its creation, so its first visit is such a sum too, and no
record measures it. The `posix` benchmark gains the row as `visit`,
1,000 such visits in one interval
([design-bench.md](design-bench.md#what-a-program-sees-posix-and-erl)),
and "1,000 files created and unlinked" is its `create-unlink`, taken
here as an `open` that creates, a `close` and an `unlink` for each
file; the board's record does not hold that row.

So with all three decisions the common calls land at 1.5 to 3 times
Linux on the board, where they are 10 to 245 times today, and at 1.6
to 4 times under HVF.
What is left above the least is the second copy and, on the small
calls, `liberx` and the step.

**On the channel alone**, before the gate or without it, every call
costs at least the channel's round trip: 3.8 us under HVF, measured,
with 4.0 us for a 4 KiB `pread`; a record in place of a term takes
`fstat` and `stat` from the measured 5.4 us to an estimated 4 to
4.5 us. On the board that is about 27 to 30 us for each call by the
record's inference: 13 to 35 times Linux on the small calls.

**A file of another domain's server** costs, besides the session's
part, a round trip on the session's connection and the server's own
work. This design changes its path calls only, through the request by
names, and no record measures any of it on the board; that measurement
is a package of its own ([Order of work](#order-of-work)).

### Counting tests

Each stated cost has a test that counts and fails above the figure.
The counters are the core's (steps, asks by reason, kept replies
used), the port driver's (frames each way), `liberx`'s own count of
the kernel calls a file call makes, which the test program reads, and a
stand-in server's (requests and fids). The rows by the gate are probes
of the programs suite on QEMU; the others run on the host.

| Operation | Counted | Figure |
| --- | --- | --- |
| `fstat`, `lseek`, `read`, `write`, `close` of a file in `/tmp`, by the gate | the program's kernel calls; channel frames; Erlang messages; copies of the payload | 1; 0; 0; 2 for a read or a write, 0 otherwise |
| `stat`, `open`, `unlink`, `mkdir`, `rename` of a path within `/tmp`, by the gate | the same, and steps | 1; 0; 0; 1 step |
| the same calls sent on the channel | channel frames each way; Erlang messages | 1; 0 |
| an asked record | gate calls; channel frames each way; steps that changed the core | 1; 1; 0 |
| `stat` of a path on a stand-in server of another domain | requests; fids made | 1; 0 |
| `rename` within one grant of a stand-in server | requests; fids made | 1; 0 |
| a 1 MiB file read with `getc` | read requests | 17 |
| 16 MiB read in 64 KiB calls | requests; copies of each payload | 257; 2 |

## Concurrency and failure

The core has one lock, held for one step. The file thread, the port
drivers' input tasks and the NIF's callers take it; none holds it
across a wait, and the core calls nothing that takes another lock, so
it is last in every order. A step's bound is the lock's hold time.

| What happens | What stops | What follows | What the caller sees |
| --- | --- | --- | --- |
| Two threads, or two programs, call on one description at once | nothing | the lock orders the steps | each its own bytes; an offset advanced by both |
| Many callers at the gates | each waits for the steps ahead of it | the kernel queues callers at the file thread | a delay of bounded steps |
| A program ends inside a call | the program | the step completes or never starts; the reply finds no caller (`ERX_ENOCALLER`) and the file thread waits again; the port closes and the driver ends the image's entry, which drops its shares, and a description, then a node, with no holder ends | nothing |
| A pause ends a call the file thread had taken | nothing | the retried call is answered from the kept reply | one answer; the request ran once |
| A record needs Erlang | nothing | the step asks and changes nothing; the record goes to the handler | the handler's answer |
| A server of another domain stops answering | the asked records for its files | the handler keeps taking frames and the core keeps answering; the description's process waits, as today | calls on other files are not delayed |
| The session's schedulers are busy | asked records wait their turn | the file thread is not a scheduler and runs when the kernel picks it | calls the core answers are not delayed by Erlang's load |
| The handler ends | its program, as today | the port closes; the image's entry ends | the program ends |
| `/tmp` reaches its cap | nothing | the step refuses whole | `ENOSPC` |
| The session cannot make an image's gate, its budget being spent | the start | the program does not start, as when its channel cannot be made | the starter's error |
| A memory error in the core | the session's runtime | the session ends as on any fault of its runtime, with its programs; `/tmp` is empty at its next start | other sessions and domains run on |

A program's file work is the session's CPU time, as the handler's is
today: on erXos's kernel the file thread serves on its own group's
grant ([design-kernel.md](design-kernel.md#ipc-gates)), and on Fiasco
it runs in the session's band.

## Refusals and error results

| Condition | Answer |
| --- | --- |
| A record outside the layout: an unknown operation, a slot past the program's slots, a count over 65,536, a path longer than `prog_path_max` or than its slot, a NUL inside a path | at the gate `EINVAL`, with nothing changed; on the channel the frame is outside the grammar and the program ends with `SIGSYS`, as for every frame the grammar refuses ([design-programs.md](design-programs.md#the-program-protocol)) |
| An open number the calling image does not hold | `EBADF` |
| A read through an open made write-only, a write through one made read-only | `EBADF` |
| An open when the image's table holds `prog_fds_max` opens | `EMFILE` |
| A write, a create or a truncation that would pass the tree's cap, or pages the domain cannot give | `ENOSPC`, nothing written |
| A path through more than 32 links | `ELOOP` |
| A change through an entry that takes no write | `EROFS` |
| A `rename` or a `link` between a tree of the core and anything else | `EXDEV`, as between two file systems |
| The tree's own refusals | its errnos, as [design-tmp.md](design-tmp.md#operations) lists them |
| A call through a gate whose image has ended | the kernel's stale-capability status; `liberx` sees it only while its own space ends |
| A record the core cannot answer | `ask`, which is not an error and reaches no caller of `liberx` |

## Security

* **What a record can name.** An open number of the calling image, a
  path resolved over that image's table, and a slot of that image's
  data area. The image is the gate's label or the channel's port,
  which the session set, so no field of a record selects whose table
  is used.
* **What the core trusts.** Nothing a program sends. Every field is
  bounded by the generated decoder before the step uses it, a path is
  copied once before it is parsed, and sizes and offsets are added
  with checked arithmetic.
* **What a program can spend.** One step at a time for each of its
  threads, each bounded, on the session's CPU; pages of `/tmp` up to
  the cap, charged as today; one gate, one image entry and its opens,
  bounded by `prog_fds_max`. A program that calls in a loop delays the
  session's other programs' file calls by one step for each of its
  callers.
* **What joins the trusted base.** The core is C that reads requests
  of untrusted programs, in the session's runtime, beside the port
  driver and the funnel's channel mode, which read the same programs'
  frames in C there today. A memory error in it has the session's
  authority and no more: it reaches no other session and no other
  domain. It is held to the rules of every C parser of untrusted
  input: a generated decoder, no recursion on input, host builds
  under the sanitizers, a fuzz target for the record decoder, for the
  step and for the resolver, and a differential test against the
  Erlang tree and the Erlang resolver.
* **What a program holds.** One more capability, the file gate of its
  own image, with the right to call. It carries words only.
* **What leaks.** A reply is written to the caller's own slot and
  words. Attributes and bytes come only from nodes the caller's table
  reaches, by the same resolution as today.

On Fiasco the gate narrows downside FD3
([design-fiasco.md](design-fiasco.md#downsides-against-erxoss-kernel))
from "gates carry fault and exit records only" to "and a session's
file records", and capabilities still move only by `erx_cap_pass`.

## What is added and what is removed

| Added | Removed |
| --- | --- |
| the file record, one binary grammar for a program's file requests and replies | the `file` and `local` cases of the term grammar, their generated checks on both sides, and the fourteen-key attribute map |
| the file core: image entries, descriptions, the tree, the resolver, one step, `ask` | for files the session holds: the handler's turn, the open-file description's process, the path call's process, the grant's conversation with its aliases and monitors, and the handler's copies through the port |
| the file gate and the file thread | the scheduler's leg and both doorbells on a file call |
| a request by names in the file protocol | a fid's life around every path call, on every server |
| | the grant on `/tmp`'s path within its own domain: there `/tmp` is a local provider, as the release slice is |
| | the Erlang tree as shipped code, and the grant's heap as the bound on `/tmp`'s memory |
| | the namespace table as a persistent term, and the scan of every process at a mount |

**Measured by what a maintainer must keep in mind.** Before, a file
call's correctness is spread over six parties that each hold part of
it: `liberx`'s encoder, the funnel, the handler's core, the
description, the client and the grant, with the offset in the
description's process, the fids in its table and the grant's, and the
bytes in the grant's process. After, for a
file the session holds there is one place, the core, with one rule
for its callers: a step answers or asks, and an asking step has
changed nothing. What a maintainer takes on is a C tree, about 4,000
to 5,000 lines with its resolver (an estimate from the 1,287 lines of
`erx_ramfs_core.erl` and the 542 of `erx_path.erl`), and two homes for
a description: the core for a file it holds, a process for a file
whose server can make a request wait. `erx_file_description` owns that
choice, so no caller sees which it has, and a description's home is
fixed at its open: a pass, a spawn or a fork shares it where it is and
never moves it, which is the movement
[design-programs.md](design-programs.md#alternatives-considered)
refuses in "No open-file description process".

## Tests

Each passing case is paired with a seeded fault that the case must
fail on.

| Test | Passing case | Seeded fault |
| --- | --- | --- |
| Record decoder (host, and its fuzz target) | every operation's record decodes to the term the handler takes and its reply encodes back; no input reads past the record or the slot | the count's bound against the slot removed: the fuzz target reports the overrun under AddressSanitizer |
| The step against the oracle (host, property) | random sequences of records give the replies and the tree that `erx_ramfs_core` and the description's rules give | an append that writes at the description's offset: the tree differs |
| One offset (host threads, under ThreadSanitizer) | two threads read one description of a 2,000-byte file one byte at a time; every byte is read once | the offset read outside the lock: a byte is read twice, and the sanitizer reports the race |
| A shared open (programs suite) | a child started with an inherited descriptor reads from where its parent stopped | the share made as a copy of the description: the child reads from 0 |
| Unlink while open (host, programs suite) | reads go on after the unlink; the tree's charge falls at the last close | the node freed at the unlink: a use after free under AddressSanitizer |
| A step that does not answer changes nothing (host, property) | for each reason of `ask`, and for `short`, the core before and after the step is equal | a `read` of a mapped file that advances the offset before it asks; a write that takes its first chunks before it finds the reserve short |
| A call runs once (host) | a `write` at the description's offset sent twice with one sequence number leaves one copy and one advance | the kept reply's check removed: two copies |
| Coherence with a mapping (programs suite) | a descriptor read after a store through a shared mapping returns the store | the node's mark ignored by `read`: the old bytes |
| Locks end at a close (programs suite) | closing any descriptor of a locked file releases the program's locks | the `unlock` bit never set: another program's lock request still waits |
| The image is the gate's (native suite) | a program cannot read another image's open, whatever number it sends | the image taken from a field of the record: the read succeeds |
| A narrowed program (programs suite) | a path that climbs above its entry, or lies outside its table, is not found | the resolver climbing at an entry's root: the file is read |
| One resolver (host, differential, and its fuzz target) | the C resolver returns `erx_path`'s actions over the path corpus | a link count that never ends: the fuzz target reports the loop |
| No server hangs the session (programs suite, stand-in server) | with a server that stops answering behind one program's read, another program's calls on `/tmp` and the shell stay responsive | a step that waits for the asked reply: the second program stops |
| The two ways agree (programs suite) | a test program sends each operation's record by the gate and, through `liberx`'s channel request, on the channel, on equal files; the replies are equal and neither reaches an Erlang process | the input task handing every record to the handler without a step: the count of Erlang messages for the call sent on the channel is not 0 |
| A refused record | `EINVAL` at the gate and nothing changed; `SIGSYS` on the channel | the operation's bound removed from the decoder: the fuzz target reports an index past the table |
| A request by names (host, stand-in grant) | a `stat` is one request and the grant's fid count is unchanged; a walk that stops runs nothing | the operation run after a walk that stopped: the wrong file's attributes |
| Stdio's buffer (programs suite) | `getc` over 1 MiB makes 17 read requests; a terminal's stream keeps `BUFSIZ` | the buffer left at `BUFSIZ`: 1,025 requests |

The measurements are `tools/erx bench posix` under HVF at one CPU and
on the board, the rows of [What each call costs](#what-each-call-costs),
before and after each package, with what a recorded number must state.

## Order of work

Each package is measurable alone by the `posix` rows named. The first
needs no decision and changes the least.

1. **The two cheap changes.** The request by names, measured first as
   a throwaway `getattr` (expected: 10 to 13 us off a `stat`'s 41 us
   under HVF, about 100 us on the board, and as much off each
   `unlink`, `mkdir` and `rename`); and `st_blksize` with stdio's
   buffer (the count of read requests). Erlang, the `9p` profile,
   `liberx` and musl.
2. **The record on the channel.** Record frames replace the `file` and
   `local` cases; the driver builds the handler's term and encodes its
   reply. Nothing else moves. Expected: about 1.6 us off `fstat` and
   `stat` under HVF, and part of the 2.2 us a request takes to reach
   the handler. It needs no decision of its own and earns its place
   only as the base of package 3.
3. **The core with `/tmp`'s tree, answered in the input task**
   (the first decision). Expected, from the C-answer record: every
   call on an open at about 4 us under HVF, about 28 us on the board.
   No kernel or backend change.
4. **The resolver in C** (the second decision). Path calls are
   answered in the step: `stat` and `open` at about 4.5 us under HVF.
5. **The file gate on Fiasco** (the third decision): the backend's
   row, the file thread, `liberx`'s call. Expected: the targets of
   [What each call costs](#what-each-call-costs).
6. **Later, each after its measurement:** the same rows on a file of
   another domain's server, which no record holds; the release slice
   as a tree of the core; one file thread for each CPU of the run; a
   read that makes one copy.

Package 1 fits release 0.2 as it is. Packages 2 to 5 need their
decisions and nothing of erXos's kernel: 2, 3 and 4 run on Fiasco
unchanged, and 5 changes the backend's gate row, the root's making of
a gate and the stubs of four calls, with no patch to Fiasco. Whether
they are in 0.2 is a question of scope.

## Alternatives considered

* **A cache of answers in the program or the session.** It makes a
  repeated question free and leaves the first asking, every write and
  every copy at today's cost, which is where the rows above are. It
  also needs what a cache needs: a way to learn of every change by
  every other holder, an answer to who may see a cached answer after
  a narrowing, and offsets and closes that stay correct when the
  answer comes from somewhere the open is not. A cheap request needs
  none of that.
* **Erlang only, with fewer hops.** The handler answering a data call
  itself takes a 4 KiB read from 13.1 to 8.8 us under HVF
  (`bench/2026-12-05-copy-blocks-why/`), and nothing through an Erlang
  process is below the `probe`'s 6.7 us: 50 to 120 us for each call on
  the board, 25 to 60 times Linux.
* **The Erlang tree kept, with a copy in C that it updates.** Every
  name and byte would have two homes that must change together, and a
  program's write would still take the Erlang path.
* **A ring from the program to the server**, as Genode's packet stream
  and io_uring have. A ring pays when requests are batched or the
  server runs on another CPU. A POSIX call is one request whose caller
  waits, so a ring costs a wake each way: it is the channel, whose
  round trip is the 3.8 us measured. A call through a gate is the same
  hand-over in one kernel call each way.
* **The program reading the tree's pages itself**, as a dataspace or a
  direct-access mapping allows. It would make a read cost no call, and
  it gives a narrowed program the pages of files its table does not
  reach unless every file is an object of its own, which `/tmp`'s
  private pages are not. It is the fix the
  [watch list](todo-performance.md) names for the second copy, to be
  weighed after the gate is measured.
* **A file server in a space of its own.** It would keep a memory
  error of the tree away from the session's authority, at the cost of
  one more space for each session and a call between spaces for
  everything Erlang decides. It is the shape to return to if the
  core's C proves hard to keep correct.
* **A call built from doorbells**, with the reply waited for on an IRQ
  object. It needs no change to the backend's call table, and it costs
  a trigger and its take each way, 2.4 us each on the board
  (`wake.trigger-take`), against 1.6 us for the whole call, with more
  objects for each program.
* **A second resolver in C for programs only.** Two implementations of
  one decision.

## Open decisions

Three decisions change what other documents have decided. The design
above is written with each taken as recommended.

1. **Whether `/tmp`'s tree moves into the file core.**
   [design-tmp.md](design-tmp.md#where-tmp-runs) chose an `erx_fs`
   server in Erlang over C in `prim_file`'s NIF, which it judged
   likely the fastest and refused because a bug in it is a memory
   error in the runtime. What keeping Erlang costs, measured: no
   request through an Erlang process costs less than 6.7 us under HVF
   where C on the same channel costs 3.8 us; a 4 KiB read is 12.4 us
   today and 8.8 us with the handler answering it, against 4.0 us; on
   the board that is 85 to 170 us for each call against about 28 us
   on the channel and 4.5 us by the gate. Recommendation: move the
   whole tree, with `erx_ramfs_core` kept as the test oracle, as a
   native driver is a measured row of the driver table. The middle
   form, a file's bytes and attributes in C with its names in Erlang,
   splits one tree's invariants across two languages and is not
   recommended. If the decision is no, packages 2 to 5 fall away and
   the design is package 1.
2. **Whether path resolution has one C17 implementation that Erlang
   calls.** What keeping `erx_path` in Erlang costs: every path call
   of a program stays in Erlang, where a `stat` with no server
   exchange at all still costs 12.2 to 13.6 us under HVF (the bounds
   of `bench-investigations/2026-12-05-stat-cost/hacks/`), about 120
   to 140 us on the board, against about 0.8 us and 3.5 us.
   Recommendation: yes, with the namespace table held by the core. A
   resolver for programs beside Erlang's is refused either way.
3. **Whether the Fiasco backend carries a message through a gate for
   a session's file thread.** The backend answers `erx_ipc_call`,
   `_send`, `_reply` and `_reply_wait` with `ERX_ENOTSUP`, and its
   reason is that nothing needs them: "No gate carries a message, and
   nothing passes at a rendezvous: no consumer needs either", since
   domains share only connections and a program reaches its session
   only through its channel
   ([design-fiasco.md](design-fiasco.md#ipc-gates-and-where-transfer-fits)).
   This design is a consumer of the first half, a message through a
   gate, and still has none for the second, a capability passed at a
   rendezvous. What refusing costs: the channel's 3.8 us under HVF and
   about 27 us on the board for every call, against 0.25 us and
   1.61 us. Recommendation: yes, for words only. The root makes a
   Fiasco IPC gate, binds it to the session's file thread and maps it
   into the image's task; `erx_ipc_call` on it is Fiasco's own call by
   the calling thread, with no trip through the root, and the file
   thread's wait and reply are Fiasco's own; a message with an item is
   refused by the stub. It is how every task calls the root service
   today, with a session's thread in the root's place, and Fiasco
   itself is not changed. The backend has one thing to add to its
   model: a gate that carries messages is not one that queues fault
   records, since the file thread waits in Fiasco's own receive, as a
   thread with IRQ objects bound does, and a fault gate's thread
   sleeps on a semaphore the root posts; how the backend tells the two
   is written into [design-fiasco.md](design-fiasco.md) with the
   decision. That Fiasco switches to the file thread and back as the
   root's null call does is what the package's first measurement
   checks.

## What changes in the owning documents

Once a decision is taken, these are the edits it brings; none is made
before.

| Decision | Document | What changes |
| --- | --- | --- |
| 1 | [design-tmp.md](design-tmp.md#where-tmp-runs) | the tree's home is the core; the data model, the charges and the invariants are the core's; the grant serves other domains through callbacks on the core; the heap bound goes |
| 1 | [design-files.md](design-files.md#open-files-and-offsets) | a description of a file the session holds is a record of the core, and one of a remote file a process; `/tmp` is a local provider of its own domain |
| 1 | [design-programs.md](design-programs.md#the-handler) | the handler serves a file request only when the core asks; the records replace the `file` and `local` cases; the Performance targets |
| 1 | [design-runtime.md](design-runtime.md#programs-as-ports) | the port driver makes and ends image entries and steps the core in its input task |
| 2 | [design-files.md](design-files.md#resolving-a-path) | `erx_path` is a C17 function Erlang calls; the namespace table is a value of the core, not a persistent term |
| 3 | [design-fiasco.md](design-fiasco.md#ipc-gates-and-where-transfer-fits) | the call table's gate row and downside FD3 admit a session's file records; a gate serves records or messages, never both, and the row says how the backend tells which |
| 3 | [design-programs.md](design-programs.md#invariants) | P1: a program holds no IPC gate but its image's file gate, on which it can only call; the startup message names the gate |
| 3 | [design-runtime.md](design-runtime.md#cpus-and-threads) | the file thread is a second thread of the runtime that waits in IPC, beside the gate worker |

## References

* [research-fast-file-path.md](research-fast-file-path.md): the
  survey of other systems.
* [design-programs.md](design-programs.md),
  [design-files.md](design-files.md), [design-tmp.md](design-tmp.md),
  [design-runtime.md](design-runtime.md),
  [design-kernel.md](design-kernel.md#ipc-gates),
  [design-fiasco.md](design-fiasco.md) and
  [design-bench.md](design-bench.md): the documents this design rests
  on.
* Measurement records, in the history repository `~/erxos-history` at
  commit `2da080a`: `board/2026-12-05-posix-rows/`,
  `bench/pi4-4gb-2026-12-05-session/`,
  `bench/pi4-4gb-2026-12-05-l4re/`, `bench/2026-12-04-doorbell/`,
  `bench/2026-12-05-posix-rows/`, `bench/2026-12-05-copy-blocks-why/`,
  `bench-investigations/2026-12-05-stat-cost/` with its `hacks/` and
  `fixes/`, and `bench-investigations/2026-12-05-c-answer/`.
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
