# ONNX Runtime's own unit tests on QNX 8.0 (QEMU)

The SqueezeNet check in the README shows that one model gives host-identical results. This document goes further:
it runs the unit tests that the ONNX Runtime build of the `qnx-ports` port produces, on the QNX 8.0 guest. The upstream
port README says its tests were run on a Raspberry Pi 4; we did not find a record of a run on QEMU.

Script: `scripts/run-ort-tests.sh` (`deploy`, `small`, `fp16`, `long`, `suites`, `fp16check`, `status`, `fetch`). Every result file starts with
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
| `onnxruntime_ep_graph_test` | execution-provider graph API | aborted at start-up: protobuf reports `File already exists in database: onnx/onnx-ml.proto`; **13 / 13 passed** after rebuilding with a static protobuf (see below) |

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

Reported upstream: [qnx-ports/build-files#370](https://github.com/qnx-ports/build-files/issues/370).

Can QNX tell a program which of these features the CPU has? We checked the two usual ways on QNX 8.0:

- **syspage CPU flags:** `<aarch64/syspage.h>` defines `AARCH64_CPU_FLAG_*` bits for SIMD, LSE, AES, SHA*, SVE and
  others, but none for FP16 arithmetic, dot product, i8mm or bf16.
- **reading the ID registers with `MRS`:** `src/cpu_features_probe.c` reads `MIDR_EL1`, `ID_AA64PFR0_EL1`,
  `ID_AA64ISAR0_EL1` and `ID_AA64ISAR1_EL1`. Linux emulates these reads for every user program; on QNX 8.0 it depends
  on the thread's privilege (`scripts/run-cpu-probe.sh`, run as root, raw data
  `results/cpu_probe_20261211_235958.txt`):

  | thread privilege | result |
  |---|---|
  | none (a normal program) | `Illegal instruction` at the first read, exit code 132 |
  | after `ThreadCtl(_NTO_TCTL_IO, 0)` | `Illegal instruction`, exit code 132 |
  | after `ThreadCtl(_NTO_TCTL_IO_PRIV, NULL)` | reads work: MIDR `0x411fd070`, PFR0 `0x22`, ISAR0 `0x11120`, ISAR1 `0x0`; FP16, dot product, i8mm, bf16 and SVE all absent, as expected for a Cortex-A57 |

  A contributor pointed out the `_NTO_TCTL_IO_PRIV` route on
  [#370](https://github.com/qnx-ports/build-files/issues/370) and got the same register values on the same QEMU
  setup; our first attempt (`results/cpu_probe_20261211_203827.txt`) had tried only `_NTO_TCTL_IO`. Privileged reads
  are not a general answer for a library like ONNX Runtime: `_NTO_TCTL_IO_PRIV` needs root (or the matching ability),
  and an inference process should not need that just to pick its kernels.

What QNX does provide is the CPU's identification: `pidin info` reports `1092604016` for each processor, which is
`0x411FD070`, the MIDR value of an Arm Cortex-A57 (implementer 0x41 = Arm, part 0xD07). A port could map known core
part numbers to their features, as some CPU detection libraries do, but that is a lookup table, not detection. The
cleaner fix would be for QNX to expose these feature bits, for example as additional syspage flags.

Consequence: on QNX, every accelerated path that asks for FP16, dot-product, i8mm or bf16 support is never selected,
on any CPU. Newer cores that have these instructions therefore run the baseline kernels for those operations. Some
FP16 code paths do not ask at all and run FP16 instructions directly (next section); on ARMv8.0 cores such as the
Cortex-A57 or the Raspberry Pi 4's Cortex-A72 they crash, which matters for FP16 models. FP32 models, like the
SqueezeNet model used in this repository, use neither. We read this in the code and observed it with QEMU's `max` CPU
model below; we have not measured the performance effect on real hardware.

## The FP16 explanation, checked by changing only the CPU model

`scripts/run-ort-tests.sh fp16check` runs every FP16-related suite. We ran it twice on the same guest image, once with
QEMU's `-cpu cortex-a57` (no FP16 arithmetic) and once with `-cpu max` (QEMU's model with all the architecture
features it emulates, FP16 arithmetic included), started with `QNX_QEMU_CPU=max scripts/qnx-qemu.sh run`. Each result
file records the QEMU command line; with `max`, `pidin info` reports the CPU as `984336` (`0xF0510`) `Unknown`.

Raw data: `results/ort_tests_fp16check_20261210_134248.txt` (Cortex-A57) and
`results/ort_tests_fp16check_20261210_135433.txt` (`max`).

| suite | `-cpu cortex-a57` | `-cpu max` |
|---|---|---|
| `Fp16Activation`, `NeonHGemmTransposedB`, `NeonHGemmB`, `NeonHGemmPackedB`, `NeonHGemm`, `NeonFp16DequantB`, `NeonFp16HQ4BitGemmKernel` (mlas) | `Illegal instruction` | **all pass** |
| `MatMulNBits` (test_all, 9 tests) | `Illegal instruction` after 3 | **9 / 9 pass** |
| `AttentionTest` (test_all, 24 tests) | `Illegal instruction` after 1 | **24 / 24 pass** |
| `NeonHGemmPackB`, `NeonFp16Cast`, `NeonFp16Prepack` (mlas) | pass | pass |
| `Eltwise_Add`, `Tanh`, `Exp`, `Softcap` (mlas) | `<Name>_Fp16 is not supported` | **still** `not supported` |
| `Softmax_SingleThread`, `Softmax_Threaded` (mlas) | `Memory fault` | **still** `Memory fault` |

This separates two different problems:

1. **FP16 code that runs without checking the CPU.** The suites in the first three rows execute FP16 instructions
   directly. On a CPU without FP16 arithmetic they crash; on a CPU with it they pass. This confirms the explanation
   above, and it includes operator code paths of the library (`MatMulNBits`, `Attention`), not only test code.
2. **FP16 code that checks the CPU, and the check is always negative on QNX.** The suites in the last two rows ask
   the library whether FP16 is available (`MlasFp16AccelerationSupported()`, which reads ONNX Runtime's `CPUIDInfo`).
   Even on the `max` CPU, which has FP16 arithmetic, the answer stays "no". This is the missing ARM feature detection on
   QNX ([qnx-ports/build-files#370](https://github.com/qnx-ports/build-files/issues/370)), now observed directly and not
   only read in the source: on QNX these accelerated paths are never used, whatever the CPU supports.

Why `Softmax` ends in `Memory fault` rather than a clean failure: `onnxruntime/core/mlas/lib/softmax_kernel_neon.cpp`
fills the FP16 entries of the softmax dispatch table (`ReduceMax_Fp16`, `SumExp_Fp16`, ...) only if
`MlasFp16AccelerationSupported()`; on QNX they therefore stay null on every CPU, and `test_softmax.cpp` calls
`dispatch->ReduceMax_Fp16(...)` and `dispatch->SumExp_Fp16(...)` without checking for null. The library's own softmax
code does check (`compute.cpp`, the `Softmax_Fp16 == nullptr` tests). That the crash stays the same with `-cpu max` fits
this explanation.

## `onnxruntime_test_all`, one process per test suite

Raw data: `results/ort_tests_20261210_134039/suites_onnxruntime_test_all/` (`summary.txt`, per-suite logs and XML
reports; the same run was also fetched earlier into `results/ort_tests_20261210_111858/`, the files are identical). Runner: `scripts/run-ort-tests.sh suites` with
`scripts/guest/run-suites.sh`, which runs every suite in its own process so that a crash only loses that suite.

| | |
|---|---|
| test suites run | **293 of 293** |
| suites with every test passing | **290** (2 of them, `NhwcTransformerTestsFp16` and `MatMulFpQ4`, ran 0 tests in this build) |
| tests passed | **4570** |
| tests failed | 7, all in `ContribOpTest`, all the same cause (below) |
| suites stopped by a crash | 2: `MatMulNBits` (3 tests passed before), `AttentionTest` (1 passed before), both `Illegal instruction` |

- **The 7 failures** are all `StringNormalizer` tests. Each reports `Failed to construct locale with name:en_US.UTF-8:
  can not set locale`. The QNX image built by `mkqnximage` for QEMU has no `en_US.UTF-8` locale data installed. This is
  a property of our minimal test image, not of the port; we have not tried to install locale data on the guest.
- **The 2 crashes** both happen in FP16 tests (from the per-suite logs): `MatMulNBits.Float16_4b_Accuracy2` and
  `AttentionTest.Attention3DDefaultFloat16`, each with `Illegal instruction`. Unlike the MLAS unit tests, these are
  operator tests: they run the CPU execution provider's own operator code. So with this build, running an **FP16
  model** that uses these operators on a CPU without FP16 arithmetic can stop the process. FP32 models, such as the
  SqueezeNet model used everywhere else in this repository, are not affected by this. We have not checked whether the
  same happens on Linux on the same kind of CPU.

An earlier attempt that ran the whole program in one process (`results/ort_tests_20261210_082231/`) stopped after 1757
passed tests at that same `MatMulNBits` FP16 test, which is why we switched to one process per suite.

## `onnxruntime_mlas_test`, one process per test suite

Raw data: `results/ort_tests_20261210_134039/suites_onnxruntime_mlas_test/` (`summary.txt`, per-suite logs and XML).

| | |
|---|---|
| test suites run | **98 of 98** |
| suites with every test passing | **85** (every suite that does not involve FP16) |
| tests passed | **18543** |
| tests failed | 4: `Eltwise_Add`, `Tanh`, `Exp`, `Softcap`, each `<Name>_Fp16 is not supported` |
| suites stopped by a crash | 9: seven FP16 suites with `Illegal instruction`, `Softmax_SingleThread` and `Softmax_Threaded` with `Memory fault` |

Two earlier attempts are kept for completeness: `results/ort_tests_20261210_082231/` ran the whole program in one
process and stopped at the first crash (10708 tests passed before it), and `results/ort_tests_20261210_111858/`
was a per-suite run of `onnxruntime_mlas_test` in which our runner skipped 11 suites (the test program could read the
list of suites from its standard input) and in which some suites ran while the guest's `/data` was full of core files,
so their logs are incomplete (for example `Conv2d_SingleThread` with 17 passed tests instead of 88). Both runner problems are fixed; only
the run above is used for numbers.

## `onnxruntime_ep_graph_test`: explained

Reported upstream: [qnx-ports/build-files#369](https://github.com/qnx-ports/build-files/issues/369).

- `onnxruntime_ep_graph_test`: the protobuf message means that the descriptors of `onnx-ml.proto` were registered twice
  in one process. What we checked (host-side, with `ntoaarch64-readelf -d` and `strings`): the port builds protobuf as a
  shared library (`BUILD_SHARED_LIBS ?= ON` in `build-files/ports/protobuf/common.mk`), and both
  `onnxruntime_ep_graph_test` and `libonnxruntime.so` load the same `libprotobuf.so.32`. With one shared protobuf
  runtime there is one global descriptor database in the process, so generated code for `onnx-ml.proto` that is
  present in both the test program and `libonnxruntime.so` would be registered twice, which is exactly the reported
  error. Upstream ONNX Runtime builds normally link protobuf statically into the library, where this cannot happen.
  Both binaries also contain the generated code: `strings` finds the descriptor file name `onnx/onnx-ml.proto` 3 times
  in `onnxruntime_ep_graph_test` and 3 times in `libonnxruntime.so`. All parts of the explanation are therefore checked.
  The limitation is not specific to this test: any program that loads `libonnxruntime.so` of this port and also contains its own
  generated ONNX protobuf code would stop the same way. Programs that only use the ONNX Runtime API, such as our demo,
  are not affected.

### The fix, tested: ONNX Runtime linked against a static protobuf

Raw data: `results/ort_static_protobuf_20261211_190653.txt`. Script: `scripts/build-ort-static-protobuf.sh`.

If the explanation above is right, linking protobuf statically (as upstream ONNX Runtime builds do) must make the
abort disappear. We tested exactly that, changing nothing else:

1. protobuf 21.12 rebuilt with the port's own CMake arguments, except `BUILD_SHARED_LIBS=OFF` and
   `CMAKE_POSITION_INDEPENDENT_CODE=ON` (needed to link it into `libonnxruntime.so`), installed into a separate
   staging directory instead of `$QNX_TARGET`;
2. ONNX Runtime 1.23.2 rebuilt with the port's own CMake arguments (taken from `make -n`), in a separate build
   directory, with `Protobuf_DIR` pointing at the static protobuf and the dependency sources reused from the original
   build;
3. on the host, `ntoaarch64-readelf -d` shows no `libprotobuf.so` dependency in `libonnxruntime.so`,
   `onnxruntime_ep_graph_test` or `onnxruntime_shared_lib_test`;
4. on the guest, the new files go to their own directory (`/tmp/ort/sp`, with `LD_LIBRARY_PATH` listing it first);
   the original build stays where it was and is run once more in the same session as a control.

| program | original port build (shared protobuf) | rebuilt with static protobuf |
|---|---|---|
| `onnxruntime_ep_graph_test` | aborts at start-up, `File already exists in database: onnx/onnx-ml.proto`, exit code 134 (control run, same session) | **13 / 13 passed**, exit code 0 |
| `onnxruntime_shared_lib_test` | 131 / 131 passed | **131 / 131 passed**, exit code 0 |

The control run fails and the rebuilt programs pass on the same guest, so the shared protobuf is the cause, and a
static protobuf removes the problem. Limits of this test:

- Only these two programs were run against the rebuilt library; `onnxruntime_test_all` and `onnxruntime_mlas_test`
  were not rerun with it.
- With a static protobuf, `libonnxruntime.so` and a test program each carry their own copy of protobuf. That is how
  upstream ONNX Runtime builds behave too; it is fine as long as no protobuf object is passed between the two, which
  the public ONNX Runtime API does not do.
- We did not change the port itself. Other ports in `qnx-ports/build-files` also use protobuf (`grpc`, `onnx`,
  `pytorch`, `vlc`), so making protobuf static for all of them is a maintainer decision; a static protobuf used only
  for the ONNX Runtime build would avoid affecting them. The result and this question are posted in
  [#369](https://github.com/qnx-ports/build-files/issues/369).
