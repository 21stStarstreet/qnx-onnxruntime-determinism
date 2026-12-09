#!/usr/bin/env bash
# Sweep the SCHED_SPORADIC budget of the inference thread (same CPU as the critical thread,
# inference prio 70 above critical 60) and record worst-case wake-up lateness vs. inferences completed.
# Usage: scripts/run-sporadic-sweep.sh [repetitions=3]      (SECS=15, PERIOD_MS=100, BUDGETS="5 10 20 40")
# Needs the guest up and the demo deployed (scripts/qnx-qemu.sh deploy ...).
set -euo pipefail
REPS="${1:-3}"
SECS="${SECS:-15}"
PERIOD_MS="${PERIOD_MS:-100}"
BUDGETS="${BUDGETS:-5 10 20 40}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
out="$here/../results/rt_sporadic_sweep_$(date +%Y%m%d_%H%M%S).txt"
mkdir -p "$here/../results"
M="model=squeezenet1.1-7.onnx input=input.bin seconds=$SECS"

{
  echo "# QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ), repetitions=$REPS, seconds=$SECS, period_ms=$PERIOD_MS"
  for rep in $(seq 1 "$REPS"); do
    for b in $BUDGETS; do
      echo "== sporadic budget ${b}ms per ${PERIOD_MS}ms, inference prio 70, same CPU (rep $rep)"
      "$q" ssh "cd /tmp/ort; LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo infer=on policy=sporadic infer_prio=70 budget_ms=$b period_ms=$PERIOD_MS low_prio=5 crit_prio=60 crit_cpu=0 infer_cpu=0 $M" 2>&1 | grep -v 'cpuid_info warning' || true
    done
  done
} | tee "$out"
echo "saved to $out"
