# Codelab: run ONNX Runtime on QNX OS 8.0 and measure what it does to a real-time thread

You will build ONNX Runtime 1.23.2 for QNX OS 8.0 (aarch64le), boot QNX 8.0 in QEMU, check that inference gives
the same answer as on a host, and then measure how an inference workload disturbs a periodic critical thread under
five scheduling setups.

Every command here is one we ran while building this repository. Where something is not verified, it says so.

**Time:** the ONNX Runtime build itself took well under an hour on our laptop; the dependency build before it took
longer. Plan for a few hours in total, mostly waiting.

**Important:** QEMU here is software emulation (no KVM, because the guest is aarch64 and the host is x86). All
timings you get are emulation timings. Use them to compare configurations, not as hardware numbers.

## 0. What you need

- Ubuntu 22.04 (we used WSL2). About 11 GB RAM for the build is enough (that is what our WSL2 had).
- QNX SDP 8.0 installed with QNX Software Center, with **"Allow experimental packages"** enabled, plus the packages
  `com.qnx.qnx800.target.qemuvirt` and `com.qnx.qnx800.target.driver.virtio` (without `qemuvirt` the image build
  fails with `Host file 'startup-qemu-virt' not available`).
- A QNX licence that allows you to install SDP 8.0 (check QNX's current terms; we did not verify them for you).
- Host packages: `sudo apt install qemu-system-arm bridge-utils net-tools dnsmasq python3-pip`
- Plenty of disk. The dependency build alone used about 13 GB on our machine.

```bash
source ~/qnx800/qnxsdp-env.sh      # sets QNX_TARGET and puts qcc on the PATH
```

## 1. Build the ONNX Runtime dependencies

```bash
mkdir -p ~/qnx_workspace && cd ~/qnx_workspace
git clone https://github.com/qnx-ports/build-files.git
./build-files/ports/onnxruntime/install_all.sh 2>&1 | tee deps.log
```

Do not set `JLEVEL` for this step. With `JLEVEL=4` the flatbuffers step failed with
`invalid --jobserver-auth string`; running without it completed. (We did not find the root cause.)

When searching the log, look for `error:`, not `failed`: the benchmark library prints harmless probes such as
`HAVE_POSIX_REGEX -- failed to compile`.

## 2. Build ONNX Runtime

The port needs **CMake 3.28 or newer**. Ubuntu 22.04 ships 3.22.1 and the upstream README does not mention the
requirement (we proposed a note in [qnx-ports/build-files#368](https://github.com/qnx-ports/build-files/pull/368); the
maintainers closed it and recommend building with their Docker image, which already has CMake 3.31.7). On a plain
Ubuntu host, a pinned CMake in your home directory avoids touching the system one:

```bash
pip3 install --user "cmake==3.30.5"
export PATH="$HOME/.local/bin:$PATH"
cmake --version                    # must print 3.28 or newer

git clone -b qnx-v1.23.2 https://github.com/qnx-ports/onnxruntime
(cd onnxruntime && git submodule update --init)

make -C build-files/ports/onnxruntime/nto-aarch64-le install JLEVEL=4 2>&1 | tee ort-build.log
```

Result: `libonnxruntime.so.1.23.2` under `$QNX_TARGET/aarch64le/usr/local/lib` and the headers under
`$QNX_TARGET/usr/local/include/onnxruntime`.

## 3. Boot QNX 8.0 in QEMU

```bash
ssh-keygen -t ed25519                         # if you have no key yet
git clone https://github.com/21stStarstreet/qnx-onnxruntime-determinism
cd qnx-onnxruntime-determinism
scripts/qnx-qemu.sh build        # mkqnximage --type=qemu --arch=aarch64le, 512 MB /data
scripts/qnx-qemu.sh run          # leave this terminal open: it is the QNX console (exit: Ctrl+A x)
```

In a second terminal, once the guest has booted:

```bash
scripts/qnx-qemu.sh dhcp         # DHCP-only dnsmasq on the bridge br0, so the guest gets an address
scripts/qnx-qemu.sh ip
scripts/qnx-qemu.sh ssh "uname -a"     # should report QNX
```

Notes from our run: `mkqnximage` needs `~` written as `$HOME` after `=` in `--ssh-ident`; its own dnsmasq failed on
our machine, which is why `dhcp` starts a DHCP-only one; the default `/data` (60 MB) is too small, so the script
asks for 512 MB.

## 4. Check inference against a host reference

First download the model and a test image into the repository directory:

```bash
curl -L -o squeezenet1.1-7.onnx https://github.com/onnx/models/raw/main/validated/vision/classification/squeezenet/model/squeezenet1.1-7.onnx
curl -L -o image.jpg https://github.com/pytorch/hub/raw/master/images/dog.jpg
ls -l squeezenet1.1-7.onnx      # about 4.8 MB
```

The reference results in `results/` were made with exactly this model and this image. Then:

```bash
mkdir -p build
pip3 install --user numpy pillow onnxruntime==1.23.2 matplotlib
python3 tools/prep_input.py squeezenet1.1-7.onnx image.jpg input.bin   # writes input.bin, prints the host top-5
qcc -Vgcc_ntoaarch64le_cxx -std=gnu++17 -o build/infer_squeezenet src/infer_squeezenet.cpp \
  -I$QNX_TARGET/usr/local/include/onnxruntime -L$QNX_TARGET/aarch64le/usr/local/lib -lonnxruntime
scripts/qnx-qemu.sh deploy build/infer_squeezenet squeezenet1.1-7.onnx input.bin
scripts/qnx-qemu.sh ssh "cd /tmp/ort; LD_LIBRARY_PATH=/tmp/ort/lib ./infer_squeezenet squeezenet1.1-7.onnx input.bin 5 1"
```

The top-5 classes and scores should match the host reference. In our run they agreed to about 1e-5
(`results/squeezenet_qemu_run1.txt` against `results/squeezenet_host_reference.txt`). One inference took about
2 s in emulation; that figure is not meaningful as hardware latency.

## 5. Understand what QNX 8.0 gives you for scheduling

QNX OS 8.0 does not support the Adaptive Partitioning Scheduler, so this experiment uses what 8.0 does document:
fixed-priority `SCHED_FIFO`, `SCHED_SPORADIC` (a capped execution budget per replenishment period), and the
processor runmask. See [`scheduling-on-qnx-8.md`](scheduling-on-qnx-8.md).

## 6. Run the experiment

`src/rt_interference_demo.cpp` runs a critical thread that wakes every 10 ms and records how late it resumes, next
to an inference loop. Build and deploy it, then run the scripted scenarios:

```bash
qcc -Vgcc_ntoaarch64le_cxx -std=gnu++17 -o build/rt_interference_demo src/rt_interference_demo.cpp \
  -I$QNX_TARGET/usr/local/include/onnxruntime -L$QNX_TARGET/aarch64le/usr/local/lib -lonnxruntime
scripts/qnx-qemu.sh deploy build/rt_interference_demo     # model and input.bin are already in /tmp/ort from step 4
scripts/run-scenarios.sh 3
```

You should see, in the same order as in [`results-qemu-interference.md`](results-qemu-interference.md):

1. baseline: small wake-up lateness
2. inference above the critical priority on the same core: the critical thread does not run at all during the
   whole 15 s run
3. inference below the critical priority: close to baseline
4. inference above the critical priority with `SCHED_SPORADIC` 20 ms per 100 ms: worst delay about the budget
5. inference above the critical priority on the other core: close to baseline

Scenario 2 is expected to look like a hang; a watchdog thread ends the run so it still terminates.

## 7. Explore the trade-off

```bash
scripts/run-sporadic-sweep.sh 3          # budgets 5, 10, 20, 40 ms: latency follows the budget
scripts/run-sporadic-load-sweep.sh 3     # same, with a CPU-burning thread: throughput follows the budget
python3 tools/plot_results.py --latest   # figures of your own runs in build/img
```

See the budget inside the scheduler with QNX's kernel tracing (`tracelogger` on the target, `traceprinter` from the
SDP on the host):

```bash
scripts/run-kernel-trace.sh              # sporadic 20 ms per 100 ms; prints the priority changes and budget per period
```

The analysis shows when the kernel lowered the inference thread's priority from 70 to 5 (budget used up) and raised
it again (replenishment), and how long the critical thread waited between READY and RUNNING. See
[`kernel-trace.md`](kernel-trace.md) for what we saw.

Try your own values: `BUDGETS="2 3 5" scripts/run-sporadic-sweep.sh 3`, a different `SECS`, or run
`rt_interference_demo` by hand with `key=value` arguments (the list is at the top of the source file).

## 8. Run ONNX Runtime's own unit tests on QNX

The port's build directory also contains ONNX Runtime's unit test programs. Running them on QNX is a much broader
check of the port than one model. Copy them to the guest (about 300 MB; the 512 MB `/data` from step 3 is enough):

```bash
scripts/run-ort-tests.sh deploy
scripts/run-ort-tests.sh small       # public API, thread pools, logging, custom ops: a few minutes
scripts/run-ort-tests.sh suites onnxruntime_test_all onnxruntime_mlas_test    # background, hours in emulation
scripts/run-ort-tests.sh status      # progress; suites that crashed or failed are listed
scripts/run-ort-tests.sh fetch       # copy logs and XML reports into results/
```

`suites` runs every test suite in its own process (`scripts/guest/run-suites.sh`), because some tests crash on an
ARMv8.0 CPU and a crash would otherwise end the whole program. It also deletes the core file QNX's `dumper` writes for
each crash; these core files are as large as the test program and filled `/data` in one of our runs.

What to expect on the emulated Cortex-A57 (our results and their causes are in [`ort-unit-tests.md`](ort-unit-tests.md)):
the API tests pass completely; FP16 tests crash with `Illegal instruction` because the CPU has no FP16 arithmetic;
`StringNormalizer` tests fail because the image has no `en_US.UTF-8` locale; `onnxruntime_ep_graph_test` stops at
start-up because the port uses a shared protobuf library.

Two small checks that need no test data:

```bash
qcc -Vgcc_ntoaarch64le -o build/cpu_features_probe src/cpu_features_probe.c
scripts/qnx-qemu.sh deploy build/cpu_features_probe
scripts/qnx-qemu.sh ssh /tmp/ort/cpu_features_probe     # QNX 8.0 stops this with "Illegal instruction"
scripts/qnx-qemu.sh ssh /tmp/ort/cpu_features_probe io      # same after ThreadCtl(_NTO_TCTL_IO)
scripts/qnx-qemu.sh ssh /tmp/ort/cpu_features_probe iopriv  # reads work after ThreadCtl(_NTO_TCTL_IO_PRIV) (root)
```

`scripts/run-cpu-probe.sh` does all three runs and saves the output under `results/`.

This shows that a user program on QNX 8.0 cannot read the AArch64 ID registers, one reason why ONNX Runtime cannot
detect FP16 or dot-product support on QNX.

## 9. Look for the cause of a late wake-up in the kernel trace

With inference below the critical thread (scenario 3), we saw a single wake-up of 3.7 - 4.8 ms in about one run in
six. To see what the CPU did at that moment, repeat the scenario under kernel tracing until such a run is caught:

```bash
scripts/run-outlier-trace.sh 10
```

It keeps the trace only for a run whose worst wake-up exceeds 2.5 ms and analyses it with
`tools/analyze_outlier_trace.py`, which splits each late wake-up into "the timer made the thread READY late" and
"the thread was READY but did not get the CPU", and lists every event on that CPU in the window.

In our caught case ([`results-memlock.md`](results-memlock.md)) it was the first: the timer interrupt reached the
emulated CPU about 3 ms late while the inference thread kept running, and QNX ran the critical thread 0.037 ms after
it became ready. Check the first lines of the analysis: if it warns about dropped events, the trace is incomplete.

## 10. What you learned, and what not to conclude

- A higher-priority inference thread on the same core can starve a lower-priority critical thread completely.
- A sporadic budget bounds that delay to about the budget; under CPU contention a smaller budget also lowers the
  inference throughput, so the budget is a latency-versus-throughput setting.
- Giving the critical thread the higher priority, or using a different core, kept it at baseline level in our runs.
- ONNX Runtime's own tests largely pass on QNX 8.0, and the failures we saw each have a specific cause.
- Do **not** conclude absolute latencies from these numbers (emulation), or anything about other models, other
  hardware, or QNX versus other operating systems; we did not measure those.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `Host file 'startup-qemu-virt' not available` | install the `qemuvirt` and `virtio` packages (section 0) |
| `Cannot find brctl` / `arp` / `dnsmasq` | install `bridge-utils net-tools dnsmasq` |
| `mkqnximage --getip` finds no address | run `scripts/qnx-qemu.sh dhcp` after the guest has started |
| `No space left on device` on the guest | core files in `/var/dumper` (from crashing tests) fill `/data`: `scripts/qnx-qemu.sh ssh "rm -f /var/dumper/*.core; df -k /data"` |
| `ERROR: no result from the guest` | the guest is down or unreachable; check `scripts/qnx-qemu.sh ip` |
| `CMake 3.28 or higher is required` | install CMake 3.30.5 with pip (section 2) |
| `invalid --jobserver-auth string` | rerun the dependency step without `JLEVEL` |
| `mkdir /dev/shmem/ort: Function not implemented` | use `/tmp` (it maps to `/data`); `/dev/shmem` has no directories |
