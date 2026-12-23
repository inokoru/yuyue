#ifndef YY_ORT_SHIM_H
#define YY_ORT_SHIM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct YYOrtKokoro YYOrtKokoro;
typedef struct OrtRunOptions YYKokoroRun;

typedef struct {
    float *samples;
    int64_t count;
} YYKokoroAudio;

YYOrtKokoro *yy_ort_kokoro_open(const char *model_path,
                                const char *voices_path,
                                int32_t num_threads);

void yy_ort_kokoro_close(YYOrtKokoro *handle);

YYKokoroRun *yy_ort_kokoro_run_create(void);
/// May run concurrently with synthesis. The caller keeps `run` alive until both calls return.
void yy_ort_kokoro_run_cancel(YYKokoroRun *run);
void yy_ort_kokoro_run_free(YYKokoroRun *run);

/// Synthesizes one Kokoro clause at 24 kHz mono (`tokens` are inner IDs without BOS/EOS `0` pad).
/// Returns 0 on success (caller frees `out` with `yy_ort_kokoro_free`), non-zero on error.
int yy_ort_kokoro_synth(YYOrtKokoro *handle,
                        const YYKokoroRun *run,
                        const int64_t *tokens,
                        int64_t n_tokens,
                        int32_t sid,
                        float speed,
                        YYKokoroAudio *out);

void yy_ort_kokoro_free(YYKokoroAudio *audio);

#ifdef __cplusplus
}
#endif

#endif
