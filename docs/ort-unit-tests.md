# ONNX Runtime's own unit tests on QNX 8.0 (QEMU)

The SqueezeNet check in the README shows that one model gives host-identical results. This document goes further:
it runs the unit tests that the ONNX Runtime build of the `qnx-ports` port produces, on the QNX 8.0 guest. The upstream
port README says its tests were run on a Raspberry Pi 4; we did not find a record of a run on QEMU.

Script: `scripts/run-ort-tests.sh` (`deploy`, `small`, `fp16`, `long`, `status`, `fetch`). Every result file starts with
the guest's own `uname -a` and `pidin info`. **QEMU emulation of a Cortex-A57 (ARMv8.0), not real hardware.**

## Smaller test programs

Raw data: `results/ort_tests_small_20261210_014755.txt`.

| test program | what it covers | result |
|---|---|---|
| `onnxruntime_shared_lib_test` | the public C/C++ API of `libonnxruntime.so` | **131 / 131 passed** |
| `onnxruntime_global_thread_pools_test` | sessions sharing global thread pools | **20 / 20 passed** |
| `onnxruntime_logging_apis_test` | logging API | **5 / 5 passed** |
| `onnxruntime_customopregistration_test` | registering custom operators from a shared library | **3 / 3 passed** |
| `onnxruntime_mlas_test` | MLAS compute kernels (quick mode, 18556 tests registered) | stopped after 870 passed and 1 failed: `Illegal instruction` in `Fp16Activation` (see below) |
| `onnxruntime_ep_graph_test` | execution-provider graph API | aborted at start-up: protobuf reports `File already exists in database: onnx/onnx-ml.proto` |

## The FP16 tests of `onnxruntime_mlas_test`

Raw data: `results/ort_tests_mlas_fp16_20261210_015823.txt` (each FP16 suite run on its own).

| suite | result |
|---|---|
| `NeonHGemmPackB`, `NeonFp16Cast` (2 tests), `NeonFp16Prepack` | passed |
| `Fp16Activation`, `NeonHGemmTransposedB`, `NeonHGemmB`, `NeonHGemmPackedB`, `NeonHGemm`, `NeonFp16DequantB`, `NeonFp16HQ4BitGemmKernel` | `Illegal instruction`, exit code 132 |

The suites that pass only move data or convert between FP16 and FP32; the conversion instructions exist in ARMv8.0.
The suites that crash compute in FP16, which needs the half-precision arithmetic extension (FEAT_FP16, ARMv8.2). The
emulated Cortex-A57 does not have it. In addition, `Eltwise_Add` failed cleanly with `Add_Fp16 is not supported`: the
library itself checked the CPU and declined.

What the source code of the port branch (`qnx-ports/onnxruntime`, `qnx-v1.23.2`) shows:

- The FP16 MLAS tests are enabled at compile time only (`#if defined(MLAS_F16VEC_INTRINSICS_SUPPORTED)` in
  `onnxruntime/test/mlas/unittest/test_fp16_activation.cpp` and `test_hgemm_neon.cpp`); they do not check at run time
  whether the CPU supports FP16 arithmetic. On any ARMv8.0 CPU they would therefore run instructions the CPU does not
  have. This is a property of the test suite, not of QNX.
- The library's own CPU feature detection for ARM (`onnxruntime/core/common/cpuid_info.cc`) has code paths for Linux,
  Windows and Apple only. On QNX none of them runs, so the optional ARM features stay at their default `false`: FP16
  arithmetic, dot product, i8mm, bf16. The port also builds with `onnxruntime_ENABLE_CPUINFO=OFF`. The `Unknown CPU
  vendor` warning that every ONNX Runtime program prints on our guest comes from the same area.

Consequence, as far as we can tell from the source: on QNX, ONNX Runtime uses only baseline NEON kernels. That is safe
on ARMv8.0 cores such as the Cortex-A57 or the Raspberry Pi 4's Cortex-A72, but on newer cores that do have FP16 or dot
product instructions the accelerated kernels would not be selected. We have read this in the code; we have not measured
it on such hardware.

**Pending check:** run the same FP16 suites on the guest started with `QNX_QEMU_CPU=max scripts/qnx-qemu.sh run`
(QEMU's `max` CPU model offers FP16 arithmetic). If the seven crashing suites pass there, the cause is confirmed as the
missing CPU extension.

## Full runs

`onnxruntime_mlas_test` without the FP16 suites and `onnxruntime_test_all` are running in the background
(`scripts/run-ort-tests.sh long`); their results will be added here.

## Not yet investigated

- `onnxruntime_ep_graph_test`: the protobuf message means that the descriptors of `onnx-ml.proto` were registered twice
  in one process. What we checked so far (host-side, with `ntoaarch64-readelf -d`): the port builds protobuf as a
  shared library (`BUILD_SHARED_LIBS ?= ON` in `build-files/ports/protobuf/common.mk`), and both
  `onnxruntime_ep_graph_test` and `libonnxruntime.so` load the same `libprotobuf.so.32`. With one shared protobuf
  runtime there is one global descriptor database in the process, so generated code for `onnx-ml.proto` that is
  present in both the test program and `libonnxruntime.so` would be registered twice, which is exactly the reported
  error. Upstream ONNX Runtime builds normally link protobuf statically into the library, where this cannot happen.
  Still to check: that both binaries really contain the generated `onnx-ml.proto` code. If confirmed, the limitation
  is not specific to this test: any program that loads `libonnxruntime.so` of this port and also contains its own
  generated ONNX protobuf code would stop the same way. Programs that only use the ONNX Runtime API, such as our demo,
  are not affected.
