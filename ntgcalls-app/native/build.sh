#!/bin/bash
# Builds ntgcalls for iPhone, which its authors do not offer, as NTGCalls.xcframework.
#
#   native/build.sh /path/to/work/folder /path/to/output/folder
#
# Keep the work folder, and the next build does only what has changed. For that, nothing here may touch a file that stays
# the same: Ninja goes by the time of the last change.
set -euo pipefail

NTGCALLS_COMMIT=7b8580f6a3ee3a48c7019d1cdcf67c72d43219a6  # 4.0.0rc4
FFMPEG_VERSION=9.1
MINIMUM_IOS=17.2

ROOT="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$1" "$2"
WORK="$(cd "$1" && pwd)"
OUTPUT="$(cd "$2" && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
JOBS="$(sysctl -n hw.ncpu)"
NTGCALLS="$WORK/ntgcalls"

# With another version of any of these, nothing in the work folder can be used again.
VERSIONS="$NTGCALLS_COMMIT $FFMPEG_VERSION $MINIMUM_IOS $SDK $(xcrun --sdk iphoneos --show-sdk-build-version)"
if [ "$(cat "$WORK/versions" 2>/dev/null)" != "$VERSIONS" ]; then
    echo "== Starting from nothing"
    rm -rf "${WORK:?}"/*
    echo "$VERSIONS" > "$WORK/versions"
fi

property() {
    grep "^$1=" "$NTGCALLS/version.properties" | cut -d= -f2
}
copy_if_changed() {
    cmp -s "$1" "$2" || cp "$1" "$2"
}
download() {
    [ -f "$2" ] || { curl -sSfL --retry 5 "$1" -o "$2.part" && mv "$2.part" "$2"; }
}

if [ ! -d "$NTGCALLS" ]; then
    echo "== ntgcalls source"
    git init --quiet "$NTGCALLS"
    git -C "$NTGCALLS" remote add origin https://github.com/pytgcalls/ntgcalls.git
    git -C "$NTGCALLS" fetch --quiet --depth 1 origin "$NTGCALLS_COMMIT"
    git -C "$NTGCALLS" checkout --quiet --detach FETCH_HEAD
fi
if ! diff -r "$ROOT/patches" "$WORK/patches" > /dev/null 2>&1; then
    echo "== Patches"
    if [ -d "$WORK/patches" ]; then
        # Take back the earlier ones.
        sed -n 's/^=== FILE //p' "$WORK"/patches/*.edits | sort -u | while read -r file; do
            git -C "$NTGCALLS" checkout --quiet HEAD -- "$file"
        done
        rm -rf "$WORK/patches"
    fi
    pwsh -NoProfile -File "$ROOT/../../scripts/apply.ps1" -Source "$NTGCALLS" -Patches "$ROOT/patches"
    cp -R "$ROOT/patches" "$WORK/patches"
fi
copy_if_changed "$ROOT/CMakeLists.txt" "$NTGCALLS/CMakeLists.txt"
mkdir -p "$NTGCALLS/ios"
for file in "$ROOT"/src/*; do
    copy_if_changed "$file" "$NTGCALLS/ios/$(basename "$file")"
done

if [ ! -d "$WORK/webrtc" ]; then
    echo "== WebRTC"
    download "https://github.com/pytgcalls/webrtc-build/releases/download/m$(property version.webrtc)/webrtc.ios.tar.gz" "$WORK/webrtc.tar.gz"
    tar -xzf "$WORK/webrtc.tar.gz" -C "$WORK"
    rm "$WORK/webrtc.tar.gz"
fi
if [ ! -d "$WORK/artifacts/include/boost" ]; then
    echo "== Boost (only its headers, which are the same everywhere)"
    download "https://github.com/pytgcalls/boost/releases/download/v$(property version.boost)/boost.android.tar.gz" "$WORK/boost.tar.gz"
    tar -xzf "$WORK/boost.tar.gz" -C "$WORK" artifacts/include
    rm "$WORK/boost.tar.gz"
fi

if [ ! -f "$WORK/ffmpeg/lib/libavformat.a" ]; then
    echo "== FFmpeg"
    download "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" "$WORK/ffmpeg.tar.xz"
    rm -rf "$WORK/ffmpeg-$FFMPEG_VERSION"
    tar -xJf "$WORK/ffmpeg.tar.xz" -C "$WORK"
    # ntgcalls opens files and Telegram's broadcasts with it. Encoding for the call does not go through FFmpeg.
    (
        cd "$WORK/ffmpeg-$FFMPEG_VERSION"
        FLAGS="-arch arm64 -isysroot $SDK -miphoneos-version-min=$MINIMUM_IOS"
        ./configure --prefix="$WORK/ffmpeg" --enable-cross-compile --target-os=darwin --arch=arm64 \
            --cc="$(xcrun --sdk iphoneos -f clang)" --extra-cflags="$FLAGS" --extra-ldflags="$FLAGS" \
            --enable-static --disable-shared --enable-pic --disable-programs --disable-doc --disable-debug \
            --disable-autodetect --disable-avdevice --disable-avfilter --disable-network --disable-everything \
            --enable-protocol=file --enable-demuxer=mov,ogg,matroska,wav,flac,mp3,h264 \
            --enable-decoder=h264,hevc,vp8,vp9,opus,aac,mp3,flac,vorbis,pcm_s16le \
            --enable-parser=h264,hevc,vp8,vp9,opus,aac,mpegaudio,flac > configure.log || { tail -30 ffbuild/config.log; exit 1; }
        make -j"$JOBS" > make.log 2>&1 || { tail -40 make.log; exit 1; }
        make install > /dev/null
    )
    rm -rf "$WORK/ffmpeg-$FFMPEG_VERSION" "$WORK/ffmpeg.tar.xz"
fi

echo "== Compiler"
(cd "$WORK" && cmake -DNTGCALLS="$NTGCALLS" -P "$ROOT/get-clang.cmake")
CLANG="$NTGCALLS/deps/clang/bin"

echo "== ntgcalls"
cmake -S "$NTGCALLS" -B "$WORK/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MINIMUM_IOS" \
    -DCMAKE_C_COMPILER="$CLANG/clang" \
    -DCMAKE_CXX_COMPILER="$CLANG/clang++" \
    -DCMAKE_OBJCXX_COMPILER="$CLANG/clang++" \
    -DCMAKE_AR="$(xcrun -f ar)" \
    -DCMAKE_RANLIB="$(xcrun -f ranlib)" \
    -DWEBRTC_DIR="$WORK/webrtc" \
    -DBOOST_INCLUDE_DIR="$WORK/artifacts/include" \
    -DFFMPEG_DIR="$WORK/ffmpeg"
# All errors at once, not only the first.
cmake --build "$WORK/build" -j "$JOBS" -- -k 0

echo "== NTGCalls.framework"
FRAMEWORK="$WORK/NTGCalls.framework"
rm -rf "$FRAMEWORK"
mkdir -p "$FRAMEWORK/Headers" "$FRAMEWORK/Modules"
cp "$ROOT/src/NTGCallEngine.h" "$ROOT/src/NTGEchoRemover.h" "$FRAMEWORK/Headers/"
cat > "$FRAMEWORK/Modules/module.modulemap" <<EOF
framework module NTGCalls {
    header "NTGCallEngine.h"
    header "NTGEchoRemover.h"
    export *
}
EOF
cat > "$FRAMEWORK/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>NTGCalls</string>
    <key>CFBundleIdentifier</key><string>com.glassescall.ntgcalls</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>NTGCalls</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>4.0.0</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
    <key>MinimumOSVersion</key><string>$MINIMUM_IOS</string>
</dict>
</plist>
EOF
# Only the bridge is visible from outside. WebRTC and TDLib each bring their own SSL library under the same names, and
# this keeps the two apart.
cat > "$WORK/exports.txt" <<'EOF'
_OBJC_CLASS_$_NTGCallEngine
_OBJC_METACLASS_$_NTGCallEngine
_OBJC_CLASS_$_NTGEchoRemover
_OBJC_METACLASS_$_NTGEchoRemover
_OBJC_CLASS_$_NTGSourceGroup
_OBJC_METACLASS_$_NTGSourceGroup
EOF
FRAMEWORKS=()
for name in Foundation UIKit AVFoundation AudioToolbox CoreAudio CoreFoundation CoreGraphics CoreMedia CoreVideo \
    Metal MetalKit Network QuartzCore Security SystemConfiguration VideoToolbox; do
    FRAMEWORKS+=(-framework "$name")
done
xcrun --sdk iphoneos clang++ -target "arm64-apple-ios$MINIMUM_IOS" -isysroot "$SDK" -dynamiclib \
    -o "$FRAMEWORK/NTGCalls" -install_name @rpath/NTGCalls.framework/NTGCalls \
    -Wl,-dead_strip -Wl,-exported_symbols_list,"$WORK/exports.txt" -ObjC \
    -Wl,-force_load,"$WORK/build/libntgcalls_ios.a" \
    "$WORK/webrtc/lib/libwebrtc.a" \
    "$WORK"/ffmpeg/lib/libavformat.a "$WORK"/ffmpeg/lib/libavcodec.a "$WORK"/ffmpeg/lib/libswresample.a \
    "$WORK"/ffmpeg/lib/libswscale.a "$WORK"/ffmpeg/lib/libavutil.a \
    "${FRAMEWORKS[@]}" -lz
xcrun strip -x "$FRAMEWORK/NTGCalls"

rm -rf "$OUTPUT/NTGCalls.xcframework"
xcodebuild -create-xcframework -framework "$FRAMEWORK" -output "$OUTPUT/NTGCalls.xcframework"
du -sh "$OUTPUT/NTGCalls.xcframework"
