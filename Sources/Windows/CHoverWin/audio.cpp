#define NOMINMAX
#include <windows.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <avrt.h>
#include <dmo.h>
#include <endpointvolume.h>
#include <mfidl.h>
#include <mmdeviceapi.h>
#include <sapi.h>
#include <uuids.h>
#include <wmcodecdsp.h>
#include <wrl/client.h>
#include <algorithm>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>
#include "include/audio.h"

using Microsoft::WRL::ComPtr;

namespace {
struct Com {
  HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ~Com() { if (SUCCEEDED(hr)) CoUninitialize(); }
};
struct Handle {
  HANDLE h = nullptr;
  explicit Handle(HANDLE h) : h(h) {}
  ~Handle() { if (h) CloseHandle(h); }
};

ComPtr<IMMDevice> device(EDataFlow flow) {
  ComPtr<IMMDeviceEnumerator> all;
  ComPtr<IMMDevice> one;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&all)))) return nullptr;
  // The devices the user chose for calls.
  if (FAILED(all->GetDefaultAudioEndpoint(flow, flow == eCapture ? eCommunications : eConsole, &one))) return nullptr;
  return one;
}

std::wstring identifier(IMMDevice *d) {
  LPWSTR id = nullptr;
  if (!d || FAILED(d->GetId(&id))) return L"";
  std::wstring out(id);
  CoTaskMemFree(id);
  return out;
}

WAVEFORMATEX mono(int rate, bool floating) {
  WAVEFORMATEX f{};
  f.wFormatTag = floating ? WAVE_FORMAT_IEEE_FLOAT : WAVE_FORMAT_PCM;
  f.nChannels = 1;
  f.nSamplesPerSec = rate;
  f.wBitsPerSample = floating ? 32 : 16;
  f.nBlockAlign = f.wBitsPerSample / 8;
  f.nAvgBytesPerSec = rate * f.nBlockAlign;
  return f;
}

/// Windows takes the echo out of this stream itself (Windows 11, on most PCs).
bool cancelsEcho(IAudioClient *client) {
  ComPtr<IAudioEffectsManager> effects;
  if (FAILED(client->GetService(IID_PPV_ARGS(&effects)))) return false;
  AUDIO_EFFECT *list = nullptr;
  UINT32 count = 0;
  if (FAILED(effects->GetAudioEffects(&list, &count))) return false;
  bool found = false;
  for (UINT32 i = 0; i < count; i++)
    if (list[i].id == AUDIO_EFFECT_TYPE_ACOUSTIC_ECHO_CANCELLATION) {
      if (list[i].state == AUDIO_EFFECT_STATE_ON) found = true;
      else if (list[i].canSetState) found = SUCCEEDED(effects->SetAudioEffectState(list[i].id, AUDIO_EFFECT_STATE_ON));
    }
  CoTaskMemFree(list);
  return found;
}
}  // namespace

// MARK: microphone

struct hv_mic {
  bool echo;
  hv_mic_heard heard;
  void *context;
  Handle stop{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
  Handle opened{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
  int32_t status = HV_MIC_FAILED;
  std::thread thread;

  void open(int32_t value) { status = value; SetEvent(opened.h); }

  /// HV_MIC_NO_ECHO when this path cannot take the echo out: nothing was opened then.
  int32_t stream() {
    auto d = device(eCapture);
    if (!d) return HV_MIC_NONE;
    ComPtr<IAudioClient2> client;
    HRESULT hr = d->Activate(__uuidof(IAudioClient2), CLSCTX_ALL, nullptr, &client);
    if (FAILED(hr)) return hr == E_ACCESSDENIED ? HV_MIC_DENIED : HV_MIC_FAILED;
    AudioClientProperties p{};
    p.cbSize = sizeof p;
    p.eCategory = echo ? AudioCategory_Communications : AudioCategory_Speech;
    client->SetClientProperties(&p);
    auto f = mono(HV_MIC_RATE, true);
    hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY | AUDCLNT_STREAMFLAGS_NOPERSIST,
        2000000, 0, &f, nullptr);
    if (FAILED(hr)) return hr == E_ACCESSDENIED ? HV_MIC_DENIED : HV_MIC_FAILED;
    if (echo && !cancelsEcho(client.Get())) return HV_MIC_NO_ECHO;
    Handle ready{CreateEventW(nullptr, FALSE, FALSE, nullptr)};
    ComPtr<IAudioCaptureClient> capture;
    if (FAILED(client->SetEventHandle(ready.h)) || FAILED(client->GetService(IID_PPV_ARGS(&capture))) || FAILED(client->Start())) return HV_MIC_FAILED;
    open(HV_MIC_OK);
    HANDLE wait[] = {stop.h, ready.h};
    std::vector<float> silence;
    while (WaitForMultipleObjects(2, wait, FALSE, 1000) != WAIT_OBJECT_0) {
      UINT32 frames = 0;
      while (SUCCEEDED(hr = capture->GetNextPacketSize(&frames)) && frames) {
        BYTE *data = nullptr;
        DWORD flags = 0;
        if (FAILED(hr = capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr))) break;
        if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
          silence.assign(frames, 0);
          heard(context, silence.data(), (int32_t)frames);
        } else heard(context, (const float *)data, (int32_t)frames);
        capture->ReleaseBuffer(frames);
      }
      if (FAILED(hr)) { heard(context, nullptr, 0); break; }  // unplugged
    }
    client->Stop();
    return HV_MIC_OK;
  }

  struct Buffer : IMediaBuffer {
    std::vector<BYTE> bytes;
    DWORD length = 0;
    explicit Buffer(size_t n) : bytes(n) {}
    STDMETHODIMP QueryInterface(REFIID id, void **out) override {
      if (id != IID_IUnknown && id != IID_IMediaBuffer) { *out = nullptr; return E_NOINTERFACE; }
      *out = this;
      return S_OK;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return 2; }  // lives on the capture thread's stack
    STDMETHODIMP_(ULONG) Release() override { return 1; }
    STDMETHODIMP SetLength(DWORD n) override { length = n; return S_OK; }
    STDMETHODIMP GetMaxLength(DWORD *n) override { *n = (DWORD)bytes.size(); return S_OK; }
    STDMETHODIMP GetBufferAndLength(BYTE **data, DWORD *n) override {
      if (data) *data = bytes.data();
      if (n) *n = length;
      return S_OK;
    }
  };

  /// The echo canceller that comes with every Windows: it opens the microphone and listens to the output itself.
  int32_t canceller() {
    if (!device(eRender)) return HV_MIC_NO_ECHO;
    ComPtr<IMediaObject> dmo;
    ComPtr<IPropertyStore> settings;
    if (FAILED(CoCreateInstance(CLSID_CWMAudioAEC, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dmo))) || FAILED(dmo.As(&settings))) return HV_MIC_NO_ECHO;
    auto set = [&](const PROPERTYKEY &key, VARTYPE type, LONG value) {
      PROPVARIANT v;
      PropVariantInit(&v);
      v.vt = type;
      if (type == VT_BOOL) v.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
      else v.lVal = value;
      return SUCCEEDED(settings->SetValue(key, v));
    };
    if (!set(MFPKEY_WMAAECMA_SYSTEM_MODE, VT_I4, 0 /* one microphone, echo cancellation */)) return HV_MIC_NO_ECHO;
    set(MFPKEY_WMAAECMA_DMO_SOURCE_MODE, VT_BOOL, 1);
    set(MFPKEY_WMAAECMA_FEATURE_MODE, VT_BOOL, 1);
    set(MFPKEY_WMAAECMA_FEATR_AGC, VT_BOOL, 0);
    auto f = mono(HV_MIC_RATE, false);
    DMO_MEDIA_TYPE type{};
    type.majortype = MEDIATYPE_Audio;
    type.subtype = MEDIASUBTYPE_PCM;
    type.lSampleSize = f.nBlockAlign;
    type.bFixedSizeSamples = TRUE;
    type.formattype = FORMAT_WaveFormatEx;
    type.cbFormat = sizeof f;
    type.pbFormat = (BYTE *)&f;
    if (FAILED(dmo->SetOutputType(0, &type, 0)) || FAILED(dmo->AllocateStreamingResources())) return HV_MIC_NO_ECHO;
    Buffer buffer(HV_MIC_RATE * 2);
    std::vector<float> samples;
    bool started = false;
    int failures = 0;
    while (WaitForSingleObject(stop.h, 10) == WAIT_TIMEOUT) {
      DMO_OUTPUT_DATA_BUFFER out{};
      do {
        buffer.length = 0;
        out = {};
        out.pBuffer = &buffer;
        DWORD ignored = 0;
        HRESULT hr = dmo->ProcessOutput(0, 1, &out, &ignored);
        if (FAILED(hr)) {
          if (!started) return hr == E_ACCESSDENIED ? HV_MIC_DENIED : HV_MIC_NO_ECHO;
          if (++failures > 20) { heard(context, nullptr, 0); return HV_MIC_OK; }
          break;
        }
        failures = 0;
        if (!started) { started = true; open(HV_MIC_OK); }
        if (hr == S_FALSE || !buffer.length) break;
        auto pcm = (const int16_t *)buffer.bytes.data();
        samples.resize(buffer.length / 2);
        for (size_t i = 0; i < samples.size(); i++) samples[i] = pcm[i] / 32768.f;
        heard(context, samples.data(), (int32_t)samples.size());
      } while (out.dwStatus & DMO_OUTPUT_DATA_BUFFERF_INCOMPLETE);
    }
    dmo->FreeStreamingResources();
    return HV_MIC_OK;
  }

  void run() {
    Com com;
    DWORD task = 0;
    HANDLE mm = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task);
    int32_t result = stream();
    if (result == HV_MIC_NO_ECHO) result = canceller();
    if (mm) AvRevertMmThreadCharacteristics(mm);
    if (WaitForSingleObject(opened.h, 0) == WAIT_TIMEOUT) open(result);
  }
};

hv_mic *hv_mic_open(bool echo, hv_mic_heard heard, void *context, int32_t *status) {
  auto mic = new hv_mic{echo, heard, context};
  mic->thread = std::thread([mic] { mic->run(); });
  bool answered = WaitForSingleObject(mic->opened.h, 8000) == WAIT_OBJECT_0;
  *status = answered ? mic->status : HV_MIC_FAILED;
  if (*status == HV_MIC_OK) return mic;
  hv_mic_close(mic);
  return nullptr;
}

void hv_mic_close(hv_mic *mic) {
  SetEvent(mic->stop.h);
  if (mic->thread.joinable()) mic->thread.join();
  delete mic;
}

int32_t hv_mic_id(uint16_t *out, int32_t capacity) {
  Com com;
  auto id = identifier(device(eCapture).Get());
  int32_t n = std::min<int32_t>((int32_t)id.size(), capacity);
  memcpy(out, id.data(), n * 2);
  return n;
}

bool hv_privacy_allows(const char *name) {
  std::wstring device(name, name + strlen(name));
  auto base = L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\" + device;
  auto denied = [](HKEY root, const std::wstring &path) {
    wchar_t value[32]{};
    DWORD size = sizeof value;
    return RegGetValueW(root, path.c_str(), L"Value", RRF_RT_REG_SZ, nullptr, value, &size) == ERROR_SUCCESS && !_wcsicmp(value, L"Deny");
  };
  return !denied(HKEY_LOCAL_MACHINE, base) && !denied(HKEY_CURRENT_USER, base) && !denied(HKEY_CURRENT_USER, base + L"\\NonPackaged");
}

// MARK: player

struct hv_player {
  int32_t rate;
  hv_player_done done;
  void *context;
  std::mutex lock;
  std::deque<std::vector<float>> queue;
  size_t at = 0;         // samples of the first piece already given to Windows
  bool flushing = false;
  Handle stop{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
  std::thread thread;

  void run() {
    Com com;
    while (WaitForSingleObject(stop.h, 0) == WAIT_TIMEOUT)
      if (!play() && WaitForSingleObject(stop.h, 500) == WAIT_OBJECT_0) return;  // no output now: look for one again
  }

  bool play() {
    auto d = device(eRender);
    ComPtr<IAudioClient> client;
    ComPtr<IAudioRenderClient> render;
    auto f = mono(rate, true);
    Handle ready{CreateEventW(nullptr, FALSE, FALSE, nullptr)};
    UINT32 size = 0;
    if (!d || FAILED(d->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, &client)) ||
        FAILED(client->Initialize(AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, 1000000, 0, &f, nullptr)) ||
        FAILED(client->SetEventHandle(ready.h)) || FAILED(client->GetBufferSize(&size)) || FAILED(client->GetService(IID_PPV_ARGS(&render))) ||
        FAILED(client->Start()))
      return false;
    HANDLE wait[] = {stop.h, ready.h};
    UINT64 written = 0;
    std::deque<UINT64> ends;  // where each piece ends, in samples since the start
    while (WaitForMultipleObjects(2, wait, FALSE, 1000) != WAIT_OBJECT_0) {
      UINT32 padding = 0;
      if (FAILED(client->GetCurrentPadding(&padding))) return false;
      int heard = 0;
      while (!ends.empty() && ends.front() + padding <= written) { ends.pop_front(); heard++; }
      UINT32 room = size - padding;
      {
        std::lock_guard g(lock);
        if (flushing) {
          flushing = false;
          heard = 0;
          ends.clear();
          client->Stop();
          client->Reset();
          client->Start();
          room = size;
        }
        if (room) {
          BYTE *out = nullptr;
          if (FAILED(render->GetBuffer(room, &out))) return false;
          auto to = (float *)out;
          UINT32 filled = 0;
          while (filled < room && !queue.empty()) {
            auto &piece = queue.front();
            size_t n = std::min<size_t>(room - filled, piece.size() - at);
            memcpy(to + filled, piece.data() + at, n * sizeof(float));
            filled += (UINT32)n;
            at += n;
            if (at == piece.size()) { ends.push_back(written + filled); queue.pop_front(); at = 0; }
          }
          std::fill(to + filled, to + room, 0.f);
          render->ReleaseBuffer(room, 0);
          written += room;
        }
      }
      for (int i = 0; i < heard; i++) done(context);
    }
    client->Stop();
    return true;
  }
};

hv_player *hv_player_open(int32_t rate, hv_player_done done, void *context) {
  auto p = new hv_player{rate, done, context};
  p->thread = std::thread([p] { p->run(); });
  return p;
}
bool hv_player_play(hv_player *p, const float *samples, int32_t count) {
  if (count <= 0) return false;
  std::lock_guard g(p->lock);
  p->queue.emplace_back(samples, samples + count);
  return true;
}
void hv_player_flush(hv_player *p) {
  std::lock_guard g(p->lock);
  p->queue.clear();
  p->at = 0;
  p->flushing = true;
}
void hv_player_close(hv_player *p) {
  SetEvent(p->stop.h);
  p->thread.join();
  delete p;
}

// MARK: volume

static ComPtr<IAudioEndpointVolume> endpointVolume() {
  ComPtr<IAudioEndpointVolume> v;
  if (auto d = device(eRender)) d->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, &v);
  return v;
}
float hv_volume(void) {
  Com com;
  auto v = endpointVolume();
  float level = -1;
  return v && SUCCEEDED(v->GetMasterVolumeLevelScalar(&level)) ? level : -1;
}
bool hv_set_volume(float level) {
  Com com;
  auto v = endpointVolume();
  return v && SUCCEEDED(v->SetMasterVolumeLevelScalar(std::clamp(level, 0.f, 1.f), nullptr));
}
int32_t hv_muted(void) {
  Com com;
  auto v = endpointVolume();
  BOOL on = FALSE;
  return v && SUCCEEDED(v->GetMute(&on)) ? on != FALSE : -1;
}
bool hv_set_muted(bool on) {
  Com com;
  auto v = endpointVolume();
  return v && SUCCEEDED(v->SetMute(on, nullptr));
}

// MARK: spoken replies

struct hv_voice {
  struct Line { uint32_t id; std::wstring text; std::string language; int32_t rate; };
  hv_voice_done done;
  void *context;
  std::mutex lock;
  std::condition_variable changed;
  std::deque<Line> lines;
  bool stopping = false, closing = false;
  std::thread thread;

  static void choose(ISpVoice *voice, const std::string &language) {
    ComPtr<ISpObjectTokenCategory> category;
    ComPtr<IEnumSpObjectTokens> found;
    ComPtr<ISpObjectToken> token;
    if (FAILED(CoCreateInstance(CLSID_SpObjectTokenCategory, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&category))) || FAILED(category->SetId(SPCAT_VOICES, FALSE))) return;
    std::wstring name(language.begin(), language.end());
    LCID id = LocaleNameToLCID(name.c_str(), LOCALE_ALLOW_NEUTRAL_NAMES);
    if (!id) return;
    // "fr-CH" falls back to any French voice.
    ULONG count = 0;
    wchar_t want[32];
    swprintf_s(want, L"Language=%x", id);
    if (SUCCEEDED(category->EnumTokens(want, nullptr, &found)) && found && found->Next(1, &token, nullptr) == S_OK) { voice->SetVoice(token.Get()); return; }
    found.Reset();
    if (FAILED(category->EnumTokens(nullptr, nullptr, &found)) || !found || FAILED(found->GetCount(&count))) return;
    for (ULONG i = 0; i < count; i++) {
      token.Reset();
      ComPtr<ISpDataKey> attributes;
      LPWSTR value = nullptr;
      if (found->Next(1, &token, nullptr) != S_OK || FAILED(token->OpenKey(L"Attributes", &attributes)) || FAILED(attributes->GetStringValue(L"Language", &value))) continue;
      bool same = PRIMARYLANGID(wcstoul(value, nullptr, 16)) == PRIMARYLANGID(id);
      CoTaskMemFree(value);
      if (same) { voice->SetVoice(token.Get()); return; }
    }
  }

  void run() {
    Com com;
    for (;;) {
      Line line;
      {
        std::unique_lock g(lock);
        changed.wait(g, [&] { return closing || !lines.empty(); });
        if (closing) return;
        line = lines.front();
        lines.pop_front();
        stopping = false;
      }
      ComPtr<ISpVoice> voice;
      bool finished = false;
      if (SUCCEEDED(CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&voice)))) {
        if (!line.language.empty()) choose(voice.Get(), line.language);
        voice->SetRate(line.rate);
        if (SUCCEEDED(voice->Speak(line.text.c_str(), SPF_ASYNC | SPF_IS_NOT_XML, nullptr))) {
          while (!(finished = voice->WaitUntilDone(30) == S_OK)) {
            std::lock_guard g(lock);
            if (stopping || closing) { voice->Speak(nullptr, SPF_PURGEBEFORESPEAK, nullptr); break; }
          }
        }
      }
      done(context, line.id, finished);
    }
  }
};

hv_voice *hv_voice_open(hv_voice_done done, void *context) {
  auto v = new hv_voice{done, context};
  v->thread = std::thread([v] { v->run(); });
  return v;
}
void hv_voice_say(hv_voice *v, uint32_t id, const uint16_t *text, const char *language, int32_t rate) {
  { std::lock_guard g(v->lock); v->lines.push_back({id, (const wchar_t *)text, language ? language : "", rate}); }
  v->changed.notify_one();
}
void hv_voice_stop(hv_voice *v) {
  std::deque<hv_voice::Line> dropped;
  { std::lock_guard g(v->lock); dropped.swap(v->lines); v->stopping = true; }
  for (auto &line : dropped) v->done(v->context, line.id, false);
}
void hv_voice_close(hv_voice *v) {
  { std::lock_guard g(v->lock); v->closing = true; }
  v->changed.notify_one();
  v->thread.join();
  delete v;
}
