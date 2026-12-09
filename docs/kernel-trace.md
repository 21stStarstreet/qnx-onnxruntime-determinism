# Kernel trace: watching the sporadic budget in the QNX scheduler

The latency tables in the other result documents are measured by the demo program itself. This document checks
the same behaviour from the other side: with QNX's own instrumentation. QNX OS 8.0 ships only instrumented kernels
(`procnto-smp-instr`), so `tracelogger` can record every thread state change, with the thread's priority and policy,
while the demo runs; `traceprinter` from the SDP decodes the file on the host.

Raw data: `results/kernel_trace_sporadic_qemu_run1.txt` (traceprinter output) and
`results/kernel_trace_sporadic_qemu_run1_analysis.txt` (output of `tools/analyze_trace.py`).
**QEMU software emulation, not real hardware.**

## How the trace was taken

```bash
scripts/qnx-qemu.sh ssh "cd /tmp/ort; (sleep 1; tracelogger -w -F1 -F2 -s 2 -f /tmp/ort/trace.kev) & \
  LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo infer=on policy=sporadic infer_prio=70 budget_ms=20 \
  period_ms=100 low_prio=5 crit_prio=60 crit_cpu=0 infer_cpu=0 model=squeezenet1.1-7.onnx input=input.bin seconds=5; wait"
scripts/qnx-qemu.sh ssh "cat /tmp/ort/trace.kev" > build/trace.kev
traceprinter -f build/trace.kev > build/trace.txt
python3 tools/analyze_trace.py build/trace.txt --plot build/timeline.png --window 600 320
```

`scripts/run-kernel-trace.sh` does the same in one command. `-w` records wide events (they carry priority and
policy), `-F1 -F2` leave out kernel-call and interrupt events to keep the file small, `-s 2` records 2 seconds. The
trace header confirms the system: `TRACE_SYSNAME:: QNX`, `TRACE_SYS_RELEASE:: 8.0.0`, `TRACE_MACHINE:: QEMU_virt`,
2 CPUs, 62.5 MHz cycle counter, kernel `procnto-smp-instr`.

The demo binary used for this trace is the run 2 version (inference counting fixed, overrun counting not yet fixed);
neither change affects scheduling.

## What the kernel recorded

The analysis finds the demo process by name and its threads by the priorities and policies the kernel logged:

| thread | priority / policy in the trace | role |
|---|---|---|
| tid 1 | 10, policy 2 | main thread (loads the model, then waits) |
| tid 2 | 70 and 5, policy 4 | inference thread under `SCHED_SPORADIC` |
| tid 3 | 80, policy 1 | watchdog |
| tid 4 | 60, policy 1 | critical thread under `SCHED_FIFO` |

(Every thread starts at the inherited 10 / policy 2 until it sets its own parameters.)

![Kernel trace timeline](img/kernel_trace_sporadic_timeline.png)

Configured: budget 20 ms per 100 ms, high priority 70, low priority 5. Recorded by the kernel over 14 periods:

- **Budget exhausted:** the inference thread's priority dropped from 70 to 5 after it had run **19.8 - 21.0 ms** at
  priority 70 in each period (the first period 19.8 ms, the other 13 periods 20.6 - 21.0 ms).
- **Budget replenished:** the priority went back to 70 every **100.8 - 101.2 ms**.
- **Critical thread:** 122 wake-ups in the trace. The delay from becoming READY to RUNNING had a median of 0.03 ms and
  a maximum of 21.2 ms. There are 14 delays above 1 ms, one per budget period. In 12 of them the critical thread
  became READY while the inference thread was at priority 70; in the other 2 it became READY about 0.1 ms before the
  kernel raised the inference thread back to 70, which then preempted it. As soon as the kernel drops the inference
  thread to 5, the critical thread runs (in the first period 0.01 ms after the drop). The size of these delays drifts
  from period to period (7 - 21 ms) because the 10 ms wake-ups and the about 101 ms replenishment period are not in
  phase.

This matches the demo's own measurement for this configuration (worst wake-up lateness about 22 ms, see
[`results-qemu-interference.md`](results-qemu-interference.md), scenario 4), so two independent observations, the
program's clock and the kernel's event log, agree on the mechanism and on the size of the bound.

## Reading the small differences

- The consumed budget per period is up to about 1 ms more than the configured 20 ms, and the replenishment period
  about 1 ms longer than 100 ms. We have not determined why. Possible reasons are the granularity at which the kernel
  accounts execution time and the emulated timer; we did not measure either. On real hardware these numbers may differ.
- How the analysis measures "CPU time at priority 70": it adds up the RUNNING intervals of tid 2 while its recorded
  priority is 70, from a replenishment to the next drop. An interval ends at the thread's next state event.

## Limits

- One trace of 2 s (14 budget periods) of one configuration, in emulation.
- The policy numbers in the trace are the kernel's numeric values. Their names were checked in `<sched.h>` of the
  QNX SDP 8.0 used here: `SCHED_FIFO 1`, `SCHED_RR 2`, `SCHED_SPORADIC 4`.
