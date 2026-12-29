// sandbox.h on Linux: no AppContainer and no DPAPI; Hover's callers treat each failure as "refused".
#include <stddef.h>

#include "include/sandbox.h"

hv_sandbox *hv_sandbox_start(const uint16_t *program, uint64_t memory) {
  (void)program, (void)memory;
  return NULL;
}
int32_t hv_sandbox_read(hv_sandbox *box, uint8_t *out, int32_t capacity) {
  (void)box, (void)out, (void)capacity;
  return 0;
}
bool hv_sandbox_write(hv_sandbox *box, const uint8_t *bytes, int32_t count) {
  (void)box, (void)bytes, (void)count;
  return false;
}
bool hv_sandbox_running(hv_sandbox *box) {
  (void)box;
  return false;
}
void hv_sandbox_kill(hv_sandbox *box) { (void)box; }
void hv_sandbox_free(hv_sandbox *box) { (void)box; }
void hv_sandbox_forget(void) {}

bool hv_seal(const uint8_t *data, int32_t count, uint8_t **out, int32_t *size) {
  (void)data, (void)count;
  *out = NULL, *size = 0;
  return false;
}
int32_t hv_unseal(const uint8_t *data, int32_t count, uint8_t **out, int32_t *size) {
  (void)data, (void)count;
  *out = NULL, *size = 0;
  return -1;
}
bool hv_keep_private(const uint16_t *path) {
  (void)path;
  return false;
}
