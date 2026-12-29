#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct zonos3_bridge_ctx zonos3_bridge_ctx;

typedef int (*zonos3_cancel_cb)(void * user_data);

#if defined(_WIN32)
#define ZONOS3_BRIDGE_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define ZONOS3_BRIDGE_API __attribute__((visibility("default")))
#else
#define ZONOS3_BRIDGE_API
#endif

ZONOS3_BRIDGE_API zonos3_bridge_ctx * zonos3_bridge_create(
    const char * backbone_path,
    const char * zac_path,
    int use_gpu,
    int low_memory_mode,
    int n_threads,
    char * err_buf,
    size_t err_buf_len);

ZONOS3_BRIDGE_API int zonos3_bridge_synthesize_pcm(
    zonos3_bridge_ctx * ctx,
    const char * normalized_text,
    const float * speaker_embedding,
    int speaker_dim,
    int max_frames,
    uint32_t seed,
    zonos3_cancel_cb cancel_cb,
    void * cancel_user_data,
    float ** out_pcm,
    size_t * out_num_samples,
    int * out_sample_rate,
    char * err_buf,
    size_t err_buf_len);

ZONOS3_BRIDGE_API void zonos3_bridge_free_pcm(float * pcm);

ZONOS3_BRIDGE_API void zonos3_bridge_destroy(zonos3_bridge_ctx * ctx);

ZONOS3_BRIDGE_API int zonos3_bridge_is_gpu(const zonos3_bridge_ctx * ctx);

#ifdef __cplusplus
}
#endif
