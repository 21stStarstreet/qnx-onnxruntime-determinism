# Rare multi-millisecond wake-ups with inference below the critical thread (QEMU)

Raw data: `results/rt_memlock_20261209_233922.txt` (written by `scripts/run-memlock-test.sh 10`, including the guest's
`uname -a`, `pidin info` and the demo binary's checksum) and `results/rt_scenarios_20261209_230419.txt` (run 3).
**QEMU emulation, not real hardware.**

## The observation

In run 3, scenario 3 (inference at priority 50 below the critical thread at 60, same CPU) had a single wake-up of
3754 us in one repetition and 3800 us in another, above every baseline value of that run (maximum 2501 us). Runs 1 and
2 did not show this. The 99.9th percentiles stayed at 1.3 - 1.6 ms, so these are isolated samples, not a shift.

## The hypothesis we tested, and the result

Hypothesis: the critical thread takes page faults while it writes its samples (the buffer is reserved but its pages are
first touched during the measurement), and resolving them waits for memory work that the inference thread is doing
in the same process.

Test: `memlock=on` locks all memory with `mlockall(MCL_CURRENT | MCL_FUTURE)` and touches the whole sample buffer and
64 KB of the critical thread's stack before the measurement starts. Baseline and scenario 3 were run 10 times each with
`memlock=off` and `memlock=on`, alternating, 15 s per run.

| configuration | runs | max lateness per run (us) | runs with a wake-up above 2.5 ms |
|---|---|---|---|
| baseline, memlock off | 10 | 827 - 2258 | 0 |
| baseline, memlock on | 10 | 1342 - 2182 | 0 |
| scenario 3, memlock off | 10 | 1221 - 3747 | 1 (3747 us) |
| scenario 3, memlock on | 10 | 783 - 4816 | 1 (4816 us) |

**The hypothesis is not supported:** with memory locked and pre-touched, one run still had a single 4.8 ms wake-up.
Page faults in the critical thread are therefore not the (only) cause.

## What we can say

Over run 3 and this test together (23 runs of each configuration, 15 s each):

- **Baseline:** no run had a wake-up later than 2.5 ms.
- **Scenario 3:** 4 of 23 runs had one single wake-up of 3.7 - 4.8 ms; all other wake-ups, and the 99.9th
  percentiles of all runs (0.7 - 1.7 ms), were in the baseline range.

So with inference below the critical thread on the same core, the critical thread is never starved and typically
behaves like the baseline, but in this emulated setup it occasionally sees a single delay of a few milliseconds that the
baseline does not show. We have not found the cause. Candidates we have not tested: kernel work done on behalf of the
inference thread that is not preempted immediately, and effects of the emulator. A kernel trace that catches one of
these events would be the next step.

## Limits

- Emulation; rare events (about 1 in 6 runs), so the counts are small.
- Only one critical period (10 ms) and one inference workload.
