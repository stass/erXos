# Source origin

Repository: https://github.com/stass/strata-track

Revision: 9a550ff5d44c0d2c5a4852ca494ea01826633267 (main, "track-split splits
only an area's file and never writes through a shared inode")

strata-track, the work tracker's core (the facts' reading and placement
check, the rules and the views), imported as erXos's code. erXos's
`tools/track` runs it with erXos's own extension,
`tools/lib/erx/track.rb` ([design-tracker.md](../../docs/design-tracker.md)),
over `docs/track/`, and nothing of it is
shipped. The extension loads it with `require_relative`, and it loads
Strata by name, `require "strata"`: the extension puts the Strata the
tree carries at `tools/strata/`, the commit strata-track's `README.md`
names, first on the load path. The import is the committed files
of the revision above, made with `git archive` of `lib`, `LICENSE`,
`README.md` and `track.dl`; the archive's SHA-256, as a tar file of those
four paths, is
`f5180ab539557c4c7b7262cd1aa751159baf4d7c021a02eefde9b7b46c351512`, the
`archive_sha256` below. Each file sits at the same path under
`tools/strata-track/`; the inventory below records its SHA-256 and
license. `lib/track.rb` loads `track.dl` from the directory above `lib/`,
so the two stay together.

License: BSD-2-Clause, whose text and copyright holder are `LICENSE`; each
source file names it in its header.

Left out: `exe/` (`exe/track`, the stock command, which erXos replaces with
`tools/track`, and `exe/track-split`, the one-time conversion of an area's
file into one file per item, run from a checkout of upstream, not from
this copy), `examples/` (a sample project and a sample extension; erXos's
extension is its own), `test/` and `Rakefile` (upstream's suite and its
task; erXos runs its own host test, `test/host/track_test.rb`), and
`SKILL.md` (upstream's instructions for an agent adopting the tracker).
`lib/track/split.rb`, the library of `exe/track-split`, comes with `lib/`
and nothing in erXos loads it.

The imported `README.md` links some of the files left out (`SKILL.md`,
`examples/extension`) as upstream's paths from its repository root; they
are upstream's files at the revision above. A fix to this copy gets its
regression test in `test/host/track_test.rb`.

Changes: none. The files are the bytes of the revision. Upstream is not
tracked: a fix to this copy is an ordinary edit here, recorded in this
file, and erXos owns it.

```json
{
  "version": 1,
  "repository": "https://github.com/stass/strata-track",
  "revision": "9a550ff5d44c0d2c5a4852ca494ea01826633267",
  "archive_sha256": "f5180ab539557c4c7b7262cd1aa751159baf4d7c021a02eefde9b7b46c351512",
  "exclusions": [],
  "removed": [],
  "files": {
    "LICENSE": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed LICENSE: the BSD 2-Clause License, copyright (c) 2026 Stanislav Sedov",
      "reviewed": true,
      "sha256": "cf910deecf0a9135769a6e228f86be100b62cf1526aeff87782c717c408229d2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "README.md": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed LICENSE and the source headers: the tracker is under the BSD 2-Clause License, copyright (c) 2026 Stanislav Sedov, and each source file's SPDX line says so",
      "reviewed": true,
      "sha256": "3d82dfe92ae50175e917d4a1afd1f4b81aa9541b50938174e113d6cbc3ce85c6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "cbe500e708aa95794d3d306ebd6ce1b428e15ef3ceda0a2f41e605c444f4f7a6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/split.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "be712c6affad8287b96e251d913346ac8ceab622e61dc0fb196fce25f95bdc19",
      "kind": "file",
      "non_ascii_lines": []
    },
    "track.dl": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "fc59f1d29e9de79d37ab73fbb8b9f99c114a4dd6935240f173e416f396b402dc",
      "kind": "file",
      "non_ascii_lines": []
    }
  },
  "changes": {}
}
```
