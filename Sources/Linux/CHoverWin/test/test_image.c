// image.h's pictures: encode/decode round trips, the `side` downscale, scaling, gray and changes.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <webp/encode.h>

#include "image.h"

enum { W = 300, H = 200 };

static uint8_t *gradient(void) {
  uint8_t *p = malloc(W * H * 4);
  for (int y = 0; y < H; y++)
    for (int x = 0; x < W; x++) {
      uint8_t *q = p + (y * W + x) * 4;
      q[0] = (uint8_t)(x * 255 / W), q[1] = (uint8_t)(y * 255 / H), q[2] = (uint8_t)((x + y) % 256), q[3] = (uint8_t)(128 + x % 128);
    }
  return p;
}

/// The mean difference of the colours (not alpha) of two pictures of the same size.
static double difference(const uint8_t *a, const uint8_t *b, int n) {
  double sum = 0;
  for (int i = 0; i < n; i++)
    for (int c = 0; c < 3; c++) sum += abs(a[i * 4 + c] - b[i * 4 + c]);
  return sum / (n * 3.0);
}

static void round_trip(int format, bool exact) {
  uint8_t *pixels = gradient(), *data, *back;
  int32_t size, w, h;
  assert(hv_image_encode(pixels, W, H, format, 0.9f, &data, &size) && size > 100);
  assert(hv_image_decode(data, size, 0, &back, &w, &h) && w == W && h == H);
  double d = difference(pixels, back, W * H);
  printf("  format %d: %d bytes, mean difference %.2f\n", format, size, d);
  assert(exact ? d == 0 && memcmp(pixels, back, W * H * 4) == 0 : d < 3);
  if (!exact)
    for (int i = 0; i < W * H; i++) assert(back[i * 4 + 3] == 255);
  hv_image_free(back);
  // `side` keeps the proportions: 300 x 200 to 100 x 67.
  assert(hv_image_decode(data, size, 100, &back, &w, &h) && w == 100 && h == 67);
  hv_image_free(back);
  assert(hv_image_decode(data, size, 1000, &back, &w, &h) && w == W && h == H);
  hv_image_free(back);
  hv_image_free(data);
  free(pixels);
}

static void test_webp(void) {
  uint8_t *pixels = gradient(), *data, *back;
  size_t size = WebPEncodeLosslessBGRA(pixels, W, H, W * 4, &data);
  int32_t w, h;
  assert(size > 0 && hv_image_decode(data, (int32_t)size, 0, &back, &w, &h) && w == W && h == H);
  assert(memcmp(pixels, back, W * H * 4) == 0);
  hv_image_free(back);
  WebPFree(data);
  free(pixels);
}

static void test_refused(void) {
  uint8_t *back = (uint8_t *)1;
  int32_t w, h;
  const uint8_t junk[64] = "not a picture at all, not at all, not at all";
  assert(!hv_image_decode(junk, sizeof junk, 0, &back, &w, &h) && back == NULL);
  // A PNG header that claims 100000 x 100000.
  uint8_t huge[] = {0x89, 'P', 'N', 'G', 13, 10, 26, 10, 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 1, 0x86, 0xA0, 0, 1, 0x86, 0xA0, 8, 6, 0, 0, 0, 0, 0, 0, 0};
  assert(!hv_image_decode(huge, sizeof huge, 0, &back, &w, &h));
  uint8_t *pixels = gradient(), *data = (uint8_t *)1;
  int32_t size;
  assert(!hv_image_encode(pixels, W, H, 7, 1, &data, &size) && data == NULL);
  free(pixels);
}

static void test_scale(void) {
  // Each 2 x 2 block of a 4 x 4 picture becomes its mean.
  uint8_t from[4 * 4 * 4], to[2 * 2 * 4], same[4 * 4 * 4];
  for (int i = 0; i < 16; i++) memset(from + i * 4, (i % 4 < 2) == (i / 4 < 2) ? 200 : 100, 4);
  from[0] = 0;  // the top left block's blue: 0, 200, 200, 200
  hv_image_scale(from, 4, 4, 16, to, 2, 2, 8);
  assert(to[0] == 150 && to[1] == 200 && to[4] == 100 && to[8] == 100 && to[12] == 200);
  hv_image_scale(from, 4, 4, 16, same, 4, 4, 16);
  assert(memcmp(from, same, sizeof from) == 0);
  // Enlarged, a flat picture stays flat.
  uint8_t flat[2 * 2 * 4], big[7 * 5 * 4];
  memset(flat, 77, sizeof flat);
  hv_image_scale(flat, 2, 2, 8, big, 7, 5, 28);
  for (size_t i = 0; i < sizeof big; i++) assert(big[i] == 77);
  // A very large shrink (over 64 to 1) gives the mean too.
  enum { L = 3000 };
  uint8_t *line = malloc(L * 4), one[4];
  for (int i = 0; i < L; i++) memset(line + i * 4, i % 2 ? 255 : 1, 4);
  hv_image_scale(line, L, 1, L * 4, one, 1, 1, 4);
  assert(one[0] == 128);
  free(line);
}

static void test_gray(void) {
  uint8_t from[3 * 4] = {255, 255, 255, 255, 0, 0, 0, 255, 0, 255, 0, 255}, to[3];
  hv_image_gray(from, 3, 1, 12, to, 3);
  assert(to[0] == 255 && to[1] == 0 && to[2] == 182);
}

static void test_changes(void) {
  enum { CW = 100, CH = 80 };
  uint8_t *a = calloc(CW * CH, 4), *b = calloc(CW * CH, 4);
  HVRect r[4];
  assert(hv_image_changes(a, b, CW, CH, r, 4) == 0);
  b[(5 * CW + 5) * 4] = 1;     // tile (0, 0)
  b[(70 * CW + 99) * 4] = 1;   // tile (6, 4), the last, partial one
  int n = hv_image_changes(a, b, CW, CH, r, 4);
  assert(n == 2);
  assert(r[0].x == 0 && r[0].y == 0 && r[0].width == 16 && r[0].height == 16);
  assert(r[1].x == 96 && r[1].y == 64 && r[1].width == 4 && r[1].height == 16);
  assert(hv_image_changes(a, b, CW, CH, r, 1) == -1);
  free(a), free(b);
}

int main(void) {
  round_trip(1, true);
  round_trip(2, true);
  round_trip(0, false);
  test_webp();
  test_refused();
  test_scale();
  test_gray();
  test_changes();
  return 0;
}
