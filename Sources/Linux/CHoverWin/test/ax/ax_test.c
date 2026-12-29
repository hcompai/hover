// Checks ax_atspi.c against page.html in Chromium (see run-tests.sh).
//   ax_test <centres file>   the full test, with Chromium showing the page
//   ax_test --no-bus         run without any accessibility bus: every call must be HV_UNREADABLE
#define _DEFAULT_SOURCE
#include "../../include/ax.h"
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum { kMaxIds = 64 };

static struct { char id[32]; double x, y; } centres[kMaxIds];
static int ncentres, failures;

#define CHECK(cond, ...)                                      \
  do {                                                        \
    if (cond) break;                                          \
    failures++;                                               \
    fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);      \
    fprintf(stderr, __VA_ARGS__);                             \
    fputc('\n', stderr);                                      \
  } while (0)

static double now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static void sleep_ms(int ms) { usleep((useconds_t)ms * 1000); }

static void load(const char *path) {
  FILE *f = fopen(path, "r");
  if (!f) { perror(path); exit(2); }
  while (ncentres < kMaxIds && fscanf(f, "%31s %lf %lf", centres[ncentres].id, &centres[ncentres].x, &centres[ncentres].y) == 3) ncentres++;
  fclose(f);
}

static void centre(const char *id, double *x, double *y) {
  for (int i = 0; i < ncentres; i++)
    if (!strcmp(centres[i].id, id)) { *x = centres[i].x; *y = centres[i].y; return; }
  fprintf(stderr, "no centre for %s\n", id);
  exit(2);
}

// UTF-16 to a malloc'd ASCII/Latin-1 approximation, for comparisons and messages.
static char *narrow(const uint16_t *s) {
  size_t n = 0;
  while (s && s[n]) n++;
  char *out = malloc(n * 3 + 1), *p = out;
  for (size_t i = 0; i < n; i++) {
    uint16_t c = s[i];
    if (c < 0x80) *p++ = (char)c;
    else if (c < 0x800) { *p++ = (char)(0xC0 | c >> 6); *p++ = (char)(0x80 | (c & 0x3F)); }
    else { *p++ = (char)(0xE0 | c >> 12); *p++ = (char)(0x80 | ((c >> 6) & 0x3F)); *p++ = (char)(0x80 | (c & 0x3F)); }
  }
  *p = 0;
  return out;
}

static uint16_t *wide(const char *s) {
  size_t n = strlen(s);
  uint16_t *out = calloc(n + 1, sizeof *out);
  size_t k = 0;
  for (const unsigned char *p = (const unsigned char *)s; *p;) {
    if (*p < 0x80) out[k++] = *p++;
    else if ((*p & 0xE0) == 0xC0) { out[k++] = (uint16_t)((p[0] & 0x1F) << 6 | (p[1] & 0x3F)); p += 2; }
    else { out[k++] = (uint16_t)((p[0] & 0x0F) << 12 | (p[1] & 0x3F) << 6 | (p[2] & 0x3F)); p += 3; }
  }
  return out;
}

typedef struct {
  HVInfo i;
  char *name, *help, *id, *cls, *aria, *props;
} Info;

static HVStatus info(HVElement *e, Info *out) {
  memset(out, 0, sizeof *out);
  HVStatus s = hv_ax_info(e, &out->i);
  if (s != HV_OK) return s;
  out->name = narrow(out->i.name); out->help = narrow(out->i.help); out->id = narrow(out->i.automation_id);
  out->cls = narrow(out->i.class_name); out->aria = narrow(out->i.aria_role); out->props = narrow(out->i.aria_properties);
  HVInfo strings = out->i;
  hv_info_free(&strings);
  out->i.name = out->i.help = out->i.automation_id = out->i.class_name = out->i.aria_role = out->i.aria_properties = NULL;
  return s;
}

static void info_free(Info *i) { free(i->name); free(i->help); free(i->id); free(i->cls); free(i->aria); free(i->props); }

static HVElement *at(const char *id) {
  double x, y;
  centre(id, &x, &y);
  HVElement *e = NULL;
  HVStatus s = hv_ax_at(x, y, &e);
  CHECK(s == HV_OK && e, "hv_ax_at(%s) = %d", id, s);
  return e;
}

static char *value(HVElement *e, HVStatus *status) {
  uint16_t *v = NULL;
  *status = hv_ax_value(e, &v);
  char *out = v ? narrow(v) : NULL;
  hv_free(v);
  return out;
}

// Polls until `toggle_state` gives `want` or a second passes.
static int32_t wait_toggle(HVElement *e, int32_t want) {
  int32_t state = -1;
  for (int i = 0; i < 100; i++) {
    if (hv_ax_toggle_state(e, &state) == HV_OK && state == want) break;
    sleep_ms(10);
  }
  return state;
}

static void expect(const char *id, int32_t type, const char *name, uint32_t patterns) {
  HVElement *e = at(id);
  if (!e) return;
  Info i;
  HVStatus s = info(e, &i);
  CHECK(s == HV_OK, "info(%s) = %d", id, s);
  if (s == HV_OK) {
    CHECK(i.i.type == type, "%s: type %d, want %d (name '%s')", id, i.i.type, type, i.name);
    CHECK(!strcmp(i.name, name), "%s: name '%s', want '%s'", id, i.name, name);
    CHECK((i.i.patterns & patterns) == patterns, "%s: patterns %#x lack %#x", id, i.i.patterns, patterns);
    CHECK(i.i.width > 0 && i.i.height > 0 && i.i.pid > 0 && i.i.enabled && !i.i.offscreen, "%s: frame/pid/enabled/offscreen", id);
    printf("  %-8s type %d name '%s' patterns %#x id '%s' class '%s' aria '%s' props '%s' help '%s'\n", id, i.i.type, i.name,
           i.i.patterns, i.id, i.cls, i.aria, i.props, i.help);
  }
  info_free(&i);
  hv_ax_release(e);
}

static void test_elements(void) {
  puts("elements under known points");
  expect("ok", 50000, "OK", HV_INVOKE | HV_SCROLL_ITEM);
  expect("link", 50020, "A link", 0);  // the text inside the link, as UIA gives it
  expect("name", 50004, "Name", HV_VALUE | HV_TEXT);
  expect("secret", 50004, "Password", HV_VALUE);
  expect("agree", 50002, "I agree", HV_TOGGLE);
  expect("fruit", 50003, "Fruit", HV_EXPAND | HV_VALUE | HV_VALUE_READONLY);
  expect("volume", 50015, "Volume", HV_RANGE);
  expect("notes", 50004, "Notes", HV_VALUE | HV_TEXT);
  expect("tab1", 50019, "First", HV_SELECT);
  expect("tab2", 50019, "Second", HV_SELECT);
  expect("inner", 50000, "Inner button", HV_INVOKE);

  HVElement *e = at("ok");
  Info i;
  if (e && info(e, &i) == HV_OK) {
    CHECK(!strcmp(i.id, "ok") && !strcmp(i.cls, "primary big") && !strcmp(i.help, "Confirms the form"), "ok: id/class/help");
    info_free(&i);
  }
  if (e) hv_ax_release(e);
  if ((e = at("link"))) {
    HVElement *up = NULL;
    CHECK(hv_ax_parent(e, &up) == HV_OK && info(up, &i) == HV_OK && i.i.type == 50005 && !strcmp(i.id, "link"), "link: parent is the link");
    info_free(&i);
    if (up) hv_ax_release(up);
    hv_ax_release(e);
  }
  if ((e = at("name"))) {
    CHECK(info(e, &i) == HV_OK && !strcmp(i.help, "Your name") && !(i.i.patterns & HV_VALUE_READONLY), "name: placeholder, writable");
    info_free(&i);
    HVStatus s;
    char *v = value(e, &s);
    CHECK(s == HV_OK && v && !strcmp(v, "Ada"), "name: value '%s' (%d)", v ? v : "", s);
    free(v);
    hv_ax_release(e);
  }
  if ((e = at("secret"))) {
    CHECK(info(e, &i) == HV_OK && i.i.password, "secret: password");
    info_free(&i);
    HVStatus s;
    char *v = value(e, &s);
    CHECK(s == HV_NONE && !v, "secret: its value must not be read (%d)", s);
    free(v);
    int32_t a, b;
    CHECK(hv_ax_selection(e, &a, &b) == HV_NONE, "secret: selection refused");
    uint16_t *w = wide("x");
    CHECK(hv_ax_set_value(e, w) == HV_NONE, "secret: set value refused");
    free(w);
    hv_ax_release(e);
  }
  if ((e = at("fruit"))) {
    HVStatus s;
    char *v = value(e, &s);
    CHECK(s == HV_OK && v && !strcmp(v, "Banana"), "fruit: value '%s' (%d)", v ? v : "", s);
    free(v);
    hv_ax_release(e);
  }
  if ((e = at("volume"))) {
    double v = 0, lo = 0, hi = 0;
    CHECK(hv_ax_range(e, &v, &lo, &hi) == HV_OK && v == 3 && lo == 0 && hi == 10, "volume: range %g in [%g, %g]", v, lo, hi);
    hv_ax_release(e);
  }
  if ((e = at("notes"))) {
    CHECK(info(e, &i) == HV_OK && strstr(i.props, "multiline=true"), "notes: multiline");
    info_free(&i);
    HVStatus s;
    char *v = value(e, &s);
    CHECK(s == HV_OK && v && !strcmp(v, "line one\nline two"), "notes: value");
    free(v);
    hv_ax_release(e);
  }
  if ((e = at("tab1"))) {
    int32_t t = -1;
    CHECK(hv_ax_toggle_state(e, &t) == HV_OK && t == 1, "tab1: selected (%d)", t);
    hv_ax_release(e);
  }
  // The page, under a blank point: a document whose value is its address.
  HVElement *page = NULL;
  CHECK(hv_ax_at(1500, 900, &page) == HV_OK, "blank point");
  if (page) {
    HVStatus s;
    CHECK(info(page, &i) == HV_OK && i.i.type == 50030 && !strcmp(i.aria, "document"), "page: document (%d)", i.i.type);
    info_free(&i);
    char *v = value(page, &s);
    CHECK(s == HV_OK && v && !strncmp(v, "file://", 7) && strstr(v, "page.html"), "page: address '%s'", v ? v : "");
    free(v);
    hv_ax_release(page);
  }
}

static void test_tree(void) {
  puts("tree, windows");
  HVElement *e = at("ok");
  if (!e) return;
  HVElement *window = NULL;
  Info i;
  for (int k = 0; k < 64 && e; k++) {
    if (info(e, &i) != HV_OK) break;
    bool top = i.i.type == 50032 && i.i.hwnd != 0;
    int64_t hwnd = i.i.hwnd;
    info_free(&i);
    if (top) {
      window = e;
      HVElement *again = NULL;
      CHECK(hv_ax_window(hwnd, &again) == HV_OK && hv_ax_same(again, window), "hv_ax_window(%#lx) gives the same frame", (long)hwnd);
      if (again) hv_ax_release(again);
      break;
    }
    HVElement *up = NULL;
    HVStatus s = hv_ax_parent(e, &up);
    hv_ax_release(e);
    e = s == HV_OK ? up : NULL;
  }
  CHECK(window != NULL, "a window with an X id above the button");
  if (!window) return;
  HVElement **kids = NULL;
  int32_t n = 0;
  CHECK(hv_ax_children(window, &kids, &n) == HV_OK && n > 0, "window children");
  for (int k = 0; k < n; k++) hv_ax_release(kids[k]);
  hv_free(kids);
  hv_ax_release(window);
  CHECK(hv_ax_window(0x7ffffff0, &window) == HV_GONE, "a window that does not exist is gone");
}

static void click(const char *id) {
  double x, y;
  centre(id, &x, &y);
  char cmd[128];
  snprintf(cmd, sizeof cmd, "xdotool mousemove %d %d click 1", (int)x, (int)y);
  CHECK(system(cmd) == 0, "%s", cmd);
}

static bool focused_is(const char *id) {
  HVElement *want = at(id), *got = NULL;
  bool ok = false;
  for (int k = 0; k < 100 && !ok; k++) {
    if (hv_ax_focused(&got) == HV_OK) {
      ok = hv_ax_same(got, want);
      hv_ax_release(got);
    }
    if (!ok) sleep_ms(10);
  }
  if (want) hv_ax_release(want);
  return ok;
}

static void test_focus(void) {
  puts("focus");
  click("name");
  CHECK(focused_is("name"), "focus follows a click on the name field");
  click("notes");
  CHECK(focused_is("notes"), "focus follows a click on the notes");
  HVElement *e = at("ok");
  CHECK(e && hv_ax_focus(e) == HV_OK && focused_is("ok"), "hv_ax_focus moves the focus");
  if (e) hv_ax_release(e);
  if ((e = at("name"))) {
    Info i;
    CHECK(hv_ax_focus(e) == HV_OK && info(e, &i) == HV_OK && i.i.focused, "focused flag");
    info_free(&i);
    hv_ax_release(e);
  }
}

static void test_actions(void) {
  puts("actions");
  HVElement *e = at("agree");
  if (e) {
    CHECK(wait_toggle(e, 0) == 0, "agree starts off");
    CHECK(hv_ax_press(e) == HV_OK && wait_toggle(e, 1) == 1, "press checks it");
    CHECK(hv_ax_press(e) == HV_OK && wait_toggle(e, 0) == 0, "press unchecks it");
    hv_ax_release(e);
  }
  if ((e = at("tab2"))) {
    CHECK(hv_ax_press(e) == HV_OK && wait_toggle(e, 1) == 1, "pressing the second tab selects it");
    hv_ax_release(e);
  }
  if ((e = at("tab1"))) {
    CHECK(wait_toggle(e, 0) == 0, "the first tab is no longer selected");
    hv_ax_release(e);
  }
  if ((e = at("name"))) {
    const char *text = "Grace Hopper \xc3\xa9t\xc3\xa9";
    uint16_t *w = wide(text);
    HVStatus s = hv_ax_set_value(e, w);
    free(w);
    CHECK(s == HV_OK, "set value (%d)", s);
    char *v = value(e, &s);
    CHECK(s == HV_OK && v && !strcmp(v, text), "value after set '%s'", v ? v : "");
    free(v);
    CHECK(hv_ax_select(e, 6, 6) == HV_OK, "select");
    int32_t a = -1, b = -1;
    CHECK(hv_ax_selection(e, &a, &b) == HV_OK && a == 6 && b == 6, "selection %d+%d", a, b);
    uint16_t *sel = NULL;
    CHECK(hv_ax_selected_text(e, &sel) == HV_OK && sel, "selected text");
    char *n = sel ? narrow(sel) : NULL;
    CHECK(n && !strcmp(n, "Hopper"), "selected '%s'", n ? n : "");
    free(n);
    hv_free(sel);
    w = wide("");
    CHECK(hv_ax_set_value(e, w) == HV_OK, "clear value");
    free(w);
    v = value(e, &s);
    CHECK(s == HV_OK && v && !*v, "empty after clear '%s'", v ? v : "");
    free(v);
    hv_ax_release(e);
  }
  if ((e = at("fruit"))) {
    uint16_t *w = wide("Cherry");
    CHECK(hv_ax_set_value(e, w) == HV_NONE, "a select's value is read-only");
    free(w);
    hv_ax_release(e);
  }
  if ((e = at("volume"))) {
    uint16_t *w = wide("7");
    double v = 0, lo, hi;
    CHECK(hv_ax_set_value(e, w) == HV_OK, "set a slider");
    for (int k = 0; k < 100 && v != 7; k++) { hv_ax_range(e, &v, &lo, &hi); sleep_ms(10); }
    CHECK(v == 7, "slider now %g", v);
    free(w);
    hv_ax_release(e);
  }
  if ((e = at("ok"))) {
    CHECK(hv_ax_scroll_to(e) == HV_OK, "scroll into view");
    hv_ax_release(e);
  }
}

static void test_gone(void) {
  puts("gone");
  HVElement *doomed = at("doomed"), *remover = at("remover");
  if (!doomed || !remover) return;
  Info i;
  CHECK(info(doomed, &i) == HV_OK && !strcmp(i.name, "Doomed"), "doomed before");
  info_free(&i);
  CHECK(hv_ax_press(remover) == HV_OK, "press remove");
  HVStatus s = HV_OK;
  for (int k = 0; k < 100 && s == HV_OK; k++) {
    s = info(doomed, &i);
    if (s == HV_OK) info_free(&i);
    sleep_ms(10);
  }
  CHECK(s == HV_GONE, "removed element is gone (%d)", s);
  CHECK(hv_ax_press(doomed) == HV_GONE, "pressing it says gone");
  HVElement *p = NULL;
  CHECK(hv_ax_parent(doomed, &p) == HV_GONE || hv_ax_parent(doomed, &p) == HV_NONE, "its parent");
  hv_ax_release(doomed);
  hv_ax_release(remover);
}

// Chromium stopped: every call must give up as unreadable within the timeout.
static void test_hung(void) {
  puts("hung application");
  HVElement *e = at("ok");
  Info i;
  if (!e || info(e, &i) != HV_OK) return;
  pid_t pid = i.i.pid;
  info_free(&i);
  CHECK(pid > 1, "pid %d", pid);
  if (pid <= 1) return;
  hv_ax_timeout(300);
  kill(pid, SIGSTOP);
  double t0 = now_ms();
  HVStatus s = info(e, &i);
  double took = now_ms() - t0;
  if (s == HV_OK) info_free(&i);
  kill(pid, SIGCONT);
  CHECK(s == HV_UNREADABLE, "info of a stopped app is unreadable (%d)", s);
  CHECK(took < 1500, "and gives up in time (%.0f ms)", took);
  printf("  gave up after %.0f ms\n", took);
  hv_ax_timeout(1000);
  for (int k = 0; k < 200 && info(e, &i) != HV_OK; k++) sleep_ms(10);
  info_free(&i);
  hv_ax_release(e);
}

static int by_value(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return (x > y) - (x < y); }

static void test_latency(void) {
  puts("latency");
  const char *ids[] = {"ok", "link", "name", "agree", "fruit", "volume", "notes", "tab1", "tab2", "inner"};
  enum { N = 300 };
  static double at_ms[N], info_ms[N], both_ms[N], focus_ms[N];
  for (int k = 0; k < N; k++) {
    double x, y;
    centre(ids[k % 10], &x, &y);
    HVElement *e = NULL;
    Info i;
    double t0 = now_ms();
    HVStatus s = hv_ax_at(x, y, &e);
    double t1 = now_ms();
    if (s == HV_OK) s = hv_ax_info(e, &i.i);
    double t2 = now_ms();
    CHECK(s == HV_OK, "latency run %d", k);
    if (s == HV_OK) hv_info_free(&i.i);
    if (e) hv_ax_release(e);
    at_ms[k] = t1 - t0; info_ms[k] = t2 - t1; both_ms[k] = t2 - t0;
    HVElement *f = NULL;
    t0 = now_ms();
    if (hv_ax_focused(&f) == HV_OK) hv_ax_release(f);
    focus_ms[k] = now_ms() - t0;
  }
  double *all[] = {at_ms, info_ms, both_ms, focus_ms};
  const char *names[] = {"hv_ax_at", "hv_ax_info", "at + info", "hv_ax_focused"};
  for (int k = 0; k < 4; k++) {
    qsort(all[k], N, sizeof(double), by_value);
    printf("  %-14s median %.2f ms  p95 %.2f ms  max %.2f ms\n", names[k], all[k][N / 2], all[k][N * 95 / 100], all[k][N - 1]);
  }
}

static int no_bus(void) {
  puts("no bus");
  double t0 = now_ms();
  bool started = hv_ax_start();
  HVElement *e = NULL;
  HVStatus s = hv_ax_at(100, 100, &e);
  HVStatus f = hv_ax_focused(&e);
  CHECK(!started, "hv_ax_start without a bus");
  CHECK(s == HV_UNREADABLE && f == HV_UNREADABLE && !e, "calls are unreadable (%d, %d)", s, f);
  printf("  answered in %.0f ms\n", now_ms() - t0);
  return failures ? 1 : 0;
}

int main(int argc, char **argv) {
  setvbuf(stdout, NULL, _IONBF, 0);
  if (argc == 2 && !strcmp(argv[1], "--no-bus")) return no_bus();
  if (argc != 2) { fprintf(stderr, "usage: ax_test <centres file> | --no-bus\n"); return 2; }
  load(argv[1]);
  if (!hv_ax_start()) { fprintf(stderr, "FAIL: hv_ax_start\n"); return 1; }
  test_elements();
  test_tree();
  test_focus();
  test_actions();
  test_latency();
  test_gone();
  test_hung();
  printf(failures ? "%d FAILED\n" : "all passed\n", failures);
  return failures ? 1 : 0;
}
