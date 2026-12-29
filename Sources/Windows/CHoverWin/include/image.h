#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __linux__
#include <stddef.h>  // wchar_t, which C does not define by itself
#endif
#ifdef __cplusplus
extern "C" {
#endif

// Pictures are BGRA, 4 bytes a pixel, the top row first. What is given back is freed with hv_image_free.

void hv_image_free(void *data);
/// Already multiplied by the opacity. `side`: the longest side wanted, 0 for the picture's own.
bool hv_image_decode(const uint8_t *data, int32_t size, int32_t side, uint8_t **pixels, int32_t *width, int32_t *height);
/// `format`: 0 JPEG, 1 PNG, 2 TIFF.
bool hv_image_encode(const uint8_t *pixels, int32_t width, int32_t height, int32_t format, float quality, uint8_t **data, int32_t *size);
/// Each pixel is the mean of those it covers; larger pictures are interpolated.
void hv_image_scale(const uint8_t *from, int32_t width, int32_t height, int32_t stride, uint8_t *to, int32_t to_width, int32_t to_height,
                    int32_t to_stride);
void hv_image_gray(const uint8_t *from, int32_t width, int32_t height, int32_t stride, uint8_t *to, int32_t to_stride);
/// The width of the text. Draws nothing without pixels.
int32_t hv_image_text(uint8_t *pixels, int32_t width, int32_t height, const wchar_t *text, int32_t x, int32_t y, int32_t size, bool bold, uint32_t rgb);

typedef struct {
  int32_t x, y, width, height;
} HVRect;

/// A part of the desktop at the size asked, with `masked` (desktop pixels) painted over before anything else is done.
bool hv_capture_desktop(HVRect part, int32_t width, int32_t height, bool pointer, const HVRect *masked, int32_t count, uint8_t *pixels);
/// One window, even under others, without its shadow. False when it is minimized or draws nothing.
bool hv_capture_window(int64_t window, HVRect frame, uint8_t *pixels);
/// The rectangles that differ between two pictures of the same size, at most `most`; -1 when there would be more.
int32_t hv_image_changes(const uint8_t *a, const uint8_t *b, int32_t width, int32_t height, HVRect *changes, int32_t most);

typedef struct {
  wchar_t text[256];
  int32_t line;
  float x, y, width, height;
} HVWord;
/// The words in a picture, -1 when this Windows can read none. `languages`: tags such as "fr-FR", by preference, ended by null.
int32_t hv_ocr(const uint8_t *pixels, int32_t width, int32_t height, const wchar_t *const *languages, HVWord **words);

#ifdef __cplusplus
}
#endif
