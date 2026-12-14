# QOD: QNX ONNX Determinism

**ONNX Runtime on QNX OS 8.0, and what protects a real-time thread from it.**

<p align="center">
  <img alt="QNX OS: 8.0" src="https://img.shields.io/badge/QNX%20OS-8.0-1E8049?style=flat">
  <img alt="target: aarch64le" src="https://img.shields.io/badge/target-aarch64le-1E8049?style=flat">
  <img alt="ONNX Runtime: 1.23.2" src="https://img.shields.io/badge/ONNX%20Runtime-1.23.2-1E8049?style=flat&logo=onnx&logoColor=white">
  <img alt="C++: 17" src="https://img.shields.io/badge/C%2B%2B-17-1E8049?style=flat&logo=cplusplus&logoColor=white">
  <img alt="C: CPU probe" src="https://img.shields.io/badge/C-CPU%20probe-1E8049?style=flat&logo=c&logoColor=white">
  <img alt="QEMU: 2× Cortex-A57" src="https://img.shields.io/badge/QEMU-2%C3%97%20Cortex--A57-1E8049?style=flat&logo=qemu&logoColor=white">
  <img alt="Python: trace analysis" src="https://img.shields.io/badge/Python-trace%20analysis-C2921C?style=flat&logo=python&logoColor=white">
  <img alt="Bash: run scripts" src="https://img.shields.io/badge/Bash-run%20scripts-C2921C?style=flat&logo=gnubash&logoColor=white">
  <img alt="CMake: 3.28+" src="https://img.shields.io/badge/CMake-3.28%2B-C2921C?style=flat&logo=cmake&logoColor=white">
  <a href="https://qod.nutreon.com.tr"><img alt="website: qod.nutreon.com.tr" src="https://img.shields.io/badge/website-qod.nutreon.com.tr-C2921C?style=flat"></a>
  <a href="LICENSE"><img alt="license: MIT" src="https://img.shields.io/badge/license-MIT-16231C?style=flat"></a>
</p>

QOD stands for **Q**NX **O**NNX **D**eterminism.

QNX Global Hackathon project. Category: **Open Source Contribution & Ports**.

**Interactive overview: [qod.nutreon.com.tr](https://qod.nutreon.com.tr)** (each panel names and links the raw file in `results/` its numbers come from).

This repository has two parts that belong together:

1. **ONNX Runtime 1.23.2 built, run and validated on QNX OS 8.0 (aarch64le)** with the existing community port
   in `qnx-ports`: build notes, the places where the upstream instructions were not enough, and a check that
   inference on QNX gives the same result as on a host.
2. **A measured study of real-time determinism next to that inference workload**: a periodic critical thread
   on QNX 8.0 while ONNX Runtime runs SqueezeNet on the same machine, in five configurations
   (baseline, unprotected, and three protections) using only mechanisms that QNX 8.0 documents.

| | |
|---|---|
| QNX version | QNX SDP 8.0 (GA 8.0.x updates), target `aarch64le` |
| Target used for all measurements | QNX 8.0 image built with `mkqnximage --type=qemu --arch=aarch64le`, run in **QEMU (virt, cortex-a57, 2 cores, software emulation, no KVM)** |
| Toolchain | `qcc -Vgcc_ntoaarch64le_cxx` from the QNX SDP, `-std=gnu++17`; compiler `ntoaarch64-gcc (QNX8.0.0-ra7e8d3cd2255b7b0fd7ed75b5fd7082edd813c9d-1008) 12.2.0` |
| Upstream | ONNX Runtime: https://github.com/microsoft/onnxruntime; QNX port files: https://github.com/qnx-ports/build-files (`ports/onnxruntime`), source branch https://github.com/qnx-ports/onnxruntime (`qnx-v1.23.2`) |
| Upstream contributions | issues [qnx-ports/build-files#369](https://github.com/qnx-ports/build-files/issues/369) (shared protobuf aborts `onnxruntime_ep_graph_test`; fix tested) and [#370](https://github.com/qnx-ports/build-files/issues/370) (no ARM CPU feature detection on QNX; assigned to a maintainer); pull request [#368](https://github.com/qnx-ports/build-files/pull/368) (CMake >= 3.28 note for Ubuntu host builds; closed without merge, the maintainers recommend building with their Docker image) |
| Website | [qod.nutreon.com.tr](https://qod.nutreon.com.tr): interactive scheduler lab, budget dial and kernel-trace walkthrough built from the data in this repository |
| Licence | MIT (see `LICENSE`) |
| Author | Mustafa Tıraş (solo entry) |

> **Read this before the numbers.** Every timing in this repository was measured in QEMU software emulation on an
> x86 laptop (WSL2), not on real hardware. Absolute microsecond values are therefore *not* hardware values; the
> results are for comparing configurations with each other. This is stated again next to each result.

## Architecture

**How the pieces fit together**

```mermaid
flowchart TB
  subgraph HOST["Host: Ubuntu 22.04 on WSL2, QNX SDP 8.0"]
    PORT["qnx-ports/build-files<br/>ports/onnxruntime"] --> ORT["libonnxruntime.so 1.23.2<br/>+ ORT unit test programs"]
    SRC["src/*.cpp, src/*.c"] --> QCC["qcc cross-compile"]
    ANA["traceprinter +<br/>tools/analyze_*.py"]
  end
  subgraph GUEST["QNX OS 8.0 aarch64le in QEMU (2 x Cortex-A57, emulated)"]
    DEMO["rt_interference_demo"]
    TESTS["ORT unit tests<br/>(one process per suite)"]
    TL["tracelogger"]
  end
  ORT -- "scripts/qnx-qemu.sh deploy" --> GUEST
  QCC -- "scripts/qnx-qemu.sh deploy" --> DEMO
  DEMO -- "latency statistics" --> RES["results/ and docs/"]
  TESTS -- "test logs, XML reports" --> RES
  TL -- "kernel event trace" --> ANA --> RES
```

**Inside `rt_interference_demo`**

```mermaid
flowchart LR
  CRIT["critical thread<br/>SCHED_FIFO, priority 60<br/>wakes every 10 ms, CPU 0"]
  INF["inference thread: ONNX Runtime, SqueezeNet<br/>SCHED_FIFO or SCHED_SPORADIC<br/>priority 50 or 70, CPU 0 or 1"]
  BG["optional burner thread<br/>SCHED_FIFO, priority 20, CPU 0"]
  WD["watchdog<br/>SCHED_FIFO, 10 above the higher of the two,<br/>ends starved runs"]
  CRIT -. "competes for CPU 0 with" .- INF
  INF -. "competes with" .- BG
```

The measured quantity is **wake-up lateness of the critical thread**: it sleeps until an absolute time
(`clock_nanosleep`, `TIMER_ABSTIME`, anchored to a common start time) every 10 ms and records how late it actually
resumes. Periods it cannot serve are counted as overruns. The inference thread runs `Ort::Session::Run` in a loop.

## What QNX provides here, and where it is used

QNX OS 8.0 does **not** support the Adaptive Partitioning Scheduler (checked in the official 8.0 IDE guide; see
[`docs/scheduling-on-qnx-8.md`](docs/scheduling-on-qnx-8.md)). The study therefore uses these mechanisms:

| QNX mechanism | Where in this repo | What it is used for |
|---|---|---|
| Fixed-priority preemptive scheduling (`SCHED_FIFO`) | `set_policy()` in `src/rt_interference_demo.cpp` | critical thread preempts inference |
| Sporadic scheduling (`SCHED_SPORADIC`, `sched_ss_*` parameters) | `set_policy()` | cap how long a high-priority inference thread can delay the critical thread |
| Processor affinity (`ThreadCtl(_NTO_TCTL_RUNMASK, ...)`) | `pin_to_cpu()` | put the two threads on different cores |
| Per-thread scheduling parameters (`pthread_setschedparam`) | `set_policy()` | priorities per thread |
| Instrumented kernel + `tracelogger` / `traceprinter` (System Analysis Toolkit) | `scripts/run-kernel-trace.sh`, `tools/analyze_trace.py` | check in the kernel's own event log that the sporadic budget is applied as configured |

## Results (QEMU, 3 repetitions of 15 s each)

Full tables with ranges and limits: [`docs/results-qemu-interference.md`](docs/results-qemu-interference.md),
[`docs/results-memlock.md`](docs/results-memlock.md),
[`docs/results-sporadic-sweep.md`](docs/results-sporadic-sweep.md),
[`docs/results-sporadic-load-sweep.md`](docs/results-sporadic-load-sweep.md). Raw output is in `results/`.

**1. Strategies compared** (critical thread wake-up lateness):

![Worst-case delay per strategy](docs/img/scenarios_max_lateness.png)

| Scenario | max lateness | outcome |
|---|---|---|
| Baseline, no inference | 1.8 - 2.5 ms | reference |
| Inference above critical priority, same core, no protection | n/a | critical thread never ran in 15 s |
| Inference below critical priority, same core | 1.6 - 3.8 ms | never starved; typically as baseline, but rare single wake-ups of 3.7 - 4.8 ms (see below) |
| Inference above critical priority, `SCHED_SPORADIC` 20 ms per 100 ms | about 22 ms | bounded by the budget |
| Inference above critical priority on another core | 1.0 - 1.6 ms | not worse than baseline |

**2. Sporadic budget sweep.** The worst-case delay follows the budget (5 / 10 / 20 / 40 ms budget gives about
7 / 12 / 22 / 42 ms maximum lateness). Without competing load the inference throughput barely changes with the
budget (6 - 7 inferences per 15 s). With a CPU-burning thread of priority 20 on the same core, throughput follows the
budget: 0 / 0 / 1 / 2 - 3 inferences per 15 s for 5 / 10 / 20 / 40 ms, so the budget is a real latency-versus-throughput
setting.

**Rare delays with inference below the critical thread.** Over 23 runs, 4 runs of that configuration had one single
wake-up of 3.7 - 4.8 ms, which no baseline run showed; all other wake-ups and the 99.9th percentiles stayed in the
baseline range. Locking and pre-touching memory (`memlock=on`) did not remove them. A kernel trace that caught one
(3.96 ms) shows where the time goes: the timer interrupt reached the emulated CPU about 3 ms late while the inference
thread kept running, and once it arrived, QNX ran the critical thread 0.037 ms after it became ready. The delay is
therefore before QNX's scheduler, in the emulated CPU or the host under it; details in
[`docs/results-memlock.md`](docs/results-memlock.md).

Every result set was run three times. The first run used a program version that also counted an inference still
running when the interval ended; we found this, fixed it, and reran everything. Run 3 adds the guest's own `uname -a`,
`pidin info` and the demo binary's checksum to every scenario, sweep and memlock result file. The tables and figures use run 3; runs 1 and 2 are kept in
`results/` and compared in the results documents.

![Budget versus worst-case delay](docs/img/sporadic_budget_vs_latency.png)
![Budget versus inference throughput](docs/img/sporadic_budget_vs_throughput.png)

Figures are generated from the raw files by `python3 tools/plot_results.py` (needs matplotlib).

**3. Kernel trace.** The same sporadic configuration recorded twice with QNX's `tracelogger` (30 budget periods in
total): the kernel lowered the inference thread from priority 70 to 5 after 19.3 - 21.2 ms of execution at 70
(configured: 20 ms) and raised it again every 100.7 - 101.3 ms (configured: 100 ms). The critical thread's largest
READY-to-RUNNING delay was 20.9 - 21.2 ms, consistent with the program's own measurement of about 22 ms. Details:
[`docs/kernel-trace.md`](docs/kernel-trace.md).

![Kernel trace timeline](docs/img/kernel_trace_sporadic_timeline.png)

## Port validation

SqueezeNet 1.1 run on QNX 8.0 with the port gives the same top-5 classes and the same scores to about 1e-5 as
ONNX Runtime 1.23.2 on the host for the same input (`results/squeezenet_qemu_run1.txt` and
`results/squeezenet_host_reference.txt`).

We also ran ONNX Runtime's own unit tests from the port's build on the QNX 8.0 guest, every test suite in its own
process ([`docs/ort-unit-tests.md`](docs/ort-unit-tests.md)):

| test program | result on QNX 8.0 (QEMU, Cortex-A57) |
|---|---|
| `onnxruntime_test_all` | 293 of 293 suites run, 290 fully passing; **4570 tests passed**, 7 failed (missing `en_US.UTF-8` locale in the test image), 2 suites stopped at an FP16 test |
| `onnxruntime_shared_lib_test` (public C/C++ API) | **131 / 131 passed** |
| `onnxruntime_global_thread_pools_test`, `_logging_apis_test`, `_customopregistration_test` | **28 / 28 passed** |
| `onnxruntime_mlas_test` (compute kernels) | 98 of 98 suites run, all 85 non-FP16 suites fully passing; **18543 tests passed**; the 13 FP16-related suites fail or crash, see below |
| `onnxruntime_ep_graph_test` | stops at start-up with the port's shared protobuf; **13 / 13 passed** after we rebuilt ONNX Runtime against a static protobuf |

What the tests revealed about the port, each traced to the source:

- **No ARM CPU feature detection on QNX** (reported upstream as [#370](https://github.com/qnx-ports/build-files/issues/370)). ONNX Runtime's `cpuid_info.cc` detects ARM features only on Linux,
  Windows and Apple, so on QNX FP16, dot-product, i8mm and bf16 kernels are never selected (safe on ARMv8.0 cores,
  but newer cores lose these accelerations).
- **FP16, checked by changing only the CPU model.** On the emulated Cortex-A57 (no FP16 arithmetic) nine test
  suites crash with `Illegal instruction`: seven FP16 suites of `onnxruntime_mlas_test` and the operator tests
  `MatMulNBits` and `AttentionTest`. Started with QEMU's `-cpu max`, which
  has FP16 arithmetic, all of them pass (`MatMulNBits` 9/9, `AttentionTest` 24/24). The suites that ask the library
  whether FP16 is available are told "no" on both CPUs, which shows the missing feature detection in practice. So
  FP16 models can crash on ARMv8.0 cores with this build, and FP16-capable cores never get the FP16 paths that check
  first. FP32 models are not affected.
- **Shared protobuf** (reported upstream as [#369](https://github.com/qnx-ports/build-files/issues/369)). The port builds protobuf as a shared library; a program that loads `libonnxruntime.so` and
  contains its own ONNX protobuf code stops with `File already exists in database`. **Fix tested:** with ONNX Runtime
  rebuilt against a static protobuf (`scripts/build-ort-static-protobuf.sh`, nothing else changed),
  `onnxruntime_ep_graph_test` passes 13/13 and `onnxruntime_shared_lib_test` 131/131, while the original build still
  aborts in a control run on the same guest. Build steps and the problems we hit (CMake 3.28 requirement that the
upstream README does not state, a make jobserver failure in the flatbuffers step, disk use) are in
[`docs/build-notes.md`](docs/build-notes.md).

## Reproduce

The step-by-step guide with explanations and troubleshooting is the codelab:
[`docs/codelab.md`](docs/codelab.md). In short (Ubuntu 22.04 or WSL2, QNX SDP 8.0 with the `qemuvirt` and `virtio`
target packages):

```bash
source ~/qnx800/qnxsdp-env.sh

# 1. ONNX Runtime for QNX (in ~/qnx_workspace)
mkdir -p ~/qnx_workspace && cd ~/qnx_workspace
git clone https://github.com/qnx-ports/build-files.git
./build-files/ports/onnxruntime/install_all.sh            # dependencies; do not set JLEVEL here
git clone -b qnx-v1.23.2 https://github.com/qnx-ports/onnxruntime
(cd onnxruntime && git submodule update --init)
pip3 install --user "cmake==3.30.5" && export PATH="$HOME/.local/bin:$PATH"   # the port needs CMake >= 3.28
make -C build-files/ports/onnxruntime/nto-aarch64-le install JLEVEL=4

# 2. This repository and the QNX 8.0 QEMU guest
git clone https://github.com/21stStarstreet/qnx-onnxruntime-determinism && cd qnx-onnxruntime-determinism
ssh-keygen -t ed25519                # only if ~/.ssh/id_ed25519 does not exist yet; the image trusts this key
scripts/qnx-qemu.sh build
scripts/qnx-qemu.sh run          # terminal 1: stays open as the QNX console
scripts/qnx-qemu.sh dhcp         # terminal 2, after the guest has started
scripts/qnx-qemu.sh ip

# 3. Model, input, demo (all commands below in terminal 2, in this repository)
#    get squeezenet1.1-7.onnx and an image as described in docs/codelab.md, step 4
pip3 install --user numpy pillow onnxruntime==1.23.2 matplotlib
python3 tools/prep_input.py squeezenet1.1-7.onnx image.jpg input.bin
mkdir -p build
qcc -Vgcc_ntoaarch64le_cxx -std=gnu++17 -o build/rt_interference_demo src/rt_interference_demo.cpp \
  -I$QNX_TARGET/usr/local/include/onnxruntime -L$QNX_TARGET/aarch64le/usr/local/lib -lonnxruntime
scripts/qnx-qemu.sh deploy build/rt_interference_demo squeezenet1.1-7.onnx input.bin

# 4. Experiments and figures of your own runs
scripts/run-scenarios.sh 3
scripts/run-sporadic-sweep.sh 3
scripts/run-sporadic-load-sweep.sh 3
python3 tools/plot_results.py --latest     # figures in build/img
```

## Judging criteria

**Technological implementation.** ONNX Runtime 1.23.2 built from the `qnx-ports` port with the QNX 8.0 toolchain,
run on QNX 8.0, checked against host inference results and against ONNX Runtime's own unit tests (4570 tests of
`onnxruntime_test_all` passing, every remaining failure traced to a cause). A purpose-built C++ measurement program
uses QNX scheduling policies, sporadic scheduling parameters and the processor runmask directly; measurements use
absolute-time wake-ups, a watchdog so starved runs still terminate, and repeated runs with ranges reported. QNX's
instrumented kernel (`tracelogger`/`traceprinter`) is used to check the sporadic budget inside the scheduler, with an
analyser written for this project.

**Design.** One repository with a clear path: build the port, boot QNX 8.0 in QEMU, run scripted experiments, read
results next to raw data. The demo is one program configured by `key=value` arguments, so every scenario in the
tables is one command line. The run-3 experiment files and the unit-test files carry the guest's own `uname -a` and
`pidin info` (the experiment files also the demo binary's checksum). Limits are written next to each result, and the codelab walks through all of it.

**Potential impact.** Machine-learning inference is often added to systems that already contain time-critical work.
The study shows, on QNX 8.0, which protections bound the damage an inference workload can do to a periodic thread and
what they cost in throughput, using only documented 8.0 mechanisms. For the port itself, the work produced two
upstream issues with root-cause analysis: the shared protobuf
library that breaks programs containing their own ONNX protobuf code (with the fix tested on QNX), and the missing ARM CPU feature detection on
QNX that keeps FP16 and dot-product kernels unused (assigned to a maintainer). A small documentation pull request
(CMake requirement) was closed by the maintainers, who prefer that host builds use their Docker image. We do not claim hardware-validated figures or certification-level
guarantees.

**Innovation & AI creativity.** Rather than assuming Adaptive Partitioning (not available on 8.0), the study compares
`SCHED_SPORADIC` budgets, priority separation and core separation on the same workload, measures the throughput side
of the budget trade-off with a competing load, and confirms the mechanism in the kernel's event log. Running the AI
runtime's own test suite on QNX turned an "it runs" port into a list of concrete, explained limitations.

## Limits we state openly

- All measurements are QEMU software emulation on an x86 host; no real hardware yet.
- 3 repetitions of 15 s per configuration and run (20 more for baseline and scenario 3: 10 with memlock=off, 10 with memlock=on); one model (SqueezeNet 1.1);
  one inference thread; one critical period.
- No Linux comparison.
- Adaptive Partitioning is not covered because QNX 8.0 does not support it.
- Unexplained observations are documented, not removed: one 207 ms wake-up in run 1. The rare 3.7 - 4.8 ms wake-ups
  with inference below the critical thread are traced to late timer-interrupt delivery in the emulated setup, but
  whether the emulator or the host causes it is not determined.

## Repository layout

```
src/rt_interference_demo.cpp        determinism experiment (QNX scheduling + ONNX Runtime)
src/infer_squeezenet.cpp            minimal ORT inference check with latency statistics
src/cpu_features_probe.c            can user space on QNX read the AArch64 ID registers?
tools/prep_input.py                 makes the input tensor, runs the host reference
tools/plot_results.py               figures from the raw result files
tools/analyze_trace.py              sporadic budget and wake-up delays from a kernel trace
tools/analyze_outlier_trace.py      late wake-ups in a kernel trace and what the CPU did meanwhile
scripts/qnx-qemu.sh                 build/run/ssh/deploy helper for the QNX QEMU image
scripts/run-*.sh                    experiment, kernel-trace and unit-test drivers
scripts/build-ort-static-protobuf.sh rebuild ONNX Runtime against a static protobuf and test it (#369)
scripts/common.sh                   shared helpers (guest identity in every result file)
scripts/guest/run-suites.sh         runs on QNX: one process per unit-test suite
docs/                               codelab, build notes, scheduling notes, results with limits
results/                            raw output of every run
```

## Status

- [x] ONNX Runtime 1.23.2 built and verified on QNX 8.0 (aarch64le)
- [x] Determinism experiments (4 result sets, raw data committed)
- [x] Kernel trace of the sporadic scenario with an analysis tool
- [x] Upstream pull request to `qnx-ports/build-files`: [#368](https://github.com/qnx-ports/build-files/pull/368) (CMake requirement; closed without merge, Docker image recommended instead)
- [x] Upstream issues with root-cause analysis: [#369](https://github.com/qnx-ports/build-files/issues/369) (shared protobuf), [#370](https://github.com/qnx-ports/build-files/issues/370) (ARM feature detection)
- [x] Fix for #369 built and tested on QNX (static protobuf, `onnxruntime_ep_graph_test` 13/13)
- [x] Codelab / tutorial: [`docs/codelab.md`](docs/codelab.md)
- [ ] Demo video (under 3 minutes)
