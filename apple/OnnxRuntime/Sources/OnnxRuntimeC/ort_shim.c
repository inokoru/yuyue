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

struct YYOrtZipVoice {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *enc;
    OrtSession *dec;
    OrtSession *voc;
    OrtMemoryInfo *mem;
};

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

static uint64_t splitmix64(uint64_t *state) {
    *state += 0x9E3779B97F4A7C15ULL;
    uint64_t z = *state;
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}

static void fill_standard_normal(float *buf, size_t n, uint64_t seed) {
    uint64_t st = seed ^ 0x9E3779B97F4A7C15ULL;
    size_t i = 0;
    while (i < n) {
        double u1 = (((double)(splitmix64(&st) >> 11)) + 0.5) * (1.0 / 9007199254740992.0);
        double u2 = (((double)(splitmix64(&st) >> 11)) + 0.5) * (1.0 / 9007199254740992.0);
        if (u1 < 1e-12) u1 = 1e-12;
        double r = sqrt(-2.0 * log(u1));
        double th = 6.28318530717958647692 * u2;
        buf[i++] = (float)(r * cos(th));
        if (i < n) buf[i++] = (float)(r * sin(th));
    }
}

YYOrtZipVoice *yy_ort_open(const char *encoder_path,
                           const char *decoder_path,
                           const char *vocos_path,
                           int32_t num_threads) {
    const OrtApiBase *base = OrtGetApiBase();
    if (!base) return NULL;
    const OrtApi *api = base->GetApi(ORT_API_VERSION);
    if (!api) return NULL;

    YYOrtZipVoice *h = (YYOrtZipVoice *)calloc(1, sizeof(YYOrtZipVoice));
    if (!h) return NULL;
    h->api = api;

    if (!check_ok(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "yuyue-live", &h->env))) {
        yy_ort_close(h);
        return NULL;
    }
    if (!check_ok(api, api->CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &h->mem)) ||
        !open_voice_session(api, h->env, encoder_path, num_threads, 0, &h->enc) ||
        !open_voice_session(api, h->env, decoder_path, num_threads, 1, &h->dec) ||
        !open_voice_session(api, h->env, vocos_path, num_threads, 0, &h->voc)) {
        yy_ort_close(h);
        return NULL;
    }
    return h;
}

void yy_ort_close(YYOrtZipVoice *h) {
    if (!h) return;
    const OrtApi *api = h->api;
    if (api) {
        if (h->voc) api->ReleaseSession(h->voc);
        if (h->dec) api->ReleaseSession(h->dec);
        if (h->enc) api->ReleaseSession(h->enc);
        if (h->mem) api->ReleaseMemoryInfo(h->mem);
        if (h->env) api->ReleaseEnv(h->env);
    }
    free(h);
}

int yy_ort_synth(YYOrtZipVoice *h,
                 const int64_t *tokens,
                 int64_t n_tokens,
                 const int64_t *prompt_tokens,
                 int64_t n_prompt_tokens,
                 const float *prompt_features,
                 int64_t prompt_frames,
                 const float *timesteps,
                 int32_t num_steps,
                 float speed,
                 float guidance_scale,
                 uint64_t seed,
                 YYVocosSpec *out) {
    if (!h || !out || n_tokens <= 0 || n_prompt_tokens <= 0 || prompt_frames <= 0 || num_steps <= 0) {
        return -1;
    }
    memset(out, 0, sizeof(YYVocosSpec));
    const OrtApi *api = h->api;
    int rc = -1;

    OrtValue *v_tok = NULL, *v_ptok = NULL, *v_plen = NULL, *v_spd = NULL;
    OrtValue *v_tc = NULL, *v_x = NULL, *v_sc = NULL, *v_gs = NULL;
    OrtValue *v_mels = NULL;
    OrtValue *voc_outs[3] = {NULL, NULL, NULL};
    float *x_buf = NULL, *sc_buf = NULL, *mel_buf = NULL;

    int64_t tok_shape[2] = {1, n_tokens};
    int64_t ptok_shape[2] = {1, n_prompt_tokens};
    int64_t scalar_shape[1] = {1};
    int64_t pframes_val = prompt_frames;
    float speed_val = speed > 0.0f ? speed : 1.0f;
    float gs_val = guidance_scale > 0.0f ? guidance_scale : 3.0f;

    if (!check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, (void *)tokens, (size_t)n_tokens * sizeof(int64_t), tok_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &v_tok)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, (void *)prompt_tokens, (size_t)n_prompt_tokens * sizeof(int64_t), ptok_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &v_ptok)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, &pframes_val, sizeof(int64_t), scalar_shape, 0, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &v_plen)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, &speed_val, sizeof(float), scalar_shape, 0, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_spd))) {
        goto cleanup;
    }

    const char *enc_in_names[4] = {"tokens", "prompt_tokens", "prompt_features_len", "speed"};
    const OrtValue *enc_ins[4] = {v_tok, v_ptok, v_plen, v_spd};
    const char *enc_out_names[1] = {"text_condition"};
    if (!check_ok(api, api->Run(h->enc, NULL, enc_in_names, enc_ins, 4, enc_out_names, 1, &v_tc))) {
        goto cleanup;
    }

    OrtTensorTypeAndShapeInfo *tc_info = NULL;
    if (!check_ok(api, api->GetTensorTypeAndShape(v_tc, &tc_info))) goto cleanup;
    int64_t tc_dims[3] = {0, 0, 0};
    (void)check_ok(api, api->GetDimensions(tc_info, tc_dims, 3));
    api->ReleaseTensorTypeAndShapeInfo(tc_info);

    int64_t total_frames = tc_dims[1];
    const int64_t feat_dim = 100;
    if (total_frames <= prompt_frames || tc_dims[2] != feat_dim) {
        goto cleanup;
    }

    size_t total_elems = (size_t)total_frames * (size_t)feat_dim;
    x_buf = (float *)malloc(total_elems * sizeof(float));
    sc_buf = (float *)calloc(total_elems, sizeof(float));
    if (!x_buf || !sc_buf) goto cleanup;

    fill_standard_normal(x_buf, total_elems, seed);
    memcpy(sc_buf, prompt_features, (size_t)prompt_frames * (size_t)feat_dim * sizeof(float));

    int64_t dec_shape[3] = {1, total_frames, feat_dim};
    if (!check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, x_buf, total_elems * sizeof(float), dec_shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_x)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, sc_buf, total_elems * sizeof(float), dec_shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_sc)) ||
        !check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, &gs_val, sizeof(float), scalar_shape, 0, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_gs))) {
        goto cleanup;
    }

    const char *dec_in_names[5] = {"t", "x", "text_condition", "speech_condition", "guidance_scale"};
    const char *dec_out_names[1] = {"v"};
    for (int32_t step = 0; step < num_steps; ++step) {
        float t_val = timesteps[step];
        float dt = timesteps[step + 1] - timesteps[step];
        OrtValue *v_t = NULL, *v_vel = NULL;
        if (!check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, &t_val, sizeof(float), scalar_shape, 0, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_t))) {
            goto cleanup;
        }
        const OrtValue *dec_ins[5] = {v_t, v_x, v_tc, v_sc, v_gs};
        int ok = check_ok(api, api->Run(h->dec, NULL, dec_in_names, dec_ins, 5, dec_out_names, 1, &v_vel));
        api->ReleaseValue(v_t);
        if (!ok) {
            if (v_vel) api->ReleaseValue(v_vel);
            goto cleanup;
        }
        float *vel_ptr = NULL;
        if (!check_ok(api, api->GetTensorMutableData(v_vel, (void **)&vel_ptr))) {
            api->ReleaseValue(v_vel);
            goto cleanup;
        }
        for (size_t i = 0; i < total_elems; ++i) {
            x_buf[i] += vel_ptr[i] * dt;
        }
        api->ReleaseValue(v_vel);
    }

    int64_t kept = total_frames - prompt_frames;
    mel_buf = (float *)malloc((size_t)feat_dim * (size_t)kept * sizeof(float));
    if (!mel_buf) goto cleanup;
    const float *gen_start = x_buf + (size_t)prompt_frames * (size_t)feat_dim;
    for (int64_t t = 0; t < kept; ++t) {
        for (int64_t c = 0; c < feat_dim; ++c) {
            mel_buf[c * kept + t] = gen_start[t * feat_dim + c] * 10.0f; // 1.0 / feat_scale (0.1)
        }
    }

    int64_t voc_shape[3] = {1, feat_dim, kept};
    if (!check_ok(api, api->CreateTensorWithDataAsOrtValue(h->mem, mel_buf, (size_t)feat_dim * (size_t)kept * sizeof(float), voc_shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &v_mels))) {
        goto cleanup;
    }
    const char *voc_in_names[1] = {"mels"};
    const OrtValue *voc_ins[1] = {v_mels};
    const char *voc_out_names[3] = {"mag", "x", "y"};
    if (!check_ok(api, api->Run(h->voc, NULL, voc_in_names, voc_ins, 1, voc_out_names, 3, voc_outs))) {
        goto cleanup;
    }

    OrtTensorTypeAndShapeInfo *mag_info = NULL;
    if (!check_ok(api, api->GetTensorTypeAndShape(voc_outs[0], &mag_info))) goto cleanup;
    int64_t mag_dims[3] = {0, 0, 0};
    (void)check_ok(api, api->GetDimensions(mag_info, mag_dims, 3));
    api->ReleaseTensorTypeAndShapeInfo(mag_info);

    int64_t bins = mag_dims[1];
    int64_t voc_frames = mag_dims[2];
    if (bins != 513 || voc_frames <= 0) goto cleanup;

    size_t spec_bytes = (size_t)bins * (size_t)voc_frames * sizeof(float);
    out->mag = (float *)malloc(spec_bytes);
    out->x_cos = (float *)malloc(spec_bytes);
    out->y_sin = (float *)malloc(spec_bytes);
    if (!out->mag || !out->x_cos || !out->y_sin) {
        yy_ort_free_spec(out);
        goto cleanup;
    }
    void *p0 = NULL, *p1 = NULL, *p2 = NULL;
    if (!check_ok(api, api->GetTensorMutableData(voc_outs[0], &p0)) ||
        !check_ok(api, api->GetTensorMutableData(voc_outs[1], &p1)) ||
        !check_ok(api, api->GetTensorMutableData(voc_outs[2], &p2))) {
        yy_ort_free_spec(out);
        goto cleanup;
    }
    memcpy(out->mag, p0, spec_bytes);
    memcpy(out->x_cos, p1, spec_bytes);
    memcpy(out->y_sin, p2, spec_bytes);
    out->frames = voc_frames;
    rc = 0;

cleanup:
    for (int i = 0; i < 3; ++i) {
        if (voc_outs[i]) api->ReleaseValue(voc_outs[i]);
    }
    if (v_mels) api->ReleaseValue(v_mels);
    if (v_gs) api->ReleaseValue(v_gs);
    if (v_sc) api->ReleaseValue(v_sc);
    if (v_x) api->ReleaseValue(v_x);
    if (v_tc) api->ReleaseValue(v_tc);
    if (v_spd) api->ReleaseValue(v_spd);
    if (v_plen) api->ReleaseValue(v_plen);
    if (v_ptok) api->ReleaseValue(v_ptok);
    if (v_tok) api->ReleaseValue(v_tok);
    free(mel_buf);
    free(sc_buf);
    free(x_buf);
    return rc;
}

void yy_ort_free_spec(YYVocosSpec *spec) {
    if (!spec) return;
    free(spec->mag);
    free(spec->x_cos);
    free(spec->y_sin);
    memset(spec, 0, sizeof(YYVocosSpec));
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
