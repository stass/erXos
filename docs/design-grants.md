# Grants: who may reach which service

This document owns who may hold which service: the manifest's grant
lines, the rules that check them and the one record each grant keeps.
[design-system.md](design-system.md#the-manifest),
[design-packaging.md](design-packaging.md#the-apps-row),
[design-app-model.md](design-app-model.md#what-an-app-holds),
[design-abi.md](design-abi.md) and [design-files.md](design-files.md)
state their parts of it by citing this one
([The owning documents](#the-owning-documents)), and
[What the code changes](#what-the-code-changes) lists each behaviour of
the code that the design changes, with the decision that carries it.

A **grant** here is a service grant: the right of one grantee (the
system domain, a configured domain, a person's session template or an
app) to reach one service, with some rights, at some root of the
service's tree and with some parameters. It is unrelated to a group's
CPU grant of [design-scheduler.md](design-scheduler.md). At run time a
grant is held as a facet ([design-domains.md](design-domains.md#facets)).

The design is one relation:

```text
grant(grantee, service, rights, root, parameters, source)
```

stated in one place, the service's row of the manifest. Two verbs split
the grantees: `grant` names the board's own parties (the system domain,
configured domains, people's session templates), and `offer` names apps,
which hold an offer only when they request it and the machine does not
deny it. For each grantee and service exactly one line applies: the line
naming the grantee, or else the line naming its class. Every other grant
the system makes (an app's own package, a row's supplement file, a session's
`code_objects`) is a
fixed rule of its own design, which no line can state; every grant is
minted on one path and kept in one record with one lifecycle; and the
namespace, the `/svc` tree's visibility and the connection counts are
read from the relation instead of from tables of names. The build
derives the relation from the lines, and judges every refusal of the
rules, with one Datalog program that Strata, a Datalog engine in Ruby,
runs inside the manifest check ([The rules](#the-rules), decision D2).

## Context

### The problem

Who may hold which service is stated today in six forms that a
maintainer must keep in step, and the run time adds name tables of its
own. Two independent simplicity reviews of the tree (one by a Claude
reviewer, one by a Codex reviewer, read-only, at master `9aec71151`)
reached the same verdict: the run-time half is sound (one registry,
rights that narrow at each step, an app's grants as an intersection),
and the specification half is not. Both proposed one grant relation and
one lifecycle, which this document designs.

### Who needs grants

* **Every domain and session**, to reach the services it uses; a grant
  it lacks is a call that fails, a grant it should not have is a hole.
* **The manifest check**, which proves the board's security properties
  (property 8 and property 19 of
  [design-system.md](design-system.md#the-manifest)) over the grants.
* **Apps and the machine's settings**, which narrow the board's offer
  ([design-app-model.md](design-app-model.md#what-an-app-holds)).
* **The namespace**, which mounts each held tree at a path
  ([design-files.md](design-files.md)).
* **Inspection and `/svc`**, whose scoped readers see a service's state
  when they hold its tree
  ([design-service-namespace.md](design-service-namespace.md#who-reads-it)).
* **The connection counts** of property 20, which size each party's
  quota from the pairs its grants join.

## How other systems state it

Each source was fetched over HTTPS on 2026-12-06 into
`~/erxos-scratch/grant-model/sources/`, outside the tree, and read as
documentation only (no source code of any of these systems); the
[References](#references) give each URL, version and SHA-256.

* **Plan 9.** A process's name space is its authority: it reaches only
  what is bound or mounted in it, and the name space is "a per-process
  attribute" (*The Use of Name Spaces in Plan 9*, introduction). It is
  built from a description, a namespace file whose lines are `mount`,
  `bind` and `import`, with `$name` expanded in arguments
  (namespace(6)). `mount servename old [spec]` names, by `spec`, which
  of a server's trees to attach. Taken: the namespace is derived from
  what the process holds, and a service's name selects the server's
  tree, as `spec` (9P's attach name) does.
* **FreeBSD Capsicum.** A descriptor's capability rights "can be reduced
  (but never expanded)" by `cap_rights_limit(2)` (rights(4),
  description). Taken: rights only narrow, by intersection, at every
  step.
* **FreeBSD jails.** The `allow.*` parameters are off by default, and
  "jailed processes are not allowed to confer greater permissions than
  they themselves are given" to a child jail (jail(8), "Hierarchical
  Jails"). Taken: the default is no authority, and every derived holder
  is bounded by its source.
* **Genode.** The parent routes each session request of a child by
  service type, and optionally by label, to a server
  (*Genode Foundations* 25.05, section 6.2.1, "Session routing"); the
  server then selects its own policy for the session, such as a file
  system's `root` and `writeable`, by matching the session's label, the
  most specific match winning (section 4.6.2, "Server-side policy
  selection"). Taken: two halves, routing (who reaches which server)
  decided above the server, and the root and rights decided by the
  server from the client's identity, as erXos's tree modules root a
  grant for its grantee; and "the most specific match wins", cut down
  to two closed levels, a named party over its class. Not taken:
  wildcard routes (`<any-service>`, `<default-route>`) and label
  matching by prefix, whose precedence is a rule a reader must evaluate
  in their head.
* **seL4 CAmkES.** An assembly "can be thought of as a complete
  description of a full system", and every connection between two
  instances is declared in its composition (CAmkES manual,
  "Terminology": Assembly, Connection). Taken: one static description of
  the whole machine is the allow-list, and the connections follow from
  it.
* **Fuchsia components.** A provider declares a capability with its base
  rights; `offer` and `expose` route it, `use` consumes it, and a
  capability is available only if a valid route exists from its source
  (*Capabilities*, "Capability routing"). For a directory, "any rights
  specified in a use, offer, or expose must be a subset of what is
  declared" by the provider, an offer may narrow them, `subdir` narrows
  the tree, and rights are written with aliases such as `r*` and `rw*`
  (*Directory capabilities*, "Directory capability rights",
  "Subdirectories"). Taken: the provider states the ceiling, every hop
  narrows, a subtree is a narrowing, and short aliases name common
  rights sets. Not taken: routing through a tree of parents; erXos's
  topology is flat, with the manifest as the one parent.

What the six share is the shape this document takes: the authority
is stated where the resource is provided, every derived holder narrows
it, nothing is reachable by default, and the per-holder view (a name
space, a routing table, a `use` list) is derived, not written twice.

## Requirements

1. **One statement of who may hold a service**, readable in one place,
   for the board author and the reviewer of a board. Consumer: whoever
   adds a service or audits one; without it, a holder rule lives in
   Ruby, C and Erlang at once.
2. **Authority is an allow-list**: nothing is held that a line or a
   named fixed rule does not grant. Consumer: CLAUDE.md's "Checks stay
   few"; without it a new service is reachable by default.
3. **Configuration only narrows**: an app holds at most the board's
   offer, intersected with its sealed request, less the machine's
   settings, beside a closed baseline that is not a service. Consumer:
   the "by construction" list of CLAUDE.md and AM1.
4. **Rights only shrink** at every step from the interface to an open,
   and two statements of one grant are never merged. Consumer: the same
   list.
5. **Writing and running meet only in a person's home the manifest
   marks so, never for an app.** Consumer: the same list and AM3; the
   people who copy a program to their home and run it.
6. **A path never reaches a server the domain does not hold.** Consumer:
   the same list.
7. **An app's grant reaches only what is its own or what its server
   scopes to it**, whether the board offers it to every app or to one
   package by name, apart from the three interfaces marked for apps
   whose servers scope nothing: the removable drives' sectors, which a
   board may offer apps whole (the raw-sectors decision of
   [design.md](design.md#decisions)), and the clock's `sample` and the
   login service's `root_line`, which the board's own packages `ntpd`
   and `bleuart` take ([open decision O1](#open-decisions)). Consumer:
   property 19's first clause; without it one app reads another's
   files, or a board's named line gives one app the start table or
   the drives' `ctl`.
8. **The board's own image packages keep their exact grants**, which
   replace the general offer for that package alone and meet every rule
   the general offer meets. Consumer: `ntpd`, `bleuart` and the app
   model's "The offer to apps".
9. **Parameters that carry authority are part of the grant**, with
   their checks and their narrowing: GATT services, ports, login lines,
   window counts. Consumer: every service whose grant is its
   parameters; without it `net` is a grant of nothing.
10. **One record and one lifecycle per grant**, wherever its server
    runs, with a server identity that a restart changes. Consumer:
    inspection coverage
    ([design-service-namespace.md](design-service-namespace.md#who-reads-it))
    and re-granting after a server restart.
11. **Limits only where something enforces them.** Consumer: "an unbuilt
    feature gets no rules"; without it a number is written, packed and
    checked and binds nothing.
12. **Derived facts are derived**: mounts, connection counts and the app
    template's rows follow from the relation. Consumer: "Derive, don't
    declare".

## The construction

The construction is three choices, from which the rest follows.

1. **The verb is the grantee's kind.** `grant` names only the board's
   own parties and the class of people's templates; `offer` names only
   apps. The grant program refuses any other pairing (`wrong_verb`). An app
   therefore holds a line only through `offer`, and an offer is held
   only when the app requests the service and the machine does not deny
   it, so no line can give an app unconditional authority.
2. **One line per grantee and service.** A grantee takes the line that
   names it, or else the line that names its class; never both and
   never a union. Duplicate detection is then a property of the written
   lines (one grantee written twice on one service), and the board's
   exact grants to its own image packages, and per-template marks such
   as an executable home, are this one precedence rule.
3. **Classes are flat.** There are two, `users` and `apps`, each a
   closed set of parties the build knows; neither refers to another
   grant. Every restriction is judged on the expanded facts, each
   keeping the line it came from.

### The relation, stated at the service

Every grant is a line of the service row it grants. The rows below are
a development manifest's; a release manifest has no line of
`@session.system` on `data` or `login_keys` ([Roots](#roots)):

```text
service data
  server @domain.storage
  interface files
  parts
  mount /data
  grant system rw
  grant @session.system rw
  offer apps

service home
  server @domain.storage
  interface files
  homes
  mount ~
  grant @session.system rwx

service packages
  server @domain.storage
  interface files
  packages
  grant system rw at /packages

service system
  server @domain.storage
  interface files
  packages
  grant system ro

service login_keys
  server @domain.storage
  interface files
  rights ro
  confined
  grant system
  grant @session.system

service wifi_etc
  server @domain.storage
  interface files
  mount /etc/wifi
  grant @domain.wifi ro at /etc
  grant @session.system rw

service net
  server @domain.network
  interface net
  grant @session.system
  offer apps sockets 64
  offer @app.ntpd sockets 2 buffers 131072

service clock
  server system
  interface clock
  offer @app.ntpd sample
```

A service row holds:

| Field | Meaning | Default |
| --- | --- | --- |
| `server`, `interface` | the domain that serves it, and the interface it is an instance of | required |
| `rights` | the ceiling: the most any grant of the service holds, a subset of the interface's rights | the interface's default rights |
| a role: `parts`, `homes` or `packages` | at most one; what the service's tree is and which lines it takes ([Roles](#roles)) | none |
| `confined` | a grant of the whole tree goes only to a trusted grantee ([Roots](#roots)); a service with `parts` is so already and does not say it | not confined |
| `mount PATH` | where a holder's namespace places the tree; `~` is the grantee's home, `/root` for `root` and `/home/NAME` otherwise | not mounted (an `svc` tree appears at `/svc/NAME` by its own rule) |
| `grant WHO [RIGHTS] [at PATH] [PARAM VALUE]...` | a grant to `system`, `@domain.D`, `@session.T` or the class `users` | rights: the interface's default within the ceiling; root: as the role says, else the whole tree; parameters: the interface's defaults |
| `offer WHO [RIGHTS] [PARAM VALUE]...` | a grant to `@app.N` or the class `apps`, held only by an app that requests the service and is not denied it; either kind only of a service whose interface is marked `offered_to apps` or whose role is `parts` | as for `grant` |

The relation's columns are the line's: the **grantee** (`WHO`, a class
expanded to its members), the **service**, the **rights**, the **root**
(`whole` or `own`), the **parameters** (the interface's typed
parameters, each checked by its `checked_by` checker, defaults filled
in), and the **source** (the manifest line, or the fixed rule that made
the fact). A grant exists whatever its rights: a grant of `net`, whose
interface has no operations, holds the empty set of operations and its
parameters, and is a grant like any other. A line's `at PATH` overrides
the service's mount for that grantee: the system domain's `packages`
grant at `/packages`, and the WiFi domain's `wifi_etc` at `/etc`, where
it reads FreeBSD's `/etc/wpa_supplicant.conf`.

The service's name selects which of its server's trees it is, as a 9P
attach name does: the storage domain serves `bt_state` as its volume's
`bt/` because that is its tree of that name. That table is the
server's own code; the manifest does not repeat it.

### Grantees and classes

* **Parties:** `system`, `@domain.D`, `@session.T` (a person's session
  template, that is a `session` row) and `@app.N` (a package of the
  image, named by an `app N` row, which its header's hash in the
  manifest authenticates).
* **`users`:** every `session` row's template. The app template is
  derived by the build and is no `session` row, so it is never a member.
* **`apps`:** the app template, which stands for every installed app,
  and each package of the image. A package installed at run time is
  never named: what it may hold is the `offer apps` lines.

The build expands every class to parties; the packed manifest holds
only parties, and a grant packed for an app carries the verb it came
from, so the run time applies the request and the deny to it. Nothing
else names a grantee: no holder is derived from a domain's name, from
the server of another interface or from the holders of another service;
no table of well-known services or name constants says who holds what;
the `apps` row lists no services; and no field of the apps record points
at the app template's rows. A store of one domain is a plain line naming that
domain (`grant @domain.bt rw` in `bt_state`), and the WiFi
configuration's administrators are lines naming them (decision D5).

**Precedence.** For a grantee G and a service S, the line that applies
is the line of S naming G, or, when there is none, the line of S naming
G's class. So `offer @app.ntpd` replaces `offer apps` for `ntpd` alone,
whole, parameters and rights included, as
[design-app-model.md](design-app-model.md#the-offer-to-apps) states;
and `grant @session.system rwx` of the home replaces the `homes` role's
`rw` for the system principal's template alone. A service names a
grantee, or a class, at most once.

Precedence chooses which line applies and widens nothing: every rule
judges a named offer as it judges the general one. In particular an
offer of either kind is refused unless its interface carries the
`offered_to apps` mark or its service has the `parts` role
(`unscoped`, [The rules](#the-rules)), so naming a package gives it no
interface that the `apps` class could not be offered, and no rule
names one interface to keep it from apps: the interfaces without the
mark, `media`, `start`, `machine` and `dev` among them, are kept from
every app by that one rule.

**Fixed rules.** These grants are no line, each stated by its own
design and keyed to its own facts:

* every session template, of people and of apps, holds `code_objects`
  from the system domain
  ([design-system.md](design-system.md#creating-a-domain), "The
  `code_objects` facet");
* every app holds its own package, read-only and executable
  ([An app's package](#an-apps-package));
* every holder of `start` holds each app's tree
  ([design-app-trees.md](design-app-trees.md#the-grant)), and a drive
  window's holder its drive's volumes
  ([design-drives.md](design-drives.md#manifest-rows)).

Each enters the relation with its rule as the source, so it has a
record like any grant. No line can meet the first two: `code_objects`
is the domain service's own service, which no service row declares, and
a service with the `packages` role takes no offer, so an app reaches a
package tree only through its package rule and holds exactly one record
of it. The last two are kept by their own designs. A session's
lines are a conversation, not a grant of a service, and keep their own
protocol.

### Roles

A service has at most one role, which says what its tree is, which
lines it takes and where its grants are rooted. Every grant of a
service with no role reaches its whole tree.

| Role | The tree | Lines it takes | Root |
| --- | --- | --- | --- |
| `parts` | one part for each app, which its server roots from the app's identity (`data`: the app's directory among `apps/`) | any `grant`, of the whole tree, to a trusted grantee only; any `offer` | an offer's: the app's own part |
| `homes` | the people's homes, one for each person; at most one service of a manifest has the role | `grant` naming `users` or a person's template, with rights `rw` or `rwx`, within the role's ceiling `rwx`; no offer and no other grantee | the grantee's own home |
| `packages` | a tree packages lie in (`packages`, `system`) | `grant system` only | the whole tree |

The `homes` role stands for the line `grant users rw`, which every
person's template takes unless a written line of the service names it
or names `users`, so every person has a home, as
[design-files.md](design-files.md#building-binding-and-mounting) ("A
user's home") states, and a board writes only the templates whose home
also runs programs. Nothing else holds a home: no app, no configured
domain, and not the whole tree, so no line widens the homes beyond
what the accepted design derives. The `packages` role leaves an app
only its package rule, so no line, named or general, can give an app
another package or a package tree whole, and no grantee but the system
domain holds one.

A line a role does not take is refused (`role_line`), naming the
service, the role and the line, and so is a home held without `write`
(`home_rights`) and a second service with `homes` (`two_homes`).
`own` is not written: the role decides the root.

### Rights

An interface declares its rights as names, and their default: `files`
declares `read`, `write` and `exec`, default `{read, write}`; `svc`, `media_raw` and
`media` declare `read` and `write`; a message interface's rights are its
operations, default all of them, and `net`'s are none. `ro`, `rw`, `rx`
and `rwx` are aliases for `{read}`, `{read, write}`, `{read, exec}` and
`{read, write, exec}`, as Fuchsia's `r*` and `rw*` are. Rights are one
concept, a set of names, in place of the code's three rights enums and
its separate `operations` field, and every narrowing is an intersection
of sets. At run time a
files entry's rights are the two independent bits of
[design-app-model.md](design-app-model.md#where-execution-is-allowed),
`write` and `exec`, each lowered on its own.

A line's rights are what it states, which must lie within the ceiling;
a line that states none takes the interface's default intersected with
the ceiling, which is never refused. So `grant system` of `login_keys`,
whose ceiling is `ro`, holds `ro`.

**Writing and running together.** Only a line of the `homes` service
may hold `write` and `exec` together: a person's own home, marked so
per template by a line naming it, or for every person by a `users`
line. The role takes no offer and no grantee but people's templates,
and only one service carries it, so no app holds a tree that both
writes and runs, and no other tree of a person does either. Every other
tree that runs is read-only: the image's, and an app's package.

### Roots

A grant's root is the whole tree or the grantee's own part, as its
service's role says. The server computes the part from the grantee's
identity as the mint states it, as the tree modules do today
(`erx_fs_grants:ruled/3`): `home`'s part for a person is that person's
home; `data`'s for an app is its directory among `apps/`.

A grant of the whole tree of a service with `parts`, or of a
`confined` service, goes only to a **trusted** grantee: the system
domain, and in a development build the session templates of the system
principal (decision D6). This is judged for each expanded grantee, so
`grant users rw` of `data` is refused in any manifest with a template of
another principal. For `data`, the one service with `parts`, the rule
is the accepted one: the code refuses root's template a whole-volume
`data` grant in a release manifest (`SourceGrants` `root:
:development`, `manifest.rb:640-641`), and property 19's tenth clause of
[design-packaging.md](design-packaging.md#the-builds-check) states it.
A release build's root session reaches its files through its home,
`/root`, which the `homes` role gives it in every build. D6 adds
`confined` services to the same rule and changes nothing for `data`.

### An app's package

Every app holds one grant of its own package, `rx`, by a fixed rule
(decision D3):

* **Source.** Admission records where it authenticated the package's
  header: the `system` tree for a package of the image, whose hash the
  manifest's `package` row pins, or the `packages` tree for an installed
  one, signed by a key the machine trusts
  ([design-packaging.md](design-packaging.md#where-a-package-lies)).
  The app's registry entry holds that one place, so the domain service
  plans exactly one package grant, of that service, and the session's
  code chooses neither. Both services have the `packages` role, so no
  line gives an app a second grant of either.
* **Rights.** `rx`, fixed by the rule; no line states them, so the
  service's ceiling, which bounds the system domain's lines, does not
  apply.
* **Root.** The grant is rooted at the package's file, `apps/NAME.app`
  of the `system` tree or `installed/NAME.app` of the `packages` tree,
  which the server computes from the app's principal name in the mint,
  as it computes `data`'s part. A grant rooted at a file attaches to
  that file, and every walk from it answers `enotdir`, so the grant
  reaches that file's bytes and nothing else: not another package, and
  not an upload in `new/`.
* **Mount.** `/app` is the verified image mount of
  [design-packaging.md](design-packaging.md#an-apps-session): `erx_app`
  mounts `{erofs, app}` at `/app` `rx`; `erx_ns`'s process opens the
  grant's root as a fid, checks it with `erx_verity` against the layout
  admission built from the authenticated header, and mounts the image
  with `erx_erofs`. The app's record names the service and no file
  (`{packages, []}` or `{system, []}`). Neither service is mounted in an
  app's session.
* **What the storage domain can do.** As today, and no more: withhold
  the file, or put back an older package of the same signer. A changed
  byte fails `erx_verity`'s check of its block, and a file of another
  name is out of the grant's reach.
* **Restart.** When the storage domain restarts, the grant is minted
  again, rooted at the same file because its part is computed from the
  same identity; the `/app` mount holds a fid of the ended grant, which
  answers `eio` (F10 of [design-files.md](design-files.md#invariants)),
  as the `installed/`-rooted grant's does today.

Two tree modules gain rooting at a file: `erx_f2fs`'s rules for
`packages` and the `system` tree's module, `erx_storage_system`, which
roots nothing today. Whether `erx_fs` serves a grant whose root is a
regular file needs no change is unverified; the first test below
settles it.

**A row's supplement file** takes the same rule (decision D3). A
configured domain or a session whose release the placement splits
([design-storage.md](design-storage.md#data-model)) holds one
**supplement grant**, of the `system` tree, by a fixed rule:

* **Root.** The row's supplement file, `domains/NAME.sup` for the
  configured domain NAME and `templates/NAME.sup` for a session of the
  template NAME, which the server computes from the row the mint
  states. The domain service writes that row from the domain it is
  creating, never from anything the grantee says, as it writes the
  principal from which the server computes an app's package; principals
  are shared by rows, so the row and not the principal names the file.
  The grant reaches that file's bytes and nothing else.
* **Rights.** `rx`, read-only, fixed by the rule as the package grant's
  are.
* **Name.** Its record's service is `system` and its installed name
  `{system, supplement}` ([design-system.md](design-system.md#facets-a-configured-domain-serves),
  "One operation per grant"), so it is a record of its own beside any
  other grant of the same service: an app's session of an image package
  holds both `system`, its package grant, and `{system, supplement}`, and
  each is looked up, minted again and ended by its own name. No line
  states it; the domain service plans it from the placement, and the
  boot order and the connection counts take it as they take a line
  ([What reads the relation](#what-reads-the-relation)).
* **Mount.** The runtime mounts it at `/supplement` with `{erofs, supplement}`,
  opening the grant's root with an empty path, and the layout comes
  from the supplement record the domain service sends
  ([design-storage.md](design-storage.md#data-model), "A split row's
  start").
* **What the storage domain can do, and restart.** As for the package
  grant: withhold the file, never change it unseen; when the storage
  domain restarts the grant is minted again at the same file, and the
  `/supplement` mount's fid answers `eio`, as `/app`'s does. A split row
  loads its modules at its start, so only a later read of a program or
  data file of its release meets that `eio`, which fails that read.

An app's session holds its template's supplement grant beside its package
grant, so it reads that one file of the system partition beyond its own
package: the code every app of the template runs, nothing secret and
never another app's package (D3).

### Parameters

A line states an interface's parameters by name, as a facet row does
today, each checked by its interface's checker (`checked_by`) against
its declared type, range and set bounds; an omitted parameter takes the
interface's default. The rules that narrow a parameter, or hold it to a
table, stay where they are:

| Interface | Parameter rule | Where it holds |
| --- | --- | --- |
| `ble` | an app's `services` are the line's set intersected with the app's sealed GATT services | `erx_domain_core:granted/4` at the session's plan |
| `net` | `sockets`, `buffers`, `ports`, `listen` within their bounds; a port below 1024 listed by one grant alone, to a configured domain | `net_grant` in the build; the grant at run time |
| `login` | `line`, operations and `logins` equal to the holder table's row for the grantee | `login_grant` and [design-login.md](design-login.md#who-holds-it) |
| `windows` | `windows`, `pixels` and the three flags within their bounds; the pixel areas property 18 sums | `windows_grant` and property 18 |

The relation adds no parameter and drops none. Parameters are not
facts of the grant program, because no rule there reads one: the
reader decodes each against its declaration, its kind and bounds
together, as `parameter_value` (`manifest.rb:3041`) does today, and
the checkers above stay in Ruby, since a Strata rule cannot call Ruby
and a parameter's value has its declaration's kind (an integer, an
identifier, a set, a device) where a Strata column holds one base
type. A line's parameters ride
beside it, keyed by its service and manifest line, and the build joins
them to the program's rows for that line.

### Limits

An interface declares the quantities its grants take, and a line states
one only to override it. A tree interface served through `erx_fs`
(`files`, `svc`, `media`, `media_raw`, `windows`) takes none once the file-request
admission of `docs/design-file-requests.md` (on master, "Admission")
bounds its clients by the owner's `file_records` and their own
reservations, with that design's frame, record, open and lock bounds
kept. A message interface takes `max_request` and `in_flight`, which its
facet enforces; `max_heap_size`, the heap its facet runs under, which
the system domain's reservation sums for each facet
([design-domains.md](design-domains.md#facets), "Memory") and which
the drive and SDIO proxies and the Ethernet link process bind for the
processes they start; and `queue`, defaulting to the machine's
`system_queue`. `reductions` and `period_ns` are deleted (decision
D4): they return with the scheduler's admission of facets that would
read them.

### One mint path, one record

Every fact of the relation that a domain incarnation holds has one
record in the mint core, keyed by the grantee's incarnation and the
grant's installed name, which is the service's name except where one
service grants one grantee more than once: a grant of `svc`, of a
drive, and a supplement grant, whose installed names
[design-system.md](design-system.md#facets-a-configured-domain-serves)
("One operation per grant") gives. Each record goes through one
lifecycle:

```text
idle --(grantee ready, server owner current)--> minting(tag) --> installed(owner, tag)
installed --(grantee ends)--> gone
installed --(server owner ends)--> idle --(owner's successor ready)--> minting(new tag)
minting --(refused)--> failed (logged; the namespace entry is absent)
```

The record names its server by its **owner**: a configured server's
domain incarnation, or, for a service the system domain serves, the
pid of the process that owns the service there (its supervisor), which
the domain service monitors. Every mint, local or remote, carries a tag
the record issues; a completion is taken only for the record's current
tag, and an owner's end moves its records to `idle` and drops their
tags. So a delayed completion from an owner that has been replaced
names a tag no record holds and is ignored, and a system-domain tree
service whose supervisor ends has its grants minted again when its
successor is ready, as a configured server's are. Only the delivery
differs by where the server runs: a configured server's grant by a mint
operation, the system domain's in the facets answer.

### What reads the relation

* **The namespace:** a session's entry for a tree is its installed
  record and the service's mount (or the line's `at`); `erx_ns` keeps
  no table of names.
* **`/svc` and inspection:** a scope covers a service when its
  grantee's record of the service is `installed`, as
  [design-service-namespace.md](design-service-namespace.md#who-reads-it)
  states, so coverage ends when the record leaves `installed`; that
  design's own steps remove the `served_by` lines and
  `scoped_machine_path/1`.
* **Connections:** the pairs are the relation's (server, grantee) pairs
  with neither side the system domain, over every line, not over what a
  session's plan selects at run time, plus `introduce` rows and lines
  and the supplement grants the placement plans
  ([An app's package](#an-apps-package), "A row's supplement file").
  A party's count is the sum of its partners' instances: the app
  template at the `apps` row's `max`, each image package once more for
  its own lines, as
  [design-app-model.md](design-app-model.md#the-offer-to-apps) counts
  it, and a person's template at its principal's domains quota; its
  quota is that count and one more for a predecessor still closing
  (`manifest.rb:3554-3561`). That count is each quota's floor, not its
  value: a limits record that states no `connections` takes the floor,
  and one that states a quota below it is refused; a quota above it is
  the room for what domains ask at run time (a creation,
  `erx_domain:introduce/2`, a carrier's request), which no line counts.
* **The app template's rows:** the `offer apps` lines; the boot view
  checks that the template holds no other row.

## The rules

The rules are one Datalog program, `tools/lib/erx/grants.dl`, in the
language of Strata (strata-datalog), a stratified Datalog engine in
Ruby that the tree carries at `tools/strata/`, pinned to one commit
of its repository, with an `ORIGIN.md` beside it that records the
repository, the commit and the SHA-256 of what was imported; the
manifest check loads it with `require` from there (decision D2). The
program is the rules' one implementation, and the notation below is
its language, specified by `tools/strata/LANGUAGE.md`: every relation
declares named, typed columns, a rule derives rows from rows, and
`forbid LABEL if BODY` states a constraint the rows must never meet.
No Ruby method restates a rule. The manifest check's grant module,
`tools/lib/erx/grants.rb`, does three things around the program: it
states the facts, it reads the rows the program derives, and it turns
the program's findings into the check's error.

### The program

```text
# Closed sets: a fact naming anything else is a Dangling finding.
relation verb(id: symbol).
verb(id: :grant).  verb(id: :offer).
relation party_kind(id: symbol).
party_kind(id: :system).  party_kind(id: :domain).
party_kind(id: :session). party_kind(id: :app).
relation role_kind(id: symbol).
role_kind(id: :parts).  role_kind(id: :homes).  role_kind(id: :packages).
relation build_kind(id: symbol).
build_kind(id: :development).  build_kind(id: :release).
relation root_kind(id: symbol).
root_kind(id: :whole).  root_kind(id: :own).

# A class is every party of one kind: users the people's templates,
# apps the app template and the image's packages.
relation class(id: string, kind: party_kind) lone per id.
class(id: "users", kind: :session).
class(id: "apps", kind: :app).

# The kinds each verb names, and the lines each role takes.
relation verb_takes(verb: verb, kind: party_kind).
verb_takes(verb: :grant, kind: :system).
verb_takes(verb: :grant, kind: :domain).
verb_takes(verb: :grant, kind: :session).
verb_takes(verb: :offer, kind: :app).
relation role_takes(role: role_kind, verb: verb, kind: party_kind).
role_takes(role: :homes, verb: :grant, kind: :session).
role_takes(role: :packages, verb: :grant, kind: :system).
role_takes(role: :parts, verb: v, kind: k) if verb_takes(verb: v, kind: k).

# Facts from the ABI (abi/services/*.txt).
relation interface(id: symbol, offered: 0..1) lone per id.   # offered: offered_to apps
relation interface_right(interface: interface, right: symbol).
relation default_right(interface: interface, right: symbol).

# Facts from the build and the manifest; each manifest fact carries its line.
relation build(kind: build_kind) one.
relation party(id: string, kind: party_kind, line: integer) lone per id.
relation trusted_template(id: party).          # the system principal's templates
relation service(id: string, server: party, interface: interface, line: integer)
  lone per id.
relation role(service: service, role: role_kind, line: integer) lone per service.
relation confined(service: service, line: integer) lone per service.
relation ceiling_right(service: service, right: symbol, line: integer).
relation mount(service: service, path: string, line: integer) lone per service.
relation written(service: service, line: integer, verb: verb, who: grantee)
  lone per (service, who), lone per (service, line).
relation written_states(service: service, line: integer).   # the line states rights
relation written_right(service: service, line: integer, right: symbol).

# Grantees: the parties and the classes.
relation grantee(id: string, kind: party_kind) lone per id.
grantee(id: p, kind: k) if party(id: p, kind: k).
grantee(id: c, kind: k) if class(id: c, kind: k).
relation member(who: party, of: grantee).
member(who: p, of: p) if party(id: p).
member(who: p, of: c) if class(id: c, kind: k), party(id: p, kind: k).

# The lines: those written, and the homes role's `grant users rw`, at the
# role's own line, unless a written line of the service names users.
relation line(service: service, line: integer, verb: verb, who: grantee).
line(service: s, line: l, verb: v, who: g) if written(service: s, line: l, verb: v, who: g).
line(service: s, line: l, verb: :grant, who: "users") if
  role(service: s, role: :homes, line: l), not written(service: s, who: "users").
relation implied(service: service, line: integer).
implied(service: s, line: l) if line(service: s, line: l), role(service: s, role: :homes, line: l).
relation stated(service: service, line: integer).
stated(service: s, line: l) if written_states(service: s, line: l).
stated(service: s, line: l) if implied(service: s, line: l).
relation line_right(service: service, line: integer, right: symbol).
line_right(service: s, line: l, right: x) if written_right(service: s, line: l, right: x).
line_right(service: s, line: l, right: :read) if implied(service: s, line: l).
line_right(service: s, line: l, right: :write) if implied(service: s, line: l).

# Precedence: one line per grantee and service, its own, else its class's.
relation named(who: party, service: service).
named(who: g, service: s) if line(service: s, who: g), party(id: g).
relation applies(who: party, service: service, line: integer).
applies(who: g, service: s, line: l) if line(service: s, line: l, who: g), party(id: g).
applies(who: g, service: s, line: l) if
  line(service: s, line: l, who: c), class(id: c), member(who: g, of: c),
  not named(who: g, service: s).

# Rights: a stated set within the ceiling, else the default within it.
# The ceiling is the service's `rights`, else the interface's default,
# else, for homes, every right of the interface.
relation has_ceiling(service: service).
has_ceiling(service: s) if ceiling_right(service: s).
relation ceiling(service: service, right: symbol).
ceiling(service: s, right: x) if ceiling_right(service: s, right: x).
ceiling(service: s, right: x) if
  service(id: s, interface: i), default_right(interface: i, right: x),
  not has_ceiling(service: s), not role(service: s, role: :homes).
ceiling(service: s, right: x) if
  role(service: s, role: :homes), service(id: s, interface: i),
  interface_right(interface: i, right: x), not has_ceiling(service: s).
relation rights(service: service, line: integer, right: symbol).
rights(service: s, line: l, right: x) if line_right(service: s, line: l, right: x).
rights(service: s, line: l, right: x) if
  line(service: s, line: l), service(id: s, interface: i),
  default_right(interface: i, right: x), ceiling(service: s, right: x),
  not stated(service: s, line: l).

# Roots, as the role says.
relation own_root(service: service, line: integer).
own_root(service: s, line: l) if line(service: s, line: l), role(service: s, role: :homes).
own_root(service: s, line: l) if line(service: s, line: l, verb: :offer), role(service: s, role: :parts).
relation root(service: service, line: integer, root: root_kind).
root(service: s, line: l, root: :own) if own_root(service: s, line: l).
root(service: s, line: l, root: :whole) if line(service: s, line: l), not own_root(service: s, line: l).

# What the build packs: a grant line held outright, an offer held on request.
# A holding's rights are rights/3 of its line.
relation holds(who: party, service: service, line: integer, root: root_kind).
holds(who: g, service: s, line: l, root: r) if
  applies(who: g, service: s, line: l), line(service: s, line: l, verb: :grant),
  root(service: s, line: l, root: r).
relation offered(who: party, service: service, line: integer, root: root_kind).
offered(who: a, service: s, line: l, root: r) if
  applies(who: a, service: s, line: l), line(service: s, line: l, verb: :offer),
  root(service: s, line: l, root: r).

# Trust (decision D6).
relation trusted(who: party).
trusted(who: "system") if party(id: "system").
trusted(who: t) if trusted_template(id: t), build(kind: :development).
relation restricted(service: service).
restricted(service: s) if role(service: s, role: :parts).
restricted(service: s) if confined(service: s).

# Refusals. Each begins with a fact that carries a manifest line.
forbid wrong_verb if
  written(service: s, line: l, verb: v, who: g), grantee(id: g, kind: k),
  not verb_takes(verb: v, kind: k).
forbid role_line if
  written(service: s, line: l, verb: v, who: g), role(service: s, role: r),
  grantee(id: g, kind: k), not role_takes(role: r, verb: v, kind: k).
forbid home_rights if
  line(service: s, line: l), role(service: s, role: :homes),
  not rights(service: s, line: l, right: :write).
forbid two_homes if
  role(service: a, role: :homes), role(service: b, role: :homes), a < b.
# Every offer, to apps or to one package, needs its interface's mark.
forbid unscoped if
  line(service: s, line: l, verb: :offer), root(service: s, line: l, root: :whole),
  service(id: s, interface: i), interface(id: i, offered: 0).
forbid untrusted if
  applies(who: g, service: s, line: l), root(service: s, line: l, root: :whole),
  restricted(service: s), not trusted(who: g).
forbid above_ceiling if
  line_right(service: s, line: l, right: x), not ceiling(service: s, right: x).
forbid ceiling_outside if
  ceiling_right(service: s, right: x), service(id: s, interface: i),
  not interface_right(interface: i, right: x).
forbid write_and_exec if
  rights(service: s, line: l, right: :write), rights(service: s, line: l, right: :exec),
  not role(service: s, role: :homes).
forbid mount_clash if
  mount(service: a, path: p), mount(service: b, path: p), a < b.
```

The program has no recursion, so each relation a rule negates (`named`,
`has_ceiling`, `stated`, `own_root`, `trusted` and facts) is complete
before that rule runs, and Strata stratifies it; the constraints are
judged on the finished rows. Two refusals need no constraint, because a
declaration states them and Strata checks every declaration: a grantee
written twice on one service is a `Duplicate` finding of `written`'s
`lone per (service, who)`, and a grantee no record declares (`@app.N`
with no `app N` row, an unknown domain or template) is a `Dangling`
finding of `written`'s `who` column.

### The facts

The grant module states, for one board and build:

* from the ABI's interfaces: `interface`, `interface_right` and
  `default_right`, with `offered` set for an interface marked `offered_to
  apps`;
* from the manifest: a `party` for `system`, each domain, each session
  template, the app template and each `app` row's package;
  `trusted_template` for the system principal's templates; for each
  service row its `service`, `role`, `confined`, `ceiling_right` and
  `mount` facts, and for each line its `written`, `written_states` and
  `written_right` facts; and `build` from the build kind.

Strata has no compound value, so a set is rows: a line's rights are one
`written_right` row for each right, and an alias such as `rw` becomes
two. Each column holds one base type, so a name from the manifest is a
string and a name the ABI declares, a right or an interface, a symbol.
Every fact from the manifest carries the number of its line in the
manifest source the check reads (`config/manifest`), because Strata
locates a finding in the program, not in the facts; that line is also
the key of a grant line within its service. The manifest is ASCII, as
its reader requires (`abi_source.rb:49`), and Strata takes only UTF-8
strings, so the module re-tags each name the reader returns as UTF-8,
which changes no byte.

### Reading the rows

The build packs `holds` and `offered`, each row with the `rights` of its
line and the parameters the reader decoded for that line, keyed by
service and line ([Parameters](#parameters)); `applies` gives the
connection pairs of [What reads the relation](#what-reads-the-relation).
The build record lists the same rows by grantee.

### Findings

The program's check returns findings, never an exception. The grant
module turns them into one typed error, `Erx::Manifest::Refused`, an
`Erx::Error` that carries every finding as its label, its manifest line
and its message, and prints one finding a line, as
`config/manifest:LINE: message`. A constraint's message is the
[Refusals](#refusals-and-error-results) table's text for its label,
filled from the finding's bindings, and its line is the `line` column
of the finding's first row: every constraint above begins with a fact
that carries one. A `Duplicate` or `Dangling` finding is a declaration
the manifest broke (a grantee written twice, a service given two roles,
a name no record declares); its rows are manifest facts, so it names
their lines, with the table's text for `written` and otherwise "LINE
names VALUE, which the manifest does not declare" or "LINE and LINE
state one FIELD twice". A `Misfit`, `Missing` or `Failure` finding can
come only from facts the module stated wrongly, never from a manifest;
it raises `Erx::Error` with Strata's own printing of the finding, which
names the program's line.

### The start of an app

Two things happen at an app's start, in the system domain, where no
Ruby runs, and they are not part of the program. The session's plan in
`erx_domain_core` holds an offer the build packed for the app when the
app requests the service (it `needs` it, or declares GATT services for
`ble`) and the machine does not deny it, and narrows the `ble` line's
`services` to the app's sealed GATT services. The fixed rules hold as
their own designs state ([Grantees and classes](#grantees-and-classes)):
`code_objects` by the domain service's policy, the app's own package by
admission's place. Neither reads a line beyond the packed offers, so
the program and the plan state no rule twice.

## How each requirement follows

* **One statement (1).** A service's lines are its complete list of
  holders, beside the fixed rules every board shares; the build
  record lists the expanded relation by grantee for the reader who wants
  the other view.
* **Allow-list (2).** Every fact comes from a line or a named fixed
  rule; there is no wildcard and no default route. A new service has no
  holder until a line names one; a new interface is offered to no app
  until its ABI file marks it.
* **Configuration only narrows (3).** An app takes a line only through
  `offer` (`wrong_verb`), which the build packs as an offer and the
  start's plan holds only when the app requests it and is not denied
  it ([The start of an app](#the-start-of-an-app)); the plan holds a
  subset of the packed offers, so no request or setting adds one. The
  fixed rules name `code_objects` and the app's
  own package, which are not services a setting names. Grant and offer
  lines exist only in the boot image's manifest; nothing on a data
  partition can add one.
* **Rights only shrink (4).** A line's rights lie within the ceiling,
  which lies within the interface's; an omitted right takes the default
  within the ceiling; the namespace entry and every open narrow further,
  bit by bit. Exactly one line applies to a grantee and a
  service, so no rule takes a union.
* **Writing and running (5).** Only a line of the one `homes` service
  holds both, and that role takes no app and no grantee but people's
  templates.
* **Paths (6).** A namespace entry exists only for an `installed`
  record; the mount says where it appears, never what it reaches, and
  the resolver maps a path to the held grant as
  [design-files.md](design-files.md) states.
* **Apps scoped (7).** An offer, to every app or to one package, is
  refused unless its interface is marked `offered_to apps` or its
  service has the `parts` role, which roots it at the app's own part
  (`unscoped`, decision D8). The mark is the one allow-list of what an
  app can hold; nothing else lists interfaces apps may or may not
  take. It stands on an interface whose server scopes each grant to
  its holder (`net`, `windows`, `ble`, `inspect`); on `media_raw`,
  every drive's sectors, which no app owns and the raw-sectors
  decision gives whole; and on `clock` and `login`, for the board's
  own packages' lines, `ntpd`'s `sample` and `bleuart`'s `root_line`,
  where `login_grant`'s holder table refuses a `login` line to every
  grantee but `bleuart` (O1). The interfaces that would give an app
  the machine carry no mark, among them `media`, whose tree holds each
  drive's `ctl`, `start`, `machine`, `dev`, `install` and `code`, so no
  line, named or general, offers them. Every whole-tree grant of a `parts`
  or `confined` service is judged by `untrusted` too. With D3, every
  tree an app holds is its own part, `media_raw` apart, and the data
  service needs no exception.
* **Image packages (8).** The precedence rule, under which a named
  line replaces the general one and meets the same rules.
* **Parameters (9).** [Parameters](#parameters).
* **One record (10).** [One mint path, one record](#one-mint-path-one-record).
* **Limits (11).** Each interface takes only the quantities something
  enforces.
* **Derived (12).** Mounts, connection quotas and the template's rows
  are read from the relation.

### The "by construction" list

Of CLAUDE.md's list, five entries concern grants; this design keeps
each, as follows.

| Entry | How it holds |
| --- | --- |
| Authority is an allow-list ("Checks stay few") | every fact comes from a line or a named fixed rule; a grantee or service no line names holds nothing |
| Configuration only narrows | the verb is the grantee's kind, so every app line is an offer, and an offer is held only on request and without denial; settings name services only in `deny` |
| A program starts or maps a file as code only as a sealed copy, through an entry that allows execution; a files grant allows execution only where the manifest marks it; writes and runs together only as a marked home, never for an app | `exec` is a right a line or the package rule states; `write` with `exec` only on a line of the one `homes` service, whose role takes only people's templates; the handler's check of the entry is unchanged (AM2) |
| A path never reaches a server the domain does not hold | an entry exists only for an installed record; `mount` places, never grants |
| Rights only shrink | ceiling within interface, line within ceiling, entry within grant; one line per grantee and service, never a union |

The others (capabilities, budgets, mappings, copy-on-write, pids, the
atom table, JIT, spaces, origins, group leaders, the generated ABI)
concern the kernel, the runtimes and the message funnel, which this
design does not touch; the packed manifest stays generated from
`abi/manifest.txt`.

## Refusals and error results

Every refusal of the rules is a constraint of the grant program, or a
declaration Strata checks, and the manifest check raises it as
`Erx::Manifest::Refused`, naming the service and the manifest line
([Findings](#findings)):

| Refusal | Judged by | Message |
| --- | --- | --- |
| `wrong_verb` | constraint | "service NAME's LINE: grant names WHO, which is an app; use offer" or "...: offer names WHO, which is not an app; use grant" |
| a grantee written twice | `written`'s `lone per (service, who)`, a `Duplicate` | "service NAME names WHO twice, at LINE and LINE" |
| an unknown grantee | `written`'s `who` column, a `Dangling` | "service NAME's LINE names WHO, which no record of the manifest declares" (`@app.N` with no `app N` row among them) |
| `role_line` | constraint | "service NAME has role ROLE, which takes no `VERB WHO` (LINE)" |
| `home_rights` | constraint | "service NAME's LINE holds a home without write; a home is held rw or rwx" |
| `two_homes` | constraint | "services NAME and OTHER both have role homes" |
| `unscoped` | constraint | "service NAME's LINE offers WHO its whole tree, but its interface I is not offered to apps and the service has no parts for apps" |
| `untrusted` | constraint | "service NAME's whole tree goes only to the system domain, or in a development build to the system principal's templates, not to WHO (from LINE)" |
| `above_ceiling` | constraint | "service NAME's LINE states right X beyond the service's rights" |
| `ceiling_outside` | constraint | "service NAME's rights name X, which its interface I does not declare" |
| `write_and_exec` | constraint | "service NAME's LINE holds write and exec, which only the homes service's lines may" |
| `mount_clash` | constraint | "service NAME mounts at PATH, which service OTHER already mounts" |

Each has one sample manifest that breaks only it: the check of the
sample gives exactly one finding, with that label, at the sample's
line ([Tests](#tests)).

A line's parameters and quantities are values the reader decodes
against the interface's declarations, not rules over lines, so the
reader and the interface checkers refuse them, in Ruby, with the
check's existing `Erx::Manifest::Invalid`:

| Refusal | Message |
| --- | --- |
| a parameter | the reader's refusal of a value outside its declaration, or the interface's checker's, as today |
| unknown quantity | "service NAME's LINE states QUANTITY, which interface I takes no such quantity" (a tree interface takes none) |
| restated quantity | as today, for every interface |

At run time nothing new is refused: a mint that fails leaves the
record `failed` and logged and the namespace entry absent, so an open
answers `enoent`; an own part the server cannot root is the server's
refusal (`{error, einval}`), as today. A package file that fails its
check fails the `/app` mount, which ends the session with the reason,
as today.

## Concurrency and failure

The relation is computed once, by the build; the run time holds its
expansion in the packed manifest and changes no line of it. An app's
held set is computed once at its session's start from the packed lines,
the sealed declaration and the settings read at that start; a setting
changed later takes effect at the next start, as every setting does
([design-app-model.md](design-app-model.md#the-machines-settings)). A
settings file that cannot be read gives the published default, as
[design-apps.md](design-apps.md#the-start-table) states.

The mint core's record is the one place a grant's state changes, on
the domain service's process alone. What can interleave is a completion
with the end of the side it came from: a grantee that ends removes its
records, so a later completion finds none; a server owner that ends
moves its records to `idle` and drops their tags, so a completion from
it, or from a mint it started, is ignored; a server that ends while
minting leaves the record `idle` for its successor. The mint core's
exhaustive exploration gains the owner end and the delayed completion
for a system-domain service, with the invariant that no record is
`installed` under an owner that has ended.

## What each operation costs

| Operation | Cost | Least possible |
| --- | --- | --- |
| Build: expanding classes and checking | one Strata evaluation of the program per board and build, each class expanded once; in the evaluation, 6.6 ms (`raspi4b`) and 7.8 ms (`qemu-virt`) to state the facts and check them, and 11.3 ms to load the program once (arm64 macOS host, Ruby 4.0.9, strata-datalog `ca3bf784`; `~/erxos-scratch/strata-eval/compare.log`) | the same |
| A session's start | one mint per held grant, as today; the held set from packed lines with no round trip | the same |
| A mount | the service's packed mount string, read once per mount | the same |
| `/app` | one open of the grant's root, then the verified mount as today; no walk | the same |
| Coverage of a scoped read | one lookup in the records the inspector already resolves | the same |

No operation gains a copy, a round trip or a device read; the packed
facet record loses the `name` label and two quantities. The counting
test is in the mint core's suite: an app session with `needs [data,
net]` mints exactly four grants (its package, `data` own, `net` and
`code_objects`) and no other, and fails above four.

## Before and after

### Concepts a maintainer must understand

| Concept | Before | After |
| --- | --- | --- |
| Ways to state a holder | facet row; `WELL_KNOWN` derived row; `SourceGrants`; apps row `services` and `gatt`; `offered_to apps` and the data exception; `packages_facet`/`system_facet`; `code_objects_row/0`; app-tree and drive-window rules | `grant` and `offer` lines; the fixed rules (`code_objects`, the package, app trees, drive windows) |
| Grantee kinds | 3 packed, 6 derived kinds | 4 parties, 2 flat classes, one precedence rule |
| Rights | 3 enums, `operations`, `files_tree`, `SourceGrants.read_only` | one set of names per interface with a default, a service ceiling, three roles that fix each root, one write-and-exec rule |
| Parameters | per facet row, checked per interface | the same, on the line |
| Per-grant quantities | 6, two binding nothing, five binding nothing on trees | 0 for trees, 3 for messages |
| Name tables | 11 hex constants, `erx_ns:place/1`, `packages_place/0` | the service row's `mount`; the server's own tree names; admission's two package trees |
| Records | one per rowed grant; system-domain trees not re-granted; the server named by domain alone | one per grant, one lifecycle; the server named by its owner |
| Connection quotas | written by hand, checked against the count | the count is the floor: taken where a record states none, checked where one states more |
| Where the rules are | Ruby methods and property clauses across `manifest.rb` | one Strata program, `tools/lib/erx/grants.dl`, each refusal a labelled constraint or declaration |

### Places one new grant touches

| Change | Before | After |
| --- | --- | --- |
| An existing service to an existing party | a facet row; both parties' `connections` when the pair is new; `erx_ns:place/1` for a tree to mount | one line |
| A new state store of one domain | service row; hex constant; `WELL_KNOWN` entry, perhaps a new grantee kind; storage's name table; `erx_ns:place/1`; quotas; a property-19 clause and its seed | a service row with `mount` and one line; storage's name table |
| A service offered to apps | apps row `services`, and the interface's mark | `offer apps` on the service, and the interface's mark |
| An exact grant to an image package | (designed) a facet row to `@app.N` | an `offer @app.N` line, on an interface the mark allows |

### Obligations removed

* Keep `WELL_KNOWN`, its grantee kinds, the hex constants, the packed
  apps fields and the C check of them in step.
* Write a property-19 clause and its seeded violation for each derived
  holder rule.
* Raise two `connections` quotas for each new pair, where neither
  states room beyond the count.
* Restate the files interface's quantities on every files row.
* Keep `erx_ns:place/1` in step with the services sessions mount.

### Obligations retained

These look like wins and are not:

* The app-tree and drive-window grants keep their own rules and already
  have mint-core records; they move into the relation's vocabulary
  only.
* `served_by` and `scoped_machine_path/1` go by the steps of
  [plan.md](plan.md#order-of-work-service-namespace),
  not by this design.
* Each server roots a grant at its part (`subtree/3`), and the storage
  domain keeps its table from service name to directory.
* `system_facet/4` keeps one clause per service the system domain
  serves: it picks callbacks, which is dispatch, not policy.
* Each interface's parameter checker and the GATT intersection stay.
* Admission and `erx_ns` name `packages` and `system` as the two trees a
  package lies in.
* The connection count of property 20 is the same computation; it
  fills a quota where none is stated and checks a stated one, as it
  does today.

### Obligations added

* An interface declares its rights and their default; a service may
  state a ceiling.
* The grant rules are a Strata program: a second language in the
  manifest check, read by its specification, `tools/strata/LANGUAGE.md`.
  The grant module states each line as facts carrying its manifest
  line, and maps each finding's label to its message; each constraint
  keeps its one sample.
* The program ties each verb to its grantee kind and refuses a grantee
  written twice.
* The build expands two classes and applies the precedence rule, and
  judges `untrusted` on each expanded grantee.
* Rights defaults: an omitted right is the default within the ceiling,
  an explicit one is checked against it.
* The write-and-exec rule, which keeps executable homes.
* Three roles, `parts`, `homes` and `packages`, each fixing the lines a
  service takes and their root, and `homes`' implied `users` line; `confined`
  where a service has no parts, and `trusted` per build kind (D6).
* `mount` and `at`, and the mount-clash refusal.
* The package rule (D3): admission's place selects the service, and two
  tree modules root a grant at a file.
* The mint record names its server's owner and tags local mints; the
  domain service monitors each local owner.

## Tests

Each test names the seeded fault that proves it ran. Host tests are in
`test/host/`; the mint core's are run by `erx_domain_test.rb`. Tests the
accepted designs already name are kept and listed where they guard a
property this design restates.

| Test | Passing case | Seeded fault that fails it |
| --- | --- | --- |
| `manifest_grants_test`: samples | a clean base manifest gives no finding; for each constraint and refusing declaration of [Refusals](#refusals-and-error-results), its one sample (the base with one edit) gives exactly one finding, with that label, raised as `Erx::Manifest::Refused` at the edited line | the constraint deleted from the program, or the `lone` clause from `written`: its sample packs; a sample breaking two rules: the count of findings fails |
| `manifest_grants_test`: lines | the `wrong_verb` sample's error reads `config/manifest:N:` with N the written line, and the homes role's implied line names the `homes` field's line | the error located from the finding's place in the program instead of its row's `line` column: it names `grants.dl` |
| `manifest_domains_test`: verbs | `grant apps rw` of `data` and `offer @session.system` of `net` are refused `wrong_verb` naming the line | `wrong_verb` deleted from the program: the `grant apps` sample packs |
| `erx_app_admit_test`: request and deny | an app with no `needs` holds no `data` and no `net`; with `needs [data]` it holds `data` own and not `net`; with `deny="data"` neither; `gatt` alone gives `ble` (AM1's property test over generated offers, needs, `gatt` and denials is kept) | `deny` ignored; `gatt` not implying `ble`; a plan holding every offer |
| `erx_app_admit_test`: GATT | an app with GATT `[hrs]` offered `ble` `services [hrs, bas]` holds `services [hrs]` | the intersection removed from `granted/4` |
| `erx_app_admit_test`: empty rights | an app with `needs [net]` holds `net`, whose grant has no operations, with the line's `sockets` | a grant with an empty rights set dropped as holding nothing |
| `manifest_domains_test`: image packages | `ntpd` holds `net` with `sockets 2` and no other parameter of `offer apps`; `kiosk`, another image package, holds `sockets 64`; `offer @app.ntpd sample` of `clock`, whose interface carries the mark, is accepted | the parameters of both lines merged: `ntpd` holds `sockets 64` |
| `manifest_domains_test`: named offers | `offer @app.kiosk` of `start`, of `machine`, of `dev` and of `media` are each refused `unscoped` naming the line, as `offer apps` of each is; `offer @app.kiosk` of `data` is accepted and rooted at `kiosk`'s own directory | `unscoped` judged on general lines alone (its `line` fact narrowed to `who: "apps"`): the named offer of `start` packs |
| `manifest_domains_test`: login holders | `offer @app.bleuart root_line line tty_line logins 1` of `login` accepted; the same to `@app.other` refused by `login_grant` | the holder table keyed by name alone (design-login's own seed, kept) |
| `manifest_domains_test`: twice | two lines naming `@session.system` on one service refused; `grant users rw` with `grant @session.system rwx` of `home` accepted, and the system template holds `rwx`, every other person `rw` | precedence by line order: the `users` line applies to the system template |
| `manifest_domains_test`: untrusted | in a development manifest with templates of principals `system` and `alice`, `grant users rw` of `data` refused naming `@session.alice`; with only the system principal's templates, accepted; in a release manifest, refused; `grant @session.system rw` of `data` accepted in a development manifest and refused `untrusted` in a release manifest, as the code refuses it today, while that template's home stays held in both | `untrusted` judged on the written class; `trusted` ignoring the principal; `development` dropped from `trusted` |
| `manifest_domains_test`: roles | a manifest whose `home` has no line gives every person's template its own home `rw`; `grant @session.alice rwx` of `home` accepted and rooted at alice's home; `grant system rw`, `grant @domain.wifi rw` and `offer apps` of `home`, `offer @app.ntpd rx` and `grant @session.system ro` of `system`, and a second service with `homes`, each refused (`role_line`, or `two_homes` for the last) naming the line | `role_line` deleted from the program: the `offer @app.ntpd rx` sample packs a second, whole-tree grant of `system` beside the package rule's; the implied `users` line dropped: the first sample leaves every person without a home |
| `manifest_domains_test`: defaults | `grant system` of `login_keys` (`rights ro`) holds `ro`; `grant system rw` of it refused `above_ceiling`; on a `media` service whose ceiling is `rw`, `grant @session.system` holds `rw` | an omitted right taking the interface default without the ceiling: the first sample is refused |
| `manifest_domains_test`: write and exec | `grant @session.system rwx` of `home` accepted; a service `scratch` with role `parts`, or with no role, granting `@session.system rwx` refused `write_and_exec`, and so is `grant system rwx` of `packages` | the exception keyed to the grantee being a person's template instead of to the `homes` role: the `scratch` sample passes |
| AM2 and AM3's tests, kept | a file a person wrote runs from a home marked `rwx`, not from `/tmp` or a `noexec` bind of it; a native app's program cannot start or map a file it wrote to `/data` (QEMU) | AM2's seeds: a check that ignores the entry, one that ignores the mode, a lowering that takes either side's bit |
| `erx_fs` host test: a file root | a grant of `packages` for app `hello` reads `installed/hello.app`; a walk to any name from its root, `other.app` and `..` included, answers `enotdir` | the rule rooting at `installed/`: the walk to `other.app` succeeds |
| `erx_storage_system` host test: supplement grants | an app session of the image package `hello` holds `system`, rooted at `apps/hello.app`, and `{system, supplement}`, rooted at the app template's supplement file, as two records; each reads its own file, a walk from either root answers `enotdir`, and ending one record leaves the other installed | the supplement grant keyed by its service alone: the second mint replaces the first record, and the package grant reads the supplement file |
| `erx_ns_test`: package bytes | a package file one of whose blocks is changed after admission fails the `/app` mount with `erx_verity`'s diagnostic | the block check skipped |
| `erx_app_admit_test`: package source | an image package plans a `system` grant and an installed one a `packages` grant; a record naming a file does not change the grant's root | the plan taking the place from the record's names |
| `manifest_domains_test`: quantities | a `files` line stating `in_flight` refused; a `net` line stating its default refused | the tree-interface rule removed |
| `abi_schema_test` | an interface whose default rights lie outside its declared rights is refused | the reader's subset check removed |
| `manifest_check_test`: connections | a limits record stating no `connections` takes property 20's count, with `max` app instances, each image package once more and one predecessor; one stating more keeps it; one stating less is refused | image packages not counted once more; the floor dropped: the record stating less packs |
| the lines' comparison ([plan.md](plan.md#order-of-work-grants), step 4) | each board's expanded relation, normalized as (grantee, service, rights, root, parameters) sets, equals the parent commit's | a swapped grantee |
| `erx_ns_test`: mounts | a session holding `bt_state` mounts it at the row's path; `~` gives `/root` for root | `place/1` by name restored: a renamed mount fails |
| `erx_domain_test`: local restart | a system-domain tree service's supervisor ends; its grants go `idle`, the scoped reader no longer covers it, and they are installed again under the successor; the old owner's delayed completion is ignored | the re-mint skipped; the tag check removed: the late completion installs under the ended owner; the owner's end leaving records `installed`: coverage stays |
| `erx_domain_test`: count | an app session with `needs [data, net]` mints exactly four grants | `code_objects` minted twice |

## Alternatives considered

* **Grants as top-level records grouped by grantee**, as Plan 9's
  namespace files and Fuchsia's `use` are written. Each grantee's view
  is then one place, but a service's allow-list is spread over the
  file, and every security rule here is a rule about a service's
  holders. The build record gives the per-grantee view for reading.
* **One verb, with the request condition derived from the grantee's
  kind.** As safe, but a reader of `grant apps` must remember that it
  is conditional; two verbs say it where it is written, in the app
  model's own word.
* **A class of the holders of another service, `holders(S)`**, so that
  `wifi_etc` follows `wifi`'s administrators. Its one consumer is that
  pair; it makes the relation recursive, needs every restriction and
  duplicate check re-run on its expansion, and cannot carry an app's
  request and denial through the chain. Named lines say the same for
  the boards that exist (D5).
* **Duplicate lines merged, or refused when they meet only after
  expansion.** Merging is a union of rights. Refusing expanded overlaps
  forbids the image package's exact lines and per-template marks, which
  the precedence rule gives in one sentence.
* **The reviews' `reach` at the service** (one root kind per service).
  `data` needs the system domain's whole grant beside the apps' own
  ones, so the root is a column of the line and the service says only
  which parts its tree has.
* **`home exec` as a field of the session row**, as
  [design-app-model.md](design-app-model.md#where-execution-is-allowed)
  writes it. The behaviour is the same; a line on the home service
  keeps the statement of who holds the home, and with what rights, in
  one place, and the precedence rule gives the per-template choice.
* **Keeping the app template's `rx` grants of `installed/` and the whole
  `system` tree** (the alternative to D3). The scope rule then needs a
  third case, a read-only service every app may hold whole, and every
  app reads every other app's package.
* **Keeping `ServerOf` and `HolderDomain`** (the alternative to D5). The
  build would keep proving that `bt_state`'s holder is the Bluetooth
  domain whatever its name, at the cost of two grantee kinds for four
  development stores, three of which the vault's state slots replace.
* **The rules as notation, implemented by a Ruby grant module.** One
  language in the manifest check, but the rules are then stated twice,
  as the design's notation and as Ruby methods, and each refusal is a
  method with no engine to say it is the only route to its finding.
* **Datalog in the system domain**, for the start's narrowing too. An
  engine in the trusted base, and Ruby or a second engine on the
  target, for one intersection and one subtraction the session's plan
  already makes.

## What the code changes

Each row is a behaviour of the code that this design changes, with the
decision that carries it. The owning documents state the design's side.

| Change | What the code does today | Decision |
| --- | --- | --- |
| An app reads only its own package, not every installed package and the whole `system` tree | the app template holds `rx` of `installed/` and of the whole `system` tree (`manifest.rb:621-631`) | D3 |
| Only the system domain holds `packages` or `system` by a line | `WELL_KNOWN`'s `packages_service` takes a source row of any grantee (`manifest.rb:621-624`); no board writes one | D3 |
| `reductions` and `period_ns` leave the interfaces, the rows and the packed facet record | every facet record packs them, and they bind no grant (`erx_fs_grants.erl:39-40`) | D4 |
| `wifi_etc`'s administrators are named in its lines | the build derives its rows from the holders of `wifi`, with no more rights than theirs (`GranteesOf`) | D5 |
| `bt_state`'s holder is named; `ssh_state`'s and `wifi_state`'s by line | `bt_state`'s holder is the server of `ble` whatever its name (`ServerOf`), the others the domains named `ssh` and `wifi` (`HolderDomain`) | D5 |
| In a release build no session template holds `login_keys` | root's template may hold it in any build (`SourceGrants` `root: :always`) | D6 |
| `media_raw` is an interface of its own, offered to apps; any template, and any app by offer, may hold it in any build | `media_raw` is a service of the `media` interface; only root's template may hold it (`SourceGrants`); an `apps` row may name no service of the `media` interface | the raw-sectors decision of [design.md](design.md#decisions) |
| Every offer to apps, general or naming one package, needs its interface's `offered_to apps` mark or its service's `parts` role, so none reaches `media`, `start`, `machine` or `dev`; `clock` and `login` carry the mark for `ntpd`'s and `bleuart`'s lines | the mark bounds the apps row's `services` alone (`offered_to_apps?`, `manifest.rb:2276-2289`); an image package's own rows are designed and no board has one | D8 |
| The general offer to apps may state rights and any parameter of its interface, as `offer apps sockets 64` does | the `apps` row offers each service at its interface's defaults and states only the GATT services | D7 |
| The executable home is a line of the home service; the behaviour, per template, is the one AM3 designs | AM3's mark is designed and not built | D1 |
| A system-domain tree service's grants are minted again after its supervisor restarts | they end for good (`erx_domain_srv.erl:1499-1500`) | D1 |

Kept, and tested above: executable homes (AM2, AM3), and only homes,
since only the one `homes` service writes and runs; every person's home
and nothing else of the homes (no line grants a home's whole tree, an
app or a configured domain); no line names the `system` tree but the
system domain's; an image package's exact lines replacing the general
offer, and the login holder table; the GATT intersection and every
parameter check.

## Decisions

D1 to D8 are taken; O1, under [Open decisions](#open-decisions), is
open.

* **D1. The model and the manifest format: taken.** Grant and offer
  lines in the service row, the verb tied to the grantee's kind, two
  flat classes with a named party taking precedence, the three roles,
  `confined`, the rights ceiling and defaults, `mount`, the executable
  home as a line, and the restart contract. Reason: who may hold a
  service is then stated once, at the service, in place of six forms
  kept in step, and every step of
  [plan.md's order of work](plan.md#order-of-work-grants) depends on it.
* **D2. The rules are a Strata program.** The build evaluates the grant
  rules with Strata (strata-datalog, MIT), a stratified Datalog engine
  in Ruby that the tree carries at `tools/strata/`, pinned to one
  commit and recorded in its `ORIGIN.md`, and that the manifest check
  loads with `require`; the program `tools/lib/erx/grants.dl` is
  the rules' one implementation, and no Ruby method restates a rule.
  The start's narrowing of an app's offers stays the plan
  `erx_domain_core` makes in the system domain, where no Ruby runs.
  Reason: the rules are relations over lines, classes and roles, which
  Datalog states as they are meant; every refusal becomes a labelled
  constraint or declaration with one sample that breaks only it, as
  the spec discipline of CLAUDE.md asks; and the evaluation
  (`~/erxos-scratch/strata-eval/`: `grants.dl`, `adapter.rb`,
  `compare.log`) derived both boards' grants, compared as grantee,
  service, root and rights, as today's check does, apart from D3's
  intended change, in 6.6 to 7.8 ms a board; the step that writes
  `grants.dl` ([plan.md](plan.md#order-of-work-grants), step 3) carries
  the comparison to parameters. What it
  costs: a second language in the manifest check, beside the Ruby that
  keeps the sums, budgets and parameter checkers; and a module that
  states the facts in the engine's terms. Strata has no compound value,
  so a line's rights are rows; a column holds one base type, so
  parameters stay outside the program; a rule cannot call Ruby, so a
  checker's logic beyond its declared bounds stays in Ruby; a finding
  is located in the program, so every fact carries its manifest line;
  and Strata takes only UTF-8 strings, so each name the reader returns
  is re-tagged. Strata is carried in the tree although only the build
  uses it, unmodified: an accepted exception to CLAUDE.md's rule that
  tools and test oracles stay out of the tree, which the dependency
  table of [design.md](design.md) states in Strata's row. Upstream is
  not tracked, so a fix to Strata is erXos's, as for the other
  imported code.
* **D3. An app's package grant is rooted at its own package file, and
  a supplement grant at its row's supplement file.** An app reads no other
  app's package, and nothing else of the system partition but its
  template's supplement file, read-only, where the placement of
  [design-storage.md](design-storage.md#data-model) splits that
  template's release. Reason: it narrows authority; it costs a file
  root in two tree modules and removes the scope rule's third case and
  two packed fields; and one placement rule serves every row, the app
  template's included, for one file of code that every app of the
  template already runs.
* **D4. `reductions` and `period_ns` leave grants.** Reason: they bind
  nothing ("an unbuilt feature gets no rules"); they return with the
  scheduler's admission of facets that reads them.
* **D5. Named holders.** A development store's holder, and `wifi_etc`'s
  administrators, are named in lines, not derived from the server of
  `ble`, a domain's name or the holders of `wifi`. The build proves what
  the lines say and the generic rules; a board author who grants
  `wifi_etc` to a template that does not hold `wifi` is not stopped.
  Reason: each store and the configuration are read in their one row,
  and two grantee kinds go that served four development stores, three
  of which the vault's state slots replace.
* **D6. `confined` admits templates in development builds only.** In a
  release build the system principal's templates do not hold
  `login_keys`, the one `confined` service. SSH's stage 1, which imports root's
  keys through `login_keys`, is a development-build feature that stage
  2 deletes ([design-ssh.md](design-ssh.md#invariants), H8). Reason: a
  release's system shell gains no read of the login keys. `media_raw`
  is not confined: who holds raw sectors is its lines, in every build,
  as the raw-sectors decision of [design.md](design.md#decisions)
  states. The `data` volume whole is development-only already, by the
  accepted rule [Roots](#roots) restates, and D6 leaves it so.
* **D7. Rights and parameters on the general offer.** `offer apps` may
  state rights and any parameter of its interface, each bounded by the
  interface's checker, as an image package's line and every `grant`
  may. Reason: the alternative is a special case in the reader
  (`offer apps` taking no parameter but `ble`'s `services`); no
  parameter passes its checker's bounds, and a board can give installed
  apps less than the default, such as fewer sockets.
* **D8. Every offer needs the mark.** An `offer` line, whether it names
  `apps` or one package, is refused unless its interface carries
  `offered_to apps` or its service has the `parts` role (`unscoped`);
  its rights and parameters are then bounded as D7 states. No rule
  names an interface to keep it from apps. Reason: authority is an
  allow-list, and precedence decides only which line applies, so a
  named line judged by fewer rules than the general one would give one
  package what no app may be offered, `start`, `machine`, `dev` or the
  drives' `media` tree among them, and each such interface would need
  a rule of its own. The board's own packages' lines need the mark on
  `clock` and `login`, which their designs give them (O1).

### Open decisions

* **O1. `clock` offerable to every app.** `ntpd`'s `sample` and
  `bleuart`'s `root_line` are named offers, so D8 marks `clock` and
  `login` `offered_to apps`. `login` stays confined by `login_grant`,
  whose holder table refuses a `login` line to every app but
  `bleuart`, `offer apps` included
  ([design-login.md](design-login.md#who-holds-it)). `clock` has no
  such table, so a board could write `offer apps` of `clock` and give
  every app that requests it `sample`, and `set` too unless the line
  states rights without it: steering the wall clock that TLS
  checks certificates against
  ([design-time.md](design-time.md#who-may-set-it)). The options:
  * **(a) One mark, as designed.** A general offer of `clock` is a
    board's explicit line, reviewed with the board, as a general offer
    of `media_raw` is. Costs nothing.
  * **(b) A second value of the mark, `offered_to image`,** for an
    interface only a package of the image, which the manifest pins by
    hash, may be offered by name; `clock` and `login` take it, and
    `unscoped` refuses a general offer of it. Costs one value of a
    closed set and one more condition in `unscoped`.

  Recommendation: (a). The mark keeps out of every app's reach the
  interfaces no app may hold; which apps hold a markable one is the
  board's line, and the build already refuses every interface that is
  not marked. (b) protects only against a line the board's author
  writes on purpose, and `login`, the one interface where that matters
  most, is already held to its holder table.

## The owning documents

Each states its part of the design by citing this one.

| Document | What it states from this design |
| --- | --- |
| [design-system.md](design-system.md#the-manifest) | the manifest's services as service rows with lines; the grant rules as the Strata program the check runs; property 20's quotas derived over every line; a mint record naming its server's owner |
| [design-domains.md](design-domains.md#facets) | a facet is the run-time form of a grant; its quantities are its interface's |
| [design-packaging.md](design-packaging.md#the-apps-row) | the apps row without `services` and `gatt`; the offer as the `offer` lines; property 19's first clause as `unscoped` over every offer, named or general (D8); the package grant rooted at the package's file, the record naming no file (D3) |
| [design-app-model.md](design-app-model.md#what-an-app-holds) | the offer, the image packages' lines, the request and the deny as the rules here; AM3's mark as the home service's line |
| [design-abi.md](design-abi.md) | interfaces declaring rights and their default; tree interfaces taking no quantities; `offered_to apps` as the allow-list of every offer, on `net`, `windows`, `ble`, `inspect`, `media_raw`, `clock` and `login` (D8) |
| [design-files.md](design-files.md) | a grant's root as the whole tree, the grantee's own part as its service's role says, or, for a package, one file; mounts from the service row |
| [design-service-namespace.md](design-service-namespace.md#who-reads-it) | coverage read from the one record, as it states |
| [design-bluetooth.md](design-bluetooth.md), [design-ssh.md](design-ssh.md), [design-wifi.md](design-wifi.md) | each store's holder, and `wifi_etc`'s administrators, as lines (D5); `login_keys` `ro` and `confined`, to the system domain and, in development builds only, the system principal's templates ([design-ssh.md](design-ssh.md#login-keys-on-the-medium), "Who publishes it"; D6) |
| [design-drives.md](design-drives.md#raw-sectors) | `media_raw` an interface of its own, held by its lines in every build and offered to apps as a board chooses; `media` offered to no app, its interface carrying no mark (D8) |
| the book's chapters 11, 14, 16 to 19 and 23 | the manifest's grants as one relation |

## References

Fetched 2026-12-06 over HTTPS into `~/erxos-scratch/grant-model/sources/`;
read as documentation only.

| Document | URL | Version | SHA-256 |
| --- | --- | --- | --- |
| Pike et al., *The Use of Name Spaces in Plan 9* | https://9p.io/sys/doc/names.html | Plan 9 documentation as served by 9p.io | `6894b37413ce7735ae0cdfaa87c24ecfd6cc0490c0bfa864a77cda4c4ba68645` |
| Plan 9 namespace(6) | https://9p.io/magic/man2html/6/namespace | Plan 9 Foundation manual | `1b5cb75b3b6c4a1ed30eb4cee3d67560a961216e9c6e93b61e95cde23ee7d81f` |
| FreeBSD capsicum(4) | https://man.freebsd.org/cgi/man.cgi?query=capsicum&sektion=4&manpath=FreeBSD+15.0-RELEASE&format=ascii | FreeBSD 15.0, June 17, 2025 | `612eb8897fa1887a9a78770d02c9b15aa160bfd96ca6fd51ade2e86a50ce82d2` |
| FreeBSD rights(4) | https://man.freebsd.org/cgi/man.cgi?query=rights&sektion=4&manpath=FreeBSD+15.0-RELEASE&format=ascii | FreeBSD 15.0, May 22, 2025 | `80a7a65d90acc47b69f3351f34d2e53555f22e222248f612a67369f164d69b75` |
| FreeBSD jail(8) | https://man.freebsd.org/cgi/man.cgi?query=jail&sektion=8&manpath=FreeBSD+15.0-RELEASE&format=ascii | FreeBSD 15.0, November 13, 2025 | `41efa41eda3f75c9e0f622159de82b72e6a72e217abf811e4839c2514aed3a28` |
| *Genode Foundations* | https://genode.org/documentation/genode-foundations-25-05.pdf | 25.05 | `53a536b44c37495e92b2ea8bcf4f8784b3228529b784687e653b950aa9025f6f` |
| CAmkES manual | https://docs.sel4.systems/projects/camkes/manual.html | page as served on the fetch date (no version stated) | `1c86d469d3f5206d5a7578641f33b963c7819ab16800e337772c0dc788f4cac3` |
| Fuchsia, *Capabilities* | https://fuchsia.dev/fuchsia-src/concepts/components/v2/capabilities | last updated 2026-10-23 | `749ee830d58ca96e62ceae33788e45ad275a27bc70fc8003e314fcfe13f2aa34` |
| Fuchsia, *Directory capabilities* | https://fuchsia.dev/fuchsia-src/concepts/components/v2/capabilities/directory | last updated 2026-10-12 | `72e44844b6a1eadd54f89aa744c87690e12e5906b4cd4b44e859b658c070bc73` |
| Fuchsia, *Component manifests* | https://fuchsia.dev/fuchsia-src/concepts/components/v2/component_manifests | last updated 2026-10-12 | `8ea17dfca52adc8e01079c1c0113e0d0ea9c1899bd4ad4fbab584771f2405d88` |
| Fuchsia, *Topology* | https://fuchsia.dev/fuchsia-src/concepts/components/v2/topology | last updated 2026-10-12 | `9cc67a0eb4514b5f3983fbb5ed9686d8db97d0a65838a44b1d2eb35294326c56` |

The two simplicity reviews this design starts from, and the review of
this design, are kept outside the tree, at
`~/erxos-scratch/grant-model/fable.md`, `astra.md` and
`design-review.md`.
