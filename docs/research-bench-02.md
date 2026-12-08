# 0.2's cross-OS comparison on the Raspberry Pi 4 (draft)

A point-in-time report, written on 2026-12-08 from the board records in
the separate history repository, `~/erxos-history`, at commit `e0cc65f`.
It is the draft of the research record 0.2's `bench` exit criterion asks
for ([plan.md](plan.md), **bench.**): the workload rows that criterion
also names are not yet recorded and are marked pending below. The tables
are `tools/erx bench table NAME`'s
([design-bench.md](design-bench.md#other-systems-on-the-same-raspberry-pi-4),
"The board's table"), read from the runs named under each table.

## Conditions

| Item | Value |
| --- | --- |
| Board | one 4 GB Raspberry Pi 4 (BCM2711, four Cortex-A72), every system on the same board, case, cooling and power supply |
| Clock | ARM clock held at 1500 MHz by `config.txt` for every system (`arm_clock_hz` 1500000000 in each run); no system's governor relied on |
| Firmware | `start4.elf` SHA-256 `560ead37...`, `fixup4.dat` `d181d505...`, the same in every erXos and Linux run; the L4Re and seL4 records hold no firmware hash |
| Accelerator | none: every number is native, on the board |
| Host | the Apple Silicon Mac that built the images and served the netboot; no number is taken on it |
| erXos | the bench images of [design-bench.md](design-bench.md#running-on-the-raspberry-pi-4), on erXos's Fiasco fork, four CPUs, kernel command line `erx.hostlink=1 erx.trace=0`; built by Homebrew clang 23.1.3; the root's bench flags `-DERX_BENCH_FAST_WARMUP=1000u -DERX_BENCH_FAST_SAMPLES=10000u -DERX_BENCH_EXPENSIVE_WARMUP=10u -DERX_BENCH_EXPENSIVE_SAMPLES=100u -DERX_BENCH_PERIODIC_SAMPLES=2000u -DERX_BENCH_SUSTAINED_SAMPLES=3u` and the rest each run's subject records |
| Linux | the vendor's `kernel8.img`, 6.18.50-v8+ #2004 (SHA-256 `f80aa8bb...`), four CPUs, `cpufreq.default_governor=performance`; `erx_peer_bench` static against Alpine's musl 1.2.6-r3, built by Homebrew clang 23.1.3 with `--target=aarch64-linux-musl -std=c17 -O2` and the same sample counts as erXos's |
| L4Re | L4Re built from the Fiasco revision erXos's fork came from (`l4re-fiasco` `07ea18e1`), ipcbench at `14868232`, one CPU |
| seL4 | Microkit SDK 2.4.0, `benchmark` configuration, board `rpi4b_1gb`, `-O2`, one CPU |
| Clocks | erXos and Linux: the 54 MHz counter, as each boot's `CLOCK` line measured it (one tick is 18.5 ns, so a median under 10 ticks takes no ratio); L4Re and seL4: CPU cycles, printed by their own programs as a mean only, converted at the configured 1500 MHz, not a measured frequency |
| Baseline | erXos's run of the same benchmark on the same board; each run is one boot, so no row has a noise band, and neither the table nor this record gives a verdict ([design-bench.md](design-bench.md#comparison)) |

The ratio below is erXos's median over the other system's, from
histograms in nanoseconds: above 1, erXos took longer in this one boot
of each. It is a ratio of one boot a side, not the comparison's `slower`
or `faster`, which needs a band from three boots and a paired run
([design-bench.md](design-bench.md#comparison)). Beside L4Re and seL4 it
is erXos's mean over their printed mean, marked `mean`: those systems
print one mean per run, with no distribution, at a clock that was
configured rather than measured, so it is an indication only.

## The kernel table

Runs: erXos `20261205T221357Z-27184a073152` (`nullcall`),
`20261205T085456Z-d602ae50c113` (`wake`), `20261205T093024Z-d602ae50c113-dirty`
(`vm`), `20261205T090423Z-d602ae50c113` (`sched`); Linux
`20261205T221826Z-27184a073152`, `20261205T085925Z-d602ae50c113`,
`20261205T091339Z-d602ae50c113`, `20261205T090851Z-d602ae50c113`; L4Re
`20261205T222431Z-27184a073152`; seL4 `20261208T045744Z-aeb2b051c2a4`.

| Row | erXos median | Linux median | L4Re mean | seL4 mean | Ratio, erXos over the other |
| --- | --- | --- | --- | --- | --- |
| `nullcall.kernel` | 185 ns (mean 200) | 611 ns (`getppid`) | 188 ns | 897 ns (`seL4_Yield`, a stand-in) | Linux 0.30; L4Re 1.06 (mean); seL4 0.22 (mean, not one act) |
| `nullcall.root-same-space`, service CPU | 1,389 ns | 8,870 ns (pipes) | 739 ns | unsupported: one thread per domain | Linux 0.16; L4Re 1.89 (mean 1,396 over 739) |
| `nullcall.root-same-space`, other CPU | 8,056 ns | 11,833 ns | 739 ns (one CPU) | unsupported | Linux 0.68; none beside L4Re, whose run is on one CPU |
| `nullcall.root-cross-space`, service CPU | 1,648 ns | 12,426 ns | 1,056 ns | 1,345 ns | Linux 0.13; L4Re 1.58, seL4 1.24 (mean 1,663 over each) |
| `nullcall.root-cross-space`, other CPU | 7,982 ns | 11,685 ns | 1,056 ns (one CPU) | unsupported: one CPU | Linux 0.68; none beside L4Re, whose run is on one CPU |
| `wake.wake-same-cpu` | 1,056 ns | 15,685 ns | none | none | Linux 0.07 |
| `wake.wake-cross-cpu` | 3,352 ns | 7,315 ns | none | none | Linux 0.46 |
| `wake.park-deadline` (1 ms period) | 103,093 ns late | 55,093 ns late | none | none | Linux 1.87 (at the 99th percentile 204 us over 58 us, 3.5) |
| `vm.commit` (1 page) | 6,130 ns | 3,315 ns (`mmap`) | none | none | not one act: erXos's commit maps the page, `mmap` does not (FD7) |
| `vm.protect` | 5,389 ns | 2,722 ns (`mprotect`) | none | none | Linux 1.98 |
| `vm.decommit` | 5,463 ns | 2,648 ns (`madvise`) | none | none | Linux 2.06 |
| `vm.touch` | 19 ns, under 10 ticks | 4,278 ns | none | none | not one act: Fiasco's commit has mapped the page already (FD7); `vm.commit-touch`, the act both share, is not declared yet |
| `sched.share-equal` | measured | measured | none | none | not shown: the table prints no statistic of a sustained cell |

erXos's round trip to the root service is 1.5 to 7.5 times faster than
Linux's pipe round trip, and its wake 2.2 to 15 times faster, but neither
row is one act on both systems ([design-bench.md](design-bench.md#other-systems-on-the-same-raspberry-pi-4),
the counterparts table). Beside the L4 kernels, which do the same act, erXos's root-service
round trip takes 1.2 to 1.9 times their mean: it adds the root's
receive, decode and refusal in user mode. erXos's timed wait ends about
100 us late at the median against Linux's 55 us, and `protect` and
`decommit` take about twice Linux's `mprotect` and `madvise`.

## The program table

Runs: erXos `20261206T022444Z-cd76e60da96f`, the newest clean `posix`
run; Linux `20261205T093450Z-d602ae50c113-dirty`, Linux's newest `posix`
run, of 32 cells. erXos's five newer `posix` runs, of 2026-12-08 and
revision `a5aecb585567-dirty`, are a fix in progress: each reports at most
two cells and the rest `rejected` or `not_run`, so `tools/erx bench table
posix` on the history as it stands shows those; the table below was made
from the two runs named here.

| Row | erXos median | Linux median | Ratio, erXos over Linux |
| --- | --- | --- | --- |
| `getpid` | 19 ns, under 10 ticks (mean 29) | 593 ns | no ratio (under 10 ticks); answered in user mode |
| `clock-gettime` | 111 ns, under 10 ticks | 74 ns, under 10 ticks | no ratio |
| `open` | rejected: a line of the boot was refused | 2,148 ns | missing |
| `close` | 213,315 ns | 1,037 ns | 206 |
| `fstat` | 180,130 ns | 852 ns | 211 |
| `stat` | 379,241 ns | 1,741 ns | 218 |
| `read` 4 KiB | 168,278 ns | 2,000 ns | 84 |
| `read` 64 KiB | 267,833 ns | 23,389 ns | 11.5 |
| `write` 4 KiB | 173,019 ns | 2,111 ns | 82 |
| `write` 64 KiB | 286,796 ns | 15,241 ns | 18.8 |
| `read-seq` 16 MiB | 117.7 ms | 8.4 ms | 14.0 |
| `write-seq` 16 MiB | 117.7 ms | 11.2 ms | 10.5 |
| `copy` 16 MiB | 291.3 ms | 27.0 ms | 10.8 |
| `pipe-rtt` 1 byte, same CPU | 15,389 ns | 8,796 ns | 1.75 |
| `pipe-rtt` 64 KiB, same CPU | 464,574 ns | 201,463 ns | 2.31 |
| `pipe-rtt` 1 byte, across CPUs | 24,574 ns | 11,833 ns | 2.08 |
| `pipe-rtt` 64 KiB, across CPUs | 284,426 ns | 203,833 ns | 1.40 |
| `poll-rtt`, same CPU | 18,648 ns | 11,685 ns | 1.60 |
| `poll-rtt`, across CPUs | 28,426 ns | 15,093 ns | 1.88 |
| `pipe-stream` 64 MiB, same CPU | 310.7 ms | 92.2 ms | 3.37 |
| `pipe-stream` 64 MiB, across CPUs | 143.2 ms | 83.7 ms | 1.71 |
| `cond-pingpong`, same CPU | 4,944 ns | 16,130 ns | 0.31 |
| `cond-pingpong`, across CPUs | 7,463 ns | 11,537 ns | 0.65 |
| `mutex-handoff`, across CPUs | 3,315 ns | 5,241 ns | 0.63 |
| `thread-create-join` | 241,759 ns | 87,685 ns | 2.76 |
| `nanosleep` 1 ms, lateness | 3,167 ns | 56,278 ns | 0.06 |
| `mmap` 1 page | 9,019 ns | 3,574 ns | 2.52 |
| `mmap` 64 pages | 206,204 ns | 3,463 ns | 60 |
| `munmap` 1 page | 6,574 ns | 2,944 ns | 2.23 |
| `munmap` 64 pages | 175,389 ns | 3,167 ns | 55 |
| `touch` 64 pages | 19 ns, under 10 ticks | 4,204 ns | not comparable (FD7) |
| `map-cycle` 64 pages | 383,981 ns | 213,315 ns | 1.80 |

erXos's largest ratios are the file calls: every one of `close`,
`fstat`, `stat`, `read` and `write` takes 0.17 to 0.38 ms on erXos,
against 0.85 to 2.1 us on Linux for the small calls (ratios 80 to 220)
and 15 to 23 us for 64 KiB (ratios 11.5 and 18.8), which points at a fixed cost per call of the file path
rather than at copying. A 64-page `mmap` or `munmap` has a ratio of 55 to 60,
though one page has 2.2 to 2.5: the cost grows with
the page count, where Linux's does not. Pipes, `poll` and thread
creation have ratios of 1.4 to 3.4. Condition variables, mutex
hand-off and the timed sleep's lateness have ratios under 1.

## Missing rows

* **The workload rows: pending.** Network throughput in the manner of
  iperf, the rate rows shaped like UnixBench's with their index, and the
  real-world workloads the exit criterion names are not recorded on the
  board; their fix is in progress.
* **The Erlang table** (`xdomain` and the `erl` rows against stock OTP
  29.1.2 on Linux): no board record of either system.
* **erXos's program rows** not in the table above: `open` (rejected),
  `spawn-wait program=self` and the four `ctx-ring` cells (failed:
  `posix_spawn` answered `EPERM`), `spawn-main` (unsupported in the
  four-CPU form), `spawn-wait program=true`, `pipeline` and `untar`
  (unsupported: no toybox applets in the image), `tcp-stream` (no run).
* **Linux's program rows** added after its newest `posix` run: `spawn-main`,
  `create-unlink`, `readdir`, `spawn-wait`, `ctx-ring`, `tcp-stream`,
  `pipeline` and `untar` (no run). erXos measured `create-unlink`
  (1.32 s for its batch) and `readdir` (24.6 ms) with nothing beside them.
* **L4Re and seL4** run `nullcall` only; their other rows are `none` in
  the design's counterparts table.
* **`wake.erlang-timer`**: erXos's newest `wake` run predates the cell.
* **`vm.reserve`, `vm.release`, `wake.trigger-take`, `connect`**: no
  counterpart named on any other system; erXos's `connect` is 55.7 us
  and `disconnect` 54.5 us.
* **The repeats.** Every row is one boot of each system, so no row has
  a noise band; the comparison's three boots a side, and the QEMU
  sessions' records, are not part of this draft.
