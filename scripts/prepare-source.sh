#!/bin/bash
# Downloads Telegram-iOS and Meta's SDK at the versions the patches were written for, and applies the patches.
#
#   scripts/prepare-source.sh /path/to/new/folder
set -euo pipefail

TELEGRAM_COMMIT=4334a025cfdfcbf10ed5d98d5f07914797e7c19f  # Telegram 13.5
DAT_COMMIT=e632f79513909cfd4e250f050fbccf0bf6392ea1       # Meta Wearables DAT 1.2.0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_DIR="$1"

fetch_commit() {
    local url="$1" commit="$2" directory="$3"
    git init --quiet "$directory"
    git -C "$directory" remote add origin "$url"
    git -C "$directory" fetch --quiet --depth 1 origin "$commit"
    git -C "$directory" checkout --quiet --detach FETCH_HEAD
}

echo "Downloading Telegram-iOS"
fetch_commit https://github.com/TelegramMessenger/Telegram-iOS.git "$TELEGRAM_COMMIT" "$SOURCE_DIR"
git -C "$SOURCE_DIR" submodule --quiet update --init --recursive --depth 1 --jobs 8

echo "Applying the patches"
pwsh -NoProfile -File "$ROOT/scripts/apply.ps1" -Source "$SOURCE_DIR"

echo "Downloading the Meta Wearables Device Access Toolkit"
DAT_DIR="$(mktemp -d)"
trap 'rm -rf "$DAT_DIR"' EXIT
fetch_commit https://github.com/meta/meta-wearables-dat-ios.git "$DAT_COMMIT" "$DAT_DIR"
for name in MWDATCore MWDATCamera; do
    cp -R "$DAT_DIR/$name.xcframework" "$SOURCE_DIR/third-party/MetaWearablesDAT/"
done
