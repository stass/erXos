# Source origin

Repository: `~/projects/ruby-strata`, the local clone of Strata
(`strata-datalog` on rubygems.org), whose `origin` remote is
`git@github.com:stass/ruby-strata.git`

Revision: ca3bf784e630d5e6e94245d15c4730175d3c1c2b (master, "Describe the
limit options in plain words in strata --help")

Strata, a stratified Datalog engine that runs in the Ruby process that
uses it, imported as erXos's code. It is the engine the grant rules,
`tools/lib/erx/grants.dl`, run on in the manifest check
([design-grants.md](../../docs/design-grants.md#the-rules)); the build
loads it with `require`, and nothing of it is shipped. The import is the
committed files of the revision above, made with `git archive` of `lib`,
`LICENSE` and `LANGUAGE.md`; the archive's SHA-256, as a tar file of those
three paths, is
`13f5060c695c9ddde02fa19bfe9f989dc54fd339a229b5e12f922207eee0a8de`, the
`archive_sha256` below. Each file sits at the same path under
`tools/strata/`; the inventory below records its SHA-256 and license.

License: MIT, whose text and copyright holder are `LICENSE`; each source
file names it in its header.

Left out: `CLAUDE.md` (the upstream repository's working agreement for its
own contributors; erXos's `CLAUDE.md` governs this copy), `strata-datalog.gemspec`
and `Rakefile` (the gem's packaging and its test task; erXos loads the
library from the tree, with `require_relative`, and runs its own host test,
`test/host/strata_vendored_test.rb`), `exe/strata` (the command-line tool,
which erXos does not run), `README.md`, `TODO.md`, `.gitignore`, `docs/` and
`test/` (upstream's own design document and suite, which stay in
upstream's repository). Add `exe/` and the tests when erXos starts using
them. `lib/strata/cli.rb` comes with `lib/` and `lib/strata.rb` does not
load it.

The imported text cites two of the files left out, as upstream's paths
from its repository root: `docs/design.md` (the Ruby interface and the
engine's design, cited by `LANGUAGE.md` and `lib/strata.rb`) and
`test/spec/` (the language's cases). Both are upstream's files at the
revision above, not erXos's `docs/design.md`. A fix to this copy gets its
regression test in `test/host/strata_vendored_test.rb`.

Changes: none. The files are the bytes of the revision. Upstream is not
tracked: a fix to this copy is an ordinary edit here, recorded in this
file, and erXos owns it.

```json
{
  "version": 1,
  "repository": "~/projects/ruby-strata",
  "revision": "ca3bf784e630d5e6e94245d15c4730175d3c1c2b",
  "archive_sha256": "13f5060c695c9ddde02fa19bfe9f989dc54fd339a229b5e12f922207eee0a8de",
  "exclusions": [],
  "removed": [],
  "files": {
    "LANGUAGE.md": {
      "license": "MIT",
      "evidence": "reviewed LICENSE and the source headers: the library is under the MIT License, copyright (c) 2026 Stanislav Sedov, and each source file's SPDX line says so",
      "reviewed": true,
      "sha256": "916485877639f2976407b853e5944c4483b4cfa29d128faeb48a6242323a9193",
      "kind": "file",
      "non_ascii_lines": []
    },
    "LICENSE": {
      "license": "MIT",
      "evidence": "reviewed LICENSE: the MIT License, copyright (c) 2026 Stanislav Sedov",
      "reviewed": true,
      "sha256": "2ef4c5842333fd8ca843444ebb3b7856b93dd7683de649454cbe82a623d5bc1e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "7c2f2b3ac4eb5d31b3f0053048d8c8073a6b2357d9b27df0804a8f0d9bdad428",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/checker.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "c9ddaa640286e0dc22e1d70cb2defbc67a678734bb69b02857dfeee62c5a1e25",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/cli.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "b51a977ed2347b7f31e45a5dd64babf425dfbf103b57f5e5700373ccff3e5c1d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/compile.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "ade7a97f8a5323b994297cf41d22b61d3e4c6eb42396aa791d369812354b7947",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/database.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "d40d5e7acba3ee7253168949ef14dbf2c7c69c57bd8dd2ca2443c46f21ecef46",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/declarations.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "ca0383cabd00211c1258b4a29578667afa4c6425f1da2dcb029a076c477e1916",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/errors.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "2497facd37a412635514c5024c720db9c0489406436254bf999f6d34a3f78e63",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/evaluator.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "06a73bf99e405ef8e07207c590c907aa2ffa307d2d2594d0f57e0a142388f25c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/fact_reader.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "e41416d03691dfee42ccf130ae41f37a2f517416d013381cfb6e8ad20ea80688",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/findings.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "edd7320fd650ec60719d59ae7e55c6dc6316ad59a89ddacad0e5ea92d58837f6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/lexer.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "ab7f31823f6eddc3161dc1f257e1370fcb0003f18e093c585f75e712964dba53",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/memo.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "1705e0364af37c010ba17635c4d8e69011d602d5c85891e3a287f349a1a8f67e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/parser.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "bfab2531d5df56f0568354eaa6b7b3789212982eb12fb718beeb7d32b79d39e0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/plan.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "e2e118ab4f188104cb3f52c5e1a5b689cee41ddd15c5b2becd5e26396c904e78",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/program.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "aa02fb2ad14cf4c98c90806983a40dd548a4e6c0a62e982fc73ac69281de72cc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/query.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "bec6eafb1fcc53775d91510c7dcec78b6c106723dfabbc3b6d9903da0d17d2ce",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/reading.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "2e35f7598a1255b871a52282c907474087c2ced1d4b312113a2a6824e4a11ee9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/source.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "809f12cc228abb90c4cfff2f9d8ccd9b5d20f8c7e85882a34f5d5a99b3564629",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/statements.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "16992654578fe1f2ae1ed5e44a8544d9f36c8bfef7c3824bb6ed2ab847078665",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/store.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "2feefdddfa18741ec0605b615289d71c4dd81206188562e0a2aa905d873a8dda",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/syntax.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "f1db4004d8679ea0f6de55950a55d3372881a0b05fe8413a3c1d5b48f24bf863",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/value.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "8af8a0423ad3ac0dc2baf2ea72fc9164f0bc7da41966b44265ad2cdedf164f51",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/strata/version.rb": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "005f82c6469498f52afb2651831ebbd6c5d146a138ea148b31adff543b683013",
      "kind": "file",
      "non_ascii_lines": []
    }
  },
  "changes": {}
}
```
