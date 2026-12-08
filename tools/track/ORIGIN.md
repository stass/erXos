# Source origin

Repository: `~/projects/strata-track`, the work tracker's generic core, a
local repository of the project's own with no public remote yet.

Revision: b139e3760213ae2187caaa0528586316ba1e77be ("An adapter's exit,
stack overflow or own Track::Error ends no run")

The work tracker's core, vendored as erXos's own code: the rules
(`track.dl`), the command (`exe/track`) and its library (`lib/`), the
skill (`SKILL.md`) and `LICENSE`
([design-tracker.md](../../docs/design-tracker.md#the-cores-source)). It
runs on Strata, erXos's copy at `tools/strata/lib`, which the command
finds through `require` (put that directory on `RUBYLIB`); erXos's adapter
is `tools/lib/erx/track_adapter.rb`, outside this directory. Nothing of
it is shipped. The import is the committed files of the revision above,
made with `git archive` of `exe`, `lib`, `track.dl`, `SKILL.md` and
`LICENSE`; the archive's SHA-256, as a tar file of those five paths, is
`4003f093d6c7fbae02fb8ecb585fdee9a1e9bff578633f0ee752a336885d6165`, the
`archive_sha256` below. Each file sits at the same path under
`tools/track/`; the inventory below records its SHA-256 and license.

License: BSD-2-Clause, whose text and copyright holder are `LICENSE`; each
source file names it in its SPDX line. It is erXos's own code, written
for the project.

Left out: `README.md` (the core's own description, whose design is
erXos's `docs/design-tracker.md`), `Rakefile`, `test/` and `examples/`
(the core's suite and the example adapter its tests use, which stay in
its repository and run there with `rake check`).

Changes: none. The files are the bytes of the revision. Nobody edits a
file here in place: a change is a commit of the core's repository, with
its tests, and erXos takes it by re-importing that commit whole, with
this file updated, in one commit of its own.

```json
{
  "version": 1,
  "repository": "~/projects/strata-track",
  "revision": "b139e3760213ae2187caaa0528586316ba1e77be",
  "archive_sha256": "4003f093d6c7fbae02fb8ecb585fdee9a1e9bff578633f0ee752a336885d6165",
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
    "SKILL.md": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed SKILL.md: the skill text of the core, under its LICENSE (BSD-2-Clause, copyright (c) 2026 Stanislav Sedov); a skill file carries no SPDX line",
      "reviewed": true,
      "sha256": "270e34ac4b42e83cc0123585bbb18e4a0987f82747289f81fa6a8e916791ae26",
      "kind": "file",
      "non_ascii_lines": []
    },
    "exe/track": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "8291d75587207fb53400e1567760a1c6d763c8d1f263999d0c1006a74cd741ca",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "12d70a616a37cc55616256f602319df7e456bbb73ebfc4de88d7112270fa0e8c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/adapter.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "ff3e020eb5be2a256bf8189eed8cf7c1bd08367e9049c292387f10200f91a3a5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/cli.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "216b3d4ab4394408b235def470e7bb4f2707780506b21d923fc92d98ce5711d0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/edits.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "28dd7fcbc07ae329dc8cdb72884f710a0b6cc608c6de1c0a2c33eec3ff481441",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/errors.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "abc12f24b3af486eacdb024d931dbfa1f9355d92eb0f23535a42fb18c5e8c2fc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/escape.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "c5527e8d4bacb852b49deeb119ecb14fcd975d1ff9ac881078d0c4c4c61635b1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/git.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "3214e80d87b5ef8b17b0071e68ac90288f41ede5de4f0063e0dfd4a8078f620b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/rules.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "1ba19db7e331c58157c6b6499b440275c3dbb0203b50bf804c255d24b2daad3e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/store.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "bf5827dfc19e39cf4d58a111e25063435d75fc37f225db9539590ac112f4e5cf",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/times.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "5c5eca3fecf009e7496de4ab44909a78360fbf5644c36baed8698bef7e6e211e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/view.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "5f52fe2584e5981da99efb13ad167e444d6657d940c7f62e7d08cdff8e713d3f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/track/world.rb": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "d59b334346754d4978b63192c0b0d95b16af2559ea73e2c5c5b1d64ce52aa9f2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "track.dl": {
      "license": "BSD-2-Clause",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "2589a98b3bca2f239beed71e7a5a4900410a5bf012eccbe29080ec54a8dfa2e1",
      "kind": "file",
      "non_ascii_lines": []
    }
  },
  "changes": {}
}
```
