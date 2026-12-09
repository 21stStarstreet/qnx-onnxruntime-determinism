#!/usr/bin/env bash
# Run the five interference scenarios N times on the QNX guest and save the output.
# Usage: scripts/run-scenarios.sh [repetitions=3]      (SECS=15 by default)
# Needs the guest up and the demo deployed (scripts/qnx-qemu.sh deploy ...).
set -euo pipefail
REPS="${1:-3}"
SECS="${SECS:-15}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
out="$here/../results/rt_scenarios_$(date +%Y%m%d_%H%M%S).txt"
mkdir -p "$here/../results"
M="model=squeezenet1.1-7.onnx input=input.bin seconds=$SECS"

scenarios=(
  "1 baseline (no inference)|infer=off crit_cpu=0 seconds=$SECS"
  "2 inference prio 70 above critical 60, same CPU|infer=on policy=fifo infer_prio=70 crit_prio=60 crit_cpu=0 infer_cpu=0 $M"
  "3 inference prio 50 below critical 60, same CPU|infer=on policy=fifo infer_prio=50 crit_prio=60 crit_cpu=0 infer_cpu=0 $M"
  "4 inference prio 70 sporadic budget 20ms per 100ms, same CPU|infer=on policy=sporadic infer_prio=70 budget_ms=20 period_ms=100 low_prio=5 crit_prio=60 crit_cpu=0 infer_cpu=0 $M"
  "5 inference prio 70 on CPU 1, critical on CPU 0|infer=on policy=fifo infer_prio=70 crit_prio=60 crit_cpu=0 infer_cpu=1 $M"
)

{
  echo "# QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ), repetitions=$REPS, seconds=$SECS"
  for rep in $(seq 1 "$REPS"); do
    for sc in "${scenarios[@]}"; do
      label="${sc%%|*}"; args="${sc#*|}"
      echo "== $label (rep $rep)"
      "$q" ssh "cd /tmp/ort; LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo $args" 2>&1 | grep -v 'cpuid_info warning' || true
    done
  done
} | tee "$out"
echo "saved to $out"
