#include "dictation_bridge.h"
#include "whisper.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

static void quiet_log_cb(enum ggml_log_level level, const char *text, void *user_data) {
    (void)level;
    (void)text;
    (void)user_data;
}

static int detect_perf_cores_w(void) {
    int32_t cores = 0;
    size_t sz = sizeof(cores);
    if (sysctlbyname("hw.perflevel0.physicalcpu", &cores, &sz, NULL, 0) != 0 || cores <= 0) {
        cores = 4;
    }
    if (cores < 1) {
        cores = 1;
    }
    if (cores > 8) {
        cores = 8;
    }
    return (int)cores;
}

static char *dup_cstr_w(const uint8_t *ptr, size_t len) {
    char *s = (char *)malloc(len + 1u);
    if (s == NULL) {
        return NULL;
    }
    if (len > 0 && ptr != NULL) {
        memcpy(s, ptr, len);
    }
    s[len] = '\0';
    return s;
}

static void write_err_w(const char *msg, uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len) {
    if (msg == NULL) {
        msg = "unknown whisper error";
    }
    size_t len = strlen(msg);
    if (err_buf != NULL && err_cap > 0) {
        size_t n = len < err_cap ? len : err_cap;
        memcpy(err_buf, msg, n);
        if (out_err_len != NULL) {
            *out_err_len = (uint64_t)n;
        }
    } else if (out_err_len != NULL) {
        *out_err_len = 0;
    }
}

uint64_t db_whisper_load(const uint8_t *model_path, size_t model_len,
                         uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len) {
    if (out_err_len != NULL) {
        *out_err_len = 0;
    }
    whisper_log_set(quiet_log_cb, NULL);

    char *path_c = dup_cstr_w(model_path, model_len);
    if (path_c == NULL) {
        write_err_w("out of memory allocating whisper model path", err_buf, err_cap, out_err_len);
        return 0;
    }

    struct whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = true;
    cparams.flash_attn = true;

    struct whisper_context *ctx = whisper_init_from_file_with_params(path_c, cparams);
    free(path_c);

    if (ctx == NULL) {
        write_err_w("whisper_init_from_file_with_params failed (check model path)", err_buf, err_cap, out_err_len);
        return 0;
    }
    return (uint64_t)(uintptr_t)ctx;
}

void db_whisper_free(uint64_t ctx_h) {
    if (ctx_h == 0) {
        return;
    }
    whisper_free((struct whisper_context *)(uintptr_t)ctx_h);
}

static int is_ascii_ws(char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

// Returns: 0 = ok, 1 = truncated (required length in *out_len), -1 = error.
int32_t db_whisper_transcribe(uint64_t ctx_h,
                              const float *pcm, size_t pcm_len,
                              const uint8_t *lang, size_t lang_len,
                              const uint8_t *prompt, size_t prompt_len,
                              uint8_t *out_text, size_t out_cap, uint64_t *out_len) {
    if (out_len != NULL) {
        *out_len = 0;
    }
    if (ctx_h == 0) {
        return -1;
    }
    if (pcm == NULL || pcm_len == 0) {
        return 0;
    }

    // Trim leading/trailing near-silence (keep 120 ms margin on each side) and skip empty clips
    // to prevent Whisper hallucinations on silence.
    const float silence_thresh = 0.004f;
    const float min_peak = 0.008f;
    const size_t pad = 1920u; // 120 ms @ 16 kHz

    size_t first = pcm_len;
    size_t last = 0;
    float peak = 0.0f;
    for (size_t i = 0; i < pcm_len; i++) {
        float a = fabsf(pcm[i]);
        if (a > peak) {
            peak = a;
        }
        if (a >= silence_thresh) {
            if (i < first) {
                first = i;
            }
            last = i;
        }
    }

    if (peak < min_peak || first >= pcm_len) {
        return 0;
    }

    size_t start = first > pad ? first - pad : 0;
    size_t end = last + 1u + pad;
    if (end > pcm_len) {
        end = pcm_len;
    }
    size_t trimmed_len = end - start;
    if (trimmed_len < 1600u) { // < 100 ms
        return 0;
    }

    char *lang_c = (lang != NULL && lang_len > 0) ? dup_cstr_w(lang, lang_len) : NULL;
    char *prompt_c = (prompt != NULL && prompt_len > 0) ? dup_cstr_w(prompt, prompt_len) : NULL;

    struct whisper_full_params wparams = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wparams.n_threads = detect_perf_cores_w();
    wparams.language = (lang_c != NULL && lang_c[0] != '\0') ? lang_c : "pt";
    wparams.translate = false;
    wparams.no_context = true;
    wparams.no_timestamps = true;
    wparams.single_segment = false;
    wparams.print_special = false;
    wparams.print_progress = false;
    wparams.print_realtime = false;
    wparams.print_timestamps = false;
    wparams.suppress_blank = true;
    wparams.suppress_nst = true;
    if (prompt_c != NULL && prompt_c[0] != '\0') {
        wparams.initial_prompt = prompt_c;
        wparams.carry_initial_prompt = true;
    }

    struct whisper_context *ctx = (struct whisper_context *)(uintptr_t)ctx_h;
    int rc = whisper_full(ctx, wparams, pcm + start, (int)trimmed_len);
    free(lang_c);
    free(prompt_c);

    if (rc != 0) {
        return -1;
    }

    int n_seg = whisper_full_n_segments(ctx);
    size_t total = 0;
    for (int i = 0; i < n_seg; i++) {
        const char *seg = whisper_full_get_segment_text(ctx, i);
        if (seg != NULL) {
            total += strlen(seg);
        }
    }
    if (total == 0) {
        return 0;
    }

    char *joined = (char *)malloc(total + 1u);
    if (joined == NULL) {
        return -1;
    }
    size_t off = 0;
    for (int i = 0; i < n_seg; i++) {
        const char *seg = whisper_full_get_segment_text(ctx, i);
        if (seg != NULL) {
            size_t slen = strlen(seg);
            memcpy(joined + off, seg, slen);
            off += slen;
        }
    }
    joined[off] = '\0';

    size_t head = 0;
    while (head < off && is_ascii_ws(joined[head])) {
        head++;
    }
    size_t tail = off;
    while (tail > head && is_ascii_ws(joined[tail - 1u])) {
        tail--;
    }

    size_t trimmed_text_len = tail - head;
    if (out_len != NULL) {
        *out_len = (uint64_t)trimmed_text_len;
    }
    if (trimmed_text_len == 0) {
        free(joined);
        return 0;
    }
    if (out_text == NULL || trimmed_text_len > out_cap) {
        free(joined);
        return 1;
    }
    memcpy(out_text, joined + head, trimmed_text_len);
    free(joined);
    return 0;
}
