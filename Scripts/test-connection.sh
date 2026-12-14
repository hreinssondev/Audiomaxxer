#!/bin/bash
# Tests the app-extension link (Sources/Shared/LocalLink.m) and the connection logic
# (Sources/App/ConnectionTracker.swift) on the Mac. The link test listens on 127.0.0.1:47231.
#   bash Scripts/test-connection.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

clang -fobjc-arc -O1 -Wall -framework Foundation -I Sources/Shared \
  Sources/Shared/LocalLink.m Tests/Connection/LinkTest.m -o "$OUT/linktest"
"$OUT/linktest"

swiftc -swift-version 5 -import-objc-header Sources/Shared/LocalLink.h \
  Sources/App/ConnectionTracker.swift Tests/Connection/Tracker/main.swift -o "$OUT/trackertest"
"$OUT/trackertest"
