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
`www/` and `mkroot/`, and keeps only the applets named below, as the
exclusions below say.

Each file erXos changes says so in a `Modified by erXos` notice at its top:
`lib/xwrap.c`, `lib/lib.h` and `toys/posix/xargs.c`, whose commands start
over `posix_spawnp`, and `lib/portability.h`, which builds for erXos
(`-D__erxos__`) as for Linux, erXos's C library being musl, and
`toys/posix/tar.c`, whose extraction looks each member's owner and group
up once, not twice, and which reads the archive through a 64 KiB block
buffer instead of a read for each header and body and three seeks for each
member's padding, and which refuses as a bad header a sparse map whose
numbers, sums or count overflow (a GNU sparse member's pair whose length
passes what is left of the member, a pair's end past `LLONG_MAX`, an old GNU
sparse map's decimal number past `LLONG_MAX` or count past what an `int` of
entries holds) and any length that would move the block buffer's position
before the buffer (`tarused`), and `lib/lib.c`, whose `bufgetpwnamuid` and `bufgetgrnamgid`
keep a lookup that found no entry, by name and by number apart, for one
second by `CLOCK_MONOTONIC`, and keep no lookup that failed. They stat either
file for a changed mtime, which drops the entries kept from it, at most once a
second after the last stat that succeeded, not on every lookup. `millitime`
returns -1 when the clock cannot be read; a lookup then keeps no miss, answers
no miss and stats the file. The trade-off: a running toybox program may answer
from what it kept for up to a second after another process adds, removes or
renumbers a user or group in `/etc/passwd` or `/etc/group` and the file's
mtime changes, so for that second a program such as `tar` or `ls -l` may show
or set the old owner of a name or number; this matters only to a program that
runs while an administrator edits the files. In return `tar` pays no stat of
either file per member, and need not read both files again for every member
whose owner and group they lack. On erXos the two files are the session
export's, fixed while it runs, so nothing changes in that second
(`erlang/apps/erx_session/src/erx_session_export.erl`). erXos's first
tier has no `fork`, `vfork` or `exec`, so its build leaves out `xfork`
(`lib/portability.c`), `xvdaemon`, `xexec` and `xvforkwrap`, and
`xpopen_setup` refuses the two cases that need a forked child: a callback,
and a second copy of toybox itself, which `tar` starts to extract or list a
compressed archive from input it cannot seek back in, such as a pipe
(docs/design-programs.md, toybox). On erXos,
`xargs` goes on when `liberx` refuses its `SIGUSR1` and `SIGUSR2` handlers.

The inventory records the imported bytes and their license evidence.
Third-party notices remain in their original files.

## What is kept

The release has 258 applet files and 126 test files. Only the applets a design
document or the build names are kept, with their tests, and every other
applet and test is not kept. The inventory's `exclusions` list what was left
out, and `config/imports/toybox.json` lists the same exclusions for the
import step. All of it is in the release archive named above (SHA-256
`44e2bab43dfe2c171743297631ce558c6d9ed38b87a66fd751cef617574b375e`), so
nothing is lost.

| Applet file | Applets | Named by |
| --- | --- | --- |
| `toys/posix/true.c`, `find.c`, `xargs.c`, `grep.c`, `wc.c`, `tar.c`, `rm.c` | `true`, `find`, `xargs`, `grep` (with `egrep` and `fgrep`), `wc`, `tar`, `rm` | the bench's toybox, `APPLETS` of `tools/lib/erx/bench_toybox.rb`; design-bench.md, "Whole workloads"; plan.md, 0.2 |
| `toys/posix/sed.c`, `sort.c` | `sed`, `sort` | design-bench.md, the `shell-script` row and the Linux guest's toybox (`sed`, `sort`, `sh`); `tar --xform` runs `sed` |
| `toys/posix/tail.c`, `head.c` | `tail`, `head` | plan.md, 1b-B (`xargs tail -n 1`); docs/book/20-shell.md (`head`, `find`, `xargs`) |
| `toys/posix/env.c`, `toys/other/timeout.c`, `toys/other/watch.c` | `env`, `timeout`, `watch` | design-programs.md, toybox: the commands that start programs over `posix_spawn`; design-display.md, recordings of `watch` |
| `toys/posix/cat.c`, `toys/posix/dd.c`, `toys/lsb/md5sum.c` | `cat`, `dd`, `md5sum` (with the `sha*sum` it holds) | design-programs.md, experiments E-P1 and E-P2 |
| `toys/posix/chgrp.c` | `chgrp`, `chown` | design-authority-ux.md, the catalog test, whose seeded fault adds toybox's `chown` to the image's program list |
| `toys/pending/awk.c` | `awk`, Ray Gardner's `wak` | design-programs.md, toybox; design-app-model.md, interpreters |
| `toys/pending/sh.c`, `toys/other/setsid.c` | `sh`, `setsid` | design-programs.md, toybox and the second tier; plan.md, track Q |
| `toys/posix/echo.c`, `test.c`, `printf.c`, `pwd.c`, `false.c` | `echo`, `test`, `printf`, `pwd`, `false` | `sh`, which takes them as builtins (`toys/pending/sh.c`); design-bench.md, the `shell-script` row |
| `toys/lsb/gzip.c`, `toys/other/bzcat.c`, `toys/pending/xzcat.c` | `gzip`, `gunzip`, `zcat`, `bzcat`, `xzcat` | `tar -z`, `-j` and `-J`, which run them (`toys/posix/tar.c`); design-programs.md, toybox, on `tar` of a compressed archive |
| `toys/pending/more.c`, `toys/other/hexedit.c`, `toys/other/reset.c` | `more`, `hexedit`, `reset` | design-display.md: terminal output recorded from them, and `reset`'s RIS |
| `toys/other/help.c` | `help` | `main.c`, which tests `CFG_HELP`; no design names it |

The designs also name `less` and `login` for the second tier, but toybox
0.8.15 has no `less`, and `login` is never built
(design-programs.md, toybox). The Erlang commands of design-shell.md shadow the
toybox applets of their names, so the build leaves those out of the program
table; their files are kept where a design above names them. design-display.md
also names `ls --color`; `ls` is an Erlang command, so `toys/posix/ls.c` is not
kept.

Also kept: all of `lib/` and `main.c`, `toys.h`, `Config.in` and `configure`,
which every build reads (`bench_toybox.rb` compiles `main.c` and every file of
`lib/`); the scripts `scripts/genconfig.sh`, `make.sh`, `portability.sh`,
`kconfig.c`, `mkflags.c` and `install.c`, which generate and build, and
`scripts/test.sh` and `runtest.sh`, which run the applets' tests
(design-programs.md, "Verification and testing"; plan.md, exit criteria of
1b-B) with `TEST_HOST` set, as the design's harness runs them. Without
`TEST_HOST`, `test.sh` calls `single.sh` and `install.sh`, which are kept
and need toybox's `Makefile`, which is not. `toys/*/README` of the directories
kept is read by `genconfig.sh`, which takes its first line for a menu title;
`LICENSE` is what every image that links toybox attributes it by. The tests
kept are `tests/NAME.test` for each kept command name that has one, and the
directories of `tests/files` they read.
`genconfig.sh` and `make.sh` read `toys/*/*.c` and `toys/*/README`, so the
applet list, the configuration and the generated headers come from the files
that remain.

## Adding an applet

Fetch the release archive (`tools/erx fetch`; `deps.lock` pins it), and copy
the applet's file, its test and the test's data under `tests/files` to the
same paths here. Remove those paths from the inventory's `exclusions` and
from `config/imports/toybox.json`, where its name joins the `keep` list of its
directory. Add the file's row to `files`, copied from the inventory of the
commit that imported toybox (its row carries the license and evidence), and,
if `config/imports/toybox.json` held a rule for the file then (`mix.c`,
`modinfo.c` and `git.c` had one), restore it. Add the applet to the table above
with the design or build that names it.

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
    },
    {
      "path": ".github",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "Makefile",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/android_miniconfig",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/change.sh",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/freebsd_miniconfig",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/git-static-index.sh",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/help.txt",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/macos_miniconfig",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/mcm-buildall.sh",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/mkroot.sh",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/mkstatus.py",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/prereq",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "scripts/probes",
      "reason": "not read by the build or the tests of the applets kept"
    },
    {
      "path": "tests/base32.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/base64.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/basename.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/bc.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/blkid.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/chattr.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/chmod.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/cksum.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/cmp.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/comm.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/cp.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/cpio.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/cut.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/date.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/demo_number.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/devmem.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/diff.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/dirname.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/du.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/expand.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/expr.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/factor.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/fallocate.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/file.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/fmt.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/fold.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/fstype.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/getfattr.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/getopt.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/groupadd.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/groupdel.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/hexdump.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/hostname.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/httpd.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/iconv.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/id.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/ifconfig.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/install.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/kill.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/killall.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/link.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/ln.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/losetup.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/ls.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/lsattr.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/man.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/mkdir.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/mkfifo.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/mkpasswd.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/mktemp.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/modinfo.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/mount.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/mv.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/nbd-client.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/netcat.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/nl.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/paste.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/patch.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/pgrep.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/pidof.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/pkill.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/ps.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/readelf.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/readlink.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/realpath.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/renice.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/rev.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/rmdir.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/seq.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/setfattr.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/sha3sum.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/skeleton.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/split.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/stat.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/strings.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/tac.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/taskset.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/tee.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/top.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/touch.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/tr.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/truncate.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/tsort.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/unicode.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/unzip.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/uptime.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/useradd.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/uudecode.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/uuencode.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/uuidgen.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/vi.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/xxd.test",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/files/bc",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/files/elf",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/files/java.class",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "tests/files/zip",
      "reason": "the test of an applet that is not kept, or its data"
    },
    {
      "path": "toys/android",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/example",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/net",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/dmesg.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/hostname.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/killall.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/mknod.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/mktemp.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/mount.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/passwd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/pidof.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/seq.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/su.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/sync.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/lsb/umount.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/acpi.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/ascii.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/base64.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/blkdiscard.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/blkid.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/blockdev.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/chcon.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/chroot.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/chrt.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/clear.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/count.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/devmem.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/dos2unix.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/eject.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/factor.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/fallocate.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/flock.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/fmt.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/free.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/freeramdisk.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/fsfreeze.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/fsync.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/getopt.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/gpiod.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/hd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/hwclock.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/i2ctools.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/inotifyd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/insmod.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/ionice.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/linux32.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/login.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/losetup.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/lsattr.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/lsmod.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/lsusb.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/makedevs.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/mcookie.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/memeater.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/mix.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/mkpasswd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/mkswap.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/modinfo.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/mountpoint.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/nbd_client.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/nbd_server.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/nologin.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/nsenter.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/oneit.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/openvt.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/partprobe.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/pivot_root.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/pmap.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/printenv.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/pwdx.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/pwgen.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/readahead.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/readelf.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/readlink.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/reboot.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/rev.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/rmmod.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/rtcwake.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/setfattr.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/sha3sum.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/shred.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/shuf.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/stat.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/swapoff.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/swapon.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/switch_root.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/sysctl.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/tac.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/taskset.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/truncate.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/ts.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/uclampset.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/ucsicontrol.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/uptime.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/usleep.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/uuidgen.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/vconfig.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/vmstat.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/w.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/watchdog.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/which.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/xxd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/other/yes.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/arp.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/arping.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/bc.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/bootchartd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/brctl.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/chsh.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/crond.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/crontab.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/csplit.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/dhcp.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/dhcp6.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/dhcpd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/diff.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/dumpleases.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/expr.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/fdisk.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/fsck.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/getfattr.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/getty.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/git.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/groupadd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/groupdel.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/hexdump.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/init.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/ip.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/ipcrm.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/ipcs.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/klogd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/last.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/lsof.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/man.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/mdev.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/modprobe.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/route.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/strace.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/stty.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/sulogin.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/syslogd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/tcpsvd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/telnet.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/telnetd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/tftp.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/tftpd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/tr.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/traceroute.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/useradd.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/userdel.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/pending/vi.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/basename.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/cal.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/chmod.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/cksum.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/cmp.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/comm.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/cp.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/cpio.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/cut.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/date.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/df.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/dirname.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/du.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/expand.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/file.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/fold.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/getconf.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/iconv.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/id.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/kill.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/link.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/ln.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/logger.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/ls.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/mkdir.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/mkfifo.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/nice.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/nl.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/nohup.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/od.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/paste.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/patch.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/ps.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/renice.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/rmdir.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/sleep.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/split.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/strings.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/tee.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/time.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/touch.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/tsort.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/tty.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/ulimit.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/uname.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/uniq.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/unlink.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/uudecode.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/uuencode.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    },
    {
      "path": "toys/posix/who.c",
      "reason": "an applet no design document or build names; ORIGIN.md lists the applets kept"
    }
  ],
  "removed": [],
  "files": {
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
    "scripts/genconfig.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "e3e2305e9f74c9158a9a6d062aab66139e44a030eeb032763e34fa8879405b97",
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
    "scripts/make.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "d0c779d3ad09786e0ff7bdef0e2076bb0e71566e96c3ead923cae50511edca6c",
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
    "scripts/portability.sh": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cdbe1b2709cf3cb9b06f534d5374521e9807cb88fb1a04202d88f0783260dacb",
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
    "tests/chgrp.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "89ea208172793f29f16b94f4cb13c4749130dffb67fc39a268a8dee6f64bc0b7",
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
    "tests/dd.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "feee61539689c6a610bcab2115b4749f5e1b7cf891f25ea3fdf9bad19030bb2c",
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
    "tests/grep.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3ca9c3ab960a119710c3ea830b873635e64b073670d0d176f205a99097e36d6f",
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
    "tests/md5sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "f7d1624a5eead9d7904f00b7385610613a10c27d829642887265be80c194776b",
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
    "tests/printf.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3b6e1d304e7ae74927b462f59f9cd0d26f249c825e0980fe22c1914391c46560",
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
    "tests/rm.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "99a09a6aca94febb8d3f7039f0d8614d9dec08306fe764017089024e7609acb6",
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
    "tests/sha512sum.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "cc44f75d9ccf024782d3597c1f8834ebc56332a5389535e075e0f65e77ca019c",
      "kind": "symlink",
      "target": "sha1sum.test"
    },
    "tests/sort.test": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3bfcdc989ccb4f808a4e82e34f643b14210c5000bd08b8d89d15e807e05d78b6",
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
    "toys/lsb/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4fa07d4a3defe60edb04fd0cff2572c91a3002e99adfc5de14efe766ef9b20ae",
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
    "toys/lsb/md5sum.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "6959b7c4539b217341a823aea1337a13fc797f867501bc8533b736aec5c11718",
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
    "toys/other/bzcat.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "89d1cf01d48846ba473258f84c75e0c17acb387c0cec69502bb216cb2ff709d5",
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
    "toys/other/reset.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "3f4e3399cb9776af527c80c579d8bd4c6b332cd901c6e02acb9cb8474c927b1d",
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
    "toys/other/timeout.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "aec05810836d18782417ff227897ea5d1e8f188bbbc45861eec2272f1887e277",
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
    "toys/pending/README": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "1cb60b45412a8a3fd5c5359ec9379f5d0d07547615ea327ee5661f626fd88aea",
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
    "toys/pending/more.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "07d416c4c093b6ab20894b7ae9f0ce3b19c41af81d55f2c6f460467148f28060",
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
    "toys/posix/dd.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a1683dfa2d88118d6d8becbd83decc3e97b7be7c2a27b702374775120e209b5f",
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
    "toys/posix/false.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "692b8666cad02b2343c7a87d769d4b91cfd3e6685d1a347e909c1de7d18884fd",
      "kind": "file",
      "non_ascii_lines": []
    },
    "toys/posix/find.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "a886aa6f34afb008662f2a70ece3cb59607360d141b8d1a44362d5f2bc2ab48f",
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
    "toys/posix/printf.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "31fbbe0a847b08190ef74a8fa21e7b4b6b1cd8445f40cfcb050d89726eeeeb87",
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
    "toys/posix/rm.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "4ea745757ce1625dd244e37ff766dc0e4f36618e4294e5533b37402163a9d605",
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
    "toys/posix/sort.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "68fad13718b54b89489d03193732da62a5ded9b79ad56614e1bc804837fcc66c",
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
    "toys/posix/test.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "b488e799a4f997dc807c9065c0ae0aad09647a77acd941d6101adbc26c417538",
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
    "toys/posix/wc.c": {
      "license": "0BSD",
      "evidence": "reviewed LICENSE, the zero-clause BSD grant of Rob Landley that covers the release, and the source headers, which name no other license except where a rule below records the file's own grant",
      "reviewed": true,
      "sha256": "7a29091f52c07f9cbd8cfbb2e836c611558f87783f5dea73ccd1a59ac0bdec9a",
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
