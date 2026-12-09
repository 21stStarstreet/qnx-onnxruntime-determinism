#!/usr/bin/env bash
# Sporadic budget sweep WITH a CPU-burning background thread (priority 20) on the same CPU.
# After the budget is used up the inference thread drops to low_prio=5, below the burner, so the
# budget should now limit inference throughput; bg_iterations shows how much CPU the burner got.
# Usage: scripts/run-sporadic-load-sweep.sh [repetitions=3]   (SECS=15, PERIOD_MS=100, BUDGETS="5 10 20 40")
# Needs the guest up and the rebuilt demo deployed.
set -euo pipefail
REPS="${1:-3}"
SECS="${SECS:-15}"
PERIOD_MS="${PERIOD_MS:-100}"
BUDGETS="${BUDGETS:-5 10 20 40}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
out="$here/../results/rt_sporadic_load_sweep_$(date +%Y%m%d_%H%M%S).txt"
mkdir -p "$here/../results"
M="model=squeezenet1.1-7.onnx input=input.bin seconds=$SECS"

{
  echo "# QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ), repetitions=$REPS, seconds=$SECS, period_ms=$PERIOD_MS, bg_prio=20 on CPU 0"
  for rep in $(seq 1 "$REPS"); do
    for b in $BUDGETS; do
      echo "== sporadic budget ${b}ms per ${PERIOD_MS}ms + background burner prio 20, same CPU (rep $rep)"
      "$q" ssh "cd /tmp/ort; LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo infer=on policy=sporadic infer_prio=70 budget_ms=$b period_ms=$PERIOD_MS low_prio=5 crit_prio=60 crit_cpu=0 infer_cpu=0 bg_prio=20 bg_cpu=0 $M" 2>&1 | grep -v 'cpuid_info warning' || true
    done
  done
} | tee "$out"
echo "saved to $out"
