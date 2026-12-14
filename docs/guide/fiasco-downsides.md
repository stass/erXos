# What Fiasco lacks

erXos's own kernel is designed to give every guarantee its design
documents state. The first release does not run on it: it runs on Fiasco,
an existing microkernel that erXos patches
([design-fiasco.md](../design-fiasco.md)). Fiasco does not give some of
those guarantees, and
[the downsides table](../design-fiasco.md#downsides-against-erxoss-kernel)
is the one list of what it lacks, one row, named `FD` and a number, per
difference. This page says in plain words what each row means for someone
who runs erXos. The release notes carry the same text.

Each row is a published downside of 0.2. The page describes the build in
the tree: where a patch or a change of the Fiasco backend that a row's
design counts on is not built yet, the row's section says what holds
instead and names the tracker item that builds it, and the section
changes in the commit that lands that item: FD8 and FD25 have such notes.
FD32's section gives one further note: its entry patch is not in 0.2.

## A development build

A development build prints `development build: trusted code only` at boot
and must run code you trust: your own programs, the packages you
installed from a source you trust, and nothing from a stranger. That
makes the rows moot that need a hostile program on the machine. It does
not make the rows moot that change what a trusted program can do, how fast
the machine runs, or what you can see when something breaks, and it does
not make input trusted: a packet, a USB device or a file system image can
still be crafted to attack a trusted driver. This page sorts the rows into
those two groups.

Both groups are written for 0.2 on Fiasco. Each row's last column in the
design document says what closes it: a stage of the plan's
[Track F](../plan.md#track-f-fiasco-improved-to-the-decision), which makes
Fiasco itself better, or erXos's own kernel, if the plan's decision gate
chooses it. A row closed only by erXos's kernel stays a downside for as long
as the release runs on Fiasco.

## What still matters on a development build

### FD2: A thread number can name a thread of a later space

A thread is an index of its task's table, and the index carries no
generation. A program's own thread handles (`ERX_FIASCO_THREAD_HANDLE_BASE`
plus the index), the thread ids the inspector lists, the trace ring's
`thread`, `space` and `target`, and an exit or fault record's `space` all
hold such an index. An id or a record's `space` that outlives its space can
name a thread of a later space that reuses the index, and a fault record's
thread is `unknown`. A creator's handle to the first thread of a space it
created is an ordinary handle-table entry, and it answers `ERX_ESTALE` from
the end of its space on. So a thread handle, a listed id or a record's
`space` is good only while what it names lives, and a receiver tells which
space a record is for by its label.

<!-- row 23c5e8c7092f -->

### FD3: Servers of other domains are reached through connections only

A native server running in another domain is reached through a
connection only. Gates carry fault and exit records and, between a session
and its programs, a program's file requests; no gate carries a capability.
Capabilities move only when the root service passes them, so a program that
expects to hand a capability or a message to such a server any other way
finds no route.

<!-- row ff72624f12b8 -->

### FD4: A failed pass of several capabilities stops half done

A pass of several capabilities moves them in order and stops at the first
one refused, for instance at one of FD14's limits. The caller undoes the
partial pass, and the domain library does so by destroying its budget.

<!-- row ca035d51ff6c -->

### FD5: An object lives as long as the task that made it

Code that creates kernel objects must not keep one alive by holding a
handle to it in a task that is not below its creator, and only its
creator's task can destroy it. A thread ends by its own exit or when its
space stops. This is a rule for people who write runtimes and services, not
for people who run programs.

<!-- row bdaca951f91a -->

### FD6: Some values the inspector shows are unknown

Fiasco does not keep every figure that erXos's kernel keeps, so the
inspector shows some values as `unsupported` or `partial` and names which
part reported them. It never shows a made-up number in their place.

<!-- row 9d1ae76c4d98 -->

### FD7: Memory is present at once

When a program commits memory, every page of it is populated at once, and
a refused call keeps none of its parts. Nothing is paged in later, so no
code can read timing or fault counts from a page, and a large commit takes
its whole cost up front.

<!-- row 2c10b59433f6 -->

### FD9: No copy-on-write `fork`

There is no copy-on-write `fork`. A loaded executable's writable segments
are copied when a program starts, so they cost each program their full size
and share no page. Programs that rely on it, as some UNIX programs do,
behave differently or use more memory.

<!-- row 4d7d87b22f48 -->

### FD10: A damaged file in the boot image is not caught when it is mapped

The root service maps the files of the boot archive without checking each
entry's hash, and a stray write to its own code or read-only data does not
fault. Segments are copied into each space, and the segments of a load that failed
stay mapped until its space ends. A boot image damaged on the medium is not
caught at the map.

<!-- row 85f5a827f03d -->

### FD11: Copies and listings take the root service's time

The root service copies memory and lists a task's objects on its own thread.
A large copy or a long listing is therefore time the root does not spend on
anything else (see FD17).

<!-- row 233da184053b -->

### FD12: A driver that masters DMA can reach all memory

Where no IOMMU confines a device, the domain that holds a DMA-capable
device can reach all memory through it, so that domain is in the trusted
base. None of the devices on 0.2's platforms is behind an IOMMU. On the
Raspberry Pis a compromise of any driver that masters DMA is a compromise of
the machine: the network driver parses packets, the storage driver reads the
medium and the USB driver parses what any USB device sends, so a crafted
packet or device can reach it even on a development build, and a bug in a
driver is as dangerous as an attack. Devices that can write the
message-signalled interrupt frame can raise one another's lines.

<!-- row 17e1a9d6e51f -->

### FD13: Devices are placed at boot

Only the root service makes physical memory, contiguous memory and
interrupt lines, from the device entries of the system manifest, and Fiasco
has no call to carve, route or move them between groups afterwards. A
device reaches a domain by the domain library's give, and by nothing else.
Every holder of an interrupt can acknowledge it, although it should only
ring it; the acknowledgement of a peer's doorbell does nothing, since a
software object has no line to mask.

<!-- row 157d938397b7 -->

### FD14: A domain can be refused while its memory has room

Fiasco limits the threads, objects and mappings a domain may hold, besides
its memory. A domain can therefore be refused at one of those limits while
its memory budget still has room, so each domain's row in the system
manifest is sized for its largest case. A task holds at most 128 threads.

<!-- row ef87a927a222 -->

### FD15: CPU grants are not enforced

Fiasco gives priority bands, not shares; the root service applies a
domain's CPU set as the ceiling of its threads, and a group's own CPU set
and quota place and charge nothing. The system domain,
the drivers, the interactive domains and the root service share each CPU
round robin, in proportion to their ready threads, whatever quota a group
was given. While configured domains keep a CPU busy, app threads placed on
it do not run, and a program that spins takes only its share of the app
level. A thread stays on the one CPU it was given until an affinity request
moves it, so it does not move to an idle CPU of its domain's set. The
inspector reports CPU use per domain as `unsupported`.

On the development manifests an app session's programs may pin a thread
to any CPU and take the idle time of every core, with no quota to stop
them. A program spinning on all four cores of a Raspberry Pi 4 can heat
it until the firmware throttles the CPU, which slows every domain.

<!-- row 070333988ed0 -->

### FD16: ERTS wakes up and waits more slowly

ERTS, the Erlang runtime, behaves as it does on any general-purpose
kernel. It spins briefly and backs off on a lock whose holder was
preempted, and a wake-up, a doorbell's included, takes one more thread
switch. Idle schedulers park without busy waiting, so every idle moment
pays that cost. Latency-sensitive paths are slower than they would be on
erXos's kernel.

<!-- row 488a2f4e2366 -->

### FD17: A flood of requests slows the root service

Setup, faults, copies and every service call run on the root service's one
thread, which shares its CPU round robin with every configured domain's
ordinary work. A program's start costs one service request per object, and
the long operations (a space's release, a budget's destroy, a task's
deletion) delay every other request. A flood of requests or faults takes CPU
from the system domain, the drivers and the display on that CPU, and delays
urgent work that waits on a request to the root. A fault of the root service
hangs every client until the watchdog or the test harness's deadline.

<!-- row e6ea7e6d981a -->

### FD19: No debugger or pager can repair a thread

Fiasco has no call to stop, read or write another thread's state. A faulting
thread waits until its space stops, and a space's creator can start only its
first thread; no later thread can be started. A native debugger that stops a thread and
changes it cannot be built over this.

<!-- row 1a38923278ff -->

### FD20: An exit record can come late

The root service stops a tree of spaces children first and posts each exit
record after the space's teardown has finished, so a record arrives when
the teardown completes, with no bound under load. A task that reaps its
faulted threads and faults again can run its own pool of fault records out
and lose its own records, and its raw IPC can put stale numbers in its own
crash record.

<!-- row 81f5faa8b6ef -->

### FD21: Pausing a program can interrupt its calls

`fork` and job control work, but a thread inside a kernel call is cancelled
out of it and retries the call after the resume. A thread of the paused
program can make its own space's pause return early, and a program whose
threads do not all stop within the deadline ends.

<!-- row bfcb302d66b4 -->

### FD22: No futex in memory shared between programs

The wait-and-wake primitive that backs locks (`umtx`) works within one
program's memory, not in memory two programs share. Software that puts
such a lock in shared memory does not work.

<!-- row d00dbc9a7eba -->

### FD23: Signals arrive late around waits

A signal sent to a program reaches it late when the program is in a wait or
in a raw kernel call, and `sem_wait` never fails with `EINTR`, as POSIX
allows it to.

<!-- row 2637a1b653e0 -->

### FD25: A program can be refused while its session has memory elsewhere

In the design every budget is a wall at its guarantee: it neither takes
memory from another budget nor lends its own. A program can therefore be
refused while its session still has memory free in another part, and each
program's budget is sized for its largest case.

The current build does not enforce the walls yet. The Fiasco backend
records each budget's guarantee and cap but refuses no charge against
them: a domain's memory is refused only when the machine's pool of free
pages runs out, so one domain can take memory that every other domain and
the root service need
([tracker item](../track/fiasco/first_release_build_on_fiasco_liberx_backend.dl)).

<!-- row 5a2d1c5884eb -->

### FD26: The kernel's traces are missing some records

The kernel's trace rings are Fiasco's, and they record no grant, throttle,
refill or budget refusal, which Fiasco does not have. Object numbers in them
are Fiasco's, so an object made before the trace began shows its number with
the name unknown, and an IPC failure names no peer. A hang of the kernel or of
the watchdog thread is caught only by the board's hardware watchdog or the
test harness's deadline, and a record still in a ring is lost when the
watchdog ends the machine.

<!-- row 0635eb75d5fc -->

### FD27: The time page is at a fixed address

The page that holds the time is mapped read-only into every task at one
constant address. A program cannot move it or unmap it.

<!-- row 7f977d54bcb4 -->

### FD28: A manifest that uses some records does not build

The manifest check refuses the records of properties outside what Fiasco's
backend covers, so a system manifest that uses them is an error at build
time, not a surprise at run time.

<!-- row 68a2bb7ab4e5 -->

### FD29: A crash leaves little behind, and an early hang does not reset

On the Raspberry Pi 4 and the Pi 5, a crash leaves no record except the
console's, and nothing is sealed to the board. A hang before the root
service's watchdog thread starts, in the board's firmware stage or in
Fiasco's boot, stays hung until the power is cycled, since the board's
`config.txt` does not set `kernel_watchdog_timeout`. A firmware request's
caller chooses neither the tag nor the argument only against other domains:
the system domain's code shares the root's address space and could post
any request.

<!-- row 3574c08a7088 -->

### FD31: A client can make a server spend its CPU

A service serves requests on its own threads at its own band, so work a
client sends turns the client's low band's CPU into the server's higher
band's, delaying that band's other work and every band below it on those
CPUs. An app that floods its session, or a file, storage or network server
that is busy, does this, and so does ordinary load: every session's console
output reaches the Raspberry Pi 4's serial driver at a higher band. A
program that sends file requests does it too: each request rings a bell
that makes the reading file thread run. That thread runs at its server's
ordinary level and can never raise itself above it, so a ring never
reaches the urgent level a driver's interrupts run at. The network
domain's CPU grant and per-interface ingress budget are no guarantee
against a flood of packets.

<!-- row 7adb91cb89e7 -->

### FD33: A misbehaving device can take the machine down

Fiasco's interrupt, exception and asynchronous-error code is not tested
against what a device does. A device that misbehaves, or a driver that
makes it misbehave, may hang or panic Fiasco and end the machine instead of
only the driver's domain. A development build runs trusted drivers, but a
bug in one is as likely to cause this as an attack. The hostile tests of
the release build include an interrupt storm on a driver's line, which
checks that the machine and the other domains keep running and records what
the storm ends.

<!-- row 8ea865ddd690 -->

### FD34: Replacing a module's code can end its domain

A runtime that swaps a module's code unmaps the old mapping and maps the new
one, with the range unmapped between the two steps. If a step is refused, or
a thread that keeps running reads the code in between (a dirty scheduler
or an async thread), the domain ends, with a diagnostic naming the module.
Loading code into a running machine, as the guide page loading-code.md
describes, can hit this.

<!-- row 4b71b6d2e38e -->

### FD35: Idle CPUs sleep no deeper than a plain wait

Fiasco's idle thread stops the CPU until its next interrupt and by default
enters no deeper state, and it reports no idle time. Every CPU clock stands
at its sustained level whatever its board's record says its levels cost, a
manifest that states an energy allowance is refused, and the `pace` facet
answers `{error, unsupported}`. That makes no difference on a board on
mains power whose record states no cost, the Raspberry Pi 4 among them, and
more power is drawn on a battery. Whether a platform replaces Fiasco's
default idle state has not been checked. A later stage of the Fiasco track
of the plan brings the measurements and idle states into the Fiasco fork.

<!-- row 9e349fc70457 -->

### FD36: A started thread outlives its last handle

On erXos's kernel a thread is released when its last capability is
closed, so a started thread whose only handle its creator closes ends.
On Fiasco a creator's handle to a space's first thread ends the thread
when it is closed only if the thread never started; a started one runs on
until it exits or its task ends. erXos's own code holds a program's first
thread's handle until the program ends, as erXos's kernel needs, so
nothing behaves differently; but code that closed it early would work on
Fiasco and end its thread on erXos's kernel, and no test on Fiasco would
notice.

<!-- row 49d151d4aa1d -->

## What a development build makes moot

These rows need a hostile program on the machine to do harm, or are not
reachable from a program at all. A development build, which runs trusted
code only, has none. They matter for a build that runs code you do not
trust, which is what a release build is for, and each one is published with
the release.

### FD1: A closed interrupt handle can reach a later one

A ring or an acknowledgement through an interrupt handle that its holder
has closed, or whose object was destroyed, reaches whatever interrupt
object the holder's entry holds next. The effect is a spurious wake-up for
the owner of another doorbell the holder holds, or an early unmask of a
line the holder holds. A call through a file gate's handle that its holder
has closed likewise reaches whatever file gate the entry holds next.
Nothing is mapped, passed, bound or destroyed through such a handle, and it
needs a program that uses a handle it has closed.

A different mix-up shows in the error code. A ring or an acknowledgement
through the handle of an object that has no interrupt slot (a file gate, a
budget or a memory object) answers `ERX_ESTALE` on Fiasco, where erXos's
kernel answers `ERX_ETYPE`. A program cannot ask Fiasco what a slot holds,
because a task holds no capability to its own task, so the library cannot
tell a wrong kind of handle from a stale one there. A program that treats
`ERX_ESTALE` as "this handle is gone" and `ERX_ETYPE` as "I used the wrong
handle" sees the first on Fiasco for both. A call that Fiasco refuses asks
the root service instead, so it answers as on erXos's kernel.

<!-- row faba826ecb72 -->

### FD8: Any domain can run code it wrote

On erXos's kernel only an image its manifest marks for JIT gets memory that
can become code. On Fiasco any domain can run code it wrote into its own
memory, so the rule that no program runs a file it could write holds by the
file servers' and the session's own code alone. The root service refuses
to make a mapping for a domain that is writable and executable at once, but
a domain can map memory it wrote as code through a second mapping. The
patch to Fiasco's map that refuses a writable and executable mapping in the
kernel itself is not built yet
([tracker item](../track/fiasco/first_release_build_on_fiasco_kernel.dl)).
The root service's own windows are writable and executable, so a stray
write by the root to a page it reaches can make code there.

<!-- row dcc0d881d595 -->

### FD18: A runtime that bypasses `liberx` can stall itself

The library that fronts the kernel, `liberx`, refuses a call that breaks the
rule about executors, which erXos's kernel would refuse itself. A runtime
that bypasses `liberx` can stall its own executors, and harms only itself.

<!-- row f5371384fb9e -->

### FD24: A defect in Fiasco could break isolation

The kernel's guarantees (it never loads or stores through an address a
domain supplies, it reads each user-writable field once per decision, its
stacks are proven, its calls are generated from one table) hold on Fiasco only
as far as Fiasco's own code gives them. A defect in Fiasco that a domain can
reach through its capabilities could break isolation, and that the kernel
never loads or stores through an address a domain supplies is not checked by
any erXos audit. erXos fuzzes the system calls and reviews the upstream
fixes, which is the defence.

<!-- row 781c34b8d5b9 -->

### FD30: The root's own bookkeeping trusts its callers

The root service's own routines trust their callers, so a space deleted by
another root thread at the wrong moment can leave a wait spinning. No domain
sees these routines.

<!-- row e5d22b3b715b -->

### FD32: Fiasco does not defend against Spectre

Fiasco's AArch64 entry makes no firmware workaround call, clears no branch
history and has no speculation barrier. On a CPU open to branch-target or
branch-history injection (Spectre v2 and Spectre-BHB), a program may steer
Fiasco's, or another program's, speculative execution to leak memory through
the caches. Arm's firmware records the Raspberry Pi 4's Cortex-A72 as open to
both. It needs a hostile program on the machine.

0.2 has this downside. A later release may carry a patch to Fiasco's entry
if a measurement on the Raspberry Pi 4 shows it costs nothing measurable.

<!-- row 9650dbb145f8 -->

### FD37: Any program can read the CPU's performance counters

erXos's kernel keeps the CPU's performance counters away from programs.
Fiasco, as erXos builds it, opens them to every program, so that a domain
can profile its code on the board by counting cache and TLB refills. Any
program can read a counter of CPU cycles and choose events to count, and
the counts cover every program on that CPU and Fiasco itself. That gives a
hostile program a fine clock for cache timing attacks on other programs and
on Fiasco, a count of how many instructions, branch misses and cache
misses another program had while it ran on that CPU, and a way to signal
to another program on the same CPU. Those need a hostile program on the
machine. Trusted programs share the counters too: a program can stop or
reset them, so two programs that count on the same CPU can spoil each
other's counts, a benchmark's among them.

0.2 has this downside, and so does every build on Fiasco, release builds
included.

<!-- row 33f357e31077 -->
