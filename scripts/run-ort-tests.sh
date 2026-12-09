#!/usr/bin/env bash
# Run ONNX Runtime's own unit tests (built by the qnx-ports port) on the QNX 8.0 QEMU guest.
#
# Usage:
#   scripts/run-ort-tests.sh deploy   copy the test programs, test libraries and testdata to /tmp/ort/tests
#   scripts/run-ort-tests.sh small    run the smaller test programs one after another (foreground)
#   scripts/run-ort-tests.sh all      start onnxruntime_test_all in the background on the guest
#   scripts/run-ort-tests.sh status   show whether onnxruntime_test_all is still running and the end of its log
#   scripts/run-ort-tests.sh fetch    copy the logs and XML reports into results/
#
# ORT_BUILD: the port's build directory (default: ~/qnx_workspace/build-files/ports/onnxruntime/nto-aarch64-le/build)
# The ONNX Runtime libraries must already be in /tmp/ort/lib (scripts/qnx-qemu.sh deploy does that).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
# shellcheck source=common.sh
source "$here/common.sh"
ORT_BUILD="${ORT_BUILD:-$HOME/qnx_workspace/build-files/ports/onnxruntime/nto-aarch64-le/build}"
T=/tmp/ort/tests
ENV="cd $T; export LD_LIBRARY_PATH=/tmp/ort/lib:$T;"
SMALL="onnxruntime_shared_lib_test onnxruntime_global_thread_pools_test onnxruntime_logging_apis_test \
onnxruntime_customopregistration_test onnxruntime_mlas_test onnxruntime_ep_graph_test"

case "${1:-}" in
  deploy)
    cd "$ORT_BUILD"
    files="onnxruntime_test_all $SMALL $(ls ./*.so 2>/dev/null | sed 's#^\./##' | tr '\n' ' ')"
    echo "copying to $T: $files testdata"
    "$q" ssh "mkdir -p $T"
    # shellcheck disable=SC2086
    tar -cf - $files testdata | "$q" ssh "cd $T && tar -xf -"
    "$q" ssh "du -sk $T; df -k /data"
    ;;
  small)
    out="$here/../results/ort_tests_small_$(date +%Y%m%d_%H%M%S).txt"
    {
      echo "# ONNX Runtime unit tests (small programs) on QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ)"
      guest_evidence
      for t in $SMALL; do
        echo "== $t"
        start=$(date +%s)
        "$q" ssh "$ENV ./$t --gtest_output=xml:$t.xml 2>&1; echo \"exit code: \$?\"" 2>&1 \
          | grep -v 'cpuid_info warning' || true
        echo "(host wall time: $(( $(date +%s) - start )) s)"
      done
    } | tee "$out"
    echo "saved to $out"
    ;;
  all)
    "$q" ssh "$ENV rm -f test_all.log test_all.xml; \
      nohup ./onnxruntime_test_all --gtest_output=xml:test_all.xml > test_all.log 2>&1 < /dev/null & \
      sleep 2; echo started; pidin -p onnxruntime_test_all 2>/dev/null | head -3"
    ;;
  status)
    "$q" ssh "pidin -p onnxruntime_test_all 2>/dev/null | head -3; echo ---; \
      grep -c '^\[       OK \]' $T/test_all.log; grep -c '^\[  FAILED  \]' $T/test_all.log; tail -5 $T/test_all.log"
    ;;
  fetch)
    stamp="$(date +%Y%m%d_%H%M%S)"
    dst="$here/../results/ort_tests_$stamp"
    mkdir -p "$dst"
    "$q" ssh "cd $T; tar -cf - *.xml test_all.log 2>/dev/null" | tar -xf - -C "$dst"
    { echo "# fetched $(date -u +%FT%TZ) from the QNX 8.0 QEMU guest"; guest_evidence; } > "$dst/guest.txt"
    ls -l "$dst"
    ;;
  *)
    sed -n '2,12p' "$0"; exit 1 ;;
esac
