#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int width;
    int height;
    int num_patches;
    int num_visual_tokens;
    int out_hidden_size;
    double encode_seconds;
    size_t peak_scratch_bytes;
} TFQwen4VitStats;

/**
 * Encodes one RGB image (width and height must be positive multiples of 32)
 * using the Qwen4-35B-A3B vision tower streamed block-by-block from the
 * safetensors shard in `model_dir` (never keeping the 852 MiB tower resident).
 *
 * `out_embeddings` must hold `(width / 32) * (height / 32) * 2048` floats.
 * Returns 0 on success, nonzero on error (with message written to `err_buf`).
 */
int tf_qwen4_vit_encode(
    const char *model_dir,
    const uint8_t *rgb_u8,
    int width,
    int height,
    float *out_embeddings,
    TFQwen4VitStats *stats,
    char *err_buf,
    size_t err_cap
);

/**
 * Same as `tf_qwen4_vit_encode`, writing BF16 (`uint16_t`) rows directly for `tf_qwen4_chat_image`.
 */
int tf_qwen4_vit_encode_bf16(
    const char *model_dir,
    const uint8_t *rgb_u8,
    int width,
    int height,
    uint16_t *out_bf16,
    TFQwen4VitStats *stats,
    char *err_buf,
    size_t err_cap
);

#ifdef __cplusplus
}
#endif
