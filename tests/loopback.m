// Read only BlackHole 2ch, checking for the generated test tone without recording sound.
#import "../Audio.m"
#include <unistd.h>
static _Atomic int matches;
static OSStatus inspect(AudioObjectID d, const AudioTimeStamp *now,const AudioBufferList *in,
                        const AudioTimeStamp *it,AudioBufferList *out,const AudioTimeStamp *ot,void *ctx) {
    if (!in->mNumberBuffers) return 0;
    AudioBuffer b=in->mBuffers[0];
    if (!b.mData || !b.mNumberChannels) return 0;
    int n=b.mDataByteSize/(4*b.mNumberChannels);
    float *signal=b.mData;
    double a=0,beta=0;
    for (int i=0;i<n;i++) {
        double x=signal[i*b.mNumberChannels];
        a+=x*cos(2*M_PI*i/48.);
        beta+=x*sin(2*M_PI*i/48.);
    }
    if (hypot(a,beta)>n*.025) atomic_fetch_add(&matches,1);
    return 0;
}
int main(void) {
    if (!openOutput()) return 1;
    AudioDeviceIOProcID check;
    if (AudioDeviceCreateIOProcID(hole,inspect,NULL,&check) || AudioDeviceStart(hole,check)) return 2;
    puts("ready"); fflush(stdout);
    sleep(3);
    AudioDeviceStop(hole,check); AudioDeviceDestroyIOProcID(hole,check);
    closeOutput();
    int n=atomic_load(&matches);
    printf("BlackHole: %d input buffers with 1 kHz tone\n",n);
    return n>85 ? 0 : 3;
}
