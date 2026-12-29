// image.h's captures over X11: the root window for the desktop, the window itself for one window. With the Composite extension, every
// top-level window is redirected (automatically, so the screen looks the same) the first time a window is captured, so that a window
// under others still gives its own pixels.
#include <X11/Xutil.h>
#include <X11/extensions/Xcomposite.h>
#include <X11/extensions/Xfixes.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "include/image.h"
#include "x.h"

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static Display *display;  // under `lock`
static bool redirected;

static Display *connection(void) {
  if (!display) display = hvx_open();
  return display;
}

static int shift_of(unsigned long mask) {
  int s = 0;
  while (mask && !(mask & 1)) mask >>= 1, s++;
  return s;
}

/// Copies an XImage into BGRA rows of `stride` bytes, opaque.
static void copy_image(XImage *image, uint8_t *to, int stride) {
  bool direct = image->bits_per_pixel == 32 && image->byte_order == LSBFirst && image->red_mask == 0xFF0000 && image->green_mask == 0xFF00 &&
                image->blue_mask == 0xFF;
  int rs = shift_of(image->red_mask), gs = shift_of(image->green_mask), bs = shift_of(image->blue_mask);
  for (int y = 0; y < image->height; y++) {
    uint8_t *d = to + (size_t)y * stride;
    if (direct) memcpy(d, image->data + (size_t)y * image->bytes_per_line, (size_t)image->width * 4);
    for (int x = 0; x < image->width; x++, d += 4) {
      if (!direct) {
        unsigned long p = XGetPixel(image, x, y);
        d[0] = (uint8_t)((p & image->blue_mask) >> bs), d[1] = (uint8_t)((p & image->green_mask) >> gs), d[2] = (uint8_t)((p & image->red_mask) >> rs);
      }
      d[3] = 255;
    }
  }
}

static void fill(uint8_t *pixels, int w, int h, int x0, int y0, int x1, int y1, uint8_t gray) {
  x0 = x0 < 0 ? 0 : x0, y0 = y0 < 0 ? 0 : y0, x1 = x1 > w ? w : x1, y1 = y1 > h ? h : y1;
  for (int y = y0; y < y1; y++)
    for (int x = x0; x < x1; x++) {
      uint8_t *p = pixels + ((size_t)y * w + x) * 4;
      p[0] = p[1] = p[2] = gray, p[3] = 255;
    }
}

/// The pointer, drawn where it is (its image is premultiplied ARGB, one `unsigned long` a pixel).
static void draw_pointer(Display *d, uint8_t *pixels, HVRect part) {
  int event, error;
  if (!XFixesQueryExtension(d, &event, &error)) return;
  XFixesCursorImage *c = XFixesGetCursorImage(d);
  if (!c) return;
  int left = c->x - c->xhot - part.x, top = c->y - c->yhot - part.y;
  for (int y = 0; y < c->height; y++)
    for (int x = 0; x < c->width; x++) {
      int px = left + x, py = top + y;
      if (px < 0 || py < 0 || px >= part.width || py >= part.height) continue;
      unsigned long s = c->pixels[y * c->width + x];
      unsigned a = s >> 24 & 255;
      uint8_t *p = pixels + ((size_t)py * part.width + px) * 4;
      p[0] = (uint8_t)((s & 255) + p[0] * (255 - a) / 255);
      p[1] = (uint8_t)((s >> 8 & 255) + p[1] * (255 - a) / 255);
      p[2] = (uint8_t)((s >> 16 & 255) + p[2] * (255 - a) / 255);
    }
  XFree(c);
}

bool hv_capture_desktop(HVRect part, int32_t width, int32_t height, bool pointer, const HVRect *masked, int32_t count, uint8_t *pixels) {
  if (part.width <= 0 || part.height <= 0 || width <= 0 || height <= 0) return false;
  uint8_t *whole = malloc((size_t)part.width * part.height * 4);
  if (!whole) return false;
  pthread_mutex_lock(&lock);
  Display *d = connection();
  XWindowAttributes root;
  bool ok = d && XGetWindowAttributes(d, DefaultRootWindow(d), &root);
  if (ok) {
    // What lies outside the screen is black.
    fill(whole, part.width, part.height, 0, 0, part.width, part.height, 0);
    int x0 = part.x < 0 ? 0 : part.x, y0 = part.y < 0 ? 0 : part.y;
    int x1 = part.x + part.width < root.width ? part.x + part.width : root.width, y1 = part.y + part.height < root.height ? part.y + part.height : root.height;
    if (x1 > x0 && y1 > y0) {
      XImage *image = XGetImage(d, DefaultRootWindow(d), x0, y0, (unsigned)(x1 - x0), (unsigned)(y1 - y0), AllPlanes, ZPixmap);
      ok = image != NULL;
      if (image) {
        copy_image(image, whole + ((size_t)(y0 - part.y) * part.width + (x0 - part.x)) * 4, part.width * 4);
        XDestroyImage(image);
      }
    }
    for (int i = 0; ok && i < count; i++)
      fill(whole, part.width, part.height, masked[i].x - part.x, masked[i].y - part.y, masked[i].x - part.x + masked[i].width,
           masked[i].y - part.y + masked[i].height, 64);
    if (ok && pointer) draw_pointer(d, whole, part);
    XSync(d, False);
    hvx_errors();
  }
  pthread_mutex_unlock(&lock);
  if (ok) hv_image_scale(whole, part.width, part.height, part.width * 4, pixels, width, height, width * 4);
  free(whole);
  return ok;
}

static void redirect(Display *d) {
  int event, error;
  if (redirected || !XCompositeQueryExtension(d, &event, &error)) return;
  redirected = true;
  XCompositeRedirectSubwindows(d, DefaultRootWindow(d), CompositeRedirectAutomatic);
  XSync(d, False);
  hvx_errors();  // BadAccess when a compositing manager already redirects them: it keeps their pixels too
}

/// The window's pixels, its size and place on the desktop; null when it is gone, unmapped or unreadable.
static XImage *grab(Display *d, Window w, int *x, int *y) {
  XWindowAttributes a;
  Window child;
  bool shown = XGetWindowAttributes(d, w, &a) && a.map_state == IsViewable && a.width > 0 && a.height > 0 &&
               XTranslateCoordinates(d, w, DefaultRootWindow(d), 0, 0, x, y, &child);
  XImage *image = shown ? XGetImage(d, w, 0, 0, (unsigned)a.width, (unsigned)a.height, AllPlanes, ZPixmap) : NULL;
  XSync(d, False);
  if (hvx_errors() && image) {
    XDestroyImage(image);
    image = NULL;
  }
  return image;
}

bool hv_capture_window(int64_t window, HVRect frame, uint8_t *pixels) {
  if (frame.width <= 0 || frame.height <= 0 || window <= 0) return false;
  pthread_mutex_lock(&lock);
  Display *d = connection();
  int wx = 0, wy = 0;
  XImage *image = NULL;
  if (d) {
    redirect(d);
    image = grab(d, (Window)window, &wx, &wy);
  }
  pthread_mutex_unlock(&lock);
  if (!image) return false;
  int w = image->width, h = image->height;
  uint8_t *all = malloc((size_t)w * h * 4);
  bool drawn = false;
  if (all) {
    copy_image(image, all, w * 4);
    for (size_t i = 0; i < (size_t)w * h && !drawn; i++) drawn = (all[i * 4] | all[i * 4 + 1] | all[i * 4 + 2]) != 0;
  }
  XDestroyImage(image);
  if (drawn) {
    // `frame` may differ from the window's own rectangle: what lies outside it is black.
    fill(pixels, frame.width, frame.height, 0, 0, frame.width, frame.height, 0);
    int dx = frame.x - wx, dy = frame.y - wy, left = dx < 0 ? -dx : 0, right = frame.width < w - dx ? frame.width : w - dx;
    for (int y = 0; y < frame.height && right > left; y++) {
      int sy = y + dy;
      if (sy < 0 || sy >= h) continue;
      memcpy(pixels + ((size_t)y * frame.width + left) * 4, all + ((size_t)sy * w + left + dx) * 4, (size_t)(right - left) * 4);
    }
  }
  free(all);
  return drawn;
}
