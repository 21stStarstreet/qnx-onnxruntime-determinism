#!/bin/sh
# Runs on the QNX guest. For each test program given, runs every test suite in its own process, so that a crash
# (for example an illegal instruction) loses only that suite. Started in the background by
# `scripts/run-ort-tests.sh suites ...` on the host.
# Usage: run-suites.sh PROGRAM...
# Output per program in /tmp/ort/tests/suites_PROGRAM/: suites.txt, one .log and .xml per suite, and summary.txt
# with one line per suite: "<suite> exit=<code> ok=<passed tests> failed=<failed tests>", then "finished".
# Crashing suites make QNX's dumper write a core file of the test program to /var/dumper (/data/var/dumper on the
# QEMU image). Each is about as large as the program (tens of MB) and they filled the 512 MB /data partition in an
# earlier run, so the core file is deleted after every suite; the crash itself is recorded in the suite's log.
cd /tmp/ort/tests || exit 1
LD_LIBRARY_PATH=/tmp/ort/lib:/tmp/ort/tests
export LD_LIBRARY_PATH
for prog in "$@"; do
  d="/tmp/ort/tests/suites_$prog"
  rm -rf "$d"
  mkdir -p "$d"
  : > "$d/summary.txt"
  # suite lines of --gtest_list_tests end with a dot and are not indented
  "./$prog" --gtest_list_tests 2>/dev/null | grep -v '^ ' | grep '\.$' | sed 's/\.$//' > "$d/suites.txt"
  while read -r s; do
    f=$(echo "$s" | tr '/' '_')
    "./$prog" "--gtest_filter=$s.*" "--gtest_output=xml:$d/$f.xml" > "$d/$f.log" 2>&1 < /dev/null
    c=$?
    rm -f "/var/dumper/$prog.core"
    ok=$(grep -c '^\[       OK \]' "$d/$f.log")
    fail=$(grep -c '^\[  FAILED  \] .*(' "$d/$f.log")
    echo "$s exit=$c ok=$ok failed=$fail" >> "$d/summary.txt"
  done < "$d/suites.txt"
  echo "finished" >> "$d/summary.txt"
done
