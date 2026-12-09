# Shared helpers for the run-*.sh experiment drivers (sourced, not executed).
# guest_evidence: prints what the guest itself reports about the system, so every result file
#                 shows that it was produced on QNX (not only a header written on the host).
# run_case ARGS:  runs rt_interference_demo with ARGS on the guest; stops the whole script if the
#                 run produced no result line (guest down, ssh failure, crash).

guest_evidence() {
  echo "# guest: uname -a"
  "$q" ssh "uname -a" | sed 's/^/#   /'
  echo "# guest: pidin info"
  "$q" ssh "pidin info" | sed 's/^/#   /'
  echo "# guest: md5 of the demo binary"
  "$q" ssh "md5 /tmp/ort/rt_interference_demo 2>/dev/null || cksum /tmp/ort/rt_interference_demo" | sed 's/^/#   /'
}

run_case() {
  local outp
  outp="$("$q" ssh "cd /tmp/ort; LD_LIBRARY_PATH=/tmp/ort/lib ./rt_interference_demo $*" 2>&1 | grep -v 'cpuid_info warning' || true)"
  echo "$outp"
  if ! grep -qE '^(samples=|no samples)' <<<"$outp"; then
    echo "ERROR: no result from the guest for: $*" >&2
    exit 1
  fi
}
