#!/bin/bash
# Runs ntgcalls and starts the app in an iPhone simulator.
#
# WebRTC for iPhone comes for real phones only. Both run the same processor instructions, so a copy of the framework that
# says it is for the simulator is good enough to test with. It never ends up in the app.
set -euo pipefail

# Ends a command after so many seconds. macOS has no timeout command.
limit() {
    perl -e 'alarm shift; exec @ARGV or die' "$@"
}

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
limit 60 xcrun simctl boot "$DEVICE" || true
limit 300 xcrun simctl bootstatus "$DEVICE" -b > /dev/null

echo "== ntgcalls"
xcrun --sdk iphonesimulator clang -fobjc-arc -target arm64-apple-ios17.2-simulator \
    -F "$WORK/simulator" -framework NTGCalls -framework Foundation -framework CoreVideo \
    -Wl,-rpath,"$WORK/simulator" -o "$WORK/engine-test" ci/engine-test.m
limit 120 xcrun simctl spawn "$DEVICE" "$WORK/engine-test" || {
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
limit 120 xcrun simctl install "$DEVICE" "$WORK/build/Build/Products/Debug-iphonesimulator/GlassesCall.app"
APP_PID="$(limit 60 xcrun simctl launch "$DEVICE" com.glassescall.ntg | awk '{ print $NF }')"
echo "The app started as process $APP_PID"

# Telegram has to be reached before the app asks for the phone number. The app writes down what it shows.
DATA="$(limit 30 xcrun simctl get_app_container "$DEVICE" com.glassescall.ntg data)"
STEP=""
for _ in $(seq 1 30); do
    sleep 2
    STEP="$(cat "$DATA/Documents/login-step.txt" 2> /dev/null || true)"
    echo "login step: ${STEP:-none yet}"
    if [ -n "$STEP" ] && [ "$STEP" != "starting" ]; then
        break
    fi
done
mkdir -p "$WORK/result"
limit 30 xcrun simctl io "$DEVICE" screenshot "$WORK/result/screen.png" > /dev/null 2>&1 || echo "No screenshot"
if ! ps -p "$APP_PID" > /dev/null; then
    echo "error: the app is not running any more"
    find ~/Library/Logs/DiagnosticReports -name 'GlassesCall*' -exec head -c 8000 {} \;
    exit 1
fi
if [ "$STEP" != "phoneNumber" ]; then
    echo "error: the app did not get to the phone number, but to: ${STEP:-nothing}"
    exit 1
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '## Tested in the simulator\nntgcalls runs. The app starts, reaches Telegram and asks for the phone number.\n' >> "$GITHUB_STEP_SUMMARY"
    echo "::notice::ntgcalls runs, and the app starts, reaches Telegram and asks for the phone number"
fi
