// Real-time interference demo for QNX OS 8.0.
//
// A periodic "critical" thread measures its own wake-up lateness while an ONNX Runtime
// inference loop (SqueezeNet) runs next to it. The scheduling mechanisms of the two
// threads are configurable, so the same program can show:
//   baseline        : infer=off
//   unprotected     : infer=on, inference priority above the critical thread
//   priority        : infer=on, inference priority below the critical thread
//   sporadic budget : infer=on, inference SCHED_SPORADIC with a capped budget
// optionally with the two threads pinned to different CPUs (runmask).
//
// Usage (key=value, all optional except model/input when infer=on):
//   rt_interference_demo infer=on policy=fifo infer_prio=70 crit_prio=60
//       model=squeezenet1.1-7.onnx input=input.bin seconds=20 csv=out.csv
//
// Keys and defaults:
//   infer=off|on          (off)
//   crit_prio=N           (60)    priority of the critical thread (SCHED_FIFO)
//   infer_prio=N          (50)    priority of the inference thread
//   policy=fifo|rr|sporadic (fifo) policy of the inference thread
//   budget_ms=N           (20)    sporadic: execution budget per period
//   period_ms=N           (100)   sporadic: replenishment period
//   low_prio=N            (5)     sporadic: priority when the budget is exhausted
//   crit_cpu=N / infer_cpu=N (-1) pin to a CPU with the runmask (-1: any)
//   bg_prio=N / bg_cpu=N  (0 / -1) optional background thread that only burns CPU (FIFO,
//                         bg_prio=0 disables it); lets a sporadic budget show its throughput cost
//   memlock=off|on        (off)   on: mlockall(MCL_CURRENT|MCL_FUTURE) at start, and touch the sample
//                         buffer and part of the critical thread's stack before measuring, so the
//                         critical thread takes no page faults while it measures
//   cycle_us=N            (10000) period of the critical thread
//   seconds=N             (20)    measurement duration
//   csv=FILE              write one lateness sample (ns) per line
//
// inferences_completed counts inferences that finished inside the measurement interval.
// overruns counts 10 ms periods of the interval that the critical thread did not serve.
// Percentiles are nearest-rank: sorted[floor(p * n)], clamped to the last sample.
// SCHED_SPORADIC uses sched_ss_max_repl = 4 (maximum number of pending replenishments).
//
// Run as root (priorities above the default need privileges).

#include <onnxruntime_cxx_api.h>

#include <pthread.h>
#include <sys/mman.h>
#include <sched.h>
#include <time.h>

#ifdef __QNXNTO__
#include <sys/neutrino.h>
#endif

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <memory>
#include <numeric>
#include <string>
#include <thread>
#include <vector>

static std::map<std::string, std::string> parse_args(int argc, char** argv) {
  std::map<std::string, std::string> m;
  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    auto p = a.find('=');
    if (p == std::string::npos) {
      std::fprintf(stderr, "bad argument '%s' (expected key=value)\n", argv[i]);
      std::exit(2);
    }
    m[a.substr(0, p)] = a.substr(p + 1);
  }
  return m;
}

static int geti(const std::map<std::string, std::string>& m, const char* k, int d) {
  auto it = m.find(k);
  return it == m.end() ? d : std::atoi(it->second.c_str());
}
static std::string gets(const std::map<std::string, std::string>& m, const char* k,
                        const char* d) {
  auto it = m.find(k);
  return it == m.end() ? d : it->second;
}

static timespec ms_to_ts(int ms) {
  timespec t;
  t.tv_sec = ms / 1000;
  t.tv_nsec = static_cast<long>(ms % 1000) * 1000000L;
  return t;
}

static int64_t ts_ns(const timespec& t) {
  return static_cast<int64_t>(t.tv_sec) * 1000000000LL + t.tv_nsec;
}

static void pin_to_cpu(int cpu) {
  if (cpu < 0) return;
#ifdef __QNXNTO__
  uintptr_t mask = static_cast<uintptr_t>(1) << cpu;
  if (ThreadCtl(_NTO_TCTL_RUNMASK, reinterpret_cast<void*>(mask)) == -1)
    std::perror("ThreadCtl(RUNMASK)");
#else
  std::fprintf(stderr, "CPU pinning only implemented for QNX\n");
#endif
}

static void set_policy(const std::string& policy, int prio, int budget_ms, int period_ms,
                       int low_prio) {
  sched_param sp;
  std::memset(&sp, 0, sizeof(sp));
  sp.sched_priority = prio;
  int pol = SCHED_FIFO;
  if (policy == "rr") pol = SCHED_RR;
  if (policy == "sporadic") {
#ifdef SCHED_SPORADIC
    pol = SCHED_SPORADIC;
    sp.sched_ss_low_priority = low_prio;
    sp.sched_ss_repl_period = ms_to_ts(period_ms);
    sp.sched_ss_init_budget = ms_to_ts(budget_ms);
    sp.sched_ss_max_repl = 4;
#else
    std::fprintf(stderr, "SCHED_SPORADIC not available on this platform\n");
    std::exit(2);
#endif
  }
  int rc = pthread_setschedparam(pthread_self(), pol, &sp);
  if (rc != 0) {
    std::fprintf(stderr, "pthread_setschedparam(%s, prio %d) failed: %s\n", policy.c_str(),
                 prio, std::strerror(rc));
    std::exit(2);
  }
}

static std::vector<float> read_floats(const std::string& path, size_t n) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f || static_cast<size_t>(f.tellg()) != n * sizeof(float)) {
    std::fprintf(stderr, "cannot read %zu floats from %s\n", n, path.c_str());
    std::exit(2);
  }
  f.seekg(0);
  std::vector<float> v(n);
  f.read(reinterpret_cast<char*>(v.data()), static_cast<std::streamsize>(n * sizeof(float)));
  return v;
}

int main(int argc, char** argv) {
  auto args = parse_args(argc, argv);
  const bool infer = gets(args, "infer", "off") == "on";
  const int crit_prio = geti(args, "crit_prio", 60);
  const int infer_prio = geti(args, "infer_prio", 50);
  const std::string policy = gets(args, "policy", "fifo");
  const int budget_ms = geti(args, "budget_ms", 20);
  const int period_ms = geti(args, "period_ms", 100);
  const int low_prio = geti(args, "low_prio", 5);
  const int crit_cpu = geti(args, "crit_cpu", -1);
  const int infer_cpu = geti(args, "infer_cpu", -1);
  const int bg_prio = geti(args, "bg_prio", 0);
  const int bg_cpu = geti(args, "bg_cpu", -1);
  const int cycle_us = geti(args, "cycle_us", 10000);
  const int seconds = geti(args, "seconds", 20);
  const std::string csv = gets(args, "csv", "");
  const bool memlock = gets(args, "memlock", "off") == "on";
  if (memlock && mlockall(MCL_CURRENT | MCL_FUTURE) != 0) {
    std::perror("mlockall");
    std::exit(2);
  }

  std::atomic<bool> stop{false};
  std::atomic<bool> infer_ready{false};
  std::atomic<long> infer_count{0};
  std::atomic<long> bg_iters{0};
  // End of the measurement interval; the inference thread starts before it is known, so it
  // is published here once the interval is fixed. Only inferences that finish inside the
  // interval are counted (one still running at the end would otherwise be counted too).
  std::atomic<int64_t> interval_end_ns{INT64_MAX};
  std::atomic<int64_t> interval_start_ns{INT64_MAX};

  // ONNX Runtime objects live in main's scope so session creation (slow) is outside the
  // measured interval.
  std::unique_ptr<Ort::Env> env;
  std::unique_ptr<Ort::Session> session;
  std::vector<float> input;
  std::string in_name, out_name;
  const int64_t shape[4] = {1, 3, 224, 224};
  if (infer) {
    input = read_floats(gets(args, "input", "input.bin"), 1 * 3 * 224 * 224);
    env.reset(new Ort::Env(ORT_LOGGING_LEVEL_WARNING, "rt-demo"));
    Ort::SessionOptions opts;
    opts.SetIntraOpNumThreads(1);
    session.reset(new Ort::Session(*env, gets(args, "model", "squeezenet1.1-7.onnx").c_str(), opts));
    Ort::AllocatorWithDefaultOptions alloc;
    in_name = session->GetInputNameAllocated(0, alloc).get();
    out_name = session->GetOutputNameAllocated(0, alloc).get();
  }

  std::thread infer_thread;
  if (infer) {
    infer_thread = std::thread([&] {
      // Set the scheduling policy first, then pin: pinning at the inherited (low) priority
      // onto a CPU that is busy with a higher-priority thread would starve this thread
      // before it could raise its own priority.
      set_policy(policy, infer_prio, budget_ms, period_ms, low_prio);
      pin_to_cpu(infer_cpu);
      Ort::MemoryInfo mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
      Ort::Value tensor = Ort::Value::CreateTensor<float>(mem, input.data(), input.size(), shape, 4);
      const char* in_names[] = {in_name.c_str()};
      const char* out_names[] = {out_name.c_str()};
      infer_ready = true;
      while (!stop) {
        auto out = session->Run(Ort::RunOptions{nullptr}, in_names, &tensor, 1, out_names, 1);
        (void)out;
        timespec done;
        clock_gettime(CLOCK_MONOTONIC, &done);
        const int64_t d = ts_ns(done);
        if (d >= interval_start_ns.load() && d <= interval_end_ns.load()) ++infer_count;
      }
    });
    while (!infer_ready) std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }

  std::vector<int64_t> late_ns;
  long overruns = 0;
  timespec start_ts;
  clock_gettime(CLOCK_MONOTONIC, &start_ts);
  const int64_t end_ns = ts_ns(start_ts) + static_cast<int64_t>(seconds) * 1000000000LL;
  const int64_t cycle_ns = static_cast<int64_t>(cycle_us) * 1000;
  interval_start_ns = ts_ns(start_ts);
  interval_end_ns = end_ns;
  late_ns.reserve(static_cast<size_t>(seconds) * 1000000 / std::max(cycle_us, 1) + 16);
  if (memlock) {  // write every element once so all pages of the buffer exist before measuring
    late_ns.resize(late_ns.capacity(), 0);
    late_ns.clear();  // keeps the capacity, and therefore the touched pages
  }

  // Watchdog: if the inference thread outranks the critical thread on the same CPU, the
  // critical thread can be starved and would never finish. The watchdog runs at a higher
  // priority than both and tells the inference loop to stop at the end of the interval, so
  // the run always terminates (the starvation then shows up as a huge lateness sample).
  std::thread watchdog([&] {
    set_policy("fifo", std::max(crit_prio, infer_prio) + 10, 0, 0, 0);
    const int64_t wake = end_ns + 200000000LL;
    timespec t;
    t.tv_sec = wake / 1000000000LL;
    t.tv_nsec = wake % 1000000000LL;
    clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, nullptr);
    stop = true;
  });

  std::thread bg_thread;
  if (bg_prio > 0) {
    bg_thread = std::thread([&] {
      set_policy("fifo", bg_prio, 0, 0, 0);
      pin_to_cpu(bg_cpu);
      long n = 0;
      volatile unsigned long sink = 0;
      while (!stop) {
        for (int i = 0; i < 10000; ++i) sink = sink + i;
        ++n;
      }
      bg_iters = n;
    });
  }

  std::thread crit_thread([&] {
    // Policy first, then pin (see the inference thread): otherwise the critical thread can
    // be starved at its inherited priority before it ever reaches its real priority.
    set_policy("fifo", crit_prio, 0, 0, 0);
    pin_to_cpu(crit_cpu);
    if (memlock) {  // touch 64 KB of this thread's stack so its pages exist before measuring
      volatile char stack_touch[64 * 1024];
      for (size_t i = 0; i < sizeof(stack_touch); i += 512) stack_touch[i] = 0;
    }
    timespec now;
    // Anchor the schedule to the common start time, not to the moment this thread first gets
    // the CPU: if it is starved from the start, that starvation must show up as lateness.
    int64_t target = ts_ns(start_ts) + cycle_ns;
    const int64_t end = end_ns;
    while (target < end) {
      timespec t;
      t.tv_sec = target / 1000000000LL;
      t.tv_nsec = target % 1000000000LL;
      clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, nullptr);
      clock_gettime(CLOCK_MONOTONIC, &now);
      const int64_t n = ts_ns(now);
      late_ns.push_back(n - target);
      target += cycle_ns;
      while (target <= n) {  // missed one or more periods: skip, do not burst
        if (target < end) ++overruns;  // count only periods that belong to the interval
        target += cycle_ns;
      }
    }
  });
  crit_thread.join();
  stop = true;
  watchdog.join();
  if (infer_thread.joinable()) infer_thread.join();
  if (bg_thread.joinable()) bg_thread.join();

  if (late_ns.empty()) {
    std::printf("no samples: the critical thread never ran during the %d s interval "
                "(completely starved)\n", seconds);
    return 0;
  }
  std::vector<int64_t> s = late_ns;
  std::sort(s.begin(), s.end());
  auto pct = [&](double p) { return s[std::min(s.size() - 1, static_cast<size_t>(p * s.size()))]; };
  const double mean = std::accumulate(s.begin(), s.end(), 0.0) / s.size();
  std::printf("config: infer=%s policy=%s infer_prio=%d crit_prio=%d crit_cpu=%d infer_cpu=%d "
              "cycle_us=%d seconds=%d memlock=%s",
              infer ? "on" : "off", policy.c_str(), infer_prio, crit_prio, crit_cpu, infer_cpu,
              cycle_us, seconds, memlock ? "on" : "off");
  if (bg_prio > 0) std::printf(" bg_prio=%d bg_cpu=%d", bg_prio, bg_cpu);
  if (policy == "sporadic") std::printf(" budget_ms=%d period_ms=%d low_prio=%d", budget_ms, period_ms, low_prio);
  std::printf("\nsamples=%zu overruns=%ld inferences_completed=%ld", s.size(), overruns,
              infer_count.load());
  if (bg_prio > 0) std::printf(" bg_iterations=%ld", bg_iters.load());
  std::printf("\n");
  std::printf("critical-thread wake-up lateness (us): min %.1f  mean %.1f  p50 %.1f  p99 %.1f  "
              "p99.9 %.1f  max %.1f\n",
              s.front() / 1e3, mean / 1e3, pct(0.50) / 1e3, pct(0.99) / 1e3, pct(0.999) / 1e3,
              s.back() / 1e3);
  if (!csv.empty()) {
    std::ofstream o(csv);
    for (auto v : late_ns) o << v << "\n";
  }
  return 0;
}
