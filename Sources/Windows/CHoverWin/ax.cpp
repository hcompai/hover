#define NOMINMAX
#include "include/ax.h"
#include <windows.h>
#include <objbase.h>
#include <uiautomation.h>
#include <atomic>
#include <mutex>
#include <string>
#include <vector>

struct HVElement {
  IUIAutomationElement *e;
  std::atomic<int> refs{1};
};

namespace {

template <class T> struct Com {
  T *p = nullptr;
  Com() = default;
  Com(const Com &) = delete;
  Com &operator=(const Com &) = delete;
  ~Com() { if (p) p->Release(); }
  T **put() { return &p; }
  T *operator->() const { return p; }
  explicit operator bool() const { return p != nullptr; }
};

struct Bstr {
  BSTR s = nullptr;
  ~Bstr() { SysFreeString(s); }
};

IUIAutomation2 *g_ui = nullptr;
IUIAutomationCacheRequest *g_cache = nullptr;
IUIAutomationTreeWalker *g_walker = nullptr;
std::once_flag g_once;

// Each thread that comes here joins the multithreaded apartment: UI Automation asks for it when an app also shows windows.
struct Apartment {
  bool in;
  Apartment() : in(SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {}
  ~Apartment() { if (in) CoUninitialize(); }
};
void enter() { thread_local Apartment here; (void)here; }

HVStatus status(HRESULT hr) {
  if (SUCCEEDED(hr)) return HV_OK;
  if (hr == static_cast<HRESULT>(UIA_E_ELEMENTNOTAVAILABLE)) return HV_GONE;
  if (hr == static_cast<HRESULT>(UIA_E_NOTSUPPORTED) || hr == E_NOTIMPL) return HV_NONE;
  return HV_UNREADABLE;
}

const PROPERTYID kProperties[] = {
    UIA_ControlTypePropertyId, UIA_ProcessIdPropertyId, UIA_NativeWindowHandlePropertyId, UIA_BoundingRectanglePropertyId,
    UIA_IsEnabledPropertyId, UIA_IsOffscreenPropertyId, UIA_HasKeyboardFocusPropertyId, UIA_IsPasswordPropertyId,
    UIA_IsDialogPropertyId, UIA_NamePropertyId, UIA_HelpTextPropertyId, UIA_AutomationIdPropertyId, UIA_ClassNamePropertyId,
    UIA_AriaRolePropertyId, UIA_AriaPropertiesPropertyId, UIA_IsInvokePatternAvailablePropertyId,
    UIA_IsTogglePatternAvailablePropertyId, UIA_IsExpandCollapsePatternAvailablePropertyId,
    UIA_IsSelectionItemPatternAvailablePropertyId, UIA_IsValuePatternAvailablePropertyId, UIA_ValueIsReadOnlyPropertyId,
    UIA_IsTextPatternAvailablePropertyId, UIA_IsRangeValuePatternAvailablePropertyId,
    UIA_IsScrollItemPatternAvailablePropertyId, UIA_LegacyIAccessibleDefaultActionPropertyId,
    UIA_IsWindowPatternAvailablePropertyId, UIA_WindowIsModalPropertyId,
};

uint16_t *copy(const wchar_t *s, size_t n) {
  auto *out = static_cast<uint16_t *>(malloc((n + 1) * sizeof(uint16_t)));
  if (!out) abort();
  if (n) memcpy(out, s, n * sizeof(uint16_t));
  out[n] = 0;
  return out;
}

HVElement *wrap(IUIAutomationElement *e) { auto *h = new HVElement; h->e = e; return h; }

HVStatus give(HRESULT hr, IUIAutomationElement *e, HVElement **out) {
  *out = nullptr;
  if (FAILED(hr)) { if (e) e->Release(); return status(hr); }
  if (!e) return HV_NONE;
  *out = wrap(e);
  return HV_OK;
}

template <class T> HVStatus pattern(HVElement *h, PATTERNID id, Com<T> &out) {
  enter();
  HRESULT hr = h->e->GetCurrentPatternAs(id, __uuidof(T), reinterpret_cast<void **>(out.put()));
  if (FAILED(hr)) return status(hr);
  return out ? HV_OK : HV_NONE;
}

bool is_password(HVElement *h, HVStatus &why) {
  BOOL secret = TRUE;
  why = status(h->e->get_CurrentIsPassword(&secret));
  return why != HV_OK || secret;
}

// Characters from the start of the document to an end of `range`.
HRESULT offset(IUIAutomationTextRange *whole, IUIAutomationTextRange *range, TextPatternRangeEndpoint end, int32_t *out) {
  Com<IUIAutomationTextRange> before;
  HRESULT hr = whole->Clone(before.put());
  if (SUCCEEDED(hr)) hr = before->MoveEndpointByRange(TextPatternRangeEndpoint_End, range, end);
  Bstr text;
  if (SUCCEEDED(hr)) hr = before->GetText(-1, &text.s);
  if (SUCCEEDED(hr)) *out = static_cast<int32_t>(SysStringLen(text.s));
  return hr;
}

}  // namespace

extern "C" {

bool hv_ax_start(void) {
  std::call_once(g_once, [] {
    enter();
    IUIAutomation2 *ui = nullptr;
    if (FAILED(CoCreateInstance(__uuidof(CUIAutomation8), nullptr, CLSCTX_INPROC_SERVER, __uuidof(IUIAutomation2), reinterpret_cast<void **>(&ui)))) return;
    ui->put_AutoSetFocus(FALSE);  // reading or pressing in the background never takes the user's focus
    ui->put_ConnectionTimeout(1000);
    ui->put_TransactionTimeout(1000);
    IUIAutomationCacheRequest *cache = nullptr;
    IUIAutomationTreeWalker *walker = nullptr;
    if (FAILED(ui->CreateCacheRequest(&cache)) || FAILED(ui->get_ControlViewWalker(&walker))) { ui->Release(); return; }
    for (PROPERTYID id : kProperties) cache->AddProperty(id);
    g_cache = cache; g_walker = walker; g_ui = ui;
  });
  return g_ui != nullptr;
}

void hv_ax_timeout(uint32_t ms) { if (hv_ax_start()) { g_ui->put_ConnectionTimeout(ms); g_ui->put_TransactionTimeout(ms); } }
void hv_ax_retain(HVElement *h) { h->refs.fetch_add(1, std::memory_order_relaxed); }
void hv_ax_release(HVElement *h) {
  if (h->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) { enter(); h->e->Release(); delete h; }
}

bool hv_ax_same(HVElement *a, HVElement *b) {
  if (a == b) return true;
  if (!hv_ax_start()) return false;
  enter();
  BOOL same = FALSE;
  return SUCCEEDED(g_ui->CompareElements(a->e, b->e, &same)) && same;
}

HVStatus hv_ax_at(double x, double y, HVElement **out) {
  *out = nullptr;
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  IUIAutomationElement *e = nullptr;
  HRESULT hr = g_ui->ElementFromPoint(POINT{static_cast<LONG>(x), static_cast<LONG>(y)}, &e);
  return give(hr, e, out);
}

HVStatus hv_ax_window(int64_t hwnd, HVElement **out) {
  *out = nullptr;
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  IUIAutomationElement *e = nullptr;
  HRESULT hr = g_ui->ElementFromHandle(reinterpret_cast<HWND>(static_cast<intptr_t>(hwnd)), &e);
  return give(hr, e, out);
}

HVStatus hv_ax_focused(HVElement **out) {
  *out = nullptr;
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  IUIAutomationElement *e = nullptr;
  HRESULT hr = g_ui->GetFocusedElement(&e);
  return give(hr, e, out);
}

HVStatus hv_ax_parent(HVElement *h, HVElement **out) {
  *out = nullptr;
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  IUIAutomationElement *e = nullptr;
  HRESULT hr = g_walker->GetParentElement(h->e, &e);
  return give(hr, e, out);
}

HVStatus hv_ax_children(HVElement *h, HVElement ***out, int32_t *count) {
  *out = nullptr; *count = 0;
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  std::vector<HVElement *> found;
  IUIAutomationElement *child = nullptr;
  HRESULT hr = g_walker->GetFirstChildElement(h->e, &child);
  while (SUCCEEDED(hr) && child && found.size() < 5000) {
    found.push_back(wrap(child));
    IUIAutomationElement *next = nullptr;
    hr = g_walker->GetNextSiblingElement(child, &next);
    child = next;
  }
  if (FAILED(hr)) {
    // A list cut short must not pass for a whole one.
    for (auto *f : found) hv_ax_release(f);
    return status(hr);
  }
  if (child) child->Release();
  if (found.empty()) return HV_NONE;
  *out = static_cast<HVElement **>(malloc(found.size() * sizeof(HVElement *)));
  if (!*out) abort();
  memcpy(*out, found.data(), found.size() * sizeof(HVElement *));
  *count = static_cast<int32_t>(found.size());
  return HV_OK;
}

HVStatus hv_ax_info(HVElement *h, HVInfo *out) {
  *out = HVInfo{};
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  Com<IUIAutomationElement> now;
  HRESULT hr = h->e->BuildUpdatedCache(g_cache, now.put());
  if (FAILED(hr) || !now) return FAILED(hr) ? status(hr) : HV_GONE;
  VARIANT v;
  auto read = [&](PROPERTYID id) { VariantInit(&v); return SUCCEEDED(now->GetCachedPropertyValue(id, &v)); };
  auto flag = [&](PROPERTYID id, bool otherwise) {
    bool r = read(id) && v.vt == VT_BOOL ? v.boolVal != VARIANT_FALSE : otherwise;
    VariantClear(&v);
    return r;
  };
  auto number = [&](PROPERTYID id) { int32_t r = read(id) && v.vt == VT_I4 ? v.lVal : 0; VariantClear(&v); return r; };
  auto text = [&](PROPERTYID id) {
    uint16_t *r = read(id) && v.vt == VT_BSTR && v.bstrVal ? copy(v.bstrVal, SysStringLen(v.bstrVal)) : copy(L"", 0);
    VariantClear(&v);
    return r;
  };
  out->type = number(UIA_ControlTypePropertyId);
  out->pid = number(UIA_ProcessIdPropertyId);
  out->hwnd = static_cast<int64_t>(number(UIA_NativeWindowHandlePropertyId));
  RECT r{};
  if (SUCCEEDED(now->get_CachedBoundingRectangle(&r))) { out->x = r.left; out->y = r.top; out->width = r.right - r.left; out->height = r.bottom - r.top; }
  out->enabled = flag(UIA_IsEnabledPropertyId, false);
  out->offscreen = flag(UIA_IsOffscreenPropertyId, false);
  out->focused = flag(UIA_HasKeyboardFocusPropertyId, false);
  out->password = flag(UIA_IsPasswordPropertyId, true);  // unknown counts as secret
  out->dialog = flag(UIA_IsDialogPropertyId, false);
  uint32_t p = 0;
  if (flag(UIA_IsInvokePatternAvailablePropertyId, false)) p |= HV_INVOKE;
  if (flag(UIA_IsTogglePatternAvailablePropertyId, false)) p |= HV_TOGGLE;
  if (flag(UIA_IsExpandCollapsePatternAvailablePropertyId, false)) p |= HV_EXPAND;
  if (flag(UIA_IsSelectionItemPatternAvailablePropertyId, false)) p |= HV_SELECT;
  if (flag(UIA_IsValuePatternAvailablePropertyId, false)) p |= HV_VALUE | (flag(UIA_ValueIsReadOnlyPropertyId, true) ? HV_VALUE_READONLY : 0);
  if (flag(UIA_IsTextPatternAvailablePropertyId, false)) p |= HV_TEXT;
  if (flag(UIA_IsRangeValuePatternAvailablePropertyId, false)) p |= HV_RANGE;
  if (flag(UIA_IsScrollItemPatternAvailablePropertyId, false)) p |= HV_SCROLL_ITEM;
  if (flag(UIA_IsWindowPatternAvailablePropertyId, false)) p |= HV_WINDOW | (flag(UIA_WindowIsModalPropertyId, false) ? HV_MODAL : 0);
  if (read(UIA_LegacyIAccessibleDefaultActionPropertyId) && v.vt == VT_BSTR && SysStringLen(v.bstrVal) > 0) p |= HV_LEGACY_ACTION;
  VariantClear(&v);
  out->patterns = p;
  out->name = text(UIA_NamePropertyId);
  out->help = text(UIA_HelpTextPropertyId);
  out->automation_id = text(UIA_AutomationIdPropertyId);
  out->class_name = text(UIA_ClassNamePropertyId);
  out->aria_role = text(UIA_AriaRolePropertyId);
  out->aria_properties = text(UIA_AriaPropertiesPropertyId);
  return HV_OK;
}

void hv_info_free(HVInfo *i) {
  for (uint16_t *s : {i->name, i->help, i->automation_id, i->class_name, i->aria_role, i->aria_properties}) free(s);
  *i = HVInfo{};
}
void hv_free(void *p) { free(p); }

HVStatus hv_ax_value(HVElement *h, uint16_t **out) {
  *out = nullptr;
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  HVStatus why;
  if (is_password(h, why)) return why == HV_OK ? HV_NONE : why;
  Bstr s;
  Com<IUIAutomationValuePattern> value;
  HVStatus st = pattern(h, UIA_ValuePatternId, value);
  if (st == HV_OK) {
    HRESULT hr = value->get_CurrentValue(&s.s);
    if (FAILED(hr)) return status(hr);
    // Some editors have both and leave the value empty.
    if (SysStringLen(s.s) > 0) { *out = copy(s.s, SysStringLen(s.s)); return HV_OK; }
  } else if (st != HV_NONE) return st;
  Com<IUIAutomationTextPattern> text;
  HVStatus tt = pattern(h, UIA_TextPatternId, text);
  if (tt == HV_NONE) { if (st == HV_OK) *out = copy(L"", 0); return st; }
  if (tt != HV_OK) return tt;
  Com<IUIAutomationTextRange> range;
  HRESULT hr = text->get_DocumentRange(range.put());
  Bstr t;
  if (SUCCEEDED(hr) && range) hr = range->GetText(1 << 20, &t.s);
  if (FAILED(hr)) return status(hr);
  *out = copy(t.s ? t.s : L"", SysStringLen(t.s));
  return HV_OK;
}

HVStatus hv_ax_set_value(HVElement *h, const uint16_t *s) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  enter();
  HVStatus why;
  if (is_password(h, why)) return why == HV_OK ? HV_NONE : why;
  Com<IUIAutomationValuePattern> value;
  HVStatus st = pattern(h, UIA_ValuePatternId, value);
  if (st != HV_OK) return st;
  BOOL fixed = TRUE;
  if (FAILED(value->get_CurrentIsReadOnly(&fixed)) || fixed) return HV_NONE;
  Bstr b;
  b.s = SysAllocString(reinterpret_cast<const wchar_t *>(s));
  return status(value->SetValue(b.s));
}

HVStatus hv_ax_toggle_state(HVElement *h, int32_t *out) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  Com<IUIAutomationTogglePattern> toggle;
  HVStatus st = pattern(h, UIA_TogglePatternId, toggle);
  if (st == HV_OK) {
    ToggleState s;
    HRESULT hr = toggle->get_CurrentToggleState(&s);
    if (SUCCEEDED(hr)) *out = s == ToggleState_On ? 1 : s == ToggleState_Off ? 0 : 2;
    return status(hr);
  }
  if (st != HV_NONE) return st;
  Com<IUIAutomationSelectionItemPattern> item;
  st = pattern(h, UIA_SelectionItemPatternId, item);
  if (st != HV_OK) return st;
  BOOL on = FALSE;
  HRESULT hr = item->get_CurrentIsSelected(&on);
  if (SUCCEEDED(hr)) *out = on ? 1 : 0;
  return status(hr);
}

HVStatus hv_ax_range(HVElement *h, double *value, double *min, double *max) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  Com<IUIAutomationRangeValuePattern> range;
  HVStatus st = pattern(h, UIA_RangeValuePatternId, range);
  if (st != HV_OK) return st;
  HRESULT hr = range->get_CurrentValue(value);
  if (SUCCEEDED(hr)) hr = range->get_CurrentMinimum(min);
  if (SUCCEEDED(hr)) hr = range->get_CurrentMaximum(max);
  return status(hr);
}

static HVStatus selected(HVElement *h, Com<IUIAutomationTextRange> &whole, Com<IUIAutomationTextRange> &range) {
  HVStatus why;
  enter();
  if (is_password(h, why)) return why == HV_OK ? HV_NONE : why;
  Com<IUIAutomationTextPattern> text;
  HVStatus st = pattern(h, UIA_TextPatternId, text);
  if (st != HV_OK) return st;
  Com<IUIAutomationTextRangeArray> all;
  HRESULT hr = text->GetSelection(all.put());
  int n = 0;
  if (SUCCEEDED(hr) && all) hr = all->get_Length(&n);
  if (FAILED(hr)) return status(hr);
  if (n != 1) return HV_NONE;
  hr = all->GetElement(0, range.put());
  if (SUCCEEDED(hr)) hr = text->get_DocumentRange(whole.put());
  return status(hr);
}

HVStatus hv_ax_selection(HVElement *h, int32_t *start, int32_t *length) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  Com<IUIAutomationTextRange> whole, range;
  HVStatus st = selected(h, whole, range);
  if (st != HV_OK) return st;
  int32_t a = 0, b = 0;
  HRESULT hr = offset(whole.p, range.p, TextPatternRangeEndpoint_Start, &a);
  if (SUCCEEDED(hr)) hr = offset(whole.p, range.p, TextPatternRangeEndpoint_End, &b);
  if (SUCCEEDED(hr)) { *start = a; *length = b - a; }
  return status(hr);
}

HVStatus hv_ax_selected_text(HVElement *h, uint16_t **out) {
  *out = nullptr;
  if (!hv_ax_start()) return HV_UNREADABLE;
  Com<IUIAutomationTextRange> whole, range;
  HVStatus st = selected(h, whole, range);
  if (st != HV_OK) return st;
  Bstr s;
  HRESULT hr = range->GetText(-1, &s.s);
  if (SUCCEEDED(hr)) *out = copy(s.s ? s.s : L"", SysStringLen(s.s));
  return status(hr);
}

HVStatus hv_ax_select(HVElement *h, int32_t start, int32_t length) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  Com<IUIAutomationTextPattern> text;
  HVStatus st = pattern(h, UIA_TextPatternId, text);
  if (st != HV_OK) return st;
  Com<IUIAutomationTextRange> range;
  HRESULT hr = text->get_DocumentRange(range.put());
  int moved = 0;
  if (SUCCEEDED(hr)) hr = range->MoveEndpointByRange(TextPatternRangeEndpoint_End, range.p, TextPatternRangeEndpoint_Start);
  if (SUCCEEDED(hr) && start + length > 0) hr = range->MoveEndpointByUnit(TextPatternRangeEndpoint_End, TextUnit_Character, start + length, &moved);
  if (SUCCEEDED(hr) && start > 0) hr = range->MoveEndpointByUnit(TextPatternRangeEndpoint_Start, TextUnit_Character, start, &moved);
  if (SUCCEEDED(hr)) hr = range->Select();
  return status(hr);
}

HVStatus hv_ax_press(HVElement *h) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  { Com<IUIAutomationInvokePattern> p; HVStatus s = pattern(h, UIA_InvokePatternId, p); if (s == HV_OK) return status(p->Invoke()); if (s != HV_NONE) return s; }
  { Com<IUIAutomationTogglePattern> p; HVStatus s = pattern(h, UIA_TogglePatternId, p); if (s == HV_OK) return status(p->Toggle()); if (s != HV_NONE) return s; }
  { Com<IUIAutomationSelectionItemPattern> p; HVStatus s = pattern(h, UIA_SelectionItemPatternId, p); if (s == HV_OK) return status(p->Select()); if (s != HV_NONE) return s; }
  { Com<IUIAutomationExpandCollapsePattern> p; HVStatus s = pattern(h, UIA_ExpandCollapsePatternId, p);
    if (s == HV_OK) {
      ExpandCollapseState now;
      HRESULT hr = p->get_CurrentExpandCollapseState(&now);
      if (FAILED(hr)) return status(hr);
      return status(now == ExpandCollapseState_Expanded ? p->Collapse() : p->Expand());
    }
    if (s != HV_NONE) return s; }
  Com<IUIAutomationLegacyIAccessiblePattern> p;
  HVStatus s = pattern(h, UIA_LegacyIAccessiblePatternId, p);
  return s == HV_OK ? status(p->DoDefaultAction()) : s;
}

HVStatus hv_ax_focus(HVElement *h) { if (!hv_ax_start()) return HV_UNREADABLE; enter(); return status(h->e->SetFocus()); }

HVStatus hv_ax_scroll_to(HVElement *h) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  Com<IUIAutomationScrollItemPattern> p;
  HVStatus s = pattern(h, UIA_ScrollItemPatternId, p);
  return s == HV_OK ? status(p->ScrollIntoView()) : s;
}

}  // extern "C"
