#define NOMINMAX
#include <windows.h>
#include <exdisp.h>
#include <oleacc.h>
#include <shellapi.h>
#include <shlguid.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <propkey.h>
#include <propvarutil.h>
#include <wrl/client.h>
#include <string>
#include <vector>
#include "include/ax.h"
#include "include/office.h"
#include <propsys.h>
#include <appmodel.h>

using Microsoft::WRL::ComPtr;

static uint16_t *copied(const std::wstring &s) {
  auto out = (uint16_t *)malloc((s.size() + 1) * 2);
  if (out) memcpy(out, s.c_str(), (s.size() + 1) * 2);
  return out;
}

// MARK: Explorer

static bool names(IFolderView *view, UINT which, std::wstring &out) {
  ComPtr<IShellItemArray> items;
  DWORD count = 0;
  if (FAILED(view->Items(which, IID_PPV_ARGS(&items))) || !items) return true;  // nothing selected
  items->GetCount(&count);
  for (DWORD i = 0; i < count && i < 500; i++) {
    ComPtr<IShellItem> item;
    LPWSTR path = nullptr;
    if (FAILED(items->GetItemAt(i, &item)) || FAILED(item->GetDisplayName(SIGDN_PARENTRELATIVEPARSING, &path))) continue;
    out += std::wstring(path) + L"\n";
    CoTaskMemFree(path);
  }
  return true;
}

bool hv_folder_shown(uint64_t window, uint16_t **path, uint16_t **selected) {
  HWND front = (HWND)(uintptr_t)window;
  std::wstring at, chosen;
  if (!front) {
    LPWSTR desktop = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_Desktop, 0, nullptr, &desktop))) return false;
    at = desktop;
    CoTaskMemFree(desktop);
  } else {
    ComPtr<IShellWindows> all;
    long count = 0;
    if (FAILED(CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&all))) || FAILED(all->get_Count(&count))) return false;
    // Each tab is a window of the list, with the frame's handle. The one in front is the first child of the frame.
    HWND tab = FindWindowExW(front, nullptr, L"ShellTabWindowClass", nullptr);
    for (long i = 0; i < count && at.empty(); i++) {
      VARIANT index;
      index.vt = VT_I4;
      index.lVal = i;
      ComPtr<IDispatch> one;
      ComPtr<IWebBrowserApp> app;
      ComPtr<IServiceProvider> services;
      ComPtr<IShellBrowser> browser;
      ComPtr<IShellView> view;
      ComPtr<IFolderView> folder;
      ComPtr<IPersistFolder2> persist;
      ComPtr<IShellItem> item;
      SHANDLE_PTR frame = 0;
      HWND own = nullptr;
      PIDLIST_ABSOLUTE id = nullptr;
      LPWSTR name = nullptr;
      if (FAILED(all->Item(index, &one)) || !one || FAILED(one.As(&app)) || FAILED(app->get_HWND(&frame)) || (HWND)frame != front) continue;
      if (FAILED(one.As(&services)) || FAILED(services->QueryService(SID_STopLevelBrowser, IID_PPV_ARGS(&browser)))) continue;
      if (tab && (FAILED(browser->GetWindow(&own)) || own != tab)) continue;
      if (FAILED(browser->QueryActiveShellView(&view)) || FAILED(view.As(&folder)) || FAILED(folder->GetFolder(IID_PPV_ARGS(&persist))) ||
          FAILED(persist->GetCurFolder(&id)))
        return false;
      HRESULT hr = SHCreateItemFromIDList(id, IID_PPV_ARGS(&item));
      CoTaskMemFree(id);
      SFGAOF kind = 0;
      if (FAILED(hr) || FAILED(item->GetAttributes(SFGAO_FILESYSTEM | SFGAO_FOLDER, &kind)) || !(kind & SFGAO_FILESYSTEM) ||
          FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &name)))
        return false;
      at = name;
      CoTaskMemFree(name);
      names(folder.Get(), SVGIO_SELECTION, chosen);
    }
    if (at.empty()) return false;
  }
  *path = copied(at);
  *selected = copied(chosen);
  return true;
}

uint16_t *hv_file_kind(const uint16_t *name, bool folder) {
  SHFILEINFOW info{};
  SHGetFileInfoW((const wchar_t *)name, folder ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL, &info, sizeof info, SHGFI_TYPENAME | SHGFI_USEFILEATTRIBUTES);
  return copied(info.szTypeName);
}

bool hv_recycles(const uint16_t *path) {
  wchar_t root[MAX_PATH];
  if (!GetVolumePathNameW((const wchar_t *)path, root, MAX_PATH) || GetDriveTypeW(root) != DRIVE_FIXED) return false;
  SHQUERYRBINFO info{sizeof info};
  return SUCCEEDED(SHQueryRecycleBinW(root, &info));
}

int32_t hv_file_do(int32_t what, const uint16_t *path, const uint16_t *to) {
  ComPtr<IFileOperation> op;
  ComPtr<IShellItem> item, folder;
  HRESULT hr = CoCreateInstance(CLSID_FileOperation, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&op));
  if (FAILED(hr)) return hr;
  if (FAILED(hr = SHCreateItemFromParsingName((const wchar_t *)path, nullptr, IID_PPV_ARGS(&item)))) return hr;
  DWORD flags = FOF_ALLOWUNDO | FOF_SILENT | FOF_NOERRORUI | FOF_NOCONFIRMMKDIR | FOFX_EARLYFAILURE | FOFX_ADDUNDORECORD;
  // A question Windows would ask (a name taken meanwhile, a system file) is answered no: with NOERRORUI and without NOCONFIRMATION
  // it would show; so the ones Hover can meet are checked just before, here.
  if (what == HV_FILE_MOVE || what == HV_FILE_RENAME) {
    std::wstring from((const wchar_t *)path), target;
    size_t cut = from.find_last_of(L'\\');
    if (cut == std::wstring::npos) return E_INVALIDARG;
    target = what == HV_FILE_MOVE ? std::wstring((const wchar_t *)to) + from.substr(cut) : from.substr(0, cut + 1) + (const wchar_t *)to;
    if (_wcsicmp(target.c_str(), from.c_str()) && GetFileAttributesW(target.c_str()) != INVALID_FILE_ATTRIBUTES) return HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS);
    // Never both: a name that appears in between gets a number instead of being replaced.
    flags |= FOF_NOCONFIRMATION | FOF_RENAMEONCOLLISION | FOFX_PRESERVEFILEEXTENSIONS;
  } else {
    if (!hv_recycles(path)) return HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
    flags |= FOFX_RECYCLEONDELETE | FOF_NOCONFIRMATION;
  }
  op->SetOperationFlags(flags);
  if (what == HV_FILE_MOVE) {
    if (FAILED(hr = SHCreateItemFromParsingName((const wchar_t *)to, nullptr, IID_PPV_ARGS(&folder)))) return hr;
    hr = op->MoveItem(item.Get(), folder.Get(), nullptr, nullptr);
  } else if (what == HV_FILE_RENAME) hr = op->RenameItem(item.Get(), (const wchar_t *)to, nullptr);
  else hr = op->DeleteItem(item.Get(), nullptr);
  if (SUCCEEDED(hr)) hr = op->PerformOperations();
  BOOL aborted = FALSE;
  if (SUCCEEDED(hr) && SUCCEEDED(op->GetAnyOperationsAborted(&aborted)) && aborted) hr = E_ABORT;
  return hr;
}

// MARK: apps

uint16_t *hv_apps(void) {
  HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  std::wstring out;
  {
    ComPtr<IShellItem> folder;
    ComPtr<IEnumShellItems> all;
    if (SUCCEEDED(SHCreateItemFromParsingName(L"shell:AppsFolder", nullptr, IID_PPV_ARGS(&folder))) && SUCCEEDED(folder->BindToHandler(nullptr, BHID_EnumItems, IID_PPV_ARGS(&all)))) {
      ComPtr<IShellItem> one;
      while (all->Next(1, &one, nullptr) == S_OK) {
        LPWSTR name = nullptr, id = nullptr, target = nullptr;
        ComPtr<IShellItem2> more;
        if (SUCCEEDED(one->GetDisplayName(SIGDN_NORMALDISPLAY, &name)) && SUCCEEDED(one->GetDisplayName(SIGDN_PARENTRELATIVEPARSING, &id))) {
          if (SUCCEEDED(one.As(&more))) more->GetString(PKEY_Link_TargetParsingPath, &target);
          out += std::wstring(name) + L"\t" + id + L"\t" + (target ? target : L"") + L"\n";
        }
        CoTaskMemFree(name);
        CoTaskMemFree(id);
        CoTaskMemFree(target);
        one.Reset();
      }
    }
  }
  if (SUCCEEDED(com)) CoUninitialize();
  return copied(out);
}

bool hv_window_app(int64_t window, uint16_t *id, int32_t room) {
  ComPtr<IPropertyStore> store;
  if (FAILED(SHGetPropertyStoreForWindow((HWND)(intptr_t)window, IID_PPV_ARGS(&store)))) return false;
  PROPVARIANT value;
  PropVariantInit(&value);
  bool found = SUCCEEDED(store->GetValue(PKEY_AppUserModel_ID, &value)) && value.vt == VT_LPWSTR && (int32_t)wcslen(value.pwszVal) < room;
  if (found) wcscpy_s((wchar_t *)id, room, value.pwszVal);
  PropVariantClear(&value);
  return found;
}

bool hv_app_is(uint32_t pid, int64_t window, const uint16_t *identifier) {
  std::wstring id((const wchar_t *)identifier);
  // Its window may say whose it is; else its package does.
  ComPtr<IPropertyStore> store;
  if (window && SUCCEEDED(SHGetPropertyStoreForWindow((HWND)(intptr_t)window, IID_PPV_ARGS(&store)))) {
    PROPVARIANT value;
    PropVariantInit(&value);
    bool same = SUCCEEDED(store->GetValue(PKEY_AppUserModel_ID, &value)) && value.vt == VT_LPWSTR && _wcsicmp(value.pwszVal, id.c_str()) == 0;
    PropVariantClear(&value);
    if (same) return true;
  }
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return false;
  wchar_t name[APPLICATION_USER_MODEL_ID_MAX_LENGTH] = {};
  UINT32 length = APPLICATION_USER_MODEL_ID_MAX_LENGTH;
  LONG found = GetApplicationUserModelId(process, &length, name);
  CloseHandle(process);
  return found == ERROR_SUCCESS && _wcsicmp(name, id.c_str()) == 0;
}

int64_t hv_app_open(const uint16_t *identifier) {
  std::wstring id((const wchar_t *)identifier);
  HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  int64_t result = -1;
  if (id.find(L'!') != std::wstring::npos) {
    ComPtr<IApplicationActivationManager> manager;
    DWORD pid = 0;
    if (SUCCEEDED(CoCreateInstance(CLSID_ApplicationActivationManager, nullptr, CLSCTX_LOCAL_SERVER, IID_PPV_ARGS(&manager)))) {
      CoAllowSetForegroundWindow(manager.Get(), nullptr);
      if (SUCCEEDED(manager->ActivateApplication(id.c_str(), nullptr, AO_NOERRORUI, &pid))) result = pid;
    }
  }
  if (result < 0) {
    std::wstring target = L"shell:AppsFolder\\" + id;
    SHELLEXECUTEINFOW info{sizeof info};
    info.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC | SEE_MASK_NOCLOSEPROCESS;
    info.lpFile = target.c_str();
    info.nShow = SW_SHOWNORMAL;
    if (ShellExecuteExW(&info)) {
      result = info.hProcess ? GetProcessId(info.hProcess) : 0;
      if (info.hProcess) CloseHandle(info.hProcess);
    }
  }
  if (SUCCEEDED(com)) CoUninitialize();
  return result;
}

// MARK: automation

struct hv_object { ComPtr<IDispatch> dispatch; };

/// Excel answers "busy" while a cell is edited or a dialog is open: it is asked again for a while.
struct Busy : IMessageFilter {
  STDMETHODIMP QueryInterface(REFIID id, void **out) override {
    if (id != IID_IUnknown && id != IID_IMessageFilter) { *out = nullptr; return E_NOINTERFACE; }
    *out = this;
    return S_OK;
  }
  STDMETHODIMP_(ULONG) AddRef() override { return 2; }
  STDMETHODIMP_(ULONG) Release() override { return 1; }
  STDMETHODIMP_(DWORD) HandleInComingCall(DWORD, HTASK, DWORD, LPINTERFACEINFO) override { return SERVERCALL_ISHANDLED; }
  STDMETHODIMP_(DWORD) RetryRejectedCall(HTASK, DWORD waited, DWORD) override { return waited < 8000 ? 150 : (DWORD)-1; }
  STDMETHODIMP_(DWORD) MessagePending(HTASK, DWORD, DWORD) override { return PENDINGMSG_WAITDEFPROCESS; }
};
static Busy busy;
bool hv_com_enter(void) {
  if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE))) return false;
  CoRegisterMessageFilter(&busy, nullptr);
  return true;
}
void hv_com_leave(void) {
  CoRegisterMessageFilter(nullptr, nullptr);
  CoUninitialize();
}

hv_object *hv_excel(uint64_t window) {
  // The sheet's own window gives the object model of the Excel it belongs to: there can be several.
  HWND desk = FindWindowExW((HWND)(uintptr_t)window, nullptr, L"XLDESK", nullptr), sheet = desk ? FindWindowExW(desk, nullptr, L"EXCEL7", nullptr) : nullptr;
  ComPtr<IDispatch> pane;
  if (!sheet || FAILED(AccessibleObjectFromWindow(sheet, (DWORD)OBJID_NATIVEOM, IID_IDispatch, (void **)pane.GetAddressOf())) || !pane) return nullptr;
  hv_object at{pane};
  hv_value app{};
  if (FAILED(hv_invoke(&at, (const uint16_t *)L"Application", HV_GET, nullptr, 0, &app, nullptr)) || app.kind != HV_V_OBJECT) { hv_value_free(&app); return nullptr; }
  return app.object;
}

static VARIANT given(const hv_value &v) {
  VARIANT out;
  VariantInit(&out);
  switch (v.kind) {
    case HV_V_NUMBER: out.vt = VT_R8; out.dblVal = v.number; break;
    case HV_V_BOOL: out.vt = VT_BOOL; out.boolVal = v.number ? VARIANT_TRUE : VARIANT_FALSE; break;
    case HV_V_TEXT: out.vt = VT_BSTR; out.bstrVal = SysAllocString((const wchar_t *)v.text); break;
    case HV_V_OBJECT: out.vt = VT_DISPATCH; v.object->dispatch.CopyTo(&out.pdispVal); break;
    case HV_V_GRID: {
      SAFEARRAYBOUND bounds[] = {{(ULONG)v.rows, 1}, {(ULONG)v.columns, 1}};
      out.vt = VT_ARRAY | VT_VARIANT;
      out.parray = SafeArrayCreate(VT_VARIANT, 2, bounds);
      for (LONG r = 1; r <= v.rows; r++)
        for (LONG c = 1; c <= v.columns; c++) {
          LONG at[] = {r, c};
          VARIANT cell = given(v.cells[(r - 1) * v.columns + c - 1]);
          SafeArrayPutElement(out.parray, at, &cell);
          VariantClear(&cell);
        }
      break;
    }
    default: out.vt = VT_ERROR; out.scode = DISP_E_PARAMNOTFOUND;
  }
  return out;
}
static hv_value taken(VARIANT &v) {
  hv_value out{};
  if (v.vt == (VT_ARRAY | VT_VARIANT) && SafeArrayGetDim(v.parray) == 2) {
    LONG r0, r1, c0, c1;
    SafeArrayGetLBound(v.parray, 1, &r0);
    SafeArrayGetUBound(v.parray, 1, &r1);
    SafeArrayGetLBound(v.parray, 2, &c0);
    SafeArrayGetUBound(v.parray, 2, &c1);
    out.rows = r1 - r0 + 1;
    out.columns = c1 - c0 + 1;
    out.cells = (hv_value *)calloc((size_t)out.rows * out.columns, sizeof(hv_value));
    if (!out.cells) return {};
    out.kind = HV_V_GRID;
    for (LONG r = r0; r <= r1; r++)
      for (LONG c = c0; c <= c1; c++) {
        LONG at[] = {r, c};
        VARIANT cell;
        VariantInit(&cell);
        SafeArrayGetElement(v.parray, at, &cell);
        out.cells[(r - r0) * out.columns + c - c0] = taken(cell);
        VariantClear(&cell);
      }
    return out;
  }
  switch (v.vt) {
    case VT_EMPTY: case VT_NULL: break;
    case VT_BOOL: out.kind = HV_V_BOOL; out.number = v.boolVal != VARIANT_FALSE; break;
    case VT_DATE: out.kind = HV_V_DATE; out.number = v.date; break;
    case VT_BSTR: out.kind = HV_V_TEXT; out.text = copied(std::wstring(v.bstrVal, SysStringLen(v.bstrVal))); break;
    case VT_ERROR: out.kind = HV_V_ERROR; out.number = v.scode; break;
    case VT_DISPATCH: if (v.pdispVal) { out.kind = HV_V_OBJECT; out.object = new hv_object{v.pdispVal}; } break;
    default: {
      VARIANT n;
      VariantInit(&n);
      if (SUCCEEDED(VariantChangeType(&n, &v, 0, VT_R8))) { out.kind = HV_V_NUMBER; out.number = n.dblVal; }
    }
  }
  return out;
}

int32_t hv_invoke(hv_object *object, const uint16_t *name, int32_t how, const hv_value *arguments, int32_t count, hv_value *result, uint16_t **error) {
  DISPID id;
  LPOLESTR wide = (LPOLESTR)name;
  // The English names, whatever the language of Office.
  HRESULT hr = object->dispatch->GetIDsOfNames(IID_NULL, &wide, 1, 0x0409, &id);
  if (FAILED(hr)) return hr;
  std::vector<VARIANT> reversed;
  for (int32_t i = count - 1; i >= 0; i--) reversed.push_back(given(arguments[i]));
  DISPID put = DISPID_PROPERTYPUT;
  DISPPARAMS p{reversed.data(), how == HV_PUT ? &put : nullptr, (UINT)count, how == HV_PUT ? 1u : 0u};
  VARIANT out;
  VariantInit(&out);
  EXCEPINFO info{};
  hr = object->dispatch->Invoke(id, IID_NULL, 0x0409, (WORD)(how == HV_PUT ? DISPATCH_PROPERTYPUT : DISPATCH_METHOD | DISPATCH_PROPERTYGET), &p,
                                how == HV_PUT ? nullptr : &out, &info, nullptr);
  for (auto &v : reversed) VariantClear(&v);
  if (info.pfnDeferredFillIn) info.pfnDeferredFillIn(&info);
  if (error) *error = info.bstrDescription ? copied(info.bstrDescription) : nullptr;
  SysFreeString(info.bstrDescription);
  SysFreeString(info.bstrSource);
  SysFreeString(info.bstrHelpFile);
  if (SUCCEEDED(hr) && result) *result = taken(out);
  VariantClear(&out);
  return hr;
}
void hv_object_free(hv_object *object) { delete object; }
void hv_value_free(hv_value *v) {
  free(v->text);
  delete v->object;
  if (v->cells) for (int32_t i = 0; i < v->rows * v->columns; i++) hv_value_free(&v->cells[i]);
  free(v->cells);
  *v = {};
}
