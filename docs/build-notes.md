# Building ONNX Runtime 1.23.2 for QNX 8.0 (aarch64le) on WSL2 Ubuntu 22.04

Notes from a real build on a laptop with ~11 GB RAM given to WSL2 (16 logical CPUs).
They follow the upstream port instructions
(`qnx-ports/build-files`, `ports/onnxruntime`, branch `qnx-v1.23.2` of `qnx-ports/onnxruntime`)
and record the places where we had to deviate from or add to them.

## Result

- `libonnxruntime.so.1.23.2` (plus `libonnxruntime_providers_shared.so`) and the
  `onnx_test_runner` binary were built and installed under
  `$QNX_TARGET/aarch64le/usr/local/{lib,bin}`; headers under
  `$QNX_TARGET/usr/local/include/onnxruntime`.
- Built only the `nto-aarch64-le` variant (the port also has `nto-x86_64-o`).
- Wall-clock time for the ONNX Runtime build itself was well under an hour with
  `JLEVEL=4`. The dependency build before it took longer.
- "Built and installed" only. Running inference on a QNX target is documented
  separately once verified.

## Steps that worked

```bash
source ~/qnx800/qnxsdp-env.sh
mkdir -p ~/qnx_workspace && cd ~/qnx_workspace
git clone https://github.com/qnx-ports/build-files.git

# Dependencies (muslflt, googletest, benchmark, abseil-cpp, re2, protobuf, flatbuffers, eigen)
./build-files/ports/onnxruntime/install_all.sh 2>&1 | tee deps2.log

git clone -b qnx-v1.23.2 https://github.com/qnx-ports/onnxruntime
(cd onnxruntime && git submodule update --init)

# Newer CMake than Ubuntu 22.04 ships (see below)
pip3 install --user "cmake==3.30.5"
export PATH="$HOME/.local/bin:$PATH"

make -C build-files/ports/onnxruntime/nto-aarch64-le install JLEVEL=4 2>&1 | tee ort-build.log
```

## Problems we hit and what fixed them

### 1. CMake too old

```
CMake Error at CMakeLists.txt:6 (cmake_minimum_required):
  CMake 3.28 or higher is required.  You are running version 3.22.1
```

Ubuntu 22.04 ships CMake 3.22.1; this ONNX Runtime port needs 3.28 or newer.
Installing a pinned CMake into the user's home with pip fixed it without
touching the system CMake. We pinned 3.30.5 instead of the newest release to
avoid possible CMake 4.x compatibility problems (not tested).
The upstream port README does not mention this requirement.

### 2. flatbuffers: invalid jobserver string

```
gmake[2]: *** internal error: invalid --jobserver-auth string 'fifo:/tmp/GMfifo25455'.  Stop.
onnxruntime build failed due to flatbuffers dependency build failure.
```

This happened while running `install_all.sh` with `JLEVEL=4` set. Re-running the script
without `JLEVEL` completed all dependencies (the ones already built were
"up to date"). We did not verify the root cause; it looks like a make
jobserver incompatibility between nested make invocations in the
flatbuffers host-tools step.

### 3. Misleading output that is not an error

`benchmark` prints `Performing Test HAVE_POSIX_REGEX -- failed to compile` and similar
configure checks. These are normal feature probes. Searching the log for
`failed` therefore gives false positives; search for `error:` or `*** ` instead.

## Resources

- Free disk space on the Windows drive went from about 92 GB (QNX SDP and QEMU image
  in place) to about 79 GB after the dependency build and cloning the ONNX Runtime
  sources, i.e. roughly 13 GB, before the ONNX Runtime build itself started. The
  additional space used by that build was not measured. These are observations from
  one machine, not precise measurements.

## Cross-compiling the SqueezeNet check against the installed library

```bash
source ~/qnx800/qnxsdp-env.sh
qcc -Vgcc_ntoaarch64le_cxx -std=gnu++17 -o infer_squeezenet src/infer_squeezenet.cpp \
  -I$QNX_TARGET/usr/local/include/onnxruntime \
  -L$QNX_TARGET/aarch64le/usr/local/lib -lonnxruntime
file infer_squeezenet   # ELF 64-bit LSB pie executable, ARM aarch64, interpreter /usr/lib/ldqnx-64.so.2
```

This compiles and links without errors against ONNX Runtime 1.23.2 from the port.
It has not been run on a QNX target yet.

The model used is `squeezenet1.1-7.onnx` from the ONNX Model Zoo
(`onnx/models`, `validated/vision/classification/squeezenet/model/`), about 4.8 MB.

## First run on a QNX target (QEMU)

`infer_squeezenet` was run on QNX 8.0 aarch64le under QEMU (`virt`, cortex-a57, software
emulation, no KVM) with the libraries from the port copied to `/tmp/ort/lib`.

- The top-5 classes and their order are identical to the host reference
  (class 258, 259, 157, 279, 231). Scores agree to about five digits
  (e.g. 28.74551 on QNX vs 28.74552 on the host), see `results/`.
- Latency was about 2.0 s per inference in this setup. **This number only reflects QEMU's
  software emulation of an ARM core on an x86 laptop under WSL2. It says nothing about
  real QNX hardware and must not be used for determinism claims.**
- Practical notes: the default `/data` partition of an `mkqnximage` image is 60 MB, too
  small for the ~70 MB of libraries, so `scripts/qnx-qemu.sh build` now builds with
  `--data-size=512`. `/tmp` on the image is a symlink to `/data/var/tmp`.
  `/dev/shmem` cannot hold directories (`mkdir` returns "Function not implemented").
