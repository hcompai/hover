// ax.h over AT-SPI (libatspi), with X11 (xcb) only to know which window is on top, which is active, and their ids.
// libatspi is not thread-safe: one lock guards every call into it. Synchronous calls need no running GLib main loop.
#include "include/ax.h"
#include <atspi/atspi.h>
#include <dbus/dbus.h>
#include <xcb/xcb.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct HVElement {
  AtspiAccessible *a;
  atomic_int refs;
};

typedef struct { double x, y, w, h; } Rect;
typedef struct { AtspiAccessible *frame; Rect r; } Known;

enum { kMaxChildren = 5000, kMaxDepth = 64 };

// UIA control type ids.
enum {
  T_BUTTON = 50000, T_CALENDAR, T_CHECKBOX, T_COMBOBOX, T_EDIT, T_LINK, T_IMAGE, T_LISTITEM, T_LIST, T_MENU, T_MENUBAR,
  T_MENUITEM, T_PROGRESS, T_RADIO, T_SCROLLBAR, T_SLIDER, T_SPINNER, T_STATUSBAR, T_TAB, T_TABITEM, T_TEXT, T_TOOLBAR,
  T_TOOLTIP, T_TREE, T_TREEITEM, T_CUSTOM, T_GROUP, T_THUMB, T_DATAGRID, T_DATAITEM, T_DOCUMENT, T_SPLITBUTTON, T_WINDOW,
  T_PANE, T_HEADER, T_HEADERITEM, T_TABLE, T_TITLEBAR, T_SEPARATOR,
};

static GRecMutex lock;
static bool ready;
static int timeout_ms = 1000;
static GHashTable *pids;    // bus name -> pid
static GHashTable *frames;  // X window -> Known: finding a window's frame takes a dozen calls

static xcb_connection_t *xc;
static xcb_window_t xroot;
static xcb_atom_t atom_stacking, atom_pid, atom_active;

// MARK: status and strings

// libatspi keeps only the message of a D-Bus error.
static HVStatus status_of(const GError *e) {
  if (!e) return HV_OK;
  const char *m = e->message ? e->message : "";
  if (strstr(m, "does not exist") || strstr(m, "was not provided by any") || strstr(m, "ServiceUnknown") ||
      strstr(m, "disconnected"))
    return HV_GONE;
  if (strstr(m, "doesn't exist") || strstr(m, "No such method") || strstr(m, "UnknownMethod") || strstr(m, "not supported"))
    return HV_NONE;
  return HV_UNREADABLE;
}

static HVStatus take(GError **e) {
  HVStatus s = status_of(*e);
  g_clear_error(e);
  return s;
}

static uint16_t *utf16(const char *s) {
  char *valid = g_utf8_make_valid(s ? s : "", -1);
  glong n = 0;
  gunichar2 *w = g_utf8_to_utf16(valid, -1, NULL, &n, NULL);
  g_free(valid);
  uint16_t *out = malloc(((size_t)n + 1) * sizeof(uint16_t));
  if (!out) abort();
  if (w && n) memcpy(out, w, (size_t)n * sizeof(uint16_t));
  out[n] = 0;
  g_free(w);
  return out;
}

// AT-SPI counts characters, UI Automation UTF-16 units.
static int32_t units_before(const char *text, glong chars) {
  int32_t units = 0;
  for (const char *p = text; *p && chars > 0; p = g_utf8_next_char(p), chars--) units += g_utf8_get_char(p) > 0xFFFF ? 2 : 1;
  return units;
}

static glong chars_before(const char *text, int32_t units) {
  glong chars = 0;
  for (const char *p = text; *p && units > 0; p = g_utf8_next_char(p), chars++) units -= g_utf8_get_char(p) > 0xFFFF ? 2 : 1;
  return chars;
}

// MARK: elements

static HVElement *wrap(AtspiAccessible *a) {
  // Without our own event loop libatspi's cache would go stale: read everything but the interfaces live.
  AtspiObject *o = ATSPI_OBJECT(a);
  if (o->app) o->app->cache = ATSPI_CACHE_INTERFACES;
  HVElement *h = malloc(sizeof *h);
  if (!h) abort();
  h->a = a;
  atomic_init(&h->refs, 1);
  return h;
}

static HVStatus give(AtspiAccessible *a, HVElement **out) {
  if (!a) return HV_NONE;
  *out = wrap(a);
  return HV_OK;
}

static bool same(AtspiAccessible *a, AtspiAccessible *b) {
  if (a == b) return true;
  if (!a || !b) return false;
  AtspiObject *x = ATSPI_OBJECT(a), *y = ATSPI_OBJECT(b);
  return x->app && y->app && g_strcmp0(x->app->bus_name, y->app->bus_name) == 0 && g_strcmp0(x->path, y->path) == 0;
}

static HVStatus role_of(AtspiAccessible *a, AtspiRole *role) {
  GError *e = NULL;
  *role = atspi_accessible_get_role(a, &e);
  return take(&e);
}

// A state set that only says DEFUNCT is how libatspi reports a failed read.
static HVStatus states_of(AtspiAccessible *a, AtspiStateSet **out) {
  *out = atspi_accessible_get_state_set(a);
  if (!atspi_state_set_contains(*out, ATSPI_STATE_DEFUNCT)) return HV_OK;
  g_clear_object(out);
  return HV_GONE;
}

static bool has_state(AtspiAccessible *a, AtspiStateType s) {
  AtspiStateSet *set = atspi_accessible_get_state_set(a);
  bool r = atspi_state_set_contains(set, s);
  g_object_unref(set);
  return r;
}

static HVStatus extents_of(AtspiAccessible *a, Rect *r) {
  AtspiComponent *c = atspi_accessible_get_component_iface(a);
  if (!c) return HV_NONE;
  GError *e = NULL;
  AtspiRect *got = atspi_component_get_extents(c, ATSPI_COORD_TYPE_SCREEN, &e);
  g_object_unref(c);
  if (got) *r = (Rect){got->x, got->y, got->width, got->height};
  g_free(got);
  return take(&e);
}

static bool holds(Rect r, double x, double y) { return r.w > 0 && r.h > 0 && x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h; }

static double overlap(Rect a, Rect b) {
  double w = fmin(a.x + a.w, b.x + b.w) - fmax(a.x, b.x), h = fmin(a.y + a.h, b.y + b.h) - fmax(a.y, b.y);
  if (w <= 0 || h <= 0) return 0;
  return w * h / (a.w * a.h + b.w * b.h - w * h);
}

static HVStatus parent_of(AtspiAccessible *a, AtspiAccessible **out) {
  GError *e = NULL;
  *out = atspi_accessible_get_parent(a, &e);
  return take(&e);
}

static HVStatus child_count(AtspiAccessible *a, int *n) {
  GError *e = NULL;
  *n = atspi_accessible_get_child_count(a, &e);
  return take(&e);
}

static HVStatus child_at(AtspiAccessible *a, int i, AtspiAccessible **out) {
  GError *e = NULL;
  *out = atspi_accessible_get_child_at_index(a, i, &e);
  return take(&e);
}

static char *attribute(GHashTable *attrs, const char *key) { return attrs ? g_hash_table_lookup(attrs, key) : NULL; }

// MARK: applications

// libatspi's own call waits 25 s: ask the bus with our timeout, once per application.
static int32_t pid_of(AtspiAccessible *a) {
  AtspiApplication *app = ATSPI_OBJECT(a)->app;
  if (!app || !app->bus_name || !app->bus) return 0;
  gpointer known = g_hash_table_lookup(pids, app->bus_name);
  if (known) return GPOINTER_TO_INT(known);
  DBusMessage *m = dbus_message_new_method_call(DBUS_SERVICE_DBUS, DBUS_PATH_DBUS, DBUS_INTERFACE_DBUS, "GetConnectionUnixProcessID");
  const char *name = app->bus_name;
  dbus_message_append_args(m, DBUS_TYPE_STRING, &name, DBUS_TYPE_INVALID);
  DBusError err;
  dbus_error_init(&err);
  DBusMessage *reply = dbus_connection_send_with_reply_and_block(app->bus, m, timeout_ms, &err);
  dbus_message_unref(m);
  uint32_t pid = 0;
  if (reply) dbus_message_get_args(reply, &err, DBUS_TYPE_UINT32, &pid, DBUS_TYPE_INVALID);
  if (reply) dbus_message_unref(reply);
  dbus_error_free(&err);
  if (pid) g_hash_table_insert(pids, g_strdup(app->bus_name), GINT_TO_POINTER((int)pid));
  return (int32_t)pid;
}

static HVStatus app_of_pid(int32_t pid, AtspiAccessible **out) {
  *out = NULL;
  AtspiAccessible *desktop = atspi_get_desktop(0);
  int n = 0;
  HVStatus s = child_count(desktop, &n);
  for (int i = 0; s == HV_OK && i < n && !*out; i++) {
    AtspiAccessible *app = NULL;
    if (child_at(desktop, i, &app) != HV_OK || !app) continue;  // an app that just quit
    if (pid_of(app) == pid) *out = app;
    else g_object_unref(app);
  }
  g_object_unref(desktop);
  return s != HV_OK ? s : *out ? HV_OK : HV_NONE;
}

// The child of `app` whose frame best matches `r`.
static HVStatus frame_matching(AtspiAccessible *app, Rect r, AtspiAccessible **out) {
  *out = NULL;
  int n = 0;
  HVStatus s = child_count(app, &n);
  double best = 0;
  for (int i = 0; s == HV_OK && i < n; i++) {
    AtspiAccessible *f = NULL;
    Rect fr;
    if (child_at(app, i, &f) != HV_OK || !f) continue;
    double o = extents_of(f, &fr) == HV_OK ? overlap(r, fr) : 0;
    if (o > best) { best = o; g_clear_object(out); *out = f; }
    else g_object_unref(f);
  }
  return s != HV_OK ? s : *out ? HV_OK : HV_NONE;
}

// MARK: X11

static void *x_reply(void *reply, xcb_generic_error_t *error) {
  free(error);
  return reply;
}

static xcb_atom_t x_atom(const char *name) {
  xcb_intern_atom_reply_t *r = x_reply(xcb_intern_atom_reply(xc, xcb_intern_atom(xc, 0, (uint16_t)strlen(name), name), NULL), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static bool x_ready(void) {
  static bool tried;
  if (!tried) {
    tried = true;
    int screen = 0;
    xc = xcb_connect(NULL, &screen);
    if (xcb_connection_has_error(xc)) { xcb_disconnect(xc); xc = NULL; return false; }
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(xc));
    for (int i = 0; i < screen && it.rem; i++) xcb_screen_next(&it);
    xroot = it.data->root;
    atom_stacking = x_atom("_NET_CLIENT_LIST_STACKING");
    atom_pid = x_atom("_NET_WM_PID");
    atom_active = x_atom("_NET_ACTIVE_WINDOW");
  }
  return xc && !xcb_connection_has_error(xc);
}

// The values of a 32-bit property; free them.
static uint32_t *x_property(xcb_window_t w, xcb_atom_t property, int *count) {
  *count = 0;
  xcb_get_property_reply_t *r = xcb_get_property_reply(xc, xcb_get_property(xc, 0, w, property, XCB_ATOM_ANY, 0, 1 << 16), NULL);
  if (!r || r->format != 32) { free(r); return NULL; }
  int n = xcb_get_property_value_length(r) / 4;
  uint32_t *out = malloc(((size_t)n + 1) * sizeof(uint32_t));
  if (!out) abort();
  memcpy(out, xcb_get_property_value(r), (size_t)n * 4);
  free(r);
  *count = n;
  return out;
}

static int32_t x_pid(xcb_window_t w) {
  int n = 0;
  uint32_t *v = x_property(w, atom_pid, &n);
  int32_t pid = n ? (int32_t)v[0] : 0;
  free(v);
  return pid;
}

// Where a window is on screen; HV_GONE once it is destroyed.
static HVStatus x_rect(xcb_window_t w, Rect *r, bool *viewable) {
  xcb_get_geometry_cookie_t g = xcb_get_geometry(xc, w);
  xcb_translate_coordinates_cookie_t t = xcb_translate_coordinates(xc, w, xroot, 0, 0);
  xcb_get_window_attributes_cookie_t a = xcb_get_window_attributes(xc, w);
  xcb_generic_error_t *ge = NULL, *te = NULL, *ae = NULL;
  xcb_get_geometry_reply_t *geo = xcb_get_geometry_reply(xc, g, &ge);
  xcb_translate_coordinates_reply_t *at = xcb_translate_coordinates_reply(xc, t, &te);
  xcb_get_window_attributes_reply_t *attr = xcb_get_window_attributes_reply(xc, a, &ae);
  HVStatus s = geo && at && attr ? HV_OK : (ge || te || ae) ? HV_GONE : HV_UNREADABLE;
  if (s == HV_OK) {
    *r = (Rect){at->dst_x, at->dst_y, geo->width, geo->height};
    *viewable = attr->map_state == XCB_MAP_STATE_VIEWABLE;
  }
  free(geo); free(at); free(attr); free(ge); free(te); free(ae);
  return s;
}

static void forget(gpointer known) {
  g_object_unref(((Known *)known)->frame);
  g_free(known);
}

static HVStatus frame_of_window(xcb_window_t w, AtspiAccessible **out) {
  *out = NULL;
  Rect r;
  bool viewable;
  HVStatus s = x_rect(w, &r, &viewable);
  if (s != HV_OK) {
    g_hash_table_remove(frames, GUINT_TO_POINTER(w));
    return s;
  }
  Known *known = g_hash_table_lookup(frames, GUINT_TO_POINTER(w));
  AtspiRole role;
  if (known && !memcmp(&known->r, &r, sizeof r) && role_of(known->frame, &role) == HV_OK) {
    *out = g_object_ref(known->frame);
    return HV_OK;
  }
  int32_t pid = x_pid(w);
  if (!pid) return HV_NONE;
  AtspiAccessible *app = NULL;
  if ((s = app_of_pid(pid, &app)) != HV_OK) return s;
  s = frame_matching(app, r, out);
  g_object_unref(app);
  if (s != HV_OK) return s;
  known = g_new(Known, 1);
  *known = (Known){g_object_ref(*out), r};
  g_hash_table_insert(frames, GUINT_TO_POINTER(w), known);
  return s;
}

// The client window of `pid` that best matches `r`, or 0.
static int64_t window_of_frame(int32_t pid, Rect r) {
  if (!x_ready() || !pid) return 0;
  int n = 0;
  uint32_t *windows = x_property(xroot, atom_stacking, &n);
  int64_t found = 0;
  double best = 0;
  for (int i = 0; i < n; i++) {
    Rect wr;
    bool viewable;
    if (x_pid(windows[i]) != pid || x_rect(windows[i], &wr, &viewable) != HV_OK) continue;
    double o = overlap(r, wr);
    if (o > best) { best = o; found = windows[i]; }
  }
  free(windows);
  return found;
}

// MARK: finding

// Without X: the active frame holding the point, or else any showing one.
static HVStatus frame_at_without_x(double x, double y, AtspiAccessible **out) {
  *out = NULL;
  AtspiAccessible *desktop = atspi_get_desktop(0);
  int apps = 0;
  HVStatus s = child_count(desktop, &apps);
  for (int i = 0; s == HV_OK && i < apps; i++) {
    AtspiAccessible *app = NULL;
    int n = 0;
    if (child_at(desktop, i, &app) != HV_OK || !app) continue;
    if (child_count(app, &n) != HV_OK) n = 0;
    for (int j = 0; j < n; j++) {
      AtspiAccessible *f = NULL;
      Rect r;
      if (child_at(app, j, &f) != HV_OK || !f) continue;
      bool keep = extents_of(f, &r) == HV_OK && holds(r, x, y) && has_state(f, ATSPI_STATE_SHOWING) && (!*out || has_state(f, ATSPI_STATE_ACTIVE));
      if (keep) { g_clear_object(out); *out = f; }
      else g_object_unref(f);
    }
    g_object_unref(app);
  }
  g_object_unref(desktop);
  return s != HV_OK ? s : *out ? HV_OK : HV_NONE;
}

static HVStatus frame_at(double x, double y, AtspiAccessible **out) {
  if (!x_ready()) return frame_at_without_x(x, y, out);
  *out = NULL;
  int n = 0;
  uint32_t *windows = x_property(xroot, atom_stacking, &n);
  if (!windows) return frame_at_without_x(x, y, out);
  HVStatus s = HV_NONE;
  for (int i = n - 1; i >= 0; i--) {  // top first
    Rect r;
    bool viewable;
    if (x_rect(windows[i], &r, &viewable) != HV_OK || !viewable || !holds(r, x, y)) continue;
    s = frame_of_window(windows[i], out);
    break;
  }
  free(windows);
  return s;
}

static HVStatus active_frame(AtspiAccessible **out) {
  *out = NULL;
  if (x_ready()) {
    int n = 0;
    uint32_t *active = x_property(xroot, atom_active, &n);
    xcb_window_t w = n ? active[0] : 0;
    free(active);
    if (w) return frame_of_window(w, out);
  }
  AtspiAccessible *desktop = atspi_get_desktop(0);
  int apps = 0;
  HVStatus s = child_count(desktop, &apps);
  for (int i = 0; s == HV_OK && i < apps && !*out; i++) {
    AtspiAccessible *app = NULL;
    int frames = 0;
    if (child_at(desktop, i, &app) != HV_OK || !app) continue;
    if (child_count(app, &frames) != HV_OK) frames = 0;
    for (int j = 0; j < frames && !*out; j++) {
      AtspiAccessible *f = NULL;
      if (child_at(app, j, &f) != HV_OK || !f) continue;
      if (has_state(f, ATSPI_STATE_ACTIVE)) *out = f;
      else g_object_unref(f);
    }
    g_object_unref(app);
  }
  g_object_unref(desktop);
  return s != HV_OK ? s : *out ? HV_OK : HV_NONE;
}

static bool presentational(AtspiRole r) {
  switch (r) {
    case ATSPI_ROLE_PUSH_BUTTON: case ATSPI_ROLE_TOGGLE_BUTTON: case ATSPI_ROLE_PUSH_BUTTON_MENU: case ATSPI_ROLE_CHECK_BOX:
    case ATSPI_ROLE_RADIO_BUTTON: case ATSPI_ROLE_PAGE_TAB: case ATSPI_ROLE_MENU_ITEM: case ATSPI_ROLE_CHECK_MENU_ITEM:
    case ATSPI_ROLE_RADIO_MENU_ITEM: case ATSPI_ROLE_IMAGE: case ATSPI_ROLE_SLIDER: case ATSPI_ROLE_PROGRESS_BAR:
    case ATSPI_ROLE_SCROLL_BAR: case ATSPI_ROLE_SEPARATOR: case ATSPI_ROLE_ENTRY: case ATSPI_ROLE_PASSWORD_TEXT:
    case ATSPI_ROLE_SPIN_BUTTON:
      return true;
    default:
      return false;
  }
}

// What a control may hold that UI Automation shows as the control itself.
static bool leaf(AtspiRole r) {
  return r == ATSPI_ROLE_STATIC || r == ATSPI_ROLE_LABEL || r == ATSPI_ROLE_IMAGE || r == ATSPI_ROLE_ICON || r == ATSPI_ROLE_CAPTION ||
         r == ATSPI_ROLE_TEXT;
}

// The last showing child of `a` that holds the point: drawn over its siblings.
static AtspiAccessible *child_holding(AtspiAccessible *a, double x, double y) {
  int n = 0;
  if (child_count(a, &n) != HV_OK || n <= 0 || n > kMaxChildren) return NULL;
  for (int i = n - 1; i >= 0; i--) {
    AtspiAccessible *c = NULL;
    Rect r;
    if (child_at(a, i, &c) != HV_OK || !c) continue;
    if (extents_of(c, &r) == HV_OK && holds(r, x, y) && has_state(c, ATSPI_STATE_SHOWING)) return c;
    g_object_unref(c);
  }
  return NULL;
}

// Chromium answers a hit test from a cache of its last one, then corrects it asynchronously: its first answer at a new
// point can be a container or a hidden node. So climb to what holds the point, then descend by the children's extents.
static HVStatus hit(AtspiAccessible *frame, double x, double y, AtspiAccessible **out) {
  AtspiAccessible *e = g_object_ref(frame);
  for (int i = 0; i < 8; i++) {
    AtspiComponent *c = atspi_accessible_get_component_iface(e);
    if (!c) break;
    GError *err = NULL;
    AtspiAccessible *next = atspi_component_get_accessible_at_point(c, (gint)x, (gint)y, ATSPI_COORD_TYPE_SCREEN, &err);
    g_object_unref(c);
    HVStatus s = take(&err);
    if (s == HV_GONE || s == HV_UNREADABLE) { g_clear_object(&next); g_object_unref(e); return s; }
    if (!next || same(next, e)) { g_clear_object(&next); break; }
    g_object_unref(e);
    e = next;
  }
  while (!same(e, frame)) {
    Rect r;
    if (extents_of(e, &r) == HV_OK && holds(r, x, y) && has_state(e, ATSPI_STATE_SHOWING)) break;
    AtspiAccessible *up = NULL;
    if (parent_of(e, &up) != HV_OK || !up) { g_clear_object(&up); g_object_unref(e); e = g_object_ref(frame); break; }
    g_object_unref(e);
    e = up;
  }
  AtspiRole role = ATSPI_ROLE_INVALID;
  if (role_of(e, &role) == HV_OK && presentational(role)) {
    *out = e;
    return HV_OK;
  }
  for (int depth = 0; depth < kMaxDepth; depth++) {
    AtspiAccessible *c = child_holding(e, x, y);
    if (!c) break;
    g_object_unref(e);
    e = c;
  }
  if (role_of(e, &role) != HV_OK || !leaf(role)) {
    *out = e;
    return HV_OK;
  }
  AtspiAccessible *up = g_object_ref(e);
  for (int k = 0; k < 2; k++) {
    AtspiAccessible *next = NULL;
    AtspiRole r;
    if (parent_of(up, &next) != HV_OK || !next) { g_clear_object(&next); break; }
    g_object_unref(up);
    up = next;
    if (role_of(up, &r) == HV_OK && presentational(r)) { g_object_unref(e); e = g_object_ref(up); break; }
  }
  g_object_unref(up);
  *out = e;
  return HV_OK;
}

// MARK: reading

static int32_t control_type(AtspiRole role, bool top, const char *aria) {
  switch (role) {
    case ATSPI_ROLE_PUSH_BUTTON: case ATSPI_ROLE_TOGGLE_BUTTON: case ATSPI_ROLE_PUSH_BUTTON_MENU:  return T_BUTTON;
    case ATSPI_ROLE_CALENDAR: return T_CALENDAR;
    case ATSPI_ROLE_CHECK_BOX: return T_CHECKBOX;
    case ATSPI_ROLE_COMBO_BOX: return T_COMBOBOX;
    case ATSPI_ROLE_ENTRY: case ATSPI_ROLE_PASSWORD_TEXT: case ATSPI_ROLE_TEXT: case ATSPI_ROLE_TERMINAL: return T_EDIT;
    case ATSPI_ROLE_LINK: return T_LINK;
    case ATSPI_ROLE_IMAGE: case ATSPI_ROLE_ICON: case ATSPI_ROLE_IMAGE_MAP: case ATSPI_ROLE_CANVAS: return T_IMAGE;
    case ATSPI_ROLE_LIST_ITEM: case ATSPI_ROLE_DESCRIPTION_TERM: case ATSPI_ROLE_DESCRIPTION_VALUE: return T_LISTITEM;
    case ATSPI_ROLE_LIST: case ATSPI_ROLE_LIST_BOX: case ATSPI_ROLE_DESCRIPTION_LIST: return T_LIST;
    case ATSPI_ROLE_MENU: case ATSPI_ROLE_POPUP_MENU: return T_MENU;
    case ATSPI_ROLE_MENU_BAR: return T_MENUBAR;
    case ATSPI_ROLE_MENU_ITEM: case ATSPI_ROLE_CHECK_MENU_ITEM: case ATSPI_ROLE_RADIO_MENU_ITEM: case ATSPI_ROLE_TEAROFF_MENU_ITEM: return T_MENUITEM;
    case ATSPI_ROLE_PROGRESS_BAR: case ATSPI_ROLE_LEVEL_BAR: return T_PROGRESS;
    case ATSPI_ROLE_RADIO_BUTTON: return T_RADIO;
    case ATSPI_ROLE_SCROLL_BAR: return T_SCROLLBAR;
    case ATSPI_ROLE_SLIDER: return T_SLIDER;
    case ATSPI_ROLE_SPIN_BUTTON: return T_SPINNER;
    case ATSPI_ROLE_STATUS_BAR: return T_STATUSBAR;
    case ATSPI_ROLE_PAGE_TAB_LIST: return T_TAB;
    case ATSPI_ROLE_PAGE_TAB: return T_TABITEM;
    case ATSPI_ROLE_STATIC: case ATSPI_ROLE_LABEL: case ATSPI_ROLE_CAPTION: case ATSPI_ROLE_ACCELERATOR_LABEL: return T_TEXT;
    case ATSPI_ROLE_TOOL_BAR: return T_TOOLBAR;
    case ATSPI_ROLE_TOOL_TIP: return T_TOOLTIP;
    case ATSPI_ROLE_TREE: case ATSPI_ROLE_TREE_TABLE: return T_TREE;
    case ATSPI_ROLE_TREE_ITEM: return T_TREEITEM;
    case ATSPI_ROLE_TABLE: return aria && (!strcmp(aria, "grid") || !strcmp(aria, "treegrid")) ? T_DATAGRID : T_TABLE;
    case ATSPI_ROLE_TABLE_ROW: case ATSPI_ROLE_TABLE_CELL: return T_DATAITEM;
    case ATSPI_ROLE_COLUMN_HEADER: case ATSPI_ROLE_ROW_HEADER: case ATSPI_ROLE_TABLE_COLUMN_HEADER: case ATSPI_ROLE_TABLE_ROW_HEADER: return T_HEADERITEM;
    case ATSPI_ROLE_DOCUMENT_WEB: case ATSPI_ROLE_DOCUMENT_FRAME: case ATSPI_ROLE_DOCUMENT_TEXT: case ATSPI_ROLE_DOCUMENT_EMAIL:
    case ATSPI_ROLE_DOCUMENT_PRESENTATION: case ATSPI_ROLE_DOCUMENT_SPREADSHEET:
      return T_DOCUMENT;
    case ATSPI_ROLE_SEPARATOR: return T_SEPARATOR;
    case ATSPI_ROLE_FRAME: case ATSPI_ROLE_WINDOW: return top ? T_WINDOW : T_PANE;
    case ATSPI_ROLE_DIALOG: case ATSPI_ROLE_ALERT: case ATSPI_ROLE_FILE_CHOOSER: return top ? T_WINDOW : T_PANE;
    case ATSPI_ROLE_APPLICATION: case ATSPI_ROLE_INTERNAL_FRAME: case ATSPI_ROLE_SCROLL_PANE: case ATSPI_ROLE_SPLIT_PANE:
    case ATSPI_ROLE_ROOT_PANE: case ATSPI_ROLE_LAYERED_PANE: case ATSPI_ROLE_GLASS_PANE: case ATSPI_ROLE_OPTION_PANE:
    case ATSPI_ROLE_VIEWPORT: case ATSPI_ROLE_DESKTOP_FRAME: case ATSPI_ROLE_FILLER:
      return T_PANE;
    case ATSPI_ROLE_HEADING: case ATSPI_ROLE_PANEL: case ATSPI_ROLE_SECTION: case ATSPI_ROLE_FORM: case ATSPI_ROLE_GROUPING:
    case ATSPI_ROLE_PARAGRAPH: case ATSPI_ROLE_LANDMARK: case ATSPI_ROLE_ARTICLE: case ATSPI_ROLE_BLOCK_QUOTE:
    case ATSPI_ROLE_HEADER: case ATSPI_ROLE_FOOTER: case ATSPI_ROLE_LOG: case ATSPI_ROLE_MARQUEE: case ATSPI_ROLE_TIMER:
    case ATSPI_ROLE_NOTIFICATION: case ATSPI_ROLE_COMMENT: case ATSPI_ROLE_FOOTNOTE: case ATSPI_ROLE_DEFINITION:
    case ATSPI_ROLE_MATH: case ATSPI_ROLE_CONTENT_DELETION: case ATSPI_ROLE_CONTENT_INSERTION:
    case ATSPI_ROLE_MARK: case ATSPI_ROLE_SUGGESTION: case ATSPI_ROLE_AUDIO: case ATSPI_ROLE_VIDEO: case ATSPI_ROLE_EMBEDDED:
    case ATSPI_ROLE_INFO_BAR: case ATSPI_ROLE_RULER: case ATSPI_ROLE_EDITBAR: case ATSPI_ROLE_REDUNDANT_OBJECT:
      return T_GROUP;
    default:
      return T_CUSTOM;
  }
}

// What Chromium's UI Automation gives as AriaRole when the page names none.
static const char *implicit_aria(AtspiRole role, GHashTable *attrs) {
  switch (role) {
    case ATSPI_ROLE_HEADING: return "heading";
    case ATSPI_ROLE_DOCUMENT_WEB: return "document";
    case ATSPI_ROLE_DIALOG: return "dialog";
    case ATSPI_ROLE_ALERT: return "alertdialog";
    case ATSPI_ROLE_ENTRY: return g_strcmp0(attribute(attrs, "text-input-type"), "search") == 0 ? "searchbox" : "";
    default: return "";
  }
}

static bool is_password(AtspiRole role, GHashTable *attrs) {
  return role == ATSPI_ROLE_PASSWORD_TEXT || g_strcmp0(attribute(attrs, "text-input-type"), "password") == 0;
}

// The role and attributes say whether text may be read: unknown counts as secret.
static HVStatus check_secret(AtspiAccessible *a, AtspiRole *role) {
  HVStatus s = role_of(a, role);
  if (s != HV_OK) return s;
  GError *e = NULL;
  GHashTable *attrs = atspi_accessible_get_attributes(a, &e);
  if ((s = take(&e)) != HV_OK) { if (attrs) g_hash_table_unref(attrs); return s; }
  bool secret = is_password(*role, attrs);
  if (attrs) g_hash_table_unref(attrs);
  return secret ? HV_NONE : HV_OK;
}

static char *action_name(AtspiAccessible *a, int i) {
  AtspiAction *act = atspi_accessible_get_action_iface(a);
  if (!act) return NULL;
  char *name = atspi_action_get_action_name(act, i, NULL);
  g_object_unref(act);
  return name;
}

static bool any_of(const char *s, const char *const *list) {
  for (; s && *list; list++) if (!strcmp(s, *list)) return true;
  return false;
}

static const char *const kInvokeActions[] = {"press", "click", "jump", "activate", NULL};
static const char *const kNoActions[] = {"", "showContextMenu", "doDefault", NULL};

static bool is_text_field(AtspiRole role) {
  return role == ATSPI_ROLE_ENTRY || role == ATSPI_ROLE_PASSWORD_TEXT || role == ATSPI_ROLE_TEXT || role == ATSPI_ROLE_SPIN_BUTTON ||
         role == ATSPI_ROLE_TERMINAL;
}

static bool is_document(AtspiRole role) {
  return role == ATSPI_ROLE_DOCUMENT_WEB || role == ATSPI_ROLE_DOCUMENT_FRAME || role == ATSPI_ROLE_DOCUMENT_TEXT;
}

static bool toggles(AtspiRole role, AtspiStateSet *st) {
  if (role == ATSPI_ROLE_RADIO_BUTTON || role == ATSPI_ROLE_RADIO_MENU_ITEM) return false;
  return role == ATSPI_ROLE_CHECK_BOX || role == ATSPI_ROLE_TOGGLE_BUTTON || role == ATSPI_ROLE_CHECK_MENU_ITEM ||
         atspi_state_set_contains(st, ATSPI_STATE_CHECKABLE);
}

static bool selectable(AtspiRole role, AtspiStateSet *st) {
  return role == ATSPI_ROLE_RADIO_BUTTON || role == ATSPI_ROLE_RADIO_MENU_ITEM || atspi_state_set_contains(st, ATSPI_STATE_SELECTABLE);
}

static uint32_t patterns(AtspiAccessible *a, AtspiRole role, AtspiStateSet *st, bool window) {
  uint32_t p = 0;
  char *act = action_name(a, 0);
  bool acts = act && !any_of(act, kNoActions);
  if (acts && any_of(act, kInvokeActions) && !is_text_field(role) && !toggles(role, st)) p |= HV_INVOKE;
  if (acts) p |= HV_LEGACY_ACTION;
  g_free(act);
  if (toggles(role, st)) p |= HV_TOGGLE;
  if (selectable(role, st)) p |= HV_SELECT;
  if (atspi_state_set_contains(st, ATSPI_STATE_EXPANDABLE)) p |= HV_EXPAND;
  AtspiValue *value = atspi_accessible_get_value_iface(a);
  if (value && !is_text_field(role)) p |= HV_RANGE;
  g_clear_object(&value);
  AtspiEditableText *edit = atspi_accessible_get_editable_text_iface(a);
  if (edit || is_text_field(role) || is_document(role) || role == ATSPI_ROLE_COMBO_BOX) {
    p |= HV_VALUE;
    if (!atspi_state_set_contains(st, ATSPI_STATE_EDITABLE)) p |= HV_VALUE_READONLY;
  }
  g_clear_object(&edit);
  AtspiText *text = atspi_accessible_get_text_iface(a);
  if (text && (is_text_field(role) || is_document(role) || atspi_state_set_contains(st, ATSPI_STATE_EDITABLE))) p |= HV_TEXT;
  g_clear_object(&text);
  AtspiComponent *c = atspi_accessible_get_component_iface(a);
  if (c && !window && role != ATSPI_ROLE_APPLICATION) p |= HV_SCROLL_ITEM;
  g_clear_object(&c);
  if (window) p |= HV_WINDOW | (atspi_state_set_contains(st, ATSPI_STATE_MODAL) ? HV_MODAL : 0);
  return p;
}

static char *aria_properties(AtspiStateSet *st, GHashTable *attrs) {
  GString *s = g_string_new(NULL);
  if (atspi_state_set_contains(st, ATSPI_STATE_CHECKABLE))
    g_string_append_printf(s, "checked=%s;", atspi_state_set_contains(st, ATSPI_STATE_INDETERMINATE) ? "mixed"
                                              : atspi_state_set_contains(st, ATSPI_STATE_CHECKED)     ? "true" : "false");
  if (atspi_state_set_contains(st, ATSPI_STATE_EXPANDABLE))
    g_string_append_printf(s, "expanded=%s;", atspi_state_set_contains(st, ATSPI_STATE_EXPANDED) ? "true" : "false");
  if (atspi_state_set_contains(st, ATSPI_STATE_SELECTABLE))
    g_string_append_printf(s, "selected=%s;", atspi_state_set_contains(st, ATSPI_STATE_SELECTED) ? "true" : "false");
  if (atspi_state_set_contains(st, ATSPI_STATE_MULTI_LINE)) g_string_append(s, "multiline=true;");
  if (atspi_state_set_contains(st, ATSPI_STATE_READ_ONLY)) g_string_append(s, "readonly=true;");
  if (atspi_state_set_contains(st, ATSPI_STATE_REQUIRED)) g_string_append(s, "required=true;");
  if (!atspi_state_set_contains(st, ATSPI_STATE_ENABLED)) g_string_append(s, "disabled=true;");
  const char *level = attribute(attrs, "level");
  if (level) g_string_append_printf(s, "level=%s;", level);
  if (s->len) g_string_truncate(s, s->len - 1);
  return g_string_free(s, FALSE);
}

static HVStatus read_info(AtspiAccessible *a, HVInfo *out) {
  AtspiRole role;
  HVStatus s = role_of(a, &role);
  if (s != HV_OK) return s;
  AtspiStateSet *st;
  if ((s = states_of(a, &st)) != HV_OK) return s;
  GError *e = NULL;
  char *name = atspi_accessible_get_name(a, &e);
  char *help = (s = take(&e)) == HV_OK ? atspi_accessible_get_description(a, &e) : NULL;
  if (s == HV_OK) s = take(&e);
  GHashTable *attrs = s == HV_OK ? atspi_accessible_get_attributes(a, &e) : NULL;
  if (s == HV_OK) s = take(&e);
  char *id = s == HV_OK ? atspi_accessible_get_accessible_id(a, NULL) : NULL;
  bool top = false;
  if (s == HV_OK && (role == ATSPI_ROLE_FRAME || role == ATSPI_ROLE_WINDOW || role == ATSPI_ROLE_DIALOG || role == ATSPI_ROLE_ALERT ||
                     role == ATSPI_ROLE_FILE_CHOOSER)) {
    AtspiAccessible *up = NULL;
    AtspiRole up_role = ATSPI_ROLE_INVALID;
    if ((s = parent_of(a, &up)) == HV_OK && up) s = role_of(up, &up_role);
    g_clear_object(&up);
    top = up_role == ATSPI_ROLE_APPLICATION;
  }
  Rect r = {0};
  if (s == HV_OK && (s = extents_of(a, &r)) == HV_NONE) s = HV_OK;
  if (s == HV_OK) {
    char *xml_roles = attribute(attrs, "xml-roles");
    char *aria = xml_roles && *xml_roles ? g_strndup(xml_roles, strcspn(xml_roles, " ")) : g_strdup(implicit_aria(role, attrs));
    char *props = aria_properties(st, attrs);
    const char *placeholder = attribute(attrs, "placeholder");
    const char *dom_id = id && *id ? id : attribute(attrs, "id");
    out->type = control_type(role, top, aria);
    out->pid = pid_of(a);
    out->hwnd = top ? window_of_frame(out->pid, r) : 0;
    out->x = r.x; out->y = r.y; out->width = r.w; out->height = r.h;
    out->enabled = atspi_state_set_contains(st, ATSPI_STATE_ENABLED) || atspi_state_set_contains(st, ATSPI_STATE_SENSITIVE);
    out->offscreen = !atspi_state_set_contains(st, ATSPI_STATE_SHOWING);
    out->focused = atspi_state_set_contains(st, ATSPI_STATE_FOCUSED);
    out->password = is_password(role, attrs);
    out->dialog = role == ATSPI_ROLE_DIALOG || role == ATSPI_ROLE_ALERT || role == ATSPI_ROLE_FILE_CHOOSER || !g_strcmp0(aria, "dialog") ||
                  !g_strcmp0(aria, "alertdialog");
    out->patterns = patterns(a, role, st, top);
    out->name = utf16(name);
    out->help = utf16(help && *help ? help : placeholder);
    out->automation_id = utf16(dom_id);
    out->class_name = utf16(attribute(attrs, "class"));
    out->aria_role = utf16(aria);
    out->aria_properties = utf16(props);
    g_free(aria);
    g_free(props);
  }
  g_free(name); g_free(help); g_free(id);
  if (attrs) g_hash_table_unref(attrs);
  g_object_unref(st);
  return s;
}

static HVStatus text_of(AtspiAccessible *a, char **out) {
  *out = NULL;
  AtspiText *t = atspi_accessible_get_text_iface(a);
  if (!t) return HV_NONE;
  GError *e = NULL;
  *out = atspi_text_get_text(t, 0, -1, &e);
  g_object_unref(t);
  HVStatus s = take(&e);
  if (s != HV_OK) g_clear_pointer(out, g_free);
  return s;
}

static bool only_objects(const char *text) {
  for (const char *p = text; *p; p = g_utf8_next_char(p)) if (g_utf8_get_char(p) != 0xFFFC) return false;
  return true;
}

// A select shows the name of its selected option. Takes a reference to `a`.
static HVStatus selected_option(AtspiAccessible *a, char **out) {
  HVStatus s = HV_NONE;
  for (int depth = 0; depth < 3 && !*out; depth++) {
    AtspiSelection *sel = atspi_accessible_get_selection_iface(a);
    if (sel) {
      GError *e = NULL;
      AtspiAccessible *item = atspi_selection_get_selected_child(sel, 0, &e);
      g_object_unref(sel);
      s = take(&e);
      if (s == HV_OK && item) *out = atspi_accessible_get_name(item, NULL);
      g_clear_object(&item);
      if (s != HV_OK || *out) break;
    }
    AtspiAccessible *child = NULL;
    int n = 0;
    if (child_count(a, &n) != HV_OK || n < 1 || child_at(a, 0, &child) != HV_OK || !child) { g_clear_object(&child); break; }
    g_object_unref(a);
    a = child;
  }
  g_object_unref(a);
  return *out ? HV_OK : s == HV_OK ? HV_NONE : s;
}

static HVStatus read_value(AtspiAccessible *a, char **out) {
  AtspiRole role;
  HVStatus s = check_secret(a, &role);
  if (s != HV_OK) return s;
  if (is_document(role)) {
    AtspiDocument *d = atspi_accessible_get_document_iface(a);
    if (!d) return HV_NONE;
    GError *e = NULL;
    GHashTable *attrs = atspi_document_get_document_attributes(d, &e);
    g_object_unref(d);
    if ((s = take(&e)) != HV_OK) { if (attrs) g_hash_table_unref(attrs); return s; }
    const char *url = attribute(attrs, "URI");
    if (!url) url = attribute(attrs, "DocURL");
    *out = g_strdup(url);
    if (attrs) g_hash_table_unref(attrs);
    return *out ? HV_OK : HV_NONE;
  }
  if ((s = text_of(a, out)) != HV_OK && s != HV_NONE) return s;
  if (role == ATSPI_ROLE_COMBO_BOX && (!*out || only_objects(*out))) {
    g_clear_pointer(out, g_free);
    return selected_option(g_object_ref(a), out);
  }
  return *out ? HV_OK : HV_NONE;
}

// MARK: acting

static HVStatus do_action(AtspiAccessible *a, int i) {
  AtspiAction *act = atspi_accessible_get_action_iface(a);
  if (!act) return HV_NONE;
  GError *e = NULL;
  gboolean done = atspi_action_do_action(act, i, &e);
  g_object_unref(act);
  HVStatus s = take(&e);
  return s == HV_OK && !done ? HV_NONE : s;
}

static HVStatus press(AtspiAccessible *a) {
  AtspiAction *act = atspi_accessible_get_action_iface(a);
  GError *err = NULL;
  int n = act ? atspi_action_get_n_actions(act, &err) : 0;
  g_clear_object(&act);
  HVStatus gone = take(&err);
  if (gone != HV_OK) return gone;
  for (int i = 0; i < n; i++) {
    char *name = action_name(a, i);
    bool usable = name && !any_of(name, kNoActions);
    g_free(name);
    if (usable) return do_action(a, i);
  }
  // A selectable item without an action is chosen through its container.
  AtspiAccessible *up = NULL;
  HVStatus s = parent_of(a, &up);
  if (s != HV_OK || !up) { g_clear_object(&up); return s == HV_OK ? (n ? do_action(a, 0) : HV_NONE) : s; }
  AtspiSelection *sel = atspi_accessible_get_selection_iface(up);
  g_object_unref(up);
  if (!sel) return n ? do_action(a, 0) : HV_NONE;
  GError *e = NULL;
  gint index = atspi_accessible_get_index_in_parent(a, &e);
  gboolean done = (s = take(&e)) == HV_OK && atspi_selection_select_child(sel, index, &e);
  g_object_unref(sel);
  if (s == HV_OK) s = take(&e);
  return s == HV_OK && !done ? HV_NONE : s;
}

static bool wait_for_text(AtspiAccessible *a, const char *want) {
  for (int waited = 0; waited <= timeout_ms; waited += 10) {
    char *now = NULL;
    bool done = text_of(a, &now) == HV_OK && !g_strcmp0(now, want);
    g_free(now);
    if (done) return true;
    g_usleep(10000);
  }
  return false;
}

// Chromium's fields have no EditableText: select their text and type over it, only when the field has the keyboard.
static HVStatus type_over(AtspiAccessible *a, const char *value) {
  AtspiComponent *c = atspi_accessible_get_component_iface(a);
  AtspiText *t = atspi_accessible_get_text_iface(a);
  HVStatus s = c && t ? HV_OK : HV_NONE;
  GError *e = NULL;
  if (s == HV_OK && !atspi_component_grab_focus(c, &e)) s = e ? take(&e) : HV_NONE;
  for (int waited = 0; s == HV_OK && !has_state(a, ATSPI_STATE_FOCUSED); waited += 10) {
    if (waited > timeout_ms) s = HV_NONE;
    else g_usleep(10000);
  }
  if (s == HV_OK && x_ready()) {
    int n = 0;
    uint32_t *active = x_property(xroot, atom_active, &n);
    if (!n || x_pid(active[0]) != pid_of(a)) s = HV_NONE;  // the keys would go to another window
    free(active);
  }
  gint count = s == HV_OK ? atspi_text_get_character_count(t, &e) : 0;
  if (s == HV_OK) s = take(&e);
  if (s == HV_OK && count > 0) {
    gint selections = atspi_text_get_n_selections(t, &e);
    if ((s = take(&e)) == HV_OK) {
      if (selections > 0) atspi_text_set_selection(t, 0, 0, count, &e);
      else atspi_text_add_selection(t, 0, count, &e);
      s = take(&e);
    }
  }
  if (s == HV_OK) {
    if (*value) atspi_generate_keyboard_event(0, value, ATSPI_KEY_STRING, &e);
    else if (count > 0) atspi_generate_keyboard_event(0xFF08, NULL, ATSPI_KEY_SYM, &e);  // BackSpace
    s = take(&e);
  }
  if (s == HV_OK && !wait_for_text(a, value)) s = HV_UNREADABLE;
  g_clear_object(&c);
  g_clear_object(&t);
  return s;
}

static HVStatus set_value(AtspiAccessible *a, const char *value) {
  AtspiRole role;
  HVStatus s = check_secret(a, &role);
  if (s != HV_OK) return s;
  AtspiStateSet *st;
  if ((s = states_of(a, &st)) != HV_OK) return s;
  bool editable = atspi_state_set_contains(st, ATSPI_STATE_EDITABLE);
  g_object_unref(st);
  AtspiValue *v = atspi_accessible_get_value_iface(a);
  if (v && !is_text_field(role)) {
    char *end = NULL;
    double number = g_ascii_strtod(value, &end);
    GError *e = NULL;
    gboolean done = end && end != value && !*end && atspi_value_set_current_value(v, number, &e);
    g_object_unref(v);
    s = take(&e);
    return s == HV_OK && !done ? HV_NONE : s;
  }
  g_clear_object(&v);
  if (!editable) return HV_NONE;
  AtspiEditableText *edit = atspi_accessible_get_editable_text_iface(a);
  if (edit) {
    GError *e = NULL;
    gboolean done = atspi_editable_text_set_text_contents(edit, value, &e);
    g_object_unref(edit);
    if ((s = take(&e)) != HV_OK) return s;
    if (done && wait_for_text(a, value)) return HV_OK;
  }
  return type_over(a, value);
}

// The selection as character offsets; a caret is an empty selection.
static HVStatus selection_chars(AtspiText *t, gint *start, gint *end) {
  GError *e = NULL;
  gint n = atspi_text_get_n_selections(t, &e);
  HVStatus s = take(&e);
  if (s != HV_OK) return s;
  if (n > 1) return HV_NONE;
  if (n == 1) {
    AtspiRange *r = atspi_text_get_selection(t, 0, &e);
    if (r) { *start = r->start_offset; *end = r->end_offset; }
    g_free(r);
    return take(&e);
  }
  gint caret = atspi_text_get_caret_offset(t, &e);
  if ((s = take(&e)) != HV_OK) return s;
  if (caret < 0) return HV_NONE;
  *start = *end = caret;
  return HV_OK;
}

static HVStatus selection(AtspiAccessible *a, int32_t *start, int32_t *length, char **chosen) {
  AtspiRole role;
  HVStatus s = check_secret(a, &role);
  if (s != HV_OK) return s;
  AtspiText *t = atspi_accessible_get_text_iface(a);
  if (!t) return HV_NONE;
  char *text = NULL;
  gint from = 0, to = 0;
  if ((s = text_of(a, &text)) == HV_OK) s = selection_chars(t, &from, &to);
  if (s == HV_OK) {
    glong n = g_utf8_strlen(text, -1);
    from = CLAMP(from, 0, n); to = CLAMP(to, from, n);
    int32_t a16 = units_before(text, from), b16 = units_before(text, to);
    if (start) { *start = a16; *length = b16 - a16; }
    if (chosen) {
      const char *p = g_utf8_offset_to_pointer(text, from);
      *chosen = g_strndup(p, (gsize)(g_utf8_offset_to_pointer(text, to) - p));
    }
  }
  g_free(text);
  g_object_unref(t);
  return s;
}

static HVStatus select_range(AtspiAccessible *a, int32_t start, int32_t length) {
  AtspiText *t = atspi_accessible_get_text_iface(a);
  if (!t) return HV_NONE;
  char *text = NULL;
  HVStatus s = text_of(a, &text);
  GError *e = NULL;
  if (s == HV_OK) {
    glong from = chars_before(text, start), to = chars_before(text, start + length);
    gint n = atspi_text_get_n_selections(t, &e);
    gboolean done = FALSE;
    if ((s = take(&e)) == HV_OK) {
      if (from == to) {
        if (n > 0) {
          atspi_text_remove_selection(t, 0, &e);
          g_clear_error(&e);
        }
        done = atspi_text_set_caret_offset(t, (gint)from, &e);
      } else if (n > 0) done = atspi_text_set_selection(t, 0, (gint)from, (gint)to, &e);
      else done = atspi_text_add_selection(t, (gint)from, (gint)to, &e);
      s = take(&e);
      if (s == HV_OK && !done) s = HV_NONE;
    }
    // Chromium moves the selection asynchronously: answer once it reads back.
    for (int waited = 0; s == HV_OK; waited += 10) {
      gint a0 = -1, b0 = -1;
      if (selection_chars(t, &a0, &b0) == HV_OK && a0 == from && b0 == to) break;
      if (waited > timeout_ms) s = HV_UNREADABLE;
      else g_usleep(10000);
    }
  }
  g_free(text);
  g_object_unref(t);
  return s;
}

static HVStatus toggle_state(AtspiAccessible *a, int32_t *out) {
  AtspiRole role;
  HVStatus s = role_of(a, &role);
  AtspiStateSet *st;
  if (s != HV_OK || (s = states_of(a, &st)) != HV_OK) return s;
  if (toggles(role, st)) *out = atspi_state_set_contains(st, ATSPI_STATE_INDETERMINATE) ? 2 : atspi_state_set_contains(st, ATSPI_STATE_CHECKED) ? 1 : 0;
  else if (selectable(role, st)) *out = atspi_state_set_contains(st, ATSPI_STATE_SELECTED) || atspi_state_set_contains(st, ATSPI_STATE_CHECKED) ? 1 : 0;
  else s = HV_NONE;
  g_object_unref(st);
  return s;
}

// MARK: public

#define LOCKED g_autoptr(GRecMutexLocker) held = g_rec_mutex_locker_new(&lock); (void)held

static void start_once(void) {
  // libatspi reports a missing bus with a warning and a non-zero, non-one result.
  int r = atspi_init();
  if (r != 0 && r != 1) return;
  // Nobody iterates this context: libatspi's signals are only handled inside our own calls, under the lock.
  atspi_set_main_context(g_main_context_new());
  atspi_set_timeout(timeout_ms, timeout_ms);
  pids = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
  frames = g_hash_table_new_full(NULL, NULL, NULL, forget);
  ready = true;
}

bool hv_ax_start(void) {
  static gsize once;
  if (g_once_init_enter(&once)) {
    start_once();
    g_once_init_leave(&once, 1);
  }
  return ready;
}

void hv_ax_timeout(uint32_t milliseconds) {
  if (!hv_ax_start()) return;
  LOCKED;
  timeout_ms = (int)MIN(milliseconds, (uint32_t)G_MAXINT);
  atspi_set_timeout(timeout_ms, timeout_ms);
}

void hv_ax_retain(HVElement *h) { atomic_fetch_add_explicit(&h->refs, 1, memory_order_relaxed); }

void hv_ax_release(HVElement *h) {
  if (atomic_fetch_sub_explicit(&h->refs, 1, memory_order_acq_rel) != 1) return;
  {
    LOCKED;
    g_object_unref(h->a);
  }
  free(h);
}

bool hv_ax_same(HVElement *a, HVElement *b) {
  if (a == b) return true;
  LOCKED;
  return same(a->a, b->a);
}

HVStatus hv_ax_at(double x, double y, HVElement **out) {
  *out = NULL;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  AtspiAccessible *frame = NULL, *found = NULL;
  HVStatus s = frame_at(x, y, &frame);
  if (s == HV_OK) s = hit(frame, x, y, &found);
  g_clear_object(&frame);
  return s == HV_OK ? give(found, out) : s;
}

HVStatus hv_ax_window(int64_t hwnd, HVElement **out) {
  *out = NULL;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  if (!x_ready()) return HV_UNREADABLE;
  AtspiAccessible *frame = NULL;
  HVStatus s = frame_of_window((xcb_window_t)hwnd, &frame);
  return s == HV_OK ? give(frame, out) : s;
}

HVStatus hv_ax_focused(HVElement **out) {
  *out = NULL;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  AtspiAccessible *frame = NULL;
  HVStatus s = active_frame(&frame);
  if (s != HV_OK) return s;
  AtspiCollection *all = atspi_accessible_get_collection_iface(frame);
  if (!all) return give(frame, out);
  AtspiStateType wanted[] = {ATSPI_STATE_FOCUSED};
  GArray *states = g_array_new(FALSE, FALSE, sizeof(AtspiStateType));
  g_array_append_vals(states, wanted, 1);
  AtspiStateSet *set = atspi_state_set_new(states);
  AtspiMatchRule *rule = atspi_match_rule_new(set, ATSPI_Collection_MATCH_ALL, NULL, ATSPI_Collection_MATCH_ALL, NULL,
                                              ATSPI_Collection_MATCH_ALL, NULL, ATSPI_Collection_MATCH_ALL, FALSE);
  GError *e = NULL;
  GArray *found = atspi_collection_get_matches(all, rule, ATSPI_Collection_SORT_ORDER_CANONICAL, 0, TRUE, &e);
  s = take(&e);
  // Chromium leaves FOCUSED on the document around a focused field: the deepest, last in tree order, has the keys.
  AtspiAccessible *last = found && found->len ? g_object_ref(g_array_index(found, AtspiAccessible *, found->len - 1)) : NULL;
  for (guint i = 0; found && i < found->len; i++) g_object_unref(g_array_index(found, AtspiAccessible *, i));
  if (found) g_array_free(found, TRUE);
  g_object_unref(rule); g_object_unref(set); g_array_free(states, TRUE); g_object_unref(all);
  if (s != HV_OK) { g_clear_object(&last); g_object_unref(frame); return s; }
  if (last) { g_object_unref(frame); return give(last, out); }
  return give(frame, out);
}

HVStatus hv_ax_parent(HVElement *h, HVElement **out) {
  *out = NULL;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  AtspiRole role;
  HVStatus s = role_of(h->a, &role);
  if (s != HV_OK) return s;
  if (role == ATSPI_ROLE_APPLICATION) return HV_NONE;  // the desktop above apps is not an element
  AtspiAccessible *up = NULL;
  s = parent_of(h->a, &up);
  if (s != HV_OK) { g_clear_object(&up); return s; }
  return give(up, out);
}

HVStatus hv_ax_children(HVElement *h, HVElement ***out, int32_t *count) {
  *out = NULL;
  *count = 0;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  int n = 0;
  HVStatus s = child_count(h->a, &n);
  if (s != HV_OK) return s;
  n = MIN(n, kMaxChildren);
  HVElement **list = malloc(((size_t)n + 1) * sizeof *list);
  if (!list) abort();
  int got = 0;
  for (int i = 0; i < n && s == HV_OK; i++) {
    AtspiAccessible *c = NULL;
    if ((s = child_at(h->a, i, &c)) == HV_OK && c) list[got++] = wrap(c);
  }
  if (s != HV_OK || !got) {
    // A list cut short must not pass for a whole one.
    for (int i = 0; i < got; i++) { g_object_unref(list[i]->a); free(list[i]); }
    free(list);
    return s != HV_OK ? s : HV_NONE;
  }
  *out = list;
  *count = got;
  return HV_OK;
}

HVStatus hv_ax_info(HVElement *h, HVInfo *out) {
  memset(out, 0, sizeof *out);
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  return read_info(h->a, out);
}

void hv_info_free(HVInfo *i) {
  free(i->name); free(i->help); free(i->automation_id); free(i->class_name); free(i->aria_role); free(i->aria_properties);
  memset(i, 0, sizeof *i);
}

void hv_free(void *p) { free(p); }

HVStatus hv_ax_value(HVElement *h, uint16_t **out) {
  *out = NULL;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  char *value = NULL;
  HVStatus s = read_value(h->a, &value);
  if (s == HV_OK) *out = utf16(value);
  g_free(value);
  return s;
}

HVStatus hv_ax_set_value(HVElement *h, const uint16_t *text) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  char *value = g_utf16_to_utf8((const gunichar2 *)text, -1, NULL, NULL, NULL);
  if (!value) return HV_NONE;
  HVStatus s;
  {
    LOCKED;
    s = set_value(h->a, value);
  }
  g_free(value);
  return s;
}

HVStatus hv_ax_toggle_state(HVElement *h, int32_t *out) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  return toggle_state(h->a, out);
}

HVStatus hv_ax_range(HVElement *h, double *value, double *min, double *max) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  AtspiValue *v = atspi_accessible_get_value_iface(h->a);
  if (!v) {
    AtspiRole role;
    HVStatus s = role_of(h->a, &role);  // tells a closed element from one without a range
    return s == HV_OK ? HV_NONE : s;
  }
  GError *e = NULL;
  double now = atspi_value_get_current_value(v, &e);
  HVStatus s = take(&e);
  double low = s == HV_OK ? atspi_value_get_minimum_value(v, &e) : 0;
  if (s == HV_OK) s = take(&e);
  double high = s == HV_OK ? atspi_value_get_maximum_value(v, &e) : 0;
  if (s == HV_OK) s = take(&e);
  g_object_unref(v);
  if (s == HV_OK) { *value = now; *min = low; *max = high; }
  return s;
}

HVStatus hv_ax_selection(HVElement *h, int32_t *start, int32_t *length) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  return selection(h->a, start, length, NULL);
}

HVStatus hv_ax_select(HVElement *h, int32_t start, int32_t length) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  if (start < 0 || length < 0) return HV_NONE;
  LOCKED;
  return select_range(h->a, start, length);
}

HVStatus hv_ax_selected_text(HVElement *h, uint16_t **out) {
  *out = NULL;
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  char *chosen = NULL;
  HVStatus s = selection(h->a, NULL, NULL, &chosen);
  if (s == HV_OK) *out = utf16(chosen);
  g_free(chosen);
  return s;
}

HVStatus hv_ax_press(HVElement *h) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  return press(h->a);
}

HVStatus hv_ax_focus(HVElement *h) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  AtspiStateSet *st;
  HVStatus s = states_of(h->a, &st);
  if (s != HV_OK) return s;
  bool focusable = atspi_state_set_contains(st, ATSPI_STATE_FOCUSABLE);
  g_object_unref(st);
  AtspiComponent *c = atspi_accessible_get_component_iface(h->a);
  if (!c || !focusable) { g_clear_object(&c); return HV_NONE; }
  GError *e = NULL;
  gboolean done = atspi_component_grab_focus(c, &e);
  g_object_unref(c);
  if ((s = take(&e)) != HV_OK || !done) return s == HV_OK ? HV_NONE : s;
  // The focus moves asynchronously: answer once it has.
  for (int waited = 0; !has_state(h->a, ATSPI_STATE_FOCUSED); waited += 10) {
    if (waited > timeout_ms) return HV_UNREADABLE;
    g_usleep(10000);
  }
  return HV_OK;
}

HVStatus hv_ax_scroll_to(HVElement *h) {
  if (!hv_ax_start()) return HV_UNREADABLE;
  LOCKED;
  AtspiComponent *c = atspi_accessible_get_component_iface(h->a);
  if (!c) return HV_NONE;
  GError *e = NULL;
  gboolean done = atspi_component_scroll_to(c, ATSPI_SCROLL_ANYWHERE, &e);
  g_object_unref(c);
  HVStatus s = take(&e);
  return s == HV_OK && !done ? HV_NONE : s;
}
