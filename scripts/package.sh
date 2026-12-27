#!/bin/bash
# Turns the build, which carries the placeholder identity from Telegram's repository, into an app that Sideloadly can
# sign with any Apple account.
#
#   scripts/package.sh Telegram.ipa GlassesCall.ipa
set -euo pipefail

INPUT="$1"
OUTPUT="$2"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

unzip -q "$INPUT" 'Payload/*' -d "$WORK"
APP="$(find "$WORK/Payload" -maxdepth 1 -name '*.app')"

for name in MWDATCore MWDATCamera; do
    if [ ! -d "$APP/Frameworks/$name.framework" ]; then
        echo "error: $name.framework is missing from the app"
        exit 1
    fi
done
if ! grep -q RayBanMetaCameraProvider "$APP/Telegram"; then
    echo "error: the glasses module is missing from the app"
    exit 1
fi

rm -rf "$APP/PlugIns" "$APP/Extensions" "$APP/Watch" "$APP/embedded.mobileprovision"

python3 - "$APP/Info.plist" <<'PYTHON'
import plistlib
import sys


def rename(value):
    if isinstance(value, str):
        return value.replace('ph.telegra.Telegraph', 'com.glassescall.app')
    if isinstance(value, list):
        return [rename(item) for item in value]
    if isinstance(value, dict):
        return {key: rename(item) for key, item in value.items()}
    return value


with open(sys.argv[1], 'rb') as file:
    info = rename(plistlib.load(file))
# Telegram supports older versions, but the app cannot start without Meta's frameworks, which do not.
info['MinimumOSVersion'] = '17.2'
if 'com.meta.ar.wearable' not in info['UISupportedExternalAccessoryProtocols']:
    sys.exit('error: the Bluetooth entry for the glasses is missing from Info.plist')
with open(sys.argv[1], 'wb') as file:
    plistlib.dump(info, file, fmt=plistlib.FMT_BINARY)
PYTHON

# A signature that belongs to nobody, without permissions. Sideloadly replaces it.
find "$APP/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0 |
    xargs -0 -n 1 codesign --force --sign - --timestamp=none
codesign --force --sign - --timestamp=none "$APP"

mkdir -p "$(dirname "$OUTPUT")"
OUTPUT_PATH="$(cd "$(dirname "$OUTPUT")" && pwd)/$(basename "$OUTPUT")"
rm -f "$OUTPUT_PATH"
(cd "$WORK" && zip -qry "$OUTPUT_PATH" Payload)
echo "Wrote $OUTPUT_PATH"
