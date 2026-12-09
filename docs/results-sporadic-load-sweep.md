# Sporadic budget sweep with a background CPU burner (QEMU)

Raw data: `results/rt_sporadic_load_sweep_20261209_231627.txt` (run 3, current; written directly by the script and
including the guest's `uname -a`, `pidin info` and the demo binary's checksum), `results/rt_sporadic_load_sweep_qemu_run2.txt`
and `results/rt_sporadic_load_sweep_qemu_run1.txt` (earlier runs, see "Run history"). Same setup as [`results-sporadic-sweep.md`](results-sporadic-sweep.md)
(inference priority 70 above the critical thread's 60, `SCHED_SPORADIC`, period 100 ms, low priority 5, all on CPU 0),
plus a thread at FIFO priority 20 on CPU 0 that only burns CPU. 3 repetitions of 15 s.
**QEMU emulation, not real hardware.**

Ranges over the 3 repetitions of run 3, with run 2 for comparison:

| Budget per 100 ms | inferences in 15 s (run 3 / run 2) | burner iterations (run 3) | max lateness, us (run 3) | skipped periods (run 3) |
|---|---|---|---|---|
| 5 ms  | 0 / 0     | 288675 - 298716 | 7019 - 7217   | 0 |
| 10 ms | 0 / 0     | 273338 - 281934 | 12198 - 12300 | 28 - 33 |
| 20 ms | 1 / 1     | 238011 - 247929 | 22068 - 23079 | 178 - 184 |
| 40 ms | 2 - 3 / 3 | 177410 - 182680 | 41805 - 42821 | 476 - 482 |

Without the burner ([`results-sporadic-sweep.md`](results-sporadic-sweep.md)) every budget completed 6 - 8 inferences.

## Reading

- With the burner taking the CPU time left over after the budget, inference throughput follows the budget
  (0, 0, 1, 2 - 3 inferences per 15 s) and the burner's share shrinks as the budget grows. The budget is therefore a real
  trade-off setting: a smaller budget gives a smaller worst-case delay for the critical thread and, when the CPU is
  contended, lower inference throughput. With 5 or 10 ms per 100 ms, not a single inference finished in 15 s.
- A rough consistency check (our arithmetic, not a separate measurement): without contention one inference takes
  about 15 s / 7.5 = 2 s of CPU. A budget of 5, 10, 20 or 40 % of the CPU gives 0.75, 1.5, 3 or 6 s of CPU in 15 s,
  i.e. about 0.4, 0.75, 1.5 or 3 inferences, close to the measured 0, 0, 1, 2 - 3.
- The worst-case wake-up delay again tracks the budget (about budget + 2 ms).
- The throughput steps are coarse (one inference is about 2 s of CPU), so the numbers show the direction, not a
  precise throughput curve.

## Run history

Run 3 used the program with all counting fixes and the run scripts that record the guest's identity; its numbers are
within the spread of run 2 except one 40 ms repetition with 2 instead of 3 inferences.

Run 1 used a program version that also counted an inference still running when the interval ended; its inference
counts (1, 1, 2, 4) are exactly one higher than run 2 (0, 0, 1, 3). The program was fixed before run 2.
Run 1 also contained one wake-up of 206743 us in one 40 ms-budget repetition (its p99.9 was 41950 us). Run 2 has no
such outlier: its largest value is 42167 us. We did not find the cause; a host scheduling pause of the emulator is
plausible, but we have no evidence for it. Run 1 is kept unchanged.

## Limits

- Emulation; 3 repetitions of 15 s; one burner priority (20); we did not measure burner iterations without
  inference, so the burner numbers are only comparable with each other.
