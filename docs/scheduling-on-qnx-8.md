# Scheduling mechanisms on QNX OS 8.0 (and why this demo does not use APS)

The original idea for the determinism demo was the QNX Adaptive Partitioning Scheduler (APS).
Before building it we checked the target and the documentation:

- The default `mkqnximage` image has no `aps` utility (`which aps` returned nothing).
- The QNX 8.0 IDE user guide states that QNX OS 8.0 does not support adaptive partitioning
  (https://qnx.com/developers/docs/8.0/com.qnx.doc.ide.userguide/topic/APS_view.html).
- A QNX community forum thread says the same and points to sporadic scheduling and
  per-thread runtime clocks as alternatives (a forum post, not official documentation).

So on SDP 8.0 the demo uses mechanisms that the 8.0 documentation does describe:

| Mechanism | What it gives the demo | Documentation |
|---|---|---|
| Fixed-priority preemptive scheduling (SCHED_FIFO; the demo also accepts `policy=rr`, not used in the published runs) | a high-priority critical thread always preempts the inference thread | System Architecture: Scheduling policies |
| Sporadic scheduling (SCHED_SPORADIC) | capped execution budget per replenishment period for the inference thread | System Architecture / Programmer's Guide: Sporadic scheduling |
| Processor affinity (runmask) | pin the critical thread and the inference thread to different cores | Getting Started: scheduling rules (runmask) |
| `pthread_setschedparam()` (QNX also offers the native `SchedSet()`, not used here) | set policy and priority per thread | C Library Reference |

The demo compares the latency of a periodic critical thread with and without ONNX Runtime
inference running alongside, under different configurations of the mechanisms above.
