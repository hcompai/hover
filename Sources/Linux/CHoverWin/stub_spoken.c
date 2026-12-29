// spoken.h on Linux: Hover's own windows are not exposed to a screen reader.
#include "include/spoken.h"

void hv_spoken_open(int64_t window, hv_spoken_source source) { (void)window, (void)source; }
int64_t hv_spoken_answer(int64_t window, uint64_t w, int64_t l) {
  (void)window, (void)w, (void)l;
  return 0;
}
void hv_spoken_changed(int64_t window, bool focus) { (void)window, (void)focus; }
void hv_spoken_say(int64_t window, const uint16_t *words) { (void)window, (void)words; }
void hv_spoken_close(int64_t window) { (void)window; }
