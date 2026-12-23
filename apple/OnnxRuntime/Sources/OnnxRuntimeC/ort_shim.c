#include "ort_shim.h"

#include <TargetConditionals.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <onnxruntime/onnxruntime_c_api.h>

static int check_ok(const OrtApi *api, OrtStatus *st) {
    if (st != NULL) {
        api->ReleaseStatus(st);
        return 0;
    }
    return 1;
}

static int open_voice_session(const OrtApi *api, OrtEnv *env, const char *path,
                              int32_t num_threads, int prefer_xnnpack, OrtSession **session) {
    OrtSessionOptions *options = NULL;
    if (!check_ok(api, api->CreateSessionOptions(&options))) return 0;

    int32_t threads = num_threads > 0 ? num_threads : 2;
    (void)check_ok(api, api->SetIntraOpNumThreads(options, threads));
    (void)check_ok(api, api->SetInterOpNumThreads(options, 1));
#if TARGET_OS_IOS
    (void)check_ok(api, api->DisableCpuMemArena(options));
    (void)check_ok(api, api->DisableMemPattern(options));
#endif
    (void)check_ok(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL));

    int opened = 0;
#if TARGET_OS_IOS
    OrtSessionOptions *accelerated = NULL;
    if (prefer_xnnpack && check_ok(api, api->CloneSessionOptions(options, &accelerated))) {
        char thread_count[16];
        snprintf(thread_count, sizeof(thread_count), "%d", threads);
        const char *keys[] = {"intra_op_num_threads"};
        const char *values[] = {thread_count};
        // CPU nodes still use the ORT pool. Keep that pool idle while XNNPACK is running.
        opened = check_ok(api, api->AddSessionConfigEntry(accelerated, "session.intra_op.allow_spinning", "0")) &&
                 check_ok(api, api->SessionOptionsAppendExecutionProvider(accelerated, "XNNPACK", keys, values, 1)) &&
                 check_ok(api, api->CreateSession(env, path, accelerated, session));
        api->ReleaseSessionOptions(accelerated);
    }
#else
    (void)prefer_xnnpack;
#endif
    if (!opened) opened = check_ok(api, api->CreateSession(env, path, options, session));
    api->ReleaseSessionOptions(options);
    return opened;
}

struct YYOrtKokoro {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *sess;
    OrtMemoryInfo *mem;
    char *voices_path;
    const float *voices_mmap;
    size_t voices_mmap_len;
    int32_t voice_count;
};

YYOrtKokoro *yy_ort_kokoro_open(const char *model_path,
                                const char *voices_path,
                                int32_t num_threads) {
    if (!model_path || !voices_path) return NULL;
    const OrtApiBase *base = OrtGetApiBase();
    if (!base) return NULL;
    const OrtApi *api = base->GetApi(ORT_API_VERSION);
    if (!api) return NULL;

    YYOrtKokoro *h = (YYOrtKokoro *)calloc(1, sizeof(YYOrtKokoro));
    if (!h) return NULL;
    h->api = api;
    h->voices_path = strdup(voices_path);
    if (!h->voices_path) {
        yy_ort_kokoro_close(h);
        return NULL;
    }

    int fd = open(voices_path, O_RDONLY);
    if (fd >= 0) {
        struct stat st;
        if (fstat(fd, &st) == 0 && st.st_size >= (off_t)(510 * 256 * sizeof(float))) {
            void *mapped = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
            if (mapped != MAP_FAILED) {
                h->voices_mmap = (const float *)mapped;
                h->voices_mmap_len = (size_t)st.st_size;
                h->voice_count = (int32_t)(h->voices_mmap_len / (510UL * 256UL * sizeof(float)));
            }
        }
        close(fd);
    }
    if (h->voice_count <= 0) {
        h->voice_count = 103;
    }

    if (!check_ok(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "yuyue-kokoro", &h->env)) ||
        !check_ok(api, api->CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &h->mem)) ||
        !open_voice_session(api, h->env, model_path, num_threads, 1, &h->sess)) {
        yy_ort_kokoro_close(h);
        return NULL;
    }
    return h;
}

void yy_ort_kokoro_close(YYOrtKokoro *h) {
    if (!h) return;
    const OrtApi *api = h->api;
    if (api) {
        if (h->sess) api->ReleaseSession(h->sess);
        if (h->mem) api->ReleaseMemoryInfo(h->mem);
        if (h->env) api->ReleaseEnv(h->env);
    }
    if (h->voices_mmap && h->voices_mmap != (const float *)MAP_FAILED && h->voices_mmap_len > 0) {
        munmap((void *)h->voices_mmap, h->voices_mmap_len);
    }
    free(h->voices_path);
    free(h);
}

YYKokoroRun *yy_ort_kokoro_run_create(void) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    YYKokoroRun *run = NULL;
    return check_ok(api, api->CreateRunOptions(&run)) ? run : NULL;
}

void yy_ort_kokoro_run_cancel(YYKokoroRun *run) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    (void)check_ok(api, api->RunOptionsSetTerminate(run));
}

void yy_ort_kokoro_run_free(YYKokoroRun *run) {
    OrtGetApiBase()->GetApi(ORT_API_VERSION)->ReleaseRunOptions(run);
}

int yy_ort_kokoro_synth(YYOrtKokoro *h,
                        const YYKokoroRun *run,
                        const int64_t *tokens,
                        int64_t n_tokens,
                        int32_t sid,
                        float speed,
                        YYKokoroAudio *out) {
    if (!h || !tokens || n_tokens <= 0 || sid < 0 || sid >= h->voice_count || !out) {
        return -1;
    }
    memset(out, 0, sizeof(YYKokoroAudio));
    const OrtApi *api = h->api;
    int rc = -1;

    int64_t inner_len = n_tokens < 509 ? n_tokens : 509;
    int64_t padded_len = inner_len + 2;
    int64_t *padded = (int64_t *)calloc((size_t)padded_len, sizeof(int64_t));
    if (!padded) return -1;
    memcpy(padded + 1, tokens, (size_t)inner_len * sizeof(int64_t));

    float style[256];
    size_t elem_off = ((size_t)sid * 510UL + (size_t)inner_len) * 256UL;
    if (h->voices_mmap && (elem_off + 256UL) * sizeof(float) <= h->voices_mmap_len) {
        memcpy(style, h->voices_mmap + elem_off, sizeof(style));
    } else {
        FILE *vf = fopen(h->voices_path, "rb");
        if (!vf) {
            free(padded);
            return -1;
        }
        long byte_off = (long)(elem_off * sizeof(float));
        if (fseek(vf, byte_off, SEEK_SET) != 0 || fread(style, sizeof(float), 256, vf) != 256) {
            fclose(vf);
            free(padded);
            return -1;
        }
        fclose(vf);
    }

    OrtValue *v_tok = NULL, *v_sty = NULL, *v_spd = NULL, *v_out = NULL;
    int64_t tok_shape[2] = {1, padded_len};
    int64_t sty_shape[2] = {1, 256};
    int64_t spd_shape[1] = {1};
    float spd_val = speed > 0.0f ? speed : 1.0f;

    if (!check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, padded, (size_t)padded_len * sizeof(int64_t), tok_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &v_tok)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, style, sizeof(style), sty_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_sty)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, &spd_val, sizeof(float), spd_shape, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_spd))) {
        goto cleanup;
    }

    const char *in_names[3] = {"tokens", "style", "speed"};
    const OrtValue *ins[3] = {v_tok, v_sty, v_spd};
    const char *out_names[1] = {"audio"};
    if (!check_ok(api, api->Run(h->sess, run, in_names, ins, 3, out_names, 1, &v_out))) {
        goto cleanup;
    }

    OrtTensorTypeAndShapeInfo *info = NULL;
    if (!check_ok(api, api->GetTensorTypeAndShape(v_out, &info))) goto cleanup;
    size_t elem_count = 0;
    int ok_cnt = check_ok(api, api->GetTensorShapeElementCount(info, &elem_count));
    api->ReleaseTensorTypeAndShapeInfo(info);
    if (!ok_cnt || elem_count == 0) goto cleanup;

    void *raw_pcm = NULL;
    if (!check_ok(api, api->GetTensorMutableData(v_out, &raw_pcm)) || !raw_pcm) goto cleanup;

    out->samples = (float *)malloc(elem_count * sizeof(float));
    if (!out->samples) goto cleanup;
    memcpy(out->samples, raw_pcm, elem_count * sizeof(float));
    out->count = (int64_t)elem_count;
    rc = 0;

cleanup:
    if (v_out) api->ReleaseValue(v_out);
    if (v_spd) api->ReleaseValue(v_spd);
    if (v_sty) api->ReleaseValue(v_sty);
    if (v_tok) api->ReleaseValue(v_tok);
    free(padded);
    return rc;
}

void yy_ort_kokoro_free(YYKokoroAudio *audio) {
    if (!audio) return;
    free(audio->samples);
    memset(audio, 0, sizeof(YYKokoroAudio));
}
