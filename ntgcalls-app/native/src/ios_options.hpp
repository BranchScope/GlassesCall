// What the app chooses and ntgcalls has no setting for.
#pragma once

#include <atomic>

namespace ios_options {
    // How large the others' videos may arrive. Telegram has each in several sizes.
    inline std::atomic<int> received_video_height{720};
}
