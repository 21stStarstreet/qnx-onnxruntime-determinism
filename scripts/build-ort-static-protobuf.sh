#!/usr/bin/env bash
# Rebuild ONNX Runtime with protobuf linked statically, to test a fix for
# https://github.com/qnx-ports/build-files/issues/369 (onnxruntime_ep_graph_test aborts with
# "File already exists in database: onnx/onnx-ml.proto" because the port uses a shared libprotobuf).
#
# The cmake arguments are the ones the qnx-ports Makefiles use (taken from `make -n` on our machine; see
# docs/ort-unit-tests.md), with these changes only:
#   protobuf: BUILD_SHARED_LIBS=OFF, CMAKE_POSITION_INDEPENDENT_CODE=ON (needed to link it into libonnxruntime.so),
#             protobuf_BUILD_TESTS=OFF and protobuf_BUILD_PROTOC_BINARIES=OFF (not needed here), installed into a
#             separate staging directory instead of $QNX_TARGET;
#   ONNX Runtime: separate build and install directories, Protobuf_DIR pointing at the static protobuf.
# Nothing in $QNX_TARGET and nothing in the existing build directories is changed.
#
# Usage: scripts/build-ort-static-protobuf.sh protobuf|ort|check|deploy|test     (JOBS=4, WS=~/qnx_workspace)
#   deploy and test need the QEMU guest running (scripts/qnx-qemu.sh run); they use /tmp/ort/sp on the guest
#   and leave the original build in /tmp/ort/lib and /tmp/ort/tests untouched.
set -euo pipefail
WS="${WS:-$HOME/qnx_workspace}"
JOBS="${JOBS:-4}"
# shellcheck disable=SC1091
source "${QNX_SDP:-$HOME/qnx800}/qnxsdp-env.sh" >/dev/null
export PATH="$HOME/.local/bin:$PATH"   # CMake >= 3.28 from pip, as for the original build
BF="$WS/build-files"
PB_SRC="$WS/protobuf"
ORT_SRC="$WS/onnxruntime"
STAGE="$WS/static-protobuf-stage"
PB_BUILD="$WS/static-protobuf-build"
ORT_BUILD="$WS/ort-build-static-protobuf"
ORT_INSTALL="$WS/ort-static-protobuf-install"
T="$QNX_TARGET"

case "${1:-}" in
  protobuf)
    mkdir -p "$PB_BUILD"
    cd "$PB_BUILD"
    cmake -DCMAKE_TOOLCHAIN_FILE="$BF/ports/protobuf/qnx.nto.toolchain.cmake" \
      -DCMAKE_SYSTEM_PROCESSOR=aarch64le \
      -DCMAKE_CXX_COMPILER_TARGET=gcc_ntoaarch64le_cxx -DCMAKE_C_COMPILER_TARGET=gcc_ntoaarch64le \
      -DCMAKE_INSTALL_PREFIX="$STAGE" \
      -DCMAKE_INSTALL_LIBDIR="aarch64le/usr/local/lib" -DCMAKE_INSTALL_BINDIR="aarch64le/usr/local/bin" \
      -DCMAKE_INSTALL_INCLUDEDIR="usr/local/include" \
      -DCMAKE_MODULE_PATH="$T//usr/local/lib/cmake;//usr/local/lib/cmake" \
      -DCMAKE_FIND_ROOT_PATH="$T;$T/;/" \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_C_FLAGS=" -D_XOPEN_SOURCE=700 -D_QNX_SOURCE -I//usr/local/include" \
      -DCMAKE_CXX_FLAGS=" -D_XOPEN_SOURCE=700 -D_QNX_SOURCE -I//usr/local/include -isystem $T/usr/include/c++/v1" \
      -DEXTRA_CMAKE_ASM_FLAGS="  -I. -I$BF/ports/protobuf/nto-aarch64-le -I$BF/ports/protobuf -I$T/usr/include  " \
      -DEXTRA_CMAKE_LINKER_FLAGS="" \
      -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -Dprotobuf_USE_EXTERNAL_GTEST=OFF -Dprotobuf_INSTALL=ON -Dprotobuf_ABSOLUTE_TEST_PLUGIN_PATH=OFF \
      -Dprotobuf_BUILD_TESTS=OFF -Dprotobuf_BUILD_PROTOC_BINARIES=OFF \
      -DZLIB_INCLUDE_DIR="$T/usr/include" -DZLIB_LIBRARY="$T/aarch64le/usr/lib/libz.so" \
      -DWITH_PROTOC="$BF/ports/protobuf/host_protoc/protoc" -Dprotobuf_BUILD_LIBUPB=OFF \
      "$PB_SRC"
    cmake --build . -j "$JOBS"
    cmake --build . --target install -j "$JOBS"
    ls -l "$STAGE/aarch64le/usr/local/lib/" | grep -i proto
    ls "$STAGE/aarch64le/usr/local/lib/cmake/protobuf/"
    ;;
  ort)
    pbdir="$STAGE/aarch64le/usr/local/lib/cmake/protobuf"
    [ -f "$pbdir/protobuf-config.cmake" ] || { echo "static protobuf not found in $pbdir; run 'protobuf' first" >&2; exit 1; }
    # Reuse the dependency sources that the original port build already downloaded (and patched), so this
    # build does not download anything from GitHub. ORIG_DEPS can point at that _deps directory explicitly.
    if [ -z "${ORIG_DEPS:-}" ]; then
      onnx_src=$(find "$BF/ports/onnxruntime" -maxdepth 6 -type d -name onnx-src -path '*/_deps/*' \
                   -not -path "$ORT_BUILD/*" 2>/dev/null | head -1)
      ORIG_DEPS=$(dirname "${onnx_src:-/nonexistent/x}")
    fi
    [ -d "$ORIG_DEPS" ] || { echo "original _deps directory not found; set ORIG_DEPS=/path/to/_deps" >&2; exit 1; }
    echo "reusing dependency sources from $ORIG_DEPS:"
    DEP_ARGS=()
    for d in "$ORIG_DEPS"/*-src; do
      [ -d "$d" ] || continue
      name=$(basename "$d" -src)
      [ "$name" = protoc_binary ] && continue   # host protoc already present in this build
      DEP_ARGS+=("-DFETCHCONTENT_SOURCE_DIR_${name^^}=$d")
      echo "  $name"
    done
    I="-I. -I$BF/ports/onnxruntime/nto-aarch64-le -I$BF/ports/onnxruntime -I$T/usr/include   -I$T/aarch64le/usr/local/include -I$T/aarch64le/usr/local/include -I$T/usr/local/include -I$T/usr/local/include -isystem $T/usr/include/c++/v1/ -D_QNX_SOURCE"
    mkdir -p "$ORT_BUILD"
    cd "$ORT_BUILD"
    cmake -DCMAKE_TOOLCHAIN_FILE="$BF/ports/onnxruntime/qnx.nto.toolchain.cmake" \
      -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
      -DCMAKE_EXE_LINKER_FLAGS="-Wl,--build-id=md5" \
      -DCMAKE_C_FLAGS="   $I" -DCMAKE_CXX_FLAGS="-DNDEBUG   $I" \
      -DCMAKE_CXX_COMPILER_TARGET=gcc_ntoaarch64le -DCMAKE_C_COMPILER_TARGET=gcc_ntoaarch64le \
      -DCMAKE_ASM_COMPILER_TARGET=gcc_ntoaarch64le \
      -DCMAKE_INSTALL_PREFIX="$ORT_INSTALL" \
      -DCMAKE_INSTALL_LIBDIR="aarch64le/usr/local/lib" -DCMAKE_INSTALL_BINDIR="aarch64le/usr/local/bin" \
      -DCMAKE_INSTALL_INCLUDEDIR="usr/local/include" \
      -DCMAKE_MODULE_PATH="$T/aarch64le/usr/local/lib/cmake;$T/aarch64le/usr/local/lib/cmake" \
      -DCMAKE_FIND_ROOT_PATH="$STAGE/aarch64le;$STAGE;$T;$T/aarch64le;$T/aarch64le" \
      -DProtobuf_DIR="$pbdir" -Dprotobuf_DIR="$pbdir" \
      -DCMAKE_BUILD_TYPE=Release -DPatch_EXECUTABLE="/usr/bin/patch" -DCMAKE_UNAME="/usr/bin/uname" \
      -Donnxruntime_BUILD_SHARED_LIB=ON -Donnxruntime_ENABLE_PYTHON=OFF -Donnxruntime_USE_FULL_PROTOBUF=ON \
      -Donnxruntime_ENABLE_CPUINFO=OFF -Donnxruntime_DISABLE_RTTI=OFF \
      "${DEP_ARGS[@]}" \
      "$ORT_SRC/cmake" 2>&1 | tee cmake-configure.log
    grep -i "protobuf" cmake-configure.log | head -5
    set +e
    cmake --build . -j "$JOBS" > build.log 2>&1
    rc=$?
    set -e
    grep -E "error:|Error [0-9]" build.log | head -20 || true
    tail -3 build.log
    echo "build exit code: $rc (full log: $ORT_BUILD/build.log)"
    exit "$rc"
    ;;
  check)
    cd "$ORT_BUILD"
    for f in libonnxruntime.so onnxruntime_ep_graph_test onnxruntime_shared_lib_test; do
      echo "== $f"
      ls -l "$f"
      echo "   needs libprotobuf.so: $(ntoaarch64-readelf -d "$f" | grep -c 'libprotobuf' || true)"
    done
    ;;
  deploy)
    # Copy the rebuilt library and the two test programs to their own guest directory. The original build in
    # /tmp/ort/lib and /tmp/ort/tests stays as it is; testdata is shared through a symbolic link.
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    q="$here/qnx-qemu.sh"
    cd "$ORT_BUILD"
    files="onnxruntime_ep_graph_test onnxruntime_shared_lib_test $(ls ./*.so ./*.so.* 2>/dev/null | sed 's#^\./##' | tr '\n' ' ')"
    echo "copying to /tmp/ort/sp: $files"
    du -ch $files | tail -1
    "$q" ssh "df -k /data; mkdir -p /tmp/ort/sp && ln -sf /tmp/ort/tests/testdata /tmp/ort/sp/testdata"
    # shellcheck disable=SC2086
    tar -cf - $files | "$q" ssh "cd /tmp/ort/sp && tar -xf -"
    "$q" ssh "ls -l /tmp/ort/sp; df -k /data"
    ;;
  test)
    # Run the two test programs against the statically linked protobuf build, plus the original
    # onnxruntime_ep_graph_test once more as a control, and save everything under results/.
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    q="$here/qnx-qemu.sh"
    # shellcheck source=common.sh
    source "$here/common.sh"
    out="$here/../results/ort_static_protobuf_$(date +%Y%m%d_%H%M%S).txt"
    NEW="ulimit -c 0 2>/dev/null; cd /tmp/ort/sp; export LD_LIBRARY_PATH=/tmp/ort/sp:/tmp/ort/lib;"
    OLD="ulimit -c 0 2>/dev/null; cd /tmp/ort/tests; export LD_LIBRARY_PATH=/tmp/ort/lib:/tmp/ort/tests;"
    {
      echo "# ONNX Runtime rebuilt with a static, position-independent protobuf (qnx-ports/build-files#369),"
      echo "# QNX 8.0 aarch64le in QEMU (TCG), $(date -u +%FT%TZ)"
      guest_evidence
      echo "# host: libprotobuf.so entries in the dynamic section (0 = protobuf linked statically)"
      for f in libonnxruntime.so onnxruntime_ep_graph_test onnxruntime_shared_lib_test; do
        echo "#   $f: $(ntoaarch64-readelf -d "$ORT_BUILD/$f" | grep -c libprotobuf || true)"
      done
      "$q" ssh "cksum /tmp/ort/sp/libonnxruntime.so* /tmp/ort/lib/libonnxruntime.so* 2>/dev/null" || true
      echo "== control: original onnxruntime_ep_graph_test (shared protobuf)"
      "$q" ssh "$OLD ./onnxruntime_ep_graph_test > /tmp/ort/sp/control.out 2>&1 < /dev/null; c=\$?; \
        rm -f /var/dumper/onnxruntime_ep_graph_test.core; tail -5 /tmp/ort/sp/control.out; echo \"exit code: \$c\"" 2>&1 || true
      for t in onnxruntime_ep_graph_test onnxruntime_shared_lib_test; do
        echo "== static protobuf: $t"
        "$q" ssh "$NEW ./$t --gtest_output=xml:$t.xml > $t.out 2>&1 < /dev/null; c=\$?; \
          rm -f /var/dumper/$t.core; grep -E '^\[  (FAILED|PASSED)  \]|^\[==========\]|already exists|Memory fault|Abort' $t.out | tail -20; \
          echo \"exit code: \$c\"" 2>&1 | grep -v 'cpuid_info warning' || true
      done
    } | tee "$out"
    echo "saved to $out"
    ;;
  *)
    sed -n '2,17p' "$0"; exit 1 ;;
esac
