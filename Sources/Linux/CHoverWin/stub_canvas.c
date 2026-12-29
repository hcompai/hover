// canvas.h on Linux: Hover draws nothing of its own (no overlay, no menu). hv_path_bounds is real: CGPath's bounding box needs it.
#define _POSIX_C_SOURCE 200809L  // nanosleep
#include <math.h>
#include <stddef.h>
#include <time.h>

#include "include/canvas.h"

void hv_path_union(hv_path a, hv_path b, hv_path_sink sink, void *context) { (void)a, (void)b, (void)sink, (void)context; }
void hv_path_widen(hv_path a, float width, bool round, hv_path_sink sink, void *context) { (void)a, (void)width, (void)round, (void)sink, (void)context; }

static void grow(float *box, float x, float y) {
  if (x < box[0]) box[0] = x;
  if (y < box[1]) box[1] = y;
  if (x > box[2]) box[2] = x;
  if (y > box[3]) box[3] = y;
}

/// The extremes of one coordinate of a cubic curve, where its derivative is zero.
static void extremes(float p0, float p1, float p2, float p3, float *t, int *n) {
  double a = -p0 + 3.0 * p1 - 3.0 * p2 + p3, b = 2.0 * (p0 - 2.0 * p1 + p2), c = p1 - p0;
  *n = 0;
  if (fabs(a) < 1e-12) {
    if (fabs(b) > 1e-12) t[(*n)++] = (float)(-c / b);
    return;
  }
  double d = b * b - 4 * a * c;
  if (d < 0) return;
  t[(*n)++] = (float)((-b + sqrt(d)) / (2 * a));
  t[(*n)++] = (float)((-b - sqrt(d)) / (2 * a));
}

static float cubic(float p0, float p1, float p2, float p3, float t) {
  float u = 1 - t;
  return u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3;
}

bool hv_path_bounds(hv_path a, float *box) {
  box[0] = box[1] = INFINITY, box[2] = box[3] = -INFINITY;
  const float *p = a.points;
  float x = 0, y = 0;
  bool any = false;
  for (int32_t i = 0; i < a.count; i++) {
    switch (a.verbs[i]) {
      case 0:
      case 1:
        x = p[0], y = p[1], p += 2;
        grow(box, x, y), any = true;
        break;
      case 2: {
        grow(box, p[4], p[5]);
        float t[4];
        int nx, ny;
        extremes(x, p[0], p[2], p[4], t, &nx);
        extremes(y, p[1], p[3], p[5], t + nx, &ny);
        for (int k = 0; k < nx + ny; k++)
          if (t[k] > 0 && t[k] < 1) grow(box, cubic(x, p[0], p[2], p[4], t[k]), cubic(y, p[1], p[3], p[5], t[k]));
        x = p[4], y = p[5], p += 6, any = true;
        break;
      }
      default:
        break;
    }
  }
  if (!any) box[0] = box[1] = box[2] = box[3] = 0;
  return any;
}

void hv_fonts_add(const uint16_t *file) { (void)file; }

hv_stage *hv_stage_make(int64_t window) {
  (void)window;
  return NULL;
}
bool hv_stage_begin(hv_stage *stage, int32_t width, int32_t height) {
  (void)stage, (void)width, (void)height;
  return false;
}
bool hv_stage_end(hv_stage *stage, float x, float y) {
  (void)stage, (void)x, (void)y;
  return false;
}
void hv_stage_free(hv_stage *stage) { (void)stage; }
bool hv_picture_begin(int32_t width, int32_t height) {
  (void)width, (void)height;
  return false;
}
bool hv_picture_end(uint8_t *pixels) {
  (void)pixels;
  return false;
}

void hv_draw_transform(const float *m) { (void)m; }
void hv_draw_fill(hv_path path, uint32_t color, bool sharp) { (void)path, (void)color, (void)sharp; }
void hv_draw_stroke(hv_path path, uint32_t color, float width, bool round) { (void)path, (void)color, (void)width, (void)round; }
void hv_draw_erase(hv_path path, float width) { (void)path, (void)width; }
void hv_draw_shadow(hv_path path, uint32_t color, float blur, float dx, float dy) { (void)path, (void)color, (void)blur, (void)dx, (void)dy; }
void hv_draw_image(const uint8_t *pixels, int32_t width, int32_t height, int32_t stride, float x, float y, float w, float h, float opacity) {
  (void)pixels, (void)width, (void)height, (void)stride, (void)x, (void)y, (void)w, (void)h, (void)opacity;
}
void hv_group_push(const hv_path *clip, float opacity, const hv_fade *fade) { (void)clip, (void)opacity, (void)fade; }
void hv_group_pop(void) {}

hv_text *hv_text_make(const uint16_t *words, int32_t count, const hv_run *runs, int32_t run_count, float width, float line, int32_t lines, int32_t align) {
  (void)words, (void)count, (void)runs, (void)run_count, (void)width, (void)line, (void)lines, (void)align;
  return NULL;
}
hv_text_box hv_text_measure(hv_text *text) {
  (void)text;
  return (hv_text_box){0, 0, 0, 0};
}
int32_t hv_text_line(hv_text *text, int32_t line) {
  (void)text, (void)line;
  return 0;
}
void hv_text_caret(hv_text *text, int32_t index, float *x, float *y, float *height) {
  (void)text, (void)index;
  *x = *y = *height = 0;
}
int32_t hv_text_hit(hv_text *text, float x, float y) {
  (void)text, (void)x, (void)y;
  return 0;
}
int32_t hv_text_boxes(hv_text *text, int32_t start, int32_t count, float *boxes, int32_t most) {
  (void)text, (void)start, (void)count, (void)boxes, (void)most;
  return 0;
}
void hv_text_draw(hv_text *text, float x, float y, float opacity) { (void)text, (void)x, (void)y, (void)opacity; }
void hv_text_free(hv_text *text) { (void)text; }

int32_t hv_menu_pick(void *menu, uint32_t flags, int32_t x, int32_t y, void *owner, bool dark) {
  (void)menu, (void)flags, (void)x, (void)y, (void)owner, (void)dark;
  return 0;
}

// Paces Hover's heartbeat thread at 60 Hz, as a display would: returning at once would spin it.
void hv_frame_wait(void) { nanosleep(&(struct timespec){0, 16666667}, NULL); }
