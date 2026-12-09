#!/usr/bin/env bash
# Does memory locking remove the rare multi-millisecond wake-ups of the critical thread when inference
# runs below it on the same CPU (scenario 3)? Runs baseline and scenario 3, each with memlock=off and
# memlock=on, alternating so that slow drifts of the emulator affect both settings alike.
# Usage: scripts/run-memlock-test.sh [repetitions=10]      (SECS=15)
# Needs the guest up and the demo (with the memlock option), model and input deployed.
set -euo pipefail
REPS="${1:-10}"
SECS="${SECS:-15}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
# shellcheck source=common.sh
source "$here/common.sh"
out="$here/../results/rt_memlock_$(date +%Y%m%d_%H%M%S).txt"
mkdir -p "$here/../results"
M="model=squeezenet1.1-7.onnx input=input.bin seconds=$SECS"

{
  echo "# QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ), repetitions=$REPS, seconds=$SECS"
  guest_evidence
  for rep in $(seq 1 "$REPS"); do
    for ml in off on; do
      echo "== baseline memlock=$ml (rep $rep)"
      run_case infer=off crit_cpu=0 seconds=$SECS memlock=$ml
      echo "== inference prio 50 below critical 60, same CPU, memlock=$ml (rep $rep)"
      run_case infer=on policy=fifo infer_prio=50 crit_prio=60 crit_cpu=0 infer_cpu=0 memlock=$ml $M
    done
  done
} | tee "$out"
echo "saved to $out"
