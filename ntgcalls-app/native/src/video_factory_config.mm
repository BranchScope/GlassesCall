// The iPhone's version of wrtc/src/video_factory/video_factory_config.cpp: H264 in the phone's video chip, VP8 and VP9 in
// software.
#include <memory>
#include <wrtc/video_factory/video_factory_config.hpp>
#include <wrtc/video_factory/software/google/google.hpp>

#import <sdk/objc/components/video_codec/RTCVideoDecoderFactoryH264.h>
#import <sdk/objc/components/video_codec/RTCVideoEncoderFactoryH264.h>
#include <sdk/objc/native/api/video_decoder_factory.h>
#include <sdk/objc/native/api/video_encoder_factory.h>

namespace wrtc::video_factory {

    VideoFactoryConfig::VideoFactoryConfig() {
        encoders.emplace_back(webrtc::ObjCToNativeVideoEncoderFactory([[RTC_OBJC_TYPE(RTCVideoEncoderFactoryH264) alloc] init]));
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
