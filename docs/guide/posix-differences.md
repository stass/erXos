# Programs and POSIX

A C program built against erXos's musl runs as a native program of a
session ([design-programs.md](../design-programs.md)). Most of what it
calls behaves as POSIX and FreeBSD say. Where erXos departs, the call
fails with a clear error or behaves as written here, never with a wrong
answer that looks right. The full list, each with its reason, is the
differences table of
[design-programs.md](../design-programs.md#compatibility-and-migration).

## Mapped files

* **A private mapping of a file is a copy made at the `mmap`.** The
  program's library reads the file into fresh memory when the program
  maps it, so the mapping shows the file as it was at that moment.
  POSIX leaves unspecified whether a private mapping shows later writes
  to the file; on erXos it never does. Mapping a large file costs its
  whole length in memory and in reads at the call, in every program
  that maps it.
* **Past the file's end a mapping reads zeros.** Where POSIX delivers
  `SIGBUS` for a whole page past the end of the file, erXos's copy holds
  zeros there.
* **`MAP_SHARED` of a file fails with `ENODEV`.** A shared mapping
  would have to be the file itself, which the copy is not. A program
  that maps a file shared, as SQLite with `mmap_size` set or LMDB do,
  must fall back to `read` and `write`. Shared memory that is no file,
  `MAP_SHARED | MAP_ANON` and a window's buffer, maps as usual.
* **`MAP_FIXED` of a file fails with `ENOTSUP`.**
* **`PROT_EXEC` fails with `ENOTSUP`**, in `mmap` and in `mprotect`,
  for files and for anonymous memory alike: a program maps code only
  through erXos's loader.

musl itself maps its time zones, locales and message catalogs
privately, so `TZ` naming a zone file under `/tmp` or `/data` works as
on FreeBSD.
