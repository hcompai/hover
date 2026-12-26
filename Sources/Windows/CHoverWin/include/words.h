#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// The languages Windows thinks a text may be in, in no order, one a line ("fr\nit\n"). Nothing leaves the PC.
uint16_t *hv_languages(const uint16_t *text);
#ifdef __cplusplus
}
#endif
