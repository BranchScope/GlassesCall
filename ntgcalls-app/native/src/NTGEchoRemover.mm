#import "NTGEchoRemover.h"

#include <array>
#include <optional>

#include <api/audio/audio_processing.h>
#include <api/audio/builtin_audio_processing_builder.h>
#include <api/audio/echo_canceller3_config.h>
#include <api/environment/environment_factory.h>
#include <api/scoped_refptr.h>

namespace {
    constexpr int kSampleRate = 48000;
    constexpr size_t kSamplesPerPiece = kSampleRate / 100;

    webrtc::scoped_refptr<webrtc::AudioProcessing> create_processing() {
        webrtc::AudioProcessing::Config config;
        // The default of 32 kHz would cut off everything above 16 kHz.
        config.pipeline.maximum_internal_processing_rate = kSampleRate;
        config.echo_canceller.enabled = true;

        webrtc::EchoCanceller3Config echo;
        // Each step looks 96 ms further back. The usual 5 cover half a second, but here the sound goes to the glasses over
        // Bluetooth and comes back over Bluetooth, inside the video.
        echo.delay.num_filters = 10;

        webrtc::BuiltinAudioProcessingBuilder builder(config);
        builder.SetEchoCancellerConfig(echo, std::nullopt);
        return builder.Build(webrtc::CreateEnvironment());
    }
}

@implementation NTGEchoRemover {
    webrtc::scoped_refptr<webrtc::AudioProcessing> _processing;
}

- (nullable instancetype)init {
    self = [super init];
    if (self) {
        _processing = create_processing();
        if (!_processing) {
            return nil;
        }
    }
    return self;
}

- (void)processRecorded:(int16_t *)recorded played:(const int16_t *)played {
    const webrtc::StreamConfig format(kSampleRate, 1);
    std::array<int16_t, kSamplesPerPiece> unused;
    _processing->ProcessReverseStream(played, format, format, unused.data());
    _processing->ProcessStream(recorded, format, format, recorded);
}

- (NSInteger)delay {
    return _processing->GetStatistics().delay_ms.value_or(-1);
}

- (double)reduction {
    return _processing->GetStatistics().echo_return_loss_enhancement.value_or(0);
}

@end
