// hv_languages without Windows' language detection: the scripts of the text first, then, for Latin letters, the most common words
// and letters of seven languages. Deterministic, and only a hint: Hover weighs it with its own guess.
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "include/words.h"
#include "text.h"

enum { EN, FR, DE, ES, IT, PT, NL, LATIN_LANGUAGES };
static const char *const latin_tags[LATIN_LANGUAGES] = {"en", "fr", "de", "es", "it", "pt", "nl"};
static const char *const common[LATIN_LANGUAGES] = {
    " the and of to is in that it for you with this are was have not be on ",
    " le la les et des est une un du que pour dans pas sur qui avec vous nous au ",
    " der die das und ist nicht ich ein eine zu den mit sie auf dem es von sich ",
    " el los las y es que una por con para del se lo como pero su al ",
    " il di che non per una sono con della gli le si da questo anche ",
    " o os as que uma um para com não por se do da em mais ao você ",
    " de het een en van is dat niet ik je op met zijn voor te er ",
};

/// The scripts counted, and the tag each stands for when it is a fifth of the letters.
enum { LATIN, CYRILLIC, GREEK, ARABIC, HEBREW, HAN, KANA, HANGUL, THAI, DEVANAGARI, SCRIPTS };
static const char *const script_tags[SCRIPTS] = {NULL, "ru", "el", "ar", "he", "zh", "ja", "ko", "th", "hi"};

static int script_of(uint32_t c) {
  if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= 0xC0 && c <= 0x24F && c != 0xD7 && c != 0xF7)) return LATIN;
  if (c >= 0x400 && c <= 0x4FF) return CYRILLIC;
  if (c >= 0x370 && c <= 0x3FF) return GREEK;
  if ((c >= 0x600 && c <= 0x6FF) || (c >= 0x750 && c <= 0x77F)) return ARABIC;
  if (c >= 0x5D0 && c <= 0x5EA) return HEBREW;
  if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)) return HAN;
  if (c >= 0x3040 && c <= 0x30FF) return KANA;
  if ((c >= 0xAC00 && c <= 0xD7AF) || (c >= 0x1100 && c <= 0x11FF)) return HANGUL;
  if (c >= 0xE00 && c <= 0xE7F) return THAI;
  if (c >= 0x900 && c <= 0x97F) return DEVANAGARI;
  return -1;
}

static uint32_t lower(uint32_t c) { return (c >= 'A' && c <= 'Z') || (c >= 0xC0 && c <= 0xDE && c != 0xD7) ? c + 32 : c; }

/// Letters that belong to one of the languages more than to the others.
static int marked_language(uint32_t c) {
  switch (c) {
    case 0xE7: case 0xE8: case 0xEA: case 0xEB: case 0xEE: case 0xEF: case 0x153: return FR;  // ç è ê ë î ï œ
    case 0xE4: case 0xF6: case 0xFC: case 0xDF: return DE;                                   // ä ö ü ß
    case 0xF1: case 0xBF: case 0xA1: return ES;                                              // ñ ¿ ¡
    case 0xE3: case 0xF5: return PT;                                                         // ã õ
    default: return -1;
  }
}

/// Counts a finished word for each language whose common words hold it.
static void score_word(const char *word, int *scores) {
  char key[72] = " ";
  strcat(strcat(key, word), " ");
  for (int l = 0; l < LATIN_LANGUAGES; l++) scores[l] += strstr(common[l], key) != NULL;
}

static void add(char *out, const char *tag) {
  if (!strstr(out, tag)) strcat(strcat(out, tag), "\n");
}

uint16_t *hv_languages(const uint16_t *text) {
  size_t length;
  char *utf8 = text ? hvx_utf8_from_utf16(text, -1, &length) : NULL;
  wchar_t *wide = utf8 ? hvx_wide_from_utf8(utf8, length) : NULL;
  free(utf8);
  char out[128] = "";
  int scripts[SCRIPTS] = {0}, letters = 0, scores[LATIN_LANGUAGES] = {0};
  bool ukrainian = false, persian = false;
  char word[64];
  size_t used = 0;
  for (const wchar_t *p = wide; p && *p; p++) {
    uint32_t c = lower((uint32_t)*p);
    int s = script_of(c);
    if (s >= 0) scripts[s]++, letters++;
    ukrainian |= c == 0x456 || c == 0x457 || c == 0x454 || c == 0x491;
    persian |= c == 0x67E || c == 0x686 || c == 0x698 || c == 0x6AF;
    int marked = marked_language(c);
    if (marked >= 0) scores[marked]++;
    // Latin words, kept in UTF-8 between spaces to be looked up.
    if (s == LATIN && used + 4 < sizeof word - 2) {
      if (c < 0x80) word[used++] = (char)c;
      else if (c < 0x800) word[used++] = (char)(0xC0 | c >> 6), word[used++] = (char)(0x80 | (c & 0x3F));
    }
    if (used && (s != LATIN || !p[1])) {
      word[used] = 0, used = 0;
      score_word(word, scores);
    }
  }
  free(wide);
  for (int s = 1; s < SCRIPTS && letters; s++) {
    if (scripts[s] * 5 < letters) continue;
    if (s == HAN && scripts[KANA]) continue;  // kanji among kana: Japanese
    add(out, s == CYRILLIC && ukrainian ? "uk" : s == ARABIC && persian ? "fa" : script_tags[s]);
  }
  if (letters && scripts[LATIN] * 5 >= letters) {
    int best = 0;
    for (int l = 0; l < LATIN_LANGUAGES; l++) best = scores[l] > best ? scores[l] : best;
    for (int l = 0; l < LATIN_LANGUAGES && best; l++)
      if (scores[l] * 2 >= best) add(out, latin_tags[l]);
  }
  return hvx_utf16_from_utf8(out, strlen(out), NULL);
}
