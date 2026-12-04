# Fiasco measurements: the doorbell and the null request under HVF

A point-in-time record of two measurements of
[design-fiasco.md](design-fiasco.md#measurements) taken on QEMU `virt`:
the doorbell from ring to wake on one CPU, before and after the direct
trigger, and the null request. Taken 2026-12-04. The section "Not
measured here" lists the rest of that list.

## Conditions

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

## Not measured here

Each has an item in [todo-performance.md](todo-performance.md):

* the doorbell across CPUs: the wake guest has no cross-CPU
  `trigger-take` cell;
* a connection's setup by the domain library: no `tools/erx bench`
  workload times it;
* the boot with parks in place of spinning, `+sbwt none` against
  `very_short`, which the design takes on the Raspberry Pi 4 (the HVF
  reading is in the item "a park for every idle moment");
* lock-holder preemption without stage 2: no workload times ERTS's spin
  time on its own locks.

The null request with and without the branch-predictor patch, and the
urgent scheduler's receipts, are outside 0.2 ([plan.md](plan.md)).
