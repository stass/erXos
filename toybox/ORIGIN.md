# Source origin

Repository: https://github.com/landley/toybox

Revision: 0.8.15

toybox 0.8.15, Rob Landley's multicall UNIX command set, imported as
erXos's code (docs/design-programs.md, toybox). The release archive is
`https://landley.net/toybox/downloads/toybox-0.8.15.tar.gz`, pinned in
`deps.lock` at the SHA-256 below; GitHub's archive of tag `0.8.15`
(SHA-256 `52452b68a6cf50f9a9728b0f844b03c4dd1f70463675b202e6cf0475bda3934f`)
unpacks to an identical tree. The import
leaves out `kconfig/` (Linux's kconfig, GPL-2.0, never read or built),
`www/` and `mkroot/`, as the exclusions below say.

Each file erXos changes says so in a `Modified by erXos` notice at its top:
`lib/xwrap.c`, `lib/lib.h` and `toys/posix/xargs.c`, whose commands start
over `posix_spawnp`, and `lib/portability.h`, which builds for erXos
(`-D__erxos__`) as for Linux, erXos's C library being musl. erXos's first
tier has no `fork`, `vfork` or `exec`, so its build leaves out `xfork`
(`lib/portability.c`), `xvdaemon`, `xexec` and `xvforkwrap`, and
`xpopen_setup` refuses the two cases that need a forked child: a callback,
and a second copy of toybox itself, which `tar` starts to extract or list a
compressed archive from input it cannot seek back in, such as a pipe
(docs/design-programs.md, toybox). On erXos,
`xargs` goes on when `liberx` refuses its `SIGUSR1` and `SIGUSR2` handlers.

The inventory records the imported bytes and their license evidence.
Third-party notices remain in their original files.

```json
{
  "version": 1,
  "repository": "https://github.com/landley/toybox",
  "revision": "0.8.15",
  "archive_sha256": "44e2bab43dfe2c171743297631ce558c6d9ed38b87a66fd751cef617574b375e",
  "exclusions": [
    {
      "path": "kconfig",
      "reason": "Linux's kconfig and menuconfig, under GPL-2.0; erXos never reads or builds them: the build configures toybox with scripts/kconfig.c, toybox's own 0BSD reader (docs/design-programs.md, toybox)"
    },
    {
      "path": "www",
      "reason": "toybox's web site and its documentation, which no build reads"
    },
    {
      "path": "mkroot",
      "reason": "toybox's root file system builder, which downloads and builds a Linux system; erXos builds its images itself"
    }
  ],
  "removed": [],
  "files": {
    ".github/workflows/toybox.yml": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "efcad1aad8dca1b125d9908e94341d6d481aebcfc67c5963d96dbcc0a04c48bf",
      "kind": "file",
      "non_ascii_lines": []
    },
    ".gitignore": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3e68cde765b30e0bcedab3d95649c333bd7db633d42b2703aa00af5451dea50e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "Config.in": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "950f7aa4c5910f5dc602ce491829d1845f3234f8f067a77c4505bf2323d40862",
      "kind": "file",
      "non_ascii_lines": []
    },
    "LICENSE": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE: the zero-clause BSD license, copyright (C) 2006, 2019 Rob Landley",
      "reviewed": true,
      "sha256": "948039f91e7e23916019047a035c69214447323c5fc272aefc0fd21e505bf41d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "Makefile": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3da9d5e718a0be530db571f3b77336d1f9617cc53bf32144c0bc4a9774b6e7d0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "README": {
      "license": "0BSD",
      "evidence": "reviewed README: its legal words are the title of a talk it links to; it carries no notice of its own and the release grant of LICENSE covers it",
      "reviewed": true,
      "sha256": "ac3e710c10b13599698674c1e440963418ef9bfc14a0a6a02ef1fe50727e15d6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "configure": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6dc3e7d48be3f7ce2973257e02080a0c0793a8ac60fbd1cfe41767f8bebc8c74",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/args.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "176c0f8a63528085ac3a23d26f4e5bed01abd96fc92d8953943cc74458db3f17",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/commas.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fea176aa27a80b87bdf9000fc09078a380fd5fd4e5ac79abb7fcde27bd967e53",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/deflate.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "03cea326a34b498228d0d08dd3bed8265cf87b8c6c21caeda33090b1a6f9c797",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/dirtree.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b07f0367f385c19c3355ae627585bd9368df7c844d559838ef826755e7aeb2e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/elf.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "14620e1faf7e0e4f2ab67b716c74b74e01cd3490195c7c11540d8c6f8db745ef",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/env.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9997e299a94f6442c3df6151efb0741387d72bc132dbec3a4937383e4d90199a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/hash.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "38dac9744df94223f789998eb103873d3831cd4d759381cf00895ebf7e90ff95",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/lib.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "25521f5e6fd805fe9fbfe4774f5c8eb099a143516cc3cccdcee5d844752b96b5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/lib.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "36852c3f6972284e06d92891cdf4c1a0a2746cda43b6a29a61cbf729c4fec3df",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/llist.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c09a79c9ae34f1d1873d8f5c09a603c25187d4b3ba7b09d9539dca43e110a228",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/lsm.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "04651270c50374ae66ca55dea12897bab13e6170b83ffdd9051f166f361b441d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/net.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bc175795475883dd3f692a6b5644fc57eb9a0242d751c1db4888483eadde1774",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/password.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3c3aa35aab05b67ee9d1a5b946352e10eb0bfeed91b2ed4dc6c0d186ea30eb35",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/portability.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "eeb0904bde5174a40d4a147175d4850aa098a6963a65ea4efb5bb1a771a69f3c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/portability.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "28ef030d36fd2636a29434d78119ed39ba126939cf202dec7fcd35de196a6abd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/toyflags.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bda01cab378883850cf6cf030aee43a3f46096643bca406cb102c2489c25610e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/tty.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e06e5695c3b6319a90258f5a947abdff8e78d6ae99f00bb55a9e5157fb303ab1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/utf8.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "014e00ab7c0dcc9c7b1f8a7f68cf3a848b830d67dce093dc95693b54152bd389",
      "kind": "file",
      "non_ascii_lines": []
    },
    "lib/xwrap.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2e67e00f9421f835b684367f3a2d382a5fb5812e98328cc5150d5aa23d3b604a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "main.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f8d61644f041345a894aff73e68806e2bda599e2add2c22c221028f355a3566a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/android_miniconfig": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7246981ba7cd9056414658c5bcb0a556d83854a8c80936e3247d2e9e01b8f016",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/change.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d40fe7b3a4cee6f3065ce1d3ec750401f5e51a3fa119707a2d7c3d9b53e0aa0a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/freebsd_miniconfig": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "891af2bc760dbf32b107a44e27ca89e0f91c1adea811dfe80680cacb80bb209c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/genconfig.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e3e2305e9f74c9158a9a6d062aab66139e44a030eeb032763e34fa8879405b97",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/git-static-index.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3cceec9eb46e57e6fc697cb91f0cab95769a9e1906eb58b0fa96af5cfc8fe25e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/help.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a5d8c6a94d5d3d0f9906e81c3ba205b423f43b9f61c2deed2a8718f3e3449f31",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/install.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "14683a1cee2451801575892f6b7cab42cec0e67f6330d657127e124100830503",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/install.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "27cd3071e4eb39a3b11c0ff53d3c5b8c93f384e42332771d83ccc7fb8d2df26a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/kconfig.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "302db3006cc45615210f9e0b20853e03392f7cb180d1298af3738007cc985641",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/macos_miniconfig": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5f0ad75759c79d80464f2c695c8f91b29e8107ee03dc211d29f58b126ba29042",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/make.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d0c779d3ad09786e0ff7bdef0e2076bb0e71566e96c3ead923cae50511edca6c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/mcm-buildall.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "68e8fe3844dad63f253541649283ba7f462c0401c7f65f00ff19dce4db87d4f3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/mkflags.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2cffd7fd4ac90b96a1846c8be6c99674d4475250e8878bf138a629e868d0e8b4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/mkroot.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fdc16d54029deb9d1df37236e310bd18920b62e0a9deb3227aa2cd96ff00f1f9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/mkstatus.py": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e81da6075fcd7977fa834765a92882cbdae852815d63404472cc22404936240b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/portability.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cdbe1b2709cf3cb9b06f534d5374521e9807cb88fb1a04202d88f0783260dacb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/build.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "db1887b9958a473b914efb53eb09a049700ea853014b84bc6807d99bec38c67f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/generated/config.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1004dcbd7803f837b27b77aec11da4500fba3ccfeb9d69f3c1be64b59ebfd4db",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/generated/flags.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9d579c98c51a741f7f3ead46e1941844d134bfe98c32a04a47ac84b4c6cc2ca5",
      "kind": "file",
      "non_ascii_lines": [
        "a266b499c077fe899600c95c57d6d91625a6b27a76b75bca96324520f3db9bdc",
        "3add1891e1cdbd51c38a8638e11fe7ba8a0ca04ba54c714823ccc4b2af9dee6f"
      ]
    },
    "scripts/prereq/generated/globals.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "13f48128d0a3c9f7a2415a58b4105d8bf00286be13ae99148a4f0aecba095bf9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/generated/help.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4e7f62a2cc41531fb74877bebaeea3cf32ee06bd820a97782e1be30ff2588ca5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/generated/newtoys.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "11b220c0fff4cdc42e6262787a8f431c235b7e38d3a91c966d1ae0e7eb617c71",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/generated/tags.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "01ba4719c80b6fe911b091a7c05124b64eeece964e09c058ef8f9805daca546b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/recreate.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "45823997ef00bb786ac9c34f7522313cf0911cd2b33fd51419d9542b37f73a0c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/prereq/use.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6431307d1fdc96bd5a473e5162b8b3642ba777fcb9dd7f8c17c23a9fdbf3eaf7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/probes/GLOBALS": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a85232528a97279eb11feb3401442fff8248a80fedb778687b1ff5c2cbec19b0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/probes/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2018390f115af68a60005a5b22085cebc7954ab18c56a3cf615020c0b53a563a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/probes/bloatcheck": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f9174416e2a08ff1b1c8f1bc922404c82cb1fa722e7a2a65ed36c1b8ff3977d2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/probes/cmd2dpkg": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6ae06e0009c7a6b9bccd0e5e68f6ffcd3ea522bfc78321f65611d230c4a7773f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/probes/findglobals": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0c5e92fc0ed2bb2bff018e839c263d1f7113deda2ebcd71ce6c13badd2e7e07b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/probes/showasm": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "47e527a921be64efb573da0937bf4d9d0229738c62efa4cef4880b6c88a35d54",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/runtest.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fa96112258379b24957d9807d3bd6de1811558ac4aaa8d0958d9f13704de59dc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/single.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d74102dbb5e53c661832eb7cc3547b1b1bf722851e0acc057aa1e82e0e95535a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "scripts/test.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "448d2e643408aaa58be5dada7a67907ee865f82f5c4749901151b8c966953e5e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/README.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ecbfc872a54f3aa48723279ddf3f1ba9a6e520886487517f41fdf3bbbf0cfec7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/awk.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cd6e661c4d7b061e001d5ec31551351d3acf7014818054b2c05dc9683415eacf",
      "kind": "file",
      "non_ascii_lines": [
        "a18d6926a2593bb78cf5093cbaea9c63e6cb2d6f6fd2eddfe5e1c9ae062bd352",
        "7d6b41f202158c300a6f219f0e0c3482cba2e65788bba596e5f71c858d5bd367",
        "636367b0d833c35ac3e569ee93fc085691b9aea95b81ff3aed070c3a2762c649",
        "c289f1e5605406125cfb688c3b9e9542c6695e65a489c33b2b9b58880cee0eea",
        "12d8344f322f48bb849fa0aba562b7e9420ad7c78cb76536884f2d86a07ebb7b",
        "97186ad437df46d1c24c1fc926c80191f2c67a9f45ebeba819b3c1eb7f41de9d",
        "d4570796392b1ea95ea109ea8c409a503c0a4c999000a6641b61864c3508b05c",
        "925dbb76c95630d07d48661cee1ff5e82d0dee3d6685310445537b1c519f7c89",
        "7c97893d44810656985042aae2bfd3275daf6188079101da011c55e9e50a7e0c",
        "056bb1f24f2ca2d0ad49260037d149f78baecfef78e7915662af4d53472b86f2",
        "ed1b50bc174cc0d155d642cb076bdfdb1d83b394d714450fec49cda86a939117",
        "9516b78c7e99b241fc797ff59d2954629dd7f1ebec0b43214ba58321155abd5d",
        "07564f3840e6dde4edff2cbf7f1046027112e1f560e90b276b5a161f8a8e172c"
      ]
    },
    "tests/base32.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "94774a121bdfd897450ae585b05ea23cdb5db5883f7f47e7d4e0a5ea4e96e934",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/base64.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f270294784cd0d3d98bc0b09eacda06309db6b25d20479ed904c9e3029be24a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/basename.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3392a42fe0da1f2d95c90437338455eaefaec949deeb10d11986eb89bc260dd6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/bc.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1f90e43c11c3aa42244db53226045d448fa0eb18d9bcf72f63564834b1c469fc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/blkid.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1d2bc2820ff3a04627f10c15711208b1468ceb4f41d48cf2a080034545c921c3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/bzcat.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "295cc570e61ee3cb02ceba6e1ec159b152c582aa79507be5410ef2a5ef987ba4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/cat.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bd6925030924c047ec883ffbe65d15961b7686bbe12680f8f0bcfdfb797bdc0a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/chattr.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2f3f9ca9a9d7aada1f0a7a850dd7c9106f2b2e77bb9c04ff4f97d6094a60f59e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/chgrp.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "89ea208172793f29f16b94f4cb13c4749130dffb67fc39a268a8dee6f64bc0b7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/chmod.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c41956d91ff705f1920bedb571773b1e95f31982b3920dc94f23a19828841e06",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/chown.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "240882a1fc91b989c3388fa59078de27ef709a6ad0efab9c028709138242f37e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/cksum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "062c1eefb9f9da285635ddbe8df992e3374af1f94026f132cb1b56b0fa39447e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/cmp.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4c106b0aafed7dd4f256bce04f8448f6bb6a85ad63dc6daf4a7a6d04d18a1abe",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/comm.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "85f9d67d0d3e2ca632f8b4f61d6fb43695d32314ea097154ce0d92510fda72ec",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/cp.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6e4b5ace98705feb3bb94461a75db3e94deb2ab8a7675c471bb5f733936efe4c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/cpio.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "68c20288e7fea90ec155a57b3eba9b5e96d69c31fe50dd4dc85644533824bb00",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/cut.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c3089d43cccd5cc71a709484c4e94e1be27b753c46cfc87b316674fa05559567",
      "kind": "file",
      "non_ascii_lines": [
        "32cce26d647d28c30b043561f67b0737204cd3c5e0f24fc1a4375cccedf4fd3f",
        "ab6ac499b424f9731c450044d3b710a919e80e092f584a9a9675354ee2534e62",
        "62cb8883068eff93255387ba4d79e99abbb0337c2e63961c1fe794513363af81"
      ]
    },
    "tests/date.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "843a9b4a86d75ed8c7e1c3b52b2d7456a557c40f7862b364160ed9d002af6fe4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/dd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "feee61539689c6a610bcab2115b4749f5e1b7cf891f25ea3fdf9bad19030bb2c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/demo_number.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f4024db62475be8e4889f79c615f391827f2fcc329c48bd8c371e6f35505add0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/devmem.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cf61a60f9036af9488cf88cb0d4de1050d6228b6f4638ed994c8940b1b38f53e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/diff.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e9441b721fdbe2612f903a0d1917169f7cda1239c901fecd355acc16313ddca1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/dirname.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b85e77e5b1b611abc4f4e53eb213fe46658ba0853c59a7d13401049aa11fc9b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/du.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9b84a732059ab708057f9622a175fb2c1ff2201184d6bed621639dee169a88dc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/echo.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f565db9ff14d76c7bea2acf270d3257a8eb699087003f51cad6a93c226daa155",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/env.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "967a76f27bc3f2d8b2986e23c67ef65a5584138bfc0a48909c34116e47b4549a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/expand.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3a52288f909d03c46eabf64d5b5b534fcbfdc909dc38d89150966a030515f937",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/expr.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8d0391e291f74e75a0bf57b98407898d36fa29ee4b3ffde5255d777f07d867bb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/factor.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9a4e3df98603e40de4a5df1f79184ff8b813b3886fc830de26eb6ea08b8f53f1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/fallocate.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d5f1f37d8338400c663e789ccd2bd32fbd82bfc1c51785dc0b74e4077795fbc3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/file.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "10b41a7be41f215bb66a66cdd3006ea3aab4dc45a686f9a30fd532c845dd3aaf",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/add.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "047b83f4df599ed192bce9a57910bc97a3d77f2a81bb68c40b643daed07c3d42",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/add_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "de9e5b24d24619e6cb954dffe94d661a4efc650de83a68288736b51cce647804",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/arctan.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2be1b8d767563b9986221ba8a3a3a492f228fec2dc44e1217512f26030afd2db",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/arctan_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ff8465df2ae9253952217f8d5e97349e480b84fb71dd78b2f945ed24acb33c24",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/arrays.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e864acddd8d60abe20bf06861d5f906cb664367a61f43242c764503aadceaa4f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/arrays_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b37b33a02fce3c752b526f3309b853a5c3e7827e0930202624d8e4ac2dcc1c9a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/bessel.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5a4f718d0a2766efae210e13c9be135ca2d51516f4974916c513e1b8031c6f0f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/bessel_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5f52dac70c52b0ee789f64bded8db75ad4a22186886d6605767d2c8fa6171ece",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/boolean.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "80f8774f1a9b2c07cb3eac8498a9f89531fe7dba2a1dd556f260b1afdbf87e72",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/boolean_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9562124478249c8764c6994af619f1336eb1eef3f74b357537fdcc98ea2515cb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/cosine.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7abb68d356c6bc1f17ad39c5c4eb28c59cc9099a7ab314ef2adf98823936de0b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/cosine_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6c9368246eeb39707e9619d2243e4b193fad4870dafe1ead11be62d280841af5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/decimal.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "750cf59ef41179b0f3e5037b1b55552cb5fe852555d51591fcb2ab305712aa8a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/decimal_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "767675c0882e766b3a7741f920f30fe4491102f6550df03a479782a6a2335ad4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/divide.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d4b8a8261bdbb3677194bd5e973cad2935d31097c70089f7602f18ebcc7495df",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/divide_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "88b54ffb155ed5dd1bf3a57205583c95b44781d507774523ddb01e86e9e08e42",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/exponent.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1688c7fca9a2581493d2b0681d89bf7ff23f499e52c432ae208d7e762abf09c2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/exponent_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "650c799aa82acf1eaebc43994fa0c99b54b9a1b42580ea0d30a09efacc43b629",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/log.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0e79c288a66011f16d9fc806506607a27ee64e44407688c675489cf0cc805155",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/log_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "762d6dbfe38ccefa9019f48e0f19f88aba58d5c29e23855b3876a6e765d7224b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/misc.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "322cac2da16f0e470cd0ce34643137db33897c68daf28694fc105bbfec769e97",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/misc1.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4c0938e0fc17b051245adc37342a8539dcf9994c9e46339f75d6ced417e1eb13",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/misc1_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1a7aae81fe7c41492660267881c59d0f0e9178214c1052fb6f174362ab8580d6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/misc2.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ed09d1b26ff9dca0ba0e480b836966f8cc56fbd1888f10125f5ba4389972fea5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/misc2_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc999c797e2d882f00ab4d5a139ce49a2af458b8ae2bd725659bb817a7a0b581",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/misc_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cf873ef48262a892165815d756737551ef1cce6df6f120ca12fe1692cabe90c7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/modulus.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4ac999aaefaa00696c688ec58c0f459d82c8568696434fd608d684906b9058a5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/modulus_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c38825f74d29ca28228863e40d4c38e6b8235121fc4b4365e526c4a892aeffb0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/multiply.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "adc7f9ce6bad0a54ff5a25bd39a7476dcf304edda3c04fed1337ce871bc6162b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/multiply_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "63d589a570fa67636a0354d13f237c9013d0ddd0efe447212a06b3b7bc1589f5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/parse.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "79932406962e67fe615a72d590a154a738d8ed70c368187274d6ef87a3a2eeff",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/parse_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "da03c649c2df7e8270a467456f939901d0bc0b766be7f7f369bc7837028271b4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/pi.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2df6dc324303a6c4467f47f8eb0bfb00c017fa68bd46638550357a30bf866567",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/pi_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "186a69169aebc404c844f5f392d5ae946455740bd85eb6c03bd0ac88e28278f8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/power.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1b67c8d763097841f2079d5d177f97842de61b46b65397537b7f16659e155c53",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/power_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ade63a9fd1774b5473db811068528278304b8c714121ed6eb125e0bdf6e8c6cf",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/print.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "75d9c06c6ed5c4154c1f206068109aad2d30aebe247df2335a7bd87c65a16522",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/print_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b8c9bd24f4e3056025a435d73612fec8b5d32f8837ac825772a75ecb49ecd6fc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/script.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9ad39219279a939cab300a076479dcc6439a993030fbbb2cc24b03fc59d6b97a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/sine.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e34a0f38bd4ee0be8fc06af52a64807ad4d7d2dbfd585c453ab0bdf89419357b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/sine_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "884fa419105f821cd628489d7aab15b44c067519fcf9b01e07c7845101694435",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/sqrt.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4834b373cb450be13960f62e3ecf0ad950f7aa449be5784d62b6a326b6d10fe9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/sqrt_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7ab6875bbfd9b0085a704b0e277931b98fda3b68e8a242e588dc069a1632f01c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/subtract.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "93d53f56942f0a331f0546f1c6067b860bceb8e25ef0acdfcdb8c0cf9f0d5fac",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/subtract_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0bbd0827cee48472f2942d3ad9fc4214533bc3a1646afa04540b211b05ccb1e7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/vars.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4627807381aa3b1b5578b9f0e2e05ab4bed435d8506b565ad4e2aa293ead3aec",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bc/vars_results.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3ee91c1ef368e345e1526ffb53c0091feca0cf3afdf5e733d9396a94ba7ffad5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/cramfs.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a3d349f767bfe9e60b707b04da513d6dec0181b88fd8fd480847149635bfaa08",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/ext2.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "01b6dbd1c43937d48d1906b2dd58986f3b05309c8ec5a78134a5b4521fc98d77",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/ext3.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a6b24f910b66a0c796ab4ff5b3415fdd1b6609af4e82fde63167cf82a2af5a66",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/ext4.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c743a42ac61c2756fb8808e40a399b02e71e369cbccb8338573e488a4f2f0b58",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/f2fs.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ca752ede0fc38d41901600e327ba1130a0e721f12d6db681847707023ef3e719",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/fat32.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "be7fae748cce09a8cb380782b6b0b8631c64ca5abfb21b9f07215a935c168315",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/iso.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "364381b5bf6c7fcfaf26b039c33f08e4ad296aef5de7755f55d520f622e41fe7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/minix.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "315aca1aebc5618a1d37496c6b2e68b1dfa8713ea19b9c4222b9259318cb7010",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/msdos.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cd037aa277097a389a121745b78762d60d696db8faa3701c80adf6988397bc14",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/ntfs.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b68e4a1882cd50701ae885d9870bc1dfdbb08e6b5548b056fc50c280c029ffa",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/reiser3.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "178db85686064131df4aa401f1a9f4a4e3f7fe5afe8e6574b0a497efceef5533",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/squashfs.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3a66b8c604899ed0103eedce84825a973053dbee114ebbfe396124f58b06f32b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/vfat.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f78c64d5031bea31a7204b453834dca4f354718707ddbd7ea35ba769a9d6cf1e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/blkid/xfs.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7e55f6e18c961b5f4cf00f61f86f6b79c21235e431c8e9aa1d058a026f02677a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bzcat/badcrc.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fd6888e2157b5f6efbad99eedfa582d3f8922d53ab6ef39d178f3cda95ab69ed",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bzcat/overflow.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "daf20a2773680de2e80514d33d7fe85d35b79b8a5d61627b5b5b63e739dd6e7d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/bzcat/runcnt_overflow.bz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0699534e14f0002bffbf2fb9c304f6dd6ed910774df327b376f42b01e487b234",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/elf/fdstatic": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "22e16db81ef5838480ce22910bb6d15d7c5d75417f44874bd5780692e427b998",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/elf/ndk-elf-note-full": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bb4383ae94bd1cbfdbacfba70a787e5c23df8caaeaf6da8d25415ac7abf19b56",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/elf/ndk-elf-note-shflags": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6ec45b2214afab792d86fec59222a0fb71008886a6dfc39447748b581b95baf2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/elf/ndk-elf-note-short": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f56d92d12f78b935e1361743fdc42956f9ceba8707ac0d78524faff087041a67",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/java.class": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "17b3e343a6f0262c5c6143403d9a1e689a7e0e6eba25ecc4bb59c4b50df83f95",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/dir.tar": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f304183d8f5cf98deee0876353bb91b7e4da5fc6716c3d7937b435c1890f7738",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/long_path.tar": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "50d99b1e250d3a288375964a904580664ec73fcf9556d792767cc5df6724a3e3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/oldsparse.tgz": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7876c147b5e32477564a5d579d33507e2e2733235a9c423a36490e11f64536f7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/tar.7z": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b4fba428a7223cc218308dc4a6a2bfca2f627fd764132dbcaf29b3ce03a614b1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/tar.tar": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "79eb0e1b08834ed40fdfe4bc8239a0c2486fd95d867cb6a56e58fc0f216a4802",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/tar.tbz2": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "aad15297aec5ef2531fe20438a60335849dc1cc4882368accd1bd2961096fa20",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/tar.tgz": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9f32911c27db8863a4462428755d971785de4a0d5476ae102dfddbe16223d339",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/tar/tar.txz": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "46564a6985b988ba81799ca3f16a253ae9903d1a2f5bffc543dc7f50c06a2ff2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/utf8/0xabad1dea.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "64015ff2a9ea2dccb950f47029161eaaa5c6b38daa3212ff82d33234d9f1c99a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/utf8/arabic.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bba93e55ad5ee3d13109fbad3717881cf8ec9466d85d431f75baaad9580e14e3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/utf8/bad.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "36560d3b3f61c31c149cadeb6579d60e10f070909bc48d5c08c854e8e4f0ae18",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/utf8/japan.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1a0d53cddcd174a7050075a9e6921e8f0c7a830a09dd9a2e32c92f576e6f8faa",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/utf8/test1.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "07163a7cbe724ec67c98b1dc71e340ab3ca94039bd37104b0472d64a004ff661",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/utf8/test2.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7049f39e0dfcc8a709f4b03f380d3f8300b58ac800bf6428c09c03e29d6aa0dc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/zip/d1/d2/a.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "87428fc522803d31065e7bce3cf03fe475096631e5e07bbd7a0fde60c4cf25c7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/zip/d1/d2/b.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a81c31ac62620b9215a14ff00544cb07a55b765594f3ab3be77e70923ae27cf1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/zip/d1/d2/c.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5695d82a086b677962a0b0428ed1a213208285b7b40d7d3604876d36a710302a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/zip/d1/d2/empty.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/zip/d1/d2/x.txt": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "49abd65bbf7f7e40c7055093ed2e3fd75f2f602f2c5fcf955c213e3135eb03f7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/files/zip/example.zip": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b3dc08f70a5d8980673843b09e8cb25d6aa8cdd164c8c26a4760a3f46a340fc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/find.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "df3b6da42f8b188632be146a5c94c515b2bb8e8f9235978d1d2e737ed727c804",
      "kind": "file",
      "non_ascii_lines": [
        "ab592b986bae51e18fbe6775137d7aca2d419a977710ff866f2950781ff442ac"
      ]
    },
    "tests/fmt.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1f770a68c949c989e381ecd33ed9281d1cee0b9730fb36898a2b21123e307fb5",
      "kind": "file",
      "non_ascii_lines": [
        "7b38e1d067c92c67e5ae9d8d2421bef888a66280630417add140dc6cbd3a09bd",
        "f6fd880ad011a7bad50feb29ecd77ed12de10d3d8c0e44e992cb27cb37952ea9",
        "7ad879332262d7237d7704a295ed4c84493acea83591e8ac67621310941a2d0d"
      ]
    },
    "tests/fold.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "47b73f98ea5bcd255fde545d2e0731183c65671d2f5d121aa5fb411161d21abb",
      "kind": "file",
      "non_ascii_lines": [
        "be3e74d248c03898ba2c81d63a71573cdfb7d179cdc86d3942b96538526825b0",
        "a6668090702cd1439d90ade9156859f5ca5f406638e0353721d42878e4ee8fb8",
        "a53279dc5fa18600011fe4c2a6cbce589bad15f61d87422d2b550a12ee63f9ac",
        "650b7034d4e33e3e3fd0957464ea836d34b44f9c5ce56e04f7f1cd5109ca5fb3"
      ]
    },
    "tests/fstype.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9486b9a0da47fffe9a1e0ba483801f3fac96d4b1d2fb0c2f403f8f6eca251525",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/getfattr.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "391d61fdbb3ef651056612572554eaca8d12fac1631d08e4ac65a290b0bd201a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/getopt.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "efc382125ce9092e7a00d928943723b2cfa2eb84f4b1820cbecc8901efc60d6f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/grep.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3ca9c3ab960a119710c3ea830b873635e64b073670d0d176f205a99097e36d6f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/groupadd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "09fa48ebd83e98e0e171ca54988d9dc577404a94ab681c5a8569cecf7a9a70a9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/groupdel.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5afa3ae2e40eafed2974e42aab9fe67ad610903cc4c697ee75154a973cce1e57",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/gunzip.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c057618492280b3d438eebfd2dcceef707117b97fe4f05f12319f0f20626226b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/gzip.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "83da450762298551347da26b1a1e074d147f26cd234d02d9fee0401855c9cfb8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/head.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "55cc1f6f4980f548ff0297045171a77822af5c6497e770eea6b2811827f97d48",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/hexdump.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6727dd2c91ab5b3298936fedc2ead25c89879f6df3c962fcaf2e9d67a5a2a425",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/hostname.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0a03f6ec633614a1bfce1c6e5f0dabb3240586a728e48fae97f4b92adaf2dda3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/httpd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a1cbda0a9ab46bd3a9faef12e28a662ab7b667de2c6b910c2ef8df10e5305eb1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/iconv.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c67234fcf1ef09db13a7bde31ca19ea6350dd55f88eddc8b50f5c76c477fee7e",
      "kind": "file",
      "non_ascii_lines": [
        "a58f61ae4816cceee1f60523d94a2217b01916b7b43300df358a0e4b83208e25",
        "0ba8b21cdea6e6363b6e5890c832238ab1723c4e12161f548fdde29dfc9830ea"
      ]
    },
    "tests/id.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c1a999605abba3e48a97fc3f47f00c660563b3c8f4a82e63b86788b27e142ab7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/ifconfig.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ad63e983b3c0e9eb5796117d4bb952b50f622d0ccbe262e9204425a55a0e136e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/install.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ad87fd397ae5db864a3c37fdfc4407f6f62c02fd06a5f16a5084ec77eaa40238",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/kill.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "504dc17e012b95d90625b53469de7fcf7fe3db2defd2b527d2b41ec19d61a9ec",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/killall.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bc2e130f1396619ef5fa7ac1c02f65eca8db3c7b3cc5c3fc42ac7c0b52e05cfb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/link.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ab407dcbf7b8d8941613fdf3ec0682353e2b6d60200ccebc90fd860ccf48de05",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/ln.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4bb51a6a8786b74e02983567669679f013b081fcff7cb2b41d0ed07b7d7b64b2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/losetup.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a809a01eb5f5cddc80816a57edcfee197080e3385466215a330db5d207cb1a81",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/ls.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0b5a5c722189624b550d80fb2f362379a0cecee858c6e7ea4db48eb28f636224",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/lsattr.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "98a2a98cbf37f124c8df96138d010b0501b616987c89aaf0aa59a9cb5738a871",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/man.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bbbbc417899d8ed6b4a35268367cf6f24864d212d09c1aafa69f1b2454d5e81c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/md5sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f7d1624a5eead9d7904f00b7385610613a10c27d829642887265be80c194776b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/mkdir.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5544727b402f6cebc738c1799fd99f0b37333b018cba75d5dba9db5d724c70bd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/mkfifo.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "74b467cbdf8dcd35ce58353a95b6129944189478b41fd7c2422ad941347e50f2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/mkpasswd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c53dee89164295edb554833ccfbcb98478411ab049999b7a94019fe212896023",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/mktemp.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "acd6c6e644dc65caa284d836ec9e8cf519efaa3692e286b5568cc4df176d3231",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/modinfo.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a032b099d0f064588ac09f62058b8b75c37828ccd7fa9ba17132511297c2dc22",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/more.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d5c5956a5760c421bf93fb15f84aa15fee9778706ae84589e600772a17433859",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/mount.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e4b77c65d479dafb5f13e6deda1dc943217943d77b824fe255b8fb909aaa5e2a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/mv.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "36cd4cfc848d5645cd5d7a2bac5c881bb1717725cbe9e7c88c7f17193934d62a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/nbd-client.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a9a3ed2e5797e02efa7b5676f4bc5f6b9a07e60c1829bf2e2ca503ace68046d5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/netcat.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a41d83da582b3e74fbd0eb18518108ea677203b7e467850a6f69c5dc73660e3b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/nl.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8f098139cd4211bed8df229f651bfbe5f8f8b70cba9377cd0a993881c19d47b4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/paste.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "76ed6e0c11d6f7047819a7c6a5c81fadab6c68725d41916b8e89db647750f55b",
      "kind": "file",
      "non_ascii_lines": [
        "92f03e08837162a5ab61de96ed71cd193b78ec5047697d6349669c1b2ff46e0d",
        "dff08dae56c3fe35f56f7fcc4f01ecd03550e6d2fd738c6dc6ff1c0b862e67ed"
      ]
    },
    "tests/patch.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e6f51004e2d45dbf7003f857ffd66784373393ce96da5eb6562a0f80bc421a66",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/pgrep.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7933ef2e47d0c7ec96c69ab06b67c58116ed38efbde5e259a97ed05308c47bd8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/pidof.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "46ffcbfd36bc70af749f221995ec56a51a1c48a086985cc70dad98fa11dab028",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/pkill.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a8017a9d868f8c9135c93ea76fdbd507c2d5d66907fab187ae3f3f2d9225147b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/printf.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b6e1d304e7ae74927b462f59f9cd0d26f249c825e0980fe22c1914391c46560",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/ps.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c83297091e5a698e5ddd7afc232fb15ab9bba4777dc0a0f5e1db41be9606f52a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/pwd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9b59b7be6c544e3b6ef30888f97dd602d0c6e6e91ce641c35ff6c4234e90b67d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/readelf.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "69ccd66161ff935e2eb279de54432eb7b0b5aef1967bc8fb0f0a0c99d74d79df",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/readlink.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e1eca16958b85d970dc4054df7ee9ca14eaa5bbc2f50d8c4b7d98d00670cf227",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/realpath.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "48c0af087e1877b6814d0e25432bd8a75969bb7a9c92e8a94fa344d18c5edc79",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/renice.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "be5a165f7d542cd8e32ed5988af0ca4e60a8f89a7bc9b2a0a53b191fbe603810",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/rev.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "24e0bceeeaafe688c3082c1c08d69ee849eefb65cb54e26f806086cbe06590f3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/rm.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "99a09a6aca94febb8d3f7039f0d8614d9dec08306fe764017089024e7609acb6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/rmdir.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "550ce5384a0c0007e8d3817401d4a494ec7dc56d098719aecb735b3da7842134",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/sed.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1ad2457d7db8d86defeefeee9e4d80a16a908ce9f0386ddd5c63550f1d668b9c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/seq.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "11019f7283b128e8d609ff90ad7d9e4683a21aaa2a47158136fc5be1f3e02c9f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/setfattr.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a20b70983625cb79d87cc61cef3e9a0e2be1a556a36d06cf70da0b0f0a40ee5e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/sh.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bb53d2fb368a7d01901516ba2491ed591a79a835900cffde41a2d027c118fa12",
      "kind": "file",
      "non_ascii_lines": [
        "94bd32264dfa56b8c060f3a420a2459c9f60d856f61960f1bb94a4afaab15449",
        "a0959291fecfa0c5fec7b91426cdeea2a8a66344d0e300d46226b1fbfb4c7748",
        "f5fb7a2caa775c14ec5247b781961931edb3ad3742e9343b355f384da8ddd748",
        "77f82170c392bdc6853d2aa921c8e8b2b27d64326585c4e949d22e9d58e702fa",
        "c806af9f207b7bd87a807845329eb67d329aa6fa273c112adc4e5e642a2ee7c7",
        "284d330a44e47ecacccd3d972e7074d0d4cfe385ab833e3c5e32fb82213758b4",
        "b99862d3a9538763c4b1542544f5f35738d0853045a372cfecdbaf127d0da1d2",
        "2e744fac810e1db799f1734e77f86daebadc527942e60e29f7988acfeceac0d7",
        "f5fb7a2caa775c14ec5247b781961931edb3ad3742e9343b355f384da8ddd748",
        "8b953b721bf3441645a44d193e48ac7ca47bd80fbc172785114abbf637616b48",
        "c806af9f207b7bd87a807845329eb67d329aa6fa273c112adc4e5e642a2ee7c7",
        "fb56e8ff04991870ea9eb05a293a4fe674c4bd3b3a1c9e0dbd9579d4cd5de12b",
        "b99862d3a9538763c4b1542544f5f35738d0853045a372cfecdbaf127d0da1d2",
        "b7c5eb3e50f8ced2d9056599b71ca54641e595c807f78c517b04bb1e10705c26",
        "368e17ddbac4dbc65fe4e1aa3da435a8ab61a21663b5ed82c0c536886fc8436a"
      ]
    },
    "tests/sha1sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "340fac1fd0907eb15294f5579fc4c5b6bbb62870459bc7db8f4bd09c53dbb121",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/sha224sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc44f75d9ccf024782d3597c1f8834ebc56332a5389535e075e0f65e77ca019c",
      "kind": "symlink",
      "target": "sha1sum.test"
    },
    "tests/sha256sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc44f75d9ccf024782d3597c1f8834ebc56332a5389535e075e0f65e77ca019c",
      "kind": "symlink",
      "target": "sha1sum.test"
    },
    "tests/sha384sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc44f75d9ccf024782d3597c1f8834ebc56332a5389535e075e0f65e77ca019c",
      "kind": "symlink",
      "target": "sha1sum.test"
    },
    "tests/sha3sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc44f75d9ccf024782d3597c1f8834ebc56332a5389535e075e0f65e77ca019c",
      "kind": "symlink",
      "target": "sha1sum.test"
    },
    "tests/sha512sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc44f75d9ccf024782d3597c1f8834ebc56332a5389535e075e0f65e77ca019c",
      "kind": "symlink",
      "target": "sha1sum.test"
    },
    "tests/skeleton.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "453da3a05bbc7495dafe7454d4d4b78c87b33e6c6df7e50f28f492f40b80848e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/sort.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3bfcdc989ccb4f808a4e82e34f643b14210c5000bd08b8d89d15e807e05d78b6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/split.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e745b1fc5f8aa33970832a9a1d73e7f637b02b56060a2cd2928bb6d6faabb1fb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/stat.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2c27d5024afa564eb71d76b6c42dfb9a08e421204f57f05f0fae421bd0f80520",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/strings.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "98f81db3e49ea52b3de8ff3b22b7dc931caa3f6d001731c8c6c6bbc50a53cdc0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/tac.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6c24374955e71e21747310b73e5464d18989074479c03930d6ec895f43223c2f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/tail.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7a1a25718caec0f6dd41a91570eb343fbc0b055eebabbcd32bdac294ab91ac3c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/tar.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1226968561f1a318656abc65026c54ca05dc40f04b7555c7218012bfad169ec3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/taskset.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "220a84cb0f7ea513eebac890cf9dfc94770a57c3999fadd1e8696cb0db57f9be",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/tee.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "166ce6c3a32478a60b7ce873e41df9cd7f62cdda6543566f697d3ccbafa6b7e2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/test.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c53716f8cbd375740c17216167bd27321d470b43610d4ffe64a16f8a0cb5bd20",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/timeout.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9f1ecddeafcbbc607f58caf09a0d49fd33afec67fb4dc026710109ef9f47ee27",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/top.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8ebf01c427bcdda949a50f0436653492644cca0e3900c7aaf74457e54d2ed5a0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/touch.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c8d7d2cd01810933e3678a789c0eb3d1ceeabc5a18f12085f81d5619ac998dac",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/tr.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e5caa5a1846f372e2e69e6262e8b565b59162d5226f08b245b8cf69c363ffe8c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/truncate.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0bec45f4ada377fd3e3c8415a0fd1ff87a893ecc3c0caf569879ac1e6f0bde06",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/tsort.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5e06692561a83a32ba57832a7b5f281008df5d0407411d48539753d4270f328e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/unicode.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d600e8c7a99c19c5ac4a47e6683e9f24202d2ffba001eb9f9c907e6a60eda11c",
      "kind": "file",
      "non_ascii_lines": [
        "f3c50a5ad4d6162d30a0ee2ac810302a0ee2b0b139937c1a465087b5d3c59046",
        "3a4b5ce20d15644fcac3c440891d069f6f3b308a78d16bf16720ad0193dc33b1",
        "20b0b35f82b5e1b13b408424d92f0d52fe398158aa37110c0f5b9bb8a32ac0ac",
        "e9749d4e9d26176a9c21f92f6ecf5237e4e96fc390f7c5f8e8cf623d5513875a",
        "0085fe7bf21b4a202138c342b76ee7c094c6b65bf2f3cbe8d111d21bb82e7b81"
      ]
    },
    "tests/unzip.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fd360c149d00621fd27f51260cd320102e4d238e566a2b6977d229ab3c30818c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/uptime.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c7c77c9544f2a822590da386333e9fc31f944e36bd83a80d0f3b31afdbb70a68",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/useradd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ee171efd5e547c8bbe91011585e5c93c96226f73bd5aac355ae9213c75d8ec86",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/uudecode.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "00a2d508c1772a5331923c1f3f5ebcf89c1391c9fd3ad0f723c9b57c7ae581e9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/uuencode.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "41cb6315aec212f53e048876e52a55a94bf996e5eaef09802a171bd24b65f96c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/uuidgen.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2e9ffb0efa7123124a4bae14d7cda0cd3a355f6163a0c816a92c4eff367432c0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/vi.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2a3dd986c1a5c8ecb2a4c00b0638002a5eced2949b858e92924ad56ea2360c6e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/wc.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2fb45e5b72ecb052e5ce14629e406a44ba0a452abb2e1fbe82589c0ed7592978",
      "kind": "file",
      "non_ascii_lines": [
        "6af11ba9fe1065f2d4a8bf8c129e423cc2a50e34743592dfe8e4084c24132530",
        "7df782c6d8318d107e71f1befc16868774de9899b647418ae56107b61276ad30"
      ]
    },
    "tests/xargs.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fa62662d84927bc8932cb7b02c36c7786d4eca5c21f10e26d1cf1f0c25d5397d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/xxd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5bcabbe3f3309ca63fab91f4efacdfd1554dc005078d4c785f59c7b7efc82c08",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/xzcat.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b344cabc06bc810711f6134c0d9afe8f4d1c76345d6c85156aeda22a3c135cbb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "tests/zcat.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ce8082fbbe4f48a71783e6628b0d2d6403ef8095eadfa2f7fe3ec3a5aabaa76a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys.h": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "97f5ebb48bbbf426680821b35a6d1af34d67d4ece8d010360bb4364b937fde6e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1debb20b32ab9441f95a1f76ee1fe76b6f3c65c725df82e39643660805a9be32",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/getenforce.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b0238b9dc71059f73848b4c50f16f5312ff9ddf75ccccd97242ddfab3d378371",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/load_policy.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8f76f2d959059b1c927e5e54bf45dd65d420f5d25e1cf7cd3ffd8e8fe647b8e6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/log.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ac046fb595eeee13b11c3b0ec3902eb1e99cc8de928f75b9fc7b0fde12cf159c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/restorecon.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8ba6ace732489574ed1ac324df3892e73388c23416418a92dd53b21ccc86d25a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/runcon.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b7098e272a741c287a96f1b2485f0073be55cd3acc1f8c76dc9da6499b83f5e1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/sendevent.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2fb0b6a91b647c9e7b2f48ad8f86dd1a41d13b75de89f86c21a5290d98dbad2f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/android/setenforce.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8d8b47efd83b45d37e97d4052f62e1f64e66dec2903ff72f626caac9faf932a4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "da34c24e7fc4fe1aaf5cf9e0df81be99151456b43284b950b2ce49975041ffc0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/demo_many_options.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a3e98c1f7a764a3bde46d0ad4f556d51c020aee80576748a43da6a32a4f6e8e4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/demo_number.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6c31bf2d60cdf014d141b6e114dba921e90dd809b0900e4775f1eae57c14ceeb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/demo_scankey.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cee2d9b357eef569f3e3a9e76933d568a431d15979eff3d3639d6a494fd2a578",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/demo_utf8towc.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6d1506c48bcd280e7b2b205d6f6a2d8cd3c909fd6615e704e57e5579648ed723",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/hello.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8d0bc4b22076d19d3761d48799c085375c1a5805e27b6b81bbca3feccc3c360a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/hostid.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e99a724194c8f02435edfe765126b4fcf7923c415be8a32d05ac861527b017dd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/logpath.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f3df4cc1c29e482b32ac16235a00005638dcf4559a1f7c5ae790e8fa28df6339",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/example/skeleton.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "98547977ec62085f494ac390e0208bca8411a1cc7227b053c91f8eca581eff00",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4fa07d4a3defe60edb04fd0cff2572c91a3002e99adfc5de14efe766ef9b20ae",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/dmesg.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "212da22b0a54aa69f6b8e9a0470b29668e7bece15ff38998470d9fa30a9d362c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/gzip.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fc96c73c99c7198181d2b3619cd5cb87971762d719c5816a495cd1b08a602cb3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/hostname.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b73fcd44db6529bbd029538d75af60e5256fcd45ec3942d140905f09bf731377",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/killall.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2b09da2d1eaf67b95c2c148aff0bf5a9ed7f9f96aa80f3403f4899ff9fa8496f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/md5sum.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6959b7c4539b217341a823aea1337a13fc797f867501bc8533b736aec5c11718",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/mknod.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "171e79245366b4f50b79530782de95822746ff7bf0f3bf1d600f769b7028df1c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/mktemp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b44b8fae691f87efe261571ec8b71ab9d939030c19c7de41b2e5a4ee254dfea4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/mount.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9c854efc8b4d699b4eea9f00e6f1ae446b2234aac6a020cd293930de41a466fb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/passwd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b59a0512b8112c1bc7fe17adf85d5aa85798db17f4cb8ae9b6199f027abbf69",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/pidof.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a5c1af63192bc2c601ba7f8efa82c98ca2517273660f6290e128c8031e223301",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/seq.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0a0f6df5d28ed3bbbb43174a8c208b5eabf55f2edb6c594122a81e6e50eb6038",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/su.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "622e6ba9a8047b9a4fa15edaf7c11ae68985b39bd4d055e56694431690057062",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/sync.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8b5d817b931456b387f12671bf443c3a26a41399643840671653e84c51bb28da",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/lsb/umount.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e0de31b27fc3a8697f0f8e86a162eabae9060f9cab6dcde2d9b0a1951e4b888a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3e2bf9321432a4bfdea8080b9546a1c22fd3ae8ddd82d81b819ca2ae8795a916",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/ftpget.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ff221db0db3d32816ada376f862be4c60a0879bd8520c64aeffb9be0d77f8ba7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/host.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6303d565feaff6db7473dc8812e60e4002435c3f87c28cce0c22131608ac0bae",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/httpd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ab26bae2bb79b18e23df28c1caae9196aaac44fda6ada2185ece2c6d19539586",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/ifconfig.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "09aed8bc2b1b112534dc5be9fdd1ac6a17bd21966330febdaaeb9b0478012f17",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/microcom.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7a15e9005cf08ceff209637c360d556792022857cb4f3a034676df25e8964e24",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/netcat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "32a47b2e921ae4b63b8d70db77850e3f42811215958706278fd1c6adcac97a70",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/netstat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7c20722486784a5425997a6652a3afeafdbad329c30e13002858f8cd4f08dfca",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/ping.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6a9e141b11b60ebd4c1e6367d84c834ffd4ad16e5c1d7d2869e3d9b6ac34ff7f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/rfkill.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "676eb82c2b1a9d1e3fb5949bfc3489ee2a7a8023fb5e487efeb52aeb38c938e2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/sntp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9ba6435dfaf5578fd22c009b3c6fcfd3518d6376b1ac81ba5dcc10183fe3402b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/tunctl.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "77f8463021ddb957486f13d8e58aa9a72e4e37d42d766e35a73bff5f40f04e44",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/net/wget.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2ca710ae0604307d856d498115f07c907718c3d68b076a5acddb0e82ee4ab1ac",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f0c46ec36698902dc3b0478b8ab46821e22469131cbb9bc7f5b5142f8c18a7b9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/acpi.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d963a148d552926472e01c437c6c6053651daf2b3e80074a342e9063dc98e3d2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/ascii.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9a5d8c171e3fd86b10e57b85f42b8477c166fbaa2cc10d2e03579217652cbada",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/base64.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e5ede8db75a789db350ac5af74977f3c39dea1c492a8a9124aab5238fc43b85e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/blkdiscard.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "836e5aaab3d4b60ddeea3ba80229946d46a1c86d3cc7504d4cdb521cedb093fa",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/blkid.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c3e4504f1d185b7cbcd79920b390684f77b61fc15260e2ed4fc9d2dbea8f552f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/blockdev.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c505e8dd81a339439d9725ea1eab2031842012e13d0d4ad09afb678d3015d945",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/bzcat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "89d1cf01d48846ba473258f84c75e0c17acb387c0cec69502bb216cb2ff709d5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/chcon.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "364e735b8704d82ca8e3dbbd4fe69119642cb8ccbed7d92535864815d349fb97",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/chroot.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "da4a1b6e7aa063dee869e7e619a796b71a95bc737a0c96648ebf311993a611e0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/chrt.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "05688f8d0663469b4ded14c7c4e4a4251bf9bf8ee581ad6901258759e8e3dae7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/clear.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b7ad648a2d5950a0f0e0274a2f374faf106d8a9bb591bf0e754deee182922eae",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/count.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "50c01a8f226cdfd47c3c7d4a09d40a262bd690a720b9d9a4a1fe48e94c5361b9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/devmem.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "aa6488971c95a9b73a6659593d2e32c028a62a06a5a23a20d275e27650922844",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/dos2unix.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c7bbf462ecfe0c6d9ea16835ba177dedb116fdad71063ddd90ac313abdb8205b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/eject.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f5b1623e5521316ac3a0f3e3184d7ca3f8ad2b471d863debc85d652eb07d0709",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/factor.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b758a1722c6982c598a1798f60e56b068017e4c20e46f8e90520b522c2bd5248",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/fallocate.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "867001acd558bd065eb5f3cdf96d9972e22656dade76f345799efc45a1004d44",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/flock.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2d5192b190cca72ba8f2ba191fe31be666a0cc44ec97a22b207edb3af26c39a0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/fmt.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc8181d5bc8d2b21613ea3313e0cdc02de2692ee60496e4b002cc1a8ecd20587",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/free.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e6e6a0602a97ef83d335374ee73b5a662d7ca211e07e6388042ba583450fd53a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/freeramdisk.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b5bded193a900b40ca07ae32ef3bc059e8fdb15e778a4093f769eaafaaaa3e07",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/fsfreeze.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "139252f70353a7a347d7cb66f1845c9e65ce0dbd9296e8f4204eacd4581b5c9f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/fsync.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7701bfd98c5d6b89a564731804fb95bea660d1307db556a7fecd83bceda25e92",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/getopt.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b22bbcfbbb68dffea3f43b2537faf03b22337f45dfb9f54c8ce2d0915378c843",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/gpiod.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ccc17f6600279b4fab0e858f7cff10ecda76b48a4a98c54718c8543fc09c9bd2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/hd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "09066a639ad91eff8e0c2da9b273ff2608de6fb7c47f67ed2c6810b95d96d8cb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/help.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "54c1bc80c18e608e4cb0ca98be54d8c250c24dd076f13a8e03200543b629406a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/hexedit.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9224b3867dc23da62c2efd3e76c4cf6d7eb0555bb420249b1a37bce213820ec1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/hwclock.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0e925c6eae11747d539f12870be8ac073122965894901ab372f829e719bca24f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/i2ctools.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e9d22aa7207270c3d6ff0777baafe5c867775de42a6feb9a26d1be73fcc07e52",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/inotifyd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1649a24a81f57ada2146cf9a82b7c5b74487e826864f7012b9d52a2b111106b1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/insmod.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b55213fb0b95cbef0cda8c1aa4d2e09bb09fd24295575211076fc22d5bf1b142",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/ionice.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d3c298a9f36253599d520a4dd8cc4e234740b987865bc40847667e19d5785ea8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/linux32.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2d297d3cd750fc16a2566c938e413d6e3be7ae3cc196084c725c2ce48c16dc0a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/login.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5e770ce644c7673d676c4cc4d76e00144c99c7f1f7b67bdf89e6db3b92bfe3c0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/losetup.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bdd1fba0e6aa99097908409be6b53f4ed12bcf57ee42d1886c4e9699612dff4e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/lsattr.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "11555a509baf58d64107687511925e89c9c7dba3cba51a45817480737051835a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/lsmod.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8ca337ecfe64747cb3f772b0a9b9ee1cc9c427c1580a306c95a306e29637601f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/lsusb.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "227908c9d69198525fe274d924d5b3de2a9b7152f41c066834702359154c9883",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/makedevs.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc3bca70559ae20cc191b65f1bd95076b3847c1fa2f0e64cfdfdf42754601ed0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/mcookie.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "dee6f278815a942932e25992d8b7438996f446ce8be6b789624b2b23eba0df56",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/memeater.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ce0e0c0e2f9ba1e9bcf73a3978cb6a7e0418f1855bc43798fdc2b6e4479a9d6f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/mix.c": {
      "license": "LicenseRef-public-domain",
      "evidence": "reviewed the file's header: copyright 2014 Brad Conroy, dedicated to the Public Domain",
      "reviewed": true,
      "sha256": "e98e95d8036f180ec611236f979dca277140a290d23a00fe198e9ade42bb5039",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/mkpasswd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5c6c67abab371ffbc8479a5dc2d2aa6c472eb7316e9910de12bb40b6c96fa4cc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/mkswap.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7ac69de21f0f8c70aa3bdaaee9a4246d6b0c7168502af88d94c7ed201c25432a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/modinfo.c": {
      "license": "0BSD",
      "evidence": "reviewed the file: copyright 2012 Andre Renaud, no other notice; \"license\" is a module field name it prints",
      "reviewed": true,
      "sha256": "e0d45d01430f39f2f71f9d07ed7a5a4ef48b4856fd0f11f9536cf9442ec32212",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/mountpoint.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4cf1799ea33f00e0dc741e73d72c07cb4db5d919bc2f4611a7103977cb4a559d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/nbd_client.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d3adddc7062be93ceea7366e7bd21ee3d598b5a01b56c05e549a83d0a6e6abc1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/nbd_server.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4b5d0596f253432b4cd8c036feb27a100911f2adb21231f5a6efae3ddadb2639",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/nologin.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cb7b7c0841fec02ab43093dafa026ba1c4a14c7513520689325c7162ab849566",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/nsenter.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cdf68640c7e7de0e4f6dfaf21d77da0f93835cf5b1eda639ef2bd6b16e80566f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/oneit.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "36f7fc84ff8295846b5b0553b79db0cb0065c4d7797fc30aa3a0a4f76fdd626f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/openvt.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "829464707a51d1bbca0c4633c1b75c26ec6fbbc59cf9f9907463ba87e893102f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/partprobe.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a2253720728c0a70f1664b379daa92ee07f592b9f73317698e939cd442b51b6a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/pivot_root.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e25337cb85ae3de3bf4092f0e6ad901c6065d222af957c8381a8fa039837bffc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/pmap.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d6575e0e42a397da64e186aa8b48744f8fda8b004e8dc5f11e8775c82221703d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/printenv.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c5063e22910b5f55a6956c078996354c4967ad4f2b08de47c221b90bbc71de66",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/pwdx.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cdccc0906208c1b25df1c6a268b8338aaa1f904bb2131c02312d83e68ae74ad2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/pwgen.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b58263c2e37eeba27ba7f10f3a3fb0180efb379a64b07382f36f55f5ae6502cb",
      "kind": "file",
      "non_ascii_lines": [
        "8da24793472947dd911c41d43face2891f650483e621e245aecf4107b5462e24"
      ]
    },
    "toys/other/readahead.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a55eadc08256ebe21c845d2749b00eb030762a90bad22116926963fe41c1e685",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/readelf.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c5efb5f3de9efcab1a2ad1cd71755445556cdc9d5f5d6d4a75295fda78676f29",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/readlink.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "fe44fcbbd5a5a770cc19b2fc8e2bd1f7dd5f902a2cc4ea700789135ccf7e8f11",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/reboot.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0bf4396e12f419a0e10d3e9f32e3c18b22d9ccafb2715dbc6a7b17e75508f479",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/reset.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f4e3399cb9776af527c80c579d8bd4c6b332cd901c6e02acb9cb8474c927b1d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/rev.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6529ef748424a5d8c34fc942dc5f51f4de7b54bb31e4a5879bd1d37682a85518",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/rmmod.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b8ed76d083787300124d5fcc2d4374a76d536f15d54552421129107eae140e6",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/rtcwake.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3a6425fb6ac39e08090df95523696f11de9a58a2ce48bc45f14a62ccc0b89696",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/setfattr.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8e47fe5870ec9740fc8430214aebcd8bfbae1f6906854a88f84616a6261ce050",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/setsid.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0a4c03f301fe5e9d6847b9b00efc303dc97fd9539b57112c28631b54148feef1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/sha3sum.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "598fd2b5f1bafc90974e07afe7c37d7c5602c5dddf98683affc0ea167ac305fd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/shred.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0346a3416ef7d5fb5ffb81d9593d5db67a4ecb42cef5224bc27badeb5db8995e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/shuf.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bd6cc2b5e5bb4e4f6facc369edf7ef0af6f20ce18a69a5820a3f7fb072a45803",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/stat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "436d47dbdbc39e9b483a87445fd0eb405eb245e2b550a451b30c70af711646c4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/swapoff.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "194e39f52bfc903b51def54b85dd6ade336f6205368d0f6bbada2e385669d5c7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/swapon.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a83055908241e9f70e8f7327296df610d16da0334caefd2369586c50d5dac178",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/switch_root.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5c3d58cea81de80d89a42af38ef1a3d5a8734c50ef9f2617935ea40e5ae10e48",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/sysctl.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7eb52ca8cc9cbe223a65558e10e06d12f17521cdf90962f02a58540bdb08df2b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/tac.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f58d12e3f28c5e6aeba3f69b8430a2ff2e1c3282091b9d7d7b2dc36072799d4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/taskset.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6dd9b1091a9ceb20c8e870d4aa750c35c2dbba1e5f0bf9c4a28b775d04172e17",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/timeout.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "aec05810836d18782417ff227897ea5d1e8f188bbbc45861eec2272f1887e277",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/truncate.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "072f32ac261c8914dffeec88e166f315847335ddb541b88336b6bca9a2a00621",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/ts.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bf83d096e73d6e0c8307463dfee7d5111766d8e54bd0af138a48b0144416fb0a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/uclampset.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4b1f339db20ec85c5634755cca44853fb05c45e8dd44beafd52fdd0fda59fb7e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/ucsicontrol.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2268cf5e8a913fbba1e5109a6dc9b0d05f154f8f26418e535f2081af222f600d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/uptime.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9d65dd7e26dabcdee5fa8d58b98cc438ef47ae440117ffb124f7830838c4bc4e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/usleep.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9ea2a2a56bce796872b8d117760ec0dd029b60a2e1d1432c9126dd8dc373c447",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/uuidgen.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "91acc82fb65c45414d084e11c31baef62a38ba2051dcc37c58d478ad77e3a949",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/vconfig.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7fa2c8ecd7f1b1cd1c9029b71cad2c523309745dad2e68233b1f2ed2e01a6e2c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/vmstat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ab9c45f1f67584abb8a2eb09803d9dc583fe61eb2f331313993f673113195706",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/w.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a7704c5628ea5605fee8359a52fb4b71bef69b68ccbc36b96473dd328d1201aa",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/watch.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3526e83cb78f3df96d246800c411bce67ae595ed74c08fdf38e8d9e4536a9527",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/watchdog.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3de57fd7b249071041fb0130799762885dadf14abf43385553fe768578089d60",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/which.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1d37f990bfcfd470c62d94fb6b060454263d436b94e32e985453886b4fb7927b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/xxd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "915bf96a1aeb7ab078bcb8603eb81e7913fedb9d68007ce5f3998877de871b5e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/other/yes.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1c21b248f4a81d80c006ecde6a2ec276735cc5fd026a91eb954f9064bdd45dca",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1cb60b45412a8a3fd5c5359ec9379f5d0d07547615ea327ee5661f626fd88aea",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/arp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "874c09578d4d1f0aa492a8222473527ab8f3be7c3a86c16019b71ec957f6a2cb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/arping.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "aeeba2a5b79e5176123bb965398cb9988c1cea496377e0fb547725332550e4fb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/awk.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "45f80f6b7cb9a35f6fd282f24155d16b20f9d6a2a3fa542898db03d5e6ee96bc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/bc.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0ef11c637868b13945c0d33f46e316050ff4098aaa2c0013c23730b75d4d119e",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/bootchartd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d0da30305e1c73b421ba0e31087dae064e6a01ac3a2743bcc0b81f025aca9734",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/brctl.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f4baa40c426d6a50332a66493aa376463a5f403fecf282cb83a638bac619218",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/chsh.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "74c6e79f78926c4f70af4e413c2fd3b3cc0657404ebfe4d8880b872fb26d26eb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/crond.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f1c6f33a1faaa9e121a331f1ce9faf80231d899e88fb7e4e26a286d496177fe3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/crontab.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b851fbec456167731eb615696572338d4d6d10c2d25b0ceafb0139cc30caacf9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/csplit.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "271c61ca7dbbfc7761bac91498b1ae4d7cd718539281d98f2ffde047529c791f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/dhcp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0ec2d22612e531ec67d5f0e91f76da72e2f38bb4184e492a135ccee400a37628",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/dhcp6.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f9ee646a0f20b8408881039fc496cf2996d8eee3353614081251594d5c3fd02a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/dhcpd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cee37544d707a89e4421eede9de7637e03a1653ea9b46e60928fc7c84c476de5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/diff.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ebe3a398549fba73a4a05a61a8982302281070db6ea42bfe14305c613b56ddd8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/dumpleases.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "187b99416d5d7f04dc3ed111cea23a295aefee72e543c9d5bb8ddf1b60dc4cf8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/expr.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1105ac1b411dd8c537a64ee03e9dcc8b52d3fdbff6515ec068ed394e30d78264",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/fdisk.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1bab0d59a1f1a4b564996b7a15970a6435274709a47fae4375e971d783491241",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/fsck.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "656cd55129750b2000ac40f8860dac673de30e319c2300b67cc2ad9a5ade73bf",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/getfattr.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4217addfbd63039a1d5be10be4e3835ed6990e940b677a02f7887b1857be7a54",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/getty.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "805e67c7494127b6267fd13789c8ea0100858ee827a1c91d97013177860d49da",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/git.c": {
      "license": "0BSD",
      "evidence": "reviewed the file: copyright 2022 Moritz C. Weber under the release grant; a comment cites an algorithm provided to the public domain",
      "reviewed": true,
      "sha256": "8bf8284de93dd93cf6070d492ea88604e7c6250ae81843d98130614b9f8c0b0c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/groupadd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b9686db033397cc02abf141702e5cd94744c35c93014e0edb6c5f4b1b5b9858a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/groupdel.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f5e8af5efd2d19fdbad8553fe7d4b2b37679be34be1c1e6987e3790c6920a1f5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/hexdump.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2eaf4a12216b03a4b2f3b58289ff84bd4c397376edd93ad9f1deda8e371e9d8b",
      "kind": "file",
      "non_ascii_lines": [
        "a4f7df2a915792d497a151e3e81bdc37e142463e12c8b8a02bd36fc79d07a180"
      ]
    },
    "toys/pending/init.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "edddc0422dd07ef54572a6ec3b8d406850cd4a8ca0ac9ffc1fbf1bb25d9cac6c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/ip.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "052dcc73ab1e7bd1e7ca02e3c1f5a67b6cb03ed1c8ac288646fbafba93ac0ae9",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/ipcrm.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d444ff26501019984d75cdb69c21a137d1248594a07e6f51f710505c7bc1b3f3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/ipcs.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "59bd5a0c7733a6b1075a3e0de5cbe19a811f95b1fc6f99c35ffdb91dd5c8912d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/klogd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1d822eac8d38dcb67086a5b767563089e99e3688dc96d4c6a8b7bb68c5d0e48f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/last.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b2ac28a1117c7430a04e23c24d0cf733ad3168d256767af7aa48ea7938f1ed7d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/lsof.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "adba3e90e49b1bd62513361df98c865d59334ea7c070c099b68a520d80095d56",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/man.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4e31269fdbb1be2c35df3f2bc10f2b547b3aa517ac748ff17f425a38288abd2d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/mdev.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5d078f8005fd387e25d5e68426758092496927d6d8384ae183171ccd7a34d67d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/modprobe.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9591f88fe6348c67ac966791c2f57ebec25d85938eb736b3e46ae85060a69338",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/more.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "07d416c4c093b6ab20894b7ae9f0ce3b19c41af81d55f2c6f460467148f28060",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/route.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "38da32c59ec8a418711f167ca509c35e82a52e28b9c3ff20cf6be7be7a9e87dd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/sh.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "27eef74c918727732f65136b912be89d437d72c8c64e03a536c2c52bb52980f7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/strace.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e9f93c57a2aff3e92aa44eadf0a4d5cbbcec0f9fe71344c7c4397ae552f11031",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/stty.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b1ee54be4f94f910c1ac74b96360f48eb555ccf63773fef1d3f8d7bdbdffb28",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/sulogin.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c9a8c2659bd5dbc366179492a28f0d7b7ebfdc0ae2410c71adfa1cb52903bfd8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/syslogd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "59dcff868cba79f8d4e10e831e39d38e9aa35899e7616f6776a94d8763bd66fb",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/tcpsvd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3a1d8bdf434f2e1b52f623607477efac64dd88bc486b23c110e8604007bbf7a7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/telnet.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "defcd01b2a2caca0e08f89a080f3e4b3dd36e4864dd3e2d4f70404db09d85c0f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/telnetd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "649e9e7ee0cf1f0cb17ef89853d476813ecfb4a995190c43091d437cb8f1e334",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/tftp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "906e8185befca4d857535536330df5788cc00a8b223f3b480a8a46fd63e62a3b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/tftpd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ad7a2a7cd0f094202bc7517e3cff626d0277560b9fadb31451f93ecc0ef8c976",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/tr.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7303af9368dc755d3be3ae519a67661388c82a6db0eefd77de863677b2cc09fc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/traceroute.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d3539f482d11ca395eacd37f98e51f92d3d22ad1d022d34a22cbe1247e3a16ef",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/useradd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "c01b88e39809ac2d37a36b087daa05b2f1c3e0f214eec5c0e60188a1fafdca41",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/userdel.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e6f168d99cc55d57942bb7155be82fc82151c2f05f6e3d0305157b2aea145be5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/pending/vi.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cfc41813330297ea1fec8ce95464ae6e0cd07f8b86909a88a08d29b0c3989daa",
      "kind": "file",
      "non_ascii_lines": [
        "92a973ed1cefa480bb16cc51a1442f993a73dd8e8acff04ad7c18316b1ab1a41"
      ]
    },
    "toys/pending/xzcat.c": {
      "license": "LicenseRef-public-domain",
      "evidence": "reviewed the file's header: this file has been put into the public domain",
      "reviewed": true,
      "sha256": "d8a8aadfee15fc4b3db394581f5c8730a427260aead667fb7783dfe71fe214fd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5905297ee1b1f2faaf1ae7573e1823ec0474c42559dadef11900f669cc8bfb57",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/basename.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d68b007f698db5d154d9d6891dd28b23fb0b4f781df8fc7913c4cb7cabc27b36",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cal.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "672e4bb6c338ecb9af15ab9711e0b0818415afccef70e4f64466146b875b45a2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "989b0911387146522962dafe74e963bc527ff86259d4413782db4ec27521ec2d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/chgrp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "51f37a230a3b7d4512eccf49058de669946e5a5ae003eb98378b3e0cb65d2ed7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/chmod.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a2dc0d04e9877b078e1452508b69873c982b7ee1146b01cbfea78b6d0b215e0b",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cksum.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "deb7424ccc7eb2fe1b3e8d93913985b7e9870bdff411f6fa634692b42fbfba1f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cmp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f2a580a31e0b7573d3e71518696c8f8fb141af499d741003c2f9b7f4ef1aaf1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/comm.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9eee7c0964bfe5f73276bf33be0af53622756c466bc74fa894192770b9b191d5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cp.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ff377ae1b51377b0307e1b94cec2ab27f20c89970073da376d86acd4a9042803",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cpio.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "befc92223731122edbf8cb5d59fbca879ec9d6244b9162000f385c0671464fbc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/cut.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b1923482477932533586ff61f3e6485f30f3415a1ab74c98ed21a41b81f2f0c0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/date.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2b9d5f14814f5831078c85da7d535832e8965b85632152799f5661e30d5fb2dc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/dd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a1683dfa2d88118d6d8becbd83decc3e97b7be7c2a27b702374775120e209b5f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/df.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "26366e4a6bf142a4757c3018d444a1da7f0e66db81ffa208c7a4c99a53091291",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/dirname.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3333f189ad84839a962552f08951a393464b23a91b3197b3bdb0ca864d6bef60",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/du.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d418be206c9d05d70b4f78571713d6abb397509c2e615191ce72eabb26317aa5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/echo.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e350d895761247d4f05f8599a74cd0eb469f7470426a50cc3935be4006bc9ec2",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/env.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "58d78764ffcfe5163746aa476e32650f31144b9709b410fa0bff25bf45913609",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/expand.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cb870222b3828db00bf1e5c3e63ee02a6c6a08cf97d101c7725eccdfc3463900",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/false.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "692b8666cad02b2343c7a87d769d4b91cfd3e6685d1a347e909c1de7d18884fd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/file.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d625cb8be3bbcea1a570689396ad4e3cc200063cb335359b9ac9e6b30b77f764",
      "kind": "file",
      "non_ascii_lines": [
        "e8949cf859983151816dd99bb65dcf2afb47d5c9dae5bd650f479f595f47e517"
      ]
    },
    "toys/posix/find.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a886aa6f34afb008662f2a70ece3cb59607360d141b8d1a44362d5f2bc2ab48f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/fold.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3a9e2b3e51047541bba1c1afa39d268ac135663d98c27e6b578b851ef4c55620",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/getconf.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a62ee2e8f65e130fc70e29b9970e6d1d8ef5b52e0fd432b1bdcd65bc403c4941",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/grep.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9240a5adea03aee34dde2e05462306a49b83359076178deae4082d6714888922",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/head.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "dfa3a260e532baa6977f2c50eefadd0f5e4f2af92cd133bb3ee12cc75bd75673",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/iconv.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d4e97f78dc0a2fc346115e178bcc25cd251449c9342e3b87c2b4e4229dbb3fb5",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/id.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7bf6f9e95190ca6c1724fd2e74c46fd633db4a94c91ff462fddc9e19fe6880a3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/kill.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b5f1806fe3e229b6bf916aba7b2c8cbf0a1073b37be5a70fde983b5c24baf1c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/link.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "bc61c34340e517cd653f5d293c4c6dbea863daceabfa548793d9ff58c301fe72",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/ln.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "53e4185865db04d3a35a1ab7657d202fab1f56e4b036bfaa847e1a5ab3891bd0",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/logger.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "5f46c9f5f4b50443e5c9f96b9e1d1abd815b0fe4fbceba34b472fadaf5ffeba8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/ls.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4826982bccc01556ae1fb1e68b4ca98a5591ba038e09c16525259464443a0de8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/mkdir.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a74f204215f69125317ad113d277bcb70e4cb0a7725690988568920764c13642",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/mkfifo.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d8c34b0eec5f6f9bc2ddfc7a085019148a61429202e42aed8a01dc3a9f6dfc01",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/nice.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7b79a286f812f17426549b87f42ac030c86cc79e869f3b9af5ddfd9799d7ce37",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/nl.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ecb18fdd2d8cebd870fbdebf3e706dfd5b242be50a826cebefda6d40c82a563a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/nohup.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "edd299db629f74f35b0e52e46af81d906583dce761d9fb5fa48b3114fb3afb99",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/od.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ccb637ae84448e927760d97527f6c7da22c2121e349e5ee18c6b33ae82bca5c1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/paste.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "8f3466b50c72b8ec10c98ef8a6822c603d73d44d263ef8dfd57d5f8e9a4518ed",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/patch.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "41fdf3678d0b713a33e84e3227cfc1aeee8e8a3599e97f8f60cd7fe31fafe7b8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/printf.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "31fbbe0a847b08190ef74a8fa21e7b4b6b1cd8445f40cfcb050d89726eeeeb87",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/ps.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "beb3ec4ff39e121963feec0e9924c0a75c257ee1c7ff0f6bd01fa0510ef8dded",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/pwd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "0d94c3d10ee5483687b3d8a4ea914be59b45abb8b7c9ff0238bbf604f362502d",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/renice.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d486bfbd01b130ee5dd8c82cfe85bb43c80e90343894f46b76c99e8325c5d0f8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/rm.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4ea745757ce1625dd244e37ff766dc0e4f36618e4294e5533b37402163a9d605",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/rmdir.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b0f400d0b7eb4c875fe375a14b1cde2c92b3429cb722430acec31a71a54156c7",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/sed.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4c0c88181a9df675174942fd0a39f61c777230fd65c3c3b8a4ecc9772e10b1d1",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/sleep.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "2e42296ba34d623b883a3e711ebcd170625bd7ff2933cec50a334d2bc41b9198",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/sort.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "68fad13718b54b89489d03193732da62a5ded9b79ad56614e1bc804837fcc66c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/split.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "9411133ae2b5b547cd2dbd2d9fcf6e571a1a0f6da46582072aee42fe29805c6a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/strings.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f2b85abc93102881b144ef93c0c79243203eb4c5755e772cf864582c13940f3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/tail.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4156267368af589b0d0e05a6b6ddafd6e0763e65edce23e89cc9abdeb92dbc7c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/tar.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "99d258976fc742c2b5fb595e7bb94b7c7f5cee19a9433ae670dd5261d2cad41f",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/tee.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "ec2d096f20e63d39b21530cf2afdb6c3540b5f859d59af802ed6697e85b8f241",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/test.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b488e799a4f997dc807c9065c0ae0aad09647a77acd941d6101adbc26c417538",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/time.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b42d55a9f968165a3b8bbbfb45c72d41df210e9f21f927c3a62727a269c853d4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/touch.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1d86bd9b3929c71006bb8628fa9d738f6fd294cc324aea54d69533414513d1a3",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/true.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f7d4ea5bdc22a472f4336d3a6a7f288efc476fd06bddc4f9c250952f6a5734b8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/tsort.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6455f60c77423f36056b5262ab903e4a4ceb5cb5b4a8fb0682697d967b1fee20",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/tty.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "569f3b342fcd4329b127eb617e38e2bea53ad85e6cbf001d6066b25c050013b4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/ulimit.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "01965de7a988ac2d2fd3665c275fa503640a92f45a71fabeb3b38589bc0bb713",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/uname.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e975c20933fd3b8994036cafc7800c47a11d8a2e04bdff7d5b218e79b38025a4",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/uniq.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d36eeae12acc759f03a1d78740a9c568198b59d3599be96c94eae0381e872cd8",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/unlink.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e6693e3a1ed458bfbc7d822f03010054956dec7da7569f3386044f8592f821fc",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/uudecode.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "718203b899e6ba7da5067e87d8f0d50bfe4b7b8ea29d5197a68ef9955d6b7cbf",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/uuencode.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "71bc88d15aa6a53c5d99b6ad91b1d2f3ac83c2e1a7b11dc9025330656b858e81",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/wc.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7a29091f52c07f9cbd8cfbb2e836c611558f87783f5dea73ccd1a59ac0bdec9a",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/who.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "dfce3712a158e6608ed2aeaa906b9df2b14680fda08f0c6eb0d69addf950a16c",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/xargs.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "50d4020ea35fc84b68b25a5d39e69e5b8aeaffa3a94d81cd5423958571b71e92",
      "kind": "file",
      "non_ascii_lines": []
    }
  },
  "changes": {}
}
```
