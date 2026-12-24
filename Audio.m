#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#include <stdatomic.h>
#include <math.h>
#include <rnnoise.h>
#include <unistd.h>
#include <libproc.h>
#include "Echo.h"
#include "Audio.h"
#include "Continuity.h"
static Continuity continuity;

enum { N = 480, CAP = 16384, MASK = CAP-1 };
typedef struct {
    float data[CAP];
    _Atomic uint64_t head, tail;
} Ring;
static Ring mic, reference;
static _Atomic unsigned generation, underruns;
static _Atomic uint64_t flushBefore;
static _Atomic int drift;

uint32_t outputBuffered(void) {
    uint64_t h=atomic_load(&mic.head), t=atomic_load(&mic.tail);
    t=MAX(t,atomic_load(&flushBefore));
    return h>=t ? (uint32_t)(h-t) : 0;
}
void setDrift(int32_t ppm) { atomic_store(&drift,ppm); }
static unsigned block = 512;
uint32_t outputTarget(void) { return MAX(3*N,block+N); }
static AudioDeviceID hole, aggregate, tap;
static AudioDeviceIOProcID player, recorder;
// Only the reference queue creates/destroys taps. The stream worker owns all DSP.
static AudioDeviceID tappedOutput;
static double tappedRate;
static _Atomic unsigned referenceRate, referenceEpoch, overflows;
static _Atomic uint64_t lastSound;
static unsigned seenEpoch, seenOverflows, renderRate, missing, hold;
static bool ready, strict, gated, verified, expectEcho;
static unsigned startup, silentFrames;
static float renderPeak, micPeak, outputPeak;
static int resets;
static DenoiseState *noise;
static float dry[2][N], speech;
static int slot;
static OSStatus get(AudioObjectID obj, UInt32 selector, UInt32 scope, UInt32 size, void *data) {
    AudioObjectPropertyAddress a = {selector, scope, kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyData(obj, &a, 0, NULL, &size, data);
}
#define READ(obj, sel, value) get(obj, sel, kAudioObjectPropertyScopeGlobal, sizeof(value), &(value))

// Only the audio callback advances tail. No locks or heap allocation on the audio thread.
static OSStatus play(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *in,
                     const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    static unsigned seen;
    static double frac, correction;
    static bool primed;
    static float previous;
    static int ramp;
    if (!out->mNumberBuffers || !out->mBuffers[0].mNumberChannels) return 0;
    unsigned n = out->mBuffers[0].mDataByteSize / (sizeof(float)*out->mBuffers[0].mNumberChannels);
    unsigned g = atomic_load(&generation);
    uint64_t t = atomic_load(&mic.tail);
    if (seen != g) {
        seen = g; primed = false; t = atomic_load(&flushBefore);
        correction = frac = 0; previous = 0;
    }
    uint64_t h = atomic_load(&mic.head);
    if (!primed && h-t >= MAX(2*N,n+N)) { primed = true; ramp = 48; }
    correction += (atomic_load(&drift)*1e-6-correction)*.025;
    double rate = 1.0+correction;
    for (unsigned i=0; i<n; i++) {
        float sample;
        if (primed && h>t) {
            float a=mic.data[t & MASK], b=h>t+1 ? mic.data[(t+1) & MASK] : a;
            sample = a+(b-a)*frac;
            frac += rate;
            unsigned step=(unsigned)frac;
            t += MIN(step,h-t); frac -= step;
            if (ramp) sample *= 1.f - (ramp--)/48.f;
        } else {
            if (primed) atomic_fetch_add(&underruns,1);
            primed = false; frac = 0;
            sample = fabsf(previous) > .000001f ? previous*.94f : 0;
        }
        previous = sample;
        for (unsigned j=0; j<out->mNumberBuffers; j++) {
            AudioBuffer *b=&out->mBuffers[j];
            if (b->mData && (i+1)*b->mNumberChannels*sizeof(float)<=b->mDataByteSize)
                for (unsigned c=0;c<b->mNumberChannels;c++)
                    ((float *)b->mData)[i*b->mNumberChannels+c] = sample;
        }
    }
    atomic_store(&mic.tail,t);
    return 0;
}

static bool findHole(void) {
    AudioObjectPropertyAddress list = { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0 };
    UInt32 bytes=0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&list,0,NULL,&bytes) || !bytes) return false;
    AudioDeviceID devices[bytes/sizeof(AudioDeviceID)];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&list,0,NULL,&bytes,devices)) return false;
    for (int i=0;i<bytes/sizeof(AudioDeviceID);i++) {
        CFStringRef name=NULL;
        if (!READ(devices[i],kAudioObjectPropertyName,name) && name) {
            BOOL match=[CFBridgingRelease(name) isEqualToString:@"BlackHole 2ch"];
            if (match) { hole=devices[i]; break; }
        }
    }
    AudioStreamBasicDescription fmt={};
    if (!hole || get(hole,kAudioDevicePropertyStreamFormat,kAudioDevicePropertyScopeOutput,sizeof(fmt),&fmt)
        || fmt.mSampleRate!=48000 || !(fmt.mFormatFlags & kAudioFormatFlagIsFloat) || fmt.mBitsPerChannel!=32) return false;
    return true;
}

static bool routesToHole(AudioDeviceID device) {
    if (device == hole) return true;
    AudioDeviceID members[128];
    UInt32 bytes = sizeof(members);
    AudioObjectPropertyAddress addr = {kAudioAggregateDevicePropertyActiveSubDeviceList,kAudioObjectPropertyScopeGlobal,0};
    if (AudioObjectGetPropertyData(device,&addr,0,NULL,&bytes,members)) return false;
    for (int i=0;i<bytes/sizeof(*members);i++) if (members[i]==hole) return true;
    return false;
}

bool openOutput(void) {
    if (!findHole()) return false;
    READ(hole,kAudioDevicePropertyBufferFrameSize,block);
    AudioDeviceID input=0, output=0;
    READ(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultInputDevice,input);
    READ(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultOutputDevice,output);
    if (routesToHole(output)) { fprintf(stderr,"BlackHole sistem çıkışı olamaz. Çıkış için hoparlör veya kulaklık seçin.\n"); return false; }
    if (input!=hole) {
        AudioObjectPropertyAddress addr={kAudioHardwarePropertyDefaultInputDevice,kAudioObjectPropertyScopeGlobal,0};
        if (AudioObjectSetPropertyData(kAudioObjectSystemObject,&addr,0,NULL,sizeof(hole),&hole))
            fprintf(stderr,"Ses girişi olarak BlackHole 2ch seçin.\n");
    }
    if (AudioDeviceCreateIOProcID(hole,play,NULL,&player) || AudioDeviceStart(hole,player)) return false;
    printf("BlackHole 2ch · 48 kHz · %u örnek/blok\n",block);
    return true;
}

static OSStatus recordRef(AudioObjectID device,const AudioTimeStamp *now,const AudioBufferList *in,
                          const AudioTimeStamp *it,AudioBufferList *out,const AudioTimeStamp *ot,void *ctx) {
    if (!in || !in->mNumberBuffers) return 0;
    unsigned frames=UINT_MAX, channels=0;
    for (unsigned j=0;j<in->mNumberBuffers;j++) {
        const AudioBuffer *b=&in->mBuffers[j];
        if (!b->mData || !b->mNumberChannels) continue;
        frames=MIN(frames,b->mDataByteSize/(sizeof(float)*b->mNumberChannels));
        channels+=b->mNumberChannels;
    }
    if (!channels || !frames) return 0;
    uint64_t h=atomic_load(&reference.head);
    if (h-atomic_load(&reference.tail)+frames>CAP) {
        atomic_fetch_add(&overflows,1);
        return 0;
    }
    // CoreAudio may use interleaved stereo or one buffer for each channel.
    float peak=0;
    for (unsigned i=0;i<frames;i++) {
        float sum=0;
        for (unsigned j=0;j<in->mNumberBuffers;j++) {
            const AudioBuffer *b=&in->mBuffers[j];
            if (!b->mData) continue;
            for (unsigned c=0;c<b->mNumberChannels;c++) {
                float x=((const float*)b->mData)[i*b->mNumberChannels+c];
                peak=fmaxf(peak,fabsf(x));
                sum+=x;
            }
        }
        reference.data[(h+i)&MASK]=sum/channels;
    }
    if (peak>0.0003f) atomic_store(&lastSound,h+frames);
    atomic_store(&reference.head,h+frames);
    return 0;
}

void stopReference(void) {
    atomic_store(&referenceRate,0);
    atomic_fetch_add(&referenceEpoch,1);
    tappedOutput=0;
    if (recorder) { AudioDeviceStop(aggregate,recorder); AudioDeviceDestroyIOProcID(aggregate,recorder); recorder=NULL; }
    if (aggregate) { AudioHardwareDestroyAggregateDevice(aggregate); aggregate=0; }
    if (tap) { AudioHardwareDestroyProcessTap(tap); tap=0; }
}

static bool startReference(void) {
    @autoreleasepool {
        AudioDeviceID output=0;
        CFStringRef uid=NULL;
        if (READ(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultOutputDevice,output) || routesToHole(output) ||
            READ(output,kAudioDevicePropertyDeviceUID,uid) || !uid) return false;
        atomic_store(&lastSound,0);
        READ(output,kAudioDevicePropertyNominalSampleRate,tappedRate);
        // Only tap the real output. BlackHole and the received voice are excluded.
        CATapDescription *desc=[[CATapDescription alloc] initExcludingProcesses:@[] andDeviceUID:CFBridgingRelease(uid) withStream:0];
        desc.privateTap=YES; desc.name=@"MacMic yankı referansı";
        if (AudioHardwareCreateProcessTap(desc,&tap)) return false;
        NSDictionary *config=@{
            @kAudioAggregateDeviceNameKey:@"MacMic AEC",
            @kAudioAggregateDeviceUIDKey:NSUUID.UUID.UUIDString,
            @kAudioAggregateDeviceIsPrivateKey:@YES,
            @kAudioAggregateDeviceTapAutoStartKey:@YES,
            @kAudioAggregateDeviceTapListKey:@[@{@kAudioSubTapUIDKey:desc.UUID.UUIDString}]
        };
        AudioStreamBasicDescription fmt={};
        if (AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config,&aggregate) ||
            get(aggregate,kAudioDevicePropertyStreamFormat,kAudioDevicePropertyScopeInput,sizeof(fmt),&fmt) ||
            fmt.mSampleRate<8000 || fmt.mSampleRate>96000 || fmod(fmt.mSampleRate,100)!=0 || fmt.mBitsPerChannel!=32 || !(fmt.mFormatFlags & kAudioFormatFlagIsFloat) ||
            AudioDeviceCreateIOProcID(aggregate,recordRef,NULL,&recorder) || AudioDeviceStart(aggregate,recorder)) {
            stopReference(); return false;
        }
        tappedOutput=output;
        atomic_fetch_add(&referenceEpoch,1);
        atomic_store(&referenceRate,(unsigned)fmt.mSampleRate);
        return true;
    }
}

static NSString *deviceName(AudioDeviceID id) {
    CFStringRef name=NULL;
    if (!id || READ(id,kAudioObjectPropertyName,name) || !name) return @"?";
    return CFBridgingRelease(name);
}

static unsigned listIDs(AudioObjectID id,UInt32 key,UInt32 scope,AudioObjectID *ids,UInt32 bytes) {
    AudioObjectPropertyAddress addr={key,scope,0};
    if (AudioObjectGetPropertyData(id,&addr,0,NULL,&bytes,ids)) return 0;
    return bytes/sizeof(*ids);
}

// An app writing to BlackHole bypasses every mic filter. Never alter its settings.
static bool inspectRoutes(bool verbose) {
    @autoreleasepool {
        AudioDeviceID output=0, system=0;
        READ(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultOutputDevice,output);
        READ(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultSystemOutputDevice,system);
        bool risk=routesToHole(output) || routesToHole(system);
        if (verbose) {
            printf("Mac çıkışı · %s · sistem sesleri · %s\n",deviceName(output).UTF8String,deviceName(system).UTF8String);
            if (risk) puts("UYARI · BlackHole içeren çıkış doğrudan mikrofona gider. Fiziksel çıkış seçin.");
        }
        AudioObjectID processes[512], devices[64];
        unsigned n=listIDs(kAudioObjectSystemObject,kAudioHardwarePropertyProcessObjectList,
                           kAudioObjectPropertyScopeGlobal,processes,sizeof(processes));
        for (unsigned i=0;i<n;i++) {
            pid_t pid=0;
            UInt32 running=0;
            if (READ(processes[i],kAudioProcessPropertyPID,pid) || pid==getpid() ||
                READ(processes[i],kAudioProcessPropertyIsRunningOutput,running) || !running) continue;
            char name[PROC_PIDPATHINFO_MAXSIZE]={};
            proc_name(pid,name,sizeof(name));
            // --check can be run while the receiver is already listening.
            if (!strcmp(name,"macmic")) continue;
            unsigned count=listIDs(processes[i],kAudioProcessPropertyDevices,kAudioObjectPropertyScopeOutput,devices,sizeof(devices));
            // Browsers can open BlackHole in duplex while sending all audible
            // playback to the physical device. Device membership alone is not a level meter.
            bool usesOutput=false, readsHole=false;
            for (unsigned j=0;j<count;j++) if (devices[j]==output) usesOutput=true;
            if (usesOutput && count>1 && !READ(processes[i],kAudioProcessPropertyIsRunningInput,running) && running) {
                AudioObjectID inputs[64];
                unsigned ni=listIDs(processes[i],kAudioProcessPropertyDevices,kAudioObjectPropertyScopeInput,inputs,sizeof(inputs));
                for (unsigned j=0;j<ni;j++) if (inputs[j]==hole) readsHole=true;
            }
            for (unsigned j=0;j<count;j++) {
                if (devices[j]==hole && readsHole) {
                    if (verbose) printf("%s · BlackHole hem giriş hem çıkış listesinde. Bu tek başına ses sızıntısını göstermez.\n",name);
                    continue;
                }
                bool bypass=routesToHole(devices[j]);
                bool different=strcasestr(name,"discord") && devices[j]!=output;
                risk |= bypass || different;
                if (verbose && (bypass || strcasestr(name,"discord"))) {
                    printf("%s · %s → %s\n",bypass ? "BlackHole çıkışı" : different ? "Farklı çıkış" : "Discord çıkışı",
                           name,deviceName(devices[j]).UTF8String);
                }
            }
        }
        return !risk;
    }
}

bool checkAudio(void) {
    if (!findHole()) { puts("BlackHole 2ch bulunamadı veya 48 kHz değil."); return false; }
    bool safe=inspectRoutes(true);
    if (!startReference()) { puts("Referans açılamadı. Sistem sesi iznini ve çıkışı kontrol edin."); return false; }
    puts("5 saniye boyunca Mac’te ses çalın. Telefon gerekmez.");
    uint64_t start=atomic_load(&reference.head);
    for (unsigned i=0;i<100;i++) {
        usleep(50000);
        atomic_store(&reference.tail,atomic_load(&reference.head));
    }
    bool sound=atomic_load(&lastSound)>start;
    bool flowing=atomic_load(&reference.head)>start;
    stopReference();
    puts(sound ? "Çıkış sesi doğrulandı." : flowing ? "Yalnız sessizlik geldi. Ses çalarken tekrar deneyin ve sistem sesi iznini kontrol edin."
                                                    : "Çıkış verisi gelmedi. Sistem sesi iznini kontrol edin.");
    return sound && safe;
}

// Called once a second on a dedicated queue, never from either audio callback.
void watchReference(void) {
    static unsigned stalled, checks, retry;
    static uint64_t previous;
    static bool confirmed, warned;
    AudioDeviceID output=0;
    double rate=0;
    READ(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultOutputDevice,output);
    READ(output,kAudioDevicePropertyNominalSampleRate,rate);
    if (tappedOutput && (output!=tappedOutput || rate!=tappedRate)) {
        puts("Çıkış değişti. Yankı filtresi yeniden bağlanıyor.");
        stopReference();
    }
    if (!tappedOutput) {
        if (!retry && routesToHole(output)) inspectRoutes(true);
        if (retry && --retry) return;
        if (!startReference()) {
            puts("Yankı referansı açılamadı. Sistem sesi iznini ve çıkışı kontrol edin. 5 sn sonra tekrar denenecek.");
            retry=5;
            return;
        }
        previous=atomic_load(&reference.head);
        stalled=checks=0;
        confirmed=warned=false;
        @autoreleasepool {
            printf("WebRTC AEC3 · %s · %u Hz · çıkış sesi bekleniyor\n",
                   deviceName(output).UTF8String,atomic_load(&referenceRate));
        }
    } else {
        uint64_t h=atomic_load(&reference.head);
        stalled=h==previous ? stalled+1 : 0;
        previous=h;
        if (stalled>=3) {
            puts("Çıkış verisi kesildi. Referans yenileniyor.");
            stopReference();
            return;
        }
        if (!confirmed && atomic_load(&lastSound)) {
            confirmed=true;
            puts("Mac çıkış sesi doğrulandı.");
        } else if (!confirmed && checks==6) {
            puts("Henüz çıkış sesi algılanmadı. Ses çalıyorsa sistem sesi iznini ve Discord çıkışını kontrol edin.");
        }
    }
    if (checks++%3==0) {
        bool risk=!inspectRoutes(false);
        if (risk && !warned) {
            inspectRoutes(true);
            puts("UYARI · Discord ve Mac çıkışını aynı hoparlöre veya kulaklığa ayarlayın. BlackHole’a giden diğer sesleri kapatın.");
        }
        warned=risk;
    }
}

static void resetEcho(void) {
    echoClose();
    ready=verified=false;

    renderRate=missing=hold=0;
    seenEpoch=atomic_load(&referenceEpoch);
    seenOverflows=atomic_load(&overflows);
    atomic_store(&reference.tail,atomic_load(&reference.head));
}

void resetStream(bool denoise) {
    atomic_store(&flushBefore,atomic_load(&mic.head));
    atomic_store(&underruns,0);
    setDrift(0);
    atomic_fetch_add(&generation,1);
    if (noise) rnnoise_destroy(noise);
    noise=denoise ? rnnoise_create(NULL) : NULL;
    memset(dry,0,sizeof(dry));
    memset(&continuity,0,sizeof(continuity));
    speech=0; slot=0; silentFrames=4;
    micPeak=renderPeak=outputPeak=0;
    resets=0;
    resetEcho();
    // Only initial connection setup gets a grace period. A silent or stalled
    // tap must not re-mute normal speech every time the reference restarts.
    startup=expectEcho ? 50 : 0;
}

void closeOutput(void) {
    stopReference();
    if (player) { AudioDeviceStop(hole,player); AudioDeviceDestroyIOProcID(hole,player); player=NULL; }
    resetStream(false);
}

void setEchoMode(bool enabled,bool halfDuplex) {
    expectEcho=enabled;
    strict=halfDuplex;
}

static float db(float peak) { return 20*log10f(fmaxf(peak,1e-6f)); }
void reportAudio(void) {
    printf("Tepe dBFS · Mac %.0f · telefon %.0f · çıkış %.0f · AEC3 %s · sıfırlama %d",
           db(renderPeak),db(micPeak),db(outputPeak),ready ? (verified ? "açık" : "ses bekliyor") : (expectEcho ? "veri bekliyor" : "kapalı"),resets);
    int delay=echoDelayMs();
    if (ready && delay>=0) printf(" · filtre gecikme tahmini %d ms",delay);
    printf(" · çıkış tamponu %u ms · boşalma %u",outputBuffered()/48,atomic_load(&underruns));
    if (gated) printf(" · sessizde");
    puts("");
    micPeak=renderPeak=outputPeak=0;
}

// Drain complete render blocks exactly once. AEC3 aligns the two independent
// clocks internally. Packet bursts can have several render blocks or none.
static bool cancelEcho(const float *src,float *clean) {
    unsigned rate=atomic_load(&referenceRate);
    if (seenEpoch!=atomic_load(&referenceEpoch) || seenOverflows!=atomic_load(&overflows)
        || (renderRate && rate!=renderRate)) {
        if (renderRate) resets++;
        resetEcho();
        return false;
    }
    if (!rate) return false;
    uint64_t h=atomic_load(&reference.head), t=atomic_load(&reference.tail);
    unsigned n=rate/100;
    if (h-t>n*15) { resetEcho(); resets++; return false; }
    if (!renderRate && h-t>=n) {
        if (!echoOpen(rate)) goto error;
        renderRate=rate;
    }
    float block[960];
    if (hold) hold--;
    if (h-t<n) {
        if (++missing>10 && renderRate) { resetEcho(); resets++; return false; }
    } else {
        missing=0;
        uint64_t sound=atomic_load(&lastSound);
        if (sound) verified=true;
        // Keep the acoustic tail covered after a reconnect or packet gap.
        if (sound && sound+n*45>t) hold=(unsigned)MIN(45,(sound+n*45-t+n-1)/n);
    }
    while (h-t>=n) {
        for (unsigned i=0;i<n;i++) {
            block[i]=reference.data[(t+i)&MASK];
            renderPeak=fmaxf(renderPeak,fabsf(block[i]));
        }
        if (!echoRender(block)) goto error;
        t+=n;
    }
    atomic_store(&reference.tail,t);
    if (!renderRate) return false;
    if (!echoCapture(src,clean)) goto error;
    ready=true;
    return true;
error:
    fprintf(stderr,"AEC3 işleme hatası. Filtre yeniden başlatılıyor.\n");
    resetEcho();
    resets++;
    return false;
}

void feedFrame(const void *pcm) {
    int16_t source[N];
    float src[N], cleaned[N], in[N], out[N];
    prepareFrame(&continuity,pcm,source);
    bool silent=true;
    for (int i=0;i<N;i++) {
        if (source[i]) silent=false;
        src[i]=source[i]/32768.f;
        micPeak=fmaxf(micPeak,fabsf(src[i]));
    }
    // Keep digital silence (including an initially muted phone) bit-exact.
    // Allow 30 ms for AEC3 and RNNoise to flush the preceding speech.
    silentFrames=silent ? MIN(4,silentFrames+1) : 0;
    bool filtered=cancelEcho(src,cleaned);
    // Avoid sending raw audio while the tap opens. Normal mode recovers if
    // permission is denied. Strict mode stays muted without a verified source.
    if (filtered) startup=0;
    gated=startup || (strict && (!filtered || !verified || missing>=3 || hold));
    if (startup) startup--;
    for (int i=0;i<N;i++) in[i]=filtered ? cleaned[i]*32768.f : source[i];
    if (gated) memset(in,0,sizeof(in));
    if (noise) {
        float vad=rnnoise_process_frame(noise,out,in);
        // The dry path is taken AFTER AEC3. Never mix the original echo back in.
        speech=fmaxf(vad,speech*.94f);
        // Sustained voiced sounds can receive a near-zero RNNoise score.
        // Blend the time-aligned AEC output back in only when it retains
        // enough of the input and a repeating waveform persists.
        float rawPower=0,cleanPower=0;
        for (int i=0;i<N;i++) {
            rawPower+=src[i]*src[i];
            cleanPower+=in[i]*in[i]/(32768.f*32768.f);
        }
        float periodic=fmaxf(0,fminf(1,(continuity.periodicity-.70f)*5));
        float retained=fminf(1,cleanPower/(.35f*rawPower+.0005f));
        // Once a strong, very periodic local tone survives the canceller,
        // keep the denoiser from pumping across brief changes of accompaniment.
        // The gain is bounded and only applied to already echo-cancelled audio.
        float stable=continuity.periodicity>.94f && rawPower>.003f;
        float confidence=stable*retained;
        continuity.stable=fmaxf(confidence,continuity.stable*(stable?.98f:.4f));
        float body=fminf(2.5f,sqrtf(rawPower/(cleanPower+.0001f)));
        float target=.82f*periodic*fmaxf(retained,continuity.stable*body);
        float start=continuity.voiceMix;
        continuity.voiceMix+=(target-start)*(target>start?.5f:.12f);
        for (int i=0;i<N;i++) {
            float mix=start+(continuity.voiceMix-start)*(i+1)/N;
            if (!filtered) mix=fmaxf(mix,.015f+.125f*speech);
            out[i]=fmaxf(0,1-mix)*out[i]+mix*dry[slot][i];
            dry[slot][i]=in[i];
        }
        slot^=1;
    } else memcpy(out,in,sizeof(out));
    uint64_t h=atomic_load(&mic.head);
    if (h-atomic_load(&mic.tail)+N>CAP) return;
    for (int i=0;i<N;i++) {
        float sample=(gated || silentFrames==4) ? 0 : fminf(.99997f,fmaxf(-1,out[i]/32768.f));
        outputPeak=fmaxf(outputPeak,fabsf(sample));
        mic.data[(h+i)&MASK]=sample;
    }
    atomic_store(&mic.head,h+N);
}
