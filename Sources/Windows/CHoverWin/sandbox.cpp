#define NOMINMAX
#include <windows.h>
#include <aclapi.h>
#include <dpapi.h>
#include <sddl.h>
#include <userenv.h>
#include <string>
#include <vector>
#include "include/image.h"
#include "include/sandbox.h"

struct hv_sandbox {
  HANDLE process = nullptr, job = nullptr, in = nullptr, out = nullptr;
  ~hv_sandbox() { for (HANDLE h : {process, job, in, out}) if (h) CloseHandle(h); }
};

namespace {
const wchar_t *const name = L"HCompany.Hover.Tools";

/// The container's own identity may read the program, and nothing else of Hover's folder.
bool mayRun(PSID container, const wchar_t *program) {
  PACL old = nullptr, acl = nullptr;
  PSECURITY_DESCRIPTOR sd = nullptr;
  if (GetNamedSecurityInfoW(program, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, nullptr, nullptr, &old, nullptr, &sd)) return false;
  EXPLICIT_ACCESSW access{};
  access.grfAccessPermissions = GENERIC_READ | GENERIC_EXECUTE;
  access.grfAccessMode = GRANT_ACCESS;
  access.Trustee.TrusteeForm = TRUSTEE_IS_SID;
  access.Trustee.ptstrName = (LPWSTR)container;
  // Installed for everyone, Hover cannot write there: Windows lets app containers read Program Files already.
  if (!SetEntriesInAclW(1, &access, old, &acl)) SetNamedSecurityInfoW((LPWSTR)program, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, nullptr, nullptr, acl, nullptr);
  LocalFree(acl);
  LocalFree(sd);
  return true;
}

/// The x64 Hover on an ARM PC: Windows translates its programs into new code as they run.
bool translated() {
#ifdef _M_X64
  USHORT process = 0, machine = 0;
  return IsWow64Process2(GetCurrentProcess(), &process, &machine) && machine == IMAGE_FILE_MACHINE_ARM64;
#else
  return false;
#endif
}
}  // namespace

hv_sandbox *hv_sandbox_start(const uint16_t *path, uint64_t memory) {
  auto program = (const wchar_t *)path;
  PSID container = nullptr;
  // Windows starts nothing in a container it has no profile for. It is made once for each user.
  HRESULT made = CreateAppContainerProfile(name, L"Hover tools", L"Runs Hover's own tools, without files or network.", nullptr, 0, &container);
  if (made == HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS)) made = DeriveAppContainerSidFromAppContainerName(name, &container);
  if (FAILED(made)) return nullptr;
  mayRun(container, program);
  auto box = new hv_sandbox;
  HANDLE childIn = nullptr, childOut = nullptr;
  SECURITY_ATTRIBUTES inherit{sizeof inherit, nullptr, TRUE};
  std::vector<BYTE> room;
  LPPROC_THREAD_ATTRIBUTE_LIST list = nullptr;
  bool started = [&] {
    if (!CreatePipe(&childIn, &box->in, &inherit, 1 << 16) || !CreatePipe(&box->out, &childOut, &inherit, 1 << 16)) return false;
    SetHandleInformation(box->in, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(box->out, HANDLE_FLAG_INHERIT, 0);

    box->job = CreateJobObjectW(nullptr, nullptr);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags =
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS | JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    limits.BasicLimitInformation.ActiveProcessLimit = 1;
    limits.ProcessMemoryLimit = (SIZE_T)memory;
    JOBOBJECT_BASIC_UI_RESTRICTIONS ui{JOB_OBJECT_UILIMIT_ALL};
    if (!box->job || !SetInformationJobObject(box->job, JobObjectExtendedLimitInformation, &limits, sizeof limits) ||
        !SetInformationJobObject(box->job, JobObjectBasicUIRestrictions, &ui, sizeof ui))
      return false;

    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 5, 0, &size);
    room.resize(size);
    list = (LPPROC_THREAD_ATTRIBUTE_LIST)room.data();
    if (!InitializeProcThreadAttributeList(list, 5, 0, &size)) { list = nullptr; return false; }
    SECURITY_CAPABILITIES none{container, nullptr, 0, 0};
    HANDLE handles[] = {childIn, childOut};
    DWORD noChild = PROCESS_CREATION_CHILD_PROCESS_RESTRICTED;
    DWORD64 shut = PROCESS_CREATION_MITIGATION_POLICY_WIN32K_SYSTEM_CALL_DISABLE_ALWAYS_ON |
                   PROCESS_CREATION_MITIGATION_POLICY_PROHIBIT_DYNAMIC_CODE_ALWAYS_ON |
                   PROCESS_CREATION_MITIGATION_POLICY_EXTENSION_POINT_DISABLE_ALWAYS_ON |
                   PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_NO_REMOTE_ALWAYS_ON |
                   PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_PREFER_SYSTEM32_ALWAYS_ON;
    if (translated()) shut &= ~PROCESS_CREATION_MITIGATION_POLICY_PROHIBIT_DYNAMIC_CODE_ALWAYS_ON;
    if (!UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES, &none, sizeof none, nullptr, nullptr) ||
        !UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles, sizeof handles, nullptr, nullptr) ||
        !UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_CHILD_PROCESS_POLICY, &noChild, sizeof noChild, nullptr, nullptr) ||
        !UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_MITIGATION_POLICY, &shut, sizeof shut, nullptr, nullptr) ||
        !UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST, &box->job, sizeof box->job, nullptr, nullptr))
      return false;

    STARTUPINFOEXW start{};
    start.StartupInfo.cb = sizeof start;
    start.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    start.StartupInfo.hStdInput = childIn;
    start.StartupInfo.hStdOutput = childOut;
    start.lpAttributeList = list;
    PROCESS_INFORMATION made{};
    std::wstring line = L"\"" + std::wstring(program) + L"\"";
    // An empty environment but for what Windows itself needs: the user's folders and names stay out.
    wchar_t windows[MAX_PATH]{};
    GetWindowsDirectoryW(windows, MAX_PATH);
    // It refuses to start a container without LOCALAPPDATA, and replaces it with the container's own folder.
    std::wstring environment = L"LOCALAPPDATA=" + std::wstring(windows);
    environment.push_back(0);
    environment += L"SystemRoot=" + std::wstring(windows);
    environment.push_back(0);
    environment.push_back(0);
    if (!CreateProcessW(program, line.data(), nullptr, nullptr, TRUE, EXTENDED_STARTUPINFO_PRESENT | DETACHED_PROCESS | CREATE_UNICODE_ENVIRONMENT,
                        environment.data(), windows, &start.StartupInfo, &made))
      return false;
    CloseHandle(made.hThread);
    box->process = made.hProcess;
    return true;
  }();
  if (list) DeleteProcThreadAttributeList(list);
  if (childIn) CloseHandle(childIn);
  if (childOut) CloseHandle(childOut);
  FreeSid(container);
  if (started) return box;
  delete box;
  return nullptr;
}

int32_t hv_sandbox_read(hv_sandbox *box, uint8_t *out, int32_t capacity) {
  DWORD n = 0;
  return ReadFile(box->out, out, (DWORD)capacity, &n, nullptr) ? (int32_t)n : 0;
}
bool hv_sandbox_write(hv_sandbox *box, const uint8_t *bytes, int32_t count) {
  while (count > 0) {
    DWORD n = 0;
    if (!WriteFile(box->in, bytes, (DWORD)count, &n, nullptr)) return false;
    bytes += n;
    count -= (int32_t)n;
  }
  return true;
}
bool hv_sandbox_running(hv_sandbox *box) { return WaitForSingleObject(box->process, 0) == WAIT_TIMEOUT; }
void hv_sandbox_kill(hv_sandbox *box) { TerminateJobObject(box->job, 1); }
void hv_sandbox_free(hv_sandbox *box) { delete box; }
void hv_sandbox_forget(void) { DeleteAppContainerProfile(name); }

// MARK: secrets

static DATA_BLOB entropy() {
  static BYTE text[] = "Hover vault 1";
  return {sizeof text - 1, text};
}
static uint8_t *copied(DATA_BLOB &blob, int32_t *size) {
  auto out = (uint8_t *)malloc(blob.cbData ? blob.cbData : 1);
  if (out) memcpy(out, blob.pbData, blob.cbData);
  *size = (int32_t)blob.cbData;
  SecureZeroMemory(blob.pbData, blob.cbData);
  LocalFree(blob.pbData);
  return out;
}
bool hv_seal(const uint8_t *data, int32_t count, uint8_t **out, int32_t *size) {
  DATA_BLOB in{(DWORD)count, (BYTE *)data}, extra = entropy(), sealed{};
  if (!CryptProtectData(&in, nullptr, &extra, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &sealed)) return false;
  *out = copied(sealed, size);
  return *out != nullptr;
}
int32_t hv_unseal(const uint8_t *data, int32_t count, uint8_t **out, int32_t *size) {
  DATA_BLOB in{(DWORD)count, (BYTE *)data}, extra = entropy(), opened{};
  if (!CryptUnprotectData(&in, nullptr, &extra, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &opened))
    // Another user or PC: the key that sealed it is not here.
    return GetLastError() == (DWORD)NTE_BAD_KEY_STATE || GetLastError() == ERROR_FILE_NOT_FOUND ? 0 : -1;
  *out = copied(opened, size);
  return *out ? 1 : -1;
}

bool hv_keep_private(const uint16_t *path) {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
  BYTE user[256];
  DWORD n = 0;
  LPWSTR sid = nullptr;
  bool told = GetTokenInformation(token, TokenUser, user, sizeof user, &n) && ConvertSidToStringSidW(((TOKEN_USER *)user)->User.Sid, &sid);
  CloseHandle(token);
  if (!told) return false;
  std::wstring text = L"D:P(A;OICI;FA;;;" + std::wstring(sid) + L")(A;OICI;FA;;;SY)";
  LocalFree(sid);
  PSECURITY_DESCRIPTOR sd = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(text.c_str(), SDDL_REVISION_1, &sd, nullptr)) return false;
  PACL acl = nullptr;
  BOOL present = FALSE, defaulted = FALSE;
  GetSecurityDescriptorDacl(sd, &present, &acl, &defaulted);
  bool set = SetNamedSecurityInfoW((LPWSTR)path, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, nullptr, nullptr, acl, nullptr) == ERROR_SUCCESS;
  LocalFree(sd);
  return set;
}
