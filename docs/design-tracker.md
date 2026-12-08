# The work tracker

The work tracker keeps erXos's working state outside any conversation.
Its centre is the loop by which work is actually done: an issue or a
goal, the ideas about it, the test that settles each idea, the idea's
state and the evidence for it, and the work that carries out an idea
that held. Around that loop it keeps who holds what, what waits on what,
what waits on the user, which branches wait on a gate, what was promised,
and which exit criteria of the current milestone nobody has taken.

It has three parts. A **generic core**, which knows nothing of erXos: a
Strata program, a command, `track`, and a store format, usable in any
git project with Ruby and Strata alone. It is developed in a repository
of its own, `~/projects/strata-track`, and erXos carries it at
`tools/track/`, as it carries Strata. A **project adapter**, a small
Ruby file through which a project tells the core where its exit criteria
and gate verdicts come from; erXos's is the first. And a **Claude Code
skill**, `SKILL.md`, that teaches any session the workflow.

The requests it answers, verbatim: "ok we seem to be losing work items
to compaction. Can you design a tracker using vendored Strata to track
all workstreams, milestones, dependencies between them, hypothesis and
so on?"; "use it to track hypothesis as well: like if we chasing some
issue, track all ideas we have and then mark refuted ones, or
implemented"; "Build whole design around that"; "Ideally I want you to
create some skill file too I can reuse in other projects -- so make it
generic".

## The problem

The work is driven by one long-running session that starts background
agents (implementers, design writers, reviewers) and landing gates, each
in a git worktree. The session's context is summarized from time to
time, and whatever the summary drops is gone. What gets lost:

* the ideas already tried on an issue, and which of them failed, so an
  idea is tried twice;
* follow-ups promised to the user, and questions put to the user;
* branches whose agent has finished and that wait for a gate, or whose
  gate has passed and that wait to land;
* findings an agent left open in its report;
* exit criteria that nobody is working on. The 0.2 exit criterion for
  Wi-Fi ([plan.md](plan.md#02-the-first-release-a-development-build))
  had nobody on it, and nothing showed it.

A notes file the session writes holds only what someone remembered to
write, so it can never say that nobody wrote anything about the Wi-Fi
criterion. Absence is visible only against an independent list of what
must exist: the project's exit criteria, git's worktrees and branches, a
gate's own summary. The tracker joins its store with those lists at
every run.

Two investigations run through this document as examples:

* **File calls.** A file call costs 50 to 200 times Linux's. The split of
  a call into measured legs is in progress. Package 3 expected the
  `/data` stat to account for most of a call's 80 us; it moved the call
  from 134.8 to 129.8 us, so that idea is refuted.
* **Wi-Fi on the board.** 0.2's Wi-Fi criterion has a gap in WPA2 and
  WPA3 joins on the Pi 4. One idea is that the guest network isolates
  its clients, which is why the ping fails. WPA3 waits on whether the
  pinned firmware raises the SAE events at all, which is unverified
  ([design-wifi.md](design-wifi.md#facts-this-design-does-not-have), F8).

## What it answers

At every loop tick the session runs `track` and reads its answer;
nothing else needs to survive a compaction. The first three are what the
session reads first:

1. For each open issue: every idea, with its state and evidence; who is
   testing which; which are untested; and whether every idea has failed,
   so the issue needs new ones.
2. What can start now, untested ideas included.
3. What waits on the user.
4. What is blocked, and on what; which dependencies broke because what
   they needed was dropped or refuted.
5. Which exit criteria of the current milestone nobody holds, and which
   changed since someone took them.
6. Which branches wait on a gate, and each gate's verdict.
7. What was promised to the user, and which promise is overdue.

It does not schedule, prioritize, start agents, change state by itself
or notify anyone; the session decides and acts.

## The construction

**One kind of thing, the item, and one closed set of states.** An issue,
an idea, a piece of work, a workstream, a question to the user and a
promise are all items. What makes an item one or the other is a fact
about it, not a kind:

* an item **under** another belongs to it: an idea to its issue, a piece
  of work to the idea it carries out or the stream it is part of;
* an item with a **test** is an idea: its title is the claim, the test is
  what settles it;
* an item **held** by the user is a question waiting on the user;
* an item that is **promised** was promised to the user.

The only status ever written is an item's **state**, from one closed set
whose meaning is a table in the program ([The states](#the-states)). An
item with no state is open. Everything else (held or free, blocked or
ready, waiting for a gate or landed, untested, overdue, needing ideas)
is a view: a Strata rule over the store and over facts read fresh from
the world at each run. Nothing derived is stored, so no answer can go
stale.

Closed items stay in the store with their state, its evidence and its
time. That is what lets the tracker say which ideas were refuted, keep a
refuted idea visible to everything that depended on it, and reopen an
item by deleting its state.

Several mechanisms become unnecessary:

* **No separate hypothesis concept.** An idea is an item with a test;
  testing it is holding it; settling it is giving it a state. The work
  that carries out a confirmed idea is an item under the idea.
* **No status field beyond the closed set.** Held, blocked, ready, to
  gate, landed and untested follow from the holder, the dependencies and
  git.
* **No copy of the roadmap.** The project's exit criteria are read at
  every run through its adapter; the store holds only which item serves
  which criterion and which criteria are met.
* **No record of landing or of a verdict.** git says whether a branch has
  landed; the gate's own summary says how it went.
* **No journal.** A closed item keeps its evidence; the store's history
  is the history repository's commits.

The property this buys has two halves. **Every item that is not closed
appears in the tick**: one under another is listed under it, and every
other is held, blocked, deferred, has items under it, waits for a gate,
has landed or gone, or is ready, ready being defined as the rest, so
the list cannot miss a case. **Every gap the world shows appears too**:
a criterion of a current milestone that no item serves and nobody marked
met, and a worktree no item names, are views of their own.

## The states

| State | For | Meaning | A dependency on it | In the views |
| --- | --- | --- | --- | --- |
| (none) | any | open | waits | its holder's section, Blocked, Ready, or under its issue |
| `deferred` | any | set aside; the evidence says until when: a milestone or a condition | waits | Deferred; never Ready; it still covers the criteria it serves; items under it are parked with it |
| `done` | work | finished; the evidence is a commit or a record | met | only under an open issue, as a count |
| `dropped` | any | will not be done; the evidence is the reason | broken | under its open issue |
| `superseded` | any | replaced by another item, which `replaced` names | broken | under its open issue |
| `confirmed` | idea | the test held; the evidence is the record | met | under its open issue |
| `implemented` | idea | a confirmed fix that landed; the evidence is the commit | met | under its open issue |
| `refuted` | idea | the test failed; the evidence is the record | broken | under its open issue |
| `inconclusive` | idea | the test settled nothing; the evidence is the record | broken | under its open issue |

Derived states of an open item, shown in the views: **testing** or
**held** (an agent, a gate or the user has it), **waits** (blocked),
**untested** (an idea nobody holds and nothing blocks), **parked** (under
a deferred item).

A closed item is never in Ready, never on the user's queue and covers no
criterion: a criterion stays covered only by a pending item that serves
it or by `met`. A deferred or parked item has no holder
(`held_not_active`), so a deferred question leaves the user's queue
until it is reopened. One more written mark, `complete`, says that the
work on an item's branch is finished; it is not a state, because the
item stays open until it lands and is closed.

A **broken** dependency stays in the Broken section, naming the state and
its evidence, and keeps its item blocked until the session drops the
dependency, points it at the successor, or reopens what it needed. So a
refuted idea stays visible to everything that depended on it, and nothing
proceeds on a premise that failed without someone deciding so.

Transitions are free: any state follows any other by one write that
drops the old state row and adds the new one, and reopening is dropping
it. The workflow's usual paths are open to a closing state, open to
deferred and back, a closing state back to open, and confirmed to
implemented. The command does not restrict the order, because no order
of states is unsafe: each state row stands on its own evidence, and the
history of an item's states is the store's commit history.

## Where things live

| What | Where | Who changes it |
| --- | --- | --- |
| The core: `track.dl`, the command `track` (`tools/track/exe/track`), `lib/`, `SKILL.md` and `LICENSE` | `tools/track/`, imported from the core's repository, `~/projects/strata-track`, with `tools/track/ORIGIN.md` | commits of the core's repository only; the tree takes them by re-importing ([The core's source](#the-cores-source)) |
| The core's tests | the core's repository only; the import does not carry them | that repository's commits |
| Strata, the engine | `tools/strata/`, as [design-grants.md](design-grants.md#the-rules) carries it; the core loads it with `require` | as design-grants.md states |
| erXos's adapter | `tools/lib/erx/track_adapter.rb` beside the core, outside the imported directory; tests in `test/host/track_adapter_test.rb` | ordinary branches, gated as host tooling |
| Milestones and exit criteria | [plan.md](plan.md), read from `master` | the roadmap's own edits |
| Gate summaries | each gate's log directory | the session's gate script |
| Decisions, open work outside the roadmap, suspected costs | the design documents, [TODO.md](../TODO.md), [todo-performance.md](todo-performance.md), cited by an item's title or evidence, never read | as today |
| The store | `~/erxos-history/track/`, named by `git config track.store` | `track` only |

A project names its store and its adapter in its git configuration,
which every worktree of a clone shares:

```
git config track.store /Users/NAME/erxos-history/track
git config track.adapter tools/lib/erx/track_adapter.rb
```

`track.store` is an absolute path and is required. `track.adapter` is
relative to the main worktree, and the adapter is loaded from there, so
every writer in every worktree runs one copy of it, and the same holds
for the command: sessions and agents run the main worktree's
`tools/track/exe/track`; without it, the core
works on manual items only. The store's place is personal (it names a
developer's history repository), which is why it is configuration and
not a file in the tree.

The store lives outside the project's tree because it changes dozens of
times an hour, every agent must write the one copy while a file in the
tree has one copy per worktree, and it names agents and local paths that
mean nothing to another developer, who keeps a store of their own. It
holds no logs or raw run data; it points at records where they are.

The store is a directory of two files:

* `facts.dl`, a Strata facts source that `track` writes whole and
  sorted, with `Strata.dump`;
* `lock`, the lock writers hold.

The directory must exist; `track` never creates it, so a mistyped path
is refused instead of reading as an empty tracker. At every run `track`
resolves the directory to its real path and refuses it when it lies
within any worktree of the repository, the main one included, as
`git worktree list` gives them, each resolved the same way. It opens
`facts.dl` and `lock` without following a symbolic link and refuses
either if it is not a regular file. So no configuration, mistaken or
not, makes it write into a tree.

### The core's source

The core is a project of its own, under BSD-2-Clause like the
project's other own repositories, so other projects can reuse it the
way erXos reuses Strata. erXos carries it in the tree at `tools/track/`,
as it carries Strata at `tools/strata/`. That is an accepted exception to
"Tools and test oracles stay out of the tree": the core is a tool erXos
edits through its own repository, so it is vendored, not fetched at a
pinned commit. The directory holds
`exe/`, `lib/`, `track.dl`, `SKILL.md` and `LICENSE` of one commit of
the core's repository, and an `ORIGIN.md` beside them that records the
repository, the commit and the SHA-256 of the archive that was imported.
The core's tests stay in its repository.

There is one source. A change to the core is made in the core's
repository, with its tests, and committed there; erXos then takes it by
re-importing: `git archive` of that commit, the new SHA-256, the
directory replaced whole and `ORIGIN.md` updated, in one commit of its
own. Nobody edits a file under `tools/track/` in place, since the next
re-import would erase the edit. The adapter is erXos's and is edited in
the tree, which is why it sits outside `tools/track/`.

The core finds Strata through `require`, so erXos's copy at
`tools/strata/lib` is the engine it runs on; the core's own repository
names the Strata commit its tests were run against. `SKILL.md` is linked
into `~/.claude/skills/track` from `tools/track/` or from the core's
repository, whichever the developer prefers.

## The adapter

An adapter is a Ruby file that defines a module `TrackAdapter` with up to
three methods. Each is optional; the core's default stands for a missing
one.

| Method | Returns | Default |
| --- | --- | --- |
| `trunk` | the branch work lands on | `"main"` |
| `criteria(show)` | an array of `[id, milestone, location, text]`, one for each exit criterion of each tracked milestone; `show.call(path)` gives a file's text on the trunk, so the adapter starts no process | none |
| `verdict(gate)` | `[state, commit]` for the gate a `gate` hold names: `state` is `:passed`, `:failed`, `:running` or `:missing`, and `commit` the commit the gate tested, or `""` before it is known | `[:unknown, ""]` |

The adapter is plain Ruby: it depends on neither the core nor Strata, so
its tests run in the project's own test suite. A failure in loading it,
in `trunk` or in `criteria` (an error it raises, an `exit` it calls, a
stack it overflows, a value out of shape) is reported by `track` as a
refusal naming the adapter, with the first line of the error's message.
The same failure in `verdict` is that gate's alone: its verdict is
`unknown`, and the tick shows it on its own line, `gate NAME: unknown
(no verdict: REASON)`, the reason the message's first line cut to 200
characters, while the rest of the tick is as usual, so no gate hides
the others and none is shown with a verdict it was not given. The core turns each criterion's text into a digest, the first 16
hexadecimal digits of the SHA-256 of the text with every run of
whitespace made one space, so rewrapping a criterion changes nothing and
changing a word changes its digest.

### erXos's adapter

`trunk` is `master`.

`criteria` reads `docs/plan.md` from `master`. plan.md states the
keyword syntax its exit criteria use, under "Exit criteria have
keywords" among its opening rules; in short:

* a milestone is a `##` section, its id the heading up to the first
  colon or the whole heading (`0.2`, `M5`, `1b-I`); a `###` section
  belongs to the `##` above it;
* a milestone is tracked when its `**Exit criteria.**` lead-in is
  followed by a list whose items open with a keyword: the keyword in
  bold with a full stop, `* **wifi.** 1b-I's part (f), Wi-Fi, passes its
  tests: ...`;
* a keyword is a lower-case letter followed by lower-case letters,
  digits and hyphens, and is unique across plan.md;
* the criterion's text is the item after its keyword, and its location
  `docs/plan.md:LINE`.

It refuses, naming the lines: a tracked milestone with a top-level
criterion that has no keyword; a keyword that appears twice; a keyword
item that is no criterion of an exit-criteria list, so none is dropped
unseen. A milestone
with no keyword on any criterion is simply not tracked. A host test
reads the checked-in plan.md through the adapter in `make check`, so an
edit that breaks a keyword fails the landing gate rather than the next
tick.

A gate hold's name is the gate's log directory, an absolute path that
the session gives the gate script and records in the hold, so no
directory is written into the adapter. `verdict` reads `gate.out` there,
the gate script's summary, refusing it when the file itself is a
symbolic link or not a regular file and reading at most 1 MiB of it.
The gate script writes `commit: passed SHA` as its first line, the commit it
tests after its rebase; one line per finished step, `NAME: passed LOG` or
`NAME: FAILED LOG`; and `gate: passed` as its last line, after every
step, `make check` and every QEMU suite included. The verdict is:

* `failed` when any step failed;
* `passed` when the `gate: passed` line closes a summary that opens
  with its one commit line;
* `running` when the file exists and neither holds;
* `missing` when there is no `gate.out`.

A gate that dies without its last line stays `running`, and its hold
turns stale. This is the one statement of a gate's verdict: the landing
script's check before landing calls this method instead of restating it.
Which suites a gate runs is the session's choice by the rule of the
landing gate, and each suite that ran is a step line in the summary; the
tracker does not judge the choice.

## The relations

### The store

| Relation | Meaning |
| --- | --- |
| `item(id, title)` | an item; the title is one line of at most 120 characters, the claim for an idea |
| `under(item, of)` | the item belongs to `of`: an idea to its issue, work to its idea or stream; at most one |
| `test(item, by)` | the item is an idea; `by` is the test or measurement that settles it |
| `needs(item, on)` | the item cannot go on until `on` is met |
| `held(item, by, name, since)` | who has the item: `by` is `agent`, `gate` or `user`; `name` is the agent's name, the gate's name for the adapter, or where the question was put; at most one |
| `branch(item, name)` | the git branch that carries the item's work; at most one |
| `complete(item)` | the work on the item's branch is finished and ready for a gate |
| `state(item, is, by, at)` | the item's state, its evidence and when it was given; at most one |
| `replaced(item, by)` | the item that superseded this one |
| `serves(item, criterion, text)` | the item works toward an exit criterion, as its text read when the row was written |
| `met(criterion, by, text)` | the criterion holds, as its text read then; `by` is the evidence |
| `promised(item)` | the item was promised to the user |
| `due(item, at)` | the date promised, where one was |
| `current(milestone)` | a milestone the work is ordered toward |

Item ids are Strata names (`file_calls`, `wifi_board`). A branch,
criterion or milestone is a string, because it names something outside
the store whose existence the store does not control.

### The world, read at every run

| Relation | Read from |
| --- | --- |
| `criterion(id, milestone, at, text)` and `milestone(id)` | the adapter's `criteria`; `text` is the digest |
| `ref(name, tip, ahead)` | `git for-each-ref --format='%(refname:short) %(objectname) %(ahead-behind:TRUNK)' refs/heads` |
| `worktree(path, branch)` | `git worktree list --porcelain`, the linked worktrees; a detached one has the branch `""` |
| `verdict(gate, state, commit)` | the adapter's `verdict`, once for each gate hold |
| `clock(now, stale_before)` | the host's clock in UTC; `stale_before` is six hours before `now` |

These are never written to the store. They carry no uniqueness clauses
and no constraint reads them alone, so nothing the world says can make a
finding that hides every view; a mismatch between the world and the
store is a view.

## The rules

The program is the one implementation of the rules; no Ruby restates
them. It is written in Strata's language
(LANGUAGE.md of strata-datalog, cited by rule number). Times are
integers `YYYYMMDDHHMM` in UTC, written below as `T`, which stands for
the interval `200001010000..299912312359`.

```
# Closed sets.
relation holder(kind: symbol).
holder(kind: :agent).
holder(kind: :gate).
holder(kind: :user).

relation gate_state(name: symbol).
gate_state(name: :passed).
gate_state(name: :failed).
gate_state(name: :running).
gate_state(name: :missing).
gate_state(name: :unknown).

# Every state: which items it fits, and what it makes of a dependency on
# the item. Only a state whose dependency waits leaves the item pending.
relation kind(name: symbol, fits: symbol, dependency: symbol).
kind(name: :deferred,     fits: :any,  dependency: :waits).
kind(name: :done,         fits: :work, dependency: :met).
kind(name: :dropped,      fits: :any,  dependency: :broken).
kind(name: :superseded,   fits: :any,  dependency: :broken).
kind(name: :confirmed,    fits: :idea, dependency: :met).
kind(name: :implemented,  fits: :idea, dependency: :met).
kind(name: :refuted,      fits: :idea, dependency: :broken).
kind(name: :inconclusive, fits: :idea, dependency: :broken).

# The store.
relation item(id: symbol, title: string) lone per id.
relation under(item: item, of: item) lone per item.
relation test(item: item, by: string) lone per item.
relation needs(item: item, on: item).
relation held(item: item, by: holder, name: string, since: T) lone per item.
relation branch(item: item, name: string) lone per item.
relation complete(item: item).
relation state(item: item, is: kind, by: string, at: T) lone per item.
relation replaced(item: item, by: item) lone per item.
relation serves(item: item, criterion: string, text: string).
relation met(criterion: string, by: string, text: string) lone per criterion.
relation promised(item: item).
relation due(item: promised, at: T) lone per item.
relation current(milestone: string).

# The world.
relation milestone(id: string).
relation criterion(id: string, milestone: string, at: string, text: string).
relation ref(name: string, tip: string, ahead: integer).
relation worktree(path: string, branch: string).
relation verdict(gate: string, state: gate_state, commit: string).
relation clock(now: T, stale_before: T).

# What an item is, and whether it still stands.
relation nature(item: item, is: symbol).
nature(item: i, is: :idea) if test(item: i).
nature(item: i, is: :work) if item(id: i), not test(item: i).

relation closed(item: item).
closed(item: i) if state(item: i, is: k), kind(name: k, dependency: d), d != :waits.

relation pending(item: item).
pending(item: i) if item(id: i), not closed(item: i).

relation parked(item: item).
parked(item: i) if state(item: i, is: :deferred).
parked(item: i) if under(item: i, of: w), parked(item: w).

relation active(item: item).
active(item: i) if item(id: i), not state(item: i), not parked(item: i).

relation within(item: item, of: item).
within(item: i, of: w) if under(item: i, of: w).
within(item: i, of: w) if under(item: i, of: v), within(item: v, of: w).

# An item waits on a pending item it needs, on what the item it belongs
# to waits on, and on every pending item under one it waits on.
relation waits(item: item, on: item).
waits(item: i, on: j) if needs(item: i, on: j), pending(item: j).
waits(item: i, on: j) if under(item: i, of: w), waits(item: w, on: j).
waits(item: i, on: j) if waits(item: i, on: w), under(item: j, of: w), pending(item: j).
waits(item: i, on: j) if waits(item: i, on: k), waits(item: k, on: j).

relation broken(item: item, on: item, as: kind).
broken(item: i, on: j, as: k) if
  active(item: i), needs(item: i, on: j), state(item: j, is: k),
  kind(name: k, dependency: :broken).

relation blocked(item: item).
blocked(item: i) if active(item: i), waits(item: i).
blocked(item: i) if broken(item: i).

# What blocks an item first: what it waits on that can move now.
relation has_pending(item: item).
has_pending(item: w) if under(item: i, of: w), pending(item: i).

relation waits_first(item: item, on: item).
waits_first(item: i, on: j) if
  waits(item: i, on: j), not blocked(item: j), not has_pending(item: j).

# Nobody has it, nothing stands in its way, nothing under it is pending.
relation idle(item: item).
idle(item: i) if
  active(item: i), not held(item: i), not blocked(item: i), not has_pending(item: i).

relation to_gate(item: item, branch: string).
to_gate(item: i, branch: b) if
  idle(item: i), complete(item: i), branch(item: i, name: b),
  ref(name: b, ahead: a), a > 0.

relation landed(item: item, branch: string).
landed(item: i, branch: b) if
  active(item: i), complete(item: i), branch(item: i, name: b), ref(name: b, ahead: 0).

relation gone(item: item, branch: string).
gone(item: i, branch: b) if active(item: i), branch(item: i, name: b), not ref(name: b).

# Ready is the rest, so no idle item can fall between the views.
relation ready(item: item).
ready(item: i) if
  idle(item: i), not to_gate(item: i), not landed(item: i), not gone(item: i).

relation untested(item: item).
untested(item: i) if ready(item: i), test(item: i).

# An issue needs new ideas when it has ideas and every one has failed.
relation failed(item: item).
failed(item: i) if state(item: i, is: k), kind(name: k, dependency: :broken).

relation hopeful(item: item).
hopeful(item: w) if under(item: i, of: w), test(item: i), not failed(item: i).

relation has_idea(item: item).
has_idea(item: w) if under(item: i, of: w), test(item: i).

relation needs_ideas(item: item).
needs_ideas(item: w) if pending(item: w), has_idea(item: w), not hopeful(item: w).

# One line of status for every item.
relation status(item: item, is: symbol, note: string).
status(item: i, is: k, note: e) if state(item: i, is: k, by: e).
status(item: i, is: k, note: n) if held(item: i, by: k, name: n).
status(item: i, is: :parked, note: "") if parked(item: i), not state(item: i).
status(item: i, is: :waits, note: "") if blocked(item: i), not held(item: i).
status(item: i, is: :untested, note: t) if untested(item: i), test(item: i, by: t).
status(item: i, is: :open, note: "") if
  active(item: i), not held(item: i), not blocked(item: i), not untested(item: i).

# Gates: a pass counts only for the commit the branch is at now.
relation gating(item: item, gate: string, is: symbol).
gating(item: i, gate: g, is: s) if
  held(item: i, by: :gate, name: g), verdict(gate: g, state: s), s != :passed.
gating(item: i, gate: g, is: :passed) if
  held(item: i, by: :gate, name: g), verdict(gate: g, state: :passed, commit: c),
  branch(item: i, name: b), ref(name: b, tip: c).
gating(item: i, gate: g, is: :outdated) if
  held(item: i, by: :gate, name: g), verdict(gate: g, state: :passed, commit: c),
  branch(item: i, name: b), not ref(name: b, tip: c).

relation on_user(item: item, question: item).
on_user(item: i, question: d) if
  active(item: i), waits(item: i, on: d), held(item: d, by: :user).

# Criteria: a row covers a criterion only while its text is unchanged.
relation covered(criterion: string).
covered(criterion: c) if
  serves(item: i, criterion: c, text: x), pending(item: i), criterion(id: c, text: x).
covered(criterion: c) if met(criterion: c, text: x), criterion(id: c, text: x).

relation unheld(criterion: string, milestone: string, at: string).
unheld(criterion: c, milestone: m, at: a) if
  current(milestone: m), criterion(id: c, milestone: m, at: a), not covered(criterion: c).

relation changed(criterion: string).
changed(criterion: c) if
  serves(item: i, criterion: c, text: x), pending(item: i), criterion(id: c, text: y), x != y.
changed(criterion: c) if met(criterion: c, text: x), criterion(id: c, text: y), x != y.

relation overdue(item: item).
overdue(item: i) if
  promised(item: i), pending(item: i), due(item: i, at: d), clock(now: n), d < n.

relation stale(item: item).
stale(item: i) if
  held(item: i, by: k, since: s), k != :user, clock(stale_before: b), s < b.

relation named(branch: string).
named(branch: b) if branch(item: i, name: b), pending(item: i).

relation stray(path: string, branch: string).
stray(path: p, branch: b) if worktree(path: p, branch: b), not named(branch: b).

relation unknown(name: string, of: symbol).
unknown(name: c, of: :criterion) if
  serves(item: i, criterion: c), pending(item: i), not criterion(id: c).
unknown(name: c, of: :criterion) if met(criterion: c), not criterion(id: c).
unknown(name: m, of: :milestone) if current(milestone: m), not milestone(id: m).

# Refusals.
forbid waits_on_itself if waits(item: i, on: i).
forbid under_itself if within(item: i, of: i).
forbid long_title if item(id: i, title: t), length(t) > 120.
forbid idea_without_issue if test(item: i), not under(item: i).
forbid state_misfits if
  state(item: i, is: k), kind(name: k, fits: f), f != :any, not nature(item: i, is: f).
forbid held_not_active if held(item: i), not active(item: i).
forbid complete_while_agent_holds if complete(item: i), held(item: i, by: :agent).
forbid gate_without_branch if held(item: i, by: :gate), not branch(item: i).
forbid branch_shared if
  branch(item: i, name: b), branch(item: j, name: b), i != j,
  pending(item: i), pending(item: j).
forbid superseded_without_successor if
  state(item: i, is: :superseded), not replaced(item: i).
forbid pending_under_closed if
  under(item: i, of: w), closed(item: w), pending(item: i).
```

### What the declarations and constraints refuse

Each refusal guards against one way of losing or misreading work.
Strata reports each as a finding (LANGUAGE.md R16, R20, R48), and a
write with any finding is refused whole.

| Refusal | What it prevents |
| --- | --- |
| `lone per id` on `item` | two items under one id, so closing one closes the other |
| the domain `item` in every item column | a dependency, hold, state or successor naming an item that does not exist |
| `lone per item` on `held` | a second holder silently taking over an item; a hand-over is an explicit drop and add in one write |
| `lone per item` on `state` | an item both refuted and confirmed; changing a state is a drop and add |
| `holder`, `kind`, `gate_state` as column types | a holder, state or verdict no view knows, which would hide the item |
| `waits_on_itself` | a dependency cycle, whose items would never be ready; with the third `waits` rule also an item that needs the stream it belongs to |
| `under_itself` | a cycle of belonging, which hides its items from every view |
| `long_title` | a title that costs the session's context on every tick |
| `idea_without_issue` | an idea no issue lists, so whoever takes the issue up never sees it was tried |
| `state_misfits` | an idea closed as `done`, which says nothing of whether it held, or work closed as `refuted` |
| `held_not_active` | an item held while closed, deferred or parked; it also makes every close or deferral of a held item name the hold it ends ([Writing](#writing)) |
| `complete_while_agent_holds` | work an agent is still changing going to a gate when the agent stops |
| `gate_without_branch` | a gate hold whose verdict no commit can be checked against |
| `branch_shared` | two pending items on one branch, so one is closed while the other's work lands; a closed item may keep a branch name a new item reuses |
| `superseded_without_successor` | a superseded item that does not say by what |
| `pending_under_closed` | a pending item under a closed one, which no view would show |

Names of things outside the store (criteria, milestones, branches,
worktrees) are not checked by constraints, because the world changes
under them; a mismatch is a view (`unknown`, `gone`, `stray`,
`changed`), never a finding that would refuse every later write.

## The tick

`track` with no arguments prints the sections below, in this order, each
only when it has rows. An item's full line (id, status and title)
prints once, at its first appearance; a later section names it by id.
Closed work under an open item is one count (`3 done`); closed ideas are
listed, since they are what must not be tried again. Every string is
printed through the core's line escaper, which escapes C0 and C1
controls, bidirectional overrides, invisible format characters, tab and
newline.

| Section | Rows | What the session does |
| --- | --- | --- |
| Issues | every pending item with items under it, nested ones included, each with its `status`, marked `needs ideas` where `needs_ideas` holds; under it every pending item and every closed idea, with its `status` and evidence | test an untested idea, add ideas, close the issue |
| On the user | `held` by `user`, each with `on_user` | remind, or record the answer |
| Ready | `ready`, untested ideas marked | start an agent, or do it |
| Gates | `gating` with its verdict and stale mark | land a passed branch; regate an outdated one; fix a failed one |
| To gate | `to_gate` | start a gate |
| Promised | `promised` and pending, with the due date where there is one, overdue marked | deliver, or tell the user |
| Criteria | `unheld` with its location; `changed` | add an item that serves it, mark it met, or reassess and rewrite the row |
| Broken | `broken`, with the state and its evidence | drop the dependency, point it at the successor, or reopen |
| Landed or gone | `landed`, `gone` | close the item, or recreate its branch |
| Agents | `held` by `agent`, stale marked | check the agent; hand a dead agent's hold over |
| Blocked | `blocked` with its `waits_first`, as ids | nothing, or unblock |
| Deferred | `state` `deferred` with its evidence | nothing, until the condition |
| Drift | `stray`, `unknown` | name the worktree in an item or remove it; correct the name |

For the two examples, a tick reads:

```
Issues
  file_calls       open, needs ideas             File calls take 50 to 200 times Linux's
    fc_legs        agent fc-legs-1               Split a file call into measured legs
    fc_data_stat   refuted: package 3, 134.8 to 129.8 us
                                                 The /data stat is most of a file call's 80 us
  wifi_board       open                          WPA2 and WPA3 joins fail 0.2's tests on the Pi 4
    guest_isolation untested: the same ping on an open test AP
                                                 The guest network isolates clients, so the ping fails
    sae_events     untested: a join to a WPA3 network
                                                 The pinned firmware raises the SAE events
    wpa3_join      waits                         Join WPA3-SAE networks on the Pi 4
Ready
  guest_isolation (untested), sae_events (untested)
Agents
  fc_legs since 2026-12-07T09:10
Blocked
  wpa3_join: sae_events
```

`wifi_board` serves the criterion `wifi`, so the criterion is not
unheld. If `sae_events` is refuted, `wpa3_join` moves to Broken with the
refutation's record, and stays there until the session decides.

## Writing

### The command

```
track                          print the tick
track show ID                  print one item, everything under it and
                               everything that needs it, closed ones included
track EDIT [+ EDIT]...         apply the edits as one write

EDIT is one of
  add RELATION COLUMN=VALUE...   state one row
  drop RELATION COLUMN=VALUE...  retract every row that matches
```

* A write takes only store relations: the editable relations
  (LANGUAGE.md R57) that no reader states.
* `add` gives every column, with two defaults: a time column (`since`,
  `at`) left out is the time of the write, and a `text` column left out
  is the current digest of the criterion the row names. A `serves` or
  `met` that names a criterion the adapter does not give is refused,
  since there is no text to bind it to.
* `drop` must give the row's first column, its subject, and a drop of
  `held` must also give `name`, the holder it expects. It retracts the
  rows of that relation that match every column given; a drop that
  matches nothing is refused.
* The edits of one write apply in the order given and are checked once,
  at the end.
* A value is read by its column's type, following a domain to its base
  type (R13): a symbol column takes a name, a string column the text as
  given, and a time column a UTC time written `YYYY-MM-DD` or
  `YYYY-MM-DDTHH:MM`, a date alone meaning 23:59 of that day.

The file-call investigation, written as it happened:

```
track add item id=file_calls title="File calls take 50 to 200 times Linux's"
track add item id=fc_legs title="Split a file call into measured legs" \
    + add under item=fc_legs of=file_calls + add held item=fc_legs by=agent name=fc-legs-1
track add item id=fc_data_stat title="The /data stat is most of a file call's 80 us" \
    + add under item=fc_data_stat of=file_calls \
    + add test item=fc_data_stat by="the file-call rows before and after package 3"
track add state item=fc_data_stat is=refuted by="package 3, 134.8 to 129.8 us"
```

and the Wi-Fi gap:

```
track add item id=wifi_board title="WPA2 and WPA3 joins fail 0.2's tests on the Pi 4" \
    + add serves item=wifi_board criterion=wifi
track add item id=guest_isolation title="The guest network isolates clients, so the ping fails" \
    + add under item=guest_isolation of=wifi_board \
    + add test item=guest_isolation by="the same ping on an open test AP"
track add item id=sae_events title="The pinned firmware raises the SAE events" \
    + add under item=sae_events of=wifi_board \
    + add test item=sae_events by="a join to a WPA3 network"
track add item id=wpa3_join title="Join WPA3-SAE networks on the Pi 4" \
    + add under item=wpa3_join of=wifi_board + add needs item=wpa3_join on=sae_events
```

A confirmed fix that lands: `track drop state item=x + add state item=x
is=implemented by=COMMIT`. Reopening: `track drop state item=x`. A
promise without a date is `add promised item=x`; `add due item=x
at=2026-12-08` gives it one.

### Who writes what

* **The session** creates issues, ideas, work items and dependencies,
  the criteria an item serves, promises; adds a hold when it starts an
  agent or a gate or puts a question to the user; marks criteria met and
  milestones current; and gives states. It gives each agent it starts a
  name used for that start only (`fc-legs-1`, then `fc-legs-2`).
* **An agent** is told in its brief the item it holds and its name. It
  adds an idea under its issue the moment it has one, before testing it,
  and an item for each finding it leaves open, saying where the finding
  is to be recorded. Before it hands back it ends its hold in one write
  that names the hold:
  * finished work on a branch:
    `drop held item=x name=N + add complete item=x`;
  * a settled idea or finished work without a branch:
    `drop held item=x name=N + add state item=x is=STATE by=EVIDENCE`;
  * work it could not finish: `drop held item=x name=N`, and the item is
    ready for the next agent, its branch kept and not complete.
* **A gate** writes nothing; its verdict is read through the adapter.
* **The user** writes nothing; the session records an answer by giving
  the question's item a state, and the decision lives where its design
  puts it.
* **git and the project's documents** write nothing; they are read.

### A writer that lost its hold

Writes are serialized under the store's lock, and every write that
changes the state of a held item must drop that hold by name: a close,
a deferral and `complete` each meet `held_not_active` or
`complete_while_agent_holds` otherwise. So when the session has handed
`x` from agent A to agent B (`drop held item=x name=A + add held item=x
by=agent name=B`) and A returns, A's write starts with a drop that
matches nothing, and the whole write is refused. A's new ideas and
findings, which change no one else's item, are still accepted. Agent
names are never reused, so A's name cannot match B's hold.

### Concurrent writers

A write runs under the store's lock, held exclusively, waiting silently:

1. read `facts.dl` (an absent file is an empty store);
2. build the database and apply the edits;
3. check it; on any finding, print the findings and stop, having
   written nothing;
4. remove any `facts.dl.new` a killed writer left, create it anew
   (exclusively, not following a link), write the store relations to it
   and rename it over `facts.dl`;
5. release the lock.

Two agents never lose each other's rows, and two adding the same id
meet `lone per id` or Strata's refusal of a row already stated (R55).
The tick takes no lock: it reads `facts.dl` once, and the rename gives it
either the old file or the new one. A writer killed at any point leaves
the old store or the new one: the kernel drops its lock, and the rename
is the only step that changes `facts.dl`.

## Staying true

Nothing that git, the project's documents, a gate or the clock can say
is written down: whether a branch has work beyond the trunk, has landed
or is gone; which worktrees exist; a gate's verdict and the commit it
tested; the exit criteria and their text; which holds are stale and
which promises overdue.

What the store says can still be overtaken by events; each case is a
view the tick shows, never a silent change:

| Stale fact | Shown as | Resolved by |
| --- | --- | --- |
| an agent was cut off and never dropped its hold | `stale`, six hours after the hold | check the agent, then hand the hold over or drop it |
| a gate died without its last line | `stale` with verdict `running` | rerun the gate |
| the branch changed after its gate passed | `outdated` | rerun the gate |
| the branch landed and was removed | `gone` | close the item |
| the branch has no work beyond the trunk and is complete | `landed` | close the item |
| plan.md changed a criterion's text | `changed`, and the criterion shows as unheld | reassess, then drop the row and add it again |
| plan.md removed a criterion or a milestone | `unknown`, and the criterion shows as unheld | drop the row and add the new name |
| a worktree no pending item names | `stray` | name it in an item's `branch`, or remove the worktree |

The tracker never deletes a row on its own; only a write does.

A change to `track.dl` that the store no longer fits is refused at the
next run with Strata's error or finding, naming the line of `facts.dl`,
and never misread. There is no conversion: the store is a short text
file, which the developer edits to fit once.

## Refusals and errors

`track` exits 0 on success, 1 on a refusal and 2 on a usage error. Every
message is one line.

| Case | Result |
| --- | --- |
| `track.store` is unset, or names no directory | 1: `no tracker store: set git config track.store to an existing directory` |
| the store lies within a worktree of the repository | 1: `tracker store PATH is inside worktree WORKTREE` |
| `facts.dl` or `lock` is a link or not a regular file | 1: the file and what it is |
| `facts.dl` does not parse | 1: Strata's error, naming the file and line |
| the adapter fails to load, or `trunk` or `criteria` raises, calls `exit` or returns out of shape | 1: `adapter PATH: MESSAGE` |
| `verdict` raises, calls `exit` or returns out of shape | 0: that gate is `unknown`, shown as `gate NAME: unknown (no verdict: REASON)`; the rest of the tick as usual |
| a write breaks a declaration or a constraint | 1: each finding (R53), naming the rows at fault; nothing written |
| an edit adds a row already stated, or a drop matches nothing | 1: what the edit named; nothing written |
| a `serves` or `met` names a criterion the adapter does not give | 1: the criterion; nothing written |
| an edit names a relation that is not a store relation, an unknown column, a value of the wrong form, a drop without its subject, or a drop of `held` without `name` | 2: the edit and what is wrong with it |
| a git command fails, such as a git without the `ahead-behind` format atom (git 2.50.1 has it; the oldest release that does is unverified) | 1: the command and git's message |
| the store has a finding at the tick, which only a hand edit of `facts.dl` or a change to `track.dl` can cause | 1: the findings; no views until they are removed |

## Cost

| Operation | Work | Least it could take |
| --- | --- | --- |
| a tick | four git subprocesses whatever the store holds (`git config` for the `track.` settings, `git cat-file` of the file the adapter reads, `docs/plan.md` for erXos, `git for-each-ref`, `git worktree list`); one read of `facts.dl`; one adapter `verdict` per gate hold; one build and check of the program | the same: each fact comes from one source, read once |
| a write | `git config` and `git worktree list` for the store's place, and `git cat-file` when a row's `text` is filled; one read of `facts.dl`, one write and rename; one check | the same |

On the development host, an Apple Silicon Mac with git 2.50.1 and 465
local branches, `git for-each-ref` with `ahead-behind` took 55 ms and
`git worktree list --porcelain` 21 ms, each measured once. The program's
build and check over a few hundred rows is expected to take
milliseconds, unmeasured; the grant rules' program took 11.3 ms to load
([design-grants.md](design-grants.md#what-each-operation-costs)).

The cost that matters most is in the session's context: the tick is read
on every tick. Each pending item's title prints once, `long_title`
bounds it, blockers print as ids, and closed work prints as a count. The
size of a representative tick is measured once the store holds a week of
real work; nothing is cached or trimmed before that measurement says it
must be.

## Security

* The store holds no secrets: no key, password or token is ever part of
  a title, name or evidence.
* It holds no private host names: a title names a host by its role ("the
  network test host").
* It holds nothing from GPL sources: no title or evidence quotes or
  paraphrases GPL code.
* These three are rules for the writers, who are the developer's own
  session and agents; where the store lives cannot enforce them. Where
  it lives is enforced: never within a worktree of the project, never
  through a link ([Where things live](#where-things-live)).
* Every input (the store, plan.md, git's output, a gate's summary) is
  written by the developer's own tools and agents, so the tracker parses
  no untrusted input and has no fuzz target. Strata is not a sandbox and
  does not need to be here. The adapter is the project's own code and is
  loaded from the main worktree only.
* Text reaches the terminal only through the core's line escaper. git
  runs with an argument vector, never a shell, and nothing reaches the
  network.

## The skill

`SKILL.md`, in the core's repository and in `tools/track/`, teaches a Claude Code session the
workflow in any project; it is written after this design lands. It
covers:

* setting up: the store directory and the two `git config` lines;
* recording an issue as an item and each idea about it as an item with a
  test under it, the moment the idea comes up, before anyone tests it;
* reading `track` at every loop tick, Issues, Ready and On the user
  first;
* naming in every agent brief the item the agent holds, its name for
  this start, and the exact write that ends its hold;
* closing with evidence: a record path or a commit, never "done" alone;
* never retrying a refuted idea without saying why: reopen it with the
  reason in a new test, or add a new idea that names the difference;
* recording a promise or a question to the user as an item at once.

## Tests

The core's tests live in its repository and run there before a commit is
imported; erXos's adapter's tests are
`test/host/track_adapter_test.rb`, run by `make check`. Each case names
the seeded fault that must make it fail, so a passing case proves the
code under test ran. The rules' cases build a database from facts given
as text with the world's rows stated directly; the command's cases run
on a temporary repository and store.

### The core

| Case | Seeded fault that must fail it |
| --- | --- |
| a write with `a needs b`, `b needs a` is refused and leaves `facts.dl` byte-identical | delete `waits_on_itself` |
| an item that needs the stream it belongs to is refused | delete the third `waits` rule |
| `a under b`, `b under a` is refused | delete `under_itself` |
| a 121-character title is refused, a 120-character one accepted | change the bound to 1200 |
| an idea with no `under` is refused | delete `idea_without_issue` |
| an idea closed as `done` and work closed as `refuted` are refused; both closed as `dropped` are accepted | delete `state_misfits` |
| a hold on a closed item, on a deferred item and on an item under a deferred one are each refused | delete the second `parked` rule |
| `complete` on an item an agent holds is refused; with the hold dropped in the same write, accepted | delete `complete_while_agent_holds` |
| a gate hold on an item without a branch is refused | delete `gate_without_branch` |
| two pending items on one branch are refused; a closed item and a new pending one on it are accepted | drop the `pending` conditions from `branch_shared` |
| `superseded` without `replaced` is refused, and `replaced` naming no item is refused | delete `superseded_without_successor` |
| closing an issue with an untested idea is refused; with every idea closed, accepted | delete `pending_under_closed` |
| a second hold is refused; a hand-over as drop and add in one write is accepted; `by=robot` is refused | remove `lone per item` from `held` |
| a stale writer: after `x` is handed from A to B, A's `drop held item=x name=A + add complete item=x` is refused and the store is unchanged; A's new idea under its issue is accepted | let a `held` drop match without `name` |
| dependencies: on a `done` or `confirmed` item it is met and the item is ready; on an open or deferred item it waits; on a refuted, dropped or superseded item it is in `broken` and the item is blocked; after `drop state` on the refuted item it waits again | give `refuted` the dependency `met` |
| nothing pending is hidden: for each state, holder, blocked or not, branch state (none, unfinished, complete and ahead, complete at the trunk, gone) and parent (none, pending), every pending item appears in the tick, in the section the table names, and its title exactly once | delete the `gone` rule; print titles in every section |
| an issue with every idea refuted or dropped is in `needs_ideas`; with one untested or confirmed, it is not | delete `not hopeful` |
| an idea nobody holds is `untested` and in Ready; held, it shows its holder | drop `ready` from `untested` |
| gates: `passed` at the branch tip is passed; `passed` at an older commit is `outdated`; `running` is running; without an adapter, `unknown` | drop `ref(name: b, tip: c)` from the passed rule |
| an agent's unfinished hand-back: a branch ahead without `complete` is ready, not to gate; a branch at the trunk without `complete` is ready, not landed; complete and ahead, to gate | drop `complete` from `to_gate` |
| criteria: a `serves` row takes the criterion's digest; after the criterion's words change it is `changed` and unheld; after a rewrap only, neither; a `serves` of a criterion the adapter lacks is refused | leave `text` out of `covered` |
| a current milestone's criterion is unheld with no item, and not when served or met; another milestone's is not listed | drop `current(milestone: m)` from `unheld` |
| a promise without a date is listed and never overdue; one due before `now` is overdue, one after is not | flip `d < n` |
| agent and gate holds older than six hours are stale, a user hold is not | delete `k != :user` |
| a worktree named only by a closed item is stray, as is a detached one | let `named` take closed items |
| the store inside the main worktree, inside a linked worktree, or reached through a link into one is refused; `facts.dl` as a link is refused | compare the paths without resolving them |
| values: a date alone is 23:59 UTC; `since` defaults to the clock | read a date alone as 00:00 |
| a write waits while the test holds the store's lock, and proceeds when it is released | write without taking the lock |
| a write that fails while writing `facts.dl.new` leaves `facts.dl` byte-identical | write `facts.dl` in place |
| a tick runs four subprocesses with one item and branch, and with fifty | read each item's branch with its own git call |
| a title holding a right-to-left override prints escaped | print titles raw |
| a `verdict` that raises, returns out of shape, calls `exit`, overflows its stack or raises the core's own error makes that gate `unknown` with its reason, escaped, and the tick still prints with status 0; the same failure in `trunk` is a refusal naming the adapter | let a raising verdict refuse the tick, or pass the adapter's own core error through |

### erXos's adapter

| Case | Seeded fault that must fail it |
| --- | --- |
| the plan reader gives keyworded list items as criteria with their milestone, a `###` section's criteria to its `##` milestone, the text after the keyword and its line | count lines from 0 |
| a tracked milestone with an item lacking a keyword is refused, naming the line | read an item without a keyword as untracked |
| a keyword used twice is refused, naming both lines | keep the last of the two |
| a keyword line that opens no criterion, as after a line that ends the list, is refused, naming it | drop the check, so the criterion is silently left out |
| the checked-in plan.md reads without refusal | (the two cases above) |
| the gate reader gives `failed`, `passed` with its commit, `running` for a summary whose steps passed but that has no final verdict yet, or whose commit line is not its first, and `missing` | accept `check: passed` as a pass |

## Decisions

* **D1. Exit criteria carry keywords.** Each criterion of the current
  milestone in plan.md opens with a keyword the tracker joins on, in the
  syntax plan.md states; a missing or duplicate keyword is refused by
  the adapter and caught by `make check`. A criterion whose words change
  keeps its keyword and shows as `changed` until someone reassesses it.
  Giving the current milestone's criteria their keywords is the
  implementation's first step.
* **D2. The tracker is the session's working memory.** When the tracker
  lands, this line is added to the Collaboration section of CLAUDE.md:
  "Every promise, question to the user, agent, gate, branch and
  hypothesis is an item of the work tracker (`docs/design-tracker.md`);
  the session reads `tools/track/exe/track` at every tick, and each
  agent's brief names the item it holds and the edits it makes before it
  hands back."
* **D3. The store is committed with the history repository's records.**
  Its files are committed whenever `~/erxos-history` is; there is no
  commit for each write.
* **D4. Closed items stay.** A closed item keeps its state, evidence and
  time; the default views show open work; a dependency on a met item is
  met, one on a failed item is broken and shown, and one on an item that
  does not exist is refused; reopening deletes the state.
* **D5. The core is vendored.** The generic core is developed in its
  own repository, `~/projects/strata-track`, and erXos carries it at
  `tools/track/` with an `ORIGIN.md`, as it carries Strata; a change is
  made in that repository and re-imported ([The core's
  source](#the-cores-source)). Fetching it at a pinned commit, as for
  a tool used unmodified, would leave erXos no copy to edit through its
  own repository's flow; vendoring keeps one source and one copy in the
  tree.

## Open decisions

None.

## Related documents

* [plan.md](plan.md): the milestones, exit criteria and their keywords.
* [design-grants.md](design-grants.md#the-rules): the other Strata
  program erXos uses, and decision D2, which brings Strata in.
* [design-build.md](design-build.md): the host tooling the adapter
  belongs to.
* [todo-performance.md](todo-performance.md): where suspected costs wait
  until someone measures them.
