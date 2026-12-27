#ifndef WhisperBridge_h
#define WhisperBridge_h

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct QPWhisperContext QPWhisperContext;

QPWhisperContext * QPWhisperCreate(const char * modelPath);
void QPWhisperDestroy(QPWhisperContext * context);
/// Returns a malloc'd UTF-8 string that the caller must free, or NULL.
char * QPWhisperTranscribe(QPWhisperContext * context, const float * samples, int sampleCount, const char * language);

#ifdef __cplusplus
}
#endif

#endif
