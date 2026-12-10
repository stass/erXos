# Guide

How-tos for people who use erXos and people who work on it. What each part
is and why it is built that way is in the design documents, starting at
[design.md](../design.md); the book, [The Design and Implementation of the
erXos Operating System](../book/README.md), explains the whole system from
the ground up.

## Using erXos

* [Getting started](getting-started.md): from nothing to the console, the kiosk
  and an SSH login, on QEMU from a clean clone and on a Raspberry Pi 4 from
  the published card.
* [Raspberry Pi 4](raspberry-pi-4.md): write the card, boot the board,
  check its SD card and Ethernet, load code over SSH, and netboot builds
  from a Mac.
* [Loading code into a running machine](loading-code.md): how code gets
  into a domain, and how to replace modules from your host on QEMU and on
  the Pi.
* [Drives and removable media](drives.md): where a stick's files
  appear, ejecting it, and how many files a FAT volume serves at once.
* [Recovering `/data`](recovery.md): when the data partition does not
  mount, and `erx.data=format`, which erases it.
* [Programs and POSIX](posix-differences.md): where a ported program
  finds erXos behaving differently from POSIX, such as mapped files.
* [Security limits of 0.2](security-limits.md): what a user of the
  development build is exposed to beyond running trusted code only.

* [What Fiasco lacks](fiasco-downsides.md): the downsides of running on
  Fiasco in plain words, which of them a development build makes moot and
  which still matter.

Building the system and running it in QEMU is in
[Getting started](getting-started.md).

## Developing erXos

Start with [the developer's guide](developing.md), a tour of the loop from
a fresh checkout to a landed change. Its steps link to these pages:

* [Loading code into a running machine](loading-code.md): change Erlang
  code and see it run without a new image.
* [Debugging](debugging.md): the transcript, the inspector and `/proc`,
  the logs, hosted mode, the kernel debugger, and what is not built.
* [Tracing](tracing.md): `erx:trace/1`, OTP's own tracing, the kernel
  trace ring, and benchmarks.
* [Testing](testing.md): the two gates, and how to run one QEMU suite, one
  host test or all of `make check`.
