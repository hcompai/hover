#include "text.h"

#include <stdlib.h>
#include <string.h>

/// The code point at `*p`, moving past it; a byte that starts no valid sequence is taken alone, as Latin-1.
static uint32_t next_utf8(const unsigned char **p, const unsigned char *end) {
  const unsigned char *s = *p;
  uint32_t c = s[0];
  int more = c >= 0xF0 && c < 0xF5 ? 3 : c >= 0xE0 ? 2 : c >= 0xC2 && c < 0xE0 ? 1 : 0;
  if (c < 0x80 || more == 0 || end - s <= more) {
    *p = s + 1;
    return c;
  }
  uint32_t v = c & (0x3F >> more);
  for (int i = 1; i <= more; i++) {
    if ((s[i] & 0xC0) != 0x80) {
      *p = s + 1;
      return c;
    }
    v = v << 6 | (s[i] & 0x3F);
  }
  if ((more == 2 && v < 0x800) || (more == 3 && (v < 0x10000 || v > 0x10FFFF)) || (v >= 0xD800 && v < 0xE000)) {
    *p = s + 1;
    return c;
  }
  *p = s + more + 1;
  return v;
}

static size_t put_utf8(char *out, uint32_t c) {
  if (c >= 0xD800 && c < 0xE000) c = 0xFFFD;
  if (c < 0x80) return out[0] = (char)c, 1;
  if (c < 0x800) return out[0] = (char)(0xC0 | c >> 6), out[1] = (char)(0x80 | (c & 0x3F)), 2;
  if (c < 0x10000) return out[0] = (char)(0xE0 | c >> 12), out[1] = (char)(0x80 | (c >> 6 & 0x3F)), out[2] = (char)(0x80 | (c & 0x3F)), 3;
  if (c > 0x10FFFF) return put_utf8(out, 0xFFFD);
  out[0] = (char)(0xF0 | c >> 18), out[1] = (char)(0x80 | (c >> 12 & 0x3F)), out[2] = (char)(0x80 | (c >> 6 & 0x3F)), out[3] = (char)(0x80 | (c & 0x3F));
  return 4;
}

wchar_t *hvx_wide_from_utf8(const char *text, size_t length) {
  wchar_t *out = malloc((length + 1) * sizeof(wchar_t));
  if (!out) return NULL;
  const unsigned char *p = (const unsigned char *)text, *end = p + length;
  size_t n = 0;
  while (p < end) out[n++] = (wchar_t)next_utf8(&p, end);
  out[n] = 0;
  return out;
}

char *hvx_utf8_from_wide(const wchar_t *text) {
  size_t count = 0;
  while (text[count]) count++;
  char *out = malloc(count * 4 + 1), *q = out;
  if (!out) return NULL;
  for (size_t i = 0; i < count; i++) q += put_utf8(q, (uint32_t)text[i]);
  *q = 0;
  return out;
}

char *hvx_utf8_from_utf16(const uint16_t *text, ptrdiff_t count, size_t *length) {
  if (count < 0)
    for (count = 0; text[count]; count++) {}
  char *out = malloc((size_t)count * 3 + 1), *q = out;
  if (!out) return NULL;
  for (ptrdiff_t i = 0; i < count; i++) {
    uint32_t c = text[i];
    if (c >= 0xD800 && c < 0xDC00 && i + 1 < count && text[i + 1] >= 0xDC00 && text[i + 1] < 0xE000) c = 0x10000 + ((c - 0xD800) << 10) + (text[++i] - 0xDC00);
    q += put_utf8(q, c);
  }
  *q = 0;
  if (length) *length = (size_t)(q - out);
  return out;
}

uint16_t *hvx_utf16_from_utf8(const char *text, size_t length, size_t *units) {
  uint16_t *out = malloc((length * 2 + 1) * sizeof(uint16_t));
  if (!out) return NULL;
  const unsigned char *p = (const unsigned char *)text, *end = p + length;
  size_t n = 0;
  while (p < end) {
    uint32_t c = next_utf8(&p, end);
    if (c >= 0x10000) {
      out[n++] = (uint16_t)(0xD800 + ((c - 0x10000) >> 10));
      out[n++] = (uint16_t)(0xDC00 + ((c - 0x10000) & 0x3FF));
    } else {
      out[n++] = (uint16_t)c;
    }
  }
  out[n] = 0;
  if (units) *units = n;
  return out;
}
