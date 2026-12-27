#!/bin/bash
# Finds mistakes in the added code within a minute, before the long build: the glasses module is type-checked against
# Meta's real SDK, and the patched Telegram files are checked for syntax.
#
#   scripts/quick-check.sh /path/to/patched/Telegram-iOS
set -euo pipefail

cd "$1"
DAT=third-party/MetaWearablesDAT
MODULES="$(mktemp -d)"
trap 'rm -rf "$MODULES"' EXIT

cat > "$MODULES/module.modulemap" <<EOF
module ExternalCameraInterface {
    header "$PWD/submodules/ExternalCameraInterface/PublicHeaders/ExternalCameraInterface/ExternalCameraInterface.h"
    export *
}
EOF

echo "Type-checking the glasses module"
xcrun --sdk iphoneos swiftc -typecheck \
    -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -target arm64-apple-ios17.2 \
    -module-name RayBanMetaCamera \
    -I "$MODULES" \
    -F "$DAT/MWDATCore.xcframework/ios-arm64" \
    -F "$DAT/MWDATCamera.xcframework/ios-arm64" \
    submodules/RayBanMetaCamera/Sources/*.swift

echo "Checking the syntax of the patched files"
for file in \
    submodules/TelegramVoip/Sources/ExternalCallCamera.swift \
    submodules/TelegramVoip/Sources/OngoingCallContext.swift \
    submodules/TelegramCallsUI/Sources/VoiceChatCameraPreviewController.swift \
    submodules/TelegramCallsUI/Sources/VideoChatScreen.swift \
    submodules/TelegramCallsUI/Sources/CallControllerNodeV2.swift \
    submodules/TelegramCallsUI/Sources/PresentationCall.swift \
    submodules/TelegramCallsUI/Sources/PresentationGroupCall.swift \
    submodules/TelegramUI/Sources/AppDelegate.swift \
    submodules/PasscodeCore/Sources/Passcode.swift
do
    xcrun swiftc -frontend -parse "$file"
done
echo "OK"
