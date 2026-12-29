// trust.h on Linux: no Authenticode, no version resources, no file locks; Hover's updater refuses what it cannot check.
#include "include/trust.h"

bool hv_signer(const uint16_t *file, bool online, uint16_t *name, int32_t room) {
  (void)file, (void)online;
  if (name && room > 0) name[0] = 0;
  return false;
}
bool hv_version(const uint16_t *file, uint16_t *version, int32_t room) {
  (void)file;
  if (version && room > 0) version[0] = 0;
  return false;
}
int64_t hv_freeze(const uint16_t *file) {
  (void)file;
  return 0;
}
void hv_thaw(int64_t frozen) { (void)frozen; }
