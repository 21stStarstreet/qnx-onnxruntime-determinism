# Rare multi-millisecond wake-ups with inference below the critical thread (QEMU)

Raw data: `results/rt_memlock_20261209_233922.txt` (written by `scripts/run-memlock-test.sh 10`, including the guest's
`uname -a`, `pidin info` and the demo binary's checksum) and `results/rt_scenarios_20261209_230419.txt` (run 3).
**QEMU emulation, not real hardware.**

The memlock file was made with a later build of the demo than the run-3 files: run 3 used commit `09b85e7` (cksum
`4097376662`), the memlock test the build that adds the `memlock=` option (cksum `1288519763`). The comparison in
this document is between `memlock=off` and `memlock=on` runs of that same build, done alternately in one session.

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
baseline does not show.

## One late wake-up caught in a kernel trace

`scripts/run-outlier-trace.sh` repeats scenario 3 under kernel tracing (`tracelogger -c -k 32 -b 256 -w -F1`,
interrupts included) until a run's worst wake-up exceeds 2.5 ms. The 8th attempt had one of 3955 us. Raw data:
`results/outlier_trace_20261210_144050.demo.txt` (the demo's output and the guest's identity),
`results/outlier_trace_20261210_144050.txt` (traceprinter output) and `results/outlier_trace_20261210_144050.analysis.txt`
(`tools/analyze_outlier_trace.py`). The trace has no dropped events and the critical thread's wake-ups cover 15.0 s of
the 17.0 s trace (the rest is model loading and the end of the run).

The latest wake-up in the trace (at 2676.880 ms in trace time) came 13.037 ms after the previous one instead of 10 ms,
3.04 ms late, which together with the usual baseline lateness of this emulated setup matches the 3955 us the demo
measured. The trace splits it as follows:

- **Timer side:** the critical thread became READY 13.000 ms after its previous wake-up. On CPU 0 there is no traced
  event from 2672.84 ms (1 ms before the wake-up was due at 2673.84 ms) to 2676.751 ms: no interrupt and no thread state
  change, so the inference thread kept running. (The trace was taken with `-F1`, so kernel calls are not recorded;
  interrupts and thread states are.) At 2676.751 ms the
  timer interrupt (`INT_DELIVER intr_id:0x1b`, interrupt 27, the Arm generic timer) is delivered, the kernel's clock
  handling runs, the timer expires and the critical thread becomes READY (2676.843 ms).
- **Scheduler side:** 0.037 ms later the critical thread is RUNNING (2676.880 ms).

So the delay happens **before** QNX sees the timer interrupt; once the interrupt arrives, the QNX scheduler preempts the
lower-priority inference thread within tens of microseconds, as it should. The second-latest wake-up in the trace
(11.43 ms interval at 3175.042 ms) shows the same pattern with a smaller delay: the timer interrupt arrives about 1.4 ms
late and the critical thread runs 0.041 ms after becoming READY.

This also fits everything else we measured: the baseline (idle CPU) and scenario 5 (inference on the other CPU) never
showed such delays, and locking memory did not change them. What delays the interrupt we cannot tell from inside the
guest: the CPU is emulated by QEMU (TCG) and QEMU itself runs as a set of host threads under WSL2, so the emulator and
the host's scheduling are both candidates, and we cannot separate them here. We did not see this on real hardware
because we did not run on real hardware.

An earlier attempt (`results/outlier_trace_20261210_140521.*`) used tracelogger's default iterations mode, which stops
after 32 buffers; that trace reports 22518 dropped events, covers only 3.8 s of the run and did not contain the late
wake-up. Its analysis states this at the top. The capture script now uses continuous mode.

## Limits

- Emulation; rare events (about 1 in 6 runs), so the counts are small.
- One late wake-up was caught in a trace; the interpretation rests on that one event and the smaller one next to it.
- Only one critical period (10 ms) and one inference workload.
