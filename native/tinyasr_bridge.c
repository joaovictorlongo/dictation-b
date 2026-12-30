#include "dictation_bridge.h"
#include "tinyasr.h"

#include <dispatch/dispatch.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

static void gcd_parallel_for(void *user, size_t n, tinyasr_task task, void *ctx) {
    (void)user;
    if (n == 0 || task == NULL) {
        return;
    }
    dispatch_apply_f(n, DISPATCH_APPLY_AUTO, ctx, task);
}

static uint32_t detect_perf_cores(void) {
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
    return (uint32_t)cores;
}

static char *dup_cstr(const uint8_t *ptr, size_t len) {
    char *s = (char *)malloc(len + 1);
    if (s == NULL) {
        return NULL;
    }
    if (len > 0 && ptr != NULL) {
        memcpy(s, ptr, len);
    }
    s[len] = '\0';
    return s;
}

static void write_err(const char *msg, uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len) {
    if (msg == NULL) {
        msg = "unknown error";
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

static int32_t copy_json_out(const char *json, int32_t ok_code, int32_t trunc_code,
                             uint8_t *out_json, size_t out_cap, uint64_t *out_len) {
    if (json == NULL) {
        if (out_len != NULL) {
            *out_len = 0;
        }
        return ok_code;
    }
    size_t len = strlen(json);
    if (out_len != NULL) {
        *out_len = (uint64_t)len;
    }
    if (len == 0) {
        return ok_code;
    }
    if (out_json == NULL || len > out_cap) {
        return trunc_code;
    }
    memcpy(out_json, json, len);
    return ok_code;
}

uint64_t db_asr_load(const uint8_t *asr_path, size_t asr_len,
                     const uint8_t *vad_path, size_t vad_len,
                     uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len) {
    if (out_err_len != NULL) {
        *out_err_len = 0;
    }
    char *asr_c = dup_cstr(asr_path, asr_len);
    char *vad_c = dup_cstr(vad_path, vad_len);
    if (asr_c == NULL || vad_c == NULL) {
        free(asr_c);
        free(vad_c);
        write_err("out of memory allocating model paths", err_buf, err_cap, out_err_len);
        return 0;
    }
    char err[512];
    err[0] = '\0';
    tinyasr_models *m = tinyasr_load_file(asr_c, vad_c, err, sizeof(err));
    free(asr_c);
    free(vad_c);
    if (m == NULL) {
        write_err(err[0] ? err : "tinyasr_load_file failed", err_buf, err_cap, out_err_len);
        return 0;
    }
    uint32_t p_cores = detect_perf_cores();
    tinyasr_set_parallel_for(m, gcd_parallel_for, NULL, p_cores);
    return (uint64_t)(uintptr_t)m;
}

void db_asr_free(uint64_t models_h) {
    if (models_h == 0) {
        return;
    }
    tinyasr_free((tinyasr_models *)(uintptr_t)models_h);
}

uint32_t db_asr_chunk_ms(uint64_t models_h) {
    if (models_h == 0) {
        return 0;
    }
    return tinyasr_chunk_ms((const tinyasr_models *)(uintptr_t)models_h);
}

uint32_t db_asr_lang_count(uint64_t models_h) {
    if (models_h == 0) {
        return 0;
    }
    return tinyasr_lang_count((const tinyasr_models *)(uintptr_t)models_h);
}

int32_t db_asr_lang_at(uint64_t models_h, uint32_t idx,
                       uint8_t *out_buf, size_t out_cap, uint64_t *out_len) {
    if (out_len != NULL) {
        *out_len = 0;
    }
    if (models_h == 0) {
        return -1;
    }
    const char *lang = tinyasr_lang((const tinyasr_models *)(uintptr_t)models_h, idx);
    if (lang == NULL) {
        return -1;
    }
    return copy_json_out(lang, 0, 1, out_buf, out_cap, out_len);
}

uint64_t db_asr_session_new(uint64_t models_h,
                            const uint8_t *lang, size_t lang_len,
                            uint32_t beam, int32_t low_cpu,
                            uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len) {
    if (out_err_len != NULL) {
        *out_err_len = 0;
    }
    if (models_h == 0) {
        write_err("null models handle", err_buf, err_cap, out_err_len);
        return 0;
    }
    char *lang_c = dup_cstr(lang, lang_len);
    if (lang_c == NULL) {
        write_err("out of memory allocating lang", err_buf, err_cap, out_err_len);
        return 0;
    }
    char err[512];
    err[0] = '\0';
    tinyasr_session *s = tinyasr_session_new(
        (const tinyasr_models *)(uintptr_t)models_h,
        lang_c, NULL, beam, low_cpu, err, sizeof(err));
    free(lang_c);
    if (s == NULL) {
        write_err(err[0] ? err : "tinyasr_session_new failed", err_buf, err_cap, out_err_len);
        return 0;
    }
    return (uint64_t)(uintptr_t)s;
}

void db_asr_session_set_context(uint64_t sess_h, const uint8_t *vocab, size_t vocab_len) {
    if (sess_h == 0) {
        return;
    }
    tinyasr_session *s = (tinyasr_session *)(uintptr_t)sess_h;
    if (vocab == NULL || vocab_len == 0) {
        tinyasr_session_set_context(s, NULL, NULL, NULL, 0.0f);
        return;
    }
    char *vocab_c = dup_cstr(vocab, vocab_len);
    if (vocab_c == NULL) {
        return;
    }
    tinyasr_session_set_context(s, vocab_c, NULL, NULL, 1.5f);
    free(vocab_c);
}

int32_t db_asr_session_push(uint64_t sess_h,
                            const float *pcm, size_t pcm_len,
                            uint8_t *out_json, size_t out_cap, uint64_t *out_len) {
    if (out_len != NULL) {
        *out_len = 0;
    }
    if (sess_h == 0) {
        return -1;
    }
    if (pcm == NULL && pcm_len > 0) {
        return -1;
    }
    const char *json = tinyasr_session_push((tinyasr_session *)(uintptr_t)sess_h, pcm, pcm_len);
    return copy_json_out(json, 0, 1, out_json, out_cap, out_len);
}

int32_t db_asr_session_finish(uint64_t sess_h,
                              uint8_t *out_json, size_t out_cap, uint64_t *out_len) {
    if (out_len != NULL) {
        *out_len = 0;
    }
    if (sess_h == 0) {
        return -1;
    }
    const char *json = tinyasr_session_finish((tinyasr_session *)(uintptr_t)sess_h);
    return copy_json_out(json, 0, 1, out_json, out_cap, out_len);
}

void db_asr_session_free(uint64_t sess_h) {
    if (sess_h == 0) {
        return;
    }
    tinyasr_session_free((tinyasr_session *)(uintptr_t)sess_h);
}

uint64_t db_asr_file_new(uint64_t models_h,
                         const uint8_t *lang, size_t lang_len,
                         uint32_t beam,
                         uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len) {
    if (out_err_len != NULL) {
        *out_err_len = 0;
    }
    if (models_h == 0) {
        write_err("null models handle", err_buf, err_cap, out_err_len);
        return 0;
    }
    char *lang_c = dup_cstr(lang, lang_len);
    if (lang_c == NULL) {
        write_err("out of memory allocating lang", err_buf, err_cap, out_err_len);
        return 0;
    }
    char err[512];
    err[0] = '\0';
    tinyasr_file *f = tinyasr_file_new(
        (const tinyasr_models *)(uintptr_t)models_h,
        lang_c, beam, err, sizeof(err));
    free(lang_c);
    if (f == NULL) {
        write_err(err[0] ? err : "tinyasr_file_new failed", err_buf, err_cap, out_err_len);
        return 0;
    }
    return (uint64_t)(uintptr_t)f;
}

void db_asr_file_set_context(uint64_t file_h, const uint8_t *vocab, size_t vocab_len) {
    if (file_h == 0) {
        return;
    }
    tinyasr_file *f = (tinyasr_file *)(uintptr_t)file_h;
    if (vocab == NULL || vocab_len == 0) {
        tinyasr_file_set_context(f, NULL, NULL, NULL, 0.0f);
        return;
    }
    char *vocab_c = dup_cstr(vocab, vocab_len);
    if (vocab_c == NULL) {
        return;
    }
    tinyasr_file_set_context(f, vocab_c, NULL, NULL, 1.5f);
    free(vocab_c);
}

void db_asr_file_push(uint64_t file_h, const float *pcm, size_t pcm_len) {
    if (file_h == 0 || (pcm == NULL && pcm_len > 0)) {
        return;
    }
    tinyasr_file_push((tinyasr_file *)(uintptr_t)file_h, pcm, pcm_len);
}

void db_asr_file_finish(uint64_t file_h) {
    if (file_h == 0) {
        return;
    }
    tinyasr_file_finish((tinyasr_file *)(uintptr_t)file_h);
}

int32_t db_asr_file_next(uint64_t file_h,
                         uint8_t *out_json, size_t out_cap, uint64_t *out_len) {
    if (out_len != NULL) {
        *out_len = 0;
    }
    if (file_h == 0) {
        return -1;
    }
    const char *json = tinyasr_file_next((tinyasr_file *)(uintptr_t)file_h);
    if (json == NULL) {
        return 0;
    }
    return copy_json_out(json, 1, 2, out_json, out_cap, out_len);
}

void db_asr_file_free(uint64_t file_h) {
    if (file_h == 0) {
        return;
    }
    tinyasr_file_free((tinyasr_file *)(uintptr_t)file_h);
}
