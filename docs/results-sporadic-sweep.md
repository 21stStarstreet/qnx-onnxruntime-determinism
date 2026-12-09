# Sporadic budget sweep (QEMU)

> **Known issue in this run (found in review):** the program version used here counted an inference that was
> still running when the 15 s interval ended and finished afterwards. Inference counts in this file can therefore be
> one too high. Latency values are not affected. The program is fixed; a rerun replaces these counts.

Raw data: `results/rt_sporadic_sweep_qemu_run1.txt`. Setup as in scenario 4 of
`docs/results-qemu-interference.md`: inference thread at priority 70 (above the critical thread's 60)
on the same CPU, SCHED_SPORADIC with replenishment period 100 ms, low priority 5, only the budget changes.
3 repetitions of 15 s each. **QEMU emulation, not real hardware.**

Ranges over the 3 repetitions (microseconds):

| Budget per 100 ms | max lateness | p99 lateness | mean lateness | skipped 10 ms periods |
|---|---|---|---|---|
| 5 ms  | 6837 - 7105   | 5797 - 5944   | 875 - 931   | 0 |
| 10 ms | 11904 - 12369 | 10954 - 11770 | 1425 - 1442 | 29 - 31 |
| 20 ms | 22020 - 22700 | 20966 - 21853 | 2629 - 2636 | 178 - 181 |
| 40 ms | 42186 - 42285 | 41901 - 41938 | 6127 - 6147 | 478 - 480 |

Inferences completed per 15 s run: 8 in every run, for every budget.

## Reading

- The worst-case wake-up delay follows the budget: roughly budget + 1.5-2.5 ms in this emulation. The
  budget is a knob that sets the bound on how long the inference thread can delay the critical thread.
- With a 5 ms budget no 10 ms period was skipped, which is the first setting where the critical
  thread stays within its own period despite the higher-priority inference thread.
- Throughput did not change with the budget (8 inferences in each run). The likely reason is that after the
  budget is used up the thread drops to low priority 5, which is still above idle, and the critical thread sleeps
  most of the time, so the inference thread keeps using the remaining CPU time. We did not test this
  explanation separately (for example by adding a competing low-priority load), so treat it as a
  hypothesis. **Update:** the follow-up experiment with a competing load
  ([`results-sporadic-load-sweep.md`](results-sporadic-load-sweep.md)) supports it. It means the sweep shows a latency bound without a throughput cost in this setup,
  and does not yet show a latency/throughput trade-off.

## Limits

- Emulation: absolute microsecond values are not hardware values.
- 3 repetitions of 15 s, one model, one inference thread, one critical period (10 ms).
