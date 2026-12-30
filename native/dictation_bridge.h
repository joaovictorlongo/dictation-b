#ifndef DICTATION_BRIDGE_H
#define DICTATION_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---- TinyASR bridge ----
uint64_t db_asr_load(const uint8_t *asr_path, size_t asr_len,
                     const uint8_t *vad_path, size_t vad_len,
                     uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len);
void db_asr_free(uint64_t models_h);
uint32_t db_asr_chunk_ms(uint64_t models_h);
uint32_t db_asr_lang_count(uint64_t models_h);
int32_t db_asr_lang_at(uint64_t models_h, uint32_t idx,
                       uint8_t *out_buf, size_t out_cap, uint64_t *out_len);

uint64_t db_asr_session_new(uint64_t models_h,
                            const uint8_t *lang, size_t lang_len,
                            uint32_t beam, int32_t low_cpu,
                            uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len);
void db_asr_session_set_context(uint64_t sess_h, const uint8_t *vocab, size_t vocab_len);
int32_t db_asr_session_push(uint64_t sess_h,
                            const float *pcm, size_t pcm_len,
                            uint8_t *out_json, size_t out_cap, uint64_t *out_len);
int32_t db_asr_session_finish(uint64_t sess_h,
                              uint8_t *out_json, size_t out_cap, uint64_t *out_len);
void db_asr_session_free(uint64_t sess_h);

uint64_t db_asr_file_new(uint64_t models_h,
                         const uint8_t *lang, size_t lang_len,
                         uint32_t beam,
                         uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len);
void db_asr_file_set_context(uint64_t file_h, const uint8_t *vocab, size_t vocab_len);
void db_asr_file_push(uint64_t file_h, const float *pcm, size_t pcm_len);
void db_asr_file_finish(uint64_t file_h);
int32_t db_asr_file_next(uint64_t file_h,
                         uint8_t *out_json, size_t out_cap, uint64_t *out_len);
void db_asr_file_free(uint64_t file_h);

// ---- whisper.cpp (Apple Metal) bridge ----
uint64_t db_whisper_load(const uint8_t *model_path, size_t model_len,
                         uint8_t *err_buf, size_t err_cap, uint64_t *out_err_len);
void db_whisper_free(uint64_t ctx_h);
int32_t db_whisper_transcribe(uint64_t ctx_h,
                              const float *pcm, size_t pcm_len,
                              const uint8_t *lang, size_t lang_len,
                              const uint8_t *prompt, size_t prompt_len,
                              uint8_t *out_text, size_t out_cap, uint64_t *out_len);

// ---- macOS audio, timing, accessibility, direct insert, menu bar UI ----
int32_t db_audio_start(void);
uint64_t db_audio_read(float *out_pcm, size_t out_cap);
void db_audio_stop(void);
void db_sleep_ms(uint32_t ms);

int32_t db_check_accessibility(int32_t prompt);
int32_t db_inject_text(const uint8_t *text, size_t text_len, int32_t allow_direct);

int32_t db_ui_init(const uint8_t *langs_nl, size_t langs_len,
                   const uint8_t *active_lang, size_t active_len,
                   const uint8_t *active_engine, size_t engine_len);
int32_t db_ui_poll_event(uint32_t timeout_ms,
                         uint8_t *out_arg, size_t arg_cap, uint64_t *out_arg_len);
void db_ui_set_state(int32_t state,
                     const uint8_t *subtitle, size_t subtitle_len,
                     const uint8_t *last_text, size_t last_len);
void db_ui_set_engine(const uint8_t *engine, size_t engine_len);
void db_ui_notify_result(int32_t kind, const uint8_t *label, size_t label_len);
void db_ui_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif
