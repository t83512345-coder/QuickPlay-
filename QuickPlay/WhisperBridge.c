#include "WhisperBridge.h"
#include "whisper.h"

#include <stdlib.h>
#include <string.h>

struct QPWhisperContext {
    struct whisper_context * ctx;
};

QPWhisperContext * QPWhisperCreate(const char * modelPath) {
    if (modelPath == NULL) {
        return NULL;
    }
    struct whisper_context_params params = whisper_context_default_params();
    params.use_gpu = false;
    struct whisper_context * ctx = whisper_init_from_file_with_params(modelPath, params);
    if (ctx == NULL) {
        return NULL;
    }
    QPWhisperContext * wrapper = (QPWhisperContext *)calloc(1, sizeof(QPWhisperContext));
    if (wrapper == NULL) {
        whisper_free(ctx);
        return NULL;
    }
    wrapper->ctx = ctx;
    return wrapper;
}

void QPWhisperDestroy(QPWhisperContext * context) {
    if (context == NULL) {
        return;
    }
    if (context->ctx != NULL) {
        whisper_free(context->ctx);
    }
    free(context);
}

char * QPWhisperTranscribe(QPWhisperContext * context, const float * samples, int sampleCount, const char * language) {
    if (context == NULL || context->ctx == NULL || samples == NULL || sampleCount <= 0) {
        return NULL;
    }

    struct whisper_full_params params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.print_special = false;
    params.no_timestamps = true;
    params.single_segment = false;
    params.no_context = true;
    params.n_threads = 4;
    if (language != NULL && language[0] != '\0' && strcmp(language, "auto") != 0) {
        params.language = language;
        params.detect_language = false;
    } else {
        params.language = "auto";
        params.detect_language = true;
    }

    if (whisper_full(context->ctx, params, samples, sampleCount) != 0) {
        return NULL;
    }

    const int segments = whisper_full_n_segments(context->ctx);
    size_t total = 1;
    for (int i = 0; i < segments; ++i) {
        const char * text = whisper_full_get_segment_text(context->ctx, i);
        if (text != NULL) {
            total += strlen(text) + 1;
        }
    }

    char * joined = (char *)calloc(total, 1);
    if (joined == NULL) {
        return NULL;
    }
    int emitted = 0;
    for (int i = 0; i < segments; ++i) {
        const char * text = whisper_full_get_segment_text(context->ctx, i);
        if (text == NULL || text[0] == '\0') {
            continue;
        }
        if (emitted > 0) {
            strcat(joined, "\n");
        }
        strcat(joined, text);
        emitted += 1;
    }
    return joined;
}
