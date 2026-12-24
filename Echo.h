#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
// All functions run on the serial receiver queue, never on a CoreAudio thread.
void echoClose(void);
bool echoOpen(int renderRate);
bool echoRender(const float *render);
bool echoCapture(const float *capture, float *output);
int echoDelayMs(void);
#ifdef __cplusplus
}
#endif
