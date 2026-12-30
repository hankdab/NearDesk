#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-run}"
APP="$PWD/.build/ios/Build/Products/Debug/NearDeskHost.app"
BIN="$APP/Contents/MacOS/NearDeskHost"
if pgrep -fx "$BIN" > /dev/null; then
    # Ask only this workspace's existing GUI instance to close gracefully.
    swift - "$BIN" <<'SWIFT'
import AppKit
let url = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
for app in NSRunningApplication.runningApplications(withBundleIdentifier: "local.neardesk.voicelab.host")
    where app.executableURL?.standardizedFileURL == url {
    guard app.terminate() else { exit(1) }
}
SWIFT
    for n in {1..50}; do pgrep -fx "$BIN" >/dev/null || break; sleep 0.1; done
    if pgrep -fx "$BIN" >/dev/null; then echo "NearDeskHost is still running"; exit 1; fi
fi
make mac
case "$MODE" in
  run) /usr/bin/open -n "$APP" ;;
  --debug) lldb -- "$BIN" ;;
  --logs) /usr/bin/open -n "$APP"; /usr/bin/log stream --info --style compact --predicate 'subsystem == "local.neardesk.voicelab.host"' ;;
  --telemetry) /usr/bin/open -n "$APP"; /usr/bin/log stream --info --style compact --predicate 'subsystem == "local.neardesk.voicelab.host"' ;;
  --verify) /usr/bin/open -n "$APP"; sleep 2; pgrep -fx "$BIN" ;;
  *) echo "Usage: $0 [run|--verify|--debug|--logs|--telemetry]"; exit 2 ;;
esac
