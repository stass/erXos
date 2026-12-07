# Authority at the shell: what a person sees of grants

This document owns how erXos's authority appears to a person at a
shell: what the long listing shows, what `chmod` changes, how a program
is handed access, how to see what a session, a program or an app holds
and where each holding came from, what a refusal says, who `id` says
you are, and what a remote login holds. It adds no rule that admits or
refuses anything. Those stay where they are enforced:
[design-files.md](design-files.md) for namespaces and grants over
files, [design-app-model.md](design-app-model.md) for the chain from
the board to a program, [design-domains.md](design-domains.md#facets)
for facets and grant records, [design-programs.md](design-programs.md)
for a program's handler and [design-login.md](design-login.md) for
logins.

The design is one construction. What a session holds is one table, the
checks read it, and every surface a person meets is a rendering of the
same rows, by one function each. A surface therefore cannot disagree
with what is enforced, and a UNIX surface with no row behind it (a
file's owner and group, a superuser, a question that asks for
permission) is absent.

It covers the shell, files, programs, `/proc`, `/svc`, errors, the
identity commands and remote logins. The desktop is outside it but for
[one paragraph](#the-desktops-panel).

## Context

### The problem

erXos has one authority system. A domain reaches a file only through an
entry of its private namespace, so that holding a path is holding a
grant ([design-files.md](design-files.md#resolving-a-path)). It reaches
a service only through a facet it holds
([design-domains.md](design-domains.md#facets)). A program holds the
part of its session's table that its start names
([design-files.md](design-files.md#narrowing-for-a-program)). No owner,
group or superuser takes part in any of these decisions.

UNIX's surfaces describe another model: three classes of user for each
file, a superuser, and one mount table for the whole machine. Carried
over unchanged they fail a person in the places this table lists.

| Where authority meets a person | What UNIX's surface says | What decides on erXos |
| --- | --- | --- |
| the long listing | three triplets, an owner and a group | the caller's entry and the file's one enforced triplet |
| `chmod`, `chown` | who may do what to the file | a mode cannot tell one holder from another, and no file has an owner |
| a refused write or start | "Read-only file system" or "Permission denied" | whether the name, the caller's holding, the file or the volume refused, each with a different remedy |
| "what can this program reach?" | nothing; on UNIX it is whatever its user can | the program's table, fixed at its start |
| "where did this access come from, and how is it taken away?" | nothing | the act that made the holding |
| `id`, `su` | a user, its groups, and a way to become root | a principal and a session; a session never gains |
| a remote login | the same user with the same rights | the template of the principal the front end logs in |

Each row is a failure the survey below names: a control that promises
what it does not do, a familiar error with an unfamiliar cause, or
authority attached to something the person cannot see.

### What other systems show

The survey behind this section read papers and official documentation,
no source code; [References](#references) gives each source and how far
it was read. FreeBSD's and Plan 9's own texts were fetched and read for
this document and are cited by file and line.

* **Designation, not admonition.** Yee's principles for secure
  interaction ask that "the natural way to do any task should also be
  the secure way", that authority pass only "as a result of an explicit
  action that is understood by the user to imply granting", that a
  person can review and revoke the authority they gave, and that an
  interface "must not generate the impression that it is possible to do
  something that cannot actually be done" [1]. He names the two
  strategies: with designation the act that names a thing also grants
  it, while with admonition "the program initiates the request for
  authority, so the user might not have the context to decide" [2].
  Polaris ran unmodified applications this way, and its users "for the
  most part" were not aware of it [3]. Android's install-time
  permission list held the attention of 17 percent of the people
  measured [4].
* **Plan 9.** A process's world is its name space, built with the same
  `bind` and `mount` that arrange everything else, so there is no grant
  command [5]. `ns` prints it "in the form of an rc(1) script that
  could, in principle, recreate the name space" [6]. The host owner is
  "just a regular user that happens to own the resources of the local
  machine" [7]. That a name never bound reads as an ordinary missing
  file is what the model implies; no source read here states it.
* **FreeBSD Capsicum.** A use beyond a capability's rights has an error
  of its own: errno 93, `ENOTCAPABLE`, "Capabilities insufficient", for
  when "an operation on a capability file descriptor requires greater
  privilege than the capability allows" [8]. Its authors chose a
  separate error for "distinguishing them from other failures", and
  extended `procstat` so that `procstat -fC` lists each descriptor's
  rights [9][10]. They are frank about the cost: "the single largest
  problem ... is programmability", and `gzip` took 409 lines to
  sandbox, because it reaches for things nobody named [9].
* **Fuchsia** (public documentation only). A capability that cannot be
  routed closes the client's channel, and the log names the capability
  and the component that lacked it [11].
* **Sandstorm.** Each grant is saved with a label shown when a person
  audits it, so that "it is always possible to tell not just who has
  access but how they got access", and access is revoked along the
  path it was given [12].
* **What goes wrong.** On macOS a refusal by the privacy database
  reaches a shell as the ordinary "Operation not permitted", with
  nothing a shell tool can show as its cause (user reports, read as
  search excerpts only) [13]. In Flatpak a person who had denied an
  application all file access still saw its file chooser reach
  everything: two views of authority that disagree [14].

Taken from these: naming a thing is the grant; one command prints what
is held in the words that built it; a refusal by a capability has its
own error and names the missing thing; every holding shows how it came
about and ends the same way. Not taken: prompts of any kind, and a
second authority system beside the first.

### Requirements

Each names who needs it.

* **AUR1.** A surface that shows a right shows the caller's own, and
  shows it exactly when the use it predicts is admitted. For a person
  deciding what to try, and for a script's `test -w`.
* **AUR2.** A UNIX surface with nothing true to show is absent, or
  prints `-` in a column that stays for the scripts that count columns.
  For a UNIX user, who otherwise acts on a fact that decides nothing.
* **AUR3.** Handing a program access is naming it on the command line,
  and nothing asks a question. For a person who runs a program with
  less than they hold.
* **AUR4.** One command prints what a session, a program or an app's
  session holds, each holding with the act that made it. For a person
  asking why something is or is not reachable, and for a review of an
  app.
* **AUR5.** A refusal's error tells the kind of cause, and whoever can
  act on it is told which holding refused. For a person who needs the
  next step, and for a script that reacts to the error.
* **AUR6.** A refusal tells its reader nothing that reader does not
  hold. For every other domain.
* **AUR7.** Every holding ends by the inverse of the act that made it.
  For a person taking access away.
* **AUR8.** `id` and `whoami` answer with the principal and the
  session, and nothing run in a session changes either. For a person,
  and for a script's `id -u`.
* **AUR9.** What a remote login holds is stated in one place, and is
  the system principal's template only where the board says so. For the
  board's author and for the review of a release manifest.
* **AUR10.** No surface adds a round trip to the operation it
  describes. For `ls -l` of a large directory.

Not required, each with what stands in its place:

* a question that asks a person to approve a grant; a refusal and its
  note stand in its place ([design-app-model.md](design-app-model.md)
  leaves prompts out of scope);
* modes that tell users apart; grants do that;
* taking one service from a living session; the session's end takes all
  of them ([design-service-namespace.md](design-service-namespace.md#who-reads-it));
* narrowing a command to its arguments without being asked; `within`
  does it when asked;
* a mark on the screen that a program cannot forge; it belongs to the
  desktop.

## Overview

### One table

A session's holdings are rows of two kinds, and each is already the
thing its check reads.

| Row | What it is | Where it is kept | What it carries |
| --- | --- | --- | --- |
| an **entry** | a path of the session's namespace and the tree behind it | the domain's namespace table ([design-files.md](design-files.md#building-binding-and-mounting)) | the mount point, the provider and its root, two rights (`write` and `exec`; every entry reads), and its source |
| a **service** | a facet the session holds | the session's facet registry, and the domain service's grant record ([design-domains.md](design-domains.md), "Grant records") | the service's name, the scope or operations the grant allows, and its source |

A program's holdings are a table of the same type in its handler,
built from its session's when it starts, and the rights beyond files
its record holds: `inspect`, `signal` and `net`
([design-programs.md](design-programs.md#facets),
[design-app-model.md](design-app-model.md#narrowing)).

The **source** of a row is the act that made it. The set is closed: a
row is made only by one of these acts, and ends only by that act's
inverse.

| Source | The act | Who acts, and when | The row ends |
| --- | --- | --- | --- |
| `template` | a line of the board's manifest for the principal's session template | the board's author, before the session exists | when the session ends |
| `offer` | an app's request for a service the board offers it and the machine's settings do not deny ([design-app-model.md](design-app-model.md#what-an-app-holds)) | the app's author and the board's, at the app's start | when the app's session ends; a `deny` setting or the app's removal keeps it from the next start |
| `rule` | a fixed rule of a design: an app's own package, a session's code objects, the export every program of a session holds | the design | with its holder |
| `mount` | `mount` in the session | a person at the shell | `umount` |
| `start` | the command line that started a program: what follows `within`, or all that its session holds when the line has no `within` | a person at the shell, or a program that starts another | when the program ends |
| `granted` | a grant to a running domain ([design-system.md](design-system.md#granting-a-running-domain)) | a service, acting on a person's choice | the facet's exit |

The first three exist before their holder runs. The last three are made
while it runs, each by an act that names what it hands over. No row is
made by answering a question, and nothing a holder does while it runs
gives it a row it could not already reach: `mount` only rearranges what
the session holds (F3 of [design-files.md](design-files.md)).

A row's source is never an argument. Each constructor stamps its own:
the session plan stamps `template`, `offer` and `rule`; `erx_ns:bind/2,3`
and `erx_ns:mount/3` stamp `mount`; the handler's narrowing stamps
`start` on what the command line named and `rule` on the export;
`erx_domain:grant/4` stamps `granted`. A caller therefore cannot label
a holding as something it is not.

### One function for each surface

| Surface | What it renders | Read from |
| --- | --- | --- |
| `ls -l`, `access`, `test -r`, `-w` and `-x`, `#file_info.access` | one entry's rights met with one file's mode | [the rights function](#the-rights-function) |
| `mount` with no argument | the caller's entries | the namespace table |
| `ns` | every row, with its source | the table, the registry, the handlers, the grant records |
| a refusal's error and its note | the row that refused, or that no row covers the name | the resolution that refused |
| `id`, `whoami` | whose table it is | the session's start record |
| `umount`, a program's end, a session's end | the inverse of a row's source | the same constructors |

Nothing in the right-hand column is a copy kept for showing. That is
the whole argument that a surface tells the truth: it has nothing else
to read.

### The rights function

```erlang
-spec allows(Entry :: rights(), Mode :: non_neg_integer(), Type :: file | directory) ->
          #{read := boolean(), write := boolean(), exec := boolean()}.
```

`rights()` is an entry's rights, `#{write := boolean(), exec :=
boolean()}` ([design-app-model.md](design-app-model.md#where-execution-is-allowed)).
`Mode` is the mode the file's server reports.

| Right | For a file | For a directory |
| --- | --- | --- |
| `read` | the owner's `r` bit | the owner's `r` bit: listing it |
| `write` | the entry's `write` and the owner's `w` bit | the entry's `write` and the owner's `w` bit: adding and removing names, which also needs `exec` |
| `exec` | the entry's `exec` and the owner's `x` bit: starting it or mapping it as code | the owner's `x` bit: looking a name up in it |

Each right has the same shape: what the holder's entry allows, met with
what the file allows. Read is the right every entry carries, so only
the file's bit remains; searching a directory needs no right of the
entry, so again only the bit remains.

The function has no rule of its own. It is composed of the checks' own
predicates, not written beside them: the entry's two bits are the path
resolver's, by which it refuses, and the mode's three are the one
permission rule every tree shares (`erx_fs:open_permitted/3` and
`erx_fs:search_permitted/1`; [design-tmp.md](design-tmp.md),
"Permissions"). Where a predicate has an implementation in each
language, as the trees' rule has for a tree served by the C file core
and one served in Erlang
([design-file-requests.md](design-file-requests.md)), AU1's property
test runs against each kind of tree, and that test is what holds the
view to the checks.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
| --- | --- | --- | --- |
| **AU1.** A surface shows a right exactly when the use it predicts is admitted, at the instant it reads | every such surface calls `allows/3` and nothing else, and `allows/3` is the checks' own predicates; a tree's server reports the mode it enforces | a surface that reads the mode or the entry by itself; a server that refuses what its reported mode allows | a property test of `allows/3` against the operations, over generated rights, modes and types, on each kind of tree; the seeded faults of [Verification and testing](#verification-and-testing) |
| **AU2.** A refusal's `errno` names its cause, and each cause has one `errno` | every refusal is first one of a closed set of causes, and one table maps cause to `errno` ([Refusals](#refusals)) | a check that returns an `errno` directly | the cause table's test; a build check that the file core and the handler return a refusal's `errno` only through the table |
| **AU3.** A refusal's note names only what its reader holds | the note is computed in the namespace of whoever started the refused program, from that table alone; a path that table does not cover is not named | a note computed in the session's whole table for a starter that is itself narrowed | a test with a narrowed starter and a narrower program |
| **AU4.** Every row has one source, from the closed set, and ends by that source's inverse | each constructor stamps its own source and no interface takes one | a constructor that copies a source from its caller | a test of each constructor; the type has no setter |
| **AU5.** `ns` prints what is held, not what was asked for | its lines are read from the tables, and a program's `within` line is derived from its table | printing a remembered command line | a round trip: the printed line, run, gives a program whose `ns` prints the same rows |
| **AU6.** Nothing a session runs changes its principal or widens its own table | a session's principal is set when the domain service starts it, and no call changes it ([design-domains.md](design-domains.md#principals-sessions-and-quotas)); rearranging and narrowing never add authority (F3 of [design-files.md](design-files.md)); configuration only narrows (AM1 of [design-app-model.md](design-app-model.md)); a `granted` row is made by a service, never by its holder | a command that starts a session of another principal from inside one and hands its lines to the caller | the catalog test: no command of UNIX's user switching exists |
| **AU7.** A login starts a session of its own, of a principal its front end's row admits | the login service checks the name against the row's `admits` before any credential, and no operation hands out a line of another login's session | an operation that lends a line; a check after the credential | the login service's tests; the manifest check's sample for a release manifest |

## A file's mode

A file's mode says what the file allows whoever reaches it. It does not
say who. The server of the file's tree enforces the owner's triplet for
every holder alike, by the one rule every tree shares: `r` to open a
file for reading or to list a directory, `w` to open for writing or to
truncate, `w` and `x` on a directory to add or remove a name in it, `x`
to look a name up in a directory; a refused check is `EACCES`
([design-tmp.md](design-tmp.md), "Permissions"). The `x` bit of a file
is met with the entry's `exec` when the file is started or mapped as
code (AM2 of [design-app-model.md](design-app-model.md)).

A mode is not an authority. It cannot tell one holder from another, and
whoever holds a writable entry over the file may change it, since
changing a mode needs the entry's `write` and nothing of the mode. It
is a catch, like the write-protect tab of a card: `chmod a-w notes.txt`
stops everyone's writes, the writer's own included, until someone who
may write the tree sets the bit again. What keeps one party out of
another's files is that it holds no entry over them.

The trees know one user, who is no superuser. A session of `root` is
refused by a mode as any other session is.

**What is stored and not read.** A mode has nine permission bits and a
file has an owner number and a group number, because the formats and
9P2000.L carry them. erXos stores them, `stat` and `#file_info{}`
return them, and `chmod` sets every bit it is asked to, so an archive
unpacked and packed again keeps its modes and a card read on another
system shows them. Nothing on erXos reads the group's or the others'
triplet or either number to decide anything, and no surface made for a
person shows them. `stat` returns the stored mode and not the caller's
rights: a program that copies modes, as `cp -p` and `tar` do, would
otherwise strip the bits its own entry lacks from every file it
copies, which is a wrong answer nobody sees.

**`chmod`** keeps FreeBSD's grammar and sets the stored mode
([design-shell.md](design-shell.md#text-commands)). A clause that names
only the group or the others changes bits nothing reads. Through an
entry without `write` it is refused by the entry, as any change is.

**`chown` and `chgrp` are not commands.** No file has an owner or a
group to change. The C calls keep the answer
[design-programs.md](design-programs.md) gives them, `EPERM` unless the
call changes nothing, so a program that restores the numbers it read
succeeds.

## The long listing

`ls -l` writes POSIX's seven fields, so a script that takes the fifth
for the size still finds it, and three of them differ from FreeBSD's.

```text
% ls -l /home/alice
total 4
-rw-  1 -  -  1138 Nov 26 09:11 notes.txt
-r--  1 -  -   220 Nov 26 09:12 release-notes.txt
drwx  2 -  -   512 Nov 26 09:15 src
-rwx  1 -  -  9120 Nov 26 09:20 hello
```

* **The first field** is the file's type and one triplet: the caller's
  rights, as `allows/3` gives them for the entry the name resolves
  through. FreeBSD writes three triplets for three classes of user
  (`bin/ls/print.c:201-240`); erXos has one class, whoever holds the
  entry, so it writes one. A symbolic link shows `l` and the rights of
  what it reaches.
* **The owner and group fields** print `-`, the mark every command
  prints for a value it does not have (SH3 of
  [design-shell.md](design-shell.md)). No file has an owner or a group
  that a person could use.
* The link count, size, time and name are FreeBSD's.

The same directory, listed by a command that was handed it read-only,
shows what that command may do:

```text
% within /home/alice -- ls -l /home/alice
total 4
-r--  1 -  -  1138 Nov 26 09:11 notes.txt
-r--  1 -  -   220 Nov 26 09:12 release-notes.txt
dr-x  2 -  -   512 Nov 26 09:15 src
-r-x  1 -  -  9120 Nov 26 09:20 hello
```

A name that is itself a mount point takes the rights of its own entry,
not of the entry its directory resolves through
([design-files.md](design-files.md), "Listings across mounts").

`access`, `faccessat`, `test` and `#file_info.access` answer by the
same function, so `test -w FILE` and the `w` of the listing agree, and
both predict `open`. Stock OTP fills `#file_info.access` by calling
`access(2)` (`otp/erts/emulator/nifs/unix/unix_prim_file.c:755-763`),
so the field means on erXos what it means on the host.

The listing costs what it cost without the rights: one listing of the
directory and one `getattr` for each name. The rights come from that
`getattr`'s mode and from the caller's own table, which is read in the
caller's domain ([What each operation costs](#what-each-operation-costs)).

## Naming is granting

A session is born holding what its template states, and an app's
session what the app asked for within the board's offer. After that,
the acts that hand anything to anything at a shell are command lines,
and each names what it hands over.

* **`within [-f RIGHT]... [-w PATH]... [PATH...] -- COMMAND`** starts
  the command holding the named paths and rights and nothing else
  ([design-shell.md](design-shell.md#starting-programs)). A path is
  handed read-only; a path after `-w` is handed for writing too. A
  session cannot hand what it does not hold: `-w` on a path the session
  holds read-only is refused before anything starts, and is never
  handed read-only in silence. `-w` exists for the person who narrows a
  program that writes more than one stream, an unpacker or a compiler;
  without it that person runs the program with everything, and the easy
  way is the unsafe one.
* **A redirection** names one file, which the shell opens with its own
  holdings and passes as a descriptor
  ([design-shell.md](design-shell.md#starting-programs)). `within
  /data/in -- sort /data/in/a >/data/out/b` writes `b` through a
  program that holds nothing under `/data/out`.
* **`mount [-r] SOURCE DIR`** places a tree the session holds at
  another point, with the same rights or fewer
  ([design-shell.md](design-shell.md#interfaces)).

Nothing asks. No shell, service or start of a program waits on a
person's yes or no. A program that lacks a holding gets a refusal, the
person who started it gets a note that names what was missing
([Refusals](#refusals)), and the remedy is to name the thing and run
the command again.

A program's table is fixed when it starts. It is built once, in the
program's handler ([design-files.md](design-files.md#narrowing-for-a-program)),
and nothing adds to it; a `mount` or `umount` in the session changes
what later starts are given. What reaches a running program afterwards
reaches it as an open descriptor that someone holding the file passed
to it, which is again an act that names the thing.

### The desktop's panel

Giving a running app one of a person's files has no form at the shell:
an app's files are those its declaration asked for within the board's
offer. The desktop's open and save panel is where that act belongs. It
runs with the session's holdings, the file a person picks in it is the
grant, and the mechanism under it is the grant to a running domain
([design-system.md](design-system.md#granting-a-running-domain)), whose
source reads `granted` and which ends by its facet's exit. It is not
designed here.

## Seeing what is held

**`ns [-d DOMAIN] [PID]`** prints what a subject holds, one row a line.

* `ns` prints the rows of the session it runs in, or of the command
  domain it runs in when it was itself started `within` something.
* `ns PID` prints the rows of a program of the session, `PID` as `ps`
  prints it. Any other process of the session is an Erlang process,
  which holds what its domain holds, and `ns` says so and prints the
  session's rows.
* `ns -d DOMAIN` prints the rows of another domain, named as `domains`
  prints it, and `ns -d DOMAIN PID` those of one of its programs. Both
  need an `inspect` facet whose scope covers the domain.

```text
% ns
# alice_1: a session of alice
/            r-x        template  release
/home/alice  rwx        template  data_session:/
/tmp         rw-        template  tmp:/
/mnt         r--        mount     data_session:/photos
inspect      principal  template
net          -          template
% ns 4131
# 4131 fetch: a program of alice_1
# within -f net -w /tmp /home/alice/notes -- fetch
/home/alice/notes  r--  start  data_session:/notes
/tmp               rw-  start  tmp:/
/bin               r-x  rule   release:/bin
net                -    start
```

A line that starts with `#` is a comment. Every other line is `NAME
RIGHTS SOURCE [TREE]`:

* `NAME` is a path for an entry and a service's or a right's name for
  anything else; a path starts with `/` and a name never does. A
  service whose tree is placed in the namespace appears as its entries,
  and any other by its name;
* `RIGHTS` is the entry's triplet, in the letters of the long listing;
  for a service it is the grant's scope where its interface has one
  (`all` or `principal` for `inspect`) and `-` otherwise;
* `SOURCE` is one of the six sources;
* `TREE` is what stands behind an entry: `release` or `erofs` for a
  local provider; for an entry of a facet, the facet's name, which the
  session's registry holds, and the root within its tree; for a bare
  grant, its server's pid and tree. The facet's name is what lets a
  person connect a path to the service that provides it, and it is the
  same from boot to boot, which a pid is not.

Every name goes through the field escape. One function writes an
entry's tree and options for `mount` and for `ns`, so `mount` writes a
facet's entry by the facet's name too. The trees named in the example
are illustrations of the form.

**A program's second line is the command that would start it again**
with the same holdings: `within`, a `-f` for each right, a `-w` for
each entry that writes, the remaining paths, and the command's name. It
is derived from the program's table, not remembered from what was
typed, so it states what the program holds even where the typed line
named a path twice or through a link. A program started with no
`within` has the line `# no within: it holds what alice_1 holds`.

**Why a session's rows are not commands.** Plan 9's `ns` can print a
script because every part of a Plan 9 name space was made by `bind` or
`mount`. A session's `template`, `offer` and `rule` rows were made
before it ran, and no command a session runs can make one (AU6).
Printing them as lines that look runnable would promise what does not
work, so `ns` prints each row with its source, and the source names
where the row is changed: the board's manifest, the app's declaration
or the machine's settings, `umount`, or the program's own command line.

**Where the rows come from.**

| Subject | Entries | Services and rights | Read through |
| --- | --- | --- | --- |
| the caller's own session or command domain | its namespace table | its facet registry | nothing: both are the domain's own, as `mount` reads the table |
| a program of the caller's session | the table in the program's handler | the rights in its record | a message to the handler, inside the domain |
| another domain | the domain service's grant records, each with the path its tree is placed at when the domain starts | the same records | the inspector, within the caller's `inspect` scope |
| a program of another session | the program's inspection record, which the session's runtime reports | the same record | the inspector |

Two inspection paths carry the last two rows. The program's record is
[design-live.md](design-live.md#paths)'s, which holds the program's
namespace. The grant records get a path of their own, declared in
`abi/inspection.txt`:

| Path | Kind and attributes | Reporter |
| --- | --- | --- |
| `[domains, Id, grants]`, `[domains, Id, grants, Name]` | the grants the domain holds, `Name` the service's: the service, the rights and scope, the root, the path its tree is placed at (left out for a service with no tree), the source, and the state | service, from the domain service's grant records |

Its attributes are visible to the domain's own principal and to scope
`all`, as the domain's other attributes are, so `/proc/domains/ID/grants`
shows them as files to whoever may read the rest of `/proc/domains/ID`
([design-live.md](design-live.md#the-inspect-service)). The domain
service already reads these records to decide which service trees an
`inspect` facet covers
([design-service-namespace.md](design-service-namespace.md#who-reads-it));
the path shows a person what that decision reads.

For another domain `ns` prints what it was handed, which is its
authority, and not how it has since arranged its own tree with `mount`,
which adds none (F3 of [design-files.md](design-files.md)).

`mount` with no argument is what a FreeBSD user expects, the list of
mounted trees in FreeBSD's layout
([design-shell.md](design-shell.md#interfaces)), and `ls /svc` is the
list of the services with trees the session holds. `ns` is the one
place that lists everything with its source.

## Refusals

Every refusal is first one of five causes, and one table turns a cause
into an `errno`. The numbers and texts are FreeBSD's
(`abi/errno.txt`).

| Cause | Meaning | `errno` | What changes the answer |
| --- | --- | --- | --- |
| `absent` | no entry of the caller's table covers the name, or the tree has no such file | `ENOENT`, "No such file or directory" | naming something held; a starter that hands the path in |
| `holder` | the caller reaches the thing, and what it holds does not allow this: a write through an entry without `write`, a start or a code mapping through an entry without `exec`, `socket` without `net`, starting a program without the right to start any | `ENOTCAPABLE`, "Capabilities insufficient" | whoever handed the holding hands a wider one |
| `file` | the file's own mode refuses, or its server refuses for every holder | `EACCES`, "Permission denied" | `chmod` |
| `volume` | the tree cannot be written by anyone: an immutable image, a medium its server holds read-only | `EROFS`, "Read-only file system" | nothing at the shell |
| `nobody` | an operation no holder on erXos has: `chown` to another owner, `nice` | `EPERM`, "Operation not permitted" | nothing |

The checks run in a fixed order. First `absent`: a name outside the
caller's table is `absent` whatever else is true of it, so a caller
learns nothing about a tree it does not hold (AUR6). Then the caller's
own row decides, before any request leaves its domain: `volume` where
the row's provider is a local immutable image, which no holding could
write (the kinds of provider are a closed set, and the choice is a
switch over it), and otherwise `holder` where the row lacks the right.
Last the tree's server decides: `volume` for a medium it holds
read-only, then `file`. `ENOTCAPABLE` is returned only for something
the caller already reaches and may read, so it reveals nothing a
listing would not.

`ENOTCAPABLE` is FreeBSD's error for exactly this: an operation that
needs more than the capability allows
(`lib/libsys/intro.2:733-735`). It is in erXos's table, musl's and
OTP's already, so `strerror` and `file:format_error/1` print its text,
and Erlang sees the atom `enotcapable`.

The cause table is declared once, beside the numbers, and generated for
C and Erlang; the file core and the handler return a refusal's `errno`
only through it.

A service the session does not hold is `absent` in every form it has: a
path under `/svc` or `/proc` reads `ENOENT`, and an Erlang command that
needs the service says that this session does not hold it and exits
with status 1.

### The note

An error tells the kind of cause. The note tells which holding refused,
and it goes to whoever can act on that: the person who started the
program, never the program.

```text
% within /home/alice/notes -- cp /home/alice/notes/a /home/alice/notes/b
cp: /home/alice/notes/b: Capabilities insufficient
rc: cp: no write through /home/alice/notes, which it was started holding read-only
% within /home/alice/notes -- grep -r TODO /home/alice/notes /home/alice/src
grep: /home/alice/src: No such file or directory
rc: grep: /home/alice/src is outside what it was started within
% cp hello /tmp; /tmp/hello
rc: /tmp/hello: Capabilities insufficient
rc: /tmp does not allow running files, by this session's template
```

* **For a program.** The program's handler, which serves its file
  calls and holds its table, keeps the four most recent distinct
  refusals of the causes `holder` and `absent`, the last only where no
  entry of the program's table covers the name, with a count of the
  rest. The record travels with the program's end, beside its exit
  status and fault record
  ([design-programs.md](design-programs.md), "Diagnostics"). When a job
  the shell started ends in failure, the shell writes a note for each
  refusal to its own error stream, through the diagnostic funnel and
  its escape. A program that ends well gets no notes: programs probe
  for files they do not need.
* **Only what the starter holds.** The shell computes a note in its own
  namespace. A refused name that no entry of the shell's table covers
  is not named (AU3): to the starter too, it is simply absent.
* **For an Erlang command**, which runs in the session's own runtime,
  the diagnostic funnel adds the note to a diagnostic whose reason is
  `enotcapable`, from the same table lookup
  ([design-shell.md](design-shell.md#text-commands)). An Erlang command
  started `within` something runs in a command domain and is told about
  its own rows only; a name outside them is `absent` there and gets no
  note.
* **Without a terminal.** Where the starter is not a shell at a
  terminal, the starter's session writes the same note as a log record
  when the program ends in failure, through the log's escape. The
  count of refusals is in the program's inspection record
  ([design-programs.md](design-programs.md), "Diagnostics").

The note is never written into the program's own streams. `write`
delivers a program's bytes unchanged, a program's error stream may
carry a protocol, and the note names the starter's paths, which the
program was not given.

A note is a hint, not a trusted path. A program can write a line that
looks like one to the terminal, as it can on UNIX; a note grants
nothing, so a forged one only misleads its reader about why a command
failed.

## Identity

**`whoami`** prints the principal's name. **`id`** prints the
principal's number and name and the session:

```text
% id
uid=1001(alice) session=alice_1
```

`id -u` prints the number and `id -un` the name, as FreeBSD's do, and
`whoami` is `id -un`, as FreeBSD's is (`usr.bin/id/whoami.1:36-42`).
FreeBSD's default line goes on with `gid=` and `groups=`
(`usr.bin/id/id.c:305-332`); erXos has no groups, so `id` prints none.
Any other option, and an operand naming another user, is refused with a
usage line that gives the forms `id` has here. Both commands read the
session's start record, which the domain service wrote, and never the
environment.

The number is what `getuid` returns and is never 0
([design-programs.md](design-programs.md), "Users and files"). A script
that tests `id -u` against 0 concludes that it is not a superuser, and
it is right: `root` is the system principal, whose template the board
gives the machine-wide services
([design-root-session.md](design-root-session.md#what-roots-session-holds)),
and a root session is refused by an entry or a mode as any other is.

**Becoming someone else is logging in as them.** A session's principal
is fixed when the session starts, and nothing run inside it changes the
principal or widens its table (AU6). To act as another
principal a person logs in as that principal on a line or a front end
that admits it: the console's menu
([design-live.md](design-live.md#the-console)), `ssh NAME@HOST`, the
web's login. The result is a second session, with its own name in `id`
and its own rows in `ns`, beside the first.

So `su`, `sudo`, `login`, `groups` and `newgrp` are not commands, and
neither are `chown` and `chgrp`. Their names answer `not found`. The
catalog of commands is an allow-list, built from the Erlang commands'
modules and the image's program list
([design-shell.md](design-shell.md#commands)), and those of toybox's
applets that report or change UNIX's users, groups and logins are not
on the list. Which applets those are is read from toybox's source when
it enters the tree. `id` and `whoami`
are Erlang commands, so toybox's are never built, as for every name
both have.

## Remote logins

A login over the network or a radio is a login. The front end proves a
principal to the login service, which starts a session of that
principal from its template
([design-login.md](design-login.md#operations)). What a remote login
holds is therefore its principal's template, and three rules make that
the whole statement.

1. **One login, one session.** Every login starts a session of its own.
   No operation hands a front end a line of a session that another
   login started. So `id` and `ns` in a remote shell describe that
   login alone, and ending the login ends everything it held.
2. **A front end admits named principals.** A `login` row of the
   manifest carries `admits`, the principals its front end may log in
   ([design-login.md](design-login.md#who-holds-it)). The login service
   checks the name against it before it looks at a credential, and
   answers a name outside it exactly as it answers a name it does not
   know. Who can come in by a route is one line of the manifest; what
   they then hold is those principals' templates.
3. **The system principal comes in at a secure line.** The manifest
   check refuses a release manifest in which a front end admits the
   system principal. The console's lines marked `secure` are where
   `root` logs in ([design-live.md](design-live.md#the-console)). A
   development manifest may admit `root` at a front end.

The board manifests erXos ships give remote work a principal of its
own, `remote`. Its template holds a shell, its home, `/tmp`, `inspect`
of its own principal, `net`, and the services the board's author wants
reachable from afar, each a line of the template that `ns` prints. A
remote administrator's tasks are those lines. There is no step from a
remote session to the system principal's, and `ssh root@HOST` fails as
a login of an unknown name does.

The BLE console is a front end like the others. `bleuart`'s row admits
one principal and lists `open_login`, which starts a session of that
principal with no credential. Only a development manifest can grant
`open_login`: the manifest check refuses it in a release manifest. No
operation lends a front end a line of the console's own session, which
rule 1 excludes.

**Why a principal, and not a second template for `root`.** A template
chosen by route would give the name `root` two meanings, and the two
kinds of session would share root's home, which is writable and may run
files: the smaller session could leave a file for the larger one to
run. A principal has a home of its own, so its template is a real
bound, and it needs no new concept: a principal, a template and a login
are what every person already has.

## Concurrency and failure

* **A listing is a snapshot.** Between `ls -l` and a use, another
  holder may change the mode, or the session may unmount the entry. The
  use's own check decides, as on UNIX; AU1 is about the instant the
  surface reads. No lock is taken.
* **`ns` reads each table once.** The caller's table and its registry
  are read one after the other, not as one cut, so a `mount` between
  the two reads may be missing from that run. Each line printed was
  true when read.
* **`ns -d` never fabricates.** A domain outside the caller's scope and
  a domain that does not exist give the same answer, `ns: NAME: no such
  domain`, as a scope miss reads `enoent` in `/proc`. A domain that
  ends during the query, or a runtime that does not answer for its
  programs within the inspector's deadline, yields the inspector's
  status, and `ns` prints it as a comment naming the reporter, with the
  rows it has; it prints no row it did not read
  ([design-live.md](design-live.md#inspection-records)).
* **The refusal record is bounded.** Four refusals and a count, each
  path within the namespace's path bound, in the handler's memory,
  whatever the program does. A handler that crashes loses the record
  and ends the program, as [design-programs.md](design-programs.md)
  states; the person then sees the program's end without notes.
* **A background job's notes** are written when its end is reported, in
  the order of its pipeline.
* **Ending is whole.** A session's end ends every row it held at once,
  since each facet exits with it
  ([design-domains.md](design-domains.md), "Revocation"); a program's
  end ends its table with its handler. `umount` removes one entry from
  the session's table and leaves programs already started with what
  they were started holding.
* **A login that cannot start** answers as
  [design-login.md](design-login.md#operations) states, and a name the
  row does not admit costs the service one comparison and no session.

## What each operation costs

Round trips are requests that leave the caller's domain.

| Operation | Round trips | Against the least possible | Counting test |
| --- | --- | --- | --- |
| `ls -l` of a directory of N names | one listing and N `getattr`, the same as without the rights | a listing that returned attributes would need one; that is [design-file-requests.md](design-file-requests.md)'s to change, and the rights would still add none | a counting file server sees one listing and N `getattr` and no other request |
| the rights of one name | none beyond the `getattr` the caller made: one lookup in the caller's own table for each directory, and one more for a name that is a mount point | none | the same test, with a mount point among the names |
| `access`, `test -w` | one `getattr`, the walk that answers it | one | the counting server sees one |
| `ns`, `ns PID` | none | none | no request leaves the domain |
| `ns -d DOMAIN` | one inspector query | one | the inspect service sees one query |
| `id`, `whoami` | none | none | no request leaves the domain |
| a refusal by `holder` | none: it is decided from the caller's row | none | the counting server sees no request for a write through a read-only entry |
| a note | none: the record travels with the program's end, which the shell already receives | none | the shell makes no inspector query at a job's end |

Nothing is computed twice: the rights are derived when shown and kept
nowhere, and a program's `within` line is derived when printed.

## Refusals and error results

| Refusal | Result |
| --- | --- |
| a name no entry covers, a file a tree does not have, a `/svc` or `/proc` path outside the caller's holdings or scope | `ENOENT` |
| a write, creation, removal, rename, truncation or `chmod` through an entry without `write` | `ENOTCAPABLE`, and a note |
| a start, or a mapping as code, through an entry without `exec` | `ENOTCAPABLE`, and a note |
| `socket` by a program without `net`; a start by a program without the right to start any | `ENOTCAPABLE`, and a note |
| an open, a lookup or a change of names that the file's or the directory's own mode refuses; a start of a file without an `x` bit | `EACCES` |
| a write to an immutable image or to a medium its server holds read-only | `EROFS` |
| `chown` to another owner, `nice` | `EPERM` |
| `within -w PATH` where the session holds `PATH` read-only | `within: PATH: this session holds it read-only`, status 1, nothing started |
| `ns -d NAME` for a domain outside the scope, or none | `ns: NAME: no such domain`, status 1 |
| `ns PID` for a process id the session does not have | `ns: PID: no such process`, status 1 |
| `ns -d` with no `inspect` facet | `ns: this session does not hold inspect`, status 1 |
| `id` with an option other than `-u` and `-n`, or with an operand | a usage line that gives `id`, `id -u` and `id -un`, status 1 |
| `su`, `sudo`, `login`, `groups`, `newgrp`, `chown`, `chgrp` | the shell's `not found` |
| a login of a principal the front end's row does not admit | the answer for an unknown name |

## Departures from FreeBSD and POSIX

Each states what it gains, what it breaks and for whom.

| Departure | Gains | Breaks, and for whom |
| --- | --- | --- |
| `ls -l`'s first field is a type and one triplet, and the owner and group fields print `-` | the listing shows what decides, and nothing that does not | a script that cuts the mode by character position past the fourth, or reads an owner's name, gets a short field or `-`; the difference shows, and no value is wrong |
| a refusal by a holding is `ENOTCAPABLE`, where FreeBSD answers `EROFS` for a read-only mount (open(2), `open.2:653-658`) and `EACCES` for a `noexec` one (`sys/kern/kern_exec.c:1874-1877`) | the error tells a holding from a file from a volume, which have different remedies; "Read-only file system" is never said of a tree that others are writing | a ported program that falls back to reading only when it sees `EROFS` or `EACCES` fails with "Capabilities insufficient" instead; it asks `access` first or accepts the new error. musl's search of `PATH`, which goes on to the next directory only after `EACCES`, `ENOENT` or `ENOTDIR` (`musl/src/process/execvp.c:39-48`), and rc's own search treat `ENOTCAPABLE` as they treat `EACCES`. Erlang code that matches `{error, erofs}` or `{error, eacces}` sees `{error, enotcapable}` on such a path |
| the group's and the others' mode bits and the owner and group numbers are stored and decide nothing | one authority system | a person who expects `chmod go-rwx` to keep other users out: it does not, and what does is that they hold no entry |
| `chown`, `chgrp`, `su`, `sudo`, `login`, `groups` and `newgrp` do not exist as commands | no command that promises a model erXos does not have | a script that calls one stops with `not found` |
| `id` prints no group, and refuses the options that ask for one | `id` shows erXos's model | a script that reads `gid=` or `groups=` |

Against stock OTP, `#file_info.access` means what `access(2)` answers,
as on the host, and a mode refuses as the host's does. A host has no
entries, so stock OTP never answers `enotcapable`; a case of OTP's
suites that meets it on erXos is a documented difference with a test,
as any other.

## Security

* **The surfaces add no authority.** Reading one's own rows needs
  nothing one does not hold. Reading another domain's needs an
  `inspect` facet whose scope covers it, and a miss reads as absence.
* **`ENOTCAPABLE` is not an oracle.** It is returned only for a name
  the caller reaches through an entry it holds, where it may list and
  read already; a name outside its table is `ENOENT` first. A write
  through a read-only entry is refused before any request is made, so
  it does not tell whether the name exists.
* **A note stays inside its reader's holdings** (AU3), and its text,
  which holds a path a program chose, goes through the sink's one
  escape.
* **A mode is a catch, not a wall.** Nothing in the system relies on a
  mode to keep one party out of another's files; the design says so
  wherever it shows one.
* **Identity is read from the session's start record**, which the
  domain service wrote, so a program that sets `USER` or `LOGNAME`
  changes nothing `id` prints.
* **A route's reach is an allow-list.** A front end logs in only the
  principals its row names, the answer for a name outside the list is
  the answer for an unknown name, so the list is not readable from
  outside, and a release manifest that admits the system principal at a
  front end is refused by the build.
* **Residual.** A program can imitate a note or `ns`'s output on the
  terminal. Nothing here promises a mark a program cannot forge.

## Verification and testing

No new parser of untrusted input is added: `ns` renders records the
inspector has already validated, through the field escape, and the
shell's own parser reads the `within` line.

| Passing case | Seeded fault that must fail it |
| --- | --- |
| **The view agrees with the checks** (AU1): for generated entry rights, modes and types, on the `/tmp` tree and on an Erlang tree, `allows/3` says `write` exactly when an open for writing succeeds, `read` exactly when an open for reading succeeds, and `exec` exactly when a start is admitted | `allows/3` ignores the entry's `write`: a mode `0644` behind a read-only entry shows `w` |
| **A server reports the mode it enforces**: for each file of the `/proc` and `/svc` trees' fixtures, an open succeeds exactly as the reported mode says | a `status` file reported `0644` that refuses writes |
| **The long listing**: a golden listing with a file of each right, a directory, a link and a mount point, which shows its own entry's rights; the owner and group fields are `-` | the mount point's name takes its directory's entry |
| **The listing's count**: N names cost one listing and N `getattr` | an `access` request for each name |
| **The cause table** (AU2): a write through a read-only entry is `enotcapable`, through an immutable image `erofs`, to a file of mode `0444` `eacces`, to a name outside the table `enoent`, and the last whatever the other three would say | `holder` mapped to `eacces` |
| **`execvp` goes on past a directory that does not allow running**, in a test domain, with such a directory first in `PATH` | the `ENOTCAPABLE` case removed from the search |
| **A note names only what its reader holds** (AU3): a shell narrowed to two trees starts a program narrowed to one, which asks for a file of the second and a file of a third; the note names the second only | the note computed in the session's whole table |
| **The refusal record is bounded**: a program that is refused a thousand distinct paths leaves four refusals and a count | the bound removed; the test reads the record's size |
| **Sources** (AU4): a session's planned entries read `template`, an entry made by `mount` reads `mount` and is gone after `umount`, a narrowed program's entries read `start` and its export's `rule` | `bind` copying the source of the entry it narrows |
| **`ns` round trip** (AU5): for generated narrowings, the printed `within` line, run, gives a program whose `ns` prints the same rows | `-w` left out of the printed line |
| **`ns -d` and scope**: inside the scope it prints the grant records; outside, the answer is byte for byte that of a domain that does not exist | the scope check removed |
| **`ns -d` with a silent runtime**: the program rows are replaced by a comment naming the reporter and its status | an empty table printed as if complete |
| **Identity**: `id` and `whoami` print the start record's principal and session with `USER` set to another name; `id -u` in a root session is not 0; `id -g` is refused | `whoami` reading `USER` |
| **The catalog**: `id`, `whoami` and `ns` are Erlang commands, and `su`, `sudo`, `login`, `groups`, `newgrp`, `chown` and `chgrp` answer `not found` | toybox's `chown` added to the image's program list |
| **`within -w`**: a path the session holds for writing is handed for writing; one it holds read-only is refused before the start | the meet with the session's entry skipped |
| **A front end's `admits`** (AU7): a login of a principal outside the row answers as an unknown name does and starts nothing; a login of one inside it starts a session of its own, with its own name | the check made after the credential, or not made |
| **The manifest check**: two sample release manifests are refused, one whose only fault is a front end that admits the system principal and one whose only fault is a row that lists `open_login` | each sample is the seed: a check that passes it fails the test |

## Compatibility and migration

No earlier form is kept beside this one: the long listing has one
format, a refusal one error for each cause, and a login one way to a
session.

### Sections of other designs that change

Rows marked *made* are edited in the change that adds this document.
The others are edited by the step of
[plan.md](plan.md#order-of-work-authority-at-the-shell) that builds
them, and those that wait on an [open decision](#open-decisions) say
which.

| Document, section | Change | State |
| --- | --- | --- |
| [design.md](design.md), the document map and the decisions | this document's row; the decision that surfaces render the holdings table | made |
| [design-shell.md](design-shell.md#commands), the Erlang commands | `id`, `whoami` and `ns` | made |
| [design-shell.md](design-shell.md#text-commands), `ls` and `chmod` | the long listing's first field and its owner and group fields; what a mode gates is this document's | made |
| [design-files.md](design-files.md), "File information" | `access` is the entry's rights met with the file's bits | made |
| [design-programs.md](design-programs.md), "Users and files" and [toybox](design-programs.md#toybox) | `access` answers by the rights function; the applets of UNIX's users, groups and logins are not built | made |
| [design-live.md](design-live.md#paths) | the path of a domain's grants | made |
| the book, [chapter 20](book/20-shell.md) and [appendix B](book/b-design-documents.md) | the designed surfaces, and this document in the list | made |
| [design-shell.md](design-shell.md#starting-programs), [design-app-model.md](design-app-model.md#narrowing) | `within -w`; the note at a job's end | with their steps |
| [design-shell.md](design-shell.md#interfaces), `mount` | a facet's entry is written by the facet's name | with `ns`'s step |
| [design-files.md](design-files.md), the namespace's types | an entry's `source` | with its step |
| [design-programs.md](design-programs.md), "Diagnostics" | the refusal record in a program's end | with its step |
| [design-domains.md](design-domains.md), "Grant records" | a grant record's source | with its step |
| [design-app-model.md](design-app-model.md#the-execute-bit) and its decision 13 | every bit of the owner's triplet gates, each met with its entry's right | waits on open decision 1 |
| [design-files.md](design-files.md) F5 and its error tables, [design-app-model.md](design-app-model.md#refusals), [design-programs.md](design-programs.md) | a refusal by a holding answers `ENOTCAPABLE`, in place of `erofs` for a read-only grant, `EACCES` for an entry without `exec` and for `socket`, and `EPERM` for a start | waits on open decision 2 |
| [design-login.md](design-login.md#who-holds-it), [design-ssh.md](design-ssh.md#stages), [design-bluetooth.md](design-bluetooth.md#the-console), [design-root-session.md](design-root-session.md) | `admits`, `open_login` in place of `root_line`, the manifest check's rule, and the principal for remote work | waits on open decision 3 |
| the book, chapters 11, 13, 14 and 19 | each with the row above that it describes | with that row |

## Alternatives considered

| Alternative | Why not |
| --- | --- |
| FreeBSD's long listing unchanged, with the guide saying that grants decide | the listing would show three triplets and two owners that decide nothing, which is the control that promises what it does not do [1] |
| The stored mode in the first field, and a further column for the entry's rights | two answers to one question, for the reader to combine; `allows/3` combines them once |
| The caller's triplet written three times, or once with `---` for the group and the others, to keep ten characters | the first says others hold what the caller holds, the second that they hold nothing; the listing knows neither |
| Only the execute bit gates, and the read and write bits are stored and shown nowhere | `chmod a-w` would succeed and change nothing a person can see or feel; every tree would lose a check it makes, and OTP's `file_SUITE` would differ where it expects a mode `0400` to refuse a write. It is [open decision 1](#open-decisions) |
| Modes with owners and groups that tell users apart | a second authority beside grants ([design-files.md](design-files.md), "One machine-wide tree with permission bits") |
| FreeBSD's own errors for an entry's options, `EROFS` for read-only and `EACCES` for one that does not allow running, with only the note to tell the cause | it costs ported programs nothing and is what `mount -r` answers on FreeBSD. But FreeBSD's mount table is the machine's, and an entry is one holder's: "Read-only file system" would be said of a tree another holder is writing, the person's own `mount` would show it writable, and the note reaches only a person at a shell, while an `errno` reaches every program and log. It is [open decision 2](#open-decisions) |
| An `errno` of erXos's own for a missing holding | FreeBSD has one with this meaning, and erXos's numbers are FreeBSD's |
| `EACCES` or `EPERM` for a name outside the caller's table | it tells the caller that the name exists |
| The note written into the refused program's error stream | it changes a program's bytes, and tells the program the starter's paths |
| A question at the terminal when a program lacks a holding | prompts are answered unread and ask at the moment the person knows least [2][4] |
| Narrowing every command to the paths among its arguments | programs reach for files nobody named, as Capsicum's `gzip` shows [9]; a wrong guess is a failure the person did not ask for. `within` narrows when asked |
| `ns` as a script of commands for a session too, as Plan 9's is | a session's template rows have no command, by AU6; lines that look runnable and are not would mislead |
| `ns` as one text file in `/proc`, as Plan 9's `/proc/n/ns` | `/proc`'s files are the schema's attributes, and the grant records are there as such; rendering them is the command's job |
| A second template for `root`, chosen by the route of the login | one name with two meanings, and a shared home through which the smaller session reaches the larger ([Remote logins](#remote-logins)) |
| `su` or `sudo` over the login service | a session's table would grow from inside, which AU6 rules out; a second login gives the same result with nothing new |
| Taking one service from a living session | no consumer at the shell; a session's holdings stay fixed for its life, which is what lets the inspector read coverage from its records |

## Risks and decisions

### Decisions

1. **Surfaces render the holdings table.** No right, source or identity
   is stored a second time for showing.
2. **The long listing shows one triplet, the caller's, and `-` for the
   owner and the group**, in POSIX's seven fields.
3. **`chmod` keeps FreeBSD's grammar over the stored mode; `chown` and
   `chgrp` are not commands**, and the C calls keep their answers.
4. **Naming is granting, and nothing asks.** `within` gains `-w`.
5. **`ns` prints rows with their sources**, and for a program the
   `within` line that would start it again.
6. **Every row has one source from a closed set of six and ends by its
   inverse.** Nothing takes one template service from a living session.
7. **A refusal's note goes to the starter**, at a failed job's end, and
   never into the program's streams.
8. **`id` prints the principal and the session; `whoami` the
   principal.** `su`, `sudo`, `login`, `groups` and `newgrp` are not
   commands.
9. **Remote access is a login of a principal a front end's row admits,
   in a session of its own.** A narrower remote login is a narrower
   principal, never a second template of the same one.

### Open decisions

1. **Whether a file's read and write bits gate.** This document is
   written with them gating, as one triplet that every tree enforces
   for every holder. That is what [design-tmp.md](design-tmp.md)
   ("Permissions") and [design-files.md](design-files.md) ("File
   information") state, what every tree does
   (`erx_fs:open_permitted/3`), and what OTP's own suite expects
   (`otp/lib/kernel/test/file_SUITE.erl:1818-1833`, where a write to a
   file of mode `0400` must fail with `eacces`). It rewords decision 13
   of [design-app-model.md](design-app-model.md#decisions), which says
   that only the execute bit gates and allows a storage service its own
   refusal by a write bit. The other answer keeps decision 13 as
   written: the trees drop the check, OTP's case becomes a documented
   difference, and `chmod` refuses or ignores `r` and `w`.
   **Recommended:** the bits gate. The rule becomes the same for all
   three bits, the contradiction between the two designs closes with
   no code changed, and `chmod a-w` does what its name says.
2. **Whether a refusal by an entry is `ENOTCAPABLE` where FreeBSD's
   mount options of the same names answer otherwise.** This document
   is written with `ENOTCAPABLE` for every refusal by a holding, which
   changes F5's `erofs` and the `EACCES` that
   [design-app-model.md](design-app-model.md#refusals) gives an entry
   without `exec`. The other answer keeps `EROFS` and `EACCES` for
   those two and uses `ENOTCAPABLE` only for the rights beyond files;
   [Alternatives considered](#alternatives-considered) and
   [Departures](#departures-from-freebsd-and-posix) state the trade.
   **Recommended:** `ENOTCAPABLE` throughout. One error for one cause
   is what lets a person and a script tell a holding's refusal from a
   file's and from a volume's.
3. **What comes in remotely, and as whom.** The rules of
   [Remote logins](#remote-logins) need three choices: the name of the
   principal for remote work (`remote` here), the lines of its
   template in the manifests erXos ships, and whether a development
   manifest admits `root` over SSH and the BLE console. The choice
   changes what `ssh root@HOST` and a phone at the BLE console get,
   which the designs of both give as root's shell. **Recommended:**
   `remote` holds a shell, its home, `/tmp`, `inspect` of its own
   principal, `net`, and `start`, with which it installs and runs apps
   ([design-app-model.md](design-app-model.md#who-may-install)); it
   does not hold `machine`, which reboots and halts, `install` and
   `code`, which load code into domains, the clock, root's login keys,
   the raw drives, or the display's, Bluetooth's and WiFi's root
   services
   ([design-root-session.md](design-root-session.md#what-roots-session-holds)).
   The shipped manifests admit `remote` alone at both front ends, so
   that `ssh root@HOST` fails on every image erXos publishes; a board's
   own development manifest may admit `root`.
4. **Which steps release 0.2 takes.** The steps that change only
   commands of the shell are small.
   **Recommended:** steps 2 to 4 of the
   [order of work](plan.md#order-of-work-authority-at-the-shell), the
   identity commands, the long listing and `ns` of the caller's own
   session, and the rest after 0.2.

## References

The survey that sections [What other systems
show](#what-other-systems-show) and [Alternatives
considered](#alternatives-considered) rest on was made on 2026-12-07 by
reading papers, official documentation and articles, and no source
code. Each entry says how far its source was read. The FreeBSD and
Plan 9 texts are pinned copies under `~/erxos-ref/`, outside the tree,
fetched over HTTPS from the projects' own sites and read as data; each
is given with its SHA-256.

1. K.-P. Yee, "User Interaction Design for Secure Systems", UC Berkeley
   report UCB/CSD-02-1184, 2002.
   <https://www2.eecs.berkeley.edu/Pubs/TechRpts/2002/CSD-02-1184.pdf>
   (read).
2. K.-P. Yee, "Aligning Security and Usability", IEEE Security &
   Privacy 2(5), 2004.
   <https://people.cs.vt.edu/~kafura/cs6204/Readings/Usability/AliigningSecurityUsability.pdf>
   (read).
3. K.-P. Yee and others, "Polaris: Usable Virus Protection for
   Windows", SOUPS 2005 poster.
   <https://cups.cs.cmu.edu/soups/2005/2005posters/9-yee.pdf> (read).
4. A. Felt and others, "Android Permissions: User Attention,
   Comprehension, and Behavior", SOUPS 2012.
   <https://www2.eecs.berkeley.edu/Pubs/TechRpts/2012/EECS-2012-26.html>
   (abstract only).
5. R. Pike and others, "The Use of Name Spaces in Plan 9".
   <https://9p.io/sys/doc/names.html> (read).
6. Plan 9 manual, ns(1). <https://9p.io/magic/man2html/1/ns>, SHA-256
   `2bdc36c86ddc306b3481630923af105f780df54531b2ed49711232969802aeca`.
7. R. Cox and others, "Security in Plan 9".
   <https://9p.io/sys/doc/auth.html> (read).
8. FreeBSD 15.1.0, intro(2), `lib/libsys/intro.2:733-737`, SHA-256
   `23d7c9b627df7cbdd06933e2432390cfb1d846aedeae22c436c906c8ed21ef15`;
   capsicum(4), `share/man/man4/capsicum.4`, SHA-256
   `fd854599a5436fe519ef37647627583d18d1bc8f45586b60627667c84d2b8575`.
9. R. Watson and others, "Capsicum: practical capabilities for UNIX",
   USENIX Security 2010.
   <https://www.cl.cam.ac.uk/research/security/capsicum/papers/2010usenix-security-capsicum-website.pdf>
   (read).
10. FreeBSD 15.1.0, procstat(1), `usr.bin/procstat/procstat.1:184-189`,
    SHA-256
    `b9dea134ecda1e29014b2cc765ca0f24370933f3bd989166ce17a4fedeefba5f`.
11. Fuchsia documentation, capabilities and connecting components.
    <https://fuchsia.dev/fuchsia-src/concepts/components/v2/capabilities>,
    <https://fuchsia.dev/fuchsia-src/development/components/connect>
    (documentation only; read).
12. Sandstorm documentation, powerbox,
    <https://docs.sandstorm.io/en/latest/developing/powerbox/>; D.
    Renshaw and K. Varda, "Delegation is the Cornerstone of
    Civilization", 2015,
    <https://sandstorm.io/news/2015-05-05-delegation-is-the-cornerstone-of-civilization>
    (both read).
13. Apple forum threads on "Operation not permitted".
    <https://discussions.apple.com/thread/251027260>,
    <https://discussions.apple.com/thread/253640364> (search excerpts
    only; user reports).
14. Flatseal issue 196. <https://github.com/tchx84/Flatseal/issues/196>
    (search excerpt only).
15. FreeBSD 15.1.0 sources and manuals cited by path in the text, from
    <https://raw.githubusercontent.com/freebsd/freebsd-src/release/15.1.0/>:
    `bin/ls/print.c`, SHA-256
    `3dc10cfc4f427275bad0766c0ec3d5ad9c95a366e940f92a5946964199b3612c`;
    `usr.bin/id/id.c`,
    `4080fa450ed1d1671553daac635a469a7c7d5cd745a62dd359738b526a0d1a01`;
    `usr.bin/id/whoami.1`,
    `e1726750c90e69ee9b6c30b0f076c829104be4c56f49257c540937daceb84878`;
    open(2), `open.2`,
    `765da71f81879a7ddc1d74078aedf7ac43c4aee43d108f2ce6f565572a70e8c2`;
    `sys/kern/kern_exec.c`,
    `ef3a72ae76a0872127f54645d5678f6ef3666f3825fc8dfa6d2b1c69dd326832`.
