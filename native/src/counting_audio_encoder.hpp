// Counts what WebRTC's Opus encoder makes of our sound, on its way to Telegram. ntgcalls reports this for video only.
#pragma once

#include <atomic>
#include <memory>
#include <optional>
#include <utility>

#include <api/audio_codecs/audio_encoder.h>

namespace wrtc::audio_factory {

    struct SentSound {
        // Since the app started. Without the headers of the packets.
        static inline std::atomic<int64_t> bytes{0};
        // What the encoder may use, in bits a second.
        static inline std::atomic<int> allowed{0};
    };

    // Everything else goes to the encoder as it is.
    class CountingAudioEncoder final : public webrtc::AudioEncoder {
        std::unique_ptr<webrtc::AudioEncoder> encoder_;

    public:
        explicit CountingAudioEncoder(std::unique_ptr<webrtc::AudioEncoder> encoder): encoder_(std::move(encoder)) {}

        int SampleRateHz() const override {
            return encoder_->SampleRateHz();
        }

        size_t NumChannels() const override {
            return encoder_->NumChannels();
        }

        int RtpTimestampRateHz() const override {
            return encoder_->RtpTimestampRateHz();
        }

        size_t Num10MsFramesInNextPacket() const override {
            return encoder_->Num10MsFramesInNextPacket();
        }

        size_t Max10MsFramesInAPacket() const override {
            return encoder_->Max10MsFramesInAPacket();
        }

        int GetTargetBitrate() const override {
            return encoder_->GetTargetBitrate();
        }

        void Reset() override {
            encoder_->Reset();
        }

        bool SetFec(const bool enable) override {
            return encoder_->SetFec(enable);
        }

        bool SetDtx(const bool enable) override {
            return encoder_->SetDtx(enable);
        }

        bool GetDtx() const override {
            return encoder_->GetDtx();
        }

        bool SetApplication(const Application application) override {
            return encoder_->SetApplication(application);
        }

        void SetMaxPlaybackRate(const int frequency_hz) override {
            encoder_->SetMaxPlaybackRate(frequency_hz);
        }

        std::span<std::unique_ptr<AudioEncoder>> ReclaimContainedEncoders() override {
            return encoder_->ReclaimContainedEncoders();
        }

        bool EnableAudioNetworkAdaptor(const absl::string_view config) override {
            return encoder_->EnableAudioNetworkAdaptor(config);
        }

        void DisableAudioNetworkAdaptor() override {
            encoder_->DisableAudioNetworkAdaptor();
        }

        void OnReceivedUplinkPacketLossFraction(const float fraction) override {
            encoder_->OnReceivedUplinkPacketLossFraction(fraction);
        }

        void OnReceivedTargetAudioBitrate(const int target_bps) override {
            encoder_->OnReceivedTargetAudioBitrate(target_bps);
        }

        void OnReceivedUplinkAllocation(const webrtc::BitrateAllocationUpdate update) override {
            encoder_->OnReceivedUplinkAllocation(update);
        }

        void OnReceivedRtt(const int rtt_ms) override {
            encoder_->OnReceivedRtt(rtt_ms);
        }

        void OnReceivedOverhead(const size_t overhead_bytes_per_packet) override {
            encoder_->OnReceivedOverhead(overhead_bytes_per_packet);
        }

        void SetReceiverFrameLengthRange(const int min_frame_length_ms, const int max_frame_length_ms) override {
            encoder_->SetReceiverFrameLengthRange(min_frame_length_ms, max_frame_length_ms);
        }

        webrtc::ANAStats GetANAStats() const override {
            return encoder_->GetANAStats();
        }

        std::optional<std::pair<webrtc::TimeDelta, webrtc::TimeDelta>> GetFrameLengthRange() const override {
            return encoder_->GetFrameLengthRange();
        }

        std::optional<std::pair<webrtc::DataRate, webrtc::DataRate>> GetBitrateRange() const override {
            return encoder_->GetBitrateRange();
        }

    protected:
        EncodedInfo EncodeImpl(const uint32_t rtp_timestamp, const std::span<const int16_t> audio, webrtc::Buffer* encoded) override {
            auto info = encoder_->Encode(rtp_timestamp, audio, encoded);
            SentSound::bytes += static_cast<int64_t>(info.encoded_bytes);
            SentSound::allowed = encoder_->GetTargetBitrate();
            return info;
        }
    };

} // wrtc::audio_factory
