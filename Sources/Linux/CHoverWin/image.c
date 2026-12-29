// image.h's pictures: decoding (JPEG, PNG, WebP, uncompressed TIFF), encoding (JPEG, PNG, TIFF), scaling, gray and changes.
// Capture is in capture.c, text in font.c, OCR in ocr.c.
#define _GNU_SOURCE
#include <stdio.h>  // before jpeglib.h, which needs FILE

#include <jpeglib.h>
#include <math.h>
#include <png.h>
#include <setjmp.h>
#include <stdlib.h>
#include <string.h>
#include <webp/decode.h>

#include "include/image.h"

/// More than any screen: a small file that claims to be huge is refused.
enum { MOST_SIDE = 20000 };
static const uint64_t MOST_PIXELS = 200000000;

void hv_image_free(void *data) { free(data); }

static bool size_ok(uint64_t w, uint64_t h) { return w && h && w <= MOST_SIDE && h <= MOST_SIDE && w * h <= MOST_PIXELS; }

// MARK: JPEG

typedef struct {
  struct jpeg_error_mgr base;
  jmp_buf out;
} jpeg_failure;

static void jpeg_fail(j_common_ptr c) { longjmp(((jpeg_failure *)c->err)->out, 1); }
static void jpeg_quiet(j_common_ptr c, int level) { (void)c, (void)level; }

/// `side`: the decoder shrinks by 2, 4 or 8 while that keeps the longest side at least this long.
static uint8_t *decode_jpeg(const uint8_t *data, int32_t size, int32_t side, int32_t *width, int32_t *height) {
  struct jpeg_decompress_struct d;
  jpeg_failure failure;
  uint8_t *volatile out = NULL;
  d.err = jpeg_std_error(&failure.base);
  failure.base.error_exit = jpeg_fail;
  failure.base.emit_message = jpeg_quiet;
  if (setjmp(failure.out)) {
    jpeg_destroy_decompress(&d);
    free(out);
    return NULL;
  }
  jpeg_create_decompress(&d);
  jpeg_mem_src(&d, data, (unsigned long)size);
  jpeg_read_header(&d, TRUE);
  if (!size_ok(d.image_width, d.image_height)) longjmp(failure.out, 1);
  unsigned longest = d.image_width > d.image_height ? d.image_width : d.image_height;
  d.scale_num = 1, d.scale_denom = 1;
  while (side > 0 && d.scale_denom < 8 && (longest + d.scale_denom * 2 - 1) / (d.scale_denom * 2) >= (unsigned)side) d.scale_denom *= 2;
  bool cmyk = d.jpeg_color_space == JCS_CMYK || d.jpeg_color_space == JCS_YCCK;
  d.out_color_space = cmyk ? JCS_CMYK : JCS_EXT_BGRA;
  jpeg_start_decompress(&d);
  size_t row = (size_t)d.output_width * 4;
  out = malloc(row * d.output_height);
  if (!out) longjmp(failure.out, 1);
  while (d.output_scanline < d.output_height) {
    JSAMPROW line = out + row * d.output_scanline;
    jpeg_read_scanlines(&d, &line, 1);
  }
  if (cmyk) {
    // Adobe's CMYK JPEGs are stored inverted.
    for (size_t i = 0; i < row / 4 * d.output_height; i++) {
      uint8_t *p = out + i * 4;
      unsigned c = p[0], m = p[1], y = p[2], k = p[3];
      p[0] = (uint8_t)(y * k / 255), p[1] = (uint8_t)(m * k / 255), p[2] = (uint8_t)(c * k / 255), p[3] = 255;
    }
  }
  *width = (int32_t)d.output_width, *height = (int32_t)d.output_height;
  jpeg_finish_decompress(&d);
  jpeg_destroy_decompress(&d);
  return out;
}

static bool encode_jpeg(const uint8_t *pixels, int32_t width, int32_t height, float quality, uint8_t **data, int32_t *size) {
  struct jpeg_compress_struct c;
  jpeg_failure failure;
  unsigned char *volatile out = NULL;
  unsigned long length = 0;
  c.err = jpeg_std_error(&failure.base);
  failure.base.error_exit = jpeg_fail;
  failure.base.emit_message = jpeg_quiet;
  if (setjmp(failure.out)) {
    jpeg_destroy_compress(&c);
    free(out);
    return false;
  }
  jpeg_create_compress(&c);
  jpeg_mem_dest(&c, (unsigned char **)&out, &length);
  c.image_width = (JDIMENSION)width, c.image_height = (JDIMENSION)height;
  c.input_components = 4, c.in_color_space = JCS_EXT_BGRX;
  jpeg_set_defaults(&c);
  long q = lroundf(quality * 100);
  jpeg_set_quality(&c, q < 1 ? 1 : q > 100 ? 100 : (int)q, TRUE);
  jpeg_start_compress(&c, TRUE);
  while (c.next_scanline < c.image_height) {
    JSAMPROW line = (JSAMPROW)(pixels + (size_t)c.next_scanline * width * 4);
    jpeg_write_scanlines(&c, &line, 1);
  }
  jpeg_finish_compress(&c);
  jpeg_destroy_compress(&c);
  if (length > INT32_MAX) {
    free(out);
    return false;
  }
  *data = out, *size = (int32_t)length;
  return true;
}

// MARK: PNG and WebP

static uint8_t *decode_png(const uint8_t *data, int32_t size, int32_t *width, int32_t *height) {
  png_image image = {.version = PNG_IMAGE_VERSION};
  if (!png_image_begin_read_from_memory(&image, data, (size_t)size)) return NULL;
  if (!size_ok(image.width, image.height)) {
    png_image_free(&image);
    return NULL;
  }
  image.format = PNG_FORMAT_BGRA;
  uint8_t *out = malloc(PNG_IMAGE_SIZE(image));
  if (!out || !png_image_finish_read(&image, NULL, out, 0, NULL)) {
    png_image_free(&image);
    free(out);
    return NULL;
  }
  *width = (int32_t)image.width, *height = (int32_t)image.height;
  return out;
}

static bool encode_png(const uint8_t *pixels, int32_t width, int32_t height, uint8_t **data, int32_t *size) {
  png_image image = {.version = PNG_IMAGE_VERSION, .width = (png_uint_32)width, .height = (png_uint_32)height, .format = PNG_FORMAT_BGRA};
  png_alloc_size_t length = 0;
  if (!png_image_write_get_memory_size(image, length, 0, pixels, 0, NULL) || length > INT32_MAX) return false;
  uint8_t *out = malloc(length);
  if (!out || !png_image_write_to_memory(&image, out, &length, 0, pixels, 0, NULL)) {
    free(out);
    return false;
  }
  *data = out, *size = (int32_t)length;
  return true;
}

static uint8_t *decode_webp(const uint8_t *data, int32_t size, int32_t *width, int32_t *height) {
  int w, h;
  if (!WebPGetInfo(data, (size_t)size, &w, &h) || !size_ok((uint64_t)w, (uint64_t)h)) return NULL;
  uint8_t *webp = WebPDecodeBGRA(data, (size_t)size, &w, &h);
  if (!webp) return NULL;
  // WebP's buffers have their own allocator: give back one that free() takes.
  uint8_t *out = malloc((size_t)w * h * 4);
  if (out) memcpy(out, webp, (size_t)w * h * 4);
  WebPFree(webp);
  *width = w, *height = h;
  return out;
}

// MARK: TIFF, uncompressed: the one written here, and the like of it

static uint32_t read_u(const uint8_t *p, int bytes, bool big) {
  uint32_t v = 0;
  for (int i = 0; i < bytes; i++) v |= (uint32_t)p[big ? bytes - 1 - i : i] << (8 * i);
  return v;
}

/// The first value of an entry: in the entry itself when it fits there, else where it points.
static uint32_t first_value(const uint8_t *data, int32_t size, const uint8_t *e, bool big) {
  uint32_t type = read_u(e + 2, 2, big), count = read_u(e + 4, 4, big), bytes = type == 3 ? 2 : 4;
  if (count * bytes <= 4) return read_u(e + 8, (int)bytes, big);
  uint32_t at = read_u(e + 8, 4, big);
  return (uint64_t)at + bytes <= (uint64_t)size ? read_u(data + at, (int)bytes, big) : 0;
}

static uint8_t *decode_tiff(const uint8_t *data, int32_t size, int32_t *width, int32_t *height) {
  bool big = data[0] == 'M';
  uint32_t ifd = read_u(data + 4, 4, big);
  if ((uint64_t)ifd + 2 > (uint64_t)size) return NULL;
  uint32_t entries = read_u(data + ifd, 2, big);
  if ((uint64_t)ifd + 2 + entries * 12ull > (uint64_t)size) return NULL;
  uint32_t w = 0, h = 0, samples = 1, bits = 0, compression = 1, photometric = 0, rows_per_strip = UINT32_MAX;
  const uint8_t *strips = NULL;
  for (uint32_t i = 0; i < entries; i++) {
    const uint8_t *e = data + ifd + 2 + i * 12;
    uint32_t value = first_value(data, size, e, big);
    switch (read_u(e, 2, big)) {
      case 256: w = value; break;
      case 257: h = value; break;
      case 258: bits = value; break;
      case 259: compression = value; break;
      case 262: photometric = value; break;
      case 273: strips = e; break;
      case 277: samples = value; break;
      case 278: rows_per_strip = value; break;
      default: break;
    }
  }
  if (compression != 1 || bits != 8 || photometric != 2 || (samples != 3 && samples != 4) || !size_ok(w, h) || !strips) return NULL;
  uint32_t type = read_u(strips + 2, 2, big), count = read_u(strips + 4, 4, big), bytes = type == 3 ? 2 : 4;
  const uint8_t *offsets = count * bytes <= 4 ? strips + 8 : data + read_u(strips + 8, 4, big);
  if (offsets + (size_t)count * bytes > data + size || rows_per_strip == 0) return NULL;
  uint8_t *out = malloc((size_t)w * h * 4);
  if (!out) return NULL;
  size_t row = (size_t)w * samples;
  for (uint32_t y = 0; y < h; y++) {
    uint32_t strip = y / rows_per_strip;
    uint64_t at = strip < count ? read_u(offsets + strip * bytes, (int)bytes, big) + (uint64_t)(y % rows_per_strip) * row : UINT64_MAX;
    if (at > (uint64_t)size || at + row > (uint64_t)size) {
      free(out);
      return NULL;
    }
    const uint8_t *from = data + at;
    uint8_t *to = out + (size_t)y * w * 4;
    for (size_t x = 0; x < w; x++, from += samples, to += 4) to[0] = from[2], to[1] = from[1], to[2] = from[0], to[3] = samples == 4 ? from[3] : 255;
  }
  *width = (int32_t)w, *height = (int32_t)h;
  return out;
}

static bool encode_tiff(const uint8_t *pixels, int32_t width, int32_t height, uint8_t **data, int32_t *size) {
  enum { ENTRIES = 11 };
  size_t pixels_size = (size_t)width * height * 4, ifd = 8, extra = ifd + 2 + ENTRIES * 12 + 4, total = extra + 8 + pixels_size;
  if (total > INT32_MAX) return false;
  uint8_t *out = calloc(1, total);
  if (!out) return false;
  memcpy(out, "II*\0", 4);
  out[4] = (uint8_t)ifd;
  uint8_t *p = out + ifd;
  *p++ = ENTRIES, *p++ = 0;
  uint32_t bits_at = (uint32_t)extra, pixels_at = (uint32_t)(extra + 8);
  const uint32_t entries[ENTRIES][3] = {
      {256, 4, (uint32_t)width}, {257, 4, (uint32_t)height}, {258, 3, bits_at}, {259, 3, 1},  {262, 3, 2}, {273, 4, pixels_at},
      {277, 3, 4},               {278, 4, (uint32_t)height}, {279, 4, (uint32_t)pixels_size}, {284, 3, 1}, {338, 3, 2},  // unassociated alpha
  };
  for (int i = 0; i < ENTRIES; i++, p += 12) {
    uint32_t tag = entries[i][0], type = entries[i][1], value = entries[i][2], count = tag == 258 ? 4 : 1;
    p[0] = (uint8_t)tag, p[1] = (uint8_t)(tag >> 8), p[2] = (uint8_t)type, p[4] = (uint8_t)count;
    for (int b = 0; b < 4; b++) p[8 + b] = (uint8_t)(value >> (8 * b));
  }
  for (int i = 0; i < 4; i++) out[bits_at + i * 2] = 8;
  uint8_t *to = out + pixels_at;
  for (size_t i = 0; i < (size_t)width * height; i++, to += 4, pixels += 4) to[0] = pixels[2], to[1] = pixels[1], to[2] = pixels[0], to[3] = pixels[3];
  *data = out, *size = (int32_t)total;
  return true;
}

// MARK: public

bool hv_image_decode(const uint8_t *data, int32_t size, int32_t side, uint8_t **pixels, int32_t *width, int32_t *height) {
  *pixels = NULL;
  if (!data || size < 12) return false;
  int32_t w = 0, h = 0;
  uint8_t *decoded = NULL;
  if (data[0] == 0xFF && data[1] == 0xD8)
    decoded = decode_jpeg(data, size, side, &w, &h);
  else if (memcmp(data, "\x89PNG", 4) == 0)
    decoded = decode_png(data, size, &w, &h);
  else if (memcmp(data, "RIFF", 4) == 0 && memcmp(data + 8, "WEBP", 4) == 0)
    decoded = decode_webp(data, size, &w, &h);
  else if (memcmp(data, "II*\0", 4) == 0 || memcmp(data, "MM\0*", 4) == 0)
    decoded = decode_tiff(data, size, &w, &h);
  if (!decoded) return false;
  int32_t longest = w > h ? w : h;
  if (side > 0 && side < longest) {
    double scale = (double)side / longest;
    int32_t sw = (int32_t)lround(w * scale), sh = (int32_t)lround(h * scale);
    sw = sw < 1 ? 1 : sw, sh = sh < 1 ? 1 : sh;
    uint8_t *scaled = malloc((size_t)sw * sh * 4);
    if (!scaled) {
      free(decoded);
      return false;
    }
    hv_image_scale(decoded, w, h, w * 4, scaled, sw, sh, sw * 4);
    free(decoded);
    decoded = scaled, w = sw, h = sh;
  }
  *pixels = decoded, *width = w, *height = h;
  return true;
}

bool hv_image_encode(const uint8_t *pixels, int32_t width, int32_t height, int32_t format, float quality, uint8_t **data, int32_t *size) {
  *data = NULL;
  if (!pixels || width <= 0 || height <= 0 || !size_ok((uint64_t)width, (uint64_t)height)) return false;
  switch (format) {
    case 0: return encode_jpeg(pixels, width, height, quality, data, size);
    case 1: return encode_png(pixels, width, height, data, size);
    case 2: return encode_tiff(pixels, width, height, data, size);
    default: return false;
  }
}

/// What each target pixel takes from which source pixels along one axis, in 1/65536.
typedef struct {
  int first, count;
  uint32_t weights[];
} span;

static span **spans_of(int n, int m) {
  span **out = calloc((size_t)m, sizeof *out);
  if (!out) return NULL;
  double step = (double)n / m;
  for (int i = 0; i < m; i++) {
    double part[64 + 2];
    int first, count = 0;
    if (step >= 1) {
      double a = i * step, b = fmin(n, a + step);
      first = (int)a;
      for (int k = first; k < n && k < b; k++) {
        double piece = fmin(b, k + 1) - fmax(a, k);
        if (count < 66) part[count++] = piece;
      }
    } else {
      double c = fmin(fmax((i + 0.5) * step - 0.5, 0.0), n - 1.0);
      first = (int)c < n - 1 ? (int)c : n - 1;
      double t = c - first;
      part[count++] = 1 - t;
      if (t > 0 && first + 1 < n) part[count++] = t;
    }
    span *s = malloc(sizeof *s + sizeof(uint32_t) * (size_t)count);
    if (!s) {
      for (int k = 0; k < i; k++) free(out[k]);
      free(out);
      return NULL;
    }
    double sum = 0;
    for (int k = 0; k < count; k++) sum += part[k];
    uint32_t given = 0;
    for (int k = 0; k < count; k++) given += s->weights[k] = (uint32_t)(part[k] / sum * 65536);
    s->weights[count - 1] += 65536 - given;
    s->first = first, s->count = count;
    out[i] = s;
  }
  return out;
}

static void free_spans(span **s, int m) {
  for (int i = 0; s && i < m; i++) free(s[i]);
  free(s);
}

void hv_image_scale(const uint8_t *from, int32_t w, int32_t h, int32_t stride, uint8_t *to, int32_t tw, int32_t th, int32_t tstride) {
  if (w <= 0 || h <= 0 || tw <= 0 || th <= 0) return;
  if (w == tw && h == th) {
    for (int y = 0; y < h; y++) memmove(to + (size_t)y * tstride, from + (size_t)y * stride, (size_t)w * 4);
    return;
  }
  // A shrink of more than 64 to 1 on one axis is done in two steps, so that each span stays short.
  if ((double)w / tw > 64 || (double)h / th > 64) {
    int32_t mw = (double)w / tw > 64 ? tw * 64 : w, mh = (double)h / th > 64 ? th * 64 : h;
    if (mw > w) mw = w;
    if (mh > h) mh = h;
    uint8_t *middle = malloc((size_t)mw * mh * 4);
    if (!middle) return;
    hv_image_scale(from, w, h, stride, middle, mw, mh, mw * 4);
    hv_image_scale(middle, mw, mh, mw * 4, to, tw, th, tstride);
    free(middle);
    return;
  }
  span **across = spans_of(w, tw), **down = spans_of(h, th);
  uint16_t *cache = malloc((size_t)tw * 4 * 2 * sizeof(uint16_t));
  uint64_t *sum = malloc((size_t)tw * 4 * sizeof(uint64_t));
  if (!across || !down || !cache || !sum) goto done;
  int cached[2] = {-1, -1};
  for (int y = 0; y < th; y++) {
    memset(sum, 0, (size_t)tw * 4 * sizeof(uint64_t));
    int at = down[y]->first;
    for (int j = 0; j < down[y]->count; j++, at++) {
      uint16_t *line = cache + (size_t)(at & 1) * tw * 4;
      if (cached[at & 1] != at) {
        const uint8_t *s = from + (size_t)at * stride;
        for (int x = 0; x < tw; x++) {
          uint32_t c[4] = {0};
          const uint8_t *p = s + (size_t)across[x]->first * 4;
          for (int k = 0; k < across[x]->count; k++, p += 4)
            for (int i = 0; i < 4; i++) c[i] += p[i] * (across[x]->weights[k] >> 1);
          for (int i = 0; i < 4; i++) line[x * 4 + i] = (uint16_t)((c[i] >> 7) > 65535 ? 65535 : c[i] >> 7);
        }
        cached[at & 1] = at;
      }
      uint32_t k = down[y]->weights[j];
      for (int i = 0; i < tw * 4; i++) sum[i] += (uint64_t)line[i] * k;
    }
    uint8_t *d = to + (size_t)y * tstride;
    for (int i = 0; i < tw * 4; i++) {
      uint64_t v = (sum[i] + (1u << 23)) >> 24;
      d[i] = (uint8_t)(v > 255 ? 255 : v);
    }
  }
done:
  free_spans(across, tw), free_spans(down, th);
  free(cache), free(sum);
}

void hv_image_gray(const uint8_t *from, int32_t w, int32_t h, int32_t stride, uint8_t *to, int32_t tstride) {
  for (int y = 0; y < h; y++) {
    const uint8_t *s = from + (size_t)y * stride;
    uint8_t *d = to + (size_t)y * tstride;
    for (int x = 0; x < w; x++, s += 4) d[x] = (uint8_t)((s[0] * 4731u + s[1] * 46871u + s[2] * 13934u + 32768) >> 16);
  }
}

int32_t hv_image_changes(const uint8_t *a, const uint8_t *b, int32_t w, int32_t h, HVRect *out, int32_t most) {
  enum { TILE = 16 };
  if (w <= 0 || h <= 0) return 0;
  int cols = (w + TILE - 1) / TILE, rows = (h + TILE - 1) / TILE, n = 0;
  uint8_t *hit = calloc((size_t)cols * rows, 1);
  int *todo = malloc(sizeof(int) * (size_t)cols * rows);
  if (!hit || !todo) {
    free(hit), free(todo);
    return -1;
  }
  for (int y = 0; y < h; y++) {
    const uint8_t *p = a + (size_t)y * w * 4, *q = b + (size_t)y * w * 4;
    if (memcmp(p, q, (size_t)w * 4) == 0) continue;
    for (int c = 0; c < cols; c++) {
      uint8_t *t = &hit[(size_t)(y / TILE) * cols + c];
      int wide = w - c * TILE < TILE ? w - c * TILE : TILE;
      if (!*t) *t = memcmp(p + (size_t)c * TILE * 4, q + (size_t)c * TILE * 4, (size_t)wide * 4) != 0;
    }
  }
  // Neighbouring tiles make one rectangle.
  for (int i = 0; i < cols * rows; i++) {
    if (hit[i] != 1) continue;
    int x0 = cols, y0 = rows, x1 = 0, y1 = 0, pending = 0;
    todo[pending++] = i;
    hit[i] = 2;
    while (pending) {
      int t = todo[--pending], x = t % cols, y = t / cols;
      x0 = x < x0 ? x : x0, y0 = y < y0 ? y : y0, x1 = x > x1 ? x : x1, y1 = y > y1 ? y : y1;
      for (int dy = -1; dy <= 1; dy++)
        for (int dx = -1; dx <= 1; dx++) {
          int nx = x + dx, ny = y + dy;
          if (nx < 0 || ny < 0 || nx >= cols || ny >= rows || hit[ny * cols + nx] != 1) continue;
          hit[ny * cols + nx] = 2;
          todo[pending++] = ny * cols + nx;
        }
    }
    if (n == most) {
      n = -1;
      break;
    }
    int right = (x1 + 1) * TILE < w ? (x1 + 1) * TILE : w, bottom = (y1 + 1) * TILE < h ? (y1 + 1) * TILE : h;
    out[n++] = (HVRect){x0 * TILE, y0 * TILE, right - x0 * TILE, bottom - y0 * TILE};
  }
  free(hit), free(todo);
  return n;
}
