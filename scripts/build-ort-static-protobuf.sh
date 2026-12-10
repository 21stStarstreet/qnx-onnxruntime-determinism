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
# Usage: scripts/build-ort-static-protobuf.sh protobuf|ort|check     (JOBS=4, WS=~/qnx_workspace)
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
  *)
    sed -n '2,15p' "$0"; exit 1 ;;
esac
