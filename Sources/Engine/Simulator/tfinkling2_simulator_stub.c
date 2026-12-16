// Simulator builds only. vendor/ios/libtfinkling2.a is built for iPhone hardware and cannot be linked into a Simulator
// build, so project.yml leaves it out there and these stand-ins answer every call with an error instead. On a phone
// this file compiles to nothing and the real library is linked.
#include <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#include <string.h>
#include "tfinkling2.h"

static int no_engine(TFInkling2Stats *stats) {
    if (stats) {
        memset(stats, 0, sizeof *stats);
        strncpy(stats->error_name, "NoEngineInSimulator", sizeof stats->error_name - 1);
    }
    return -1;
}

int tf_inkling2_greedy(const char *model_dir, const uint32_t *prompt_ids, size_t prompt_len, uint32_t *out_ids,
                       size_t max_new, size_t max_context, TFInkling2Stats *stats) {
    return no_engine(stats);
}

TFInkling2Session *tf_inkling2_open(const char *model_dir, size_t context, TFInkling2Stats *stats) {
    no_engine(stats);
    return NULL;
}

int tf_inkling2_chat(TFInkling2Session *session, const char *text, size_t text_len, size_t max_new, float temperature,
                     TFInkling2Piece piece, void *user, TFInkling2Stats *stats) {
    return no_engine(stats);
}

int tf_inkling2_reset(TFInkling2Session *session) { return -1; }

void tf_inkling2_close(TFInkling2Session *session) {}
#endif
