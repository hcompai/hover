#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Strings are UTF-16 and end with a zero; those given back are freed with hv_free.

/// The folder an Explorer window shows (its tab in front), and the names selected there, one a line. 0 for the desktop. False when it
/// shows no folder of files (This PC, a search, the recycle bin).
bool hv_folder_shown(uint64_t window, uint16_t **path, uint16_t **selected);
/// "PDF Document", for a name.
uint16_t *hv_file_kind(const uint16_t *name, bool folder);
enum { HV_FILE_MOVE = 1, HV_FILE_RENAME, HV_FILE_RECYCLE };
/// Through the shell, as from Explorer, where it can be undone; shows nothing, replaces nothing. `to`: the folder, or the new name.
/// An HRESULT.
int32_t hv_file_do(int32_t what, const uint16_t *path, const uint16_t *to);
/// Whether what is deleted from this disk goes to a recycle bin.
bool hv_recycles(const uint16_t *path);

/// The Start menu's apps, one a line: name, identifier, program (empty for a store app), between tabs.
uint16_t *hv_apps(void);
/// The app a window says it belongs to, as the taskbar groups it. False when it says none.
bool hv_window_app(int64_t window, uint16_t *id, int32_t room);
/// Whether a program, or one of its windows, is this app of the Start menu.
bool hv_app_is(uint32_t pid, int64_t window, const uint16_t *identifier);
/// Opens one of them, by its identifier. Its process when Windows says it, 0 when it does not, -1 when it did not open.
int64_t hv_app_open(const uint16_t *identifier);

// COM automation, for Excel.
typedef struct hv_object hv_object;
enum { HV_V_EMPTY = 0, HV_V_NUMBER, HV_V_BOOL, HV_V_TEXT, HV_V_DATE, HV_V_OBJECT, HV_V_GRID, HV_V_ERROR };
typedef struct hv_value {
  int32_t kind;
  double number;
  uint16_t *text;
  hv_object *object;
  struct hv_value *cells;  // rows * columns of them, row after row
  int32_t rows, columns;
} hv_value;
/// The Excel that has this window, never one that is started. On a thread that called hv_com_enter.
hv_object *hv_excel(uint64_t window);
bool hv_com_enter(void);
void hv_com_leave(void);
enum { HV_GET = 2, HV_CALL = 1, HV_PUT = 4 };
/// An HRESULT; `error` gets the program's own words, or null.
int32_t hv_invoke(hv_object *object, const uint16_t *name, int32_t how, const hv_value *arguments, int32_t count, hv_value *result, uint16_t **error);
void hv_object_free(hv_object *object);
void hv_value_free(hv_value *value);
#ifdef __cplusplus
}
#endif
