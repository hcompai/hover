// audio.h on Linux: no microphone, speaker or voice. Each call takes Hover's "unavailable" path.
#include <math.h>
#include <stddef.h>

#include "include/audio.h"

hv_mic *hv_mic_open(bool echo, hv_mic_heard heard, void *context, int32_t *status) {
  (void)echo, (void)heard, (void)context;
  if (status) *status = HV_MIC_NONE;
  return NULL;
}
void hv_mic_close(hv_mic *mic) { (void)mic; }
int32_t hv_mic_id(uint16_t *out, int32_t capacity) {
  if (out && capacity > 0) out[0] = 0;
  return 0;
}
bool hv_privacy_allows(const char *device) {
  (void)device;
  return false;
}

hv_player *hv_player_open(int32_t rate, hv_player_done done, void *context) {
  (void)rate, (void)done, (void)context;
  return NULL;
}
bool hv_player_play(hv_player *player, const float *samples, int32_t count) {
  (void)player, (void)samples, (void)count;
  return false;
}
void hv_player_flush(hv_player *player) { (void)player; }
void hv_player_close(hv_player *player) { (void)player; }

float hv_volume(void) { return -1; }
bool hv_set_volume(float level) {
  (void)level;
  return false;
}
int32_t hv_muted(void) { return -1; }
bool hv_set_muted(bool on) {
  (void)on;
  return false;
}

hv_voice *hv_voice_open(hv_voice_done done, void *context) {
  (void)done, (void)context;
  return NULL;
}
void hv_voice_say(hv_voice *voice, uint32_t id, const uint16_t *text, const char *language, int32_t rate) {
  (void)voice, (void)id, (void)text, (void)language, (void)rate;
}
void hv_voice_stop(hv_voice *voice) { (void)voice; }
void hv_voice_close(hv_voice *voice) { (void)voice; }
