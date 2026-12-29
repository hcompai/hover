// image.h's captures on Xvfb: the desktop, masks, scaling, a window under another, and windows that cannot be captured.
#define _DEFAULT_SOURCE  // usleep
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "image.h"

static Display *d;

static Window window(int x, int y, int w, int h, unsigned long color) {
  XSetWindowAttributes a = {.background_pixel = color, .override_redirect = True};
  Window made = XCreateWindow(d, DefaultRootWindow(d), x, y, (unsigned)w, (unsigned)h, 0, CopyFromParent, InputOutput, CopyFromParent,
                              CWBackPixel | CWOverrideRedirect, &a);
  XMapRaised(d, made);
  XSync(d, False);
  return made;
}

static void expect(const uint8_t *p, int b, int g, int r) {
  if (p[0] != b || p[1] != g || p[2] != r || p[3] != 255) printf("  got %d %d %d %d, wanted %d %d %d\n", p[0], p[1], p[2], p[3], b, g, r);
  assert(p[0] == b && p[1] == g && p[2] == r && p[3] == 255);
}

int main(void) {
  d = XOpenDisplay(NULL);
  assert(d);
  Window red = window(100, 100, 200, 100, 0xFF0000), blue = window(150, 120, 50, 50, 0x0000FF);
  usleep(200000);

  enum { W = 400, H = 300 };
  uint8_t *pixels = malloc(W * H * 4);
  HVRect masked = {120, 180, 10, 10};
  assert(hv_capture_desktop((HVRect){0, 0, W, H}, W, H, false, &masked, 1, pixels));
  expect(pixels + (110 * W + 110) * 4, 0, 0, 255);   // red
  expect(pixels + (130 * W + 160) * 4, 255, 0, 0);   // blue over it
  expect(pixels + (185 * W + 125) * 4, 64, 64, 64);  // masked
  expect(pixels + (10 * W + 10) * 4, 0, 0, 0);       // the empty root
  // Half the size: a pixel well inside the red window stays red.
  assert(hv_capture_desktop((HVRect){0, 0, W, H}, W / 2, H / 2, true, NULL, 0, pixels));
  expect(pixels + (55 * (W / 2) + 55) * 4, 0, 0, 255);
  // Past the screen's edge (1280 x 800) is black.
  assert(hv_capture_desktop((HVRect){1200, 700, 200, 200}, 200, 200, false, NULL, 0, pixels));
  expect(pixels + (150 * 200 + 150) * 4, 0, 0, 0);

  // The red window alone, even where the blue one covers it.
  uint8_t *own = malloc(200 * 100 * 4);
  assert(hv_capture_window((int64_t)red, (HVRect){100, 100, 200, 100}, own));
  usleep(100000);  // the first capture redirects the windows: their pixels are drawn again
  assert(hv_capture_window((int64_t)red, (HVRect){100, 100, 200, 100}, own));
  expect(own + (30 * 200 + 70) * 4, 0, 0, 255);
  // A frame larger than the window: the rest is black.
  uint8_t *larger = malloc(220 * 100 * 4);
  assert(hv_capture_window((int64_t)red, (HVRect){90, 100, 220, 100}, larger));
  expect(larger + (50 * 220 + 5) * 4, 0, 0, 0);
  expect(larger + (50 * 220 + 15) * 4, 0, 0, 255);
  // The screen still shows the blue window over the red one.
  assert(hv_capture_desktop((HVRect){0, 0, W, H}, W, H, false, NULL, 0, pixels));
  expect(pixels + (130 * W + 160) * 4, 255, 0, 0);

  XUnmapWindow(d, blue);
  XSync(d, False);
  assert(!hv_capture_window((int64_t)blue, (HVRect){150, 120, 50, 50}, own));
  XDestroyWindow(d, blue);
  XSync(d, False);
  assert(!hv_capture_window((int64_t)blue, (HVRect){150, 120, 50, 50}, own));
  assert(!hv_capture_window(0x7FFFFFF, (HVRect){0, 0, 10, 10}, own));
  // A black window draws nothing.
  Window black = window(500, 500, 20, 20, 0);
  assert(!hv_capture_window((int64_t)black, (HVRect){500, 500, 20, 20}, own));
  free(pixels), free(own), free(larger);
  XCloseDisplay(d);
  return 0;
}
