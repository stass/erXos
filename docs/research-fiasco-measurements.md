# Fiasco measurements

A point-in-time record of the measurements of
[design-fiasco.md](design-fiasco.md#measurements) taken so far, four
on QEMU `virt` under HVF and one on the Raspberry Pi 4: the doorbell from
ring to wake on one CPU and across CPUs between two spaces, before and
after the direct trigger, the null request, a connection's setup by the
domain library, W6, ERTS's contended locks beside another runtime, and the
boot with parks in place of spinning. Taken 2026-12-04. The section "Not
measured here" lists the rest of that list. Each section states its commit,
image and workload; the raw logs are in the separate history repository,
`~/erxos-history`.

## Conditions

* **Which measurement ran where:** the bullets below are those of the QEMU
  measurements, "A doorbell from ring to wake, on one CPU" through
  "Lock-holder preemption: W6 beside another runtime". "The boot with parks
  in place of spinning" ran on the board, native, with no accelerator; its
  host, board, firmware, clock setting, compiler and baseline are in the
  section's "Images" and "Board and run" paragraphs.
* **Host:** Apple M3 Max (Mac15,9), macOS 27.0.1, loaded by other work:
  the session records give one-minute load averages of 12.4 to 28.2; the
  two seeded boots' load was not recorded.
* **Accelerator:** HVF. QEMU 11.1.3, machine `virt`, 512 MiB, each timed
  thread pinned to its CPU. One boot at 1 CPU and one at 4 CPUs per
  build; no spread across boots is available.
* **Compiler and flags:** Homebrew clang 23.1.3, ld.lld; the bench root
  built with `--target=aarch64-none-elf -std=c17 -O2 -ffreestanding
  -fno-stack-protector -mno-outline-atomics` and the landing profile's
  sizes (`-DERX_BENCH_FAST_WARMUP=1000u -DERX_BENCH_FAST_SAMPLES=10000u`;
  each boot's complete flags are in its record); the kernel is the Fiasco
  configuration for QEMU `virt` that `tools/erx build fiasco` builds and
  the bench suite boots.
* **Kernel command line:** `erx.trace=0`: the trace rings are off.
* **Clock:** the generic counter at 24 MHz, so every percentile is a
  whole number of 41.7 ns ticks; means are not.
* **Baseline:** erXos `ec2c2a80a`, with the wake guest's
  `ERX_BENCH_SEED_TRIGGER_REQUEST` build (`test/guest/native_bench/wake.c`)
  for the doorbell's before.
* **Raw data:** history repository, commit `17051b1`: under `bench/`, the
  wake session records `qemu-hvf-Mac15,9-1cpu-erxos/20261204T175002Z-*`
  and `qemu-hvf-Mac15,9-4cpu-erxos/20261204T175040Z-*`, the nullcall
  session records `qemu-hvf-Mac15,9-1cpu-erxos/20261204T175232Z-*` and
  `qemu-hvf-Mac15,9-4cpu-erxos/20261204T175307Z-*`, and the seeded boots,
  their runner and the percentile reader in `2026-12-04-doorbell/`.

## A doorbell from ring to wake, on one CPU

Workload: `tools/erx bench wake --systems erxos`'s `trigger-take`, same
CPU, idle: the root stamps and triggers a doorbell bound to its group, and
the executor parked on the same CPU stamps its take's return
([design-bench.md](design-bench.md#1-wake-how-late-a-waiting-thread-runs)).
10,000 samples after 1,000 of warm-up.

*After* is the direct trigger: `erx_irq_trigger`'s `l4_irq_trigger` on
the holder's own slot. *Before* is a model of the doorbell that went
through the service: the same image built with
`-DERX_BENCH_SEED_TRIGGER_REQUEST`, under which each ring first makes one
root round trip, nullcall's request that the decoder refuses, and then
triggers directly. The service path itself, a cross-space
`ERX_FIASCO_CALL_IRQ_TRIGGER` request whose body looked the handle up and
triggered before replying (`liberx/backend/fiasco/service_stubs.c` before
`8d311b08a`), cannot be timed by this bench, which landed after it was
replaced. The model differs from it in three ways:

* its round trip is same-space, since the ringer is the root's own
  thread; a cross-space one costs about 83 ns more at the median (the
  null request below);
* the decoder refuses the request before any body runs, so no handle
  lookup or trigger runs in the service;
* the trigger follows the reply, where the service path's preceded it, so
  there the executor's wake could overlap the reply.

So the before is a lower bound for the service path, not a timing of it.
Both cells run inside the root's task, so neither crosses an address
space on delivery, which a doorbell between two domains does.

| Build | Boot | p50 | p99 |
| --- | --- | --- | --- |
| after, direct trigger | 1 CPU | 333.3 ns | 375.0 ns |
| after, direct trigger | 4 CPUs | 333.3 ns | 375.0 ns |
| before (model), root round trip and trigger | 1 CPU | 541.7 ns | 666.7 ns |
| before (model), root round trip and trigger | 4 CPUs | 541.7 ns | 916.7 ns |

The direct trigger saves 208.3 ns at the median (five ticks) against the
model, about one same-space null request (166.7 ns below).
`wake-same-cpu`, a wake of the executor's slot, was 166.7 ns at the
median in all four boots. The host's load differed between boots: the
seeded 4-CPU boot's `wake-cross-cpu`, which the seed does not touch, was
41,333 ns at the median against 7,583 ns unseeded, so its higher p99 is
most likely load.

## A doorbell from ring to wake, across CPUs and between two spaces

Taken 2026-12-04 from 10:14 to 10:17 PST, after the sections above, on
the same host, QEMU and compiler, with `erx.trace=0` and the same profile
sizes. The host's one-minute load average was 23.09, 19.57 and 17.52 at
the starts of the three runs. Baseline: erXos `da0354720` with the
cross-CPU `trigger-take` cell of this change; raw data in the history
repository, commit `3cf4461`: the session records
`bench/qemu-hvf-Mac15,9-1cpu-erxos/20261204T181536Z-*` and
`bench/qemu-hvf-Mac15,9-4cpu-erxos/20261204T181552Z-*`, and the two
single boots, their runner and the diff they ran (the first runs, of the code before review, in its `superseded/`) in
`bench/2026-12-04-doorbell-cross/`.

Workload: `trigger-take` across CPUs
(`test/guest/native_bench/wake_task.c`). The ringer is a test task on
CPU 0, another space than the root's, holding only the doorbell, passed
to it with `erx_cap_pass` and the trigger right alone, as the domain
library passes a connection's bells (`liberx/system/dom_core.c`). The
taker is an executor of the root's group parked on the last CPU. For each
sample the root waits until the executor is parked, tells the task to
ring, the task stamps and rings, and the executor stamps its take's
return. The two stamps are corrected by the calibration of CPU 0 against
the last CPU that `wake-cross-cpu` shares, taken before it and after
`trigger-take`, and each cell's uncertainty is half that calibration's
width, at most 83.3 ns (two ticks) in these boots. 10,000 samples after 1,000 of warm-up; 4 CPUs only, since a 1-CPU
boot has no other CPU and reports the cell unsupported.

*After* is the direct trigger. *Before* is the same image built with
`-DERX_BENCH_SEED_TRIGGER_REQUEST` in the root and the task alike: each
ring first makes nullcall's refused request to the root, from the task's
space, and then triggers. It is the model of the section above, with its
round trip now cross-space, as the service path's was; its other two
differences from the service path stand.

| Build | Boot | p50 | p99 | `wake-cross-cpu` p50 in the same boot |
| --- | --- | --- | --- | --- |
| after, direct trigger | single boot | 11,500.0 ns | 66,666.7 ns | 9,750.0 ns |
| after, direct trigger | `tools/erx bench wake` session | 18,625.0 ns | 469,291.7 ns | 19,458.3 ns |
| before (model), root round trip and trigger | single boot | 10,666.7 ns | 19,666.7 ns | 9,416.7 ns |

Across CPUs, a ring costs what waking a parked thread on another CPU
costs under HVF, 9 to 20 us at the median here: `wake-cross-cpu`, which
no ring or task touches, moves by as much between boots as `trigger-take`
does. The root round trip the direct trigger saves, a few hundred
nanoseconds, is inside that spread, so these boots do not separate before
from after across CPUs (the before's median is even the lower); on one CPU they do (the section above). The p99s
follow the host's load, not the build. The same boots' `trigger-take` on
one CPU repeated the section above: 333.3 ns at the median after, 541.7
ns before. The session's Erlang boot did not run (the worktree's oracle
had no completed build); only its `erlang-timer` cell is missing.

## A service round trip: the null request

Workload: `tools/erx bench nullcall --systems erxos`, a request the root's
decoder refuses before any body runs
(`test/guest/native_bench/nullcall_time.c`). The 1-CPU cells time batches
(320,000, 160,000 and 1,280,000 requests in all); the other-CPU cells
time 10,000 single requests.

| Cell | Boot | p50 | p99 | mean |
| --- | --- | --- | --- | --- |
| `root-same-space`, on the service's CPU | 1 CPU | 166.7 ns | 333.3 ns | 313.9 ns |
| `root-cross-space`, on the service's CPU | 1 CPU | 250.0 ns | 416.7 ns | 290.2 ns |
| `kernel`, an IPC to an empty slot | 1 CPU | below one tick | below one tick | 34.9 ns |
| `root-same-space`, from another CPU | 4 CPUs | 9,875.0 ns | 63,291.7 ns | 15,208.8 ns |
| `root-cross-space`, from another CPU | 4 CPUs | 17,291.7 ns | 767,958.3 ns | 57,492.3 ns |

The 4-CPU rows cross CPUs to the service thread; they are not comparable
with the same-CPU rows.

## A connection's setup by the domain library

Workload: `tools/erx bench connect --systems erxos`
([design-bench.md](design-bench.md#6-connect-a-connections-setup-by-the-domain-library)):
the root's domain library connects two domains it created and never
started, a lane of `ERX_LANE_MIN` each way and no pixel area, and
disconnects them, each call stamped on its own on the root's thread on
the service's CPU; 100 samples of each after 10 of warm-up. Taken
2026-12-04 at 18:28 UTC with the host at one-minute load 14.05 (the
same conditions as above otherwise: HVF, QEMU 11.1.3, Homebrew clang
23.1.3 with the bench root's flags and the expensive profile's sizes
`-DERX_BENCH_EXPENSIVE_WARMUP=10u -DERX_BENCH_EXPENSIVE_SAMPLES=100u`,
`erx.trace=0`). Baseline: erXos `b644cf8dc`, the record's subject, a
work-in-progress commit of the change that adds the bench, whose landed
form differs from it only in the 4-CPU calibration and in how the
library finds its release. Raw data: history
repository, commit `04db93f`, the session record
`bench/qemu-hvf-Mac15,9-1cpu-erxos/20261204T182845Z-*`.

| Cell | Boot | min | p50 | max | root requests |
| --- | --- | --- | --- | --- | --- |
| `connect` | 1 CPU | 7,250.0 ns | 7,375.0 ns | 7,875.0 ns | 10 |
| `disconnect` | 1 CPU | 8,083.3 ns | 8,208.3 ns | 13,083.3 ns | 8 |

The request counts are the largest any call of the run took, warm-up
included, and equal the figures the code's path gives: a connect's six
creations, two binds and two passes of three placements, and a
disconnect's two destroys and six closes. With 100 samples the record
has no p99. A connect is about 30 null requests' worth of time on the
service's CPU (`root-same-space`, 250.0 ns at the median), so its cost
is in the bodies, Fiasco's factory creates, placements and destroys,
not in the round trips. No before is taken: the bench runs only the
library whose creations go through the domains' factories.

The same command was run again on the landed form of the change, erXos
`878b674c5`, at 18:40 UTC with the host at one-minute load 12 (the
conditions above otherwise), and booted both forms. The 4-CPU boot's
`CLOCK` line carries the calibration of the pair (CPUs 0 and 3), and
both cells are measured, at 10 and 8 requests. Raw data: history
repository, commit `aecc003`, the session records
`bench/qemu-hvf-Mac15,9-{1,4}cpu-erxos/20261204T1840*-878b674c54dc-*`.

| Cell | Boot | min | p50 | max | root requests |
| --- | --- | --- | --- | --- | --- |
| `connect` | 1 CPU | 7,208.3 ns | 7,291.7 ns | 9,083.3 ns | 10 |
| `disconnect` | 1 CPU | 8,041.7 ns | 8,208.3 ns | 10,416.7 ns | 8 |
| `connect` | 4 CPUs | 7,250.0 ns | 7,375.0 ns | 35,541.7 ns | 10 |
| `disconnect` | 4 CPUs | 8,208.3 ns | 8,375.0 ns | 13,583.3 ns | 8 |

The root's thread runs on the service's CPU in both forms, so the
4-CPU medians sit within one 24 MHz tick or two of the 1-CPU ones; the
4-CPU connect's maximum is one outlier of 100 samples.

## Lock-holder preemption: W6 beside another runtime

Taken 2026-12-04 from 19:36 to 19:54 UTC on the same host, QEMU and
compiler, with `erx.trace=0`. The host's one-minute load average was not
recorded at each start: it was 7.51 at 19:50, between the 1-CPU and the
spin-off runs, and 4.70 just after the spin-off run, with at most two
other QEMU guests running and at least 60 % of memory free at each start.
Baseline: erXos `c71ec28f0` with the `lockhold` bench of
[design-bench.md](design-bench.md), section 7, added on top; ERTS built
as the system image's runtime (`-O2 -g`, each run's complete flags in
its result), each created domain with 160 MiB. The normal runtime's
image is `11b112733d77d607...`; the spin-off image's hash is in its
result. Raw data in the history
repository, commit `8a03cf4`: `bench/2026-12-04-lockhold/`, one directory
per run with its result, serial log and run log, the runners, and in
`superseded/` the runs whose created domains asked for `+S` and halted.

Workload: `tools/erx bench lockhold --cpus N`, the landing profile (10
warm-up rounds, 100 timed, 1,000 operations a process a round). The
victim and the neighbour are ERTS domains made by `erx_domain:create`
on the system principal's grant narrowed to the N CPUs: at 4 CPUs 3.1
CPUs over all four, each starting 4 schedulers; at 1 CPU one CPU, each
starting one. `ets-counter` contends for one ETS table and its
processes' locks; `own-counter` is its lock-free control. The figure is
operations a second at the median round. The spin-off variant is the
same tree with ERTS's mutexes never spinning (`no_spin = 1` in
`ethr_mutex.c`) and no process-lock spin count, a throwaway build for
the floor stage 1 could reach.

| Runtime | CPUs | Operation | `idle` | `spinner` | `w6` |
| --- | --- | --- | --- | --- | --- |
| normal | 4 | `ets-counter` | 4,825,213 | 1,986,159 (-58.8 %) | 3,329,578 (-31.0 %) |
| normal | 4 | `own-counter` | 47,666,146 | 43,126,917 (-9.5 %) | 41,793,571 (-12.3 %) |
| normal | 1 | `ets-counter` | 2,400,361 | 1,097,017 (-54.3 %) | 1,100,715 (-54.1 %) |
| normal | 1 | `own-counter` | 30,169,553 | 30,418,251 (+0.8 %) | 30,808,571 (+2.1 %) |
| spin-off | 4 | `ets-counter` | 5,071,315 | 1,985,789 (-60.8 %) | 4,160,887 (-18.0 %) |
| spin-off | 4 | `own-counter` | 48,472,510 | 43,136,451 (-11.0 %) | 33,856,558 (-30.2 %) |

The medians of the rounds were 1,658.0 us (`ets-counter`) and 167.8 us
(`own-counter`) alone at 4 CPUs, 833.2 and 66.3 us at 1 CPU. One
`ets-counter` round beside the spinner at 4 CPUs took 2.35 s; the next
longest of that cell was within a few milliseconds of its median.

What each difference bounds, one boot per form, so no spread is known
and every reading is an indication. Every control round, 167.8 us at
4 CPUs and 66.3 us at 1, is shorter than the grant's 1 ms slice, so a
control's median round can run unpreempted and its difference may
understate the CPU the neighbour takes; the subtractions below are
therefore upper bounds on what lock-holder preemption adds:

* **4 CPUs, beside a runtime that contends as the victim does (`w6`).**
  The contended operation loses 31.0 %, its control 12.3 %: 18.7 points
  beyond the CPU the neighbour takes are what lock-holder preemption and
  spinning against preempted holders cost here, the most stages 1 and 2
  can win back for this load. With spinning off, the contended operation
  loses 18.0 % against its control's 30.2 %, so nothing beyond the
  control is left, which points at spinning against preempted holders
  for the 18.7 points. The control itself moved from -12.3 % to -30.2 %
  between the two boots, more than the effect, unexplained; more boots
  settle it.
* **4 CPUs, beside a runtime that never blocks (`spinner`).** The
  contended operation loses 58.8 %, its control 9.5 %, and the spin-off
  variant loses the same (60.8 % against 11.0 %): about 49 points beyond
  the control that spinning does not explain. They bound what a holder
  preempted by a busy neighbour costs its waiters who block, which
  waiting without spinning does not win back.
* **1 CPU.** The contended operation loses about 54 % beside either
  neighbour, its control nothing. The control's round, 66 us, is shorter
  than the grant's 1 ms slice, so its median round runs without being
  preempted and its difference does not measure the CPU the neighbour
  takes, as section 7 of design-bench.md assumes: at 1 CPU the difference
  bounds the contended operation's whole loss, preemption and sharing
  together, from above.

HVF numbers only indicate; the same cells on the Raspberry Pi 4 settle
them.

## The boot with parks in place of spinning

Measured on 2026-12-04 from commit c1be0d52c. Raw logs, the two lab patches and the scripts that
drove the board: `pi4/2026-12-04-parks/` in the history repository, commit bd88d4b.

**What it prices.** The rule that a wait blocks
([design-fiasco.md](design-fiasco.md#scheduling), "A wait blocks"): ERTS's busy waiting is off in
every runtime on Fiasco, so every idle moment of a scheduler is a park. The workload is the boot
of the production image; the baseline is the same image with every runtime spinning before it
parks as stock OTP's `very_short` does.

**Images.** `tools/erx pack --medium --platform raspi4b`, built twice with Homebrew clang 23.1.3
and the tree's own flags, the two builds differing only in ERTS:

* *none*, what every runtime ships: `+sbwt none`, `+sbwtdcpu none`, `+sbwtdio none`, under which
  no scheduler spins;
* *very_short*, a lab build that never lands: `erts_sched_set_busy_wait_threshold`
  (`erl_process.c`) gives every value stock's `very_short` spin counts (5000 spins before a
  sleep, none on auxiliary work), so every scheduler of every runtime, dirty ones included, spins
  before it parks.

The boot image builds are `c0a61d5582db5dfa` (none) and `8a59abb40c8d87ab` (very_short), ERTS
17.1.1 in both, as the console's `erx: boot image build` line and the slogan show.

Both builds carry a second lab change that makes the card a benchmark's: `config.txt` holds the
ARM clock as a bench set's does, `arm_freq=1500` with `force_turbo=1`
([design-bench.md](design-bench.md)), and the kernel line holds `erx.trace=0`, so the trace rings
are off. Every boot's console shows the clock at 1500 MHz and no trace-ring line.

**Board and run.** The 4 GB Raspberry Pi 4 (board revision c03112), bootloader 13c4219f of
2026-10-30 booting over HTTP, `start4.elf` 1.20260915 as `deps.lock` pins it. Twelve boots
netbooted from one queue, alternating none and very_short, each ended by `reboot` typed at the
console's command shell five seconds after its banner. The console came through a Glasgow UART at
115200 baud (Glasgow 0.1.dev3129), each line stamped with the Mac's monotonic clock as it arrived.

**Checkpoints.** Three of the four `tools/erx bench boot` takes under QEMU: the erXos banner, the system domain's
`Erlang/OTP 29` slogan, and the command shell's banner, which ends the boot. The interval starts at
the banner, so the firmware's download of the image is outside it.

| interval | none, 6 boots | very_short, 6 boots |
| --- | --- | --- |
| banner to shell, median | 4.917 s | 4.961 s |
| banner to shell, min to max | 4.529 to 5.715 s | 3.298 to 6.423 s |
| banner to slogan, median | 849.5 ms | 845.5 ms |
| banner to slogan, min to max | 844 to 854 ms | 836 to 857 ms |

**Result.** On the board the rule costs the boot nothing that six boots of each can show. The
system domain's start, the steady interval, lies 4 ms apart at the median against a spread of 10
and 21 ms within the two images, where a price in proportion to HVF's, about 15 %, would be over
100 ms. The whole
boot resolves only to about a second: its medians lie 44 ms apart against a spread of 1.19 s
(none) and 3.13 s (very_short).

That spread comes mostly from when the console's session, the domain the shell waits for, starts:
its runtime's first line came 2.99 s after the banner in the fastest boot and 5.83 s in the
slowest, and the shell's banner followed it by 0.06 to 1.05 s (`slogan-to-shell.txt` in the
history directory). The order in which the last domains start differs between boots: in boots 1
and 3, both none, another domain, the one whose runtime starts with 106 arguments, started before
the session, and those two have the latest session starts and the slowest shells of the none
image; without them its median is 4.797 s. That the 48-argument runtime is the console's session
is inferred from the shell's banner following it, not from a line that names it.

Under HVF on one CPU, QEMU's boot to the release shell took 818.8 ms with spinning off against
694.5 ms with `very_short` ([design-fiasco.md](design-fiasco.md#scheduling)); why the board, native
on four CPUs, shows no such gap in the system domain's start is unverified, the design's reason for
the HVF gap (a spinner's yield handing the one CPU to the thread that produces its work) being one
that four CPUs would weaken. The count of parks in the boot was not taken, and the cost of a park
on each wait between domains is not settled by a boot
([todo-performance.md](todo-performance.md)).

## Not measured here

The null request with and without the branch-predictor patch, and the
urgent scheduler's receipts, are outside 0.2 ([plan.md](plan.md)).
