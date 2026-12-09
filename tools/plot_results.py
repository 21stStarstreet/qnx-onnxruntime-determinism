#!/usr/bin/env python3
"""Make the result figures from raw result files (needs matplotlib).

Usage:
  python3 tools/plot_results.py                 # committed data (run 3 files in results/) -> docs/img
  python3 tools/plot_results.py --latest        # newest results/rt_*_<timestamp>.txt of your own runs
  python3 tools/plot_results.py --scenarios F --sweep F --load F --out DIR

Nothing is typed in by hand: every plotted value is parsed from the given files.
The committed data is QEMU software emulation (see the README).
"""
import argparse
import re
import sys
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "results"


def newest(prefix):
    files = sorted(RES.glob(prefix + "_2*.txt"))  # timestamped files written by scripts/run-*.sh
    if not files:
        sys.exit("no results/%s_<timestamp>.txt found; run the experiment scripts first" % prefix)
    return files[-1]


ap = argparse.ArgumentParser()
ap.add_argument("--latest", action="store_true", help="use the newest timestamped result files")
ap.add_argument("--scenarios")
ap.add_argument("--sweep")
ap.add_argument("--load")
ap.add_argument("--out")
a = ap.parse_args()
if a.latest:
    SC = newest("rt_scenarios")
    SW = newest("rt_sporadic_sweep")
    LD = newest("rt_sporadic_load_sweep")
else:
    SC = RES / "rt_scenarios_20261209_230419.txt"
    SW = RES / "rt_sporadic_sweep_20261209_231222.txt"
    LD = RES / "rt_sporadic_load_sweep_20261209_231627.txt"
SC = Path(a.scenarios or SC)
SW = Path(a.sweep or SW)
LD = Path(a.load or LD)
OUT = Path(a.out) if a.out else (ROOT / "build" / "img" if a.latest else ROOT / "docs" / "img")
OUT.mkdir(parents=True, exist_ok=True)
print("scenarios:", SC, "\nsweep:", SW, "\nload sweep:", LD)

BLUE, ORANGE = "#257de0", "#f47230"
INK, MUTED, GRID = "#191919", "#666666", "#e6e6e6"
NOTE = "QEMU software emulation (not real hardware); 3 repetitions x 15 s"


def parse(path):
    """Return a list of runs: dict(label, rep, fields...)."""
    runs, cur = [], None
    for line in Path(path).read_text().splitlines():
        m = re.match(r"== (.*) \(rep (\d+)\)", line)
        if m:
            cur = {"label": m.group(1), "rep": int(m.group(2))}
            runs.append(cur)
            continue
        if cur is None:
            continue
        for k, v in re.findall(r"(\w+)=(\d+)", line):
            cur[k] = int(v)
        m = re.search(r"mean ([\d.]+)\s+p50 ([\d.]+)\s+p99 ([\d.]+)\s+p99\.9 ([\d.]+)\s+max ([\d.]+)", line)
        if m:
            cur["mean"], cur["p50"], cur["p99"], cur["p999"], cur["max"] = map(float, m.groups())
    return runs


def style(ax):
    for s in ("top", "right"):
        ax.spines[s].set_visible(False)
    for s in ("left", "bottom"):
        ax.spines[s].set_color(GRID)
    ax.tick_params(colors=MUTED, labelsize=9)
    ax.yaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)


def finish(fig, name, title):
    fig.suptitle(title, x=0.01, ha="left", fontsize=12, color=INK, fontweight="bold")
    fig.text(0.01, 0.005, NOTE, fontsize=8, color=MUTED, ha="left", va="bottom")
    fig.savefig(OUT / name, dpi=160, facecolor="white")
    plt.close(fig)


# --- 1. scenarios -----------------------------------------------------------------------
sc = parse(SC)
by = defaultdict(list)
for r in sc:
    by[r["label"]].append(r)
labels = list(by)
short = {
    labels[0]: "no inference\n(baseline)",
    labels[1]: "inference above,\nsame core\n(unprotected)",
    labels[2]: "inference below,\nsame core",
    labels[3]: "inference above,\nsporadic 20 ms\nper 100 ms",
    labels[4]: "inference above,\nother core",
}
fig, ax = plt.subplots(figsize=(8.6, 4.6))
fig.subplots_adjust(top=0.86, bottom=0.27, left=0.09, right=0.98)
for i, lb in enumerate(labels):
    runs = by[lb]
    if runs[0].get("samples", 0) <= 1:
        ax.text(i, 1.0, "critical thread\nnever ran in 15 s\n(first wake-up\n%.1f-%.1f s late)"
                % (min(r["max"] for r in runs) / 1e6, max(r["max"] for r in runs) / 1e6),
                ha="center", va="bottom", fontsize=9, color=INK)
        continue
    mx = [r["max"] / 1e3 for r in runs]
    ax.bar(i, sum(mx) / len(mx), width=0.55, color=BLUE)
    ax.plot([i] * len(mx), mx, "o", color=INK, markersize=4, zorder=3)
    ax.text(i, max(mx) + 0.8, "%.1f ms" % (sum(mx) / len(mx)), ha="center", fontsize=9, color=INK)
ax.set_xticks(range(len(labels)))
ax.set_xticklabels([short[l] for l in labels], fontsize=9, color=INK)
ax.set_ylabel("worst wake-up lateness of critical thread (ms)", color=MUTED, fontsize=9)
ax.set_ylim(0, 28)
style(ax)
finish(fig, "scenarios_max_lateness.png",
       "Worst-case delay of the critical thread next to ONNX Runtime inference")
fig.clf()

# --- 2. sporadic sweeps -----------------------------------------------------------------
free = parse(SW)
load = parse(LD)
bud = lambda r: r["budget_ms"]
budgets = sorted({bud(r) for r in free})


def series(runs, key):
    return [[r[key] for r in runs if bud(r) == b] for b in budgets]


fig, ax = plt.subplots(figsize=(7.4, 4.4))
fig.subplots_adjust(top=0.86, bottom=0.17, left=0.1, right=0.97)
for b, vals in zip(budgets, series(free, "max")):
    ax.plot([b] * len(vals), [v / 1e3 for v in vals], "o", color=BLUE, markersize=5)
ax.plot(budgets, [sum(v) / len(v) / 1e3 for v in series(free, "max")], "-", color=BLUE, linewidth=2)
ax.set_xticks(budgets)
ax.set_xlabel("sporadic budget per 100 ms period (ms)", color=MUTED, fontsize=9)
ax.set_ylabel("worst wake-up lateness (ms)", color=MUTED, fontsize=9)
ax.set_ylim(0, 48)
style(ax)
finish(fig, "sporadic_budget_vs_latency.png",
       "The worst-case delay follows the sporadic budget")
fig.clf()

fig, ax = plt.subplots(figsize=(7.4, 4.4))
fig.subplots_adjust(top=0.86, bottom=0.17, left=0.1, right=0.97)
for runs, color, name in ((free, BLUE, "no competing load"),
                          (load, ORANGE, "with a CPU-burning thread (prio 20)")):
    vals = series(runs, "inferences_completed")
    for b, v in zip(budgets, vals):
        ax.plot([b] * len(v), v, "o", color=color, markersize=5)
    ax.plot(budgets, [sum(v) / len(v) for v in vals], "-", color=color, linewidth=2, label=name)
ax.set_xticks(budgets)
ax.set_ylim(-0.3, 9.5)
ax.set_xlabel("sporadic budget per 100 ms period (ms)", color=MUTED, fontsize=9)
ax.set_ylabel("inferences completed in 15 s", color=MUTED, fontsize=9)
ax.legend(frameon=False, fontsize=9, labelcolor=INK, loc="center right")
style(ax)
finish(fig, "sporadic_budget_vs_throughput.png",
       "Under CPU contention the budget limits inference throughput")
print("wrote figures to", OUT)
