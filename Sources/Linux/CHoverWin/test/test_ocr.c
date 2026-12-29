// hv_image_text draws words that hv_ocr then reads back: words, boxes, lines, languages, and several readers at once.
#define _GNU_SOURCE
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wchar.h>

#include "image.h"

enum { W = 420, H = 120 };
static uint8_t *page;

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static HVWord *find(HVWord *words, int n, const wchar_t *text) {
  for (int i = 0; i < n; i++)
    if (wcscmp(words[i].text, text) == 0) return &words[i];
  return NULL;
}

static void read_page(const wchar_t *const *languages, bool verbose) {
  HVWord *words;
  double start = now();
  int n = hv_ocr(page, W, H, languages, &words);
  if (verbose) {
    printf("  %d words in %.0f ms:", n, (now() - start) * 1000);
    for (int i = 0; i < n; i++) printf(" %ls(%d)", words[i].text, words[i].line);
    printf("\n");
  }
  assert(n >= 5);
  HVWord *save = find(words, n, L"Save"), *file = find(words, n, L"document"), *open = find(words, n, L"Open");
  assert(save && file && open);
  assert(save->line == 0 && open->line == 1);
  // "Save" was drawn at (20, 20), 18 pixels high.
  assert(save->x > 15 && save->x < 25 && save->y > 18 && save->y < 32 && save->width > 25 && save->width < 60 && save->height > 8 && save->height < 22);
  assert(open->y > save->y + 30);
  hv_image_free(words);
}

static void *reader(void *unused) {
  (void)unused;
  const wchar_t *const english[] = {L"en-US", NULL};
  for (int i = 0; i < 3; i++) read_page(english, false);
  return NULL;
}

int main(void) {
  page = malloc(W * H * 4);
  memset(page, 255, W * H * 4);
  int wide = hv_image_text(page, W, H, L"Save the document", 20, 20, 18, false, 0x202020);
  assert(wide > 100 && wide < 250);
  assert(hv_image_text(NULL, 1, 1, L"Save the document", 0, 0, 18, false, 0) == wide);
  assert(hv_image_text(NULL, 1, 1, L"Save the document", 0, 0, 18, true, 0) >= wide);
  hv_image_text(page, W, H, L"Open Recent Files", 20, 70, 18, true, 0x000080);
  for (int i = 0; i < W * H; i++) assert(page[i * 4 + 3] == 255);

  const wchar_t *const english[] = {L"en-US", NULL}, *const french[] = {L"fr-FR", L"en", NULL}, *const unknown[] = {L"xx-YY", NULL};
  read_page(english, true);
  read_page(english, true);  // the engine is kept: much faster
  read_page(french, true);
  read_page(unknown, true);
  read_page(NULL, true);

  pthread_t threads[4];
  double start = now();
  for (int i = 0; i < 4; i++) pthread_create(&threads[i], NULL, reader, NULL);
  for (int i = 0; i < 4; i++) pthread_join(threads[i], NULL);
  printf("  12 reads on 4 threads in %.0f ms\n", (now() - start) * 1000);

  HVWord *words = (HVWord *)1;
  uint8_t blank[64 * 64 * 4];
  memset(blank, 255, sizeof blank);
  assert(hv_ocr(blank, 64, 64, english, &words) == 0 && words == NULL);
  free(page);
  return 0;
}
