# The work tracker

The work tracker is a set of Datalog facts in the tree that say what
open work there is, what each piece waits on, which exit criterion of
[plan.md](plan.md) it serves, which ideas about it were tried and how
each came out, and which question waits on the user. A small rules file
derives the views from those facts, and `tools/track` prints them. It
reads only files of the tree; it knows nothing of git, worktrees, gates,
branches or agents.

What it answers, from any checkout:

* what blocks a milestone: the open items that serve its exit criteria,
  and every open item they wait on;
* which exit criteria no open item serves and no test has met;
* what waits on the user, with the question;
* what can be worked on now: open, not deferred, waiting on nothing and
  asking nothing;
* for an issue under investigation, every idea about it, its verdict and
  the evidence, and whether the issue has run out of ideas.

The user's words: "where is our tracking db in the repo? Why does
tracker know about git etc? I einvisioned something simpler -- just a
.dl (or set of .dl) files in the main repo". Two earlier decisions still
shape it: ideas about an issue are tracked with their verdicts ("use it
to track hypothesis as well: like if we chasing some issue, track all
ideas we have and then mark refuted ones, or implemented"), and a closed
item keeps a closing fact instead of disappearing ("why don't we keep
closed ones too").

## The construction

The facts are the tracker. A change that adds, closes, defers or
re-plans work edits the facts in the same commit as the work, so landing
the commit is the update and git history is the journal. Nothing else
stores tracker state, so nothing can disagree with it, and the views are
as current as the checkout they are read from.

What changes from minute to minute (which agent holds which branch,
which gate is running, which branch waits to land) is not a fact about
the project. It stays out of the tree: kept in the tree it would churn
commits and be stale on every branch but one. The session keeps it
itself.

So the tracker is the facts, one rules file and a module of erXos's
own host tooling. It has no store outside the tree, no write command,
no project adapter, no repository of its own to vendor and no skill
file: Strata, which the tree carries, is the only thing it builds on.

## Where the facts live

* `docs/track/*.dl`: the facts, one file per area, named after the
  design document the work concerns (`wifi.dl` for
  [design-wifi.md](design-wifi.md), `files.dl` for
  [design-files.md](design-files.md)), and `release.dl` for work that
  belongs to no one design. One file per area keeps parallel branches
  out of each other's files, and one block per item keeps a conflict,
  when there is one, to a hunk. The file an item sits in means nothing
  to the rules: ids are unique across all files.
* `tools/lib/erx/track.dl`: the rules, beside `grants.dl`.
* `tools/lib/erx/track.rb`: the module that reads plan.md's criteria,
  builds the Strata database, checks it and prints the views.
* `tools/track`: the command, a few lines that call the module.

The facts are erXos-authored sources and ASCII-only, under the same
`make check` rule as the rest (whether `SourceText` already counts
`.dl` files as sources is unverified; the implementation makes it so).

An item, with everything about it in one block (Strata's blocks, R21 of
[LANGUAGE.md](../tools/strata/LANGUAGE.md): an inner fact takes the
head's id as its first column):

```
# docs/track/files.dl
item(id: :file_call_cost, title: "file calls cost 50-200x Linux's", severity: :high) {
  idea(name: :h6, claim: "sent/2's monitor and demonitor each wake the storage domain",
       verdict: :confirmed, evidence: "crossing-legs 2026-12-07: the make_ref hack saves 15-17 us per remote call").
  idea(name: :h5, claim: "the Pi is ~12x HVF because session and storage run the emu interpreter",
       verdict: :refuted, evidence: "emu-vs-jit 2026-12-07: the JIT speeds /tmp less on the Pi than under HVF").
  asks(question: "one monitor per remote grant, or the demonitor riding the next frame?").
}

# docs/track/wifi.dl (ordered_stop is an item of docs/track/domains.dl)
item(id: :wifi_rejoin, title: "Wi-Fi rejoins on the first try after a reboot", severity: :high) {
  serves(criterion: "wifi").
  needs(on: :ordered_stop).
}
```

Evidence names a run by its record in the history repository, never by
pasting the data.

## The relations

```
# Closed sets: a value outside them is a Dangling finding.
relation severity(name: symbol).
severity(name: :critical). severity(name: :high).
severity(name: :medium).   severity(name: :low).
relation closing(name: symbol).
closing(name: :done). closing(name: :dropped). closing(name: :superseded).
relation verdict(name: symbol).
verdict(name: :untested). verdict(name: :confirmed). verdict(name: :refuted).
verdict(name: :inconclusive). verdict(name: :implemented).

# Derived from plan.md by the module, never written by hand.
relation criterion(id: string, milestone: string) lone per id.

# Stated in docs/track/*.dl.
relation item(id: symbol, title: string, severity: severity) lone per id.
relation closed(item: item, as: closing, note: string) lone per item.
relation deferred(item: item, to: string) lone per item.
relation needs(item: item, on: item).
relation serves(item: item, criterion: criterion).
relation asks(item: item, question: string) lone per item.
relation idea(item: item, name: symbol, claim: string, verdict: verdict,
              evidence: string) lone per (item, name).
relation met(criterion: criterion, by: string) lone per criterion.
```

Most of the checks the tracker needs are these declarations, which
Strata enforces without a rule:

* an id stated twice, in one file or two, is a `Duplicate` (`lone per
  id`);
* a `needs`, `serves`, `idea`, `closed`, `asks` or `met` that names an
  unknown item or criterion keyword is `Dangling`, because those columns
  are typed by the `item` and `criterion` domains;
* a severity, closing or verdict outside its set is `Dangling`;
* an item closed twice, deferred twice or asking two questions, or two
  ideas of one item with one name, is a `Duplicate`.

`closed` keeps a finished item with how it ended: `done` with the
commit or test that did it, `dropped` with why, `superseded` with the id
of what replaced it. `deferred` keeps an open item out of the ready view
until a milestone or a condition, named in words. Every other state is
derived:

```
relation open(item: item).
open(item: id) if item(id:), not closed(item: id).

relation waits(item: item, on: item).
waits(item:, on:) if open(item:), needs(item:, on:), open(item: on).
relation blocked(item: item).
blocked(item:) if waits(item:).

relation ready(item: item).
ready(item:) if open(item:), not blocked(item:), not deferred(item:), not asks(item:).

relation on_user(item: item, question: string).
on_user(item:, question:) if open(item:), asks(item:, question:).

# What holds a milestone up: open items serving its criteria, and what they wait on.
relation holds_up(item: item, milestone: string).
holds_up(item:, milestone:) if open(item:), serves(item:, criterion: c), criterion(id: c, milestone:).
holds_up(item: on, milestone:) if holds_up(item:, milestone:), waits(item:, on:).

# Criteria no open item serves and no test has met.
relation served(criterion: criterion).
served(criterion:) if serves(item:, criterion:), open(item:).
relation unplanned(criterion: criterion, milestone: string).
unplanned(criterion: id, milestone:) if criterion(id:, milestone:), not served(criterion: id), not met(criterion: id).

# An open item out of ideas: it has ideas, and none is untested, confirmed or implemented.
relation hopeful(item: item).
hopeful(item:) if idea(item:, verdict: :untested).
hopeful(item:) if idea(item:, verdict: :confirmed).
hopeful(item:) if idea(item:, verdict: :implemented).
relation out_of_ideas(item: item).
out_of_ideas(item:) if open(item:), idea(item:), not hopeful(item:).

# Two constraints, each against a wrong answer the views would give.
relation after(item: item, on: item).
after(item:, on:) if needs(item:, on:).
after(item:, on:) if after(item:, on: mid), needs(item: mid, on:).
forbid needs_cycle if after(item: x, on: x).

relation gone(item: item).
gone(item:) if closed(item:, as: :dropped).
gone(item:) if closed(item:, as: :superseded).
forbid needs_gone if open(item:), needs(item:, on:), gone(item: on).
```

`needs_cycle` refuses work that could never become ready. `needs_gone`
refuses an open item that waits on dropped or superseded work: without
it the item would turn ready as if what it needed had been done. The
commit that drops or replaces an item therefore re-points or closes what
needed it, or fails `make check`. A dependency on a `done` item is met.

Ids are Strata names, `[a-z][a-z0-9_]*`. A closed item keeps its id, so
an id is never reused.

## Exit criteria

[plan.md](plan.md) is the one source of the criteria. Its rule "Exit
criteria have keywords" gives each criterion of a tracked milestone a
keyword, unique in the document, that survives edits to the criterion's
words. The module reads them into `criterion` rows: in the list that
follows a `**Exit criteria.**` lead-in, a top-level item that opens
`* **keyword.**` is a criterion, and its milestone is the text before
the colon of the `## ` heading above it (`## 0.2: The first release, a
development build` gives `0.2`). The reader is one pass over the lines
with one flag and validates nothing: a keyword it skips is unknown, so a
`serves` naming it is `Dangling`, and a keyword stated twice is a
`Duplicate`. Keywords keep plan.md's hyphens (`first-boot`), which is
why the column is a string.

A criterion is met when a test shows it: `met(criterion: "doom", by:
"...")` names that test. Criteria are never copied into a `.dl` file.

## The command

`tools/track` is read-only and has two forms.

* `tools/track` checks the facts and prints the views: on the user
  (each item with its question), ready, what holds up each milestone,
  unplanned criteria, and out of ideas. One line per item, `id severity
  title`, sorted by severity and then id.
* `tools/track ID` prints one item: its title, severity, whether it is
  open, deferred or closed and how, the criteria it serves, what it
  needs with each one's state, what needs it, its question, and its
  ideas with verdict and evidence.

Both run the check first and print no view when it has a finding: a
view of facts that break a rule would answer wrongly. Any other question
is answered by reading or grepping the facts.

There is no write command. An item is added, closed, deferred or
re-planned by an ordinary edit, by hand or by an agent, in the commit
that does the work; the check at the landing gate catches a bad edit.

## Concurrency and failure

There is no shared state and no lock: each checkout reads its own
files. Two branches that add items in the same area touch different
lines. Two that each add the same id pass alone and fail together, as a
`Duplicate`, on the rebased tip's landing gate, where the second is
renamed. A branch's closing of an item shows on master when the branch
lands, which is when it is true there.

## Relation to TODO.md

Every piece of open work lives in exactly one place. The tracker holds
an item when it needs a fact only the tracker can state: it serves an
exit criterion, waits on another item, carries ideas, or asks the user.
Everything else, a bug or a planned feature that is simply open, with a
severity and a description, stays in [TODO.md](../TODO.md) and its
category documents. When a TODO.md item gains such a fact, it moves: the
commit deletes its bullet and adds its `.dl` block with the same
severity. Prose that does not fit a title stays in the design or
category document of the item's area.

This narrows TODO.md from "the index of open work outside the roadmap"
to that index less the work the tracker holds; it is the first open
decision below.

## The check

`make check`'s `erx check` runs `Erx::Track.check(root:)`, as it runs
the architecture-terms and Fiasco-downsides checks: it reads plan.md's
criteria and every `docs/track/*.dl`, builds the database with
`tools/lib/erx/track.dl`, and fails on any finding, printing each as
Strata does (`file:line:column: message`, escaped). `tools/track` calls
the same function before any view, so there is one check.

Cost: one Ruby step inside `erx check` that reads each facts file and
plan.md once and evaluates one Strata program over a few hundred rows,
with no subprocess, no git and no network. It is unmeasured; Strata
loaded the grant program in 11.3 ms on the development host
([design-grants.md](design-grants.md)), so the step is expected to be
far below the landing gate's other costs.

## Refusals and errors

| Condition | Result |
|---|---|
| a facts file does not parse, or states a relation a facts file may not state | the Strata error, `file:line:column: message`; exit status 1, no view |
| a finding: duplicate id, dangling item or criterion, value outside a closed set, `needs_cycle`, `needs_gone` | every finding printed; exit status 1, no view |
| `tools/track ID` with no such item | `track: no item ID`; exit status 1 |
| more than one argument | the usage line; exit status 1 |
| `docs/plan.md` unreadable | `track: cannot read docs/plan.md`; exit status 1 |

## Tests

`test/host/track_test.rb` calls `Erx::Track.check(root:)` and the
command's printing on fixture roots it writes (a short `docs/plan.md`
and a few `docs/track/*.dl`), so the file glob and the plan reader run as
they do on the tree. Each case has a seeded fault that must make it
fail.

| Case | Passes when | Seeded fault that must fail it |
|---|---|---|
| plan reader | the `0.2` list's keywords become rows with milestone `0.2`, and a lower-case bold list item outside an exit-criteria list does not | the lead-in flag dropped, so the stray item becomes a criterion |
| unknown criterion | `serves(criterion: "wfi")` gives one `Dangling` at its line | `serves.criterion` declared `string` |
| duplicate id | one id in two area files gives one `Duplicate` | the glob reads one file only |
| cycle | `a` needs `b` needs `a` gives `needs_cycle` | the recursive `after` rule deleted |
| needs gone | an open item needing a dropped one gives `needs_gone`; needing a done one gives nothing | `gone` loses its `dropped` rule |
| views | of a ready, a blocked, a deferred and an asking item only the first is ready; an item that a criterion's item waits on holds up the milestone | the recursive `holds_up` rule deleted |
| out of ideas | an item with refuted and inconclusive ideas is listed; one with an untested idea is not | `hopeful` loses its `untested` rule |
| refusal | with a finding, the command prints it, prints no view and exits 1 | the views printed before the check |

The tree's own facts are checked by `make check` itself.

## Open decisions

1. **TODO.md's role.** The tracker holds only work with a criterion, a
   dependency, ideas or a question, and such items move out of TODO.md
   (above); the alternative is to move all of TODO.md into `.dl` files.
   Recommendation: the split. TODO.md's bullets carry prose, links and
   context that Datalog strings carry badly, and few of them need a
   dependency or a criterion; the tracker earns its place on the work
   that does. CLAUDE.md's description of TODO.md, the user's to edit,
   would gain a clause naming `docs/track`.
2. **The landing gate for a facts-only commit.** Recording a verdict or
   a question is a commit, and under the landing gate it costs a full
   `make check`, though a commit that changes only `docs/track/*.dl` can
   affect nothing but the tracker's check. Recommendation: such a commit
   lands on `tools/track`'s exit status alone. This relaxes a CLAUDE.md
   rule, so it is the user's.
3. **The CLAUDE.md line.** Recommended wording: "The session reads
   `tools/track` at each tick. A commit that adds, closes, defers or
   re-plans work edits `docs/track` in the same commit, and a brief
   names the item its work serves."

## Related documents

* [plan.md](plan.md): the exit criteria and their keywords.
* [TODO.md](../TODO.md): open work the tracker does not hold.
* [LANGUAGE.md](../tools/strata/LANGUAGE.md): Strata's facts, blocks,
  declarations and findings.
* [design-grants.md](design-grants.md): the other Strata program of the
  tree.
