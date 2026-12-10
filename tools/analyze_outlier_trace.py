#!/usr/bin/env python3
"""Find the late wake-ups of the critical thread in a QNX kernel trace and show what the CPU did meanwhile.

Input: `traceprinter` text of a trace taken with `tracelogger -w` (kernel-call events may be filtered out with -F1;
interrupt events should be kept) while rt_interference_demo runs with the critical thread pinned to one CPU.

The critical thread wakes every CYCLE ms. In the trace this shows as THRUNNING events of that thread about CYCLE ms
apart. A wake-up that comes late shows as a longer interval. For the largest ones this tool prints:
  * when the thread became READY (the timer expired) and when it started RUNNING,
  * how much later than one period after the previous wake-up that was,
  * every trace line on the critical thread's CPU in that window (other threads running, interrupts),
so the cause of the delay can be read from the kernel's own record.

Usage: python3 tools/analyze_outlier_trace.py TRACE.txt [--top 5] [--cycle-ms 10] [--context-ms 1.0]
"""
import argparse
import re
import sys
from collections import defaultdict

SCHED_FIFO = 1

ap = argparse.ArgumentParser()
ap.add_argument("trace")
ap.add_argument("--pid", type=int, help="demo process id (default: the process named *rt_interference_demo)")
ap.add_argument("--top", type=int, default=5, help="how many of the latest wake-ups to show")
ap.add_argument("--cycle-ms", type=float, default=10.0, help="period of the critical thread")
ap.add_argument("--context-ms", type=float, default=1.0, help="extra time shown before the READY event")
ap.add_argument("--max-lines", type=int, default=120, help="limit of trace lines printed per wake-up")
a = ap.parse_args()

lines = open(a.trace, errors="replace").read().splitlines()
cps = None
pid = a.pid
for i, l in enumerate(lines):
    m = re.search(r"TRACE_CYCLES_PER_SEC:: (\d+)", l)
    if m:
        cps = int(m.group(1))
    if pid is None and "PROCCREATE_NAME" in l:
        m = re.search(r"pid:(\d+)\s+name:\S*rt_interference_demo", " ".join(lines[i:i + 4]))
        if m:
            pid = int(m.group(1))
if cps is None or pid is None:
    sys.exit("could not find TRACE_CYCLES_PER_SEC or the rt_interference_demo process in the trace")

tpat = re.compile(r"t:0x([0-9a-f]+) CPU:(\d+) ")
spat = re.compile(r"t:0x([0-9a-f]+) CPU:(\d+) THREAD\s+:(\w+)\s+pid:(\d+) tid:(\d+) priority:(\d+) policy:(\d+)")

# index of every timestamped line, for the context dump
stamped = []  # (cycles, cpu, line_index)
ev = []       # THREAD events of the demo process: (cycles, cpu, state, tid, prio, policy)
for idx, l in enumerate(lines):
    m = tpat.match(l)
    if not m:
        continue
    c = int(m.group(1), 16)
    stamped.append((c, int(m.group(2)), idx))
    s = spat.match(l)
    if s and int(s.group(4)) == pid:
        ev.append((c, int(s.group(2)), s.group(3), int(s.group(5)), int(s.group(6)), int(s.group(7))))
if not ev:
    sys.exit("no THREAD events of pid %d (trace taken with -w? THREAD class not filtered?)" % pid)

# tracelogger records how many events the kernel had to drop because its buffers were full
dropped = sum(int(m.group(1)) for l in lines for m in [re.search(r"DROPPED\s+dropped_events = (\d+)", l)] if m)

t0 = stamped[0][0]
ms = lambda c: (c - t0) / cps * 1e3

# critical thread: the SCHED_FIFO thread that goes to sleep (THNANOSLEEP) most often, because it sleeps until its next
# period every time. Counting RUNNING events is not enough: an inference thread that is preempted at every wake-up of
# the critical thread starts running just as often.
nsleep = defaultdict(int)
for c, cpu, st, tid, pr, po in ev:
    if st == "THNANOSLEEP" and po == SCHED_FIFO:
        nsleep[tid] += 1
if not nsleep:
    sys.exit("no SCHED_FIFO thread of the demo process found sleeping (THNANOSLEEP)")
crit = max(nsleep, key=nsleep.get)

# wake-ups: READY followed by RUNNING of the critical thread
wakes = []  # (ready_cycles, running_cycles, running_cpu)
ready = None
for c, cpu, st, tid, pr, po in ev:
    if tid != crit:
        continue
    if st == "THREADY":
        ready = c
    elif st == "THRUNNING" and ready is not None:
        wakes.append((ready, c, cpu))
        ready = None
if len(wakes) < 3:
    sys.exit("too few wake-ups of the critical thread in the trace (%d)" % len(wakes))

cycle = a.cycle_ms
# extra delay of each wake-up compared with one period after the previous wake-up
items = []
for k in range(1, len(wakes)):
    prev_run = wakes[k - 1][1]
    r, run, cpu = wakes[k]
    interval = (run - prev_run) / cps * 1e3
    extra = interval - cycle
    ready_after_prev = (r - prev_run) / cps * 1e3
    items.append((extra, k, interval, ready_after_prev, (run - r) / cps * 1e3, cpu))

ints = sorted(i[2] for i in items)
span_ms = ms(stamped[-1][0])
covered_ms = (wakes[-1][1] - wakes[0][1]) / cps * 1e3
if dropped:
    print("WARNING: the trace reports %d dropped events; the analysis below covers only what was recorded" % dropped)
print("wake-ups of the critical thread cover %.1f ms of the %.1f ms trace (%d wake-ups; about %d expected)"
      % (covered_ms, span_ms, len(wakes), int(span_ms / cycle)))
print("trace: %s  pid %d  critical thread tid %d  wake-ups %d  span %.1f ms"
      % (a.trace, pid, crit, len(wakes), ms(stamped[-1][0])))
print("interval between wake-ups (ms): min %.3f  median %.3f  max %.3f"
      % (ints[0], ints[len(ints) // 2], ints[-1]))
print("intervals longer than %.1f ms by more than 1 ms: %d" % (cycle, sum(1 for i in items if i[0] > 1.0)))

for extra, k, interval, ready_after_prev, ready_to_run, cpu in sorted(items, reverse=True)[:a.top]:
    r, run, _ = wakes[k]
    print("\n=== wake-up %d at %.3f ms: interval %.3f ms (%.3f ms more than one period)" % (k, ms(run), interval, extra))
    print("    READY %.3f ms after the previous wake-up (timer side), RUNNING %.3f ms after READY (scheduler side)"
          % (ready_after_prev, ready_to_run))
    lo = r - int(a.context_ms / 1e3 * cps)
    # if the timer itself came late, also show the time since one period after the previous wake-up
    lo = min(lo, wakes[k - 1][1] + int((cycle - a.context_ms) / 1e3 * cps))
    shown = 0
    print("    trace lines on CPU %d from %.3f ms to %.3f ms:" % (cpu, ms(lo), ms(run)))
    for c, line_cpu, idx in stamped:
        if c < lo or c > run or line_cpu != cpu:
            continue
        print("      %9.3f  %s" % (ms(c), lines[idx][lines[idx].index("CPU:"):]))
        shown += 1
        if shown >= a.max_lines:
            print("      ... (more lines; raise --max-lines)")
            break
