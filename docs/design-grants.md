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
the system makes (an app's own package, a session's `code_objects`) is a
fixed rule of its own design, which no line can state; every grant is
minted on one path and kept in one record with one lifecycle; and the
namespace, the `/svc` tree's visibility and the connection counts are
read from the relation instead of from tables of names.

## Context

### The problem

Who may hold which service is stated today in six forms that a
maintainer must keep in step, and the run time adds name tables of its
own. Two independent simplicity reviews of the tree (one by a Claude
reviewer, one by a Codex reviewer, read-only, at master `9aec71151`)
reached the same verdict: the run-time half is sound (one registry,
rights that narrow at each step, an app's grants as an intersection),
and the specification half is not. Both proposed one grant relation and
one lifecycle, which this document designs. Three of their findings
the code has answered
([What the code does today](#what-the-code-does-today)).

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

## What the code does today

Read at commit `1eae79bbe`, master `f825b7705` with the three
subtractions listed last in this section.

**Interfaces.** Each `abi/services/NAME.txt` declares an interface: its
transport (`served_as message` or `tree`), operations, parameters each
with a Ruby checker named per parameter (`checked_by`), `quantity`
defaults, and, for `ble`, `inspect`, `net` and `windows`, the mark
`offered_to apps`. Three interfaces carry three rights enums for one
concept (`files_rights`, `svc_rights`, `media_rights`); `files_rights`
is `ro`, `rw` or `rx`, a type with no value for writing and running
together (F6 of [design-files.md](design-files.md#invariants)). `files`
carries `files_tree` (`apps`, `installed`, `home`), each value tied to
one service (`abi/services/files.txt`). `net` declares no operations: a
grant of it is its parameters (`sockets`, `buffers`, `ports`, `listen`),
which `net_grant` checks (`abi/services/net.txt:3-35`).

**Rows.** A board's manifest has `service` rows (name, server,
interface) and separate `facet` rows (row id, `name` label, grantee,
service, `operations`, parameters, quantities); see
`config/manifest/development.txt` and the boards' files. A facet row's
grantee is `system`, a configured domain or a session template
(`abi/manifest.txt:113-116`). The packed facet record holds six
quantities (`abi/manifest.txt:641-656`).

**Derived rows.** `WELL_KNOWN` (`tools/lib/erx/manifest.rb:616-686`)
lists eleven services by the hex name constants of
`abi/manifest.txt:214-258`, and for each: its interface, what makes the
build derive its rows, its window, the rows it derives and who may hold
a source row of it. The derived grantees are of six kinds: the system
domain, the app template, every user's template, `HolderDomain` (a
domain by name), `ServerOf` (the server of an interface) and
`GranteesOf` (the holders of another tree), with `SourceGrants`
restricting source rows (`manifest.rb:528-570`). The app template's
`packages` row is `rx` rooted at `installed/`, and its `system` row `rx`
over the whole partition (`manifest.rb:621-631`), so every app reads
every package. Those two rows are found through two fields of the
packed apps record, `packages_facet` and `system_facet`
(`abi/manifest.txt:507-508`), which
`liberx/system/dom_boot_view.c:1164-1189` checks by name. The apps
row's `services`, intersected with the interface's `offered_to apps`
mark or the data service's exception (`manifest.rb:2282-2295`), is the
offer; its `gatt` is the `services` parameter of the app template's
`ble` row (`manifest.rb:2333-2350`).

**An app's session.** Its rows are the template's `packages` and
`system` rows, the rows of the offer its `needs` kept, each whole, and
the `ble` row with its `services` replaced by the intersection of the
row's set and the app's sealed GATT services
(`erlang/apps/erx_domain/src/erx_domain_core.erl:221-260`). `erx_app`
mounts `/app` by opening the package file the app's record names
through the `packages` or `system` grant, checking it with
`erx_verity` against the layout admission built and mounting the image
with `erx_erofs` (`erlang/apps/erx/src/erx_ns.erl:545-552, 587-600`).

**Designed and not built.** The accepted app model gives an entry two
independent rights, `write` and `exec`, and lets a person's home both
write and run where the session template says `home exec`, never an
app's tree (AM2 and AM3 of
[design-app-model.md](design-app-model.md#invariants), and its table of
trees, `design-app-model.md:305-315`). It lets the board grant one of
its own image packages exact rows, `clock.sample` for `ntpd`, a two-socket
network, `login`'s `root_line` for `bleuart`, which replace the `apps`
row's offer of the same service for that package alone
(`design-app-model.md:686-741`). No board yet has an `app` row.

**Limits.** A facet row states a quantity only to override its
interface's; rows of `files` are exempt and keep 23 restated lines. Of
the six, `reductions` and `period_ns` bind no grant
(`erlang/apps/erx_files/src/erx_fs_grants.erl:39-40`), and on `files-p3`
no quantity binds a tree grant
(`files-p3:erlang/apps/erx_files/src/erx_fs_grants.erl:35-38`;
`docs/design-file-requests.md` on master, "Admission"). Of message
grants, `max_heap_size` binds only where a process the grant starts
runs under it: the drive proxy (`erx_blk_drive_proxy.erl:50-53`), the
SDIO proxy (`erx_sdio_proxy.erl:51-54`) and the Ethernet link process
(`erx_net_ether.erl:64-65`); `erx_facet` runs under none, a residual
its module states (`erx_facet.erl:95-98`) and
[todo-domains.md](todo-domains.md) records. Each limits
record's `connections` quota is written by hand and checked against the
pairs the build counts, at each template's instances and one more for a
predecessor still closing (`manifest.rb:3543-3600`), although
[design-app-model.md](design-app-model.md#what-the-build-derives) lists
each server's connections as derived.

**Run time.** The domain service mints each grant: a service the system
domain serves in the facets answer, through `system_facet/4`, one clause
per service name (`erlang/apps/erx_domain/src/erx_domain_srv.erl:1400-1440`),
and a configured domain's through the mint core. Every rowed grant, the
system domain's included, keeps one record with one lifecycle in the
mint core. A local installation report is accepted when its grantee's
incarnation is current; the record's pair names the system domain as
the server, which a service's own restart inside the system domain does
not change (`erlang/apps/erx_domain/src/erx_domain_mints.erl:607-616`).
A system-domain tree grant ends with its supervisor and is not minted
again (`erx_domain_srv.erl:1487-1491`). `code_objects` is added by
policy with no row (`code_objects_row/0`). Drive windows' grants and
app trees ([design-app-trees.md](design-app-trees.md#the-grant)) are
kept in mint-core records by rules of their own designs.

**Names.** Where a tree appears in a session is a clause per name in
`erx_ns:place/1` (`erlang/apps/erx/src/erx_ns.erl:239-258`), with
`packages_place/0` for the system domain; which directory of the data
volume a service is, a clause per name in `erx_storage_data:place/1`
(`erlang/apps/erx_storage/src/erx_storage_data.erl:354-362`); which
service a path of inspection belongs to, `served_by` lines
(`abi/inspection.txt:543,550`) and `scoped_machine_path/1` of
`erx_inspector`.

**Findings the code has answered.** Apps may take only a service whose
interface carries the `offered_to apps` allow mark, with no deny-list
(`e619f0400`, `b05bf710b`); a restated quantity is refused except on
`files` rows (`34d4c87bc`); and the system domain's grants keep one
record, not two (`4c33470b1`, `4cd6172da`, `b03e1cd56`).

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
   scopes to it.** Consumer: property 19's first clause; without it one
   app reads another's files.
8. **The board's own image packages keep their exact grants**, which
   replace the general offer for that package alone. Consumer: `ntpd`,
   `bleuart` and the app model's "The offer to apps".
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
   apps. The reader refuses any other pairing as a syntax error. An app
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
| `offer WHO [RIGHTS] [PARAM VALUE]...` | a grant to `@app.N` or the class `apps`, held only by an app that requests the service and is not denied it | as for `grant` |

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

The reader checks each role's lines as it reads them: a line a role
does not take is a syntax error naming the service and the role.
`own` is not written: the role decides the root.

### Rights

An interface declares its rights as names, and their default: `files`
declares `read`, `write` and `exec`, default `{read, write}`; `svc` and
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
regular file needs no change is unverified; step 6b settles it with the
first test below.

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

The relation adds no parameter and drops none.

### Limits

An interface declares the quantities its grants take, and a line states
one only to override it. A tree interface served through `erx_fs`
(`files`, `svc`, `media`, `windows`) takes none once the file-request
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
service, through one lifecycle:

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
  session's plan selects at run time, plus `introduce` rows and lines.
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

The rules below are the whole policy, written as Datalog for precision.
Nothing evaluates them as Datalog: the manifest check's grant module, in
Ruby, is their one implementation, with a method named after each
relation and each refusal, and the run time's narrowing of an app's
grants is the plan `erx_domain_core` already makes (decision D2).

```prolog
% Facts from the manifest and the build.
%   service(S, Server, I).   role(S, parts|homes|packages).   confined(S).
%   ceiling(S, Xs).          default(I, Xs).                 scoped(I).   % offered_to apps
%   written(S, Verb, K, Xs, Ps, L).      % a manifest line; Xs = none when it states no rights
%   user(T).  image_app(A).  app_template(A0).  trusted_template(T).  development.
%   template(T).                         % every session template, of people and of apps
% Facts at an app's start, for the app A being started.
%   app(A).  needs(A, S).  gatt(A, _).  deny(A, S).
%   package_tree(A, S).                  % the packages service admission authenticated it on

member(P, P)        :- party(P).
member(T, users)    :- user(T).
member(A, apps)     :- app_template(A).
member(A, apps)     :- image_app(A).

% The lines: those written, and for the homes role `grant users rw` unless a
% written line names users.
line(S, V, K, Xs, Ps, L)             :- written(S, V, K, Xs, Ps, L).
line(S, grant, users, rw, [], homes) :- role(S, homes), not written(S, _, users, _, _, _).

% One line per grantee and service: its own, else its class's.
applies(G, S, L) :- line(S, _, G, _, _, L), party(G).
applies(G, S, L) :- line(S, _, K, _, _, L), member(G, K), G != K,
                    not named(G, S).
named(G, S)      :- line(S, _, G, _, _, _), party(G).

rights(S, L, Xs) :- line(S, _, _, Xs, _, L), Xs != none.
rights(S, L, Xs) :- line(S, _, _, none, _, L), service(S, _, I),
                    default(I, D), ceiling(S, C), Xs = D /\ C.
own_root(S, L)   :- line(S, _, _, _, _, L), role(S, homes).
own_root(S, L)   :- line(S, offer, _, _, _, L), role(S, parts).
root(S, L, own)   :- own_root(S, L).
root(S, L, whole) :- line(S, _, _, _, _, L), not own_root(S, L).

% What the build packs: a grant line held outright, an offer held on request.
holds(G, S, Xs, R, Ps, L)   :- applies(G, S, L), line(S, grant, _, _, Ps, L),
                               rights(S, L, Xs), root(S, L, R).
offered(A, S, Xs, R, Ps, L) :- applies(A, S, L), line(S, offer, _, _, Ps, L),
                               rights(S, L, Xs), root(S, L, R).

% What an app's session holds, at its start.
requested(A, S)   :- needs(A, S).
requested(A, ble) :- gatt(A, _).
holds(A, S, Xs, R, narrow(S, Ps, A), L) :- offered(A, S, Xs, R, Ps, L),
                                           requested(A, S), not deny(A, S).

% Fixed rules.
holds(T, code_objects, all, whole, [], policy) :- template(T).
holds(A, S, rx, own, [], package)              :- app(A), package_tree(A, S).

trusted(system).
trusted(T) :- trusted_template(T), development.   % the system principal's templates

% Refusals, each judged on an expanded fact and naming its line L.
refused(S, L, A, unscoped)       :- offered(A, S, _, whole, _, L), line(S, offer, apps, _, _, L),
                                    service(S, _, I), not scoped(I).
refused(S, L, G, untrusted)      :- applies(G, S, L), root(S, L, whole),
                                    restricted(S), not trusted(G).
refused(S, L, -, above_ceiling)  :- line(S, _, _, Xs, _, L), Xs != none,
                                    ceiling(S, C), not subset(Xs, C).
refused(S, L, -, write_and_exec) :- rights(S, L, Xs), member_of(write, Xs), member_of(exec, Xs),
                                    not role(S, homes).
restricted(S)  :- role(S, parts).
restricted(S)  :- confined(S).
```

The reader refuses the rest as text, so they need no rule: a `grant`
naming an app or `apps`, or an `offer` naming anything else; a service
naming one grantee or class twice; `@app.N` with no `app N` row; a line
its service's role does not take (any offer, or a grant to anyone but
people's templates or `users`, of a `homes` service; anything but
`grant system` on a `packages` service); and a `homes` role on two
services. The program has no recursion, so its only negations are over
base facts, `named/2` and `own_root/2`, and it is stratified.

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
  `offer`, whose fact holds only with `requested` and without `deny`;
  `deny` appears only negated, and `needs` and `gatt` only as that
  further condition. The fixed rules name `code_objects` and the app's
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
* **Apps scoped (7).** A general offer is refused unless its interface
  is one whose server scopes each grant to its holder (`offered_to
  apps`) or its service has the `parts` role, which roots it at the
  app's own part; an image package's own lines are checked by each service's
  rules, and every whole-tree grant of a `parts` or `confined` service
  by `untrusted`. With D3, every tree an app holds is its own part, and
  the data service needs no exception.
* **Image packages (8).** The precedence rule.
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

The manifest check refuses, naming the service row and its line:

| Refusal | Message |
| --- | --- |
| verb and grantee | "service NAME: grant names WHO, which is an app; use offer" or "offer names WHO, which is not an app; use grant" (reader) |
| a grantee written twice | "service NAME names WHO twice, at LINE and LINE" (reader) |
| unknown image package | "service NAME offers @app.N, but no app row names N" |
| `unscoped` | "service NAME offers apps its whole tree, but its interface is not offered to apps and the service has no parts for apps" |
| `untrusted` | "service NAME's whole tree goes only to the system domain, or in a development build to the system principal's templates, not to WHO (from LINE)" |
| `above_ceiling` | "service NAME's LINE states right X beyond the service's rights" |
| `write_and_exec` | "service NAME's LINE holds write and exec, which only the homes service's lines may" |
| a role's lines | "service NAME has role ROLE, which takes no LINE" (reader) |
| two homes | "services NAME and OTHER both have role homes" (reader) |
| a parameter | the interface's checker's refusal, as today |
| unknown quantity | "service NAME's LINE states QUANTITY, which interface I takes no such quantity" (a tree interface takes none) |
| restated quantity | as today, for every interface |
| mount clash | "service NAME mounts at PATH, which service OTHER already mounts" |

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
| Build: expanding classes and checking | one pass over the lines, each class expanded once | the same |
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

### Places one new grant touches

| Change | Before | After |
| --- | --- | --- |
| An existing service to an existing party | a facet row; both parties' `connections` when the pair is new; `erx_ns:place/1` for a tree to mount | one line |
| A new state store of one domain | service row; hex constant; `WELL_KNOWN` entry, perhaps a new grantee kind; storage's name table; `erx_ns:place/1`; quotas; a property-19 clause and its seed | a service row with `mount` and one line; storage's name table |
| A service offered to apps | apps row `services`, and the interface's mark | `offer apps` on the service, and the interface's mark |
| An exact grant to an image package | (designed) a facet row to `@app.N` | an `offer @app.N` line |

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
  [design-service-namespace.md](design-service-namespace.md#order-of-work),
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
* The reader ties each verb to its grantee kind and refuses a grantee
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
| `manifest_domains_test`: verbs | `grant apps rw` of `data` and `offer @session.system` of `net` are refused by the reader naming the line | the reader accepting any grantee for either verb: the `grant apps` sample packs |
| `erx_app_admit_test`: request and deny | an app with no `needs` holds no `data` and no `net`; with `needs [data]` it holds `data` own and not `net`; with `deny="data"` neither; `gatt` alone gives `ble` (AM1's property test over generated offers, needs, `gatt` and denials is kept) | `deny` ignored; `gatt` not implying `ble`; a plan holding every offer |
| `erx_app_admit_test`: GATT | an app with GATT `[hrs]` offered `ble` `services [hrs, bas]` holds `services [hrs]` | the intersection removed from `granted/4` |
| `erx_app_admit_test`: empty rights | an app with `needs [net]` holds `net`, whose grant has no operations, with the line's `sockets` | a grant with an empty rights set dropped as holding nothing |
| `manifest_domains_test`: image packages | `ntpd` holds `net` with `sockets 2` and no other parameter of `offer apps`; `kiosk`, another image package, holds `sockets 64`; `offer @app.ntpd sample` of `clock` is accepted, `offer apps` of `clock` refused `unscoped` | the parameters of both lines merged: `ntpd` holds `sockets 64`; `unscoped` applied to named lines: `ntpd`'s clock refused |
| `manifest_domains_test`: login holders | `offer @app.bleuart root_line line tty_line logins 1` of `login` accepted; the same to `@app.other` refused by `login_grant` | the holder table keyed by name alone (design-login's own seed, kept) |
| `manifest_domains_test`: twice | two lines naming `@session.system` on one service refused; `grant users rw` with `grant @session.system rwx` of `home` accepted, and the system template holds `rwx`, every other person `rw` | precedence by line order: the `users` line applies to the system template |
| `manifest_domains_test`: untrusted | in a development manifest with templates of principals `system` and `alice`, `grant users rw` of `data` refused naming `@session.alice`; with only the system principal's templates, accepted; in a release manifest, refused; `grant @session.system rw` of `data` accepted in a development manifest and refused `untrusted` in a release manifest, as the code refuses it today, while that template's home stays held in both | `untrusted` judged on the written class; `trusted` ignoring the principal; `development` dropped from `trusted` |
| `manifest_domains_test`: roles | a manifest whose `home` has no line gives every person's template its own home `rw`; `grant @session.alice rwx` of `home` accepted and rooted at alice's home; `grant system rw`, `grant @domain.wifi rw` and `offer apps` of `home`, `offer @app.ntpd rx` and `grant @session.system ro` of `system`, and a second service with `homes`, each refused by the reader naming the role | the role's line check removed: the `offer @app.ntpd rx` sample packs a second, whole-tree grant of `system` beside the package rule's; the implied `users` line dropped: the first sample leaves every person without a home |
| `manifest_domains_test`: defaults | `grant system` of `login_keys` (`rights ro`) holds `ro`; `grant system rw` of it refused `above_ceiling`; on a `media` service whose ceiling is `rw`, `grant @session.system` holds `rw` | an omitted right taking the interface default without the ceiling: the first sample is refused |
| `manifest_domains_test`: write and exec | `grant @session.system rwx` of `home` accepted; a service `scratch` with role `parts`, or with no role, granting `@session.system rwx` refused `write_and_exec`, and so is `grant system rwx` of `packages` | the exception keyed to the grantee being a person's template instead of to the `homes` role: the `scratch` sample passes |
| AM2 and AM3's tests, kept | a file a person wrote runs from a home marked `rwx`, not from `/tmp` or a `noexec` bind of it; a native app's program cannot start or map a file it wrote to `/data` (QEMU) | AM2's seeds: a check that ignores the entry, one that ignores the mode, a lowering that takes either side's bit |
| `erx_fs` host test: a file root | a grant of `packages` for app `hello` reads `installed/hello.app`; a walk to any name from its root, `other.app` and `..` included, answers `enotdir` | the rule rooting at `installed/`: the walk to `other.app` succeeds |
| `erx_ns_test`: package bytes | a package file one of whose blocks is changed after admission fails the `/app` mount with `erx_verity`'s diagnostic | the block check skipped |
| `erx_app_admit_test`: package source | an image package plans a `system` grant and an installed one a `packages` grant; a record naming a file does not change the grant's root | the plan taking the place from the record's names |
| `manifest_domains_test`: quantities | a `files` line stating `in_flight` refused; a `net` line stating its default refused | the tree-interface rule removed |
| `abi_schema_test` | an interface whose default rights lie outside its declared rights is refused | the reader's subset check removed |
| `manifest_check_test`: connections | a limits record stating no `connections` takes property 20's count, with `max` app instances, each image package once more and one predecessor; one stating more keeps it; one stating less is refused | image packages not counted once more; the floor dropped: the record stating less packs |
| step 4's comparison | each board's expanded relation, normalized as (grantee, service, rights, root, parameters) sets, equals the parent commit's | a swapped grantee |
| `erx_ns_test`: mounts | a session holding `bt_state` mounts it at the row's path; `~` gives `/root` for root | `place/1` by name restored: a renamed mount fails |
| `erx_domain_test`: local restart | a system-domain tree service's supervisor ends; its grants go `idle`, the scoped reader no longer covers it, and they are installed again under the successor; the old owner's delayed completion is ignored | the re-mint skipped; the tag check removed: the late completion installs under the ended owner; the owner's end leaving records `installed`: coverage stays |
| `erx_domain_test`: count | an app session with `needs [data, net]` mints exactly four grants | `code_objects` minted twice |

## Order of work

The design starts once package 3 of
[design-file-requests.md](design-file-requests.md#order-of-work), one
owner for each tree, has landed, since that package removes the
per-grant file process whose quantities step 1 deletes
([plan.md](plan.md#grant-work)). Each step is one branch, with its
tests and seeds, and updates, in the same branch, the book's status
boxes for what it builds and the owning documents wherever their text
still names a facet row, a derived row or a name constant it removes.
Each branch passes `make check`, the QEMU suites it touches, and, where
it changes the packed manifest, the fuzz target of the system
manifest's reader with its seeds regenerated.

1. **Limits, on `files-p3`.** Once the file-request admission lands with
   its frame, record, open and lock bounds, tree interfaces take no
   quantities; `reductions` and `period_ns` leave the interfaces, the
   rows and the packed facet record (D4); the files exemption from the
   restatement refusal goes. Tests: quantities.
2. **One lifecycle.** The record names its server's owner; local mints
   carry tags; a system-domain tree service's grants return to `idle`
   when its supervisor ends and are minted again. Tests: local restart,
   and the exploration's new transitions.
3. **Rights.** Interfaces declare rights and their default; the service
   ceiling; aliases; omitted rights resolved to the default within the
   ceiling before any row's explicit rights are dropped; the files
   entry's two bits, the `homes` role and the write-and-exec rule, so executable homes
   are kept; `SourceGrants.read_only` goes. Tests: defaults, write and
   exec, AM2 and AM3's, `abi_schema_test`.
4. **Lines in the service row, parties only.** The `facet` record and
   its `name` label go; `manifest_edit.rb` and the suites' manifest
   generators write lines; the reader ties verbs to grantee kinds and
   refuses a grantee named twice. Each board's expanded relation is
   compared, normalized, with the parent commit's. Tests: the
   comparison, verbs, twice.
5. **`users`, precedence, `mount`, named holders.** `HolderDomain`,
   `ServerOf`, `GranteesOf`, `store` and their `WELL_KNOWN` entries go
   (D5), `wifi_etc`'s administrators included; `erx_mf_service` gains
   the mount string in its reserved field; `erx_ns:place/1` and
   `packages_place/0` go. Tests: roles, untrusted, mounts.
6. **Apps**, in three branches:
   * **a. Offers and admission.** `offer`, the `apps` class and the
     image packages' lines; the apps row's `services` and `gatt` and
     the packed `app_services` go; the session's plan applies request,
     deny and GATT to offers as it does today. Tests: request and deny,
     GATT, empty rights, image packages, login holders.
   * **b. The own package (D3).** The `packages` role; file roots in `erx_f2fs`'s rules and
     `erx_storage_system`; the package rule from admission's place;
     `packages_facet`, `system_facet` and the boot view's check go.
     Tests: a file root, package bytes, package source, the count.
   * **c. Confinement (D6).** `parts`, `confined`, `trusted` per build
     kind; `files_tree`, the data exception and the hex constants go.
     Tests: untrusted, own.
7. **Derived connections.** A limits record's `connections` becomes
   optional, the count its floor and default; the count runs over every
   line, at instances and predecessors.
   Tests: connections.
8. **Operations are rights.** `operations` becomes the rights of a
   message interface, and a configured server's facet filters them as
   the system domain's does, which lifts the refusal of
   `manifest.rb:4062`. Test: a configured server's facet refuses an
   operation its grant lacks; seed: the filter skipped.

Can wait, with no step here: the inspection steps of
[design-service-namespace.md](design-service-namespace.md#order-of-work),
which remove `served_by` on their own schedule; binding each
interface's checker once instead of per parameter; and the console's
undeclared facet of `tools/lib/erx/facet_names.rb:83-90`.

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
* **Datalog evaluated**, in the build or in the system domain. It makes
  the policy a checked specification, at the cost of an engine none of
  the tree has adopted, a boundary with the Ruby check, which keeps its
  sums and budgets, and a second language; in the system domain, an
  engine in the trusted base for one intersection and one subtraction.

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
| In a release build no session template holds `media_raw` or `login_keys` | root's template may hold them in any build (`SourceGrants` `root: :always`) | D6 |
| The general offer to apps may state rights and any parameter of its interface, as `offer apps sockets 64` does | the `apps` row offers each service at its interface's defaults and states only the GATT services | D7 |
| The executable home is a line of the home service; the behaviour, per template, is the one AM3 designs | AM3's mark is designed and not built | D1 |
| A system-domain tree service's grants are minted again after its supervisor restarts | they end for good (`erx_domain_srv.erl:1487-1491`) | D1 |

Kept, and tested above: executable homes (AM2, AM3), and only homes,
since only the one `homes` service writes and runs; every person's home
and nothing else of the homes (no line grants a home's whole tree, an
app or a configured domain); no line names the `system` tree but the
system domain's; an image package's exact lines replacing the general
offer, and the login holder table; the GATT intersection and every
parameter check.

## Decisions

Each was taken as recommended.

* **D1. The model and the manifest format: taken.** Grant and offer
  lines in the service row, the verb tied to the grantee's kind, two
  flat classes with a named party taking precedence, the three roles,
  `confined`, the rights ceiling and defaults, `mount`, the executable
  home as a line, and the restart contract. Reason: who may hold a
  service is then stated once, at the service, in place of six forms
  kept in step, and every step of [Order of work](#order-of-work)
  depends on it.
* **D2. No Datalog now.** The rules above are notation; the Ruby grant
  module is their one implementation. Reason: an engine would be new to
  the tree, a second language beside the Ruby check, which keeps its
  sums and budgets, and in the system domain an engine in the trusted
  base for one intersection and one subtraction. The question returns
  with [plan.md](plan.md#beyond-the-plan)'s evaluation of the manifest
  check, and an engine that evaluation adopts needs approval then.
* **D3. An app's package grant is rooted at its own package file.** An
  app reads no other app's package and nothing else of the system
  partition. Reason: it narrows authority; it costs a file root in two
  tree modules and removes the scope rule's third case and two packed
  fields.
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
  release build the system principal's templates hold neither
  `media_raw` nor `login_keys`. SSH's stage 1, which imports root's
  keys through `login_keys`, is a development-build feature that stage
  2 deletes ([design-ssh.md](design-ssh.md#invariants), H8). Reason: a
  release's system shell gains no raw sectors and no read of the login
  keys. The `data` volume whole is development-only already, by the
  accepted rule [Roots](#roots) restates, and D6 leaves it so.
* **D7. Rights and parameters on the general offer.** `offer apps` may
  state rights and any parameter of its interface, each bounded by the
  interface's checker, as an image package's line and every `grant`
  may. Reason: the alternative is a special case in the reader
  (`offer apps` taking no parameter but `ble`'s `services`); no
  parameter passes its checker's bounds, and a board can give installed
  apps less than the default, such as fewer sockets.

## The owning documents

Each states its part of the design by citing this one.

| Document | What it states from this design |
| --- | --- |
| [design-system.md](design-system.md#the-manifest) | the manifest's services as service rows with lines; property 8's raw and login-key clauses and property 19's holder clauses as the refusals above; property 20's quotas derived over every line; a mint record naming its server's owner |
| [design-domains.md](design-domains.md#facets) | a facet is the run-time form of a grant; its quantities are its interface's |
| [design-packaging.md](design-packaging.md#the-apps-row) | the apps row without `services` and `gatt`; the offer as the `offer` lines; the package grant rooted at the package's file, the record naming no file (D3) |
| [design-app-model.md](design-app-model.md#what-an-app-holds) | the offer, the image packages' lines, the request and the deny as the rules here; AM3's mark as the home service's line |
| [design-abi.md](design-abi.md) | interfaces declaring rights and their default; tree interfaces taking no quantities |
| [design-files.md](design-files.md) | a grant's root as the whole tree, the grantee's own part as its service's role says, or, for a package, one file; mounts from the service row |
| [design-service-namespace.md](design-service-namespace.md#who-reads-it) | coverage read from the one record, as it states |
| [design-bluetooth.md](design-bluetooth.md), [design-ssh.md](design-ssh.md), [design-wifi.md](design-wifi.md) | each store's holder, and `wifi_etc`'s administrators, as lines (D5); `login_keys` to templates in development builds only (D6) |
| [design-drives.md](design-drives.md#raw-sectors) | `media_raw` to templates in development builds only (D6) |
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
