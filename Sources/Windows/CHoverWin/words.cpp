#define NOMINMAX
#include <windows.h>
#include <elscore.h>
#include <elssrvc.h>
#include <string>
#include "include/image.h"
#include "include/words.h"

static MAPPING_SERVICE_INFO *detector() {
  static MAPPING_SERVICE_INFO *service = [] {
    MAPPING_ENUM_OPTIONS options{};
    options.Size = sizeof options;
    options.pGuid = (GUID *)&ELS_GUID_LANGUAGE_DETECTION;
    MAPPING_SERVICE_INFO *found = nullptr;
    DWORD count = 0;
    return SUCCEEDED(MappingGetServices(&options, &found, &count)) && count ? found : nullptr;
  }();
  return service;
}

uint16_t *hv_languages(const uint16_t *text) {
  auto words = (const wchar_t *)text;
  std::wstring out;
  if (auto service = detector()) {
    MAPPING_PROPERTY_BAG bag{};
    bag.Size = sizeof bag;
    if (SUCCEEDED(MappingRecognizeText(service, words, (DWORD)wcslen(words), 0, nullptr, &bag))) {
      if (bag.dwRangesCount) {
        // Names one after the other, each ended by a zero.
        for (auto p = (const wchar_t *)bag.prgResultRanges[0].pData; p && *p; p += wcslen(p) + 1) out += std::wstring(p) + L"\n";
      }
      MappingFreePropertyBag(&bag);
    }
  }
  auto made = (uint16_t *)malloc((out.size() + 1) * 2);
  if (made) memcpy(made, out.c_str(), (out.size() + 1) * 2);
  return made;
}
