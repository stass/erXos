# Grants: who may reach which service

> **Proposal, awaiting approval.** This document changes the manifest's
> format and the rules for who may hold what. Until it is approved, the
> design is what [design-system.md](design-system.md#the-manifest),
> [design-packaging.md](design-packaging.md#the-apps-row),
> [design-app-model.md](design-app-model.md#what-an-app-holds),
> [design-abi.md](design-abi.md) and
> [design-files.md](design-files.md) state, and nothing here binds code.
> [What changes in the owning documents](#what-changes-in-the-owning-documents)
> lists the sections that change on approval.

A **grant** here is a service grant: the right of one grantee (the
system domain, a configured domain, a session template or an app) to
reach one service, with some rights, at some root of the service's tree
and within some limits. It is unrelated to a group's CPU grant of
[design-scheduler.md](design-scheduler.md). At run time a grant is
held as a facet ([design-domains.md](design-domains.md#facets)).

The proposal is one relation:

```text
grant(grantee, service, rights, root, limits, source)
```

stated in one place, the service's row of the manifest, with three
grantee classes beside the named parties; every other grant the system
makes (a user's home, an app's package and directory, a session's
`code_objects`) is a rule over that relation; every grant is minted on
one path and kept in one record with one lifecycle; and the namespace,
the `/svc` tree's visibility and the connection counts are read from
the same relation instead of from tables of names.

## Context

### The problem

Who may hold which service is stated today in six forms that a
maintainer must keep in step, and the run time adds name tables of its
own. Two independent simplicity reviews of the tree (one by a Claude
reviewer, one by a Codex reviewer, read-only, at master `9aec71151`)
reached the same verdict: the run-time half is sound (one registry,
rights that narrow at each step, an app's grants as an intersection),
and the specification half is not. Both proposed one grant relation and
one lifecycle. The branch this document is written on already removed
three of the findings
([What the code does today](#what-the-code-does-today)); this document
designs the rest.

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
  grant for its grantee. Not taken: wildcard routes (`<any-service>`,
  `<default-route>`) and label matching by prefix and precedence, which
  are rules a reader must evaluate in their head; erXos names exact
  parties and three closed classes.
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

What the six share is the shape this document proposes: the authority
is stated where the resource is provided, every derived holder narrows
it, nothing is reachable by default, and the per-holder view (a name
space, a routing table, a `use` list) is derived, not written twice.

## What the code does today

Read on branch `grant-subtract` at `ebdf62a2b`.

**Interfaces.** Each `abi/services/NAME.txt` declares an interface: its
transport (`served_as message` or `tree`), operations, parameters each
with a Ruby checker named per parameter (`checked_by`), `quantity`
defaults, and, for `ble`, `inspect`, `net` and `windows`, the mark
`offered_to apps`. Three interfaces carry three rights enums for one
concept (`files_rights`, `svc_rights`, `media_rights`), and `files`
carries `files_tree` (`apps`, `installed`, `home`), each value tied to
one service (`abi/services/files.txt`).

**Rows.** A board's manifest has `service` rows (name, server,
interface) and separate `facet` rows (row id, `name` label, grantee,
service, `operations`, parameters, quantities); see
`config/manifest/development.txt:239-350`. A facet row's grantee is
`system`, a configured domain or a session template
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
restricting source rows (`manifest.rb:528-570`). An app template's
always-held rows are found through two fields of the packed apps record,
`packages_facet` and `system_facet` (`abi/manifest.txt:503-513`), which
`liberx/system/dom_boot_view.c:1164-1189` checks by name. The apps row's
`services`, intersected with the interface's `offered_to apps` mark or
the data service's exception (`manifest.rb:2282-2295`), is the offer.

**Limits.** A facet row states a quantity only to override its
interface's; rows of `files` are exempt and keep 23 restated lines. Of
the six, `reductions` and `period_ns` bind no grant
(`erlang/apps/erx_files/src/erx_fs_grants.erl:39`), and on `files-p3`
no quantity binds a tree grant
(`files-p3:erlang/apps/erx_files/src/erx_fs_grants.erl:35-38`;
`docs/design-file-requests.md` on master, "Admission"). Each limits
record's `connections` quota is written by hand and checked against the
pairs the build counts (`manifest.rb:3564-3600`), although
[design-app-model.md](design-app-model.md#what-the-build-derives) lists
each server's connections as derived.

**Run time.** The domain service mints each grant: a service the system
domain serves in the facets answer, through `system_facet/4`, one clause
per service name (`erlang/apps/erx_domain/src/erx_domain_srv.erl:1400-1440`),
and a configured domain's through the mint core. Every rowed grant, the
system domain's included, keeps one record with one lifecycle in the
mint core (commit `e3fd7d9c0`). A system-domain tree grant ends with its
supervisor and is not minted again (`erx_domain_srv.erl:1486-1488`).
`code_objects` is added by policy with no row (`code_objects_row/0`,
`erx_domain_srv.erl:1531`). Drive grants, app trees and a session's
lines are minted from what the manifest states rather than from a row.

**Names.** Where a tree appears in a session is a clause per name in
`erx_ns:place/1` (`erlang/apps/erx/src/erx_ns.erl:240-250`), with
`packages_place/0` for the system domain; which directory of the data
volume a service is, a clause per name in `erx_storage_data:place/1`
(`erlang/apps/erx_storage/src/erx_storage_data.erl:339-362`); which
service a path of inspection belongs to, `served_by` lines
(`abi/inspection.txt:543,550`) and `scoped_machine_path/1`
(`erlang/apps/erx/src/erx_inspector.erl:389`).

**Already removed on this branch.** The deny-list of services apps may
never take, replaced by the `offered_to apps` allow mark (`f72dcd74d`,
`79f0fbc7b`); restated quantities, refused except on `files` rows
(`338db1017`); and the second record of the system domain's grants
(`e3fd7d9c0`, `ccb11fb0d`, `b9dfb752d`).

## Requirements

1. **One statement of who may hold a service**, readable in one place,
   for the board author and the reviewer of a board. Consumer: whoever
   adds a service or audits one; without it, a holder rule lives in
   Ruby, C and Erlang at once.
2. **Authority is an allow-list**: nothing is held that a line does not
   grant. Consumer: CLAUDE.md's "Checks stay few"; without it a new
   service is reachable by default.
3. **Configuration only narrows**: an app holds at most the board's
   offer, intersected with its sealed request, less the machine's
   settings. Consumer: the "by construction" list of CLAUDE.md.
4. **Rights only shrink** at every step from the interface to an open.
   Consumer: the same list.
5. **A path never reaches a server the domain does not hold.** Consumer:
   the same list.
6. **An app's grant reaches only what is its own or what its server
   scopes to it.** Consumer: property 19's first clause; without it one
   app reads another's files.
7. **One record and one lifecycle per grant**, wherever its server runs.
   Consumer: inspection coverage
   ([design-service-namespace.md](design-service-namespace.md#who-reads-it))
   and re-granting after a server restart.
8. **Limits only where something enforces them.** Consumer: "an unbuilt
   feature gets no rules"; without it a number is written, packed and
   checked and binds nothing.
9. **Derived facts are derived**: mounts, connection counts and app
   template rows follow from the relation. Consumer: "Derive, don't
   declare".

## The construction

### The relation, stated at the service

Every grant is a line of the service row it grants:

```text
service data
  server @domain.storage
  interface files
  parts apps
  confined
  mount /data
  grant system rw
  grant @session.system rw
  offer apps rw own

service home
  server @domain.storage
  interface files
  parts users
  mount ~
  grant users rw own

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
  grant @domain.wifi ro
  grant holders(wifi) rw

service net
  server @domain.network
  interface net
  grant @session.system
  offer apps sockets 64
  offer @app.ntpd ports 123
```

A service row holds:

| Field | Meaning | Default |
| --- | --- | --- |
| `server`, `interface` | as today | required |
| `rights` | the ceiling: the most any grant of the service holds, a subset of the interface's rights | every right the interface declares |
| `parts users` or `parts apps` | the service's tree has one part for each user, or for each app, which its server roots a grant at when the grant says `own` | none |
| `confined` | a grant of the whole tree goes only to the system domain or, in a development build, to the system principal's templates | not confined |
| `mount PATH` | where a holder's namespace places the tree; `~` is the grantee user's home, `/root` for `root` and `/home/NAME` otherwise | not mounted (an `svc` tree appears at `/svc/NAME` by its own rule) |
| `grant WHO [RIGHTS] [own] [at PATH] [PARAM VALUE]...` | a grant to a party or a class | rights: the interface's default; root: the whole tree |
| `offer WHO ...` | the same, held by an app only if it requests the service and the machine's settings do not deny it | |

The relation's columns are the line's: the **grantee** (`WHO`, a class
expanded to its members), the **service**, the **rights** (the line's,
intersected with the ceiling), the **root** (`whole` or `own`), the
**limits** (the interface's quantities, overridden by the line's), and
the **source** (the manifest line, or the rule that derived the fact).
A line's `at PATH` overrides the service's mount for that grantee; the
system domain's `packages` grant at `/packages` is the one that needs it.

The service's name selects which of its server's trees it is, as a 9P
attach name does: the storage domain serves `bt_state` as its volume's
`bt/` because that is its tree of that name. That table stays the
server's own code; the manifest no longer repeats it.

### Grantees and classes

A grantee is a party or one of three classes:

* **Parties:** `system`, `@domain.D`, `@session.T` (a user's session
  template) and `@app.N` (an app of the image).
* **`users`:** every user's session template, that is every template of
  a `session` row; never an app's.
* **`apps`:** every app, the installed ones (the app template's
  sessions) and each app of the image.
* **`holders(S)`:** every grantee that holds service `S`, with the
  rights it holds there as a further ceiling. `wifi_etc` uses it: the
  administrators who command the radio's tree edit its configuration,
  and no one else.

The build expands every class to parties; the packed manifest holds
only parties, plus one bit per row, `requested`, set on the app
template's and each app's rows that came from `offer`. Nothing else
names a grantee: the `HolderDomain`, `ServerOf` and `GranteesOf` kinds,
`WELL_KNOWN`, the hex name constants, the apps row's `services`, and
the apps record's `packages_facet`, `system_facet` and `app_services`
go. A store of one domain is a plain line naming that domain
(`grant @domain.bluetooth rw` in `bt_state`).

One rule is not a line: every session template, of users and of apps,
holds `code_objects` from the system domain, the domain service's own
service ([design-system.md](design-system.md#creating-a-domain), "The `code_objects` facet").
It enters the relation with source `policy`, so it has a record like
any grant. The same holds for the grants the manifest implies without a
line, each by its own design: a drive window's grant
([design-drives.md](design-drives.md#manifest-rows)) and an app's tree,
held by every holder of `start`
([design-app-trees.md](design-app-trees.md#the-grant)), which is the
rule `holders(start)` over the app's tree. A session's lines are a
conversation, not a grant of a service, and keep their own protocol.

### Rights

An interface declares its rights as names, and their default: `files`
declares `read`, `write` and `exec`, never `write` with `exec` (F6 of
[design-files.md](design-files.md)), default `rw`; `svc` and `media`
declare `read` and `write`; a message interface's rights are its
operations, default all of them. `ro`, `rw` and `rx` are aliases for
`{read}`, `{read, write}` and `{read, exec}`, as Fuchsia's `r*` and
`rw*` are. The three rights enums and the separate `operations` field
become one concept, a set of names, and every narrowing is an
intersection of sets.

### Roots

A grant's root is the whole tree or `own`, the grantee's part. `own`
is legal only on a service with `parts` of the grantee's kind, and the
server computes the part from the grantee's identity, as the tree
modules do today (`erx_fs`'s `subtree/3`): `home`'s part for a user is
that user's home; `data`'s for an app is its directory among `apps/`;
`packages`' and `system`'s for an app is its own package (decision D3).
`files_tree` goes: each of its values was a function of the service,
and `own` says the rest.

An app holds exactly one of `packages` and `system`: the one whose tree
holds its package, which admission already records
([design-packaging.md](design-packaging.md#where-a-package-lies)).
Both mount at `/app`.

### Limits

An interface declares the quantities its grants take, and a line states
one only to override it. A tree interface (`files`, `svc`, `media`,
`windows`) takes none: what bounds a client of a tree is the owner's
`file_records` and its own reservations (`docs/design-file-requests.md`
on master, "Admission"). A message interface takes `max_request` and
`in_flight`, which its facet enforces, and `queue`, defaulting to the
machine's `system_queue`; `drive` and `sdio` also take `max_heap_size`,
which their proxies bind. `reductions` and `period_ns` are deleted
(decision D4): they return with the scheduler's admission of facets
that would read them.

### One mint path, one record

Every fact of the relation that a domain incarnation holds has one
record in the mint core, keyed by the grantee's incarnation and the
service, through one lifecycle:

```text
idle --(grantee ready, server current)--> minting --> installed
installed --(grantee ends)--> gone
installed --(server ends)--> idle --(server's next incarnation)--> minting
minting --(refused)--> failed (logged; the namespace entry is absent)
```

Only the delivery differs by where the server runs: a configured
server's grant by a mint operation, the system domain's in the facets
answer. A system-domain tree service whose supervisor ends returns its
grants to `idle`, and they are minted again when it is back, as a
configured server's are.

### What reads the relation

* **The namespace:** a session's entry for a tree is its installed
  record and the service's mount (or the line's `at`); `erx_ns:place/1`
  and `packages_place/0` go.
* **`/svc` and inspection:** a scope covers a service when its
  grantee's record of the service is `installed`, as
  [design-service-namespace.md](design-service-namespace.md#who-reads-it)
  already states; the `served_by` lines and `scoped_machine_path/1` go
  with that design's own steps.
* **Connections:** the pairs are the relation's (server, grantee) pairs
  with neither side the system domain, plus `introduce` rows and lines;
  each party's `connections` quota is derived from them and no limits
  record states it.
* **The app template's rows:** the rows of class `apps`, with the
  `requested` bit; the boot view checks only that the template holds no
  other row.

## The rules

The rules below are the whole policy, in Datalog. They are the spec of
the manifest check's grant module and of the run-time narrowing of an
app's grants; whether they are also evaluated as Datalog is decision D2.

```prolog
% Facts.
%   service(S, Server, I).        line(S, Verb, K, X, Root, Line).   % one fact per right X
%   parts(S, users|apps).         confined(S).
%   ceiling(S, X).                % the service's rights, or its interface's when it states none
%   scoped(I).                    % I is marked offered_to apps
%   template(T, user|app).        principal_of(T, P). development.
%   needs(A, S).  gatt(A, G).     % the app's sealed declaration
%   deny(A, S).                   % the machine's settings
%   installed(D, S).  mount_of(D, S, P).   % the mint core's records

member(P, P)          :- party(P).
member(T, users)      :- template(T, user).
member(A, apps)       :- template(A, app).

requested(A, S)   :- needs(A, S).
requested(A, ble) :- gatt(A, _).

% A grant line holds for every member, an offer only for an app that asks
% and is not denied; holders(S2) narrows to what each holder holds of S2.
holds(G, S, X, R) :- line(S, grant, K, X, R, _), member(G, K), ceiling(S, X).
holds(A, S, X, R) :- line(S, offer, K, X, R, _), member(A, K), ceiling(S, X),
                     requested(A, S), not deny(A, S).
holds(G, S, X, R) :- line(S, grant, holders(S2), X, R, _), holds(G, S2, X, _),
                     ceiling(S, X).
holds(T, code_objects, X, whole) :- template(T, _), ceiling(code_objects, X).

% What the run time reads.
entry(D, P, S)  :- installed(D, S), mount_of(D, S, P).
covers(D, S)    :- installed(D, S).
pair(Srv, G)    :- holds(G, S, _, _), service(S, Srv, _), Srv != system, G != system.

% Refusals, each with a manifest sample that breaks only it.
app_class(apps).  app_class(K) :- template(K, app).
trusted(system).
trusted(T) :- template(T, user), principal_of(T, system), development.
trusted_only(S) :- parts(S, _).
trusted_only(S) :- confined(S).

refused(S, K, unscoped)       :- line(S, _, K, _, whole, _), app_class(K),
                                 service(S, _, I), not scoped(I).
refused(S, K, no_part)        :- line(S, _, K, _, own, _), not part_for(S, K).
refused(S, K, untrusted)      :- line(S, grant, K, _, whole, _), trusted_only(S),
                                 member(G, K), not trusted(G).
refused(S, K, above_ceiling)  :- line(S, _, K, X, _, _), not ceiling(S, X).
refused(S, G, write_and_exec) :- holds(G, S, write, _), holds(G, S, exec, _).
refused(S, G, twice)          :- line(S, _, K1, _, _, L1), line(S, _, K2, _, _, L2),
                                 L1 != L2, member(G, K1), member(G, K2).
refused(S, K, offer_to_non_app) :- line(S, offer, K, _, _, _), not app_class(K).
part_for(S, K) :- parts(S, users), K = users.
part_for(S, K) :- parts(S, apps), app_class(K).
```

The recursion is positive except for `deny`, a base fact, so the
program is stratified; `holders` cycles are refused when a line names
its own service through a chain, which the reader detects as it
expands classes.

### Does Datalog make it simpler?

The model is what removes the special cases: with one relation and
three classes, the rules above are the whole policy, and written as a
Ruby module whose methods are named after the relations (`member`,
`holds`, one method per refusal) they are about as short. What Datalog
adds is principle 4's gain: the policy becomes a checked specification
whose every refusal is a constraint with a sample, and a fact's
derivation answers "why does this grantee hold this service". What it
costs is an engine (awklog, onyxdb or Soufflé, none of them adopted), a
boundary between it and the Ruby check, and a second language for the
manifest check, which keeps its sums, budgets and connection counts in
Ruby either way. The run-time rules (an app's held set, the namespace's
entries, coverage) are joins over records the domain service already
keeps, a few lines of Erlang; an engine in the system domain would not
pay for them.

The recommendation is to write the module in Ruby on the relations
above now, with this section as its spec, and to move it to Datalog as
the first part of the manifest-check evaluation that
[plan.md](plan.md#beyond-the-plan) defers, if that evaluation adopts an
engine. Datalog needs approval either way (decision D2).

## How each requirement follows

* **One statement (1).** A service's lines are its complete list of
  holders; the build record lists the expanded relation by grantee for
  the reader who wants the other view.
* **Allow-list (2).** `holds` is derived only from a `grant` or `offer`
  line or from the one named policy rule; there is no wildcard and no
  default route. A new service has no holder until a line names one; a
  new interface is offered to no app until its ABI file marks it.
* **Configuration only narrows (3).** The settings' `deny` appears only
  negated, and the app's sealed `needs` and `gatt` only as a further
  condition of an `offer`, so neither can derive a `holds` the board
  did not state. Grant and offer lines exist only in the boot image's
  manifest; nothing on a data partition can add one.
* **Rights only shrink (4).** Every `holds` rule joins the ceiling, which
  is a subset of the interface's rights; `holders(S2)` joins the
  holder's own rights; the namespace entry and every open narrow
  further, as today. No rule takes a union: two lines that would give
  one grantee the same service are refused (`twice`) rather than
  merged.
* **Paths (5).** A namespace entry exists only for an `installed`
  record; the mount says where it appears, never what it reaches, and
  the resolver maps a path to the held grant as
  [design-files.md](design-files.md) states.
* **Apps scoped (6).** An app's line is refused unless its interface is
  one whose server scopes each grant to its holder (`offered_to apps`)
  or its root is `own`. With D3, every tree an app holds is its own
  part; the data service's exception and the app template's whole-tree
  `rx` grants go.
* **One record (7).** [One mint path, one record](#one-mint-path-one-record).
* **Limits (8).** Each interface takes only the quantities something
  enforces.
* **Derived (9).** Mounts, connection quotas and the template's rows are
  read from the relation.

The by-construction list of CLAUDE.md keeps its four entries as
written; this design changes how the manifest states them, not what
they promise. Two narrowings are new and are the owner's
(D3, D6).

## Refusals and error results

The manifest check refuses, naming the service row and its line:

| Refusal | Message |
| --- | --- |
| `unscoped` | "service NAME offers apps its whole tree, but its interface is not offered to apps and the line is not rooted own" |
| `no_part` | "service NAME grants WHO its own part, but the service has no parts for WHO" |
| `untrusted` | "service NAME is confined (or has parts); its whole tree goes only to the system domain, or in a development build to the system principal's templates, not to WHO" |
| `above_ceiling` | "service NAME grants WHO right X beyond the service's rights" |
| `write_and_exec` | "service NAME grants WHO write and exec together" |
| `twice` | "service NAME reaches WHO by two lines, LINE and LINE" |
| `offer_to_non_app` | "service NAME offers WHO, which is not an app; use grant" |
| unknown quantity | "service NAME's line states QUANTITY, which interface I takes no such quantity" (a tree interface takes none) |
| restated quantity | as today, for every interface |
| mount clash | "service NAME mounts at PATH, which service OTHER already mounts" |
| `holders` | "holders(S) names a service the manifest does not hold" and "holders(S) reaches its own service" |

At run time nothing new is refused: a mint that fails leaves the
record `failed` and logged and the namespace entry absent, so an open
answers `enoent`; an own part the server cannot root is the server's
refusal (`{error, einval}`), as today.

## Concurrency and failure

The relation is computed once, by the build; the run time holds its
expansion in the packed manifest and changes no line of it. An app's
held set is computed once at its session's start from the packed rows,
the sealed declaration and the settings read at that start; a setting
changed later takes effect at the next start, as every setting does
([design-app-model.md](design-app-model.md#the-machines-settings)). A
settings file that cannot be read gives the published default, as
[design-apps.md](design-apps.md#the-start-table) states.

The mint core's record is the one place a grant's state changes, on
the domain service's process alone, so there is nothing to interleave
beyond what the mint core's exhaustive exploration already covers: a
server that ends while minting leaves the record `idle` for its next
incarnation; a grantee that ends removes its records; an installation
report for an incarnation that is no longer current is ignored (the
`current_pair` check). The one behaviour that changes is the
system-domain tree service whose supervisor ends: its grants return to
`idle` and are minted again, instead of ending for good.

## What each operation costs

| Operation | Cost | Least possible |
| --- | --- | --- |
| Build: expanding classes and checking | one pass over the lines, each class expanded once | the same |
| A session's start | one mint per held grant, as today; the held set from packed rows with no round trip | the same |
| A mount | the service's packed mount string, read once per mount | the same |
| Coverage of a scoped read | one lookup in the records the inspector already resolves | the same |

No operation gains a copy, a round trip or a device read; the packed
facet record shrinks by the `name` label and two quantities. The
counting test is in the mint core's suite: an app session with `needs
[data, net]` mints exactly four grants (its package's tree, one with D3,
`data` own, `net` and `code_objects`) and no other, and fails above four.

## Before and after

### Concepts a maintainer must understand

| Concept | Before | After |
| --- | --- | --- |
| Ways to state a holder | facet row; `WELL_KNOWN` derived row; `SourceGrants`; apps row `services`; `offered_to apps` and the data exception; `packages_facet`/`system_facet`; `code_objects_row/0` | a `grant` or `offer` line; one policy rule |
| Grantee kinds | 3 packed, 6 derived kinds | 4 parties, 3 classes |
| Rights | 3 enums, `operations`, `files_tree`, `SourceGrants.read_only` | one set of names per interface, a service ceiling, `own` |
| Per-grant quantities | 6, two binding nothing, five binding nothing on trees | 0 for trees, 2 or 3 for messages |
| Name tables | 11 hex constants, `erx_ns:place/1`, `packages_place/0`, `served_by` | the service row's `mount`; the server's own tree names |
| Records | one per rowed grant; system-domain trees not re-granted | one per grant, one lifecycle |
| Connection quotas | written by hand, checked | derived |

### Places one new grant touches

| Change | Before | After |
| --- | --- | --- |
| An existing service to an existing party | a facet row; both parties' `connections` when the pair is new; `erx_ns:place/1` for a tree to mount | one line |
| A new state store of one domain | service row; hex constant; `WELL_KNOWN` entry, perhaps a new grantee kind; storage's name table; `erx_ns:place/1`; quotas; a property-19 clause and its seed | a service row with `mount` and one line; storage's name table |
| A tree every app holds | the above, plus a field of `erx_mf_apps`, `apps_rows`, `dom_boot_view.c` and `erx_app_admit` | a service row with `parts apps` and `grant apps ... own` |
| A service offered to apps | apps row `services`, and the interface's mark | `offer apps` on the service, and the interface's mark |

### Obligations removed

* Keep `WELL_KNOWN`, the hex constants, the packed apps fields and the C
  check of them in step.
* Write a property-19 clause and its seeded violation for each derived
  holder rule.
* Raise two `connections` quotas for each new pair.
* Restate the files interface's quantities on every files row.
* Keep `erx_ns:place/1` in step with the services sessions mount.

### Obligations added

* An interface declares its rights and their default.
* A service with per-principal parts says so (`parts`).

## Tests

Each test names the seeded fault that proves it ran. Host tests are in
`test/host/`; the mint core's are run by `erx_domain_test.rb`.

| Test | Passing case | Seeded fault that fails it |
| --- | --- | --- |
| `manifest_domains_test`: unscoped | `offer apps rw` on `media` is refused `unscoped`; `offer apps rw own` on `data` is accepted | the `own` clause dropped from the scope rule: the media sample passes |
| `manifest_domains_test`: confined | `grant @session.system rw` of `data` refused in a release manifest, accepted in a development one | `development` dropped from `trusted/1` |
| `manifest_domains_test`: ceiling | `grant @session.system rw` of `login_keys` (`rights ro`) refused | the ceiling join removed |
| `manifest_domains_test`: F6 | a line stating `read write exec` refused `write_and_exec` | the refusal removed |
| `manifest_domains_test`: twice | `grant users` and `grant @session.system` on one service refused | the line identities compared by class instead of by line |
| `manifest_domains_test`: classes | every user template holds `home` own; the app template does not | `member(T, users)` taking app templates |
| `manifest_domains_test`: holders | a template holding `wifi` `ro` holds `wifi_etc` `ro` though the line says `rw` | the holder's-rights join dropped |
| `manifest_domains_test`: quantities | a `files` line stating `in_flight` refused; a `net` line stating its default refused | the tree-interface rule removed |
| `abi_schema_test` | an interface declaring rights with `write` and `exec` both default is refused | the F6 check of the interface reader removed |
| `manifest_check_test`: connections | each board's derived quotas equal property 20's counts | a pair counted once instead of per instance |
| `erx_app_admit_test` | an app with `needs [data]` holds `data` own and not `net`; with `deny="data"` it holds neither; `gatt` alone gives `ble` | `deny` ignored; `gatt` not implying `ble` |
| `erx_ns_test` | a session holding `bt_state` mounts it at the row's path; `~` gives `/root` for root | `place/1` by name restored: a renamed mount fails |
| `erx_domain_test` | a system-domain tree service's supervisor ends; its grants go `idle` and are installed again | the re-mint skipped |
| `erx_domain_test`: count | an app session with `needs [data, net]` mints exactly four grants | `code_objects` minted twice |

The mint core's exhaustive exploration gains the server-restart
transition for a system-domain tree service, with the invariant that a
record is never `installed` for a server incarnation that has ended.

## Order of work

Each step is one branch, with its tests and seeds, and updates the
owning documents and chapters 10 and 23 of the book in the same branch.

1. **Limits (with `files-p3`).** Tree interfaces take no quantities;
   `reductions` and `period_ns` leave the interfaces, the rows and the
   packed facet record (D4); the files exemption from the restatement
   refusal goes. Tests: quantities rows.
2. **One lifecycle.** A system-domain tree service's grants return to
   `idle` when its supervisor ends and are minted again. Tests:
   `erx_domain_test` restart and the exploration's new transition.
3. **Rights.** Interfaces declare rights and their default; the service
   `rights` ceiling; aliases; `SourceGrants.read_only` and the `rights
   ro` lines go. Tests: ceiling, F6, `abi_schema_test`.
4. **Lines in the service row, parties only.** The `facet` record and
   its `name` label go; `manifest_edit.rb` and the suites' manifest
   generators write lines. The packed grants of each board are compared
   once with those of the parent commit and must be equal. Tests: the
   comparison, with a swapped grantee as its seed; twice.
5. **`users`, `holders`, `mount`.** `HolderDomain`, `ServerOf`,
   `GranteesOf`, `store` and their `WELL_KNOWN` entries go (D5);
   `erx_mf_service` gains the mount string in its reserved field;
   `erx_ns:place/1` and `packages_place/0` go. Tests: classes, holders,
   `erx_ns_test`.
6. **`apps`, `offer`, `parts`, `own`, `confined`.** `files_tree`,
   `WELL_KNOWN`, the hex constants, the apps row's `services`, and the
   packed `packages_facet`, `system_facet` and `app_services` go; the
   `requested` bit; the session plan applies `deny` and `gatt`; package
   grants are own-rooted (D3); `confined` binds templates to
   development builds (D6). Tests: unscoped, confined, no_part,
   `erx_app_admit_test`, the count.
7. **Derived connections.** `connections` leaves the limits records.
   Tests: connections.
8. **Operations are rights.** `operations` becomes the rights of a
   message interface, and a configured server's facet filters them as
   the system domain's does, which lifts the refusal of
   `manifest.rb:4062`. Test: a configured server's facet refuses an
   operation its grant lacks; seed: the filter skipped.
9. **Datalog (D2),** if approved: the grant module becomes the rule
   file above, with the samples of steps 3 to 7 as its tests.

Can wait, with no step here: the inspection steps of
[design-service-namespace.md](design-service-namespace.md#order-of-work),
which remove `served_by` on their own schedule; binding each
interface's checker once instead of per parameter; the console's
undeclared facet of `tools/lib/erx/facet_names.rb:83-90`; and
`system_facet/4`'s clauses, which pick the system domain's own
callbacks and are dispatch, not policy.

## Alternatives considered

* **Grants as top-level records grouped by grantee**, as Plan 9's
  namespace files and Fuchsia's `use` are written. Each grantee's view
  is then one place, but a service's allow-list is spread over the
  file, and every security rule here is a rule about a service's
  holders. The build record gives the per-grantee view for reading.
* **The reviews' `reach` at the service** (one root kind per service).
  `data` needs the system domain's whole grant beside the apps' own
  ones, and the first review's own example overrides `reach` per line, so the
  root is a column of the line and the service says only which parts
  its tree has.
* **The reviews' `always` keyword** for grants every app holds.
  `grant` and `offer` say the same with the app model's own words.
* **Keeping the app template's whole-tree `rx` grants** of `packages`
  and `system` (the alternative to D3). The scope rule then needs a
  third case, a read-only service every app may hold whole, and every
  app reads every other app's package.
* **Keeping `ServerOf` and `HolderDomain`** (the alternative to D5). The
  build would keep proving that `bt_state`'s holder is the Bluetooth
  domain whatever its name, at the cost of two grantee kinds for four
  development stores, three of which the vault's state slots replace.
* **Datalog evaluated in the system domain** for an app's held set.
  The rule is one intersection and one subtraction; an engine in the
  trusted base buys nothing.
* **Genode-style label matching** in place of classes. Precedence of
  prefix and suffix matches is a rule a reader must evaluate; three
  closed classes are not.

## Open decisions

* **D1. The model and the manifest format:** grant and offer lines in
  the service row, three classes, `parts` and `own`, `confined`, the
  rights ceiling and `mount`. Recommendation: approve; every step
  above depends on it.
* **D2. Datalog.** Recommendation: not now; write the Ruby module on
  these relations, and move it to Datalog with
  [plan.md](plan.md#beyond-the-plan)'s manifest-check evaluation if
  that evaluation adopts an engine. Datalog, and the engine, need
  approval.
* **D3. An app's package grant is rooted at its own package.** An app
  no longer reads other apps' packages or the system partition's other
  packages. Recommendation: yes; it narrows authority and removes the
  scope rule's third case.
* **D4. Delete `reductions` and `period_ns` from grants.** They bind
  nothing; they return with the scheduler's admission of facets.
  Recommendation: yes.
* **D5. A development store's holder is named in its line,** not derived
  from the server of `ble` or a domain's name; the build proves what
  the lines say and the generic rules, not "`bt_state` follows the
  Bluetooth domain whatever its name". Recommendation: yes.
* **D6. `confined` limits templates to development builds.** In a
  release build, the system principal's templates lose `media_raw` and
  `login_keys`, which today they may hold in any build.
  Recommendation: yes; a release's system shell gains no raw sectors.

## What changes in the owning documents

| Document | Change on approval |
| --- | --- |
| [design-system.md](design-system.md#the-manifest) | the manifest's services and facets become service rows with lines; property 8's raw and login-key clauses and property 19's derived-row clauses become the refusals above; property 20 derives the quotas |
| [design-packaging.md](design-packaging.md#the-apps-row) | the apps row loses `services`; the offer is the `offer apps` lines; the template's rows by the `requested` bit; package grants rooted own |
| [design-app-model.md](design-app-model.md#what-an-app-holds) | the offer, request and deny stated as the rules here |
| [design-abi.md](design-abi.md) | interfaces declare rights and their default; tree interfaces take no quantities; `files_tree` and the rights enums go |
| [design-files.md](design-files.md) | a grant's root is `whole` or `own`; mounts come from the service row |
| [design-service-namespace.md](design-service-namespace.md#who-reads-it) | coverage reads the one record, as it states; no change of rule |
| [design-bluetooth.md](design-bluetooth.md), [design-ssh.md](design-ssh.md), [design-wifi.md](design-wifi.md) | each store's holder is its line |
| book chapters 10 and 23 | the manifest's grants as one relation |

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

The two simplicity reviews this design starts from are kept outside the
tree, at `~/erxos-scratch/grant-model/fable.md` and `astra.md`.
