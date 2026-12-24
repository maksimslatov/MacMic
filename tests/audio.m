// Offline checks. No microphone or system output is opened.
#import "../Audio.m"
#include <assert.h>
static double energy(const float *x) {
    double e=0;
    for (int i=0;i<N;i++) e+=x[i]*x[i];
    return e;
}
static void test(bool clicks) {
    resetStream(true);
    float samples[N];
    int16_t pcm[N];
    double before=0,after=0;
    int frames=0;
    while (frames<600) {
        if (!clicks && fread(pcm,2,N,stdin)!=N) break;
        if (clicks) {
            for (int i=0;i<N;i++) pcm[i]=frames%17==0 && i<160 ? (rand()%14000-7000)*exp(-i/48.) : 0;
        }
        feedFrame(pcm);
        uint64_t t=atomic_load(&mic.tail);
        for(int i=0;i<N;i++) {
            before+=pcm[i]*(double)pcm[i];
            samples[i]=mic.data[(t+i)&MASK]*32768.f;
            assert(isfinite(samples[i]));
        }
        after+=energy(samples);
        atomic_store(&mic.tail,t+N);
        frames++;
    }
    double db=10*log10(after/before);
    printf("%s %d frames: %.1f dB\n", clicks ? "synthetic clicks" : "speech",frames,db);
    assert(frames>100 && (clicks ? db< -6 : db> -10));
}

static void echoTest(void) {
    resetStream(false);
    atomic_store(&referenceRate,48000);
    int16_t pcm[N], past[6][N]={};
    double before=0,after=0;
    for (int frame=0;frame<900;frame++) {
        uint64_t h=atomic_load(&reference.head);
        for (int i=0;i<N;i++) {
            int16_t x=rand()%20000-10000;
            reference.data[(h+i)&MASK]=x/32768.f;
            pcm[i]=past[(frame+2)%6][i]/3;
            past[frame%6][i]=x;
        }
        atomic_store(&reference.head,h+N);
        feedFrame(pcm);
        uint64_t t=atomic_load(&mic.tail);
        if (frame>=600) for (int i=0;i<N;i++) {
            before+=pcm[i]*(double)pcm[i];
            float y=mic.data[(t+i)&MASK]*32768;
            after+=y*y;
        }
        atomic_store(&mic.tail,t+N);
    }
    double db=10*log10(after/before);
    printf("40 ms artificial echo: %.1f dB\n",db);
    assert(db< -12);
    atomic_store(&referenceRate,0);
}


static void gateTest(void) {
    // Right-only sound must also hold the mic closed for a split stereo tap.
    setEchoMode(true,true);
    resetStream(false);
    int16_t voice[N];
    float left[N]={}, right[N]={};
    for (int i=0;i<N;i++) voice[i]=6000*sin(i*.13);
    struct {UInt32 count; AudioBuffer buffers[2];} split={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
    atomic_store(&lastSound,0);
    atomic_store(&referenceRate,48000);
    bool resumed=false;
    for (int frame=0;frame<100;frame++) {
        right[10]=frame==10 || frame==85 ? .4f : 0;
        uint64_t h=atomic_load(&reference.head);
        if (frame<94) recordRef(0,NULL,(AudioBufferList*)&split,NULL,NULL,NULL,NULL);
        if (frame==10) assert(fabsf(reference.data[(h+10)&MASK]-.2f)<1e-5);
        feedFrame(voice);
        uint64_t t=atomic_load(&mic.tail);
        for (int i=0;i<N;i++) {
            float x=mic.data[(t+i)&MASK];
            if (frame<55 || frame>=85) assert(x==0);
            if (frame>60 && frame<85 && fabsf(x)>.01f) resumed=true;
        }
        atomic_store(&mic.tail,t+N);
    }
    assert(resumed);
    stopReference();
    feedFrame(voice);
    assert(gated && !ready);
    atomic_store(&mic.tail,atomic_load(&mic.head));
    setEchoMode(false,false);
    puts("Split stereo / strict startup, mute, tail, resume, tap loss: OK");
}

static void renderTest(void) {
    resetStream(false);
    int16_t frame[N];
    float stereo[512*2];
    AudioBufferList list={1,{{2,sizeof(stereo),stereo}}};
    play(0,NULL,NULL,NULL,&list,NULL,NULL);
    for (int i=0;i<N;i++) frame[i]=4096;
    for (int i=0;i<3;i++) feedFrame(frame);
    play(0,NULL,NULL,NULL,&list,NULL,NULL);
    for (int i=48;i<512;i++) assert(stereo[2*i]==.125f && stereo[2*i+1]==.125f);
    puts("PCM → dual mono: OK");
}

int main(void) {
    test(false);
    test(true);
    echoTest();
    gateTest();
    renderTest();
    closeOutput();
    return 0;
}
