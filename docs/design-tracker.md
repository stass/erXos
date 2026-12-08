# The work tracker

The work tracker keeps erXos's open work outside any conversation: what
is being done, who has it, what waits on what, what waits on the user,
which branches wait on a gate, what was promised, which hypotheses are
being tested, and which exit criteria of the current milestone nobody
has taken. It is a small Strata program, `tools/lib/erx/track.dl`, a
command, `tools/track`, and a store of facts outside the tree. The
command answers every question from the store joined with what
[plan.md](plan.md) and git say at that moment, so an item stays visible
until someone closes it, and work that nobody wrote down at all shows up
as a gap.

The request it answers, verbatim: "ok we seem to be losing work items to
compaction. Can you design a tracker using vendored Strata to track all
workstreams, milestones, dependencies between them, hypothesis and so
on?"

## The problem

The work is driven by one long-running session that starts background
agents (implementers, design writers, reviewers) and landing gates, each
in a git worktree under `~/erxos-scratch/`. The session's context is
summarized from time to time, and whatever the summary drops is gone:
there is no other record of the session's working state. What gets lost
is of a few kinds:

* follow-ups promised to the user;
* questions put to the user, and the work that waits on the answer;
* branches whose agent has finished and that wait for a gate, or whose
  gate has passed and that wait to land;
* findings an agent left open in its report;
* hypotheses to test, and the measurement that would settle each;
* exit criteria that nobody is working on. The 0.2 exit criterion for
  Wi-Fi ([plan.md](plan.md#02-the-first-release-a-development-build))
  had nobody on it, and nothing showed it.

The last case shows what a plain notes file would miss. A file the
session writes holds only what someone remembered to write, so it can
never say that nobody wrote anything about the Wi-Fi criterion. The
questions that matter are mostly about absence (nobody holds this
criterion, no item names this worktree, no one answered this question)
and absence is visible only against an independent list of what must
exist: plan.md's exit criteria, git's worktrees and branches, a gate's
own summary.

## What it answers

At every loop tick the session runs `tools/track` and reads its answer
to these questions; nothing else needs to survive a compaction:

1. What can start now.
2. What is blocked, on what, and what is blocked on the user.
3. Which exit criteria of the current milestone nobody holds.
4. Which branches wait on a gate, and each gate's verdict.
5. What was promised to the user, and which promise is overdue.
6. Which hypotheses are open, and the measurement that settles each.

It also shows what each agent holds, and which holds have gone stale.
It does not schedule, prioritize, start agents, close work by itself or
notify anyone; the session decides and acts.

## The construction

The store holds only open work, one fact to a row; closing an item
deletes it. Every answer is a view: a Strata rule over the store and
over facts read fresh from the world at each run (plan.md's exit
criteria from `master`, git's branches and worktrees, gate summaries,
the clock). Nothing derived is ever stored, so no answer can go stale.

Several separate mechanisms become unnecessary under this construction:

* **No status field.** An item is never marked "in progress", "blocked"
  or "waiting for review". Whether it is held, blocked, ready, waiting
  for a gate or landed follows from its holder, its dependencies and its
  branch's state in git. There is no status for anyone to forget to
  update.
* **No "done" state.** A closed item is gone, together with the
  dependencies on it, so a dependency that exists is a dependency not
  yet met. Every row in the store is open by construction.
* **No kinds of item.** A decision waiting on the user is an item the
  user holds. A workstream is an item with parts. A hypothesis is an
  item with a settling measurement; a promise is an item with a due
  date. Each answer is a join, not a kind with its own lifecycle.
* **No copy of the roadmap.** Milestones and exit criteria are read
  from plan.md on `master` at every run. The store holds only which
  item serves which criterion, which criteria are met and which
  milestone is current.
* **No record of landing.** A branch with nothing beyond `master`, or
  one git no longer has, is shown for closing; the gate's verdict is
  read from the gate's own summary.

The property this buys is the one the request asks for, in two halves.
**Every open item appears in some answer**: an item without parts is
held (by an agent, a gate or the user), blocked, ready, waiting for a
gate, or has a branch that has landed or gone; each of those is a
section of the tick, and a test walks every combination to show that
none is missing. **Every gap the world shows appears too**: an exit
criterion of a current milestone that no item serves and that is not
met, and a worktree that no item names, are views of their own, so work
nobody wrote down is found without anyone remembering it.

## Where things live

| What | Where | Who changes it |
| --- | --- | --- |
| The program, the command, the readers, their tests | the tree: `tools/lib/erx/track.dl`, `tools/lib/erx/track.rb`, `tools/track`, `test/host/track_test.rb` | ordinary branches, reviewed and gated as host tooling |
| Strata, the engine | the tree: `tools/strata/`, pinned in its `ORIGIN.md` (decision D2 of [design-grants.md](design-grants.md#decisions)) | as for other imported code |
| Milestones and exit criteria | [plan.md](plan.md), read from `master` | the roadmap's own edits |
| Open work outside the roadmap | [TODO.md](../TODO.md) and `docs/todo-*.md`, cited by an item's title, never read | as today |
| Decisions | the design documents; an item the user holds points at the question | as today |
| Suspected costs nobody is measuring | [todo-performance.md](todo-performance.md), the watch list | as today |
| The working set: items, holds, dependencies, promises, hypotheses | the store, `ERX_TRACK` or else `~/erxos-history/track/` | `tools/track` only |

The working set lives outside the tree for four reasons. It changes
dozens of times an hour, and a change on `master` costs a branch, a gate
and a landing. Every agent must write the one copy, while a file in the
tree has one copy for each worktree. It names agents, gate log
directories and local paths that mean nothing to another developer, who
keeps a store of their own. And it is the same kind of thing as the
history repository's other contents: one developer's working record. It
holds no logs or raw run data; it points at gate logs where they are.

The store is a directory of three files:

* `facts.dl`, the open work, a Strata facts source that `tools/track`
  writes whole, sorted, with `Strata.dump`;
* `journal`, one line for every accepted write: the UTC time and the
  edits as given, quoted as a shell would. It is the only record of what
  was closed, and when, and with what note;
* `lock`, the lock file writers hold.

The directory must exist; the command never creates it, so a mistyped
`ERX_TRACK` is refused instead of reading as an empty tracker.

## The relations

### The store

| Relation | Meaning | Written by |
| --- | --- | --- |
| `item(id, title)` | an open piece of work, its title one line of at most 120 characters | the session, or an agent for a finding it leaves open |
| `part(item, of)` | the item is part of a workstream, itself an item; at most one stream per item | the session |
| `needs(item, on)` | the item cannot start until `on` is closed | the session; an agent that finds a prerequisite |
| `held(item, by, name, since)` | who has the item now: `by` is `agent`, `gate` or `user`; `name` is the agent's name, the gate's log directory, or where the question to the user was put; at most one holder | the session when it starts an agent or a gate or asks the user; the agent when it stops |
| `branch(item, name)` | the git branch that carries the item's work; one branch per item and one item per branch | the session when it creates the worktree |
| `serves(item, criterion)` | the item works toward an exit criterion of plan.md | the session |
| `settle(item, by)` | the item is a hypothesis, its title the claim, `by` the measurement that settles it | whoever forms the hypothesis |
| `promised(item, due)` | the session promised the user this item by `due` | the session |
| `met(criterion, by)` | the exit criterion holds; `by` is the evidence, a commit or a gate log | the session |
| `current(milestone)` | a milestone the work is ordered toward; there may be more than one | the session |

Item ids are Strata names (`wifi_join`, `sd_stall`). A branch,
criterion or milestone is a string, because it names something outside
the store whose existence the store does not control.

### The world, read at every run

| Relation | Read from |
| --- | --- |
| `milestone(id)` and `criterion(id, milestone, at)` | `git show master:docs/plan.md` ([The plan reader](#the-plan-reader)) |
| `ref(name, ahead)` | `git for-each-ref --format='%(refname:short) %(ahead-behind:master)' refs/heads`: each local branch and its number of commits not on `master` |
| `worktree(path, branch)` | `git worktree list --porcelain`, every linked worktree; the main checkout is left out, and a detached worktree has the branch `""` |
| `gate(log, state)` | the summary `gate.out` in the log directory of each gate hold ([The gate's summary](#the-gates-summary)) |
| `clock(now, stale_before)` | the host's clock in UTC; `stale_before` is six hours before `now` |

These relations are never written to the store. The command states them
into the database it checks, beside the store's rows, each row once.
They carry no uniqueness clauses and no constraint reads them alone, so
nothing the world says (two criteria with one title, say) can make a
finding that would hide every view; a mismatch between the world and
the store is a view ([What the declarations and constraints
refuse](#what-the-declarations-and-constraints-refuse)).

### The plan reader

plan.md's milestones are its `##` sections that hold an
`**Exit criteria.**` lead-in. A milestone's id is its heading up to the
first colon, or the whole heading where it has none: `0.2`, `M5`,
`1b-I`, `The first release build, on Fiasco`. A `###` section belongs
to the `##` section above it.

Each `**Exit criteria.**` lead-in gives criteria:

* followed by a list, each top-level list item is one criterion;
* otherwise its paragraph is one criterion.

A criterion that opens with a bold title, `* **Wi-Fi.** 1b-I's part
(f), Wi-Fi, passes its tests: ...`, is named by its milestone and title,
`0.2/Wi-Fi`. One without a title is named by its milestone and the line
it starts on, `0.2/line 2216`, which changes whenever plan.md changes
above it, so such a criterion can be seen but not held: an item that
serves it loses it at the next edit, and it shows as unheld again. `at`
is the criterion's location, `docs/plan.md:2216`, for the reader.

The bold title is the same lead-in the document-links check already
treats as a section citable by name
(`tools/lib/erx/doc_links.rb`), so a title also makes the criterion
citable by name from any document. Giving the current milestone's
criteria titles is open decision 1.

### The gate's summary

A gate run writes `gate.out` in its log directory, one line for each
step it finishes, `NAME: passed LOG` or `NAME: FAILED LOG`, with the
`check` step, `make check`, among them. The reader gives:

* `failed` when any step failed;
* `passed` when the `check` step passed and none failed;
* `running` when the file exists and neither holds;
* `missing` when there is no `gate.out`.

This is the one statement of a gate's verdict. Any other reader of it,
such as the session's landing script, calls this reader instead of
restating the rule.

## The rules

The program is the one implementation of the tracker's rules; no Ruby
restates them. The readers only turn their sources into rows; the one
decision they make is the gate's verdict above, which belongs to the
format of the gate's summary. The program is written in Strata's
language, specified by
`tools/strata/LANGUAGE.md` (cited below by its rule numbers). Times are
integers `YYYYMMDDHHMM` in UTC, so they read as dates and order as
numbers.

```
relation holder(kind: symbol).
holder(kind: :agent).
holder(kind: :gate).
holder(kind: :user).

# The store: open work only.
relation item(id: symbol, title: string) lone per id.
relation part(item: item, of: item) lone per item.
relation needs(item: item, on: item).
relation held(item: item, by: holder, name: string,
              since: 200001010000..299912312359) lone per item.
relation branch(item: item, name: string) lone per item, lone per name.
relation serves(item: item, criterion: string).
relation settle(item: item, by: string) lone per item.
relation promised(item: item, due: 200001010000..299912312359) lone per item.
relation met(criterion: string, by: string) lone per criterion.
relation current(milestone: string).

# The world, read at every run.
relation milestone(id: string).
relation criterion(id: string, milestone: string, at: string).
relation ref(name: string, ahead: integer).
relation worktree(path: string, branch: string).
relation gate(log: string, state: symbol).
relation clock(now: 200001010000..299912312359,
               stale_before: 200001010000..299912312359).

# An item waits on another until that one closes: through its needs,
# through the stream it is part of, and on every part of a stream it
# waits on.
relation waits(item: item, on: item).
waits(item: i, on: j) if needs(item: i, on: j).
waits(item: i, on: j) if part(item: i, of: w), waits(item: w, on: j).
waits(item: i, on: j) if waits(item: i, on: w), part(item: j, of: w).
waits(item: i, on: j) if waits(item: i, on: k), waits(item: k, on: j).

relation within(item: item, of: item).
within(item: i, of: w) if part(item: i, of: w).
within(item: i, of: w) if part(item: i, of: v), within(item: v, of: w).

forbid waits_on_itself if waits(item: i, on: i).
forbid part_of_itself if within(item: i, of: i).
forbid long_title if item(id: i, title: t), length(t) > 120.

relation blocked(item: item).
blocked(item: i) if waits(item: i).

relation has_parts(item: item).
has_parts(item: w) if part(of: w).

# What blocks an item first: what it waits on that can move now.
relation waits_first(item: item, on: item).
waits_first(item: i, on: j) if
  waits(item: i, on: j), not blocked(item: j), not has_parts(item: j).

# Nobody has it and nothing stands in its way.
relation idle(item: item).
idle(item: i) if
  item(id: i), not held(item: i), not blocked(item: i), not has_parts(item: i).

relation ready(item: item).
ready(item: i) if idle(item: i), not branch(item: i).

relation to_gate(item: item, branch: string).
to_gate(item: i, branch: b) if
  idle(item: i), branch(item: i, name: b), ref(name: b, ahead: a), a > 0.

relation gating(item: item, log: string, state: symbol).
gating(item: i, log: l, state: s) if
  held(item: i, by: :gate, name: l), gate(log: l, state: s).

# Nothing beyond master: landed, or never worked on.
relation landed(item: item, branch: string).
landed(item: i, branch: b) if
  branch(item: i, name: b), ref(name: b, ahead: 0), not held(item: i, by: :agent).

# Git no longer has it: removed after landing, or abandoned.
relation gone(item: item, branch: string).
gone(item: i, branch: b) if branch(item: i, name: b), not ref(name: b).

relation on_user(item: item, decision: item).
on_user(item: i, decision: d) if waits(item: i, on: d), held(item: d, by: :user).

relation covered(criterion: string).
covered(criterion: c) if serves(criterion: c).
covered(criterion: c) if met(criterion: c).

relation unheld(criterion: string, milestone: string, at: string).
unheld(criterion: c, milestone: m, at: a) if
  current(milestone: m), criterion(id: c, milestone: m, at: a),
  not covered(criterion: c).

relation overdue(item: item, due: 200001010000..299912312359).
overdue(item: i, due: d) if promised(item: i, due: d), clock(now: n), d < n.

relation stale(item: item).
stale(item: i) if
  held(item: i, by: k, since: s), k != :user, clock(stale_before: b), s < b.

relation stream(item: item, parts: integer).
stream(item: w, parts: n) if
  has_parts(item: w), not part(item: w), n = count { within(of: w) }.

relation stray(path: string, branch: string).
stray(path: p, branch: b) if worktree(path: p, branch: b), not branch(name: b).

relation unknown(name: string, kind: symbol).
unknown(name: c, kind: :criterion) if serves(criterion: c), not criterion(id: c).
unknown(name: c, kind: :criterion) if met(criterion: c), not criterion(id: c).
unknown(name: m, kind: :milestone) if current(milestone: m), not milestone(id: m).
```

### What the declarations and constraints refuse

Each refusal guards against one way of losing or misreading work:

| Refusal | What it prevents |
| --- | --- |
| `lone per id` on `item` | two pieces of work under one id, so closing one closes the other |
| `lone per item` on `held` | a second holder silently taking over an item another agent still works on; handing an item over is an explicit drop and add in one write |
| `holder` as `held`'s type | a holder kind no view shows, which would hide the item |
| `lone per name` on `branch` | two items claiming one branch, so one closes while the other's work lands |
| `waits_on_itself` | a dependency cycle, whose items would wait forever and never show as ready; with the second and third `waits` rules it also refuses a stream that needs its own part and a part that needs its own stream |
| `part_of_itself` | a cycle of streams, which hides every item in it from the stream count |
| `long_title` | a title that costs the session's context on every tick |
| the domain `item` in every item column | a hold, dependency, promise or hypothesis naming an item that does not exist; it also makes a write that closes a stream with open parts fail, because their `part` rows would point at nothing |

Strata reports each of these as a finding (LANGUAGE.md R16, R20, R48),
and a write with any finding is refused whole.

Names of things outside the store (criteria, milestones, branches,
worktrees) are not checked when written: the world changes under them
(plan.md is edited, a branch is removed after landing), so a mismatch is
a view the tick shows, `unknown`, `gone` and `stray`, never a finding
that would refuse every later write. A mistyped criterion name that matches
nothing appears in `unknown` at the next tick, and the criterion it was
meant for stays in `unheld`.

## The tick

`tools/track` with no arguments prints the views below, one line for
each row, each section only when it has rows. Every string is printed
through `Erx::LineEscape.escape`.

| Section | Rows | What the session does |
| --- | --- | --- |
| On the user | `held` by `user`, each with what waits on it (`on_user`) and since when | remind, or record the answer and close the item |
| Promised | `promised`, the overdue ones marked | deliver, or tell the user |
| Gates | `gating`, with its verdict and stale mark | land a passed branch; fix a failed one |
| To gate | `to_gate` | start a gate |
| Ready | `ready` | start an agent, or do it |
| Unheld criteria | `unheld`, with the criterion's location | add an item that serves it, or mark it met |
| Landed or gone | `landed`, `gone` | close the item, or recreate its branch |
| Agents | `held` by `agent`, with its stale mark | check the agent; drop a dead agent's hold |
| Blocked | each `blocked` item with its `waits_first` | nothing, or unblock |
| Hypotheses | `settle` | measure |
| Streams | `stream` | read where each stream stands |
| Drift | `stray`, `unknown` | name the worktree in an item or remove it; correct the name |

The output holds about one line for each open item, plus the unheld
criteria and the drift; for the ten to fifty items the session usually
has open, that is a few kilobytes on each tick.

## Writing

### The command

```
tools/track                          print the tick
tools/track EDIT [+ EDIT]...         apply the edits as one write

EDIT is one of
  add RELATION COLUMN=VALUE...       state one row
  drop RELATION COLUMN=VALUE...      retract every row that matches
  done item=ID [note=TEXT]           close an item
```

* A write takes only store relations: the editable relations
  (LANGUAGE.md R57) that no reader states.
* `add` gives every column. A `since` column left out is the time of the
  write; it is the only default.
* `drop` must give the row's first column, its subject, and retracts
  the rows of that relation that match every column given. A drop that
  matches nothing is refused.
* `done` closes the item: it retracts every row whose first column is
  the item, which are its title, hold, branch, part, dependencies,
  criteria, hypothesis and promise, and every `needs` row whose `on` is
  the item, which are the dependencies its closing meets. It does not
  retract a `part` row whose `of` is the item, so closing a stream with
  open parts is refused. `note` goes to the journal only.
* The edits of one write apply in the order given and are checked once,
  at the end. So a hand-over is one write
  (`drop held item=x + add held item=x by=gate name=LOG`), and so is a
  new title (`drop item id=x + add item id=x title=...`).
* A value is read by its column's type, following a domain to its base
  type (R13): a symbol column takes a name, a string column the text as
  given, and an integer column a UTC time written `YYYY-MM-DD` or
  `YYYY-MM-DDTHH:MM`, a date alone meaning 23:59 of that day. Every
  integer column of the store is a time.

Examples:

```
tools/track add item id=wifi_join title="0.2 Wi-Fi: open and WPA2 joins on the Pi 4" \
          + add serves item=wifi_join criterion=0.2/Wi-Fi + add branch item=wifi_join name=wifi-tests
tools/track add held item=wifi_join by=agent name=wifi-tests
tools/track drop held item=wifi_join
tools/track add held item=wifi_join by=gate name=/path/to/gate/log
tools/track done item=wifi_join note="landed at 1a2b3c4d5"
tools/track add item id=ask_sae title="Publish no_sae_ext as a 0.2 limitation?" \
          + add held item=ask_sae by=user name="design-wifi.md, Open decisions"
tools/track add item id=sd_stall title="The SD write stall is the controller's FIFO" \
          + add settle item=sd_stall by="trace the FIFO level over a 512 KiB write"
tools/track add promised item=bench_report due=2026-12-08
```

### Who writes what

* **The session** creates items, streams, dependencies, the criteria an
  item serves, promises and hypotheses; adds a hold when it starts an
  agent or a gate or puts a question to the user; marks criteria met and
  milestones current; and closes items.
* **An agent** is told in its brief which item it holds and runs the
  main checkout's `tools/track`, the one copy of the program every
  writer shares. Before it hands back it adds an item for each finding
  it leaves open, which says where the finding is to be recorded, such
  as `TODO.md`, and closes when it is. Then it leaves its own item in
  the state the next step needs, even if the session never reads the
  report: an item with a branch, it drops its hold, and the item waits
  for a gate; an item without one (a review, a measurement), it closes
  with `done` and a note naming its report; work it could not finish,
  it drops its hold, and the item is ready for the next agent.
* **A gate** writes nothing: its verdict is read from its summary.
* **The user** writes nothing: the session records an answer by closing
  the item the user held, and the decision lives where its design puts
  it.
* **git and plan.md** write nothing: they are read.

A settled hypothesis is closed with its outcome as the note, and the
outcome itself goes where it belongs: a research record, a design, or
the watch list in [todo-performance.md](todo-performance.md). A suspected
cost nobody is measuring stays on the watch list; it becomes an item only
when someone starts to measure it.

### Concurrent writers

A write runs under the store's lock, taken with `Erx::FileLock.hold`
(exclusive, waiting silently):

1. read `facts.dl` (an absent file is an empty store);
2. build the database and apply the edits;
3. check it; on any finding, print the findings and stop, having
   written nothing;
4. write the store relations to `facts.dl.new` and rename it over
   `facts.dl`;
5. append the journal line;
6. release the lock.

Writes are serialized, so two agents never lose each other's rows, and
two adding the same id meet `lone per id` or Strata's refusal of a row
already stated (R55). The tick takes no lock: it reads `facts.dl` once,
and the rename gives it either the old file or the new one, never part
of one. A writer killed at any point leaves the old store or the new
one, since the kernel drops its lock and the rename is the only step
that changes `facts.dl`; a kill between steps 4 and 5 leaves a write
without its journal line, never a journal line without its write.

## Staying true

Nothing that git, plan.md, a gate or the clock can say is written down,
so it cannot disagree with them:

* whether a branch has work beyond `master`, has landed or is gone;
* which worktrees exist and on which branch;
* a gate's verdict;
* the milestones and their exit criteria;
* which holds are stale and which promises are overdue.

What the store says can still be overtaken by events, and each such
case is a view the tick shows, never a silent change:

| Stale fact | Shown as | Resolved by |
| --- | --- | --- |
| an agent was cut off and never dropped its hold | `stale`, six hours after the hold | the session checks the agent, then drops the hold or adds it again |
| a gate died without a verdict | `stale` with state `running` or `missing` | the session reruns the gate |
| the branch landed and was removed | `gone` | `done` |
| the branch has no work beyond `master` and no agent holds it | `landed` | `done`, or start the work |
| plan.md renamed or dropped a criterion or milestone | `unknown`, and the criterion shows as unheld | drop the `serves`, `met` or `current` row and add the new name |
| a worktree no item names | `stray` | name it in an item's `branch`, or remove the worktree |

The tracker never deletes a row on its own. Only a write deletes, and
every write is in the journal.

A change to `track.dl` that the store no longer fits is refused at the
next run with Strata's error or finding, naming the line of `facts.dl`,
and never misread; there is no conversion, as CLAUDE.md asks of any
state an earlier build wrote. The store is a short text file, so the
developer edits it to fit once, or re-creates it from the last tick's
output.

## Refusals and errors

The command exits 0 on success, 1 on a refusal and 2 on a usage error,
as `tools/erx-app` and Strata's own command do. Every message is one
line.

| Case | Result |
| --- | --- |
| the store directory does not exist | 1: `no tracker store at PATH; create it, or set ERX_TRACK` |
| `facts.dl` does not parse | 1: Strata's error, naming the file and line |
| a write breaks a declaration or a constraint | 1: each finding (R53), naming the rows at fault; nothing written |
| an edit adds a row already stated, or a drop matches nothing | 1: what the edit named; nothing written |
| an edit names a relation that is not a store relation, an unknown column, or a value of the wrong form | 2: the edit and what is wrong with it |
| a git command fails, such as a git without the `ahead-behind` format atom (git 2.50.1 has it; the oldest release that does is unverified) | 1: the command and git's message |
| the store has a finding at the tick, which only a hand edit of `facts.dl` or a change to `track.dl` can cause | 1: the findings; no views until a write or an edit removes them |

## Cost

| Operation | Work | Least it could take |
| --- | --- | --- |
| a tick | three git subprocesses whatever the store holds (`git show`, `git for-each-ref`, `git worktree list`); one read of `facts.dl`; one read of `gate.out` for each gate hold; one build of the program and one check | the same: each fact comes from one source, read once |
| a write | no subprocess; one read of `facts.dl`, one write and rename, one journal append; one check | the same |

On the development host, an Apple Silicon Mac with git 2.50.1 and 465
local branches, `git for-each-ref` with `ahead-behind` took 55 ms and
`git worktree list --porcelain` 21 ms, each measured once. The program's
build and check are expected to take milliseconds over a few hundred
rows, unmeasured; the grant rules' program took 11.3 ms to load
([design-grants.md](design-grants.md#what-each-operation-costs)). No
total for the tick is
recorded; host tooling is made faster only when its slowness is a
reported problem.

The cost that matters most is in the session's context, not on the
host: the tick's output is read on every tick. `long_title` bounds a
line's length, and every section shows only open work.

## Security

* The store holds no secrets: no key, password or token is ever part of
  a title, name or note.
* It holds no private host names: a title names a host by its role
  ("the network test host").
* It holds nothing from GPL sources: no title or note quotes or
  paraphrases GPL code; clean-room facts stay in their own record.
* The store lives outside the tree, in the developer's history
  repository, so none of it reaches the shared tree; the program, the
  command and the test fixtures in the tree hold none of the above.
* Every writer is one of the developer's own agents or tools, and every
  input (the store, plan.md, git's output, a gate's summary) is written
  by them, so the tracker parses no untrusted input and has no fuzz
  target. Strata is not a sandbox and does not need to be here.
* Text reaches the terminal only through the line escaper. git runs
  with an argument vector, never a shell, and the command reaches no
  network.

## Tests

The tests are `test/host/track_test.rb`, run by `make check`. Each case
below names the seeded fault that must make it fail, so a passing case
proves the code under test ran. The rules' cases build a database from
facts given as text, with the world's rows stated directly; the
readers' cases run on fixture text, and the git cases on a temporary
repository.

| Case | Seeded fault that must fail it |
| --- | --- |
| a write with `a needs b`, `b needs a` is refused and leaves `facts.dl` and `journal` byte-identical | delete `waits_on_itself` |
| a stream that needs its own part is refused | delete the second `waits` rule |
| `a part of b`, `b part of a` is refused | delete `part_of_itself` |
| a 121-character title is refused, a 120-character one accepted | change the bound to 1200 |
| a second hold on a held item is refused; the same change as drop and add in one write is accepted | remove `lone per item` from `held` |
| a hold `by=robot` is refused | type `held.by` as `symbol` |
| two items on one branch are refused | remove `lone per name` from `branch` |
| `done` retracts the item's rows and the `needs` on it, and the item that needed it becomes ready; `done` on a stream with an open part is refused and changes nothing | make the cascade also retract `part` rows whose `of` is the item |
| nothing open is hidden: for every holder (none, agent, gate, user), blocked or not, and branch state (none, ahead, at `master`, gone), each item without parts appears in at least one tick section, and in the one the table names | delete the `gone` rule |
| an item waiting on a stream whose part the user holds is in `on_user` | delete the third `waits` rule |
| a current milestone's criterion is unheld with no item, and not when served or met; another milestone's criterion is not listed | drop `current(milestone: m)` from `unheld` |
| a promise due before `now` is overdue, one due after is not | flip `d < n` to `d > n` |
| agent and gate holds older than six hours are stale, a user hold is not | delete `k != :user` |
| a worktree no item names is stray, and so is a detached one; the main checkout is not | let the reader keep the main checkout |
| `serves` of a criterion plan.md lacks is in `unknown` | delete the first `unknown` rule |
| the plan reader names titled list items by title, untitled ones by line, a paragraph as one criterion, and gives a `###` section's criteria to its `##` milestone | count lines from 0 |
| the git readers give `ahead` 1 for a branch with a commit, 0 for a fresh branch, no row for a deleted one | read `ahead` from the behind column |
| the gate reader gives `failed`, `passed`, `running` and `missing` for four fixture logs | accept a summary without a `check` step as passed |
| values: a date alone is 23:59 UTC, `since` defaults to the clock, a drop without its first column is a usage error | read a date alone as 00:00 |
| a write waits while the test holds the store's lock, and proceeds when it is released | write without taking the lock |
| a write that fails while writing `facts.dl.new` leaves `facts.dl` byte-identical | write `facts.dl` in place |
| an accepted write adds one journal line, a refused write none | append the journal line before the check |
| a tick runs three subprocesses with one item and branch, and with fifty | read each item's branch with its own git call |
| a title holding a right-to-left override prints escaped | print titles raw |

## Open decisions

1. **Titles on plan.md's exit criteria.** The tracker works on plan.md
   as it is, but an untitled criterion is named by its line, so an item
   cannot hold it across an edit of plan.md. Should the current
   milestone's exit criteria open with a bold title (`* **Wi-Fi.**`),
   and should each later milestone's be titled when it becomes current?
   Recommendation: yes; title 0.2's seventeen criteria now, and others
   only when they become current.
2. **Making it the session's working memory.** The tracker prevents
   loss only if the session reads it at every tick and every brief
   names the item its agent holds. That is a rule of the working
   agreement in CLAUDE.md. Recommendation: add one line to CLAUDE.md's
   Collaboration section: "Every promise,
   question to the user, agent, gate, branch and hypothesis is an item
   of the work tracker (`docs/design-tracker.md`); the session reads
   `tools/track` at every tick, and each agent's brief names the item it
   holds and the edits it makes before it hands back."
3. **The store in the history repository.** The store sits in
   `~/erxos-history/track/`, in the history repository, and the tracker
   never commits. Should its files be committed with that repository's
   other records? Recommendation: yes, whenever that repository is
   committed; the journal already keeps every change between commits,
   so no commit is needed for each write.

## Related documents

* [plan.md](plan.md): the milestones and exit criteria the tracker reads.
* [design-grants.md](design-grants.md#the-rules): the other Strata
  program in the tree, and decision D2, which brings Strata in.
* [design-build.md](design-build.md): the host tooling the command
  belongs to.
* [todo-performance.md](todo-performance.md): where suspected costs
  wait until someone measures them.
