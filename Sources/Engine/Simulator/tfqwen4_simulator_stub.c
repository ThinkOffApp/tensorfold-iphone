// Simulator builds only. vendor/ios/libtfqwen4.a is built for iPhone hardware and cannot be linked into a Simulator
// build, so project.yml leaves it out there and these stand-ins answer every call with an error instead. On a phone
// this file compiles to nothing and the real library is linked as before.
#include <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#include <string.h>
#include "tfqwen4.h"

static int no_engine(TFQwen4Stats *stats) {
    if (stats) {
        memset(stats, 0, sizeof *stats);
        stats->error_code = -1;
        strncpy(stats->error_name, "NoEngineInSimulator", sizeof stats->error_name - 1);
    }
    return -1;
}

int tf_qwen4_greedy(const char *model_dir, const uint32_t *prompt, size_t prompt_len, uint32_t *out, size_t max_new,
                    size_t context, TFQwen4Stats *stats) {
    return no_engine(stats);
}

TFQwen4Session *tf_qwen4_open(const char *model_dir, size_t context, TFQwen4Stats *stats) {
    no_engine(stats);
    return NULL;
}

int tf_qwen4_chat(TFQwen4Session *session, const char *text, size_t text_len, size_t max_new, float temperature,
                  TFQwen4Piece piece, void *user, TFQwen4Stats *stats) {
    return no_engine(stats);
}

int tf_qwen4_chat_image(TFQwen4Session *session, const char *text, size_t text_len,
                        const uint16_t *image_rows_bf16, uint32_t grid_h, uint32_t grid_w,
                        size_t max_new, float temperature, TFQwen4Piece piece, void *user, TFQwen4Stats *stats) {
    return no_engine(stats);
}

int tf_qwen4_tool_result(TFQwen4Session *session, const char *text, size_t text_len, size_t max_new,
                         float temperature, TFQwen4Piece piece, void *user, TFQwen4Stats *stats) {
    return no_engine(stats);
}

int tf_qwen4_prime(TFQwen4Session *session, TFQwen4Stats *stats) { return no_engine(stats); }
int tf_qwen4_reset(TFQwen4Session *session) { return -1; }
void tf_qwen4_close(TFQwen4Session *session) {}
#endif
