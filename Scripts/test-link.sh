#!/bin/bash
# Mac test for the extension-to-app link: "app gone" after a force quit, fresh start per
# connection, listening sockets opened again after a suspension.
# The parts run at the same time, each built with its own pair of ports.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
parts=(gone clean repair lasted)
pids=()
for i in "${!parts[@]}"; do
  p="${parts[$i]}"
  (
    mkdir "$tmp/$p"
    cp Sources/Shared/LocalLink.[hm] "$tmp/$p/"
    sed -e "s/47231/$((47331 + i * 10))/" -e "s/47232/$((47332 + i * 10))/" Sources/Shared/LocalLink.h > "$tmp/$p/LocalLink.h"
    clang -fobjc-arc -fmodules -O1 -I "$tmp/$p" "$tmp/$p/LocalLink.m" Tests/Link/main.m -o "$tmp/$p/linktest"
    "$tmp/$p/linktest" "$p"
  ) > "$tmp/$p.log" 2>&1 &
  pids+=($!)
done
status=0
for i in "${!parts[@]}"; do
  wait "${pids[$i]}" || status=1
  echo "== ${parts[$i]}"; cat "$tmp/${parts[$i]}.log"
done
exit $status
