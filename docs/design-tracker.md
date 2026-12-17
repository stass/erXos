# The work tracker

The work tracker is a set of Datalog facts in the tree that hold all
open work outside the roadmap of [plan.md](plan.md) and say what each
piece waits on, which exit criterion of plan.md it serves or improves, which
ideas about it were tried and how each came out, and which question
waits on the user. A small rules file
derives the views from those facts, and `tools/track` prints them. It
reads only regular files of the tree; it knows nothing of git,
worktrees, gates, branches or agents.

What it answers, from any checkout:

* what blocks a milestone: the open items that serve its exit criteria,
  and every open item they wait on, but not those that only improve one;
* which exit criteria no open item serves;
* what waits on the user, with the question;
* what can be worked on now: open, waiting on nothing and asking
  nothing;
* the open items of each kind (major initiatives, stopgap replacements,
  bugs, security residuals, planned features), the security residuals
  among them being what a release's list of security limits is checked
  against;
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

The facts are the tracker. A change that adds, closes or re-plans work
edits the facts in the same commit as the work, so landing the commit is
the update and git history is the journal. Nothing else stores tracker
state, so nothing can disagree with it, and the views are as current as
the checkout they are read from.

What changes from minute to minute (which agent holds which branch,
which gate is running, which branch waits to land) is not a fact about
the project. It stays out of the tree: kept in the tree it would churn
commits and be stale on every branch but one.

So the tracker is the facts, the rules and a command. The reading of
the facts, the rules and the views are strata-track's, a small generic
tracker the tree carries at `tools/strata-track/`
([README.md](../tools/strata-track/README.md),
[ORIGIN.md](../tools/strata-track/ORIGIN.md)) on Strata, which the tree
also carries; erXos adds to it only what is erXos's own, through the
core's extension point. It has no store outside the tree, no write
command and no skill file.

## Where the facts live

* `docs/track/AREA/ID.dl`: the facts, one file per item, named after the
  item's id, in a directory for its area: a design document the work
  concerns (`wifi/` for [design-wifi.md](design-wifi.md), `files/` for
  [design-files.md](design-files.md)), a subsystem (`runtime/`,
  `build/`, `usb/`), a watch list (`performance/`, the suspected costs
  to measure; `simplification/`, the proposals to evaluate), and
  `release/` for work that belongs to no one area. An item's file holds
  its block and nothing else, and every row of the item is in it: the
  core refuses a row stated anywhere else, naming the file it belongs
  in, and an item's file that states no item of its name. So two
  branches that add items add different files, and a conflict, when
  two branches change one item, is in that item's file alone. An item
  states its kind as a tag (`tag(name: :bug)`), which `tools/track
  --tag` lists, and no directory groups the kinds. A watch list is an
  area, not a kind: its `README.md` says what its items are, and they
  carry a kind's tag only when they are one. An area's `README.md`
  states what the area holds and, for a watch list, its rules. The
  directory an item sits in means nothing to the rules: ids are unique
  across all areas. A `.dl` file of `docs/track/` itself would hold
  facts of no item; erXos has none, since its criteria come from
  plan.md.
* `tools/strata-track/`: the core, vendored. `lib/track.rb` reads the
  facts, checks where each row is stated, and prints the views;
  `track.dl` is the rules.
* `tools/lib/erx/track.rb`: erXos's extension of the core: plan.md's
  criteria, the five tag names, and `see` with its link check.
* `tools/track`: the command, a few lines that call the extension's
  `main`.

The facts are erXos-authored sources and ASCII-only: `.dl` is one of
`SourceText`'s suffixes, so `make check`'s ASCII rule covers them as
it covers the rest.

An item, with everything about it in one block (Strata's blocks, R21 of
[LANGUAGE.md](../tools/strata/LANGUAGE.md): an inner fact takes the
head's id as its first column):

```
# docs/track/files/file_call_cost.dl
item(id: :file_call_cost, title: "file calls cost 50-200x Linux's", severity: :high) {
  body(text: """
    A remote file call costs 50 to 200 times Linux's. Markdown goes here
    as written: `prim_file`, "quoted" words and a \ need no escape.
    """).
  see(target: "docs/design-files.md#performance").
  idea(name: :h6, claim: "sent/2's monitor and demonitor each wake the storage domain",
       verdict: :confirmed, evidence: "crossing-legs 2026-12-07: the make_ref hack saves 15-17 us per remote call").
  idea(name: :h5, claim: "the Pi is ~12x HVF because session and storage run the emu interpreter",
       verdict: :refuted, evidence: "emu-vs-jit 2026-12-07: the JIT speeds /tmp less on the Pi than under HVF").
  asks(question: "one monitor per remote grant, or the demonitor riding the next frame?").
}

# docs/track/wifi/wifi_rejoin.dl (ordered_stop is docs/track/domains/ordered_stop.dl)
item(id: :wifi_rejoin, title: "Wi-Fi rejoins on the first try after a reboot", severity: :high) {
  serves(criterion: "wifi").
  needs(on: :ordered_stop).
}
```

Evidence names a run by its record in the history repository, never by
pasting the data. It is text for a reader: nothing opens, follows or
interprets it.

An item's prose, a paragraph or a few, is its `body`: Markdown in a
Strata text block (R8), written raw between `"""` lines, so quotes,
backticks and backslashes need no escape. The closing `"""` line's
indentation is removed from every line, so the block's indentation
inside the item does not turn the Markdown into a code block. A body,
like the other strings of the facts files, is read by `erx
check-sources`' document-link check as any erXos source is: an anchored
path, `docs/x.md#anchor`, or a citation by name in it must reach a
section.

The documents an item points to are its `see` facts instead, one per
target, so the check can follow them: a path relative to the root of
the tree, `docs/design-files.md`, with an optional anchor,
`docs/design-files.md#performance`: names of letters, digits, `_`, `.`
and `-` separated by slashes, then `#` and the anchor, or the target is
refused before any file is looked at. The path is taken as written,
never looked up in `docs/` as a bare name is in a comment; it must name
a regular file of the tree, each component spelled exactly as its
directory spells it, so a file system that ignores case gives the answer
one that does not; and an anchor is allowed only into a Markdown file
and must be one of its headings' anchors. A renamed file or section
therefore fails `make check` until the `see` follows it. The tree is the
files of the checkout, not git's listing: a `see` of a file not yet
added passes in that checkout, and fails in a clean one.

## The relations

The relations are the core's, declared in
[track.dl](../tools/strata-track/track.dl): the closed sets of
severities (`critical`, `high`, `medium`, `low`, ranked in that order,
which orders the views), closings (`done`, `dropped`, `superseded`) and
verdicts (`untested`, `confirmed`, `refuted`, `inconclusive`,
`implemented`); `criterion(id: string, milestone: string)`; and an
item, `item(id: symbol, title: string, severity: severity)`, with its
`closed`, `needs`, `serves`, `asks`, `body` (its prose, a Markdown text
block), `tag` and `idea` rows.

erXos's extension adds three things to the rules. The tag names, the
kinds of open work: `major_initiative`, `stopgap_replacement`, `bug`,
`security_residual` and `planned_feature`, stated as `tag_name` rows.
An item carries any number of them, none included: a bug may also be a
security residual. A security residual is a weakness a release fixes
or publishes as a downside; it stays open while the weakness exists,
published or not, and is closed only when fixed or dropped. And
`relation see(item: item, target: string)`, the documents an item
points to. And `relation improves(item: item, criterion: criterion)`,
work that betters a criterion without holding its milestone up ("Exit
criteria", below); no rule reads it, so the core's `holds_up` and
`served`, which read `serves` alone, are unchanged.

Most of the checks the tracker needs are these declarations, which
Strata enforces without a rule:

* one id given to two different items, in one file or two, is a
  `Duplicate` (`lone per id`); the same row stated twice is a
  `Restated` (R22);
* a `needs`, `serves`, `improves`, `idea`, `closed`, `asks`, `body`, `see` or `tag` that
  names an unknown item or criterion keyword is `Dangling`, because
  those columns are typed by the `item` and `criterion` domains;
* a severity, closing, verdict or tag outside its set is `Dangling`, so a misspelled tag is refused;
* an item closed two ways, asking two questions or with two bodies, or
  two different ideas of one item with one name, is a `Duplicate`.

A `see` target is not a value of a closed set, so no declaration checks
it; the extension checks it after the rules (below).

`closed` keeps a finished item with how it ended: `done` with the
commit or test that did it, `dropped` with why, `superseded` with the id
of what replaced it. Every other state is derived by the core's rules:
`open` (not closed); `ready` (open, waiting on no open item and asking
nothing); `on_user` (open with a question); `open_tagged` (the open
items with each tag: with `security_residual`, what a release's list of
security limits answers for, [security-limits.md](guide/security-limits.md),
which `make check` holds to them: the page links every such item and no
closed one, [security_limits.rb](../tools/lib/erx/security_limits.rb));
`holds_up` (the open items serving a milestone's criteria, and every
open item they wait on, through any chain, never an item that only
improves one); `unserved` (the criteria no open item serves, an
improved one included); and `out_of_ideas` (open, with ideas, none of
them untested, confirmed or implemented). Two constraints refuse a
wrong answer the views would give, `needs_cycle` and `needs_gone`.

`needs_cycle` refuses work that could never become ready. `needs_gone`
refuses an open item that waits on dropped or superseded work: without
it the item would turn ready as if what it needed had been done. The
commit that drops or replaces an item therefore re-points or closes what
needed it, or fails `make check`. A dependency on a `done` item is met.

Work to be left for later is not a state of its own: it serves a later
milestone's criterion, needs the item it waits for, or asks the user
when to start, and the views follow from that.

Ids are Strata names, `[a-z][a-z0-9_]*`. A closed item keeps its id, so
an id is never reused.

## Exit criteria

[plan.md](plan.md) is the one source of the criteria. Its rule "Exit
criteria have keywords" gives each criterion of a tracked milestone a
keyword, unique in the document, that survives edits to the criterion's
words. A milestone is a `## ` heading, named by the text before its
colon (`## 0.2: The first release, a development build` gives `0.2`).
Its exit-criteria list is the list that follows a line opening
`**Exit criteria.**` with only blank lines between, as plan.md's rule
says, and ends before the first later line that is not blank, does not
open `* ` and is not indented by a space or a tab: a heading or a
paragraph. Each line of the list that opens `* ` is a criterion.

The extension reads every such list in one pass. A list in which no
criterion opens with a keyword in bold with a full stop (`* **wifi.**`)
is untracked and gives nothing. In any other list every criterion must
open so, with a keyword of plan.md's form (a lower-case letter, then
lower-case letters, digits and hyphens), and each gives a `criterion`
row with its milestone; a criterion of such a list without one is
refused, `docs/plan.md:N: an exit criterion without a keyword in a list
that has them`, and so is a tracked list under no `## ` heading. So a criterion that loses its keyword fails the check
instead of dropping silently out of the unserved view, and a keyword
stated twice is a `Duplicate`. Keywords keep plan.md's hyphens
(`first-boot`), which is why the column is a string.

The rows enter as statements of the program (the extension's
`statements`, which the core hands to `Strata.program`'s
`statements:`), beside the rules, not as a facts source, so a facts
file that states a `criterion` is refused by R23: no facts file can
invent a criterion that would satisfy a `serves`. Strata fixes a
relation to the rules only when they state a row of it, so a plan.md
with no keyed list is refused, `docs/plan.md: no exit-criteria list with
keywords`: with no row a facts file could state one. Criteria are never
copied into a `.dl` file.

Whether a criterion is met is not a fact the tracker states: a
hand-written claim would outlive a change to the criterion's words. The
unserved view lists criteria with no open item, met or not, and the
criterion's own tests say which.

An item relates to a criterion in one of two ways, and only one holds
the milestone up. It `serves` the criterion when the criterion cannot
be met without it: a measurement or other evidence the criterion asks
for that is missing, or a failure of correctness or security in what
the criterion covers. It `improves` the criterion when the criterion's
words are met without it: attributing a gain or a cost, tuning that
the criterion does not ask for, tidying or de-duplicating code that
works, or investigating a cost beyond the figure the criterion asks to
publish. Without the split every open item touching a criterion would
hold its milestone up, and the holds-up view would no longer say what
the milestone needs. The split is the item's own fact, chosen when it
is filed and changed by an ordinary edit when the judgement changes;
an item that improves a criterion is ordinary open work, ready, tagged
and ordered by `needs` like any other, and an item that serves one
that waits on it pulls it into the holds-up view through `waits`.

## The command

`tools/track` is read-only and has four forms.

* `tools/track` checks the facts and prints the views, short: first the
  open and the closed items counted by severity, then on the user (each
  item with its question), ready, what holds up each milestone,
  unserved criteria, and out of ideas, each under a heading that counts
  its items by severity. One line per item, `id severity title`, sorted
  by severity's rank and then id. Each view lists only its critical and
  high items, then says how many of lower severity it leaves out, so
  the view a session reads every time stays about a screen long; the
  questions on the user are always listed whole.
* `tools/track --all` prints the same views with every item listed.
* `tools/track --tag NAME` prints the open items with the tag NAME,
  under the tag as a heading, one line per item as the views do.
* `tools/track ID` prints one item: its title, severity, whether it is
  open or closed and how, the criteria it serves and those it
  improves, what it needs with
  each one's state, what needs it, its question, its tags, its ideas
  with verdict and evidence, the targets it sees, and last its body,
  indented two spaces.

Every form runs the check first and prints no view when it has a finding: a
view of facts that break a rule would answer wrongly. Any other question
is answered by reading or grepping the facts.

Every line the command prints, findings and refusals included, passes
through the host tool's line escape (`Erx::LineEscape.escape`,
[line_escape.rb](../tools/lib/erx/line_escape.rb)) as its last step,
which the extension hands the core as its `escape:`. A
title, question or evidence string may hold a line feed, tab or
carriage return (R8), and the escape writes each as a token, so no
field can forge a line or rewrite what the terminal shows. A body is
the one field printed over several lines: it is split at its line
feeds first, and each line is escaped on its own, so a body's lines
stay lines and anything else in them, a tab or carriage return
included, is a token.

There is no write command. An item is added, closed or re-planned by an
ordinary edit, by hand or by an agent, in the commit that does the
work; the check at the landing gate catches a bad edit.

## Reading the tree

The core reads only regular files inside the tree and follows no link:
`docs/plan.md` (for the extension), each `.dl` entry of `docs/track/`
and of each of its area directories, and each file a `see` target
names. Before a file is read, its path is checked: each component must
be an entry of its directory spelled exactly so, which no empty, `.` or
`..` component is, so the path stays below the root, and each is
checked with `lstat`: none may be a symbolic link, and the file itself
must be a regular file with one link, and its text valid UTF-8; a
`see` target is read whole so, Markdown or not. The file is then opened without
following a link and must be the file `lstat` saw, or the core refuses
it, `track: PATH is not a regular file of the project`. Strata is
handed the files' text, never a path. In `docs/track/` and its areas, a
link, a special file or a directory inside an area is refused, not
skipped; a name that starts with a dot is no entry, and an area's
other files, its `README.md`, are not facts files.

## Concurrency and failure

There is no shared state and no lock: each checkout reads its own
files. Two branches that add items add different files, in one area
or two, and cannot conflict. Two that each add the same id add one
path: the rebase meets it as a conflict in that file, or takes it once
when both wrote the same text. Two that change one item change its one
file, and their conflict, when there is one, is resolved by hunk. A
branch's closing of an item shows on master when the branch lands,
which is when it is true there.

The tracker has one failure path: a refusal of a file, a refusal of the
extension (which raises the core's `Track::Error` for plan.md), and
every `Strata::Error` (a source error, a parse or program error,
`LimitError` past a parsing or evaluation limit) leave the core's check
as `Track::Error` with a one-line message each, and so do the check's
findings. `Erx::Track.check` raises it as `Erx::Error`, so `erx check`
fails on it, and the command prints it. A file name or an argument is
escaped where it enters a message, so no line of a message can be
forged by one; plan.md that is not valid UTF-8 is refused.

## All open work

Every piece of open work outside the roadmap is an item, whether or not
it has a criterion, a dependency, ideas or a question: a bug or a
planned feature that is simply open is an item with a severity, a title
and a body. So every piece of open work has one home, one check and one
set of views, and there is no index to keep in step with it: the list of
open work is what `tools/track` prints, and a grep of `docs/track`
finds an item by its words. A write-up longer than an item's body, the
design of a fix or a measurement plan, belongs in the design document
it concerns or a document of its own, and the item `see`s it.

A security residual (CLAUDE.md, "Development builds" and "The common
path first") is an item tagged `security_residual`. `tools/track --tag
security_residual` is their one list: a release's security-limits page
([security-limits.md](guide/security-limits.md)) names every open one,
or the class it leaves out, and a release's review checks the page
against that list.

## The check

`make check`'s `erx check` runs `Erx::Track.check(root:)`, as it runs
the architecture-terms and Fiasco-downsides checks: the core reads
plan.md's criteria through the extension and every
`docs/track/AREA/ID.dl`, checks that each row is in its item's file,
builds the database with `tools/strata-track/track.dl` and the
extension's rules, and fails on any finding, printing each as Strata
does (`file:line:column: message`). When the rules hold, the extension
checks every `see` target. The core's reader reads each target's path
once, however many items name it; a path it refuses is a finding with
the core's reason and the item. The others go to the document-link
checker that `erx check-sources` runs on the tree's documents
(`Erx::DocLinks`, [doc_links.rb](../tools/lib/erx/doc_links.rb)), as
links held as data: the same section rule and the same anchors, from
one implementation. `tools/track` calls the same check before any
view, so there is one check.

Cost: one Ruby step inside `erx check` that reads each facts file and
plan.md once, and each file a `see` names once however many items name
it, and evaluates one Strata program over a few thousand items, with no
subprocess, no git and no network. `tools/track` over
2,866 items, each in its own file, their bodies and 1,271 `see` facts
runs in 0.9 s on an Apple silicon Mac with the files in the page cache
(Ruby 4.0.9, the whole command, 3.0 s on a first run), far below the
landing gate's other costs.

## Refusals and errors

| Condition | Result |
|---|---|
| a facts file does not parse, states a relation a facts file may not state, or passes a Strata limit | the Strata error, `file:line:column: message`; exit status 1, no view |
| a path read is a link, has a link among its components, is not a regular file or has another link | `track: PATH is not a regular file of the project`; exit status 1 |
| an item's row stated outside the item's file, or an item's file that states no item of its name | `FILE:LINE: item ID's RELATION row belongs in its own file, AREA/ID.dl`, or `FILE: states no item ID`; exit status 1, no view |
| plan.md with no exit-criteria list with keywords | `docs/plan.md: no exit-criteria list with keywords`; exit status 1 |
| a criterion without a keyword in a list that has them | `docs/plan.md:N: an exit criterion without a keyword in a list that has them`; exit status 1 |
| a finding: duplicate id, dangling item or criterion, value outside a closed set, restated row, `needs_cycle`, `needs_gone` | every finding printed; exit status 1, no view |
| a `see` target that is not a path with an optional anchor (empty, absolute, holding a space or a control character) | `track: item ID sees TARGET, which is no path[#anchor]`, TARGET escaped; exit status 1, no view |
| a `see` path that is no regular file of the tree, or leaves it, or is not valid UTF-8 | `track: PATH is not a regular file of the project (see of ID)`, or `track: PATH is not valid UTF-8 (see of ID)`; exit status 1, no view |
| a `see` anchor into a file that is not Markdown, or that names no heading | `document links: track item ID: links to PATH#ANCHOR, and PATH is not a document of the tree`, or `..., which is no heading's anchor`; exit status 1, no view |
| `tools/track ID` with no such item | `track: no item ID`, ID escaped; exit status 1 |
| `tools/track --tag NAME` with no such tag | `track: no tag NAME`, NAME escaped; exit status 1 |
| arguments of any other form, or another option | the usage line, `usage: track [--all \| ID \| --tag NAME]`; exit status 2 |

## Tests

The core's rules, placement check, file reading and views are
strata-track's, tested in its own repository at the imported commit.
`test/host/track_test.rb` tests what erXos adds: it calls
`Erx::Track.check(root:)` and `Erx::Track.main` on fixture roots it
writes (a short `docs/plan.md` and a few `docs/track/AREA/ID.dl`), so
the plan reader and the core's reading of one file per item run as
they do on the tree. Each case names a seeded fault that must make it
fail; the tag and improves cases plant their own, and the others were
planted by hand when the test was written.

| Case | Passes when | Seeded fault that must fail it |
|---|---|---|
| vendored Strata | the core's `require "strata"` loads the tree's `tools/strata/lib` | the tree's copy left off the load path, so an installed gem would load |
| plan reader | the `0.2` list's keywords become rows with milestone `0.2`; a lower-case bold list item outside an exit-criteria list, and an untracked list, give none | the lead-in flag dropped, so the stray item becomes a criterion |
| criteria from the plan | the rows reach the model, an item serves one and the other is unserved; `serves(criterion: "wfi")` gives one `Dangling` at its line; a facts file that states `criterion` is refused | the rows given as a facts source |
| improves | an item that improves two criteria and one that serves a third: only the serving item holds the milestone up, the criterion only improved is unserved, `tools/track ID` prints each `improves`, and `improves(criterion: "wfi")` is refused as not in its domain | rules that let `improves` hold up and serve, which the same assertions must refuse |
| all or none | a keyed list with one criterion that lost its keyword is refused at that line, a keyed list under no milestone heading is refused, and so is a plan with no keyed list, under which a facts file could state a criterion | the refusal removed, so the criterion drops out silently |
| plan encoding | plan.md that is not UTF-8 is refused | the plan read without the core's reader |
| tag names | each of the five names is accepted, and `tag(name: :securty_residual)` is refused as not in its domain | one name left out of the extension's rules, which must refuse its tag |
| tag view | of an open `security_residual`, a closed one and an untagged item, `--tag security_residual` lists only the open ones, by severity; an unknown tag is refused | the view reading `tag` instead of `open_tagged` |
| short and whole views | the default view lists the high item and counts the two low ones it leaves out; `--all` lists all three; `tools/track ID` prints a `see` | the core's `facts:` not passed |
| one file per item | an item in a file named after another id is refused | the facts read as one directory of area files |
| line escape | a title holding a line feed and an unassigned code point prints both as tokens, and an argument's tab is a token | the core's own escape used, which leaves the unassigned code point |
| refusal | with a finding, the command prints it, prints no view and exits 1, and the check raises `Erx::Error` | the core's error not turned into `Erx::Error` |
| see form | an empty target, an anchor alone, an absolute path, one holding a line feed and one holding a space are each refused | (none: the form is one expression) |
| see path | a `see` of a regular file passes; a missing file, a bare name of a file in `docs/`, a link to a file outside the root, a `..` path to one, a path through a linked directory, a directory and a name in another case are each refused with the core's reason | the path read without the core's reader |
| see anchor | a `see` anchor naming a heading passes; one naming none, and one into a file that is not Markdown, are refused | the targets never handed to the checker; the anchor cut off before the check |

The tree's own facts are checked by `make check` itself.

## Related documents

* [plan.md](plan.md): the exit criteria and their keywords.
* [strata-track's README](../tools/strata-track/README.md): the core's
  facts, check, views and extension point.
* [LANGUAGE.md](../tools/strata/LANGUAGE.md): Strata's facts, blocks,
  declarations and findings.
* [design-grants.md](design-grants.md): the other Strata program of the
  tree.
