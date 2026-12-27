#!/bin/bash
set -euo pipefail
umask 077
mkdir -p .build
swift build --package-path Kit -j 4 --product NearDeskProbe
probe="$(swift build --package-path Kit --show-bin-path)/NearDeskProbe"
dir=$(mktemp -d .build/session.XXXXXXXX)
marker=.build/stream-probe
echo "$(basename "$dir")" > "$marker"
"$probe" "$dir" > "$dir/result.log" 2>&1 &
pid=$!
finish() {
  if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  if [[ -f "$marker" && "$(cat "$marker")" = "$(basename "$dir")" ]]; then unlink "$marker"; fi
  cat "$dir/result.log"
}
trap finish EXIT
xcodebuild -quiet -project NearDesk.xcodeproj -scheme NearDesk -derivedDataPath .build/ios \
  -destination "platform=iOS Simulator,id=$(cat .build/duo-id)" -parallel-testing-enabled NO \
  -only-testing:NearDeskUITests/MacStreamFlow test >"$dir/xcode.log" 2>&1 || {
  tail -18 "$dir/xcode.log" | cut -c1-280
  exit 1
}
for n in {1..50}; do
  if ! kill -0 "$pid" 2>/dev/null; then break; fi
  if [[ ! -s "$dir/phone" ]]; then echo "Missing simulator pin. Inspect $dir/xcode.log"; exit 1; fi
  sleep 0.1
done
if kill -0 "$pid" 2>/dev/null; then echo "No result"; exit 1; fi
wait "$pid"
pid=
grep -q '^PASS Mac -> iPhone Duo' "$dir/result.log"
