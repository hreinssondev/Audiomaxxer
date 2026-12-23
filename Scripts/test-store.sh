#!/bin/bash
# Tests the purchase logic (Sources/App/Store.swift) on the Mac, against StoreKit's local test
# server: buying, a purchase from elsewhere, refunds, Ask to Buy, restoring, no connection.
# Nothing is charged.
#   bash Scripts/test-store.sh
#   ONLY=testRefundLocks bash Scripts/test-store.sh            one test
#   PAYWALL_PNG=/tmp/paywall.png bash Scripts/test-store.sh    also draws the paywall there
#                    (PAYWALL_BACK=<screenshot>: with the app behind it)
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"
cd "$(dirname "$0")/.."
export ROOT="$PWD"
OUT="$ROOT/build/store-test"
mkdir -p "$OUT"   # kept, so the next run builds only what changed

xcodegen generate --quiet --spec Tests/Store/project.yml --project-root "$ROOT" --project "$OUT"
if [ -n "${PAYWALL_PNG:-}" ]; then export TEST_RUNNER_PAYWALL_PNG="$PAYWALL_PNG" TEST_RUNNER_PAYWALL_BACK="${PAYWALL_BACK:-}"; fi

run() {  # action, then more xcodebuild arguments
  local log="$OUT/$1$((++n)).log" ok=1
  xcodebuild -project "$OUT/StoreTest.xcodeproj" -scheme StoreTest -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$OUT/dd" -test-timeouts-enabled YES -default-test-execution-time-allowance 60 \
    "${@:2}" "$1" >"$log" 2>&1 || ok=0
  grep -E "[0-9]: error:|^error:|^Test Case.*(passed|failed|skipped)" "$log" | sort -u || true
  [ $ok = 1 ] || { echo "FAILED, log: $log"; exit 1; }
}
n=0
T=StoreTests/StoreTests
run build-for-testing
if [ -n "${ONLY:-}" ]; then
  run test-without-building "-only-testing:$T/$ONLY"
else
  # One after the other: they share the test server. The refund test gets a process of its own:
  # StoreKit gives each update to one listener only, and earlier tests' stores would take it (the
  # app has one Store).
  run test-without-building "-only-testing:$T/testRefundLocks"
  run test-without-building "-skip-testing:$T/testRefundLocks"
fi
echo "all passed"
