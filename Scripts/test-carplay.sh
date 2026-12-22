#!/bin/bash
# Tests the CarPlay session logic (Sources/App/CarPlayAudio.swift) on the Mac.
#   bash Scripts/test-carplay.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

swiftc -O -swift-version 5 Sources/App/CarPlayAudio.swift Tests/CarPlay/main.swift -o "$OUT/carplaytest"
"$OUT/carplaytest"
