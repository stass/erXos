# Research: how user-space file servers make the common file calls cheap

A point-in-time survey for the design of a fast file path in erXos. It
reports techniques and their trade-offs; it recommends nothing.

* Date: 2026-12-05.
* erXos tree: master `dc6926952`.
* erXos measurements read:
  * `~/erxos-history/board/2026-12-05-posix-rows/` (Pi 4, 4 GB, 1.5 GHz
    fixed; erXos `f3ebe9d96` against Linux 6.18.50-v8+ with musl 1.2.6);
  * `~/erxos-history/bench/pi4-4gb-2026-12-05-session/` (kernel rows);
  * `~/erxos-history/bench-investigations/2026-12-05-stat-cost/README.md`
    and `hacks/README.md` (QEMU 11.1.3 `virt` under HVF, Apple M3 Max,
    Homebrew clang 23.1.3).
* Sources, each fetched over HTTPS and recorded with its SHA-256 in the
  `SHA256SUMS` beside it:
  * `~/erxos-ref/sources/fast-file-path-2026-12-05/`:
    * Plan 9 from Bell Labs, fourth edition (MIT), commit `ed1a9c21e329`
      of `github.com/plan9foundation/plan9`: `sys/src/9/port/devmnt.c`,
      `cache.c`, `chan.c`, `sysfile.c`, `sys/src/cmd/cfs/cfs.c`, and the
      manual pages bind(2), cfs(4), walk(5);
    * FreeBSD 15.1.0-p6 (`95719d8a895b`, BSD): `sys/fs/fuse/fuse_node.c`,
      `fuse_node.h`, `fuse_internal.c`, `fuse_vnops.c`, `fuse_io.c`,
      fusefs(4), mount_fusefs(8);
    * the Redox kernel (MIT), commit `85743b656f69` (the GitHub mirror of
      `gitlab.redox-os.org`, same commit): `src/scheme/user.rs`,
      `src/syscall/fs.rs`.
  * `~/erxos-ref/specs/papers/fast-file-path-2026-12-05/`: QNX SDP 8.0
    pages as qnx.com served them on this date (`combine_UsingCombineMsgs`,
    `proc_PATHMAN`, `fsys_Pathname_resolution`, `iofunc_mmap`,
    `fsys_IMAGE`); Genode Foundations 25.05; L4Re's "Data Spaces and the
    Region Map"; the Redox book's "Schemes"; J. Axboe, "Efficient IO with
    io_uring"; Vangoor, Tarasov, Zadok, "To FUSE or Not to FUSE", FAST 2017.
  * `~/erxos-ref/specs/papers/prior-art-messaging-2026-11-29/singularity.pdf`
    (Hunt et al., "An Overview of the Singularity Project", MSR-TR-2005-135).
* Clean room: no GPL, LGPL, AGPL, APSL or CDDL source and no Linux,
  Fuchsia or Zircon source was read. Genode and L4Re were read only in
  their official documentation.
* Not covered: 9front (its HTTPS raw URLs answered 404, so nothing here
  is claimed about 9front's `mntcache`); Midori (no published paper on
  its file IO was read). Anything not backed by a file read for this
  record is marked **unverified**.

## 1. Where erXos's time goes

Pi 4 p50 per call, erXos against Linux on an in-memory file
(`board/2026-12-05-posix-rows/side-by-side.txt`):

| call | erXos | Linux |
| --- | --- | --- |
| `stat` | 427 us | 1.7 us |
| `open` | 384 us | 2.1 us |
| `close` | 209 us | 1.0 us |
| `fstat` | 185 us | 0.85 us |
| `pread` 4 KiB | 168 us | 2.0 us |
| `pread` 64 KiB | 256 us | 23 us |
| 16 MiB read in 64 KiB calls | 114 ms | 8.4 ms |
| 16 MiB copy, 64 KiB calls | 291 ms | 27 ms |
| `mmap` of 64 pages | 201 us | 3.5 us |

The kernel is not the problem: a null kernel call is 185 ns against
Linux's 611 ns, and a same-CPU wake 1.06 us against 15.7 us
(`bench/pi4-4gb-2026-12-05-session/ratios-erxos-over-linux-p50.txt`).
The `mmap` row is **anonymous memory** that erXos commits at `mmap` and
Linux at first touch (the row's "act" line), so no file technique below
touches it.

Under HVF a `stat` of a `/tmp` file is 42 to 45 us, stamped in legs
(`2026-12-05-stat-cost/README.md`, section 2):

| leg | us |
| --- | --- |
| A. program to its session's handler (encode, lane, doorbell, funnel, decode) | 2.5 |
| B. handler's step, `spawn_link` of a path-call process | 6.4 |
| C. `prim_file:erx_call_at` resolution | 3.8 |
| D. one grant exchange: walk, getattr, clunk | 20.6 |
| E. `file_info` record, answer to the handler, handler's step | 5.7 |
| F. `erx_program:send/2`, session's tail, program wakes | 6.2 |

The Pi runs these paths about 10 to 14 times slower than HVF, against 6
to 8 times for rows that cross only the kernel and C (section 1 of the
same record). Leg D broken down (`hacks/README.md`): the server's three
steps are about 16 of 25 stamped us, and of them the walk and the clunk,
a fid made and ended with its holds and owner monitor, about 11; the
transport (aliases, monitors, sends, grammar checks) about 9. Throwaway
hacks measured: no per-call spawn saves 4.3 us; one message instead of
three saves 1.7 us; skipping the second reply check saves 3.3 us; all
three 7.0 us; with no grant exchange at all a `stat` is 12.2 us, which
is close to `fstat`'s 13 to 15 us.

The path itself is designed so
([design-programs.md](design-programs.md#the-handler), lines 598-680;
[design-files.md](design-files.md#performance), line 4402):

* every file call of a native program is a request on its channel to the
  handler, an Erlang process of the session;
* the handler waits on no server (P3, `design-programs.md:207`), so a
  path call gets a process of its own, and an open a description process
  that serves the file's later requests;
* the path is resolved by `erx_path` over the program's narrowed table;
* the file's server is reached with 9P2000.L operations; `/tmp` is
  `erx_ramfs`, an `erx_fs` grant of the domain's own, its tree one value
  in the grant's process ([design-tmp.md](design-tmp.md), lines 15-30);
* the release slice at `/` is a local provider read by `prim_file`'s NIF
  from memory the kernel mapped, and an EROFS image is read by the
  runtime's EROFS reader in Erlang (`design-files.md:222-262`); a program
  still reaches both through its handler;
* bytes move through the program's data area, 64 KiB slots, with a copy
  by the handler into the slot and one by `liberx` out of it, five copies
  at most from the server (`design-files.md:3642-3680`, `:4402-4415`);
* `MAP_SHARED` of a file goes to a mapper process of the session that
  fills one memory object by ordinary reads (`design-files.md:3033`).

Open items: `docs/todo-performance.md:266-269`.

## 2. Techniques

Each entry says what it removes, what it costs, and any published number.

### 2.1 Many names in one walk (Plan 9, 9P)

* **What it is.** 9P's `Twalk` carries up to `MAXWELEM`, 16, names in one
  message (walk(5), `man5-walk:145-152`); the mount driver splits longer
  paths (`devmnt.c:382-421`, `mntwalk`).
* **Removes.** One round trip per name, down to one per 16 names per
  server.
* **Costs.** Nothing in consistency. erXos already has it
  (`design-files.md:4402-4420`: "a walk of up to 16 names is one
  request").
* **Plan 9's `stat` is not combined.** `sysstat` resolves the name with
  `namec` (walks), then calls the device's `stat`, then `cclose`
  (`sysfile.c:949-971`): for a mounted file, a `Twalk`, a `Tstat` and a
  `Tclunk`, three remote procedure calls, the shape of erXos's leg D.
* **Numbers.** None published in the files read.

### 2.2 One message for open, stat and close (QNX combine messages)

* **What it is.** QNX's C library packs several I/O and connect messages
  into one "combine message"; `stat()` is sent as one message holding
  the open, the `fstat` and the close, "so the resource manager is not
  forced to have a connect function to handle stat()"
  (`combine_UsingCombineMsgs`, "Where combine messages are used"). The
  same mechanism makes `lseek` plus `read` atomic (`readblock()`).
* **Removes.** Two of three round trips, and on the server the open
  control block's life if the server's library handles the combination.
* **Costs.** None in consistency: the server answers from its live
  state. The server's library must accept the combined form.
* **Numbers.** None published in the pages read.
* **erXos.** Hack h2 measured the transport half of this: one message
  instead of three saves 1.7 of 42 us, because the cost is the server's
  fid life, not the messages. A getattr by path, which makes no fid at
  all, is the server-side half; the record estimates 10 to 13 of leg D's
  25 us, not measured (`hacks/README.md`, item 2).

### 2.3 A path manager that hands the client a direct connection (QNX)

* **What it is.** `procnto`'s path manager keeps the table of prefixes
  each resource manager adopted (`proc_PATHMAN`); a mount point maps to
  the server's process and channel ids, and "the result [of resolution]
  is a collection of file descriptors that can resolve the pathname"
  (`fsys_Pathname_resolution`).
* **Removes.** After the open, a file descriptor names a connection to
  the server itself, so reads, writes and `fstat` go from client to
  server without the path manager. That later I/O bypasses `procnto` is
  inferred from the file descriptor being a connection; the page that
  states it (`proc_File_descriptor`) was not read: **unverified**.
* **Costs.** The open pays the path manager plus the server. The server
  sees every request, so no staleness. Authority sits in the connection:
  the server checks the client's credentials at open.
* **erXos.** The analogue is a program's open file talking to the file's
  server without the handler and description process in between. Today
  the handler is the program's only door (`design-programs.md:598-660`),
  and it holds the narrowed namespace and rights the program has.

### 2.4 Server-supplied mapping of a file (QNX `_IO_MMAP`, L4Re dataspaces)

* **QNX.** `mmap` of a file is an outcall from the memory manager in
  `procnto` to the file's resource manager, `_IO_MMAP`; the helper checks
  the requested protection against the open mode, a read-only mount, and
  execute permission before `PROT_EXEC` (`iofunc_mmap`, "Description").
* **L4Re.** A dataspace is "the L4Re abstraction for objects which may
  be accessed in a memory mapped fashion", and its examples include
  "files in the ROM or on disk provided by a file server"
  (`l4re_concepts_ds_rm`). A region map attaches a dataspace to an
  address range, and page faults go to the region's pager, which maps
  pages of the dataspace.
* **Removes.** Every per-call message for reads after the mapping: a read
  is a load instruction, a first touch is one fault answered by mapping.
* **Costs.**
  * The server no longer sees reads, so it cannot count, audit or
    throttle them, or deliver data computed per read.
  * Writes through a shared mapping need a write-back protocol and make
    the file's size and modification time a question for whoever holds
    the pages.
  * Revocation: truncating or removing a mapped file must unmap or
    fault-protect every client's pages.
  * Pages are charged to someone: the server, or the client's budget.
* **Numbers.** None published in the pages read.
* **erXos.** `MAP_SHARED` already has one memory object per file per
  session, filled by the mapper (`design-files.md:3033-3075`). For an
  immutable file none of the costs above apply but the charging.

### 2.5 Client-side data cache validated by version (Plan 9 `mntcache`, `cfs`)

* **What it is.** With `MCACHE` on a mount, the kernel may answer reads
  from a local cache (bind(2), `man2-bind:156-164`). The cache is keyed by
  the file's qid path; at open it compares the cached `qid.vers` with the
  server's and drops the data when they differ (`cache.c:215-245`,
  `copen`). Directories and append-only files are not cached
  (`cache.c:221-223`); a file is cached only up to `maxcache`, 1 MiB by
  default (`cache.c:10-12`, `:306-307`); a local write bumps both
  versions (`cache.c:560-583`). `cfs` does the same as a user-level file
  server in front of the mount, on disk: "on each open of a file cfs
  checks the consistency of cached information and discards any old
  information" (cfs(4), `man4-cfs:28-40`).
* **Removes.** Read round trips and copies from the server for an
  unchanged file.
* **Costs.**
  * Validation happens only at open: a file changed by another client
    while open is read stale until the next open.
  * Attributes are not cached at all; `stat` still walks and asks.
  * Correctness rests on the server bumping `qid.vers` on every change.
* **Numbers.** None published in the files read.

### 2.6 Attribute and name caches with timeouts (FreeBSD `fusefs`)

* **What it is.** Each vnode keeps `cached_attrs` with an
  `attr_cache_timeout`, and an `entry_cache_timeout` for its name
  (`fuse_node.h:136-170`); attributes are answered from the cache while
  the timeout lies in the future (`fuse_node.h:205-212`). The server
  sets both validities in every lookup and getattr reply
  (`fuse_internal.c:253-273`; `fuse_node.c:347-354` enters the name in
  the kernel's name cache with `cache_enter_time`). A lookup checks the
  entry timeout and counts hits and misses
  (`fuse_internal.c:130-150`; sysctls `vfs.fusefs.stats.lookup_cache_hits`
  and `_misses`, fusefs(4) lines 88-91).
* **Data.** `vfs.fusefs.data_cache_mode` picks uncached, write-through
  (the default, `fuse_node.c:112`) or write-back (fusefs(4) lines
  69-84); mount options `direct_io` bypass the buffer cache and
  `kernel_cache` keeps cached buffers across opens, which by default are
  flushed at each open (mount_fusefs(8) lines 186-192).
* **Invalidation.** The server can push "forget this name" and "forget
  this inode's attributes and data" (`fuse_internal.c:429-493`,
  `FUSE_NOTIFY_INVAL_ENTRY` and `_INODE`).
* **Removes.** A `stat` within the timeout costs no message at all; a
  repeated lookup no round trip.
* **Costs.** Within the timeout an attribute may be stale, chosen per
  reply by the server (zero means "do not cache"). With push
  invalidation, staleness is bounded by the push's delivery, and the
  server must remember who caches what. The name cache can also keep a
  name whose authority changed (a permission or a mount changed under
  it) until it expires.
* **Numbers.** FreeBSD publishes none. For Linux's FUSE client, Vangoor
  et al. measured degradation from "imperceptible" to 83 % against the
  in-kernel file system, even with the optimizations (write-back cache,
  splicing, multi-threading), and up to 31 % more CPU (abstract); in
  their file-creation runs, `GETATTR` and `LOOKUP` requests dominated
  the request count (section on `files-cr`, around line 958 of the text
  rendering). Their results are for another kernel and are cited only as
  the cost of a metadata round trip per call, not for erXos.

### 2.7 Shared rings of descriptors and a shared bulk buffer (Genode, io_uring)

* **Genode's packet stream.** A shared memory block with a submit queue,
  an acknowledgement queue and a bulk buffer; the source allocates the
  payload region, fills it, and submits a descriptor; the sink processes
  it and acknowledges; signals are sent only at the four corner cases:
  a full submit or acknowledgement queue and an empty one (Genode
  Foundations, 3.6.6). The file-system session uses one packet stream
  for reads and writes, "processed in batches and even out of order",
  while the directory functions (`node`, `file`, `dir`, `status`,
  `close`, `unlink`, `move`) are synchronous RPCs (4.5.14 and 8.7.11).
  A Genode `stat` is therefore `node`, `status`, `close`: three round
  trips, like Plan 9 and erXos; the book gives no combined call.
* **Genode's VFS.** "There is no global virtual file system in Genode"
  (4.7); each program's C runtime has its own VFS, and a VFS server can
  mount a TAR archive and serve it as a file-system session
  (4.7, Figure 37). Which plugins run in the program and which behind a
  session is a configuration choice; the book does not detail plugins:
  **unverified** beyond Figure 37.
* **io_uring.** A submission ring and a completion ring in memory shared
  by application and kernel, single producer and single consumer each,
  so no lock is shared (section 4.0). Registered files skip taking a file
  reference per request, and registered buffers skip mapping the
  application's pages per request (8.1). With a polling thread on the
  other side the application submits and reaps "without performing a
  single system call" until the thread idles (8.3; default idle 1 s).
  Linked entries chain, for example, a read into a write sharing one
  buffer (5.2).
* **Removes.** Wakes and kernel entries per request (only at the empty
  and full edges), and copies of the payload, which stays in the shared
  buffer.
* **Costs.** A polling thread burns a CPU while it polls. A shared
  buffer is memory both sides can write, so the consumer must read each
  descriptor field once and bound it (erXos's rule for kernel memory user
  mode can write). Out-of-order completion moves ordering to the client.
* **Numbers.** io_uring: about 1.7 million 4 KiB IOPS with polling and
  1.2 million without, against about half for the older interface (9.1).

### 2.8 Mapping the caller's buffer into the server (Redox)

* **What it is.** A call to a user-space scheme is queued as a submission
  entry (`Sqe`) the scheme reads from its socket, and the reply comes
  back as a completion entry (`Cqe`) (`user.rs:196-230`, `:85-150`).
  The caller's buffer is "captured": mapped into the scheme's address
  space with the protection the call needs, with only an unaligned head
  and tail copied (`user.rs:395-500`). `fstat`, `read` and `fpath` take
  this path (`user.rs:1718-1830`); `mmap` of a scheme file asks the
  scheme with `MmapPrep` (`user.rs:1021-1075`).
* **Removes.** The payload copy through the kernel for large buffers.
* **Costs.** A map and an unmap per call, which cost more than a copy for
  small buffers; the server sees the caller's pages for the call's span.
* **Numbers.** None in the files read. How Redox's C library makes
  `stat` (one call or open, `fstat`, close) was not read: **unverified**.

### 2.9 Ownership transfer of message buffers (Singularity)

* **What it is.** Data passed between processes lives in the Exchange
  Heap; sending a block passes its ownership, and the sender may keep no
  reference, a rule the language checks at compile time (sections 3.3.2,
  4.5).
* **Removes.** Copies of payload between processes.
* **Costs.** Needs language-enforced ownership in every party.
* **Numbers.** A two-message ping-pong of 1,452 cycles against 5,797 to
  13,304 on the other systems measured (Table 1). A disk driver behind
  channels loses 10 % of 512-byte read throughput and nothing from 8 KiB
  up, about 6 us of channel cost per read, two send-receives (Table 2,
  section 6.1).

### 2.10 Immutable images

QNX's boot image carries "a simple read-only filesystem that presents the
set of files built into the OS image" (`fsys_IMAGE`); whether clients map
it directly is not in the pages read (**unverified**). An immutable file
has no version to check: the caches of 2.4 to 2.6 cost staleness only
because files change.

## 3. The techniques against erXos's 45 us

Steps are the legs of section 1 (HVF; the Pi about ten times). "Least"
is the least work the operation needs on that design; numbers from
existing measurements, otherwise marked as estimates.

### 3.1 `stat` of a `/tmp` file

| technique | removes | stays | estimate under HVF |
| --- | --- | --- | --- |
| one path-call process per handler, kept (hack h1's bound) | B's spawn | A, C, D, E, F | 37.8 us measured with the spawn gone |
| combined message (QNX combine, hack h2) | two of D's three messages | the fid's life | 40.5 us measured |
| getattr by path, no fid (QNX combine with the server's library) | D's walk and clunk | one request, one getattr | about 30 to 33 us (record's estimate, unmeasured) |
| attribute cache in the session, timeout or push invalidation (fusefs) | D on a hit | A, B, C, E, F | about 12 to 14 us (hack h1-cache bound: 13.6 us) |
| attribute cache in the program (`liberx`) with invalidation | A to F on a hit | a lookup in the program | under 1 us on a hit (estimate) |

* The least on the current shape (program, handler, server) is one
  program-to-session round trip and one tree lookup, about 3 us under
  HVF and about 30 us on the Pi (record's section 4); same-CPU `pipe-rtt`
  is 2.1 us under HVF and 20 us on the Pi.
* A cache in the program trades the server's view for staleness:
  `/tmp` is written by the session's other programs and by Erlang
  processes, so a cache needs push invalidation (fusefs's
  `NOTIFY_INVAL_INODE`) from the one owner of the tree, or a timeout
  that lets a `stat` miss another writer's change.
* The tree is one value in one process (`design-tmp.md:24-30`), so a
  generation number of the whole tree is a cheap validator; publishing it
  in memory a program can read is a design question, unverified here.

### 3.2 `stat`, `open` and `read` of a release file or an EROFS image

* The release slice is immutable and already in memory the kernel
  mapped (`design-files.md:257-262`); an EROFS image is immutable and
  checked block by block by the runtime (`design-files.md:257-261`).
  Neither needs a server's answer for attributes or bytes once they are
  known, and no cached answer can go stale.
* Today a program's `stat` of a release file still pays A, B, C, E and
  F, about 20 us under HVF by the record's no-exchange bound (12.2 to
  13.6 us with B removed); the local NIF replaces D.
* What could remove the rest:
  * **Map the release slice's metadata and bytes read-only into the
    program**, and resolve in `liberx`: `stat` becomes a table lookup,
    `read` a copy from mapped memory, private `mmap` a mapping. Least:
    well under 1 us per `stat` and a memory copy per `read` (estimate).
    Costs: the program's namespace is the handler's narrowed table
    (`design-programs.md:600-640`, rights the starter's or fewer); a
    program-side lookup must see the same narrowing, and a later `bind`
    or `mount` over a release path must reach the program's copy; the
    execute rule (a program starts or maps code only as a sealed copy
    through an entry that allows execution) stays where it is checked.
  * **EROFS through mapped verified pages**: the session (or the domain's
    runtime) verifies a block once and maps it read-only into programs,
    as L4Re maps a dataspace. Removes per-read messages and copies;
    costs the session's pages charged to someone, and a program sees
    only blocks the session verified.
* Attributes alone could be served from a read-only table at no
  staleness cost (2.10); the authority question (which program may see
  which names) remains.

### 3.3 `read` and `write` of `/tmp` and `/data`

* Today a 4 KiB `pread` is 12.4 us under HVF and 168 us on the Pi; a
  16 MiB copy, 512 calls of 64 KiB, is 291 ms on the Pi, about 570 us per
  call.
* **Shared ring and shared bulk buffer between the program and the
  server** (Genode packet stream, io_uring): the data area is already a
  shared buffer; requests on a ring the server reads, with wakes only at
  empty and full, remove A, F and per-call wakes for batches; with the
  server writing into the program's slot, the handler's copy goes.
  Costs: the server reads a ring the program writes (read each field
  once, bound it); the handler no longer sees each request, so
  per-request rights checks move to the open (as QNX's connection, 2.3).
* **Mapping `/tmp` file pages** (L4Re, QNX `_IO_MMAP`): `/tmp`'s bytes are
  already in the domain's memory; mapping them into the program makes a
  `read` a copy and a sequential read nearly memory speed. Costs: the
  server no longer sees reads; a truncate or remove must revoke mappings;
  size and times move to the mapping's owner, as the mapper does today
  for `MAP_SHARED` (`design-files.md:3033-3075`).
* **`/data` (F2FS)** is mutable and on a device; data caching there is
  the file system's page cache, which is in the system's server, not in
  the program. Version-validated client caches (2.5) help only for
  repeated reads of unchanged files; this record did not measure `/data`.
* Least for a 64 KiB read of a cached file: one copy of 64 KiB (a few us
  at memory speed on the Pi, estimate) plus one round trip, or no round
  trip with a mapping.

### 3.4 Does every program call need Erlang?

* Every leg but D runs in Erlang or crosses into it: A ends in the
  session's port and funnel, B, C, E and F are the handler, `prim_file`
  and `erx_program:send/2`. Hack all-cache shows about 12 us remains
  under HVF with no server exchange at all, all of it the program's way
  into Erlang and back.
* Three places a call could avoid Erlang, from the survey:
  1. **In the program** (Genode's per-program VFS, 2.7; Plan 9 and
     fusefs caches, 2.5 and 2.6, moved into the client): immutable
     files, cached attributes, mapped bytes. Costs: the program's
     narrowed namespace must be known to `liberx`, and every cache needs
     an invalidation story unless the data is immutable.
  2. **A direct connection from the program to the server after open**
     (QNX, 2.3): the handler resolves and authorizes once; later I/O on
     the file goes to the server. For `/tmp`, the server is Erlang too
     (`erx_ramfs`), so this removes the handler hop, not Erlang. Costs:
     P3 is about the session never waiting on a program; a server
     reached directly must get the same guarantee from its own side.
  3. **A native fast path in the session for read-only answers**, beside
     the port driver: answers from a cache or a mapped image without
     waking the handler. Costs: a second place that knows the program's
     table, and a second implementation of resolution unless the
     narrowed table is one shared structure.
* The kernel rows show the floor is low: a same-CPU wake is 1.06 us on
  the Pi, so a C-to-C request and reply between program and server is
  about 2 to 3 us there (estimate from two wakes), against about 30 us
  for the current program-to-session round trip on the Pi.

## 4. Summary of trade-offs

| technique | round trips | copies | wakes | encodes | consistency cost | authority cost |
| --- | --- | --- | --- | --- | --- | --- |
| multi-name walk (9P) | per name to per 16 | none | per name to per 16 | per name | none | none |
| combined stat (QNX) | 3 to 1 | none | 3 to 1 | 3 to 1 | none | none |
| getattr by path | 3 to 1, no fid | none | 3 to 1 | 3 to 1 | none | none |
| direct connection after open (QNX) | handler hop gone | handler's copy gone | one fewer per call | one fewer | none | checks move to the open |
| data cache by version (Plan 9) | reads of unchanged files | from server | per read | per read | stale while open | none |
| attribute and name cache with timeout (fusefs) | all on a hit | none | all on a hit | all on a hit | stale up to the timeout | a name can outlive a permission change |
| push invalidation (fusefs notify) | as above | none | as above | as above | bounded by delivery | server tracks cachers |
| shared ring (Genode, io_uring) | batched | payload stays put | at empty and full only | descriptors only | none | per-request checks move or repeat |
| caller's buffer mapped (Redox) | none | large payloads | none | none | none | server sees pages for the call |
| ownership transfer (Singularity) | none | payloads | none | none | none | needs language ownership |
| file mapped (L4Re, QNX) | all reads | all | first touch only | none | writes need write-back | server cannot see reads; revocation on truncate |
| immutable image mapped or tabled | all | all | none | none | none | namespace narrowing must reach the program |
