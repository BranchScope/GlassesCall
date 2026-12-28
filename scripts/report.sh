#!/bin/bash
# Runs a command, and when it fails puts the errors on the run's summary page, so nobody has to search the whole log.
#
#   scripts/report.sh "Title" command...
set -uo pipefail

TITLE="$1"
shift
LOG="$(mktemp)"

"$@" 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
# The summary is public, and GitHub is only known to hide secrets in the log.
for secret in "${TELEGRAM_API_ID:-}" "${TELEGRAM_API_HASH:-}"; do
    if [ -n "$secret" ]; then
        sed -i '' "s/$secret/***/g" "$LOG"
    fi
done
if [ "$STATUS" -ne 0 ]; then
    {
        echo "## $TITLE failed"
        echo '```'
        grep -nE -A6 'error:|Undefined symbols|undefined symbol|ld: |CMake Error|fatal:|FAILED' "$LOG" | cut -c1-400 | head -c 200000
        echo '```'
        echo '### End of the log'
        echo '```'
        tail -60 "$LOG" | cut -c1-400
        echo '```'
    } >> "$GITHUB_STEP_SUMMARY"
    grep -E 'error:|CMake Error' "$LOG" | awk '!seen[$0]++' | head -8 | cut -c1-300 | sed 's/^/::error::/'
fi
exit "$STATUS"
