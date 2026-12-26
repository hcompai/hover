#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct hv_sandbox hv_sandbox;
/// Starts `program` in an AppContainer without capabilities, in a job that ends with Hover. Null when Windows refuses any part of it.
hv_sandbox *hv_sandbox_start(const uint16_t *program, uint64_t memory);
/// Waits for bytes: their count, 0 at the end of the stream.
int32_t hv_sandbox_read(hv_sandbox *box, uint8_t *out, int32_t capacity);
bool hv_sandbox_write(hv_sandbox *box, const uint8_t *bytes, int32_t count);
bool hv_sandbox_running(hv_sandbox *box);
/// Ends it if it still runs. Reads and writes under way return.
void hv_sandbox_kill(hv_sandbox *box);
/// After `hv_sandbox_kill`, once no thread reads or writes.
void hv_sandbox_free(hv_sandbox *box);
/// Removes the container's profile, when Hover is uninstalled.
void hv_sandbox_forget(void);

/// The user's own encryption (DPAPI): what is sealed opens again only for this Windows user, on this PC. False when Windows refuses;
/// the result is freed with hv_free.
bool hv_seal(const uint8_t *data, int32_t count, uint8_t **out, int32_t *size);
/// 1 opened, 0 sealed by another user or PC, -1 failed.
int32_t hv_unseal(const uint8_t *data, int32_t count, uint8_t **out, int32_t *size);
/// Only this user (and the system) may read the file or folder; nothing is inherited.
bool hv_keep_private(const uint16_t *path);
#ifdef __cplusplus
}
#endif
