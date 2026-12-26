#define NOMINMAX
#include <windows.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <memory>
#include <string>
#include <vector>
#include "include/neural.h"

// MARK: Silero VAD

/// The network of scripts/silero-vad.py, layer by layer. Its weights are read where the Core ML model keeps them, so both
/// platforms hear with the same file.
struct hv_vad {
  std::vector<uint8_t> file;
  const float *stft, *w1, *b1, *w2, *b2, *w3, *b3, *w4, *b4, *ih, *ibias, *hh, *hbias, *last;
  float lastBias = 0;

  /// The values of the tensor whose record begins at `offset`. A record: a mark, a type, the size and the place of the values.
  const float *tensor(size_t offset, size_t count) const {
    struct Record { uint32_t mark, type; uint64_t size, at; } r;
    if (offset + sizeof r > file.size()) return nullptr;
    memcpy(&r, file.data() + offset, sizeof r);
    if (r.mark != 0xDEADBEEF || r.type != 2 || r.size != count * 4 || r.at + r.size > file.size()) return nullptr;
    return (const float *)(file.data() + r.at);
  }
};

hv_vad *hv_vad_open(const uint8_t *weights, int64_t size) {
  auto v = std::make_unique<hv_vad>();
  v->file.assign(weights, weights + size);
  // The offsets of Resources/SileroVAD.mlmodelc/model.mil.
  struct { const float **to; size_t offset, count; } all[] = {
      {&v->last, 64, 128},          {&v->hbias, 640, 512},           {&v->hh, 2752, 512 * 128},  {&v->ibias, 264960, 512},
      {&v->ih, 267072, 512 * 128},  {&v->b4, 529280, 128},           {&v->w4, 529856, 128 * 64 * 3}, {&v->b3, 628224, 64},
      {&v->w3, 628544, 64 * 64 * 3}, {&v->b2, 677760, 64},           {&v->w2, 678080, 64 * 128 * 3}, {&v->b1, 776448, 128},
      {&v->w1, 777024, 128 * 129 * 3}, {&v->stft, 975232, 258 * 256},
  };
  for (auto &t : all)
    if (!(*t.to = v->tensor(t.offset, t.count))) return nullptr;
  v->lastBias = -0x1.304904p-1f;  // written in model.mil itself
  return v.release();
}
void hv_vad_close(hv_vad *v) { delete v; }

/// Three wide, one of padding on each side. Channels by time.
static std::vector<float> convolve(const std::vector<float> &x, int in, int length, const float *w, const float *b, int out, int stride) {
  int size = (length - 1) / stride + 1;
  std::vector<float> y((size_t)out * size);
  for (int o = 0; o < out; o++)
    for (int t = 0; t < size; t++) {
      float sum = b[o];
      for (int k = 0; k < 3; k++) {
        int at = t * stride + k - 1;
        if (at < 0 || at >= length) continue;
        const float *weights = w + ((size_t)o * in * 3) + k;
        for (int i = 0; i < in; i++) sum += weights[i * 3] * x[(size_t)i * length + at];
      }
      y[(size_t)o * size + t] = std::max(0.f, sum);
    }
  return y;
}
static float sigmoid(float x) { return 1 / (1 + std::exp(-x)); }

float hv_vad_hear(hv_vad *v, const float *audio, float *memory) {
  const int samples = 576, pad = 64, window = 256, hop = 128, bins = 129, hidden = 128;
  float wave[samples + pad];
  memcpy(wave, audio, sizeof(float) * samples);
  for (int i = 0; i < pad; i++) wave[samples + i] = audio[samples - 2 - i];  // reflected
  const int frames = (samples + pad - window) / hop + 1;
  std::vector<float> x((size_t)bins * frames);
  for (int t = 0; t < frames; t++)
    for (int f = 0; f < bins; f++) {
      float re = 0, im = 0;
      const float *a = v->stft + (size_t)f * window, *b = v->stft + (size_t)(f + bins) * window, *s = wave + t * hop;
      for (int i = 0; i < window; i++) { re += a[i] * s[i]; im += b[i] * s[i]; }
      x[(size_t)f * frames + t] = std::sqrt(re * re + im * im);
    }
  x = convolve(x, bins, frames, v->w1, v->b1, 128, 1);
  x = convolve(x, 128, frames, v->w2, v->b2, 64, 2);
  int half = (frames - 1) / 2 + 1, quarter = (half - 1) / 2 + 1;
  x = convolve(x, 64, half, v->w3, v->b3, 64, 2);
  x = convolve(x, 64, quarter, v->w4, v->b4, 128, 1);
  if (quarter != 1) return std::numeric_limits<float>::quiet_NaN();
  float *h = memory, *c = memory + hidden, gates[4 * 128];
  for (int g = 0; g < 4 * hidden; g++) {
    float sum = v->ibias[g] + v->hbias[g];
    for (int i = 0; i < hidden; i++) sum += v->ih[g * hidden + i] * x[i] + v->hh[g * hidden + i] * h[i];
    gates[g] = sum;
  }
  float speech = v->lastBias;
  for (int i = 0; i < hidden; i++) {
    c[i] = sigmoid(gates[hidden + i]) * c[i] + sigmoid(gates[i]) * std::tanh(gates[2 * hidden + i]);
    h[i] = sigmoid(gates[3 * hidden + i]) * std::tanh(c[i]);
    speech += v->last[i] * std::max(0.f, h[i]);
  }
  return sigmoid(speech);
}

// MARK: Parakeet

#if __has_include("onnxruntime/onnxruntime_c_api.h")
#include "onnxruntime/onnxruntime_c_api.h"

namespace {
struct Failure { std::string what; };
}
struct hv_asr {
  const OrtApi *api = nullptr;
  OrtEnv *env = nullptr;
  OrtMemoryInfo *memory = nullptr;
  OrtSession *mel = nullptr, *encoder = nullptr, *decoder = nullptr;

  void check(OrtStatus *status) const {
    if (!status) return;
    Failure f{api->GetErrorMessage(status)};
    api->ReleaseStatus(status);
    throw f;
  }
  struct Value {
    const OrtApi *api = nullptr;
    OrtValue *v = nullptr;
    Value() = default;
    Value(const OrtApi *api, OrtValue *v) : api(api), v(v) {}
    Value(Value &&o) noexcept : api(o.api), v(o.v) { o.v = nullptr; }
    Value &operator=(Value &&o) noexcept { std::swap(api, o.api); std::swap(v, o.v); return *this; }
    ~Value() { if (v) api->ReleaseValue(v); }
  };
  template <class T> Value tensor(T *data, std::vector<int64_t> shape, ONNXTensorElementDataType type) const {
    size_t n = 1;
    for (auto d : shape) n *= (size_t)d;
    OrtValue *v = nullptr;
    check(api->CreateTensorWithDataAsOrtValue(memory, data, n * sizeof(T), shape.data(), shape.size(), type, &v));
    return {api, v};
  }
  template <class T> T *data(const Value &v) const {
    void *p = nullptr;
    check(api->GetTensorMutableData(v.v, &p));
    return (T *)p;
  }
  std::vector<int64_t> shape(const Value &v) const {
    OrtTensorTypeAndShapeInfo *info = nullptr;
    size_t n = 0;
    check(api->GetTensorTypeAndShape(v.v, &info));
    std::vector<int64_t> out;
    if (!api->GetDimensionsCount(info, &n)) { out.resize(n); (void)api->GetDimensions(info, out.data(), n); }
    api->ReleaseTensorTypeAndShapeInfo(info);
    return out;
  }
  std::vector<Value> run(OrtSession *s, std::vector<const char *> names, std::vector<const OrtValue *> in, std::vector<const char *> outs) const {
    std::vector<OrtValue *> raw(outs.size());
    check(api->Run(s, nullptr, names.data(), in.data(), in.size(), outs.data(), outs.size(), raw.data()));
    std::vector<Value> out;
    for (auto v : raw) out.emplace_back(api, v);
    return out;
  }
  ~hv_asr() {
    if (!api) return;
    for (auto s : {mel, encoder, decoder}) if (s) api->ReleaseSession(s);
    if (memory) api->ReleaseMemoryInfo(memory);
    if (env) api->ReleaseEnv(env);
  }
};

hv_asr *hv_asr_open(const uint16_t *library, const uint16_t *folder, char *error, int32_t capacity) {
  auto fail = [&](const std::string &what) { strncpy_s(error, (size_t)capacity, what.c_str(), _TRUNCATE); return nullptr; };
  // Only that file, and only system folders for what it needs.
  HMODULE dll = LoadLibraryExW((const wchar_t *)library, nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!dll) return fail("onnxruntime.dll did not load");
  auto base = (const OrtApiBase *(*)())(void *)GetProcAddress(dll, "OrtGetApiBase");
  auto asr = std::make_unique<hv_asr>();
  if (!base || !(asr->api = base()->GetApi(ORT_API_VERSION))) return fail("another onnxruntime.dll");
  auto api = asr->api;
  OrtSessionOptions *options = nullptr;
  try {
    asr->check(api->CreateEnv(ORT_LOGGING_LEVEL_FATAL, "hover", &asr->env));
    asr->check(api->DisableTelemetryEvents(asr->env));
    asr->check(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &asr->memory));
    asr->check(api->CreateSessionOptions(&options));
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    asr->check(api->SetIntraOpNumThreads(options, std::clamp((int)info.dwNumberOfProcessors / 2, 1, 8)));
    asr->check(api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL));
    // No thread spins between two sentences.
    asr->check(api->AddSessionConfigEntry(options, "session.intra_op.allow_spinning", "0"));
    std::wstring at((const wchar_t *)folder);
    asr->check(api->CreateSession(asr->env, (at + L"\\nemo128.onnx").c_str(), options, &asr->mel));
    asr->check(api->CreateSession(asr->env, (at + L"\\encoder-model.int8.onnx").c_str(), options, &asr->encoder));
    asr->check(api->CreateSession(asr->env, (at + L"\\decoder_joint-model.int8.onnx").c_str(), options, &asr->decoder));
  } catch (const Failure &f) {
    if (options) api->ReleaseSessionOptions(options);
    return fail(f.what);
  }
  api->ReleaseSessionOptions(options);
  return asr.release();
}
void hv_asr_close(hv_asr *asr) { delete asr; }

/// Greedy token-and-duration decoding, as in Parakeet.swift: on each frame the best allowed token (the blank among them) and how many
/// frames to skip; a token moves the prediction network forward.
int32_t hv_asr_read(hv_asr *a, const float *samples, int32_t count, const uint8_t *allowed, int32_t vocabulary, int32_t *tokens, int32_t capacity) {
  const auto F = ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT;
  const auto L = ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64;
  const auto I = ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32;
  try {
    std::vector<float> audio(samples, samples + count);
    if (audio.size() < 1600) audio.resize(1600);
    int64_t length = (int64_t)audio.size();
    auto wave = a->tensor(audio.data(), {1, length}, F), size = a->tensor(&length, {1}, L);
    auto mel = a->run(a->mel, {"waveforms", "waveforms_lens"}, {wave.v, size.v}, {"features", "features_lens"});
    auto heard = a->run(a->encoder, {"audio_signal", "length"}, {mel[0].v, mel[1].v}, {"outputs", "encoded_lengths"});
    auto shape = a->shape(heard[0]);
    if (shape.size() != 3) return -1;
    const int64_t width = shape[1], room = shape[2], frames = std::min(room, *a->data<int64_t>(heard[1]));
    const float *encoded = a->data<float>(heard[0]);
    std::vector<float> frame((size_t)width), h(2 * 640), c(2 * 640);
    const int32_t blank = vocabulary;
    int32_t last = blank, one = 1, found = 0;
    int onFrame = 0;
    for (int64_t t = 0; t < frames;) {
      for (int64_t i = 0; i < width; i++) frame[(size_t)i] = encoded[i * room + t];
      auto x = a->tensor(frame.data(), {1, width, 1}, F), target = a->tensor(&last, {1, 1}, I), n = a->tensor(&one, {1}, I);
      auto s1 = a->tensor(h.data(), {2, 1, 640}, F), s2 = a->tensor(c.data(), {2, 1, 640}, F);
      auto out = a->run(a->decoder, {"encoder_outputs", "targets", "target_length", "input_states_1", "input_states_2"}, {x.v, target.v, n.v, s1.v, s2.v},
                        {"outputs", "output_states_1", "output_states_2"});
      auto ranked = a->shape(out[0]);
      const int64_t total = ranked.empty() ? 0 : ranked.back();
      if (total <= vocabulary + 1) return -1;
      const float *score = a->data<float>(out[0]);
      int32_t token = blank;
      for (int32_t k = 0; k < vocabulary; k++) if (allowed[k] && score[k] > score[token]) token = k;
      int64_t skip = std::max_element(score + vocabulary + 1, score + total) - (score + vocabulary + 1);
      if (token != blank) {
        if (found == capacity) return found;
        tokens[found++] = last = token;
        memcpy(h.data(), a->data<float>(out[1]), h.size() * 4);
        memcpy(c.data(), a->data<float>(out[2]), c.size() * 4);
        onFrame++;
      }
      // A blank, or too many tokens on one frame, always moves on.
      if (skip == 0 && (token == blank || onFrame >= 10)) skip = 1;
      if (skip) onFrame = 0;
      t += skip;
    }
    return found;
  } catch (const Failure &) { return -1; }
}
#else
hv_asr *hv_asr_open(const uint16_t *, const uint16_t *, char *error, int32_t capacity) {
  strncpy_s(error, (size_t)capacity, "built without ONNX Runtime", _TRUNCATE);
  return nullptr;
}
void hv_asr_close(hv_asr *) {}
int32_t hv_asr_read(hv_asr *, const float *, int32_t, const uint8_t *, int32_t, int32_t *, int32_t) { return -1; }
#endif
