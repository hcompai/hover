// hv_languages: scripts, and common words for Latin text.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ax.h"
#include "words.h"

/// The languages for a UTF-8 text, as UTF-8 again (ASCII tags only).
static void check(const char *utf8, const char *wanted) {
  // Builds UTF-16 by hand: the texts here stay in the Basic Multilingual Plane.
  uint16_t units[512];
  size_t n = 0;
  for (const unsigned char *p = (const unsigned char *)utf8; *p;) {
    uint32_t c = *p++;
    if (c >= 0xE0) c = (c & 15) << 12 | (p[0] & 63u) << 6 | (p[1] & 63u), p += 2;
    else if (c >= 0xC0) c = (c & 31) << 6 | (*p++ & 63u);
    units[n++] = (uint16_t)c;
  }
  units[n] = 0;
  uint16_t *found = hv_languages(units);
  char got[64];
  size_t i = 0;
  for (; found[i] && i < sizeof got - 1; i++) got[i] = (char)found[i];
  got[i] = 0;
  hv_free(found);
  if (strcmp(got, wanted) != 0) printf("  \"%s\": got \"%s\", wanted \"%s\"\n", utf8, got, wanted);
  assert(strcmp(got, wanted) == 0);
}

int main(void) {
  check("The quick brown fox is in the garden with you", "en\n");
  check("Le chat est dans la maison avec les enfants", "fr\n");
  check("Der Hund ist nicht in dem Garten, über alles", "de\n");
  check("El niño está en la casa con los amigos", "es\n");
  check("Il gatto non è sulla tavola, questo è per gli amici", "it\n");
  check("Het is niet een probleem voor mij", "nl\n");
  check("Привет, как дела?", "ru\n");
  check("Привіт, як справи? Це їжа", "uk\n");
  check("東京は日本の首都です", "ja\n");
  check("我们今天去公园", "zh\n");
  check("안녕하세요 반갑습니다", "ko\n");
  check("Καλημέρα κόσμε", "el\n");
  check("12345 !!!", "");
  check("", "");
  return 0;
}
