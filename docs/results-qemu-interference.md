# Interference results: critical thread next to ONNX Runtime inference (QEMU)

> **Known issue in this run (found in review):** the program version used here counted an inference that was
> still running when the 15 s interval ended and finished afterwards. Inference counts in this file can therefore be
> one too high. Latency values are not affected. The program is fixed; a rerun replaces these counts.

Raw data: `results/rt_scenarios_qemu_run1.txt` (5 scenarios x 3 repetitions, 15 s each).
Program: `src/rt_interference_demo.cpp`. A critical thread wakes every 10 ms; we record how late
each wake-up is. SqueezeNet 1.1 inference runs in a loop on another thread (one inference takes about
1.7 s in this emulated setup, 8-9 completed per 15 s run in every scenario).

**All numbers come from QEMU software emulation (TCG, 2 virtual cores, no KVM) on an x86 laptop under
WSL2. They are not real-hardware numbers. Wake-up latencies of 0.6-0.9 ms even without load are
largely emulation and timer overhead.** Use these results to compare scenarios with each other,
not to claim absolute latency figures.

Values below are the range over the 3 repetitions (microseconds).

| # | Scenario | mean lateness | max lateness | note |
|---|---|---|---|---|
| 1 | Baseline, no inference | 770 - 932 | 1247 - 1856 | |
| 2 | Inference prio 70 above critical 60, same CPU | n/a | n/a | critical thread never ran during the whole 15 s interval (first wake-up 15.4 - 17.1 s late) |
| 3 | Inference prio 50 below critical 60, same CPU | 670 - 845 | 1127 - 1444 | same as baseline within the noise |
| 4 | Inference prio 70, SCHED_SPORADIC 20 ms per 100 ms, same CPU | 2497 - 2625 | 21919 - 22141 | p99 about 21.6 - 21.8 ms; 177 - 179 of the 10 ms periods were skipped |
| 5 | Inference prio 70 on CPU 1, critical on CPU 0 | 758 - 872 | 1138 - 1235 | same as baseline within the noise |

## What the data shows

- **Unprotected is catastrophic** (scenario 2): a higher-priority inference thread on the same core
  starves the critical thread completely.
- **Capping the damage** (scenario 4): with the same bad priority assignment, a sporadic budget
  of 20 ms per 100 ms bounds the worst-case wake-up delay to about the budget (about 22 ms measured)
  instead of unbounded starvation.
- **Giving the critical work the higher priority** (scenario 3) or **separating the threads onto different
  cores** (scenario 5) keeps the critical thread at baseline level. These are the better designs
  when you are free to choose; sporadic scheduling is the tool for when inference must keep a higher
  priority and you still need a bound on the damage.
- The critical thread here does almost no work, so scenario 3 costs the inference thread
  nothing noticeable (8-9 inferences completed in all inference scenarios).

## Limits

- Emulation noise: baseline means vary between 770 and 932 us across repetitions, so differences of
  that size between scenarios 1, 3 and 5 are not meaningful.
- Only 3 repetitions of 15 s. No Linux comparison yet. No real hardware yet.
- Single inference thread (`SetIntraOpNumThreads(1)`) and a small model.
