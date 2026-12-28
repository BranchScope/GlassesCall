#import "NTGCallEngine.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

#include <libyuv.h>
#include <ntgcalls/ntgcalls.hpp>
#include <rtc_base/time_utils.h>

#include "counting_audio_encoder.hpp"
#include "ios_options.hpp"

using ntgcalls::ConnectionInfo;
using ntgcalls::NTgCalls;
using ntgcalls::media::AudioDescription;
using ntgcalls::media::BaseMediaDescription;
using ntgcalls::media::MediaDescription;
using ntgcalls::media::StreamManager;
using ntgcalls::media::VideoDescription;

namespace {
    // ntgcalls can hold several calls and tells them apart by number. Here there is one.
    constexpr int64_t kCallId = 1;
    constexpr uint32_t kSampleRate = 48000;
    constexpr size_t kSamplesPerPiece = kSampleRate / 100;

    void set_error(NSError** error, const char* message) {
        if (error) {
            NSString* text = [NSString stringWithUTF8String:message] ?: @"Unknown error";
            *error = [NSError errorWithDomain:@"NTGCallEngine" code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
        }
    }

    template<typename Body>
    BOOL attempt(NSError** error, Body body) {
        try {
            body();
            return YES;
        } catch (const std::exception& exception) {
            set_error(error, exception.what());
        } catch (...) {
            set_error(error, "Unknown error");
        }
        return NO;
    }

    AudioDescription audio_description(const std::optional<uint32_t> bitrate = std::nullopt) {
        return AudioDescription(BaseMediaDescription::MediaSource::External, kSampleRate, 1, "", true, bitrate, BaseMediaDescription::Format::PCM);
    }

    // A size of 0 means "as it comes".
    VideoDescription video_description(const int16_t width, const int16_t height, const uint8_t fps) {
        return VideoDescription(BaseMediaDescription::MediaSource::External, width, height, fps, "", true, BaseMediaDescription::Format::I420);
    }

    wrtc::models::FrameData frame_data(const uint16_t width, const uint16_t height, const wrtc::models::Codec codec) {
        return wrtc::models::FrameData(webrtc::TimeMillis(), webrtc::kVideoRotation_0, width, height, codec, true);
    }

    std::optional<bytes::binary> to_i420(CVPixelBufferRef pixel_buffer, int& width, int& height) {
        width = static_cast<int>(CVPixelBufferGetWidth(pixel_buffer)) & ~1;
        height = static_cast<int>(CVPixelBufferGetHeight(pixel_buffer)) & ~1;
        if (width <= 0 || height <= 0 || CVPixelBufferLockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
            return std::nullopt;
        }
        const int half = width / 2;
        bytes::binary data(static_cast<size_t>(width) * height * 3 / 2);
        uint8_t* y = data.data();
        uint8_t* u = y + static_cast<size_t>(width) * height;
        uint8_t* v = u + static_cast<size_t>(half) * (height / 2);

        int result = -1;
        switch (CVPixelBufferGetPixelFormatType(pixel_buffer)) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            result = libyuv::NV12ToI420(
                static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, 0)), static_cast<int>(CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, 0)),
                static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, 1)), static_cast<int>(CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, 1)),
                y, width, u, half, v, half, width, height
            );
            break;
        case kCVPixelFormatType_32BGRA:
            result = libyuv::ARGBToI420(
                static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(pixel_buffer)), static_cast<int>(CVPixelBufferGetBytesPerRow(pixel_buffer)),
                y, width, u, half, v, half, width, height
            );
            break;
        default:
            break;
        }
        CVPixelBufferUnlockBaseAddress(pixel_buffer, kCVPixelBufferLock_ReadOnly);
        if (result != 0) {
            return std::nullopt;
        }
        return data;
    }

    // The caller releases the result.
    CVPixelBufferRef create_pixel_buffer(const wrtc::models::Frame& frame) {
        const int width = frame.frame_data.width;
        const int height = frame.frame_data.height;
        const int half_width = (width + 1) / 2;
        const int half_height = (height + 1) / 2;
        const size_t luminance = static_cast<size_t>(width) * height;
        const size_t chrominance = static_cast<size_t>(half_width) * half_height;
        if (width == 0 || height == 0 || frame.data.size() < luminance + 2 * chrominance) {
            return nullptr;
        }

        CVPixelBufferRef pixel_buffer = nullptr;
        NSDictionary* attributes = @{(__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{}};
        if (CVPixelBufferCreate(nullptr, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, (__bridge CFDictionaryRef)attributes, &pixel_buffer) != kCVReturnSuccess) {
            return nullptr;
        }
        CVPixelBufferLockBaseAddress(pixel_buffer, 0);
        const uint8_t* y = frame.data.data();
        libyuv::I420ToNV12(
            y, width,
            y + luminance, half_width,
            y + luminance + chrominance, half_width,
            static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, 0)), static_cast<int>(CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, 0)),
            static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, 1)), static_cast<int>(CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, 1)),
            width, height
        );
        CVPixelBufferUnlockBaseAddress(pixel_buffer, 0);
        return pixel_buffer;
    }

    // Everyone's sound arrives apart. Mixes it, each with a volume of its own, and notices who is speaking.
    class Voices {
        // Of a sample. Quieter is background noise.
        static constexpr float kSpeech = 300;
        static constexpr int64_t kSpeechHoldMs = 600;

        std::mutex mutex_;
        // Only those that are not 1.
        std::unordered_map<uint32_t, float> volumes_;
        std::unordered_map<uint32_t, int64_t> last_speech_;

    public:
        void set_volume(const uint32_t source, const float volume) {
            const std::lock_guard lock(mutex_);
            if (volume == 1) {
                volumes_.erase(source);
            } else {
                volumes_[source] = volume;
            }
        }

        NSArray<NSNumber*>* speaking() {
            const std::lock_guard lock(mutex_);
            const int64_t now = webrtc::TimeMillis();
            NSMutableArray<NSNumber*>* sources = [NSMutableArray array];
            std::erase_if(last_speech_, [&](const auto& entry) {
                return now - entry.second > kSpeechHoldMs;
            });
            for (const auto& [source, time] : last_speech_) {
                [sources addObject:@(source)];
            }
            return sources;
        }

        NSData* mix(const std::vector<wrtc::models::Frame>& frames) {
            std::vector<float> sum(kSamplesPerPiece, 0);
            {
                const std::lock_guard lock(mutex_);
                for (const auto& frame : frames) {
                    const auto source = static_cast<uint32_t>(frame.ssrc);
                    const auto volume = volumes_.find(source);
                    const float factor = volume == volumes_.end() ? 1 : volume->second;
                    const auto* samples = reinterpret_cast<const int16_t*>(frame.data.data());
                    const size_t count = std::min(frame.data.size() / sizeof(int16_t), kSamplesPerPiece);
                    float energy = 0;
                    for (size_t i = 0; i < count; i++) {
                        const auto sample = static_cast<float>(samples[i]);
                        energy += sample * sample;
                        sum[i] += sample * factor;
                    }
                    if (energy > kSpeech * kSpeech * static_cast<float>(count)) {
                        last_speech_[source] = webrtc::TimeMillis();
                    }
                }
            }
            NSMutableData* result = [NSMutableData dataWithLength:kSamplesPerPiece * sizeof(int16_t)];
            auto* output = static_cast<int16_t*>(result.mutableBytes);
            for (size_t i = 0; i < kSamplesPerPiece; i++) {
                output[i] = static_cast<int16_t>(limit(sum[i]));
            }
            return result;
        }

    private:
        // Several people at once, or someone made louder, can be too much. Rounds that off instead of cutting it.
        static float limit(const float sample) {
            constexpr float kFree = 26000;
            constexpr float kRest = 32767 - kFree;
            const float size = std::abs(sample);
            return size <= kFree ? sample : std::copysign(kFree + kRest * std::tanh((size - kFree) / kRest), sample);
        }
    };

    NTGConnectionState connection_state(const ConnectionInfo::State state) {
        switch (state) {
        case ConnectionInfo::State::Connecting:
            return NTGConnectionStateConnecting;
        case ConnectionInfo::State::Connected:
            return NTGConnectionStateConnected;
        case ConnectionInfo::State::Failed:
            return NTGConnectionStateFailed;
        case ConnectionInfo::State::Timeout:
            return NTGConnectionStateTimeout;
        case ConnectionInfo::State::Closed:
            return NTGConnectionStateClosed;
        }
        return NTGConnectionStateFailed;
    }
}

@implementation NTGSourceGroup

- (instancetype)initWithSemantics:(NSString *)semantics sources:(NSArray<NSNumber *> *)sources {
    self = [super init];
    if (self) {
        _semantics = [semantics copy];
        _sources = [sources copy];
    }
    return self;
}

@end

@implementation NTGCallEngine {
    std::shared_ptr<Voices> _voices;
    std::unique_ptr<NTgCalls> _calls;
    BOOL _hasCall;
    BOOL _isMuted;
    // What we send. nullopt is WebRTC's own choice, or no video.
    std::optional<uint32_t> _soundBitrate;
    std::optional<VideoDescription> _camera;
    // Used on the microphone's thread, too.
    std::mutex _soundMutex;
    bool _holdsSoundBack;
}

- (void)updateCapture {
    _calls->set_stream_sources(kCallId, StreamManager::Mode::Capture, MediaDescription(audio_description(_soundBitrate), std::nullopt, _camera));
}

- (void)updatePlayback {
    _calls->set_stream_sources(kCallId, StreamManager::Mode::Playback, MediaDescription(audio_description(), std::nullopt, video_description(0, 0, 0), video_description(0, 0, 0)));
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _voices = std::make_shared<Voices>();
        _calls = std::make_unique<NTgCalls>();
        __weak NTGCallEngine *weakSelf = self;

        _calls->on_connection_change([weakSelf](int64_t, const ConnectionInfo info) {
            if (info.kind == ConnectionInfo::Kind::Normal) {
                if (const auto handler = weakSelf.connectionHandler) {
                    handler(connection_state(info.state));
                }
            }
        });
        _calls->on_frames([weakSelf, voices = _voices](int64_t, const StreamManager::Mode mode, const StreamManager::Device device, const std::vector<wrtc::models::Frame>& frames) {
            if (mode != StreamManager::Mode::Playback || frames.empty()) {
                return;
            }
            @autoreleasepool {
                if (device == StreamManager::Device::Microphone) {
                    if (const auto handler = weakSelf.audioHandler) {
                        handler(voices->mix(frames));
                    }
                } else if (const auto handler = weakSelf.videoHandler) {
                    for (const auto& frame : frames) {
                        if (CVPixelBufferRef pixelBuffer = create_pixel_buffer(frame)) {
                            handler(static_cast<uint32_t>(frame.ssrc), pixelBuffer, static_cast<NSInteger>(frame.frame_data.rotation));
                            CVPixelBufferRelease(pixelBuffer);
                        }
                    }
                }
            }
        });
    }
    return self;
}

+ (void)setLogHandler:(void (^)(NSString *))handler {
    using ntgcalls::utils::LogSink;
    LogSink::set_min_level(LogSink::Source::Self, LogSink::Level::Debug);
    LogSink::set_min_level(LogSink::Source::WebRTC, LogSink::Level::Warning);
    void (^copy)(NSString *) = [handler copy];
    LogSink::register_logger([copy](const LogSink::LogMessage& message) {
        // Of the details, only what the video encoder and decoders report about themselves.
        if (message.level == LogSink::Level::Debug && message.file.find("video_report") == std::string::npos) {
            return;
        }
        @autoreleasepool {
            copy([NSString stringWithFormat:@"%s:%u %@", message.file.c_str(), message.line, [NSString stringWithUTF8String:message.message.c_str()] ?: @""]);
        }
    });
}

+ (int64_t)sentSoundBytes {
    return wrtc::audio_factory::SentSound::bytes;
}

+ (NSInteger)allowedSoundBitrate {
    return wrtc::audio_factory::SentSound::allowed;
}

- (nullable NSString *)createCallAndReturnError:(NSError **)error {
    std::string payload;
    const BOOL created = attempt(error, [&] {
        payload = _calls->create_call(kCallId);
        _hasCall = YES;
        _camera = std::nullopt;
        [self updateCapture];
        [self updatePlayback];
    });
    return created ? [NSString stringWithUTF8String:payload.c_str()] : nil;
}

- (nullable NSString *)rejoinAndReturnError:(NSError **)error {
    std::string payload;
    const BOOL created = attempt(error, [&] {
        payload = _calls->rejoin(kCallId);
    });
    return created ? [NSString stringWithUTF8String:payload.c_str()] : nil;
}

- (BOOL)connectWithResponse:(NSString *)response error:(NSError **)error {
    return attempt(error, [&] {
        _calls->connect(kCallId, response.UTF8String, false);
    });
}

- (void)stop {
    _hasCall = NO;
    attempt(nil, [&] {
        _calls->stop(kCallId);
    });
}

- (void)setMuted:(BOOL)muted {
    _isMuted = muted;
    attempt(nil, [&] {
        if (muted) {
            _calls->mute(kCallId);
        } else {
            _calls->unmute(kCallId);
        }
    });
}

- (BOOL)setSoundBitrate:(NSInteger)bitrate error:(NSError **)error {
    _soundBitrate = static_cast<uint32_t>(bitrate);
    if (!_hasCall) {
        return YES;
    }
    // ntgcalls makes a new channel for the sound, and that is never muted at first. Nothing may get through until it is.
    {
        const std::lock_guard lock(_soundMutex);
        _holdsSoundBack = _isMuted;
    }
    const BOOL changed = attempt(error, [&] {
        [self updateCapture];
    });
    [self setMuted:_isMuted];
    const std::lock_guard lock(_soundMutex);
    _holdsSoundBack = false;
    return changed;
}

- (BOOL)setVideoEnabled:(BOOL)enabled width:(NSInteger)width height:(NSInteger)height framesPerSecond:(NSInteger)framesPerSecond error:(NSError **)error {
    const BOOL changed = attempt(error, [&] {
        _camera = std::nullopt;
        if (enabled) {
            _camera = video_description(static_cast<int16_t>(width), static_cast<int16_t>(height), static_cast<uint8_t>(framesPerSecond));
        }
        [self updateCapture];
    });
    if (!changed) {
        _camera = std::nullopt;
    }
    return changed;
}

- (BOOL)sendAudio:(NSData *)samples error:(NSError **)error {
    const std::lock_guard lock(_soundMutex);
    if (_holdsSoundBack) {
        return YES;
    }
    const auto* start = static_cast<const uint8_t*>(samples.bytes);
    return attempt(error, [&] {
        _calls->send_external_frame(kCallId, StreamManager::Device::Microphone, bytes::binary(start, start + samples.length), frame_data(0, 0, wrtc::models::Codec::PCM));
    });
}

- (void)sendVideo:(CVPixelBufferRef)pixelBuffer {
    int width = 0;
    int height = 0;
    if (const auto data = to_i420(pixelBuffer, width, height)) {
        attempt(nil, [&] {
            _calls->send_external_frame(kCallId, StreamManager::Device::Camera, *data, frame_data(static_cast<uint16_t>(width), static_cast<uint16_t>(height), wrtc::models::Codec::I420));
        });
    }
}

- (void)setVolume:(float)volume source:(uint32_t)source {
    _voices->set_volume(source, volume);
}

- (NSArray<NSNumber *> *)speakingSources {
    return _voices->speaking();
}

- (uint32_t)addIncomingVideoFromUser:(int64_t)userId endpoint:(NSString *)endpoint groups:(NSArray<NTGSourceGroup *> *)groups {
    std::vector<wrtc::models::SsrcGroup> sources;
    for (NTGSourceGroup *group in groups) {
        wrtc::models::SsrcGroup item;
        item.semantics = group.semantics.UTF8String;
        for (NSNumber *source in group.sources) {
            item.ssrcs.push_back(source.unsignedIntValue);
        }
        sources.push_back(std::move(item));
    }
    uint32_t source = 0;
    attempt(nil, [&] {
        source = _calls->add_incoming_video(kCallId, userId, endpoint.UTF8String, sources);
    });
    return source;
}

- (void)setReceivedVideoHeight:(NSInteger)height {
    if (ios_options::received_video_height.exchange(static_cast<int>(height)) == height || !_hasCall) {
        return;
    }
    // ntgcalls tells Telegram the sizes again after this.
    attempt(nil, [&] {
        [self updatePlayback];
    });
}

- (void)removeIncomingVideo:(NSString *)endpoint {
    attempt(nil, [&] {
        _calls->remove_incoming_video(kCallId, endpoint.UTF8String);
    });
}

@end
