# The work tracker

The work tracker is a set of Datalog facts in the tree that hold all
open work outside the roadmap of [plan.md](plan.md) and say what each
piece waits on, which exit criterion of plan.md it serves, which
ideas about it were tried and how each came out, and which question
waits on the user. A small rules file
derives the views from those facts, and `tools/track` prints them. It
reads only regular files of the tree; it knows nothing of git,
worktrees, gates, branches or agents.

What it answers, from any checkout:

* what blocks a milestone: the open items that serve its exit criteria,
  and every open item they wait on;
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

So the tracker is the facts, one rules file and a module of erXos's
own host tooling. It has no store outside the tree, no write command,
no project adapter, no repository of its own to vendor and no skill
file: Strata, which the tree carries, is the only thing it builds on.

## Where the facts live

* `docs/track/*.dl`: the facts, one file per area: a design document
  the work concerns (`wifi.dl` for [design-wifi.md](design-wifi.md),
  `files.dl` for [design-files.md](design-files.md)), a subsystem
  (`runtime.dl`, `build.dl`, `usb.dl`), a watch list (`performance.dl`,
  the suspected costs to measure; `simplification.dl`, the proposals to
  evaluate), and `release.dl` for work that belongs to no one area. One
  file per area keeps parallel branches out of each other's files, and
  one block per item keeps a conflict, when there is one, to a hunk.
  An item states its kind as a tag (`tag(name: :bug)`), which
  `tools/track --tag` lists, and no comment groups the kinds. A watch
  list is an area, not a kind: its file says what its items are, and
  they carry a kind's tag only when they are one. A file's
  leading comment states what its area holds and, for a watch list, its
  rules. The file an item sits in, and any comment in it, mean
  nothing to the rules: ids are unique across all files.
* `tools/lib/erx/track.dl`: the rules.
* `tools/lib/erx/track.rb`: the module that reads plan.md's criteria,
  builds the Strata database, checks it and prints the views.
* `tools/track`: the command, a few lines that call the module.

The facts and the rules are erXos-authored sources and ASCII-only:
`.dl` is one of `SourceText`'s suffixes, so `make check`'s ASCII rule
covers them as it covers the rest.

An item, with everything about it in one block (Strata's blocks, R21 of
[LANGUAGE.md](../tools/strata/LANGUAGE.md): an inner fact takes the
head's id as its first column):

```
# docs/track/files.dl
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

# docs/track/wifi.dl (ordered_stop is an item of docs/track/domains.dl)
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

```
# Closed sets: a value outside them is a Dangling finding.
# A severity's rank orders the views, most severe first.
relation severity(name: symbol, rank: 1..4) lone per name.
severity(name: :critical, rank: 1). severity(name: :high, rank: 2).
severity(name: :medium, rank: 3).   severity(name: :low, rank: 4).
relation closing(name: symbol).
closing(name: :done). closing(name: :dropped). closing(name: :superseded).
relation verdict(name: symbol).
verdict(name: :untested). verdict(name: :confirmed). verdict(name: :refuted).
verdict(name: :inconclusive). verdict(name: :implemented).
# The tags an item may carry, the kinds of open work: major initiatives,
# stopgap replacements, bugs, security residuals and planned features.
# An item carries any number of them, none included: a bug may also be a
# security residual. A security residual is a weakness a release fixes or
# publishes as a downside; it stays open while the weakness exists,
# published or not, and is closed only when fixed or dropped.
relation tag_name(name: symbol).
tag_name(name: :major_initiative). tag_name(name: :stopgap_replacement).
tag_name(name: :bug).              tag_name(name: :security_residual).
tag_name(name: :planned_feature).

# Stated by the module from plan.md, as statements of the program.
relation criterion(id: string, milestone: string) lone per id.

# Stated in docs/track/*.dl.
relation item(id: symbol, title: string, severity: severity) lone per id.
relation closed(item: item, as: closing, note: string) lone per item.
relation needs(item: item, on: item).
relation serves(item: item, criterion: criterion).
relation asks(item: item, question: string) lone per item.
# An item's prose, a Markdown text block, and the documents it points to.
relation body(item: item, text: string) lone per item.
relation see(item: item, target: string).
relation tag(item: item, name: tag_name).
relation idea(item: item, name: symbol, claim: string, verdict: verdict,
              evidence: string) lone per (item, name).
```

Most of the checks the tracker needs are these declarations, which
Strata enforces without a rule:

* one id given to two different items, in one file or two, is a
  `Duplicate` (`lone per id`); the same row stated twice is a
  `Restated` (R22);
* a `needs`, `serves`, `idea`, `closed`, `asks`, `body`, `see` or `tag` that
  names an unknown item or criterion keyword is `Dangling`, because
  those columns are typed by the `item` and `criterion` domains;
* a severity, closing, verdict or tag outside its set is `Dangling`, so a misspelled tag is refused;
* an item closed two ways, asking two questions or with two bodies, or
  two different ideas of one item with one name, is a `Duplicate`.

A `see` target is not a value of a closed set, so no declaration checks
it; the module checks it after the rules (below).

`closed` keeps a finished item with how it ended: `done` with the
commit or test that did it, `dropped` with why, `superseded` with the id
of what replaced it. Every other state is derived:

```
relation open(item: item).
open(item: id) if item(id:), not closed(item: id).

relation waits(item: item, on: item).
waits(item:, on:) if open(item:), needs(item:, on:), open(item: on).
relation blocked(item: item).
blocked(item:) if waits(item:).

relation ready(item: item).
ready(item:) if open(item:), not blocked(item:), not asks(item:).

relation on_user(item: item, question: string).
on_user(item:, question:) if open(item:), asks(item:, question:).

# The open items with each tag: with security_residual, what a release's
# list of security limits answers for (docs/guide/security-limits.md).
relation open_tagged(item: item, tag: tag_name).
open_tagged(item:, tag:) if open(item:), tag(item:, name: tag).

# What holds a milestone up: open items serving its criteria, and what they wait on.
relation holds_up(item: item, milestone: string).
holds_up(item:, milestone:) if open(item:), serves(item:, criterion: c), criterion(id: c, milestone:).
holds_up(item: on, milestone:) if holds_up(item:, milestone:), waits(item:, on:).

# Criteria no open item serves.
relation served(criterion: criterion).
served(criterion:) if serves(item:, criterion:), open(item:).
relation unserved(criterion: criterion, milestone: string).
unserved(criterion: id, milestone:) if criterion(id:, milestone:), not served(criterion: id).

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

The module reads every such list in one pass. A list in which no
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

The rows enter as statements of the program (`Strata.program`'s
`statements:`), beside the rules, not as a facts source, so a facts
file that states a `criterion` is refused by R23: no facts file can
invent a criterion that would satisfy a `serves`. Criteria are never
copied into a `.dl` file.

Whether a criterion is met is not a fact the tracker states: a
hand-written claim would outlive a change to the criterion's words. The
unserved view lists criteria with no open item, met or not, and the
criterion's own tests say which.

## The command

`tools/track` is read-only and has three forms.

* `tools/track` checks the facts and prints the views: on the user
  (each item with its question), ready, what holds up each milestone,
  unserved criteria, and out of ideas. One line per item, `id severity
  title`, sorted by severity's rank and then id.
* `tools/track --tag NAME` prints the open items with the tag NAME,
  under the tag as a heading, one line per item as the views do.
* `tools/track ID` prints one item: its title, severity, whether it is
  open or closed and how, its body, indented two spaces, its tags, the targets it
  sees, the criteria it serves, what it needs with each one's state,
  what needs it, its question, and its ideas with verdict and evidence.

Every form runs the check first and prints no view when it has a finding: a
view of facts that break a rule would answer wrongly. Any other question
is answered by reading or grepping the facts.

Every line the command prints, findings and refusals included, passes
through the host tool's line escape (`Erx::LineEscape.escape`,
[line_escape.rb](../tools/lib/erx/line_escape.rb)) as its last step. A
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

The module reads only regular files inside the tree and follows no
link: `docs/plan.md`, each entry of `docs/track/` whose name ends in
`.dl`, `tools/lib/erx/track.dl`, and each Markdown file a `see` target
names. Before a file is read, its path is checked: each component must
be an entry of its directory spelled exactly so, which no empty, `.` or
`..` component is, so the path stays below the root, and each is
checked with `lstat`: none may be a symbolic link, and the file itself
must be a regular file, or the module refuses it, `track: PATH is not a
regular file of the tree`. A `see` path that fails the check is instead
reported by the document-link checker (below).
Strata's own reader opens a path with `File.open`, which follows links,
so the check runs before Strata is handed the path. A link or a special
file in `docs/track/` is refused, not skipped.

## Concurrency and failure

There is no shared state and no lock: each checkout reads its own
files. Two branches that add items in the same area touch different
lines. Two that each add the same id pass alone and fail together, as a
`Duplicate` (or a `Restated` when the rows are identical), on the
rebased tip's landing gate, where the second is renamed. A branch's
closing of an item shows on master when the branch lands, which is when
it is true there.

The module has one failure path: a plan-reading or file refusal raises
`Erx::Error`, and every `Strata::Error` (a source error, a parse or
program error, `LimitError` past a parsing or evaluation limit) is
caught once at the module's entry and raised as `Erx::Error` with
Strata's one-line message. The check's findings leave the same way, one
line each, so `erx check` fails on them and the command prints them. A
file name or an argument is escaped where it enters a message, so no
line of a message can be forged by one; plan.md that is not valid UTF-8
is refused.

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
the architecture-terms and Fiasco-downsides checks: it reads plan.md's
criteria and every `docs/track/*.dl`, builds the database with
`tools/lib/erx/track.dl`, and fails on any finding, printing each as
Strata does (`file:line:column: message`). When the rules hold, it
checks every `see` target with the document-link checker that `erx
check-sources` runs on the tree's documents (`Erx::DocLinks`,
[doc_links.rb](../tools/lib/erx/doc_links.rb)), as a link held as data:
the same section rule and the same anchors, from one implementation.
The module hands it the targets, each path that passes the path check
above as the listing, and those of them that are Markdown files with
their text; a path that fails is left out, so the checker reports it as
no file of the tree. `tools/track` calls the same function before any
view, so there is one check.

Cost: one Ruby step inside `erx check` that reads each facts file and
plan.md once, and each Markdown file a `see` names once however many
items name it, and evaluates one Strata program over a few thousand
items, with no subprocess, no git and no network. `tools/track` over
2,749 items, their bodies and 1,093 `see` facts runs in 0.9 s on an
Apple silicon Mac with the files in the page cache (Ruby 4.0.9,
the whole command, 3.2 s cold), far below the landing gate's other
costs.

## Refusals and errors

| Condition | Result |
|---|---|
| a facts file does not parse, states a relation a facts file may not state, or passes a Strata limit | the Strata error, `file:line:column: message`; exit status 1, no view |
| a path read is a link, has a link among its components, or is not a regular file | `track: PATH is not a regular file of the tree`; exit status 1 |
| a criterion without a keyword in a list that has them | `docs/plan.md:N: an exit criterion without a keyword in a list that has them`; exit status 1 |
| a finding: duplicate id, dangling item or criterion, value outside a closed set, restated row, `needs_cycle`, `needs_gone` | every finding printed; exit status 1, no view |
| a `see` target that is not a path with an optional anchor (empty, absolute, holding a space or a control character) | `track: item ID sees TARGET, which is no path[#anchor]`, TARGET escaped; exit status 1, no view |
| a `see` path that is no regular file of the tree, or leaves it | `document links: track item ID: names PATH, which is not a file of the tree`; exit status 1, no view |
| a `see` anchor into a file that is not Markdown, or that names no heading | `document links: track item ID: links to PATH#ANCHOR, and PATH is not a document of the tree`, or `..., which is no heading's anchor`; exit status 1, no view |
| `tools/track ID` with no such item | `track: no item ID`, ID escaped; exit status 1 |
| `tools/track --tag NAME` with no such tag | `track: no tag NAME`, NAME escaped; exit status 1 |
| more than one argument other than `--tag NAME`, or another option | the usage line; exit status 2 |

## Tests

`test/host/track_test.rb` calls `Erx::Track.check(root:)` and the
command's printing on fixture roots it writes (a short `docs/plan.md`
and a few `docs/track/*.dl`), so the file glob and the plan reader run as
they do on the tree. Each case names a seeded fault that must make it
fail. The test plants the faults in the rules itself, each by deleting
one rule from a copy of `track.dl`; the faults in the module were
planted by hand when the test was written.

| Case | Passes when | Seeded fault that must fail it |
|---|---|---|
| plan reader | the `0.2` list's keywords become rows with milestone `0.2`; a lower-case bold list item outside an exit-criteria list, and an untracked list, give none | the lead-in flag dropped, so the stray item becomes a criterion |
| all or none | a keyed list with one criterion that lost its keyword is refused at that line | the refusal removed, so the criterion drops out silently |
| criterion owned by the plan | a facts file that states `criterion` is refused | the rows given as a facts source |
| unknown criterion | `serves(criterion: "wfi")` gives one `Dangling` at its line | `serves.criterion` declared `string` |
| duplicate id | one id with two titles in two area files gives one `Duplicate` | the glob reads one file only |
| cycle | `a` needs `b` needs `a` gives `needs_cycle` | the recursive `after` rule deleted |
| needs gone | an open item needing a dropped one gives `needs_gone`; needing a done one gives nothing | `gone` loses its `dropped` rule |
| views | of a ready, a blocked and an asking item only the first is ready; an item that a criterion's item waits on holds up the milestone | the recursive `holds_up` rule deleted |
| unknown tag | `tag(name: :securty_residual)` is refused as not in its domain | the tag columns typed `symbol` |
| tag view | of an open `security_residual`, a closed one, an untagged item and a `bug`, `--tag security_residual` lists only the first; an unknown tag is refused | the `open(item:)` condition deleted from the `open_tagged` rule; the view reading `tag` instead of `open_tagged` |
| out of ideas | an item with refuted and inconclusive ideas is listed; one with an untested idea is not | `hopeful` loses its `untested` rule |
| links | a `docs/track` entry that is a link to a file outside the root is refused | the `lstat` check skipped |
| escaping | a title holding a line feed prints as one line with the feed as a token | the escape dropped |
| refusal | with a finding, the command prints it, prints no view and exits 1 | the views printed before the check |
| see form | an empty target, an anchor alone, an absolute path, one holding a line feed and one holding a space are each refused, the line feed as a token | (none: the form is one expression) |
| see path | a `see` of a regular file passes; a missing file, a bare name of a file in `docs/`, a link to a file outside the root, a `..` path to one, a path through a linked directory, a directory and a name in another case are each refused | the targets never handed to the checker; the exact-name check dropped |
| see anchor | a `see` anchor naming a heading passes; one naming none, and one into a file that is not Markdown, are refused | the anchor cut off before the check |
| body | a text-block body holding quotes, backticks, a backslash and a blank line reads back as written, and again after `Strata.dump` | (none: the text block is Strata's, tested upstream) |
| body escaping | a body's lines print as lines, each indented, with a tab and a bidirectional override as tokens | the body printed as one line |

The tree's own facts are checked by `make check` itself.

## Open decisions

1. **CLAUDE.md's description of open work**, a proposal for the user,
   who edits CLAUDE.md. Its "TODO.md structure" rules and every
   mention of `TODO.md` and `docs/todo-*.md` name `docs/track` instead,
   and it gains the line: "A commit that adds, closes or re-plans work
   edits `docs/track` in the same commit."

## Related documents

* [plan.md](plan.md): the exit criteria and their keywords.
* [LANGUAGE.md](../tools/strata/LANGUAGE.md): Strata's facts, blocks,
  declarations and findings.
* [design-grants.md](design-grants.md): the other Strata program of the
  tree.
