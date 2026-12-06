#!/bin/sh
# Screenshot of an HTML page with a headless Chromium:  scripts/html_png.sh page.html out.png width height [scale]
# CHROME names the browser binary (any Chromium with --headless / chrome-headless-shell).
set -e
: "${CHROME:=$(ls "$(dirname "$0")"/../../dc_power/hf_tools/cache/chrome/chrome-headless-shell/*/chrome-headless-shell-mac-arm64/chrome-headless-shell 2>/dev/null | tail -1)}"
"$CHROME" --no-sandbox --hide-scrollbars --force-device-scale-factor="${5:-2}" --window-size="$3,$4" \
    --screenshot="$2" "file://$(cd "$(dirname "$1")" && pwd)/$(basename "$1")" 2>/dev/null
