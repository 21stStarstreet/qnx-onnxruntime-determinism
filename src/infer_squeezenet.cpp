// Minimal ONNX Runtime inference check for QNX (aarch64le).
// Loads an ONNX model + a raw float32 input tensor (NCHW), runs N inferences,
// prints top-5 classes and latency statistics.
//
// Usage: infer_squeezenet <model.onnx> <input.bin> [runs=50] [warmup=5]
//
// input.bin must contain exactly 1*3*224*224 float32 values (see prep_input.py).

#include <onnxruntime_cxx_api.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <numeric>
#include <string>
#include <vector>

static std::vector<float> read_floats(const char* path, size_t expected) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) {
    std::fprintf(stderr, "cannot open %s\n", path);
    std::exit(2);
  }
  const size_t bytes = static_cast<size_t>(f.tellg());
  if (bytes != expected * sizeof(float)) {
    std::fprintf(stderr, "%s: expected %zu bytes, got %zu\n", path,
                 expected * sizeof(float), bytes);
    std::exit(2);
  }
  f.seekg(0);
  std::vector<float> v(expected);
  f.read(reinterpret_cast<char*>(v.data()), static_cast<std::streamsize>(bytes));
  return v;
}

int main(int argc, char** argv) {
  if (argc < 3) {
    std::fprintf(stderr, "usage: %s model.onnx input.bin [runs] [warmup]\n", argv[0]);
    return 2;
  }
  const char* model_path = argv[1];
  const char* input_path = argv[2];
  const int runs = argc > 3 ? std::atoi(argv[3]) : 50;
  const int warmup = argc > 4 ? std::atoi(argv[4]) : 5;

  constexpr int64_t kN = 1, kC = 3, kH = 224, kW = 224;
  std::vector<int64_t> shape = {kN, kC, kH, kW};
  std::vector<float> input = read_floats(input_path, kN * kC * kH * kW);

  Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "qnx-ort-demo");
  Ort::SessionOptions opts;
  opts.SetIntraOpNumThreads(1);  // single thread: keeps timing deterministic
  opts.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);

  Ort::Session session(env, model_path, opts);
  Ort::AllocatorWithDefaultOptions alloc;

  auto in_name = session.GetInputNameAllocated(0, alloc);
  auto out_name = session.GetOutputNameAllocated(0, alloc);
  const char* in_names[] = {in_name.get()};
  const char* out_names[] = {out_name.get()};
  std::printf("input : %s\noutput: %s\n", in_name.get(), out_name.get());

  Ort::MemoryInfo mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
  Ort::Value tensor = Ort::Value::CreateTensor<float>(
      mem, input.data(), input.size(), shape.data(), shape.size());

  std::vector<double> lat_ms;
  lat_ms.reserve(runs);
  std::vector<Ort::Value> out;
  for (int i = 0; i < warmup + runs; ++i) {
    auto t0 = std::chrono::steady_clock::now();
    out = session.Run(Ort::RunOptions{nullptr}, in_names, &tensor, 1, out_names, 1);
    auto t1 = std::chrono::steady_clock::now();
    if (i >= warmup)
      lat_ms.push_back(std::chrono::duration<double, std::milli>(t1 - t0).count());
  }

  const float* scores = out[0].GetTensorData<float>();
  const size_t n = out[0].GetTensorTypeAndShapeInfo().GetElementCount();
  std::vector<size_t> idx(n);
  std::iota(idx.begin(), idx.end(), 0);
  const size_t k = std::min<size_t>(5, n);
  std::partial_sort(idx.begin(), idx.begin() + k, idx.end(),
                    [&](size_t a, size_t b) { return scores[a] > scores[b]; });
  std::printf("top-%zu (class index: score):\n", k);
  for (size_t i = 0; i < k; ++i) std::printf("  %zu: %.5f\n", idx[i], scores[idx[i]]);

  std::sort(lat_ms.begin(), lat_ms.end());
  auto pct = [&](double p) {
    return lat_ms[std::min(lat_ms.size() - 1, static_cast<size_t>(p * lat_ms.size()))];
  };
  const double mean = std::accumulate(lat_ms.begin(), lat_ms.end(), 0.0) / lat_ms.size();
  std::printf("latency over %zu runs (ms): min %.3f  mean %.3f  p50 %.3f  p95 %.3f  p99 %.3f  max %.3f\n",
              lat_ms.size(), lat_ms.front(), mean, pct(0.50), pct(0.95), pct(0.99), lat_ms.back());
  return 0;
}
