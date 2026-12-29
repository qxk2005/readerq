#include "zonos3_bridge.h"

#include "ggml-cpu.h"
#include "zac.h"
#include "zonos3.h"
#include "zonos3-generation.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

struct zonos3_bridge_ctx {
    zonos3_model model;
    zac_model zac;
    std::string zac_path;
    bool zac_loaded = false;
    bool use_gpu = false;
    bool low_memory_mode = false;
    int n_threads = 4;
};

static void write_err(char * err_buf, size_t err_buf_len, const char * msg) {
    if (!err_buf || err_buf_len == 0) return;
    if (!msg) {
        err_buf[0] = '\0';
        return;
    }
    std::snprintf(err_buf, err_buf_len, "%s", msg);
}

static void apply_thread_env(int n_threads) {
    const int safe_threads = std::max(1, std::min(n_threads, 8));
    char buf[16];
    std::snprintf(buf, sizeof(buf), "%d", safe_threads);
#if defined(_WIN32)
    _putenv_s("ZAC_THREADS", buf);
    _putenv_s("GGML_NUM_THREADS", buf);
#else
    setenv("ZAC_THREADS", buf, 1);
    setenv("GGML_NUM_THREADS", buf, 1);
#endif
}

static void apply_cpu_threads_if_needed(ggml_backend_t backend, bool is_gpu, int n_threads) {
    if (!backend || is_gpu) return;
    const int safe_threads = std::max(1, std::min(n_threads, 8));
    ggml_backend_cpu_set_n_threads(backend, safe_threads);
}

extern "C" zonos3_bridge_ctx * zonos3_bridge_create(
    const char * backbone_path,
    const char * zac_path,
    int use_gpu,
    int low_memory_mode,
    int n_threads,
    char * err_buf,
    size_t err_buf_len) {
    if (!backbone_path || !backbone_path[0] || !zac_path || !zac_path[0]) {
        write_err(err_buf, err_buf_len, "backbone_path or zac_path is empty");
        return nullptr;
    }

    auto ctx = std::make_unique<zonos3_bridge_ctx>();
    ctx->zac_path = zac_path;
    ctx->low_memory_mode = (low_memory_mode != 0);
    ctx->n_threads = std::max(1, std::min(n_threads > 0 ? n_threads : 4, 8));
    apply_thread_env(ctx->n_threads);

    bool req_gpu = (use_gpu != 0);
    bool loaded_ok = zonos3_model_load(ctx->model, backbone_path, req_gpu);
    if (!loaded_ok && req_gpu) {
        // Automatic fallback to CPU when GPU/Metal backend fails on device.
        req_gpu = false;
        loaded_ok = zonos3_model_load(ctx->model, backbone_path, false);
    }
    if (!loaded_ok) {
        write_err(err_buf, err_buf_len, "failed to load ZONOS3 backbone GGUF");
        return nullptr;
    }
    ctx->use_gpu = ctx->model.is_gpu;
    apply_cpu_threads_if_needed(ctx->model.backend, ctx->model.is_gpu, ctx->n_threads);

    if (!ctx->low_memory_mode) {
        bool zac_ok = zac_load(ctx->zac, zac_path, ctx->use_gpu);
        if (!zac_ok && ctx->use_gpu) {
            zac_ok = zac_load(ctx->zac, zac_path, false);
        }
        if (!zac_ok) {
            zonos3_model_free(ctx->model);
            write_err(err_buf, err_buf_len, "failed to load ZAC decoder GGUF");
            return nullptr;
        }
        apply_cpu_threads_if_needed(ctx->zac.backend, ctx->zac.is_gpu, ctx->n_threads);
        ctx->zac_loaded = true;
    }

    return ctx.release();
}

extern "C" int zonos3_bridge_synthesize_pcm(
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
    size_t err_buf_len) {
    if (out_pcm) *out_pcm = nullptr;
    if (out_num_samples) *out_num_samples = 0;
    if (out_sample_rate) *out_sample_rate = 44100;

    if (!ctx || !normalized_text || !normalized_text[0] || !out_pcm || !out_num_samples || !out_sample_rate) {
        write_err(err_buf, err_buf_len, "invalid argument to zonos3_bridge_synthesize_pcm");
        return -1;
    }

    try {
        zonos3_prompt_options opt;
        if (speaker_embedding && speaker_dim > 0) {
            if ((uint32_t) speaker_dim != ctx->model.hp.speaker_dim) {
                char msg[160];
                std::snprintf(
                    msg,
                    sizeof(msg),
                    "speaker_dim mismatch: expected %u, got %d",
                    ctx->model.hp.speaker_dim,
                    speaker_dim);
                write_err(err_buf, err_buf_len, msg);
                return -2;
            }
            opt.speaker_embedding = speaker_embedding;
        }

        const zonos3_generation_registry & limits = zonos3_generation();
        opt.silence_prefill_frames = limits.silence_prefill_default_frames;

        zonos3_prompt prompt;
        std::string prompt_err;
        if (!zonos3_build_prompt(ctx->model, std::string(normalized_text), opt, prompt, &prompt_err)) {
            write_err(err_buf, err_buf_len, prompt_err.empty() ? "zonos3_build_prompt failed" : prompt_err.c_str());
            return -3;
        }

        int eff_max_frames = max_frames > 0 ? max_frames : 360;
        if ((int64_t) prompt.n_rows + eff_max_frames > (int64_t) ctx->model.hp.n_ctx_train) {
            eff_max_frames = (int) ((int64_t) ctx->model.hp.n_ctx_train - prompt.n_rows);
        }
        if (eff_max_frames < 16) {
            write_err(err_buf, err_buf_len, "prompt exceeds model context window");
            return -4;
        }

        zonos3_sampling sp;
        sp.seed = seed;
        sp.greedy = false;

        bool cancelled = false;
        zonos3_frame_cb on_frame = [&](int /*frame_idx*/, const int32_t * /*codes*/, int /*ncb*/) -> bool {
            if (cancel_cb && cancel_cb(cancel_user_data) != 0) {
                cancelled = true;
                return false;
            }
            return true;
        };

        std::vector<int32_t> generated;
        int eos_frame = -1;
        const int n_frames = zonos3_generate(
            ctx->model,
            prompt,
            eff_max_frames,
            sp,
            1.0f,
            generated,
            eos_frame,
            true,
            nullptr,
            on_frame,
            nullptr,
            nullptr);

        if (cancelled) {
            write_err(err_buf, err_buf_len, "synthesis cancelled");
            return -5;
        }
        if (n_frames <= 0) {
            write_err(err_buf, err_buf_len, "zonos3_generate returned no audio frames");
            return -6;
        }

        const int ncb = (int) ctx->model.hp.n_codebooks;
        const int prefill = prompt.prefill_frames;
        std::vector<int32_t> codes = zonos3_prefill_codes(ctx->model, prompt);
        codes.insert(codes.end(), generated.begin(), generated.end());
        const int total_rows = prefill + n_frames;

        zac_model temp_zac;
        zac_model * dm = &ctx->zac;
        bool using_temp_zac = false;
        if (!ctx->zac_loaded) {
            apply_thread_env(ctx->n_threads);
            bool ok = zac_load(temp_zac, ctx->zac_path.c_str(), ctx->use_gpu);
            if (!ok && ctx->use_gpu) {
                ok = zac_load(temp_zac, ctx->zac_path.c_str(), false);
            }
            if (!ok) {
                write_err(err_buf, err_buf_len, "failed to lazily load ZAC decoder");
                return -7;
            }
            apply_cpu_threads_if_needed(temp_zac.backend, temp_zac.is_gpu, ctx->n_threads);
            dm = &temp_zac;
            using_temp_zac = true;
        }

        std::vector<float> audio;
        const bool decoded = zac_decode(*dm, codes.data(), total_rows, ncb, eos_frame, audio);
        const int sr = dm->sample_rate > 0 ? dm->sample_rate : 44100;
        const size_t drop = std::min(audio.size(), (size_t) prefill * (size_t) zac_samples_per_frame(*dm));
        const float gain = zac_output_gain(*dm, -1.0);

        if (using_temp_zac) {
            zac_free(temp_zac);
        }

        if (!decoded) {
            write_err(err_buf, err_buf_len, "zac_decode failed");
            return -8;
        }
        if (drop > 0) {
            audio.erase(audio.begin(), audio.begin() + (ptrdiff_t) drop);
        }
        if (audio.empty()) {
            write_err(err_buf, err_buf_len, "decoded PCM buffer is empty");
            return -9;
        }
        for (float & v : audio) {
            v *= gain;
        }
        zonos3_soft_limit(audio.data(), audio.size());

        const size_t byte_len = audio.size() * sizeof(float);
        float * heap_pcm = (float *) std::malloc(byte_len);
        if (!heap_pcm) {
            write_err(err_buf, err_buf_len, "out of memory allocating PCM buffer");
            return -10;
        }
        std::memcpy(heap_pcm, audio.data(), byte_len);

        *out_pcm = heap_pcm;
        *out_num_samples = audio.size();
        *out_sample_rate = sr;
        return 0;
    } catch (const std::exception & e) {
        write_err(err_buf, err_buf_len, e.what());
        return -11;
    } catch (...) {
        write_err(err_buf, err_buf_len, "unknown C++ exception in zonos3_bridge");
        return -12;
    }
}

extern "C" void zonos3_bridge_free_pcm(float * pcm) {
    if (pcm) {
        std::free(pcm);
    }
}

extern "C" void zonos3_bridge_destroy(zonos3_bridge_ctx * ctx) {
    if (!ctx) return;
    if (ctx->zac_loaded) {
        zac_free(ctx->zac);
        ctx->zac_loaded = false;
    }
    zonos3_model_free(ctx->model);
    delete ctx;
}

extern "C" int zonos3_bridge_is_gpu(const zonos3_bridge_ctx * ctx) {
    if (!ctx) return 0;
    return ctx->use_gpu ? 1 : 0;
}
