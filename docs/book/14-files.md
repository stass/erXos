# Chapter 14. Files, Namespaces and Service Trees

> **Status.** Built: a private namespace for every domain; a file
> request as one record, declared in `abi/protocols/file.txt`, to
> the one owner of a tree, whose grants, opens and records are rows
> of its state, reached across domains through the domain's one
> sender; the `erx_fs` behaviour; one path resolver for every
> runtime and every program's handler; a program's namespace
> narrowed from its starter's; stream files whose waiting reads a
> keeper holds; `/tmp` on a RAM file system in Erlang, kept in its
> owner; `/proc` as a read-only view of the inspector; the host
> link's 9P2000.L bridge, which keeps the host's fids as opens at
> an owner; and the session's export, a file server of `/bin`,
> `/dev` and `/etc` that every session starts.
> Designed: every grant's tree named by its server as the numbering
> of its files, whatever the grant's root; a display's facet kept
> from programs by its interface at every resolution; a grant whose
> root is pending until its tree is mounted; the export's `/etc` in
> a program's table, and the export serving the session's local
> files; mappings of files as sealed objects, where a private mapping
> is a copy made at the `mmap`; a `sysctl(3)` reader for programs; an
> app's own tree at `/svc/NAME`; and the path of a file request from
> a program as one record, in a binary form of the same declaration,
> to a C file core in every runtime, with
> record lanes between cores, a file gate for programs, `/tmp`'s
> tree and the path resolver in C in that core, and a serving core
> at a server.

**Background needed.** [Chapter 1](01-operating-systems.md) for
files, paths, descriptors and mounting (section 1.6);
[chapter 3](03-erlang.md) for processes, monitors and behaviours;
[chapter 10](10-domains.md) for connections, exports, the funnel and
the origin envelope; [chapter 11](11-security.md) for facets and file
grants (sections 11.6 and 11.7).

Root's session on an erXos machine runs `cat /data/notes.txt`, and the
file's bytes appear. An app's session on the same machine runs the
same line and gets `No such file or directory`. The file has not been
hidden by a permission bit. For the app, `/data` does not exist: no
name it can write leads to the storage domain that keeps the file.

How does a path find a file that lives in another domain, behind a
wall the kernel enforces? Something must turn `/data/notes.txt` into
a request, carry it across the wall, check it and bring the bytes
back, without becoming a second way to get authority beside the four
forms of chapter 11.

In erXos, after Plan 9, each domain sees files through its own
namespace, a private table from path prefixes to the file servers it
was given. Where UNIX has one tree for the whole machine
([chapter 1](01-operating-systems.md#164-file-systems-and-mounting)),
erXos has one table per domain.
An entry that leads to another domain holds the owner of a tree, the
one process that serves it, and the number of a
[file grant](11-security.md#1171-a-namespace-of-grants) among that
owner's rows. A pid alone grants nothing
([chapter 10](10-domains.md#104-exports-a-pid-is-a-name-not-an-authority)),
and a grant number alone reaches nothing: the owner looks the number up
among the grants of the domain a request came from, so a number that
another domain learned names no row. Owner and number together act as
a capability, and a path is their visible face. Inside the machine
every file request is one **record**, a term whose shapes
`abi/protocols/file.txt` declares, and an Erlang file server is a
callback module of one behaviour, `erx_fs`. 9P2000.L, the protocol of
Plan 9, exists only at the machine's edges.
The same idea serves state and control: `/proc` for what the system
observes of the machine, and one directory a service, `/svc/NAME`, for
its state and its commands.

Section 14.1 covers the namespace and path resolution; 14.2 the
record, the owner and the behaviour; 14.3 what a native program
sees; 14.4 `/tmp` from inside; 14.5 state and control as files; and
14.6 the review every familiar name faces. Failure and the
alternatives that lost close the chapter.

## 14.1 A path is the face of a capability

What makes `/data` exist for root's session and not for the app? An
entry in its namespace. An entry reaches another domain only through
a grant that domain's server made for this one
([design-files.md, Namespaces](../design-files.md#namespaces)).

> **Background: Plan 9 in a page.** Plan 9, the Bell Labs system of the
> late 1980s, served every resource as a file tree: disks, windows, the
> network, the processes themselves. A program reached a tree by
> mounting it into its **per-process namespace**, its own view of the
> names, so two programs could see different files at `/dev`. Every
> server spoke one protocol, 9P. A client attaches to a server's root
> and gets a **fid**, a number naming a file on that connection. It
> **walks** the fid down names to new fids, opens one, reads and
> writes it, and **clunks** it to let it go (Pike and others 1995;
> [chapter 4](04-history.md#433-plan-9-names-and-files)). 9P2000.L
> is a later variant of 9P that adds operations carrying Linux's file
> semantics, such as `lopen`, `getattr` and `readdir`.

### 14.1.1 What a namespace holds

A namespace is a list of at most 64 **entries**. Each entry has a mount
point, a provider, a root and rights. The **mount point** is where the
entry starts, as plain names (`/data` is the one name `data`). The
**provider** says who serves the names below it, one of:

* `release`, the domain's **release slice** at `/`: the part of the
  boot image that holds the domain's own OTP release, in memory the
  kernel mapped before the domain could reach any server;
* an EROFS image, the read-only format of
  [chapter 16](16-storage.md#162-read-only-system-images), held in a file and read by the
  domain's own runtime;
* a file grant at a tree's owner, named by the owner's pid and the
  grant's number, which came with them from the code that made the
  grant;
* a facet's file grant, named by the facet's name alone: the
  file grant that the domain's **facet registry** (`erx_facets`, the
  table of every facet the domain holds, by name) has under that name,
  with the tree its server named for the grant, looked up afresh at
  each resolution;
* `ended`, a file grant that has gone, on which every request answers
  `eio`.

In this chapter, "grant" alone always means a file grant: a row of a
tree's owner that stands for one client domain's right to one tree
([chapter 11](11-security.md#1171-a-namespace-of-grants)). The
**root** is the place below the provider's tree where the entry
starts, and the **rights** are one of `ro`, `rw` and `rx`, with no
value for write and execute together.

A runtime keeps one namespace for all of its processes, held as one
`persistent_term` ([chapter 3](03-erlang.md#353-memory-and-garbage-collection))
that only `erx_ns`'s process writes.
Every resolution reads it in place, without a copy or a lock. It is
per domain, not per process, because every process of a domain holds
the same exports: a per-process table would hide paths without
protecting anything.

Root's session's table, abridged, has entries of this shape (the
pids and numbers are illustrative):

```text
/          release            ro
/data      facet data         rw
/tmp       core               rw   its runtime's file core, section 14.4
/proc      grant <0.215.0>,1  ro   its own erx_procfs, section 14.5
```

Notice that nothing in it names the storage domain. `/data` names a
facet, `data`, which the domain service minted for this session from
a row of the system manifest and handed to it by name
([chapter 11](11-security.md#1161-one-grant-one-grantee-one-process)).
The app's session got no such facet, so no path it writes can reach
what the `data` grant reaches. The storage and apps services appear at `/data`
and `/apps` this way in every session that holds their facets. All of
this is built. Control trees, such as the machine's, are reached
another way, through `/svc` (section 14.5.2).

### 14.1.2 Two domains, one server

Figure 14.1 shows root's session and an app's session over the same
storage domain. Each reaches the storage server through a grant of
its own, and the app's grant is rooted elsewhere in the volume, where
nothing above its root can be reached.

```mermaid
flowchart LR
  subgraph R[root's session]
    RD["/data rw"]
    RT["/tmp"]
  end
  subgraph A[app session]
    AP["/app rx"]
    AT["/tmp"]
  end
  subgraph S[storage domain]
    G1[grant: data, the volume's top, for root's session]
    G2[grant: packages, rooted below, for the app]
  end
  RD --> G1
  AP --> G2
  RT --> RF[root's own file core]
  AT --> AF[the app's own file core]
```

*Figure 14.1. Two domains' namespaces over one storage domain. Each
entry that crosses a wall ends at a grant made for that domain alone;
the app has no entry that leads above its grant's root, and neither domain's
`/tmp` is the other's.*

Even a grant's number and its owner's pid, leaked to the app, are
useless to it. A record from another domain reaches the owner in an
origin envelope whose domain the receiving runtime sets
([chapter 10](10-domains.md#105-the-origin-envelope)), and the owner
looks the record's grant up among the rows of that domain alone. A
number the owner gave to root's session names no row among the app's,
so the record answers `eacces`; an open's number answers `ebadf` the
same way
([design-file-requests.md, Admission](../design-file-requests.md#admission)).

### 14.1.3 Mounting and binding add no authority

A domain changes its namespace with three calls of `erx_ns`: `mount`,
`bind` and `unmount`. None can widen what the domain holds.

`mount` takes an owner's pid and a grant number, which reach only what
the domain was introduced to, or the name of one of the domain's own facets. `bind`
copies an existing entry narrowed to a subtree: `/data/projects` bound
at `/p` is an entry on the same grant, rooted at `projects`.
`unmount` removes an entry.

A facet's entry holds the facet's name, not a pid. Each resolution
reads it as the grant the domain's facet registry holds for that name
at that moment, with the lesser of the entry's rights and the grant's.
That choice makes recovery free: when the storage domain restarts and
the domain service hands the session a new grant, the next lookup of
`/data` finds it with no change to the table. A mount by pid works the
other way. `erx_ns`'s process monitors every pid its table holds, and
when one ends it rewrites that pid's entries to `ended`. A pid later
reused for another process never receives a mounted path's requests.
Both behaviors are built.

### 14.1.4 Resolving a path

How does `../notes.txt` find a file when the server that holds it is
behind a wall? One name at a time, on the client's side
([design-files.md, Resolving a path](../design-files.md#resolving-a-path)).

The resolver is `erx_path`, a pure Erlang module preloaded with
`prim_file`. It takes a path,
a table and a working directory as terms, and reaches a tree only
through two callbacks: one walks names on an entry, one reads a
symbolic link. Every runtime and every program's handler uses it, so
a path means one thing everywhere.

The resolver keeps a **place**: the path of the directory it has
reached so far, every name of which is a directory a walk answered.
A name joins the place only when a walk says it is a directory.
`..` removes the place's last name, and `.` leaves the place as it is.
Three rules follow:

* `..` is physical. After following a link, `..` names the parent of
  the link's target, the directory the walk came down through.
* `..` at the top of an entry steps out to the parent of the entry's
  mount point. At `/` it stays at `/`.
* `missing/..` answers `enoent` and `file/.` answers `enotdir`, because
  neither `missing` nor `file` was ever walked as a directory.

The server never sees `.`, `..` or a link it must follow. Every record
carries only plain names, up to 16 in one step; an owner whose walk
meets a link stops and answers how far it got, the client reads the
link's text, and the client resolves that text through its own
namespace. So a link to `/etc` on the storage domain's disk leads to the
client's `/etc`, and no server decides whether a link escapes a
grant's root. The resolver has a fuzz target.

## 14.2 One file record

Why does every request for a file, whether the file is on the SD card
or is `/proc`'s, take one shape? Because one declared record means one
grammar to check, one client in every runtime and tool, and one owner
that decides what a request may do before any file system code runs
([design-file-requests.md, The file record](../design-file-requests.md#the-file-record)).

### 14.2.1 File records

Inside the machine a file request is a **record**: an Erlang term
whose first element names the operation. `abi/protocols/file.txt`
declares them in the protocol `erx_file`: `open`, `close`, `read`,
`write`, `getattr`, `setattr`, `readdir`, `mkdir`, `unlink`, `rename`,
`link`, `symlink`, `readlink`, `statfs`, `fsync`, the extended-attribute
records, `lock`, `getlock`, `remove`, `rename_open` and `cancel`. The
generated `erx_file_grammar` decodes a record and holds each reply to
the shapes its record declares, and both come from that one file
([chapter 7](07-one-source.md)). For example,
`file:read_file/1` of a file one name below a grant's root begins with

```erlang
{open, Tag, {grant, 4, [<<"notes.txt">>]}, read, [], 0}   % place, access, flags, mode
```

A record names its **place** as `{grant, No, Names}`, names walked
from the root of the grant the number names, or `{open, N, Names}`,
names walked from the node of an open. It walks up to 16 names in one
step, at the owner. So an operation on a path, a `getattr`, a `setattr`,
an `unlink`, a `rename`, a `mkdir`, a `statfs`, is one record that
names its file by its names, and it makes no open: nothing it makes
outlives it. An `open` record answers the open's number and the qids of
the names it walked; an open with no access, which only holds its node,
is the tree's `hold/2` of a node: the bridge makes one for a walked fid,
the client for a path of more than 16 names, and a `mkdir` that asks to
`hold` answers one of the directory it made.

A walk that meets a symbolic link stops and answers where it stopped.
The record has not run, and the client's resolver reads the link and
goes on ([section 14.1.4](#1414-resolving-a-path)). A name that is
empty, `.`, `..` or holds `/` or a NUL byte is refused with `einval`.
An error is an OTP posix atom such as `enoent`, never a number. A
`write` reply also names the offset the bytes landed at, which an
append needs.

In the design the same declaration also gives the record's **binary
form**, in which a program's record reaches its session's file core
through a kernel call and one core's record reaches another's
through a shared ring. A record is a **head** and a **tail**: the head
is a fixed structure for its operation, every fixed-size field in
place and, for each text or list, the count of its bytes; the tail is
those bytes in field order, in the record's **slot**, the 64 KiB
that travels with it. So a path, a place's names and a write's bytes
all lie in the slot. The writer writes every byte, zero where no value
is, so each record has one encoding, and its head carries the version
of the layouts it was written against, which every reader checks. A
core reads each byte a program could change once, copying what it
checks before it checks it. A record has two forms with one layout:
the **caller's form** names its file by a path, which the core
resolves over the caller's table, and the **owner's form** by a
place, a grant's root or an open and the names walked from it. A
program writes only the caller's form, so its core refuses a grant, a
place's names or a lock's owner from it; the domain's own Erlang, the
bridge among it, may name places too. A member a record does not hold,
one of the other form among them, is absent from its Erlang term and
zero in its bytes, so a `mkdir` in the caller's form is a tuple
without its `name`, and `erx_file_grammar` checks a term against the
form its reader names. The values only a caller writes, `here` for
the description's own offset and `now` for the core's clock, are atoms
in a term and all ones in bytes, and such a value stands for the
whole tuple that holds it, so a time set to the clock is `{0, now}`.
Every path and every place says
whether a link at its end is followed, so an owner never runs an
operation at a link the operation should have gone through. A set of
flags, as the attributes' `valid`, is a `flags` type of the whole ABI,
which a record names as `@p9_getattr_mask`, so no bit is declared
twice
([design-file-requests.md, The record's binary form](../design-file-requests.md#the-records-binary-form)).

9P2000.L's bytes exist only at the machine's edges, where a codec
turns messages into records and back. The host link's **bridge**
(`erx_hostlink_9p`) is the built edge: through it `tools/erx files`
reads the machine's files. It keeps the host's fids, and maps each to
an open that it made at an owner through its domain's sender; a fid
that was only walked, never opened, is an open with no access
([design-file-requests.md, The bridge](../design-file-requests.md#the-bridge)).
The codec has a fuzz target.

In the design a grant that a server's mint makes exists before the
server has mounted its tree, and records on it wait for the root as a
read waits for bytes. A file request has no deadline of its own, as a
read of a disk has none: the block driver's call deadline ends a mount
on a silent device, and a caller in more of a hurry gives up by ending
the process that waits, which leaves the mount running for the next
caller
([design-startup.md, Waiting at use](../design-startup.md#waiting-at-use)).

### 14.2.2 A read, end to end

Here is one call, `file:read_file("/data/notes.txt")`, in a process of
root's session, traced to the bytes. Figure 14.2 shows the records.

1. `prim_file` hands the path to `erx_path` with the domain's table.
   The longest matching mount point is `/data`, a facet's entry, so the
   resolver takes the grant the facet registry has under `data`: an
   owner's pid, the grant's number and the rights of the entry.
2. `erx_file_remote`, the one client every Erlang caller uses, sends one
   `open` record for `notes.txt` from the grant's root, with access
   `read`. The record goes through the session's **sender**,
   `erx_file_sender`, which gives it an entry of its pool for the
   storage domain and sends it to the owner.
3. The owner receives the record in an origin envelope that names the
   session's domain. It checks the record's grammar and its pool
   entry, finds the grant among that domain's rows, and compares the
   rights, all before any callback of its tree. Then it runs: the
   tree's `root`, `walk` and `open` callbacks. It answers the open's
   number, N, and the qid of each name it walked.
4. The caller sends `getattr` on open N for the file's size, then
   `read` records on N, up to four at a time, and at the end `close` of
   N. Each record and each reply goes the same way. `read_file` returns
   `{ok, Bin}`.

```mermaid
sequenceDiagram
  participant C as caller (root's session)
  participant S as sender (root's session)
  participant O as owner of the storage tree
  participant T as tree callbacks
  C->>S: open, grant 4, notes.txt, read
  S->>O: the record, in an origin envelope
  O->>T: root, walk, open
  T-->>O: node, node, handle
  O-->>C: open N and the qids
  C->>O: getattr, open N
  O-->>C: attributes
  C->>O: read, open N, offset 0
  O-->>C: data
  C->>O: close, open N
  O-->>C: ok
```

*Figure 14.2. A file open and read between domains. The owner's checks
run before any callback of the tree. Every record after the first
travels as the first does, through the sender, and each reply returns
through the connection the owner sent it on.*

A **qid** in the replies is the server's identity for a file: a type, a
version and a path. One `read`, `write` or `readdir` record moves at
most 64 KiB. A longer read is several records, and a client sends
together those that lie below the file's size, four at a time. A file
of size 0, as a stream is, is read one record at a time. A listing is
read a page at a time from an open of the directory until an empty page
ends it. A client keys a file by the server's domain, the grant's
**tree** and the qid's path. A tree is the numbering the server draws
qid paths from, not the place a grant starts: in the design the `data`,
`packages` and `home` grants of the storage domain all lie in its one
volume and name one tree, so root's `/data/root/notes` and its home's
`/root/notes` are one file to every client, and two programs that map
it shared through the two paths share one copy.

A record walks from the grant's root, so no client sends an `attach`,
and an operation on a path makes no open to clunk afterwards. If the
walk of the `open` fails, no open exists: the reply is the error and
nothing was made. A client of another domain names an open by the
number its owner gave in that domain's rows, so a number learned by
another domain, or one that has ended, reaches no row and answers
`ebadf`.

### 14.2.3 The owner: grants, opens and records as rows

Each tree has one **owner**, a process that serves every client domain
of the tree, with the decisions in a pure core, `erx_fs_owner`, that
returns the effects to perform
([design-file-requests.md, Trees](../design-file-requests.md#trees)). Its
state is three tables beside the tree, rows and no processes:

* **grants.** A grant is a row with a number the owner draws from the
  runtime's one counter and never reuses, the client domain, the node
  the grant is rooted at, and its rights, `ro`, `rw` or `rx`. A
  grant holds at most 4,096 opens; past that an `open` answers `emfile`.
* **opens.** For each client domain, the opens its records made, by the
  number the owner gave: the grant they went through, their node, and
  the handle the tree answered.
* **records.** For each client domain, the records held from their
  arrival until the connection has taken the reply, by their pool entry.

A record from another domain goes through that domain's one sender,
`erx_file_sender`, a permanent child of `kernel_sup` whose end ends the
runtime. The sender keeps two pools of `file_records` (16) entries for
each domain it sends to, **work entries** and **wait entries**, and
tags each record with one. The record arrives as
`{erx_origin, D, {erx_file, From, Record}}`. `D`, set by the receiving
runtime, is the only domain whose grants and opens the record can name,
so a grant number of another domain answers `eacces` and an open
number `ebadf`. `From`, the sender the replies go to, must be of `D`
too: a record naming another domain's sender is answered to no one,
so no domain can have its reply taken as another's. A record from the owner's own domain is sent bare,
tagged with a reference, and takes no admission row
([design-file-requests.md, Crossings](../design-file-requests.md#crossings),
[Admission](../design-file-requests.md#admission)).

The owner checks each record, in this order, before any callback:

1. the grammar, which refuses a malformed record and a bad name with
   `einval`;
2. the pool entry the record arrived on;
3. the grant or open among the sending domain's rows;
4. the rights: a record that `erx_file_grammar:writes/1` marks as
   changing something, on a grant that is not `rw`, answers `erofs`.
   The marks come from the `changes` lines of `abi/protocols/file.txt`.

Only then does the record run, and every reply is held to its record's
shapes by `erx_file_grammar:decode_reply/3`, so a callback's malformed
answer reaches the client as `eio`.

An open ends exactly once: by its `close`, by a `remove` through it, by
the end of its grant, by the end of its opener, or by the end of its
domain. For the owner's own domain the owner monitors the process that
made the open; for another domain the sender closes the opens of a
caller that has ended. An ending open waits for the keepers of records
held on it, which answer them (`eintr` if nothing had begun), and only
then is its handle clunked.

Replies go out with `[nosuspend, notify]`, and a row stays until the
connection takes its reply, so a domain that stops reading holds only
its own rows. Whoever holds the owner's pid, a process of another
domain included, can send it any term, so it is a plain `proc_lib`
process and not a `gen_server`, which would act on OTP's system
messages.

### 14.2.4 Serving: the `erx_fs` behaviour

What does it take to write a file server? A callback module of the
`erx_fs` behaviour. The behaviour owns the records, the rows
and every check; the module answers questions about its tree
([design-files.md, Serving: the `erx_fs` behaviour](../design-files.md#serving-the-erx_fs-behaviour)).
The core of the interface:

```erlang
-callback root(Fs) -> {ok, Tree :: binary(), Node, qid()}.
-callback walk(Node, Name :: binary(), Fs) ->
              {ok, Node1, qid()} | {error, file:posix()}.
-callback getattr(Node, Fs) -> {ok, attr()} | {error, file:posix()}.
-callback open(Node, Flags, Fs) -> {ok, Handle} | {error, file:posix()}.
-callback read(Handle, Offset, Count :: 1..65536, Fs) ->
              {ok, binary()} | {error, file:posix()} | wait().
-callback readdir(Handle, Offset, Max :: 1..2621, Fs) ->
              {ok, [dirent()]} | {error, file:posix()}.
-callback clunk(Handle, Fs) -> ok | {error, file:posix()}.
%% A tree that writes adds write/4, make/4, setattr/3, unlink/4, rename/5 ...
```

Notice two things. The callbacks never see a grant number, a client or
a right: by the time `walk` runs, the owner has already checked all
three. And `write` and its kin are optional: a module that leaves them
out is read-only by construction, since the owner refuses every
writing record before it would need them. The refusal list is
generated from the `changes` lines of `abi/protocols/file.txt`, each
record marked as reading or changing ([chapter 7](07-one-source.md)).

The owner runs callbacks one at a time, in arrival order, for every
grant of its tree, so a tree needs no lock of its own against its
clients. Besides `/tmp` and `/proc`, the storage domain's F2FS server,
the device service's `/dev` and the display's window trees are
`erx_fs` modules
([chapter 16](16-storage.md#163-data-in-the-storage-domain),
[chapter 22](22-display.md#2211-a-windows-directory)).

### 14.2.5 Stream files and keepers

A read of `/dev/kbd` waits for a key that may never come. If the owner
waited in its callback, every other record of the tree, its writes, its
closes, even the `cancel` that would end the read, would queue behind
it.

So no callback waits for an event. A read or write that must wait
answers `{wait, Keeper, Request}`, naming the record's **keeper**: a
process of the tree that owns the event, such as the window's keyboard
queue. The owner monitors the keeper, hands it the request and goes on
with its next record. It hands the request over only if the record came
on a wait entry of the sender's pools, or from its own domain; a record
that came on a work entry answers `held`, and the sender sends it again
on a wait entry, so blocked reads of one domain can never take the
entries its other records need
([design-file-requests.md, Waiting](../design-file-requests.md#waiting)).
When the key arrives, the keeper answers the request once. A `cancel`
record, or the close of the open the record is held on, reaches the
keeper through the owner, so neither can be lost between them. A file
whose reads wait like this is a **stream file**. The window's `kbd` and
`mouse` reads have keepers, tested on the host.

A drive's volume and raw processes keep a medium's reads and writes
the same way, so a slow disk delays only the records on it. What they
wait for is their own work on the medium, every step of which has a
deadline, not an event, so their trees answer `{work, Keeper,
Request}`: the same keeper and the same cancel and close, but the
record stays on the entry it came on.

The alternative, a helper process per waiting read that a `cancel`
kills, loses input: the helper cannot say whether it took the bytes
before it died.

### 14.2.6 Clients

Erlang code reaches files through `prim_file`, ERTS's file layer, as
it does on any host. `prim_file` resolves the path with `erx_path`. A
local provider, the release slice or an EROFS image, answers in the
calling process. A grant goes through `erx_file_remote`, which sends
the records and turns the owner's error atoms into the answers
`prim_file` gives on a UNIX host, so `file:read_file/1` behaves the
same whatever server holds the file
([design-files.md, Erlang clients](../design-files.md#erlang-clients-prim_file-and-erx_file_remote)).
A record to an owner of the caller's own domain goes to the owner bare;
a record to another domain's owner goes through the sender.

A native program has no grant and sends no record itself. It sends its
`open`, `read` and `write` to its handler, and the handler runs the same
resolver over the program's table
([chapter 13](13-native-programs.md#1322-the-handler)). The bytes of
a read or a write move through the program's **data area**, memory the
session made and mapped into the program, rather than in messages on
the channel. What such a request costs is in
[design-file-requests.md](../design-file-requests.md), with the
design that replaces this path: a program's request is one record, sent
by one kernel call through a file gate to a file core in its session,
which answers it for the trees it holds or hands it to the tree's
owner, and records between domains travel core to core over record
lanes. Each open of a file that the core holds or an owner serves
names a **description** in that core, the one row of an open file's
state: a node of `/tmp`'s tree, or an open at the file's owner. The
opens of places the handler itself serves, a terminal's among them,
stay the handler's. A spawn, a fork or a passed descriptor
adds an open naming the same description, so they share one offset
and one authority, and the owner's open is closed once, by the core,
when the last of them goes. The description names that open by its
owner and the number the owner gave it, so a child's share outlives
the parent that opened it. The session's core has one table of these
opens for all its programs and its own Erlang, as a UNIX kernel has
one file table: a program past its descriptor limit is answered
`EMFILE`, and the programs together past the table less a reserve kept
for the Erlang `ENFILE`, so a program that fills the table never
makes the session's own opens fail. The core holds each program's
whole namespace as one table, which the handler makes once at the
program's start by joining its narrowed table with the session's own
names, `/bin`, the export's `/dev` and `/etc` names, and the handler's
`/dev/tty` and `/dev/draw`. The core answers every place of it: its
own trees, `/tmp`, the release slice that `find` and `grep` read, and
the session's commands at `/bin`, both fixed trees read from the boot
image's mapped pages, a release file opened only once the runtime's
check of its bytes has passed, which the core asks the first time a
program opens it and the session's file thread runs outside the core's
lock, and each directory listed with the mount points below it merged
in; an owner's grant, by a record; a name no entry
places, `ENOENT`; and a place whose provider has gone, `EIO`. Each
entry reaches the core with its provider's kind, one for each of the
core's three trees, a grant, a row, a provider that has gone and the
handler's names, so the kind alone tells the core which of its trees
serves an entry, and each tree's files report a `st_dev` of their own
that follows from it. A facet, `/svc` and the export's trees stand in the
table by name, as rows of a map the session's Erlang replaces when its
grants change, so a facet installed after a program starts reaches it
at its next call. Only an open of the handler's two names is answered
`elsewhere`, with the name it reached: the program asks its handler
for a terminal by that name, or for a window, after which it opens
`/dev/draw` again on the window's own tree; every other call at those
names, a `stat` among them, is the export's. So a program never needs
to know in advance which side serves a path, each call has one
resolution, one count of links and one table, and the handler, which
resolves nothing, cannot disagree with the core about what a program's
namespace holds. Each open is
carried only the way of the side that made it, and the working
directory is kept by the core alone. A program's namespace table comes with its
start, beside its working directory, user and group, and is replaced
whole only when a window's `/dev` stands in at its first open of
`/dev/draw`. At a server, the core answers from memory what the tree's
owner has filled into it, a file's attributes, a directory's names
when it has all of them and a file's pages. It holds each file it
keeps values of at the owner by one open of its own, so the file
keeps its identity and an unlinked file its storage while the core
needs them. Those opens take room in the owner's table of open
files, so when a client's open finds that table full, the owner first
has the core let go a file it keeps but nobody is using, and answers
`ENFILE` only when there is none. What the core keeps is bounded by
the owner's share (4 MiB for `/data`, 1 MiB for `system`, 256 KiB for each
drive's volume): a row for each file in a table laid out like the
grant and open tables, which reuses the row it freed last so that its
pages follow the shares rather than the files it has ever kept, and
names and page records in cells cut from the same reserve of pages
`/tmp`'s tree uses, by the same cutter, so a reply whose fills the
reserve cannot hold is answered `short` and run again, as a write to
`/tmp` is. Names, pages and the rows themselves are found through
balanced trees, the one kind `/tmp` uses, so a lookup at the core is
logarithmic. The core checks each fill whole before it takes any of
it, and a fill it cannot take, for want of room or because it is
malformed, is simply left out: the reply still goes, and the
references the owner offered with that fill come straight back in the
same call. A fill that replaces a file's values lets the old ones go
first, so it never makes room for what it replaces; when the old pages
still leave no room, that fill is not taken, and the file's next fill,
once they are gone, is. A
filled page is the block cache's own bytes, held by
reference; when the core drops it, by eviction or because the owner
reported its file changed, the reference joins its owner's list of
dropped pages, which waits as one entry on the one queue of what the
core hands its runtime, and the page counts in the share until the
core's port takes it off that list and the bytes are let go, so the
share counts exactly what the core holds. The same queue carries the
records the core hands its owners,
the cancels of those records and the closes it sends of its own, and
the port, the one sender of all of them, takes it whenever it has
filled from empty, so a close never overtakes a record handed on
before it, nor a cancel its record. In a session that port is one
port of the program driver, opened when the core is laid out at the
first program's start and kept as long as the runtime; it hands each
record to the process that owns its tree in that runtime, never to a
program's handler, and when it takes a
program's end it lets go of the program's data area, which nothing
queued reads any more. Each such owner is a row of the core, and the
only process whose replies its records take; the port monitors it
before anything reaches it, and the owner's end, however it comes,
ends the row, which answers `EIO` every record it still held,
so no record outlives the process it was handed to and no ended
program's place in the core stays taken. Whether to wake the port is part
of what every call of the core returns, worked out from the queue
itself, so no step can queue and forget to wake it. A queued record
keeps only its checked fields, in its request slot's own small room in
the core, which only that slot's next record overwrites; the bytes
nothing checks, a write's, stay in the caller's slot, and the port
copies them once, straight into the message it hands on. A cancel
takes one of the slot's two small cells rather than room of its own.
When a program or a client domain ends, the core queues a cancel
behind each of its records still in flight, which an owner acts on
only for a record it holds waiting, and then the caller's end itself,
and only when the port takes that end is the caller's memory let go,
so every record it queued has been taken first. The core makes itself only the opens, for reading or with
no access, that the owner would have made with no effect but that
hold, and ends their closes itself. Every other open, a writer's, a
create's or a raw disk's among them, is the owner's, with its own
handle and its own close, so whatever a tree does at an open or a
close, such as counting a disk's writers, it still does once for
each. With each reply the
owner hands it the files its step changed, read off the owner's own
state rather than the blocks it writes, and the core drops them after
taking the reply's fills and before the reply leaves, so it never
answers a state the owner did not have. The grant and open rows of
section 14.2.3 are rows of that core too. The owner makes a grant row
by one call into the core, only for a client domain whose lane is up,
and takes it back by another. Each grant has a table of 4,096 opens of
its own, so its opens never take another grant's room, and the core
makes the owner's checks itself, in C, before the owner sees a
record. A record names one grant: its later places,
a rename's destination among them, are looked up among that grant's
rows alone, so a rename between two grants answers `EXDEV` as one
between two file systems does. An open number the core does not
have, in any place, answers `EIO`, and its `close` succeeds with
nothing done: a client's own table already answers `EBADF` for a
descriptor it does not hold and sends nothing after its own close, so
such a number is one the server ended, by taking its grant back or by
its owner's end. So an owner's end ends every grant and open it made
in one step, and a client that keeps an ended owner's files open
holds nothing at the server. An open's number is 64
bits, an index and a generation, no generation starts again, and an
index whose generation is spent is never given out again, so a closed
number never names a later open. Beside
each row the core keeps the owner's own values for it, a grant's root
and an open's handle, which stay fixed while the row lives, without
reading them, and hands each back once, marked either for the owner
to let go or only for the core's edge to free, as when an ended owner
leaves nothing to let go. A row ends in two
moves: it stops taking records at once, and its values come back in a
close of the core's own, behind every record handed on before and,
for a grant, only after its last open has ended, so nothing that
still runs on a grant finds its root let go. So the owner keeps no
table beside its tree. A client domain's lane counts as
a caller of the core, as a program is of its session's, in one table
of callers and so under labels no program shares, so the
domain's end is its lane's end, which its runtime reports to the core,
and which ends the domain's grants as taking them back does; the
owner watches no domain
([design-file-requests.md, The serving core](../design-file-requests.md#the-serving-core)). That
core, the gate and the lanes are designed, not built
([design-file-requests.md, The ladder](../design-file-requests.md#the-ladder)).
The resolver of this chapter is one C function in that design, which
Erlang calls too, with the Erlang module as its test oracle.

## 14.3 Narrowing for a program, and shared mappings

What should a C program the user ran from the shell be able to open?
What its starter lets it open, and no more
([design-files.md, Narrowing for a program](../design-files.md#narrowing-for-a-program)).

### 14.3.1 The program's table

A program's namespace is a table in its handler, of the same type as a
domain's and changed by the same pure functions of `erx_ns`. By default
the starter names its own whole namespace; it can narrow it. Every
entry of the program's table lies on one of the session's own grants,
rooted at or below the starter's entry there, with rights no wider.
Suppose root's shell starts a program with only `/data/projects`
visible, read-only. The handler records one entry, on the session's
`data` grant, with root `projects` and rights `ro`. The program can
open `/data/projects/a.c`; `/data/notes.txt` answers `ENOENT`, and a
write anywhere answers `EROFS`. Narrowing is built.

The table is a value, not a handle: each request names its file by names
from the grant's root, and an open it makes belongs to the handler's
domain, so nothing needs cleaning up when the program ends but the
opens that the end of its opener closes.
The program cannot be a confused deputy ([chapter 2](02-microkernels.md#234-the-confused-deputy)), because it holds
no grant to confuse: every request goes through a handler that acts
only on the program's own table
([chapter 11](11-security.md#1172-narrowing-for-a-program)).

One kind of grant never reaches a program through its table: a
display's. A program draws only through its own window, so the
handler leaves out of every resolution of a program's path any facet of
the `windows` interface. The interface comes with the facet from the
system domain, which takes it from the manifest, never from the
display's server, and the handler reads it each time it resolves, so a
display whose grant arrives after the program started, one that
replaces another under the same name, and one installed under any name
and bound anywhere all stay out
([design-files.md, Narrowing for a program](../design-files.md#narrowing-for-a-program)).
The built handler drops such entries once, by their tree's name, when
it builds the table; the rule above is designed.

A session's local files, such as its release slice, are not on any
grant, so a program cannot reach them through the session's grants.
The session therefore runs a file server of its own, its **export**.
This is a second sense of the word: a file server, not the export of
a pid of [chapter 10](10-domains.md#104-exports-a-pid-is-a-name-not-an-authority).
The export is an `erx_fs` module in the session's own domain, with a fixed
tree of `/bin` (the session's commands), `/dev` (`null`, `zero`,
`urandom` and `tty`) and `/etc` (`passwd` and `group`). Every session
starts it as two grants of its own domain: an `rx` grant for `/bin`
and an `rw` grant for `/dev` and `/etc`. A program's handler joins
the export's `/dev` and `/etc` with the program's table each time it
resolves one of the program's paths, whatever the program was narrowed
to: with nothing mounted at `/dev`, `/dev` is the export's, and with an
entry there, such as the device catalogue root's session mounts, the
export's four devices stand before the entry, which takes every other
name; `/etc` is joined the same way, its `passwd` and `group` before
an entry such as the start service's `etc` tree. A program with a
window of its own has its own `/dev` and the export's `/etc`.
`draw` is the one exception for
the catalogue: a mounted facet serves no window, so a program's first
open of `/dev/draw` opens the program a window of its own, whose `/dev`
then takes the catalogue's place in the program's table
([chapter 22](22-display.md#2213-a-present-end-to-end)). A windowed
program's own `/dev` keeps `draw`, so its children share its window.
That much is built. One part is designed and not built: the export
serving the session's local providers as well.

### 14.3.2 Shared mappings

A program maps a file with `MAP_SHARED`. POSIX promises that the
mapping is the file: another process's `write` shows in it, and its
stores reach the file. Who holds the bytes?

A program never maps its file server's memory
([chapter 12](12-memory.md#1282-no-server-maps-what-a-client-can-delete)).
It maps a sealed object its session filled with ordinary reads, a copy
of the file as it was then. A copy is what `MAP_PRIVATE` asks for, so a
private mapping of any file is a copy-on-write child of that object. A
copy is the file only when the file cannot change, so `MAP_SHARED` is
made only of a file of the release slice or of an EROFS image, read-only,
and a shared mapping of any other file, one of `/tmp` or of a server's
tree, is refused with `ENODEV`. Nothing stands between a mapped file and
its owner, and no page fault waits on another domain. The price is
paid by programs that keep a database in a shared mapping, such as
LMDB and SQLite with `mmap_size` set; nothing in erXos does
([design-file-requests.md, Mapped files](../design-file-requests.md#mapped-files)).

Sealed objects for mappings are designed and not built. What is built
is a stopgap: a program's private mapping of a file is a copy its
library reads with `pread` at the `mmap`, which shows the file as it
was then, as the sealed object would, and a shared mapping of any file
is refused with `ENODEV`. musl reads its time zones and catalogs
through such a private mapping, so it reads them from any tree. A
program can map with `MAP_SHARED` only a memory object its session
already mapped for it, such as its window's buffer
([design-programs.md](../design-programs.md#shared-libraries-and-mappings-of-files)).

## 14.4 `/tmp`: a file system in Erlang

What does a complete file server look like from inside? `/tmp` is the
smallest one erXos has, and it is built
([design-tmp.md](../design-tmp.md)).

> **Background: RAM file systems.** A RAM file system gives fast
> scratch space that needs no disk. It keeps its files in memory, so
> they vanish when their owner stops. It needs no journal, since its
> files are not meant to outlive a crash.

Every domain that runs ERTS has its own `/tmp`, a tree in its
runtime's file core, charged to the domain's budget and lost when the
domain ends. Its programs reach it through the file gate, and the
runtime's own Erlang through `prim_file`'s `core` provider kind, whose
NIFs step the same tree by names, so both see one `/tmp`. The
server described below, `erx_ramfs`, is the tree's Erlang form, kept
as the oracle the core is checked against.

The owner holds the tree. The tree is one Erlang value kept by `/tmp`'s
owner, the domain's own, as an **own tree**: every callback the
owner makes is one step of a pure function, `erx_ramfs_core:step/4`,
on that value, in the owner's own process. Nothing else reads or
writes the tree, so each request is atomic against every other without
a lock, a request costs one message to the owner and its reply, and
the step function can be tested and fuzzed on its own.

Three choices, after FreeBSD's tmpfs, shape the tree.

* **An open keeps its node.** A node lives while a name names it or an
  open holds it, an open with no access included. A `stat` that races a
  rename over its name finds the old file or the new one, never
  `ENOENT`.
* **Data is pages, and holes are free.** A file's bytes are 4 KiB
  chunks in a map from chunk index to binary. A missing chunk reads as
  zeros.
* **A cap.** The tree counts its chunks, plus a fixed charge for each
  node and name, against a cap in the domain's startup limits. A step that would pass the cap
  changes nothing and answers `{error, enospc}`. The grant has
  no heap bound: a legal request meets the cap, or the grant's 4,096
  opens and its records on each pool, as a refusal, and what the tree
  and the grant hold in all is bounded by the domain's budget. A heap
  bound would not contain a client, since ERTS checks one against a
  collection's projected size, which no fixed multiple of the live
  words bounds, and its kill ends the service for every client at once.
  So a client at its declared limits can still pass a budget not sized
  from them and end the serving domain; for `/tmp` that domain is the
  client itself. Only an owner whose one grant is another domain's,
  such as a window tree, runs instead under a heap bound, four times
  its grant's figure: its kill ends that one client's grant.

Take `echo hello > /tmp/hi` from root's shell. The client sends an
`open` of `hi` that creates it, then `write`, then `close` to the
domain's own `/tmp` owner, bare, with no sender. The owner checks each
and calls `make`, `write` and `clunk` on `erx_ramfs`, each one step of
the tree it holds. The step for `write` checks the cap and puts one
chunk in the new node's map. Nothing leaves the domain, yet every
record passes the same checks that serve other domains.

The shape pays for its simplicity in time: every request is messages
between Erlang processes, and by the measurements
[design-file-requests.md](../design-file-requests.md) records, a
program's read from `/tmp` costs well above the same request answered
in C inside the session. In the design the tree is therefore held by
a core in C inside the runtime, which programs and Erlang both call,
with the same nodes, pages, cap and answers, and with the Erlang step
of this section kept as the oracle the core is tested against
([design-tmp.md](../design-tmp.md#where-tmp-runs)). There every charge
is the memory its thing takes, a cell of 384 bytes or a page, so the
cap bounds the tree's memory as well as its files, to about twice the
cap at worst ([design-tmp.md](../design-tmp.md#the-trees-memory)).

## 14.5 State is a file to read, control is a file to write

How does a user see a domain's run queue, or tell an app to reload?
State is a file to read, control a file to write. Each kind of fact
has one of three homes.

* **What the system sees**, such as a domain's processes or a CPU's
  load, is a path of the inspector, declared in `abi/inspection.txt`
  and shown at `/proc`, or, where it is the state of a system service,
  in that service's directory under `/svc`
  ([design-service-namespace.md](../design-service-namespace.md))
  ([chapter 7](07-one-source.md#78-declared-services-and-inspection-paths)).
* **What an app says about itself, and the commands it takes**, live
  in a file tree the app serves: a `status` file to read and a `ctl`
  file to write a command to.
* **A conversation**, an exchange that goes on over time, is a
  protocol with its own design.

Files are a view: Erlang messages stay each service's primary
interface.

### 14.5.1 `/proc`: the inspector as files

`/proc` is the inspector's tree of paths as a read-only file tree. It
is served by `erx_procfs`, an `erx_fs` module that each domain's
runtime starts in that domain and mounts at `/proc`
([design-live.md, The /proc tree](../design-live.md#the-proc-tree)).
Each inspector path is a directory with a `status` file holding its
record: `/proc/status` is the machine, `/proc/domains/7/status` a
domain, `/proc/processes/7.85.0/status` a process, written without
angle brackets so a shell needs no quoting. A `status` file has one
line per attribute, with its name, value and reporter separated by
tabs:

```text
% cat /proc/domains/7/status
processes	<count>	runtime
run_queue	<count>	runtime
```

The angle brackets stand for the live values; `runtime` is the
reporter that `abi/inspection.txt` names for both attributes.

A value that is not known prints as its status, `[unknown]`,
`[partial]`, `[unsupported]` or `[timeout 500]`, never as a guess. Every
field passes the field escape, so one line is one attribute whatever
bytes a reporter chose
([chapter 11](11-security.md#1112-text-from-untrusted-sources)).

A read of a `/proc` file is the query `erx:i/1` would make for that
path, which outside the system domain goes through the domain's
inspect facet. A path the facet's scope does not reach reads as
`enoent`. So `/proc` grants nothing `erx:i/1` in the same domain does
not, and each record has one gate for both forms. `/proc` and the
records README lists, such as each CPU at `/proc/cpus/N` and the
clock at `/proc/time/status`, are built.

Where FreeBSD has `sysctl`, erXos has the inspector's tree: every
system value is an attribute of it, and `erx:i/1`, `/proc` and the
host tool's `erx inspect` are views of it
([design-live.md, System values](../design-live.md#system-values-one-tree-many-views)).
The tree is read-only: configuration lives in the system manifest,
whose security properties a build check proves, and a writable value
would be a second, unproven way to change the machine. A `sysctl(3)`
reader for programs, mapping `hw.ncpu` to the size of `cpus_online` and so on, is
designed and not built.

### 14.5.2 A service's own tree: `/svc/NAME`

The system knows that the ntpd app is running, because the start service
recorded it. It does not know which server ntpd last heard from: only
ntpd knows that. Where does ntpd say it?

In its own tree. An app whose template declares that it serves `svc`
starts `erx_svc`, the SDK's tree server, and an administrator's
session finds the tree at `/svc/ntpd`
([design-app-trees.md, Overview](../design-app-trees.md#overview)).
The tree is flat
([design-app-trees.md, The tree](../design-app-trees.md#the-tree)):

| File | Read | Write |
| --- | --- | --- |
| `status` | what the app last set with `erx_svc:set_status/1` | refused, `eacces` |
| `ctl` | present only if the app takes commands; reads as empty | one command a write |
| any other name | bytes the app set with `erx_svc:set_file/2` | refused, `eacces` |

*Table 14.1. The files of an app's tree.*

`status` uses the same line form as a `/proc` `status` file's first
two fields, name, tab, escaped value, so one parser reads both. A
write to `ctl` is one command line of at most 4,096 bytes, handed to
the process the app named. The write succeeds if the app answers `ok`
and fails with the app's errno otherwise. A `write` record's reply carries no text
back, so a refusal's reason goes to the app's log
([design-app-trees.md, Commanding: `ctl`](../design-app-trees.md#commanding-ctl)).

Figure 14.3 shows how `service ntpd status` reads both homes: the run
state from `/svc/start/rows/ntpd`, then ntpd's own words from
`/svc/ntpd/status`.

```mermaid
flowchart LR
  U[service ntpd status, in root's session] --> P["/svc/start/rows/ntpd"]
  U --> S["/svc/ntpd/status"]
  P --> I[inspector: the start table's record]
  S --> F[svc facet of root's session]
  F --> E[erx_svc in ntpd's session]
  E --> N[ntpd's last set_status]
```

*Figure 14.3. An app's tree beside `/proc`. The run state is what the
system observed; the rest is the app's to say, served by the app and
reached through a facet, never stored in the inspector.*

The same directory holds every other service's control tree, not
only apps'. `svc` is an interface, and `/svc` is a namespace entry in
every domain whose names are the facets of that interface the domain
holds, each under its service's name: `/svc/start`, the start table's
commands, and `/svc/machine`, the machine's end, which the system
domain serves; `/svc/bluetooth`, which the Bluetooth domain serves; and
each serving app's tree. Who holds each is unchanged by where it
appears: the manifest's grant lines grant a system service's tree, and
the domain service grants an app's to each session whose template holds
the `start` facet
([design-app-trees.md, The construction](../design-app-trees.md#overview)).
A holder cannot pass a tree on to another domain, so those grants are
all its holders
([design-app-trees.md, Granting](../design-app-trees.md#granting)).
So one question finds a `ctl`: a device's is under `/dev`, any other
service's under `/svc/NAME`. The state the system reports of a system
service is designed to appear in the same directory: the inspector's
records of the service, shown by the reader's own runtime as `status`
and the directories beside it, so a write to `/svc/cpufreq/ctl` is read
back at `/svc/cpufreq/clocks/arm/status`, a session that may not
command a service still reads it, and `/proc` keeps the machine's
([design-service-namespace.md](../design-service-namespace.md)).
Whether a directory is a system service's or an app's follows from the
name the domain service installed the tree under, the service row's
name for a system service and a form of its own for an app, never from
what the name spells, so an app that takes the name of a service its
board lacks stays an app. The built system shows those records at
`/proc`. No link in a tree of the `svc` interface is
followed, so a tree cannot point a reader at another's. The system
domain holds no `svc` facet; it mounts its own `start` and `machine`
trees at the same paths, each entry keeping the interface the domain's
declaration of what it serves gives the tree, so the entry is marked
as a facet's is, and a tree the declaration lacks is never mounted
([design-app-trees.md, The namespace entry](../design-app-trees.md#the-namespace-entry)).
When ntpd's
session ends, its facets end and `/svc/ntpd` disappears. The whole of
`/svc` is built with the start and machine trees; the trees of apps and
of Bluetooth are designed and not built.

## 14.6 Familiar only where true

Every familiar name in erXos faces one review question: what does
this promise that it does not do? A UNIX user must get what they
expect, or a clear refusal
([design-app-trees.md, What FreeBSD does](../design-app-trees.md#what-freebsd-does)).

**`/proc`.** A UNIX user expects to read live process state with
`cat` and `grep`, and gets it, with domains, CPUs and the clock
besides. What it does not do is accept writes. `erx_procfs` has no write
callback, so its owner refuses every writing record before the tree
sees it, and no file of `/proc` is a way to change a process. Debugging and
tracing are separate tools with their own authority
([chapter 21](21-live-machine.md#213-tracing)).

**`/dev`.** A program finds `null`, `zero` and `urandom` where it
expects them, and they behave as on UNIX. `tty` is a name and not a
file: a walk and a `stat` reach it, and an open answers `ENXIO`,
because a terminal in erXos is not a file of the protocol. Its
reads, modes and readiness belong to the program protocol and the
session's line discipline, the code that edits and echoes typed input
as `termios` asks
([chapter 13](13-native-programs.md#137-the-posix-lite-personality)).

**`/etc/passwd`.** A program that calls `getpwuid` finds its own
principal and `nobody`, user 65534, the owner a file shows when its
server records none, and musl reads that file and `/etc/group` and
nothing else: with no `nscd` to ask, a name neither lists is simply
absent. What it must not promise is that modes tell
users apart. `chmod` changes the mode a server records, whose owner's
triplet every tree enforces for every holder alike, as a catch on the
file; `chown` fails with `EPERM` unless it changes nothing, which
`liberx` decides from the file's `stat` without a request of its own;
`utimensat` and `futimens` set the times a server records, through a
grant that takes a write, as `chmod` does; and grants
alone decide which files a program reaches at all. So `access` and
`test -w` answer from the rights of the grant the path resolves
through, met with the owner's triplet, and predict what `open` does
([design-programs.md, The POSIX-lite personality](../design-programs.md#the-posix-lite-personality),
[design-authority-ux.md, A file's mode](../design-authority-ux.md#a-files-mode)).
The session's export serves these `/dev` and `/etc` files and is
built; a program reaches its `/dev` files by path, and its `/etc`
files are designed to follow (section 14.3.1).

## 14.7 When a part fails

What does the user see when a part dies?

* **A file server's domain ends.** Its owners and their grants end, and every open
  descriptor on them answers `eio`. In the design's serving core, a
  memory error in its C ends the whole domain this way, every tree it
  serves at once, where a fault in an owner's Erlang ends what that
  owner's supervisor ends, `/data`'s domain or one drive's medium,
  and the error may damage the domain's memory before the domain
  ends, so a clean `eio` is the outcome of a fault it stops at, not a
  promise for every memory error
  ([design-file-requests.md, Security](../design-file-requests.md#security)). A facet's entry finds the new grant
  at the next `open` once the server restarts; an entry mounted by pid
  becomes `ended` until it is unmounted.
* **A client process ends with files open.** For the owner's own
  domain the owner's monitor on the process that made each open fires,
  after every record the process sent, and the owner closes its opens;
  for another domain the sender closes them. A removed file it held
  open is freed.
* **A client domain ends.** The owner learns it from its watch of the
  connection, and every grant and open of that domain ends.
* **`/tmp`'s owner crashes.** Its supervisor restarts it, at most once
  in five seconds. `/tmp`
  comes back empty and is mounted again, files open before answer
  `eio`, and a crash report goes to the log.
* **`erx_ns`'s process crashes.** The table lives in the persistent
  term, not in the process. A restarted process reads it and monitors
  its grants again.
* **A request is malformed.** The owner refuses it before any
  callback runs. `/tmp`'s step function answers every request the
  callbacks can build, with an error where it refuses, so nothing a
  client sends crashes the tree.

A domain that floods a server fills its own lane and waits in its own
runtime ([chapter 10](10-domains.md#1024-when-a-lane-is-full)). A
tree grant carries no count of its own: a domain holds at most
`file_records`, 16, records at a time on each of its two pools at the
tree's owner, within the client's own reservations, and a domain that
stops reading its replies holds only its own rows there
([design-file-requests.md, Admission](../design-file-requests.md#admission),
[design-grants.md, Limits](../design-grants.md#limits)).

## 14.8 Design choices

Each of these lost, for a stated reason
([design-files.md, Alternatives considered](../design-files.md#alternatives-considered)).

**One machine-wide tree with permission bits.** Owner and mode bits
would decide who reaches a file, with three triplets for three classes
of user. Authority would then live in a second
system beside exports and facets, which every service would have to
check; a namespace built from grants needs no check beyond the
funnel's.

**9P2000.L inside the machine.** One protocol would then serve the
machine and the host link alike. But a protocol whose handles cost a
walk and a clunk around every path call, whose owners cost a monitor
between domains for each process that holds a fid, and whose terms
need a grammar checked on both sides, charges every file call for what
only an outside client needs. The machine's own protocol is the file
record of section 14.2, declared once in `abi/protocols/file.txt`,
with 9P2000.L at the bridge and its codec alone, where a host's fids
become opens with no access
([design-file-requests.md, Alternatives considered](../design-file-requests.md#alternatives-considered)).
The record also holds what 9P2000.L lacks: a path operation that names
its file by names, and a rights check generated from one table.

**A program that speaks the protocol itself.** Each program would hold
grant numbers and send records. A program would then be a domain, with a
lane to every server, and could be a confused deputy. Its handler is
cheaper and confines it.

**Servers that follow links.** Each server would then decide whether
a target escapes the grant's root, and links to other mounts could
not work. Handing the text back to the client settles both.

## Summary

Each domain's namespace is its own. An entry that leaves the domain
holds a file grant's owner and number or a facet's name, so a path reaches only
servers the domain was given, and
mounting or binding never adds authority. One pure resolver,
`erx_path`, gives every path one meaning on the client's side;
servers see only plain names and never follow links. Every file request
is one declared record, checked by a generated grammar inside the
machine, and 9P2000.L is spoken only as bytes at its edges. A server is
an `erx_fs` callback module run by the tree's one owner, whose grants,
opens and records are rows of its state; the owner checks grammar, pool
entry, grant and rights before any callback, ends each open exactly
once, and hands waiting reads to keepers. A
native program reaches files through its session's file core, over a table
narrowed from its starter's. `/tmp`'s tree is one owner and one pure
step function. `/proc` shows what the
system observes, read-only, and an app's own words and commands belong
in its tree at `/svc/NAME`, which is designed. Familiar names stay
only where they behave as a UNIX user expects, or refuse with a clear error.

## Where to read next

* [design-file-requests.md](../design-file-requests.md): the file
  record, the owner and its rows, the sender, admission, waiting and
  the bridge, with the measurements that shaped them.
* [design-files.md](../design-files.md): namespaces, the resolver, narrowing, the `erx_fs`
  behaviour and shared mappings, with their invariants and tests.
* [design-tmp.md](../design-tmp.md): the RAM file system's data model,
  its step function and its verification.
* [design-app-trees.md](../design-app-trees.md): `/svc/NAME`, its
  status lines, `ctl` and FreeBSD's `service` command beside it.
* [design-live.md, The /proc tree](../design-live.md#the-proc-tree):
  every `/proc` path, the name encoding and the inspector behind it.
* Rob Pike, Dave Presotto, Sean Dorward, Bob Flandrena, Ken Thompson,
  Howard Trickey and Phil Winterbottom, "Plan 9 from Bell Labs",
  *Computing Systems*, 1995: per-process namespaces and 9P.
* Rob Pike, Dave Presotto, Ken Thompson, Howard Trickey and Phil
  Winterbottom, "The Use of Name Spaces in Plan 9", *Operating Systems
  Review* 27(2), 1993: why a private namespace replaces a global tree.
* FreeBSD's `tmpfs(4)` manual page: the RAM file system behind `/tmp`'s
  choices.
