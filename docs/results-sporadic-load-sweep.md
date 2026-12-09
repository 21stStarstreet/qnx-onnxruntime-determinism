# Sporadic budget sweep with a background CPU burner (QEMU)

Raw data: `results/rt_sporadic_load_sweep_qemu_run2.txt` (current) and `results/rt_sporadic_load_sweep_qemu_run1.txt`
(earlier run, see "Run history"). Same setup as [`results-sporadic-sweep.md`](results-sporadic-sweep.md)
(inference priority 70 above the critical thread's 60, `SCHED_SPORADIC`, period 100 ms, low priority 5, all on CPU 0),
plus a thread at FIFO priority 20 on CPU 0 that only burns CPU. 3 repetitions of 15 s.
**QEMU emulation, not real hardware.**

Ranges over the 3 repetitions of run 2:

| Budget per 100 ms | inferences in 15 s | burner iterations | max lateness (us) | skipped periods |
|---|---|---|---|---|
| 5 ms  | 0 | 302625 - 318644 | 6633 - 8023   | 0 |
| 10 ms | 0 | 298430 - 310558 | 11716 - 11930 | 29 - 32 |
| 20 ms | 1 | 254923 - 259008 | 22049 - 22500 | 178 - 180 |
| 40 ms | 3 | 189195 - 203066 | 42080 - 42167 | 478 - 487 |

Without the burner ([`results-sporadic-sweep.md`](results-sporadic-sweep.md)) every budget completed 7 - 8 inferences.

## Reading

- With the burner taking the CPU time left over after the budget, inference throughput follows the budget
  (0, 0, 1, 3 inferences per 15 s) and the burner's share shrinks as the budget grows. The budget is therefore a real
  trade-off setting: a smaller budget gives a smaller worst-case delay for the critical thread and, when the CPU is
  contended, lower inference throughput. With 5 or 10 ms per 100 ms, not a single inference finished in 15 s.
- A rough consistency check (our arithmetic, not a separate measurement): without contention one inference takes
  about 15 s / 7.5 = 2 s of CPU. A budget of 5, 10, 20 or 40 % of the CPU gives 0.75, 1.5, 3 or 6 s of CPU in 15 s,
  i.e. about 0.4, 0.75, 1.5 or 3 inferences, close to the measured 0, 0, 1, 3.
- The worst-case wake-up delay again tracks the budget (about budget + 2 ms).
- The throughput steps are coarse (one inference is about 2 s of CPU), so the numbers show the direction, not a
  precise throughput curve.

## Run history

Run 1 used a program version that also counted an inference still running when the interval ended; its inference
counts (1, 1, 2, 4) are exactly one higher than run 2 (0, 0, 1, 3). The program was fixed before run 2.
Run 1 also contained one wake-up of 206743 us in one 40 ms-budget repetition (its p99.9 was 41950 us). Run 2 has no
such outlier: its largest value is 42167 us. We did not find the cause; a host scheduling pause of the emulator is
plausible, but we have no evidence for it. Run 1 is kept unchanged.

## Limits

- Emulation; 3 repetitions of 15 s; one burner priority (20); we did not measure burner iterations without
  inference, so the burner numbers are only comparable with each other.
