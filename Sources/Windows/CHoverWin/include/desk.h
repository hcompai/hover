#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { HV_INPUT_KEY = 1, HV_INPUT_MOVE, HV_INPUT_LEFT, HV_INPUT_RIGHT, HV_INPUT_OTHER, HV_INPUT_WHEEL, HV_INPUT_HWHEEL };
typedef struct {
  int32_t kind;
  bool down;
  bool extended;
  uint16_t vk, scan;
  int32_t x, y, dx, dy;
  int32_t wheel;  // 120 a notch
  int64_t tag;    // dwExtraInfo: Hover's own events carry its mark
  bool own;       // it goes to one of Hover's own windows
} hv_input;
typedef void (*hv_input_seen)(void *context, const hv_input *input);
typedef struct hv_watch hv_watch;
/// The user's keys and mouse, in every program, on a thread of its own; nothing is held back. Null when Windows refuses.
hv_watch *hv_watch_start(hv_input_seen seen, void *context);
/// No call to `seen` after this returns.
void hv_watch_stop(hv_watch *watch);

/// The clipboard. Formats are named as Windows names them: "#13" for a standard one, else the registered name. What is given back is
/// freed with hv_free.
uint32_t hv_clip_count(void);
bool hv_clip_clear(void);
bool hv_clip_put(const char *format, const uint8_t *data, int32_t count);
bool hv_clip_get(const char *format, uint8_t **data, int32_t *count);
/// The formats there now, one a line; those Windows makes from another one are left out.
bool hv_clip_formats(char **names, int32_t *count);

/// One picture from the default camera, after `settle` seconds: BGRA, freed with hv_image_free. 0 when it worked, 1 denied, 2 no camera,
/// 3 no picture.
int32_t hv_camera(double settle, uint8_t **pixels, int32_t *width, int32_t *height);
#ifdef __cplusplus
}
#endif
