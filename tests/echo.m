// Deterministic two-talker tests. No sound is played or recorded.
#import "../Audio.m"
#include <assert.h>

enum { LEN=48000*10 };
static float farEnd[LEN], nearEnd[LEN];
static int readVoice(float *voice,const char *file) {
    FILE *f=fopen(file,"rb");
    assert(f);
    int count=fread(voice,sizeof(float),LEN,f);
    fclose(f);
    assert(count>48000);
    return count;
}
static float sample(const float *voice,int len,int index) {
    return index<0 ? 0 : voice[index%len];
}
static int farLen, nearLen;
static float remote(int i) {return sample(farEnd,farLen,i);}
static float local(int i) {return sample(nearEnd,nearLen,i);}

static void simulate(int rate,int latency,bool jitter,bool overlap,bool change,bool noisyRoom) {
    setEchoMode(true,false);
    resetStream(true);
    atomic_store(&referenceRate,rate);
    int cursor=0, delay=latency*48+17;
    double echoEnergy=0, localEnergy=0, result=0, startup=0, original=0;
    // Correlation with the independent near-end talker at several candidate offsets.
    double dots[260]={}, nearNorm[260]={};
    for (int frame=0;frame<1400;frame++) {
        if (change && frame==650) delay+=48*65;
        int drift=jitter ? frame*N/10000 : 0;
        int burst=jitter && frame%23<4 ? 4-frame%23 : 0;
        int due=(frame+1+burst)*(rate/100);
        int size=jitter ? 512 : rate/100;
        while (cursor+size<=due) {
            float x[960];
            for(int i=0;i<size;i++) {
                double k=(cursor+i)*48000./rate;
                int p=floor(k);
                x[i]=remote(p)+(k-p)*(remote(p+1)-remote(p));
            }
            AudioBufferList list={1,{{1,size*sizeof(float),x}}};
            recordRef(0,NULL,&list,NULL,NULL,NULL,NULL);
            cursor+=size;
        }
        int16_t pcm[N];
        for(int i=0;i<N;i++) {
            int k=frame*N+i;
            int p=k-delay+drift;
            float echo=.30f*remote(p)+.12f*remote(p-357)-.07f*remote(p-961)+.04f*remote(p-2201);
            if (noisyRoom) {
                // Non-linear speaker response plus uncorrelated mic noise.
                echo=.4f*tanhf(1.9f*echo)+.001f*((rand()%20001)/10000.f-1);
            }
            float voice=overlap && frame>=500 ? local(k) : 0;
            pcm[i]=lrintf(32767*fminf(1,fmaxf(-1,echo+voice)));
            if(frame>=850) { echoEnergy+=echo*echo; localEnergy+=voice*voice; }
            if(frame<200) original+=echo*echo;
        }
        feedFrame(pcm);
        uint64_t t=atomic_load(&mic.tail);
        for(int i=0;i<N;i++) {
            float out=mic.data[(t+i)&MASK];
            assert(isfinite(out));
            if (frame<200) startup+=out*out;
            if (frame<850) continue;
            result+=out*out;
            if (overlap && i%8==0) for (int d=0;d<260;d++) {
                float v=local(frame*N+i-d*8);
                dots[d]+=v*out;
                nearNorm[d]+=v*v;
            }
        }
        atomic_store(&mic.tail,t+N);
    }
    double best=0;
    for(int d=0;d<260;d++) if(nearNorm[d]>0) best=fmax(best,dots[d]/sqrt(result/8*nearNorm[d]));
    double db=10*log10(result/(overlap?localEnergy:echoEnergy));
    printf("%d Hz + %d ms%s%s%s · first 2s %.1f dB, %s %.1f dB, correlation %.2f, resets %d\n",
           rate,latency,jitter?" + jitter/drift":"",change?" + delay step":"",noisyRoom?" + distortion/noise":"",
           10*log10(startup/original),overlap?"near talker":"residual",db,best,resets);
    fflush(stdout);
    assert(10*log10(startup/original)<-12);
    assert(overlap ? db>-10 && best>.45 : db < -20);
    assert(resets==0);
    atomic_store(&referenceRate,0);
}

static void quietSpeaker(void) {
    setEchoMode(true,false);
    resetStream(true);
    atomic_store(&referenceRate,48000);
    atomic_store(&lastSound,0);
    float silence[N]={};
    AudioBufferList list={1,{{1,sizeof(silence),silence}}};
    double before=0,after=0;
    for (int f=0;f<600;f++) {
        int16_t pcm[N];
        for (int i=0;i<N;i++) {
            float x=local(f*N+i);
            before+=x*x;
            pcm[i]=lrintf(32767*x);
        }
        recordRef(0,NULL,&list,NULL,NULL,NULL,NULL);
        feedFrame(pcm);
        uint64_t t=atomic_load(&mic.tail);
        for (int i=0;i<N;i++) {
            float y=mic.data[(t+i)&MASK];
            after+=y*y;
        }
        atomic_store(&mic.tail,t+N);
    }
    double db=10*log10(after/before);
    printf("Silent speaker, local speech %.1f dB\n",db);
    assert(ready && !verified && !gated && db>-6 && db<3);
    atomic_store(&referenceRate,0);
}

int main(void) {
    farLen=readVoice(farEnd,".build/far.f32");
    nearLen=readVoice(nearEnd,".build/near.f32");
    quietSpeaker();
    simulate(48000,40,false,false,false,false);
    simulate(48000,80,true,false,false,false);
    simulate(48000,160,true,false,true,false);
    simulate(44100,65,true,false,false,false);
    simulate(48000,90,true,true,false,false);
    simulate(48000,25,true,false,false,true);
    simulate(48000,320,true,false,false,true);
    closeOutput();
}
