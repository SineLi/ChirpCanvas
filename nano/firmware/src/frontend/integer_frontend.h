#ifndef BIRDNET_INTEGER_FRONTEND_H
#define BIRDNET_INTEGER_FRONTEND_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* A single workspace cannot be used concurrently by multiple calls.
 * An 8-byte-aligned static buffer of birdnet_frontend_workspace_bytes() bytes
 * can be passed directly to run(), without using the optional heap helpers.
 */
void *birdnet_frontend_create(void);
void birdnet_frontend_destroy(void *workspace);
uint32_t birdnet_frontend_workspace_bytes(void);
/* pcm is 96000 mono Q23 samples in int32_t at 32000 Hz. PCM16 -> Q23: *256.
 * output is 188832 INT8 elements, NCHW [1,3,224,281].
 * gain_q20[c] = round(2^20 / (std[c] * model_input_scale)).
 * offset_q20[c] = round((model_input_zero_point - mean[c]/
 *                      (std[c]*model_input_scale)) * 2^20).
 * Compute the gain and offset OFFLINE and ship the integers with the model.
 * Return 0 on success; -1 on null pointers; -2 on PCM outside Q23 range.
 */
int birdnet_frontend_run(void *workspace, const int32_t *pcm, int8_t *output,
                        const int32_t *gain_q20, const int32_t *offset_q20);
#ifdef __cplusplus
}
#endif
#endif
