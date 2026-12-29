// hv_image_text with FreeType, in the sans-serif font fontconfig picks (Segoe UI's stand-in). `size` is the height of the em, as
// CreateFontW(-size) takes it; `y` is the top of the line, the baseline lies the font's ascent below it.
#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "include/image.h"

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;  // FreeType faces serve one thread at a time
static FT_Library library;
static FT_Face faces[2];  // regular, bold
static bool looked[2];

static FT_Face face_for(bool bold) {
  if (looked[bold]) return faces[bold];
  looked[bold] = true;
  if (!library && FT_Init_FreeType(&library)) return NULL;
  if (!FcInit()) return NULL;
  FcPattern *wanted = FcPatternBuild(NULL, FC_FAMILY, FcTypeString, "Segoe UI", FC_FAMILY, FcTypeString, "sans-serif", FC_WEIGHT, FcTypeInteger,
                                     bold ? FC_WEIGHT_BOLD : FC_WEIGHT_REGULAR, (char *)NULL);
  if (!wanted) return NULL;
  FcConfigSubstitute(NULL, wanted, FcMatchPattern);
  FcDefaultSubstitute(wanted);
  FcResult result;
  FcPattern *found = FcFontMatch(NULL, wanted, &result);
  FcChar8 *file = NULL;
  int index = 0;
  if (found && FcPatternGetString(found, FC_FILE, 0, &file) == FcResultMatch) {
    FcPatternGetInteger(found, FC_INDEX, 0, &index);
    if (FT_New_Face(library, (const char *)file, index, &faces[bold])) faces[bold] = NULL;
  }
  if (found) FcPatternDestroy(found);
  FcPatternDestroy(wanted);
  return faces[bold];
}

static void blend(uint8_t *pixels, int32_t w, int32_t h, const FT_Bitmap *b, int left, int top, uint32_t rgb) {
  uint8_t color[3] = {(uint8_t)(rgb & 255), (uint8_t)(rgb >> 8 & 255), (uint8_t)(rgb >> 16 & 255)};
  for (unsigned y = 0; y < b->rows; y++) {
    int py = top + (int)y;
    if (py < 0 || py >= h) continue;
    for (unsigned x = 0; x < b->width; x++) {
      int px = left + (int)x;
      if (px < 0 || px >= w) continue;
      unsigned a = b->buffer[y * b->pitch + x];
      uint8_t *p = pixels + ((size_t)py * w + px) * 4;
      for (int c = 0; c < 3; c++) p[c] = (uint8_t)((color[c] * a + p[c] * (255 - a) + 127) / 255);
    }
  }
}

int32_t hv_image_text(uint8_t *pixels, int32_t w, int32_t h, const wchar_t *text, int32_t x, int32_t y, int32_t size, bool bold, uint32_t rgb) {
  if (!text || size <= 0 || w <= 0 || h <= 0) return 0;
  pthread_mutex_lock(&lock);
  FT_Face face = face_for(bold);
  if (!face || FT_Set_Pixel_Sizes(face, 0, (FT_UInt)size)) {
    pthread_mutex_unlock(&lock);
    return 0;
  }
  int baseline = y + (int)((face->size->metrics.ascender + 63) >> 6);
  FT_Pos pen = 0;  // 26.6
  FT_UInt before = 0;
  for (const wchar_t *c = text; *c; c++) {
    FT_UInt glyph = FT_Get_Char_Index(face, (FT_ULong)*c);
    if (before && glyph && FT_HAS_KERNING(face)) {
      FT_Vector k;
      if (!FT_Get_Kerning(face, before, glyph, FT_KERNING_DEFAULT, &k)) pen += k.x;
    }
    if (FT_Load_Glyph(face, glyph, pixels ? FT_LOAD_RENDER : FT_LOAD_DEFAULT)) continue;
    if (pixels) blend(pixels, w, h, &face->glyph->bitmap, x + (int)((pen + 32) >> 6) + face->glyph->bitmap_left, baseline - face->glyph->bitmap_top, rgb);
    pen += face->glyph->advance.x;
    before = glyph;
  }
  pthread_mutex_unlock(&lock);
  if (pixels)
    for (size_t i = 0; i < (size_t)w * h; i++) pixels[i * 4 + 3] = 255;
  return (int32_t)((pen + 32) >> 6);
}
