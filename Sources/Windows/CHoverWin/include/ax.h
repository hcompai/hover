#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// UI Automation behind a C interface. Every call can cross into another process: call it off the main thread when it can wait.
typedef struct HVElement HVElement;

typedef enum {
  HV_OK = 0,
  HV_NONE = 1,         // the element answered: it has no such thing
  HV_GONE = 2,         // the element or its window is closed
  HV_UNREADABLE = 3,   // no answer in time, access refused, an error: nothing is known
} HVStatus;

typedef enum {
  HV_INVOKE = 1, HV_TOGGLE = 2, HV_EXPAND = 4, HV_SELECT = 8, HV_VALUE = 16, HV_VALUE_READONLY = 32,
  HV_TEXT = 64, HV_RANGE = 128, HV_SCROLL_ITEM = 256, HV_LEGACY_ACTION = 512, HV_WINDOW = 1024, HV_MODAL = 2048,
} HVPattern;

typedef struct {
  int32_t type;        // UIA_*ControlTypeId
  int32_t pid;
  int64_t hwnd;        // 0 when the element has no window of its own
  double x, y, width, height;
  bool enabled, offscreen, focused, password, dialog;
  uint32_t patterns;
  // UTF-16, never null; free them with hv_info_free.
  uint16_t *name, *help, *automation_id, *class_name, *aria_role, *aria_properties;
} HVInfo;

bool hv_ax_start(void);
void hv_ax_timeout(uint32_t milliseconds);
void hv_ax_retain(HVElement *);
void hv_ax_release(HVElement *);
bool hv_ax_same(HVElement *, HVElement *);

HVStatus hv_ax_at(double x, double y, HVElement **out);
HVStatus hv_ax_window(int64_t hwnd, HVElement **out);
HVStatus hv_ax_focused(HVElement **out);
HVStatus hv_ax_parent(HVElement *, HVElement **out);
// `*out` holds `*count` retained elements; free the array with hv_free.
HVStatus hv_ax_children(HVElement *, HVElement ***out, int32_t *count);

HVStatus hv_ax_info(HVElement *, HVInfo *out);
void hv_info_free(HVInfo *);
void hv_free(void *);

HVStatus hv_ax_value(HVElement *, uint16_t **out);          // refused for a password field
HVStatus hv_ax_set_value(HVElement *, const uint16_t *text);
HVStatus hv_ax_toggle_state(HVElement *, int32_t *out);     // 0 off, 1 on, 2 mixed; a selected radio button or tab is 1
HVStatus hv_ax_range(HVElement *, double *value, double *min, double *max);
HVStatus hv_ax_selection(HVElement *, int32_t *start, int32_t *length);
HVStatus hv_ax_select(HVElement *, int32_t start, int32_t length);
HVStatus hv_ax_selected_text(HVElement *, uint16_t **out);

HVStatus hv_ax_press(HVElement *);
HVStatus hv_ax_focus(HVElement *);
HVStatus hv_ax_scroll_to(HVElement *);

#ifdef __cplusplus
}
#endif
