#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// Whose signature a program carries, when Windows trusts it: the full name on the certificate. False when there is none, when the file
/// was changed since, or when the certificate is not one Windows trusts. `online`: also asks whether it was withdrawn, and without an
/// answer the program is not trusted.
bool hv_signer(const uint16_t *file, bool online, uint16_t *name, int32_t room);
/// The version a program says it is, "1.2.3.4". False when it says none.
bool hv_version(const uint16_t *file, uint16_t *version, int32_t room);
/// Keeps a file as it is while it is open: no other program can write to it, move it or delete it. 0 when it cannot be.
int64_t hv_freeze(const uint16_t *file);
void hv_thaw(int64_t frozen);

#ifdef __cplusplus
}
#endif
