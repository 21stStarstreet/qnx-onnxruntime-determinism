# Interference results: critical thread next to ONNX Runtime inference (QEMU)

Raw data: `results/rt_scenarios_20261209_230419.txt` (run 3, current), `results/rt_scenarios_qemu_run2.txt` and
`results/rt_scenarios_qemu_run1.txt` (earlier runs, see "Run history"). 5 scenarios x 3 repetitions, 15 s each. Program: `src/rt_interference_demo.cpp`. A critical thread
(SCHED_FIFO priority 60) wakes every 10 ms; we record how late each wake-up is. SqueezeNet 1.1 inference runs in a
loop on another thread (about 2 s of CPU per inference in this emulated setup; 7 - 8 complete per 15 s run).

**All numbers come from QEMU software emulation (TCG, 2 virtual cores, no KVM) on an x86 laptop under WSL2. They are
not real-hardware numbers. Wake-up latencies of several hundred microseconds even without load are most likely emulation
overhead; we did not measure the QNX clock tick or the emulator's timer behaviour separately.** Use these results to compare scenarios with each other, not to claim absolute latency figures.

Ranges over the 3 repetitions of run 3 (`results/rt_scenarios_20261209_230419.txt`, written directly by the script and
including the guest's `uname -a`, `pidin info` and the demo binary's checksum; the header line in the run-3 files says
"md5", but QNX has no `md5` command, so the value is `cksum` output: CRC and size), microseconds:

| # | Scenario | mean lateness | p99.9 lateness | max lateness | inferences in 15 s | note |
|---|---|---|---|---|---|---|
| 1 | Baseline, no inference | 932 - 1331 | 1672 - 2315 | 1835 - 2501 | - | |
| 2 | Inference prio 70 above critical 60, same CPU | n/a | n/a | n/a | 7 | critical thread never ran during the whole 15 s interval (first wake-up 15.7 - 16.3 s late) |
| 3 | Inference prio 50 below critical 60, same CPU | 675 - 762 | 1337 - 1620 | 1597 - 3801 | 7 | typical values as baseline; single wake-ups of 3.8 ms in 2 of 3 runs, see below |
| 4 | Inference prio 70, SCHED_SPORADIC 20 ms per 100 ms, same CPU | 2417 - 2628 | 21748 - 21971 | 21773 - 22106 | 7 | 178 - 181 of the 10 ms periods skipped |
| 5 | Inference prio 70 on CPU 1, critical on CPU 0 | 487 - 864 | 955 - 1349 | 1003 - 1621 | 7 | not worse than baseline |

Run 2 (`results/rt_scenarios_qemu_run2.txt`) gave the same picture for scenarios 1, 2, 4 and 5; in scenario 3 its
maximum was 0.96 - 1.19 ms.

## What the data shows

- **Unprotected is catastrophic** (scenario 2): a higher-priority inference thread on the same core starves the
  critical thread completely.
- **Capping the damage** (scenario 4): with the same bad priority assignment, a sporadic budget of 20 ms per 100 ms
  bounds the worst-case wake-up delay to about the budget (about 22 ms measured) instead of unbounded starvation.
- **Giving the critical work the higher priority** (scenario 3) or **separating the threads onto different cores**
  (scenario 5) keeps the critical thread far from starvation and typically at baseline level. Scenario 3 is not
  entirely clean: over 23 runs, 4 had one single wake-up of 3.7 - 4.8 ms, which the baseline never showed
  ([`results-memlock.md`](results-memlock.md): memory locking did not remove it; a kernel trace of one shows the timer interrupt arriving late in the emulated setup, before QNX scheduling). Scenario 5 showed
  nothing of the kind. These are the better designs when you are free to
  choose; sporadic scheduling is the tool for when inference must keep a higher priority and you still need a bound on
  the damage.
- The critical thread here does almost no work, so the protections cost the inference thread nothing measurable
  (7 inferences in every inference scenario of run 3, including scenario 2 where it has the CPU to itself).

## Run history

Run 3 used the program with all counting fixes and the run scripts that record the guest's identity.

Run 1 used a program version that also counted an inference still running when the 15 s interval ended; its inference
counts were 8 - 9 per run, run 2 counts 7 - 8, so run 1 is 0 - 2 higher depending on the scenario. Its latency
results lead to the same conclusions. The program was fixed before run 2. Run 2 also reports overrun counts above the
1499 periods of the interval in scenario 2, because that program version still counted periods after the interval end;
this was fixed after run 2 and does not affect any value quoted here.

## Limits

- Emulation noise is large: the baseline mean varied between 459 and 1331 us across runs 2 and 3, so differences of
  that size between scenarios 1, 3 and 5 are not meaningful.
- Only 3 repetitions of 15 s per run. No Linux comparison. No real hardware.
- Single inference thread (`SetIntraOpNumThreads(1)`) and a small model.
