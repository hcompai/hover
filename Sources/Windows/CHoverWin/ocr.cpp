#define NOMINMAX
#include <windows.h>
#include <robuffer.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>
#include <vector>

#include "image.h"

using namespace winrt::Windows::Media::Ocr;
using namespace winrt::Windows::Globalization;
using namespace winrt::Windows::Graphics::Imaging;

namespace {

OcrEngine engine(const wchar_t *const *languages) {
  for (auto l = languages; l && *l; l++) {
    if (!Language::IsWellFormed(*l)) continue;
    Language language(*l);
    if (!OcrEngine::IsLanguageSupported(language)) continue;
    if (auto e = OcrEngine::TryCreateFromLanguage(language)) return e;
  }
  if (auto e = OcrEngine::TryCreateFromUserProfileLanguages()) return e;
  for (auto const &l : OcrEngine::AvailableRecognizerLanguages())
    if (auto e = OcrEngine::TryCreateFromLanguage(l)) return e;
  return nullptr;
}

}  // namespace

int32_t hv_ocr(const uint8_t *pixels, int32_t width, int32_t height, const wchar_t *const *languages, HVWord **out) try {
  *out = nullptr;
  if (width <= 0 || height <= 0) return -1;
  // The thread may already belong to another kind of apartment: that is fine.
  HRESULT entered = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  struct Leave {
    HRESULT hr;
    ~Leave() {
      if (SUCCEEDED(hr)) CoUninitialize();
    }
  } leave{entered};
  auto e = engine(languages);
  if (!e) return -1;
  // Small letters are read far better at twice their size.
  int most = (int)OcrEngine::MaxImageDimension();
  double scale = std::min({2.0, (double)most / width, (double)most / height});
  int w = std::max(1, (int)(width * scale)), h = std::max(1, (int)(height * scale));
  winrt::Windows::Storage::Streams::Buffer buffer((uint32_t)w * h * 4);
  buffer.Length((uint32_t)w * h * 4);
  hv_image_scale(pixels, width, height, width * 4, buffer.data(), w, h, w * 4);
  auto bitmap = SoftwareBitmap::CreateCopyFromBuffer(buffer, BitmapPixelFormat::Bgra8, w, h, BitmapAlphaMode::Ignore);
  auto result = e.RecognizeAsync(bitmap).get();
  std::vector<HVWord> words;
  int line = 0;
  for (auto const &l : result.Lines()) {
    for (auto const &word : l.Words()) {
      HVWord o = {};
      auto r = word.BoundingRect();
      wcsncpy_s(o.text, word.Text().c_str(), _TRUNCATE);
      o.line = line;
      o.x = (float)(r.X / scale), o.y = (float)(r.Y / scale), o.width = (float)(r.Width / scale), o.height = (float)(r.Height / scale);
      words.push_back(o);
    }
    line++;
  }
  if (words.empty()) return 0;
  *out = (HVWord *)malloc(words.size() * sizeof(HVWord));
  if (!*out) return -1;
  memcpy(*out, words.data(), words.size() * sizeof(HVWord));
  return (int32_t)words.size();
} catch (...) {
  return -1;
}
