#!/bin/bash
# Generate the project, build for the connected iPhone and install.
#   bash Scripts/build.sh            build + install on the first connected iPhone
#   DEV_ID=<UDID> bash Scripts/build.sh
# Run from a GUI Terminal session (over SSH codesign fails with errSecInternalComponent).
# Install over the existing app; deleting first can leave a stale audio port until reboot.
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"
cd "$(dirname "$0")/.."

DEV_ID="${DEV_ID:-$(xcrun devicectl list devices 2>/dev/null | awk '$NF == "physical" && (/connected/ || /available/) { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{4,}/) { print $i; exit } }')}"

xcodegen generate
if [ -n "$DEV_ID" ]; then DEST="id=$DEV_ID"; else DEST="generic/platform=iOS"; fi
xcodebuild -project SoundMaXXer.xcodeproj -scheme SoundMaXXer -configuration Debug \
  -destination "$DEST" -allowProvisioningUpdates -derivedDataPath build/dd build \
  | grep -E "error:|errSec|CodeSign failed|BUILD (SUCCEEDED|FAILED)" || true

APP=build/dd/Build/Products/Debug-iphoneos/SoundMaXXer.app
[ -d "$APP" ] || { echo "no app built"; exit 1; }
if [ -n "$DEV_ID" ]; then
  xcrun devicectl device install app --device "$DEV_ID" "$APP" | grep -E "App installed|error" || true
else
  echo "No iPhone found; built only."
fi
