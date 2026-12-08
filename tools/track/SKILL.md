---
name: track
description: Keep a project's working state in the work tracker (`track`) so nothing is lost to context compaction - issues and every idea about them with its test, agents and gates and what each holds, branches waiting on a gate, questions to the user, promises, dependencies, and exit criteria nobody holds. Use at every loop tick of a long-running session, whenever an idea, a finding, a promise or a question to the user comes up, and in every brief that starts an agent.
---

# The work tracker

`track` keeps what a long session must not forget in a store outside the
project's tree, and prints it as a **tick**: the views a set of rules
derives from the store and from what git, the clock and the project's
adapter say at that moment. Nothing derived is stored, so no answer goes
stale. Read the tick; do not keep a second list in your head or in notes.

## Setting up

Once per clone:

```
mkdir -p ~/some-history-repo/track          # outside every worktree
git config track.store ~/some-history-repo/track   # an absolute path
git config track.adapter path/to/adapter.rb        # optional, relative to the main worktree
```

The store directory must exist and must not lie inside any worktree of
the repository; `track` refuses otherwise. Without an adapter the trunk
is `main`, there are no exit criteria and every gate's verdict is
`unknown`. Run the main worktree's copy of `track` from every worktree.

## Everything is an item

An issue, an idea, a piece of work, a workstream, a question to the user
and a promise are all items: `add item id=NAME title="one line"`. What
makes an item one or the other is a fact about it:

* `under item=X of=Y`: X belongs to Y (an idea to its issue, work to its
  idea or stream).
* `test item=X by="what settles it"`: X is an idea; its title is the
  claim.
* `held item=X by=agent|gate|user name=N`: who has it now.
* `needs item=X on=Y`: X cannot go on until Y is met.
* `branch item=X name=B`, then `complete item=X` when the work on B is
  finished and ready for a gate.
* `promised item=X` (and `due item=X at=YYYY-MM-DD`).
* `serves item=X criterion=C`, `met criterion=C by=EVIDENCE`,
  `current milestone=M`.

An item with no state is open. Closing gives it one state, always with
evidence (a record path or a commit, never "done" alone):

| State | For | A dependency on it |
| --- | --- | --- |
| `deferred` | any; the evidence says until when | waits |
| `done` | work | met |
| `dropped` | any; the evidence is the reason | broken |
| `superseded` | any; also `add replaced item=X by=Y` | broken |
| `confirmed` | idea | met |
| `implemented` | idea; the evidence is the commit | met |
| `refuted` | idea | broken |
| `inconclusive` | idea | broken |

Closed items stay. Reopen by dropping the state: `track drop state item=X`.

## Writing

```
track add RELATION COLUMN=VALUE... [+ add|drop ...]...   one write, checked once
track drop RELATION COLUMN=VALUE...                       retracts every matching row
track show ID                                             one item, what is under it and what needs it
```

A time column left out is now; a `serves` or `met` row's `text` left out
is the criterion's current wording. A write that breaks a rule is refused
whole and changes nothing.

## The loop

1. **Read `track` at every tick**, Issues, Ready and On the user first.
   Act on what it shows: test an untested idea, answer what waits on the
   user, gate what is in To gate, land what passed, close what landed or
   is gone, check stale agents.
2. **Record an issue as an item, and each idea about it as an item with
   a test under it, the moment the idea comes up**, before anyone tests
   it:
   ```
   track add item id=slow_calls title="File calls take 50 times Linux's"
   track add item id=stat_cost title="The stat is most of a call" \
       + add under item=stat_cost of=slow_calls \
       + add test item=stat_cost by="call times before and after removing the stat"
   ```
3. **Settle an idea with evidence**: `track add state item=stat_cost
   is=refuted by="record R, 134.8 to 129.8 us"`. When every idea of an
   issue has failed, the tick marks it `needs ideas`.
4. **Never retry a refuted idea without saying why**: reopen it with the
   reason in a new test, or add a new idea whose title names the
   difference.
5. **Record a promise or a question to the user as an item at once**:
   `add item id=q1 title="..." + add held item=q1 by=user name=chat`, and
   when the user answers, drop the hold and give the item a state.

## Briefing an agent

Every brief that starts an agent names the item it holds, a name for
this start only (never reused: `legs-1`, then `legs-2`), and the exact
write that ends its hold. Start it with
`track add held item=X by=agent name=legs-1`, and tell it:

* add an idea under its issue the moment it has one, and an item for
  each finding it leaves open;
* before handing back, end the hold in one write that names it:
  * finished work on a branch: `track drop held item=X name=legs-1 + add complete item=X`
  * a settled idea, or work without a branch:
    `track drop held item=X name=legs-1 + add state item=X is=STATE by=EVIDENCE`
  * unfinished: `track drop held item=X name=legs-1`

If the session handed the item to someone else meanwhile, the agent's
drop matches nothing and its write is refused, so a cut-off agent cannot
close work it no longer holds.

## Gates

Hold an item by its gate while the gate runs:
`track add held item=X by=gate name=GATE` (the item needs a branch). The
adapter turns GATE into a verdict; the tick shows `passed` only when the
gate passed at the branch's current tip, `outdated` when the branch
moved since, and `running`, `failed` or `missing` otherwise. A gate the
adapter cannot give a verdict for shows as `unknown (no verdict: REASON)`
on its own line; the rest of the tick is unaffected.

## What the store must never hold

No secrets, no private host names (name a host by its role), and nothing
quoted or paraphrased from sources whose license the project keeps out.
