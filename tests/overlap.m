// Offline comparison against the same voice through the same pipeline without playback.
#import "../Audio.m"
#include <assert.h>
enum { LEN=48000*10, FRAMES=1000 };
static float music[LEN], voice[LEN], other[LEN], baseline[LEN], result[LEN];
static int loadSamples(const char *file,float *x) {
    FILE *f=fopen(file,"rb");
    assert(f);
    int n=fread(x,sizeof(float),LEN,f);
    fclose(f);
    assert(n>48000);
    return n;
}
static void generate(void) {
    int n=loadSamples(".build/near.f32",voice);
    int m=loadSamples(".build/far.f32",other);
    double phase=0;
    const double melody[]={220,330,392,493.88,440,329.63,293.66,246.94};
    for (int i=0;i<LEN;i++) {
        // Continuous chords, bass, changing lead and short percussion transients.
        double t=i/48000., beat=fmod(t,.25);
        phase+=2*M_PI*melody[(i/12000)%8]/48000.;
        double hit=exp(-beat*40)*(rand()/(float)RAND_MAX-.5);
        music[i]=.10*sin(phase)+.06*sin(2*phase)+.04*sin(5*phase)+.16*sin(2*M_PI*110*t)
            +.09*sin(2*M_PI*261.63*t)+.07*sin(2*M_PI*329.63*t)+.23*hit;
        voice[i]=voice[i%n];
        other[i]=other[i%m];
    }
}
static float sample(const float *src,int i) {return src && i>=0 && i<LEN ? src[i] : 0;}
static void run(const float *playback,float leak,float level,float *output) {
    setEchoMode(true,false);
    resetStream(true);
    atomic_store(&referenceRate,48000);
    atomic_store(&lastSound,0);
    int cursor=0;
    for (int f=0;f<FRAMES;f++) {
        int extra=f%31<3 ? 3-f%31 : 0;
        while(cursor+512<=(f+1+extra)*N) {
            float block[512];
            for(int i=0;i<512;i++) block[i]=sample(playback,cursor+i);
            AudioBufferList list={1,{{1,sizeof(block),block}}};
            recordRef(0,NULL,&list,NULL,NULL,NULL,NULL);
            cursor+=512;
        }
        int16_t pcm[N];
        for (int i=0;i<N;i++) {
            int k=f*N+i, p=k-3401+k/16000;
            float echo=leak*(sample(playback,p)+.4f*sample(playback,p-333)-.25f*sample(playback,p-927));
            float local=(f>=240 && f<800) ? voice[k-240*N]*level : 0;
            pcm[i]=lrintf(32767*fminf(1,fmaxf(-1,echo+local)));
        }
        feedFrame(pcm);
        uint64_t t=atomic_load(&mic.tail);
        for(int i=0;i<N;i++) output[f*N+i]=mic.data[(t+i)&MASK];
        atomic_store(&mic.tail,t+N);
    }
    assert(ready && resets==0);
}
static void compare(const char *name,const float *src,float leak,float level) {
    run(src,leak,level,result);
    double ref=0,out=0,dot=0,tail=0,leaked=0;
    int lost=0,active=0;
    for(int f=240;f<FRAMES;f+=2) {
        double a=0,b=0,c=0;
        for(int i=f*N;i<(f+2)*N;i++) {
            a+=baseline[i]*baseline[i];
            b+=result[i]*result[i];
            c+=baseline[i]*result[i];
            if(f>=830) leaked+=leak*leak*src[i]*src[i];
        }
        if(f>=830) tail+=b;
        if(f>=810) continue;
        ref+=a; out+=b; dot+=c;
        if(a>level*level*.04) { active++; if (b<a*.1) lost++; }
    }
    // A 20 ms window losing at least 10 dB relative to the quiet baseline
    // counts as weak. Correlation catches unrelated sound masking that loss.
    assert(active>100 && ref>0 && out>0);
    double corr=dot/sqrt(ref*out);
    printf("%s gain %.1f dB, corr %.3f, weak %d/%d, tail %.1f dB\n",
        name,10*log10(out/ref),corr,lost,active,10*log10((tail+1e-18)/(leaked+1e-18)));
    fflush(stdout);
    bool strongEcho=leak>level;
    assert(corr>(strongEcho ? .70 : .88));
    assert(lost < active*(strongEcho ? .45 : .20));
    if (leak>0) assert(tail<leaked*.001);
    else assert(corr>.99);
}
static void steady(int frequency, bool background) {
    setEchoMode(true,false); resetStream(true);
    atomic_store(&referenceRate,48000);
    atomic_store(&lastSound,0);
    double lo=1,hi=0,sum=0; int weak=0;
    for(int f=0;f<1000;f++){
        float block[N]={}; int16_t pcm[N];
        for(int i=0;i<N;i++){
            int t=f*N+i;
            double a=2*M_PI*frequency*t/48000.;
            float x=frequency==440?.06*sin(a):.06*(sin(a)+.6*sin(2*a)+.33*sin(3*a)+.17*sin(5*a));
            if(background) {
                block[i]=music[t]+.4*other[t];
                if(t>3221) x+=.06*(music[t-3221]+.4*other[t-3221]);
            }
            pcm[i]=lrintf(32767*x);
        }
        AudioBufferList list={1,{{1,sizeof(block),block}}};
        recordRef(0,NULL,&list,NULL,NULL,NULL,NULL); feedFrame(pcm);
        uint64_t t=atomic_load(&mic.tail);
        double e=0;
        for(int i=0;i<N;i++){float v=mic.data[(t+i)&MASK]; e+=v*v;}
        atomic_store(&mic.tail,t+N);
        if(f>=100){e=sqrt(e/N);lo=fmin(lo,e);hi=fmax(hi,e);sum+=e;if(e<.012)weak++;}
    }
    // Threshold is about 11 dB below the input level. A pure tone can
    // also coincide with one of the notes of the accompaniment.
    assert(weak <= (background && frequency==440 ? 220 : 40));
    printf("%d Hz music %d low %.1f high %.1f avg %.1f weak %d/900\n",frequency,background,db(lo),db(hi),db(sum/900),weak); fflush(stdout);
}

int main(void) {
    generate();
    steady(440,false);
    steady(186,false);
    steady(440,true);
    steady(186,true);
    run(NULL,0,.2,baseline);
    compare("music isolated",music,0,.2);
    compare("music low",music,.015,.2);
    compare("music medium",music,.06,.2);
    compare("talk medium",other,.18,.2);
    run(NULL,0,.7,baseline);
    compare("music high",music,.22,.7);
    compare("talk high",other,.35,.7);
    for(int i=0;i<LEN;i++) music[i]=music[i]*.65f + other[i]*.6f;
    run(NULL,0,.2,baseline);
    compare("vocals",music,.06,.2);
    compare("vocals loud",music,.16,.2);
    compare("speech loud",other,.35,.2);
    closeOutput();
}
