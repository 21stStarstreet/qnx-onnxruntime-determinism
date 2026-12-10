#!/usr/bin/env python3
"""Analyse a QNX kernel event trace of rt_interference_demo (SCHED_SPORADIC runs).

Input: the text output of `traceprinter -f trace.kev` for a trace taken with
`tracelogger -w ...` on QNX 8.0 while rt_interference_demo runs (see docs/kernel-trace.md).

What it reports, from the kernel's own THREAD state events only:
  * which threads of the demo process exist, with the priorities and policies the kernel recorded
  * every priority change of the sporadic (policy 4) thread: budget exhausted (high -> low priority)
    and budget replenished (low -> high), with times
  * how much CPU time the sporadic thread used at its high priority between a replenishment and the
    next drop (the consumed budget as the kernel scheduled it)
  * for the critical thread: the delay from READY to RUNNING for every wake-up

Usage: python3 tools/analyze_trace.py TRACE.txt [--plot OUT.png] [--window START_MS LEN_MS]
"""
import argparse
import re
import sys
from collections import defaultdict

SCHED_SPORADIC = 4  # value of SCHED_SPORADIC in QNX <sched.h>; the trace shows policy numbers
SCHED_FIFO = 1

ap = argparse.ArgumentParser()
ap.add_argument("trace")
ap.add_argument("--pid", type=int, help="process id (default: the process named *rt_interference_demo)")
ap.add_argument("--plot", help="write a timeline figure (needs matplotlib)")
ap.add_argument("--window", nargs=2, type=float, metavar=("START_MS", "LEN_MS"),
                help="time window for the figure, relative to the first event of the process")
a = ap.parse_args()

cps = None
pid = a.pid
lines = open(a.trace, errors="replace").read().splitlines()
for i, l in enumerate(lines):
    m = re.search(r"TRACE_CYCLES_PER_SEC:: (\d+)", l)
    if m:
        cps = int(m.group(1))
    if pid is None and "PROCCREATE_NAME" in l:
        block = " ".join(lines[i:i + 4])
        m = re.search(r"pid:(\d+)\s+name:\S*rt_interference_demo", block)
        if m:
            pid = int(m.group(1))
if cps is None or pid is None:
    sys.exit("could not find TRACE_CYCLES_PER_SEC or the rt_interference_demo process in the trace")

ev = []  # (cycles, cpu, state, tid, prio, policy)
pat = re.compile(r"t:0x([0-9a-f]+) CPU:(\d+) THREAD\s+:(\w+)\s+pid:(\d+) tid:(\d+) priority:(\d+) policy:(\d+)")
for l in lines:
    m = pat.match(l)
    if m and int(m.group(4)) == pid:
        ev.append((int(m.group(1), 16), int(m.group(2)), m.group(3), int(m.group(5)),
                   int(m.group(6)), int(m.group(7))))
if not ev:
    sys.exit("no THREAD events for pid %d (was the trace taken with tracelogger -w and without -F4?)" % pid)
dropped = sum(int(m.group(1)) for l in lines for m in [re.search(r"DROPPED\s+dropped_events = (\d+)", l)] if m)
if dropped:
    print("WARNING: the trace reports %d dropped events; values below cover only what was recorded" % dropped)
t0 = ev[0][0]
ms = lambda c: (c - t0) / cps * 1e3

print("trace: %s  cycles/s: %d  process pid: %d  events: %d  span: %.1f ms"
      % (a.trace, cps, pid, len(ev), ms(ev[-1][0])))

# Threads and the (priority, policy) pairs the kernel recorded for them
seen = defaultdict(set)
for _, _, _, tid, pr, po in ev:
    seen[tid].add((pr, po))
print("\nthreads (priority/policy pairs seen in the trace):")
for tid in sorted(seen):
    print("  tid %d: %s" % (tid, ", ".join("prio %d policy %d" % x for x in sorted(seen[tid]))))

spor = [t for t in seen if any(po == SCHED_SPORADIC for _, po in seen[t])]
spor_tid = spor[0] if spor else None
# Roles of the FIFO threads are taken from behaviour, not from priority values (the kernel can show a
# thread briefly at another priority): the critical thread wakes every period, so it has by far the
# most RUNNING events; the watchdog sleeps once for the whole run.
nrun = defaultdict(int)
for _, _, st, tid, pr, po in ev:
    if st == "THRUNNING" and po == SCHED_FIFO:
        nrun[tid] += 1
fifo = sorted(((n, t) for t, n in nrun.items() if t != spor_tid), reverse=True)
crit_tid = fifo[0][1] if fifo else None
wd_tid = fifo[1][1] if len(fifo) >= 2 else None
# the critical thread's configured priority: the FIFO priority it shows most often
cnt = defaultdict(int)
for _, _, _, tid, pr, po in ev:
    if tid == crit_tid and po == SCHED_FIFO:
        cnt[pr] += 1
crit_prio = max(cnt, key=cnt.get) if cnt else None
other = sorted(p for p in cnt if p != crit_prio)
print("\nroles: sporadic inference thread tid %s, critical thread tid %s (prio %s), watchdog tid %s"
      % (spor_tid, crit_tid, crit_prio, wd_tid))
if other:
    n_other = sum(cnt[p] for p in other)
    print("  note: the critical thread also appears at priority %s in %d of %d events (not explained by this tool)"
          % (", ".join(map(str, other)), n_other, sum(cnt.values())))

# --- sporadic priority changes and consumed budget -------------------------------------
if spor_tid is not None:
    sev = [e for e in ev if e[3] == spor_tid and e[5] == SCHED_SPORADIC]
    hi = max(e[4] for e in sev)
    lo = min(e[4] for e in sev)
    changes = []  # (cycles, from, to)
    prev = None
    for e in sev:
        if prev is not None and e[4] != prev:
            changes.append((e[0], prev, e[4]))
        prev = e[4]
    drops = [c for c in changes if c[2] == lo]
    repl = [c for c in changes if c[2] == hi]
    print("\nsporadic thread: high priority %d, low priority %d" % (hi, lo))
    print("  budget exhausted (prio %d -> %d) at ms: %s" % (hi, lo, ", ".join("%.1f" % ms(c[0]) for c in drops)))
    print("  budget replenished (prio %d -> %d) at ms: %s" % (lo, hi, ", ".join("%.1f" % ms(c[0]) for c in repl)))
    if len(repl) >= 2:
        gaps = [(repl[i + 1][0] - repl[i][0]) / cps * 1e3 for i in range(len(repl) - 1)]
        print("  time between replenishments (ms): " + ", ".join("%.1f" % g for g in gaps))

    # CPU time at high priority: sum of RUNNING intervals of the thread while its priority is hi.
    # A RUNNING interval ends at the thread's next state event (READY, REPLY, ...).
    run_hi = []  # list of (start_cycles, end_cycles)
    cur = None
    for e in sev:
        if e[2] == "THRUNNING":
            if cur is not None:
                run_hi.append((cur[0], e[0], cur[1]))
            cur = (e[0], e[4])
        elif cur is not None:
            run_hi.append((cur[0], e[0], cur[1]))
            cur = None
    # group high-priority running time into budget periods (from a start or replenishment to the next drop)
    bounds = sorted([sev[0][0]] + [c[0] for c in repl])
    print("  CPU time used at prio %d per period (ms):" % hi)
    for i, b in enumerate(bounds):
        nxt_drop = next((d[0] for d in drops if d[0] > b), None)
        if nxt_drop is None:
            continue
        used = sum(min(e, nxt_drop) - max(s, b) for s, e, p in run_hi
                   if p == hi and e > b and s < nxt_drop) / cps * 1e3
        print("    period starting %.1f ms: %.2f ms used, dropped at %.1f ms" % (ms(b), used, ms(nxt_drop)))

# --- critical thread READY -> RUNNING delays -------------------------------------------
if crit_tid is not None:
    cev = [e for e in ev if e[3] == crit_tid and e[5] == SCHED_FIFO]  # all FIFO events of the thread
    delays = []
    ready = None
    for e in cev:
        if e[2] == "THREADY":
            ready = e[0]
        elif e[2] == "THRUNNING" and ready is not None:
            delays.append((ready, (e[0] - ready) / cps * 1e3))
            ready = None
    if delays:
        d = sorted(x[1] for x in delays)
        print("\ncritical thread: %d wake-ups seen; READY -> RUNNING delay (ms): min %.3f  median %.3f  max %.3f"
              % (len(d), d[0], d[len(d) // 2], d[-1]))
        worst = sorted(delays, key=lambda x: -x[1])[:5]
        print("  largest delays: " + ", ".join("%.2f ms at %.1f ms" % (w[1], ms(w[0])) for w in worst))

# --- optional figure ------------------------------------------------------------------
if a.plot:
    try:
        import matplotlib
    except ImportError:
        print("\nmatplotlib is not installed, no figure written (pip3 install --user matplotlib)")
        sys.exit(0)
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    w0, wl = a.window if a.window else (ms(ev[0][0]), ms(ev[-1][0]))
    w1 = w0 + wl
    INK, MUTED, GRID = "#191919", "#666666", "#e6e6e6"
    HI, LO, CR = "#257de0", "#9cc3ee", "#f47230"

    def runs(tid):
        out, cur = [], None
        for e in ev:
            if e[3] != tid:
                continue
            if e[2] == "THRUNNING":
                if cur:
                    out.append((cur[0], e[0], cur[1]))
                cur = (e[0], e[4])
            elif cur:
                out.append((cur[0], e[0], cur[1]))
                cur = None
        return [(ms(s), ms(e), p) for s, e, p in out if ms(e) > w0 and ms(s) < w1]

    fig, ax = plt.subplots(figsize=(10, 3.2))
    fig.subplots_adjust(top=0.78, bottom=0.2, left=0.2, right=0.98)
    rows = [("inference thread\n(SCHED_SPORADIC)", spor_tid), ("critical thread\n(SCHED_FIFO %s)" % crit_prio, crit_tid)]
    for y, (name, tid) in enumerate(rows):
        if tid is None:
            continue
        for s, e, p in runs(tid):
            color = CR if tid == crit_tid else (HI if p == hi else LO if p == lo else "#cccccc")
            ax.broken_barh([(max(s, w0), min(e, w1) - max(s, w0))], (1 - y - 0.35, 0.7), color=color)
    if spor_tid is not None:
        for c in changes:
            t = ms(c[0])
            if w0 <= t <= w1:
                ax.axvline(t, color=MUTED, linewidth=0.8, linestyle=":")
    ax.set_yticks([1, 0])
    ax.set_yticklabels([r[0] for r in rows], fontsize=9, color=INK)
    ax.set_xlim(w0, w1)
    ax.set_xlabel("time in trace (ms)", color=MUTED, fontsize=9)
    for s_ in ("top", "right", "left"):
        ax.spines[s_].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    ax.tick_params(colors=MUTED, labelsize=9)
    from matplotlib.patches import Patch
    ax.legend(handles=[Patch(color=HI, label="running at priority %d (budget left)" % hi),
                       Patch(color=LO, label="running at priority %d (budget used up)" % lo),
                       Patch(color=CR, label="critical thread running")],
              frameon=False, fontsize=8, loc="lower left", bbox_to_anchor=(0, 1.0), ncol=3)
    fig.suptitle("QNX kernel trace: the sporadic budget as the scheduler applied it", x=0.01, ha="left",
                 fontsize=11, color=INK, fontweight="bold", y=0.99)
    fig.text(0.01, 0.01, "From tracelogger/traceprinter THREAD events; QEMU software emulation; dotted lines: "
             "priority changes of the sporadic thread", fontsize=7.5, color=MUTED)
    fig.savefig(a.plot, dpi=160, facecolor="white")
    print("\nwrote", a.plot)
