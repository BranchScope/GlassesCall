#!/bin/bash
# Builds the app and packs it for Sideloadly, which signs it with any Apple account.
#
#   scripts/build-app.sh GlassesCall.ipa
#
# Needs Frameworks/NTGCalls.xcframework, and TELEGRAM_API_ID and TELEGRAM_API_HASH in the environment.
set -euo pipefail

mkdir -p "$(dirname "$1")"
OUTPUT="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."
BUILD="${BUILD_DIR:-/tmp/app-build}"
: "${TELEGRAM_API_ID:?Set the secret TELEGRAM_API_ID}" "${TELEGRAM_API_HASH:?Set the secret TELEGRAM_API_HASH}"

# Files restored from a cache have other inode numbers, which Xcode would take for changes.
defaults write com.apple.dt.XCBuild IgnoreFileSystemDeviceInodeChanges -bool YES

xcodegen generate --quiet
xcodebuild build \
    -project GlassesCall.xcodeproj \
    -scheme GlassesCall \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$BUILD" \
    -clonedSourcePackagesDirPath "${PACKAGES_DIR:-$BUILD/packages}" \
    -skipMacroValidation -skipPackagePluginValidation \
    CODE_SIGNING_ALLOWED=NO

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/Payload"
cp -R "$BUILD/Build/Products/Release-iphoneos/GlassesCall.app" "$STAGE/Payload/"
APP="$STAGE/Payload/GlassesCall.app"
plutil -replace TelegramApiId -string "$TELEGRAM_API_ID" "$APP/Info.plist"
plutil -replace TelegramApiHash -string "$TELEGRAM_API_HASH" "$APP/Info.plist"

for name in NTGCalls MWDATCore MWDATCamera; do
    if [ ! -d "$APP/Frameworks/$name.framework" ]; then
        echo "error: $name.framework is missing from the app"
        exit 1
    fi
done

# A signature that belongs to nobody, without permissions. Sideloadly replaces it.
find "$APP/Frameworks" -maxdepth 1 -name '*.framework' -print0 | xargs -0 -n 1 codesign --force --sign - --timestamp=none
codesign --force --sign - --timestamp=none "$APP"

rm -f "$OUTPUT"
(cd "$STAGE" && zip -qry "$OUTPUT" Payload)
ls -lh "$OUTPUT"
