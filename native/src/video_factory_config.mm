// The iPhone's version of wrtc/src/video_factory/video_factory_config.cpp: H264 in the phone's video chip, VP8 and VP9 in
// software.
#include <memory>
#include <api/environment/environment_factory.h>
#include <media/engine/simulcast_encoder_adapter.h>
#include <wrtc/video_factory/video_factory_config.hpp>
#include <wrtc/video_factory/software/google/google.hpp>

#import <sdk/objc/components/video_codec/RTCVideoDecoderFactoryH264.h>
#import <sdk/objc/components/video_codec/RTCVideoEncoderFactoryH264.h>
#include <sdk/objc/native/api/video_decoder_factory.h>
#include <sdk/objc/native/api/video_encoder_factory.h>

namespace wrtc::video_factory {

    VideoFactoryConfig::VideoFactoryConfig() {
        // Group calls send the video in several sizes at once. Apple's encoder makes one, and without the adapter it left
        // the others out, and WebRTC complained about a stalled encoder.
        const std::shared_ptr<webrtc::VideoEncoderFactory> h264 = webrtc::ObjCToNativeVideoEncoderFactory([[RTC_OBJC_TYPE(RTCVideoEncoderFactoryH264) alloc] init]);
        encoders.emplace_back(
            [h264] {
                return h264->GetSupportedFormats();
            },
            [h264](const webrtc::SdpVideoFormat& format) {
                // Unless the call asks for something else, WebRTC makes the simplest kind of H264. This one looks better
                // at the same bitrate and has no pictures that wait for later ones, so it costs no delay. The video says itself
                // what it is, so the receivers need not be told.
                webrtc::SdpVideoFormat better = format;
                better.parameters["profile-level-id"] = "640c1f";
                return std::make_unique<webrtc::SimulcastEncoderAdapter>(webrtc::CreateEnvironment(), h264.get(), nullptr, better);
            }
        );
        decoders.emplace_back(webrtc::ObjCToNativeVideoDecoderFactory([[RTC_OBJC_TYPE(RTCVideoDecoderFactoryH264) alloc] init]));

        add_software_encoders(encoders);
        add_software_decoders(decoders);
    }

    void VideoFactoryConfig::add_software_encoders(std::vector<VideoEncoderConfig>& encoders) {
        google::add_encoders(encoders);
    }

    void VideoFactoryConfig::add_software_decoders(std::vector<VideoDecoderConfig>& decoders) {
        google::add_decoders(decoders);
    }

    std::unique_ptr<VideoEncoderFactory> VideoFactoryConfig::create_video_encoder_factory() {
        return std::make_unique<VideoEncoderFactory>(encoders);
    }

    std::unique_ptr<VideoDecoderFactory> VideoFactoryConfig::create_video_decoder_factory() {
        return std::make_unique<VideoDecoderFactory>(decoders);
    }

} // wrtc::video_factory
