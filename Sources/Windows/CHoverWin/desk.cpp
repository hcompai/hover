#define NOMINMAX
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>
#include <atomic>
#include <mutex>
#include <string>
#include <thread>
#include "include/desk.h"
#include "include/image.h"

using Microsoft::WRL::ComPtr;

// MARK: the user's input

struct hv_watch {
  hv_input_seen seen;
  void *context;
  std::thread thread;
  DWORD id = 0;
  POINT last{};
};
static std::atomic<hv_watch *> watching{nullptr};

static bool mine(HWND window) {
  DWORD pid = 0;
  return window && GetWindowThreadProcessId(window, &pid) && pid == GetCurrentProcessId();
}
static LRESULT CALLBACK keySeen(int code, WPARAM message, LPARAM data) {
  if (auto w = watching.load(); code == HC_ACTION && w) {
    auto k = (KBDLLHOOKSTRUCT *)data;
    hv_input i{};
    i.kind = HV_INPUT_KEY;
    i.down = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
    i.extended = k->flags & LLKHF_EXTENDED;
    i.vk = (uint16_t)k->vkCode;
    i.scan = (uint16_t)k->scanCode;
    i.tag = (int64_t)k->dwExtraInfo;
    i.own = mine(GetForegroundWindow());
    w->seen(w->context, &i);
  }
  return CallNextHookEx(nullptr, code, message, data);
}
static LRESULT CALLBACK mouseSeen(int code, WPARAM message, LPARAM data) {
  if (auto w = watching.load(); code == HC_ACTION && w) {
    auto m = (MSLLHOOKSTRUCT *)data;
    hv_input i{};
    switch (message) {
      case WM_MOUSEMOVE: i.kind = HV_INPUT_MOVE; break;
      case WM_LBUTTONDOWN: i.down = true; [[fallthrough]];
      case WM_LBUTTONUP: i.kind = HV_INPUT_LEFT; break;
      case WM_RBUTTONDOWN: i.down = true; [[fallthrough]];
      case WM_RBUTTONUP: i.kind = HV_INPUT_RIGHT; break;
      case WM_MBUTTONDOWN: case WM_XBUTTONDOWN: i.down = true; [[fallthrough]];
      case WM_MBUTTONUP: case WM_XBUTTONUP: i.kind = HV_INPUT_OTHER; break;
      case WM_MOUSEWHEEL: i.kind = HV_INPUT_WHEEL; break;
      case WM_MOUSEHWHEEL: i.kind = HV_INPUT_HWHEEL; break;
      default: break;
    }
    if (i.kind) {
      if (i.kind == HV_INPUT_WHEEL || i.kind == HV_INPUT_HWHEEL) i.wheel = GET_WHEEL_DELTA_WPARAM(m->mouseData);
      i.x = m->pt.x;
      i.y = m->pt.y;
      // The place of the pointer before this movement: the hook runs before Windows moves it.
      POINT now;
      if (i.kind == HV_INPUT_MOVE && GetCursorPos(&now)) { i.dx = i.x - now.x; i.dy = i.y - now.y; }
      i.tag = (int64_t)m->dwExtraInfo;
      i.own = mine(WindowFromPoint(m->pt));
      w->seen(w->context, &i);
    }
  }
  return CallNextHookEx(nullptr, code, message, data);
}

hv_watch *hv_watch_start(hv_input_seen seen, void *context) {
  auto w = new hv_watch{seen, context};
  hv_watch *none = nullptr;
  if (!watching.compare_exchange_strong(none, w)) { delete w; return nullptr; }
  HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  bool ok = false;
  w->thread = std::thread([&, w, ready] {
    // Windows drops a hook that answers late: nothing else happens on this thread.
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    MSG m;
    PeekMessageW(&m, nullptr, 0, 0, PM_NOREMOVE);
    w->id = GetCurrentThreadId();
    HHOOK keys = SetWindowsHookExW(WH_KEYBOARD_LL, keySeen, GetModuleHandleW(nullptr), 0);
    HHOOK mouse = SetWindowsHookExW(WH_MOUSE_LL, mouseSeen, GetModuleHandleW(nullptr), 0);
    ok = keys && mouse;
    SetEvent(ready);
    while (GetMessageW(&m, nullptr, 0, 0) > 0) DispatchMessageW(&m);
    if (keys) UnhookWindowsHookEx(keys);
    if (mouse) UnhookWindowsHookEx(mouse);
  });
  WaitForSingleObject(ready, INFINITE);
  CloseHandle(ready);
  if (ok) return w;
  hv_watch_stop(w);
  return nullptr;
}
void hv_watch_stop(hv_watch *w) {
  PostThreadMessageW(w->id, WM_QUIT, 0, 0);
  w->thread.join();
  watching = nullptr;
  delete w;
}

// MARK: clipboard

/// Windows wants an owner to write; this window belongs to a thread that lives as long as Hover.
static HWND owner() {
  static HWND window = [] {
    HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HWND made = nullptr;
    std::thread([&made, ready] {
      made = CreateWindowExW(0, L"STATIC", L"Hover clipboard", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr);
      SetEvent(ready);
      MSG m;
      while (GetMessageW(&m, nullptr, 0, 0) > 0) DispatchMessageW(&m);
    }).detach();
    WaitForSingleObject(ready, INFINITE);
    CloseHandle(ready);
    return made;
  }();
  return window;
}
namespace {
struct Clip {
  bool open = false;
  Clip() {
    // Another program may hold it for a moment.
    for (int i = 0; i < 25 && !(open = OpenClipboard(owner())); i++) Sleep(10);
  }
  ~Clip() { if (open) CloseClipboard(); }
};
}  // namespace
static UINT format(const char *name) {
  if (name[0] == '#') return (UINT)strtoul(name + 1, nullptr, 10);
  wchar_t wide[256];
  return MultiByteToWideChar(CP_UTF8, 0, name, -1, wide, 256) ? RegisterClipboardFormatW(wide) : 0;
}
static bool handled(UINT f) {  // formats that are not a block of memory
  return f == CF_BITMAP || f == CF_PALETTE || f == CF_METAFILEPICT || f == CF_ENHMETAFILE || f == CF_OWNERDISPLAY ||
         (f >= CF_DSPTEXT && f <= CF_DSPENHMETAFILE) || (f >= CF_PRIVATEFIRST && f <= CF_GDIOBJLAST);
}
uint32_t hv_clip_count(void) { return GetClipboardSequenceNumber(); }
bool hv_clip_clear(void) {
  Clip c;
  return c.open && EmptyClipboard();
}
bool hv_clip_put(const char *name, const uint8_t *data, int32_t count) {
  UINT f = format(name);
  if (!f || handled(f)) return false;
  HGLOBAL block = GlobalAlloc(GMEM_MOVEABLE, (SIZE_T)std::max(count, 1));
  if (!block) return false;
  void *to = GlobalLock(block);
  if (count) memcpy(to, data, (size_t)count); else *(char *)to = 0;
  GlobalUnlock(block);
  Clip c;
  if (c.open && SetClipboardData(f, block)) return true;
  GlobalFree(block);
  return false;
}
bool hv_clip_get(const char *name, uint8_t **data, int32_t *count) {
  UINT f = format(name);
  if (!f || handled(f) || !IsClipboardFormatAvailable(f)) return false;
  Clip c;
  if (!c.open) return false;
  HANDLE block = GetClipboardData(f);
  if (!block) return false;
  SIZE_T size = GlobalSize(block);
  void *from = GlobalLock(block);
  if (!from || size > INT32_MAX) { if (from) GlobalUnlock(block); return false; }
  *data = (uint8_t *)malloc(size ? size : 1);
  if (*data) memcpy(*data, from, size);
  *count = (int32_t)size;
  GlobalUnlock(block);
  return *data != nullptr;
}
bool hv_clip_formats(char **names, int32_t *count) {
  std::string out;
  {
    Clip c;
    if (!c.open) return false;
    bool text = IsClipboardFormatAvailable(CF_UNICODETEXT);
    for (UINT f = 0; (f = EnumClipboardFormats(f));) {
      if (handled(f) || (text && (f == CF_TEXT || f == CF_OEMTEXT || f == CF_LOCALE))) continue;
      wchar_t wide[256];
      char narrow[768];
      if (f < 0xC000) out += "#" + std::to_string(f) + "\n";
      else if (GetClipboardFormatNameW(f, wide, 256) && WideCharToMultiByte(CP_UTF8, 0, wide, -1, narrow, sizeof narrow, nullptr, nullptr))
        out += std::string(narrow) + "\n";
    }
  }
  *names = (char *)malloc(out.size() + 1);
  if (!*names) return false;
  memcpy(*names, out.c_str(), out.size() + 1);
  *count = (int32_t)out.size();
  return true;
}

// MARK: camera

int32_t hv_camera(double settle, uint8_t **pixels, int32_t *width, int32_t *height) {
  HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) { if (SUCCEEDED(com)) CoUninitialize(); return 3; }
  int32_t result = [&]() -> int32_t {
    ComPtr<IMFAttributes> wanted, options;
    MFCreateAttributes(&wanted, 1);
    wanted->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE, MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
    IMFActivate **found = nullptr;
    UINT32 count = 0;
    if (FAILED(MFEnumDeviceSources(wanted.Get(), &found, &count)) || !count) return 2;
    ComPtr<IMFMediaSource> source;
    HRESULT hr = found[0]->ActivateObject(IID_PPV_ARGS(&source));
    for (UINT32 i = 0; i < count; i++) found[i]->Release();
    CoTaskMemFree(found);
    if (FAILED(hr)) return hr == E_ACCESSDENIED ? 1 : 3;
    MFCreateAttributes(&options, 1);
    options->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
    ComPtr<IMFSourceReader> reader;
    ComPtr<IMFMediaType> type;
    const DWORD stream = (DWORD)MF_SOURCE_READER_FIRST_VIDEO_STREAM;
    int32_t outcome = 3;
    if (SUCCEEDED(MFCreateSourceReaderFromMediaSource(source.Get(), options.Get(), &reader))) {
      // The largest picture up to full HD.
      UINT64 best = 0;
      ComPtr<IMFMediaType> native, choice;
      for (DWORD i = 0; SUCCEEDED(reader->GetNativeMediaType(stream, i, &native)); i++) {
        UINT32 w = 0, h = 0;
        if (SUCCEEDED(MFGetAttributeSize(native.Get(), MF_MT_FRAME_SIZE, &w, &h)) && w <= 1920 && (UINT64)w * h > best) { best = (UINT64)w * h; choice = native; }
        native.Reset();
      }
      if (choice) reader->SetCurrentMediaType(stream, nullptr, choice.Get());
      MFCreateMediaType(&type);
      type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
      type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
      hr = reader->SetCurrentMediaType(stream, nullptr, type.Get());
      ULONGLONG end = GetTickCount64() + (ULONGLONG)(settle * 1000), limit = end + 5000;
      ComPtr<IMFSample> last;
      while (SUCCEEDED(hr) && GetTickCount64() < limit) {
        DWORD flags = 0;
        ComPtr<IMFSample> sample;
        hr = reader->ReadSample(stream, 0, nullptr, &flags, nullptr, &sample);
        if (hr == E_ACCESSDENIED) outcome = 1;
        if (flags & (MF_SOURCE_READERF_ERROR | MF_SOURCE_READERF_ENDOFSTREAM)) break;
        if (sample) last = sample;
        if (last && GetTickCount64() >= end) break;
      }
      ComPtr<IMFMediaType> now;
      ComPtr<IMFMediaBuffer> buffer;
      UINT32 w = 0, h = 0, stride = 0;
      BYTE *data = nullptr;
      DWORD size = 0;
      if (last && SUCCEEDED(reader->GetCurrentMediaType(stream, &now)) && SUCCEEDED(MFGetAttributeSize(now.Get(), MF_MT_FRAME_SIZE, &w, &h)) &&
          SUCCEEDED(last->ConvertToContiguousBuffer(&buffer)) && SUCCEEDED(buffer->Lock(&data, nullptr, &size))) {
        LONG pitch = SUCCEEDED(now->GetUINT32(MF_MT_DEFAULT_STRIDE, &stride)) ? (LONG)stride : (LONG)w * 4;
        size_t row = (size_t)w * 4;
        if (w && h && (size_t)std::abs(pitch) * h <= size && (*pixels = (uint8_t *)malloc(row * h))) {
          for (UINT32 y = 0; y < h; y++) {
            const BYTE *from = pitch > 0 ? data + (size_t)y * pitch : data + (size_t)(h - 1 - y) * -pitch;
            memcpy(*pixels + y * row, from, row);
            for (UINT32 x = 0; x < w; x++) (*pixels)[y * row + x * 4 + 3] = 255;
          }
          *width = (int32_t)w;
          *height = (int32_t)h;
          outcome = 0;
        }
        buffer->Unlock();
      }
    }
    source->Shutdown();
    return outcome;
  }();
  MFShutdown();
  if (SUCCEEDED(com)) CoUninitialize();
  return result;
}
