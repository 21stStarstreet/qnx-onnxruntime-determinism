#!/usr/bin/env bash
# Try to catch one of the rare multi-millisecond wake-ups of scenario 3 (inference at priority 50 below the critical
# thread at 60, same CPU; see docs/results-memlock.md) inside a QNX kernel trace.
#
# Each attempt runs the scenario for SECS seconds with tracelogger recording the whole measurement (wide events,
# kernel calls filtered out with -F1, interrupts kept). tracelogger runs in continuous mode (-c) with more kernel and
# dynamic buffers (-k 32 -b 256): in its default iterations mode it stops after 32 buffers, and an earlier 17 s
# attempt lost most of its events that way (CONTROL DROPPED in the trace). If the demo reports a maximum lateness above THRESHOLD_US, the
# trace is decoded with traceprinter, analysed with tools/analyze_outlier_trace.py and kept in results/; otherwise it is
# deleted and the next attempt starts. The rate seen so far is about one such run in six.
#
# Usage: scripts/run-outlier-trace.sh [max_attempts=10]      (SECS=15 THRESHOLD_US=2500)
# Needs the guest up, the demo, model and input deployed, and traceprinter from the QNX SDP on the host.
set -euo pipefail
ATTEMPTS="${1:-10}"
SECS="${SECS:-15}"
THRESHOLD_US="${THRESHOLD_US:-2500}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
# shellcheck source=common.sh
source "$here/common.sh"
# shellcheck disable=SC1091
source "${QNX_SDP:-$HOME/qnx800}/qnxsdp-env.sh" >/dev/null
res="$here/../results"
mkdir -p "$res" "$here/../build"
TRACE_SECS=$((SECS + 2))

for i in $(seq 1 "$ATTEMPTS"); do
  stamp="$(date +%Y%m%d_%H%M%S)"
  echo "== attempt $i of $ATTEMPTS ($stamp)"
  # tracelogger starts 1 s after the demo (ONNX Runtime is still loading the model) and runs past the end of the
  # measurement; the demo's output tells us whether this run had a late wake-up.
  out="$("$q" ssh "cd /tmp/ort; rm -f outlier.kev; (sleep 1; tracelogger -c -k 32 -b 256 -w -F1 -s $TRACE_SECS -f /tmp/ort/outlier.kev) & \
    LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo infer=on policy=fifo infer_prio=50 crit_prio=60 \
    crit_cpu=0 infer_cpu=0 model=squeezenet1.1-7.onnx input=input.bin seconds=$SECS; wait" 2>&1 \
    | grep -v 'cpuid_info warning' || true)"
  echo "$out"
  max_us="$(sed -n 's/.* max \([0-9.]*\).*/\1/p' <<<"$out" | tail -1)"
  if [ -z "$max_us" ]; then
    echo "ERROR: no result from the demo" >&2
    exit 1
  fi
  if awk -v m="$max_us" -v t="$THRESHOLD_US" 'BEGIN { exit !(m > t) }'; then
    base="$res/outlier_trace_$stamp"
    echo "max lateness $max_us us > $THRESHOLD_US us: keeping the trace"
    { echo "# scenario 3 with kernel trace, attempt $i, $(date -u +%FT%TZ)"; guest_evidence; echo "$out"; } > "$base.demo.txt"
    "$q" ssh "cat /tmp/ort/outlier.kev" > "$here/../build/outlier_$stamp.kev"
    "$q" ssh "rm -f /tmp/ort/outlier.kev /var/dumper/*.core"
    traceprinter -f "$here/../build/outlier_$stamp.kev" > "$base.txt"
    python3 "$here/../tools/analyze_outlier_trace.py" "$base.txt" | tee "$base.analysis.txt"
    echo "kept: $base.demo.txt, $base.txt, $base.analysis.txt"
    exit 0
  fi
  echo "max lateness $max_us us: no late wake-up this time, trace deleted"
  "$q" ssh "rm -f /tmp/ort/outlier.kev"
done
echo "no late wake-up above $THRESHOLD_US us in $ATTEMPTS attempts"
