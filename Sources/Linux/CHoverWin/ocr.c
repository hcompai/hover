// hv_ocr over Tesseract's C API. Engines are kept and reused, one per language and per call under way, since each costs a few hundred
// milliseconds to start and serves one thread at a time. Like Windows, the first language of the list that Tesseract has is read,
// else English. Small pictures are read at twice their size, which Tesseract reads far better.
#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tesseract/capi.h>
#include <unistd.h>

#include "include/image.h"
#include "text.h"

enum { MOST_ENGINES = 16, ENLARGED_UP_TO = 1200 * 1200, LOWEST_CONFIDENCE = 30 };

typedef struct {
  char language[16];
  TessBaseAPI *api;
  bool busy;
} engine;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static engine engines[MOST_ENGINES];

/// BCP-47 language to Tesseract's name for it.
static const char *const names[][2] = {
    {"en", "eng"},     {"fr", "fra"},     {"de", "deu"},     {"es", "spa"},     {"it", "ita"},     {"pt", "por"},     {"nl", "nld"},
    {"sv", "swe"},     {"da", "dan"},     {"nb", "nor"},     {"no", "nor"},     {"nn", "nor"},     {"fi", "fin"},     {"pl", "pol"},
    {"cs", "ces"},     {"sk", "slk"},     {"hu", "hun"},     {"ro", "ron"},     {"tr", "tur"},     {"el", "ell"},     {"ru", "rus"},
    {"uk", "ukr"},     {"bg", "bul"},     {"ar", "ara"},     {"he", "heb"},     {"hi", "hin"},     {"th", "tha"},     {"vi", "vie"},
    {"id", "ind"},     {"ja", "jpn"},     {"ko", "kor"},     {"zh-hant", "chi_tra"}, {"zh-tw", "chi_tra"}, {"zh-hk", "chi_tra"}, {"zh", "chi_sim"},
};

static const char *tessdata(void) {
  static const char *const places[] = {"/usr/share/tesseract-ocr/5/tessdata", "/usr/share/tesseract-ocr/4.00/tessdata", "/usr/share/tessdata"};
  const char *own = getenv("TESSDATA_PREFIX");
  if (own) return own;
  for (size_t i = 0; i < sizeof places / sizeof *places; i++)
    if (access(places[i], R_OK) == 0) return places[i];
  return NULL;
}

static bool installed(const char *language) {
  const char *folder = tessdata();
  char path[512];
  snprintf(path, sizeof path, "%s/%s.traineddata", folder ? folder : ".", language);
  return access(path, R_OK) == 0;
}

/// Tesseract's name for a tag such as "fr-FR", when it has that language.
static const char *language_of(const wchar_t *tag) {
  char *utf8 = hvx_utf8_from_wide(tag);
  if (!utf8) return NULL;
  for (char *c = utf8; *c; c++) *c = *c == '_' ? '-' : (char)(*c >= 'A' && *c <= 'Z' ? *c + 32 : *c);
  const char *found = NULL;
  for (size_t i = 0; i < sizeof names / sizeof *names && !found; i++) {
    size_t n = strlen(names[i][0]);
    if (strncmp(utf8, names[i][0], n) == 0 && (utf8[n] == 0 || utf8[n] == '-')) found = names[i][1];
  }
  // Chinese written in Traditional characters may be tagged by script only.
  if (found && strcmp(found, "chi_sim") == 0 && strstr(utf8, "-hant")) found = "chi_tra";
  free(utf8);
  return found && installed(found) ? found : NULL;
}

static engine *take(const char *language) {
  pthread_mutex_lock(&lock);
  engine *free_slot = NULL;
  for (int i = 0; i < MOST_ENGINES; i++) {
    engine *e = &engines[i];
    if (e->api && !e->busy && strcmp(e->language, language) == 0) {
      e->busy = true;
      pthread_mutex_unlock(&lock);
      return e;
    }
    if (!e->api && !e->busy && !free_slot) free_slot = e;
  }
  if (free_slot) free_slot->busy = true;
  pthread_mutex_unlock(&lock);
  if (!free_slot) return NULL;
  TessBaseAPI *api = TessBaseAPICreate();
  if (api && TessBaseAPIInit3(api, NULL, language) != 0) {
    TessBaseAPIDelete(api);
    api = NULL;
  }
  if (api) TessBaseAPISetPageSegMode(api, PSM_AUTO);
  pthread_mutex_lock(&lock);
  free_slot->api = api;
  snprintf(free_slot->language, sizeof free_slot->language, "%s", language);
  if (!api) free_slot->busy = false;
  pthread_mutex_unlock(&lock);
  return api ? free_slot : NULL;
}

static void give_back(engine *e) {
  TessBaseAPIClear(e->api);
  pthread_mutex_lock(&lock);
  e->busy = false;
  pthread_mutex_unlock(&lock);
}

/// Reads the words of the gray picture that the engine was given.
static int32_t words_of(TessBaseAPI *api, double scale, HVWord **out) {
  if (TessBaseAPIRecognize(api, NULL) != 0) return -1;
  TessResultIterator *it = TessBaseAPIGetIterator(api);
  if (!it) return 0;
  TessPageIterator *page = TessResultIteratorGetPageIterator(it);
  int32_t count = 0, room = 0, line = -1;
  HVWord *words = NULL;
  do {
    if (TessPageIteratorIsAtBeginningOf(page, RIL_TEXTLINE)) line++;
    char *text = TessResultIteratorGetUTF8Text(it, RIL_WORD);
    int left, top, right, bottom;
    bool kept = text && *text && TessResultIteratorConfidence(it, RIL_WORD) >= LOWEST_CONFIDENCE &&
                TessPageIteratorBoundingBox(page, RIL_WORD, &left, &top, &right, &bottom);
    if (kept && count == room) {
      HVWord *grown = realloc(words, sizeof(HVWord) * (size_t)(room = room ? room * 2 : 64));
      if (!grown) kept = false, room = count;
      else words = grown;
    }
    if (kept) {
      HVWord *w = &words[count++];
      memset(w, 0, sizeof *w);
      wchar_t *wide = hvx_wide_from_utf8(text, strlen(text));
      for (int i = 0; wide && wide[i] && i < 255; i++) w->text[i] = wide[i];
      free(wide);
      w->line = line < 0 ? 0 : line;
      w->x = (float)(left / scale), w->y = (float)(top / scale), w->width = (float)((right - left) / scale), w->height = (float)((bottom - top) / scale);
    }
    TessDeleteText(text);
  } while (TessResultIteratorNext(it, RIL_WORD));
  TessResultIteratorDelete(it);
  *out = words;
  return count;
}

int32_t hv_ocr(const uint8_t *pixels, int32_t width, int32_t height, const wchar_t *const *languages, HVWord **out) {
  *out = NULL;
  if (!pixels || width <= 0 || height <= 0) return -1;
  const char *language = NULL;
  for (const wchar_t *const *l = languages; l && *l && !language; l++) language = language_of(*l);
  engine *e = take(language ? language : "eng");
  if (!e) return -1;
  double scale = (int64_t)width * height <= ENLARGED_UP_TO ? 2 : 1;
  int32_t w = (int32_t)(width * scale), h = (int32_t)(height * scale);
  uint8_t *color = scale == 1 ? NULL : malloc((size_t)w * h * 4), *gray = malloc((size_t)w * h);
  int32_t count = -1;
  if (gray && (scale == 1 || color)) {
    if (color) hv_image_scale(pixels, width, height, width * 4, color, w, h, w * 4);
    hv_image_gray(color ? color : pixels, w, h, w * 4, gray, w);
    TessBaseAPISetImage(e->api, gray, w, h, 1, w);
    TessBaseAPISetSourceResolution(e->api, (int)(96 * scale));
    count = words_of(e->api, scale, out);
  }
  free(color), free(gray);
  give_back(e);
  return count;
}
