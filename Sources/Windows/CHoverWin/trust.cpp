#include <windows.h>
#include <softpub.h>
#include <wincrypt.h>
#include <wintrust.h>
#include <string>
#include <vector>
#include "include/trust.h"

bool hv_signer(const uint16_t *file, bool online, uint16_t *name, int32_t room) {
  WINTRUST_FILE_INFO info{sizeof info};
  info.pcwszFilePath = (const wchar_t *)file;
  WINTRUST_DATA data{sizeof data};
  data.dwUIChoice = WTD_UI_NONE;
  data.fdwRevocationChecks = online ? WTD_REVOKE_WHOLECHAIN : WTD_REVOKE_NONE;
  data.dwUnionChoice = WTD_CHOICE_FILE;
  data.pFile = &info;
  data.dwStateAction = WTD_STATEACTION_VERIFY;
  data.dwProvFlags = online ? WTD_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT : WTD_CACHE_ONLY_URL_RETRIEVAL;
  GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
  bool found = false;
  if (WinVerifyTrust((HWND)INVALID_HANDLE_VALUE, &action, &data) == ERROR_SUCCESS) {
    auto provider = WTHelperProvDataFromStateData(data.hWVTStateData);
    auto signer = provider ? WTHelperGetProvSignerFromChain(provider, 0, FALSE, 0) : nullptr;
    auto cert = signer ? WTHelperGetProvCertFromChain(signer, 0) : nullptr;
    if (cert && cert->pCert) {
      auto written = CertNameToStrW(X509_ASN_ENCODING, &cert->pCert->pCertInfo->Subject, CERT_X500_NAME_STR, (wchar_t *)name, (DWORD)room);
      // A name that did not fit is no name.
      found = written > 1 && (int32_t)written < room;
    }
  }
  data.dwStateAction = WTD_STATEACTION_CLOSE;
  WinVerifyTrust((HWND)INVALID_HANDLE_VALUE, &action, &data);
  return found;
}

bool hv_version(const uint16_t *file, uint16_t *version, int32_t room) {
  auto path = (const wchar_t *)file;
  DWORD size = GetFileVersionInfoSizeW(path, nullptr);
  std::vector<uint8_t> all(size);
  VS_FIXEDFILEINFO *fixed = nullptr;
  UINT length = 0;
  if (!size || !GetFileVersionInfoW(path, 0, size, all.data()) || !VerQueryValueW(all.data(), L"\\", (void **)&fixed, &length) || !fixed) return false;
  auto text = std::to_wstring(HIWORD(fixed->dwFileVersionMS)) + L"." + std::to_wstring(LOWORD(fixed->dwFileVersionMS)) + L"." +
              std::to_wstring(HIWORD(fixed->dwFileVersionLS)) + L"." + std::to_wstring(LOWORD(fixed->dwFileVersionLS));
  if ((int32_t)text.size() >= room) return false;
  wcscpy_s((wchar_t *)version, room, text.c_str());
  return true;
}

int64_t hv_freeze(const uint16_t *file) {
  HANDLE h = CreateFileW((const wchar_t *)file, GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
  return h == INVALID_HANDLE_VALUE ? 0 : (int64_t)(intptr_t)h;
}
void hv_thaw(int64_t frozen) {
  if (frozen) CloseHandle((HANDLE)(intptr_t)frozen);
}
