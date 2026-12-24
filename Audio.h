#include <stdbool.h>
#include <stdint.h>
bool openOutput(void);
void closeOutput(void);
void watchReference(void);
void stopReference(void);
bool checkAudio(void);
void setEchoMode(bool enabled,bool halfDuplex);
void reportAudio(void);
void resetStream(bool denoise);
uint32_t outputBuffered(void);
uint32_t outputTarget(void);
void setDrift(int32_t ppm);
// A null pointer means a missing packet, distinct from digital silence.
void feedFrame(const void *pcm);
