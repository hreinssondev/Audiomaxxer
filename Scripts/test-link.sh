#!/bin/bash
# Mac test for the extension-to-app link: "app gone" after a force quit, fresh start per connection.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)/linktest"
clang -fobjc-arc -fmodules -O1 -I Sources/Shared Sources/Shared/LocalLink.m Tests/Link/main.m -o "$out"
"$out"
