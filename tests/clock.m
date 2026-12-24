// Simulate BlackHole callbacks without touching any audio device.
#import "../Audio.m"

double renderRMS(void) {
    float stereo[512*2]={};
    AudioBufferList list={1,{{2,sizeof(stereo),stereo}}};
    play(0,NULL,NULL,NULL,&list,NULL,NULL);
    double power=0;
    for (int i=0;i<512;i++) power+=stereo[2*i]*stereo[2*i];
    return sqrt(power/512);
}
unsigned underrunCount(void) { return atomic_load(&underruns); }

void setTestReference(bool enabled) { atomic_store(&referenceRate,enabled?48000:0); }
void addTestReference(void) {
    float silence[512]={};
    AudioBufferList list={1,{{1,sizeof(silence),silence}}};
    recordRef(0,NULL,&list,NULL,NULL,NULL,NULL);
}
