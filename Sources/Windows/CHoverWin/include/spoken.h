#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// What a screen reader finds in a window that Hover draws itself. Everything happens on the thread of the window.

enum { HV_SPOKEN_TEXT = 0, HV_SPOKEN_BUTTON = 1, HV_SPOKEN_TOGGLE = 2, HV_SPOKEN_FIELD = 3, HV_SPOKEN_LINK = 4 };
typedef struct {
  int32_t kind;
  /// In pixels of the desktop.
  double x, y, width, height;
  bool on, enabled, focused, secret;
  const uint16_t *name, *value;
} hv_spoken;
typedef void (*hv_spoken_sink)(void *to, const hv_spoken *item);
typedef struct {
  /// Gives each thing there is now, in the order of reading.
  void (*list)(int64_t window, hv_spoken_sink sink, void *to);
  /// Presses it, or gives it the keyboard.
  void (*act)(int64_t window, int32_t index, bool focus);
} hv_spoken_source;

/// Before anything else, for a window that has just been made.
void hv_spoken_open(int64_t window, hv_spoken_source source);
/// The answer to WM_GETOBJECT; 0 when the question is not for it.
int64_t hv_spoken_answer(int64_t window, uint64_t w, int64_t l);
/// The keyboard went to another thing, or the window shows others.
void hv_spoken_changed(int64_t window, bool focus);
/// Something that has just come up is read aloud, by whoever uses a screen reader.
void hv_spoken_say(int64_t window, const uint16_t *words);
void hv_spoken_close(int64_t window);

#ifdef __cplusplus
}
#endif
