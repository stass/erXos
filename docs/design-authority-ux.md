# Authority at the shell: what a person sees of grants

This document owns how erXos's authority appears to a person at a
shell: what the long listing shows, what `chmod` changes, how a program
is handed access, how to see what a session or a program holds, what a
refusal says, and who `id` says you are. It adds no rule that admits or
refuses anything. Those stay where they are enforced:
[design-files.md](design-files.md) for namespaces and grants over
files, [design-app-model.md](design-app-model.md) for the chain from
the board to a program, [design-domains.md](design-domains.md#facets)
for facets and grant records, [design-programs.md](design-programs.md)
for a program's handler and [design-login.md](design-login.md) for
logins.

The design is one construction. What a session holds is one table, the
checks read it, and every surface a person meets is a rendering of the
same rows the checks read, through the same functions. A surface
therefore cannot disagree with what is enforced, and a UNIX surface
with no row behind it (a file's owner and group, a superuser, a
question that asks for permission) is absent.

It covers the shell, files, programs, `/proc`, `/svc`, errors and the
identity commands. The desktop is outside it but for
[one paragraph](#the-desktops-panel), and who may log in by which route
is [design-login.md](design-login.md#who-comes-in-remotely)'s.

## Context

### The problem

erXos has one authority system. A domain reaches a file only through an
entry of its private namespace, so that holding a path is holding a
grant ([design-files.md](design-files.md#resolving-a-path)). It reaches
a service only through a facet it holds
([design-domains.md](design-domains.md#facets)). A program holds the
part of its session's table that its start names
([design-files.md](design-files.md#narrowing-for-a-program)), and the
files someone passed it open. No owner, group or superuser takes part in
any of these decisions.

UNIX's surfaces describe another model: three classes of user for each
file, a superuser, and one mount table for the whole machine. Carried
over unchanged they fail a person in the places this table lists.

| Where authority meets a person | What UNIX's surface says | What decides on erXos |
| --- | --- | --- |
| the long listing | three triplets, an owner and a group | the caller's entry and the file's one enforced triplet |
| `chmod`, `chown` | who may do what to the file | a mode cannot tell one holder from another, and no file has an owner |
| a refused write or start | "Read-only file system" or "Permission denied" | whether the name, the caller's holding, the file or the volume refused, each with a different remedy |
| "what can this program reach?" | nothing; on UNIX it is whatever its user can | the program's table, fixed at its start, and the files it was passed |
| `id`, `su` | a user, its groups, and a way to become root | a principal and a session; a session never gains |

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
* **FreeBSD's read-only layers.** A `nullfs` layer mounted read-only
  answers `EROFS` to a write, a create, a removal or a rename through
  it, whatever the file system beneath it allows, so "Read-only file
  system" is already said there of a tree that another path writes
  (`sys/fs/nullfs/null_vnops.c:421-423`, `541-542`, `606-616`) [16].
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
is held; a refusal that a mount option explains keeps FreeBSD's error
for that option, and a refusal by a right no mount option names has
Capsicum's. Not taken:
prompts of any kind, a second authority system beside the first, and a
label on every holding: a person acts on one distinction only, whether
they made the holding with `mount` or it came with the session or the
command line.

### Requirements

Each names who needs it.

* **AUR1.** A surface that shows a right shows the caller's own, and
  shows it exactly when the permission checks of the use it predicts
  pass. For a person deciding what to try, and for a script's
  `test -w`.
* **AUR2.** A UNIX surface with nothing true to show is absent, or
  prints `-` in a column that stays for the scripts that count columns.
  For a UNIX user, who otherwise acts on a fact that decides nothing.
* **AUR3.** Handing a program access is naming it on the command line,
  and nothing asks a question. For a person who runs a program with
  less than they hold.
* **AUR4.** One command prints what the session it runs in, or a
  program of that session, holds, as the checks read it: the namespace
  as a resolution walks it, the services and rights, and a program's
  open files; an entry a person made with `mount` is marked so. For a
  person asking why something is or is not reachable.
* **AUR5.** A refusal's error is the one FreeBSD gives for the same
  cause, and a person whose narrowed command was refused for want of a
  holding is pointed to the command that lists holdings. For a person
  who needs the next step, and for a ported program or script that
  reacts to the error as it does on FreeBSD.
* **AUR6.** A refusal tells its reader nothing that reader does not
  hold. For every other domain.
* **AUR7.** A holding a person made at the shell ends by the inverse
  command, and every other ends with its holder. For a person taking
  access away.
* **AUR8.** `id` and `whoami` answer with the principal and the
  session the shell runs in, whatever line reached it, and nothing run
  in a session changes either. For a person, and for a script's
  `id -u`.
* **AUR9.** No surface adds a round trip to the operation it
  describes. For `ls -l` of a large directory.

Not required, each with what stands in its place:

* a question that asks a person to approve a grant; a refusal and `ns`
  stand in its place ([design-app-model.md](design-app-model.md)
  leaves prompts out of scope);
* modes that tell users apart; grants do that;
* a record of which holding refused; the error names the path and its
  kind of cause, and `ns` lists what was held;
* listing another domain's holdings from the shell; its grant records
  are at `/proc/domains/ID/grants` for whoever may inspect it
  ([Another domain's grants](#another-domains-grants));
* taking one service from a living session; the session's end takes all
  of them ([design-service-namespace.md](design-service-namespace.md#who-reads-it));
* taking away an open file; a file already open stays open, as on UNIX;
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
| an **entry** | a path of the session's namespace and the tree behind it | the domain's namespace table ([design-files.md](design-files.md#building-binding-and-mounting)) | the mount point, the provider and its root, two rights (`write` and `exec`; every entry reads), and whether `mount` made it |
| a **service** | a facet the session holds | the session's facet registry, and the domain service's grant record ([design-domains.md](design-domains.md), "Grant records") | the service's name, and the scope or operations the grant allows |

The table a check reads is not the stored one but its **resolved**
form, which every path operation computes as it starts: each entry on a
facet placed on the grant the registry holds for that facet now, with
the lesser of the rights its mount asked and the facet's, or `ended`
when the registry holds none; the `/svc` entry expanded into one entry
for each `svc` facet; and every entry on a facet whose interface follows
no links marked so (`erx_facets:table/1`,
`otp/erts/preloaded/src/erx_facets.erl:259-307`). A session's resolved
table is `prim_file:erx_table/0`'s, which `mount` already prints
([design-files.md](design-files.md#building-binding-and-mounting),
"Showing the table").

A program's holdings are three. Its table is a value its handler
narrows from its starter's when it starts and joins once with the
session's names into the program's whole table, which the session's
file core holds and resolves every path of the program by
([design-file-requests.md](design-file-requests.md#the-handlers-places)):
the session's commands at `/bin`, the export's `/dev` and `/etc` names
([design-files.md](design-files.md#narrowing-for-a-program), "Where the
export and a grant meet") and the handler's own `/dev/tty` and
`/dev/draw`. The core resolves it by the rules of
`erx_facets:program_table/1`, which also leave out every facet of the
`windows` interface. Its rights beyond files, `inspect`, `signal`,
`net` and the right to start commands, are in its record
([design-programs.md](design-programs.md#facets),
[design-app-model.md](design-app-model.md#narrowing)). Its **opens**
are the rows of its handler's open table, each naming an open-file
description in the session's file core, with the access mode and the
authority fixed when it was opened
([design-file-requests.md](design-file-requests.md#descriptions)). A
file passed to a program reaches it through an open, whatever its table
holds ([design-files.md](design-files.md#narrowing-for-a-program)), so
the opens are part of what it holds.

**How a row came to be.** A session's rows were made before it ran, by
its principal's template in the board's manifest or, for an app, by its
declaration within the board's offer and the machine's settings
([design-app-model.md](design-app-model.md#what-an-app-holds)), except
the entries `mount` made in it since. Those carry one mark, which the
shell's `mount` command (`erx_cmd_mount`) sets through the option list
of `erx_ns:mount/3` and `erx_ns:bind/3`; a session's start, an app's
and a service's own mounts, and a program's narrowing leave it unset. A
program's rows were all made by its start: what follows `within` on its
command line, or with no `within` its starter's whole table, which is
the session's or, under a narrowed starter, that starter's narrowed
one. The mark decides nothing: no check reads it, and nothing selects
or revokes by it, so a wrong mark changes one word of `ns`'s output and
nothing held.

**How a row ends.** An entry `mount` made ends by `umount`; every other
row ends with its holder, a session's at the session's end, when each
facet exits with it ([design-domains.md](design-domains.md),
"Revocation"), and a program's at the program's end, with its handler.
Neither reaches an open already made: a file opened before an `umount`
or before its mode changed stays open with the access it was opened
with, as on UNIX ([design-tmp.md](design-tmp.md), "Permissions").

No row is made by answering a question, and nothing a holder does while
it runs gives it a row it could not already reach: `mount` only
rearranges what the session holds (F3 of
[design-files.md](design-files.md)).

### One function for each surface

| Surface | What it renders | Read from |
| --- | --- | --- |
| `ls -l`, `access`, `test -r`, `-w` and `-x`, `#file_info.access` | one entry's rights met with one file's mode | [the rights function](#the-rights-function) |
| `mount` with no argument | the caller's resolved entries | `prim_file:erx_table/0` |
| `ns` | every row, an entry made by `mount` marked | `prim_file:erx_table/0` and the registry; for a program, its whole table as the session's file core resolves it, read with the image's control `table`, its record and its open table |
| a refusal's error | the error of its cause | the check that refused |
| the shell's hint | that a narrowed command was refused for want of a holding | the program's refusal count, with its end |
| `id`, `whoami` | whose table it is | the session's start record |

Nothing in the right-hand column is a copy kept for showing. That is
the whole argument that a surface tells the truth: it has nothing else
to read.

### The rights function

```erlang
-type allowed() :: #{read := boolean(), write := boolean(), exec := boolean()}.

-spec erx_file_remote:allows(Entry :: rights(), Mode :: non_neg_integer() | undefined,
                             Type :: regular | directory | device | other) -> allowed().
```

`rights()` is an entry's rights, `#{write := boolean(), exec :=
boolean()}` ([design-app-model.md](design-app-model.md#where-execution-is-allowed)).
`Mode` is the mode the file's server reports, and `undefined` when it
reports none. `Type` is the `type` of the attributes of the file the
path finally reaches ([design-files.md](design-files.md), "File
information"), so a link arrives as its target's type and `symlink`
never reaches the function. A device, a FIFO or any other file that is
neither regular nor a directory is `device` or `other`: it has the
`read` and `write` of a file and no `exec`. The function's Erlang interface is in `erx_file_remote`, beside
`executable/1`, the mode's half of `exec`, which is whether the owner's
`x` bit, `8#100`, is set, and it is one C17 function of the file core
called through `prim_file`'s NIF: the core's step answers a program's
`access` and makes the image check with the same function
([design-file-requests.md](design-file-requests.md#one-resolver)), so
every caller, the session's Erlang and every program, reads one
implementation.

| Right | For a file | For a directory |
| --- | --- | --- |
| `read` | the owner's `r` bit, for a device or other file too | the owner's `r` bit: listing it |
| `write` | the entry's `write` and the owner's `w` bit | the entry's `write` and the owner's `w` bit: adding and removing names, which also needs `exec` |
| `exec` | for a regular file, the entry's `exec`, the owner's `x` bit and the owner's `r` bit: starting it or mapping it as code; false for a device or other file, whatever its mode | the owner's `x` bit: looking a name up in it |

Each right has the same shape: what the holder's entry allows, met with
what the file allows. Read is the right every entry carries, so only
the file's bit remains; searching a directory needs no right of the
entry, so again only the bit remains. A tree whose server reports no
mode has no bits to check: through it `read` and a directory's `exec`
hold, `write` is the entry's, and a regular file's `exec` is false, since
a start needs an execute bit the server never gave.

The function has no rule of its own. It is composed of the checks' own
predicates, not written beside them: the entry's two bits are the path
resolver's, by which it refuses, and the mode's are the one permission
rule every tree shares (`erx_fs:open_permitted/3` and
`erx_fs:search_permitted/1`; [design-tmp.md](design-tmp.md),
"Permissions"). Where a predicate has an implementation in each
language, as the trees' rule has for a tree served by the C file core
and one served in Erlang
([design-file-requests.md](design-file-requests.md)), AU1's property
test runs against each kind of tree, and that test is what holds the
view to the checks.

**A file's `exec` is the image check.** A start or a code mapping
passes the image check that the session's file core makes in the
image's `open` control, on the file that control then opens for
reading, on every request
([design-file-requests.md](design-file-requests.md#the-handlers-places);
[design-programs.md](design-programs.md#file-objects), the filler's
step 1), and the tree refuses that read without the `r` bit. So
`exec` needs the entry's `exec`, the owner's `x` and the owner's `r`,
and the image check asks `allows/3`'s `exec` of the file the path
finally reaches and nothing else: the resolve follows a link, as
FreeBSD's does ([design-programs.md](design-programs.md#what-a-program-can-start)),
so a link to a regular file starts as that file does, through the entry
the target lies on. A directory, a device or any other file that is
not regular has no `exec`, so its start is `EACCES`, as FreeBSD answers
a start of a directory. A file of mode `0100` is then
refused by the image check rather than by the tree at the read, with the
same `EACCES`, and the listing's `x` and a start's check are one
predicate, not two that a test must keep together. The bit that
counts is the owner's ([design-app-model.md](design-app-model.md#the-execute-bit)),
because the listing shows the owner's triplet and a file of mode
`0011` would otherwise start while its listing shows no `x`. `exec`
says that the permission checks pass, not that the file loads: a file
that is neither an executable nor a script is still refused with
`ENOEXEC` ([design-app-model.md](design-app-model.md#refusals)).

### Where the rights are met

**A path's rights are met where its resolution ends.** The resolver
hands back, with every target, the entry the path finally lay on
([design-files.md](design-files.md#resolving-a-path)), and the call
that asked for the target's attributes holds the mode the target's
server returned. `prim_file` meets the two through `allows/3` at that
point, in each of its calls that reads a path's attributes
(`read_file_info`, `read_link_info`, `access`, and a program's `stat`
and `access` through `erx_call_at/3`), and nowhere else; each surface
takes its part of that one value:

| Surface | What it takes of `allows/3`'s value |
| --- | --- |
| `#file_info.access` of a path | `read` and `write`, written as OTP's `read_write`, `read`, `write` or `none` |
| `access`, `faccessat`, `test -r`, `-w` and `-x` | each right `Amode` asks; a `write` the entry lacks is `EROFS` before anything else is read, and any other missing right `EACCES` ([Refusals](#refusals)) |
| `ls -l` | all three, from `prim_file:erx_link_info/1` |
| the image check, in the session's file core's `open` control | `exec`, of a regular file |

A file's provider (the release, an EROFS image or a server's grant)
reports the mode and decides no right: for a path, `prim_file`
replaces whatever `access` the provider's record carries. So no surface
works out which entry a name lies on. A name that is a mount point lies
on its own entry, a link reports the rights of the file it leads to
through the entry that file lies on, which the second resolution
`read_link_info` already makes for a link's `access`
([design-files.md](design-files.md), "File information"), and any other
name lies on its directory's entry, each because its own resolution
says so. Rights taken once for a whole directory would need a rule for
each of those three kinds of name, and would save nothing: the lookup
in the caller's table is a step every resolution makes anyway, inside
the caller's domain, and no request leaves it
([What each operation costs](#what-each-operation-costs)).

**`erx_link_info/1`.** `#file_info{}` is OTP's record, and its `access`
holds read and write only. A field for `exec` would change the record
under every application compiled against stock's `file.hrl`, and an
`access` with `X_OK` for each name is a second resolution for each
name, the round trips AUR9 forbids. So `prim_file` exports one function
more, beside `erx_table/0`:

```erlang
-spec prim_file:erx_link_info(file:name_all()) ->
          {ok, #file_info{}, allowed()} | {error, file:posix() | badarg}.
```

It answers `read_link_info`'s record, with POSIX times, and the whole
value whose `read` and `write` that record's `access` already carries.
`read_link_info/1,2` is this function less the map, keeping its time
conversion and its `time` option as OTP has them (`local` datetimes
unless the option says `universal` or `posix`), so a nonlink's result
still equals `read_file_info`'s and the two cannot disagree. `ls -l` calls it for each name in place of
`file:read_link_info/2`.

**An open file** has no path and so no entry. `file:read_file_info/2`
of one fills `access` from the owner's `r` and `w` bits alone, as
stock's `check_access` does for a descriptor
(`otp/erts/emulator/nifs/unix/unix_prim_file.c:772-818`), which is
`allows/3` through an entry that writes; what the open may do is its
own access mode, fixed when it was opened.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
| --- | --- | --- | --- |
| **AU1.** A surface shows a right exactly when the permission checks of the use it predicts pass, at the instant it reads | every such surface takes its part of the one value `prim_file` computes with `allows/3` where the path's resolution ends, the image check takes `allows/3`'s `exec`, and `allows/3` is the checks' own predicates; a tree's server reports the mode it enforces | a surface that reads the mode or the entry by itself; a provider's `access` passed through for a path; a server that refuses what its reported mode allows; an image check that reads another bit than `allows/3` does | a property test of `allows/3` against the operations, over generated rights, modes and types, on each kind of tree; the seeded faults of [Verification and testing](#verification-and-testing) |
| **AU2.** A refusal answers the `errno` of the check that refused it: `EROFS` and `EACCES` for an entry's `write` and `exec`, as FreeBSD's `ro` and `noexec` answer; `EACCES` for a mode; `ENOENT` for a name outside the table; `ENOTCAPABLE` for `net` and the right to start | each check is made in one place, the entry's by the resolver, the mode's by the tree's server, `net` and the right to start by the handler, and each answers its own `errno` ([Refusals](#refusals)) | a check that answers another check's `errno` | a test of each row of [Refusals and error results](#refusals-and-error-results) |
| **AU3.** `ns` shows what a resolution walks | it renders the resolved table through the functions path operations call, `prim_file:erx_table/0` and, for a program, the core's `table` control, which answers the table the step resolves by, and the program's open table | rendering the stored table, in which an entry on a lost facet looks reachable and a facet's entry shows the rights its mount asked | a test with a facet granted read-only under an entry that asked `rw`, a facet the registry lost, and a program's `/dev` |
| **AU4.** Nothing a session runs changes its principal or widens its own table | a session's principal is set when the domain service starts it, and no call changes it ([design-domains.md](design-domains.md#principals-sessions-and-quotas)); rearranging and narrowing never add authority (F3 of [design-files.md](design-files.md)); configuration only narrows (AM1 of [design-app-model.md](design-app-model.md)) | a command that starts a session of another principal from inside one and hands its lines to the caller | the catalog test: no command of UNIX's user switching exists |

## A file's mode

A file's mode says what the file allows whoever reaches it. It does not
say who. The server of the file's tree enforces the owner's triplet for
every holder alike, by the one rule every tree shares: `r` to open a
file for reading or to list a directory, `w` to open for writing or to
truncate by path, `w` and `x` on a directory to add or remove a name in
it, `x` to look a name up in a directory; a refused check is `EACCES`
([design-tmp.md](design-tmp.md), "Permissions"). The owner's `x` bit
of a file is met with the entry's `exec` when the file is started or
mapped as code (AM2 of [design-app-model.md](design-app-model.md)),
and the start then opens it for reading
([The rights function](#the-rights-function)).

A mode is not an authority. It cannot tell one holder from another, and
whoever holds a writable entry over the file may change it, since
changing a mode needs the entry's `write` and nothing of the mode. It
is a catch, like the write-protect tab of a card: after
`chmod a-w notes.txt` no holder opens the file for writing or truncates
it by path, the writer's own shell included, until someone who may
write the tree sets the bit again. An open made for writing before the
change keeps writing, as on UNIX: the tree checks the mode at the open
and not at each write ([design-tmp.md](design-tmp.md), "Permissions").
What keeps one party out of another's files is that it holds no entry
over them.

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
  what it reaches, which `read_link_info` already reports
  ([design-files.md](design-files.md), "File information").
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

`hello` keeps its `x`, because an entry `within` makes keeps the
execute fact of the entry it narrows
([design-app-model.md](design-app-model.md#narrowing)).

A name that is itself a mount point takes the rights of its own entry,
not of the entry its directory resolves through
([design-files.md](design-files.md), "Listings across mounts").

`access`, `faccessat`, `test` and `#file_info.access` answer by the
same function, so `test -w FILE` and the `w` of the listing agree, and
both predict `open`. Stock OTP fills `#file_info.access` by calling
`access(2)` (`otp/erts/emulator/nifs/unix/unix_prim_file.c:755-763`),
so the field means on erXos what it means on the host.

The listing costs what it cost without the rights
([What each operation costs](#what-each-operation-costs)): each name's
rights come from the resolution and `getattr` its attributes take
anyway, through `prim_file:erx_link_info/1`
([Where the rights are met](#where-the-rights-are-met)).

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
  program that holds nothing under `/data/out` but that one open.
* **`mount [-r] SOURCE DIR`** places a tree the session holds at
  another point, with the same rights or fewer
  ([design-shell.md](design-shell.md#interfaces)).

Nothing asks. No shell, service or start of a program waits on a
person's yes or no. A program that lacks a holding gets a refusal, the
shell points the person who narrowed it to `ns`
([Refusals](#refusals)), and the remedy is to name the thing and run
the command again.

A program's table is fixed when it starts. It is built once, in the
program's handler ([design-files.md](design-files.md#narrowing-for-a-program)),
and nothing adds to it; a `mount` or `umount` in the session changes
what later starts are given, and takes nothing from programs already
running. What reaches a running program afterwards reaches it as an
open descriptor that someone holding the file passed to it, which is
again an act that names the thing.

### The desktop's panel

Giving a running app one of a person's files has no form at the shell:
an app's files are those its declaration asked for within the board's
offer. The desktop's open and save panel is where that act belongs. It
runs with the session's holdings, the file a person picks in it is the
grant, and the mechanism under it is the grant to a running domain
([design-system.md](design-system.md#granting-a-running-domain)). It is
not designed here.

## Seeing what is held

**`ns [PID]`** prints what a subject holds, one row a line.

* `ns` prints the rows of the session it runs in, or of the command
  domain it runs in when it was itself started `within` something.
* `ns PID` prints the rows of a program of the session, `PID` as `ps`
  prints it. Any other process of the session is an Erlang process,
  which holds what its domain holds, and `ns` says so and prints the
  session's rows.

```text
% ns
# alice_1: a session of alice
/            r-x        release
/data        ---        ended:data
/home/alice  rwx        home:/
/mnt         r--        home:/photos  mount
/svc/clock   r--        clock:/
/tmp         rw-        tmp:/
inspect      principal  -
net          -          -
% within -f net /bin /home/alice/notes -- fetch https://example.org/ >/tmp/page &
% ns 4131
# 4131 fetch: a program of alice_1
/bin               r-x  export:bin
/dev               rw-  export:dev
/etc               r--  export:etc
/home/alice/notes  r-x  home:/notes
net                -    -
file:1             -w-  tmp:/
```

A line that starts with `#` is a comment. Every other line is `NAME
RIGHTS TREE [mount]`:

* `NAME` is a path for an entry, a service's or a right's name for a
  service or a right, and for an open its kind and its number in the
  handler's open table (`file:1`), which is the open's and not the
  descriptor's: the descriptor numbers are the program's own, in its
  `liberx` ([design-programs.md](design-programs.md#descriptors-and-files)).
  A path starts with `/`, a service's name never does, and an open's
  name holds a `:`, which no service's does;
* `RIGHTS` is the entry's triplet, in the letters of the long listing,
  as the resolution computed it, so an entry whose mount asked `rw` on
  a facet granted read-only reads `r--`, and an `ended` one `---`; for
  a service it is the grant's scope where its interface has one (`all`
  or `principal` for `inspect`) and `-` otherwise; for an open, a
  file's access mode, or for a directory the authority an `openat`
  from it walks with;
* `TREE` is what `mount` writes as the entry's source, by the one
  function both use, except that an entry on a facet's grant is written
  by the facet's name and its root, which the resolution keeps on the
  entry it places, and an entry on a lost facet as `ended:` and the
  facet's name. The facet's name is what lets a person connect a path
  to the service that provides it, and it is the same from boot to
  boot, which a pid is not. A program's entries on the session's export
  read `export:` and the export's tree. An open's tree is the one its
  description is on; a description keeps no path, so an open names no
  file. A service has none and prints `-`;
* `mount` closes the line of an entry `mount` made.

Every name goes through the field escape. The trees named in the
example are illustrations of the form; they show a program started with
no `/tmp` that writes `/tmp/page` through the open its redirection
passed it, and `/data`, whose facet the session no longer holds.

What `ns` does not list: the session's own Erlang processes' open
files, which are the session's processes' and were opened through the
table `ns` prints; a program's pipe ends, which reach nothing but their
pipe and which `/proc/domains/ID/pipes` lists
([design-pipes.md](design-pipes.md#failure-handling-diagnostics-and-debuggability)).

**What differs from Plan 9's `ns`.** erXos keeps the name, because the
question is Plan 9's: what is this process's world? Plan 9's prints an
rc script that could recreate the name space, because every part of a
Plan 9 name space was made by `bind` or `mount` [6]. erXos's prints
rows that do not run. A session's rows other than those `mount` made
were made before it ran, and no command a session runs can make one
(AU4); a program's were made by its start. It also prints what Plan 9's
has no place for: each entry's rights, the services and rights beyond
files, and a program's opens. Printing these as lines that look
runnable would promise what does not work.

**Where the rows come from.**

| Subject | Entries | Services and rights | Opens | Read through |
| --- | --- | --- | --- | --- |
| the caller's own session or command domain | `prim_file:erx_table/0` | its facet registry | none listed | nothing: both are the domain's own, as `mount` reads the table |
| a program of the caller's session | its whole table, read from the session's file core with the image's control `table` | the rights in its record | its handler's open table, each description read in the session's file core | a message to the handler, inside the domain |

### Another domain's grants

What another domain was handed is its grant records, which the domain
service keeps and already reads to decide which service trees an
`inspect` facet covers
([design-service-namespace.md](design-service-namespace.md#who-reads-it)).
They get an inspection path of their own, declared in
`abi/inspection.txt`, so the inspector and `/proc` show a person what
that decision reads:

| Path | Kind and attributes | Reporter |
| --- | --- | --- |
| `[domains, Id, grants]`, `[domains, Id, grants, Name]` | the grants the domain holds, `Name` the service's: the service, the rights and scope, the root, the path its tree is placed at (left out for a service with no tree), and the state | service, from the domain service's grant records |

Its attributes are visible to the domain's own principal and to scope
`all`, as the domain's other attributes are, so `/proc/domains/ID/grants`
shows them as files to whoever may read the rest of `/proc/domains/ID`
([design-live.md](design-live.md#the-inspect-service)), and a miss
reads `enoent` there. They are the grants and not the domain's whole
namespace: the entries on providers its own runtime holds (the release,
an EROFS image, `/tmp`) and what it has since arranged with `mount`,
which adds no authority (F3 of [design-files.md](design-files.md)), are
not grants and are not listed. A program of another session is in that
session's program record ([design-live.md](design-live.md#paths)),
which holds the program's namespace and the fids its handler holds.

`mount` with no argument is what a FreeBSD user expects, the list of
mounted trees in FreeBSD's layout
([design-shell.md](design-shell.md#interfaces)), and `ls /svc` is the
list of the services with trees the session holds. `ns` is the one
place that lists everything a session or its program holds.

## Refusals

A refusal answers the error of the check that made it, and each check
answers what FreeBSD answers for the same cause. The numbers and texts
are FreeBSD's (`abi/errno.txt`).

| Check | What it refuses | `errno` | What changes the answer |
| --- | --- | --- | --- |
| the resolver, for a name | no entry of the caller's table covers the name, or the tree has no such file | `ENOENT`, "No such file or directory" | naming something held; a starter that hands the path in |
| the entry's `write` | a write, creation, removal, rename, truncation or `chmod` through an entry without `write` | `EROFS`, "Read-only file system" | whoever handed the entry hands a writable one; for an entry the person's own `mount -r` made, mounting it again without `-r` |
| the entry's `exec` | a start, or a mapping as code, through an entry without `exec` | `EACCES`, "Permission denied" | whoever handed the entry hands one with `exec` |
| the file's mode | an open, a lookup or a change of names that the file's or the directory's mode refuses; a start of a file without the owner's `x` or `r` bit | `EACCES` | `chmod` |
| the tree's server | a write to a medium its server holds read-only | `EROFS` | nothing at the shell |
| the handler, for a right beyond files | `socket` by a program without `net`; a start by a program without the right to start commands | `ENOTCAPABLE`, "Capabilities insufficient" | whoever started the program names the right: `-f net`, or `/bin` among `within`'s paths |
| none: no holder has it | `chown` to another owner, `nice` | `EPERM`, "Operation not permitted" | nothing |

**An entry's rights answer as FreeBSD's mount options do.** An entry
without `write` is what `mount -r` makes and `mount` lists as
`read-only`, and an entry without `exec` what `mount -o noexec` makes
and lists as `noexec`
([design-app-model.md](design-app-model.md#where-execution-is-allowed)).
FreeBSD answers a write through a read-only mount with `EROFS`
(`open.2:653-658`) and a start through a `noexec` one with `EACCES`
(`sys/kern/kern_exec.c:1874-1877`). It says "Read-only file system" of
a read-only `nullfs` layer too, whatever the tree beneath allows
through another path (`sys/fs/nullfs/null_vnops.c:421-423`,
`606-616`) [16], which is what an entry is: a view of a tree that
another holder may write. So a ported program, musl's and rc's searches
of `PATH`, which go on past `EACCES`
(`musl/src/process/erxos/posix_spawnp.c:53-58`), and OTP's own suites meet the
errors they meet on FreeBSD. The cost: the error does not tell an
entry's `-r` from a read-only medium, or an entry's missing `exec` from
a mode's missing `x`. `mount` shows the entry's options, `ls -l` shows
the caller's rights on the file, and `ns` shows what was held.

**`ENOTCAPABLE` is for the rights no mount option names.** It is
FreeBSD's error for an operation that needs more than the capability
allows (`lib/libsys/intro.2:733-735`), and `net` and the right to start
are rights of a program's record that no surface of files shows. It is
in erXos's table, musl's and OTP's already, so `strerror` and
`file:format_error/1` print its text, and Erlang sees the atom
`enotcapable`.

**The order is the resolver's own**
([design-files.md](design-files.md#resolving-a-path)), and this design
changes none of it: the resolver places the path on an entry, walks it
and follows its links, which may lead to another entry, as FreeBSD's
`namei` crosses mounts. A name that lies on no entry of the caller's
table is `ENOENT` whatever else is true of it, so a caller learns
nothing about a tree it does not hold (AUR6). The entry the path
finally lies on then decides, as a read-only mount decides at the last
name: a link from a read-only entry into a writable one is written
through, and a link from a writable entry into a read-only one is
refused. Last the tree's server decides, by its medium and then by the
mode. Deciding a refusal by an entry asks the tree's server nothing
beyond the walks and link reads the resolution makes anyway, so an
entry's `EROFS` or `EACCES` is returned only for a path that lies on an
entry the caller holds and may list and read, and reveals nothing a
lookup would not.

A service the session does not hold is `ENOENT` in every form it has: a
path under `/svc` or `/proc` reads `ENOENT`, and an Erlang command that
needs the service says that this session does not hold it and exits
with status 1.

### The hint

An error tells its cause and the path. Which holding was missing, `ns`
shows, and the shell says so once, to the person who narrowed the
command:

```text
% within /home/alice/notes -- cp /home/alice/notes/a /home/alice/notes/b
cp: /home/alice/notes/b: Read-only file system
rc: cp: refused for something within did not hand it; ns lists holdings
% within /home/alice/notes -- grep -r TODO /home/alice/notes /home/alice/src
grep: /home/alice/src: No such file or directory
rc: grep: refused for something within did not hand it; ns lists holdings
% cp hello /tmp; /tmp/hello
rc: /tmp/hello: Permission denied
```

* **The count.** A program's record keeps one number, its refusals by
  its own holdings: a file call refused by an entry of its table, for
  `write` or `exec` or for a name no entry covers, and a start, a code
  mapping or a `socket` refused for a holding. The `errno` alone does
  not tell an entry's refusal from a mode's or a medium's, so each is
  counted where the entry decides. The session's file core counts the
  file calls, in the program's image's caller entry, and the port
  driver hands the count to the handler when it ends that entry at the
  image's exit record; the handler counts the rest, which it decides
  itself. The count reaches the shell with the program's end, beside
  its exit status, and stays in the program's inspection record
  ([design-programs.md](design-programs.md#failure-handling-diagnostics-and-debuggability),
  "Diagnostics").
* **The hint.** When a job the shell started with `within` ends in
  failure and a program of it has a nonzero count, the shell writes the
  one line above to its own error stream, with the program's name
  through the diagnostic funnel and its escape. A job that ends well
  gets none, since programs probe for files they do not need, and
  neither does a failure with no refusal: a `grep` that finds nothing
  exits 1 and is told nothing about holdings.
* The shell's own refused start needs no hint: the error is the shell's
  and names the path.
* An Erlang command started `within` something runs in a command domain
  and reports a refusal as it reports any error, with its reason
  (`erofs`, `eacces`, `enotcapable` or `enoent`) and the path; the
  shell adds no hint for it.

The hint is never written into the program's own streams. `write`
delivers a program's bytes unchanged, and a program's error stream may
carry a protocol. It names nothing but the program, so it tells the
starter nothing the starter does not hold.

A hint is not a trusted path. A program can write a line that looks
like one to the terminal, as it can on UNIX; a hint grants nothing, so
a forged one only misleads its reader about why a command failed.

## Identity

**`whoami`** prints the principal's name. **`id`** prints the
principal's number and name and the session:

```text
% id
uid=1001(alice) session=alice_1
```

`id -u` prints the number and `id -un` the name, as FreeBSD's do, and
`whoami` is `id -un`, as FreeBSD's is (`usr.bin/id/whoami.1:36-42`).
`id -g` and `id -G` print the principal's number too, and `-gn` and
`-Gn` its name: that is what `getgid` and `getgroups` return to every
program of the session, and the one group `/etc/group` holds for it
([design-programs.md](design-programs.md), "Users and files"), so a
script and a program agree. FreeBSD's default line goes on with `gid=`
and `groups=` (`usr.bin/id/id.c:305-332`); erXos's leaves them out,
since a session's one group is its principal, which `uid=` already
names, and in their place prints the session. Any other option, and an
operand naming another user, is refused with a usage line that gives
the forms `id` has here. Both commands read the session's start record,
and never `USER` or `LOGNAME`.

**The start record** is what the domain library and the domain service
fixed when they planned the session's domain, and nothing in the
session wrote: the `principal` word of the domain's environment, the
principal's number, which the domain library writes with the session's
other words, and the domain's name, `PREFIX_N`, which the domain
service chose and whose prefix is the principal's name
([design-domains.md](design-domains.md#principals-sessions-and-quotas)).
`id` and `whoami` read those two. The session's program handler reads
the same word and writes it into every program's startup message as
`uid` ([design-programs.md](design-programs.md#the-startup-message)),
which `getuid`, `geteuid`, `getgid` and `getegid` return, so `id -u`,
`id -g` and a program's calls agree because they read one fact.

The number is what `getuid` returns and is never 0
([design-programs.md](design-programs.md), "Users and files"). A script
that tests `id -u` against 0 concludes that it is not a superuser, and
it is right: `root` is the system principal, whose template the board
gives the machine-wide services
([design-root-session.md](design-root-session.md#what-roots-session-holds)),
and a root session is refused by an entry or a mode as any other is.

**Becoming someone else is logging in as them.** A session's principal
is fixed when the session starts, and nothing run inside it changes the
principal or widens its table (AU4). To act as another principal a
person logs in as that principal on a line or a front end that admits
it: the console's menu ([design-live.md](design-live.md#the-console)),
`ssh NAME@HOST`, the web's login. The result is a second session, with
its own name in `id` and its own rows in `ns`, beside the first.

**A remote shell.** `id` and `ns` describe the session the shell runs
in, whatever line reached it: for a login through a front end, the BLE
console's among them, the session that login started and no other
([design-login.md](design-login.md#operations)). Who may come in by
which route is
[design-login.md](design-login.md#who-comes-in-remotely)'s: on a
published image a person comes in over SSH or the BLE console as
`remote`, whose session holds no authority over the machine, and never
as `root`.

**Outside a session.** The system domain is no session: its plan writes
no `principal` word, and its command shell, the rescue shell of
[design-root-session.md](design-root-session.md#when-roots-session-cannot-start),
runs with the system domain's authority, not with a principal's table.
There, and in any other domain without the word, `id` writes `id: this
domain is not a session` and `whoami` `whoami: this domain is not a
session`, each to its error stream with status 1, and neither prints a
number or a name: either would name a principal whose table the shell
does not run with. The operator at the rescue shell knows where they
are from the line the console wrote before handing it over.

**In a command domain.** An Erlang command that a program starts, `id`
in an `rc` script among them, runs in the program's command domain
([design-programs.md](design-programs.md#what-a-program-can-start), "An
Erlang command"), whose name comes from the principal's pool and is not
the session's. There `id` reads the uid from its run's start, which
every startup message carries, and the principal's name from its node
name, and prints no `session=`: a command domain is not a session, so
`id` names no session there, and no word is added to a command
domain's plan for it. A script's `id` therefore omits the session
that the same command typed at the shell prints; every other field
is the same.

So `su`, `sudo`, `login`, `groups` and `newgrp` are not commands, and
neither are `chown` and `chgrp`. Their names answer `not found`. The
catalog of commands is an allow-list, built from the Erlang commands'
modules and the image's program list
([design-shell.md](design-shell.md#commands)), and those of toybox's
applets that report or change UNIX's users, groups and logins are not
on the list. Which applets those are is read from toybox's source when
it enters the tree. `id` and `whoami` are Erlang commands, so toybox's
are never built, as for every name both have.

## Concurrency and failure

* **A listing is a snapshot.** Between `ls -l` and a use, another
  holder may change the mode, or the session may unmount the entry. The
  use's own check decides, as on UNIX; AU1 is about the instant the
  surface reads. No lock is taken.
* **`ns` reads each table once.** The resolved table, the registry and,
  for a program, its record and open table are read one after the
  other, not as one cut, so a `mount` or an open between two reads may
  be missing from that run. Each line printed was true when read.
* **A program that ends while `ns PID` reads it** gives the lines read
  before its handler went, and a comment that the program ended; `ns`
  prints no row it did not read.
* **The refusal count is one number**, in the core's caller entry and
  the handler's record, whatever the program does. A handler that
  crashes loses it and ends the program, as
  [design-programs.md](design-programs.md) states; the person then sees
  the program's end without a hint.
* **Ending is whole and goes forward.** A session's end ends every row
  it held at once, since each facet exits with it
  ([design-domains.md](design-domains.md), "Revocation"); a program's
  end ends its table and its opens with its handler. `umount` removes
  one entry from the session's table for later opens and later starts:
  programs already started keep what they were started holding, and an
  open made through the entry stays open. `chmod` likewise refuses
  later opens and leaves earlier ones as they were opened.

## What each operation costs

Round trips are requests that leave the caller's domain. A path's
**resolution** is the walks and link reads the resolver makes for it
([design-files.md](design-files.md#resolving-a-path)), the same with
the rights as without them, and a reply of the tree's server comes in
**pages** of its message bound.

| Operation | Round trips | Against the least possible | Counting test |
| --- | --- | --- | --- |
| `ls -l` of a directory of N names, K of them links | the directory's resolution, with its `lopen`; the listing, in as many pages as the server's replies take and then the empty page that answers its end ([design-files.md](design-files.md#open-files-and-offsets)); the `clunk` of the directory; for each name the walk and `getattr` of its own resolution, which `erx_link_info/1` sends as `read_link_info` does; and for each link its target's resolution and `getattr`, which `read_link_info`'s `access` makes without the rights too | the same without the rights, which add none; a listing that returned attributes would save the N `getattr`, which is [design-file-requests.md](design-file-requests.md)'s to change | a counting file server sees, for a directory over two pages of listing with one link, the walks of the resolution and the `lopen`, three `readdir` (two pages and the empty one), the `clunk`, N `getattr` and the link's own, and no other request; the same listing taken once with `file:read_link_info/2` and once with `erx_link_info/1` shows the same requests, so the rights add none |
| the rights of one name | none beyond the resolution and `getattr` its attributes take: the entry is the one that resolution lay on, found by the lookup in the caller's own table every resolution makes, inside the caller's domain | none | the same test, with a mount point among the names and a link whose target lies on another entry |
| `access`, `test -w` | the path's resolution and one `getattr` | the same | the counting server sees those and no other |
| a write refused by an entry | the path's resolution, and nothing after it: the entry the path lies on decides | the resolution | the counting server sees no `lopen`, `lcreate` or other request after the resolution's walks, for a write through a read-only entry and for one through a link that crosses from a writable entry into it |
| `ns` | none | none | no request leaves the domain |
| `ns PID` | none: a message to the handler and reads of the session's file core, inside the domain | none | no request leaves the domain |
| reading `/proc/domains/ID/grants` | one inspector query for each page of the reply | one a page | the inspect service sees one query for each page, over a domain with grants enough for two |
| `id`, `whoami` | none | none | no request leaves the domain |
| the hint | none: the count travels with the program's end, which the shell already receives | none | the shell makes no inspector query at a job's end |

Nothing is computed twice: the rights are derived when shown and kept
nowhere, and the resolved table `ns` prints is the one a resolution
makes anyway.

## Refusals and error results

| Refusal | Result |
| --- | --- |
| a name no entry covers, a file a tree does not have, a `/svc` or `/proc` path outside the caller's holdings or scope | `ENOENT` |
| a write, creation, removal, rename, truncation or `chmod` through an entry without `write` | `EROFS` |
| a write to a medium its server holds read-only | `EROFS` |
| a start, or a mapping as code, through an entry without `exec` | `EACCES` |
| an open, a lookup or a change of names that the file's or the directory's own mode refuses; a start of a file without the owner's `x` or `r` bit | `EACCES` |
| `socket` by a program without `net`; a start by a program without the right to start commands | `ENOTCAPABLE` |
| `chown` to another owner, `nice` | `EPERM` |
| `within -w PATH` where the session holds `PATH` read-only | `within: PATH: this session holds it read-only`, status 1, nothing started |
| `ns PID` for a process id the session does not have | `ns: PID: no such process`, status 1 |
| `id` with an option other than `-u`, `-g`, `-G` and `-n`, or with an operand | a usage line that gives `id`, `id -u`, `id -g`, `id -G` and their `-n` forms, status 1 |
| `id` or `whoami` in a domain whose plan wrote no `principal` word, the system domain's rescue shell among them | `id: this domain is not a session` or `whoami: this domain is not a session`, status 1 |
| `su`, `sudo`, `login`, `groups`, `newgrp`, `chown`, `chgrp` | the shell's `not found` |

## Departures from FreeBSD and POSIX

Each states what it gains, what it breaks and for whom.

| Departure | Gains | Breaks, and for whom |
| --- | --- | --- |
| `ls -l`'s first field is a type and one triplet, and the owner and group fields print `-` | the listing shows what decides, and nothing that does not | a script that cuts the mode by character position past the fourth, or reads an owner's name, gets a short field or `-`; the difference shows, and no value is wrong |
| `socket` by a program without `net` and a start by a program without the right to start commands answer `ENOTCAPABLE`, Capsicum's error, where FreeBSD outside capability mode has no such refusal | the error says that a right was missing, which `within` hands with `-f net` or `/bin`, and not that a file or a mode refused | a ported program that matches `EACCES` or `EPERM` from `socket` or `posix_spawn` to report a permission problem reports another error; Erlang code sees `{error, enotcapable}` |
| the group's and the others' mode bits and the owner and group numbers are stored and decide nothing | one authority system | a person who expects `chmod go-rwx` to keep other users out: it does not, and what does is that they hold no entry |
| a file starts on its owner's `x` bit, not on any of the three | the listing's one triplet predicts a start | a file of mode `0011` or `0001`, which starts on FreeBSD for a user other than its owner, is refused with `EACCES`; on erXos every holder is the owner, whose `x` FreeBSD also reads |
| `chown`, `chgrp`, `su`, `sudo`, `login`, `groups` and `newgrp` do not exist as commands | no command that promises a model erXos does not have | a script that calls one stops with `not found` |
| `id`'s default line has no `gid=` or `groups=` and has `session=` | `id` shows erXos's model; `-g` and `-G` still answer as `getgid` does | a script that parses `gid=` or `groups=` from the default line; one that calls `id -g` gets its number |

Against stock OTP, `#file_info.access` means what `access(2)` answers,
as on the host, and a mode, a read-only entry and a `noexec` entry
refuse with the errors the host gives for a mode, a read-only mount and
a `noexec` mount. A host program has no `net` right to lack, so stock
OTP never answers `enotcapable`; a case of OTP's suites that meets it
on erXos is a documented difference with a test, as any other.

## Security

* **The surfaces add no authority.** Reading one's own rows needs
  nothing one does not hold. Reading another domain's grant records
  needs an `inspect` facet whose scope covers it, and a miss reads as
  absence; enumerating `[domains, Id, grants]` and reading its
  attributes are both checked against the scope.
* **An entry's refusal is not an oracle.** Its `EROFS` or `EACCES`
  is returned only for a path that lies on an entry the caller holds,
  where it may list and read already; a name outside its table is
  `ENOENT` first. Deciding it asks the tree's server nothing beyond the
  resolution, so it tells no more than a lookup does.
* **The hint names only the program**, through the sink's one escape,
  so it reveals nothing of the starter's or the program's paths.
* **The mount mark is a label.** No check reads it and nothing selects
  a holding or a revocation by it, so it needs no guard: a wrong mark
  misdescribes, and grants nothing.
* **A mode is a catch, not a wall.** Nothing in the system relies on a
  mode to keep one party out of another's files; the design says so
  wherever it shows one.
* **Identity is read from the session's start record**, which the
  domain library and the domain service wrote, so a program that sets
  `USER` or `LOGNAME` changes nothing `id` prints: a program's
  environment is its own, and the shell's variables are the shell's.
  Erlang code the session runs in its own runtime, `erl` among it, can
  change that runtime's environment, as it can load any module into
  it, and so what `id` and later programs' `getuid` report; it changes
  nothing held, since no check reads the word.
* **Residual.** A program can imitate the hint or `ns`'s output on the
  terminal. Nothing here promises a mark a program cannot forge.

## Verification and testing

No new parser of untrusted input is added: `ns` renders the domain's
own tables and the handler's records, through the field escape, and
`/proc/domains/ID/grants` is an inspection path whose records the
inspector already validates.

| Passing case | Seeded fault that must fail it |
| --- | --- |
| **The view agrees with the checks** (AU1): for generated entry rights, modes and types, on the `/tmp` tree and on an Erlang tree, `erx_link_info/1`'s value and `read_file_info`'s `access` say `write` exactly when an open for writing succeeds, `read` exactly when an open for reading succeeds, and `exec` exactly when a start passes its permission checks, which a start of a valid executable shows by starting | `allows/3` ignores the entry's `write`: a mode `0644` behind a read-only entry shows `w`; separately, `prim_file` passes the provider's `access` through for a path: the same file's `read_file_info` shows `read_write`; and separately, `allows/3` leaves the `r` term out of `exec`: a mode `0100` shows `x` and the start fails at its open |
| **The owner's execute bit**: a file of mode `0011` behind an `rx` entry shows no `x` and is refused with `EACCES`; one of `0500` starts; a directory, and a device or FIFO of mode `0500`, behind an `rx` entry show no `x` and are refused with `EACCES`; a link to a file of mode `0500` shows `x` and starts | `executable/1` reading any of the three bits (`8#111`); the image check asking `executable/1` in place of `allows/3`'s `exec`, so a mode `0100` passes it; `allows/3` given every nondirectory as a regular file, so the special inode shows `x`; a start that refuses every link |
| **A server reports the mode it enforces**: for each file of the `/proc` and `/svc` trees' fixtures, an open succeeds exactly as the reported mode says | a `status` file reported `0644` that refuses writes |
| **The long listing**: a golden listing with a file of each right, a directory, a mount point, which shows its own entry's rights, and a link on a writable entry whose target, of mode `0644`, lies on a read-only one, which shows `lr--`; the owner and group fields are `-` | the rights taken once for the directory and given to every name: the mount point's name and the link take the directory's entry |
| **The listing's count**: a directory over two listing pages with a link costs the resolution and `lopen`, three `readdir`, the `clunk`, N `getattr` and the link's target, the same requests with `read_link_info` as with `erx_link_info/1` | an `access` request for each name |
| **Each refusal's error** (AU2): a write through a read-only entry is `erofs`, and so is one to a medium its server holds read-only; a start through an entry without `exec` is `eacces`, and so is a write to a file of mode `0444`; a name outside the table is `enoent` whatever the others would say; `socket` without `net` and a start without the right to start are `enotcapable` | the entry's refusal of a write answered `eacces`; the name outside the table checked after the entry, so it answers `erofs` |
| **Links crossing entries**: a write through a link on a read-only entry whose target lies on a writable entry succeeds, and one through a link on a writable entry into a read-only one is `erofs`, with no request after the resolution's walks | deciding by the entry the path was first placed on |
| **`ns` shows the resolved table** (AU3): under an entry whose mount asked `rw`, a facet granted read-only prints `r--`; a facet the registry lost prints `---` and `ended:NAME`; a narrowed program's `ns` prints the export's `/dev` and no display's facet | `ns` reading `erx_ns`'s stored table |
| **`ns PID` lists the opens**: a program started `within` with no entry under `/tmp` and a redirection into `/tmp` prints a `file:` line on `/tmp`'s tree with `-w-` | the open table left out |
| **The mount mark**: an entry made by `mount` prints `mount` and is gone after `umount`; the session's planned entries and a narrowed program's entries print none | narrowing copying the mark into a program's table |
| **The hint**: a `within` job refused one write by its entry that fails prints the hint once; a `within` job that fails on a file of mode `0444`, which its entry allows, prints none; a `within` `grep` that finds nothing prints none; a job that ends well prints none | the hint printed on every failed `within` job; the count taken from the `errno`, so the mode's `eacces` counts; the core's count not handed to the handler |
| **Identity**: `id` and `whoami` print the start record's principal and session with `USER` set to another name; `id -u` in a root session is not 0; `id -g` prints what `getgid` returns in a program of the same session; in a domain whose plan wrote no `principal` word, both refuse with status 1 and print no number | `whoami` reading `USER`; the handler writing a fixed `uid` into the startup message; `id` printing the system principal's number where no word was written |
| **The catalog**: `id`, `whoami` and `ns` are Erlang commands, and `su`, `sudo`, `login`, `groups`, `newgrp`, `chown` and `chgrp` answer `not found` | toybox's `chown` added to the image's program list |
| **`within -w`**: a path the session holds for writing is handed for writing; one it holds read-only is refused before the start | the meet with the session's entry skipped |
| **The grants path's scope**: inside the scope `/proc/domains/ID/grants` lists the grant records; outside, the answer is byte for byte that of a domain that does not exist | the scope check removed from the enumeration |

## Compatibility and migration

No earlier form is kept beside this one: the long listing has one
format, and each refusal one error.

### Sections of other designs that change

Each of these states what this document decides, and the book's
chapters that describe them follow.

| Document, section | What it states |
| --- | --- |
| [design.md](design.md), the document map and the decisions | this document's row; the decision that surfaces render the holdings table |
| [design-shell.md](design-shell.md#commands), the Erlang commands | `id`, `whoami` and `ns` |
| [design-shell.md](design-shell.md#text-commands), `ls` and `chmod` | the long listing's first field and its owner and group fields; what a mode gates is this document's |
| [design-shell.md](design-shell.md#starting-programs) | `within -w`; the hint at a failed job's end |
| [design-shell.md](design-shell.md#interfaces), `mount` | a facet's entry is written by the facet's name |
| [design-files.md](design-files.md), "File information" | for a path, `prim_file` sets `access` from the entry its resolution lay on and the file's bits; for an open file, the owner's bits; `erx_link_info/1` |
| [design-files.md](design-files.md#namespaces), the namespace's types | an entry's `mount` mark; a resolved entry keeps its facet's name |
| [design-programs.md](design-programs.md), "Users and files" and [toybox](design-programs.md#toybox) | `access` answers by the rights function; the applets of UNIX's users, groups and logins are not built |
| [design-programs.md](design-programs.md#starting-a-program), the filler's image check; [What a program can start](design-programs.md#what-a-program-can-start); "Diagnostics" | the image check is `allows/3`'s `exec`, the owner's `x` and `r`; `ENOTCAPABLE` for a start without the right; the refusal count in a program's end |
| [design-file-requests.md](design-file-requests.md#the-file-core), the core's callers | the refusal count in an image's caller entry |
| [design-app-model.md](design-app-model.md#the-execute-bit), AM2, [Narrowing](design-app-model.md#narrowing), [Refusals](design-app-model.md#refusals) and decision 13 | every bit of the owner's triplet gates, each met with its entry's right, and the owner's `x` starts a file; `within -w`; `ENOTCAPABLE` for `socket` without `net` |
| [design-live.md](design-live.md#paths) | the path of a domain's grants |
| [design-login.md](design-login.md#who-comes-in-remotely), [design-ssh.md](design-ssh.md#stages), [design-bluetooth.md](design-bluetooth.md#the-console), [design-root-session.md](design-root-session.md#what-roots-session-holds) | who comes in remotely: the `remote` principal, `open_login` in `root_line`'s place, and no root at a front end of a published image |
| the book, chapters [11](book/11-security.md), [13](book/13-native-programs.md), [14](book/14-files.md), [19](book/19-bluetooth.md) and [20](book/20-shell.md), and [appendix B](book/b-design-documents.md) | each with the rows above that it describes, and this document in the list |

## Alternatives considered

| Alternative | Why not |
| --- | --- |
| FreeBSD's long listing unchanged, with the guide saying that grants decide | the listing would show three triplets and two owners that decide nothing, which is the control that promises what it does not do [1] |
| The stored mode in the first field, and a further column for the entry's rights | two answers to one question, for the reader to combine; `allows/3` combines them once |
| The caller's triplet written three times, or once with `---` for the group and the others, to keep ten characters | the first says others hold what the caller holds, the second that they hold nothing; the listing knows neither |
| Only the execute bit gates, and the read and write bits are stored and shown nowhere | `chmod a-w` would succeed and change nothing a person can see or feel; every tree would lose a check it makes, and OTP's `file_SUITE` would differ where it expects a mode `0400` to refuse a write (`otp/lib/kernel/test/file_SUITE.erl:1818-1833`) |
| Any of the three execute bits starts a file | a file of mode `0011` would start while the listing's one triplet shows no `x`, so the listing would not predict the start |
| Modes with owners and groups that tell users apart | a second authority beside grants ([design-files.md](design-files.md), "One machine-wide tree with permission bits") |
| `ENOTCAPABLE` for every refusal by a holding, an entry's `write` and `exec` included | it tells a holding's refusal from a mode's and a medium's, but at FreeBSD's expense: musl's and rc's searches of `PATH` stop at it (`musl/src/process/erxos/posix_spawnp.c:53-58`) and would change, ported programs' fallbacks on `EROFS` and `EACCES` would need adapting, OTP's cases would become documented differences, and a cause table with a build check would hold the mapping. An entry is what `mount -r` and `noexec` make and `mount` lists in FreeBSD's layout, and FreeBSD's read-only `nullfs` layer says "Read-only file system" of a tree writable through another path [16], so FreeBSD's errors are true to that surface |
| An `errno` of erXos's own for a missing holding | FreeBSD has one with this meaning, and erXos's numbers are FreeBSD's |
| `EACCES` or `EPERM` for a name outside the caller's table | it tells the caller that the name exists |
| A source on every row, from a closed set of six (the board's template, an app's offer, a fixed rule, `mount`, a start, a grant to a running domain), stamped by each constructor | a field on two record types and a rule for each constructor, for a distinction a person acts on in one place: whether they made the entry with `mount`, which `umount` undoes; the header names the kind of session, and a program's rows all come from its start |
| `ns PID` printing the `within` line that would start the program again | the rows under it say the same, and running it again does not give the same holdings once the session's table or the starter's has changed |
| `ns -d DOMAIN [PID]` for another domain | a second way into `/proc/domains/ID/grants` and the program record, which the inspector and `/proc` already show within the same scope |
| A note naming the refused holding, kept by the handler for the four latest refusals and printed by the shell, the funnel or the log at a failed job's end | a record, four ways to deliver it and a bound to keep, for what the error and `ns` already tell: the error names the path and its cause, the hint says that a holding refused, and `ns` lists what was held |
| The hint, or a note, written into the refused program's error stream | it changes a program's bytes |
| A question at the terminal when a program lacks a holding | prompts are answered unread and ask at the moment the person knows least [2][4] |
| Narrowing every command to the paths among its arguments | programs reach for files nobody named, as Capsicum's `gzip` shows [9]; a wrong guess is a failure the person did not ask for. `within` narrows when asked |
| `ns` as a script of commands for a session too, as Plan 9's is | a session's template rows have no command, by AU4; lines that look runnable and are not would mislead |
| `ns` as one text file in `/proc`, as Plan 9's `/proc/n/ns` | `/proc`'s files are the schema's attributes, and the grant records are there as such; rendering a session's own table is the command's job |
| `su` or `sudo` over the login service | a session's table would grow from inside, which AU4 rules out; a second login gives the same result with nothing new |
| Taking one service from a living session | no consumer at the shell; a session's holdings stay fixed for its life, which is what lets the inspector read coverage from its records |

## Risks and decisions

### Decisions

1. **Surfaces render the holdings table as the checks read it.** `ns`
   and `mount` render the resolved table, and no right or identity is
   stored a second time for showing.
2. **The long listing shows one triplet, the caller's, and `-` for the
   owner and the group**, in POSIX's seven fields.
3. **A file starts on its owner's `x` and `r` bits through an entry
   with `exec`**, which is what the listing's `x` shows.
4. **`chmod` keeps FreeBSD's grammar over the stored mode; `chown` and
   `chgrp` are not commands**, and the C calls keep their answers. A
   mode change, like an `umount`, acts on later opens only.
5. **Naming is granting, and nothing asks.** `within` gains `-w`.
6. **`ns` prints the session's or a program's rows, a program's opens
   among them, and marks an entry `mount` made.** Another domain's
   grant records are an inspection path, not an option of `ns`. The
   name is Plan 9's, for the same question, with rows in place of a
   script.
7. **A refused narrowed command gets one fixed hint line from the
   shell**, at a failed job's end, when its refusal count is not zero,
   and never in the program's streams.
8. **`id` prints the principal and the session; `whoami` the
   principal; `id -g` the number `getgid` returns.** `su`, `sudo`,
   `login`, `groups` and `newgrp` are not commands. In a remote shell
   both describe the session the shell runs in.

9. **A file's read, write and execute bits gate, as one triplet that
   every tree enforces for every holder.** It is what
   [design-tmp.md](design-tmp.md) ("Permissions") and
   [design-files.md](design-files.md) ("File information") state, what
   every tree does (`erx_fs:open_permitted/3`), and what OTP's own suite
   expects (`otp/lib/kernel/test/file_SUITE.erl:1818-1833`, where a
   write to a file of mode `0400` must fail with `eacces`); decision 13
   of [design-app-model.md](design-app-model.md#decisions) says the
   same, so the rule is one for all three bits and `chmod a-w` does what
   its name says.
10. **An entry's refusals answer FreeBSD's errors for the mount options
    that make them**: `EROFS` for an entry without `write`, which
    `mount -r` makes, and `EACCES` for one without `exec`, which
    `noexec` makes. `ENOTCAPABLE` answers only the refusals no mount
    option names, `socket` without `net` and a start without the right
    to start commands. Each check answers its own error, and a test of
    each refusal catches a wrong one.
11. **Release 0.2 takes the identity commands, the long listing and
    `ns` of the caller's own session and programs**, the first three
    steps of the
    [order of work](plan.md#order-of-work-authority-at-the-shell); the
    rest follows 0.2.
12. **Who comes in remotely is
    [design-login.md](design-login.md#who-comes-in-remotely)'s**: a
    remote login comes in as a principal of its own, `remote`, and on a
    published image never as `root`, over SSH or the BLE console.
13. **A path's rights are met where its resolution ends**, in
    `prim_file`'s one path to a file's attributes, through
    `allows/3`; `#file_info.access`, `access`, `ls -l` and the image
    check each take their part of that value, and `ls -l` reads all
    three rights from `prim_file:erx_link_info/1`, so no name costs a
    request more than its attributes do.
14. **`id` and `whoami` refuse outside a session**, the rescue shell
    among such places, and print no number there.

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
16. FreeBSD 15.1.0, `sys/fs/nullfs/null_vnops.c`, from the same
    release, read for `null_lookup`, `null_setattr` and `null_access`,
    SHA-256
    `0acf178d2f3fed566d041478f5f34ddafc0e17b5a9420ee28b573579f359cef0`.
