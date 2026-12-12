# strata-track

A work tracker that is a few Datalog files in your project. Each piece of
open work is an **item**, written as [Strata](https://github.com/stass/ruby-strata)
facts in a `.dl` file beside the code it concerns: its title and
severity, what it waits on, which exit criterion it serves, the ideas
tried about it and how each came out, the question it puts to the user,
and a prose body. A rules file derives the views from those facts, and a
read-only `track` command checks them and prints the views.

It answers, from any checkout:

* what can be worked on now: open, waiting on nothing, asking nothing;
* what waits on the user, with the question;
* what holds up a milestone: the open items serving its exit criteria,
  and every open item they wait on;
* which exit criteria no open item serves;
* which investigations have run out of ideas.

The facts are the tracker. A commit that adds, closes or re-plans work
edits the facts in the same commit, so the commit is the update and the
project's history is the journal. Nothing else stores tracker state, so
nothing can disagree with it. There is no write command, no store
outside the project, no lock and no configuration, and the tracker knows
nothing of git or any other version control: it reads files.

`SKILL.md` teaches a coding agent (Claude Code, or any agent that reads
skill files) to read and update the items.

## Install

strata-track lives at <https://github.com/stass/strata-track>. It needs
Ruby 3.2 or later and Strata, which lives at
<https://github.com/stass/ruby-strata>, at commit
`d8d9953d707bd1466d87eac0f42c84333fa26ca2` or later (that commit
brought the text blocks the item bodies use). A project takes one copy
of each, in one of two ways.

**On `RUBYLIB`**: clone both, check Strata out at the commit, put both
`lib/` directories on Ruby's load path and link the commands into
your `PATH`:

```
git clone https://github.com/stass/ruby-strata
git -C ruby-strata checkout d8d9953d707bd1466d87eac0f42c84333fa26ca2
git clone https://github.com/stass/strata-track
export RUBYLIB=$PWD/ruby-strata/lib:$PWD/strata-track/lib
ln -s $PWD/strata-track/exe/track $PWD/strata-track/exe/track-split ~/bin/
```

**Vendored**, for a project that must build offline: copy
strata-track's `lib/`, `exe/` and `track.dl` into the project (for
example under `tools/track/`), and Strata's `lib/` beside them, with a
record of each repository, the commit imported and the SHA-256 of each
file copied. `exe/track` loads `lib/track.rb` beside it and `track.dl`
from the directory above `lib/`, so keep the three together, and put
the vendored Strata's `lib/` on `RUBYLIB` or require it from the
project's own command. An update re-imports both and rewrites the
record in one commit; keep no second copy of the tracker or of
`track.dl`.

Then, in a project, make a `track/` directory at its root and put `.dl`
files in it. Run `track` from the project's root.

To give an agent the workflow, link `SKILL.md` as a skill, for Claude
Code `~/.claude/skills/track/SKILL.md`, and add one line to the
project's agent instructions: "A commit that adds, closes or re-plans
tracked work edits `track/` in the same commit."

## The facts

`track/` holds the facts. Each item is a file of its own,
`track/AREA/ID.dl`, named after the item's id, in a directory for its
area of the project (`track/parser/streaming_parser.dl`); an area's
`README.md` says what the area is. A file named after an item holds that
item's block and nothing else, and every row of an item is in the
item's file, which the check refuses otherwise; facts of no item, such
as the criteria, go in `.dl` files of `track/` itself
(`track/release.dl`). So two branches that add items add different
files and cannot conflict, and two that pick one id collide as one file.
The area means nothing to the rules, and ids are unique across all
areas. Inside a block each fact takes the item's id as its first column
(Strata's blocks, R21 of its LANGUAGE.md).

```
# track/release.dl
criterion(id: "beta", milestone: "1.0").
```

```
# track/parser/streaming_parser.dl
item(id: :streaming_parser, title: "parse input as a stream, not whole", severity: :high) {
  serves(criterion: "beta").
  needs(on: :slow_parse).
  body(text: """
    Large inputs are read whole before parsing starts, so memory grows
    with the input. A streaming reader keeps one buffer.
    """).
}
```

```
# track/parser/slow_parse.dl
item(id: :slow_parse, title: "a 10 MB input takes 4 s to parse", severity: :high) {
  idea(name: :h1, claim: "the lexer copies each token",
       verdict: :refuted, evidence: "profile 2026-12-01: copies are 3% of the time").
  idea(name: :h2, claim: "the error recovery rescans each line",
       verdict: :untested, evidence: "").
  asks(question: "May the parser drop error recovery for inputs over 1 MB?").
}
```

| Fact | Meaning | At most |
|---|---|---|
| `item(id:, title:, severity:)` | the item; severity is `:critical`, `:high`, `:medium` or `:low` | one per id |
| `body(text:)` | prose: why, what is known, where to look; a text block (`"""`) keeps it readable | one per item |
| `needs(on:)` | the item waits until that item is closed | |
| `serves(criterion:)` | the item is work toward that exit criterion | |
| `asks(question:)` | the item waits on the user's answer | one per item |
| `idea(name:, claim:, verdict:, evidence:)` | an idea about the item; verdict `:untested`, `:confirmed`, `:refuted`, `:inconclusive` or `:implemented` | one per name |
| `closed(as:, note:)` | the item is closed `:done`, `:dropped` or `:superseded`, with why | one per item |
| `criterion(id:, milestone:)` | an exit criterion of a milestone (a string id, so `first-boot` works) | one per id |
| `tag_name(name:)` | a kind of open work the project names (`:bug`, `:feature`), stated once in a facts file or by an extension | |
| `tag(name:)` | the item is of that kind; an item carries any number of tags | |

A closed item stays, with its note and its ideas, so what was tried
remains visible; git, not the tracker, forgets. Evidence names where a
result is recorded (a log, a report, a commit); it is text for a reader
and nothing opens it.

## The check

`track` checks the facts before it prints anything, and prints only the
findings when there are any (exit status 1):

* a value outside its closed set or naming no item or criterion
  (Strata's `Dangling`), and more rows than "at most" allows
  (`Duplicate`); a `Dangling` finding or a parse error names the facts
  file, line and column, while a `Duplicate` names the rule of
  `track.dl` it breaks and the duplicated key;
* `needs_cycle`: an item that waits, through any chain, on itself, so it
  could never become ready;
* `needs_gone`: an open item that needs a dropped or superseded one,
  which would otherwise turn ready as if what it needed had been done.

## The views

```
track          the views, short
track --all    the views, every item listed
track ID       one item: title, state, criteria, what it needs and each
               one's state, what needs it, its question, its tags, its
               ideas, any extension relation, and its body
track --tag T  the open items tagged T, by severity and then id
```

`track` prints the open and the closed items counted by severity, then
the views, one line per item (`id severity title`, by severity and then
id): **on the user** (with each question), **ready**, **holds up** each
milestone, **unserved criteria** and **out of ideas** (open, has ideas,
none untested, confirmed or implemented). Each view's heading counts its
items by severity. The views are short: each lists only its critical and
high items, then says how many of lower severity it leaves out, so the
view a session reads every time stays a screen long; the questions on
the user are always listed whole. `track --all` lists every item. Any
other question is answered by reading or grepping the facts.

Every line printed, findings and refusals included, is escaped: each
control character, format character (bidirectional overrides included),
line or paragraph separator, filler and variation selector becomes
`<U+XXXX>`, and each byte of invalid UTF-8 `<0xXX>`, so no title, body or
file name can drive the terminal or forge a line. A body prints one line
of output for each of its lines.

## Reading the project

The command reads `track.dl` from its own installation and, from the
project, only regular files inside it: each entry of the facts directory
whose name ends in `.dl`, each such entry of each of its directories,
and what an extension reads with `Track.read`. Any other regular file,
such as an area's `README.md`, is no facts file; any other entry, a
directory inside an area among them, is refused.
Each component of a path must be an entry of its parent spelled exactly
so, which keeps a file system that ignores case answering as one that
does not, and is checked with `lstat`, and the file is opened
without following a link, so a symbolic link anywhere on the path, a
file with a second hard link, a special file, or a path component that is empty, `.` or `..` is refused,
`track: PATH is not a regular file of the project`, and not skipped;
only a name starting with a dot, such as an editor's lock file, is
skipped. The file opened must be the one `lstat` saw.
Files must be valid UTF-8.

## The extension point

Some facts belong to one project: where its milestones' criteria are
written, or a relation of its own with a check of its own. A project
adds them with a command of its own, a few lines that call `Track.main`
with an extension:

```ruby
Track::Extension.new(
  rules: "relation see(item: item, target: string).", # Strata rules text
  statements: ->(root) { [...] },                       # rows, built with Track.fact
  findings: ->(model, root) { [...] }                   # one line per finding
)
```

Each part is optional. `rules` adds declarations and rules to
`track.dl`; a relation declared there with an `item` column, stated in
the facts, prints in `track ID` as `see: docs/design-parser.md` and is
stated in that item's file (a row belongs to the item its `item` column
names, so a relation that names an item under another column belongs
to none), and a
project states its `tag_name` rows there.
`statements` returns rows the project derives from its own files; they
enter the program beside the rules, so no facts file may state their
relation (Strata's R23): a project whose criteria come from its plan
cannot have a facts file invent one. `findings` runs the project's own
checks on the checked model and returns one line per finding, which
fails the check as a rule's finding does; each finding is escaped
whole, so a line feed in one cannot start a forged line. Either callable refuses by
raising `Track::Error`, and reads project files with `Track.read(root,
path)`, which applies the rules above.

[examples/extension](examples/extension) is what a project's adapter
looks like: `tools/track_plan.rb` reads the criteria from the keywords
of `docs/plan.md`'s exit-criteria lists (`* **stream.** ...`), refusing
a keyed list with a criterion that lost its keyword, states the
project's tag names, and adds `see`, a link from an item to the
document it concerns, whose target must be `path[#anchor]` with the
path a file of the project (a project with a link checker of its own
calls it there, to check the anchor too). Its `tools/track` is the
whole command:

```ruby
require "track"
require_relative "track_plan"

exit Track.main(ARGV, root: File.expand_path("..", __dir__), facts: "docs/track",
                      extension: TrackPlan::EXTENSION, out: $stdout, err: $stderr)
```

`facts:` names the facts directory when it is not `track`, and
`escape:` the function every printed line passes through, for a project
whose terminal output has an escaping function of its own; it defaults
to `Track.escape`, which text from a file name or an argument has
already passed where it entered a message.

## Splitting an area's file

Before an area was a directory it was one file, `track/AREA.dl`. A
branch that appended an item to such a file converts it after rebasing:

```
track-split track/parser.dl
```

writes each of its items to `track/parser/ID.dl` and its leading comment
to `track/parser/README.md`, and removes the file, or keeps in it the
facts of no item. A file that exists with other text is refused, and
nothing of that area's file is written, so the split is safe to run
again; an item two branches both changed is merged by hand. A fact of an
item written outside the item's block, such as a line
`needs(item: :lexer, on: :buffer).` of its own, is no item's statement
to the split, so it stays in `track/parser.dl`; `track` then refuses it
and names the item's file, and it moves into the item's block there by
hand.

## Examples

* [examples/project](examples/project): the stock command over
  `track/`, criteria stated as facts. Run `track` in it.
* [examples/extension](examples/extension): criteria from a plan, and
  the `see` relation. Run `tools/track` in it.

## Development

```
rake check     # the tests and the ASCII-only check; STRATA_LIB names Strata's lib
```

The tests run against fixture projects. Each constraint has a case and
a seeded fault, planted in a copy of `track.dl`, that must make the case
pass; the library's own refusals (escaping, the link and `..` checks,
the extension's findings) were checked by planting faults by hand.

## License

BSD-2-Clause; see [LICENSE](LICENSE).
