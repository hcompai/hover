// office.h on Linux: no Explorer, Start menu or COM. Strings given back are empty, never null.
#include <stdlib.h>

#include "include/office.h"

/// E_NOTIMPL, as an HRESULT.
#define HV_NOT_IMPLEMENTED ((int32_t)0x80004001u)

static uint16_t *empty(void) { return calloc(1, sizeof(uint16_t)); }

bool hv_folder_shown(uint64_t window, uint16_t **path, uint16_t **selected) {
  (void)window;
  *path = *selected = NULL;
  return false;
}
uint16_t *hv_file_kind(const uint16_t *name, bool folder) {
  (void)name, (void)folder;
  return empty();
}
int32_t hv_file_do(int32_t what, const uint16_t *path, const uint16_t *to) {
  (void)what, (void)path, (void)to;
  return HV_NOT_IMPLEMENTED;
}
bool hv_recycles(const uint16_t *path) {
  (void)path;
  return false;
}

uint16_t *hv_apps(void) { return empty(); }
bool hv_window_app(int64_t window, uint16_t *id, int32_t room) {
  (void)window;
  if (id && room > 0) id[0] = 0;
  return false;
}
bool hv_app_is(uint32_t pid, int64_t window, const uint16_t *identifier) {
  (void)pid, (void)window, (void)identifier;
  return false;
}
int64_t hv_app_open(const uint16_t *identifier) {
  (void)identifier;
  return -1;
}

hv_object *hv_excel(uint64_t window) {
  (void)window;
  return NULL;
}
bool hv_com_enter(void) { return false; }
void hv_com_leave(void) {}
int32_t hv_invoke(hv_object *object, const uint16_t *name, int32_t how, const hv_value *arguments, int32_t count, hv_value *result, uint16_t **error) {
  (void)object, (void)name, (void)how, (void)arguments, (void)count;
  if (result) *result = (hv_value){0};
  if (error) *error = NULL;
  return HV_NOT_IMPLEMENTED;
}
void hv_object_free(hv_object *object) { (void)object; }
void hv_value_free(hv_value *value) { (void)value; }
