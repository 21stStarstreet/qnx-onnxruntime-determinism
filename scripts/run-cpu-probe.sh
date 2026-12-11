#!/usr/bin/env bash
# Build src/cpu_features_probe.c, copy it to the QNX guest and run it three times: without I/O privilege, after
# ThreadCtl(_NTO_TCTL_IO) and after ThreadCtl(_NTO_TCTL_IO_PRIV). Checks the note on qnx-ports/build-files#370 that
# ID register reads from user space work on QNX only with privilege. The output is saved under results/.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
q="$here/qnx-qemu.sh"
# shellcheck source=common.sh
source "$here/common.sh"
cd "$here/.."
# qcc comes from the QNX SDP environment; load it if this shell has not
command -v qcc >/dev/null || source "${QNX_SDP:-$HOME/qnx800}/qnxsdp-env.sh" >/dev/null
mkdir -p build
qcc -Vgcc_ntoaarch64le -o build/cpu_features_probe src/cpu_features_probe.c
"$q" deploy build/cpu_features_probe
out="results/cpu_probe_$(date +%Y%m%d_%H%M%S).txt"
{
  echo "# cpu_features_probe without privilege, with _NTO_TCTL_IO and with _NTO_TCTL_IO_PRIV, QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ)"
  guest_evidence
  echo "# QEMU command line on the host: $(ps -eo args | grep -m1 '[q]emu-system-aarch64' || echo unknown)"
  echo "# guest: id"
  "$q" ssh "id" | sed 's/^/#   /'
  echo "# guest: cksum of the probe"
  "$q" ssh "cksum /tmp/ort/cpu_features_probe" | sed 's/^/#   /'
  for mode in "" io iopriv; do
    echo "== cpu_features_probe ${mode:-(no argument)}"
    "$q" ssh "ulimit -c 0 2>/dev/null; /tmp/ort/cpu_features_probe $mode; echo \"exit code: \$?\"" 2>&1 || true
  done
} | tee "$out"
echo "saved to $out"
