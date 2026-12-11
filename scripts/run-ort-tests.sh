#!/usr/bin/env bash
# Run ONNX Runtime's own unit tests (built by the qnx-ports port) on the QNX 8.0 QEMU guest.
#
# Usage:
#   scripts/run-ort-tests.sh deploy   copy the test programs, test libraries and testdata to /tmp/ort/tests
#   scripts/run-ort-tests.sh small    run the smaller test programs one after another (foreground)
#   scripts/run-ort-tests.sh fp16     run each FP16 test suite of onnxruntime_mlas_test on its own (foreground)
#   scripts/run-ort-tests.sh long     in the background on the guest: onnxruntime_mlas_test without the FP16
#                                     suites, then onnxruntime_test_all (can take hours in emulation)
#   scripts/run-ort-tests.sh suites PROGRAM...
#                                     in the background on the guest: run every test suite of each PROGRAM in its
#                                     own process (scripts/guest/run-suites.sh), so one crashing suite does not stop
#                                     the rest
#   scripts/run-ort-tests.sh fp16check
#                                     run, in the foreground, every suite that crashed or failed on the Cortex-A57
#                                     because of FP16 (for the check with QNX_QEMU_CPU=max, which has FP16 arithmetic)
#   scripts/run-ort-tests.sh status   show what is still running and the end of the logs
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
FP16_SUITES="Fp16Activation NeonHGemmPackB NeonHGemmTransposedB NeonHGemmB NeonHGemmPackedB NeonHGemm \
NeonFp16Cast NeonFp16Prepack NeonFp16DequantB NeonFp16HQ4BitGemmKernel"
FP16_FILTER="-Fp16Activation.*:NeonHGemm*.*:NeonFp16*.*"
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
  fp16)
    out="$here/../results/ort_tests_mlas_fp16_$(date +%Y%m%d_%H%M%S).txt"
    {
      echo "# onnxruntime_mlas_test FP16 suites one by one, QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ)"
      guest_evidence
      for suite in $FP16_SUITES; do
        echo "== $suite"
        "$q" ssh "$ENV ./onnxruntime_mlas_test --gtest_filter='$suite.*' > fp16_run.out 2>&1; c=\$?; \
          tail -15 fp16_run.out; echo \"exit code: \$c\"" 2>&1 \
          | grep -v 'cpuid_info warning' || true
      done
    } | tee "$out"
    echo "saved to $out"
    ;;
  long)
    "$q" ssh "$ENV rm -f mlas_nofp16.log mlas_nofp16.xml test_all.log test_all.xml long.done; \
      nohup sh -c './onnxruntime_mlas_test --gtest_filter=\"$FP16_FILTER\" --gtest_output=xml:mlas_nofp16.xml \
        > mlas_nofp16.log 2>&1; echo \"mlas exit code: \$?\" >> long.done; \
        ./onnxruntime_test_all --gtest_output=xml:test_all.xml > test_all.log 2>&1; \
        echo \"test_all exit code: \$?\" >> long.done' > /dev/null 2>&1 < /dev/null & \
      sleep 3; echo started; ls -l $T/*.log"
    ;;
  suites)
    shift
    [ $# -gt 0 ] || { echo "name at least one test program, e.g. onnxruntime_mlas_test onnxruntime_test_all" >&2; exit 1; }
    "$q" ssh "cat > $T/run-suites.sh && chmod +x $T/run-suites.sh" < "$here/guest/run-suites.sh"
    "$q" ssh "nohup $T/run-suites.sh $* > $T/run-suites.out 2>&1 < /dev/null & sleep 5; \
      for p in $*; do echo \"\$p: \$(wc -l < $T/suites_\$p/suites.txt 2>/dev/null) suites listed\"; done; echo started"
    ;;
  fp16check)
    out="$here/../results/ort_tests_fp16check_$(date +%Y%m%d_%H%M%S).txt"
    {
      echo "# FP16-related suites, QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ)"
      guest_evidence
      echo "# QEMU command line on the host: $(ps -eo args | grep -m1 '[q]emu-system-aarch64' || echo unknown)"
      for spec in onnxruntime_mlas_test:Fp16Activation onnxruntime_mlas_test:NeonHGemmPackB \
          onnxruntime_mlas_test:NeonHGemmTransposedB onnxruntime_mlas_test:NeonHGemmB \
          onnxruntime_mlas_test:NeonHGemmPackedB onnxruntime_mlas_test:NeonHGemm onnxruntime_mlas_test:NeonFp16Cast \
          onnxruntime_mlas_test:NeonFp16Prepack onnxruntime_mlas_test:NeonFp16DequantB \
          onnxruntime_mlas_test:NeonFp16HQ4BitGemmKernel onnxruntime_mlas_test:Eltwise_Add \
          onnxruntime_mlas_test:Tanh onnxruntime_mlas_test:Exp onnxruntime_mlas_test:Softcap \
          onnxruntime_mlas_test:Softmax_SingleThread onnxruntime_mlas_test:Softmax_Threaded \
          onnxruntime_test_all:MatMulNBits onnxruntime_test_all:AttentionTest; do
        prog="${spec%%:*}"; suite="${spec#*:}"
        echo "== $prog $suite"
        "$q" ssh "$ENV ./$prog --gtest_filter='$suite.*' > fp16_run.out 2>&1 < /dev/null; c=\$?; \
          rm -f /var/dumper/$prog.core; grep -E '^\[(  PASSED  |  FAILED  |==========\])|Illegal|Memory fault|not supported' fp16_run.out | tail -8; \
          echo \"exit code: \$c\"" 2>&1 | grep -v 'cpuid_info warning' || true
      done
    } | tee "$out"
    echo "saved to $out"
    ;;
  status)
    "$q" ssh "cd $T; for d in suites_*; do [ -d \$d ] || continue; \
      echo \"== \$d: \$(grep -c exit= \$d/summary.txt) of \$(wc -l < \$d/suites.txt) suites done\"; \
      grep exit= \$d/summary.txt | grep -v 'exit=0 ' | tail -10; tail -1 \$d/summary.txt; done; \
      for f in mlas_nofp16.log test_all.log; do [ -f \$f ] || continue; \
      echo \"== \$f: \$(grep -c '^\[       OK \]' \$f) OK, \$(grep -c '^\[  FAILED  \]' \$f) FAILED lines\"; \
      tail -3 \$f; done; echo '== finished:'; cat long.done 2>/dev/null || echo '(still running)'"
    ;;
  fetch)
    stamp="$(date +%Y%m%d_%H%M%S)"
    dst="$here/../results/ort_tests_$stamp"
    mkdir -p "$dst"
    # only what exists: after "small" or "suites" alone there is no long.done or *.log, and tar would fail on them
    "$q" ssh "cd $T; f=; for x in *.xml *.log long.done suites_*; do [ -e \"\$x\" ] && f=\"\$f \$x\"; done; \
      [ -n \"\$f\" ] && tar -cf - \$f" | tar -xf - -C "$dst"
    { echo "# fetched $(date -u +%FT%TZ) from the QNX 8.0 QEMU guest"; guest_evidence; } > "$dst/guest.txt"
    ls -l "$dst"
    ;;
  *)
    sed -n '2,15p' "$0"; exit 1 ;;
esac
