# Sporadic budget sweep (QEMU)

Raw data: `results/rt_sporadic_sweep_20261209_231222.txt` (run 3, current; written directly by the script and
including the guest's `uname -a`, `pidin info` and the demo binary's checksum), `results/rt_sporadic_sweep_qemu_run2.txt`
and `results/rt_sporadic_sweep_qemu_run1.txt` (earlier runs, see "Run history" below). Setup as in scenario 4 of
[`results-qemu-interference.md`](results-qemu-interference.md): inference thread at priority 70 (above the critical
thread's 60) on the same CPU, `SCHED_SPORADIC` with replenishment period 100 ms and low priority 5; only the budget
changes. 3 repetitions of 15 s each. **QEMU emulation, not real hardware.**

Ranges over the 3 repetitions of run 3:

| Budget per 100 ms | max lateness (us) | p99 lateness (us) | mean lateness (us) | skipped 10 ms periods | inferences in 15 s |
|---|---|---|---|---|---|
| 5 ms  | 6871 - 7001   | 5898 - 5941   | 896 - 1048  | 0         | 6 - 7 |
| 10 ms | 11942 - 12371 | 10935 - 11086 | 1246 - 1504 | 29 - 30   | 6 - 7 |
| 20 ms | 22075 - 22110 | 21093 - 21751 | 2509 - 2614 | 177 - 180 | 6 - 7 |
| 40 ms | 42183 - 42323 | 41866 - 41945 | 6049 - 6147 | 476 - 485 | 6 - 7 |

Run 2 gave the same picture (max lateness 6744 - 7092, 11922 - 12050, 21919 - 21966, 41905 - 42777 us; 7 - 8
inferences).

## Reading

- The worst-case wake-up delay follows the budget: roughly budget + 2 ms in this emulation. The budget sets the
  bound on how long the inference thread can delay the critical thread.
- With a 5 ms budget no 10 ms period was skipped: the critical thread stayed within its own period even though
  the inference thread has the higher priority.
- Throughput hardly changes with the budget (6 - 7 inferences per 15 s in run 3, 7 - 8 in run 2). The explanation: after the budget is used
  up the thread drops to low priority 5, which is still above idle, and the critical thread sleeps most of the time,
  so the inference thread keeps using the CPU left over. The follow-up experiment with a competing load
  ([`results-sporadic-load-sweep.md`](results-sporadic-load-sweep.md)) supports this.

## Run history

Run 3 used the program with all counting fixes (overruns are counted only inside the interval) and the run scripts
that record the guest's identity. Its lateness figures are within the spread of run 2; it ran one inference fewer per
15 s (6 - 7 instead of 7 - 8).

Run 1 (same configuration) used a program version that also counted an inference still running when the 15 s
interval ended. Run 1 counted 8 in every run; run 2 counts 7 at 5 and 10 ms and 7 - 8 at 20 and 40 ms, so run 1 is
0 - 1 higher. The latency values differ by up to about 0.8 ms between the runs (for example 10 ms budget p99:
10954 - 11770 us in run 1, 10833 - 10959 us in run 2), which is within the emulation noise and does not change the
conclusions. The program was fixed before run 2.

## Limits

- Emulation: absolute microsecond values are not hardware values.
- 3 repetitions of 15 s, one model, one inference thread, one critical period (10 ms).
