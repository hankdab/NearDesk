#!/bin/bash
# Local-only protocol and lifecycle tests. Uses existing toolchains and caches.
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVECO_HOME="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export npm_config_offline=true
for cmd in swift swiftc node tsc ffmpeg; do
  command -v "$cmd" >/dev/null || { echo "Missing local command: $cmd" >&2; exit 1; }
done
for dep in swift-certificates swift-asn1 swift-crypto; do
  test -f "Kit/.build/checkouts/$dep/Package.swift" || {
    echo "Local Swift checkout required: $dep" >&2; exit 1;
  }
done
test -f "$DEVECO_HOME/tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js" || {
  echo "DevEco bundled TypeScript is unavailable." >&2; exit 1;
}
mkdir -p .build/harmony
swift test -j 4 --package-path Kit --disable-automatic-resolution --skip-update
bin=Kit/.build/out/Products/Debug
test -f "$bin/NearDeskKit.o" || { echo "Expected Xcode 27.2 Swift build layout in $bin" >&2; exit 1; }
swiftc -parse-as-library -D DEBUG -I "$bin" Harmony/tests/Loopback.swift "$bin"/*.o -o .build/harmony/loopback
tsc --target ES2020 --module commonjs --strict --outDir .build/harmony/core Harmony/entry/src/main/ets/core/*.ts
node --test --test-reporter=spec Harmony/tests/core.test.cjs
node --test --test-reporter=spec Harmony/tests/platform.test.cjs
node Harmony/tests/interop.cjs
