// desk.h on Linux. The clipboard is X11's CLIPBOARD selection: what Hover puts there is kept here and given by a thread of its own to
// whoever asks, under the X names of each Windows format; what others own is asked for on a second connection. XFixes says when the
// owner changes, which hv_clip_count counts. The benchmarks have no user: hv_watch_start gives a watch that never reports. No camera.
#define _GNU_SOURCE
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/extensions/Xfixes.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "include/desk.h"
#include "text.h"
#include "x.h"

// MARK: input and camera

struct hv_watch {
  hv_input_seen seen;
  void *context;
};

hv_watch *hv_watch_start(hv_input_seen seen, void *context) {
  hv_watch *w = malloc(sizeof *w);
  if (w) w->seen = seen, w->context = context;
  return w;
}
void hv_watch_stop(hv_watch *watch) { free(watch); }

int32_t hv_camera(double settle, uint8_t **pixels, int32_t *width, int32_t *height) {
  (void)settle;
  *pixels = NULL, *width = *height = 0;
  return 2;
}

// MARK: clipboard state

enum { MOST_ITEMS = 32, WAIT_MS = 1000 };

typedef struct {
  char *format;
  uint8_t *data;
  int32_t count;
} item;

enum { A_CLIPBOARD, A_TARGETS, A_TIMESTAMP, A_MULTIPLE, A_SAVE_TARGETS, A_INCR, A_UTF8, A_TEXT, A_PLAIN_UTF8, A_PLAIN, A_PNG, A_HTML, A_SECRET, A_PROPERTY, A_COUNT };
static const char *const atom_names[A_COUNT] = {
    "CLIPBOARD", "TARGETS",   "TIMESTAMP", "MULTIPLE",  "SAVE_TARGETS",           "INCR",         "UTF8_STRING",
    "TEXT",      "text/plain;charset=utf-8", "text/plain", "image/png", "text/html", "x-kde-passwordManagerHint", "HOVER_CLIPBOARD",
};

static pthread_once_t once = PTHREAD_ONCE_INIT;
// Guards what follows, and every call on `server`: Xlib loses track of its replies when one thread waits for events while another
// makes requests on the same connection.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static Display *server;  // the owner's connection
static int wake[2];      // tells the listening thread to look at what another call read into the queue
static Window owner;
static Atom atoms[A_COUNT];
static int fixes_event;
static item items[MOST_ITEMS];
static int item_count;
static bool owned;
static uint32_t changes = 1;

static pthread_mutex_t asking = PTHREAD_MUTEX_INITIALIZER;  // guards the asker's connection
static Display *asker;
static Window asker_window;

static void drop_items(void) {
  for (int i = 0; i < item_count; i++) free(items[i].format), free(items[i].data);
  item_count = 0;
}

static item *item_named(const char *format) {
  for (int i = 0; i < item_count; i++)
    if (strcmp(items[i].format, format) == 0) return &items[i];
  return NULL;
}

/// The Windows format an X target stands for, null for none; `text` when it is one of the text targets.
static const char *format_of(Atom target, bool *text) {
  *text = target == atoms[A_UTF8] || target == atoms[A_PLAIN_UTF8] || target == XA_STRING || target == atoms[A_TEXT] || target == atoms[A_PLAIN];
  if (*text) return "#13";
  if (target == atoms[A_PNG]) return "PNG";
  if (target == atoms[A_HTML]) return "HTML Format";
  if (target == atoms[A_SECRET]) return "ExcludeClipboardContentFromMonitorProcessing";
  return NULL;
}

/// The X target a Windows format is offered under first, None for those X has no use for (bitmaps, file lists).
static Atom target_of(Display *d, const char *format) {
  if (strcmp(format, "#13") == 0 || strcmp(format, "#1") == 0) return atoms[A_UTF8];
  if (strcmp(format, "PNG") == 0) return atoms[A_PNG];
  if (strcmp(format, "HTML Format") == 0) return atoms[A_HTML];
  if (strcmp(format, "ExcludeClipboardContentFromMonitorProcessing") == 0) return atoms[A_SECRET];
  if (format[0] == '#') return None;
  return XInternAtom(d, format, False);
}

/// The text of the clipboard as X wants it: UTF-8, lines ended by "\n", no final zero.
static char *text_of(void) {
  item *wide = item_named("#13"), *narrow = item_named("#1");
  char *utf8 = NULL;
  size_t n = 0;
  if (wide) utf8 = hvx_utf8_from_utf16((const uint16_t *)wide->data, wide->count / 2, &n);
  else if (narrow && (utf8 = malloc((size_t)narrow->count + 1))) memcpy(utf8, narrow->data, (size_t)narrow->count), n = (size_t)narrow->count;
  if (!utf8) return NULL;
  utf8[n] = 0;  // and the text ends at its first zero
  char *to = utf8;
  for (const char *from = utf8; *from; from++)
    if (!(from[0] == '\r' && from[1] == '\n')) *to++ = *from;
  *to = 0;
  return utf8;
}

/// The HTML that "HTML Format" holds, without the offsets Windows puts before it.
static char *html_of(const item *h) {
  char *all = strndup((const char *)h->data, (size_t)h->count);
  if (!all) return NULL;
  const char *start = strstr(all, "StartHTML:"), *end = strstr(all, "EndHTML:");
  long from = start ? strtol(start + 10, NULL, 10) : -1, to = end ? strtol(end + 8, NULL, 10) : -1;
  if (from < 0 || to <= from || to > (long)strlen(all)) return all;
  char *part = strndup(all + from, (size_t)(to - from));
  free(all);
  return part;
}

// MARK: serving

/// Under `lock`.
static void serve(XSelectionRequestEvent *r) {
  Atom property = r->property ? r->property : r->target;
  bool text;
  const char *format = format_of(r->target, &text);
  XSelectionEvent answer = {.type = SelectionNotify, .display = r->display, .requestor = r->requestor, .selection = r->selection,
                            .target = r->target, .property = property, .time = r->time};
  if (r->target == atoms[A_TARGETS]) {
    Atom offered[MOST_ITEMS + 8];
    int n = 0;
    offered[n++] = atoms[A_TARGETS];
    for (int i = 0; i < item_count; i++) {
      Atom t = target_of(server, items[i].format);
      if (t == atoms[A_UTF8]) {
        offered[n++] = atoms[A_UTF8], offered[n++] = atoms[A_PLAIN_UTF8], offered[n++] = XA_STRING, offered[n++] = atoms[A_TEXT];
        offered[n++] = atoms[A_PLAIN];
      } else if (t != None) {
        offered[n++] = t;
      }
    }
    XChangeProperty(server, r->requestor, property, XA_ATOM, 32, PropModeReplace, (unsigned char *)offered, n);
  } else {
    char *bytes = NULL;
    size_t n = 0;
    item *it = NULL;
    if (text) {
      bytes = text_of();
      n = bytes ? strlen(bytes) : 0;
    } else if (format && strcmp(format, "HTML Format") == 0 && (it = item_named(format))) {
      bytes = html_of(it);
      n = bytes ? strlen(bytes) : 0;
    } else {
      char *name = format ? NULL : XGetAtomName(server, r->target);
      if ((it = item_named(format ? format : name ? name : "")) && (bytes = malloc((size_t)it->count + 1))) memcpy(bytes, it->data, (size_t)it->count), n = (size_t)it->count;
      if (name) XFree(name);
    }
    // Larger than one request can carry: refused (no INCR when giving).
    long most = XExtendedMaxRequestSize(server) ? XExtendedMaxRequestSize(server) : XMaxRequestSize(server);
    if (!bytes || n + 1024 > (size_t)most * 4) answer.property = None;
    else XChangeProperty(server, r->requestor, property, r->target == XA_STRING ? XA_STRING : r->target == atoms[A_TEXT] ? atoms[A_UTF8] : r->target, 8,
                         PropModeReplace, (unsigned char *)bytes, (int)n);
    free(bytes);
  }
  XSendEvent(server, r->requestor, False, 0, (XEvent *)&answer);
  XSync(server, False);
  hvx_errors();  // a requestor that is gone already
}

static void heard(XEvent *e) {
  if (e->type == SelectionRequest) {
    serve(&e->xselectionrequest);
  } else if (e->type == SelectionClear) {
    owned = false;
    drop_items();
  } else if (e->type == fixes_event + XFixesSelectionNotify && ((XFixesSelectionNotifyEvent *)e)->owner != owner) {
    changes++;
  }
}

static void *listen_x(void *unused) {
  (void)unused;
  for (;;) {
    pthread_mutex_lock(&lock);
    while (XPending(server)) {
      XEvent e;
      XNextEvent(server, &e);
      heard(&e);
    }
    pthread_mutex_unlock(&lock);
    struct pollfd p[2] = {{ConnectionNumber(server), POLLIN, 0}, {wake[0], POLLIN, 0}};
    poll(p, 2, -1);
    char drained[64];
    if (p[1].revents & POLLIN) (void)!read(wake[0], drained, sizeof drained);
  }
  return NULL;
}

static void start(void) {
  Display *d = hvx_open(), *a = hvx_open();
  int error;
  if (!d || !a || !XFixesQueryExtension(d, &fixes_event, &error)) {
    if (d) XCloseDisplay(d);
    if (a) XCloseDisplay(a);
    return;
  }
  XInternAtoms(d, (char **)atom_names, A_COUNT, False, atoms);
  owner = XCreateSimpleWindow(d, DefaultRootWindow(d), -10, -10, 1, 1, 0, 0, 0);
  XFixesSelectSelectionInput(d, owner, atoms[A_CLIPBOARD],
                             XFixesSetSelectionOwnerNotifyMask | XFixesSelectionWindowDestroyNotifyMask | XFixesSelectionClientCloseNotifyMask);
  asker_window = XCreateSimpleWindow(a, DefaultRootWindow(a), -10, -10, 1, 1, 0, 0, 0);
  XSelectInput(a, asker_window, PropertyChangeMask);
  XSync(d, False), XSync(a, False);
  pthread_t thread;
  server = d, asker = a;
  if (pipe2(wake, O_CLOEXEC | O_NONBLOCK) != 0 || pthread_create(&thread, NULL, listen_x, NULL) != 0) {
    server = asker = NULL;
    return;
  }
  pthread_detach(thread);
}

static bool ready(void) {
  pthread_once(&once, start);
  return server != NULL;
}

/// Makes Hover the owner, its items empty. Under `lock`.
static bool own(void) {
  drop_items();
  changes++;
  owned = true;
  XSetSelectionOwner(server, atoms[A_CLIPBOARD], owner, CurrentTime);
  owned = XGetSelectionOwner(server, atoms[A_CLIPBOARD]) == owner;
  (void)!write(wake[1], "", 1);
  return owned;
}

// MARK: asking another owner

/// Waits on the asker's connection for an event that `match` takes; false after WAIT_MS.
static bool wait_for(XEvent *e, Bool (*match)(Display *, XEvent *, XPointer)) {
  struct timespec start, now;
  clock_gettime(CLOCK_MONOTONIC, &start);
  for (;;) {
    if (XCheckIfEvent(asker, e, match, NULL)) return true;
    clock_gettime(CLOCK_MONOTONIC, &now);
    long left = WAIT_MS - (now.tv_sec - start.tv_sec) * 1000 - (now.tv_nsec - start.tv_nsec) / 1000000;
    if (left <= 0) return false;
    struct pollfd p = {ConnectionNumber(asker), POLLIN, 0};
    poll(&p, 1, (int)(left < 20 ? left : 20));  // events another call read into the queue do not wake poll: look again soon
  }
}

static Bool is_notify(Display *d, XEvent *e, XPointer p) {
  (void)d, (void)p;
  return e->type == SelectionNotify && e->xselection.requestor == asker_window;
}
static Bool is_new_value(Display *d, XEvent *e, XPointer p) {
  (void)d, (void)p;
  return e->type == PropertyNotify && e->xproperty.window == asker_window && e->xproperty.atom == atoms[A_PROPERTY] &&
         e->xproperty.state == PropertyNewValue;
}

/// Appends the property's value to `*data`, deleting it. Format-32 items are `long`s in Xlib, kept as such.
static bool take_property(uint8_t **data, size_t *size, Atom *type) {
  int format;
  unsigned long n, after;
  unsigned char *value = NULL;
  if (XGetWindowProperty(asker, asker_window, atoms[A_PROPERTY], 0, LONG_MAX / 4, True, AnyPropertyType, type, &format, &n, &after, &value) != Success)
    return false;
  size_t bytes = n * (format == 32 ? sizeof(long) : (size_t)format / 8);
  uint8_t *grown = realloc(*data, *size + bytes + 1);
  if (grown) memcpy(grown + *size, value, bytes), *data = grown, *size += bytes, grown[*size] = 0;
  if (value) XFree(value);
  return grown != NULL;
}

/// What the owner gives for `target`, INCR or not. Under `asking`.
static bool ask(Atom target, uint8_t **data, size_t *size, Atom *type) {
  *data = NULL, *size = 0;
  if (XGetSelectionOwner(asker, atoms[A_CLIPBOARD]) == None) return false;
  XEvent e;
  while (XCheckIfEvent(asker, &e, is_notify, NULL) || XCheckIfEvent(asker, &e, is_new_value, NULL)) {}  // left by a call that gave up
  XConvertSelection(asker, atoms[A_CLIPBOARD], target, atoms[A_PROPERTY], asker_window, CurrentTime);
  XFlush(asker);
  if (!wait_for(&e, is_notify) || e.xselection.property == None) return false;
  // The first value is there before the notify: its PropertyNotify is not the one to wait for.
  while (XCheckIfEvent(asker, &e, is_new_value, NULL)) {}
  bool ok = take_property(data, size, type);
  if (ok && *type == atoms[A_INCR]) {
    free(*data), *data = NULL, *size = 0;
    for (size_t before = SIZE_MAX; ok && *size != before;) {
      before = *size;
      ok = wait_for(&e, is_new_value) && take_property(data, size, type);
    }
  }
  XSync(asker, False);
  if (hvx_errors() || !ok) {
    free(*data), *data = NULL;
    return false;
  }
  return true;
}

/// UTF-8 or Latin-1 bytes to the zero-ended UTF-16 that "#13" holds.
static bool utf16_of(const uint8_t *bytes, size_t n, bool latin1, uint8_t **data, int32_t *count) {
  uint16_t *units;
  size_t length = n;
  if (latin1 && (units = malloc((n + 1) * 2))) {
    for (size_t i = 0; i < n; i++) units[i] = bytes[i];
    units[n] = 0;
  } else if (!latin1) {
    units = hvx_utf16_from_utf8((const char *)bytes, n, &length);
  } else {
    units = NULL;
  }
  if (!units) return false;
  *data = (uint8_t *)units, *count = (int32_t)((length + 1) * 2);
  return true;
}

static bool ask_format(const char *format, uint8_t **data, int32_t *count) {
  uint8_t *bytes;
  size_t n;
  Atom type;
  bool text = strcmp(format, "#13") == 0, narrow = strcmp(format, "#1") == 0;
  if (text || narrow) {
    const Atom tries[] = {atoms[A_UTF8], atoms[A_PLAIN_UTF8], XA_STRING};
    for (size_t i = 0; i < sizeof tries / sizeof *tries; i++) {
      if (!ask(tries[i], &bytes, &n, &type)) continue;
      bool ok = narrow ? (*data = bytes, *count = (int32_t)n + 1, true) : utf16_of(bytes, n, tries[i] == XA_STRING, data, count);
      if (!narrow) free(bytes);
      return ok;
    }
    return false;
  }
  Atom target = target_of(asker, format);
  if (target == None || !ask(target, &bytes, &n, &type) || n > INT32_MAX) return false;
  // Firefox gives text/html in UTF-16.
  if (target == atoms[A_HTML] && n >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    char *utf8 = hvx_utf8_from_utf16((const uint16_t *)(bytes + 2), (ptrdiff_t)(n - 2) / 2, &n);
    free(bytes);
    if (!utf8) return false;
    bytes = (uint8_t *)utf8;
  }
  *data = bytes, *count = (int32_t)n;
  return true;
}

// MARK: public

uint32_t hv_clip_count(void) {
  if (!ready()) return 0;
  pthread_mutex_lock(&lock);
  uint32_t n = changes;
  pthread_mutex_unlock(&lock);
  return n;
}

bool hv_clip_clear(void) {
  if (!ready()) return false;
  pthread_mutex_lock(&lock);
  bool ok = own();
  pthread_mutex_unlock(&lock);
  return ok;
}

bool hv_clip_put(const char *format, const uint8_t *data, int32_t count) {
  // Bitmaps, palettes and metafiles are handles on Windows, not bytes.
  static const char *const handles[] = {"#2", "#3", "#9", "#14"};
  for (size_t i = 0; i < sizeof handles / sizeof *handles; i++)
    if (strcmp(format, handles[i]) == 0) return false;
  if (!format[0] || count < 0 || !ready()) return false;
  pthread_mutex_lock(&lock);
  bool ok = owned || own();
  item *it = ok ? item_named(format) : NULL;
  if (ok && !it && item_count < MOST_ITEMS && (items[item_count].format = strdup(format))) it = &items[item_count++], it->data = NULL;
  uint8_t *copy = it ? malloc(count ? (size_t)count : 1) : NULL;
  if (copy) {
    if (count) memcpy(copy, data, (size_t)count);
    free(it->data);
    it->data = copy, it->count = count;
    changes++;
  }
  pthread_mutex_unlock(&lock);
  return copy != NULL;
}

bool hv_clip_get(const char *format, uint8_t **data, int32_t *count) {
  *data = NULL, *count = 0;
  if (!ready()) return false;
  pthread_mutex_lock(&lock);
  bool mine = owned;
  item *it = mine ? item_named(format) : NULL;
  if (it && (*data = malloc(it->count ? (size_t)it->count : 1))) memcpy(*data, it->data, (size_t)it->count), *count = it->count;
  pthread_mutex_unlock(&lock);
  if (mine) return *data != NULL;
  pthread_mutex_lock(&asking);
  bool ok = ask_format(format, data, count);
  pthread_mutex_unlock(&asking);
  return ok;
}

static bool add_name(char **list, size_t *length, const char *name) {
  size_t n = strlen(name);
  for (const char *p = *list; p && (p = strstr(p, name)); p += n)
    if ((p == *list || p[-1] == '\n') && p[n] == '\n') return true;
  char *grown = realloc(*list, *length + n + 2);
  if (!grown) return false;
  memcpy(grown + *length, name, n);
  *length += n;
  grown[(*length)++] = '\n';
  grown[*length] = 0;
  *list = grown;
  return true;
}

bool hv_clip_formats(char **names, int32_t *count) {
  *names = NULL, *count = 0;
  if (!ready()) return false;
  char *list = calloc(1, 1);
  size_t length = 0;
  if (!list) return false;
  pthread_mutex_lock(&lock);
  bool mine = owned;
  for (int i = 0; mine && i < item_count; i++) add_name(&list, &length, items[i].format);
  pthread_mutex_unlock(&lock);
  if (!mine) {
    uint8_t *bytes = NULL;
    size_t n = 0;
    Atom type;
    pthread_mutex_lock(&asking);
    if (ask(atoms[A_TARGETS], &bytes, &n, &type) && type == XA_ATOM) {
      const long *targets = (const long *)bytes;
      for (size_t i = 0; i < n / sizeof(long); i++) {
        Atom t = (Atom)targets[i];
        bool text;
        const char *format = format_of(t, &text);
        if (format) {
          add_name(&list, &length, format);
        } else if (t != atoms[A_TARGETS] && t != atoms[A_TIMESTAMP] && t != atoms[A_MULTIPLE] && t != atoms[A_SAVE_TARGETS]) {
          char *name = XGetAtomName(asker, t);
          if (name) add_name(&list, &length, name), XFree(name);
        }
      }
    }
    XSync(asker, False);
    hvx_errors();
    pthread_mutex_unlock(&asking);
    free(bytes);
  }
  *names = list, *count = (int32_t)length;
  return true;
}
