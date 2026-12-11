#!/usr/bin/env bash
# Helper for running a QNX 8.0 aarch64le image in QEMU on a Linux / WSL2 Ubuntu 22.04 host.
#
# Verified flow (QNX SDP 8.0, mkqnximage, QEMU user-mode TCG, bridged br0):
#   1. build   - generate the image once (needs the experimental packages
#                com.qnx.qnx800.target.qemuvirt and com.qnx.qnx800.target.driver.virtio)
#   2. run     - boot the image (serial console; Ctrl+A then x to quit)
#   3. dhcp    - in a second terminal, after the guest has started: start a DHCP-only dnsmasq on br0
#                (mkqnximage's own dnsmasq could not start on our WSL2 host, so the guest otherwise gets
#                no IP address)
#   4. ip      - print the guest IP
#      (QNX_QEMU_CPU=<model> runs the same machine with another QEMU CPU model, e.g. max)
#   5. ssh     - open a root shell on the guest, or run the given command there
#
# Host packages: qemu-system-arm bridge-utils net-tools dnsmasq
#   (dnsmasq's own systemd service may fail to start because port 53 is taken;
#    that is harmless because we start a DHCP-only instance with --port=0.)
#
#   deploy FILE... - copy the ONNX Runtime libraries (once) and the given files to /tmp/ort on the guest
#
# Usage: scripts/qnx-qemu.sh {build|dhcp|run|ip|ssh|deploy|stop}
set -euo pipefail

CALLER_PWD="$PWD"
QNX_SDP="${QNX_SDP:-$HOME/qnx800}"
IMG_DIR="${QNX_IMG_DIR:-$HOME/qnximg-a64b}"
SSH_KEY="${QNX_SSH_KEY:-$HOME/.ssh/id_ed25519}"
BRIDGE="${QNX_BRIDGE:-br0}"
DHCP_RANGE="${QNX_DHCP_RANGE:-172.31.1.100,172.31.1.150,12h}"
# mkqnximage default is 60 MB, too small for ONNX Runtime (~70 MB of libraries) + model.
DATA_SIZE_MB="${QNX_DATA_SIZE_MB:-512}"

# shellcheck disable=SC1091
source "$QNX_SDP/qnxsdp-env.sh" >/dev/null
mkdir -p "$IMG_DIR"
cd "$IMG_DIR"

guest_ip() {
  mkqnximage --getip | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1
}

case "${1:-}" in
  build)
    # Use $HOME, not ~, in --ssh-ident: bash does not expand ~ after '='.
    mkqnximage --type=qemu --arch=aarch64le --ssh-ident="$SSH_KEY.pub" \
      --data-size="$DATA_SIZE_MB" --build
    ;;
  dhcp)
    if pgrep -f "dnsmasq.*--interface=$BRIDGE" >/dev/null; then
      echo "dnsmasq already serving DHCP on $BRIDGE"
    else
      sudo dnsmasq --conf-file=/dev/null --port=0 --interface="$BRIDGE" \
        --bind-interfaces --dhcp-range="$DHCP_RANGE" --pid-file=/tmp/dnsmasq-br0.pid
      echo "started DHCP on $BRIDGE ($DHCP_RANGE)"
    fi
    ;;
  run)
    if [ -n "${QNX_QEMU_CPU:-}" ]; then
      # Same command line as `mkqnximage --run` uses on our machine (read from ps), with another CPU model.
      # Used to check CPU-feature-dependent behaviour, e.g. QNX_QEMU_CPU=max offers FP16 arithmetic.
      exec qemu-system-aarch64 -machine virt-4.2 -cpu "$QNX_QEMU_CPU" -smp 2 -m 1G \
        -drive file=output/disk-qemu.vmdk,if=none,id=drv0 -device virtio-blk-device,drive=drv0 \
        -netdev bridge,br="$BRIDGE",id=net0 -device virtio-net-device,netdev=net0,mac=52:54:00:ec:5d:03 \
        -pidfile output/qemu.pid -nographic -kernel output/ifs.bin -serial mon:stdio \
        -object rng-random,filename=/dev/urandom,id=rng0 -device virtio-rng-device,rng=rng0
    fi
    mkqnximage --run
    ;;
  ip)
    guest_ip
    ;;
  ssh)
    shift
    ip="$(guest_ip)"
    [ -n "$ip" ] || { echo "no guest IP found (is the VM up and is DHCP running?)" >&2; exit 1; }
    exec ssh -i "$SSH_KEY" "root@$ip" "$@"
    ;;
  deploy)
    shift
    ip="$(guest_ip)"
    [ -n "$ip" ] || { echo "no guest IP found" >&2; exit 1; }
    dest=/tmp/ort
    ssh -i "$SSH_KEY" "root@$ip" "mkdir -p $dest/lib"
    if ! ssh -i "$SSH_KEY" "root@$ip" "test -e $dest/lib/libonnxruntime.so"; then
      echo "copying ONNX Runtime libraries to the guest..."
      tar -C "$QNX_TARGET/aarch64le/usr/local/lib" -cf - . | ssh -i "$SSH_KEY" "root@$ip" "tar -C $dest/lib -xf -"
    fi
    files=()
    for f in "$@"; do files+=("$(cd "$CALLER_PWD" && realpath "$f")"); done
    [ ${#files[@]} -eq 0 ] || scp -i "$SSH_KEY" "${files[@]}" "root@$ip:$dest/"
    echo "deployed to $dest on $ip"
    ;;
  stop)
    mkqnximage --stop
    ;;
  *)
    echo "usage: $0 {build|dhcp|run|ip|ssh|deploy|stop}" >&2
    exit 2
    ;;
esac
