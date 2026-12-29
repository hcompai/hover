// neural.h on Linux: no voice activity detection or speech recognition.
#include <math.h>
#include <stdio.h>

#include "include/neural.h"

hv_vad *hv_vad_open(const uint8_t *weights, int64_t size) {
  (void)weights, (void)size;
  return NULL;
}
void hv_vad_close(hv_vad *vad) { (void)vad; }
float hv_vad_hear(hv_vad *vad, const float *audio, float *memory) {
  (void)vad, (void)audio, (void)memory;
  return NAN;
}

hv_asr *hv_asr_open(const uint16_t *library, const uint16_t *folder, char *error, int32_t capacity) {
  (void)library, (void)folder;
  if (error && capacity > 0) snprintf(error, (size_t)capacity, "speech recognition is not available on Linux");
  return NULL;
}
void hv_asr_close(hv_asr *asr) { (void)asr; }
int32_t hv_asr_read(hv_asr *asr, const float *samples, int32_t count, const uint8_t *allowed, int32_t vocabulary, int32_t *tokens, int32_t capacity) {
  (void)asr, (void)samples, (void)count, (void)allowed, (void)vocabulary, (void)tokens, (void)capacity;
  return -1;
}
