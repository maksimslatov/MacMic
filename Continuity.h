// 48 kHz mono PCM. Used only by the serial receiver worker.
#pragma once
#include <stdint.h>
#include <math.h>
#include <string.h>

enum { Frame = 480, History = Frame*4 };
typedef struct {
    int16_t history[History];
    unsigned period, gap;
    float periodicity, voiceMix, stable;
} Continuity;

// Compare the newest 20 ms to the preceding waveform, downsampling the
// search but refining the winning period at the original sample rate.
static float similarity(const int16_t *end, int lag) {
    float aa=0, bb=0, ab=0;
    for (int i=-2*Frame; i<0; i+=6) {
        float a=end[i], b=end[i-lag];
        aa+=a*a; bb+=b*b; ab+=a*b;
    }
    return 2*ab/(aa+bb+1.f);
}
static void trackPitch(Continuity *s) {
    const int16_t *end=s->history+History;
    float best=0;
    int lag=Frame;
    for (int i=48;i<=800;i+=4) {
        float score=similarity(end,i);
        if (score>best) { best=score; lag=i; }
    }
    int center=lag;
    for (int i=center-3;i<=center+3;i++) {
        float score=similarity(end,i);
        if (score>best) { best=score; lag=i; }
    }
    s->period=best>.45f ? lag : Frame;
    s->periodicity=best;
}
static float predict(const Continuity *s,unsigned ahead) {
    if (!s->period) return 0;
    unsigned i=s->gap+ahead;
    // Hold one voiced packet, then decay to silence over another 30 ms.
    float gain=s->periodicity>.65f ? (4*Frame-(float)i)/(3*Frame) : 1.f-i/(float)Frame;
    return s->history[History-s->period+i%s->period]*fminf(1,fmaxf(0,gain));
}
static void prepareFrame(Continuity *s,const void *pcm,int16_t *out) {
    if (!pcm) {
        for (unsigned i=0;i<Frame;i++) out[i]=lrintf(predict(s,i));
        s->gap+=Frame;
        return;
    }
    memcpy(out,pcm,Frame*sizeof(*out));
    if (s->gap) {
        for (unsigned i=0;i<144;i++) {
            float w=i/144.f;
            out[i]=lrintf((1-w)*predict(s,i)+w*out[i]);
        }
        memset(s->history,0,sizeof(s->history));
        s->gap=0;
    }
    memmove(s->history,s->history+Frame,(History-Frame)*sizeof(*out));
    memcpy(s->history+History-Frame,pcm,Frame*sizeof(*out));
    trackPitch(s);
}
