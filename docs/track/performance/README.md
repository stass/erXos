Places where erXos may be slow, written down so they are measured before
they are forgotten. Each item names the cost, where it sits, the
measurement that settles it (a `tools/erx bench` workload, existing or to
be written) and the fixes on the table. An item is a suspicion, not a
finding: no item changes a design until a measurement says so.

When a measurement is taken, record its result with what
[CLAUDE.md](../../../CLAUDE.md) requires (host, accelerator, QEMU version,
compiler, flags, workload, baseline) and close the item with the recorded
number, `closed(as: :done, note: ...)`, the note naming the number and
where it is recorded; a closed item stays, never removed. Either the cost
is acceptable, or the fix becomes a design change and a `docs/track` or
roadmap item. Latency and fairness that a stopgap does not promise are
residuals of the component that replaces it, not items here, unless they
block a milestone's numbers. A number marked "probe" is a one-off reading,
not a recorded measurement. Items quote numbers in short; each number's
full conditions (means or medians, baseline commit and the history commit
of its run) are in the full list as it stood before it was grouped,
`~/erxos-history/docs-archive/todo-performance.md` at history commit
`e38149b`.
