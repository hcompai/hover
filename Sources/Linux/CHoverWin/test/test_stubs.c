// Links every header's functions and checks the "unavailable" answers Hover's callers rely on.
#include <assert.h>
#include <math.h>
#include <stdlib.h>

#include "audio.h"
#include "ax.h"
#include "canvas.h"
#include "desk.h"
#include "neural.h"
#include "office.h"
#include "sandbox.h"
#include "spoken.h"
#include "trust.h"

int main(void) {
  int32_t status = -1;
  assert(!hv_mic_open(false, NULL, NULL, &status) && status == HV_MIC_NONE);
  assert(hv_volume() < 0 && hv_muted() < 0 && !hv_player_open(24000, NULL, NULL) && !hv_voice_open(NULL, NULL));
  assert(isnan(hv_vad_hear(NULL, NULL, NULL)) && !hv_vad_open(NULL, 0));
  char error[64];
  assert(!hv_asr_open(NULL, NULL, error, sizeof error) && error[0]);
  uint16_t *apps = hv_apps();
  assert(apps && apps[0] == 0);
  hv_free(apps);
  assert(hv_app_open(NULL) == -1 && !hv_com_enter());
  assert(!hv_sandbox_start(NULL, 0) && hv_freeze(NULL) == 0);
  assert(hv_spoken_answer(0, 0, 0) == 0 && hv_menu_pick(NULL, 0, 0, 0, NULL, false) == 0);
  assert(!hv_text_make(NULL, 0, NULL, 0, 0, 0, 0, 0) && !hv_picture_begin(10, 10) && !hv_stage_make(1));
  uint8_t *pixels;
  int32_t w, h;
  assert(hv_camera(0, &pixels, &w, &h) == 2);
  hv_watch *watch = hv_watch_start(NULL, NULL);
  assert(watch);
  hv_watch_stop(watch);

  // A unit square with a cubic bulging to x = 1.75 on its right side.
  uint8_t verbs[] = {0, 1, 2, 1, 3};
  float points[] = {0, 0, 1, 0, 2, 0, 2, 1, 1, 1, 0, 1};
  float box[4];
  assert(hv_path_bounds((hv_path){verbs, 5, points}, box));
  assert(box[0] == 0 && box[1] == 0 && fabsf(box[2] - 1.75f) < 1e-4 && box[3] == 1);
  return 0;
}
