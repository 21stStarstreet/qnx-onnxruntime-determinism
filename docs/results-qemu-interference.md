# Interference results: critical thread next to ONNX Runtime inference (QEMU)

Raw data: `results/rt_scenarios_qemu_run2.txt` (current) and `results/rt_scenarios_qemu_run1.txt` (earlier run, see
"Run history"). 5 scenarios x 3 repetitions, 15 s each. Program: `src/rt_interference_demo.cpp`. A critical thread
(SCHED_FIFO priority 60) wakes every 10 ms; we record how late each wake-up is. SqueezeNet 1.1 inference runs in a
loop on another thread (about 2 s of CPU per inference in this emulated setup; 7 - 8 complete per 15 s run).

**All numbers come from QEMU software emulation (TCG, 2 virtual cores, no KVM) on an x86 laptop under WSL2. They are
not real-hardware numbers. Wake-up latencies of several hundred microseconds even without load are largely emulation
and timer overhead.** Use these results to compare scenarios with each other, not to claim absolute latency figures.

Ranges over the 3 repetitions of run 2 (microseconds):

| # | Scenario | mean lateness | max lateness | inferences in 15 s | note |
|---|---|---|---|---|---|
| 1 | Baseline, no inference | 459 - 1013 | 1202 - 2005 | - | |
| 2 | Inference prio 70 above critical 60, same CPU | n/a | n/a | 7 - 8 | critical thread never ran during the whole 15 s interval (first wake-up 15.2 - 16.7 s late) |
| 3 | Inference prio 50 below critical 60, same CPU | 445 - 755 | 955 - 1194 | 7 | within the baseline range |
| 4 | Inference prio 70, SCHED_SPORADIC 20 ms per 100 ms, same CPU | 2346 - 2591 | 21663 - 22048 | 7 | p99 21.5 - 21.8 ms; 177 - 178 of the 10 ms periods skipped |
| 5 | Inference prio 70 on CPU 1, critical on CPU 0 | 703 - 848 | 1082 - 1483 | 7 | within the baseline range |

## What the data shows

- **Unprotected is catastrophic** (scenario 2): a higher-priority inference thread on the same core starves the
  critical thread completely.
- **Capping the damage** (scenario 4): with the same bad priority assignment, a sporadic budget of 20 ms per 100 ms
  bounds the worst-case wake-up delay to about the budget (about 22 ms measured) instead of unbounded starvation.
- **Giving the critical work the higher priority** (scenario 3) or **separating the threads onto different cores**
  (scenario 5) keeps the critical thread within the baseline range. These are the better designs when you are free to
  choose; sporadic scheduling is the tool for when inference must keep a higher priority and you still need a bound on
  the damage.
- The critical thread here does almost no work, so the protections cost the inference thread nothing measurable
  (7 inferences in scenarios 3, 4 and 5; 7 - 8 in scenario 2, where it has the CPU to itself).

## Run history

Run 1 used a program version that also counted an inference still running when the 15 s interval ended; its inference
counts (8 - 9) are one higher than run 2 (7 - 8). Its latency results lead to the same conclusions. The program was
fixed before run 2.

## Limits

- Emulation noise is large: the baseline mean varied between 459 and 1013 us across the three repetitions of run 2,
  so differences of that size between scenarios 1, 3 and 5 are not meaningful.
- Only 3 repetitions of 15 s per run. No Linux comparison. No real hardware.
- Single inference thread (`SetIntraOpNumThreads(1)`) and a small model.
