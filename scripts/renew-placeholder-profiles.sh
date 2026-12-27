#!/bin/bash
# Telegram's repository contains placeholder signing profiles, so that it can be built without Telegram's own. The build
# refuses them once their date has passed, which happened on 30 October 2026. This gives them a new date.
# They are only needed to get through the build: scripts/package.sh removes them from the app.
#
#   scripts/renew-placeholder-profiles.sh /path/to/Telegram-iOS
set -euo pipefail

PROFILES="$1/build-system/fake-codesigning/profiles"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Nothing checks who signed the profiles, only that the signature is intact.
openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=Placeholder" \
    -keyout "$WORK/key.pem" -out "$WORK/certificate.pem" 2> /dev/null

for profile in "$PROFILES"/*.mobileprovision; do
    openssl smime -inform der -verify -noverify -in "$profile" -out "$WORK/profile.plist" 2> /dev/null
    python3 - "$WORK/profile.plist" <<'PYTHON'
import datetime
import plistlib
import sys

with open(sys.argv[1], 'rb') as file:
    profile = plistlib.load(file)
profile['ExpirationDate'] = datetime.datetime.now().replace(microsecond=0) + datetime.timedelta(days=365)
with open(sys.argv[1], 'wb') as file:
    plistlib.dump(profile, file)
PYTHON
    openssl smime -sign -binary -nodetach -outform der \
        -signer "$WORK/certificate.pem" -inkey "$WORK/key.pem" -in "$WORK/profile.plist" -out "$profile"

    # The build reads them with both of these.
    openssl smime -inform der -verify -noverify -in "$profile" -out /dev/null 2> /dev/null
    security cms -D -i "$profile" -o "$WORK/check.plist"
    echo "$(basename "$profile"): valid until $(plutil -extract ExpirationDate raw "$WORK/check.plist")"
done
