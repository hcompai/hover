#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// Mono samples from the microphone, on the capture thread; null once it stopped by itself.
typedef void (*hv_mic_heard)(void *context, const float *samples, int32_t count);
typedef struct hv_mic hv_mic;
enum { HV_MIC_RATE = 16000 };
enum { HV_MIC_OK = 0, HV_MIC_DENIED = 1, HV_MIC_NONE = 2, HV_MIC_NO_ECHO = 3, HV_MIC_FAILED = 4 };
/// Opens the default microphone. With `echo`, what the PC plays is taken out of it, or it does not open.
hv_mic *hv_mic_open(bool echo, hv_mic_heard heard, void *context, int32_t *status);
/// No call to `heard` after this returns.
void hv_mic_close(hv_mic *mic);
/// The default microphone's identifier, in UTF-16; its length, 0 without one.
int32_t hv_mic_id(uint16_t *out, int32_t capacity);
/// What the privacy settings say: 1 when desktop apps may use the device ("microphone" or "webcam").
bool hv_privacy_allows(const char *device);

typedef struct hv_player hv_player;
/// Called on the playing thread each time a piece given to `hv_player_play` has been heard.
typedef void (*hv_player_done)(void *context);
hv_player *hv_player_open(int32_t rate, hv_player_done done, void *context);
bool hv_player_play(hv_player *player, const float *samples, int32_t count);
/// Drops what is queued, without calling `done` for it.
void hv_player_flush(hv_player *player);
void hv_player_close(hv_player *player);

/// The default output's volume, 0 to 1; negative without one.
float hv_volume(void);
bool hv_set_volume(float level);
/// 1 or 0; negative without an output.
int32_t hv_muted(void);
bool hv_set_muted(bool on);

typedef struct hv_voice hv_voice;
typedef void (*hv_voice_done)(void *context, uint32_t id, bool finished);
hv_voice *hv_voice_open(hv_voice_done done, void *context);
/// Speaks after what is already being said. `language`: "fr-FR", or null for the user's voice. `rate`: -10 to 10.
void hv_voice_say(hv_voice *voice, uint32_t id, const uint16_t *text, const char *language, int32_t rate);
void hv_voice_stop(hv_voice *voice);
void hv_voice_close(hv_voice *voice);
#ifdef __cplusplus
}
#endif
