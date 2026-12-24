#include "Echo.h"
#include "modules/audio_processing/aec3/echo_canceller3.h"
#include "modules/audio_processing/include/audio_processing.h"
#include "api/scoped_refptr.h"

namespace {
// Preserve short consonants and syllable onsets during double talk.
class VoiceEchoFactory final : public webrtc::EchoControlFactory {
public:
    std::unique_ptr<webrtc::EchoControl> Create(int rate, int render, int capture) override {
        webrtc::EchoCanceller3Config cfg;
        auto &s = cfg.suppressor;
        auto &detect = s.dominant_nearend_detection;
        // AEC3 works in 4 ms blocks. Enter after seven strong blocks, then
        // tolerate short pauses for up to 400 ms before returning to normal.
        detect.enr_exit_threshold = 100.f;
        detect.trigger_threshold = 7;
        detect.enr_threshold = .5f;
        detect.snr_threshold = 30.f;
        detect.hold_duration = 100;
        // Only relax the residual echo mask while local speech dominates.
        // Leave normal suppression, the linear canceller and RNNoise intact.
        s.nearend_tuning.mask_lf = {20.f, 60.f, .3f};
        s.nearend_tuning.mask_hf = {4.f, 10.f, .3f};
        s.nearend_tuning.max_inc_factor = 12.f;
        s.nearend_tuning.max_dec_factor_lf = .9f;
        return std::make_unique<webrtc::EchoCanceller3>(cfg, rate, render, capture);
    }
};

rtc::scoped_refptr<webrtc::AudioProcessing> apm;
const webrtc::StreamConfig phone(48000, 1);
webrtc::StreamConfig speaker;
}

void echoClose() { apm = nullptr; }

bool echoOpen(int renderRate) {
    webrtc::AudioProcessingBuilder builder;
    builder.SetEchoControlFactory(std::make_unique<VoiceEchoFactory>());
    apm = builder.Create();
    if (!apm) return false;
    speaker = webrtc::StreamConfig(renderRate, 1);
    webrtc::AudioProcessing::Config config;
    config.pipeline.maximum_internal_processing_rate = 48000;
    config.echo_canceller.enabled = true; // Desktop AEC3 with internal delay estimation.
    config.high_pass_filter.enabled = true;
    apm->ApplyConfig(config);
    webrtc::ProcessingConfig format;
    format.input_stream() = format.output_stream() = phone;
    format.reverse_input_stream() = format.reverse_output_stream() = speaker;
    return apm->Initialize(format) == 0;
}

bool echoRender(const float *render) {
    return apm && apm->AnalyzeReverseStream(&render, speaker) == 0;
}

bool echoCapture(const float *capture, float *output) {
    return apm && apm->ProcessStream(&capture, phone, phone, &output) == 0;
}

int echoDelayMs() {
    return apm ? apm->GetStatistics().delay_ms.value_or(-1) : -1;
}
