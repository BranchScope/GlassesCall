// The iPhone's version of ntgcalls/src/media/devices/media_device.cpp. The app hands in sound and pictures itself, so
// ntgcalls has no devices to open.
#include <ntgcalls/exceptions.hpp>
#include <ntgcalls/media/devices/media_device.hpp>

namespace ntgcalls::media::devices {
    std::vector<DeviceInfo> MediaDevice::get_audio_devices() {
        return {};
    }

    std::vector<DeviceInfo> MediaDevice::get_screen_devices() {
        return {};
    }

    std::vector<DeviceInfo> MediaDevice::get_camera_devices() {
        return {};
    }

    std::unique_ptr<io::BaseReader> MediaDevice::create_desktop_capture(const VideoDescription&, BaseSink*) {
        throw MediaDeviceError("Unsupported platform for desktop capture");
    }

    std::unique_ptr<io::BaseReader> MediaDevice::create_camera_capture(const VideoDescription&, BaseSink*) {
        throw MediaDeviceError("Unsupported platform for camera capture");
    }

    std::unique_ptr<io::BaseIO> MediaDevice::create_audio_device(const AudioDescription*, BaseSink*, bool) {
        throw MediaDeviceError("Unsupported platform for audio device");
    }
} // ntgcalls::media::devices
