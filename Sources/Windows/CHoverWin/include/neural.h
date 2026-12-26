#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct hv_vad hv_vad;
/// Silero VAD at 16 kHz, from the weights of Resources/SileroVAD.mlmodelc (its weight.bin).
hv_vad *hv_vad_open(const uint8_t *weights, int64_t size);
void hv_vad_close(hv_vad *vad);
/// `audio`: 576 samples. `memory`: 256 values, replaced by what it remembers now. The probability of speech; NaN when it failed.
float hv_vad_hear(hv_vad *vad, const float *audio, float *memory);

typedef struct hv_asr hv_asr;
/// Parakeet TDT through ONNX Runtime. `library`: the full path of onnxruntime.dll, `folder`: the models. UTF-16.
hv_asr *hv_asr_open(const uint16_t *library, const uint16_t *folder, char *error, int32_t capacity);
void hv_asr_close(hv_asr *asr);
/// The tokens of at most 15 s of 16 kHz audio, among those `allowed` (one byte a token); their count, -1 when it failed.
int32_t hv_asr_read(hv_asr *asr, const float *samples, int32_t count, const uint8_t *allowed, int32_t vocabulary, int32_t *tokens, int32_t capacity);
#ifdef __cplusplus
}
#endif
