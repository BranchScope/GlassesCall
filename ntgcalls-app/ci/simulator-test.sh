#!/bin/bash
# Runs ntgcalls and starts the app in an iPhone simulator.
#
# WebRTC for iPhone comes for real phones only. Both run the same processor instructions, so a copy of the framework that
# says it is for the simulator is good enough to test with. It never ends up in the app.
set -euo pipefail

cd "$(dirname "$0")/.."
WORK="${RUNNER_TEMP:-/tmp}/simulator-test"
rm -rf "$WORK"
mkdir -p "$WORK/device" "$WORK/simulator"
mv Frameworks/NTGCalls.xcframework "$WORK/NTGCalls-original.xcframework"
trap 'rm -rf Frameworks/NTGCalls.xcframework; mv "$WORK/NTGCalls-original.xcframework" Frameworks/NTGCalls.xcframework' EXIT

cp -R "$WORK"/NTGCalls-original.xcframework/ios-arm64/NTGCalls.framework "$WORK/simulator/"
FRAMEWORK="$WORK/simulator/NTGCalls.framework"
SDK_VERSION="$(xcrun --sdk iphonesimulator --show-sdk-version)"
xcrun vtool -set-build-version iossim 17.2 "$SDK_VERSION" -replace -output "$WORK/NTGCalls" "$FRAMEWORK/NTGCalls"
mv "$WORK/NTGCalls" "$FRAMEWORK/NTGCalls"
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$FRAMEWORK/Info.plist"
codesign --force --sign - "$FRAMEWORK"

DEVICE="$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')"
echo "Simulator $DEVICE"
xcrun simctl boot "$DEVICE" || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null

echo "== ntgcalls"
xcrun --sdk iphonesimulator clang -fobjc-arc -target arm64-apple-ios17.2-simulator \
    -F "$WORK/simulator" -framework NTGCalls -framework Foundation -framework CoreVideo \
    -Wl,-rpath,"$WORK/simulator" -o "$WORK/engine-test" ci/engine-test.m
xcrun simctl spawn "$DEVICE" "$WORK/engine-test" || {
    echo "error: the ntgcalls test ended with status $?"
    sleep 5
    find ~/Library/Logs/DiagnosticReports -name 'engine-test*' -exec head -c 6000 {} \;
    exit 1
}

echo "== The app"
xcodebuild -create-xcframework -framework "$FRAMEWORK" -output Frameworks/NTGCalls.xcframework
xcodegen generate --quiet
xcodebuild build -quiet \
    -project GlassesCall.xcodeproj -scheme GlassesCall -configuration Debug \
    -destination "id=$DEVICE" -derivedDataPath "$WORK/build" \
    -clonedSourcePackagesDirPath "${PACKAGES_DIR:-$WORK/packages}" \
    -skipMacroValidation -skipPackagePluginValidation \
    TELEGRAM_API_ID="$TELEGRAM_API_ID" TELEGRAM_API_HASH="$TELEGRAM_API_HASH"
xcrun simctl install "$DEVICE" "$WORK/build/Build/Products/Debug-iphonesimulator/GlassesCall.app"
xcrun simctl launch "$DEVICE" com.glassescall.ntg

# Telegram has to be reached before the app asks for the phone number.
for _ in 1 2 3 4 5 6 7 8; do
    sleep 5
    xcrun simctl io "$DEVICE" screenshot "$WORK/screen.png" > /dev/null 2>&1
    TEXT="$(swift ci/read-screen.swift "$WORK/screen.png")"
    if grep -q "Phone number" <<< "$TEXT"; then
        break
    fi
done
echo "On the screen:"
echo "$TEXT"
if ! xcrun simctl spawn "$DEVICE" launchctl list | grep -q com.glassescall.ntg; then
    echo "error: the app is not running any more"
    find ~/Library/Logs/DiagnosticReports -name 'GlassesCall*' -exec head -c 8000 {} \;
    exit 1
fi
if ! grep -q "Phone number" <<< "$TEXT"; then
    echo "error: the app did not get to the login screen"
    exit 1
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '## Tested in the simulator\nThe app starts, reaches Telegram and shows:\n```\n%s\n```\n' "$TEXT" >> "$GITHUB_STEP_SUMMARY"
    echo "::notice::ntgcalls runs, and the app starts and shows the login screen"
fi
