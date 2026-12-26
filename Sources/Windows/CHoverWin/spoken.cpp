#include <windows.h>
#include <uiautomation.h>
#include <wrl/client.h>
#include <atomic>
#include <map>
#include <string>
#include <vector>
#include "include/spoken.h"

using Microsoft::WRL::ComPtr;

namespace {
struct Item {
  hv_spoken is;
  std::wstring name, value;
};

/// The window itself, or one thing in it. Things are known by their place in the list and by their name: one that has changed is gone.
class Provider : public IRawElementProviderSimple,
                 public IRawElementProviderFragment,
                 public IRawElementProviderFragmentRoot,
                 public IInvokeProvider,
                 public IToggleProvider,
                 public IValueProvider {
 public:
  Provider(HWND w, hv_spoken_source s, int32_t i = -1, std::wstring n = L"") : window(w), source(s), index(i), name(std::move(n)) {}

  STDMETHODIMP_(ULONG) AddRef() override { return ++count; }
  STDMETHODIMP_(ULONG) Release() override {
    auto left = --count;
    if (!left) delete this;
    return left;
  }
  STDMETHODIMP QueryInterface(REFIID id, void **out) override {
    if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
    else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
    else if (id == __uuidof(IRawElementProviderFragmentRoot) && index < 0) *out = static_cast<IRawElementProviderFragmentRoot *>(this);
    else if (id == __uuidof(IInvokeProvider)) *out = static_cast<IInvokeProvider *>(this);
    else if (id == __uuidof(IToggleProvider)) *out = static_cast<IToggleProvider *>(this);
    else if (id == __uuidof(IValueProvider)) *out = static_cast<IValueProvider *>(this);
    else { *out = nullptr; return E_NOINTERFACE; }
    AddRef();
    return S_OK;
  }

  // MARK: what it is

  STDMETHODIMP get_ProviderOptions(ProviderOptions *out) override {
    *out = (ProviderOptions)(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
    return S_OK;
  }
  STDMETHODIMP GetPatternProvider(PATTERNID id, IUnknown **out) override {
    *out = nullptr;
    Item me;
    if (index < 0 || !find(me)) return S_OK;
    int32_t k = me.is.kind;
    bool has = (id == UIA_InvokePatternId && (k == HV_SPOKEN_BUTTON || k == HV_SPOKEN_LINK)) || (id == UIA_TogglePatternId && k == HV_SPOKEN_TOGGLE) ||
               (id == UIA_ValuePatternId && k == HV_SPOKEN_FIELD);
    if (!has) return S_OK;
    if (id == UIA_InvokePatternId) *out = static_cast<IInvokeProvider *>(this);
    else if (id == UIA_TogglePatternId) *out = static_cast<IToggleProvider *>(this);
    else *out = static_cast<IValueProvider *>(this);
    AddRef();
    return S_OK;
  }
  STDMETHODIMP GetPropertyValue(PROPERTYID id, VARIANT *out) override {
    VariantInit(out);
    if (index < 0) {
      if (id == UIA_ControlTypePropertyId) { out->vt = VT_I4; out->lVal = UIA_WindowControlTypeId; }
      return S_OK;
    }
    Item me;
    if (!find(me)) return UIA_E_ELEMENTNOTAVAILABLE;
    auto text = [&](const std::wstring &s) { out->vt = VT_BSTR; out->bstrVal = SysAllocString(s.c_str()); };
    auto flag = [&](bool b) { out->vt = VT_BOOL; out->boolVal = b ? VARIANT_TRUE : VARIANT_FALSE; };
    bool acts = me.is.kind != HV_SPOKEN_TEXT;
    switch (id) {
      case UIA_NamePropertyId: text(me.name); break;
      case UIA_ControlTypePropertyId: {
        static const long kinds[] = {UIA_TextControlTypeId, UIA_ButtonControlTypeId, UIA_CheckBoxControlTypeId, UIA_EditControlTypeId, UIA_HyperlinkControlTypeId};
        out->vt = VT_I4;
        out->lVal = kinds[me.is.kind];
        break;
      }
      case UIA_IsEnabledPropertyId: flag(me.is.enabled); break;
      case UIA_IsKeyboardFocusablePropertyId: flag(acts && me.is.enabled); break;
      case UIA_HasKeyboardFocusPropertyId: flag(me.is.focused); break;
      case UIA_IsPasswordPropertyId: flag(me.is.secret); break;
      case UIA_IsControlElementPropertyId: case UIA_IsContentElementPropertyId: flag(true); break;
    }
    return S_OK;
  }
  STDMETHODIMP get_HostRawElementProvider(IRawElementProviderSimple **out) override {
    *out = nullptr;
    return index < 0 ? UiaHostProviderFromHwnd(window, out) : S_OK;
  }

  // MARK: where it is

  STDMETHODIMP Navigate(NavigateDirection way, IRawElementProviderFragment **out) override {
    *out = nullptr;
    auto all = items();
    int32_t to = -1, n = (int32_t)all.size();
    if (index < 0) {
      if (way == NavigateDirection_FirstChild) to = 0;
      else if (way == NavigateDirection_LastChild) to = n - 1;
      else return S_OK;
    } else if (way == NavigateDirection_Parent) {
      *out = new Provider(window, source);
      return S_OK;
    } else if (way == NavigateDirection_NextSibling) to = index + 1;
    else if (way == NavigateDirection_PreviousSibling) to = index - 1;
    if (to >= 0 && to < n) *out = new Provider(window, source, to, all[to].name);
    return S_OK;
  }
  STDMETHODIMP GetRuntimeId(SAFEARRAY **out) override {
    *out = nullptr;
    if (index < 0) return S_OK;
    int ids[] = {UiaAppendRuntimeId, index, (int)std::hash<std::wstring>()(name)};
    *out = SafeArrayCreateVector(VT_I4, 0, 3);
    if (!*out) return E_OUTOFMEMORY;
    for (LONG i = 0; i < 3; i++) SafeArrayPutElement(*out, &i, &ids[i]);
    return S_OK;
  }
  STDMETHODIMP get_BoundingRectangle(UiaRect *out) override {
    *out = {};
    Item me;
    if (index >= 0 && find(me)) *out = {me.is.x, me.is.y, me.is.width, me.is.height};
    return S_OK;
  }
  STDMETHODIMP GetEmbeddedFragmentRoots(SAFEARRAY **out) override { *out = nullptr; return S_OK; }
  STDMETHODIMP SetFocus() override { return act(true); }
  STDMETHODIMP get_FragmentRoot(IRawElementProviderFragmentRoot **out) override { *out = new Provider(window, source); return S_OK; }
  STDMETHODIMP ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) override {
    *out = nullptr;
    auto all = items();
    for (int32_t i = (int32_t)all.size() - 1; i >= 0; i--) {
      auto &r = all[i].is;
      if (x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height) { *out = new Provider(window, source, i, all[i].name); break; }
    }
    return S_OK;
  }
  STDMETHODIMP GetFocus(IRawElementProviderFragment **out) override {
    *out = nullptr;
    auto all = items();
    for (int32_t i = 0; i < (int32_t)all.size(); i++) {
      if (all[i].is.focused) { *out = new Provider(window, source, i, all[i].name); break; }
    }
    return S_OK;
  }

  // MARK: what it does

  STDMETHODIMP Invoke() override { return act(false); }
  STDMETHODIMP Toggle() override { return act(false); }
  STDMETHODIMP get_ToggleState(ToggleState *out) override {
    Item me;
    if (!find(me)) return UIA_E_ELEMENTNOTAVAILABLE;
    *out = me.is.on ? ToggleState_On : ToggleState_Off;
    return S_OK;
  }
  STDMETHODIMP SetValue(LPCWSTR) override { return UIA_E_INVALIDOPERATION; }
  STDMETHODIMP get_Value(BSTR *out) override {
    Item me;
    if (!find(me)) return UIA_E_ELEMENTNOTAVAILABLE;
    // A key is typed by its owner, and read by nobody.
    *out = SysAllocString(me.is.secret ? L"" : me.value.c_str());
    return S_OK;
  }
  STDMETHODIMP get_IsReadOnly(BOOL *out) override { *out = TRUE; return S_OK; }

 private:
  virtual ~Provider() = default;
  std::atomic<ULONG> count{1};
  HWND window;
  hv_spoken_source source;
  int32_t index;
  std::wstring name;

  std::vector<Item> items() {
    std::vector<Item> all;
    if (IsWindow(window))
      source.list((int64_t)(intptr_t)window, [](void *to, const hv_spoken *i) {
        ((std::vector<Item> *)to)->push_back({*i, i->name ? (const wchar_t *)i->name : L"", i->value ? (const wchar_t *)i->value : L""});
      }, &all);
    return all;
  }
  bool find(Item &out) {
    auto all = items();
    if (index < 0 || index >= (int32_t)all.size() || all[index].name != name) return false;
    out = all[index];
    return true;
  }
  HRESULT act(bool focus) {
    Item me;
    if (!find(me)) return UIA_E_ELEMENTNOTAVAILABLE;
    if (!me.is.enabled) return UIA_E_ELEMENTNOTENABLED;
    source.act((int64_t)(intptr_t)window, index, focus);
    return S_OK;
  }
};

std::map<int64_t, hv_spoken_source> known;
}  // namespace

void hv_spoken_open(int64_t window, hv_spoken_source source) { known[window] = source; }
int64_t hv_spoken_answer(int64_t window, uint64_t w, int64_t l) {
  auto it = known.find(window);
  if ((long)l != UiaRootObjectId || it == known.end()) return 0;
  auto root = new Provider((HWND)(intptr_t)window, it->second);
  auto answer = UiaReturnRawElementProvider((HWND)(intptr_t)window, w, l, root);
  root->Release();
  return answer;
}
void hv_spoken_changed(int64_t window, bool focus) {
  auto it = known.find(window);
  if (it == known.end() || !UiaClientsAreListening()) return;
  auto root = new Provider((HWND)(intptr_t)window, it->second);
  if (focus) {
    ComPtr<IRawElementProviderFragment> now;
    ComPtr<IRawElementProviderSimple> simple;
    if (SUCCEEDED(root->GetFocus(&now)) && now && SUCCEEDED(now.As(&simple))) UiaRaiseAutomationEvent(simple.Get(), UIA_AutomationFocusChangedEventId);
  } else {
    UiaRaiseStructureChangedEvent(root, StructureChangeType_ChildrenInvalidated, nullptr, 0);
  }
  root->Release();
}
void hv_spoken_say(int64_t window, const uint16_t *words) {
  auto it = known.find(window);
  if (it == known.end() || !UiaClientsAreListening()) return;
  auto root = new Provider((HWND)(intptr_t)window, it->second);
  BSTR text = SysAllocString((const wchar_t *)words), id = SysAllocString(L"Hover");
  UiaRaiseNotificationEvent(root, NotificationKind_Other, NotificationProcessing_MostRecent, text, id);
  SysFreeString(text);
  SysFreeString(id);
  root->Release();
}
void hv_spoken_close(int64_t window) {
  if (known.erase(window)) UiaReturnRawElementProvider((HWND)(intptr_t)window, 0, 0, nullptr);
}
