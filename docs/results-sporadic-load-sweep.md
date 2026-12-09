# Sporadic budget sweep with a background CPU burner (QEMU)

> **Known issue in this run (found in review):** the program version used here counted an inference that was
> still running when the 15 s interval ended and finished afterwards. Inference counts in this file can therefore be
> one too high. Latency values are not affected. The program is fixed; a rerun replaces these counts.

Raw data: `results/rt_sporadic_load_sweep_qemu_run1.txt`. Same setup as `docs/results-sporadic-sweep.md`
(inference priority 70 above the critical thread's 60, SCHED_SPORADIC, period 100 ms, low priority 5, all on
CPU 0), plus a thread at FIFO priority 20 on CPU 0 that only burns CPU. 3 repetitions of 15 s.
**QEMU emulation, not real hardware.**

Ranges over the 3 repetitions:

| Budget per 100 ms | inferences completed (15 s) | burner iterations | max lateness (us) | skipped periods |
|---|---|---|---|---|
| 5 ms  | 1 | 286239 - 305244 | 6886 - 7077   | 0 |
| 10 ms | 1 | 251821 - 285820 | 11643 - 12028 | 28 - 31 |
| 20 ms | 2 | 204191 - 252294 | 21822 - 22601 | 176 - 177 |
| 40 ms | 4 | 181346 - 188674 | 42136 - 206743 (see below) | 474 - 487 |

Without the burner (`docs/results-sporadic-sweep.md`) every budget completed 8 inferences in 15 s.

## Reading

- The explanation we had for the unchanged throughput in the first sweep holds up in this experiment. Once
  the burner takes the CPU that is left over after the budget, inference throughput follows the budget
  (1, 1, 2, 4 inferences per 15 s) and the burner's share shrinks as the budget grows. So the budget
  is a real trade-off knob: a smaller budget gives a smaller worst-case delay for the critical thread and costs
  inference throughput when the CPU is contended.
- The worst-case wake-up delay again tracks the budget (about budget + 1.5-2.5 ms).
- The throughput steps are coarse (1 to 4 inferences per run, one inference is about 1.7 s of CPU), so
  the numbers show the direction, not a precise throughput curve.

## Outlier

One run (40 ms budget, repetition 3) had a maximum lateness of 206743 us while its p99.9 was 41950 us, so a
single wake-up was much later than anything else in the sweep. We did not investigate it. In an emulated guest
a host scheduling pause is a plausible cause, but we have no evidence for that. It is reported here as measured
and not removed from the raw file.

## Limits

- Emulation; 3 repetitions of 15 s; one burner priority (20); we did not measure burner iterations without
  inference, so the burner numbers are only comparable with each other.
