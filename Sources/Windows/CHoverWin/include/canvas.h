#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// What Hover draws of its own: shapes, words and shadows with Direct2D and DirectWrite, on windows that let what is behind them show
// (DirectComposition). Everything here belongs to the main thread. Colours are 0xAARRGGBB, not multiplied. Lengths are pixels once
// the transform is applied.

/// `verbs`: 0 move (a point), 1 line (a point), 2 curve (3 points), 3 close. `points`: x and y, one after the other.
typedef struct {
  const uint8_t *verbs;
  int32_t count;
  const float *points;
} hv_path;
typedef void (*hv_path_sink)(void *context, uint8_t verb, const float *points);
/// The outline of both, of a path drawn with a pen, and the box around one (left, top, right, bottom).
void hv_path_union(hv_path a, hv_path b, hv_path_sink sink, void *context);
void hv_path_widen(hv_path a, float width, bool round, hv_path_sink sink, void *context);
bool hv_path_bounds(hv_path a, float *box);

/// Fonts of Hover's own, by file. Before the first text.
void hv_fonts_add(const uint16_t *file);

// Between a begin and its end, what is drawn goes there.
typedef struct hv_stage hv_stage;
/// What a window shows, over nothing.
hv_stage *hv_stage_make(int64_t window);
bool hv_stage_begin(hv_stage *stage, int32_t width, int32_t height);
/// Shows it at this place of the window, in one step. False when the graphics card was lost: draw again.
bool hv_stage_end(hv_stage *stage, float x, float y);
void hv_stage_free(hv_stage *stage);
bool hv_picture_begin(int32_t width, int32_t height);
/// BGRA, multiplied by the opacity.
bool hv_picture_end(uint8_t *pixels);

void hv_draw_transform(const float *m);
void hv_draw_fill(hv_path path, uint32_t color);
void hv_draw_stroke(hv_path path, uint32_t color, float width, bool round);
/// Clears what the pen passes over, in the group being drawn.
void hv_draw_erase(hv_path path, float width);
void hv_draw_shadow(hv_path path, uint32_t color, float blur, float dx, float dy);
void hv_draw_image(const uint8_t *pixels, int32_t width, int32_t height, int32_t stride, float x, float y, float w, float h, float opacity);

/// A group that fades along a line (or from a centre: `x1` is then the radius and `y1` unused), or whole.
typedef struct {
  float x0, y0, x1, y1;
  bool radial;
  int32_t count;
  float at[8], alpha[8];
} hv_fade;
void hv_group_push(const hv_path *clip, float opacity, const hv_fade *fade);
void hv_group_pop(void);

typedef struct {
  int32_t start, count;
  const uint16_t *family;
  float size, weight;
  bool oblique, underline;
  uint32_t color;
} hv_run;
typedef struct hv_text hv_text;
/// `width` 0: one line as long as it needs. `line`: the height of each, 0 for the font's. `lines`: at most this many, the last one ended
/// by "…"; 0 for all. `align`: 0 left, 1 centre, 2 right.
hv_text *hv_text_make(const uint16_t *words, int32_t count, const hv_run *runs, int32_t run_count, float width, float line, int32_t lines, int32_t align);
typedef struct {
  float width, height, baseline;
  int32_t lines;
} hv_text_box;
hv_text_box hv_text_measure(hv_text *text);
/// The characters of a line, with the break that ends it.
int32_t hv_text_line(hv_text *text, int32_t line);
/// Where the caret goes before a character.
void hv_text_caret(hv_text *text, int32_t index, float *x, float *y, float *height);
int32_t hv_text_hit(hv_text *text, float x, float y);
/// The boxes of a selection: x, y, width, height for each; the count.
int32_t hv_text_boxes(hv_text *text, int32_t start, int32_t count, float *boxes, int32_t most);
void hv_text_draw(hv_text *text, float x, float y, float opacity);
void hv_text_free(hv_text *text);

/// Shows a menu and gives back the number of the line chosen, 0 for none.
int32_t hv_menu_pick(void *menu, uint32_t flags, int32_t x, int32_t y, void *owner, bool dark);

/// Waits for the display's next frame, at most a tenth of a second.
void hv_frame_wait(void);

#ifdef __cplusplus
}
#endif
