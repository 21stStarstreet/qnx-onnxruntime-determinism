#!/usr/bin/env bash
# Capture a QNX kernel event trace while rt_interference_demo runs the sporadic scenario, then
# decode it on the host and analyse it.
# Usage: scripts/run-kernel-trace.sh            (BUDGET_MS=20 PERIOD_MS=100 SECS=5 TRACE_SECS=2)
# Needs the guest up, the demo, model and input deployed, and traceprinter from the QNX SDP on the host.
set -euo pipefail
BUDGET_MS="${BUDGET_MS:-20}"
PERIOD_MS="${PERIOD_MS:-100}"
SECS="${SECS:-5}"
TRACE_SECS="${TRACE_SECS:-2}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
# shellcheck disable=SC1091
source "${QNX_SDP:-$HOME/qnx800}/qnxsdp-env.sh" >/dev/null
stamp="$(date +%Y%m%d_%H%M%S)"
out="$here/../results/kernel_trace_sporadic_$stamp"
mkdir -p "$here/../results" "$here/../build"

# tracelogger starts 1 s after the demo (while ONNX Runtime loads the model) and logs TRACE_SECS
# seconds of wide events, without kernel-call (-F1) and interrupt (-F2) events to keep the file small.
"$q" ssh "cd /tmp/ort; rm -f trace.kev; (sleep 1; tracelogger -w -F1 -F2 -s $TRACE_SECS -f /tmp/ort/trace.kev) & \
  LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo infer=on policy=sporadic infer_prio=70 \
  budget_ms=$BUDGET_MS period_ms=$PERIOD_MS low_prio=5 crit_prio=60 crit_cpu=0 infer_cpu=0 \
  model=squeezenet1.1-7.onnx input=input.bin seconds=$SECS; wait" 2>&1 | grep -v 'cpuid_info warning' | tee "$out.demo.txt"
"$q" ssh "cat /tmp/ort/trace.kev" > "$here/../build/trace_$stamp.kev"
traceprinter -f "$here/../build/trace_$stamp.kev" > "$out.txt"
python3 "$here/../tools/analyze_trace.py" "$out.txt" --plot "$here/../build/kernel_trace_$stamp.png" | tee "$out.analysis.txt"
echo "trace text: $out.txt"
